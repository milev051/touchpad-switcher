// Where the window scan (ring_windows.m) reads the system from: the live
// system, or a recorded snapshot (JSON) for tests. Every step of the scan
// asks the source instead of calling CGWindowList, Accessibility,
// AppleScript or SkyLight itself.
#import <Cocoa/Cocoa.h>

// One window as Accessibility reports it. Live values are read on demand,
// so the scan asks only for what it needs, as before.
@protocol RingAXWindow <NSObject>
// Stored on the card (RingEntry.accessibilityWindowObject); one object per window.
@property(nonatomic, readonly) id element;
@property(nonatomic, readonly) CGWindowID windowID;   // kCGNullWindowID when unknown
@property(nonatomic, readonly) NSString *subrole;
@property(nonatomic, readonly) NSString *title;
@property(nonatomic, readonly) BOOL minimized;
- (BOOL)getBounds:(CGRect *)bounds;
// Tab buttons: title, selected, element.
- (NSArray<NSDictionary *> *)tabs;
@optional
// For recording: every tab button and radio button, with role, subrole and
// inTabGroup, so a replay applies the same tab rule.
- (NSArray<NSDictionary *> *)tabControls;
@end

@protocol RingWindowSource <NSObject>
// Regular apps that can own cards, by pid.
- (NSDictionary<NSNumber *, NSRunningApplication *> *)switchableAppsByPID;
// Finder window id -> folder ("~/...").
- (NSDictionary<NSNumber *, NSString *> *)finderPaths;
// The complete CG window list, front to back (kCGWindow* keys).
- (NSArray<NSDictionary *> *)windowInfos;
// Chrome tab rows from AppleScript. nil: no answer; empty: no windows.
- (NSArray<NSDictionary *> *)chromeTabRowsForPID:(pid_t)pid;
// Chrome AX windows: id and title.
- (NSArray<NSDictionary *> *)chromeAXWindowsForPID:(pid_t)pid;
// nil when Accessibility did not answer for this app.
- (NSArray<id<RingAXWindow>> *)axWindowsForPID:(pid_t)pid;
- (BOOL)canReadSpaces;
- (uint64_t)spaceIDForWindow:(CGWindowID)windowID;
- (NSSet<NSNumber *> *)activeSpaceIDs;
@end

id<RingWindowSource> RingLiveWindowSource(void);

// Snapshot JSON: apps, windowInfos, ax (pid -> windows), spaces, activeSpaces,
// finderPaths, chromeTabs, chromeAXWindows, accessibility, canReadSpaces.
// bundleIDs limits the recording to those apps (nil: every app).
NSDictionary *RingRecordWindowSnapshot(id<RingWindowSource> source, NSSet<NSString *> *bundleIDs);
// accessibility:NO replays the snapshot as an app without the permission.
id<RingWindowSource> RingSnapshotWindowSource(NSDictionary *snapshot, BOOL accessibility);
