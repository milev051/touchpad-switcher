#import "ring_activation_check.h"

RingActivationOutcome ringActivationOutcome(RingActivationState s, NSString **reason) {
    NSString *why = nil;
    RingActivationOutcome outcome;
    if (!s.targetWindowExists) {
        // Closed after the pick (or by it): nothing left to compare.
        outcome = RingActivationUnverified; why = @"window_closed";
    } else if (s.isChromeTab && s.targetAppFront && s.chromeFrontIsTarget == 1 && s.chromeTabActive == 1) {
        outcome = RingActivationSucceeded;
    } else if (s.isChromeTab && s.chromeTabActive == 0) {
        outcome = RingActivationFailed; why = @"chrome_tab_not_active";
    } else if (s.isChromeTab && s.targetAppFront && s.chromeFrontIsTarget == 0) {
        outcome = RingActivationFailed; why = @"chrome_other_window_front";
    } else if (s.targetAppFront && s.frontWindow == s.targetWindow) {
        outcome = RingActivationSucceeded;
    } else if (!s.targetAppFront) {
        outcome = RingActivationFailed; why = @"other_app_front";
    } else if (s.frontWindow == kCGNullWindowID) {
        outcome = RingActivationUnverified; why = @"front_window_unknown";
    } else {
        outcome = RingActivationFailed; why = @"other_window_front";
    }
    if (reason) *reason = why;
    return outcome;
}

CGWindowID ringFrontWindowOfApp(pid_t pid) {
    NSArray *windows = CFBridgingRelease(CGWindowListCopyWindowInfo(
        kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
    for (NSDictionary *info in windows) {
        if ([info[(id)kCGWindowOwnerPID] intValue] != pid || [info[(id)kCGWindowLayer] intValue] != 0) continue;
        if (info[(id)kCGWindowAlpha] && [info[(id)kCGWindowAlpha] doubleValue] <= 0) continue;
        NSDictionary *bounds = info[(id)kCGWindowBounds];
        if ([bounds[@"Width"] doubleValue] < 100 || [bounds[@"Height"] doubleValue] < 60) continue;
        return [info[(id)kCGWindowNumber] unsignedIntValue];
    }
    return kCGNullWindowID;
}

BOOL ringWindowExists(CGWindowID windowID) {
    if (windowID == kCGNullWindowID) return NO;
    const void *ids[] = {(const void *)(uintptr_t)windowID};
    CFArrayRef idArray = CFArrayCreate(NULL, ids, 1, NULL);
    NSArray *info = idArray ? CFBridgingRelease(CGWindowListCreateDescriptionFromArray(idArray)) : nil;
    if (idArray) CFRelease(idArray);
    return info.count > 0;
}
