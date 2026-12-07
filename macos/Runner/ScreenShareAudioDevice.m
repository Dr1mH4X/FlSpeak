#import "ScreenShareAudioDevice.h"

#import <AudioToolbox/AudioToolbox.h>
#import <CoreAudio/CoreAudio.h>
#import <mach/mach_time.h>
#import <math.h>
#import <os/lock.h>
#import <pthread.h>
#import <stdatomic.h>
#import <stdlib.h>
#import <string.h>
#import <time.h>

static const double kScreenAudioSampleRate = 48000.0;
static const NSTimeInterval kScreenAudioIOBufferDuration = 0.01;

enum {
  kScreenAudioChannels = 2,
  kScreenAudioFramesPer10Ms = 480,
  kScreenAudioRingCapacityFrames = 9600,   // 200 ms capacity
  kScreenAudioRingMaxQueuedFrames = 4800,  // 100 ms latency cap
  kScreenAudioStackPcmFrames = 2048,
};

static inline int16_t FloatSampleToInt16(float sample) {
  if (!(sample >= -1.0f && sample <= 1.0f)) {
    if (sample > 1.0f) {
      sample = 1.0f;
    } else if (sample < -1.0f) {
      sample = -1.0f;
    } else {
      // NaN
      return 0;
    }
  }
  long scaled = lrintf(sample * 32767.0f);
  if (scaled > INT16_MAX) {
    return INT16_MAX;
  }
  if (scaled < INT16_MIN) {
    return INT16_MIN;
  }
  return (int16_t)scaled;
}

static inline void ZeroAudioBufferList(AudioBufferList *ioData,
                                       AudioUnitRenderActionFlags *ioActionFlags) {
  if (ioData != NULL) {
    for (UInt32 i = 0; i < ioData->mNumberBuffers; ++i) {
      if (ioData->mBuffers[i].mData != NULL && ioData->mBuffers[i].mDataByteSize > 0) {
        memset(ioData->mBuffers[i].mData, 0, ioData->mBuffers[i].mDataByteSize);
      }
    }
  }
  if (ioActionFlags != NULL) {
    *ioActionFlags |= kAudioUnitRenderAction_OutputIsSilence;
  }
}

@interface ScreenShareAudioDevice () {
@public
  os_unfair_lock _stateLock;
  os_unfair_lock _ringLock;

  id<RTCAudioDeviceDelegate> _delegate;
  RTCAudioDeviceGetPlayoutDataBlock _getPlayoutData;
  RTCAudioDeviceDeliverRecordedDataBlock _deliverRecordedData;

  BOOL _initialized;
  BOOL _playoutInitialized;
  BOOL _playing;
  BOOL _recordingInitialized;
  BOOL _recording;
  BOOL _hasStartedRecordingBefore;

  _Atomic(BOOL) _playingAtomic;
  _Atomic(NSUInteger) _captureSessionToken;

  AudioUnit _playoutUnit;

  dispatch_queue_t _routeQueue;
  AudioObjectPropertyListenerBlock _defaultOutputListener;
  BOOL _hasDefaultOutputListener;

  int16_t *_ringBuffer;
  NSUInteger _ringReadFrame;
  NSUInteger _ringWriteFrame;
  NSUInteger _ringAvailableFrames;

  pthread_t _recordThread;
  BOOL _recordThreadValid;
  BOOL _recordThreadRunning;
  pthread_mutex_t _recordThreadMutex;
  pthread_cond_t _recordThreadCond;
}

- (void)popCapturedAudioFrames:(NSUInteger)frameCount intoBuffer:(int16_t *)outBuffer;

@end

static OSStatus PlayoutRenderCallback(void *inRefCon,
                                      AudioUnitRenderActionFlags *ioActionFlags,
                                      const AudioTimeStamp *inTimeStamp,
                                      UInt32 inBusNumber,
                                      UInt32 inNumberFrames,
                                      AudioBufferList *ioData) {
  ScreenShareAudioDevice *device = (__bridge ScreenShareAudioDevice *)inRefCon;
  if (device == nil || !atomic_load(&device->_playingAtomic) || ioData == NULL ||
      ioData->mNumberBuffers < 1) {
    ZeroAudioBufferList(ioData, ioActionFlags);
    return noErr;
  }

  RTCAudioDeviceGetPlayoutDataBlock getPlayoutData = device->_getPlayoutData;
  const UInt32 expectedBytes =
      inNumberFrames * (UInt32)kScreenAudioChannels * (UInt32)sizeof(int16_t);
  if (getPlayoutData == nil || ioData->mBuffers[0].mData == NULL ||
      ioData->mBuffers[0].mDataByteSize < expectedBytes) {
    ZeroAudioBufferList(ioData, ioActionFlags);
    return noErr;
  }

  ioData->mBuffers[0].mDataByteSize = expectedBytes;
  OSStatus status = getPlayoutData(
      ioActionFlags, inTimeStamp, (NSInteger)inBusNumber, inNumberFrames, ioData);
  if (status != noErr) {
    ZeroAudioBufferList(ioData, ioActionFlags);
  }
  return noErr;
}

