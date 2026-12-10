#import "ScreenShareAudioPlugin.h"

#import "ScreenShareAudioCapturer.h"
#import "ScreenShareAudioDevice.h"

#import <WebRTC/WebRTC.h>

#if __has_include(<flutter_webrtc/FlutterWebRTCPlugin.h>)
#import <flutter_webrtc/FlutterWebRTCPlugin.h>
#import <flutter_webrtc/LocalAudioTrack.h>
#else
@import flutter_webrtc;
#endif

static NSString *const kScreenAudioChannelName = @"flspeak/screen_audio";

static NSArray<RTCVideoCodecInfo *> *FlSpeakNormalizeH264ProfileLevelId(
    NSArray<RTCVideoCodecInfo *> *codecs) {
  NSMutableArray<RTCVideoCodecInfo *> *updated =
      [NSMutableArray arrayWithCapacity:codecs.count];
  for (RTCVideoCodecInfo *info in codecs) {
    if ([info.name isEqualToString:kRTCVideoCodecH264Name]) {
      NSString *hexString = info.parameters[@"profile-level-id"];
      if ([hexString isKindOfClass:[NSString class]] && hexString.length > 0) {
        RTCH264ProfileLevelId *profileLevelId =
            [[RTCH264ProfileLevelId alloc] initWithHexString:hexString];
        if (profileLevelId != nil && profileLevelId.level < RTCH264Level5_1) {
          RTCH264ProfileLevelId *bumped =
              [[RTCH264ProfileLevelId alloc] initWithProfile:profileLevelId.profile
                                                       level:RTCH264Level5_1];
          NSMutableDictionary<NSString *, NSString *> *parametersCopy =
              [NSMutableDictionary dictionaryWithDictionary:info.parameters];
          parametersCopy[@"profile-level-id"] = bumped.hexString;
          RTCVideoCodecInfo *bumpedInfo =
              [[RTCVideoCodecInfo alloc] initWithName:kRTCVideoCodecH264Name
                                           parameters:parametersCopy];
          [updated addObject:bumpedInfo];
          continue;
        }
      }
    }
    [updated addObject:info];
  }
  return updated;
}

@interface FlSpeakScreenShareVideoEncoderFactory : RTCDefaultVideoEncoderFactory
@end

@implementation FlSpeakScreenShareVideoEncoderFactory
- (NSArray<RTCVideoCodecInfo *> *)supportedCodecs {
  return FlSpeakNormalizeH264ProfileLevelId([super supportedCodecs]);
}
@end

@interface FlSpeakScreenShareVideoDecoderFactory : RTCDefaultVideoDecoderFactory
@end

@implementation FlSpeakScreenShareVideoDecoderFactory
- (NSArray<RTCVideoCodecInfo *> *)supportedCodecs {
  return FlSpeakNormalizeH264ProfileLevelId([super supportedCodecs]);
}
@end

@interface FlSpeakScreenShareVideoEncoderFactorySimulcast : RTCVideoEncoderFactorySimulcast
@end

@implementation FlSpeakScreenShareVideoEncoderFactorySimulcast
- (NSArray<RTCVideoCodecInfo *> *)supportedCodecs {
  return FlSpeakNormalizeH264ProfileLevelId([super supportedCodecs]);
}
@end

@interface ScreenShareAudioPlugin ()

@property(nonatomic, weak, nullable) NSObject<FlutterBinaryMessenger> *messenger;
@property(nonatomic, strong, nullable) FlutterMethodChannel *channel;
@property(nonatomic, strong) ScreenShareAudioDevice *audioDevice;

@property(nonatomic, strong, nullable) ScreenShareAudioCapturer *activeCapturer
    API_AVAILABLE(macos(13.0));
@property(nonatomic, assign) NSUInteger activeSessionToken;
@property(nonatomic, copy, nullable) NSString *activeTrackId;
@property(nonatomic, copy, nullable) NSString *activeStreamId;
@property(nonatomic, strong, nullable) RTCAudioTrack *activeAudioTrack;
@property(nonatomic, copy, nullable) FlutterResult pendingStartResult;

