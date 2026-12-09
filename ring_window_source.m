// Live and recorded window sources for ring_windows.m.
#import "ring_window_source.h"
#import "ring_windows.h"
#import "ring_spaces.h"

// Exact window-server ID of an AX window (used by AltTab and yabai). Bounds
// cannot identify windows when Stage Manager shrinks them into its strip.
extern AXError _AXUIElementGetWindow(AXUIElementRef element, CGWindowID *identifier);

static NSString *const kFinderBundleID = @"com.apple.finder";

#pragma mark - Tab buttons

static BOOL axBoolOrNumber(AXUIElementRef element, CFStringRef attribute) {
    CFTypeRef value = NULL;
    BOOL result = NO;
    if (AXUIElementCopyAttributeValue(element, attribute, &value) == kAXErrorSuccess && value) {
        if (CFGetTypeID(value) == CFBooleanGetTypeID()) {
            result = CFBooleanGetValue((CFBooleanRef)value);
        } else if (CFGetTypeID(value) == CFNumberGetTypeID()) {
            int num = 0;
            CFNumberGetValue((CFNumberRef)value, kCFNumberIntType, &num);
            result = (num != 0);
        }
        CFRelease(value);
    }
    return result;
}

// Finder, Terminal and Safari tabs are radio buttons with the AXTabButton
// subrole. A plain radio button is a setting or in-window navigation even
// inside a tab group: Zoom's audio modes, Telegram's Chats / Contacts /
// Calls / Settings bar. Listing those as tabs split one window into cards.
static BOOL isTabControl(NSString *role, NSString *subrole, BOOL parentIsTabGroup) {
    (void)parentIsTabGroup;
    return [subrole isEqualToString:@"AXTabButton"] || [role isEqualToString:@"AXTabButton"];
}

// Tab buttons under a window: title, selected, element. With
// recordCandidates every radio button is listed too (with role, subrole and
// inTabGroup), so a snapshot can replay the tab rule above.
static void collectTabButtons(AXUIElementRef parent, NSMutableArray<NSDictionary *> *tabs, int depth,
                              BOOL recordCandidates) {
    if (!parent || depth > 8) return;
    AXUIElementSetMessagingTimeout(parent, 0.080f);
    CFTypeRef childrenValue = NULL;
    if (AXUIElementCopyAttributeValue(parent, kAXChildrenAttribute, &childrenValue) != kAXErrorSuccess ||
        !childrenValue || CFGetTypeID(childrenValue) != CFArrayGetTypeID()) {
        if (childrenValue) CFRelease(childrenValue);
        return;
    }
    CFArrayRef children = (CFArrayRef)childrenValue;
    BOOL parentIsTabGroup = [axStringAttribute(parent, kAXRoleAttribute) isEqualToString:@"AXTabGroup"];
    for (CFIndex i = 0; i < CFArrayGetCount(children); i++) {
        AXUIElementRef child = (AXUIElementRef)CFArrayGetValueAtIndex(children, i);
        AXUIElementSetMessagingTimeout(child, 0.2f);
        NSString *subrole = axStringAttribute(child, kAXSubroleAttribute);
        NSString *role = axStringAttribute(child, kAXRoleAttribute);
        BOOL tabControl = isTabControl(role, subrole, parentIsTabGroup);
        BOOL candidate = recordCandidates && ([role isEqualToString:@"AXRadioButton"] || tabControl);
        if (tabControl || candidate) {
            NSString *title = axStringAttribute(child, kAXTitleAttribute);
            if (!title.length) title = axStringAttribute(child, kAXDescriptionAttribute);
            BOOL selected = axBoolOrNumber(child, kAXSelectedAttribute);
            if (!selected) selected = axBoolOrNumber(child, kAXValueAttribute);
            if (!title.length) title = @"Tab";
            NSMutableDictionary *tab = [@{@"title": title, @"selected": @(selected),
                                          @"element": CFBridgingRelease(CFRetain(child))} mutableCopy];
            if (recordCandidates) {
                tab[@"role"] = role ?: @"";
                tab[@"subrole"] = subrole ?: @"";
                tab[@"inTabGroup"] = @(parentIsTabGroup);
            }
            [tabs addObject:tab];
        }
        if (!tabControl) {
            // Prune web page contents and static documents where tabs never reside
            if ([role isEqualToString:@"AXWebArea"] || [role isEqualToString:@"AXDocument"] || [role isEqualToString:@"AXTextArea"]) {
                continue;
            }
            collectTabButtons(child, tabs, depth + 1, recordCandidates);
        }
    }
    CFRelease(childrenValue);
}

