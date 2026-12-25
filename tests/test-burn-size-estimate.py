#!/usr/bin/env python3
"""The medium size estimate counts what goes on the medium, and nothing else.

Links the BurnerWindowController.o the application is built from, and the
IsiXPreferences module that registers its defaults (DefaultsOsiriX.o at a
revision that still has it), into tools/probe-burn-size-estimate.m and runs
-estimateFolderSize: over synthetic selections - small and large files, Unicode
names - with the launcher preference absent (the app's registered value),
true and false (a value persisted by an older version), Weasis on and off, and
a supplementary folder on, off, pointing nowhere and at a path longer than 300 bytes
(its size used to be read through a 300-byte buffer). The oracle is computed
from the files themselves with the estimate's own units: each file's size in
KiB rounded down, the files shipped with the optional viewer, `du -sk` of the supplementary folder, the
sum shown in MB with two decimals.

No launcher is put on the medium, so no case may count one.

    python3 tests/test-burn-size-estimate.py                 # the built objects
    python3 tests/test-burn-size-estimate.py --revision REV  # the sources at REV

Against a revision that predates this count, the cases that count the launcher fail by
exactly 8 x 1024 KiB.

BurnerWindowController is Swift. Its object, as the application
builds it, goes into a library with the HorosObjCException and HorosAlertPanel
objects it calls and stand-ins for the Swift classes of the module it names:
the anonymization classes, ThreadsManager (Swift), SelectionMovieExport
(Swift), DicomStudy (Swift), AppController (Swift), BrowserController (Swift) and the single
entry, DatabaseIngest. The estimate reaches none of them; it reads the
preferences through the process graph, whose stand-in hands out the standard
preferences the probe sets. A Swift symbol of the module that no stand-in provides is
named as a failure before the probe runs. The probe sets the same `files` and
`sizeField` of the Swift class. --revision still recompiles the Objective-C
source of a revision from before the Swift translation.
"""
import argparse
import atexit
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import object_probe  # noqa: E402
sys.path.insert(0, str(ROOT / "tests"))
from sources import is_swift  # noqa: E402

