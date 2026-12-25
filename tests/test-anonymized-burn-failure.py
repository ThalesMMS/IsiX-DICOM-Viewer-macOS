#!/usr/bin/env python3
"""Execute production media preparation with a failed anonymization result.
No media writer runs: the test verifies the boundary before content preparation.

BurnerWindowController is Swift: its -performBurn: is taken from the
Swift source (tests/sources.py) and compiled into a Swift harness class, with the
real HorosObjCException, over the same four anonymization outcomes.

The files are of two databases, Core Data stores in memory, as the rows a search
across the databases brings; the browser shows the first when the window opens
and, before the burn, one without any of them. What goes to the anonymizer and
to the preparation must be the objects of both, read in contexts of the burn
thread. In the modes "missing" one of them was deleted since the window opened:
nothing is prepared, the user is told and the sound of a finished burn does not
play, as it does in the mode "study-burned". The main-actor callbacks are the
real ones (MainActorCallbacks.swift).

The thread reads a BurnJob taken on the main thread and publishes
the window's state through the main queue: the harness takes the window's
-burnJob and the whole "Burn thread" section (the job and -performBurn:) and
stands in for the content preparation and the destinations. -performBurn: without
a job takes one from the window, as here. Each outcome runs twice: called on the
main thread, and on a thread of its own as -burn: starts it, where every write
of the window's state must reach the main thread and the preparation must not.

A study's selection brings the structured reports the app keeps in it (ROIs,
report, annotations, window layout), whose content identifies the patient: with
the real rule of IsiXDatabase, an anonymized burn hands the anonymizer the
images only, with their objects in step, and the other documents when the user
includes them; the same window burns everything when the anonymization is off.
A burn that failed or was cancelled leaves the window with the size it had.
The number and the size shown before are those of the files that go. The
question about the documents (AnonymizationDocuments) is the real one, over an
alert that answers.
"""
from pathlib import Path
import subprocess, sys, tempfile
root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
from sources import source_text  # noqa: E402
s = source_text('BurnerWindowController')
# Nothing left is said before the fields to replace are asked for.
burn = s[s.index('public func burn(_ sender: Any?)'):s.index('private func burnJob(')]
asked = burn.index('switch documents.choose()')
assert burn.index('includesDocuments = false') < asked < burn.index('includesDocuments = true')
nothing_left = burn.index('if options.anonymized && mediaContent(anonymized: true).files.isEmpty')
assert asked < nothing_left < burn.index('Anonymization.showPanel') and 'return' in burn[nothing_left:burn.index('Anonymization.showPanel')]
method = s[s.index('    /// What the burn thread needs from the window'):s.index('    @IBAction @objc(setAnonymizedCheck:)')]
# The databases the window keeps of its objects.
properties = s[s.index('    /// The databases those objects are of.\n'):s.index('    // Instance variables of an older header')]
estimate = s[s.index('    @IBAction @objc(estimateFolderSize:)'):]
estimate = estimate[:estimate.index('    // MARK: -')].replace('@IBAction ', '')
check = s[s.index('    public func setAnonymizedCheck('):]
assert 'estimateFolderSize(' in check[:check.index('    @objc(setCDTitle:)')], 'the numbers shown do not follow the checkbox'
importing = source_text('AnonymizedImport')
documents = importing[importing.index('struct AnonymizationDocuments'):]
documents = documents[:documents.index('\n}\n') + 3]
harness = r'''
import AppKit
import CoreData
import IsiXDatabase
import IsiXDICOMFile
import IsiXPreferences
var prepared = 0, alerts = 0, sounds = 0, told: [String] = []
let mode = CommandLine.arguments[1], caller = CommandLine.arguments[2]
func check(_ ok: Bool, _ line: Int = #line) { if !ok { print("FAIL line \(line) in mode \(mode), called on the \(caller) thread"); exit(1) } }
struct burnerDestination { var rawValue: UInt32 }
let CDDVD = burnerDestination(rawValue: 0), USBKey = burnerDestination(rawValue: 1), DMGFile = burnerDestination(rawValue: 2)
// The alert and the sound that end a burn, noted.
@MainActor final class NSAlert {
    var messageText = "", informativeText = ""
    func addButton(withTitle title: String) {}
    func runModal() { told.append(messageText + ": " + informativeText) }
}
final class NSSound {
    init?(named: String) {}
    func play() { sounds += 1 }
}
// -[NSFileManager tmpDirPath], a Nitrogen category: the user's temporary folder.
extension FileManager { func tmpDirPath() -> String { return NSTemporaryDirectory() } }
// The selection of a study: the images, one of them of a series that has the number of the app's report, a report
// of the equipment, and the app's own. The objects have what the rule reads of them.
struct Item { let path: String, name: String, number: Int, sopClass: String?, own: Bool; var document = false }
let ct = "1.2.840.10008.5.1.4.1.1.2", basicText = "1.2.840.10008.5.1.4.1.1.88.11"
let study = [
    Item(path: "roi", name: "OsiriX ROI SR", number: 5002, sopClass: basicText, own: true),
    Item(path: "ct1", name: "Axial", number: 2, sopClass: ct, own: false),
    Item(path: "report", name: "OsiriX Report SR", number: 5003, sopClass: basicText, own: true),
    Item(path: "ct5003", name: "Recon", number: 5003, sopClass: ct, own: false),
    Item(path: "annotations", name: "OsiriX Annotations SR", number: 5004, sopClass: basicText, own: true),
    Item(path: "layout", name: "OsiriX WindowsState SR", number: 5006, sopClass: nil, own: true),
    Item(path: "dose", name: "Dose report", number: 999, sopClass: "1.2.840.10008.5.1.4.1.1.88.67", own: false, document: true),
    Item(path: "pdf", name: "Report PDF", number: 7, sopClass: "1.2.840.10008.5.1.4.1.1.104.1", own: false, document: true),
    Item(path: "unknown", name: "Secondary", number: 5002, sopClass: nil, own: false),
]
let mixed = mode.hasPrefix("study"), reportsOnly = mode == "reports-only"
let selected = mixed ? study : reportsOnly ? study.filter(\.own)
    : [Item(path: "source", name: "Axial", number: 2, sopClass: ct, own: false)]
let missing = mode.hasSuffix("missing")
let anonymizes = !["study-identified", "study-burned", "study-identified-missing"].contains(mode), includes = mode == "study-anonymized-documents"
let expected = mixed ? (anonymizes ? study.filter { !$0.own && (includes || !$0.document) } : study) : []
@objc(DicomSeries) final class DicomSeries: NSManagedObject {
    @NSManaged var name: String?, id: NSNumber?, seriesSOPClassUID: String?, modality: String?
}
@objc(DicomImage) final class DicomImage: NSManagedObject {
    @NSManaged var path: String, series: DicomSeries?
}
let model: NSManagedObjectModel = {
    func attribute(_ name: String, _ type: NSAttributeType = .stringAttributeType) -> NSAttributeDescription {
        let attribute = NSAttributeDescription()
        (attribute.name, attribute.attributeType, attribute.isOptional) = (name, type, true)
        return attribute
    }
    let series = NSEntityDescription(), image = NSEntityDescription(), toSeries = NSRelationshipDescription()
    (series.name, series.managedObjectClassName) = ("Series", "DicomSeries")
    series.properties = [attribute("name"), attribute("id", .integer32AttributeType), attribute("seriesSOPClassUID"), attribute("modality")]
    (image.name, image.managedObjectClassName) = ("Image", "DicomImage")
    (toSeries.name, toSeries.destinationEntity, toSeries.maxCount, toSeries.isOptional) = ("series", series, 1, true)
    image.properties = [attribute("path"), toSeries]
    let model = NSManagedObjectModel()
    model.entities = [series, image]
    return model
}()
// The alert, which answers what the case says and keeps what it said.
final class HorosAlertPanel {
    static let defaultResponse = 1, alternateResponse = 0, otherResponse = -1
    nonisolated(unsafe) static var answer = 1, said = ""
    static func run(title: String?, message: String?, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        check(defaultButton == "Leave Out" && alternateButton == "Cancel" && otherButton == "Include")
        said = message ?? ""
        return answer
    }
}
DOCUMENTS
final class DicomDatabase: NSObject {
    let managedObjectContext: NSManagedObjectContext!
    init(_ context: NSManagedObjectContext) { managedObjectContext = context }
    convenience override init() {
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        _ = try! coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        self.init(context)
    }
    func privateQueueIndependentDatabase() -> Any! {
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = managedObjectContext.persistentStoreCoordinator
        return DicomDatabase(context)
    }
    func object(withID given: Any!) -> Any! {
        (given as? URL).flatMap { managedObjectContext.persistentStoreCoordinator?.managedObjectID(forURIRepresentation: $0) }
            .flatMap { try? managedObjectContext.existingObject(with: $0) }
    }
    func add(_ item: Item) -> DicomImage {
        let image = NSEntityDescription.insertNewObject(forEntityName: "Image", into: managedObjectContext) as! DicomImage
        let series = NSEntityDescription.insertNewObject(forEntityName: "Series", into: managedObjectContext) as! DicomSeries
        (series.name, series.id, series.seriesSOPClassUID) = (item.name, item.number as NSNumber, item.sopClass)
        (image.path, image.series) = (item.path, series)
        try! managedObjectContext.save()
        return image
    }
}
// The rows of the selection, in the one database and the other by turns.
let owners = [DicomDatabase(), DicomDatabase()], elsewhere = DicomDatabase()
let selection = selected.enumerated().map { owners[$0.offset % 2].add($0.element) }
// The databases of rows and the work on the queues of several (DICOMFolderExport.swift).
enum DICOMFolderExport {
    static func databases(of images: [NSManagedObjectID]) -> [DicomDatabase] {
        owners.filter { owner in images.contains { $0.persistentStore?.persistentStoreCoordinator === owner.managedObjectContext.persistentStoreCoordinator } }
    }
    static func perform(on databases: ArraySlice<DicomDatabase>, _ body: () -> Void) {
        guard let database = databases.first else { return body() }
        database.managedObjectContext.performAndWait { perform(on: databases.dropFirst(), body) }
    }
}
// The reports opened in the session, which the burn archives again and asks for on a shared database.
struct OpenedSharedReports {
    var rowsConvertingTheirSR: Set<NSManagedObjectID> = []
    func associateEditedDocuments(in database: DicomDatabase?) {}
}
final class StudyReports {
    func openedSharedReports(for images: [DicomImage] = []) -> OpenedSharedReports { return OpenedSharedReports() }
    func archivingReports(of images: [DicomImage]) -> [DicomImage] { return images }
}
final class BrowserController: NSObject {
    static let browser = BrowserController()
    struct SourceList { func endWritingVolumes() { check(Thread.isMainThread) } }
    let sourceList = SourceList()
    var database: DicomDatabase! = owners[0]
    let reports = StudyReports()
}
// The graph of the database window that opened the burner.
final class BrowserWindowGraph: @unchecked Sendable {
    let browser = BrowserController.browser
    var database: DicomDatabase? { check(Thread.isMainThread); return browser.database }
}
final class Anonymization: NSObject {
    class func anonymizeFiles(_ files: NSArray?, dicomImages: NSArray?, toPath dirPath: String?, withTags intags: NSArray?,
                              error outError: NSErrorPointer) -> NSDictionary? {
        check(!missing)
        if mode == "success" { return ["source": "anonymous"] }
        if mode.hasPrefix("study-anonymized") {
            check(files as? [String] == expected.map(\.path))
            check((dicomImages as? [DicomImage])?.map(\.path) == expected.map(\.path))
            return Dictionary(uniqueKeysWithValues: expected.map { ($0.path, "anonymous-" + $0.path) }) as NSDictionary
        }
        check(anonymizes)
        if reportsOnly { check(files?.count == 0 && dicomImages?.count == 0) }
        if mode != "nil-error" {
            outError?.pointee = NSError(domain: NSCocoaErrorDomain, code: mode == "cancel" ? NSUserCancelledError : NSFileWriteNoPermissionError, userInfo: nil)
        }
        return nil
    }
}
final class AnonymizationErrorPresenter: NSObject {
    static func present(error supplied: NSError?) { alerts += 1 }
}
// The options of the preferences the burn started with (IsiXPreferences' BurnOptions): the thread reads the destination.
struct BurnOptions: Sendable {
    let anonymized = anonymizes, addsReports = true, includesWeasis = false, supplementaryFolderPath = "", destination = Int(DMGFile.rawValue)
    let includesSupplementaryFolder = false, lacksSupplementaryFolder = false
    init(_ preferences: UserDefaults) {}
}
final class BurnerWindowController: NSObject {
    var files: NSMutableArray?, dbObjectsID: NSMutableArray?, originalDbObjectsID: NSMutableArray?
    var dbObjects: NSMutableArray?, originalDbObjects: NSMutableArray?
PROPERTIES
    var anonymizationTags: NSArray?, cancelled = false, includesDocuments = includes
    let sizeField: NSTextField? = NSTextField(labelWithString: "")
    func getSizeOfDirectory(_ path: String) -> NSNumber { return 0 }
    var browserWindow: BrowserWindowGraph? = BrowserWindowGraph()
    var writeDMGPath: String?, writeVolumePath: String?
    // What the window's bindings observe: written on the main thread only.
    var anonymizedFiles: NSMutableArray? { didSet { check(Thread.isMainThread) } }
    var isSettingUpBurn = false { didSet { check(Thread.isMainThread) } }
    var runBurnAnimation = false { didSet { check(Thread.isMainThread) } }
    var burning = false { didSet { check(Thread.isMainThread) } }
    var failed = false { didSet { check(Thread.isMainThread) } }
    var burnFailure: String? { didSet { check(Thread.isMainThread) } }
    @objc dynamic var buttonsDisabled = false { didSet { check(Thread.isMainThread) } }
    var window: NSWindow? { return nil }
    let preferences = UserDefaults.standard
    let cdName: String? = "TEST", password: String? = nil, compressionMode: NSMatrix? = nil
    let mediaWorkspace = URL(fileURLWithPath: "/nonexistent-horos-test-media-folder")
    func folderToBurn() -> String! { check(Thread.isMainThread); return mediaWorkspace.path + "/TEST" }
    private func prepareContent(_ job: BurnJob, files: NSArray, dbObjects: NSMutableArray?, originalDbObjects: NSMutableArray?) -> String? {
        if mixed {
            check(Set(files as! [String]) == Set(expected.map { (anonymizes ? "anonymous-" : "") + $0.path }) && files.count == expected.count)
            check((dbObjects as? [DicomImage])?.map(\.path) == expected.map(\.path))
            check((originalDbObjects as? [DicomImage])?.map(\.path) == selected.map(\.path))
            check((dbObjects as? [DicomImage])?.allSatisfy { $0.managedObjectContext?.concurrencyType == .privateQueueConcurrencyType } == true)
        } else {
            check(files == (mode == "success" ? ["anonymous"] : ["source"]) as NSArray)
        }
        check(Thread.isMainThread == (caller == "main"))
        prepared += 1
        return nil
    }
    private static func makeDiskImage(_ image: String?, from folder: String?, cancelled: () -> Bool) -> (written: Bool, failure: String?) { return (true, nil) }
    private static func copyToVolume(_ volume: String?, from folder: String, name: String?, cancelled: () -> Bool) -> (written: Bool, failure: String?, keepsPrevious: Bool) { return (true, nil, false) }
    @objc func burnCD(_ object: Any?) {}
    private static func logged(_ error: Error) -> NSObject { return error as NSError }
METHOD
ESTIMATE
    /// What the window shows and asks before the burn, over files of 1, 2, 4... MB.
    @MainActor func checkBefore() {
        let folder = URL(fileURLWithPath: CommandLine.arguments[3]), kept = files
        files = NSMutableArray(array: selected.indices.map { index in
            let file = folder.appendingPathComponent("\(mode)-\(index)")
            FileManager.default.createFile(atPath: file.path, contents: nil)
            truncate(file.path, 1 << (20 + index))
            return file.path
        })
        estimateFolderSize(nil)
        files = kept
        let going = Set(expected.map(\.path)), size = selected.indices.reduce(0) { $0 + (going.contains(selected[$1].path) ? 1 << $1 : 0) }
        check(sizeField!.stringValue.contains(" \(expected.count) ") && sizeField!.stringValue.hasSuffix(String(format: " %.2fMB", Double(size))))

        guard let documents = anonymizableContent(anonymized: anonymizes)?.documents else { return check(!anonymizes) }
        check(documents.count == 2)
        for (answer, choice) in [(1, AnonymizationDocuments.Choice.leaveOut), (0, .cancel), (-1, .include)] {
            HorosAlertPanel.answer = answer
            check(documents.choose() == choice)
        }
        check(HorosAlertPanel.said.contains(": 2\n") && HorosAlertPanel.said.contains("Dose report\nReport PDF\n"))
    }
    func run() {
        files = NSMutableArray(array: selected.map(\.path))
        // As the browser gives them, and as a plug-in may.
        takeObjects([selection[0].objectID.uriRepresentation()] + selection.dropFirst().enumerated().map { $0.offset % 2 == 0 ? $0.element : $0.element.objectID })
        anonymizationTags = anonymizes ? [1] : nil
        // The browser shows another database from now on.
        MainActor.assumeIsolated { BrowserController.browser.database = elsewhere }
        if mixed && !missing { MainActor.assumeIsolated { checkBefore() } }
        if missing {
            owners[1].managedObjectContext.delete(selection[3])
            try! owners[1].managedObjectContext.save()
        }
        let ends = missing || mode == "study-burned"
        buttonsDisabled = true; runBurnAnimation = true; burning = true; cancelled = !ends
        // As the start of the burn leaves it.
        sizeField!.stringValue = ""
        if caller == "main" {
            performBurn(nil)
        } else {
            let thread = Thread { self.performBurn(nil) }
            thread.start()
            let deadline = Date(timeIntervalSinceNow: 10)
            while !thread.isFinished && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
            check(thread.isFinished)
        }
        for _ in 0..<10 { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
        let burned = mode == "success" || mixed && !missing
        check(prepared == (burned ? 1 : 0))
        check(alerts == (burned || missing || mode == "cancel" ? 0 : 1))
        check(sounds == (mode == "study-burned" ? 1 : 0))
        check(told.count == (missing ? 1 : 0) && told.allSatisfy { $0.hasPrefix("The medium was not created: ") && $0.contains("database: 1.") })
        // The window keeps its files, for a burn without the anonymization.
        check(files?.count == selected.count && dbObjectsID?.count == selected.count)
        check(!buttonsDisabled && !isSettingUpBurn && !runBurnAnimation && !burning)
        // A window that waits again says the size of what it would burn; one that burned closes.
        check(sizeField!.stringValue.contains(" \(mixed ? expected.count : reportsOnly ? 0 : 1) ") == (mode != "study-burned"))
        // The window's copy of the anonymized files, published on the main thread.
        check((anonymizedFiles?.count ?? 0) == (mode == "success" ? 1 : mode.hasPrefix("study-anonymized") && !missing ? expected.count : 0))
    }
}
BurnerWindowController().run()
NSLog("PASS %@ on the %@ thread: preparation gate and UI reset", mode, caller)
'''.replace('PROPERTIES', properties).replace('METHOD', method).replace('ESTIMATE', estimate).replace('DOCUMENTS', documents)
# The guards the burn calls are the module's own members of HorosObjCException.
import objc_exception_guards  # noqa: E402
import isix_modules  # noqa: E402
harness += objc_exception_guards.source(log=False).replace('import Foundation\n', '', 1)
with tempfile.TemporaryDirectory(prefix='horos-burn-anonymization-') as tmp:
    p = Path(tmp)
    (p / 'main.swift').write_text(harness)
    (p / 'bridging.h').write_text('#import <Cocoa/Cocoa.h>\n#import "HorosObjCException.h"\n')
    subprocess.run(['xcrun', 'clang', '-c', '-fno-objc-arc', '-I', str(root / 'Horos/Sources'),
                    str(root / 'Horos/Sources/HorosObjCException.m'), '-o', str(p / 'HorosObjCException.o')], check=True)
    subprocess.run(['xcrun', 'swiftc', '-module-name', 'Horos', '-import-objc-header', str(p / 'bridging.h'),
                    '-Xcc', '-I' + str(root / 'Horos/Sources'), str(p / 'main.swift'), str(root / 'Horos/Sources/MainActorCallbacks.swift'),
                    str(p / 'HorosObjCException.o'),
                    # The rule that tells the app's reports, and the classes of a structured report.
                    *isix_modules.module_flags('IsiXDICOMFile', p / 'modules'),
                    *isix_modules.module_flags('IsiXDatabase', p / 'modules'),
                    '-o', str(p / 'test')], check=True)
    for mode in ['failure', 'nil-error', 'cancel', 'success', 'study-anonymized', 'study-anonymized-documents', 'study-identified', 'reports-only',
                 'study-burned', 'study-identified-missing', 'study-anonymized-missing']:
        for caller in ['main', 'burn']:
            subprocess.run([str(p / 'test'), mode, caller, tmp], check=True)
