#import "ScreenShareAudioCapturer.h"

#import <CoreGraphics/CoreGraphics.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <limits.h>
#import <os/lock.h>
#import <stdlib.h>
#import <unistd.h>

static NSString *const kScreenShareAudioCapturerErrorDomain = @"FlSpeak.ScreenShareAudioCapturer";

static BOOL ParseUnsignedInt32SourceId(NSString * _Nullable sourceId, uint32_t *outValue) {
  if (sourceId == nil || sourceId.length == 0 || outValue == NULL) {
    return NO;
  }
  const char *utf8 = sourceId.UTF8String;
  if (utf8 == NULL || utf8[0] == '\0' || utf8[0] == '-') {
    return NO;
  }
  char *endPtr = NULL;
  unsigned long long parsed = strtoull(utf8, &endPtr, 10);
  if (endPtr == utf8 || (endPtr != NULL && *endPtr != '\0') || parsed == 0 ||
      parsed > UINT32_MAX) {
    return NO;
  }
  *outValue = (uint32_t)parsed;
  return YES;
}

static NSError *MakeCapturerError(NSInteger code, NSString *description) {
  return [NSError errorWithDomain:kScreenShareAudioCapturerErrorDomain
                             code:code
                         userInfo:@{NSLocalizedDescriptionKey : description}];
}

@interface ScreenShareAudioCapturer () <SCStreamOutput, SCStreamDelegate> {
  os_unfair_lock _lock;
  BOOL _stoppedByClient;
  BOOL _didNotifyStopped;
  ScreenShareAudioSampleHandler _audioSampleHandler;
  ScreenShareAudioUnexpectedStopHandler _onUnexpectedStop;
}

@property(nonatomic, strong) dispatch_queue_t screenSinkQueue;
@property(nonatomic, strong) dispatch_queue_t audioQueue;
@property(nonatomic, strong, nullable) SCStream *stream;

@end

@implementation ScreenShareAudioCapturer

- (instancetype)init {
  self = [super init];
  if (self) {
    _lock = OS_UNFAIR_LOCK_INIT;
    _screenSinkQueue =
        dispatch_queue_create("FlSpeak.screenShareAudio.sck.screenSink", DISPATCH_QUEUE_SERIAL);
    _audioQueue = dispatch_queue_create(
        "FlSpeak.screenShareAudio.sck.audio",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,
                                                QOS_CLASS_USER_INTERACTIVE,
                                                0));
  }
  return self;
}

