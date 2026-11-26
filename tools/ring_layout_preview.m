// Pregled koristi stvarni RingView i isti proračun rasporeda kao aplikacija.
#define main ring_application_main
#include "../touchpad_ring_test.m"
static void verifyGridLayout(void);
#undef main
#include <assert.h>

@interface PreviewRingView : RingView
@property BOOL showGuides;
@property(copy) void (^selectionChanged)(NSInteger);
@end
@implementation PreviewRingView
- (void)mouseDown:(NSEvent *)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    NSInteger hit = -1;
    for (NSUInteger i = 0; i < self.cardLayers.count; i++) {
        NSRect rect = [self cardRectForIndex:i];
        CALayer *layer = self.cardLayers[i];
        CGFloat scale = layer.transform.m11;
        NSRect area = NSMakeRect(layer.position.x - NSWidth(rect) * scale / 2,
                                 layer.position.y - NSHeight(rect) * scale / 2,
                                 NSWidth(rect) * scale, NSHeight(rect) * scale);
        if (NSPointInRect(point, area)) hit = i;
    }
    self.selectedIndex = hit;
    if (self.selectionChanged) self.selectionChanged(hit);
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    if (!self.showGuides || self.selectedIndex >= 0) return;
    [[NSColor colorWithCalibratedRed:0.5 green:0.85 blue:1 alpha:0.4] setStroke];
    NSBezierPath *circle=[NSBezierPath bezierPath];
    for (NSUInteger i=0;i<self.entries.count;i++) {
        NSRect rect=[self cardRectForIndex:i];
        NSPoint center=NSMakePoint(NSMidX(rect),NSMidY(rect));
        if (!i) [circle moveToPoint:center]; else [circle lineToPoint:center];
    }
    [circle closePath];
    CGFloat dash[]={3,5};
    [circle setLineDash:dash count:2 phase:0];
    [circle stroke];
    for (NSUInteger i = 0; i < self.entries.count; i++) {
        CGFloat angle=rawItemAngle(i,self.entries.count)-M_PI/self.entries.count;
        CGFloat step = fabs(remainder(cardScreenAngle(i,self.entries.count) -
            cardScreenAngle((i+1)%self.entries.count,self.entries.count),2*M_PI));
        NSString *label=[NSString stringWithFormat:@"%.1f°",step*180/M_PI];
        NSDictionary *style=@{NSFontAttributeName:[NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightMedium],
                              NSForegroundColorAttributeName:NSColor.whiteColor};
        NSSize labelSize=[label sizeWithAttributes:style];
        CGFloat radius=self.ringRadius*0.76;
        [label drawAtPoint:NSMakePoint(self.anchorPoint.x+cos(angle)*radius-labelSize.width/2,
                                      self.anchorPoint.y+sin(angle)*self.ringRadiusY*0.76-labelSize.height/2) withAttributes:style];
    }
}
@end

@interface LayoutPreview : NSObject <NSWindowDelegate>
@property NSWindow *window;
@property PreviewRingView *ring;
@property NSSegmentedControl *countControl;
@property NSSegmentedControl *shapeControl;
@property NSSlider *selection;
@property NSTextField *selectionLabel;
@property NSButton *guides;
@property NSImage *reference;
- (void)rebuild:(NSUInteger)count;
@end
@implementation LayoutPreview
- (void)rebuild:(NSUInteger)count {
    NSMutableArray *entries = [NSMutableArray array];
    // Isečci iz korisnikovog prikaza služe samo kao uzorci u lokalnom pregledu.
    const NSRect crops[5] = {{747,8,504,304},{1262,371,419,251},{1065,880,420,251},
                             {510,880,420,251},{315,371,419,251}};
    const NSString *bundles[] = {@"com.aionui.app",@"com.apple.finder",@"com.google.Chrome",@"com.google.Chrome",@"net.whatsapp.WhatsApp"};
    const NSString *titles[] = {@"AionUi", @"Finder", @"Budžet", @"Statistika", @"WhatsApp"};
    NSImage *reference = self.reference;
    for (NSUInteger i = 0; i < count; i++) {
        RingEntry *entry = [RingEntry new];
        entry.application = NSRunningApplication.currentApplication;
        entry.windowTitle = (NSString *)titles[i % 5];
        NSURL *appURL=[NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:(NSString *)bundles[i%5]];
        entry.icon = appURL ? [NSWorkspace.sharedWorkspace iconForFile:appURL.path] : [NSImage imageNamed:NSImageNameFolder];
        NSRect crop = crops[i % 5];
        CGFloat sourceScale = reference ? reference.size.width / 1996.0 : 1;
        crop = NSMakeRect(crop.origin.x * sourceScale, crop.origin.y * sourceScale,
                          crop.size.width * sourceScale, crop.size.height * sourceScale);
        crop.origin.y = reference.size.height - NSMaxY(crop);
        NSString *title = entry.windowTitle;
        NSInteger mode = self.shapeControl.selectedSegment;
        const NSSize mixedSizes[] = {{640,384},{384,640},{800,240},{480,480},{320,800}};
        NSSize imageSize = mode == 1 ? NSMakeSize(384,640) : (mode == 2 ? mixedSizes[i % 5] : NSMakeSize(640,384));
        entry.thumbnail = [NSImage imageWithSize:imageSize flipped:NO drawingHandler:^BOOL(NSRect rect) {
            if (reference && mode == 0) {
                [reference drawInRect:rect fromRect:crop operation:NSCompositingOperationSourceOver fraction:1];
            } else {
                [[NSColor colorWithCalibratedHue:(CGFloat)(i % 12)/12 saturation:0.35 brightness:0.35 alpha:1] setFill];
                NSRectFill(rect);
                [[NSColor colorWithCalibratedWhite:1 alpha:0.12] setFill];
                for (int row=0; row<5; row++) NSRectFill(NSMakeRect(28,NSHeight(rect)-105-row*42,MAX(20,NSWidth(rect)-56),20));
                [title drawAtPoint:NSMakePoint(28,NSHeight(rect)-60) withAttributes:@{NSFontAttributeName:[NSFont systemFontOfSize:32],NSForegroundColorAttributeName:NSColor.whiteColor}];
            }
            return YES;
        }];
        [entries addObject:entry];
    }
    self.ring.selectedIndex = -1;
    [self.ring resetSelectionVisuals];
    self.ring.entries = entries;
    self.selection.maxValue = count;
    self.selection.doubleValue = 0;
    [self resizeStage];
    [self choose:self.selection];
}
- (void)resizeStage {
    NSSize size = self.window.contentView.bounds.size;
    self.ring.frame = NSMakeRect(0,0,size.width,MAX(200,size.height-88));
    [self.ring prepareCardLayout];
    [self.ring updateCardLayersAnimated:NO refreshContents:YES];
    [self.ring updateHubAnimated:NO];
    [self.ring setNeedsDisplay:YES];
}
- (void)windowDidResize:(NSNotification *)notification { [self resizeStage]; }
- (void)countChanged:(NSSegmentedControl *)control {
    const NSUInteger counts[] = {3,4,5,6,7,8,12};
    [self rebuild:counts[control.selectedSegment]];
}
- (void)shapeChanged:(NSSegmentedControl *)control {
    [self rebuild:self.ring.entries.count];
}
- (void)choose:(NSSlider *)slider {
    NSInteger selected = lround(slider.doubleValue)-1;
    self.ring.selectedIndex = selected;
    self.selectionLabel.stringValue = selected < 0 ? @"Bez izbora" : [NSString stringWithFormat:@"Izbor: %ld",selected+1];
    [self.ring setNeedsDisplay:YES];
}
- (void)toggleGuides:(NSButton *)button {
    self.ring.showGuides = button.state == NSControlStateValueOn;
    [self.ring setNeedsDisplay:YES];
}
- (void)ratioChanged:(NSSegmentedControl *)control {
    const CGFloat ratios[] = {1.6,16.0/9.0,4.0/3.0};
    CGFloat width = NSWidth(self.window.contentView.bounds);
    [self.window setContentSize:NSMakeSize(width,width/ratios[control.selectedSegment]+88)];
}
- (void)windowWillClose:(NSNotification *)notification { [NSApp terminate:nil]; }
@end

