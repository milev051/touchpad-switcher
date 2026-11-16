// The list of open windows and tabs that becomes the cards, split out of
// touchpad_ring_test.m. collectOpenWindows() runs these steps in order:
//   1. the running regular apps and the full CGWindowList
//   2. per app: Chrome tabs from AppleScript, or AX windows and tabs
//   3. CG fallback for every window AX did not cover, through the filters
//   4. merging records of one window, then the card settings and sorting
#import "ring_windows.h"
#import "ring_spaces.h"
#include <float.h>

// Exact window-server ID of an AX window (used by AltTab and yabai). Bounds
// cannot identify windows when Stage Manager shrinks them into its strip.
extern AXError _AXUIElementGetWindow(AXUIElementRef element, CGWindowID *identifier);

BOOL g_assumeWindowTitlesForDiagnostics = NO;
BOOL g_ignoreAccessibilityForDiagnostics = NO;

static NSString *const kChromeBundleID = @"com.google.Chrome";
static NSString *const kFinderBundleID = @"com.apple.finder";

#pragma mark - AX and CG helpers

static BOOL axWindowBounds(AXUIElementRef window, CGRect *boundsOut) {
    CFTypeRef positionValue = NULL, sizeValue = NULL;
    CGPoint position = CGPointZero;
    CGSize size = CGSizeZero;
    BOOL hasPosition = AXUIElementCopyAttributeValue(window, kAXPositionAttribute, &positionValue) == kAXErrorSuccess &&
        positionValue && AXValueGetTypeID() == CFGetTypeID(positionValue) &&
        AXValueGetValue((AXValueRef)positionValue, kAXValueCGPointType, &position);
    BOOL hasSize = AXUIElementCopyAttributeValue(window, kAXSizeAttribute, &sizeValue) == kAXErrorSuccess &&
        sizeValue && AXValueGetTypeID() == CFGetTypeID(sizeValue) &&
        AXValueGetValue((AXValueRef)sizeValue, kAXValueCGSizeType, &size);
    if (positionValue) CFRelease(positionValue);
    if (sizeValue) CFRelease(sizeValue);
    if (hasPosition && hasSize && boundsOut) *boundsOut = CGRectMake(position.x, position.y, size.width, size.height);
    return hasPosition && hasSize;
}

static CGWindowID axWindowID(AXUIElementRef window) {
    CGWindowID windowID = kCGNullWindowID;
    if (!window || _AXUIElementGetWindow(window, &windowID) != kAXErrorSuccess) return kCGNullWindowID;
    return windowID;
}

// Window titles are shortened differently by the app and by the window server
// ("runs..." against "run…."), so a shared beginning also counts as a match.
static BOOL windowTitlesMatch(NSString *a, NSString *b) {
    if (!a.length || !b.length) return NO;
    if ([a localizedCaseInsensitiveContainsString:b] || [b localizedCaseInsensitiveContainsString:a]) return YES;
    NSCharacterSet *trim = [NSCharacterSet characterSetWithCharactersInString:@"….· "];
    NSString *left = [[a lowercaseString] stringByTrimmingCharactersInSet:trim];
    NSString *right = [[b lowercaseString] stringByTrimmingCharactersInSet:trim];
    NSString *common = [left commonPrefixWithString:right options:0];
    return common.length >= MIN((NSUInteger)16, MIN(left.length, right.length));
}

static CGWindowID matchingCGWindowID(pid_t pid, CGRect bounds, NSString *windowTitle,
                                     NSArray<NSDictionary *> *windowInfos, NSSet<NSNumber *> *usedIDs) {
    CGWindowID bestID = kCGNullWindowID;
    double bestScore = DBL_MAX;
    for (NSDictionary *info in windowInfos) {
        if ([info[(id)kCGWindowOwnerPID] intValue] != pid || [info[(id)kCGWindowLayer] intValue] != 0) continue;
        NSNumber *windowNumber = info[(id)kCGWindowNumber];
        if ([usedIDs containsObject:windowNumber]) continue;
        NSDictionary *candidate = info[(id)kCGWindowBounds];
        if (![candidate isKindOfClass:[NSDictionary class]]) continue;
        // Chrome keeps hidden helper surfaces (1x1, a 30 px strip, popups).
        // They are never the browser window.
        if ([candidate[@"Width"] doubleValue] < 100 || [candidate[@"Height"] doubleValue] < 60) continue;
        double geometry = fabs(bounds.origin.x - [candidate[@"X"] doubleValue]) +
            fabs(bounds.origin.y - [candidate[@"Y"] doubleValue]) +
            fabs(bounds.size.width - [candidate[@"Width"] doubleValue]) +
            fabs(bounds.size.height - [candidate[@"Height"] doubleValue]);
        double score = geometry;
        NSString *candidateTitle = info[(id)kCGWindowName];
        if (windowTitle.length) {
            if (windowTitlesMatch(candidateTitle, windowTitle)) {
                score -= 1000000.0;
            } else {
                // An untitled surface is no better than a window with another title.
                score += 10000.0;
            }
        }
        // Bounds can differ a lot (Stage Manager shrinks windows), so a window
        // that is actually on screen beats a hidden one. Two maximized windows
        // on different desktops share a frame; that penalty would always keep
        // the one in front and hand its id to the window behind it.
        if (![info[(id)kCGWindowIsOnscreen] boolValue] && geometry > 48.0) score += 5000.0;
        if (score < bestScore) {
            bestScore = score;
            bestID = windowNumber.unsignedIntValue;
        }
    }
    return bestID;
}

static CGWindowID matchingTabCGWindowID(pid_t pid, CGRect bounds, NSString *tabTitle,
                                        NSArray<NSDictionary *> *windowInfos, NSSet<NSNumber *> *usedIDs) {
    if (!tabTitle.length) return kCGNullWindowID;
    CGWindowID bestID = kCGNullWindowID;
    double bestScore = DBL_MAX;
    NSString *cleanTabTitle = visibleTabTitle(tabTitle);
    if (!cleanTabTitle.length) cleanTabTitle = tabTitle;
    for (NSDictionary *info in windowInfos) {
        if ([info[(id)kCGWindowOwnerPID] intValue] != pid || [info[(id)kCGWindowLayer] intValue] != 0) continue;
        NSNumber *windowNumber = info[(id)kCGWindowNumber];
        if ([usedIDs containsObject:windowNumber]) continue;
        NSDictionary *candidate = info[(id)kCGWindowBounds];
        if (![candidate isKindOfClass:[NSDictionary class]]) continue;
        NSString *candidateTitle = info[(id)kCGWindowName];
        if (!candidateTitle.length) continue;

        BOOL matches = [candidateTitle localizedCaseInsensitiveContainsString:cleanTabTitle] ||
                       [cleanTabTitle localizedCaseInsensitiveContainsString:candidateTitle] ||
                       [candidateTitle localizedCaseInsensitiveContainsString:tabTitle] ||
                       [tabTitle localizedCaseInsensitiveContainsString:candidateTitle];
        if (!matches) continue;

        double score = fabs(bounds.origin.x - [candidate[@"X"] doubleValue]) +
            fabs(bounds.origin.y - [candidate[@"Y"] doubleValue]) +
            fabs(bounds.size.width - [candidate[@"Width"] doubleValue]) +
            fabs(bounds.size.height - [candidate[@"Height"] doubleValue]);

        if ([candidateTitle localizedCaseInsensitiveCompare:cleanTabTitle] == NSOrderedSame ||
            [candidateTitle localizedCaseInsensitiveCompare:tabTitle] == NSOrderedSame) {
            score -= 1000000.0;
        }

        if (score < bestScore) {
            bestScore = score;
            bestID = windowNumber.unsignedIntValue;
        }
    }
    return bestID;
}

