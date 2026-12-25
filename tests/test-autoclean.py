#!/usr/bin/env python3
"""Run the production date/space cleaners and transaction code against temporary SQLite stores.
Pass a git revision to demonstrate the old failures. Filesystem capacity is injected;
actual image files, Core Data deletion validation, saves and rollbacks are exercised.
Use --opening-preview to run only the read-only eligibility checks with
injected series history failures.

The cleanup is Swift: DicomDatabase+Clean.swift, its selectors, and
DatabaseCleanupService.swift are compiled against the stand-ins of
tests/autoclean_harness.py, and run the same checks, with the real
N2ManagedObjectContext. A revision given on the command line is read as the
Objective-C of that time, N2ManagedDatabase.mm included.

Scenarios only the Swift has:
- remote-overrides: the forwarders of a database that overrides what
  RemoteDicomDatabase overrides reach those overrides, and nothing is deleted;
- space-synchronous: -cleanForFreeSpace deletes on the calling thread, reads the
  free space again before and after the deletion, and returns while the actor of
  the scheduler is held busy, as it must for an import that holds the writer gate;
- space-no-return: with 120 studies whose deletion returns no space, as when the
  files are clones or a snapshot keeps their blocks, the rule stops after three,
  stays stopped for the next passes and in the preview until the free space moves,
  then tries one more, and goes on once a deletion returns space. The user is told
  once;
- space-no-candidates: the user is told that no study can be deleted when a pass ends
  without the space it wants and without more candidates, whatever keeps the others:
  once, until the space comes back. Not when the space came back, with a study added
  an hour ago or without one, nor when the limit of 50 or a failed save stopped it;
- space-linked: a study with only linked originals, with or without a structured
  report in the folder, is neither listed nor deleted while the originals stay, and
  goes with them when they are deleted. A study whose files are gone stays;
- user-work: a study with a report, ROIs or a key image is neither listed nor
  deleted by either rule while the preference about comments is on, and is when it
  is off. A study whose ROIs were all deleted goes, and one whose ROI report was
  never counted stays. When the report, the ROIs or the key images cannot be read,
  nothing is listed nor deleted. A pass where both rules delete ends in one notice,
  with the studies of both, and the next deletions wait for their time. The files
  that the rule by date queued do not wait for the notice to be answered;
- masks-and-comments: the same for a mask made in the application, a comment of a
  series or an image, and a ROI report whose ROIs could not be counted. A mask that
  came with the exam, an empty comment, and what the import writes as the comment
  of an image (the trigger delay of a frame, the image of an emptied ROI report)
  keep no study. A ROI report that an earlier version could not read is in the
  index with no ROIs, as an emptied one: the file is asked, once;
- comments-from-files: a study keeps for no comment, of its own or of a series,
  that an import took from a DICOM file or filled automatically, and does once it
  is edited or another is written. One that an earlier version stored keeps it;
- queued-files: with too little space, a study that the rule for space would take
  stays when the files that wait in the delete queue will free enough, whether the
  rule by date queued them in the same pass or a deletion before an import did.
  Their deletion is started, nobody waits for it, and the preview says so. When
  they are not enough, the rule for space deletes, and no more than is missing.
  A study that a DICOM send has yet to read stays, and a linked original that the
  rule by date takes waits for the send in the queue;
- space-shared-files, date-shared-files: a study with an image whose file is that of
  another study, as in an index where an import was once given the number of a file
  that was gone, goes without that file, which the other study still opens. When the
  index cannot be asked, no file leaves the disk: they all wait in the delete queue.
  Studies with no other file than that of a study that stays return no space, and do
  not stop the rule by space as a volume that returns none does;
- other-database: with both rules on and no free space, a local database that is
  not the default one loses no study, to a copy into it or to the timer, until the
  user chooses it, and the preview says so instead of listing studies. The full
  disk is still told. The database is found through the folder in the list, with
  a slash at its end or behind a link;
- rebuild-under-way: with both rules on and no free space, nothing is deleted from
  an index that is being rebuilt, or that an interrupted rebuild left half filled,
  whose studies are in no album and not locked yet, neither by the timer nor by an
  import, and the rules delete again once it ended;
- open-studies: a study that a window shows is neither listed nor deleted by either
  rule, nor is one opened after the rules read the studies, and both are deleted
  once no window shows them. The preview says that open studies are protected;
- own-periods: one day for the log entries deletes those and stops neither rule, and
  no days for them delete none and stop neither rule. One day in the condition of the
  rule by date stops that rule alone, and only then does the preview say that it is
  paused.
"""
from pathlib import Path
import subprocess, sys, tempfile
root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
from sources import source_path  # noqa: E402
import autoclean_harness  # noqa: E402
import harness_defaults  # the harness's preferences stay in its own process
opening_preview = sys.argv[1:] == ['--opening-preview']
revision = sys.argv[1] if len(sys.argv) > 1 and not opening_preview else None
# Deleting a series asks VRController for the file of its scissors state on the
# thread of the context, and Swift stops a main-actor method called from there.
if revision is None and 'public nonisolated static func getUniqueFilenameScissorState(' not in (root / 'Horos/Sources/VRController+State.swift').read_text():
    raise SystemExit('FAILED: the state file of a series is not reachable from the thread that deletes it')
# The modal loop of a warning serves neither the main queue nor the main actor
# when it runs inside one of their blocks, so the warnings come from the run loop.
if revision is None:
    service = (root / 'Horos/Sources/DatabaseCleanupService.swift').read_text()
    if 'Preferences Database window' in service or service.count('Preferences > Database (Database Auto-Cleaning)') != 4:
        raise SystemExit('FAILED: the alerts and the preview do not name the pane of the rules alike')
    for warning in ('showLimitSoonReachedWarning', 'showNoStudiesToDeleteWarning', 'showUnreturnedSpaceWarning', 'showDeletedStudiesNotice'):
        if f'onMainRunLoop {{ Self.{warning}(processGraph' not in service:
            raise SystemExit(f'FAILED: {warning} does not come from the main run loop')
def source(path):
    return (subprocess.check_output(['git', 'show', f'{revision}:{path}']).decode()
            if revision else (root / path).read_text())
swift = revision is None and source_path('DicomDatabase+Clean').suffix == '.swift'
if not swift:
    clean = source('Horos/Sources/DicomDatabase+Clean.mm')
    clean = (clean[clean.index('// Both the preview') if '// Both the preview' in clean else clean.index('-(void)cleanOldStuff'):(clean.index('static BOOL _showingClean') if 'static BOOL _showingClean' in clean else clean.index('-(void)cleanForFreeSpace {'))] +
             clean[clean.index('-(void)cleanForFreeSpaceMB:'):clean.rindex('@end')])
context = ''
if not swift:
    # The context of that revision, with the queue helper its methods call.
    context = source('Nitrogen/Sources/N2ManagedDatabase.mm')
    # The later ones have the queue helper there, which the earlier ones did not use.
    helper = context.find('void N2ManagedObjectContextPerformAndWait')
    context = ((context[helper:context.index('@implementation N2ManagedObjectContext')] if helper >= 0 else '') +
               context[context.index('- (void)performAfterSuccessfulSave:'):context.index('-(NSManagedObject*)existingObjectWithID:')])
