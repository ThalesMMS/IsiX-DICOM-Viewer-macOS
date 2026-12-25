#import <Cocoa/Cocoa.h>

// Invoked only in the private synthetic registration fixture. Exercise AppKit
// actions on the main queue and resolve sheets in the modal run-loop mode.
@interface NSObject (FollowUpTest)
+ (id)activeLocalDatabase;
+ (id)currentBrowser;
+ (NSArray *)getDisplayed2DViewers;
- (id)currentStudy;
- (id)currentSeries;
+ (id)point:(NSPoint)p;
- (NSArray *)objectsForEntity:(id)entity;
- (id)entityForName:(NSString *)name;
- (id)loadSeries:(id)series :(id)viewer :(BOOL)firstViewer keyImagesOnly:(BOOL)keyImages;
- (BOOL)isEverythingLoaded;
- (id)imageView;
- (NSArray *)pixList:(NSInteger)movie;
- (NSArray *)roiList:(NSInteger)movie;
- (void)saveROI:(NSInteger)movie later:(BOOL)later;
- (id)initWithType:(int)tool :(float)dx :(float)dy :(NSPoint)point;
- (void)roiSet:(id)roi;
- (void)setPix:(id)pix;
- (void)setPoints:(NSMutableArray *)points;
- (void)setROIRect:(NSRect)rect;
- (void)compareCTLesions:(id)sender;
- (id)horosGuidedCopyPlanFromViewer:(id)source offsetMM:(NSArray *)offset refusal:(NSString **)why;
- (NSInteger)horosApplyGuidedCopyPlan:(id)plan fromViewer:(id)source;
- (void)undo:(id)sender;
- (BOOL)exportReviewedMeasurementReportToURL:(NSURL *)destination error:(NSError **)error;
- (BOOL)importMeasurementReportFromURL:(NSURL *)source error:(NSError **)error;
- (void)reviewReceived;
- (BOOL)exportGrayscalePresentationStateToURL:(NSURL *)url annotations:(BOOL)annotations error:(NSError **)error;
- (id)applyGrayscaleSoftcopyPresentationStateFromPath:(NSString *)path;
- (void)setIndex:(NSInteger)index;
- (NSInteger)curImage;
- (void)setScaleValue:(float)value;
- (void)setOriginX:(float)x Y:(float)y;
@end

static NSString *root;
static NSDictionary *manifest;
static id earlier, later, ruler, multiframe, multiSeries;
static NSMutableDictionary *results;
static NSMutableArray *jobs;
static NSWindow *panel;

