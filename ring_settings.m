// Settings: stored values and the settings window. See ring_settings.h.

#import "ring_settings.h"

#pragma mark - Settings storage

BOOL settingBool(CFStringRef key, BOOL fallback) {
    Boolean valid = false;
    Boolean value = CFPreferencesGetAppBooleanValue(key, kSettingsID, &valid);
    return valid ? value : fallback;
}

// A per-user LaunchAgent opens the installed app at login. Keep this separate
// from a manually added Login Item, so the setting can remove exactly its own job.
static NSString *loginAgentPath(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:
            @"Library/LaunchAgents/com.milev.touchpad-switcher.autostart.plist"];
}

static BOOL syncLoginAgent(BOOL enabled, NSError **error) {
    NSString *installed = @"/Applications/Touchpad Switcher.app";
    // Running the development bundle must not change the installed app's login setting.
    if (![NSBundle.mainBundle.bundlePath.stringByStandardizingPath isEqualToString:installed]) return YES;
    NSFileManager *files = NSFileManager.defaultManager;
    NSString *path = loginAgentPath();
    if (enabled) {
        if (![files fileExistsAtPath:installed]) {
            if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileNoSuchFileError
                                               userInfo:@{NSFilePathErrorKey: installed}];
            return NO;
        }
        NSDictionary *job = @{
            @"Label": @"com.milev.touchpad-switcher.autostart",
            @"ProgramArguments": @[@"/usr/bin/open", @"-a", installed],
            @"RunAtLoad": @YES,
        };
        NSData *data = [NSPropertyListSerialization dataWithPropertyList:job
                                         format:NSPropertyListXMLFormat_v1_0 options:0 error:error];
        if (!data) return NO;
        NSString *folder = path.stringByDeletingLastPathComponent;
        if (![files createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:error]) return NO;
        NSData *old = [NSData dataWithContentsOfFile:path];
        return [old isEqualToData:data] || [data writeToFile:path options:NSDataWritingAtomic error:error];
    }
    if (![files fileExistsAtPath:path]) return YES;
    // An already loaded job is removed as well; a missing job is harmless.
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/bin/launchctl"];
    task.arguments = @[@"bootout", [NSString stringWithFormat:@"gui/%d/com.milev.touchpad-switcher.autostart", getuid()]];
    task.standardOutput = NSFileHandle.fileHandleWithNullDevice;
    task.standardError = NSFileHandle.fileHandleWithNullDevice;
    if ([task launchAndReturnError:nil]) [task waitUntilExit];
    return [files removeItemAtPath:path error:error];
}

void storeSetting(CFStringRef key, CFPropertyListRef value) {
    CFPreferencesSetAppValue(key, value, kSettingsID);
    CFPreferencesAppSynchronize(kSettingsID);
}

void loadSettings(void) {
    // Sve prečice su uvek u posebnom meniju; stalne prečice među aplikacijama više ne postoje.
    atomic_store(&g_shortcutMask,kShortcutAllMask);
    atomic_store(&g_persistentShortcutMask,0);
    Boolean triggerValid=false;
    CFIndex shortcutTrigger=CFPreferencesGetAppIntegerValue(CFSTR("ShortcutTrigger"),kSettingsID,&triggerValid);
    atomic_store(&g_settingShortcutTrigger,
                 // Shortcuts open only with four fingers now; Cmd no longer opens them.
                 triggerValid && shortcutTrigger==ShortcutTriggerNone ? ShortcutTriggerNone : ShortcutTriggerFourFingers);
    Boolean valid = false;
    CFIndex titles = CFPreferencesGetAppIntegerValue(CFSTR("CardTitles"), kSettingsID, &valid);
    // Titles are on for every card or off; the old Finder and Chrome mode counts as on.
    atomic_store(&g_settingCardTitles, valid && titles != CardTitlesNone ? CardTitlesAll : CardTitlesNone);
    atomic_store(&g_settingFinderTabsOneCard, true);   // always one card per Finder window
    Boolean groupingValid = false;
    CFIndex grouping = CFPreferencesGetAppIntegerValue(CFSTR("CardGrouping"), kSettingsID, &groupingValid);
    atomic_store(&g_settingCardGrouping, groupingValid && grouping == CardGroupingApps ? CardGroupingApps : CardGroupingWindows);
    atomic_store(&g_settingCurrentWindowInCenter, false);   // no setting any more
    // No small icon on the window pictures; the selected app or site icon is in the center.
    atomic_store(&g_settingShowAppIcons, false);
    atomic_store(&g_settingShowSiteIcons, true);
    atomic_store(&g_settingThumbnails, settingBool(CFSTR("ShowThumbnails"), YES));
    atomic_store(&g_settingShowLight, true);   // always on, no setting
    atomic_store(&g_settingRingLayout, settingBool(CFSTR("RingLayout"), YES));
    NSArray *backdrop = CFBridgingRelease(CFPreferencesCopyAppValue(CFSTR("BackdropColor"), kSettingsID));
    if ([backdrop isKindOfClass:[NSArray class]] && backdrop.count == 3) {
        g_backdropColor = [NSColor colorWithSRGBRed:[backdrop[0] doubleValue] green:[backdrop[1] doubleValue]
                                               blue:[backdrop[2] doubleValue] alpha:1];
    }
    Boolean mouseButtonValid = false;
    CFIndex mouseButton = CFPreferencesGetAppIntegerValue(CFSTR("MouseActivationButton"), kSettingsID,
                                                          &mouseButtonValid);
    if (mouseButtonValid && mouseButton == kMouseActivationLegacyF18) {
        mouseButton = kMouseActivationKeyBase + 79;   // earlier builds stored F18 as 100
    }
    BOOL mouseButtonKnown = (mouseButton >= 2 && mouseButton <= 31) ||
        (mouseButton >= kMouseActivationKeyBase && mouseButton <= kMouseActivationKeyBase + 127) ||
        mouseButton == kMouseActivationSwipeBack || mouseButton == kMouseActivationSwipeForward;
    atomic_store(&g_settingMouseButton, mouseButtonValid && mouseButtonKnown ? (int)mouseButton : -1);
    // No menu bar icon: opening the app again shows the settings.
    atomic_store(&g_settingHideMenuIcon, true);
    NSError *loginError = nil;
    if (!syncLoginAgent(settingBool(CFSTR("StartAtLogin"), YES), &loginError)) {
        NSLog(@"Start at login was not set up: %@", loginError);
    }
}

