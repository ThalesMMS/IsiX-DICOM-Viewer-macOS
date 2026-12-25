#!/usr/bin/env python3
"""Execute the ROI persistence controller methods with in-memory viewer/database dependencies.

The registration, aliasing, undo/redo, reslice snapshot, load, and save/merge
implementations are extracted verbatim from their sources and compiled.
ROI, database, and SR doubles provide storage without loading AppKit, DCMTK, a
private database, or patient data. The SR double writes real NSArchiver bytes
and only indexes their paths when addFilesAtPaths is called, as the host does.
Pixel resampling, DICOM SR encoding, and native event delivery remain app checks.

-deleteROI:, -loadROI:, -saveROI: and +areROIsArraysIdentical:with: are Swift
façades in ViewerController+ROI.swift of ViewerROIArchives, which reads and
writes the ROIs through the ROIStoring port (IsiXContracts), and of
ViewerROIEdits. ViewerUnsavedROIs, which asks about the ROIs that could not be
written, runs with an alert that answers by itself. The save of a viewer that
goes on showing its series (ViewerROIArchives.saveWhileShown) runs too: it
announces nothing, waits for a drag, and leaves the viewer comparing with what
it stored, so that a ROI saved by it and deleted since does not come back. The façades, those two types and the slice lists
(ViewerROISlices, ViewerController+ROIState.swift) are taken from there as they
stand, and compiled with swiftc as an extension of the Objective-C double of
ViewerController, together with the port, its app adapter
ViewerROIArchiveStore.swift, HistoricalArchive.swift and the real
HorosObjCException; the ROIs of an image that is not DICOM (the double names
their file, test-non-dicom-image-rois.py has the rule) come back from their file,
which is never indexed; the viewer's graph, the preferences and the ingest are
doubles that keep the names the code reads. The volume-length helpers, the archive reader
(+volumeLengthArchiveROIsAtPath:) and the undo and redo are Swift too
(ViewerController+VolumeLength.swift and +UndoQueue.swift), compiled the same
way; in a ViewerController.m that still has them (with
HorosVolumeLengthReadArchive and +horos_volumeLengthReadArchive:) they are
compiled with clang. The reslice snapshot is the Swift -volumeLengthSnapshots(copyingMeasures:)
of ViewerController+Reslice.swift, run under the selector the probe had, or the
block of -processReslice:: in a ViewerController.m that still has it. The double reaches its
instance variables through accessors spelled as in
ViewerController+SwiftIvars.h, and the doubles of ROI, DicomImage, DicomStudy,
DicomDatabase, SRAnnotation and the restricted unarchiver keep the
declarations Swift reads in the app's headers.
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys
sys.path.insert(0, str(__import__('pathlib').Path(__file__).resolve().parent))
import objc_exception_guards
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
import sources
import harness_defaults  # the harness's preferences stay in its own process

root = Path(__file__).resolve().parents[1]
source = (((root / 'Horos/Sources/ViewerController.m').read_text(encoding='latin1')) if (root / 'Horos/Sources/ViewerController.m').exists() else '')
swift = sources.source_text('ViewerController+ROI')
if shutil.which('xcrun') is None:
    print('needs xcrun and the macOS Foundation framework', file=sys.stderr)
    raise SystemExit(2)


def body(signature):
    """Read a definition, not its declaration, preserving its complete body."""
    match = re.search(re.escape(signature) + r'\s*\n\{', source)
    assert match, f'missing implementation: {signature}'
    start = match.start()
    brace = source.index('{', match.start())
    depth = 0
    # These methods have no braces inside string literals; comments and literal
    # dictionaries are balanced. Keep extraction strict if the source changes.
    for end in range(brace, len(source)):
        depth += (source[end] == '{') - (source[end] == '}')
        if depth == 0:
            return source[start:end + 1]
    raise AssertionError(f'unterminated implementation: {signature}')


def swift_method(selector, following):
    """The Swift method from @objc(selector) up to the next method's @objc(following)."""
    marker = '    @objc(' + selector + ')\n'
    assert marker in swift, f'missing implementation: {marker.strip()}'
    start = swift.index(marker)
    return swift[start:swift.index('    @objc(' + following + ')\n', start)]


def swift_between(start, end, text=None):
    """The Swift of `text` (ViewerController+ROI.swift) from `start` up to `end`."""
    text = swift if text is None else text
    assert start in text and end in text, f'missing {start!r} or {end!r}'
    first = text.index(start)
    return text[first:text.index(end, first)]


def swift_static(name, text=None):
    """A static function of an enum, up to its closing brace at four spaces."""
    text = swift if text is None else text
    match = re.search(r'\n(    (?:@discardableResult\n    )?static func ' + name + r'\b.*?\n    }\n)', text, re.S)
    assert match, f'missing static func {name}'
    return match.group(1)


# The volume length helpers and the undo: Objective-C of ViewerController.m,
# or Swift once they moved.
objc_lengths = re.search(re.escape('- (NSMutableDictionary *)volumeLengthStateForMovieIndex:(long)movieIndex create:(BOOL)create') + r'\s*\n\{', source) is not None
signatures = [
    '- (NSMutableDictionary *)volumeLengthStateForMovieIndex:(long)movieIndex create:(BOOL)create',
    '- (NSArray<HorosVolumeLengthROI *> *)volumeLengthROIsForMovieIndex:(long)movieIndex',
    '- (void)registerVolumeLengthROI:(HorosVolumeLengthROI *)roi movieIndex:(long)movieIndex anchor:(DicomImage *)anchor',
    '- (void)attachVolumeLengthROI:(HorosVolumeLengthROI *)roi movieIndex:(long)movieIndex',
    '- (void)addVolumeLengthROI:(HorosVolumeLengthROI *)roi',
    '- (void)addVolumeLengthROI:(HorosVolumeLengthROI *)roi movieIndex:(long)movieIndex',
    '- (void)restoreVolumeLengthSnapshot:(NSDictionary *)snapshot movieIndex:(long)movieIndex',
    '- (void)saveVolumeLengthROIs:(long)movieIndex writtenPaths:(NSMutableArray *)paths anchorPaths:(NSDictionary *)anchorPaths',
    '- (id) prepareObjectForUndo:(NSString*) string',
    '- (void) executeUndo:(NSMutableArray*) u',
    '- (IBAction) undo:(id) sender',
    '- (IBAction) redo:(id) sender',
    '+ (NSArray *)horos_volumeLengthReadArchive:(NSString *)path',
]
methods = '\n\n'.join(body(signature) for signature in signatures) if objc_lengths else ''
if not objc_lengths:
    # The Swift ones are declared for the driver only (Swift compiles their
    # own definitions); the archive reader is the Swift class method.
    signatures[-1] = '+ (NSArray *)volumeLengthArchiveROIsAtPath:(NSString *)path'
    lengths = sources.source_text('ViewerController+VolumeLength')
    undo = sources.source_text('ViewerController+UndoQueue')
    support = sources.source_text('ViewerController+ImagePipelineSupport')
    swift_lengths = lengths[lengths.index('public extension ViewerController {\n') + len('public extension ViewerController {\n'):lengths.rindex('\n}\n') + 1]
    # The double has no superclass that declares the undo.
    swift_undo = undo[undo.index('public extension ViewerController {\n') + len('public extension ViewerController {\n'):undo.rindex('\n}\n') + 1].replace(
        '@IBAction override func', '@IBAction func').replace('override func add(toUndoQueue', 'func add(toUndoQueue')
    # The undo façades go through ViewerUndoQueue (ViewerUndoQueue.swift),
    # compiled without the modules it imports: the size rule is compiled
    # beside it and the keys of the preferences are doubles.
    queue = sources.source_text('ViewerUndoQueue').replace('import IsiXPreferences\n', '').replace('import IsiXROI\n', '')
    # The volume lengths are ViewerVolumeLengths' (ViewerVolumeLengths.swift), whose
    # states are associated with the viewer under an IdentityToken and which
    # announces a Length with postViewerNotification.
    volume_lengths = sources.source_text('ViewerVolumeLengths')
    identity = sources.source_text('IdentityToken')
    retrieve = sources.source_text('ViewerController+RetrieveAndView')
    swift_globals = (identity[identity.index('struct IdentityToken'):]
                     + re.search(r'\nfunc postViewerNotification\(.*?\n}\n', retrieve, re.S).group(0)
                     + volume_lengths[volume_lengths.index('/// The key of the volume length states'):]
                     # viewerRaiseNilInsertion (which the snapshot raises through) and viewerArrayAdd.
                     + undo[undo.index('func viewerRaiseNilInsertion(') if 'func viewerRaiseNilInsertion(' in undo else undo.index('func viewerArrayAdd('):
                            undo.index('public extension ViewerController {')]
                     + (lambda found: found.group(0) if found else objc_exception_guards.source(log=False))(re.search(r'\n/// Runs `body` as an @try block.*?\nfunc viewerObjCTry.*?\n}\n', support, re.S))
                     + queue[queue.index('/// A state of the ROIs of a viewer'):])
# The Swift methods (each up to the @objc( line of the method after it).
swift_methods = [
    ('deleteROI:', 'deleteSeriesROIwithName:'),
    ('loadROI:', 'areROIsArraysIdentical:with:'),
    ('saveROI:', 'containsROI:'),
]
# The storage types of the viewer: the snapshot of a save and ViewerROIArchives,
# the removal of ViewerROIEdits that -deleteROI: uses, and the slice lists.
state = sources.source_text('ViewerController+ROIState')
storage = (swift_between('@MainActor final class ViewerROISaveSnapshot', '// MARK: - Creation')
           + '@MainActor enum ViewerROIEdits {\n' + swift_static('post') + swift_static('remove') + swift_static('startWithoutROIs') + '}\n\n'
           + state[state.index('/// The ROI lists of one time point of a viewer'):])
# The question about ROIs that could not be saved: what it does with the answer
# is the app's, the alert that gives it a double.
job, unsaved = sources.source_text('ROISaveJob').replace('import IsiXContracts\n', '').split('// MARK: - ROIs that could not be saved\n')
unsaved = unsaved[:unsaved.index('// MARK: - Alert')]
main_loop = re.search(r'\nfunc onMainRunLoop\(.*?\n}\n', sources.source_text('MainActorCallbacks'), re.S).group(0)
# The ROI archive store of the app, without the module it imports: the port is
# compiled beside it.
store = (root / 'Horos/Sources/ViewerROIArchiveStore.swift').read_text().replace('import IsiXContracts\n', '')
extension = (('import Foundation\n\n' if objc_lengths else 'import AppKit\n\n')
             + '// NSManagedObject is the double of the Objective-C side (see Harness.h).\n'
             'typealias NSManagedObject = ProbeManagedObject\n\n'
             + ('' if objc_lengths else swift_globals)
             + storage + '\n' + unsaved + main_loop
             + '@MainActor extension ViewerController {\n' + ''.join(swift_method(*pair) for pair in swift_methods)
             + ('' if objc_lengths else swift_undo)
             # The volume length façades call ViewerVolumeLengths, on the main actor.
             + ('' if objc_lengths else swift_lengths + '__SWIFT_SNAPSHOT__')
             + '}\n\nextension ViewerController {\n' + swift_method('areROIsArraysIdentical:with:', 'flipROIHorizontally:')
             + ('__SWIFT_SNAPSHOT__' if objc_lengths else '') + '}\n')
