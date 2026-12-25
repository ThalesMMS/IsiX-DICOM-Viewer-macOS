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

import AppKit
import IsiXPreferences
import Metal
import QuartzCore

/// Which submission path presents the planar pixels.
///
/// The pilot is chosen explicitly, never by availability alone, and a system or
/// device without Metal 4 falls back to the backend in use with a reason the
/// host can show. Nothing about the image, the geometry or the overlays differs
/// between the two: they share the shader, the textures and `PlanarFrame`.
enum PlanarBackend {
    case metal3(PlanarMetalRenderer)
    case metal4(any PlanarPilotRenderer)

    /// The user default that asks for the pilot. Absent means the backend in use.
    static let pilotDefaultsKey = ViewerPreferences.planarMetal4Pilot.name

    static func make(device: MTLDevice, wantsPilot: Bool) throws -> (PlanarBackend, String?) {
        guard wantsPilot else { return (.metal3(try PlanarMetalRenderer(device: device)), nil) }
        guard #available(macOS 26.0, *), PlanarMetal4Renderer.isSupported(device) else {
            return (.metal3(try PlanarMetalRenderer(device: device)),
                    NSLocalizedString("This graphics device has no Metal 4; the viewer is using the existing renderer.",
                                      comment: ""))
        }
        do {
            return (.metal4(try PlanarMetal4Renderer(device: device)), nil)
        } catch {
            return (.metal3(try PlanarMetalRenderer(device: device)), error.localizedDescription)
        }
    }

    var device: MTLDevice {
        switch self {
        case .metal3(let renderer): return renderer.device
        case .metal4(let renderer): return renderer.device
        }
    }

    var name: String {
        switch self {
        case .metal3: return "Metal 3"
        case .metal4: return "Metal 4 pilot"
        }
    }

    func update(_ frame: PlanarFrame) throws {
        switch self {
        case .metal3(let renderer): try renderer.update(frame)
        case .metal4(let renderer): try renderer.update(frame)
        }
    }

    func uploadedTexture(layer: Int) -> MTLTexture? {
        switch self {
        case .metal3(let renderer): return renderer.uploadedTexture(layer: layer)
        case .metal4(let renderer): return renderer.uploadedTexture(layer: layer)
        }
    }

    func clear() {
        switch self {
        case .metal3(let renderer): renderer.clear()
        case .metal4(let renderer): renderer.clear()
        }
    }

    /// Draw and wait: the drawable is presented with the Core Animation
    /// transaction that shows the view's graphics and text, and a capture reads
    /// the target back, so neither may be handed over while the GPU writes it.
    func render(into target: MTLTexture) throws -> Double {
        switch self {
        case .metal3(let renderer):
            let traceStart = MetalPerformanceTrace.now()
            guard let command = renderer.queue.makeCommandBuffer() else { throw PlanarMetalRenderer.failure() }
            try renderer.encode(into: target, command: command)
            let committedAt = MetalPerformanceTrace.now()
            command.commit()
            command.waitUntilCompleted()
            let completedAt = MetalPerformanceTrace.now()
            MetalPerformanceTrace.record("planar.metal3.render", startedAt: traceStart, committedAt: committedAt,
                                         completedAt: completedAt, command: command, finishedAt: completedAt,
                                         extra: ["width": target.width, "height": target.height])
            guard command.status == .completed else { throw command.error ?? PlanarMetalRenderer.failure() }
            // A command buffer without timestamps is not a zero-millisecond draw:
            // -1 is what the host already reads as "not measured".
            let gpu = command.gpuEndTime - command.gpuStartTime
            return command.gpuStartTime > 0 && gpu >= 0 ? gpu * 1000 : -1
        case .metal4(let renderer):
            try renderer.render(into: target)
            return renderer.lastGPUMilliseconds
        }
    }
}

/// What the host asks of the Metal 4 pilot. The backend holds the pilot through
/// it because the pilot's class exists only from macOS 26, where Metal 4 does.
protocol PlanarPilotRenderer: AnyObject {
    var device: MTLDevice { get }
    var lastGPUMilliseconds: Double { get }
    func update(_ frame: PlanarFrame) throws
    func uploadedTexture(layer: Int) -> MTLTexture?
    func clear()
    func render(into target: MTLTexture) throws
}

