// Minimal BackRow declarations for Apple TV 3 (Apple TV Software 7.x / iOS 8.4.x).
//
// On this firmware every BackRow class lives inside /Applications/AppleTV.app/AppleTV
// and none of them are exported, so nothing here can be linked against directly.
// Signatures are taken from the runtime dumps in vendor/AppleTV-ExportPatch.
//
// Two rules follow from that:
//  1. Classes we SUBCLASS are declared with SS_STUB. At link time they resolve to
//     empty placeholder classes in our own bundle (SSStub_<name>); SSRuntime.m then
//     re-parents our subclasses onto the real BackRow classes before first use.
//  2. Classes we only MESSAGE must be fetched with BRC(name) (objc_getClass).
//     Never write [BRSomething classMethod] directly.

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#define SS_STUB(n) __attribute__((objc_runtime_name("SSStub_" #n)))
#define BRC(n) ((Class)objc_getClass(#n))

@class BREvent, BRControllerStack;

// ---- subclassed (stubbed) -------------------------------------------------

SS_STUB(BRControl)
@interface BRControl : UIView
- (BOOL)brEventAction:(BREvent *)event;
- (void)layoutSubcontrols;
- (void)controlWasActivated;
- (void)controlWasDeactivated;
- (void)setAcceptsFocus:(BOOL)accepts;
@end

SS_STUB(BRController)
@interface BRController : BRControl
- (id)init;
- (void)wasPushed;
- (void)wasPopped;
- (void)wasBuried;
- (void)wasExhumed;
- (BRControllerStack *)stack;
- (BOOL)recreateOnReselect;
@end

SS_STUB(BRApplianceInfo)
@interface BRApplianceInfo : NSObject
- (NSString *)key;
- (NSString *)name;
- (NSDictionary *)info;
@end

SS_STUB(BRBaseAppliance)
@interface BRBaseAppliance : NSObject
- (id)init;
- (id)initWithApplianceInfo:(id)info;
- (id)applianceInfo;
@end

// ---- messaged only (use BRC()) ---------------------------------------------

@interface BREvent : NSObject
- (int)remoteAction;
- (int)value;
- (unsigned int)originator;
- (NSDictionary *)eventDictionary;
@end

@interface BRControllerStack : NSObject
- (void)pushController:(id)controller;
- (void)popController;
- (void)popToController:(id)controller;
- (void)swapController:(id)controller;
- (void)removeController:(id)controller;
- (id)peekController;
- (NSArray *)controllers;
@end

@interface BRWindow : NSObject
+ (CGRect)interfaceFrame;
@end

@interface BRApplianceCategory : NSObject
+ (id)categoryWithName:(NSString *)name identifier:(id)identifier preferredOrder:(float)order;
@end

@interface BRTopShelfView : BRControl
- (void)setCustomLogoControl:(id)control;
@end

@interface ATVScreenSaverManager : NSObject
+ (id)singleton;
- (void)_updateActivity:(id)arg;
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

@interface BRBackgroundTaskManager : NSObject
+ (void)holdOffBackgroundTasks;
@end

@interface ATVVersionInfo : NSObject
+ (id)currentOSVersion;
+ (id)currentOSBuildVersion;
@end

// Remote actions as delivered in -[BREvent remoteAction].
typedef NS_ENUM(int, BRRemoteAction) {
    kBRMenu = 1, kBRMenuHold = 2, kBRUp = 3, kBRDown = 4, kBRSelect = 5,
    kBRLeft = 6, kBRRight = 7, kBRRewind2 = 8, kBRFastFwd2 = 9, kBRPlayPause = 10,
    kBRPageUp = 13, kBRPageDown = 14, kBRPause = 15, kBRPlay2 = 16, kBRStop = 17,
    kBRFastFwd = 18, kBRRewind = 19, kBRSkipFwd = 20, kBRSkipBack = 21,
    kBRSelectHold = 22, kBRKeyPress = 47, kBRKeyPress42 = 48,
};
