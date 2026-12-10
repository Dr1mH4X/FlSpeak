#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreAudio/CoreAudio.h>
#import <Foundation/Foundation.h>
#import <WebRTC/WebRTC.h>
#import <mach/mach_time.h>
#import <math.h>
#import <os/lock.h>
#import <pthread.h>
#import <stdatomic.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>

#import "ScreenShareAudioDevice.h"

// ---------------------------------------------------------------------------
// Headless capturing RTCAudioDevice for viewer side (48 kHz stereo playout)
// ---------------------------------------------------------------------------
@interface CapturingPlayoutAudioDevice : NSObject <RTCAudioDevice> {
@public
  os_unfair_lock _lock;
  id<RTCAudioDeviceDelegate> _delegate;
  RTCAudioDeviceGetPlayoutDataBlock _getPlayoutData;
  BOOL _initialized;
  BOOL _playoutInitialized;
  BOOL _playing;
  BOOL _recordingInitialized;
  BOOL _recording;

  pthread_t _playThread;
  BOOL _playThreadValid;
  BOOL _playThreadRunning;
  pthread_mutex_t _playMutex;
  pthread_cond_t _playCond;

  int16_t *_captured;
  NSUInteger _capturedCapacityFrames;
  NSUInteger _capturedFrames;
  BOOL _capturing;
  NSUInteger _totalPolls;
  NSUInteger _nonZeroPolls;
}
- (void)startCapturingFrames:(NSUInteger)maxFrames;
- (NSUInteger)nonZeroPollCount;
- (NSUInteger)capturedFrameCount;
- (NSUInteger)stopCapturingAndCopyLeft:(double *)leftOut
                                 right:(double *)rightOut
                             maxFrames:(NSUInteger)maxFrames;
@end

static void *PlayoutThreadMain(void *ctx) {
  @autoreleasepool {
    CapturingPlayoutAudioDevice *dev = (__bridge CapturingPlayoutAudioDevice *)ctx;
    const UInt32 framesPer10ms = 480;
    const uint64_t intervalNs = 10ULL * 1000ULL * 1000ULL;
    int16_t pcm[480 * 2];
    Float64 sampleTime = 0.0;
    uint64_t nextTickNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);

    while (true) {
      pthread_mutex_lock(&dev->_playMutex);
      nextTickNs += intervalNs;
      while (dev->_playThreadRunning) {
        uint64_t nowNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        if (nowNs >= nextTickNs) {
          if (nowNs - nextTickNs > 50ULL * 1000ULL * 1000ULL) {
            nextTickNs = nowNs;
          }
          break;
        }
        uint64_t waitNs = nextTickNs - nowNs;
        struct timespec relTs;
        relTs.tv_sec = (time_t)(waitNs / 1000000000ULL);
        relTs.tv_nsec = (long)(waitNs % 1000000000ULL);
        pthread_cond_timedwait_relative_np(&dev->_playCond, &dev->_playMutex, &relTs);
      }
      BOOL running = dev->_playThreadRunning;
      pthread_mutex_unlock(&dev->_playMutex);
      if (!running) break;

      RTCAudioDeviceGetPlayoutDataBlock getBlock = nil;
      os_unfair_lock_lock(&dev->_lock);
      getBlock = dev->_getPlayoutData;
      os_unfair_lock_unlock(&dev->_lock);

      if (getBlock != nil) {
        memset(pcm, 0, sizeof(pcm));
        AudioBufferList abl;
        abl.mNumberBuffers = 1;
        abl.mBuffers[0].mNumberChannels = 2;
        abl.mBuffers[0].mDataByteSize = sizeof(pcm);
        abl.mBuffers[0].mData = pcm;

        AudioUnitRenderActionFlags flags = 0;
        AudioTimeStamp ts;
        memset(&ts, 0, sizeof(ts));
        ts.mFlags = kAudioTimeStampHostTimeValid | kAudioTimeStampSampleTimeValid;
        ts.mHostTime = mach_absolute_time();
        ts.mSampleTime = sampleTime;
        sampleTime += framesPer10ms;

        OSStatus st = getBlock(&flags, &ts, 0, framesPer10ms, &abl);
        os_unfair_lock_lock(&dev->_lock);
        dev->_totalPolls++;
        if (st == noErr) {
          BOOL anyNonZero = NO;
          for (UInt32 i = 0; i < framesPer10ms * 2; ++i) {
            if (pcm[i] != 0) {
              anyNonZero = YES;
              break;
            }
          }
          if (anyNonZero) dev->_nonZeroPolls++;
          if (dev->_capturing && dev->_captured != NULL &&
              dev->_capturedFrames < dev->_capturedCapacityFrames) {
            NSUInteger toCopy = MIN(
                (NSUInteger)framesPer10ms,
                dev->_capturedCapacityFrames - dev->_capturedFrames);
            memcpy(dev->_captured + dev->_capturedFrames * 2,
                   pcm,
                   toCopy * 2 * sizeof(int16_t));
            dev->_capturedFrames += toCopy;
          }
        }
        os_unfair_lock_unlock(&dev->_lock);
      }
    }
  }
  return NULL;
}

