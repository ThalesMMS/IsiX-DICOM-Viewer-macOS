// Exercise the development viewer through its public Objective-C selectors.
// Use a freshly isolated database and the synthetic series from the driver.
#import <Cocoa/Cocoa.h>
#import <mach/mach.h>
#import <sys/resource.h>

@interface NSObject (WorkspaceProbe)
+ (id)activeLocalDatabase;
+ (id)currentBrowser;
+ (NSArray *)getDisplayed2DViewers;
+ (void)closeAllWindows;
+ (void)saveWindowsState;
+ (void)saveWindowsStateWithDICOMSR:(BOOL)dicom name:(NSString *)name;
- (NSArray *)objectsForEntity:(id)entity;
- (id)entityForName:(NSString *)name;
- (id)loadSeries:(id)series :(id)viewer :(BOOL)firstViewer keyImagesOnly:(BOOL)keyImages;
- (void)databaseOpenStudy:(id)study;
- (void)databaseOpenStudy:(id)study withProtocol:(NSDictionary *)options;
- (BOOL)isEverythingLoaded;
- (void)cancelOpeningScaleToFit;
- (NSArray *)fileList;
- (void)setImage:(id)item;
- (void)setXFlipped:(BOOL)value;
- (void)setYFlipped:(BOOL)value;
- (void)setScaleValue:(float)value;
- (id)curDCM;
- (float *)fImage;
- (NSArray *)pixList;
- (NSArray *)sortedImages;
- (NSArray *)allWindowsStateSRSeries;
- (NSString *)completePathWithNoDownloadAndLocalOnly;
- (instancetype)initWithContentsOfFile:(NSString *)path;
- (NSData *)dataEncapsulated;
- (id)openViewerFromImages:(NSArray *)images movie:(BOOL)movie viewer:(id)viewer keyImagesOnly:(BOOL)keyImages;
- (void)setMovieIndex:(short)index;
- (short)curMovieIndex;
- (short)maxMovieIndex;
- (id)openMPRViewer;
- (id)openVRViewerForMode:(NSString *)mode;
+ (id)currentQueryController;
- (instancetype)initAutoQuery:(BOOL)value;
- (void)refreshSources;
- (NSArray *)queryPatientID:(NSString *)patient;
- (NSOutlineView *)outlineView;
- (void)retrieveAndView:(id)sender;
- (id)stateForStudyUID:(NSString *)study seriesUID:(NSString *)series;
- (void)exportDICOMFile:(id)sender;
- (void)displaySUV:(id)sender;
- (void)updateSUVValues:(id)sender;
- (id)cellAtIndex:(NSInteger)index;
- (void)endDisplaySUV:(id)sender;
- (void)convertPETtoSUV;
- (void)revertSeries:(id)sender;
- (float)getSUV;
- (float)getBlendedSUV;
- (void)setWLWW:(float)level :(float)width;
- (void)ApplyCLUTString:(NSString *)title;
- (void)ApplyOpacityString:(NSString *)title;
- (void)ActivateBlending:(id)viewer;
- (id)blendingView;
- (id)horosMakeROI:(int)type;
- (void)setROIRect:(NSRect)rect;
- (void)computeROI:(id)roi :(float *)mean :(float *)total :(float *)dev :(float *)low :(float *)high;
+ (uint64_t)decodedFrameCount;
+ (id)shared;
- (BOOL)beginStudyUID:(NSString *)study seriesUID:(NSString *)series at:(double)now;
- (void)viewerOpenedForStudyUID:(NSString *)study seriesUID:(NSString *)series localCount:(NSInteger)localCount at:(double)now;
- (void)transferEndedForStudyUID:(NSString *)study seriesUID:(NSString *)series cancelled:(BOOL)cancelled
    received:(NSInteger)received expected:(NSInteger)expected failed:(NSInteger)failed inventoryConfirmed:(BOOL)confirmed
    localCount:(NSInteger)localCount at:(double)now;
@end

static NSButton *button(NSView *view, SEL action, NSString *title, NSMutableDictionary *report) {
    if ([view isKindOfClass:NSButton.class] && [(NSButton *)view action] == NSSelectorFromString(@"restoreLayout:")) {
        report[[NSString stringWithFormat:@"card-%ld", (long)[(NSButton *)view tag]]] = view.toolTip ?: @"";
    }
    if ([view isKindOfClass:NSButton.class] && [(NSButton *)view action] == action &&
        (!title || [view.toolTip isEqual:title])) return (NSButton *)view;
    for (NSView *child in view.subviews) {
        NSButton *found = button(child, action, title, report);
        if (found) return found;
    }
    return nil;
}

static NSTextView *accessory(NSView *view) {
    if ([view isKindOfClass:NSScrollView.class]) {
        id document = [(NSScrollView *)view documentView];
        if ([document isKindOfClass:NSTextView.class]) return document;
    }
    for (NSView *child in view.subviews) {
        NSTextView *found = accessory(child);
        if (found) return found;
    }
    return nil;
}

