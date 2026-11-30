// Runs the Sendspin core (src/core) on the Mac, headless, for end-to-end tests
// against a real server (tools/mac/e2e.sh drives it with `sendspin serve`).
//
//   build/mac/sstest [store.json] [seconds]
//
// Prints the UI state whenever it changes and the sync statistics every 2 s. Audio is
// rendered through the default output unit at zero gain unless SS_AUDIBLE is set.
// SS_TOKEN=1 prints the pairing token and exits.

#import <Foundation/Foundation.h>
#import "../../src/core/SSService.h"
#import "../../src/core/SSStore.h"
#import "../../src/core/SSLog.h"

static NSString *Describe(SSNowState *s) {
    NSDictionary *m = s.metadata;
    return [NSString stringWithFormat:
        @"STATE connected=%d server=%@ paired=%d awaiting=%d activities=%@ roles=%@ group=%@ playback=%@ streaming=%d "
        @"title=%@ artist=%@ album=%@ pos=%.0f/%.0f art=%lu colors=%d controller=%@ pairing=%@",
        s.connected, s.serverName, s.paired, s.awaitingApproval, [s.activities componentsJoinedByString:@"+"],
        [s.activeRoles componentsJoinedByString:@","], s.groupName, s.playbackState, s.streaming,
        m[@"title"], m[@"artist"], m[@"album"], s.trackPositionMs, s.trackDurationMs, (unsigned long)s.artwork.length,
        s.colors != nil, [s.controller[@"supported_commands"] componentsJoinedByString:@","], s.pairingStatus];
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc > 1) [SSStore setPath:[NSString stringWithUTF8String:argv[1]]];
        double seconds = argc > 2 ? atof(argv[2]) : 60;
        SSStore *st = [SSStore shared];
        if (getenv("SS_TOKEN")) {
            printf("CLIENT_ID %s\nTOKEN %s\n", st.clientId.UTF8String, st.pairingToken.UTF8String);
            // The spec's reference vector for the token encoding.
            uint8_t k[32], p[32];
            for (int i = 0; i < 32; i++) { k[i] = (uint8_t)i; p[i] = (uint8_t)(0xe0 + i); }
            NSString *t = [SSStore tokenForKey:[NSData dataWithBytes:k length:32] psk:[NSData dataWithBytes:p length:32]];
            BOOL ok = [t isEqual:@"SP:0AAAQEAYEAUDAOCAJBIFQYDIOB4IBCEQTCQKRMFYYDENBWHA5DYP6BYPC4PSOLZXH5DU6V97M5XXO74HR6LZ7J5PW674PT6X37T6757Y"];
            printf("TOKEN_VECTOR %s\n", ok ? "ok" : t.UTF8String);
            return ok ? 0 : 1;
        }
        if (getenv("SS_NAME")) st.playerName = [NSString stringWithUTF8String:getenv("SS_NAME")];
        st.configured = YES;
        SSService *svc = [SSService shared];
        __block NSString *last = nil;
        [[NSNotificationCenter defaultCenter] addObserverForName:SSStateChanged object:nil queue:nil usingBlock:^(NSNotification *n) {
            NSString *d = Describe(svc.state);
            if (![d isEqual:last]) { printf("%s\n", d.UTF8String); fflush(stdout); last = d; }
        }];
        [[NSNotificationCenter defaultCenter] addObserverForName:SSPlaybackArrived object:nil queue:nil usingBlock:^(NSNotification *n) {
            printf("EVENT playback arrived\n"); fflush(stdout);
        }];
        [svc start];
        [NSTimer scheduledTimerWithTimeInterval:2 repeats:YES block:^(NSTimer *t) {
            printf("STATS %s pos=%.0f\n", svc.debugSummary.UTF8String, svc.state.trackPositionMs); fflush(stdout);
        }];
        // Remote-control style commands on stdin: "cmd pause", "vol 40", "seek -5000".
        dispatch_source_t in = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_event_handler(in, ^{
            char line[256];
            if (!fgets(line, sizeof(line), stdin)) { dispatch_source_cancel(in); return; }
            NSArray *w = [[[NSString stringWithUTF8String:line] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] componentsSeparatedByString:@" "];
            if (w.count < 2) return;
            if ([w[0] isEqual:@"cmd"]) [svc command:w[1]];
            else if ([w[0] isEqual:@"vol"]) [svc setPlayerVolume:[w[1] integerValue]];
            else if ([w[0] isEqual:@"seek"]) [svc seekRelativeMs:[w[1] integerValue]];
            else if ([w[0] isEqual:@"delay"]) [svc setOutputDelayMs:[w[1] integerValue]];
            printf("SENT %s", line); fflush(stdout);
        });
        dispatch_resume(in);
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
        [svc stop];
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
        printf("FINAL %s\n", svc.debugSummary.UTF8String);
    }
    return 0;
}
