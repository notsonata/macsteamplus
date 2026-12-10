// Manifest request code via opensteamtool API
#include "hooks.h"
#include "../config/config.h"
#include "../util/log.h"
#include "../util/file.h"
#include "../util/appinfo.h"
#include <errno.h>
#include <stdint.h>
#include <stdlib.h>
#include <time.h>
#include <pthread.h>
#include <dispatch/dispatch.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CFNetwork/CFNetwork.h>

#define MANIFEST_API_FMT "http://gmrc.wudrm.com/manifest/%llu"
#define MANIFEST_UA      "OpenSteamTool/1.0"

// The hook runs on Steam's IPC:CSteamEngine thread; every UI call waits on it.
// Bound each lookup so a slow or unreachable API can't hang the client.
#define MANIFEST_TIMEOUT_SEC   5
#define MANIFEST_TABLE_SIZE    4096   // power of two
#define MANIFEST_OK_TTL_SEC    (5 * 60)
#define MANIFEST_FAIL_TTL_SEC  60
#define MANIFEST_PREFETCH_LANES 16
#define MANIFEST_PREFETCH_SLOTS 1024

static void *orig_GetManifestRequestCode = NULL;

typedef uint32_t (*fn_GetManifestRequestCode)(void *self, uint32_t app_id,
                                                uint32_t depot_id, uint64_t manifest_id,
                                                const char *branch, uint64_t *pRequestCode);

// Fetch manifest request code from the remote API. Returns 0 on success.
// Blocking with no timeout of its own: only call via fetch_manifest_code().
static int fetch_manifest_code_blocking(uint64_t manifest_id, uint64_t *out_code) {
    char url_buf[128];
    snprintf(url_buf, sizeof(url_buf), MANIFEST_API_FMT, (unsigned long long)manifest_id);

    CFURLRef url = CFURLCreateWithBytes(NULL, (const UInt8 *)url_buf,
                                        (CFIndex)strlen(url_buf),
                                        kCFStringEncodingUTF8, NULL);
    if (!url) return -1;

    CFHTTPMessageRef req = CFHTTPMessageCreateRequest(NULL, CFSTR("GET"), url, kCFHTTPVersion1_1);
    CFRelease(url);
    if (!req) return -1;

    CFHTTPMessageSetHeaderFieldValue(req, CFSTR("User-Agent"), CFSTR(MANIFEST_UA));

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    CFReadStreamRef stream = CFReadStreamCreateForHTTPRequest(NULL, req);
#pragma clang diagnostic pop
    CFRelease(req);
    if (!stream) return -1;

    if (!CFReadStreamOpen(stream)) {
        CFRelease(stream);
        return -1;
    }

    UInt8 buf[64];
    CFIndex total = 0;
    while (total < (CFIndex)(sizeof(buf) - 1)) {
        CFIndex n = CFReadStreamRead(stream, buf + total, (CFIndex)(sizeof(buf) - 1) - total);
        if (n <= 0) break;
        total += n;
    }
    CFReadStreamClose(stream);
    CFRelease(stream);

    if (total <= 0) return -1;

    buf[total] = '\0';
    char *end = NULL;
    unsigned long long code = strtoull((const char *)buf, &end, 10);
    if (end == (char *)buf || code == 0) return -1;

    *out_code = (uint64_t)code;
    return 0;
}

// --- code table ------------------------------------------------------------
// One slot per manifest. Steam's own requests and the background prefetch
// share it, so each manifest costs at most one network round trip and the
// engine thread waits on an in-flight fetch instead of starting another.

enum { ST_EMPTY = 0, ST_QUEUED, ST_INFLIGHT, ST_OK, ST_FAIL };

typedef struct {
    uint64_t manifest_id;
    uint64_t code;
    time_t   expires;       // for ST_OK / ST_FAIL
    int      state;
} code_slot_t;

static code_slot_t g_tab[MANIFEST_TABLE_SIZE];
// After a timeout, stop waiting on the API for a while so an unreachable
// server costs Steam one 5 s stall, not one per depot. Cleared on success.
static time_t g_api_down_until = 0;
static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t  g_cond = PTHREAD_COND_INITIALIZER;

