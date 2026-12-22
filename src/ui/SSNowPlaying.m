// Now Playing: publishes this player to FRKit's system-wide now playing (FRKMediaCenter), which also lets other
// apps on the box show and control it, and FRKit's screen for it (FRKNowPlaying).
//
// Remote: Select or Play/Pause plays/pauses the group, Left/Right go to the previous/next track (hold to seek),
// Up/Down change this Apple TV's volume, holding Play/Pause opens the options, Menu goes back while the music keeps
// playing.

#import "SS.h"

static FRKMediaSource *gSource;

static FRKMediaStatus *SSMediaStatus(void) {
    SSNowState *s = [SSService shared].state;
    SSStore *st = [SSStore shared];
    NSDictionary *m = s.metadata;
    if (!s.connected || !(m[@"title"] || s.streaming)) return nil;

    FRKMediaStatus *out = [[FRKMediaStatus alloc] init];
    out.info.title = FRKString(m[@"title"]);
    NSString *artist = FRKString(m[@"artist"]);
    out.info.artist = artist.length ? artist : FRKString(m[@"album_artist"]);
    out.info.album = FRKString(m[@"album"]);
    NSMutableArray *detail = [NSMutableArray array];
    if ([FRKString(m[@"year"]) integerValue] > 0) [detail addObject:FRKString(m[@"year"])];
    if ([FRKString(m[@"track"]) integerValue] > 0) [detail addObject:[@"Track " stringByAppendingString:FRKString(m[@"track"])]];
    out.info.detail = [detail componentsJoinedByString:@"  ·  "];
    out.info.artworkData = s.artwork.length ? s.artwork : nil;

    NSDictionary *p = m[@"progress"];
    BOOL halted = [p isKindOfClass:[NSDictionary class]] && [p[@"playback_speed"] integerValue] == 0;
    out.state = !s.isPlaying || halted ? FRKMediaPaused : s.streaming ? FRKMediaPlaying : FRKMediaLoading;
    double pos = s.trackPositionMs;
    out.position = pos < 0 ? -1 : pos / 1000;
    out.duration = s.trackDurationMs / 1000;
    out.volume = st.volume;
    out.muted = st.muted;
    out.tint = SSColorFrom(s.colors[@"background_dark"]);
    out.accent = SSColorFrom(s.colors[@"on_dark"]) ?: SSColorFrom(s.colors[@"accent"]) ?: SSColorAccent;
    out.origin = [NSString stringWithFormat:@"From %@  ·  Group: %@", s.serverName ?: @"server",
                  s.groupName.length ? s.groupName : st.playerName];

    NSUInteger c = FRKMediaMask(FRKMediaSetVolume) | FRKMediaMask(FRKMediaSetMuted);
    if ([s canCommand:@"play"]) c |= FRKMediaMask(FRKMediaPlay);
    if ([s canCommand:@"pause"]) c |= FRKMediaMask(FRKMediaPause);
    if ([s canCommand:@"next"]) c |= FRKMediaMask(FRKMediaNext);
    if ([s canCommand:@"previous"]) c |= FRKMediaMask(FRKMediaPrevious);
    if ([s canCommand:@"seek_relative"]) c |= FRKMediaMask(FRKMediaSeek);
    out.commands = c;
    return out;
}

static void SSMediaCommand(FRKMediaCommand command, double value) {
    SSService *svc = [SSService shared];
    switch (command) {
        case FRKMediaPlay: [svc command:@"play"]; break;
        case FRKMediaPause: [svc command:@"pause"]; break;
        case FRKMediaNext: [svc command:@"next"]; break;
        case FRKMediaPrevious: [svc command:@"previous"]; break;
        case FRKMediaSeek: {
            double pos = svc.state.trackPositionMs;
            if (pos >= 0) [svc seekRelativeMs:(NSInteger)(value * 1000 - pos)];
            break;
        }
        case FRKMediaSetVolume: [svc setPlayerVolume:(NSInteger)value]; break;
        case FRKMediaSetMuted: [svc setPlayerMuted:value != 0]; break;
        default: break;
    }
}

void SSMediaStart(void) {
    if (gSource) return;
    gSource = [[FRKMediaSource alloc] initWithKind:@"music"];
    gSource.frkStatus = ^FRKMediaStatus *{ return SSMediaStatus(); };
    gSource.frkCommand = ^(FRKMediaCommand command, double value) { SSMediaCommand(command, value); };
    // FRKit opens Now Playing when a server starts playing here, from anywhere (the main menu, the screensaver, sleep),
    // unless an app is open. A pause and resume within a minute doesn't count, so pausing on the phone and resuming
    // doesn't yank the screen back after you left it.
    gSource.frkOpensNowPlaying = YES;
    gSource.frkReopenAfter = 60;
    gSource.frkShouldOpen = ^BOOL{ return [SSStore shared].autoShow; };
    void (^changed)(NSNotification *) = ^(NSNotification *n) { [gSource frkChanged]; };
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserverForName:SSStateChanged object:nil queue:nil usingBlock:changed];
    [nc addObserverForName:SSSettingsChanged object:nil queue:nil usingBlock:changed];      // volume
    [gSource frkChanged];
}

NSString *SSMediaIdentifier(void) { return gSource.identifier; }

// ---- screen --------------------------------------------------------------------
@implementation SSNowPlaying

- (id)init {
    if ((self = [super init])) {
        self.frkClosesWhenDone = NO;        // a server may start the next thing any moment
        self.frkEmptyText = ^NSString *{
            SSNowState *s = [SSService shared].state;
            NSString *name = [SSStore shared].playerName;
            return s.connected
                ? [NSString stringWithFormat:@"Nothing is playing.\n\nPlay something on “%@” from %@.", name, s.serverName]
                : [NSString stringWithFormat:@"Nothing is playing.\n\nChoose “%@” as the player in Music Assistant\n(or any Sendspin server) to play here.", name];
        };
    }
    return self;
}

@end