// Finder window id -> folder shown in it ("~/..."), so Finder cards can be
// named and sorted by folder.
static NSDictionary<NSNumber *, NSString *> *fetchFinderPaths(void) {
    static NSAppleScript *s_finderScript = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSString *src = @"tell application \"Finder\"\n"
                         "  set out to \"\"\n"
                         "  repeat with i from 1 to count of windows\n"
                         "    try\n"
                         "      set wid to id of window i\n"
                         "      set u to URL of target of window i\n"
                         "      set out to out & wid & \"|\" & u & linefeed\n"
                         "    end try\n"
                         "  end repeat\n"
                         "  return out\n"
                         "end tell";
        s_finderScript = [[NSAppleScript alloc] initWithSource:src];
        [s_finderScript compileAndReturnError:nil];
    });
    if (!s_finderScript) return @{};
    NSDictionary *error = nil;
    NSAppleEventDescriptor *desc = nil;
    @synchronized (s_finderScript) {
        desc = [s_finderScript executeAndReturnError:&error];
    }
    if (error || !desc.stringValue) return @{};
    NSMutableDictionary<NSNumber *, NSString *> *map = [NSMutableDictionary dictionary];
    NSString *raw = desc.stringValue;
    NSString *homeDir = NSHomeDirectory();
    for (NSString *line in [raw componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSArray<NSString *> *parts = [line componentsSeparatedByString:@"|"];
        if (parts.count == 2) {
            unsigned int wid = (unsigned int)parts[0].integerValue;
            NSString *urlStr = [parts[1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            NSURL *url = [NSURL URLWithString:urlStr];
            if (url.path.length > 0) {
                NSString *path = url.path;
                if ([path hasPrefix:homeDir]) {
                    path = [@"~" stringByAppendingString:[path substringFromIndex:homeDir.length]];
                }
                // Strip trailing slash if present (except root)
                if (path.length > 1 && [path hasSuffix:@"/"]) {
                    path = [path substringToIndex:path.length - 1];
                }
                map[@(wid)] = path;
            }
        }
    }
    return map;
}

static CGRect cgWindowBounds(NSDictionary *boundsDict) {
    return CGRectMake([boundsDict[@"X"] doubleValue], [boundsDict[@"Y"] doubleValue],
                      [boundsDict[@"Width"] doubleValue], [boundsDict[@"Height"] doubleValue]);
}

static BOOL isNormalLayerWindowOf(NSDictionary *info, pid_t pid) {
    return [info[(id)kCGWindowOwnerPID] intValue] == pid && [info[(id)kCGWindowLayer] integerValue] == 0;
}

static NSImage *appIcon(NSRunningApplication *app) {
    return app.icon ?: [NSImage imageNamed:NSImageNameApplicationIcon];
}

#pragma mark - Scan state

// Everything one scan learns, shared by the steps below.
@interface RingWindowScan : NSObject
@property(nonatomic, strong) NSDictionary<NSNumber *, NSRunningApplication *> *appsByPID;
@property(nonatomic, strong) NSDictionary<NSNumber *, NSString *> *finderPaths;
// The complete CG list, front to back.
@property(nonatomic, strong) NSArray<NSDictionary *> *windowInfos;
@property(nonatomic, strong) NSDictionary<NSNumber *, NSString *> *cgTitlesByWindowID;
// Apps that have a real titled window. Their untitled hidden windows are
// helpers (WhatsApp and Terminal keep a 500x500 one), not extra cards.
@property(nonatomic, strong) NSSet<NSNumber *> *pidsWithTitledWindow;
@property(nonatomic, strong) NSSet<NSNumber *> *onScreenWindowIDs;
@property(nonatomic, strong) NSMutableArray<RingEntry *> *entries;
// Window presence comes from the complete CG list. AX is used to enrich
// windows with tab information, not to decide whether an app was handled.
// CG windows already represented by a card (or deliberately left out).
@property(nonatomic, strong) NSMutableSet<NSNumber *> *handledTabWindowIDs;
// A running process can retain CG helper surfaces after its last window
// closes. A successful empty inventory must suppress those fallback cards.
@property(nonatomic, strong) NSMutableSet<NSNumber *> *pidsWithoutOpenWindows;
// Every window id AX reported, and the apps whose AX list covered all of
// their windows (each one had an id). For those apps an off-screen CG
// window on the visible desktop that AX does not know is ordered out
// (Zoom keeps several) and cannot be raised, so it is not a card.
@property(nonatomic, strong) NSMutableSet<NSNumber *> *axListedWindowIDs;
@property(nonatomic, strong) NSMutableSet<NSNumber *> *pidsWithCompleteAXList;
// Read once, only when a window needs it.
@property(nonatomic, strong) NSSet<NSNumber *> *activeSpaces;
@end

@implementation RingWindowScan
@end

#pragma mark - 1. Apps and the CG list

static NSDictionary<NSNumber *, NSRunningApplication *> *switchableAppsByPID(void) {
    NSMutableDictionary<NSNumber *, NSRunningApplication *> *appsByPID = [NSMutableDictionary dictionary];
    for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
        // Our own settings window makes this app regular while it is open; it
        // is never a card, and raising it from the activation queue crashed
        // AppKit (window ordering is main-thread only).
        if (app.activationPolicy == NSApplicationActivationPolicyRegular && !app.isTerminated &&
            app.processIdentifier != getpid() &&
            ![app.bundleIdentifier isEqualToString:@"com.milev.touchpad-layout-preview"]) {
            appsByPID[@(app.processIdentifier)] = app;
        }
    }
    return appsByPID;
}

static NSDictionary<NSNumber *, NSString *> *finderPathsIfRunning(NSDictionary<NSNumber *, NSRunningApplication *> *appsByPID) {
    BOOL finderRunning = NO;
    for (NSRunningApplication *a in appsByPID.allValues) {
        if ([a.bundleIdentifier isEqualToString:kFinderBundleID]) {
            finderRunning = YES;
            break;
        }
    }
    return finderRunning ? fetchFinderPaths() : @{};
}

// Diagnostics: give untitled CG windows a placeholder title, as if the app
// had Screen Recording permission.
static NSArray<NSDictionary *> *windowInfosWithAssumedTitles(NSArray<NSDictionary *> *windowInfos) {
    NSMutableArray<NSDictionary *> *titled = [NSMutableArray arrayWithCapacity:windowInfos.count];
    for (NSDictionary *info in windowInfos) {
        NSString *name = info[(id)kCGWindowName];
        if ([name isKindOfClass:[NSString class]] && name.length) { [titled addObject:info]; continue; }
        NSMutableDictionary *copy = [info mutableCopy];
        copy[(id)kCGWindowName] = [NSString stringWithFormat:@"window %@", info[(id)kCGWindowNumber]];
        [titled addObject:copy];
    }
    return titled;
}

static NSArray<NSDictionary *> *currentWindowInfos(void) {
    CFArrayRef windows = CGWindowListCopyWindowInfo(kCGWindowListOptionAll | kCGWindowListExcludeDesktopElements,
                                                     kCGNullWindowID);
    NSArray<NSDictionary *> *windowInfos = windows ? CFBridgingRelease(windows) : @[];
    if (g_assumeWindowTitlesForDiagnostics) windowInfos = windowInfosWithAssumedTitles(windowInfos);
    return windowInfos;
}

static NSDictionary<NSNumber *, NSString *> *cgTitlesByWindowID(NSArray<NSDictionary *> *windowInfos) {
    NSMutableDictionary<NSNumber *, NSString *> *titles = [NSMutableDictionary dictionary];
    for (NSDictionary *windowInfo in windowInfos) {
        NSNumber *windowID = windowInfo[(id)kCGWindowNumber];
        if (!windowID) continue;
        NSString *cgTitle = windowInfo[(id)kCGWindowName];
        titles[windowID] = [cgTitle isKindOfClass:[NSString class]] ? cgTitle : @"";
    }
    return titles;
}

static NSSet<NSNumber *> *pidsWithTitledWindow(NSArray<NSDictionary *> *windowInfos) {
    NSMutableSet<NSNumber *> *pids = [NSMutableSet set];
    for (NSDictionary *info in windowInfos) {
        if ([info[(id)kCGWindowLayer] intValue] != 0) continue;
        NSString *name = info[(id)kCGWindowName];
        if ([name isKindOfClass:[NSString class]] && name.length && info[(id)kCGWindowOwnerPID]) {
            [pids addObject:info[(id)kCGWindowOwnerPID]];
        }
    }
    return pids;
}

static NSSet<NSNumber *> *onScreenWindowIDs(NSArray<NSDictionary *> *windowInfos) {
    NSMutableSet<NSNumber *> *ids = [NSMutableSet set];
    for (NSDictionary *info in windowInfos) {
        if ([info[(id)kCGWindowIsOnscreen] boolValue] && info[(id)kCGWindowNumber]) {
            [ids addObject:info[(id)kCGWindowNumber]];
        }
    }
    return ids;
}

static RingWindowScan *startWindowScan(void) {
    RingWindowScan *scan = [RingWindowScan new];
    scan.appsByPID = switchableAppsByPID();
    scan.finderPaths = finderPathsIfRunning(scan.appsByPID);
    scan.windowInfos = currentWindowInfos();
    scan.cgTitlesByWindowID = cgTitlesByWindowID(scan.windowInfos);
    scan.pidsWithTitledWindow = pidsWithTitledWindow(scan.windowInfos);
    scan.onScreenWindowIDs = onScreenWindowIDs(scan.windowInfos);
    scan.entries = [NSMutableArray array];
    scan.handledTabWindowIDs = [NSMutableSet set];
    scan.pidsWithoutOpenWindows = [NSMutableSet set];
    scan.axListedWindowIDs = [NSMutableSet set];
    scan.pidsWithCompleteAXList = [NSMutableSet set];
    return scan;
}

#pragma mark - 2a. Chrome tabs (AppleScript)

// Every normal-layer CG record of the app counts as represented, so Chrome's
// extra compositor/Surface records never become cards of their own.
static void markAppWindowsHandled(RingWindowScan *scan, pid_t pid) {
    for (NSDictionary *info in scan.windowInfos) {
        if (isNormalLayerWindowOf(info, pid)) {
            NSNumber *windowID = info[(id)kCGWindowNumber];
            if (windowID) [scan.handledTabWindowIDs addObject:windowID];
        }
    }
}

// Chrome's AX window title holds the active tab title, and the AX window
// knows its exact ID. Needs Accessibility; without it the list stays empty
// and matching falls back to CG data.
static NSArray<NSDictionary *> *chromeAXWindowTitles(pid_t pid) {
    NSMutableArray<NSDictionary *> *chromeAXWindows = [NSMutableArray array];
    AXUIElementRef chromeElement = AXUIElementCreateApplication(pid);
    if (chromeElement) {
        AXUIElementSetMessagingTimeout(chromeElement, 0.3f);
        CFTypeRef axWindowsValue = NULL;
        if (AXUIElementCopyAttributeValue(chromeElement, kAXWindowsAttribute, &axWindowsValue) == kAXErrorSuccess &&
            axWindowsValue && CFGetTypeID(axWindowsValue) == CFArrayGetTypeID()) {
            for (id axWindow in (__bridge NSArray *)axWindowsValue) {
                CGWindowID axID = axWindowID((__bridge AXUIElementRef)axWindow);
                NSString *axTitle = axStringAttribute((__bridge AXUIElementRef)axWindow, kAXTitleAttribute);
                if (axID != kCGNullWindowID && axTitle.length) {
                    [chromeAXWindows addObject:@{@"id": @(axID), @"title": axTitle}];
                }
            }
        }
        if (axWindowsValue) CFRelease(axWindowsValue);
        CFRelease(chromeElement);
    }
    return chromeAXWindows;
}

static RingEntry *chromeTabEntry(NSRunningApplication *app, NSDictionary *tabInfo, NSString *windowTitle,
                                 CGWindowID windowID, CGRect bounds) {
    RingEntry *entry = [RingEntry new];
    entry.application = app;
    entry.windowTitle = windowTitle.length ? windowTitle : (app.localizedName ?: @"Google Chrome");
    entry.tabAXTitle = tabInfo[@"title"];
    entry.tabTitle = visibleTabTitle(entry.tabAXTitle);
    entry.tabURL = tabInfo[@"URL"];
    entry.isTab = YES;
    entry.tabIndex = [tabInfo[@"tabIndex"] unsignedIntegerValue] - 1;
    entry.chromeWindowID = tabInfo[@"windowID"];
    entry.chromeTabID = tabInfo[@"tabID"];
    entry.isSelectedTab = [tabInfo[@"tabIndex"] integerValue] == [tabInfo[@"activeIndex"] integerValue];
    entry.icon = appIcon(app);
    entry.windowID = windowID;
    entry.windowBounds = bounds;
    return entry;
}

// One card per AppleScript tab row. Each Chrome window gets one CG window id:
// the AX window with a matching title, else the closest CG window.
static void addChromeTabEntries(RingWindowScan *scan, NSRunningApplication *app, NSArray<NSDictionary *> *chromeTabs,
                                NSMutableSet<NSNumber *> *matchedWindowIDs) {
    // AppleScript is authoritative for Chrome's browser windows and tabs.
    // Mark Chrome's on-screen window records as represented so an imperfect
    // title/bounds match cannot append a duplicate card.
    markAppWindowsHandled(scan, app.processIdentifier);
    NSMutableDictionary<NSNumber *, NSNumber *> *chromeWindowIDs = [NSMutableDictionary dictionary];
    NSArray<NSDictionary *> *chromeAXWindows = chromeAXWindowTitles(app.processIdentifier);
    for (NSDictionary *tabInfo in chromeTabs) {
        CGRect bounds = NSRectToCGRect([tabInfo[@"bounds"] rectValue]);
        NSString *windowTitle = tabInfo[@"windowTitle"] ?: @"";
        NSNumber *windowIndex = tabInfo[@"windowIndex"];
        NSNumber *mappedWindowID = chromeWindowIDs[windowIndex];
        CGWindowID windowID = mappedWindowID ? mappedWindowID.unsignedIntValue : kCGNullWindowID;
        if (!mappedWindowID) {
            for (NSDictionary *axWindow in chromeAXWindows) {
                if ([matchedWindowIDs containsObject:axWindow[@"id"]]) continue;
                if (!windowTitlesMatch(axWindow[@"title"], windowTitle)) continue;
                windowID = [axWindow[@"id"] unsignedIntValue];
                break;
            }
            if (windowID == kCGNullWindowID) {
                windowID = matchingCGWindowID(app.processIdentifier, bounds, windowTitle,
                                              scan.windowInfos, matchedWindowIDs);
            }
        }
        if (!mappedWindowID) chromeWindowIDs[windowIndex] = @(windowID);
        if (windowID != kCGNullWindowID && !mappedWindowID) {
            [matchedWindowIDs addObject:@(windowID)];
            [scan.handledTabWindowIDs addObject:@(windowID)];
        }
        [scan.entries addObject:chromeTabEntry(app, tabInfo, windowTitle, windowID, bounds)];
    }
    static NSUInteger s_lastChromeTabLogCount = NSUIntegerMax;
    if (chromeTabs.count != s_lastChromeTabLogCount) {
        s_lastChromeTabLogCount = chromeTabs.count;
        NSLog(@"[Chrome tabs] AppleScript listed %lu tabs", (unsigned long)chromeTabs.count);
    }
}

static BOOL appHasNormalLayerWindow(RingWindowScan *scan, pid_t pid) {
    for (NSDictionary *info in scan.windowInfos) {
        if (isNormalLayerWindowOf(info, pid)) return YES;
    }
    return NO;
}

// YES when Chrome is fully handled here (cards added, or known to have no
// windows). NO when AppleScript gave no answer and AX should try instead.
static BOOL handledChromeApp(RingWindowScan *scan, NSRunningApplication *app,
                             NSMutableSet<NSNumber *> *matchedWindowIDs) {
    // No normal-layer surface: Chrome runs without a browser window.
    if (!appHasNormalLayerWindow(scan, app.processIdentifier)) return YES;
    NSArray<NSDictionary *> *chromeTabs = fetchChromeTabRows(app.processIdentifier);
    if (chromeTabs && chromeTabs.count == 0) {
        [scan.pidsWithoutOpenWindows addObject:@(app.processIdentifier)];
        return YES;
    }
    if (!chromeTabs.count) return NO;
    addChromeTabEntries(scan, app, chromeTabs, matchedWindowIDs);
    return YES;
}

#pragma mark - 2b. AX windows and tabs of one app

// Toolbars and panels (Zoom's interpreter bar) are not cards. Standard
// windows and dialogs are; a window without a subrole counts as a window.
static BOOL isPanelSubrole(NSString *subrole) {
    return subrole && ![subrole isEqualToString:@"AXStandardWindow"] && ![subrole isEqualToString:@"AXDialog"];
}

// AX reports windows as small as a tooltip; those are never switch targets.
static BOOL isTooSmallForCard(CGFloat width, CGFloat height) {
    return width < 100 || height < 60;
}

static void applyFinderPath(RingWindowScan *scan, RingEntry *entry, CGWindowID fallbackWindowID) {
    if (entry.windowID != kCGNullWindowID && scan.finderPaths[@(entry.windowID)]) {
        entry.folderPath = scan.finderPaths[@(entry.windowID)];
    } else if (fallbackWindowID != kCGNullWindowID && scan.finderPaths[@(fallbackWindowID)]) {
        entry.folderPath = scan.finderPaths[@(fallbackWindowID)];
    }
}

static void addAXWindowEntry(RingWindowScan *scan, NSRunningApplication *app, AXUIElementRef axWindow,
                             NSString *windowTitle, CGWindowID windowID, CGRect bounds, BOOL isFinder) {
    // Keep CGWindowList as the authority for window existence.
    // AX-only/stale windows are recovered by the CG fallback.
    if (windowID == kCGNullWindowID) return;
    RingEntry *entry = [RingEntry new];
    entry.application = app;
    entry.windowTitle = windowTitle.length > 0 ? windowTitle : (app.localizedName ?: @"Untitled");
    entry.tabTitle = @"";
    entry.isTab = NO;
    entry.accessibilityWindowObject = CFBridgingRelease(CFRetain(axWindow));
    entry.icon = appIcon(app);
    entry.windowID = windowID;
    entry.windowBounds = bounds;
    if (isFinder) applyFinderPath(scan, entry, kCGNullWindowID);
    [scan.entries addObject:entry];
}

// One card per AX tab button. A tab that is not on screen may have its own
// CG window (Finder and Terminal keep one per tab); otherwise it shares the
// window's id.
static void addAXTabEntries(RingWindowScan *scan, NSRunningApplication *app, AXUIElementRef axWindow,
                            NSArray<NSDictionary *> *tabs, NSString *windowTitle, CGWindowID windowID,
                            CGRect bounds, BOOL isFinder, NSMutableSet<NSNumber *> *matchedWindowIDs) {
    BOOL anySelected = NO;
    for (NSDictionary *tab in tabs) {
        if ([tab[@"selected"] boolValue]) { anySelected = YES; break; }
    }
    for (NSUInteger tabIndex = 0; tabIndex < tabs.count; tabIndex++) {
        NSDictionary *tab = tabs[tabIndex];
        RingEntry *entry = [RingEntry new];
        entry.application = app;
        entry.windowTitle = windowTitle;
        entry.tabAXTitle = tab[@"title"];
        entry.tabTitle = visibleTabTitle(entry.tabAXTitle);
        entry.isTab = YES;
        entry.isSelectedTab = anySelected ? [tab[@"selected"] boolValue] : (tabIndex == 0);
        entry.tabIndex = tabIndex;
        entry.accessibilityWindowObject = CFBridgingRelease(CFRetain(axWindow));
        entry.accessibilityTabObject = tab[@"element"];
        entry.icon = appIcon(app);

        CGWindowID specificTabWindowID = kCGNullWindowID;
        if (!entry.isSelectedTab || windowID == kCGNullWindowID) {
            specificTabWindowID = matchingTabCGWindowID(app.processIdentifier, bounds,
                                                        entry.tabAXTitle, scan.windowInfos, matchedWindowIDs);
        }
        if (specificTabWindowID != kCGNullWindowID) {
            entry.windowID = specificTabWindowID;
            [matchedWindowIDs addObject:@(specificTabWindowID)];
            [scan.handledTabWindowIDs addObject:@(specificTabWindowID)];
        } else {
            entry.windowID = windowID;
        }
        if (entry.windowID == kCGNullWindowID) continue;
        entry.windowBounds = bounds;
        if (isFinder) applyFinderPath(scan, entry, windowID);
        [scan.entries addObject:entry];
    }
}

// Cards for one AX user window: one per tab, or one for the window.
static void addAXUserWindow(RingWindowScan *scan, NSRunningApplication *app, AXUIElementRef axWindow,
                            BOOL isFinder, NSMutableSet<NSNumber *> *matchedWindowIDs) {
    NSMutableArray<NSDictionary *> *tabs = [NSMutableArray array];
    collectTabButtons(axWindow, tabs, 0);
    if (tabs.count && [app.bundleIdentifier isEqualToString:kChromeBundleID]) {
        // Chrome can publish extra compositor/Surface records through
        // CGWindowList. Once AX has supplied this browser window's tabs, do
        // not append those surfaces as separate windows.
        markAppWindowsHandled(scan, app.processIdentifier);
    }
    CGRect bounds = CGRectZero;
    axWindowBounds(axWindow, &bounds);
    if (isTooSmallForCard(bounds.size.width, bounds.size.height)) return;
    NSString *windowTitle = axStringAttribute(axWindow, kAXTitleAttribute) ?: @"";
    CGWindowID windowID = axWindowID(axWindow);
    if (windowID == kCGNullWindowID || [matchedWindowIDs containsObject:@(windowID)]) {
        windowID = matchingCGWindowID(app.processIdentifier, bounds, windowTitle,
                                      scan.windowInfos, matchedWindowIDs);
    }
    if (windowID != kCGNullWindowID) {
        [matchedWindowIDs addObject:@(windowID)];
        [scan.handledTabWindowIDs addObject:@(windowID)];
    }
    if (!tabs.count) {
        addAXWindowEntry(scan, app, axWindow, windowTitle, windowID, bounds, isFinder);
    } else {
        addAXTabEntries(scan, app, axWindow, tabs, windowTitle, windowID, bounds, isFinder, matchedWindowIDs);
    }
}

static void addAXEntriesForApp(RingWindowScan *scan, NSRunningApplication *app,
                               NSMutableSet<NSNumber *> *matchedWindowIDs) {
    BOOL isFinder = [app.bundleIdentifier isEqualToString:kFinderBundleID];
    AXUIElementRef appElement = AXUIElementCreateApplication(app.processIdentifier);
    if (!appElement) return;
    CFTypeRef windowsValue = NULL;
    if (AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute, &windowsValue) == kAXErrorSuccess &&
        windowsValue && CFGetTypeID(windowsValue) == CFArrayGetTypeID()) {
        CFArrayRef axWindows = (CFArrayRef)windowsValue;
        BOOL hasUserWindow = NO;
        BOOL everyAXWindowHasID = YES;
        for (CFIndex wi = 0; wi < CFArrayGetCount(axWindows); wi++) {
            AXUIElementRef axWindow = (AXUIElementRef)CFArrayGetValueAtIndex(axWindows, wi);
            CGWindowID listedID = axWindowID(axWindow);
            if (listedID != kCGNullWindowID) [scan.axListedWindowIDs addObject:@(listedID)];
            else everyAXWindowHasID = NO;
            if (isPanelSubrole(axStringAttribute(axWindow, kAXSubroleAttribute))) {
                // Keep the CG fallback from adding the panel back.
                if (listedID != kCGNullWindowID) [scan.handledTabWindowIDs addObject:@(listedID)];
                continue;
            }
            hasUserWindow = YES;
            addAXUserWindow(scan, app, axWindow, isFinder, matchedWindowIDs);
        }
        if (!hasUserWindow) [scan.pidsWithoutOpenWindows addObject:@(app.processIdentifier)];
        if (everyAXWindowHasID) [scan.pidsWithCompleteAXList addObject:@(app.processIdentifier)];
    }
    if (windowsValue) CFRelease(windowsValue);
    CFRelease(appElement);
}

