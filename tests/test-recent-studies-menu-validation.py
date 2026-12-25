#!/usr/bin/env python3
"""Recent Studies offers only studies that are still in the database, the last item included.

A study deleted after it was opened stays in the menu until the menu is built
again: its item is disabled when the menu opens. AppKit asks for the items one at
a time and gives each the answer it gets, so an item disabled while another is
asked about is enabled again by its own answer. Chosen all the same, as a plug-in
may through the application controller, a study that is gone closes no viewer.

This runs the application's own code over a real menu and a Core Data store in
memory, with stand-ins for the database window, the viewers and the beep.

    python3 tests/test-recent-studies-menu-validation.py [--source ApplicationMenus.swift]
"""
import argparse
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
import private_tmpdir  # noqa: F401,E402

parser = argparse.ArgumentParser()
parser.add_argument('--source', type=Path, default=root / 'Horos/Sources/ApplicationMenus.swift')
menus = parser.parse_args().source.read_text(encoding='utf-8')


def method(signature):
    start = menus.index(signature)
    return menus[start:menus.index('\n    }\n', start) + 7]


viewers = method('    private func displayedViewers()')
# From the opening of a recent study on: the opening, the menu and its validation.
following = method('    private func followShownDatabase()')
recent = menus[menus.index(following) + len(following):]

