#!/usr/bin/env python3
"""A slice made by post processing never writes past its place in the volume.

A resliced or resampled slice keeps the name of a source file and points into
the volume of the new series, where its place has its own size. Read again
from that file, whose image can be larger (a 512 x 512 axial for a coronal of
512 x 200), it wrote the whole image, over the slices after it and past the end
of the volume. The size of the place is now recorded when a viewer is given
the slice, for every maker of slices, plugins included, and the reading of the
file keeps to it.

DCMPix+ReleasedVolume.swift is compiled as it is over a stand-in of the image,
and the file is read by IsiXImaging's ImageAttributeLoad and FrameLoad, given
what the image gives them, with and without the frame's bytes. The same read
with no size recorded must go past the place: it shows that the probe sees it.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the compiler
import isix_modules  # noqa: E402

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'
failures = []

DRIVER = r'''
import Foundation
import IsiXImaging

final class DCMPix: NSObject {
    var horos_checking: NSRecursiveLock? = NSRecursiveLock()
    var horos_fImage: UnsafeMutablePointer<Float>?
    var horos_fExternalOwnedImage: UnsafeMutablePointer<Float>?
    var horos_fVolImage: UnsafeMutablePointer<Float>?
    var horos_sharedPixels: SharedPixelBuffer?
    var horos_width = 0, horos_height = 0
    var horos_savedWidthInDB: Int32 = 0, horos_savedHeightInDB: Int32 = 0
}

/// The source file: one 16-bit image of 8 x 8.
final class File: NSObject, DICOMAttributeSource {
    let values: [String: Any] = ["Rows": 8, "Columns": 8, "BitsAllocated": 16, "BitsStored": 16, "PixelRepresentation": 0,
                                 "SamplesperPixel": 1, "PhotometricInterpretation": "MONOCHROME2"]
    func attributeValue(withName name: String) -> Any? { values[name] }
    func attributeArray(withName name: String) -> [Any]? { values[name].map { [$0] } }
    func attributeValue(forKey key: String) -> Any? { nil }
    func attributeArray(forKey key: String) -> [Any]? { nil }
    func sequenceItems(withName name: String) -> Any? { nil }
}

/// What a revert and the next load do to the slice's pixels, as
/// DCMPix.imageAttributeLoad and frameLoad hand them over.
func readAgain(_ pix: DCMPix, bytes: NSData?) {
    pix.horos_fImage = nil
    let file = File(), attributes = ImageAttributeLoad()
    attributes.hasExternallyOwnedPixels = pix.horos_fExternalOwnedImage != nil
    attributes.setDatabaseSize(height: pix.horos_savedHeightInDB, width: pix.horos_savedWidthInDB)
    guard attributes.readImage(from: file) else { print("FAIL: the attributes were not read"); return }
    let frame = FrameLoad()
    frame.setSamples(width: attributes.width, height: attributes.height, bitsAllocated: 16, bitsStored: 16, signed: false)
    frame.setModalityLUT(slope: 1, offset: 0)
    frame.externalImage = pix.horos_fExternalOwnedImage
    if !frame.load(bytes, of: file, applyingVOILUT: nil) { print("FAIL: the frame was not read") }
    pix.horos_fImage = frame.image
}

/// Four slices of 8 x 5, and memory after the volume that is not theirs.
/// Which of the floats that are not of slice `index` were written.
func written(slice index: Int, borrowed: Bool, recorded: Bool, bytes: NSData?) -> (others: Int, own: Int) {
    let place = 8 * 5, count = place * 4, beyond = 200
    let memory = UnsafeMutablePointer<Float>.allocate(capacity: count + beyond)
    defer { memory.deallocate() }
    memory.initialize(repeating: -7, count: count + beyond)
    let volume = NSData(bytesNoCopy: memory, length: count * MemoryLayout<Float>.size, freeWhenDone: false)
    let pix = DCMPix()
    (pix.horos_width, pix.horos_height) = (8, 5)
    pix.horos_fImage = memory + place * index
    // A copy of a slice that was in a volume borrows its pixels already.
    if borrowed { pix.horos_fExternalOwnedImage = pix.horos_fImage }
    pix.borrowPixelsIfContained(in: volume)
    if !recorded { (pix.horos_savedWidthInDB, pix.horos_savedHeightInDB) = (0, 0) }
    readAgain(pix, bytes: bytes)
    let own = place * index..<place * (index + 1)
    let changed = (0..<count + beyond).filter { memory[$0] != -7 }
    return (changed.filter { !own.contains($0) }.count, changed.filter { own.contains($0) }.count)
}

let samples = (0..<64).map { UInt16(100 + $0) }
let bytes = samples.withUnsafeBytes { NSData(bytes: $0.baseAddress!, length: $0.count) }
for frame in [bytes, nil] as [NSData?] {
    let what = frame == nil ? "a frame its file does not have" : "its file's larger frame"
    for index in [1, 3] {
        for borrowed in [true, false] {
            let kept = written(slice: index, borrowed: borrowed, recorded: true, bytes: frame)
            if kept.others != 0 || kept.own != 40 {
                print("FAIL: slice \(index), read again from \(what), wrote \(kept.others) samples out of its place and \(kept.own) in it")
            }
        }
    }
    if written(slice: 3, borrowed: true, recorded: false, bytes: frame).others != 24 { print("FAIL: the probe does not see the write past the volume") }
}

// A slice not read yet keeps the size its place was reserved with, and is not read for it.
let waiting = DCMPix()
(waiting.horos_savedWidthInDB, waiting.horos_savedHeightInDB) = (8, 8)
waiting.borrowPixelsIfContained(in: NSData(bytes: [Float](repeating: 0, count: 64), length: 256))
if waiting.horos_savedWidthInDB != 8 || waiting.horos_savedHeightInDB != 8 { print("FAIL: a slice not read yet lost the size of its place") }
print("done")
'''

with tempfile.TemporaryDirectory(prefix='derived-slice-') as folder:
    folder = Path(folder)
    (folder / 'main.swift').write_text(DRIVER)
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(sources / 'DCMPix+ReleasedVolume.swift'),
                            str(sources / 'IdentityToken.swift'), str(folder / 'main.swift'),
                            *isix_modules.module_flags('IsiXImaging', folder / 'modules'), '-o', str(folder / 'driver')],
                           capture_output=True, text=True, timeout=600)
    if built.returncode:
        sys.exit('FAIL: the slice does not compile with its driver:\n' + built.stderr[-3000:])
    ran = subprocess.run([str(folder / 'driver')], capture_output=True, text=True, timeout=60)
    failures += [line[6:] for line in ran.stdout.splitlines() if line.startswith('FAIL: ')]
    if not ran.stdout.strip().endswith('done'):
        failures.append('the driver stopped: ' + (ran.stdout + ran.stderr)[-1000:])

# The image gives the reading what the driver gave it, and every slice given
# to a viewer, in its first time point or a later one, records its place.
attributes = (sources / 'DCMPix+ImageAttributes.swift').read_text(encoding='utf-8')
for line in ('load.hasExternallyOwnedPixels = horos_fExternalOwnedImage != nil',
             'load.setDatabaseSize(height: horos_savedHeightInDB, width: horos_savedWidthInDB)'):
    if line not in attributes:
        failures.append(f'DCMPix does not read its file with {line!r}')
for name in ('ViewerSeriesLoad.swift', 'ViewerController+FourDNavigation.swift'):
    text = (sources / name).read_text(encoding='utf-8')
    if 'pix.borrowPixelsIfContained(in: v)' not in text:
        failures.append(f'{name}: the slices given to a viewer do not record the size of their place')

if failures:
    print('\n'.join('FAIL: ' + failure for failure in failures))
    sys.exit(1)
print('PASS: a resliced or resampled slice read again from its larger source file stays in its place in the volume')
