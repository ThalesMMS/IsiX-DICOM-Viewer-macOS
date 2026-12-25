#!/usr/bin/env python3
"""Plugins read both studies of the database that share a Study Instance UID.

The database keeps a study of each patient when files of one DICOM study name
different patients: an identity corrected at the source, or an anonymized copy
that kept its UIDs. A plugin that asks for the series of that UID, or sends the
study by it, must get the series and the files of both; a study alone keeps its
series and their order, and a file is sent once.

A plugin that asks by the record it was given - series(of:) and images(of:) -
gets that study's alone, with every part the database keeps of one series, and
a selection of both studies gives both. The studies of the series selected, in
both forms of selectedStudies(), are those the series belong to, not the first
one with their UID. dcmtag2table, whose own choice of files
and table are compiled in too, writes the patient of the anonymized copy when
the copy is what the user selected, with the original beside it.

IsiX Backup, with its own catalog, engine and report, sends the files of the
study chosen when its anonymized copy is in the database too, and those of the
copy when that is the one chosen; of both in one run it sends the first added,
also when that one got a file later,
and the report names the other and says why. The parts of an exam that came with
two patient names go together, and a study alone is sent as before.

The echoes the database keeps apart of one DICOM series are series with one UID.
Each has a key of its own, which opens that one, opens them together in the order
asked and gives its images alone; the UID of all of them opens none, and says why,
as does one that an exam shares with its copy. Two of them selected are two.
A plugin that does not declare database.series, and so cannot name one, gets
the DICOM series once, with the images of every part counted: read by UID, the
images of a study are then read once.

Images sent by SOP Instance UID are searched for together, 500 at a time, as each
search reads the whole table; the files, their order and what is not found are
those of a search for each.

A plugin's database follows the one selected in Sources; pinned(), it is refused
as changed while another one is selected, and reads again once its own is back.

The members of IsiXDatabaseAdapter and IsiXNetworkAdapter that read the
database are taken from the checkout as they are and compiled with the kit's
own sources, over a Core Data store with the attributes they read.
"""
from pathlib import Path
import importlib.util
import struct
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs

root = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('swift_idiom_indicator', root / 'tools/swift-idiom-indicator.py')
indicator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(indicator)


def member(source, signature):
    at = source.index(signature)
    code = indicator.swift_code(source)
    depth, index = 0, code.index('{', at)
    while True:
        depth += {'{': 1, '}': -1}.get(code[index], 0)
        index += 1
        if depth == 0:
            return source[at:index]


adapter = (root / 'Horos/Sources/IsiXDatabaseAdapter.swift').read_text(encoding='utf-8')
imaging = (root / 'Modules/IsiXImaging/Sources/ViewerOpening/ViewerOpeningRules.swift').read_text(encoding='utf-8')
network = (root / 'Horos/Sources/IsiXNetworkAdapter.swift').read_text(encoding='utf-8')
MEMBERS = '\n\n'.join([
    # The records and what fetches them, whole.
    adapter[adapter.index('    private static func comments('):adapter.index('    private static func album(')],
    adapter[adapter.index('    private func fetch('):adapter.index('    private func albumObjects(')],
    *(member(adapter, signature) for signature in (
        'func databaseInfo() throws', 'func databaseSelection() throws', 'func seriesRecords(inStudy', 'func seriesRecords(of study: IsiXStudy',
        'private static func seriesRecords(of', 'func images(inSeries', 'func images(of series: IsiXSeries',
        'private static func images(of', 'func images(withSOPInstanceUID uid', 'func images(withSOPInstanceUIDs', 'func selectedStudies() async')),
    member(network, 'private func databaseFilePaths('),
    # A stand-in window opens nothing: the calls end where the viewer it gives is wrapped.
    *(member(adapter, signature).replace('''let adapter = IsiXViewerAdapter(viewer: viewer, identities: identities)
        return adapter.isOpen ? adapter : nil''', '_ = viewer\n        return nil') for signature in (
        'func openViewer(forSeries', 'func open4DViewer(forSeries')),
])
assert 'IsiXViewerAdapter' not in MEMBERS
# The error of sending turned off is its own; a node that refused every file is not one out of reach, or lost before it took a file.
for line in ('throw IsiXPluginError.sendingDisabled(NSLocalizedString("DICOM Sending is not activated.',
             'if sent == 0, !store.openedAssociation || !store.report.lastFailureIsFileLevel, let reason { throw IsiXPluginError.networkFailure(reason) }'):
    if network.count(line) != 1:
        sys.exit(f'FAIL: IsiXNetworkAdapter.swift no longer has "{line}"')
tags = (root / 'Plugins/BuiltIn/Dcmtag2table/Sources/Dcmtag2tablePlugin.swift').read_text(encoding='utf-8')


def dicom(study, series, instance, patient):
    """An Explicit VR Little Endian file with the identifiers and the patient."""
    def element(group, number, vr, value):
        data = value.encode() if isinstance(value, str) else value
        data += b'\0' * (len(data) % 2) if vr in ('UI', 'OB') else b' ' * (len(data) % 2)
        length = struct.pack('<HI', 0, len(data)) if vr == 'OB' else struct.pack('<H', len(data))
        return struct.pack('<HH', group, number) + vr.encode() + length + data

    meta = (element(2, 1, 'OB', b'\0\1') + element(2, 2, 'UI', '1.2.840.10008.5.1.4.1.1.7')
            + element(2, 3, 'UI', f'{series}.{instance}') + element(2, 0x10, 'UI', '1.2.840.10008.1.2.1'))
    return (b'\0' * 128 + b'DICM' + element(2, 0, 'UL', struct.pack('<I', len(meta))) + meta
            + element(8, 0x18, 'UI', f'{series}.{instance}') + element(8, 0x60, 'CS', 'OT')
            + element(0x10, 0x10, 'PN', patient) + element(0x10, 0x20, 'LO', patient)
            + element(0x20, 0x0d, 'UI', study) + element(0x20, 0x0e, 'UI', series) + element(0x20, 0x13, 'IS', str(instance)))