- (void)startCaptureWithSourceId:(NSString * _Nullable)sourceId
                      sourceType:(NSString *)sourceType
              audioSampleHandler:(ScreenShareAudioSampleHandler)audioSampleHandler
                onUnexpectedStop:(ScreenShareAudioUnexpectedStopHandler _Nullable)onUnexpectedStop
                       onStarted:(ScreenShareAudioStartCompletion)onStarted {
  BOOL isWindowMode = [sourceType isEqualToString:@"window"];
  BOOL isScreenMode = [sourceType isEqualToString:@"screen"];
  if (!isWindowMode && !isScreenMode) {
    onStarted(MakeCapturerError(-5, @"Unsupported screen audio sourceType"));
    return;
  }

  CGWindowID targetWindowId = kCGNullWindowID;
  if (isWindowMode) {
    uint32_t parsedWindowId = 0;
    if (!ParseUnsignedInt32SourceId(sourceId, &parsedWindowId)) {
      onStarted(MakeCapturerError(-5, @"Invalid numeric window ID for window audio"));
      return;
    }
    targetWindowId = (CGWindowID)parsedWindowId;
  }

  os_unfair_lock_lock(&_lock);
  _stoppedByClient = NO;
  _didNotifyStopped = NO;
  _audioSampleHandler = [audioSampleHandler copy];
  _onUnexpectedStop = [onUnexpectedStop copy];
  os_unfair_lock_unlock(&_lock);

  NSString *sourceIdCopy = [sourceId copy];
  [SCShareableContent
      getShareableContentExcludingDesktopWindows:NO
                             onScreenWindowsOnly:NO
                               completionHandler:^(SCShareableContent * _Nullable content,
                                                   NSError * _Nullable error) {
    os_unfair_lock_lock(&self->_lock);
    BOOL cancelled = self->_stoppedByClient;
    os_unfair_lock_unlock(&self->_lock);
    if (cancelled) {
      onStarted(MakeCapturerError(-4, @"Capture stopped"));
      return;
    }

    if (error != nil || content == nil) {
      onStarted(error ?: MakeCapturerError(-1, @"Failed to enumerate shareable content"));
      return;
    }

    SCContentFilter *filter = nil;
    if (isWindowMode) {
      NSError *filterError = nil;
      filter = [self buildWindowAudioFilterForWindowId:targetWindowId
                                           fromContent:content
                                                 error:&filterError];
      if (filter == nil) {
        onStarted(filterError ?: MakeCapturerError(-6, @"Failed to build window audio filter"));
        return;
      }
    } else {
      NSError *filterError = nil;
      filter = [self buildDisplayAudioFilterForSourceId:sourceIdCopy
                                            fromContent:content
                                                  error:&filterError];
      if (filter == nil) {
        onStarted(filterError ?: MakeCapturerError(-1, @"Failed to build display audio filter"));
        return;
      }
    }

    SCStreamConfiguration *config = [[SCStreamConfiguration alloc] init];
    // SCStream requires minimal valid video config (and a screen output sink)
    // to tick reliably across macOS 13-15 even when only audio is consumed.
    config.width = 2;
    config.height = 2;
    config.minimumFrameInterval = CMTimeMake(1, 1);
    config.queueDepth = 1;
    config.capturesAudio = YES;
    config.excludesCurrentProcessAudio = YES;
    config.sampleRate = 48000;
    config.channelCount = 2;

    SCStream *stream = [[SCStream alloc] initWithFilter:filter configuration:config delegate:self];

    NSError *addScreenError = nil;
    [stream addStreamOutput:self
                       type:SCStreamOutputTypeScreen
         sampleHandlerQueue:self.screenSinkQueue
                      error:&addScreenError];
    if (addScreenError != nil) {
      onStarted(addScreenError);
      return;
    }

    NSError *addAudioError = nil;
    [stream addStreamOutput:self
                       type:SCStreamOutputTypeAudio
         sampleHandlerQueue:self.audioQueue
                      error:&addAudioError];
    if (addAudioError != nil) {
      onStarted(addAudioError);
      return;
    }

    os_unfair_lock_lock(&self->_lock);
    if (self->_stoppedByClient) {
      os_unfair_lock_unlock(&self->_lock);
      onStarted(MakeCapturerError(-4, @"Capture stopped"));
      return;
    }
    self.stream = stream;
    os_unfair_lock_unlock(&self->_lock);

    [stream startCaptureWithCompletionHandler:^(NSError * _Nullable startError) {
      os_unfair_lock_lock(&self->_lock);
      BOOL stoppedDuringStart = self->_stoppedByClient;
      if (startError != nil || stoppedDuringStart) {
        if (self.stream == stream) {
          self.stream = nil;
        }
        self->_audioSampleHandler = nil;
        self->_onUnexpectedStop = nil;
      }
      os_unfair_lock_unlock(&self->_lock);

      if (startError != nil) {
        onStarted(startError);
        return;
      }
      if (stoppedDuringStart) {
        [stream stopCaptureWithCompletionHandler:^(__unused NSError * _Nullable stopErr) {}];
        onStarted(MakeCapturerError(-4, @"Capture stopped"));
        return;
      }
      onStarted(nil);
    }];
  }];
}

- (void)stopCaptureWithCompletion:(void (^ _Nullable)(void))completion {
  SCStream *stream = nil;
  os_unfair_lock_lock(&_lock);
  _stoppedByClient = YES;
  _audioSampleHandler = nil;
  _onUnexpectedStop = nil;
  stream = self.stream;
  self.stream = nil;
  os_unfair_lock_unlock(&_lock);

  if (stream == nil) {
    if (completion != nil) {
      completion();
    }
    return;
  }

  [stream stopCaptureWithCompletionHandler:^(__unused NSError * _Nullable error) {
    if (completion != nil) {
      completion();
    }
  }];
}

#pragma mark - Filter construction

- (SCContentFilter * _Nullable)buildDisplayAudioFilterForSourceId:(NSString * _Nullable)sourceId
                                                      fromContent:(SCShareableContent *)content
                                                            error:(NSError * _Nullable *)outError {
  SCDisplay *display = [self selectDisplayFromContent:content sourceId:sourceId];
  if (display == nil) {
    if (outError != NULL) {
      *outError = MakeCapturerError(-1, @"No matching display available for screen audio");
    }
    return nil;
  }

  pid_t currentPid = getpid();
  NSMutableArray<SCRunningApplication *> *selfApps = [NSMutableArray array];
  for (SCRunningApplication *app in content.applications) {
    if (app.processID == currentPid) {
      [selfApps addObject:app];
    }
  }

  if (selfApps.count > 0) {
    return [[SCContentFilter alloc] initWithDisplay:display
                              excludingApplications:selfApps
                                   exceptingWindows:@[]];
  }
  return [[SCContentFilter alloc] initWithDisplay:display excludingWindows:@[]];
}

