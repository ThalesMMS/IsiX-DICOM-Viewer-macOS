#!/usr/bin/env python3
"""OK in the surface settings, after the viewer changed voxels, builds from the new ones.

The viewer edits its volume where it is (Set Pixel Values, bone removal, a
revert) and tells of it with OsirixUpdateVolumeData. The source of the surfaces
keeps the slices it flipped and resampled, so it has to be told as well, and an
RGB series is contoured from grey levels made of its voxels.

The methods of SRView.swift that take the notice and build the surfaces are
compiled here as they are into a stand-in view. Its source, like VTK's, keeps a
copy of the voxels until it is told that they changed, and a surface is the
number of voxels above its value. Checked for a grey series, an RGB one and the
fused one: the surface after an edit is of the new voxels, a change of colour
alone builds nothing, and an edit of one series does not touch the other. That
VTK's own source builds from the new voxels, with a flip and without one, is
checked by test-vtk-scene-adapter.py.
"""
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tests'))
import isix_modules  # noqa: E402

VIEW = (ROOT / 'Horos/Sources/SRView.swift').read_text(encoding='utf-8')


def method(signature):
    start = VIEW.index('    ' + signature)
    return VIEW[start:VIEW.index('\n    }\n', start) + 7]


def field(name):
    """The declaration of a stored field, its access dropped."""
    return re.search(r'^    (?:private )?(var %s\b.*)$' % name, VIEW, flags=re.M).group(1)


METHODS = ('func volumeDataChanged(', 'private func updateGreyVoxels(', 'func changeActorBuildsGeometry(', 'func changeActor(',
           'func BchangeActor(')
FIELDS = ('greyVoxels', 'colourVoxels', 'voxelsAreStale', 'isoGeometry', 'BisoGeometry')

