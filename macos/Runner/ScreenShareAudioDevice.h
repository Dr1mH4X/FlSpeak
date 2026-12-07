#import <CoreMedia/CoreMedia.h>
#import <Foundation/Foundation.h>
#import <WebRTC/WebRTC.h>

NS_ASSUME_NONNULL_BEGIN

/// Output-only CoreAudio playout + ScreenCaptureKit PCM injection RTCAudioDevice
/// operating at 48 kHz stereo (2 channels, 10 ms frames).
///
/// Never opens any hardware microphone or VoiceProcessingIO audio unit so that
/// remote screen-share playback and local screen/window audio capture do not
/// interfere with FlSpeak's native TeamSpeak voice pipeline.
@interface ScreenShareAudioDevice : NSObject <RTCAudioDevice>

/// Starts a new capture session, clears any stale buffered audio, and returns
/// a monotonic session token used to filter late callbacks from previous streams.
- (NSUInteger)beginCaptureSession;

/// Ends the capture session matching sessionToken and clears buffered audio.
/// Stale tokens from an already-superseded session are ignored.
- (void)endCaptureSession:(NSUInteger)sessionToken;

/// Clears all buffered captured PCM frames immediately.
- (void)resetCaptureBuffer;

/// Converts an incoming ScreenCaptureKit audio CMSampleBuffer into 48 kHz
/// interleaved stereo S16LE PCM and enqueues it for WebRTC delivery when
/// sessionToken matches the active capture session.
- (void)handleAudioSampleBuffer:(CMSampleBufferRef)sampleBuffer
                   sessionToken:(NSUInteger)sessionToken;

/// Enqueues pre-converted 48 kHz interleaved stereo S16LE PCM frames directly.
- (void)pushCapturedAudioPCM:(const int16_t *)interleavedSamples
                  frameCount:(NSUInteger)frameCount;

@end

NS_ASSUME_NONNULL_END