static void *RecordThreadMain(void *context) {
  @autoreleasepool {
    ScreenShareAudioDevice *device = (__bridge ScreenShareAudioDevice *)context;
    pthread_setname_np("FlSpeak.ScreenShareAudioRecord");

    const UInt32 framesPerTick = kScreenAudioFramesPer10Ms;
    const UInt32 channels = (UInt32)kScreenAudioChannels;
    const UInt32 bytesPerTick = framesPerTick * channels * (UInt32)sizeof(int16_t);
    const uint64_t intervalNs = 10ULL * 1000ULL * 1000ULL;

    int16_t pcmBuffer[kScreenAudioFramesPer10Ms * kScreenAudioChannels];
    Float64 sampleTime = 0.0;
    uint64_t nextTickNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);

    while (true) {
      pthread_mutex_lock(&device->_recordThreadMutex);
      nextTickNs += intervalNs;

      while (device->_recordThreadRunning) {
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
        pthread_cond_timedwait_relative_np(
            &device->_recordThreadCond, &device->_recordThreadMutex, &relTs);
      }

      BOOL stillRunning = device->_recordThreadRunning;
      pthread_mutex_unlock(&device->_recordThreadMutex);
      if (!stillRunning) {
        break;
      }

      [device popCapturedAudioFrames:framesPerTick intoBuffer:pcmBuffer];

      RTCAudioDeviceDeliverRecordedDataBlock deliverBlock = device->_deliverRecordedData;
      if (deliverBlock != nil) {
        AudioUnitRenderActionFlags flags = 0;
        AudioTimeStamp timestamp;
        memset(&timestamp, 0, sizeof(timestamp));
        timestamp.mFlags = kAudioTimeStampHostTimeValid | kAudioTimeStampSampleTimeValid;
        timestamp.mHostTime = mach_absolute_time();
        timestamp.mSampleTime = sampleTime;
        sampleTime += (Float64)framesPerTick;

        AudioBufferList abl;
        abl.mNumberBuffers = 1;
        abl.mBuffers[0].mNumberChannels = channels;
        abl.mBuffers[0].mDataByteSize = bytesPerTick;
        abl.mBuffers[0].mData = pcmBuffer;

        deliverBlock(&flags, &timestamp, 1, framesPerTick, &abl, NULL, NULL);
      }
    }
  }
  return NULL;
}

@implementation ScreenShareAudioDevice

- (instancetype)init {
  self = [super init];
  if (self) {
    _stateLock = OS_UNFAIR_LOCK_INIT;
    _ringLock = OS_UNFAIR_LOCK_INIT;
    atomic_init(&_playingAtomic, NO);
    atomic_init(&_captureSessionToken, 0);

    _routeQueue = dispatch_queue_create("FlSpeak.screenShareAudio.route", DISPATCH_QUEUE_SERIAL);
    _ringBuffer = (int16_t *)calloc(
        kScreenAudioRingCapacityFrames * (NSUInteger)kScreenAudioChannels, sizeof(int16_t));
    pthread_mutex_init(&_recordThreadMutex, NULL);
    pthread_cond_init(&_recordThreadCond, NULL);
  }
  return self;
}

- (void)dealloc {
  [self terminateDevice];
  pthread_cond_destroy(&_recordThreadCond);
  pthread_mutex_destroy(&_recordThreadMutex);
  if (_ringBuffer != NULL) {
    free(_ringBuffer);
    _ringBuffer = NULL;
  }
}

#pragma mark - RTCAudioDevice audio parameters

- (double)deviceInputSampleRate {
  return kScreenAudioSampleRate;
}

- (NSTimeInterval)inputIOBufferDuration {
  return kScreenAudioIOBufferDuration;
}

- (NSInteger)inputNumberOfChannels {
  return kScreenAudioChannels;
}

- (NSTimeInterval)inputLatency {
  return kScreenAudioIOBufferDuration;
}

- (double)deviceOutputSampleRate {
  return kScreenAudioSampleRate;
}

- (NSTimeInterval)outputIOBufferDuration {
  return kScreenAudioIOBufferDuration;
}

- (NSInteger)outputNumberOfChannels {
  return kScreenAudioChannels;
}

- (NSTimeInterval)outputLatency {
  return kScreenAudioIOBufferDuration;
}

- (BOOL)isInitialized {
  os_unfair_lock_lock(&_stateLock);
  BOOL value = _initialized;
  os_unfair_lock_unlock(&_stateLock);
  return value;
}

