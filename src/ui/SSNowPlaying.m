// Now Playing: artwork, title, artist, album, progress and where the music comes from.
//
// Remote: Select or Play/Pause plays/pauses the group, Left/Right go to the previous/next
// track (hold to seek), Up/Down change this Apple TV's volume, Menu goes back while the
// music keeps playing.

#import "SS.h"

#define SS_SEEK_STEP_MS 5000

@implementation SSNowPlaying {
    UIView *_tint;
    UIImageView *_backdrop, *_art;
    UILabel *_status, *_title, *_artist, *_album, *_elapsed, *_remaining, *_source, *_hint, *_placeholder;
    UIView *_barBack, *_barFill, *_contentViews;
    NSTimer *_timer;
    NSUInteger _shownArtGen;
    NSString *_shownTitleKey;
    // Left/Right: a tap changes track, holding seeks.
    SSKey _held;
    NSInteger _seekAccum;
    BOOL _seeking;
}

- (void)ssBuild {
    CGSize s = self.ssRoot.bounds.size;
    _tint = [[UIView alloc] initWithFrame:self.ssRoot.bounds];
    _tint.backgroundColor = SSColorBG;
    [self.ssRoot addSubview:_tint];
    // The artwork, shrunk to a few pixels and stretched back up, makes a soft backdrop
    // without a blur filter (none is cheap on the A5).
    _backdrop = [[UIImageView alloc] initWithFrame:CGRectInset(self.ssRoot.bounds, -SSP(60), -SSP(60))];
    _backdrop.contentMode = UIViewContentModeScaleAspectFill;
    _backdrop.layer.magnificationFilter = kCAFilterTrilinear;
    _backdrop.alpha = 0.45;
    [self.ssRoot addSubview:_backdrop];
    UIView *dim = [[UIView alloc] initWithFrame:self.ssRoot.bounds];
    dim.backgroundColor = [SSColorBG colorWithAlphaComponent:0.55];
    [self.ssRoot addSubview:dim];

    _contentViews = [[UIView alloc] initWithFrame:self.ssRoot.bounds];
    [self.ssRoot addSubview:_contentViews];
    CGFloat as = SSP(440), ax = SSP(96), ay = floor((s.height - as) / 2) - SSP(16);
    _art = [[UIImageView alloc] initWithFrame:CGRectMake(ax, ay, as, as)];
    _art.contentMode = UIViewContentModeScaleAspectFill;
    _art.clipsToBounds = YES;
    _art.backgroundColor = SSColorCard;
    _art.layer.cornerRadius = SSP(8);
    [_contentViews addSubview:_art];
    _placeholder = SSLabel(SSLightFont(120), [SSColorDim colorWithAlphaComponent:0.5], 1);
    _placeholder.text = @"♪";
    _placeholder.textAlignment = NSTextAlignmentCenter;
    _placeholder.frame = _art.frame;
    [_contentViews addSubview:_placeholder];

    CGFloat x = ax + as + SSP(64), w = s.width - x - SSP(90);
    _status = SSLabel(SSBoldFont(16), SSColorDim, 1);
    _status.frame = CGRectMake(x, ay + SSP(8), w, SSP(22));
    [_contentViews addSubview:_status];
    _title = SSLabel(SSLightFont(44), SSColorText, 2);
    [_contentViews addSubview:_title];
    _artist = SSLabel(SSFont(26), SSRGB(0xdde1e8), 1);
    [_contentViews addSubview:_artist];
    _album = SSLabel(SSFont(20), SSColorDim, 1);
    [_contentViews addSubview:_album];

    CGFloat by = ay + as - SSP(96);
    _barBack = [[UIView alloc] initWithFrame:CGRectMake(x, by, w, SSP(6))];
    _barBack.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.22];
    _barBack.layer.cornerRadius = SSP(3);
    [_contentViews addSubview:_barBack];
    _barFill = [[UIView alloc] initWithFrame:CGRectMake(x, by, 0, SSP(6))];
    _barFill.backgroundColor = SSColorAccent;
    _barFill.layer.cornerRadius = SSP(3);
    [_contentViews addSubview:_barFill];
    _elapsed = SSLabel(SSFont(18), SSColorText, 1);
    _elapsed.frame = CGRectMake(x, by + SSP(16), SSP(200), SSP(24));
    [_contentViews addSubview:_elapsed];
    _remaining = SSLabel(SSFont(18), SSColorText, 1);
    _remaining.textAlignment = NSTextAlignmentRight;
    _remaining.frame = CGRectMake(x + w - SSP(200), by + SSP(16), SSP(200), SSP(24));
    [_contentViews addSubview:_remaining];
    _source = SSLabel(SSFont(17), SSColorDim, 2);
    _source.frame = CGRectMake(x, ay + as - SSP(36), w, SSP(44));
    [_contentViews addSubview:_source];

    _hint = SSLabel(SSFont(15), SSColorDim, 1);
    _hint.textAlignment = NSTextAlignmentCenter;
    _hint.frame = CGRectMake(SSP(60), s.height - SSP(48), s.width - SSP(120), SSP(20));
    [self.ssRoot addSubview:_hint];
}

