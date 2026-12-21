// Home: what the player is doing, and its settings.
//
// A fresh install opens straight into naming the player. The service only starts (and
// from then on starts at every boot) once a name is chosen.

#import "SS.h"

static NSString *SSOnOff(BOOL on) { return on ? @"On" : @"Off"; }

static void SSExitApp(SSScreen *from) {
    // Leave the app: pop past beigelist's category wrapper straight to the main menu.
    BRControllerStack *stack = [from stack];
    NSArray *cs = [stack controllers];
    NSUInteger i = [cs indexOfObject:from];
    while (i != NSNotFound && i > 0) {
        id c = cs[--i];
        if (![NSStringFromClass([c class]) hasPrefix:@"BL"] && ![c isKindOfClass:[SSScreen class]]) {
            [stack popToController:c];
            return;
        }
    }
    [from ssPop];
}

@implementation SSHome {
    UILabel *_title, *_name, *_status, *_detail, *_footer;
    UIView *_dot;
    SSRows *_rows;
    NSArray *_items;
    NSString *_rowsSig;
    NSTimer *_tick;
    BOOL _askedName;
}

- (void)ssBuild {
    CGSize s = self.ssRoot.bounds.size;
    CGFloat lx = SSP(80), lw = SSP(480);
    _title = SSLabel(SSBoldFont(20), SSColorAccent, 1);
    _title.text = @"SENDSPIN";
    _title.frame = CGRectMake(lx, SSP(80), lw, SSP(26));
    [self.ssRoot addSubview:_title];
    _name = SSLabel(SSLightFont(46), SSColorText, 2);
    [self.ssRoot addSubview:_name];
    _dot = [[UIView alloc] initWithFrame:CGRectZero];
    _dot.layer.cornerRadius = SSP(6);
    [self.ssRoot addSubview:_dot];
    _status = SSLabel(SSFont(22), SSColorText, 0);
    [self.ssRoot addSubview:_status];
    _detail = SSLabel(SSFont(17), SSColorDim, 0);
    [self.ssRoot addSubview:_detail];
    _footer = SSLabel(SSFont(15), SSRGB(0x6b7280), 2);
    _footer.frame = CGRectMake(lx, s.height - SSP(70), s.width - 2 * lx, SSP(40));
    [self.ssRoot addSubview:_footer];

    CGFloat rx = SSP(640);
    _rows = [[SSRows alloc] initWithFrame:CGRectMake(rx, SSP(80), s.width - rx - SSP(80), s.height - SSP(170))];
    [self.ssRoot addSubview:_rows];
}

- (void)ssAppear:(BOOL)first {
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(refresh) name:SSStateChanged object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(refresh) name:SSSettingsChanged object:nil];
    [_tick invalidate];
    _tick = [NSTimer scheduledTimerWithTimeInterval:1 target:self selector:@selector(refresh) userInfo:nil repeats:YES];
    [self refresh];
    SSStore *st = [SSStore shared];
    // Pushing another screen from inside this one's push confuses BackRow's transition;
    // wait for it to settle.
    __weak SSHome *me = self;
    if (first && !st.configured && !_askedName) {
        _askedName = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{
            SSHome *h = me;
            if ([h ssAlive] && SSTopScreen() == h) [h askName:YES];
        });
    } else if (first && [SSService shared].state.isPlaying) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{
            SSHome *h = me;
            if ([h ssAlive] && SSTopScreen() == h) [h showNowPlaying];
        });
    }
}

- (void)ssDisappear:(BOOL)final {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_tick invalidate];
    _tick = nil;
}

- (void)dealloc { [_tick invalidate]; [[NSNotificationCenter defaultCenter] removeObserver:self]; }

