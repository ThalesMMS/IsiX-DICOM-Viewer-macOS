#!/usr/bin/env python3
"""A file is parsed once for all its frames, and let go when the load ends.

A parsed file holds its Pixel Data in memory. The images of a multiframe file
share it, in DCMPixParsedFileCache; it used to stay there until the last image
was freed, so a viewer of one file per slice kept a second copy of the whole
series for as long as it was open. And each thread that found the cache empty
parsed the file for itself.

Compiled with doubles of the pixels, of the parsed object and of the decoders:
the real cache and the real DICOM load (DCMPix+Loading.swift), the real
decoding of a series (SeriesDecoding), the exception guards and IsiXImaging.

* an image alone in its file leaves nothing in the cache after its load, also
  one refused because the file is of another image;
* the frames of one file, decoded in order or at once, parse it once, and
  nothing is left when the series is loaded;
* another window's image of the file keeps it, and is not parsed again;
* a series read again from its files parses each once more, and lets it go;
* a file that cannot be parsed is not waited for;
* a volume that is to be unmounted has its files let go, those a link leads to
  it for too, without waiting for the load of a file of another volume, whose
  files stay; a load of a file of its own is waited for.

Exit 2 (skipped) without swiftc.
"""
from pathlib import Path
import importlib.util
import shutil
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
import isix_modules

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / 'Horos/Sources'
spec = importlib.util.spec_from_file_location('swift_idiom_indicator', ROOT / 'tools/swift-idiom-indicator.py')
indicator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(indicator)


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
import IsiXImaging

func _N2LogExceptionImpl(_ e: NSException, _ stack: Bool, _ function: String) {}
enum H264StreamDecoder { static func purgeCache(where leaves: (String) -> Bool) {} }
enum BrowserController { static func isItCD(_ path: String?) -> Bool { false } }
enum DicomFile {
    @discardableResult
    static func isDICOMFile(_ file: String?, compressed: UnsafeMutablePointer<ObjCBool>) -> Bool {
        compressed.pointee = ObjCBool(file?.contains("compressed") == true); return true
    }
}
/// The gate of the ultrasound files, with nothing to say of these.
enum IVUSTriageCache {
    struct Assessment { let appliesToFile = false, thumbnailCompatible = true, recordedError: String? = nil }
    static func assessment(ofPath path: String) -> Assessment { Assessment() }
}

/// A parsed file: the text of the file is its number of frames, and "broken" cannot be parsed.
final class DCMObject: NSObject {
    static let parses = Atomic<Int>(0)
    let frames: String
    init(frames: String) { self.frames = frames }
    static func object(contentsOfFile path: String) -> DCMObject? {
        parses.wrappingAdd(1, ordering: .relaxed)
        Thread.sleep(forTimeInterval: 0.02) // long enough for the other decoders to find the cache empty
        guard let text = try? String(contentsOfFile: path, encoding: .utf8), text != "broken" else { return nil }
        return DCMObject(frames: text)
    }
    func attributeValue(withName name: String) -> Any? {
        switch name {
        case "NumberofFrames": frames
        case "SOPInstanceUID": "1.2.3"
        case "PixelData": Data()
        default: nil
        }
    }
    func attributeValue(forKey key: String) -> Any? { nil }
}

final class DCMPix: NSObject, @unchecked Sendable {
    let srcFile: String?
    let horos_frameNo: Int
    var horos_numberOfFrames: Int32 = 0
    var horos_recordedSOPInstanceUID: NSString?
    var horos_retainedCacheGroup: ObjectIdentifier?
    var horos_cachedFileKey: NSString?
    var horos_dcmtkDcmFileFormat: AnyObject?
    var horos_notAbleToLoadImage = false, horos_fileIsOfAnotherImage = false
    var horos_pixelSpacingX = 1.0, horos_pixelSpacingY = 1.0, horos_pixelRatio = 1.0
    var horos_estimatedRadiographicMagnificationFactor = 1.0
    var loaded = false
    init(_ file: String, frame: Int = 0) { srcFile = file; horos_frameNo = frame }
    func parsedFileCacheKey() -> String! { FileRevision.cacheKey(forPath: srcFile!) ?? srcFile }
    func releaseParsedFile() { DCMPixParsedFileCache.release(self) }
    @objc class func purgeCachedDictionaries() { DCMPixParsedFileCache.purge() }
    func checkLoad() { if !loaded { loaded = loadDICOM() } }
    var lacksSharedFile: Bool { false }
    func loadSharedFileAgain() {}
    func readImageIdentification(from object: DCMObject) {}
    func loadEncapsulatedDocument(of object: DCMObject) -> Bool { false }
    func readImageAttributes(from object: DCMObject) -> NSException? { nil }
    func loadFloatingFrame(_ frame: Int, of object: DCMObject) {}
    func loadFrame(_ frame: Int, of object: DCMObject) -> NSException? { nil }
    func loadAbsentPixelData() {}
    func loadCustomImageAnnotationsPapyLink(_ file: Int32, dcmLink: DCMObject?) {}
}
'''

DRIVER = r'''
import Foundation
import Synchronization

