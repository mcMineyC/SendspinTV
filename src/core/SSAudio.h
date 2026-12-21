// Synchronized PCM output.
//
// The network queue hands timestamped chunks to the render thread through lock-free
// single-producer/single-consumer rings; the render thread never locks or frees.
// Each render callback converts the buffer's output time to the server clock with the
// time filter and plays whatever audio is scheduled for that instant:
//   - at start, after a clear, or after an underrun it snaps: silence until the first
//     sample is due, or skip what is already late;
//   - while playing it keeps the error within ~0.1 ms by dropping or repeating single
//     frames (the spec's suggested strategy), snapping only past 50 ms.
//
// Output is the RemoteIO unit on the Apple TV, the default output unit on the Mac.

#import <Foundation/Foundation.h>
#include "SSTimeFilter.h"

typedef struct {
    int64_t lastErrorUs;        // cursor - target at the last render, µs (+ early, - late)
    uint32_t drops, dups, snaps, underruns;
    uint32_t bufferedMs;        // audio queued but not yet played
    int playing;
} SSAudioStats;

@interface SSAudio : NSObject
+ (SSAudio *)shared;
// The clock the scheduler reads; the active session publishes its time filter here.
+ (ss_clock *)clock;
// start/stop/enqueue/clear must all be called on this queue (the network queue).
@property (nonatomic, strong) dispatch_queue_t controlQueue;

- (BOOL)startWithSampleRate:(int)rate channels:(int)channels;   // 16-bit PCM
- (void)stopSoon;              // keep the unit warm briefly (pause/resume), then stop
- (void)stopNow;
@property (nonatomic, readonly) BOOL running;

// Activates or releases the app's audio session (called on the control queue). nil: SSAudio does it itself.
// The Apple TV UI sets it, because the session is shared with other apps' audio.
@property (copy) void (^sessionBlock)(BOOL active);

// Network queue only.
- (void)enqueuePCM:(const void *)pcm bytes:(size_t)len timestamp:(int64_t)serverUs;
- (void)clear;                         // stream/clear: drop everything queued
- (void)clearFrom:(int64_t)serverUs;   // stream/clear with from_timestamp

// Any thread.
- (void)setVolume:(NSInteger)volume muted:(BOOL)muted;
- (void)setOutputDelayMs:(NSInteger)ms;
- (SSAudioStats)stats;
@property (nonatomic, readonly) double outputLatencyMs;
@end