# Here, where the ROIs are doubles, the restricted unarchiver is the NSUnarchiver
# it wraps, answering nil where it refuses, with the Swift signatures of
# RestrictedUnarchiver.swift.
DOUBLES = r'''
// What the storage reads of the viewer's graph: the preferences, through the
// key of ROINameCatalog, and the process graph that makes the archive store.
struct TestPreferenceKey { let name: String }
struct TestIntegerPreferenceKey { let name: String }
enum ROINameCatalog { static let savesROIs = TestPreferenceKey(name: "SAVEROIS") }
// The keys of the undo queue's size rule, which ViewerUndoQueue reads.
enum ReconstructionPreferences {
    static let undoQueueSize = TestIntegerPreferenceKey(name: "UndoQueueSize")
    static let doesNotUseUndoQueueForROIs = TestPreferenceKey(name: "DontUseUndoQueueForROIs")
}
protocol PreferenceStore {
    subscript(key: TestPreferenceKey) -> Bool { get }
    subscript(key: TestIntegerPreferenceKey) -> Int { get }
}
struct TestPreferences: PreferenceStore {
    subscript(key: TestPreferenceKey) -> Bool { UserDefaults.standard.bool(forKey: key.name) }
    subscript(key: TestIntegerPreferenceKey) -> Int { UserDefaults.standard.integer(forKey: key.name) }
}
final class TestProcessGraph {
    @MainActor func roiArchives(of images: [DicomImage], in database: DicomDatabase) -> ViewerROIArchiveStore {
        ViewerROIArchiveStore(images: images, database: database, ingest: DatabaseIngest.process)
    }
}
final class TestSessionGraph {
    let preferences = TestPreferences()
    let processGraph = TestProcessGraph()
}
@MainActor let testSessionGraph = TestSessionGraph()
extension ViewerController {
    @MainActor var sessionGraph: TestSessionGraph { testSessionGraph }
}

/// No slice here was corrected for a gantry tilt: test-dicom-tag-sorting.py
/// has the ROIs of one that was.
@MainActor enum GantryTiltROIs {
    static func read(_ rois: [ROI], on pix: DCMPix?) {}
    static func inFilePixels<Result>(_ rois: [ROI], of pix: DCMPix?, _ body: () -> Result) -> Result { body() }
}

// The alert about ROIs that could not be saved: it notes what it is asked and
// answers the next of `answers`, after what the test does before the answer.
@MainActor struct ViewerUnsavedROIsAlert {
    static var asked: [String] = [], answers: [ViewerUnsavedROIs.Answer] = [], beforeAnswer: (() -> Void)?
    let failures: ViewerUnsavedROIs.Failures, viewers: [ViewerController]
    func run() -> ViewerUnsavedROIs.Answer {
        let reasons = Set(failures.values.map { failure in
            switch failure {
            case .studyWithoutUID: "no study UID"
            case .unreadableArchive: "unreadable"
            case .folderNotWritable: "folder"
            case .volumeFull: "full"
            case .notWritten: "not written"
            }
        }).sorted().joined(separator: ",")
        Self.asked.append("\(failures.count) \(reasons) \(viewers.count)")
        Self.beforeAnswer?()
        return Self.answers.isEmpty ? .discard : Self.answers.removeFirst()
    }
}
/// What the driver asks of ViewerROIEdits, as a viewer made from another does.
@objc(ProbeDerivedViewer) final class ProbeDerivedViewer: NSObject {
    @MainActor @objc static func startWithoutROIs(_ viewer: ViewerController) { ViewerROIEdits.startWithoutROIs(viewer, sender: nil) }
}
/// Where the store writes the ROIs of an image whose ones are in the former ROIs folder.
@objc(ProbeDestination) final class ProbeDestination: NSObject {
    @MainActor @objc(replacesFormerFileOf:in:) static func replacesFormerFile(of image: DicomImage, in database: DicomDatabase) -> Bool {
        let store = ViewerROIArchiveStore(images: [image], database: database, ingest: DatabaseIngest.process)
        return store.destination(of: ViewerROIArchiveStore.reference(of: image))?.replacesFormerFile ?? false
    }
}
/// What the driver asks of ViewerUnsavedROIs, as a viewer that closes does.
@objc(ProbeUnsavedROIs) final class ProbeUnsavedROIs: NSObject {
    /// "try" and "discard", in the order they are given.
    @MainActor @objc static func answer(_ answers: [String], before: (() -> Void)?) {
        ViewerUnsavedROIsAlert.answers = answers.map { $0 == "try" ? .tryAgain : .discard }
        ViewerUnsavedROIsAlert.beforeAnswer = before
        ViewerUnsavedROIsAlert.asked = []
    }
    /// "<images> <reasons> <viewers that still show them>" of each question.
    @MainActor @objc static var asked: [String] { ViewerUnsavedROIsAlert.asked }
    @MainActor @objc static func close(_ viewer: ViewerController, before others: [ViewerController]?) {
        ViewerUnsavedROIs.save(closing: viewer, before: others)
    }
}

/// The automatic save of a viewer, as ViewerROIAutosave asks for it.
@objc(ProbeAutosave) final class ProbeAutosave: NSObject {
    @MainActor @objc static var isDragging = false
    /// The last file added to the database by each save that ended.
    @MainActor @objc static var files: [String] = []
    @MainActor @objc static func save(_ viewer: ViewerController) {
        ViewerROIArchives.saveWhileShown(viewer, movieIndex: 0, isBusy: { isDragging }) { path, _ in files.append(path) }
    }
}

/// The reports here are of the study of their image: test-merge-studies-report.py has those of a merged one.
enum StudyMergeContents { static func archiveFile(_ path: String?, ofStudyWithUID studyUID: String?) -> String? { path } }
/// No image here was calibrated after a measure between slices: test-roi-undo-calibration.py has those.
enum ViewerIntersliceMeasure { static func expire(_ roi: ROI) {} }
/// The study here finds the report by itself: test-selection-marked-images.py has the index.
struct StudyROIReports { mutating func reports(of image: DicomImage) -> [DicomImage]? { nil } }
/// None is linked: that test has those that are.
extension DicomStudy { func roiFile(toWriteOver path: String) throws -> String { path } }
enum IngestPreset { case generated, generatedQuiet }
struct DatabaseIngest {
    static let process = DatabaseIngest()
    @discardableResult
    func index(_ paths: [Any]?, preset: IngestPreset, in database: DicomDatabase) -> [Any]? {
        database.addFiles(atPaths: paths, postNotifications: preset == .generated, dicomOnly: true, rereadExistingItems: true, generatedByOsiriX: true)
        return nil
    }
}
import Foundation

@objc(HorosRestrictedUnarchiver)
final class RestrictedUnarchiver: NSObject {
    @objc(unarchiveROIsWithData:)
    static func unarchiveROIs(with data: Data?) -> NSArray? {
        guard let data, data.count != 0 else { return nil }
        var rois: Any?
        do { try HorosObjCException.perform { rois = NSUnarchiver.unarchiveObject(with: data) } } catch { return nil }
        return rois as? NSArray
    }

    @objc(unarchiveROIsWithFile:)
    static func unarchiveROIs(withFile path: String?) -> NSArray? {
        return unarchiveROIs(with: path.flatMap { FileManager.default.contents(atPath: $0) })
    }
}
'''
SNAPSHOT_MARK = '        NSMutableArray *volumeSnapshots = [NSMutableArray arrayWithCapacity:mx];'
objc_snapshot = SNAPSHOT_MARK in source
if objc_snapshot:
    snapshot_start = source.index(SNAPSHOT_MARK)
    snapshot_end = source.index('        ViewerController *reslicedViewer = self;', snapshot_start)
    snapshot = source[snapshot_start:snapshot_end]
    probe = '- (NSArray *)probeSnapshotsForNewViewer:(BOOL)newViewer {\n    int mx = (int)maxMovieIndex;\n' + snapshot + '    return volumeSnapshots;\n}\n'
    swift_snapshot = ''
else:
    # The Swift helper, under the probe's selector.
    reslice = sources.source_text('ViewerController+Reslice')
    start = reslice.index('    private func volumeLengthSnapshots(copyingMeasures copies: Bool)')
    swift_snapshot = reslice[start:reslice.index('\n    }\n', start) + len('\n    }\n')].replace(
        '    private func volumeLengthSnapshots(', '    @objc(probeSnapshotsForNewViewer:) func volumeLengthSnapshots(', 1)
    probe = ''
archive_reader = body('static NSArray *HorosVolumeLengthReadArchive(NSString *path)') if objc_lengths else '''
// The archive reader, now Swift, under the name the driver calls it by.
@interface ViewerController (SwiftArchive)
+ (NSArray *)volumeLengthArchiveROIsAtPath:(NSString *)path;
@end
static NSArray *HorosVolumeLengthReadArchive(NSString *path) { return [ViewerController volumeLengthArchiveROIsAtPath:path]; }
'''

# The doubles, as Swift and the Objective-C see them. What Swift reads is
# spelled as in ROI.h, DicomImage.swift, DicomStudy.swift, DicomDatabase.h,
# BrowserController.h, SRAnnotation.h, DCMView.h, N2Debug.h, Notifications.h,
# ViewerController.h and ViewerController+SwiftIvars.h.
HEADER = r'''
#pragma clang diagnostic ignored "-Wnullability-completeness"
#import <Foundation/Foundation.h>
#import "HorosObjCException.h"

#define MAX4D 500
extern NSString * const OsirixAddROINotification;
extern NSString * const OsirixRemoveROINotification;
extern NSString * const OsirixROIChangeNotification;
extern void _N2LogExceptionImpl(NSException* e, BOOL logStack, const char* pf);

@interface ProbeContext : NSObject
- (void)lock;
- (void)unlock;
@end

void N2ManagedObjectContextPerformAndWait(ProbeContext *context, void (NS_NOESCAPE ^block)(void));

@class DCMPix;
@interface ROI : NSObject <NSCopying, NSCoding>
@property(copy) NSUUID *persistentID;
@property BOOL isUnlistedCopy;
@property BOOL isPresentationAnnotation; // no presentation state is applied here
- (ROI *)undoCopy;
+ (void)releasingAnnounced:(void (NS_NOESCAPE ^)(void))body;
+ (void)decodingQuietly:(void (NS_NOESCAPE ^)(void))body;
@property(copy) NSString *name;
@property BOOL isAliased;
@property int originalIndexForAlias;
@property(assign) id curView;
@property(retain) DCMPix *pix;
@property(readonly) NSData *data;
@property(copy) NSString *label; // the lines measured at each drawing, which the archive has
// The archive without what showing the ROI writes in it: here, its label
// (test-roi-shown-is-not-edited.py has the real one).
- (nullable NSData *)editedContent;
@property double pixelSpacingX, pixelSpacingY;
// What the undo queue compares to tell an edit: here, what the double holds.
@property(readonly) NSInteger editSignature;
@end

@interface HorosVolumeLengthROI : ROI
@property(copy) NSDictionary *volumeLength;
@property(readonly) NSString *volumeIdentifier;
// The real one takes its positions back to the points clicked, once, with an
// image of the series it enters (ROIPatientPositionRevision, covered by
// IsiXROI's tests); the double records what it was asked, and takes back a
// measure marked as former.
- (void)bringPositionsUpToDateWith:(nullable DCMPix *)image;
@end

@class DicomStudy, DicomSeries, DicomImage;
@interface ProbeManagedObject : NSObject
@property(retain) ProbeContext *managedObjectContext;
@end
@interface DicomImage : ProbeManagedObject
@property(copy) NSString *objectID;
- (NSString *)sopInstanceUID;
- (void)setSopInstanceUID:(NSString *)uid;
@property(retain) NSNumber *frameID;
@property(retain) DicomSeries *series;
- (NSString *)SRPath;
@property(copy) NSString *formerPath; // the file of the former ROIs folder, which -SRPath answers
@property(copy) NSString *roiFileName, *roiFilePath; // of an image that is not DICOM; nil for the others
@end
@interface DicomSeries : NSObject
@property(retain) DicomStudy *study;
@property(retain) NSString *seriesDICOMUID;
@property(retain) NSSet *images;
@end
// DicomStudy is Swift in the app (DicomStudy.swift): its Swift names are
// spelled here, and the array it takes as NSArray is an id.
@interface DicomStudy : NSObject
@property(retain) NSMutableDictionary *paths;
@property(copy) NSString *studyInstanceUID;
- (NSString *)roiPathForImage:(DicomImage *)image NS_SWIFT_NAME(roiPath(forImage:));
- (NSString *)roiPathForImage:(DicomImage *)image inArray:(id)images NS_SWIFT_NAME(roiPath(forImage:inArray:));
- (DicomSeries *)roiSRSeries;
@end

@interface DCMPix : NSObject
@property BOOL generated;
@property double pixelSpacingX, pixelSpacingY;
@end

@interface DicomDatabase : NSObject
@property(copy) NSString *directory;
@property(retain) ProbeContext *managedObjectContext;
@property NSUInteger nextPath, writes, indexed, announced;
@property BOOL isUnmounted; // the volume of the data folder is gone
- (NSString *)dataDirPath;
+ (DicomDatabase *)databaseForContext:(ProbeContext *)context;
- (NSString *)uniquePathForNewDataFileWithExtension:(NSString *)extension;
- (void)addFilesAtPaths:(NSArray *)paths postNotifications:(BOOL)a dicomOnly:(BOOL)b rereadExistingItems:(BOOL)c generatedByOsiriX:(BOOL)d;
- (void)lock;
- (void)unlock;
@end
@interface BrowserController : NSObject
+ (BrowserController *)currentBrowser;
@property(retain, nonatomic) DicomDatabase *database;
@end

@interface SRAnnotation : NSObject
@property(retain) NSArray *rois;
@property(retain) DicomImage *image;
// NSData kept as an object, as the Swift of the app keeps it.
@property(retain) id horos_dataEncapsulated;
+ (NSData *)roiFromDICOM:(NSString *)path;
+ (NSString *)archiveROIsAsDICOM:(NSArray *)rois toPath:(NSString *)path forImage:(id)image;
- (id)initWithROIs:(NSArray *)rois path:(NSString *)path forImage:(DicomImage *)image NS_SWIFT_NAME(init(rois:path:forImage:));
- (void)setSeriesInstanceUID:(NSString *)uid;
- (BOOL)writeToFileAtPath:(NSString *)path;
@end

@interface ProbeView : NSObject {
@public
    NSInteger index;
}
@property NSInteger cancellations;
@property(readonly) NSInteger curImage;
@property BOOL needsDisplay;
- (void)setIndex:(NSInteger)index;
- (void)cancelLengthPlacement;
- (void)stopROIEditing;
- (void)stopROIEditingForce:(BOOL)force;
- (void)roiSet:(ROI *)roi;
@end

@interface ViewerController : NSObject {
@public
    NSMutableArray *roiList[MAX4D], *fileList[MAX4D], *pixList[MAX4D], *copyRoiList[MAX4D];
    NSInteger maxMovieIndex, curMovieIndex;
    ProbeView *imageView;
    NSMutableArray *undoQueue, *redoQueue;
}
#ifndef HARNESS_SWIFT
__METHOD_DECLARATIONS__
#endif
@property(retain, nullable) NSMutableArray* horos_undoQueue;
@property(retain, nullable) NSMutableArray* horos_redoQueue;
- (nullable NSMutableArray*)horos_fileListAt:(NSInteger)index;
- (nullable NSMutableArray<DCMPix *>*)horos_pixListAt:(NSInteger)index;
- (nullable NSMutableArray<NSMutableArray<ROI *> *>*)horos_roiListAt:(NSInteger)index;
- (nullable NSMutableArray<NSData *>*)horos_copyRoiListAt:(NSInteger)index;
@property(assign) short horos_curMovieIndex;
@property(readonly) short horos_maxMovieIndex;
@property(retain, nullable) ProbeView* horos_imageView;
- (void)roiDeleteAll:(nullable id)sender;
@end
'''

