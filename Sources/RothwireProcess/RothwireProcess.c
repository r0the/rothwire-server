#include "RothwireProcess.h"

#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdlib.h>
#include <sys/resource.h>
#include <unistd.h>

#define RW_MAX_OUTPUT_BYTES (1024 * 1024)

static int redirect_fd(int fd, int target) {
    if (fd < 0) {
        return -1;
    }
    if (fd != target) {
        if (dup2(fd, target) < 0) {
            close(fd);
            return -1;
        }
        close(fd);
    }
    return 0;
}

int rw_spawn(const char *path,
             char *const argv[],
             const char *stdin_path,
             const char *stdout_path,
             const char *stderr_path,
             pid_t *pid_out) {
    pid_t pid = fork();
    if (pid < 0) {
        return -1;
    }
    if (pid == 0) {
        if (setpgid(0, 0) < 0) {
            _exit(126);
        }
        struct rlimit limit = { RW_MAX_OUTPUT_BYTES, RW_MAX_OUTPUT_BYTES };
        if (setrlimit(RLIMIT_FSIZE, &limit) < 0) {
            _exit(126);
        }

        int fd = stdin_path != NULL
            ? open(stdin_path, O_RDONLY)
            : open("/dev/null", O_RDONLY);
        if (redirect_fd(fd, STDIN_FILENO) < 0) {
            _exit(126);
        }
        fd = stdout_path != NULL
            ? open(stdout_path, O_WRONLY | O_CREAT | O_TRUNC, 0600)
            : open("/dev/null", O_WRONLY);
        if (redirect_fd(fd, STDOUT_FILENO) < 0) {
            _exit(126);
        }
        fd = stderr_path != NULL
            ? open(stderr_path, O_WRONLY | O_CREAT | O_TRUNC, 0600)
            : open("/dev/null", O_WRONLY);
        if (redirect_fd(fd, STDERR_FILENO) < 0) {
            _exit(126);
        }

        execv(path, argv);
        _exit(127);
    }

    *pid_out = pid;
    return 0;
}
