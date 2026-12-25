#!/usr/bin/env python3
"""Compressing the selection leaves the files outside the database alone unless told otherwise.

An image imported as a link names a file in a folder of the user's. "Compress
DICOM files" and "Decompress DICOM files" convert in place, so they replaced
that original, with loss for a large image under the preferences the
application comes with, and nothing was asked.

The two functions of ArchiveImport.swift that choose the files are compiled as
they are, over a browser with a selection, an alert that answers and a
conversion that takes note of what it is given:

- with linked files the user is asked, for either command; the default answer
  gives the conversion the files of the database only, the cancellation none,
  and the last one all;
- the question on a compression with loss says that it cannot be undone, and
  that on a decompression or a lossless compression does not;
- a selection of files of databases is converted at once, that of a study a
  search brought from another database included.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
import isix_modules  # noqa: E402
from sources import source_text  # noqa: E402

source = source_text('ArchiveImport')
start = source.index('    func convertSelection(_ sender: Any?, mode: FileConversionMode) {')
chosen = source[start:source.index('\n}\n', start)]

probe = r'''
import Foundation
import IsiXContracts
import IsiXDatabase
import IsiXPreferences

func check(_ ok: Bool, _ what: String, _ line: Int = #line) {
    if !ok { print("FAIL line \(line): \(what)"); exit(1) }
}

@MainActor enum HorosAlertPanel {
    static let defaultResponse = 1, alternateResponse = 0, otherResponse = -1
    static var answer = 1, said: [String] = [], buttons: [String?] = []
    static func runInformational(title: String?, message: String?, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        said.append(message ?? "")
        buttons = [defaultButton, alternateButton, otherButton]
        return answer
    }
}
@MainActor final class DicomDatabase {
    let dataBaseDirPath: String!
    init(_ folder: String) { dataBaseDirPath = folder }
    func isLocal() -> Bool { true }
    func dataDirPath() -> String! { dataBaseDirPath + "/DATABASE.noindex" }
}
final class DicomSeries { let modality: String! = "CT" }
final class DicomImage: NSObject {
    let database: DicomDatabase, side: Int, type: String
    let series: DicomSeries! = DicomSeries()
    init(_ database: DicomDatabase, side: Int, type: String = "DICOM") { (self.database, self.side, self.type) = (database, side, type) }
    func fileType() -> String! { type }
    func height() -> NSNumber! { side as NSNumber }
    func width() -> NSNumber! { side as NSNumber }
}
enum FederatedStudySearch {
    @MainActor static func database(of item: Any?, shown: DicomDatabase?) -> DicomDatabase? { (item as? DicomImage)?.database ?? shown }
}
@MainActor enum DCMPix { static func purgeCachedDictionaries() {} }
@MainActor final class Conversion {
    var batches: [(files: [String], mode: FileConversionMode)] = []
    func convertLater(_ files: [String], mode: FileConversionMode, into destination: String?) {
        check(destination == nil, "converted in place")
        batches.append((files, mode))
    }
}
@MainActor final class DatabaseIngest {
    static let process = DatabaseIngest()
    let conversion = Conversion()
    func fileConverting(of database: DicomDatabase?) -> Conversion { conversion }
}
@MainActor final class BrowserController {
    final class Window { var firstResponder: AnyObject? }
    var database: DicomDatabase?
    let window: Window? = Window()
    let horos_oMatrix: AnyObject = NSObject()
    var selection: [(path: String, image: DicomImage)] = []
    func isThumbnailMenuItem(_ sender: Any?) -> Bool { false }
    func files(forDatabaseMatrixSelection objects: NSMutableArray) -> NSMutableArray? { nil }
    func files(forDatabaseOutlineSelection objects: NSMutableArray) -> NSMutableArray? {
        objects.addObjects(from: selection.map(\.image))
        return NSMutableArray(array: selection.map(\.path))
    }
}
extension NSMutableArray {
    func removeDuplicatedStrings(inSyncWithThisArray: NSMutableArray) {}
}

@MainActor final class ArchiveImport {
    let browser: BrowserController
    let preferences: any PreferenceStore
    init(browser: BrowserController, preferences: any PreferenceStore) { (self.browser, self.preferences) = (browser, preferences) }
CHOSEN
}

let shown = DicomDatabase("/isix-probe/shown"), other = DicomDatabase("/isix-probe/other")
let browser = BrowserController()
browser.database = shown
func settings(_ quality: Int) -> MemoryPreferences {
    let rows: [[String: Any]] = [["modality": "default", "compression": 3, "quality": quality]]
    return MemoryPreferences(["CompressionSettings": rows, "CompressionSettingsLowRes": rows, "CompressionResolutionLimit": 512])
}
let stored = (path: "/isix-probe/shown/DATABASE.noindex/10000/1.dcm", image: DicomImage(shown, side: 512))
let found = (path: "/isix-probe/other/DATABASE.noindex/10000/1.dcm", image: DicomImage(other, side: 512))
let linked = (path: "/isix-probe/archive/1.dcm", image: DicomImage(shown, side: 512))
let picture = (path: "/isix-probe/archive/2.jpg", image: DicomImage(shown, side: 512, type: "IMAGE"))
let conversion = DatabaseIngest.process.conversion

@MainActor func convert(_ selection: [(path: String, image: DicomImage)], _ mode: FileConversionMode, quality: Int = 1, answering answer: Int = 1) -> [String]? {
    browser.selection = selection
    conversion.batches = []
    HorosAlertPanel.said = []
    HorosAlertPanel.answer = answer
    ArchiveImport(browser: browser, preferences: settings(quality)).convertSelection(nil, mode: mode)
    check(conversion.batches.count <= 1 && conversion.batches.allSatisfy { $0.mode == mode }, "one batch of the command asked for")
    return conversion.batches.first?.files
}

for mode in [FileConversionMode.compress, .decompress] {
    check(convert([stored, found, picture], mode) == [stored.path, found.path] && HorosAlertPanel.said.isEmpty,
          "the files of databases are converted at once")
    check(convert([linked, stored, found], mode) == [stored.path, found.path], "the default answer leaves the linked file out")
    check(HorosAlertPanel.said.count == 1 && HorosAlertPanel.said[0].contains(": 1.")
          && HorosAlertPanel.buttons == ["Skip Linked Files", "Cancel", "Convert the Originals"], "asked once, with how many")
    check(HorosAlertPanel.said[0].contains("cannot be undone") == (mode == .compress), "the loss is said of a compression")
    check(convert([linked, stored], mode, answering: 0) == nil, "nothing is converted when the user cancels")
    check(convert([linked, stored], mode, answering: -1) == [linked.path, stored.path], "the originals only when asked for")
    check(convert([linked], mode) == nil && HorosAlertPanel.said.count == 1, "nothing is left to convert")
}
check(convert([linked], .compress, quality: 0, answering: 0) == nil && !HorosAlertPanel.said[0].contains("cannot be undone"),
      "a lossless compression loses nothing")
print("PASS: linked files are converted only when the user says so")
'''.replace('CHOSEN', chosen)

with tempfile.TemporaryDirectory(prefix='isix-convert-selection-') as folder:
    work = Path(folder)
    (work / 'main.swift').write_text(probe, encoding='utf-8')
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', str(work / 'main.swift'),
                    *isix_modules.module_flags('IsiXDatabase', work / 'modules'),
                    '-o', str(work / 'probe')], check=True, timeout=600)
    raise SystemExit(subprocess.run([str(work / 'probe')], timeout=60).returncode)
