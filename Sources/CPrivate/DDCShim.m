#import "PrivateDDC.h"
#import <dlfcn.h>
#import <unistd.h>
#import <mach/mach_time.h>
#import <os/log.h>

// Never link these symbols: missing APIs must disable a capability, not app launch.
typedef CFTypeRef (*MDAVCreate)(CFAllocatorRef, io_service_t);
typedef IOReturn (*MDAVI2C)(CFTypeRef, uint32_t, uint32_t, void *, uint32_t);
static MDAVCreate avCreate;
static MDAVI2C avRead, avWrite;
static int (*brightnessGet)(CGDirectDisplayID, float *);
static int (*brightnessSet)(CGDirectDisplayID, float);
static void MDLoadAPIs(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *io = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY | RTLD_LOCAL);
        if (io) {
            avCreate = (MDAVCreate)dlsym(io, "IOAVServiceCreateWithService");
            avRead = (MDAVI2C)dlsym(io, "IOAVServiceReadI2C");
            avWrite = (MDAVI2C)dlsym(io, "IOAVServiceWriteI2C");
        }
        void *ds = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY | RTLD_LOCAL);
        if (ds) {
            brightnessGet = dlsym(ds, "DisplayServicesGetBrightness");
            brightnessSet = dlsym(ds, "DisplayServicesSetBrightness");
        }
    });
}
BOOL MDDisplayGetBrightness(CGDirectDisplayID display, float *value) {
    MDLoadAPIs();
    return brightnessGet && brightnessSet && brightnessGet(display, value) == 0;
}
BOOL MDDisplaySetBrightness(CGDirectDisplayID display, float value) {
    MDLoadAPIs();
    return brightnessSet && brightnessSet(display, fmaxf(0, fminf(1, value))) == 0;
}

static NSDictionary *MDProperties(io_registry_entry_t entry) {
    CFMutableDictionaryRef properties = NULL;
    if (IORegistryEntryCreateCFProperties(entry, &properties, kCFAllocatorDefault, 0) != KERN_SUCCESS) return @{};
    return CFBridgingRelease(properties);
}
static NSString *MDPath(io_registry_entry_t entry) {
    io_string_t path;
    return IORegistryEntryGetPath(entry, kIOServicePlane, path) == KERN_SUCCESS ? @(path) : @"";
}
static uint32_t MDNumber(NSDictionary *dictionary, NSArray<NSString *> *keys) {
    for (NSString *key in keys) {
        id value = dictionary[key];
        if ([value respondsToSelector:@selector(unsignedIntValue)]) return [value unsignedIntValue];
    }
    return 0;
}
static NSDictionary *MDProductAttributes(NSDictionary *dictionary) {
    id attributes = dictionary[@"ProductAttributes"];
    if ([attributes isKindOfClass:NSDictionary.class]) return attributes;
    id display = dictionary[@"DisplayAttributes"];
    if ([display isKindOfClass:NSDictionary.class]) {
        NSDictionary *found = MDProductAttributes(display);
        if (found.count) return found;
    }
    for (id value in dictionary.allValues) {
        if ([value isKindOfClass:NSDictionary.class]) {
            NSDictionary *found = MDProductAttributes(value);
            if (found.count) return found;
        }
    }
    return @{};
}
static NSString *MDDisplayToken(NSString *path) {
    // AppleCLCD2 and the DCP proxy can be in separate registry branches. The
    // endpoint name (e.g. dispext0:dcpav-service-epic:0) identifies its sibling
    // dispext0@... framebuffer even when their common parent is only arm-io.
    static NSRegularExpression *pattern;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ pattern = [NSRegularExpression regularExpressionWithPattern:@"^(disp|dispext)[0-9]+(?=[:@]|$)" options:0 error:NULL]; });
    for (NSString *component in [[path componentsSeparatedByString:@"/"] reverseObjectEnumerator]) {
        NSTextCheckingResult *match = [pattern firstMatchInString:component options:0 range:NSMakeRange(0, component.length)];
        if (match) return [component substringWithRange:match.range];
    }
    return @"";
}
static NSDictionary *MDIdentity(io_registry_entry_t entry) {
    NSDictionary *properties = MDProperties(entry);
    NSDictionary *product = MDProductAttributes(properties);
    uint32_t vendor = MDNumber(product, @[@"LegacyManufacturerID", @"VendorID", @"DisplayVendorID"]);
    uint32_t model = MDNumber(product, @[@"LegacyProductID", @"ProductID", @"DisplayProductID"]);
    uint32_t serial = MDNumber(product, @[@"LegacySerialNumber", @"SerialNumber", @"DisplaySerialNumber", @"SerialNumberNumeric"]);
    if (!vendor) vendor = MDNumber(properties, @[@"DisplayVendorID", @"VendorID"]);
    if (!model) model = MDNumber(properties, @[@"DisplayProductID", @"ProductID"]);
    if (!serial) serial = MDNumber(properties, @[@"DisplaySerialNumber"]);
    NSString *path = MDPath(entry);
    return @{@"vendor": @(vendor), @"model": @(model), @"serial": @(serial), @"path": path, @"token": MDDisplayToken(path)};
}
static NSUInteger MDCommonPath(NSString *a, NSString *b) {
    NSArray *left = [a componentsSeparatedByString:@"/"];
    NSArray *right = [b componentsSeparatedByString:@"/"];
    NSUInteger count = 0;
    while (count < MIN(left.count, right.count) && [left[count] isEqual:right[count]]) count++;
    return count;
}

