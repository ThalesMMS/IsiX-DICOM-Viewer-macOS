#!/usr/bin/env python3
"""Exercise the current metadata window, production writer and reopened values.

The nib/UI driver covers top-level add/remove/private/nested edits, partial
results, a whole multi-valued element and its empty first value. Assertions use
persisted semantic values; serializers need not emit identical whole files.

Default: current Swift controller and DCMTK writer. --compare-former explicitly
builds the historical Objective-C/GDCM controller as an additional reference;
its byte comparison is informational and does not define current acceptance.

Usage: test-xml-editor-write.py [--current-only | --compare-former] [--former REVISION]
       [--products DIR] [--keep DIR]
"""
import argparse
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the tools it runs
from dcmtk_build import BUILD, ROOT, dcmtk_flags  # noqa: E402
import process_graph_stand_in  # noqa: E402
import horos_reader  # noqa: E402

SKIPPED = 2
parser = argparse.ArgumentParser()
parser.add_argument('--former', default='c5a5afd73')
parser.add_argument('--current-only', action='store_true', default=True, help='validate the current writer/UI without building the historical controller')
parser.add_argument('--compare-former', dest='current_only', action='store_false', help='also build the historical controller, for a semantic reference')
parser.add_argument('--products', default=str(ROOT / 'build/Build/Products' / BUILD.name))
parser.add_argument('--keep', help='copy the fixture and the written files into this folder')
args = parser.parse_args()

reason = horos_reader.missing(args.products)
gdcm = BUILD / 'GDCM.build/Install'
if not args.current_only and reason is None and not (gdcm / 'lib/libgdcmMSFF.a').is_file():
    reason = 'no GDCM in the build'
if reason:
    print('skipped: %s: --products DIR' % reason, file=sys.stderr)
    raise SystemExit(SKIPPED)
if not args.current_only and subprocess.run(['git', '-C', str(ROOT), 'cat-file', '-e', args.former + ':Horos/Sources/XMLController.m'],
                  capture_output=True).returncode:
    print('skipped: %s has no XMLController.m: --former REVISION' % args.former, file=sys.stderr)
    raise SystemExit(SKIPPED)
SOURCES = ROOT / 'Horos/Sources'
ADAPTERS = SOURCES / 'Adapters/DCMTK'


def former(path):
    return subprocess.run(['git', '-C', str(ROOT), 'show', '%s:%s' % (args.former, path)],
                          check=True, capture_output=True).stdout


# The application's classes the window reaches, reduced to what it uses. Both
# builds read these under the headers' own names.
STUBS_H = r'''
#import <Cocoa/Cocoa.h>
#import <CoreData/CoreData.h>
void N2ManagedObjectContextPerformAndWait(NSManagedObjectContext *context, void (NS_NOESCAPE ^block)(void));

@class DicomSeries, DicomStudy;

@interface OSIWindowController : NSWindowController
- (void) setMagnetic:(BOOL) a;
@end

@interface DicomStudy : NSManagedObject
@property(nonatomic, retain) NSString *name, *studyName, *patientID;
@end
@interface DicomSeries : NSManagedObject
@property(nonatomic, retain) DicomStudy *study;
@end
@interface DicomImage : NSManagedObject
@property(nonatomic, retain) DicomSeries *series;
@property(nonatomic, retain) NSString *pathString;
- (NSString*) completePath;
@end

@interface DicomDatabase : NSObject
@property(readonly) NSManagedObjectModel *managedObjectModel;
@property(readonly) NSManagedObjectContext *managedObjectContext;
- (NSArray*) addFilesAtPaths:(NSArray*) paths postNotifications:(BOOL) a dicomOnly:(BOOL) b rereadExistingItems:(BOOL) c generatedByOsiriX:(BOOL) d importedFiles:(BOOL) e returnArray:(BOOL) f;
- (NSArray*) objectsWithIDs:(NSArray*) ids;
@end

@interface BrowserController : NSObject
+ (BrowserController*) currentBrowser;
@property(readonly) DicomDatabase *database;
- (NSArray*) childrenArray: (id) item;
- (void) proceedDeleteObjects: (NSArray*) objectsToDelete;
@end

@interface ViewerController : NSWindowController
- (void) checkEverythingLoaded;
- (DicomImage *) currentImage;
- (BOOL) sortSeriesByDICOMGroup: (int) gr element: (int) el;
@end

@interface DCMView : NSView
- (BOOL) is2DViewer;
- (id) windowController;
@end

@interface DCMPix : NSObject
+ (void) purgeCachedDictionaries;
@end

@interface AppController : NSObject
+ (void) resizeWindowWithAnimation:(NSWindow*) window newSize: (NSRect) newWindowFrame;
@end

@interface PluginManager : NSObject
+ (NSMutableDictionary*) plugins;
@end

@interface PluginFilter : NSObject
- (NSArray*) toolbarAllowedIdentifiersForViewer:(id) controller;
- (NSToolbarItem*) toolbarItemForItemIdentifier:(NSString*) identifier forViewer:(id) controller;
@end

// The optional plugin messages the Swift editor asks a plugin about.
@protocol HorosPluginFilterMessages <NSObject>
@optional
- (NSArray*) toolbarAllowedIdentifiersForViewer:(id) controller;
- (NSToolbarItem*) toolbarItemForItemIdentifier:(NSString*) identifier forViewer:(id) controller;
@end

NSXMLDocument* HorosXMLFromFVTiff(NSString* srcFile);

@interface DicomFile : NSObject
+ (BOOL) isDICOMFile:(NSString *) file;
+ (BOOL) isFVTiffFile:(NSString *) file;
+ (BOOL) isNIfTIFile:(NSString *) file;
+ (NSXMLDocument *) getNIfTIXML : (NSString *) file;
+ (NSArray*) getEncodingArrayForFile: (NSString*) file;
@end

@interface NSString (DICOMToNSString)
+ (NSStringEncoding) encodingForDICOMCharacterSet:(NSString *) characterSet;
@end

@interface WaitRendering : NSWindowController
- (id) init:(NSString*) s;
@end

extern NSString* const OsirixCloseViewerNotification;
extern NSString* const OsirixDicomDatabaseDidChangeContextNotification;
extern NSString* const OsirixDCMViewIndexChangedNotification;

#ifndef N2LogExceptionWithStackTrace
#ifdef __cplusplus
extern "C"
#endif
void _N2LogExceptionImpl(NSException* e, BOOL logStack, const char* pf);
#define N2LogException(e, ...) _N2LogExceptionImpl(e, NO, __PRETTY_FUNCTION__)
#define N2LogExceptionWithStackTrace(e, ...) _N2LogExceptionImpl(e, YES, __PRETTY_FUNCTION__)
#endif
'''

