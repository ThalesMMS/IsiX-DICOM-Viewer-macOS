#!/usr/bin/env python3
"""Export to folders and ZIP archives with the exporter's own code, whole.

The export to a folder (DICOMFolderExport.swift) runs here as it is, from the
choice of the names to the publication, over real folders. The database, the
question about the folder and DCMTK are stand-ins. The ZIP cases use the
production archiver and inspect the published entries and their contents.

An Analyze or NIfTI volume of two files, .hdr and .img, opens only when both
have one name: they are renamed together, in the first export and in the ones
merged after it, also into a folder that an earlier version left with an image
apart from its header.

A folder that has a DICOMDIR has one that lists the images merged into it too,
though the export asks for none: their names are file IDs, which DCMTK demands
(the stand-in leaves the others out as it does), and the portable viewer stays.
The images are exported all the same when the DICOMDIR cannot be written, and
that is said, as is, once, how many of the exported files it does not list, but
not those the folder had. A folder without a DICOMDIR gets none.
"""
from pathlib import Path
from io import BytesIO
import subprocess
import tempfile
import zipfile

from isix_modules import module_flags

ROOT = Path(__file__).resolve().parents[1]
source = (ROOT / 'Horos/Sources/DICOMFolderExport.swift').read_text()


def member(signature):
    start = source.index('    ' + signature)
    return source[start:source.index('\n    }\n', start) + len('\n    }\n')]


request = source[source.index('struct DICOMFolderExportRequest'):source.index('/// The export of DICOM files to a folder: patient')]
export = member('private func export(')
helpers = ''.join(member(signature) for signature in (
    'private static func pairedImage(', 'private static func nameIsTaken(', 'private static func updateDicomDir(',
    'static func incompleteExportError(', 'static func archive('))

