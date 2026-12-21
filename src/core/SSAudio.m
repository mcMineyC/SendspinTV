// See SSAudio.h.

#import "SSAudio.h"
#import "SSLog.h"
#import <AudioToolbox/AudioToolbox.h>
#if TARGET_OS_IPHONE
#import <AVFoundation/AVFoundation.h>
#endif
#include <math.h>
#include <stdlib.h>
#include <string.h>

#define SS_RING 4096                 // chunk slots; 4096 x 20 ms is far beyond any buffer
#define SS_SNAP_US 50000.0           // beyond this, correcting at <=0.5% speed takes >10 s: snap
#define SS_DEADBAND_US 100.0
#define SS_MAX_CH 2

enum { SS_CHUNK_AUDIO = 0, SS_CHUNK_CLEAR = 1, SS_CHUNK_CLEAR_FROM = 2 };

typedef struct ss_chunk {
    int kind;
    int64_t ts;          // audio: server time of the first frame; clear-from: the cut
    uint32_t frames, pos;
    int16_t data[];      // interleaved
} ss_chunk;

typedef struct {
    ss_chunk *slot[SS_RING];
    uint32_t head, tail;     // head: producer, tail: consumer
} ss_ring;

static int ring_push(ss_ring *r, ss_chunk *c) {
    uint32_t h = r->head, t = __atomic_load_n(&r->tail, __ATOMIC_ACQUIRE);
    if (h - t >= SS_RING) return 0;
    r->slot[h % SS_RING] = c;
    __atomic_store_n(&r->head, h + 1, __ATOMIC_RELEASE);
    return 1;
}

static ss_chunk *ring_pop(ss_ring *r) {
    uint32_t t = r->tail, h = __atomic_load_n(&r->head, __ATOMIC_ACQUIRE);
    if (t == h) return NULL;
    ss_chunk *c = r->slot[t % SS_RING];
    __atomic_store_n(&r->tail, t + 1, __ATOMIC_RELEASE);
    return c;
}

// ---- state shared with the render thread -------------------------------------------
static ss_clock gClock;
static ss_ring gIn, gFree;

typedef struct {
    // render-thread only
    ss_chunk *q[SS_RING];
    uint32_t qh, qt;                // local deque: qt = front, qh = back
    int playing;
    double gain;
    int16_t last[SS_MAX_CH];
    // written elsewhere, read here
    volatile int32_t targetVolume;  // 0..1000 linear gain * 1000 after the perceptual curve
    volatile int64_t delayUs;
    volatile int64_t latencyUs;
    int rate, channels;
    double usPerFrame;
    int forceSilent;
    // stats, written here
    volatile int64_t lastErr;
    volatile uint32_t drops, dups, snaps, underruns, queuedFrames, playingFlag;
} ss_engine;

static ss_engine gE;

static inline uint32_t q_count(void) { return gE.qh - gE.qt; }
static inline ss_chunk *q_front(void) { return gE.q[gE.qt % SS_RING]; }

static void release_chunk(ss_chunk *c) {
    if (!ring_push(&gFree, c)) free(c);   // only if the network queue stopped draining
}

static void q_pop_front(void) { release_chunk(q_front()); gE.qt++; }

// Pulls what the network queue sent: audio joins the deque, clears act on it.
static void drain_input(void) {
    ss_chunk *c;
    while ((c = ring_pop(&gIn))) {
        if (c->kind == SS_CHUNK_AUDIO) {
            if (q_count() >= SS_RING) { release_chunk(c); continue; }
            gE.q[gE.qh % SS_RING] = c;
            gE.qh++;
        } else if (c->kind == SS_CHUNK_CLEAR) {
            while (q_count()) q_pop_front();
            gE.playing = 0;
            release_chunk(c);
        } else {
            // Drop whole chunks at or after the cut, newest first; earlier audio keeps playing.
            while (q_count()) {
                ss_chunk *b = gE.q[(gE.qh - 1) % SS_RING];
                if (b->ts < c->ts || (b == q_front() && b->pos > 0)) break;
                release_chunk(b);
                gE.qh--;
            }
            release_chunk(c);
        }
    }
}

static inline double cursor_us(void) {
    ss_chunk *f = q_front();
    return (double)f->ts + f->pos * gE.usPerFrame;
}