static void revealStudies(NSOutlineView *outline, NSMutableDictionary *report) {
    NSWindow *window = outline.window;
    [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:outline];
    if (NSIsEmptyRect(outline.visibleRect) && window.screen) {
        [window setFrame:NSInsetRect(window.screen.visibleFrame, 16, 16) display:YES];
    }
    NSMutableArray<NSView *> *parents = [NSMutableArray array];
    for (NSView *view = outline; view; view = view.superview) [parents addObject:view];
    for (NSView *view in parents.reverseObjectEnumerator) {
        if (![view.superview isKindOfClass:NSSplitView.class]) continue;
        NSSplitView *split = (NSSplitView *)view.superview;
        if (view.hidden || [split isSubviewCollapsed:view] || NSIsEmptyRect(view.frame)) {
            view.hidden = NO;
            [split setPosition:split.vertical ? NSMidX(split.bounds) : NSMidY(split.bounds) ofDividerAtIndex:0];
            [split adjustSubviews];
        }
    }
    [window.contentView layoutSubtreeIfNeeded];
    NSMutableArray *geometry = [NSMutableArray array];
    for (NSView *view in parents) [geometry addObject:@[NSStringFromClass(view.class), NSStringFromRect(view.frame), @(view.hidden)]];
    report[@"geometry"] = geometry;
}

static NSDictionary *snapshot(id viewer) {
    id image = [viewer valueForKey:@"imageView"];
    NSInteger index = [[image valueForKey:@"curImage"] integerValue];
    NSArray *files = [viewer fileList];
    if (index < 0 || index >= (NSInteger)files.count) return @{};
    id file = files[index];
    float *pixels = [[image curDCM] fImage];
    return @{@"sop": [file valueForKey:@"sopInstanceUID"] ?: @"",
             @"frame": [file valueForKey:@"frameID"] ?: @0,
             @"series": [file valueForKeyPath:@"series.seriesDICOMUID"] ?: @"",
             @"pixel": pixels ? @(pixels[0]) : @-1,
             @"phase": @([viewer curMovieIndex]), @"phases": @([viewer maxMovieIndex]),
             @"index": @(index), @"count": @(files.count),
             @"x": [image valueForKey:@"xFlipped"], @"y": [image valueForKey:@"yFlipped"],
             @"zoom": [image valueForKey:@"scaleValue"]};
}

static uint64_t resident(void) {
    mach_task_basic_info_data_t info;
    mach_msg_type_number_t size = MACH_TASK_BASIC_INFO_COUNT;
    return task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &size) == KERN_SUCCESS ? info.resident_size : 0;
}

static NSNumber *mean(id viewer, id pix) {
    id roi = [viewer horosMakeROI:6];
    [roi setROIRect:NSMakeRect(30, 28, 10, 10)];
    float average = 0, total, deviation, low, high;
    [pix computeROI:roi :&average :&total :&deviation :&low :&high];
    return @(average);
}