HARNESS = r'''
import Foundation
import IsiXVolumeRendering

final class IsiXVTKActor {
    let size: Int
    var opacity = 1.0, pickable = false
    init(_ size: Int) { self.size = size }
    func setDiffuseColor(red: Double, green: Double, blue: Double) {}
}

/// Keeps the voxels it read until it is told that they changed.
final class IsiXVTKIsoSurfaceSource {
    let voxels: UnsafeMutableBufferPointer<Float>
    var kept: [Float]?
    var built = 0
    init(_ voxels: UnsafeMutableBufferPointer<Float>) { self.voxels = voxels }
    func voxelsChanged() { kept = nil }
    func surface(at value: Float) -> IsiXVTKActor {
        let read = kept ?? Array(voxels)
        kept = read
        built += 1
        return IsiXVTKActor(read.filter { $0 > value }.count)
    }
}

struct DCMPix {}

final class View: NSObject {
    var pixList: NSMutableArray?, blendingPixList: NSMutableArray?
    var source: IsiXVTKIsoSurfaceSource?, blendingSource: IsiXVTKIsoSurfaceSource?
    var iso: [IsiXVTKActor?] = [nil, nil], Biso: [IsiXVTKActor?] = [nil, nil]
    var isoBuildSeconds: [TimeInterval] = [0, 0]
    var firstObject: DCMPix?, blendingFirstObject: DCMPix?
    var matrix: [Double] = [], blendingMatrix: [Double] = []
    var needsDisplay = false
FIELDS
    func deleteActor(_ actor: Int) { iso[actor] = nil }
    func BdeleteActor(_ actor: Int) { Biso[actor] = nil }
    func buildSurface(_ source: IsiXVTKIsoSurfaceSource?, actor: Int, _ resolution: Float, _ transparency: Float,
                      _ r: Float, _ g: Float, _ b: Float, _ isocontour: Float, _ useDecimate: Bool, _ decimateVal: Float,
                      _ useSmooth: Bool, _ smoothVal: Int, first: DCMPix?, matrix: [Double], delete: (Int) -> Void) -> IsiXVTKActor? {
        source?.surface(at: isocontour)
    }

METHODS
}

func check(_ condition: Bool, _ what: String) {
    print(condition ? "PASS:" : "FAIL:", what)
    if !condition { failures += 1 }
}
var failures = 0

func volume(_ count: Int, _ value: Float) -> UnsafeMutableBufferPointer<Float> {
    let voxels = UnsafeMutableBufferPointer<Float>.allocate(capacity: count)
    voxels.initialize(repeating: value)
    return voxels
}
/// A white pixel as the viewer keeps it: the four bytes of a float.
let white = Float(bitPattern: 0xFFFF_FFFF)

for rgb in [false, true] {
    let name = rgb ? "RGB series" : "grey series"
    let view = View()
    let voxels = volume(100, rgb ? white : 200), fused = volume(100, 200)
    view.pixList = NSMutableArray()
    view.blendingPixList = NSMutableArray()
    if rgb {
        view.colourVoxels = UnsafeBufferPointer(voxels)
        view.greyVoxels = .allocate(capacity: 100)
        view.updateGreyVoxels()
        view.source = IsiXVTKIsoSurfaceSource(UnsafeMutableBufferPointer(start: view.greyVoxels, count: 100))
    } else {
        view.source = IsiXVTKIsoSurfaceSource(voxels)
    }
    view.blendingSource = IsiXVTKIsoSurfaceSource(fused)
    func ok(opacity: Float = 1) {
        for surface in 0..<2 {
            view.changeActor(surface, 0.5, opacity, 1, 1, 1, 100, false, 0, false, 0)
            view.BchangeActor(surface, 0.5, opacity, 1, 1, 1, 100, false, 0, false, 0)
        }
    }
    func sizes() -> [Int] { (view.iso + view.Biso).map { $0?.size ?? -1 } }
    ok()
    check(sizes() == [100, 100, 100, 100], "\(name): the surfaces of the whole volume \(sizes())")

    for i in 0..<40 { voxels[i] = 0 }
    view.volumeDataChanged(Notification(name: .init("edit"), object: view.pixList))
    ok()
    check(sizes() == [60, 60, 100, 100], "\(name): after an edit both surfaces are of the new voxels \(sizes())")

    for i in 0..<30 { fused[i] = 0 }
    view.volumeDataChanged(Notification(name: .init("edit"), object: view.blendingPixList))
    ok()
    check(sizes() == [60, 60, 70, 70], "\(name): after an edit of the fused series its surfaces are of its new voxels \(sizes())")

    let built = [view.source!.built, view.blendingSource!.built]
    ok(opacity: 0.5)
    check([view.source!.built, view.blendingSource!.built] == built && view.iso[0]!.opacity == 0.5,
          "\(name): a change of transparency alone builds nothing")
}
exit(failures == 0 ? 0 : 1)
'''

code = HARNESS.replace('FIELDS', '\n'.join('    ' + field(name) for name in FIELDS)).replace(
    'METHODS', '\n'.join('    @objc ' + method(name) if 'volumeDataChanged' in name else method(name).replace('private ', '')
                         for name in METHODS))
with tempfile.TemporaryDirectory(prefix='isix-sr-voxel-edit-') as name:
    folder = Path(name)
    (folder / 'main.swift').write_text(code)
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', str(folder / 'main.swift'),
                            *isix_modules.module_flags('IsiXVolumeRendering', folder / 'modules'), '-o', str(folder / 'test')],
                           capture_output=True, text=True, timeout=600)
    if built.returncode:
        print('FAIL: the methods do not compile in the stand-in:\n' + built.stderr[-4000:])
        sys.exit(1)
    run = subprocess.run([str(folder / 'test')], capture_output=True, text=True, timeout=60)
    print('\n'.join(line for line in run.stdout.splitlines() if line[:5] in ('PASS:', 'FAIL:')))
    if run.returncode:
        print(run.stderr[-2000:], file=sys.stderr)
        sys.exit(1)
print('PASS: the surfaces built after an edit are of the voxels the viewer has')
