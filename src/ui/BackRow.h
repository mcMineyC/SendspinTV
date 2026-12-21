// BackRow declarations this app needs beyond FRKit's (FRKit/Core/FRKBackRow.h explains the rules).
// Declarations only: these classes live in AppleTV.app, so fetch them with BRC(name).

#import "FRKit.h"

@interface ATVScreenSaverManager (SS)
- (char)isScreenSaverShowing;
- (void)_dismissScreenSaver:(id)arg;
@end

@interface ATVPowerManagementObserver : NSObject
+ (id)singleton;
- (void)wakeDevice;
- (void)setPlaybackPreventsIdleSleep:(char)prevent;
@end

@interface BRApplicationStackManager : NSObject
+ (id)singleton;
- (BRControllerStack *)stack;
@end
