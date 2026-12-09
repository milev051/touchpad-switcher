// Experimental three-finger radial window switcher.
// A deliberate movement selects a window direction; lifting all three fingers activates it.

#import <Cocoa/Cocoa.h>
#import <ScriptingBridge/ScriptingBridge.h>
#import <ApplicationServices/ApplicationServices.h>
#import <CoreFoundation/CoreFoundation.h>
#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>
#import "ring_favicons.h"
#import "ring_update.h"
#import "ring_zoom.h"
#import "ring_window_events.h"
#import "ring_shared.h"
#import "ring_settings.h"
#import "ring_test_recording.h"
#import "ring_spaces.h"
#import "ring_windows.h"
#import "ring_accessibility_notice.h"
#import "ring_activation_check.h"
#import "ring_quick_switch.h"
#import "ring_drag.h"
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#include <math.h>
#include <float.h>
#include <os/lock.h>
#include <signal.h>
#include <stdatomic.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/file.h>
#include <libproc.h>
#include <pthread.h>
#include <dlfcn.h>

typedef struct { float x, y; } MTPoint;
typedef struct { MTPoint position, velocity; } MTVector;
typedef enum {
    MTTouchStateNotTracking = 0,
    MTTouchStateStartInRange = 1,
    MTTouchStateHoverInRange = 2,
    MTTouchStateMakeTouch = 3,
    MTTouchStateTouching = 4,
    MTTouchStateBreakTouch = 5,
    MTTouchStateLingerInRange = 6,
    MTTouchStateOutOfRange = 7
} MTTouchState;
typedef struct {
    int32_t frame;
    double timestamp;
    int32_t pathIndex;
    MTTouchState state;
    int32_t fingerID;
    int32_t handID;
    MTVector normalizedVector;
    float zTotal;
    int32_t field9;
    float angle;
    float majorAxis;
    float minorAxis;
    MTVector absoluteVector;
    int32_t field14;
    int32_t field15;
    float zDensity;
} MTTouch;

typedef void *MTDeviceRef;
typedef int (*MTContactCallbackFunction)(MTDeviceRef, MTTouch *, int, double, int);
extern CFMutableArrayRef MTDeviceCreateList(void);
extern void MTRegisterContactFrameCallback(MTDeviceRef, MTContactCallbackFunction);
extern void MTDeviceStart(MTDeviceRef, int);
extern void MTDeviceStop(MTDeviceRef);
extern void MTUnregisterContactFrameCallback(MTDeviceRef, MTContactCallbackFunction);
extern int MTDeviceGetSensorSurfaceDimensions(MTDeviceRef, int *width, int *height);
// Blur behind a window with an exact radius (used by iTerm2). The public
// NSVisualEffectView blur has a fixed strength.
typedef int CGSConnectionID;
extern CGSConnectionID CGSMainConnectionID(void);
extern CGError CGSSetWindowBackgroundBlurRadius(CGSConnectionID connection, NSInteger windowNumber, int radius);

#pragma mark - Card model

@implementation RingEntry
@end

static NSString *chromeDisplayTitle(RingEntry *entry);
static NSString *youtubeVideoIDFromURL(NSString *urlString);
static NSString *cardLabelText(RingEntry *entry);
static void drawCardLabel(NSString *text, NSRect cardRect, BOOL truncateMiddle, CGFloat leading);
static CGFloat drawCardBadgeIcon(RingEntry *entry, NSRect cardRect);
static NSImage *resolvedThumbnail(RingEntry *entry);
static void applyThumbnailDataToEntry(RingEntry *entry, NSData *data);
static void releaseDecodedThumbnails(void);
static NSString *tabThumbnailKey(RingEntry *entry);
static BOOL ensureChromeAutomation(BOOL askUser);
static void schedulePendingThumbnailCapture(NSArray<RingEntry *> *entries);
static void scheduleChromeBackgroundPrefetch(NSArray<RingEntry *> *entries);
static void refreshThumbnailsNow(pid_t onlyPID, NSTimeInterval minAge);
static void loadHiddenChromeTabs(uint64_t generation);
void scanWindowsNow(void);
static void noteChromeSelectionChanges(NSArray<RingEntry *> *entries);
_Atomic(NSUInteger) g_systemGestureConflicts = 0;
void refreshSystemGestureConflicts(void);
static void requestGestureConflictNotice(void);
static void cancelGestureForSystemConflict(void);

#pragma mark - Ring view and card layout

@interface RingView : NSView
@property(nonatomic, copy) NSArray<RingEntry *> *entries;
@property(nonatomic) NSInteger selectedIndex;
@property(nonatomic) NSPoint anchorPoint;
@property(nonatomic) CGFloat ringRadius;
@property(nonatomic) CGFloat ringRadiusY;
@property(nonatomic, strong) NSArray<NSValue *> *layoutRects;
@property(nonatomic, strong) NSArray<RingEntry *> *layoutEntries;
@property(nonatomic) NSSize layoutSize;
@property(nonatomic, strong) NSArray<NSNumber *> *layoutThumbnailShapes;
@property(nonatomic) NSUInteger layoutAdornmentFlags;
@property(nonatomic, weak) NSView *glowView;
@property(nonatomic) NSPoint lastPointer;
@property(nonatomic) NSPoint glowMotion;
@property(nonatomic, strong) NSMutableArray<CALayer *> *cardLayers;
@property(nonatomic, strong) CALayer *hubLayer;
@property(nonatomic, strong) RingEntry *currentEntry;
- (void)movePointerTo:(NSPoint)ringPoint;
- (void)resetSelectionVisuals;
- (NSRect)thumbnailScreenRectForEntry:(RingEntry *)entry;
@end

// Light in the direction of the fingers. It sits under the cards, reaches the
// edge of the screen and follows the finger direction smoothly, while the
// card selection moves in steps.
@interface SectorGlowView : NSView
- (void)pointAt:(CGFloat)angle width:(CGFloat)width center:(NSPoint)center;
- (void)pointBlobAt:(NSPoint)center motion:(NSPoint)motion radius:(CGFloat)radius;
- (void)hideAnimated:(BOOL)animated;
@end

// Šira centralna zona poništava izbor. Različita granica pri izlasku
// sprečava treperenje izbora kada se prsti zadrže blizu sredine.
static const double kPointerDeadZone = 0.22;
static const double kPointerSelectZone = 0.28;
// Half the size of the center area in points: the selected app's icon lives
// there, and the light starts from it.
static const CGFloat kHubRadius = 56.0;
// The pointer stays inside the ring of cards; only its direction matters.
static const double kPointerReach = 0.80;

_Atomic(int) g_settingCardTitles = CardTitlesNone;
_Atomic(bool) g_settingFinderTabsOneCard = false;
_Atomic(int) g_settingCardGrouping = CardGroupingWindows;
_Atomic(int) g_settingShortcutTrigger = ShortcutTriggerFourFingers;
_Atomic(bool) g_settingHideMenuIcon = false;
_Atomic(bool) g_settingShowSiteIcons = true;   // site icons for the center and icon-only cards
_Atomic(bool) g_settingShowAppIcons = false;   // small icon on window pictures: off, no setting
_Atomic(bool) g_settingThumbnails = true;     // window pictures on the cards
_Atomic(int) g_settingBlurRadius = 20;   // 0 turns the blur off
_Atomic(int) g_settingBackdropZoom = 5;  // percentage beyond screen size
_Atomic(bool) g_settingCurrentWindowInCenter = false;
_Atomic(int) g_settingMouseButton = -1;
_Atomic(int) g_settingHighlightColor = HighlightWhite;
_Atomic(bool) g_settingShowLight = true;   // light in the direction of the fingers
_Atomic(bool) g_settingRingLayout = true;   // off: cards in a grid
_Atomic(int) g_settingBackdropDimming = 50;   // percent
NSColor *g_backdropColor;                     // main thread; nil is near black
static NSColor *ringHighlightColor(void) {
    if (atomic_load(&g_settingHighlightColor) == HighlightWhite) return [NSColor colorWithSRGBRed:1 green:1 blue:1 alpha:1];
    return [NSColor.controlAccentColor colorUsingColorSpace:NSColorSpace.sRGBColorSpace] ?: NSColor.systemBlueColor;
}
BOOL g_replacedRunningInstance = NO;

static BOOL shouldDrawCardLabel(RingEntry *entry) {
    if (entry.isShortcut) return YES;
    int mode = atomic_load(&g_settingCardTitles);
    if (mode == CardTitlesNone) return NO;
    if (mode == CardTitlesAll) return YES;
    NSString *bundleID = entry.application.bundleIdentifier;
    return [bundleID isEqualToString:@"com.apple.finder"] || [bundleID isEqualToString:@"com.google.Chrome"];
}

@implementation RingView (InputShield)
- (void)scrollWheel:(NSEvent *)event { (void)event; }
- (void)mouseDown:(NSEvent *)event { (void)event; }
- (void)mouseUp:(NSEvent *)event { (void)event; }
- (void)mouseDragged:(NSEvent *)event { (void)event; }
- (void)rightMouseDown:(NSEvent *)event { (void)event; }
- (void)rightMouseUp:(NSEvent *)event { (void)event; }
- (void)rightMouseDragged:(NSEvent *)event { (void)event; }
- (void)otherMouseDown:(NSEvent *)event { (void)event; }
- (void)otherMouseUp:(NSEvent *)event { (void)event; }
- (void)otherMouseDragged:(NSEvent *)event { (void)event; }
@end

static const CGFloat kSelectedCardScale = 1.20;
// I izbor po smeru prati elipsu koja je izračunata za trenutne prozore.
static _Atomic(double) g_layoutAxisRatio = 1.0;
static _Atomic(double) g_layoutCardAngles[512];
static _Atomic(NSUInteger) g_layoutAngleCount = 0;
static CGFloat cardFooterHeight(CGFloat width) {
    if (atomic_load(&g_settingCardTitles)==CardTitlesNone)
        return MIN(56.0,MAX(24.0,width*0.15))*0.40+4;
    return MAX(26.0,width*0.14);
}

// Elipsa sabija prazninu po visini kada su snimci pretežno horizontalni.
static void ringEllipseRadii(NSUInteger count, CGFloat baseRadius, CGFloat *outRadiusX, CGFloat *outRadiusY) {
    if (outRadiusX) *outRadiusX = baseRadius;
    if (outRadiusY) *outRadiusY = baseRadius * atomic_load(&g_layoutAxisRatio);
}

static CGFloat rawItemAngle(NSInteger i, NSUInteger count) {
    return count ? (CGFloat)M_PI_2 - (CGFloat)(2.0 * M_PI * i / count) : 0;
}

// Najkraći razmak između ivica dva pravougaonika, uključujući dijagonalu.
static CGFloat rectangleGap(NSPoint a, NSSize sa, NSPoint b, NSSize sb) {
    return hypot(MAX(0, fabs(a.x - b.x) - (sa.width + sb.width) / 2),
                 MAX(0, fabs(a.y - b.y) - (sa.height + sb.height) / 2));
}

// Samo jedna kartica može biti uvećana. Za svaku osu čuva se prostor
// za veći od oba moguća izbora, umesto za dva istovremena zooma.
static CGFloat zoomReservedPairGap(NSPoint a, NSSize scaledA, NSPoint b, NSSize scaledB) {
    CGFloat halfX=MAX(scaledA.width+scaledB.width/kSelectedCardScale,
                      scaledA.width/kSelectedCardScale+scaledB.width)/2;
    CGFloat halfY=MAX(scaledA.height+scaledB.height/kSelectedCardScale,
                      scaledA.height/kSelectedCardScale+scaledB.height)/2;
    return hypot(MAX(0,fabs(a.x-b.x)-halfX),MAX(0,fabs(a.y-b.y)-halfY));
}

static NSSize layoutCardSize(NSSize unit, CGFloat longSide) {
    CGFloat width = unit.width * longSide;
    return NSMakeSize(width, unit.height * longSide + cardFooterHeight(width));
}

static NSRect visibleCardRect(RingEntry *entry, NSRect card);

// Ikonice imaju stalnu veličinu; slobodan ekran ne rasteže prsten.
static NSArray<NSValue *> *compactIconLayout(NSUInteger count, NSSize screen,
                                            CGFloat *outX, CGFloat *outY) {
    CGFloat side = 96, radius = 0;
    NSSize size = NSZeroSize;
    for (;;) {
        size = layoutCardSize(NSMakeSize(1, 1), side);
        NSSize scaled = NSMakeSize(size.width*kSelectedCardScale, size.height*kSelectedCardScale);
        radius = kHubRadius;
        for (;;) {
            BOOL clear = YES;
            for (NSUInteger i=0; i<count && clear; i++) {
                CGFloat angle = rawItemAngle(i, count);
                NSPoint a = NSMakePoint(cos(angle)*radius, sin(angle)*radius);
                clear = rectangleGap(a, scaled, NSZeroPoint, NSMakeSize(kHubRadius*2,kHubRadius*2)) >= 30;
                for (NSUInteger j=0; j<i && clear; j++) {
                    CGFloat other = rawItemAngle(j, count);
                    NSPoint b = NSMakePoint(cos(other)*radius, sin(other)*radius);
                    clear = zoomReservedPairGap(a, scaled, b, scaled) >= 24;
                }
            }
            if (clear) break;
            radius += 1;
        }
        BOOL fits = YES;
        for (NSUInteger i=0; i<count; i++) {
            CGFloat angle = rawItemAngle(i, count);
            fits &= fabs(cos(angle)*radius)+scaled.width/2 <= screen.width/2-26 &&
                    fabs(sin(angle)*radius)+scaled.height/2 <= screen.height/2-26;
        }
        if (fits || side <= 48) break;
        side -= 4;
    }
    NSMutableArray *rects = [NSMutableArray arrayWithCapacity:count];
    for (NSUInteger i=0; i<count; i++) {
        CGFloat angle = rawItemAngle(i, count);
        [rects addObject:[NSValue valueWithRect:NSMakeRect(screen.width/2+cos(angle)*radius-size.width/2,
            screen.height/2+sin(angle)*radius-size.height/2, size.width, size.height)]];
    }
    *outX = *outY = radius;
    return rects;
}

// Grid: cards in name order, row by row from the top, with the column count
// that gives the largest cards. The last row is centered.
static const CGFloat kGridSelectedScale = 1.08;
static const double kGridTravelPerCell = 0.035;
static _Atomic(int) g_gridColumns = 1;
static double g_gridX = 0, g_gridY = 0;   // cursor in cells, row 0 at the top
static _Atomic(bool) g_gridReady = false;
static _Atomic(double) g_gridOriginX=0, g_gridOriginY=0, g_gridStepX=1, g_gridStepY=1;
static _Atomic(double) g_gridScreenWidth=1, g_gridScreenHeight=1;

static BOOL gridLayoutOn(void) { return !atomic_load(&g_settingRingLayout); }

static void gridShape(NSInteger count, NSInteger *cols, NSInteger *rows) {
    NSInteger c = MAX(1, MIN(count, (NSInteger)atomic_load(&g_gridColumns)));
    *cols = c;
    *rows = MAX(1, (count + c - 1) / c);
}

static void gridCellOfIndex(NSInteger index, NSInteger count, double *x, double *y) {
    NSInteger cols, rows;
    gridShape(count, &cols, &rows);
    NSInteger row = index / cols, col = index % cols;
    NSInteger inRow = row == rows - 1 ? count - row * cols : cols;
    *x = col + (cols - inRow) / 2.0;
    *y = row;
}

static NSInteger gridIndexAt(double x, double y, NSInteger count) {
    if (count<=0) return -1;
    NSInteger best=0;
    double distance=DBL_MAX;
    for (NSInteger i=0;i<count;i++) {
        double cx,cy; gridCellOfIndex(i,count,&cx,&cy);
        double d=hypot((x-cx)*atomic_load(&g_gridStepX), (y-cy)*atomic_load(&g_gridStepY));
        if (d<distance) { distance=d; best=i; }
    }
    return best;
}

static void snapGridCursor(NSInteger index, NSInteger count) {
    if (count <= 0) return;
    if (index < 0 || index >= count) index = 0;
    gridCellOfIndex(index, count, &g_gridX, &g_gridY);
    atomic_store(&g_gridReady, true);
}

static NSArray<NSValue *> *gridCardLayout(NSArray<RingEntry *> *entries, NSSize screen) {
    NSInteger count = (NSInteger)entries.count;
    BOOL thumbnails = atomic_load(&g_settingThumbnails);
    NSSize *units = calloc((size_t)count, sizeof(NSSize));
    for (NSInteger i = 0; i < count; i++) {
        NSSize size = thumbnails ? resolvedThumbnail(entries[i]).size : NSZeroSize;
        CGFloat longest = MAX(size.width, size.height);
        units[i] = longest > 0 ? NSMakeSize(size.width / longest, size.height / longest)
                               : (thumbnails ? NSMakeSize(1, 0.62) : NSMakeSize(1, 1));
    }
    const CGFloat margin = 48, gap = 18;
    NSInteger bestCols = 1;
    CGFloat bestArea = -1, bestW = 0, bestH = 0;
    for (NSInteger cols = 1; cols <= count; cols++) {
        NSInteger rows = (count + cols - 1) / cols;
        if (cols > 1 && (cols - 1) * rows >= count) continue;   // same rows, fewer columns fit
        CGFloat w = (screen.width - margin * 2 - gap * (cols - 1)) / cols;
        CGFloat h = (screen.height - margin * 2 - gap * (rows - 1)) / rows;
        w = MIN(w, screen.width * (thumbnails ? 0.42 : 0.12));
        h = MIN(h, screen.height * (thumbnails ? 0.55 : 0.2));
        if (w < 20 || h < 20) continue;
        CGFloat area = 0;
        for (NSInteger i = 0; i < count; i++) {
            CGFloat cw = w / kGridSelectedScale, ch = h / kGridSelectedScale;
            CGFloat side = MIN(cw / units[i].width, MAX(1, ch - cardFooterHeight(cw)) / units[i].height);
            area += side * units[i].width * side * units[i].height;
        }
        if (area > bestArea) { bestArea = area; bestCols = cols; bestW = w; bestH = h; }
    }
    atomic_store(&g_gridColumns, (int)bestCols);
    NSInteger rows = MAX(1, (count + bestCols - 1) / bestCols);
    CGFloat top = (screen.height + rows * bestH + (rows - 1) * gap) / 2;
    CGFloat left = (screen.width - (bestCols * bestW + (bestCols - 1) * gap)) / 2;
    atomic_store(&g_gridOriginX,left+bestW/2);
    atomic_store(&g_gridOriginY,top-bestH/2);
    atomic_store(&g_gridStepX,bestW+gap);
    atomic_store(&g_gridStepY,bestH+gap);
    atomic_store(&g_gridScreenWidth,screen.width);
    atomic_store(&g_gridScreenHeight,screen.height);
    NSMutableArray *rects = [NSMutableArray arrayWithCapacity:(NSUInteger)count];
    for (NSInteger i = 0; i < count; i++) {
        double cx, cy;
        gridCellOfIndex(i, count, &cx, &cy);
        NSPoint center = NSMakePoint(left + cx * (bestW + gap) + bestW / 2,
                                     top - cy * (bestH + gap) - bestH / 2);
        CGFloat cw = bestW / kGridSelectedScale, ch = bestH / kGridSelectedScale;
        CGFloat side = MIN(cw / units[i].width, MAX(1, ch - cardFooterHeight(cw)) / units[i].height);
        NSSize size = layoutCardSize(units[i], side);
        [rects addObject:[NSValue valueWithRect:NSMakeRect(center.x - size.width / 2, center.y - size.height / 2,
                                                           size.width, size.height)]];
    }
    free(units);
    return rects;
}

// Traži najkrupnije snimke i najkompaktniju elipsu bez sudara, sa prostorom
// za selekciju, susede i centralnu ikonicu. Računa se jednom po otvaranju.
static NSArray<NSValue *> *adaptiveCardLayout(NSArray<RingEntry *> *entries, NSSize screen,
                                             CGFloat *outX, CGFloat *outY) {
    NSUInteger count = entries.count;
    if (!count) { *outX = *outY = 0; return @[]; }
    if (!atomic_load(&g_settingThumbnails)) return compactIconLayout(count, screen, outX, outY);
    // Large displays can fit bigger thumbnails with slightly tighter spacing.
    CGFloat minimumCardGap = screen.width >= 1600 && screen.height >= 900 ? 16.0 : 24.0;
    NSSize *units = calloc(count, sizeof(NSSize));
    NSSize *sizes = calloc(count, sizeof(NSSize));
    NSPoint *directions = calloc(count, sizeof(NSPoint));
    for (NSUInteger i = 0; i < count; i++) {
        NSImage *image = resolvedThumbnail(entries[i]);
        NSSize size = image.size;
        CGFloat longest = MAX(size.width, size.height);
        units[i] = longest > 0 ? NSMakeSize(size.width / longest, size.height / longest) : NSMakeSize(0.28, 0.28);
        CGFloat angle = rawItemAngle(i, count);
        directions[i] = NSMakePoint(cos(angle), sin(angle));
    }
    CGFloat bestSize = 0, bestRadius = 0, bestRatio = 1, bestArea = CGFLOAT_MAX;
    for (int shape = 0; shape <= 36; shape++) {
        CGFloat ratio = 0.35 + shape * 0.05;
        // Veličinu ograničava slobodan prostor ekrana, umesto fiksnih 480 pt.
        CGFloat low = 0, high = MIN(screen.width, screen.height) * 0.85;
        CGFloat acceptedRadius = 0;
        for (int pass = 0; pass < 19; pass++) {
            CGFloat candidate = (low + high) / 2;
            CGFloat maximumRadius = CGFLOAT_MAX;
            for (NSUInteger i = 0; i < count; i++) {
                sizes[i] = layoutCardSize(units[i], candidate);
                sizes[i].width *= kSelectedCardScale;
                sizes[i].height *= kSelectedCardScale;
                CGFloat x = fabs(directions[i].x), y = fabs(directions[i].y) * ratio;
                if (x > 0.001) maximumRadius = MIN(maximumRadius, (screen.width / 2 - 44 - sizes[i].width / 2) / x);
                if (y > 0.001) maximumRadius = MIN(maximumRadius, (screen.height / 2 - 44 - sizes[i].height / 2) / y);
            }
            CGFloat minimumRadius = 0, upperRadius = MAX(0, maximumRadius);
            BOOL fits = maximumRadius > 0;
            // Binarna pretraga najmanjeg poluprečnika pri zadatoj veličini.
            for (int radiusPass = 0; radiusPass < 17; radiusPass++) {
                CGFloat radius = (minimumRadius + upperRadius) / 2;
                BOOL clear = YES;
                for (NSUInteger i = 0; i < count && clear; i++) {
                    NSPoint a = NSMakePoint(directions[i].x * radius, directions[i].y * radius * ratio);
                    clear = rectangleGap(a, sizes[i], NSZeroPoint, NSMakeSize(kHubRadius * 2, kHubRadius * 2)) >= 30;
                    for (NSUInteger j = i + 1; j < count && clear; j++) {
                        NSPoint b = NSMakePoint(directions[j].x * radius, directions[j].y * radius * ratio);
                        clear = zoomReservedPairGap(a, sizes[i], b, sizes[j]) >= minimumCardGap;
                    }
                }
                if (clear) upperRadius = radius;
                else minimumRadius = radius;
            }
            // Provera i na gornjoj granici sprečava prihvatanje nemogućeg rasporeda.
            for (NSUInteger i = 0; i < count && fits; i++) {
                NSPoint a = NSMakePoint(directions[i].x * upperRadius, directions[i].y * upperRadius * ratio);
                fits = rectangleGap(a, sizes[i], NSZeroPoint, NSMakeSize(kHubRadius * 2, kHubRadius * 2)) >= 29.99;
                for (NSUInteger j = i + 1; j < count && fits; j++) {
                    NSPoint b = NSMakePoint(directions[j].x * upperRadius, directions[j].y * upperRadius * ratio);
                    fits = zoomReservedPairGap(a, sizes[i], b, sizes[j]) >= minimumCardGap - 0.01;
                }
            }
            if (fits) { low = candidate; acceptedRadius = upperRadius; }
            else high = candidate;
        }
        CGFloat area = acceptedRadius * acceptedRadius * ratio;
        if (low > bestSize + 0.1 || (fabs(low - bestSize) <= 0.1 && area < bestArea)) {
            bestSize = low; bestRadius = acceptedRadius; bestRatio = ratio; bestArea = area;
        }
    }
    NSPoint *positions = calloc(count, sizeof(NSPoint));
    NSPoint *adjustments = calloc(count, sizeof(NSPoint));
    for (NSUInteger i = 0; i < count; i++) {
        sizes[i] = layoutCardSize(units[i], bestSize);
        positions[i] = NSMakePoint(directions[i].x * bestRadius, directions[i].y * bestRadius * bestRatio);
    }
    // Zatvara preostale praznine između suseda. Sile deluju po najkraćoj
    // liniji između ivica, umesto po rastojanju centara pravougaonika.
    for (int pass = 0; pass < 180; pass++) {
        memset(adjustments, 0, count * sizeof(NSPoint));
        for (NSUInteger i = 0; i < count; i++) {
            for (NSUInteger j = i + 1; j < count; j++) {
                CGFloat dx = positions[j].x - positions[i].x;
                CGFloat dy = positions[j].y - positions[i].y;
                CGFloat halfX = MAX(sizes[i].width*kSelectedCardScale+sizes[j].width,
                                    sizes[i].width+sizes[j].width*kSelectedCardScale)/2;
                CGFloat halfY = MAX(sizes[i].height*kSelectedCardScale+sizes[j].height,
                                    sizes[i].height+sizes[j].height*kSelectedCardScale)/2;
                CGFloat gapX = MAX(0, fabs(dx) - halfX), gapY = MAX(0, fabs(dy) - halfY);
                CGFloat distance = hypot(gapX, gapY);
                BOOL neighbors = j == i + 1 || (i == 0 && j == count - 1);
                CGFloat force = neighbors ? (distance - minimumCardGap) * 0.10
                                          : MIN(0, distance - minimumCardGap) * 0.20;
                CGFloat nx, ny;
                if (distance > 0.001) {
                    nx = copysign(gapX / distance, dx); ny = copysign(gapY / distance, dy);
                } else {
                    BOOL horizontal = halfX - fabs(dx) < halfY - fabs(dy);
                    nx = horizontal ? (dx >= 0 ? 1 : -1) : 0;
                    ny = horizontal ? 0 : (dy >= 0 ? 1 : -1);
                    force = -(minimumCardGap + MIN(halfX - fabs(dx), halfY - fabs(dy))) * 0.20;
                }
                adjustments[i].x += nx * force; adjustments[i].y += ny * force;
                adjustments[j].x -= nx * force; adjustments[j].y -= ny * force;
            }
        }
        for (NSUInteger i = 0; i < count; i++) {
            positions[i].x += adjustments[i].x;
            positions[i].y += adjustments[i].y;
            CGFloat halfX = sizes[i].width * kSelectedCardScale / 2 + kHubRadius;
            CGFloat halfY = sizes[i].height * kSelectedCardScale / 2 + kHubRadius;
            CGFloat gapX = MAX(0, fabs(positions[i].x) - halfX);
            CGFloat gapY = MAX(0, fabs(positions[i].y) - halfY);
            CGFloat distance = hypot(gapX, gapY);
            if (distance < 30) {
                if (distance > 0.001) {
                    positions[i].x += copysign(gapX / distance * (30-distance), positions[i].x);
                    positions[i].y += copysign(gapY / distance * (30-distance), positions[i].y);
                } else if (halfX - fabs(positions[i].x) < halfY - fabs(positions[i].y)) {
                    positions[i].x = copysign(halfX + 30, positions[i].x);
                } else {
                    positions[i].y = copysign(halfY + 30, positions[i].y);
                }
            }
            CGFloat limitX = MAX(0, screen.width/2 - 44 - sizes[i].width*kSelectedCardScale/2);
            CGFloat limitY = MAX(0, screen.height/2 - 44 - sizes[i].height*kSelectedCardScale/2);
            positions[i].x = MAX(-limitX, MIN(limitX, positions[i].x));
            positions[i].y = MAX(-limitY, MIN(limitY, positions[i].y));
        }
    }
    // Kompaktiranje se prihvata samo kada ostanu redosled, razmaci i rezerva
    // za susede. Složena kombinacija zadržava prethodno proverenu elipsu.
    BOOL compactFits = YES;
    for (NSUInteger i = 0; i < count && compactFits; i++) {
        NSSize scaled = NSMakeSize(sizes[i].width*kSelectedCardScale, sizes[i].height*kSelectedCardScale);
        compactFits = rectangleGap(positions[i], scaled, NSZeroPoint, NSMakeSize(kHubRadius*2,kHubRadius*2)) >= 28;
        if (count > 2) {
            NSPoint next = positions[(i+1)%count];
            CGFloat step = fmod(atan2(positions[i].y,positions[i].x)-atan2(next.y,next.x)+2*M_PI,2*M_PI);
            compactFits = compactFits && step > 0.02 && step < M_PI-0.02;
        }
        for (NSUInteger j = i+1; j < count && compactFits; j++) {
            NSSize other = NSMakeSize(sizes[j].width*kSelectedCardScale, sizes[j].height*kSelectedCardScale);
            compactFits = zoomReservedPairGap(positions[i],scaled,positions[j],other) >= minimumCardGap;
        }
    }
    if (!compactFits) for (NSUInteger i = 0; i < count; i++) {
        positions[i] = NSMakePoint(directions[i].x * bestRadius, directions[i].y * bestRadius * bestRatio);
    }
    // Posle sabijanja koristi preostale margine za uvećanje cele grupe.
    // Proporcije snimaka ostaju iste, a rezerva obuhvata zoom i pomeranje suseda.
    CGFloat expansionLow=1,expansionHigh=2;
    for (int pass=0;pass<18;pass++) {
        CGFloat scale=(expansionLow+expansionHigh)/2;
        NSRect envelope=NSMakeRect(-kHubRadius,-kHubRadius,kHubRadius*2,kHubRadius*2);
        NSRect visible=envelope;
        for (NSUInteger i=0;i<count;i++) {
            NSSize expanded=layoutCardSize(units[i],bestSize*scale);
            NSPoint center=NSMakePoint(positions[i].x*scale,positions[i].y*scale);
            NSRect card=NSMakeRect(center.x-expanded.width/2,center.y-expanded.height/2,expanded.width,expanded.height);
            visible=NSUnionRect(visible,visibleCardRect(entries[i],card));
            envelope=NSUnionRect(envelope,NSMakeRect(center.x-expanded.width*kSelectedCardScale/2,
                center.y-expanded.height*kSelectedCardScale/2,expanded.width*kSelectedCardScale,expanded.height*kSelectedCardScale));
        }
        BOOL fits=NSMinX(envelope)-NSMidX(visible)>=-screen.width/2+26 &&
                  NSMaxX(envelope)-NSMidX(visible)<=screen.width/2-26 &&
                  NSMinY(envelope)-NSMidY(visible)>=-screen.height/2+26 &&
                  NSMaxY(envelope)-NSMidY(visible)<=screen.height/2-26;
        if (fits) expansionLow=scale;
        else expansionHigh=scale;
    }
    for (NSUInteger i=0;i<count;i++) {
        positions[i].x*=expansionLow;
        positions[i].y*=expansionLow;
        sizes[i]=layoutCardSize(units[i],bestSize*expansionLow);
    }
    bestRadius*=expansionLow;
    NSMutableArray *rects = [NSMutableArray arrayWithCapacity:count];
    for (NSUInteger i = 0; i < count; i++) {
        NSSize size = sizes[i];
        NSPoint center = NSMakePoint(screen.width / 2 + positions[i].x, screen.height / 2 + positions[i].y);
        [rects addObject:[NSValue valueWithRect:NSMakeRect(center.x - size.width / 2,
                                                         center.y - size.height / 2, size.width, size.height)]];
    }
    free(positions); free(adjustments);
    free(units); free(sizes); free(directions);
    *outX = bestRadius; *outY = bestRadius * bestRatio;
    return rects;
}

// Najveći slobodan krug za centralnu ikonicu u srednjem delu rasporeda.
// Računaju se ivice sa rezervom za zoom, a ne prosek centara slika.
static CGFloat hubClearance(NSArray<NSValue *> *rects, NSPoint point) {
    CGFloat clearance = CGFLOAT_MAX;
    for (NSValue *value in rects) {
        NSRect rect = value.rectValue;
        NSSize size = NSMakeSize(NSWidth(rect)*kSelectedCardScale, NSHeight(rect)*kSelectedCardScale);
        clearance = MIN(clearance, rectangleGap(point, NSMakeSize(kHubRadius*2,kHubRadius*2),
            NSMakePoint(NSMidX(rect),NSMidY(rect)), size));
    }
    return clearance;
}

// Vidljiva površina kartice, bez prazne rezerve oko ikonice i naziva.
static NSRect visibleCardRect(RingEntry *entry, NSRect card) {
    CGFloat footer = cardFooterHeight(NSWidth(card));
    NSRect content = NSMakeRect(NSMinX(card), NSMinY(card)+footer,
                                NSWidth(card), MAX(1,NSHeight(card)-footer));
    NSImage *thumbnail = resolvedThumbnail(entry);
    NSRect visible;
    if (thumbnail.size.width>0 && thumbnail.size.height>0) {
        CGFloat fit = MIN(NSWidth(content)/thumbnail.size.width,NSHeight(content)/thumbnail.size.height);
        NSSize size = NSMakeSize(thumbnail.size.width*fit,thumbnail.size.height*fit);
        visible = NSMakeRect(NSMidX(content)-size.width/2,NSMidY(content)-size.height/2,size.width,size.height);
        BOOL badge = atomic_load(&g_settingShowAppIcons);
        if (badge && entry.icon) {
            CGFloat side = MIN(56.0,MAX(24.0,NSWidth(card)*0.15));
            visible = NSUnionRect(visible,NSMakeRect(NSMidX(content)-side/2,NSMinY(content)-side*0.40,side,side));
        }
    } else {
        CGFloat side = MIN(144.0,NSHeight(content)*0.85);
        visible = NSMakeRect(NSMidX(content)-side/2,NSMidY(content)-side/2,side,side);
    }
    if (shouldDrawCardLabel(entry) && cardLabelText(entry).length)
        visible = NSUnionRect(visible,NSMakeRect(NSMinX(card),NSMinY(card),NSWidth(card),16));
    return visible;
}

// Ujednačava razmake do vidljivih ivica, uz rezervu za uvećanje kartica.
static CGFloat hubGapVariation(NSArray<NSValue *> *visibleRects, NSPoint point) {
    CGFloat sum=0, squares=0;
    for (NSValue *value in visibleRects) {
        NSRect rect=value.rectValue;
        CGFloat gap=rectangleGap(point,NSMakeSize(kHubRadius*2,kHubRadius*2),
            NSMakePoint(NSMidX(rect),NSMidY(rect)),rect.size);
        sum+=gap;
        squares+=gap*gap;
    }
    CGFloat mean=sum/MAX(1,visibleRects.count);
    return sqrt(MAX(0,squares/MAX(1,visibleRects.count)-mean*mean));
}

static NSPoint balancedHubPoint(NSArray<RingEntry *> *entries, NSArray<NSValue *> *rects, NSSize screen) {
    NSPoint origin=NSMakePoint(screen.width/2,screen.height/2);
    if (rects.count<3) return origin;
    NSMutableArray *visible=[NSMutableArray arrayWithCapacity:rects.count];
    NSRect group=NSZeroRect;
    for (NSUInteger i=0;i<rects.count;i++) {
        NSRect rect=visibleCardRect(entries[i],rects[i].rectValue);
        [visible addObject:[NSValue valueWithRect:rect]];
        group=i ? NSUnionRect(group,rect) : rect;
    }
    // The hub sits in the middle of the cards, so it looks centered even when
    // their gaps differ. Only a card too close to it moves it elsewhere.
    NSPoint middle=NSMakePoint(NSMidX(group),NSMidY(group));
    if (hubClearance(rects,middle)>=MIN(28.0,hubClearance(rects,origin))) return middle;
    NSPoint best=origin;
    CGFloat range=MIN(100.0,MIN(screen.width,screen.height)*0.16);
    CGFloat step=range/3;
    CGFloat minimumClearance=MIN(28.0,hubClearance(rects,origin));
    CGFloat score=hubGapVariation(visible,best);
    for (int pass=0;pass<8;pass++) {
        NSPoint center=best;
        for (int x=-3;x<=3;x++) for (int y=-3;y<=3;y++) {
            NSPoint candidate=NSMakePoint(center.x+x*step,center.y+y*step);
            if (fabs(candidate.x-origin.x)>range || fabs(candidate.y-origin.y)>range ||
                hubClearance(rects,candidate)<minimumClearance ||
                candidate.x<kHubRadius || candidate.x>screen.width-kHubRadius ||
                candidate.y<kHubRadius || candidate.y>screen.height-kHubRadius) continue;
            CGFloat candidateScore=hubGapVariation(visible,candidate)+hypot(candidate.x-origin.x,candidate.y-origin.y)*0.002;
            if (candidateScore<score) { score=candidateScore; best=candidate; }
        }
        step/=3;
    }
    return best;
}

static NSRect visibleLayoutBounds(NSArray<RingEntry *> *entries, NSArray<NSValue *> *rects, NSPoint hub) {
    NSRect bounds = NSMakeRect(hub.x-kHubRadius,hub.y-kHubRadius,kHubRadius*2,kHubRadius*2);
    for (NSUInteger i=0;i<rects.count;i++) bounds=NSUnionRect(bounds,visibleCardRect(entries[i],rects[i].rectValue));
    return bounds;
}