- (BOOL)isPlayoutInitialized {
  os_unfair_lock_lock(&_stateLock);
  BOOL value = _playoutInitialized;
  os_unfair_lock_unlock(&_stateLock);
  return value;
}

- (BOOL)isPlaying {
  os_unfair_lock_lock(&_stateLock);
  BOOL value = _playing;
  os_unfair_lock_unlock(&_stateLock);
  return value;
}

- (BOOL)isRecordingInitialized {
  os_unfair_lock_lock(&_stateLock);
  BOOL value = _recordingInitialized;
  os_unfair_lock_unlock(&_stateLock);
  return value;
}

- (BOOL)isRecording {
  os_unfair_lock_lock(&_stateLock);
  BOOL value = _recording;
  os_unfair_lock_unlock(&_stateLock);
  return value;
}

#pragma mark - RTCAudioDevice lifecycle

- (BOOL)initializeWithDelegate:(id<RTCAudioDeviceDelegate>)delegate {
  os_unfair_lock_lock(&_stateLock);
  if (_initialized) {
    os_unfair_lock_unlock(&_stateLock);
    return YES;
  }
  _delegate = delegate;
  _getPlayoutData = [delegate.getPlayoutData copy];
  _deliverRecordedData = [delegate.deliverRecordedData copy];
  _initialized = YES;
  os_unfair_lock_unlock(&_stateLock);

  [self registerDefaultOutputDeviceListener];
  return YES;
}

- (BOOL)terminateDevice {
  [self unregisterDefaultOutputDeviceListener];
  [self stopPlayout];
  [self stopRecording];
  [self disposePlayoutUnit];

  os_unfair_lock_lock(&_stateLock);
  _initialized = NO;
  _playoutInitialized = NO;
  _playing = NO;
  _recordingInitialized = NO;
  _recording = NO;
  _hasStartedRecordingBefore = NO;
  _delegate = nil;
  _getPlayoutData = nil;
  _deliverRecordedData = nil;
  os_unfair_lock_unlock(&_stateLock);

  return YES;
}

#pragma mark - Default output route monitoring

- (void)registerDefaultOutputDeviceListener {
  os_unfair_lock_lock(&_stateLock);
  if (_hasDefaultOutputListener) {
    os_unfair_lock_unlock(&_stateLock);
    return;
  }
  __weak typeof(self) weakSelf = self;
  AudioObjectPropertyListenerBlock listener =
      ^(UInt32 inNumberAddresses, const AudioObjectPropertyAddress *inAddresses) {
        (void)inNumberAddresses;
        (void)inAddresses;
        ScreenShareAudioDevice *strongSelf = weakSelf;
        if (strongSelf == nil) {
          return;
        }
        id<RTCAudioDeviceDelegate> delegate = nil;
        os_unfair_lock_lock(&strongSelf->_stateLock);
        if (strongSelf->_initialized && strongSelf->_playing) {
          delegate = strongSelf->_delegate;
        }
        os_unfair_lock_unlock(&strongSelf->_stateLock);
        if (delegate != nil) {
          [delegate dispatchAsync:^{
            [delegate notifyAudioOutputInterrupted];
          }];
        }
      };

  AudioObjectPropertyAddress address = {
      kAudioHardwarePropertyDefaultOutputDevice,
      kAudioObjectPropertyScopeGlobal,
      kAudioObjectPropertyElementMain,
  };
  OSStatus status = AudioObjectAddPropertyListenerBlock(
      kAudioObjectSystemObject, &address, _routeQueue, listener);
  if (status == noErr) {
    _defaultOutputListener = listener;
    _hasDefaultOutputListener = YES;
  } else {
    NSLog(@"ScreenShareAudioDevice: failed to add default output listener (%d)", (int)status);
  }
  os_unfair_lock_unlock(&_stateLock);
}

- (void)unregisterDefaultOutputDeviceListener {
  AudioObjectPropertyListenerBlock listener = nil;
  os_unfair_lock_lock(&_stateLock);
  if (_hasDefaultOutputListener) {
    listener = _defaultOutputListener;
    _defaultOutputListener = nil;
    _hasDefaultOutputListener = NO;
  }
  os_unfair_lock_unlock(&_stateLock);

  if (listener != nil) {
    AudioObjectPropertyAddress address = {
        kAudioHardwarePropertyDefaultOutputDevice,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain,
    };
    AudioObjectRemovePropertyListenerBlock(
        kAudioObjectSystemObject, &address, _routeQueue, listener);
  }
}

#pragma mark - Playout (output-only CoreAudio DefaultOutput)

