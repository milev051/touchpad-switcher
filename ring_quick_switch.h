// A quick tap of the menu trigger (three fingers, mouse button or key)
// switches to the previous app, like one press of Cmd+Tab. A slower press
// keeps the menu: releasing it in the center is still the X (no pick).
#import <Cocoa/Cocoa.h>

// Press shorter than this, with no card picked, is a quick tap.
extern const uint64_t kRingQuickTapMaxNanos;
// Motion that shows the menu before the press is long enough, in trackpad
// widths (a mouse moves 1000 points per width): about a third of the way to
// the cards of the ring and a third of a grid cell.
extern const double kRingRevealTravel;

// Pure decisions, tested in `make test`. travel is the straight distance the
// fingers or the cursor moved since the press; selection is the card under
// the pointer (-1 = center); shortcutsShown is the four-finger menu.
BOOL ringIsQuickTap(uint64_t pressNanos, double travel, NSInteger selection,
                    BOOL shortcutsShown, BOOL pageChanged);
// The menu is drawn only once the press is not a tap any more.
BOOL ringShouldRevealMenu(uint64_t pressNanos, double travel, NSInteger selection,
                          BOOL shortcutsShown);

// Keeps the order in which apps became active (this app is skipped).
void RingRecentAppsStart(void);
// The app that was active before the current one, or nil.
NSRunningApplication *RingPreviousApplication(void);
