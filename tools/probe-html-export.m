// Runs the database browser's movie/HTML export from inside the development app,
// the export that scales every frame of a series to the movie's size with
// -[NSImage imageByScalingProportionallyToSize:].
//
//   HOROS_HTML_EXPORT_TRIGGER  a path: export once that file exists
//   HOROS_HTML_EXPORT_OUT      the folder the export writes into
//   HOROS_HTML_EXPORT_LOG      a JSON lines file: {"export": {...}} when done
//
// Every image of the active local database is exported, sorted by series and
// instance number, through +[BrowserController exportQuicktime::::] with HTML on,
// on a background thread - the way the burn window's HTML option calls it.
//
//   xcrun clang -dynamiclib -fobjc-arc -framework Cocoa tools/probe-html-export.m -o probe-html-export.dylib
#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>

@interface NSObject (HTMLExportProbe)
+ (id)activeLocalDatabase;
- (id)independentDatabase;
- (NSArray *)objectsForEntity:(id)entity;
- (id)entityForName:(NSString *)name;
- (void)performBlockAndWait:(void (^)(void))block;
+ (void)exportQuicktime:(NSArray *)files :(NSString *)path :(BOOL)html :(id)browser :(NSMutableDictionary *)seriesPaths;
+ (id)currentBrowser;
+ (NSArray *)getDisplayed2DViewers;
- (id)loadSeries:(id)series :(id)viewer :(BOOL)firstViewer keyImagesOnly:(BOOL)keyImages;
- (BOOL)isEverythingLoaded;
- (NSArray *)roiList;
- (id)horosMakeROI:(int)type;
- (void)setROIRect:(NSRect)rect;
- (void)setROIMode:(NSInteger)mode;
- (void)exportCroppedSeries:(id)sender;
- (void)abortButton:(id)sender;
- (void)exportJPEG:(id)sender;
- (void)saveReportAsPdfAtPath:(NSString *)destination;
- (void)saveReportAsDicomAtPath:(NSString *)destination;
- (id)initWithFiles:(NSArray *)files managedObjects:(NSArray *)images;
- (void)prepareCDContent:(NSMutableArray *)images :(NSMutableArray *)originals;
- (NSString *)folderToBurn;
- (BOOL)createDMG:(NSString *)destination withSource:(NSString *)source;
@end

static void writeLine(NSString *path, NSDictionary *object) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:NULL];
    NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!handle) {
        [[NSData data] writeToFile:path atomically:NO];
        handle = [NSFileHandle fileHandleForWritingAtPath:path];
    }
    [handle seekToEndOfFile];
    [handle writeData:data];
    [handle writeData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding]];
    [handle closeFile];
}