SOURCES = {"BurnerWindowController": "Horos/Sources/BurnerWindowController.m"}
# Before the defaults moved to the IsiXPreferences module.
FORMER_DEFAULTS = "Horos/Sources/DefaultsOsiriX.m"
# The Swift classes of module Horos that BurnerWindowController.swift calls
# directly, with the signatures it calls them by.
STAND_INS = """
import AppKit
import IsiXContracts
import IsiXPreferences
public final class DICOMFolderExport {
    public static func installPortableViewer(at folder: String, expected: Set<String>, cancelled: () -> Bool) throws {
        fatalError("estimating space must not install the viewer")
    }
    static func presentUnlistedFiles(count: Int) { fatalError("estimating space writes no DICOMDIR") }
    // The databases of the objects given with the files; the estimate has the files alone.
    static func databases(of images: [NSManagedObjectID]) -> [DicomDatabase] { [] }
    static func perform(on databases: ArraySlice<DicomDatabase>, _ body: () -> Void) { body() }
}
@objc(BurnSizeProbeAnonymizationPanelController) public class AnonymizationPanelController: NSObject {
    @objc public var end: Int32 = 0
    @objc public var anonymizationViewController: AnonymizationViewController!
}
@objc(BurnSizeProbeAnonymizationViewController) public final class AnonymizationViewController: NSObject {
    public func tagsValues() -> [Any]! { return [] }
}
@objc(BurnSizeProbeAnonymization) public final class Anonymization: NSObject {
    @discardableResult public class func showPanel(forDefaultsKey defaultsKey: String?, modalFor window: NSWindow?, modalDelegate delegate: Any?,
                                                   didEnd sel: Selector?, representedObject: Any?) -> AnonymizationPanelController? { return nil }
    public class func anonymizeFiles(_ files: NSArray?, dicomImages: NSArray?, toPath dirPath: String?, withTags intags: NSArray?,
                                     error outError: NSErrorPointer) -> NSDictionary? { return nil }
}
@objc(BurnSizeProbeAnonymizationErrorPresenter) public final class AnonymizationErrorPresenter: NSObject {
    public static func present(error supplied: NSError?) {}
}
// The studies a retrieve left incomplete, which a burn asks about before it starts; the estimate asks nothing.
@MainActor final class IncompleteStudyMarks: NSObject {
    static let shared = IncompleteStudyMarks()
    func confirmsLeaving(_ images: [NSManagedObject?], title: String) -> Bool { fatalError("estimating space must not ask about a study") }
}
// The App Store edition's access to a disc, which a burn onto one asks for before it writes; the estimate writes nothing.
@objc(BurnSizeProbeSandboxFileAccess) public final class SandboxFileAccess: NSObject {
    static let isSandboxed = false
    @MainActor static func ask(forVolume path: String, message: String) -> URL? { fatalError("estimating space must not ask for a volume") }
}
// The password sheet of a burn, which the estimate never opens.
@MainActor final class ZIPEncryptionChoice: NSView {
    static func show(in sheet: NSWindow) {}
}
@objc(BurnSizeProbeThreadsManager) public final class ThreadsManager: NSObject {
    public class func `default`() -> ThreadsManager! { return nil }
    public func addThreadAndStart(_ thread: Thread!) {}
}
// AppController is Swift; the Weasis branch asks it for the viewer's folder.
@objc(BurnSizeProbeAppController) public final class AppController: NSObject {
    public class func shared() -> AppController! { return nil }
    public func weasisBasePath() -> String! { return nil }
}
// Horos is Swift; the Weasis branch asks it for the customization folders.
@objc(BurnSizeProbeHoros) public final class Horos: NSObject {
    public static func weasisCustomizationPaths() -> [String] { return [] }
}
// BrowserController is Swift; the estimate never reaches the browser, the
// object only names the class for the messages the burn itself sends it and
// for the field it writes itself into, the browser's unretained copy of its
// burner. The field is of the burner's class, which only the object defines,
// so the stand-in keeps a field of the same size in the same place, the first
// after NSObject's, and the offset the object reads is given under the
// application's symbol (browser_field_offsets()).
@objc(BurnSizeProbeBrowserController) public final class BrowserController: NSObject {
    final unowned(unsafe) var burnerWindowControllerField: AnyObject?
    final lazy var reports = StudyReports()
}
@objc(BurnSizeProbeDicomImage) public final class DicomImage: NSObject {}
// The HTML pages of a burn, which the estimate does not make: the signatures of SelectionMovieExport.swift.
struct ExportGap: Sendable {
    let image: String
    let reason: String
}
struct SelectionMovieExport: Sendable {
    let preferences: any PreferenceStore
    init(preferences: any PreferenceStore = PreferencesSource.process.preferences) { self.preferences = preferences }
    func writeSeries(of images: [DicomImage], to path: String, html createHTML: Bool, browser: BrowserController?,
                     seriesPaths: NSMutableDictionary?) throws -> (wroteFiles: Bool, gaps: [ExportGap]) {
        fatalError("estimating space must not make the pages")
    }
    static func present(_ gaps: [ExportGap]) { fatalError("estimating space leaves nothing out of the pages") }
}
// The documents of an anonymized medium; without a database, the estimate asks for none.
struct AnonymizationDocuments {
    enum Choice { case leaveOut, include, cancel }
    let others: [Int]
    let count: Int
    let seriesNames: [String]
    init(of images: [DicomImage?]) { (others, count, seriesNames) = (Array(images.indices), 0, []) }
    @MainActor func choose() -> Choice { .cancel }
}
// The fields an anonymized medium would still identify the patient by; the estimate has none.
@MainActor enum AnonymizationIdentityLeft {
    static func confirm(_ tags: NSArray?, paths: [String], images: [DicomImage?]) -> NSArray? { tags }
}
// The reports opened in the session, which the burn archives again and asks for on a shared database.
struct OpenedSharedReports {
    var rowsConvertingTheirSR: Set<NSManagedObjectID> = []
    func associateEditedDocuments(in database: DicomDatabase?) {}
}
@MainActor final class StudyReports {
    nonisolated init() {}
    func openedSharedReports(for images: [DicomImage] = []) -> OpenedSharedReports { return OpenedSharedReports() }
    func archivingReports(of images: [DicomImage]) -> [DicomImage] { return images }
}
@objc(BurnSizeProbeDicomStudy) public final class DicomStudy: NSObject {
    @objc public dynamic class func displaySeries(withSOPClassUID uid: String!, andSeriesDescription description: String!) -> Bool {
        return true
    }
    public func reportPDFInTmp(fromItsSR: Bool = false) throws -> String? { return nil }
}
// The failure of a report's conversion, which the burn logs.
enum StudyDocumentError: Error {
    static func exception(of error: Error) -> NSException {
        return NSException(name: .genericException, reason: nil, userInfo: nil)
    }
}
// The window reads the burn's options from the preferences of the process
// graph, which are the standard preferences the probe sets.
final class ProcessGraph: Sendable {
    static let process = ProcessGraph()
    private init() {}
    var preferences: UserDefaults { UserDefaults.standard }
    // The database window's graph, which the burner keeps from its
    // initializers, and the browser's database the burn thread reads; the
    // estimate reaches neither.
    @MainActor var browserWindow: BrowserWindowGraph? { nil }
    var browserDatabase: DicomDatabase? { nil }
}
@MainActor final class BrowserWindowGraph {
    let processGraph: ProcessGraph
    let browser: BrowserController
    init(browser: BrowserController, processGraph: ProcessGraph) {
        self.browser = browser
        self.processGraph = processGraph
    }
    var database: DicomDatabase? { nil }
}
// The Sources list of the database window, which a burn tells of the volume
// it writes so that the list does not read it meanwhile; the estimate never
// reaches it.
@MainActor final class SourceList: NSObject {
    func beginWriting(volumeAtPath path: String) {}
    func endWritingVolumes() {}
}
// The single entry converts the files of a burn; the estimate never reaches it.
struct DatabaseIngest {
    static let process = DatabaseIngest()
    var browserDatabase: DicomDatabase? { nil }
    func fileConverting(of database: DicomDatabase?) -> any DatabaseFileConverting { fatalError("not reached by the estimate") }
}
"""


