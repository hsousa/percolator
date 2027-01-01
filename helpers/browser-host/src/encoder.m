#import "encoder.h"

#import <CoreMedia/CoreMedia.h>
#import <QuartzCore/QuartzCore.h>
#import <VideoToolbox/VideoToolbox.h>

// kVTProfileLevel_HEVC_Main444_AutoLevel: VideoToolbox exports it, the SDK headers don't declare it.
static const CFStringRef kProfileHEVCMain444 = CFSTR("HEVC_Main444_AutoLevel");

static double gRetryInterval = 1;

void PBHEncoderSetRetryIntervalForTesting(double seconds) { gRetryInterval = seconds; }

static void (*gErrorHook)(OSStatus) = NULL;

void PBHEncoderSetErrorHookForTesting(void (*hook)(OSStatus)) { gErrorHook = hook; }

static void reportError(OSStatus status) {
  if (gErrorHook) gErrorHook(status);
}

static uint64_t hostMicros(void) {
  return (uint64_t)(CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())) * 1e6);
}

@interface PBHEncoder ()
- (void)emit:(CMSampleBufferRef)sample refresh:(BOOL)refresh content:(uint32_t)content;
@end

// The session's output refcon: the encoder, weakly. VideoToolbox keeps it
// until the session is invalidated, so a frame still in flight then finds no
// encoder rather than a freed one.
@interface PBHEncoderBox : NSObject
@property(weak) PBHEncoder *encoder;
@end
@implementation PBHEncoderBox
@end

@implementation PBHEncoder {
  VTCompressionSessionRef _session;
  VTPixelTransferSessionRef _scaler;
  CVPixelBufferPoolRef _pool;
  int _width, _height;  // encoded size
  int _srcW, _srcH;     // source size the session was made for
  int _maxPixels;
  CFStringRef _primaries;  // of the session's frames (a CoreVideo constant)
  BOOL _wantKey, _wantRefresh;
  BOOL _anyAcked;
  NSMutableArray<NSNumber *> *_acked;
  // LTR tokens (+1, as in PBHFrameInfo.ltr) this session issued since its last start, oldest first, at most
  // kIssuedCap (main queue only): an acknowledgement of anything else (a stale or made-up token) is ignored.
  NSMutableOrderedSet<NSNumber *> *_issued;
  uint64_t _gen;  // bumped on every start: output of an earlier session never lands in _issued
  PBHEncoderOutput _output;
  void *_box;
  CFAbsoluteTime _failedAt;
}

- (instancetype)initWithBitrate:(int)bitsPerSecond fps:(int)fps maxPixels:(int)maxPixels output:(PBHEncoderOutput)output {
  if ((self = [super init])) {
    _bitrate = bitsPerSecond;
    _fps = fps > 0 ? fps : 60;
    _maxPixels = maxPixels;
    _output = [output copy];
    _acked = [NSMutableArray array];
    _issued = [NSMutableOrderedSet orderedSet];
    _wantKey = YES;
  }
  return self;
}

- (void)dealloc {
  [self invalidate];
}

- (void)invalidate {
  if (_session) {
    VTCompressionSessionCompleteFrames(_session, kCMTimeInvalid);
    VTCompressionSessionInvalidate(_session);
    CFRelease(_session);
    _session = NULL;
  }
  if (_box) {
    ((__bridge PBHEncoderBox *)_box).encoder = nil;
    CFRelease(_box);
    _box = NULL;
  }
  if (_scaler) {
    VTPixelTransferSessionInvalidate(_scaler);
    CFRelease(_scaler);
    _scaler = NULL;
  }
  if (_pool) {
    CVPixelBufferPoolRelease(_pool);
    _pool = NULL;
  }
}

- (void)setBitrate:(int)bitrate {
  _bitrate = bitrate;
  if (_session) [self applyBitrate];
}

- (void)applyBitrate {
  VTSessionSetProperty(_session, kVTCompressionPropertyKey_AverageBitRate, (__bridge CFNumberRef) @(_bitrate));
  // Outside low-latency mode the average alone overshoots. Bytes per second: a shorter window made larger peaks.
  if (_fullColour) VTSessionSetProperty(_session, kVTCompressionPropertyKey_DataRateLimits, (__bridge CFArrayRef) @[ @(_bitrate / 8), @1 ]);
}

