// The Blood program's native entry points: load the UI library (AppKit engine + SwiftUI) and hand over.
// The library sits in Contents/Frameworks inside the app, or next to the binary in a dev build.
#include <dlfcn.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

static void *ui_library(void) {
    static void *handle;
    if (handle) return handle;
    char exe[PATH_MAX];
    uint32_t size = sizeof exe;
    if (_NSGetExecutablePath(exe, &size) != 0) return NULL;
    char *slash = strrchr(exe, '/');
    if (!slash) return NULL;
    *slash = 0;
    const char *candidates[] = {"/../Frameworks/libMyScreenUI.dylib", "/libMyScreenUI.dylib"};
    for (size_t i = 0; i < sizeof candidates / sizeof candidates[0]; i++) {
        char path[PATH_MAX];
        snprintf(path, sizeof path, "%s%s", exe, candidates[i]);
        handle = dlopen(path, RTLD_NOW | RTLD_LOCAL);
        if (handle) return handle;
    }
    fprintf(stderr, "myscreen: couldn't load libMyScreenUI.dylib: %s\n", dlerror());
    return NULL;
}

void ms_app_run(void) {
    void *h = ui_library();
    void (*run)(void) = h ? (void (*)(void))dlsym(h, "msui_app_run") : NULL;
    if (run) run();
}

void ms_mcp_run(void) {
    void *h = ui_library();
    void (*run)(void) = h ? (void (*)(void))dlsym(h, "msui_mcp_run") : NULL;
    if (run) run();
}

int32_t ms_dev_selftest(const uint8_t *dir, size_t len) {
    void *h = ui_library();
    int32_t (*test)(const uint8_t *, size_t) = h ? (int32_t (*)(const uint8_t *, size_t))dlsym(h, "ms_dev_selftest_impl") : NULL;
    return test ? test(dir, len) : 99;
}

// The Blood core's exports, which the UI library finds with dlsym. Referencing them here keeps the
// linker from dropping them from the executable.
extern uint64_t ms_plan_frame_count(double, double);
extern int32_t ms_plan(const double *, size_t, const double *, size_t, double *, size_t);
extern uint64_t ms_plan_segments(const double *, size_t, const double *, size_t, double *, size_t);
extern int32_t ms_plan_with(const double *, size_t, const double *, size_t, const double *, size_t, double *, size_t);
extern uint64_t ms_idle_ranges(const double *, size_t, double, double, double *, size_t);
extern int32_t ms_layout(double, double, double, double, double, double *, size_t);
__attribute__((used)) static const void *const keep_blood_exports[] = {
    (const void *)ms_plan_frame_count, (const void *)ms_plan, (const void *)ms_plan_segments,
    (const void *)ms_plan_with, (const void *)ms_idle_ranges, (const void *)ms_layout};
