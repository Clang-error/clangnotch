// A launchd daemon that sets the energy mode and keeps a closed Mac awake, by fixed `pmset`
// commands run as root. What it accepts is kept small:
// - only a caller signed by this team with the app's identifier (XPC checks the requirement
//   against the running process). A release build also refuses a caller that allows a debugger
//   (get-task-allow): attaching to it would be a way to send messages as ClangNotch. The app
//   has the hardened runtime and no DYLD exceptions, so nothing can be loaded into it either;
// - only a mode number 0, 1 or 2 and two flags, or one flag to keep the Mac awake. Every word it runs is a fixed string here;
//   nothing from the message reaches the command line.
// It exits 20 s after the last message; launchd starts it again on the next one.
// `disablesleep` outlives a restart, so it is on only while a caller that asked stays connected.
// AWAKE_MARK says this helper turned it on: another app's is left alone, and one left behind by a
// crash is turned off by the next helper.
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <sys/wait.h>
#include <unistd.h>
#include <xpc/xpc.h>

#ifndef TEAM_ID
#error TEAM_ID must be defined
#endif

#ifndef LABEL  // overridden only to run an attack test as a user agent
#define LABEL "com.clangerror.ClangNotch.EnergyHelper"
#endif
#ifndef PMSET  // these two are overridden only by tests/energy_helper_checks.c
#define PMSET "/usr/bin/pmset"
#define AWAKE_MARK "/var/db/com.clangerror.ClangNotch.EnergyHelper.awake"
#endif
#define DEVELOPER_REQUIREMENT "anchor apple generic and identifier \"com.clangerror.ClangNotch\" and certificate leaf[subject.OU] = \"" TEAM_ID "\""
#ifdef RELEASE_PEER
#define REQUIREMENT DEVELOPER_REQUIREMENT " and !(entitlement[\"com.apple.security.get-task-allow\"] exists)"
#else
#define REQUIREMENT DEVELOPER_REQUIREMENT
#endif

static dispatch_source_t idle;

static void keep_alive(void) {
    dispatch_source_set_timer(idle, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC), DISPATCH_TIME_FOREVER, NSEC_PER_SEC);
}

static bool run(const char *const argv[]) {
    char *const env[] = { NULL };
    pid_t pid;
    if (posix_spawn(&pid, argv[0], NULL, NULL, (char *const *)argv, env) != 0) return false;
    int status;
    while (waitpid(pid, &status, 0) < 0) {
        if (errno != EINTR) return false;
    }
    return WIFEXITED(status) && WEXITSTATUS(status) == 0;
}

static bool set_mode(int64_t mode, bool three_way, bool high_power) {
    static const char *const digits[] = { "0", "1", "2" };
    if (mode < 0 || mode > 2) return false;
    if (three_way) {
        const char *const argv[] = { PMSET, "-a", "powermode", digits[mode], NULL };
        return run(argv);
    }
    const char *low = mode == 1 ? "1" : "0";
    if (high_power) {
        const char *const argv[] = { PMSET, "-a", "lowpowermode", low, "highpowermode", mode == 2 ? "1" : "0", NULL };
        return run(argv);
    }
    if (mode == 2) return false;
    const char *const argv[] = { PMSET, "-a", "lowpowermode", low, NULL };
    return run(argv);
}

static bool owns_awake;
static int holders;

#ifndef SLEEP_DISABLED
static bool sleep_disabled(void) {
    io_registry_entry_t root = IORegistryEntryFromPath(kIOMainPortDefault, kIOPowerPlane ":/IOPowerConnection/IOPMrootDomain");
    if (!root) return false;
    CFTypeRef value = IORegistryEntryCreateCFProperty(root, CFSTR("SleepDisabled"), kCFAllocatorDefault, 0);
    IOObjectRelease(root);
    bool on = value && CFEqual(value, kCFBooleanTrue);
    if (value) CFRelease(value);
    return on;
}
#define SLEEP_DISABLED sleep_disabled
#endif

static bool disable_sleep(bool on) {
    const char *const argv[] = { PMSET, "-a", "disablesleep", on ? "1" : "0", NULL };
    return run(argv);
}

static bool allow_sleep(void) {
    if (!owns_awake) return true;
    if (!disable_sleep(false)) return false;
    unlink(AWAKE_MARK);
    owns_awake = false;
    return true;
}

static bool hold(bool *holding) {
    if (!SLEEP_DISABLED()) {
        int mark = open(AWAKE_MARK, O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0600);
        if (mark < 0) return false;
        close(mark);
        owns_awake = true;
        if (!disable_sleep(true)) {
            allow_sleep();
            return false;
        }
    }
    if (!*holding) holders++;
    *holding = true;
    return true;
}

static bool drop(bool *holding) {
    if (*holding) holders--;
    *holding = false;
    return holders > 0 || allow_sleep();
}

static void leave(void) {
    allow_sleep();
    exit(0);
}

static void handle(xpc_connection_t peer, xpc_object_t message, bool *holding) {
    if (xpc_get_type(message) != XPC_TYPE_DICTIONARY) {  // errors, a rejected signature too
        if (*holding) {
            drop(holding);
            keep_alive();
        }
        return;
    }
    keep_alive();
    xpc_object_t awake = xpc_dictionary_get_value(message, "keepAwake");
    bool ok = awake ? (xpc_get_type(awake) == XPC_TYPE_BOOL && (xpc_bool_get_value(awake) ? hold(holding) : drop(holding)))
            : set_mode(xpc_dictionary_get_int64(message, "mode"),
                       xpc_dictionary_get_bool(message, "threeWay"),
                       xpc_dictionary_get_bool(message, "highPower"));
    xpc_object_t reply = xpc_dictionary_create_reply(message);
    if (!reply) return;
    xpc_dictionary_set_bool(reply, "ok", ok);
    xpc_connection_send_message(peer, reply);
    xpc_release(reply);
}

int main(void) {
    idle = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(idle, ^{
        if (holders > 0) keep_alive();
        else leave();
    });
    keep_alive();
    dispatch_resume(idle);

    owns_awake = access(AWAKE_MARK, F_OK) == 0;
    signal(SIGTERM, SIG_IGN);
    dispatch_source_t quit = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(quit, ^{ leave(); });
    dispatch_resume(quit);

    xpc_connection_t listener = xpc_connection_create_mach_service(LABEL, dispatch_get_main_queue(), XPC_CONNECTION_MACH_SERVICE_LISTENER);
    xpc_connection_set_event_handler(listener, ^(xpc_object_t peer) {
        if (xpc_get_type(peer) != XPC_TYPE_CONNECTION) return;
        xpc_connection_t connection = (xpc_connection_t)peer;
        if (xpc_connection_set_peer_code_signing_requirement(connection, REQUIREMENT) != 0) {
            xpc_connection_cancel(connection);
            return;
        }
        __block bool holding = false;
        xpc_connection_set_event_handler(connection, ^(xpc_object_t message) { handle(connection, message, &holding); });
        xpc_connection_resume(connection);
    });
    xpc_connection_resume(listener);
    dispatch_main();
}