@implementation CapturingPlayoutAudioDevice

- (instancetype)init {
  if ((self = [super init])) {
    _lock = OS_UNFAIR_LOCK_INIT;
    pthread_mutex_init(&_playMutex, NULL);
    pthread_cond_init(&_playCond, NULL);
  }
  return self;
}

- (void)dealloc {
  [self terminateDevice];
  pthread_cond_destroy(&_playCond);
  pthread_mutex_destroy(&_playMutex);
  if (_captured) free(_captured);
}

- (void)startCapturingFrames:(NSUInteger)maxFrames {
  os_unfair_lock_lock(&_lock);
  if (_captured) free(_captured);
  _captured = (int16_t *)calloc(maxFrames * 2, sizeof(int16_t));
  _capturedCapacityFrames = maxFrames;
  _capturedFrames = 0;
  _capturing = YES;
  os_unfair_lock_unlock(&_lock);
}

- (NSUInteger)nonZeroPollCount {
  os_unfair_lock_lock(&_lock);
  NSUInteger value = _nonZeroPolls;
  os_unfair_lock_unlock(&_lock);
  return value;
}

- (NSUInteger)capturedFrameCount {
  os_unfair_lock_lock(&_lock);
  NSUInteger value = _capturedFrames;
  os_unfair_lock_unlock(&_lock);
  return value;
}

- (NSUInteger)stopCapturingAndCopyLeft:(double *)leftOut
                                 right:(double *)rightOut
                             maxFrames:(NSUInteger)maxFrames {
  os_unfair_lock_lock(&_lock);
  _capturing = NO;
  NSUInteger count = MIN(_capturedFrames, maxFrames);
  for (NSUInteger i = 0; i < count; ++i) {
    leftOut[i] = (double)_captured[i * 2] / 32768.0;
    rightOut[i] = (double)_captured[i * 2 + 1] / 32768.0;
  }
  os_unfair_lock_unlock(&_lock);
  return count;
}

- (double)deviceInputSampleRate { return 48000.0; }
- (NSTimeInterval)inputIOBufferDuration { return 0.01; }
- (NSInteger)inputNumberOfChannels { return 2; }
- (NSTimeInterval)inputLatency { return 0.01; }
- (double)deviceOutputSampleRate { return 48000.0; }
- (NSTimeInterval)outputIOBufferDuration { return 0.01; }
- (NSInteger)outputNumberOfChannels { return 2; }
- (NSTimeInterval)outputLatency { return 0.01; }

