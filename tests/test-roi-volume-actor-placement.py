#!/usr/bin/env python3
"""The 3D object of a ROI volume is where its slices are in the patient, in both windows that show it.

The Iso Contour mesh is made in the frame of the stack: along its rows, its
columns and its normal, from the first voxel. The ROI volume window shows it
beside an orientation cube, and the volume rendering window in a volume, both
in patient axes, so the actor has to turn it. ROIVolumeView.buildVolume and
ROIVolume.prepareVTKActor place it; the statement of each that does is taken
from the source and run here, with the placement they share, over an actor that
applies its origin, position and user matrix as vtkProp3D::ComputeMatrix does.
A voxel of a supine and of a prone axial series, of a sagittal, a coronal and
an oblique one has to fall at origin + column x + row y + normal z, which is
where the Delaunay hull, made of patient points, has it.
"""
import argparse
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(Path(__file__).resolve().parent))
import isix_modules  # noqa: E402

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--sources', type=Path, default=ROOT / 'Horos/Sources')
args = parser.parse_args()


def block(text, start):
    """The text from `start` to the brace that closes the first one opened after it."""
    depth = 0
    for index in range(text.index('{', start), len(text)):
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        if depth == 0:
            return text[start:index + 1]
    raise SystemExit('FAIL: no end of the block')


def placement(text, method):
    body = block(text, text.index(method))
    return block(body, body.index('if processGraph.preferences[VolumeRenderingPreferences.useDelaunayFor3DRoi] == 0'))


view = (args.sources / 'ROIVolumeView.swift').read_text(encoding='utf-8')
volume = (args.sources / 'ROIVolume.swift').read_text(encoding='utf-8')
shared = re.search(r'^extension IsiXVTKActor \{', view, re.M)

DRIVER = r'''
import Foundation
import IsiXVolumeRendering
import simd

struct IsiXVTKPoint { var x, y, z: Double }
/// The placement of a vtkProp3D: its position, about its origin, and then its user matrix.
final class IsiXVTKActor {
    var position = IsiXVTKPoint(x: 0, y: 0, z: 0)
    private var origin = SIMD3<Double>(repeating: 0)
    private var matrix = SurfacePlacement.identity
    func setOrigin(_ o: IsiXVTKPoint) { origin = SIMD3(o.x, o.y, o.z) }
    func setUserMatrix(_ m: UnsafePointer<Double>?) { matrix = m.map { Array(UnsafeBufferPointer(start: $0, count: 16)) } ?? SurfacePlacement.identity }
    func world(_ p: SIMD3<Double>) -> SIMD3<Double> {
        let q = (p - origin) + origin + SIMD3(position.x, position.y, position.z)
        func row(_ r: Int) -> Double { matrix[4 * r] * q.x + matrix[4 * r + 1] * q.y + matrix[4 * r + 2] * q.z + matrix[4 * r + 3] }
        return SIMD3(row(0), row(1), row(2))
    }
}
final class DCMPix: NSObject {
    let originX, originY, originZ: Double
    let cosines: [Float]
    init(origin: SIMD3<Double>, cosines: [Float]) { (originX, originY, originZ) = (origin.x, origin.y, origin.z); self.cosines = cosines }
    func orientation(_ c: UnsafeMutablePointer<Float>!) { for index in 0..<9 { c[index] = cosines[index] } }
}
enum VolumeRenderingPreferences { static let useDelaunayFor3DRoi = "UseDelaunayFor3DRoi" }
struct Graph { let preferences = [VolumeRenderingPreferences.useDelaunayFor3DRoi: 0] }
struct Viewer { let images: NSArray; func pixList() -> NSArray? { images } }
struct Controller { let images: NSArray; func viewer() -> Viewer? { Viewer(images: images) } }
let processGraph = Graph()

@SHARED@

func roiWindow(_ first: DCMPix) -> IsiXVTKActor {
    let controller: Controller? = Controller(images: [first]), actor = IsiXVTKActor()
    @WINDOW@
    return actor
}
func volumeRendering(_ first: DCMPix, factor: Float) -> IsiXVTKActor {
    let sourceImages = [first], made = IsiXVTKActor()
    @VOLUME@
    return made
}

var failed = false
let origin = SIMD3(-120.5, 30.25, 412.0)
let half = Float(0.5).squareRoot()
for (name, column, row) in [("supine axial", [1, 0, 0], [0, 1, 0]), ("prone axial", [-1, 0, 0], [0, -1, 0]), ("sagittal", [0, 1, 0], [0, 0, -1]),
                            ("coronal", [1, 0, 0], [0, 0, -1]), ("oblique", [half, half, 0], [0, 0, -1])] as [(String, [Float], [Float])] {
    let c = SIMD3<Double>(Double(column[0]), Double(column[1]), Double(column[2])), r = SIMD3<Double>(Double(row[0]), Double(row[1]), Double(row[2]))
    let n = simd_cross(c, r)
    let first = DCMPix(origin: origin, cosines: column + row + [Float(n.x), Float(n.y), Float(n.z)])
    // 10 columns, 40 rows and 7 slices from the first voxel, in mm.
    let local = SIMD3(6.0, 32, 21), patient = origin + c * local.x + r * local.y + n * local.z
    for (window, factor, actor) in [("ROI volume", 1, roiWindow(first)), ("volume rendering", 1, volumeRendering(first, factor: 1)),
                                    ("volume rendering", 0.4, volumeRendering(first, factor: 0.4))] as [(String, Float, IsiXVTKActor)] {
        let found = actor.world(local * Double(factor))
        if simd_length(found - patient * Double(factor)) > 1e-4 {
            print("FAIL: \(name), \(window) window, factor \(factor): the voxel is at \(found), not at \(patient * Double(factor))")
            failed = true
        }
    }
    // As before for a supine series: the cube's axes are those of its slices.
    if name == "supine axial", simd_length(roiWindow(first).world(local) - (origin + local)) != 0 { print("FAIL: a supine axial series moved"); failed = true }
}
exit(failed ? 1 : 0)
'''

driver = (DRIVER.replace('@SHARED@', block(view, shared.start()) if shared else '')
          .replace('@WINDOW@', placement(view, 'private func buildVolume('))
          .replace('@VOLUME@', placement(volume, 'func prepareVTKActor(')))
with tempfile.TemporaryDirectory(prefix='horos-roi-placement-') as folder:
    tmp = Path(folder)
    (tmp / 'main.swift').write_text(driver, encoding='utf-8')
    subprocess.run(['xcrun', 'swiftc', *isix_modules.module_flags('IsiXVolumeRendering', tmp / 'modules'),
                    str(tmp / 'main.swift'), '-o', str(tmp / 'probe')], check=True)
    if subprocess.run([str(tmp / 'probe')]).returncode:
        raise SystemExit(1)

# One function for the two windows, so that they do not come apart again.
for name, text, method in (('ROIVolumeView', view, 'private func buildVolume('), ('ROIVolume', volume, 'func prepareVTKActor(')):
    if '.place(onSlicesFrom:' not in placement(text, method):
        raise SystemExit('FAIL: %s places the actor by itself' % name)
print('PASS: the 3D object of a ROI volume is where its slices are in the patient, supine, prone, sagittal, coronal and oblique')
