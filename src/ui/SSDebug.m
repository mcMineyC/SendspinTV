// Development-only remote control over SSH. Inactive unless the file
// /var/mobile/Library/Caches/ssdebug exists. Commands are written one per
// line to /var/mobile/Library/Caches/sscmd and run in order:
//   snap            screenshot -> /var/mobile/Library/Caches/sssnap.jpg
//   key <action>    press+release a remote action (BRRemoteAction code)
//   hold <action> <seconds>
//   wait <seconds>
//   open            push the Sendspin home screen
//   np              bring Now Playing forward (as when a server starts playing)
//   state           log the sync statistics
//   stack           log the controller stack
// tools/drive.sh wraps this from the Mac.

#import "SS.h"
#include <dlfcn.h>
#include <objc/message.h>

#define SS_DBG_FLAG "/var/mobile/Library/Caches/ssdebug"
#define SS_DBG_CMD  @"/var/mobile/Library/Caches/sscmd"
#define SS_DBG_SNAP @"/var/mobile/Library/Caches/sssnap.jpg"
#define SS_DBG_DONE @"/var/mobile/Library/Caches/sscmd.done"

static void SSDbgPost(int action, int value) {
    id ev = ((id (*)(Class, SEL, int, int))objc_msgSend)(BRC(BREvent), @selector(eventWithAction:value:), action, value);
    id app = [BRC(BRApplication) performSelector:@selector(sharedApplication)];
    [app performSelector:@selector(postEvent:) withObject:ev];
}

static void SSDbgSnap(void) {
    UIImage *img = nil;
    UIImage *(*create)(void) = dlsym(RTLD_DEFAULT, "_UICreateScreenUIImage");
    if (create) img = CFBridgingRelease((__bridge CFTypeRef)create());
    if (!img) {
        CGImageRef (*get)(void) = dlsym(RTLD_DEFAULT, "UIGetScreenImage");
        if (get) { CGImageRef r = get(); if (r) { img = [UIImage imageWithCGImage:r]; CGImageRelease(r); } }
    }
    if (!img) {
        CALayer *root = [BRC(BRWindow) performSelector:@selector(rootLayer)];
        CGSize s = root.bounds.size;
        UIGraphicsBeginImageContextWithOptions(s, YES, 1);
        [root renderInContext:UIGraphicsGetCurrentContext()];
        img = UIGraphicsGetImageFromCurrentImageContext();
        UIGraphicsEndImageContext();
    }
    [UIImageJPEGRepresentation(img, 0.6) writeToFile:SS_DBG_SNAP atomically:YES];
    SSLog(@"dbg snap %@", NSStringFromCGSize(img.size));
}

static id SSDbgStack(void) {
    id mgr = [BRC(BRApplicationStackManager) performSelector:@selector(singleton)];
    return [mgr performSelector:@selector(stack)];
}

static void SSDbgPoll(void);

static void SSDbgRun(NSArray *lines, NSUInteger i) {
    if (i >= lines.count) {
        [@"done" writeToFile:SS_DBG_DONE atomically:YES encoding:NSUTF8StringEncoding error:nil];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 0.3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ SSDbgPoll(); });
        return;
    }
    NSArray *w = [[lines[i] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]
                  componentsSeparatedByString:@" "];
    NSString *c = w[0];
    double delay = 0.35;
    @try {
        if ([c isEqualToString:@"snap"]) SSDbgSnap();
        else if ([c isEqualToString:@"key"] && w.count > 1) {
            int a = [w[1] intValue];
            SSDbgPost(a, 1);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 0.08 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ SSDbgPost(a, 0); });
        } else if ([c isEqualToString:@"hold"] && w.count > 2) {
            int a = [w[1] intValue]; double s = [w[2] doubleValue];
            SSDbgPost(a, 1);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, s * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ SSDbgPost(a, 0); });
            delay = s + 0.3;
        } else if ([c isEqualToString:@"wait"] && w.count > 1) delay = [w[1] doubleValue];
        else if ([c isEqualToString:@"open"]) [SSDbgStack() pushController:[[SSHome alloc] init]];
        else if ([c isEqualToString:@"np"]) [[SSPresenter shared] showNowPlaying:YES];
        else if ([c isEqualToString:@"state"]) SSLog(@"dbg %@", [[SSService shared] debugSummary]);
        else if ([c isEqualToString:@"stack"]) SSLog(@"dbg stack %@", [SSDbgStack() controllers]);
        else if (c.length) SSLog(@"dbg unknown command %@", lines[i]);
    } @catch (NSException *e) {
        SSLog(@"dbg %@ failed: %@", lines[i], e);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delay * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ SSDbgRun(lines, i + 1); });
}

static void SSDbgPoll(void) {
    NSString *cmd = [NSString stringWithContentsOfFile:SS_DBG_CMD encoding:NSUTF8StringEncoding error:nil];
    if (cmd) {
        [[NSFileManager defaultManager] removeItemAtPath:SS_DBG_CMD error:nil];
        [[NSFileManager defaultManager] removeItemAtPath:SS_DBG_DONE error:nil];
        SSDbgRun([cmd componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]], 0);
        return;   // SSDbgRun reschedules polling when the batch finishes
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 0.3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ SSDbgPoll(); });
}

void SSDebugStart(void) {
    if (access(SS_DBG_FLAG, F_OK) != 0) return;
    SSLog(@"debug channel active");
    dispatch_async(dispatch_get_main_queue(), ^{ SSDbgPoll(); });
}
