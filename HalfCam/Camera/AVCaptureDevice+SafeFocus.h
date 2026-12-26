#import <AVFoundation/AVFoundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AVCaptureDevice (SafeFocus)

/// Wraps `-setFocusModeLockedWithLensPosition:completionHandler:` and swallows
/// NSInvalidArgumentException. Swift cannot catch that ObjC exception.
- (BOOL)hc_setFocusModeLockedWithLensPosition:(float)lensPosition
                            completionHandler:(nullable void (^)(CMTime syncTime))handler
    NS_SWIFT_NAME(hc_setFocusModeLocked(withLensPosition:completionHandler:));

// A just-switched camera may reject a previously supported format or range.
- (BOOL)hc_setExposureDuration:(CMTime)duration
                          ISO:(float)iso
            completionHandler:(void (^)(CMTime syncTime))handler
    NS_SWIFT_NAME(hc_setExposure(duration:iso:completionHandler:));

- (BOOL)hc_setLensAperture:(float)lensAperture
                  duration:(CMTime)duration
                       ISO:(float)iso
         completionHandler:(void (^)(CMTime syncTime))handler
    NS_SWIFT_NAME(hc_setExposure(lensAperture:duration:iso:completionHandler:))
    API_AVAILABLE(ios(27.0));

@end

NS_ASSUME_NONNULL_END