@available(macOS 26.0, *)
extension PlanarMetal4Renderer: PlanarPilotRenderer {}

/// Draws the last of several pictures once more. A layer that presents with the
/// Core Animation transaction shows one drawable for each: of two pictures
/// presented in one, the first stayed on screen and the last, whose graphics are
/// over it, was never seen. That is what an event does that displays a view and
/// then changes it, a jump to a slice that is then centred.
///
/// A transaction is not told from the next one here: it can last longer than the
/// event. A picture that follows another in its event, or within two refreshes
/// of the screen, is drawn again when the view has been quiet for a moment: any
/// picture before that puts it off. The one drawn again is not one of several
/// for the image that comes next, or a series that plays would be drawn twice
/// at every image.
@MainActor final class PlanarPictureSettling {
    private static let refreshes: CFTimeInterval = 0.034
    private var lastPicture: CFTimeInterval = -1
    private var inEvent = false, drawsAgain = false
    private var redraw: Task<Void, Never>?

    /// A picture was presented; `again` asks for the view's picture anew.
    func presented(again: @escaping @MainActor () -> Void) {
        let now = CACurrentMediaTime()
        if inEvent || redraw != nil || now - lastPicture < Self.refreshes {
            redraw?.cancel()
            redraw = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled, let self else { return }
                redraw = nil
                drawsAgain = true
                again()
            }
        }
        lastPicture = drawsAgain ? -1 : now
        drawsAgain = false
        guard !inEvent else { return }
        inEvent = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in MainActor.assumeIsolated { self?.inEvent = false } }
    }
}

/// The DCMView's picture, drawn by Metal into the view's CAMetalLayer.
/// The host still owns input, geometry, graphics, ROIs and plugin
/// notifications. No viewer or database is retained here, and only immutable
/// decoded snapshots reach Metal.
@MainActor @objc(HorosPlanarHostRenderer)
public final class PlanarHostRenderer: NSObject {
    private var renderer: PlanarBackend?
    private var frame: PlanarFrame?
    private var identity: VolumeIdentity?
    private var sessionID: Int?
    private var passes: PlanarFinishingPasses?
    private var maskPass: PlanarMaskPass?
    private weak var presentedLayer: CAMetalLayer?
    private var presentation: (frame: PlanarFrame, size: CGSize, inverted: Bool)?
    private let settling = PlanarPictureSettling()
    @objc public private(set) var failureReason: String?

    /// For integration probes: the GPU time of the last frame's command.
    @objc public private(set) var gpuMilliseconds: Double = 0
    @objc public private(set) var renderedFrameCount: Int = 0
    @objc public private(set) var encodedGPUCommand = false
    /// For integration probes: the label planes and the palettes of masks
    /// uploaded since the renderer was made.
    @objc public var maskPlaneUploads: Int { maskPass?.planeUploads ?? 0 }
    @objc public var maskPaletteUploads: Int { maskPass?.paletteUploads ?? 0 }

    /// Which submission path drew the last frame, for the record and the trace.
    @objc public var backendName: String { renderer?.name ?? "" }

    /// The device the view's layer presents with.
    @objc public static let device: MTLDevice? = MTLCreateSystemDefaultDevice()

    /// Validation reads the immutable upload already used by the last frame.
    /// Main-actor callers retain this shared texture until readback completes.
    /// No upload, render, queue wait or drawable is created by this accessor.
    @objc(uploadedTextureForLayer:)
    func uploadedTexture(layer: Int) -> MTLTexture? {
        precondition(Thread.isMainThread)
        guard let texture = renderer?.uploadedTexture(layer: layer),
              texture.storageMode == .shared,
              texture.pixelFormat == .r32Float || texture.pixelFormat == .r8Unorm else { return nil }
        return texture
    }

    @objc public func invalidate() {
        renderer?.clear(); frame = nil; identity = nil; sessionID = nil
        presentedLayer = nil; presentation = nil
        maskPass?.clear()
    }

