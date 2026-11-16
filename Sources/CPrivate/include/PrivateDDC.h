#pragma once
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <IOKit/IOKitLib.h>

NS_ASSUME_NONNULL_BEGIN
/// These entry points dynamically resolve Apple's optional private APIs.
BOOL MDDisplayGetBrightness(CGDirectDisplayID display, float *value);
BOOL MDDisplaySetBrightness(CGDirectDisplayID display, float value);

/// Create, use, and release these objects on the DDC serial queue.
@interface MDDDCService : NSObject
@property(nonatomic, readonly) uint64_t registryID;
@property(nonatomic, readonly) uint32_t vendorID;
@property(nonatomic, readonly) uint32_t productID;
@property(nonatomic, readonly) uint32_t serialNumber;
@property(nonatomic, readonly, copy) NSString *registryPath;
+ (NSArray<MDDDCService *> *)externalServices;
- (BOOL)getVCP:(uint8_t)code current:(uint16_t *)current maximum:(uint16_t *)maximum;
- (BOOL)setVCP:(uint8_t)code value:(uint16_t)value;
@end
NS_ASSUME_NONNULL_END