- (BOOL)isInitialized {
  os_unfair_lock_lock(&_lock);
  BOOL v = _initialized;
  os_unfair_lock_unlock(&_lock);
  return v;
}
- (BOOL)isPlayoutInitialized {
  os_unfair_lock_lock(&_lock);
  BOOL v = _playoutInitialized;
  os_unfair_lock_unlock(&_lock);
  return v;
}
- (BOOL)isPlaying {
  os_unfair_lock_lock(&_lock);
  BOOL v = _playing;
  os_unfair_lock_unlock(&_lock);
  return v;
}
- (BOOL)isRecordingInitialized {
  os_unfair_lock_lock(&_lock);
  BOOL v = _recordingInitialized;
  os_unfair_lock_unlock(&_lock);
  return v;
}
- (BOOL)isRecording {
  os_unfair_lock_lock(&_lock);
  BOOL v = _recording;
  os_unfair_lock_unlock(&_lock);
  return v;
}

- (BOOL)initializeWithDelegate:(id<RTCAudioDeviceDelegate>)delegate {
  os_unfair_lock_lock(&_lock);
  _delegate = delegate;
  _getPlayoutData = [delegate.getPlayoutData copy];
  _initialized = YES;
  os_unfair_lock_unlock(&_lock);
  return YES;
}

- (BOOL)terminateDevice {
  [self stopPlayout];
  os_unfair_lock_lock(&_lock);
  _initialized = NO;
  _playoutInitialized = NO;
  _playing = NO;
  _delegate = nil;
  _getPlayoutData = nil;
  os_unfair_lock_unlock(&_lock);
  return YES;
}

- (BOOL)initializePlayout {
  os_unfair_lock_lock(&_lock);
  _playoutInitialized = YES;
  os_unfair_lock_unlock(&_lock);
  return YES;
}

- (BOOL)startPlayout {
  os_unfair_lock_lock(&_lock);
  if (_playing) {
    os_unfair_lock_unlock(&_lock);
    return YES;
  }
  _playoutInitialized = YES;
  os_unfair_lock_unlock(&_lock);

  pthread_mutex_lock(&_playMutex);
  _playThreadRunning = YES;
  pthread_create(&_playThread, NULL, PlayoutThreadMain, (__bridge void *)self);
  _playThreadValid = YES;
  pthread_mutex_unlock(&_playMutex);

  os_unfair_lock_lock(&_lock);
  _playing = YES;
  os_unfair_lock_unlock(&_lock);
  return YES;
}

- (BOOL)stopPlayout {
  pthread_t t = NULL;
  BOOL join = NO;
  pthread_mutex_lock(&_playMutex);
  if (_playThreadValid) {
    _playThreadRunning = NO;
    pthread_cond_signal(&_playCond);
    t = _playThread;
    _playThreadValid = NO;
    join = YES;
  }
  pthread_mutex_unlock(&_playMutex);
  if (join) pthread_join(t, NULL);

  os_unfair_lock_lock(&_lock);
  _playing = NO;
  os_unfair_lock_unlock(&_lock);
  return YES;
}

- (BOOL)initializeRecording {
  _recordingInitialized = YES;
  return YES;
}
- (BOOL)startRecording {
  _recording = YES;
  return YES;
}
- (BOOL)stopRecording {
  _recording = NO;
  return YES;
}

@end

// ---------------------------------------------------------------------------
// PeerConnection delegate
// ---------------------------------------------------------------------------
@interface LoopbackPCDelegate : NSObject <RTCPeerConnectionDelegate>
@property(nonatomic, copy) void (^onCandidate)(RTCIceCandidate *);
@property(nonatomic, copy) void (^onState)(RTCPeerConnectionState);
@end

