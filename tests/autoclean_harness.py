"""The stand-ins that compile the automatic cleanup outside the application.

tests/test-autoclean.py and tests/test-autoclean-equivalence.py run the
application's cleanup, its service and the Clean selectors of DicomDatabase, or
the DicomDatabase+Clean.swift of an earlier revision, on real SQLite stores,
with the real N2ManagedObjectContext (tests/n2_database_harness.py builds
N2ManagedDatabase into a library) and these stand-ins for the rest of the
application. Filesystem capacity is injected: `capacityOverride` answers it, or
`capacityMode`. `whenJudged` runs as a study is read for the rules, and `logsAsked` is
what the pass last asked of the log entries, of which there are none. The messages of the alert panels go to `alerts`, in the order they
show; an alert closes at once. The image keeps
its path under the name the data model of the application stores it with, because
the cleanup also asks the store for it. The database is the default one of the
preferences, to which the rules apply, unless the driver sets `baseDirPath`. A driver is Objective-C++ text put after SWIFT_IMPL, with a
`void harness_main(int argc, char **argv)`, ending in harness_defaults.OBJC.
"""
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tests'))
import isix_modules  # noqa: E402
import n2_database_harness  # noqa: E402

SWIFT_HEADER = r'''
#import <Cocoa/Cocoa.h>
#import <CoreData/CoreData.h>
#import "HorosObjCException.h"
#import "HorosAlertPanel.h"
extern NSString *const _O2AddToDBAnywayNotification, *const _O2AddToDBAnywayCompleteNotification, *const OsirixAddToDBNotification, *const OsirixAddToDBCompleteNotification;
#ifdef __cplusplus
extern "C" {
#endif
void N2ManagedObjectContextPerformAndWait(NSManagedObjectContext *context, void (NS_NOESCAPE ^block)(void));
void harness_main(int argc, char **argv);
void harness_hold_scheduler(void);
void harness_release_scheduler(void);
void _N2LogExceptionImpl(NSException *e, BOOL logStack, const char *pf);
#ifdef __cplusplus
}
#endif
@interface AppController : NSObject
+ (AppController *)sharedAppController;
@property BOOL isSessionInactive;
@end
@interface PreferencesWindowController : NSObject
+ (PreferencesWindowController *)sharedPreferencesWindowController NS_SWIFT_NAME(sharedPreferencesWindowController());
- (void)showWindow:(id)sender;
- (void)setCurrentContextWithResourceName:(NSString *)name NS_SWIFT_NAME(setCurrentContext(withResourceName:));
@end
@interface NSThread (TestOperations)
@property CGFloat progress;
@property(retain) NSString *status;
- (void)enterOperation;
- (void)enterOperationIgnoringLowerLevels;
- (void)exitOperation;
@end
#import "N2ManagedDatabase.h"
// The files that wait in the delete queue: the driver's `queuedFiles`.
@interface QueuedFiles : NSObject
@property(class, readonly) NSArray<NSString *> *paths;
// Those a DICOM send has yet to read: the driver's `filesBeingSent`.
@property(class, readonly) NSArray<NSString *> *sending;
+ (void)addFile:(NSString *)path NS_SWIFT_NAME(add(_:));
// Those of `files` that records of the index name: the driver's `stillNamed`, nil when it cannot be asked.
+ (NSSet<NSString *> *)namedAmong:(NSArray<NSString *> *)files NS_SWIFT_NAME(named(among:));
@end
@interface DicomStudy : NSManagedObject
@property(retain) NSNumber *lockedStudy;
@property(retain) NSString *comment, *comment2, *comment3, *comment4, *name, *studyName, *patientID, *patientUID;
@property(retain) NSDate *date, *dateAdded, *dateOpened;
@property(retain) NSSet *series;
@property(readonly) NSSet *albums;
@property(readonly) NSString *studyInstanceUID;
- (NSString *)type;
@end
@interface DicomSeries : NSManagedObject
@property(retain) NSSet *images;
@property(retain) DicomStudy *study;
@end
@interface DicomImage : NSManagedObject
@property(retain) DicomSeries *series;
- (NSString *)completePath;
- (void)setCompletePath:(NSString *)completePath;
- (NSNumber *)inDatabaseFolder;
- (void)setInDatabaseFolder:(NSNumber *)inDatabaseFolder;
@end
@interface DicomDatabase : NSObject { NSRecursiveLock *_cleanLock; BOOL _isLocal; }
@property(retain) N2ManagedObjectContext *managedObjectContext;
@property(retain) NSString *dataBaseDirPath;
@property(retain, nonatomic) NSString *baseDirPath;
@property(readonly) NSString *sqlFilePath;
@property BOOL isReadOnly;
+ (NSArray *)allDatabases;
- (BOOL)isLocal;
- (void)setIsLocal:(BOOL)isLocal;
- (BOOL)isMainDatabase;
- (id)mainDatabase;
- (id)independentDatabase;
- (id)privateQueueIndependentDatabase;
- (void)performBlockAndWait:(void (^)(void))block;
- (id)studyEntity;
- (NSEntityDescription *)seriesEntity;
- (id)logEntryEntity;
- (NSArray *)objectsForEntity:(id)entity;
- (NSArray *)objectsForEntity:(id)entity predicate:(NSPredicate *)predicate;
- (BOOL)tryLock;
- (void)lock;
- (void)unlock;
- (void)updateStorageAvailabilityWarning;
@end
@interface DicomDatabase (SwiftIvars)
@property(nonatomic, retain) NSRecursiveLock *cleanLock;
@end
'''
SWIFT_IMPL = r'''
#import "harness.h"
#import <objc/runtime.h>
#include <unistd.h>
#include <errno.h>
NSString *const _O2AddToDBAnywayNotification=@"refresh1", *const _O2AddToDBAnywayCompleteNotification=@"refresh2", *const OsirixAddToDBNotification=@"refresh3", *const OsirixAddToDBCompleteNotification=@"refresh4";
static BOOL rejectDeletion, rejectEligibility;
static int measurements, capacityMode, storageWarnings;
static NSString *fixtureDirectory;
static NSDictionary *(^capacityOverride)(void);
static NSMutableArray *deletedStudies, *alerts;
static NSArray *queuedFiles, *filesBeingSent;
static NSSet *(^stillNamed)(NSArray *files);
static NSThread *deletingThread;
static void (^whenJudged)(void);
static NSPredicate *logsAsked;
static void check(BOOL ok, NSString *message) { if (!ok) { NSLog(@"FAIL: %@",message); exit(1); } }
void _N2LogExceptionImpl(NSException *e, BOOL logStack, const char *pf) { NSLog(@"Exception: %@", e); }
@implementation QueuedFiles
+ (NSArray<NSString *> *)paths { return queuedFiles ?: @[]; }
+ (NSArray<NSString *> *)sending { return filesBeingSent ?: @[]; }
+ (NSSet<NSString *> *)namedAmong:(NSArray<NSString *> *)files { return stillNamed ? stillNamed(files) : [NSSet set]; }
+ (void)addFile:(NSString *)path { queuedFiles=[[queuedFiles ?: @[] arrayByAddingObject:path] retain]; } // the caller may drain its pool
@end
@interface NSFileManager (CapacityFixture)
- (NSDictionary *)fixtureAttributes:(NSString *)path error:(NSError **)error;
@end
@implementation NSFileManager (CapacityFixture)
- (NSDictionary *)fixtureAttributes:(NSString *)path error:(NSError **)error {
    if (![path hasPrefix:fixtureDirectory]) return [self fixtureAttributes:path error:error];
    measurements++;
    if (capacityOverride) return capacityOverride();
    if (capacityMode==1 && measurements>1) return nil;
    return @{NSFileSystemSize:@(1000ULL*1024*1024), NSFileSystemFreeSize:@(((capacityMode==2 && measurements>1) || (capacityMode==3 && measurements>3) ? 200ULL:0ULL)*1024*1024)};
}
@end
@implementation AppController
@synthesize isSessionInactive;
+ (AppController *)sharedAppController { static id app; if (!app) app=[self new]; return app; }
@end
@implementation PreferencesWindowController
+ (PreferencesWindowController *)sharedPreferencesWindowController { static id controller; if (!controller) controller=[self new]; return controller; }
- (void)showWindow:(id)sender {}
- (void)setCurrentContextWithResourceName:(NSString *)name {}
@end
@implementation HorosAlertPanel
+ (NSInteger)defaultResponse { return HorosAlertDefaultResponse; }
+ (NSInteger)alternateResponse { return HorosAlertAlternateResponse; }
+ (NSInteger)otherResponse { return HorosAlertOtherResponse; }
+ (NSInteger)runWithTitle:(NSString *)t message:(NSString *)m defaultButton:(NSString *)d alternateButton:(NSString *)a otherButton:(NSString *)o { [alerts addObject:m]; return NSAlertDefaultReturn; }
+ (NSInteger)runInformationalWithTitle:(NSString *)t message:(NSString *)m defaultButton:(NSString *)d alternateButton:(NSString *)a otherButton:(NSString *)o { return NSAlertDefaultReturn; }
+ (NSInteger)runCriticalWithTitle:(NSString *)t message:(NSString *)m defaultButton:(NSString *)d alternateButton:(NSString *)a otherButton:(NSString *)o { [alerts addObject:m]; return NSAlertDefaultReturn; }
@end
@implementation NSThread (TestOperations)
- (void)enterOperation {} - (void)enterOperationIgnoringLowerLevels {} - (void)exitOperation {}
- (CGFloat)progress { return 0; } - (void)setProgress:(CGFloat)p {}
- (NSString *)status { return nil; } - (void)setStatus:(NSString *)s {}
@end
@interface DicomStudy ()
@end
@implementation DicomStudy
@dynamic lockedStudy, comment2, comment3, comment4, name, studyName, patientID, patientUID, date, dateAdded, dateOpened, series;
- (NSString *)comment {
    if (rejectEligibility && [self.patientUID isEqual:@"patient0002"])
        [NSException raise:@"FixtureEligibilityFailure" format:@"Cannot evaluate study comments"];
    if (whenJudged) whenJudged();
    [self willAccessValueForKey:@"comment"];
    NSString *comment=[self primitiveValueForKey:@"comment"];
    [self didAccessValueForKey:@"comment"];
    return comment;
}
- (void)setComment:(NSString *)comment {
    [self willChangeValueForKey:@"comment"];
    [self setPrimitiveValue:comment forKey:@"comment"];
    [self didChangeValueForKey:@"comment"];
}
- (NSString *)type { return @"Study"; }
- (NSString *)studyInstanceUID { return self.patientUID; }
- (NSSet *)albums {
    if (!self.entity.relationshipsByName[@"albums"]) return [self.patientID isEqual:@"album"] ? [NSSet setWithObject:@1] : [NSSet set];
    [self willAccessValueForKey:@"albums"];
    NSSet *albums=[self primitiveValueForKey:@"albums"];
    [self didAccessValueForKey:@"albums"];
    return albums;
}
- (BOOL)validateForDelete:(NSError **)error {
    if (rejectDeletion) { if (error) *error=[NSError errorWithDomain:@"Fixture" code:1 userInfo:nil]; return NO; }
    deletingThread=[NSThread currentThread];
    [deletedStudies addObject:[self primitiveValueForKey:@"studyName"] ?: NSNull.null];
    return [super validateForDelete:error];
}
@end
@implementation DicomSeries
@dynamic images, study;
@end
@interface DicomImage ()
@property(retain) NSNumber *inDatabaseFolder;
@end
@implementation DicomImage
@dynamic inDatabaseFolder, series;
- (NSString *)completePath {
    [self willAccessValueForKey:@"pathString"];
    NSString *path=[self primitiveValueForKey:@"pathString"];
    [self didAccessValueForKey:@"pathString"];
    return path.isAbsolutePath ? path : [fixtureDirectory stringByAppendingPathComponent:path];
}
- (void)setCompletePath:(NSString *)completePath {
    [self willChangeValueForKey:@"pathString"];
    [self setPrimitiveValue:completePath forKey:@"pathString"];
    [self didChangeValueForKey:@"pathString"];
}
@end
@interface DicomDatabase (UnderTest)
- (void)cleanForFreeSpaceMB:(NSInteger)mb;
- (void)cleanOldStuff;
- (NSDictionary *)automaticCleanupPreview;
- (NSInteger)cleanupThresholdForAttributes:(NSDictionary *)attributes;
- (void)cleanForFreeSpace;
- (void)initiateCleanUnlessAlreadyCleaning;
@end
@implementation DicomDatabase
@synthesize managedObjectContext, dataBaseDirPath, baseDirPath, isReadOnly;
- (id)init { if ((self=[super init])) { _cleanLock=[NSRecursiveLock new]; self.isLocal=YES; } return self; }
- (NSString *)baseDirPath { return baseDirPath ?: @"/Default database/IsiX Data"; } // where SWIFT_MAIN puts the default one
- (NSString *)sqlFilePath { return self.dataBaseDirPath; }
+ (NSArray *)allDatabases { return @[]; }
- (BOOL)isLocal { return _isLocal; }
- (void)setIsLocal:(BOOL)isLocal { _isLocal=isLocal; }
- (BOOL)isMainDatabase { return YES; }
- (id)mainDatabase { return self; }
- (id)independentDatabase { return self; }
- (id)privateQueueIndependentDatabase { return self; }
- (void)performBlockAndWait:(void (^)(void))block { N2ManagedObjectContextPerformAndWait(self.managedObjectContext, block); }
- (void)lock { [self.managedObjectContext lock]; }
- (BOOL)tryLock { return [self.managedObjectContext tryLock]; }
- (void)unlock { [self.managedObjectContext unlock]; }
- (id)logEntryEntity { return @"LogEntry"; }
- (NSArray *)objectsForEntity:(id)entity predicate:(NSPredicate *)predicate { [logsAsked release]; logsAsked=[predicate retain]; return @[]; }
- (id)studyEntity { return @"Study"; }
- (NSEntityDescription *)seriesEntity { return self.managedObjectContext.persistentStoreCoordinator.managedObjectModel.entitiesByName[@"Series"]; }
- (NSArray *)objectsForEntity:(id)entity { return [self.managedObjectContext executeFetchRequest:[NSFetchRequest fetchRequestWithEntityName:entity] error:NULL]; }
- (void)updateStorageAvailabilityWarning { storageWarnings++; }
@end
@implementation DicomDatabase (SwiftIvars)
- (NSRecursiveLock *)cleanLock { return _cleanLock; }
- (void)setCleanLock:(NSRecursiveLock *)cleanLock { [_cleanLock autorelease]; _cleanLock=[cleanLock retain]; }
@end
// The overrides of RemoteDicomDatabase, which count what reaches them.
static int remoteSpaceCleans, remoteOldStuffCleans, remoteInitiations;
@interface RemoteStandIn : DicomDatabase
@end
@implementation RemoteStandIn
- (void)cleanForFreeSpaceMB:(NSInteger)mb { remoteSpaceCleans++; }
- (void)cleanOldStuff { remoteOldStuffCleans++; }
- (void)initiateCleanUnlessAlreadyCleaning { remoteInitiations++; }
@end
'''
# What the Swift of the cleanup asks of the application. The application's
# ProtectedMode and the main-thread post of Nitrogen are not in the harness:
# protected mode is off, and the post is synchronous.
SWIFT_MAIN = r'''import Foundation
enum ProtectedMode { static var isActive: Bool { false }; static func skip(_ what: String) {} }
extension NotificationCenter { func postNotificationOnMainThread(name: NSString, object: Any?, userInfo: NSDictionary?) { post(name: Notification.Name(name as String), object: object, userInfo: userInfo as? [AnyHashable: Any]) } }
// The reader of the ROI reports: a file of the driver with this text is a report without ROIs.
enum DicomFile { static func isEmptiedROIReport(_ path: String) -> Bool { (try? String(contentsOfFile: path, encoding: .utf8)) == "emptied" } }
final class ProcessGraph: Sendable {
    static let process = ProcessGraph()
    var preferences: UserDefaults { .standard }
    var isSessionInactive: Bool { false }
    @MainActor var currentBrowser: BrowserStandIn? { BrowserStandIn.shown }
    var deleteQueue: BrowserStandIn.DeleteQueue? { BrowserStandIn.DeleteQueue() }
}
// What the index answers about the files its records name: in the application the enum is with the
// delete queue, whose test runs it over the data model. No record names a deleted file unless the driver says so.
enum IndexedDataFiles {
    static func stillNamed(among files: [String], inDatabaseAt folder: String?) -> Set<String>? { QueuedFiles.named(among: files) }
}
// The browser, for its delete queue, which holds the driver's `queuedFiles`: a start of the
// deletion goes to the driver as a notification.
@MainActor final class BrowserStandIn {
    struct DeleteQueue: Sendable {
        func startDeletion(in folder: @escaping @Sendable () -> String?, report: @escaping @Sendable ([String]) -> Void) {
            NotificationCenter.default.post(name: Notification.Name("HarnessQueuedDeletion"), object: nil)
        }
        func takeBackSavedQueue(in folder: String?) {}
        func waitingFiles(in folder: String) -> Set<String> { Set(QueuedFiles.paths) }
        let filesBeingSent: @Sendable () -> Set<String> = { Set(QueuedFiles.sending) }
        func add(_ file: String, in folder: String?) { QueuedFiles.add(file) }
    }
    struct TransferState: Sendable { let deleteQueue = DeleteQueue() }
    struct Deletion { func showFailures(_ failures: [String]) {} }
    static let shown = BrowserStandIn()
    nonisolated let transferState = TransferState()
    nonisolated var horos_databaseBaseDirPath: String? { nil }
    let deletion = Deletion()
}
func onMainActor(_ body: @escaping @MainActor @Sendable () -> Void) { DispatchQueue.main.async(execute: body) }
func onMainRunLoop(_ body: @escaping @MainActor @Sendable () -> Void) {
    let mainRunLoop = CFRunLoopGetMain()
    CFRunLoopPerformBlock(mainRunLoop, CFRunLoopMode.commonModes.rawValue) { MainActor.assumeIsolated(body) }
    CFRunLoopWakeUp(mainRunLoop)
}
enum ActivityThread {
    static func startUnlisted(name: String, _ body: @escaping @Sendable (_ listInActivity: @Sendable () -> Void) -> Void) {
        let thread = Thread { body {} }
        thread.name = name
        thread.start()
    }
}
UserDefaults.standard.set(1, forKey: "DEFAULT_DATABASELOCATION")
UserDefaults.standard.set("/Default database", forKey: "DEFAULT_DATABASELOCATIONURL")
'''