- (BOOL)initializePlayout {
  os_unfair_lock_lock(&_stateLock);
  if (!_initialized) {
    os_unfair_lock_unlock(&_stateLock);
    return NO;
  }
  if (_playoutInitialized && _playoutUnit != NULL) {
    os_unfair_lock_unlock(&_stateLock);
    return YES;
  }
  os_unfair_lock_unlock(&_stateLock);

  AudioComponentDescription desc;
  memset(&desc, 0, sizeof(desc));
  desc.componentType = kAudioUnitType_Output;
  desc.componentSubType = kAudioUnitSubType_DefaultOutput;
  desc.componentManufacturer = kAudioUnitManufacturer_Apple;

  AudioComponent component = AudioComponentFindNext(NULL, &desc);
  if (component == NULL) {
    NSLog(@"ScreenShareAudioDevice: DefaultOutput AudioComponent not found");
    return NO;
  }

  AudioUnit unit = NULL;
  OSStatus status = AudioComponentInstanceNew(component, &unit);
  if (status != noErr || unit == NULL) {
    NSLog(@"ScreenShareAudioDevice: AudioComponentInstanceNew failed (%d)", (int)status);
    return NO;
  }

  AudioStreamBasicDescription asbd;
  memset(&asbd, 0, sizeof(asbd));
  asbd.mSampleRate = kScreenAudioSampleRate;
  asbd.mFormatID = kAudioFormatLinearPCM;
  asbd.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked;
  asbd.mFramesPerPacket = 1;
  asbd.mChannelsPerFrame = (UInt32)kScreenAudioChannels;
  asbd.mBitsPerChannel = 16;
  asbd.mBytesPerFrame = (UInt32)(kScreenAudioChannels * sizeof(int16_t));
  asbd.mBytesPerPacket = asbd.mBytesPerFrame;

  status = AudioUnitSetProperty(unit,
                                kAudioUnitProperty_StreamFormat,
                                kAudioUnitScope_Input,
                                0,
                                &asbd,
                                sizeof(asbd));
  if (status != noErr) {
    NSLog(@"ScreenShareAudioDevice: failed to set playout stream format (%d)", (int)status);
    AudioComponentInstanceDispose(unit);
    return NO;
  }

  AURenderCallbackStruct callbackStruct;
  callbackStruct.inputProc = PlayoutRenderCallback;
  callbackStruct.inputProcRefCon = (__bridge void *)self;
  status = AudioUnitSetProperty(unit,
                                kAudioUnitProperty_SetRenderCallback,
                                kAudioUnitScope_Input,
                                0,
                                &callbackStruct,
                                sizeof(callbackStruct));
  if (status != noErr) {
    NSLog(@"ScreenShareAudioDevice: failed to set playout render callback (%d)", (int)status);
    AudioComponentInstanceDispose(unit);
    return NO;
  }

  status = AudioUnitInitialize(unit);
  if (status != noErr) {
    NSLog(@"ScreenShareAudioDevice: AudioUnitInitialize failed (%d)", (int)status);
    AudioComponentInstanceDispose(unit);
    return NO;
  }

  os_unfair_lock_lock(&_stateLock);
  _playoutUnit = unit;
  _playoutInitialized = YES;
  os_unfair_lock_unlock(&_stateLock);
  return YES;
}

- (void)disposePlayoutUnit {
  AudioUnit unit = NULL;
  os_unfair_lock_lock(&_stateLock);
  unit = _playoutUnit;
  _playoutUnit = NULL;
  _playoutInitialized = NO;
  os_unfair_lock_unlock(&_stateLock);

  if (unit != NULL) {
    AudioOutputUnitStop(unit);
    AudioUnitUninitialize(unit);
    AudioComponentInstanceDispose(unit);
  }
}

- (BOOL)startPlayout {
  os_unfair_lock_lock(&_stateLock);
  if (!_initialized) {
    os_unfair_lock_unlock(&_stateLock);
    return NO;
  }
  if (_playing) {
    os_unfair_lock_unlock(&_stateLock);
    return YES;
  }
  BOOL needsInit = !_playoutInitialized || _playoutUnit == NULL;
  os_unfair_lock_unlock(&_stateLock);

  if (needsInit && ![self initializePlayout]) {
    return NO;
  }

  os_unfair_lock_lock(&_stateLock);
  AudioUnit unit = _playoutUnit;
  os_unfair_lock_unlock(&_stateLock);

  if (unit == NULL) {
    return NO;
  }

  atomic_store(&_playingAtomic, YES);
  OSStatus status = AudioOutputUnitStart(unit);
  if (status != noErr) {
    atomic_store(&_playingAtomic, NO);
    NSLog(@"ScreenShareAudioDevice: AudioOutputUnitStart failed (%d)", (int)status);
    return NO;
  }

  os_unfair_lock_lock(&_stateLock);
  _playing = YES;
  os_unfair_lock_unlock(&_stateLock);
  return YES;
}