@end

@implementation ScreenShareAudioPlugin

+ (instancetype)registerWithMessenger:(NSObject<FlutterBinaryMessenger> *)messenger {
  ScreenShareAudioPlugin *plugin = [[ScreenShareAudioPlugin alloc] initWithMessenger:messenger];
  [plugin installCustomPeerConnectionFactory];
  return plugin;
}

- (instancetype)initWithMessenger:(NSObject<FlutterBinaryMessenger> *)messenger {
  self = [super init];
  if (self) {
    _messenger = messenger;
    _audioDevice = [[ScreenShareAudioDevice alloc] init];
    _channel = [FlutterMethodChannel methodChannelWithName:kScreenAudioChannelName
                                           binaryMessenger:messenger];
    __weak ScreenShareAudioPlugin *weakSelf = self;
    [_channel setMethodCallHandler:^(FlutterMethodCall *call, FlutterResult result) {
      ScreenShareAudioPlugin *strongSelf = weakSelf;
      if (strongSelf == nil) {
        result(FlutterMethodNotImplemented);
        return;
      }
      [strongSelf handleMethodCall:call result:result];
    }];
  }
  return self;
}

- (void)dealloc {
  [self shutdown];
}

- (FlutterWebRTCPlugin * _Nullable)webRTCPlugin {
  NSObject<FlutterBinaryMessenger> *messenger = self.messenger;
  if (messenger == nil) {
    return nil;
  }
  NSObject<FlutterBinaryMessenger> * _Nonnull nonnullMessenger =
      (NSObject<FlutterBinaryMessenger> * _Nonnull)messenger;
  FlutterWebRTCPlugin *plugin = [FlutterWebRTCPlugin instanceForMessenger:nonnullMessenger];
  if (plugin == nil) {
    plugin = [FlutterWebRTCPlugin sharedSingleton];
  }
  return plugin;
}

- (void)installCustomPeerConnectionFactory {
  static dispatch_once_t sslOnceToken;
  dispatch_once(&sslOnceToken, ^{
    RTCInitializeSSL();
  });

  FlutterWebRTCPlugin *plugin = [self webRTCPlugin];
  if (plugin == nil) {
    NSLog(@"ScreenShareAudioPlugin: FlutterWebRTCPlugin instance not registered yet");
    return;
  }
  if (plugin.peerConnectionFactory != nil) {
    return;
  }

  FlSpeakScreenShareVideoDecoderFactory *decoderFactory =
      [[FlSpeakScreenShareVideoDecoderFactory alloc] init];
  FlSpeakScreenShareVideoEncoderFactory *encoderFactory =
      [[FlSpeakScreenShareVideoEncoderFactory alloc] init];
  FlSpeakScreenShareVideoEncoderFactorySimulcast *simulcastFactory =
      [[FlSpeakScreenShareVideoEncoderFactorySimulcast alloc] initWithPrimary:encoderFactory
                                                                     fallback:encoderFactory];

  RTCPeerConnectionFactory *factory =
      [[RTCPeerConnectionFactory alloc] initWithEncoderFactory:simulcastFactory
                                                decoderFactory:decoderFactory
                                                   audioDevice:self.audioDevice];
  plugin.peerConnectionFactory = factory;
  NSLog(@"ScreenShareAudioPlugin: installed 48 kHz stereo ScreenShareAudioDevice factory");
}

