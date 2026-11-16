#pragma once
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

// Private CoreGraphics interfaces. Instantiate via NSClassFromString in the shim:
// referencing the classes directly would make their availability a launch requirement.
@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned int)width height:(unsigned int)height refreshRate:(double)refreshRate;
@end

@interface CGVirtualDisplayDescriptor : NSObject
@property(nonatomic, copy) NSString *name;
@property(nonatomic) unsigned int maxPixelsWide;
@property(nonatomic) unsigned int maxPixelsHigh;
@property(nonatomic) CGSize sizeInMillimeters;
@property(nonatomic) unsigned int vendorID;
@property(nonatomic) unsigned int productID;
@property(nonatomic) unsigned int serialNum;
@property(nonatomic, strong) dispatch_queue_t queue;
@property(nonatomic) CGPoint redPrimary;
@property(nonatomic) CGPoint greenPrimary;
@property(nonatomic) CGPoint bluePrimary;
@property(nonatomic) CGPoint whitePoint;
@end

@interface CGVirtualDisplaySettings : NSObject
@property(nonatomic) unsigned int hiDPI;
@property(nonatomic, copy) NSArray<CGVirtualDisplayMode *> *modes;
@end

@interface CGVirtualDisplay : NSObject
- (nullable instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@property(nonatomic, readonly) CGDirectDisplayID displayID;
@end

/// nil when all classes/selectors used by the shim are present.
FOUNDATION_EXPORT NSString * _Nullable MDVirtualDisplayUnavailableReason(void);
/// Returns a retained virtual display through ARC; releasing the last owner destroys it.
FOUNDATION_EXPORT NSObject * _Nullable MDCreateVirtualDisplay(
    NSString *name, uint32_t width, uint32_t height, double refreshRate,
    BOOL hiDPI, CGSize millimeters, uint32_t serial,
    NSArray<NSDictionary<NSString *, NSNumber *> *> *modes,
    uint32_t *displayID, NSString * _Nullable * _Nullable error);

NS_ASSUME_NONNULL_END
