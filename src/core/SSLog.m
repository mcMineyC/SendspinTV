#import "SSLog.h"
#include <sys/stat.h>
#include <unistd.h>

#if TARGET_OS_IPHONE
static NSString *gPath = @"/var/mobile/Library/Logs/SendspinTV.log";
#else
static NSString *gPath = nil;
#endif

void SSLogSetPath(NSString *path) { gPath = [path copy]; }
NSString *SSLogPath(void) { return gPath; }

BOOL SSDebugEnabled(void) {
#if TARGET_OS_IPHONE
    static int on = -1;
    if (on < 0) on = access("/var/mobile/Library/Caches/ssdebug", F_OK) == 0;
    return on;
#else
    return getenv("SS_DEBUG") != NULL;
#endif
}

void SSLog(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        q = dispatch_queue_create("ss.log", DISPATCH_QUEUE_SERIAL);
        struct stat st;
        if (gPath && stat(gPath.fileSystemRepresentation, &st) == 0 && st.st_size > 1024 * 1024)
            unlink(gPath.fileSystemRepresentation);
    });
    NSTimeInterval t = [NSDate timeIntervalSinceReferenceDate];
    NSString *path = gPath;
    dispatch_async(q, ^{
        if (!path) {
            fprintf(stderr, "%.3f %s\n", fmod(t, 10000.0), msg.UTF8String);
            return;
        }
        NSLog(@"[SendspinTV] %@", msg);
        FILE *f = fopen(path.fileSystemRepresentation, "a");
        if (!f) return;
        fprintf(f, "%.3f %s\n", t, msg.UTF8String);
        fclose(f);
    });
}