DECLARATIONS = r'''
#import "Harness.h"
#import <objc/runtime.h>
#include <stdio.h>
#include <stdlib.h>

#define CHECK(condition, message) do { if (!(condition)) { fprintf(stderr, "FAIL: %s (line %d)\n", message, __LINE__); exit(1); } } while(0)
static void N2LogException(NSException *e) { NSLog(@"Probe caught: %@", e.name); }
static void N2LogExceptionWithStackTrace(NSException *e) { N2LogException(e); }
void _N2LogExceptionImpl(NSException* e, BOOL logStack, const char* pf) { N2LogException(e); }
static void NSBeep(void) {}
NSString * const OsirixAddROINotification = @"add";
NSString * const OsirixRemoveROINotification = @"remove";
NSString * const OsirixROIChangeNotification = @"change";
static char HorosVolumeLengthStateKey;
static NSUInteger volumeCopyCount;
static NSUInteger upToDateCount; static id upToDateROI, upToDateImage;

// The Swift methods, as the Objective-C of the app sees them.
@interface ViewerController (ROI)
- (void) deleteROI: (ROI*) roi;
- (void) loadROI:(long) mIndex;
- (void) saveROI:(long) mIndex;
- (void) saveROI:(long) mIndex later:(BOOL) later;
+ (BOOL) areROIsArraysIdentical: (NSArray*) copy with: (NSArray*) roisArray;
@end
@interface HorosROISaveJobs : NSObject
+ (NSInteger) runningCount;
+ (void) finishAll;
@end
@interface ProbeDerivedViewer : NSObject
+ (void) startWithoutROIs:(ViewerController *) viewer;
@end
@interface ProbeAutosave : NSObject
@property(class) BOOL isDragging;
@property(class, copy) NSArray<NSString *> *files;
+ (void) save:(ViewerController *) viewer;
@end
@interface ProbeDestination : NSObject
+ (BOOL) replacesFormerFileOf:(DicomImage *) image in:(DicomDatabase *) database;
@end
@interface ProbeUnsavedROIs : NSObject
+ (void) answer:(NSArray<NSString *> *) answers before:(void (^)(void)) before;
+ (NSArray<NSString *> *) asked;
+ (void) close:(ViewerController *) viewer before:(NSArray<ViewerController *> *) others;
@end

static NSUInteger contextQueueUnits;
void N2ManagedObjectContextPerformAndWait(ProbeContext *context, void (NS_NOESCAPE ^block)(void)) {
    contextQueueUnits++;
    block();
}

@implementation ProbeContext
- (void)lock {}
- (void)unlock {}
@end

// Dependency doubles, deliberately separate from the extracted controller.
@implementation ROI
- (ROI *)undoCopy { return [[self copy] autorelease]; }
// As the real one: every observer hears of a ROI as it is read and as it goes, unless told to be silent.
static NSUInteger silentReads, silentReleases, noticesHeard;
+ (void)releasingAnnounced:(void (NS_NOESCAPE ^)(void))body { silentReleases++; body(); silentReleases--; }
+ (void)decodingQuietly:(void (NS_NOESCAPE ^)(void))body { silentReads++; body(); silentReads--; }
- (id)copyWithZone:(NSZone *)zone {
    ROI *copy = [[[self class] allocWithZone:zone] init];
    copy.name = self.name; copy.isAliased = self.isAliased; copy.label = self.label;
    return copy;
}
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:self.name]; [coder encodeObject:@(self.isAliased)]; [coder encodeObject:self.label];
}
- (id)initWithCoder:(NSCoder *)coder {
    if ((self = [super init])) { self.name = [coder decodeObject]; self.isAliased = [[coder decodeObject] boolValue]; self.label = [coder decodeObject]; }
    if (!silentReads) noticesHeard++;
    return self;
}
- (NSData *)data { return [NSArchiver archivedDataWithRootObject:self]; }
- (NSData *)editedContent {
    NSString *shown = [[self.label retain] autorelease]; self.label = nil;
    NSData *content = self.data; self.label = shown; return content;
}
- (NSInteger)editSignature { return (NSInteger)(self.name.hash ^ (NSUInteger)self.isAliased); }
- (void)dealloc { if (!silentReleases) noticesHeard++; [_name release]; [_pix release]; [_label release]; [super dealloc]; }
@end

@implementation HorosVolumeLengthROI
- (NSString *)volumeIdentifier { return self.volumeLength[@"id"]; }
- (void)bringPositionsUpToDateWith:(DCMPix *)image { upToDateCount++; upToDateROI = self; upToDateImage = image;
    if (!self.volumeLength[@"former"] || self.volumeLength[@"positionRevision"]) return;
    NSMutableDictionary *payload = [[self.volumeLength mutableCopy] autorelease];
    payload[@"a"] = @[@-0.5, @-0.5, @0]; payload[@"positionRevision"] = @2; self.volumeLength = payload;
}
- (id)copyWithZone:(NSZone *)zone {
    volumeCopyCount++;
    HorosVolumeLengthROI *copy = [super copyWithZone:zone]; copy.volumeLength = self.volumeLength;
    return copy;
}
- (void)encodeWithCoder:(NSCoder *)coder { [super encodeWithCoder:coder]; [coder encodeObject:self.volumeLength]; }
// Without the payload, which is compared as a dictionary.
- (NSData *)editedContent {
    NSDictionary *payload = [[self.volumeLength retain] autorelease]; self.volumeLength = nil;
    NSData *content = [super editedContent]; self.volumeLength = payload; return content;
}
- (id)initWithCoder:(NSCoder *)coder { if ((self = [super initWithCoder:coder])) self.volumeLength = [coder decodeObject]; return self; }
- (void)dealloc { [_volumeLength release]; [super dealloc]; }
@end

@implementation ProbeManagedObject @end
// Foundation can load CoreData transitively; avoid defining its runtime class.
// The production controller still uses its exact NSManagedObject type checks.
#define NSManagedObject ProbeManagedObject
@implementation DicomImage {
    NSString *sop;
}
- (NSString *)sopInstanceUID { return sop; }
- (void)setSopInstanceUID:(NSString *)uid { [sop release]; sop = [uid copy]; }
- (NSString *)SRPath { return [[NSFileManager defaultManager] fileExistsAtPath:self.roiFilePath ?: @""] ? self.roiFilePath : self.formerPath; }
@end
@implementation DicomSeries @end
@implementation DicomStudy
- (id)init { if ((self = [super init])) { self.paths = [NSMutableDictionary dictionary]; self.studyInstanceUID = @"synthetic-study"; } return self; }
- (NSString *)roiPathForImage:(DicomImage *)image { return self.paths[image.objectID] ?: image.SRPath; }
- (NSString *)roiPathForImage:(DicomImage *)image inArray:(id)images { return [self roiPathForImage:image]; }
- (DicomSeries *)roiSRSeries {
    static DicomSeries *series;
    if (!series) { series = [DicomSeries new]; series.seriesDICOMUID = @"synthetic-sr-series"; series.images = [NSSet set]; }
    return series;
}
@end

@implementation DCMPix @end

static NSMutableDictionary *writtenImages;
static DicomDatabase *database;
@implementation DicomDatabase
+ (DicomDatabase *)databaseForContext:(id)context { return database; }
- (NSString *)dataDirPath { return self.isUnmounted ? [self.directory stringByAppendingPathComponent:@"unmounted"] : self.directory; }
- (NSString *)uniquePathForNewDataFileWithExtension:(NSString *)extension {
    // As the application's: a data folder that cannot be made raises.
    if (self.isUnmounted) [NSException raise:NSGenericException format:@"Cannot create directory"];
    return [self.directory stringByAppendingPathComponent:[NSString stringWithFormat:@"%lu.%@", (unsigned long)++_nextPath, extension]];
}
- (void)addFilesAtPaths:(NSArray *)paths postNotifications:(BOOL)a dicomOnly:(BOOL)b rereadExistingItems:(BOOL)c generatedByOsiriX:(BOOL)d {
    if (a) self.announced++;
    for (NSString *path in paths) {
        DicomImage *image = writtenImages[path];
        CHECK(image != nil, "index only a successfully written archive");
        image.series.study.paths[image.objectID] = path; self.indexed++;
    }
}
- (void)lock {}
- (void)unlock {}
@end
@implementation BrowserController
+ (BrowserController *)currentBrowser { static BrowserController *browser; if (!browser) browser = [self new]; return browser; }
- (DicomDatabase *)database { return database; }
- (void)setDatabase:(DicomDatabase *)value {}
@end

// The ROI archives are decoded through the restricted unarchiver, which
// test-roi-archive-class-restriction.py checks. It is Swift in the app
// (RestrictedUnarchiver.swift); its double is Swift too (Doubles.swift).
@interface HorosRestrictedUnarchiver : NSObject
+ (NSArray *)unarchiveROIsWithData:(NSData *)data;
+ (NSArray *)unarchiveROIsWithFile:(NSString *)path;
@end

@implementation SRAnnotation
+ (NSData *)roiFromDICOM:(NSString *)path { return path ? [NSData dataWithContentsOfFile:path] : nil; }
+ (NSString *)archiveROIsAsDICOM:(NSArray *)rois toPath:(NSString *)path forImage:(id)image {
    SRAnnotation *sr = [[[self alloc] initWithROIs:rois path:path forImage:image] autorelease];
    [sr writeToFileAtPath:path]; return nil;
}
- (id)initWithROIs:(NSArray *)rois path:(NSString *)path forImage:(DicomImage *)image {
    if ((self = [super init])) { self.rois = rois; self.image = image; } return self;
}
- (void)setSeriesInstanceUID:(NSString *)uid {}
- (BOOL)writeToFileAtPath:(NSString *)path {
    // As the application's: the report of a study without its UID is not made.
    if (!self.image.series.study.studyInstanceUID.length) return NO;
    NSData *archive = self.horos_dataEncapsulated ?: [NSArchiver archivedDataWithRootObject:self.rois];
    BOOL ok = [archive writeToFile:path atomically:YES];
    if (ok) { writtenImages[path] = self.image; database.writes++; } return ok;
}
@end

@implementation ProbeView
- (NSInteger)curImage { return index; }
- (void)setIndex:(NSInteger)value { index = value; }
- (void)cancelLengthPlacement { self.cancellations++; }
- (void)stopROIEditing {}
- (void)stopROIEditingForce:(BOOL)force {}
- (void)roiSet:(ROI *)roi { roi.curView = self; }
- (void)setNeedsDisplay:(BOOL)needed {}
@end

__ARCHIVE_READER__
@implementation ViewerController
@synthesize horos_imageView = imageView;
- (NSMutableArray *)horos_fileListAt:(NSInteger)index { return fileList[index]; }
- (NSMutableArray *)horos_pixListAt:(NSInteger)index { return pixList[index]; }
- (NSMutableArray *)horos_roiListAt:(NSInteger)index { return roiList[index]; }
- (NSMutableArray *)horos_copyRoiListAt:(NSInteger)index { return copyRoiList[index]; }
// Takes every ROI off the images but the locked ones: here, by their name.
- (void)roiDeleteAll:(id)sender {
    for (NSInteger movie = 0; movie < maxMovieIndex; movie++)
        for (NSMutableArray *slice in roiList[movie])
            [slice filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(ROI *roi, NSDictionary *bindings) { return [roi.name hasPrefix:@"locked"]; }]];
}
- (short)horos_curMovieIndex { return curMovieIndex; }
- (void)setHoros_curMovieIndex:(short)value { curMovieIndex = value; }
- (short)horos_maxMovieIndex { return (short)maxMovieIndex; }
- (NSMutableArray *)horos_undoQueue { return undoQueue; }
- (void)setHoros_undoQueue:(NSMutableArray *)value { [value retain]; [undoQueue release]; undoQueue = value; }
- (NSMutableArray *)horos_redoQueue { return redoQueue; }
- (void)setHoros_redoQueue:(NSMutableArray *)value { [value retain]; [redoQueue release]; redoQueue = value; }
__METHODS__
__PROBE__
@end

// The reslice snapshot, in Objective-C or in Swift.
@interface ViewerController (Probe)
- (NSArray *)probeSnapshotsForNewViewer:(BOOL)newViewer;
@end
'''