- (void)shutdown {
  [self stopActiveCaptureAndRemoveTrack:YES];
  [self.channel setMethodCallHandler:nil];
  self.channel = nil;

  NSObject<FlutterBinaryMessenger> *messenger = self.messenger;
  self.messenger = nil;
  if (messenger != nil) {
    NSObject<FlutterBinaryMessenger> * _Nonnull nonnullMessenger =
        (NSObject<FlutterBinaryMessenger> * _Nonnull)messenger;
    FlutterWebRTCPlugin *plugin = [FlutterWebRTCPlugin instanceForMessenger:nonnullMessenger];
    if (plugin != nil) {
      // macOS 的 FlutterEngine 销毁时不会主动派发 detachFromEngineForRegistrar:，
      // 在此显式解绑当前引擎对应的插件实例并释放共享工厂，防止残留句柄与内存泄漏。
      SEL detachSelector = NSSelectorFromString(@"detachFromEngineForRegistrar:");
      if ([plugin respondsToSelector:detachSelector]) {
        typedef void (*FlSpeakDetachFromEngineIMP)(id, SEL, id _Nullable);
        IMP imp = [plugin methodForSelector:detachSelector];
        if (imp != NULL) {
          ((FlSpeakDetachFromEngineIMP)imp)(plugin, detachSelector, nil);
        }
      }
      for (RTCPeerConnection *peerConnection in [plugin.peerConnections.allValues copy]) {
        peerConnection.delegate = nil;
        [peerConnection close];
      }
      [plugin.peerConnections removeAllObjects];
      [plugin.localTracks removeAllObjects];
      [plugin.localStreams removeAllObjects];
      plugin.peerConnectionFactory = nil;
    }
  }
  [self.audioDevice terminateDevice];
}

#pragma mark - MethodChannel dispatch

- (void)handleMethodCall:(FlutterMethodCall *)call result:(FlutterResult)result {
  if ([call.method isEqualToString:@"getScreenAudioCapabilities"]) {
    [self handleGetScreenAudioCapabilities:result];
  } else if ([call.method isEqualToString:@"startScreenAudioCapture"]) {
    NSDictionary *args =
        [call.arguments isKindOfClass:[NSDictionary class]] ? (NSDictionary *)call.arguments : @{};
    [self handleStartScreenAudioCapture:args result:result];
  } else if ([call.method isEqualToString:@"stopScreenAudioCapture"]) {
    NSDictionary *args =
        [call.arguments isKindOfClass:[NSDictionary class]] ? (NSDictionary *)call.arguments : @{};
    [self handleStopScreenAudioCapture:args result:result];
  } else {
    result(FlutterMethodNotImplemented);
  }
}

- (void)handleGetScreenAudioCapabilities:(FlutterResult)result {
  if (@available(macOS 13.0, *)) {
    result(@{
      @"screenAudioSupported" : @YES,
      @"screenAudioExcludesSelf" : @YES,
      @"windowAudioSupported" : @YES,
      @"windowAudioExcludesSelf" : @YES,
      @"unsupportedReason" : [NSNull null],
      @"windowUnsupportedReason" : [NSNull null],
      @"hasAppCaptureRestriction" : @NO,
      @"backend" : @"screencapturekit",
    });
  } else {
    result(@{
      @"screenAudioSupported" : @NO,
      @"screenAudioExcludesSelf" : @NO,
      @"windowAudioSupported" : @NO,
      @"windowAudioExcludesSelf" : @NO,
      @"unsupportedReason" : @"os_version_too_old",
      @"windowUnsupportedReason" : @"os_version_too_old",
      @"hasAppCaptureRestriction" : @NO,
      @"backend" : @"none",
    });
  }
}