static void mark(NSString *state) {
    results[@"stage"] = state;
    [[NSJSONSerialization dataWithJSONObject:results options:0 error:nil]
        writeToFile:[root stringByAppendingPathComponent:@"result.json"] atomically:YES];
}
static void require(BOOL ok, NSString *message) {
    if (!ok) [NSException raise:@"FollowUpTest" format:@"%@",message];
}
static void after(double t, void (^work)(void)) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, t*NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        @try { work(); }
        @catch(NSException *error) { results[@"error"] = error.reason; mark(@"failed"); }
    });
}
static void next(void) {
    if (!jobs.count) {
        results[@"synchronized"] = @([NSUserDefaults.standardUserDefaults synchronize]);
        mark(@"done");
        return;
    }
    void (^work)(void) = jobs.firstObject;
    [jobs removeObjectAtIndex:0];
    after(0.4, ^{work(); next();});
}
static void add(NSString *state, void (^work)(void)) {
    [jobs addObject:^{mark(state); work();}];
}
static NSArray *controls(NSView *view) {
    NSMutableArray *all = [NSMutableArray array];
    for (NSView *child in view.subviews) {
        [all addObject:child];
        [all addObjectsFromArray:controls(child)];
    }
    return all;
}
static id field(NSString *key) {
    for (NSView *view in panel.contentView.subviews) if ([view.identifier isEqual:key]) return view;
    return nil;
}
static void click(NSString *name) {
    for (NSView *view in panel.contentView.subviews)
        if ([view isKindOfClass:NSButton.class] && [NSStringFromSelector([(NSButton *)view action]) isEqual:name]) {
            [(NSButton *)view performClick:nil]; return;
        }
    require(NO, name);
}
static void modalWithResponse(NSModalResponse response, void (^verify)(NSWindow *)) {
    NSTimer *timer = [NSTimer timerWithTimeInterval:0.25 repeats:NO block:^(NSTimer *timer) {
        @try {
            NSWindow *dialog = NSApp.modalWindow;
            require(dialog != nil, @"Expected a modal review");
            verify(dialog);
            [NSApp stopModalWithCode:response];
        } @catch(NSException *error) {
            results[@"modalError"] = error.reason;
            [NSApp stopModalWithCode:NSAlertSecondButtonReturn];
        }
    }];
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSModalPanelRunLoopMode];
}
static void modal(void (^verify)(NSWindow *)) {
    modalWithResponse(NSAlertFirstButtonReturn,verify);
}
static id point(double x,double y) {
    return [NSClassFromString(@"MyPoint") point:NSMakePoint(x,y)];
}
static id draw(id viewer, int tool, int slice, NSString *name, double x, double y, double length) {
    id pix = [viewer pixList:0][slice];
    id roi = [[NSClassFromString(@"ROI") alloc] initWithType:tool :1 :1 :NSZeroPoint];
    [roi setValue:name forKey:@"name"];
    if (tool == 5) [roi setPoints:[@[point(x,y),point(x+length,y)] mutableCopy]];
    else [roi setROIRect:NSMakeRect(x,y,0,0)];
    [roi setPix:pix];
    [[viewer roiList:0][slice] addObject:roi];
    [[viewer imageView] roiSet:roi];
    [NSNotificationCenter.defaultCenter postNotificationName:@"OsirixAddROINotification" object:viewer
        userInfo:@{@"ROI":roi,@"sliceNumber":@(slice)}];
    return roi;
}
static void show(void) {
    [panel close];
    [later compareCTLesions:nil];
    panel = nil;
    for (NSWindow *window in NSApp.windows) if ([window.identifier isEqual:@"CTFollowUp"]) panel = window;
    require(panel != nil, @"Missing follow-up panel");
    NSMutableArray *identities = [NSMutableArray array];
    for (id viewer in [NSClassFromString(@"ViewerController") getDisplayed2DViewers]) {
        id study = [viewer currentStudy];
        [identities addObject:@[[[viewer currentSeries] valueForKey:@"modality"] ?: @"",
           [[study valueForKey:@"date"] description] ?: @"", [study valueForKey:@"patientID"] ?: @"", [study valueForKey:@"name"] ?: @""]];
    }
    results[@"identities"] = identities;
}
static void selectPair(void) {
    NSButton *flag = field(@"compatible");
    if (flag.state == NSControlStateValueOff) [flag performClick:nil];
    NSPopUpButton *a = field(@"before"), *b = field(@"after");
    results[@"before"] = a.itemTitles ?: @[];
    results[@"after"] = b.itemTitles ?: @[];
    results[@"status"] = [field(@"status") stringValue] ?: @"";
    require(a.numberOfItems > 1 && b.numberOfItems > 1, @"Missing measurement");
    [a selectItemAtIndex:1];
    [b selectItemAtIndex:1];
    [b sendAction:b.action to:b.target];
}
static void inspect(NSString *name) {
    NSMutableArray *links = [NSMutableArray array];
    NSString *base = [[NSClassFromString(@"DicomDatabase") activeLocalDatabase] valueForKey:@"baseDirPath"];
    NSString *folder = [base stringByAppendingPathComponent:@"Lesion Follow-up.noindex"];
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil]) if ([name hasPrefix:@"IsiX.FollowUp.v1."]) {
        NSData *data = [NSData dataWithContentsOfFile:[folder stringByAppendingPathComponent:name]];
        NSDictionary *journal = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        [links addObjectsFromArray:journal[@"links"]];
    }
    results[name] = @{@"detail":[field(@"detail") stringValue] ?: @"",
                      @"records":[field(@"records") itemTitles] ?: @[], @"links":links};
}
static void choose(void) {
    modal(^(NSWindow *dialog){
        for (NSPopUpButton *popup in controls(dialog.contentView)) if ([popup isKindOfClass:NSPopUpButton.class]) {
            for (NSString *key in @[@"Long axis",@"Target"])
                if ([popup.itemTitles containsObject:key]) [popup selectItemWithTitle:key];
        }
    });
    click(@"editMeasurements");
}
static NSDictionary *assessments(void) {
    NSMutableDictionary *found = [NSMutableDictionary dictionary];
    NSString *base = [[NSClassFromString(@"DicomDatabase") activeLocalDatabase] valueForKey:@"baseDirPath"];
    NSString *folder = [base stringByAppendingPathComponent:@"Lesion Follow-up.noindex"];
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil])
        if ([name hasPrefix:@"IsiX.CTResponse.v1."])
            found[name] = [NSData dataWithContentsOfFile:[folder stringByAppendingPathComponent:name]];
    return found;
}
static void assessWithResponse(BOOL historical, NSModalResponse response) {
    modal(^(NSWindow *dialog){
        for (NSPopUpButton *popup in controls(dialog.contentView)) if ([popup isKindOfClass:NSPopUpButton.class]) {
            [popup selectItemAtIndex:historical && [popup.itemTitles containsObject:@"Saved findings"] ? 3 : 1];
        }
        modalWithResponse(response, ^(NSWindow *result){
            BOOL deletes = NO, cancels = NO;
            for (NSButton *button in controls(result.contentView)) if ([button isKindOfClass:NSButton.class]) {
                if ([button.title isEqual:@"Delete Last Assessment"]) deletes = YES;
                if ([button.title isEqual:@"Cancel"]) cancels = YES;
            }
            require(cancels && deletes == historical,@"Only a saved assessment can be deleted");
            for (NSTextField *label in controls(result.contentView)) if ([label isKindOfClass:NSTextField.class]) {
                if ([label.stringValue containsString:@"nadir"]) results[@"assessment"] = label.stringValue;
                if ([label.stringValue containsString:@"RECIST"]) results[@"assessmentStatus"] = label.stringValue;
            }
        });
    });
    click(@"assessTargets");
}
static void assess(BOOL historical) {
    assessWithResponse(historical,NSAlertFirstButtonReturn);
}
static void baseline(void) {
    NSDictionary *before = assessments();
    assessWithResponse(NO,NSAlertSecondButtonReturn);
    require([assessments() isEqual:before],@"Cancel of the first preview stored an assessment");
    assess(NO);
    NSDictionary *confirmed = assessments();
    require(confirmed.count == before.count+1,@"Confirm did not store one assessment");
    for (NSString *name in confirmed) if (!before[name]) {
        NSArray *revisions = [NSJSONSerialization JSONObjectWithData:confirmed[name] options:0 error:nil][@"revisions"];
        require(revisions.count == 1 && revisions[0][@"reviewedAt"] != nil,@"The assessment was not stored once, as reviewed");
    }
    NSString *shown = results[@"assessment"];
    assessWithResponse(NO,NSAlertSecondButtonReturn);
    require([assessments() isEqual:confirmed],@"Cancel of a preview changed the stored assessment");
    results[@"assessment"] = shown;
}
static void confirm(void) {
    modal(^(NSWindow *dialog){});
    click(@"confirm");
}
static void save(void) {
    [earlier saveROI:0 later:NO];
    [later saveROI:0 later:NO];
}
static NSURL *document(NSString *name) {
    return [NSURL fileURLWithPath:[root stringByAppendingPathComponent:name]];
}
static void writeReport(NSString *name) {
    NSError *error = nil;
    id owner = [field(@"before") target];
    BOOL saved = [owner exportReviewedMeasurementReportToURL:document(name) error:&error];
    require(saved,error.localizedDescription ?: @"SR write failed");
}
static void center(id viewer) {
    NSView *view = [viewer imageView];
    NSSize pixels = [view convertRectToBacking:view.bounds].size;
    float zoom = fmax(pixels.width,pixels.height)/22;
    [(id)view setScaleValue:zoom];
    [(id)view setOriginX:-zoom Y:zoom];
}
static void presentation(void) {
    [[later imageView] setIndex:7];
    NSError *error = nil;
    NSURL *fitted = document(@"fitted.dcm");
    BOOL margins = [later exportGrayscalePresentationStateToURL:fitted annotations:YES error:&error];
    require(margins,error.localizedDescription ?: @"Fitted GSPS write failed");
    center(later);
    NSURL *path = document(@"state.dcm");
    BOOL saved = [later exportGrayscalePresentationStateToURL:path annotations:YES error:&error];
    require(saved,error.localizedDescription ?: @"GSPS write failed");
    NSUInteger old = [[later roiList:0][7] count];
    NSUInteger neighbor = [[later roiList:0][8] count];
    id report = [later applyGrayscaleSoftcopyPresentationStateFromPath:path.path];
    require(report && [[later roiList:0][7] count] == old+1,@"GSPS image not restored");
    require([[later roiList:0][8] count] == neighbor,@"GSPS affected adjacent image");
    results[@"gspsReapplied"] = @YES;
}
static void receive(void) {
    id owner = [field(@"before") target];
    NSURL *path = document(@"incoming-1.dcm");
    NSError *error = nil;
    for (NSNumber *accept in @[@NO,@YES]) {
        modalWithResponse(accept.boolValue ? NSAlertFirstButtonReturn : NSAlertSecondButtonReturn, ^(NSWindow *preview){});
        BOOL ok = [owner importMeasurementReportFromURL:path error:&error];
        require(ok,error.localizedDescription ?: @"SR preview failed");
    }
    BOOL again = [owner importMeasurementReportFromURL:path error:&error];
    require(again && [[field(@"detail") stringValue] isEqual:@"Already imported"],@"Duplicated SR");
    modal(^(NSWindow *choose){ modal(^(NSWindow *review){}); });
    [owner reviewReceived];
    NSInteger slice = [[later imageView] curImage];
    results[@"navigated"] = @(slice);
    BOOL found = NO;
    for (id roi in [later roiList:0][slice]) {
        if ([[roi valueForKey:@"name"] isEqual:@"Régua"]) found = YES;
    }
    require(found,@"Missing imported endpoints");
    save();
    results[@"received"] = @YES;
}
static void summary(void) {
    NSPasteboard *board = NSPasteboard.generalPasteboard;
    NSInteger count = board.changeCount;
    modal(^(NSWindow *selector){ modalWithResponse(NSAlertSecondButtonReturn, ^(NSWindow *preview){}); });
    click(@"previewSummary");
    require(board.changeCount == count,@"Cancel wrote to clipboard");
    NSMutableArray *restore = [NSMutableArray array];
    for (NSPasteboardItem *item in board.pasteboardItems) {
        NSPasteboardItem *snapshot = [NSPasteboardItem new];
        for (NSString *type in item.types) {
            NSData *value = [item dataForType:type];
            require(value && [snapshot setData:value forType:type], @"Clipboard content unavailable");
        }
        [restore addObject:snapshot];
    }
    modal(^(NSWindow *selector){
        modal(^(NSWindow *preview){
            for (id view in controls(preview.contentView)) if ([view isKindOfClass:NSTextView.class]) {
                NSString *text = [(NSTextView *)view string];
                if ([text containsString:@"mm"]) results[@"preview"] = text;
            }
            require(board.changeCount == count && results[@"preview"] != nil,@"Preview changed");
        });
    });
    click(@"previewSummary");
    NSString *text = [board stringForType:NSPasteboardTypeString];
    BOOL matched = [results[@"preview"] isEqual:text];
    results[@"clipboardMatched"] = @(matched);
    if (matched) {
        [board clearContents];
        if (restore.count) [board writeObjects:restore];
    }
}
static void scenario(void) {
    require([earlier isEverythingLoaded] && [later isEverythingLoaded],@"Incomplete synthetic series");
    NSInteger phase = [NSProcessInfo.processInfo.environment[@"ISIX_FOLLOW_REOPEN"] integerValue];
    if (phase == 2) {
        add(@"open-import", ^{ show(); });
        add(@"check-import", ^{
            NSError *error = nil;
            id owner = [field(@"before") target];
            BOOL again = [owner importMeasurementReportFromURL:document(@"incoming-1.dcm") error:&error];
            require(again && [[field(@"detail") stringValue] isEqual:@"Already imported"],@"Lost imported report");
            int count = 0;
            for (NSArray *list in [later roiList:0]) for (id roi in list) {
                if (![[roi valueForKey:@"name"] isEqual:@"Régua"]) continue;
                NSArray *points = [roi valueForKey:@"points"];
                require(points.count == 2,@"Imported ruler is missing coordinates");
                NSMutableArray *ends = [NSMutableArray array];
                for (id point in points) {
                    NSPoint value = [[point valueForKey:@"point"] pointValue];
                    [ends addObjectsFromArray:@[@(value.x),@(value.y)]];
                }
                results[@"endpoints"] = ends;
                count++;
            }
            require(count == 1,@"The received ruler did not reopen exactly once");
        });
    } else if (phase == 1) {
        add(@"open", ^{ show(); });
        add(@"refresh", ^{ show(); });
        add(@"reopen", ^{ selectPair(); inspect(@"reopened"); });
        add(@"history", ^{ assess(YES); });
        add(@"successor", ^{ writeReport(@"sr-2.dcm"); });
        add(@"gsps", ^{ presentation(); });
        add(@"import-sr", ^{ receive(); });
        add(@"open-frames", ^{
            require(multiSeries != nil,@"Missing multiframe fixture");
            id browser = [NSClassFromString(@"BrowserController") currentBrowser];
            multiframe = [browser loadSeries:multiSeries :nil :YES keyImagesOnly:NO];
        });
        add(@"frames", ^{
            require([[multiframe pixList:0] count] == 3,@"Unexpected multiframe count");
            results[@"frameChecks"] = @0;
            for (int i=0; i<3; i++) {
                [[multiframe imageView] setIndex:i];
                center(multiframe);
                draw(multiframe,19,i,@"Centre",12,16,0);
                NSURL *output = document([NSString stringWithFormat:@"frame-%d.dcm",i+1]);
                NSError *error = nil;
                BOOL ok = [multiframe exportGrayscalePresentationStateToURL:output annotations:YES error:&error];
                require(ok,error.localizedDescription ?: @"Frame export failed");
                [[multiframe roiList:0][i] removeAllObjects];
                id report = [multiframe applyGrayscaleSoftcopyPresentationStateFromPath:output.path];
                require(report && [[multiframe roiList:0][i] count] == 1,@"Incorrect frame application");
                for (int j=0;j<3;j++) if (i != j)
                    require(![[multiframe roiList:0][j] count],@"Adjacent frame changed");
                [[multiframe roiList:0][i] removeAllObjects];
                results[@"frameChecks"] = @(i+1);
            }
        });
    } else {
        add(@"draw", ^{
            draw(earlier,5,7,@"Foco",6,16,10);
            ruler = draw(later,5,7,@"Foco",6,16,12);
            draw(later,5,9,@"Foco",6,16,9);
            show();
        });
        add(@"confirm", ^{ selectPair(); confirm(); inspect(@"initial"); save(); });
        add(@"summary", ^{ summary(); });
        add(@"choose-long-axis", ^{
            choose(); inspect(@"choice");
        });
        add(@"baseline", ^{ baseline(); });
        add(@"export-sr", ^{ writeReport(@"sr-1.dcm"); });
        add(@"rename", ^{ [ruler setValue:@"Edited focus" forKey:@"name"]; show(); });
        add(@"renamed", ^{ selectPair(); inspect(@"renamed"); });
        add(@"remove", ^{ [[later roiList:0][7] removeObjectIdenticalTo:ruler]; show(); });
        add(@"restore", ^{ inspect(@"removed"); [[later roiList:0][7] addObject:ruler]; show(); });
        add(@"restored", ^{ selectPair(); inspect(@"restored"); });
        add(@"edit", ^{ [ruler setPoints:[@[point(6,16),point(20,16)] mutableCopy]]; show(); });
        add(@"recheck", ^{ selectPair(); inspect(@"pending"); confirm(); inspect(@"reviewed"); });
        add(@"undo", ^{ click(@"undoLink"); inspect(@"undone"); confirm(); save(); });
        add(@"copy", ^{
            [panel close];
            NSString *reason = nil;
            id plan = [later horosGuidedCopyPlanFromViewer:earlier offsetMM:@[@0,@0,@0] refusal:&reason];
            results[@"copyRefusal"] = reason ?: @"";
            if (plan) results[@"placed"] = @([later horosApplyGuidedCopyPlan:plan fromViewer:earlier]);
            show();
        });
        add(@"copied", ^{
            inspect(@"copied");
            [panel close];
            [later undo:nil];
            inspect(@"immediate");
            show();
        });
        add(@"undo-copy", ^{ selectPair(); inspect(@"afterCopyUndo"); choose(); save(); });
    }
    next();
}
static void check(void) {
    id db = [NSClassFromString(@"DicomDatabase") activeLocalDatabase];
    NSArray *all = [db objectsForEntity:[db entityForName:@"Series"]];
    NSMutableDictionary *series = [NSMutableDictionary dictionary];
    for (id entry in all) if ([[entry valueForKey:@"seriesDICOMUID"] isEqual:manifest[@"multiSeries"]]) multiSeries = entry;
    for (id entry in all) for (NSString *key in @[@"fixed",@"moving"]) {
        NSString *uid = manifest[@"series"][key][@"seriesInstanceUID"];
        if ([[entry valueForKey:@"seriesDICOMUID"] isEqual:uid]) series[key] = entry;
    }
    if (series.count != 2) { after(.4,^{check();}); return; }
    id browser = [NSClassFromString(@"BrowserController") currentBrowser];
    later = [browser loadSeries:series[@"fixed"] :nil :YES keyImagesOnly:NO];
    earlier = [browser loadSeries:series[@"moving"] :nil :YES keyImagesOnly:NO];
    mark(@"loaded");
    after(1.2,^{scenario();});
}

@interface FollowUpProbe : NSObject @end
@implementation FollowUpProbe
+ (void)load {
    root = NSProcessInfo.processInfo.environment[@"ISIX_FOLLOW_OUTPUT"];
    if (!root) return;
    NSData *input = [NSData dataWithContentsOfFile:[root stringByAppendingPathComponent:@"manifest.json"]];
    manifest = input ? [NSJSONSerialization JSONObjectWithData:input options:0 error:nil] : nil;
    if (![manifest[@"synthetic"] boolValue] || !manifest[@"followUp"]) return;
    results = [NSMutableDictionary dictionary];
    jobs = [NSMutableArray array];
    mark(@"start");
    after(3,^{check();});
}
+ (id)filter {return [self new];}
- (long)filterImage:(NSString *)menu {return 0;}
@end
