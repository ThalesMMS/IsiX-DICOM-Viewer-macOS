#!/usr/bin/env python3
"""A fly-through has the frames it was asked for, from the first step's camera to the last one's.

The path was sampled at a sum of single precision intervals, which passed the
end of the curve before the last frame for nearly half of the counts, 60, 100
and 200 among them: the film stopped short of the last step, and a loop lost
one frame more than the repeated one. The places of the steps were summed in
the same way, and the last one could be missing.

FlyThru.swift, Camera, Point3D and the function of IsiXVolumeRendering that
places the frames are compiled as they are, with N3Geometry; the curves, which
are VTK's in the application, are stand-ins that join the points by straight
lines. Steps taken without a crop make frames without one. Every count from 2 to 5000 is asked of -path:::, and the cameras of
whole paths are compared for some of them, with and without the loop.

`<git revision>` as an optional argument reads FlyThru.swift from that
revision: the negative control.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import subprocess
import sys
import tempfile

import n3_geometry_harness as harness

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None

CURVES = r'''
import Foundation

class Interpolation3D: NSObject {
    var places: [Float] = [], points: [Point3D] = []
    func addPoint(_ t: Float, _ p: Point3D!) { places.append(t); points.append(p) }
    func evaluate(at t: Float) -> Point3D! {
        guard let next = places.firstIndex(where: { $0 >= t }) else { return points.last }
        if places[next] == t || next == 0 { return points[next] }
        let (a, b) = (points[next - 1], points[next]), part = (t - places[next - 1]) / (places[next] - places[next - 1])
        return Point3D(x: a.x + (b.x - a.x) * part, y: a.y + (b.y - a.y) * part, z: a.z + (b.z - a.z) * part)
    }
}
final class Spline3D: Interpolation3D {}
final class Piecewise3D: Interpolation3D {}
'''

MAIN = r'''
import Foundation

var failures: [String] = []
func step(_ i: Int, of steps: Int) -> Camera {
    let camera = Camera()
    camera.position = Point3D(x: Float(i) * 10, y: 5 - Float(i), z: 300.5 + Float(i * i))
    camera.focalPoint = Point3D(x: Float(i), y: 2, z: 100)
    camera.viewUp = Point3D(x: 0, y: 1, z: 0)
    camera.viewAngle = 30
    camera.setWLWW(40 + Float(i), 400 - Float(i))
    camera.movieIndexIn4D = 4 * i
    for plane in 0..<6 {
        camera.croppingPlanes[plane] = NSValue(n3Plane: N3PlaneMake(N3VectorMake(CGFloat(plane), CGFloat(i), 0), N3VectorMake(1, 0, 0)))!
    }
    return camera
}
func same(_ a: Any?, _ b: Camera) -> Bool {
    guard let a = a as? Camera else { return false }
    return a.exportToXML()!.isEqual(b.exportToXML()!)
}

// Every count: the places on the curve are read back as the path's points.
let line = NSMutableArray(array: [Point3D(x: 0, y: 0, z: 0), Point3D(x: 1, y: 0, z: 0)])
let counted = FlyThru(firstCamera: nil)
var short: [Int] = []
for frames in 2...5000 {
    counted.numberOfFrames = Int32(frames)
    let path = counted.path(line, 2, false)
    if path.count != frames || (path.firstObject as! Point3D).x != 0 || (path.lastObject as! Point3D).x != 1 { short.append(frames) }
}
if !short.isEmpty { failures.append("\(short.count) counts of frames are short or end before the last step: \(short.prefix(12))…") }

for loop in [false, true] {
    for method in [Int32(1), 2] {
        for steps in 2...7 {
            for frames in [2, 10, 12, 50, 60, 100, 200] {
                let what = "\(steps) steps, \(frames) frames\(loop ? ", a loop" : "")"
                let fly = FlyThru(firstCamera: nil)
                let cameras = (0..<steps).map { step($0, of: steps) }
                cameras.forEach(fly.addCamera)
                fly.loop = loop
                fly.interpolationMethod = method
                fly.numberOfFrames = Int32(frames)
                fly.computePath()
                let path = fly.pathCameras!
                if path.count != frames || Int(fly.numberOfFrames) != frames { failures.append("\(what): the path has \(path.count)"); continue }
                if !same(path.firstObject, cameras[0]) { failures.append("\(what): the first frame is not the first step") }
                if same(path.lastObject, cameras[loop ? 0 : steps - 1]) == loop {
                    failures.append("\(what): \(loop ? "the first frame is repeated" : "the last frame is not the last step")")
                }
                // The steps: on the scale of the slider, one place each, the first step again at the end of a loop.
                let ends = loop ? steps : steps - 1, all = loop ? frames + 1 : frames
                let positions = (fly.stepsPositionInPath! as! [NSNumber]).map(\.intValue)
                if positions != (0...ends).map({ $0 * all / ends }) { failures.append("\(what): the steps are marked at \(positions)") }
            }
        }
    }
}
// A camera taken without a crop holds the planes of the box around the volume and
// says they are none: copied, saved and read again, and in every frame of a
// fly-through whose steps all do. Planes given to it later are a crop.
for (cropped, expected) in [([Int](), true), ([1], false), ([0, 1, 2], false)] {
    let fly = FlyThru(firstCamera: nil)
    for i in 0..<3 {
        let camera = step(i, of: 3)
        if !cropped.contains(i) { camera.markWithoutCrop() }
        fly.addCamera(camera)
    }
    fly.numberOfFrames = 12
    fly.computePath()
    let frames = (fly.pathCameras! as! [Camera]).map(\.holdsNoCrop)
    if frames != Array(repeating: expected, count: 12) { failures.append("steps \(cropped) cropped: the frames without a crop are \(frames)") }
}
do {
    let camera = step(1, of: 2), cropped = step(1, of: 2)
    camera.markWithoutCrop()
    let copy = camera.copy() as! Camera, saved = Camera(dictionary: camera.exportToXML() as? [AnyHashable: Any])!
    if !camera.holdsNoCrop || !copy.holdsNoCrop || !saved.holdsNoCrop { failures.append("a camera without a crop does not stay so in a copy or a file") }
    let savedCrop = Camera(dictionary: cropped.exportToXML() as? [AnyHashable: Any])!
    if cropped.holdsNoCrop || (cropped.copy() as! Camera).holdsNoCrop || savedCrop.holdsNoCrop { failures.append("a camera with a crop loses it in a copy or a file") }
    copy.croppingPlanes[2] = NSValue(n3Plane: N3PlaneMake(N3VectorMake(7, 7, 7), N3VectorMake(0, 1, 0)))!
    saved.croppingPlanes = copy.croppingPlanes
    if copy.holdsNoCrop || saved.holdsNoCrop || !camera.holdsNoCrop { failures.append("planes given to a camera afterwards are not taken as a crop") }
}
for failure in failures.prefix(12) { print("FAIL: \(failure)") }
if failures.count > 12 { print("FAIL: \(failures.count - 12) more") }
exit(failures.isEmpty ? 0 : 1)
'''


def run(command, **kwargs):
    done = subprocess.run(command, capture_output=True, text=True, **kwargs)
    if done.returncode:
        sys.exit('FAIL: ' + ' '.join(map(str, command[:2])) + '\n' + '\n'.join(
            line for line in done.stderr.splitlines() if 'error' in line)[-3000:])


with tempfile.TemporaryDirectory(prefix='horos-flythru-frames-') as temp:
    folder = Path(temp)
    path = 'Horos/Sources/FlyThru.swift'
    (folder / 'FlyThru.swift').write_bytes(
        subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}']) if revision else (root / path).read_bytes())
    (folder / 'Curves.swift').write_text(CURVES)
    (folder / 'main.swift').write_text(MAIN)
    (folder / 'bridging.h').write_text('#define HOROS_BRIDGING_HEADER 1\n#import <Cocoa/Cocoa.h>\n#import "Camera.h"\n')
    # The module as far as the path needs it: the file that places the frames.
    run(['xcrun', 'swiftc', '-O', '-parse-as-library', '-swift-version', '6', '-module-name', 'IsiXVolumeRendering',
         '-emit-library', '-static', '-emit-module', '-emit-module-path', str(folder / 'IsiXVolumeRendering.swiftmodule'),
         '-o', str(folder / 'libIsiXVolumeRendering.a'), str(root / 'Modules/IsiXVolumeRendering/Sources/FlyThruPath.swift')])
    harness.build(folder / 'n3')
    run(['xcrun', 'swiftc', '-O', '-suppress-warnings', '-I', str(folder), '-import-objc-header', str(folder / 'bridging.h'),
         '-Xcc', '-I' + str(root / 'Horos/Sources'), '-Xcc', '-I' + str(root / 'Nitrogen/Sources'),
         *(str(folder / name) for name in ('main.swift', 'Curves.swift', 'FlyThru.swift')),
         *(str(root / 'Horos/Sources' / name) for name in ('Camera.swift', 'Point3D.swift', 'FlyThruWindow.swift')),
         str(folder / 'libIsiXVolumeRendering.a'), *harness.libraries(folder / 'n3'),
         '-framework', 'Cocoa', '-framework', 'QuartzCore', '-framework', 'Accelerate', '-o', str(folder / 'test')])
    done = subprocess.run([str(folder / 'test')], capture_output=True, text=True, timeout=300)
print(done.stdout, end='')
if done.returncode:
    sys.exit(f'FAIL: exit {done.returncode} {done.stderr[-600:]}')
print('PASS: every count of frames from 2 to 5000 runs from the first step to the last, and a loop does not repeat the first')