// Cela grupa se pomera kao jedna celina; međusobni razmaci se ne menjaju.
// Rezerva za izabranu karticu i susede sprečava izlazak pri zoomu.
static NSPoint centeredLayoutOffset(NSArray<RingEntry *> *entries, NSArray<NSValue *> *rects,
                                    NSPoint hub, NSSize screen) {
    if (!rects.count) return NSZeroPoint;
    NSRect visible = visibleLayoutBounds(entries,rects,hub);
    NSPoint offset = NSMakePoint(screen.width/2-NSMidX(visible),screen.height/2-NSMidY(visible));
    NSRect envelope = NSMakeRect(hub.x-kHubRadius,hub.y-kHubRadius,kHubRadius*2,kHubRadius*2);
    for (NSValue *value in rects) {
        NSRect rect=value.rectValue;
        CGFloat halfX=NSWidth(rect)*kSelectedCardScale/2+18;
        CGFloat halfY=NSHeight(rect)*kSelectedCardScale/2+18;
        envelope=NSUnionRect(envelope,NSMakeRect(NSMidX(rect)-halfX,NSMidY(rect)-halfY,halfX*2,halfY*2));
    }
    offset.x=MAX(8-NSMinX(envelope),MIN(screen.width-8-NSMaxX(envelope),offset.x));
    offset.y=MAX(8-NSMinY(envelope),MIN(screen.height-8-NSMaxY(envelope),offset.y));
    return offset;
}

// Direction of a card as seen on screen (the ring is an ellipse, so this is not
// the raw layout angle).
static CGFloat cardScreenAngle(NSInteger i, NSUInteger count) {
    if (i >= 0 && (NSUInteger)i < count && count == atomic_load(&g_layoutAngleCount))
        return atomic_load(&g_layoutCardAngles[i]);
    CGFloat radiusX = 1.0, radiusY = 1.0;
    ringEllipseRadii(count, 1.0, &radiusX, &radiusY);
    CGFloat rawAngle = rawItemAngle(i, count);
    return (CGFloat)atan2(sin(rawAngle) * radiusY, cos(rawAngle) * radiusX);
}

// A card owns the directions up to halfway to each neighbor.
static void cardSector(NSInteger i, NSUInteger count, CGFloat *startAngle, CGFloat *endAngle) {
    CGFloat angle = cardScreenAngle(i, count);
    CGFloat counterClockwise = (CGFloat)M_PI_2, clockwise = (CGFloat)M_PI_2;
    if (count <= 1) {
        counterClockwise = clockwise = (CGFloat)M_PI;
    } else if (count > 2) {
        CGFloat toPrevious = (CGFloat)remainder(cardScreenAngle((i + count - 1) % count, count) - angle, 2.0 * M_PI);
        CGFloat toNext = (CGFloat)remainder(cardScreenAngle((i + 1) % count, count) - angle, 2.0 * M_PI);
        counterClockwise = (toPrevious > 0 ? toPrevious : toNext) / 2.0;
        clockwise = -(toPrevious > 0 ? toNext : toPrevious) / 2.0;
    }
    if (startAngle) *startAngle = angle - clockwise;
    if (endAngle) *endAngle = angle + counterClockwise;
}

@implementation SectorGlowView {
    CAGradientLayer *_gradient;   // radial: bright at the center, fading outward
    CAGradientLayer *_beam;       // conic mask: soft beam, turned by rotation
    CADisplayLink *_displayLink;
    CGPoint _target;              // unit vector toward the fingers
    CGPoint _point;               // where the light points now; shorter near the center
    CGPoint _speed;
    CGFloat _targetWidth;
    CGFloat _width;               // eases toward _targetWidth
    CGFloat _beamWidth;           // what the mask shows, widened near the center
    CGFloat _level;               // 0 hidden, 1 fully lit
    CFTimeInterval _lastFrame;
    NSPoint _center;
    CGFloat _glowRadius;
    BOOL _visible;
    CAGradientLayer *_blob;
    BOOL _blobMode;
    CGPoint _blobTarget, _blobPoint;
    CGFloat _blobRadius, _blobStretch, _blobStretchTarget, _blobAngle;
    CFTimeInterval _blobLastInput, _blobLastMotion;
}

// The light points at a spot that moves in a straight line toward the new
// direction on a critically damped spring (no overshoot, about 0.15 s). A
// step to a neighbor looks like turning; a jump to the other side pulls the
// light back through the center, where it is short, dim and wide, and out
// again on the new side.
static const CGFloat kBeamSpring = 30.0;
static const CGFloat kBeamMaxWidth = 3.6;   // radians; a soft glow all around the hub

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    self.wantsLayer = YES;
    _gradient = [CAGradientLayer layer];
    _gradient.type = kCAGradientLayerRadial;
    [self refreshColors];
    _gradient.opacity = 0;
    _beam = [CAGradientLayer layer];
    _beam.type = kCAGradientLayerConic;
    _beam.startPoint = CGPointMake(0.5, 0.5);
    _beam.endPoint = CGPointMake(1.0, 0.5);
    _gradient.mask = _beam;
    [self.layer addSublayer:_gradient];
    return self;
}

- (NSView *)hitTest:(NSPoint)point { (void)point; return nil; }

// Brightest at the center, fading out toward the edge of the screen along a
// smooth curve, so no ring shows where two straight segments would meet. The
// accent color is kept soft, a little whiter at the center, as macOS draws
// its own highlights; white is fainter still.
- (void)refreshColors {
    NSColor *color = ringHighlightColor();
    BOOL white = atomic_load(&g_settingHighlightColor) == HighlightWhite;
    CGFloat peak = white ? 0.26 : 0.34;
    NSMutableArray *colors = [NSMutableArray array], *locations = [NSMutableArray array];
    const int stops = 12;
    for (int i = 0; i <= stops; i++) {
        CGFloat t = (CGFloat)i / stops;
        CGFloat fade = (1.0 - t) * (1.0 - t);
        CGFloat whiten = 0.35 * fade;
        [colors addObject:(id)[NSColor colorWithSRGBRed:color.redComponent + (1.0 - color.redComponent) * whiten
                                                  green:color.greenComponent + (1.0 - color.greenComponent) * whiten
                                                   blue:color.blueComponent + (1.0 - color.blueComponent) * whiten
                                                  alpha:peak * fade].CGColor];
        [locations addObject:@(t)];
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _gradient.colors = colors;
    _gradient.locations = locations;
    [CATransaction commit];
}

// Beam centered on the conic gradient's half-way point. Its brightness follows
// a raised cosine from the middle to the edges, with no flat core: a flat core
// showed as two straight lines where the light was strongest.
- (void)setBeamWidth:(CGFloat)width {
    if (fabs(width - _beamWidth) < 0.002) return;
    _beamWidth = width;
    CGFloat edge = MIN(0.499, width * 0.85 / (2.0 * M_PI));
    const int stops = 16;
    NSMutableArray *colors = [NSMutableArray array], *locations = [NSMutableArray array];
    [colors addObject:(id)[NSColor colorWithCalibratedWhite:1.0 alpha:0.0].CGColor];
    [locations addObject:@0.0];
    for (int i = 0; i <= stops; i++) {
        CGFloat u = (CGFloat)i / stops * 2.0 - 1.0;          // -1 .. 1 across the beam
        CGFloat alpha = 0.5 * (1.0 + cos(M_PI * u));
        [colors addObject:(id)[NSColor colorWithCalibratedWhite:1.0 alpha:alpha].CGColor];
        [locations addObject:@(0.5 + u * edge)];
    }
    [colors addObject:(id)[NSColor colorWithCalibratedWhite:1.0 alpha:0.0].CGColor];
    [locations addObject:@1.0];
    _beam.colors = colors;
    _beam.locations = locations;
}

- (void)applyBeam {
    CGFloat length = MIN(1.0, hypot(_point.x, _point.y));
    CGFloat reach = length * length * (3.0 - 2.0 * length);   // smoothstep
    CGFloat angle = length > 0.001 ? (CGFloat)atan2(_point.y, _point.x) : 0;
    CGFloat viewWidth = MAX(1.0, NSWidth(self.bounds)), viewHeight = MAX(1.0, NSHeight(self.bounds));
    CGFloat radius = kHubRadius + (_glowRadius - kHubRadius) * (0.3 + 0.7 * reach);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    // The beam's middle sits half a turn from the gradient's start direction.
    _beam.affineTransform = CGAffineTransformMakeRotation(angle - (CGFloat)M_PI);
    [self setBeamWidth:_width + (kBeamMaxWidth - _width) * (1.0 - reach)];
    _gradient.endPoint = CGPointMake((_center.x + radius) / viewWidth, (_center.y + radius) / viewHeight);
    _gradient.opacity = (float)(_level * (0.35 + 0.65 * reach));
    [CATransaction commit];
}

// A soft pool beneath the grid selection stretches along finger travel.
// The display link keeps relaxing the shape even when touch frames stop.
- (void)pointBlobAt:(NSPoint)center motion:(NSPoint)motion radius:(CGFloat)radius {
    if (!atomic_load(&g_settingShowLight)) return;
    CFTimeInterval now = CACurrentMediaTime();
    BOOL fresh = !_blobMode || !_visible;
    _blobMode = YES;
    if (!_blob) {
        _blob = [CAGradientLayer layer];
        _blob.type = kCAGradientLayerRadial;
        _blob.startPoint = CGPointMake(0.5, 0.5);
        _blob.endPoint = CGPointMake(1, 1);
        _blob.colors = _gradient.colors;
        _blob.locations = _gradient.locations;
        [self.layer addSublayer:_blob];
    }
    _blobTarget = NSPointToCGPoint(center);
    _blobRadius = radius;
    CGFloat dt = MAX(1.0 / 240.0, MIN(0.05, now - _blobLastInput));
    if (hypot(motion.x, motion.y) > 0.00005) {
        _blobAngle = atan2(motion.y, motion.x);
        _blobStretchTarget = MIN(1.0, hypot(motion.x, motion.y) / dt / 0.35);
        _blobLastMotion = now;
    }
    _blobLastInput = now;
    if (fresh) {
        _blobPoint = _blobTarget;
        _blobStretch = _blobStretchTarget = 0;
        _level = 1;
    }
    _visible = YES;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _gradient.opacity = 0;
    [CATransaction commit];
    [self startFrames];
}

- (void)stepBlobAtTime:(CFTimeInterval)now delta:(CGFloat)dt {
    if (now - _blobLastMotion > 0.07) _blobStretchTarget = 0;
    _blobPoint = _blobTarget; // Free cursor: cards never pull the light toward their centers.
    _blobStretch += (_blobStretchTarget - _blobStretch) * (1.0 - exp(-dt / 0.09));
    _level += ((_visible ? 1.0 : 0.0) - _level) * (1.0 - exp(-dt / 0.07));
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _blob.bounds = CGRectMake(0, 0, _blobRadius * 2, _blobRadius * 2);
    _blob.position = _blobPoint;
    // A forward bulge and a narrower cross-axis give a soft egg shape.
    _blob.startPoint = CGPointMake(0.5 - _blobStretch * 0.08, 0.5);
    _blob.affineTransform = CGAffineTransformConcat(
        CGAffineTransformMakeScale(1 + _blobStretch * 0.85, 1 - _blobStretch * 0.18),
        CGAffineTransformMakeRotation(_blobAngle));
    _blob.opacity = _level;
    [CATransaction commit];
    if (!_visible && _level < 0.01) _displayLink.paused = YES;
}

- (void)pointAt:(CGFloat)angle width:(CGFloat)width center:(NSPoint)center {
    _blobMode = NO;
    _blob.opacity = 0;
    if (!atomic_load(&g_settingShowLight)) return;
    _target = CGPointMake(cos(angle), sin(angle));
    _targetWidth = width;   // eases in with the frames below
    if (_visible) return;
    _visible = YES;

    // Crossing the center: the light that is still fading carries on toward
    // the new side instead of starting over.
    if (_level > 0.05 && NSEqualPoints(center, _center)) {
        [self startFrames];
        return;
    }

    // A new light grows out of the center toward its card.
    [self refreshColors];   // the accent color or the style may have changed
    _center = center;
    _point = CGPointMake(_target.x * 0.15, _target.y * 0.15);
    _speed = CGPointZero;
    _width = width;
    _level = 1.0;
    CGFloat viewWidth = MAX(1.0, NSWidth(self.bounds)), viewHeight = MAX(1.0, NSHeight(self.bounds));
    _glowRadius = MAX(viewWidth, viewHeight) * 0.6;
    CGFloat side = hypot(viewWidth, viewHeight) * 2.0;   // covers the screen at any rotation
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [_gradient removeAllAnimations];
    _gradient.frame = self.layer.bounds;
    _gradient.startPoint = CGPointMake(center.x / viewWidth, center.y / viewHeight);
    _beam.bounds = CGRectMake(0, 0, side, side);
    _beam.position = center;
    [CATransaction commit];
    [self applyBeam];
    [self startFrames];
}

- (void)startFrames {
    if (!_displayLink) {
        _displayLink = [self displayLinkWithTarget:self selector:@selector(stepBeam:)];
        [_displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    }
    if (_displayLink.paused) _lastFrame = 0;
    _displayLink.paused = NO;
}

// Each screen refresh moves the light toward the finger direction. The spring
// also smooths out the small shake of the finger data.
- (void)stepBeam:(CADisplayLink *)link {
    CFTimeInterval now = link.timestamp;
    CGFloat dt = (CGFloat)(_lastFrame > 0 ? MIN(now - _lastFrame, 0.05) : 1.0 / 120.0);
    _lastFrame = now;
    if (_blobMode) { [self stepBlobAtTime:now delta:dt]; return; }
    // Small steps keep the spring stable when a frame comes late.
    for (CGFloat left = dt; left > 0; left -= 1.0 / 240.0) {
        CGFloat step = MIN(left, (CGFloat)(1.0 / 240.0));
        _speed.x += (kBeamSpring * kBeamSpring * (_target.x - _point.x) - 2.0 * kBeamSpring * _speed.x) * step;
        _speed.y += (kBeamSpring * kBeamSpring * (_target.y - _point.y) - 2.0 * kBeamSpring * _speed.y) * step;
        _point.x += _speed.x * step;
        _point.y += _speed.y * step;
    }
    // A card with a wider or narrower sector changes the width gradually.
    _width += (_targetWidth - _width) * (CGFloat)(1.0 - exp(-dt / 0.06));
    // Lighting up is quick; going out takes about a fifth of a second.
    CGFloat levelTarget = _visible ? 1.0 : 0.0;
    _level += (levelTarget - _level) * (CGFloat)(1.0 - exp(-dt / (_visible ? 0.05 : 0.07)));
    if (!_visible && _level < 0.01) {
        _level = 0;
        _displayLink.paused = YES;
    }
    [self applyBeam];
}

- (void)hideAnimated:(BOOL)animated {
    _visible = NO;
    if (animated && _level > 0) return;   // the frames fade it out
    _level = 0;
    _speed = CGPointZero;
    _displayLink.paused = YES;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [_gradient removeAllAnimations];
    _gradient.opacity = 0;
    _blob.opacity = 0;
    [CATransaction commit];
}
@end

@implementation RingView
- (BOOL)isFlipped { return NO; }

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    return self;
}

- (void)prepareCardLayout {
    NSMutableArray<NSNumber *> *shapes = [NSMutableArray arrayWithCapacity:self.entries.count];
    for (RingEntry *entry in self.entries) {
        NSSize size = resolvedThumbnail(entry).size;
        [shapes addObject:@(size.width > 0 && size.height > 0 ? size.height/size.width : 0)];
    }
    NSUInteger flags = atomic_load(&g_settingThumbnails)*16 + atomic_load(&g_settingCardTitles)*4 + atomic_load(&g_settingShowAppIcons)*2 + atomic_load(&g_settingShowSiteIcons) + gridLayoutOn()*32;
    if (self.layoutEntries == self.entries && NSEqualSizes(self.layoutSize, self.bounds.size) &&
        self.layoutAdornmentFlags == flags && [self.layoutThumbnailShapes isEqualToArray:shapes]) return;
    self.layoutAdornmentFlags = flags;
    self.layoutThumbnailShapes = shapes;
    if (gridLayoutOn()) {
        self.layoutRects = gridCardLayout(self.entries, self.bounds.size);
        self.layoutEntries = self.entries;
        self.layoutSize = self.bounds.size;
        self.ringRadius = self.ringRadiusY = 0;
        self.anchorPoint = NSMakePoint(NSWidth(self.bounds) / 2, NSHeight(self.bounds) / 2);
        atomic_store(&g_layoutAngleCount, 0);
        return;
    }
    CGFloat radiusX, radiusY;
    self.layoutRects = adaptiveCardLayout(self.entries, self.bounds.size, &radiusX, &radiusY);
    self.layoutEntries = self.entries;
    self.layoutSize = self.bounds.size;
    self.ringRadius = radiusX;
    self.ringRadiusY = radiusY;
    self.anchorPoint = balancedHubPoint(self.entries,self.layoutRects,self.bounds.size);
    NSPoint offset = centeredLayoutOffset(self.entries,self.layoutRects,self.anchorPoint,self.bounds.size);
    NSMutableArray *centeredRects = [NSMutableArray arrayWithCapacity:self.layoutRects.count];
    for (NSValue *value in self.layoutRects)
        [centeredRects addObject:[NSValue valueWithRect:NSOffsetRect(value.rectValue,offset.x,offset.y)]];
    self.layoutRects = centeredRects;
    self.anchorPoint = NSMakePoint(self.anchorPoint.x+offset.x,self.anchorPoint.y+offset.y);
    atomic_store(&g_layoutAxisRatio, radiusX > 0 ? radiusY / radiusX : 1);
    NSUInteger count = self.layoutRects.count;
    if (count <= 512) for (NSUInteger i = 0; i < count; i++) {
        NSRect rect = self.layoutRects[i].rectValue;
        atomic_store(&g_layoutCardAngles[i], atan2(NSMidY(rect)-self.anchorPoint.y, NSMidX(rect)-self.anchorPoint.x));
    }
    atomic_store(&g_layoutAngleCount, count <= 512 ? count : 0);
}

- (NSRect)cardRectForIndex:(NSInteger)index {
    [self prepareCardLayout];
    return index >= 0 && index < (NSInteger)self.layoutRects.count ? self.layoutRects[index].rectValue : NSZeroRect;
}

static const CGFloat kCardImagePadding = 24.0;

// Deo sloja kartice koji zauzima sama slika, bez natpisa ispod.
static CGRect cardThumbnailRect(CGRect layerBounds, NSRect rect, NSImage *thumbnail) {
    CGRect imageRect = CGRectInset(layerBounds, kCardImagePadding, kCardImagePadding);
    CGFloat footer = cardFooterHeight(NSWidth(rect));
    imageRect.origin.y += footer;
    imageRect.size.height -= footer;
    if (thumbnail.size.width > 0 && thumbnail.size.height > 0) {
        CGFloat fit = MIN(imageRect.size.width / thumbnail.size.width,
                          imageRect.size.height / thumbnail.size.height);
        CGSize imageSize = CGSizeMake(thumbnail.size.width * fit, thumbnail.size.height * fit);
        imageRect = CGRectMake(CGRectGetMidX(imageRect) - imageSize.width / 2,
                               CGRectGetMidY(imageRect) - imageSize.height / 2,
                               imageSize.width, imageSize.height);
    }
    return imageRect;
}

// Slika kartice sa prostorom za senku oko thumbnaila.
- (id)cardImageForIndex:(NSInteger)index rect:(NSRect)rect {
    CGFloat scale = self.window.backingScaleFactor ?: 2.0;
    NSRect imageRect = NSInsetRect(rect, -kCardImagePadding, -kCardImagePadding);
    size_t pixelsWide = (size_t)ceil(NSWidth(imageRect) * scale);
    size_t pixelsHigh = (size_t)ceil(NSHeight(imageRect) * scale);
    if (pixelsWide == 0 || pixelsHigh == 0) return nil;
    CGColorSpaceRef sRGB = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef bitmap = CGBitmapContextCreate(NULL, pixelsWide, pixelsHigh, 8, 0, sRGB,
                                                (CGBitmapInfo)kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Host);
    CGColorSpaceRelease(sRGB);
    if (!bitmap) return nil;
    CGContextScaleCTM(bitmap, scale, scale);
    CGContextTranslateCTM(bitmap, -NSMinX(imageRect), -NSMinY(imageRect));
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:bitmap flipped:NO];
    [self drawCardForEntry:self.entries[(NSUInteger)index] inRect:rect];
    [NSGraphicsContext restoreGraphicsState];
    CGImageRef image = CGBitmapContextCreateImage(bitmap);
    CGContextRelease(bitmap);
    return CFBridgingRelease(image);
}

// Svaka kartica ima svoj sloj, bez duplikata iza uvećanog thumbnaila.
- (void)updateCardLayersAnimated:(BOOL)animated refreshContents:(BOOL)refresh {
    [self prepareCardLayout];
    if (!self.cardLayers) self.cardLayers = [NSMutableArray array];
    BOOL rebuilt = self.cardLayers.count != self.entries.count;
    if (rebuilt) {
        for (CALayer *layer in self.cardLayers) [layer removeFromSuperlayer];
        [self.cardLayers removeAllObjects];
        for (NSUInteger i = 0; i < self.entries.count; i++) {
            CALayer *layer = [CALayer layer];
            [self.layer addSublayer:layer];
            [self.cardLayers addObject:layer];
        }
    }
    NSInteger selected = self.selectedIndex;
    BOOL hasSelection = selected >= 0 && selected < (NSInteger)self.entries.count;
    NSRect selectedRect = hasSelection ? [self cardRectForIndex:selected] : NSZeroRect;
    for (NSUInteger i = 0; i < self.cardLayers.count; i++) {
        CALayer *layer = self.cardLayers[i];
        CALayer *shown = (CALayer *)layer.presentationLayer ?: layer;
        CGPoint fromPosition = shown.position;
        NSNumber *fromScale = [shown valueForKeyPath:@"transform.scale"] ?: @1.0;
        CGFloat fromGlow = shown.shadowOpacity;
        NSRect rect = [self cardRectForIndex:i];
        CGPoint position = CGPointMake(NSMidX(rect), NSMidY(rect));
        BOOL isSelected = hasSelection && (NSInteger)i == selected;
        if (hasSelection && !isSelected && !gridLayoutOn()) {
            // Oba suseda se odmaknu od izabrane kartice, do 18 tačaka.
            NSUInteger distance = MIN((i + self.entries.count - selected) % self.entries.count,
                                      (selected + self.entries.count - i) % self.entries.count);
            if (distance == 1) {
                CGFloat dx = position.x - NSMidX(selectedRect);
                CGFloat dy = position.y - NSMidY(selectedRect);
                CGFloat length = hypot(dx, dy);
                CGFloat push = MIN(18.0, NSWidth(selectedRect) * 0.055);
                if (length > 0) {
                    position.x += dx / length * push;
                    position.y += dy / length * push;
                }
            }
        }
        CGFloat scale = isSelected ? (gridLayoutOn() ? kGridSelectedScale : kSelectedCardScale) : 1.0;
        // Uvećanje i pomeranje ostaju unutar ivica ekrana.
        CGFloat halfWidth = NSWidth(rect) * scale / 2.0 + 8.0;
        CGFloat halfHeight = NSHeight(rect) * scale / 2.0 + 8.0;
        position.x = MAX(halfWidth, MIN(NSWidth(self.bounds) - halfWidth, position.x));
        position.y = MAX(halfHeight, MIN(NSHeight(self.bounds) - halfHeight, position.y));
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        layer.bounds = CGRectMake(0, 0, NSWidth(rect) + kCardImagePadding * 2,
                                        NSHeight(rect) + kCardImagePadding * 2);
        layer.position = position;
        layer.contentsScale = self.window.backingScaleFactor ?: 2.0;
        if (refresh || rebuilt) layer.contents = [self cardImageForIndex:i rect:rect];
        layer.zPosition = isSelected ? 5 : 1;
        // Mekan sjaj prati oblik kartice, bez okvira i pomerene senke.
        layer.shadowColor = ringHighlightColor().CGColor;
        layer.shadowRadius = 22.0;
        layer.shadowOffset = CGSizeZero;
        layer.shadowOpacity = isSelected ? 0.42 : 0.0;
        NSImage *thumbnail = resolvedThumbnail(self.entries[i]);
        CGRect glowRect = cardThumbnailRect(layer.bounds, rect, thumbnail);
        CGPathRef glowPath = thumbnail
            ? CGPathCreateWithRoundedRect(glowRect, 8.0, 8.0, NULL) : NULL;
        layer.shadowPath = glowPath;
        if (glowPath) CGPathRelease(glowPath);
        layer.transform = CATransform3DMakeScale(scale, scale, 1);
        if (animated && !rebuilt) {
            CABasicAnimation *glow = [CABasicAnimation animationWithKeyPath:@"shadowOpacity"];
            glow.fromValue = @(fromGlow);
            glow.toValue = @(layer.shadowOpacity);
            glow.duration = 0.18;
            glow.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
            [layer addAnimation:glow forKey:@"glow"];
            CASpringAnimation *move = [CASpringAnimation animationWithKeyPath:@"position"];
            move.fromValue = [NSValue valueWithPoint:NSPointFromCGPoint(fromPosition)];
            move.toValue = [NSValue valueWithPoint:NSPointFromCGPoint(position)];
            move.stiffness = 320;
            move.damping = 25;
            move.duration = move.settlingDuration;
            [layer addAnimation:move forKey:@"move"];
            CASpringAnimation *zoom = [CASpringAnimation animationWithKeyPath:@"transform.scale"];
            zoom.fromValue = fromScale;
            zoom.toValue = @(scale);
            zoom.stiffness = 320;
            zoom.damping = 24;
            zoom.duration = zoom.settlingDuration;
            [layer addAnimation:zoom forKey:@"zoom"];
        }
        [CATransaction commit];
    }
}

- (void)updateHubAnimated:(BOOL)animated {
    if (!self.hubLayer) {
        self.hubLayer = [CALayer layer];
        self.hubLayer.zPosition = 6;
        self.hubLayer.shadowColor = NSColor.blackColor.CGColor;
        self.hubLayer.shadowOpacity = 0.55;
        self.hubLayer.shadowRadius = 12;
        self.hubLayer.shadowOffset = CGSizeMake(0, -2);
        [self.layer addSublayer:self.hubLayer];
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    NSInteger selected = self.selectedIndex;
    BOOL valid = selected >= 0 && selected < (NSInteger)self.entries.count;
    self.hubLayer.hidden = gridLayoutOn();
    if (gridLayoutOn()) {
        [CATransaction commit];
        return;
    }
    if (self.currentEntry) {
        NSImage *thumbnail = resolvedThumbnail(self.currentEntry);
        NSImage *icon = self.currentEntry.icon;
        NSImage *center = [NSImage imageWithSize:NSMakeSize(112, 112) flipped:NO drawingHandler:^BOOL(NSRect rect) {
            NSRect picture = NSMakeRect(5, 24, 102, 78);
            NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:picture xRadius:10 yRadius:10];
            [[NSColor colorWithWhite:0.08 alpha:0.94] setFill];
            [shape fill];
            if (thumbnail) {
                [NSGraphicsContext saveGraphicsState];
                [shape addClip];
                CGFloat ratio = thumbnail.size.width / MAX(thumbnail.size.height, 1);
                NSRect imageRect = picture;
                if (ratio > NSWidth(picture) / NSHeight(picture)) {
                    imageRect.size.width = NSHeight(picture) * ratio;
                    imageRect.origin.x = NSMidX(picture) - imageRect.size.width / 2;
                } else {
                    imageRect.size.height = NSWidth(picture) / MAX(ratio, 0.01);
                    imageRect.origin.y = NSMidY(picture) - imageRect.size.height / 2;
                }
                [thumbnail drawInRect:imageRect fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
                            fraction:1 respectFlipped:YES hints:nil];
                [NSGraphicsContext restoreGraphicsState];
            } else if (icon) {
                [icon drawInRect:NSInsetRect(picture, 25, 13)];
            }
            [[NSColor colorWithWhite:1 alpha:0.8] setStroke];
            shape.lineWidth = 1.5;
            [shape stroke];
            NSString *label = @"Stay here";
            NSDictionary *attrs = @{NSFontAttributeName:[NSFont systemFontOfSize:11 weight:NSFontWeightMedium],
                                    NSForegroundColorAttributeName:NSColor.whiteColor};
            NSSize textSize = [label sizeWithAttributes:attrs];
            [label drawAtPoint:NSMakePoint((NSWidth(rect)-textSize.width)/2, 5) withAttributes:attrs];
            return YES;
        }];
        self.hubLayer.shadowColor = NSColor.blackColor.CGColor;
        self.hubLayer.shadowOpacity = 0.65;
        self.hubLayer.shadowRadius = 12;
        self.hubLayer.shadowOffset = CGSizeMake(0, -2);
        self.hubLayer.shadowPath = NULL;
        self.hubLayer.bounds = CGRectMake(0, 0, 112, 112);
        self.hubLayer.position = NSPointToCGPoint(self.anchorPoint);
        self.hubLayer.contentsScale = self.window.backingScaleFactor ?: 2;
        NSRect imageBounds = NSMakeRect(0, 0, 112, 112);
        self.hubLayer.contents = (__bridge id)[center CGImageForProposedRect:&imageBounds context:nil hints:nil];
    } else if (valid) {
        self.hubLayer.shadowColor=NSColor.blackColor.CGColor;
        self.hubLayer.shadowOpacity=0.55;
        self.hubLayer.shadowRadius=12;
        self.hubLayer.shadowOffset=CGSizeMake(0,-2);
        self.hubLayer.shadowPath=NULL;
        RingEntry *entry = self.entries[(NSUInteger)selected];
        NSImage *siteIcon = [entry.application.bundleIdentifier isEqualToString:@"com.google.Chrome"] &&
                            atomic_load(&g_settingShowSiteIcons) ? RingFaviconForURL(entry.tabURL) : nil;
        NSImage *icon = siteIcon ?: entry.icon;
        CGFloat size = siteIcon ? kHubRadius * 1.25 : kHubRadius * 1.8;
        self.hubLayer.bounds = CGRectMake(0, 0, size, size);
        self.hubLayer.position = NSPointToCGPoint(self.anchorPoint);
        self.hubLayer.contentsScale = self.window.backingScaleFactor ?: 2.0;
        NSRect iconRect = NSMakeRect(0, 0, size, size);
        self.hubLayer.contents = (__bridge id)[icon CGImageForProposedRect:&iconRect context:nil hints:nil];
        if (animated) {
            CALayer *shown = (CALayer *)self.hubLayer.presentationLayer ?: self.hubLayer;
            NSNumber *fromScale = [shown valueForKeyPath:@"transform.scale"] ?: @1.0;
            CAKeyframeAnimation *pop = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
            pop.values = @[fromScale, @0.86, @1.16, @1.0];
            pop.keyTimes = @[@0, @0.16, @0.5, @1];
            pop.duration = 0.34;
            pop.calculationMode = kCAAnimationCubic;
            [self.hubLayer addAnimation:pop forKey:@"pop"];
        }
    } else {
        CALayer *shown=(CALayer *)self.hubLayer.presentationLayer ?: self.hubLayer;
        NSNumber *fromScale=[shown valueForKeyPath:@"transform.scale"] ?: @1;
        self.hubLayer.shadowColor=ringHighlightColor().CGColor;
        self.hubLayer.shadowOpacity=0.42;
        self.hubLayer.shadowRadius=22;
        self.hubLayer.shadowOffset=CGSizeZero;
        BOOL showLabel=atomic_load(&g_settingCardTitles)!=CardTitlesNone;
        NSImage *cancel=[NSImage imageWithSize:NSMakeSize(112,112) flipped:NO drawingHandler:^BOOL(NSRect rect) {
            CGFloat shift=showLabel ? 0 : -13;
            [[NSColor colorWithWhite:0.08 alpha:0.92] setFill];
            NSBezierPath *circle=[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(22,35+shift,68,68)];
            [circle fill];
            [[NSColor colorWithSRGBRed:1 green:0.48 blue:0.44 alpha:1] setStroke];
            circle.lineWidth=2; [circle stroke];
            NSBezierPath *cross=[NSBezierPath bezierPath];
            cross.lineWidth=5; cross.lineCapStyle=NSLineCapStyleRound;
            [cross moveToPoint:NSMakePoint(44,57+shift)]; [cross lineToPoint:NSMakePoint(68,81+shift)];
            [cross moveToPoint:NSMakePoint(44,81+shift)]; [cross lineToPoint:NSMakePoint(68,57+shift)];
            [cross stroke];
            NSString *label=@"Release to cancel";
            NSDictionary *attrs=@{NSFontAttributeName:[NSFont systemFontOfSize:12 weight:NSFontWeightMedium],
                NSForegroundColorAttributeName:NSColor.whiteColor};
            NSSize size=[label sizeWithAttributes:attrs];
            if (showLabel) [label drawAtPoint:NSMakePoint((rect.size.width-size.width)/2,12) withAttributes:attrs];
            return YES;
        }];
        CGPathRef cancelGlow=CGPathCreateWithEllipseInRect(CGRectMake(22,showLabel ? 35 : 22,68,68),NULL);
        self.hubLayer.shadowPath=cancelGlow;
        CGPathRelease(cancelGlow);
        self.hubLayer.bounds=CGRectMake(0,0,112,112);
        self.hubLayer.position=NSPointToCGPoint(self.anchorPoint);
        self.hubLayer.contentsScale=self.window.backingScaleFactor ?: 2;
        NSRect rect=NSMakeRect(0,0,112,112);
        self.hubLayer.contents=(__bridge id)[cancel CGImageForProposedRect:&rect context:nil hints:nil];
        if (animated) {
            CAKeyframeAnimation *pop=[CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
            pop.values=@[fromScale,@0.86,@1.16,@1.0];
            pop.keyTimes=@[@0,@0.16,@0.5,@1];
            pop.duration=0.34;
            pop.timingFunction=[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
            [self.hubLayer addAnimation:pop forKey:@"pop"];
        }
    }
    [CATransaction commit];
}

- (void)resetSelectionVisuals {
    for (CALayer *layer in self.cardLayers) [layer removeFromSuperlayer];
    self.cardLayers = nil;
    [self.hubLayer removeFromSuperlayer];
    self.hubLayer = nil;
    [(SectorGlowView *)self.glowView hideAnimated:NO];
}

// Gde je na ekranu slika kartice, sa uvećanjem izabrane kartice.
- (NSRect)thumbnailScreenRectForEntry:(RingEntry *)entry {
    NSUInteger index = [self.entries indexOfObjectIdenticalTo:entry];
    if (index == NSNotFound || index >= self.cardLayers.count || !self.window) return NSZeroRect;
    NSImage *thumbnail = resolvedThumbnail(entry);
    if (!thumbnail) return NSZeroRect;
    CALayer *layer = self.cardLayers[index];
    CGRect local = cardThumbnailRect(layer.bounds, [self cardRectForIndex:index], thumbnail);
    NSRect inView = NSRectFromCGRect([layer convertRect:local toLayer:self.layer]);
    return [self.window convertRectToScreen:[self convertRect:inView toView:nil]];
}

- (void)setSelectedIndex:(NSInteger)selectedIndex {
    if (_selectedIndex == selectedIndex) return;
    _selectedIndex = selectedIndex;
    [self updateCardLayersAnimated:YES refreshContents:NO];
    [self updateHubAnimated:YES];
    if (selectedIndex >= 0 && selectedIndex < (NSInteger)self.entries.count) {
        [self updateGlow];
    } else {
        [(SectorGlowView *)self.glowView hideAnimated:YES];
    }
}

// The light points where the fingers point, as wide as the selected card's
// sector.
- (void)updateGlow {
    NSUInteger count = self.entries.count;
    NSInteger selectedIndex = self.selectedIndex;
    if (selectedIndex < 0 || selectedIndex >= (NSInteger)count) return;
    if (gridLayoutOn()) {
        NSRect card = [self cardRectForIndex:(NSUInteger)selectedIndex];
        NSPoint local = NSMakePoint(atomic_load(&g_gridOriginX)+self.lastPointer.x*atomic_load(&g_gridStepX),
                                    atomic_load(&g_gridOriginY)-self.lastPointer.y*atomic_load(&g_gridStepY));
        NSPoint center = [self convertPoint:local toView:self.glowView];
        CGFloat radius = MAX(100, MIN(260, MAX(NSWidth(card), NSHeight(card)) * 0.7));
        [(SectorGlowView *)self.glowView pointBlobAt:center motion:self.glowMotion radius:radius];
        self.glowMotion = NSZeroPoint;
        return;
    }
    CGFloat startAngle = 0, endAngle = 0;
    cardSector(selectedIndex, count, &startAngle, &endAngle);
    NSPoint pointer = self.lastPointer;
    CGFloat angle = hypot(pointer.x, pointer.y) > 0.001 ? (CGFloat)atan2(pointer.y, pointer.x)
                                                        : (startAngle + endAngle) / 2.0;
    [(SectorGlowView *)self.glowView pointAt:angle width:endAngle - startAngle center:self.anchorPoint];
}

// Following the fingers updates only the light, without redrawing thumbnails.
- (void)movePointerTo:(NSPoint)ringPoint {
    self.glowMotion = gridLayoutOn()
        ? NSMakePoint((ringPoint.x-self.lastPointer.x)*kGridTravelPerCell, -(ringPoint.y-self.lastPointer.y)*kGridTravelPerCell)
        : NSMakePoint(ringPoint.x-self.lastPointer.x, ringPoint.y-self.lastPointer.y);
    self.lastPointer = ringPoint;
    [self updateGlow];

}

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    NSPoint center = self.anchorPoint;
    NSUInteger count = self.entries.count;
    if (count == 0 && !self.currentEntry) {
        NSDictionary *emptyStyle = @{
            NSFontAttributeName: [NSFont systemFontOfSize:11],
            NSForegroundColorAttributeName: [NSColor whiteColor]
        };
        [@"No open windows" drawInRect:NSMakeRect(center.x - 70, center.y - 30, 140, 16) withAttributes:emptyStyle];
        return;
    }

    // Nov thumbnail ili favicon osveži sadržaj bez ponavljanja animacije.
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updateCardLayersAnimated:NO refreshContents:YES];
        [self updateHubAnimated:NO];
    });
}