STUBS_M = r'''
#import "stubs.h"
#import "HorosAlertPanel.h"
#include <stdarg.h>

void N2ManagedObjectContextPerformAndWait(NSManagedObjectContext *context, void (NS_NOESCAPE ^block)(void)) {
    if (context) [context performBlockAndWait:block];
    else block();
}

NSString* const OsirixCloseViewerNotification = @"OsirixCloseViewerNotification";
NSString* const OsirixDicomDatabaseDidChangeContextNotification = @"OsirixDicomDatabaseDidChangeContextNotification";
NSString* const OsirixDCMViewIndexChangedNotification = @"OsirixDCMViewIndexChangedNotification";

void _N2LogExceptionImpl(NSException* e, BOOL logStack, const char* pf) { NSLog(@"%s: %@", pf, e); }
NSXMLDocument* XML_from_FVTiff(NSString* srcFile) { return nil; }
NSXMLDocument* HorosXMLFromFVTiff(NSString* srcFile) { return nil; }

@implementation OSIWindowController
- (void) setMagnetic:(BOOL) a {}
@end

@implementation DicomStudy
@dynamic name, studyName, patientID;
@end
@implementation DicomSeries
@dynamic study;
@end
@implementation DicomImage
@dynamic series, pathString;
- (NSString*) completePath { return self.pathString; }
@end

static NSManagedObjectContext *harnessContext;
static NSManagedObjectModel *harnessModel;

@implementation DicomDatabase
- (NSManagedObjectModel *) managedObjectModel { return harnessModel; }
- (NSManagedObjectContext *) managedObjectContext { return harnessContext; }
// The file is reread into the same image, as the database does for a file it has.
- (NSArray*) addFilesAtPaths:(NSArray*) paths postNotifications:(BOOL) a dicomOnly:(BOOL) b rereadExistingItems:(BOOL) c generatedByOsiriX:(BOOL) d importedFiles:(BOOL) e returnArray:(BOOL) f
{
    NSFetchRequest *request = [NSFetchRequest fetchRequestWithEntityName: @"Image"];
    return [[harnessContext executeFetchRequest: request error: NULL] valueForKey: @"objectID"];
}
- (NSArray*) objectsWithIDs:(NSArray*) ids
{
    NSMutableArray *objects = [NSMutableArray array];
    for (NSManagedObjectID *i in ids) [objects addObject: [harnessContext objectWithID: i]];
    return objects;
}
@end

@implementation BrowserController
+ (BrowserController*) currentBrowser { static BrowserController *b; if (!b) b = [[BrowserController alloc] init]; return b; }
- (DicomDatabase *) database { static DicomDatabase *d; if (!d) d = [[DicomDatabase alloc] init]; return d; }
- (NSArray*) childrenArray: (id) item { return @[]; }
- (void) proceedDeleteObjects: (NSArray*) objectsToDelete { printf("unexpected: the edit deleted database objects\n"); exit(1); }
@end

@implementation ViewerController
- (void) checkEverythingLoaded {}
- (DicomImage *) currentImage { return nil; }
- (BOOL) sortSeriesByDICOMGroup: (int) gr element: (int) el { return NO; }
@end

@implementation DCMView
- (BOOL) is2DViewer { return NO; }
- (id) windowController { return nil; }
@end

@implementation DCMPix
+ (void) purgeCachedDictionaries {}
@end

@implementation AppController
+ (void) resizeWindowWithAnimation:(NSWindow*) window newSize: (NSRect) newWindowFrame {}
@end

@implementation PluginManager
+ (NSMutableDictionary*) plugins { return [NSMutableDictionary dictionary]; }
@end

@implementation PluginFilter
- (NSArray*) toolbarAllowedIdentifiersForViewer:(id) controller { return nil; }
- (NSToolbarItem*) toolbarItemForItemIdentifier:(NSString*) identifier forViewer:(id) controller { return nil; }
@end

@implementation DicomFile
+ (BOOL) isDICOMFile:(NSString *) file { return [[file pathExtension] isEqualToString: @"dcm"]; }
+ (BOOL) isFVTiffFile:(NSString *) file { return NO; }
+ (BOOL) isNIfTIFile:(NSString *) file { return NO; }
+ (NSXMLDocument *) getNIfTIXML : (NSString *) file { return nil; }
@end

@implementation NSString (DICOMToNSString)
+ (NSStringEncoding) encodingForDICOMCharacterSet:(NSString *) characterSet
{
    if ([characterSet isEqualToString: @"ISO_IR 100"]) return NSISOLatin1StringEncoding;
    if ([characterSet isEqualToString: @"ISO_IR 192"]) return NSUTF8StringEncoding;
    return NSASCIIStringEncoding;
}
@end

@implementation WaitRendering
- (id) init:(NSString*) s { return [super initWithWindow: nil]; }
@end

// The alerts answer their default button; the question is printed.
static NSString *lastCritical;
static NSInteger criticals;
NSString *HarnessLastCritical(void) { return lastCritical; }
NSInteger HarnessCriticals(void) { return criticals; }
static NSInteger Answer(NSString *title, NSString *message)
{
    printf("alert: %s: %s\n", title.UTF8String, message.UTF8String);
    return NSAlertDefaultReturn;
}

@implementation HorosAlertPanel
+ (NSInteger)defaultResponse { return HorosAlertDefaultResponse; }
+ (NSInteger)alternateResponse { return HorosAlertAlternateResponse; }
+ (NSInteger)otherResponse { return HorosAlertOtherResponse; }
+ (NSInteger)runWithTitle:(NSString *)title message:(NSString *)message defaultButton:(NSString *)defaultButton alternateButton:(NSString *)alternateButton otherButton:(NSString *)otherButton { return Answer(title, message); }
+ (NSInteger)runInformationalWithTitle:(NSString *)title message:(NSString *)message defaultButton:(NSString *)defaultButton alternateButton:(NSString *)alternateButton otherButton:(NSString *)otherButton { return Answer(title, message); }
+ (NSInteger)runCriticalWithTitle:(NSString *)title message:(NSString *)message defaultButton:(NSString *)defaultButton alternateButton:(NSString *)alternateButton otherButton:(NSString *)otherButton { criticals++; lastCritical = [message copy]; return Answer(title, message); }
@end

// The former code called AppKit's panels; its build renames them to these.
NSInteger HarnessRunAlertPanel(NSString *title, NSString *msgFormat, NSString *defaultButton, NSString *alternateButton, NSString *otherButton, ...)
{
    va_list args; va_start(args, otherButton);
    NSString *message = [[[NSString alloc] initWithFormat: msgFormat arguments: args] autorelease];
    va_end(args);
    return Answer(title, message);
}
NSInteger HarnessRunInformationalAlertPanel(NSString *title, NSString *msgFormat, NSString *defaultButton, NSString *alternateButton, NSString *otherButton, ...)
{
    va_list args; va_start(args, otherButton);
    NSString *message = [[[NSString alloc] initWithFormat: msgFormat arguments: args] autorelease];
    va_end(args);
    return Answer(title, message);
}
NSInteger HarnessRunCriticalAlertPanel(NSString *title, NSString *msgFormat, NSString *defaultButton, NSString *alternateButton, NSString *otherButton, ...)
{
    va_list args; va_start(args, otherButton);
    NSString *message = [[[NSString alloc] initWithFormat: msgFormat arguments: args] autorelease];
    va_end(args);
    return Answer(title, message);
}

// The model of the three entities the window reads.
void HarnessMakeDatabase(void)
{
    NSEntityDescription *study = [[[NSEntityDescription alloc] init] autorelease];
    study.name = @"Study"; study.managedObjectClassName = @"DicomStudy";
    NSEntityDescription *series = [[[NSEntityDescription alloc] init] autorelease];
    series.name = @"Series"; series.managedObjectClassName = @"DicomSeries";
    NSEntityDescription *image = [[[NSEntityDescription alloc] init] autorelease];
    image.name = @"Image"; image.managedObjectClassName = @"DicomImage";
    NSMutableArray *studyProperties = [NSMutableArray array];
    for (NSString *name in @[@"name", @"studyName", @"patientID"]) {
        NSAttributeDescription *a = [[[NSAttributeDescription alloc] init] autorelease];
        a.name = name; a.attributeType = NSStringAttributeType; a.optional = YES;
        [studyProperties addObject: a];
    }
    NSAttributeDescription *path = [[[NSAttributeDescription alloc] init] autorelease];
    path.name = @"pathString"; path.attributeType = NSStringAttributeType; path.optional = YES;
    NSRelationshipDescription *seriesStudy = [[[NSRelationshipDescription alloc] init] autorelease];
    seriesStudy.name = @"study"; seriesStudy.destinationEntity = study; seriesStudy.maxCount = 1; seriesStudy.optional = YES;
    NSRelationshipDescription *imageSeries = [[[NSRelationshipDescription alloc] init] autorelease];
    imageSeries.name = @"series"; imageSeries.destinationEntity = series; imageSeries.maxCount = 1; imageSeries.optional = YES;
    study.properties = studyProperties;
    series.properties = @[seriesStudy];
    image.properties = @[path, imageSeries];
    harnessModel = [[NSManagedObjectModel alloc] init];
    harnessModel.entities = @[study, series, image];
    NSPersistentStoreCoordinator *coordinator = [[NSPersistentStoreCoordinator alloc] initWithManagedObjectModel: harnessModel];
    [coordinator addPersistentStoreWithType: NSInMemoryStoreType configuration: nil URL: nil options: nil error: NULL];
    harnessContext = [[NSManagedObjectContext alloc] initWithConcurrencyType: NSMainQueueConcurrencyType];
    harnessContext.persistentStoreCoordinator = coordinator;
}

DicomImage *HarnessMakeImage(NSString *path)
{
    DicomStudy *study = [NSEntityDescription insertNewObjectForEntityForName: @"Study" inManagedObjectContext: harnessContext];
    study.name = @"HARNESS^828"; study.studyName = @"XML editor"; study.patientID = @"PID-828";
    DicomSeries *series = [NSEntityDescription insertNewObjectForEntityForName: @"Series" inManagedObjectContext: harnessContext];
    series.study = study;
    DicomImage *image = [NSEntityDescription insertNewObjectForEntityForName: @"Image" inManagedObjectContext: harnessContext];
    image.series = series; image.pathString = path;
    [harnessContext save: NULL];
    return image;
}
'''

