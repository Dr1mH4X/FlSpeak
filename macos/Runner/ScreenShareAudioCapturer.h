#import <CoreMedia/CoreMedia.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^ScreenShareAudioSampleHandler)(CMSampleBufferRef sampleBuffer);
typedef void (^ScreenShareAudioUnexpectedStopHandler)(NSError * _Nullable error);
typedef void (^ScreenShareAudioStartCompletion)(NSError * _Nullable error);

/// Dedicated macOS 13.0+ ScreenCaptureKit audio capturer for display and
/// application-scoped window audio capture with current-process exclusion.
API_AVAILABLE(macos(13.0))
@interface ScreenShareAudioCapturer : NSObject

/// Starts ScreenCaptureKit audio capture for a display ("screen") or strictly
/// matched window ("window").
///
/// In window mode, never falls back to display/system audio if the target
/// window, owning application, or display cannot be resolved.
- (void)startCaptureWithSourceId:(NSString * _Nullable)sourceId
                      sourceType:(NSString *)sourceType
              audioSampleHandler:(ScreenShareAudioSampleHandler)audioSampleHandler
                onUnexpectedStop:(ScreenShareAudioUnexpectedStopHandler _Nullable)onUnexpectedStop
                       onStarted:(ScreenShareAudioStartCompletion)onStarted;

/// Stops any active or pending ScreenCaptureKit capture stream cleanly.
- (void)stopCaptureWithCompletion:(void (^ _Nullable)(void))completion;

@end

NS_ASSUME_NONNULL_END
