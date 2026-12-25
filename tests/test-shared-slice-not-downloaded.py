#!/usr/bin/env python3
"""A slice whose shared-database file did not come is asked for again, and is no slice to correct.

Compiled with doubles of the databases, of the pixels and of the viewer: the
real request of a DCMPix for its shared file (DCMPix+Loading.swift,
DCMPix+Database.swift), the real decoding of a series (SeriesDecoding), the
real volume check (SeriesVolumeCheck) and the module's rules they use.

* a slice whose first request fails keeps its path and says why it is empty; it
  loads on a read after the interval, and says nothing any more;
* with the server out of reach, repeated reads of a slice within the interval
  make one request, and the main thread asks for no other slice either;
* 44 readers never have more than 8 requests to a database at once, and the
  slices of a series that failed are asked for once more at the end of its load,
  which gives up after three refusals in a row;
* a sagittal series without the pixels of its first or its last slice is not a
  volume, and the slice is left as it is; a scout at its end is still corrected;
* a series with a first or last slice of another matrix is a volume the first
  time it is asked, without that slice, in every phase of a 4D series; one whose
  phases do not all have it, one that would be left with too few slices and one
  the viewer cannot change keep all their slices and are no volume. What leaves
  the slice out of the viewer is test-dicom-tag-sorting.py's;
* a menu is told whether its command would find a volume without a slice, a
  pixel, a position or the post-processed mark changed, without a wait and
  without a request to the server, and is told no while the series loads;
* a 3D viewer refused for slices without their file says how many there are, and
  nothing of the orientation or the position every image starts with, which a
  slice without its file still has; a series whose own slices have other
  orientations says so, as before (ViewerStackArrangement.warning(),
  ThreeDViewerLauncher.swift).

Exit 2 (skipped) without swiftc.
"""
from pathlib import Path
import importlib.util
import shutil
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('swift_idiom_indicator', ROOT / 'tools/swift-idiom-indicator.py')
indicator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(indicator)


def read(name):
    return (ROOT / 'Horos/Sources' / name).read_text(encoding='utf-8')


def member(source, signature):
    """A declaration of Swift, from `signature` through its closing brace."""
    at = source.index(signature)
    code = indicator.swift_code(source)
    depth, index = 0, code.index('{', source.index('\n', at) - 2)
    while True:
        depth += {'{': 1, '}': -1}.get(code[index], 0)
        index += 1
        if depth == 0:
            return source[at:index]


