#ifndef MACSTEAM_RELAUNCH_ENV_H
#define MACSTEAM_RELAUNCH_ENV_H

#include <stdlib.h>
#include <string.h>

// Return a newly allocated colon-separated list without our library. Keep
// other injectors in their original order so their child processes still work.
static inline char *sx_insert_without_library(const char *value, const char *library) {
    if (!value || !library) return NULL;
    char *result = malloc(strlen(value) + 1);
    if (!result) return NULL;

    size_t used = 0;
    size_t library_len = strlen(library);
    const char *part = value;
    while (*part) {
        const char *end = strchr(part, ':');
        if (!end) end = part + strlen(part);
        size_t length = (size_t)(end - part);
        if (length && !(length == library_len && memcmp(part, library, length) == 0)) {
            if (used) result[used++] = ':';
            memcpy(result + used, part, length);
            used += length;
        }
        part = *end ? end + 1 : end;
    }
    result[used] = '\0';
    return result;
}

#endif
