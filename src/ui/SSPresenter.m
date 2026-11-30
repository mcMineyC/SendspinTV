// Brings Now Playing to the front when a server starts playing on this Apple TV, from
// anywhere (main menu, another app, the screensaver, or sleep), and keeps the box awake
// while music plays.
//
// "Starts playing" means a player stream that begins from empty. A pause and resume of
// the same group within a minute doesn't count, so pausing on the phone and resuming
// doesn't yank the screen back after you left it.

#import "SS.h"

#define SS_RESHOW_AFTER 60.0

@implementation SSPresenter {
    NSTimer *_keepAwake;
    BOOL _wasPlaying, _holdingSleep;
    NSString *_lastGroup;
    NSTimeInterval _stoppedAt;      // when the group last stopped (a pause reports stopped)
}

+ (SSPresenter *)shared {
    static SSPresenter *p;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ p = [[SSPresenter alloc] init]; });
    return p;
}

- (void)start {
    if (_keepAwake) return;
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(arrived:) name:SSPlaybackArrived object:nil];
    [nc addObserver:self selector:@selector(changed:) name:SSStateChanged object:nil];
    _keepAwake = [NSTimer scheduledTimerWithTimeInterval:20 target:self selector:@selector(tick) userInfo:nil repeats:YES];
}

- (void)changed:(NSNotification *)n {
    BOOL playing = [SSService shared].state.isPlaying;
    if (!playing && _wasPlaying) _stoppedAt = [NSDate timeIntervalSinceReferenceDate];
    if (playing != _wasPlaying) {
        _wasPlaying = playing;
        [self tick];
    }
}

- (void)arrived:(NSNotification *)n {
    SSNowState *s = [SSService shared].state;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    BOOL sameGroup = s.groupId && [s.groupId isEqual:_lastGroup];
    BOOL resumed = sameGroup && _stoppedAt > 0 && now - _stoppedAt < SS_RESHOW_AFTER;
    _lastGroup = s.groupId;
    SSLog(@"presenter: playback arrived (group %@%@)", s.groupName, resumed ? @", a resume" : @"");
    if (![SSStore shared].autoShow || resumed) return;
    [self showNowPlaying:YES];
}

- (void)showNowPlaying:(BOOL)wake {
    if (wake) {
        @try {
            id pm = [BRC(ATVPowerManagementObserver) singleton];
            if ([pm respondsToSelector:@selector(wakeDevice)]) [pm wakeDevice];
            id ss = [BRC(ATVScreenSaverManager) singleton];
            if ([ss respondsToSelector:@selector(isScreenSaverShowing)] && [ss isScreenSaverShowing] &&
                [ss respondsToSelector:@selector(_dismissScreenSaver:)]) [ss _dismissScreenSaver:nil];
            if ([ss respondsToSelector:@selector(_updateActivity:)]) [ss _updateActivity:nil];
        } @catch (NSException *e) {
            SSLog(@"presenter: wake failed: %@", e);
        }
    }
    // Give the display a moment after waking before pushing a screen.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((wake ? 0.6 : 0) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        @try {
            BRControllerStack *stack = SSStack();
            id top = [stack peekController];
            if ([top isKindOfClass:[SSNowPlaying class]]) return;
            // One Now Playing at a time: drop one left further down the stack.
            for (id c in [[stack controllers] copy]) if ([c isKindOfClass:[SSNowPlaying class]]) [stack removeController:c];
            SSLog(@"presenter: showing Now Playing over %@", [top class]);
            [stack pushController:[[SSNowPlaying alloc] init]];
        } @catch (NSException *e) {
            SSLog(@"presenter: push failed: %@ %@", e, e.callStackSymbols);
        }
    });
}

// While music plays: no screensaver over Now Playing, and no idle sleep.
- (void)tick {
    BOOL playing = [SSService shared].state.isPlaying;
    @try {
        id pm = [BRC(ATVPowerManagementObserver) singleton];
        if (playing != _holdingSleep && [pm respondsToSelector:@selector(setPlaybackPreventsIdleSleep:)]) {
            [pm setPlaybackPreventsIdleSleep:playing];
            _holdingSleep = playing;
        }
        if (!playing) return;
        [BRC(BRBackgroundTaskManager) holdOffBackgroundTasks];
        if ([SSTopScreen() isKindOfClass:[SSNowPlaying class]]) [[BRC(ATVScreenSaverManager) singleton] _updateActivity:nil];
    } @catch (NSException *e) {
        SSLog(@"presenter: keep-awake failed: %@", e);
    }
}

@end