static int slot_fresh(const code_slot_t *s, time_t now) {
    return (s->state == ST_OK || s->state == ST_FAIL) && s->expires > now;
}

static size_t slot_hash(uint64_t id) {
    id ^= id >> 33; id *= 0xff51afd7ed558ccdULL; id ^= id >> 33;
    return (size_t)(id & (MANIFEST_TABLE_SIZE - 1));
}

// Find the slot for `id`; with `create`, claim an empty or stale one.
// Slots are never emptied, so linear probing stays valid. Lock held.
static code_slot_t *slot_get_locked(uint64_t id, int create) {
    time_t now = time(NULL);
    code_slot_t *reuse = NULL;
    size_t h = slot_hash(id);
    for (size_t i = 0; i < MANIFEST_TABLE_SIZE; i++) {
        code_slot_t *s = &g_tab[(h + i) & (MANIFEST_TABLE_SIZE - 1)];
        if (s->state != ST_EMPTY && s->manifest_id == id) return s;
        if (s->state == ST_EMPTY) {
            if (!create) return NULL;
            if (!reuse) reuse = s;
            break;
        }
        if (!reuse && (s->state == ST_OK || s->state == ST_FAIL) && !slot_fresh(s, now))
            reuse = s;
    }
    if (!create || !reuse) return NULL;
    reuse->manifest_id = id;
    reuse->code = 0;
    reuse->expires = 0;
    reuse->state = ST_EMPTY;   // caller sets the real state
    return reuse;
}

static void slot_complete(uint64_t id, int rc, uint64_t code) {
    pthread_mutex_lock(&g_lock);
    code_slot_t *s = slot_get_locked(id, 1);
    if (s) {
        s->state = rc == 0 ? ST_OK : ST_FAIL;
        s->code = rc == 0 ? code : 0;
        s->expires = time(NULL) + (rc == 0 ? MANIFEST_OK_TTL_SEC : MANIFEST_FAIL_TTL_SEC);
    }
    if (rc == 0) g_api_down_until = 0;
    pthread_cond_broadcast(&g_cond);
    pthread_mutex_unlock(&g_lock);
}

static void fetch_task(void *ctx) {
    uint64_t id = (uint64_t)(uintptr_t)ctx;
    uint64_t code = 0;
    int rc = fetch_manifest_code_blocking(id, &code);
    slot_complete(id, rc, code);
}

// Returns 0 with *out_code on success, -1 on API failure, -2 on timeout.
static int get_manifest_code(uint64_t manifest_id, uint64_t *out_code) {
    struct timespec deadline;
    clock_gettime(CLOCK_REALTIME, &deadline);
    deadline.tv_sec += MANIFEST_TIMEOUT_SEC;

    pthread_mutex_lock(&g_lock);
    for (;;) {
        code_slot_t *s = slot_get_locked(manifest_id, 1);
        if (!s) {                       // table full of live entries
            pthread_mutex_unlock(&g_lock);
            return -1;
        }
        time_t now = time(NULL);
        if (s->state == ST_OK && slot_fresh(s, now)) {
            *out_code = s->code;
            pthread_mutex_unlock(&g_lock);
            return 0;
        }
        if (s->state == ST_FAIL && slot_fresh(s, now)) {
            pthread_mutex_unlock(&g_lock);
            return -1;
        }
        if (now < g_api_down_until) {
            pthread_mutex_unlock(&g_lock);
            return -1;
        }
        if (s->state != ST_INFLIGHT) {
            // empty, stale, or queued for prefetch but not started: fetch now
            s->state = ST_INFLIGHT;
            dispatch_async_f(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0),
                             (void *)(uintptr_t)manifest_id, fetch_task);
        }
        if (pthread_cond_timedwait(&g_cond, &g_lock, &deadline) == ETIMEDOUT) {
            s = slot_get_locked(manifest_id, 0);
            int ok = s && s->state == ST_OK;
            if (ok) *out_code = s->code;
            else g_api_down_until = time(NULL) + MANIFEST_FAIL_TTL_SEC;
            pthread_mutex_unlock(&g_lock);
            return ok ? 0 : -2;
        }
    }
}

