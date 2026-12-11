#include "hooks/relaunch_env.h"

#include <assert.h>
#include <string.h>

static void check(const char *input, const char *expected) {
    const char *ours = "/Applications/Steam.app/Contents/MacOS/macsteam.dylib";
    char *actual = sx_insert_without_library(input, ours);
    assert(actual && strcmp(actual, expected) == 0);
    free(actual);
}

int main(void) {
    const char *ours = "/Applications/Steam.app/Contents/MacOS/macsteam.dylib";
    check(ours, "");
    check("/Applications/Steam.app/Contents/MacOS/notproton.dylib", "/Applications/Steam.app/Contents/MacOS/notproton.dylib");
    check("/Applications/Steam.app/Contents/MacOS/macsteam.dylib:/Applications/Steam.app/Contents/MacOS/notproton.dylib", "/Applications/Steam.app/Contents/MacOS/notproton.dylib");
    check("/tmp/other.dylib:/Applications/Steam.app/Contents/MacOS/macsteam.dylib:/tmp/shim.dylib", "/tmp/other.dylib:/tmp/shim.dylib");
    check("/tmp/macsteam.dylib:/tmp/shim.dylib", "/tmp/macsteam.dylib:/tmp/shim.dylib");
    return 0;
}