- (SCContentFilter * _Nullable)buildWindowAudioFilterForWindowId:(CGWindowID)targetWindowId
                                                     fromContent:(SCShareableContent *)content
                                                           error:(NSError * _Nullable *)outError {
  SCWindow *targetWindow = nil;
  for (SCWindow *window in content.windows) {
    if (window.windowID == targetWindowId) {
      targetWindow = window;
      break;
    }
  }

  if (targetWindow == nil) {
    // Never fall back to display/system audio if the target window cannot be matched.
    if (outError != NULL) {
      *outError = MakeCapturerError(-6, @"Matching SCWindow not found for window audio");
    }
    return nil;
  }

  SCRunningApplication *owningApp = targetWindow.owningApplication;
  if (owningApp == nil) {
    // Never fall back to system audio if the target window has no owning application.
    if (outError != NULL) {
      *outError = MakeCapturerError(-7, @"Target window has no owning application for audio");
    }
    return nil;
  }

  // Prefer the canonical SCRunningApplication entry from content.applications when present.
  for (SCRunningApplication *app in content.applications) {
    if (app.processID == owningApp.processID) {
      owningApp = app;
      break;
    }
  }

  SCDisplay *targetDisplay = [self selectDisplayForWindow:targetWindow fromContent:content];
  if (targetDisplay == nil) {
    if (outError != NULL) {
      *outError = MakeCapturerError(-1, @"No display available for window audio filter");
    }
    return nil;
  }

  // Use an application-scoped SCContentFilter including only the target window's
  // owning application so macOS restricts audio capture to that application without
  // falling back to system audio or stalling when the window is minimized/off-screen.
  return [[SCContentFilter alloc] initWithDisplay:targetDisplay
                            includingApplications:@[ owningApp ]
                                 exceptingWindows:@[]];
}

- (SCDisplay * _Nullable)selectDisplayFromContent:(SCShareableContent *)content
                                         sourceId:(NSString * _Nullable)sourceId {
  if (content.displays.count == 0) {
    return nil;
  }

  uint32_t requestedDisplayId = 0;
  if (ParseUnsignedInt32SourceId(sourceId, &requestedDisplayId)) {
    CGDirectDisplayID targetDisplayId = (CGDirectDisplayID)requestedDisplayId;
    for (SCDisplay *display in content.displays) {
      if (display.displayID == targetDisplayId) {
        return display;
      }
    }
  }

  CGDirectDisplayID mainDisplay = CGMainDisplayID();
  for (SCDisplay *display in content.displays) {
    if (display.displayID == mainDisplay) {
      return display;
    }
  }

  return content.displays.firstObject;
}

- (SCDisplay * _Nullable)selectDisplayForWindow:(SCWindow *)window
                                    fromContent:(SCShareableContent *)content {
  if (content.displays.count == 0) {
    return nil;
  }

  SCDisplay *bestDisplay = nil;
  CGFloat bestArea = 0.0;
  CGRect windowFrame = window.frame;
  for (SCDisplay *display in content.displays) {
    CGRect intersection = CGRectIntersection(display.frame, windowFrame);
    if (!CGRectIsNull(intersection) && !CGRectIsEmpty(intersection)) {
      CGFloat area = intersection.size.width * intersection.size.height;
      if (area > bestArea) {
        bestArea = area;
        bestDisplay = display;
      }
    }
  }
  if (bestDisplay != nil) {
    return bestDisplay;
  }

  CGDirectDisplayID mainDisplay = CGMainDisplayID();
  for (SCDisplay *display in content.displays) {
    if (display.displayID == mainDisplay) {
      return display;
    }
  }

  return content.displays.firstObject;
}

#pragma mark - SCStreamOutput & SCStreamDelegate

- (void)stream:(SCStream *)stream
    didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer
                   ofType:(SCStreamOutputType)type {
  (void)stream;
  if (type != SCStreamOutputTypeAudio) {
    return;
  }

  ScreenShareAudioSampleHandler handler = nil;
  os_unfair_lock_lock(&_lock);
  if (!_stoppedByClient) {
    handler = _audioSampleHandler;
  }
  os_unfair_lock_unlock(&_lock);

  if (handler != nil) {
    handler(sampleBuffer);
  }
}

- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
  ScreenShareAudioUnexpectedStopHandler stoppedHandler = nil;
  os_unfair_lock_lock(&_lock);
  if (_stoppedByClient || _didNotifyStopped) {
    os_unfair_lock_unlock(&_lock);
    return;
  }
  _didNotifyStopped = YES;
  if (self.stream == stream) {
    self.stream = nil;
  }
  _audioSampleHandler = nil;
  stoppedHandler = _onUnexpectedStop;
  _onUnexpectedStop = nil;
  os_unfair_lock_unlock(&_lock);

  NSLog(@"ScreenShareAudioCapturer: stream stopped unexpectedly: %@", error);
  if (stoppedHandler != nil) {
    stoppedHandler(error);
  }
}

@end
