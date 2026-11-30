// Runtime glue: placeholder superclasses, re-parenting onto the real BackRow classes,
// a boot-loop guard, and starting the player when AppleTV.app loads the bundle at boot.
//
// AppleTV.app loads every appliance bundle when its UI starts, long before anyone opens
// one, so this constructor is what makes the player run in the background from boot.

#import "SS.h"
#include <sys/stat.h>

// ---- placeholder superclasses ----------------------------------------------
// They exist only so the bundle links and the runtime accepts our subclasses when the
// image is mapped. They are never instantiated.
@implementation BRControl
- (BOOL)brEventAction:(BREvent *)e { return NO; }
- (void)layoutSubcontrols {}
- (void)controlWasActivated {}
- (void)controlWasDeactivated {}
- (void)setAcceptsFocus:(BOOL)a {}
@end
@implementation BRController
- (id)init { return [super init]; }
- (void)wasPushed {}
- (void)wasPopped {}
- (void)wasBuried {}
- (void)wasExhumed {}
- (BRControllerStack *)stack { return nil; }
- (BOOL)recreateOnReselect { return NO; }
@end
@implementation BRApplianceInfo
- (NSString *)key { return nil; }
- (NSString *)name { return nil; }
- (NSDictionary *)info { return nil; }
@end
@implementation BRBaseAppliance
- (id)init { return [super init]; }
- (id)initWithApplianceInfo:(id)info { return [super init]; }
- (id)applianceInfo { return nil; }
@end

// ---- re-parenting ------------------------------------------------------------
// objc2 class layout: { isa, superclass, cache..., data }. The superclass slot of the
// class and its metaclass is overwritten while the class is still unrealized, so the
// runtime lays out ivars and caches against the real BackRow superclass.
static BOOL SSReparent(void *clsSym, void *metaSym, const char *name, const char *superName) {
    Class realSuper = objc_getClass(superName);
    if (!realSuper) { SSLog(@"reparent %s: missing %s", name, superName); return NO; }
    ((void **)clsSym)[1] = (__bridge void *)realSuper;
    ((void **)metaSym)[1] = (__bridge void *)object_getClass(realSuper);
    return YES;
}

#define SS_REPARENT(cls, sup) do { \
    extern void *ss_c_##cls __asm("_OBJC_CLASS_$_" #cls); \
    extern void *ss_m_##cls __asm("_OBJC_METACLASS_$_" #cls); \
    ok &= SSReparent(&ss_c_##cls, &ss_m_##cls, #cls, #sup); } while (0)

static BOOL gReady = NO;
static NSUncaughtExceptionHandler *gPrevHandler;

static void SSUncaught(NSException *e) {
    // Written synchronously: the process is about to die.
    FILE *f = fopen("/var/mobile/Library/Logs/SendspinTV.log", "a");
    if (f) {
        fprintf(f, "UNCAUGHT %s: %s\n%s\n", e.name.UTF8String, e.reason.UTF8String,
                [[e.callStackSymbols componentsJoinedByString:@"\n"] UTF8String]);
        fclose(f);
    }
    if (gPrevHandler) gPrevHandler(e);
}

BOOL SSRuntimeReady(void) { return gReady; }

#define SS_BOOT_PATH "/var/mobile/Library/Caches/SendspinTV.boot"

__attribute__((constructor)) static void SSRuntimeInit(void) {
    @autoreleasepool {
        // Boot-loop guard: after 3 loads that didn't survive 30 s, stay inert so a bug
        // here can't take the whole Apple TV UI down.
        int boots = 0;
        FILE *f = fopen(SS_BOOT_PATH, "r");
        if (f) { if (fscanf(f, "%d", &boots) != 1) boots = 0; fclose(f); }
        if (boots >= 3) {
            NSLog(@"[SendspinTV] disabled after %d failed starts; delete %s to re-enable", boots, SS_BOOT_PATH);
            return;
        }
        f = fopen(SS_BOOT_PATH, "w");
        if (f) { fprintf(f, "%d\n", boots + 1); fclose(f); }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            unlink(SS_BOOT_PATH);
        });

        BOOL ok = YES;
        SS_REPARENT(SSApplianceInfo, BRApplianceInfo);
        SS_REPARENT(SSAppliance, BRBaseAppliance);
        SS_REPARENT(SSScreen, BRController);
        gReady = ok;
        gPrevHandler = NSGetUncaughtExceptionHandler();
        NSSetUncaughtExceptionHandler(SSUncaught);
        SSLog(@"loaded %@: ok=%d os=%@", SS_APP_VERSION, ok, [BRC(ATVVersionInfo) currentOSVersion]);
        if (!ok) return;
        { extern void SSDebugStart(void); SSDebugStart(); }

        // Start the player once the UI is up. Until a name has been chosen in the app
        // it stays off, so a fresh install doesn't announce itself on the network.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            @try {
                [[SSPresenter shared] start];
                if ([SSStore shared].configured) [[SSService shared] start];
                else SSLog(@"not configured yet; open the app to name this player");
            } @catch (NSException *e) {
                SSLog(@"start failed: %@ %@", e, e.callStackSymbols);
            }
        });
    }
}
