// Shared UI: metrics, the base screen (BackRow lifecycle and remote events), rows,
// menus, the on-screen keyboard and a number stepper. Adapted from JellyfinTV.

#import "SS.h"

// ---- metrics & style ---------------------------------------------------------
CGSize SSScreenSize(void) {
    static CGSize size;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class w = BRC(BRWindow);
        if (w) size = [w interfaceFrame].size;
        if (size.width < 100 || size.height < 100) size = [UIScreen mainScreen].bounds.size;
        SSLog(@"interface %.0fx%.0f", size.width, size.height);
    });
    return size;
}

CGFloat SSP(CGFloat v) { return floor(v * SSScreenSize().height / 720.0 + 0.5); }
// Named fonts on purpose: the system UI font has no usable glyphs inside AppleTV.app on 8.4.
UIFont *SSFont(CGFloat s) { return [UIFont fontWithName:@"HelveticaNeue" size:SSP(s)] ?: [UIFont systemFontOfSize:SSP(s)]; }
UIFont *SSBoldFont(CGFloat s) { return [UIFont fontWithName:@"HelveticaNeue-Medium" size:SSP(s)] ?: [UIFont boldSystemFontOfSize:SSP(s)]; }
UIFont *SSLightFont(CGFloat s) { return [UIFont fontWithName:@"HelveticaNeue-Light" size:SSP(s)] ?: SSFont(s); }

UIColor *SSRGB(uint32_t hex) {
    return [UIColor colorWithRed:((hex >> 16) & 0xff) / 255.0 green:((hex >> 8) & 0xff) / 255.0 blue:(hex & 0xff) / 255.0 alpha:1];
}

UIColor *SSColorFrom(id v) {
    if (![v isKindOfClass:[NSArray class]] || [v count] != 3) return nil;
    return [UIColor colorWithRed:[v[0] doubleValue] / 255.0 green:[v[1] doubleValue] / 255.0 blue:[v[2] doubleValue] / 255.0 alpha:1];
}

UILabel *SSLabel(UIFont *font, UIColor *color, NSInteger lines) {
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectZero];
    l.font = font; l.textColor = color; l.numberOfLines = lines;
    l.backgroundColor = [UIColor clearColor];
    l.lineBreakMode = NSLineBreakByTruncatingTail;
    return l;
}

NSString *SSClock(double s) {
    long t = (long)MAX(0, floor(s));
    if (t >= 3600) return [NSString stringWithFormat:@"%ld:%02ld:%02ld", t / 3600, (t / 60) % 60, t % 60];
    return [NSString stringWithFormat:@"%ld:%02ld", t / 60, t % 60];
}

BRControllerStack *SSStack(void) {
    @try { return [[BRC(BRApplicationStackManager) singleton] stack]; }
    @catch (NSException *e) { return nil; }
}

SSScreen *SSTopScreen(void) {
    id top = [SSStack() peekController];
    return [top isKindOfClass:[SSScreen class]] ? top : nil;
}

// ---- base screen ---------------------------------------------------------------
@implementation SSScreen {
    UIView *_ssRoot;
    CALayer *_ssHost;
    BOOL _ssBuilt, _ssOnStack;
    UILabel *_ssNoticeLabel, *_ssToastLabel;
    NSTimer *_ssRepeatTimer;
    SSKey _ssRepeatKey;
    int _ssRepeatCount;
}

- (id)init {
    if ((self = [super init])) {
        CGSize size = SSScreenSize();
        self.backgroundColor = SSColorBG;
        self.opaque = YES;
        _ssRoot = [[UIView alloc] initWithFrame:CGRectMake(0, 0, size.width, size.height)];
        _ssRoot.backgroundColor = SSColorBG;
        _ssRoot.clipsToBounds = YES;
        // The UIKit tree is hosted as a sublayer, not a subview: BackRow treats every
        // subview of a control as a BRControl. A plain CALayer sits in between because
        // BackRow also walks sublayers and messages each layer's delegate view.
        _ssHost = [CALayer layer];
        _ssHost.frame = _ssRoot.frame;
        [_ssHost addSublayer:_ssRoot.layer];
        [self.layer addSublayer:_ssHost];
    }
    return self;
}