// Discards `n` frames from the front of the deque; returns how many were available.
static uint32_t skip_frames(uint32_t n) {
    uint32_t done = 0;
    while (done < n && q_count()) {
        ss_chunk *f = q_front();
        uint32_t take = MIN(n - done, f->frames - f->pos);
        f->pos += take; done += take;
        if (f->pos >= f->frames) q_pop_front();
    }
    return done;
}

// Copies up to `n` frames into `out`; returns frames copied.
static uint32_t copy_frames(int16_t *out, uint32_t n) {
    uint32_t done = 0, ch = (uint32_t)gE.channels;
    while (done < n && q_count()) {
        ss_chunk *f = q_front();
        uint32_t take = MIN(n - done, f->frames - f->pos);
        memcpy(out + done * ch, f->data + f->pos * ch, take * ch * sizeof(int16_t));
        f->pos += take; done += take;
        if (f->pos >= f->frames) q_pop_front();
    }
    if (done) memcpy(gE.last, out + (done - 1) * ch, ch * sizeof(int16_t));
    return done;
}

static void count_queued(void) {
    uint32_t total = 0;
    for (uint32_t i = gE.qt; i != gE.qh; i++) {
        ss_chunk *c = gE.q[i % SS_RING];
        total += c->frames - c->pos;
    }
    gE.queuedFrames = total;
}

// Fills `out` with `n` frames for output starting at local time `tLocal` (µs).
static void render_frames(int16_t *out, uint32_t n, double tLocal) {
    uint32_t ch = (uint32_t)gE.channels;
    drain_input();
    ss_clock_snapshot clk;
    ss_clock_read(&gClock, &clk);
    uint32_t w = 0;
    if (clk.count == 0 || !gE.rate) {
        gE.playing = 0;
        goto silence;
    }
    // The server timestamp that should reach the listener at this buffer's first frame.
    double target = ss_server_time_f(&clk, tLocal) + (double)gE.delayUs;

    if (gE.playing) {
        if (!q_count()) { gE.playing = 0; gE.underruns++; goto silence; }
        double err = cursor_us() - target;        // > 0: early, < 0: late
        gE.lastErr = (int64_t)err;
        if (fabs(err) > SS_SNAP_US) {
            gE.playing = 0;                        // resynchronize below
        } else if (fabs(err) > SS_DEADBAND_US) {
            // At most 0.5% of the buffer per callback; one frame covers ordinary clock drift.
            uint32_t maxN = MAX(1u, (uint32_t)(n * 0.005));
            uint32_t N = (uint32_t)MIN((double)maxN, MAX(1.0, floor(fabs(err) / (gE.usPerFrame * 8))));
            if (err < 0) {
                gE.drops += skip_frames(N);
            } else {
                for (uint32_t i = 0; i < N && w < n; i++, w++) memcpy(out + w * ch, gE.last, ch * sizeof(int16_t));
                gE.dups += N;
            }
        }
    }
    if (!gE.playing) {
        // Throw away whatever already ended before the target, then line up the start.
        while (q_count()) {
            ss_chunk *f = q_front();
            double end = (double)f->ts + f->frames * gE.usPerFrame;
            if (end > target) break;
            q_pop_front();
        }
        if (!q_count()) goto silence;
        double gap = (cursor_us() - target) / gE.usPerFrame;   // frames until the first one is due
        if (gap >= n) { gE.lastErr = (int64_t)(gap * gE.usPerFrame); goto silence; }
        if (gap > 0) {
            uint32_t g = (uint32_t)llround(gap);
            memset(out, 0, g * ch * sizeof(int16_t));
            w = g;
        } else if (gap < 0) {
            skip_frames((uint32_t)llround(-gap));
        }
        memset(gE.last, 0, sizeof(gE.last));
        gE.playing = 1;
        gE.snaps++;
        gE.lastErr = 0;
    }
    w += copy_frames(out + w * ch, n - w);
    if (w < n) {
        // Ran dry mid-buffer.
        memset(out + w * ch, 0, (n - w) * ch * sizeof(int16_t));
        if (gE.playing) { gE.playing = 0; gE.underruns++; }
    }
    goto gain;

silence:
    memset(out, 0, n * ch * sizeof(int16_t));
    gE.gain = 0;
    count_queued();
    gE.playingFlag = 0;
    return;

gain: {
        // Ramp to the target gain across the buffer so volume changes don't click.
        double tgt = gE.forceSilent ? 0 : gE.targetVolume / 1000.0;
        double g = gE.gain, step = (tgt - g) / n;
        for (uint32_t i = 0; i < n; i++) {
            g += step;
            for (uint32_t c = 0; c < ch; c++) {
                int32_t v = (int32_t)lrint(out[i * ch + c] * g);
                out[i * ch + c] = (int16_t)(v > 32767 ? 32767 : v < -32768 ? -32768 : v);
            }
        }
        gE.gain = tgt;
        count_queued();
        gE.playingFlag = (uint32_t)gE.playing;
    }
}