static void addEntriesFromApps(RingWindowScan *scan) {
    for (NSRunningApplication *app in scan.appsByPID.allValues) {
        // CG window ids already given to a card of this app.
        NSMutableSet<NSNumber *> *matchedWindowIDs = [NSMutableSet set];
        if ([app.bundleIdentifier isEqualToString:kChromeBundleID] &&
            handledChromeApp(scan, app, matchedWindowIDs)) continue;
        if (g_ignoreAccessibilityForDiagnostics) continue;
        addAXEntriesForApp(scan, app, matchedWindowIDs);
    }
}

static void assignSpaceIDs(NSArray<RingEntry *> *entries) {
    for (RingEntry *entry in entries) {
        if (entry.windowID != kCGNullWindowID && entry.spaceID == 0) {
            entry.spaceID = spaceIDForWindow(entry.windowID);
        }
    }
}

#pragma mark - 3. CG fallback and its filters

// A wide, short strip is a floating toolbar (Zoom's interpreter bar, 619x64),
// not a window to switch to. AX filters these by subrole, but the app often
// runs without Accessibility.
static BOOL isToolbarStrip(CGFloat width, CGFloat height) {
    return height < 100 && width >= 4 * height;
}

// An untitled hidden window of an app that also has a titled one is a helper.
// Stage Manager shrinks the main window, so the "inside the window" rule
// below no longer catches these.
static BOOL isHiddenHelperOfTitledApp(RingWindowScan *scan, NSDictionary *info, NSString *title, NSNumber *pid) {
    return !title.length && ![info[(id)kCGWindowIsOnscreen] boolValue] && [scan.pidsWithTitledWindow containsObject:pid];
}