#pragma mark - Live AX window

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

@interface RingLiveAXWindow : NSObject <RingAXWindow>
@property(nonatomic, strong) id element;
@end

@implementation RingLiveAXWindow
- (AXUIElementRef)ref { return (__bridge AXUIElementRef)self.element; }
- (CGWindowID)windowID { return axWindowID(self.ref); }
- (NSString *)subrole { return axStringAttribute(self.ref, kAXSubroleAttribute); }
- (NSString *)title { return axStringAttribute(self.ref, kAXTitleAttribute); }
- (BOOL)getBounds:(CGRect *)bounds { return axWindowBounds(self.ref, bounds); }
- (BOOL)minimized {
    CFTypeRef value = NULL;
    BOOL minimized = AXUIElementCopyAttributeValue(self.ref, kAXMinimizedAttribute, &value) == kAXErrorSuccess &&
        value && CFGetTypeID(value) == CFBooleanGetTypeID() && CFBooleanGetValue((CFBooleanRef)value);
    if (value) CFRelease(value);
    return minimized;
}
- (NSArray<NSDictionary *> *)tabs {
    NSMutableArray<NSDictionary *> *tabs = [NSMutableArray array];
    collectTabButtons(self.ref, tabs, 0, NO);
    return tabs;
}
- (NSArray<NSDictionary *> *)tabControls {
    NSMutableArray<NSDictionary *> *controls = [NSMutableArray array];
    collectTabButtons(self.ref, controls, 0, YES);
    return controls;
}
@end

#pragma mark - Live source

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

@interface RingLiveWindowSourceImpl : NSObject <RingWindowSource>
@end

@implementation RingLiveWindowSourceImpl

- (NSDictionary<NSNumber *, NSRunningApplication *> *)switchableAppsByPID {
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

- (NSDictionary<NSNumber *, NSString *> *)finderPaths { return fetchFinderPaths(); }

- (NSArray<NSDictionary *> *)windowInfos {
    CFArrayRef windows = CGWindowListCopyWindowInfo(kCGWindowListOptionAll | kCGWindowListExcludeDesktopElements,
                                                     kCGNullWindowID);
    NSArray<NSDictionary *> *windowInfos = windows ? CFBridgingRelease(windows) : @[];
    if (g_assumeWindowTitlesForDiagnostics) windowInfos = windowInfosWithAssumedTitles(windowInfos);
    return windowInfos;
}

- (NSArray<NSDictionary *> *)chromeTabRowsForPID:(pid_t)pid { return fetchChromeTabRows(pid); }

// Chrome's AX window title holds the active tab title, and the AX window
// knows its exact ID. Needs Accessibility; without it the list stays empty.
- (NSArray<NSDictionary *> *)chromeAXWindowsForPID:(pid_t)pid {
    NSMutableArray<NSDictionary *> *chromeAXWindows = [NSMutableArray array];
    AXUIElementRef chromeElement = AXUIElementCreateApplication(pid);
    if (chromeElement) {
        AXUIElementSetMessagingTimeout(chromeElement, 0.3f);
        CFTypeRef axWindowsValue = NULL;
        if (AXUIElementCopyAttributeValue(chromeElement, kAXWindowsAttribute, &axWindowsValue) == kAXErrorSuccess &&
            axWindowsValue && CFGetTypeID(axWindowsValue) == CFArrayGetTypeID()) {
            for (id axWindow in (__bridge NSArray *)axWindowsValue) {
                AXUIElementRef ref = (__bridge AXUIElementRef)axWindow;
                CGWindowID axID = axWindowID(ref);
                NSString *axTitle = axStringAttribute(ref, kAXTitleAttribute);
                BOOL minimized = axBoolOrNumber(ref, kAXMinimizedAttribute);
                if (axID != kCGNullWindowID && axTitle.length) {
                    [chromeAXWindows addObject:@{@"id": @(axID), @"title": axTitle, @"minimized": @(minimized)}];
                }
            }
        }
        if (axWindowsValue) CFRelease(axWindowsValue);
        CFRelease(chromeElement);
    }
    return chromeAXWindows;
}

- (NSArray<id<RingAXWindow>> *)axWindowsForPID:(pid_t)pid {
    // --no-ax: the installed app often runs without Accessibility.
    if (g_ignoreAccessibilityForDiagnostics) return nil;
    AXUIElementRef appElement = AXUIElementCreateApplication(pid);
    if (!appElement) return nil;
    NSMutableArray<id<RingAXWindow>> *windows = nil;
    CFTypeRef windowsValue = NULL;
    if (AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute, &windowsValue) == kAXErrorSuccess &&
        windowsValue && CFGetTypeID(windowsValue) == CFArrayGetTypeID()) {
        windows = [NSMutableArray array];
        for (id element in (__bridge NSArray *)windowsValue) {
            RingLiveAXWindow *window = [RingLiveAXWindow new];
            window.element = element;
            [windows addObject:window];
        }
    }
    if (windowsValue) CFRelease(windowsValue);
    CFRelease(appElement);
    return windows;
}