// The same query window entry points as exercise-native-retrieve-viewing.
static void peer(NSString *root, NSDictionary *manifest) {
    NSMutableDictionary *report = [NSMutableDictionary dictionary];
    __block id query = nil, viewer = nil, mpr = nil, vr = nil;
    __block NSInteger step = 0;
    __block double deadline = NSDate.timeIntervalSinceReferenceDate + 40;
    Class viewers = NSClassFromString(@"ViewerController");
    [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *timer) {
        @try {
            if (NSDate.timeIntervalSinceReferenceDate > deadline) {
                report[@"timeout"] = @(step);
                [timer invalidate];
            } else {
                NSWindow *m = [mpr valueForKey:@"window"], *v = [vr valueForKey:@"window"];
                NSArray *status = @[m.subtitle ?: @"", v.subtitle ?: @""];
                NSArray *all = [viewers getDisplayed2DViewers];
                switch (step) {
                    case 0: {
                        query = [NSClassFromString(@"QueryController") currentQueryController];
                        if (!query) query = [[NSClassFromString(@"QueryController") alloc] initAutoQuery:NO];
                        [query showWindow:nil];
                        [query refreshSources];
                        NSMutableArray *sources = [query valueForKey:@"sourcesArray"];
                        NSMutableDictionary *target = nil;
                        for (NSMutableDictionary *item in sources) {
                            NSDictionary *server = item[@"server"];
                            if ([server[@"Address"] isEqual:@"127.0.0.1"] &&
                                [server[@"AETitle"] isEqual:@"CGETFIX"] &&
                                [server[@"Port"] integerValue] == [manifest[@"port"] integerValue]) target = item;
                        }
                        if (!target) {
                            report[@"exception"] = @"Missing loopback source";
                            [timer invalidate];
                            break;
                        }
                        [sources setArray:@[target]];
                        target[@"activated"] = @YES;
                        NSArray *results = [query queryPatientID:@"CGET-27"];
                        report[@"query"] = @(results.count);
                        break;
                    }
                    case 1: {
                        NSOutlineView *outline = [query outlineView];
                        if (outline.numberOfRows != 1) return;
                        [outline selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
                        [query retrieveAndView:nil];
                        break;
                    }
                    case 2:
                        viewer = all.firstObject;
                        if ([viewer fileList].count != 16 || ![viewer isEverythingLoaded]) return;
                        [viewer setImage:[viewer fileList][7]];
                        report[@"partial"] = snapshot(viewer);
                        mpr = [viewer openMPRViewer];
                        vr = [viewer openVRViewerForMode:@"VR"];
                        [vr showWindow:nil];
                        break;
                    case 3:
                        report[@"receiving"] = status;
                        [@"ready" writeToFile:[root stringByAppendingPathComponent:@"continue"] atomically:YES
                                      encoding:NSUTF8StringEncoding error:nil];
                        break;
                    case 4: {
                        report[@"old"] = status;
                        if (![m.subtitle containsString:@"changed"] || ![v.subtitle containsString:@"changed"]) return;
                        [mpr close];
                        [vr close];
                        mpr = vr = nil;
                        break;
                    }
                    case 5: {
                        viewer = all.firstObject;
                        report[@"available"] = @([viewer fileList].count);
                        id state = [[NSClassFromString(@"HorosRetrieveViewing") shared] stateForStudyUID:manifest[@"study"] seriesUID:manifest[@"series"]];
                        if (state) report[@"confirmed"] = [state valueForKey:@"inventoryConfirmed"];
                        if ([viewer fileList].count != 32 || ![viewer isEverythingLoaded] || ![report[@"confirmed"] boolValue]) return;
                        report[@"full"] = snapshot(viewer);
                        NSMutableDictionary *pixels = [NSMutableDictionary dictionary];
                        for (NSUInteger i = 0; i < [viewer fileList].count; i++) {
                            NSString *sop = [[viewer fileList][i] valueForKey:@"sopInstanceUID"];
                            pixels[sop] = @([[viewer pixList][i] fImage][0]);
                        }
                        report[@"pixels"] = pixels;
                        mpr = [viewer openMPRViewer];
                        vr = [viewer openVRViewerForMode:@"VR"];
                        [vr showWindow:nil];
                        break;
                    }
                    case 6:
                        report[@"fresh"] = status;
                        [timer invalidate];
                        break;
                }
                step++;
                deadline = NSDate.timeIntervalSinceReferenceDate + 15;
            }
        } @catch (NSException *exception) {
            report[@"exception"] = exception.name;
            report[@"step"] = @(step);
            [timer invalidate];
        }
        if (!timer.valid) {
            NSData *data = [NSJSONSerialization dataWithJSONObject:report options:0 error:nil];
            [data writeToFile:[root stringByAppendingPathComponent:@"results.json"] atomically:YES];
        }
    }];
}

static NSNumber *finiteValue(float sample) {
    return isfinite(sample) ? @(sample) : @(-999999);
}