    private func backend() throws -> PlanarBackend {
        if let renderer { return renderer }
        guard let device = Self.device else { throw PlanarMetalRenderer.failure() }
        let wantsPilot = PreferencesSource.process.preferences[ViewerPreferences.planarMetal4Pilot]
        let (backend, reason) = try PlanarBackend.make(device: device, wantsPilot: wantsPilot)
        renderer = backend
        // A fallback says so; it is never silent.
        if let reason { NSLog("Horos planar: %@", reason) }
        return backend
    }

    private func finishing(_ device: MTLDevice) throws -> PlanarFinishingPasses {
        if let passes { return passes }
        let made = try PlanarFinishingPasses(device: device)
        passes = made
        return made
    }

    /// Lays the frame's masks over the finished picture in `target`; a frame
    /// without one costs nothing, not even the pass.
    private func drawMasks(of frame: PlanarFrame, into target: MTLTexture, device: MTLDevice) throws {
        guard !frame.masks.isEmpty else { return }
        let pass: PlanarMaskPass
        if let maskPass { pass = maskPass } else {
            pass = try PlanarMaskPass(device: device)
            maskPass = pass
        }
        try pass.draw(frame, into: target)
    }

    /// Makes `snapshot` the frame the backend draws. A session, when the view
    /// has one, guards the upload against a volume closed or replaced meanwhile.
    private func prepare(_ snapshot: NSDictionary, session: VolumeSession?) throws -> PlanarBackend {
        let renderer = try backend()
        let next = try PlanarFrame(snapshot)
        if let session {
            guard session.isOpen, !session.isStale else { throw PlanarMetalRenderer.failure() }
            if identity?.isEqual(session.identity) != true || sessionID != session.sessionID { invalidate() }
        } else if identity != nil {
            invalidate()
        }
        if frame != next {
            if let session {
                guard let token = VolumeSessionRegistry.shared.makeLoadToken(for: session) else {
                    throw PlanarMetalRenderer.failure()
                }
                defer { token.cancel() }
                try renderer.update(next)
                guard session.isOpen, !session.isStale, session.identity.isEqual(token.identity), token.deliver() else {
                    throw PlanarMetalRenderer.failure()
                }
                identity = token.identity; sessionID = session.sessionID
            } else {
                try renderer.update(next)
            }
            frame = next
        }
        return renderer
    }

    /// Draws `snapshot` into the layer's next drawable and presents it with the
    /// current transaction. `inverted` inverts the picture, as the host's
    /// (ONE_MINUS_DST_COLOR, ZERO) quad over the frame did.
    @objc(drawSnapshot:session:layer:inverted:)
    public func draw(snapshot: NSDictionary, session: VolumeSession?, layer: CAMetalLayer, inverted: Bool) -> Bool {
        precondition(Thread.isMainThread)
        encodedGPUCommand = false
        failureReason = nil
        let size = layer.drawableSize
        guard size.width >= 1, size.height >= 1, size.width <= 16384, size.height <= 16384 else { return false }
        do {
            let renderer = try prepare(snapshot, session: session)
            guard let frame else { throw PlanarMetalRenderer.failure() }
            // An overlay redraw keeps the picture already presented. Captures
            // can prepare another frame without changing what this layer shows.
            if presentedLayer === layer, let presentation,
               presentation.frame == frame, presentation.size == size, presentation.inverted == inverted {
                return true
            }
            guard let drawable = layer.nextDrawable() else { throw PlanarMetalRenderer.failure() }
            let gpu = try renderer.render(into: drawable.texture)
            if inverted { try finishing(renderer.device).invert(drawable.texture) }
            // After the inversion: a label keeps its colour in an inverted view.
            try drawMasks(of: frame, into: drawable.texture, device: renderer.device)
            drawable.present()
            gpuMilliseconds = gpu
            encodedGPUCommand = true
            renderedFrameCount += 1
            presentedLayer = layer
            presentation = (frame, size, inverted)
            settle(layer)
            return true
        } catch {
            failureReason = error.localizedDescription
            invalidate()
            return false
        }
    }