// Bez podloge i okvira; ikonica je centrirana preko donje ivice snimka.
- (void)drawCardForEntry:(RingEntry *)entry inRect:(NSRect)card {
    CGFloat footer = cardFooterHeight(NSWidth(card));
    NSRect content = NSMakeRect(NSMinX(card), NSMinY(card) + footer,
                                NSWidth(card), MAX(1, NSHeight(card) - footer));
    NSImage *thumbnail = resolvedThumbnail(entry);
    NSGraphicsContext.currentContext.imageInterpolation = NSImageInterpolationHigh;
    if (thumbnail && thumbnail.size.width > 0 && thumbnail.size.height > 0) {
        CGFloat scale = MIN(NSWidth(content) / thumbnail.size.width, NSHeight(content) / thumbnail.size.height);
        NSSize fitted = NSMakeSize(thumbnail.size.width * scale, thumbnail.size.height * scale);
        NSRect imageRect = NSMakeRect(NSMidX(content) - fitted.width / 2, NSMidY(content) - fitted.height / 2,
                                      fitted.width, fitted.height);
        // The window's own rounded corners are black in the JPEG picture, so the
        // clip follows the window's corner radius (up to 26 pt) at card scale.
        CGFloat windowWidth = entry.windowBounds.size.width;
        CGFloat radius = windowWidth > 1 ? MAX(8.0, 26.0 * fitted.width / windowWidth) : 8.0;
        radius = MIN(radius, MIN(fitted.width, fitted.height) / 4);
        [NSGraphicsContext saveGraphicsState];
        [[NSBezierPath bezierPathWithRoundedRect:imageRect xRadius:radius yRadius:radius] addClip];
        [thumbnail drawInRect:imageRect fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1];
        [NSGraphicsContext restoreGraphicsState];
        drawCardBadgeIcon(entry, content);
    } else {
        BOOL chrome = [entry.application.bundleIdentifier isEqualToString:@"com.google.Chrome"];
        NSImage *site = chrome && atomic_load(&g_settingShowSiteIcons) ? RingFaviconForURL(entry.tabURL) : nil;
        CGFloat iconSide = MIN(144.0, NSHeight(content) * 0.85);
        [(site ?: entry.icon) drawInRect:NSMakeRect(NSMidX(content) - iconSide / 2,
                                                   NSMidY(content) - iconSide / 2, iconSide, iconSide)];
    }
    if (shouldDrawCardLabel(entry)) {
        BOOL finder = [entry.application.bundleIdentifier isEqualToString:@"com.apple.finder"];
        drawCardLabel(cardLabelText(entry), card, finder && entry.folderPath.length > 0, entry.isShortcut ? 12 : 0);
    }
}

@end

#pragma mark - Menu panel and shared state

@interface RingPanel : NSPanel
@end
@implementation RingPanel
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

static RingPanel *g_panel;
static RingPanel *g_snapshotPanel;
static RingView *g_ringView;
static SectorGlowView *g_glowView;
static NSView *g_dimView;
static CALayer *g_magnifiedBackdrop;
static NSArray<RingEntry *> *g_windowEntries = @[];
static RingEntry *g_currentRingEntry; // retained while the menu is open
static _Atomic(int) g_windowEntryCount = 0;
static CFMutableArrayRef g_devices = NULL;
_Atomic(bool) g_gestureActive = false;
static _Atomic(bool) g_mouseGestureActive = false;
static _Atomic(bool) g_keyboardGestureActive = false;
static _Atomic(int) g_mouseGestureButton = -1;
_Atomic(bool) g_mouseButtonLearning = false;
_Atomic(uint64_t) g_mouseLearningEndedNanos = 0;   // the settings window ignores Esc right after
static _Atomic(int) g_learnedButtonAwaitingUp = -1;
static _Atomic(int) g_learnedKeyAwaitingUp = -1;
// Click mode: the ring stays open after the activation until the same button
// or a left click picks the card. A Logi Back/Forward swipe has no press
// duration, so it always works this way.
static _Atomic(bool) g_logiSwipeGestureActive = false;
static _Atomic(bool) g_swallowLeftMouseUp = false;
// A left click swallowed while the menu was open; only its release is
// swallowed too. A release of a press made before the menu (a file drag)
// reaches the app, so the drag is never left hanging.
static _Atomic(bool) g_ringSwallowedLeftDown = false;
// The swipe's direction is only known at its end, so its start is held back
// and posted again when the swipe turns out not to be the activation.
static CGEventRef g_heldSwipeBegin = NULL;
static _Atomic(bool) g_systemCursorHidden = false;
static _Atomic(bool) g_ringOverlayVisible = false;
static _Atomic(bool) g_scrollSuppressionActive = false;
static _Atomic(uint64_t) g_scrollSuppressionUntilNanos = 0;
static _Atomic(bool) g_suppressGestureMomentum = false;
static _Atomic(bool) g_gestureEnding = false;
static _Atomic(uint64_t) g_ringShownGeneration = 0;
static double g_previousX = 0.0;
static double g_previousY = 0.0;
// Virtual pointer in ring units: cards sit on the ellipse ringEllipseRadii(count, 1).
static double g_pointerX = 0.0;
static double g_pointerY = 0.0;
static NSPoint selectionPointer(void) {
    return gridLayoutOn() ? NSMakePoint(g_gridX,g_gridY) : NSMakePoint(g_pointerX,g_pointerY);
}

static double g_trackpadAspect = 0.68;
static NSInteger g_selectedIndex = -1;
static NSArray<RingEntry *> *g_ringPageEntries;
static NSUInteger g_ringPage;
static NSTextField *g_ringPageLabel;
static _Atomic(int) g_pendingPageStep=0;
static _Atomic(uint64_t) g_gestureGeneration = 0;
static CGPoint g_cursorAtGestureStart = {0, 0};
static CFMachPortRef g_scrollEventTap = NULL;
static dispatch_semaphore_t g_scrollTapReady;
static _Atomic(bool) g_scrollTapActive = false;
static NSMutableDictionary<NSNumber *, NSData *> *g_thumbnailCache;
static NSMutableDictionary<NSString *, NSData *> *g_tabThumbnailCache;
static NSMutableDictionary<NSNumber *, NSNumber *> *g_windowLastSeen;
static NSMutableDictionary<NSString *, NSNumber *> *g_tabLastSeen;
static NSMutableDictionary<NSNumber *, NSNumber *> *g_windowPIDMap;
static NSMutableDictionary<NSString *, NSNumber *> *g_tabPIDMap;
static NSMutableDictionary<NSNumber *, NSNumber *> *g_thumbnailFailureUntil;
static NSMutableDictionary<NSNumber *, NSNumber *> *g_thumbnailFailureCount;
static NSMutableDictionary<NSNumber *, NSNumber *> *g_chromeWindowLastCapture;
static NSMutableDictionary<NSNumber *, NSString *> *g_chromeCaptureTabKeys;
static NSMutableDictionary<NSNumber *, NSString *> *g_lastSelectedChromeTabKeys;
static NSMutableSet<NSString *> *g_chromeForceCaptureKeys;
static NSMutableSet<NSNumber *> *g_thumbnailRequests;
static NSMutableSet<NSString *> *g_tabThumbnailRequests;
static NSMutableDictionary<NSString *, NSNumber *> *g_tabLastCaptured;
static NSMutableDictionary<NSNumber *, NSNumber *> *g_windowLastCaptured;
static NSMutableDictionary<NSString *, NSString *> *g_tabCachedURL;
static NSMutableDictionary<NSNumber *, NSString *> *g_chromeCaptureURLs;
// Background capture takes a window or tab when it first appears and once more
// a few seconds later, after its page has loaded. Then the picture is kept, so
// a playing video is not captured over and over. Leaving the app, opening the
// ring and a new page in the tab capture it again. Holds NSNumber window keys
// and NSString tab keys.
static NSMutableSet *g_thumbnailSettled;
static const NSTimeInterval kThumbnailSettleDelay = 3.0;
static const NSTimeInterval kThumbnailBackgroundOnly = -1;
static dispatch_queue_t g_liveCaptureQueue;
static NSTimeInterval g_shareableContentRetryAfter = 0;
static NSUInteger g_shareableContentFailureCount = 0;
static dispatch_queue_t g_tabCaptureQueue;
static dispatch_queue_t g_chromePrefetchQueue;
static dispatch_queue_t g_thumbnailPlanningQueue;
static dispatch_queue_t g_windowActivationQueue;
static dispatch_queue_t g_windowScanQueue;
static dispatch_source_t g_scanTimer;
static _Atomic(bool) g_isScanning = false;
// Broj poslednjeg zahteva za skeniranje. Sporiji, stariji sken ne sme da vrati
// prozor koji je u međuvremenu zatvoren.
static _Atomic uint64_t g_scanSerial = 0;
static _Atomic bool g_chromeConfirmInFlight = false;
static _Atomic bool g_chromeConfirmAgain = false;
static _Atomic bool g_chromeConfirmBlocksMenu = false;
static NSSet<NSString *> *g_confirmedClosedChromeTabs;
static NSTimeInterval g_confirmedChromeAt = 0;
static uint64_t g_ringWaitGeneration = 0;
static _Atomic(int) g_activeTouchCount = 0;
static NSTimeInterval g_chromePrefetchHoldUntil = 0;
static os_unfair_lock g_selectionLock = OS_UNFAIR_LOCK_INIT;
static NSInteger g_pendingSelection = -1;
static NSPoint g_pendingPointer = {0, 0};
static uint64_t g_pendingSelectionGeneration = 0;
static BOOL g_selectionUpdatePending = NO;

static int g_instanceLockFD = -1;

static pid_t lockedInstancePID(int lockFD) {
    char pidText[32] = {0};
    ssize_t length = pread(lockFD, pidText, sizeof(pidText) - 1, 0);
    if (length <= 0) return 0;
    return (pid_t)strtol(pidText, NULL, 10);
}

static BOOL executableIsSwitcher(pid_t pid) {
    char path[PROC_PIDPATHINFO_MAXSIZE] = {0};
    if (proc_pidpath(pid, path, sizeof(path)) <= 0) return NO;
    return [[NSString stringWithUTF8String:path].lastPathComponent isEqualToString:@"touchpad_ring_test"];
}

static void terminateOtherSwitcherProcesses(void) {
    pid_t selfPID = getpid();
    int processCount = proc_listallpids(NULL, 0);
    if (processCount <= 0) return;
    size_t capacity = (size_t)processCount + 32;
    pid_t *processIDs = calloc(capacity, sizeof(pid_t));
    if (!processIDs) return;
    int found = proc_listallpids(processIDs, (int)(capacity * sizeof(pid_t)));
    if (found < 0) { free(processIDs); return; }

    NSMutableArray<NSNumber *> *oldPIDs = [NSMutableArray array];
    for (int i = 0; i < found; i++) {
        pid_t pid = processIDs[i];
        if (pid > 0 && pid != selfPID && executableIsSwitcher(pid)) {
            kill(pid, SIGTERM);
            [oldPIDs addObject:@(pid)];
            g_replacedRunningInstance = YES;
        }
    }
    free(processIDs);

    for (int attempt = 0; attempt < 20 && oldPIDs.count; attempt++) {
        [oldPIDs filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSNumber *pidNumber, NSDictionary *bindings) {
            (void)bindings;
            pid_t pid = pidNumber.intValue;
            if (kill(pid, 0) != 0 && errno == ESRCH) return NO;
            return YES;
        }]];
        if (oldPIDs.count) usleep(50000);
    }
    for (NSNumber *pidNumber in oldPIDs) kill(pidNumber.intValue, SIGKILL);
}

static BOOL claimSingleInstance(void) {
    NSString *supportDirectory = [NSHomeDirectory() stringByAppendingPathComponent:
        @"Library/Application Support/Touchpad Switcher"];
    NSError *directoryError = nil;
    if (![NSFileManager.defaultManager createDirectoryAtPath:supportDirectory
                                 withIntermediateDirectories:YES attributes:nil error:&directoryError]) {
        fprintf(stderr, "[instance] Cannot create lock directory: %s\n", directoryError.localizedDescription.UTF8String);
        return NO;
    }
    NSString *lockPath = [supportDirectory stringByAppendingPathComponent:@"instance.lock"];
    g_instanceLockFD = open(lockPath.fileSystemRepresentation, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR);
    if (g_instanceLockFD < 0) {
        perror("[instance] open lock");
        return NO;
    }

    BOOL locked = NO;
    pid_t previousPID = 0;
    for (int attempt = 0; attempt < 40; attempt++) {
        if (flock(g_instanceLockFD, LOCK_EX | LOCK_NB) == 0) {
            locked = YES;
            break;
        }
        previousPID = lockedInstancePID(g_instanceLockFD);
        g_replacedRunningInstance = YES;
        if (previousPID > 0 && previousPID != getpid()) {
            if (attempt == 0) kill(previousPID, SIGTERM);
            if (attempt == 20 && kill(previousPID, 0) == 0) kill(previousPID, SIGKILL);
        }
        usleep(50000);
    }
    if (!locked) {
        fprintf(stderr, "[instance] Timed out replacing previous instance %d.\n", previousPID);
        close(g_instanceLockFD);
        g_instanceLockFD = -1;
        return NO;
    }

    char pidText[32];
    int length = snprintf(pidText, sizeof(pidText), "%d\n", getpid());
    ftruncate(g_instanceLockFD, 0);
    pwrite(g_instanceLockFD, pidText, (size_t)length, 0);
    fsync(g_instanceLockFD);
    terminateOtherSwitcherProcesses();
    fprintf(stderr, "[instance] Running as the only Touchpad Switcher instance (pid %d).\n", getpid());
    return YES;
}

static BOOL runChromeScript(NSString *source);
static void setShortcutSectionMode(BOOL enabled);
static void pollShortcutSection(uint64_t generation);
void applyShortcutSection(void);
static BOOL shortcutSectionWanted(int trigger, BOOL fourFingersHeld);
static BOOL fourFingersCancelOpenMenu(int trigger);
static _Atomic(bool) g_fourFingerShortcutHeld = false;
static _Atomic(uint64_t) g_fourFingerReleaseCandidateNanos = 0;
static NSArray<RingEntry *> *g_standardRingEntries;
static BOOL g_shortcutSectionMode=NO;
// Start of the press that opened the menu, for the quick tap to the previous app.
static _Atomic(uint64_t) g_gestureStartNanos=0;
static const NSInteger kQuickPreviousApp=-2;

static uint64_t nowUptimeNanos(void) {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

// Raw motion since the press, in trackpad widths (mouse: 1000 points).
// Written by the touch callback or the event tap, one source per gesture.
static double g_gestureTravelX=0, g_gestureTravelY=0;
static _Atomic(uint64_t) g_revealRequestedGeneration=0;

static uint64_t gesturePressNanos(void) {
    uint64_t start=atomic_load(&g_gestureStartNanos);
    return start ? nowUptimeNanos()-start : 0;
}

static double gestureTravel(void) {
    return hypot(g_gestureTravelX,g_gestureTravelY);
}

// A short press with no card picked switches to the previous app instead.
static NSInteger selectionWithQuickTap(NSInteger selection) {
    return ringIsQuickTap(gesturePressNanos(),gestureTravel(),selection,
                          atomic_load(&g_fourFingerShortcutHeld),NO)
        ? kQuickPreviousApp : selection;
}

static void showRing(uint64_t generation);
static void diagnosticEvent(NSString *event, NSDictionary *details);

// Draws the menu of this gesture once, from any thread.
static void revealRing(uint64_t generation, NSString *reason) {
    if (atomic_exchange(&g_revealRequestedGeneration,generation)==generation) return;
    uint64_t press=gesturePressNanos();
    double travel=gestureTravel();
    dispatch_async(dispatch_get_main_queue(), ^{
        if (generation!=atomic_load(&g_gestureGeneration) || !atomic_load(&g_gestureActive) ||
            atomic_load(&g_gestureEnding)) return;
        diagnosticEvent(@"menu_reveal",@{@"reason":reason,@"pressMs":@(press/1000000),@"travel":@(travel)});
        showRing(generation);
    });
}

static void revealRingIfNeeded(NSInteger selection) {
    uint64_t generation=atomic_load(&g_gestureGeneration);
    if (atomic_load(&g_revealRequestedGeneration)==generation) return;
    if (ringShouldRevealMenu(gesturePressNanos(),gestureTravel(),selection,
                             atomic_load(&g_fourFingerShortcutHeld)))
        revealRing(generation,selection>=0 ? @"selection" : @"motion");
}

static void noteGestureMotion(double dx, double dy) {
    g_gestureTravelX+=dx;
    g_gestureTravelY+=dy;
}

// The windows are already collected and their pictures refresh right away;
// only drawing waits until the press is not a quick tap.
static void startGestureMenu(uint64_t generation) {
    g_gestureTravelX=g_gestureTravelY=0;
    atomic_store(&g_gestureStartNanos, nowUptimeNanos());
    dispatch_async(dispatch_get_main_queue(), ^{
        if (generation==atomic_load(&g_gestureGeneration) && atomic_load(&g_gestureActive))
            refreshThumbnailsNow(0, 0.15);
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)kRingQuickTapMaxNanos),
                   dispatch_get_main_queue(), ^{
        if (generation==atomic_load(&g_gestureGeneration) && atomic_load(&g_gestureActive) &&
            !atomic_load(&g_gestureEnding)) revealRing(generation,@"hold");
    });
}
_Atomic(unsigned) g_shortcutMask=kShortcutAllMask;
_Atomic(unsigned) g_persistentShortcutMask=0;
static NSArray<RingEntry *> *entriesWithPersistentShortcuts(NSArray<RingEntry *> *entries);

// Dijagnostika ide u poseban serijski red, bez pisanja na trackpad niti.
static dispatch_queue_t g_diagnosticQueue;
static int g_diagnosticFD=-1;
static NSString *g_diagnosticPath;
static NSUInteger g_diagnosticBytes=0;
static NSUInteger g_diagnosticLimit=4*1024*1024;

#pragma mark - Diagnostics

NSString *diagnosticDirectory(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/TouchpadSwitcher"];
}

static void startDiagnosticLoggingAt(NSString *directory, NSUInteger limit) {
    NSError *error=nil;
    if (![NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES
        attributes:@{NSFilePosixPermissions:@0700} error:&error]) {
        NSLog(@"Diagnostic log could not be opened: %@",error.localizedDescription);
        return;
    }
    g_diagnosticPath=[directory stringByAppendingPathComponent:@"events.jsonl"];
    g_diagnosticLimit=limit;
    g_diagnosticBytes=[NSFileManager.defaultManager attributesOfItemAtPath:g_diagnosticPath error:nil].fileSize;
    g_diagnosticFD=open(g_diagnosticPath.fileSystemRepresentation,O_CREAT|O_WRONLY|O_APPEND,0600);
    if (g_diagnosticFD<0) return;
    g_diagnosticQueue=dispatch_queue_create("touchpad.diagnostics",DISPATCH_QUEUE_SERIAL);
}

static void diagnosticEvent(NSString *event, NSDictionary *details) {
    if (!g_diagnosticQueue) return;
    NSMutableDictionary *record=[NSMutableDictionary dictionaryWithDictionary:details ?: @{}];
    record[@"event"]=event;
    record[@"time"]=@([NSDate date].timeIntervalSince1970);
    record[@"uptime"]=@(NSProcessInfo.processInfo.systemUptime);
    record[@"pid"]=@(getpid());
    record[@"generation"]=@(atomic_load(&g_gestureGeneration));
    record[@"fingers"]=@(atomic_load(&g_activeTouchCount));
    record[@"active"]=@(atomic_load(&g_gestureActive));
    record[@"ending"]=@(atomic_load(&g_gestureEnding));
    dispatch_async(g_diagnosticQueue, ^{
        @autoreleasepool {
            NSData *json=[NSJSONSerialization dataWithJSONObject:record options:NSJSONWritingSortedKeys error:nil];
            if (!json || g_diagnosticFD<0) return;
            if (g_diagnosticBytes+json.length+1>g_diagnosticLimit) {
                close(g_diagnosticFD);
                NSString *previous=[g_diagnosticPath stringByAppendingString:@".previous"];
                unlink(previous.fileSystemRepresentation);
                rename(g_diagnosticPath.fileSystemRepresentation,previous.fileSystemRepresentation);
                g_diagnosticFD=open(g_diagnosticPath.fileSystemRepresentation,O_CREAT|O_WRONLY|O_APPEND,0600);
                g_diagnosticBytes=0;
                if (g_diagnosticFD<0) return;
            }
            NSMutableData *line=[json mutableCopy];
            [line appendBytes:"\n" length:1];
            const uint8_t *bytes=line.bytes;
            NSUInteger remaining=line.length;
            while (remaining) {
                ssize_t written=write(g_diagnosticFD,bytes,remaining);
                if (written<0 && errno==EINTR) continue;
                if (written<=0) break;
                bytes+=written; remaining-=(NSUInteger)written;
                g_diagnosticBytes+=(NSUInteger)written;
            }
        }
    });
}

// Kartice za dnevnik: aplikacija, prozor, naslov i ivice, da se vidi odakle je višak.
static NSArray<NSDictionary *> *diagnosticCardList(NSArray<RingEntry *> *entries) {
    NSMutableArray *cards=[NSMutableArray array];
    for (RingEntry *entry in entries) {
        if (entry.isShortcut) continue;
        CGRect b=entry.windowBounds;
        [cards addObject:@{@"app":entry.application.localizedName ?: @"",@"id":@(entry.windowID),
                           @"title":entry.windowTitle ?: @"",@"tab":entry.tabTitle ?: @"",
                           @"bounds":[NSString stringWithFormat:@"%.0f,%.0f %.0fx%.0f",b.origin.x,b.origin.y,b.size.width,b.size.height],
                           @"space":@(entry.spaceID),@"thumb":@(entry.thumbnailData.length>0)}];
    }
    return cards;
}

static NSDictionary *diagnosticEntry(RingEntry *entry) {
    return @{@"app":entry.application.bundleIdentifier ?: @"", @"window":@(entry.windowID),
        @"chromeWindow":entry.chromeWindowID ?: @"", @"chromeTab":entry.chromeTabID ?: @"",
        @"tabIndex":@(entry.tabIndex), @"space":@(entry.spaceID),
        @"shortcut":@(entry.isShortcut), @"settings":@(entry.isSettings)};
}

static void showRing(uint64_t generation);
static void moveRingPointer(double dx, double dy, NSInteger count);
static NSInteger pointerSelection(NSInteger count, NSInteger currentIndex);
static void scheduleSelectionUpdate(uint64_t generation, NSInteger selection, NSPoint pointer);
static void finishGesture(uint64_t generation, NSInteger selection);
static const CGEventType kGestureEventType = (CGEventType)29;   // NSEventTypeGesture

#pragma mark - Mouse and keyboard activation

void persistMouseActivationSetting(int value) {
    atomic_store(&g_settingMouseButton, value);
    CFNumberRef number = CFNumberCreate(NULL, kCFNumberIntType, &value);
    CFPreferencesSetAppValue(CFSTR("MouseActivationButton"), number, kSettingsID);
    CFPreferencesAppSynchronize(kSettingsID);
    CFRelease(number);
}

static void hideSystemCursorForGesture(void) {
    if (!atomic_exchange(&g_systemCursorHidden, true)) {
        CGDisplayHideCursor(CGMainDisplayID());
    }
}

static void showSystemCursorAfterGesture(void) {
    if (atomic_exchange(&g_systemCursorHidden, false)) {
        CGDisplayShowCursor(CGMainDisplayID());
    }
}

static BOOL mouseButtonEvent(CGEventType type) {
    return type == kCGEventOtherMouseDown || type == kCGEventOtherMouseUp ||
           type == kCGEventOtherMouseDragged;
}

static void beginMouseGesture(CGEventRef event, int button) {
    if (atomic_load(&g_gestureActive) || atomic_load(&g_ringOverlayVisible)) return;
    atomic_store(&g_mouseGestureActive, true);
    atomic_store(&g_mouseGestureButton, button);
    atomic_store(&g_fourFingerShortcutHeld, false);
    atomic_store(&g_fourFingerReleaseCandidateNanos, 0);
    atomic_store(&g_gestureActive, true);
    atomic_store(&g_gestureEnding, false);
    hideSystemCursorForGesture();
    g_pointerX = 0.0;
    g_pointerY = 0.0;
    g_selectedIndex = -1;
    atomic_store(&g_gridReady, false);
    g_cursorAtGestureStart = CGEventGetLocation(event);
    uint64_t generation = atomic_fetch_add(&g_gestureGeneration, 1) + 1;
    diagnosticEvent(@"gesture_start",@{@"source":@"mouse",@"button":@(button),
        @"leftButton":@(CGEventSourceButtonState(kCGEventSourceStateHIDSystemState,kCGMouseButtonLeft))});
    NSLog(@"[mouse] button %d gesture started", button + 1);
    startGestureMenu(generation);
}

static void beginKeyboardGesture(CGEventRef event) {
    if (atomic_load(&g_gestureActive) || atomic_load(&g_ringOverlayVisible)) return;
    atomic_store(&g_keyboardGestureActive, true);
    atomic_store(&g_fourFingerShortcutHeld, false);
    atomic_store(&g_fourFingerReleaseCandidateNanos, 0);
    atomic_store(&g_gestureActive, true);
    atomic_store(&g_gestureEnding, false);
    hideSystemCursorForGesture();
    g_pointerX = 0.0;
    g_pointerY = 0.0;
    g_selectedIndex = -1;
    atomic_store(&g_gridReady, false);
    g_cursorAtGestureStart = CGEventGetLocation(event);
    uint64_t generation = atomic_fetch_add(&g_gestureGeneration, 1) + 1;
    diagnosticEvent(@"gesture_start",@{@"source":@"keyboard",
        @"leftButton":@(CGEventSourceButtonState(kCGEventSourceStateHIDSystemState,kCGMouseButtonLeft))});
    NSLog(@"[mouse] key gesture started");
    startGestureMenu(generation);
}

// Logi Options+ posts its Back/Forward button actions as a swipe from its own
// agent; trackpad gestures come from the Window Server (pid 0). Returns the
// swipe's phase and, once it ends, the activation value of its direction.
static BOOL logiSwipe(CGEventRef event, CGEventType type, NSEventPhase *phase, int *activation) {
    if (type != kGestureEventType) return NO;
    if (CGEventGetIntegerValueField(event, kCGEventSourceUnixProcessID) == 0) return NO;
    NSEvent *swipe = [NSEvent eventWithCGEvent:event];
    if (swipe.type != NSEventTypeSwipe) return NO;
    *phase = swipe.phase;
    // A positive deltaX is a swipe to the left, which AppKit treats as Back.
    *activation = swipe.deltaX > 0 ? kMouseActivationSwipeBack
        : swipe.deltaX < 0 ? kMouseActivationSwipeForward : -1;
    return YES;
}

static void releaseHeldSwipeBegin(CGEventTapProxy proxy, BOOL post) {
    if (!g_heldSwipeBegin) return;
    if (post) CGEventTapPostEvent(proxy, g_heldSwipeBegin);
    CFRelease(g_heldSwipeBegin);
    g_heldSwipeBegin = NULL;
}

static void finishMouseDrivenGesture(NSInteger selection) {
    atomic_store(&g_mouseGestureActive, false);
    atomic_store(&g_logiSwipeGestureActive, false);
    atomic_store(&g_mouseGestureButton, -1);
    atomic_store(&g_gestureEnding, true);
    uint64_t generation = atomic_load(&g_gestureGeneration);
    dispatch_async(dispatch_get_main_queue(), ^{ finishGesture(generation, selection); });
}

static void updateMouseGesture(CGEventRef event) {
    // Quartz deltas are screen points and positive Y points down. Roughly 80
    // points of travel reaches the cards, matching the short trackpad motion.
    double dx = CGEventGetIntegerValueField(event, kCGMouseEventDeltaX) / 1000.0;
    double dy = -CGEventGetIntegerValueField(event, kCGMouseEventDeltaY) / 1000.0;
    moveRingPointer(dx, dy, atomic_load(&g_windowEntryCount));
    noteGestureMotion(dx, dy);
    NSInteger selection = pointerSelection(atomic_load(&g_windowEntryCount), g_selectedIndex);
    if (selection != g_selectedIndex) g_selectedIndex = selection;
    revealRingIfNeeded(selection);
    scheduleSelectionUpdate(atomic_load(&g_gestureGeneration), g_selectedIndex,
                            selectionPointer());
    // An event tap can consume the movement while still letting the Window
    // Server advance the visible cursor on some mouse drivers. Pin it to the
    // press location after reading the raw deltas used by the ring.
    CGWarpMouseCursorPosition(g_cursorAtGestureStart);
    CGAssociateMouseAndMouseCursorPosition(true);
}

static CGEventRef filterScrollDuringRing(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *refcon) {
    (void)proxy;
    (void)event;
    (void)refcon;
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        if (g_scrollEventTap) {
            CGEventTapEnable(g_scrollEventTap, true);
            atomic_store(&g_scrollTapActive, CGEventTapIsEnabled(g_scrollEventTap));
        }
        return event;
    }

    if (atomic_load(&g_gestureActive) && (type==kCGEventKeyDown || type==kCGEventKeyUp)) {
        int key=(int)CGEventGetIntegerValueField(event,kCGKeyboardEventKeycode);
        if (key==123 || key==124) {
            if (type==kCGEventKeyDown && !CGEventGetIntegerValueField(event,kCGKeyboardEventAutorepeat))
                atomic_store(&g_pendingPageStep,key==123 ? -1 : 1);
            return NULL;
        }
    }
    if (atomic_load(&g_gestureActive) && type==kCGEventKeyDown &&
        CGEventGetIntegerValueField(event,kCGKeyboardEventKeycode)==kEscapeKeyCode) {
        uint64_t generation=atomic_load(&g_gestureGeneration);
        atomic_store(&g_gestureEnding,true);
        dispatch_async(dispatch_get_main_queue(), ^{ finishGesture(generation,-1); });
        return NULL;
    }
    int configuredButton = atomic_load(&g_settingMouseButton);
    int eventButton = mouseButtonEvent(type)
        ? (int)CGEventGetIntegerValueField(event, kCGMouseEventButtonNumber) : -1;
    CGKeyCode keyCode = (type == kCGEventKeyDown || type == kCGEventKeyUp)
        ? (CGKeyCode)CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode) : UINT16_MAX;
    BOOL keyRepeat = type == kCGEventKeyDown &&
        CGEventGetIntegerValueField(event, kCGKeyboardEventAutorepeat) != 0;
    NSEventPhase swipePhase = NSEventPhaseNone;
    int swipeActivation = -1;
    if (logiSwipe(event, type, &swipePhase, &swipeActivation)) {
        BOOL watching = atomic_load(&g_mouseButtonLearning) ||
            configuredButton == kMouseActivationSwipeBack ||
            configuredButton == kMouseActivationSwipeForward;
        if (!watching) return event;
        if (swipePhase == NSEventPhaseBegan) {
            releaseHeldSwipeBegin(proxy, YES);
            g_heldSwipeBegin = (CGEventRef)CFRetain(event);
            return NULL;
        }
        if (swipeActivation == -1) {
            releaseHeldSwipeBegin(proxy, YES);
            return event;
        }
        if (atomic_exchange(&g_mouseButtonLearning, false)) {
            releaseHeldSwipeBegin(proxy, NO);
            persistMouseActivationSetting(swipeActivation);
            NSLog(@"[mouse] learned activation %d", swipeActivation);
            dispatch_async(dispatch_get_main_queue(), ^{
                [[NSNotificationCenter defaultCenter]
                    postNotificationName:kMouseButtonLearnedNotification
                                  object:nil
                                userInfo:@{@"button": @(swipeActivation)}];
            });
            return NULL;
        }
        if (swipeActivation != configuredButton) {
            releaseHeldSwipeBegin(proxy, YES);
            return event;
        }
        releaseHeldSwipeBegin(proxy, NO);
        if (atomic_load(&g_logiSwipeGestureActive)) {
            finishMouseDrivenGesture(g_selectedIndex);
        } else if (!atomic_load(&g_gestureActive)) {
            beginMouseGesture(event, configuredButton);
            if (atomic_load(&g_mouseGestureActive)) {
                atomic_store(&g_logiSwipeGestureActive, true);
                // A swipe toggles the menu; there is no hold to wait for.
                revealRing(atomic_load(&g_gestureGeneration), @"toggle");
            }
        }
        return NULL;
    }
    if (type == kCGEventLeftMouseUp && atomic_exchange(&g_swallowLeftMouseUp, false)) {
        return NULL;
    }
    if (atomic_load(&g_logiSwipeGestureActive)) {
        if (type == kCGEventMouseMoved || type == kCGEventLeftMouseDragged ||
            type == kCGEventOtherMouseDragged) {
            updateMouseGesture(event);
            return NULL;
        }
        if (type == kCGEventLeftMouseDown) {
            atomic_store(&g_swallowLeftMouseUp, true);
            finishMouseDrivenGesture(g_selectedIndex);
            return NULL;
        }
        if (type == kCGEventKeyDown && keyCode == kEscapeKeyCode) {
            finishMouseDrivenGesture(-1);
            return NULL;
        }
    }
    BOOL ringBusy = atomic_load(&g_gestureActive) || atomic_load(&g_ringOverlayVisible) ||
        atomic_load(&g_mouseGestureActive) || atomic_load(&g_keyboardGestureActive);
    // Every left click while the menu is busy is swallowed further down.
    if (ringBusy && type == kCGEventLeftMouseDown) atomic_store(&g_ringSwallowedLeftDown, true);
    if (type == kCGEventLeftMouseUp && atomic_exchange(&g_ringSwallowedLeftDown, false)) return NULL;
    if (type == kCGEventLeftMouseUp && ringBusy) {
        diagnosticEvent(@"drag_release_during_menu", nil);
        return event;
    }
    // While recording, the next mouse button or key press (for example the
    // shortcut Logi Options+ sends for a side button) becomes the activation.
    // Escape clears the recorded button.
    BOOL learnable = type == kCGEventOtherMouseDown || (type == kCGEventKeyDown && !keyRepeat);
    if (learnable && atomic_exchange(&g_mouseButtonLearning, false)) {
        atomic_store(&g_mouseLearningEndedNanos, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));
        int learned = -1;
        if (type == kCGEventOtherMouseDown) {
            learned = eventButton;
            atomic_store(&g_learnedButtonAwaitingUp, eventButton);
        } else {
            atomic_store(&g_learnedKeyAwaitingUp, keyCode);
            if (keyCode != kEscapeKeyCode) learned = kMouseActivationKeyBase + keyCode;
        }
        persistMouseActivationSetting(learned);   // Esc (-1) clears the button
        NSLog(@"[mouse] learned activation %d", learned);
        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSNotificationCenter defaultCenter]
                postNotificationName:kMouseButtonLearnedNotification
                              object:nil
                            userInfo:@{@"button": @(learned)}];
        });
        return NULL;
    }
    if (type == kCGEventOtherMouseUp &&
        eventButton == atomic_load(&g_learnedButtonAwaitingUp)) {
        atomic_store(&g_learnedButtonAwaitingUp, -1);
        return NULL;
    }
    if (type == kCGEventKeyUp && keyCode == atomic_load(&g_learnedKeyAwaitingUp)) {
        atomic_store(&g_learnedKeyAwaitingUp, -1);
        return NULL;
    }
    int configuredKey = configuredButton >= kMouseActivationKeyBase &&
        configuredButton < kMouseActivationSwipeBack
        ? configuredButton - kMouseActivationKeyBase : -1;
    if (configuredKey >= 0 && type == kCGEventKeyDown && keyCode == configuredKey) {
        if (!keyRepeat && !atomic_load(&g_gestureActive)) beginKeyboardGesture(event);
        return NULL;
    }
    if (atomic_load(&g_keyboardGestureActive)) {
        if (type == kCGEventMouseMoved || type == kCGEventLeftMouseDragged ||
            type == kCGEventRightMouseDragged || type == kCGEventOtherMouseDragged) {
            updateMouseGesture(event);
        } else if (type == kCGEventKeyUp && keyCode == configuredKey) {
            atomic_store(&g_keyboardGestureActive, false);
            atomic_store(&g_gestureEnding, true);
            uint64_t generation = atomic_load(&g_gestureGeneration);
            NSInteger selection = selectionWithQuickTap(g_selectedIndex);
            dispatch_async(dispatch_get_main_queue(), ^{ finishGesture(generation, selection); });
        }
        return NULL;
    }
    if (configuredButton >= 2 && configuredButton < kMouseActivationKeyBase &&
        type == kCGEventOtherMouseDown &&
        eventButton == configuredButton && !atomic_load(&g_gestureActive)) {
        beginMouseGesture(event, configuredButton);
        return NULL;
    }
    if (atomic_load(&g_mouseGestureActive) && !atomic_load(&g_logiSwipeGestureActive)) {
        // With the left button held for a file drag, motion arrives as
        // LeftMouseDragged even while the menu button is down.
        if (type == kCGEventMouseMoved || type == kCGEventOtherMouseDragged ||
            type == kCGEventLeftMouseDragged || type == kCGEventRightMouseDragged) {
            updateMouseGesture(event);
        } else if (type == kCGEventOtherMouseUp &&
                   eventButton == atomic_load(&g_mouseGestureButton)) {
            finishMouseDrivenGesture(selectionWithQuickTap(g_selectedIndex));
        }
        return NULL;
    }

    BOOL isProtectedInput = type == kCGEventScrollWheel ||
                            type == kCGEventMouseMoved ||
                            type == kCGEventLeftMouseDown || type == kCGEventLeftMouseUp ||
                            type == kCGEventLeftMouseDragged ||
                            type == kCGEventRightMouseDown || type == kCGEventRightMouseUp ||
                            type == kCGEventRightMouseDragged ||
                            type == kCGEventOtherMouseDown || type == kCGEventOtherMouseUp ||
                            type == kCGEventOtherMouseDragged;
    if (!isProtectedInput) return event;
    if (atomic_load(&g_gestureActive) || atomic_load(&g_ringOverlayVisible)) {
        if (type == kCGEventScrollWheel) atomic_store(&g_suppressGestureMomentum, true);
        return NULL;
    }
    int64_t momentumPhase = type == kCGEventScrollWheel
        ? CGEventGetIntegerValueField(event, kCGScrollWheelEventMomentumPhase) : 0;
    // After lift, suppress only residual scrolling. Window focus uses mouse
    // events too; swallowing all input here could undo a completed pick.
    if (type == kCGEventScrollWheel && atomic_load(&g_scrollSuppressionActive)) {
        uint64_t nowNanos = (uint64_t)(NSProcessInfo.processInfo.systemUptime * 1000000000.0);
        uint64_t untilNanos = atomic_load(&g_scrollSuppressionUntilNanos);
        if (nowNanos < untilNanos) {
            if (momentumPhase == kCGMomentumScrollPhaseEnd) atomic_store(&g_suppressGestureMomentum, false);
            return NULL;
        }
        uint64_t expectedUntil = untilNanos;
        if (atomic_compare_exchange_strong(&g_scrollSuppressionUntilNanos, &expectedUntil, 0)) {
            atomic_store(&g_scrollSuppressionActive, false);
            if (atomic_load(&g_scrollSuppressionUntilNanos) > nowNanos) {
                atomic_store(&g_scrollSuppressionActive, true);
                return NULL;
            }
        } else if (expectedUntil > nowNanos) {
            return NULL;
        }
    }
    if (momentumPhase != kCGMomentumScrollPhaseNone && atomic_load(&g_suppressGestureMomentum)) {
        if (momentumPhase == kCGMomentumScrollPhaseEnd) atomic_store(&g_suppressGestureMomentum, false);
        return NULL;
    }
    if (type == kCGEventScrollWheel) atomic_store(&g_suppressGestureMomentum, false);
    return event;
}

