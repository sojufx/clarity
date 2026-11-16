#pragma once
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
/// Optional metadata; an empty dictionary means this OS/driver cannot identify the transport.
NSDictionary<NSString *, id> *MDDisplayMetadata(CGDirectDisplayID display);
