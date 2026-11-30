// Pairing: shows this player's pairing token (the Pairing PSK method) as a QR code and
// as text. Entering it in a server pairs the two: the connection is then authenticated
// both ways, and the server no longer needs "unpaired access" to play here.

#import "SS.h"
#import <CoreImage/CoreImage.h>

static UIImage *SSQRCode(NSString *text, CGFloat side) {
    @try {
        CIFilter *f = [CIFilter filterWithName:@"CIQRCodeGenerator"];
        if (!f) return nil;
        [f setValue:[text dataUsingEncoding:NSISOLatin1StringEncoding] forKey:@"inputMessage"];
        [f setValue:@"M" forKey:@"inputCorrectionLevel"];
        CIImage *qr = f.outputImage;
        if (!qr) return nil;
        CIContext *ctx = [CIContext contextWithOptions:@{kCIContextUseSoftwareRenderer: @YES}];
        CGImageRef cg = [ctx createCGImage:qr fromRect:qr.extent];
        if (!cg) return nil;
        // Scale up with hard edges so the modules stay crisp.
        UIGraphicsBeginImageContextWithOptions(CGSizeMake(side, side), YES, 1);
        CGContextRef c = UIGraphicsGetCurrentContext();
        CGContextSetInterpolationQuality(c, kCGInterpolationNone);
        [[UIColor whiteColor] setFill];
        UIRectFill(CGRectMake(0, 0, side, side));
        CGFloat quiet = side * 0.06;
        CGContextTranslateCTM(c, 0, side);
        CGContextScaleCTM(c, 1, -1);
        CGContextDrawImage(c, CGRectMake(quiet, quiet, side - 2 * quiet, side - 2 * quiet), cg);
        UIImage *out = UIGraphicsGetImageFromCurrentImageContext();
        UIGraphicsEndImageContext();
        CGImageRelease(cg);
        return out;
    } @catch (NSException *e) {
        SSLog(@"qr: %@", e);
        return nil;
    }
}

@implementation SSPairScreen {
    UIImageView *_qr;
    UILabel *_header, *_token, *_steps, *_status;
    NSString *_shownToken;
}

- (void)ssBuild {
    CGSize s = self.ssRoot.bounds.size;
    CGFloat q = SSP(330), qx = SSP(110), qy = floor((s.height - q) / 2) - SSP(10);
    _qr = [[UIImageView alloc] initWithFrame:CGRectMake(qx, qy, q, q)];
    _qr.layer.magnificationFilter = kCAFilterNearest;
    _qr.backgroundColor = [UIColor whiteColor];
    _qr.layer.cornerRadius = SSP(8);
    _qr.clipsToBounds = YES;
    [self.ssRoot addSubview:_qr];

    CGFloat x = qx + q + SSP(60), w = s.width - x - SSP(90);
    _header = SSLabel(SSLightFont(38), SSColorText, 1);
    _header.text = @"Pair With a Server";
    _header.frame = CGRectMake(x, qy, w, SSP(48));
    [self.ssRoot addSubview:_header];
    _steps = SSLabel(SSFont(20), SSRGB(0xd0d4dc), 0);
    _steps.text = @"In your Sendspin server (for example Music Assistant), add a Sendspin player by pairing token, "
                  @"then scan this code or type the token below.\n\n"
                  @"Pairing authenticates the connection both ways. Without it, the server can still play here "
                  @"while “Allow Servers Without Pairing” is on.";
    CGFloat sh = [_steps sizeThatFits:CGSizeMake(w, SSP(300))].height;
    _steps.frame = CGRectMake(x, qy + SSP(64), w, sh);
    [self.ssRoot addSubview:_steps];
    _token = SSLabel([UIFont fontWithName:@"Menlo-Regular" size:SSP(18)] ?: SSFont(18), SSColorText, 0);
    _token.frame = CGRectMake(x, qy + SSP(80) + sh, w, SSP(90));
    [self.ssRoot addSubview:_token];
    _status = SSLabel(SSFont(20), SSColorAccent, 2);
    _status.frame = CGRectMake(x, qy + q - SSP(50), w, SSP(56));
    [self.ssRoot addSubview:_status];
    UILabel *hint = SSLabel(SSFont(15), SSColorDim, 1);
    hint.textAlignment = NSTextAlignmentCenter;
    hint.text = @"The token is a secret: anyone who has it can pair a server with this Apple TV.  ·  Menu: Back";
    hint.frame = CGRectMake(SSP(60), s.height - SSP(48), s.width - SSP(120), SSP(20));
    [self.ssRoot addSubview:hint];
}

- (void)ssAppear:(BOOL)first {
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(render) name:SSStateChanged object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(render) name:SSSettingsChanged object:nil];
    [self render];
}

- (void)ssDisappear:(BOOL)final { [[NSNotificationCenter defaultCenter] removeObserver:self]; }
- (void)dealloc { [[NSNotificationCenter defaultCenter] removeObserver:self]; }

- (void)render {
    NSString *token = [SSStore shared].pairingToken;
    if (![token isEqualToString:_shownToken]) {
        _shownToken = token;
        _qr.image = SSQRCode(token, _qr.bounds.size.width);
        // Groups of 4 so the token can be read out and typed.
        NSMutableString *g = [NSMutableString string];
        for (NSUInteger i = 0; i < token.length; i += 4) {
            if (i) [g appendString:(i % 32 == 0) ? @"\n" : @" "];
            [g appendString:[token substringWithRange:NSMakeRange(i, MIN((NSUInteger)4, token.length - i))]];
        }
        _token.text = g;
    }
    SSNowState *s = [SSService shared].state;
    NSUInteger n = [SSStore shared].records.count;
    _status.text = s.pairingStatus.length ? s.pairingStatus
                 : s.connected && s.paired ? [NSString stringWithFormat:@"Paired with %@.", s.serverName]
                 : n ? [NSString stringWithFormat:@"Paired with %lu server%@.", (unsigned long)n, n == 1 ? @"" : @"s"] : @"";
}

@end
