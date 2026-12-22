// Start-up when AppleTV.app loads the bundle at boot. FRKit does the BackRow plumbing: re-parenting onto the real
// BackRow classes, the boot-loop guard, the crash logger and the debug channel.
//
// AppleTV.app loads every appliance bundle when its UI starts, long before anyone opens
// one, so this constructor is what makes the player run in the background from boot.

#import "SS.h"
#import "SSAudio.h"

BOOL SSRuntimeReady(void) { return FRKRuntimeReady(); }

__attribute__((constructor)) static void SSRuntimeInit(void) {
    @autoreleasepool {
        FRKConfig *config = [FRKConfig configWithAppName:@"SendspinTV"];
        config.displayName = @"Sendspin";       // in Now Playing, also in other apps
        config.debugPrefix = @"ss";             // Caches/ssdebug, sscmd, sssnap.jpg: what tools/drive.sh expects
        config.makeHomeScreen = ^BRController *{ return [[SSHome alloc] init]; };    // "Open Sendspin" in Now Playing
        BOOL ok = FRKRuntimeStart(config, ^BOOL{
            BOOL all = FRK_REPARENT(SSApplianceInfo, BRApplianceInfo);
            all &= FRK_REPARENT(SSAppliance, BRBaseAppliance);
            all &= FRK_REPARENT(SSScreen, BRController);
            return all;
        });
        SSLog(@"loaded %@: ok=%d", SS_APP_VERSION, ok);
        if (!ok) return;
        [FRKTheme use:[FRKTheme themeWithAccent:SSColorAccent]];
        // The audio session belongs to all of AppleTV.app: don't end it while another app still plays.
        [SSAudio shared].sessionBlock = ^(BOOL active) {
            if (active) FRKAudioSessionHold(@"sendspintv.music"); else FRKAudioSessionRelease(@"sendspintv.music");
        };
        { extern void SSDebugRegister(void); SSDebugRegister(); }

        // Start the player once the UI is up. Until a name has been chosen in the app
        // it stays off, so a fresh install doesn't announce itself on the network.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            @try {
                SSMediaStart();
                [[SSPresenter shared] start];
                if ([SSStore shared].configured) [[SSService shared] start];
                else SSLog(@"not configured yet; open the app to name this player");
            } @catch (NSException *e) {
                SSLog(@"start failed: %@ %@", e, e.callStackSymbols);
            }
        });
    }
}
