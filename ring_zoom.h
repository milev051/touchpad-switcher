// After a pick, move the cursor to the picked window when it is on another
// physical display. Main thread only.

#import <Cocoa/Cocoa.h>

// After activation, move the cursor to the picked window only when it is on a
// different physical display. The cursor stays put if the user moved it.
void RingZoomFollowWindowOnOtherDisplay(CGWindowID windowID, CGPoint gestureStart);
