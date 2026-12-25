//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import Metal
import simd

/// Volume rendering in Metal: ray casting on the same `ResliceVolume` the
/// MPR engine consumes, with the host's window, CLUT and opacity curve as the
/// transfer function, the host's camera, its clipping range as a thick slab
/// and its shading values. Composite, MIP, MinIP and mean are the four modes
/// the host's 3D viewer offers. Nothing here reads DICOM, presets, Core Data
/// or the host's views: the bridge hands in numbers.
///
/// Conventions, each fixed by `tests/test-volume-metal-renderer.py`:
/// - the image plane is centred on the focal point; pixel (x, y) has its
///   centre at `((x + 0.5) / width * 2 − 1) · halfWidth` to the right and
///   `−((y + 0.5) / height * 2 − 1) · halfHeight` up, row 0 at the top;
/// - a parallel camera has `halfHeight = parallelScale`; a perspective one
///   `halfHeight = tan(viewAngle / 2)` per unit of distance from the eye;
/// - rays march in world millimetres with a fixed `sampleStep`, starting at
///   `max(near, entry)` and stopping at `min(far, exit)` of the volume box
///   (a sample within 1e-4 of a step past the exit is still taken),
///   where near/far are the camera's clipping range measured along the
///   viewing direction from the eye; a sample counts when its index
///   coordinates lie within `[-0.5, dim − 0.5]` plus 1e-4 voxel of slack
///   (the MPR rim convention, tolerant of float-normalised directions);
/// - the transfer function is indexed by `(scalar − (level − width/2)) / width`
///   clamped to [0, 1]; opacity is per millimetre of ray and corrected for the
///   step as `1 − (1 − α)^step`; compositing is front to back, stopping at
///   α ≥ 0.99;
/// - projections output the reduced scalar and colour it through the same
///   window and CLUT, so a MIP compares numerically with the CPU slab;
/// - a projection asked to sample as the host's VTK ray caster does
///   spans only the voxel centres, `[0, dim − 1]`, and places its samples
///   every step from the near plane, the first one past the entry: VTK starts
///   each ray on the near plane, clips it to its cropping bounds and takes
///   `1 + ⌊distance / step⌋` steps to the first sample;
/// - a composite render draws mask layers too (`VolumeMaskLayer`): label
///   volumes, each placed by its own affine, whose labels are surfaces in
///   the colours of a palette. A ray is inside a label where the label is
///   that of the nearest voxel and the eight voxels around the sample hold
///   it by half or more, weighted as a trilinear sample weighs them; where
///   it enters one, the label's colour, lit along its surface, is composed
///   in front of the image's sample at the label's own opacity, which is
///   not per millimetre. The background, a value without a colour and a
///   transparent label are no label. The rays are those of the image's
///   volume: its box, crop, clipping range and geometry bound the labels.
public enum VolumeRenderingMode: Int {
    case composite = 0, maximum = 1, minimum = 2, mean = 3
}

public struct VolumeTransferFunction {
    public let level: Float, width: Float
    /// RGBA bytes, one colour an entry: 256 entries over the window, or more
    /// for the host's 16-bit CLUT; for an RGB volume, three tables one
    /// after the other, the red, green and blue components'.
    public let colour: Data
    /// One opacity in [0, 1] an entry, per millimetre of ray.
    public let opacity: [Float]
    /// The largest table the renderer takes: a texture's width.
    public static let maximumEntries = 16384

    public init(level: Float, width: Float, colour: Data, opacity: [Float]) throws {
        guard level.isFinite, width.isFinite, width > 0 else { throw ResliceFailure.geometry("The window has no width.") }
        guard opacity.count >= 256, opacity.count <= Self.maximumEntries,
              colour.count == 4 * opacity.count || colour.count == 12 * opacity.count,
              opacity.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 })
        else { throw ResliceFailure.geometry("The transfer function needs as many colours as opacities, 256 or more, and opacities in [0, 1].") }
        self.level = level; self.width = width; self.colour = colour; self.opacity = opacity
    }

    /// The host keeps its opacity curve as points `(x, y)` with x in 0…256
    /// over the window and y in 0…1, linearly interpolated; an empty curve is
    /// the linear ramp. This expands it to the 256-entry table.
    public static func opacityTable(points: [SIMD2<Float>]) -> [Float] {
        var curve = points.filter { $0.x.isFinite && $0.y.isFinite }.sorted { $0.x < $1.x }
        if curve.isEmpty { curve = [SIMD2(0, 0), SIMD2(256, 1)] }
        if curve.first!.x > 0 { curve.insert(SIMD2(0, 0), at: 0) }
        if curve.last!.x < 256 { curve.append(SIMD2(256, 1)) }
        // Entry i is the curve at x = i · 256 / 255, so entry 0 is exactly the
        // curve's start (zero below the window, as VTK evaluates it) and entry
        // 255 its end; sampling at i + 0.5 leaks a small opacity into every
        // sample below the window, which over a long path through air adds up.
        return (0..<256).map { index -> Float in
            let x = Float(index) * 256 / 255
            var previous = curve[0]
            for point in curve.dropFirst() {
                if x <= point.x {
                    let span = point.x - previous.x
                    let t = span > 0 ? (x - previous.x) / span : 1
                    return min(1, max(0, previous.y + (point.y - previous.y) * t))
                }
                previous = point
            }
            return min(1, max(0, curve.last!.y))
        }
    }
}

public struct VolumeCamera {
    public let position: SIMD3<Float>, focalPoint: SIMD3<Float>, viewUp: SIMD3<Float>
    public let parallel: Bool
    /// Half the image height in millimetres (parallel) or the view angle in degrees (perspective).
    public let parallelScale: Float, viewAngle: Float
    /// Distances from the eye along the viewing direction; nil renders the whole box.
    public let clippingRange: SIMD2<Float>?
    /// A stereo eye: tan of VTK's −eye angle / 2 for the left eye, +
    /// for the right, about the focal point; 0 for a single view.
    public let eyeShear: Float
    /// VTK's window centre: the image shows the view-plane window
    /// [centre − 1, centre + 1] in units of its half width and height, so a
    /// view that moves it keeps the volume where its own matrices put it.
    public let windowCenter: SIMD2<Float>

    public init(position: SIMD3<Float>, focalPoint: SIMD3<Float>, viewUp: SIMD3<Float>, parallel: Bool,
                parallelScale: Float, viewAngle: Float, clippingRange: SIMD2<Float>?, eyeShear: Float = 0,
                windowCenter: SIMD2<Float> = .zero) throws {
        let numbers = [position, focalPoint, viewUp].flatMap { [$0.x, $0.y, $0.z] } + [parallelScale, viewAngle, eyeShear, windowCenter.x, windowCenter.y]
        guard numbers.allSatisfy({ $0.isFinite }) else { throw ResliceFailure.geometry("The camera is not finite.") }
        guard simd_length(focalPoint - position) > 1e-6 else { throw ResliceFailure.geometry("The camera sits on its focal point.") }
        let forward = simd_normalize(focalPoint - position)
        guard simd_length(simd_cross(forward, viewUp)) > 1e-6 else { throw ResliceFailure.geometry("The view-up vector is parallel to the viewing direction.") }
        guard parallel ? parallelScale > 0 : (viewAngle > 0 && viewAngle < 180) else { throw ResliceFailure.geometry("The camera has no field of view.") }
        if let range = clippingRange {
            guard range.x.isFinite, range.y.isFinite, range.y > range.x, range.x >= 0 else { throw ResliceFailure.geometry("The clipping range is empty.") }
        }
        self.position = position; self.focalPoint = focalPoint; self.viewUp = viewUp
        self.parallel = parallel; self.parallelScale = parallelScale; self.viewAngle = viewAngle
        self.clippingRange = clippingRange
        self.eyeShear = eyeShear
        self.windowCenter = windowCenter
    }

    var forward: SIMD3<Float> { simd_normalize(focalPoint - position) }
    var right: SIMD3<Float> { simd_normalize(simd_cross(forward, viewUp)) }
    var up: SIMD3<Float> { simd_normalize(simd_cross(right, forward)) }
}

/// The volume property's material and the renderer's lights, as VTK's ray
/// caster shades with them (`vtkEncodedGradientShader`): each light
/// adds the material's ambient times its ambient colour and intensity, and the
/// diffuse and specular terms times its intensity. The headlight VTK creates
/// when a renderer has none - the only light of the host's 3D views - has a
/// black ambient colour, so the material's ambient adds nothing; that is the
/// default here. The light is the headlight, along the camera's direction, and
/// lighting is two-sided, as `vtkRenderer` has it by default.
public struct VolumeShading {
    public let enabled: Bool
    public let ambient: Float, diffuse: Float, specular: Float, specularPower: Float
    /// Sum over the lights of intensity × ambient colour, and of intensity.
    public let lightAmbient: Float, lightIntensity: Float
    public let shadowStrength: Float, interactiveShadows: Bool
    public init(enabled: Bool, ambient: Float = 0.15, diffuse: Float = 0.9, specular: Float = 0.3, specularPower: Float = 15,
                lightAmbient: Float = 0, lightIntensity: Float = 1, shadowStrength: Float = 0, interactiveShadows: Bool = false) {
        self.enabled = enabled; self.ambient = ambient; self.diffuse = diffuse; self.specular = specular; self.specularPower = specularPower
        self.lightAmbient = lightAmbient; self.lightIntensity = lightIntensity
        self.shadowStrength = shadowStrength.isFinite ? min(1, max(0, shadowStrength)) : 0
        self.interactiveShadows = interactiveShadows
    }
    /// The coefficients the kernel applies: ambient, diffuse, specular, power.
    var terms: SIMD4<Float> { SIMD4(ambient * lightAmbient, diffuse * lightIntensity, specular * lightIntensity, specularPower) }
}

/// A label volume a composite render draws over the image's volume: one
/// integer a voxel, 0 for none, 8 or 16 bits in the machine's byte order,
/// column after column, row after row, slice after slice, placed in the
/// world by its own affine, and the colour of each label.
public struct VolumeMaskLayer {
    public let labels: Data
    public let bytesPerLabel: Int
    public let width: Int, height: Int, depth: Int
    public let voxelToWorld: simd_float4x4
    /// RGBA bytes, not premultiplied, 256 labels a row: label `v` is at
    /// column `v % 256` of row `v / 256`. Alpha 0 draws nothing.
    public let palette: Data
    /// Name the voxels and the palette: equal keys, equal bytes. What the
    /// renderer keeps on the GPU for a key is not made again.
    public let voxelKey: String, paletteKey: String

    /// The most layers a render draws.
    public static let maximumLayers = 4
    static let paletteWidth = 256
    /// A 3D texture's largest side.
    static let maximumSide = 2048

    public init(labels: Data, bytesPerLabel: Int, width: Int, height: Int, depth: Int, voxelToWorld: simd_float4x4,
                palette: Data, voxelKey: String, paletteKey: String) throws {
        guard bytesPerLabel == 1 || bytesPerLabel == 2, width > 0, height > 0, depth > 0,
              max(width, height, depth) <= Self.maximumSide, labels.count == width * height * depth * bytesPerLabel
        else { throw ResliceFailure.geometry("The mask labels do not match their size.") }
        let row = Self.paletteWidth * 4
        guard !palette.isEmpty, palette.count % row == 0, palette.count / row <= 256
        else { throw ResliceFailure.geometry("The mask palette is not rows of 256 colours.") }
        let determinant = voxelToWorld.determinant
        guard determinant.isFinite, abs(determinant) > 1e-12 else { throw ResliceFailure.geometry("The mask has no place in the volume.") }
        self.labels = labels; self.bytesPerLabel = bytesPerLabel
        self.width = width; self.height = height; self.depth = depth
        self.voxelToWorld = voxelToWorld; self.palette = palette
        self.voxelKey = voxelKey; self.paletteKey = paletteKey
    }

    var paletteRows: Int { palette.count / (Self.paletteWidth * 4) }
}

/// Retain a completed immutable selection by identity across camera changes.
/// The input image is never rewritten. One byte per image voxel in slice order.
final class VolumeVisibility {
    let bytes: Data
    let revision = UUID()
    init(_ bytes: Data) { self.bytes = bytes }
}

public struct VolumeRenderRequest {
    public let camera: VolumeCamera
    public let transfer: VolumeTransferFunction
    public let mode: VolumeRenderingMode
    public let shading: VolumeShading
    /// Axis-aligned crop in voxel index coordinates, or nil for the whole volume.
    public let crop: (minimum: SIMD3<Float>, maximum: SIMD3<Float>)?
    public let width: Int, height: Int
    public let viewportSize: SIMD2<Int>, viewportOrigin: SIMD2<Int>
    public let sampleStep: Float
    public let background: SIMD3<Float>
    /// Value written where a projection ray finds no sample; the host passes
    /// its volume minimum so the picture matches VTK's own outside value.
    public let scalarBackground: Float
    /// A projection sampled as the host's VTK ray caster samples it: voxel-centre
    /// box, samples anchored on the camera's near plane. Composite ignores it.
    public let anchoredProjection: Bool
    /// Clipping planes in voxel index coordinates, (a, b, c, d) keeping
    /// a·v + d ≥ 0: the host's crop box, which need not be axis-aligned,
    /// and whatever else the mapper holds, up to 32. Each ray is clipped
    /// against them as VTK's ray caster clips it.
    public let clippingPlanes: [SIMD4<Float>]
    public static let maximumClippingPlanes = 32
    /// width × height floats, top row first: opaque geometry's distance from
    /// the eye along camera.forward, in millimetres. Infinity leaves a ray whole.
    public let geometryDepth: Data?
    /// The mask layers a composite render draws, in this order. Nil draws
    /// none and leaves on the GPU what an earlier render put there: another
    /// view of the same volume, which shows no masks. An empty list lets it go.
    public let masks: [VolumeMaskLayer]?