STANDINS = r'''
import AppKit
import CoreData
import os

let DicomDatabaseStudyEntityName = "Study", DicomDatabaseSeriesEntityName = "Series", DicomDatabaseImageEntityName = "Image"

enum PluginDatabaseEdits { static let commentKeys = ["comment"] }

@objc(DicomStudy) final class DicomStudy: NSManagedObject {
    @NSManaged var studyInstanceUID: String?, patientID: String?, name: String?, studyName: String?, modality: String?
    @NSManaged var accessionNumber: String?, id: String?, patientSex: String?, referringPhysician: String?
    @NSManaged var performingPhysician: String?, institutionName: String?, reportURL: String?, comment: String?
    @NSManaged var date: Date?, dateOfBirth: Date?, dateAdded: Date?
    @NSManaged var numberOfImages: NSNumber?, stateText: NSNumber?, lockedStudy: NSNumber?
    @NSManaged var series: NSSet?
    func noFiles() -> NSNumber? { numberOfImages }
}

@objc(DicomSeries) final class DicomSeries: NSManagedObject {
    @NSManaged var seriesDICOMUID: String?, seriesInstanceUID: String?, seriesDescription: String?, name: String?
    @NSManaged var modality: String?, seriesSOPClassUID: String?, comment: String?
    @NSManaged var date: Date?
    @NSManaged var id: NSNumber?, numberOfImages: NSNumber?, stateText: NSNumber?
    @NSManaged var study: DicomStudy?
    @NSManaged var images: NSSet?
    func noFiles() -> NSNumber? { numberOfImages }
    func sortDescriptorsForImages() -> [Any]! {
        [NSSortDescriptor(key: "instanceNumber", ascending: true), NSSortDescriptor(key: "frameID", ascending: true)]
    }
    static func fileByFile(_ images: [Any]?) -> [Any]? { images }
}

@objc(DicomImage) final class DicomImage: NSManagedObject {
    @NSManaged var sop: String?, path: String?, modality: String?, comment: String?
    @NSManaged var date: Date?
    @NSManaged var instanceNumber: NSNumber?, frameID: NSNumber?, numberOfFrames: NSNumber?, sliceLocation: NSNumber?
    @NSManaged var series: DicomSeries?
    func sopInstanceUID() -> String? { sop }
    func completePath() -> String? { path }
    func width() -> NSNumber? { 4 }
    func height() -> NSNumber? { 4 }
    func isKeyImage() -> NSNumber? { false }
    @NSManaged var compressedSopInstanceUID: Data?
    static func sopInstanceUIDEncode(_ uid: String!) -> Data! { Data(uid.utf8) }
}

@MainActor final class DicomDatabase {
    let managedObjectContext: NSManagedObjectContext!
    let name: String!
    let baseDirPath: String!

    init(_ folder: String, name: String = "Main") throws {
        self.name = name
        baseDirPath = folder + "/" + name
        func entity(_ name: String, _ type: AnyClass, strings: [String], dates: [String], numbers: [String]) -> NSEntityDescription {
            let entity = NSEntityDescription()
            entity.name = name
            entity.managedObjectClassName = NSStringFromClass(type)
            entity.properties = [(strings, NSAttributeType.stringAttributeType), (dates, .dateAttributeType),
                                 (numbers, .integer64AttributeType)].flatMap { names, type in
                names.map { let a = NSAttributeDescription(); a.name = $0; a.attributeType = type; a.isOptional = true; return a }
            }
            return entity
        }
        let study = entity("Study", DicomStudy.self, strings: ["studyInstanceUID", "patientID", "name", "studyName", "modality",
            "accessionNumber", "id", "patientSex", "referringPhysician", "performingPhysician", "institutionName", "reportURL", "comment"],
            dates: ["date", "dateOfBirth", "dateAdded"], numbers: ["numberOfImages", "stateText", "lockedStudy"])
        let series = entity("Series", DicomSeries.self, strings: ["seriesDICOMUID", "seriesInstanceUID", "seriesDescription", "name",
            "modality", "seriesSOPClassUID", "comment"], dates: ["date"], numbers: ["id", "numberOfImages", "stateText"])
        let image = entity("Image", DicomImage.self, strings: ["sop", "path", "modality", "comment"], dates: ["date"],
            numbers: ["instanceNumber", "frameID", "numberOfFrames", "sliceLocation"])
        let encoded = NSAttributeDescription()
        encoded.name = "compressedSopInstanceUID"; encoded.attributeType = .binaryDataAttributeType; encoded.isOptional = true
        image.properties.append(encoded)
        func relate(_ one: NSEntityDescription, _ many: String, _ other: NSEntityDescription, _ inverse: String) {
            let to = NSRelationshipDescription(), back = NSRelationshipDescription()
            to.name = many; to.destinationEntity = other; to.maxCount = 0; to.inverseRelationship = back; to.isOptional = true
            back.name = inverse; back.destinationEntity = one; back.maxCount = 1; back.inverseRelationship = to; back.isOptional = true
            one.properties.append(to); other.properties.append(back)
        }
        relate(study, "series", series, "study")
        relate(series, "images", image, "series")
        let model = NSManagedObjectModel()
        model.entities = [study, series, image]
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil,
                                           at: URL(fileURLWithPath: folder + "/\(UUID().uuidString).sql"), options: nil)
        managedObjectContext = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        managedObjectContext.persistentStoreCoordinator = coordinator
    }

    /// How many times each entity was searched.
    var searches: [String: Int] = [:]

    func objects(forEntity name: String, predicate: NSPredicate) throws -> NSArray? {
        searches[name, default: 0] += 1
        let request = NSFetchRequest<NSManagedObject>(entityName: name)
        request.predicate = predicate
        return try managedObjectContext.fetch(request) as NSArray
    }

    // MARK: rows

    func study(_ uid: String, _ patient: String) -> DicomStudy {
        let study = NSEntityDescription.insertNewObject(forEntityName: "Study", into: managedObjectContext) as! DicomStudy
        study.studyInstanceUID = uid; study.name = patient; study.patientID = patient
        return study
    }

    /// A series whose files are named after the patient, one image per file.
    @discardableResult
    func series(_ study: DicomStudy, _ uid: String, _ number: Int, images: [Int], frames: Int = 1, in folder: String = "") -> DicomSeries {
        let series = NSEntityDescription.insertNewObject(forEntityName: "Series", into: managedObjectContext) as! DicomSeries
        series.study = study; series.seriesDICOMUID = uid; series.id = NSNumber(value: number)
        series.numberOfImages = NSNumber(value: images.count * frames)
        for instance in images {
            for frame in 0..<frames {
                let image = NSEntityDescription.insertNewObject(forEntityName: "Image", into: managedObjectContext) as! DicomImage
                image.series = series; image.sop = "\(uid).\(instance)"; image.compressedSopInstanceUID = Data(image.sop!.utf8); image.path = "\(folder)/\(study.name!)/\(uid).\(instance)"
                image.instanceNumber = NSNumber(value: instance); image.frameID = NSNumber(value: frame)
                image.numberOfFrames = NSNumber(value: frames)
            }
        }
        return series
    }
}

/// What the database window has selected.
@MainActor final class BrowserDatabaseSource {
    static let process = BrowserDatabaseSource()
    var selected: [Any] = []
    var defaultDatabase: DicomDatabase?
    var processGraph: BrowserDatabaseSource { self }
    var currentBrowser: BrowserDatabaseSource? { self }
    func databaseSelection() -> [Any]? { selected }

    /// What the window was asked to open: a series, or series together.
    var opened: [[DicomSeries]] = []
    var viewerOpener: BrowserDatabaseSource { self }
    func childrenArray(_ series: DicomSeries) -> [Any]? { [series] + (series.images?.allObjects ?? []) }
    func loadSeries(_ series: DicomSeries, _ viewer: Any?, _ first: Bool, keyImagesOnly: Bool) -> Any? { opened.append([series]); return series }
    func openViewer(_ lists: [[Any]], movie: Bool, viewer: Any?, keyImagesOnly: Bool) -> Any? {
        opened.append(lists.map { $0[0] as! DicomSeries })
        return lists
    }
    func tileOrShowViewers() {}
}
enum BrowserController { @MainActor static var horos_dontShowOpenSubSeries = false }
let MAX4D = 500
@FOURD@

@MainActor final class Adapter {
    var held: DicomDatabase
    init(_ database: DicomDatabase) { held = database }
    func database() throws -> DicomDatabase { held }

@MEMBERS@

    func paths(_ request: IsiXSendRequest) throws -> [String] { try databaseFilePaths(for: request) }

    /// The search by UID, the criterion used here, by name.
    func studies(matching query: IsiXStudyQuery) throws -> [IsiXStudy] {
        try fetchStudies(query.studyInstanceUID!).compactMap(Self.study).sorted { $0.patientName! < $1.patientName! }
    }
}

/// The rest of the host, which nothing here asks for.
extension Adapter: IsiXHostBackend, IsiXDatabaseBackend {
    private func none<T>() throws -> T { throw IsiXPluginError.noDatabase }
    func frontmostViewer() -> (any IsiXViewerBackend)? { nil }
    func openViewers() -> [any IsiXViewerBackend] { [] }
    func viewer(withID id: IsiXViewerID) -> (any IsiXViewerBackend)? { nil }
    func parentWindow(forViewer id: IsiXViewerID?) -> NSWindow? { nil }
    func study(withInstanceUID uid: String) async throws -> IsiXStudy? { try none() }
    func series(inStudy studyInstanceUID: String) async throws -> [IsiXSeries] { try seriesRecords(inStudy: studyInstanceUID) }
    func importFiles(at urls: [URL]) async throws -> IsiXImportResult { try none() }
    func commandsDidChange() {}
    func seriesRecord(withInstanceUID uid: String) throws -> IsiXSeries? { try none() }
    func updateStudy(_ studyInstanceUID: String, _ update: IsiXStudyUpdate) throws -> IsiXStudy { try none() }
    func updateSeries(_ seriesInstanceUID: String, _ update: IsiXSeriesUpdate) throws -> IsiXSeries { try none() }
    func updateImage(_ sopInstanceUID: String, frame: Int, _ update: IsiXImageUpdate) throws -> IsiXDatabaseImage { try none() }
    func albums() throws -> [IsiXAlbum] { try none() }
    func studies(inAlbum name: String) throws -> [IsiXStudy] { try none() }
    func createAlbum(named name: String) throws -> IsiXAlbum { try none() }
    func addStudies(_ studyInstanceUIDs: [String], toAlbum name: String) throws { throw IsiXPluginError.noDatabase }
    func removeStudies(_ studyInstanceUIDs: [String], fromAlbum name: String) throws { throw IsiXPluginError.noDatabase }
    func importFilesNow(at urls: [URL]) throws -> IsiXImportResult { try none() }
    func writeDerivedSeriesNow(_ request: IsiXDerivedSeriesRequest) throws -> [URL] { try none() }
}

@TAGERROR@
'''