// An untitled surface lying fully inside a larger window of the same app is
// part of that window (a sheet, a web view layer), not a window of its own.
static BOOL isUntitledSurfaceInsideWindow(RingWindowScan *scan, NSNumber *pid, NSNumber *winNum, CGRect windowBounds) {
    for (NSDictionary *containerInfo in scan.windowInfos) {
        if ([containerInfo[(id)kCGWindowOwnerPID] intValue] != pid.intValue ||
            [containerInfo[(id)kCGWindowLayer] intValue] != 0) {
            continue;
        }
        NSNumber *containerID = containerInfo[(id)kCGWindowNumber];
        if (containerID.unsignedIntValue == winNum.unsignedIntValue) continue;
        NSDictionary *containerBoundsDict = containerInfo[(id)kCGWindowBounds];
        if (![containerBoundsDict isKindOfClass:[NSDictionary class]]) continue;
        CGRect containerBounds = cgWindowBounds(containerBoundsDict);
        BOOL fullyContained = CGRectGetMinX(windowBounds) >= CGRectGetMinX(containerBounds) &&
            CGRectGetMinY(windowBounds) >= CGRectGetMinY(containerBounds) &&
            CGRectGetMaxX(windowBounds) <= CGRectGetMaxX(containerBounds) &&
            CGRectGetMaxY(windowBounds) <= CGRectGetMaxY(containerBounds);
        BOOL containerIsLarger = CGRectGetWidth(containerBounds) > CGRectGetWidth(windowBounds) ||
            CGRectGetHeight(containerBounds) > CGRectGetHeight(windowBounds);
        if (fullyContained && containerIsLarger) return YES;
    }
    return NO;
}