static void *runScrollEventTap(void *unused) {
    (void)unused;
    @autoreleasepool {
        CGEventMask protectedInputMask = CGEventMaskBit(kCGEventScrollWheel) |
                                         CGEventMaskBit(kCGEventMouseMoved) |
                                         CGEventMaskBit(kCGEventLeftMouseDown) |
                                         CGEventMaskBit(kCGEventLeftMouseUp) |
                                         CGEventMaskBit(kCGEventLeftMouseDragged) |
                                         CGEventMaskBit(kCGEventRightMouseDown) |
                                         CGEventMaskBit(kCGEventRightMouseUp) |
                                         CGEventMaskBit(kCGEventRightMouseDragged) |
                                         CGEventMaskBit(kCGEventOtherMouseDown) |
                                         CGEventMaskBit(kCGEventOtherMouseUp) |
                                         CGEventMaskBit(kCGEventOtherMouseDragged) |
                                         CGEventMaskBit(kCGEventKeyDown) |
                                         CGEventMaskBit(kCGEventKeyUp) |
                                         CGEventMaskBit(kGestureEventType);
        g_scrollEventTap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap,
                                            kCGEventTapOptionDefault, protectedInputMask,
                                            filterScrollDuringRing, NULL);
        if (!g_scrollEventTap) {
            // Keep the existing app-targeted tap as a fallback on systems where
            // session-wide event monitoring is not available to this process.
            g_scrollEventTap = CGEventTapCreate(kCGAnnotatedSessionEventTap, kCGHeadInsertEventTap,
                                                kCGEventTapOptionDefault, protectedInputMask,
                                                filterScrollDuringRing, NULL);
        }

        CFRunLoopSourceRef source = g_scrollEventTap
            ? CFMachPortCreateRunLoopSource(kCFAllocatorDefault, g_scrollEventTap, 0) : NULL;
        if (source) {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, kCFRunLoopCommonModes);
            CGEventTapEnable(g_scrollEventTap, true);
            atomic_store(&g_scrollTapActive, CGEventTapIsEnabled(g_scrollEventTap));
            if (g_scrollTapReady) dispatch_semaphore_signal(g_scrollTapReady);
            CFRunLoopRun();
            CFRelease(source);
        } else if (g_scrollTapReady) {
            dispatch_semaphore_signal(g_scrollTapReady);
        }
    }
    return NULL;
}

static BOOL startScrollEventTap(void) {
    g_scrollTapReady = dispatch_semaphore_create(0);
    pthread_t thread;
    if (pthread_create(&thread, NULL, runScrollEventTap, NULL) != 0) return NO;
    pthread_detach(thread);
    dispatch_semaphore_wait(g_scrollTapReady,
                            dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
    return atomic_load(&g_scrollTapActive);
}

BOOL mouseInputTapActive(void) {
    return atomic_load(&g_scrollTapActive);
}

// A permission granted while the app runs: start the input filter without a
// restart. Without Accessibility CGEventTapCreate fails at once.
BOOL retryMouseInputTap(void) {
    if (atomic_load(&g_scrollTapActive)) return YES;
    if (g_scrollEventTap) {
        CGEventTapEnable(g_scrollEventTap, true);
        atomic_store(&g_scrollTapActive, CGEventTapIsEnabled(g_scrollEventTap));
        return atomic_load(&g_scrollTapActive);
    }
    BOOL started = startScrollEventTap();
    if (started) diagnosticEvent(@"input_filter", @{@"enabled": @YES, @"retry": @YES});
    return started;
}

void logDiagnosticEvent(NSString *event, NSDictionary *details) {
    diagnosticEvent(event, details);
}

static NSPoint appKitPointFromQuartz(CGPoint quartzPoint, NSScreen **screenOut) {
    for (NSScreen *screen in NSScreen.screens) {
        NSNumber *displayNumber = screen.deviceDescription[@"NSScreenNumber"];
        if (!displayNumber) continue;
        CGRect cgFrame = CGDisplayBounds(displayNumber.unsignedIntValue);
        if (CGRectContainsPoint(cgFrame, quartzPoint)) {
            if (screenOut) *screenOut = screen;
            return NSMakePoint(screen.frame.origin.x + quartzPoint.x - CGRectGetMinX(cgFrame),
                               screen.frame.origin.y + CGRectGetMaxY(cgFrame) - quartzPoint.y);
        }
    }
    NSScreen *screen = NSScreen.mainScreen;
    if (screenOut) *screenOut = screen;
    return NSMakePoint(quartzPoint.x, screen.frame.origin.y + screen.frame.size.height - quartzPoint.y);
}

static void ensurePanel(NSScreen *screen) {
    if (g_panel) return;
    g_panel = [[RingPanel alloc] initWithContentRect:screen.frame
                                           styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                             backing:NSBackingStoreBuffered
                                               defer:NO];
    g_panel.opaque = NO;
    g_panel.backgroundColor = NSColor.clearColor;
    g_panel.hasShadow = YES;
    // Keep the radial selector visible above full-screen browser/app windows.
    g_panel.level = NSPopUpMenuWindowLevel + 1;
    g_panel.hidesOnDeactivate = NO;
    // No window animation: macOS zoomed the blurred backdrop in; it appears at once.
    g_panel.animationBehavior = NSWindowAnimationBehaviorNone;
    // The full-screen panel also catches scrolling if the Quartz event tap
    // misses a trackpad event or is temporarily disabled by the system.
    g_panel.ignoresMouseEvents = NO;
    g_panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                                 NSWindowCollectionBehaviorFullScreenAuxiliary |
                                 NSWindowCollectionBehaviorStationary;
    // A separate window lets the existing window-server blur act on the
    // moving screenshot exactly as it acts on the real desktop.
    NSRect contentFrame = NSMakeRect(0, 0, NSWidth(screen.frame), NSHeight(screen.frame));
    g_snapshotPanel = [[RingPanel alloc] initWithContentRect:screen.frame
        styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
          backing:NSBackingStoreBuffered defer:NO];
    g_snapshotPanel.opaque = NO;
    g_snapshotPanel.backgroundColor = NSColor.clearColor;
    g_snapshotPanel.hasShadow = NO;
    g_snapshotPanel.level = g_panel.level;
    g_snapshotPanel.hidesOnDeactivate = NO;
    g_snapshotPanel.animationBehavior = NSWindowAnimationBehaviorNone;
    g_snapshotPanel.ignoresMouseEvents = YES;
    g_snapshotPanel.collectionBehavior = g_panel.collectionBehavior;
    NSView *snapshotContent = [[NSView alloc] initWithFrame:contentFrame];
    snapshotContent.wantsLayer = YES;
    NSView *content = [[NSView alloc] initWithFrame:contentFrame];
    content.wantsLayer = YES;
    g_magnifiedBackdrop = [CALayer layer];
    g_magnifiedBackdrop.frame = snapshotContent.bounds;
    g_magnifiedBackdrop.contentsGravity = kCAGravityResizeAspectFill;
    g_magnifiedBackdrop.hidden = YES;
    g_magnifiedBackdrop.opacity = 0;
    [snapshotContent.layer addSublayer:g_magnifiedBackdrop];
    g_snapshotPanel.contentView = snapshotContent;
    g_dimView = [[NSView alloc] initWithFrame:contentFrame];
    g_dimView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    g_dimView.wantsLayer = YES;
    [content addSubview:g_dimView];
    g_glowView = [[SectorGlowView alloc] initWithFrame:contentFrame];
    g_glowView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [content addSubview:g_glowView];
    g_ringView = [[RingView alloc] initWithFrame:contentFrame];
    g_ringView.wantsLayer = YES;
    g_ringView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    g_ringView.glowView = g_glowView;
    g_ringView.entries = g_windowEntries;
    g_ringView.selectedIndex = -1;
    [content addSubview:g_ringView];
    g_panel.contentView = content;
}

#pragma mark - Showing the menu

// The window server blurs what is behind the panel on the GPU, so the blur
// costs no drawing in this process.
static void setPanelBlur(int radius) {
    if (g_panel) CGSSetWindowBackgroundBlurRadius(CGSMainConnectionID(), g_panel.windowNumber, radius);
}

// An enlarged screenshot provides real magnification. Its extra margin allows
// movement in either direction without exposing an edge of the captured image.
static void moveMagnifiedBackdrop(NSPoint pointer) {
    if (!g_magnifiedBackdrop || g_magnifiedBackdrop.hidden) return;
    NSSize size = g_panel.contentView.bounds.size;
    if (gridLayoutOn()) {
        pointer.x=2*(atomic_load(&g_gridOriginX)+pointer.x*atomic_load(&g_gridStepX))/MAX(1,size.width)-1;
        pointer.y=2*(atomic_load(&g_gridOriginY)-pointer.y*atomic_load(&g_gridStepY))/MAX(1,size.height)-1;
    }
    CGFloat zoom = 1.0 + atomic_load(&g_settingBackdropZoom) / 100.0;
    CGFloat x = fmax(-1.0, fmin(1.0, pointer.x));
    CGFloat y = fmax(-1.0, fmin(1.0, pointer.y));
    // Keep a small overscan at the farthest pointer position. At the exact
    // margin, pixel rounding can reveal a seam along the display edge.
    CGFloat marginX = size.width * (zoom - 1.0) * 0.425;
    CGFloat marginY = size.height * (zoom - 1.0) * 0.425;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    g_magnifiedBackdrop.bounds = CGRectMake(0, 0, size.width, size.height);
    g_magnifiedBackdrop.position = CGPointMake(size.width / 2.0 - x * marginX,
                                                size.height / 2.0 - y * marginY);
    g_magnifiedBackdrop.transform = CATransform3DMakeScale(zoom, zoom, 1.0);
    [CATransaction commit];
}

static void captureMagnifiedBackdrop(NSScreen *screen, uint64_t generation, int attempt) {
    NSNumber *displayNumber = screen.deviceDescription[@"NSScreenNumber"];
    if (!atomic_load(&g_settingThumbnails) || !displayNumber || atomic_load(&g_settingBackdropZoom) == 0) return;
    CGDirectDisplayID displayID = displayNumber.unsignedIntValue;
    NSInteger captureWidth = (NSInteger)lround(NSWidth(screen.frame));
    NSInteger captureHeight = (NSInteger)lround(NSHeight(screen.frame));
    static dispatch_queue_t captureQueue;
    if (!captureQueue) captureQueue = dispatch_queue_create("touchpad.ring.backdrop",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    dispatch_async(captureQueue, ^{
        if (!atomic_load(&g_settingThumbnails) || generation != atomic_load(&g_gestureGeneration)) return;
        if (!CGPreflightScreenCaptureAccess()) return;
        [SCShareableContent getShareableContentExcludingDesktopWindows:NO onScreenWindowsOnly:YES
            completionHandler:^(SCShareableContent *content, NSError *error) {
            if (!atomic_load(&g_settingThumbnails) || generation != atomic_load(&g_gestureGeneration)) return;
            if (error) {
                diagnosticEvent(@"backdrop_failed", @{@"stage":@"list", @"error":error.localizedDescription ?: @"unknown"});
                return;
            }
            SCDisplay *display = nil;
            SCRunningApplication *ownApp = nil;
            for (SCDisplay *candidate in content.displays)
                if (candidate.displayID == displayID) { display = candidate; break; }
            for (SCRunningApplication *candidate in content.applications)
                if (candidate.processID == getpid()) { ownApp = candidate; break; }
            if (!display || !ownApp) {
                if (attempt < 2) {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 40 * NSEC_PER_MSEC),
                                   dispatch_get_main_queue(), ^{
                        captureMagnifiedBackdrop(screen, generation, attempt + 1);
                    });
                } else {
                    diagnosticEvent(@"backdrop_failed", @{@"stage":@"filter",
                        @"display":@(display != nil), @"ownApp":@(ownApp != nil)});
                }
                return;
            }
            // Excluding this app prevents the visible menu from photographing itself.
            SCContentFilter *filter = [[SCContentFilter alloc] initWithDisplay:display
                excludingApplications:@[ownApp] exceptingWindows:@[]];
            SCStreamConfiguration *configuration = [SCStreamConfiguration new];
            configuration.width = captureWidth;
            configuration.height = captureHeight;
            [SCScreenshotManager captureImageWithFilter:filter configuration:configuration
                completionHandler:^(CGImageRef captured, NSError *captureError) {
                if (!captured || captureError) {
                    if (attempt < 2) {
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 40 * NSEC_PER_MSEC),
                                       dispatch_get_main_queue(), ^{
                            captureMagnifiedBackdrop(screen, generation, attempt + 1);
                        });
                    } else {
                        diagnosticEvent(@"backdrop_failed", @{@"stage":@"capture",
                            @"error":captureError.localizedDescription ?: @"empty image"});
                    }
                    return;
                }
                CGImageRef retained = CGImageRetain(captured);
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (atomic_load(&g_settingThumbnails) && generation == atomic_load(&g_gestureGeneration) &&
                        atomic_load(&g_ringOverlayVisible) && atomic_load(&g_gestureActive)) {
                        [g_snapshotPanel setFrame:screen.frame display:NO];
                        [CATransaction begin];
                        [CATransaction setDisableActions:YES];
                        g_magnifiedBackdrop.contents = (__bridge id)retained;
                        g_magnifiedBackdrop.hidden = NO;
                        g_magnifiedBackdrop.opacity = 1;
                        [CATransaction commit];
                        moveMagnifiedBackdrop(g_ringView.lastPointer);
                        CAMediaTimingFunction *easing = [CAMediaTimingFunction
                            functionWithControlPoints:0.35 :0.0 :0.25 :1.0];
                        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
                        fade.fromValue = @0;
                        fade.toValue = @1;
                        fade.duration = 1.0;
                        fade.timingFunction = easing;
                        [g_magnifiedBackdrop addAnimation:fade forKey:@"backdropFadeIn"];
                        // The screenshot starts at its final scale. Scaling it
                        // from 1 while the pointer is already offset can expose
                        // an edge during a fast gesture.
                        // Order the panel only after the fade exists, so
                        // its first visible frame cannot flash at full opacity.
                        [g_snapshotPanel orderWindow:NSWindowBelow relativeTo:g_panel.windowNumber];
                        diagnosticEvent(@"backdrop_ready", nil);
                    }
                    CGImageRelease(retained);
                });
            }];
        }];
    });
}

static void refreshChromeMembershipForRing(uint64_t generation);

// The grid fits many more cards on one screen than the ring.
static NSUInteger ringPageLimit(void) { return gridLayoutOn() ? 60 : 10; }

static NSArray<RingEntry *> *ringEntriesOnPage(NSArray<RingEntry *> *entries,NSUInteger page) {
    const NSUInteger limit=ringPageLimit();
    if (entries.count<=limit) return entries;
    NSUInteger pages=MAX((NSUInteger)1,(entries.count+limit-1)/limit);
    NSUInteger start=MIN(page,pages-1)*limit;
    return [entries subarrayWithRange:NSMakeRange(start,MIN(limit,entries.count-start))];
}

static void configureRingPage(NSArray<RingEntry *> *entries,NSUInteger page) {
    g_ringPageEntries=entries;
    NSUInteger pages=MAX((NSUInteger)1,(entries.count+ringPageLimit()-1)/ringPageLimit());
    g_ringPage=MIN(page,pages-1);
    g_windowEntries=ringEntriesOnPage(entries,g_ringPage);
    atomic_store(&g_windowEntryCount,(int)g_windowEntries.count);
    if (g_panel) {
        NSSize size=g_panel.contentView.bounds.size;
        CGFloat footer=pages>1 ? 48 : 0;
        g_ringView.frame=NSMakeRect(0,footer,size.width,size.height-footer);
        g_ringView.anchorPoint=NSMakePoint(size.width/2,(size.height-footer)/2);
        if (!g_ringPageLabel) {
            g_ringPageLabel=[NSTextField labelWithString:@""];
            g_ringPageLabel.alignment=NSTextAlignmentCenter;
            g_ringPageLabel.textColor=NSColor.whiteColor;
            g_ringPageLabel.font=[NSFont systemFontOfSize:14 weight:NSFontWeightMedium];
            [g_panel.contentView addSubview:g_ringPageLabel];
        }
        g_ringPageLabel.hidden=pages<=1;
        g_ringPageLabel.frame=NSMakeRect(size.width/2-240,14,480,22);
        g_ringPageLabel.stringValue=[NSString stringWithFormat:@"←   Previous      %lu / %lu      Next   →",(unsigned long)g_ringPage+1,(unsigned long)pages];
    }
}

static void changeRingPage(NSInteger direction) {
    if (!atomic_load(&g_gestureActive) || atomic_load(&g_gestureEnding) || !g_ringPageEntries.count) return;
    NSInteger pages=(NSInteger)((g_ringPageEntries.count+ringPageLimit()-1)/ringPageLimit());
    NSInteger next=(NSInteger)g_ringPage+direction;
    if (next<0 || next>=pages) return;
    configureRingPage(g_ringPageEntries,(NSUInteger)next);
    g_selectedIndex=-1; g_pointerX=g_pointerY=0;
    atomic_store(&g_gridReady,false);
    os_unfair_lock_lock(&g_selectionLock);
    g_pendingSelection=-1; g_pendingPointer=NSZeroPoint;
    os_unfair_lock_unlock(&g_selectionLock);
    g_ringView.entries=g_windowEntries;
    g_ringView.layoutEntries=nil;
    g_ringView.selectedIndex=-1;
    [g_ringView prepareCardLayout];   // grid columns for the new page
    if (gridLayoutOn()) snapGridCursor(0,(NSInteger)g_windowEntries.count);
    [g_ringView updateCardLayersAnimated:NO refreshContents:YES];
    [g_ringView updateHubAnimated:NO];
    [g_ringView movePointerTo:selectionPointer()];
    [g_ringView setNeedsDisplay:YES];
    diagnosticEvent(@"ring_page",@{@"page":@(g_ringPage+1),@"pages":@(pages)});
}

static RingEntry *frontWindowEntry(NSArray<RingEntry *> *entries) {
    pid_t frontPID = NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
    if (frontPID <= 0 || frontPID == getpid()) return nil;
    NSArray *windows = CFBridgingRelease(CGWindowListCopyWindowInfo(
        kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
    for (NSDictionary *info in windows) {
        if ([info[(id)kCGWindowOwnerPID] intValue] != frontPID ||
            [info[(id)kCGWindowLayer] intValue] != 0) continue;
        CGWindowID windowID = [info[(id)kCGWindowNumber] unsignedIntValue];
        for (RingEntry *entry in entries) {
            if (entry.windowID == windowID && entry.application.processIdentifier == frontPID &&
                !entry.isShortcut && !entry.isSettings && (!entry.isTab || entry.isSelectedTab))
                return entry;
        }
    }
    return nil;
}

// Prozori koji više ne postoje. CG spisak je trenutan; pun sken preko
// Accessibility-ja i AppleScript-a kasni, pa prvi ulazak u meni ne čeka njega.
static NSArray<RingEntry *> *entriesStillOpen(NSArray<RingEntry *> *entries) {
    if (!entries.count) return entries;
    CFArrayRef windows = CGWindowListCopyWindowInfo(kCGWindowListOptionAll | kCGWindowListExcludeDesktopElements,
                                                    kCGNullWindowID);
    if (!windows) return entries;
    NSMutableSet<NSNumber *> *liveIDs = [NSMutableSet set];
    NSMutableSet<NSNumber *> *pidsWithUserWindow = [NSMutableSet set];
    for (NSDictionary *info in (__bridge NSArray *)windows) {
        if ([info[(id)kCGWindowLayer] intValue] != 0) continue;
        NSNumber *windowID = info[(id)kCGWindowNumber];
        if (windowID) [liveIDs addObject:windowID];
        NSDictionary *bounds = info[(id)kCGWindowBounds];
        if (![bounds isKindOfClass:NSDictionary.class]) continue;
        NSString *title = info[(id)kCGWindowName];
        BOOL titled = [title isKindOfClass:NSString.class] && title.length > 0;
        BOOL onScreen = [info[(id)kCGWindowIsOnscreen] boolValue];
        // Skriveni prozor bez naslova je pomoćna površina (Terminal, WhatsApp),
        // ne razlog da kartica ostane. Stage Manager smanjuje pravi prozor.
        BOOL tiny = [bounds[@"Width"] doubleValue] < 100 || [bounds[@"Height"] doubleValue] < 60;
        if (tiny && !(onScreen && titled)) continue;
        if (!titled && !onScreen) continue;
        NSNumber *pid = info[(id)kCGWindowOwnerPID];
        if (pid) [pidsWithUserWindow addObject:pid];
    }
    CFRelease(windows);

    BOOL groupByApp = atomic_load(&g_settingCardGrouping) == CardGroupingApps;
    NSMutableArray<RingEntry *> *open = [NSMutableArray arrayWithCapacity:entries.count];
    for (RingEntry *entry in entries) {
        if (entry.isShortcut || entry.isSettings) { [open addObject:entry]; continue; }
        NSRunningApplication *app = entry.application;
        if (!app || app.isTerminated) continue;
        pid_t pid = app.processIdentifier;
        if (pid > 0 && kill(pid, 0) != 0 && errno == ESRCH) continue;
        BOOL chrome = [app.bundleIdentifier isEqualToString:@"com.google.Chrome"];
        if (groupByApp && !chrome) {
            if ([pidsWithUserWindow containsObject:@(pid)]) [open addObject:entry];
            continue;
        }
        if (entry.windowID != kCGNullWindowID) {
            if ([liveIDs containsObject:@(entry.windowID)]) [open addObject:entry];
            continue;
        }
        if ([pidsWithUserWindow containsObject:@(pid)]) [open addObject:entry];
    }
    return open.count == entries.count ? entries : open;
}

static NSArray<RingEntry *> *entriesWithoutClosedChromeTabs(NSArray<RingEntry *> *entries);

static void dropClosedWindowsFromCache(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ dropClosedWindowsFromCache(); });
        return;
    }
    if (atomic_load(&g_gestureActive) || atomic_load(&g_ringOverlayVisible)) return;
    NSArray<RingEntry *> *open = entriesStillOpen(g_windowEntries);
    if (open == g_windowEntries) return;
    diagnosticEvent(@"closed_windows_dropped", @{@"before":@(g_windowEntries.count), @"after":@(open.count)});
    g_windowEntries = open;
    atomic_store(&g_windowEntryCount, (int)open.count);
    if (g_ringView) g_ringView.entries = open;
}

static void showRing(uint64_t generation) {
    if (generation != atomic_load(&g_gestureGeneration) || !atomic_load(&g_gestureActive)) return;
    refreshSystemGestureConflicts();
    if (atomic_load(&g_systemGestureConflicts)) {
        cancelGestureForSystemConflict();
        requestGestureConflictNotice();
        return;
    }
    if (atomic_load(&g_ringShownGeneration) == generation) return;
    // Upit za tabove je krenuo kad je tab uništen. Prvi kadar čeka njega,
    // najviše kratko, da se zatvoren tab uopšte ne nacrta.
    if (atomic_load(&g_chromeConfirmBlocksMenu) && atomic_load(&g_chromeConfirmInFlight) &&
        g_ringWaitGeneration != generation) {
        BOOL hasChromeTabs = NO;
        for (RingEntry *entry in g_windowEntries) if (entry.chromeTabID.length) { hasChromeTabs = YES; break; }
        if (hasChromeTabs) {
            g_ringWaitGeneration = generation;
            diagnosticEvent(@"menu_wait_chrome", nil);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                if (g_ringWaitGeneration == generation && atomic_load(&g_gestureGeneration) == generation &&
                    atomic_load(&g_gestureActive) && atomic_load(&g_ringShownGeneration) != generation)
                    showRing(generation);
            });
            return;
        }
    }
    g_ringWaitGeneration = 0;
    NSArray<RingEntry *> *openEntries = entriesWithoutClosedChromeTabs(entriesStillOpen(g_windowEntries));
    if (openEntries != g_windowEntries) {
        diagnosticEvent(@"menu_dropped_closed", @{@"before":@(g_windowEntries.count), @"after":@(openEntries.count)});
        g_windowEntries = openEntries;
        atomic_store(&g_windowEntryCount, (int)openEntries.count);
    }
    NSScreen *screen = nil;
    (void)appKitPointFromQuartz(g_cursorAtGestureStart, &screen); // Cursor chooses the display only.
    ensurePanel(screen);
    g_currentRingEntry = atomic_load(&g_settingCurrentWindowInCenter) ? frontWindowEntry(g_windowEntries) : nil;
    if (g_currentRingEntry) {
        NSMutableArray<RingEntry *> *otherEntries = [g_windowEntries mutableCopy];
        [otherEntries removeObjectIdenticalTo:g_currentRingEntry];
        g_windowEntries = otherEntries;
    }
    g_windowEntries=entriesWithPersistentShortcuts(g_windowEntries);
    atomic_store(&g_windowEntryCount,(int)g_windowEntries.count);
    g_standardRingEntries=g_windowEntries;
    g_shortcutSectionMode=NO;
    atomic_store(&g_pendingPageStep,0);
    configureRingPage(g_standardRingEntries,0);
    CGFloat width = NSWidth(g_ringView.bounds), height = NSHeight(g_ringView.bounds);
    NSPoint anchor = NSMakePoint(width / 2.0, height / 2.0);
    g_ringView.entries = g_windowEntries;
    g_ringView.currentEntry = g_currentRingEntry;
    g_ringView.selectedIndex = -1;
    g_ringView.anchorPoint = anchor;
    g_ringView.layoutEntries = nil;
    [g_ringView prepareCardLayout];
    if (gridLayoutOn()) {
        // Like Alt-Tab, the grid starts on the window in front.
        RingEntry *front = frontWindowEntry(g_windowEntries);
        NSUInteger index = front ? [g_windowEntries indexOfObjectIdenticalTo:front] : NSNotFound;
        snapGridCursor(index == NSNotFound ? 0 : (NSInteger)index, (NSInteger)g_windowEntries.count);
        // Motion made before the menu was drawn moves on from that card.
        double movedX = g_pointerX, movedY = g_pointerY;
        g_pointerX = g_pointerY = 0;
        moveRingPointer(movedX, movedY, atomic_load(&g_windowEntryCount));
    }
    // The pick made before drawing stays, now over the cards on screen.
    g_selectedIndex = pointerSelection(atomic_load(&g_windowEntryCount), -1);
    [g_ringView resetSelectionVisuals];
    g_ringView.selectedIndex = g_selectedIndex;
    [g_ringView movePointerTo:selectionPointer()];
    [g_panel setFrame:screen.frame display:NO];
    // The same window-server blur stays active before and after the screenshot
    // panel fades in behind this one.
    int blurRadius = atomic_load(&g_settingBlurRadius);
    BOOL captureBackdrop = atomic_load(&g_settingThumbnails) &&
        atomic_load(&g_settingBackdropZoom) > 0 && CGPreflightScreenCaptureAccess();
    setPanelBlur(blurRadius);
    NSColor *backdrop = g_backdropColor ?: [NSColor colorWithSRGBRed:0.02 green:0.02 blue:0.02 alpha:1];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    g_dimView.layer.backgroundColor =
        [backdrop colorWithAlphaComponent:atomic_load(&g_settingBackdropDimming) / 100.0].CGColor;
    [CATransaction commit];
    [g_ringView setNeedsDisplay:YES];
    // Avoid forcing a synchronous draw before the panel is ordered onscreen.
    atomic_store(&g_ringOverlayVisible, true);
    // The previous menu may still be fading out after a pick; a zero-length
    // animation replaces that fade.
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
        context.duration = 0;
        g_panel.animator.alphaValue = 1.0;
        g_snapshotPanel.animator.alphaValue = 1.0;
    } completionHandler:nil];
    g_panel.ignoresMouseEvents = NO;
    [g_panel orderFrontRegardless];
    atomic_store(&g_ringShownGeneration, generation);
    if (captureBackdrop) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 16 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            captureMagnifiedBackdrop(screen, generation, 0);
        });
    }
    if (shortcutSectionWanted(atomic_load(&g_settingShortcutTrigger),
                              atomic_load(&g_fourFingerShortcutHeld)))
        setShortcutSectionMode(YES);
    pollShortcutSection(generation);
    diagnosticEvent(@"menu_open",@{@"entries":@(g_windowEntries.count),@"shortcuts":@(g_shortcutSectionMode),
                                    @"cards":diagnosticCardList(g_windowEntries)});
    fprintf(stderr, "[ring] overlay shown at screen center; %lu entries\n", (unsigned long)g_windowEntries.count);

    // The cached ring is already on screen. Fresh pictures of the visible
    // windows, above all the one being left, replace it as they arrive.
    refreshThumbnailsNow(0, 0.15);


    refreshChromeMembershipForRing(generation);

}

static AXUIElementRef findTabButton(AXUIElementRef parent, NSString *title, int depth);
static BOOL setChromeActiveTabWithIndex(pid_t pid, NSString *windowID, NSString *tabID, NSUInteger tabIndex1Based);
static NSString *chromeActiveTab(pid_t pid, NSString *windowID, NSString **urlOut);

#pragma mark - Raising the picked window

// A minimized window stays on its desktop, so its space id still matches.
// Only a window whose desktop is not visible needs the Space switch path.
static BOOL windowIsOnAnotherSpace(CGWindowID windowID, uint64_t fallbackSpaceID) {
    uint64_t spaceID = windowID != kCGNullWindowID ? spaceIDForWindow(windowID) : 0;
    if (!spaceID) spaceID = fallbackSpaceID;
    if (!spaceID) return NO;
    NSSet<NSNumber *> *active = activeSpaceIDs();
    return active.count > 0 && ![active containsObject:@(spaceID)];
}

static void activateApplication(NSRunningApplication *application) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    // Only the application, not every one of its windows.
    [application activateWithOptions:NSApplicationActivateIgnoringOtherApps];
#pragma clang diagnostic pop
}

// Our own settings window in front of every other app, as Diktat does it.
// The newer [NSApp activate] only asks, and macOS kept the window behind the
// app that was active when the menu bar icon was clicked.
void activateSelf(void) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    [NSApp activateIgnoringOtherApps:YES];
#pragma clang diagnostic pop
}

// Brings one exact window to the front and switches to its Space, including
// a full-screen space, the way AltTab does. Needs no Accessibility access.
// Private SkyLight calls, looked up at run time; missing ones just return NO.
typedef CGError (*SetFrontProcessWithOptionsFunction)(ProcessSerialNumber *, CGWindowID, uint32_t);
typedef CGError (*PostEventRecordToFunction)(ProcessSerialNumber *, uint8_t *);
static BOOL focusWindowExactly(pid_t pid, CGWindowID windowID) {
    static SetFrontProcessWithOptionsFunction setFrontProcess;
    static PostEventRecordToFunction postEventRecord;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY);
        setFrontProcess = (SetFrontProcessWithOptionsFunction)dlsym(RTLD_DEFAULT, "_SLPSSetFrontProcessWithOptions");
        postEventRecord = (PostEventRecordToFunction)dlsym(RTLD_DEFAULT, "SLPSPostEventRecordTo");
    });
    if (!setFrontProcess || !postEventRecord || windowID == kCGNullWindowID) return NO;
    ProcessSerialNumber process = {0, 0};
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    if (GetProcessForPID(pid, &process) != noErr) return NO;
#pragma clang diagnostic pop
    const uint32_t kUserGenerated = 0x200;
    if (setFrontProcess(&process, windowID, kUserGenerated) != kCGErrorSuccess) return NO;
    // Make it the key window of its app (the event record AltTab and yabai use).
    uint8_t record[0xf8] = {0};
    record[0x04] = 0xf8;
    record[0x3a] = 0x10;
    memcpy(record + 0x3c, &windowID, sizeof(windowID));
    memset(record + 0x20, 0xff, 0x10);
    record[0x08] = 0x01;
    postEventRecord(&process, record);
    record[0x08] = 0x02;
    postEventRecord(&process, record);
    return YES;
}

// Returns NO when the pick was skipped; attempts lists what was tried.
static BOOL tryRaisingWindowForEntry(RingEntry *entry, uint64_t generation, NSMutableArray<NSString *> *attempts) {
    if (generation != atomic_load(&g_gestureGeneration)) {
        diagnosticEvent(@"activation_skipped",@{@"requestedGeneration":@(generation),@"reason":@"new_gesture",@"entry":diagnosticEntry(entry)});
        return NO;
    }
    if (!entry.application || entry.application.isTerminated) {
        diagnosticEvent(@"activation_skipped",@{@"reason":@"app_missing",@"entry":diagnosticEntry(entry)});
        return NO;
    }
    diagnosticEvent(@"activation_start",@{@"entry":diagnosticEntry(entry)});
    pid_t pid = entry.application.processIdentifier;

    // Activating the app first lands on its window on THIS desktop, and the
    // following exact focus is dropped while that animation runs. AX raise
    // never changes Space, so after a successful switch it would pull the
    // previous desktop back. Chrome's tab is selected only once we are there.
    if (windowIsOnAnotherSpace(entry.windowID, entry.spaceID)) {
        BOOL switched = focusWindowExactly(pid, entry.windowID);
        [attempts addObject:switched ? @"space_focus" : @"space_focus_failed"];
        diagnosticEvent(@"space_focus", @{@"success":@(switched), @"space":@(entry.spaceID),
            @"entry":diagnosticEntry(entry)});
        if (switched) {
            if (generation == atomic_load(&g_gestureGeneration) && entry.isTab && entry.chromeWindowID.length) {
                BOOL tabSwitched = setChromeActiveTabWithIndex(pid, entry.chromeWindowID, entry.chromeTabID,
                                                                entry.tabIndex + 1);
                [attempts addObject:tabSwitched ? @"chrome_tab" : @"chrome_tab_failed"];
                diagnosticEvent(@"chrome_activation", @{@"success":@(tabSwitched), @"entry":diagnosticEntry(entry)});
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC), g_windowActivationQueue, ^{
                    if (generation != atomic_load(&g_gestureGeneration) || atomic_load(&g_gestureActive)) return;
                    NSString *actual = chromeActiveTab(pid, entry.chromeWindowID, NULL);
                    diagnosticEvent(@"chrome_verify", @{@"expected":entry.chromeTabID ?: @"", @"actual":actual ?: @"",
                        @"window":entry.chromeWindowID, @"readable":@(actual != nil),
                        @"matches":@(actual && [actual isEqualToString:entry.chromeTabID])});
                });
            }
            return YES;
        }
    }

    // Chrome profiles are separate windows in one app. Activating Chrome keeps
    // the last used profile in front unless that window is made index 1.
    if (generation == atomic_load(&g_gestureGeneration) && entry.isTab &&
        entry.chromeWindowID.length) {
        BOOL switched = setChromeActiveTabWithIndex(entry.application.processIdentifier, entry.chromeWindowID, entry.chromeTabID,
                                                    entry.tabIndex + 1);
        [attempts addObject:switched ? @"chrome_tab" : @"chrome_tab_failed"];
        diagnosticEvent(@"chrome_activation",@{@"success":@(switched),@"entry":diagnosticEntry(entry)});
        if (switched) {
            [attempts addObject:focusWindowExactly(pid, entry.windowID) ? @"sls_front_window" : @"sls_front_window_failed"];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,200*NSEC_PER_MSEC),g_windowActivationQueue, ^{
                if (generation!=atomic_load(&g_gestureGeneration) || atomic_load(&g_gestureActive)) {
                    diagnosticEvent(@"chrome_verify_skipped",@{@"reason":@"new_gesture",@"requestedGeneration":@(generation)});
                    return;
                }
                NSString *actual=chromeActiveTab(entry.application.processIdentifier,entry.chromeWindowID,NULL);
                diagnosticEvent(@"chrome_verify",@{@"expected":entry.chromeTabID ?: @"",@"actual":actual ?: @"",
                    @"window":entry.chromeWindowID,@"readable":@(actual!=nil),
                    @"matches":@(actual && [actual isEqualToString:entry.chromeTabID])});
            });
            return YES;
        }
        NSLog(@"[Chrome tabs] could not activate window %@ tab %@ index %lu",
              entry.chromeWindowID, entry.chromeTabID, (unsigned long)(entry.tabIndex + 1));
    }

    // The exact window, even in another Space or full screen (SkyLight, as
    // AltTab does). Measured 2026-11-16 without Accessibility: it reliably
    // brings the app forward, but among the app's own windows the one in
    // front stays in front (WhatsApp call window under the main one, a second
    // Chrome window: 3 of 13 tries). Only the AX raise below orders the exact
    // window, so it runs whenever Accessibility is allowed.
    [attempts addObject:focusWindowExactly(pid, entry.windowID) ? @"sls_front_window" : @"sls_front_window_failed"];

    // Without the permission every AX call fails with -25211 (API disabled)
    // and only adds delay, so it is not attempted.
    BOOL accessibilityAllowed = AXIsProcessTrusted() && !g_ignoreAccessibilityForDiagnostics;
    if (!accessibilityAllowed) {
        [attempts addObject:@"ax_unavailable"];
        return YES;
    }

    AXUIElementRef bestWindow = NULL;
    if (entry.accessibilityWindowObject) {
        bestWindow = (AXUIElementRef)CFRetain((__bridge AXUIElementRef)entry.accessibilityWindowObject);
        AXUIElementSetMessagingTimeout(bestWindow, 0.25f);
        AXError raiseErr = AXUIElementPerformAction(bestWindow, kAXRaiseAction);
        [attempts addObject:raiseErr == kAXErrorSuccess ? @"ax_raise" : [NSString stringWithFormat:@"ax_raise_error_%d", raiseErr]];
        if (raiseErr != kAXErrorSuccess && raiseErr != kAXErrorActionUnsupported) {
            CFRelease(bestWindow);
            bestWindow = NULL;
        }
    }

    if (!bestWindow) {
        if (generation != atomic_load(&g_gestureGeneration)) return NO;
        AXUIElementRef appElement = AXUIElementCreateApplication(entry.application.processIdentifier);
        if (appElement) {
            AXUIElementSetMessagingTimeout(appElement, 0.3f);
            CFTypeRef windowsValue = NULL;
            AXError error = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute, &windowsValue);
            double bestScore = DBL_MAX;
            if (error == kAXErrorSuccess && windowsValue && CFGetTypeID(windowsValue) == CFArrayGetTypeID()) {
                CFArrayRef windows = (CFArrayRef)windowsValue;
                for (CFIndex i = 0; i < CFArrayGetCount(windows); i++) {
                    AXUIElementRef window = (AXUIElementRef)CFArrayGetValueAtIndex(windows, i);
                    CFTypeRef titleValue = NULL;
                    NSString *axTitle = nil;
                    if (AXUIElementCopyAttributeValue(window, kAXTitleAttribute, &titleValue) == kAXErrorSuccess && titleValue) {
                        axTitle = CFBridgingRelease(titleValue);
                    }

                    BOOL titleMatch = axTitle.length > 0 && entry.windowTitle.length > 0 &&
                        [axTitle localizedCaseInsensitiveCompare:entry.windowTitle] == NSOrderedSame;
                    double score = titleMatch ? 0.0 : 1000000.0;

                    CFTypeRef positionValue = NULL, sizeValue = NULL;
                    CGPoint position = CGPointZero;
                    CGSize size = CGSizeZero;
                    BOOL hasPosition = AXUIElementCopyAttributeValue(window, kAXPositionAttribute, &positionValue) == kAXErrorSuccess &&
                        positionValue && AXValueGetTypeID() == CFGetTypeID(positionValue) &&
                        AXValueGetValue((AXValueRef)positionValue, kAXValueCGPointType, &position);
                    BOOL hasSize = AXUIElementCopyAttributeValue(window, kAXSizeAttribute, &sizeValue) == kAXErrorSuccess &&
                        sizeValue && AXValueGetTypeID() == CFGetTypeID(sizeValue) &&
                        AXValueGetValue((AXValueRef)sizeValue, kAXValueCGSizeType, &size);
                    if (hasPosition && hasSize) {
                        double geometryError = fabs(position.x - entry.windowBounds.origin.x) +
                            fabs(position.y - entry.windowBounds.origin.y) +
                            fabs(size.width - entry.windowBounds.size.width) +
                            fabs(size.height - entry.windowBounds.size.height);
                        score += geometryError;
                    }
                    if ((titleMatch || (entry.windowBounds.size.width > 0 && hasPosition && hasSize)) && score < bestScore) {
                        bestScore = score;
                        if (bestWindow) CFRelease(bestWindow);
                        bestWindow = (AXUIElementRef)CFRetain(window);
                    }
                    if (positionValue) CFRelease(positionValue);
                    if (sizeValue) CFRelease(sizeValue);
                }
            }
            if (windowsValue) CFRelease(windowsValue);
            CFRelease(appElement);
            if (bestWindow) {
                AXUIElementSetMessagingTimeout(bestWindow, 0.25f);
                AXError matchErr = AXUIElementPerformAction(bestWindow, kAXRaiseAction);
                [attempts addObject:matchErr == kAXErrorSuccess ? @"ax_raise_matched" : [NSString stringWithFormat:@"ax_raise_matched_error_%d", matchErr]];
            } else {
                [attempts addObject:error == kAXErrorSuccess ? @"ax_no_matching_window" : [NSString stringWithFormat:@"ax_windows_error_%d", error]];
            }
        }
    }

    if (generation == atomic_load(&g_gestureGeneration) && entry.isTab) {
        if (entry.accessibilityTabObject) {
            // AX-backed entries already identify the exact tab. Never replace that
            // identity with a title lookup if pressing it fails.
            AXUIElementRef cachedTab = (__bridge AXUIElementRef)entry.accessibilityTabObject;
            AXUIElementSetMessagingTimeout(cachedTab, 0.2f);
            AXError pressErr = AXUIElementPerformAction(cachedTab, kAXPressAction);
            [attempts addObject:pressErr == kAXErrorSuccess ? @"ax_tab_press" : [NSString stringWithFormat:@"ax_tab_press_error_%d", pressErr]];
        } else if (bestWindow && entry.tabTitle.length) {
            // If Apple Events are denied, AppleScript rows still fall back to an
            // exact AX title match in the mapped Chrome window.
            AXUIElementRef tab = findTabButton(bestWindow, entry.tabAXTitle ?: entry.tabTitle, 0);
            if (tab) {
                AXUIElementSetMessagingTimeout(tab, 0.2f);
                AXError pressErr = AXUIElementPerformAction(tab, kAXPressAction);
                [attempts addObject:pressErr == kAXErrorSuccess ? @"ax_tab_by_title" : [NSString stringWithFormat:@"ax_tab_by_title_error_%d", pressErr]];
                CFRelease(tab);
            }
        }
    }
    if (bestWindow) {
        CFRelease(bestWindow);
    }
    return YES;
}