- (void)handleStartScreenAudioCapture:(NSDictionary *)args result:(FlutterResult)result {
  if (@available(macOS 13.0, *)) {
    id rawSourceId = args[@"sourceId"];
    NSString *sourceId = [rawSourceId isKindOfClass:[NSString class]] ? (NSString *)rawSourceId : nil;

    id rawSourceType = args[@"sourceType"];
    NSString *sourceType =
        [rawSourceType isKindOfClass:[NSString class]] ? (NSString *)rawSourceType : @"";

    id rawStreamId = args[@"streamId"];
    NSString *streamId = [rawStreamId isKindOfClass:[NSString class]] ? (NSString *)rawStreamId : nil;

    if (![sourceType isEqualToString:@"screen"] && ![sourceType isEqualToString:@"window"]) {
      NSLog(@"ScreenShareAudioPlugin: unsupported sourceType=%@", sourceType);
      result(nil);
      return;
    }

    [self installCustomPeerConnectionFactory];
    [self stopActiveCaptureAndRemoveTrack:YES];

    NSUInteger sessionToken = [self.audioDevice beginCaptureSession];
    ScreenShareAudioCapturer *capturer = [[ScreenShareAudioCapturer alloc] init];
    self.activeCapturer = capturer;
    self.activeSessionToken = sessionToken;
    self.pendingStartResult = result;

    __weak ScreenShareAudioPlugin *weakSelf = self;
    __weak ScreenShareAudioDevice *weakAudioDevice = self.audioDevice;
    NSString *sourceIdCopy = [sourceId copy];
    NSString *sourceTypeCopy = [sourceType copy];
    NSString *streamIdCopy = [streamId copy];

    [capturer
        startCaptureWithSourceId:sourceIdCopy
                      sourceType:sourceTypeCopy
              audioSampleHandler:^(CMSampleBufferRef sampleBuffer) {
                ScreenShareAudioDevice *audioDevice = weakAudioDevice;
                [audioDevice handleAudioSampleBuffer:sampleBuffer sessionToken:sessionToken];
              }
                onUnexpectedStop:^(NSError * _Nullable stopError) {
                  ScreenShareAudioDevice *audioDevice = weakAudioDevice;
                  [audioDevice endCaptureSession:sessionToken];
                  dispatch_async(dispatch_get_main_queue(), ^{
                    ScreenShareAudioPlugin *strongSelf = weakSelf;
                    [strongSelf handleUnexpectedStopForSessionToken:sessionToken error:stopError];
                  });
                }
                       onStarted:^(NSError * _Nullable startError) {
                         dispatch_async(dispatch_get_main_queue(), ^{
                           ScreenShareAudioPlugin *strongSelf = weakSelf;
                           if (strongSelf == nil) {
                             ScreenShareAudioDevice *audioDevice = weakAudioDevice;
                             [audioDevice endCaptureSession:sessionToken];
                             [capturer stopCaptureWithCompletion:nil];
                             return;
                           }
                           [strongSelf handleCaptureStartedForSessionToken:sessionToken
                                                                  capturer:capturer
                                                                  sourceId:sourceIdCopy
                                                                sourceType:sourceTypeCopy
                                                                  streamId:streamIdCopy
                                                                     error:startError];
                         });
                       }];
    return;
  }

  result(nil);
}