// An off-screen window on the visible desktop that AX does not know, of an
// app whose AX list is complete, is ordered out (Zoom keeps several) and
// cannot be raised. Windows on another desktop stay: AX does not list them.
static BOOL isOrderedOutOnCurrentSpace(RingWindowScan *scan, NSRunningApplication *app, NSNumber *pid,
                                       NSNumber *winNum, BOOL onScreen, uint64_t candidateSpaceID) {
    if (onScreen || app.hidden || !copySpacesForWindows() || ![scan.pidsWithCompleteAXList containsObject:pid] ||
        [scan.axListedWindowIDs containsObject:winNum]) {
        return NO;
    }
    if (!scan.activeSpaces) scan.activeSpaces = activeSpaceIDs();
    return candidateSpaceID == 0 || [scan.activeSpaces containsObject:@(candidateSpaceID)];
}

// A second surface of an already listed window: no title and mostly inside
// it, or the same title in practically the same frame. Affinity adds one when
// a document opens; without this check it became a duplicate card. Callers
// compare only windows that are both visible or both hidden, so two maximized
// windows with one title in different Spaces stay two cards.
static BOOL isTwinSurface(CGRect bounds, NSString *title, RingEntry *listed, uint64_t candidateSpaceID) {
    if (candidateSpaceID && listed.spaceID && candidateSpaceID != listed.spaceID) return NO;
    CGRect overlap = CGRectIntersection(bounds, listed.windowBounds);
    if (CGRectIsNull(overlap) || bounds.size.width <= 0 || bounds.size.height <= 0) return NO;
    if (!title.length) {
        return overlap.size.width * overlap.size.height >= bounds.size.width * bounds.size.height * 0.85;
    }
    BOOL sameFrame = fabs(bounds.origin.x - listed.windowBounds.origin.x) <= 12 &&
                     fabs(bounds.origin.y - listed.windowBounds.origin.y) <= 12 &&
                     fabs(bounds.size.width - listed.windowBounds.size.width) <= 12 &&
                     fabs(bounds.size.height - listed.windowBounds.size.height) <= 12;
    return sameFrame && [listed.windowTitle isEqualToString:title];
}