// macOS gestures that also use three fingers: three-finger drag moves the
// cursor during a pick, three-finger swipes switch Spaces or open Mission
// Control at the same time. Built-in and Magic Trackpad keep separate values.
// Pure classifier shared by live preferences and regression checks. Missing
// Dock switches keep the macOS default enabled; an explicit Off is respected.
NSUInteger conflictsForTrackpadPreferences(NSDictionary *trackpad, NSDictionary *dock,
                                          NSDictionary *global) {
    NSUInteger conflicts = 0;
    if ([trackpad[@"TrackpadThreeFingerDrag"] boolValue]) conflicts |= SystemGestureDrag;
    NSNumber *horizontal = trackpad[@"TrackpadThreeFingerHorizSwipeGesture"] ?:
        global[@"com.apple.trackpad.threeFingerHorizSwipeGesture"];
    NSNumber *vertical = trackpad[@"TrackpadThreeFingerVertSwipeGesture"] ?:
        global[@"com.apple.trackpad.threeFingerVertSwipeGesture"];
    if (horizontal.integerValue == 2) conflicts |= SystemGestureSpaces;
    if (horizontal.integerValue == 1) conflicts |= SystemGesturePages;
    BOOL missionControl = !dock[@"showMissionControlGestureEnabled"] ||
        [dock[@"showMissionControlGestureEnabled"] boolValue];
    BOOL appExpose = !dock[@"showAppExposeGestureEnabled"] ||
        [dock[@"showAppExposeGestureEnabled"] boolValue];
    if (vertical.integerValue == 2 && (missionControl || appExpose)) conflicts |= SystemGestureExpose;
    return conflicts;
}

static NSDictionary *systemGesturePreferences(CFStringRef domain, NSArray<NSString *> *keys) {
    CFPreferencesAppSynchronize(domain);
    NSMutableDictionary *values = [NSMutableDictionary dictionary];
    for (NSString *key in keys) {
        id value = CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)key, domain));
        if ([value isKindOfClass:NSNumber.class]) values[key] = value;
    }
    return values;
}

NSUInteger currentSystemGestureConflicts(void) {
    NSArray *keys = @[@"TrackpadThreeFingerDrag", @"TrackpadThreeFingerHorizSwipeGesture",
                      @"TrackpadThreeFingerVertSwipeGesture"];
    NSDictionary *dock = systemGesturePreferences(CFSTR("com.apple.dock"),
        @[@"showMissionControlGestureEnabled", @"showAppExposeGestureEnabled"]);
    NSDictionary *global = systemGesturePreferences(kCFPreferencesAnyApplication,
        @[@"com.apple.trackpad.threeFingerHorizSwipeGesture", @"com.apple.trackpad.threeFingerVertSwipeGesture"]);
    NSDictionary *builtIn = systemGesturePreferences(CFSTR("com.apple.AppleMultitouchTrackpad"), keys);
    NSDictionary *external = systemGesturePreferences(CFSTR("com.apple.driver.AppleBluetoothMultitouch.trackpad"), keys);
    return conflictsForTrackpadPreferences(builtIn, dock, global) |
        conflictsForTrackpadPreferences(external, dock, global);
}

// Tests substitute inventories without changing the user's macOS preferences.
NSUInteger (*g_systemGestureConflictReader)(void) = currentSystemGestureConflicts;