static OSStatus SSRender(void *ref, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts,
                         UInt32 bus, UInt32 n, AudioBufferList *io) {
    int16_t *out = io->mBuffers[0].mData;
    uint32_t cap = io->mBuffers[0].mDataByteSize / (uint32_t)(gE.channels * sizeof(int16_t));
    if (n > cap) n = cap;
    int64_t host = (ts->mFlags & kAudioTimeStampHostTimeValid) ? ss_host_to_us(ts->mHostTime) : ss_now_us();
    render_frames(out, n, (double)(host + gE.latencyUs));
    return noErr;
}

// ---- object ----------------------------------------------------------------------
@implementation SSAudio {
    AudioComponentInstance _unit;
    BOOL _running;
    NSUInteger _stopGen;
}

+ (SSAudio *)shared {
    static SSAudio *a;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        ss_clock_clear(&gClock);
        a = [[SSAudio alloc] init];
    });
    return a;
}

+ (ss_clock *)clock { return &gClock; }

- (instancetype)init {
    if ((self = [super init])) {
        gE.targetVolume = 1000;
#if !TARGET_OS_IPHONE
        gE.forceSilent = getenv("SS_AUDIBLE") == NULL;   // the Mac harness stays quiet unless asked
#endif
    }
    return self;
}

- (BOOL)running { return _running; }

- (double)outputLatencyMs { return gE.latencyUs / 1000.0; }

- (void)reapFree {
    ss_chunk *c;
    while ((c = ring_pop(&gFree))) free(c);
}

- (BOOL)startWithSampleRate:(int)rate channels:(int)channels {
    _stopGen++;
    if (_running && gE.rate == rate && gE.channels == channels) return YES;
    [self stopNow];
    if (channels < 1 || channels > SS_MAX_CH) return NO;
#if TARGET_OS_IPHONE
    if (self.sessionBlock) self.sessionBlock(YES);
    else {
        NSError *e = nil;
        AVAudioSession *session = [AVAudioSession sharedInstance];
        [session setCategory:AVAudioSessionCategoryPlayback error:&e];
        [session setActive:YES error:&e];
        if (e) SSLog(@"audio: session: %@", e);
    }
#endif
    AudioComponentDescription d = {0};
    d.componentType = kAudioUnitType_Output;
#if TARGET_OS_IPHONE
    d.componentSubType = kAudioUnitSubType_RemoteIO;
#else
    d.componentSubType = kAudioUnitSubType_DefaultOutput;
#endif
    d.componentManufacturer = kAudioUnitManufacturer_Apple;
    AudioComponent comp = AudioComponentFindNext(NULL, &d);
    if (!comp || AudioComponentInstanceNew(comp, &_unit) != noErr) {
        SSLog(@"audio: no output unit");
#if TARGET_OS_IPHONE
        if (self.sessionBlock) self.sessionBlock(NO);
#endif
        return NO;
    }

    AudioStreamBasicDescription f = {0};
    f.mSampleRate = rate;
    f.mFormatID = kAudioFormatLinearPCM;
    f.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked;
    f.mChannelsPerFrame = (UInt32)channels;
    f.mBitsPerChannel = 16;
    f.mBytesPerFrame = f.mBytesPerPacket = 2 * (UInt32)channels;
    f.mFramesPerPacket = 1;
    OSStatus st = AudioUnitSetProperty(_unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &f, sizeof(f));
    AURenderCallbackStruct cb = {SSRender, NULL};
    if (st == noErr) st = AudioUnitSetProperty(_unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &cb, sizeof(cb));
    if (st == noErr) st = AudioUnitInitialize(_unit);
    if (st != noErr) {
        SSLog(@"audio: unit setup failed (%d)", (int)st);
        [self stopNow];                      // also lets go of the audio session
        return NO;
    }
    double latency = 0;
#if TARGET_OS_IPHONE
    latency = [AVAudioSession sharedInstance].outputLatency;
#else
    Float64 lat = 0; UInt32 sz = sizeof(lat);
    if (AudioUnitGetProperty(_unit, kAudioUnitProperty_Latency, kAudioUnitScope_Global, 0, &lat, &sz) == noErr) latency = lat;
#endif
    gE.latencyUs = (int64_t)(latency * 1e6);
    gE.rate = rate;
    gE.channels = channels;
    gE.usPerFrame = 1e6 / rate;
    gE.playing = 0;
    gE.gain = 0;
    if (AudioOutputUnitStart(_unit) != noErr) {
        SSLog(@"audio: start failed");
        [self stopNow];
        return NO;
    }
    _running = YES;
    SSLog(@"audio: started %d Hz x%d, output latency %.1f ms", rate, channels, latency * 1000);
    return YES;
}