DOUBLES = r'''
import Foundation
import Synchronization

func _N2LogExceptionImpl(_ e: NSException, _ stack: Bool, _ function: String) {}
enum HorosObjCException {
    static func caught(_ body: () -> Void) -> NSException? { body(); return nil }
}

// MARK: The databases

class NSManagedObject: NSObject {}
final class DicomImage: NSManagedObject, @unchecked Sendable {
    let number: Int, columns: Int
    init(_ number: Int, columns: Int = 2) { (self.number, self.columns) = (number, columns) }
    func completePath() -> String? { "/data/\(number)" }
    func width() -> NSNumber? { columns as NSNumber }
    func height() -> NSNumber? { 2 }
}
class DicomDatabase: @unchecked Sendable {
    func isLocal() -> Bool { true }
    func object(withID id: Int) -> Any? { DicomImage(id) }
    func performBlockAndWait(_ block: () -> Void) { block() }
}
/// A shared database whose server refuses the requests `refuses` says, by the slice and how many were made for it before.
final class RemoteDicomDatabase: DicomDatabase, @unchecked Sendable {
    struct Asked { var of: [Int: Int] = [:], now = 0, most = 0 }
    let asked = Mutex(Asked())
    let imageRequests = SharedImageRequests()
    let refuses: @Sendable (Int, Int) -> Bool
    init(refuses: @escaping @Sendable (Int, Int) -> Bool) { self.refuses = refuses }
    var requests: Int { asked.withLock { $0.of.values.reduce(0, +) } }
    override func isLocal() -> Bool { false }
    func cachedFile(of image: DicomImage) -> String? { nil }
    func cacheData(for image: DicomImage?, maxFiles: Int) -> String? {
        let number = image!.number
        let before = asked.withLock { asked in
            asked.now += 1; asked.most = max(asked.most, asked.now)
            defer { asked.of[number, default: 0] += 1 }
            return asked.of[number] ?? 0
        }
        Thread.sleep(forTimeInterval: 0.005)
        asked.withLock { $0.now -= 1 }
        return refuses(number, before) ? nil : "/cache/\(number)"
    }
}
nonisolated(unsafe) var opened = DicomDatabase()
func databaseOfRow(_ id: Int?) -> DicomDatabase? { opened }
func privateQueueDatabase(_ database: DicomDatabase?) -> DicomDatabase? { database }

// MARK: The pixels

final class DCMPix: NSObject, @unchecked Sendable {
    let horos_checking: NSRecursiveLock? = NSRecursiveLock()
    var horos_imageObjectID: Int?
    var horos_sharedFileRetry = SharedFileRetry()
    var horos_fImage: UnsafeMutablePointer<Float>?
    var missingPixelsReason: String?
    var srcFile: String?
    var width = 0, height = 0
    /// The width the database gives its image.
    var columns = 2
    /// As every image starts: axial.
    var axes: [Float] = [1, 0, 0, 0, 1, 0, 0, 0, 1], place: [Float] = [0, 0, 0]
    var pixelSpacingX = 1.0, pixelSpacingY = 1.0, isRGB = false
    /// Found again from the pixels when set to 0.
    var maxValueOfSeries: Float { get { 9 } set {} }
    var minValueOfSeries: Float { get { 1 } set {} }
    var changes = 0
    var originX: Double { Double(place[0]) }
    var originY: Double { Double(place[1]) }
    var originZ: Double { Double(place[2]) }
    func orientationDouble(_ o: inout [Double]) { o = axes.map(Double.init) }
    /// Whether its file, once read, says where the image is.
    var isOriginDefined: Bool { horos_fImage != nil }
    let horos_isBonjour = true
    init(shared number: Int?) {
        horos_imageObjectID = number
        srcFile = number.map { "/server/\($0)" }
    }
    func releaseParsedFile() {}
    func setPixels() {
        (width, height) = (2, 2)
        horos_fImage = .allocate(capacity: 4)
        horos_fImage!.update(repeating: 5, count: 4)
    }
    func checkLoad() {
        horos_checking?.lock()
        defer { horos_checking?.unlock() }
        guard horos_fImage == nil, horos_imageObjectID != nil, fetchSharedFile() else { return }
        setPixels()
    }
    var fImage: UnsafeMutablePointer<Float>! { checkLoad(); return horos_fImage }
    var pwidth: Int { checkLoad(); return width }
    var pheight: Int { checkLoad(); return height }
    func orientation(_ o: inout [Float]) { o = axes }
    func setOrientation(_ o: inout [Float]) { axes = o; changes += 1; patientOrientation = nil }
    /// The letters of a projection, which an image given a plane loses.
    var patientOrientation: String?
    func origin(_ o: inout [Float]) { o = place }
    func setOrigin(_ o: inout [Float]) { place = o; changes += 1 }
    func computePixMinPixMax() {}
    func kill8bitsImage() {}
    /// A blanked image measures no more what its file says, and shows none of its overlays.
    var edited = false, overlayLayer: String? = "of the file"
    func pixelsWereEdited() { edited = true }
    func relocatePixels(to pixels: UnsafeMutablePointer<Float>) { horos_fImage = pixels }
}
enum DicomFile {
    @discardableResult
    static func isDICOMFile(_ file: String?, compressed: UnsafeMutablePointer<ObjCBool>) -> Bool { compressed.pointee = true; return true }
}
enum BrowserController { static func isItCD(_ path: String?) -> Bool { false } }

// MARK: The viewer

@MainActor final class ImageView {
    var needsDisplay = false
    func setIndex(_ i: Int) {}
    func sendSyncMessage(_ i: Int) {}
}
@MainActor struct ViewerSortedFrame {
    /// The viewer shows its phases without the slice, unless another window uses its volume.
    static func leaveOut(slice index: Int, of viewer: ViewerController) -> Bool {
        guard !viewer.refusesChange else { return false }
        viewer.phases = viewer.phases.map { phase in phase.enumerated().filter { $0.offset != index }.map(\.element) }
        return true
    }
}
@MainActor enum HorosAlertPanel {
    static var said: String?
    static func run(title: String?, message: String?, defaultButton: String?, alternateButton: String?, otherButton: String?) { said = message }
}
@MainActor final class ViewerController {
    var phases: [[DCMPix]] { didSet { lists = phases.map { NSMutableArray(array: $0) } } }
    /// The same list each time it is asked for, as the application's.
    private var lists: [NSMutableArray]
    var refusesChange = false
    var horos_movieCount: Int { phases.count }
    let horos_blending: ViewerController? = nil
    func reconstructionOrderWarning() -> String? { ViewerStackArrangement(viewer: self).warning() }
    var horos_loadingThread: Thread?, horos_isDataVolumicIn4DLevel = 0, horos_postprocessed = false
    var horos_maxMovieIndex: Int { phases.count }
    let horos_curMovieIndex = 0
    let horos_imageView: ImageView? = ImageView()
    init(_ phases: [DCMPix]...) { (self.phases, lists) = (phases, phases.map { NSMutableArray(array: $0) }) }
    func horos_pixList(at x: Int) -> NSMutableArray? { lists[x] }
    func horos_pixArray(_ x: Int) -> [DCMPix] { phases[x] }
    func horos_fileList(at x: Int) -> NSMutableArray? {
        NSMutableArray(array: phases[x].enumerated().map { DicomImage($0.offset, columns: $0.element.columns) })
    }
    var loaded = true, waits = 0
    func checkEverythingLoaded() { waits += 1 }
    func isEverythingLoaded() -> Bool { loaded }
    func refresh() {}
    func isDataVolumicIn4D(_ check4D: Bool, checkEverythingLoaded c: Bool, tryToCorrect: Bool) -> Bool {
        SeriesVolumeCheck(viewer: self).isVolumic(allTimePoints: check4D, waitForLoading: c, tryToCorrect: tryToCorrect)
    }
}
'''

