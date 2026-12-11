// Pure helper for license list injection: which configured packages are missing from a list
#ifndef MACSTEAM_FEATS_LICENSE_MERGE_H
#define MACSTEAM_FEATS_LICENSE_MERGE_H

#include <stdint.h>
#include "../steam_types.h"

// Writes the configured packages that are NOT already in `elements[0..count)` to
// `missing_out` (capacity `npkgs`), in config order, each at most once. Returns how many.
// NULL list entries are skipped. This is what makes injection idempotent: any list can
// be fed through it again (second license list, or both hooks seeing the same body)
// without duplicating a package.
static inline int sx_license_missing_packages(void *const *elements, int count,
                                              const int *pkgs, int npkgs,
                                              uint32_t *missing_out) {
    int n = 0;
    if (!pkgs || npkgs <= 0 || !missing_out) return 0;
    for (int i = 0; i < npkgs; i++) {
        uint32_t pkg = (uint32_t)pkgs[i];
        int present = 0;
        for (int j = 0; j < count && !present; j++) {
            const License_t *lic = (const License_t *)elements[j];
            if (lic && lic->packageId == pkg) present = 1;
        }
        for (int k = 0; k < n && !present; k++) {
            if (missing_out[k] == pkg) present = 1;
        }
        if (!present) missing_out[n++] = pkg;
    }
    return n;
}

#endif // MACSTEAM_FEATS_LICENSE_MERGE_H
