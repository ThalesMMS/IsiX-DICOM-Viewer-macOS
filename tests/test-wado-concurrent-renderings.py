#!/usr/bin/env python3
"""WADO requests for one image at the same time get what each gets alone.

The portal keeps one DCMPix per image, with one window and one 8-bit picture,
and its threads all draw from it. A request changed the window and drew without
a lock: it could draw through the window of another request, and keep that
picture as the answer to its own parameters, or draw into memory the other had
freed.

This compiles the real WADOImageRendering.swift with a DCMPix double, whose
window is read while it draws, slowly, row by row, and:

- asks one image for 12 combinations of window, size and format from many
  threads, several rounds, each on an image nobody has asked for yet, and
  compares every answer with the one an image of its own gives;
- asks for each combination again, now answered from what was kept: the same
  bytes, and no drawing;
- holds the drawing of one image and asks for another, which must be answered
  meanwhile, and for what is kept of the first, which must wait: it is never
  read while another request may write in it.

The images are kept by the real WADOImageCache.swift, within a limit of bytes:
one for ten radiographs is given a hundred, counts the answers too, and still
has the last one asked for.

It also reads the page, which must draw only through that type. With
`--without-lock` the lock is taken out of the source: the negative control.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

rendering = (root / 'Horos/Sources/WADOImageRendering.swift').read_text()
cache = (root / 'Horos/Sources/WADOImageCache.swift').read_text()
if '--without-lock' in sys.argv[1:]:
    if 'lock.withLock { body(pix, &answers) }' not in cache:
        print('FAIL: the lock of an image is gone; this test needs a new look')
        sys.exit(1)
    cache = cache.replace('lock.withLock { body(pix, &answers) }', 'body(pix, &answers)')

PROBE = '''import AppKit
import CoreData

public final class DCMPix: NSObject, @unchecked Sendable {
    let notAbleToLoadImage = false, missingPixelsReason: String! = nil
    let savedWW: Float = 300
    let savedWL: Float = 50
    private var ww: Float = 0
    private var wl: Float = 0
    private(set) var drawings = 0
    let pwidth: Int, pheight: Int
    init(width: Int = 32, height: Int = 32) { (pwidth, pheight) = (width, height) }
    /// Waited for before the drawing, which `began` announces.
    var gate: DispatchSemaphore?
    let began = DispatchSemaphore(value: 0)

    func calibratedWindowLevel(forStoredLevel level: Float) -> Float { level }

    func changeWLWW(_ level: Float, _ width: Float) {
        wl = level
        usleep(200)
        ww = width
    }

    func image() -> NSImage! {
        drawings += 1
        began.signal()
        gate?.wait()
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 1, hasAlpha: false,
                                   isPlanar: false, colorSpaceName: .calibratedWhite, bytesPerRow: 32, bitsPerPixel: 8)!
        for row in 0..<32 {
            memset(rep.bitmapData! + row * 32, Int32(ww / 10 + wl / 5), 32)
            usleep(50)
        }
        let image = NSImage()
        image.addRepresentation(rep)
        return image
    }
}

extension NSImage {
    /// The nearest pixels, which is enough here.
    func imageByScalingProportionally(toSize size: NSSize) -> NSImage! {
        let from = representations[0] as! NSBitmapImageRep
        let width = Int(size.width), height = Int(size.height)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 1, hasAlpha: false,
                                   isPlanar: false, colorSpaceName: .calibratedWhite, bytesPerRow: width, bitsPerPixel: 8)!
        for y in 0..<height { for x in 0..<width {
            rep.bitmapData![y * width + x] = from.bitmapData![(y * 32 / height) * 32 + x * 32 / width]
        } }
        let image = NSImage()
        image.addRepresentation(rep)
        return image
    }
}

struct Request: Sendable {
    let format: String, width: Float, level: Float, side: Int32
    func answer(_ held: WADOHeldImage) -> Data? {
        WADOImageRendering(contentType: format, columns: side, rows: side, frame: 0).data(of: held, width: width, level: level)
    }
}

var failed = false
func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: " + message); failed = true }
}

var requests: [Request] = []
for (width, level) in [(1500, 40), (400, 40), (0, 0)] as [(Float, Float)] {
    for side in [0, 16] as [Int32] {
        for format in ["image/png", "image/gif"] { requests.append(Request(format: format, width: width, level: level, side: side)) }
    }
}
let all = requests
let alone = all.map { $0.answer(WADOHeldImage(DCMPix()))! }
check(Set(alone).count == all.count, "the combinations do not differ; the test sees nothing")
check(NSBitmapImageRep(data: alone[2])?.pixelsWide == 16, "a request for 16 pixels is not answered in that size")

final class Wrong: @unchecked Sendable {
    let lock = NSLock()
    var count = 0
    func add() { lock.withLock { count += 1 } }
}
let wrong = Wrong(), wrongKept = Wrong()
let rounds = 10
for _ in 0..<rounds {
    let pix = DCMPix(), held = WADOHeldImage(pix)
    DispatchQueue.concurrentPerform(iterations: all.count) { index in
        if all[index].answer(held) != alone[index] { wrong.add() }
    }
    let drawings = pix.drawings
    for index in all.indices where all[index].answer(held) != alone[index] { wrongKept.add() }
    check(pix.drawings == drawings, "a request made before is drawn again")
}
check(wrong.count == 0, "\\(wrong.count) of \\(rounds * all.count) answers asked for together differ from those asked for alone")
check(wrongKept.count == 0, "\\(wrongKept.count) of \\(rounds * all.count) answers kept are not those of their parameters")

// One image is being drawn, and another is asked for.
let slow = DCMPix(), slowHeld = WADOHeldImage(slow), gate = DispatchSemaphore(value: 0)
slow.gate = gate
let slowDone = DispatchSemaphore(value: 0), otherDone = DispatchSemaphore(value: 0)
Thread.detachNewThread { _ = all[0].answer(slowHeld); slowDone.signal() }
check(slow.began.wait(timeout: .now() + 10) == .success, "the first image is not drawn")
Thread.detachNewThread { _ = all[0].answer(WADOHeldImage(DCMPix())); otherDone.signal() }
check(otherDone.wait(timeout: .now() + 10) == .success, "a request waits for the drawing of another image")
let pixDone = DispatchSemaphore(value: 0)
Thread.detachNewThread {
    if slowHeld.exclusively({ pix, _ in pix === slow }) { pixDone.signal() }
}
check(pixDone.wait(timeout: .now() + 0.5) == .timedOut, "what is kept of an image is read while a request holds it")
gate.signal()
check(pixDone.wait(timeout: .now() + 10) == .success, "the DCMPix kept of an image is not found")
check(slowDone.wait(timeout: .now() + 10) == .success, "the first image is not answered")

// Radiographs of 3000 x 2500 in a cache for ten of them.
final class Alive { weak var image: WADOHeldImage?; init(_ image: WADOHeldImage) { self.image = image } }
let entity = NSEntityDescription()
entity.name = "Image"
let model = NSManagedObjectModel()
model.entities = [entity]
let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
_ = try! coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil, options: nil)
let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
context.persistentStoreCoordinator = coordinator
let rows = (0..<100).map { _ in NSEntityDescription.insertNewObject(forEntityName: "Image", into: context) }
try! context.save()
let one = WADOImageCache.cost(width: 3000, height: 2500), limit = 10 * one + one / 2
check(one == 37_500_000, "a radiograph counts \\(one) bytes")
let cache = WADOImageCache(byteLimit: limit)
var alive: [Alive] = [], made = 0
func ask(_ row: NSManagedObject) {
    autoreleasepool {
        let held = cache.image(for: row.objectID, width: 3000, height: 2500) { made += 1; return DCMPix(width: 3000, height: 2500) }!
        if made > alive.count { alive.append(Alive(held)) }
        check(all[0].answer(held) == alone[0], "an image of the cache is not answered")
        cache.update(held, for: row.objectID)
    }
    let bytes = alive.compactMap(\\.image).reduce(0) { $0 + $1.cost }
    check(bytes <= limit, "the cache holds \\(bytes) bytes, over its limit of \\(limit)")
}
rows.forEach(ask)
check(made == 100 && alive.compactMap(\\.image).count >= 5, "the cache keeps \\(alive.compactMap(\\.image).count) images where ten fit")
ask(rows[99])
check(made == 100, "an image just asked for is read again")
cache.remove(rows[99].objectID)
check(alive[99].image == nil, "an image taken out of the cache is kept")
ask(rows[99])
let grown = cache.image(for: rows[99].objectID, width: 0, height: 0) { fatalError("it is held") }!
grown.exclusively { $1["a large answer"] = Data(count: 1000) }
check(grown.cost > one + 1000, "the answers are not counted")
exit(failed ? 1 : 0)
'''

failures = []
page = (root / 'Horos/Sources/WebPortalConnection+Data.swift').read_text()
page = page[page.index('func wadoPage() throws'):page.index('// MARK: Weasis')]
if 'rendering.data(of: held' not in page:
    failures.append('the WADO page does not draw through WADOImageRendering with what it keeps of the image')
if 'wadoImages.image(for: image.objectID' not in page or 'wadoImages.update(held, for: image.objectID)' not in page:
    failures.append('the WADO page does not keep the image in the cache that has a limit')
if 'changeWLWW' in page or 'pix.image()' in page:
    failures.append('the WADO page draws from the shared DCMPix itself')

with tempfile.TemporaryDirectory(prefix='horos-wado-renderings-') as directory:
    directory = Path(directory)
    (directory / 'WADOImageRendering.swift').write_text(rendering)
    (directory / 'WADOImageCache.swift').write_text(cache)
    (directory / 'main.swift').write_text(PROBE)
    binary = directory / 'probe'
    built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', str(directory / 'main.swift'),
                            str(directory / 'WADOImageRendering.swift'), str(directory / 'WADOImageCache.swift'), '-o', str(binary)], capture_output=True, text=True)
    if built.returncode:
        print('FAIL: the probe did not compile\n' + built.stderr[-3000:])
        sys.exit(1)
    ran = subprocess.run([str(binary)], capture_output=True, text=True, timeout=120)
    failures += [line[len('FAIL: '):] for line in ran.stdout.splitlines() if line.startswith('FAIL: ')]
    if ran.returncode and not failures:
        failures.append(f'the probe ended with status {ran.returncode}: {ran.stderr[-1500:]}')

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print('PASS: 12 combinations asked of one image together are answered and kept as when asked alone; another image does not wait; the cache keeps within its bytes')