# Keeps the scheduler's actor busy, so that a test can see what does not wait for it.
HOLD_SCHEDULER = r'''
import IsiXDatabase
extension CleanupScheduler { func hold(entered: DispatchSemaphore, until released: DispatchSemaphore) { entered.signal(); released.wait() } }
nonisolated(unsafe) let schedulerReleased = DispatchSemaphore(value: 0)
@_cdecl("harness_hold_scheduler") func holdScheduler() {
    let entered = DispatchSemaphore(value: 0)
    let scheduler = DatabaseCleanupService.scheduler
    nonisolated(unsafe) let enteredBox = entered
    Task.detached { await scheduler.hold(entered: enteredBox, until: schedulerReleased) }
    entered.wait()
}
@_cdecl("harness_release_scheduler") func releaseScheduler() { schedulerReleased.signal() }
'''

CURRENT_SOURCES = tuple(ROOT / 'Horos/Sources' / name for name in (
    'DicomDatabase+Clean.swift', 'DatabaseCleanupService.swift', 'StudyContentPredicates.swift',
    'DatabaseLocation.swift', 'DatabaseLocation+Default.swift', 'StorageLocations+Channel.swift'))


def library(folder):
    """The N2ManagedDatabase library in `folder`/n2, built once per test, with
    the module that says which folder a database is in."""
    built, archives = n2_database_harness.library(Path(folder) / 'n2')
    storage = isix_modules.build_module('IsiXStorage', built / 'modules', ['-target', 'arm64-apple-macos15.0'])
    # Whole: the linker leaves out a category of a class it knows, as of NSString.
    return built, archives + ['-Xlinker', '-force_load', '-Xlinker', str(storage)]