// BackRow layers use a bottom-left origin (geometryFlipped); undo that for our tree.
- (void)ssFixFlip {
    CALayer *parent = _ssHost.superlayer;
    if (!parent) return;
    BOOL flipped = NO;
    for (CALayer *l = parent; l; l = l.superlayer) if (l.geometryFlipped) flipped = !flipped;
    if (_ssHost.geometryFlipped != flipped) _ssHost.geometryFlipped = flipped;
}

- (void)didMoveToWindow { [super didMoveToWindow]; [self ssFixFlip]; }
- (UIView *)ssRoot { return _ssRoot; }
- (BOOL)ssAlive { return _ssOnStack; }

- (void)ssEnsureBuilt {
    if (_ssBuilt) return;
    _ssBuilt = YES;
    @try { [self ssBuild]; }
    @catch (NSException *e) { SSLog(@"build %@ failed: %@ %@", [self class], e, e.callStackSymbols); }
}

- (void)ssBuild {}
- (void)ssAppear:(BOOL)first {}
- (void)ssDisappear:(BOOL)final {}
- (BOOL)ssKey:(SSKey)key repeat:(BOOL)isRepeat { return NO; }
- (void)ssKeyUp:(SSKey)key {}
- (void)ssText:(NSString *)text {}
- (BOOL)ssWantsRepeat:(SSKey)key { return key == SSKeyUp || key == SSKeyDown || key == SSKeyLeft || key == SSKeyRight; }

- (void)layoutSubcontrols {
    [super layoutSubcontrols];
    CGSize size = SSScreenSize();
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    _ssHost.frame = CGRectMake(0, 0, size.width, size.height);
    _ssRoot.frame = _ssHost.bounds;
    [CATransaction commit];
    [self ssFixFlip];
}

- (void)wasPushed {
    [super wasPushed];
    _ssOnStack = YES;
    [self ssFixFlip];
    [self ssEnsureBuilt];
    @try { [self ssAppear:YES]; } @catch (NSException *e) { SSLog(@"appear %@: %@", [self class], e); }
}

- (void)wasExhumed {
    [super wasExhumed];
    @try { [self ssAppear:NO]; } @catch (NSException *e) { SSLog(@"appear %@: %@", [self class], e); }
}

- (void)wasBuried {
    [self ssStopRepeat];
    @try { [self ssDisappear:NO]; } @catch (NSException *e) { SSLog(@"disappear %@: %@", [self class], e); }
    [super wasBuried];
}

- (void)wasPopped {
    [self ssStopRepeat];
    _ssOnStack = NO;
    @try { [self ssDisappear:YES]; } @catch (NSException *e) { SSLog(@"disappear %@: %@", [self class], e); }
    [super wasPopped];
}

- (void)controlWasDeactivated { [self ssStopRepeat]; [super controlWasDeactivated]; }
- (BOOL)recreateOnReselect { return NO; }

- (void)ssPush:(BRController *)screen {
    if (!screen) return;
    [self ssStopRepeat];
    [[self stack] pushController:screen];
}

- (void)ssPop {
    [self ssStopRepeat];
    BRControllerStack *stack = [self stack];
    if ([stack peekController] == self) [stack popController];
    else [stack removeController:self];
}

// ---- events ----
static SSKey SSKeyForAction(int action) {
    switch (action) {
        case kBRUp: return SSKeyUp;
        case kBRDown: return SSKeyDown;
        case kBRLeft: return SSKeyLeft;
        case kBRRight: return SSKeyRight;
        case kBRSelect: return SSKeySelect;
        case kBRMenu: return SSKeyMenu;
        case kBRPlayPause: case kBRPause: case kBRPlay2: return SSKeyPlayPause;
        case kBRSelectHold: return SSKeySelectHold;
        case kBRFastFwd: case kBRFastFwd2: case kBRSkipFwd: return SSKeyFwd;
        case kBRRewind: case kBRRewind2: case kBRSkipBack: return SSKeyRew;
        default: return SSKeyNone;
    }
}

- (void)ssStopRepeat {
    [_ssRepeatTimer invalidate];
    _ssRepeatTimer = nil;
    _ssRepeatKey = SSKeyNone;
}