// The window list is front to back, so the first of two twins stays.
static BOOL isTwinOfListedWindow(RingWindowScan *scan, NSNumber *pid, CGRect windowBounds, NSString *title,
                                 BOOL onScreen, uint64_t candidateSpaceID) {
    for (RingEntry *listed in scan.entries) {
        if (listed.application.processIdentifier != pid.intValue || listed.isTab) continue;
        if ([scan.onScreenWindowIDs containsObject:@(listed.windowID)] != onScreen) continue;
        if (isTwinSurface(windowBounds, title, listed, candidateSpaceID)) return YES;
    }
    return NO;
}

static RingEntry *cgWindowEntry(RingWindowScan *scan, NSRunningApplication *app, NSDictionary *info,
                                NSString *title, CGRect windowBounds, uint64_t spaceID) {
    RingEntry *entry = [RingEntry new];
    entry.application = app;
    entry.windowTitle = title.length ? title : (app.localizedName ?: @"Window");
    entry.tabTitle = @"";
    entry.icon = appIcon(app);
    entry.windowID = [info[(id)kCGWindowNumber] unsignedIntValue];
    entry.spaceID = spaceID;
    entry.windowBounds = windowBounds;
    if ([app.bundleIdentifier isEqualToString:kFinderBundleID] && entry.windowID != kCGNullWindowID &&
        scan.finderPaths[@(entry.windowID)]) {
        entry.folderPath = scan.finderPaths[@(entry.windowID)];
    }
    return entry;
}

// Cards for normal-layer CG windows no app step covered. This is the only
// source for apps without Accessibility, so each filter below stands in for
// what AX would have told.
static void addCGFallbackEntries(RingWindowScan *scan) {
    for (NSDictionary *info in scan.windowInfos) {
        NSNumber *layer = info[(id)kCGWindowLayer];
        NSNumber *pid = info[(id)kCGWindowOwnerPID];
        if (layer.integerValue != 0 || !pid) continue;
        NSRunningApplication *app = scan.appsByPID[pid];
        if (!app) continue;
        if ([scan.pidsWithoutOpenWindows containsObject:pid]) continue;
        NSNumber *winNum = info[(id)kCGWindowNumber];
        if (winNum && [scan.handledTabWindowIDs containsObject:winNum]) continue;

        NSString *title = info[(id)kCGWindowName];
        NSDictionary *bounds = info[(id)kCGWindowBounds];
        if (![bounds isKindOfClass:[NSDictionary class]]) continue;
        CGRect windowBounds = cgWindowBounds(bounds);
        CGFloat width = [bounds[@"Width"] doubleValue];
        CGFloat height = [bounds[@"Height"] doubleValue];
        if (isTooSmallForCard(width, height)) continue;
        if (isToolbarStrip(width, height)) continue;
        if (isHiddenHelperOfTitledApp(scan, info, title, pid)) continue;
        if (!title.length && isUntitledSurfaceInsideWindow(scan, pid, winNum, windowBounds)) continue;

        BOOL onScreen = [info[(id)kCGWindowIsOnscreen] boolValue];
        uint64_t candidateSpaceID = spaceIDForWindow([info[(id)kCGWindowNumber] unsignedIntValue]);
        if (isOrderedOutOnCurrentSpace(scan, app, pid, winNum, onScreen, candidateSpaceID)) continue;
        if (isTwinOfListedWindow(scan, pid, windowBounds, title, onScreen, candidateSpaceID)) continue;
        [scan.entries addObject:cgWindowEntry(scan, app, info, title, windowBounds, candidateSpaceID)];
    }
}