- (BOOL)stopPlayout {
  atomic_store(&_playingAtomic, NO);

  os_unfair_lock_lock(&_stateLock);
  BOOL wasPlaying = _playing;
  AudioUnit unit = _playoutUnit;
  _playing = NO;
  os_unfair_lock_unlock(&_stateLock);

  if (wasPlaying && unit != NULL) {
    OSStatus status = AudioOutputUnitStop(unit);
    if (status != noErr) {
      NSLog(@"ScreenShareAudioDevice: AudioOutputUnitStop failed (%d)", (int)status);
    }
  }

  // Release the output AudioUnit when idle so macOS does not keep an audio output
  // stream open between watch sessions.
  [self disposePlayoutUnit];
  return YES;
}

#pragma mark - Recording (ScreenCaptureKit ring buffer -> 10 ms pacing thread)

- (BOOL)initializeRecording {
  os_unfair_lock_lock(&_stateLock);
  if (!_initialized) {
    os_unfair_lock_unlock(&_stateLock);
    return NO;
  }
  _recordingInitialized = YES;
  os_unfair_lock_unlock(&_stateLock);
  return YES;
}

- (BOOL)startRecording {
  os_unfair_lock_lock(&_stateLock);
  if (!_initialized) {
    os_unfair_lock_unlock(&_stateLock);
    return NO;
  }
  if (_recording) {
    os_unfair_lock_unlock(&_stateLock);
    return YES;
  }
  if (!_recordingInitialized) {
    _recordingInitialized = YES;
  }
  BOOL hadPreviousThread = _hasStartedRecordingBefore;
  id<RTCAudioDeviceDelegate> delegate = _delegate;
  os_unfair_lock_unlock(&_stateLock);

  if (hadPreviousThread && delegate != nil) {
    // Notify native ADM before spawning a new pacing thread so WebRTC resets
    // its input thread affinity checker.
    [delegate dispatchSync:^{
      [delegate notifyAudioInputInterrupted];
    }];
  }

  pthread_mutex_lock(&_recordThreadMutex);
  _recordThreadRunning = YES;
  pthread_attr_t attr;
  pthread_attr_init(&attr);
  pthread_attr_set_qos_class_np(&attr, QOS_CLASS_USER_INTERACTIVE, 0);
  int rc = pthread_create(&_recordThread, &attr, RecordThreadMain, (__bridge void *)self);
  pthread_attr_destroy(&attr);
  if (rc != 0) {
    _recordThreadRunning = NO;
    pthread_mutex_unlock(&_recordThreadMutex);
    NSLog(@"ScreenShareAudioDevice: failed to create record pacing thread (%d)", rc);
    return NO;
  }
  _recordThreadValid = YES;
  pthread_mutex_unlock(&_recordThreadMutex);

  os_unfair_lock_lock(&_stateLock);
  _recording = YES;
  _hasStartedRecordingBefore = YES;
  os_unfair_lock_unlock(&_stateLock);
  return YES;
}

- (BOOL)stopRecording {
  pthread_t threadToJoin = NULL;
  BOOL shouldJoin = NO;

  pthread_mutex_lock(&_recordThreadMutex);
  if (_recordThreadValid) {
    _recordThreadRunning = NO;
    pthread_cond_signal(&_recordThreadCond);
    threadToJoin = _recordThread;
    _recordThreadValid = NO;
    shouldJoin = YES;
  }
  pthread_mutex_unlock(&_recordThreadMutex);

  if (shouldJoin) {
    pthread_join(threadToJoin, NULL);
  }

  [self resetCaptureBuffer];

  os_unfair_lock_lock(&_stateLock);
  _recording = NO;
  _recordingInitialized = NO;
  os_unfair_lock_unlock(&_stateLock);
  return YES;
}

#pragma mark - Capture session & PCM ingestion

- (NSUInteger)beginCaptureSession {
  NSUInteger token = atomic_fetch_add(&_captureSessionToken, 1) + 1;
  [self resetCaptureBuffer];
  return token;
}

- (void)endCaptureSession:(NSUInteger)sessionToken {
  NSUInteger current = atomic_load(&_captureSessionToken);
  if (current == sessionToken &&
      atomic_compare_exchange_strong(&_captureSessionToken, &current, current + 1)) {
    [self resetCaptureBuffer];
  }
}

- (void)resetCaptureBuffer {
  os_unfair_lock_lock(&_ringLock);
  _ringReadFrame = 0;
  _ringWriteFrame = 0;
  _ringAvailableFrames = 0;
  os_unfair_lock_unlock(&_ringLock);
}