BOOL threeFingerSystemGesturesOn(void) {
    return atomic_load(&g_systemGestureConflicts) != 0;
}

#pragma mark - Settings window

// Podešavanja se zatvaraju preko X, Esc ili Cmd+W, a ostaju otvorena
// kada druga aplikacija dobije fokus.
@interface SettingsWindow : NSWindow
@end

@implementation SettingsWindow
- (BOOL)canBecomeKeyWindow { return YES; }

// The first checkbox otherwise becomes first responder. Its blue ring made
// "Titles" look selected even while the box itself was off.
- (void)becomeKeyWindow {
    [super becomeKeyWindow];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.isKeyWindow) [self makeFirstResponder:nil];
    });
}

- (void)sendEvent:(NSEvent *)event {
    NSEventModifierFlags flags = event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
    if (event.type == NSEventTypeKeyDown && event.keyCode == kEscapeKeyCode && flags == 0) {
        // Esc while recording a mouse button only cancels the recording; the
        // window has no menu bar icon to come back from.
        uint64_t ended = atomic_load(&g_mouseLearningEndedNanos);
        BOOL justEnded = ended && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - ended < 700000000ULL;
        // Esc while recording clears the recorded button.
        if (atomic_exchange(&g_mouseButtonLearning, false)) {
            persistMouseActivationSetting(-1);
            [[NSNotificationCenter defaultCenter] postNotificationName:kMouseButtonLearnedNotification
                                                                object:nil userInfo:@{@"button": @(-1)}];
            return;
        }
        if (justEnded) return;
        [self performClose:nil];
        return;
    }
    if (event.type == NSEventTypeKeyDown && flags == NSEventModifierFlagCommand &&
        [event.charactersIgnoringModifiers.lowercaseString isEqualToString:@"w"]) {
        [self performClose:nil];
        return;
    }
    [super sendEvent:event];
}
@end

@interface SettingsMenu ()
@property(nonatomic, strong) SettingsWindow *window;
@property(nonatomic) NSUInteger focusRequest;
@property(nonatomic, strong) NSTextField *gestureWarning;
@property(nonatomic, strong) NSButton *gestureSetupButton;
@property(nonatomic, strong) NSTextField *gestureConflictText;
@property(nonatomic, strong) NSButton *gestureTrackpadButton;
@property(nonatomic, strong) NSButton *gestureDragButton;
@property(nonatomic, strong) NSButton *mouseButton;
@property(nonatomic, strong) NSTextField *mouseWarning;
@property(nonatomic, strong) NSButton *mouseFixButton;
@property(nonatomic) MouseLearnBlock mouseBlock;
@property(nonatomic) NSUInteger mouseLearnRequest;
@property(nonatomic, strong) NSTimer *mouseRecheckTimer;
@end

MouseLearnBlock mouseLearnBlock(MouseInputState state) {
    // The filter is an active event tap: it needs Accessibility. With both
    // permissions on and still no tap, macOS only applies them after a restart.
    if (state.tapActive) return MouseLearnReady;
    if (!state.accessibility) return MouseLearnNeedsAccessibility;
    if (!state.inputMonitoring) return MouseLearnNeedsInputMonitoring;
    return MouseLearnNeedsRestart;
}

NSString *mouseLearnBlockName(MouseLearnBlock block) {
    switch (block) {
        case MouseLearnReady: return @"ready";
        case MouseLearnNeedsAccessibility: return @"accessibility";
        case MouseLearnNeedsInputMonitoring: return @"input_monitoring";
        case MouseLearnNeedsRestart: return @"restart";
    }
    return @"unknown";
}

static MouseInputState liveMouseInputState(void) {
    BOOL accessibility = AXIsProcessTrusted();
    // Try the tap again only once Accessibility is on, so the check never
    // brings up the system prompt.
    BOOL tap = mouseInputTapActive() || (accessibility && retryMouseInputTap());
    return (MouseInputState){tap, accessibility, CGPreflightListenEventAccess()};
}

MouseInputState (*g_mouseInputStateReader)(void) = liveMouseInputState;
NSTimeInterval g_mouseLearnTimeout = 10;