- (void)ssRepeatFire:(NSTimer *)timer {
    if (_ssRepeatKey == SSKeyNone || !_ssOnStack || ++_ssRepeatCount > 400) { [self ssStopRepeat]; return; }
    @try { [self ssKey:_ssRepeatKey repeat:YES]; }
    @catch (NSException *e) { SSLog(@"key repeat: %@", e); [self ssStopRepeat]; return; }
    if (_ssRepeatCount == 1) {
        [_ssRepeatTimer invalidate];
        _ssRepeatTimer = [NSTimer scheduledTimerWithTimeInterval:0.11 target:self selector:@selector(ssRepeatFire:) userInfo:nil repeats:YES];
    }
}

- (BOOL)brEventAction:(BREvent *)event {
    @try {
        int action = [event remoteAction], value = [event value];
        SSKey key = SSKeyForAction(action);
        if (SSDebugEnabled()) SSLog(@"event action=%d value=%d", action, value);
        if (action == kBRKeyPress || action == kBRKeyPress42) {
            if (value == 1) {
                id s = [event eventDictionary][@"kBRKeyEventCharactersKey"];
                if ([s isKindOfClass:[NSString class]] && [s length]) { [self ssText:s]; return YES; }
            }
            return [super brEventAction:event];
        }
        if (key == SSKeyNone) return [super brEventAction:event];
        if (value != 1) {
            if (key == _ssRepeatKey) [self ssStopRepeat];
            [self ssKeyUp:key];
            // Swallow every release, Menu included: the press already popped a screen, and
            // passing the release on would pop the one underneath too.
            return YES;
        }
        [self ssStopRepeat];
        BOOL handled = [self ssKey:key repeat:NO];
        if (handled && [self ssWantsRepeat:key] && _ssOnStack) {
            _ssRepeatKey = key; _ssRepeatCount = 0;
            _ssRepeatTimer = [NSTimer scheduledTimerWithTimeInterval:0.45 target:self selector:@selector(ssRepeatFire:) userInfo:nil repeats:NO];
        }
        if (handled) return YES;
        if (key == SSKeyMenu) { [self ssPop]; return YES; }
        return YES;
    } @catch (NSException *e) {
        SSLog(@"event failed in %@: %@ %@", [self class], e, e.callStackSymbols);
        return YES;
    }
}

// ---- overlays ----
- (void)ssNotice:(NSString *)text {
    if (!_ssNoticeLabel) {
        _ssNoticeLabel = SSLabel(SSLightFont(26), SSColorDim, 0);
        _ssNoticeLabel.textAlignment = NSTextAlignmentCenter;
        _ssNoticeLabel.frame = CGRectInset(_ssRoot.bounds, SSP(160), SSP(140));
        [_ssRoot addSubview:_ssNoticeLabel];
    }
    _ssNoticeLabel.text = text;
    _ssNoticeLabel.hidden = text.length == 0;
    [_ssRoot bringSubviewToFront:_ssNoticeLabel];
}

- (void)ssToast:(NSString *)text {
    if (!_ssToastLabel) {
        _ssToastLabel = SSLabel(SSFont(20), SSColorText, 2);
        _ssToastLabel.textAlignment = NSTextAlignmentCenter;
        _ssToastLabel.backgroundColor = SSRGB(0x000000);
        _ssToastLabel.layer.cornerRadius = SSP(8);
        _ssToastLabel.clipsToBounds = YES;
        [_ssRoot addSubview:_ssToastLabel];
    }
    CGSize rs = _ssRoot.bounds.size;
    _ssToastLabel.text = text;
    _ssToastLabel.frame = CGRectMake(rs.width * 0.25, rs.height - SSP(120), rs.width * 0.5, SSP(56));
    [_ssRoot bringSubviewToFront:_ssToastLabel];
    _ssToastLabel.alpha = 1;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(ssHideToast) object:nil];
    [self performSelector:@selector(ssHideToast) withObject:nil afterDelay:text.length > 60 ? 6.0 : 2.5];
}

- (void)ssHideToast { [UIView animateWithDuration:0.3 animations:^{ self->_ssToastLabel.alpha = 0; }]; }

- (void)dealloc {
    [_ssRepeatTimer invalidate];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
}

@end

