#!/usr/bin/env python3
"""The calcium score of a lesion follows its mask, and its volume and mass its slices.

The score is the area times a density cofactor of 1 to 4, counted from the
pixels above 200, 300 and 400 HU. The cofactor was counted once and kept: when
the dense part of a mask was erased, the area followed and the cofactor did
not, until the series was opened again.

The score of ROI+Geometry.swift and the cofactor of DCMPix+ROIMeasure.swift are
compiled as they are over a ROI and an image of a few pixels, with the mask and
the count of IsiXROI. A mask is painted, scored and edited between two scores,
and each score is the one a ROI made of the same mask gets, as after saving the
series and opening it again.

The score discounted the overlap of the slices and the volume and the mass did
not: with slices of 3 mm every 1.5 mm they counted the tissue twice. A lesion
of 10 mm2 on four slices is measured contiguous, overlapping, with a gap,
without an interval (a series of one or two slices) and without a thickness,
where the score was not a number.

    python3 tests/test-calcium-score-after-edit.py
"""
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the tools it runs
from isix_modules import module_flags  # noqa: E402

SOURCES = Path(__file__).resolve().parents[1] / 'Horos/Sources'


def method(name, marker):
    source = (SOURCES / name).read_text(encoding='utf-8')
    start = source.index(marker)
    return source[start:source.index('\n    }\n', start) + 7].replace('@objc ', '').replace('public ', '').replace('dynamic ', '')


CODE = r'''
import Foundation
import IsiXROI

enum ToolMode { case tPlain, tOval }

final class DCMPix {
    let sliceInterval: Double, sliceThickness: Double, isRGB = false
    let horos_width = 32, horos_height = 32
    let horos_fImage: UnsafeMutablePointer<Float>? = .allocate(capacity: 32 * 32)
    /// Soft tissue, with a plaque of 250 HU in the columns 4 to 11 and bone of 900 HU in the columns 16 to 23.
    init(interval: Double = 3, thickness: Double = 3) {
        (sliceInterval, sliceThickness) = (interval, thickness)
        for i in 0..<32 * 32 { horos_fImage![i] = (4...11).contains(i % 32) ? 250 : (16...23).contains(i % 32) ? 900 : 100 }
    }
    func checkLoad() {}
    func roiMessages(_ roi: ROI?) -> ROI? { roi }
    static func texture(_ roi: ROI) -> ROITexture {
        ROITexture(bytes: roi.mask.buffer, width: Int(roi.mask.width), height: Int(roi.mask.height),
                   originX: Int(roi.mask.upLeftX), originY: Int(roi.mask.upLeftY))
    }
COFACTOR
}

final class ROI {
    let type = ToolMode.tPlain, pix: DCMPix?, rmean: Float = 500
    let _pixelSpacingX = 1.0, _pixelSpacingY = 1.0
    var mask = ROIBrushMask(), rtotal: Float = -1, _calciumCofactor: Int32 = 0, _calciumThreshold: Int32 = 130
    init(_ pix: DCMPix, _ painted: (Int, Int) -> Bool) {
        self.pix = pix
        mask.buffer = calloc(32 * 32, 1)!.assumingMemoryBound(to: UInt8.self)
        (mask.width, mask.height) = (32, 32)
        (mask.downRightX, mask.downRightY) = (31, 31)
        paint(true, painted)
    }
    func paint(_ on: Bool, _ where: (Int, Int) -> Bool) {
        for i in 0..<32 * 32 where `where`(i % 32, i / 32) { mask.buffer![i] = on ? 0xFF : 0 }
    }
    func computeMeanAndExtremes(of pix: DCMPix?) { rtotal = 0 }
    func plainArea() -> Float { Float((0..<32 * 32).filter { mask.buffer![$0] != 0 }.count) }
SCORE
}

var failures = 0
let pix = DCMPix(), rows = 10..<14
func check(_ roi: ROI, area: Float, cofactor: Float, _ what: String) {
    let reopened = ROI(pix) { x, y in roi.mask.buffer![y * 32 + x] != 0 }
    let score = roi.calciumScore()
    if score != area * cofactor || score != reopened.calciumScore() {
        print("FAIL: \(what): \(score), of \(area) mm2 by \(cofactor), and \(reopened.calciumScore()) once opened again")
        failures += 1
    }
}
let lesion = ROI(pix) { x, y in rows.contains(y) && ((4...11).contains(x) || (16...23).contains(x)) }
check(lesion, area: 64, cofactor: 4, "a plaque and bone")
lesion.paint(false) { x, _ in x >= 16 }
check(lesion, area: 32, cofactor: 2, "the bone erased")
let soft = ROI(pix) { x, y in rows.contains(y) && x < 4 }
check(soft, area: 16, cofactor: 1, "no dense pixel")
soft.paint(true) { x, y in y == 10 && (16...18).contains(x) }
check(soft, area: 19, cofactor: 4, "three dense pixels added")

/// The score, volume and mass of 10 mm2 of bone on each of four slices.
func measured(_ interval: Double, _ thickness: Double) -> [Float] {
    let lesions = (0..<4).map { _ in ROI(DCMPix(interval: interval, thickness: thickness)) { x, y in (16...20).contains(x) && (10...11).contains(y) } }
    return [lesions.reduce(0) { $0 + $1.calciumScore() }, lesions.reduce(0) { $0 + $1.calciumVolume() }, lesions.reduce(0) { $0 + $1.calciumMass() }]
}
for (interval, thickness, expected) in [(3, 3, [160, 120, 240]), (1.5, 3, [80, 60, 120]), (-1.5, 3, [80, 60, 120]), (5, 3, [160, 120, 240]),
                                        (0, 3, [160, 120, 240]), (0, 0, [0, 0, 0])] as [(Double, Double, [Float])] {
    let found = measured(interval, thickness)
    if found != expected {
        print("FAIL: slices of \(thickness) mm every \(interval) mm: score, volume and mass \(found), expected \(expected)")
        failures += 1
    }
}
exit(failures == 0 ? 0 : 1)
'''


def main():
    code = (CODE.replace('COFACTOR\n', method('DCMPix+ROIMeasure.swift', '    public dynamic func calciumCofactor(for'))
            .replace('SCORE\n', method('ROI+Geometry.swift', '    @objc public func calciumScoreCofactor()')
                     + ''.join(method('ROI+Geometry.swift', marker) for marker in (
                         '    var calciumSliceThickness', '    @objc public func calciumScore() ',
                         '    @objc public func calciumVolume() ', '    @objc public func calciumMass() '))))
    with tempfile.TemporaryDirectory(prefix='horos-calcium-edit-') as directory:
        work = Path(directory)
        (work / 'main.swift').write_text(code, encoding='utf-8')
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '5', '-module-name', 'main',
                                *module_flags('IsiXROI', work / 'modules'), str(work / 'main.swift'), '-o', str(work / 'check')],
                               capture_output=True, text=True, timeout=400)
        if built.returncode:
            print('FAIL: the score does not compile with its doubles\n' + built.stderr[-4000:])
            return 1
        run = subprocess.run([str(work / 'check')], capture_output=True, text=True, timeout=60)
        if run.returncode:
            print(run.stdout.strip() or run.stderr.strip()[-1500:])
            return 1
    print('PASS: the calcium score is of the mask as it is, edited or opened again, and overlapping slices count once')
    return 0


if __name__ == '__main__':
    sys.exit(main())
