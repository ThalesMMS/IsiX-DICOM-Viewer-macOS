#!/usr/bin/env python3
"""Execute the database export method with tracked image lifetimes and real JPEG/TIFF encoding.

The export is Swift: BrowserController's -exportImageAs:sender: hands it to
SelectionMovieExport.exportImages(of:as:sender:) (SelectionMovieExport.swift,
with the file names of IsiXDatabase's ExportNaming). The method runs here as it
is, with the real sanitizer, series-folder helper and HorosAlertPanel, over a
Wait and a DCMPix written without ARC like the app's, whose images are
autoreleased, and doubles of the database objects it reads.

An image of the selection whose file is gone or gives no pixels is left out, and
the others are exported; a frame with part of its pixels is exported. A notice
that nothing waits for, opened from the main run loop, lists all of them.

An image is made with its own window, else with that of its series, one as wide
as its level included, else with that of its file.

A patient whose name has nothing ASCII can write gets a folder with the name as
it is written, beside that of another one exported to the same place before; one
whose name has nothing to read gets the patient ID.
"""
from pathlib import Path
import os
import subprocess
import sys
import tempfile
import unicodedata
sys.path.insert(0, str(Path(__file__).resolve().parent))
from isix_modules import module_flags

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'
facade = (sources / 'BrowserController+MovieExport.swift').read_text()
if 'SelectionMovieExport().exportImages(of: self, as:' not in facade:
    sys.exit('FAIL: -exportImageAs:sender: no longer hands its work to SelectionMovieExport')
source = (sources / 'SelectionMovieExport.swift').read_text()


def member(start, end='\n    }\n'):
    a = source.index(start)
    return source[a:source.index(end, a) + len(end)]


method = member('    @MainActor func exportImages(of browser: BrowserController, as format: String, sender: Any?) {')
method = method.replace('NSOpenPanel()', 'TestPanel()').replace('@MainActor ', '')
selected = member('    @MainActor private static func selectedImages(').replace('@MainActor ', '')
window = member('    static func keptWindow(') + member('    static func applyKeptWindow(')
publication = ''.join(member('    private static func ' + name) for name in
                      ('patientFolder', 'publish(', 'report(', 'picture('))
publication += member('    static func present(')
a = source.index('struct ExportGap')
gap = source[a:source.index('\n}\n', a) + 3]
a = source.index('private func formatted(')
formatted = source[a:source.index('\n}\n', a) + 3]
a = source.index('enum SelectionImageFormat')
formats = source[a:source.index('\n}\n', a) + 3]
export = (sources / 'BrowserController+DICOMExport.swift').read_text()
a = export.index('    @objc(replaceNotAdmitted:)\n')
sanitizer = export[a:export.index('    // MARK: Export', a)]
support = (sources / 'BrowserController+DatabaseSupport.swift').read_text()
helpers = ''
for name in ('    static func intValue(', '    static func literallyEqual('):
    a = support.index(name)
    helpers += support[a:support.index('\n    }\n', a) + len('\n    }\n')]
