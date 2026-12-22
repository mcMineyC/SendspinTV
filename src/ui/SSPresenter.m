// Keeps the box awake while music plays. (FRKit opens and closes Now Playing: see SSMediaStart.)

#import "SS.h"

@implementation SSPresenter {
    NSTimer *_keepAwake;
    BOOL _wasPlaying, _holdingSleep;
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
    [nc addObserver:self selector:@selector(changed:) name:SSStateChanged object:nil];
    _keepAwake = [NSTimer scheduledTimerWithTimeInterval:20 target:self selector:@selector(tick) userInfo:nil repeats:YES];
}

- (void)changed:(NSNotification *)n {
    BOOL playing = [SSService shared].state.isPlaying;
    if (playing != _wasPlaying) {
        _wasPlaying = playing;
        [self tick];
    }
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
        // By selector: the Now Playing screen in front may be another app's copy.
        if ([[SSStack() peekController] respondsToSelector:@selector(frkShowSource:)]) [[BRC(ATVScreenSaverManager) singleton] _updateActivity:nil];
    } @catch (NSException *e) {
        SSLog(@"presenter: keep-awake failed: %@", e);
    }
}

@end