DRIVER = r'''
import Foundation
import Synchronization

nonisolated(unsafe) var failed = false
func check(_ ok: Bool, _ message: String) { if !ok { print("FAIL: " + message); failed = true } }

/// `body` on a thread that is not the main one, as the loaders are.
func elsewhere(_ body: @escaping () -> Void) {
    nonisolated(unsafe) let body = body
    let done = DispatchSemaphore(value: 0)
    Thread { body(); done.signal() }.start()
    done.wait()
}
let reason = MissingPixelsReason.reasonForSharedFileNotDownloaded()

func requests() {
    // The first request fails, the second gives the file.
    var server = RemoteDicomDatabase { _, before in before == 0 }
    opened = server
    let slice = DCMPix(shared: 1)
    elsewhere {
        slice.checkLoad()
        check(slice.horos_fImage == nil && slice.srcFile == "/server/1" && slice.missingPixelsReason == reason && slice.lacksSharedFile,
              "a slice not downloaded lost its path or does not say so: \(slice.srcFile ?? "nil") \(slice.missingPixelsReason ?? "nil")")
        let later = ProcessInfo.processInfo.systemUptime + SharedFileRetry.interval + 0.1
        check(slice.fetchSharedFile(clock: { later }) && slice.srcFile == "/cache/1" && slice.missingPixelsReason == nil,
              "a slice is not asked for again after the interval: \(slice.srcFile ?? "nil")")
        slice.checkLoad()
        check(slice.horos_fImage != nil && !slice.lacksSharedFile, "the slice did not load")
    }

    // The server is out of reach.
    server = RemoteDicomDatabase { _, _ in true }
    opened = server
    let lost = DCMPix(shared: 1), next = DCMPix(shared: 2)
    elsewhere { for _ in 0..<20 { lost.checkLoad() } }
    for _ in 0..<20 { _ = lost.fImage; _ = lost.pwidth; _ = next.fImage }
    check(server.requests == 1, "\(server.requests) requests to a server out of reach within the interval")
    check(next.missingPixelsReason == reason && next.srcFile == "/server/2", "a slice the main thread did not ask for does not say why it is empty")

    // 44 readers, one slice in four refused the first time.
    server = RemoteDicomDatabase { number, before in number % 4 == 0 && before == 0 }
    opened = server
    let slices = (0..<44).map { DCMPix(shared: $0) }
    let readers = DispatchGroup()
    for slice in slices {
        readers.enter()
        Thread { slice.checkLoad(); readers.leave() }.start()
    }
    readers.wait()
    let most = server.asked.withLock { $0.most }
    check(most > 1 && most <= 8, "\(most) requests at once to one database")
    check(slices.filter(\.lacksSharedFile).count == 11, "the refused slices are not known as such")
    elsewhere { SeriesDecoding.decode(slices) }
    check(slices.allSatisfy { $0.horos_fImage != nil } && server.requests == 55,
          "the load does not ask once more for the slices that failed: \(slices.filter { $0.horos_fImage == nil }.count) missing, \(server.requests) requests")

    // A load with the server out of reach: every slice, then three more requests.
    server = RemoteDicomDatabase { _, _ in true }
    opened = server
    let progress = SeriesLoadProgress()
    let missing = (0..<44).map { DCMPix(shared: $0) }
    elsewhere { SeriesDecoding.decode(missing, progress: progress) }
    check(server.requests == 47, "\(server.requests) requests for 44 slices of a server out of reach")
    // A cancelled load asks for nothing more.
    progress.cancel()
    elsewhere { SeriesDecoding.decode(missing, progress: progress) }
    check(server.requests == 47, "a cancelled load still asks for the slices that failed")
}

/// Sagittal slices, the one at `odd` of another matrix.
func sagittal(_ count: Int = 6, odd: Int? = nil) -> [DCMPix] {
    (0..<count).map { number in
        let slice = DCMPix(shared: nil)
        slice.axes = [0, 1, 0, 0, 0, -1, -1, 0, 0]
        slice.place = [Float(number) * 3, 0, 0]
        slice.setPixels()
        if number == odd { slice.columns = 888 }
        return slice
    }
}

@MainActor func volumes() {
    func isVolume(_ slices: [DCMPix]) -> Bool { ViewerController(slices).isDataVolumicIn4D(true, checkEverythingLoaded: true, tryToCorrect: true) }
    check(isVolume(sagittal()), "six sagittal slices are not a volume")
    opened = RemoteDicomDatabase { _, _ in true }
    for end in [0, 5, 2] {
        var slices = sagittal()
        let missing = DCMPix(shared: end)
        slices[end] = missing
        check(!isVolume(slices), "a series without the pixels of slice \(end) is a volume")
        check(missing.horos_fImage == nil && missing.changes == 0, "slice \(end), without pixels, was corrected")
    }
    // A scout at the end is put in line and blanked, as before.
    let slices = sagittal(), scout = slices[5]
    scout.axes = [1, 0, 0, 0, 1, 0, 0, 0, 1]
    check(isVolume(slices) && scout.axes == slices[4].axes && scout.horos_fImage![0] == 1, "a scout at the end is no longer corrected")
    check(slices.allSatisfy { $0.edited == ($0 === scout) && ($0.overlayLayer == nil) == ($0 === scout) },
          "the blanked scout alone does not lose the measures and the overlays of its file")

    // Tried in line and given back its own plane, an image keeps the letters of its file.
    let tried = sagittal()
    tried[5].axes = [1, 0, 0, 0, 1, 0, 0, 0, 1]
    tried[5].patientOrientation = "L\\F"
    _ = ViewerController(tried).isDataVolumicIn4D(true, checkEverythingLoaded: true, tryToCorrect: false)
    check(tried[5].changes > 0 && tried[5].axes[0] == 1 && tried[5].patientOrientation == "L\\F",
          "an image tried as the end of a volume lost its Patient Orientation")

    // An end slice of another matrix.
    func ask(_ viewer: ViewerController, tryToCorrect: Bool = true) -> Bool {
        viewer.isDataVolumicIn4D(true, checkEverythingLoaded: true, tryToCorrect: tryToCorrect)
    }
    for odd in [0, 6] {
        let one = ViewerController(sagittal(7, odd: odd))
        check(!ask(one, tryToCorrect: false) && one.phases[0].count == 7, "slice \(odd) is dropped by a check that corrects nothing")
        check(ask(one) && one.phases[0].count == 6, "the series without slice \(odd), of another matrix, is no volume the first time it is asked")
        let phases = ViewerController(sagittal(7, odd: odd), sagittal(7, odd: odd))
        check(ask(phases) && phases.phases.map(\.count) == [6, 6], "slice \(odd) did not leave every phase: \(phases.phases.map(\.count))")
        let uneven = ViewerController(sagittal(7, odd: odd), sagittal(7))
        check(!ask(uneven) && uneven.phases.map(\.count) == [7, 7], "slice \(odd) of one phase left alone: \(uneven.phases.map(\.count))")
        let used = ViewerController(sagittal(7, odd: odd))
        used.refusesChange = true
        check(!ask(used) && used.phases[0].count == 7, "a series the viewer could not change is a volume")
    }
    let few = ViewerController(sagittal(5, odd: 4))
    check(!ask(few) && few.phases[0].count == 5, "a series that cannot be a volume lost a slice")
}

/// What a menu asks: the answer the correcting check gives, and nothing changed or waited for.
@MainActor func menus() {
    func scouts(_ count: Int = 6, at places: [Int]) -> [DCMPix] {
        let slices = sagittal(count)
        for place in places { slices[place].axes = [1, 0, 0, 0, 1, 0, 0, 0, 1] }
        return slices
    }
    let series: [(String, Bool, () -> [[DCMPix]])] = [
        ("a volume", true, { [sagittal()] }), ("a 4D volume", true, { [sagittal(), sagittal()] }), ("four slices", false, { [sagittal(4)] }),
        ("a first slice of another matrix", true, { [sagittal(odd: 0)] }), ("a last one in both phases", true, { [sagittal(odd: 5), sagittal(odd: 5)] }),
        ("one in one phase alone", false, { [sagittal(odd: 0), sagittal()] }), ("a middle one", false, { [sagittal(odd: 2)] }),
        ("one of five slices", false, { [sagittal(5, odd: 0)] }), ("a first scout", true, { [scouts(at: [0])] }), ("a last scout", true, { [scouts(at: [5])] }),
        ("a scout at both ends", true, { [scouts(at: [0, 5])] }), ("a scout in the middle", false, { [scouts(at: [3])] }),
        ("a scout and a middle one", false, { [scouts(at: [0, 3])] }), ("a scout in the first phase", true, { [scouts(at: [0]), sagittal()] }),
        ("a scout in the second phase", false, { [sagittal(), scouts(at: [0])] }), ("a scout in both phases", false, { [scouts(at: [0]), scouts(at: [0])] }),
    ]
    for (name, expected, make) in series {
        let viewer = ViewerController([]), phases = make()
        viewer.phases = phases
        func state() -> [[Float]] { viewer.phases.joined().map { slice in slice.axes + slice.place + (0..<4).map { slice.horos_fImage![$0] } } }
        let before = state()
        let answer = SeriesVolumeCheck(viewer: viewer).canBeVolumic()
        check(viewer.phases == phases && state() == before && phases.joined().allSatisfy { $0.changes == 0 && !$0.edited }
              && !viewer.horos_postprocessed && viewer.waits == 0, "\(name): asking for a menu changed the series or waited")
        check(answer == expected, "\(name): a menu is told \(answer)")
        check(viewer.isDataVolumicIn4D(true, checkEverythingLoaded: true, tryToCorrect: true) == answer, "\(name): a menu and its command disagree")
        viewer.loaded = false
        check(!SeriesVolumeCheck(viewer: viewer).canBeVolumic(), "\(name): a menu offers a volume command while the series loads")
    }
    let server = RemoteDicomDatabase { _, _ in true }
    opened = server
    var slices = sagittal()
    slices[5] = DCMPix(shared: 5)
    check(!SeriesVolumeCheck(viewer: ViewerController(slices)).canBeVolumic() && server.requests == 0, "a menu asks a server for a missing slice")
}

/// What a 3D viewer that does not open says.
@MainActor func refusals() {
    opened = RemoteDicomDatabase { _, _ in true }
    func missing(_ count: Int) -> String {
        "Images of this series not downloaded from the shared database: \(count). Check the connection to the other computer and try again."
    }
    func said(_ places: [Int], scout: Int? = nil, estimated: Bool = false) -> String? {
        var slices = sagittal()
        for place in places {
            slices[place] = DCMPix(shared: place)
            slices[place].checkLoad()
        }
        if let scout { slices[scout].axes = [1, 0, 0, 0, 1, 0, 0, 0, 1] }
        let viewer = ViewerController(slices)
        if estimated { ViewerStackArrangement(viewer: viewer).record(.spacing, frame: 0) }
        HorosAlertPanel.said = nil
        let launcher = Launcher(viewer: viewer)
        launcher.alert("MPR", launcher.missingSharedFilesReason() ?? "Refused.")
        return HorosAlertPanel.said
    }
    for places in [[0], [5], [2], [1, 2, 3], [0, 1, 2, 3, 4], Array(0..<6)] {
        check(said(places) == missing(places.count), "without the files of \(places) a 3D viewer says: \(said(places) ?? "nothing")")
    }
    check(said([0, 1, 2], estimated: true) == missing(3), "positions estimated for want of files are told as the reason: \(said([0, 1, 2], estimated: true) ?? "nothing")")
    let differ = "Slice orientations differ. The current order cannot be verified from slice positions.\n\n"
    check(said([], scout: 3) == differ + "Refused.", "other orientations are told as: \(said([], scout: 3) ?? "nothing")")
    check(said([0], scout: 3) == differ + missing(1), "other orientations and a missing file are told as: \(said([0], scout: 3) ?? "nothing")")
    check(said([]) == "Refused." && said([], estimated: true)?.hasPrefix("There is insufficient geometry") == true, "a whole series is judged otherwise than before")
}

requests()
MainActor.assumeIsolated { volumes(); menus(); refusals() }
print(failed ? "failed" : "ok")
'''