// --- prefetch ----------------------------------------------------------------
// The first request for a game reads appinfo.vdf, finds every public
// manifest of the game and its DLC, and fetches them in parallel, so Steam
// doesn't pay ~1 s per depot serially on its engine thread.

static uint32_t g_prefetched[MANIFEST_PREFETCH_SLOTS];
static time_t   g_prefetched_at[MANIFEST_PREFETCH_SLOTS];
static int      g_prefetched_n = 0;
static pthread_mutex_t g_prefetch_lock = PTHREAD_MUTEX_INITIALIZER;

// Returns 1 if `app_id` was claimed (not prefetched recently), else 0.
static int prefetch_claim(uint32_t app_id) {
    time_t now = time(NULL);
    int claimed = 1;
    pthread_mutex_lock(&g_prefetch_lock);
    int idx = -1, oldest = 0;
    for (int i = 0; i < g_prefetched_n; i++) {
        if (g_prefetched[i] == app_id) { idx = i; break; }
        if (g_prefetched_at[i] < g_prefetched_at[oldest]) oldest = i;
    }
    if (idx >= 0 && now - g_prefetched_at[idx] < MANIFEST_OK_TTL_SEC) {
        claimed = 0;
    } else {
        if (idx < 0) idx = g_prefetched_n < MANIFEST_PREFETCH_SLOTS ? g_prefetched_n++ : oldest;
        g_prefetched[idx] = app_id;
        g_prefetched_at[idx] = now;
    }
    pthread_mutex_unlock(&g_prefetch_lock);
    return claimed;
}

static int keep_configured_app(uint32_t app_id, void *ctx) {
    (void)ctx;
    sx_config_t *cfg = sx_config_current;
    return cfg && sx_config_has_app(cfg, (int)app_id);
}

typedef struct {
    uint64_t *ids;
    int n;
} prefetch_batch_t;

typedef struct {
    prefetch_batch_t *batch;
    size_t lane;
} prefetch_lane_t;

static void prefetch_worker(prefetch_batch_t *b, size_t lane) {
    for (int i = (int)lane; i < b->n; i += MANIFEST_PREFETCH_LANES) {
        uint64_t id = b->ids[i];
        pthread_mutex_lock(&g_lock);
        code_slot_t *s = slot_get_locked(id, 0);
        int mine = s && s->state == ST_QUEUED;
        if (mine) s->state = ST_INFLIGHT;
        pthread_mutex_unlock(&g_lock);
        if (!mine) continue;           // Steam already took it, or it's done
        uint64_t code = 0;
        int rc = fetch_manifest_code_blocking(id, &code);
        slot_complete(id, rc, code);
    }
}

static void *prefetch_lane_main(void *ctx) {
    prefetch_lane_t *l = (prefetch_lane_t *)ctx;
    prefetch_worker(l->batch, l->lane);
    return NULL;
}

// Lanes block on the network, so give each its own thread instead of
// dispatch_apply (which caps width at the CPU count).
static void prefetch_run_lanes(prefetch_batch_t *b) {
    pthread_t th[MANIFEST_PREFETCH_LANES];
    prefetch_lane_t lanes[MANIFEST_PREFETCH_LANES];
    int started[MANIFEST_PREFETCH_LANES] = {0};
    for (size_t i = 0; i < MANIFEST_PREFETCH_LANES; i++) {
        lanes[i].batch = b;
        lanes[i].lane = i;
        started[i] = pthread_create(&th[i], NULL, prefetch_lane_main, &lanes[i]) == 0;
        if (!started[i]) prefetch_worker(b, i);   // run inline rather than drop
    }
    for (size_t i = 0; i < MANIFEST_PREFETCH_LANES; i++)
        if (started[i]) pthread_join(th[i], NULL);
}

static int cmp_depot(const void *a, const void *b) {
    uint32_t x = ((const sx_appinfo_manifest_t *)a)->depot_id;
    uint32_t y = ((const sx_appinfo_manifest_t *)b)->depot_id;
    return (x > y) - (x < y);
}