- (void)stopSoon {
    NSUInteger gen = ++_stopGen;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), _controlQueue ?: dispatch_get_main_queue(), ^{
        if (gen == self->_stopGen) [self stopNow];
    });
}

- (void)stopNow {
    if (_unit) {
        AudioOutputUnitStop(_unit);
        AudioUnitUninitialize(_unit);
        AudioComponentInstanceDispose(_unit);
        _unit = NULL;
        SSLog(@"audio: stopped");
#if TARGET_OS_IPHONE
        if (self.sessionBlock) self.sessionBlock(NO);
        else [[AVAudioSession sharedInstance] setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:NULL];
#endif
    }
    _running = NO;
    // The render thread is gone, so its deque can be emptied from here.
    while (q_count()) q_pop_front();
    ss_chunk *c;
    while ((c = ring_pop(&gIn))) free(c);
    [self reapFree];
    gE.playing = 0;
    gE.playingFlag = 0;
    gE.queuedFrames = 0;
}

- (void)enqueuePCM:(const void *)pcm bytes:(size_t)len timestamp:(int64_t)serverUs {
    [self reapFree];
    if (!_running || !gE.channels) return;
    uint32_t frames = (uint32_t)(len / (2 * (size_t)gE.channels));
    if (!frames) return;
    ss_chunk *c = malloc(sizeof(ss_chunk) + frames * gE.channels * sizeof(int16_t));
    if (!c) return;
    c->kind = SS_CHUNK_AUDIO; c->ts = serverUs; c->frames = frames; c->pos = 0;
    memcpy(c->data, pcm, frames * gE.channels * sizeof(int16_t));   // little-endian, same as ARM and x86
    if (!ring_push(&gIn, c)) free(c);
}

- (void)pushControl:(int)kind ts:(int64_t)ts {
    if (!_running) return;
    ss_chunk *c = malloc(sizeof(ss_chunk));
    c->kind = kind; c->ts = ts; c->frames = 0; c->pos = 0;
    if (!ring_push(&gIn, c)) free(c);
}

- (void)clear { [self reapFree]; [self pushControl:SS_CHUNK_CLEAR ts:0]; }
- (void)clearFrom:(int64_t)serverUs { [self pushControl:SS_CHUNK_CLEAR_FROM ts:serverUs]; }

- (void)setVolume:(NSInteger)volume muted:(BOOL)muted {
    // Perceived loudness to amplitude, as the spec recommends: (volume / 100) ^ 1.5.
    double amp = muted ? 0 : pow(MAX(0, MIN(100, volume)) / 100.0, 1.5);
    gE.targetVolume = (int32_t)lrint(amp * 1000);
}

- (void)setOutputDelayMs:(NSInteger)ms { gE.delayUs = (int64_t)MAX(0, MIN(5000, ms)) * 1000; }

- (SSAudioStats)stats {
    SSAudioStats s;
    s.lastErrorUs = gE.lastErr;
    s.drops = gE.drops; s.dups = gE.dups; s.snaps = gE.snaps; s.underruns = gE.underruns;
    s.bufferedMs = gE.rate ? (uint32_t)((uint64_t)gE.queuedFrames * 1000 / (uint64_t)gE.rate) : 0;
    s.playing = (int)gE.playingFlag;
    return s;
}

@end