@implementation MDDDCService {
    CFTypeRef _service;
    uint64_t _lastOperation;
}
+ (NSArray<MDDDCService *> *)externalServices {
    MDLoadAPIs();
    os_log_t log = os_log_create("local.macdisplay", "ddc");
    NSMutableArray<NSDictionary *> *panels = [NSMutableArray array];
    io_iterator_t iterator = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleCLCD2"), &iterator) == KERN_SUCCESS) {
        io_service_t entry;
        while ((entry = IOIteratorNext(iterator))) {
            NSDictionary *identity = MDIdentity(entry);
            if ([identity[@"vendor"] unsignedIntValue] || [identity[@"model"] unsignedIntValue]) [panels addObject:identity];
            IOObjectRelease(entry);
        }
        IOObjectRelease(iterator);
    }
    NSMutableArray *result = [NSMutableArray array];
    unsigned found = 0, external = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iterator) == KERN_SUCCESS) {
        io_service_t entry;
        while ((entry = IOIteratorNext(iterator))) {
            found++;
            NSDictionary *properties = MDProperties(entry);
            if (![properties[@"Location"] isEqual:@"External"]) { IOObjectRelease(entry); continue; }
            external++;
            CFTypeRef handle = avCreate && avRead && avWrite ? avCreate(kCFAllocatorDefault, entry) : NULL;
            if (handle) {
                MDDDCService *connection = [[self alloc] init];
                connection->_service = handle;
                IORegistryEntryGetRegistryEntryID(entry, &connection->_registryID);
                connection->_registryPath = MDPath(entry);
                // Inspect this service and ancestors first, then the closest sibling AppleCLCD2.
                NSDictionary *identity = MDIdentity(entry);
                io_registry_entry_t ancestor = entry;
                IOObjectRetain(ancestor);
                for (int depth = 0; depth < 5 && ![identity[@"vendor"] unsignedIntValue]; depth++) {
                    io_registry_entry_t parent = 0;
                    if (IORegistryEntryGetParentEntry(ancestor, kIOServicePlane, &parent) != KERN_SUCCESS) break;
                    IOObjectRelease(ancestor); ancestor = parent;
                    identity = MDIdentity(ancestor);
                }
                IOObjectRelease(ancestor);
                if (![identity[@"vendor"] unsignedIntValue]) {
                    NSUInteger best = 0;
                    NSDictionary *candidate = nil;
                    BOOL tied = NO;
                    NSString *token = MDDisplayToken(connection.registryPath);
                    for (NSDictionary *panel in panels) {
                        NSUInteger score = MDCommonPath(connection.registryPath, panel[@"path"]);
                        if (token.length && [token isEqual:panel[@"token"]]) score += 10000;
                        if (score > best) { best = score; candidate = panel; tied = NO; }
                        else if (score == best) tied = YES;
                    }
                    if (candidate && !tied) identity = candidate;
                }
                connection->_vendorID = [identity[@"vendor"] unsignedIntValue];
                connection->_productID = [identity[@"model"] unsignedIntValue];
                connection->_serialNumber = [identity[@"serial"] unsignedIntValue];
                [result addObject:connection];
                os_log_info(log, "External IOAV service %llu vendor=%u product=%u serial=%u", connection.registryID, connection.vendorID, connection.productID, connection.serialNumber);
            }
            IOObjectRelease(entry);
        }
        IOObjectRelease(iterator);
    }
    os_log_info(log, "IOAV enumeration: %u DCP services, %u external, %lu usable", found, external, (unsigned long)result.count);
    return [result sortedArrayUsingComparator:^NSComparisonResult(MDDDCService *a, MDDDCService *b) { return [a.registryPath compare:b.registryPath options:NSNumericSearch]; }];
}
- (void)dealloc { if (_service) CFRelease(_service); }
- (void)pace {
    // mach_absolute_time is monotonic; enforce a gap even between separate slider writes.
    static mach_timebase_info_data_t base;
    if (!base.denom) mach_timebase_info(&base);
    uint64_t now = mach_absolute_time();
    double elapsed = _lastOperation ? (double)(now - _lastOperation) * base.numer / base.denom / 1000.0 : 50000;
    if (elapsed < 40000) usleep((useconds_t)(40000 - elapsed));
    _lastOperation = mach_absolute_time();
}
// Some DCP/monitor routes acknowledge the first write without delivering the
// request (observed with HP Z24n G3). Repeat these idempotent MCCS packets;
// pacing applies to every physical I2C operation, including the repeat.
- (BOOL)writePacket:(uint8_t *)packet length:(uint32_t)length {
    for (int copy = 0; copy < 2; copy++) {
        [self pace];
        if (avWrite(_service, 0x37, 0x51, packet, length) != kIOReturnSuccess) return NO;
    }
    return YES;
}
- (BOOL)getVCP:(uint8_t)code current:(uint16_t *)current maximum:(uint16_t *)maximum {
    for (int attempt = 0; attempt < 3; attempt++) {
        // IOAV supplies the destination 0x6e and source 0x51; include both in checksum.
        uint8_t request[] = {0x82, 0x01, code, (uint8_t)(0x6e ^ 0x51 ^ 0x82 ^ 0x01 ^ code)};
        if (![self writePacket:request length:sizeof(request)]) continue;
        [self pace];
        uint8_t reply[12] = {0};
        if (avRead(_service, 0x37, 0x51, reply, sizeof(reply)) != kIOReturnSuccess) continue;
        // A Get VCP reply is 11 bytes (some drivers return a padded 12th byte).
        uint8_t checksum = 0x50;
        for (int i = 0; i < 11; i++) checksum ^= reply[i];
        if (reply[0] != 0x6e || reply[1] != 0x88 || reply[2] != 0x02 || reply[4] != code || checksum) continue;
        if (reply[3] != 0) return NO; // Explicit unsupported VCP result.
        *maximum = ((uint16_t)reply[6] << 8) | reply[7];
        *current = ((uint16_t)reply[8] << 8) | reply[9];
        return YES;
    }
    return NO;
}
- (BOOL)setVCP:(uint8_t)code value:(uint16_t)value {
    uint8_t packet[] = {0x84, 0x03, code, value >> 8, value & 0xff, 0};
    packet[5] = 0x6e ^ 0x51;
    for (int i = 0; i < 5; i++) packet[5] ^= packet[i];
    for (int attempt = 0; attempt < 3; attempt++) {
        if ([self writePacket:packet length:sizeof(packet)]) return YES;
    }
    return NO;
}
@end