// Only in the disposable synthetic fixture: answer the standard destination
// panel, cancel at the first completed write and inspect the real alert.
static void exerciseSelection(NSString *root, NSString *log) {
    __block BOOL opened = NO;
    __block id study;
    __block id series;
    [NSTimer scheduledTimerWithTimeInterval:0.2 repeats:YES block:^(NSTimer *timer) {
        NSMutableDictionary *result = [NSMutableDictionary dictionary];
        @try {
            id browser = [NSClassFromString(@"BrowserController") currentBrowser];
            if (!opened) {
                id db = [NSClassFromString(@"DicomDatabase") activeLocalDatabase];
                for (id entry in [db objectsForEntity:[db entityForName:@"Series"]]) {
                    if ([[entry valueForKeyPath:@"study.patientID"] isEqual:@"LOCAL-HANGING-MR"] &&
                        [[entry valueForKey:@"images"] count] == 2) series = entry;
                }
                if (!series) return;
                study = [series valueForKey:@"study"];
                opened = YES;
                [browser loadSeries:series :nil :YES keyImagesOnly:NO];
                return;
            }
            id viewer = [[NSClassFromString(@"ViewerController") getDisplayed2DViewers] firstObject];
            if (!viewer || ![viewer isEverythingLoaded]) return;
            [timer invalidate];
            NSURL *base = [NSURL fileURLWithPath:root isDirectory:YES];
            __block NSURL *destination = [base URLByAppendingPathComponent:@"crop"];
            Class panel = [NSOpenPanel.openPanel class];
            Method run = class_getInstanceMethod(panel, @selector(runModal));
            Method location = class_getInstanceMethod(panel, @selector(URL));
            Method alert = class_getInstanceMethod(NSAlert.class, @selector(runModal));
            Method reveal = class_getInstanceMethod(NSWorkspace.sharedWorkspace.class, @selector(openURL:));
            Method step = class_getInstanceMethod(NSClassFromString(@"IsiXWaitProgressIndicator"), @selector(incrementBy:));
            IMP oldRun = method_setImplementation(run, imp_implementationWithBlock(^NSInteger(id object) { return NSModalResponseOK; }));
            IMP oldLocation = method_setImplementation(location, imp_implementationWithBlock(^NSURL *(id object) { return destination; }));
            IMP oldAlert = method_setImplementation(alert, imp_implementationWithBlock(^NSInteger(NSAlert *object) {
                if (!result[@"summary"]) {
                    result[@"summary"] = object.informativeText;
                    result[@"buttons"] = [object.buttons valueForKey:@"title"];
                } else {
                    result[@"laterAlert"] = object.informativeText;
                }
                return NSAlertSecondButtonReturn;
            }));
            IMP oldReveal = method_setImplementation(reveal, imp_implementationWithBlock(^BOOL(id object, NSURL *url) {
                result[@"revealed"] = @([url.path isEqual:destination.path]);
                return YES;
            }));
            __block BOOL cancel = YES;
            IMP original = method_getImplementation(step);
            IMP oldStep = method_setImplementation(step, imp_implementationWithBlock(^(NSProgressIndicator *bar, double delta) {
                ((void (*)(id, SEL, double))original)(bar, @selector(incrementBy:), delta);
                id wait = bar.window.windowController;
                if (cancel && delta == 1 && [wait respondsToSelector:@selector(abortButton:)]) {
                    cancel = NO;
                    [wait abortButton:nil];
                }
            }));
            @try {
                NSInteger index = [[viewer valueForKeyPath:@"imageView.curImage"] integerValue];
                id roi = [viewer horosMakeROI:6];
                [roi setROIRect:NSMakeRect(2, 1, 4, 3)];
                [[viewer roiList][index] addObject:roi];
                [roi setROIMode:2];
                [viewer exportCroppedSeries:nil];
                result[@"aborted"] = @(!cancel);
                cancel = NO;
                destination = [base URLByAppendingPathComponent:@"jpeg"];
                NSOutlineView *outline = [browser valueForKey:@"databaseOutline"];
                NSInteger row = [outline rowForItem:study];
                if (row >= 0) {
                    [outline selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
                    [browser exportJPEG:nil];
                }
                result[@"row"] = @(row);
                for (NSString *ext in @[@"txt", @"pdf"]) {
                    NSString *input = [root stringByAppendingPathComponent:[@"input." stringByAppendingString:ext]];
                    [study setValue:input forKey:@"reportURL"];
                    [study saveReportAsPdfAtPath:[root stringByAppendingPathComponent:[ext stringByAppendingString:@".pdf"]]];
                    [study saveReportAsDicomAtPath:[root stringByAppendingPathComponent:[ext stringByAppendingString:@".dcm"]]];
                    [study setValue:@1 forKey:@"stateText"];
                    [study setValue:@4 forKey:@"stateText"];
                    if ([ext isEqual:@"txt"]) {
                        [NSFileManager.defaultManager copyItemAtPath:[root stringByAppendingPathComponent:@"txt.pdf"]
                            toPath:[root stringByAppendingPathComponent:@"input.pdf"] error:nil];
                    }
                }
                NSString *reportLink = NSProcessInfo.processInfo.environment[@"ISIX_SYNTHETIC_REPORT"];
                if ([reportLink hasPrefix:@"http://127.0.0.1:"]) {
                    [study setValue:reportLink forKey:@"reportURL"];
                    NSMutableArray *images = [[[series valueForKey:@"images"] allObjects] mutableCopy];
                    id burner = [[NSClassFromString(@"BurnerWindowController") alloc]
                        initWithFiles:[images valueForKey:@"completePath"] managedObjects:[images valueForKey:@"objectID"]];
                    [burner prepareCDContent:images :images];
                    NSString *folder = [burner folderToBurn];
                    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil]) {
                        if ([name hasPrefix:@"Report-"] && [name hasSuffix:@".pdf"]) {
                            NSString *path = [folder stringByAppendingPathComponent:name];
                            result[@"burnReport"] = @([NSFileManager.defaultManager contentsEqualAtPath:path
                                andPath:[root stringByAppendingPathComponent:@"input.pdf"]]);
                        }
                    }
                    result[@"diskImage"] = @([burner createDMG:[root stringByAppendingPathComponent:@"selection.dmg"] withSource:folder]);
                }
            } @finally {
                method_setImplementation(run, oldRun);
                method_setImplementation(location, oldLocation);
                method_setImplementation(alert, oldAlert);
                method_setImplementation(reveal, oldReveal);
                method_setImplementation(step, oldStep);
            }
        } @catch (NSException *exception) {
            result[@"exception"] = exception.name;
            [timer invalidate];
        }
        writeLine(log, @{@"selection": result});
    }];
}