# Only the members XMLController.swift sends; its toolbar is not what is tested.
TOOLBAR_SWIFT = r'''
import AppKit

// The graph of the database window, as the application controller makes it
// from the browser; the stand-in graph hands it out over the stub's browser.
final class BrowserWindowGraph {
    let browser: BrowserController
    init(browser: BrowserController) { self.browser = browser }
}
extension ProcessGraph {
    var browserWindow: BrowserWindowGraph? { BrowserController.currentBrowser().map { BrowserWindowGraph(browser: $0) } }
}

// As the real one: the file goes to the database with the options of Modify DICOM.
enum IngestPreset { case modify }
struct DatabaseIngest {
    static let process = DatabaseIngest()
    var browserDatabase: DicomDatabase? { BrowserController.currentBrowser()?.database }
    func index(_ paths: [Any]?, preset: IngestPreset, in database: DicomDatabase) -> [Any]? {
        database.addFiles(atPaths: paths, postNotifications: true, dicomOnly: true, rereadExistingItems: true,
                          generatedByOsiriX: false, importedFiles: false, returnArray: true)
    }
}

@objc(HorosToolbarPolicy)
public final class ToolbarPolicy: NSObject {
    @objc public static let spaceItemIdentifier = "HorosToolbarSpaceItem"
    @objc(prepareItem:) public static func prepare(_ item: NSToolbarItem?) {}
    public static func designedSize(of view: NSView?) -> NSSize { view?.frame.size ?? .zero }
    public static func constrainView(of item: NSToolbarItem?, minimum: NSSize, maximum: NSSize) {}
    @objc(spaceItemForIdentifier:) public static func spaceItem(for identifier: String) -> NSToolbarItem? { return nil }
    @objc(adoptToolbar:inWindow:) public static func adopt(toolbar: NSToolbar?, in window: NSWindow?) {}
}
'''

# The database the edited files go back to and the removal of the rows an edit
# replaced (XMLController+EditedFiles.swift, which reads the database rules):
# the harness's rows are all rows of the browser's database. And the studies of
# those files (MetadataEditedStudies.swift), none of which an edit here moves,
# with the one patient there is: test-metadata-patient-correction.py has theirs.
EDITED_FILES_SWIFT = r'''
import AppKit
import CoreData
import IsiXDICOMFile

struct BrowserDatabaseSource {
    let processGraph: ProcessGraph
    static let process = BrowserDatabaseSource(processGraph: ProcessGraph.process)
}
extension XMLController {
    static func database(ofEdited rows: [Any]?, image: NSManagedObject?, source: BrowserDatabaseSource) -> DicomDatabase? {
        BrowserController.currentBrowser()?.database
    }
    static func editedFiles(of rows: [Any]?, in database: DicomDatabase?) -> [String]? {
        (rows ?? []).compactMap { ($0 as? DicomImage)?.completePath() }
    }
    static func filesTaking(_ tagAndValues: [Any]?, among files: [String]) -> [String]? { files }
    @MainActor static func removeReplacedRows(_ rows: [Any], from database: DicomDatabase, browser: BrowserController?) {
        browser?.proceedDelete(rows)
    }
}
@MainActor struct MetadataEditedStudies {
    init(rows: [Any]?, files: [Any]?, database: DicomDatabase) {}
    func confirms(_ edits: [Any]) -> Bool { true }
    func keepUIDs(_ edits: [Any]) -> Bool { true }
    mutating func correctAtServer(_ edits: [Any]) -> Bool { true }
    func ownReports(reachedBy edits: [Any]) -> [DicomImage] { [] }
    func write(_ edits: [Any], in reports: [DicomImage]) -> (toSend: [String], refused: Int) { ([], 0) }
    static func tell(ofReportsNotEdited reports: Int) {}
    let filesLeftAtServer = 0
    func filesOfFormerPatient() -> [String] { [] }
    func namePartedImages() {}
    func takePatient() -> [String] { [] }
    func rowsReplaced(by images: [Any]?) -> [DicomImage] { [] }
    func identityChanges(readAgain images: [Any]?) -> [Never] { [] }
    static func tell(ofFilesThatKeepTheirPatient files: Int) {}
}
enum PortalLinkFollowing {
    static func follow(_ changes: [Never], savedIn context: NSManagedObjectContext?) {}
}
// The database of the harness keeps its index.
@MainActor struct MetadataWindowImage {
    let database: DicomDatabase?, image: DicomImage
    init?(_ image: DicomImage?, in database: DicomDatabase?) {
        guard let image else { return nil }
        self.database = database; self.image = image
    }
    func find() -> DicomImage? { image }
    static func tellGone() { print("the image is gone") }
}
@MainActor struct PatientHistoryStandIn { func studiesEdited() {} }
extension BrowserController { @MainActor var patientHistory: PatientHistoryStandIn { PatientHistoryStandIn() } }
@MainActor struct MetadataPatientStudies {
    let edited: [DicomStudy]
    init(of study: DicomStudy?) { edited = [study].compactMap { $0 } }
    func confirms(rows: [Any]?, files: Int) -> Bool { true }
}
extension DicomStudy {
    private static let editLock = NSRecursiveLock()
    static func dbModifyLock() -> NSRecursiveLock? { editLock }
}
'''


def tag_workers():
    """Run the entity writers on the same in-memory rows as the editor."""
    chunks = []
    for entity in ('DicomImage', 'DicomSeries', 'DicomStudy'):
        source = (SOURCES / (entity + '.swift')).read_text()
        start = source.index('    @objc(dcmodifyThread:)')
        end = source.index('\n    }', start) + len('\n    }')
        chunks.append('extension ' + entity + ' {\n' + source[start:end] + '\n}')
        if entity == 'DicomStudy':
            start = source.index('fileprivate func dicomStudyLength(')
            chunks.append(source[start:source.index('\n}', start) + 2])
    return '\n'.join(chunks)


FVTIFF_H = '''#import <Foundation/Foundation.h>
NSXMLDocument* XML_from_FVTiff(NSString* srcFile);
'''