nonisolated(unsafe) var failed = false
func check(_ ok: Bool, _ message: String) { if !ok { print("FAIL: " + message); failed = true } }

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
func file(_ name: String, _ text: String) -> String {
    let path = folder.appendingPathComponent(name)
    try! Data(text.utf8).write(to: path)
    return path.path
}
/// The files parsed while `body` runs.
func parses(_ body: () -> Void) -> Int {
    let before = DCMObject.parses.load(ordering: .relaxed)
    body()
    return DCMObject.parses.load(ordering: .relaxed) - before
}
var cached: Int { DCMPixParsedFileCache.parsedFiles.count }

// One image a file.
let alone = DCMPix(file("alone", "1"))
alone.checkLoad()
check(alone.loaded && cached == 0, "an image alone in its file left it parsed")
let refused = DCMPix(file("refused", "1"))
refused.horos_recordedSOPInstanceUID = "9.9.9"
refused.checkLoad()
check(!refused.loaded && refused.horos_fileIsOfAnotherImage && cached == 0, "an image refused left its file parsed")
let slices = (0..<40).map { DCMPix(file("compressed-\($0)", "1")) }
var count = parses { SeriesDecoding.decode(slices) }
check(count == 40 && slices.allSatisfy(\.loaded) && cached == 0, "40 slices: \(count) parses, \(cached) files kept")

// Frames of one file, in order and at once.
for name in ["plain", "compressed"] {
    let path = file(name, "64")
    let frames = (0..<64).map { DCMPix(path, frame: $0) }
    count = parses { SeriesDecoding.decode(frames) }
    check(count == 1, "\(name): 64 frames of one file parsed it \(count) times")
    check(frames.allSatisfy(\.loaded) && cached == 0, "\(name): the file is kept once its series is loaded")

    // Read again from the file, as -revert and a load do.
    frames.forEach { $0.releaseParsedFile(); $0.loaded = false }
    count = parses { SeriesDecoding.decode(frames) }
    check(count == 1 && frames.allSatisfy(\.loaded) && cached == 0, "\(name): read again: \(count) parses, \(cached) files kept")

    // An image of another window, which shares the file with the load.
    let other = DCMPix(path, frame: 3)
    other.checkLoad()
    check(cached == 1, "\(name): a frame loaded on its own does not keep the file for the others")
    frames.forEach { $0.loaded = false }
    count = parses { SeriesDecoding.decode(frames) }
    check(count == 0 && cached == 1, "\(name): a load beside another window: \(count) parses, \(cached) files kept")
    other.releaseParsedFile()
    check(cached == 0, "\(name): the last image of the file left it parsed")
}

// The pages of a document, which states no frames: the database counts them.
let document = file("compressed-document", "")
let pages = (0..<8).map { DCMPix(document, frame: $0) }
pages.forEach { $0.horos_numberOfFrames = 8 }
count = parses { SeriesDecoding.decode(pages) }
check(count == 1 && cached == 0, "8 pages of a document: \(count) parses, \(cached) files kept")

let broken = file("compressed-broken", "broken")
let lost = (0..<16).map { DCMPix(broken, frame: $0) }
SeriesDecoding.decode(lost)
check(!lost.contains(where: \.loaded) && cached == 0, "a file that cannot be parsed was loaded or kept")