- (void)handleCaptureStartedForSessionToken:(NSUInteger)sessionToken
                                   capturer:(ScreenShareAudioCapturer *)capturer
                                   sourceId:(NSString * _Nullable)sourceId
                                 sourceType:(NSString *)sourceType
                                   streamId:(NSString * _Nullable)streamId
                                      error:(NSError * _Nullable)error API_AVAILABLE(macos(13.0)) {
  if (self.activeSessionToken != sessionToken || self.activeCapturer != capturer) {
    [self.audioDevice endCaptureSession:sessionToken];
    [capturer stopCaptureWithCompletion:nil];
    return;
  }

  FlutterResult startResult = self.pendingStartResult;
  self.pendingStartResult = nil;

  if (error != nil) {
    NSLog(@"ScreenShareAudioPlugin: ScreenCaptureKit start failed (sourceType=%@, sourceId=%@): %@",
          sourceType, sourceId, error);
    [self.audioDevice endCaptureSession:sessionToken];
    self.activeCapturer = nil;
    self.activeSessionToken = 0;
    if (startResult != nil) {
      startResult(nil);
    }
    return;
  }

  [self installCustomPeerConnectionFactory];
  FlutterWebRTCPlugin *plugin = [self webRTCPlugin];
  if (plugin == nil || plugin.peerConnectionFactory == nil) {
    NSLog(@"ScreenShareAudioPlugin: RTCPeerConnectionFactory unavailable after capture start");
    [self.audioDevice endCaptureSession:sessionToken];
    [capturer stopCaptureWithCompletion:nil];
    self.activeCapturer = nil;
    self.activeSessionToken = 0;
    if (startResult != nil) {
      startResult(nil);
    }
    return;
  }

  NSString *trackId = [[NSUUID UUID] UUIDString];
  RTCAudioTrack *audioTrack = [self createScreenShareAudioTrackWithId:trackId
                                                              factory:plugin.peerConnectionFactory];
  LocalAudioTrack *localAudioTrack = [[LocalAudioTrack alloc] initWithTrack:audioTrack];

  if (plugin.localTracks == nil) {
    plugin.localTracks = [NSMutableDictionary dictionary];
  }
  plugin.localTracks[trackId] = localAudioTrack;

  if (streamId != nil && streamId.length > 0) {
    NSString * _Nonnull targetStreamId = (NSString * _Nonnull)streamId;
    RTCMediaStream *localStream = plugin.localStreams[targetStreamId];
    if (localStream != nil) {
      [localStream addAudioTrack:audioTrack];
    }
  }

  self.activeTrackId = trackId;
  self.activeStreamId = streamId;
  self.activeAudioTrack = audioTrack;

  NSLog(@"ScreenShareAudioPlugin: started %@ audio capture (sourceId=%@, trackId=%@)",
        sourceType, sourceId, trackId);

  if (startResult != nil) {
    startResult(@{
      @"trackId" : trackId,
      @"label" : trackId,
      @"kind" : @"audio",
      @"enabled" : @(audioTrack.isEnabled),
    });
  }
}

- (void)handleUnexpectedStopForSessionToken:(NSUInteger)sessionToken
                                      error:(NSError * _Nullable)error {
  if (self.activeSessionToken != sessionToken) {
    return;
  }

  FlutterResult pendingResult = self.pendingStartResult;
  self.pendingStartResult = nil;
  NSString *endedTrackId = self.activeTrackId;
  RTCAudioTrack *endedTrack = self.activeAudioTrack;

  if (@available(macOS 13.0, *)) {
    self.activeCapturer = nil;
  }
  self.activeSessionToken = 0;
  self.activeTrackId = nil;
  self.activeStreamId = nil;
  self.activeAudioTrack = nil;

  if (endedTrack != nil) {
    endedTrack.isEnabled = NO;
  }

  if (pendingResult != nil) {
    pendingResult(nil);
    return;
  }

  if (endedTrackId != nil) {
    NSLog(@"ScreenShareAudioPlugin: audio capture stopped unexpectedly for track %@: %@",
          endedTrackId, error);
    [self.channel invokeMethod:@"onAudioTrackEnded" arguments:@{@"trackId" : endedTrackId}];
  }
}

- (void)handleStopScreenAudioCapture:(NSDictionary *)args result:(FlutterResult)result {
  id rawTrackId = args[@"trackId"];
  NSString *trackId = [rawTrackId isKindOfClass:[NSString class]] ? (NSString *)rawTrackId : nil;

  BOOL targetsActiveSession =
      (trackId == nil || trackId.length == 0 ||
       (self.activeTrackId != nil && [self.activeTrackId isEqualToString:trackId]));

  if (targetsActiveSession) {
    [self stopActiveCaptureAndRemoveTrack:YES];
  }
  if (trackId != nil && trackId.length > 0) {
    [self removeTrackFromWebRTCPlugin:trackId streamId:nil];
  }

  result(@YES);
}

#pragma mark - Helpers