# The headers the former XMLController.m, the category and the +CAPI.m import
# by name, which are the stand-ins above here.
STUB_NAMES = ['WaitRendering.h', 'DicomFile.h', 'DicomFileDCMTKCategory.h', 'BrowserController.h',
              'ViewerController.h', 'AppController.h', 'DCMPix.h', 'MutableArrayCategory.h', 'Notifications.h',
              'DICOMToNSString.h', 'N2Debug.h', 'DicomStudy.h', 'DicomSeries.h', 'DicomImage.h',
              'DicomDatabase.h', 'PluginManager.h', 'OSIWindowController.h']

DRIVER = r'''
#import "stubs.h"
#import "XMLController.h"
#import "XMLControllerDCMTKCategory.h"
#import "HorosDCMTKObject.h"
#import "HorosDICOMWriter.h"
#import <DCM/DCM.h>
#import <DCM/DCMAbstractSyntaxUID.h>
#undef verify
#include <dcmtk/config/osconfig.h>
#include <dcmtk/dcmdata/dcfilefo.h>
#include <dcmtk/dcmdata/dcdeftag.h>

// -[DicomFile getEncodingArrayForFile:] of DicomFile+DCMTKFields.swift, whose
// fallback, for a file that states no character set, is Latin-1 here.
@implementation DicomFile (HarnessEncoding)
+ (NSArray*) getEncodingArrayForFile: (NSString*) file
{
    DcmFileFormat fileformat;
    NSArray *encodingArray = nil;
    fileformat.loadFile( [file UTF8String], EXS_Unknown, EGL_noChange, DCM_MaxReadLength, ERM_autoDetect);
    DcmDataset *dataset = fileformat.getDataset();
    const char *string = NULL;
    if( dataset && dataset->findAndGetString(DCM_SpecificCharacterSet, string, OFFalse).good() && string != NULL)
        encodingArray = [[NSString stringWithCString:string encoding: NSISOLatin1StringEncoding] componentsSeparatedByString:@"\\"];
    if( encodingArray == nil)
        encodingArray = [NSArray arrayWithObject: @"ISO_IR 100"];
    return encodingArray;
}
@end

extern "C" void HorosTestRegisterDecoders(void);
extern "C" void HarnessMakeDatabase(void);
extern "C" DicomImage *HarnessMakeImage(NSString *path);
extern "C" NSString *HarnessLastCritical(void);
extern "C" NSInteger HarnessCriticals(void);

@protocol HarnessTagWorker
- (void)dcmodifyThread:(NSDictionary *)parameters;
@end

static void fail(const char *what) { printf("FAIL: %s\n", what); fflush(stdout); exit(1); }

// The synthetic file: a name, a multi-valued element, a description, a sequence
// with one item, a private creator and element, in Latin-1.
static void MakeFixture(NSString *path)
{
    NSString *source = [path stringByAppendingString: @".source"];
    HorosDICOMWriter *writer = [[[HorosDICOMWriter alloc] init] autorelease];
    [writer setValues: @[[DCMAbstractSyntaxUID secondaryCaptureImageStorage]] forName: @"SOPClassUID"];
    [writer setValues: @[@"1.2.826.0.1.3680043.2.1125.828.1"] forName: @"SOPInstanceUID"];
    [writer setValues: @[@"1.2.826.0.1.3680043.2.1125.828.2"] forName: @"StudyInstanceUID"];
    [writer setValues: @[@"1.2.826.0.1.3680043.2.1125.828.3"] forName: @"SeriesInstanceUID"];
    [writer setValues: @[@"ISO_IR 100"] forName: @"SpecificCharacterSet"];
    [writer setValues: @[@"HARNESS^828"] forName: @"PatientsName"];
    [writer setValues: @[@"PID-828"] forName: @"PatientID"];
    [writer setValues: @[@"Study to delete"] forName: @"StudyDescription"];
    [writer setValues: @[@"ORIGINAL", @"PRIMARY", @"AXIAL"] forName: @"ImageType"];
    [writer setValues: @[@"", @"B", @"C"] forName: @"OtherPatientIDs"];
    [writer setValues: @[@"OT"] forName: @"Modality"];
    [writer setValues: @[@"0.625", @"0.625"] forName: @"PixelSpacing"];
    [writer setValues: @[@4] forName: @"Rows"];
    [writer setValues: @[@4] forName: @"Columns"];
    [writer setValues: @[@1] forName: @"SamplesperPixel"];
    [writer setValues: @[@"MONOCHROME2"] forName: @"PhotometricInterpretation"];
    [writer setValues: @[@16] forName: @"BitsAllocated"];
    [writer setValues: @[@16] forName: @"BitsStored"];
    [writer setValues: @[@15] forName: @"HighBit"];
    [writer setValues: @[@0] forName: @"PixelRepresentation"];
    [writer setData: [NSMutableData dataWithLength: 32] forName: @"PixelData" vr: @"OW"];
    if (![writer writeToFile: source transferSyntax: @"1.2.840.10008.1.2.1"]) fail("the source was not written");

    DCMObject *object = [DCMObject objectWithContentsOfFile: source decodingPixelData: NO];
    DCMSequenceAttribute *references = [DCMSequenceAttribute sequenceAttributeWithName: @"ReferencedImageSequence"];
    DCMObject *item = [DCMObject dcmObject];
    [item setAttributeValues: [NSMutableArray arrayWithObject: @"1.2.840.10008.5.1.4.1.1.7"] forName: @"ReferencedSOPClassUID"];
    [item setAttributeValues: [NSMutableArray arrayWithObject: @"1.2.826.0.1.3680043.2.1125.828.9"] forName: @"ReferencedSOPInstanceUID"];
    [references addItem: item];
    [object setAttribute: references];
    [object setAttributeValues: [NSMutableArray arrayWithObject: @"ISO_IR 100"] forName: @"SpecificCharacterSet"];
    [object setAttribute: [DCMAttribute attributeWithAttributeTag: [DCMAttributeTag tagWithGroup: 0x0009 element: 0x0010] vr: @"LO" values: [NSMutableArray arrayWithObject: @"HOROS 828"]]];
    DCMAttributeTag *privateTag = [DCMAttributeTag tagWithGroup: 0x0009 element: 0x1001];
    privateTag.vr = @"LO";
    [object setAttribute: [DCMAttribute attributeWithAttributeTag: privateTag vr: @"LO" values: [NSMutableArray arrayWithObject: @"private value"]]];
    if (![object writeToFile: path withTransferSyntax: [DCMTransferSyntax ExplicitVRLittleEndianTransferSyntax] quality: DCMLosslessQuality AET: @"HARNESS828" atomically: YES])
        fail("the fixture was not written");
}

static NSXMLElement *Row(NSOutlineView *table, NSString *path, id controller)
{
    for (NSInteger i = 0; i < table.numberOfRows; i++) {
        id item = [table itemAtRow: i];
        if ([[controller getPath: item] isEqualToString: path]) return item;
    }
    printf("FAIL: no row %s\n", path.UTF8String);
    exit(1);
}

static void Spin(void) { [[NSRunLoop currentRunLoop] runUntilDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]]; }

// As the outline sends an edited cell. The edit is recorded on the next turn of
// the run loop, which a loaded machine can take longer than one Spin to reach:
// the row shows the new value once it is.
static void Edit(id controller, NSOutlineView *table, NSString *path, NSString *value)
{
    NSTableColumn *column = [table tableColumnWithIdentifier: @"stringValue"];
    NSXMLElement *row = Row(table, path, controller);
    [controller outlineView: table setObjectValue: value forTableColumn: column byItem: row];
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow: 10];
    do Spin();
    while (![[controller outlineView: table objectValueForTableColumn: column byItem: row] isEqual: value] && limit.timeIntervalSinceNow > 0);
    printf("edited %s\n", path.UTF8String);
}

// The person was told, with `expected` in the text, and nothing is to be applied.
static void CheckRefused(id controller, NSInteger criticals, NSString *what, NSString *expected)
{
    if (HarnessCriticals() != criticals + 1 || ![HarnessLastCritical() containsString: expected] ||
        [[controller valueForKey: @"modificationsToApply"] boolValue]) {
        printf("FAIL: %s was not refused with %s\n", what.UTF8String, expected.UTF8String);
        exit(1);
    }
}

// As Edit, for a value of another format: the row keeps the one it has.
static void Refuse(id controller, NSOutlineView *table, NSString *path, NSString *value, NSString *expected)
{
    NSTableColumn *column = [table tableColumnWithIdentifier: @"stringValue"];
    NSXMLElement *row = Row(table, path, controller);
    NSString *before = [[[controller outlineView: table objectValueForTableColumn: column byItem: row] copy] autorelease];
    const NSInteger criticals = HarnessCriticals();
    [controller outlineView: table setObjectValue: value forTableColumn: column byItem: row];
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow: 10];
    do Spin();
    while (HarnessCriticals() == criticals && limit.timeIntervalSinceNow > 0);
    CheckRefused(controller, criticals, value, expected);
    if (![[controller outlineView: table objectValueForTableColumn: column byItem: row] isEqual: before]) fail("a refused value is shown in its row");
}

// The Add sheet, as its OK button (tag 1) sends it.
static void Add(id controller, NSString *group, NSString *element, NSString *value)
{
    [[controller valueForKey: @"addGroup"] setStringValue: group];
    [[controller valueForKey: @"addElement"] setStringValue: element];
    [[controller valueForKey: @"addValue"] setStringValue: value];
    NSButton *ok = [[[NSButton alloc] init] autorelease];
    ok.tag = 1;
    [controller executeAdd: ok];
}

// As the Delete key does on the selected row.
static void Delete(id controller, NSOutlineView *table, NSString *path)
{
    NSInteger row = [table rowForItem: Row(table, path, controller)];
    [table selectRowIndexes: [NSIndexSet indexSetWithIndex: row] byExtendingSelection: NO];
    NSEvent *event = [NSEvent keyEventWithType: NSEventTypeKeyDown location: NSZeroPoint modifierFlags: 0 timestamp: 0
                                  windowNumber: 0 context: nil characters: @"\x7f" charactersIgnoringModifiers: @"\x7f"
                                     isARepeat: NO keyCode: 51];
    [controller keyDown: event];
    printf("deleted %s\n", path.UTF8String);
}

int main(int argc, char **argv) { @autoreleasepool {
    [NSApplication sharedApplication];
    HorosTestRegisterDecoders();
    HarnessMakeDatabase();
    NSString *fixture = @(argv[1]), *work = @(argv[2]);
    if (argc > 3 && strcmp(argv[3], "make") == 0) { MakeFixture(fixture); printf("fixture written\n"); return 0; }
    BOOL partial = argc > 3 && strcmp(argv[3], "partial") == 0;
    BOOL values = argc > 3 && strcmp(argv[3], "values") == 0;
    BOOL empty = argc > 3 && strcmp(argv[3], "empty") == 0;
    BOOL formats = argc > 3 && strcmp(argv[3], "formats") == 0;
    BOOL name = argc > 4 && strcmp(argv[3], "name") == 0;
    if (argc > 3 && strcmp(argv[3], "dump") == 0) {
        // What a reader finds in the written file.
        DCMObject *o = [DCMObject objectWithContentsOfFile: work decodingPixelData: NO];
        NSArray *items = [(DCMSequenceAttribute *) [o attributeWithName: @"ReferencedImageSequence"] sequence];
        printf("PatientsName=%s\n", [[o attributeValueWithName: @"PatientsName"] description].UTF8String);
        for (NSString *key in @[@"PixelSpacing", @"PatientsWeight", @"PatientsBirthDate"])
            printf("%s=%s\n", key.UTF8String, [[[o attributeWithName: key] values] componentsJoinedByString: @"\\"].UTF8String ?: "(null)");
        printf("SpecificCharacterSet=%s\n", [[o attributeValueWithName: @"SpecificCharacterSet"] description].UTF8String);
        printf("ImageType=%s\n", [[[o attributeWithName: @"ImageType"] values] componentsJoinedByString: @"\\"].UTF8String);
        printf("OtherPatientIDs=%s\n", [[[o attributeWithName: @"OtherPatientIDs"] values] componentsJoinedByString: @"\\"].UTF8String);
        printf("ReferencedSOPInstanceUID=%s\n", [[items.firstObject attributeValueWithName: @"ReferencedSOPInstanceUID"] description].UTF8String);
        printf("StudyDescription=%s\n", [[o attributeValueWithName: @"StudyDescription"] description].UTF8String);
        printf("SeriesDescription=%s\n", [[o attributeValueWithName: @"SeriesDescription"] description].UTF8String);
        printf("Private=%s\n", [[[o attributeForTag: [DCMAttributeTag tagWithGroup: 0x0009 element: 0x1001]] value] description].UTF8String);
        return 0;
    }
    [[NSUserDefaults standardUserDefaults] setVolatileDomain: @{@"ALLOWDICOMEDITING": @YES, @"DICOM Editing Warning": @YES, @"editingLevel": @0}
                                                     forName: NSArgumentDomain];

    DicomImage *image = HarnessMakeImage(work);
    if (argc > 3 && [@(argv[3]) hasPrefix:@"worker-"]) {
        id<HarnessTagWorker> worker = [@{@"worker-image":image, @"worker-series":image.series,
                                         @"worker-study":image.series.study} objectForKey:@(argv[3])];
        if (!worker) fail("unknown entity writer");
        [worker dcmodifyThread:@{@"files":@[work], @"field":@"(0010,0010)", @"value":@"WORKER^EDIT"}];
        return 0;
    }
    id controller = [[XMLController alloc] initWithImage: image windowName: @"harness" viewer: nil];
    NSOutlineView *table = [controller valueForKey: @"table"];
    if (table == nil) fail("XMLViewer.nib did not connect the outline");
    [controller switchEditing: nil];
    if (![[controller valueForKey: @"editingActivated"] boolValue]) fail("editing is not active");
    [controller deepExpandAllItems: nil];

    if (partial) {
        Edit(controller, table, @"(0010,0010)", @"ACCEPTED^EDIT");
        [[controller valueForKey: @"addGroup"] setStringValue: @"0x0009"];
        [[controller valueForKey: @"addElement"] setStringValue: @"0x10ff"];
        [[controller valueForKey: @"addValue"] setStringValue: @"absent private"];
        NSButton *ok = [[[NSButton alloc] init] autorelease]; ok.tag = 1;
        [controller executeAdd: ok];
    } else if (formats) {
        // Numbers and dates as a person writes them: an element, one of its
        // values and a new element, each refused, and then as DICOM has them.
        Refuse(controller, table, @"(0028,0030)", @"0,625\\0,625", @"0.625\\0.625");
        Refuse(controller, table, @"(0028,0030)[1]", @"0,5", @"0.5");
        NSInteger criticals = HarnessCriticals();
        Add(controller, @"0x0010", @"0x1030", @"72,5");
        CheckRefused(controller, criticals, @"72,5", @"72.5");
        criticals = HarnessCriticals();
        Add(controller, @"0x0010", @"0x0030", @"31/12/1985");
        CheckRefused(controller, criticals, @"31/12/1985", @"YYYYMMDD");
        Edit(controller, table, @"(0028,0030)[1]", @"0.5");
        Add(controller, @"0x0010", @"0x1030", @"72.5");
    } else if (name) {
        Edit(controller, table, @"(0010,0010)", @(argv[4]));
    } else if (empty) {
        // The element's row lists its values, the empty first one included.
        printf("shown=%s\n", [[controller performSelector: @selector(stringsSeparatedForNode:) withObject: Row(table, @"(0010,1000)", controller)] UTF8String]);
        Edit(controller, table, @"(0010,1000)[2]", @"D");
        Delete(controller, table, @"(0010,1000)[1]");
    } else if (values) {
        // Two values of one element; the rows keep the indexes of the file as read.
        Edit(controller, table, @"(0008,0008)[1]", @"SECONDARY");
        Delete(controller, table, @"(0008,0008)[0]");
    } else {
        Edit(controller, table, @"(0010,0010)", @"Müller^José");
        Edit(controller, table, @"(0008,1140)[0].(0008,1155)", @"1.2.826.0.1.3680043.2.1125.828.10");
        Delete(controller, table, @"(0008,1030)");
        Delete(controller, table, @"(0009,1001)");

        // The Add sheet, as its OK button (tag 1) sends it.
        [[controller valueForKey: @"addGroup"] setStringValue: @"0x0008"];
        [[controller valueForKey: @"addElement"] setStringValue: @"0x103e"];
        [[controller valueForKey: @"addValue"] setStringValue: @"Added by the harness"];
        NSButton *ok = [[[NSButton alloc] init] autorelease];
        ok.tag = 1;
        [controller executeAdd: ok];
        printf("added (0008,103E)\n");
    }

    if (![[controller valueForKey: @"modificationsToApply"] boolValue]) fail("no modification to apply");
    [controller applyModifications: nil];
    if ([[controller valueForKey: @"modificationsToApply"] boolValue]) fail("modifications left after applying");
    if (partial) {
        NSString *message = HarnessLastCritical();
        if (![message containsString:@"Saved 1 edits in 1 files"] ||
            ![message containsString:@"(0009,10ff)"] ||
            [message containsString:@"Their original values are unchanged"])
            fail("partial result does not identify saved edits and the refused path");
        printf("partial result verified\n");
    }
    printf("applied\n");
    [[controller window] close];
    Spin();
    return 0;
} }
'''