- (BOOL)canReadSpaces { return copySpacesForWindows() != NULL; }
- (uint64_t)spaceIDForWindow:(CGWindowID)windowID { return spaceIDForWindow(windowID); }
- (NSSet<NSNumber *> *)activeSpaceIDs { return activeSpaceIDs(); }
@end

id<RingWindowSource> RingLiveWindowSource(void) {
    return [RingLiveWindowSourceImpl new];
}

#pragma mark - Recording

static NSArray<NSNumber *> *rectArray(CGRect rect) {
    return @[@(rect.origin.x), @(rect.origin.y), @(rect.size.width), @(rect.size.height)];
}

static CGRect rectFromArray(id value) {
    if (![value isKindOfClass:NSArray.class] || [value count] != 4) return CGRectZero;
    NSArray *a = value;
    return CGRectMake([a[0] doubleValue], [a[1] doubleValue], [a[2] doubleValue], [a[3] doubleValue]);
}

static NSDictionary *recordAXWindow(id<RingAXWindow> window) {
    NSMutableDictionary *record = [NSMutableDictionary dictionary];
    record[@"id"] = @(window.windowID);
    if (window.subrole) record[@"subrole"] = window.subrole;
    if (window.title) record[@"title"] = window.title;
    CGRect bounds = CGRectZero;
    if ([window getBounds:&bounds]) record[@"bounds"] = rectArray(bounds);
    record[@"minimized"] = @(window.minimized);
    NSMutableArray *controls = [NSMutableArray array];
    NSArray *live = [window respondsToSelector:@selector(tabControls)] ? window.tabControls : window.tabs;
    for (NSDictionary *tab in live) {
        NSMutableDictionary *control = [tab mutableCopy];
        [control removeObjectForKey:@"element"];
        [controls addObject:control];
    }
    record[@"tabControls"] = controls;
    return record;
}

