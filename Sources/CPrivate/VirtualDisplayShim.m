#import "include/PrivateVirtualDisplay.h"
#import <objc/runtime.h>

NSString *MDVirtualDisplayUnavailableReason(void) {
    NSDictionary<NSString *, NSArray<NSString *> *> *requirements = @{
        @"CGVirtualDisplay": @[@"initWithDescriptor:", @"applySettings:", @"displayID"],
        @"CGVirtualDisplayDescriptor": @[@"init", @"setName:", @"setMaxPixelsWide:", @"setMaxPixelsHigh:",
            @"setSizeInMillimeters:", @"setVendorID:", @"setProductID:", @"setSerialNum:", @"setQueue:",
            @"setRedPrimary:", @"setGreenPrimary:", @"setBluePrimary:", @"setWhitePoint:"],
        @"CGVirtualDisplaySettings": @[@"init", @"setHiDPI:", @"setModes:"],
        @"CGVirtualDisplayMode": @[@"initWithWidth:height:refreshRate:"]
    };
    for (NSString *name in requirements) {
        Class cls = NSClassFromString(name);
        if (!cls) return [NSString stringWithFormat:@"%@ is unavailable on this macOS version.", name];
        for (NSString *selector in requirements[name]) {
            if (!class_getInstanceMethod(cls, NSSelectorFromString(selector)))
                return [NSString stringWithFormat:@"%@ does not support %@.", name, selector];
        }
    }
    return nil;
}

NSObject *MDCreateVirtualDisplay(NSString *name, uint32_t width, uint32_t height, double refreshRate,
    BOOL hiDPI, CGSize millimeters, uint32_t serial,
    NSArray<NSDictionary<NSString *, NSNumber *> *> *modes, uint32_t *displayID, NSString **error) {
    *displayID = 0;
    NSString *unavailable = MDVirtualDisplayUnavailableReason();
    if (unavailable) { if (error) *error = unavailable; return nil; }
    @try {
        CGVirtualDisplayDescriptor *descriptor = [[NSClassFromString(@"CGVirtualDisplayDescriptor") alloc] init];
        descriptor.name = name;
        descriptor.maxPixelsWide = width;
        descriptor.maxPixelsHigh = height;
        descriptor.sizeInMillimeters = millimeters;
        descriptor.vendorID = 0x4D44; // MD; serial + product remain stable across launches.
        descriptor.productID = 1;
        descriptor.serialNum = serial;
        descriptor.queue = dispatch_get_main_queue();
        descriptor.redPrimary = CGPointMake(0.64, 0.33);
        descriptor.greenPrimary = CGPointMake(0.30, 0.60);
        descriptor.bluePrimary = CGPointMake(0.15, 0.06);
        descriptor.whitePoint = CGPointMake(0.3127, 0.3290);
        NSMutableArray *displayModes = [NSMutableArray array];
        for (NSDictionary *mode in modes) {
            CGVirtualDisplayMode *entry = [[NSClassFromString(@"CGVirtualDisplayMode") alloc]
                initWithWidth:[mode[@"width"] unsignedIntValue]
                height:[mode[@"height"] unsignedIntValue] refreshRate:refreshRate];
            if (entry) [displayModes addObject:entry];
        }
        CGVirtualDisplaySettings *settings = [[NSClassFromString(@"CGVirtualDisplaySettings") alloc] init];
        settings.hiDPI = hiDPI ? 1 : 0;
        settings.modes = displayModes;
        CGVirtualDisplay *display = [[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:descriptor];
        if (!display || ![display applySettings:settings] || display.displayID == 0) {
            if (error) *error = @"CoreGraphics could not create or configure the virtual screen.";
            return nil;
        }
        *displayID = display.displayID;
        return display;
    } @catch (NSException *exception) {
        if (error) *error = [NSString stringWithFormat:@"Virtual screen API failed: %@", exception.reason];
        return nil;
    }
}
