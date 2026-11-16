#import "PrivateDisplayMetadata.h"
#import <dlfcn.h>
NSDictionary<NSString *, id> *MDDisplayMetadata(CGDirectDisplayID display) {
    static CFDictionaryRef (*copyInfo)(CGDirectDisplayID);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *handle = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_LAZY | RTLD_LOCAL);
        if (handle) copyInfo = dlsym(handle, "CoreDisplay_DisplayCreateInfoDictionary");
    });
    return copyInfo ? CFBridgingRelease(copyInfo(display)) ?: @{} : @{};
}
