// License injection
#include "license.h"
#include "license_merge.h"
#include "../config/config.h"
#include "../core/session.h"
#include "../constants.h"
#include "../util/log.h"
#include <string.h>
#include <stdlib.h>
#include <stdint.h>
#include <stdatomic.h>

// Count of license lists that went through injection, for logging only. Injection itself
// is stateless: each list is checked for the configured packages, so every list Steam
// receives (CM reconnect, claimed free game, ...) keeps them. Both hooks run on Steam's
// message-handling path and can see the same body; dedup is by list content, not a flag.
static _Atomic uint32_t g_license_lists_seen = 0;

static uint8_t g_empty_country_str[24] = {0};

#define BODY_RPF_CURSIZE   0x20
#define BODY_RPF_TOTSIZE   0x24
#define BODY_RPF_REP       0x28
#define REP_ELEMENTS_OFF   0x08

static uint32_t sx_injected_license_owner_id(void) {
    uint32_t acct = sx_session_account_id();
    return acct ? acct : LICENSE_OWNER_ID_FALLBACK;
}

static void fill_injected_license(void *new_lic, uint32_t pkg) {
    License_t *lic = (License_t *)new_lic;
    // NULL or Steam will free it.
    lic->arena = NULL;
    // Without this the license path derefs garbage.
    lic->countryStr      = g_empty_country_str;
    lic->packageId       = pkg;
    lic->timeCreated     = FAKE_PURCHASE_TIME;
    lic->timeNextProcess = 0;
    lic->minuteLimit     = 0;
    lic->minutesUsed     = 0;
    lic->paymentMethod   = FAKE_PAYMENT_METHOD;
    lic->flags           = 0;
    lic->licenseType     = FAKE_LICENSE_TYPE;
    lic->territoryCode   = 0;
    lic->changeNumber    = FAKE_CHANGE_NUMBER;
    lic->ownerId         = sx_injected_license_owner_id();
}

static void *clone_injected_license(const void *template_lic, uint32_t pkg) {
    void *new_lic = malloc(LIC_OBJ_SIZE_FALLBACK);
    if (!new_lic) return NULL;
    memcpy(new_lic, template_lic, LIC_OBJ_SIZE_FALLBACK);
    fill_injected_license(new_lic, pkg);
    return new_lic;
}

// Returns the number of licenses added (0 if the list already had every configured package).
static int inject_licenses_into_body(void *body, const char *where) {
    sx_config_t *g_cfg = sx_config_current;
    if (!g_cfg || g_cfg->pkg_count == 0) return 0;

    uint8_t *b = (uint8_t *)body;
    int32_t cur_size   = *(int32_t *)(b + BODY_RPF_CURSIZE);
    int32_t tot_size   = *(int32_t *)(b + BODY_RPF_TOTSIZE);
    void   *rep        = *(void **)(b + BODY_RPF_REP);

    if (!rep || cur_size <= 0) {
        SX_WARN("%s: license list empty or no rep (cur=%d rep=%p)", where, cur_size, rep);
        return 0;
    }

    uint8_t *rep_bytes = (uint8_t *)rep;
    void **elements = (void **)(rep_bytes + REP_ELEMENTS_OFF);

    SX_LOG("%s: EMsg 780. %d licenses, capacity=%d, rep=%p, objsize=%d",
           where, cur_size, tot_size, rep, LIC_OBJ_SIZE_FALLBACK);

    void *template_lic = elements[0];
    if (!template_lic) {
        SX_WARN("%s: License[0] is NULL, cannot clone", where);
        return 0;
    }

    // Only add what this list lacks. Without this a list that already carries the
    // packages (our own earlier injection into the same body) would get duplicates.
    int npkgs = g_cfg->pkg_count;
    uint32_t *missing = malloc((size_t)npkgs * sizeof(uint32_t));
    if (!missing) {
        SX_ERR("%s: malloc for package list failed", where);
        return 0;
    }
    int to_inject = sx_license_missing_packages((void *const *)elements, cur_size,
                                                g_cfg->package_ids, npkgs, missing);
    if (to_inject == 0) {
        SX_LOG("%s: list (%d licenses) already has all %d configured package(s), nothing to inject",
               where, cur_size, npkgs);
        free(missing);
        return 0;
    }

    int new_total = cur_size + to_inject;

    if (new_total > tot_size) {
        size_t new_rep_size = REP_ELEMENTS_OFF + (size_t)new_total * sizeof(void *);
        void *new_rep = malloc(new_rep_size);
        if (!new_rep) {
            SX_ERR("%s: malloc(%zu) for new Rep failed", where, new_rep_size);
            free(missing);
            return 0;
        }
        memset(new_rep, 0, new_rep_size);
        memcpy((uint8_t *)new_rep + REP_ELEMENTS_OFF,
               (uint8_t *)rep + REP_ELEMENTS_OFF,
               (size_t)cur_size * sizeof(void *));
        *(int32_t *)new_rep = (int32_t)cur_size;
        *(void **)(b + BODY_RPF_REP) = new_rep;

        rep = new_rep;
        rep_bytes = (uint8_t *)new_rep;
        elements = (void **)(rep_bytes + REP_ELEMENTS_OFF);
        tot_size = new_total;

        SX_LOG("%s: grew Rep array to capacity %d (allocated_size=%d)",
               where, new_total, cur_size);
    }

    int injected = 0;
    for (int i = 0; i < to_inject; i++) {
        uint32_t pkg = missing[i];

        void *new_lic = clone_injected_license(template_lic, pkg);
        if (!new_lic) {
            SX_ERR("%s: malloc(%d) for License clone failed", where, LIC_OBJ_SIZE_FALLBACK);
            continue;
        }

        elements[cur_size + injected] = new_lic;
        injected++;

        SX_LOG("%s: injected License for package %u (clone @ %p)", where, pkg, new_lic);
    }
    free(missing);

    *(int32_t *)(b + BODY_RPF_CURSIZE) = cur_size + injected;
    // total_size_ must match the actual Rep capacity or Steam's next grow goes OOB.
    if (tot_size > *(int32_t *)(b + BODY_RPF_TOTSIZE))
        *(int32_t *)(b + BODY_RPF_TOTSIZE) = tot_size;

    atomic_fetch_add(&g_license_lists_seen, 1);
    SX_LOG("%s: license injection complete (list #%u). %d added, count %d -> %d",
           where, (unsigned)atomic_load(&g_license_lists_seen), injected,
           cur_size, cur_size + injected);
    return injected;
}

void sx_license_inject_from_packet(CProtoBufMsg_t *msg) {
    sx_config_t *g_cfg = sx_config_current;
    if (!g_cfg || g_cfg->pkg_count == 0)
        return;

    uint32_t emsg = msg->eMsg & EMSG_MASK;

    if (emsg != EMSG_CLIENT_LICENSE_LIST)
        return;

    void *body = msg->body;
    if (!body) {
        SX_WARN("InitFromPacket: EMsg 780 but body is NULL");
        return;
    }

    SX_LOG("InitFromPacket: intercepted EMsg 780 (ClientLicenseList), body=%p", body);

    inject_licenses_into_body(body, "InitFromPacket");
}

void sx_license_handle_list(void *body) {
    sx_config_t *g_cfg = sx_config_current;

    if (body && g_cfg && g_cfg->pkg_count > 0) {
        SX_LOG("HandleLicenseList: checking %d configured package(s) against genuine body",
               g_cfg->pkg_count);
        inject_licenses_into_body(body, "HandleLicenseList");
    }
}