main = r'''
import AppKit
import CoreData

final class DicomStudy: NSManagedObject {
    @NSManaged var name: String?
    @NSManaged var date: Date?
    @NSManaged var studyName: String?
    @NSManaged var modality: String?
}
extension UserDefaults { static func dateTimeFormatter() -> DateFormatter { DateFormatter() } }

@MainActor final class DicomDatabase {
    let baseDirPath: String! = "/Database"
    let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
    init() {
        let entity = NSEntityDescription()
        entity.name = "Study"
        entity.managedObjectClassName = NSStringFromClass(DicomStudy.self)
        entity.properties = [("name", NSAttributeType.stringAttributeType), ("date", .dateAttributeType),
                             ("studyName", .stringAttributeType), ("modality", .stringAttributeType)].map {
            let attribute = NSAttributeDescription()
            attribute.name = $0.0
            attribute.attributeType = $0.1
            attribute.isOptional = true
            return attribute
        }
        let model = NSManagedObjectModel()
        model.entities = [entity]
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        _ = try! coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
        context.persistentStoreCoordinator = coordinator
    }
    func add(_ name: String) -> DicomStudy {
        let study = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context) as! DicomStudy
        study.name = name
        try! context.save()
        return study
    }
    /// As N2ManagedDatabase: by the ID, or by its URI.
    func object(withID identifier: Any!) -> Any! {
        let id = identifier as? NSManagedObjectID ?? (identifier as? String).flatMap { URL(string: $0) }
            .flatMap { context.persistentStoreCoordinator!.managedObjectID(forURIRepresentation: $0) }
        return id.flatMap { try? context.existingObject(with: $0) }
    }
}

/// What the application did, in order.
var record: [String] = []
@MainActor enum NSSound { static func beep() { record.append("beep") } }
@MainActor enum ViewerUnstoredROIs {
    static func allowsLeaving(_ viewers: [ViewerController]) -> Bool { record.append("ask"); return true }
}
@MainActor final class ViewerController {
    static var displayed: [ViewerController] = []
    let study: DicomStudy
    init(_ study: DicomStudy) { self.study = study }
    func currentStudy() -> DicomStudy! { study }
    static func getDisplayed2DViewers() -> [Any]! { displayed }
    static func closeAllWindows() { record.append("close"); displayed = [] }
}
@MainActor final class Browser {
    func selectAlbum(withName name: String) { record.append("album " + name) }
    func selectThisStudy(_ study: DicomStudy) -> Bool { record.append("select " + study.name!); return true }
    func databaseOpenStudy(_ study: DicomStudy) { record.append("open " + study.name!) }
}
@MainActor final class ProcessGraph {
    struct Registry { var displayedViewers: [ViewerController] }
    var viewerRegistry: Registry { Registry(displayedViewers: ViewerController.displayed) }
    var browserDatabase: DicomDatabase? = DicomDatabase()
    var currentBrowser: Browser? = Browser()
}

@MainActor final class ApplicationMenus: NSObject, NSMenuItemValidation {
    let processGraph = ProcessGraph()
    let menu = NSMenu(title: "Recent Studies")
    func recentStudiesMenu() -> NSMenu? { menu }
    var recentStudies = RecentStudies()
''' + viewers + recent + r'''

_ = NSApplication.shared
var failures: [String] = []

/// A menu of the studies `names`, the latest first, once `deleted` were deleted and with `shown` in a viewer.
@MainActor func menus(_ names: [String], deleted: [String], shown: [String], saved: Bool = true) -> ApplicationMenus {
    let menus = ApplicationMenus()
    let database = menus.processGraph.browserDatabase!
    let studies = names.map { database.add($0) }
    for study in studies.reversed() {
        menus.recentStudies.add(study: study.objectID.uriRepresentation().absoluteString, database: database.baseDirPath, album: "Album", limit: 10)
    }
    menus.buildRecentStudiesMenu()
    ViewerController.displayed = studies.filter { shown.contains($0.name!) }.map { ViewerController($0) }
    for study in studies where deleted.contains(study.name!) { database.context.delete(study) }
    if saved { try! database.context.save() }
    record = []
    return menus
}

/// The items as the open menu shows them: + enabled, - disabled, * checked.
@MainActor func items(_ menus: ApplicationMenus) -> String {
    menus.menu.update()
    return menus.menu.items.map { ($0.isEnabled ? "+" : "-") + $0.title + ($0.state == .on ? "*" : "") }.joined(separator: " ")
}

@MainActor func check(_ found: String, _ expected: String, _ what: String) {
    if found != expected { failures.append("\(what): \(found) instead of \(expected)") }
}

check(items(menus(["B", "A"], deleted: ["A"], shown: ["B"])), "+B* -A", "the last study deleted")
check(items(menus(["A"], deleted: ["A"], shown: [])), "-A", "the only study deleted")
check(items(menus(["A", "B"], deleted: ["A"], shown: [])), "-A +B", "the first study deleted")
check(items(menus(["B", "A"], deleted: ["A"], shown: ["B"], saved: false)), "+B* -A", "a deletion not saved yet")
check(items(menus(["C", "B", "A"], deleted: [], shown: ["C", "A"])), "+C* +B +A*", "nothing deleted")

let gone = menus(["B", "A"], deleted: ["A"], shown: ["B"])
gone.loadRecentStudy(gone.menu.items.last)
check(record.joined(separator: ", "), "beep", "a deleted study chosen")
check(items(gone), "+B*", "the menu after a deleted study was chosen")

let there = menus(["B", "A"], deleted: [], shown: ["B"])
there.loadRecentStudy(there.menu.items.last)
check(record.joined(separator: ", "), "ask, close, album Album, select A, open A", "a study of the database chosen")

for failure in failures { print("FAIL: " + failure) }
if !failures.isEmpty { exit(1) }
print("PASS: Recent Studies disables every deleted study, checks the ones on screen, and closes no viewer for a study that is gone")
'''

with tempfile.TemporaryDirectory() as folder:
    source = Path(folder, 'main.swift')
    source.write_text(main, encoding='utf-8')
    subprocess.run(['swiftc', '-swift-version', '6', '-o', f'{folder}/probe',
                    str(root / 'Modules/IsiXDatabase/Sources/RecentStudies.swift'), str(source)], check=True, timeout=600)
    raise SystemExit(subprocess.run([f'{folder}/probe'], timeout=120).returncode)