static BOOL validChromeID(NSString *value);

// Chrome's front window (AppleScript window 1), or nil when it cannot be read.
static NSString *chromeFrontWindowID(pid_t pid) {
    @synchronized ([SBApplication class]) {
    if (!ensureChromeAutomation(NO)) return nil;
    @try {
        SBApplication *chrome=[SBApplication applicationWithProcessIdentifier:pid];
        chrome.sendMode=kAEWaitReply | kAENeverInteract;
        chrome.timeout=60;
        SBElementArray *windows=[chrome valueForKey:@"windows"];
        if (!windows.count) return nil;
        NSString *windowID=[[[windows objectAtIndex:0] valueForKey:@"properties"][@"id"] description];
        if (chrome.lastError || !validChromeID(windowID)) return nil;
        return windowID;
    } @catch (NSException *exception) { return nil; }
    }
}

// Reads, without Accessibility, whether the card's window is in front: the
// CG window list, and AppleScript for Chrome tabs. Returns the log fields;
// outcome gets the decision (ring_activation_check.m).
static NSDictionary *activationReport(RingEntry *entry, NSArray<NSString *> *attempts, RingActivationOutcome *outcome) {
    NSRunningApplication *frontApp = NSWorkspace.sharedWorkspace.frontmostApplication;
    pid_t pid = entry.application.processIdentifier;
    RingActivationState state = {
        .targetAppFront = frontApp.processIdentifier == pid,
        .targetWindowExists = ringWindowExists(entry.windowID),
        .targetWindow = entry.windowID,
        .isChromeTab = entry.isTab && entry.chromeWindowID.length > 0,
        .chromeFrontIsTarget = -1, .chromeTabActive = -1};
    state.frontWindow = state.targetAppFront ? ringFrontWindowOfApp(pid) : kCGNullWindowID;
    NSString *chromeFront = nil, *chromeActive = nil;
    if (state.isChromeTab && state.targetWindowExists) {
        chromeFront = chromeFrontWindowID(pid);
        chromeActive = chromeActiveTab(pid, entry.chromeWindowID, NULL);
        if (chromeFront) state.chromeFrontIsTarget = [chromeFront isEqualToString:entry.chromeWindowID];
        if (chromeActive) state.chromeTabActive = [chromeActive isEqualToString:entry.chromeTabID];
    }
    NSString *reason = nil;
    *outcome = ringActivationOutcome(state, &reason);
    // The app came forward but another of its windows stayed on top: without
    // Accessibility that is expected, not a bug in the pick.
    BOOL accessibilityAllowed = AXIsProcessTrusted() && !g_ignoreAccessibilityForDiagnostics;
    if ([reason isEqualToString:@"other_window_front"] && !accessibilityAllowed)
        reason = @"other_window_front_needs_accessibility";
    CGRect b = entry.windowBounds;
    NSMutableDictionary *details = [@{
        @"app": entry.application.localizedName ?: @"", @"bundleID": entry.application.bundleIdentifier ?: @"",
        @"window": @(entry.windowID), @"title": entry.windowTitle ?: @"", @"tabTitle": entry.tabTitle ?: @"",
        @"bounds": @[@(b.origin.x), @(b.origin.y), @(b.size.width), @(b.size.height)],
        @"space": @(entry.spaceID), @"isTab": @(entry.isTab), @"attempts": attempts ?: @[],
        @"frontApp": frontApp.bundleIdentifier ?: @"", @"frontWindow": @(state.frontWindow),
        @"windowExists": @(state.targetWindowExists), @"reason": reason ?: @""} mutableCopy];
    if (state.isChromeTab) {
        details[@"chromeWindow"] = entry.chromeWindowID; details[@"chromeTab"] = entry.chromeTabID ?: @"";
        details[@"chromeFrontWindow"] = chromeFront ?: @""; details[@"chromeActiveTab"] = chromeActive ?: @"";
    }
    return details;
}

// Only logs: 0.6 s after a pick, a card whose window is not in front becomes
// activation_failed; when that cannot be decided (window closed, no front
// window readable) it becomes activation_unverified with the reason.
static void checkActivation(RingEntry *entry, uint64_t generation, NSArray<NSString *> *attempts) {
    if (entry.isShortcut || entry.isSettings || entry.windowID == kCGNullWindowID) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 600 * NSEC_PER_MSEC), g_windowActivationQueue, ^{
        if (generation != atomic_load(&g_gestureGeneration) || atomic_load(&g_gestureActive)) return;
        RingActivationOutcome outcome;
        NSDictionary *details = activationReport(entry, attempts, &outcome);
        if (outcome == RingActivationSucceeded) return;
        diagnosticEvent(outcome == RingActivationFailed ? @"activation_failed" : @"activation_unverified", details);
    });
}

static void raiseWindowForEntry(RingEntry *entry, uint64_t generation) {
    NSMutableArray<NSString *> *attempts = [NSMutableArray array];
    if (tryRaisingWindowForEntry(entry, generation, attempts)) checkActivation(entry, generation, attempts);
}

// The macOS apps view (opened by Apps.app, drawn by Siri AI) closes only when
// another app becomes active. Picking a window of the app that is already in
// front would leave it open, so this app takes focus for a moment first.
static void dismissAppsView(void) {
    NSArray *owners=[NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.campo"];
    if (!owners.count) return;
    pid_t pid=((NSRunningApplication *)owners.firstObject).processIdentifier;
    NSArray *windows=CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly,kCGNullWindowID));
    for (NSDictionary *info in windows) {
        if ([info[(id)kCGWindowOwnerPID] intValue]!=pid || [info[(id)kCGWindowLayer] intValue]<=0) continue;
        diagnosticEvent(@"apps_view_dismissed",nil);
        activateSelf();
        return;
    }
}

static NSArray<RingEntry *> *shortcutEntriesForMask(unsigned mask) {
    NSMutableArray *entries=[NSMutableArray array];
    NSArray *names=@[@"Downloads",@"Desktop",@"Documents",@"New Chrome tab",@"New YouTube tab",@"Apps",@"Settings"];
    NSArray *folders=@[@"Downloads",@"Desktop",@"Documents"];
    for (NSUInteger i=0;i<names.count;i++) {
        if (!(mask&(1u<<i))) continue;
        RingEntry *entry=[RingEntry new];
        entry.isShortcut=YES;
        entry.windowTitle=names[i];
        if (i<3) {
            entry.folderPath=[NSHomeDirectory() stringByAppendingPathComponent:folders[i]];
            entry.icon=[NSWorkspace.sharedWorkspace iconForFile:entry.folderPath];
        } else if (i==5) {
            // The macOS apps view (Launchpad on older systems).
            NSString *apps=@"/System/Applications/Apps.app";
            if (![NSFileManager.defaultManager fileExistsAtPath:apps]) apps=@"/System/Applications/Launchpad.app";
            if (![NSFileManager.defaultManager fileExistsAtPath:apps]) continue;
            entry.folderPath=apps;
            entry.icon=[NSWorkspace.sharedWorkspace iconForFile:apps];
        } else if (i==6) {
            entry.isSettings=YES;   // picking it opens this app's settings
            entry.icon=NSApp.applicationIconImage ?:
                [NSImage imageWithSystemSymbolName:@"gearshape" accessibilityDescription:@"Settings"];
        } else {
            entry.opensNewChromeTab=YES;
            if (i==4) entry.tabURL=@"https://www.youtube.com/";
            NSURL *chrome=[NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:@"com.google.Chrome"];
            if (!chrome) continue;
            entry.icon=[NSWorkspace.sharedWorkspace iconForFile:chrome.path];
            if (i==4) entry.icon=[NSImage imageWithSize:NSMakeSize(128,128) flipped:NO drawingHandler:^BOOL(NSRect rect) {
                [[NSColor colorWithSRGBRed:1 green:0 blue:0.15 alpha:1] setFill];
                [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(4,22,120,84) xRadius:22 yRadius:22] fill];
                [NSColor.whiteColor setFill];
                NSBezierPath *play=[NSBezierPath bezierPath];
                [play moveToPoint:NSMakePoint(51,43)]; [play lineToPoint:NSMakePoint(86,64)];
                [play lineToPoint:NSMakePoint(51,85)]; [play closePath]; [play fill];
                return YES;
            }];
        }
        [entries addObject:entry];
    }
    return entries;
}

static NSArray<RingEntry *> *shortcutSectionEntries(void) {
    return shortcutEntriesForMask(atomic_load(&g_shortcutMask));
}

static NSArray<RingEntry *> *entriesWithPersistentShortcuts(NSArray<RingEntry *> *entries) {
    NSMutableArray *result=[NSMutableArray array];
    for (RingEntry *entry in entries) if (!entry.isShortcut) [result addObject:entry];
    [result addObjectsFromArray:shortcutEntriesForMask(atomic_load(&g_persistentShortcutMask))];
    return result;
}

static NSString *newChromeTabScript(RingEntry *entry) {
    NSString *url=[entry.tabURL isEqualToString:@"https://www.youtube.com/"] ? entry.tabURL : @"chrome://newtab/";
    return [NSString stringWithFormat:@"tell application \"Google Chrome\"\nif (count of windows) is 0 then\nmake new window\nset URL of active tab of front window to \"%@\"\nelse\nmake new tab at end of tabs of front window with properties {URL:\"%@\"}\nend if\nset active tab index of front window to count of tabs of front window\nactivate\nreturn \"ok\"\nend tell",url,url];
}

static void setShortcutSectionMode(BOOL enabled) {
    if (atomic_load(&g_gestureEnding) || g_shortcutSectionMode==enabled || !g_standardRingEntries) return;
    NSArray *entries=enabled ? shortcutSectionEntries() : g_standardRingEntries;
    if (enabled && !entries.count) return;
    g_shortcutSectionMode=enabled;
    diagnosticEvent(@"shortcut_mode",@{@"enabled":@(enabled),@"entries":@(entries.count)});
    configureRingPage(entries,0);
    entries=g_windowEntries;
    g_pointerX=g_pointerY=0;
    atomic_store(&g_gridReady,false);
    g_selectedIndex=-1;
    os_unfair_lock_lock(&g_selectionLock);
    g_pendingSelection=-1;
    g_pendingPointer=NSZeroPoint;
    os_unfair_lock_unlock(&g_selectionLock);
    g_ringView.entries=entries;
    g_ringView.layoutEntries=nil;
    g_ringView.selectedIndex=-1;
    [g_ringView prepareCardLayout];
    if (gridLayoutOn()) {
        // The grid needs a starting cell, or finger motion selects nothing:
        // shortcuts start on the first one, windows on the window in front.
        RingEntry *front=enabled ? nil : frontWindowEntry(entries);
        NSUInteger index=front ? [entries indexOfObjectIdenticalTo:front] : NSNotFound;
        snapGridCursor(index==NSNotFound ? 0 : (NSInteger)index,(NSInteger)entries.count);
    }
    [g_ringView updateCardLayersAnimated:NO refreshContents:YES];
    [g_ringView updateHubAnimated:NO];
    [g_ringView movePointerTo:selectionPointer()];
    [g_ringView setNeedsDisplay:YES];
}

#pragma mark - Shortcut section and selection

static BOOL shortcutSectionWanted(int trigger, BOOL fourFingersHeld) {
    return trigger==ShortcutTriggerFourFingers && fourFingersHeld;
}

// Četiri prsta gase otvoren meni samo kada ne otvaraju poseban meni prečica.
static BOOL fourFingersCancelOpenMenu(int trigger) {
    return trigger!=ShortcutTriggerFourFingers;
}

static void releaseFourFingerShortcutHold(void) {
    atomic_store(&g_fourFingerReleaseCandidateNanos, 0);
    if (!atomic_exchange(&g_fourFingerShortcutHeld, false)) return;
    uint64_t generation=atomic_load(&g_gestureGeneration);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (generation==atomic_load(&g_gestureGeneration) && atomic_load(&g_gestureActive))
            applyShortcutSection();
    });
}

void applyShortcutSection(void) {
    if (!atomic_load(&g_gestureActive) || atomic_load(&g_gestureEnding) || !g_standardRingEntries) return;
    setShortcutSectionMode(shortcutSectionWanted(atomic_load(&g_settingShortcutTrigger),
                                                 atomic_load(&g_fourFingerShortcutHeld)));
}

static void pollShortcutSection(uint64_t generation) {
    if (generation!=atomic_load(&g_gestureGeneration) ||
        !atomic_load(&g_gestureActive) || atomic_load(&g_gestureEnding)) return;
    applyShortcutSection();
    static uint64_t pageGeneration=0;
    static BOOL wasLeft=NO,wasRight=NO;
    BOOL left=CGEventSourceKeyState(kCGEventSourceStateHIDSystemState,123);
    BOOL right=CGEventSourceKeyState(kCGEventSourceStateHIDSystemState,124);
    if (pageGeneration!=generation) { pageGeneration=generation; wasLeft=wasRight=NO; }
    int step=atomic_exchange(&g_pendingPageStep,0);
    if (step) changeRingPage(step);
    else if (!atomic_load(&g_scrollTapActive)) {
        if (left && !wasLeft) changeRingPage(-1);
        if (right && !wasRight) changeRingPage(1);
    }
    wasLeft=left; wasRight=right;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,30*NSEC_PER_MSEC),dispatch_get_main_queue(), ^{
        pollShortcutSection(generation);
    });
}

static void selectWindowImmediately(uint64_t generation, NSInteger selection, NSPoint pointer) {
    if (generation != atomic_load(&g_gestureGeneration) || !atomic_load(&g_gestureActive) || !g_panel) return;
    g_ringView.selectedIndex = selection;
    [g_ringView movePointerTo:pointer];
    moveMagnifiedBackdrop(pointer);
}

// Touch frames arrive faster than the screen refreshes. Only the latest
// pointer and selection reach the main queue.
static void scheduleSelectionUpdate(uint64_t generation, NSInteger selection, NSPoint pointer) {
    BOOL shouldDispatch = NO;
    os_unfair_lock_lock(&g_selectionLock);
    g_pendingSelection = selection;
    g_pendingPointer = pointer;
    g_pendingSelectionGeneration = generation;
    if (!g_selectionUpdatePending) {
        g_selectionUpdatePending = YES;
        shouldDispatch = YES;
    }
    os_unfair_lock_unlock(&g_selectionLock);
    if (!shouldDispatch) return;

    dispatch_async(dispatch_get_main_queue(), ^{
        os_unfair_lock_lock(&g_selectionLock);
        NSInteger latestSelection = g_pendingSelection;
        NSPoint latestPointer = g_pendingPointer;
        uint64_t latestGeneration = g_pendingSelectionGeneration;
        g_selectionUpdatePending = NO;
        os_unfair_lock_unlock(&g_selectionLock);
        selectWindowImmediately(latestGeneration, latestSelection, latestPointer);
    });
}

static void finishGesture(uint64_t generation, NSInteger selection);

static void holdChromePrefetch(NSTimeInterval seconds) {
    @synchronized ([NSMutableDictionary class]) {
        NSTimeInterval until = NSProcessInfo.processInfo.systemUptime + seconds;
        if (until > g_chromePrefetchHoldUntil) g_chromePrefetchHoldUntil = until;
    }
}

// With three-finger drag turned on, macOS moves the cursor while the fingers
// pick a card. Put it back where it was when the gesture began.
static void restoreCursorAfterGesture(void) {
    CGEventRef event = CGEventCreate(NULL);
    if (!event) return;
    CGPoint now = CGEventGetLocation(event);
    CFRelease(event);
    if (hypot(now.x - g_cursorAtGestureStart.x, now.y - g_cursorAtGestureStart.y) < 2.0) return;
    CGWarpMouseCursorPosition(g_cursorAtGestureStart);
    CGAssociateMouseAndMouseCursorPosition(true);
}

#pragma mark - Pick zoom (ring_zoom.m)

#pragma mark - Test hooks

// Test hook, on only with `defaults write com.milev.touchpad-switcher
// TestHooks -bool YES`: opens the menu, picks the first card whose title
// contains userInfo["title"] and lets go, like the fingers would.
static void runTestPick(NSString *title, double holdSeconds) {
    if (atomic_load(&g_gestureActive) || atomic_load(&g_ringOverlayVisible)) return;
    atomic_store(&g_keyboardGestureActive, true);
    atomic_store(&g_gestureActive, true);
    atomic_store(&g_gestureEnding, false);
    g_pointerX = 0.0;
    g_pointerY = 0.0;
    g_selectedIndex = -1;
    atomic_store(&g_gridReady, false);
    CGEventRef now = CGEventCreate(NULL);
    g_cursorAtGestureStart = now ? CGEventGetLocation(now) : CGPointZero;
    if (now) CFRelease(now);
    uint64_t generation = atomic_fetch_add(&g_gestureGeneration, 1) + 1;
    showRing(generation);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 450 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (generation != atomic_load(&g_gestureGeneration)) return;
        NSInteger index = -1;
        for (NSUInteger i = 0; i < g_ringView.entries.count; i++) {
            if ([cardLabelText(g_ringView.entries[i]) localizedCaseInsensitiveContainsString:title]) { index = (NSInteger)i; break; }
        }
        NSMutableArray *labels = [NSMutableArray array];
        for (RingEntry *entry in g_ringView.entries) [labels addObject:cardLabelText(entry) ?: @""];
        diagnosticEvent(@"test_pick", @{@"title":title ?: @"", @"index":@(index), @"cards":labels});
        NSRect card = [g_ringView cardRectForIndex:index];
        NSPoint anchor = g_ringView.anchorPoint;
        CGFloat radius = MAX(g_ringView.ringRadius, 1);
        NSPoint pointer = index >= 0 ? NSMakePoint((NSMidX(card) - anchor.x) / radius,
                                                   (NSMidY(card) - anchor.y) / radius) : NSZeroPoint;
        g_selectedIndex = index;
        scheduleSelectionUpdate(generation, index, pointer);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(holdSeconds * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            atomic_store(&g_keyboardGestureActive, false);
            atomic_store(&g_gestureEnding, true);
            finishGesture(generation, index);
        });
    });
}

#pragma mark - Closing the menu and activating the pick

static void finishGesture(uint64_t generation, NSInteger selection) {
    if (generation != atomic_load(&g_gestureGeneration)) {
        diagnosticEvent(@"finish_skipped",@{@"requestedGeneration":@(generation),@"reason":@"new_gesture"});
        return;
    }
    diagnosticEvent(@"finish_requested",@{@"selection":@(selection),@"pressMs":@(gesturePressNanos()/1000000),
                                           @"travel":@(gestureTravel())});
    BOOL quickPrevious=selection==kQuickPreviousApp;
    if (quickPrevious) {
        selection=-1;
        // Shortcut menu or another page means the menu was being used.
        if (g_shortcutSectionMode || g_ringPage>0) quickPrevious=NO;
    }
    // Block background Chrome tab cycling before the overlay goes away.
    // Prefetch that started on an inactive tab must not undo the user's pick.
    holdChromePrefetch(2.5);

    // Main-queue work can arrive out of order around a short touch sequence.
    // Present this generation synchronously before any finish can hide it.
    // Nothing to pick (quick tap, X, Esc): a menu that was never drawn stays hidden.
    if (selection >= 0 && atomic_load(&g_ringShownGeneration) != generation) {
        showRing(generation);
        if (atomic_load(&g_ringShownGeneration) == generation) {
            // Let AppKit/compositor present at least one frame before closing
            // a ring whose touch-up raced its first show request.
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC),
                           dispatch_get_main_queue(), ^{ finishGesture(generation, selection); });
            return;
        }
    }
    if (generation != atomic_load(&g_gestureGeneration)) return;
    // Hidden Chrome tabs shown for their pictures are put back, except in the
    // window of the card being picked.
    RingEntry *picked = selection >= 0 && selection < (NSInteger)g_windowEntries.count
        ? g_windowEntries[(NSUInteger)selection] : nil;
    if (g_standardRingEntries) {
        NSMutableArray<RingEntry *> *restored = [g_standardRingEntries mutableCopy];
        if (g_currentRingEntry && [restored indexOfObjectIdenticalTo:g_currentRingEntry] == NSNotFound)
            [restored insertObject:g_currentRingEntry atIndex:0];
        g_windowEntries=restored;
        atomic_store(&g_windowEntryCount,(int)g_windowEntries.count);
        g_standardRingEntries=nil;
        g_shortcutSectionMode=NO;
        atomic_store(&g_fourFingerShortcutHeld, false);
        atomic_store(&g_fourFingerReleaseCandidateNanos, 0);
    }
    diagnosticEvent(@"menu_close",@{@"selection":@(selection),@"picked":diagnosticEntry(picked)});
    atomic_store(&g_gestureActive, false);
    atomic_store(&g_gestureEnding, false);
    void (^hideMenu)(void) = ^{
        if (g_panel) [g_panel orderOut:nil];
        if (g_snapshotPanel) [g_snapshotPanel orderOut:nil];
        g_panel.alphaValue = 1.0;
        g_snapshotPanel.alphaValue = 1.0;
        // Release the captured screen image as soon as the menu is gone.
        [g_magnifiedBackdrop removeAnimationForKey:@"backdropFadeIn"];
        g_magnifiedBackdrop.contents = nil;
        g_magnifiedBackdrop.hidden = YES;
        g_magnifiedBackdrop.opacity = 0;
    };
    hideMenu();
    atomic_store(&g_ringOverlayVisible, false);
    showSystemCursorAfterGesture();
    restoreCursorAfterGesture();
    releaseDecodedThumbnails();
    g_ringView.currentEntry = nil;
    g_currentRingEntry = nil;
    // Changes that happened while the ring was open were not applied.
    scanWindowsNow();
    if (quickPrevious) {
        NSRunningApplication *previous=RingPreviousApplication();
        diagnosticEvent(@"quick_previous_app",@{@"app":previous.bundleIdentifier ?: previous.localizedName ?: @""});
        if (!previous) return;
        dismissAppsView();
        yieldSettingsFocus();
        if (previous.hidden) [previous unhide];
        activateApplication(previous);
        return;
    }
    if (!picked) return;
    RingEntry *entry=picked;
    // A pick from the ring closes the macOS apps view, unless the pick is that view.
    if (![entry.folderPath hasSuffix:@"/Apps.app"]) dismissAppsView();
    if (entry.isSettings) { raiseSettingsWindow(); return; }
    if (entry.isShortcut) {
        if (entry.opensNewChromeTab) {
            dispatch_async(g_windowActivationQueue, ^{
                runChromeScript(newChromeTabScript(entry));
            });
        } else [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:entry.folderPath]];
        return;
    }
    if (!entry.application || entry.application.isTerminated) {
        return;
    }
    yieldSettingsFocus();
    // Activate first, from the main thread, as before: a background app may
    // not bring another app forward otherwise. A window on another desktop
    // must not take this path: it switches to the app's window here, and the
    // exact focus that follows is lost during that animation.
    if (!windowIsOnAnotherSpace(entry.windowID, entry.spaceID)) activateApplication(entry.application);
    BOOL captureChromeAfterRaise =
        [entry.application.bundleIdentifier isEqualToString:@"com.google.Chrome"] &&
        entry.windowID != kCGNullWindowID;
    NSString *chromeTabKey = captureChromeAfterRaise ? [tabThumbnailKey(entry) copy] : nil;
    CGWindowID chromeWindowID = entry.windowID;
    CGPoint gestureStart = g_cursorAtGestureStart;
    // The window being left was captured when the ring opened, so raising the
    // selection does not wait for a screenshot.
    dispatch_async(g_windowActivationQueue, ^{
        raiseWindowForEntry(entry, generation);
        RingZoomFollowWindowOnOtherDisplay(entry.windowID, gestureStart);
        if (!chromeTabKey.length) return;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 700 * NSEC_PER_MSEC),
                       dispatch_get_main_queue(), ^{
            if (atomic_load(&g_gestureActive)) return;
            @synchronized ([NSMutableDictionary class]) {
                g_chromeWindowLastCapture[@(chromeWindowID)] = @0;
                g_chromeCaptureTabKeys[@(chromeWindowID)] = chromeTabKey;
                for (RingEntry *current in g_windowEntries) {
                    if (![current.application.bundleIdentifier isEqualToString:@"com.google.Chrome"] ||
                        current.windowID != chromeWindowID) continue;
                    current.isSelectedTab = [tabThumbnailKey(current) isEqualToString:chromeTabKey];
                }
            }
            schedulePendingThumbnailCapture(g_windowEntries);
        });
    });
}

#pragma mark - Card titles and Chrome tabs

NSString *axStringAttribute(AXUIElementRef element, CFStringRef attribute) {
    CFTypeRef value = NULL;
    if (AXUIElementCopyAttributeValue(element, attribute, &value) != kAXErrorSuccess || !value) return nil;
    if (CFGetTypeID(value) != CFStringGetTypeID()) { CFRelease(value); return nil; }
    return CFBridgingRelease(value);
}

NSString *visibleTabTitle(NSString *title) {
    NSString *memorySuffix = @" - Memory usage - ";
    NSRange suffixRange = [title rangeOfString:memorySuffix options:NSBackwardsSearch];
    if (suffixRange.location != NSNotFound) return [title substringToIndex:suffixRange.location];
    return title;
}

static NSString *chromeDisplayTitle(RingEntry *entry) {
    NSString *title = entry.tabTitle.length ? entry.tabTitle : (entry.windowTitle ?: @"");
    NSRange chromeMarker = [title rangeOfString:@" - Google Chrome"];
    if (chromeMarker.location != NSNotFound) {
        title = [title substringToIndex:chromeMarker.location];
    }
    title = visibleTabTitle(title);
    return title.length ? title : @"Chrome tab";
}

static NSString *cardLabelText(RingEntry *entry) {
    if (entry.isShortcut) return entry.windowTitle;
    if ([entry.application.bundleIdentifier isEqualToString:@"com.google.Chrome"]) {
        return chromeDisplayTitle(entry);
    }
    // With one card per app, the app name says it all.
    if (atomic_load(&g_settingCardGrouping) == CardGroupingApps) {
        return entry.application.localizedName ?: @"App";
    }
    if (entry.folderPath.length) return entry.folderPath;
    NSString *title = entry.tabTitle.length ? entry.tabTitle : (entry.windowTitle ?: @"");
    title = visibleTabTitle(title);
    NSString *appName = entry.application.localizedName;
    if (appName.length && title.length) {
        NSString *suffix = [NSString stringWithFormat:@" - %@", appName];
        if ([title hasSuffix:suffix] && title.length > suffix.length) {
            title = [title substringToIndex:title.length - suffix.length];
        }
    }
    if (title.length) return title;
    return appName.length ? appName : @"Window";
}

// Ikonica bez podloge, centrirana preko donje ivice snimka.
static CGFloat drawCardBadgeIcon(RingEntry *entry, NSRect cardRect) {
    NSImage *icon = nil;
    if (atomic_load(&g_settingShowAppIcons)) {
        BOOL chrome = [entry.application.bundleIdentifier isEqualToString:@"com.google.Chrome"];
        icon = chrome ? (RingFaviconForURL(entry.tabURL) ?: entry.icon) : entry.icon;
    }
    if (!icon) return 0;
    // No backing plate; a soft shadow keeps it readable on light pictures.
    CGFloat iconSize = MIN(56.0, MAX(24.0, NSWidth(cardRect) * 0.15));
    NSRect iconRect = NSMakeRect(NSMidX(cardRect) - iconSize / 2, NSMinY(cardRect) - iconSize * 0.40, iconSize, iconSize);
    [NSGraphicsContext saveGraphicsState];
    NSShadow *shadow = [NSShadow new];
    shadow.shadowBlurRadius = 6.0;
    shadow.shadowOffset = NSMakeSize(0, -1);
    shadow.shadowColor = [NSColor colorWithCalibratedWhite:0.0 alpha:0.55];
    [shadow set];
    [icon drawInRect:iconRect fromRect:NSZeroRect
           operation:NSCompositingOperationSourceOver fraction:1.0 respectFlipped:YES hints:nil];
    [NSGraphicsContext restoreGraphicsState];
    return iconSize + 6.0;
}

static void drawCardLabel(NSString *text, NSRect cardRect, BOOL truncateMiddle, CGFloat leading) {
    if (!text.length) return;
    CGFloat iconSize = MIN(56.0, MAX(24.0, NSWidth(cardRect) * 0.15));
    CGFloat titleSpace = cardFooterHeight(NSWidth(cardRect)) - iconSize * 0.40 - 3;
    CGFloat fontSize = leading>0 ? leading : MIN(11.5, MAX(6.0, titleSpace / 1.4));
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.alignment = NSTextAlignmentCenter;
    style.lineBreakMode = truncateMiddle ? NSLineBreakByTruncatingMiddle : NSLineBreakByTruncatingTail;
    NSShadow *shadow = [NSShadow new];
    shadow.shadowBlurRadius = 4;
    shadow.shadowOffset = NSMakeSize(0, -1);
    shadow.shadowColor = [NSColor blackColor];
    NSDictionary *drawAttr = @{
        NSFontAttributeName: [NSFont systemFontOfSize:fontSize weight:NSFontWeightMedium],
        NSForegroundColorAttributeName: [NSColor whiteColor],
        NSParagraphStyleAttributeName: style,
        NSShadowAttributeName: shadow
    };
    [text drawInRect:NSMakeRect(NSMinX(cardRect), NSMinY(cardRect), NSWidth(cardRect), fontSize * 1.4)
       withAttributes:drawAttr];
}

static NSString *youtubeVideoIDFromURL(NSString *urlString) {
    if (!urlString.length) return nil;
    NSURLComponents *parts = [NSURLComponents componentsWithString:urlString];
    NSString *host = parts.host.lowercaseString ?: @"";
    NSString *path = parts.path ?: @"";
    if ([host isEqualToString:@"youtu.be"] || [host hasSuffix:@".youtu.be"]) {
        NSString *videoID = path.lastPathComponent;
        return videoID.length >= 11 ? [videoID substringToIndex:11] : nil;
    }
    BOOL isYouTube = [host containsString:@"youtube.com"] || [host containsString:@"youtube-nocookie.com"];
    if (!isYouTube) return nil;
    for (NSURLQueryItem *item in parts.queryItems) {
        if ([item.name isEqualToString:@"v"] && item.value.length >= 11) {
            NSString *videoID = item.value;
            NSRange separator = [videoID rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"&?#"]];
            if (separator.location != NSNotFound) videoID = [videoID substringToIndex:separator.location];
            return videoID.length >= 11 ? [videoID substringToIndex:11] : videoID;
        }
    }
    for (NSString *prefix in @[@"/shorts/", @"/embed/", @"/live/", @"/v/"]) {
        NSRange range = [path rangeOfString:prefix];
        if (range.location == NSNotFound) continue;
        NSString *rest = [path substringFromIndex:NSMaxRange(range)];
        NSString *videoID = [rest componentsSeparatedByString:@"/"].firstObject;
        if (videoID.length >= 11) return [videoID substringToIndex:11];
    }
    return nil;
}

static AXUIElementRef findTabButton(AXUIElementRef parent, NSString *title, int depth) {
    if (!parent || depth > 8 || !title.length) return NULL;
    AXUIElementSetMessagingTimeout(parent, 0.2f);
    CFTypeRef childrenValue = NULL;
    if (AXUIElementCopyAttributeValue(parent, kAXChildrenAttribute, &childrenValue) != kAXErrorSuccess ||
        !childrenValue || CFGetTypeID(childrenValue) != CFArrayGetTypeID()) {
        if (childrenValue) CFRelease(childrenValue);
        return NULL;
    }
    CFArrayRef children = (CFArrayRef)childrenValue;
    CFIndex count = CFArrayGetCount(children);
    AXUIElementRef found = NULL;

    // Pass 1: Check direct children at this level first (broad search)
    for (CFIndex i = 0; i < count; i++) {
        AXUIElementRef child = (AXUIElementRef)CFArrayGetValueAtIndex(children, i);
        NSString *subrole = axStringAttribute(child, kAXSubroleAttribute);
        NSString *role = axStringAttribute(child, kAXRoleAttribute);
        BOOL isTabControl = [subrole isEqualToString:@"AXTabButton"] ||
            [role isEqualToString:@"AXTabButton"] ||
            [role isEqualToString:@"AXRadioButton"];
        if (isTabControl) {
            NSString *tabTitle = axStringAttribute(child, kAXTitleAttribute);
            if (!tabTitle.length) tabTitle = axStringAttribute(child, kAXDescriptionAttribute);
            if (tabTitle.length > 0 && [tabTitle localizedCaseInsensitiveCompare:title] == NSOrderedSame) {
                found = (AXUIElementRef)CFRetain(child);
                break;
            }
        }
    }

    // Pass 2: Recurse into children, skipping web content areas
    if (!found) {
        for (CFIndex i = 0; i < count; i++) {
            AXUIElementRef child = (AXUIElementRef)CFArrayGetValueAtIndex(children, i);
            NSString *role = axStringAttribute(child, kAXRoleAttribute);
            if ([role isEqualToString:@"AXWebArea"] || [role isEqualToString:@"AXDocument"] || [role isEqualToString:@"AXTextArea"]) {
                continue;
            }
            found = findTabButton(child, title, depth + 1);
            if (found) break;
        }
    }

    CFRelease(childrenValue);
    return found;
}