@implementation SettingsMenu
- (void)updateGestureConflictNotice {
    NSUInteger conflicts = atomic_load(&g_systemGestureConflicts);
    BOOL blocked = conflicts != 0;
    BOOL layoutChanged = self.gestureWarning && self.gestureWarning.hidden == blocked;
    self.gestureWarning.hidden = !blocked;
    self.gestureSetupButton.hidden = !blocked;
    if (layoutChanged && self.window.isVisible) [self fitWindow];
    if (!blocked) {
        [self.gestureConflictWindow orderOut:nil];
        return;
    }
    NSMutableArray *steps = [NSMutableArray array];
    if (conflicts & SystemGestureSpaces)
        [steps addObject:@"• Swipe between full-screen applications: turn it off or choose four fingers."];
    if (conflicts & SystemGestureExpose)
        [steps addObject:@"• Mission Control and App Exposé: turn them off or choose four fingers."];
    if (conflicts & SystemGesturePages)
        [steps addObject:@"• Swipe between pages: turn it off or choose two fingers."];
    if (conflicts & SystemGestureDrag)
        [steps addObject:@"• Pointer Control > Trackpad Options: turn off Three Finger Drag or choose another dragging style."];
    self.gestureConflictText.stringValue = [NSString stringWithFormat:
        @"macOS and Touchpad Switcher use the same gestures, so the screen or a window moves while you pick.\n\n%@\n\n"
         "The menu stays locked until this is fixed. It is checked automatically; no restart needed.",
        [steps componentsJoinedByString:@"\n\n"]];
    self.gestureTrackpadButton.hidden = !(conflicts & (SystemGestureSpaces | SystemGestureExpose | SystemGesturePages));
    self.gestureDragButton.hidden = !(conflicts & SystemGestureDrag);
    if (self.gestureConflictWindow) {
        NSSize size = self.gestureConflictWindow.contentView.fittingSize;
        [self.gestureConflictWindow setContentSize:size];
    }
}

- (void)presentGestureConflict:(id)sender {
    (void)sender;
    refreshSystemGestureConflicts();
    if (!threeFingerSystemGesturesOn()) return;
    if (!self.gestureConflictWindow) {
        self.gestureConflictWindow = [[SettingsWindow alloc] initWithContentRect:NSMakeRect(0, 0, 480, 320)
            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
            backing:NSBackingStoreBuffered defer:NO];
        self.gestureConflictWindow.title = @"Free up three-finger gestures";
        self.gestureConflictWindow.releasedWhenClosed = NO;
        self.gestureConflictWindow.collectionBehavior = NSWindowCollectionBehaviorMoveToActiveSpace;
        NSTextField *heading = [NSTextField labelWithString:@"The ring menu is locked for now"];
        heading.font = [NSFont systemFontOfSize:17 weight:NSFontWeightSemibold];
        self.gestureConflictText = [NSTextField wrappingLabelWithString:@""];
        self.gestureConflictText.preferredMaxLayoutWidth = 480;
        self.gestureTrackpadButton = [NSButton buttonWithTitle:@"Open Trackpad settings"
            target:self action:@selector(openSystemTrackpadSettings:)];
        self.gestureDragButton = [NSButton buttonWithTitle:@"Open dragging settings"
            target:self action:@selector(openSystemDragSettings:)];
        NSStackView *links = [NSStackView stackViewWithViews:@[self.gestureTrackpadButton, self.gestureDragButton]];
        links.orientation = NSUserInterfaceLayoutOrientationVertical;
        links.alignment = NSLayoutAttributeLeading;
        links.spacing = 8;
        NSButton *check = [NSButton buttonWithTitle:@"Check again" target:self action:@selector(checkSystemGestures:)];
        NSButton *later = [NSButton buttonWithTitle:@"Later" target:self action:@selector(dismissGestureConflict:)];
        NSStackView *controls = [NSStackView stackViewWithViews:@[check, later]];
        controls.spacing = 12;
        NSStackView *stack = [NSStackView stackViewWithViews:@[heading, self.gestureConflictText, links, controls]];
        stack.orientation = NSUserInterfaceLayoutOrientationVertical;
        stack.alignment = NSLayoutAttributeLeading;
        stack.spacing = 18;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        NSView *content = [NSView new];
        [content addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [stack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:24],
            [stack.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-24],
            [stack.topAnchor constraintEqualToAnchor:content.topAnchor constant:24],
            [stack.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-24],
            [self.gestureConflictText.widthAnchor constraintEqualToConstant:480],
        ]];
        self.gestureConflictWindow.contentView = content;
    }
    [self updateGestureConflictNotice];
    [self.gestureConflictWindow center];
    activateSelf();
    [self.gestureConflictWindow makeKeyAndOrderFront:nil];
}

- (void)openSystemTrackpadSettings:(id)sender {
    (void)sender;
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:
        @"x-apple.systempreferences:com.apple.Trackpad-Settings.extension?MoreGestures"]];
}
- (void)openSystemDragSettings:(id)sender {
    (void)sender;
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:
        @"x-apple.systempreferences:com.apple.Accessibility-Settings.extension?AX_TRACKPAD_OPTIONS"]];
}
- (void)checkSystemGestures:(id)sender {
    (void)sender;
    refreshSystemGestureConflicts();
    [self updateGestureConflictNotice];
}
- (void)dismissGestureConflict:(id)sender {
    (void)sender;
    [self.gestureConflictWindow orderOut:nil];
}