static void prefetch_job(void *ctx) {
    uint32_t app_id = (uint32_t)(uintptr_t)ctx;

    const char *home = sx_resolve_home();
    if (!home) return;
    char path[1024];
    sx_steam_appcache_path(path, sizeof(path), home, "appinfo.vdf");

    sx_appinfo_manifest_t *list = NULL;
    int n = 0;
    uint32_t root = 0;
    if (sx_appinfo_family_manifests(path, app_id, keep_configured_app, NULL,
                                    &list, &n, &root) != 0) {
        SX_WARN("manifest prefetch: could not read %s, skipping", path);
        return;
    }
    // Requests for other members of this family now skip straight here.
    if (root != app_id && !prefetch_claim(root)) { free(list); return; }
    for (int i = 0; i < n; i++) prefetch_claim(list[i].app_id);

    // Steam walks depots in ascending order; fetch in the same order.
    qsort(list, (size_t)n, sizeof(*list), cmp_depot);

    prefetch_batch_t b = { .ids = calloc((size_t)(n ? n : 1), sizeof(uint64_t)), .n = 0 };
    if (!b.ids) { free(list); return; }

    pthread_mutex_lock(&g_lock);
    time_t now = time(NULL);
    for (int i = 0; i < n; i++) {
        code_slot_t *s = slot_get_locked(list[i].gid, 1);
        if (!s || s->state == ST_INFLIGHT || s->state == ST_QUEUED || slot_fresh(s, now))
            continue;
        s->state = ST_QUEUED;
        b.ids[b.n++] = list[i].gid;
    }
    pthread_mutex_unlock(&g_lock);
    free(list);

    SX_LOG("manifest prefetch: app %u (family %u): %d of %d manifests queued, %d lanes",
           app_id, root, b.n, n, MANIFEST_PREFETCH_LANES);
    if (b.n > 0)
        prefetch_run_lanes(&b);
    SX_LOG("manifest prefetch: family %u done", root);
    free(b.ids);
}

static void prefetch_family(uint32_t app_id) {
    if (!prefetch_claim(app_id)) return;
    dispatch_async_f(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0),
                     (void *)(uintptr_t)app_id, prefetch_job);
}

static uint32_t hook_GetManifestRequestCode(void *self, uint32_t app_id,
                                              uint32_t depot_id, uint64_t manifest_id,
                                              const char *branch, uint64_t *pRequestCode) {
    sx_config_t *g_cfg = sx_config_current;
    fn_GetManifestRequestCode orig =
        (fn_GetManifestRequestCode)orig_GetManifestRequestCode;

    if (g_cfg && sx_config_has_app(g_cfg, (int)app_id)) {
        prefetch_family(app_id);

        uint64_t code = 0;
        int rc = get_manifest_code(manifest_id, &code);
        if (rc == 0 && pRequestCode) {
            *pRequestCode = code;
            SX_LOG_ONCE_KEY(depot_id,
                    "GetManifestRequestCode: app=%u depot=%u manifest=0x%llx -> opensteamtool code=0x%llx",
                    app_id, depot_id, (unsigned long long)manifest_id,
                    (unsigned long long)code);
            return 1;
        }
        // API failed, fall through to original
        SX_LOG_ONCE_KEY(depot_id,
                "GetManifestRequestCode: app=%u depot=%u manifest=0x%llx -> opensteamtool %s, passthrough",
                app_id, depot_id, (unsigned long long)manifest_id,
                rc == -2 ? "TIMEOUT" : "FAILED");
    }

    return orig(self, app_id, depot_id, manifest_id, branch, pRequestCode);
}


static sx_hook_def_t g_hooks[] = {
    {
        .name     = "GetManifestRequestCode",
        .sig_name = "CAppInfo::GetManifestRequestCode",
        .hook_fn  = (void *)hook_GetManifestRequestCode,
        .orig_fn  = &orig_GetManifestRequestCode,
        .optional = 1,
    },
};

int sx_hooks_manifest_count(void) {
    return (int)(sizeof(g_hooks) / sizeof(g_hooks[0]));
}

sx_hook_def_t *sx_hooks_manifest_defs(void) {
    return g_hooks;
}
