#import "ring_quick_switch.h"

const uint64_t kRingQuickTapMaxNanos = 250000000ULL;   // 250 ms

// Above the drift of a still press (0.5% in 250 ms, events.jsonl 2026-11-26).
const double kRingRevealTravel = 0.006;

BOOL ringIsQuickTap(uint64_t pressNanos, double travel, NSInteger selection,
                    BOOL shortcutsShown, BOOL pageChanged) {
    return pressNanos > 0 && pressNanos < kRingQuickTapMaxNanos && travel < kRingRevealTravel &&
           selection == -1 && !shortcutsShown && !pageChanged;
}

BOOL ringShouldRevealMenu(uint64_t pressNanos, double travel, NSInteger selection,
                          BOOL shortcutsShown) {
    return pressNanos >= kRingQuickTapMaxNanos || travel >= kRingRevealTravel ||
           selection >= 0 || shortcutsShown;
}

// Most recent first. Only touched on the main queue.
static NSMutableArray<NSRunningApplication *> *g_recentApps;

static void noteActivation(NSRunningApplication *app) {
    if (!app || app.processIdentifier == getpid()) return;
    [g_recentApps removeObject:app];
    [g_recentApps insertObject:app atIndex:0];
    if (g_recentApps.count > 32) [g_recentApps removeLastObject];
}

void RingRecentAppsStart(void) {
    if (g_recentApps) return;
    g_recentApps = [NSMutableArray array];
    // Seed with the running apps in the window server's front-to-back order.
    NSArray *windows = CFBridgingRelease(CGWindowListCopyWindowInfo(
        kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
    NSMutableArray<NSNumber *> *pids = [NSMutableArray array];
    for (NSDictionary *window in windows) {
        if ([window[(id)kCGWindowLayer] integerValue] != 0) continue;
        NSNumber *pid = window[(id)kCGWindowOwnerPID];
        if (pid && ![pids containsObject:pid]) [pids addObject:pid];
    }
    for (NSNumber *pid in pids.reverseObjectEnumerator) {
        NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid.intValue];
        if (app.activationPolicy == NSApplicationActivationPolicyRegular) noteActivation(app);
    }
    noteActivation(NSWorkspace.sharedWorkspace.frontmostApplication);
    NSNotificationCenter *center = NSWorkspace.sharedWorkspace.notificationCenter;
    [center addObserverForName:NSWorkspaceDidActivateApplicationNotification object:nil
                         queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        noteActivation(note.userInfo[NSWorkspaceApplicationKey]);
    }];
    [center addObserverForName:NSWorkspaceDidTerminateApplicationNotification object:nil
                         queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        NSRunningApplication *app = note.userInfo[NSWorkspaceApplicationKey];
        if (app) [g_recentApps removeObject:app];
    }];
}

NSRunningApplication *RingPreviousApplication(void) {
    NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
    for (NSRunningApplication *app in g_recentApps) {
        if (app.isTerminated || app.processIdentifier == getpid()) continue;
        if ([app isEqual:front]) continue;
        if (app.activationPolicy != NSApplicationActivationPolicyRegular) continue;
        return app;
    }
    return nil;
}