// ---- status ----
- (void)refresh {
    if (!_rows) return;
    SSStore *st = [SSStore shared];
    SSNowState *s = [SSService shared].state;
    CGFloat lx = SSP(80), lw = SSP(480), y = SSP(116);
    _name.text = st.playerName;
    CGFloat nh = [_name sizeThatFits:CGSizeMake(lw, SSP(120))].height;
    _name.frame = CGRectMake(lx, y, lw, nh);
    y += nh + SSP(24);

    NSString *status, *detail = @"";
    UIColor *dot = SSColorDim;
    NSString *quoted = [NSString stringWithFormat:@"“%@”", st.playerName];
    if (!st.configured) {
        status = @"Not set up yet.";
        detail = @"Choose Player Name to start. The player then runs in the background from every boot.";
    } else if (s.serviceError) {
        status = s.serviceError;
        dot = SSRGB(0xe5484d);
    } else if (!s.advertising) {
        status = @"Starting…";
    } else if (!s.connected) {
        status = @"Waiting for a server.";
        detail = [NSString stringWithFormat:@"Music Assistant (2.10.7 or later) finds this Apple TV on the network as %@. "
                  @"Choose it there as a player, or pair it from Pair With a Server.", quoted];
        if (s.lastIssue.length) detail = [detail stringByAppendingFormat:@"\n\n%@", s.lastIssue];
        dot = SSRGB(0xf5a524);
    } else if (s.awaitingApproval) {
        status = [NSString stringWithFormat:@"Connected to %@.", s.serverName];
        detail = [NSString stringWithFormat:@"Waiting for %@ to allow playback. Approve %@ in the server, or pair it.", s.serverName, quoted];
        dot = SSRGB(0xf5a524);
    } else if (s.isPlaying) {
        NSString *t = s.metadata[@"title"], *a = s.metadata[@"artist"];
        status = t.length ? [NSString stringWithFormat:@"Playing “%@”%@", t, a.length ? [@" by " stringByAppendingString:a] : @""]
                          : @"Playing";
        detail = [NSString stringWithFormat:@"From %@%@", s.serverName, s.groupName.length ? [@" · " stringByAppendingString:s.groupName] : @""];
        dot = SSColorAccent;
    } else {
        status = [NSString stringWithFormat:@"Ready · %@", s.serverName];
        detail = s.groupName.length ? [NSString stringWithFormat:@"In group %@", s.groupName] : @"";
        dot = SSColorAccent;
    }
    if (s.connected) detail = [detail stringByAppendingFormat:@"%@%@", detail.length ? @"\n\n" : @"",
                               s.paired ? @"Paired: the connection is authenticated." : @"Not paired: the server was allowed in without pairing."];
    if (s.pairingStatus.length) detail = [detail stringByAppendingFormat:@"\n\n%@", s.pairingStatus];
    _dot.backgroundColor = dot;
    _dot.frame = CGRectMake(lx, y + SSP(8), SSP(12), SSP(12));
    _status.text = status;
    CGFloat sh = [_status sizeThatFits:CGSizeMake(lw - SSP(24), SSP(200))].height;
    _status.frame = CGRectMake(lx + SSP(24), y, lw - SSP(24), sh);
    y += sh + SSP(14);
    _detail.text = detail;
    CGFloat dh = [_detail sizeThatFits:CGSizeMake(lw, SSP(300))].height;
    _detail.frame = CGRectMake(lx, y, lw, MIN(dh, SSScreenSize().height - y - SSP(90)));
    _footer.text = s.connected && s.streaming ? [[SSService shared] debugSummary]
                                              : [NSString stringWithFormat:@"SendspinTV %@ · port %u", SS_APP_VERSION, s.port];
    [self reloadRows];
}

