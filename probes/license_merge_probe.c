// Probe for sx_license_missing_packages (src/feats/license_merge.h)
#include "feats/license_merge.h"
#include <stdio.h>
#include <string.h>

static int g_fail = 0;
#define CHECK(c) do { if (!(c)) { printf("FAIL line %d: %s\n", __LINE__, #c); g_fail++; } } while (0)

static void make_lic(License_t *l, uint32_t pkg) { memset(l, 0, sizeof *l); l->packageId = pkg; }

int main(void) {
    License_t a, b, c;
    make_lic(&a, 100); make_lic(&b, 200); make_lic(&c, 20200);
    void *list[] = { &a, &b };
    uint32_t out[8];

    // Fresh list: the configured package is missing, so it is injected.
    int pk[] = { 20200 };
    CHECK(sx_license_missing_packages(list, 2, pk, 1, out) == 1 && out[0] == 20200);

    // Same list after injection (second pass / second hook): nothing to add.
    void *with[] = { &a, &b, &c };
    CHECK(sx_license_missing_packages(with, 3, pk, 1, out) == 0);

    // Some present, some not; config order kept, duplicates in config collapsed.
    int pk2[] = { 200, 7, 20200, 7, 9 };
    CHECK(sx_license_missing_packages(list, 2, pk2, 5, out) == 3);
    CHECK(out[0] == 7 && out[1] == 20200 && out[2] == 9);

    // NULL entries in the list are skipped, not dereferenced.
    void *holes[] = { NULL, &a, NULL };
    CHECK(sx_license_missing_packages(holes, 3, pk, 1, out) == 1);

    // Degenerate inputs.
    CHECK(sx_license_missing_packages(list, 2, pk, 0, out) == 0);
    CHECK(sx_license_missing_packages(list, 2, NULL, 1, out) == 0);
    CHECK(sx_license_missing_packages(list, 0, pk, 1, out) == 1);

    if (g_fail) { printf("license_merge_probe: %d failure(s)\n", g_fail); return 1; }
    printf("license_merge_probe: ok\n");
    return 0;
}
