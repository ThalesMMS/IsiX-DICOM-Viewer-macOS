#!/usr/bin/env python3
"""The view's picture, drawn by Metal into its layer and read back, without a UI.

The DCMView is no NSOpenGLView: PlanarHostRenderer draws the planar
frame into the view's CAMetalLayer and presents it with the frame's Core
Animation transaction, and draws the same frame into a texture of its own for
a capture or the magnifying lens. Checked here, against the renderer the host
draws with, at several sizes:
- what a capture reads back is the renderer's own BGRA, byte for byte;
- the inverted frame is each colour byte's complement, as the host's
  (ONE_MINUS_DST_COLOR, ZERO) quad made it;
- a drawable is drawn and presented, and a frame with no picture is cleared;
- an unchanged picture stays presented without another GPU command; changed
  pixels, inversion, viewport or layer redraw it, as do clearing/invalidation;
- offscreen captures leave the last picture's presentation intact;
- label masks are laid over the finished picture, after the inversion, in
  their palette's colours; a palette change uploads the palette alone and a
  slice change the labels alone; without a mask the picture is unchanged,
  byte for byte, and a mask of another size refuses its frame;
- the strokes of a DICOM overlay, laid under four masks, are shown by every
  pixel of a reduced picture that covers part of one, where a mask shows the
  label at the pixel's centre;
- the magnifier's renderer, kept while it shows, samples one upload from move
  to move, and its picture is that of a renderer made for the frame, whatever
  changes between two moves: the window, the colours, the fused series, the image;
- a closed or replaced volume session draws nothing, and a view without one
  (the MPR, orthogonal, endoscopy and preview views) still draws.
"""
from pathlib import Path
import argparse
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import process_graph_stand_in  # noqa: E402  - the 2D viewer's sources read the catalog's keys through PreferencesSource

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--host-source', type=Path, default=root/'Horos/Sources/PlanarHostRenderer.swift')
args = parser.parse_args()

