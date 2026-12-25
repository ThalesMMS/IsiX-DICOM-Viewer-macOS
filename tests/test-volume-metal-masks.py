#!/usr/bin/env python3
"""The Metal ray cast draws mask layers in the volume.

A viewer's mask layers - label volumes with a palette - were drawn only by
the planar pictures: the 2D viewer and the planes of the reformatting windows.
The volume rendering window, opened from the same viewer, showed none of them.
A composite render now takes up to four layers (`VolumeMaskLayer`), each
placed by its own affine, and draws each label as a lit surface in its
palette's colour, composed by depth with the image's volume.

Checked here, in the sources:
- the request carries the layers, the kernel binds four label volumes, their
  bricks, one palette and their parameters, and both submission paths hand
  them over;
- the 3D view asks the 2D viewer's layers for those of the phase it shows,
  only for the main view of a volume rendering window, and hands them to the
  render; a change of the layers draws the 3D windows again.

And on the GPU, a 32^3 volume of 1 mm voxels under a parallel camera, half a
millimetre a pixel:
- no layer, an empty list and a layer whose labels are all transparent draw
  the image's bytes, with empty-space skipping on and off;
- an opaque label is drawn in its colour, lit head-on, and its edge lies half
  a voxel outside its outer voxel centres, where a trilinear sample of the
  label is one half;
- a label at half opacity lets half of what is behind through: the background,
  and another label;
- a transparent label in front hides nothing;
- the image's volume in front hides a label, and behind it does not;
- a layer of half the resolution, placed by its own affine, draws the same
  surface; 16-bit labels read the palette's second row;
- the first visible label can be picked through neither an opaque surface
  nor a crop. The deterministic preview survives refinement, an exclusion
  hides the label and the image together, and restoration redraws both;
- the bricks leap the rays as far as no label lies: the same bytes with
  empty-space skipping on and off;
- a projection draws no label;
- labels are uploaded once for a key, a palette once for its key, and an
  empty list lets the labels go;
- Metal 4 submission, where the device has it, draws the same bytes.

`<git revision>` as an optional argument reads the sources from that revision,
the negative control.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import process_graph_stand_in  # the Metal sources read their development switches through PreferencesSource

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(path):
    if revision:
        try:
            return subprocess.check_output(['git', '-C', str(root), 'show', revision + ':' + path],
                                           stderr=subprocess.DEVNULL).decode('utf-8')
        except subprocess.CalledProcessError:
            return ''
    return (root / path).read_text()


failures = []
renderer = read('Horos/Sources/VolumeMetalRenderer.swift')
submitter = read('Horos/Sources/Metal4ComputeSubmitter.swift')
metal = read('Horos/Sources/VRController+VolumeMetal.swift')
hook = read('Horos/Sources/VRView+VolumeHost.swift')
layers = read('Horos/Sources/ViewerMaskLayers.swift')
for needle, why in [
        ('public let masks: [VolumeMaskLayer]?', 'a render request carries no mask layers'),
        ('array<texture3d<ushort, access::read>, 4> maskLabels [[texture(3)]]', 'the kernel binds no label volumes'),
        ('array<texture3d<ushort, access::read>, 4> maskBricks [[texture(7)]]', 'the kernel binds no bricks of the labels'),
        ('texture2d<float, access::read> maskPalette [[texture(11)]]', 'the kernel binds no palette'),
        ('constant MaskParams &masks [[buffer(7)]]', 'the kernel binds no mask parameters'),
        ('uint maskCount = mode == 0 ? uint(p.cropMax.w) : 0u;', 'a projection would draw labels'),
        ('textures: [texture, clut, pictureTexture] + masks.textures', 'Metal 4 submission does not bind the layers'),
        ('for (index, bound) in masks.textures.enumerated() { encoder.setTexture(bound, index: 3 + index) }',
         'Metal 3 submission does not bind the layers'),
        ('geometryDepth: geometryDepth, masks: maskLayers)', 'the facade does not hand its layers to the request'),
        ('source: Self.shader, macros: macros, functions: ["volumeRender", "volumeBrickRanges"]))',
         'a renderer that draws no layer compiles the kernels of the layers'),
        ('source: Self.shader, macros: macros.merging(["VOLUME_MASKS": true]) { $1 }', 'the kernels of the layers are not a variant of their own'),
        ('encoder.setComputePipelineState(masks.pipeline ?? pipeline)', 'a render without layers does not run the kernel that knows none')]:
    if needle not in renderer:
        failures.append(why)
if 'textureCapacity = 14' not in submitter:
    failures.append('a Metal 4 slot cannot bind the textures for clipping and picking structures')
if 'renderer.maskLayers = masks' not in metal:
    failures.append("the render does not receive the view's layers")
if not any('renderer.pictureTarget = nil' in cleanup and 'renderer.maskLayers = nil' in cleanup
           for cleanup in re.findall(r'defer\s*\{([^{}]*)\}', metal)):
    failures.append('the layers of one render stay set for the next')
if 'let masks = fused ? nil : horosVolumeMaskLayers()' not in hook or 'picture: direct, masks: masks' not in hook:
    failures.append('the render hook does not ask the view for its mask layers')
for needle, why in [('controller.volumeView === self', 'a preset preview would draw the layers'),
                    ('controller.styleName != "noNib"', 'the hidden renderer of a reformatting window would draw the layers'),
                    ('ViewerMaskLayers.existing(for: viewer)', 'the view does not read the 2D viewer\'s layers'),
                    ('phase: Int(controller.curMovieIndex())', 'the view does not ask for the layers of the phase it shows')]:
    if needle not in hook:
        failures.append(why)
for needle, why in [('func volumeLayers(phase: Int, frameOfReferenceUID: String?) -> [VolumeMaskLayer]', 'the viewer\'s layers are not given as volumes'),
                    ('store.visibleLayers(on: volume)', 'the volumes are not the visible layers of the phase'),
                    ('(controller as? VRController)?.volumeView?.needsDisplay = true', 'a change of the layers does not draw the 3D windows again')]:
    if needle not in layers:
        failures.append(why)
if failures:
    for failure in failures:
        print('FAIL:', failure)
    raise SystemExit(1)

DRIVER = r'''
import Foundation
import Metal
import simd

func expect(_ ok: Bool, _ reason: @autoclosure () -> String) { if !ok { print("FAIL: " + reason()); exit(1) } }

let side = 32, picture = 64

func labels8(_ value: (Int, Int, Int) -> UInt8, side n: Int = side) -> Data {
    var bytes = [UInt8](); bytes.reserveCapacity(n * n * n)
    for k in 0..<n { for j in 0..<n { for i in 0..<n { bytes.append(value(i, j, k)) } } }
    return Data(bytes)
}

/// A palette row: the colours of the labels given, the others transparent.
func palette(_ colours: [Int: [UInt8]], rows: Int = 1) -> Data {
    var bytes = [UInt8](repeating: 0, count: rows * 256 * 4)
    for (label, colour) in colours { for c in 0..<4 { bytes[label * 4 + c] = colour[c] } }
    return Data(bytes)
}

func layer(_ labels: Data, _ colours: Data, key: String, paletteKey: String? = nil, bytesPerLabel: Int = 1, side n: Int = side,
           voxelToWorld: simd_float4x4 = matrix_identity_float4x4) throws -> VolumeMaskLayer {
    try VolumeMaskLayer(labels: labels, bytesPerLabel: bytesPerLabel, width: n, height: n, depth: n, voxelToWorld: voxelToWorld,
                        palette: colours, voxelKey: key, paletteKey: paletteKey ?? key)
}

@main struct Check {
    static func main() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { print("skipped: no Metal device"); exit(2) }
        func volume(_ value: (Int, Int, Int) -> Float) throws -> ResliceVolume {
            var voxels = [Float](); for k in 0..<side { for j in 0..<side { for i in 0..<side { voxels.append(value(i, j, k)) } } }
            return try ResliceVolume(width: side, height: side, depth: side, voxels: voxels.withUnsafeBufferPointer { Data(buffer: $0) },
                                     voxelToWorld: matrix_identity_float4x4)
        }
        // Looking along +z; pixel (x, y) is the ray at world (x / 2 - 0.25, y / 2 - 0.25).
        let camera = try VolumeCamera(position: SIMD3(15.5, 15.5, -60), focalPoint: SIMD3(15.5, 15.5, 15.5), viewUp: SIMD3(0, -1, 0),
                                      parallel: true, parallelScale: 16, viewAngle: 30, clippingRange: nil)
        // Values of 500 and more are opaque white; below, nothing.
        var colour = [UInt8](); for _ in 0..<256 { colour += [255, 255, 255, 255] }
        let transfer = try VolumeTransferFunction(level: 500, width: 1000, colour: Data(colour), opacity: (0..<256).map { $0 >= 128 ? 1 : 0 })
        func render(_ engine: VolumeMetalRenderer, _ masks: [VolumeMaskLayer]?, mode: VolumeRenderingMode = .composite) throws -> [UInt8] {
            let request = try VolumeRenderRequest(camera: camera, transfer: transfer, mode: mode, shading: VolumeShading(enabled: false),
                                                  crop: nil, width: picture, height: picture, sampleStep: 0.25, masks: masks)
            return [UInt8](try engine.render(request).bgra)
        }
        /// Red, green and blue of a pixel.
        func rgb(_ bytes: [UInt8], _ x: Int, _ y: Int) -> [Int] { [2, 1, 0].map { Int(bytes[4 * (y * picture + x) + $0]) } }
        func near(_ found: [Int], _ wanted: [Int], _ slack: Int = 3) -> Bool { zip(found, wanted).allSatisfy { abs($0 - $1) <= slack } }

        let skipping = try VolumeMetalRenderer(device: device, emptySpaceSkipping: true)
        let marching = try VolumeMetalRenderer(device: device, emptySpaceSkipping: false)
        let engines = [("skipping", skipping), ("marching", marching)]
        // The image: nothing, or a slab of bone in front of or behind the labels.
        let empty = try volume { _, _, _ in 0 }
        let slabInFront = try volume { _, _, k in (2...4).contains(k) ? 1000 : 0 }
        let slabBehind = try volume { _, _, k in (26...28).contains(k) ? 1000 : 0 }

        // A cube of label 1, voxels 10...21 along each axis.
        func inCube(_ i: Int, _ j: Int, _ k: Int) -> Bool { (10...21).contains(i) && (10...21).contains(j) && (10...21).contains(k) }
        let cube = labels8 { i, j, k in inCube(i, j, k) ? 1 : 0 }
        let red: [UInt8] = [255, 0, 0, 255], green: [UInt8] = [0, 255, 0, 255], blue: [UInt8] = [0, 0, 255, 255]
        // Head-on, a label's colour is lit whole, plus the highlight: 0.2.
        let litRed = [255, 51, 51], litGreen = [51, 255, 51], litBlue = [51, 51, 255]

        var reference: [String: [UInt8]] = [:]
        for (name, engine) in engines {
            // 1. Without a visible label, the image's bytes, from the kernel that knows no layer.
            try engine.upload(slabBehind)
            let compiled = MetalComputePipelineCache.compilations
            let image = try render(engine, nil)
            _ = try render(engine, [])
            expect(MetalComputePipelineCache.compilations == compiled, "\(name): a render without layers compiles the kernels of the layers")
            expect(rgb(image, 32, 32) == [255, 255, 255], "\(name): the image's slab is not drawn")
            expect(try render(engine, []) == image, "\(name): an empty list of layers changes the picture")
            let hidden = try layer(cube, palette([1: [255, 0, 0, 0]]), key: "hidden")
            expect(try render(engine, [hidden]) == image, "\(name): a layer of transparent labels changes the picture")

            // 2. An opaque label, lit head-on, over nothing.
            try engine.upload(empty)
            let opaque = try render(engine, [try layer(cube, palette([1: red]), key: "cube")])
            expect(near(rgb(opaque, 32, 32), litRed), "\(name): an opaque label is \(rgb(opaque, 32, 32)), not its lit colour")
            expect(engine.structureHit(at: SIMD2(0.5, 0.5))?.label == 1 && engine.structureHit(at: .zero) == nil,
                   "\(name): picking does not match the visible label")
            // Its edge: world 9.5 is pixel 19.5, world 21.5 pixel 43.5.
            for (x, y, inside) in [(19, 32, false), (20, 32, true), (43, 32, true), (44, 32, false), (32, 19, false), (32, 20, true),
                                   (32, 43, true), (32, 44, false), (5, 5, false)] {
                let drawn = rgb(opaque, x, y) != [0, 0, 0]
                expect(drawn == inside, "\(name): pixel (\(x), \(y)) is \(drawn ? "" : "not ")drawn; the label's edge is half a voxel past its centres")
            }
            reference[name] = opaque

            // 3. Half opacity: half of the lit colour over the background.
            let half = try render(engine, [try layer(cube, palette([1: [255, 0, 0, 128]]), key: "cube", paletteKey: "half")])
            expect(near(rgb(half, 32, 32), [154, 26, 26]), "\(name): a label at half opacity is \(rgb(half, 32, 32))")

            // 4. Two labels along the ray: 1 in front, 2 behind.
            let two = labels8 { i, j, k in
                guard (10...21).contains(i), (10...21).contains(j) else { return 0 }
                return (4...6).contains(k) ? 1 : ((10...21).contains(k) ? 2 : 0)
            }
            let veiled = try render(engine, [try layer(two, palette([1: [255, 0, 0, 128], 2: green]), key: "two")])
            expect(near(rgb(veiled, 32, 32), [179, 179, 51], 4), "\(name): a label behind one at half opacity is \(rgb(veiled, 32, 32))")
            expect(engine.structureHit(at: SIMD2(0.5, 0.5))?.label == 1, "\(name): missed the first translucent surface")
            let unveiled = try render(engine, [try layer(two, palette([2: green]), key: "two", paletteKey: "front hidden")])
            expect(near(rgb(unveiled, 32, 32), litGreen), "\(name): a transparent label in front hides the one behind: \(rgb(unveiled, 32, 32))")
            expect(engine.structureHit(at: SIMD2(0.5, 0.5))?.label == 2, "\(name): an invisible label blocked picking")
            // The same two labels as two layers.
            let front = labels8 { i, j, k in (10...21).contains(i) && (10...21).contains(j) && (4...6).contains(k) ? 1 : 0 }
            let layered = try render(engine, [try layer(front, palette([1: [255, 0, 0, 128]]), key: "front"),
                                              try layer(cube, palette([1: green]), key: "cube", paletteKey: "green")])
            expect(near(rgb(layered, 32, 32), [179, 179, 51], 4), "\(name): two layers along a ray are \(rgb(layered, 32, 32))")

            // 5. The image in front hides the label; behind, it does not.
            try engine.upload(slabInFront)
            let behindBone = try render(engine, [try layer(cube, palette([1: red]), key: "cube")])
            expect(rgb(behindBone, 32, 32) == [255, 255, 255], "\(name): a label shows through the image in front of it: \(rgb(behindBone, 32, 32))")
            expect(engine.structureHit(at: SIMD2(0.5, 0.5)) == nil, "\(name): picked behind bone")
            try engine.upload(slabBehind)
            let beforeBone = try render(engine, [try layer(cube, palette([1: red]), key: "cube")])
            expect(near(rgb(beforeBone, 32, 32), litRed), "\(name): the image behind a label covers it: \(rgb(beforeBone, 32, 32))")
            expect(rgb(beforeBone, 5, 5) == [255, 255, 255], "\(name): the image is not drawn beside the label")
            // A projection draws no label.
            expect(try render(engine, [try layer(cube, palette([1: red]), key: "cube")], mode: .maximum) == render(engine, nil, mode: .maximum),
                   "\(name): a projection draws a label")

            // 6. Half the resolution, placed by its own affine: label voxel j
            // has its centre at world 2 j + 0.5, so voxels 5...10 end at 9.5 and 21.5.
            try engine.upload(empty)
            let coarse = labels8({ i, j, k in (5...10).contains(i) && (5...10).contains(j) && (5...10).contains(k) ? 1 : 0 }, side: 16)
            let placed = simd_float4x4(columns: (SIMD4(2, 0, 0, 0), SIMD4(0, 2, 0, 0), SIMD4(0, 0, 2, 0), SIMD4(0.5, 0.5, 0.5, 1)))
            let scaled = try render(engine, [try layer(coarse, palette([1: red]), key: "coarse", side: 16, voxelToWorld: placed)])
            expect(near(rgb(scaled, 32, 32), litRed), "\(name): a layer placed by its own affine is \(rgb(scaled, 32, 32))")
            for (x, inside) in [(19, false), (20, true), (43, true), (44, false)] {
                expect((rgb(scaled, x, 32) != [0, 0, 0]) == inside, "\(name): a layer placed by its own affine has its edge elsewhere, at pixel \(x)")
            }

            // 7. 16-bit labels: 300 is column 44 of the palette's second row.
            let wide = [UInt16]((0..<(side * side * side)).map { n in inCube(n % side, (n / side) % side, n / (side * side)) ? 300 : 0 })
            let wideLayer = try layer(wide.withUnsafeBufferPointer { Data(buffer: $0) }, palette([300: blue], rows: 2), key: "wide", bytesPerLabel: 2)
            let second = try render(engine, [wideLayer])
            expect(near(rgb(second, 32, 32), litBlue), "\(name): a 16-bit label is \(rgb(second, 32, 32))")

            // 8. What is kept on the GPU.
            let uploads = engine.maskVolumeUploads, palettes = engine.maskPaletteUploads
            _ = try render(engine, [wideLayer])
            expect(engine.maskVolumeUploads == uploads && engine.maskPaletteUploads == palettes, "\(name): the same layer is uploaded again")
            _ = try render(engine, [try layer(wideLayer.labels, palette([300: green], rows: 2), key: "wide", paletteKey: "recoloured", bytesPerLabel: 2)])
            expect(engine.maskVolumeUploads == uploads && engine.maskPaletteUploads == palettes + 1, "\(name): a new palette uploads the labels again")
            _ = try render(engine, nil)
            expect(engine.maskBytes == side * side * side * 2, "\(name): a render that names no layers lets them go")
            _ = try render(engine, [])
            expect(engine.maskBytes == 0, "\(name): an empty list keeps the labels on the GPU")
        }
        expect(reference["skipping"] == reference["marching"], "the bricks of the labels change the picture")
        // A label small and far from the others, in a volume of many bricks: every pixel the same, leaping or not.
        let scattered = labels8 { i, j, k in
            (i - 6) * (i - 6) + (j - 7) * (j - 7) + (k - 25) * (k - 25) <= 9 ? 3 : (inCube(i, j, k) && (i + j + k) % 7 != 0 ? 1 : 0)
        }
        var pictures: [[UInt8]] = []
        for (_, engine) in engines {
            try engine.upload(slabBehind)
            pictures.append(try render(engine, [try layer(scattered, palette([1: [255, 0, 0, 96], 3: blue]), key: "scattered")]))
        }
        expect(pictures[0] == pictures[1], "leaping the empty bricks of the labels changes the picture")
        expect(rgb(pictures[0], 12, 14) != [255, 255, 255], "the small label is not drawn")

        func checkSelection(_ engine: VolumeMetalRenderer) throws {
            try engine.upload(slabBehind)
            let two = labels8 { i, j, k in inCube(i, j, k) ? UInt8(k < 15 ? 1 : 51) : 0 }
            let masks = [try layer(two, palette([1: [255, 0, 0, 77], 51: green]), key: "structures")]
            let point = SIMD2(0.5, 0.5)
            let preview = try render(engine, masks)
            expect(engine.structureHit(at: point)?.label == 1, "missed front structure at 30 percent opacity")
            engine.visibility = VolumeVisibility(labels8 { _, _, k in k < 15 ? 0 : 1 })
            let isolated = try render(engine, masks)
            expect(isolated != preview && engine.structureHit(at: point)?.label == 51, "selection failed to uncover the second surface")
            let cut = try VolumeRenderRequest(camera: camera, transfer: transfer, mode: .composite, shading: VolumeShading(enabled: false),
                                              crop: nil, width: picture, height: picture, sampleStep: 0.25,
                                              clippingPlanes: [SIMD4(0, 0, 1, -22)], masks: masks)
            _ = try engine.render(cut)
            expect(engine.structureHit(at: point) == nil, "picked a clipped surface")
            engine.visibility = VolumeVisibility(Data(count: side * side * side))
            expect(rgb(try render(engine, []), 32, 32) == [0, 0, 0], "body exclusion without labels kept the slab")
            expect(rgb(try render(engine, masks), 32, 32) == [0, 0, 0], "body exclusion kept a label")
            engine.visibility = nil
            expect(try render(engine, masks) == preview, "restoring the selection lost the original")
            engine.cinematicSample = 1
            let first = try render(engine, masks)
            expect(rgb(first, 32, 32)[1] > 100, "cinematic rendering erased the label")
            engine.cinematicSample = 2
            expect(try render(engine, masks) != first, "no stochastic refinement behind the label")
            engine.cinematicSample = 1
            expect(try render(engine, masks) == first, "a sample did not repeat")
            expect(engine.structureHit(at: point)?.label == 1, "refinement corrupted the deterministic hit")
            let onlyImage = try render(engine, nil)
            let transparent = try layer(two, palette([:]), key: "structures", paletteKey: "transparent")
            expect(try render(engine, [transparent]) == onlyImage, "a clear layer changed the unmasked sample")
            let tinted = try layer(two, palette([1: [255, 0, 0, 77]]), key: "structures", paletteKey: "tinted")
            let blended = try render(engine, [tinted])
            let plain = rgb(onlyImage, 32, 32)
            // The highlight can exceed white. It is clipped only once after
            // the translucent label has been blended with the radiance.
            let expected = zip([306, 51, 51], plain).map { min(255, (77 * $0 + 178 * $1) / 255) }
            expect(near(rgb(blended, 32, 32), expected, 4), "foreground tint \(rgb(blended, 32, 32)), expected \(expected) over \(plain)")
            engine.cinematicSample = 0
            expect(try render(engine, masks) == preview, "the preview retained a stochastic sample")
            print("Mask hit map bytes:", engine.interactionBytes)
        }
        try checkSelection(skipping)
        var backends = "Metal 3"
        if #available(macOS 26.0, *), Metal4ComputeSubmitter.isSupported(device) {
            let four = try VolumeMetalRenderer(device: device, emptySpaceSkipping: true, backend: .metal4)
            try four.upload(slabBehind)
            let same = try render(four, [try layer(scattered, palette([1: [255, 0, 0, 96], 3: blue]), key: "scattered")])
            expect(same == pictures[0], "Metal 4 submission draws the layers differently")
            expect(try render(four, nil) == render(skipping, nil), "Metal 4 submission draws the image differently")
            try checkSelection(four)
            backends = "Metal 3 and Metal 4"
        }
        print("PASS: labels are lit surfaces half a voxel past their centres, composed by depth and opacity with the image and with each other, placed by their own affine, 8 and 16 bits, kept on the GPU by their keys, the same leaping or not (\(backends))")
    }
}
'''

with tempfile.TemporaryDirectory(prefix='horos-volume-masks-') as name:
    work = Path(name)
    sources = ['VolumeAllocation.swift', 'VolumeSession.swift', 'MPRMetalReslicer.swift', 'VolumeMetalRenderer.swift',
               'MetalPerformanceTrace.swift', 'MetalComputePipelineCache.swift', 'Metal4ComputeSubmitter.swift']
    for source in sources:
        (work / source).write_text(read('Horos/Sources/' + source))
    (work / 'Check.swift').write_text(DRIVER)
    build = subprocess.run(['xcrun', 'swiftc', '-O', '-parse-as-library', '-suppress-warnings',
                            *[str(work / s) for s in sources], *process_graph_stand_in.swift_flags(work / 'isix'), str(work / 'Check.swift'), '-o', str(work / 'check')])
    if build.returncode:
        print('FAIL: the renderer does not build with the masks driver')
        raise SystemExit(1)
    raise SystemExit(subprocess.run([str(work / 'check')], timeout=300).returncode)