    /// A frame with no image: the clear colour, inverted as the host inverted it.
    @objc(clearLayer:white:inverted:)
    public func clear(layer: CAMetalLayer, white: Bool, inverted: Bool) {
        precondition(Thread.isMainThread)
        presentedLayer = nil; presentation = nil
        let size = layer.drawableSize
        guard size.width >= 1, size.height >= 1, let device = Self.device,
              let passes = try? finishing(device), let drawable = layer.nextDrawable() else { return }
        let value: Double = white != inverted ? 1 : 0
        try? passes.clear(drawable.texture, to: MTLClearColorMake(value, value, value, 1))
        drawable.present()
        settle(layer)
    }

    /// Has the view of `layer` draw its picture again if the one just presented may not have reached the screen.
    private func settle(_ layer: CAMetalLayer) {
        settling.presented { [weak self, weak layer] in
            guard let self, let view = layer?.superlayer?.delegate as? NSView else { return }
            presentation = nil
            view.needsDisplay = true
        }
    }

    /// The pixels `snapshot` draws into a `width` x `height` target, BGRA, rows
    /// from the top: what the view shows, for a capture or the magnifying lens.
    @objc(renderSnapshot:session:width:height:inverted:)
    public func render(snapshot: NSDictionary, session: VolumeSession?, width: Int, height: Int, inverted: Bool) -> Data? {
        precondition(Thread.isMainThread)
        guard width > 0, height > 0, width <= 16384, height <= 16384 else { return nil }
        do {
            let renderer = try prepare(snapshot, session: session)
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                width: width, height: height, mipmapped: false)
            descriptor.storageMode = PlanarMetalRenderer.readbackStorageMode; descriptor.usage = [.renderTarget, .shaderRead]
            guard let target = renderer.device.makeTexture(descriptor: descriptor) else { throw PlanarMetalRenderer.failure() }
            _ = try renderer.render(into: target)
            let passes = try finishing(renderer.device)
            if inverted { try passes.invert(target) }
            if let frame { try drawMasks(of: frame, into: target, device: renderer.device) }
            try passes.bringToCPU(target)
            var bytes = Data(count: width * height * 4)
            bytes.withUnsafeMutableBytes { buffer in
                target.getBytes(buffer.baseAddress!, bytesPerRow: width * 4,
                                from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            }
            return bytes
        } catch {
            failureReason = error.localizedDescription
            invalidate()
            return nil
        }
    }
}