#pragma mark - 4. Merging and card settings

// Two records of one window: the same CG id, or the same frame of one app
// without two different window titles. Distinct tabs in one browser window
// share a CG window ID and bounds, so they stay apart when their tab ids or
// indices differ.
static BOOL isDuplicateEntry(RingEntry *existing, RingEntry *candidate,
                             NSDictionary<NSNumber *, NSString *> *cgTitles) {
    BOOL sameProcess = existing.application && candidate.application &&
        existing.application.processIdentifier == candidate.application.processIdentifier;
    BOOL sameWindowID = existing.windowID != kCGNullWindowID &&
        existing.windowID == candidate.windowID;
    // Two maximized windows on different desktops share a frame and
    // often a title. They are not two records of one window.
    BOOL differentSpaces = existing.spaceID && candidate.spaceID &&
        existing.spaceID != candidate.spaceID;
    if (differentSpaces) return NO;
    BOOL hasBounds = existing.windowBounds.size.width > 0 && existing.windowBounds.size.height > 0 &&
        candidate.windowBounds.size.width > 0 && candidate.windowBounds.size.height > 0;
    BOOL sameBounds = sameProcess && hasBounds &&
        fabs(existing.windowBounds.origin.x - candidate.windowBounds.origin.x) <= 4.0 &&
        fabs(existing.windowBounds.origin.y - candidate.windowBounds.origin.y) <= 4.0 &&
        fabs(existing.windowBounds.size.width - candidate.windowBounds.size.width) <= 4.0 &&
        fabs(existing.windowBounds.size.height - candidate.windowBounds.size.height) <= 4.0;
    NSString *existingCGTitle = cgTitles[@(existing.windowID)] ?: existing.windowTitle;
    NSString *candidateCGTitle = cgTitles[@(candidate.windowID)] ?: candidate.windowTitle;
    BOOL differentNamedWindows = existingCGTitle.length > 0 && candidateCGTitle.length > 0 &&
        [existingCGTitle localizedCaseInsensitiveCompare:candidateCGTitle] != NSOrderedSame;
    if (!sameWindowID && (!sameBounds || differentNamedWindows)) return NO;

    BOOL separateTabs = sameProcess && existing.isTab && candidate.isTab &&
        ((existing.chromeTabID.length && candidate.chromeTabID.length &&
          ![existing.chromeTabID isEqualToString:candidate.chromeTabID]) ||
         existing.tabIndex != candidate.tabIndex);
    return !separateTabs;
}

// The kept record takes whatever the dropped one knew and it did not.
static void fillMissingFields(RingEntry *winner, RingEntry *discarded) {
    if (!winner.accessibilityWindowObject) winner.accessibilityWindowObject = discarded.accessibilityWindowObject;
    if (!winner.accessibilityTabObject) winner.accessibilityTabObject = discarded.accessibilityTabObject;
    if (!winner.thumbnailData) winner.thumbnailData = discarded.thumbnailData;
    if (!winner.thumbnail) winner.thumbnail = discarded.thumbnail;
    if (!winner.folderPath.length) winner.folderPath = discarded.folderPath;
    if (!winner.windowTitle.length) winner.windowTitle = discarded.windowTitle;
    if (!winner.tabTitle.length) winner.tabTitle = discarded.tabTitle;
    if (!winner.tabAXTitle.length) winner.tabAXTitle = discarded.tabAXTitle;
    if (!winner.tabURL.length) winner.tabURL = discarded.tabURL;
    if (!winner.spaceID) winner.spaceID = discarded.spaceID;
    if (!winner.chromeWindowID.length) winner.chromeWindowID = discarded.chromeWindowID;
    if (!winner.chromeTabID.length) winner.chromeTabID = discarded.chromeTabID;
    if (!winner.isTab && discarded.isTab) {
        winner.isTab = YES;
        winner.tabIndex = discarded.tabIndex;
    }
    if (winner.windowID == kCGNullWindowID) winner.windowID = discarded.windowID;
    if (winner.windowBounds.size.width <= 0 || winner.windowBounds.size.height <= 0) {
        winner.windowBounds = discarded.windowBounds;
    }
    winner.isSelectedTab = winner.isSelectedTab || discarded.isSelectedTab;
}

static NSUInteger axScore(RingEntry *entry) {
    return (entry.accessibilityWindowObject ? 1 : 0) + (entry.accessibilityTabObject ? 2 : 0);
}

// Reconcile AX-enriched entries with CG-only window records after collecting
// both sources. The record with more AX objects wins, then a tab over a window.
static NSMutableArray<RingEntry *> *mergeDuplicateEntries(NSArray<RingEntry *> *entries,
                                                          NSDictionary<NSNumber *, NSString *> *cgTitles) {
    NSMutableArray<RingEntry *> *mergedEntries = [NSMutableArray arrayWithCapacity:entries.count];
    for (RingEntry *candidate in entries) {
        NSUInteger duplicateIndex = NSNotFound;
        for (NSUInteger i = 0; i < mergedEntries.count; i++) {
            if (isDuplicateEntry(mergedEntries[i], candidate, cgTitles)) {
                duplicateIndex = i;
                break;
            }
        }
        if (duplicateIndex == NSNotFound) {
            [mergedEntries addObject:candidate];
            continue;
        }

        RingEntry *existing = mergedEntries[duplicateIndex];
        NSUInteger existingAXScore = axScore(existing);
        NSUInteger candidateAXScore = axScore(candidate);
        BOOL preferCandidate = candidateAXScore > existingAXScore ||
            (candidateAXScore == existingAXScore && candidate.isTab && !existing.isTab);
        RingEntry *winner = preferCandidate ? candidate : existing;
        RingEntry *discarded = preferCandidate ? existing : candidate;
        fillMissingFields(winner, discarded);
        if (preferCandidate) mergedEntries[duplicateIndex] = candidate;
    }
    return mergedEntries;
}

static BOOL isChromeEntry(RingEntry *entry) {
    return [entry.application.bundleIdentifier isEqualToString:kChromeBundleID];
}