// ---- rows ----------------------------------------------------------------------
@implementation SSRows {
    UIView *_scroller, *_highlight;
    NSMutableArray *_rows;
    CGFloat _rowH;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.clipsToBounds = YES;
        _rowH = SSP(52);
        _scroller = [[UIView alloc] initWithFrame:self.bounds];
        [self addSubview:_scroller];
        _highlight = [[UIView alloc] initWithFrame:CGRectZero];
        _highlight.backgroundColor = SSColorAccent;
        _highlight.layer.cornerRadius = SSP(6);
        [_scroller addSubview:_highlight];
        _rows = [NSMutableArray array];
    }
    return self;
}

- (NSInteger)ssCount { return (NSInteger)_rows.count; }

- (void)ssSetTitles:(NSArray *)titles values:(NSArray *)values {
    for (UIView *v in _rows) [v removeFromSuperview];
    [_rows removeAllObjects];
    CGFloat w = self.bounds.size.width;
    for (NSUInteger i = 0; i < titles.count; i++) {
        UIView *row = [[UIView alloc] initWithFrame:CGRectMake(0, i * _rowH, w, _rowH)];
        NSString *value = i < values.count ? values[i] : @"";
        CGFloat vw = value.length ? MIN(w * 0.5, [value sizeWithAttributes:@{NSFontAttributeName: SSFont(20)}].width + SSP(4)) : 0;
        UILabel *t = SSLabel(SSFont(22), SSColorText, 1);
        t.text = titles[i];
        t.frame = CGRectMake(SSP(18), 0, w - SSP(36) - vw - (vw ? SSP(12) : 0), _rowH);
        [row addSubview:t];
        if (vw) {
            UILabel *v = SSLabel(SSFont(20), SSRGB(0xd0d4dc), 1);
            v.text = value;
            v.textAlignment = NSTextAlignmentRight;
            v.frame = CGRectMake(w - SSP(18) - vw, 0, vw, _rowH);
            [row addSubview:v];
        }
        [_scroller addSubview:row];
        [_rows addObject:row];
    }
    _highlight.hidden = _rows.count == 0;
    _ssIndex = MAX(0, MIN(_ssIndex, (NSInteger)_rows.count - 1));
    [self ssMove:_ssIndex animated:NO];
}

- (void)ssMove:(NSInteger)index animated:(BOOL)animated {
    if (!_rows.count) return;
    _ssIndex = MAX(0, MIN(index, (NSInteger)_rows.count - 1));
    CGFloat h = self.bounds.size.height, total = _rows.count * _rowH;
    CGFloat y = _ssIndex * _rowH, off = -_scroller.frame.origin.y;
    if (y < off + _rowH) off = y - _rowH;
    if (y + 2 * _rowH > off + h) off = y + 2 * _rowH - h;
    off = MAX(0, MIN(off, MAX(0, total - h)));
    void (^apply)(void) = ^{
        self->_scroller.frame = CGRectMake(0, -off, self.bounds.size.width, MAX(total, h));
        self->_highlight.frame = CGRectMake(0, y + SSP(3), self.bounds.size.width, self->_rowH - SSP(6));
    };
    if (animated) [UIView animateWithDuration:0.12 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:apply completion:nil];
    else apply();
}

@end

// ---- menu ------------------------------------------------------------------------
@implementation SSMenuItem
+ (SSMenuItem *)title:(NSString *)title value:(NSString *)value action:(void (^)(void))action {
    SSMenuItem *i = [[SSMenuItem alloc] init];
    i.title = title ?: @""; i.value = value ?: @""; i.action = action;
    return i;
}
@end

@implementation SSMenu {
    NSString *_title;
    UILabel *_header, *_footer;
    SSRows *_rows;
    NSArray *_items;
}

- (instancetype)initWithTitle:(NSString *)title {
    if ((self = [super init])) _title = [title copy];
    return self;
}

- (void)ssBuild {
    CGSize s = self.ssRoot.bounds.size;
    CGFloat w = SSP(760), x = floor((s.width - w) / 2);
    _header = SSLabel(SSLightFont(36), SSColorText, 1);
    _header.textAlignment = NSTextAlignmentCenter;
    _header.text = _title;
    _header.frame = CGRectMake(x, SSP(60), w, SSP(48));
    [self.ssRoot addSubview:_header];
    _rows = [[SSRows alloc] initWithFrame:CGRectMake(x, SSP(140), w, s.height - SSP(300))];
    [self.ssRoot addSubview:_rows];
    _footer = SSLabel(SSFont(18), SSColorDim, 4);
    _footer.textAlignment = NSTextAlignmentCenter;
    _footer.frame = CGRectMake(x, s.height - SSP(150), w, SSP(100));
    _footer.text = _ssFooter;
    [self.ssRoot addSubview:_footer];
}

