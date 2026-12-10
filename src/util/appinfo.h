// Minimal reader for Steam's appcache/appinfo.vdf (v28 / v29)
#ifndef MACSTEAM_UTIL_APPINFO_H
#define MACSTEAM_UTIL_APPINFO_H

#include <stdint.h>
#include <stddef.h>

typedef struct {
    uint32_t app_id;     // app whose appinfo lists the depot
    uint32_t depot_id;
    uint64_t gid;        // public branch manifest id
} sx_appinfo_manifest_t;

// Collect the public manifests of `app_id`'s family: its root app (the
// app itself, or its common/parent for a DLC) plus every app whose parent
// is that root. `keep(app_id, ctx)` filters which apps are included.
// On success returns 0, sets *out (malloc'd, caller frees), *out_n and
// *out_root. Returns -1 if the file is missing, unsupported or malformed.
int sx_appinfo_family_manifests(const char *path, uint32_t app_id,
                                int (*keep)(uint32_t app_id, void *ctx), void *ctx,
                                sx_appinfo_manifest_t **out, int *out_n,
                                uint32_t *out_root);

#endif // MACSTEAM_UTIL_APPINFO_H