driver = r'''
import AppKit
import Metal
import QuartzCore

@main @MainActor struct Check {
    static func main() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { exit(2) }
        let registry = VolumeSessionRegistry.shared
        let id = VolumeIdentity(studyInstanceUID:"synthetic", seriesInstanceUID:"host")!
        var session = registry.open(identity:id, owner:"host")!
        let host = PlanarHostRenderer()
        guard host.uploadedTexture(layer:0) == nil else { fatalError("upload exists before a frame") }
        let control = try PlanarMetalRenderer(device:device)
        var table = [UInt8]()
        for i in 0..<256 { table += [UInt8(i), UInt8(255 - i), UInt8((i * 7) % 256), 255] }
        let clut = Data(table)
        let source = (0..<40).map { Float(($0*31)%256) }
        let payload: NSMutableDictionary = [
            "width":8, "height":5, "pixels":source.withUnsafeBytes { Data($0) }, "clut":clut,
            "frameIdentity":"frame/0", "level":128, "widthWindow":256,
            "viewSize":[8,5], "screenToPixel":[0,0,8,0,0,5], "nearest":false]
        var checked = 0
        for (w,h) in [(8,5),(512,320),(41,66),(8,5)] {
            let frame = try PlanarFrame(payload)
            try control.update(frame)
            let expected = try control.renderBGRA(width:w, height:h)
            guard let read = host.render(snapshot:payload, session:session, width:w, height:h, inverted:false) else {
                print("FAIL: no picture read back at \(w)x\(h)"); exit(1)
            }
            guard read == expected else { print("FAIL: the picture read back differs at \(w)x\(h)"); exit(1) }
            guard let inverted = host.render(snapshot:payload, session:session, width:w, height:h, inverted:true) else {
                print("FAIL: no inverted picture at \(w)x\(h)"); exit(1)
            }
            for i in stride(from: 0, to: read.count, by: 4) {
                for k in 0..<3 where inverted[i+k] != 255 - read[i+k] {
                    print("FAIL: the inverted picture is not the complement at \(w)x\(h), byte \(i+k)"); exit(1)
                }
            }
            checked += read.count / 4
        }
        // The collector reads the upload actually bound to Metal, not source fImage.
        guard let uploaded = host.uploadedTexture(layer: 0), uploaded.pixelFormat == .r32Float,
              uploaded.storageMode == .shared, uploaded.width == 8, uploaded.height == 5,
              host.uploadedTexture(layer: -1) == nil, host.uploadedTexture(layer: 2) == nil,
              host.uploadedTexture(layer: 1) == nil else { fatalError("invalid uploaded layer access") }
        var uploadedBytes = Data(count: 40 * 4)
        uploadedBytes.withUnsafeMutableBytes { buffer in
            uploaded.getBytes(buffer.baseAddress!, bytesPerRow: 8 * 4,
                              from: MTLRegionMake2D(0,0,8,5), mipmapLevel: 0)
        }
        guard uploadedBytes == source.withUnsafeBytes({ Data($0) }) else { fatalError("actual GPU upload differs") }
        let fusionHost = PlanarHostRenderer()
        let fusedPayload = payload.mutableCopy() as! NSMutableDictionary
        let secondaryValues = source.map { $0 + 100 }
        let secondary = payload.mutableCopy() as! NSMutableDictionary
        secondary["pixels"] = secondaryValues.withUnsafeBytes { Data($0) }
        secondary["frameIdentity"] = "secondary/0"
        fusedPayload["fusion"] = secondary
        guard fusionHost.render(snapshot:fusedPayload, session:nil, width:8, height:5, inverted:false) != nil,
              let fused = fusionHost.uploadedTexture(layer:1), fused.width == 8 else { fatalError("fused upload absent") }
        fusionHost.invalidate()
        guard fusionHost.uploadedTexture(layer:0) == nil, fusionHost.uploadedTexture(layer:1) == nil else {
            fatalError("invalidated upload exposed")
        }
        var retainedBytes = Data(count: 40 * 4)
        retainedBytes.withUnsafeMutableBytes { buffer in
            fused.getBytes(buffer.baseAddress!, bytesPerRow:8*4, from:MTLRegionMake2D(0,0,8,5), mipmapLevel:0)
        }
        guard retainedBytes == secondaryValues.withUnsafeBytes({ Data($0) }), retainedBytes != uploadedBytes else { fatalError("retained upload did not survive invalidation") }
        guard host.responds(to: NSSelectorFromString("uploadedTextureForLayer:")) else { fatalError("collector selector absent") }
        let byteHost = PlanarHostRenderer()
        let bytePayload = payload.mutableCopy() as! NSMutableDictionary
        let byteValues = Data((0..<40).map { UInt8($0) })
        bytePayload["hostBytes"] = byteValues
        guard byteHost.render(snapshot:bytePayload, session:nil, width:8, height:5, inverted:false) != nil,
              let byteTexture = byteHost.uploadedTexture(layer:0), byteTexture.pixelFormat == .r8Unorm else {
            fatalError("byte upload absent")
        }
        var byteRead = Data(count:40)
        byteRead.withUnsafeMutableBytes { buffer in
            byteTexture.getBytes(buffer.baseAddress!, bytesPerRow:8, from:MTLRegionMake2D(0,0,8,5), mipmapLevel:0)
        }
        guard byteRead == byteValues else { fatalError("byte upload differs") }

        // Label masks over the finished picture: label 0 leaves it, an opaque
        // label replaces it, a half-transparent one blends over it, after the
        // inversion; a palette change uploads the palette alone, another slice
        // its labels alone; 16-bit labels reach the palette's later rows.
        func maskPlanes(_ labels: [UInt16], wide: Bool = false, slice: Int = 0, revision: Int = 0, width: Int = 8,
                        entries: [Int: [UInt8]]) -> PlanarMaskPlanes {
            let bytes = wide ? labels.withUnsafeBytes { Data($0) } : Data(labels.map { UInt8($0) })
            let rows = (entries.keys.max() ?? 0) / 256 + 1
            var palette = [UInt8](repeating: 0, count: rows * 1024)
            for (label, rgba) in entries { palette.replaceSubrange(label * 4 ..< label * 4 + 4, with: rgba) }
            return PlanarMaskPlanes([PlanarMaskPlane(labels: bytes, bytesPerLabel: wide ? 2 : 1, width: width, height: 5,
                                                     palette: Data(palette), paletteRows: rows, planeKey: "layer/0/\(slice)",
                                                     paletteKey: "layer/\(revision)")])
        }
        func masked(_ planes: PlanarMaskPlanes) -> NSMutableDictionary {
            let copy = payload.mutableCopy() as! NSMutableDictionary
            copy["masks"] = planes
            return copy
        }
        func expect(_ read: Data, over base: Data, _ colour: (Int) -> [UInt8]?, _ what: String) {
            for pixel in 0..<40 {
                let i = pixel * 4
                guard let rgba = colour(pixel) else {
                    guard read[i..<i+4] == base[i..<i+4] else { fatalError("\(what): pixel \(pixel) without a label changed") }
                    continue
                }
                let alpha = Double(rgba[3]) / 255
                // BGRA: byte k is the colour's channel 2 - k.
                for k in 0..<3 {
                    let blended = Double(rgba[2 - k]) * alpha + Double(base[i + k]) * (1 - alpha)
                    guard abs(Double(read[i + k]) - blended) <= 1 else {
                        fatalError("\(what): pixel \(pixel) byte \(k) is \(read[i + k]), not \(blended)")
                    }
                }
                guard read[i + 3] == base[i + 3] else { fatalError("\(what): pixel \(pixel) lost the picture's alpha") }
            }
        }
        let red: [UInt8] = [255, 0, 0, 255], halfBlue: [UInt8] = [0, 0, 255, 128], green: [UInt8] = [0, 255, 0, 255]
        let labelled: [UInt16] = (0..<40).map { UInt16($0 % 3) }
        let laid = masked(maskPlanes(labelled, entries: [1: red, 2: halfBlue]))
        // Label 2 hidden: a new palette, the same labels.
        let hidden = masked(maskPlanes(labelled, revision: 1, entries: [1: red]))
        func checkMasks(on maskHost: PlanarHostRenderer) {
            func picture(_ snapshot: NSDictionary, inverted: Bool = false) -> Data {
                guard let read = maskHost.render(snapshot: snapshot, session: nil, width: 8, height: 5, inverted: inverted) else {
                    fatalError("no masked picture: \(maskHost.failureReason ?? "")")
                }
                return read
            }
            let what = maskHost.backendName
            let plain = picture(payload), plainInverted = picture(payload, inverted: true)
            func shown(_ pixel: Int) -> [UInt8]? { [nil, red, halfBlue][pixel % 3] }
            expect(picture(laid), over: plain, shown, "\(what) mask")
            expect(picture(laid, inverted: true), over: plainInverted, shown, "\(what) mask over the inverted picture")
            guard maskHost.maskPlaneUploads == 1, maskHost.maskPaletteUploads == 1 else {
                fatalError("\(what): one mask uploaded \(maskHost.maskPlaneUploads) planes, \(maskHost.maskPaletteUploads) palettes")
            }
            expect(picture(hidden), over: plain, { $0 % 3 == 1 ? red : nil }, "\(what) label 2 hidden")
            guard maskHost.maskPlaneUploads == 1, maskHost.maskPaletteUploads == 2 else { fatalError("\(what): a palette change uploaded labels") }
            // The next slice: new labels, the same palette.
            let nextSlice = masked(maskPlanes(labelled.map { $0 == 0 ? 1 : 0 }, slice: 1, revision: 1, entries: [1: red]))
            expect(picture(nextSlice), over: plain, { $0 % 3 == 0 ? red : nil }, "\(what) next slice")
            guard maskHost.maskPlaneUploads == 2, maskHost.maskPaletteUploads == 2 else { fatalError("\(what): a slice change uploaded a palette") }
            // No mask: the picture as it was, byte for byte, and nothing uploaded.
            guard picture(payload) == plain, maskHost.maskPlaneUploads == 2, maskHost.maskPaletteUploads == 2 else {
                fatalError("\(what): a frame without a mask differs or uploaded one")
            }
            // 16 bits: label 300 is entry 44 of the palette's second row.
            let wide = masked(maskPlanes(labelled.map { $0 == 1 ? 300 : 0 }, wide: true, slice: 2, entries: [300: green]))
            expect(picture(wide), over: plain, { $0 % 3 == 1 ? green : nil }, "\(what) 16-bit labels")
            // Half the size: each pixel covers two columns, and its centre falls in the second.
            func reduced(_ snapshot: NSDictionary) -> [UInt8] {
                guard let read = maskHost.render(snapshot: snapshot, session: nil, width: 4, height: 3, inverted: false) else {
                    fatalError("no reduced picture: \(maskHost.failureReason ?? "")")
                }
                return (0..<4).map { read[(4 + $0) * 4 + 1] }
            }
            let column = maskPlanes((0..<40).map { $0 % 8 == 2 ? 1 : 0 }, slice: 4, entries: [1: green]).planes[0]
            var stroke = PlanarMaskPlane(labels: column.labels, bytesPerLabel: 1, width: 8, height: 5, palette: column.palette,
                                         paletteRows: 1, planeKey: "overlay/0", paletteKey: "overlay/0")
            stroke.isStrokes = true
            let small = reduced(payload), clear = (0..<4).map { maskPlanes([UInt16](repeating: 0, count: 40), slice: 5 + $0, entries: [:]).planes[0] }
            guard reduced(masked(PlanarMaskPlanes([column]))) == small else { fatalError("\(what): a mask is not the label at the centre") }
            guard small[1] != 255, reduced(masked(PlanarMaskPlanes([stroke] + clear))) == [small[0], 255, small[2], small[3]] else {
                fatalError("\(what): a stroke finer than a pixel is left out of a reduced picture")
            }
            // A mask of another size is refused with its frame.
            guard maskHost.render(snapshot: masked(maskPlanes(Array(labelled.prefix(35)), slice: 3, width: 7, entries: [1: red])),
                                  session: nil, width: 8, height: 5, inverted: false) == nil else {
                fatalError("\(what): a mask of another size was drawn")
            }
        }
        checkMasks(on: PlanarHostRenderer())
        // The same over the Metal 4 pilot's picture, where the device has
        // Metal 4. The preference is registered, never written.
        UserDefaults.standard.register(defaults: ["HorosPlanarMetal4Pilot": true])
        let pilotHost = PlanarHostRenderer()
        guard pilotHost.render(snapshot: payload, session: nil, width: 8, height: 5, inverted: false) != nil else {
            fatalError("no picture from the host asked for the pilot")
        }
        UserDefaults.standard.register(defaults: ["HorosPlanarMetal4Pilot": false])
        if pilotHost.backendName == "Metal 4 pilot" { checkMasks(on: pilotHost) }
        let maskBackends = pilotHost.backendName == "Metal 4 pilot" ? "Metal 3 and Metal 4" : "Metal 3"

        // The magnifier: a move is another mapping of the same image.
        func checkLens(on lens: PlanarHostRenderer) {
            func moved(_ x: Double, _ snapshot: NSDictionary) -> NSMutableDictionary {
                let copy = snapshot.mutableCopy() as! NSMutableDictionary
                copy["screenToPixel"] = [x, 1.0, x + 3, 1.0, x, 4.0]; copy["viewSize"] = [32, 32]
                if let fused = copy["fusion"] as? NSDictionary { copy["fusion"] = moved(x, fused) }
                return copy
            }
            func shown(_ snapshot: NSDictionary, _ what: String) -> MTLTexture {
                guard let read = lens.render(snapshot: snapshot, session: nil, width: 32, height: 32, inverted: false),
                      let made = PlanarHostRenderer().render(snapshot: snapshot, session: nil, width: 32, height: 32, inverted: false),
                      let texture = lens.uploadedTexture(layer: 0) else { fatalError("no magnified picture: \(what)") }
                guard read == made else { fatalError("the magnifier shows other pixels: \(what)") }
                return texture
            }
            func with(_ key: String, _ value: Any) -> NSMutableDictionary {
                let copy = payload.mutableCopy() as! NSMutableDictionary
                copy[key] = value
                return copy
            }
            let first = shown(moved(0, payload), "the first frame")
            guard shown(moved(2, payload), "a move") === first else { fatalError("a move of the magnifier uploads the image again") }
            guard shown(moved(3, with("widthWindow", 90)), "another window") === first,
                  shown(moved(1, with("clut", Data(table.reversed()))), "other colours") === first,
                  shown(moved(2, fusedPayload), "a fused series") === first,
                  shown(moved(2, payload), "no fused series") === first else { fatalError("a presentation change uploads the image again") }
            guard shown(moved(2, with("pixels", secondaryValues.withUnsafeBytes { Data($0) })), "another image") !== first else {
                fatalError("another image is drawn from the upload of the one before")
            }
        }
        checkLens(on: PlanarHostRenderer())

        // Overlay redraws keep the picture, while presentation changes draw it.
        let layer = CAMetalLayer()
        layer.device = device; layer.pixelFormat = .bgra8Unorm; layer.drawableSize = CGSize(width: 64, height: 48)
        func checkDraw(_ snapshot: NSDictionary, _ target: CAMetalLayer,
                       inverted: Bool = false, submitted: Bool = true) {
            let before = host.renderedFrameCount
            guard host.draw(snapshot:snapshot, session:session, layer:target, inverted:inverted),
                  host.renderedFrameCount == before + (submitted ? 1 : 0),
                  host.encodedGPUCommand == submitted, !host.backendName.isEmpty else {
                fatalError("picture presentation did not match expected submission: \(submitted)")
            }
        }
        checkDraw(payload, layer)
        checkDraw(payload, layer, submitted:false)
        checkDraw(payload, layer, inverted:true)
        checkDraw(payload, layer, inverted:true, submitted:false)
        // A mask laid, a label hidden: each draws once.
        checkDraw(laid, layer, inverted:true)
        checkDraw(laid, layer, inverted:true, submitted:false)
        checkDraw(hidden, layer, inverted:true)
        checkDraw(hidden, layer, inverted:true, submitted:false)

        // Pixel content changes even when the frame identity stays the same.
        let changed = payload.mutableCopy() as! NSMutableDictionary
        changed["pixels"] = source.map { $0 + 10 }.withUnsafeBytes { Data($0) }
        checkDraw(changed, layer, inverted:true)
        checkDraw(changed, layer, inverted:true, submitted:false)
        // A capture of another image does not replace the visible picture.
        guard host.render(snapshot:payload, session:session, width:8, height:5, inverted:false) != nil else {
            fatalError("offscreen capture failed")
        }
        checkDraw(changed, layer, inverted:true, submitted:false)
        checkDraw(payload, layer, inverted:true)

        layer.drawableSize = CGSize(width: 80, height: 60)
        checkDraw(payload, layer, inverted:true)
        checkDraw(payload, layer, inverted:true, submitted:false)
        let otherLayer = CAMetalLayer()
        otherLayer.device = device; otherLayer.pixelFormat = .bgra8Unorm; otherLayer.drawableSize = layer.drawableSize
        checkDraw(payload, otherLayer, inverted:true)
        checkDraw(payload, otherLayer, inverted:true, submitted:false)

        host.clear(layer:otherLayer, white:true, inverted:false)
        checkDraw(payload, otherLayer, inverted:true)
        host.invalidate()
        checkDraw(payload, otherLayer, inverted:true)
        checkDraw(payload, otherLayer, inverted:true, submitted:false)

        checkDraw(payload, layer)
        host.clear(layer:layer, white:true, inverted:false)
        // Without a session, as the MPR and preview views draw.
        let free = PlanarHostRenderer()
        guard free.render(snapshot:payload, session:nil, width:8, height:5, inverted:false) != nil else {
            print("FAIL: a view without a volume session draws nothing"); exit(1)
        }
        // A volume closed or replaced meanwhile draws nothing.
        checkDraw(payload, layer)
        checkDraw(payload, layer, submitted:false)
        registry.invalidateVolume(session.identity)
        guard !host.draw(snapshot:payload, session:session, layer:layer, inverted:false) else {
            print("FAIL: a stale session still draws"); exit(1)
        }
        let next = session.identity
        registry.close(session)
        session = registry.open(identity:next, owner:"host")!
        checkDraw(payload, layer)
        checkDraw(payload, layer, submitted:false)
        registry.close(session)
        guard !host.draw(snapshot:payload, session:session, layer:layer, inverted:false) else {
            print("FAIL: a closed session still draws"); exit(1)
        }
        guard registry.openSessionCount == 0 else { print("FAIL: a session was left open"); exit(1) }
        print("PASS: \(checked) pixels read back exact, presentation reuse, pixel/inversion/size/layer changes, capture isolation, label masks over \(maskBackends), clearing, magnifier moves on one upload and sessions")
    }
}
'''

with tempfile.TemporaryDirectory(prefix='horos-planar-host-') as temporary:
    work = Path(temporary)
    (work/'Check.swift').write_text(driver)
    # PlanarMetal4Renderer is the backend the host may be asked for;
    # it compiles here so the selection and its fallback are exercised, not stubbed.
    sources = ['VolumeAllocation.swift', 'VolumeSession.swift', 'PlanarMetalRenderer.swift',
               'PlanarMetal4Renderer.swift', 'MetalPerformanceTrace.swift', 'MPRMetalReslicer.swift',
               'MetalComputePipelineCache.swift', 'Metal4ComputeSubmitter.swift']
    command = ['xcrun', 'swiftc', '-Onone', '-parse-as-library', '-swift-version', '6', '-default-isolation', 'nonisolated', '-warnings-as-errors',
               *[str(root/'Horos/Sources'/name) for name in sources], str(args.host_source),
               str(work/'Check.swift'), *process_graph_stand_in.swift_flags(work/'isix'), '-o', str(work/'check')]
    subprocess.run(command, check=True)
    result = subprocess.run([str(work/'check')], timeout=45)
    raise SystemExit(result.returncode)