- (RTCAudioTrack *)createScreenShareAudioTrackWithId:(NSString *)trackId
                                             factory:(RTCPeerConnectionFactory *)factory {
  NSDictionary<NSString *, NSString *> *optionalConstraints = @{
    @"googEchoCancellation" : @"false",
    @"googAutoGainControl" : @"false",
    @"googNoiseSuppression" : @"false",
    @"googHighpassFilter" : @"false",
    @"googAudioMirroring" : @"false",
    @"echoCancellation" : @"false",
    @"autoGainControl" : @"false",
    @"noiseSuppression" : @"false",
  };
  RTCMediaConstraints *audioConstraints =
      [[RTCMediaConstraints alloc] initWithMandatoryConstraints:nil
                                            optionalConstraints:optionalConstraints];
  RTCAudioSource *audioSource = [factory audioSourceWithConstraints:audioConstraints];
  RTCAudioTrack *audioTrack = [factory audioTrackWithSource:audioSource trackId:trackId];
  RTCAudioProcessingOptionsResult *apmResult =
      [audioTrack setAudioProcessingOptions:[RTCAudioProcessingOptions rawOptions]];
  if (apmResult != nil && !apmResult.isSuccess) {
    NSLog(@"ScreenShareAudioPlugin: failed to apply raw audio processing options: %@ (%ld)",
          apmResult.message, (long)apmResult.code);
  }
  return audioTrack;
}

- (void)stopActiveCaptureAndRemoveTrack:(BOOL)removeTrack {
  NSUInteger sessionToken = self.activeSessionToken;
  self.activeSessionToken = 0;

  FlutterResult pendingResult = self.pendingStartResult;
  self.pendingStartResult = nil;

  NSString *trackId = self.activeTrackId;
  NSString *streamId = self.activeStreamId;
  RTCAudioTrack *audioTrack = self.activeAudioTrack;
  self.activeTrackId = nil;
  self.activeStreamId = nil;
  self.activeAudioTrack = nil;

  if (sessionToken != 0) {
    [self.audioDevice endCaptureSession:sessionToken];
  }

  if (@available(macOS 13.0, *)) {
    ScreenShareAudioCapturer *capturer = self.activeCapturer;
    self.activeCapturer = nil;
    if (capturer != nil) {
      [capturer stopCaptureWithCompletion:nil];
    }
  }

  if (audioTrack != nil) {
    audioTrack.isEnabled = NO;
  }

  if (removeTrack && trackId != nil) {
    [self removeTrackFromWebRTCPlugin:trackId streamId:streamId];
  }

  if (pendingResult != nil) {
    pendingResult(nil);
  }
}

- (void)removeTrackFromWebRTCPlugin:(NSString *)trackId streamId:(NSString * _Nullable)streamId {
  FlutterWebRTCPlugin *plugin = [self webRTCPlugin];
  if (plugin == nil) {
    return;
  }

  id<LocalTrack> localTrack = plugin.localTracks[trackId];
  if (localTrack != nil) {
    RTCMediaStreamTrack *underlyingTrack = [localTrack track];
    if (underlyingTrack != nil) {
      underlyingTrack.isEnabled = NO;
    }
    [plugin.localTracks removeObjectForKey:trackId];
  }

  if (streamId != nil && streamId.length > 0) {
    NSString * _Nonnull targetStreamId = (NSString * _Nonnull)streamId;
    RTCMediaStream *preferredStream = plugin.localStreams[targetStreamId];
    if (preferredStream != nil) {
      for (RTCAudioTrack *track in [preferredStream.audioTracks copy]) {
        if ([track.trackId isEqualToString:trackId]) {
          track.isEnabled = NO;
          [preferredStream removeAudioTrack:track];
        }
      }
    }
  }

  for (RTCMediaStream *stream in [plugin.localStreams.allValues copy]) {
    for (RTCAudioTrack *track in [stream.audioTracks copy]) {
      if ([track.trackId isEqualToString:trackId]) {
        track.isEnabled = NO;
        [stream removeAudioTrack:track];
      }
    }
  }
}

@end
