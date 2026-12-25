#!/usr/bin/env python3
"""Exercise production anonymization import and transactions with disposable SQLite.
The parser/indexer and progress UI are fault-injection doubles; filesystem copies,
Core Data saves/rollbacks and the production orchestration are real.

Copies the index would take for the originals, whose files it would then
delete, are refused by "Add" with the originals untouched, before the index is
asked and again on the rows it answers.

A shared database is refused before any copy or indexing, by "Add" and by
"Replace": it sends each file to its server as it indexes it, and the server
kept the copies of an import that the application then said had failed.

A study replaced as a whole goes with the app's own reports, which have the
patient in their content; one replaced in part stays with them, and the import
says so; a failure leaves them all.

The import is Swift (AnonymizedImport.swift, which the browser's end of the
anonymization sheet calls): it is compiled here as it is, beside the Swift
DicomImage, and called from the Objective-C driver through a selector of the
test's own. The context is the real N2ManagedObjectContext
(tests/n2_database_harness.py builds N2ManagedDatabase into a library).
"""
from pathlib import Path
import subprocess
import tempfile
root = Path(__file__).resolve().parents[1]
anonymization = (root/'Horos/Sources/AnonymizedImport.swift').read_text()
refusal = anonymization[anonymization.index('    /// A refusal of the batch'):anonymization.index('    // MARK: The sheet')]
method = anonymization[anonymization.index('    // MARK: The import'):anonymization.rindex('\n}\n')]
browser = (root/'Horos/Sources/BrowserController+Anonymization.swift').read_text()
assert 'AnonymizedImport(database: database).finish(aspc) {\n            outlineViewRefresh()\n            refreshAlbums()' in browser, \
    'the browser no longer refreshes after the import'
toolbar = (root/'Horos/Sources/BrowserToolbar.swift').read_text()
assert 'if let action, BrowserMenuValidation.needsLocalDatabase(NSStringFromSelector(action)) { return false }' in toolbar, \
    'the toolbar no longer disables Anonymize in a shared database by the rule of the menus'
export = (root/'Horos/Sources/DICOMFolderExport.swift').read_text()
a = export.index('func objcReportedError(')
reported = export[a:export.index('\n}\n', a) + len('\n}\n')]
# DicomImage is Swift: the harness compiles its -validateForDelete:
# (and the helpers it calls) into a Swift DicomImage, and the doubles below
# keep the rest of the class in an Objective-C category.
import sys
sys.path.insert(0, str(Path(__file__).resolve().parent))
import sources
import n2_database_harness
import objc_exception_guards
attempt = objc_exception_guards.source(log=False)
image_source = sources.source_text('DicomImage')
def swift_body(signature):
    start = image_source.index(signature)
    depth, index = 0, image_source.index('{', start)
    while True:
        if image_source[index] == '{': depth += 1
        elif image_source[index] == '}':
            depth -= 1
            if depth == 0: return image_source[start:index + 1]
        index += 1