def compile_objc(folder, driver, library_folder):
    """The stand-ins and `driver` as an object file in `folder`, with the header Swift imports."""
    folder = Path(folder)
    folder.mkdir(parents=True, exist_ok=True)
    (folder / 'harness.h').write_text(SWIFT_HEADER)
    (folder / 'test.mm').write_text(SWIFT_IMPL + driver)
    subprocess.run(['xcrun', 'clang++', '-DNDEBUG', '-fblocks', '-fobjc-exceptions', '-Wno-deprecated-declarations', '-iquote', str(folder),
                    '-I', str(library_folder), '-c', str(folder / 'test.mm'), '-o', str(folder / 'test.o')], check=True)


def compile_swift(folder, sources, library_folder, archives, modules=None, main=SWIFT_MAIN):
    """The executable `folder`/test: `sources` and the stand-ins, with the
    object file of compile_objc. `modules` is the folder of the internal modules
    they import, that of the library unless a test built its own."""
    folder = Path(folder)
    (folder / 'main.swift').write_text(main + 'harness_main(CommandLine.argc, CommandLine.unsafeArgv)\nexit(0)\n')
    subprocess.run(['xcrun', 'swiftc', '-module-name', 'Horos', '-import-objc-header', str(folder / 'harness.h'),
                    '-Xcc', '-iquote', '-Xcc', str(folder), '-Xcc', '-I', '-Xcc', str(library_folder),
                    '-I', str(modules or Path(library_folder) / 'modules'),
                    *map(str, sources), str(folder / 'main.swift'), str(folder / 'test.o'), *archives,
                    '-lc++', '-framework', 'Cocoa', '-framework', 'CoreData', '-o', str(folder / 'test')], check=True)
    return folder / 'test'