NSDictionary *RingRecordWindowSnapshot(id<RingWindowSource> source, NSSet<NSString *> *bundleIDs) {
    NSMutableArray *apps = [NSMutableArray array];
    NSMutableDictionary *ax = [NSMutableDictionary dictionary];
    NSMutableDictionary *chromeTabs = [NSMutableDictionary dictionary];
    NSMutableDictionary *chromeAX = [NSMutableDictionary dictionary];
    NSMutableSet<NSNumber *> *pids = [NSMutableSet set];
    BOOL finderIncluded = NO;
    NSDictionary<NSNumber *, NSRunningApplication *> *appsByPID = source.switchableAppsByPID;
    for (NSNumber *pid in [appsByPID.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSRunningApplication *app = appsByPID[pid];
        if (bundleIDs && !(app.bundleIdentifier && [bundleIDs containsObject:app.bundleIdentifier])) continue;
        [pids addObject:pid];
        [apps addObject:@{@"pid": pid, @"bundleID": app.bundleIdentifier ?: @"",
                          @"name": app.localizedName ?: @"", @"hidden": @(app.hidden)}];
        if ([app.bundleIdentifier isEqualToString:kFinderBundleID]) finderIncluded = YES;
        NSString *key = pid.stringValue;
        if ([app.bundleIdentifier isEqualToString:@"com.google.Chrome"]) {
            NSArray *rows = [source chromeTabRowsForPID:pid.intValue];
            if (rows) {
                NSMutableArray *recorded = [NSMutableArray array];
                for (NSDictionary *row in rows) {
                    NSMutableDictionary *copy = [row mutableCopy];
                    copy[@"bounds"] = rectArray(NSRectToCGRect([row[@"bounds"] rectValue]));
                    [recorded addObject:copy];
                }
                chromeTabs[key] = recorded;
            }
            chromeAX[key] = [source chromeAXWindowsForPID:pid.intValue];
        }
        NSArray<id<RingAXWindow>> *windows = [source axWindowsForPID:pid.intValue];
        if (windows) {
            NSMutableArray *recorded = [NSMutableArray array];
            for (id<RingAXWindow> window in windows) [recorded addObject:recordAXWindow(window)];
            ax[key] = recorded;
        }
    }
    NSMutableArray *windowInfos = [NSMutableArray array];
    NSMutableDictionary *spaces = [NSMutableDictionary dictionary];
    for (NSDictionary *info in source.windowInfos) {
        if (![pids containsObject:info[(id)kCGWindowOwnerPID]]) continue;
        [windowInfos addObject:info];
        NSNumber *windowID = info[(id)kCGWindowNumber];
        uint64_t space = windowID ? [source spaceIDForWindow:windowID.unsignedIntValue] : 0;
        if (space) spaces[windowID.stringValue] = @(space);
    }
    NSMutableDictionary *finderPaths = [NSMutableDictionary dictionary];
    if (finderIncluded) {
        [source.finderPaths enumerateKeysAndObjectsUsingBlock:^(NSNumber *windowID, NSString *path, BOOL *stop) {
            (void)stop;
            finderPaths[windowID.stringValue] = path;
        }];
    }
    return @{@"accessibility": @(AXIsProcessTrusted()),
             @"canReadSpaces": @(source.canReadSpaces),
             @"activeSpaces": [source.activeSpaceIDs.allObjects sortedArrayUsingSelector:@selector(compare:)] ?: @[],
             @"apps": apps, @"windowInfos": windowInfos, @"spaces": spaces, @"ax": ax,
             @"finderPaths": finderPaths, @"chromeTabs": chromeTabs, @"chromeAXWindows": chromeAX};
}

#pragma mark - Snapshot source

// Stands in for a running app; the scan reads only these properties.
@interface RingSnapshotApplication : NSRunningApplication
@property(nonatomic) pid_t snapshotPID;
@property(nonatomic, copy) NSString *snapshotBundleID;
@property(nonatomic, copy) NSString *snapshotName;
@property(nonatomic) BOOL snapshotHidden;
@end

@implementation RingSnapshotApplication
- (pid_t)processIdentifier { return self.snapshotPID; }
- (NSString *)bundleIdentifier { return self.snapshotBundleID; }
- (NSString *)localizedName { return self.snapshotName; }
- (BOOL)isHidden { return self.snapshotHidden; }
- (BOOL)isTerminated { return NO; }
- (NSImage *)icon { return nil; }
- (NSApplicationActivationPolicy)activationPolicy { return NSApplicationActivationPolicyRegular; }
@end

@interface RingSnapshotAXWindow : NSObject <RingAXWindow>
@property(nonatomic, strong) NSDictionary *record;
@property(nonatomic, strong) NSArray<NSDictionary *> *tabRecords;
@end

@implementation RingSnapshotAXWindow
- (id)element { return self; }
- (CGWindowID)windowID { return [self.record[@"id"] unsignedIntValue]; }
- (NSString *)subrole { return self.record[@"subrole"]; }
- (NSString *)title { return self.record[@"title"]; }
- (BOOL)minimized { return [self.record[@"minimized"] boolValue]; }
- (BOOL)getBounds:(CGRect *)bounds {
    if (!self.record[@"bounds"]) return NO;
    if (bounds) *bounds = rectFromArray(self.record[@"bounds"]);
    return YES;
}
- (NSArray<NSDictionary *> *)tabs { return self.tabRecords; }
@end

@interface RingSnapshotWindowSourceImpl : NSObject <RingWindowSource>
@property(nonatomic, strong) NSDictionary *snapshot;
@property(nonatomic) BOOL accessibility;
@property(nonatomic, strong) NSDictionary<NSNumber *, NSRunningApplication *> *apps;
@property(nonatomic, strong) NSDictionary<NSString *, NSArray<id<RingAXWindow>> *> *axWindows;
@end

@implementation RingSnapshotWindowSourceImpl

- (NSDictionary<NSNumber *, NSRunningApplication *> *)switchableAppsByPID { return self.apps; }

- (NSDictionary<NSNumber *, NSString *> *)finderPaths {
    NSMutableDictionary *paths = [NSMutableDictionary dictionary];
    [self.snapshot[@"finderPaths"] enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *path, BOOL *stop) {
        (void)stop;
        paths[@(key.longLongValue)] = path;
    }];
    return paths;
}

