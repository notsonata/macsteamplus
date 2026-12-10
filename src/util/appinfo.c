// Minimal reader for Steam's appcache/appinfo.vdf (v28 / v29)
//
// Layout:
//   u32 magic, u32 universe, [v29: i64 string_table_offset]
//   entries: u32 app_id (0 = end), u32 size, then `size` bytes:
//     60 bytes of metadata, then a binary KeyValues tree.
//   Binary KV: u8 type, key, value. type 0 = subtree, 1 = string,
//   2 = int32, 7 = uint64, 8 = end of subtree. v29 keys are u32 indexes
//   into the string table; v28 keys are inline C strings.
//
// Only the bits needed for manifest prefetch are extracted:
//   appinfo/common/parent
//   appinfo/depots/<depot>/manifests/public/gid   (or .../public = "<gid>")
#include "appinfo.h"
#include "file.h"

#include <stdlib.h>
#include <string.h>

#define APPINFO_V28 0x07564428u
#define APPINFO_V29 0x07564429u
#define ENTRY_META  60
#define MAX_DEPTH   32

typedef struct {
    const uint8_t *d;
    size_t len;
    int v29;
    const char **strs;      // v29 string table
    uint32_t nstrs;
} reader_t;

typedef struct {
    uint32_t app_id;
    uint32_t parent;
    int first;              // index of first record for this app
    int count;
} app_rec_t;

typedef struct {
    sx_appinfo_manifest_t *v;
    int n, cap;
} mvec_t;

static int rd_u32(const reader_t *r, size_t p, uint32_t *out) {
    if (p + 4 > r->len) return -1;
    memcpy(out, r->d + p, 4);
    return 0;
}

static int load_string_table(reader_t *r) {
    if (r->len < 16) return -1;
    int64_t off;
    memcpy(&off, r->d + 8, 8);
    if (off < 16 || (uint64_t)off + 4 > r->len) return -1;
    uint32_t n;
    rd_u32(r, (size_t)off, &n);
    if (n > (r->len - (size_t)off)) return -1;   // each string needs >= 1 byte
    r->strs = (const char **)calloc(n ? n : 1, sizeof(char *));
    if (!r->strs) return -1;
    size_t p = (size_t)off + 4;
    for (uint32_t i = 0; i < n; i++) {
        const uint8_t *z = memchr(r->d + p, 0, r->len - p);
        if (!z) return -1;
        r->strs[i] = (const char *)(r->d + p);
        p = (size_t)(z - r->d) + 1;
    }
    r->nstrs = n;
    return 0;
}

// Read a key at *p (within [.., end)); returns NULL on error.
static const char *rd_key(const reader_t *r, size_t *p, size_t end) {
    if (r->v29) {
        uint32_t idx;
        if (*p + 4 > end || rd_u32(r, *p, &idx) != 0 || idx >= r->nstrs) return NULL;
        *p += 4;
        return r->strs[idx];
    }
    const uint8_t *z = memchr(r->d + *p, 0, end - *p);
    if (!z) return NULL;
    const char *k = (const char *)(r->d + *p);
    *p = (size_t)(z - r->d) + 1;
    return k;
}

static int is_digits(const char *s) {
    if (!s || !*s) return 0;
    for (; *s; s++) if (*s < '0' || *s > '9') return 0;
    return 1;
}

static int mvec_push(mvec_t *m, uint32_t app, uint32_t depot, uint64_t gid) {
    if (m->n >= m->cap) {
        int nc = m->cap ? m->cap * 2 : 256;
        sx_appinfo_manifest_t *nv = realloc(m->v, (size_t)nc * sizeof(*nv));
        if (!nv) return -1;
        m->v = nv; m->cap = nc;
    }
    m->v[m->n].app_id = app;
    m->v[m->n].depot_id = depot;
    m->v[m->n].gid = gid;
    m->n++;
    return 0;
}