@implementation LoopbackPCDelegate
- (void)peerConnection:(RTCPeerConnection *)pc didChangeSignalingState:(RTCSignalingState)stateChanged {
  (void)pc;
  (void)stateChanged;
}
- (void)peerConnection:(RTCPeerConnection *)pc didAddStream:(RTCMediaStream *)stream {
  (void)pc;
  (void)stream;
}
- (void)peerConnection:(RTCPeerConnection *)pc didRemoveStream:(RTCMediaStream *)stream {
  (void)pc;
  (void)stream;
}
- (void)peerConnectionShouldNegotiate:(RTCPeerConnection *)pc {
  (void)pc;
}
- (void)peerConnection:(RTCPeerConnection *)pc didChangeIceConnectionState:(RTCIceConnectionState)newState {
  (void)pc;
  (void)newState;
}
- (void)peerConnection:(RTCPeerConnection *)pc didChangeIceGatheringState:(RTCIceGatheringState)newState {
  (void)pc;
  (void)newState;
}
- (void)peerConnection:(RTCPeerConnection *)pc didGenerateIceCandidate:(RTCIceCandidate *)candidate {
  (void)pc;
  if (self.onCandidate) self.onCandidate(candidate);
}
- (void)peerConnection:(RTCPeerConnection *)pc didRemoveIceCandidates:(NSArray<RTCIceCandidate *> *)candidates {
  (void)pc;
  (void)candidates;
}
- (void)peerConnection:(RTCPeerConnection *)pc didOpenDataChannel:(RTCDataChannel *)dataChannel {
  (void)pc;
  (void)dataChannel;
}
- (void)peerConnection:(RTCPeerConnection *)pc didChangeConnectionState:(RTCPeerConnectionState)newState {
  (void)pc;
  if (self.onState) self.onState(newState);
}
- (void)peerConnection:(RTCPeerConnection *)pc didStartReceivingOnTransceiver:(RTCRtpTransceiver *)transceiver {
  (void)pc;
  (void)transceiver;
}
@end

// ---------------------------------------------------------------------------
// DSP: Hann-windowed Goertzel magnitude & RMS
// ---------------------------------------------------------------------------
static double GoertzelMagnitude(const double *samples, NSUInteger n, double sampleRate, double targetFreq) {
  if (n < 2) return 0.0;
  double omega = 2.0 * M_PI * targetFreq / sampleRate;
  double coeff = 2.0 * cos(omega);
  double s0 = 0.0, s1 = 0.0, s2 = 0.0;
  for (NSUInteger i = 0; i < n; ++i) {
    double w = 0.5 * (1.0 - cos(2.0 * M_PI * (double)i / (double)(n - 1)));
    s0 = samples[i] * w + coeff * s1 - s2;
    s2 = s1;
    s1 = s0;
  }
  double power = s1 * s1 + s2 * s2 - coeff * s1 * s2;
  if (power < 0.0) power = 0.0;
  return sqrt(power) / (0.25 * (double)n);
}

static double ComputeRms(const double *samples, NSUInteger n) {
  if (n == 0) return 0.0;
  double sum = 0.0;
  for (NSUInteger i = 0; i < n; ++i) sum += samples[i] * samples[i];
  return sqrt(sum / (double)n);
}

static double ToDb(double ratio) {
  if (ratio < 1e-9) return -180.0;
  return 20.0 * log10(ratio);
}

// ---------------------------------------------------------------------------
// Stdin/Stdout base64 line protocol so Dart drives the real SDP transforms
// ---------------------------------------------------------------------------
static NSString *ReadLineFromStdin(void) {
  NSMutableData *buf = [NSMutableData dataWithCapacity:4096];
  int ch = 0;
  while ((ch = fgetc(stdin)) != EOF) {
    if (ch == '\n') break;
    if (ch == '\r') continue;
    uint8_t b = (uint8_t)ch;
    [buf appendBytes:&b length:1];
  }
  if (buf.length == 0 && ch == EOF) return nil;
  return [[NSString alloc] initWithData:buf encoding:NSUTF8StringEncoding];
}

static NSString *Base64Encode(NSString *text) {
  NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
  return [data base64EncodedStringWithOptions:0];
}

