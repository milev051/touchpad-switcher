// The list of open windows and tabs that becomes the cards, split out of
// touchpad_ring_test.m. Window presence comes from CGWindowList; Chrome tabs
// from AppleScript; other tabs and exact window ids from Accessibility.
#import "ring_shared.h"
#import "ring_window_source.h"

// Builds the cards for every open window and tab, sorted by app and title.
// Applies the Finder tabs and "Tabs as one app" settings.
NSArray<RingEntry *> *collectOpenWindows(void);
// The same scan over any source; tests pass a recorded snapshot.
NSArray<RingEntry *> *collectOpenWindowsFrom(id<RingWindowSource> source);

// Diagnostics only (layout preview --dump-windows). Without Screen Recording
// CG hides window titles, which changes which untitled-surface rules apply;
// --assume-titles gives every CG window a title to see the list the installed
// app (which has titles) would build.
extern BOOL g_assumeWindowTitlesForDiagnostics;
// --no-ax: the installed app often runs without Accessibility, so every
// non-Chrome window comes from the CG fallback alone.
extern BOOL g_ignoreAccessibilityForDiagnostics;

// Defined in touchpad_ring_test.m.
NSString *axStringAttribute(AXUIElementRef element, CFStringRef attribute);
NSString *visibleTabTitle(NSString *title);
// Chrome tab rows of one process from AppleScript. nil: Chrome did not answer;
// empty: Chrome has no open windows.
NSArray<NSDictionary *> *fetchChromeTabRows(pid_t pid);
// Title of one Chrome AppleScript tab record ("name", older Chrome "title").
NSString *chromeTabRecordTitle(NSDictionary *record);
NSArray<RingEntry *> *reconcileChromeEntries(NSArray<RingEntry *> *entries, NSSet<NSString *> *openTabs);
