#!/usr/bin/env python3
"""The information panel of a 3D point of the volume rendering window.

The panel has a colour well, a radius slider, "All Points" and "Set Default":

* the colour well gives whatever the colour panel picked, grey (the grey
  slider), CMYK and named colours included, and NSColor raises an exception
  ("need to first convert colorspace") when asked for the red, green or blue of
  a colour that is not RGB. Every colour, for the selected point and for all
  points, reaches the spheres as the RGB the surfaces get for it
  (SRController.surfaceRGB): generic RGB, black for a colour that does not
  convert;
* the slider shows the radius of the point, the default one or that of the ROI
  the point came from, without the scale its sphere is drawn in. A change of
  the colour alone leaves the size of the spheres with "All Points", and the
  default radius with "Set Default".

The methods are compiled from VRView+Points3D.swift and SRController.swift, as
they are, into a stand-in view whose spheres record the colour and the radius
they get.

    python3 tests/test-vr-point-panel.py [<git revision>]

A revision reads VRView+Points3D.swift from it instead of the tree: the
negative control.
"""
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def source(name, at=None):
    path = 'Horos/Sources/' + name
    if at:
        return subprocess.run(['git', '-C', str(ROOT), 'show', f'{at}:{path}'], check=True, capture_output=True, text=True).stdout
    return (ROOT / path).read_text(encoding='utf-8')


def member(text, signature):
    """The declaration that starts with `signature`, through its closing brace."""
    start = text.index(signature)
    depth = 0
    for index in range(text.index('{', start), len(text)):
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        if depth == 0:
            return text[start:index + 1] + '\n'
    raise LookupError(signature)


SIGNATURES = (
    'func add3DPoint(_ x: Double, _ y: Double, _ z: Double, _ radius: Float',
    'func add3DPoint(_ x: Double, _ y: Double, _ z: Double) {',
    'func add3DPointActor(',
    'func IBSetSelected3DPointColor(',
    'func IBSetSelected3DPointRadius(',
    'func IBPropagate3DPointsSettings(',
    'func setSelected3DPointColor(',
    'func setAll3DPointsColor(',
    'func set3DPointAt(_ index: UInt32, color: NSColor)',
    'func setSelected3DPointRadius(',
    'func setAll3DPointsRadius(',
    'func set3DPointAt(_ index: UInt32, radius: Float)',
    'func save3DPointsDefaultProperties(',
)