harness = r'''
#import <Cocoa/Cocoa.h>
#import <CoreData/CoreData.h>
#import <objc/runtime.h>
#include <unistd.h>
#include <errno.h>
#define MAXSTUDYDELETE 50
#define N2LogExceptionWithStackTrace(e) NSLog(@"Exception: %@", e)
static NSString *_O2AddToDBAnywayNotification=@"refresh1", *_O2AddToDBAnywayCompleteNotification=@"refresh2", *OsirixAddToDBNotification=@"refresh3", *OsirixAddToDBCompleteNotification=@"refresh4";
static BOOL _cleanForFreeSpaceLimitSoonReachedDisplayed;
static BOOL rejectDeletion, rejectEligibility;
static int measurements, capacityMode;
static NSString *fixtureDirectory;
static void check(BOOL ok, NSString *message) { if (!ok) { NSLog(@"FAIL: %@",message); exit(1); } }
@interface NSFileManager (CapacityFixture)
- (NSDictionary *)fixtureAttributes:(NSString *)path error:(NSError **)error;
@end
@implementation NSFileManager (CapacityFixture)
- (NSDictionary *)fixtureAttributes:(NSString *)path error:(NSError **)error {
    if (![path isEqual:fixtureDirectory]) return [self fixtureAttributes:path error:error];
    measurements++;
    if (capacityMode==1 && measurements>1) return nil;
    return @{NSFileSystemSize:@(1000ULL*1024*1024), NSFileSystemFreeSize:@((capacityMode==2 && measurements>1 ? 200ULL:0ULL)*1024*1024)};
}
@end
@interface AppController : NSObject
+ (id)sharedAppController;
- (BOOL)isSessionInactive;
@end
@implementation AppController
+ (id)sharedAppController { static id app; if (!app) app=[self new]; return app; }
- (BOOL)isSessionInactive { return NO; }
@end
@interface NSThread (TestOperations)
@property double progress;
- (void)enterOperation;
- (void)exitOperation;
@end
@implementation NSThread (TestOperations)
- (void)enterOperation {} - (void)exitOperation {} - (double)progress { return 0; } - (void)setProgress:(double)p {}
@end
@interface N2ManagedObjectContext : NSManagedObjectContext {
    NSMutableArray *_afterSuccessfulSaveActions, *_nextSuccessfulSaveActions, *_discardedChangesActions;
    BOOL _defersSaves, _atomicChangesCancelled;
}
@property(readonly) BOOL defersSaves;
- (BOOL)performAtomicChanges:(BOOL (^)(NSError **))changes error:(NSError **)error;
@end
@implementation N2ManagedObjectContext
CONTEXT
@end
@interface DicomStudy : NSManagedObject
@property(retain) NSNumber *lockedStudy;
@property(retain) NSString *comment, *comment2, *comment3, *comment4, *studyName, *patientID, *patientUID;
@property(retain) NSDate *date, *dateAdded, *dateOpened;
@property(retain) NSSet *series;
- (NSSet *)albums;
- (NSString *)type;
- (NSString *)studyInstanceUID;
@end
@implementation DicomStudy
@dynamic lockedStudy, comment, comment2, comment3, comment4, studyName, patientID, patientUID, date, dateAdded, dateOpened, series;
- (id)valueForKey:(NSString *)key {
    if (rejectEligibility && [key isEqual:@"comment"] && [self.patientUID isEqual:@"patient0002"])
        [NSException raise:@"FixtureEligibilityFailure" format:@"Cannot evaluate study comments"];
    return [super valueForKey:key];
}
- (NSString *)type { return @"Study"; }
- (NSString *)studyInstanceUID { return self.patientUID; }
- (NSSet *)albums { return [self.patientID isEqual:@"album"] ? [NSSet setWithObject:@1] : [NSSet set]; }
- (BOOL)validateForDelete:(NSError **)error {
    if (rejectDeletion) { if (error) *error=[NSError errorWithDomain:@"Fixture" code:1 userInfo:nil]; return NO; }
    return [super validateForDelete:error];
}
@end
@interface DicomSeries : NSManagedObject
@property(retain) NSSet *images;
@end
@implementation DicomSeries
@dynamic images;
@end
@interface DicomImage : NSManagedObject
@property(retain) NSString *completePath;
@property(retain) NSNumber *inDatabaseFolder;
@end
@implementation DicomImage
@dynamic completePath, inDatabaseFolder;
@end
@interface DicomDatabase : NSObject { NSRecursiveLock *_cleanLock; }
@property(retain) N2ManagedObjectContext *managedObjectContext;
@property(retain) NSString *dataBaseDirPath;
@property BOOL isReadOnly, isLocal;
- (id)studyEntity;
- (NSArray *)objectsForEntity:(id)entity;
- (BOOL)save:(NSError **)error;
- (void)cleanForFreeSpaceMB:(NSInteger)mb;
- (void)cleanOldStuff;
- (NSDictionary *)automaticCleanupPreview;
- (NSInteger)cleanupThresholdForAttributes:(NSDictionary *)attributes;
- (void)cleanForFreeSpace;
- (BOOL)tryLock;
- (void)lock;
- (void)unlock;
- (id)logEntryEntity;
- (NSArray *)objectsForEntity:(id)entity predicate:(NSPredicate *)predicate;
- (void)save;
@end
@implementation DicomDatabase
- (id)init { if ((self=[super init])) { _cleanLock=[NSRecursiveLock new]; self.isLocal=YES; } return self; }
- (void)cleanForFreeSpace {} // Space path is exercised separately.
- (void)lock { [self.managedObjectContext lock]; }
- (BOOL)tryLock { return [self.managedObjectContext tryLock]; }
- (void)unlock { [self.managedObjectContext unlock]; }
- (id)logEntryEntity { return @"LogEntry"; }
- (NSArray *)objectsForEntity:(id)entity predicate:(NSPredicate *)predicate { return @[]; }
- (void)save { [self save:NULL]; }
- (id)studyEntity { return @"Study"; }
- (NSArray *)objectsForEntity:(id)entity { return [self.managedObjectContext executeFetchRequest:[NSFetchRequest fetchRequestWithEntityName:entity] error:NULL]; }
- (BOOL)save:(NSError **)error { return [self.managedObjectContext save:error]; }
- (void)_cleanForFreeSpaceLimitSoonReachedWarning {}
- (void)_cleanDisplayWarningAboutTryingToDeleteRecentlyAddedStudy {}
CLEAN
@end
static NSAttributeDescription *attr(NSString *name, NSAttributeType type) {
    NSAttributeDescription *a=[NSAttributeDescription new];a.name=name;a.attributeType=type;a.optional=YES;return a;
}
static NSRelationshipDescription *rel(NSString *name, NSEntityDescription *dest) {
    NSRelationshipDescription *r=[NSRelationshipDescription new];r.name=name;r.destinationEntity=dest;r.minCount=0;r.maxCount=0;r.optional=YES;r.deleteRule=NSCascadeDeleteRule;return r;
}
int main(int argc, char **argv) { @autoreleasepool {
    NSString *mode=[NSString stringWithUTF8String:argv[1]];
    BOOL dateMode=[mode hasPrefix:@"date-"];
    fixtureDirectory=[NSString stringWithUTF8String:argv[2]];
    method_exchangeImplementations(class_getInstanceMethod(NSFileManager.class,@selector(attributesOfFileSystemForPath:error:)),class_getInstanceMethod(NSFileManager.class,@selector(fixtureAttributes:error:)));
    NSManagedObjectModel *model=[NSManagedObjectModel new];
    NSEntityDescription *study=[NSEntityDescription new], *series=[NSEntityDescription new], *image=[NSEntityDescription new];
    study.name=@"Study";study.managedObjectClassName=@"DicomStudy";
    series.name=@"Series";series.managedObjectClassName=@"DicomSeries";
    image.name=@"Image";image.managedObjectClassName=@"DicomImage";
    NSMutableArray *props=[NSMutableArray array];
    for (NSString *key in @[@"comment",@"comment2",@"comment3",@"comment4",@"name",@"studyName",@"patientID",@"patientUID"]) [props addObject:attr(key,NSStringAttributeType)];
    for (NSString *key in @[@"date",@"dateAdded",@"dateOpened"]) [props addObject:attr(key,NSDateAttributeType)];
    NSRelationshipDescription *children=rel(@"series",series), *parent=rel(@"study",study);
    parent.maxCount=1; parent.deleteRule=NSNullifyDeleteRule; parent.inverseRelationship=children; children.inverseRelationship=parent;
    NSRelationshipDescription *images=rel(@"images",image), *owner=rel(@"series",series);
    owner.maxCount=1; owner.deleteRule=NSNullifyDeleteRule; owner.inverseRelationship=images; images.inverseRelationship=owner;
    [props addObject:attr(@"lockedStudy",NSBooleanAttributeType)];[props addObject:attr(@"reportURL",NSStringAttributeType)];[props addObject:children];study.properties=props;
    NSMutableArray *seriesProps=[NSMutableArray arrayWithArray:@[images,parent,attr(@"modality",NSStringAttributeType)]], *imageProps=[NSMutableArray arrayWithArray:@[owner,attr(@"generatedByOsiriX",NSBooleanAttributeType)]];
    for (NSString *key in @[@"comment",@"comment2",@"comment3",@"comment4"]) { [seriesProps addObject:attr(key,NSStringAttributeType)];[imageProps addObject:attr(key,NSStringAttributeType)]; }
    series.properties=[seriesProps arrayByAddingObjectsFromArray:@[attr(@"dateOpened",NSDateAttributeType),attr(@"seriesSOPClassUID",NSStringAttributeType),attr(@"seriesInstanceUID",NSStringAttributeType),attr(@"name",NSStringAttributeType)]];image.properties=[imageProps arrayByAddingObjectsFromArray:@[attr(@"scale",NSFloatAttributeType),attr(@"storedIsKeyImage",NSBooleanAttributeType),attr(@"completePath",NSStringAttributeType),attr(@"pathString",NSStringAttributeType),attr(@"inDatabaseFolder",NSBooleanAttributeType)]];model.entities=@[study,series,image];
    NSPersistentStoreCoordinator *psc=[[NSPersistentStoreCoordinator alloc] initWithManagedObjectModel:model];
    check([psc addPersistentStoreWithType:NSSQLiteStoreType configuration:nil URL:[NSURL fileURLWithPath:[fixtureDirectory stringByAppendingPathComponent:@"index.sqlite"]] options:nil error:NULL]!=nil,@"create SQLite");
    N2ManagedObjectContext *ctx=[[N2ManagedObjectContext alloc] initWithConcurrencyType:NSConfinementConcurrencyType];ctx.persistentStoreCoordinator=psc;
    DicomDatabase *db=[mode isEqual:@"remote-overrides"]?[NSClassFromString(@"RemoteStandIn") new]:[DicomDatabase new];db.managedObjectContext=ctx;db.dataBaseDirPath=fixtureDirectory;
    int count=[mode hasSuffix:@"batch"]?55:([mode isEqual:@"space-no-return"]?120:([mode isEqual:@"space-linked"]?5:([mode isEqual:@"user-work"]?6:([mode isEqual:@"masks-and-comments"]?14:([mode isEqual:@"comments-from-files"]?8:3)))));
    NSMutableArray *paths=[NSMutableArray array];
    for(int i=0;i<count;i++) {
        DicomStudy *s=[NSEntityDescription insertNewObjectForEntityForName:@"Study" inManagedObjectContext:ctx];
        s.date=s.dateAdded=[NSDate dateWithTimeIntervalSinceNow:-86400*(i+1)];s.lockedStudy=@NO;
        s.patientUID=[NSString stringWithFormat:@"patient%04d",i];
        if (dateMode) s.date=s.dateAdded=[NSDate dateWithTimeIntervalSinceNow:-86400*(i+20)];
        if ([mode isEqual:@"date-recent"]) s.dateAdded=[NSDate date];
        if ([mode isEqual:@"date-group-recent"]) { s.patientUID=@"same-patient"; if(i==2)s.date=[NSDate date]; }
        if ([mode isEqual:@"date-batch"]) s.patientUID=@"same-patient";
        DicomSeries *se=[NSEntityDescription insertNewObjectForEntityForName:@"Series" inManagedObjectContext:ctx];
        DicomImage *im=[NSEntityDescription insertNewObjectForEntityForName:@"Image" inManagedObjectContext:ctx];
        im.inDatabaseFolder=@NO;
        im.completePath=[fixtureDirectory stringByAppendingPathComponent:[NSString stringWithFormat:@"image%d.dcm",i]];
        check([[@"original pixels" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:im.completePath atomically:YES],@"create original");[paths addObject:im.completePath];
        se.images=[NSSet setWithObject:im];s.series=[NSSet setWithObject:se];
        if ([mode hasSuffix:@"protected"]) { if(i==0)s.lockedStudy=@YES; if(i==1)s.patientID=@"album"; if(i==2)s.comment=@"keep"; }
    }
    check([ctx save:NULL],@"initial durable index");
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"dontDeleteStudiesWithComments"];
    rejectDeletion=[mode hasSuffix:@"save-failure"];
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    [defaults setInteger:30 forKey:@"LOGCLEANINGDAYS"];
    [defaults setInteger:2 forKey:@"AUTOCLEANINGDATEPRODUCEDDAYS"];
    [defaults setInteger:2 forKey:@"AUTOCLEANINGDATEOPENEDDAYS"];
    [defaults setBool:dateMode && ![mode isEqual:@"date-disabled"] forKey:@"AUTOCLEANINGDATE"];
    [defaults setBool:YES forKey:@"AUTOCLEANINGDATEPRODUCED"];
    [defaults setBool:NO forKey:@"AUTOCLEANINGDATEOPENED"];
    [defaults setBool:![mode isEqual:@"date-keep-linked"] forKey:@"AUTOCLEANINGDELETEORIGINAL"];
    [defaults setBool:NO forKey:@"AUTOCLEANINGCOMMENTS"];
    [defaults setBool:!dateMode forKey:@"AUTOCLEANINGSPACE"];
    [defaults setObject:@"100" forKey:@"AUTOCLEANINGSPACESIZE"];
    rejectEligibility=[mode isEqual:@"date-eligibility-failure"];
    capacityMode=[mode isEqual:@"space-failure"]?1:([mode isEqual:@"target"]?2:([mode isEqual:@"space-synchronous"]?3:0));
    if ([mode hasSuffix:@"dirty"]) [[db objectsForEntity:@"Study"][0] setComment:@"unrelated pending edit"];
    db.isReadOnly=[mode isEqual:@"readonly"];
    db.isLocal=![mode isEqual:@"remote"] && ![mode isEqual:@"remote-overrides"];
    OPENING_PREVIEW_CHECKS
    SPACE_RETURN_CHECKS
    __block int notifications=0;
    id token=[NSNotificationCenter.defaultCenter addObserverForName:_O2AddToDBAnywayNotification object:db queue:nil usingBlock:^(NSNotification *n){notifications++;}];
    if ([db respondsToSelector:@selector(cleanupThresholdForAttributes:)]) {
        NSDictionary *capacity=@{NSFileSystemSize:@(1000ULL*1048576)};
        [defaults setObject:@"-10" forKey:@"AUTOCLEANINGSPACESIZE"];
        check([db cleanupThresholdForAttributes:capacity]==100,@"percentage threshold uses volume capacity");
        for (NSString *value in @[@"0",@"1e309",@"1e30"]) {
            [defaults setObject:value forKey:@"AUTOCLEANINGSPACESIZE"];
            check([db cleanupThresholdForAttributes:capacity]==0,@"invalid threshold cannot trigger cleanup");
        }
        [defaults setObject:@"100" forKey:@"AUTOCLEANINGSPACESIZE"];
    }
    if ([db respondsToSelector:@selector(automaticCleanupPreview)]) {
        BOOL dirtyBefore=ctx.hasChanges;
        NSDictionary *preview=[db automaticCleanupPreview];
        check(ctx.hasChanges==dirtyBefore,@"preview does not mutate context");
        for (NSString *path in paths)
            check([[NSData dataWithContentsOfFile:path] isEqual:[@"original pixels" dataUsingEncoding:NSUTF8StringEncoding]],@"preview preserves all originals");
        if (![mode hasSuffix:@"dirty"]) {
            int expectedPreview = [mode hasSuffix:@"batch"] ? 50 : 3;
            if ([mode isEqual:@"space-limit-soon"]) capacityMode=0; // the preview still sees no free space
            if ([mode hasSuffix:@"protected"] || [mode isEqual:@"readonly"] || [mode isEqual:@"remote"] || [mode isEqual:@"remote-overrides"] ||
                [mode isEqual:@"date-disabled"] || [mode isEqual:@"date-recent"] ||
                [mode isEqual:@"date-group-recent"] || [mode isEqual:@"date-eligibility-failure"]) expectedPreview=0;
            check([preview[@"rows"] count]==expectedPreview,@"preview candidates match active production eligibility");
        }
        measurements=0; // The preview's capacity read must not consume the injected cleanup failure.
    }
    if ([mode isEqual:@"remote-overrides"]) {
        REMOTE_CHECKS
    } else if ([mode isEqual:@"space-synchronous"]) {
        SYNCHRONOUS_CHECKS
    } else if ([mode isEqual:@"space-limit-soon"]) {
        LIMIT_CHECKS
    } else if ([mode isEqual:@"date-initiated"]) {
        INITIATED_CHECKS
    } else if (dateMode) [db cleanOldStuff]; else [db cleanForFreeSpaceMB:100];
    int deleted=([mode isEqual:@"batch"]?50:([mode isEqual:@"target"]||[mode isEqual:@"space-failure"]||[mode isEqual:@"space-synchronous"]?1:0));
    if (dateMode) deleted=[mode isEqual:@"date-batch"]?50:([mode isEqual:@"date-success"]||[mode isEqual:@"date-initiated"]||[mode isEqual:@"date-keep-linked"]?count:0);
    NSManagedObjectContext *reader=[[NSManagedObjectContext alloc] initWithConcurrencyType:NSConfinementConcurrencyType];reader.persistentStoreCoordinator=psc;
    check([reader countForFetchRequest:[NSFetchRequest fetchRequestWithEntityName:@"Study"] error:NULL]==count-deleted,@"durable study count");
    int remaining=0;for(NSString *p in paths) if([NSFileManager.defaultManager fileExistsAtPath:p]) { remaining++; check([[NSData dataWithContentsOfFile:p] isEqual:[@"original pixels" dataUsingEncoding:NSUTF8StringEncoding]],@"preserved bytes unchanged"); }
    check(remaining==([mode isEqual:@"date-keep-linked"]?count:count-deleted),@"original bytes preserved or removed only after commit");
    check(notifications==(deleted>0?1:0),@"refresh after even one deletion");
    check(ctx.hasChanges==[mode hasSuffix:@"dirty"],@"rollback cleanup preserves unrelated pending work");
    [NSNotificationCenter.defaultCenter removeObserver:token];
    NSLog(@"PASS %@: %d committed deletions, %d original files preserved",mode,deleted,remaining);
} }
'''
# The Swift category is compiled against the same stand-ins, declared in a header
# Swift imports. The checks and the fixture (main, below) are the same text.
OPENING_CONTEXT = r'''
@interface OpeningContext : N2ManagedObjectContext
@property NSInteger fault;
@property NSInteger historyReads;
@property NSInteger workReads;
@end
@implementation OpeningContext
- (NSArray *)executeFetchRequest:(NSFetchRequest *)request error:(NSError **)error {
    if (request.resultType == NSDictionaryResultType && [request.entity.name isEqual:@"Series"] && [request.predicate.predicateFormat containsString:@"dateOpened"]) {
        self.historyReads++;
        if (self.fault==1) {
            if (error) *error=[NSError errorWithDomain:@"Fixture" code:2 userInfo:nil];
            return nil;
        }
        if (self.fault==2) return @[@{@"dateOpened":NSDate.date}];
    }
    BOOL readsReports=request.resultType == NSManagedObjectIDResultType && [request.entityName isEqual:@"Study"];
    BOOL readsMarks=request.resultType == NSDictionaryResultType && [request.predicate.predicateFormat containsString:@"storedIsKeyImage"];
    if (readsReports || readsMarks) self.workReads++;
    if ((readsReports && self.fault==3) || (readsMarks && self.fault==4)) {
        if (error) *error=[NSError errorWithDomain:@"Fixture" code:3 userInfo:nil];
        return nil;
    }
    if (readsMarks && self.fault==5) return @[@{@"series.study":@"not a study"}];
    return [super executeFetchRequest:request error:error];
}
@end
'''
OPENING_PREVIEW_CHECKS = r'''
    if ([mode isEqual:@"date-opening-preview"]) {
        OpeningContext *reader=(OpeningContext *)ctx;
        [defaults setBool:YES forKey:@"AUTOCLEANINGDATEOPENED"];
        [defaults setInteger:30 forKey:@"AUTOCLEANINGDATEOPENEDDAYS"];
        [defaults setBool:NO forKey:@"AUTOCLEANINGDATEPRODUCED"];
        NSArray *studies=[db objectsForEntity:@"Study"];
        DicomStudy *first=studies[0], *other=studies[1], *control=studies[2];
        first.patientUID=other.patientUID=@"A"; control.patientUID=@"B";
        first.dateAdded=[NSDate dateWithTimeIntervalSinceNow:-86400*90];
        other.dateAdded=other.dateOpened=[NSDate dateWithTimeIntervalSinceNow:-86400*60];
        control.dateAdded=control.dateOpened=[NSDate dateWithTimeIntervalSinceNow:-86400*45];
        first.studyName=@"A0"; other.studyName=@"A1"; control.studyName=@"B2";
        check([ctx save:NULL],@"save three synthetic studies");
        NSDictionary *empty=[db automaticCleanupPreview];
        check(!empty[@"error"] && [empty[@"rows"] count]==3,@"an empty history allows the date-added fallback");
        [first.series.anyObject setValue:[NSDate dateWithTimeIntervalSinceNow:-86400] forKey:@"dateOpened"];
        check([ctx save:NULL],@"save a recent opening");
        for (int space=0; space<2; space++) {
            [defaults setBool:!space forKey:@"AUTOCLEANINGDATE"];
            [defaults setBool:space forKey:@"AUTOCLEANINGSPACE"];
            [defaults setInteger:1 forKey:@"AutocleanSpaceMode"];
            reader.fault=0;
            NSDictionary *recent=[db automaticCleanupPreview];
            NSArray *expected=space ? @[@"A1",@"B2",@"A0"] : @[@"B2"];
            check(!recent[@"error"] && [[recent[@"rows"] valueForKey:@"study"] isEqual:expected],@"the last opening controls retention and priority");
            for (int fault=1; fault<=2; fault++) {
                reader.fault=fault;
                NSDictionary *failed=[db automaticCleanupPreview];
                check([failed[@"error"] boolValue] && [failed[@"rows"] count]==0,@"a failed or malformed history stops the preview");
            }
        }
        NSInteger reads=reader.historyReads;
        for (int mode=0; mode<=2; mode+=2) {
            [defaults setInteger:mode forKey:@"AutocleanSpaceMode"];
            NSDictionary *space=[db automaticCleanupPreview];
            check(!space[@"error"] && [space[@"rows"] count]==3,@"space priority by acquisition or date added is independent");
        }
        [defaults setBool:YES forKey:@"AUTOCLEANINGDATE"];
        [defaults setBool:NO forKey:@"AUTOCLEANINGDATEOPENED"];
        [defaults setBool:YES forKey:@"AUTOCLEANINGDATEPRODUCED"];
        [defaults setInteger:1 forKey:@"AutocleanSpaceMode"];
        [defaults setObject:@"0" forKey:@"AUTOCLEANINGSPACESIZE"];
        NSDictionary *date=[db automaticCleanupPreview];
        check(!date[@"error"] && [date[@"rows"] count]==3,@"an inactive space rule does not block the acquisition rule");
        check(reader.historyReads==reads && !ctx.hasChanges,@"independent previews do not read history or modify studies");
        return;
    }
'''
# Free space that only moves when the files of a study go from the disk.
RETURNING_CAPACITY = r'''
static NSDictionary *capacity(unsigned long long free) { return @{NSFileSystemSize:@(1000ULL*1024*1024), NSFileSystemFreeSize:@(free)}; }
static NSUInteger filesLeft(NSArray *paths) {
    NSUInteger left=0;
    for (NSString *path in paths) left+=[NSFileManager.defaultManager fileExistsAtPath:path];
    return left;
}
static void spinMainRunLoop(void) { while (CFRunLoopRunInMode(kCFRunLoopDefaultMode,0.05,true)==kCFRunLoopRunHandledSource) {} }
'''
SPACE_RETURN_CHECKS = r'''
    if ([mode isEqual:@"batch"]) capacityOverride=^NSDictionary *{ return capacity(4096ULL*(count-filesLeft(paths))); };
    alerts=[NSMutableArray array];
    NSUInteger (^studiesLeft)(void)=^NSUInteger{ return [ctx countForFetchRequest:[NSFetchRequest fetchRequestWithEntityName:@"Study"] error:NULL]; };
    if ([mode isEqual:@"space-no-return"]) {
        __block unsigned long long megabytes=50;
        __block BOOL returns=NO;
        capacityOverride=^NSDictionary *{ return capacity(megabytes*1024*1024+(returns ? 4096ULL*(count-filesLeft(paths)) : 0)); };
        check([[db automaticCleanupPreview][@"rows"] count]==50,@"the preview lists studies before anything is known");
        NSDate *start=[NSDate date];
        [db cleanForFreeSpaceMB:100];
        check(studiesLeft()==117 && filesLeft(paths)==117,@"three studies that return no space stop the rule");
        check(-start.timeIntervalSinceNow<10,@"the rule waits little before it believes that nothing returned");
        for (int pass=0; pass<3; pass++) { [db cleanForFreeSpaceMB:100]; [db cleanForFreeSpace]; [db cleanOldStuff]; }
        megabytes=59; [db cleanForFreeSpaceMB:100];
        megabytes=41; [db cleanForFreeSpaceMB:100];
        check(studiesLeft()==117,@"no pass deletes anything while the free space stays about the same");
        NSDictionary *stopped=[db automaticCleanupPreview];
        check([stopped[@"rows"] count]==0 && [stopped[@"summary"] rangeOfString:@"is stopped"].location!=NSNotFound,@"the preview says that the rule is stopped");
        spinMainRunLoop();
        check(alerts.count==2 && [alerts[0] hasPrefix:@"Deleting studies is not freeing space"],@"one warning about the space");
        check([alerts[1] containsString:@"Studies deleted: 3."],@"and, when it closes, one notice of the studies deleted");
        for (NSNumber *moved in @[@60,@50,@40]) {
            NSUInteger before=studiesLeft();
            megabytes=moved.unsignedLongLongValue;
            for (int pass=0; pass<3; pass++) [db cleanForFreeSpaceMB:100];
            check(studiesLeft()==before-1,@"after the free space moves, one more study is tried");
        }
        megabytes=200; [db cleanForFreeSpaceMB:100];
        megabytes=40; returns=YES;
        [db cleanForFreeSpaceMB:100];
        check(studiesLeft()==64 && filesLeft(paths)==64,@"the rule goes on, up to its limit, when deletions return space");
        spinMainRunLoop();
        check(alerts.count==2,@"the warning shows once, and the studies deleted since wait for the next notice");
        return;
    }
    if ([mode isEqual:@"space-no-candidates"]) {
        NSArray *studies=[[db objectsForEntity:@"Study"] sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"patientUID" ascending:YES]]];
        DicomStudy *recent=studies[0];
        // Enough space while fewer files than `enoughBelow` are left.
        __block NSUInteger enoughBelow=3;
        capacityOverride=^NSDictionary *{ return capacity(filesLeft(paths)<enoughBelow ? 200ULL*1024*1024 : 4096ULL*(count-filesLeft(paths))); };
        NSUInteger (^told)(void)=^NSUInteger{
            spinMainRunLoop();
            return [alerts filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"self CONTAINS 'cannot find studies to delete'"]].count;
        };
        recent.dateAdded=[NSDate dateWithTimeIntervalSinceNow:-3600];
        check([ctx save:NULL],@"save a study added an hour ago");
        [db cleanForFreeSpaceMB:100];
        check(studiesLeft()==2 && told()==0,@"the space came back, and the user is told that no study can be deleted");
        enoughBelow=0;
        rejectDeletion=YES;
        [db cleanForFreeSpaceMB:100];
        check(studiesLeft()==2 && told()==0,@"a deletion that could not be saved is told as no study to delete");
        rejectDeletion=NO;
        [db cleanForFreeSpaceMB:100];
        check(studiesLeft()==1 && told()==1,@"the last candidate went, the space is still missing, and the user is not told");
        for (int pass=0; pass<3; pass++) [db cleanForFreeSpaceMB:100];
        check(told()==1,@"each pass tells it again");
        // Kept for another reason than its date, after the space came back once.
        recent.dateAdded=[NSDate dateWithTimeIntervalSinceNow:-86400]; recent.lockedStudy=@YES;
        check([ctx save:NULL],@"lock the study");
        [db cleanForFreeSpaceMB:100];
        check(told()==1,@"another reason for the same lack of space is told again");
        enoughBelow=3; [db cleanForFreeSpaceMB:100];
        enoughBelow=0; [db cleanForFreeSpaceMB:100];
        check(studiesLeft()==1 && told()==2,@"without a study added in the last hours, the user is not told, or not again once the space came back");
        return;
    }
    if ([mode isEqual:@"space-linked"]) {
        // 0: linked. 1: linked, with a report in the folder. 2: linked and copied. 3: copied. 4: copied, and its file is gone.
        NSString *folder=[fixtureDirectory stringByAppendingPathComponent:@"db"];
        check([NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:NO attributes:nil error:NULL],@"create the folder");
        db.dataBaseDirPath=folder;
        NSArray *studies=[[db objectsForEntity:@"Study"] sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"patientUID" ascending:YES]]];
        NSMutableArray *inFolder=[NSMutableArray array];
        for (int i=0; i<5; i++) {
            DicomStudy *s=studies[i]; s.studyName=[NSString stringWithFormat:@"S%d",i];
            if (i==0) continue;
            NSString *name=[NSString stringWithFormat:@"db/copy%d.dcm",i], *path=[fixtureDirectory stringByAppendingPathComponent:name];
            if (i!=4) { check([@"copied pixels" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL],@"create copy"); [inFolder addObject:path]; }
            DicomImage *copy=i<3 ? [NSEntityDescription insertNewObjectForEntityForName:@"Image" inManagedObjectContext:ctx] : [[[s.series anyObject] images] anyObject];
            copy.completePath=name; copy.inDatabaseFolder=@YES;
            if (i<3) {
                NSManagedObject *se=[NSEntityDescription insertNewObjectForEntityForName:@"Series" inManagedObjectContext:ctx];
                [se setValue:i==1 ? @"1.2.840.10008.5.1.4.1.1.88.11" : @"1.2.840.10008.5.1.4.1.1.2" forKey:@"seriesSOPClassUID"];
                [se setValue:[NSSet setWithObject:copy] forKey:@"images"];[se setValue:s forKey:@"study"];
            }
        }
        check([ctx save:NULL],@"save the linked studies");
        NSArray *all=[paths arrayByAddingObjectsFromArray:inFolder];
        NSUInteger files=filesLeft(all);
        capacityOverride=^NSDictionary *{ return capacity(4096ULL*(files-filesLeft(all))); };
        NSArray *(^listed)(void)=^NSArray *{ return [[[db automaticCleanupPreview][@"rows"] valueForKey:@"study"] sortedArrayUsingSelector:@selector(compare:)]; };
        NSArray *(^left)(void)=^NSArray *{ return [[[db objectsForEntity:@"Study"] valueForKey:@"studyName"] sortedArrayUsingSelector:@selector(compare:)]; };
        [defaults setBool:NO forKey:@"AUTOCLEANINGDELETEORIGINAL"];
        check([listed() isEqual:@[@"S2",@"S3",@"S4"]],@"the preview leaves out the studies with only linked originals");
        [defaults setBool:YES forKey:@"AUTOCLEANINGDELETEORIGINAL"];
        check([listed() isEqual:@[@"S0",@"S1",@"S2",@"S3",@"S4"]],@"originals of the same volume free space when they are deleted");
        [defaults setBool:NO forKey:@"AUTOCLEANINGDELETEORIGINAL"];
        [db cleanForFreeSpaceMB:100];
        check([left() isEqual:@[@"S0",@"S1",@"S4"]],@"a study with nothing to free stays in the index");
        check(filesLeft(paths)==paths.count && filesLeft(inFolder)==1,@"only the copies of the deleted studies go");
        [defaults setBool:YES forKey:@"AUTOCLEANINGDELETEORIGINAL"];
        [db cleanForFreeSpaceMB:100];
        check([left() isEqual:@[@"S4"]],@"the linked studies go with their originals");
        spinMainRunLoop();
        check(alerts.count==2 && [alerts[0] containsString:@"cannot find studies to delete"] && [alerts[1] containsString:@"Studies deleted: 4."],@"no warning about the space when the deletions return it: what is left cannot be deleted, and the notice");
        return;
    }
    if ([mode isEqual:@"user-work"]) {
        // 0: a report. 1: ROIs. 2: a key image. 3: a ROI report left empty, and an image shown enlarged.
        // 4: an empty path of a report. 5: a ROI report never counted.
        OpeningContext *reader=(OpeningContext *)ctx;
        NSArray *studies=[[db objectsForEntity:@"Study"] sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"patientUID" ascending:YES]]];
        NSDictionary *counts=@{@1:@3, @3:@0, @5:NSNull.null};
        for (int i=0; i<6; i++) {
            DicomStudy *s=studies[i]; s.studyName=[NSString stringWithFormat:@"S%d",i];
            NSManagedObject *image=[[[s.series anyObject] images] anyObject];
            [image setValue:@NO forKey:@"storedIsKeyImage"];
            if (i==0) [s setPrimitiveValue:@"REPORTS/report.rtf" forKey:@"reportURL"];
            if (i==2) [image setValue:@YES forKey:@"storedIsKeyImage"];
            if (i==3) [image setValue:@1.5f forKey:@"scale"];
            if (i==4) [s setPrimitiveValue:@"" forKey:@"reportURL"];
            if (!counts[@(i)]) continue;
            NSManagedObject *se=[NSEntityDescription insertNewObjectForEntityForName:@"Series" inManagedObjectContext:ctx];
            DicomImage *rois=[NSEntityDescription insertNewObjectForEntityForName:@"Image" inManagedObjectContext:ctx];
            rois.completePath=[fixtureDirectory stringByAppendingPathComponent:[NSString stringWithFormat:@"rois%d.dcm",i]];
            if (counts[@(i)]!=NSNull.null) [rois setValue:counts[@(i)] forKey:@"scale"];
            [se setValue:@"OsiriX ROI SR" forKey:@"name"];[se setValue:@"1.2.840.10008.5.1.4.1.1.88.11" forKey:@"seriesSOPClassUID"];
            [se setValue:[NSSet setWithObject:rois] forKey:@"images"];[se setValue:s forKey:@"study"];
        }
        // The rule by date takes all of them but S4, acquired today.
        for (int i=0; i<6; i++) { DicomStudy *s=studies[i]; s.dateAdded=[NSDate dateWithTimeIntervalSinceNow:-86400*(i+20)]; s.date=i==4 ? [NSDate date] : s.dateAdded; }
        check([ctx save:NULL],@"save the studies with work");
        NSUInteger files=filesLeft(paths);
        capacityOverride=^NSDictionary *{ return capacity(4096ULL*(files-filesLeft(paths))); };
        NSArray *(^listed)(void)=^NSArray *{ return [[[db automaticCleanupPreview][@"rows"] valueForKey:@"study"] sortedArrayUsingSelector:@selector(compare:)]; };
        NSArray *(^left)(void)=^NSArray *{ return [[[db objectsForEntity:@"Study"] valueForKey:@"studyName"] sortedArrayUsingSelector:@selector(compare:)]; };
        NSArray *all=@[@"S0",@"S1",@"S2",@"S3",@"S4",@"S5"];
        __block int queueStarts=0;
        [NSNotificationCenter.defaultCenter addObserverForName:@"HarnessQueuedDeletion" object:nil queue:nil usingBlock:^(NSNotification *n) { if (alerts.count==0) queueStarts++; }];
        for (int date=0; date<2; date++) {
            [defaults setBool:date forKey:@"AUTOCLEANINGDATE"];
            [defaults setBool:!date forKey:@"AUTOCLEANINGSPACE"];
            [defaults setBool:YES forKey:@"dontDeleteStudiesWithComments"];
            NSDictionary *preview=[db automaticCleanupPreview];
            check([listed() isEqual:date ? @[@"S3"] : @[@"S3",@"S4"]],@"only the studies without work are listed");
            check([preview[@"summary"] containsString:@"Studies with comments, a report, ROIs, saved masks or key images are protected."],@"the preview says what is protected");
            for (int fault=3; fault<=5; fault++) {
                reader.fault=fault;
                NSDictionary *failed=[db automaticCleanupPreview];
                check([failed[@"error"] boolValue] && [failed[@"rows"] count]==0,@"no list when the work cannot be read");
                [db cleanForFreeSpaceMB:100]; [db cleanOldStuff];
                check([left() isEqual:all] && filesLeft(paths)==files,@"nothing is deleted when the work cannot be read");
            }
            NSInteger reads=reader.workReads;
            [defaults setBool:NO forKey:@"dontDeleteStudiesWithComments"];
            check([listed() isEqual:date ? @[@"S0",@"S1",@"S2",@"S3",@"S5"] : all],@"with the preference off they are listed, whether or not the work can be read");
            check([[db automaticCleanupPreview][@"summary"] containsString:@"Studies with comments, a report, ROIs, saved masks or key images may be deleted."],@"and the preview says so");
            check(![[db automaticCleanupPreview][@"summary"] containsString:@"A comment that came"],@"and nothing about whose comments they are");
            check(reader.workReads==reads,@"and the work is not read");
            reader.fault=0;
        }
        spinMainRunLoop();
        check(alerts.count==0 && queueStarts==0 && !ctx.hasChanges,@"no notice of deletions that did not happen");
        [defaults setBool:YES forKey:@"AUTOCLEANINGSPACE"];
        [defaults setBool:YES forKey:@"dontDeleteStudiesWithComments"];
        [db cleanOldStuff];
        check([left() isEqual:@[@"S0",@"S1",@"S2",@"S5"]],@"the rules delete only the studies without work");
        spinMainRunLoop();
        check(queueStarts==1,@"the files that the rule by date queued go before the notice, which stops the timer of the queue");
        check(alerts.count==2 && [alerts[0] containsString:@"cannot find studies to delete"] && [alerts[1] containsString:@"Studies deleted: 2."],@"one notice with what both rules deleted, after the warning about the space that is still missing");
        [defaults setBool:NO forKey:@"dontDeleteStudiesWithComments"];
        [db cleanForFreeSpaceMB:100];
        check(left().count==0,@"with the preference off the others go");
        [db cleanForFreeSpaceMB:100];
        spinMainRunLoop();
        check(alerts.count==2,@"the next batches do not show a warning or a notice each");
        return;
    }
    if ([mode isEqual:@"masks-and-comments"]) {
        // Kept, 0: a mask made here. 1: a comment of a series. 2: another field of it. 3: a comment of an image.
        // 4: another field of it. 5: a ROI report that could not be read.
        // Not kept, 6: a mask that came with the exam. 7: empty comments. 8: a trigger delay. 9: a ROI report left empty.
        // 10: a capture made here. 11: nothing. 13: a ROI report with no ROIs in the index, whose file is gone.
        // Kept, 12: a ROI report with no ROIs in the index, whose file cannot be read.
        NSArray *studies=[[db objectsForEntity:@"Study"] sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"patientUID" ascending:YES]]];
        NSString *emptied=nil;
        for (int i=0; i<14; i++) {
            DicomStudy *s=studies[i]; s.studyName=[NSString stringWithFormat:@"S%02d",i];
            s.date=s.dateAdded=[NSDate dateWithTimeIntervalSinceNow:-86400*(i+20)];
            NSManagedObject *se=[s.series anyObject], *image=[[se valueForKey:@"images"] anyObject];
            if (i==1) [se setValue:@"compare with the exam of May" forKey:@"comment"];
            if (i==2) [se setValue:@"second" forKey:@"comment2"];
            if (i==3) [image setValue:@"nodule 4.5" forKey:@"comment"];
            if (i==4) [image setValue:@"fourth" forKey:@"comment4"];
            if (i==7) for (NSManagedObject *o in @[se,image]) for (NSString *key in @[@"comment",@"comment2",@"comment3",@"comment4"]) [o setValue:@"" forKey:key];
            if (i==8) [image setValue:@"812.500000" forKey:@"comment"];
            if (i==10) [image setValue:@YES forKey:@"generatedByOsiriX"];
            BOOL mask=i==0 || i==6, rois=i==5 || i==9 || i==12 || i==13;
            if (!mask && !rois) continue;
            NSManagedObject *added=[NSEntityDescription insertNewObjectForEntityForName:@"Series" inManagedObjectContext:ctx];
            DicomImage *object=[NSEntityDescription insertNewObjectForEntityForName:@"Image" inManagedObjectContext:ctx];
            object.completePath=[fixtureDirectory stringByAppendingPathComponent:[NSString stringWithFormat:@"object%d.dcm",i]];
            [added setValue:mask ? @"SEG" : @"SR" forKey:@"modality"];[added setValue:mask ? @"Masks" : @"OsiriX ROI SR" forKey:@"name"];
            [added setValue:mask ? @"1.2.840.10008.5.1.4.1.1.66.4" : @"1.2.840.10008.5.1.4.1.1.88.11" forKey:@"seriesSOPClassUID"];
            if (i!=6) [object setValue:@YES forKey:@"generatedByOsiriX"];
            if (rois) [object setValue:@"1.2.3.4-0" forKey:@"comment"]; // the image its ROIs are of
            if (i==9 || i==12 || i==13) [object setValue:@0 forKey:@"scale"];
            if (i==9 || i==12) check([(i==9 ? @"emptied" : @"damaged") writeToFile:object.completePath atomically:YES encoding:NSUTF8StringEncoding error:NULL],@"write a ROI report");
            if (i==9) emptied=object.completePath;
            [added setValue:[NSSet setWithObject:object] forKey:@"images"];[added setValue:s forKey:@"study"];
        }
        check([ctx save:NULL],@"save the masks and the comments");
        NSUInteger files=filesLeft(paths);
        capacityOverride=^NSDictionary *{ return capacity(4096ULL*(files-filesLeft(paths))); };
        NSString *(^names)(NSArray *)=^NSString *(NSArray *of) { return [[of sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "]; };
        NSString *(^left)(void)=^NSString *{ return names([[db objectsForEntity:@"Study"] valueForKey:@"studyName"]); };
        NSString *kept=@"S00 S01 S02 S03 S04 S05 S12", *others=@"S06 S07 S08 S09 S10 S11 S13";
        NSString *all=names([[NSString stringWithFormat:@"%@ %@",kept,others] componentsSeparatedByString:@" "]);
        for (int date=0; date<2; date++) {
            [defaults setBool:date forKey:@"AUTOCLEANINGDATE"];
            [defaults setBool:!date forKey:@"AUTOCLEANINGSPACE"];
            for (int keeps=0; keeps<2; keeps++) {
                [defaults setBool:keeps forKey:@"dontDeleteStudiesWithComments"];
                NSDictionary *preview=[db automaticCleanupPreview];
                NSString *listed=names([preview[@"rows"] valueForKey:@"study"]);
                check(!preview[@"error"] && [listed isEqual:keeps ? others : all],[NSString stringWithFormat:@"the rule by %@ lists %@, with the preference %@",date ? @"date" : @"space",listed,keeps ? @"on" : @"off"]);
            }
        }
        check(!ctx.hasChanges,@"the previews change nothing");
        // Known to be empty since the previews: the file is not read again.
        check([@"changed" writeToFile:emptied atomically:YES encoding:NSUTF8StringEncoding error:NULL],@"write over the emptied report");
        [db cleanOldStuff];
        check([left() isEqual:kept],[@"the rule by date leaves " stringByAppendingString:left()]);
        [defaults setBool:NO forKey:@"AUTOCLEANINGDATE"];[defaults setBool:YES forKey:@"AUTOCLEANINGSPACE"];
        [db cleanForFreeSpaceMB:100];
        check([left() isEqual:kept],[@"the rule by space leaves " stringByAppendingString:left()]);
        [defaults setBool:NO forKey:@"dontDeleteStudiesWithComments"];
        [db cleanForFreeSpaceMB:100];
        check(left().length==0,[@"with the preference off, these stay: " stringByAppendingString:left()]);
        return;
    }
    if ([mode isEqual:@"comments-from-files"]) {
        // Not kept, 0: a comment of a series that came in the file. 1: one of the study. 2: both, and another filled automatically.
        // Kept, 3: one of a series, edited. 4: one of the study, edited. 5: one stored by an earlier version.
        // 6: one that came in the file, and another written here. 7: the one of the file, in a series, and one stored before in another.
        NSArray *studies=[[db objectsForEntity:@"Study"] sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"patientUID" ascending:YES]]];
        for (int i=0; i<8; i++) {
            DicomStudy *s=studies[i]; s.studyName=[NSString stringWithFormat:@"S%d",i];
            s.date=s.dateAdded=[NSDate dateWithTimeIntervalSinceNow:-86400*(i+20)];
            NSManagedObject *se=[s.series anyObject]; [se setValue:@"1.2.1" forKey:@"seriesInstanceUID"];
            void (^arrives)(NSString *,NSString *,NSString *)=^(NSString *series,NSString *field,NSString *text) {
                [series ? se : (NSManagedObject *)s setValue:text forKey:field];
                harness_comment_from_file(fixtureDirectory,s.studyInstanceUID,series,field,text);
            };
            if (i==0 || i==2 || i==3 || i==6 || i==7) arrives(@"1.2.1",@"comment",@"portable");
            if (i==1 || i==2 || i==4) arrives(nil,@"comment",@"fasting");
            if (i==2) arrives(@"1.2.1",@"comment2",@"protocol 3");
            if (i==3) [se setValue:@"portable, compare with May" forKey:@"comment"];
            if (i==4) s.comment=@"fasting, compare with May";
            if (i==5) [se setValue:@"portable" forKey:@"comment"];
            if (i==6) s.comment2=@"teaching";
            if (i==7) {
                NSManagedObject *other=[NSEntityDescription insertNewObjectForEntityForName:@"Series" inManagedObjectContext:ctx];
                [other setValue:@"1.2.2" forKey:@"seriesInstanceUID"];[other setValue:@"portable" forKey:@"comment"];[other setValue:s forKey:@"study"];
            }
        }
        check([ctx save:NULL],@"save the comments");
        NSUInteger files=filesLeft(paths);
        capacityOverride=^NSDictionary *{ return capacity(4096ULL*(files-filesLeft(paths))); };
        NSString *(^names)(NSArray *)=^NSString *(NSArray *of) { return [[of sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "]; };
        for (int date=0; date<2; date++) {
            [defaults setBool:date forKey:@"AUTOCLEANINGDATE"];
            [defaults setBool:!date forKey:@"AUTOCLEANINGSPACE"];
            NSDictionary *preview=[db automaticCleanupPreview];
            NSString *listed=names([preview[@"rows"] valueForKey:@"study"]);
            check([preview[@"summary"] containsString:@"A comment that came in the DICOM files does not protect its study."],@"the preview says that a comment of the files protects no study");
            check(!preview[@"error"] && [listed isEqual:@"S0 S1 S2"],[NSString stringWithFormat:@"the rule by %@ lists %@",date ? @"date" : @"space",listed]);
        }
        [db cleanForFreeSpaceMB:100];
        NSString *left=names([[db objectsForEntity:@"Study"] valueForKey:@"studyName"]);
        check([left isEqual:@"S3 S4 S5 S6 S7"],[@"the rule by space leaves " stringByAppendingString:left]);
        return;
    }
    if ([mode isEqual:@"queued-files"]) {
        NSMutableArray *old=[NSMutableArray array], *all=[NSMutableArray array];
        // Two studies the rule by date takes, and one that only the rule for space would, with files of `megabytes`.
        // The files are sparse: they take no space here, and count with their size.
        __block unsigned long long each=0;
        void (^write)(NSString *)=^(NSString *path) {
            check([NSData.data writeToFile:path atomically:YES] && truncate(path.fileSystemRepresentation,each*1024*1024)==0,@"create a file");
            [all addObject:path];
        };
        __block int started=0;
        [NSNotificationCenter.defaultCenter addObserverForName:@"HarnessQueuedDeletion" object:nil queue:nil usingBlock:^(NSNotification *n){started++;}];
        void (^seed)(unsigned long long)=^(unsigned long long megabytes) {
            spinMainRunLoop();
            for (NSManagedObject *s in [db objectsForEntity:@"Study"]) [ctx deleteObject:s];
            [old removeAllObjects]; [all removeAllObjects]; queuedFiles=nil; started=0; storageWarnings=0; each=megabytes;
            for (int i=0; i<3; i++) {
                DicomStudy *s=[NSEntityDescription insertNewObjectForEntityForName:@"Study" inManagedObjectContext:ctx];
                s.patientUID=s.studyName=[NSString stringWithFormat:@"S%d",i]; s.lockedStudy=@NO;
                s.date=s.dateAdded=[NSDate dateWithTimeIntervalSinceNow:-86400*(i<2 ? 30 : 1)];
                DicomSeries *se=[NSEntityDescription insertNewObjectForEntityForName:@"Series" inManagedObjectContext:ctx];
                DicomImage *im=[NSEntityDescription insertNewObjectForEntityForName:@"Image" inManagedObjectContext:ctx];
                im.inDatabaseFolder=@YES;
                im.completePath=[fixtureDirectory stringByAppendingPathComponent:[NSString stringWithFormat:@"copy%d.dcm",i]];
                write(im.completePath);
                if (i<2) [old addObject:im.completePath];
                se.images=[NSSet setWithObject:im];s.series=[NSSet setWithObject:se];
            }
            check([ctx save:NULL],@"save the studies");
        };
        capacityOverride=^NSDictionary *{ return capacity(each*(all.count-filesLeft(all))*1024*1024); };
        NSString *(^left)(void)=^NSString *{ return [[[[db objectsForEntity:@"Study"] valueForKey:@"studyName"] sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "]; };

        // The pass of the timer, with both rules. 100 MB are asked for.
        [defaults setBool:YES forKey:@"AUTOCLEANINGDATE"];
        seed(70); queuedFiles=old;
        NSDate *start=[NSDate date];
        [db cleanOldStuff];
        check([left() isEqual:@"S2"],[@"the files of the rule by date are enough, and these studies are left: " stringByAppendingString:left()]);
        check(filesLeft(all)==3 && -start.timeIntervalSinceNow<2,@"the pass does not wait for those files to leave the disk");
        check(storageWarnings==1,@"the full disk is still told");
        spinMainRunLoop();
        check(started>0,@"their deletion is started");
        seed(30); queuedFiles=old;
        [db cleanOldStuff];
        check(left().length==0,[@"the files of the rule by date are not enough, and these studies are left: " stringByAppendingString:left()]);

        // What an import asks before it adds its files, with files queued by another deletion.
        [defaults setBool:NO forKey:@"AUTOCLEANINGDATE"];
        NSString *other=[fixtureDirectory stringByAppendingPathComponent:@"deleted.dcm"], *another=[fixtureDirectory stringByAppendingPathComponent:@"deleted2.dcm"];
        seed(60); write(other); write(another); queuedFiles=@[other,another];
        NSDictionary *preview=[db automaticCleanupPreview];
        check([preview[@"rows"] count]==0 && [preview[@"summary"] containsString:@"still being removed from the disk"],@"the preview lists no study and says why");
        start=[NSDate date];
        [db cleanForFreeSpace];
        check([left() isEqual:@"S0 S1 S2"] && filesLeft(all)==5,[@"the queued files are enough, and an import leaves: " stringByAppendingString:left()]);
        check(-start.timeIntervalSinceNow<2,@"the import does not wait");
        spinMainRunLoop();
        check(started==1,@"the deletion of the queued files is started");
        // Half of them gone and half on the disk is the same space.
        unlink(other.fileSystemRepresentation);
        [db cleanForFreeSpace];
        check([left() isEqual:@"S0 S1 S2"],[@"in the middle of the deletion an import leaves: " stringByAppendingString:left()]);
        // One file of 60 MB: one study more is enough.
        seed(60); write(other); queuedFiles=@[other];
        [db cleanForFreeSpace];
        check([left() isEqual:@"S1 S2"] && filesLeft(all)==3,[@"the queued file is not enough, and an import leaves: " stringByAppendingString:left()]);
        // Queued files that are already gone free nothing more.
        seed(60); queuedFiles=@[other,another];
        unlink(other.fileSystemRepresentation); unlink(another.fileSystemRepresentation);
        [db cleanForFreeSpace];
        check([left() isEqual:@"S2"],[@"with nothing left in the queue an import leaves: " stringByAppendingString:left()]);
        // The last ones leave the disk after the pass measured it: the two measurements it starts with miss their space.
        seed(60); write(other); write(another); queuedFiles=@[other,another];
        unlink(other.fileSystemRepresentation); unlink(another.fileSystemRepresentation);
        __block int measured=0;
        capacityOverride=^NSDictionary *{ return capacity(measured++<2 ? 0 : each*(all.count-filesLeft(all))*1024*1024); };
        [db cleanForFreeSpace];
        check([left() isEqual:@"S0 S1 S2"],[@"with files that went after the disk was measured an import leaves: " stringByAppendingString:left()]);
        // The study that would go first is still being sent: it stays, with its file, and the next ones go.
        capacityOverride=^NSDictionary *{ return capacity(each*(all.count-filesLeft(all))*1024*1024); };
        seed(60);
        NSString *sent=[fixtureDirectory stringByAppendingPathComponent:@"copy0.dcm"];
        filesBeingSent=@[sent];
        [db cleanForFreeSpace];
        check([left() isEqual:@"S0"] && [NSFileManager.defaultManager fileExistsAtPath:sent],[@"with S0 being sent an import leaves: " stringByAppendingString:left()]);
        // Its linked original waits for the send in the delete queue, when the rule by date takes the study.
        [defaults setBool:YES forKey:@"AUTOCLEANINGDATE"];[defaults setBool:NO forKey:@"AUTOCLEANINGSPACE"];[defaults setBool:YES forKey:@"AUTOCLEANINGDELETEORIGINAL"];
        for (DicomImage *im in [db objectsForEntity:@"Image"]) im.inDatabaseFolder=@NO;
        check([ctx save:NULL],@"link the image");
        [db cleanOldStuff];
        check(left().length==0 && [NSFileManager.defaultManager fileExistsAtPath:sent] && [queuedFiles isEqual:@[sent]],@"the original of a linked image goes before it is sent");
        filesBeingSent=nil;
        check(!ctx.hasChanges,@"no change is left unsaved");
        return;
    }
    if ([mode hasSuffix:@"shared-files"]) {
        // The oldest study also names the file of the one before it.
        NSArray *studies=[[db objectsForEntity:@"Study"] sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"patientUID" ascending:YES]]];
        DicomStudy *other=studies[1];
        DicomImage *its=[[[other.series anyObject] images] anyObject], *wrong=[NSEntityDescription insertNewObjectForEntityForName:@"Image" inManagedObjectContext:ctx];
        wrong.completePath=paths[1]; wrong.inDatabaseFolder=@NO;
        wrong.series=[[studies[2] series] anyObject];
        other.lockedStudy=@(dateMode);
        check([ctx save:NULL],@"save the two records of one file");
        __block BOOL canAsk=YES;
        stillNamed=^NSSet *(NSArray *files) {
            if (!canAsk) return nil;
            NSManagedObjectContext *index=[[NSManagedObjectContext alloc] initWithConcurrencyType:NSConfinementConcurrencyType];index.persistentStoreCoordinator=psc;
            NSFetchRequest *request=[NSFetchRequest fetchRequestWithEntityName:@"Image"];
            request.predicate=[NSPredicate predicateWithFormat:@"pathString IN %@",files];
            return [NSSet setWithArray:[[index executeFetchRequest:request error:NULL] valueForKey:@"completePath"]];
        };
        // Enough space once a file is gone.
        __block BOOL full=NO;
        capacityOverride=^NSDictionary *{ return capacity(!full && filesLeft(paths)<3 ? 200ULL*1024*1024 : 0); };
        void (^clean)(void)=^{ if (dateMode) [db cleanOldStuff]; else [db cleanForFreeSpaceMB:100]; };
        clean();
        check(studiesLeft()==(dateMode ? 1 : 2) && filesLeft(@[paths[2]])==0,@"the oldest study goes, with its own file");
        check(filesLeft(@[paths[0]])==(dateMode ? 0 : 1),@"the rule by date takes another study too, and its file");
        check(!its.isDeleted && [its.completePath isEqual:paths[1]] && filesLeft(@[paths[1]])==1,@"the file that the record of another study names was deleted");
        check(queuedFiles.count==0,@"nothing waits for the index");
        canAsk=NO; full=YES;
        other.lockedStudy=@NO;
        check([ctx save:NULL],@"unlock the study");
        NSUInteger files=filesLeft(paths);
        clean();
        check(studiesLeft()==0,@"the studies go although the index cannot be asked");
        check(filesLeft(paths)==files && filesLeft(queuedFiles)==files && queuedFiles.count==files,@"their files were deleted, or do not wait in the queue, without an answer of the index");
        if (dateMode) return;
        // Four studies whose only file is that of another one, which stays: they return no space, and the
        // rule goes on, because that says nothing about the volume.
        canAsk=YES; queuedFiles=nil;
        for (int i=0; i<5; i++) {
            DicomStudy *s=[NSEntityDescription insertNewObjectForEntityForName:@"Study" inManagedObjectContext:ctx];
            s.date=s.dateAdded=[NSDate dateWithTimeIntervalSinceNow:-86400*(i+1)]; s.lockedStudy=@(i==0);
            s.patientUID=[NSString stringWithFormat:@"shared%d",i];
            DicomSeries *se=[NSEntityDescription insertNewObjectForEntityForName:@"Series" inManagedObjectContext:ctx];
            DicomImage *im=[NSEntityDescription insertNewObjectForEntityForName:@"Image" inManagedObjectContext:ctx];
            im.completePath=paths[1]; im.inDatabaseFolder=@NO;
            se.images=[NSSet setWithObject:im]; s.series=[NSSet setWithObject:se];
        }
        check([ctx save:NULL],@"save the studies of one file");
        clean();
        spinMainRunLoop();
        check(studiesLeft()==1 && filesLeft(@[paths[1]])==1,@"the studies whose file another one keeps stop the rule, or take its file");
        check([[alerts componentsJoinedByString:@" "] rangeOfString:@"is not freeing space"].location==NSNotFound,@"files that another study keeps are told as space that does not come back");
        return;
    }
    if ([mode isEqual:@"other-database"]) {
        NSFileManager *manager=NSFileManager.defaultManager;
        NSString *archive=[fixtureDirectory stringByAppendingPathComponent:@"Archive"], *link=[fixtureDirectory stringByAppendingPathComponent:@"Link"];
        check([manager createDirectoryAtPath:[archive stringByAppendingPathComponent:@"IsiX Data"] withIntermediateDirectories:YES attributes:nil error:NULL],@"create the archive");
        check([manager createSymbolicLinkAtPath:link withDestinationPath:archive error:NULL],@"create a link to it");
        // As a database opened there says it: links resolved.
        db.baseDirPath=[[archive stringByAppendingPathComponent:@"IsiX Data"] performSelector:@selector(stringByResolvingSymlinksAndAliases)];
        for (DicomStudy *s in [db objectsForEntity:@"Study"]) s.date=s.dateAdded=[NSDate dateWithTimeIntervalSinceNow:-86400*100];
        check([ctx save:NULL],@"save the old studies");
        [defaults setBool:YES forKey:@"AUTOCLEANINGDATE"];
        [defaults setBool:YES forKey:@"AUTOCLEANINGSPACE"];
        capacityOverride=^NSDictionary *{ return capacity(4096ULL*(count-filesLeft(paths))); };
        void (^list)(NSString *, NSNumber *)=^(NSString *path, NSNumber *chosen) {
            NSMutableDictionary *source=[NSMutableDictionary dictionaryWithObjectsAndKeys:path,@"Path",@"Archive",@"Description",@YES,@"FederatedSearch",nil];
            if (chosen) source[@"AutomaticCleanup"]=chosen;
            [defaults setObject:@[@{@"Path":@"/Another database",@"AutomaticCleanup":@YES},source] forKey:@"localDatabasePaths"];
        };
        void (^checkKept)(NSString *)=^(NSString *how) {
            NSDictionary *preview=[db automaticCleanupPreview];
            check([preview[@"rows"] count]==0 && preview[@"error"]==nil,[how stringByAppendingString:@": the preview lists nothing"]);
            check([preview[@"summary"] containsString:@"does not apply to this database"] && [preview[@"summary"] containsString:@"chosen in Preferences > Database (Database Auto-Cleaning)."],[how stringByAppendingString:@": the preview says why"]);
            storageWarnings=0;
            [db cleanForFreeSpace];
            check(studiesLeft()==3 && filesLeft(paths)==3,[how stringByAppendingString:@": a copy into it deletes nothing"]);
            [db cleanOldStuff];
            check(studiesLeft()==3 && filesLeft(paths)==3,[how stringByAppendingString:@": the timer deletes nothing"]);
            check(storageWarnings==2,[how stringByAppendingString:@": the full disk is told"]);
        };
        [defaults removeObjectForKey:@"localDatabasePaths"];
        checkKept(@"not in the list");
        list(archive,nil);
        checkKept(@"in the list");
        list(archive,@NO);
        checkKept(@"not chosen");
        spinMainRunLoop();
        check(alerts.count==0,@"no notice of deletions that did not happen");
        for (NSString *path in @[archive,[archive stringByAppendingString:@"/"],link]) {
            list(path,@YES);
            check([[db automaticCleanupPreview][@"rows"] count]==3,[@"once chosen, its studies are listed: " stringByAppendingString:path]);
        }
        list(archive,@NO);
        [defaults setObject:link forKey:@"DEFAULT_DATABASELOCATIONURL"];
        check([[db automaticCleanupPreview][@"rows"] count]==3,@"as the default database, its studies are listed");
        [defaults setObject:@"/Default database" forKey:@"DEFAULT_DATABASELOCATIONURL"];
        checkKept(@"no longer the default one");
        list(link,@YES);
        [db cleanForFreeSpace];
        check(studiesLeft()==0 && filesLeft(paths)==0,@"once chosen, the rule for space deletes its studies");
        return;
    }
    if ([mode isEqual:@"rebuild-under-way"]) {
        // The index a rebuild fills: studies of thirty days ago, in no album and not locked yet.
        for (DicomStudy *s in [db objectsForEntity:@"Study"]) s.date=s.dateAdded=[NSDate dateWithTimeIntervalSinceNow:-86400*30];
        check([ctx save:NULL],@"save the old studies");
        [defaults setBool:YES forKey:@"AUTOCLEANINGDATE"];
        [defaults setBool:YES forKey:@"AUTOCLEANINGSPACE"];
        capacityOverride=^NSDictionary *{ return capacity(4096ULL*(count-filesLeft(paths))); };
        harness_begin_rebuild(db.sqlFilePath);
        [db cleanOldStuff];
        check(studiesLeft()==3 && filesLeft(paths)==3,@"the pass of the timer deletes nothing of an index being rebuilt");
        [db cleanForFreeSpace];
        check(studiesLeft()==3 && filesLeft(paths)==3,@"an import deletes nothing of an index being rebuilt");
        harness_end_rebuild(db.sqlFilePath);
        // One that did not reach its end left this file beside the index it was filling.
        NSString *interrupted=[db.sqlFilePath.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"RebuildUnderWay.plist"];
        check([@"interrupted" writeToFile:interrupted atomically:YES encoding:NSUTF8StringEncoding error:NULL],@"leave the file of an interrupted rebuild");
        [db cleanOldStuff];
        [db cleanForFreeSpace];
        check(studiesLeft()==3 && filesLeft(paths)==3,@"nothing is deleted from an index that a rebuild left half filled");
        check([NSFileManager.defaultManager removeItemAtPath:interrupted error:NULL],@"the interrupted rebuild went on to its end");
        harness_begin_rebuild([db.sqlFilePath stringByAppendingString:@" of another database"]);
        [db cleanForFreeSpace];
        check(studiesLeft()==0 && filesLeft(paths)==0,@"once it ended the rules delete again, whatever happens to another index");
        return;
    }
    if ([mode isEqual:@"open-studies"]) {
        // The rule for space goes from patient0002, the oldest, to patient0000.
        for (DicomStudy *s in [db objectsForEntity:@"Study"]) s.studyName=s.patientUID;
        check([ctx save:NULL],@"name the studies");
        NSString *(^left)(void)=^NSString *{ return [[[[db objectsForEntity:@"Study"] valueForKey:@"studyName"] sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "]; };
        harness_open_study(@"patient0002");
        NSDictionary *preview=[db automaticCleanupPreview];
        check([[preview[@"rows"] valueForKey:@"uid"] isEqual:@[@"patient0001",@"patient0000"]],@"the study a window shows is listed");
        check([preview[@"summary"] containsString:@"Studies open in a viewer are protected."],@"the preview does not say that open studies are protected");
        // Another window opens once the first study went.
        capacityOverride=^NSDictionary *{ if (filesLeft(paths)<3) harness_open_study(@"patient0000"); return capacity(4096ULL*(count-filesLeft(paths))); };
        [db cleanForFreeSpace];
        check([left() isEqual:@"patient0000 patient0002"] && filesLeft(paths)==2,[@"the rule for space leaves " stringByAppendingString:left()]);

        // The rule by date: a window closes, and the other opens as the studies are read.
        capacityOverride=^NSDictionary *{ return capacity(4096ULL*(count-filesLeft(paths))); };
        for (DicomStudy *s in [db objectsForEntity:@"Study"]) s.date=s.dateAdded=[NSDate dateWithTimeIntervalSinceNow:-86400*30];
        check([ctx save:NULL],@"save the old studies");
        [defaults setBool:YES forKey:@"AUTOCLEANINGDATE"];
        [defaults setBool:NO forKey:@"AUTOCLEANINGSPACE"];
        harness_close_study(@"patient0002"); harness_close_study(@"patient0000");
        check([[db automaticCleanupPreview][@"rows"] count]==2,@"the studies no window shows are not listed again");
        whenJudged=^{ harness_open_study(@"patient0000"); };
        [db cleanOldStuff];
        whenJudged=nil;
        check([left() isEqual:@"patient0000"] && filesLeft(paths)==1,[@"the rule by date leaves " stringByAppendingString:left()]);
        harness_close_study(@"patient0000");
        [db cleanOldStuff];
        check(studiesLeft()==0 && filesLeft(paths)==0,@"a study whose window closed is not deleted");
        return;
    }
    if ([mode isEqual:@"own-periods"]) {
        NSArray *all=[db objectsForEntity:@"Study"];
        for (DicomStudy *s in all) s.date=s.dateAdded=[NSDate dateWithTimeIntervalSinceNow:-86400*30];
        check([ctx save:NULL],@"save the old studies");
        // Whether the pass deletes the log entries of a day and an hour ago, and not those of an hour less than a day.
        BOOL (^logsGo)(void)=^BOOL{
            BOOL go=[logsAsked evaluateWithObject:@{@"startTime":[NSDate dateWithTimeIntervalSinceNow:-90000]}];
            check(![logsAsked evaluateWithObject:@{@"startTime":[NSDate dateWithTimeIntervalSinceNow:-82800]}],@"log entries of today go");
            [logsAsked release]; logsAsked=nil;
            return go;
        };
        BOOL (^saysPaused)(void)=^BOOL{ return [[db automaticCleanupPreview][@"summary"] containsString:@"Date cleanup is paused"]; };
        [defaults setBool:YES forKey:@"AUTOCLEANINGDATE"];
        [defaults setBool:NO forKey:@"AUTOCLEANINGSPACE"];
        [defaults setInteger:1 forKey:@"LOGCLEANINGDAYS"];
        [defaults setInteger:1 forKey:@"AUTOCLEANINGDATEPRODUCEDDAYS"];
        [db cleanOldStuff];
        check(logsGo() && storageWarnings==1,@"one day in the rule by date stops the log entries or the rule for space");
        check(studiesLeft()==3 && saysPaused(),@"the rule by date runs with one day, or the preview does not say that it is paused");
        // The space comes back with the first study.
        [defaults setBool:YES forKey:@"AUTOCLEANINGSPACE"];
        capacityOverride=^NSDictionary *{ return capacity(filesLeft(paths)<3 ? 200ULL*1024*1024 : 0); };
        [db cleanOldStuff];
        check(studiesLeft()==2,@"the rule for space does not run beside a paused rule by date");

        [defaults setBool:NO forKey:@"AUTOCLEANINGSPACE"];
        [defaults setInteger:2 forKey:@"AUTOCLEANINGDATEPRODUCEDDAYS"];
        [defaults setInteger:1 forKey:@"AUTOCLEANINGDATEOPENEDDAYS"];
        DicomStudy *locked=[db objectsForEntity:@"Study"][0];
        locked.lockedStudy=@YES;
        check([ctx save:NULL],@"lock a study");
        check(!saysPaused() && [[db automaticCleanupPreview][@"rows"] count]==1,@"one day for the log entries, or in a condition not in use, pauses the rule by date");
        logsGo();
        [db cleanOldStuff];
        check(logsGo() && studiesLeft()==1,@"one day for the log entries stops them or the rule by date");
        locked.lockedStudy=@NO;
        check([ctx save:NULL],@"unlock the study");
        [defaults setInteger:0 forKey:@"LOGCLEANINGDAYS"];
        [db cleanOldStuff];
        check(logsAsked==nil && studiesLeft()==0,@"no days for the log entries delete them all, or stop the rule by date");
        return;
    }
'''
REBUILD_SHIM = r'''
@_cdecl("harness_begin_rebuild") func beginRebuild(_ path: NSString) { IndexRebuildsUnderWay.shared.begin(path as String) }
@_cdecl("harness_end_rebuild") func endRebuild(_ path: NSString) { IndexRebuildsUnderWay.shared.end(path as String) }
nonisolated(unsafe) var openWindows: [String: OpenStudies.Hold] = [:]
@_cdecl("harness_open_study") func openStudy(_ uid: NSString) { openWindows[uid as String] = OpenStudies.shared.hold([uid as String]) }
@_cdecl("harness_close_study") func closeStudy(_ uid: NSString) { openWindows[uid as String] = nil }
@_cdecl("harness_comment_from_file") func commentFromFile(_ folder: NSString, _ study: NSString, _ series: NSString?, _ field: NSString, _ text: NSString) {
    let copies = CopiedComments()
    copies.copied(text as String, over: nil, at: CommentPlace(study: study as String, series: series as String?, field: field as String))
    copies.record(in: folder as String)
}
'''
REBUILD_SHIM_DECLARATIONS = 'extern "C" { void harness_begin_rebuild(NSString *path); void harness_end_rebuild(NSString *path); void harness_open_study(NSString *uid); void harness_close_study(NSString *uid); void harness_comment_from_file(NSString *folder, NSString *study, NSString *series, NSString *field, NSString *text); }\n'
REMOTE_CHECKS = r'''
        [db cleanForFreeSpace];
        check(remoteSpaceCleans==1,@"-cleanForFreeSpace reaches the override of -cleanForFreeSpaceMB:");
        [db cleanOldStuff];
        check(remoteOldStuffCleans==1,@"-cleanOldStuff reaches its override");
        [db initiateCleanUnlessAlreadyCleaning];
        check(remoteInitiations==1,@"-initiateCleanUnlessAlreadyCleaning reaches its override");
        [db cleanForFreeSpaceMB:100];
        check(remoteSpaceCleans==2,@"-cleanForFreeSpaceMB: reaches its override");
'''
SYNCHRONOUS_CHECKS = r'''
        [defaults setObject:@"100" forKey:@"AUTOCLEANINGSPACESIZE"];
        measurements=0;
        deletedStudies=[NSMutableArray array];
        harness_hold_scheduler();
        [db cleanForFreeSpace];
        check(deletedStudies.count==1,@"the study is deleted before -cleanForFreeSpace returns, with the scheduler busy");
        check(deletingThread==[NSThread currentThread],@"the study is deleted on the calling thread");
        check(measurements==4,@"the free space is read again before and after the deletion");
        harness_release_scheduler();
'''
LIMIT_CHECKS = r'''
        capacityOverride=^NSDictionary *{ return @{NSFileSystemSize:@(1000ULL*1024*1024), NSFileSystemFreeSize:@(110ULL*1024*1024)}; };
        harness_hold_scheduler();
        [db cleanForFreeSpace];
        harness_release_scheduler();
'''
INITIATED_CHECKS = r'''
        [db initiateCleanUnlessAlreadyCleaning];
        NSManagedObjectContext *watcher=[[NSManagedObjectContext alloc] initWithConcurrencyType:NSConfinementConcurrencyType];watcher.persistentStoreCoordinator=psc;
        for (int wait=0; wait<1000 && [watcher countForFetchRequest:[NSFetchRequest fetchRequestWithEntityName:@"Study"] error:NULL]>0; wait++) usleep(10000);
        usleep(100000);
'''
if swift:
    main = harness[harness.index('static NSAttributeDescription *attr('):].replace('int main(int argc, char **argv)', 'void harness_main(int argc, char **argv)', 1)
    assert 'void harness_main(' in main
    # The real context is made for no database.
    main = main.replace('[[N2ManagedObjectContext alloc] initWithConcurrencyType:', '[[OpeningContext alloc] initWithDatabase:nil concurrencyType:', 1)
    main = REBUILD_SHIM_DECLARATIONS + OPENING_CONTEXT + RETURNING_CAPACITY + main.replace('OPENING_PREVIEW_CHECKS', OPENING_PREVIEW_CHECKS).replace('SPACE_RETURN_CHECKS', SPACE_RETURN_CHECKS)
    main = main.replace('REMOTE_CHECKS', REMOTE_CHECKS).replace('SYNCHRONOUS_CHECKS', SYNCHRONOUS_CHECKS).replace('LIMIT_CHECKS', LIMIT_CHECKS).replace('INITIATED_CHECKS', INITIATED_CHECKS)