static void suv(NSString *root, NSDictionary *manifest) {
    NSMutableDictionary *report = [NSMutableDictionary dictionary];
    __block id pet = nil, ct = nil, emission = nil, anatomy = nil;
    __block int step = 0;
    __block double deadline = NSDate.timeIntervalSinceReferenceDate + 50;
    id browser = [NSClassFromString(@"BrowserController") currentBrowser];
    [NSTimer scheduledTimerWithTimeInterval:0.2 repeats:YES block:^(NSTimer *timer) {
        @try {
            if (NSDate.timeIntervalSinceReferenceDate > deadline) {
                report[@"timeout"] = @(step);
                [timer invalidate];
            } else {
                id view = [pet valueForKey:@"imageView"];
                id pix = [view curDCM];
                id base = [ct valueForKey:@"imageView"];
                switch (step) {
                    case 0: {
                        id db = [NSClassFromString(@"DicomDatabase") activeLocalDatabase];
                        for (id candidate in [db objectsForEntity:[db entityForName:@"Series"]]) {
                            NSString *uid = [candidate valueForKey:@"seriesDICOMUID"];
                            if ([uid isEqual:manifest[@"series"]]) emission = candidate;
                            if ([uid isEqual:manifest[@"ct"]]) anatomy = candidate;
                        }
                        if ([[emission valueForKey:@"images"] count] != 16 || [[anatomy valueForKey:@"images"] count] != 16) return;
                        pet = [browser loadSeries:emission :nil :YES keyImagesOnly:NO];
                        break;
                    }
                    case 1: {
                        if (![pet isEverythingLoaded]) return;
                        report[@"count"] = @([pet pixList].count);
                        report[@"raw"] = @([pix fImage][48*96+48]);
                        report[@"correctedDose"] = [pix valueForKey:@"radionuclideTotalDoseCorrected"];
                        report[@"hasSUV"] = [pix valueForKey:@"hasSUV"];
                        [view setValue:report[@"raw"] forKey:@"horos_pixelMouseValue"];
                        report[@"cursor"] = finiteValue([view getSUV]);
                        if (![report[@"hasSUV"] boolValue]) { [timer invalidate]; break; }
                        [pet displaySUV:nil];
                        break;
                    }
                    case 2: {
                        NSWindow *sheet = [pet valueForKey:@"displaySUVWindow"];
                        id form = [pet valueForKey:@"suvForm"];
                        report[@"formConnected"] = @(form != nil);
                        report[@"panelConnected"] = @(sheet != nil);
                        if (!sheet) return;
                        report[@"reference"] = sheet.subtitle ?: @"";
                        report[@"sheetVisible"] = @(sheet.visible);
                        [[form cellAtIndex:0] setStringValue:@"80"];
                        [[form cellAtIndex:1] setStringValue:@"185"];
                        [pet updateSUVValues:nil];
                        report[@"editedReference"] = sheet.subtitle ?: @"";
                        NSButton *cancel = [[NSButton alloc] init];
                        cancel.tag = 0;
                        [pet endDisplaySUV:cancel];
                        break;
                    }
                    case 3:
                        if ([(NSWindow *)[pet valueForKey:@"displaySUVWindow"] sheetParent]) return;
                        report[@"cancelledWeight"] = [pix valueForKey:@"patientsWeight"];
                        report[@"cancelledDose"] = [pix valueForKey:@"radionuclideTotalDose"];
                        [pet convertPETtoSUV];
                        report[@"first"] = @([pix fImage][48*96+48]);
                        report[@"negative"] = @([pix fImage][0]);
                        [pet convertPETtoSUV];
                        report[@"second"] = @([pix fImage][48*96+48]);
                        report[@"roi"] = mean(pet, pix);
                        [view setWLWW:3 :6];
                        [pet ApplyCLUTString:@"B/W Inverse"];
                        [pet ApplyOpacityString:@"Logarithmic Table"];
                        report[@"styled"] = mean(pet, pix);
                        ct = [browser loadSeries:anatomy :nil :NO keyImagesOnly:NO];
                        break;
                    case 4:
                        if (![ct isEverythingLoaded]) return;
                        [ct ActivateBlending:pet];
                        break;
                    case 5: {
                        id fused = [[base blendingView] curDCM];
                        if (!fused) return;
                        [base setValue:@([fused fImage][48*96+48]) forKey:@"horos_blendingPixelMouseValue"];
                        report[@"blended"] = finiteValue([base getBlendedSUV]);
                        report[@"fusionROI"] = mean(ct, fused);
                        [ct ActivateBlending:nil];
                        [pet revertSeries:pet];
                        break;
                    }
                    case 6:
                        if (![pet isEverythingLoaded]) return;
                        report[@"restored"] = @([pix fImage][48*96+48]);
                        [pet convertPETtoSUV];
                        report[@"reconverted"] = @([pix fImage][48*96+48]);
                        [pet revertSeries:pet];
                        break;
                    case 7:
                        if (![pet isEverythingLoaded]) return;
                        [pet displaySUV:nil];
                        break;
                    case 8: {
                        id form = [pet valueForKey:@"suvForm"];
                        [[form cellAtIndex:0] setStringValue:@"80"];
                        [[form cellAtIndex:1] setStringValue:@"185"];
                        [[pet valueForKey:@"suvConversion"] selectCellWithTag:1];
                        NSButton *apply = [[NSButton alloc] init];
                        apply.tag = 1;
                        [pet endDisplaySUV:apply];
                        break;
                    }
                    case 9:
                        if (![pet isEverythingLoaded]) return;
                        report[@"editedValue"] = @([pix fImage][48*96+48]);
                        report[@"editedWeight"] = [pix valueForKey:@"patientsWeight"];
                        report[@"editedDose"] = [pix valueForKey:@"radionuclideTotalDose"];
                        [pet displaySUV:nil];
                        break;
                    case 10: {
                        NSButton *apply = [[NSButton alloc] init];
                        apply.tag = 1;
                        [pet endDisplaySUV:apply];
                        break;
                    }
                    case 11:
                        if (![pet isEverythingLoaded]) return;
                        report[@"reappliedValue"] = @([pix fImage][48*96+48]);
                        report[@"reappliedWeight"] = [pix valueForKey:@"patientsWeight"];
                        report[@"reappliedDose"] = [pix valueForKey:@"radionuclideTotalDose"];
                        [pet displaySUV:nil];
                        break;
                    case 12: {
                        [[[pet valueForKey:@"suvForm"] cellAtIndex:0] setStringValue:@"75"];
                        NSButton *apply = [[NSButton alloc] init];
                        apply.tag = 1;
                        [pet endDisplaySUV:apply];
                        break;
                    }
                    case 13:
                        if (![pet isEverythingLoaded]) return;
                        report[@"weightOnlyValue"] = @([pix fImage][48*96+48]);
                        report[@"weightOnlyDose"] = [pix valueForKey:@"radionuclideTotalDose"];
                        [timer invalidate];
                        break;
                }
                step++;
                deadline = NSDate.timeIntervalSinceReferenceDate + 10;
            }
        } @catch (NSException *exception) {
            report[@"exception"] = exception.name;
            report[@"step"] = @(step);
            [timer invalidate];
        }
        if (!timer.valid) {
            NSData *data = [NSJSONSerialization dataWithJSONObject:report options:0 error:nil];
            [data writeToFile:[root stringByAppendingPathComponent:@"results.json"] atomically:YES];
        }
    }];
}