- (void)pushCapturedAudioPCM:(const int16_t *)interleavedSamples
                  frameCount:(NSUInteger)frameCount {
  if (interleavedSamples == NULL || frameCount == 0 || _ringBuffer == NULL) {
    return;
  }

  if (frameCount > kScreenAudioRingMaxQueuedFrames) {
    NSUInteger skipFrames = frameCount - kScreenAudioRingMaxQueuedFrames;
    interleavedSamples += skipFrames * (NSUInteger)kScreenAudioChannels;
    frameCount = kScreenAudioRingMaxQueuedFrames;
  }

  os_unfair_lock_lock(&_ringLock);
  if (_ringAvailableFrames + frameCount > kScreenAudioRingMaxQueuedFrames) {
    NSUInteger dropFrames = (_ringAvailableFrames + frameCount) - kScreenAudioRingMaxQueuedFrames;
    _ringReadFrame = (_ringReadFrame + dropFrames) % kScreenAudioRingCapacityFrames;
    _ringAvailableFrames -= dropFrames;
  }

  NSUInteger firstChunk = MIN(frameCount, kScreenAudioRingCapacityFrames - _ringWriteFrame);
  memcpy(_ringBuffer + (_ringWriteFrame * (NSUInteger)kScreenAudioChannels),
         interleavedSamples,
         firstChunk * (NSUInteger)kScreenAudioChannels * sizeof(int16_t));

  NSUInteger secondChunk = frameCount - firstChunk;
  if (secondChunk > 0) {
    memcpy(_ringBuffer,
           interleavedSamples + (firstChunk * (NSUInteger)kScreenAudioChannels),
           secondChunk * (NSUInteger)kScreenAudioChannels * sizeof(int16_t));
  }

  _ringWriteFrame = (_ringWriteFrame + frameCount) % kScreenAudioRingCapacityFrames;
  _ringAvailableFrames += frameCount;
  os_unfair_lock_unlock(&_ringLock);
}

- (void)popCapturedAudioFrames:(NSUInteger)frameCount intoBuffer:(int16_t *)outBuffer {
  if (outBuffer == NULL || frameCount == 0) {
    return;
  }

  NSUInteger toRead = 0;
  os_unfair_lock_lock(&_ringLock);
  if (_ringBuffer != NULL && _ringAvailableFrames > 0) {
    toRead = MIN(frameCount, _ringAvailableFrames);
    NSUInteger firstChunk = MIN(toRead, kScreenAudioRingCapacityFrames - _ringReadFrame);
    memcpy(outBuffer,
           _ringBuffer + (_ringReadFrame * (NSUInteger)kScreenAudioChannels),
           firstChunk * (NSUInteger)kScreenAudioChannels * sizeof(int16_t));

    NSUInteger secondChunk = toRead - firstChunk;
    if (secondChunk > 0) {
      memcpy(outBuffer + (firstChunk * (NSUInteger)kScreenAudioChannels),
             _ringBuffer,
             secondChunk * (NSUInteger)kScreenAudioChannels * sizeof(int16_t));
    }

    _ringReadFrame = (_ringReadFrame + toRead) % kScreenAudioRingCapacityFrames;
    _ringAvailableFrames -= toRead;
  }
  os_unfair_lock_unlock(&_ringLock);

  if (toRead < frameCount) {
    memset(outBuffer + (toRead * (NSUInteger)kScreenAudioChannels),
           0,
           (frameCount - toRead) * (NSUInteger)kScreenAudioChannels * sizeof(int16_t));
  }
}