- (void)handleReopenEvent:(NSAppleEventDescriptor *)event withReplyEvent:(NSAppleEventDescriptor *)reply {
    (void)event; (void)reply;
    [self applicationShouldHandleReopen:NSApp hasVisibleWindows:self.window.isVisible];
}
- (BOOL)applicationShouldHandleReopen:(NSApplication *)application hasVisibleWindows:(BOOL)visible {
    (void)application; (void)visible;
    if (!self.window.isVisible) [self togglePanel:nil];
    else { [self.window makeKeyAndOrderFront:nil]; activateSelf(); }
    return NO;
}
- (instancetype)init {
    self = [super init];
    if (self) {
        [NSNotificationCenter.defaultCenter addObserver:self
                                               selector:@selector(mouseButtonLearned:)
                                                   name:kMouseButtonLearnedNotification
                                                 object:nil];
    }
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (NSString *)mouseActivationTitle:(int)value {
    if (value == kMouseActivationSwipeBack) return @"Back";
    if (value == kMouseActivationSwipeForward) return @"Forward";
    if (value >= kMouseActivationKeyBase) {
        int keyCode = value - kMouseActivationKeyBase;
        static const struct { int code; const char *name; } functionKeys[] = {
            {105, "F13"}, {107, "F14"}, {113, "F15"}, {106, "F16"},
            {64, "F17"}, {79, "F18"}, {80, "F19"}, {90, "F20"},
        };
        for (size_t i = 0; i < sizeof(functionKeys) / sizeof(functionKeys[0]); i++) {
            if (functionKeys[i].code == keyCode) {
                return [NSString stringWithFormat:@"key %s", functionKeys[i].name];
            }
        }
        return [NSString stringWithFormat:@"key (code %d)", keyCode];
    }
    if (value == 2) return @"middle button";
    if (value > 2) return [NSString stringWithFormat:@"button %d", value + 1];
    return @"off";
}

- (void)refreshMouseActivationLabel {
    // One button: it shows the recorded button, records on click, and Esc clears it.
    int button = atomic_load(&g_settingMouseButton);
    NSString *title = atomic_load(&g_mouseButtonLearning) ? @"Press a mouse button…"
        : button < 0 ? @"Record mouse button"
        : [NSString stringWithFormat:@"Mouse: %@", [self mouseActivationTitle:button]];
    self.mouseButton.title = title;
}

- (void)mouseButtonLearned:(NSNotification *)notification {
    (void)notification;
    self.mouseLearnRequest++;
    [self refreshMouseActivationLabel];
}

// One note under the mouse button: a missing permission (with the button that
// fixes it) or a recording that timed out (no button).
- (void)showMouseNote:(NSString *)text warning:(BOOL)warning fix:(NSString *)fixTitle {
    BOOL wasHidden = self.mouseWarning.hidden, fixWasHidden = self.mouseFixButton.hidden;
    self.mouseWarning.stringValue = text ?: @"";
    self.mouseWarning.textColor = warning ? NSColor.systemOrangeColor : NSColor.secondaryLabelColor;
    self.mouseWarning.hidden = text == nil;
    self.mouseFixButton.title = fixTitle ?: @"";
    self.mouseFixButton.hidden = fixTitle == nil;
    if (wasHidden != self.mouseWarning.hidden || fixWasHidden != self.mouseFixButton.hidden) [self fitWindow];
}

- (void)showMouseBlock:(MouseLearnBlock)block {
    self.mouseBlock = block;
    switch (block) {
        case MouseLearnReady:
            [self showMouseNote:nil warning:NO fix:nil];
            break;
        case MouseLearnNeedsAccessibility:
            [self showMouseNote:@"Mouse buttons can't be read: Accessibility is off for Touchpad Switcher. Turn it on, then record again."
                        warning:YES fix:@"Open Accessibility Settings"];
            break;
        case MouseLearnNeedsInputMonitoring:
            [self showMouseNote:@"Mouse buttons can't be read: Input Monitoring is off for Touchpad Switcher. Turn it on, then record again."
                        warning:YES fix:@"Open Input Monitoring Settings"];
            break;
        case MouseLearnNeedsRestart:
            [self showMouseNote:@"Permissions are on, but macOS still blocks mouse input until Touchpad Switcher restarts."
                        warning:YES fix:@"Restart Touchpad Switcher"];
            break;
    }
    [self.mouseRecheckTimer invalidate];
    self.mouseRecheckTimer = nil;
    if (block == MouseLearnReady || block == MouseLearnNeedsRestart) return;
    // While System Settings is open, notice the permission without a restart.
    __weak SettingsMenu *weakSelf = self;
    self.mouseRecheckTimer = [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *timer) {
        SettingsMenu *menu = weakSelf;
        if (!menu || !menu.window.isVisible) { [timer invalidate]; return; }
        MouseLearnBlock now = mouseLearnBlock(g_mouseInputStateReader());
        if (now == menu.mouseBlock) return;
        logDiagnosticEvent(@"mouse_input_changed", @{@"reason": mouseLearnBlockName(now)});
        [menu showMouseBlock:now];
    }];
}