#pragma mark - Window scan

static NSString *normalizedTabURL(NSString *urlString) {
    if (!urlString.length) return @"";
    NSURLComponents *parts = [NSURLComponents componentsWithString:urlString];
    if (!parts) return urlString;
    parts.fragment = nil;
    NSString *host = parts.host.lowercaseString;
    if ([host hasPrefix:@"www."]) host = [host substringFromIndex:4];
    parts.host = host;
    NSString *path = parts.path;
    if (path.length > 1 && [path hasSuffix:@"/"]) {
        parts.path = [path substringToIndex:path.length - 1];
    }
    return parts.string ?: urlString;
}

// Same page for screenshot purposes. YouTube keeps the video ID while other
// query parameters (playlist index, time) change.
static NSString *chromePageIdentity(NSString *tabURL) {
    NSString *videoID = youtubeVideoIDFromURL(tabURL);
    if (videoID.length) return [NSString stringWithFormat:@"yt:%@", videoID];
    NSString *norm = normalizedTabURL(tabURL);
    return norm.length ? [NSString stringWithFormat:@"url:%@", norm] : nil;
}

static void syncChromeTabMediaWithCurrentURL(RingEntry *entry) {
    if (![entry.application.bundleIdentifier isEqualToString:@"com.google.Chrome"]) return;
    NSString *tabKey = tabThumbnailKey(entry);
    if (!tabKey.length) return;
    if (!g_tabCachedURL) g_tabCachedURL = [NSMutableDictionary dictionary];
    NSString *url = chromePageIdentity(entry.tabURL) ?: @"";
    NSString *previous = g_tabCachedURL[tabKey];
    if (previous && ![previous isEqualToString:url]) {
        [g_tabThumbnailCache removeObjectForKey:tabKey];
        [g_thumbnailSettled removeObject:tabKey];
        [g_tabLastCaptured removeObjectForKey:tabKey];
        if (entry.windowID != kCGNullWindowID) g_chromeWindowLastCapture[@(entry.windowID)] = @0;
        entry.thumbnailData = nil;
        entry.thumbnail = nil;
    }
    g_tabCachedURL[tabKey] = url;
}

// Only a real screenshot of the page. A tab that was never visible keeps the
// title card instead of a site poster (YouTube used to show the video cover).
static void applyBestChromeThumbnail(RingEntry *entry) {
    NSData *real = g_tabThumbnailCache[tabThumbnailKey(entry)];
    if (real.length || entry.thumbnailData) applyThumbnailDataToEntry(entry, real);
}

static NSString *tabThumbnailKey(RingEntry *entry) {
    if (entry.chromeWindowID.length && entry.chromeTabID.length) {
        return [NSString stringWithFormat:@"%d:chrome:%@:%@", entry.application.processIdentifier,
                entry.chromeWindowID, entry.chromeTabID];
    }
    NSString *tabIdentifier = entry.tabAXTitle.length > 0 ? entry.tabAXTitle : (entry.tabTitle.length > 0 ? entry.tabTitle : [NSString stringWithFormat:@"win%u_idx%lu", entry.windowID, (unsigned long)entry.tabIndex]);
    if (entry.isTab) {
        tabIdentifier = [NSString stringWithFormat:@"win%u_idx%lu:%@", entry.windowID,
                         (unsigned long)entry.tabIndex, tabIdentifier];
    }
    return [NSString stringWithFormat:@"%d:tab:%@", entry.application.processIdentifier, tabIdentifier];
}

static void populateThumbnailsFromCache(NSArray<RingEntry *> *entries) {
    if (!atomic_load(&g_settingThumbnails)) return;
    @synchronized ([NSMutableDictionary class]) {
    for (RingEntry *entry in entries) {
        if (entry.isTab) {
            BOOL isChromeTab = [entry.application.bundleIdentifier isEqualToString:@"com.google.Chrome"];
            if (isChromeTab) {
                // Drop stale screenshots when the tab navigates, then prefer a
                // real capture and fall back to a site preview for the new URL.
                syncChromeTabMediaWithCurrentURL(entry);
                applyBestChromeThumbnail(entry);
            } else if (!entry.thumbnailData) {
                NSString *tabKey = tabThumbnailKey(entry);
                if (g_tabThumbnailCache && g_tabThumbnailCache[tabKey]) {
                    applyThumbnailDataToEntry(entry, g_tabThumbnailCache[tabKey]);
                }
            }
        } else if (!entry.thumbnailData && entry.windowID != kCGNullWindowID && g_thumbnailCache) {
            applyThumbnailDataToEntry(entry, g_thumbnailCache[@(entry.windowID)]);
        }
    }
    }
}

// A helper that was never captured could only show its app icon and usually
// opened nothing, so it stays out until it is on screen and gets a picture.
// A real window on another desktop stays: choosing it switches there.
// Chrome tabs keep their title card. A minimized window on this desktop still
// needs a picture, same as before.
static NSArray<RingEntry *> *entriesWorthShowing(NSArray<RingEntry *> *entries) {
    // Without Screen Recording no card has a picture; keep them all.
    if (!atomic_load(&g_settingThumbnails) || !CGPreflightScreenCaptureAccess()) return entries;
    NSMutableSet<NSNumber *> *onScreenIDs = [NSMutableSet set];
    CFArrayRef onScreen = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements,
                                                     kCGNullWindowID);
    if (onScreen) {
        for (NSDictionary *info in (__bridge NSArray *)onScreen) {
            if (info[(id)kCGWindowNumber]) [onScreenIDs addObject:info[(id)kCGWindowNumber]];
        }
        CFRelease(onScreen);
    }
    NSSet<NSNumber *> *activeSpaces = activeSpaceIDs();
    NSIndexSet *shown = [entries indexesOfObjectsPassingTest:^BOOL(RingEntry *entry, NSUInteger index, BOOL *stop) {
        (void)index; (void)stop;
        BOOL onAnotherSpace = entry.spaceID != 0 && activeSpaces.count > 0 &&
            ![activeSpaces containsObject:@(entry.spaceID)];
        return entry.thumbnailData.length > 0 ||
            [entry.application.bundleIdentifier isEqualToString:@"com.google.Chrome"] ||
            [onScreenIDs containsObject:@(entry.windowID)] ||
            onAnotherSpace;
    }];
    return shown.count == entries.count ? entries : [entries objectsAtIndexes:shown];
}

// "windowID:tabID" of every open Chrome tab, or nil when that cannot be known
// right now (Chrome not running, no Automation access, script error).
static NSSet<NSString *> *liveChromeTabs(NSArray<RingEntry *> *entries) {
    NSMutableSet<NSNumber *> *pids=[NSMutableSet set];
    for (RingEntry *entry in entries) if (entry.chromeTabID.length)
        [pids addObject:@(entry.application.processIdentifier)];
    NSMutableSet<NSString *> *tabs=[NSMutableSet set];
    for (NSNumber *pid in pids) {
        NSArray *rows=fetchChromeTabRows(pid.intValue);
        if (!rows) return nil;
        for (NSDictionary *row in rows) {
            if ([row[@"minimized"] boolValue]) continue;
            [tabs addObject:[NSString stringWithFormat:@"%@:%@",row[@"windowID"],row[@"tabID"]]];
        }
    }
    return tabs;
}

// -1 znači da pouzdan spisak nije dostupan; URL i naslov nisu identitet taba.
static NSInteger chromeTabMembership(RingEntry *entry, NSSet<NSString *> *openTabs) {
    if (!openTabs || !entry.chromeTabID.length || !entry.chromeWindowID.length) return -1;
    NSString *key=[NSString stringWithFormat:@"%@:%@",entry.chromeWindowID,entry.chromeTabID];
    return [openTabs containsObject:key] ? 1 : 0;
}

// Identitet je proces + prozor + tab. Dva taba istog linka ostaju odvojena.
NSArray<RingEntry *> *reconcileChromeEntries(NSArray<RingEntry *> *entries, NSSet<NSString *> *openTabs) {
    NSMutableSet<NSString *> *seen=[NSMutableSet set];
    NSMutableArray<RingEntry *> *result=[NSMutableArray arrayWithCapacity:entries.count];
    for (RingEntry *entry in entries) {
        if (entry.chromeWindowID.length && entry.chromeTabID.length) {
            if (chromeTabMembership(entry,openTabs)==0) continue;
            NSString *identity=tabThumbnailKey(entry);
            if ([seen containsObject:identity]) continue;
            [seen addObject:identity];
        }
        [result addObject:entry];
    }
    return result.count==entries.count ? entries : result;
}

static NSArray<RingEntry *> *entriesWithoutClosedChromeTabs(NSArray<RingEntry *> *entries) {
    if (!g_confirmedClosedChromeTabs.count) return entries;
    NSIndexSet *remaining = [entries indexesOfObjectsPassingTest:^BOOL(RingEntry *entry, NSUInteger idx, BOOL *stop) {
        (void)idx; (void)stop;
        return !entry.chromeTabID.length || !entry.chromeWindowID.length ||
            ![g_confirmedClosedChromeTabs containsObject:tabThumbnailKey(entry)];
    }];
    return remaining.count == entries.count ? entries : [entries objectsAtIndexes:remaining];
}

static void applyLiveChromeTabs(NSSet<NSString *> *live, NSArray<RingEntry *> *snapshot) {
    if (!live) return;
    // Odsustvo potvrđuje zatvaranje samo taba koji je postojao pre upita.
    // Nov tab/prozor ne sme da nestane zbog ranijeg spiska otvorenih tabova.
    NSMutableSet<NSString *> *closed = [NSMutableSet set];
    for (RingEntry *entry in snapshot) {
        if (chromeTabMembership(entry, live) == 0) [closed addObject:tabThumbnailKey(entry)];
    }
    g_confirmedClosedChromeTabs = closed;
    g_confirmedChromeAt = NSProcessInfo.processInfo.systemUptime;
    NSArray<RingEntry *> *before = g_standardRingEntries ?: g_windowEntries;
    NSArray<RingEntry *> *clean = entriesWithoutClosedChromeTabs(before);
    if (clean == before) return;
    diagnosticEvent(@"closed_tabs_dropped", @{@"before":@(before.count), @"after":@(clean.count),
        @"menu":@(atomic_load(&g_gestureActive))});
    BOOL menuOpen = atomic_load(&g_gestureActive) && !atomic_load(&g_gestureEnding) &&
        atomic_load(&g_ringShownGeneration) == atomic_load(&g_gestureGeneration) && !g_shortcutSectionMode;
    if (!menuOpen) {
        if (!atomic_load(&g_gestureActive) && !g_standardRingEntries) {
            g_windowEntries = clean;
            atomic_store(&g_windowEntryCount, (int)clean.count);
        }
        return;
    }
    RingEntry *selected = g_selectedIndex >= 0 && g_selectedIndex < (NSInteger)g_windowEntries.count
        ? g_windowEntries[g_selectedIndex] : nil;
    g_standardRingEntries = clean;
    configureRingPage(clean, g_ringPage);
    NSInteger newIndex = -1;
    if (selected) {
        NSUInteger found = [g_windowEntries indexOfObjectIdenticalTo:selected];
        if (found != NSNotFound) newIndex = (NSInteger)found;
    } else newIndex = pointerSelection((NSInteger)g_windowEntries.count, -1);
    g_selectedIndex = newIndex;
    os_unfair_lock_lock(&g_selectionLock);
    g_pendingSelection = newIndex;
    os_unfair_lock_unlock(&g_selectionLock);
    g_ringView.entries = g_windowEntries;
    g_ringView.layoutEntries = nil;
    g_ringView.selectedIndex = newIndex;
    [g_ringView updateCardLayersAnimated:NO refreshContents:YES];
    [g_ringView updateHubAnimated:NO];
    [g_ringView setNeedsDisplay:YES];
}

static void startChromeTabConfirm(BOOL blockMenu) {
    if (!g_windowScanQueue) return;
    NSArray<RingEntry *> *snapshot = g_standardRingEntries ?: g_windowEntries;
    BOOL hasTabs = NO;
    for (RingEntry *entry in snapshot) if (entry.chromeTabID.length) { hasTabs = YES; break; }
    if (!hasTabs) return;
    if (blockMenu) atomic_store(&g_chromeConfirmBlocksMenu, true);
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (!blockMenu && !atomic_load(&g_chromeConfirmInFlight) && g_confirmedChromeAt > 0 &&
        now - g_confirmedChromeAt < 0.35) return;
    if (atomic_exchange(&g_chromeConfirmInFlight, true)) {
        atomic_store(&g_chromeConfirmAgain, true);
        return;
    }
    dispatch_async(g_windowScanQueue, ^{
        NSSet<NSString *> *live = liveChromeTabs(snapshot);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (live) applyLiveChromeTabs(live, snapshot);
            atomic_store(&g_chromeConfirmInFlight, false);
            BOOL again = atomic_exchange(&g_chromeConfirmAgain, false);
            if (!again) atomic_store(&g_chromeConfirmBlocksMenu, false);
            uint64_t waiting = g_ringWaitGeneration;
            if (again) {
                startChromeTabConfirm(atomic_load(&g_chromeConfirmBlocksMenu));
            } else if (waiting && waiting == atomic_load(&g_gestureGeneration) && atomic_load(&g_gestureActive) &&
                       atomic_load(&g_ringShownGeneration) != waiting) {
                showRing(waiting);
            }
        });
    });
}

static void refreshChromeMembershipForRing(uint64_t generation) {
    if (!g_windowScanQueue) return;
    if (!atomic_load(&g_chromeConfirmInFlight) && g_confirmedChromeAt > 0 &&
        NSProcessInfo.processInfo.systemUptime - g_confirmedChromeAt < 0.8) return;
    BOOL hasTabs=NO;
    for (RingEntry *entry in g_standardRingEntries) if (entry.chromeTabID.length) { hasTabs=YES; break; }
    if (!hasTabs) return;
    NSArray *snapshot=g_standardRingEntries;
    // Samo čitanje ID-eva; nijedan tab se ne aktivira radi provere.
    dispatch_async(g_windowScanQueue, ^{
        NSSet<NSString *> *live=liveChromeTabs(snapshot);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation!=atomic_load(&g_gestureGeneration) ||
                !atomic_load(&g_gestureActive) || atomic_load(&g_gestureEnding)) return;
            NSArray *before=g_standardRingEntries;
            NSArray *clean=reconcileChromeEntries(before,live);
            NSMutableArray *identities=[NSMutableArray array];
            for (RingEntry *entry in before) if (entry.chromeTabID.length)
                [identities addObject:diagnosticEntry(entry)];
            BOOL apply=!g_shortcutSectionMode && clean!=before;
            diagnosticEvent(@"chrome_menu_inventory",@{@"known":@(live!=nil),
                @"liveCount":@(live.count),@"removed":@(before.count-clean.count),
                @"applied":@(apply),@"cards":identities});
            g_standardRingEntries=clean;
            // Zatvoren tab se skida i kad je prst već na kartici. Izbor prati
            // karticu koja je ostala, umesto da indeks padne na drugu.
            if (!apply) return;
            RingEntry *selected=g_selectedIndex>=0 && g_selectedIndex<(NSInteger)g_windowEntries.count
                ? g_windowEntries[g_selectedIndex] : nil;
            configureRingPage(clean,g_ringPage);
            NSInteger newIndex=-1;
            if (selected) {
                NSUInteger found=[g_windowEntries indexOfObjectIdenticalTo:selected];
                if (found!=NSNotFound) newIndex=(NSInteger)found;
            } else newIndex=pointerSelection((NSInteger)g_windowEntries.count,-1);
            g_selectedIndex=newIndex;
            os_unfair_lock_lock(&g_selectionLock);
            g_pendingSelection=newIndex;
            os_unfair_lock_unlock(&g_selectionLock);
            g_ringView.entries=g_windowEntries;
            g_ringView.layoutEntries=nil;
            g_ringView.selectedIndex=newIndex;
            [g_ringView updateCardLayersAnimated:NO refreshContents:YES];
            [g_ringView updateHubAnimated:NO];
            [g_ringView setNeedsDisplay:YES];
        });
    });
}

// Chrome's AppleScript tab record names the title "name" (older
// dictionaries said "title"). Missing both used to label every tab "Tab"
// with the window title, so two tabs looked like one card twice.
NSString *chromeTabRecordTitle(NSDictionary *record) {
    for (NSString *key in @[@"title", @"name"]) {
        id value = record[key];
        if ([value isKindOfClass:NSString.class] && [value length]) return value;
    }
    return @"Tab";
}

// Upit je vezan za PID, jer Chrome za snimanje može imati isti bundle ID.
NSArray<NSDictionary *> *fetchChromeTabRows(pid_t pid) {
    @synchronized ([SBApplication class]) {
    if (!ensureChromeAutomation(YES)) return nil;
    NSMutableArray<NSDictionary *> *rows=[NSMutableArray array];
    @try {
        SBApplication *chrome=[SBApplication applicationWithProcessIdentifier:pid];
        if (!chrome) return nil;
        chrome.sendMode=kAEWaitReply | kAENeverInteract;
        chrome.timeout=60;
        NSArray *windows=[chrome valueForKey:@"windows"];
        NSUInteger windowIndex=0;
        for (id window in windows) {
            windowIndex++;
            NSString *windowID=[[window valueForKey:@"id"] description];
            id boundsValue=[window valueForKey:@"bounds"];
            NSRect bounds=NSZeroRect;
            if ([boundsValue isKindOfClass:NSValue.class]) bounds=[boundsValue rectValue];
            NSUInteger activeIndex=[[window valueForKey:@"activeTabIndex"] unsignedIntegerValue];
            NSString *windowTitle=[window valueForKey:@"name"] ?: @"";
            BOOL minimized=[[window valueForKey:@"minimized"] boolValue];
            NSArray *records=[[window valueForKey:@"tabs"] valueForKey:@"properties"];
            NSUInteger index=0;
            for (NSDictionary *record in records) {
                index++;
                NSString *tabID=[record[@"id"] description];
                if (!windowID.length || !tabID.length) continue;
                [rows addObject:@{@"windowIndex":@(windowIndex),@"windowID":windowID,
                    @"tabIndex":@(index),@"tabID":tabID,@"activeIndex":@(activeIndex),
                    @"minimized":@(minimized),
                    @"bounds":[NSValue valueWithRect:bounds],@"windowTitle":windowTitle,
                    @"title":chromeTabRecordTitle(record),@"URL":record[@"URL"] ?: @""}];
            }
        }
        if (chrome.lastError) return nil;
    } @catch (NSException *exception) {
        diagnosticEvent(@"chrome_inventory_error",@{@"targetPID":@(pid),@"reason":exception.name ?: @"unknown"});
        return nil;
    }
    static NSMutableDictionary<NSNumber *,NSString *> *lastInventories;
    if (!lastInventories) lastInventories=[NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *ids=[NSMutableArray arrayWithCapacity:rows.count];
    for (NSDictionary *row in rows) [ids addObject:[NSString stringWithFormat:@"%@:%@",row[@"windowID"],row[@"tabID"]]];
    NSString *inventory=[ids componentsJoinedByString:@","];
    if (![inventory isEqualToString:lastInventories[@(pid)]]) {
        diagnosticEvent(@"chrome_inventory",@{@"targetPID":@(pid),@"tabs":@(rows.count),@"ids":ids});
        lastInventories[@(pid)]=inventory;
    }
    return rows;
    }
}

static BOOL validChromeID(NSString *identifier) {
    return identifier.length > 0 &&
        [identifier rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location == NSNotFound;
}

static BOOL ensureChromeAutomation(BOOL askUser) {
    static NSTimeInterval s_nextCheck = 0;
    static int s_cached = -1; // 1 granted, 0 denied, -1 unknown, -2 waiting for prompt
    static BOOL s_didAsk = NO;
    static BOOL s_loggedDenial = NO;
    if (s_cached == 1) return YES;

    BOOL chromeRunning = NO;
    for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
        if ([app.bundleIdentifier isEqualToString:@"com.google.Chrome"]) {
            chromeRunning = YES;
            break;
        }
    }
    if (!chromeRunning) return NO;

    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if ((s_cached == 0 || s_cached == -2) && now < s_nextCheck) return NO;

    BOOL shouldAsk = askUser && !s_didAsk && [NSThread isMainThread];
    if (shouldAsk) s_didAsk = YES;

    NSAppleEventDescriptor *target =
        [NSAppleEventDescriptor descriptorWithBundleIdentifier:@"com.google.Chrome"];
    OSStatus status = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, shouldAsk);
    if (status == noErr) {
        s_cached = 1;
        s_loggedDenial = NO;
        return YES;
    }
    if (status == procNotFound || status == -600) return NO;
    if (status == -1744) { // errAEEventWouldRequireUserConsent
        s_cached = -2;
        s_nextCheck = now + 2.0;
        return NO;
    }
    s_cached = 0;
    s_nextCheck = now + 8.0;
    if (!s_loggedDenial) {
        fprintf(stderr,
                "[Chrome tabs] Automation denied (status=%d). Enable Touchpad Switcher -> Google Chrome in System Settings -> Privacy & Security -> Automation.\n",
                (int)status);
        s_loggedDenial = YES;
    }
    return NO;
}

static BOOL runChromeScript(NSString *source) {
    NSTimeInterval started=NSProcessInfo.processInfo.systemUptime;
    NSAppleScript *script = [[NSAppleScript alloc] initWithSource:source];
    NSDictionary *error = nil;
    NSAppleEventDescriptor *result = nil;
    @synchronized ([NSAppleScript class]) {
        result = [script executeAndReturnError:&error];
    }
    diagnosticEvent(@"chrome_script_result",@{@"success":@(!error && [result.stringValue isEqualToString:@"ok"]),
        @"result":error ? @"apple_event_error" : (result.stringValue ?: @"empty"),
        @"errorCode":error[NSAppleScriptErrorNumber] ?: @0,
        @"milliseconds":@((NSProcessInfo.processInfo.systemUptime-started)*1000)});
    if (error) {
        NSLog(@"[Chrome tabs] switch script failed: %@", error[NSAppleScriptErrorMessage] ?: error);
        return NO;
    }
    return [result.stringValue isEqualToString:@"ok"];
}

// Video and audio in the tabs are handled by ring_media.m, which notices the
// switch on its own.
static BOOL setChromeActiveTabWithIndex(pid_t pid, NSString *windowID, NSString *tabID, NSUInteger tabIndex1Based) {
    @synchronized ([SBApplication class]) {
    diagnosticEvent(@"chrome_switch_requested",@{@"targetPID":@(pid),@"window":windowID ?: @"",@"tab":tabID ?: @""});
    if (!validChromeID(windowID) || !ensureChromeAutomation(NO)) return NO;
    @try {
        SBApplication *chrome=[SBApplication applicationWithProcessIdentifier:pid];
        chrome.sendMode=kAEWaitReply | kAENeverInteract;
        chrome.timeout=60;
        SBElementArray *windows=[chrome valueForKey:@"windows"];
        id window=[windows objectWithID:windowID];
        NSArray *records=[[window valueForKey:@"tabs"] valueForKey:@"properties"];
        NSUInteger selected=0;
        if (validChromeID(tabID)) {
            for (NSUInteger i=0;i<records.count;i++) if ([[records[i][@"id"] description] isEqualToString:tabID]) {
                selected=i+1; break;
            }
        } else if (tabIndex1Based>0 && tabIndex1Based<=records.count) selected=tabIndex1Based;
        if (!selected || chrome.lastError) return NO;
        [window setValue:@1 forKey:@"index"];
        [window setValue:@(selected) forKey:@"activeTabIndex"];
        return chrome.lastError==nil;
    } @catch (NSException *exception) {
        diagnosticEvent(@"chrome_switch_error",@{@"targetPID":@(pid),@"reason":exception.name ?: @"unknown"});
        return NO;
    }
    }
}

// A second surface of an already listed window: no title and mostly inside
#pragma mark - Thumbnails

// Failed windows (for example minimized/off-Space windows) are retried with
// exponential backoff. All callers mutate these dictionaries on the main queue.
static BOOL thumbnailCaptureIsCoolingDown(NSNumber *windowKey) {
    @synchronized ([NSMutableDictionary class]) {
        if (!g_thumbnailFailureUntil) return NO;
        return g_thumbnailFailureUntil[windowKey].doubleValue > NSDate.timeIntervalSinceReferenceDate;
    }
}

static void recordThumbnailCaptureFailure(NSNumber *windowKey) {
    @synchronized ([NSMutableDictionary class]) {
        if (!g_thumbnailFailureUntil) g_thumbnailFailureUntil = [NSMutableDictionary dictionary];
        if (!g_thumbnailFailureCount) g_thumbnailFailureCount = [NSMutableDictionary dictionary];
        NSUInteger failures = g_thumbnailFailureCount[windowKey].unsignedIntegerValue + 1;
        g_thumbnailFailureCount[windowKey] = @(failures);
        NSTimeInterval delay = MIN(4.0, pow(2.0, MIN(failures - 1, 2)));
        g_thumbnailFailureUntil[windowKey] = @(NSDate.timeIntervalSinceReferenceDate + delay);
    }
}

static void recordThumbnailCaptureSuccess(NSNumber *windowKey) {
    @synchronized ([NSMutableDictionary class]) {
        [g_thumbnailFailureUntil removeObjectForKey:windowKey];
        [g_thumbnailFailureCount removeObjectForKey:windowKey];
    }
}

static const size_t kThumbnailPixelWidth = 640;
static const size_t kThumbnailPixelHeight = 384;

// Capture in the window's own proportions. A fixed 640x384 frame around a
// narrower window (Stage Manager shrinks the active one) was padded with white.

static void configureThumbnailSize(SCStreamConfiguration *configuration, SCWindow *window) {
    CGFloat width = window.frame.size.width, height = window.frame.size.height;
    size_t pixelWidth = kThumbnailPixelWidth, pixelHeight = kThumbnailPixelHeight;
    if (width > 1 && height > 1) {
        // A tall window (portrait display) is limited by height, keeping its
        // proportions instead of a wider frame with black margins.
        pixelHeight = (size_t)MAX(lround(kThumbnailPixelWidth * height / width), 120);
        if (pixelHeight > 960) {
            pixelHeight = 960;
            pixelWidth = (size_t)MAX(lround(960 * width / height), 120);
        }
    }
    configuration.width = pixelWidth;
    configuration.height = pixelHeight;
    // Without this a window smaller than the frame (1x display) is copied at
    // its own size into the top left corner, with the rest left black.
    configuration.scalesToFit = YES;
    configuration.preservesAspectRatio = YES;
    configuration.backgroundColor = CGColorGetConstantColor(kCGColorBlack);
}

static NSData *encodedJPEGFromCGImage(CGImageRef image, double quality) {
    if (!image) return nil;
    NSMutableData *data = [NSMutableData data];
    // This Mac cannot write WebP via ImageIO. JPEG keeps the cache small.
    CGImageDestinationRef dest = CGImageDestinationCreateWithData(
        (__bridge CFMutableDataRef)data, (__bridge CFStringRef)@"public.jpeg", 1, NULL);
    if (!dest) return nil;
    NSDictionary *props = @{
        (id)kCGImageDestinationLossyCompressionQuality: @(quality)
    };
    CGImageDestinationAddImage(dest, image, (__bridge CFDictionaryRef)props);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    return (ok && data.length > 64) ? data : nil;
}

static CGImageRef copyScaledImage(CGImageRef image, size_t width, size_t height) {
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = CGBitmapContextCreate(NULL, width, height, 8, 0, space,
        kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Host);
    CGColorSpaceRelease(space);
    if (!context) return NULL;
    CGContextSetInterpolationQuality(context, kCGInterpolationHigh);
    CGContextDrawImage(context, CGRectMake(0, 0, width, height), image);
    CGImageRef scaled = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    return scaled;
}

// A capture larger than a card is shrunk for the card, and the large copy
// lives as long as the thumbnail itself, in whichever cache holds it.
static NSData *encodedThumbnailFromCGImage(CGImageRef image) {
    if (!image) return nil;
    size_t width = CGImageGetWidth(image), height = CGImageGetHeight(image);
    if (width <= kThumbnailPixelWidth * 3 / 2) return encodedJPEGFromCGImage(image, 0.72);
    size_t smallWidth = kThumbnailPixelWidth;
    size_t smallHeight = MAX((size_t)1, (size_t)lround((double)height * smallWidth / width));
    CGImageRef small = copyScaledImage(image, smallWidth, smallHeight);
    NSData *thumbnail = encodedJPEGFromCGImage(small, 0.72);
    if (small) CGImageRelease(small);
    return thumbnail;
}

static NSImage *thumbnailImageFromData(NSData *data) {
    if (!data.length) return nil;
    NSImage *image = [[NSImage alloc] initWithData:data];
    if (!image || image.size.width < 8) return nil;
    image.cacheMode = NSImageCacheNever;
    return image;
}

static NSImage *resolvedThumbnail(RingEntry *entry) {
    if (!atomic_load(&g_settingThumbnails)) return nil;
    if (entry.thumbnail) return entry.thumbnail;
    if (!entry.thumbnailData.length) return nil;
    entry.thumbnail = thumbnailImageFromData(entry.thumbnailData);
    return entry.thumbnail;
}

static void applyThumbnailDataToEntry(RingEntry *entry, NSData *data) {
    if (!atomic_load(&g_settingThumbnails)) return;
    if (!entry) return;
    entry.thumbnailData = data;
    if (data.length && atomic_load(&g_ringOverlayVisible)) {
        entry.thumbnail = thumbnailImageFromData(data);
    } else {
        entry.thumbnail = nil;
    }
}

static void releaseDecodedThumbnails(void) {
    for (RingEntry *entry in g_windowEntries) {
        entry.thumbnail = nil;
    }
    g_currentRingEntry.thumbnail = nil;
}

void thumbnailsSettingChanged(void) {
    if (!atomic_load(&g_settingThumbnails)) {
        @synchronized ([NSMutableDictionary class]) {
            [g_thumbnailCache removeAllObjects];
            [g_tabThumbnailCache removeAllObjects];
            [g_windowLastCaptured removeAllObjects];
            [g_tabLastCaptured removeAllObjects];
            [g_chromeWindowLastCapture removeAllObjects];
            [g_thumbnailSettled removeAllObjects];
            NSArray *entries = g_currentRingEntry ? [g_windowEntries arrayByAddingObject:g_currentRingEntry] : g_windowEntries;
            for (RingEntry *entry in entries) { entry.thumbnail = nil; entry.thumbnailData = nil; }
        }
        g_magnifiedBackdrop.contents = nil;
        g_magnifiedBackdrop.hidden = YES;
        [g_snapshotPanel orderOut:nil];
    }
    g_ringView.layoutEntries = nil;
    [g_ringView setNeedsDisplay:YES];
}


static CGRect currentWindowBounds(CGWindowID windowID) {
    CGRect bounds = CGRectNull;
    const void *ids[] = { (const void *)(uintptr_t)windowID };
    CFArrayRef idArray = CFArrayCreate(NULL, ids, 1, NULL);
    CFArrayRef descriptions = idArray ? CGWindowListCreateDescriptionFromArray(idArray) : NULL;
    if (descriptions && CFArrayGetCount(descriptions) > 0) {
        NSDictionary *info = (__bridge NSDictionary *)CFArrayGetValueAtIndex(descriptions, 0);
        CFDictionaryRef boundsDict = (__bridge CFDictionaryRef)info[(id)kCGWindowBounds];
        if (boundsDict) CGRectMakeWithDictionaryRepresentation(boundsDict, &bounds);
    }
    if (descriptions) CFRelease(descriptions);
    if (idArray) CFRelease(idArray);
    return bounds;
}

static BOOL boundsClose(CGRect a, CGRect b) {
    if (CGRectIsNull(a) || CGRectIsNull(b)) return NO;
    return fabs(a.origin.x - b.origin.x) <= 2 && fabs(a.origin.y - b.origin.y) <= 2 &&
           fabs(a.size.width - b.size.width) <= 2 && fabs(a.size.height - b.size.height) <= 2;
}

// A window in the middle of an animation (Stage Manager moving it to or from
// its strip, a resize, app switching) gives a skewed picture on a black
// background. The window must have the size ScreenCaptureKit listed and must
// not move while it is captured; otherwise the old picture stays.
static BOOL windowIsSettled(SCWindow *window, CGRect *boundsOut) {
    CGRect bounds = currentWindowBounds(window.windowID);
    if (boundsOut) *boundsOut = bounds;
    return !CGRectIsNull(bounds) &&
           fabs(bounds.size.width - window.frame.size.width) <= 2 &&
           fabs(bounds.size.height - window.frame.size.height) <= 2;
}

static CGImageRef captureWindowImage(SCWindow *window) {
    if (!atomic_load(&g_settingThumbnails)) return NULL;
    CGRect boundsBefore = CGRectNull;
    if (!windowIsSettled(window, &boundsBefore)) return NULL;
    SCContentFilter *filter = [[SCContentFilter alloc] initWithDesktopIndependentWindow:window];
    SCStreamConfiguration *configuration = [SCStreamConfiguration new];
    configureThumbnailSize(configuration, window);
    configuration.showsCursor = NO;
    configuration.ignoreShadowsSingleWindow = YES;
    dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
    __block CGImageRef result = NULL;
    __block _Atomic(bool) timedOut = false;
    [SCScreenshotManager captureImageWithFilter:filter configuration:configuration
                              completionHandler:^(CGImageRef image, NSError *error) {
        if (image && !atomic_load(&timedOut)) {
            result = (CGImageRef)CFRetain(image);
        } else if (error && !atomic_load(&timedOut)) {
            NSLog(@"ScreenCaptureKit thumbnail failed: %@", error.localizedDescription);
        }
        dispatch_semaphore_signal(semaphore);
    }];
    if (dispatch_semaphore_wait(semaphore, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(800 * NSEC_PER_MSEC))) != 0) {
        atomic_store(&timedOut, true);
    }
    if (result && !boundsClose(boundsBefore, currentWindowBounds(window.windowID))) {
        CGImageRelease(result);   // moved during the capture
        result = NULL;
    }
    return result;
}

static void noteChromeSelectionChanges(NSArray<RingEntry *> *entries) {
    @synchronized ([NSMutableDictionary class]) {
        if (!g_lastSelectedChromeTabKeys) g_lastSelectedChromeTabKeys = [NSMutableDictionary dictionary];
        if (!g_chromeForceCaptureKeys) g_chromeForceCaptureKeys = [NSMutableSet set];
        NSMutableDictionary<NSNumber *, NSString *> *latest = [NSMutableDictionary dictionary];
        for (RingEntry *entry in entries) {
            if (!entry.isTab || !entry.isSelectedTab) continue;
            if (![entry.application.bundleIdentifier isEqualToString:@"com.google.Chrome"]) continue;
            if (entry.windowID == kCGNullWindowID) continue;
            NSNumber *windowKey = @(entry.windowID);
            NSString *tabKey = tabThumbnailKey(entry);
            latest[windowKey] = tabKey;
            NSString *previous = g_lastSelectedChromeTabKeys[windowKey];
            if (previous.length && ![previous isEqualToString:tabKey]) {
                [g_chromeForceCaptureKeys addObject:tabKey];
                g_chromeWindowLastCapture[windowKey] = @0;
                [g_tabLastCaptured removeObjectForKey:tabKey];
            }
        }
        g_lastSelectedChromeTabKeys = latest;
    }
}

// Chrome's active tab and its page, read at capture time. The periodic scan can
// be two seconds old, and a screenshot stored under the wrong tab stays there.
static NSString *chromeActiveTab(pid_t pid, NSString *windowID, NSString **urlOut) {
    @synchronized ([SBApplication class]) {
    if (!validChromeID(windowID) || !ensureChromeAutomation(NO)) return nil;
    @try {
        SBApplication *chrome=[SBApplication applicationWithProcessIdentifier:pid];
        chrome.sendMode=kAEWaitReply | kAENeverInteract;
        chrome.timeout=60;
        SBElementArray *windows=[chrome valueForKey:@"windows"];
        id window=[windows objectWithID:windowID];
        NSDictionary *record=[[window valueForKey:@"activeTab"] valueForKey:@"properties"];
        NSString *tabID=[record[@"id"] description];
        if (chrome.lastError || !validChromeID(tabID)) return nil;
        if (urlOut) *urlOut=record[@"URL"];
        return tabID;
    } @catch (NSException *exception) { return nil; }
    }
}

// Identitet mora ostati isti tokom čekanja na iscrtavanje i samog snimanja.
static BOOL sameChromeCapturePage(NSString *beforeID, NSString *beforeURL,
                                  NSString *afterID, NSString *afterURL) {
    return beforeID.length && beforeURL.length && [beforeID isEqualToString:afterID] &&
        [chromePageIdentity(beforeURL) isEqualToString:chromePageIdentity(afterURL)];
}

static CGImageRef captureVerifiedChromeWindow(SCWindow *window, NSString *chromeWindowID,
                                              NSString **tabOut, NSString **urlOut) {
    NSString *beforeURL = nil;
    NSString *beforeID = chromeActiveTab(window.owningApplication.processID,chromeWindowID, &beforeURL);
    if (!beforeID.length || !beforeURL.length) return NULL;
    // Chrome može promeniti aktivni ID pre nego što prikaže novu stranicu.
    usleep(180000);
    NSString *settledURL = nil;
    NSString *settledID = chromeActiveTab(window.owningApplication.processID,chromeWindowID, &settledURL);
    if (!sameChromeCapturePage(beforeID,beforeURL,settledID,settledURL)) return NULL;
    CGImageRef image = captureWindowImage(window);
    if (!image) return NULL;
    NSString *afterURL = nil;
    NSString *afterID = chromeActiveTab(window.owningApplication.processID,chromeWindowID, &afterURL);
    if (!sameChromeCapturePage(beforeID,beforeURL,afterID,afterURL)) {
        CGImageRelease(image);
        return NULL;
    }
    if (tabOut) *tabOut = afterID;
    if (urlOut) *urlOut = afterURL;
    return image;
}

static _Atomic(bool) g_liveCaptureBusy = false;

static NSMutableDictionary<NSNumber *, NSValue *> *g_windowFullSize;