- (void)setFps:(int)fps {
  _fps = fps > 0 ? fps : 60;
  if (_session) VTSessionSetProperty(_session, kVTCompressionPropertyKey_ExpectedFrameRate, (__bridge CFNumberRef) @(_fps));
}

- (void)requestKeyframe {
  _wantKey = YES;
}

- (int)maxPixels {
  return _maxPixels;
}

- (void)setMaxPixels:(int)maxPixels {
  if (maxPixels == _maxPixels) return;
  _maxPixels = maxPixels;
  // The next frame starts a new session at the new size (start: clears the issued LTRs), as a keyframe.
  [self invalidate];
  _srcW = _srcH = 0;
  _wantKey = YES;
}

- (void)requestRefresh {
  _wantRefresh = YES;
}

- (NSUInteger)acknowledgeLTR:(NSArray<NSNumber *> *)tokens {
  NSUInteger taken = 0;
  for (NSNumber *t in tokens) {
    if (![t isKindOfClass:NSNumber.class] || t.unsignedLongLongValue == 0) continue;
    NSNumber *plus1 = @(t.unsignedLongLongValue);
    if (![_issued containsObject:plus1]) continue;
    [_issued removeObject:plus1];
    [_acked addObject:@(t.unsignedLongLongValue - 1)];
    taken++;
  }
  return taken;
}

static const NSUInteger kIssuedCap = 64;

enum { kRecoveryKey = 1, kRecoveryRefresh = 2 };
// A frame's refcon: recovery in the low 2 bits, its content above.
static const int kContentShift = 2;

static void outputCallback(void *refcon, void *frameRefcon, OSStatus status, VTEncodeInfoFlags flags, CMSampleBufferRef sample) {
  PBHEncoder *enc = ((__bridge PBHEncoderBox *)refcon).encoder;
  if (!enc) return;
  uint64_t refValue = (uint64_t)(uintptr_t)frameRefcon;
  int recovery = (int)(refValue & 3);
  if (status != noErr || !sample || (flags & kVTEncodeInfo_FrameDropped)) {
    // A dropped keyframe or refresh: ask again with the next frame. A P
    // frame that failed with an error (not a drop: noErr and no sample, or the
    // dropped flag; later frames never reference those) may leave the viewer's
    // references behind the encoder's: a keyframe.
    __weak PBHEncoder *w = enc;
    BOOL failed = status != noErr;  // noErr with no sample is a drop
    if (failed) reportError(status);
    dispatch_async(dispatch_get_main_queue(), ^{
      PBHEncoder *e = w;
      if (e.onDropped) e.onDropped();
    });
    if (recovery == kRecoveryKey || (recovery == 0 && failed)) {
      if (recovery == 0) PBHLogNS(@"encoder: frame failed (%d), keyframe next", (int)status);
      dispatch_async(dispatch_get_main_queue(), ^{ [w requestKeyframe]; });
    }
    if (recovery == kRecoveryRefresh) dispatch_async(dispatch_get_main_queue(), ^{ [w requestRefresh]; });
    return;
  }
  [enc emit:sample refresh:recovery == kRecoveryRefresh content:(uint32_t)(refValue >> kContentShift)];
}

// P3 when the buffer says so, else BT.709 (= sRGB's).
static CFStringRef PrimariesOf(CVPixelBufferRef buffer) {
  CFTypeRef said = CVBufferCopyAttachment(buffer, kCVImageBufferColorPrimariesKey, NULL);
  BOOL p3 = said && CFEqual(said, kCVImageBufferColorPrimaries_P3_D65);
  if (said) CFRelease(said);
  return p3 ? kCVImageBufferColorPrimaries_P3_D65 : kCVImageBufferColorPrimaries_ITU_R_709_2;
}

