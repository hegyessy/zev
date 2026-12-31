/* Model the observed child failure while its parent's group change is pending. */
#define _GNU_SOURCE
#include <errno.h>
#include <stdlib.h>
#include <sys/types.h>
#include <unistd.h>
#ifndef __APPLE__
#include <dlfcn.h>
#endif

static pid_t port_pid;

__attribute__((constructor))
static void remember_port_pid(void) { port_pid = getpid(); }

static int group_change(pid_t pid, pid_t group)
{
    if (getpid() != port_pid) {
        errno = EPERM;
        return -1;
    }
    if (pid > 0 && pid != port_pid) {
        usleep(200000);
        if (getenv("ZEV_TEST_DENY_PARENT_GROUP")) {
            errno = EPERM;
            return -1;
        }
    }
#ifdef __APPLE__
    return setpgid(pid, group);
#else
    static int (*real_setpgid)(pid_t, pid_t);
    if (!real_setpgid)
        real_setpgid = dlsym(RTLD_NEXT, "setpgid");
    return real_setpgid(pid, group);
#endif
}

#ifdef __APPLE__
__attribute__((used)) static struct { const void *replacement; const void *original; }
    interpose __attribute__((section("__DATA,__interpose"))) = {
        (const void *)group_change, (const void *)setpgid
    };
#else
int setpgid(pid_t pid, pid_t group) { return group_change(pid, group); }
#endif
