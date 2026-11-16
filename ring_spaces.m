// Mission Control desktops (Spaces), split out of touchpad_ring_test.m.
#import "ring_spaces.h"
#include <dlfcn.h>

typedef int CGSConnectionID;
extern CGSConnectionID CGSMainConnectionID(void);

typedef CFArrayRef (*CopyManagedDisplaySpacesFunction)(int connection);

CopySpacesForWindowsFunction copySpacesForWindows(void) {
    static CopySpacesForWindowsFunction function;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY);
        function = (CopySpacesForWindowsFunction)dlsym(RTLD_DEFAULT, "SLSCopySpacesForWindows");
    });
    return function;
}

static CopyManagedDisplaySpacesFunction copyManagedDisplaySpaces(void) {
    static CopyManagedDisplaySpacesFunction function;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY);
        function = (CopyManagedDisplaySpacesFunction)dlsym(RTLD_DEFAULT, "SLSCopyManagedDisplaySpaces");
    });
    return function;
}

// Space id of one window. Empty result means the window is not on a desktop
// (a helper surface). Several windows at once return the set of spaces, not
// one id per window, so this stays a single-window call.
uint64_t spaceIDForWindow(CGWindowID windowID) {
    CopySpacesForWindowsFunction copySpaces = copySpacesForWindows();
    if (!copySpaces || windowID == kCGNullWindowID) return 0;
    NSNumber *boxed = @(windowID);
    const void *pointer = (__bridge const void *)boxed;
    CFArrayRef windows = CFArrayCreate(NULL, &pointer, 1, &kCFTypeArrayCallBacks);
    CFArrayRef spaces = copySpaces(CGSMainConnectionID(), 7, windows);
    uint64_t spaceID = 0;
    if (spaces && CFArrayGetCount(spaces) > 0) {
        CFTypeRef value = CFArrayGetValueAtIndex(spaces, 0);
        if (value && CFGetTypeID(value) == CFNumberGetTypeID()) {
            CFNumberGetValue(value, kCFNumberSInt64Type, &spaceID);
        }
    }
    if (spaces) CFRelease(spaces);
    CFRelease(windows);
    return spaceID;
}

static void collectActiveSpaceIDs(id value, NSMutableSet<NSNumber *> *spaceIDs) {
    if ([value isKindOfClass:[NSArray class]]) {
        for (id item in (NSArray *)value) collectActiveSpaceIDs(item, spaceIDs);
        return;
    }
    if (![value isKindOfClass:[NSDictionary class]]) return;
    NSDictionary *info = value;
    NSDictionary *current = info[@"Current Space"];
    if ([current isKindOfClass:[NSDictionary class]] && current[@"id64"]) {
        [spaceIDs addObject:current[@"id64"]];
    }
    for (id child in info.allValues) {
        if ([child isKindOfClass:[NSArray class]] || [child isKindOfClass:[NSDictionary class]]) {
            collectActiveSpaceIDs(child, spaceIDs);
        }
    }
}

NSSet<NSNumber *> *activeSpaceIDs(void) {
    CopyManagedDisplaySpacesFunction copySpaces = copyManagedDisplaySpaces();
    if (!copySpaces) return [NSSet set];
    CFArrayRef displays = copySpaces(CGSMainConnectionID());
    if (!displays) return [NSSet set];
    NSMutableSet<NSNumber *> *spaceIDs = [NSMutableSet set];
    collectActiveSpaceIDs((__bridge NSArray *)displays, spaceIDs);
    CFRelease(displays);
    return spaceIDs;
}