DRIVER = r'''
static ROI *planar(NSString *name) { ROI *roi = [ROI new]; roi.name = name; return [roi autorelease]; }
static HorosVolumeLengthROI *length(NSString *identifier, NSInteger phase, double end) {
    HorosVolumeLengthROI *roi = [HorosVolumeLengthROI new]; roi.name = identifier; roi.isAliased = YES;
    roi.volumeLength = @{@"id":identifier, @"temporalIndex":@(phase), @"a":@[@0, @0, @0], @"b":@[@3, @4, @(end)]};
    return [roi autorelease];
}
static void moveEnd(HorosVolumeLengthROI *roi, double end) {
    NSMutableDictionary *payload = [[roi.volumeLength mutableCopy] autorelease];
    payload[@"b"] = @[@3, @4, @(end)]; roi.volumeLength = payload;
}
static DicomImage *makeImage(DicomSeries *series, NSInteger phase, NSInteger slice) {
    DicomImage *image = [DicomImage new];
    image.objectID = [NSString stringWithFormat:@"image-%ld-%ld", (long)phase, (long)slice];
    image.sopInstanceUID = [NSString stringWithFormat:@"synthetic-sop-%ld", (long)phase];
    image.frameID = @(slice); image.series = series; image.managedObjectContext = database.managedObjectContext;
    return [image autorelease];
}
static void phase(ViewerController *viewer, NSInteger movie, NSInteger slices, DicomSeries *series, DicomImage *source) {
    viewer->roiList[movie] = [NSMutableArray new]; viewer->pixList[movie] = [NSMutableArray new];
    viewer->fileList[movie] = [NSMutableArray new]; viewer->copyRoiList[movie] = [NSMutableArray new];
    for (NSInteger slice = 0; slice < slices; slice++) {
        [viewer->roiList[movie] addObject:[NSMutableArray array]];
        [viewer->copyRoiList[movie] addObject:[NSData data]];
        DCMPix *pix = [[[DCMPix alloc] init] autorelease]; pix.generated = source != nil;
        [viewer->pixList[movie] addObject:pix];
        [viewer->fileList[movie] addObject:source ?: makeImage(series, movie, slice)];
    }
}
static ViewerController *viewer(void) {
    ViewerController *v = [ViewerController new]; v->maxMovieIndex = 2;
    v->imageView = [ProbeView new]; v->undoQueue = [NSMutableArray new]; v->redoQueue = [NSMutableArray new];
    return [v autorelease];
}
static void uniqueAliases(ViewerController *v, NSInteger phase, NSString *identifier, NSUInteger expected) {
    HorosVolumeLengthROI *first = nil; NSUInteger count = 0;
    for (NSArray *slice in v->roiList[phase]) {
        NSUInteger perSlice = 0;
        for (ROI *roi in slice) if ([roi isKindOfClass:[HorosVolumeLengthROI class]] &&
                                   [[(HorosVolumeLengthROI *)roi volumeIdentifier] isEqual:identifier]) {
            if (!first) first = (id)roi;
            CHECK(first == roi, "all aliases of a UUID point to the same object");
            perSlice++; count++;
        }
        CHECK(perSlice <= 1, "each slice contains at most one alias for a UUID");
    }
    CHECK(count == expected, "alias coverage matches the phase's slice count");
}
static HorosVolumeLengthROI *onlyVolume(ViewerController *v, NSInteger phase) {
    NSArray *rois = [v volumeLengthROIsForMovieIndex:phase];
    CHECK(rois.count == 1, "one canonical volume in phase"); return rois[0];
}
static HorosVolumeLengthROI *onlyNamed(ViewerController *v, NSString *identifier) {
    for (HorosVolumeLengthROI *roi in [v volumeLengthROIsForMovieIndex:0]) if ([roi.volumeIdentifier isEqual:identifier]) return roi;
    CHECK(NO, "the length is shown"); return nil;
}
static NSUInteger countNamed(NSArray *rois, NSString *name) {
    NSUInteger count = 0; for (ROI *roi in rois) if ([roi.name isEqual:name]) count++; return count;
}
static NSArray *stored(DicomImage *image) { return HorosVolumeLengthReadArchive([image.series.study roiPathForImage:image]); }

int main(int argc, char **argv) { @autoreleasepool {
    CHECK(argc == 2, "temporary directory supplied");
    database = [DicomDatabase new]; database.directory = [NSString stringWithUTF8String:argv[1]];
    database.managedObjectContext = [ProbeContext new]; writtenImages = [NSMutableDictionary new];
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"SAVEROIS"];
    DicomSeries *series = [DicomSeries new]; series.study = [DicomStudy new];
    ViewerController *v = viewer(); phase(v, 0, 3, series, nil); phase(v, 1, 2, series, nil);
    DicomImage *anchor0 = v->fileList[0][0], *anchor1 = v->fileList[1][0];
    [v->roiList[0][0] addObject:planar(@"source 2D")];
    [v->roiList[0][1] addObject:planar(@"another slice 2D")];
    HorosVolumeLengthROI *a = length(@"length-A", 0, 12), *b = length(@"length-B", 1, 20);
    [v addVolumeLengthROI:a]; [v addVolumeLengthROI:b movieIndex:1];
    CHECK(upToDateCount == 2 && upToDateROI == b && upToDateImage == [v horos_pixListAt:1].firstObject,
          "a measure entering a time point is brought up to date with the first image of that time point");
    [v addVolumeLengthROI:a];
    CHECK(upToDateCount == 3 && upToDateROI == a && upToDateImage == [v horos_pixListAt:0].firstObject, "and each time it enters one");
    uniqueAliases(v, 0, @"length-A", 3); uniqueAliases(v, 1, @"length-B", 2);
    uniqueAliases(v, 0, @"length-B", 0); uniqueAliases(v, 1, @"length-A", 0);
    CHECK(v->undoQueue.count == 0, "registration does not create an undo operation");
    CHECK([a.volumeLength[@"storageSOPInstanceUID"] isEqual:anchor0.sopInstanceUID], "original storage SOP recorded");
    CHECK([a.volumeLength[@"storageFrame"] isEqual:anchor0.frameID], "original frame recorded");
    [v addVolumeLengthROI:length(@"invalid", 9, 8) movieIndex:9];
    CHECK([v volumeLengthROIsForMovieIndex:9].count == 0, "unavailable phase is not populated");

    // The real undo serializer must copy each volume once, not once per slice.
    volumeCopyCount = 0;
    id beforeEdit = [v prepareObjectForUndo:@"roi"];
    CHECK(volumeCopyCount == 2, "undo copies two volume UUIDs exactly twice");
    // A ViewerUndoState once the undo is Swift, read by key; a dictionary before.
    NSArray *snapshotPhases = [beforeEdit valueForKey:@"rois"];
    CHECK(snapshotPhases[0][0][1] == snapshotPhases[0][1][1], "undo preserves shared alias references");
    CHECK(snapshotPhases[0][0][1] != a, "undo data is independent from current objects");
    CHECK([snapshotPhases[0][0][0] isUnlistedCopy] && [snapshotPhases[0][0][1] isUnlistedCopy],
          "dropping an unused snapshot must not announce the removal of copies");
    __block int restoredBatches = 0;
    __block NSUInteger restoredCount = 0;
    id observer = [[NSNotificationCenter defaultCenter] addObserverForName:@"IsiXRestoredROIs" object:v queue:nil
        usingBlock:^(NSNotification *note) {
            restoredBatches++;
            restoredCount = [note.userInfo[@"rois"] count];
        }];
    [v->undoQueue addObject:beforeEdit]; moveEnd(a, 30);
    v->curMovieIndex = 1; [v deleteROI:b]; v->curMovieIndex = 0;
    [v undo:nil];
    CHECK(restoredBatches == 1 && restoredCount == 7, "one restoration batch includes all restored list entries");
    CHECK([snapshotPhases[0][1][0] pix] == v->pixList[0][1], "restore the image of the off-screen ruler");
    CHECK(![snapshotPhases[0][0][0] isUnlistedCopy] && ![snapshotPhases[0][0][1] isUnlistedCopy],
          "restored ROIs must resume announcing removal");
    uniqueAliases(v, 0, @"length-A", 3); uniqueAliases(v, 1, @"length-B", 2);
    CHECK([onlyVolume(v, 0).volumeLength[@"b"][2] doubleValue] == 12, "undo restores physical endpoints");
    CHECK(v->imageView.cancellations == 1, "undo cancels an incomplete placement");
    [v redo:nil];
    CHECK(restoredBatches == 2 && restoredCount == 5, "redo announces only remaining entries");
    [[NSNotificationCenter defaultCenter] removeObserver:observer];
    CHECK([onlyVolume(v, 0).volumeLength[@"b"][2] doubleValue] == 30, "redo restores edited endpoint");
    CHECK([v volumeLengthROIsForMovieIndex:1].count == 0, "redo restores deletion in the other phase");
    [v undo:nil];

    // A fresh 2D archive and its new volume are saved in the same operation.
    // The database cannot find the fresh path until saveROI finally indexes it.
    [v saveROI:0]; [v saveROI:1];
    CHECK(series.study.paths.count == 3, "one indexed SR per source image, with no parallel volume archive");
    CHECK(countNamed(stored(anchor0), @"source 2D") == 1, "save preserves the planar ROI at the anchor");
    CHECK(countNamed(stored(anchor0), @"length-A") == 1, "save persists the volume exactly once");
    CHECK(countNamed(stored(anchor1), @"length-B") == 1, "second phase uses its own source anchor");

    ViewerController *reopened = viewer();
    phase(reopened, 0, 3, series, nil); phase(reopened, 1, 2, series, nil);
    [reopened loadROI:0]; [reopened loadROI:1];
    uniqueAliases(reopened, 0, @"length-A", 3); uniqueAliases(reopened, 1, @"length-B", 2);
    CHECK(countNamed(reopened->roiList[0][0], @"source 2D") == 1, "reopening retains original planar ROI");

    // A viewer that goes on with other slices saves later, a few images per
    // turn of the main run loop, from a copy of its lists.
    DicomSeries *deferredSeries = [[DicomSeries new] autorelease]; deferredSeries.study = [[DicomStudy new] autorelease];
    ViewerController *leaving = viewer(); phase(leaving, 0, 3, deferredSeries, nil);
    for (NSUInteger i = 0; i < 3; i++) [leaving->roiList[0][i] addObject:planar([NSString stringWithFormat:@"later %lu", (unsigned long)i])];
    NSUInteger writesBeforeLater = database.writes;
    [leaving saveROI:0 later:YES];
    CHECK(database.writes == writesBeforeLater && deferredSeries.study.paths.count == 0, "a later save writes nothing at once");
    CHECK([HorosROISaveJobs runningCount] == 1, "one job running");
    for (NSUInteger i = 0; i < 3; i++) [leaving->roiList[0][i] removeAllObjects];
    for (int turn = 0; turn < 50 && [HorosROISaveJobs runningCount] > 0; turn++)
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    CHECK([HorosROISaveJobs runningCount] == 0, "the job ends");
    CHECK(deferredSeries.study.paths.count == 3, "then one indexed SR per image");
    for (NSUInteger i = 0; i < 3; i++)
        CHECK(countNamed(stored(leaving->fileList[0][i]), [NSString stringWithFormat:@"later %lu", (unsigned long)i]) == 1,
              "the ROIs the lists held when it was asked, not after");

    // A filter change or quick return can reload a subset before the next
    // run-loop turn. Different managed objects can refer to the same frame.
    ViewerController *editing = viewer(); phase(editing, 0, 3, deferredSeries, nil);
    [editing loadROI:0];
    [editing->roiList[0][0] addObject:planar(@"added")];
    [(ROI *)editing->roiList[0][1][0] setName:@"edited"];
    [editing->roiList[0][2] removeAllObjects];
    [editing saveROI:0 later:YES];
    ViewerController *otherPhase = viewer(); phase(otherPhase, 1, 2, deferredSeries, nil);
    [otherPhase loadROI:1];
    CHECK([HorosROISaveJobs runningCount] == 1, "an unrelated series does not wait");
    ViewerController *filtered = viewer(); phase(filtered, 0, 1, deferredSeries, nil);
    [filtered loadROI:0];
    CHECK([HorosROISaveJobs runningCount] == 0, "matching subset waits for the index");
    CHECK(countNamed(filtered->roiList[0][0], @"added") == 1, "new ROI visible immediately");
    [filtered->roiList[0][0] addObject:planar(@"second edit")];
    [filtered saveROI:0 later:YES];
    ViewerController *back = viewer(); phase(back, 0, 3, deferredSeries, nil);
    [back loadROI:0];
    CHECK(countNamed(back->roiList[0][0], @"added") == 1 &&
          countNamed(back->roiList[0][0], @"second edit") == 1, "a second edit keeps both additions");
    CHECK(countNamed(back->roiList[0][1], @"edited") == 1 && [back->roiList[0][2] count] == 0,
          "edits and removals survive returning");

    // Saves with the viewer still open (a volume measured, a send to a node),
    // each compared with what the one before left in the file.
    DicomSeries *midSession = [[DicomSeries new] autorelease]; midSession.study = [[DicomStudy new] autorelease];
    ViewerController *open = viewer(); phase(open, 0, 2, midSession, nil);
    NSMutableArray *slice = open->roiList[0][0], *savedArchives = open->copyRoiList[0]; DicomImage *drawnOn = open->fileList[0][0];
    [open loadROI:0];
    NSUInteger numbersGiven = database.nextPath;
    [open saveROI:0];
    CHECK(database.nextPath == numbersGiven, "images without a ROI ask for no new file: the first one asked for has the data folder read");
    [slice addObject:planar(@"drawn")];
    [open saveROI:0];
    CHECK(database.nextPath == numbersGiven + 1, "one ROI on one image asks for one file");
    CHECK(countNamed(stored(drawnOn), @"drawn") == 1, "the first save writes the ROI drawn");
    [slice removeAllObjects];
    [open saveROI:0];
    CHECK(stored(drawnOn).count == 0, "a ROI saved and then deleted leaves the file at the next save");
    [slice addObject:planar(@"kept")];
    [open saveROI:0];
    ViewerController *undone = viewer(); phase(undone, 0, 2, midSession, nil);
    [undone loadROI:0];
    slice = undone->roiList[0][0];
    ROI *kept = [[[slice firstObject] retain] autorelease];
    CHECK([kept.name isEqual:@"kept"], "the ROI of the file is loaded");
    [slice removeAllObjects];
    [undone saveROI:0];
    CHECK(stored(drawnOn).count == 0, "deleted, then saved: the file is empty");
    [slice addObject:kept];
    [undone saveROI:0];
    CHECK(countNamed(stored(drawnOn), @"kept") == 1, "a ROI deleted, saved and put back by an undo is in the file");
    NSUInteger writesBeforeNothing = database.writes;
    [undone saveROI:0]; [undone saveROI:0];
    CHECK(database.writes == writesBeforeNothing, "a save without a change writes nothing again");
    CHECK(open->copyRoiList[0] == savedArchives, "the list of archives a plugin may hold is changed, not replaced");

    // The automatic save of a viewer that goes on showing the series.
    void (^turns)(void) = ^{
        for (int turn = 0; turn < 200 && [HorosROISaveJobs runningCount] > 0; turn++)
            [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    };
    DicomSeries *shownSeries = [[DicomSeries new] autorelease]; shownSeries.study = [[DicomStudy new] autorelease];
    ViewerController *showing = viewer(); phase(showing, 0, 12, shownSeries, nil);
    for (DicomImage *image in showing->fileList[0]) image.sopInstanceUID = @"synthetic-sop-shown";
    [showing loadROI:0];
    NSMutableArray *shownArchives = showing->copyRoiList[0], *third = showing->roiList[0][3];
    NSUInteger writesBeforeAuto = database.writes, announcedBefore = database.announced, undoBefore = showing->undoQueue.count;
    [ProbeAutosave save:showing]; turns();
    CHECK(database.writes == writesBeforeAuto && ProbeAutosave.files.count == 0, "without an edit the automatic save writes nothing");
    [third addObject:planar(@"measure")]; [showing->roiList[0][11] addObject:planar(@"brush")];
    ROI *onEvery = planar(@"everywhere"); onEvery.isAliased = YES; onEvery.originalIndexForAlias = 0; onEvery.pix = showing->pixList[0][7];
    for (NSMutableArray *slice in showing->roiList[0]) [slice addObject:onEvery];
    ProbeAutosave.isDragging = YES;
    [ProbeAutosave save:showing];
    for (int turn = 0; turn < 10; turn++) [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    CHECK(database.writes == writesBeforeAuto && [HorosROISaveJobs runningCount] == 1, "nothing is written during a drag");
    ProbeAutosave.isDragging = NO; turns();
    CHECK(database.writes == writesBeforeAuto + 3 && [HorosROISaveJobs runningCount] == 0, "after it, the three images with ROIs are");
    CHECK(countNamed(stored(showing->fileList[0][3]), @"measure") == 1 && countNamed(stored(showing->fileList[0][11]), @"brush") == 1 &&
          countNamed(stored(showing->fileList[0][0]), @"everywhere") == 1 && countNamed(stored(showing->fileList[0][3]), @"everywhere") == 0,
          "each ROI is in the report of its image while the series is open");
    CHECK(database.announced == announcedBefore && ProbeAutosave.files.count == 1, "the index says nothing, and the save tells its last file");
    CHECK(showing->undoQueue.count == undoBefore && onEvery.pix == showing->pixList[0][7], "the undo and the image of a shared ROI stay");
    CHECK(showing->copyRoiList[0] == shownArchives, "the list of archives a plugin may hold stays");
    NSUInteger noticesBefore = noticesHeard;
    [ProbeAutosave save:showing]; turns();
    CHECK(database.writes == writesBeforeAuto + 3, "saved again without an edit, nothing is written");
    CHECK(noticesHeard == noticesBefore, "nobody hears of the stored ROIs it reads: taken for edits, they would make it save again without end");
    ViewerController *afterCrash = viewer(); phase(afterCrash, 0, 12, shownSeries, nil);
    for (DicomImage *image in afterCrash->fileList[0]) image.sopInstanceUID = @"synthetic-sop-shown";
    [afterCrash loadROI:0];
    CHECK(countNamed(afterCrash->roiList[0][3], @"measure") == 1, "the series opened again has the ROI");

    // Saved, then deleted: at the close, and with a save still under way.
    [third removeObjectAtIndex:0];
    [showing saveROI:0];
    CHECK(countNamed(stored(showing->fileList[0][3]), @"measure") == 0, "a ROI saved automatically and then deleted leaves the file");
    [third insertObject:planar(@"short-lived") atIndex:0];
    [ProbeAutosave save:showing];
    [third removeObjectAtIndex:0];
    [showing saveROI:0];
    CHECK([HorosROISaveJobs runningCount] == 0 && countNamed(stored(showing->fileList[0][3]), @"short-lived") == 0,
          "one deleted while its automatic save was under way too");

    // The stack turned over while the save is under way.
    [third insertObject:planar(@"turned") atIndex:0];
    [ProbeAutosave save:showing];
    for (NSMutableArray *list in @[showing->fileList[0], showing->pixList[0], showing->roiList[0], showing->copyRoiList[0]])
        for (NSUInteger i = 0; i < list.count / 2; i++) [list exchangeObjectAtIndex:i withObjectAtIndex:list.count - 1 - i];
    turns();
    [third removeObjectAtIndex:0];
    [showing saveROI:0];
    CHECK(countNamed(stored(showing->fileList[0][8]), @"turned") == 0, "the archives follow their images");

    // A file refused: nothing is asked, and the next save writes it.
    [[NSFileManager defaultManager] setAttributes:@{NSFilePosixPermissions:@0500} ofItemAtPath:database.directory error:NULL];
    [ProbeUnsavedROIs answer:@[] before:nil];
    [showing->roiList[0][5] insertObject:planar(@"refused once") atIndex:0];
    [ProbeAutosave save:showing]; turns();
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    [[NSFileManager defaultManager] setAttributes:@{NSFilePosixPermissions:@0700} ofItemAtPath:database.directory error:NULL];
    CHECK([ProbeUnsavedROIs asked].count == 0, "an automatic save that fails asks nothing");
    [showing saveROI:0];
    CHECK(countNamed(stored(showing->fileList[0][5]), @"refused once") == 1, "the save at the close writes what it could not");

    // ROIs that cannot be written: told from ROIs that did not change, asked
    // about once while the viewer still has them, and written by a second
    // attempt once the cause is gone.
    NSFileManager *files = [NSFileManager defaultManager]; NSString *folder = database.directory;
    void (^refuse)(BOOL) = ^(BOOL refused) { [files setAttributes:@{NSFilePosixPermissions:@(refused ? 0500 : 0700)} ofItemAtPath:folder error:NULL]; };
    DicomSeries *refusedSeries = [[DicomSeries new] autorelease]; refusedSeries.study = [[DicomStudy new] autorelease];
    ViewerController *closing = viewer(); phase(closing, 0, 3, refusedSeries, nil);
    [closing loadROI:0];
    [ProbeUnsavedROIs answer:@[] before:nil];
    [ProbeUnsavedROIs close:closing before:nil];
    CHECK([ProbeUnsavedROIs asked].count == 0, "a save with nothing to write asks nothing");
    [closing->roiList[0][0] addObject:planar(@"at risk")]; [closing->roiList[0][2] addObject:planar(@"at risk too")];
    refuse(YES);
    [ProbeUnsavedROIs answer:@[@"try", @"try"] before:^{ if ([ProbeUnsavedROIs asked].count == 2) refuse(NO); }];
    [ProbeUnsavedROIs close:closing before:nil];
    CHECK([[ProbeUnsavedROIs asked] isEqual:(@[@"2 folder 1", @"2 folder 1"])], "asked again while the folder refuses files");
    CHECK(countNamed(stored(closing->fileList[0][0]), @"at risk") == 1 && countNamed(stored(closing->fileList[0][2]), @"at risk too") == 1,
          "the second attempt writes them once the cause is gone");
    [ProbeUnsavedROIs answer:@[] before:nil];
    [ProbeUnsavedROIs close:closing before:nil];
    CHECK([ProbeUnsavedROIs asked].count == 0, "a save without failures asks nothing");

    // Looking is no edit. Drawing a ROI writes its label in its archive, in
    // the language of the application, and a measure of a former revision has
    // its positions brought up to date as it enters: none of it is saved, and
    // what cannot be written is asked about for the images edited only.
    DicomSeries *lookedAt = [[DicomSeries new] autorelease]; lookedAt.study = [[DicomStudy new] autorelease];
    ViewerController *drawn = viewer(); phase(drawn, 0, 4, lookedAt, nil); NSArray *lookedImages = [[drawn->fileList[0] copy] autorelease];
    for (DicomImage *image in lookedImages) image.sopInstanceUID = @"synthetic-sop-looked-at";
    for (NSUInteger i = 0; i < 3; i++) [drawn->roiList[0][i] addObject:planar([NSString stringWithFormat:@"measure %lu", (unsigned long)i])];
    [drawn saveROI:0];
    HorosVolumeLengthROI *formerLength = length(@"former length", 0, 5);
    NSMutableDictionary *formerPayload = [[formerLength.volumeLength mutableCopy] autorelease]; formerPayload[@"former"] = @YES; formerLength.volumeLength = formerPayload;
    NSString *lengthPath = [folder stringByAppendingPathComponent:@"former-length.dcm"];
    [SRAnnotation archiveROIsAsDICOM:@[formerLength] toPath:lengthPath forImage:lookedImages[3]]; lookedAt.study.paths[[lookedImages[3] objectID]] = lengthPath;
    ViewerController *(^looking)(NSString *) = ^(NSString *label) {
        ViewerController *w = viewer(); phase(w, 0, 4, lookedAt, nil); [w->fileList[0] setArray:lookedImages]; [w loadROI:0];
        for (NSArray *slice in w->roiList[0]) for (ROI *roi in slice) roi.label = label;
        return w;
    };
    NSUInteger writesBeforeLooking = database.writes;
    for (NSString *label in @[@"Area: 1", @"Fl\u00e4che: 1"]) {
        ViewerController *w = looking(label);
        CHECK([w->roiList[0][0] count] == 2 && ![[w->roiList[0][0][0] data] isEqual:[stored(lookedImages[0])[0] data]], "the label changes the archive of the ROI");
        CHECK(onlyVolume(w, 0).volumeLength[@"positionRevision"] != nil, "the former measure is brought up to date");
        [ProbeAutosave save:w]; turns(); [w saveROI:0]; [w saveROI:0 later:YES]; turns();
    }
    CHECK(database.writes == writesBeforeLooking, "a viewer that only showed the ROIs writes no report, in any language");
    ViewerController *oneEdited = looking(@"Area: 2");
    [(ROI *)oneEdited->roiList[0][1][0] setName:@"renamed"];
    [ProbeUnsavedROIs answer:@[@"discard"] before:nil];
    refuse(YES); [ProbeUnsavedROIs close:oneEdited before:nil]; refuse(NO);
    CHECK([[ProbeUnsavedROIs asked] isEqual:(@[@"1 folder 1"])], "the question counts the image edited, not those shown");
    writesBeforeLooking = database.writes;
    NSData *readable = [NSData dataWithContentsOfFile:lengthPath]; [[@"not an archive" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:lengthPath atomically:YES];
    [ProbeUnsavedROIs answer:@[@"discard"] before:nil];
    [ProbeUnsavedROIs close:oneEdited before:nil];
    CHECK([ProbeUnsavedROIs asked].count == 0, "nor the image of a measure nobody touched, whose file cannot be read any more");
    [readable writeToFile:lengthPath atomically:YES];
    CHECK(database.writes == writesBeforeLooking + 1 && countNamed(stored(lookedImages[1]), @"renamed") == 1, "the ROI edited is saved, and it alone");
    // An archive that cannot be read keeps none of the measures of the other
    // images from theirs, and is asked about when its own was edited.
    for (NSNumber *edits in @[@NO, @YES]) {
        NSString *added = edits.boolValue ? @"added again" : @"added";
        ViewerController *w = looking(@"Area: 3");
        [w addVolumeLengthROI:length(added, 0, 5)];
        if (edits.boolValue) moveEnd(onlyNamed(w, @"former length"), 9);
        [[@"not an archive" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:lengthPath atomically:YES];
        [ProbeUnsavedROIs answer:@[@"discard"] before:nil]; [ProbeUnsavedROIs close:w before:nil];
        [readable writeToFile:lengthPath atomically:YES];
        CHECK([[ProbeUnsavedROIs asked] isEqual:(edits.boolValue ? @[@"1 unreadable 1"] : @[])], "only an edited measure is asked about");
        CHECK(countNamed(stored(lookedImages[0]), added) == 1, "a measure of another image is saved beside an archive that cannot be read");
    }
    ViewerController *deleting = looking(@"Area: 3");
    [deleting deleteROI:onlyNamed(deleting, @"former length")]; [deleting saveROI:0];
    CHECK(stored(lookedImages[3]).count == 0, "a former measure deleted leaves the file");

    // Every viewer closes: one question for all, not one per window, and the
    // series left for other slices are in it.
    DicomSeries *firstSeries = [[DicomSeries new] autorelease], *secondSeries = [[DicomSeries new] autorelease], *leftSeries = [[DicomSeries new] autorelease];
    for (DicomSeries *s in @[firstSeries, secondSeries, leftSeries]) s.study = [[DicomStudy new] autorelease];
    ViewerController *one = viewer(), *two = viewer(), *left = viewer();
    phase(one, 0, 1, firstSeries, nil); phase(two, 1, 2, secondSeries, nil); two->fileList[0] = nil; phase(left, 0, 2, leftSeries, nil);
    for (DicomImage *image in two->fileList[1]) image.sopInstanceUID = @"synthetic-sop-two";
    for (DicomImage *image in left->fileList[0]) image.sopInstanceUID = @"synthetic-sop-left";
    [one->roiList[0][0] addObject:planar(@"one")]; [two->roiList[1][0] addObject:planar(@"two")]; [left->roiList[0][1] addObject:planar(@"left")];
    refuse(YES);
    [ProbeUnsavedROIs answer:@[@"discard"] before:nil];
    [left saveROI:0 later:YES];
    [ProbeUnsavedROIs close:one before:@[two]];
    [ProbeUnsavedROIs close:two before:@[]];
    [HorosROISaveJobs finishAll];
    CHECK([[ProbeUnsavedROIs asked] isEqual:(@[@"3 folder 2"])], "one question for every viewer that closes");
    [ProbeUnsavedROIs close:two before:nil];
    CHECK([ProbeUnsavedROIs asked].count == 2, "a viewer closed later is asked about again");

    // A series left for other slices has nobody to come back to: its save
    // keeps the ROIs, asks at the end, once, and writes them again.
    [ProbeUnsavedROIs answer:@[@"try"] before:^{ refuse(NO); }];
    [left saveROI:0 later:YES];
    [left->roiList[0][1] removeAllObjects];
    for (int turn = 0; turn < 50 && [ProbeUnsavedROIs asked].count == 0; turn++)
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    CHECK([[ProbeUnsavedROIs asked] isEqual:(@[@"1 folder 0"])], "one question at the end of a later save");
    CHECK(countNamed(stored(left->fileList[0][1]), @"left") == 1, "and its ROIs are written by the second attempt");

    // The report of a study without its UID, and an archive that cannot be read.
    secondSeries.study.studyInstanceUID = @"";
    [ProbeUnsavedROIs answer:@[@"discard"] before:nil];
    [ProbeUnsavedROIs close:two before:nil];
    CHECK([[ProbeUnsavedROIs asked] isEqual:(@[@"1 no study UID 1"])], "the reason is the study's");
    HorosVolumeLengthROI *through = length(@"through", 0, 9);
    refuse(YES);
    [one addVolumeLengthROI:through];
    [one->roiList[0][0] removeObjectAtIndex:0];
    [ProbeUnsavedROIs answer:@[@"try"] before:^{ refuse(NO); }];
    [one saveROI:0 later:YES]; [one->roiList[0][0] removeAllObjects];
    for (int turn = 0; turn < 50 && [ProbeUnsavedROIs asked].count == 0; turn++)
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    CHECK([[ProbeUnsavedROIs asked] isEqual:(@[@"1 folder 0"])], "a volume length that cannot be written is told");
    CHECK(countNamed(stored(one->fileList[0][0]), @"through") == 1, "and written by the second attempt");

    // The volume of the database is gone: asking for a file raises, for the
    // ROIs of an image and for the volume lengths, and both are asked about.
    DicomSeries *awaySeries = [[DicomSeries new] autorelease]; awaySeries.study = [[DicomStudy new] autorelease];
    ViewerController *away = viewer(); phase(away, 0, 3, awaySeries, nil);
    [away->roiList[0][2] addObject:planar(@"planar away")]; [away addVolumeLengthROI:length(@"length away", 0, 9)];
    database.isUnmounted = YES;
    [ProbeUnsavedROIs answer:@[@"try"] before:^{ database.isUnmounted = NO; }];
    [ProbeUnsavedROIs close:away before:nil];
    CHECK([[ProbeUnsavedROIs asked] isEqual:(@[@"2 folder 1"])], "ROIs and lengths of an unmounted volume are asked about, with the folder");
    CHECK(countNamed(stored(away->fileList[0][2]), @"planar away") == 1 && countNamed(stored(away->fileList[0][0]), @"length away") == 1,
          "and written once it is back");

    // ROIs nobody changed, in a file of the former ROIs folder that cannot be
    // put in a report yet, are still in it: nothing is lost, nothing is asked.
    DicomSeries *formerSeries = [[DicomSeries new] autorelease]; formerSeries.study = [[DicomStudy new] autorelease];
    ViewerController *former = viewer(); phase(former, 0, 1, formerSeries, nil); DicomImage *formerImage = former->fileList[0][0];
    formerImage.formerPath = [folder stringByAppendingPathComponent:@"former.roi"];
    [[NSArchiver archivedDataWithRootObject:@[planar(@"former")]] writeToFile:formerImage.formerPath atomically:YES];
    [former loadROI:0];
    CHECK(countNamed(former->roiList[0][0], @"former") == 1, "the ROI of the former file is loaded");
    [ProbeUnsavedROIs answer:@[] before:nil];
    database.isUnmounted = YES; [ProbeUnsavedROIs close:former before:nil]; database.isUnmounted = NO;
    refuse(YES); [ProbeUnsavedROIs close:former before:nil]; refuse(NO);
    CHECK([ProbeUnsavedROIs asked].count == 0 && [files fileExistsAtPath:formerImage.formerPath], "ROIs left in their former file are not at risk");
    [former->roiList[0][0] addObject:planar(@"beside it")];
    refuse(YES); [ProbeUnsavedROIs close:former before:nil]; refuse(NO);
    CHECK([[ProbeUnsavedROIs asked] isEqual:(@[@"1 folder 1"])] && [files fileExistsAtPath:formerImage.formerPath], "one drawn beside them is");
    [ProbeUnsavedROIs close:former before:nil];
    CHECK(countNamed(stored(formerImage), @"former") == 1 && countNamed(stored(formerImage), @"beside it") == 1
          && ![files fileExistsAtPath:formerImage.formerPath], "the former file goes once its ROIs are in a report");

    // The files of the former ROIs folder one by one: asking where the ROIs go
    // removes none, and only what was read, or what a report has now, goes.
    NSData *formerArchive = [NSArchiver archivedDataWithRootObject:@[planar(@"old")]], *damaged = [@"not an archive" dataUsingEncoding:NSUTF8StringEncoding];
    ViewerController *(^withFormer)(NSString *, NSData *) = ^(NSString *name, NSData *content) {
        DicomSeries *itsSeries = [[DicomSeries new] autorelease]; itsSeries.study = [[DicomStudy new] autorelease];
        ViewerController *w = viewer(); phase(w, 0, 1, itsSeries, nil);
        DicomImage *image = w->fileList[0][0]; image.formerPath = [folder stringByAppendingPathComponent:name];
        [content writeToFile:image.formerPath atomically:YES]; return w;
    };
    BOOL (^stays)(ViewerController *) = ^(ViewerController *w) { return [files fileExistsAtPath:[w->fileList[0][0] formerPath]]; };
    NSUInteger writesBeforeFormer = database.writes;
    ViewerController *asked = withFormer(@"asked.roi", formerArchive);
    CHECK([ProbeDestination replacesFormerFileOf:asked->fileList[0][0] in:database] && [ProbeDestination replacesFormerFileOf:asked->fileList[0][0] in:database]
          && stays(asked), "asking for the destination removes nothing");
    // Not read as the series opened: damaged, or the ROIs were not saved then.
    ViewerController *broken = withFormer(@"broken.roi", damaged); [broken loadROI:0]; [broken saveROI:0];
    CHECK([broken->roiList[0][0] count] == 0 && [[NSData dataWithContentsOfFile:[broken->fileList[0][0] formerPath]] isEqual:damaged], "a former file that cannot be read stays");
    ViewerController *switchedOn = withFormer(@"switched-on.roi", formerArchive);
    [[NSUserDefaults standardUserDefaults] setBool:NO forKey:@"SAVEROIS"]; [switchedOn loadROI:0];
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"SAVEROIS"]; [switchedOn saveROI:0];
    CHECK([switchedOn->roiList[0][0] count] == 0 && stays(switchedOn) && database.writes == writesBeforeFormer, "one the viewer never read stays");
    [switchedOn->roiList[0][0] addObject:planar(@"new")]; [switchedOn saveROI:0];
    CHECK(countNamed(stored(switchedOn->fileList[0][0]), @"old") == 1 && countNamed(stored(switchedOn->fileList[0][0]), @"new") == 1 && !stays(switchedOn),
          "and its ROIs go with one drawn since");
    // A ROI drawn over a file that the account may not read, or that is damaged, is not saved in its place.
    writesBeforeFormer = database.writes;
    ViewerController *denied = withFormer(@"denied.roi", formerArchive);
    [files setAttributes:@{NSFilePosixPermissions:@0} ofItemAtPath:[denied->fileList[0][0] formerPath] error:nil];
    for (ViewerController *w in @[denied, broken]) {
        [w loadROI:0]; [w->roiList[0][0] addObject:planar(@"over it")];
        [ProbeUnsavedROIs answer:@[@"discard"] before:nil]; [ProbeUnsavedROIs close:w before:nil];
        CHECK([[ProbeUnsavedROIs asked] isEqual:(@[@"1 unreadable 1"])] && stays(w) && database.writes == writesBeforeFormer, "a former file that cannot be read is never replaced");
    }
    // Nor is one replaced by a length across slices, which its image keeps with its ROIs.
    ViewerController *measured = withFormer(@"measured.roi", formerArchive); NSString *measuredFile = [measured->fileList[0][0] formerPath];
    [files setAttributes:@{NSFilePosixPermissions:@0} ofItemAtPath:measuredFile error:nil];
    [measured loadROI:0]; [measured addVolumeLengthROI:length(@"over a former file", 0, 5)];
    [ProbeUnsavedROIs answer:@[@"discard"] before:nil]; [ProbeUnsavedROIs close:measured before:nil];
    [files setAttributes:@{NSFilePosixPermissions:@0600} ofItemAtPath:measuredFile error:nil];
    CHECK([[ProbeUnsavedROIs asked] isEqual:(@[@"1 not written 1"])] && [[NSData dataWithContentsOfFile:measuredFile] isEqual:formerArchive], "a length across slices never replaces a former file that cannot be read");
    // The user deletes the ROIs of the former file: it goes, unless that cannot be written.
    ViewerController *emptied = withFormer(@"emptied.roi", formerArchive); [emptied loadROI:0];
    CHECK([emptied->roiList[0][0] count] == 1, "the ROI of the former file is shown");
    [emptied->roiList[0][0] removeAllObjects];
    refuse(YES); [emptied saveROI:0]; refuse(NO);
    CHECK(stays(emptied), "a report that cannot be written leaves the former file");
    [emptied saveROI:0];
    CHECK(!stays(emptied) && [stored(emptied->fileList[0][0]) count] == 0, "the former file goes with the ROIs the user deleted");
    ViewerController *afterwards = viewer(); phase(afterwards, 0, 1, [emptied->fileList[0][0] series], nil); [afterwards->fileList[0] setArray:emptied->fileList[0]]; [afterwards loadROI:0];
    CHECK([afterwards->roiList[0][0] count] == 0, "and they do not come back");

    // A 4D series left for other slices has a save for each time point, of
    // different lengths: one question at the end of the last.
    DicomSeries *leftInTime = [[DicomSeries new] autorelease]; leftInTime.study = [[DicomStudy new] autorelease];
    ViewerController *moving = viewer(); phase(moving, 0, 2, leftInTime, nil); phase(moving, 1, 80, leftInTime, nil);
    [moving->roiList[0][0] addObject:planar(@"first point")]; [moving->roiList[1][79] addObject:planar(@"second point")];
    refuse(YES);
    [ProbeUnsavedROIs answer:@[@"try"] before:^{ refuse(NO); }];
    [moving saveROI:0 later:YES]; [moving saveROI:1 later:YES];
    for (int turn = 0; turn < 50; turn++) [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    CHECK([[ProbeUnsavedROIs asked] isEqual:(@[@"2 folder 0"])], "one question for every time point of a series left");

    // Two windows of one series, which do not see each other's ROIs: what each
    // did is saved, whichever saves last.
    DicomSeries *shared = [[DicomSeries new] autorelease]; shared.study = [[DicomStudy new] autorelease];
    ViewerController *lung = viewer(), *bone = viewer();
    phase(lung, 0, 2, shared, nil); DicomImage *both = lung->fileList[0][0], *further = lung->fileList[0][1];
    for (NSString *name in @[@"removed", @"edited", @"left alone"]) [lung->roiList[0][0] addObject:planar(name)];
    HorosVolumeLengthROI *moved = length(@"moved", 0, 5), *dropped = length(@"dropped", 0, 6), *still = length(@"still", 0, 7);
    for (HorosVolumeLengthROI *measure in @[moved, dropped, still]) [lung addVolumeLengthROI:measure];
    [lung saveROI:0];
    phase(bone, 0, 2, shared, nil); [bone loadROI:0];
    ViewerController *reader = viewer(); phase(reader, 0, 2, shared, nil); [reader loadROI:0];
    NSUInteger writesBeforeReader = database.writes;
    [reader saveROI:0]; [reader saveROI:0];
    CHECK(database.writes == writesBeforeReader, "a window that changed nothing writes nothing");
    [lung->roiList[0][0] addObject:planar(@"from the lung window")];
    [lung->roiList[0][0] removeObjectAtIndex:0]; [(ROI *)lung->roiList[0][0][0] setName:@"edited in the lung window"];
    moveEnd(moved, 55); [lung deleteROI:dropped];
    [bone->roiList[0][0] addObject:planar(@"from the bone window")]; [bone->roiList[0][1] addObject:planar(@"further")];
    [lung saveROI:0]; [bone saveROI:0];
    for (int again = 0; again < 2; again++) {
        NSArray *kept = stored(both);
        CHECK(countNamed(kept, @"from the lung window") == 1 && countNamed(kept, @"from the bone window") == 1, "the ROI of each window is in the file");
        CHECK(countNamed(kept, @"removed") == 0, "a ROI one window deleted does not come back from the other");
        CHECK(countNamed(kept, @"edited") == 0 && countNamed(kept, @"edited in the lung window") == 1, "a ROI one window edited is there once");
        CHECK(countNamed(kept, @"left alone") == 1 && countNamed(stored(further), @"further") == 1, "the others stay");
        CHECK(countNamed(kept, @"dropped") == 0 && countNamed(kept, @"still") == 1 && countNamed(kept, @"moved") == 1, "so do the lengths");
        for (ROI *roi in kept) if ([roi.name isEqual:@"moved"])
            CHECK([[(HorosVolumeLengthROI *)roi volumeLength][@"b"][2] doubleValue] == 55, "a length one window moved is not moved back by the other");
        // Each window saves again, still without the ROI of the other: it is not one it deleted.
        NSUInteger writes = database.writes;
        [lung saveROI:0]; [bone saveROI:0]; [reader saveROI:0];
        CHECK(database.writes == writes, "nothing changed since, nothing is written");
        [lung->roiList[0][0] addObject:planar(@"later")];
        [lung saveROI:0];
    }
    CHECK(countNamed(stored(both), @"later") == 2, "a window goes on adding to what both saved");

    // What is stored cannot be read any more: it is not written over.
    NSString *bothPath = [shared.study roiPathForImage:both]; NSData *garbled = [@"not an archive" dataUsingEncoding:NSUTF8StringEncoding];
    [garbled writeToFile:bothPath atomically:YES];
    [bone->roiList[0][0] addObject:planar(@"unsafe")];
    [ProbeUnsavedROIs answer:@[@"discard"] before:nil];
    [ProbeUnsavedROIs close:bone before:nil];
    CHECK([[ProbeUnsavedROIs asked] isEqual:(@[@"1 unreadable 1"])], "an archive that cannot be read is a failure");
    CHECK([[NSData dataWithContentsOfFile:bothPath] isEqual:garbled], "and stays as it is");

    // The same images opened as a time point of a 4D and by themselves: a
    // measure through the volume goes with its image, not with the number the
    // time point had where it was drawn.
    DicomSeries *beating = [[DicomSeries new] autorelease]; beating.study = [[DicomStudy new] autorelease];
    ViewerController *(^opened)(BOOL, NSArray *) = ^(BOOL in4D, NSArray *images) {
        ViewerController *w = viewer(); NSInteger movie = in4D ? 1 : 0;
        if (in4D) phase(w, 0, 2, beating, nil);
        phase(w, movie, 2, beating, nil);
        if (images) [w->fileList[movie] setArray:images];
        if (in4D) [w loadROI:0];
        [w loadROI:movie]; return w;
    };
    ViewerController *fourD = opened(YES, nil); NSArray *phaseImages = [[fourD->fileList[1] copy] autorelease];
    [fourD->roiList[1][0] addObject:planar(@"flat")];
    [fourD addVolumeLengthROI:length(@"in the 4D", 1, 14) movieIndex:1];
    [fourD saveROI:0]; [fourD saveROI:1];
    for (int again = 0; again < 2; again++) {
        ViewerController *alone = opened(NO, phaseImages);
        CHECK(countNamed(alone->roiList[0][0], @"flat") == 1, "the planar ROI shows in the series by itself");
        uniqueAliases(alone, 0, @"in the 4D", 2);
        CHECK([onlyVolume(alone, 0).volumeLength[@"temporalIndex"] integerValue] == 0, "the measure is of the time point its image has here");
        NSUInteger writes = database.writes;
        [alone saveROI:0];
        ViewerController *in4D = opened(YES, phaseImages);
        uniqueAliases(in4D, 1, @"in the 4D", 2); uniqueAliases(in4D, 0, @"in the 4D", 0);
        [in4D saveROI:0]; [in4D saveROI:1];
        CHECK(database.writes == writes && countNamed(stored(phaseImages[0]), @"in the 4D") == 1, "opening and closing it either way leaves the file as it is");
    }
    ViewerController *alone = opened(NO, phaseImages);
    [alone deleteROI:onlyVolume(alone, 0)];
    [alone addVolumeLengthROI:length(@"by itself", 0, 21)];
    [alone saveROI:0];
    CHECK(countNamed(stored(phaseImages[0]), @"in the 4D") == 0, "deleted in the series by itself, it leaves the file");
    ViewerController *back4D = opened(YES, phaseImages);
    uniqueAliases(back4D, 1, @"by itself", 2); uniqueAliases(back4D, 0, @"by itself", 0);
    CHECK([onlyVolume(back4D, 1).volumeLength[@"temporalIndex"] integerValue] == 1, "a measure of the series by itself shows in its time point");
    back4D->curMovieIndex = 1; [back4D deleteROI:onlyVolume(back4D, 1)]; [back4D saveROI:0]; [back4D saveROI:1];
    CHECK(countNamed(stored(phaseImages[0]), @"by itself") == 0 && countNamed(stored(phaseImages[0]), @"flat") == 1, "and deleting it there removes it too");

    // A viewer made from the images of another (gaps filled, a copy for a new
    // series) opens without ROIs and closes last: the lengths it read as it
    // opened are the original's.
    DicomSeries *gapped = [[DicomSeries new] autorelease]; gapped.study = [[DicomStudy new] autorelease];
    ViewerController *original = viewer(), *derived = viewer(); phase(original, 0, 3, gapped, nil);
    DicomImage *source = original->fileList[0][0];
    [original->roiList[0][0] addObject:planar(@"flat")];
    [original addVolumeLengthROI:length(@"of the original", 0, 8)]; [original addVolumeLengthROI:length(@"locked", 0, 9)];
    [original saveROI:0];
    phase(derived, 0, 5, gapped, source); [derived loadROI:0];
    uniqueAliases(derived, 0, @"of the original", 5);
    [ProbeDerivedViewer startWithoutROIs:derived];
    uniqueAliases(derived, 0, @"of the original", 0); uniqueAliases(derived, 0, @"locked", 5);
    NSUInteger writesBeforeDerived = database.writes;
    [original saveROI:0]; [derived saveROI:0];
    CHECK(countNamed(stored(source), @"of the original") == 1 && database.writes == writesBeforeDerived, "closing the derived viewer last leaves the lengths of the original");
    [derived addVolumeLengthROI:length(@"of the derived", 0, 10)]; moveEnd(onlyNamed(derived, @"locked"), 77);
    [derived saveROI:0];
    CHECK(countNamed(stored(source), @"of the original") == 1 && countNamed(stored(source), @"of the derived") == 1 && countNamed(stored(source), @"flat") == 1,
          "a measure made in it is saved beside them");
    for (ROI *roi in stored(source)) if ([roi.name isEqual:@"locked"])
        CHECK([[(HorosVolumeLengthROI *)roi volumeLength][@"b"][2] doubleValue] == 77, "and so is the edit of one it kept");
    [original deleteROI:onlyNamed(original, @"of the original")]; [original saveROI:0];
    CHECK(countNamed(stored(source), @"of the original") == 0 && countNamed(stored(source), @"of the derived") == 1, "the original still deletes its own");

    // An archive that holds something else than ROIs (the restricted
    // unarchiver accepts strings) loads its ROIs, and the next images still
    // load: the string went into the slice, and the -isAliased sent to
    // it ended the load.
    DicomSeries *strayed = [[DicomSeries new] autorelease]; strayed.study = [[DicomStudy new] autorelease];
    ViewerController *mixed = viewer(); phase(mixed, 0, 2, strayed, nil);
    NSString *strayPath = [database.directory stringByAppendingPathComponent:@"stray.roi"];
    NSString *nextPath = [database.directory stringByAppendingPathComponent:@"next.roi"];
    NSArray *strayArchive = @[@"stray", planar(@"after stray")];
    CHECK([[NSArchiver archivedDataWithRootObject:strayArchive] writeToFile:strayPath atomically:YES], "stray archive written");
    CHECK([[NSArchiver archivedDataWithRootObject:@[planar(@"next image")]] writeToFile:nextPath atomically:YES], "next archive written");
    strayed.study.paths[[mixed->fileList[0][0] objectID]] = strayPath;
    strayed.study.paths[[mixed->fileList[0][1] objectID]] = nextPath;
    [mixed loadROI:0];
    for (id object in mixed->roiList[0][0]) CHECK([object isKindOfClass:[ROI class]], "only ROIs reach the slice");
    CHECK([mixed->roiList[0][0] count] == 1 && countNamed(mixed->roiList[0][0], @"after stray") == 1, "the ROI beside the string loads");
    CHECK([[mixed->roiList[0][0] firstObject] curView] == mixed->imageView, "the loaded ROI is set on the view");
    CHECK(countNamed(mixed->roiList[0][1], @"next image") == 1, "the next image still loads");

    // The pages of a PDF, whose study no report can be filed in: closed and opened again, by each way of
    // saving, they have the ROIs they were left with, and nothing is indexed.
    DicomSeries *document = [[DicomSeries new] autorelease]; document.study = [[DicomStudy new] autorelease]; document.study.studyInstanceUID = @"scan.pdf";
    ViewerController *pages = viewer(); phase(pages, 0, 3, document, nil);
    NSArray *pageImages = [[pages->fileList[0] copy] autorelease];
    for (DicomImage *page in pageImages) {
        page.roiFileName = [NSString stringWithFormat:@"scan-%@.roi", page.frameID];
        page.roiFilePath = [[database.directory stringByAppendingPathComponent:@"ROIs"] stringByAppendingPathComponent:page.roiFileName];
    }
    ViewerController *(^reopen)(void) = ^{ ViewerController *w = viewer(); phase(w, 0, 3, document, nil); [w->fileList[0] setArray:pageImages]; [w loadROI:0]; return w; };
    NSUInteger reports = database.writes, indexedBefore = database.indexed;
    [pages->roiList[0][1] addObject:planar(@"first")]; [pages->roiList[0][1] addObject:planar(@"second")];
    [pages saveROI:0];
    pages = reopen();
    CHECK([pages->roiList[0][0] count] == 0 && [pages->roiList[0][1] count] == 2 && [pages->roiList[0][2] count] == 0, "the ROIs of a page come back on that page");
    [pages->roiList[0][1] removeObjectAtIndex:0]; [pages->roiList[0][2] addObject:planar(@"third")];
    [pages saveROI:0 later:YES]; [HorosROISaveJobs finishAll];
    pages = reopen();
    CHECK([pages->roiList[0][1] count] == 1 && countNamed(pages->roiList[0][1], @"second") == 1 && countNamed(pages->roiList[0][2], @"third") == 1, "the second edit is what comes back");
    [pages->roiList[0][1] removeAllObjects]; [pages->roiList[0][2] removeAllObjects]; [pages->roiList[0][0] addObject:planar(@"fourth")];
    [ProbeAutosave save:pages];
    NSDate *patience = [NSDate dateWithTimeIntervalSinceNow:10];
    while ([HorosROISaveJobs runningCount] && patience.timeIntervalSinceNow > 0) [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    pages = reopen();
    CHECK(countNamed(pages->roiList[0][0], @"fourth") == 1 && [pages->roiList[0][1] count] == 0 && [pages->roiList[0][2] count] == 0, "the ROIs deleted do not come back");
    CHECK(![[NSFileManager defaultManager] fileExistsAtPath:[pageImages[1] roiFilePath]], "a page without ROIs has no file");
    CHECK(database.writes == reports && database.indexed == indexedBefore, "no report is written and nothing is indexed");

    // Run the actual inlined reslice snapshot block, then restore into generated
    // slice arrays. Pixel resampling itself is deliberately outside this test.
    NSArray *snapshots = [reopened probeSnapshotsForNewViewer:YES];
    ViewerController *resliced = viewer();
    phase(resliced, 0, 5, series, anchor0); phase(resliced, 1, 4, series, anchor1);
    [resliced loadROI:0]; [resliced loadROI:1];
    CHECK(countNamed(resliced->roiList[0][0], @"source 2D") == 0, "generated planes do not load source planar ROIs");
    [resliced restoreVolumeLengthSnapshot:snapshots[0] movieIndex:0];
    [resliced restoreVolumeLengthSnapshot:snapshots[1] movieIndex:1];
    uniqueAliases(resliced, 0, @"length-A", 5); uniqueAliases(resliced, 1, @"length-B", 4);
    CHECK(onlyVolume(resliced, 0) != onlyVolume(reopened, 0), "new reslice window owns a separate mutable object");
    moveEnd(onlyVolume(resliced, 0), 42);
    CHECK([onlyVolume(reopened, 0).volumeLength[@"b"][2] doubleValue] == 12, "reslice window does not mutate source window endpoints");

    // Simulate another window saving a new UUID after this viewer loaded: the
    // merge must preserve that unknown UUID, as well as the source 2D record.
    NSString *path0 = [series.study roiPathForImage:anchor0];
    NSMutableArray *withForeign = [NSMutableArray arrayWithArray:stored(anchor0)];
    [withForeign addObject:length(@"foreign-length", 0, 7)];
    [SRAnnotation archiveROIsAsDICOM:withForeign toPath:path0 forImage:anchor0];
    [resliced saveROI:0];
    NSArray *afterEdit = stored(anchor0);
    CHECK(countNamed(afterEdit, @"source 2D") == 1, "generated save preserves source planar geometry");
    CHECK(countNamed(afterEdit, @"foreign-length") == 1, "merge preserves UUIDs owned by another writer");
    CHECK(countNamed(afterEdit, @"length-A") == 1, "generated save replaces, rather than duplicates, canonical UUID");
    for (ROI *roi in afterEdit) if ([roi.name isEqual:@"length-A"])
        CHECK([[(HorosVolumeLengthROI *)roi volumeLength][@"b"][2] doubleValue] == 42, "generated edit reaches original archive");
    [resliced deleteROI:onlyVolume(resliced, 0)]; [resliced saveROI:0];
    CHECK(countNamed(stored(anchor0), @"length-A") == 0, "known deleted UUID is removed from persistent archive");
    CHECK(countNamed(stored(anchor0), @"source 2D") == 1, "deleting volume retains source planar ROI");
    CHECK(countNamed(stored(anchor0), @"foreign-length") == 1, "deletion leaves unrelated persistent UUID intact");
    CHECK(countNamed(stored(anchor1), @"length-B") == 1, "saving/deleting phase zero leaves phase one intact");

    // Restoring an empty snapshot (after undoing creation) must remove aliases
    // that loadROI may have just recovered from disk before a reslice.
    NSMutableDictionary *empty = [[snapshots[1] mutableCopy] autorelease]; empty[@"rois"] = @[];
    [resliced restoreVolumeLengthSnapshot:empty movieIndex:1];
    CHECK([resliced volumeLengthROIsForMovieIndex:1].count == 0, "empty snapshot does not resurrect disk aliases");

    // An unreadable source archive is not an empty collection to overwrite.
    NSData *corrupt = [@"not an ROI archive" dataUsingEncoding:NSUTF8StringEncoding];
    [corrupt writeToFile:path0 atomically:YES]; NSUInteger writesBefore = database.writes;
    [resliced saveROI:0];
    CHECK([[NSData dataWithContentsOfFile:path0] isEqual:corrupt], "unreadable original is preserved byte for byte");
    CHECK(database.writes == writesBefore, "failed read never triggers archive replacement");
    CHECK(contextQueueUnits >= 10, "load/save persistence runs through the context queue adapter");
    puts("PASS: real controller registration, alias identity, undo/redo, phases, reslice snapshots, original/generated persistence and merge deletion");
    return 0;
}}
'''