static NSString *Base64Decode(NSString *b64) {
  NSData *data = [[NSData alloc] initWithBase64EncodedString:b64 options:0];
  if (!data) return nil;
  return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

static void EmitJsonResult(NSDictionary *dict) {
  NSError *err = nil;
  NSData *json = [NSJSONSerialization dataWithJSONObject:dict options:0 error:&err];
  if (!json) {
    printf("RESULT {\"error\":\"json_encode_failed\"}\n");
  } else {
    NSString *str = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
    printf("RESULT %s\n", str.UTF8String);
  }
  fflush(stdout);
}

static void RunInteractiveScenario(NSString *scenarioName) {
  ScreenShareAudioDevice *pubAudioDev = [[ScreenShareAudioDevice alloc] init];
  CapturingPlayoutAudioDevice *viewAudioDev = [[CapturingPlayoutAudioDevice alloc] init];

  RTCDefaultVideoEncoderFactory *enc1 = [[RTCDefaultVideoEncoderFactory alloc] init];
  RTCDefaultVideoDecoderFactory *dec1 = [[RTCDefaultVideoDecoderFactory alloc] init];
  RTCPeerConnectionFactory *pubFactory =
      [[RTCPeerConnectionFactory alloc] initWithEncoderFactory:enc1
                                                decoderFactory:dec1
                                                   audioDevice:pubAudioDev];

  RTCDefaultVideoEncoderFactory *enc2 = [[RTCDefaultVideoEncoderFactory alloc] init];
  RTCDefaultVideoDecoderFactory *dec2 = [[RTCDefaultVideoDecoderFactory alloc] init];
  RTCPeerConnectionFactory *viewFactory =
      [[RTCPeerConnectionFactory alloc] initWithEncoderFactory:enc2
                                                decoderFactory:dec2
                                                   audioDevice:viewAudioDev];

  RTCConfiguration *cfg = [[RTCConfiguration alloc] init];
  cfg.sdpSemantics = RTCSdpSemanticsUnifiedPlan;
  cfg.iceServers = @[];

  RTCMediaConstraints *pcConstraints =
      [[RTCMediaConstraints alloc] initWithMandatoryConstraints:nil optionalConstraints:nil];

  LoopbackPCDelegate *pubDel = [[LoopbackPCDelegate alloc] init];
  LoopbackPCDelegate *viewDel = [[LoopbackPCDelegate alloc] init];

  RTCPeerConnection *pubPC =
      [pubFactory peerConnectionWithConfiguration:cfg constraints:pcConstraints delegate:pubDel];
  RTCPeerConnection *viewPC =
      [viewFactory peerConnectionWithConfiguration:cfg constraints:pcConstraints delegate:viewDel];

  dispatch_semaphore_t connectedSem = dispatch_semaphore_create(0);
  __block BOOL pubConnected = NO;
  __block BOOL viewConnected = NO;

  __weak RTCPeerConnection *weakPubPC = pubPC;
  __weak RTCPeerConnection *weakViewPC = viewPC;

  pubDel.onCandidate = ^(RTCIceCandidate *cand) {
    [weakViewPC addIceCandidate:cand completionHandler:^(__unused NSError *err) {}];
  };
  viewDel.onCandidate = ^(RTCIceCandidate *cand) {
    [weakPubPC addIceCandidate:cand completionHandler:^(__unused NSError *err) {}];
  };
  pubDel.onState = ^(RTCPeerConnectionState st) {
    if (st == RTCPeerConnectionStateConnected) {
      pubConnected = YES;
      if (pubConnected && viewConnected) dispatch_semaphore_signal(connectedSem);
    }
  };
  viewDel.onState = ^(RTCPeerConnectionState st) {
    if (st == RTCPeerConnectionStateConnected) {
      viewConnected = YES;
      if (pubConnected && viewConnected) dispatch_semaphore_signal(connectedSem);
    }
  };

  // Match FlSpeak TS6 MID order: MID 0 = video (SendOnly), MID 1 = audio (SendOnly)
  RTCRtpTransceiverInit *videoSendInit = [[RTCRtpTransceiverInit alloc] init];
  videoSendInit.direction = RTCRtpTransceiverDirectionSendOnly;
  [pubPC addTransceiverOfType:RTCRtpMediaTypeVideo init:videoSendInit];

  NSDictionary<NSString *, NSString *> *audioOpt = @{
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
      [[RTCMediaConstraints alloc] initWithMandatoryConstraints:nil optionalConstraints:audioOpt];
  RTCAudioSource *audioSource = [pubFactory audioSourceWithConstraints:audioConstraints];
  RTCAudioTrack *audioTrack =
      [pubFactory audioTrackWithSource:audioSource trackId:@"loopback-audio-0"];
  [audioTrack setAudioProcessingOptions:[RTCAudioProcessingOptions rawOptions]];

  RTCRtpTransceiverInit *audioSendInit = [[RTCRtpTransceiverInit alloc] init];
  audioSendInit.direction = RTCRtpTransceiverDirectionSendOnly;
  audioSendInit.streamIds = @[@"loopback-stream"];
  [pubPC addTransceiverWithTrack:audioTrack init:audioSendInit];

  RTCRtpTransceiverInit *recvInit = [[RTCRtpTransceiverInit alloc] init];
  recvInit.direction = RTCRtpTransceiverDirectionRecvOnly;
  [viewPC addTransceiverOfType:RTCRtpMediaTypeVideo init:recvInit];
  [viewPC addTransceiverOfType:RTCRtpMediaTypeAudio init:recvInit];

  // Feed independent tones into ScreenShareAudioDevice: Left = 440 Hz, Right = 660 Hz
  [pubAudioDev beginCaptureSession];
  __block atomic_bool feedRunning;
  atomic_init(&feedRunning, true);
  dispatch_queue_t feedQueue = dispatch_queue_create("loopback.feed", DISPATCH_QUEUE_SERIAL);
  dispatch_async(feedQueue, ^{
    const double sr = 48000.0;
    const NSUInteger framesPer10ms = 480;
    int16_t buf[480 * 2];
    double phaseL = 0.0, phaseR = 0.0;
    const double stepL = 2.0 * M_PI * 440.0 / sr;
    const double stepR = 2.0 * M_PI * 660.0 / sr;
    uint64_t nextNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    while (atomic_load(&feedRunning)) {
      for (NSUInteger i = 0; i < framesPer10ms; ++i) {
        buf[i * 2] = (int16_t)lrint(sin(phaseL) * 16000.0);
        buf[i * 2 + 1] = (int16_t)lrint(sin(phaseR) * 16000.0);
        phaseL += stepL;
        phaseR += stepR;
        if (phaseL > 2.0 * M_PI) phaseL -= 2.0 * M_PI;
        if (phaseR > 2.0 * M_PI) phaseR -= 2.0 * M_PI;
      }
      [pubAudioDev pushCapturedAudioPCM:buf frameCount:framesPer10ms];
      nextNs += 10ULL * 1000ULL * 1000ULL;
      uint64_t nowNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
      if (nextNs > nowNs) {
        usleep((useconds_t)((nextNs - nowNs) / 1000ULL));
      }
    }
  });

  do {
    dispatch_semaphore_t stepSem = dispatch_semaphore_create(0);
    __block RTCSessionDescription *rawOffer = nil;
    __block NSError *stepErr = nil;
    RTCMediaConstraints *emptyConstraints =
        [[RTCMediaConstraints alloc] initWithMandatoryConstraints:nil optionalConstraints:nil];

    [pubPC offerForConstraints:emptyConstraints
             completionHandler:^(RTCSessionDescription *sdp, NSError *error) {
               rawOffer = sdp;
               stepErr = error;
               dispatch_semaphore_signal(stepSem);
             }];
    dispatch_semaphore_wait(stepSem, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    if (stepErr || !rawOffer) {
      EmitJsonResult(@{@"scenario" : scenarioName, @"error" : stepErr.localizedDescription ?: @"createOffer failed"});
      break;
    }

    printf("OFFER %s\n", Base64Encode(rawOffer.sdp).UTF8String);
    fflush(stdout);

    NSString *offerReply = ReadLineFromStdin();
    if (![offerReply hasPrefix:@"LOCAL_OFFER "]) {
      EmitJsonResult(@{@"scenario" : scenarioName, @"error" : @"missing LOCAL_OFFER"});
      break;
    }
    NSString *appliedOfferSdp = Base64Decode([offerReply substringFromIndex:12]);
    RTCSessionDescription *offerDesc =
        [[RTCSessionDescription alloc] initWithType:RTCSdpTypeOffer sdp:appliedOfferSdp];

    stepErr = nil;
    [pubPC setLocalDescription:offerDesc completionHandler:^(NSError *error) {
      stepErr = error;
      dispatch_semaphore_signal(stepSem);
    }];
    dispatch_semaphore_wait(stepSem, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    if (stepErr) {
      EmitJsonResult(@{@"scenario" : scenarioName, @"error" : [NSString stringWithFormat:@"pub setLocalDescription: %@", stepErr.localizedDescription]});
      break;
    }

    stepErr = nil;
    [viewPC setRemoteDescription:offerDesc completionHandler:^(NSError *error) {
      stepErr = error;
      dispatch_semaphore_signal(stepSem);
    }];
    dispatch_semaphore_wait(stepSem, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    if (stepErr) {
      EmitJsonResult(@{@"scenario" : scenarioName, @"error" : [NSString stringWithFormat:@"view setRemoteDescription: %@", stepErr.localizedDescription]});
      break;
    }

    __block RTCSessionDescription *rawAnswer = nil;
    stepErr = nil;
    [viewPC answerForConstraints:emptyConstraints
               completionHandler:^(RTCSessionDescription *sdp, NSError *error) {
                 rawAnswer = sdp;
                 stepErr = error;
                 dispatch_semaphore_signal(stepSem);
               }];
    dispatch_semaphore_wait(stepSem, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    if (stepErr || !rawAnswer) {
      EmitJsonResult(@{@"scenario" : scenarioName, @"error" : stepErr.localizedDescription ?: @"createAnswer failed"});
      break;
    }

    printf("ANSWER %s\n", Base64Encode(rawAnswer.sdp).UTF8String);
    fflush(stdout);

    NSString *answerReply = ReadLineFromStdin();
    if (![answerReply hasPrefix:@"LOCAL_ANSWER "]) {
      EmitJsonResult(@{@"scenario" : scenarioName, @"error" : @"missing LOCAL_ANSWER"});
      break;
    }
    NSString *appliedAnswerSdp = Base64Decode([answerReply substringFromIndex:13]);
    RTCSessionDescription *answerDesc =
        [[RTCSessionDescription alloc] initWithType:RTCSdpTypeAnswer sdp:appliedAnswerSdp];

    stepErr = nil;
    [viewPC setLocalDescription:answerDesc completionHandler:^(NSError *error) {
      stepErr = error;
      dispatch_semaphore_signal(stepSem);
    }];
    dispatch_semaphore_wait(stepSem, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    if (stepErr) {
      EmitJsonResult(@{@"scenario" : scenarioName, @"error" : [NSString stringWithFormat:@"view setLocalDescription: %@", stepErr.localizedDescription]});
      break;
    }

    stepErr = nil;
    [pubPC setRemoteDescription:answerDesc completionHandler:^(NSError *error) {
      stepErr = error;
      dispatch_semaphore_signal(stepSem);
    }];
    dispatch_semaphore_wait(stepSem, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    if (stepErr) {
      EmitJsonResult(@{@"scenario" : scenarioName, @"error" : [NSString stringWithFormat:@"pub setRemoteDescription: %@", stepErr.localizedDescription]});
      break;
    }

    long waitRes = dispatch_semaphore_wait(connectedSem, dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC));
    if (waitRes != 0) {
      EmitJsonResult(@{@"scenario" : scenarioName, @"error" : @"ICE connection timeout"});
      break;
    }

    // Wait for decoded audio to arrive and Opus/NetEQ to stabilize
    uint64_t waitStartNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    while ([viewAudioDev nonZeroPollCount] < 40) {
      if (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - waitStartNs > 5ULL * 1000ULL * 1000ULL * 1000ULL) {
        break;
      }
      usleep(20 * 1000);
    }
    usleep(400 * 1000);

    const NSUInteger captureFrames = 28800; // 0.6 s at 48 kHz
    [viewAudioDev startCapturingFrames:captureFrames];
    uint64_t capStartNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    while ([viewAudioDev capturedFrameCount] < captureFrames) {
      if (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - capStartNs > 3ULL * 1000ULL * 1000ULL * 1000ULL) {
        break;
      }
      usleep(20 * 1000);
    }

    double *left = (double *)calloc(captureFrames, sizeof(double));
    double *right = (double *)calloc(captureFrames, sizeof(double));
    NSUInteger got = [viewAudioDev stopCapturingAndCopyLeft:left right:right maxFrames:captureFrames];

    double lRms = ComputeRms(left, got);
    double rRms = ComputeRms(right, got);
    double *diff = (double *)calloc(got > 0 ? got : 1, sizeof(double));
    double *sum = (double *)calloc(got > 0 ? got : 1, sizeof(double));
    for (NSUInteger i = 0; i < got; ++i) {
      diff[i] = left[i] - right[i];
      sum[i] = left[i] + right[i];
    }
    double diffRms = ComputeRms(diff, got);
    double sumRms = ComputeRms(sum, got);
    double diffSumRatio = sumRms > 1e-9 ? diffRms / sumRms : 0.0;

    double l440 = GoertzelMagnitude(left, got, 48000.0, 440.0);
    double l660 = GoertzelMagnitude(left, got, 48000.0, 660.0);
    double l880 = GoertzelMagnitude(left, got, 48000.0, 880.0);
    double r440 = GoertzelMagnitude(right, got, 48000.0, 440.0);
    double r660 = GoertzelMagnitude(right, got, 48000.0, 660.0);
    double r1320 = GoertzelMagnitude(right, got, 48000.0, 1320.0);

    double leftIsolationDb = ToDb(l440 / fmax(l660, 1e-9));
    double rightIsolationDb = ToDb(r660 / fmax(r440, 1e-9));
    double leftDoubleSpeedMarginDb = ToDb(l440 / fmax(l880, 1e-9));
    double rightDoubleSpeedMarginDb = ToDb(r660 / fmax(r1320, 1e-9));

    EmitJsonResult(@{
      @"scenario" : scenarioName,
      @"connected" : @YES,
      @"capturedFrames" : @(got),
      @"leftRms" : @(lRms),
      @"rightRms" : @(rRms),
      @"diffSumRatio" : @(diffSumRatio),
      @"left440" : @(l440),
      @"left660" : @(l660),
      @"left880" : @(l880),
      @"right440" : @(r440),
      @"right660" : @(r660),
      @"right1320" : @(r1320),
      @"leftIsolationDb" : @(leftIsolationDb),
      @"rightIsolationDb" : @(rightIsolationDb),
      @"leftDoubleSpeedMarginDb" : @(leftDoubleSpeedMarginDb),
      @"rightDoubleSpeedMarginDb" : @(rightDoubleSpeedMarginDb),
    });

    free(left);
    free(right);
    free(diff);
    free(sum);
  } while (0);

  atomic_store(&feedRunning, false);
  dispatch_sync(feedQueue, ^{});
  [pubPC close];
  [viewPC close];
  [pubAudioDev terminateDevice];
  [viewAudioDev terminateDevice];
}

int main(int argc, const char *argv[]) {
  (void)argc;
  (void)argv;
  @autoreleasepool {
    RTCInitializeSSL();
    RTCSetMinDebugLogLevel(RTCLoggingSeverityError);

    while (true) {
      NSString *cmd = ReadLineFromStdin();
      if (!cmd || [cmd isEqualToString:@"QUIT"]) {
        break;
      }
      if ([cmd hasPrefix:@"RUN "]) {
        NSString *name = [cmd substringFromIndex:4];
        RunInteractiveScenario(name);
      }
    }

    RTCCleanupSSL();
  }
  return 0;
}