static void progressive(NSString *root, NSDictionary *manifest) {
    NSMutableDictionary *report = [NSMutableDictionary dictionary];
    NSMutableArray *batches = [NSMutableArray array];
    report[@"batches"] = batches;
    __block id series = nil, viewer = nil, mpr = nil, vr = nil;
    __block int step = 0, batch = 0;
    __block uint64_t decoded;
    __block double delivered, imported, published, deadline = NSDate.timeIntervalSinceReferenceDate + 65;
    NSString *study = manifest[@"study"], *uid = manifest[@"series"];
    id browser = [NSClassFromString(@"BrowserController") currentBrowser];
    id state = [NSClassFromString(@"HorosRetrieveViewing") shared];
    Class pix = NSClassFromString(@"DCMPix");
    [NSTimer scheduledTimerWithTimeInterval:0.01 repeats:YES block:^(NSTimer *timer) {
        @try {
            double now = NSDate.timeIntervalSinceReferenceDate;
            if (now > deadline) {
                report[@"timeout"] = @(step);
                [timer invalidate];
            } else {
                NSInteger expected = (batch+1)*16;
                NSWindow *m = [mpr valueForKey:@"window"], *v = [vr valueForKey:@"window"];
                NSArray *status = @[m.subtitle ?: @"", v.subtitle ?: @""];
                switch (step) {
                    case 0: {
                        decoded = [pix decodedFrameCount];
                        if (!batch) report[@"beforeBytes"] = @(resident());
                        [@"ready" writeToFile:[root stringByAppendingPathComponent:[NSString stringWithFormat:@"need-%d", batch]]
                                    atomically:YES encoding:NSUTF8StringEncoding error:nil];
                        break;
                    }
                    case 1: {
                        NSString *file = [root stringByAppendingPathComponent:[NSString stringWithFormat:@"ready-%d", batch]];
                        delivered = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil].doubleValue;
                        if (delivered == 0) return;
                        break;
                    }
                    case 2: {
                        if (!series) {
                            id db = [NSClassFromString(@"DicomDatabase") activeLocalDatabase];
                            for (id candidate in [db objectsForEntity:[db entityForName:@"Series"]]) {
                                if ([[candidate valueForKey:@"seriesDICOMUID"] isEqual:uid]) series = candidate;
                            }
                        }
                        if ([[series valueForKey:@"images"] count] < expected) return;
                        imported = NSDate.date.timeIntervalSince1970;
                        if (!viewer) viewer = [browser loadSeries:series :nil :YES keyImagesOnly:NO];
                        break;
                    }
                    case 3:
                        if ([viewer fileList].count != expected) return;
                        published = NSDate.date.timeIntervalSince1970;
                        break;
                    case 4: {
                        if (![viewer isEverythingLoaded]) return;
                        double loaded = NSDate.date.timeIntervalSince1970;
                        if (!batch) [viewer setImage:[viewer fileList][7]];
                        NSMutableDictionary *row = [snapshot(viewer) mutableCopy];
                        row[@"decodeDelta"] = @([pix decodedFrameCount] - decoded);
                        row[@"importMs"] = @((imported-delivered)*1000);
                        row[@"publishMs"] = @((published-imported)*1000);
                        row[@"loadedMs"] = @((loaded-published)*1000);
                        row[@"residentBytes"] = @(resident());
                        [batches addObject:row];
                        if (++batch < 4) { step = 0; return; }
                        NSMutableDictionary *pixels = [NSMutableDictionary dictionary];
                        for (NSUInteger index = 0; index < [viewer fileList].count; index++) {
                            NSString *sop = [[viewer fileList][index] valueForKey:@"sopInstanceUID"];
                            float *data = [[viewer pixList][index] fImage];
                            pixels[sop] = data ? @(data[0]) : @-1;
                        }
                        report[@"pixels"] = pixels;
                        struct rusage usage;
                        getrusage(RUSAGE_SELF, &usage);
                        report[@"peakBeforeReconstructionBytes"] = @(usage.ru_maxrss);
                        [state beginStudyUID:study seriesUID:uid at:now];
                        [state viewerOpenedForStudyUID:study seriesUID:uid localCount:64 at:now];
                        mpr = [viewer openMPRViewer];
                        vr = [viewer openVRViewerForMode:@"VR"];
                        [vr showWindow:nil];
                        break;
                    }
                    case 5:
                        report[@"receiving"] = status;
                        if ([m.subtitle containsString:@"receiving"]) [mpr exportDICOMFile:nil];
                        if ([v.subtitle containsString:@"receiving"]) [vr exportDICOMFile:nil];
                        break;
                    case 6:
                        if ((!m.attachedSheet || !v.attachedSheet) && now < deadline-1) return;
                        report[@"blockMPR"] = @(m.attachedSheet != nil);
                        report[@"blockVR"] = @(v.attachedSheet != nil);
                        if (m.attachedSheet) [m endSheet:m.attachedSheet];
                        if (v.attachedSheet) [v endSheet:v.attachedSheet];
                        [state transferEndedForStudyUID:study seriesUID:uid cancelled:YES received:64 expected:80 failed:0
                                     inventoryConfirmed:NO localCount:64 at:now];
                        break;
                    case 7:
                    case 8:
                    case 9: {
                        NSString *key = @[@"interrupted", @"unverified", @"complete"][step-7];
                        report[key] = status;
                        NSString *term = step == 9 ? @"confirmed" : key;
                        if (![m.subtitle containsString:term] || ![v.subtitle containsString:term]) return;
                        if (step < 9) {
                            [state beginStudyUID:study seriesUID:uid at:now];
                            [state viewerOpenedForStudyUID:study seriesUID:uid localCount:64 at:now];
                            [state transferEndedForStudyUID:study seriesUID:uid cancelled:NO received:64 expected:64 failed:0
                                         inventoryConfirmed:step == 8 localCount:64 at:now];
                        } else {
                            NSString *path = [[viewer fileList].firstObject valueForKey:@"completePath"];
                            if ([path.stringByResolvingSymlinksInPath hasPrefix:[root.stringByResolvingSymlinksInPath stringByAppendingString:@"/"]]) {
                                NSData *original = [NSData dataWithContentsOfFile:path];
                                report[@"replaced"] = @([original writeToFile:path atomically:YES]);
                            }
                            [NSNotificationCenter.defaultCenter postNotificationName:@"HorosRetrieveViewingStateDidChange" object:study];
                        }
                        break;
                    }
                    case 10:
                        report[@"stale"] = status;
                        if (![m.subtitle containsString:@"changed"] || ![v.subtitle containsString:@"changed"]) return;
                        [vr close];
                        [mpr close];
                        [NSClassFromString(@"ViewerController") closeAllWindows];
                        break;
                    case 11:
                        if ([NSClassFromString(@"ViewerController") getDisplayed2DViewers].count) return;
                        report[@"afterBytes"] = @(resident());
                        [timer invalidate];
                        break;
                }
                step++;
                deadline = now + (step < 5 ? 28 : 6);
            }
        } @catch (NSException *exception) {
            report[@"exception"] = exception.name;
            report[@"step"] = @(step);
            [timer invalidate];
        }
        if (!timer.valid) {
            NSData *data = [NSJSONSerialization dataWithJSONObject:report options:0 error:nil];
            [data writeToFile:[root stringByAppendingPathComponent:@"results.json"] atomically:YES];
        }
    }];
}

