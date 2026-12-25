#!/usr/bin/env python3
"""The note of a study: model 2.6, the upgrade from 2.5, the editor and its toolbar item.

The note is the optional `note` attribute of the Study entity, new in model
2.6. The model source became the XML one Xcode writes today; the 2.5 source is
kept, unchanged, as OsiriXDB_Previous_DataModel2.5.xcdatamodel, which the
build compiles into the OsiriXDB_Previous_DataModel2.5.mom that
-upgradeSqlFileFromModelVersion: opens an index of 2.5 with.

Checked here:

1. the current model is the 2.5 one with only Study.note added (optional
   String), and the 2.5 source compiles to the model a 2.5 index is of;
2. a real SQLite index of model 2.5 - studies with their comments, status,
   report and lock, series, images and albums, among them two of the same name
   - is upgraded by -upgradeSqlFileFromModelVersion: itself, compiled from the
   source with xcrun swiftc around a stand-in of the database: the new index
   opens with the 2.6 model, keeps every study attribute, series, image and
   album membership, and has no note; no Database.sql-wal or -shm of the
   former index is left beside the new one;
3. a note written through HorosStudyNote is saved, is there once the index is
   closed and opened again, is removed when only white space is left, and is
   found by the All Fields search of the browser;
4. the «Note» item of the 2D viewer's toolbar, its menu item, the shared
   database key and the version the database writes;
5. the editor, compiled as it is around a stand-in of the database, saves the
   note in the study when the database changed contexts with the window open:
   over the same index, over a rebuilt one, and over the new index of a shared
   database, whose server gets the new row; of two studies with one UID, the
   patient's. A note that cannot be saved, or whose study was deleted, leaves
   the window open with the text, and one only read is not written. A note the
   server of a shared database does not take, which is known after the window
   closed, opens it again with the text and the reason, to be saved once the
   server answers; of a window opened for the study meanwhile, what was typed in
   it stays.

`<git revision>` as an optional argument reads the editor from that revision,
the negative control.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the tools it runs
from isix_modules import module_flags  # noqa: E402
from sources import source_text  # noqa: E402

root = Path(__file__).resolve().parents[1]
failures = []
MODEL = root / 'Horos/Models/OsiriXDB_DataModel.xcdatamodeld'
FORMER = root / 'Horos/Models/OsiriXDB_Previous_DataModel2.5.xcdatamodel'


def require(condition, message):
    if not condition:
        failures.append(message)


# --- 4. what the application declares -----------------------------------------
# DicomDatabase is Swift; its exported C constants are in DicomDatabase+CAPI.m.
database = (root / 'Horos/Sources/DicomDatabase+CAPI.m').read_bytes().decode('latin1')
version = re.search(r'NSString\* const CurrentDatabaseVersion = @"([^"]+)"', database)
require(version and version.group(1) == '2.6', 'CurrentDatabaseVersion is not 2.6')

project = (root / 'Horos.xcodeproj/project.pbxproj').read_text()
for name, kind in (('OsiriXDB_Previous_DataModel2.5.xcdatamodel', 'wrapper.xcdatamodel'), ('StudyNoteEditor.swift', 'sourcecode.swift')):
    reference = re.search(r'(\w{24}) /\* %s \*/ = \{isa = PBXFileReference; lastKnownFileType = %s;' % (re.escape(name), re.escape(kind)), project)
    require(reference, '%s has no file reference' % name)
    if reference:
        build = re.search(r'(\w{24}) /\* %s in Sources \*/ = \{isa = PBXBuildFile; fileRef = %s ' % (re.escape(name), reference.group(1)), project)
        require(build and project.count(build.group(1)) >= 2, '%s is not compiled by the Sources phase' % name)
require((FORMER / 'elements').is_file(), 'the 2.5 model source is not kept')
require((MODEL / 'OsiriXDB_DataModel.xcdatamodel/contents').is_file(), 'the current model is not the XML source')

# The identifiers and lists are IsiXImaging's ViewerToolbarCatalog; the items
# are made by ViewerToolbarItemFactory.
catalog = (root / 'Modules/IsiXImaging/Sources/ViewerMenus/ViewerToolbarCatalog.swift').read_text()
toolbar = source_text('ViewerToolbarItemFactory')
identifier = re.search(r'public static let (\w+) = "StudyNote"', catalog)
require(identifier, 'the toolbar has no StudyNote identifier')
if identifier:
    name = identifier.group(1)
    allowed = catalog[catalog.find('public static func allowedIdentifiers'):]
    allowed = allowed[:allowed.find('if canDisplay12Bit')]
    default = catalog[catalog.find('public static let defaultIdentifiers'):]
    default = default[:default.find(']')]
    require(re.search(r'\b%s\b' % name, allowed), 'the Note item is not among the allowed items of the 2D viewer')
    require(not re.search(r'\b%s\b' % name, default), 'the Note item is among the default items of the 2D viewer')
    branch = toolbar[toolbar.find('case Catalog.%s:' % name):]
    branch = branch[:branch.find('\n        case ', 1)]
    require('systemSymbolName: "note.text"' in branch, 'the Note item has no image of its own')
    require('#selector(ViewerController.showStudyNoteEditor(_:))' in branch, 'the Note item does not open the note editor')
    require('"Edit the notes of this study"' in branch, 'the Note item has not its tooltip')
for language in ('en', 'es', 'it-IT', 'ja-JP'):
    menu = (root / f'Horos/Resources/{language}.lproj/MainMenu.xib').read_text()
    require('<action selector="showStudyNoteEditor:" target="-1"' in menu, f'the {language} 2D Viewer menu has no Note item')
    require(re.search(r'<tableColumn identifier="note" [^>]*hidden="YES"', menu), f'the {language} browser has no hidden Note column')
editor = source_text('StudyNoteEditor')
if len(sys.argv) > 1:
    editor = subprocess.run(['git', '-C', str(root), 'show', f'{sys.argv[1]}:Horos/Sources/StudyNoteEditor.swift'],
                            capture_output=True, text=True, check=True).stdout
require('@objc(showStudyNoteEditor:)' in editor, 'the viewer has no -showStudyNoteEditor:')
shared = source_text('SharedDatabaseRequests')
require('"note": .text' in shared, 'a client of a shared database cannot set the note')
require('@objc func note() -> String! { nil }' in source_text('DCMTKStudyQueryNode'), 'a study of a DICOM node answers no note to the search and the sort')

# --- 1-3. the models and the upgrade, against real stores ---------------------
upgrade_source = source_text('DatabaseModelUpgrade')
helpers_start = upgrade_source.find('/// `[NSEntityDescription entityForName:name inManagedObjectContext:context]`')
note_start = editor.find('@objc(HorosStudyNote)\n')
note_end = editor.find('@objc(HorosStudyNoteEditor)')
plugins = source_text('BrowserController+Plugins')
filter_start = plugins.find('    @objc(createFilterPredicate)')
filter_end = plugins.find('    @objc(databaseSelection)', filter_start)
require(min(helpers_start, note_start, note_end, filter_start, filter_end) >= 0,
        'the upgrade, HorosStudyNote or -createFilterPredicate are not where this test reads them')

# -createFilterPredicate hands the search to IsiXDatabase's StudySearchRules.
DOUBLES = r'''
import AppKit
import CoreData
import IsiXDatabase

let NSAlertDefaultReturn = 1
let NSAlertAlternateReturn = 0
var alerts: [String] = []
var logged: [String] = []

// Nitrogen's: the block on the context's queue; directly without a queue.
func N2ManagedObjectContextPerformAndWait(_ context: NSManagedObjectContext?, _ block: () -> Void) {
    guard let context, context.concurrencyType != .confinementConcurrencyType else { block(); return }
    context.performAndWait(block)
}

// The guards of HorosObjCException+Guards.swift, running each body.
enum HorosObjCException {
    @discardableResult
    static func caught(_ body: () -> Void) -> NSException? { body(); return nil }
    static func caught(_ body: () -> Void, catch handler: (NSException) -> Void) { body() }
    @discardableResult
    static func logged(_ function: String, stack: Bool = false, _ body: () -> Void) -> Bool { body(); return false }
    @discardableResult
    static func synchronized<T>(_ object: AnyObject?, _ body: () -> T) -> T { body() }
    @discardableResult
    static func raisingToCaller<T>(_ body: () -> T) -> T { body() }
    static func throwing<T, Failure: Error>(_ failure: (NSException) -> Failure, _ body: () throws -> T) throws -> T { try body() }
}

enum DicomDatabaseObjC {
    static func attempt(_ body: () -> Void) -> NSException? { body(); return nil }
    static func log(_ exception: NSException, stack: Bool, _ function: String) { logged.append("\(exception)") }
    static func logError(_ message: String?, _ function: String) { logged.append(message ?? "") }
    static func arg(_ object: Any?) -> CVarArg { return (object as? NSObject) ?? ("(null)" as NSString) }
    static func isEqual(_ string: String?, _ other: String?) -> Bool {
        guard let string, let other else { return false }
        return (string as NSString).isEqual(to: other)
    }
    static func appending(_ path: String?, _ component: String) -> String? { return (path as NSString?)?.appendingPathComponent(component) }
    static func fileExists(_ path: String?) -> Bool { return path.map { FileManager.default.fileExists(atPath: $0) } ?? false }
    static func set(_ object: AnyObject?, _ key: String) -> NSSet? { return object?.value(forKey: key) as? NSSet }
}

enum HorosAlertPanel {
    static let defaultResponse = 1
    static let alternateResponse = 0
    static let otherResponse = -1
    @discardableResult
    static func run(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        alerts.append(message)
        return NSAlertDefaultReturn
    }
}

/// The window of the progress; tests/test-database-opening-upgrade.py is about it.
final class ThreadModalForWindowController: Sendable {
    let window: NSWindow? = nil
    init(thread: Thread, window: NSWindow?) {}
    func invalidate() {}
    func serve(during work: @escaping () -> Void) {
        nonisolated(unsafe) let work = work
        let ended = DispatchSemaphore(value: 0)
        Thread { work(); ended.signal() }.start()
        ended.wait()
    }
}

extension Thread {
    func modalForWindowController() -> ThreadModalForWindowController? { return nil }
    func enterOperation() {}
    func exitOperation() {}
    var status: String? { get { nil } set {} }
    var progress: CGFloat { get { 0 } set {} }
}

extension NSException {
    @discardableResult func printStackTrace() -> String { return "" }
}

let CurrentDatabaseVersion = "VERSION"

/// The database around -upgradeSqlFileFromModelVersion:.
final class DicomDatabase: NSObject {
    var baseDirPath: String!
    var sqlFilePath: String!
    var managedObjectModel: NSManagedObjectModel!
    var rebuilt = false
    init(base: String, model: NSManagedObjectModel) {
        baseDirPath = base
        sqlFilePath = (base as NSString).appendingPathComponent("Database.sql")
        managedObjectModel = model
    }
    func loadingFilePath() -> String? { return nil }
    func modelVersionFilePath() -> String! { return (baseDirPath as NSString).appendingPathComponent("DB_VERSION") }
    func rebuildAllowed() -> Bool { return true }
    func rebuild(_ complete: Bool) { rebuilt = true }
    func upgradeSqlFile(fromModelVersion version: String!) -> Bool {
        return DatabaseModelUpgrade(database: self, processGraph: ProcessGraph()).run(fromModelVersion: version)
    }
}

final class ProcessGraph {
    static let process = ProcessGraph()
    var preferences: UserDefaults { .standard }
}

final class BrowserFixture: NSObject {
    var horos_searchString: String?
    var horos_searchType = 0
    func patientsnamePredicate(_ s: String!) -> NSPredicate! { return NSPredicate(format: "name CONTAINS[cd] %@", s) }
FILTER
}
'''

DRIVER = r'''
import AppKit
import CoreData
import IsiXDatabase

func emit(_ key: String, _ value: String) { print("\(key)\t\(value)") }

let arguments = CommandLine.arguments
let current = NSManagedObjectModel(contentsOf: URL(fileURLWithPath: arguments[1]))!
let former = NSManagedObjectModel(contentsOf: URL(fileURLWithPath: arguments[2]))!
let folder = arguments[3]

// --- 1. the models ----------------------------------------------------------
func describe(_ p: NSPropertyDescription) -> String {
    var s = "\(p.name) optional=\(p.isOptional) transient=\(p.isTransient) indexed=\(p.isIndexed)"
    if let a = p as? NSAttributeDescription { s += " type=\(a.attributeType.rawValue) default=\(String(describing: a.defaultValue))" }
    if let r = p as? NSRelationshipDescription {
        s += " to=\(r.destinationEntity?.name ?? "") inverse=\(r.inverseRelationship?.name ?? "") min=\(r.minCount) max=\(r.maxCount) delete=\(r.deleteRule.rawValue)"
    }
    return s
}
var added: [String] = [], lost: [String] = [], changed: [String] = []
for entity in current.entities {
    guard let before = former.entitiesByName[entity.name!] else { added.append(entity.name!); continue }
    if entity.managedObjectClassName != before.managedObjectClassName { changed.append("\(entity.name!) class") }
    for p in entity.properties {
        if let q = before.propertiesByName[p.name] {
            if describe(p) != describe(q) { changed.append("\(entity.name!).\(describe(p)) was \(describe(q))") }
        } else { added.append("\(entity.name!).\(describe(p))") }
    }
    for p in before.properties where entity.propertiesByName[p.name] == nil { lost.append("\(entity.name!).\(p.name)") }
    if entity.name != "Study" && entity.versionHash != before.versionHash { changed.append("\(entity.name!) version hash") }
}
for entity in former.entities where current.entitiesByName[entity.name!] == nil { lost.append(entity.name!) }
emit("model.added", added.sorted().joined(separator: ";"))
emit("model.lost", lost.sorted().joined(separator: ";"))
emit("model.changed", changed.sorted().joined(separator: ";"))

// --- 2. an index of 2.5, upgraded --------------------------------------------
func value(_ attribute: NSAttributeDescription, _ n: Int) -> Any? {
    switch attribute.attributeType {
    case .stringAttributeType: return "\(attribute.entity.name!).\(attribute.name).\(n) é"
    case .integer16AttributeType, .integer32AttributeType, .integer64AttributeType: return NSNumber(value: n + 2)
    case .booleanAttributeType: return NSNumber(value: n % 2 == 0)
    case .floatAttributeType, .doubleAttributeType: return NSNumber(value: Double(n) + 0.5)
    case .dateAttributeType: return Date(timeIntervalSinceReferenceDate: 700_000_000 + Double(n))
    case .binaryDataAttributeType: return Data([UInt8(n), 1, 2, 3])
    default: return nil
    }
}
func fill(_ object: NSManagedObject, _ n: Int) {
    for (name, attribute) in object.entity.attributesByName where !attribute.isTransient {
        object.setValue(value(attribute, n), forKey: name)
    }
}

let base = (folder as NSString).appendingPathComponent("Horos Data")
try! FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
let indexURL = URL(fileURLWithPath: (base as NSString).appendingPathComponent("Database.sql"))
var originals: [String: [String: Any]] = [:] // study UID -> attributes, series and images
do {
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: former)
    let store = try! coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: indexURL,
                                                    options: [NSSQLitePragmasOption: ["journal_mode": "delete"]])
    let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
    context.persistentStoreCoordinator = coordinator
    context.performAndWait {
        var studies: [NSManagedObject] = []
        for n in 0..<3 {
            let study = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context)
            fill(study, n)
            study.setValue("1.2.826.0.1.\(n)", forKey: "studyInstanceUID")
            study.setValue(NSNumber(value: n + 1), forKey: "stateText")
            for s in 0..<2 {
                let series = NSEntityDescription.insertNewObject(forEntityName: "Series", into: context)
                fill(series, 10 * n + s)
                series.setValue(study, forKey: "study")
                for i in 0..<2 {
                    let image = NSEntityDescription.insertNewObject(forEntityName: "Image", into: context)
                    fill(image, 100 * n + 10 * s + i)
                    image.setValue(series, forKey: "series")
                }
            }
            studies.append(study)
        }
        func album(_ name: String, _ members: [NSManagedObject], smart: String? = nil) {
            let a = NSEntityDescription.insertNewObject(forEntityName: "Album", into: context)
            a.setValue(name, forKey: "name")
            a.setValue(smart != nil, forKey: "smartAlbum")
            a.setValue(smart, forKey: "predicateString")
            a.mutableSetValue(forKey: "studies").addObjects(from: members)
        }
        album("Teaching", [studies[0], studies[1]])
        album("Same", [studies[0]])
        album("Same", [studies[2]])
        album("Today CT", [], smart: "(modality CONTAINS[cd] 'CT')")
        try! context.save()
        for study in studies {
            var entry: [String: Any] = [:]
            for name in study.entity.attributesByName.keys { entry[name] = study.value(forKey: name) ?? NSNull() }
            entry["~series"] = ((study.value(forKey: "series") as! NSSet).allObjects as! [NSManagedObject]).map { s -> String in
                let images = ((s.value(forKey: "images") as! NSSet).allObjects as! [NSManagedObject]).map { i in
                    i.entity.attributesByName.keys.filter { !ModelUpgradeRules.imageKeysLeftOut.contains($0) && !i.entity.attributesByName[$0]!.isTransient }
                        .sorted().map { "\($0)=\(i.value(forKey: $0) ?? "nil")" }.joined(separator: ",")
                }.sorted()
                return s.entity.attributesByName.keys.filter { !ModelUpgradeRules.seriesKeysLeftOut.contains($0) }.sorted()
                    .map { "\($0)=\(s.value(forKey: $0) ?? "nil")" }.joined(separator: ",") + images.joined(separator: "|")
            }.sorted()
            entry["~albums"] = ((study.value(forKey: "albums") as! NSSet).allObjects as! [NSManagedObject])
                .map { $0.value(forKey: "name") as! String }.sorted()
            originals[study.value(forKey: "studyInstanceUID") as! String] = entry
        }
    }
    try! coordinator.remove(store)
}

let database = DicomDatabase(base: base, model: current)
let upgraded = database.upgradeSqlFile(fromModelVersion: "2.5")
emit("upgrade.result", "\(upgraded)")
emit("upgrade.rebuilt", "\(database.rebuilt)")
emit("upgrade.alerts", alerts.joined(separator: ";"))
emit("upgrade.logged", logged.joined(separator: ";"))
emit("upgrade.files", ((try? FileManager.default.contentsOfDirectory(atPath: base)) ?? []).sorted().joined(separator: ","))

/// The index opened as the database opens it once upgraded: with the current
/// model, without any migration.
func open(_ model: NSManagedObjectModel) -> (NSPersistentStoreCoordinator, NSPersistentStore, NSManagedObjectContext)? {
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    guard let store = try? coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: indexURL,
                                                          options: [NSSQLitePragmasOption: ["journal_mode": "delete"]]) else { return nil }
    let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
    context.persistentStoreCoordinator = coordinator
    return (coordinator, store, context)
}
emit("open.former", open(former) == nil ? "refused" : "opened")
func studies(_ context: NSManagedObjectContext) -> [NSManagedObject] {
    let request = NSFetchRequest<NSManagedObject>(entityName: "Study")
    request.sortDescriptors = [NSSortDescriptor(key: "studyInstanceUID", ascending: true)]
    return try! context.fetch(request)
}
if let (coordinator, store, context) = open(current) {
    context.performAndWait {
        let found = studies(context)
        emit("upgraded.studies", "\(found.count)")
        var differences: [String] = []
        for study in found {
            guard let uid = study.value(forKey: "studyInstanceUID") as? String, let entry = originals[uid] else { differences.append("unknown study"); continue }
            for (name, before) in entry where !name.hasPrefix("~") {
                let after = study.value(forKey: name) ?? NSNull()
                if !(after as AnyObject).isEqual(before) { differences.append("\(uid).\(name): \(after) was \(before)") }
            }
            let series = ((study.value(forKey: "series") as! NSSet).allObjects as! [NSManagedObject]).map { s -> String in
                let images = ((s.value(forKey: "images") as! NSSet).allObjects as! [NSManagedObject]).map { i in
                    i.entity.attributesByName.keys.filter { !ModelUpgradeRules.imageKeysLeftOut.contains($0) && !i.entity.attributesByName[$0]!.isTransient }
                        .sorted().map { "\($0)=\(i.value(forKey: $0) ?? "nil")" }.joined(separator: ",")
                }.sorted()
                return s.entity.attributesByName.keys.filter { !ModelUpgradeRules.seriesKeysLeftOut.contains($0) }.sorted()
                    .map { "\($0)=\(s.value(forKey: $0) ?? "nil")" }.joined(separator: ",") + images.joined(separator: "|")
            }.sorted()
            if series != entry["~series"] as! [String] { differences.append("\(uid) series or images") }
            let albums = ((study.value(forKey: "albums") as! NSSet).allObjects as! [NSManagedObject]).map { $0.value(forKey: "name") as! String }.sorted()
            if albums != entry["~albums"] as! [String] { differences.append("\(uid) albums \(albums)") }
            if study.value(forKey: "note") != nil { differences.append("\(uid) has a note") }
        }
        emit("upgraded.differences", differences.joined(separator: ";"))
        let albums = try! context.fetch(NSFetchRequest<NSManagedObject>(entityName: "Album"))
        emit("upgraded.albums", albums.map { a -> String in
            let smart = (a.value(forKey: "smartAlbum") as! NSNumber).boolValue ? "*" + (a.value(forKey: "predicateString") as! String) : ""
            return "\(a.value(forKey: "name")!)\(smart)[\((a.value(forKey: "studies") as! NSSet).count)]"
        }.sorted().joined(separator: ","))

        // --- 3. the note, written and read back ---------------------------------
        let first = found[0], second = found[1]
        emit("note.empty", StudyNote.text(of: first).isEmpty ? "empty" : "not empty")
        emit("note.set", "\(StudyNote.setText("Follow-up in 6 months.\nCompare with the prior CT.", of: first))")
        emit("note.again", "\(StudyNote.setText("Follow-up in 6 months.\nCompare with the prior CT.", of: first))")
        StudyNote.setText("temporary", of: second)
        emit("note.blank", "\(StudyNote.setText("  \n\t ", of: second)) \(String(describing: second.value(forKey: "note")))")
        emit("note.line", StudyNote.singleLineText(of: first.value(forKey: "note") as? String) ?? "nil")
        try! context.save()
    }
    try! coordinator.remove(store)
} else {
    emit("upgraded.studies", "the upgraded index does not open with the current model")
}

if let (coordinator, store, context) = open(current) {
    context.performAndWait {
        let found = studies(context)
        emit("reopened.notes", found.map { StudyNote.text(of: $0).replacingOccurrences(of: "\n", with: "\\n") }.joined(separator: "|"))
        let browser = BrowserFixture()
        browser.horos_searchType = 7 // All Fields
        for term in ["prior ct", "Follow-up in"] {
            browser.horos_searchString = term
            let request = NSFetchRequest<NSManagedObject>(entityName: "Study")
            request.predicate = browser.createFilterPredicate()
            let hits = (try? context.fetch(request)) ?? []
            emit("search.\(term)", hits.map { $0.value(forKey: "studyInstanceUID") as! String }.joined(separator: ","))
        }
    }
    try! coordinator.remove(store)
}

// --- 4. the image of the toolbar item ------------------------------------------
emit("symbol", NSImage(systemSymbolName: "note.text", accessibilityDescription: nil) == nil ? "missing" : "present")
'''

# --- 5. the editor, over a database that changes contexts ----------------------
EDITOR_DOUBLES = r'''
import AppKit
import CoreData
import IsiXPreferences

public typealias DicomStudy = NSManagedObject
extension NSManagedObject {
    var studyInstanceUID: String! { value(forKey: "studyInstanceUID") as? String }
    var patientUID: String! { value(forKey: "patientUID") as? String }
    var name: String! { value(forKey: "name") as? String }
    var studyName: String! { value(forKey: "studyName") as? String }
}

class DicomDatabase: NSObject {
    var managedObjectContext: NSManagedObjectContext?
    var isReadOnly = false
    var diskIsFull = false
    func save(_ error: NSErrorPointer) -> Bool {
        if diskIsFull {
            error?.pointee = NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "The disk is full."])
            return false
        }
        do { try managedObjectContext?.save() } catch let e as NSError { error?.pointee = e; return false }
        return true
    }
}
final class RemoteDicomDatabase: DicomDatabase {
    var sent: [String] = []
    func object(_ object: NSManagedObject?, setValue value: Any?, forKey key: String?) {
        sent.append("\(object?.studyInstanceUID ?? "nil") \(key ?? "nil")=\(value ?? "nil")")
    }
    /// Whether the server is off: known later, once the value is what it was.
    var isOff = false
    func object(_ object: NSManagedObject?, setValue value: Any?, forKey key: String?, refused: @escaping @MainActor @Sendable (String) -> Void) {
        guard isOff, let object, let key else { return self.object(object, setValue: value, forKey: key) }
        nonisolated(unsafe) let row = object
        let former = row.committedValues(forKeys: [key])[key] as? String
        DispatchQueue.main.async {
            row.setValue(former, forKey: key)
            MainActor.assumeIsolated { refused("The server is off.") }
        }
    }
}
nonisolated(unsafe) var databases: [DicomDatabase] = []
func databaseFor(_ context: NSManagedObjectContext) -> DicomDatabase? { databases.first { $0.managedObjectContext === context } }

nonisolated(unsafe) var alerts: [String] = []
enum HorosAlertPanel {
    @discardableResult
    static func run(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        alerts.append(message)
        return 1
    }
}
enum HorosObjCException { static func perform(_ body: () -> Void) throws { body() } }
final class ProcessGraph {
    static let process = ProcessGraph()
    let preferences = UserDefaults(suiteName: "study-note-editor-test")!
}
struct SessionGraph { let processGraph = ProcessGraph.process }
struct BrowserStudyAnnotations { let processGraph: ProcessGraph; func reloadStudies() {} }
public class ViewerController: NSObject {
    let sessionGraph = SessionGraph()
    func currentStudy() -> DicomStudy? { nil }
}
'''

EDITOR_DRIVER = r'''
import AppKit
import CoreData

let model = NSManagedObjectModel(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))!
let folder = URL(fileURLWithPath: CommandLine.arguments[2])
func emit(_ key: String, _ value: Any) { print("editor.\(key)\t\(value)") }

func opened(_ name: String) -> NSManagedObjectContext {
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    _ = try! coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: folder.appendingPathComponent(name),
                                            options: [NSSQLitePragmasOption: ["journal_mode": "delete"]])
    return over(coordinator)
}
func over(_ coordinator: NSPersistentStoreCoordinator) -> NSManagedObjectContext {
    let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
    context.persistentStoreCoordinator = coordinator
    return context
}
/// An index with a study of each (UID, patient), in that order.
func index(_ name: String, _ studies: [(String, String)]) -> NSManagedObjectContext {
    let context = opened(name)
    for (uid, patient) in studies {
        let study = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context)
        study.setValue(uid, forKey: "studyInstanceUID")
        study.setValue(patient, forKey: "patientUID")
        try! context.save()
    }
    return context
}
func study(_ uid: String, _ patient: String, in database: DicomDatabase) -> NSManagedObject? {
    let request = NSFetchRequest<NSManagedObject>(entityName: "Study")
    request.predicate = NSPredicate(format: "studyInstanceUID == %@ AND patientUID == %@", uid, patient)
    return try! database.managedObjectContext!.fetch(request).first
}
/// The notes of the saved index: a context of its own reads the file.
func notes(_ database: DicomDatabase) -> String {
    let request = NSFetchRequest<NSManagedObject>(entityName: "Study")
    let found = try! over(database.managedObjectContext!.persistentStoreCoordinator!).fetch(request)
    return found.compactMap { s in s.value(forKey: "note").map { "\(s.studyInstanceUID!)/\(s.patientUID!)=\($0)" } }.sorted().joined(separator: ",")
}

@MainActor final class Session {
    let editor: StudyNoteEditor, window: NSWindow
    var closed = false
    init(_ uid: String, _ patient: String, in database: DicomDatabase) {
        editor = StudyNoteEditor.showEditor(for: study(uid, patient, in: database)!)
        window = editor.window!
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.closed = true }
        }
    }
    var text: NSTextView { window.contentView!.subviews.lazy.compactMap { ($0 as? NSScrollView)?.documentView as? NSTextView }.first! }
    func type(_ string: String) { text.string = string }
    func save() { editor.perform(NSSelectorFromString("saveNote:"), with: nil) }
    /// What the close button does.
    func close() { if window.delegate?.windowShouldClose?(window) ?? true { window.close() } }
}

@MainActor func drive() {
    let local = DicomDatabase(), remote = RemoteDicomDatabase()
    databases = [local, remote]
    let two = [("1.1", "A"), ("1.1", "B"), ("1.2", "C")]

    // The database left for another one and shown again: a new context over the same index.
    var session: Session!
    autoreleasepool {
        local.managedObjectContext = index("local.sql", two)
        session = Session("1.1", "B", in: local)
        session.type("typed before")
        local.managedObjectContext = over(local.managedObjectContext!.persistentStoreCoordinator!)
    }
    session.save()
    emit("renewed", "\(notes(local)) closed=\(session.closed) alerts=\(alerts)")

    // The index rebuilt: another file, where the rows have other numbers.
    alerts = []
    autoreleasepool {
        session = Session("1.1", "A", in: local)
        session.type("typed over the former index")
        local.managedObjectContext = index("rebuilt.sql", [("9", "Z"), ("1.2", "C"), ("1.1", "B"), ("1.1", "A")])
    }
    let again = StudyNoteEditor.showEditor(for: study("1.1", "A", in: local)!)
    emit("again", again === session.editor)
    session.close()
    emit("rebuilt", "\(notes(local)) closed=\(session.closed) alerts=\(alerts)")
    if again !== session.editor { again.window?.close() }

    // A shared database: the note goes to the server with the row of the new index.
    alerts = []
    autoreleasepool {
        remote.managedObjectContext = index("shared.sql", two)
        session = Session("1.2", "C", in: remote)
        session.type("for the server")
        remote.managedObjectContext = index("shared-2.sql", [("9", "Z")] + two)
    }
    session.save()
    emit("shared", "\(remote.sent) closed=\(session.closed) alerts=\(alerts)")

    // The server is off: the window closed, and opens again with the text, which the next Save sends.
    alerts = []
    remote.sent = []
    remote.isOff = true
    func answered() { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    session = Session("1.1", "A", in: remote)
    session.type("typed in full")
    session.close()
    let closedFirst = session.closed && !session.window.isVisible && alerts.isEmpty
    answered()
    emit("off", "closed first=\(closedFirst) open=\(session.window.isVisible) text=\(session.text.string) alerts=\(alerts) note=\(study("1.1", "A", in: remote)?.value(forKey: "note") ?? "nil")")
    emit("off.same", StudyNoteEditor.showEditor(for: study("1.1", "A", in: remote)!) === session.editor)
    remote.isOff = false
    session.save()
    answered()
    emit("off.after", "\(remote.sent) open=\(session.window.isVisible) alerts=\(alerts.count)")

    // Opened again before the server is known to be off: what was typed in it since stays, and can be saved.
    remote.sent = []
    remote.isOff = true
    session = Session("1.1", "B", in: remote)
    session.type("first")
    session.save()
    let next = Session("1.1", "B", in: remote)
    next.type("first and more")
    answered()
    emit("off.meanwhile", "text=\(next.text.string) open=\(next.window.isVisible) former open=\(session.window.isVisible)")
    remote.isOff = false
    next.type("first")
    next.save()
    emit("off.meanwhile.after", "\(remote.sent) closed=\(next.closed)")

    // The disk is full: the window stays with the text, and the next Save writes it.
    alerts = []
    session = Session("1.2", "C", in: local)
    session.type("kept")
    local.diskIsFull = true
    session.save()
    emit("full.save", "text=\(session.text.string) closed=\(session.closed) alerts=\(alerts)")
    if !session.closed { session.close() }
    emit("full.close", "closed=\(session.closed) alerts=\(alerts.count) in memory=\(study("1.2", "C", in: local)?.value(forKey: "note") ?? "nil")")
    local.diskIsFull = false
    session.save()
    emit("full.after", "\(notes(local).contains("1.2/C=kept")) closed=\(session.closed)")

    // The study deleted, with a study of its UID of another patient left.
    alerts = []
    session = Session("1.1", "A", in: local)
    session.type("to be copied")
    local.managedObjectContext!.delete(study("1.1", "A", in: local)!)
    _ = local.save(nil)
    session.close()
    emit("deleted", "text=\(session.text.string) closed=\(session.closed) alerts=\(alerts) \(notes(local))")
    session.editor.perform(NSSelectorFromString("cancelNote:"), with: nil)
    emit("cancelled", "closed=\(session.closed) alerts=\(alerts.count)")

    // A note only read does not undo what was written elsewhere meanwhile, nor ask anything.
    alerts = []
    session = Session("1.1", "B", in: local)
    study("1.1", "B", in: local)!.setValue("from elsewhere", forKey: "note")
    session.close()
    emit("read", "\(study("1.1", "B", in: local)!.value(forKey: "note") ?? "nil") closed=\(session.closed) alerts=\(alerts)")

    // The application quits: saved without a question.
    session = Session("9", "Z", in: local)
    session.type("at quit")
    NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
    emit("quit", "\(notes(local).contains("9/Z=at quit")) closed=\(session.closed) alerts=\(alerts)")
}
_ = NSApplication.shared
MainActor.assumeIsolated { drive() }
'''

def shown_out_of_sight(source):
    '''The editor over the doubles, its windows transparent and without a saved frame.'''
    for former, new in (('DicomDatabase(for: ', 'databaseFor('),
                        ('        editor.showWindow(nil)', '        editor.window?.alphaValue = 0\n        editor.showWindow(nil)'),
                        ('        window.setFrameAutosaveName("HorosStudyNoteEditor")\n', '')):
        require(former in source, f'{former.strip()} is not in StudyNoteEditor.swift')
        source = source.replace(former, new)
    return source


results = {}
if not failures:
    with tempfile.TemporaryDirectory(prefix='horos-study-note-') as directory:
        directory = Path(directory)
        sdk = subprocess.run(['xcrun', '--sdk', 'macosx', '--show-sdk-path'], capture_output=True, text=True).stdout.strip()
        compiled = [subprocess.run(['xcrun', 'momc', f'--sdkroot={sdk}', '--macosx-deployment-target=26.0', str(source), str(directory)],
                                   capture_output=True, text=True) for source in (MODEL, FORMER)]
        momd = directory / 'OsiriXDB_DataModel.momd'
        mom = directory / 'OsiriXDB_Previous_DataModel2.5.mom'
        if any(c.returncode != 0 for c in compiled) or not momd.exists() or not mom.exists():
            failures.append('the models do not compile with momc:\n%s' % ''.join(c.stderr for c in compiled)[-1500:])
        else:
            helpers = upgrade_source[helpers_start:]
            (directory / 'doubles.swift').write_text(DOUBLES.replace('"VERSION"', '"%s"' % version.group(1))
                                                     .replace('FILTER', plugins[filter_start:filter_end]))
            (directory / 'upgrade.swift').write_text('import AppKit\nimport CoreData\nimport IsiXDatabase\nimport IsiXPreferences\n\n' + helpers)
            (directory / 'note.swift').write_text('import Foundation\nimport CoreData\n\n' + editor[note_start:note_end])
            (directory / 'main.swift').write_text(DRIVER)
            # Bundle.main of a tool is its folder: the former model is looked for there.
            binary = directory / 'study-note'
            built = subprocess.run(['xcrun', '--sdk', 'macosx', 'swiftc', '-suppress-warnings', '-o', str(binary),
                                    *module_flags('IsiXDatabase', directory / 'modules'),
                                    *(str(directory / f) for f in ('doubles.swift', 'upgrade.swift', 'note.swift', 'main.swift')),
                                    # The main-actor callbacks the upgrade uses.
                                    *([str(root / 'Horos/Sources/MainActorCallbacks.swift')]
                                      if (root / 'Horos/Sources/MainActorCallbacks.swift').exists() else [])],
                                   capture_output=True, text=True)
            if built.returncode != 0:
                failures.append('the upgrade and the note do not compile:\n%s' % built.stderr[-2500:])
            else:
                run = subprocess.run([str(binary), str(momd), str(mom), str(directory)], capture_output=True, text=True, cwd=directory)
                if run.returncode != 0:
                    failures.append('the driver failed: %s' % (run.stderr or run.stdout)[-1500:])
                for line in run.stdout.splitlines():
                    key, _, value = line.partition('\t')
                    results[key] = value
            (directory / 'editor').mkdir()
            (directory / 'editor/doubles.swift').write_text(EDITOR_DOUBLES)
            (directory / 'editor/editor.swift').write_text(shown_out_of_sight(editor))
            (directory / 'editor/main.swift').write_text(EDITOR_DRIVER)
            binary = directory / 'editor/study-note-editor'
            built = subprocess.run(['xcrun', '--sdk', 'macosx', 'swiftc', '-suppress-warnings', '-o', str(binary),
                                    *module_flags('IsiXPreferences', directory / 'preferences'),
                                    *(str(directory / 'editor' / f) for f in ('doubles.swift', 'editor.swift', 'main.swift'))],
                                   capture_output=True, text=True)
            if built.returncode != 0:
                failures.append('the editor does not compile:\n%s' % built.stderr[-2500:])
            else:
                run = subprocess.run([str(binary), str(momd), str(directory / 'editor')], capture_output=True, text=True, timeout=120)
                if run.returncode != 0:
                    failures.append('the driver of the editor failed: %s' % (run.stderr or run.stdout)[-1500:])
                for line in run.stdout.splitlines():
                    key, _, value = line.partition('\t')
                    results[key] = value

if results:
    expected = {
        'model.added': 'Study.note optional=true transient=false indexed=false type=700 default=nil',
        'model.lost': '',
        'model.changed': '',
        'upgrade.result': 'true',
        'upgrade.rebuilt': 'false',
        'upgrade.alerts': '',
        'upgrade.logged': '',
        'upgrade.files': 'DB_VERSION,Database-Old-PreviousVersion.sql,Database.sql',
        'open.former': 'refused',
        'upgraded.studies': '3',
        'upgraded.differences': '',
        'upgraded.albums': 'Same[1],Same[1],Teaching[2],Today CT*(modality CONTAINS[cd] \'CT\')[0]',
        'note.empty': 'empty',
        'note.set': 'true',
        'note.again': 'false',
        'note.blank': 'true nil',
        'note.line': 'Follow-up in 6 months. Compare with the prior CT.',
        'reopened.notes': 'Follow-up in 6 months.\\nCompare with the prior CT.||',
        'search.prior ct': '1.2.826.0.1.0',
        'search.Follow-up in': '1.2.826.0.1.0',
        'symbol': 'present',
        'editor.renewed': '1.1/B=typed before closed=true alerts=[]',
        'editor.again': 'true',
        'editor.rebuilt': '1.1/A=typed over the former index closed=true alerts=[]',
        'editor.shared': '["1.2 note=for the server"] closed=true alerts=[]',
        'editor.off': 'closed first=true open=true text=typed in full alerts=["The note could not be saved: The server is off."] note=nil',
        'editor.off.same': 'true',
        'editor.off.after': '["1.1 note=typed in full"] open=false alerts=1',
        'editor.off.meanwhile': 'text=first and more open=true former open=false',
        'editor.off.meanwhile.after': '["1.1 note=first"] closed=true',
        'editor.full.save': 'text=kept closed=false alerts=["The note could not be saved: The disk is full."]',
        'editor.full.close': 'closed=false alerts=2 in memory=nil',
        'editor.full.after': 'true closed=true',
        'editor.deleted': 'text=to be copied closed=false alerts=["The note could not be saved: The study is no longer in the database."] 1.2/C=kept',
        'editor.cancelled': 'closed=true alerts=1',
        'editor.read': 'from elsewhere closed=true alerts=[]',
        'editor.quit': 'true closed=true alerts=[]',
    }
    for key, want in expected.items():
        if results.get(key) != want:
            failures.append('%s: %r, expected %r' % (key, results.get(key), want))

if failures:
    print('FAIL: ' + '\n'.join(failures))
    sys.exit(1)
print('PASS: model 2.6 is 2.5 plus Study.note; a real 2.5 index is upgraded with its studies, series, images and albums and '
      'no note; the note is saved, read back after reopening, cleared when blank and found by All Fields; toolbar, menu, '
      'column, shared key and version in place; the editor saves in the study its database has now, and keeps the text it cannot save')