DRIVER = r'''
import Foundation
import os

/// A destination that keeps one file per SOP Instance UID and counts them. The
/// files are named after their patient, and their UID after the series and study.
actor Node: BackupTransport {
    /// The files accepted, as patient/UID, in order.
    private(set) var sent: [String] = []
    private let refuses: Bool
    init(refuses: Bool = false) { self.refuses = refuses }

    func send(_ request: SendRequest, to nodeID: String) async throws -> SendOutcome {
        let files = request.files.map { $0.pathComponents.suffix(2).joined(separator: "/") }.sorted { $0.split(separator: "/")[1] < $1.split(separator: "/")[1] }
        sent += refuses ? files.dropLast() : files
        return SendOutcome(sent: files.count - (refuses ? 1 : 0), failed: refuses ? 1 : 0)
    }
    func findStudies(studyInstanceUID: String, on nodeID: String) async throws -> [QueryMatch] { [] }
    func findSeries(studyInstanceUID: String, on nodeID: String) async throws -> [QueryMatch] {
        let held = Set(sent.map { String($0.split(separator: "/")[1]) }.filter { $0.hasPrefix(studyInstanceUID + ".") })
        return Dictionary(grouping: held) { $0.split(separator: ".").dropLast().joined(separator: ".") }.map {
            ["StudyInstanceUID": studyInstanceUID, "SeriesInstanceUID": $0.key, "NumberOfSeriesRelatedInstances": String($0.value.count)]
        }
    }
}

@main @MainActor struct Driver {
    static var failed = false
    static func check(_ ok: Bool, _ message: String) { if !ok { print("FAIL: " + message); failed = true } }

    static func main() async throws {
        L10n.configure(bundle: Bundle(path: CommandLine.arguments[2])!)
        try synchronousCalls()
        try imagesSentByUID()
        try seriesTheDatabaseSplit()
        try await seriesInOnePiece()
        try await studiesOfSelectedSeries()
        try await tablesOfDcmtag2table()
        try await backupOfStudiesWithOneUID()
        try await sendingTurnedOff()
        if !failed { print("ok") }
    }

    /// Every study would fail: IsiX Backup ends the run; a plugin that does not know of it is told a failure of the network.
    static func sendingTurnedOff() async throws {
        final class Off: IsiXNetworkBackend {
            func networkNodes() throws -> [IsiXDICOMNode] { [] }
            func send(_ request: IsiXSendRequest, toNode id: String) throws -> IsiXSendResult { throw IsiXPluginError.sendingDisabled("off") }
            func find(_ query: IsiXNetworkQuery, onNode id: String) throws -> [IsiXQueryMatch] { [] }
        }
        for (capabilities, told) in [([.networkSend], .networkFailure("off")), ([.networkSend, .networkDisabled], .sendingDisabled("off"))]
            as [(Set<IsiXCapability>, IsiXPluginError)] {
            let kit = IsiXNetwork(backend: Off(), capabilities: capabilities), request = IsiXSendRequest(studyInstanceUIDs: ["1"])
            do { let _: IsiXSendResult = try { () throws in try kit.send(request, to: "N") }(); check(false, "sent with sending off") } catch {
                check(error as? IsiXPluginError == told, "sending off, with \(capabilities): \(error)")
            }
            do { let _: IsiXSendResult = try await kit.send(request, to: "N"); check(false, "sent with sending off") } catch {
                check(error as? IsiXPluginError == told, "sending off, awaited, with \(capabilities): \(error)")
            }
            do { _ = try await KitBackupTransport(network: kit).send(SendRequest(studyInstanceUIDs: ["1"]), to: "N"); check(false, "sent with sending off") } catch {
                check((error as? BackupServiceError)?.stopsRun == capabilities.contains(.networkDisabled), "sending off, in IsiX Backup: \(error)")
            }
        }
    }

    /// Without database.series, a DICOM series the database split is one, as its UID reads it.
    static func seriesInOnePiece() async throws {
        let database = try DicomDatabase(CommandLine.arguments[1], name: "Clips")
        let exam = database.study("3.2", "CLIPS")
        for clip in 1...4 { database.series(exam, "3.2.1", 1, images: [clip], frames: 2) }
        database.series(exam, "3.2.2", 2, images: [1, 2])
        for study in [exam, database.study("3.2", "COPY")] { database.series(study, "3.2.3", 3, images: [1, 2]) }
        try database.managedObjectContext.save()
        for capabilities in [[.databaseRead], [.databaseRead, .databaseRecord]] as [Set<IsiXCapability>] {
            let kit = IsiXDatabase(host: Adapter(database), capabilities: capabilities, registry: nil)
            let series = try { () throws in try kit.series(inStudy: "3.2") }(), awaited = try await kit.series(inStudy: "3.2")
            // Those of the exam and of its copy are told apart by the record alone.
            let apart = capabilities.contains(.databaseRecord)
            check(series == awaited && series.map(\.seriesInstanceUID) == ["3.2.1", "3.2.2", "3.2.3"] + (apart ? ["3.2.3"] : []),
                  "the series in one piece: \(series.map(\.seriesInstanceUID))")
            check(series.map(\.imageCount) == (apart ? [8, 2, 2, 2] : [8, 2, 4]), "their images: \(series.map(\.imageCount))")
            check(series[0].databaseKey == nil && series[1].databaseKey != nil, "the key of a part names the whole series")
            for one in series {
                let images = try apart ? kit.images(of: one) : kit.images(inSeries: one.seriesInstanceUID)
                check(images.count == one.imageCount, "\(images.count) images of \(one.seriesInstanceUID), \(one.imageCount) counted")
            }
        }
    }

    /// 1,200 files and one of three frames, sent by their SOP Instance UIDs.
    static func imagesSentByUID() throws {
        let database = try DicomDatabase(CommandLine.arguments[1], name: "Sent"), adapter = Adapter(database)
        let study = database.study("5.1", "SENT")
        database.series(study, "5.1.1", 1, images: Array(1...1200))
        database.series(study, "5.1.2", 2, images: [1], frames: 3)
        try database.managedObjectContext.save()
        let uids = ["5.1.2.1"] + (1...1200).reversed().map { "5.1.1.\($0)" }
        let sent = try adapter.paths(IsiXSendRequest(sopInstanceUIDs: uids + ["5.1.1.7"]))
        check(sent == uids.map { "/SENT/" + $0 } && database.searches == ["Image": 3], "\(sent.count) files sent by UID, after the searches \(database.searches)")
        do { _ = try adapter.paths(IsiXSendRequest(sopInstanceUIDs: ["5.1.1.1", "5.1.1.1201"])); check(false, "an image that is not there was sent") } catch {
            check(error as? IsiXPluginError == .notFound("image 5.1.1.1201"), "an image that is not there: \(error)")
        }
        check(try adapter.images(withSOPInstanceUID: "5.1.2.1").map(\.frame) == [0, 1, 2], "the frames of one file")
    }

    /// The four echoes of one DICOM series, which the import keeps as four series.
    static func seriesTheDatabaseSplit() throws {
        let database = try DicomDatabase(CommandLine.arguments[1], name: "Echoes"), window = BrowserDatabaseSource.process
        let kit = IsiXDatabase(host: Adapter(database), capabilities: [.databaseRead, .databaseRecord, .databaseSeries, .viewer4D], registry: nil)
        let exam = database.study("3.1", "ECHOES")
        let echoes = (0..<4).map { echo in
            let series = database.series(exam, "3.1.1", 1, images: [2 * echo + 1, 2 * echo + 2])
            series.seriesInstanceUID = "00000001 3.1.1 TE-\(echo)"
            return series
        }
        let alone = database.series(exam, "3.1.2", 2, images: [1, 2])
        let twin = [exam, database.study("3.1", "COPY")].map { database.series($0, "3.1.3", 3, images: [1, 2]) }
        // The import groups the localizers of every study under the same identifier.
        twin.forEach { $0.seriesInstanceUID = "LOCALIZER" }
        try database.managedObjectContext.save()

        func select(_ items: [Any]) throws -> [IsiXSeries] { window.selected = items; return try kit.selection().series }
        let records = try echoes.map { try select([$0])[0] }, keys = records.compactMap(\.databaseKey)
        check(Set(keys).count == 4 && Set(records.map(\.seriesInstanceUID)) == ["3.1.1"], "the keys of the four echoes: \(keys)")
        check(Set(try kit.series(inStudy: "3.1").compactMap(\.databaseKey)).isSuperset(of: keys), "the records of the study have other keys")
        func opened(_ call: () throws -> IsiXViewer?) rethrows -> [[DicomSeries]] { window.opened = []; _ = try call(); return window.opened }
        for (echo, key) in zip(echoes, keys) {
            check(try opened { try kit.openViewer(forSeries: key) } == [[echo]], "the key of an echo opened \(window.opened)")
            check(try kit.images(inSeries: key).count == 2 && kit.images(inSeries: key).allSatisfy { $0.seriesInstanceUID == "3.1.1" }, "the images of one echo")
        }
        check(try kit.images(inSeries: "3.1.1").count == 8, "the images of the DICOM series are no longer those of every echo")
        check(try opened { try kit.openViewer(forSeries: "3.1.2") } == [[alone]], "a UID of one series opened \(window.opened)")
        let asked = [2, 0, 3, 1]
        check(try opened { try kit.open4DViewer(forSeries: asked.map { keys[$0] }) } == [asked.map { echoes[$0] }], "the four echoes in 4D, in the order asked")
        for id in ["3.1.1", "3.1.3"] {
            for (call, run) in [("openViewer", { try kit.openViewer(forSeries: id) }), ("open4DViewer", { try kit.open4DViewer(forSeries: [id, keys[0]]) })]
                as [(String, () throws -> IsiXViewer?)] {
                do { check(try opened(run).isEmpty, "\(call) chose a series for \(id)"); check(false, "\(call) took \(id)") } catch {
                    guard case IsiXPluginError.invalidValue(let why)? = error as? IsiXPluginError else { check(false, "\(call) on \(id): \(error)"); continue }
                    check(why.contains("databaseKey") && why.contains(id) && window.opened.isEmpty, "\(call) on \(id): \(why)")
                }
            }
        }
        for copy in twin { check(try opened { try kit.openViewer(forSeries: try select([copy])[0].databaseKey!) } == [[copy]], "a localizer by its key") }
        do { _ = try kit.open4DViewer(forSeries: ["3.1.2", try select([alone])[0].databaseKey!]); check(false, "a series twice in 4D") } catch {
            guard case IsiXPluginError.invalidValue? = error as? IsiXPluginError else { check(false, "a series twice in 4D: \(error)"); return }
        }
        let both = try select([echoes[1], echoes[3], echoes[1]])
        check(both.map(\.databaseKey) == [keys[1], keys[3]], "two echoes selected: \(both.count)")
        database.managedObjectContext.delete(echoes[0])
        try database.managedObjectContext.save()
        do { _ = try kit.openViewer(forSeries: keys[0]); check(false, "a deleted echo was opened") } catch {
            check(error as? IsiXPluginError == .notFound("series \(keys[0])"), "a deleted echo: \(error)")
        }
    }

    /// dcmtag2table on one of the two studies with one UID, on a series of the copy, and on both.
    static func tablesOfDcmtag2table() async throws {
        let folder = CommandLine.arguments[1], database = try DicomDatabase(folder, name: "Tables")
        let kit = IsiXDatabase(host: Adapter(database), capabilities: [.databaseRead, .databaseRecord], registry: nil)
        let exam = database.study("1.4", "REAL"), copy = database.study("1.4", "ANON")
        database.series(exam, "1.4.1", 1, images: [1, 2], in: folder)
        let part = database.series(copy, "1.4.1", 1, images: [1], in: folder)
        database.series(copy, "1.4.1", 1, images: [2], in: folder)
        try database.managedObjectContext.save()
        for (selected, names) in [([copy], ["ANON"]), ([part], ["ANON"]), ([exam], ["REAL"]), ([exam, copy], ["ANON", "REAL"])] as [([Any], [String])] {
            BrowserDatabaseSource.process.selected = selected
            let source = SeriesFiles(database: kit, selection: try kit.selection(), log: Logger()), table = URL(fileURLWithPath: folder + "/table.csv")
            _ = try await Exporter(source: source, destination: table, log: Logger()).run(progress: IsiXTaskProgress())
            let rows = try String(contentsOf: table, encoding: .utf8).split(separator: "\n").dropFirst()
            check(rows.count == names.count && zip(rows, names).allSatisfy { $0.contains("/\($1)/") && $0.contains(",\($1),") }, "dcmtag2table on \(names) wrote \(rows)")
        }
    }

    /// Both forms of selectedStudies(), on series of an exam and of its anonymized copy.
    static func studiesOfSelectedSeries() async throws {
        let database = try DicomDatabase(CommandLine.arguments[1], name: "Selection")
        let kit = IsiXDatabase(host: Adapter(database), capabilities: [.databaseRead], registry: nil)
        let exam = database.study("1.4", "REAL"), copy = database.study("1.4", "ANON")
        let ofExam = [1, 2].map { database.series(exam, "1.4.\($0)", $0, images: [1]) }
        let ofCopy = [1, 2].map { database.series(copy, "1.4.\($0)", $0, images: [1]) }
        try database.managedObjectContext.save()
        func select(_ items: [Any], _ expected: [String]) async throws {
            BrowserDatabaseSource.process.selected = items
            let now = try { () throws in try kit.selectedStudies() }().map { $0.patientName! }
            let awaited = try await kit.selectedStudies().map { $0.patientName! }
            check(now == expected && awaited == expected, "the studies of the selection: \(now) and, awaited, \(awaited), not \(expected)")
        }
        try await select([ofCopy[0]], ["ANON"])
        try await select([ofExam[0]], ["REAL"])
        try await select(ofCopy + ofExam, ["ANON", "REAL"])
        try await select([ofExam[0], copy], ["ANON", "REAL"])
        try await select([exam, ofExam[1]], ["REAL"])
        // Rows not saved yet have no identifier: their UID names the study, once.
        let new = [database.study("1.5", "FIRST"), database.study("1.5", "SECOND")]
        let ofNew = new.map { database.series($0, "1.5.1", 1, images: [1]) }
        try await select(ofNew, ["FIRST"])
        try await select([new[1], ofNew[0]], ["SECOND"])
    }

    static func backupOfStudiesWithOneUID() async throws {
        let folder = CommandLine.arguments[1] + "/backup"
        let database = try DicomDatabase(CommandLine.arguments[1], name: "Backup")
        let kit = IsiXDatabase(host: Adapter(database), capabilities: [.databaseRead, .databaseRecord], registry: nil)
        func add(_ study: DicomStudy, _ uid: String, _ images: [Int], frames: Int = 1) throws {
            let series = database.series(study, uid, 1, images: images, frames: frames, in: folder)
            for case let image as DicomImage in series.images! {
                try FileManager.default.createDirectory(atPath: folder + "/" + study.name!, withIntermediateDirectories: true)
                try Data("\(study.name!) \(image.sop!)".utf8).write(to: URL(fileURLWithPath: image.path!))
            }
        }
        // The exam was in the database first, and got a file again after its copy was added.
        let exam = database.study("1.4", "REAL")
        try database.managedObjectContext.save()
        let copy = database.study("1.4", "ANON")
        copy.dateAdded = Date(timeIntervalSince1970: 1_700_000_000)
        exam.dateAdded = Date(timeIntervalSince1970: 1_800_000_000)
        for study in [copy, exam] { study.studyName = "CHEST"; study.numberOfImages = 3; try add(study, "1.4.1", [1, 2]); try add(study, "1.4.2", [1]) }
        let old = database.study("1.1", "OLD"), new = database.study("1.1", "NEW")
        try add(old, "1.1.1", [1, 2]); try add(new, "1.1.1", [3]); try add(new, "1.1.2", [1])
        let alone = database.study("1.2", "ALONE")
        try add(alone, "1.2.1", [1], frames: 2); try add(alone, "1.2.1", [2], frames: 2); try add(alone, "1.2.2", [1])
        try database.managedObjectContext.save()

        func run(_ items: [Any], to node: Node, history: BackupHistory = BackupHistory()) async throws -> BackupReport {
            BrowserDatabaseSource.process.selected = items
            let catalog = KitBackupCatalog(database: kit, studies: try await kit.selectedStudies())
            var configuration = BackupConfiguration(destinationNodeID: "N", settings: BackupSettings(maxAttempts: 1))
            configuration.latest = history.studies["N"] ?? [:]
            return await BackupEngine(catalog: catalog, transport: node, configuration: configuration).run(studies: catalog.studies)
        }
        func text(_ report: BackupReport) -> String { BackupReportFormatter.text(for: report, destinationName: "N") }
        let instances = ["1.4.1.1", "1.4.1.2", "1.4.2.1"]

        // Read by UID, the files of both studies are what the plugin refuses.
        let mixed = try { () throws in try kit.images(inSeries: "1.4.1") }().map { InstanceFile(series: "1.4.1", sop: $0.sopInstanceUID, url: $0.file!) }
        do { _ = try Inventory(mixed); check(false, "two files for one instance were accepted") } catch {
            check(error as? BackupServiceError == .invalid(L10n.string("failure.conflict")), "the files of both studies: \(error)")
        }

        // The exam alone, then its copy alone, to the node that has the exam.
        let node = Node()
        var report = try await run([exam], to: node)
        check(report.results.map(\.outcome) == [.sent(instances: 3)], "the backup of the exam: \(report.results.map(\.outcome))")
        check(await node.sent == instances.map { "REAL/" + $0 }, "the files sent for the exam: \(await node.sent)")
        check(report.leftOutCount == 0 && !text(report).contains("left out"), "a copy that is not of the run is in its report")
        var history = BackupHistory()
        history.record(report, scheduled: false)
        report = try await run([copy], to: node, history: history)
        check(report.results.map(\.outcome) == [.sent(instances: 3)], "the backup of the copy: \(report.results.map(\.outcome))")
        check(await node.sent.suffix(3) == instances.map { "ANON/" + $0 }, "the files sent for the copy: \(await node.sent.suffix(3))")

        // Both in one run, also when the destination refuses files.
        for refuses in [false, true] {
            let node = Node(refuses: refuses)
            report = try await run([copy, exam], to: node)
            check(report.totalStudies == 1 && report.failures.isEmpty != refuses, "the backup of both: \(report.results.map(\.outcome))")
            check(await node.sent == instances.map { "REAL/" + $0 }.dropLast(refuses ? 1 : 0), "the files sent for both: \(await node.sent)")
            check(report.results.first?.leftOut.map(\.dateAdded) == [copy.dateAdded], "the study left out is not the copy")
            let dates = [copy, exam].map { $0.dateAdded!.formatted(date: .abbreviated, time: .standard) }
            let line = "CHEST [1.4], added to the database on \(dates[0]), 3 images, was left out: it has the same UIDs as the one added on \(dates[1])"
            check(text(report).contains(line), "the report of both: \(text(report))")
            for export in try ReportExport.allCases.map({ String(decoding: try $0.data(for: report), as: UTF8.self) }) {
                check(export.contains("was left out: it has the same UIDs"), "an export of both: \(export)")
            }
        }

        // Parts with no instance in common go together, and a study alone goes as it is read by UID.
        for (items, uid, files) in [([old, new], "1.1", ["NEW/1.1.1.3", "NEW/1.1.2.1", "OLD/1.1.1.1", "OLD/1.1.1.2"]),
                                    ([alone], "1.2", ["ALONE/1.2.1.1", "ALONE/1.2.1.2", "ALONE/1.2.2.1"])] {
            let node = Node()
            report = try await run(items, to: node)
            let byUID = try { () throws in
                Set(try kit.series(inStudy: uid).flatMap { try kit.images(inSeries: $0.seriesInstanceUID) }.map(\.sopInstanceUID))
            }()
            check(report.results.map(\.outcome) == [.sent(instances: files.count)] && report.results[0].localInstanceCount == files.count,
                  "the backup of \(uid): \(report.results.map(\.outcome))")
            check(await node.sent.sorted() == files && Set(report.results[0].manifest!.keys) == byUID, "the files of \(uid): \(await node.sent)")
            check(report.leftOutCount == 0 && !text(report).contains("left out"), "\(uid) has a study left out")
            // The next run finds every instance there, a series in two parts included.
            var history = BackupHistory()
            history.record(report, scheduled: false)
            report = try await run(items, to: node, history: history)
            check(report.failures.isEmpty && report.results.allSatisfy { if case .skipped = $0.outcome { true } else { false } },
                  "the second backup of \(uid): \(report.results.map(\.outcome))")
        }

        // One of the two is deleted after the run started: the other is still backed up.
        let catalog = KitBackupCatalog(database: kit, studies: try { () throws in try kit.studies(matching: IsiXStudyQuery(studyInstanceUID: "1.4")) }())
        database.managedObjectContext.delete(copy)
        try database.managedObjectContext.save()
        let left = try await catalog.contents(ofStudy: "1.4")
        check(left.instanceCount == 3 && left.leftOut.isEmpty && left.files.allSatisfy { $0.url.path.contains("/REAL/") }, "the exam without its copy: \(left)")
        database.managedObjectContext.delete(exam)
        try database.managedObjectContext.save()
        do { _ = try await catalog.contents(ofStudy: "1.4"); check(false, "deleted studies were read") } catch {
            guard case BackupServiceError.notFound? = error as? BackupServiceError else { check(false, "deleted studies: \(error)"); return }
        }

        // Records sort by their number, whatever its length.
        let ids = ["p9", "p10", "p100"].map { IsiXDatabaseRecordID(study: "x-coredata://A/Study/" + $0) }
        check(ids.reversed().sorted() == ids, "the order of the records")
    }

    static func synchronousCalls() throws {
        let folder = CommandLine.arguments[1]
        let database = try DicomDatabase(folder), adapter = Adapter(database)

        // One DICOM study, the patient's name corrected before its second part came.
        let first = database.study("1.1", "OLD"), second = database.study("1.1", "NEW")
        database.series(first, "1.1.2", 2, images: [1, 2])
        database.series(second, "1.1.1", 1, images: [1])
        database.series(second, "1.1.3", 3, images: [1], frames: 3)
        // A study alone, with a series the database keeps in two parts.
        let alone = database.study("1.2", "ALONE")
        database.series(alone, "1.2.9", 1, images: [1])
        database.series(alone, "1.2.1", 2, images: [1], frames: 2)
        database.series(alone, "1.2.1", 2, images: [2], frames: 2)
        try database.managedObjectContext.save()

        check(try adapter.seriesRecords(inStudy: "1.1").map(\.seriesInstanceUID) == ["1.1.1", "1.1.2", "1.1.3"],
              "the series of the two studies with one UID: \(try adapter.seriesRecords(inStudy: "1.1").map(\.seriesInstanceUID))")
        check(try adapter.seriesRecords(inStudy: "1.2").map(\.seriesInstanceUID) == ["1.2.9", "1.2.1", "1.2.1"],
              "the series of a study alone changed")
        check(try adapter.seriesRecords(inStudy: "1.3").isEmpty, "an unknown study has series")
        let sent = try adapter.paths(IsiXSendRequest(studyInstanceUIDs: ["1.1"]))
        check(sent == ["/NEW/1.1.1.1", "/OLD/1.1.2.1", "/OLD/1.1.2.2", "/NEW/1.1.3.1"], "the files sent for the two studies: \(sent)")
        let one = try adapter.paths(IsiXSendRequest(studyInstanceUIDs: ["1.2"]))
        check(one == ["/ALONE/1.2.9.1", "/ALONE/1.2.1.1", "/ALONE/1.2.1.2"], "the files sent for a study alone: \(one)")
        do { _ = try adapter.paths(IsiXSendRequest(studyInstanceUIDs: ["1.3"])); check(false, "an unknown study was sent") } catch {}

        // An exam and its anonymized copy, which kept every UID; the database
        // has the copy's series in two parts.
        let exam = database.study("1.4", "REAL"), copy = database.study("1.4", "ANON")
        database.series(exam, "1.4.1", 1, images: [1, 2], in: folder)
        database.series(copy, "1.4.1", 1, images: [2], in: folder)
        database.series(copy, "1.4.1", 1, images: [1], in: folder)
        try database.managedObjectContext.save()
        let kit = IsiXDatabase(host: adapter, capabilities: [.databaseRead, .databaseRecord], registry: nil)
        func select(_ items: [Any]) throws -> IsiXDatabaseSelection {
            BrowserDatabaseSource.process.selected = items
            return try kit.selection()
        }
        func files(_ series: IsiXSeries) throws -> [String] {
            try kit.images(of: series).compactMap { $0.file.map { $0.deletingLastPathComponent().lastPathComponent + " " + $0.lastPathComponent } }
        }
        let both = try select([exam, copy, exam])
        check(both.studies.map(\.patientName) == ["REAL", "ANON"], "the selection of both studies: \(both.studies.map(\.patientName))")
        for study in both.studies {
            let name = study.patientName!, series = try kit.series(of: study)
            check(series.map(\.imageCount) == [2] && series[0].databaseID?.study == study.databaseID?.study, "the series of \(name): \(series.map(\.imageCount))")
            check(try files(series[0]) == ["\(name) 1.4.1.1", "\(name) 1.4.1.2"], "the images of \(name): \(try files(series[0]))")
        }
        let parts = try select([(copy.series as! Set<DicomSeries>).first!, (exam.series as! Set<DicomSeries>).first!] + Array(copy.series!)).series
        check(parts.count == 3 && Set(parts.map(\.databaseID)).count == 2, "the selected series: \(parts.count)")
        check(try files(parts[0]).allSatisfy { $0.hasPrefix("ANON") }, "the images of the copy's series: \(try files(parts[0]))")
        // By UID the calls still join both, for the plugins that ask so.
        check(try kit.series(inStudy: "1.4").count == 2 && kit.images(inSeries: "1.4.1").count == 4, "the calls by UID changed")
        // A record without the identifier is looked up by UID.
        var plain = both.studies[1]
        plain.databaseID = nil
        check(try kit.series(of: plain).count == 2, "a record without an identifier")
        let undeclared = IsiXDatabase(host: adapter, capabilities: [.databaseRead], registry: nil)
        do { _ = try undeclared.series(of: both.studies[0]); check(false, "series(of:) ran undeclared") } catch {
            check(error as? IsiXPluginError == .capabilityNotDeclared(.databaseRecord), "undeclared: \(error)")
        }

        // Another database of the user's, selected in Sources and left again.
        let teaching = try DicomDatabase(folder, name: "Teaching")
        teaching.series(teaching.study("2.1", "LESSON"), "2.1.1", 1, images: [1])
        try teaching.managedObjectContext.save()
        BrowserDatabaseSource.process.defaultDatabase = database
        let following = IsiXDatabase(host: adapter, capabilities: [.databaseRead, .databaseRecord, .databaseIdentity], registry: nil)
        let held = try following.pinned()
        let main = try following.info()
        check(try main.name == "Main" && main.isDefault && held.info() == main, "the database selected first: \(main)")
        check(try held.series(inStudy: "1.4").count == 2, "the pinned database reads its own studies")
        adapter.held = teaching
        let other = try following.info()
        check(other.name == "Teaching" && !other.isDefault && other.identifier != main.identifier, "the database selected next: \(other)")
        check(try following.series(inStudy: "2.1").count == 1, "a database that is not pinned does not follow the selection")
        for (call, run) in [("series(inStudy:)", { _ = try held.series(inStudy: "2.1") }), ("selection()", { _ = try held.selection() }),
                            ("images(of:)", { _ = try held.images(of: parts[0]) }), ("info()", { _ = try held.info() })] as [(String, () throws -> Void)] {
            do { try run(); check(false, "\(call) of the pinned database read another one") } catch {
                check(error as? IsiXPluginError == .databaseChanged("Main"), "\(call) after the change: \(error)")
            }
        }
        // A record of the first database names nothing in the second.
        do { _ = try following.series(of: both.studies[0]); check(false, "a record was found in another database") } catch {
            check(error as? IsiXPluginError == .notFound("study 1.4"), "a record of another database: \(error)")
        }
        adapter.held = database
        check(try held.series(inStudy: "1.4").count == 2, "the pinned database after its own was selected again")
        do { _ = try kit.pinned(); check(false, "pinned() ran undeclared") } catch {
            check(error as? IsiXPluginError == .capabilityNotDeclared(.databaseIdentity), "undeclared: \(error)")
        }

        // The study was deleted since: not found, and never another one.
        database.managedObjectContext.delete(copy)
        try database.managedObjectContext.save()
        do { _ = try kit.series(of: both.studies[1]); check(false, "a deleted study has series") } catch {
            check(error as? IsiXPluginError == .notFound("study 1.4"), "a deleted study: \(error)")
        }
    }
}
'''
with tempfile.TemporaryDirectory(prefix='horos-plugin-studies-') as directory:
    folder = Path(directory)
    (folder / 'adapter.swift').write_text(
        STANDINS.replace('@MEMBERS@', MEMBERS).replace('@FOURD@', member(imaging, 'public enum FourDSeriesSelection'))
        .replace('@TAGERROR@', member(tags, 'struct ExportError: ')), encoding='utf-8')
    (folder / 'driver.swift').write_text(DRIVER, encoding='utf-8')
    # The plugin is one module, apart from the kit's: here all are one.
    backup = root / 'Plugins/BuiltIn/IsiXBackup/Sources'
    (folder / 'KitAdapters.swift').write_text(
        (backup / 'IsiXBackupPlugin/KitAdapters.swift').read_text(encoding='utf-8').replace('import IsiXPluginKit\n', ''), encoding='utf-8')
    table = root / 'Plugins/BuiltIn/Dcmtag2table/Sources'
    for name in ('SeriesFiles.swift', 'Exporter.swift'):
        (folder / name).write_text((table / name).read_text(encoding='utf-8').replace('import IsiXPluginKit\n', ''), encoding='utf-8')
    for patient in ('REAL', 'ANON'):
        (folder / patient).mkdir()
        for instance in (1, 2):
            (folder / patient / f'1.4.1.{instance}').write_bytes(dicom('1.4', '1.4.1', instance, patient))
    built = subprocess.run(['xcrun', 'swiftc', '-module-name', 'Probe', '-parse-as-library', '-suppress-warnings', '-swift-version', '6',
                            '-module-cache-path', str(folder / 'cache'), *map(str, sorted((root / 'IsiXPluginKit/Sources').glob('*.swift'))),
                            str(root / 'Modules/IsiXDatabase/Sources/SOPInstanceSearch.swift'),
                            *(str(table / name) for name in ('TagTable.swift', 'DicomHeaderReader.swift')),
                            str(folder / 'SeriesFiles.swift'), str(folder / 'Exporter.swift'),
                            *map(str, sorted((backup / 'IsiXBackupCore').rglob('*.swift'))), str(folder / 'KitAdapters.swift'),
                            str(folder / 'adapter.swift'), str(folder / 'driver.swift'), '-o', str(folder / 'tool')],
                           capture_output=True, text=True)
    if built.returncode != 0:
        print('FAIL: the adapter does not compile with its stand-ins\n' + built.stderr[-3500:])
        sys.exit(1)
    ran = subprocess.run([str(folder / 'tool'), str(folder), str(backup / 'IsiXBackupPlugin/Resources/en.lproj')], capture_output=True, text=True, timeout=60)
    if ran.stdout.strip() != 'ok':
        print((ran.stdout + ran.stderr)[-4000:])
        sys.exit(1)
print('PASS: a plugin reads and sends every series of the studies that share a UID, each file once, and those of one of them by its record, '
      'and can hold to one database; IsiX Backup sends the study chosen and says which one it left out')
