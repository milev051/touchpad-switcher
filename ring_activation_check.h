// After a pick, decides whether the card's window really came to the front.
// The decision is a pure function over a recorded state, so it is tested in
// `make test`; the state itself is read without Accessibility (CG window list
// and Chrome's AppleScript).
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

typedef NS_ENUM(NSInteger, RingActivationOutcome) {
    RingActivationSucceeded,
    RingActivationFailed,      // logged as activation_failed
    RingActivationUnverified,  // logged as activation_unverified with a reason
};

// -1 unknown (not asked or not readable), 0 no, 1 yes.
typedef struct {
    BOOL targetAppFront;          // the card's app is the frontmost app
    BOOL targetWindowExists;      // the window server still has the card's window
    CGWindowID targetWindow;
    CGWindowID frontWindow;       // front normal window of the front app, 0 = none found
    BOOL isChromeTab;
    NSInteger chromeFrontIsTarget; // Chrome's window 1 is the tab's window
    NSInteger chromeTabActive;     // the tab is the active tab of its window
} RingActivationState;

// reason is a short code for the log (nil when it succeeded).
RingActivationOutcome ringActivationOutcome(RingActivationState state, NSString **reason);

// The front normal window of pid from the on-screen window list (front to
// back), layer 0, at least 100x60 and visible. Works without Accessibility.
CGWindowID ringFrontWindowOfApp(pid_t pid);
// YES while the window server still knows the window (on any Space).
BOOL ringWindowExists(CGWindowID windowID);
