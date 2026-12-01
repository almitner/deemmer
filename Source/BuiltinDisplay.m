#import "BuiltinDisplay.h"
#import <dispatch/dispatch.h>
#import <dlfcn.h>
#import <math.h>
#import <stdlib.h>

// Resolve the private interface at runtime so external display control remains available
// on systems where DisplayServices or either brightness symbol is absent.
static int (*readLevel)(CGDirectDisplayID, float *);
static int (*writeLevel)(CGDirectDisplayID, float);

static void loadDisplayServices(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *library = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LOCAL | RTLD_LAZY);
        if (library) {
            readLevel = dlsym(library, "DisplayServicesGetBrightness");
            writeLevel = dlsym(library, "DisplayServicesSetBrightness");
        }
    });
}

CGDirectDisplayID FindBuiltinDisplay(void) {
    uint32_t count = 0;
    if (CGGetOnlineDisplayList(0, NULL, &count) != kCGErrorSuccess || !count) return 0;
    CGDirectDisplayID *ids = calloc(count, sizeof(*ids));
    if (!ids) return 0;
    CGDirectDisplayID builtin = 0;
    if (CGGetOnlineDisplayList(count, ids, &count) == kCGErrorSuccess) {
        for (uint32_t i = 0; i < count; i++) {
            if (CGDisplayIsBuiltin(ids[i]) && !CGDisplayIsAsleep(ids[i])) {
                builtin = ids[i];
                break;
            }
        }
    }
    free(ids);
    return builtin;
}

bool ReadBuiltinBrightness(CGDirectDisplayID display, float *value) {
    loadDisplayServices();
    return display && readLevel && writeLevel && readLevel(display, value) == 0 &&
        isfinite(*value) && *value >= 0 && *value <= 1;
}

bool SetBuiltinBrightness(CGDirectDisplayID display, float value) {
    loadDisplayServices();
    return display && display == FindBuiltinDisplay() && isfinite(value) && value >= 0 &&
        value <= 1 && writeLevel && writeLevel(display, value) == 0;
}