- (void)setSsFooter:(NSString *)footer { _ssFooter = [footer copy]; _footer.text = footer; }
- (void)ssAppear:(BOOL)first { [self ssReload]; }

- (void)ssReload {
    if (!_rows) return;
    _items = _ssItemsBlock ? _ssItemsBlock() : @[];
    [_rows ssSetTitles:[_items valueForKey:@"title"] values:[_items valueForKey:@"value"]];
}

- (BOOL)ssKey:(SSKey)key repeat:(BOOL)isRepeat {
    if (!_items.count) return NO;
    switch (key) {
        case SSKeyUp: [_rows ssMove:_rows.ssIndex - 1 animated:YES]; return YES;
        case SSKeyDown: [_rows ssMove:_rows.ssIndex + 1 animated:YES]; return YES;
        case SSKeySelect: {
            SSMenuItem *item = _items[(NSUInteger)_rows.ssIndex];
            if (item.action) item.action();
            if ([self ssAlive]) [self ssReload];
            return YES;
        }
        default: return NO;
    }
}

@end

// ---- keyboard ------------------------------------------------------------------
static NSArray *SSKeyRows(int page) {
    NSArray *special = @[@"⇧", @"#+=", @"space", @"⌫", @"clear", @"Done"];
    if (page == 2) return @[@[@"1", @"2", @"3", @"4", @"5", @"6", @"7", @"8", @"9", @"0"],
                            @[@"!", @"#", @"$", @"%", @"&", @"*", @"(", @")", @"+", @"="],
                            @[@":", @";", @"/", @"?", @"\\", @"'", @"\"", @"~", @"_", @"-"],
                            @[@",", @".", @"<", @">", @"[", @"]", @"{", @"}", @"|", @"^"], special];
    NSArray *rows = @[@"1234567890", @"qwertyuiop", @"asdfghjkl-", @"zxcvbnm.'&"];
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *r in rows) {
        NSMutableArray *keys = [NSMutableArray array];
        for (NSUInteger i = 0; i < r.length; i++) {
            NSString *k = [r substringWithRange:NSMakeRange(i, 1)];
            [keys addObject:page == 1 ? [k uppercaseString] : k];
        }
        [out addObject:keys];
    }
    [out addObject:special];
    return out;
}

@implementation SSKeyboard {
    NSString *_title;
    NSMutableString *_text;
    void (^_done)(NSString *);
    UILabel *_header, *_field, *_hint;
    UIView *_keysView;
    NSMutableArray *_views;
    NSArray *_rows;
    int _page;
    NSInteger _r, _c;
}

- (instancetype)initWithTitle:(NSString *)title text:(NSString *)text done:(void (^)(NSString *))done {
    if ((self = [super init])) {
        _title = [title copy];
        _text = [NSMutableString stringWithString:text ?: @""];
        _done = [done copy];
        _r = 1; _c = 0;
        _page = 1;   // names usually start with a capital
    }
    return self;
}

- (void)ssBuild {
    CGSize s = self.ssRoot.bounds.size;
    CGFloat w = SSP(820), x = floor((s.width - w) / 2);
    _header = SSLabel(SSLightFont(32), SSColorText, 1);
    _header.textAlignment = NSTextAlignmentCenter;
    _header.text = _title;
    _header.frame = CGRectMake(x, SSP(56), w, SSP(44));
    [self.ssRoot addSubview:_header];
    _field = SSLabel(SSFont(28), SSColorText, 1);
    _field.backgroundColor = SSColorCard;
    _field.textAlignment = NSTextAlignmentCenter;
    _field.lineBreakMode = NSLineBreakByTruncatingHead;
    _field.layer.cornerRadius = SSP(6);
    _field.clipsToBounds = YES;
    _field.frame = CGRectMake(x, SSP(124), w, SSP(60));
    [self.ssRoot addSubview:_field];
    _keysView = [[UIView alloc] initWithFrame:CGRectMake(x, SSP(220), w, SSP(380))];
    [self.ssRoot addSubview:_keysView];
    _hint = SSLabel(SSFont(17), SSColorDim, 1);
    _hint.textAlignment = NSTextAlignmentCenter;
    _hint.text = @"Play/Pause: Done   ·   You can also type with the Remote app or a Bluetooth keyboard";
    _hint.frame = CGRectMake(SSP(60), s.height - SSP(80), s.width - SSP(120), SSP(24));
    [self.ssRoot addSubview:_hint];
    [self layoutKeys];
    [self showText];
}