/// The two passes a frame may need after the image: a clear when there is no
/// image, and the inversion the host drew as a white quad blended with
/// (ONE_MINUS_DST_COLOR, ZERO) over everything.
final class PlanarFinishingPasses {
    private static let shader = #"""
    #include <metal_stdlib>
    using namespace metal;
    struct Vertex { float4 position [[position]]; };
    vertex Vertex planarFinishVertex(uint id [[vertex_id]]) {
        const float2 p[] = {float2(-1,-1),float2(3,-1),float2(-1,3)};
        Vertex v; v.position=float4(p[id],0,1); return v;
    }
    fragment float4 planarWhite() { return float4(1); }
    """#
    private let queue: MTLCommandQueue
    private let invertPipeline: MTLRenderPipelineState

    init(device: MTLDevice) throws {
        guard let queue = device.makeCommandQueue() else { throw PlanarMetalRenderer.failure() }
        self.queue = queue
        let library = try device.makeLibrary(source: Self.shader, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "planarFinishVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "planarWhite")
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = .bgra8Unorm
        attachment.isBlendingEnabled = true
        attachment.rgbBlendOperation = .add; attachment.alphaBlendOperation = .add
        attachment.sourceRGBBlendFactor = .oneMinusDestinationColor; attachment.destinationRGBBlendFactor = .zero
        attachment.sourceAlphaBlendFactor = .zero; attachment.destinationAlphaBlendFactor = .one
        invertPipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    private func run(_ target: MTLTexture, load: MTLLoadAction, clear: MTLClearColor, draw: Bool) throws {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = load; pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = clear
        guard let command = queue.makeCommandBuffer(),
              let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { throw PlanarMetalRenderer.failure() }
        if draw {
            encoder.setRenderPipelineState(invertPipeline)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        encoder.endEncoding()
        command.commit(); command.waitUntilCompleted()
        guard command.status == .completed else { throw command.error ?? PlanarMetalRenderer.failure() }
    }

    func invert(_ target: MTLTexture) throws {
        try run(target, load: .load, clear: MTLClearColorMake(0, 0, 0, 1), draw: true)
    }

    /// Before a capture reads `target`: see `PlanarMetalRenderer.bringToCPU`.
    func bringToCPU(_ target: MTLTexture) throws {
        try PlanarMetalRenderer.bringToCPU(target, queue: queue)
    }

    func clear(_ target: MTLTexture, to colour: MTLClearColor) throws {
        try run(target, load: .clear, clear: colour, draw: false)
    }
}

/// The label masks of a frame, laid over its finished picture - the image,
/// the fused series and the inversion - by `planarMaskFragment` of the shared
/// shader, one draw a mask in the order laid, whichever backend drew the
/// picture. A mask's labels go up once for each slice shown and its palette
/// once for each change of colour, visibility or opacity: the textures of
/// the frame drawn last are kept, by key, and the others let go. A texture
/// is never written after it is made.
final class PlanarMaskPass {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private var planes: [String: MTLTexture] = [:]
    private var palettes: [String: MTLTexture] = [:]
    private(set) var planeUploads = 0
    private(set) var paletteUploads = 0

    init(device: MTLDevice) throws {
        self.device = device
        guard let queue = device.makeCommandQueue() else { throw PlanarMetalRenderer.failure() }
        self.queue = queue
        pipeline = try PlanarMetalRenderer.PipelineCache.pipeline(device: device, source: PlanarMetalRenderer.shader,
            key: PlanarMetalRenderer.PipelineCache.Key(vertex: "planarVertex", fragment: "planarMaskFragment",
                                                       colorFormat: .bgra8Unorm, sampleCount: 1, blending: true,
                                                       keepsTargetAlpha: true))
    }

    func clear() {
        planes = [:]
        palettes = [:]
    }

    private func texture(_ format: MTLPixelFormat, width: Int, height: Int, bytes: Data, bytesPerRow: Int) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared; descriptor.usage = .shaderRead
        guard let made = device.makeTexture(descriptor: descriptor) else { throw PlanarMetalRenderer.failure() }
        bytes.withUnsafeBytes { raw in
            made.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: bytesPerRow)
        }
        return made
    }

    func draw(_ frame: PlanarFrame, into target: MTLTexture) throws {
        guard !frame.masks.isEmpty else { return }
        var keptPlanes: [String: MTLTexture] = [:], keptPalettes: [String: MTLTexture] = [:]
        var bound: [(labels: MTLTexture, palette: MTLTexture, strokes: UInt32)] = []
        for mask in frame.masks {
            let labels: MTLTexture
            if let kept = keptPlanes[mask.planeKey] ?? planes[mask.planeKey] { labels = kept } else {
                labels = try texture(mask.bytesPerLabel == 1 ? .r8Uint : .r16Uint, width: mask.width, height: mask.height,
                                     bytes: mask.labels, bytesPerRow: mask.width * mask.bytesPerLabel)
                planeUploads += 1
            }
            let palette: MTLTexture
            if let kept = keptPalettes[mask.paletteKey] ?? palettes[mask.paletteKey] { palette = kept } else {
                palette = try texture(.rgba8Unorm, width: 256, height: mask.paletteRows, bytes: mask.palette, bytesPerRow: 1024)
                paletteUploads += 1
            }
            keptPlanes[mask.planeKey] = labels
            keptPalettes[mask.paletteKey] = palette
            bound.append((labels, palette, mask.isStrokes ? 1 : 0))
        }
        (planes, palettes) = (keptPlanes, keptPalettes)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .load; pass.colorAttachments[0].storeAction = .store
        guard let command = queue.makeCommandBuffer(),
              let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { throw PlanarMetalRenderer.failure() }
        var parameters = PlanarMetalRenderer.parameters(for: frame, width: target.width, height: target.height)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&parameters, length: 4 * MemoryLayout<SIMD4<Float>>.stride, index: 0)
        for (labels, palette, strokes) in bound {
            withUnsafeBytes(of: strokes) { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 1) }
            encoder.setFragmentTexture(labels, index: 0); encoder.setFragmentTexture(palette, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        encoder.endEncoding()
        command.commit(); command.waitUntilCompleted()
        guard command.status == .completed else { throw command.error ?? PlanarMetalRenderer.failure() }
    }
}
