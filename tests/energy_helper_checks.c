// The awake part of the root helper, with a stand-in for pmset and for the system's setting.
#include <assert.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>

static bool disabled(void);
#define TEAM_ID "TEST"
#define PMSET getenv("FAKE_PMSET")
#define AWAKE_MARK getenv("FAKE_MARK")
#define SLEEP_DISABLED disabled
#define main helper_main
#include "../EnergyHelper/ClangNotchEnergyHelper.c"
#undef main

static bool disabled(void) {
    FILE *file = fopen(getenv("FAKE_STATE"), "r");
    if (!file) return false;
    char text[64] = "";
    fgets(text, sizeof text, file);
    fclose(file);
    return strstr(text, "disablesleep 1") != NULL;
}

static bool marked(void) { return access(AWAKE_MARK, F_OK) == 0; }

int main(void) {
    idle = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_resume(idle);
    bool a = false, b = false;
    assert(hold(&a) && disabled() && marked() && holders == 1);
    assert(hold(&a) && holders == 1);
    assert(hold(&b) && holders == 2);
    assert(drop(&a) && disabled());
    assert(drop(&b) && !disabled() && !marked() && holders == 0);
    assert(drop(&b) && holders == 0);

    // Another app turned it on: left on.
    assert(disable_sleep(true) && hold(&a) && !marked());
    assert(drop(&a) && disabled());

    // That app ended meanwhile: asked again, it is ours.
    assert(hold(&a) && disable_sleep(false) && hold(&a) && disabled() && marked() && holders == 1);

    // A lost connection, then one that never asked.
    handle(NULL, (xpc_object_t)XPC_ERROR_CONNECTION_INVALID, &a);
    assert(!disabled() && !marked() && holders == 0);
    handle(NULL, (xpc_object_t)XPC_ERROR_CONNECTION_INVALID, &a);
    assert(holders == 0);

    // Left behind by a crash.
    assert(disable_sleep(true));
    owns_awake = true;
    assert(drop(&a) && !disabled() && !owns_awake);

    setenv("FAKE_PMSET", "/usr/bin/false", 1);
    assert(!hold(&a) && holders == 0 && !a);
    puts("energy_helper_checks: all passed");
}