- (void)layoutKeys {
    for (NSArray *row in _views) for (UIView *v in row) [v removeFromSuperview];
    _views = [NSMutableArray array];
    _rows = SSKeyRows(_page);
    CGFloat w = _keysView.bounds.size.width, rowH = SSP(70), gap = SSP(8);
    for (NSUInteger r = 0; r < _rows.count; r++) {
        NSArray *keys = _rows[r];
        CGFloat kw = (w - gap * (keys.count - 1)) / keys.count;
        NSMutableArray *vrow = [NSMutableArray array];
        for (NSUInteger c = 0; c < keys.count; c++) {
            UILabel *l = SSLabel(r == _rows.count - 1 ? SSFont(20) : SSFont(28), SSColorText, 1);
            l.textAlignment = NSTextAlignmentCenter;
            l.text = keys[c];
            l.layer.cornerRadius = SSP(6);
            l.clipsToBounds = YES;
            l.frame = CGRectMake(floor(c * (kw + gap)), r * (rowH + gap), floor(kw), rowH);
            [_keysView addSubview:l];
            [vrow addObject:l];
        }
        [_views addObject:vrow];
    }
    [self highlight];
}

- (void)highlight {
    _r = MAX(0, MIN(_r, (NSInteger)_rows.count - 1));
    _c = MAX(0, MIN(_c, (NSInteger)[_rows[(NSUInteger)_r] count] - 1));
    for (NSUInteger r = 0; r < _views.count; r++)
        for (NSUInteger c = 0; c < [_views[r] count]; c++)
            ((UILabel *)_views[r][c]).backgroundColor = ((NSInteger)r == _r && (NSInteger)c == _c) ? SSColorAccent : SSColorCard;
}

- (void)showText { _field.text = [_text stringByAppendingString:@"▏"]; }

- (void)finish {
    void (^done)(NSString *) = _done;
    NSString *text = [_text copy];
    _done = nil;
    [self ssPop];
    if (done) done(text);
}

- (void)ssText:(NSString *)text {
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar ch = [text characterAtIndex:i];
        if (ch == '\r' || ch == '\n') { [self finish]; return; }
        if (ch == 0x7f || ch == 0x08) { if (_text.length) [_text deleteCharactersInRange:NSMakeRange(_text.length - 1, 1)]; }
        else if (ch >= 0x20 && ch < 0xF700) [_text appendFormat:@"%C", ch];
    }
    [self showText];
}

- (void)press {
    NSString *k = _rows[(NSUInteger)_r][(NSUInteger)_c];
    if (_r == (NSInteger)_rows.count - 1) {
        if ([k isEqualToString:@"⇧"]) { _page = _page == 1 ? 0 : 1; [self layoutKeys]; }
        else if ([k isEqualToString:@"#+="]) { _page = _page == 2 ? 0 : 2; [self layoutKeys]; }
        else if ([k isEqualToString:@"space"]) [_text appendString:@" "];
        else if ([k isEqualToString:@"⌫"]) { if (_text.length) [_text deleteCharactersInRange:NSMakeRange(_text.length - 1, 1)]; }
        else if ([k isEqualToString:@"clear"]) [_text setString:@""];
        else if ([k isEqualToString:@"Done"]) { [self finish]; return; }
    } else {
        [_text appendString:k];
        if (_page == 1) { _page = 0; [self layoutKeys]; }   // shift applies to one letter
    }
    [self showText];
}

