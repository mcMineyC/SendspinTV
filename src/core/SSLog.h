// Logging shared by the core and the UI. On the Apple TV it goes to
// /var/mobile/Library/Logs/SendspinTV.log (and the system log); on the Mac test
// harness, to stderr.

#import <Foundation/Foundation.h>

void SSLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
void SSLogSetPath(NSString *path);      // nil: stderr only
BOOL SSDebugEnabled(void);              // the debug flag file exists
NSString *SSLogPath(void);