- (void)handleAudioSampleBuffer:(CMSampleBufferRef)sampleBuffer
                   sessionToken:(NSUInteger)sessionToken {
  if (sampleBuffer == NULL || !CMSampleBufferDataIsReady(sampleBuffer)) {
    return;
  }
  if (atomic_load(&_captureSessionToken) != sessionToken) {
    return;
  }

  CMItemCount rawNumSamples = CMSampleBufferGetNumSamples(sampleBuffer);
  if (rawNumSamples <= 0) {
    return;
  }

  CMFormatDescriptionRef formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer);
  if (formatDesc == NULL) {
    return;
  }

  const AudioStreamBasicDescription *asbd =
      CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc);
  if (asbd == NULL || asbd->mFormatID != kAudioFormatLinearPCM || asbd->mChannelsPerFrame == 0 ||
      asbd->mSampleRate <= 0.0) {
    return;
  }
  if ((asbd->mFormatFlags & kAudioFormatFlagIsBigEndian) != 0) {
    return;
  }

  size_t ablSizeNeeded = 0;
  OSStatus status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
      sampleBuffer, &ablSizeNeeded, NULL, 0, NULL, NULL, 0, NULL);
  if (status != noErr || ablSizeNeeded == 0) {
    return;
  }

  uint8_t stackAblStorage[256];
  AudioBufferList *heapAbl = NULL;
  AudioBufferList *abl = NULL;
  if (ablSizeNeeded <= sizeof(stackAblStorage)) {
    abl = (AudioBufferList *)stackAblStorage;
  } else {
    heapAbl = (AudioBufferList *)malloc(ablSizeNeeded);
    if (heapAbl == NULL) {
      return;
    }
    abl = heapAbl;
  }

  CMBlockBufferRef blockBuffer = NULL;
  status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
      sampleBuffer,
      NULL,
      abl,
      ablSizeNeeded,
      kCFAllocatorDefault,
      kCFAllocatorDefault,
      kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
      &blockBuffer);
  if (status != noErr || abl->mNumberBuffers == 0) {
    if (blockBuffer != NULL) {
      CFRelease(blockBuffer);
    }
    if (heapAbl != NULL) {
      free(heapAbl);
    }
    return;
  }

  const BOOL isFloat = (asbd->mFormatFlags & kAudioFormatFlagIsFloat) != 0;
  const BOOL isSignedInt = (asbd->mFormatFlags & kAudioFormatFlagIsSignedInteger) != 0;
  const BOOL isNonInterleaved = (asbd->mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0;
  const UInt32 channels = asbd->mChannelsPerFrame;
  const UInt32 bitsPerChannel = asbd->mBitsPerChannel;

  NSUInteger frameCount = (NSUInteger)rawNumSamples;

  // Allocate stereo S16LE conversion buffer (stack for typical callbacks <= 2048 frames).
  int16_t stackPcm[kScreenAudioStackPcmFrames * kScreenAudioChannels];
  int16_t *heapPcm = NULL;
  int16_t *stereoPcm = stackPcm;
  if (frameCount > kScreenAudioStackPcmFrames) {
    heapPcm = (int16_t *)malloc(frameCount * (NSUInteger)kScreenAudioChannels * sizeof(int16_t));
    if (heapPcm == NULL) {
      if (blockBuffer != NULL) {
        CFRelease(blockBuffer);
      }
      if (heapAbl != NULL) {
        free(heapAbl);
      }
      return;
    }
    stereoPcm = heapPcm;
  }

  NSUInteger convertedFrames = 0;

  if (isFloat && bitsPerChannel == 32) {
    if (isNonInterleaved) {
      if (abl->mBuffers[0].mData != NULL) {
        const float *left = (const float *)abl->mBuffers[0].mData;
        NSUInteger maxLeft = abl->mBuffers[0].mDataByteSize / sizeof(float);
        const float *right = left;
        NSUInteger maxRight = maxLeft;
        if (abl->mNumberBuffers >= 2 && abl->mBuffers[1].mData != NULL) {
          right = (const float *)abl->mBuffers[1].mData;
          maxRight = abl->mBuffers[1].mDataByteSize / sizeof(float);
        }
        convertedFrames = MIN(frameCount, MIN(maxLeft, maxRight));
        for (NSUInteger i = 0; i < convertedFrames; ++i) {
          stereoPcm[i * 2] = FloatSampleToInt16(left[i]);
          stereoPcm[i * 2 + 1] = FloatSampleToInt16(right[i]);
        }
      }
    } else if (abl->mBuffers[0].mData != NULL) {
      const float *src = (const float *)abl->mBuffers[0].mData;
      NSUInteger maxFrames = abl->mBuffers[0].mDataByteSize / (sizeof(float) * channels);
      convertedFrames = MIN(frameCount, maxFrames);
      for (NSUInteger i = 0; i < convertedFrames; ++i) {
        const float *framePtr = src + (i * channels);
        float l = framePtr[0];
        float r = (channels >= 2) ? framePtr[1] : l;
        stereoPcm[i * 2] = FloatSampleToInt16(l);
        stereoPcm[i * 2 + 1] = FloatSampleToInt16(r);
      }
    }
  } else if (isSignedInt && bitsPerChannel == 16) {
    if (isNonInterleaved) {
      if (abl->mBuffers[0].mData != NULL) {
        const int16_t *left = (const int16_t *)abl->mBuffers[0].mData;
        NSUInteger maxLeft = abl->mBuffers[0].mDataByteSize / sizeof(int16_t);
        const int16_t *right = left;
        NSUInteger maxRight = maxLeft;
        if (abl->mNumberBuffers >= 2 && abl->mBuffers[1].mData != NULL) {
          right = (const int16_t *)abl->mBuffers[1].mData;
          maxRight = abl->mBuffers[1].mDataByteSize / sizeof(int16_t);
        }
        convertedFrames = MIN(frameCount, MIN(maxLeft, maxRight));
        for (NSUInteger i = 0; i < convertedFrames; ++i) {
          stereoPcm[i * 2] = left[i];
          stereoPcm[i * 2 + 1] = right[i];
        }
      }
    } else if (abl->mBuffers[0].mData != NULL) {
      const int16_t *src = (const int16_t *)abl->mBuffers[0].mData;
      NSUInteger maxFrames = abl->mBuffers[0].mDataByteSize / (sizeof(int16_t) * channels);
      convertedFrames = MIN(frameCount, maxFrames);
      if (channels == 2) {
        memcpy(stereoPcm, src, convertedFrames * 2 * sizeof(int16_t));
      } else {
        for (NSUInteger i = 0; i < convertedFrames; ++i) {
          const int16_t *framePtr = src + (i * channels);
          int16_t l = framePtr[0];
          int16_t r = (channels >= 2) ? framePtr[1] : l;
          stereoPcm[i * 2] = l;
          stereoPcm[i * 2 + 1] = r;
        }
      }
    }
  } else if (isSignedInt && bitsPerChannel == 32) {
    if (isNonInterleaved) {
      if (abl->mBuffers[0].mData != NULL) {
        const int32_t *left = (const int32_t *)abl->mBuffers[0].mData;
        NSUInteger maxLeft = abl->mBuffers[0].mDataByteSize / sizeof(int32_t);
        const int32_t *right = left;
        NSUInteger maxRight = maxLeft;
        if (abl->mNumberBuffers >= 2 && abl->mBuffers[1].mData != NULL) {
          right = (const int32_t *)abl->mBuffers[1].mData;
          maxRight = abl->mBuffers[1].mDataByteSize / sizeof(int32_t);
        }
        convertedFrames = MIN(frameCount, MIN(maxLeft, maxRight));
        for (NSUInteger i = 0; i < convertedFrames; ++i) {
          stereoPcm[i * 2] = (int16_t)(left[i] >> 16);
          stereoPcm[i * 2 + 1] = (int16_t)(right[i] >> 16);
        }
      }
    } else if (abl->mBuffers[0].mData != NULL) {
      const int32_t *src = (const int32_t *)abl->mBuffers[0].mData;
      NSUInteger maxFrames = abl->mBuffers[0].mDataByteSize / (sizeof(int32_t) * channels);
      convertedFrames = MIN(frameCount, maxFrames);
      for (NSUInteger i = 0; i < convertedFrames; ++i) {
        const int32_t *framePtr = src + (i * channels);
        int16_t l = (int16_t)(framePtr[0] >> 16);
        int16_t r = (channels >= 2) ? (int16_t)(framePtr[1] >> 16) : l;
        stereoPcm[i * 2] = l;
        stereoPcm[i * 2 + 1] = r;
      }
    }
  }

  if (convertedFrames > 0 && atomic_load(&_captureSessionToken) == sessionToken) {
    if (fabs(asbd->mSampleRate - kScreenAudioSampleRate) < 1.0) {
      [self pushCapturedAudioPCM:stereoPcm frameCount:convertedFrames];
    } else {
      // Linear resample to 48 kHz if ScreenCaptureKit delivers a different rate.
      double ratio = kScreenAudioSampleRate / asbd->mSampleRate;
      NSUInteger outFrames = (NSUInteger)llround((double)convertedFrames * ratio);
      if (outFrames > 0) {
        int16_t *resampled =
            (int16_t *)malloc(outFrames * (NSUInteger)kScreenAudioChannels * sizeof(int16_t));
        if (resampled != NULL) {
          for (NSUInteger i = 0; i < outFrames; ++i) {
            double srcPos = (double)i / ratio;
            NSUInteger idx0 = (NSUInteger)srcPos;
            if (idx0 >= convertedFrames) {
              idx0 = convertedFrames - 1;
            }
            NSUInteger idx1 = (idx0 + 1 < convertedFrames) ? (idx0 + 1) : idx0;
            double frac = srcPos - (double)idx0;
            if (frac < 0.0) {
              frac = 0.0;
            } else if (frac > 1.0) {
              frac = 1.0;
            }
            double l = (double)stereoPcm[idx0 * 2] * (1.0 - frac) +
                       (double)stereoPcm[idx1 * 2] * frac;
            double r = (double)stereoPcm[idx0 * 2 + 1] * (1.0 - frac) +
                       (double)stereoPcm[idx1 * 2 + 1] * frac;
            resampled[i * 2] = (int16_t)lrint(l);
            resampled[i * 2 + 1] = (int16_t)lrint(r);
          }
          if (atomic_load(&_captureSessionToken) == sessionToken) {
            [self pushCapturedAudioPCM:resampled frameCount:outFrames];
          }
          free(resampled);
        }
      }
    }
  }

  if (heapPcm != NULL) {
    free(heapPcm);
  }
  if (blockBuffer != NULL) {
    CFRelease(blockBuffer);
  }
  if (heapAbl != NULL) {
    free(heapAbl);
  }
}

@end
