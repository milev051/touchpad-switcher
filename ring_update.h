#import <Foundation/Foundation.h>

@interface RingRelease : NSObject
@property(nonatomic, copy) NSString *version;
@property(nonatomic, strong) NSURL *assetURL;
@end

RingRelease *RingLatestRelease(NSError **error);
BOOL RingVersionNewer(NSString *current, NSString *candidate);
BOOL RingInstallRelease(RingRelease *release, NSError **error);

typedef NS_ENUM(NSInteger, RingAutomaticUpdateResult) {
    RingAutomaticUpdateFailed, RingAutomaticUpdateUnchanged, RingAutomaticUpdateInstalled
};
// One check, with injectable operations for offline verification.
RingAutomaticUpdateResult RingRunAutomaticUpdateCheck(NSString *current,
    RingRelease *(^fetch)(NSError **), BOOL (^install)(RingRelease *, NSError **),
    void (^relaunch)(void), NSError **error);
// Starts only in the installed app; checks on launch and every 15 minutes.
void RingStartAutomaticUpdates(void (^relaunchWhenIdle)(void));