static void run(NSString *root) {
    NSDictionary *manifest = [NSDictionary dictionaryWithContentsOfFile:[root stringByAppendingPathComponent:@"fixture.plist"]];
    if (!manifest) return;
    if (manifest[@"progressive"]) { progressive(root, manifest); return; }
    if (manifest[@"suv"]) { suv(root, manifest); return; }
    if (manifest[@"peer"]) { peer(root, manifest); return; }
    NSMutableDictionary *report = [NSMutableDictionary dictionary];
    __block NSInteger step = 0;
    __block id series = nil, study = nil, other = nil;
    __block NSData *saved;
    __block NSDictionary *options;
    __block NSDictionary *previous;
    __block NSButton *cancelledPreview;
    __block BOOL located = NO;
    __block int attempts = 0;
    __block NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + 120;
    Class viewers = NSClassFromString(@"ViewerController");
    id browser = [NSClassFromString(@"BrowserController") currentBrowser];
    [NSTimer scheduledTimerWithTimeInterval:0.2 repeats:YES block:^(NSTimer *timer) {
        @try {
            if (NSProcessInfo.processInfo.systemUptime > deadline) {
                report[@"timeout"] = @(step);
                [timer invalidate];
            } else {
                NSArray *all = [viewers getDisplayed2DViewers];
                id viewer = all.firstObject;
                switch (step) {
                    case 0: {
                        id db = [NSClassFromString(@"DicomDatabase") activeLocalDatabase];
                        for (id candidate in [db objectsForEntity:[db entityForName:@"Series"]]) {
                            if ([[candidate valueForKey:@"seriesDICOMUID"] isEqual:manifest[@"series"]]) series = candidate;
                            if ([[candidate valueForKey:@"seriesDICOMUID"] isEqual:manifest[@"movie"]]) other = candidate;
                        }
                        if ([[series valueForKey:@"images"] count] != 2) return;
                        study = [series valueForKey:@"study"];
                        if (manifest[@"movie"]) {
                            if ([[other valueForKey:@"images"] count] != 2) return;
                            [browser openViewerFromImages:@[[other sortedImages], [series sortedImages]] movie:YES viewer:nil keyImagesOnly:NO];
                        } else [browser loadSeries:series :nil :YES keyImagesOnly:NO];
                        break;
                    }
                    case 1: {
                        if (all.count != 1 || ![viewer isEverythingLoaded]) return;
                        if (manifest[@"movie"]) [viewer setMovieIndex:1];
                        for (id image in [viewer fileList]) {
                            if ([[image valueForKey:@"sopInstanceUID"] isEqual:manifest[@"sop"]]) [viewer setImage:image];
                        }
                        [viewer cancelOpeningScaleToFit];
                        [viewer setXFlipped:YES];
                        [viewer setYFlipped:NO];
                        [viewer setScaleValue:1.75f];
                        break;
                    }
                    case 2: {
                        report[@"before"] = snapshot(viewer);
                        if (manifest[@"named"]) [viewers saveWindowsStateWithDICOMSR:YES name:manifest[@"named"]];
                        else [viewers saveWindowsState];
                        saved = [study valueForKey:@"windowsState"];
                        NSArray *entries = saved ? [NSPropertyListSerialization propertyListWithData:saved options:0 format:nil error:nil] : nil;
                        report[@"reference"] = @([entries.firstObject objectForKey:@"imageReference"] != nil);
                        [viewers closeAllWindows];
                        [@"ready" writeToFile:[root stringByAppendingPathComponent:@"saved"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
                        break;
                    }
                    case 3: {
                        if (all.count || [[series valueForKey:@"images"] count] != 3 ||
                            (manifest[@"movie"] && [[other valueForKey:@"images"] count] != 3)) return;
                        [browser databaseOpenStudy:study];
                        break;
                    }
                    case 4:
                        if (all.count != 1 || ![viewer isEverythingLoaded]) return;
                        report[@"menu"] = snapshot(viewer);
                        [viewers closeAllWindows];
                        break;
                    case 5:
                    case 10: {
                        if (all.count) return;
                        if (manifest[@"named"] && ![study allWindowsStateSRSeries].count) return;
                        NSOutlineView *outline = [browser valueForKey:@"databaseOutline"];
                        if (cancelledPreview) {
                            if (!cancelledPreview.enabled) return;
                            report[@"discardedLatePreview"] = @(outline.window.attachedSheet == nil);
                            cancelledPreview = nil;
                        }
                        NSInteger row = [outline rowForItem:study];
                        if (row < 0) return;
                        if (!located) {
                            revealStudies(outline, report);
                            [outline selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
                            [outline scrollRowToVisible:row];
                            located = YES;
                            return;
                        }
                        located = NO;
                        if (manifest[@"named"]) {
                            id archive = [study allWindowsStateSRSeries].lastObject;
                            NSString *path = [archive completePathWithNoDownloadAndLocalOnly];
                            id document = path ? [[NSClassFromString(@"SRAnnotation") alloc] initWithContentsOfFile:path] : nil;
                            NSData *data = [document dataEncapsulated];
                            report[@"namedReadable"] = @([data isEqual:saved]);
                            report[@"namedBytes"] = @(data.length);
                        }
                        report[@"selected"] = @(outline.selectedRow == row);
                        report[@"rowStudy"] = @([outline itemAtRow:row] == study);
                        NSRect rect = [outline rectOfRow:row];
                        report[@"rowRect"] = NSStringFromRect(rect);
                        report[@"visible"] = NSStringFromRect(outline.visibleRect);
                        report[@"active"] = @(NSApp.active);
                        if (attempts == 0) {
                            [outline keyDown:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:NSEventModifierFlagOption
                                                          timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:outline.window.windowNumber
                                                            context:nil characters:@" " charactersIgnoringModifiers:@" " isARepeat:NO keyCode:49]];
                        } else {
                            NSPoint eye = NSMakePoint(NSMaxX(outline.visibleRect) - 14, NSMidY(rect));
                            if ([outline rowAtPoint:eye] != row || [outline itemAtRow:row] != study) return;
                            [outline mouseDown:[NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
                                location:[outline convertPoint:eye toView:nil] modifierFlags:0
                                timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:outline.window.windowNumber
                                context:nil eventNumber:1 clickCount:1 pressure:1]];
                        }
                        report[@"browserVisible"] = @(outline.window.visible);
                        NSMutableArray *windows = [NSMutableArray array];
                        for (NSWindow *window in NSApp.windows) {
                            button(window.contentView, NULL, @"", report);
                            if (window.visible) [windows addObject:NSStringFromClass(window.class)];
                        }
                        report[@"visibleWindows"] = windows;
                        break;
                    }
                    case 6:
                    case 11: {
                        for (NSWindow *window in NSApp.windows) {
                            NSButton *restore = button(window.contentView, NSSelectorFromString(step == 6 ? @"restoreLayout:" : @"previewProtocol:"),
                                                       step == 6 ? manifest[@"named"] : nil, report);
                            if (restore) {
                                attempts = 0;
                                if (step == 6) {
                                    report[@"galleryLabel"] = restore.toolTip ?: @"";
                                    report[@"layoutIndex"] = @(restore.tag);
                                }
                                if (step == 11) previous = [NSUserDefaults.standardUserDefaults dictionaryForKey:@"HANGINGPROTOCOLS"];
                                if (step == 11 && manifest[@"movie"] && !report[@"discardedLatePreview"]) {
                                    cancelledPreview = restore;
                                    // Do both actions in one run-loop turn, before the preview task can publish.
                                    [NSApp sendAction:restore.action to:restore.target from:restore];
                                    NSOutlineView *outline = [browser valueForKey:@"databaseOutline"];
                                    NSInteger row = outline.selectedRow;
                                    [outline deselectAll:nil];
                                    for (NSInteger i = 0; i < outline.numberOfRows; ++i) {
                                        if (i != row && [[outline itemAtRow:i] isKindOfClass:NSClassFromString(@"DicomStudy")]) {
                                            [outline selectRowIndexes:[NSIndexSet indexSetWithIndex:i] byExtendingSelection:NO];
                                            break;
                                        }
                                    }
                                    report[@"changedSelection"] = @(outline.selectedRow != row);
                                    report[@"anotherStudy"] = @(outline.selectedRow != row && outline.selectedRow >= 0);
                                    step = 10;
                                } else {
                                    [restore performClick:nil];
                                    step++;
                                }
                                return;
                            }
                        }
                        if (++attempts == 4 || attempts == 13) step--;
                        return;
                    }
                    case 7: {
                        if (all.count != 1 || ![viewer isEverythingLoaded]) return;
                        report[@"gallery"] = snapshot(viewer);
                        report[@"unchanged"] = @([saved isEqual:[study valueForKey:@"windowsState"]]);
                        [viewers closeAllWindows];
                        break;
                    }
                    case 8: {
                        if (all.count) return;
                        options = manifest[@"protocol"];
                        [browser databaseOpenStudy:study withProtocol:options];
                        break;
                    }
                    case 9:
                    case 15: {
                        if (all.count != 6) return;
                        NSMutableArray *cells = [NSMutableArray array];
                        for (id item in all) {
                            if (![item isEverythingLoaded]) return;
                            [cells addObject:snapshot(item)];
                        }
                        report[step == 9 ? @"cells" : @"metadata"] = cells;
                        if (step == 15 || !manifest[@"metadata"]) [timer invalidate];
                        else [viewers closeAllWindows];
                        break;
                    }
                    case 12:
                    case 13: {
                        NSWindow *sheet = [(NSWindow *)[browser valueForKey:@"window"] attachedSheet];
                        NSTextView *area = accessory(sheet.contentView);
                        if (!area || !area.string.length || area.editable != (step == 13)) return;
                        report[step == 12 ? @"preview" : @"editor"] = area.string;
                        report[@"previewIsReadOnly"] = @(!all.count &&
                            [saved isEqual:[study valueForKey:@"windowsState"]] &&
                            [previous isEqual:[NSUserDefaults.standardUserDefaults dictionaryForKey:@"HANGINGPROTOCOLS"]]);
                        [sheet.sheetParent endSheet:sheet returnCode:NSAlertSecondButtonReturn];
                        break;
                    }
                    case 14: {
                        if ([(NSWindow *)[browser valueForKey:@"window"] attachedSheet]) return;
                        [browser databaseOpenStudy:study withProtocol:manifest[@"metadata"]];
                        break;
                    }
                }
                step++;
                deadline = NSProcessInfo.processInfo.systemUptime + (step >= 10 || manifest[@"named"] || manifest[@"movie"] ? 12 : 45);
            }
        } @catch (NSException *exception) {
            report[@"exception"] = exception.name;
            report[@"step"] = @(step);
            [timer invalidate];
        }
        if (!timer.valid) {
            NSData *result = [NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil];
            [result writeToFile:[root stringByAppendingPathComponent:@"results.json"] atomically:YES];
        }
    }];
}

__attribute__((constructor)) static void observeViewer(void) {
    @autoreleasepool {
        NSString *folder = NSProcessInfo.processInfo.environment[@"ISIX_SYNTHETIC_WORKSPACE"];
        if (!folder) return;
        unsetenv("DYLD_INSERT_LIBRARIES");
        [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil
                    queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) { run(folder); }];
    }
}
