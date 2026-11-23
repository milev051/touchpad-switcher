// A quick tap of the menu trigger (three fingers, mouse button or key)
// switches to the previous app, like one press of Cmd+Tab. A slower press
// keeps the menu: releasing it in the center is still the X (no pick).
#import <Cocoa/Cocoa.h>

// Press shorter than this, with no card picked, is a quick tap.
extern const uint64_t kRingQuickTapMaxNanos;

// Pure decision, tested in `make test`. selection is the card under the
// pointer at release (-1 = center); shortcutsShown is the four-finger menu.
BOOL ringIsQuickTap(uint64_t pressNanos, NSInteger selection, BOOL shortcutsShown, BOOL pageChanged);

// Keeps the order in which apps became active (this app is skipped).
void RingRecentAppsStart(void);
// The app that was active before the current one, or nil.
NSRunningApplication *RingPreviousApplication(void);