delete_method = swift_body('public override func validateForDelete() throws')
helpers = '\n'.join(swift_body(signature) for signature in ('fileprivate func dicomImageIsEqual(',))
harness = r'''
#import <Cocoa/Cocoa.h>
#import <CoreData/CoreData.h>
#import "HorosAnonymizationSafety.h"
static NSString *mode, *folder;
static NSInteger copies, imports, polls, refreshes;
static BOOL rejectSave;
static void check(BOOL ok, NSString *why) { if (!ok) { NSLog(@"FAIL %@: %@",mode,why); exit(1); } }
#import "harness.h"
static BrowserController *currentBrowser;
@implementation DicomStudy
@dynamic lockedStudy, numberOfImages, studyInstanceUID, patientUID, reportURL, series;
// The series the list shows: not the app's own reports.
- (NSArray *)imageSeries {
 NSMutableArray *shown=[NSMutableArray array];
 for(DicomSeries *s in self.series) if(![s.name hasPrefix:@"OsiriX "]) [shown addObject:s];
 return shown;
}
- (NSSet *)keyImages { return [NSSet set]; }
- (NSArray *)roiImages {
 for(DicomSeries *s in self.series) if([s.name isEqual:@"OsiriX ROI SR"]) for(DicomSeries *t in self.imageSeries) if([t.name isEqual:@"Axial"]) return t.images.allObjects;
 return @[];
}
@end
@implementation DicomSeries
@dynamic study, images, name, numberOfImages, thumbnail;
@end
@interface DicomImage : NSManagedObject
@property(retain) NSString *completePath, *sopInstanceUID;
@property(retain) NSNumber *frameID, *numberOfFrames;
@property(readonly) NSNumber *inDatabaseFolder;
@property(readonly) NSString *path;
@property(retain) DicomSeries *series;
@end
@implementation DicomImage (Harness)
- (NSNumber *)inDatabaseFolder { return @YES; }
- (NSString *)path { return self.completePath; }
- (BOOL)validateForUpdate:(NSError **)error {
 if(rejectSave) { if(error)*error=[NSError errorWithDomain:@"InjectedSaveFailure" code:1 userInfo:nil];return NO; }
 return [super validateForUpdate:error];
}
- (BOOL)validateForInsert:(NSError **)error {
 if(rejectSave) { if(error)*error=[NSError errorWithDomain:@"InjectedSaveFailure" code:1 userInfo:nil];return NO; }
 return [super validateForInsert:error];
}
@end
@implementation Wait
- (id)initWithString:(NSString *)s { return [super init]; }
- (NSProgressIndicator *)progress { return nil; }
- (void)setCancel:(BOOL)b {} - (void)showWindow:(id)s {}
- (BOOL)pollCancellation { polls++; return [mode isEqual:@"cancel"] && imports>0; }
- (void)incrementBy:(double)n {} - (void)close {}
@end
@implementation DicomFile
- (id)init:(NSString *)p DICOMOnly:(BOOL)b {
 // A copy keeps the UIDs of its original, as the anonymizer leaves them; its bytes name the original and its patient.
 NSArray *said=[[NSString stringWithContentsOfFile:p encoding:NSUTF8StringEncoding error:NULL] componentsSeparatedByString:@"|"];
 if((self=[super init])) _dicomElements=[(((([mode isEqual:@"format"] && copies==2))||said.count<3)?nil:@{@"numberOfFrames":([mode hasPrefix:@"frames-"]?@3:@1),@"numberOfSeries":@1,
  @"studyID":@"1.2.3",@"SOPUID":said[1],@"patientUID":said[2]}) mutableCopy];
 return self;
}
- (NSMutableDictionary *)dicomElements { return _dicomElements; }
@end
@implementation ViewerController
+ (NSArray *)getDisplayed2DViewers { return @[]; }
- (NSArray *)fileList { return @[]; } - (NSWindow *)window { return nil; }
@end
@implementation DicomDatabase
- (BOOL)isLocal { return ![mode hasPrefix:@"shared-"]; }
- (void)save { [self save:NULL]; }
- (BOOL)save:(NSError **)error { return [self.managedObjectContext save:error]; }
- (NSString *)uniquePathForNewDataFileWithExtension:(NSString *)ext {
 copies++;
 if([mode isEqual:@"copy"] && copies==2) return [folder stringByAppendingPathComponent:@"missing/destination"];
 return [folder stringByAppendingPathComponent:[NSString stringWithFormat:@"copy-%ld.dcm",(long)copies]];
}
- (NSArray *)addFilesAtPaths:(NSArray *)paths postNotifications:(BOOL)a dicomOnly:(BOOL)b rereadExistingItems:(BOOL)c generatedByOsiriX:(BOOL)d importedFiles:(BOOL)e returnArray:(BOOL)f {
 imports++;
 NSMutableArray *objects=[NSMutableArray array];
 DicomSeries *series=[NSEntityDescription insertNewObjectForEntityForName:@"Series" inManagedObjectContext:self.managedObjectContext];
 DicomStudy *study=[NSEntityDescription insertNewObjectForEntityForName:@"Study" inManagedObjectContext:self.managedObjectContext];
 series.study=study;
 for(NSString *path in paths) {
  if([mode hasPrefix:@"frames-"]) {
   // Keep the row count correct even when the indexer maps the wrong frames.
   for(int frame=0;frame<3;frame++) {
    DicomImage *im=[NSEntityDescription insertNewObjectForEntityForName:@"Image" inManagedObjectContext:self.managedObjectContext];
    im.completePath=path;im.series=series;im.numberOfFrames=@3;im.frameID=@(frame);
    if([path isEqual:paths.lastObject] && frame==2){
     if([mode isEqual:@"frames-duplicate"]) im.frameID=@1;
     if([mode isEqual:@"frames-missing"]) im.frameID=nil;
     if([mode isEqual:@"frames-range"]) im.frameID=@3;
     if([mode isEqual:@"frames-size"]) im.numberOfFrames=@4;
    }
    [objects addObject:im];
   }
   continue;
  }
  DicomImage *im;
  if([mode isEqual:@"takes-original"]||[mode isEqual:@"replace-identity"]) {
   // The indexer matched the study and the image: the original's row opens the copy, whose old file goes after the save.
   NSFetchRequest *request=[NSFetchRequest fetchRequestWithEntityName:@"Image"];
   request.predicate=[NSPredicate predicateWithFormat:@"sopInstanceUID == %@",
    [[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL] componentsSeparatedByString:@"|"][1]];
   im=[[self.managedObjectContext executeFetchRequest:request error:NULL] firstObject];
   check(im!=nil,@"the original's row");
   NSString *old=im.completePath;
   [self.managedObjectContext performAfterNextSuccessfulSave:^{ [NSFileManager.defaultManager removeItemAtPath:old error:NULL]; }];
   im.completePath=path;[objects addObject:im];
   continue;
  }
  if([mode isEqual:@"duplicate-uid"]) {
   NSFetchRequest *request=[NSFetchRequest fetchRequestWithEntityName:@"Image"];
   request.sortDescriptors=@[[NSSortDescriptor sortDescriptorWithKey:@"completePath" ascending:YES]];
   im=[[self.managedObjectContext executeFetchRequest:request error:NULL] firstObject];
  } else im=[NSEntityDescription insertNewObjectForEntityForName:@"Image" inManagedObjectContext:self.managedObjectContext];
  im.completePath=path; im.series=series; im.numberOfFrames=@1; [objects addObject:im];
  if([mode isEqual:@"partial"] || ([mode isEqual:@"neighbor"] && imports==2)) break;
 }
 if(!series.images.count) [self.managedObjectContext deleteObject:study]; // every copy took a row there was
 check([self.managedObjectContext obtainPermanentIDsForObjects:objects error:NULL],@"permanent IDs");
 check([self.managedObjectContext save:NULL],@"nested save is deferred");
 if([mode isEqual:@"exception"]) [NSException raise:@"InjectedImport" format:@"failure after nested save"];
 if([mode isEqual:@"import"] || ([mode isEqual:@"late-import"] && imports==2)) return nil;
 return [objects valueForKey:@"objectID"];
}
@end
@implementation BrowserController
+ (id)currentBrowser { return currentBrowser; }
- (void)addFileToDeleteQueue:(NSString *)path { [NSFileManager.defaultManager removeItemAtPath:path error:NULL]; }
- (void)outlineViewRefresh { refreshes++; } - (void)refreshAlbums {}
@end
// The import itself is AnonymizedImport's, which the test's Swift extension calls.
@interface BrowserController (Anonymization)
- (BOOL)importAnonymizedFiles:(NSDictionary *)files originalImages:(NSArray *)originalImages replace:(BOOL)replace error:(NSError **)error;
@end
static NSAttributeDescription *attr(NSString *name, NSAttributeType type) {
 NSAttributeDescription *a=[NSAttributeDescription new]; a.name=name;a.attributeType=type;a.optional=YES;return a;
}
static void fixtureRelation(NSEntityDescription *parent, NSString *many, NSEntityDescription *child, NSString *one) {
 NSRelationshipDescription *a=[NSRelationshipDescription new], *b=[NSRelationshipDescription new];
 a.name=many; a.destinationEntity=child;a.maxCount=0;a.optional=YES;a.deleteRule=NSCascadeDeleteRule;
 b.name=one;b.destinationEntity=parent;b.maxCount=1;b.optional=YES;b.deleteRule=NSNullifyDeleteRule;
 a.inverseRelationship=b;b.inverseRelationship=a;
 parent.properties=[parent.properties arrayByAddingObject:a];child.properties=[child.properties arrayByAddingObject:b];
}
int main(int argc,char **argv) { @autoreleasepool {
 mode=[NSString stringWithUTF8String:argv[1]];folder=[NSString stringWithUTF8String:argv[2]];
 NSManagedObjectModel *model=[NSManagedObjectModel new];
 NSEntityDescription *study=[NSEntityDescription new], *series=[NSEntityDescription new], *image=[NSEntityDescription new];
 study.name=@"Study";study.managedObjectClassName=@"DicomStudy";study.properties=@[attr(@"lockedStudy",NSBooleanAttributeType),attr(@"numberOfImages",NSInteger64AttributeType),attr(@"studyInstanceUID",NSStringAttributeType),attr(@"patientUID",NSStringAttributeType),attr(@"reportURL",NSStringAttributeType)];
 series.name=@"Series";series.managedObjectClassName=@"DicomSeries";series.properties=@[attr(@"name",NSStringAttributeType),attr(@"numberOfImages",NSInteger64AttributeType),attr(@"thumbnail",NSBinaryDataAttributeType)];
 image.name=@"Image";image.managedObjectClassName=@"DicomImage";image.properties=@[attr(@"completePath",NSStringAttributeType),attr(@"sopInstanceUID",NSStringAttributeType),attr(@"frameID",NSInteger64AttributeType),attr(@"numberOfFrames",NSInteger64AttributeType)];
 fixtureRelation(study,@"series",series,@"study");fixtureRelation(series,@"images",image,@"series");model.entities=@[study,series,image];
 NSPersistentStoreCoordinator *psc=[[NSPersistentStoreCoordinator alloc] initWithManagedObjectModel:model];
 check([psc addPersistentStoreWithType:NSSQLiteStoreType configuration:nil URL:[NSURL fileURLWithPath:[folder stringByAppendingPathComponent:@"index.sqlite"]] options:nil error:NULL]!=nil,@"SQLite store");
 N2ManagedObjectContext *ctx=[[N2ManagedObjectContext alloc] initWithDatabase:nil concurrencyType:NSMainQueueConcurrencyType];ctx.persistentStoreCoordinator=psc;
 DicomDatabase *db=[DicomDatabase new];db.managedObjectContext=ctx;
 BrowserController *browser=[BrowserController new];browser.database=db;currentBrowser=browser;
 DicomStudy *st=[NSEntityDescription insertNewObjectForEntityForName:@"Study" inManagedObjectContext:ctx];
 st.lockedStudy=@([mode isEqual:@"locked"]);st.studyInstanceUID=@"1.2.3";st.patientUID=@"DOE^JANE-7-19700101";
 DicomSeries *se=[NSEntityDescription insertNewObjectForEntityForName:@"Series" inManagedObjectContext:ctx];se.study=st;se.name=@"Axial";
 NSMutableDictionary *files=[NSMutableDictionary dictionary];NSMutableArray *originals=[NSMutableArray array];
 int count=[mode hasPrefix:@"late-"]?35:3;
 for(int i=0;i<count;i++) {
  NSString *src=[folder stringByAppendingPathComponent:[NSString stringWithFormat:@"original-%d.dcm",i]];
  NSString *out=[folder stringByAppendingPathComponent:[NSString stringWithFormat:@"output-%d.dcm",i]];
  check([@"original bytes" writeToFile:src atomically:YES encoding:NSUTF8StringEncoding error:NULL],@"original file");
  // The fields chosen change the patient, or only others, such as the institution.
  BOOL samePatient=[mode isEqual:@"add-identity"]||[mode isEqual:@"replace-identity"];
  NSString *copy=[NSString stringWithFormat:@"anonymized bytes|1.2.3.%d|%@",i,samePatient?@"DOE^JANE-7-19700101":@"ANON-1-"];
  check([copy writeToFile:out atomically:YES encoding:NSUTF8StringEncoding error:NULL],@"output file");
  files[src]=out;
  DicomImage *im=[NSEntityDescription insertNewObjectForEntityForName:@"Image" inManagedObjectContext:ctx];im.completePath=src;im.sopInstanceUID=[NSString stringWithFormat:@"1.2.3.%d",i];im.series=se;[originals addObject:im];
 }
 // What the study has beside the images replaced: the app's own reports and, replaced in part, another series.
 NSMutableArray *beside=[NSMutableArray array];
 BOOL part=[mode isEqual:@"annotated-part"];
 if([mode hasPrefix:@"annotated-"]) for(NSString *name in part?@[@"OsiriX ROI SR",@"Coronal"]:@[@"OsiriX ROI SR",@"OsiriX Annotations SR",@"OsiriX Report SR"]) {
  NSString *path=[folder stringByAppendingPathComponent:[name stringByAppendingString:@".dcm"]];
  check([@"original bytes" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL],@"file beside");
  DicomSeries *other=[NSEntityDescription insertNewObjectForEntityForName:@"Series" inManagedObjectContext:ctx];other.study=st;other.name=name;
  DicomImage *im=[NSEntityDescription insertNewObjectForEntityForName:@"Image" inManagedObjectContext:ctx];im.completePath=path;im.series=other;
  [beside addObject:path];
 }
 BOOL besideStays=beside.count&&![mode isEqual:@"annotated-whole"];
 check([ctx save:NULL],@"initial save");
 if([mode isEqual:@"empty"]) [@"" writeToFile:files.allValues[0] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
 if([mode isEqual:@"missing"]) [NSFileManager.defaultManager removeItemAtPath:files.allValues[0] error:NULL];
 db.isReadOnly=[mode isEqual:@"readonly"];rejectSave=[mode isEqual:@"save"]||[mode isEqual:@"annotated-save"];
 NSError *error=nil;
 if([mode isEqual:@"neighbor"]) {
  // Teaching copies commit one series at a time. Inject a one-of-two
  // index after the first series commits and then retry only the second.
  NSString *first=[originals[0] completePath];
  NSMutableDictionary *remaining=[files mutableCopy];
  [remaining removeObjectForKey:first];
  NSArray *second=@[originals[1],originals[2]];
  check([browser importAnonymizedFiles:@{first:files[first]} originalImages:@[originals[0]] replace:NO error:&error],@"first series");
  check(![browser importAnonymizedFiles:remaining originalImages:second replace:NO error:&error],@"partial series refused");
  check(!ctx.hasChanges,@"failed series rolled back");
  for(int attempt=0;attempt<2;attempt++) {
   NSManagedObjectContext *reader=[[NSManagedObjectContext alloc] initWithConcurrencyType:NSMainQueueConcurrencyType];
   reader.persistentStoreCoordinator=psc;
   NSArray *entries=[reader executeFetchRequest:[NSFetchRequest fetchRequestWithEntityName:@"Image"] error:NULL];
   check(entries.count==count+(attempt?3:1),@"only complete series survived");
   NSSet *links=[NSSet setWithArray:[entries valueForKey:@"completePath"]];
   check([links containsObject:[folder stringByAppendingPathComponent:@"copy-1.dcm"]],@"first series retained");
   for(NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:NULL])
    if([name hasPrefix:@"copy-"]) check([links containsObject:[folder stringByAppendingPathComponent:name]],@"no unlinked copies");
   for(NSString *path in links) check([NSFileManager.defaultManager fileExistsAtPath:path],@"all links have files");
   for(NSString *p in files)
    check([[NSString stringWithContentsOfFile:p encoding:NSUTF8StringEncoding error:NULL] isEqual:@"original bytes"],@"original bytes preserved");
   if(!attempt) {
    error=nil;
    check([browser importAnonymizedFiles:remaining originalImages:second replace:NO error:&error],@"retry after partial import");
   }
  }
  check(refreshes==2,@"refresh only after committed series");
  NSLog(@"PASS neighbor: partial series rolled back, neighbor intact, retry succeeded");
  return 0;
 }
 BOOL frames=[mode isEqual:@"frames-valid"];
 // Copies the index takes for the originals: refused before it is asked, or when it answers their rows.
 BOOL refused=[mode isEqual:@"add-identity"]||[mode isEqual:@"takes-original"];
 BOOL add=[mode isEqual:@"add"]||frames, success=[mode isEqual:@"success"]||[mode isEqual:@"annotated-whole"]||part||[mode isEqual:@"replace-identity"]||add;
 BOOL result=[browser importAnonymizedFiles:files originalImages:originals replace:!(add||refused||[mode isEqual:@"shared-add"]) error:&error];
 check(result==success,@"operation result");
 // The question before a replacement, and the notice after one that left an original.
 check(browser.losesContent==(beside.count>0),@"what is lost with the originals is asked about");
 check(browser.originalsRemain==part,@"an original that stays is told");
 if([mode hasPrefix:@"shared-"]) {
  check([error.localizedDescription containsString:@"shared by another computer"],@"the refusal says why");
  check(imports==0&&copies==0,@"refused before a copy is made or indexed, which sends it to the server");
 }
 if(refused) {
  check([error.localizedDescription containsString:@"Use Replace"],@"the refusal says what to do");
  check(imports==([mode isEqual:@"takes-original"]?1:0),@"refused before the index when the copies say it");
 }
 if(!success) {
  NSArray *rows=error.userInfo[@"HorosAnonymizationFileResults"];
  check(rows.count==files.count,@"all requested sources have import results");
  check([[NSSet setWithArray:[rows valueForKey:@"source"]] isEqual:[NSSet setWithArray:files.allKeys]],@"import report original paths");
  if([mode isEqual:@"partial"]||[mode isEqual:@"duplicate-uid"])
   check([[rows filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"outcome == 'failed'"]] count]>0,@"incomplete per-file record counts reported");
 }
 NSManagedObjectContext *reader=[[NSManagedObjectContext alloc] initWithConcurrencyType:NSMainQueueConcurrencyType];reader.persistentStoreCoordinator=psc;
 NSArray *persisted=[reader executeFetchRequest:[NSFetchRequest fetchRequestWithEntityName:@"Image"] error:NULL];
 check(persisted.count==(frames?4*count:(add?2*count:count))+(besideStays?beside.count:0),@"durable image count");
 for(NSManagedObject *im in persisted) {
  NSString *p=[im valueForKey:@"completePath"];
  check([NSFileManager.defaultManager fileExistsAtPath:p],@"persisted image has file");
 }
 for(NSString *p in files) {
  if(success&&!add) check(![NSFileManager.defaultManager fileExistsAtPath:p],@"original retired after commit");
  else check([[NSString stringWithContentsOfFile:p encoding:NSUTF8StringEncoding error:NULL] isEqual:@"original bytes"],@"original bytes preserved");
 }
 for(NSString *p in beside) check([NSFileManager.defaultManager fileExistsAtPath:p]==besideStays,@"the reports go with the whole study and only then");
 NSArray *studies=[reader executeFetchRequest:[NSFetchRequest fetchRequestWithEntityName:@"Study"] error:NULL];
 if(!frames&&!refused) check(studies.count==(success&&(add||part)?2:1),@"the original study goes with the images the list shows of it");
 NSArray *forgotten=[NSUserDefaults.standardUserDefaults volatileDomainForName:@"forgotten"][@"studies"];
 check([forgotten?:@[] isEqual:(success&&!add&&!part&&![mode isEqual:@"replace-identity"]?@[@"1.2.3"]:@[])],@"the placeholders of a study that went are forgotten");
 for(NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:NULL])
  if([name hasPrefix:@"copy-"]) check(success,@"failed import staging cleaned");
 check(!ctx.hasChanges,@"context clean after commit or rollback");check(refreshes==(success?1:0),@"refresh only after commit");
 NSLog(@"PASS %@: durable records and original bytes verified",mode);
} }
'''
header = r'''
#import <Cocoa/Cocoa.h>
#import <CoreData/CoreData.h>
#import "N2ManagedDatabase.h"
@interface DicomStudy : NSManagedObject
@property(retain) NSNumber *lockedStudy, *numberOfImages;
@property(retain) NSString *studyInstanceUID, *patientUID, *reportURL;
@property(retain) NSSet *series;
- (NSArray *)imageSeries;
- (NSSet *)keyImages;
- (NSArray *)roiImages;
@end
@interface DicomSeries : NSManagedObject
@property(retain) DicomStudy *study;
@property(retain) NSSet *images;
@property(retain) NSString *name;
@property(retain) NSNumber *numberOfImages;
@property(retain) NSData *thumbnail;
@end
@interface Wait : NSObject
- (id)initWithString:(NSString *)s;
- (NSProgressIndicator *)progress;
- (void)setCancel:(BOOL)b;
- (void)showWindow:(id)s;
- (BOOL)pollCancellation;
- (void)incrementBy:(double)n;
- (void)close;
@end
@interface DicomFile : NSObject
{ NSMutableDictionary *_dicomElements; }
- (NSMutableDictionary *)dicomElements;
- (id)init:(NSString *)p DICOMOnly:(BOOL)b;
@end
@interface ViewerController : NSObject
+ (NSArray *)getDisplayed2DViewers;
- (NSArray *)fileList;
@property(readonly) NSWindow *window;
@end
@interface DicomDatabase : NSObject
@property(retain) N2ManagedObjectContext *managedObjectContext;
@property BOOL isReadOnly;
- (BOOL)isLocal;
- (void)save;
- (BOOL)save:(NSError **)error;
- (NSString *)uniquePathForNewDataFileWithExtension:(NSString *)ext;
- (NSArray *)addFilesAtPaths:(NSArray *)paths postNotifications:(BOOL)a dicomOnly:(BOOL)b rereadExistingItems:(BOOL)c generatedByOsiriX:(BOOL)d importedFiles:(BOOL)e returnArray:(BOOL)f;
@end
@interface BrowserController : NSObject
@property(retain) DicomDatabase *database;
@property BOOL losesContent, originalsRemain;
+ (BrowserController *)currentBrowser;
- (void)addFileToDeleteQueue:(NSString *)path;
- (void)outlineViewRefresh;
- (void)refreshAlbums;
@end
'''
# The Swift DicomImage: the production -validateForDelete: and its helpers. The
# members it sends that the doubles provide are declared, not implemented:
# Core Data generates -completePath, the category the rest.
image_class = r'''
import Cocoa
import CoreData
import IsiXDatabase
HELPERS
@objc(DicomImage)
public final class DicomImage: NSManagedObject {
    @NSManaged public func completePath() -> String!
    @NSManaged public func sopInstanceUID() -> String!
    @NSManaged public var frameID: NSNumber!
    @NSManaged public var numberOfFrames: NSNumber!
    @NSManaged public func inDatabaseFolder() -> NSNumber!
    @NSManaged public func path() -> String!
    @NSManaged public var series: DicomSeries?
    // The images here are DICOM: their ROIs are in reports.
    func removeROIFileAfterDeletion() {}
    DELETE_METHOD
}
// The registered source the deletion reaches the browser's delete queue through,
// as the process graph does.
extension DicomDatabase {
    convenience init?(for context: NSManagedObjectContext) { return nil }
    var baseDirPath: String? { nil }
    var dataBaseDirPath: String? { "/database" }
}
// The placeholders of a study: which ones are forgotten, where the driver reads it.
enum ExcludedSeries {
    static func forget(study: String, database: String) {
        UserDefaults.standard.setVolatileDomain(["studies": [study]], forName: "forgotten")
    }
}
struct ProcessGraph {
    func queueForDeletion(_ file: String?, in folder: String?) {
        guard let file else { return }
        BrowserController.currentBrowser()?.addFile(toDeleteQueue: file)
    }
}
struct BrowserDatabaseSource {
    static let process = BrowserDatabaseSource()
    let processGraph = ProcessGraph()
}
ATTEMPT
// The single entry, indexing on the calling thread as it does: what the preset
// passes is test-ingest-preset-equivalence's, and what is checked here is that
// the batch stays synchronous inside the atomic changes.
enum IngestPreset { case anonymization }
struct DatabaseIngest {
    static let process = DatabaseIngest()
    func index(_ paths: [Any]?, preset: IngestPreset, in database: DicomDatabase) -> [Any]? {
        database.addFiles(atPaths: paths, postNotifications: true, dicomOnly: true, rereadExistingItems: true,
                          generatedByOsiriX: true, importedFiles: false, returnArray: true)
    }
}
REPORTED
@MainActor struct AnonymizedImport {
    let database: DicomDatabase?
REFUSAL
METHOD
}
// What the end of the sheet does after a committed import: the browser refreshes.
extension BrowserController {
    @objc(importAnonymizedFiles:originalImages:replace:error:)
    func importAnonymizedFiles(_ files: [String: String], originalImages: [DicomImage], replace: Bool) throws {
        let database = self.database
        try MainActor.assumeIsolated {
            let importer = AnonymizedImport(database: database)
            if ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("frames-") }) {
                try importer.importFiles(files, originals: originalImages, replace: false) { _, _ in true }
            } else if ProcessInfo.processInfo.arguments.contains("wrong-link") {
                // The file count is right but the teaching case's link check
                // rejects one image. The whole series must roll back.
                let refused = files.keys.sorted().last
                try importer.importFiles(files, originals: originalImages, replace: false) { path, _ in path != refused }
            } else {
                losesContent = replace && importer.replacementLosesContent(files, originals: originalImages)
                originalsRemain = try importer.importFiles(files, originals: originalImages, replace: replace)
            }
        }
        outlineViewRefresh()
        refreshAlbums()
    }
}
'''.replace('HELPERS', helpers).replace('DELETE_METHOD', delete_method).replace('ATTEMPT', attempt).replace('REPORTED', reported).replace('REFUSAL', refusal).replace('METHOD', method)
with tempfile.TemporaryDirectory(prefix='horos-anonymization-') as tmp:
    path=Path(tmp)
    library, archives = n2_database_harness.library(path/'n2')
    (path/'test.mm').write_text(harness)
    (path/'harness.h').write_text(header)
    (path/'bridge.h').write_text('#import "harness.h"\n#import "HorosObjCException.h"\n#import "HorosAnonymizationSafety.h"\n')
    (path/'DicomImage.swift').write_text(image_class)
    subprocess.run(['xcrun','clang','-c','-x','objective-c','-DNDEBUG','-DOSIRIX_VIEWER','-fblocks','-fobjc-exceptions','-Wno-deprecated-declarations','-I'+str(path),'-I'+str(library),'-I'+str(root/'Horos/Sources'),str(path/'test.mm'),'-o',str(path/'test.o')],check=True)
    subprocess.run(['xcrun','swiftc','-parse-as-library','-I',str(library/'modules'),'-import-objc-header',str(path/'bridge.h'),'-Xcc','-I'+str(path),'-Xcc','-I'+str(library),'-Xcc','-I'+str(root/'Horos/Sources'),
                    str(path/'DicomImage.swift'),str(path/'test.o'),*archives,'-framework','Cocoa','-framework','CoreData','-o',str(path/'test')],check=True)
    for mode in ['empty','missing','readonly','locked','copy','format','partial','neighbor','wrong-link','duplicate-uid','import','exception','late-import','cancel','save','success','add',
                 'shared-add','shared-replace','add-identity','takes-original','replace-identity',
                 'annotated-whole','annotated-part','annotated-save',
                 'frames-valid','frames-duplicate','frames-missing','frames-range','frames-size']:
        folder=path/mode;folder.mkdir()
        subprocess.run([str(path/'test'),mode,str(folder),'-com.apple.CoreData.ConcurrencyDebug','1'],check=True)
