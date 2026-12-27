#import "DisplayBridge.h"
#import <objc/message.h>
#import <math.h>

// Runtime declarations for undocumented CoreGraphics classes. Resolve every
// class dynamically so an OS change produces an error instead of a load failure.
@interface ASCDescriptor : NSObject
@property(nonatomic, copy) NSString *name;
@property(nonatomic) unsigned int maxPixelsWide;
@property(nonatomic) unsigned int maxPixelsHigh;
@property(nonatomic) CGSize sizeInMillimeters;
@property(nonatomic) unsigned int vendorID;
@property(nonatomic) unsigned int productID;
@property(nonatomic) unsigned int serialNum;
@property(nonatomic, strong) dispatch_queue_t queue;
- (void)setDispatchQueue:(dispatch_queue_t)queue;
@end
@interface ASCMode : NSObject
- (instancetype)initWithWidth:(NSUInteger)width height:(NSUInteger)height refreshRate:(CGFloat)rate;
@end
@interface ASCSettings : NSObject
@property(nonatomic, copy) NSArray *modes;
@property(nonatomic) unsigned int hiDPI;
@end
@interface ASCDisplay : NSObject
- (instancetype)initWithDescriptor:(ASCDescriptor *)descriptor;
- (BOOL)applySettings:(ASCSettings *)settings;
@property(nonatomic, readonly) CGDirectDisplayID displayID;
@end

@implementation ASCVirtualDisplay {
    id _display;
    CGDirectDisplayID _displayID;
}
- (instancetype)initWithWidth:(NSUInteger)width height:(NSUInteger)height
                         scale:(NSUInteger)scale refreshRate:(double)refreshRate
                  serialNumber:(unsigned int)serialNumber error:(NSError **)error {
    self = [super init];
    if (!self) return nil;
    if (!width || !height || (scale != 1 && scale != 2) || refreshRate <= 0) {
        if (error) *error = [NSError errorWithDomain:@"AndroidSideCar" code:3 userInfo:@{NSLocalizedDescriptionKey:@"Invalid display mode."}];
        return nil;
    }
    Class descriptorClass = NSClassFromString(@"CGVirtualDisplayDescriptor");
    Class modeClass = NSClassFromString(@"CGVirtualDisplayMode");
    Class settingsClass = NSClassFromString(@"CGVirtualDisplaySettings");
    Class displayClass = NSClassFromString(@"CGVirtualDisplay");
    if (!descriptorClass || !modeClass || !settingsClass || !displayClass) {
        if (error) *error = [NSError errorWithDomain:@"AndroidSideCar" code:1 userInfo:@{NSLocalizedDescriptionKey:@"Virtual display API is unavailable on this macOS version."}];
        return nil;
    }
    @try {
        ASCDescriptor *descriptor = [[descriptorClass alloc] init];
        descriptor.name = @"AndroidSideCar Tablet";
        descriptor.maxPixelsWide = (unsigned int)(width * scale);
        descriptor.maxPixelsHigh = (unsigned int)(height * scale);
        descriptor.sizeInMillimeters = CGSizeMake(260, 184);
        descriptor.vendorID = 0xF0F0;
        descriptor.productID = 0x0001;
        descriptor.serialNum = serialNumber;
        [descriptor setDispatchQueue:dispatch_get_main_queue()];
        ASCDisplay *display = [[displayClass alloc] initWithDescriptor:descriptor];
        if (!display) @throw [NSException exceptionWithName:@"DisplayError" reason:@"Could not create virtual display." userInfo:nil];
        ASCMode *mode = [[modeClass alloc] initWithWidth:width height:height refreshRate:refreshRate];
        ASCSettings *settings = [[settingsClass alloc] init];
        settings.hiDPI = scale == 2 ? 1 : 0;
        settings.modes = @[mode];
        if (![display applySettings:settings]) @throw [NSException exceptionWithName:@"DisplayError" reason:@"Could not apply virtual display mode." userInfo:nil];
        _display = display;
        _displayID = display.displayID;
        if (!_displayID) @throw [NSException exceptionWithName:@"DisplayError" reason:@"Virtual display has no display ID." userInfo:nil];
        // Do not force a low-resolution mode while HiDPI modes are still
        // being published by WindowServer. Selection is checked after creation.
        if (CGDisplayIsInMirrorSet(_displayID)) {
            CGDisplayConfigRef config = NULL;
            if (CGBeginDisplayConfiguration(&config) == kCGErrorSuccess) {
                CGError result = CGConfigureDisplayMirrorOfDisplay(config, _displayID, kCGNullDirectDisplay);
                if (result == kCGErrorSuccess) CGCompleteDisplayConfiguration(config, kCGConfigureForSession);
                else CGCancelDisplayConfiguration(config);
            }
        }
    } @catch (NSException *exception) {
        _display = nil;
        if (error) *error = [NSError errorWithDomain:@"AndroidSideCar" code:2 userInfo:@{NSLocalizedDescriptionKey:exception.reason ?: @"Virtual display creation failed."}];
        return nil;
    }
    return self;
}
- (BOOL)selectWidth:(NSUInteger)width height:(NSUInteger)height scale:(NSUInteger)scale refreshRate:(double)rate {
    CGDisplayModeRef current = CGDisplayCopyDisplayMode(_displayID);
    if (current) {
        BOOL matches = CGDisplayModeGetWidth(current) == width && CGDisplayModeGetHeight(current) == height &&
            CGDisplayModeGetPixelWidth(current) == width * scale && CGDisplayModeGetPixelHeight(current) == height * scale &&
            fabs(CGDisplayModeGetRefreshRate(current) - rate) < 0.5;
        CFRelease(current);
        if (matches) return YES;
    }
    NSDictionary *options = @{(__bridge NSString *)kCGDisplayShowDuplicateLowResolutionModes: @YES};
    NSArray *modes = CFBridgingRelease(CGDisplayCopyAllDisplayModes(_displayID, (__bridge CFDictionaryRef)options));
    CGDisplayModeRef best = NULL;
    double distance = 1e20;
    for (id object in modes) {
        CGDisplayModeRef candidate = (__bridge CGDisplayModeRef)object;
        if (CGDisplayModeGetWidth(candidate) != width || CGDisplayModeGetHeight(candidate) != height ||
            CGDisplayModeGetPixelWidth(candidate) != width * scale || CGDisplayModeGetPixelHeight(candidate) != height * scale) continue;
        double delta = fabs(CGDisplayModeGetRefreshRate(candidate) - rate);
        if (delta < distance) { best = candidate; distance = delta; }
    }
    if (best) {
        CGDisplayConfigRef config = NULL;
        if (CGBeginDisplayConfiguration(&config) == kCGErrorSuccess) {
            if (CGConfigureDisplayWithDisplayMode(config, _displayID, best, NULL) == kCGErrorSuccess)
                CGCompleteDisplayConfiguration(config, kCGConfigureForSession);
            else CGCancelDisplayConfiguration(config);
        }
    }
    return NO;
}
- (CGDirectDisplayID)displayID { return _displayID; }
@end