def run(command, **kwargs):
    result = subprocess.run(command, capture_output=True, text=True, **kwargs)
    if result.returncode:
        print('FAIL: %s\n%s%s' % (' '.join(map(str, command[:3])), result.stdout[-4000:], result.stderr[-4000:]))
        sys.exit(1)
    return result


with tempfile.TemporaryDirectory(prefix='horos-xml-editor-') as tmp:
    tmp = Path(tmp)
    products = Path(args.products).resolve()
    flags = dcmtk_flags('dcmjpeg', 'horosdcmjpls', 'dcmimage', 'dcmimgle', 'ijg8', 'ijg12', 'ijg16', 'dcmnet')
    includes, archives = flags[:2], flags[2:]
    openjpeg = BUILD / 'OpenJPEG.build/Install'
    gdcm_archives = [] if args.current_only else [str(gdcm / 'lib' / name) for name in (
        'libgdcmMSFF.a', 'libgdcmIOD.a', 'libgdcmDSED.a', 'libgdcmDICT.a', 'libgdcmCommon.a', 'libgdcmMEXD.a',
        'libgdcmjpeg8.a', 'libgdcmjpeg12.a', 'libgdcmjpeg16.a', 'libgdcmcharls.a',
        'libgdcmuuid.a', 'libsocketxx.a')]
    # Expat and zlib are the system's, as the application links them.
    if gdcm_archives: gdcm_archives += ['-lexpat', '-lz']
    host = tmp / 'host'
    host.mkdir()
    # The dataset model and the host services it finds by name (the DCMTK
    # adapters and the Swift HorosDICOMWriter), as the reader tests compile
    # them; the driver and the former sources name it as DCM.framework did.
    host_objects = horos_reader.host_objects(products, host)
    former_names = horos_reader.former_names(host / 'former-names')
    common_cxx = ['xcrun', 'clang++', '-std=c++17', '-fno-objc-arc', '-w', '-g',
                  '-I', str(former_names), '-I', str(openjpeg / 'include'),
                  '-I', str(ADAPTERS), *includes]
    cli = host / 'IsiXDCMTKModifyCLI.o'
    run([*common_cxx, '-fmodules', '-fcxx-modules', '-x', 'objective-c++', '-c', str(ADAPTERS / 'IsiXDCMTKModifyCLI.mm'),
         '-o', str(cli)])
    host_objects.append(str(cli))
    exception = host / 'exception.o'
    run(['xcrun', 'clang', '-fobjc-arc', '-c', str(SOURCES / 'HorosObjCException.m'), '-I', str(SOURCES),
         '-o', str(exception)])
    host_objects.append(str(exception))

    # The Swift classes both builds use: the tag path the writer parses, and
    # the helpers of XMLController.
    helpers = [SOURCES / 'DICOMTagPath.swift', SOURCES / 'HorosArchitectureAudit.swift',
               SOURCES / 'MutableArrayCategory.swift', SOURCES / 'DICOMKeyword.swift',
               SOURCES / 'DICOMKeyword+Dictionary.swift']

    nib = tmp / 'XMLViewer.nib'
    run(['xcrun', 'ibtool', '--compile', str(nib), str(ROOT / 'Horos/Resources/en.lproj/XMLViewer.xib')])

    def build(side):
        work = tmp / side
        work.mkdir()
        (work / 'stubs.h').write_text(STUBS_H)
        (work / 'stubs.m').write_text(STUBS_M)
        (work / 'FVTiff.h').write_text(FVTIFF_H)
        (work / 'ToolbarPolicy.swift').write_text(TOOLBAR_SWIFT)
        (work / 'EditedFiles.swift').write_text(EDITED_FILES_SWIFT + tag_workers())
        (work / 'main.mm').write_text(DRIVER)
        for name in STUB_NAMES:
            (work / name).write_text('#import "stubs.h"\n')
        category = 'Horos/Sources/XMLControllerDCMTKCategory.mm'
        if side == 'former':
            (work / 'XMLController.h').write_bytes(former('Horos/Sources/XMLController.h'))
            (work / 'XMLController.m').write_bytes(former('Horos/Sources/XMLController.m'))
            # This comparison exercises the NSArray editor; its unused CLI
            # method uses the current adapter instead of rebuilding retired sources.
            (work / 'XMLControllerDCMTKCategory.mm').write_bytes(former(category).replace(b'#include \"mdfconen.h\"', b'#import \"Adapters/DCMTK/IsiXDCMTKModifyCLI.h\"'))
            legacy = (work / 'XMLControllerDCMTKCategory.mm').read_bytes()
            begin = legacy.index(b'+ (int) modifyDicom:(NSArray*) params encoding:')
            end = legacy.index(b'-(int) getGroupAndElementForName:', begin)
            legacy = legacy[:begin] + b'+ (int) modifyDicom:(NSArray*) params encoding:(NSStringEncoding)encoding { return HorosModifyDICOMCLI(params, encoding); }\n\n' + legacy[end:]
            # And names resolve through the current resolver (DICOMKeyword+Dictionary.swift),
            # the C function it replaced having left with its source.
            legacy = legacy.replace(b'#import "DICOMDataDictionary.h"', b'#import "Horos-Swift.h"')
            legacy = legacy.replace(b'HorosResolveDicomKeyword( name, &group, &element)',
                                    b'[HorosDICOMKeyword resolveKeyword: name group: &group element: &element]')
            (work / 'XMLControllerDCMTKCategory.mm').write_bytes(legacy)
            (work / 'XMLControllerDCMTKCategory.h').write_bytes(former('Horos/Sources/XMLControllerDCMTKCategory.h'))
            swift = [*helpers, work / 'ToolbarPolicy.swift']
            (work / 'bridge.h').write_text('#define HOROS_BRIDGING_HEADER 1\n#import <Foundation/Foundation.h>\n'
                                           '#import "IsiXDCMTKDictionary.h"\n')
        else:
            # The editing is Swift (XMLController+DICOMEditing.swift) over the
            # DCMTK adapter's tag editor and dictionary; the driver's import of
            # the former category header reads the generated interface.
            shutil.copy(SOURCES / 'XMLController.h', work / 'XMLController.h')
            (work / 'XMLControllerDCMTKCategory.h').write_text('#import "XMLController.h"\n')
            # The editor reads its preferences through the process graph.
            # The guards the editor puts around what may raise: HorosObjCException.caught.
            swift = [SOURCES / 'XMLController.swift', SOURCES / 'XMLController+DICOMEditing.swift', SOURCES / 'ExportedTextFile.swift', SOURCES / 'FileRevision.swift',
                     SOURCES / 'MainActorCallbacks.swift', SOURCES / 'XMLEditingToolbarItem.swift', *helpers,
                     SOURCES / 'HorosObjCException+Guards.swift', work / 'ToolbarPolicy.swift', process_graph_stand_in.source(work),
                     # The window loads its nib through these.
                     SOURCES / 'WindowNibCatalog.swift', SOURCES.parents[1] / 'Preference Panes/PaneCatalogTranslation.swift']
            if 'removeReplacedRows(' in (SOURCES / 'XMLController.swift').read_text(encoding='utf-8'):
                swift.append(work / 'EditedFiles.swift')
            (work / 'bridge.h').write_text('#define HOROS_BRIDGING_HEADER 1\n#import "stubs.h"\n'
                                           '#import "HorosObjCException.h"\n#import "HorosBoundedTask.h"\n'
                                           '#import "HorosAlertPanel.h"\n#import "DCMObject.h"\n'
                                           '#import "DCMAttribute.h"\n#import "DCMAttributeTag.h"\n'
                                           '#import "Adapters/DCMTK/IsiXDCMTKTagEditor.h"\n'
                                           '#import "Adapters/DCMTK/IsiXDCMTKDictionary.h"\n'
                                           '#import "Adapters/DCMTK/IsiXDCMTKModifyCLI.h"\n'
                                           '#import "XMLController.h"\n')
        # The DICOM value types: the IsiXDICOMFile module host_objects built.
        search = ['-I', str(work), '-I', str(SOURCES), '-I', str(ADAPTERS), '-I', str(former_names),
                  '-I', str(host / 'modules')]
        objects = [*host_objects]
        run(['xcrun', 'swiftc', '-parse-as-library', '-wmo', '-module-name', 'Horos', '-Onone', '-g',
             '-import-objc-header', str(work / 'bridge.h'), *[x for s in search for x in ('-Xcc', s)],
             '-I', str(host / 'modules'),
             '-emit-objc-header', '-emit-objc-header-path', str(work / 'Horos-Swift.h'),
             '-c', *map(str, swift), '-o', str(work / 'swift.o')])
        objects.append(str(work / 'swift.o'))
        panels = ['-DNSRunAlertPanel=HarnessRunAlertPanel', '-DNSRunInformationalAlertPanel=HarnessRunInformationalAlertPanel',
                  '-DNSRunCriticalAlertPanel=HarnessRunCriticalAlertPanel']
        objc = ['xcrun', 'clang', '-fno-objc-arc', '-w', '-g', *search]
        units = [('stubs.m', 'objective-c', []), ('main.mm', 'objective-c++', ['-std=c++17', *includes])]
        if side == 'former':
            units += [('XMLControllerDCMTKCategory.mm', 'objective-c++', ['-std=c++17', '-I', str(gdcm / 'include'), *includes]),
                      ('XMLController.m', 'objective-c', panels)]
        else:
            adapters = SOURCES / 'Adapters/DCMTK'
            # The dictionary and error adapters come with the host objects.
            units += [(adapters / name, 'objective-c++', ['-std=c++17', '-fobjc-arc', '-I', str(adapters), *includes])
                      for name in ('IsiXDCMTKTagEditor.mm',)]
        for name, language, extra in units:
            obj = work / (Path(name).stem + '.o')
            run([*objc, *extra, '-x', language, '-c', str(work / name), '-o', str(obj)])
            objects.append(str(obj))
        binary = tmp / 'bin' / ('horos-xml-editor-harness-' + side)
        binary.parent.mkdir(exist_ok=True)
        # The editor reads its preferences through IsiXPreferences, which the host objects do not link.
        preferences = [str(host / 'modules' / f'lib{name}.a') for name in ('IsiXPreferences', 'IsiXLogging')
                       if (host / 'modules' / f'lib{name}.a').exists()]
        run(['xcrun', 'swiftc', '-o', str(binary), *objects, *preferences,
             '-framework', 'Cocoa', '-framework', 'CoreData', '-framework', 'IOKit', '-framework', 'Accelerate',
             str(openjpeg / 'lib/libopenjp2.a'), *archives, *(gdcm_archives if side == 'former' else []), '-lc++'])
        if nib.is_dir():
            shutil.copytree(nib, binary.parent / 'XMLViewer.nib', dirs_exist_ok=True)
        else:
            shutil.copy(nib, binary.parent / 'XMLViewer.nib')
        return binary

    binaries = {side: build(side) for side in (('swift',) if args.current_only else ('former', 'swift'))}
    dictionary = BUILD.parent.parent.parent / 'Products' / BUILD.name / 'DCMTK/dicom.dic'
    if dictionary.is_file():
        shutil.copy(dictionary, tmp / 'bin' / 'dicom.dic')
    fixture = tmp / 'fixture.dcm'
    run([str(binaries['swift']), str(fixture), '', 'make'])
    original = fixture.read_bytes()

    def dump(path):
        return dict(line.split('=', 1) for line in run([str(binaries['swift']), str(fixture), str(path), 'dump'],
                                                       cwd=str(tmp / 'bin')).stdout.splitlines() if '=' in line)

    def check_neighbors(label, payload, folder, mode):
        target = tmp / (label + '.dcm')
        target.write_bytes(payload)
        neighbor = target.with_suffix('.dcm.bak')
        if folder:
            neighbor.mkdir()
            neighbor /= 'keep'
        neighbor.write_bytes(b'unrelated data')
        result = run([str(binaries['swift']), str(fixture), str(target), *mode], cwd=str(tmp / 'bin'))
        if not neighbor.is_file() or neighbor.read_bytes() != b'unrelated data':
            sys.exit('FAIL: %s damaged its neighbor' % label)
        return target, result

    for worker in ('worker-image', 'worker-series', 'worker-study'):
        for folder in (False, True):
            label = worker + ('-folder' if folder else '-file')
            target, _ = check_neighbors(label, original, folder, [worker])
            if dump(target).get('PatientsName') != 'WORKER^EDIT':
                sys.exit('FAIL: %s did not persist the requested name' % label)
            target, _ = check_neighbors(label + '-invalid', b'invalid DICOM', folder, [worker])
            if target.read_bytes() != b'invalid DICOM':
                sys.exit('FAIL: %s changed the unreadable input' % label)
    print('Entity writers preserved adjacent files and directories on successful and failed edits')

    # A name typed in the Content column is written as typed, in the character
    # set of the file, or refused with the reason: it never becomes question
    # marks. A file without a character set, all of ASCII, declares UTF-8 for it.
    declaration = b'\x08\x00\x05\x00CS\x0a\x00ISO_IR 100'
    if original.count(declaration) != 1:
        sys.exit('FAIL: the fixture does not declare ISO_IR 100 once')
    undeclared = original.replace(declaration, b'')
    typed, charset_failures = 'Иванов^Иван', []
    for label, source, name, expected, encoded in (
            ('refused', original, typed, ('HARNESS^828', 'ISO_IR 100'), b'HARNESS^828'),
            ('latin', original, 'José', ('José', 'ISO_IR 100'), 'José'.encode('latin-1')),
            ('declared', undeclared, typed, (typed, 'ISO_IR 192'), typed.encode('utf-8'))):
        target = tmp / ('name-%s.dcm' % label)
        target.write_bytes(source)
        said = run([str(binaries['swift']), str(fixture), str(target), 'name', name], cwd=str(tmp / 'bin')).stdout
        read = dump(target)
        if (read.get('PatientsName'), read.get('SpecificCharacterSet')) != expected or encoded not in target.read_bytes():
            charset_failures.append('%s: %r reads %r in %r, expected %r' % (label, name, read.get('PatientsName'), read.get('SpecificCharacterSet'), expected))
        if ('not representable in effective character set ISO_IR 100' in said) != (label == 'refused'):
            charset_failures.append('%s: the reason of a refusal is %s' % (label, 'missing' if label == 'refused' else 'given for an edit that fits'))
        if label == 'refused' and target.read_bytes() != source:
            charset_failures.append('refused: the file was written')
    print('names in the character set of the file: %s' % (charset_failures or 'refused, Latin-1 and declared UTF-8'))

    # Of the numbers and dates typed, only those in the DICOM format are written.
    target = tmp / 'formats.dcm'
    target.write_bytes(original)
    run([str(binaries['swift']), str(fixture), str(target), 'formats'], cwd=str(tmp / 'bin'))
    formats = {key: dump(target).get(key) for key in ('PixelSpacing', 'PatientsWeight', 'PatientsBirthDate')}
    print('numbers and dates written: %s' % formats)

    written = {}
    runs = (('former', 'former', []), ('former again', 'former', []), ('swift', 'swift', []),
            ('former values', 'former', ['values']), ('swift values', 'swift', ['values']),
            ('swift empty', 'swift', ['empty']), ('swift partial', 'swift', ['partial']))
    if args.current_only:
        runs = tuple(run for run in runs if run[1] == 'swift')
    shown = None
    for label, side, mode in runs:
        if side == 'swift':
            copy, result = check_neighbors(label.replace(' ', '-'), original, mode in (['values'], ['partial']), mode)
        else:
            copy = tmp / ('%s.dcm' % label.replace(' ', '-'))
            shutil.copy(fixture, copy)
            result = run([str(binaries[side]), str(fixture), str(copy), *mode], cwd=str(tmp / 'bin'))
        print('%s: %s' % (label, ', '.join(line for line in result.stdout.splitlines() if not line.startswith('alert'))))
        if label == 'swift empty':
            shown = next((line.split('=', 1)[1] for line in result.stdout.splitlines() if line.startswith('shown=')), None)
        written[label] = copy.read_bytes()
    for side in binaries:
        subprocess.run(['defaults', 'delete', 'horos-xml-editor-harness-' + side], capture_output=True)
    read_back = dump(tmp / 'swift.dcm')
    print('written: %s' % ', '.join('%s=%s' % item for item in read_back.items()))
    values_read_back = dump(tmp / 'swift-values.dcm')
    print('values written: %s' % ', '.join('%s=%s' % item for item in values_read_back.items()))
    if not args.current_only:
        print('the former code wrote ImageType=%s for the same two value edits' % dump(tmp / 'former-values.dcm').get('ImageType'))
    empty_read_back = dump(tmp / 'swift-empty.dcm')
    print('empty first value written: %s' % ', '.join('%s=%s' % item for item in empty_read_back.items()))

    if args.keep:
        Path(args.keep).mkdir(parents=True, exist_ok=True)
        for name in ('fixture.dcm', *(label.replace(' ', '-') + '.dcm' for label in written)):
            shutil.copy(tmp / name, Path(args.keep) / name)
    failures = charset_failures
    if formats != {'PixelSpacing': '0.625\\0.5', 'PatientsWeight': '72.5', 'PatientsBirthDate': '(null)'}:
        failures.append('the numbers and dates typed are written as %r' % formats)
    if not args.current_only and written['former'] == original:
        failures.append('the former code did not change the file')
    if not args.current_only and written['former'] != written['former again']:
        failures.append('the former code writes different bytes on two runs: the comparison cannot hold')
    # Each edit reached the file, and the untouched multi-valued element kept its values.
    if dump(fixture).get('OtherPatientIDs') != '\\B\\C':
        failures.append('the fixture has OtherPatientIDs=%r, not \\B\\C: the empty first value cannot be tested'
                        % dump(fixture).get('OtherPatientIDs'))
    expected = {'PatientsName': 'M\u00fcller^Jos\u00e9', 'ImageType': 'ORIGINAL\\PRIMARY\\AXIAL',
                'OtherPatientIDs': '\\B\\C',
                'ReferencedSOPInstanceUID': '1.2.826.0.1.3680043.2.1125.828.10',
                'StudyDescription': '(null)', 'SeriesDescription': 'Added by the harness', 'Private': '(null)'}
    for key, value in expected.items():
        if read_back.get(key) != value:
            failures.append('%s reads %r after the edit, expected %r' % (key, read_back.get(key), value))
    # Value [1] replaced and value [0] deleted: the element is written whole,
    # with the value that was neither, and nothing else changed.
    expected_values = {'PatientsName': 'HARNESS^828', 'ImageType': 'SECONDARY\\AXIAL', 'OtherPatientIDs': '\\B\\C',
                       'ReferencedSOPInstanceUID': '1.2.826.0.1.3680043.2.1125.828.9',
                       'StudyDescription': 'Study to delete', 'SeriesDescription': '(null)', 'Private': 'private value'}
    for key, value in expected_values.items():
        if values_read_back.get(key) != value:
            failures.append('%s reads %r after editing ImageType[1] and deleting ImageType[0], expected %r'
                            % (key, values_read_back.get(key), value))
    # An empty first value is shown and kept: value [2] replaced and value [1]
    # deleted leave the empty one and D.
    if shown != '\\B\\C':
        failures.append('the row of OtherPatientIDs shows %r, expected %r: the empty first value is lost' % (shown, '\\B\\C'))
    expected_empty = {'PatientsName': 'HARNESS^828', 'ImageType': 'ORIGINAL\\PRIMARY\\AXIAL', 'OtherPatientIDs': '\\D',
                      'StudyDescription': 'Study to delete', 'Private': 'private value'}
    for key, value in expected_empty.items():
        if empty_read_back.get(key) != value:
            failures.append('%s reads %r after editing OtherPatientIDs[2] and deleting OtherPatientIDs[1], expected %r'
                            % (key, empty_read_back.get(key), value))
    partial_read_back = dump(tmp / 'swift-partial.dcm')
    if partial_read_back.get('PatientsName') != 'ACCEPTED^EDIT' or partial_read_back.get('Private') != 'private value':
        failures.append('partial edit lost the accepted name or changed the existing private field')
    if not args.current_only:
        print('historical byte comparison: %s (informational)' % ('identical' if written['swift'] == written['former'] else 'different serializers'))
    for failure in failures:
        print('FAIL:', failure)
    if failures:
        sys.exit(1)
    print('PASS: current XMLController writes the requested fields, preserves multi-valued elements including an empty first value,'
          ' and reports saved edits and refused paths for a partial request')