- (void)fixMouseInput:(id)sender {
    (void)sender;
    NSString *pane = nil;
    if (self.mouseBlock == MouseLearnNeedsAccessibility) pane = @"Privacy_Accessibility";
    else if (self.mouseBlock == MouseLearnNeedsInputMonitoring) pane = @"Privacy_ListenEvent";
    else if (self.mouseBlock == MouseLearnNeedsRestart) {
        logDiagnosticEvent(@"mouse_learn_restart", nil);
        relaunchApplication();
        return;
    }
    if (!pane) return;
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:
        [@"x-apple.systempreferences:com.apple.preference.security?" stringByAppendingString:pane]]];
}

// One compact column. Quit sits beside the mouse button.
static const CGFloat kSettingsColumnWidth = 248;

- (NSTextField *)noteWithText:(NSString *)text {
    NSTextField *note = [NSTextField wrappingLabelWithString:text];
    note.font = [NSFont systemFontOfSize:12];
    note.textColor = NSColor.secondaryLabelColor;
    note.preferredMaxLayoutWidth = kSettingsColumnWidth;
    return note;
}

- (NSButton *)smallButton:(NSString *)title target:(id)target action:(SEL)action {
    NSButton *button = [NSButton buttonWithTitle:title target:target action:action];
    button.controlSize = NSControlSizeSmall;
    button.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    button.refusesFirstResponder = YES;
    button.focusRingType = NSFocusRingTypeNone;
    return button;
}

- (NSButton *)checkbox:(NSString *)title action:(SEL)action on:(BOOL)on {
    NSButton *box = [NSButton checkboxWithTitle:title target:self action:action];
    box.state = on ? NSControlStateValueOn : NSControlStateValueOff;
    // A focus ring on the first row looked like Titles was selected.
    box.refusesFirstResponder = YES;
    box.focusRingType = NSFocusRingTypeNone;
    return box;
}

- (NSStackView *)settingsColumn:(NSArray<NSView *> *)rows {
    NSStackView *column = [NSStackView stackViewWithViews:rows];
    column.orientation = NSUserInterfaceLayoutOrientationVertical;
    column.alignment = NSLayoutAttributeLeading;
    column.spacing = 10;
    [column.widthAnchor constraintEqualToConstant:kSettingsColumnWidth].active = YES;
    // A row wider than the column was centered and lost its left margin.
    // Rows may not be squeezed: labels gave way first and vanished, instead
    // of the window growing to fit them.
    for (NSView *row in rows) {
        [row.widthAnchor constraintLessThanOrEqualToConstant:kSettingsColumnWidth].active = YES;
        [row setContentCompressionResistancePriority:NSLayoutPriorityRequired
                                      forOrientation:NSLayoutConstraintOrientationVertical];
    }
    return column;
}

- (NSView *)panelContent {
    self.gestureWarning = [self noteWithText:
        @"The ring menu is locked because macOS uses three fingers. Turn those gestures off or move them to four fingers."];
    self.gestureWarning.textColor = NSColor.systemOrangeColor;
    self.gestureSetupButton = [NSButton buttonWithTitle:@"Fix three-finger gestures" target:self
                                               action:@selector(presentGestureConflict:)];
    self.gestureSetupButton.refusesFirstResponder = YES;
    self.gestureSetupButton.focusRingType = NSFocusRingTypeNone;

    NSButton *grouping = [self checkbox:@"Tabs as one app" action:@selector(cardGroupingChanged:)
                                     on:atomic_load(&g_settingCardGrouping) == CardGroupingApps];
    NSButton *titles = [self checkbox:@"Titles" action:@selector(cardTitlesChanged:)
                                   on:atomic_load(&g_settingCardTitles) != CardTitlesNone];
    NSButton *ring = [self checkbox:@"Ring" action:@selector(ringLayoutChanged:)
                                 on:atomic_load(&g_settingRingLayout)];
    NSButton *thumbnails = [self checkbox:@"Window previews" action:@selector(thumbnailsChanged:)
                                       on:atomic_load(&g_settingThumbnails)];

    self.mouseButton = [self smallButton:@"Record mouse button" target:self action:@selector(learnMouseButton:)];
    [self refreshMouseActivationLabel];
    NSButton *quit = [self smallButton:@"Quit" target:NSApp action:@selector(terminate:)];
    self.mouseWarning = [self noteWithText:@""];
    self.mouseWarning.hidden = YES;
    self.mouseFixButton = [self smallButton:@"" target:self action:@selector(fixMouseInput:)];
    self.mouseFixButton.hidden = YES;
    NSStackView *actions = [NSStackView stackViewWithViews:@[self.mouseButton, quit]];
    actions.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    actions.alignment = NSLayoutAttributeCenterY;
    actions.spacing = 8;
    [quit setContentHuggingPriority:NSLayoutPriorityRequired
                      forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSButton *fourFingerShortcuts = [self checkbox:@"Shortcuts with 4 fingers" action:@selector(shortcutTriggerChanged:)
                                                on:atomic_load(&g_settingShortcutTrigger) != ShortcutTriggerNone];
    NSButton *startAtLogin = [self checkbox:@"Start at login" action:@selector(startAtLoginChanged:)
                                         on:settingBool(CFSTR("StartAtLogin"), YES)];

    NSStackView *stack = [self settingsColumn:@[self.gestureWarning, self.gestureSetupButton,
                                                titles, grouping, ring, thumbnails,
                                                fourFingerShortcuts, startAtLogin,
                                                actions, self.mouseWarning, self.mouseFixButton]];
    // The same gap between every row.
    stack.spacing = 10;
    CGFloat columnsWidth = kSettingsColumnWidth;
    // Margins as constraints on a container: the stack's own edgeInsets were
    // left out of fittingSize, so the window came out too small and clipped.
    NSView *content = [NSView new];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:content.topAnchor constant:20],
        [stack.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-20],
        [stack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:24],
        [stack.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-24],
        [stack.widthAnchor constraintEqualToConstant:columnsWidth],
    ]];
    return content;
}