static BOOL stageManagerEnabled(void) {
    static NSTimeInterval s_checkedAt = -10;
    static BOOL s_enabled = NO;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (now - s_checkedAt > 2.0) {
        s_checkedAt = now;
        CFPreferencesAppSynchronize(CFSTR("com.apple.WindowManager"));
        Boolean valid = false;
        s_enabled = CFPreferencesGetAppBooleanValue(CFSTR("GloballyEnabled"), CFSTR("com.apple.WindowManager"), &valid) && valid;
    }
    return s_enabled;
}

// On-screen windows worth a screenshot. Stage Manager keeps other windows on
// screen as small tilted previews in its strip; capturing those gave cut-off
// pictures with a white background. Such a window keeps its last full picture.
static NSMutableSet<NSNumber *> *capturableOnScreenWindowIDs(void) {
    NSMutableSet<NSNumber *> *windowIDs = [NSMutableSet set];
    CFArrayRef onScreenWindows = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID);
    if (!onScreenWindows) return windowIDs;
    BOOL stageManager = stageManagerEnabled();
    @synchronized ([NSMutableDictionary class]) {
        if (!g_windowFullSize) g_windowFullSize = [NSMutableDictionary dictionary];
        for (CFIndex i = 0; i < CFArrayGetCount(onScreenWindows); i++) {
            NSDictionary *info = (__bridge NSDictionary *)CFArrayGetValueAtIndex(onScreenWindows, i);
            NSNumber *wid = info[(id)kCGWindowNumber];
            NSDictionary *bounds = info[(id)kCGWindowBounds];
            if (!wid || ![bounds isKindOfClass:[NSDictionary class]]) continue;
            CGFloat width = [bounds[@"Width"] doubleValue], height = [bounds[@"Height"] doubleValue];
            NSSize fullSize = g_windowFullSize[wid].sizeValue;
            BOOL shrunk = width < fullSize.width * 0.6 || height < fullSize.height * 0.6;
            BOOL stripSized = stageManager && width < 320 && height < 320;
            if (shrunk || stripSized) continue;
            if (width * height > fullSize.width * fullSize.height) {
                g_windowFullSize[wid] = [NSValue valueWithSize:NSMakeSize(width, height)];
            }
            [windowIDs addObject:wid];
        }
    }
    CFRelease(onScreenWindows);
    return windowIDs;
}

// Captures visible windows right away instead of waiting for the periodic
// planner: the app being left (onlyPID) or, when the ring opens, every visible
// window whose picture is older than minAge. Results are stored in one pass so
// an open ring redraws once.
// Whether a background pass should capture this window or tab: once when it
// appears, once more kThumbnailSettleDelay later, and then not again.
static BOOL backgroundCaptureWanted(id key, BOOL hasPicture, NSTimeInterval last, NSTimeInterval now) {
    @synchronized ([NSMutableDictionary class]) {
        if (!hasPicture || last <= 0) return YES;
        if ([g_thumbnailSettled containsObject:key] || now - last < kThumbnailSettleDelay) return NO;
        if (!g_thumbnailSettled) g_thumbnailSettled = [NSMutableSet set];
        [g_thumbnailSettled addObject:key];
        return YES;
    }
}

// minAge kThumbnailBackgroundOnly captures only what backgroundCaptureWanted
// asks for; any other value recaptures pictures older than minAge seconds.
static void refreshThumbnailsNow(pid_t onlyPID, NSTimeInterval minAge) {
    if (!atomic_load(&g_settingThumbnails) || !g_liveCaptureQueue || !CGPreflightScreenCaptureAccess()) return;
    NSMutableSet<NSNumber *> *onScreenIDs = capturableOnScreenWindowIDs();
    NSArray<RingEntry *> *visibleEntries = g_currentRingEntry
        ? [g_windowEntries arrayByAddingObject:g_currentRingEntry] : g_windowEntries;

    pid_t frontPID = NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    NSMutableDictionary<NSNumber *, RingEntry *> *entryByWindow = [NSMutableDictionary dictionary];
    NSMutableArray<NSNumber *> *windowOrder = [NSMutableArray array];
    for (RingEntry *entry in visibleEntries) {
        NSNumber *windowKey = @(entry.windowID);
        if (entry.windowID == kCGNullWindowID || ![onScreenIDs containsObject:windowKey]) continue;
        if (onlyPID > 0 && entry.application.processIdentifier != onlyPID) continue;
        if (entry.isTab && [entry.application.bundleIdentifier isEqualToString:@"com.google.Chrome"] &&
            (!entry.chromeWindowID.length || !entry.chromeTabID.length)) continue;
        RingEntry *current = entryByWindow[windowKey];
        if (!current) [windowOrder addObject:windowKey];
        // Tabs share one window and only the selected tab is on screen.
        if (!current || (!current.isSelectedTab && entry.isSelectedTab)) entryByWindow[windowKey] = entry;
    }

    NSMutableArray<NSDictionary *> *targets = [NSMutableArray array];
    @synchronized ([NSMutableDictionary class]) {
        for (NSNumber *windowKey in windowOrder) {
            RingEntry *entry = entryByWindow[windowKey];
            NSString *tabKey = entry.isTab ? tabThumbnailKey(entry) : nil;
            NSTimeInterval last = tabKey ? g_tabLastCaptured[tabKey].doubleValue
                                         : g_windowLastCaptured[windowKey].doubleValue;
            if (minAge == kThumbnailBackgroundOnly) {
                BOOL hasPicture = tabKey ? g_tabThumbnailCache[tabKey] != nil : g_thumbnailCache[windowKey] != nil;
                if (!backgroundCaptureWanted(tabKey ?: windowKey, hasPicture, last, now)) continue;
            } else if (last > 0 && now - last < minAge) continue;
            NSMutableDictionary *target = [@{
                @"window": windowKey,
                @"pid": @(entry.application.processIdentifier)
            } mutableCopy];
            if (tabKey) target[@"tabKey"] = tabKey;
            if (entry.isTab && entry.chromeWindowID.length) target[@"chromeWindowID"] = entry.chromeWindowID;
            // The window the user is looking at goes first.
            if (entry.application.processIdentifier == frontPID) [targets insertObject:target atIndex:0];
            else [targets addObject:target];
        }
    }
    if (!targets.count || atomic_exchange(&g_liveCaptureBusy, true)) return;

    dispatch_async(g_liveCaptureQueue, ^{
        @try {
        if (!atomic_load(&g_settingThumbnails)) return;
        dispatch_semaphore_t listed = dispatch_semaphore_create(0);
        __block NSArray<SCWindow *> *shareableWindows = nil;
        [SCShareableContent getShareableContentExcludingDesktopWindows:YES onScreenWindowsOnly:YES
                                                    completionHandler:^(SCShareableContent *content, NSError *error) {
            (void)error;
            shareableWindows = content.windows;
            dispatch_semaphore_signal(listed);
        }];
        if (dispatch_semaphore_wait(listed, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1000 * NSEC_PER_MSEC))) != 0) return;

        NSMutableArray<NSDictionary *> *results = [NSMutableArray array];
        for (NSDictionary *target in targets) {
            NSNumber *windowKey = target[@"window"];
            SCWindow *window = nil;
            for (SCWindow *candidate in shareableWindows) {
                if (candidate.windowID == windowKey.unsignedIntValue) { window = candidate; break; }
            }
            if (!window) continue;
            NSString *tabKey = target[@"tabKey"];
            NSString *pageURL = nil;
            NSString *chromeWindowID = target[@"chromeWindowID"];
            CGImageRef image = NULL;
            if (chromeWindowID.length) {
                NSString *activeTabID = nil;
                image = captureVerifiedChromeWindow(window, chromeWindowID, &activeTabID, &pageURL);
                if (!image || !activeTabID.length) continue;
                tabKey = [NSString stringWithFormat:@"%d:chrome:%@:%@", [target[@"pid"] intValue],
                          chromeWindowID, activeTabID];
            } else {
                image = captureWindowImage(window);
            }
            if (!image) continue;
            NSData *data = encodedThumbnailFromCGImage(image);
            CGImageRelease(image);
            if (!data) continue;
            NSMutableDictionary *result = [@{@"window": windowKey, @"data": data} mutableCopy];
            if (tabKey) result[@"tabKey"] = tabKey;
            if (pageURL) result[@"pageURL"] = pageURL;
            [results addObject:result];
        }
        if (!results.count) return;

        dispatch_async(dispatch_get_main_queue(), ^{
            @synchronized ([NSMutableDictionary class]) {
                if (!atomic_load(&g_settingThumbnails)) return;
                NSNumber *stamp = @(NSProcessInfo.processInfo.systemUptime);
                for (NSDictionary *result in results) {
                    NSNumber *windowKey = result[@"window"];
                    NSString *tabKey = result[@"tabKey"];
                    NSData *data = result[@"data"];
                    recordThumbnailCaptureSuccess(windowKey);
                    if (tabKey) {
                        g_tabThumbnailCache[tabKey] = data;
                        g_tabLastCaptured[tabKey] = stamp;
                        if (result[@"pageURL"]) {
                            g_tabCachedURL[tabKey] = chromePageIdentity(result[@"pageURL"]) ?: @"";
                            g_chromeWindowLastCapture[windowKey] = stamp;
                        }
                    } else {
                        g_thumbnailCache[windowKey] = data;
                        g_windowLastCaptured[windowKey] = stamp;
                    }
                    for (RingEntry *entry in visibleEntries) {
                        if (entry.windowID != windowKey.unsignedIntValue) continue;
                        BOOL matches = tabKey ? (entry.isTab && [tabThumbnailKey(entry) isEqualToString:tabKey])
                                              : !entry.isTab;
                        if (matches && result[@"pageURL"])
                            matches = [chromePageIdentity(entry.tabURL) isEqualToString:chromePageIdentity(result[@"pageURL"])];
                        if (matches) applyThumbnailDataToEntry(entry, data);
                    }
                }
            }
            if (g_ringView && atomic_load(&g_ringOverlayVisible)) [g_ringView setNeedsDisplay:YES];
        });
        } @finally { atomic_store(&g_liveCaptureBusy, false); }
    });
}

static void scheduleChromeBackgroundPrefetch(NSArray<RingEntry *> *entries) {
    (void)entries;
}


// Chrome tabs that were never on screen have no picture, because Chrome paints
// only the tab in front. While the ring is open, its blur hides the windows
// behind it, so those tabs are loaded and captured there:
//   1. every such tab is put in front for an instant, which makes Chrome start
//      loading all of them at once, in the background;
//   2. one by one, each is put in front again, captured once its page has
//      loaded, and the tab each window showed before is put back.
// A Chrome window hidden behind other windows is not painted by Chrome, so it
// is raised for this (without activating Chrome) and the window that was in
// front is raised again afterwards. The tab under the fingers goes first.
static _Atomic(bool) g_hiddenTabLoaderRunning = false;

static void loadHiddenChromeTabs(uint64_t generation) {
    // Skriveni tabovi čuvaju poslednji snimak; nikada ih ne aktiviraj radi slike.
    (void)generation;
}

static void releaseTabThumbnailRequest(RingEntry *entry) {
    NSString *key = tabThumbnailKey(entry);
    dispatch_async(dispatch_get_main_queue(), ^{
        @synchronized ([NSMutableDictionary class]) { [g_tabThumbnailRequests removeObject:key]; }
    });
}

static void captureTabThumbnails(NSArray<SCWindow *> *shareableWindows, NSArray<RingEntry *> *tabEntries) {
    if (!atomic_load(&g_settingThumbnails)) {
        for (RingEntry *entry in tabEntries) releaseTabThumbnailRequest(entry);
        return;
    }
    if (!tabEntries.count) return;
    if (!g_tabCaptureQueue) g_tabCaptureQueue = dispatch_queue_create("touchpad.ring.tab-thumbnails", DISPATCH_QUEUE_SERIAL);
    dispatch_async(g_tabCaptureQueue, ^{
        NSMutableDictionary<NSNumber *, NSMutableArray<RingEntry *> *> *entriesByWindow = [NSMutableDictionary dictionary];
        for (RingEntry *entry in tabEntries) {
            if ([entry.application.bundleIdentifier isEqualToString:@"com.google.Chrome"]) {
                // Chrome uses the shared windowID cache in capturePendingThumbnails.
                releaseTabThumbnailRequest(entry);
                continue;
            }
            NSMutableArray *group = entriesByWindow[@(entry.windowID)];
            if (!group) entriesByWindow[@(entry.windowID)] = group = [NSMutableArray array];
            [group addObject:entry];
        }
        for (NSNumber *windowID in entriesByWindow) {
            if (thumbnailCaptureIsCoolingDown(windowID)) {
                for (RingEntry *entry in entriesByWindow[windowID]) releaseTabThumbnailRequest(entry);
                continue;
            }
            SCWindow *shareableWindow = nil;
            for (SCWindow *candidate in shareableWindows) {
                if (candidate.windowID == windowID.unsignedIntValue) { shareableWindow = candidate; break; }
            }
            NSArray<RingEntry *> *group = entriesByWindow[windowID];
            if (!shareableWindow) {
                dispatch_async(dispatch_get_main_queue(), ^{ recordThumbnailCaptureFailure(windowID); });
                for (RingEntry *entry in group) releaseTabThumbnailRequest(entry);
                continue;
            }
            RingEntry *selectedEntry = nil;
            for (RingEntry *entry in group) if (entry.isSelectedTab) { selectedEntry = entry; break; }
            if (!selectedEntry) selectedEntry = group.firstObject;
            if (!selectedEntry) {
                for (RingEntry *entry in group) releaseTabThumbnailRequest(entry);
                continue;
            }

            NSMutableDictionary<NSString *, NSData *> *capturedThumbnails = [NSMutableDictionary dictionary];
            CGImageRef capturedImage = captureWindowImage(shareableWindow);
            if (capturedImage) {
                NSData *encoded = encodedThumbnailFromCGImage(capturedImage);
                if (encoded) capturedThumbnails[tabThumbnailKey(selectedEntry)] = encoded;
                CGImageRelease(capturedImage);
            }

            dispatch_async(dispatch_get_main_queue(), ^{
                @synchronized ([NSMutableDictionary class]) {
                if (atomic_load(&g_settingThumbnails) && capturedThumbnails.count) {
                    recordThumbnailCaptureSuccess(windowID);
                    for (NSString *key in capturedThumbnails) {
                        NSData *thumbnail = capturedThumbnails[key];
                        g_tabThumbnailCache[key] = thumbnail;
                        if (!g_tabLastCaptured) g_tabLastCaptured = [NSMutableDictionary dictionary];
                        g_tabLastCaptured[key] = @(NSProcessInfo.processInfo.systemUptime);
                        for (RingEntry *current in g_windowEntries) {
                            if (current.isTab && [tabThumbnailKey(current) isEqualToString:key]) {
                                applyThumbnailDataToEntry(current, thumbnail);
                            }
                        }
                    }
                } else {
                    recordThumbnailCaptureFailure(windowID);
                }
                for (RingEntry *entry in group) {
                    [g_tabThumbnailRequests removeObject:tabThumbnailKey(entry)];
                }
                if (g_ringView) {
                    g_ringView.entries = g_windowEntries;
                    [g_ringView setNeedsDisplay:YES];
                }
                }
            });
        }
    });
}

static void capturePendingThumbnails(NSArray<RingEntry *> *entries,
                                    NSDictionary<NSNumber *, NSData *> *thumbnailSnapshot,
                                    NSDictionary<NSString *, NSData *> *tabThumbnailSnapshot,
                                    NSDictionary<NSString *, NSNumber *> *tabLastCapturedSnapshot,
                                    NSTimeInterval retryAfter) {
    if (!atomic_load(&g_settingThumbnails) || atomic_load(&g_gestureActive)) return;
    @synchronized ([NSMutableDictionary class]) {
    NSMutableSet<NSNumber *> *wantedIDs = [NSMutableSet set];
    NSMutableSet<NSNumber *> *wantedChromeIDs = [NSMutableSet set];
    NSMutableArray<RingEntry *> *wantedTabs = [NSMutableArray array];
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    NSMutableSet<NSNumber *> *onScreenIDs = capturableOnScreenWindowIDs();

    NSCountedSet<NSNumber *> *tabWindowIDCounts = [NSCountedSet set];
    for (RingEntry *entry in entries) {
        if (entry.isTab && entry.windowID != kCGNullWindowID) {
            [tabWindowIDCounts addObject:@(entry.windowID)];
        }
    }

    for (RingEntry *entry in entries) {
        NSNumber *key = @(entry.windowID);
        if (entry.windowID != kCGNullWindowID && ![onScreenIDs containsObject:key]) continue;
        if (entry.isTab) {
            BOOL isChromeTab = [entry.application.bundleIdentifier isEqualToString:@"com.google.Chrome"];
            if (isChromeTab) {
                // Chrome koristi isključivo snimanje sa stvarnim ID-em pre i
                // posle slike; periodični spisak tabova može biti zastareo.
                continue;
            }

            NSString *tabKey = tabThumbnailKey(entry);
            BOOL isUniqueTabWindow = (entry.windowID != kCGNullWindowID && [tabWindowIDCounts countForObject:key] == 1);
            BOOL canCapture = entry.isSelectedTab || isUniqueTabWindow;
            NSTimeInterval lastCap = tabLastCapturedSnapshot[tabKey] ? tabLastCapturedSnapshot[tabKey].doubleValue : 0;
            if (canCapture && entry.windowID != kCGNullWindowID &&
                !thumbnailCaptureIsCoolingDown(key) &&
                ![g_tabThumbnailRequests containsObject:tabKey]) {
                BOOL shouldCapture = !tabThumbnailSnapshot[tabKey] ||
                    (entry.isSelectedTab && backgroundCaptureWanted(tabKey, YES, lastCap, now));
                if (shouldCapture) {
                    [g_tabThumbnailRequests addObject:tabKey];
                    [wantedTabs addObject:entry];
                }
            }
        }
        if (!entry.isTab && entry.windowID != kCGNullWindowID &&
            !thumbnailCaptureIsCoolingDown(key) &&
            ![g_thumbnailRequests containsObject:key]) {
            if (backgroundCaptureWanted(key, thumbnailSnapshot[key] != nil,
                                        g_windowLastCaptured[key].doubleValue, now)) {
                [wantedIDs addObject:key];
            }
        }
    }
    if (!wantedIDs.count && !wantedTabs.count) return;
    if (retryAfter > NSDate.timeIntervalSinceReferenceDate) {
        for (RingEntry *entry in wantedTabs) [g_tabThumbnailRequests removeObject:tabThumbnailKey(entry)];
        return;
    }
    if (!g_chromeWindowLastCapture) g_chromeWindowLastCapture = [NSMutableDictionary dictionary];
    if (!g_chromeCaptureTabKeys) g_chromeCaptureTabKeys = [NSMutableDictionary dictionary];
    for (RingEntry *entry in entries) {
        if (entry.isTab && entry.isSelectedTab &&
            [entry.application.bundleIdentifier isEqualToString:@"com.google.Chrome"] &&
            [wantedChromeIDs containsObject:@(entry.windowID)]) {
            g_chromeCaptureTabKeys[@(entry.windowID)] = tabThumbnailKey(entry);
            if (!g_chromeCaptureURLs) g_chromeCaptureURLs = [NSMutableDictionary dictionary];
            g_chromeCaptureURLs[@(entry.windowID)] = normalizedTabURL(entry.tabURL);
        }
    }
    for (NSNumber *windowKey in wantedChromeIDs) {
        g_chromeWindowLastCapture[windowKey] = @(now);
    }
    [g_thumbnailRequests unionSet:wantedIDs];
    if (!CGPreflightScreenCaptureAccess()) {
        static _Atomic(bool) didRequestCaptureAccess = false;
        if (!atomic_exchange(&didRequestCaptureAccess, true)) {
            CGRequestScreenCaptureAccess();
            NSLog(@"Screen Recording access requested once for Touchpad Switcher. Grant it in System Settings, then restart the app.");
        }
        @synchronized ([NSMutableDictionary class]) {
            [g_thumbnailRequests minusSet:wantedIDs];
            for (RingEntry *entry in wantedTabs) {
                [g_tabThumbnailRequests removeObject:tabThumbnailKey(entry)];
            }
        }
        return;
    }
    [SCShareableContent getShareableContentExcludingDesktopWindows:YES onScreenWindowsOnly:YES
                                                completionHandler:^(SCShareableContent *content, NSError *error) {
        if (error || !content) {
            NSLog(@"ScreenCaptureKit could not list windows: %@", error.localizedDescription ?: @"no access");
            NSLog(@"Enable Screen Recording for the app that launches this test, then quit and restart it.");
            dispatch_async(dispatch_get_main_queue(), ^{
                @synchronized ([NSMutableDictionary class]) {
                g_shareableContentFailureCount++;
                NSTimeInterval delay = MIN(4.0, pow(2.0, MIN(g_shareableContentFailureCount - 1, 2)));
                g_shareableContentRetryAfter = NSDate.timeIntervalSinceReferenceDate + delay;
                [g_thumbnailRequests minusSet:wantedIDs];
                [g_chromeCaptureTabKeys removeObjectsForKeys:wantedChromeIDs.allObjects];
                for (NSNumber *windowKey in wantedIDs) recordThumbnailCaptureFailure(windowKey);
                for (RingEntry *entry in wantedTabs) {
                    recordThumbnailCaptureFailure(@(entry.windowID));
                    [g_tabThumbnailRequests removeObject:tabThumbnailKey(entry)];
                }
                }
            });
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            @synchronized ([NSMutableDictionary class]) {
                g_shareableContentFailureCount = 0;
                g_shareableContentRetryAfter = 0;
            }
        });
        NSMutableSet<NSNumber *> *foundIDs = [NSMutableSet set];
        for (SCWindow *window in content.windows) {
            if (!atomic_load(&g_settingThumbnails)) {
                @synchronized ([NSMutableDictionary class]) { [g_thumbnailRequests minusSet:wantedIDs]; }
                break;
            }
            NSNumber *windowKey = @(window.windowID);
            if (![wantedIDs containsObject:windowKey]) continue;
            [foundIDs addObject:windowKey];
            CGRect boundsBefore = CGRectNull;
            BOOL settled = windowIsSettled(window, &boundsBefore);
            SCStreamConfiguration *configuration = [SCStreamConfiguration new];
            configureThumbnailSize(configuration, window);
            configuration.showsCursor = NO;
            configuration.ignoreShadowsSingleWindow = YES;
            [SCScreenshotManager captureImageWithFilter:[[SCContentFilter alloc] initWithDesktopIndependentWindow:window]
                                       configuration:configuration
                                       completionHandler:^(CGImageRef capturedImage, NSError *captureError) {
                // A window that was animating keeps its previous picture and
                // is tried again after the short failure backoff.
                CGImageRef image = atomic_load(&g_settingThumbnails) && settled && boundsClose(boundsBefore, currentWindowBounds(window.windowID))
                    ? capturedImage : NULL;
                if (!image) {
                    if (captureError) NSLog(@"Could not capture window %u: %@", window.windowID, captureError.localizedDescription);
                    dispatch_async(dispatch_get_main_queue(), ^{
                    @synchronized ([NSMutableDictionary class]) {
                    recordThumbnailCaptureFailure(windowKey);
                    [g_thumbnailRequests removeObject:windowKey];
                    [g_chromeCaptureTabKeys removeObjectForKey:windowKey];
                    }
                    });
                    return;
                }
                NSData *thumbnail = encodedThumbnailFromCGImage(image);
                if (!thumbnail) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                    @synchronized ([NSMutableDictionary class]) {
                    recordThumbnailCaptureFailure(windowKey);
                    [g_thumbnailRequests removeObject:windowKey];
                    [g_chromeCaptureTabKeys removeObjectForKey:windowKey];
                    [g_chromeCaptureURLs removeObjectForKey:windowKey];
                    }
                    });
                    return;
                }
                dispatch_async(dispatch_get_main_queue(), ^{
                    @synchronized ([NSMutableDictionary class]) {
                    NSString *chromeTabKey = g_chromeCaptureTabKeys[windowKey];
                    NSString *capturedURL = g_chromeCaptureURLs[windowKey];
                    [g_chromeCaptureTabKeys removeObjectForKey:windowKey];
                    [g_chromeCaptureURLs removeObjectForKey:windowKey];
                    BOOL chromeTabStillSelected = NO;
                    BOOL chromeURLStillMatches = capturedURL == nil;
                    if (chromeTabKey.length) {
                        for (RingEntry *current in g_windowEntries) {
                            if (current.isSelectedTab && current.windowID == window.windowID &&
                                [tabThumbnailKey(current) isEqualToString:chromeTabKey]) {
                                chromeTabStillSelected = YES;
                                chromeURLStillMatches = [normalizedTabURL(current.tabURL) isEqualToString:capturedURL ?: @""];
                                break;
                            }
                        }
                    }
                    if (chromeTabKey.length && (!chromeTabStillSelected || !chromeURLStillMatches)) {
                        // A tab changed or navigated during the asynchronous screenshot.
                        [g_thumbnailRequests removeObject:windowKey];
                        g_chromeWindowLastCapture[windowKey] = @0;
                        return;
                    }
                    if (!atomic_load(&g_settingThumbnails)) { [g_thumbnailRequests removeObject:windowKey]; return; }
                    recordThumbnailCaptureSuccess(windowKey);
                    g_thumbnailCache[windowKey] = thumbnail;
                    if (!chromeTabKey.length) g_windowLastCaptured[windowKey] = @(NSProcessInfo.processInfo.systemUptime);
                    [g_thumbnailRequests removeObject:windowKey];
                    if (chromeTabKey.length) {
                        BOOL firstCaptureForTab = g_tabThumbnailCache[chromeTabKey] == nil;
                        g_tabThumbnailCache[chromeTabKey] = thumbnail;
                        g_tabLastCaptured[chromeTabKey] = @(NSProcessInfo.processInfo.systemUptime);
                        if (firstCaptureForTab) NSLog(@"[Chrome thumbnails] cached %@", chromeTabKey);
                    }
                    for (RingEntry *entry in g_windowEntries) {
                        BOOL isChromeTab = entry.isTab &&
                            [entry.application.bundleIdentifier isEqualToString:@"com.google.Chrome"];
                        BOOL chromeTabMatchesCapture = isChromeTab && chromeTabKey.length &&
                            [tabThumbnailKey(entry) isEqualToString:chromeTabKey];
                        if (entry.windowID == window.windowID && (!entry.isTab || chromeTabMatchesCapture)) {
                            applyThumbnailDataToEntry(entry, thumbnail);
                        }
                    }
                    if (g_ringView) {
                        g_ringView.entries = g_windowEntries;
                        [g_ringView setNeedsDisplay:YES];
                    }
                    }
                });
            }];
        }
        NSMutableSet<NSNumber *> *missingIDs = [wantedIDs mutableCopy];
        [missingIDs minusSet:foundIDs];
        if (missingIDs.count) dispatch_async(dispatch_get_main_queue(), ^{
            @synchronized ([NSMutableDictionary class]) {
            for (NSNumber *windowKey in missingIDs) recordThumbnailCaptureFailure(windowKey);
            [g_thumbnailRequests minusSet:missingIDs];
            [g_chromeCaptureTabKeys removeObjectsForKeys:wantedChromeIDs.allObjects];
            }
        });
        captureTabThumbnails(content.windows, wantedTabs);
    }];
    }
}

static void schedulePendingThumbnailCapture(NSArray<RingEntry *> *entries) {
    if (!atomic_load(&g_settingThumbnails) || atomic_load(&g_gestureActive)) return;
    if (!g_thumbnailPlanningQueue) {
        g_thumbnailPlanningQueue = dispatch_queue_create("touchpad.ring.thumbnail-planning", DISPATCH_QUEUE_SERIAL);
    }
    refreshThumbnailsNow(0, kThumbnailBackgroundOnly);
    NSArray<RingEntry *> *entrySnapshot = [entries copy];
    dispatch_async(g_thumbnailPlanningQueue, ^{
        if (!atomic_load(&g_settingThumbnails) || atomic_load(&g_gestureActive)) return;
        NSDictionary<NSNumber *, NSData *> *thumbnailSnapshot = nil;
        NSDictionary<NSString *, NSData *> *tabThumbnailSnapshot = nil;
        NSDictionary<NSString *, NSNumber *> *tabLastCapturedSnapshot = nil;
        NSTimeInterval retryAfter = 0;
        @synchronized ([NSMutableDictionary class]) {
            thumbnailSnapshot = [g_thumbnailCache copy];
            tabThumbnailSnapshot = [g_tabThumbnailCache copy];
            tabLastCapturedSnapshot = [g_tabLastCaptured copy];
            retryAfter = g_shareableContentRetryAfter;
        }
        if (!atomic_load(&g_gestureActive)) {
            capturePendingThumbnails(entrySnapshot, thumbnailSnapshot, tabThumbnailSnapshot,
                                     tabLastCapturedSnapshot, retryAfter);
        }
    });
}

static void pruneThumbnailCaches(NSArray<RingEntry *> *entries) {
    @synchronized ([NSMutableDictionary class]) {
    if (!g_windowLastSeen) g_windowLastSeen = [NSMutableDictionary dictionary];
    if (!g_tabLastSeen) g_tabLastSeen = [NSMutableDictionary dictionary];
    if (!g_windowPIDMap) g_windowPIDMap = [NSMutableDictionary dictionary];
    if (!g_tabPIDMap) g_tabPIDMap = [NSMutableDictionary dictionary];

    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    const NSTimeInterval kThumbnailGracePeriod = 3.0; // Reduced from 15.0s to 3.0s

    NSMutableSet<NSNumber *> *liveWindowIDs = [NSMutableSet set];
    NSMutableSet<NSString *> *liveTabKeys = [NSMutableSet set];
    for (RingEntry *entry in entries) {
        if (entry.windowID != kCGNullWindowID) {
            NSNumber *wKey = @(entry.windowID);
            [liveWindowIDs addObject:wKey];
            g_windowLastSeen[wKey] = @(now);
            if (entry.application) {
                g_windowPIDMap[wKey] = @(entry.application.processIdentifier);
            }
        }
        if (entry.isTab) {
            NSString *tKey = tabThumbnailKey(entry);
            [liveTabKeys addObject:tKey];
            g_tabLastSeen[tKey] = @(now);
            if (entry.application) {
                g_tabPIDMap[tKey] = @(entry.application.processIdentifier);
            }
        }
    }

    CFArrayRef onScreenWindows = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID);
    NSMutableSet<NSNumber *> *onScreenWindowIDs = [NSMutableSet set];
    if (onScreenWindows) {
        CFIndex count = CFArrayGetCount(onScreenWindows);
        for (CFIndex i = 0; i < count; i++) {
            NSDictionary *info = (__bridge NSDictionary *)CFArrayGetValueAtIndex(onScreenWindows, i);
            NSNumber *wid = info[(id)kCGWindowNumber];
            if (wid) [onScreenWindowIDs addObject:wid];
        }
        CFRelease(onScreenWindows);
    }

    if (g_thumbnailCache) {
        NSMutableArray<NSNumber *> *keysToRemove = [NSMutableArray array];
        for (NSNumber *key in g_thumbnailCache.allKeys) {
            if ([liveWindowIDs containsObject:key]) continue;

            NSNumber *pidNum = g_windowPIDMap[key];
            BOOL processTerminated = NO;
            if (pidNum) {
                NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pidNum.intValue];
                if (!app || app.isTerminated) processTerminated = YES;
            }

            BOOL windowClosed = ![onScreenWindowIDs containsObject:key];

            NSNumber *lastSeenNum = g_windowLastSeen[key];
            NSTimeInterval lastSeen = lastSeenNum ? lastSeenNum.doubleValue : 0;
            BOOL expired = (now - lastSeen) > kThumbnailGracePeriod;

            // Remove immediately if process terminated or window closed; else when grace period expired
            if (processTerminated || windowClosed || expired) {
                [keysToRemove addObject:key];
            }
        }
        for (NSNumber *key in keysToRemove) {
            [g_thumbnailCache removeObjectForKey:key];
            [g_windowLastCaptured removeObjectForKey:key];
            [g_thumbnailSettled removeObject:key];
            [g_windowLastSeen removeObjectForKey:key];
            [g_windowPIDMap removeObjectForKey:key];
        }
    }

    if (g_tabThumbnailCache) {
        NSMutableArray<NSString *> *keysToRemove = [NSMutableArray array];
        for (NSString *key in g_tabThumbnailCache.allKeys) {
            NSNumber *pidNum = g_tabPIDMap[key];
            BOOL processTerminated = NO;
            if (pidNum) {
                NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pidNum.intValue];
                processTerminated = !app || app.isTerminated;
            }
            if (processTerminated) {
                [keysToRemove addObject:key];
                continue;
            }
            if (![liveTabKeys containsObject:key]) {
                // Chrome AppleScript can miss a tab during a transient scan.
                // Keep its last image briefly so the next scan can restore it.
                BOOL isChromeTab = [key containsString:@":chrome:"];
                NSTimeInterval lastSeen = g_tabLastSeen[key].doubleValue;
                if (!isChromeTab || now - lastSeen > 1.5) [keysToRemove addObject:key];
                continue;
            }
        }
        for (NSString *key in keysToRemove) {
            [g_tabThumbnailCache removeObjectForKey:key];
            [g_tabCachedURL removeObjectForKey:key];
            [g_tabLastSeen removeObjectForKey:key];
            [g_tabPIDMap removeObjectForKey:key];
            [g_tabLastCaptured removeObjectForKey:key];
            [g_thumbnailSettled removeObject:key];
        }
    }

    if (g_thumbnailRequests) [g_thumbnailRequests intersectSet:liveWindowIDs];
    if (g_tabThumbnailRequests) [g_tabThumbnailRequests intersectSet:liveTabKeys];
    }
}

#pragma mark - Trackpad gestures

// Finger travel moves the pointer at one constant speed, like a plain cursor.
// Only the direction selects, so no acceleration is needed. dx and dy are in
// trackpad widths, so both axes move alike.
static void moveRingPointer(double dx, double dy, NSInteger count) {
    if (gridLayoutOn()) {
        // 3.5% of the trackpad width moves one card; up moves a row up.
        const double kCellsPerWidth = 1.0 / kGridTravelPerCell;
        // Clamp only at screen edges, including space around incomplete rows.
        double sx=atomic_load(&g_gridStepX), sy=atomic_load(&g_gridStepY);
        double ox=atomic_load(&g_gridOriginX), oy=atomic_load(&g_gridOriginY);
        g_gridX=MAX(-ox/sx, MIN((atomic_load(&g_gridScreenWidth)-ox)/sx,g_gridX+dx*kCellsPerWidth));
        g_gridY=MAX((oy-atomic_load(&g_gridScreenHeight))/sy, MIN(oy/sy,g_gridY-dy*kCellsPerWidth));
        g_pointerX += dx; g_pointerY += dy;
        return;
    }
    const double kGain = 1.0 / 0.08;   // about 8% of the trackpad width reaches the ring
    // Motion back toward the center counts triple, so changing your mind
    // (up, then down; left, then right) is a short move. Motion around the
    // ring keeps the normal speed, so picking a neighbor stays precise.
    const double kInwardBoost = 3.0;
    double length = hypot(g_pointerX, g_pointerY);
    if (length > kPointerDeadZone) {
        double unitX = g_pointerX / length, unitY = g_pointerY / length;
        double radial = dx * unitX + dy * unitY;
        if (radial < 0) {
            // Boosted up to the center; motion past it continues at normal speed.
            double inward = -radial;
            double toCenter = length / kGain;
            double boosted = inward * kInwardBoost <= toCenter
                ? inward * kInwardBoost
                : toCenter + (inward - toCenter / kInwardBoost);
            dx += (inward - boosted) * unitX;
            dy += (inward - boosted) * unitY;
        }
    }
    g_pointerX += dx * kGain;
    g_pointerY += dy * kGain;

    // Keep the pointer inside the ring; pushing further slides it around the
    // ring, which turns the selection to the neighboring card.
    CGFloat radiusX = 1.0, radiusY = 1.0;
    ringEllipseRadii((NSUInteger)MAX(count, 1), 1.0, &radiusX, &radiusY);
    double norm = hypot(g_pointerX / radiusX, g_pointerY / radiusY);
    if (norm > kPointerReach) {
        g_pointerX *= kPointerReach / norm;
        g_pointerY *= kPointerReach / norm;
    }
}

// Selection by direction, like the CS buy wheel: as soon as the pointer leaves
// the center circle, the card whose sector it points into is chosen. A small
// margin keeps the choice from flickering on the line between two sectors.
static NSInteger pointerSelection(NSInteger count, NSInteger currentIndex) {
    if (count<=0) return -1;
    if (gridLayoutOn()) {
        if (!atomic_load(&g_gridReady)) return currentIndex;
        return gridIndexAt(g_gridX, g_gridY, count);
    }
    CGFloat radiusX=1, radiusY=1;
    ringEllipseRadii((NSUInteger)count,1,&radiusX,&radiusY);
    // Ista elipsa kao pri ograničavanju kretanja: sve kartice su dostupne.
    double distance=hypot(g_pointerX/radiusX,g_pointerY/radiusY);
    if (distance<(currentIndex>=0 ? kPointerDeadZone : kPointerSelectZone)) return -1;
    double pointerAngle = atan2(g_pointerY, g_pointerX);
    NSInteger best = -1;
    double bestOffset = DBL_MAX, currentOffset = DBL_MAX;
    for (NSInteger i = 0; i < count; i++) {
        double offset = fabs(remainder(pointerAngle - cardScreenAngle(i, (NSUInteger)count), 2.0 * M_PI));
        if (i == currentIndex) currentOffset = offset;
        if (offset < bestOffset) { bestOffset = offset; best = i; }
    }
    double switchMargin = 0.18 * M_PI / (double)count;
    if (currentIndex >= 0 && currentIndex < count && currentOffset - bestOffset < switchMargin) return currentIndex;
    return best;
}

static NSInteger selectionForLift(void) {
    return g_selectedIndex;
}

// Četiri prsta poništavaju izbor, a vraćanje na tri odmah oslobađa novu gestu.
static BOOL suppressTouchFrameAfterFourFingers(int activeCount, BOOL *waitingForLift) {
    if (activeCount >= 4) *waitingForLift = YES;
    if (!*waitingForLift) return NO;
    // Tri prsta su nova gesta i posle slučajnog četvrtog kontakta.
    if (activeCount<=3) {
        *waitingForLift=NO;
        return NO;
    }
    return YES;
}