- (BOOL)start:(int)srcW height:(int)srcH {
  [self invalidate];
  _srcW = _width = srcW;
  _srcH = _height = srcH;
  if (_maxPixels > 0 && (long)srcW * srcH > _maxPixels) {
    double k = sqrt((double)_maxPixels / ((double)srcW * srcH));
    _width = ((int)(srcW * k)) & ~1;
    _height = ((int)(srcH * k)) & ~1;
  }
  // The hardware encoder: 4096 a side and a 4K frame's area.
  double fit = MIN(1.0, MIN(4096.0 / _width, 4096.0 / _height));
  fit = MIN(fit, sqrt(4096.0 * 2304.0 / ((double)_width * _height)));
  if (fit < 1) {
    _width = ((int)(_width * fit)) & ~1;
    _height = ((int)(_height * fit)) & ~1;
  }
  // 4:2:0 needs even sizes (4:4:4 keeps to them, so a switch never resizes): an odd one is encoded one pixel smaller, on
  // purpose (else the decoder crops it anyway). Callers should send even
  // sizes; the screencast crops its frames to even before they get here.
  if ((_width | _height) & 1) {
    PBHLogNS(@"encoder: %dx%d is odd, encoding %dx%d", _width, _height, _width & ~1, _height & ~1);
    _width &= ~1;
    _height &= ~1;
  }
  if (_width < 2 || _height < 2) {
    _failedAt = CFAbsoluteTimeGetCurrent();
    _startFailures++;
    return NO;
  }
  PBHEncoderBox *box = [PBHEncoderBox new];
  box.encoder = self;
  CFStringRef mode = _fullColour ? kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder
                                 : kVTVideoEncoderSpecification_EnableLowLatencyRateControl;
  NSDictionary *spec = @{(__bridge NSString *)mode : @YES};
  OSStatus s = VTCompressionSessionCreate(NULL, _width, _height, _fullColour ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264,
                                          (__bridge CFDictionaryRef)spec, NULL, NULL, outputCallback, (__bridge void *)box, &_session);
  if (s == noErr && _fullColour) {
    s = VTSessionSetProperty(_session, kVTCompressionPropertyKey_ProfileLevel, kProfileHEVCMain444);
    if (s != noErr) {  // it would encode 4:2:0
      VTCompressionSessionInvalidate(_session);
      CFRelease(_session);
    }
  }
  if (s != noErr) {
    reportError(s);
    if (_failedAt == 0) PBHLogNS(@"encoder: VTCompressionSessionCreate %d (trying again each second)", (int)s);
    _failedAt = CFAbsoluteTimeGetCurrent();
    _startFailures++;
    _session = NULL;
    return NO;
  }
  _failedAt = 0;
  _startFailures = 0;
  _box = (__bridge_retained void *)box;
  VTSessionSetProperty(_session, kVTCompressionPropertyKey_RealTime, kCFBooleanTrue);
  VTSessionSetProperty(_session, kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse);
  if (!_fullColour &&
      VTSessionSetProperty(_session, kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_ConstrainedHigh_AutoLevel) != noErr) {
    VTSessionSetProperty(_session, kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_ConstrainedBaseline_AutoLevel);
  }
  [self applyBitrate];
  VTSessionSetProperty(_session, kVTCompressionPropertyKey_ExpectedFrameRate, (__bridge CFNumberRef) @(_fps));
  // Keyframes only when asked (a new viewer, a lost frame).
  VTSessionSetProperty(_session, kVTCompressionPropertyKey_MaxKeyFrameInterval, (__bridge CFNumberRef) @(INT32_MAX));
  VTSessionSetProperty(_session, kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, kCFBooleanTrue);
  // The frames' colours (screencast.mm decode) said in the stream, or a viewer guesses BT.709 video gamma.
  VTSessionSetProperty(_session, kVTCompressionPropertyKey_ColorPrimaries, _primaries);
  VTSessionSetProperty(_session, kVTCompressionPropertyKey_TransferFunction, kCMFormatDescriptionTransferFunction_sRGB);
  VTSessionSetProperty(_session, kVTCompressionPropertyKey_YCbCrMatrix, kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2);
  // Long-term references for loss recovery (tokens belong to this session).
  _ltrEnabled = !_fullColour && VTSessionSetProperty(_session, kVTCompressionPropertyKey_EnableLTR, kCFBooleanTrue) == noErr;
  _anyAcked = NO;
  [_acked removeAllObjects];
  [_issued removeAllObjects];
  _gen++;
  VTCompressionSessionPrepareToEncodeFrames(_session);
  if (_width != _srcW || _height != _srcH) {
    VTPixelTransferSessionCreate(NULL, &_scaler);
    NSDictionary *attrs = @{(__bridge NSString *)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA),
                            (__bridge NSString *)kCVPixelBufferWidthKey : @(_width),
                            (__bridge NSString *)kCVPixelBufferHeightKey : @(_height),
                            (__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey : @{}};
    CVPixelBufferPoolCreate(NULL, NULL, (__bridge CFDictionaryRef)attrs, &_pool);
  }
  _wantKey = YES;
  return YES;
}

