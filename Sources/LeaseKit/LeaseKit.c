// Separate from AppKit, the input pipeline, and TCP. No shell, privilege or network access.
// Only an exact executable of this user can be owned. Recheck PID + start time before each signal.
#include "LeaseKit.h"
#include <libproc.h>
#include <mach/mach_time.h>
#include <signal.h>
#include <poll.h>
#include <string.h>
#include <unistd.h>
#include <sys/time.h>
#include <errno.h>
#include <stdlib.h>

#ifdef SP_FIXTURE
static int trusted(pid_t pid, const char* path) {
    (void)pid;
    return !strcmp(path, SP_FIXTURE);
}
#else
#include <pwd.h>
#include <stdio.h>
#include <Security/Security.h>
static int trusted(pid_t pid, const char* path) {
    char alt[PROC_PIDPATHINFO_MAXSIZE] = {0}, buf[8192];
    struct passwd entry, *result=NULL;
    if (getpwuid_r(getuid(), &entry, buf, sizeof(buf), &result)==0 && result)
        snprintf(alt,sizeof(alt),"%s/.codex/skydive/Skydive.app/Contents/MacOS/Skydive",entry.pw_dir);
    if (strcmp(path, "/Applications/ChatGPT.app/Contents/Resources/Skydive.app/Contents/MacOS/Skydive") && strcmp(path, alt)) return 0;
    CFNumberRef n=CFNumberCreate(NULL,kCFNumberIntType,&pid);
    const void* key=kSecGuestAttributePid;
    const void* val=n;
    CFDictionaryRef attrs=CFDictionaryCreate(NULL,&key,&val,1,&kCFTypeDictionaryKeyCallBacks,&kCFTypeDictionaryValueCallBacks);
    SecCodeRef guest=NULL;
    SecRequirementRef req=NULL;
    int valid=SecCodeCopyGuestWithAttributes(NULL,attrs,0,&guest)==errSecSuccess &&
              SecRequirementCreateWithString(CFSTR("identifier \"com.openai.sky.dive\" and anchor apple generic and certificate leaf[subject.OU] = \"2DC432GLL2\""),0,&req)==errSecSuccess &&
              SecCodeCheckValidity(guest,0,req)==errSecSuccess;
    if (guest) CFRelease(guest);
    if (req) CFRelease(req);
    CFRelease(n); CFRelease(attrs);
    return valid;
}
#endif
double sp_clock(void) {
    mach_timebase_info_data_t info;
    mach_timebase_info(&info);
    return (double)mach_continuous_time() * (double)info.numer / (double)info.denom / 1e9;
}
static SPIdentity identify(pid_t pid) {
    struct proc_bsdinfo info = {0};
    char path[PROC_PIDPATHINFO_MAXSIZE] = {0};
    if (pid > 1 && proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) == sizeof(info)
        && info.pbi_uid == getuid() && info.pbi_status != 5
        && proc_pidpath(pid, path, sizeof(path)) > 0 && trusted(pid, path))
        return (SPIdentity){pid, info.pbi_start_tvsec * 1000000ULL + info.pbi_start_tvusec};
    return (SPIdentity){0};
}
SPIdentity sp_current(void) {
    // Limit discovery to the signed application at the expected path.
    pid_t list[8192];
    int count = proc_listpids(PROC_UID_ONLY, getuid(), list, sizeof(list)) / (int)sizeof(pid_t);
    for (int i = 0; i < count; i++) {
        char name[256] = {0};
        if (proc_name(list[i], name, sizeof(name)) <= 0) continue;
        if (strcmp(name, "Skydive")) continue;
        SPIdentity match = identify(list[i]);
        if (match.pid) return match;
    }
    return (SPIdentity){0};
}
// If the process is still alive but cannot be inspected, never signal it or claim success.
int sp_matches(SPIdentity task) {
    if (task.pid <= 1 || !task.birth) return 0;
    SPIdentity live = identify(task.pid);
    if (live.pid) return live.birth == task.birth;
    if (kill(task.pid, 0) < 0 && errno == ESRCH) return 0;
    struct proc_bsdinfo info = {0};
    // Ask XNU to include an exited child whose parent has not yet reaped it.
    // In this state kill(pid,0) may succeed, although no code can still run.
    // A live but uninspectable PID must still yield "unknown".
    if (proc_pidinfo(task.pid, PROC_PIDTBSDINFO, 1, &info, sizeof(info)) == sizeof(info)) {
        uint64_t b = info.pbi_start_tvsec * 1000000ULL + info.pbi_start_tvusec;
        if (info.pbi_status == 5 || b != task.birth) return 0;
    }
    return -1;
}
// 0 = exited, 1 = forced and verified, 2 = unconfirmed.
int sp_finish(SPIdentity task) {
    for (int pass = 0; pass < 2; pass++) {
        int state = sp_matches(task);
        if (!state) return pass;
        if (state < 0) return 2;
        if (kill(task.pid, pass ? SIGKILL : SIGTERM) < 0 && errno != ESRCH) return 2;
        const double deadline = sp_clock() + (pass ? 1.5 : 0.6);
        do {
            if (sp_matches(task) == 0) return pass;
            usleep(20000);
        } while (sp_clock() < deadline);
    }
    return 2;
}
// Parent sends O immediately before the shortcut / deliberate takeover, then R only
// after acknowledgement of fresh displayed frames. EOF, timeout or S all mean STOP.
// New launches may materialise after the parent has already gone away.
int sp_watch(int input, int output, int limit, int pid, uint64_t birth) {
    signal(SIGPIPE, SIG_IGN);
    if (limit < 1 || limit > 3600 || pid < 0 || (pid && !birth)) return 4;
    SPIdentity task = {pid, birth};
    if (pid && sp_matches(task) != 1) return 4;
    if (!pid && sp_current().pid) return 4;
    struct pollfd fd = { .fd=input, .events=POLLIN };
    if (write(output, "A", 1) != 1) return 4;
    double now = sp_clock(), until = now + 3.0, end = now + limit, launch = 0;
    int armed = 0;
    for (;;) {
        int r = poll(&fd, 1, 80);
        now = sp_clock();
        if (r < 0 && errno == EINTR) continue;
        if (r < 0 || now >= until || now >= end) break;
        if (r > 0) {
            char commands[64];
            ssize_t n = read(input, commands, sizeof(commands));
            if (n <= 0) break;
            for (ssize_t i = 0; i < n; i++) {
                switch (commands[i]) {
                    case 'O':
                        if (armed) goto stop;
                        armed = 1; launch = now + 12.0;
                        break;
                    case 'R':
                        if (armed) until = now + 3.0;
                        break;
                    default: goto stop;
                }
            }
        }
        if (!armed) continue;
        if (!task.pid) {
            task = sp_current();
            if (!task.pid && now >= launch) break;
        } else if (sp_matches(task) != 1) break;
    }
stop:
    if (!armed) return 4;
    while (!task.pid && sp_clock() < launch) {
        task = sp_current();
        if (!task.pid) usleep(50000);
    }
    if (!task.pid) return 3;
    int result = sp_finish(task);
    if (sp_current().pid) return 2;
    return result;
}
