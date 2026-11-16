#pragma once
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <IOKit/IOKitLib.h>

#include <dlfcn.h>

typedef struct {
    uint32_t modeNumber, flags, width, height, depth;
    uint8_t unknown[170];
    uint16_t frequency;
    uint8_t moreUnknown[16];
    float density;
} MDPrivateDisplayMode;

static inline int MDPrivateModeCount(CGDirectDisplayID display) {
    CGError (*function)(CGDirectDisplayID, int *) = dlsym(RTLD_DEFAULT, "CGSGetNumberOfDisplayModes");
    if (!dlsym(RTLD_DEFAULT, "CGSGetDisplayModeDescriptionOfLength") ||
        !dlsym(RTLD_DEFAULT, "CGSGetCurrentDisplayMode") ||
        !dlsym(RTLD_DEFAULT, "CGSConfigureDisplayMode")) return 0;
    int count = 0;
    if (!function || function(display, &count) != kCGErrorSuccess) return 0;
    return count >= 0 && count <= 4096 ? count : 0;
}
static inline bool MDPrivateModeDescription(CGDirectDisplayID display, int index, MDPrivateDisplayMode *mode) {
    CGError (*function)(CGDirectDisplayID, int, MDPrivateDisplayMode *, int) = dlsym(RTLD_DEFAULT, "CGSGetDisplayModeDescriptionOfLength");
    if (!function) return false;
    *mode = (MDPrivateDisplayMode){0};
    if (function(display, index, mode, sizeof(*mode)) != kCGErrorSuccess) return false;
    return mode->width > 0 && mode->height > 0 && mode->width < 32768 && mode->height < 32768 && mode->density >= 1 && mode->density <= 4;
}
static inline int MDPrivateCurrentMode(CGDirectDisplayID display) {
    CGError (*function)(CGDirectDisplayID, int *) = dlsym(RTLD_DEFAULT, "CGSGetCurrentDisplayMode");
    int index = -1;
    return function && function(display, &index) == kCGErrorSuccess ? index : -1;
}
static inline CGError MDPrivateConfigureMode(CGDisplayConfigRef config, CGDirectDisplayID display, int index) {
    CGError (*function)(CGDisplayConfigRef, CGDirectDisplayID, int) = dlsym(RTLD_DEFAULT, "CGSConfigureDisplayMode");
    return function ? function(config, display, index) : kCGErrorNotImplemented;
}
