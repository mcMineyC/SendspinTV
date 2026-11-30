// The appliance: what AppleTV.app loads from Appliances/SendspinTV.frappliance.

#import "SS.h"

@interface SSBundleAnchor : NSObject
@end
@implementation SSBundleAnchor
@end

NSBundle *SSBundle(void) { return [NSBundle bundleForClass:[SSBundleAnchor class]]; }

@interface SSApplianceInfo : BRApplianceInfo
@end

@implementation SSApplianceInfo
- (NSString *)key { return [SSBundle() bundleIdentifier] ?: @"com.apple.frontrow.appliance.sendspintv"; }
- (NSString *)name { return @"Sendspin"; }
- (id)localizedStringsFileName { return @"sendspintv"; }
@end

// Shown above the main menu while our icon is highlighted.
@interface SSTopShelfController : NSObject
@end

@implementation SSTopShelfController
- (void)selectCategoryWithIdentifier:(id)identifier {}
- (void)refresh {}
- (id)ssShelf {
    @try {
        BRTopShelfView *shelf = [[BRC(BRTopShelfView) alloc] init];
        UIImage *logo = [UIImage imageWithContentsOfFile:[SSBundle() pathForResource:@"TopShelf" ofType:@"png"]];
        if (logo && [shelf respondsToSelector:@selector(setCustomLogoControl:)]) {
            BRControl *holder = [[BRC(BRControl) alloc] init];
            UIImageView *iv = [[UIImageView alloc] initWithImage:logo];
            iv.contentMode = UIViewContentModeScaleAspectFit;
            iv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            holder.frame = CGRectMake(0, 0, logo.size.width, logo.size.height);
            iv.frame = holder.bounds;
            [holder addSubview:iv];
            [shelf setCustomLogoControl:holder];
        }
        return shelf;
    } @catch (NSException *e) {
        SSLog(@"top shelf failed: %@", e);
        return nil;
    }
}
- (id)topShelfView { return [self ssShelf]; }
- (id)mainMenuShelfView { return [self ssShelf]; }
@end

@interface SSAppliance : BRBaseAppliance
@end

@implementation SSAppliance {
    SSTopShelfController *_shelf;
    NSArray *_categories;
    SSApplianceInfo *_info;
}

- (id)init { return [self initWithApplianceInfo:nil]; }

- (id)initWithApplianceInfo:(id)info {
    if (!SSRuntimeReady()) return nil;
    if ((self = [super initWithApplianceInfo:info])) {
        _shelf = [[SSTopShelfController alloc] init];
        _info = [[SSApplianceInfo alloc] init];
        id cat = [BRC(BRApplianceCategory) categoryWithName:@"Sendspin" identifier:@"sendspin" preferredOrder:0];
        _categories = cat ? @[cat] : @[];
    }
    return self;
}

- (id)applianceInfo { return _info; }
- (id)applianceCategories { return _categories; }
- (id)topShelfController { return _shelf; }
- (id)identifierForContentAlias:(id)alias { return @"sendspin"; }
- (BOOL)handleObjectSelection:(id)object userInfo:(id)userInfo { return YES; }
- (BOOL)handlePlay:(id)item userInfo:(id)userInfo { return NO; }

- (id)controllerForIdentifier:(id)identifier args:(id)args {
    SSLog(@"opened from the main menu");
    @try {
        // beigelist would embed what we return under its category bar. Return a blank
        // placeholder and put Home full screen on top; Home's Menu handler pops both.
        dispatch_async(dispatch_get_main_queue(), ^{
            BRControllerStack *stack = SSStack();
            for (id c in [stack controllers]) if ([c isKindOfClass:[SSHome class]]) return;
            [stack pushController:[[SSHome alloc] init]];
        });
        return [[SSScreen alloc] init];
    } @catch (NSException *e) {
        SSLog(@"open failed: %@ %@", e, e.callStackSymbols);
        return nil;
    }
}

@end