- (BOOL)ssKey:(SSKey)key repeat:(BOOL)isRepeat {
    NSInteger n = (NSInteger)[_rows[(NSUInteger)_r] count];
    switch (key) {
        case SSKeyLeft: _c = (_c + n - 1) % n; break;
        case SSKeyRight: _c = (_c + 1) % n; break;
        case SSKeyUp: case SSKeyDown: {
            NSInteger nr = _r + (key == SSKeyUp ? -1 : 1);
            if (nr < 0 || nr >= (NSInteger)_rows.count) return YES;
            NSInteger nn = (NSInteger)[_rows[(NSUInteger)nr] count];
            _c = (NSInteger)(((double)_c + 0.5) / n * nn);
            _r = nr;
            break;
        }
        case SSKeySelect: [self press]; return YES;
        case SSKeyPlayPause: [self finish]; return YES;
        default: return NO;
    }
    [self highlight];
    return YES;
}

@end

// ---- stepper -----------------------------------------------------------------------
@implementation SSStepper {
    NSString *_title, *_footerText;
    NSInteger _value, _min, _max, _step, _big;
    NSString *(^_format)(NSInteger);
    void (^_changed)(NSInteger);
    UILabel *_valueLabel;
    UIView *_barBack, *_barFill;
}

- (instancetype)initWithTitle:(NSString *)title value:(NSInteger)value min:(NSInteger)min max:(NSInteger)max
                         step:(NSInteger)step bigStep:(NSInteger)big format:(NSString *(^)(NSInteger))format
                       footer:(NSString *)footer changed:(void (^)(NSInteger))changed {
    if ((self = [super init])) {
        _title = [title copy]; _footerText = [footer copy];
        _value = value; _min = min; _max = max; _step = step; _big = big;
        _format = [format copy]; _changed = [changed copy];
    }
    return self;
}

- (void)ssBuild {
    CGSize s = self.ssRoot.bounds.size;
    CGFloat w = SSP(760), x = floor((s.width - w) / 2);
    UILabel *h = SSLabel(SSLightFont(36), SSColorText, 1);
    h.textAlignment = NSTextAlignmentCenter;
    h.text = _title;
    h.frame = CGRectMake(x, SSP(80), w, SSP(48));
    [self.ssRoot addSubview:h];
    _valueLabel = SSLabel(SSLightFont(72), SSColorText, 1);
    _valueLabel.textAlignment = NSTextAlignmentCenter;
    _valueLabel.frame = CGRectMake(x, SSP(220), w, SSP(96));
    [self.ssRoot addSubview:_valueLabel];
    _barBack = [[UIView alloc] initWithFrame:CGRectMake(x + SSP(80), SSP(350), w - SSP(160), SSP(8))];
    _barBack.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.2];
    _barBack.layer.cornerRadius = SSP(4);
    [self.ssRoot addSubview:_barBack];
    _barFill = [[UIView alloc] initWithFrame:_barBack.frame];
    _barFill.backgroundColor = SSColorAccent;
    _barFill.layer.cornerRadius = SSP(4);
    [self.ssRoot addSubview:_barFill];
    UILabel *hint = SSLabel(SSFont(20), SSColorDim, 0);
    hint.textAlignment = NSTextAlignmentCenter;
    NSString *steps = [NSString stringWithFormat:@"◀︎ ▶︎  ±%ld        ▲ ▼  ±%ld        Select or Menu: Done",
                       (long)_step, (long)_big];
    hint.text = _footerText.length ? [NSString stringWithFormat:@"%@\n\n%@", steps, _footerText] : steps;
    hint.frame = CGRectMake(x, SSP(410), w, SSP(200));
    [self.ssRoot addSubview:hint];
    [self render];
}

- (void)render {
    _valueLabel.text = _format(_value);
    CGRect b = _barBack.frame;
    double f = _max > _min ? (double)(_value - _min) / (double)(_max - _min) : 0;
    _barFill.frame = CGRectMake(b.origin.x, b.origin.y, b.size.width * f, b.size.height);
}

- (void)set:(NSInteger)v {
    v = MAX(_min, MIN(_max, v));
    if (v == _value) return;
    _value = v;
    [self render];
    if (_changed) _changed(v);
}

- (BOOL)ssKey:(SSKey)key repeat:(BOOL)isRepeat {
    switch (key) {
        case SSKeyLeft: [self set:_value - _step]; return YES;
        case SSKeyRight: [self set:_value + _step]; return YES;
        case SSKeyDown: [self set:_value - _big]; return YES;
        case SSKeyUp: [self set:_value + _big]; return YES;
        case SSKeySelect: case SSKeyPlayPause: [self ssPop]; return YES;
        default: return NO;
    }
}

@end
