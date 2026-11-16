// Accessibility notice: one line, Open Settings and Later.
#import "ring_accessibility_notice.h"
#import "ring_shared.h"
#import "ring_settings.h"

static NSString *const kNoticeShownKey = @"AccessibilityNoticeShown";
static const NSTimeInterval kOneDay = 24 * 60 * 60;
static NSPanel *s_window;

BOOL accessibilityNoticeDue(BOOL trusted, NSTimeInterval now, NSTimeInterval lastShown) {
    return !trusted && (lastShown <= 0 || now - lastShown >= kOneDay || now < lastShown);
}

NSPanel *accessibilityNoticeWindow(void) { return s_window; }

@interface RingAccessibilityNotice : NSObject
@end

@implementation RingAccessibilityNotice
+ (instancetype)shared {
    static RingAccessibilityNotice *notice;
    if (!notice) notice = [RingAccessibilityNotice new];
    return notice;
}
- (void)openSettings:(id)sender {
    (void)sender;
    // Puts the app in the list, so the user only flips it on. On macOS 27
    // the pane is called Device Control and Data Access; this URL opens it.
    AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{(__bridge id)kAXTrustedCheckOptionPrompt: @NO});
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:
        @"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"]];
    [s_window orderOut:nil];
}
- (void)later:(id)sender {
    (void)sender;
    [s_window orderOut:nil];
}
@end

static NSPanel *buildNoticeWindow(void) {
    RingAccessibilityNotice *target = [RingAccessibilityNotice shared];
    NSPanel *window = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 320, 120)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskNonactivatingPanel
        backing:NSBackingStoreBuffered defer:NO];
    window.title = @"Touchpad Switcher";
    window.releasedWhenClosed = NO;
    window.hidesOnDeactivate = NO;
    window.level = NSFloatingWindowLevel;
    window.collectionBehavior = NSWindowCollectionBehaviorMoveToActiveSpace;
    NSTextField *heading = [NSTextField labelWithString:@"Accessibility is off"];
    heading.font = [NSFont systemFontOfSize:17 weight:NSFontWeightSemibold];
    NSTextField *text = [NSTextField labelWithString:@"Terminal and Finder tabs need it. Reopen the app after."];
    NSButton *open = [NSButton buttonWithTitle:@"Open Settings" target:target action:@selector(openSettings:)];
    open.keyEquivalent = @"\r";
    NSButton *later = [NSButton buttonWithTitle:@"Later" target:target action:@selector(later:)];
    NSStackView *controls = [NSStackView stackViewWithViews:@[open, later]];
    controls.spacing = 12;
    NSStackView *stack = [NSStackView stackViewWithViews:@[heading, text, controls]];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    NSView *content = [NSView new];
    [content addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:24],
        [stack.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-24],
        [stack.topAnchor constraintEqualToAnchor:content.topAnchor constant:24],
        [stack.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-24],
    ]];
    window.contentView = content;
    [window setContentSize:content.fittingSize];
    return window;
}

void showAccessibilityNotice(void) {
    if (!s_window) s_window = buildNoticeWindow();
    [s_window center];
    // Shown without activating the app, so the window in front keeps focus.
    [s_window orderFrontRegardless];
}

static NSTimeInterval lastNoticeTime(void) {
    NSNumber *value = CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)kNoticeShownKey, kSettingsID));
    return [value isKindOfClass:NSNumber.class] ? value.doubleValue : 0;
}

void offerAccessibilityPermission(BOOL (^busy)(void), void (^onShown)(void)) {
    if (!accessibilityNoticeDue(AXIsProcessTrusted(), NSDate.date.timeIntervalSince1970, lastNoticeTime())) return;
    // Never on top of a gesture or the open ring: try again shortly.
    if (busy && busy()) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            offerAccessibilityPermission(busy, onShown);
        });
        return;
    }
    storeSetting((__bridge CFStringRef)kNoticeShownKey, (__bridge CFNumberRef)@(NSDate.date.timeIntervalSince1970));
    showAccessibilityNotice();
    if (onShown) onShown();
}
