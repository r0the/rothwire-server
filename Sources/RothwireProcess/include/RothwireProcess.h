#ifndef ROTHWIRE_PROCESS_H
#define ROTHWIRE_PROCESS_H

#include <sys/types.h>

#ifdef __cplusplus
extern "C" {
#endif

int rw_spawn(const char *path,
             char *const argv[],
             const char *stdin_path,
             const char *stdout_path,
             const char *stderr_path,
             pid_t *pid_out);

#ifdef __cplusplus
}
#endif

#endif