- (void)fitWindow {
    if (!self.window) return;
    NSSize size = self.window.contentView.fittingSize;
    NSRect frame = [self.window frameRectForContentRect:NSMakeRect(0, 0, size.width, size.height)];
    NSRect old = self.window.frame;
    // Grow or shrink from the top edge so the title bar stays where it was.
    frame.origin = NSMakePoint(old.origin.x, NSMaxY(old) - frame.size.height);
    [self.window setFrame:frame display:YES];
}

- (void)centerWindow {
    NSScreen *screen = NSScreen.mainScreen ?: self.window.screen;
    if (!screen) return;
    NSRect visible = screen.visibleFrame;
    NSRect frame = self.window.frame;
    [self.window setFrameOrigin:NSMakePoint(round(NSMidX(visible) - frame.size.width / 2),
                                            round(NSMidY(visible) - frame.size.height / 2))];
}

- (void)togglePanel:(id)sender {
    (void)sender;
    if (self.window.isVisible) {
        [self.window performClose:nil];
        return;
    }
    if (!self.window) {
        self.window = [[SettingsWindow alloc] initWithContentRect:NSMakeRect(0, 0, 340, 600)
                                                        styleMask:NSWindowStyleMaskTitled |
                                                                  NSWindowStyleMaskClosable |
                                                                  NSWindowStyleMaskMiniaturizable
                                                          backing:NSBackingStoreBuffered
                                                            defer:NO];
        self.window.title = @"Touchpad Switcher";
        self.window.releasedWhenClosed = NO;
        // Its own place in Mission Control instead of a helper panel above
        // another app's window.
        self.window.collectionBehavior = NSWindowCollectionBehaviorManaged;
        self.window.contentView = [self panelContent];
        self.window.delegate = self;
        [NSNotificationCenter.defaultCenter addObserver:self
                                               selector:@selector(applicationResignedActive:)
                                                   name:NSApplicationDidResignActiveNotification
                                                 object:nil];
    }
    refreshSystemGestureConflicts();
    self.gestureWarning.hidden = !threeFingerSystemGesturesOn();
    self.gestureSetupButton.hidden = self.gestureWarning.hidden;
    [self fitWindow];
    [self centerWindow];
    // A regular app while the window is open: Dock icon, Cmd+Tab and Mission
    // Control. windowWillClose: returns to a menu bar app.
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    [self.window makeKeyAndOrderFront:nil];
    activateSelf();
    scanWindowsNow();
    // The policy change settles on the next turn of the run loop; activating
    // only before it left the window unfocused, so Esc and clicks elsewhere
    // never reached it.
    NSUInteger focusRequest=++self.focusRequest;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (!self.window.isVisible || self.focusRequest!=focusRequest) return;
        activateSelf();
        [self.window makeKeyAndOrderFront:nil];
    });
}

- (void)windowWillClose:(NSNotification *)notification {
    (void)notification;
    [self.mouseRecheckTimer invalidate];
    self.mouseRecheckTimer = nil;
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
}

// Podešavanja ostaju otvorena i kada druga aplikacija dobije fokus.
- (void)applicationResignedActive:(NSNotification *)notification {
    (void)notification;
}

- (void)cardTitlesChanged:(NSButton *)button {
    int mode = button.state == NSControlStateValueOn ? CardTitlesAll : CardTitlesNone;
    atomic_store(&g_settingCardTitles, mode);
    CFNumberRef value = CFNumberCreate(NULL, kCFNumberIntType, &mode);
    storeSetting(CFSTR("CardTitles"), value);
    CFRelease(value);
}

- (void)ringLayoutChanged:(NSButton *)button {
    BOOL on = button.state == NSControlStateValueOn;
    atomic_store(&g_settingRingLayout, on);
    storeSetting(CFSTR("RingLayout"), on ? kCFBooleanTrue : kCFBooleanFalse);
}