__attribute__((constructor)) static void installHTMLExportProbe(void) {
    NSDictionary *environment = NSProcessInfo.processInfo.environment;
    NSString *trigger = environment[@"HOROS_HTML_EXPORT_TRIGGER"], *out = environment[@"HOROS_HTML_EXPORT_OUT"],
             *log = environment[@"HOROS_HTML_EXPORT_LOG"];
    if (!trigger || !out || !log) return;
    unsetenv("DYLD_INSERT_LIBRARIES");
    [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil
                                                     queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        [NSThread detachNewThreadWithBlock:^{
            @autoreleasepool {
                for (int wait = 0; wait < 3000 && ![NSFileManager.defaultManager fileExistsAtPath:trigger]; wait++)
                    usleep(100000);
                NSMutableDictionary *result = [NSMutableDictionary dictionary];
                double start = NSProcessInfo.processInfo.systemUptime;
                @try {
                    // A private-queue database: its objects are read inside its
                    // queue, as a plug-in reads them since the migration to
                    // Core Data queues.
                    id database = [[NSClassFromString(@"DicomDatabase") activeLocalDatabase] independentDatabase];
                    [database performBlockAndWait:^{
                        NSArray *images = [database objectsForEntity:[database entityForName:@"Image"]];
                        images = [images sortedArrayUsingDescriptors:@[
                            [NSSortDescriptor sortDescriptorWithKey:@"series.id" ascending:YES],
                            [NSSortDescriptor sortDescriptorWithKey:@"instanceNumber" ascending:YES]]];
                        result[@"images"] = @(images.count);
                        [NSFileManager.defaultManager createDirectoryAtPath:out withIntermediateDirectories:YES attributes:nil error:NULL];
                        [NSClassFromString(@"BrowserController") exportQuicktime:images :out :YES :nil :nil];
                    }];
                } @catch (NSException *e) {
                    result[@"exception"] = [NSString stringWithFormat:@"%@: %@", e.name, e.reason];
                }
                result[@"seconds"] = @(NSProcessInfo.processInfo.systemUptime - start);
                writeLine(log, @{@"export": result});
                NSString *synthetic = environment[@"ISIX_SYNTHETIC_MEDIA"];
                if (synthetic) dispatch_async(dispatch_get_main_queue(), ^{ exerciseSelection(synthetic, log); });
            }
        }];
    }];
}