static void renderPreview(PreviewRingView *view, NSString *path) {
    [view display];
    [view updateCardLayersAnimated:NO refreshContents:YES];
    [view updateHubAnimated:NO];
    NSUInteger width = NSWidth(view.bounds), height = NSHeight(view.bounds);
    NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:width pixelsHigh:height
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    CGContextRef context = [NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap].CGContext;
    CGContextSetRGBFillColor(context,0.055,0.06,0.07,1);
    CGContextFillRect(context,CGRectMake(0,0,width,height));
    if (gridLayoutOn()) [view.glowView.layer renderInContext:context];
    [view.layer renderInContext:context];
    [[bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
    printf("%lu proporcionalnih kartica, elipsa %.0f × %.0f. Slika: %s\n",
           (unsigned long)view.entries.count,view.ringRadius*2,view.ringRadiusY*2,path.UTF8String);
}

// Provera stvarnih slojeva, razmaka i izbora na više formata ekrana.
static void verifyPreview(LayoutPreview *preview) {
    BOOL savedThumbnails = atomic_load(&g_settingThumbnails);
    atomic_store(&g_settingThumbnails, false);
    RingEntry *disabledEntry = [RingEntry new];
    disabledEntry.windowID = 1;
    g_thumbnailCache = [NSMutableDictionary dictionaryWithObject:[NSData dataWithBytes:"x" length:1] forKey:@1];
    populateThumbnailsFromCache(@[disabledEntry]);
    applyThumbnailDataToEntry(disabledEntry, g_thumbnailCache[@1]);
    assert(!disabledEntry.thumbnailData && !resolvedThumbnail(disabledEntry));
    assert(captureWindowImage(nil) == NULL);
    captureMagnifiedBackdrop(nil, 0, 0);
    schedulePendingThumbnailCapture(@[disabledEntry]);
    assert(!g_thumbnailPlanningQueue);
    disabledEntry.thumbnailData = g_thumbnailCache[@1];
    NSArray *savedWindowEntries = g_windowEntries;
    g_windowEntries = @[disabledEntry];
    thumbnailsSettingChanged();
    assert(!g_thumbnailCache.count && !disabledEntry.thumbnailData);
    g_windowEntries = savedWindowEntries;
    for (NSUInteger count=1; count<=10; count++) {
        NSMutableArray *entries = [NSMutableArray array];
        for (NSUInteger i=0; i<count; i++) [entries addObject:[RingEntry new]];
        CGFloat radiusX, radiusY;
        NSSize screen = NSMakeSize(1440,900);
        NSArray *rects = adaptiveCardLayout(entries, screen, &radiusX, &radiusY);
        assert(radiusX <= 300 && radiusX == radiusY);
        CGFloat largeX, largeY;
        adaptiveCardLayout(entries, NSMakeSize(2560,1440), &largeX, &largeY);
        assert(largeX == radiusX); // Veliki ekran ne udaljava ikonice od centra.
        for (NSUInteger i=0; i<count; i++) {
            NSRect a = [rects[i] rectValue];
            NSPoint center = NSMakePoint(NSMidX(a)-screen.width/2, NSMidY(a)-screen.height/2);
            NSSize scaled = NSMakeSize(a.size.width*kSelectedCardScale,a.size.height*kSelectedCardScale);
            assert(rectangleGap(center,scaled,NSZeroPoint,NSMakeSize(kHubRadius*2,kHubRadius*2))>=29.99);
            for (NSUInteger j=0; j<i; j++) {
                NSRect b = [rects[j] rectValue];
                NSPoint other = NSMakePoint(NSMidX(b)-screen.width/2,NSMidY(b)-screen.height/2);
                assert(zoomReservedPairGap(center,scaled,other,scaled)>=23.99);
            }
        }
    }
    atomic_store(&g_settingThumbnails, savedThumbnails);
    printf("Isključene sličice: bez učitavanja i snimanja; 1 do 10 ikonica imaju kompaktan prsten bez sudara.\n");
    assert(sameChromeCapturePage(@"101",@"https://youtube.com/watch?v=abcdefghijk",@"101",@"https://youtube.com/watch?v=abcdefghijk&t=20"));
    assert(!sameChromeCapturePage(@"101",@"https://google.com",@"102",@"https://youtube.com/watch?v=abcdefghijk"));
    assert(!sameChromeCapturePage(@"101",@"https://google.com",@"101",@"https://youtube.com/watch?v=abcdefghijk"));
    assert(!sameChromeCapturePage(@"101",@"https://youtube.com/watch?v=abcdefghijk",@"101",@"https://youtube.com/watch?v=lmnopqrstuv"));
    assert(!sameChromeCapturePage(nil,nil,@"101",@"https://google.com"));
    NSData *savedPicture=[@"sačuvan snimak" dataUsingEncoding:NSUTF8StringEncoding];
    g_thumbnailCache=[NSMutableDictionary dictionaryWithObject:savedPicture forKey:@1];
    g_tabThumbnailCache=[NSMutableDictionary dictionaryWithObject:savedPicture forKey:@"tab"];
    g_windowLastCaptured=[NSMutableDictionary dictionaryWithObject:@1 forKey:@1];
    g_tabLastCaptured=[NSMutableDictionary dictionaryWithObject:@1 forKey:@"tab"];
    g_chromeWindowLastCapture=[NSMutableDictionary dictionaryWithObject:@1 forKey:@1];
    invalidateThumbnailCaptureTimes();
    assert([g_thumbnailCache[@1] isEqualToData:savedPicture]);
    assert([g_tabThumbnailCache[@"tab"] isEqualToData:savedPicture]);
    assert(!g_windowLastCaptured.count && !g_tabLastCaptured.count && !g_chromeWindowLastCapture.count);
    printf("Chrome: promene taba i stranice odbacuju snimak; promena teme čuva postojeće slike.\n");
    RingEntry *duplicateA=[RingEntry new],*duplicateB=[RingEntry new];
    duplicateA.chromeWindowID=duplicateB.chromeWindowID=@"100";
    duplicateA.chromeTabID=@"200"; duplicateB.chromeTabID=@"201";
    duplicateA.tabURL=duplicateB.tabURL=@"https://example.com/ista-stranica";
    duplicateA.tabTitle=duplicateB.tabTitle=@"Isti naslov";
    duplicateA.isTab=duplicateB.isTab=YES;
    assert(![tabThumbnailKey(duplicateA) isEqualToString:tabThumbnailKey(duplicateB)]);
    NSSet *survivors=[NSSet setWithObject:@"100:201"];
    assert(chromeTabMembership(duplicateA,survivors)==0);
    assert(chromeTabMembership(duplicateB,survivors)==1);
    assert(chromeTabMembership(duplicateB,nil)==-1);
    RingEntry *repeated=[RingEntry new];
    repeated.chromeWindowID=duplicateB.chromeWindowID;
    repeated.chromeTabID=duplicateB.chromeTabID;
    repeated.tabIndex=99;
    RingEntry *shortcut=[RingEntry new]; shortcut.isShortcut=YES;
    NSArray *inventory=@[duplicateA,duplicateB,repeated,shortcut];
    NSArray *unknown=reconcileChromeEntries(inventory,nil);
    assert(unknown.count==3 && unknown[0]==duplicateA && unknown[1]==duplicateB);
    NSArray *fresh=reconcileChromeEntries(inventory,survivors);
    assert(fresh.count==2 && fresh[0]==duplicateB && fresh[1]==shortcut);
    assert(reconcileChromeEntries(inventory,[NSSet set]).count==1);
    assert(reconcileChromeEntries(fresh,survivors)==fresh);

    // Odgovor starog upita stiže posle skena sa novim Chrome prozorom.
    RingEntry *newChromeTab=[RingEntry new];
    newChromeTab.chromeWindowID=@"101"; newChromeTab.chromeTabID=@"202";
    newChromeTab.isTab=YES;
    NSArray *savedChromeEntries=g_windowEntries;
    NSArray *savedChromeStandard=g_standardRingEntries;
    g_standardRingEntries=nil;
    g_windowEntries=@[duplicateA,duplicateB,newChromeTab,shortcut];
    applyLiveChromeTabs(survivors,@[duplicateA,duplicateB]);
    assert(g_windowEntries.count==3 && g_windowEntries[0]==duplicateB && g_windowEntries[1]==newChromeTab);
    // Ni prazan raniji spisak ne sme da sakrije novootvoreni Chrome.
    applyLiveChromeTabs([NSSet set],@[duplicateB]);
    assert(g_windowEntries.count==2 && g_windowEntries[0]==newChromeTab);
    assert(entriesWithoutClosedChromeTabs(@[newChromeTab]).count==1);
    g_confirmedClosedChromeTabs=nil;
    g_confirmedChromeAt=0;
    g_windowEntries=savedChromeEntries;
    g_standardRingEntries=savedChromeStandard;
    atomic_store(&g_windowEntryCount,(int)savedChromeEntries.count);
    printf("Stari Chrome spisak uklanja potvrđeno zatvorene tabove, a čuva nove tabove i prozore.\n");

    printf("Isti link i naslov: zatvoreni tab se uklanja, drugi ostaje prema svom ID-u.\n");
    g_pointerX=0.20; g_pointerY=0;
    assert(pointerSelection(5,0)==-1);
    g_pointerX=0.24;
    assert(pointerSelection(5,-1)==-1);
    g_pointerX=0.31;
    assert(pointerSelection(5,-1)>=0);
    unsigned savedMask=atomic_load(&g_shortcutMask);
    atomic_store(&g_shortcutMask,7);
    NSArray *shortcuts=shortcutSectionEntries();
    assert(shortcuts.count==3);
    for (RingEntry *entry in shortcuts) assert(entry.isShortcut && entry.folderPath.length && entry.icon);
    RingView *savedRing=g_ringView;
    NSArray *savedEntries=g_windowEntries;
    NSArray *savedStandard=g_standardRingEntries;
    int savedCount=atomic_load(&g_windowEntryCount);
    BOOL savedMode=g_shortcutSectionMode;
    g_ringView=preview.ring;
    g_standardRingEntries=preview.ring.entries;
    NSArray *normal=g_standardRingEntries;
    g_shortcutSectionMode=NO;
    setShortcutSectionMode(YES);
    assert(g_shortcutSectionMode && g_windowEntries.count==3 && atomic_load(&g_windowEntryCount)==3);
    setShortcutSectionMode(NO);
    assert(!g_shortcutSectionMode && g_windowEntries==normal && preview.ring.entries==normal);
    g_ringView=savedRing; g_windowEntries=savedEntries;
    g_standardRingEntries=savedStandard; g_shortcutSectionMode=savedMode;
    atomic_store(&g_windowEntryCount,savedCount);
    atomic_store(&g_shortcutMask,0);
    assert(shortcutSectionEntries().count==0);
    unsigned savedPersistent=atomic_load(&g_persistentShortcutMask);
    atomic_store(&g_persistentShortcutMask,7);
    NSArray *withFolders=entriesWithPersistentShortcuts(normal);
    assert(withFolders.count==normal.count+3);
    assert(entriesWithPersistentShortcuts(withFolders).count==withFolders.count);
    atomic_store(&g_persistentShortcutMask,0);
    assert(entriesWithPersistentShortcuts(withFolders).count==normal.count);
    NSMutableArray *manyCards=[NSMutableArray array];
    for (int i=0;i<37;i++) [manyCards addObject:[RingEntry new]];
    NSMutableSet *seenPages=[NSMutableSet set];
    for (NSUInteger page=0;page<4;page++) {
        NSArray *cards=ringEntriesOnPage(manyCards,page);
        assert(cards.count<=10 && cards.count>0);
        for (RingEntry *entry in cards) { assert(![seenPages containsObject:entry]); [seenPages addObject:entry]; }
    }
    assert(seenPages.count==37);
    assert(ringEntriesOnPage(@[],0).count==0);
    assert(ringEntriesOnPage(manyCards,99).count==7);
    assert(ringEntriesOnPage([manyCards subarrayWithRange:NSMakeRange(0,10)],0).count==10);
    assert(!atomic_load(&g_hiddenTabLoaderRunning));
    loadHiddenChromeTabs(123);
    assert(!atomic_load(&g_hiddenTabLoaderRunning));
    printf("37 kartica: četiri stranice, bez duplikata i gubitka; skriveni tabovi se ne aktiviraju.\n");
    NSArray *appsAndSettings=shortcutEntriesForMask(32|64);
    RingEntry *settingsShortcut=appsAndSettings.lastObject;
    assert(settingsShortcut.isSettings && settingsShortcut.isShortcut);
    NSURL *chromeApp=[NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:@"com.google.Chrome"];
    assert(shortcutEntriesForMask(kShortcutAllMask).count==(chromeApp ? 5 : 3)+appsAndSettings.count);
    if (appsAndSettings.count==2) assert([[appsAndSettings[0] folderPath] hasSuffix:@".app"]);
    NSArray *newTabs=shortcutEntriesForMask(24);
    NSURL *chromeURL=[NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:@"com.google.Chrome"];
    assert(newTabs.count==(chromeURL ? 2 : 0));
    if (chromeURL) {
        RingEntry *chrome=newTabs[0], *youtube=newTabs[1];
        assert(chrome.opensNewChromeTab && youtube.opensNewChromeTab);
        assert([youtube.tabURL isEqualToString:@"https://www.youtube.com/"] && youtube.icon);
        assert([newChromeTabScript(chrome) containsString:@"chrome://newtab/"]);
        assert([newChromeTabScript(youtube) containsString:@"https://www.youtube.com/"]);
        atomic_store(&g_persistentShortcutMask,24);
        NSArray *permanent=entriesWithPersistentShortcuts(normal);
        assert(permanent.count==normal.count+2);
        assert(entriesWithPersistentShortcuts(permanent).count==permanent.count);
        g_ringView=preview.ring;
        g_standardRingEntries=permanent;
        g_shortcutSectionMode=NO;
        atomic_store(&g_shortcutMask,7);
        setShortcutSectionMode(YES);
        assert(g_windowEntries.count==3);
        setShortcutSectionMode(NO);
        assert(g_windowEntries==permanent && g_windowEntries.count==normal.count+2);
        g_ringView=savedRing; g_windowEntries=savedEntries;
        g_standardRingEntries=savedStandard; g_shortcutSectionMode=savedMode;
        atomic_store(&g_windowEntryCount,savedCount);
    }
    atomic_store(&g_persistentShortcutMask,savedPersistent);
    atomic_store(&g_shortcutMask,savedMask);
    printf("Prečice: bez duplikata, uklanjanje, novi Chrome/YouTube tab i povratak na prozore prolaze.\n");
    printf("Poništavanje: šira zona sa histerezom. Prečice poštuju izabrane opcije.\n");
    MTTouch contacts[4]={0};
    for (int i=0;i<4;i++) {
        contacts[i].state=MTTouchStateTouching;
        contacts[i].normalizedVector.position.x=0.4;
        contacts[i].normalizedVector.position.y=0.6;
    }
    CGEventRef scroll=CGEventCreateScrollWheelEvent(NULL,kCGScrollEventUnitPixel,1,12);
    CGEventRef motion=CGEventCreateMouseEvent(NULL,kCGEventMouseMoved,CGPointZero,kCGMouseButtonLeft);
    for (int repeat=0;repeat<20;repeat++) for (int fingers=2;fingers>=0;fingers--) {
        // Skrol sa dva prsta prolazi pre otvaranja menija.
        atomic_store(&g_gestureActive,false);
        atomic_store(&g_gestureEnding,false);
        atomic_store(&g_ringOverlayVisible,false);
        atomic_store(&g_scrollSuppressionActive,false);
        atomic_store(&g_suppressGestureMomentum,false);
        CGEventSetIntegerValueField(scroll,kCGScrollWheelEventMomentumPhase,kCGMomentumScrollPhaseNone);
        assert(filterScrollDuringRing(NULL,kCGEventScrollWheel,scroll,NULL)==scroll);
        ringTouchCallback(NULL,contacts,3,0,0);
        assert(atomic_load(&g_gestureActive) && !atomic_load(&g_gestureEnding));
        uint64_t generation=atomic_load(&g_gestureGeneration);
        ringTouchCallback(NULL,contacts,3,0,0);
        assert(atomic_load(&g_gestureGeneration)==generation); // Isti dodir ne otvara novi meni.
        assert(filterScrollDuringRing(NULL,kCGEventScrollWheel,scroll,NULL)==NULL);
        assert(filterScrollDuringRing(NULL,kCGEventMouseMoved,motion,NULL)==NULL);
        g_selectedIndex=2;
        ringTouchCallback(NULL,contacts,fingers,0,0);
        assert(atomic_load(&g_gestureEnding) && selectionForLift()==2);
        ringTouchCallback(NULL,contacts,3,0,0);
        assert(atomic_load(&g_gestureEnding)); // Brz povratak čeka završetak prethodnog izbora.
        assert(atomic_load(&g_gestureGeneration)==generation);
        // Simulacija završenog izbora, bez aktiviranja stvarnih aplikacija u testu.
        atomic_store(&g_gestureActive,false);
        atomic_store(&g_gestureEnding,false);
        if (repeat%2==0) reopenTouchGestureWhenReady(NULL,generation);
        else ringTouchCallback(NULL,contacts,3,0,0);
        assert(atomic_load(&g_gestureActive) && !atomic_load(&g_gestureEnding));
        assert(atomic_load(&g_gestureGeneration)==generation+1);
        assert(g_selectedIndex==-1 && g_pointerX==0 && g_pointerY==0);
        assert(fabs(g_previousX-0.4)<0.001 && fabs(g_previousY-0.6)<0.001);
        // Stari zahtevi više ne smeju promeniti novu gestu.
        reopenTouchGestureWhenReady(NULL,generation);
        assert(atomic_load(&g_gestureGeneration)==generation+1);
        assert(filterScrollDuringRing(NULL,kCGEventScrollWheel,scroll,NULL)==NULL);
        atomic_fetch_add(&g_gestureGeneration,1); // Otkaži UI i aktivaciju zakazane iz testa.
        atomic_store(&g_gestureActive,false);
        atomic_store(&g_gestureEnding,false);
        ringTouchCallback(NULL,NULL,0,0,0);
        // Focus and clicks must pass immediately after lift, while the short
        // scroll guard is still active. This repeats for every gesture.
        assert(atomic_load(&g_scrollSuppressionActive));
        assert(filterScrollDuringRing(NULL,kCGEventMouseMoved,motion,NULL)==motion);
        CGEventRef click=CGEventCreateMouseEvent(NULL,kCGEventLeftMouseDown,CGPointZero,kCGMouseButtonLeft);
        assert(filterScrollDuringRing(NULL,kCGEventLeftMouseDown,click,NULL)==click);
        CFRelease(click);
        assert(filterScrollDuringRing(NULL,kCGEventScrollWheel,scroll,NULL)==NULL);
        // Inercija starog skrola ostaje blokirana i posle isteka kratke zaštite.
        atomic_store(&g_scrollSuppressionUntilNanos,0);
        CGEventSetIntegerValueField(scroll,kCGScrollWheelEventMomentumPhase,kCGMomentumScrollPhaseContinue);
        assert(filterScrollDuringRing(NULL,kCGEventScrollWheel,scroll,NULL)==NULL);
        CGEventSetIntegerValueField(scroll,kCGScrollWheelEventMomentumPhase,kCGMomentumScrollPhaseEnd);
        assert(filterScrollDuringRing(NULL,kCGEventScrollWheel,scroll,NULL)==NULL);
        CGEventSetIntegerValueField(scroll,kCGScrollWheelEventMomentumPhase,kCGMomentumScrollPhaseNone);
        assert(filterScrollDuringRing(NULL,kCGEventScrollWheel,scroll,NULL)==scroll);
        assert(filterScrollDuringRing(NULL,kCGEventMouseMoved,motion,NULL)==motion);
        showSystemCursorAfterGesture();
    }
    // Zakašnjeni zahtev otpada ako su prsti već ponovo podignuti.
    uint64_t idleGeneration=atomic_load(&g_gestureGeneration);
    atomic_store(&g_activeTouchCount,2);
    reopenTouchGestureWhenReady(NULL,idleGeneration);
    assert(!atomic_load(&g_gestureActive));
    ringTouchCallback(NULL,contacts,4,0,0);
    ringTouchCallback(NULL,contacts,3,0,0);
    reopenTouchGestureWhenReady(NULL,idleGeneration);
    assert(atomic_load(&g_gestureActive));
    ringTouchCallback(NULL,NULL,0,0,0);
    atomic_store(&g_gestureActive,false);
    atomic_store(&g_gestureEnding,false);
    ringTouchCallback(NULL,contacts,3,0,0);
    assert(atomic_load(&g_gestureActive));
    atomic_fetch_add(&g_gestureGeneration,1);
    atomic_store(&g_gestureActive,false);
    atomic_store(&g_gestureEnding,false);
    ringTouchCallback(NULL,NULL,0,0,0);
    showSystemCursorAfterGesture();
    CFRelease(scroll); CFRelease(motion);
    printf("20 ponavljanja: 3 -> 2/1/0 -> 3, brz povratak, stari zahtevi i blokiranje skrola prolaze.\n");
    // Jedan prazan frejm mora osloboditi novu gestu, bez daljih callbackova.
    BOOL waiting = NO;
    assert(suppressTouchFrameAfterFourFingers(4, &waiting) && waiting);
    assert(!suppressTouchFrameAfterFourFingers(3, &waiting) && !waiting);
    assert(!suppressTouchFrameAfterFourFingers(1, &waiting) && !waiting);
    assert(!suppressTouchFrameAfterFourFingers(0, &waiting) && !waiting);
    assert(!suppressTouchFrameAfterFourFingers(3, &waiting));
    for (int repeat = 0; repeat < 20; repeat++) {
        assert(suppressTouchFrameAfterFourFingers(5, &waiting));
        assert(!suppressTouchFrameAfterFourFingers(0, &waiting) && !waiting);
        assert(!suppressTouchFrameAfterFourFingers(3, &waiting));
    }
    printf("Četiri prsta: oporavak nakon jednog praznog frejma i 20 ponavljanja prolaze.\n");
    assert(!shortcutSectionWanted(ShortcutTriggerNone, YES));
    assert(shortcutSectionWanted(ShortcutTriggerFourFingers, YES));
    assert(!shortcutSectionWanted(ShortcutTriggerFourFingers, NO));
    assert(fourFingersCancelOpenMenu(ShortcutTriggerNone));
    assert(!fourFingersCancelOpenMenu(ShortcutTriggerFourFingers));
    assert(fourFingersStartGesture(ShortcutTriggerFourFingers, 1, 4, NO, NO));
    assert(fourFingersStartGesture(ShortcutTriggerFourFingers, 0, 5, NO, NO));
    assert(!fourFingersStartGesture(ShortcutTriggerFourFingers, 3, 4, NO, NO));
    assert(!fourFingersStartGesture(ShortcutTriggerFourFingers, 1, 4, YES, NO));
    assert(!fourFingersStartGesture(ShortcutTriggerFourFingers, 1, 4, NO, YES));
    assert(!fourFingersStartGesture(ShortcutTriggerNone, 1, 4, NO, NO));
    int savedTrigger=atomic_load(&g_settingShortcutTrigger);
    atomic_store(&g_settingShortcutTrigger, ShortcutTriggerFourFingers);
    atomic_store(&g_gestureActive, false);
    atomic_store(&g_gestureEnding, false);
    atomic_store(&g_fourFingerShortcutHeld, false);
    atomic_store(&g_fourFingerReleaseCandidateNanos, 0);
    ringTouchCallback(NULL, contacts, 3, 0, 0);
    assert(atomic_load(&g_gestureActive) && !atomic_load(&g_fourFingerShortcutHeld));
    uint64_t shortcutGeneration=atomic_load(&g_gestureGeneration);
    ringTouchCallback(NULL, contacts, 4, 0, 0);
    assert(atomic_load(&g_gestureActive) && !atomic_load(&g_gestureEnding));
    assert(atomic_load(&g_gestureGeneration)==shortcutGeneration);
    assert(atomic_load(&g_fourFingerShortcutHeld));
    ringTouchCallback(NULL, contacts, 3, 0, 0);
    assert(atomic_load(&g_fourFingerShortcutHeld) && atomic_load(&g_gestureActive));
    atomic_store(&g_settingShortcutTrigger, ShortcutTriggerNone);
    ringTouchCallback(NULL, contacts, 4, 0, 0);
    assert(!atomic_load(&g_gestureActive) && !atomic_load(&g_fourFingerShortcutHeld));
    atomic_fetch_add(&g_gestureGeneration, 1);
    atomic_store(&g_gestureEnding, false);
    atomic_store(&g_fourFingerReleaseCandidateNanos, 0);
    ringTouchCallback(NULL, NULL, 0, 0, 0);
    showSystemCursorAfterGesture();
    atomic_store(&g_settingShortcutTrigger, savedTrigger);
    printf("Poseban meni: četiri prsta ili isključeno; četvrti prst ne gasi gestu kad otvara meni.\n");
    preview.shapeControl.selectedSegment=0;
    [preview rebuild:5];
    RingEntry *arriving=preview.ring.entries.lastObject;
    NSImage *arrivingPicture=arriving.thumbnail;
    arriving.thumbnail=nil;
    [preview.ring updateCardLayersAnimated:NO refreshContents:YES];
    CGFloat iconWidth=NSWidth([preview.ring cardRectForIndex:4]);
    arriving.thumbnail=arrivingPicture;
    [preview.ring updateCardLayersAnimated:NO refreshContents:YES];
    assert(NSWidth([preview.ring cardRectForIndex:4])>iconWidth*1.5);
    printf("Novi thumbnail odmah dobija punu veličinu bez ponovnog otvaranja menija.\n");
    // Poređenje sa sredinom ekrana pre zajedničkog pomeranja grupe.
    for (NSInteger shape=0;shape<3;shape++) {
        preview.shapeControl.selectedSegment=shape;
        [preview rebuild:5];
        NSSize screen=preview.ring.bounds.size;
        CGFloat rx,ry;
        NSArray *rects=adaptiveCardLayout(preview.ring.entries,screen,&rx,&ry);
        NSRect group=NSZeroRect;
        for (NSUInteger i=0;i<rects.count;i++) {
            NSRect rect=visibleCardRect(preview.ring.entries[i],[rects[i] rectValue]);
            group=i ? NSUnionRect(group,rect) : rect;
        }
        NSPoint origin=NSMakePoint(screen.width/2,screen.height/2);
        NSPoint hub=balancedHubPoint(preview.ring.entries,rects,screen);
        NSPoint middle=NSMakePoint(NSMidX(group),NSMidY(group));
        BOOL centered=hypot(hub.x-middle.x,hub.y-middle.y)<0.5;
        // X je u sredini kartica, osim kad bi tamo bio preblizu nekoj kartici.
        assert(centered || hubClearance(rects,middle)<MIN(28.0,hubClearance(rects,origin)));
        assert(hubClearance(rects,hub)+0.001>=MIN(28.0,hubClearance(rects,origin)));
        printf("Sredina, oblik %ld: X %s.\n",(long)shape,centered ? "u sredini kartica" : "pomeren zbog blizine kartice");
    }
    const NSSize sizes[] = {{800,600},{1100,688},{1440,900},{1600,900},{1996,1248}};
    const NSUInteger counts[] = {1,2,3,4,5,6,7,8,9,10,12,16};
    for (NSUInteger sizeIndex=0;sizeIndex<5;sizeIndex++) {
        NSSize size=sizes[sizeIndex];
        [preview.window setContentSize:NSMakeSize(size.width,size.height+88)];
        for (NSInteger shape=0;shape<3;shape++) {
        preview.shapeControl.selectedSegment=shape;
        for (NSUInteger countIndex=0;countIndex<sizeof(counts)/sizeof(counts[0]);countIndex++) {
            NSUInteger count=counts[countIndex];
            [preview rebuild:count];
            // Bez snimka prostor pripada samo ikonici i nazivu.
            preview.ring.entries.lastObject.thumbnail=nil;
            preview.ring.layoutEntries=nil;
            [preview.ring updateCardLayersAnimated:NO refreshContents:YES];
            NSRect visibleBounds=visibleLayoutBounds(preview.ring.entries,preview.ring.layoutRects,preview.ring.anchorPoint);
            NSPoint remaining=centeredLayoutOffset(preview.ring.entries,preview.ring.layoutRects,preview.ring.anchorPoint,size);
            assert(fabs(remaining.x)<0.001 && fabs(remaining.y)<0.001);
            // Pet horizontalnih kartica mora imati jednake spoljne margine.
            if (shape==0 && count==5) {
                assert(fabs(NSMidX(visibleBounds)-size.width/2)<0.001);
                assert(fabs(NSMidY(visibleBounds)-size.height/2)<0.001);
            }
            for (NSUInteger i=0;i<count;i++) {
                NSRect rect=[preview.ring cardRectForIndex:i];
                assert(NSWidth(rect)>0 && NSHeight(rect)>0);
                NSImage *thumbnail=resolvedThumbnail(preview.ring.entries[i]);
                if (thumbnail) {
                    CGFloat aspect=(NSHeight(rect)-cardFooterHeight(NSWidth(rect)))/NSWidth(rect);
                    assert(fabs(aspect-thumbnail.size.height/thumbnail.size.width)<0.001);
                }
                CGFloat angle=atan2(NSMidY(rect)-preview.ring.anchorPoint.y,NSMidX(rect)-preview.ring.anchorPoint.x);
                assert(fabs(remainder(angle-cardScreenAngle(i,count),2*M_PI))<0.001);
                if (count>2) {
                    CGFloat step=fmod(cardScreenAngle(i,count)-cardScreenAngle((i+1)%count,count)+2*M_PI,2*M_PI);
                    if (!(step>0 && step<M_PI)) fprintf(stderr,"Raspored: %ld, broj: %lu, kartica: %lu, korak: %.3f\n",(long)shape,(unsigned long)count,(unsigned long)i,step);
                    assert(step>0 && step<M_PI);
                }
            }
            for (NSInteger selected=0;selected<(NSInteger)count;selected++) {
                preview.ring.selectedIndex=selected;
                assert([preview.ring.hubLayer animationForKey:@"pop"] != nil);
                CGFloat angle=cardScreenAngle(selected,count);
                // Stvarno kretanje i ograničavanje elipsom, uključujući uske rasporede.
                g_pointerX=g_pointerY=0;
                moveRingPointer(cos(angle)*0.2,sin(angle)*0.2,count);
                assert(pointerSelection(count,-1)==selected);
                NSRect visible[16];
                for (NSUInteger i=0;i<count;i++) {
                    NSRect rect=[preview.ring cardRectForIndex:i];
                    CALayer *layer=preview.ring.cardLayers[i];
                    CGFloat scale=i==(NSUInteger)selected?kSelectedCardScale:1;
                    visible[i]=NSMakeRect(layer.position.x-NSWidth(rect)*scale/2,
                                          layer.position.y-NSHeight(rect)*scale/2,
                                          NSWidth(rect)*scale,NSHeight(rect)*scale);
                    assert(NSMinX(visible[i])>=0 && NSMaxX(visible[i])<=size.width);
                    assert(NSMinY(visible[i])>=0 && NSMaxY(visible[i])<=size.height);
                    assert(fabs(layer.transform.m11-scale)<0.001);
                    assert(!NSIntersectsRect(visible[i],NSMakeRect(preview.ring.anchorPoint.x-kHubRadius,
                        preview.ring.anchorPoint.y-kHubRadius,kHubRadius*2,kHubRadius*2)));
                }
                for (NSUInteger i=0;i<count;i++) for (NSUInteger j=i+1;j<count;j++)
                    assert(!NSIntersectsRect(visible[i],visible[j]));
            }
            preview.ring.selectedIndex=-1;
            assert(!preview.ring.hubLayer.hidden && preview.ring.hubLayer.contents);
            assert([preview.ring.hubLayer animationForKey:@"pop"] != nil);
            [preview.ring updateHubAnimated:NO];
            assert([preview.ring.hubLayer animationForKey:@"pop"] != nil);
            assert(fabs(preview.ring.hubLayer.shadowOpacity-0.42)<0.001);
            assert(preview.ring.hubLayer.shadowPath!=NULL);
            for (CALayer *layer in preview.ring.cardLayers) {
                assert(fabs(layer.transform.m11-1)<0.001);
                assert(layer.shadowOpacity==0);
            }
        }
        }
        printf("%.0f×%.0f: horizontalni, uspravni i mešoviti snimci; 1-16 kartica, proporcionalni snimci i tačni smerovi izbora, svaki izbor bez preklapanja.\n",size.width,size.height);
    }
    verifyGridLayout();
}

// Grid: every card on screen, no overlap with the selected card enlarged, and
// moving the cursor onto a card's cell picks that card.
static void verifyGridLayout(void) {
    atomic_store(&g_settingRingLayout, false);
    NSArray<NSValue *> *screens=@[[NSValue valueWithSize:NSMakeSize(1440,900)],
                                  [NSValue valueWithSize:NSMakeSize(1996,1248)]];
    for (NSValue *screenValue in screens) {
        NSSize screen=screenValue.sizeValue;
        for (NSUInteger count=1;count<=60;count++) {
            NSMutableArray *entries=[NSMutableArray array];
            for (NSUInteger i=0;i<count;i++) [entries addObject:[RingEntry new]];
            NSArray<NSValue *> *rects=gridCardLayout(entries,screen);
            assert(rects.count==count);
            for (NSUInteger i=0;i<count;i++) {
                NSRect a=rects[i].rectValue;
                NSRect big=NSInsetRect(a,-NSWidth(a)*(kGridSelectedScale-1)/2,-NSHeight(a)*(kGridSelectedScale-1)/2);
                assert(NSContainsRect(NSMakeRect(0,0,screen.width,screen.height),big));
                for (NSUInteger j=i+1;j<count;j++) assert(!NSIntersectsRect(big,rects[j].rectValue));
                double x,y;
                gridCellOfIndex((NSInteger)i,(NSInteger)count,&x,&y);
                assert(gridIndexAt(x,y,(NSInteger)count)==(NSInteger)i);
                // Name order: left to right, then the next row down.
                if (i) {
                    NSRect p=rects[i-1].rectValue;
                    assert(NSMidX(a)>NSMidX(p) || NSMidY(a)<NSMidY(p));
                }
            }
            snapGridCursor(0,(NSInteger)count);
            assert(pointerSelection((NSInteger)count,-1)==0);
            if(count>1) {
                double x,y; gridCellOfIndex(1,(NSInteger)count,&x,&y);
                double x0,y0; gridCellOfIndex(0,(NSInteger)count,&x0,&y0);
                g_gridX=x0+(x-x0)*0.51; g_gridY=y0+(y-y0)*0.51;
                assert(pointerSelection((NSInteger)count,0)==1);
                assert(pointerSelection((NSInteger)count,1)==1); // No attraction to the previous card.
                assert(fabs(g_gridX-(x0+(x-x0)*0.51))<0.00001);
                snapGridCursor(0,(NSInteger)count);
            }
            moveRingPointer(0.01,0,(NSInteger)count);
            assert(pointerSelection((NSInteger)count,0)==0); // Small drift keeps the card.
            moveRingPointer(0.025,0,(NSInteger)count);
            NSInteger cols,rows; gridShape((NSInteger)count,&cols,&rows);
            assert(pointerSelection((NSInteger)count,0)==(cols>1 ? 1 : 0));
            moveRingPointer(-0.035,-0.035,(NSInteger)count);
            assert(pointerSelection((NSInteger)count,-1)==(rows>1 ? cols : 0));
        }
        printf("%.0f×%.0f: grid sa 1-60 kartica, bez preklapanja, izbor prati ćelije.\n",screen.width,screen.height);
    }
    atomic_store(&g_settingRingLayout, true);
}

// Provera stvarnih asinhronih završetaka, bez zamene stanja ručno.
static void waitForInputCondition(BOOL (^condition)(void)) {
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:2];
    while (!condition() && deadline.timeIntervalSinceNow>0)
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    assert(condition());
}

static void verifyInputLifecycle(LayoutPreview *preview) {
    atomic_store(&g_settingShortcutTrigger,ShortcutTriggerNone); // This scenario tests four-finger cancellation.
    g_windowEntries=preview.ring.entries;
    atomic_store(&g_windowEntryCount,(int)g_windowEntries.count);
    g_windowScanQueue=dispatch_queue_create("touchpad.test.scan",DISPATCH_QUEUE_SERIAL);
    atomic_store(&g_isScanning,true); // Test ne pokreće inventar stvarnih prozora.
    MTTouch contacts[4]={0};
    for (int i=0;i<4;i++) {
        contacts[i].state=MTTouchStateTouching;
        contacts[i].normalizedVector.position.x=0.4;
        contacts[i].normalizedVector.position.y=0.6;
    }
    for (int cycle=0;cycle<12;cycle++) {
        ringTouchCallback(NULL,contacts,3,0,0);
        waitForInputCondition(^BOOL{ return atomic_load(&g_ringOverlayVisible); });
        uint64_t previous=atomic_load(&g_gestureGeneration);
        ringTouchCallback(NULL,contacts,cycle%2+1,0,0);
        // Povratak pre obrade glavnog reda ili nakon stvarnog zatvaranja.
        if (cycle%3==0)
            waitForInputCondition(^BOOL{ return !atomic_load(&g_gestureActive); });
        ringTouchCallback(NULL,contacts,3,0,0);
        waitForInputCondition(^BOOL{
            return atomic_load(&g_gestureGeneration)>previous && atomic_load(&g_ringOverlayVisible) &&
                !atomic_load(&g_gestureEnding) && atomic_load(&g_ringShownGeneration)==atomic_load(&g_gestureGeneration);
        });
        assert(g_selectedIndex==-1 && g_pointerX==0 && g_pointerY==0);
        // Kratak četvrti kontakt takođe ne zahteva potpuno podizanje.
        previous=atomic_load(&g_gestureGeneration);
        ringTouchCallback(NULL,contacts,4,0,0);
        ringTouchCallback(NULL,contacts,3,0,0);
        waitForInputCondition(^BOOL{
            return atomic_load(&g_gestureGeneration)>previous+1 && atomic_load(&g_ringOverlayVisible) &&
                !atomic_load(&g_gestureEnding);
        });
        ringTouchCallback(NULL,NULL,0,0,0);
        waitForInputCondition(^BOOL{ return !atomic_load(&g_gestureActive) && !atomic_load(&g_ringOverlayVisible); });
    }
    NSMutableArray *many=[NSMutableArray array];
    for (int i=0;i<37;i++) {
        RingEntry *entry=[RingEntry new]; entry.windowTitle=[NSString stringWithFormat:@"Test card %d",i];
        entry.isSettings=YES; // Synthetic cards stay live without requiring real application windows.
        entry.icon=[NSImage imageNamed:NSImageNameFolder]; [many addObject:entry];
    }
    g_windowEntries=many;
    atomic_store(&g_windowEntryCount,37);
    ringTouchCallback(NULL,contacts,3,0,0);
    waitForInputCondition(^BOOL{ return atomic_load(&g_ringOverlayVisible); });
    assert(g_windowEntries.count==10 && g_standardRingEntries.count==37 && !g_ringPageLabel.hidden);
    changeRingPage(1);
    assert(g_ringPage==1 && g_windowEntries.firstObject==many[10] && g_selectedIndex==-1);
    setShortcutSectionMode(YES); assert(g_shortcutSectionMode && g_ringPageLabel.hidden);
    setShortcutSectionMode(NO); assert(!g_shortcutSectionMode && !g_ringPageLabel.hidden);
    changeRingPage(1); changeRingPage(1); changeRingPage(1); changeRingPage(1);
    assert(g_ringPage==3 && g_windowEntries.count==7 && g_windowEntries.firstObject==many[30]);
    g_selectedIndex=0;
    ringTouchCallback(NULL,NULL,0,0,0);
    waitForInputCondition(^BOOL{ return !atomic_load(&g_gestureActive) && !atomic_load(&g_ringOverlayVisible); });
    assert(g_windowEntries.count==37 && g_standardRingEntries==nil);
    printf("Stranice u stvarnom meniju: 37 kartica, reset izbora, prečice i zatvaranje prolaze.\n");
    printf("Stvarni asinhroni tok: 12 ciklusa, brz/spor povratak sa 1/2 prsta i 4 -> 3 prolaze.\n");
}

static void verifyDiagnosticLogging(void) {
    char tempPath[]="/tmp/touchpad-log-test-XXXXXX";
    assert(mkdtemp(tempPath));
    NSString *directory=[NSString stringWithUTF8String:tempPath];
    startDiagnosticLoggingAt(directory,1024);
    assert(g_diagnosticQueue && g_diagnosticFD>=0);
    dispatch_apply(40,dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^(size_t index) {
        diagnosticEvent(@"test_event",@{@"index":@(index)});
    });
    dispatch_sync(g_diagnosticQueue, ^{ fsync(g_diagnosticFD); });
    for (NSString *name in @[@"events.jsonl",@"events.jsonl.previous"]) {
        NSString *path=[directory stringByAppendingPathComponent:name];
        NSString *contents=[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
        assert(contents.length);
        assert([NSFileManager.defaultManager attributesOfItemAtPath:path error:nil].fileSize<=1024);
        for (NSString *line in [contents componentsSeparatedByString:@"\n"]) {
            if (!line.length) continue;
            NSDictionary *record=[NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
            assert([record[@"event"] isEqualToString:@"test_event"]);
            assert(record[@"time"] && record[@"uptime"] && record[@"pid"] && record[@"generation"] && record[@"fingers"]);
        }
    }
    dispatch_sync(g_diagnosticQueue, ^{ close(g_diagnosticFD); g_diagnosticFD=-1; });
    printf("Dijagnostika: paralelni zapisi, JSON i rotacija prolaze. Putanja: %s\n",tempPath);
}

static NSUInteger testSystemConflicts;
static NSUInteger testSystemConflictReader(void) { return testSystemConflicts; }

static void verifySystemGestureGate(NSString *renderPath) {
    NSDictionary *offDock = @{@"showMissionControlGestureEnabled":@NO, @"showAppExposeGestureEnabled":@NO};
    assert(conflictsForTrackpadPreferences(@{}, @{}, @{}) == 0);
    assert(conflictsForTrackpadPreferences(@{@"TrackpadThreeFingerDrag":@YES}, @{}, @{}) == SystemGestureDrag);
    assert(conflictsForTrackpadPreferences(@{@"TrackpadThreeFingerHorizSwipeGesture":@2}, @{}, @{}) == SystemGestureSpaces);
    assert(conflictsForTrackpadPreferences(@{@"TrackpadThreeFingerHorizSwipeGesture":@1}, @{}, @{}) == SystemGesturePages);
    assert(conflictsForTrackpadPreferences(@{@"TrackpadThreeFingerVertSwipeGesture":@2}, @{}, @{}) == SystemGestureExpose);
    assert(conflictsForTrackpadPreferences(@{@"TrackpadThreeFingerVertSwipeGesture":@2}, offDock, @{}) == 0);
    assert(conflictsForTrackpadPreferences(@{@"TrackpadThreeFingerVertSwipeGesture":@2},
        @{@"showMissionControlGestureEnabled":@NO, @"showAppExposeGestureEnabled":@YES}, @{}) == SystemGestureExpose);
    assert(conflictsForTrackpadPreferences(@{}, @{},
        @{@"com.apple.trackpad.threeFingerHorizSwipeGesture":@2}) == SystemGestureSpaces);
    assert(conflictsForTrackpadPreferences(@{@"TrackpadThreeFingerHorizSwipeGesture":@0}, @{},
        @{@"com.apple.trackpad.threeFingerHorizSwipeGesture":@2}) == 0);
    assert(conflictsForTrackpadPreferences(@{@"TrackpadThreeFingerHorizSwipeGesture":@0,
        @"TrackpadThreeFingerVertSwipeGesture":@0, @"TrackpadFourFingerHorizSwipeGesture":@2,
        @"TrackpadFourFingerVertSwipeGesture":@2}, @{}, @{}) == 0);

    g_systemGestureConflictReader = testSystemConflictReader;
    testSystemConflicts = SystemGestureDrag | SystemGestureSpaces | SystemGestureExpose | SystemGesturePages;
    atomic_store(&g_systemGestureConflicts, testSystemConflicts);
    MTTouch contacts[3] = {0};
    for (int i=0; i<3; i++) contacts[i].state=MTTouchStateTouching;
    ringTouchCallback(NULL, contacts, 3, 0, 0);
    assert(!atomic_load(&g_gestureActive) && !atomic_load(&g_ringOverlayVisible));
    assert(!atomic_load(&g_systemCursorHidden) && !atomic_load(&g_scrollSuppressionActive));
    beginTouchGesture(NULL, 0.5, 0.5);
    assert(!atomic_load(&g_gestureActive));

    g_windowScanQueue=dispatch_queue_create("touchpad.test.scan",DISPATCH_QUEUE_SERIAL);
    atomic_store(&g_isScanning,true);
    CGEventRef cursor=CGEventCreate(NULL);
    g_cursorAtGestureStart=CGEventGetLocation(cursor);
    CFRelease(cursor);
    atomic_store(&g_gestureActive,true);
    atomic_store(&g_mouseGestureActive,true);
    uint64_t generation=atomic_fetch_add(&g_gestureGeneration,1)+1;
    showRing(generation);
    assert(!atomic_load(&g_gestureActive) && !atomic_load(&g_mouseGestureActive));
    assert(!atomic_load(&g_gestureEnding) && !atomic_load(&g_ringOverlayVisible));
    assert(atomic_load(&g_gestureGeneration)!=generation);
    finishGesture(generation,0); // A queued lift from before the block is invalid.
    assert(!atomic_load(&g_gestureActive));

    g_settingsMenu=[SettingsMenu new];
    [g_settingsMenu presentGestureConflict:nil];
    assert(g_settingsMenu.gestureConflictWindow.isVisible);
    if (renderPath) {
        NSView *content=g_settingsMenu.gestureConflictWindow.contentView;
        [content layoutSubtreeIfNeeded];
        NSBitmapImageRep *bitmap=[content bitmapImageRepForCachingDisplayInRect:content.bounds];
        [content cacheDisplayInRect:content.bounds toBitmapImageRep:bitmap];
        assert([[bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}]
            writeToFile:renderPath atomically:YES]);
    }
    if ([NSProcessInfo.processInfo.arguments containsObject:@"--preview-system-gestures"]) return;
    [g_settingsMenu dismissGestureConflict:nil];
    assert(threeFingerSystemGesturesOn()); // Dismissing the notice cannot bypass setup.
    testSystemConflicts=0;
    refreshSystemGestureConflicts();
    assert(!threeFingerSystemGesturesOn() && !g_settingsMenu.gestureConflictWindow.isVisible);
    g_systemGestureConflictReader=currentSystemGestureConflicts;
    printf("Sistemski gestovi: konflikt blokira dodir i miš, stari izbor se odbacuje, odlaganje ne otključava, promena podešavanja otključava meni.\n");
}

#pragma mark - Window scan snapshots (make test)

// One line per card: app, window id, window title, tab title.
static NSArray<NSString *> *windowCardLines(NSArray<RingEntry *> *entries) {
    NSMutableArray<NSString *> *lines=[NSMutableArray array];
    for (RingEntry *entry in entries) {
        [lines addObject:[NSString stringWithFormat:@"%@\t%u\t%@\t%@", entry.application.localizedName ?: @"",
            entry.windowID, entry.windowTitle ?: @"", entry.tabTitle ?: @""]];
    }
    return [lines sortedArrayUsingSelector:@selector(compare:)];
}

static NSArray<NSString *> *replayWindowSnapshot(NSDictionary *fixture, BOOL accessibility) {
    NSDictionary *settings=fixture[@"settings"];
    bool savedFinderTabs=atomic_load(&g_settingFinderTabsOneCard);
    int savedGrouping=atomic_load(&g_settingCardGrouping);
    atomic_store(&g_settingFinderTabsOneCard,[settings[@"finderTabsOneCard"] boolValue]);
    atomic_store(&g_settingCardGrouping,[settings[@"oneCardPerApp"] boolValue] ? CardGroupingApps : CardGroupingWindows);
    NSArray<NSString *> *lines=windowCardLines(collectOpenWindowsFrom(RingSnapshotWindowSource(fixture[@"snapshot"],accessibility)));
    atomic_store(&g_settingFinderTabsOneCard,savedFinderTabs);
    atomic_store(&g_settingCardGrouping,savedGrouping);
    return lines;
}

static NSDictionary *readJSONFile(NSString *path) {
    NSData *data=[NSData dataWithContentsOfFile:path];
    id json=data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    return [json isKindOfClass:NSDictionary.class] ? json : nil;
}

static int saveFixtureWithExpectedCards(NSMutableDictionary *fixture, NSString *path) {
    if ([fixture[@"snapshot"][@"accessibility"] boolValue]) fixture[@"expected"]=replayWindowSnapshot(fixture,YES);
    fixture[@"expectedWithoutAccessibility"]=replayWindowSnapshot(fixture,NO);
    NSError *error=nil;
    NSData *data=[NSJSONSerialization dataWithJSONObject:fixture
        options:NSJSONWritingPrettyPrinted|NSJSONWritingSortedKeys|NSJSONWritingWithoutEscapingSlashes error:&error];
    if (!data || ![data writeToFile:path atomically:YES]) {
        fprintf(stderr,"Could not write %s: %s\n",path.UTF8String,error.localizedDescription.UTF8String ?: "");
        return 1;
    }
    for (NSString *line in fixture[@"expected"] ?: fixture[@"expectedWithoutAccessibility"]) printf("%s\n",line.UTF8String);
    return 0;
}

static int writeExpectedCards(NSString *path) {
    NSMutableDictionary *fixture=[readJSONFile(path) mutableCopy];
    return fixture ? saveFixtureWithExpectedCards(fixture,path) : 1;
}

// Records the live system (optionally only some apps) with the cards the
// scan builds from the recording, with and without Accessibility.
static int recordWindowSnapshot(NSString *path, NSString *bundleList, BOOL titlesFromAX) {
    NSSet *bundleIDs=bundleList.length ? [NSSet setWithArray:[bundleList componentsSeparatedByString:@","]] : nil;
    NSMutableDictionary *fixture=[NSMutableDictionary dictionary];
    NSMutableDictionary *snapshot=[RingRecordWindowSnapshot(RingLiveWindowSource(),bundleIDs) mutableCopy];
    if (titlesFromAX) {
        // This tool has no Screen Recording, so CG hides titles. The installed
        // app has it: give each CG window the title AX knows for it.
        NSMutableDictionary<NSNumber *,NSString *> *axTitles=[NSMutableDictionary dictionary];
        for (NSArray *windows in [snapshot[@"ax"] allValues])
            for (NSDictionary *window in windows) if ([window[@"title"] length]) axTitles[window[@"id"]]=window[@"title"];
        NSMutableArray *infos=[NSMutableArray array];
        for (NSDictionary *info in snapshot[@"windowInfos"]) {
            NSString *title=axTitles[info[(id)kCGWindowNumber]];
            if (!title || [info[(id)kCGWindowName] length]) { [infos addObject:info]; continue; }
            NSMutableDictionary *copy=[info mutableCopy];
            copy[(id)kCGWindowName]=title;
            [infos addObject:copy];
        }
        snapshot[@"windowInfos"]=infos;
    }
    fixture[@"snapshot"]=snapshot;
    fixture[@"settings"]=@{@"finderTabsOneCard":@(atomic_load(&g_settingFinderTabsOneCard)),
                           @"oneCardPerApp":@(atomic_load(&g_settingCardGrouping)==CardGroupingApps)};
    return saveFixtureWithExpectedCards(fixture,path);
}

static BOOL compareCardLines(NSString *name, NSArray<NSString *> *expected, NSArray<NSString *> *actual) {
    NSArray<NSString *> *sortedExpected=[expected sortedArrayUsingSelector:@selector(compare:)];
    if ([sortedExpected isEqualToArray:actual]) {
        printf("ok   %s (%lu cards)\n",name.UTF8String,(unsigned long)actual.count);
        return YES;
    }
    printf("FAIL %s\n",name.UTF8String);
    for (NSString *line in sortedExpected) if (![actual containsObject:line]) printf("  - %s\n",line.UTF8String);
    for (NSString *line in actual) if (![sortedExpected containsObject:line]) printf("  + %s\n",line.UTF8String);
    return NO;
}

// Every tests/fixtures/*.json: the cards built from its snapshot must match.
static int testWindowSnapshots(NSString *folder) {
    NSArray<NSString *> *files=[[NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil]
        sortedArrayUsingSelector:@selector(compare:)];
    int checks=0, failures=0;
    for (NSString *file in files) {
        if (![file.pathExtension isEqualToString:@"json"]) continue;
        NSDictionary *fixture=readJSONFile([folder stringByAppendingPathComponent:file]);
        if (!fixture[@"snapshot"]) { printf("FAIL %s: not a snapshot\n",file.UTF8String); failures++; continue; }
        if (fixture[@"expected"]) {
            checks++;
            if (!compareCardLines(file,fixture[@"expected"],replayWindowSnapshot(fixture,YES))) failures++;
        }
        if (fixture[@"expectedWithoutAccessibility"]) {
            checks++;
            NSString *name=[file stringByAppendingString:@" without Accessibility"];
            if (!compareCardLines(name,fixture[@"expectedWithoutAccessibility"],replayWindowSnapshot(fixture,NO))) failures++;
        }
    }
    printf("%d of %d window snapshot checks passed\n",checks-failures,checks);
    return failures || !checks ? 1 : 0;
}

// Decisions of the activation check over hand-made states (no system access).
static int testActivationOutcomes(void) {
    typedef struct { const char *name; RingActivationState state; RingActivationOutcome outcome; const char *reason; } Case;
    // targetAppFront, targetWindowExists, targetWindow, frontWindow, isChromeTab, chromeFrontIsTarget, chromeTabActive
    Case cases[] = {
        {"window in front", {YES, YES, 10, 10, NO, -1, -1}, RingActivationSucceeded, ""},
        {"other window of the app in front", {YES, YES, 10, 11, NO, -1, -1}, RingActivationFailed, "other_window_front"},
        {"other app in front", {NO, YES, 10, 0, NO, -1, -1}, RingActivationFailed, "other_app_front"},
        {"app in front, no front window readable", {YES, YES, 10, 0, NO, -1, -1}, RingActivationUnverified, "front_window_unknown"},
        {"window closed after the pick", {YES, NO, 10, 0, NO, -1, -1}, RingActivationUnverified, "window_closed"},
        // The real report: Chrome in front, frontWindow 0, tab window closed.
        {"Chrome tab, window closed", {YES, NO, 14944, 0, YES, -1, -1}, RingActivationUnverified, "window_closed"},
        {"Chrome tab active in front window, CG front unknown", {YES, YES, 14944, 0, YES, 1, 1}, RingActivationSucceeded, ""},
        {"Chrome tab active, CG lists another Chrome window first", {YES, YES, 14944, 7, YES, 1, 1}, RingActivationSucceeded, ""},
        {"Chrome tab not active", {YES, YES, 14944, 14944, YES, 1, 0}, RingActivationFailed, "chrome_tab_not_active"},
        {"Chrome other window in front", {YES, YES, 14944, 7, YES, 0, 1}, RingActivationFailed, "chrome_other_window_front"},
        {"Chrome without Apple Events, CG agrees", {YES, YES, 14944, 14944, YES, -1, -1}, RingActivationSucceeded, ""},
        {"Chrome without Apple Events, no front window", {YES, YES, 14944, 0, YES, -1, -1}, RingActivationUnverified, "front_window_unknown"},
        {"Chrome tab, other app in front", {NO, YES, 14944, 0, YES, 0, 1}, RingActivationFailed, "other_app_front"},
    };
    int failures = 0, count = (int)(sizeof cases / sizeof cases[0]);
    for (int i = 0; i < count; i++) {
        NSString *reason = nil;
        RingActivationOutcome outcome = ringActivationOutcome(cases[i].state, &reason);
        if (outcome != cases[i].outcome || ![(reason ?: @"") isEqualToString:@(cases[i].reason)]) {
            printf("FAIL activation: %s (got %ld %s)\n", cases[i].name, (long)outcome, reason.UTF8String ?: "");
            failures++;
        }
    }
    printf("%d of %d activation checks passed\n", count - failures, count);
    return failures ? 1 : 0;
}

// Live: picks the first card whose title or tab contains text through the
// same path as a gesture, then prints the activation check 0.6 s later.
static int activateCardForCheck(NSString *text) {
    g_windowActivationQueue = dispatch_queue_create("touchpad.ring.window-activation", DISPATCH_QUEUE_SERIAL);
    RingEntry *target = nil;
    for (RingEntry *entry in collectOpenWindows()) {
        if ([entry.windowTitle localizedCaseInsensitiveContainsString:text] ||
            [entry.tabTitle localizedCaseInsensitiveContainsString:text]) { target = entry; break; }
    }
    if (!target) { printf("no card matches %s\n", text.UTF8String); return 1; }
    NSMutableArray<NSString *> *attempts = [NSMutableArray array];
    BOOL raised = tryRaisingWindowForEntry(target, atomic_load(&g_gestureGeneration), attempts);
    usleep(600000);
    RingActivationOutcome outcome;
    NSDictionary *details = activationReport(target, attempts, &outcome);
    NSData *json = [NSJSONSerialization dataWithJSONObject:details options:NSJSONWritingSortedKeys error:nil];
    const char *names[] = {"succeeded", "activation_failed", "activation_unverified"};
    printf("raised %d, outcome %s\n%s\n", raised, names[outcome], [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding].UTF8String);
    return outcome == RingActivationFailed ? 1 : 0;
}

static MouseInputState g_fakeMouseInput;
static MouseInputState fakeMouseInput(void) { return g_fakeMouseInput; }

// The settings window with faked permissions: a warning instead of an endless
// "Press a mouse button…", the warning follows a permission granted while the
// window is open, and recording stops after the timeout.
static int verifyMouseLearning(void) {
    g_mouseInputStateReader=fakeMouseInput;
    g_mouseLearnTimeout=0.3;
    g_settingsMenu=[SettingsMenu new];
    raiseSettingsWindow();
    NSButton *mouse=[g_settingsMenu valueForKey:@"mouseButton"];
    NSTextField *warning=[g_settingsMenu valueForKey:@"mouseWarning"];
    NSButton *fix=[g_settingsMenu valueForKey:@"mouseFixButton"];
    void (^wait)(NSTimeInterval)=^(NSTimeInterval seconds) {
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
    };
    assert(warning.hidden && fix.hidden);

    g_fakeMouseInput=(MouseInputState){NO,NO,NO};
    [mouse performClick:nil];
    assert(!atomic_load(&g_mouseButtonLearning));
    assert(![mouse.title hasPrefix:@"Press a mouse"]);
    assert(!warning.hidden && [warning.stringValue containsString:@"Accessibility"]);
    assert(!fix.hidden && [fix.title isEqualToString:@"Open Accessibility Settings"]);

    g_fakeMouseInput=(MouseInputState){NO,YES,NO};
    wait(1.3);
    assert([fix.title isEqualToString:@"Open Input Monitoring Settings"]);
    g_fakeMouseInput=(MouseInputState){NO,YES,YES};
    wait(1.3);
    assert([fix.title isEqualToString:@"Restart Touchpad Switcher"]);

    g_fakeMouseInput=(MouseInputState){YES,YES,YES};
    [mouse performClick:nil];
    assert(warning.hidden && fix.hidden);
    assert(atomic_load(&g_mouseButtonLearning) && [mouse.title hasPrefix:@"Press a mouse"]);
    wait(0.6);
    assert(!atomic_load(&g_mouseButtonLearning) && ![mouse.title hasPrefix:@"Press a mouse"]);
    assert(!warning.hidden && fix.hidden && [warning.stringValue hasPrefix:@"No button press"]);

    // A button learned in time: the old timeout must not cancel a new recording.
    [mouse performClick:nil];
    atomic_store(&g_mouseButtonLearning,false);
    [NSNotificationCenter.defaultCenter postNotificationName:kMouseButtonLearnedNotification object:nil userInfo:@{@"button":@(-1)}];
    [mouse performClick:nil];
    wait(0.15);
    assert(atomic_load(&g_mouseButtonLearning));
    wait(0.4);
    assert(!atomic_load(&g_mouseButtonLearning));
    NSWindow *settings=[g_settingsMenu valueForKey:@"window"];
    [settings performClose:nil];
    printf("Mouse recording: warnings for Accessibility, Input Monitoring and restart, live recheck, %.1f s timeout.\n",g_mouseLearnTimeout);
    return 0;
}

int main(int argc,const char *argv[]) {
    @autoreleasepool {
        NSArray<NSString *> *args=NSProcessInfo.processInfo.arguments;
        NSString *(^argument)(NSString *)=^NSString *(NSString *flag) {
            NSUInteger i=[args indexOfObject:flag];
            return i!=NSNotFound && i+1<args.count ? args[i+1] : nil;
        };
        // Snapshot tests run without a Dock icon or any system access.
        if (argument(@"--test-windows")) return testWindowSnapshots(argument(@"--test-windows"));
        if ([args containsObject:@"--test-activation"]) return testActivationOutcomes();
        if ([args containsObject:@"--test-quick-tap"]) {
            const uint64_t ms=1000000ULL;
            const double still=0.004, moved=kRingRevealTravel;
            // Quick tap: short, still, nothing picked.
            assert(ringIsQuickTap(120*ms,0,-1,NO,NO));
            assert(ringIsQuickTap(249*ms,still,-1,NO,NO));
            assert(!ringIsQuickTap(250*ms,0,-1,NO,NO));      // slow: menu, center = X
            assert(!ringIsQuickTap(600*ms,0,-1,NO,NO));
            assert(!ringIsQuickTap(120*ms,moved,-1,NO,NO));  // dragged, came back to center
            assert(!ringIsQuickTap(120*ms,0,3,NO,NO));       // a card was picked
            assert(!ringIsQuickTap(120*ms,0,-1,YES,NO));     // four-finger shortcuts
            assert(!ringIsQuickTap(120*ms,0,-1,NO,YES));     // page changed
            assert(!ringIsQuickTap(0,0,-1,NO,NO));           // start unknown
            // Menu drawing: hidden while it can still be a tap.
            assert(!ringShouldRevealMenu(0,0,-1,NO));
            assert(!ringShouldRevealMenu(200*ms,still,-1,NO));
            assert(ringShouldRevealMenu(250*ms,0,-1,NO));    // held long enough
            assert(ringShouldRevealMenu(40*ms,moved,-1,NO)); // dragged toward a side
            assert(ringShouldRevealMenu(40*ms,still,2,NO));  // pick made before drawing
            assert(ringShouldRevealMenu(40*ms,0,-1,YES));    // four fingers
            // Every press is either a quick tap or shows the menu.
            int both=0;
            for (uint64_t t=1*ms;t<=400*ms;t+=7*ms) for (double d=0;d<0.03;d+=0.001)
                if (ringIsQuickTap(t,d,-1,NO,NO)==ringShouldRevealMenu(t,d,-1,NO)) both++;
            assert(both==0);
            // Threshold: just above the drift of a still press, far below the
            // old 1.2% that made a drag wait for the menu.
            assert(kRingRevealTravel<=0.006 && kRingRevealTravel>0.005);
            assert(ringIsQuickTap(150*ms,0.005,-1,NO,NO));     // still-press drift: tap
            assert(!ringShouldRevealMenu(150*ms,0.005,-1,NO));
            assert(ringShouldRevealMenu(20*ms,0.006,-1,NO));   // drag starts: menu at once
            assert(!ringIsQuickTap(20*ms,0.006,-1,NO,NO));
            assert(ringShouldRevealMenu(20*ms,0.009,-1,NO));   // 0.9%: was hidden under 1.2%
            printf("Quick tap: 20 cases; menu drawn after %.0f ms or %.1f%% of trackpad width of motion.\n",
                   kRingQuickTapMaxNanos/1e6,kRingRevealTravel*100);
            return 0;
        }
        if ([args containsObject:@"--test-drag-touches"]) {
            RingDragTouchState st={0,NO};
            BOOL c[8];
            int32_t one[]={2}, four[]={2,5,6,7}, three[]={5,6,7}, fourNew[]={2,5,6,9};
            // No drag: every finger counts.
            RingDragTouchFrame(&st,NO,NO,four,4,c);
            assert(c[0]&&c[1]&&c[2]&&c[3]);
            // Click held with one finger, then three more: only the three count.
            RingDragTouchFrame(&st,YES,NO,one,1,c);
            assert(!c[0]);
            RingDragTouchFrame(&st,YES,NO,four,4,c);
            assert(!c[0]&&c[1]&&c[2]&&c[3]);
            // Gesture fingers move on; the click finger stays out.
            RingDragTouchFrame(&st,YES,YES,fourNew,4,c);
            assert(!c[0]&&c[1]&&c[2]&&c[3]);
            // Click finger lifted (drag lock): it is forgotten.
            RingDragTouchFrame(&st,YES,YES,three,3,c);
            assert(st.heldPaths==0);
            // Released: nothing held.
            RingDragTouchFrame(&st,NO,NO,one,1,c);
            assert(c[0] && st.heldPaths==0);
            // A click made inside the open menu is not a drag.
            RingDragTouchFrame(&st,YES,YES,three,3,c);
            assert(c[0]&&c[1]&&c[2]);
            RingDragTouchFrame(&st,YES,NO,four,4,c);
            assert(c[0]&&c[1]&&c[2]&&c[3]);
            printf("Drag: 7 cases; the finger holding the click is not a gesture finger.\n");
            return 0;
        }
        if ([args containsObject:@"--test-mouse-learning"]) {
            assert(mouseLearnBlock((MouseInputState){YES,NO,NO})==MouseLearnReady);
            assert(mouseLearnBlock((MouseInputState){YES,YES,YES})==MouseLearnReady);
            assert(mouseLearnBlock((MouseInputState){NO,NO,NO})==MouseLearnNeedsAccessibility);
            assert(mouseLearnBlock((MouseInputState){NO,NO,YES})==MouseLearnNeedsAccessibility);
            assert(mouseLearnBlock((MouseInputState){NO,YES,NO})==MouseLearnNeedsInputMonitoring);
            assert(mouseLearnBlock((MouseInputState){NO,YES,YES})==MouseLearnNeedsRestart);
            printf("Mouse recording: 6 permission states map to the right warning.\n");
            return 0;
        }
        if ([args containsObject:@"--verify-mouse-learning"]) return verifyMouseLearning();
        if (argument(@"--replay-windows") && [args containsObject:@"--write-expected"]) {
            // After an intended change of the scan or a hand-edited snapshot.
            return writeExpectedCards(argument(@"--replay-windows"));
        }
        if (argument(@"--replay-windows")) {
            NSDictionary *fixture=readJSONFile(argument(@"--replay-windows"));
            for (NSString *line in replayWindowSnapshot(fixture,![args containsObject:@"--no-ax"])) printf("%s\n",line.UTF8String);
            return fixture ? 0 : 1;
        }
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        if (argument(@"--record-windows")) {
            g_assumeWindowTitlesForDiagnostics = [args containsObject:@"--assume-titles"];
            return recordWindowSnapshot(argument(@"--record-windows"),argument(@"--apps"),[args containsObject:@"--titles-from-ax"]);
        }
        if (argument(@"--activate-card")) {
            // --no-ax: activate the way the app does without Accessibility.
            g_ignoreAccessibilityForDiagnostics = [args containsObject:@"--no-ax"];
            return activateCardForCheck(argument(@"--activate-card"));
        }
        if ([args containsObject:@"--dump-windows"]) {
            // Live card list as the switcher would build it (needs Accessibility).
            printf("AX trusted: %d\n", AXIsProcessTrusted());
            g_assumeWindowTitlesForDiagnostics = [args containsObject:@"--assume-titles"];
            g_ignoreAccessibilityForDiagnostics = [args containsObject:@"--no-ax"];
            for (RingEntry *entry in collectOpenWindows()) {
                printf("%s\t%u\t%s\t%s\n", entry.application.localizedName.UTF8String ?: "",
                       entry.windowID, entry.windowTitle.UTF8String ?: "", entry.tabTitle.UTF8String ?: "");
            }
            return 0;
        }
        if ([args containsObject:@"--verify-system-gestures"] || [args containsObject:@"--preview-system-gestures"]) {
            verifySystemGestureGate(argument(@"--render-gesture-warning"));
            if ([args containsObject:@"--preview-system-gestures"]) [NSApp run];
            return 0;
        }
        if ([args containsObject:@"--verify-grid-glow"]) {
            SectorGlowView *glow=[[SectorGlowView alloc] initWithFrame:NSMakeRect(0,0,800,500)];
            [glow pointBlobAt:NSMakePoint(400,250) motion:NSZeroPoint radius:150];
            CFTimeInterval now=CACurrentMediaTime();
            [glow stepBlobAtTime:now delta:1.0/60];
            CALayer *blob=glow.layer.sublayers.lastObject;
            assert(fabs(blob.affineTransform.a-1)<0.001 && fabs(blob.affineTransform.d-1)<0.001);
            [glow pointBlobAt:NSMakePoint(450,250) motion:NSMakePoint(0.01,0) radius:150];
            now=CACurrentMediaTime();
            for(int i=0;i<4;i++) [glow stepBlobAtTime:now+i/120.0 delta:1.0/120];
            assert(blob.affineTransform.a>1.1 && blob.affineTransform.d<1);
            assert(blob.position.x==450); // The cursor is never attracted to the old card.
            NSString *folder=argument(@"--render-glow");
            void (^render)(NSString *)=^(NSString *name) {
                if (!folder) return;
                NSBitmapImageRep *bitmap=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:800 pixelsHigh:500 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
                CGContextRef ctx=[NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap].CGContext;
                CGContextSetRGBFillColor(ctx,0.055,0.06,0.07,1);
                CGContextFillRect(ctx,CGRectMake(0,0,800,500));
                [glow.layer renderInContext:ctx];
                assert([[bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[folder stringByAppendingPathComponent:name] atomically:YES]);
            };
            render(@"2026-11-04-grid-svetlo-pokret.png");
            for(int i=0;i<60;i++) [glow stepBlobAtTime:now+0.2+i/60.0 delta:1.0/60];
            assert(fabs(blob.affineTransform.a-1)<0.001 && fabs(blob.affineTransform.d-1)<0.001);
            render(@"2026-11-04-grid-svetlo-mirno.png");
            [glow pointBlobAt:NSMakePoint(450,300) motion:NSMakePoint(0,0.01) radius:150];
            [glow stepBlobAtTime:CACurrentMediaTime() delta:1.0/60];
            assert(blob.affineTransform.b>1 && fabs(blob.affineTransform.a)<0.001);
            [glow hideAnimated:NO];
            assert(blob.opacity==0);
            render(@"2026-11-04-grid-svetlo-pre.png");
            printf("Grid light: round at rest, stretches along motion, follows selection, relaxes without new touch frames, hides on close.\n");
            return 0;
        }
        if ([args containsObject:@"--verify-updates"]) {
            __block int installs=0,restarts=0;
            __block NSString *candidate=@"1.0.6";
            __block BOOL fetchFails=NO,installFails=NO;
            RingRelease *(^fetch)(NSError **)=^RingRelease *(NSError **error) {
                if(fetchFails) { if(error)*error=[NSError errorWithDomain:@"test" code:1 userInfo:nil]; return nil; }
                RingRelease *release=[RingRelease new]; release.version=candidate; return release;
            };
            BOOL (^install)(RingRelease *,NSError **)=^BOOL(RingRelease *release,NSError **error) {
                installs++; if(installFails) { if(error)*error=[NSError errorWithDomain:@"test" code:2 userInfo:nil]; return NO; }
                return YES;
            };
            void (^restart)(void)=^{ assert(installs>0); restarts++; };
            assert(RingRunAutomaticUpdateCheck(@"1.0.6",fetch,install,restart,NULL)==RingAutomaticUpdateUnchanged);
            candidate=@"1.0.5";
            assert(RingRunAutomaticUpdateCheck(@"1.0.6",fetch,install,restart,NULL)==RingAutomaticUpdateUnchanged);
            assert(installs==0 && restarts==0);
            candidate=@"1.0.7";
            assert(RingRunAutomaticUpdateCheck(@"1.0.6",fetch,install,restart,NULL)==RingAutomaticUpdateInstalled);
            assert(installs==1 && restarts==1);
            installFails=YES;
            assert(RingRunAutomaticUpdateCheck(@"1.0.6",fetch,install,restart,NULL)==RingAutomaticUpdateFailed);
            assert(installs==2 && restarts==1);
            fetchFails=YES;
            assert(RingRunAutomaticUpdateCheck(@"1.0.6",fetch,install,restart,NULL)==RingAutomaticUpdateFailed);
            assert(installs==2 && restarts==1);
            printf("Automatic updates: newer version installs then restarts; equal/older versions and failures never restart.\n");
            return 0;
        }
        if ([args containsObject:@"--verify-accessibility-notice"]) {
            NSTimeInterval now=2000000000;
            assert(accessibilityNoticeDue(NO,now,0));               // never shown
            assert(!accessibilityNoticeDue(NO,now,now-3600));       // shown an hour ago
            assert(accessibilityNoticeDue(NO,now,now-25*3600));     // shown yesterday
            assert(!accessibilityNoticeDue(YES,now,0));             // permission granted
            NSRunningApplication *front=NSWorkspace.sharedWorkspace.frontmostApplication;
            showAccessibilityNotice();
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
            NSPanel *window=accessibilityNoticeWindow();
            assert(window.isVisible && !window.isKeyWindow);
            NSMutableArray<NSView *> *views=[NSMutableArray arrayWithObject:window.contentView];
            NSMutableArray<NSString *> *buttons=[NSMutableArray array];
            while(views.count) {
                NSView *view=views.lastObject; [views removeLastObject];
                if([view isKindOfClass:NSButton.class]) [buttons addObject:((NSButton *)view).title];
                [views addObjectsFromArray:view.subviews];
            }
            assert([buttons containsObject:@"Open Settings"] && [buttons containsObject:@"Later"]);
            // The app in front keeps focus while the notice is up.
            assert(!front || NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier==front.processIdentifier);
            [window orderOut:nil];
            printf("Accessibility notice: once a day without permission, Open Settings and Later, focus stays with the front app.\n");
            return 0;
        }
        if ([args containsObject:@"--verify-settings"]) {
            g_settingsMenu=[SettingsMenu new];
            raiseSettingsWindow();
            assert(settingsEntryIfVisible()!=nil); // Closed settings can open from a shortcut.
            NSWindow *settings=[g_settingsMenu valueForKey:@"window"];
            NSMutableArray<NSView *> *views=[NSMutableArray arrayWithObject:settings.contentView];
            BOOL versionVisible=NO, logsVisible=NO, quitVisible=NO, ringVisible=NO;
            NSButton *mouse=nil, *quit=nil;
            while(views.count) {
                NSView *view=views.lastObject; [views removeLastObject];
                if([view isKindOfClass:NSButton.class]) {
                    NSString *title=((NSButton *)view).title;
                    assert(![title hasPrefix:@"Update"]);
                    if([title isEqualToString:@"Logs"]) logsVisible=YES;
                    if([title isEqualToString:@"Quit"]) { quitVisible=YES; quit=(NSButton *)view; }
                    if([title isEqualToString:@"Record mouse button"] || [title hasPrefix:@"Mouse:"] || [title hasPrefix:@"Press a mouse"]) mouse=(NSButton *)view;
                    if([title isEqualToString:@"Ring"]) ringVisible=YES;
                }
                if([view isKindOfClass:NSTextField.class] && [((NSTextField *)view).stringValue hasPrefix:@"Version "]) versionVisible=YES;
                [views addObjectsFromArray:view.subviews];
            }
            assert(!versionVisible && !logsVisible && quitVisible && ringVisible);
            assert(mouse && quit && mouse.superview==quit.superview);

            raiseSettingsWindow();
            assert(settingsEntryIfVisible()!=nil); // Repeated picks must not toggle it closed.
            [settings performClose:nil];
            assert(settingsEntryIfVisible()==nil);
            raiseSettingsWindow();
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
            assert(settingsEntryIfVisible()!=nil);
            // Opening the window must not leave Titles (or any row) as first responder.
            assert(![settings.firstResponder isKindOfClass:NSButton.class]);
            NSRunningApplication *target=[NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.google.Chrome"].firstObject;
            if(target) {
                // Pick another app immediately after opening settings, before
                // its deferred activation fires; focus must stay with the pick.
                [settings performClose:nil];
                raiseSettingsWindow();
                yieldSettingsFocus();
                activateApplication(target);
                [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.3]];
                assert(NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier==target.processIdentifier);
                assert(settingsEntryIfVisible()!=nil);
            }
            [settings performClose:nil];
            printf("Settings: open, repeat, reopen and immediate switch to Chrome with settings still visible pass.\n");
            return 0;
        }
        if ([args containsObject:@"--grid"]) atomic_store(&g_settingRingLayout,false);
        if ([args containsObject:@"--no-titles"]) atomic_store(&g_settingCardTitles,CardTitlesNone);
        if ([args containsObject:@"--no-thumbnails"]) atomic_store(&g_settingThumbnails,false);
        CGFloat width=argument(@"--width") ? argument(@"--width").doubleValue : 1100;
        CGFloat height=argument(@"--height") ? argument(@"--height").doubleValue : width/1.6;
        LayoutPreview *preview=[LayoutPreview new];
        NSString *referencePath=argument(@"--reference") ?: [NSBundle.mainBundle pathForResource:@"layout-reference" ofType:@"png"];
        if (referencePath) preview.reference=[[NSImage alloc] initWithContentsOfFile:referencePath];
        preview.window=[[NSWindow alloc] initWithContentRect:NSMakeRect(80,70,width,height+88)
            styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskResizable
            backing:NSBackingStoreBuffered defer:NO];
        preview.window.title=@"Touchpad Switcher: pregled rasporeda";
        preview.window.delegate=preview;
        preview.window.minSize=NSMakeSize(800,600);
        preview.ring=[[PreviewRingView alloc] initWithFrame:NSMakeRect(0,0,width,height)];
        preview.ring.wantsLayer=YES;
        preview.ring.layer.backgroundColor=[NSColor colorWithCalibratedWhite:0.065 alpha:1].CGColor;
        [preview.window.contentView addSubview:preview.ring];
        NSStackView *controls=[NSStackView stackViewWithViews:@[]];
        controls.orientation=NSUserInterfaceLayoutOrientationHorizontal;
        controls.spacing=16;
        controls.frame=NSMakeRect(20,height+25,width-40,30);
        controls.autoresizingMask=NSViewWidthSizable|NSViewMinYMargin;
        preview.countControl=[NSSegmentedControl segmentedControlWithLabels:@[@"3",@"4",@"5",@"6",@"7",@"8",@"12"]
            trackingMode:NSSegmentSwitchTrackingSelectOne target:preview action:@selector(countChanged:)];
        preview.countControl.selectedSegment=2;
        [controls addArrangedSubview:preview.countControl];
        NSSegmentedControl *ratio=[NSSegmentedControl segmentedControlWithLabels:@[@"16:10",@"16:9",@"4:3"]
            trackingMode:NSSegmentSwitchTrackingSelectOne target:preview action:@selector(ratioChanged:)];
        ratio.selectedSegment=0;
        [controls addArrangedSubview:ratio];
        preview.selection=[NSSlider sliderWithValue:0 minValue:0 maxValue:5 target:preview action:@selector(choose:)];
        [preview.selection.widthAnchor constraintEqualToConstant:150].active=YES;
        [controls addArrangedSubview:preview.selection];
        preview.selectionLabel=[NSTextField labelWithString:@"Bez izbora"];
        [preview.selectionLabel.widthAnchor constraintEqualToConstant:80].active=YES;
        [controls addArrangedSubview:preview.selectionLabel];
        preview.guides=[NSButton checkboxWithTitle:@"Prsten i uglovi" target:preview action:@selector(toggleGuides:)];
        preview.guides.state=NSControlStateValueOn;
        preview.ring.showGuides=YES;
        [controls addArrangedSubview:preview.guides];
        [preview.window.contentView addSubview:controls];
        preview.shapeControl=[NSSegmentedControl segmentedControlWithLabels:@[@"Horizontalni",@"Uspravni",@"Mešoviti"]
            trackingMode:NSSegmentSwitchTrackingSelectOne target:preview action:@selector(shapeChanged:)];
        preview.shapeControl.frame=NSMakeRect(20,height+58,340,24);
        preview.shapeControl.autoresizingMask=NSViewMinYMargin;
        NSString *shape=argument(@"--shape");
        preview.shapeControl.selectedSegment=[shape isEqualToString:@"portrait"] ? 1 : ([shape isEqualToString:@"mixed"] ? 2 : 0);
        [preview.window.contentView addSubview:preview.shapeControl];
        __weak LayoutPreview *weakPreview=preview;
        preview.ring.selectionChanged=^(NSInteger selection) {
            weakPreview.selection.doubleValue=selection+1;
            weakPreview.selectionLabel.stringValue=selection<0?@"Bez izbora":[NSString stringWithFormat:@"Izbor: %ld",selection+1];
        };
        [preview rebuild:argument(@"--count") ? argument(@"--count").integerValue : 5];
        if ([args containsObject:@"--shortcuts"]) {
            preview.ring.entries=shortcutSectionEntries();
            preview.ring.layoutEntries=nil;
            [preview.ring updateCardLayersAnimated:NO refreshContents:YES];
            [preview.ring updateHubAnimated:NO];
        }
        preview.ring.selectedIndex=argument(@"--selected") ? argument(@"--selected").integerValue : -1;
        if ([args containsObject:@"--verify-logs"]) { verifyDiagnosticLogging(); return 0; }
        if ([args containsObject:@"--verify-input"]) { verifyInputLifecycle(preview); return 0; }
        if ([args containsObject:@"--verify"]) { verifyPreview(preview); return 0; }
        if ([args containsObject:@"--grid"]) {
            preview.ring.layer.backgroundColor=NSColor.clearColor.CGColor;
            SectorGlowView *glow=[[SectorGlowView alloc] initWithFrame:preview.ring.bounds];
            [preview.window.contentView addSubview:glow positioned:NSWindowBelow relativeTo:preview.ring];
            preview.ring.glowView=glow;
            double x=argument(@"--cursor-x") ? argument(@"--cursor-x").doubleValue : 0;
            double y=argument(@"--cursor-y") ? argument(@"--cursor-y").doubleValue : 0;
            preview.ring.selectedIndex=gridIndexAt(x,y,(NSInteger)preview.ring.entries.count);
            [preview.ring movePointerTo:NSMakePoint(x,y)];
            [glow stepBlobAtTime:CACurrentMediaTime()+1 delta:1];
        }
        NSString *output=argument(@"--render");
        if (output) { renderPreview(preview.ring,output); return 0; }
        [preview.window makeKeyAndOrderFront:nil];
        [NSApp activateIgnoringOtherApps:YES];
        [NSApp run];
    }
    return 0;
}
