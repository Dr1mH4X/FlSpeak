#import <FlutterMacOS/FlutterMacOS.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Host-side macOS screen-share audio plugin that injects FlSpeak's custom
/// 48 kHz stereo RTCAudioDevice into FlutterWebRTCPlugin and handles the
/// `flspeak/screen_audio` MethodChannel using macOS 13+ ScreenCaptureKit.
@interface ScreenShareAudioPlugin : NSObject

/// Registers the `flspeak/screen_audio` MethodChannel on messenger, installs
/// FlSpeak's custom RTCPeerConnectionFactory on FlutterWebRTCPlugin if needed,
/// and returns the retained plugin instance for lifecycle management.
+ (instancetype)registerWithMessenger:(NSObject<FlutterBinaryMessenger> *)messenger;

/// Ensures FlutterWebRTCPlugin uses FlSpeak's 48 kHz stereo RTCAudioDevice
/// before Dart creates peer connections or media tracks.
- (void)installCustomPeerConnectionFactory;

/// Stops any active ScreenCaptureKit audio capture and clears channel handlers.
- (void)shutdown;

- (instancetype)init NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