def main():
    loading, database, loader = read('DCMPix+Loading.swift'), read('DCMPix+Database.swift'), read('SeriesImageLoader.swift')
    failures = []
    if 'if horos_isBonjour && !fetchSharedFile() { return }' not in member(loading, 'final func loadIfNeeded()'):
        failures.append('an image of a shared database does not load through fetchSharedFile()')
    launcher = member(read('ThreeDViewerLauncher.swift'), 'private func passesChecks(')
    if not 0 < launcher.find('if let reason = missingSharedFilesReason() {') < launcher.find('for check in VolumeEligibility.checks('):
        failures.append('a 3D viewer refuses a series without some shared files for another reason')
    if shutil.which('xcrun') is None:
        print(*(f'FAIL: {failure}' for failure in failures), sep='\n')
        print('skipped: needs xcrun (swiftc)', file=sys.stderr)
        return 1 if failures else 2
    pieces = ('import Foundation\nimport Synchronization\n\nextension DCMPix {\n    '
              + '\n\n    '.join([member(loading, 'final func fetchSharedFile('), member(loading, 'final var lacksSharedFile: Bool {'),
                                 member(loading, 'final func loadSharedFileAgain()'), member(database, 'final func localFileOfSharedImage()'),
                                 member(database, 'private func sharedFile(of row')])
              + '\n}\n\n' + member(read('BrowserController+Bonjour.swift'), 'enum DatabaseImageFiles {')
              .replace(member(read('BrowserController+Bonjour.swift'), 'static func localFile(ofRow'), '')
              + '\n\n' + loader[loader.index('final class SeriesLoadProgress'):loader.index('/// The handle of one series load')]
              + loader[loader.index('private final class DecodeCursor'):loader.index("/// The loader of one viewer's series")]
              )
    order, launching = read('ViewerStackArrangement.swift'), read('ThreeDViewerLauncher.swift')
    refusals = ('import Foundation\n\n@MainActor struct ViewerStackArrangement {\n    let viewer: ViewerController\n'
                + order[order.index('    /// The order of `slices` along'):order.index('    func recordManualPositions()')].replace('private ', '')
                + '\n\n'.join(member(order, signature) for signature in ('func warning()', 'private static func origin(', 'private static func orientation('))
                + '\n}\n@MainActor struct Launcher {\n    let viewer: ViewerController\n'
                + '\n\n'.join(member(launching, signature) for signature in ('func missingSharedFilesReason()', 'func alert(_ title'))
                + '\n}\n')
    volume = read('ViewerController+VolumeCheck.swift')
    volume = 'import Foundation\n\n' + volume[volume.index('@MainActor struct SeriesVolumeCheck {'):]
    imaging = ROOT / 'Modules/IsiXImaging/Sources'
    with tempfile.TemporaryDirectory(prefix='horos-shared-slice-') as directory:
        work = Path(directory)
        files = {'doubles.swift': DOUBLES, 'pieces.swift': pieces, 'volume.swift': volume, 'refusals.swift': refusals, 'main.swift': DRIVER}
        for name, text in files.items():
            (work / name).write_text(text, encoding='utf-8')
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '5', '-target', 'arm64-apple-macos15.0',
                                '-module-cache-path', str(work / 'cache'), *(str(work / name) for name in files),
                                *(str(imaging / name) for name in ('ViewerSeriesList/SharedImageRequests.swift', 'ViewerSeriesList/SeriesLoadRules.swift',
                                                                    'ViewerPipeline/SliceStack.swift',
                                                                   'ViewerReconstruction/VolumeEligibility.swift', 'SeriesOperations/SeriesConsistency.swift')),
                                str(ROOT / 'Horos/Sources/MissingPixelsReason.swift'), '-o', str(work / 'check')],
                               capture_output=True, text=True, timeout=400)
        if built.returncode:
            failures.append('the sources do not compile with their doubles\n' + built.stderr[-4000:])
        else:
            ran = subprocess.run([str(work / 'check')], capture_output=True, text=True, timeout=120)
            if ran.returncode or ran.stdout.strip() != 'ok':
                failures.append((ran.stdout + ran.stderr).strip()[-3000:].removeprefix('FAIL: ') or f'exit {ran.returncode}')
    if failures:
        print(*(f'FAIL: {failure}' for failure in failures), sep='\n')
        return 1
    print('ok: a shared slice not downloaded keeps its path and is asked for again after the interval and at the end of the load, '
          'eight requests at once at most; a series without the pixels of an end slice is no volume and the slice is left alone; '
          'a menu is told what the volume check would find, and changes and waits for nothing; '
          'a 3D viewer says how many files are missing, and that orientations differ only when they do')
    return 0


if __name__ == '__main__':
    sys.exit(main())
