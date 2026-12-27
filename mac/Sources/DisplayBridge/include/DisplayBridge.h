#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN
/// Owns a private CoreGraphics virtual display until released.
@interface ASCVirtualDisplay : NSObject
@property(nonatomic, readonly) CGDirectDisplayID displayID;
- (nullable instancetype)initWithWidth:(NSUInteger)width
                                height:(NSUInteger)height
                                 scale:(NSUInteger)scale
                           refreshRate:(double)refreshRate
                          serialNumber:(unsigned int)serialNumber
                                 error:(NSError * _Nullable * _Nullable)error;
- (BOOL)selectWidth:(NSUInteger)width height:(NSUInteger)height
              scale:(NSUInteger)scale refreshRate:(double)rate;
@end
NS_ASSUME_NONNULL_END