bridge = r'''
#import <Cocoa/Cocoa.h>
// Use the production response ABI referenced by the extracted exporter.
#import "HorosAlertPanel.h"
// The exporter names each series through this helper, a static function in a
// header of its own; compiling the real one keeps the harness exercising the
// real naming rather than a stand-in.
#import "HorosRasterSeriesFolder.h"
NS_ASSUME_NONNULL_BEGIN
extern NSUInteger liveImages, peakImages, encodedImages, cancelAfter;
extern NSMutableArray<NSString*> *windows; // of each image, "width/level"
@interface Wait : NSObject
- (nullable instancetype)initWithString:(NSString*)s :(BOOL)b;
- (void)setCancel:(BOOL)b;
- (void)showWindow:(nullable id)x;
- (nullable NSProgressIndicator*)progress;
- (void)incrementBy:(double)x;
- (BOOL)aborted;
- (void)close;
@end
@interface DCMPix : NSObject
- (nullable instancetype)initWithPath:(nullable NSString*)p :(long)a :(long)b :(nullable float*)c :(long)d :(long)e isBonjour:(BOOL)f imageObj:(nullable id)g;
- (void)checkImageAvailble:(float)a :(float)b;
@property(readonly) float savedWW, savedWL;
- (float)calibratedWindowLevelForStoredLevel:(float)level;
- (nullable NSImage*)image;
- (nullable NSImage*)deliveredImage; // tests/test-delivered-image.py
@property(readonly) BOOL notAbleToLoadImage, frameIsShort;
@property(readonly, nullable) NSString *missingPixelsReason;
@end
NS_ASSUME_NONNULL_END
'''
native = r'''
#import "Bridge.h"
NSUInteger liveImages, peakImages, encodedImages, cancelAfter;
NSMutableArray<NSString*> *windows;
@interface TrackedImage : NSImage @end
@implementation TrackedImage
- (id)init { if((self=[super initWithSize:NSMakeSize(64,64)])) {
 liveImages++;peakImages=MAX(peakImages,liveImages);
 NSBitmapImageRep *rep=[[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:64 pixelsHigh:64 bitsPerSample:8 samplesPerPixel:3 hasAlpha:NO isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:192 bitsPerPixel:24] autorelease];
 memset(rep.bitmapData,100,64*192);[self addRepresentation:rep];
 } return self; }
- (void)dealloc {liveImages--;[super dealloc];}
@end
@implementation Wait
- (id)initWithString:(NSString*)s :(BOOL)b {return [super init];}
- (void)setCancel:(BOOL)b {} - (void)showWindow:(id)x {} - (NSProgressIndicator*)progress {return nil;}
- (void)incrementBy:(double)x {} - (BOOL)aborted {return cancelAfter && encodedImages>=cancelAfter;}
- (void)close {}
@end
// What the app answers for a file that is gone (nil), one it cannot read (a black
// square, marked), an object that is not an image, and a frame that ends early.
@implementation DCMPix { NSString *_kind; }
- (id)initWithPath:(NSString*)p :(long)a :(long)b :(float*)c :(long)d :(long)e isBonjour:(BOOL)f imageObj:(id)g {
 if ([p hasSuffix:@"gone"]) { [self release]; return nil; }
 if((self=[super init])) _kind=[p.lastPathComponent copy];
 return self;
}
- (void)dealloc {[_kind release];[super dealloc];}
- (BOOL)notAbleToLoadImage {return [_kind isEqualToString:@"corrupt"];}
- (BOOL)frameIsShort {return [_kind isEqualToString:@"short"];}
- (NSString*)missingPixelsReason {
 return @{@"corrupt": @"could not be read", @"document": @"is not an image", @"short": @"carries 1 of 2 bytes"}[_kind];
}
- (void)checkImageAvailble:(float)a :(float)b {[windows addObject:[NSString stringWithFormat:@"%g/%g", a, b]];} - (float)savedWW {return 256;} - (float)savedWL {return 128;}
- (float)calibratedWindowLevelForStoredLevel:(float)level {return level;}
// Autoreleased, as the app's DCMPix returns it.
- (NSImage*)deliveredImage {return [self image];}
- (NSImage*)image {encodedImages++;return [[[TrackedImage alloc] init] autorelease];}
@end
'''
program = r'''
import Cocoa
import IsiXDatabase
nonisolated(unsafe) var output = ""
nonisolated(unsafe) var alertCalls = 0
nonisolated(unsafe) var patientName = "Patient"
nonisolated(unsafe) var notices: [String] = []
nonisolated(unsafe) var faults: [Int: String] = [:]
FORMATTED
GAP
enum DCMViewSettings { static func windowIsOfEachImage(modality: String?) -> Bool { modality == "CR" } }
enum BrowserObjC {
HELPERS
}
final class TestPanel {
 var canChooseDirectories = false, canChooseFiles = false, allowsMultipleSelection = false, canCreateDirectories = false
 var message = "", prompt = "", title = ""
 func runModal() -> NSApplication.ModalResponse { .OK }
 var url: URL? { URL(fileURLWithPath: output, isDirectory: true) }
}
enum RemoteDicomDatabase { static func database(of image: DicomImage) -> String? { nil } }
// The model objects the export reads, as typed properties.
final class DicomStudy: NSObject {
 var name: String? = patientName, studyName: String? = "Study", id: String? = "1", patientUID: String? = "A", patientID: String? = "P-7"
}
final class DicomSeries: NSObject {
 var name: String? = "Series", id: NSNumber? = 1, study: DicomStudy? = DicomStudy()
 var windowWidth: NSNumber? = nil, windowLevel: NSNumber? = nil, modality: String? = "CT"
}
final class DicomImage: NSObject {
 var series: DicomSeries?, instanceNumber: NSNumber?, frameID: NSNumber? = 0, path: String, windowWidth: NSNumber? = nil, windowLevel: NSNumber? = nil
 init(series: DicomSeries, instanceNumber: Int, path: String) { self.series = series; self.instanceNumber = NSNumber(value: instanceNumber); self.path = path }
 func setWindow(_ window: (NSNumber, NSNumber)) { (windowWidth, windowLevel) = window }
 func completePath() -> String? { path }
 func completePathResolved() -> String? { path }
}
@objc(BrowserController) public final class BrowserController: NSObject {
 var window: NSWindow? { nil }
 var horos_oMatrix: NSObject?
 // The export is sent from no menu: not the thumbnails' context menu.
 func isThumbnailMenuItem(_ sender: Any!) -> Bool { false }
 func files(forDatabaseOutlineSelection images: NSMutableArray) -> NSMutableArray? {
  let paths = NSMutableArray()
  let series = DicomSeries(), kept = ProcessInfo.processInfo.environment["KEPT"]
  if kept == "series" { (series.windowWidth, series.windowLevel) = (40, 40) }
  if kept == "each" { (series.modality, series.windowWidth, series.windowLevel) = ("CR", 2000, 900) }
  for i in 0..<64 {
   images.add(DicomImage(series: series, instanceNumber: i / 2 + 1, path: "/no-such-folder/" + (faults[i] ?? "synthetic")))
   if kept == "each", i == 0 || i == 2 { (images.lastObject as! DicomImage).setWindow(i == 0 ? (100, 10) : (2000, 900)) }
   paths.add("synthetic")
  }
  return paths
 }
 func files(forDatabaseOutlineSelection images: NSMutableArray, onlyImages: Bool) -> NSMutableArray? { files(forDatabaseOutlineSelection: images) }
 func files(forDatabaseMatrixSelection images: NSMutableArray) -> NSMutableArray? { files(forDatabaseOutlineSelection: images) }
 func files(forDatabaseMatrixSelection images: NSMutableArray, onlyImages: Bool) -> NSMutableArray? { files(forDatabaseOutlineSelection: images) }
}
extension BrowserController {
SANITIZER
}
FORMATS
struct SelectionMovieExport {
SELECTED
WINDOW
PUBLICATION
METHOD
}
@main struct Main {
 static func main() {
  let runModal = class_getInstanceMethod(NSAlert.self, #selector(NSAlert.runModal))!
  let answer: @convention(block) (NSAlert) -> NSApplication.ModalResponse = { alert in
   if let list = (alert.accessoryView as? NSScrollView)?.documentView as? NSTextView { notices.append(list.string) } else { alertCalls += 1 }
   return .alertSecondButtonReturn
  }
  method_setImplementation(runModal, imp_implementationWithBlock(answer))
  let arguments = CommandLine.arguments
  var status = 0
  autoreleasepool {
   output = arguments[1]
   cancelAfter = arguments.count > 2 ? UInt(arguments[2])! : 0
   let format = arguments.count > 3 ? arguments[3] : "jpg"
   if arguments.count > 4 { patientName = arguments[4] }
   let writeFailure = arguments.last == "limit"
   if writeFailure {
    signal(SIGXFSZ, SIG_IGN)
    var limit = rlimit(rlim_cur: 32, rlim_max: 32)
    precondition(setrlimit(RLIMIT_FSIZE, &limit) == 0)
   }
   for fault in (ProcessInfo.processInfo.environment["FAULTS"] ?? "").split(separator: ",") {
    let parts = fault.split(separator: ":")
    faults[Int(parts[0])!] = String(parts[1])
   }
   windows = NSMutableArray()
   let kept = ProcessInfo.processInfo.environment["KEPT"]
   func files() -> Int { FileManager.default.enumerator(atPath: output)!.count { (($0 as! String) as NSString).pathExtension == format } }
   let before = files()
   SelectionMovieExport().exportImages(of: BrowserController(), as: format, sender: nil)
   // The notice is not waited for: it comes from the run loop.
   precondition(notices.isEmpty)
   switch kept {
   case "series": precondition(Set(windows as! [String]) == ["40/40"], "\(windows)")
   case "each": precondition(Array(windows.prefix(4)) as! [String] == ["100/10", "256/128", "2000/900", "256/128"], "\(windows)")
   default: precondition(Set(windows as! [String]) == ["256/128"], "\(windows)")
   }
   RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
   let left = faults.values.filter { $0 != "short" }.count
   precondition(notices.count == (faults.isEmpty ? 0 : 1), "\(notices)")
   if let notice = notices.first {
    let reasons = ["corrupt": "could not be read", "document": "is not an image", "short": "carries 1 of 2 bytes",
                   "gone": CocoaError(.fileReadNoSuchFile).localizedDescription]
    let lines = notice.components(separatedBy: "\n")
    precondition(lines == faults.sorted { $0.key < $1.key }.map { "Patient / Series / \($0.key / 2 + 1) (\($0.value)): \(reasons[$0.value]!)" }, notice)
    if left == 64 { precondition(try! FileManager.default.contentsOfDirectory(atPath: output).isEmpty) }
   }
   var count = -before
   for case let relative as String in FileManager.default.enumerator(atPath: output)! where (relative as NSString).pathExtension == format {
    let data = try! Data(contentsOf: URL(fileURLWithPath: (output as NSString).appendingPathComponent(relative)))
    let rep = NSBitmapImageRep(data: data)!
    if rep.pixelsWide != 64 || rep.pixelsHigh != 64 { exit(2) }
    count += 1
   }
   print("encoded=\(encodedImages) readable=\(count) peak-live=\(peakImages) live-before-idle=\(liveImages)")
   let expected = writeFailure ? 1 : (cancelAfter != 0 ? Int(cancelAfter) : 64 - left)
   if count != (cancelAfter != 0 || writeFailure ? 0 : expected) || encodedImages != UInt(expected) || peakImages > (expected == 0 ? 0 : 1) || liveImages != 0 { status = 1 }
  }
  print("live-after-outer-pool=\(liveImages)")
  if status != 0 || liveImages != 0 || alertCalls != (arguments.count > 5 ? 1 : 0) { exit(1) }
  print("PASS: per-image temporaries drain before the next image; JPEG/TIFF outputs and deferred collision renames remain valid")
 }
}
'''.replace('METHOD', method).replace('WINDOW', window).replace('SANITIZER', sanitizer).replace('HELPERS', helpers).replace('FORMATTED', formatted).replace('GAP', gap).replace('SELECTED', selected).replace('FORMATS', formats).replace('PUBLICATION', publication)
with tempfile.TemporaryDirectory(prefix='horos-jpeg-pool-') as folder:
    p = Path(folder)
    (p / 'main.swift').write_text(program)
    (p / 'Bridge.h').write_text(bridge)
    (p / 'native.m').write_text(native)
    for name, path in (('native.o', p / 'native.m'), ('alert.o', sources / 'HorosAlertPanel.m')):
        subprocess.run(['xcrun', 'clang', '-c', '-fno-objc-arc', '-Wno-deprecated-declarations', '-I', str(p), '-I', str(sources),
                        str(path), '-o', str(p / name)], check=True)
    flags = module_flags('IsiXDatabase', p / 'modules')
    subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-import-objc-header', str(p / 'Bridge.h'), '-Xcc', '-I', '-Xcc', str(sources), *flags,
                    str(p / 'main.swift'), str(sources / 'MainActorCallbacks.swift'), str(sources / 'MissingPixelsReason.swift'),
                    str(root / 'Modules/IsiXImaging/Sources/KeptWindow.swift'), str(p / 'native.o'), str(p / 'alert.o'), '-framework', 'Cocoa', '-o', str(p / 'test')], check=True)
    for directory in ('output', 'cancelled', 'tiff', 'partial', 'partial-tiff', 'unreadable', 'written', 'series', 'each'):
        (p / directory).mkdir()
    old = p / 'cancelled' / 'Patient' / 'old'
    old.parent.mkdir()
    old.write_bytes(b'prior')
    subprocess.run([str(p / 'test'), str(p / 'output')], check=True)
    subprocess.run([str(p / 'test'), str(p / 'cancelled'), '5'], check=True)
    subprocess.run([str(p / 'test'), str(p / 'tiff'), '0', 'tif'], check=True)
    for target, format, faults in (('partial', 'jpg', '0:corrupt,5:gone,6:short,63:document'), ('partial-tiff', 'tif', '9:corrupt'),
                                   ('unreadable', 'jpg', ','.join('%d:corrupt' % i for i in range(64)))):
        subprocess.run([str(p / 'test'), str(p / target), '0', format], check=True, env={**os.environ, 'FAULTS': faults})
    for kept in ('series', 'each'):
        subprocess.run([str(p / 'test'), str(p / kept)], check=True, env={**os.environ, 'KEPT': kept})
    assert old.read_bytes() == b'prior'
    subprocess.run([str(p / 'test'), str(p / 'cancelled'), '0', 'jpg', 'Patient', 'limit'], check=True)
    assert old.read_bytes() == b'prior'
    assert not list((p / 'cancelled').glob('.isix-export-*'))
    for i, raw in enumerate(('', '^^', '   ', '..', '/', '../', 'Patient')):
        target = p / f'case-{i}'
        target.mkdir()
        unrelated = target / 'unrelated'
        unrelated.write_bytes(b'preserve')
        existing = target / 'Patient' / 'old'
        if raw == 'Patient':
            existing.parent.mkdir()
            existing.write_bytes(b'prior')
        subprocess.run([str(p / 'test'), str(target), '0', 'jpg', raw] + (['replace'] if raw == 'Patient' else []), check=True)
        assert unrelated.read_bytes() == b'preserve' and not existing.exists()
        assert {item.name for item in target.iterdir() if item.is_dir()} == {'Patient' if raw == 'Patient' else 'P7'}, raw
        if raw == 'Patient':
            assert len(list(existing.parent.rglob('*.jpg'))) == 64
    # One after the other to the same place: nothing is asked, as no alert is expected.
    for raw in ('Иванов Иван', 'Петров Пётр', '山田 太郎'):
        subprocess.run([str(p / 'test'), str(p / 'written'), '0', 'jpg', raw], check=True)
    folders = {unicodedata.normalize('NFC', item.name): len(list(item.rglob('*.jpg'))) for item in (p / 'written').iterdir()}
    assert folders == {'Иванов_Иван': 64, 'Петров_Пётр': 64, '山田_太郎': 64}, folders
