// A small window offered when the app runs without Accessibility, which it
// needs for tabs in Terminal and Finder. Shown at most once a day.
#import <Cocoa/Cocoa.h>

// YES when the notice may be shown: no permission and the last notice was
// at least a day ago. now and lastShown are seconds since 1970; 0 = never.
BOOL accessibilityNoticeDue(BOOL trusted, NSTimeInterval now, NSTimeInterval lastShown);
// Shows the notice when busy() says no gesture or ring is open, unless it was
// shown in the last day. onShown runs when it appears (for the event log).
void offerAccessibilityPermission(BOOL (^busy)(void), void (^onShown)(void));
// The window, for the layout preview's checks; nil until shown.
NSPanel *accessibilityNoticeWindow(void);
// Builds and shows the window now (layout preview).
void showAccessibilityNotice(void);
