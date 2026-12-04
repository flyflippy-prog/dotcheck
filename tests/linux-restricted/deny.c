#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <stddef.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <linux/audit.h>
#include <linux/filter.h>
#include <linux/seccomp.h>
#include <sys/prctl.h>
#include <sys/syscall.h>

// Filter only the worker. The foreground .NET runtime must still be able to
// reap the worker itself when the test denies wait4.
__attribute__((constructor))
static void deny_worker_syscall(void)
{
    const char *mode = getenv("DOTCHECK_TEST_DENIAL");
    if (!mode)
        return;
    char command[4096];
    int file = open("/proc/self/cmdline", O_RDONLY | O_CLOEXEC);
    if (file < 0)
        _exit(64);
    ssize_t length = read(file, command, sizeof command);
    close(file);
    if (length <= 0)
        _exit(64);
    const char *first_end = memchr(command, '\0', length);
    if (!first_end)
        _exit(64);
    const char *argument_start = first_end + 1;
    const char *argument_end = memchr(argument_start, '\0', command + length - argument_start);
    if (!argument_end || strcmp(argument_start, "--internal-linux-worker"))
        return;

    int number, argument = 0, match = 0;
    unsigned denial = SECCOMP_RET_ERRNO | EPERM;
    if (!strcmp(mode, "wait4"))
        number = SYS_wait4;
    else if (!strcmp(mode, "wait4-eintr")) {
        number = SYS_wait4;
        denial = SECCOMP_RET_ERRNO | EINTR;
    } else if (!strcmp(mode, "pidfd-open"))
        number = SYS_pidfd_open;
    else if (!strcmp(mode, "pidfd-signal"))
        number = SYS_pidfd_send_signal;
    else if (!strcmp(mode, "subreaper")) {
        number = SYS_prctl;
        match = PR_SET_CHILD_SUBREAPER;
    } else if (!strcmp(mode, "setsid"))
        number = SYS_setsid;
    else if (!strcmp(mode, "handshake-eof")) {
        number = SYS_setsid;
        denial = SECCOMP_RET_KILL_PROCESS;
    } else if (!strcmp(mode, "late-sigkill")) {
        number = SYS_pidfd_send_signal;
        argument = 1;
        match = SIGKILL;
    } else
        _exit(64);

    // This filter stacks on top of Docker's default filter. Allow leaves the
    // existing policy in force and denies only the selected test operation.
    struct sock_filter code[] = {
        BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, arch)),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, AUDIT_ARCH_X86_64, 1, 0),
        BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_KILL_PROCESS),
        BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, nr)),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, number, 0, 3),
        BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, args) + 8 * argument),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, match, 0, match ? 1 : 0),
        BPF_STMT(BPF_RET | BPF_K, denial),
        BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ALLOW)
    };
    struct sock_fprog program = { sizeof code / sizeof code[0], code };
    if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) || prctl(PR_SET_SECCOMP, SECCOMP_MODE_FILTER, &program)) {
        perror("install test seccomp filter");
        _exit(65);
    }
}
