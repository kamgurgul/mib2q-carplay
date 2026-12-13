#ifndef CARPLAY_RENDER_LOG_H
#define CARPLAY_RENDER_LOG_H

#include <stdio.h>
#include <unistd.h>

/* Setup and transition diagnostics only. Frame counters live in the status file. */
#define render_debug(...)                                                                               \
    do {                                                                                                \
        if (access("/tmp/carplay_verbose", F_OK) == 0 || access("/mnt/app/carplay_verbose", F_OK) == 0) \
            fprintf(stderr, __VA_ARGS__);                                                               \
    } while (0)

#endif
