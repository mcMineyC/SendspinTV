// Apple TV UI for the Sendspin player. The protocol core lives in src/core and has no
// BackRow or UIKit dependencies; everything here runs on the main thread.

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import "BackRow.h"
#import "SSLog.h"
#import "SSService.h"
#import "SSStore.h"

#define SS_APP_VERSION @"1.0.0"

BOOL SSRuntimeReady(void);
NSBundle *SSBundle(void);

// ---- metrics & style ---------------------------------------------------------
// Layout is authored for a 1280x720 canvas and scaled to the real interface.
CGSize SSScreenSize(void);
CGFloat SSP(CGFloat v);
UIFont *SSFont(CGFloat size);
UIFont *SSBoldFont(CGFloat size);
UIFont *SSLightFont(CGFloat size);
UIColor *SSRGB(uint32_t hex);
#define SSColorBG     SSRGB(0x0d0f14)
#define SSColorCard   SSRGB(0x1f232d)
#define SSColorAccent SSRGB(0x2bb673)
#define SSColorText   [UIColor whiteColor]
#define SSColorDim    SSRGB(0x9aa0ad)
UILabel *SSLabel(UIFont *font, UIColor *color, NSInteger lines);
NSString *SSClock(double seconds);            // "3:07", "1:02:03"
UIColor *SSColorFrom(id rgbArray);            // @[r, g, b] from the color role, or nil

// ---- screens -----------------------------------------------------------------
typedef NS_ENUM(NSInteger, SSKey) {
    SSKeyNone, SSKeyUp, SSKeyDown, SSKeyLeft, SSKeyRight, SSKeySelect, SSKeyMenu,
    SSKeyPlayPause, SSKeySelectHold, SSKeyFwd, SSKeyRew,
};

@interface SSScreen : BRController
@property (nonatomic, readonly) UIView *ssRoot;
- (void)ssBuild;                                      // once, before first display
- (void)ssAppear:(BOOL)first;                         // pushed (first) or exhumed
- (void)ssDisappear:(BOOL)final;                      // buried, or popped (final)
- (BOOL)ssKey:(SSKey)key repeat:(BOOL)isRepeat;       // YES if handled
- (void)ssKeyUp:(SSKey)key;
- (void)ssText:(NSString *)text;                      // typed on a keyboard / Remote app
- (BOOL)ssWantsRepeat:(SSKey)key;
- (void)ssPush:(BRController *)screen;
- (void)ssPop;
- (void)ssNotice:(NSString *)text;                    // centered message (nil clears)
- (void)ssToast:(NSString *)text;
- (BOOL)ssAlive;
@end

// The controller stack of the whole Apple TV UI.
BRControllerStack *SSStack(void);
SSScreen *SSTopScreen(void);                          // nil when another app is on top

@interface SSRows : UIView
@property (nonatomic) NSInteger ssIndex;
- (void)ssSetTitles:(NSArray *)titles values:(NSArray *)values;
- (void)ssMove:(NSInteger)index animated:(BOOL)animated;
- (NSInteger)ssCount;
@end

@interface SSMenuItem : NSObject
@property (nonatomic, copy) NSString *title, *value;
@property (nonatomic, copy) void (^action)(void);
+ (SSMenuItem *)title:(NSString *)title value:(NSString *)value action:(void (^)(void))action;
@end

@interface SSMenu : SSScreen
- (instancetype)initWithTitle:(NSString *)title;
@property (nonatomic, copy) NSString *ssFooter;
@property (nonatomic, copy) NSArray *(^ssItemsBlock)(void);   // re-evaluated on appear and after each action
- (void)ssReload;
@end

@interface SSKeyboard : SSScreen
- (instancetype)initWithTitle:(NSString *)title text:(NSString *)text done:(void (^)(NSString *text))done;
@end

// Adjust a number with the remote: Left/Right small steps, Up/Down big ones.
@interface SSStepper : SSScreen
- (instancetype)initWithTitle:(NSString *)title value:(NSInteger)value min:(NSInteger)min max:(NSInteger)max
                         step:(NSInteger)step bigStep:(NSInteger)big format:(NSString *(^)(NSInteger v))format
                       footer:(NSString *)footer changed:(void (^)(NSInteger v))changed;
@end

@interface SSHome : SSScreen
@end

// FRKit's Now Playing screen, which shows any app's source. -init shows whatever is playing on the box;
// -initWithSource:SSMediaIdentifier() shows this player.
@interface SSNowPlaying : FRKNowPlaying
@end

// This player as a source in FRKit's system-wide now playing (FRKMediaCenter).
void SSMediaStart(void);
NSString *SSMediaIdentifier(void);

@interface SSPairScreen : SSScreen
@end

// Brings Now Playing forward when a server starts playing here, and keeps the box
// awake while it plays.
@interface SSPresenter : NSObject
+ (SSPresenter *)shared;
- (void)start;
- (void)showNowPlaying:(BOOL)wake;
@end