- (void)encodePixelBuffer:(CVPixelBufferRef)buffer {
  [self encodePixelBuffer:buffer content:0];
}

- (void)encodePixelBuffer:(CVPixelBufferRef)buffer content:(uint32_t)content {
  int w = (int)CVPixelBufferGetWidth(buffer), h = (int)CVPixelBufferGetHeight(buffer);
  CFStringRef primaries = PrimariesOf(buffer);
  if (!_session || w != _srcW || h != _srcH || !CFEqual(primaries, _primaries)) {
    _primaries = primaries;
    // After a failure, a second before trying again (not every frame).
    if (!_session && _failedAt > 0 && CFAbsoluteTimeGetCurrent() - _failedAt < gRetryInterval && w == _srcW && h == _srcH) return;
    if (![self start:w height:h]) return;
  }
  CVPixelBufferRef src = buffer, scaled = NULL;
  if (_scaler && _pool) {
    if (CVPixelBufferPoolCreatePixelBuffer(NULL, _pool, &scaled) != kCVReturnSuccess) return;
    if (VTPixelTransferSessionTransferImage(_scaler, buffer, scaled) != noErr) {
      CVPixelBufferRelease(scaled);
      return;
    }
    src = scaled;
  }
  uint64_t us = hostMicros();
  CMTime pts = CMTimeMake((int64_t)us, 1000000);
  NSMutableDictionary *opts = [NSMutableDictionary dictionary];
  BOOL refresh = NO;
  if (_wantKey) {
    // References don't reach back past a keyframe: start acknowledging again.
    [_acked removeAllObjects];
    _anyAcked = NO;
  }
  if (_ltrEnabled && _acked.count) {
    opts[(__bridge NSString *)kVTEncodeFrameOptionKey_AcknowledgedLTRTokens] = [_acked copy];
    [_acked removeAllObjects];
    _anyAcked = YES;
  }
  if (_wantRefresh && !_wantKey) {
    if (_ltrEnabled && _anyAcked) {
      opts[(__bridge NSString *)kVTEncodeFrameOptionKey_ForceLTRRefresh] = @YES;
      refresh = YES;
    } else {
      _wantKey = YES;
    }
  }
  if (_wantKey) opts[(__bridge NSString *)kVTEncodeFrameOptionKey_ForceKeyFrame] = @YES;
  uint64_t recovery = _wantKey ? kRecoveryKey : refresh ? kRecoveryRefresh : 0;
  void *refcon = (void *)(uintptr_t)((uint64_t)content << kContentShift | recovery);
  _wantKey = _wantRefresh = NO;
  OSStatus s = VTCompressionSessionEncodeFrame(_session, src, pts, kCMTimeInvalid, (__bridge CFDictionaryRef)opts, refcon, NULL);
  if (s != noErr) {
    reportError(s);
    PBHLogNS(@"encoder: encode %d", (int)s);
    _wantKey = YES;
    if (s == kVTInvalidSessionErr) [self invalidate];
  }
  if (scaled) CVPixelBufferRelease(scaled);
}

static void appendNAL(NSMutableData *out, const void *bytes, size_t len) {
  uint32_t be = CFSwapInt32HostToBig((uint32_t)len);
  [out appendBytes:&be length:4];
  [out appendBytes:bytes length:len];
}

