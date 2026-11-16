// Mission Control desktops (Spaces) through private SkyLight calls, used by
// the window scan and when raising a picked window.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

typedef CFArrayRef (*CopySpacesForWindowsFunction)(int connection, int selector, CFArrayRef windows);

// NULL when SkyLight does not offer SLSCopySpacesForWindows.
CopySpacesForWindowsFunction copySpacesForWindows(void);
// Space id of one window; 0 when it is not on a desktop or unknown.
uint64_t spaceIDForWindow(CGWindowID windowID);
// The desktops currently shown, one per display.
NSSet<NSNumber *> *activeSpaceIDs(void);