def browser_field_offsets(obj, folder):
    """An object that defines the direct field offsets `obj` reads of the
    browser's copy of its burner: the offset of the stand-in's one field, which
    follows NSObject's isa. None when `obj` reads none."""
    listing = subprocess.run(["nm", "-u", "-j", str(obj)], check=True, capture_output=True, text=True).stdout
    symbols = sorted(set(re.findall(r"^_(\$s5Horos17BrowserControllerC\w*_burner\w*Wvd)$", listing, re.M)))
    if not symbols:
        return None
    source, built = folder / "browser_field_offsets.c", folder / "browser_field_offsets.o"
    source.write_text("".join('const long BrowserFieldOffset%d __asm__("_%s") = sizeof(void *);\n' % (index, symbol)
                              for index, symbol in enumerate(symbols)))
    subprocess.run(["xcrun", "clang", "-target", "arm64-apple-macos26.0", "-c", str(source), "-o", str(built)], check=True)
    return built


def undefined_module_symbols(image):
    """The Swift symbols of module Horos that `image` references and does not define."""
    listing = subprocess.run(["nm", "-u", str(image)], check=True, capture_output=True, text=True).stdout
    return {line.strip() for line in listing.splitlines() if line.strip().startswith("_$s5Horos")}
parser = argparse.ArgumentParser()
parser.add_argument("--revision")
parser.add_argument("--configuration", default="Debug")
arguments = parser.parse_args()
if arguments.revision and subprocess.run(["git", "-C", str(ROOT), "cat-file", "-e", f"{arguments.revision}:{FORMER_DEFAULTS}"],
                                         capture_output=True).returncode == 0:
    SOURCES["DefaultsOsiriX"] = FORMER_DEFAULTS

work = Path(tempfile.mkdtemp(prefix="horos-burn-estimate-"))
# Removed however the test ends, skips included.
atexit.register(shutil.rmtree, work, ignore_errors=True)
objects = []
for name, source in SOURCES.items():
    if arguments.revision:
        try:
            command = object_probe.compile_command(source, arguments.configuration)
        except LookupError as error:
            print(f"needs a build log with the compile command: {error}", file=sys.stderr)
            raise SystemExit(2)
        copy = object_probe.revision_source(source, arguments.revision, work / "src" / Path(source).name)
        obj = work / f"{name}.o"
        object_probe.compile_source(command, copy, obj)
    else:
        obj = object_probe.app_object(name, arguments.configuration)
        if obj is None:
            print(f"needs a built {name}.o", file=sys.stderr)
            raise SystemExit(2)
    objects.append(obj)