program = r'''
import Foundation
import IsiXDatabase

REQUEST
struct NSManagedObjectID: Hashable, Sendable {
    let name: String
    func uriRepresentation() -> URL { URL(string: "x-test://" + name)! }
}
class NSManagedObject {
    let objectID: NSManagedObjectID
    init(_ name: String) { objectID = NSManagedObjectID(name: name) }
}
final class DicomStudy: NSManagedObject {
    let name: String? = "DOE", patientID: String?, patientUID: String?, studyInstanceUID: String?
    let studyName: String? = "Knee", id: String?
    init(_ number: Int, patient: Int) {
        patientID = String(patient); patientUID = "DOE-\(patient)"
        studyInstanceUID = "1.\(number)"; id = "S\(number)"; super.init("study\(number)")
    }
    static func dbModifyLock() -> NSLock? { NSLock() }
}
final class DicomSeries: NSManagedObject {
    let name: String? = "Axial", id: NSNumber? = 1, seriesDICOMUID: String?, seriesInstanceUID: String?, study: DicomStudy?
    init(_ study: DicomStudy) { self.study = study; seriesDICOMUID = study.studyInstanceUID! + ".1"; seriesInstanceUID = seriesDICOMUID; super.init("series" + seriesDICOMUID!) }
}
final class DicomImage: NSManagedObject {
    let series: DicomSeries?, instanceNumber: NSNumber?, type: String
    init(_ name: String, _ series: DicomSeries, number: Int, type: String) { self.series = series; instanceNumber = number as NSNumber; self.type = type; super.init(name) }
    func fileType() -> String? { type }
}
final class DicomDatabase {}
let Compress = 1, Decompress = 2
enum ApplicationPreferences { case addDICOMDIRForExport }
struct Preferences: Sendable { subscript(_ key: ApplicationPreferences) -> Bool { false } }
enum AppController { static func hasMacOSXSnowLeopard() -> Bool { true } }
@MainActor final class ArchiveProgress { func close() {} }
extension Thread {
    var status: String { get { "" } set {} }
    var progress: CGFloat { get { 0 } set {} }
}
enum BrowserObjC {
    static func log(_ exception: NSException, stack: Bool, _ function: String) {}
    static func singularPlural(_ count: Int, _ one: String, _ many: String) -> String { "\(count)" }
    static func literallyEqual(_ first: String, _ second: String) -> Bool { first == second }
}
enum HorosObjCException {
    static func caught(_ body: () -> Void) -> NSException? { body(); return nil }
    static func lockedThrowing(_ lock: NSLock?, _ body: () throws -> Void) throws { try body() }
}
func objcReportedError(_ error: Error) -> NSError? { error as NSError }
@MainActor final class ExportSplash {
    init(count: Int) {}
    let aborted = false
    func step() {}
    func close() {}
}
enum BrowserController {
    static func horos_copyFile(forPublication source: String, toPath: String) throws { try FileManager.default.copyItem(atPath: source, toPath: toPath) }
    static func horos_processFiles(atPaths: [String], in: DicomDatabase?, mode: Int32) throws {}
    static var indexed = 0
    static var fails = false
    /// Lists the files of the folder that have a file ID, and answers the others, as DCMTK refuses them.
    static func horos_createDicomDir(atDir folder: String) throws -> [String: String] {
        indexed += 1
        if fails { throw NSError(domain: "dcmtk", code: 1, userInfo: [NSLocalizedFailureReasonErrorKey: "Couldn't write"]) }
        let names = tree(folder).filter { $0 != "DICOMDIR" }
        let listed = names.filter { $0.split(separator: "/").allSatisfy({ $0.range(of: "^[A-Z0-9_]{1,8}$", options: .regularExpression) != nil }) }
        try listed.joined(separator: "\n").write(toFile: folder + "/DICOMDIR", atomically: true, encoding: .utf8)
        return Dictionary(uniqueKeysWithValues: Set(names).subtracting(listed).map { ($0, "Illegal parameter") })
    }
}

final class DICOMFolderExport {
    let preferences = Preferences(), archiver = ProtectedZipArchiver()
    static var images = [NSManagedObjectID: DicomImage](), errors = [NSError](), questions = 0
    final class Outcome { var result = DICOMFolderExportResult(); var publication: ExportPublication? }
    /// The names in the destination when each message was shown: the
    /// application may quit with the message on screen.
    static var messages = [[String]](), destination: String?
    static func message() { if let destination { messages.append(try! FileManager.default.contentsOfDirectory(atPath: destination)) } }
    static func resolve(_ request: DICOMFolderExportRequest, in databases: [DicomDatabase]) -> (paths: [String], images: [DicomImage])? {
        (request.files, request.objects.map { images[$0]! })
    }
    static func identity(_ identifiers: String?..., of object: NSManagedObject?) -> String { identifiers.lazy.compactMap { $0 }.first! }
    static func matchesRecord(_ image: DicomImage, copy path: String) -> Bool { true }
    static func configuredPatientFolder(of study: DicomStudy?, naming: ExportFolderNaming) -> String { "DOE" }
    static func confirmExistingFolder(_ path: String) -> Bool? { questions += 1; return true }
    static func presentError(_ error: NSError, guided: Bool = true) { errors.append(error); message() }
    static var outdated = [String]()
    static func presentOutdatedIndex(of folder: String, error: NSError) { outdated.append(folder + ": " + error.localizedFailureReason!) }
    static var unlisted = [Int]()
    static func presentUnlistedFiles(count: Int) { unlisted.append(count) }
    static func presentCompletion(count: Int, location: String) { message() }
    static func installPortableViewer(at folder: String, expected: Set<String>, cancelled: () -> Bool) throws {}
    static func zipEncryptionUnsupportedAlert() { fail("unexpected compatibility warning") }
    func run(_ request: DICOMFolderExportRequest) -> NSError? {
        let outcome = Outcome()
        export(request, databases: [DicomDatabase()], into: outcome)
        return outcome.result.error
    }
HELPERS
EXPORT
}

let files = FileManager.default
let root = CommandLine.arguments[1]
func fail(_ message: String) -> Never { print("FAIL: " + message); exit(1) }
func path(_ parts: String...) -> String { ([root] + parts).joined(separator: "/") }
func write(_ text: String, _ path: String) {
    try! files.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try! text.write(toFile: path, atomically: true, encoding: .utf8)
}
func text(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
/// The files under a folder, by their relative paths.
func tree(_ folder: String) -> [String] {
    try! files.subpathsOfDirectory(atPath: folder).filter { !((try! files.attributesOfItem(atPath: folder + "/" + $0)[.type] as? FileAttributeType) == .typeDirectory) }.sorted()
}
var serial = 0
/// The request for images of `study`, each with its file; a .hdr has its .img beside it.
func request(_ location: String, study: Int, numbers: [Int], kind: String, patient: Int = 1) -> DICOMFolderExportRequest {
    let series = DicomSeries(DicomStudy(study, patient: patient))
    var paths = [String](), ids = [NSManagedObjectID]()
    for number in numbers {
        serial += 1
        let file = path("sources", "\(serial).\(kind)")
        write("\(kind) \(serial)", file)
        if kind == "hdr" { write("\(kind) \(serial)", path("sources", "\(serial).img")) }
        let image = DicomImage("image\(serial)", series, number: number, type: kind == "dcm" ? "DICOM" : "ANALYZE")
        DICOMFolderExport.images[image.objectID] = image
        paths.append(file); ids.append(image.objectID)
    }
    try! files.createDirectory(atPath: location, withIntermediateDirectories: true)
    return DICOMFolderExportRequest(location: location, files: paths, objects: ids, packaging: .folders, folderTreeTag: 0, compressionTag: 0)
}

func patientArchives() {
    for separate in [true, false] {
        for password in ["", "a"] {
            let location = path("patients-\(separate)-\(password)")
            var asked = request(location, study: 1, numbers: [1], kind: "dcm")
            for (study, patient) in [(2, 2), (3, 1)] {
                let more = request(location, study: study, numbers: [1], kind: "dcm", patient: patient)
                asked.files += more.files
                asked.objects += more.objects
            }
            asked.addDICOMDIR = true
            asked.oneZIPPerPatient = separate
            asked.packaging = DICOMExportPackage.fromPanel(zip: true, password: password, strongEncryption: false)!
            if let error = DICOMFolderExport().run(asked) { fail("patient ZIPs: \(error)") }
            write(asked.files.map { text($0)! }.joined(separator: "\n"), location + ".expected")
        }
    }
}

func archives() {
    let count = DICOMFolderExport.questions
    for strong in [false, true] {
        for password in ["", "a"] {
            let location = path("archive-\(strong)-\(password)")
            var asked = request(location, study: 1, numbers: [1, 2], kind: "dcm")
            asked.folderTreeTag = 1
            asked.packaging = DICOMExportPackage.fromPanel(zip: true, password: password, strongEncryption: strong)!
            write("unrelated", location + "/DOE/old.dcm")
            write("previous", location + "/DOE.zip")
            if let error = DICOMFolderExport().run(asked) { fail("ZIP export: \(error)") }
            if tree(location) != ["DOE 2.zip", "DOE.zip", "DOE/old.dcm"] || text(location + "/DOE.zip") != "previous"
                || DICOMFolderExport.questions != count { fail("an archive merged or replaced earlier files") }
            let bytes = asked.files.map { text($0)! }.sorted().joined(separator: "\n")
            write(bytes, location + ".expected")
        }
    }
    let location = path("missing-password")
    var strict = request(location, study: 1, numbers: [1], kind: "dcm")
    strict.packaging = .protectedZIP(password: "", strongEncryption: true)
    if DICOMFolderExport().run(strict) == nil || !tree(location).isEmpty { fail("missing required password wrote an export") }
}

func pairs() {
    let first = ["Knee - S1/Axial_1/IM-0001-0000-0001", "Knee - S1/Axial_1/IM-0001-0000-0002"]
    for damaged in [false, true] {
        let location = path("pairs-\(damaged)"), folder = location + "/DOE"
        for run in 1...4 {
            if let error = DICOMFolderExport().run(request(location, study: 1, numbers: [0, 0], kind: "hdr")) { fail("export \(run) of the pairs: \(error)") }
            let names = tree(folder), headers = names.filter { $0.hasSuffix(".hdr") }.map { ($0 as NSString).deletingPathExtension }
            let images = names.filter { $0.hasSuffix(".img") }.map { ($0 as NSString).deletingPathExtension }
            if run == 1 && headers != first { fail("the names of the first export are \(names)") }
            if headers.count != 2 * run || images.count != headers.count { fail("export \(run) left \(names)") }
            // As an earlier version left the first pair.
            let apart = folder + "/Knee - S1/Axial_1/IM-0001-0000.img"
            if damaged && run == 1 { try! files.moveItem(atPath: folder + "/" + first[0] + ".img", toPath: apart) }
            for name in headers where !(damaged && name == first[0]) {
                if text(folder + "/" + name + ".hdr") != text(folder + "/" + name + ".img") { fail("export \(run): \(name).hdr is not with its image: \(names)") }
            }
        }
    }
    if DICOMFolderExport.questions != 6 || !DICOMFolderExport.errors.isEmpty { fail("the merges were not asked about, or reported \(DICOMFolderExport.errors)") }
}

func index() {
    let old = ["S1/1/00010001"], viewer = ["Licence.txt", "weasis/weasis-launcher.jar"]
    // What the folder has besides the old images, and what is exported to it.
    for (name, extra, kind) in [("plain", [], "dcm"), ("viewer", viewer, "dcm"), ("notes", viewer + ["my notes.txt"], "dcm"), ("pair", [], "hdr"), ("failure", [], "dcm")] as [(String, [String], String)] {
        let location = path("index-" + name), folder = location + "/DOE"
        for file in old + extra { write("old", folder + "/" + file) }
        write(old.joined(separator: "\n"), folder + "/DICOMDIR")
        var asked = request(location, study: 2, numbers: [0, 0, 7], kind: kind)
        asked.folderNaming = ["patient": 0, "study": 0, "series": 0]
        DICOMFolderExport.outdated = []
        DICOMFolderExport.unlisted = []
        BrowserController.fails = name == "failure"
        if let error = DICOMFolderExport().run(asked) { fail("\(name): \(error)") }
        let names = tree(folder).filter { $0 != "DICOMDIR" && !extra.contains($0) }
        let listed = text(folder + "/DICOMDIR")!.components(separatedBy: "\n")
        if names.count != old.count + (kind == "hdr" ? 6 : 3) || !extra.allSatisfy({ text(folder + "/" + $0) == "old" }) { fail("\(name): the folder has \(tree(folder))") }
        BrowserController.fails = false
        if name == "failure" {
            if listed != old || DICOMFolderExport.outdated != ["DOE: Couldn't write"] || !DICOMFolderExport.unlisted.isEmpty {
                fail("the DICOMDIR that is not updated is not said: \(DICOMFolderExport.outdated)")
            }
        } else {
            let expected = name == "pair" ? old : names
            if listed != expected || !DICOMFolderExport.outdated.isEmpty { fail("\(name): the DICOMDIR lists \(listed) of \(names), \(DICOMFolderExport.outdated)") }
            if DICOMFolderExport.unlisted != (name == "pair" ? [3] : []) { fail("\(name): said of the files that are not listed: \(DICOMFolderExport.unlisted)") }
        }
        for file in names where file.hasSuffix(".hdr") {
            if text(folder + "/" + file) != text(folder + "/" + (file as NSString).deletingPathExtension + ".img") { fail("\(name): \(file) is not with its image") }
        }
    }
    // Neither the first export nor a merge gives a DICOMDIR to a folder without one.
    let location = path("no-index")
    BrowserController.indexed = 0
    DICOMFolderExport.outdated = []
    for _ in 0..<2 { if let error = DICOMFolderExport().run(request(location, study: 1, numbers: [1], kind: "dcm")) { fail("without DICOMDIR: \(error)") } }
    let names = tree(location + "/DOE")
    if names != ["IM-0001-0001-0002.dcm", "IM-0001-0001.dcm"].map({ "Knee - S1/Axial_1/" + $0 }) && names != ["IM-0001-0001-0001.dcm", "IM-0001-0001-0002.dcm"].map({ "Knee - S1/Axial_1/" + $0 }) { fail("without DICOMDIR: \(names)") }
    if BrowserController.indexed != 0 || !DICOMFolderExport.outdated.isEmpty { fail("a DICOMDIR is written to a folder without one") }
}

func messages() {
    let location = path("messages")
    DICOMFolderExport.destination = location
    var asked = request(location, study: 1, numbers: [1, 2], kind: "dcm")
    asked.showCompletion = true
    try! files.removeItem(atPath: asked.files[1])
    if DICOMFolderExport().run(asked) == nil { fail("a file that is missing is not reported") }
    asked = request(location, study: 1, numbers: [1, 2], kind: "dcm")
    asked.showCompletion = true
    if let error = DICOMFolderExport().run(asked) { fail("the export with a message at its end: \(error)") }
    if DICOMFolderExport.messages != [[], ["DOE"]] { fail("copies are still in the destination when the message is shown: \(DICOMFolderExport.messages)") }
    DICOMFolderExport.destination = nil
}

pairs()
index()
messages()
archives()
patientArchives()
print("PASS: each header has its image under its own name, through merges too; the DICOMDIR of a folder lists what is merged into it, or that is said; no staging folder waits for a message to be closed")
'''.replace('HELPERS', helpers).replace('EXPORT', export).replace('REQUEST', request)

