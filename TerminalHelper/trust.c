// Who is at the other end of a connection, by the code signature of the process itself.
#include "common.h"
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <dlfcn.h>

#ifndef TEAM_ID
#error TEAM_ID must be defined
#endif
#define OURS "anchor apple generic and certificate leaf[subject.OU] = \"" TEAM_ID "\" and identifier "
#ifdef RELEASE_PEER
#define SEALED " and !(entitlement[\"com.apple.security.get-task-allow\"] exists)"
#else
#define SEALED ""
#endif

/// Loaded at the first connection: most sessions never have one.
static bool signedAs(audit_token_t token, const char *requirement) {
    void *sec = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY);
    void *cf = dlopen("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation", RTLD_LAZY);
    if (!sec || !cf) return false;
#define FROM(lib, name) __typeof__(&name) name##_ = (__typeof__(&name))dlsym(lib, #name)
    FROM(sec, SecCodeCopyGuestWithAttributes);
    FROM(sec, SecRequirementCreateWithString);
    FROM(sec, SecCodeCheckValidity);
    FROM(cf, CFDataCreate);
    FROM(cf, CFDictionaryCreate);
    FROM(cf, CFStringCreateWithCString);
    FROM(cf, CFRelease);
    const CFStringRef *audit = dlsym(sec, "kSecGuestAttributeAudit");
    const CFDictionaryKeyCallBacks *keys = dlsym(cf, "kCFTypeDictionaryKeyCallBacks");
    const CFDictionaryValueCallBacks *values = dlsym(cf, "kCFTypeDictionaryValueCallBacks");
    if (!SecCodeCopyGuestWithAttributes_ || !SecRequirementCreateWithString_ || !SecCodeCheckValidity_ || !CFDataCreate_ ||
        !CFDictionaryCreate_ || !CFStringCreateWithCString_ || !CFRelease_ || !audit || !keys || !values)
        return false;
    CFDataRef data = CFDataCreate_(NULL, (const UInt8 *)&token, sizeof token);
    CFDictionaryRef who = CFDictionaryCreate_(NULL, (const void **)audit, (const void **)&data, 1, keys, values);
    CFStringRef text = CFStringCreateWithCString_(NULL, requirement, kCFStringEncodingUTF8);
    SecCodeRef code = NULL;
    SecRequirementRef must = NULL;
    bool ok = SecRequirementCreateWithString_(text, kSecCSDefaultFlags, &must) == errSecSuccess &&
              SecCodeCopyGuestWithAttributes_(NULL, who, kSecCSDefaultFlags, &code) == errSecSuccess &&
              SecCodeCheckValidity_(code, kSecCSDefaultFlags, must) == errSecSuccess;
    if (code) CFRelease_(code);
    if (must) CFRelease_(must);
    CFRelease_(text);
    CFRelease_(who);
    CFRelease_(data);
    return ok;
}

int trusted(int fd) {
    uid_t u;
    gid_t g;
    audit_token_t t;
    socklen_t n = sizeof t;
    if (getpeereid(fd, &u, &g) || u != getuid() || getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &t, &n)) return NOBODY;
#ifdef TESTING
    char path[PROC_PIDPATHINFO_MAXSIZE] = {0}, me[PROC_PIDPATHINFO_MAXSIZE] = {0}, app[PATH_MAX];
    if (proc_pidpath_audittoken(&t, path, sizeof path) > 0) {
        if (proc_pidpath(getpid(), me, sizeof me) > 0 && !strcmp(me, path)) return HELPER;
        const char *want = getenv("CLANGNOTCH_TERMINAL_APP");
        if (want && realpath(want, app) && !strcmp(app, path)) return APP;
    }
#endif
    if (signedAs(t, OURS "\"com.clangerror.ClangNotch\"" SEALED)) return APP;
    return signedAs(t, OURS "\"" HELPER_ID "\"" SEALED) ? HELPER : NOBODY;
}