- (void)thumbnailsChanged:(NSButton *)button {
    BOOL on = button.state == NSControlStateValueOn;
    atomic_store(&g_settingThumbnails, on);
    storeSetting(CFSTR("ShowThumbnails"), on ? kCFBooleanTrue : kCFBooleanFalse);
    thumbnailsSettingChanged();
    if (on) scanWindowsNow();
}

- (void)cardGroupingChanged:(NSButton *)button {
    int grouping = button.state == NSControlStateValueOn ? CardGroupingApps : CardGroupingWindows;
    atomic_store(&g_settingCardGrouping, grouping);
    CFNumberRef value = CFNumberCreate(NULL, kCFNumberIntType, &grouping);
    storeSetting(CFSTR("CardGrouping"), value);
    CFRelease(value);
    scanWindowsNow();   // the next ring already shows the new cards
}

- (void)learnMouseButton:(NSButton *)button {
    (void)button;
    // Without the input filter nothing ever arrives, and the button used to
    // wait forever on "Press a mouse button…".
    MouseInputState state = g_mouseInputStateReader();
    MouseLearnBlock block = mouseLearnBlock(state);
    [self showMouseBlock:block];
    if (block != MouseLearnReady) {
        atomic_store(&g_mouseButtonLearning, false);
        [self refreshMouseActivationLabel];
        logDiagnosticEvent(@"mouse_learn_unavailable", @{@"reason": mouseLearnBlockName(block),
            @"tap": @(state.tapActive), @"accessibility": @(state.accessibility),
            @"inputMonitoring": @(state.inputMonitoring)});
        return;
    }
    atomic_store(&g_mouseButtonLearning, true);
    [self refreshMouseActivationLabel];
    NSUInteger request = ++self.mouseLearnRequest;
    NSTimeInterval seconds = g_mouseLearnTimeout;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self.mouseLearnRequest != request || !atomic_exchange(&g_mouseButtonLearning, false)) return;
        logDiagnosticEvent(@"mouse_learn_timeout", @{@"seconds": @(seconds), @"tap": @(mouseInputTapActive())});
        [self refreshMouseActivationLabel];
        [self showMouseNote:[NSString stringWithFormat:@"No button press arrived in %.0f s. If Logi Options+ or Karabiner remaps "
                             "that button, let it send a key and record the key.", seconds]
                    warning:NO fix:nil];
    });
}

- (void)shortcutTriggerChanged:(NSButton *)button {
    int mode=button.state==NSControlStateValueOn ? ShortcutTriggerFourFingers : ShortcutTriggerNone;
    atomic_store(&g_settingShortcutTrigger, mode);
    CFNumberRef value=CFNumberCreate(NULL, kCFNumberIntType, &mode);
    storeSetting(CFSTR("ShortcutTrigger"), value);
    CFRelease(value);
    if (atomic_load(&g_gestureActive)) applyShortcutSection();
}

- (void)startAtLoginChanged:(NSButton *)button {
    BOOL enabled = button.state == NSControlStateValueOn;
    NSError *error = nil;
    if (!syncLoginAgent(enabled, &error)) {
        button.state = enabled ? NSControlStateValueOff : NSControlStateValueOn;
        NSAlert *alert = [NSAlert new];
        alert.messageText = @"Start at login was not set up";
        alert.informativeText = error.localizedDescription ?: @"Check the permissions of the LaunchAgents folder.";
        [alert runModal];
        return;
    }
    storeSetting(CFSTR("StartAtLogin"), enabled ? kCFBooleanTrue : kCFBooleanFalse);
}
@end

SettingsMenu *g_settingsMenu;

RingEntry *settingsEntryIfVisible(void) {
    NSWindow *window=g_settingsMenu.window;
    if (!window.isVisible || window.isMiniaturized) return nil;
    RingEntry *entry=[RingEntry new];
    entry.isSettings=YES;
    entry.application=NSRunningApplication.currentApplication;
    entry.windowTitle=@"Touchpad Switcher Settings";
    entry.windowID=(CGWindowID)window.windowNumber;
    entry.windowBounds=NSRectToCGRect(window.frame);
    entry.icon=NSApp.applicationIconImage;
    NSView *content=window.contentView;
    NSBitmapImageRep *bitmap=[content bitmapImageRepForCachingDisplayInRect:content.bounds];
    [content cacheDisplayInRect:content.bounds toBitmapImageRep:bitmap];
    entry.thumbnailData=[bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    return entry;
}

// Opens the settings window, or brings it forward when it is already open.
void raiseSettingsWindow(void) {
    [g_settingsMenu applicationShouldHandleReopen:NSApp hasVisibleWindows:g_settingsMenu.window.isVisible];
}



// A window pick must release our regular settings app's focus. Invalidate the
// deferred activation too, so an older open request cannot steal focus back.
void yieldSettingsFocus(void) {
    g_settingsMenu.focusRequest++;
    if (NSApp.isActive) [NSApp deactivate];
}