STANDIN = r'''
import AppKit

final class Sphere { var rgb: [Double] = [], radius = 0.0 }

@MainActor final class VTK {
    var spheres: [UnsafeMutableRawPointer: Sphere] = [:]
    func makePointSphereX(_ x: Double, y: Double, z: Double, radius: Double, red: Double, green: Double, blue: Double) -> UnsafeMutableRawPointer? {
        let actor = UnsafeMutableRawPointer.allocate(byteCount: 8, alignment: 8), sphere = Sphere()
        sphere.rgb = [red, green, blue]; sphere.radius = radius
        spheres[actor] = sphere
        return actor
    }
    func addPointActor(_ actor: UnsafeMutableRawPointer) {}
    func setPointActor(_ actor: UnsafeMutableRawPointer, red: Double, green: Double, blue: Double) { spheres[actor]!.rgb = [red, green, blue] }
    func setPointActor(_ actor: UnsafeMutableRawPointer, centerX: Double, y: Double, z: Double, radius: Double) { spheres[actor]!.radius = radius }
}

@MainActor enum SRController {
@@SURFACE@@
}

struct PreferenceKey<Value> { let name: String }
enum VolumeRenderingPreferences {
    static let points3DColorRed = PreferenceKey<Float>(name: "red"), points3DColorGreen = PreferenceKey<Float>(name: "green")
    static let points3DColorBlue = PreferenceKey<Float>(name: "blue"), points3DColorAlpha = PreferenceKey<Float>(name: "alpha")
    static let points3DRadius = PreferenceKey<Float>(name: "radius")
}
final class Preferences {
    var values: [String: Float] = [:]
    func set(_ value: Float, for key: PreferenceKey<Float>) { values[key.name] = value }
}

@MainActor final class View {
    let horos_vtk = VTK()
    let horos_factor: Float = 7, horos_superSampling: Float = 3.5
    let horos_point3DActorArray = NSMutableArray(), horos_point3DPositionsArray = NSMutableArray()
    let horos_point3DRadiusArray = NSMutableArray(), horos_point3DColorsArray = NSMutableArray()
    var horos_point3DDefaultRadius: Float = 5, horos_point3DDefaultColorRed: Float = 0, horos_point3DDefaultColorGreen: Float = 1
    var horos_point3DDefaultColorBlue: Float = 0, horos_point3DDefaultColorAlpha: Float = 1
    var point3DPropagateToAll: NSButton? = NSButton(), point3DColorWell: NSColorWell? = NSColorWell()
    var point3DRadiusSlider: NSSlider? = NSSlider(value: 1, minValue: 0.1, maxValue: 10, target: nil, action: nil)
    var needsDisplay = false, selected: UInt32 = 1
    let processGraph = (preferences: Preferences(), 0)
    func isAny3DPointSelected() -> Bool { true }
    func selected3DPointIndex() -> UInt32 { selected }

    /// What the press on a sphere does before the panel comes up.
    func openPanel(at index: UInt32) {
        selected = index
        point3DRadiusSlider?.floatValue = (horos_point3DRadiusArray[Int(index)] as! NSNumber).floatValue
        point3DColorWell?.color = horos_point3DColorsArray[Int(index)] as! NSColor
    }
    func sphere(_ index: Int) -> Sphere { horos_vtk.spheres[(horos_point3DActorArray[index] as! NSValue).pointerValue!]! }

@@METHODS@@
}

@main @MainActor struct Probe {
    static var failed = false
    static func check(_ condition: Bool, _ message: String) {
        if !condition { print("FAIL:", message); failed = true }
    }

    static func colours() {
        let pattern = NSColor(patternImage: NSImage(size: NSSize(width: 2, height: 2), flipped: false) { _ in true })
        let colours: [(String, NSColor, [Double]?)] = [
            ("RGB", NSColor(calibratedRed: 1, green: 0.592, blue: 0.608, alpha: 1), [1, 0.592, 0.608]),
            ("grey", NSColor(calibratedWhite: 0.5, alpha: 1), [0.5, 0.5, 0.5]),
            ("CMYK", NSColor(deviceCyan: 0.1, magenta: 0.2, yellow: 0.3, black: 0, alpha: 1), nil),
            ("named", NSColor.systemPink, nil),
            ("pattern", pattern, [0, 0, 0]),
        ]
        for (name, colour, expected) in colours {
            for all in [false, true] {
                let view = View()
                for x in 0..<3 { view.add3DPoint(Double(x), 0, 0) }
                view.openPanel(at: 1)
                view.point3DPropagateToAll?.state = all ? .on : .off
                let well = NSColorWell()
                well.color = colour
                let surface = SRController.surfaceRGB(colour)
                view.IBSetSelected3DPointColor(well)
                for i in 0..<3 {
                    let rgb = i == 1 || all ? expected ?? [Double(surface.red), Double(surface.green), Double(surface.blue)] : [0, 1, 0]
                    check(zip(view.sphere(i).rgb, rgb).allSatisfy { abs($0 - $1) < 1e-3 }, "\(name), all \(all), point \(i): \(view.sphere(i).rgb), not \(rgb)")
                }
                check(view.horos_point3DColorsArray[1] as? NSColor == well.color, "\(name): the list does not keep the colour of the well")
            }
        }
    }

    /// The slider shows the radius of a point, and what the panel applies is
    /// what it shows: a point of the default radius, and one of a ROI's.
    static func radii() {
        for (radius, name) in [(Float(5), "default"), (2, "of a ROI")] {
            let view = View()
            for x in 0..<2 {
                if name == "default" { view.add3DPoint(Double(x), 0, 0) } else { view.add3DPoint(Double(x), 0, 0, radius, 1, 0, 0) }
            }
            view.openPanel(at: 0)
            check(view.point3DRadiusSlider?.floatValue == radius, "radius \(name): the slider is at \(view.point3DRadiusSlider!.floatValue)")
            let drawn = view.sphere(0).radius
            check(drawn == Double(radius * 3.5), "radius \(name): the sphere is drawn with \(drawn)")

            view.point3DPropagateToAll?.state = .on
            view.point3DColorWell?.color = .blue
            view.IBSetSelected3DPointColor(view.point3DColorWell)
            view.IBPropagate3DPointsSettings(view.point3DPropagateToAll)
            for i in 0..<2 { check(view.sphere(i).radius == drawn, "radius \(name): the colour alone made the sphere \(view.sphere(i).radius), not \(drawn)") }

            view.save3DPointsDefaultProperties(nil)
            check(view.horos_point3DDefaultRadius == radius && view.processGraph.preferences.values["radius"] == radius,
                  "radius \(name): Set Default keeps \(view.horos_point3DDefaultRadius)")

            // A radius chosen on the slider is the one the panel shows next.
            view.point3DRadiusSlider?.floatValue = 8
            view.IBSetSelected3DPointRadius(view.point3DRadiusSlider)
            view.openPanel(at: 1)
            check(view.point3DRadiusSlider?.floatValue == 8 && view.sphere(1).radius == 28, "a chosen radius is not kept: \(view.sphere(1).radius)")
        }
    }
    static func main() {
        colours()
        radii()
        print(failed ? "failed" : "done")
        exit(failed ? 1 : 0)
    }
}
'''

points = source('VRView+Points3D.swift', revision)
methods = '\n'.join(member(points, signature) for signature in SIGNATURES)
program = STANDIN.replace('@@METHODS@@', methods).replace('@@SURFACE@@', member(source('SRController.swift'), 'static func surfaceRGB'))
with tempfile.TemporaryDirectory(prefix='isix-vr-point-panel-') as name:
    folder = Path(name)
    (folder / 'probe.swift').write_text(program, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', str(folder / 'probe.swift'), '-o', str(folder / 'probe')],
                           capture_output=True, text=True, timeout=600)
    if built.returncode:
        raise SystemExit('FAIL: the methods do not compile in the stand-in:\n' + built.stderr[-4000:])
    run = subprocess.run([str(folder / 'probe')], capture_output=True, text=True, timeout=60)
    print(run.stdout, end='')
    if run.returncode or not run.stdout.rstrip().endswith('done'):
        raise SystemExit('FAIL: exit %d\n%s' % (run.returncode, run.stderr[-1500:]))
print('PASS: the panel of a 3D point shows its radius and takes grey, CMYK, named and pattern colours')