// CGWindowList can expose an untitled Chrome surface beside the browser's
// real window. Drop that placeholder only when this Chrome process also has
// at least one genuinely titled window or tab; preserve a sole blank Chrome
// window so it remains selectable.
static NSMutableArray<RingEntry *> *dropUntitledChromePlaceholders(NSArray<RingEntry *> *entries) {
    NSMutableSet<NSNumber *> *chromePIDsWithRealTitles = [NSMutableSet set];
    for (RingEntry *entry in entries) {
        if (!isChromeEntry(entry)) continue;
        BOOL hasRealWindowTitle = entry.windowTitle.length > 0 &&
            ![entry.windowTitle isEqualToString:@"Google Chrome"];
        if (entry.tabTitle.length > 0 || hasRealWindowTitle) {
            [chromePIDsWithRealTitles addObject:@(entry.application.processIdentifier)];
        }
    }
    NSMutableArray<RingEntry *> *filteredEntries = [NSMutableArray arrayWithCapacity:entries.count];
    for (RingEntry *entry in entries) {
        BOOL isChrome = isChromeEntry(entry);
        BOOL isUntitledNonTabChromeWindow = isChrome && !entry.isTab && !entry.tabTitle.length &&
            (!entry.windowTitle.length || [entry.windowTitle isEqualToString:@"Google Chrome"]);
        BOOL chromeHasAnotherRealTitle = isChrome &&
            [chromePIDsWithRealTitles containsObject:@(entry.application.processIdentifier)];
        if (isUntitledNonTabChromeWindow && chromeHasAnotherRealTitle) continue;
        [filteredEntries addObject:entry];
    }
    return filteredEntries;
}

static BOOL isFinderAXTab(RingEntry *entry) {
    return entry.isTab && entry.accessibilityWindowObject &&
        [entry.application.bundleIdentifier isEqualToString:kFinderBundleID];
}

// Finder tabs of one window share a single card: the tab on screen stands
// for the window. Separate Finder windows keep their own cards.
static NSMutableArray<RingEntry *> *mergeFinderTabs(NSArray<RingEntry *> *entries) {
    NSMutableDictionary<NSValue *, RingEntry *> *finderCardByWindow = [NSMutableDictionary dictionary];
    for (RingEntry *entry in entries) {
        if (!isFinderAXTab(entry)) continue;
        NSValue *windowKey = [NSValue valueWithPointer:(__bridge const void *)entry.accessibilityWindowObject];
        RingEntry *current = finderCardByWindow[windowKey];
        if (!current || (!current.isSelectedTab && entry.isSelectedTab)) finderCardByWindow[windowKey] = entry;
    }
    NSMutableArray<RingEntry *> *mergedFinderEntries = [NSMutableArray arrayWithCapacity:entries.count];
    for (RingEntry *entry in entries) {
        if (isFinderAXTab(entry)) {
            NSValue *windowKey = [NSValue valueWithPointer:(__bridge const void *)entry.accessibilityWindowObject];
            if (finderCardByWindow[windowKey] != entry) continue;
        }
        [mergedFinderEntries addObject:entry];
    }
    return mergedFinderEntries;
}

// "Tabs as one app": one card per app, showing the window used last. Chrome
// keeps a card per window, because separate windows are usually separate
// profiles.
static NSMutableArray<RingEntry *> *oneCardPerApp(NSArray<RingEntry *> *entries, NSArray<NSDictionary *> *windowInfos) {
    NSMutableDictionary<NSNumber *, NSNumber *> *stackOrder = [NSMutableDictionary dictionary];
    [windowInfos enumerateObjectsUsingBlock:^(NSDictionary *info, NSUInteger index, BOOL *stop) {
        (void)stop;
        if (info[(id)kCGWindowNumber]) stackOrder[info[(id)kCGWindowNumber]] = @(index);   // front to back
    }];
    NSMutableDictionary<NSString *, RingEntry *> *cardByGroup = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *groups = [NSMutableArray array];
    for (RingEntry *entry in entries) {
        NSString *group = isChromeEntry(entry)
            ? [NSString stringWithFormat:@"%d:chrome:%@", entry.application.processIdentifier,
                entry.chromeWindowID.length ? entry.chromeWindowID : [NSString stringWithFormat:@"cg:%u",entry.windowID]]
            : [NSString stringWithFormat:@"%d", entry.application.processIdentifier];
        RingEntry *current = cardByGroup[group];
        if (!current) {
            [groups addObject:group];
            cardByGroup[group] = entry;
            continue;
        }
        // The tab on screen beats hidden tabs; then the window in front wins.
        BOOL entryShown = !entry.isTab || entry.isSelectedTab;
        BOOL currentShown = !current.isTab || current.isSelectedTab;
        NSInteger entryDepth = stackOrder[@(entry.windowID)] ? stackOrder[@(entry.windowID)].integerValue : NSIntegerMax;
        NSInteger currentDepth = stackOrder[@(current.windowID)] ? stackOrder[@(current.windowID)].integerValue : NSIntegerMax;
        if ((entryShown && !currentShown) || (entryShown == currentShown && entryDepth < currentDepth)) {
            cardByGroup[group] = entry;
        }
    }
    NSMutableArray<RingEntry *> *appCards = [NSMutableArray arrayWithCapacity:groups.count];
    for (NSString *group in groups) [appCards addObject:cardByGroup[group]];
    return appCards;
}

// App name first, then the folder, tab or window title.
static void sortEntriesByAppAndTitle(NSMutableArray<RingEntry *> *entries) {
    [entries sortUsingComparator:^NSComparisonResult(RingEntry *a, RingEntry *b) {
        NSComparisonResult appOrder = [a.application.localizedName localizedCaseInsensitiveCompare:b.application.localizedName];
        if (appOrder != NSOrderedSame) return appOrder;
        NSString *aTitle = a.folderPath.length ? a.folderPath : (a.tabTitle.length ? a.tabTitle : a.windowTitle);
        NSString *bTitle = b.folderPath.length ? b.folderPath : (b.tabTitle.length ? b.tabTitle : b.windowTitle);
        return [aTitle localizedCaseInsensitiveCompare:bTitle];
    }];
}

#pragma mark - collectOpenWindows

NSArray<RingEntry *> *collectOpenWindows(void) {
    RingWindowScan *scan = startWindowScan();
    addEntriesFromApps(scan);
    assignSpaceIDs(scan.entries);
    addCGFallbackEntries(scan);

    NSMutableArray<RingEntry *> *entries = [reconcileChromeEntries(scan.entries, nil) mutableCopy];
    entries = mergeDuplicateEntries(entries, scan.cgTitlesByWindowID);
    entries = dropUntitledChromePlaceholders(entries);
    if (atomic_load(&g_settingFinderTabsOneCard)) entries = mergeFinderTabs(entries);
    if (atomic_load(&g_settingCardGrouping) == CardGroupingApps) entries = oneCardPerApp(entries, scan.windowInfos);
    sortEntriesByAppAndTitle(entries);
    return entries;
}