// A volume to be unmounted: folders stand for two, each with a file kept.
for name in ["stick", "exam"] {
    try! FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
}
let onStick = DCMPix(file("stick/file", "2")), onExam = DCMPix(file("exam/file", "2"))
let stick = folder.appendingPathComponent("stick").path
func keptAfterPurge(of volume: String) -> (count: Int, waited: TimeInterval) {
    onStick.loaded = false; onExam.loaded = false
    onStick.checkLoad(); onExam.checkLoad()
    check(cached == 2, "\(cached) files kept of the two volumes")
    let start = Date()
    DCMPixParsedFileCache.purge(filesOfVolumeAt: volume)
    let kept = (cached, -start.timeIntervalSinceNow)
    onStick.releaseParsedFile(); onExam.releaseParsedFile()
    DCMPixParsedFileCache.parsedFiles.removeAllObjects()
    return kept
}
/// A load of `pix` that lasts while `body` runs, `seconds` at most.
func during(aLoadOf pix: DCMPix, seconds: TimeInterval, _ body: () -> Void) {
    let started = DispatchSemaphore(value: 0), end = DispatchSemaphore(value: 0), over = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
        DCMPixParsedFileCache.counted(of: pix.parsedFileCacheKey()) { started.signal(); _ = end.wait(timeout: .now() + seconds) }
        over.signal()
    }
    started.wait(); body(); end.signal(); over.wait()
}
during(aLoadOf: onExam, seconds: 3) {
    let kept = keptAfterPurge(of: stick)
    check(kept.count == 1 && kept.waited < 1, "a volume that leaves: \(kept) during a load of another")
}
during(aLoadOf: onStick, seconds: 0.5) {
    let kept = keptAfterPurge(of: stick)
    check(kept.count == 1 && kept.waited > 0.2 && kept.waited < 5, "a volume that leaves: \(kept) during a load of its own")
}
// A file whose path does not name the volume it is on, as through a link: told by its device.
let mounted = "/System/Volumes/VM"
var here = stat(), there = stat()
if stat(stick, &here) == 0, stat(mounted, &there) == 0, here.st_dev != there.st_dev {
    let key = FileRevision.cacheKey(forPath: onStick.srcFile!)!
    let linked = key.replacingOccurrences(of: "=\(here.st_dev):", with: "=\(there.st_dev):")
    let files = VolumeFiles(ofVolumeAt: mounted)
    check(linked != key && files.contains(linked) && !files.contains(key), "a file of the volume under another path stays")
}
check(keptAfterPurge(of: folder.path + "/none").count == 2, "a volume that is out took the files of the disk it was on")
print(failed ? "failed" : "ok")
'''


def main():
    if shutil.which('xcrun') is None:
        print('skipped: needs xcrun (swiftc)', file=sys.stderr)
        return 2
    loading = (SOURCES / 'DCMPix+Loading.swift').read_text(encoding='utf-8')
    loader = (SOURCES / 'SeriesImageLoader.swift').read_text(encoding='utf-8')
    pieces = ('import Foundation\nimport Synchronization\nimport IsiXImaging\n\n'
              + member(loading, 'enum DCMPixParsedFileCache {') + '\n\nextension DCMPix {\n    '
              + member(loading, 'final func loadDICOM() -> Bool {') + '\n\n    '
              + member(loading, 'private func isAloneInItsFile(') + '\n}\n\n'
              + loader[loader.index('final class SeriesLoadProgress'):loader.index('/// The handle of one series load')]
              + loader[loader.index('private final class DecodeCursor'):loader.index("/// The loader of one viewer's series")])
    target = ['-target', 'arm64-apple-macos15.0']
    with tempfile.TemporaryDirectory(prefix='horos-parsed-file-') as directory:
        work = Path(directory)
        (work / 'files').mkdir()
        flags = isix_modules.module_flags('IsiXImaging', work / 'modules', target)
        files = {'doubles.swift': DOUBLES, 'pieces.swift': pieces, 'main.swift': DRIVER}
        for name, text in files.items():
            (work / name).write_text(text, encoding='utf-8')
        (work / 'Harness.h').write_text('#import <Foundation/Foundation.h>\n#import "HorosObjCException.h"\n')
        subprocess.run(['xcrun', 'clang', '-c', '-fobjc-arc', *target, '-I', str(SOURCES), str(SOURCES / 'HorosObjCException.m'),
                        '-o', str(work / 'exception.o')], check=True)
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '5', *target, *flags, '-I', str(SOURCES),
                                '-import-objc-header', str(work / 'Harness.h'), *(str(work / name) for name in files),
                                str(SOURCES / 'HorosObjCException+Guards.swift'), str(SOURCES / 'FileRevision.swift'), str(work / 'exception.o'),
                                '-framework', 'AppKit', '-o', str(work / 'check')], capture_output=True, text=True, timeout=400)
        if built.returncode:
            print('FAIL: the sources do not compile with their doubles\n' + built.stderr[-4000:])
            return 1
        ran = subprocess.run([str(work / 'check'), str(work / 'files')], capture_output=True, text=True, timeout=120)
        if ran.returncode or ran.stdout.strip() != 'ok':
            print((ran.stdout + ran.stderr).strip()[-3000:] or f'FAIL: exit {ran.returncode}')
            return 1
    print('PASS: a file is parsed once for its frames and let go when its series is loaded, or its volume is unmounted')
    return 0


raise SystemExit(main())