- (void)reloadRows {
    __weak SSHome *me = self;
    SSStore *st = [SSStore shared];
    SSNowState *s = [SSService shared].state;
    NSMutableArray *items = [NSMutableArray array];
    // This player, or else what another app is playing.
    FRKMediaSession *now = s.isPlaying ? [FRKMediaCenter session:SSMediaIdentifier()] : [FRKMediaCenter current];
    NSString *np = now.status.info.title;
    [items addObject:[SSMenuItem title:@"Now Playing" value:now.active ? (np.length ? np : @"Playing") : @"Nothing" action:^{
        [me showNowPlaying];
    }]];
    [items addObject:[SSMenuItem title:@"Player Name" value:st.playerName action:^{ [me askName:NO]; }]];
    [items addObject:[SSMenuItem title:@"Volume" value:st.muted ? @"Muted" : [NSString stringWithFormat:@"%ld%%", (long)st.volume] action:^{
        [me ssPush:[[SSStepper alloc] initWithTitle:@"Volume" value:st.volume min:0 max:100 step:1 bigStep:10
            format:^NSString *(NSInteger v) { return [NSString stringWithFormat:@"%ld%%", (long)v]; }
            footer:@"This Apple TV's own volume. The server's group volume moves it too."
            changed:^(NSInteger v) { [[SSService shared] setPlayerVolume:v]; }]];
    }]];
    [items addObject:[SSMenuItem title:@"Audio Delay" value:[NSString stringWithFormat:@"%ld ms", (long)st.outputDelayMs] action:^{
        [me ssPush:[[SSStepper alloc] initWithTitle:@"Audio Delay" value:st.outputDelayMs min:0 max:1000 step:5 bigStep:50
            format:^NSString *(NSInteger v) { return [NSString stringWithFormat:@"%ld ms", (long)v]; }
            footer:@"If this Apple TV sounds late next to other speakers, raise this by how much your TV or receiver delays the sound. "
                   @"Sendspin plays everything earlier by this amount."
            changed:^(NSInteger v) { [[SSService shared] setOutputDelayMs:v]; }]];
    }]];
    [items addObject:[SSMenuItem title:@"Show Now Playing When Music Starts" value:SSOnOff(st.autoShow) action:^{
        st.autoShow = !st.autoShow;
    }]];
    [items addObject:[SSMenuItem title:@"Pair With a Server…" value:@"" action:^{ [me ssPush:[[SSPairScreen alloc] init]]; }]];
    NSArray *records = st.records;
    [items addObject:[SSMenuItem title:@"Paired Servers" value:[NSString stringWithFormat:@"%lu", (unsigned long)records.count] action:^{
        [me showPairedServers];
    }]];
    [items addObject:[SSMenuItem title:@"Allow Servers Without Pairing" value:SSOnOff(st.unpairedAccess) action:^{
        [[SSService shared] setUnpairedAccess:!st.unpairedAccess];
    }]];
    [items addObject:[SSMenuItem title:@"Player" value:st.configured ? @"On" : @"Off" action:^{
        if (st.configured) { st.configured = NO; [[SSService shared] stop]; }
        else { st.configured = YES; [[SSService shared] start]; }
    }]];
    [items addObject:[SSMenuItem title:@"About" value:@"" action:^{ [me showAbout]; }]];
    _items = items;
    NSString *sig = [[items valueForKey:@"value"] componentsJoinedByString:@"\u241f"];
    if ([sig isEqualToString:_rowsSig]) return;      // the 1 s refresh mostly changes nothing here
    _rowsSig = sig;
    [_rows ssSetTitles:[items valueForKey:@"title"] values:[items valueForKey:@"value"]];
}

// ---- actions ----
- (void)showNowPlaying {
    [self ssPush:[[SSNowPlaying alloc] initWithSource:[SSService shared].state.isPlaying ? SSMediaIdentifier() : nil]];
}

- (void)askName:(BOOL)firstRun {
    SSStore *st = [SSStore shared];
    NSString *title = firstRun ? @"Name this player (it appears under this name in Music Assistant)" : @"Player Name";
    __weak SSHome *me = self;
    [self ssPush:[[SSKeyboard alloc] initWithTitle:title text:st.playerName done:^(NSString *text) {
        NSString *name = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (!name.length) return;
        BOOL changed = ![name isEqualToString:st.playerName] || !st.configured;
        st.playerName = name;
        if (!st.configured) {
            st.configured = YES;
            [[SSService shared] start];
            [me ssToast:[NSString stringWithFormat:@"“%@” is ready. It keeps running after you leave.", name]];
        } else if (changed) {
            [[SSService shared] restart];
        }
    }]];
}