    public init(camera: VolumeCamera, transfer: VolumeTransferFunction, mode: VolumeRenderingMode, shading: VolumeShading,
                crop: (minimum: SIMD3<Float>, maximum: SIMD3<Float>)?, width: Int, height: Int, sampleStep: Float,
                background: SIMD3<Float> = SIMD3(0, 0, 0), scalarBackground: Float? = nil,
                viewportSize: SIMD2<Int>? = nil, viewportOrigin: SIMD2<Int> = .zero,
                anchoredProjection: Bool = false, clippingPlanes: [SIMD4<Float>] = [], geometryDepth: Data? = nil,
                masks: [VolumeMaskLayer]? = nil) throws {
        guard width > 0, height > 0, width <= 8192, height <= 8192 else { throw ResliceFailure.geometry("The image has no extent.") }
        guard (masks?.count ?? 0) <= VolumeMaskLayer.maximumLayers
        else { throw ResliceFailure.geometry("A render draws at most \(VolumeMaskLayer.maximumLayers) mask layers.") }
        guard geometryDepth == nil || geometryDepth?.count == width * height * MemoryLayout<Float>.stride
        else { throw ResliceFailure.geometry("The geometry depth does not match the image.") }
        guard sampleStep.isFinite, sampleStep > 0 else { throw ResliceFailure.geometry("The sample step must be positive.") }
        let viewport = viewportSize ?? SIMD2(width, height)
        guard viewport.x > 0, viewport.y > 0, viewport.x <= 8192, viewport.y <= 8192,
              viewportOrigin.x >= 0, viewportOrigin.y >= 0,
              viewportOrigin.x <= viewport.x - width, viewportOrigin.y <= viewport.y - height
        else { throw ResliceFailure.geometry("The image region is outside the viewport.") }
        if let crop { guard (0..<3).allSatisfy({ crop.maximum[$0] > crop.minimum[$0] }) else { throw ResliceFailure.geometry("The crop box is empty.") } }
        guard clippingPlanes.count <= Self.maximumClippingPlanes,
              clippingPlanes.allSatisfy({ plane in (0..<4).allSatisfy { plane[$0].isFinite } && simd_length(SIMD3(plane.x, plane.y, plane.z)) > 0 })
        else { throw ResliceFailure.geometry("The crop planes are not usable.") }
        self.camera = camera; self.transfer = transfer; self.mode = mode; self.shading = shading; self.crop = crop
        self.width = width; self.height = height; self.sampleStep = sampleStep; self.background = background
        self.scalarBackground = scalarBackground ?? (transfer.level - transfer.width * 0.5)
        self.viewportSize = viewport; self.viewportOrigin = viewportOrigin
        self.anchoredProjection = anchoredProjection
        self.clippingPlanes = clippingPlanes
        self.geometryDepth = geometryDepth
        self.masks = masks
    }
}

public struct VolumeRenderResult {
    /// width × height × 4 bytes, BGRA, row 0 at the top.
    public let bgra: Data
    /// width × height floats: for projections the reduced scalar (`background`
    /// where no sample was inside); for composite rendering the accumulated
    /// opacity of each ray, which says how much of the picture the transfer
    /// function produced.
    public let scalar: Data
    public let milliseconds: Double
}

public final class VolumeMetalRenderer {
    static let shader = #"""
    #include <metal_stdlib>
    using namespace metal;
    struct Params {
        float4x4 worldToVoxel;
        float4x4 voxelToWorld;
        float4 eye;          // xyz, w: a stereo eye's shear
        float4 forward;      // xyz, w: the focal distance the shear pivots on
        float4 right;        // xyz, w: half width at unit distance / parallel half width
        float4 up;           // xyz, w: half height at unit distance / parallel half height
        float4 clip;         // near, far, parallel(1/0), sampleStep
        float4 window;       // level, width, mode, shadingEnabled
        float4 shading;      // ambient, diffuse, specular (each with the lights folded in), specularPower
        float4 shadow;       // strength, samples, step (mm), unused
        float4 cropMin;      // xyz, w: crop enabled
        float4 cropMax;      // xyz, w: how many mask layers
        float4 windowCenter; // xy: VTK's window centre in half widths and heights; z: write the picture
        float4 background;   // rgb, w: scalar written where a projection finds no sample
        uint4 size;          // width, height, maxSteps, anchored projection
        uint4 viewport;      // full size and top-left origin of the output region
        float4 planes[32];   // crop planes in voxel index space, a·v + d ≥ 0 kept
        uint4 clipping;      // x: how many planes, y: geometry depth is present, z: the transfer function's last entry, w: RGB volume
    };
    // The mask layers: where the world lies in each one's voxel indices, and
    // its rows of the palette texture (x: the first, y: how many).
    struct MaskParams {
        float4x4 worldToLabel[4];
        uint4 rows[4];
    };
    static bool intersectBox(float3 origin, float3 direction, float3 lo, float3 hi, thread float &tNear, thread float &tFar) {
        // A direction component of zero would make (face - origin) * inf a NaN
        // on the face itself; treat that axis as a containment test instead.
        tNear = -INFINITY; tFar = INFINITY;
        for (int axis = 0; axis < 3; ++axis) {
            if (fabs(direction[axis]) < 1e-12) {
                if (origin[axis] < lo[axis] || origin[axis] > hi[axis]) return false;
                continue;
            }
            float t0 = (lo[axis] - origin[axis]) / direction[axis], t1 = (hi[axis] - origin[axis]) / direction[axis];
            tNear = max(tNear, min(t0, t1)); tFar = min(tFar, max(t0, t1));
        }
        return tFar >= tNear;
    }
    static float sampleVolume(texture3d<float, access::sample> volume, float3 v, thread bool &inside, bool hardware) {
        // A ray direction normalised in float can overshoot a face by a few
        // 1e-7; a sample within 1e-4 voxel of the box still counts.
        float3 dims = float3(volume.get_width(), volume.get_height(), volume.get_depth());
        inside = all(v >= -0.5 - 1.0e-4) && all(v <= dims - 0.5 + 1.0e-4);
        if (!inside) return 0.0;
        #if VOLUME_HARDWARE_FILTERING
        constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        if (hardware) return volume.sample(linearSampler, (v + 0.5) / dims).r;
        #endif
        float3 base = floor(v); float3 w = v - base;
        int3 i0 = clamp(int3(base), int3(0), int3(dims) - 1);
        int3 i1 = clamp(int3(base) + 1, int3(0), int3(dims) - 1);
        float c000 = volume.read(uint3(i0.x, i0.y, i0.z)).r, c100 = volume.read(uint3(i1.x, i0.y, i0.z)).r;
        float c010 = volume.read(uint3(i0.x, i1.y, i0.z)).r, c110 = volume.read(uint3(i1.x, i1.y, i0.z)).r;
        float c001 = volume.read(uint3(i0.x, i0.y, i1.z)).r, c101 = volume.read(uint3(i1.x, i0.y, i1.z)).r;
        float c011 = volume.read(uint3(i0.x, i1.y, i1.z)).r, c111 = volume.read(uint3(i1.x, i1.y, i1.z)).r;
        float x00 = mix(c000, c100, w.x), x10 = mix(c010, c110, w.x), x01 = mix(c001, c101, w.x), x11 = mix(c011, c111, w.x);
        return mix(mix(x00, x10, w.y), mix(x01, x11, w.y), w.z);
    }
    // An RGB volume's red, green and blue components, 0...255: the
    // texture holds the host's ARGB bytes, alpha first.
    static float3 sampleColour(texture3d<float, access::sample> volume, float3 v, thread bool &inside, bool hardware) {
        float3 dims = float3(volume.get_width(), volume.get_height(), volume.get_depth());
        inside = all(v >= -0.5 - 1.0e-4) && all(v <= dims - 0.5 + 1.0e-4);
        if (!inside) return float3(0.0);
        #if VOLUME_HARDWARE_FILTERING
        constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        if (hardware) return volume.sample(linearSampler, (v + 0.5) / dims).gba * 255.0;
        #endif
        float3 base = floor(v); float3 w = v - base;
        int3 i0 = clamp(int3(base), int3(0), int3(dims) - 1);
        int3 i1 = clamp(int3(base) + 1, int3(0), int3(dims) - 1);
        float4 c000 = volume.read(uint3(i0.x, i0.y, i0.z)), c100 = volume.read(uint3(i1.x, i0.y, i0.z));
        float4 c010 = volume.read(uint3(i0.x, i1.y, i0.z)), c110 = volume.read(uint3(i1.x, i1.y, i0.z));
        float4 c001 = volume.read(uint3(i0.x, i0.y, i1.z)), c101 = volume.read(uint3(i1.x, i0.y, i1.z));
        float4 c011 = volume.read(uint3(i0.x, i1.y, i1.z)), c111 = volume.read(uint3(i1.x, i1.y, i1.z));
        float4 x00 = mix(c000, c100, w.x), x10 = mix(c010, c110, w.x), x01 = mix(c001, c101, w.x), x11 = mix(c011, c111, w.x);
        return mix(mix(x00, x10, w.y), mix(x01, x11, w.y), w.z).gba * 255.0;
    }
    // The gradient VTK's ray caster shades with,
    // vtkFixedPointVolumeRayCastMapper's ComputeGradients: central differences
    // that stay inside the voxel centres, so one-sided at a face of the volume
    // rather than against a zero outside it. VTK also looks two and three
    // voxels out where one finds no change; searching here doubled the shaded
    // render in uniform regions, so the ray carries its last normal instead
    // (see volumeRender). In voxel index units; only its direction, or its
    // absence, matters.
    static float3 scalarGradient(texture3d<float, access::sample> volume, float3 v, float3 dims) {
        float3 hi = dims - 1.0;
        bool inside;
        return float3(sampleVolume(volume, clamp(v + float3(1, 0, 0), float3(0.0), hi), inside, true) - sampleVolume(volume, clamp(v - float3(1, 0, 0), float3(0.0), hi), inside, true),
                      sampleVolume(volume, clamp(v + float3(0, 1, 0), float3(0.0), hi), inside, true) - sampleVolume(volume, clamp(v - float3(0, 1, 0), float3(0.0), hi), inside, true),
                      sampleVolume(volume, clamp(v + float3(0, 0, 1), float3(0.0), hi), inside, true) - sampleVolume(volume, clamp(v - float3(0, 0, 1), float3(0.0), hi), inside, true));
    }
    // The same for each component of an RGB volume, which VTK keeps apart;
    // these carry no normal into a uniform region.
    static void colourGradients(texture3d<float, access::sample> volume, float3 v, float3 dims, thread float3 *gradients) {
        float3 hi = dims - 1.0;
        bool inside;
        float3 gx = sampleColour(volume, clamp(v + float3(1, 0, 0), float3(0.0), hi), inside, true) - sampleColour(volume, clamp(v - float3(1, 0, 0), float3(0.0), hi), inside, true);
        float3 gy = sampleColour(volume, clamp(v + float3(0, 1, 0), float3(0.0), hi), inside, true) - sampleColour(volume, clamp(v - float3(0, 1, 0), float3(0.0), hi), inside, true);
        float3 gz = sampleColour(volume, clamp(v + float3(0, 0, 1), float3(0.0), hi), inside, true) - sampleColour(volume, clamp(v - float3(0, 0, 1), float3(0.0), hi), inside, true);
        for (uint c = 0; c < 3; ++c) gradients[c] = float3(gx[c], gy[c], gz[c]);
    }
    // VTK's shading tables (vtkEncodedGradientShader::BuildShadingTable) for
    // the headlight: the light and the view along the camera's
    // direction, not each ray's; two-sided lighting turns a normal that faces
    // away towards the viewer; `k.x` is the ambient with the light's ambient
    // colour folded in, none for VTK's headlight; without a normal, no
    // diffuse and no specular; specular only where the light reaches.
    static float3 shade(float3 colour, float3 gradient, float3 view, float4 k) {
        float magnitude = length(gradient);
        if (!(magnitude > 1e-6)) return colour * k.x;
        float3 normal = -gradient / magnitude;
        if (dot(normal, view) > 0.0) normal = -normal;
        float3 light = -view;
        float lambert = max(dot(normal, light), 0.0);
        float halfway = dot(normal, normalize(light - view));
        float spec = lambert > 0.0 && halfway > 0.001 ? pow(halfway, k.w) : 0.0;
        return colour * (k.x + k.y * lambert) + k.z * spec;
    }
    #if VOLUME_MASKS
    static float maskHolds(texture3d<ushort, access::read> labels, int3 index, int3 dims, uint label) {
        if (any(index < 0) || any(index >= dims)) return 0.0;
        return uint(labels.read(uint3(index)).r) == label ? 1.0 : 0.0;
    }
    // How much of `label` the eight voxels around `v` hold, weighted as a
    // trilinear sample weighs them: 1 well inside its region, 0.5 on its
    // surface, which so runs smoothly between the voxels.
    static float maskOccupancy(texture3d<ushort, access::read> labels, float3 v, int3 dims, uint label) {
        float3 base = floor(v); float3 w = v - base;
        int3 i0 = int3(base), i1 = i0 + 1;
        float x00 = mix(maskHolds(labels, int3(i0.x, i0.y, i0.z), dims, label), maskHolds(labels, int3(i1.x, i0.y, i0.z), dims, label), w.x);
        float x10 = mix(maskHolds(labels, int3(i0.x, i1.y, i0.z), dims, label), maskHolds(labels, int3(i1.x, i1.y, i0.z), dims, label), w.x);
        float x01 = mix(maskHolds(labels, int3(i0.x, i0.y, i1.z), dims, label), maskHolds(labels, int3(i1.x, i0.y, i1.z), dims, label), w.x);
        float x11 = mix(maskHolds(labels, int3(i0.x, i1.y, i1.z), dims, label), maskHolds(labels, int3(i1.x, i1.y, i1.z), dims, label), w.x);
        return mix(mix(x00, x10, w.y), mix(x01, x11, w.y), w.z);
    }
    // The occupancy's central differences a voxel apart, in voxel index
    // units: across the label's surface, and none well inside it.
    static float3 maskGradient(texture3d<ushort, access::read> labels, float3 v, int3 dims, uint label) {
        return float3(maskOccupancy(labels, v + float3(1, 0, 0), dims, label) - maskOccupancy(labels, v - float3(1, 0, 0), dims, label),
                      maskOccupancy(labels, v + float3(0, 1, 0), dims, label) - maskOccupancy(labels, v - float3(0, 1, 0), dims, label),
                      maskOccupancy(labels, v + float3(0, 0, 1), dims, label) - maskOccupancy(labels, v - float3(0, 0, 1), dims, label));
    }
    // How far along a ray from `v`, in the ray's own units, a layer has no
    // label: to where the ray leaves the brick of eight voxels a side it is
    // in, when that brick holds none (volumeMaskBricks); to where it enters
    // the labels, from outside them; no distance from a brick that holds one.
    static float maskLeap(texture3d<ushort, access::read> bricks, float3 v, float3 direction, float3 dims) {
        if (any(v < -0.5) || any(v > dims - 0.5)) {
            float entry, exit;
            if (!intersectBox(v, direction, float3(-0.5), dims - 0.5, entry, exit) || exit < 0.0) return INFINITY;
            return max(entry, 0.0);
        }
        int3 grid = int3(bricks.get_width(), bricks.get_height(), bricks.get_depth());
        int3 brick = clamp(int3(floor(v / 8.0)), int3(0), grid - 1);
        if (bricks.read(uint3(brick)).r != 0) return 0.0;
        float leap = INFINITY;
        for (int axis = 0; axis < 3; ++axis) {
            if (fabs(direction[axis]) < 1e-12) continue;
            float face = float((brick[axis] + (direction[axis] > 0 ? 1 : 0)) * 8);
            leap = min(leap, max(0.0, (face - v[axis]) / direction[axis]));
        }
        return leap;
    }
    // Whether each brick of eight voxels a side holds a label, with the
    // voxel around it: the nearest voxel of a point of the brick is one of them.
    kernel void volumeMaskBricks(texture3d<ushort, access::read> labels [[texture(0)]],
                                 texture3d<ushort, access::write> bricks [[texture(1)]],
                                 uint3 brick [[thread_position_in_grid]]) {
        if (brick.x >= bricks.get_width() || brick.y >= bricks.get_height() || brick.z >= bricks.get_depth()) return;
        int3 dims = int3(labels.get_width(), labels.get_height(), labels.get_depth());
        int3 lo = max(int3(brick) * 8 - 1, int3(0)), hi = min(int3(brick) * 8 + 8, dims - 1);
        ushort found = 0;
        for (int z = lo.z; z <= hi.z && found == 0; ++z)
            for (int y = lo.y; y <= hi.y && found == 0; ++y)
                for (int x = lo.x; x <= hi.x; ++x)
                    if (labels.read(uint3(x, y, z)).r != 0) { found = 1; break; }
        bricks.write(ushort4(found), brick);
    }
    #endif
    kernel void volumeBrickRanges(texture3d<float, access::read> volume [[texture(0)]],
                                  device float2 *ranges [[buffer(0)]], uint3 brick [[threadgroup_position_in_grid]],
                                  uint lane [[thread_index_in_threadgroup]]) {
        threadgroup float2 partial[128];
        int3 dims = int3(volume.get_width(), volume.get_height(), volume.get_depth());
        float2 range = float2(INFINITY, -INFINITY);
        // One-voxel halo bounds every trilinear sample within the 8-voxel brick.
        for (uint n = lane; n < 1000; n += 128) {
            int3 offset = int3(n % 10, (n / 10) % 10, n / 100) - 1;
            int3 index = clamp(int3(brick) * 8 + offset, int3(0), dims - 1);
            float value = volume.read(uint3(index)).r;
            range = float2(min(range.x, value), max(range.y, value));
        }
        partial[lane] = range;
        threadgroup_barrier(mem_flags::mem_threadgroup);
        for (uint stride = 64; stride > 0; stride >>= 1) {
            if (lane < stride) partial[lane] = float2(min(partial[lane].x, partial[lane + stride].x), max(partial[lane].y, partial[lane + stride].y));
            threadgroup_barrier(mem_flags::mem_threadgroup);
        }
        uint3 grid = (uint3(dims) + 7) / 8;
        if (lane == 0) ranges[(brick.z * grid.y + brick.y) * grid.x + brick.x] = partial[0];
    }
    #if VOLUME_CINEMATIC
    // One independent stream for each pixel and sample. Keep the upper
    // bits, so the threshold is always strictly below one.
    static float uniformSample(thread uint &state) {
        state = state * 747796405u + 2891336453u;
        uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
        return float(((word >> 22u) ^ word) >> 8u) * (1.0 / 16777216.0);
    }

