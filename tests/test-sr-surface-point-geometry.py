#!/usr/bin/env python3
"""Click, surface pick and exported DICOM coincide on a landmark phantom at 1x/2x.

vtkWorldPointPicker without a z-buffer lands on the camera focal plane. Surface
Rendering's iso actors are PickableOff, so that fallback is what throw3DPointOnSurface
used. A landmark on a surface offset from the focal plane must not export the
focal-plane voxel. The same window click at backing scale 1 and 2 must yield the
same world point and the same DICOM voxel.

The voxel is the series' whichever surfaces are shown: SRView's conversion,
compiled here from SRView+Points.swift into a stand-in view, gives the same
column, row and slice with the first surface shown, with the second alone and
with the fused series' alone, for an oblique series away from the origin whose
slices go forwards, backwards or have no interval. The point ROI made from the
voxel is read back at the point it came from, and the one the viewers are told to
show is its column, row and slice, whatever the size of a pixel.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
import isix_modules  # noqa: E402

points = (root / 'Horos/Sources/SRView+Points.swift').read_text(encoding='utf-8')


def method(name):
    """A method of SRView+Points.swift as it is, its attributes dropped; empty when it has none of that name."""
    at = points.find('    func %s(' % name)
    return re.sub(r'@objc\([^)]*\)\s*', '', points[at:points.index('\n    }\n', at) + 7]) if at >= 0 else ''


code = r'''
import AppKit
import Foundation
import IsiXImaging
import IsiXVolumeRendering
import simd

/// What the conversion reads of the view: its first slice, its surfaces and the slices' orientation.
struct Slice {
    var originX, originY, originZ, pixelSpacingX, pixelSpacingY, sliceInterval, sliceThickness: Double
}
struct Surface { var position: SIMD3<Double> }
final class SurfaceView {
    var firstObject: Slice?
    var iso: [Surface?] = [nil, nil]
    var Biso: [Surface?] = [nil, nil]
    var matrix = SurfacePlacement.identity
CONVERSION
}

@MainActor final class BackingView: NSView {
    var scale: CGFloat = 1
    override func convertToBacking(_ point: NSPoint) -> NSPoint {
        NSPoint(x: point.x * scale, y: point.y * scale)
    }
}

@MainActor func near(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ eps: Double = 1e-8) -> Bool {
    simd_length(a - b) < eps
}

// The code under test is the main actor's.
MainActor.assumeIsolated {
let identity: [NSNumber] = [
    1, 0, 0, 0,
    0, 1, 0, 0,
    0, 0, 1, 0,
    0, 0, 0, 1,
]
let rotatedZ: [NSNumber] = [
    0, -1, 0, 0,
    1,  0, 0, 0,
    0,  0, 1, 0,
    0,  0, 0, 1,
]

let world = SRSurfacePointGeometry.voxel(
    fromWorldX: 14, y: 26, z: 38,
    rowMajorMatrix: identity,
    actorPositionX: 10, actorPositionY: 20, actorPositionZ: 30,
    spacingX: 2, spacingY: 3, spacingZ: 4)!
precondition(abs(world.x - 2) < 1e-8 && abs(world.y - 2) < 1e-8 && abs(world.z - 2) < 1e-8,
             "FAIL: identity convert3Dto2Dpoint formula drifted")

let rotated = SRSurfacePointGeometry.voxel(
    fromWorldX: 0, y: 2, z: 0,
    rowMajorMatrix: rotatedZ,
    actorPositionX: 10, actorPositionY: 0, actorPositionZ: 0,
    spacingX: 1, spacingY: 1, spacingZ: 1)!
precondition(abs(rotated.x + 8) < 1e-8 && abs(rotated.y) < 1e-8 && abs(rotated.z) < 1e-8,
             "FAIL: actor-matrix conversion no longer matches convert3Dto2Dpoint")

let matrixOnly = SRSurfacePointGeometry.voxel(
    fromWorldX: 4, y: 6, z: 8,
    rowMajorMatrix: identity,
    actorPositionX: 0, actorPositionY: 0, actorPositionZ: 0,
    spacingX: 0, spacingY: 0, spacingZ: 0)!
precondition(abs(matrixOnly.x - 4) < 1e-8 && abs(matrixOnly.y - 6) < 1e-8 && abs(matrixOnly.z - 8) < 1e-8,
             "FAIL: without a position or a spacing the orientation matrix must still be inverted")

// An oblique series away from the origin, its column axis against the patient's.
let row = simd_normalize(SIMD3(1.0, 0.2, 0)), normal = simd_normalize(SIMD3(-0.02, 0.1, 0.9))
let across = simd_normalize(simd_cross(normal, row)), up = simd_cross(row, across)
let cosines = [row, across, up].flatMap { [Float($0.x), Float($0.y), Float($0.z)] }
let origin = SIMD3(-120.5, 80.25, -400.75)
for (interval, thickness) in [(1.25, 1.25), (-1.25, 1.25), (0, 1.25)] {
    let step = interval != 0 ? interval : thickness
    let voxel = SIMD3(400.0, 300.0, 57.0)
    let world = origin + voxel.x * 0.7 * row + voxel.y * 0.7 * across + voxel.z * step * up
    let view = SurfaceView()
    view.matrix = SurfacePlacement.userMatrix(cosines: cosines)
    view.firstObject = Slice(originX: origin.x, originY: origin.y, originZ: origin.z, pixelSpacingX: 0.7, pixelSpacingY: 0.7,
                             sliceInterval: interval, sliceThickness: thickness)
    let placed = Surface(position: SurfacePlacement.position(origin: origin, userMatrix: view.matrix))
    let fused = Surface(position: SIMD3(7, 8, 9))
    for (shown, iso, Biso) in [("the first surface", [placed, nil], [nil, nil]), ("both", [placed, placed], [nil, nil]),
                               ("the second surface alone", [nil, placed], [nil, nil]),
                               ("a fused surface alone", [nil, nil], [fused, nil])] as [(String, [Surface?], [Surface?])] {
        view.iso = iso
        view.Biso = Biso
        var dc = [world.x, world.y, world.z], sc = [0.0, 0.0, 0.0]
        view.convert3Dto2Dpoint(&dc, &sc)
        precondition(near(SIMD3(sc[0], sc[1], sc[2]), voxel, 1e-3), "FAIL: with \(shown), interval \(interval), the voxel is \(sc)")
    }
    let point = SRSurfacePoint(x: voxel.x, y: voxel.y, z: voxel.z)
    precondition(point.slice == 57)
    let sliceOrigin = origin + voxel.z * step * up
    let orientation = [row, across, up].flatMap { [$0.x, $0.y, $0.z] }
    let back = ImagePlaneCoordinates.patientPoint(x: Double(point.roiPoint.x), y: Double(point.roiPoint.y), pixelCenter: true,
                                                  originX: sliceOrigin.x, originY: sliceOrigin.y, originZ: sliceOrigin.z,
                                                  orientation: orientation, spacingX: 0.7, spacingY: 0.7)
    precondition(near(back, world, 1e-6), "FAIL: the point ROI is read back at \(back), not \(world)")
}
precondition(SRSurfacePoint(x: 0, y: 0, z: 2.5).slice == 3 && SRSurfacePoint(x: 0, y: 0, z: 2.4).slice == 2)
precondition(SRSurfacePoint(x: 0, y: 0, z: -1.2).slice == -1, "FAIL: a point before the series is not on its first slice")

// 0.7 x 0.7 x 1.25 mm: column 400, row 300, slice 57, each a little off the centre of its voxel.
let spaced = SurfaceView()
spaced.firstObject = Slice(originX: -120, originY: -110, originZ: 30, pixelSpacingX: 0.7, pixelSpacingY: 0.7,
                           sliceInterval: 1.25, sliceThickness: 1.25)
var clicked = [-120 + 399.8 * 0.7, -110 + 300.3 * 0.7, 30 + 56.7 * 1.25], pixel = [0.0, 0.0, 0.0]
spaced.convert3Dto2Dpoint(&clicked, &pixel)
let shown = SRSurfacePoint(x: pixel[0], y: pixel[1], z: pixel[2])
precondition(shown.displayedPoint == ["x": 400, "y": 300, "z": 57],
             "FAIL: the point the viewers are told to show is \(shown.displayedPoint)")
precondition(shown.displayedPoint["z"]?.intValue == shown.slice, "FAIL: a double click shows another slice than a 3D point is put on")
var nowhere = [1.0, 2.0, 3.0], kept = [-1.0, -1.0, -1.0]
SurfaceView().convert3Dto2Dpoint(&nowhere, &kept)
precondition(kept == [-1, -1, -1], "FAIL: a view without a series converts a point")

let landmark = SIMD3<Double>(40, 22, 8)
let cameraPosition = SIMD3<Double>(32, 32, 80)
let focal = SIMD3<Double>(32, 32, 16)
let viewUp = SIMD3<Double>(0, 1, 0)
let parallelScale = 32.0
let viewport1 = SIMD2<Double>(400, 300)
let viewport2 = SIMD2<Double>(800, 600)

let display1 = SRSurfacePointGeometry.displayPoint(
    forWorld: landmark,
    viewportWidth: viewport1.x, viewportHeight: viewport1.y,
    cameraPositionX: cameraPosition.x, cameraPositionY: cameraPosition.y, cameraPositionZ: cameraPosition.z,
    focalX: focal.x, focalY: focal.y, focalZ: focal.z,
    viewUpX: viewUp.x, viewUpY: viewUp.y, viewUpZ: viewUp.z,
    parallelScale: parallelScale, viewAngle: 30, parallel: true)!
let display2 = NSPoint(x: display1.x * 2, y: display1.y * 2)

let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                       styleMask: .borderless, backing: .buffered, defer: false)
let view = BackingView(frame: NSRect(x: 20, y: 15, width: 400, height: 300))
window.contentView!.addSubview(view)
let windowClick = NSPoint(x: 20 + display1.x, y: 15 + display1.y)
view.scale = 1
let backing1 = SRSurfacePointGeometry.displayPoint(windowClick, in: view)
view.scale = 2
let backing2 = SRSurfacePointGeometry.displayPoint(windowClick, in: view)
precondition(abs(backing1.x - display1.x) < 1e-8 && abs(backing1.y - display1.y) < 1e-8)
precondition(abs(backing2.x - display2.x) < 1e-8 && abs(backing2.y - display2.y) < 1e-8)

@MainActor func pick(display: NSPoint, viewport: SIMD2<Double>) -> (focal: SIMD3<Double>, surface: SIMD3<Double>, voxel: SRSurfacePoint) {
    let focalWorld = SRSurfacePointGeometry.focalPlaneWorld(
        fromDisplayX: display.x, y: display.y,
        viewportWidth: viewport.x, viewportHeight: viewport.y,
        cameraPositionX: cameraPosition.x, cameraPositionY: cameraPosition.y, cameraPositionZ: cameraPosition.z,
        focalX: focal.x, focalY: focal.y, focalZ: focal.z,
        viewUpX: viewUp.x, viewUpY: viewUp.y, viewUpZ: viewUp.z,
        parallelScale: parallelScale, viewAngle: 30, parallel: true)!
    let surfaceWorld = SRSurfacePointGeometry.surfaceWorld(
        fromDisplayX: display.x, y: display.y,
        viewportWidth: viewport.x, viewportHeight: viewport.y,
        cameraPositionX: cameraPosition.x, cameraPositionY: cameraPosition.y, cameraPositionZ: cameraPosition.z,
        focalX: focal.x, focalY: focal.y, focalZ: focal.z,
        viewUpX: viewUp.x, viewUpY: viewUp.y, viewUpZ: viewUp.z,
        parallelScale: parallelScale, viewAngle: 30, parallel: true,
        planePointX: landmark.x, planePointY: landmark.y, planePointZ: landmark.z,
        planeNormalX: 0, planeNormalY: 0, planeNormalZ: 1)!
    let voxel = SRSurfacePointGeometry.voxel(
        fromWorldX: surfaceWorld.x, y: surfaceWorld.y, z: surfaceWorld.z,
        rowMajorMatrix: identity,
        actorPositionX: 0, actorPositionY: 0, actorPositionZ: 0,
        spacingX: 1, spacingY: 1, spacingZ: 1)!
    return (focalWorld, surfaceWorld, voxel)
}

let at1 = pick(display: backing1, viewport: viewport1)
let at2 = pick(display: backing2, viewport: viewport2)
precondition(near(SIMD3(at1.surface.x, at1.surface.y, at1.surface.z), landmark),
             "FAIL: 1x surface pick missed the landmark")
precondition(near(SIMD3(at2.surface.x, at2.surface.y, at2.surface.z), landmark),
             "FAIL: 2x surface pick missed the landmark")
precondition(near(SIMD3(at1.voxel.x, at1.voxel.y, at1.voxel.z), landmark),
             "FAIL: exported DICOM voxel does not match the landmark")
precondition(near(SIMD3(at2.voxel.x, at2.voxel.y, at2.voxel.z), landmark),
             "FAIL: 2x exported DICOM voxel drifted from the landmark")
precondition(!near(at1.focal, landmark, 0.5),
             "FAIL: fixture collapsed; focal-plane pick must not already sit on the surface")
let focalVoxel = SRSurfacePointGeometry.voxel(
    fromWorldX: at1.focal.x, y: at1.focal.y, z: at1.focal.z,
    rowMajorMatrix: identity,
    actorPositionX: 0, actorPositionY: 0, actorPositionZ: 0,
    spacingX: 1, spacingY: 1, spacingZ: 1)!
precondition(abs(focalVoxel.z - 16) < 1e-6,
             "FAIL: WorldPointPicker fallback is no longer the focal-plane slice")
precondition(abs(focalVoxel.z - landmark.z) > 1,
             "FAIL: exporting the focal-plane pick would report the landmark")

print("PASS: click, surface pick and exported DICOM coincide at 1x/2x; focal-plane picker does not")
}
'''
with tempfile.TemporaryDirectory(prefix='horos-sr-surface-point-') as d:
    p = Path(d)
    (p / 'main.swift').write_text(code.replace('CONVERSION', method('seriesVoxel') + method('convert3Dto2Dpoint')))
    subprocess.run(
        ['xcrun', 'swiftc',
         str(root / 'Horos/Sources/VRInteractionGeometry.swift'),
         str(root / 'Horos/Sources/SRSurfacePointGeometry.swift'),
         str(p / 'main.swift'), *isix_modules.module_flags('IsiXVolumeRendering', p / 'modules'), '-o', str(p / 'test')],
        check=True)
    subprocess.run([str(p / 'test')], check=True)