- (NSArray<NSDictionary *> *)windowInfos { return self.snapshot[@"windowInfos"] ?: @[]; }

- (NSArray<NSDictionary *> *)chromeTabRowsForPID:(pid_t)pid {
    NSArray *rows = self.snapshot[@"chromeTabs"][@(pid).stringValue];
    if (!rows) return nil;
    NSMutableArray *converted = [NSMutableArray array];
    for (NSDictionary *row in rows) {
        NSMutableDictionary *copy = [row mutableCopy];
        copy[@"bounds"] = [NSValue valueWithRect:NSRectFromCGRect(rectFromArray(row[@"bounds"]))];
        // A snapshot may keep Chrome's raw record keys ("name").
        copy[@"title"] = chromeTabRecordTitle(row);
        [converted addObject:copy];
    }
    return converted;
}

- (NSArray<NSDictionary *> *)chromeAXWindowsForPID:(pid_t)pid {
    if (!self.accessibility) return @[];
    return self.snapshot[@"chromeAXWindows"][@(pid).stringValue] ?: @[];
}

- (NSArray<id<RingAXWindow>> *)axWindowsForPID:(pid_t)pid {
    return self.accessibility ? self.axWindows[@(pid).stringValue] : nil;
}

- (BOOL)canReadSpaces { return [self.snapshot[@"canReadSpaces"] boolValue]; }
- (uint64_t)spaceIDForWindow:(CGWindowID)windowID {
    return [self.snapshot[@"spaces"][@(windowID).stringValue] unsignedLongLongValue];
}
- (NSSet<NSNumber *> *)activeSpaceIDs { return [NSSet setWithArray:self.snapshot[@"activeSpaces"] ?: @[]]; }
@end

id<RingWindowSource> RingSnapshotWindowSource(NSDictionary *snapshot, BOOL accessibility) {
    RingSnapshotWindowSourceImpl *source = [RingSnapshotWindowSourceImpl new];
    source.snapshot = snapshot;
    source.accessibility = accessibility && [snapshot[@"accessibility"] boolValue];
    NSMutableDictionary *apps = [NSMutableDictionary dictionary];
    for (NSDictionary *record in snapshot[@"apps"]) {
        RingSnapshotApplication *app = [RingSnapshotApplication new];
        app.snapshotPID = [record[@"pid"] intValue];
        app.snapshotBundleID = [record[@"bundleID"] length] ? record[@"bundleID"] : nil;
        app.snapshotName = record[@"name"];
        app.snapshotHidden = [record[@"hidden"] boolValue];
        apps[@(app.snapshotPID)] = app;
    }
    source.apps = apps;
    NSMutableDictionary *axWindows = [NSMutableDictionary dictionary];
    [snapshot[@"ax"] enumerateKeysAndObjectsUsingBlock:^(NSString *pid, NSArray *records, BOOL *stop) {
        (void)stop;
        NSMutableArray *windows = [NSMutableArray array];
        for (NSDictionary *record in records) {
            RingSnapshotAXWindow *window = [RingSnapshotAXWindow new];
            window.record = record;
            NSMutableArray *tabs = [NSMutableArray array];
            for (NSDictionary *tab in record[@"tabControls"]) {
                if (!isTabControl(tab[@"role"], tab[@"subrole"], [tab[@"inTabGroup"] boolValue])) continue;
                [tabs addObject:@{@"title": tab[@"title"] ?: @"Tab", @"selected": tab[@"selected"] ?: @NO,
                                  @"element": [NSObject new]}];
            }
            window.tabRecords = tabs;
            [windows addObject:window];
        }
        axWindows[pid] = windows;
    }];
    source.axWindows = axWindows;
    return source;
}