# The internal modules, for the probe's target: the probe registers the defaults
# through IsiXPreferences, and the Swift object and its stand-ins import it and
# IsiXContracts.
import isix_modules  # noqa: E402
MODULES = work / "IsiXPreferences"
MODULE_TARGET = ["-target", "arm64-apple-macos26.0"]
if "DefaultsOsiriX" not in SOURCES:
    objects += [isix_modules.build_module("IsiXPreferences", MODULES, MODULE_TARGET), "-L/usr/lib/swift"]
support = object_probe.app_object("N2Debug", arguments.configuration)
if support is None:
    print("needs a built N2Debug.o", file=sys.stderr)
    raise SystemExit(2)
if is_swift("BurnerWindowController") and not arguments.revision:
    # The Swift object calls these; the Swift classes of the module it names
    # directly are stood in for under other Objective-C names.
    helpers = [object_probe.app_object(name, arguments.configuration) for name in ("HorosObjCException", "HorosAlertPanel")]
    if None in helpers:
        print("needs built HorosObjCException.o and HorosAlertPanel.o", file=sys.stderr)
        raise SystemExit(2)
    stand_ins = work / "stand_ins.swift"
    # The guards the object calls are the module's own members of HorosObjCException.
    import objc_exception_guards  # noqa: E402
    stand_ins.write_text(STAND_INS + objc_exception_guards.source(log=False).replace("import Foundation\n", "", 1))
    bridging = work / "bridging.h"
    bridging.write_text("#import <Foundation/Foundation.h>\n#import \"%s\"\n@interface DicomDatabase : NSObject\n@end\n"
                        % (ROOT / "Horos/Sources/HorosObjCException.h"))
    # The object asks IsiXDatabase why a volume refuses to be written.
    module_flags = (isix_modules.module_flags("IsiXContracts", MODULES, MODULE_TARGET)
                    + isix_modules.module_flags("IsiXPreferences", MODULES, MODULE_TARGET)
                    + isix_modules.module_flags("IsiXDatabase", MODULES, MODULE_TARGET))
    # The main-actor hop of the SDK callbacks is the module's own function.
    # PreferencesSource is the application's own, over the stand-in graph.
    burner = object_probe.swift_dylib([stand_ins, ROOT / "Horos/Sources/ExportArchive.swift", ROOT / "Horos/Sources/MainActorCallbacks.swift",
                                       ROOT / "Horos/Sources/PreferencesSource.swift"],
                                      [objects[0]] + helpers + [o for o in [browser_field_offsets(objects[0], work)] if o],
                                      work / "libBurnerWindowController.dylib",
                                      bridging_header=bridging,
                                      frameworks=("Cocoa", "DiscRecording", "DiscRecordingUI"), flags=module_flags)
    # A Swift class of the module the object came to name after these stand-ins
    # were written would stop the probe at load time with one dyld line; name them all.
    missing = undefined_module_symbols(burner)
    if missing:
        names = subprocess.run(["xcrun", "swift-demangle"], input="\n".join(sorted(missing)), capture_output=True,
                               text=True).stdout.splitlines()
        print("FAIL: BurnerWindowController.o needs Swift symbols of module Horos that no stand-in provides:")
        for name in names:
            print("  ", name)
        raise SystemExit(1)
    objects[0] = burner
probe = object_probe.link_probe(ROOT / "tools/probe-burn-size-estimate.m", objects + [support], work / "probe",
                                frameworks=("Cocoa", "DiscRecording", "DiscRecordingUI", "IOKit", "AVFoundation", "Metal"))

# The selection: small, large and Unicode-named files.
selection = work / "selection"
selection.mkdir()
sizes = {"tiny.dcm": 300, "exactly-one-kib.dcm": 1024, "medium.dcm": 700_123, "large.dcm": 9_500_000,
         "estudo-coração-é.dcm": 2_048_001, "画像-日本語.dcm": 65_536}
files = []
for name, size in sizes.items():
    path = selection / name
    with open(path, "wb") as handle:
        handle.truncate(size)
        handle.seek(0)
        handle.write(b"DICM")
    files.append(str(path))
supplementary = work / "supplementary"
(supplementary / "sub").mkdir(parents=True)
(supplementary / "readme.txt").write_bytes(os.urandom(3000))
(supplementary / "sub" / "viewer.bin").write_bytes(os.urandom(1_200_000))
supplementary_kib = int(subprocess.run(["/usr/bin/du", "-sk", str(supplementary)], capture_output=True, text=True,
                                       check=True).stdout.split()[0])