- (void)showPairedServers {
    SSMenu *m = [[SSMenu alloc] initWithTitle:@"Paired Servers"];
    m.ssFooter = @"Select a server to forget it. It can pair again with the token under Pair With a Server.";
    __weak SSMenu *wm = m;
    m.ssItemsBlock = ^NSArray *{
        NSMutableArray *items = [NSMutableArray array];
        for (SSPairingRecord *r in [SSStore shared].records) {
            NSString *when = r.lastUsed > 0 ? [NSDateFormatter localizedStringFromDate:[NSDate dateWithTimeIntervalSinceReferenceDate:r.lastUsed]
                                                                             dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterNoStyle] : @"";
            NSString *sid = r.serverId, *name = r.serverName.length ? r.serverName : @"Server";
            [items addObject:[SSMenuItem title:name value:when action:^{
                SSMenu *c = [[SSMenu alloc] initWithTitle:[NSString stringWithFormat:@"Forget %@?", name]];
                __weak SSMenu *wc = c;
                c.ssItemsBlock = ^NSArray *{
                    return @[[SSMenuItem title:@"Forget" value:@"" action:^{ [[SSService shared] forgetServer:sid]; [wc ssPop]; }],
                             [SSMenuItem title:@"Cancel" value:@"" action:^{ [wc ssPop]; }]];
                };
                [wm ssPush:c];
            }]];
        }
        if (!items.count) [items addObject:[SSMenuItem title:@"No paired servers" value:@"" action:nil]];
        return items;
    };
    [self ssPush:m];
}

- (void)showAbout {
    SSMenu *m = [[SSMenu alloc] initWithTitle:@"About"];
    __weak SSMenu *wm = m;
    m.ssItemsBlock = ^NSArray *{
        SSStore *st = [SSStore shared];
        SSNowState *s = [SSService shared].state;
        NSString *cid = st.clientId;
        NSMutableArray *items = [NSMutableArray arrayWithArray:@[
            [SSMenuItem title:@"Version" value:SS_APP_VERSION action:nil],
            [SSMenuItem title:@"Player ID" value:[[cid substringToIndex:MIN((NSUInteger)12, cid.length)] stringByAppendingString:@"…"] action:nil],
            [SSMenuItem title:@"Network Port" value:s.port ? [NSString stringWithFormat:@"%u", s.port] : @"—" action:nil],
            [SSMenuItem title:@"Server" value:s.connected ? [NSString stringWithFormat:@"%@ (%@)", s.serverName, s.serverAddress] : @"Not connected" action:nil],
            [SSMenuItem title:@"Audio" value:s.streaming ? s.formatText : @"Idle" action:nil],
        ]];
        [items addObject:[SSMenuItem title:@"Make a New Pairing Token" value:@"" action:^{
            SSMenu *c = [[SSMenu alloc] initWithTitle:@"Make a new pairing token?"];
            c.ssFooter = @"The old token stops working. Servers already paired stay paired.";
            __weak SSMenu *wc = c;
            c.ssItemsBlock = ^NSArray *{
                return @[[SSMenuItem title:@"Make New Token" value:@"" action:^{ [[SSStore shared] regeneratePairingPSK]; [wc ssPop]; }],
                         [SSMenuItem title:@"Cancel" value:@"" action:^{ [wc ssPop]; }]];
            };
            [wm ssPush:c];
        }]];
        return items;
    };
    m.ssFooter = [NSString stringWithFormat:@"Log: %@", SSLogPath()];
    [self ssPush:m];
}

- (BOOL)ssKey:(SSKey)key repeat:(BOOL)isRepeat {
    switch (key) {
        case SSKeyUp: [_rows ssMove:_rows.ssIndex - 1 animated:YES]; return YES;
        case SSKeyDown: [_rows ssMove:_rows.ssIndex + 1 animated:YES]; return YES;
        case SSKeySelect: {
            if (_rows.ssIndex < (NSInteger)_items.count) {
                SSMenuItem *it = _items[(NSUInteger)_rows.ssIndex];
                if (it.action) it.action();
                if ([self ssAlive]) [self refresh];
            }
            return YES;
        }
        case SSKeyPlayPause: [self showNowPlaying]; return YES;
        case SSKeyMenu: SSExitApp(self); return YES;
        default: return NO;
    }
}

@end
