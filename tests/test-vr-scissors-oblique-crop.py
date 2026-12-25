#!/usr/bin/env python3
"""The scissors of the 3D view cut nothing the crop hides, whatever its angle.

The cut is made plane by plane, each a polygon filled on the volume, and the
crop is six planes. Within the box around them along the voxels, which was the
only limit, a crop box turned by the user, or that of a series acquired
obliquely, also holds tissue it hides: that was cut with the rest.

The rule (ScissorCrop) and the fill of the polygons (IsiXROI) are compiled as
they stand and run on a volume, in the three orientations of the stack and
with the images in both orders:

- a voxel more than one voxel outside a face is not cut;
- every voxel within the crop that the outline alone would cut is cut, and none
  outside the outline, to a voxel and a half of its sides: where a face of the crop
  crosses one, it ends on a voxel;
- without a crop, the voxels cut are those of the outline alone.

The box around the crop is run too, and must cut voxels far outside it.
"""
import private_tmpdir  # noqa: F401  (swiftc leaves folders in TMPDIR)
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
raster = root / 'Modules/IsiXROI/Sources/Rasterization'

PROGRAM = r'''
import Foundation

var failed = false
func check(_ condition: Bool, _ what: String) { if !condition { failed = true; print("FAIL: " + what) } }

let size = [52, 44, 36]
/// The faces of a box about the centre of the volume whose axes are turned
/// `degrees` about `about`, for voxels of `spacing`, in voxels, as VTK gives them.
func box(half: [Double], turned degrees: Double, about k: [Double], spacing: [Double]) -> [Float] {
    let a = degrees * .pi / 180
    var faces: [Float] = []
    for axis in 0..<3 {
        var v = [0.0, 0, 0], centre = 0.0
        v[axis] = 1
        let kv = [k[1] * v[2] - k[2] * v[1], k[2] * v[0] - k[0] * v[2], k[0] * v[1] - k[1] * v[0]]
        var n = [0.0, 0, 0]
        for i in 0..<3 {
            let turned: Double = v[i] * cos(a) + kv[i] * sin(a) + k[i] * k[axis] * (1 - cos(a))
            n[i] = turned * spacing[i]
            centre += n[i] * Double(size[i] - 1) / 2
        }
        for side in [1.0, -1.0] { faces += n.map { Float(side * $0) } + [Float(half[axis] - side * centre)] }
    }
    return faces
}
/// The voxels the outline cuts on every plane of the stack.
func cut(_ outline: [CGPoint], orientation: Int, parts: (Int) -> [[CGPoint]]) -> [Bool] {
    var volume = [Float](repeating: 1, count: size[0] * size[1] * size[2])
    let limit = CGPoint(x: size[orientation == 0 ? 1 : 0], y: size[orientation == 2 ? 1 : 2])
    volume.withUnsafeMutableBufferPointer { buffer in
        for index in 0..<size[orientation] {
            let plane = ROIPlane(pixels: buffer.baseAddress!, width: size[0], height: size[1], sliceCount: size[2],
                                 orientation: orientation, stackNo: index, isRGB: false)
            // The voxels of one image are the plane's only.
            let base = orientation == 2 ? index * size[0] * size[1] : 0
            let own = ROIPlane(pixels: plane.pixels + base, width: size[0], height: size[1], sliceCount: size[2],
                               orientation: orientation, stackNo: index, isRGB: false)
            for part in parts(index) {
                ROIPolygonFill.fill(ROIPolygonClip.clip(part.map { ROIPixelPoint($0) }, min: .zero, max: limit), on: own, minimum: -10, maximum: 10,
                                    outside: false, value: 0, addition: false, restore: false, restoreImage: { _ in nil })
            }
        }
    }
    return volume.map { $0 == 0 }
}

/// How far a voxel of a plane is from the sides of the outline.
func toSides(_ outline: [CGPoint], _ x: Int, _ y: Int) -> Double {
    var least = Double.infinity
    for (i, a) in outline.enumerated() {
        let b = outline[(i + 1) % outline.count], dx = Double(b.x - a.x), dy = Double(b.y - a.y)
        let px = Double(x) - Double(a.x), py = Double(y) - Double(a.y)
        let t = max(0, min(1, (px * dx + py * dy) / (dx * dx + dy * dy)))
        least = min(least, hypot(px - t * dx, py - t * dy))
    }
    return least
}

let star = [(4, 6), (24, 12), (46, 3), (33, 18), (40, 33), (22, 21), (6, 31), (14, 17)].map { CGPoint(x: $0.0, y: $0.1) }
let wide = [(-6, -4), (70, -4), (70, 60), (-6, 60)].map { CGPoint(x: $0.0, y: $0.1) }
let tilt = [1 / 3.0.squareRoot(), 1 / 3.0.squareRoot(), 1 / 3.0.squareRoot()]
let crops: [(String, [Float])] = [
    ("no crop", []),
    ("a crop along the voxels", box(half: [15.3, 11.6, 9.2], turned: 0, about: tilt, spacing: [1, 1, 1])),
    ("a crop turned 20 degrees", box(half: [15.3, 11.6, 9.2], turned: 20, about: [0, 0, 1], spacing: [1, 1, 1])),
    ("a crop turned 20 degrees another way", box(half: [15.3, 11.6, 9.2], turned: 20, about: tilt, spacing: [1, 1, 1])),
    ("the crop of an oblique series", box(half: [10, 8, 11], turned: 27, about: [0.6, 0.8, 0], spacing: [0.7, 0.7, 1.2])),
]
var worstBox = 0.0, worst = 0.0, along = 0.0
for (name, planes) in crops {
    for flipped in [false, true] {
        let crop = ScissorCrop(planes: planes, size: size, flipped: flipped)
        /// How deep in the crop a voxel lies, in voxels.
        func depth(_ x: Int, _ y: Int, _ z: Int) -> Double {
            let z = flipped ? size[2] - 1 - z : z
            return stride(from: 0, to: planes.count, by: 4).map { i -> Double in
                let n = planes[i..<i + 4].map { Double($0) }
                let distance: Double = n[0] * Double(x) + n[1] * Double(y) + n[2] * Double(z) + n[3]
                let length: Double = n[0] * n[0] + n[1] * n[1] + n[2] * n[2]
                return distance / length.squareRoot()
            }.min() ?? .infinity
        }
        for orientation in 0..<3 {
            for (shape, outline) in [("a star", star), ("an outline around the view", wide)] {
                let what = "\(name)\(flipped ? ", images reversed" : ""), orientation \(orientation), \(shape)"
                let alone = cut(outline, orientation: orientation) { _ in [outline] }
                let made = cut(outline, orientation: orientation) { crop.parts(of: outline, orientation: orientation, index: $0) }
                let bounds = crop.bounds!, box = cut(outline, orientation: orientation) {
                    Double($0) >= bounds[2 * orientation] && Double($0) <= bounds[2 * orientation + 1] ? [outline] : []
                }
                func within(_ x: Int, _ y: Int, _ z: Int, _ margin: Double) -> Bool {
                    for (axis, place) in [x, y, z].enumerated() {
                        if Double(place) < bounds[2 * axis] - margin || Double(place) > bounds[2 * axis + 1] + margin { return false }
                    }
                    return true
                }
                var hidden = 0, left = 0, stray = 0, beyond = 0
                for z in 0..<size[2] { for y in 0..<size[1] { for x in 0..<size[0] {
                    let i = (z * size[1] + y) * size[0] + x, d = depth(x, y, z)
                    if made[i] { worst = min(worst, d) }
                    if box[i] && within(x, y, z, 0) { worstBox = min(worstBox, d) }
                    if made[i] && d < -1 { hidden += 1 }
                    if alone[i] != made[i] && (made[i] || d >= 0) {
                        let sides = toSides(outline, orientation == 0 ? y : x, orientation == 2 ? y : z)
                        along = max(along, sides)
                        if sides > 1.5 { if made[i] { stray += 1 } else { left += 1 } }
                    }
                    if made[i] && !within(x, y, z, 1) { beyond += 1 }
                } } }
                check(made.contains(true), "\(what): nothing is cut")
                check(hidden == 0, "\(what): \(hidden) hidden voxels cut")
                check(left == 0, "\(what): \(left) voxels of the outline left within the crop")
                check(stray == 0, "\(what): \(stray) voxels cut outside the outline")
                check(beyond == 0, "\(what): \(beyond) voxels cut outside the box around the crop")
                if planes.isEmpty { check(made == alone, "\(what): not the voxels of the outline") }
            }
        }
    }
}
check(worstBox < -5, "the box around the crop cuts no hidden voxel here: the crops of the test need a new look")
print(String(format: "farthest voxel cut outside the crop: %.2f voxels; within the box around it: %.2f; farthest from the outline: %.2f", -worst, -worstBox, along))
if failed { exit(1) }
print("PASS: the scissors cut what the crop shows and nothing it hides")
'''

with tempfile.TemporaryDirectory(prefix='horos-scissors-crop-') as directory:
    folder = Path(directory)
    (folder / 'main.swift').write_text(PROGRAM, encoding='utf-8')
    subprocess.run(['xcrun', 'swiftc', '-O', '-swift-version', '5', '-suppress-warnings', str(folder / 'main.swift'),
                    str(root / 'Modules/IsiXVolumeRendering/Sources/ScissorCrop.swift'),
                    *(str(raster / name) for name in ('ROIPolygonFill.swift', 'ROIPolygonClip.swift', 'ROIScanline.swift', 'ROIRasterConversion.swift')),
                    '-o', str(folder / 'test')], check=True)
    raise SystemExit(subprocess.run([str(folder / 'test')], timeout=120).returncode)
