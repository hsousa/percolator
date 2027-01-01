// PBHEncoder: low-latency hardware video for remote viewers of a browser tab: H.264 4:2:0, or HEVC 4:4:4 (`fullColour`,
// #1528) for a link that can carry it.
//
// 4:4:4 exists only outside VideoToolbox's low-latency mode: that encoder has no LTR (every refresh is a keyframe) and
// its rate is capped by DataRateLimits. The rest is H.264's:
// VideoToolbox in real time: no frame reordering, low-latency rate control,
// Constrained High profile, keyframes only when asked, speed over quality,
// long-term references (LTR) on. Frames come out as AVCC (4-byte big-endian
// NAL lengths); a keyframe carries its SPS and PPS as NALs in front, so a
// viewer can start from any keyframe.
//
// LTR: some frames carry a token; once the viewer has that frame (and all
// before it) it acknowledges the token, and a refresh is then a P frame
// predicted from an acknowledged LTR (cheaper than a keyframe). With no LTR
// acknowledged yet (or no LTR support), a refresh is a keyframe.
// Ported from spike #315 (host/encoder.{h,m}) for #322; logs through PBHLogNS.
#pragma once
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>

// pbh::Log for Objective-C sources (stderr, one line). Defined in cdp.mm.
#ifdef __cplusplus
extern "C"
#endif
void PBHLogNS(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);

typedef struct {
  BOOL keyframe;
  BOOL refresh;            // predicted from an acknowledged LTR only
  uint64_t ptsMicros;      // when the frame was handed to the encoder (host clock)
  uint64_t encodedMicros;  // when it came out of the encoder (host clock)
  int width, height;
  uint64_t ltr;  // the frame's LTR token + 1 (0: not an LTR frame)
  uint32_t content;  // as given with the frame
  BOOL hevc;         // HEVC (VPS, SPS and PPS in front of a keyframe), else H.264
} PBHFrameInfo;

typedef void (^PBHEncoderOutput)(NSData *avcc, PBHFrameInfo info);

@interface PBHEncoder : NSObject
// Frames are encoded at the size of the first frame given (scaled down to
// fit maxPixels if set, and the hardware's 4096 a side / 4096x2304 area;
// an odd width or height is rounded down to even, logged); a different
// source size later restarts the session with a keyframe. A failed frame
// (not a rate-control drop) makes the next one a keyframe.
// Output is called on the main queue.
- (instancetype)initWithBitrate:(int)bitsPerSecond fps:(int)fps maxPixels:(int)maxPixels output:(PBHEncoderOutput)output;
// HEVC 4:4:4 instead of H.264. Set before the first frame; never the process's first VideoToolbox session
// (PBHEncoderWarmUp).
@property(nonatomic) BOOL fullColour;
- (void)encodePixelBuffer:(CVPixelBufferRef)buffer;  // content 0
// `content` = which picture this is (#1521): comes out in PBHFrameInfo.content.
- (void)encodePixelBuffer:(CVPixelBufferRef)buffer content:(uint32_t)content;
- (void)requestKeyframe;
- (void)requestRefresh;
// Tokens (as in PBHFrameInfo.ltr = token + 1) of LTR frames the viewer has. Only tokens this session issued since its
// last (re)start count, each once (a stale, repeated or made-up token is ignored); returns how many were taken.
- (NSUInteger)acknowledgeLTR:(NSArray<NSNumber *> *)tokens;
// Pixel budget of the encoded frame (0 = source size). A change restarts the session on the next frame, as a keyframe
// (frames in flight still come out first).
@property(nonatomic, copy) void (^onDropped)(void);  // main queue: the encoder dropped a frame (or failed it)
@property(nonatomic) int maxPixels;
@property(nonatomic) int bitrate;
@property(nonatomic) int fps;
@property(nonatomic, readonly) BOOL ltrEnabled;
// Consecutive failed session starts (VTCompressionSessionCreate error, frame under 2x2); 0 once a start succeeds. A
// failed start is retried on a frame at most once per retry interval (1 s).
@property(nonatomic, readonly) int startFailures;
// Finishes frames in flight (their output still comes), then tears down.
- (void)invalidate;
@end

// Encodes one 64x64 H.264 frame and throws it away. On macOS 27 a process
// whose first VideoToolbox session is HEVC can hang in its first
// VTCompressionSessionEncodeFrame; after an H.264 session it doesn't. Cheap,
// and the first real frame then doesn't pay the encoder service start-up.
// Returns the seconds it took.
#ifdef __cplusplus
extern "C"
#endif
double PBHEncoderWarmUp(void);

// Test seam: the retry interval after a failed start (default 1 s).
#ifdef __cplusplus
extern "C"
#endif
void PBHEncoderSetRetryIntervalForTesting(double seconds);

// Test seam: every VideoToolbox error starting a session or encoding a frame, on any thread (a busy machine refuses
// frames). A frame dropped by rate control is none.
#ifdef __cplusplus
extern "C"
#endif
void PBHEncoderSetErrorHookForTesting(void (*hook)(OSStatus status));