static _Atomic(bool) g_touchReopenBlocked=false;

// Trackpad ponekad javi četiri prsta odjednom, bez frejma sa tri. U režimu
// „4 prsta” to i dalje otvara meni, odmah sa prečicama.
static BOOL fourFingersStartGesture(int trigger, int previousCount, int activeCount,
                                    BOOL gestureActive, BOOL gestureEnding) {
    return trigger==ShortcutTriggerFourFingers && activeCount>=4 && previousCount<3 &&
           !gestureActive && !gestureEnding;
}

// Nova tri prsta počinju nov izbor i kada preostali prsti nisu podignuti.
static void beginTouchGesture(MTDeviceRef device, double x, double y) {
    if (atomic_load(&g_systemGestureConflicts)) return;
    atomic_store(&g_gestureActive, true);
    atomic_store(&g_gestureEnding, false);
    atomic_store(&g_fourFingerShortcutHeld, false);
    atomic_store(&g_fourFingerReleaseCandidateNanos, 0);
    hideSystemCursorForGesture();
    g_previousX = x;
    g_previousY = y;
    g_pointerX = 0.0;
    g_pointerY = 0.0;
    g_selectedIndex = -1;
    atomic_store(&g_gridReady, false);
    int surfaceWidth = 0, surfaceHeight = 0;
    if (device && MTDeviceGetSensorSurfaceDimensions(device, &surfaceWidth, &surfaceHeight) == 0 &&
        surfaceWidth > 0 && surfaceHeight > 0) {
        g_trackpadAspect = (double)surfaceHeight / (double)surfaceWidth;
    }
    CGEventRef cursorEvent = CGEventCreate(NULL);
    if (cursorEvent) {
        g_cursorAtGestureStart = CGEventGetLocation(cursorEvent);
        CFRelease(cursorEvent);
    }
    uint64_t generation = atomic_fetch_add(&g_gestureGeneration, 1) + 1;
    diagnosticEvent(@"gesture_start",@{@"source":@"trackpad",
        @"leftButton":@(CGEventSourceButtonState(kCGEventSourceStateHIDSystemState,kCGMouseButtonLeft))});
    NSLog(@"[touch] three-finger gesture started");
    startGestureMenu(generation);
}

// Ako se prsti vrate brzo, prvo dovrši prethodni izbor na glavnom redu.
static void reopenTouchGestureWhenReady(MTDeviceRef device, uint64_t generation) {
    if (generation!=atomic_load(&g_gestureGeneration) || atomic_load(&g_activeTouchCount)!=3 ||
        atomic_load(&g_mouseGestureActive) || atomic_load(&g_keyboardGestureActive) ||
        atomic_load(&g_touchReopenBlocked)) return;
    if (atomic_load(&g_gestureEnding)) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,10*NSEC_PER_MSEC),dispatch_get_main_queue(), ^{
            reopenTouchGestureWhenReady(device,generation);
        });
        return;
    }
    if (!atomic_load(&g_gestureActive)) beginTouchGesture(device,g_previousX,g_previousY);
}

static int ringTouchCallback(MTDeviceRef device, MTTouch *touches, int numTouches, double timestamp, int frame) {
    (void)frame;
    (void)timestamp;
    @autoreleasepool {
        static BOOL suppressUntilFourFingerLift = NO;
        static BOOL threeFingersLastFrame = NO;
        static RingDragTouchState dragState = {0, NO};
        int activeCount = 0, onPad = 0;
        double sumX = 0.0, sumY = 0.0;
        int32_t paths[32];
        BOOL counted[32];
        MTTouch *active[32];
        for (int i = 0; i < numTouches && onPad < 32; i++) {
            MTTouch *touch = &touches[i];
            if (touch->state == MTTouchStateTouching || touch->state == MTTouchStateMakeTouch) {
                active[onPad] = touch;
                paths[onPad++] = touch->pathIndex;
            }
        }
        // The finger holding the click for a file drag is not a gesture finger.
        BOOL leftButtonDown = CGEventSourceButtonState(kCGEventSourceStateHIDSystemState,
                                                       kCGMouseButtonLeft);
        uint32_t heldBefore = dragState.heldPaths;
        RingDragTouchFrame(&dragState, leftButtonDown, atomic_load(&g_gestureActive),
                           paths, onPad, counted);
        if (dragState.heldPaths != heldBefore)
            diagnosticEvent(@"drag_click_fingers",@{@"held":@(__builtin_popcount(dragState.heldPaths))});
        for (int i = 0; i < onPad; i++) {
            if (!counted[i]) continue;
            activeCount++;
            sumX += active[i]->normalizedVector.position.x;
            sumY += active[i]->normalizedVector.position.y;
        }
        int previousCount=atomic_exchange(&g_activeTouchCount,activeCount);
        if (previousCount!=activeCount) diagnosticEvent(@"touch_count",@{@"previous":@(previousCount),@"current":@(activeCount)});
        BOOL hadThreeFingers = threeFingersLastFrame;
        threeFingersLastFrame = activeCount == 3;
        BOOL touchCountChanged = previousCount != activeCount;

        // Do not hide the cursor or suppress macOS input while setup is blocked.
        // Preferences are polled on the main thread, never in this touch callback.
        if (atomic_load(&g_systemGestureConflicts)) {
            if (activeCount == 3 && !hadThreeFingers) {
                dispatch_async(dispatch_get_main_queue(), ^{ requestGestureConflictNotice(); });
            }
            return 0;
        }

        if (activeCount >= 3) {
            uint64_t nowNanos = (uint64_t)(NSProcessInfo.processInfo.systemUptime * 1000000000.0);
            atomic_store(&g_scrollSuppressionUntilNanos, nowNanos + 350000000ULL);
            atomic_store(&g_scrollSuppressionActive, true);
            // Zaustavi i preostale momentum frejmove prethodnog skrola.
            atomic_store(&g_suppressGestureMomentum,true);
        }

        BOOL gestureActive = atomic_load(&g_gestureActive);
        int shortcutTrigger=atomic_load(&g_settingShortcutTrigger);
        if (fourFingersStartGesture(shortcutTrigger, previousCount, activeCount, gestureActive,
                                    atomic_load(&g_gestureEnding)) &&
            !atomic_load(&g_mouseGestureActive) && !atomic_load(&g_keyboardGestureActive)) {
            suppressUntilFourFingerLift=NO;
            atomic_store(&g_touchReopenBlocked,false);
            beginTouchGesture(device,sumX/activeCount,sumY/activeCount);
            if (atomic_load(&g_gestureActive)) {
                atomic_store(&g_fourFingerShortcutHeld,true);
                diagnosticEvent(@"four_finger_start",@{@"previous":@(previousCount)});
                uint64_t generation=atomic_load(&g_gestureGeneration);
                revealRing(generation,@"shortcuts");
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (generation==atomic_load(&g_gestureGeneration) && atomic_load(&g_gestureActive))
                        applyShortcutSection();
                });
            }
            return 0;
        }
        BOOL fourOpensSection=!fourFingersCancelOpenMenu(shortcutTrigger) && gestureActive;
        if (!fourOpensSection) {
            BOOL suppressed = suppressTouchFrameAfterFourFingers(activeCount, &suppressUntilFourFingerLift);
            atomic_store(&g_touchReopenBlocked,suppressUntilFourFingerLift);
            if (activeCount >= 4) {
                if (previousCount<4) diagnosticEvent(@"four_finger_cancel",nil);
                if (gestureActive) {
                    // Invalidate any pending normal lift completion so it cannot
                    // activate the previously selected entry after a four-touch.
                    uint64_t generation = atomic_fetch_add(&g_gestureGeneration, 1) + 1;
                    atomic_store(&g_gestureEnding, true);
                    atomic_store(&g_gestureActive, false);
                    atomic_store(&g_fourFingerShortcutHeld, false);
                    atomic_store(&g_fourFingerReleaseCandidateNanos, 0);
                    dispatch_async(dispatch_get_main_queue(), ^{ finishGesture(generation, -1); });
                }
                return 0;
            }
            if (suppressed) return 0;
        } else if (activeCount >= 4) {
            atomic_store(&g_fourFingerReleaseCandidateNanos, 0);
            if (!atomic_exchange(&g_fourFingerShortcutHeld, true)) {
                diagnosticEvent(@"four_finger_shortcuts",nil);
                uint64_t generation=atomic_load(&g_gestureGeneration);
                revealRing(generation,@"shortcuts");
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (generation==atomic_load(&g_gestureGeneration) && atomic_load(&g_gestureActive))
                        applyShortcutSection();
                });
            }
        } else if (atomic_load(&g_fourFingerShortcutHeld) && activeCount==3) {
            // Kratka pauza: podizanje svih prstiju prolazi kroz tri, pa meni prečica ostaje.
            uint64_t nowNanos=(uint64_t)(NSProcessInfo.processInfo.systemUptime*1000000000.0);
            uint64_t candidate=atomic_load(&g_fourFingerReleaseCandidateNanos);
            if (candidate==0) atomic_store(&g_fourFingerReleaseCandidateNanos, nowNanos);
            else if (nowNanos-candidate>=70000000ULL) releaseFourFingerShortcutHold();
        } else if (activeCount<3 && atomic_load(&g_fourFingerShortcutHeld) &&
                   (atomic_load(&g_mouseGestureActive) || atomic_load(&g_keyboardGestureActive))) {
            // Miš i tastatura ne puštaju izbor skidanjem prstiju, ali četvrti prst više nije pritisnut.
            releaseFourFingerShortcutHold();
        } else {
            atomic_store(&g_fourFingerReleaseCandidateNanos, 0);
        }

        // Dodir trackpada ne završava meni otvoren mišem ili tastaturom.
        if (atomic_load(&g_mouseGestureActive) || atomic_load(&g_keyboardGestureActive)) return 0;

        if (activeCount==3 && atomic_load(&g_gestureEnding)) {
            g_previousX=sumX/3.0;
            g_previousY=sumY/3.0;
            if (!hadThreeFingers) {
                uint64_t generation=atomic_load(&g_gestureGeneration);
                dispatch_async(dispatch_get_main_queue(), ^{
                    reopenTouchGestureWhenReady(device,generation);
                });
            }
        } else if (!gestureActive && activeCount==3) {
            beginTouchGesture(device,sumX/3.0,sumY/3.0);
        } else if (gestureActive && !atomic_load(&g_gestureEnding)) {
            if (activeCount<3 && !atomic_load(&g_mouseGestureActive) &&
                !atomic_load(&g_keyboardGestureActive)) {
                uint64_t generation=atomic_load(&g_gestureGeneration);
                NSInteger selection=selectionWithQuickTap(selectionForLift());
                diagnosticEvent(@"touch_release",@{@"selection":@(selection)});
                atomic_store(&g_gestureEnding,true);
                dispatch_async(dispatch_get_main_queue(), ^{ finishGesture(generation,selection); });
                return 0;
            }

            if (activeCount >= 3) {
                double x = sumX / activeCount, y = sumY / activeCount;
                // Novi ili podignuti prst pomera centar dodira, a to nije pokret ka kartici.
                if (previousCount>=3 && !touchCountChanged) {
                    moveRingPointer(x - g_previousX, (y - g_previousY) * g_trackpadAspect,
                                    atomic_load(&g_windowEntryCount));
                    noteGestureMotion(x - g_previousX, (y - g_previousY) * g_trackpadAspect);
                }
                // After a finger is lifted and put back, its new spot is not motion.
                g_previousX = x;
                g_previousY = y;
                NSInteger selection = pointerSelection(atomic_load(&g_windowEntryCount), g_selectedIndex);
                if (selection != g_selectedIndex) {
                    g_selectedIndex = selection;
                    diagnosticEvent(@"selection",@{@"index":@(selection),@"x":@(g_pointerX),@"y":@(g_pointerY)});
                    fprintf(stderr, "[touch] selected entry %ld\n", (long)selection);
                }
                revealRingIfNeeded(selection);
                scheduleSelectionUpdate(atomic_load(&g_gestureGeneration), g_selectedIndex,
                                        selectionPointer());
            }
        }
    }
    return 0;
}

static void startMultitouchDevices(void) {
    if (g_devices) {
        for (CFIndex i = 0; i < CFArrayGetCount(g_devices); i++) {
            MTDeviceRef device = (MTDeviceRef)CFArrayGetValueAtIndex(g_devices, i);
            MTDeviceStop(device);
            MTUnregisterContactFrameCallback(device, ringTouchCallback);
        }
        CFRelease(g_devices);
        g_devices = NULL;
    }
    g_devices = MTDeviceCreateList();
    if (!g_devices || CFArrayGetCount(g_devices) == 0) {
        NSLog(@"[touch] No Multitouch devices found");
        return;
    }
    for (CFIndex i = 0; i < CFArrayGetCount(g_devices); i++) {
        MTDeviceRef device = (MTDeviceRef)CFArrayGetValueAtIndex(g_devices, i);
        MTRegisterContactFrameCallback(device, ringTouchCallback);
        MTDeviceStart(device, 0);
    }
    diagnosticEvent(@"trackpad_listeners",@{@"devices":@(CFArrayGetCount(g_devices))});
    NSLog(@"[touch] listening on %ld trackpad device(s)", (long)CFArrayGetCount(g_devices));
}

// Tema menja rok osvežavanja, a postojeće slike ostaju dok nove ne stignu.
static void invalidateThumbnailCaptureTimes(void) {
    @synchronized ([NSMutableDictionary class]) {
        [g_windowLastCaptured removeAllObjects];
        [g_tabLastCaptured removeAllObjects];
        [g_chromeWindowLastCapture removeAllObjects];
        [g_thumbnailSettled removeAllObjects];
    }
}

@interface TouchpadWakeObserver : NSObject
@end
#pragma mark - System notifications

@implementation TouchpadWakeObserver
- (void)didWake:(NSNotification *)notification {
    (void)notification;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSLog(@"[touch] wake: restarting trackpad listeners");
        startMultitouchDevices();
    });
}

// The app being left is still on screen for a moment, so its picture matches
// what the user last saw.
- (void)applicationDeactivated:(NSNotification *)notification {
    NSRunningApplication *app = notification.userInfo[NSWorkspaceApplicationKey];
    if (!app || app.processIdentifier == getpid() || atomic_load(&g_gestureActive)) return;
    // With Stage Manager the window being left starts flying into the strip
    // right now; the capture made when the ring opened covers it instead.
    if (stageManagerEnabled()) return;
    refreshThumbnailsNow(app.processIdentifier, 1.0);
}

- (void)applicationTerminated:(NSNotification *)notification {
    NSRunningApplication *app = notification.userInfo[NSWorkspaceApplicationKey];
    if (!app || atomic_load(&g_gestureActive)) return;
    pid_t pid = app.processIdentifier;
    NSIndexSet *remaining = [g_windowEntries indexesOfObjectsPassingTest:^BOOL(RingEntry *entry, NSUInteger index, BOOL *stop) {
        (void)index; (void)stop;
        return entry.application.processIdentifier != pid;
    }];
    if (remaining.count != g_windowEntries.count) {
        g_windowEntries = [g_windowEntries objectsAtIndexes:remaining];
        atomic_store(&g_windowEntryCount, (int)g_windowEntries.count);
        if (g_ringView) g_ringView.entries = g_windowEntries;
    }
    scanWindowsNow();
}

- (void)appearanceChanged:(NSNotification *)notification {
    (void)notification;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSLog(@"[thumbnails] light/dark change; recapturing visible windows");
        invalidateThumbnailCaptureTimes();
        if (atomic_load(&g_settingThumbnails)) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                refreshThumbnailsNow(0, 0);
                schedulePendingThumbnailCapture(g_windowEntries);
            });
        }
    });
}
@end

static TouchpadWakeObserver *g_wakeObserver;

// Full window scan (AX, AppleScript, CG) on the scan queue. Runs when a window
// event changes the window list, and every ten seconds as a fallback. Never during a gesture: the
// ring keeps the list it opened with.
void scanWindowsNow(void) {
    if (!g_windowScanQueue) return;
    uint64_t serial = atomic_fetch_add(&g_scanSerial, 1) + 1;
    dispatch_async(g_windowScanQueue, ^{
        if (atomic_load(&g_gestureActive) || serial != atomic_load(&g_scanSerial)) return;
        // Jedan sken već čita prozore. On na kraju vidi noviji serijski broj i
        // pokreće ovaj zahtev iznova, umesto da objavi zastareli spisak.
        if (atomic_exchange(&g_isScanning, true)) return;
        @autoreleasepool {
            __block NSArray<RingEntry *> *entries = collectOpenWindows();
            pruneThumbnailCaches(entries);
            populateThumbnailsFromCache(entries);
            entries = entriesWorthShowing(entries);
            noteChromeSelectionChanges(entries);
            dispatch_async(dispatch_get_main_queue(), ^{
                atomic_store(&g_isScanning, false);
                if (serial != atomic_load(&g_scanSerial) || atomic_load(&g_gestureActive)) {
                    if (!atomic_load(&g_gestureActive)) scanWindowsNow();
                    return;
                }
                RingEntry *settings=settingsEntryIfVisible();
                if (settings) entries=[entries arrayByAddingObject:settings];
                entries=entriesWithPersistentShortcuts(entries);
                static NSArray *lastLoggedCards;
                NSArray *cards=diagnosticCardList(entries);
                if (![cards isEqualToArray:lastLoggedCards]) {
                    lastLoggedCards=cards;
                    diagnosticEvent(@"cards_changed",@{@"cards":cards});
                }
                g_windowEntries = entries;
                atomic_store(&g_windowEntryCount, (int)entries.count);
                if (g_ringView) g_ringView.entries = entries;
                if (atomic_load(&g_settingShowSiteIcons)) {
                    for (RingEntry *entry in entries) if (entry.tabURL.length) (void)RingFaviconForURL(entry.tabURL);
                }
                if (atomic_load(&g_settingThumbnails)) schedulePendingThumbnailCapture(entries);
                if (atomic_load(&g_settingThumbnails)) scheduleChromeBackgroundPrefetch(entries);
            });
        }
    });
}

// A closed window or app should leave the ring at once, not after the next
// fallback scan. The visible windows and their titles are cheap to read, so
// they are compared after every window event; closing a Chrome tab changes its
// window's title. Any change starts a full scan.
// A window resized by the user (or a window manager app) gets a new picture
// once its size has stopped changing; until then the old one stays.
static const NSTimeInterval kResizeSettleDelay = 0.7;

static void recaptureResizedWindow(NSNumber *windowKey, NSSize size) {
    @synchronized ([NSMutableDictionary class]) {
        [g_windowLastCaptured removeObjectForKey:windowKey];
        [g_thumbnailSettled removeObject:windowKey];
        g_chromeWindowLastCapture[windowKey] = @0;
        // A smaller window is no longer treated as shrunk by Stage Manager.
        if (g_windowFullSize) g_windowFullSize[windowKey] = [NSValue valueWithSize:size];
        for (RingEntry *entry in g_windowEntries) {
            if (!entry.isTab || entry.windowID != windowKey.unsignedIntValue) continue;
            NSString *tabKey = tabThumbnailKey(entry);
            [g_tabLastCaptured removeObjectForKey:tabKey];
            [g_thumbnailSettled removeObject:tabKey];
        }
    }
}

// Window changes come as Accessibility events (ring_window_events.m); this
// timer is only a slow fallback for apps that report nothing.
static dispatch_source_t g_windowChangeTimer;
static dispatch_queue_t g_windowChangeQueue;
static const NSTimeInterval kWindowChangeFallbackInterval = 5.0;

static void checkWindowChangesSoon(NSTimeInterval delay);

static void checkWindowChanges(void) {
    static NSString *s_lastSignature;
    static NSMutableDictionary<NSNumber *, NSValue *> *s_lastSizes;
    static NSMutableDictionary<NSNumber *, NSNumber *> *s_resizedAt;
    if (atomic_load(&g_gestureActive)) return;
    @autoreleasepool {
        CFArrayRef windows = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements,
                                                        kCGNullWindowID);
        if (!windows) return;
        NSMutableString *signature = [NSMutableString string];
        NSMutableDictionary<NSNumber *, NSValue *> *sizes = [NSMutableDictionary dictionary];
        BOOL stageManager = stageManagerEnabled();
        for (NSDictionary *info in (__bridge NSArray *)windows) {
            if ([info[(id)kCGWindowLayer] intValue] != 0) continue;
            [signature appendFormat:@"%@|%@\n", info[(id)kCGWindowNumber], info[(id)kCGWindowName] ?: @""];
            NSDictionary *bounds = info[(id)kCGWindowBounds];
            NSNumber *wid = info[(id)kCGWindowNumber];
            if (!wid || ![bounds isKindOfClass:[NSDictionary class]]) continue;
            NSSize size = NSMakeSize(round([bounds[@"Width"] doubleValue]), round([bounds[@"Height"] doubleValue]));
            // Stage Manager strip previews are not real resizes.
            if (stageManager && (size.width < 320 || size.height < 320)) continue;
            sizes[wid] = [NSValue valueWithSize:size];
        }
        CFRelease(windows);
        if (s_lastSignature && ![signature isEqualToString:s_lastSignature]) {
            scanWindowsNow();
            // A new window or page gets its second picture once it has loaded.
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((kThumbnailSettleDelay + 0.5) * NSEC_PER_SEC)),
                           g_windowChangeQueue, ^{ scanWindowsNow(); });
        }
        s_lastSignature = signature;

        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        if (!s_resizedAt) s_resizedAt = [NSMutableDictionary dictionary];
        for (NSNumber *wid in sizes) {
            NSValue *previous = s_lastSizes[wid];
            if (previous && !NSEqualSizes(previous.sizeValue, sizes[wid].sizeValue)) s_resizedAt[wid] = @(now);
        }
        NSMutableArray<NSNumber *> *settled = [NSMutableArray array];
        for (NSNumber *wid in s_resizedAt.allKeys) {
            if (!sizes[wid]) { [s_resizedAt removeObjectForKey:wid]; continue; }
            if (now - s_resizedAt[wid].doubleValue < kResizeSettleDelay) continue;
            [s_resizedAt removeObjectForKey:wid];
            [settled addObject:wid];
        }
        s_lastSizes = sizes;
        if (settled.count && atomic_load(&g_settingThumbnails)) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (atomic_load(&g_gestureActive)) return;
                for (NSNumber *wid in settled) recaptureResizedWindow(wid, sizes[wid].sizeValue);
                refreshThumbnailsNow(0, kThumbnailBackgroundOnly);
            });
        }
    }
    // A resize still in progress is looked at again once it may have ended.
    static BOOL s_settleCheckPending;
    if (s_resizedAt.count && !s_settleCheckPending) {
        s_settleCheckPending = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kResizeSettleDelay * NSEC_PER_SEC)),
                       g_windowChangeQueue, ^{
            s_settleCheckPending = NO;
            checkWindowChanges();
        });
    }
}

static void checkWindowChangesSoon(NSTimeInterval delay) {
    if (!g_windowChangeQueue) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), g_windowChangeQueue, ^{
        checkWindowChanges();
    });
}

static void startWindowChangeWatch(void) {
    g_windowChangeQueue = dispatch_queue_create("touchpad.ring.window-watch", DISPATCH_QUEUE_SERIAL);
    g_windowChangeTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, g_windowChangeQueue);
    dispatch_source_set_timer(g_windowChangeTimer,
                              dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kWindowChangeFallbackInterval * NSEC_PER_SEC)),
                              (uint64_t)(kWindowChangeFallbackInterval * NSEC_PER_SEC), NSEC_PER_SEC);
    dispatch_source_set_event_handler(g_windowChangeTimer, ^{ checkWindowChanges(); });
    dispatch_resume(g_windowChangeTimer);
}

#pragma mark - System gesture conflicts

static void cancelGestureForSystemConflict(void) {
    if (!atomic_load(&g_gestureActive) && !atomic_load(&g_gestureEnding)) return;
    // Invalidate pending lifts so a blocked gesture cannot activate a card.
    uint64_t generation = atomic_fetch_add(&g_gestureGeneration, 1) + 1;
    atomic_store(&g_gestureActive, false);
    atomic_store(&g_mouseGestureActive, false);
    atomic_store(&g_keyboardGestureActive, false);
    atomic_store(&g_logiSwipeGestureActive, false);
    atomic_store(&g_fourFingerShortcutHeld, false);
    atomic_store(&g_scrollSuppressionActive, false);
    atomic_store(&g_scrollSuppressionUntilNanos, 0);
    atomic_store(&g_suppressGestureMomentum, false);
    finishGesture(generation, -1);
}

void refreshSystemGestureConflicts(void) {
    NSUInteger conflicts = g_systemGestureConflictReader();
    NSUInteger previous = atomic_exchange(&g_systemGestureConflicts, conflicts);
    if (conflicts) cancelGestureForSystemConflict();
    if (conflicts == previous) return;
    diagnosticEvent(@"system_gesture_conflicts", @{@"conflicts":@(conflicts), @"blocked":@(conflicts != 0)});
    [g_settingsMenu updateGestureConflictNotice];
    if (conflicts && !previous) requestGestureConflictNotice();
}

static void requestGestureConflictNotice(void) {
    static NSTimeInterval lastNotice = -10;
    if (!threeFingerSystemGesturesOn() || g_settingsMenu.gestureConflictWindow.isVisible) return;
    // Let the user adjust System Settings without the warning stealing focus.
    if ([NSWorkspace.sharedWorkspace.frontmostApplication.bundleIdentifier isEqualToString:@"com.apple.systempreferences"]) return;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (now - lastNotice < 3) return;
    lastNotice = now;
    [g_settingsMenu presentGestureConflict:nil];
}

static void startSystemGestureWatch(void) {
    refreshSystemGestureConflicts();
    NSTimer *timer = [NSTimer timerWithTimeInterval:3 repeats:YES block:^(NSTimer *timer) {
        refreshSystemGestureConflicts();
    }];
    timer.tolerance = 1;
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
}

static void handleSignal(int signalNumber) {
    (void)signalNumber;
    printf("\nStopping Touchpad Ring Test...\n");
    showSystemCursorAfterGesture();
    if (g_scanTimer) {
        dispatch_source_cancel(g_scanTimer);
        g_scanTimer = NULL;
    }
    if (g_devices) {
        for (CFIndex i = 0; i < CFArrayGetCount(g_devices); i++) {
            MTDeviceRef device = (MTDeviceRef)CFArrayGetValueAtIndex(g_devices, i);
            MTDeviceStop(device);
            MTUnregisterContactFrameCallback(device, ringTouchCallback);
        }
    }
    exit(0);
}


#pragma mark - Startup

static void relaunchUpdatedApplicationWhenIdle(void) {
    if (atomic_load(&g_gestureActive) || atomic_load(&g_ringOverlayVisible) ||
        atomic_load(&g_mouseButtonLearning) || atomic_load(&g_activeTouchCount)>=3) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,250*NSEC_PER_MSEC),dispatch_get_main_queue(), ^{
            relaunchUpdatedApplicationWhenIdle();
        });
        return;
    }
    NSWorkspaceOpenConfiguration *configuration=[NSWorkspaceOpenConfiguration configuration];
    configuration.createsNewApplicationInstance=YES;
    [NSWorkspace.sharedWorkspace openApplicationAtURL:[NSURL fileURLWithPath:@"/Applications/Touchpad Switcher.app"]
        configuration:configuration completionHandler:^(NSRunningApplication *app,NSError *error) {
            if (!app) NSLog(@"[update] Could not start the installed version: %@",error.localizedDescription);
        }];
}

void relaunchApplication(void) {
    relaunchUpdatedApplicationWhenIdle();
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (!claimSingleInstance()) return 1;
        startDiagnosticLoggingAt(diagnosticDirectory(),4*1024*1024);
        diagnosticEvent(@"app_start",@{@"version":[NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"dev",
            @"build":@(__DATE__ " " __TIME__), @"executable":NSBundle.mainBundle.executablePath ?: @"",
            @"replacedInstance":@(g_replacedRunningInstance)});
        for (int i = 1; i < argc; i++) {
            (void)argv[i];
        }
        [NSApplication sharedApplication];
        NSString *iconPath=[NSBundle.mainBundle pathForResource:@"AppIcon" ofType:@"icns"];
        if (iconPath) NSApp.applicationIconImage=[[NSImage alloc] initWithContentsOfFile:iconPath];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        loadSettings();
        g_settingsMenu = [SettingsMenu new];
        NSApp.delegate = g_settingsMenu;
        startSystemGestureWatch();
        [NSAppleEventManager.sharedAppleEventManager setEventHandler:g_settingsMenu
            andSelector:@selector(handleReopenEvent:withReplyEvent:)
            forEventClass:kCoreEventClass andEventID:kAEReopenApplication];
        [NSAppleEventManager.sharedAppleEventManager setEventHandler:g_settingsMenu
            andSelector:@selector(handleReopenEvent:withReplyEvent:)
            forEventClass:kCoreEventClass andEventID:kAEOpenApplication];
        RingFaviconsSetLoadedHandler(^{
            if (g_ringView && atomic_load(&g_ringOverlayVisible)) [g_ringView setNeedsDisplay:YES];
        });
        signal(SIGINT, handleSignal);
        signal(SIGTERM, handleSignal);
        BOOL accessibilityTrusted = AXIsProcessTrusted();
        BOOL listenAccess = CGPreflightListenEventAccess();
        diagnosticEvent(@"permissions",@{@"accessibility":@(accessibilityTrusted),@"inputMonitoring":@(listenAccess),
            @"screenRecording":@(atomic_load(&g_settingThumbnails) && CGPreflightScreenCaptureAccess())});
        // Without Accessibility Terminal and Finder tabs are lost; offer the
        // setting a few seconds after start, at most once a day.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            offerAccessibilityPermission(^BOOL {
                return atomic_load(&g_gestureActive) || atomic_load(&g_ringOverlayVisible);
            }, ^{
                diagnosticEvent(@"accessibility_notice",nil);
            });
        });
        // Run the input filter on its own loop so a slow AppKit/AX scan cannot
        // let a scroll event slip through before the selector is drawn.
        if (startScrollEventTap()) {
            diagnosticEvent(@"input_filter",@{@"enabled":@YES});
            NSLog(@"[input] Dedicated session scroll filter active; Accessibility=%d; Input Monitoring=%d",
                  accessibilityTrusted, listenAccess);
            printf("Scroll and mouse input are suppressed while the selector is open.\n");
        } else {
            diagnosticEvent(@"input_filter",@{@"enabled":@NO});
            fprintf(stderr,
                    "[input] Could not create scroll-filter event tap (Accessibility=%s, Input Monitoring=%s).\n",
                    accessibilityTrusted ? "granted" : "missing",
                    listenAccess ? "granted" : "missing");
            // The full-screen ring panel also consumes scrolling and mouse
            // input during a gesture. Avoid a recurring permission dialog.
            NSLog(@"[input] Using ring-panel input shield; session tap unavailable");
        }
        fflush(stdout);
        g_thumbnailCache = [NSMutableDictionary dictionary];
        g_tabThumbnailCache = [NSMutableDictionary dictionary];
        g_chromeWindowLastCapture = [NSMutableDictionary dictionary];
        g_chromeCaptureTabKeys = [NSMutableDictionary dictionary];
        g_lastSelectedChromeTabKeys = [NSMutableDictionary dictionary];
        g_chromeForceCaptureKeys = [NSMutableSet set];
        g_thumbnailRequests = [NSMutableSet set];
        g_tabThumbnailRequests = [NSMutableSet set];
        g_tabLastCaptured = [NSMutableDictionary dictionary];
        g_windowLastCaptured = [NSMutableDictionary dictionary];
        g_tabCachedURL = [NSMutableDictionary dictionary];
        g_chromeCaptureURLs = [NSMutableDictionary dictionary];
        g_windowActivationQueue = dispatch_queue_create("touchpad.ring.window-activation", DISPATCH_QUEUE_SERIAL);
        g_liveCaptureQueue = dispatch_queue_create("touchpad.ring.live-capture", DISPATCH_QUEUE_SERIAL);
        g_windowEntries = collectOpenWindows();
        populateThumbnailsFromCache(g_windowEntries);
        g_windowEntries = entriesWithPersistentShortcuts(entriesWorthShowing(g_windowEntries));
        atomic_store(&g_windowEntryCount, (int)g_windowEntries.count);
        if (atomic_load(&g_settingThumbnails)) schedulePendingThumbnailCapture(g_windowEntries);
        if (atomic_load(&g_settingThumbnails)) scheduleChromeBackgroundPrefetch(g_windowEntries);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (ensureChromeAutomation(YES) && !atomic_load(&g_gestureActive)) {
                NSArray<RingEntry *> *entries = collectOpenWindows();
                populateThumbnailsFromCache(entries);
                entries = entriesWithPersistentShortcuts(entriesWorthShowing(entries));
                g_windowEntries = entries;
                atomic_store(&g_windowEntryCount, (int)entries.count);
                if (g_ringView) g_ringView.entries = entries;
                if (atomic_load(&g_settingThumbnails)) schedulePendingThumbnailCapture(entries);
                if (atomic_load(&g_settingThumbnails)) scheduleChromeBackgroundPrefetch(entries);
                printf("Chrome Automation granted. Entries: %d\n", atomic_load(&g_windowEntryCount));
                fflush(stdout);
            }
        });
        printf("Touchpad Switcher: %d entries.\n", atomic_load(&g_windowEntryCount));
        for (RingEntry *entry in g_windowEntries) {
            NSString *desc = entry.folderPath.length ? entry.folderPath : (entry.tabTitle.length ? entry.tabTitle : entry.windowTitle);
            printf("  %s — %s\n", entry.application.localizedName.UTF8String ?: "Application",
                   desc.UTF8String ?: "Untitled");
        }
        printf("Place three fingers and move toward a direction to select. Lift to activate the selected window.\n");
        printf("Press Ctrl-C to stop. Three-finger drag should be disabled for a clean test.\n");
        fflush(stdout);
        // Build the hidden panel at startup so the first three-finger gesture
        // does not pay for creating its window and layer tree.
        ensurePanel(NSScreen.mainScreen);
        // Prime ScreenCaptureKit before the first gesture; the first content
        // inventory is much slower than later requests on this Mac.
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            if (!atomic_load(&g_settingThumbnails) || !CGPreflightScreenCaptureAccess()) return;
            [SCShareableContent getShareableContentExcludingDesktopWindows:NO onScreenWindowsOnly:YES
                completionHandler:^(SCShareableContent *content, NSError *error) {
                    (void)content;
                    (void)error;
                }];
        });
        startMultitouchDevices();
        if (!g_devices || CFArrayGetCount(g_devices) == 0) {
            fprintf(stderr, "[ERROR] No Multitouch devices found.\n");
            return 1;
        }
        g_wakeObserver = [TouchpadWakeObserver new];
        NSNotificationCenter *workspaceCenter = NSWorkspace.sharedWorkspace.notificationCenter;
        [workspaceCenter addObserver:g_wakeObserver
                            selector:@selector(didWake:)
                                name:NSWorkspaceDidWakeNotification
                              object:nil];
        [workspaceCenter addObserver:g_wakeObserver
                            selector:@selector(didWake:)
                                name:NSWorkspaceScreensDidWakeNotification
                              object:nil];
        [workspaceCenter addObserver:g_wakeObserver
                            selector:@selector(applicationTerminated:)
                                name:NSWorkspaceDidTerminateApplicationNotification
                              object:nil];
        [workspaceCenter addObserver:g_wakeObserver
                            selector:@selector(applicationDeactivated:)
                                name:NSWorkspaceDidDeactivateApplicationNotification
                              object:nil];
        [[NSDistributedNotificationCenter defaultCenter] addObserver:g_wakeObserver
                                                            selector:@selector(appearanceChanged:)
                                                                name:@"AppleInterfaceThemeChangedNotification"
                                                              object:nil];
        if (CFPreferencesGetAppBooleanValue(CFSTR("TestHooks"), kSettingsID, NULL)) {
            [[NSDistributedNotificationCenter defaultCenter]
                addObserverForName:@"com.milev.touchpad-switcher.test-pick" object:nil
                             queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                NSString *title = note.userInfo[@"title"];
                if (![title isKindOfClass:NSString.class] || !title.length) return;
                double hold = [note.userInfo[@"hold"] doubleValue];
                runTestPick(title, hold > 0 ? hold : 0.4);
            }];
            [[NSDistributedNotificationCenter defaultCenter]
                addObserverForName:@"com.milev.touchpad-switcher.test-record" object:nil
                             queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                NSString *path = note.userInfo[@"path"];
                if (![path isKindOfClass:NSString.class] || !path.length) return;
                double seconds = [note.userInfo[@"seconds"] doubleValue];
                RingTestRecordScreen(path, seconds > 0 ? MIN(seconds, 10) : 3, ^(NSString *status) {
                    diagnosticEvent(@"test_record", @{@"status":status ?: @""});
                });
            }];
        }
        g_windowScanQueue = dispatch_queue_create("touchpad.ring.window-scan", DISPATCH_QUEUE_SERIAL);
        g_scanTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, g_windowScanQueue);
        dispatch_source_set_timer(g_scanTimer,
                                  dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                                  (uint64_t)(10 * NSEC_PER_SEC),
                                  (uint64_t)(2 * NSEC_PER_SEC));
        dispatch_source_set_event_handler(g_scanTimer, ^{ scanWindowsNow(); });
        startWindowChangeWatch();
        RingRecentAppsStart();
        // Window events replace frequent polling; the timers above are fallbacks.
        RingWindowEventsStart(^(RingWindowChange changes) {
            if (atomic_load(&g_gestureActive)) return;
            // Any app destroys elements all the time; waiting before the first
            // frame is worth it only when the destroyed element was Chrome's.
            if (changes & RingWindowChangeChromeClosed) startChromeTabConfirm(YES);
            else if (changes & RingWindowChangeStructure) startChromeTabConfirm(NO);
            if (changes & RingWindowChangeStructure) dropClosedWindowsFromCache();
            if (changes & (RingWindowChangeStructure | RingWindowChangeFrame)) checkWindowChangesSoon(0);
        });
        dispatch_resume(g_scanTimer);
        RingStartAutomaticUpdates(^{ relaunchUpdatedApplicationWhenIdle(); });
        [NSApp run];
    }
    return 0;
}