// Walk one app's KV tree, filling rec->parent and pushing depot manifests.
static int walk_app(const reader_t *r, size_t p, size_t end, app_rec_t *rec, mvec_t *m) {
    const char *path[MAX_DEPTH];
    int depth = 0;

    while (p < end) {
        uint8_t type = r->d[p++];
        if (type == 8) {
            if (depth == 0) return 0;     // end of root
            depth--;
            continue;
        }
        const char *key = rd_key(r, &p, end);
        if (!key) return -1;

        // path[0]="appinfo", [1]="depots", [2]=<depot>, [3]="manifests", [4]="public"
        int in_depot_public =
            depth >= 4 && strcmp(path[0], "appinfo") == 0 && strcmp(path[1], "depots") == 0 &&
            is_digits(path[2]) && strcmp(path[3], "manifests") == 0;

        switch (type) {
        case 0:
            if (depth >= MAX_DEPTH) return -1;
            path[depth++] = key;
            break;
        case 1: {
            const uint8_t *z = memchr(r->d + p, 0, end - p);
            if (!z) return -1;
            const char *val = (const char *)(r->d + p);
            p = (size_t)(z - r->d) + 1;

            if (in_depot_public && depth == 5 && strcmp(path[4], "public") == 0 &&
                strcmp(key, "gid") == 0) {
                uint64_t gid = strtoull(val, NULL, 10);
                if (gid && mvec_push(m, rec->app_id, (uint32_t)strtoul(path[2], NULL, 10), gid) != 0)
                    return -1;
            } else if (in_depot_public && depth == 4 && strcmp(key, "public") == 0) {
                // older layout: manifests/public = "<gid>"
                uint64_t gid = strtoull(val, NULL, 10);
                if (gid && mvec_push(m, rec->app_id, (uint32_t)strtoul(path[2], NULL, 10), gid) != 0)
                    return -1;
            } else if (depth == 2 && strcmp(path[0], "appinfo") == 0 &&
                       strcmp(path[1], "common") == 0 && strcmp(key, "parent") == 0) {
                rec->parent = (uint32_t)strtoul(val, NULL, 10);
            }
            break;
        }
        case 2: {
            uint32_t v;
            if (p + 4 > end || rd_u32(r, p, &v) != 0) return -1;
            p += 4;
            if (depth == 2 && strcmp(path[0], "appinfo") == 0 &&
                strcmp(path[1], "common") == 0 && strcmp(key, "parent") == 0)
                rec->parent = v;
            break;
        }
        case 7:
            if (p + 8 > end) return -1;
            p += 8;
            break;
        default:
            return -1;     // unknown type: bail rather than misparse
        }
    }
    return -1;             // ran off the end of the entry
}

int sx_appinfo_family_manifests(const char *path, uint32_t app_id,
                                int (*keep)(uint32_t, void *), void *ctx,
                                sx_appinfo_manifest_t **out, int *out_n,
                                uint32_t *out_root) {
    if (!path || !out || !out_n) return -1;
    *out = NULL; *out_n = 0;
    if (out_root) *out_root = 0;

    size_t len = 0;
    uint8_t *data = sx_slurp_file(path, &len);
    if (!data) return -1;

    reader_t r = { .d = data, .len = len };
    app_rec_t *apps = NULL;
    int napps = 0, capps = 0;
    mvec_t all = {0};
    int rc = -1;

    uint32_t magic;
    if (rd_u32(&r, 0, &magic) != 0) goto done;
    size_t p;
    if (magic == APPINFO_V29) {
        r.v29 = 1;
        if (load_string_table(&r) != 0) goto done;
        p = 16;
    } else if (magic == APPINFO_V28) {
        p = 8;
    } else {
        goto done;
    }

    for (;;) {
        uint32_t aid, size;
        if (rd_u32(&r, p, &aid) != 0) goto done;
        if (aid == 0) break;
        if (rd_u32(&r, p + 4, &size) != 0) goto done;
        size_t body = p + 8;
        size_t end = body + size;
        if (size < ENTRY_META || end > len) goto done;

        if (napps >= capps) {
            int nc = capps ? capps * 2 : 1024;
            app_rec_t *na = realloc(apps, (size_t)nc * sizeof(*na));
            if (!na) goto done;
            apps = na; capps = nc;
        }
        app_rec_t *rec = &apps[napps++];
        rec->app_id = aid;
        rec->parent = 0;
        rec->first = all.n;
        if (walk_app(&r, body + ENTRY_META, end, rec, &all) != 0) goto done;
        rec->count = all.n - rec->first;
        p = end;
    }

    uint32_t root = app_id;
    for (int i = 0; i < napps; i++) {
        if (apps[i].app_id == app_id) {
            if (apps[i].parent) root = apps[i].parent;
            break;
        }
    }

    mvec_t fam = {0};
    for (int i = 0; i < napps; i++) {
        if (apps[i].app_id != root && apps[i].parent != root) continue;
        if (keep && !keep(apps[i].app_id, ctx)) continue;
        for (int j = 0; j < apps[i].count; j++) {
            sx_appinfo_manifest_t *e = &all.v[apps[i].first + j];
            if (mvec_push(&fam, e->app_id, e->depot_id, e->gid) != 0) {
                free(fam.v);
                goto done;
            }
        }
    }
    *out = fam.v;
    *out_n = fam.n;
    if (out_root) *out_root = root;
    rc = 0;

done:
    free(all.v);
    free(apps);
    free((void *)r.strs);
    free(data);
    return rc;
}
