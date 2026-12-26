#import "AVCaptureDevice+SafeFocus.h"

@implementation AVCaptureDevice (SafeFocus)

- (BOOL)hc_setFocusModeLockedWithLensPosition:(float)lensPosition
                            completionHandler:(void (^)(CMTime syncTime))handler {
    @try {
        [self setFocusModeLockedWithLensPosition:lensPosition completionHandler:handler];
        return YES;
    } @catch (NSException *exception) {
        return NO;
    }
}

- (BOOL)hc_setExposureDuration:(CMTime)duration
                          ISO:(float)iso
            completionHandler:(void (^)(CMTime syncTime))handler {
    @try {
        [self setExposureModeCustomWithDuration:duration ISO:iso completionHandler:handler];
        return YES;
    } @catch (NSException *exception) {
        return NO;
    }
}

- (BOOL)hc_setLensAperture:(float)lensAperture
                  duration:(CMTime)duration
                       ISO:(float)iso
         completionHandler:(void (^)(CMTime syncTime))handler {
    @try {
        [self setExposureModeCustomWithLensAperture:lensAperture duration:duration ISO:iso completionHandler:handler];
        return YES;
    } @catch (NSException *exception) {
        return NO;
    }
}

@end