- (void)ssAppear:(BOOL)first {
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(render) name:SSStateChanged object:nil];
    [_timer invalidate];
    _timer = [NSTimer scheduledTimerWithTimeInterval:0.5 target:self selector:@selector(progress) userInfo:nil repeats:YES];
    _shownTitleKey = nil;
    _shownArtGen = NSNotFound;
    [self render];
}

- (void)ssDisappear:(BOOL)final {
    [[NSNotificationCenter defaultCenter] removeObserver:self name:SSStateChanged object:nil];
    [_timer invalidate];
    _timer = nil;
    _held = SSKeyNone;
    _seeking = NO;
}

- (void)dealloc { [_timer invalidate]; [[NSNotificationCenter defaultCenter] removeObserver:self]; }

// ---- rendering ----
- (void)render {
    if (!_title) return;
    SSNowState *s = [SSService shared].state;
    NSDictionary *m = s.metadata;
    BOOL have = s.connected && (m[@"title"] || s.streaming);
    _contentViews.hidden = !have;
    if (!have) {
        NSString *name = [SSStore shared].playerName;
        [self ssNotice:s.connected
            ? [NSString stringWithFormat:@"Nothing is playing.\n\nPlay something on “%@” from %@.", name, s.serverName]
            : [NSString stringWithFormat:@"Nothing is playing.\n\nChoose “%@” as the player in Music Assistant\n(or any Sendspin server) to play here.", name]];
        _hint.text = @"Menu: Back";
        _backdrop.image = nil;
        _shownArtGen = NSNotFound;
        [self applyColors:nil];
        return;
    }
    [self ssNotice:nil];
    [self applyColors:s.colors];

    if (s.artworkGeneration != _shownArtGen) {
        _shownArtGen = s.artworkGeneration;
        UIImage *img = s.artwork.length ? [UIImage imageWithData:s.artwork] : nil;
        [UIView transitionWithView:_art duration:0.4 options:UIViewAnimationOptionTransitionCrossDissolve
                        animations:^{ self->_art.image = img; } completion:nil];
        _placeholder.hidden = img != nil;
        UIImage *soft = nil;
        if (img) {
            UIGraphicsBeginImageContextWithOptions(CGSizeMake(16, 16), YES, 1);
            [img drawInRect:CGRectMake(0, 0, 16, 16)];
            soft = UIGraphicsGetImageFromCurrentImageContext();
            UIGraphicsEndImageContext();
        }
        [UIView transitionWithView:_backdrop duration:0.8 options:UIViewAnimationOptionTransitionCrossDissolve
                        animations:^{ self->_backdrop.image = soft; } completion:nil];
    }

    NSString *title = m[@"title"] ?: @"", *artist = m[@"artist"] ?: m[@"album_artist"] ?: @"";
    NSMutableArray *albumBits = [NSMutableArray array];
    if ([m[@"album"] length]) [albumBits addObject:m[@"album"]];
    if ([m[@"year"] integerValue] > 0) [albumBits addObject:[m[@"year"] stringValue]];
    if ([m[@"track"] integerValue] > 0) [albumBits addObject:[NSString stringWithFormat:@"Track %@", m[@"track"]]];
    NSString *key = [NSString stringWithFormat:@"%@\n%@\n%@", title, artist, albumBits];
    if (![key isEqualToString:_shownTitleKey]) {
        _shownTitleKey = key;
        CGFloat x = _status.frame.origin.x, w = _status.frame.size.width, y = CGRectGetMaxY(_status.frame) + SSP(14);
        _title.text = title.length ? title : @"Unknown title";
        CGFloat th = [_title sizeThatFits:CGSizeMake(w, SSP(120))].height;
        _title.frame = CGRectMake(x, y, w, th); y += th + SSP(10);
        _artist.text = artist;
        _artist.frame = CGRectMake(x, y, w, SSP(32)); y += SSP(38);
        _album.text = [albumBits componentsJoinedByString:@"  ·  "];
        _album.frame = CGRectMake(x, y, w, SSP(26));
    }

    NSString *group = s.groupName.length ? s.groupName : [SSStore shared].playerName;
    _source.text = [NSString stringWithFormat:@"From %@  ·  Group: %@\n%@", s.serverName ?: @"server", group,
                    [SSStore shared].muted ? @"This Apple TV is muted" : [NSString stringWithFormat:@"Volume %ld%%", (long)[SSStore shared].volume]];
    NSMutableArray *h = [NSMutableArray array];
    if ([s canCommand:@"pause"] || [s canCommand:@"play"]) [h addObject:@"Select: Play / Pause"];
    if ([s canCommand:@"next"]) [h addObject:[s canCommand:@"seek_relative"] ? @"◀︎ ▶︎ Previous / Next (hold to seek)" : @"◀︎ ▶︎ Previous / Next"];
    [h addObject:@"▲ ▼ Volume"];
    [h addObject:@"Menu: Back (music keeps playing)"];
    _hint.text = [h componentsJoinedByString:@"      "];
    [self progress];
}