# du's line for this one does not fit the 300 bytes the size used to be read through.
long_supplementary = work / "supplementary-long"
while len(str(long_supplementary).encode()) <= 400:
    long_supplementary = long_supplementary / "pasta suplementar com um nome bem comprido, ção"
long_supplementary.mkdir(parents=True)
(long_supplementary / "notes.bin").write_bytes(os.urandom(500_000))
long_kib = int(subprocess.run(["/usr/bin/du", "-sk", str(long_supplementary)], capture_output=True, text=True,
                              check=True).stdout.split()[0])

cases = []
for launcher in ("absent", True, False):
    for weasis in (False, True):
        for extra in ("off", "on", "missing", "long"):
            defaults = {"BurnWeasis": weasis}
            if launcher != "absent":
                defaults["BurnOsirixApplication"] = launcher
            if extra == "on":
                defaults.update(BurnSupplementaryFolder=True, SupplementaryBurnPath=str(supplementary))
            elif extra == "long":
                defaults.update(BurnSupplementaryFolder=True, SupplementaryBurnPath=str(long_supplementary))
            elif extra == "missing":
                defaults.update(BurnSupplementaryFolder=True, SupplementaryBurnPath=str(work / "nowhere"))
            else:
                defaults.update(BurnSupplementaryFolder=False)
            cases.append({"name": f"launcher={launcher} weasis={weasis} supplementary={extra}", "files": files,
                          "defaults": defaults, "weasis": weasis, "extra": extra})
cases.append({"name": "empty selection, launcher=True", "files": [], "defaults": {"BurnOsirixApplication": True},
              "weasis": False, "extra": "off"})
(work / "cases.json").write_text(json.dumps(cases))
failures = []

def check_estimates(package_kib):
    run = subprocess.run([str(probe), str(work / "cases.json")], capture_output=True, text=True, timeout=120)
    if run.returncode != 0:
        print(run.stdout[-2000:], run.stderr[-4000:])
        raise SystemExit(1)
    results = {r["name"]: r for r in json.loads(run.stdout.strip().splitlines()[-1])}
    print(f"objects under test: {', '.join(str(o) for o in objects)}")

    PATTERN = re.compile(r"No of files: (\d+)\s+Files size \(without compression\): ([\d.]+)MB")
    for case in cases:
        text = results[case["name"]]["text"]
        match = PATTERN.search(text)
        if not match:
            failures.append(f"{case['name']}: unreadable estimate {text!r}")
            continue
        kib = sum(os.path.getsize(f) // 1024 for f in case["files"])
        if case["weasis"]:
            kib += package_kib
        if case["extra"] == "on":
            kib += supplementary_kib
        elif case["extra"] == "long":
            kib += long_kib
        expected = f"{kib / 1024.0:3.2f}"
        count, shown = int(match.group(1)), match.group(2)
        if count != len(case["files"]) or shown != expected:
            shown_kib = float(shown) * 1024
            failures.append(f"{case['name']}: shows {count} files, {shown} MB; expected {len(case['files'])} files, "
                            f"{expected} MB (difference {shown_kib - kib:+.0f} KiB)")

if arguments.revision:
    check_estimates(17 * 1024)
else:
    # The command-line probe's resource directory is the folder containing it.
    check_estimates(0)
    package = work / "weasis"
    for name in ("Autorun.inf", "Licence.txt", "Readme.txt", "viewer-linux.sh", "viewer-win32.exe",
                 "viewer-win32.l4j.ini", "weasis/weasis-launcher.jar", "weasis/felix.jar", "weasis/substance.jar",
                 "weasis/conf/config.properties", "weasis/bundle/weasis-dicom-codec-3.6.0.jar.xz",
                 "weasis/bundle/weasis-dicom-explorer-3.6.0.jar.xz"):
        file = package / name
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_bytes(bytes(1024))
    check_estimates(12)
    with (package / "weasis" / "bundle" / "extra").open("wb") as f:
        f.truncate(22 * 1024 * 1024)
    check_estimates(22 * 1024 + 12)

for failure in failures:
    print("FAIL:", failure)
if failures:
    print(f"{len(failures)} failure(s)")
    raise SystemExit(1)
print(f"PASS: {len(cases)} selections (small, large and Unicode files; launcher preference absent, true and false; "
      "Weasis on and off; supplementary folder on, off, missing and at a path over 400 bytes) estimate exactly the "
      "files, Weasis and the "
      "supplementary folder, and never a launcher")