// On VideoToolbox's thread.
- (void)emit:(CMSampleBufferRef)sample refresh:(BOOL)refresh content:(uint32_t)content {
  BOOL key = YES;
  uint64_t ltr = 0;
  CFArrayRef atts = CMSampleBufferGetSampleAttachmentsArray(sample, false);
  if (atts && CFArrayGetCount(atts) > 0) {
    CFDictionaryRef a = CFArrayGetValueAtIndex(atts, 0);
    key = !CFDictionaryContainsKey(a, kCMSampleAttachmentKey_NotSync);
    CFNumberRef tok = CFDictionaryGetValue(a, kVTSampleAttachmentKey_RequireLTRAcknowledgementToken);
    int64_t t = 0;
    if (tok && CFNumberGetValue(tok, kCFNumberSInt64Type, &t) && t >= 0) ltr = (uint64_t)t + 1;
  }
  NSMutableData *out = [NSMutableData data];
  CMFormatDescriptionRef fmt = CMSampleBufferGetFormatDescription(sample);
  BOOL hevc = CMFormatDescriptionGetMediaSubType(fmt) == kCMVideoCodecType_HEVC;
  if (key) {
    size_t count = 0;
    int nalLen = 4;
    OSStatus (*parameterSet)(CMFormatDescriptionRef, size_t, const uint8_t **, size_t *, size_t *, int *) =
        hevc ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex : CMVideoFormatDescriptionGetH264ParameterSetAtIndex;
    parameterSet(fmt, 0, NULL, NULL, &count, &nalLen);
    for (size_t i = 0; i < count; i++) {
      const uint8_t *ps;
      size_t len;
      if (parameterSet(fmt, i, &ps, &len, NULL, NULL) == noErr) appendNAL(out, ps, len);
    }
  }
  CMBlockBufferRef bb = CMSampleBufferGetDataBuffer(sample);
  size_t total = CMBlockBufferGetDataLength(bb);
  NSMutableData *body = [NSMutableData dataWithLength:total];
  CMBlockBufferCopyDataBytes(bb, 0, total, body.mutableBytes);
  [out appendData:body];  // already AVCC with 4-byte lengths
  CMTime ptsTime = CMSampleBufferGetPresentationTimeStamp(sample);
  uint64_t us = ptsTime.timescale == 1000000 ? (uint64_t)ptsTime.value : (uint64_t)llround(CMTimeGetSeconds(ptsTime) * 1e6);
  CMVideoDimensions dim = CMVideoFormatDescriptionGetDimensions(fmt);
  PBHFrameInfo info = {.keyframe = key,
                        .refresh = refresh && !key,
                        .ptsMicros = us,
                        .encodedMicros = hostMicros(),
                        .width = dim.width,
                        .height = dim.height,
                        .ltr = ltr,
                        .content = content,
                        .hevc = hevc};
  PBHEncoderOutput o = _output;
  // _gen is only written by start: (main), after the previous session finished all its frames (invalidate).
  uint64_t gen = _gen;
  __weak PBHEncoder *weak = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    PBHEncoder *e = weak;
    if (e && ltr && gen == e->_gen) {
      [e->_issued addObject:@(ltr)];
      if (e->_issued.count > kIssuedCap) [e->_issued removeObjectAtIndex:0];
    }
    o(out, info);
  });
}

@end

double PBHEncoderWarmUp(void) {
  CFTimeInterval t0 = CACurrentMediaTime();
  PBHEncoder *e = [[PBHEncoder alloc] initWithBitrate:500000 fps:30 maxPixels:0 output:^(NSData *avcc, PBHFrameInfo info) { (void)avcc; (void)info; }];
  CVPixelBufferRef pb = NULL;
  NSDictionary *attrs = @{(__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey : @{}};
  if (CVPixelBufferCreate(NULL, 64, 64, kCVPixelFormatType_32BGRA, (__bridge CFDictionaryRef)attrs, &pb) != kCVReturnSuccess) return -1;
  [e encodePixelBuffer:pb];
  [e invalidate];  // waits for the frame
  CVPixelBufferRelease(pb);
  return CACurrentMediaTime() - t0;
}