with tempfile.TemporaryDirectory(prefix='horos-export-merge-') as temporary:
    folder = Path(temporary)
    (folder / 'main.swift').write_text(program)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(folder / 'main.swift'),
                    str(ROOT / 'Horos/Sources/ExportFolderNaming.swift'), *module_flags('IsiXDatabase', folder / 'modules'),
                    '-o', str(folder / 'test')], check=True)
    subprocess.run([str(folder / 'test'), str(folder / 'files')], check=True)
    for strong in ('true', 'false'):
        for password in ('', 'a'):
            location = folder / 'files' / f'archive-{strong}-{password}'
            with zipfile.ZipFile(location / 'DOE 2.zip') as archive:
                if password:
                    assert archive.namelist() == ['Images.zip']
                    entry = archive.getinfo('Images.zip')
                    assert entry.flag_bits & 1 and (entry.compress_type == 99) == (strong == 'true')
                    if strong == 'false':
                        assert archive.read(entry, pwd=b'a').startswith(b'PK')
                else:
                    images = [item for item in archive.infolist() if not item.is_dir()]
                    assert len(images) == 2 and all(Path(item.filename).parent == Path('DOE') for item in images)
                    assert not any(item.flag_bits & 1 for item in images)
                    assert sorted(archive.read(item).decode() for item in images) == location.with_suffix('.expected').read_text().splitlines()
    print('PASS: a plain ZIP opens directly, protected ZIPs hide names, existing files and folders stay intact')
    for separate in (True, False):
        for password in ('', 'a'):
            location = folder / 'files' / f'patients-{str(separate).lower()}-{password}'
            first, second, third = location.with_suffix('.expected').read_bytes().splitlines()
            groups = {'DOE.zip': {'DOE': [first, third]}, 'DOE_2.zip': {'DOE_2': [second]}} if separate else {
                'DOE.zip': {'DOE': [first, third], 'DOE_2': [second]}}
            assert {item.name for item in location.iterdir()} == set(groups)
            for name, patients in groups.items():
                with zipfile.ZipFile(location / name) as outer:
                    if password:
                        assert outer.namelist() == ['Images.zip'] and outer.infolist()[0].flag_bits & 1
                        payload = BytesIO(outer.read('Images.zip', pwd=password.encode()))
                    else:
                        payload = location / name
                with zipfile.ZipFile(payload) as archive:
                    assert {Path(item).parts[0] for item in archive.namelist()} == set(patients)
                    for patient, expected in patients.items():
                        index = archive.read(patient + '/DICOMDIR').decode().splitlines()
                        assert sorted(archive.read(patient + '/' + path) for path in index) == sorted(expected)
    print('PASS: interleaved studies, homonyms, DICOMDIR and optional password in separate and combined ZIPs')