else:
    harness = harness.replace('CONTEXT', context).replace('CLEAN\n', clean+'\n').replace('OPENING_PREVIEW_CHECKS', '').replace('SPACE_RETURN_CHECKS', '')
    harness = harness.replace('REMOTE_CHECKS', '').replace('SYNCHRONOUS_CHECKS', '').replace('LIMIT_CHECKS', '').replace('INITIATED_CHECKS', '')
with tempfile.TemporaryDirectory(prefix='horos-autoclean-') as tmp:
    path=Path(tmp)
    if swift:
        library, archives = autoclean_harness.library(path)
        autoclean_harness.compile_objc(path, main + harness_defaults.OBJC, library)
        autoclean_harness.compile_swift(path, autoclean_harness.CURRENT_SOURCES, library, archives,
                                        main=autoclean_harness.SWIFT_MAIN + autoclean_harness.HOLD_SCHEDULER + REBUILD_SHIM)
    else:
        (path/'test.mm').write_text(harness + harness_defaults.OBJC)
        subprocess.run(['xcrun','clang++','-DNDEBUG','-fblocks','-fobjc-exceptions','-Wno-deprecated-declarations','-framework','Cocoa','-framework','CoreData',str(path/'test.mm'),'-o',str(path/'test')],check=True)
    failures=[]
    modes = ['save-failure','space-failure','target','batch','protected','dirty','readonly','remote','date-save-failure','date-success','date-disabled','date-protected','date-dirty','date-recent','date-group-recent','date-keep-linked','date-batch','date-eligibility-failure'] + (['date-opening-preview','remote-overrides','space-synchronous','space-limit-soon','space-no-return','space-no-candidates','space-linked','user-work','masks-and-comments','comments-from-files','queued-files','space-shared-files','date-shared-files','other-database','rebuild-under-way','open-studies','own-periods','date-initiated'] if swift else [])
    for mode in ['date-opening-preview'] if opening_preview else modes:
        folder=path/mode;folder.mkdir()
        result=subprocess.run([str(path/'test'),mode,str(folder)],capture_output=True,text=True,timeout=60)
        print(mode, result.returncode, '\n'.join(result.stderr.splitlines()[-3:]))
        if result.returncode: failures.append(mode)
    if failures: raise SystemExit('FAILED: '+', '.join(failures))