- (void)applyColors:(NSDictionary *)c {
    UIColor *bg = SSColorFrom(c[@"background_dark"]) ?: SSColorBG;
    UIColor *bar = SSColorFrom(c[@"on_dark"]) ?: SSColorFrom(c[@"accent"]) ?: SSColorAccent;
    if (![_tint.backgroundColor isEqual:bg]) [UIView animateWithDuration:0.8 animations:^{ self->_tint.backgroundColor = bg; }];
    _barFill.backgroundColor = bar;
}

- (void)progress {
    SSNowState *s = [SSService shared].state;
    if (_contentViews.hidden) return;
    double dur = s.trackDurationMs, pos = s.trackPositionMs;
    NSDictionary *p = s.metadata[@"progress"];
    BOOL paused = !s.isPlaying || ([p isKindOfClass:[NSDictionary class]] && [p[@"playback_speed"] integerValue] == 0);
    if (_seeking) pos = MAX(0, pos + _seekAccum);
    BOOL known = pos >= 0;
    _barBack.hidden = _barFill.hidden = !(known && dur > 0);
    if (known && dur > 0) {
        CGRect b = _barBack.frame;
        double f = MAX(0, MIN(1, pos / dur));
        _barFill.frame = CGRectMake(b.origin.x, b.origin.y, b.size.width * f, b.size.height);
    }
    _elapsed.text = known ? SSClock(pos / 1000) : @"";
    _remaining.text = known && dur > 0 ? [@"-" stringByAppendingString:SSClock(MAX(0, dur - pos) / 1000)] : (dur == 0 && known ? @"Live" : @"");
    NSString *state = _seeking ? [NSString stringWithFormat:@"SEEKING %+lds", (long)(_seekAccum / 1000)]
                    : paused ? @"PAUSED" : @"PLAYING";
    _status.text = s.streaming || paused ? state : @"CONNECTING…";
}

// ---- remote ----
- (void)volumeBy:(NSInteger)d {
    SSStore *st = [SSStore shared];
    NSInteger v = MAX(0, MIN(100, st.volume + d));
    if (st.muted && d > 0) [[SSService shared] setPlayerMuted:NO];
    [[SSService shared] setPlayerVolume:v];
    [self ssToast:[NSString stringWithFormat:@"Volume %ld%%", (long)v]];
    [self render];
}

- (BOOL)ssKey:(SSKey)key repeat:(BOOL)isRepeat {
    SSService *svc = [SSService shared];
    SSNowState *s = svc.state;
    switch (key) {
        case SSKeySelect:
        case SSKeyPlayPause:
            if (isRepeat) return YES;
            if (s.isPlaying && [s canCommand:@"pause"]) [svc command:@"pause"];
            else if ([s canCommand:@"play"]) [svc command:@"play"];
            else [self ssToast:@"The server doesn't offer play/pause here."];
            return YES;
        case SSKeyUp: [self volumeBy:+5]; return YES;
        case SSKeyDown: [self volumeBy:-5]; return YES;
        case SSKeyLeft:
        case SSKeyRight: {
            NSInteger dir = key == SSKeyRight ? 1 : -1;
            if (!isRepeat) { _held = key; _seekAccum = 0; _seeking = NO; return YES; }
            if (![s canCommand:@"seek_relative"]) return YES;
            // Each repeat adds to the jump; it's sent once, on release.
            _seeking = YES;
            _seekAccum += dir * SS_SEEK_STEP_MS / 2;
            [self progress];
            return YES;
        }
        case SSKeyFwd: [svc command:@"next"]; return YES;
        case SSKeyRew: [svc command:@"previous"]; return YES;
        case SSKeyMenu: [self ssPop]; return YES;
        default: return NO;
    }
}

- (void)ssKeyUp:(SSKey)key {
    if (key != _held) return;
    SSService *svc = [SSService shared];
    if (_seeking) {
        if (_seekAccum) [svc seekRelativeMs:_seekAccum];
    } else {
        NSString *cmd = key == SSKeyRight ? @"next" : @"previous";
        if ([svc.state canCommand:cmd]) [svc command:cmd];
        else [self ssToast:@"The server doesn't offer skipping here."];
    }
    _held = SSKeyNone;
    _seeking = NO;
    _seekAccum = 0;
    [self progress];
}

@end