    #endif
    #if VOLUME_CINEMATIC || VOLUME_SHADOWS
    // The transfer function gives opacity per millimetre along the light ray.
    static float transmission(texture3d<float, access::sample> volume, constant Params &p,
                              device const float *opacity, float3 v, float3 dims, float3 light,
                              float step, uint count
                              #if VOLUME_MASKS
                              , texture3d<ushort, access::read> kept
                              #endif
                              ) {
        float3 delta = (p.worldToVoxel * float4(light, 0.0)).xyz;
        float visibility = 1.0;
        float3 lo = p.cropMin.w != 0.0 ? p.cropMin.xyz : float3(-0.5);
        float3 hi = p.cropMin.w != 0.0 ? p.cropMax.xyz : dims - 0.5;
        for (uint i = 1; i <= count; ++i) {
            float3 q = v + delta * (float(i) * step);
            if (any(q < lo) || any(q > hi)) break;
            #if VOLUME_SHADOWS
            float depth = dot((p.voxelToWorld * float4(q, 1.0)).xyz - p.eye.xyz, p.forward.xyz);
            if (depth < p.clip.x || depth > p.clip.y) break;
            #endif
            bool clipped = false;
            for (uint j = 0; j < p.clipping.x; ++j)
                if (dot(p.planes[j], float4(q, 1.0)) < 0.0) { clipped = true; break; }
            if (clipped) break;
            #if VOLUME_MASKS
            if (p.shadow.w > 0.0 && !kept.read(uint3(clamp(q + 0.5, float3(0.0), dims - 1.0))).r) continue;
            #endif
            bool inside;
            float value = sampleVolume(volume, q, inside, true);
            if (!inside) break;
            float w = clamp((value - p.window.x) / p.window.y + 0.5, 0.0, 1.0);
            float a = opacity[uint(w * float(p.clipping.z) + 0.5)];
            if (a > 0.0) visibility *= pow(1.0 - a, step);
            if (visibility < 0.005) break;
        }
        return visibility;
    }
    #endif
    #if VOLUME_CINEMATIC
    // One scattering event, lit by the environment and an extended source
    // above and to the left of the camera.
    static float illumination(texture3d<float, access::sample> volume, constant Params &p,
                              device const float *opacity, float3 v, float3 dims, thread uint &state
                              #if VOLUME_MASKS
                              , texture3d<ushort, access::read> kept
                              #endif
                              ) {
        float angle = 6.2831853 * uniformSample(state);
        float radius = 0.32 * sqrt(uniformSample(state));
        float3 light = normalize(-p.forward.xyz + (-0.65 + radius * cos(angle)) * p.right.xyz
                                 + (0.85 + radius * sin(angle)) * p.up.xyz);
        float3 gradient = (float4(scalarGradient(volume, v, dims), 0.0) * p.worldToVoxel).xyz;
        float diffuse = length(gradient) > 1e-5 ? max(0.0, dot(-normalize(gradient), light)) : 0.0;
        float visibility = transmission(volume, p, opacity, v, dims, light, p.clip.w, p.size.z
                                       #if VOLUME_MASKS
                                       , kept
                                       #endif
                                       );
        // Isotropic scattering with a diffuse component at boundaries.
        return 0.18 + visibility * (0.25 + 0.85 * diffuse);
    }
    #endif
    kernel void volumeRender(texture3d<float, access::sample> volume [[texture(0)]],
                             texture2d<float, access::read> clut [[texture(1)]],
                             texture2d<float, access::write> picture [[texture(2)]],
                             device const float *opacity [[buffer(0)]],
                             device uchar4 *output [[buffer(1)]],
                             device float *scalarOutput [[buffer(2)]],
                             constant Params &p [[buffer(3)]],
                             device const float2 *brickRanges [[buffer(4)]],
                             constant uint *opacityPrefix [[buffer(5)]],
                             device const float *geometryDepth [[buffer(6)]],
                             #if VOLUME_MASKS
                             array<texture3d<ushort, access::read>, 4> maskLabels [[texture(3)]],
                             array<texture3d<ushort, access::read>, 4> maskBricks [[texture(7)]],
                             texture2d<float, access::read> maskPalette [[texture(11)]],
                             texture3d<ushort, access::read> kept [[texture(12)]],
                             texture2d<uint, access::write> hits [[texture(13)]],
                             constant MaskParams &masks [[buffer(7)]],
                             #endif
                             uint2 gid [[thread_position_in_grid]]) {
        if (gid.x >= p.size.x || gid.y >= p.size.y) return;
        float2 pixel = float2(gid) + float2(p.viewport.zw) + 0.5;
        float2 ndc = float2(pixel.x / float(p.viewport.x) * 2.0 - 1.0, -(pixel.y / float(p.viewport.y) * 2.0 - 1.0)) + p.windowCenter.xy;
        float3 origin, direction;
        // A stereo eye: VTK shears the view by tan(±eye angle / 2) about
        // the focal plane, x' = x − shear · (distance − depth). The eye moves
        // sideways by shear · distance and the rays lean back towards the focal plane.
        float shear = p.eye.w, shift = p.eye.w * p.forward.w;
        if (p.clip.z != 0.0) {
            origin = p.eye.xyz + (ndc.x * p.right.w + shift) * p.right.xyz + ndc.y * p.up.w * p.up.xyz;
            direction = normalize(p.forward.xyz - shear * p.right.xyz);
        } else {
            origin = p.eye.xyz + shift * p.right.xyz;
            direction = normalize(p.forward.xyz + (ndc.x * p.right.w - shear) * p.right.xyz + ndc.y * p.up.w * p.up.xyz);
        }
        // Box in voxel index space: [-0.5, dim - 0.5], intersected in that space.
        float3 dims = float3(volume.get_width(), volume.get_height(), volume.get_depth());
        float3 vo = (p.worldToVoxel * float4(origin, 1.0)).xyz;
        float3 vd = (p.worldToVoxel * float4(direction, 0.0)).xyz;
        float tEntry, tExit;
        uint mode = uint(p.window.z);
        // VTK's fixed-point ray caster, when asked for a projection: the box of
        // voxel centres, and samples anchored on the near plane.
        bool anchored = p.size.w != 0 && mode != 0;
        bool hit = intersectBox(vo, vd, anchored ? float3(0.0) : float3(-0.5), anchored ? dims - 1.0 : dims - 0.5,
                                tEntry, tExit);
        if (hit && p.cropMin.w != 0.0) {
            // The crop box is axis-aligned in voxel index space, as the host's
            // cropping widget is; it need not be axis-aligned in the world.
            float cEntry, cExit;
            hit = intersectBox(vo, vd, p.cropMin.xyz, p.cropMax.xyz, cEntry, cExit);
            tEntry = max(tEntry, cEntry); tExit = min(tExit, cExit);
            hit = hit && tExit >= tEntry;
        }
        // The crop's planes, as VTK's ray caster applies them: the ray's
        // segment starts where it enters a plane's kept side and ends where it
        // leaves it, and is empty when it lies wholly outside a plane.
        for (uint i = 0; hit && i < p.clipping.x; ++i) {
            float4 plane = p.planes[i];
            float facing = dot(plane.xyz, vd), offset = dot(plane.xyz, vo) + plane.w;
            if (facing == 0.0) { hit = offset >= 0.0; continue; }
            float t = -offset / facing;
            if (facing > 0.0) tEntry = max(tEntry, t); else tExit = min(tExit, t);
            hit = tExit >= tEntry;
        }
        // Clipping range: distances along the viewing direction from the eye.
        float along = dot(direction, p.forward.xyz);
        float eyeOffset = dot(origin - p.eye.xyz, p.forward.xyz);
        float tNear = (p.clip.x - eyeOffset) / along, tFar = (p.clip.y - eyeOffset) / along;
        float tStart = max(max(tEntry, tNear), 0.0), tEnd = min(tExit, tFar);
        // VTK has already drawn opaque ROI/SEG surfaces. Only the volume in
        // front of that surface belongs over its colour; stop at its depth.
        if (p.clipping.y != 0)
            tEnd = min(tEnd, (geometryDepth[gid.y * p.size.x + gid.x] - eyeOffset) / along);
        if (anchored) tStart = tNear + (floor((max(tEntry, tNear) - tNear) / p.clip.w) + 1.0) * p.clip.w;
        float4 acc = float4(0.0);
        // The last normal the ray found and where. VTK's normals reach
        // up to three voxels into a uniform region, where a one-voxel
        // difference finds none, and its shading, interpolated from the
        // voxels, fades out behind them; the ray keeps the surface's normal
        // over that depth instead of searching, which doubled the shaded
        // render of a volume with large uniform regions.
        float3 carried = float3(0.0); float carriedAt = -INFINITY;
        float voxelsPerMillimetre = length(vd);
        float reduced = 0.0; uint counted = 0;
        float minimum = p.window.x - p.window.y * 0.5;
        // The transfer function's last entry: 255, or more for a 16-bit CLUT.
        float lastEntry = float(p.clipping.z);
        // An RGB volume: three components, each with its colour table.
        bool colour = p.clipping.w != 0;
        float3 reduced3 = float3(0.0);
        #if VOLUME_MASKS
        // The mask layers, and the label of each the ray is inside.
        uint maskCount = mode == 0 ? uint(p.cropMax.w) : 0u;
        uint within[4] = {0u, 0u, 0u, 0u};
        uint firstHit = 0;
        #endif
        if (hit && tEnd >= tStart) {
            // The last sample is included when it lies on the exit within a
            // ten-thousandth of a step, so float rounding of the exit distance
            // does not drop a boundary sample the oracle keeps.
            float step = p.clip.w;
            #if VOLUME_CINEMATIC
            bool cinematic = p.windowCenter.w > 0.0;
            uint state = gid.y * p.size.x + gid.x + uint(p.windowCenter.w) * 0x9e3779b9u;
            float threshold = uniformSample(state);
            float transmittance = 1.0;
            if (cinematic) tStart = min(tEnd, tStart + step * uniformSample(state));
            #endif
            float slack = step * 1.0e-4;
            uint steps = min(uint((tEnd - tStart + slack) / step) + 1u, p.size.z);
            for (uint s = 0; s < steps; ++s) {
                float t = tStart + float(s) * step;
                if (t > tEnd + slack) break;
                float3 world = origin + direction * t;
                float3 v = (p.worldToVoxel * float4(world, 1.0)).xyz;
                // VTK stores a position as round(v * 32767) and reads it back
                // with a 15-bit shift: its samples sit at v * 32767 / 32768.
                if (anchored) v *= 32767.0 / 32768.0;
                #if VOLUME_MASKS
                if (p.shadow.w > 0.0 && !kept.read(uint3(clamp(v + 0.5, float3(0.0), dims - 1.0))).r) {
                    for (uint m = 0; m < maskCount; ++m) within[m] = 0;
                    continue;
                }
                if (maskCount != 0) {
                    for (uint m = 0; m < maskCount; ++m) {
                        float3 lv = (masks.worldToLabel[m] * float4(world, 1.0)).xyz;
                        int3 ldims = int3(maskLabels[m].get_width(), maskLabels[m].get_height(), maskLabels[m].get_depth());
                        int3 nearest = int3(floor(lv + 0.5));
                        uint label = all(nearest >= 0) && all(nearest < ldims) ? uint(maskLabels[m].read(uint3(nearest)).r) : 0u;
                        if (label == within[m]) continue;
                        float4 tint = float4(0.0);
                        if (label != 0 && (label >> 8) < masks.rows[m].y)
                            tint = maskPalette.read(uint2(label & 255u, masks.rows[m].x + (label >> 8)));
                        // The background, a value without a colour and a
                        // transparent label end the region the ray was in.
                        if (tint.a <= 0.0) { within[m] = 0; continue; }
                        // Not inside the label yet: its surface is further on.
                        if (maskOccupancy(maskLabels[m], lv, ldims, label) < 0.5) continue;
                        within[m] = label;
                        // Match the displayed surface, including clipping, opacity,
                        // nearer labels and the depth of opaque scene geometry.
                        if (!firstHit && acc.a < 0.99) firstHit = (m << 16) | label;
                        // The surface's normal in the world, as the image's
                        // gradient is taken there. A ray that starts inside
                        // a label, at a crop's face, finds none: the face
                        // takes the label's colour as it is.
                        float3 across = (float4(maskGradient(maskLabels[m], lv, ldims, label), 0.0) * masks.worldToLabel[m]).xyz;
                        float3 lit = length(across) > 1.0e-4 ? shade(tint.rgb, across, p.forward.xyz, float4(0.25, 0.75, 0.2, 20.0)) : tint.rgb;
                        acc.rgb += (1.0 - acc.a) * tint.a * lit;
                        acc.a += (1.0 - acc.a) * tint.a;
                    }
                    if (acc.a >= 0.99) break;
                }
                #endif
                #if VOLUME_EMPTY_SPACE_SKIP
                if (!colour && (mode == 0 || ((mode == 1 || mode == 2) && counted > 0))) {
                    uint3 grid = (uint3(dims) + 7) / 8;
                    int3 brick = clamp(int3(floor(v / 8.0)), int3(0), int3(grid) - 1);
                    float2 values = brickRanges[(brick.z * grid.y + brick.y) * grid.x + brick.x];
                    bool unchanged;
                    if (mode == 0) {
                        uint lo = uint(clamp((values.x - minimum) / p.window.y, 0.0, 1.0) * lastEntry + 0.5);
                        uint hi = uint(clamp((values.y - minimum) / p.window.y, 0.0, 1.0) * lastEntry + 0.5);
                        unchanged = opacityPrefix[hi + 1] == opacityPrefix[lo];
                    } else {
                        // A brick that cannot raise the maximum, or lower the
                        // minimum, changes nothing: VTK's MIP leaps such cells
                        // too. The mean counts every sample.
                        unchanged = mode == 1 ? values.y <= reduced : values.x >= reduced;
                    }
                    if (unchanged) {
                        // Keep the original ray's sampling phase and stop before the boundary.
                        float exitDistance = INFINITY;
                        for (int axis = 0; axis < 3; ++axis) {
                            if (fabs(vd[axis]) < 1e-12) continue;
                            float face = float((brick[axis] + (vd[axis] > 0 ? 1 : 0)) * 8);
                            exitDistance = min(exitDistance, max(0.0, (face - v[axis]) / vd[axis]));
                        }
                        #if VOLUME_MASKS
                        // Labels lie where the image shows nothing too: the
                        // ray leaps only as far as no layer has one.
                        for (uint m = 0; m < maskCount; ++m) {
                            float3 ldims = float3(maskLabels[m].get_width(), maskLabels[m].get_height(), maskLabels[m].get_depth());
                            exitDistance = min(exitDistance, maskLeap(maskBricks[m], (masks.worldToLabel[m] * float4(world, 1.0)).xyz,
                                                                      (masks.worldToLabel[m] * float4(direction, 0.0)).xyz, ldims));
                        }
                        #endif
                        uint advance = uint(min(float(steps - s), max(1.0, floor(exitDistance / step))));
                        s += advance - 1;
                        continue;
                    }
                }
                #endif
                if (colour) {
                    // VTK's independent components: each component
                    // looks up its opacity and its colour, shaded by its own
                    // gradient; a sample's colour is the sum of each colour
                    // times its opacity, its opacity the sum of the squared
                    // opacities over their sum
                    // (VTKKWRCHelper_LookupAndCombineIndependentColorsUS).
                    bool insideColour;
                    float3 comps = sampleColour(volume, v, insideColour, mode == 0 || anchored);
                    if (!insideColour) continue;
                    if (mode != 0) {
                        if (counted == 0) reduced3 = comps;
                        else if (mode == 1) reduced3 = max(reduced3, comps);
                        else if (mode == 2) reduced3 = min(reduced3, comps);
                        else reduced3 += comps;
                        counted += 1;
                        continue;
                    }
                    uint entries = uint(lastEntry) + 1;
                    float3 gradients[3];
                    if (p.window.w != 0.0) {
                        colourGradients(volume, v, dims, gradients);
                        for (uint c = 0; c < 3; ++c) gradients[c] = (float4(gradients[c], 0.0) * p.worldToVoxel).xyz;
                    }
                    float3 premultiplied = float3(0.0);
                    float total = 0.0, squares = 0.0;
                    for (uint c = 0; c < 3; ++c) {
                        uint index = uint(clamp(comps[c], 0.0, lastEntry) + 0.5);
                        float a = opacity[index];
                        if (a <= 0.0) continue;
                        a = 1.0 - pow(1.0 - a, step);
                        float3 tint = clut.read(uint2(c * entries + index, 0)).rgb;
                        if (p.window.w != 0.0) tint = shade(tint, gradients[c], p.forward.xyz, p.shading);
                        premultiplied += tint * a;
                        total += a; squares += a * a;
                    }
                    if (total <= 0.0) continue;
                    float combined = squares / total;
                    acc.rgb += (1.0 - acc.a) * premultiplied;
                    acc.a += (1.0 - acc.a) * combined;
                    if (acc.a >= 0.99) break;
                    continue;
                }
                bool inside;
                // Quantitative projections retain explicit float interpolation;
                // a projection sampled as VTK's ray caster takes the hardware
                // filter, whose fixed-point weights stand where VTK's 15-bit
                // ones do.
                float scalar = sampleVolume(volume, v, inside, mode == 0 || anchored);
                if (!inside) continue;
                if (mode == 0) {
                    float w = clamp((scalar - minimum) / p.window.y, 0.0, 1.0);
                    uint index = uint(w * lastEntry + 0.5);
                    float alpha = opacity[index];
                    if (alpha <= 0.0) continue;
                    alpha = 1.0 - pow(1.0 - alpha, step);
                    float3 colour = clut.read(uint2(index, 0)).rgb;
                    #if VOLUME_CINEMATIC
                    if (cinematic) {
                        // Sample the first event from the accumulated opacity.
                        // A ray with no event keeps the background.
                        transmittance *= 1.0 - alpha;
                        if (1.0 - transmittance <= threshold) continue;
                        float light = illumination(volume, p, opacity, v, dims, state
                                                   #if VOLUME_MASKS
                                                   , kept
                                                   #endif
                                                   );
                        acc = float4(acc.rgb + (1.0 - acc.a) * colour * light, 1.0);
                        break;
                    }
                    #endif
                    if (p.window.w != 0.0) {
                        // Gradient in world space: covector transformed by the inverse transpose.
                        float3 gradient = (float4(scalarGradient(volume, v, dims), 0.0) * p.worldToVoxel).xyz;
                        float magnitude = length(gradient), fade = 1.0;
                        if (magnitude > 1e-6) { carried = gradient / magnitude; carriedAt = t; }
                        else {
                            // Behind a surface, in voxels of depth below it: its
                            // normal whole for one voxel, fading out by the third.
                            float depth = (t - carriedAt) * voxelsPerMillimetre * abs(dot(carried, direction));
                            fade = clamp((3.0 - depth) * 0.5, 0.0, 1.0);
                            gradient = carried;
                        }
                        #if VOLUME_SHADOWS
                        // Use the centre of the extended source for stable
                        // contact shadows. Ambient light remains independent.
                        if (fade > 0.0 && length(gradient) > 1e-6) {
                            float3 light = normalize(-p.forward.xyz - 0.65 * p.right.xyz + 0.85 * p.up.xyz);
                            float visibility = transmission(volume, p, opacity, v, dims, light, p.shadow.z, uint(p.shadow.y));
                            fade *= mix(1.0, visibility, p.shadow.x);
                        }
                        #endif
                        colour = mix(colour * p.shading.x, shade(colour, gradient, p.forward.xyz, p.shading), fade);
                    }
                    acc.rgb += (1.0 - acc.a) * alpha * colour;
                    acc.a += (1.0 - acc.a) * alpha;
                    if (acc.a >= 0.99) break;
                } else {
                    if (counted == 0) reduced = scalar;
                    else if (mode == 1) reduced = max(reduced, scalar);
                    else if (mode == 2) reduced = min(reduced, scalar);
                    else reduced += scalar;
                    counted += 1;
                }
            }
        }
        float3 rgb;
        if (colour && mode != 0) {
            // Each component's projection; the host paints them with VTK's
            // own tables.
            uint pixel = gid.y * p.size.x + gid.x;
            float3 value = counted == 0 ? float3(p.background.w) : (mode == 3 ? reduced3 / float(counted) : reduced3);
            scalarOutput[3 * pixel] = value.x; scalarOutput[3 * pixel + 1] = value.y; scalarOutput[3 * pixel + 2] = value.z;
            output[pixel] = uchar4(0, 0, 0, 255);
            return;
        }
        if (mode == 0) {
            rgb = acc.rgb + (1.0 - acc.a) * p.background.xyz;
            scalarOutput[gid.y * p.size.x + gid.x] = acc.a;
        } else if (counted > 0) {
            float value = (mode == 3) ? reduced / float(counted) : reduced;
            scalarOutput[gid.y * p.size.x + gid.x] = value;
            float w = clamp((value - minimum) / p.window.y, 0.0, 1.0);
            rgb = clut.read(uint2(uint(w * lastEntry + 0.5), 0)).rgb;
        } else {
            scalarOutput[gid.y * p.size.x + gid.x] = p.background.w;
            rgb = p.background.xyz;
        }
        rgb = clamp(rgb, 0.0, 1.0);
        #if VOLUME_MASKS
        // Picking uses the deterministic preview. A stochastic sample might
        // see through an opaque surface or lose a thin, translucent label.
        if (p.windowCenter.w == 0.0 && maskCount > 0) hits.write(uint4(firstHit), gid);
        #endif
        if (p.windowCenter.z != 0.0) {
            // The two buffers below as the host converts them
            // (RayCastPicture.composite), in the format and row order the
            // presenter samples. NaN is tested on its bits: fast math may
            // fold isnan away.
            uint3 words = (uint3(rgb * 255.0 + 0.5) * 32767u + 127u) / 255u;
            bool undefined = (as_type<uint>(acc.a) & 0x7fffffffu) > 0x7f800000u;
            uint alpha = uint((undefined ? 0.0 : clamp(acc.a, 0.0, 1.0)) * 32767.0 + 0.5);
            picture.write(float4(float3(words), float(alpha)) / 65535.0, uint2(gid.x, p.size.y - 1 - gid.y));
        }
        output[gid.y * p.size.x + gid.x] = uchar4(uchar(rgb.b * 255.0 + 0.5), uchar(rgb.g * 255.0 + 0.5), uchar(rgb.r * 255.0 + 0.5), 255);
    }
    """#

    public let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLComputePipelineState
    private let brickPipeline: MTLComputePipelineState
    /// The kernels of a render that draws mask layers, compiled when the first one does: a render without
    /// layers runs the kernel that knows none, and binds nothing for them.
    private var maskPipelines: (render: MTLComputePipelineState, bricks: MTLComputePipelineState)?
    private let macros: [String: Bool]
    /// The regular pipeline stays independent of the stochastic shader.
    var cinematicSample: UInt32 = 0
    private var cinematicPipeline: MTLComputePipelineState?
    private var maskedCinematicPipeline: MTLComputePipelineState?
    private var shadowPipeline: MTLComputePipelineState?

    private func shadowKernel() throws -> MTLComputePipelineState {
        if let shadowPipeline { return shadowPipeline }
        var options = macros
        options["VOLUME_SHADOWS"] = true
        let (pipelines, _) = try MetalComputePipelineCache.pipelines(
            device: device, configuration: MetalComputePipelineCache.Configuration(
                source: Self.shader, macros: options, functions: ["volumeRender"]))
        let made = pipelines["volumeRender"]!
        shadowPipeline = made
        return made
    }

    private func scatteringKernel(masked: Bool) throws -> MTLComputePipelineState {
        if let kept = masked ? maskedCinematicPipeline : cinematicPipeline { return kept }
        var options = macros
        options["VOLUME_CINEMATIC"] = true
        if masked { options["VOLUME_MASKS"] = true }
        let (pipelines, _) = try MetalComputePipelineCache.pipelines(
            device: device, configuration: MetalComputePipelineCache.Configuration(
                source: Self.shader, macros: options, functions: ["volumeRender"]))
        let made = pipelines["volumeRender"]!
        if masked { maskedCinematicPipeline = made } else { cinematicPipeline = made }
        return made
    }

    /// How uploads and renders reach the GPU; the kernels and their results are the same on either.
    public let backend: MetalComputeBackend
    /// The Metal 4 submitter, held as an object because its class exists only from macOS 26; nil on Metal 3.
    private let submitterObject: AnyObject?
    @available(macOS 26.0, *)
    private var submitter: Metal4ComputeSubmitter? { submitterObject as? Metal4ComputeSubmitter }
    /// The Metal 4 submission slots: made, in flight and idle; nil on Metal 3.
    var submissionSlots: (made: Int, inFlight: Int, idle: Int)? {
        guard #available(macOS 26.0, *) else { return nil }
        return submitter?.slots
    }
    private var brickRanges: MTLBuffer?
    private var texture: MTLTexture?
    /// On Metal 4, a residency set holding the installed volume and its bounds, used by every pass on them.
    private var volumeResidency: MTLResidencySet?
    private var volumeResidentResources: Set<ObjectIdentifier> = []
    private var uploaded: Placement?
    private var outputBuffer: MTLBuffer?, scalarBuffer: MTLBuffer?
    private var geometryDepthBuffer: MTLBuffer?
    /// Per-resource diagnostics for bounded reuse and resize validation, in BGRA/scalar/depth order.
    private(set) var outputAllocations = [0, 0, 0]
    var outputCapacities: [Int] { [outputBuffer?.length ?? 0, scalarBuffer?.length ?? 0, geometryDepthBuffer?.length ?? 0] }
    var outputIdentities: [ObjectIdentifier?] { [outputBuffer, scalarBuffer, geometryDepthBuffer].map { $0.map(ObjectIdentifier.init) } }

    /// Grow independently by 50%, rounded to 64 KiB, bounded by the largest valid viewport and
    /// the device limit. Publish only a successful allocation; shrinking waits for release().
    private func growOutput(_ buffer: inout MTLBuffer?, bytes: Int, maximumBytes: Int) throws -> Bool {
        let capacity = buffer?.length ?? 0
        guard capacity < bytes else { return false }
        let limit = min(device.maxBufferLength, maximumBytes)
        guard bytes <= limit else { throw ResliceFailure.memory("Metal refused a \(VolumeAllocation.describe(byteCount: bytes)) output buffer.") }
        let wanted = max(bytes, capacity + capacity / 2)
        let length = min(limit, ((wanted + 65535) / 65536) * 65536)
        // Spare capacity is optional: memory pressure must not reject an image whose exact size fits.
        let allocated = device.makeBuffer(length: length, options: .storageModeShared)
            ?? (length == bytes ? nil : device.makeBuffer(length: bytes, options: .storageModeShared))
        guard let made = allocated else {
            throw ResliceFailure.memory("Metal refused a \(VolumeAllocation.describe(byteCount: bytes)) output buffer.")
        }
        buffer = made
        return true
    }
    public private(set) var volumeBytes = 0
    /// Whether the uploaded volume is the host's ARGB bytes of an RGB series.
    public private(set) var colourVolume = false
    // The transfer function on the GPU, kept while its colours or opacities stay the same: a frame that
    // moves only the camera, the window or the crop makes nothing. A change makes new objects rather than
    // writing into ones a command buffer may still read. One of each is kept, so switching presets does not
    // grow anything; release() drops them.
    private var colourTable: (colour: Data, texture: MTLTexture)?
    private var opacityTable: (opacity: [Float], values: MTLBuffer, prefix: MTLBuffer)?
    /// CLUT textures and opacity buffers made so far.
    public private(set) var colourTableUploads = 0, opacityTableUploads = 0

    public init(device: MTLDevice, hardwareFiltering: Bool = true, emptySpaceSkipping: Bool = true,
                backend: MetalComputeBackend = .metal3) throws {
        let traceStart = MetalPerformanceTrace.now()
        self.device = device
        guard let queue = device.makeCommandQueue() else { throw ResliceFailure.device("Metal cannot create a command queue.") }
        self.queue = queue
        self.backend = backend
        submitterObject = backend == .metal4 ? try MetalComputeBackend.submitter(for: device) : nil
        // Compiled once per device and option combination, shared with every other VR engine. Hardware
        // filtering enters the key as the device resolves it.
        let options = ["VOLUME_HARDWARE_FILTERING": hardwareFiltering && device.supports32BitFloatFiltering,
                       "VOLUME_EMPTY_SPACE_SKIP": emptySpaceSkipping]
        macros = options
        let (pipelines, compiled) = try MetalComputePipelineCache.pipelines(
            device: device,
            configuration: MetalComputePipelineCache.Configuration(
                source: Self.shader, macros: macros, functions: ["volumeRender", "volumeBrickRanges"]))
        pipeline = pipelines["volumeRender"]!
        brickPipeline = pipelines["volumeBrickRanges"]!
        MetalPerformanceTrace.record("vr.pipeline", startedAt: traceStart, extra: ["cold": compiled])
    }

    public var isReady: Bool { texture != nil }

    /// The size and the place of a volume on the GPU, which holds a copy of its voxels.
    private struct Placement: Equatable {
        let width: Int, height: Int, depth: Int
        let voxelToWorld: simd_float4x4

        init(_ volume: ResliceVolume) {
            (width, height, depth, voxelToWorld) = (volume.width, volume.height, volume.depth, volume.voxelToWorld)
        }
    }

    // MARK: Times of a 4D series

    /// A volume on the GPU with what goes with it.
    private struct HeldVolume {
        /// What it was uploaded from, by which it is found again: held, so that no other object takes its address.
        let source: NSData
        let texture: MTLTexture, brickRanges: MTLBuffer, residency: MTLResidencySet?, residentResources: Set<ObjectIdentifier>
        let placement: Placement, bytes: Int, colour: Bool
    }
    /// The volumes of times that are not shown, for a player that comes back to them.
    private var heldVolumes: [ObjectIdentifier: HeldVolume] = [:]
    var heldBytes: Int { heldVolumes.values.reduce(0) { $0 + $1.bytes } }
    /// Volumes copied to the GPU so far.
    private(set) var volumeUploads = 0

    /// Leaves the volume shown, that of `former`, for that of `source`, which is `width` × `height` × `depth`.
    /// The one left is held if it fits in `limit` bytes with the others and the next one. Those already held are
    /// not let go for it: the player goes around the times, and would find gone each one it comes to. False
    /// when `source`'s is not held as described, and has to be uploaded.
    func changeVolume(from former: NSData?, to source: NSData, volume: (width: Int, height: Int, depth: Int), voxelToWorld: simd_float4x4,
                      colour: Bool, limit: Int) -> Bool {
        let next = heldVolumes.removeValue(forKey: ObjectIdentifier(source))
        if let former, former !== source, let texture, let brickRanges, let uploaded,
           heldBytes + volumeBytes + VolumeAllocation.byteCount(width: volume.width, height: volume.height, slices: volume.depth, bytesPerVoxel: 4) <= limit {
            heldVolumes[ObjectIdentifier(former)] = HeldVolume(source: former, texture: texture, brickRanges: brickRanges, residency: volumeResidency,
                                                              residentResources: volumeResidentResources, placement: uploaded,
                                                              bytes: volumeBytes, colour: colourVolume)
        }
        guard let next, next.colour == colour, next.placement.voxelToWorld == voxelToWorld,
              (next.placement.width, next.placement.height, next.placement.depth) == volume else {
            texture = nil; brickRanges = nil; uploaded = nil; volumeBytes = 0; volumeResidency = nil; volumeResidentResources = []
            return false
        }
        texture = next.texture; brickRanges = next.brickRanges; uploaded = next.placement; volumeBytes = next.bytes
        volumeResidency = next.residency; volumeResidentResources = next.residentResources
        colourVolume = colour
        return true
    }

    /// Lets go of the volumes that are not shown.
    func releaseHeldVolumes() { heldVolumes = [:] }

    /// Same refusal as the MPR engine: named dimensions, no silent reduction.
    public func memoryRequirement(width: Int, height: Int, depth: Int) throws -> Int {
        try MPRMetalReslicer.memoryRequirement(device: device, width: width, height: height, depth: depth)
    }

    /// `colour`: the voxels are an RGB series' ARGB bytes, four to a voxel as
    /// a float is, uploaded as they are.
    public func upload(_ volume: ResliceVolume, colour: Bool = false) throws {
        let traceStart = MetalPerformanceTrace.now()
        let format: MTLPixelFormat = colour ? .rgba8Unorm : .r32Float
        let texture: MTLTexture, bytes: Int
        do {
            (texture, bytes) = try MPRMetalReslicer.makeTexture(device: device, volume: volume, pixelFormat: format)
        } catch {
            // The volume shown goes before those that are not.
            guard !heldVolumes.isEmpty else { throw error }
            releaseHeldVolumes()
            (texture, bytes) = try MPRMetalReslicer.makeTexture(device: device, volume: volume, pixelFormat: format)
        }
        volumeUploads += 1
        colourVolume = colour
        let grid = SIMD3((volume.width + 7) / 8, (volume.height + 7) / 8, (volume.depth + 7) / 8)
        guard let ranges = device.makeBuffer(length: grid.x * grid.y * grid.z * 8, options: .storageModePrivate)
        else { throw ResliceFailure.memory("Metal refused the volume bounds.") }
        if #available(macOS 26.0, *), let submitter {
            // Metal 4: the bounds pass is its own submission, finished before any render reads them. The
            // volume and its bounds go into one residency set that every pass on them uses; residency is not
            // requested at once, which made opening slower than on Metal 3.
            let residency = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
            residency.addAllocation(texture); residency.addAllocation(ranges)
            residency.commit()
            let times: Metal4ComputeSubmitter.Times
            do {
                times = try submitter.dispatch(pipeline: brickPipeline, textures: [texture], buffers: [ranges], uniformsIndex: nil,
                                               parameters: UnsafeRawBufferPointer(start: nil, count: 0),
                                               size: MTLSize(width: grid.x, height: grid.y, depth: grid.z),
                                               threadsPerThreadgroup: MTLSize(width: 128, height: 1, depth: 1), groups: true,
                                               resident: residency, residentResources: [ObjectIdentifier(texture), ObjectIdentifier(ranges)])
            } catch {
                MetalPerformanceTrace.record("vr.upload.metal4", startedAt: traceStart, committedAt: nil, completedAt: nil,
                                             gpuStartTime: 0, gpuEndTime: 0, failed: true, finishedAt: nil)
                throw error
            }
            MetalPerformanceTrace.record("vr.upload.metal4", startedAt: traceStart, committedAt: times.committedAt,
                                         completedAt: times.observedAt, gpuStartTime: times.gpuStartTime,
                                         gpuEndTime: times.gpuEndTime, failed: false, finishedAt: times.observedAt,
                                         extra: ["bytes": bytes])
            brickRanges = ranges
            self.texture = texture; uploaded = Placement(volume); volumeBytes = bytes
            volumeResidency = residency
            volumeResidentResources = [ObjectIdentifier(texture), ObjectIdentifier(ranges)]
            return
        }
        guard let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder()
        else { throw ResliceFailure.memory("Metal refused the volume bounds.") }
        encoder.setComputePipelineState(brickPipeline)
        encoder.setTexture(texture, index: 0); encoder.setBuffer(ranges, offset: 0, index: 0)
        encoder.dispatchThreadgroups(MTLSize(width: grid.x, height: grid.y, depth: grid.z), threadsPerThreadgroup: MTLSize(width: 128, height: 1, depth: 1))
        encoder.endEncoding()
        let committedAt = MetalPerformanceTrace.now()
        command.commit(); command.waitUntilCompleted()
        let completedAt = MetalPerformanceTrace.now()
        MetalPerformanceTrace.record("vr.upload", startedAt: traceStart, committedAt: committedAt, completedAt: completedAt,
                                     command: command, finishedAt: completedAt, extra: ["bytes": bytes])
        guard command.status == .completed else { throw command.error ?? ResliceFailure.device("The volume bounds failed.") }
        brickRanges = ranges
        self.texture = texture; uploaded = Placement(volume); volumeBytes = bytes
    }

    public func release() {
        texture = nil; uploaded = nil; volumeBytes = 0; volumeResidency = nil; volumeResidentResources = []
        releaseHeldVolumes()
        outputBuffer = nil; scalarBuffer = nil; geometryDepthBuffer = nil
        brickRanges = nil
        colourTable = nil; opacityTable = nil
        maskVolumes = []; maskPalette = nil; maskParameters = nil
        visibility = nil; keptVolume = nil; hitImage = nil; hitRegion = nil
    }

    // MARK: Mask layers

    /// A layer's labels on the GPU and which of its bricks hold one.
    private struct MaskVolume {
        let key: String
        let labels: MTLTexture, bricks: MTLTexture
        let bytes: Int
    }
    /// The shader's `MaskParams`.
    struct MaskParams {
        var worldToLabel: (simd_float4x4, simd_float4x4, simd_float4x4, simd_float4x4)
        var rows: (SIMD4<UInt32>, SIMD4<UInt32>, SIMD4<UInt32>, SIMD4<UInt32>)
    }
    // The layers of the last render that drew some, kept while their keys
    // stay: a frame that moves the camera uploads nothing, a change of a
    // colour or an opacity makes the palette again, not the labels. As with
    // the transfer function, a change makes new objects.
    private var maskVolumes: [MaskVolume] = []
    private var maskPalette: (keys: [String], texture: MTLTexture)?
    private var maskParameters: (bytes: Data, buffer: MTLBuffer)?
    var visibility: VolumeVisibility?
    private var keptVolume: (selection: VolumeVisibility, texture: MTLTexture)?
    private var hitImage: MTLTexture?
    private var hitRegion: (viewport: SIMD2<Int>, origin: SIMD2<Int>, keys: [String])?

    /// Normalized viewport coordinates from the top left. A previous frame
    /// cannot select a different layer after an edit or a series change.
    func structureHit(at point: SIMD2<Double>) -> (voxelKey: String, label: Int)? {
        guard let region = hitRegion, let image = hitImage, point.x >= 0, point.y >= 0,
              point.x < 1, point.y < 1 else { return nil }
        let x = Int(point.x * Double(region.viewport.x)) - region.origin.x
        let y = Int(point.y * Double(region.viewport.y)) - region.origin.y
        guard x >= 0, y >= 0, x < image.width, y < image.height else { return nil }
        // Once a click, not once a frame: only a click reads the image.
        do {
            try MetalReadback.bringToCPU(image, queue: queue, failure: ResliceFailure.device("Metal could not read the structure hit image."))
        } catch {
            NSLog("The structure under the click is not known: %@", String(describing: error))
            return nil
        }
        var hit: UInt32 = 0
        image.getBytes(&hit, bytesPerRow: 4, from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0)
        let index = Int(hit >> 16)
        guard hit != 0, region.keys.indices.contains(index) else { return nil }
        return (region.keys[index], Int(hit & 65535))
    }
    /// Label volumes and palettes made so far.
    public private(set) var maskVolumeUploads = 0, maskPaletteUploads = 0
    /// Bytes of the label volumes on the GPU.
    public var maskBytes: Int { maskVolumes.reduce(0) { $0 + $1.bytes } }
    var interactionBytes: Int {
        (keptVolume?.selection.bytes.count ?? 0)
            + (hitImage.map { $0.width * $0.height * 4 } ?? 0)
    }

    // Bound in the places of the layers a render does not draw; never read.
    private lazy var noMaskVolume: MTLTexture? = {
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D; descriptor.pixelFormat = .r8Uint
        descriptor.width = 1; descriptor.height = 1; descriptor.depth = 1
        descriptor.storageMode = .private; descriptor.usage = .shaderRead
        return device.makeTexture(descriptor: descriptor)
    }()

    /// The kernels that draw mask layers, shared with every other VR engine of the device and options.
    private func maskKernels() throws -> (render: MTLComputePipelineState, bricks: MTLComputePipelineState) {
        if let maskPipelines { return maskPipelines }
        let traceStart = MetalPerformanceTrace.now()
        let (pipelines, compiled) = try MetalComputePipelineCache.pipelines(
            device: device,
            configuration: MetalComputePipelineCache.Configuration(
                source: Self.shader, macros: macros.merging(["VOLUME_MASKS": true]) { $1 },
                functions: ["volumeRender", "volumeMaskBricks"]))
        let made = (pipelines["volumeRender"]!, pipelines["volumeMaskBricks"]!)
        maskPipelines = made
        MetalPerformanceTrace.record("vr.mask_pipeline", startedAt: traceStart, extra: ["cold": compiled])
        return made
    }

    /// What a render binds for `layers`: the kernel that draws them, four
    /// label volumes, four brick volumes, the palette and the parameters.
    /// Nil keeps the layers of an earlier render; nil and none bind nothing,
    /// and the render runs the kernel that knows no layer.
    private func maskBindings(_ request: VolumeRenderRequest, image: MTLTexture, scattering: Bool) throws
        -> (pipeline: MTLComputePipelineState?, textures: [MTLTexture], parameters: MTLBuffer?, count: Int) {
        guard request.mode == .composite, let layers = request.masks else { return (nil, [], nil, 0) }
        if !scattering { hitRegion = nil }
        if visibility == nil { keptVolume = nil }
        guard !layers.isEmpty || visibility != nil else {
            maskVolumes = []; maskPalette = nil; maskParameters = nil
            hitImage = nil; hitRegion = nil
            return (nil, [], nil, 0)
        }
        guard let noMaskVolume else { throw ResliceFailure.memory("Metal refused the mask bindings.") }
        if let visibility, keptVolume?.selection !== visibility {
            let w = image.width, h = image.height, d = image.depth
            guard visibility.bytes.count == w * h * d else { throw ResliceFailure.geometry("The selection does not match the volume.") }
            let descriptor = MTLTextureDescriptor()
            descriptor.textureType = .type3D; descriptor.pixelFormat = .r8Uint
            descriptor.width = w; descriptor.height = h; descriptor.depth = d
            descriptor.storageMode = .shared; descriptor.usage = .shaderRead
            guard let texture = device.makeTexture(descriptor: descriptor) else { throw ResliceFailure.memory("Metal refused the structure selection.") }
            visibility.bytes.withUnsafeBytes { raw in
                texture.replace(region: MTLRegionMake3D(0, 0, 0, w, h, d), mipmapLevel: 0, slice: 0,
                                withBytes: raw.baseAddress!, bytesPerRow: w, bytesPerImage: w * h)
            }
            keptVolume = (visibility, texture)
        }
        if hitImage == nil || !scattering && (hitImage?.width != request.width || hitImage?.height != request.height) {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Uint, width: request.width,
                                                                     height: request.height, mipmapped: false)
            descriptor.storageMode = MetalReadback.storageMode; descriptor.usage = .shaderWrite
            hitImage = device.makeTexture(descriptor: descriptor)
        }
        guard let hitImage else { throw ResliceFailure.memory("Metal refused the structure hit image.") }
        // Layers that left go before the new ones come, so that replacing a
        // layer does not hold both on the GPU.
        maskVolumes.removeAll { kept in !layers.contains { $0.voxelKey == kept.key } }
        var volumes: [MaskVolume] = []
        for layer in layers {
            if let kept = maskVolumes.first(where: { $0.key == layer.voxelKey }) { volumes.append(kept); continue }
            let made = try maskVolume(for: layer)
            maskVolumes.append(made)
            volumes.append(made)
        }
        maskVolumes = volumes
        let keys = layers.map(\.paletteKey)
        let palette: MTLTexture
        if let kept = maskPalette, kept.keys == keys {
            palette = kept.texture
        } else {
            var bytes = layers.isEmpty ? Data(count: VolumeMaskLayer.paletteWidth * 4) : Data()
            for layer in layers { bytes.append(layer.palette) }
            let width = VolumeMaskLayer.paletteWidth, rows = bytes.count / (width * 4)
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: rows, mipmapped: false)
            descriptor.storageMode = .shared; descriptor.usage = .shaderRead
            guard let texture = device.makeTexture(descriptor: descriptor) else { throw ResliceFailure.device("Metal refused the mask palette.") }
            bytes.withUnsafeBytes { raw in
                texture.replace(region: MTLRegionMake2D(0, 0, width, rows), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: width * 4)
            }
            maskPalette = (keys, texture)
            maskPaletteUploads += 1
            palette = texture
        }
        var parameters = MaskParams(worldToLabel: (matrix_identity_float4x4, matrix_identity_float4x4, matrix_identity_float4x4, matrix_identity_float4x4),
                                    rows: (.zero, .zero, .zero, .zero))
        var firstRow = 0
        withUnsafeMutableBytes(of: &parameters) { raw in
            for (index, layer) in layers.enumerated() {
                raw.storeBytes(of: layer.voxelToWorld.inverse, toByteOffset: index * MemoryLayout<simd_float4x4>.stride, as: simd_float4x4.self)
                raw.storeBytes(of: SIMD4(UInt32(firstRow), UInt32(layer.paletteRows), 0, 0),
                               toByteOffset: 4 * MemoryLayout<simd_float4x4>.stride + index * MemoryLayout<SIMD4<UInt32>>.stride, as: SIMD4<UInt32>.self)
                firstRow += layer.paletteRows
            }
        }
        let bytes = withUnsafeBytes(of: &parameters) { Data($0) }
        let buffer: MTLBuffer
        if let kept = maskParameters, kept.bytes == bytes {
            buffer = kept.buffer
        } else {
            guard let made = bytes.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) })
            else { throw ResliceFailure.memory("Metal refused the mask parameters.") }
            maskParameters = (bytes, made)
            buffer = made
        }
        let none = max(0, VolumeMaskLayer.maximumLayers - volumes.count)
        let render = try scattering ? scatteringKernel(masked: true) : maskKernels().render
        let textures = volumes.map(\.labels) + Array(repeating: noMaskVolume, count: none)
            + volumes.map(\.bricks) + Array(repeating: noMaskVolume, count: none)
            + [palette, keptVolume?.texture ?? noMaskVolume, hitImage]
        return (render, textures, buffer, volumes.count)
    }

    /// Uploads a layer's labels and marks the bricks that hold one, before any render reads them.
    private func maskVolume(for layer: VolumeMaskLayer) throws -> MaskVolume {
        let traceStart = MetalPerformanceTrace.now()
        let size = VolumeAllocation.describeMatrix(width: layer.width, height: layer.height, slices: layer.depth)
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D; descriptor.pixelFormat = layer.bytesPerLabel == 1 ? .r8Uint : .r16Uint
        descriptor.width = layer.width; descriptor.height = layer.height; descriptor.depth = layer.depth
        descriptor.storageMode = .shared; descriptor.usage = .shaderRead
        guard let labels = device.makeTexture(descriptor: descriptor) else {
            throw ResliceFailure.memory("Metal refused a \(size) mask of \(VolumeAllocation.describe(byteCount: layer.labels.count)).")
        }
        let rowBytes = layer.width * layer.bytesPerLabel
        layer.labels.withUnsafeBytes { raw in
            labels.replace(region: MTLRegionMake3D(0, 0, 0, layer.width, layer.height, layer.depth), mipmapLevel: 0, slice: 0,
                           withBytes: raw.baseAddress!, bytesPerRow: rowBytes, bytesPerImage: rowBytes * layer.height)
        }
        let grid = MTLSize(width: (layer.width + 7) / 8, height: (layer.height + 7) / 8, depth: (layer.depth + 7) / 8)
        descriptor.pixelFormat = .r8Uint
        descriptor.width = grid.width; descriptor.height = grid.height; descriptor.depth = grid.depth
        descriptor.storageMode = .private; descriptor.usage = [.shaderRead, .shaderWrite]
        guard let bricks = device.makeTexture(descriptor: descriptor) else { throw ResliceFailure.memory("Metal refused the bricks of a \(size) mask.") }
        let group = MTLSize(width: 4, height: 4, depth: 4)
        let maskBrickPipeline = try maskKernels().bricks
        if #available(macOS 26.0, *), let submitter {
            _ = try submitter.dispatch(pipeline: maskBrickPipeline, textures: [labels, bricks], buffers: [], uniformsIndex: nil,
                                       parameters: UnsafeRawBufferPointer(start: nil, count: 0), size: grid, threadsPerThreadgroup: group)
        } else {
            guard let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder()
            else { throw ResliceFailure.memory("Metal refused the bricks of a \(size) mask.") }
            encoder.setComputePipelineState(maskBrickPipeline)
            encoder.setTexture(labels, index: 0); encoder.setTexture(bricks, index: 1)
            encoder.dispatchThreads(grid, threadsPerThreadgroup: group)
            encoder.endEncoding()
            command.commit(); command.waitUntilCompleted()
            guard command.status == .completed else { throw command.error ?? ResliceFailure.device("The bricks of a mask failed.") }
        }
        maskVolumeUploads += 1
        MetalPerformanceTrace.record("vr.mask_upload", startedAt: traceStart, extra: ["bytes": layer.labels.count])
        return MaskVolume(key: layer.voxelKey, labels: labels, bricks: bricks, bytes: layer.labels.count)
    }

    /// The CLUT texture of `colour`, made only when the colours differ from the kept one.
    private func colourTexture(for colour: Data) throws -> MTLTexture {
        if let kept = colourTable, kept.colour == colour { return kept.texture }
        let entries = colour.count / 4
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: entries, height: 1, mipmapped: false)
        descriptor.storageMode = .shared; descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw ResliceFailure.device("Metal refused the colour table.") }
        colour.withUnsafeBytes { bytes in
            texture.replace(region: MTLRegionMake2D(0, 0, entries, 1), mipmapLevel: 0, withBytes: bytes.baseAddress!, bytesPerRow: colour.count)
        }
        colourTable = (colour, texture)
        colourTableUploads += 1
        return texture
    }

    /// The opacities and their running count of non-zero entries (the kernel's empty-space test), made only
    /// when the opacities differ from the kept ones.
    private func opacityBuffers(for opacity: [Float]) throws -> (values: MTLBuffer, prefix: MTLBuffer) {
        if let kept = opacityTable, kept.opacity == opacity { return (kept.values, kept.prefix) }
        var prefix: [UInt32] = [0]
        prefix.reserveCapacity(opacity.count + 1)
        for alpha in opacity { prefix.append(prefix.last! + (alpha > 0 ? 1 : 0)) }
        guard let values = device.makeBuffer(bytes: opacity, length: opacity.count * 4, options: .storageModeShared),
              let counts = device.makeBuffer(bytes: prefix, length: prefix.count * MemoryLayout<UInt32>.stride, options: .storageModeShared)
        else { throw ResliceFailure.memory("Metal refused the opacity table.") }
        opacityTable = (opacity, values, counts)
        opacityTableUploads += 1
        return (values, counts)
    }

    struct Params {
        var worldToVoxel: simd_float4x4, voxelToWorld: simd_float4x4
        var eye: SIMD4<Float>, forward: SIMD4<Float>, right: SIMD4<Float>, up: SIMD4<Float>
        var clip: SIMD4<Float>, window: SIMD4<Float>, shading: SIMD4<Float>, shadow: SIMD4<Float>
        var cropMin: SIMD4<Float>, cropMax: SIMD4<Float>, windowCenter: SIMD4<Float>, background: SIMD4<Float>
        var size: SIMD4<UInt32>
        var viewport: SIMD4<UInt32>
        var planes: (PlaneBlock, PlaneBlock, PlaneBlock, PlaneBlock)
        var clipping: SIMD4<UInt32>
    }
    /// Eight planes; four of them are the shader's `float4 planes[32]`.
    typealias PlaneBlock = (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
                            SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
    static let noPlanes: PlaneBlock = (.zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero)

    public func render(_ request: VolumeRenderRequest) throws -> VolumeRenderResult {
        try render(request, scalarSink: nil)
    }

    /// Copy directly into the host's owned storage, only after GPU completion.
    /// The ordinary Data result above remains independent of later renders.
    /// With `picture`, an `rgba16Unorm` texture at least the request's size, a
    /// composite render writes it as VTK's image would hold the frame, bottom
    /// row first, and hands back no bytes: `lastComposite` has them for
    /// whoever asks.
    func render(_ request: VolumeRenderRequest, scalarInto destination: NSMutableData,
                picture: MTLTexture? = nil) throws -> (bgra: Data, milliseconds: Double) {
        let result = try render(request, scalarSink: { bytes, count in
            destination.length = count
            memcpy(destination.mutableBytes, bytes, count)
        }, picture: picture)
        return (result.bgra, result.milliseconds)
    }

    /// How many renders finished; what `lastComposite` holds is the latest.
    private(set) var renderCount = 0

    /// The colour and opacity of the last composite render, as `render` hands
    /// them back without a picture; valid until the next render.
    func lastComposite(width: Int, height: Int) -> (bgra: Data, scalar: Data)? {
        let count = width * height
        guard count > 0, let outputBuffer, let scalarBuffer, outputBuffer.length >= count * 4, scalarBuffer.length >= count * 4 else { return nil }
        return (Data(bytes: outputBuffer.contents(), count: count * 4), Data(bytes: scalarBuffer.contents(), count: count * 4))
    }

    /// Bound in the picture's place when a render writes none; never written.
    private lazy var noPicture: MTLTexture? = {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Unorm, width: 1, height: 1, mipmapped: false)
        descriptor.usage = [.shaderWrite]
        descriptor.storageMode = .private
        return device.makeTexture(descriptor: descriptor)
    }()

    private func render(_ request: VolumeRenderRequest, scalarSink: ((UnsafeRawPointer, Int) -> Void)?,
                        picture requestedPicture: MTLTexture? = nil) throws -> VolumeRenderResult {
        let traceStart = MetalPerformanceTrace.now()
        guard let texture, let uploaded, let brickRanges else { throw ResliceFailure.device("No volume is uploaded.") }
        let count = request.width * request.height
        let picture = request.mode == .composite ? requestedPicture : nil
        guard let pictureTexture = picture ?? noPicture else { throw ResliceFailure.memory("Metal refused the image.") }
        // An RGB volume's projection keeps three values a pixel.
        let scalars = colourVolume && request.mode != .composite ? 3 : 1
        func scalarResult(_ buffer: MTLBuffer) -> Data {
            let bytes = count * 4 * scalars
            if let scalarSink {
                scalarSink(buffer.contents(), bytes)
                return Data()
            }
            return Data(bytes: buffer.contents(), count: bytes)
        }
        func finished(_ output: MTLBuffer, _ scalar: MTLBuffer, milliseconds: Double) -> VolumeRenderResult {
            renderCount &+= 1
            if cinematicSample == 0, request.mode == .composite, let layers = request.masks, !layers.isEmpty {
                hitRegion = (request.viewportSize, request.viewportOrigin, layers.map(\.voxelKey))
            }
            if picture != nil { return VolumeRenderResult(bgra: Data(), scalar: Data(), milliseconds: milliseconds) }
            return VolumeRenderResult(bgra: Data(bytes: output.contents(), count: count * 4), scalar: scalarResult(scalar),
                                      milliseconds: milliseconds)
        }
        let maximumImageBytes = 8192 * 8192 * 4
        if try growOutput(&outputBuffer, bytes: count * 4, maximumBytes: maximumImageBytes) { outputAllocations[0] += 1 }
        if try growOutput(&scalarBuffer, bytes: count * 4 * scalars, maximumBytes: maximumImageBytes * 3) { outputAllocations[1] += 1 }
        guard let output = outputBuffer, let scalar = scalarBuffer else { throw ResliceFailure.memory("Metal refused the image.") }
        let clut = try colourTexture(for: request.transfer.colour)
        let opacity = try opacityBuffers(for: request.transfer.opacity)
        // A projection draws no masks, and keeps those a composite render of the same view put there.
        let scattering = cinematicSample > 0 && request.mode == .composite && !colourVolume
        let masks = try maskBindings(request, image: texture, scattering: scattering)
        // A harmless bound buffer when there is no geometry; the shader only
        // reads it when clipping.y is set. Reuse the allocation between frames.
        var depthBuffer = opacity.values
        if let depth = request.geometryDepth {
            if try growOutput(&geometryDepthBuffer, bytes: depth.count, maximumBytes: maximumImageBytes) { outputAllocations[2] += 1 }
            guard let buffer = geometryDepthBuffer else { throw ResliceFailure.memory("Metal refused the geometry depth.") }
            depth.copyBytes(to: buffer.contents().assumingMemoryBound(to: UInt8.self), count: depth.count)
            depthBuffer = buffer
        }
        let camera = request.camera
        let aspect = Float(request.viewportSize.x) / Float(request.viewportSize.y)
        let halfHeight: Float = camera.parallel ? camera.parallelScale : tan(camera.viewAngle * Float.pi / 360)
        let extent = simd_length(SIMD3(Float(uploaded.width), Float(uploaded.height), Float(uploaded.depth)) *
                                 SIMD3(simd_length(uploaded.voxelToWorld.columns.0), simd_length(uploaded.voxelToWorld.columns.1), simd_length(uploaded.voxelToWorld.columns.2)))
        let range = camera.clippingRange ?? SIMD2(0, simd_length(camera.focalPoint - camera.position) + extent * 2)
        let maxSteps = UInt32(min(65536, Int(((range.y - range.x) / request.sampleStep).rounded(.up)) + 2))
        var params = Params(
            worldToVoxel: uploaded.voxelToWorld.inverse, voxelToWorld: uploaded.voxelToWorld,
            eye: SIMD4(camera.position, camera.eyeShear), forward: SIMD4(camera.forward, simd_length(camera.focalPoint - camera.position)),
            right: SIMD4(camera.right, halfHeight * aspect), up: SIMD4(camera.up, halfHeight),
            clip: SIMD4(range.x, range.y, camera.parallel ? 1 : 0, request.sampleStep),
            window: SIMD4(request.transfer.level, request.transfer.width, Float(request.mode.rawValue), request.shading.enabled ? 1 : 0),
            shading: request.shading.terms,
            shadow: .zero,
            cropMin: SIMD4(request.crop?.minimum ?? SIMD3(0, 0, 0), request.crop == nil ? 0 : 1),
            cropMax: SIMD4(request.crop?.maximum ?? SIMD3(0, 0, 0), Float(masks.count)),
            windowCenter: SIMD4(camera.windowCenter.x, camera.windowCenter.y, picture == nil ? 0 : 1, 0),
            background: SIMD4(request.background, request.scalarBackground),
            size: SIMD4(UInt32(request.width), UInt32(request.height), maxSteps, request.anchoredProjection ? 1 : 0),
            viewport: SIMD4(UInt32(request.viewportSize.x), UInt32(request.viewportSize.y),
                            UInt32(request.viewportOrigin.x), UInt32(request.viewportOrigin.y)),
            planes: (Self.noPlanes, Self.noPlanes, Self.noPlanes, Self.noPlanes),
            clipping: SIMD4(UInt32(request.clippingPlanes.count), request.geometryDepth == nil ? 0 : 1,
                            UInt32(request.transfer.opacity.count - 1), colourVolume ? 1 : 0))
        params.shadow.w = visibility == nil ? 0 : 1
        let pipeline: MTLComputePipelineState
        if scattering {
            params.windowCenter.w = Float(cinematicSample)
            pipeline = try masks.pipeline ?? scatteringKernel(masked: false)
        } else if request.shading.enabled, request.shading.shadowStrength > 0, request.mode == .composite,
                  !colourVolume, masks.count == 0, camera.eyeShear == 0 {
            // Both settings trace the same 24 mm neighbourhood.
            let samples: Float = request.shading.interactiveShadows ? 6 : 24
            params.shadow = SIMD4(request.shading.shadowStrength, samples, 24 / samples, 0)
            pipeline = try shadowKernel()
        } else {
            pipeline = self.pipeline
        }
        withUnsafeMutableBytes(of: &params.planes) { raw in
            for (index, plane) in request.clippingPlanes.enumerated() { raw.storeBytes(of: plane, toByteOffset: index * 16, as: SIMD4<Float>.self) }
        }
        if #available(macOS 26.0, *), let submitter {
            // Metal 4: the slot's uniforms carry the parameters; the images are copied after the feedback.
            let started = DispatchTime.now().uptimeNanoseconds
            let times: Metal4ComputeSubmitter.Times
            do {
                times = try withUnsafeBytes(of: &params) { parameters in
                    try submitter.dispatch(pipeline: masks.pipeline ?? pipeline, textures: [texture, clut, pictureTexture] + masks.textures,
                                           buffers: [opacity.values, output, scalar, nil, brickRanges, opacity.prefix, depthBuffer]
                                               + (masks.parameters.map { [$0] } ?? []),
                                           uniformsIndex: 3, parameters: parameters,
                                           size: MTLSize(width: request.width, height: request.height, depth: 1),
                                           threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1),
                                           resident: volumeResidency, residentResources: volumeResidentResources)
                }
            } catch {
                MetalPerformanceTrace.record("vr.render.metal4", startedAt: traceStart, committedAt: nil, completedAt: nil,
                                             gpuStartTime: 0, gpuEndTime: 0, failed: true, finishedAt: nil)
                if error is Metal4ComputeSubmitter.CompletionPending {
                    // The job retains these resources until feedback. In particular, the next render
                    // must not write CPU depth bytes into memory the pending job may still read.
                    outputBuffer = nil; scalarBuffer = nil; geometryDepthBuffer = nil
                    hitImage = nil; hitRegion = nil
                }
                throw error
            }
            let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e6
            let result = finished(output, scalar, milliseconds: milliseconds)
            MetalPerformanceTrace.record("vr.render.metal4", startedAt: traceStart, committedAt: times.committedAt,
                                         completedAt: times.observedAt, gpuStartTime: times.gpuStartTime,
                                         gpuEndTime: times.gpuEndTime, failed: false, finishedAt: MetalPerformanceTrace.now(),
                                         extra: ["width": request.width, "height": request.height])
            return result
        }
        guard let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else {
            throw ResliceFailure.device("Metal cannot encode the volume render.")
        }
        let started = DispatchTime.now().uptimeNanoseconds
        encoder.setComputePipelineState(masks.pipeline ?? pipeline)
        encoder.setTexture(texture, index: 0); encoder.setTexture(clut, index: 1); encoder.setTexture(pictureTexture, index: 2)
        encoder.setBuffer(opacity.values, offset: 0, index: 0); encoder.setBuffer(output, offset: 0, index: 1)
        encoder.setBuffer(scalar, offset: 0, index: 2)
        encoder.setBytes(&params, length: MemoryLayout<Params>.stride, index: 3)
        encoder.setBuffer(brickRanges, offset: 0, index: 4)
        encoder.setBuffer(opacity.prefix, offset: 0, index: 5)
        encoder.setBuffer(depthBuffer, offset: 0, index: 6)
        for (index, bound) in masks.textures.enumerated() { encoder.setTexture(bound, index: 3 + index) }
        if let parameters = masks.parameters { encoder.setBuffer(parameters, offset: 0, index: 7) }
        let w = 8, h = 8
        encoder.dispatchThreads(MTLSize(width: request.width, height: request.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        encoder.endEncoding()
        let committedAt = MetalPerformanceTrace.now()
        command.commit(); command.waitUntilCompleted()
        let completedAt = MetalPerformanceTrace.now()
        guard command.status == .completed else {
            MetalPerformanceTrace.record("vr.render", startedAt: traceStart, committedAt: committedAt,
                                         completedAt: completedAt, command: command)
            throw command.error ?? ResliceFailure.device("The volume render failed.")
        }
        let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e6
        let result = finished(output, scalar, milliseconds: milliseconds)
        MetalPerformanceTrace.record("vr.render", startedAt: traceStart, committedAt: committedAt, completedAt: completedAt,
                                     command: command, finishedAt: MetalPerformanceTrace.now(),
                                     extra: ["width": request.width, "height": request.height])
        return result
    }
}

/// Objective-C face for the 3D view's host (VRController+VolumeMetal.swift). Vectors travel as number arrays.
@objc(HorosVolumeRenderer)
public final class VolumeRendererBridge: NSObject {
    var shadowStrength: Float = 0
    var interactiveShadows = false
    private let engine: VolumeMetalRenderer
    var cinematicSample: UInt32 {
        get { engine.cinematicSample }
        set { engine.cinematicSample = newValue }
    }
    @objc public private(set) var lastMilliseconds: Double = 0
    // The host sends its opacity curve with every frame; the table is recomputed only when the points change,
    // and the kept table lets the engine recognise its opacities without comparing them.
    private var opacityCurve: (points: [NSNumber], table: [Float])?

    private init(engine: VolumeMetalRenderer) { self.engine = engine; super.init() }

    /// `[HorosVolumeRenderer makeAndReturnError:]` from Objective-C, on the backend the host asks for.
    @objc public static func make() throws -> VolumeRendererBridge {
        guard let device = MTLCreateSystemDefaultDevice() else { throw ResliceFailure.device("No Metal device is available.").nsError }
        return try make(device: device, backend: MetalComputeBackend.host(device: device).backend)
    }

    public static func make(device: MTLDevice, backend: MetalComputeBackend) throws -> VolumeRendererBridge {
        do { return VolumeRendererBridge(engine: try VolumeMetalRenderer(device: device, backend: backend)) }
        catch let failure as ResliceFailure { throw failure.nsError }
    }

    /// "Metal 3" or "Metal 4".
    @objc public var backendName: String { engine.backend.name }

    @objc public var isReady: Bool { engine.isReady }
    /// Of the volume shown and of those held for other times.
    @objc public var volumeBytes: Int { engine.volumeBytes + engine.heldBytes }
    var volumeUploads: Int { engine.volumeUploads }
    /// What the volumes of one window may take together while some are of times it does not show: a quarter
    /// of what Metal advises for all.
    var heldVolumesLimit: Int { Int(engine.device.recommendedMaxWorkingSetSize / 4) }
    @objc public var colourTableUploads: Int { engine.colourTableUploads }
    /// Set for the next renders of the host's: a composite render writes this
    /// texture and hands back no bytes.
    public var pictureTarget: MTLTexture?
    /// Set for the next renders of the host's: the mask layers a composite
    /// render draws. Nil draws none and keeps those on the GPU; an empty
    /// list lets them go.
    public var maskLayers: [VolumeMaskLayer]?
    var visibility: VolumeVisibility? {
        get { engine.visibility }
        set { engine.visibility = newValue }
    }
    func structureHit(at point: SIMD2<Double>) -> (voxelKey: String, label: Int)? { engine.structureHit(at: point) }
    public var maskVolumeUploads: Int { engine.maskVolumeUploads }
    public var maskBytes: Int { engine.maskBytes }
    var interactionBytes: Int { engine.interactionBytes }
    public var renderCount: Int { engine.renderCount }

    /// What a render into `pictureTarget` did not hand back.
    public func lastComposite(width: Int, height: Int) -> (bgra: Data, scalar: Data)? {
        engine.lastComposite(width: width, height: height)
    }
    @objc public var opacityTableUploads: Int { engine.opacityTableUploads }
    @objc public func releaseVolume() { engine.release(); opacityCurve = nil }

    @objc public func uploadVolume(_ voxels: NSData, width: Int, height: Int, depth: Int,
                                   spacingX: Double, spacingY: Double, spacingZ: Double) throws {
        let transform = simd_float4x4(diagonal: SIMD4(Float(spacingX), Float(spacingY), Float(spacingZ), 1))
        let volume = try ResliceVolume(width: width, height: height, depth: depth, voxels: voxels as Data, voxelToWorld: transform)
        do { try engine.upload(volume) } catch let failure as ResliceFailure { throw failure.nsError }
    }

    /// The voxel-to-world affine of 16 numbers row-major, as the host's 3D
    /// viewer places its volume: cosines × spacing and the DICOM origin.
    private static func affine(_ transform: [NSNumber]) throws -> simd_float4x4 {
        guard transform.count == 16 else { throw ResliceFailure.geometry("The volume transform needs 16 numbers.").nsError }
        let m = transform.map { $0.floatValue }
        return simd_float4x4(rows: [SIMD4(m[0], m[1], m[2], m[3]), SIMD4(m[4], m[5], m[6], m[7]),
                                    SIMD4(m[8], m[9], m[10], m[11]), SIMD4(m[12], m[13], m[14], m[15])])
    }

    /// `transform` is that of `affine(_:)`.
    @objc public func uploadVolume(_ voxels: NSData, width: Int, height: Int, depth: Int, transform: [NSNumber]) throws {
        let affine = try Self.affine(transform)
        do {
            let volume = try ResliceVolume(width: width, height: height, depth: depth, voxels: voxels as Data, voxelToWorld: affine)
            try engine.upload(volume)
        } catch let failure as ResliceFailure { throw failure.nsError }
    }

    /// An RGB series' ARGB bytes, alpha first, four to a voxel as a float is,
    /// placed by the same transform.
    @objc public func uploadColourVolume(_ voxels: NSData, width: Int, height: Int, depth: Int, transform: [NSNumber]) throws {
        let affine = try Self.affine(transform)
        do {
            let volume = try ResliceVolume(width: width, height: height, depth: depth, voxels: voxels as Data, voxelToWorld: affine)
            try engine.upload(volume, colour: true)
        } catch let failure as ResliceFailure { throw failure.nsError }
    }

    /// Shows the volume of `source` if the GPU still holds it from when its
    /// time was shown, and holds that of `former`, shown until now, while all
    /// fit in `limit` bytes. False when it has to be uploaded.
    func showHeldVolume(of source: NSData, leaving former: NSData?, width: Int, height: Int, depth: Int, transform: [NSNumber],
                        colour: Bool, limit: Int) throws -> Bool {
        engine.changeVolume(from: former, to: source, volume: (width, height, depth), voxelToWorld: try Self.affine(transform),
                            colour: colour, limit: limit)
    }

    /// The voxels of the volumes held for other times may be others by now.
    func releaseHeldVolumes() { engine.releaseHeldVolumes() }

    /// The picture VTK's ray caster makes of a projection, from the
    /// reduced scalars: `VTKKWRCHelper_LookupColorMax` writes the colour of the
    /// value premultiplied by the scalar opacity at that value, both in 15 bits,
    /// and outside composite blending VTK does not correct that opacity for the
    /// step. The functions are the host's: the colour is `BuildFunctionFromTable`
    /// over the window with 255 entries (entries 0...254 of the CLUT, linear
    /// between them), the opacity is the curve's points over the window, linear
    /// between them, with (0, 0) before a curve that starts later and (256, 1)
    /// after one that ends earlier, both clamped outside. A ray with no sample
    /// (`background`) stays at zero, as VTK leaves it. Four UInt16 per pixel,
    /// premultiplied RGBA, in the scalars' order.
    /// How many crop planes a render takes.
    @objc public static let maximumClippingPlanes = VolumeRenderRequest.maximumClippingPlanes

    @objc public static func projectionPicture(scalar: NSData, level: Double, width windowWidth: Double, clut: NSData,
                                               opacityPoints: [NSNumber], background: Double) -> NSData {
        var curve = [SIMD2<Double>]()
        var index = 0
        while index + 1 < opacityPoints.count {
            curve.append(SIMD2(opacityPoints[index].doubleValue, opacityPoints[index + 1].doubleValue)); index += 2
        }
        curve = curve.filter { $0.x.isFinite && $0.y.isFinite }.sorted { $0.x < $1.x }
        if curve.first.map({ $0.x != 0 }) ?? true { curve.insert(SIMD2(0, 0), at: 0) }
        if curve.last!.x != 256 { curve.append(SIMD2(256, 1)) }
        func opacity(_ x: Double) -> Double {
            if x <= curve[0].x { return curve[0].y }
            for (previous, next) in zip(curve, curve.dropFirst()) where x <= next.x {
                let span = next.x - previous.x
                return span > 0 ? previous.y + (next.y - previous.y) * (x - previous.x) / span : next.y
            }
            return curve.last!.y
        }
        let colours = [UInt8](clut as Data)
        let values = [Float](unsafeUninitializedCapacity: scalar.length / 4) { buffer, count in
            count = scalar.length / 4
            scalar.getBytes(buffer.baseAddress!, length: count * 4)
        }
        let start = level - windowWidth / 2
        var picture = [UInt16](repeating: 0, count: values.count * 4)
        guard colours.count == 1024, windowWidth > 0 else { return Data() as NSData }
        for (pixel, value) in values.enumerated() where Double(value) != background && value.isFinite {
            let fraction = min(1, max(0, (Double(value) - start) / windowWidth))
            let alpha = UInt32(min(1, max(0, opacity(fraction * 256))) * 32767 + 0.5)
            let position = fraction * 254, lower = Int(position), upper = min(254, lower + 1), weight = position - Double(lower)
            for channel in 0..<3 {
                let colour = (Double(colours[4 * lower + channel]) * (1 - weight) + Double(colours[4 * upper + channel]) * weight) / 255
                let fixed = UInt32(colour * 32767 + 0.5)
                picture[4 * pixel + channel] = UInt16((fixed * alpha + 0x7fff) >> 15)
            }
            picture[4 * pixel + 3] = UInt16(alpha)
        }
        return picture.withUnsafeBytes { Data($0) } as NSData
    }

    /// The same picture for the host's 16-bit CLUT: the colour and the
    /// opacity are tables of as many entries, the functions VTK evaluates into
    /// its own tables sampled over [level - width / 2, level + width / 2], read
    /// linearly between entries.
    @objc public static func projectionPicture(scalar: NSData, level: Double, width windowWidth: Double, colourTable: NSData,
                                               opacityTable: NSData, background: Double) -> NSData {
        let colours = [UInt8](colourTable as Data)
        let opacities = (opacityTable as Data).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let entries = opacities.count
        guard entries >= 2, colours.count == 4 * entries, windowWidth > 0 else { return Data() as NSData }
        let values = [Float](unsafeUninitializedCapacity: scalar.length / 4) { buffer, count in
            count = scalar.length / 4
            scalar.getBytes(buffer.baseAddress!, length: count * 4)
        }
        let start = level - windowWidth / 2
        var picture = [UInt16](repeating: 0, count: values.count * 4)
        for (pixel, value) in values.enumerated() where Double(value) != background && value.isFinite {
            let fraction = min(1, max(0, (Double(value) - start) / windowWidth))
            let position = fraction * Double(entries - 1), lower = Int(position), upper = min(entries - 1, lower + 1)
            let weight = position - Double(lower)
            let opacity = Double(opacities[lower]) * (1 - weight) + Double(opacities[upper]) * weight
            let alpha = UInt32(min(1, max(0, opacity)) * 32767 + 0.5)
            for channel in 0..<3 {
                let colour = (Double(colours[4 * lower + channel]) * (1 - weight) + Double(colours[4 * upper + channel]) * weight) / 255
                let fixed = UInt32(colour * 32767 + 0.5)
                picture[4 * pixel + channel] = UInt16((fixed * alpha + 0x7fff) >> 15)
            }
            picture[4 * pixel + 3] = UInt16(alpha)
        }
        return picture.withUnsafeBytes { Data($0) } as NSData
    }

    @objc public func memoryRequirementForWidth(_ width: Int, height: Int, depth: Int) throws -> NSNumber {
        do { return NSNumber(value: try engine.memoryRequirement(width: width, height: height, depth: depth)) }
        catch let failure as ResliceFailure { throw failure.nsError }
    }

    /// Renders BGRA bytes. `camera` is position(3), focal(3), viewUp(3),
    /// parallel(1), parallelScale(1), viewAngle(1), then a stereo eye's shear
    /// and VTK's window centre (2) when the view has them, the shear 0
    /// for a single view; a negative `far` means no
    /// clipping range. `opacityPoints` are the host's x/y pairs (x in 0…256);
    /// `opacityTable`, when given, is one float an entry of `clut` instead, the
    /// host's 16-bit CLUT over the value range.
    /// `crop` is minX, minY, minZ, maxX, maxY, maxZ in voxel index units, or empty.
    /// `shading` is on/off, ambient, diffuse, specular and specular power, and
    /// optionally the renderer's lights as `VolumeShading` sums them.
    /// `anchoredProjection` samples a projection as the host's VTK ray caster
    /// does; composite ignores it. `clippingPlanes` are four numbers per
    /// plane in voxel index coordinates, a·v + d ≥ 0 kept, at most 32.
    @objc public func render(camera: [NSNumber], near: Double, far: Double, level: Double, width windowWidth: Double, clut: NSData,
                             opacityPoints: [NSNumber], opacityTable: NSData? = nil, mode: Int, shading: [NSNumber], crop: [NSNumber],
                             clippingPlanes: [NSNumber] = [], width: Int, height: Int,
                             sampleStep: Double, scalarBackground: Double, anchoredProjection: Bool = false,
                             imageRegion: [NSNumber] = [], geometryDepth: Data? = nil, scalarOut: NSMutableData?) throws -> NSData {
        guard [12, 13, 15].contains(camera.count), (shading.count == 5 || shading.count == 7), crop.isEmpty || crop.count == 6, clippingPlanes.count % 4 == 0,
              imageRegion.isEmpty || imageRegion.count == 4, let renderingMode = VolumeRenderingMode(rawValue: mode) else {
            throw ResliceFailure.geometry("The render description is incomplete.").nsError
        }
        return try renderFull(camera: Array(camera.prefix(12)) + [NSNumber(value: near), NSNumber(value: far)] + Array(camera.dropFirst(12)),
                              level: level, windowWidth: windowWidth,
                              clut: clut, opacityPoints: opacityPoints, opacityTable: opacityTable, renderingMode: renderingMode, shading: shading, crop: crop,
                              width: width, height: height, sampleStep: sampleStep, scalarBackground: Float(scalarBackground),
                              anchoredProjection: anchoredProjection, clippingPlanes: clippingPlanes,
                              imageRegion: imageRegion, geometryDepth: geometryDepth, scalarOut: scalarOut)
    }

    private func renderFull(camera: [NSNumber], level: Double, windowWidth: Double, clut: NSData, opacityPoints: [NSNumber],
                            opacityTable: NSData? = nil, renderingMode: VolumeRenderingMode, shading: [NSNumber], crop: [NSNumber], width: Int, height: Int,
                            sampleStep: Double, scalarBackground: Float, anchoredProjection: Bool = false,
                            clippingPlanes: [NSNumber] = [], imageRegion: [NSNumber], geometryDepth: Data?, scalarOut: NSMutableData?) throws -> NSData {
        let c = camera.map { $0.floatValue }
        do {
            let far = c.count > 13 ? c[13] : -1
            let volumeCamera = try VolumeCamera(position: SIMD3(c[0], c[1], c[2]), focalPoint: SIMD3(c[3], c[4], c[5]),
                                                viewUp: SIMD3(c[6], c[7], c[8]), parallel: c[9] != 0, parallelScale: c[10],
                                                viewAngle: c[11], clippingRange: far < 0 ? nil : SIMD2(max(0, c[12]), far),
                                                eyeShear: c.count > 14 ? c[14] : 0,
                                                windowCenter: c.count > 16 ? SIMD2(c[15], c[16]) : .zero)
            let table: [Float]
            if let opacityTable {
                // The host's own table, one opacity an entry.
                table = (opacityTable as Data).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            } else if let kept = opacityCurve, kept.points == opacityPoints {
                table = kept.table
            } else {
                var points = [SIMD2<Float>]()
                var index = 0
                while index + 1 < opacityPoints.count {
                    points.append(SIMD2(opacityPoints[index].floatValue, opacityPoints[index + 1].floatValue)); index += 2
                }
                table = VolumeTransferFunction.opacityTable(points: points)
                opacityCurve = (opacityPoints, table)
            }
            let transfer = try VolumeTransferFunction(level: Float(level), width: Float(windowWidth), colour: clut as Data,
                                                      opacity: table)
            let s = shading.map { $0.floatValue }
            // Five numbers are the material, lit by VTK's own headlight; seven
            // add the renderer's lights, intensity × ambient colour and intensity.
            let volumeShading = VolumeShading(enabled: s[0] != 0, ambient: s[1], diffuse: s[2], specular: s[3], specularPower: s[4],
                                              lightAmbient: s.count > 6 ? s[5] : 0, lightIntensity: s.count > 6 ? s[6] : 1,
                                              shadowStrength: shadowStrength, interactiveShadows: interactiveShadows)
            let cropBox: (minimum: SIMD3<Float>, maximum: SIMD3<Float>)? = crop.isEmpty ? nil :
                (SIMD3(crop[0].floatValue, crop[1].floatValue, crop[2].floatValue), SIMD3(crop[3].floatValue, crop[4].floatValue, crop[5].floatValue))
            let request = try VolumeRenderRequest(camera: volumeCamera, transfer: transfer, mode: renderingMode, shading: volumeShading,
                                                  crop: cropBox, width: width, height: height, sampleStep: Float(sampleStep),
                                                  scalarBackground: scalarBackground.isFinite ? scalarBackground : nil,
                                                  viewportSize: imageRegion.isEmpty ? nil : SIMD2(imageRegion[0].intValue, imageRegion[1].intValue),
                                                  viewportOrigin: imageRegion.isEmpty ? .zero : SIMD2(imageRegion[2].intValue, imageRegion[3].intValue),
                                                  anchoredProjection: anchoredProjection,
                                                  clippingPlanes: stride(from: 0, to: clippingPlanes.count, by: 4).map { index in
                                                      SIMD4((0..<4).map { clippingPlanes[index + $0].floatValue }) },
                                                  geometryDepth: geometryDepth, masks: maskLayers)
            if let scalarOut {
                let result = try engine.render(request, scalarInto: scalarOut, picture: pictureTarget)
                lastMilliseconds = result.milliseconds
                return result.bgra as NSData
            }
            let result = try engine.render(request)
            lastMilliseconds = result.milliseconds
            return result.bgra as NSData
        } catch let failure as ResliceFailure { throw failure.nsError }
    }
}
