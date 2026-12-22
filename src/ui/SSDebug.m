// This app's commands for FRKit's debug channel (FRKit/docs/08-debugging.md), which is inactive unless the file
// /var/mobile/Library/Caches/ssdebug exists. FRKit has snap, key, hold, wait and stack; these are added:
//   open            push the Sendspin home screen
//   np              bring Now Playing forward (even while the app is open)
//   state           log the sync statistics
// tools/drive.sh wraps this from the Mac.

#import "SS.h"

void SSDebugRegister(void) {
    [FRKDebug registerCommand:@"open" handler:^(NSArray *args) { [SSStack() pushController:[[SSHome alloc] init]]; }];
    [FRKDebug registerCommand:@"np" handler:^(NSArray *args) { [SSNowPlaying frkPresentSource:SSMediaIdentifier()]; }];
    [FRKDebug registerCommand:@"state" handler:^(NSArray *args) { SSLog(@"dbg %@", [[SSService shared] debugSummary]); }];
}