translation_unit = DECLARATIONS.replace('__ARCHIVE_READER__', archive_reader).replace('__METHODS__', methods).replace(
    '__PROBE__', probe
) + DRIVER
extension = extension.replace('__SWIFT_SNAPSHOT__', swift_snapshot)
header = HEADER.replace('__METHOD_DECLARATIONS__', '\n'.join(signature + ';' for signature in signatures))

with tempfile.TemporaryDirectory(prefix='horos-volume-persistence-') as directory:
    folder = Path(directory)
    (folder / 'Harness.h').write_text(header)
    (folder / 'test.m').write_text(translation_unit + harness_defaults.OBJC)
    (folder / 'ROI.swift').write_text(extension)
    (folder / 'Doubles.swift').write_text(DOUBLES)
    (folder / 'Store.swift').write_text(store)
    (folder / 'ROISaveJob.swift').write_text(job)
    include = ['-I', str(folder), '-I', str(root / 'Horos/Sources')]
    subprocess.run([
        'xcrun', 'clang', '-c', '-fno-objc-arc', '-fsanitize=undefined',
        '-Wno-deprecated-declarations', *include,
        str(folder / 'test.m'), '-o', str(folder / 'test.o'),
    ], check=True)
    subprocess.run(['xcrun', 'clang', '-c', '-fobjc-arc', *include, str(root / 'Horos/Sources/HorosObjCException.m'),
                    '-o', str(folder / 'HorosObjCException.o')], check=True)
    subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-sanitize=undefined', *include, *([] if objc_lengths else ['-Xcc', '-DHARNESS_SWIFT']),
                    '-import-objc-header', str(folder / 'Harness.h'), str(folder / 'ROI.swift'), str(folder / 'Doubles.swift'), str(folder / 'ROISaveJob.swift'),
                    # The port, its adapter and the typedstream writer of the reports.
                    str(folder / 'Store.swift'), str(root / 'Modules/IsiXContracts/Sources/ROIStoring.swift'),
                    str(root / 'Horos/Sources/HistoricalArchive.swift'),
                    # The size rule of the undo queue (IsiXROI), compiled beside it.
                    *([] if objc_lengths else [str(root / 'Modules/IsiXROI/Sources/ROIUndoQueuePolicy.swift')]),
                    # The merge with what another window of the series saved.
                    str(root / 'Modules/IsiXROI/Sources/ROIArchiveMerge.swift'),
                    str(folder / 'test.o'), str(folder / 'HorosObjCException.o'),
                    '-framework', 'Foundation', '-o', str(folder / 'test')], check=True)
    subprocess.run([str(folder / 'test'), str(folder)], check=True)
