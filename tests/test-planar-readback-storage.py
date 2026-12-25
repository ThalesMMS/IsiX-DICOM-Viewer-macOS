#!/usr/bin/env python3
"""A capture reads back what the GPU drew, on every GPU, and never writes a black file.

An image exported from the 2D viewer on an Intel Mac came out black, while the
viewer showed it. A capture draws the frame into a texture off screen and
reads it back. The texture was shared, one memory for the CPU and the GPU,
which is what an Apple GPU has. The Intel and AMD GPUs of an x86_64 Mac draw
into their own memory: read back without being synchronized, the texture gives
the zeros it was made with.

- The readback texture is managed in an x86_64 build and shared otherwise, and
  MetalReadback.bringToCPU, which the renderers share, synchronizes a managed
  one before it is read. Its source is compiled here as it is for x86_64, and
  run on this Mac twice: as it is, and with the x86_64 branches taken, so that
  a managed texture is cleared to a colour by the GPU, synchronized and read
  back as that colour, and another is written by a compute kernel, as the
  volume renderer writes which structure each pixel shows, and read back at
  one pixel, as a click reads it.
  (This Mac's GPU shares its memory either way; that an unsynchronized read
  is black is seen only on Intel hardware. Managed storage is deprecated from
  macOS 27, which no Intel Mac runs: it is compiled for x86_64 alone.)
- Each place that reads a texture back asks for that storage and brings the
  texture to the CPU first. The volume renderer does it when a structure is
  clicked and not for each frame.
- A view with an image that gives a capture no picture records why; the image
  and DICOM exports and the copy read it and write nothing.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
from sources import source_text  # noqa: E402
failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


submitter = source_text('Metal4ComputeSubmitter')
start = submitter.find('enum MetalReadback {')
if start < 0:
    print('FAIL: the renderers share no readback: MetalReadback is missing')
    sys.exit(1)
helpers = submitter[start:submitter.index('\n}\n', start) + len('\n}\n')]
check(re.search(r'static var storageMode: MTLStorageMode \{\s+#if arch\(x86_64\)\s+return \.managed\s+#else\s+return \.shared', helpers),
      'the readback texture is not managed for x86_64 and shared otherwise')
check(helpers.count('#if arch(x86_64)') == 2 and 'synchronize(resource: texture)' in helpers and 'waitUntilCompleted()' in helpers,
      'a managed texture is not synchronized, and waited for, before it is read')
planar = source_text('PlanarMetalRenderer')
check('static var readbackStorageMode: MTLStorageMode { MetalReadback.storageMode }' in planar
      and 'try MetalReadback.bringToCPU(texture, queue: queue, failure: failure())' in planar,
      'the planar renderers do not use the shared readback')

for name, reads in (('PlanarMetalRenderer', 'func renderTexture('), ('PlanarMetal4Renderer', 'func renderTexture('),
                    ('PlanarHostRenderer', 'public func render(snapshot:')):
    source = source_text(name)
    body = source[source.index(reads):]
    body = body[:body.index('\n    }\n') + 1]
    check('readbackStorageMode' in body and 'storageMode = .shared' not in body, f'{name}: the readback texture is still shared everywhere')
    brought = body.find('bringToCPU(')
    check(brought > 0, f'{name}: the texture is not brought to the CPU')
    read = body.find('getBytes(')
    check(read < 0 or brought < read, f'{name}: the texture is read before it is brought to the CPU')

# The volume renderer's image of which structure each pixel shows, which a click reads.
volume = source_text('VolumeMetalRenderer')
made = volume[:volume.index('hitImage = device.makeTexture(descriptor: descriptor)')]
made = made[made.rindex('MTLTextureDescriptor.texture2DDescriptor('):]
check('descriptor.storageMode = MetalReadback.storageMode' in made and '.shaderWrite' in made,
      'VolumeMetalRenderer: the image of the structures is still shared everywhere')
hit = volume[volume.index('func structureHit(at point: SIMD2<Double>)'):]
hit = hit[:hit.index('\n    }\n')]
check(0 < hit.find('MetalReadback.bringToCPU(image, queue: queue') < hit.find('image.getBytes('),
      'VolumeMetalRenderer: a click reads the image of the structures before it is brought to the CPU')
check(volume.count('MetalReadback.bringToCPU(') == 1, 'VolumeMetalRenderer: the image of the structures is brought to the CPU outside the click')

# The planar bridge is Swift: DCMView+PlanarHost.swift.
bridge = (root / 'Horos/Sources/DCMView+PlanarHost.swift').read_text()
pixels = bridge[bridge.index('func horosPlanarPixelsWidth('):bridge.index('class func horosResetCaptureFailure()')]
check('if pixels == nil && curDCM != nil' in pixels and 'if Self.captureFailure == nil { Self.captureFailure = reason }' in pixels,
      'a view with an image and no picture does not record why')
# The image and DICOM export of the 2D viewer is ViewerImageExporter.swift.
export = source_text('ViewerImageExporter')
image_export = export[export.index('func endImageSheet('):]
loop = image_export[image_export.index('DCMView.horosResetCaptureFailure()'):]
check(loop.find('if DCMView.horosCaptureFailure() != nil { return false }') < loop.find('representationOfImageReps'),
      'the image export encodes a capture before asking whether it failed')
check('if let reason = DCMView.horosCaptureFailure()' in image_export, 'the image export does not say that a capture failed')
dicom = export[export.index('func writeDICOM(format: Int32, name: String?, allViewers: Bool, to destination: String? = nil)'):]
dicom = dicom[:dicom.index('private static func sameText(')]
check(dicom.find('DCMView.horosResetCaptureFailure()') < dicom.find('getRawPixelsWidth('), 'the DICOM export does not start from no failure')
failed = dicom.find('let reason = DCMView.horosCaptureFailure()')
check(0 < failed < dicom.find('writeDCMFile(') and 'free(failed)' in dicom, 'the DICOM export writes the file of a failed capture')
told = export[export.index('private func filesToImport(of batch: SeriesExportBatch)'):]
check('reportCaptureFailure()' in told[:told.index('\n    }\n')] and export.count('GeneratedSeriesImport.process.add(filesToImport(of: batch)') == 2,
      'the DICOM exports do not say, once, that a capture failed')
# -copy: is DCMView+ROIEditing.swift's.
view = (root / 'Horos/Sources/DCMView+ROIEditing.swift').read_text()
copy = view[view.index('public dynamic func copy(_ sender: Any!)'):]
copy = copy[:copy.index('pb.setData(')]
check('DCMView.horosResetCaptureFailure()' in copy and 'if let reason = DCMView.horosCaptureFailure()' in copy and 'return' in copy,
      'the copy puts the picture of a failed capture on the pasteboard')

program = '''import Metal
import Foundation
func failure() -> NSError { NSError(domain: "test", code: 2) }
''' + helpers + '''
func check(_ ok: Bool, _ what: String) { if !ok { print("FAIL: " + what); exit(1) } }
guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { print("no Metal device"); exit(2) }
check(MetalReadback.storageMode.rawValue == EXPECTED, "the readback storage is \\(MetalReadback.storageMode.rawValue), not EXPECTED")
for mode in [MetalReadback.storageMode] {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 64, height: 48, mipmapped: false)
    descriptor.storageMode = mode; descriptor.usage = [.renderTarget, .shaderRead]
    guard let target = device.makeTexture(descriptor: descriptor) else { check(false, "no texture of storage \\(mode.rawValue)"); continue }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
    pass.colorAttachments[0].clearColor = MTLClearColorMake(1, 0.5, 0.25, 1)
    let command = queue.makeCommandBuffer()!
    command.makeRenderCommandEncoder(descriptor: pass)!.endEncoding()
    command.commit(); command.waitUntilCompleted()
    do { try MetalReadback.bringToCPU(target, queue: queue, failure: failure()) } catch { check(false, "bringToCPU threw for storage \\(mode.rawValue)") }
    do { try MetalReadback.bringToCPU(target, queue: nil, failure: failure()) } catch { check(false, "bringToCPU without a queue threw") }
    var bytes = [UInt8](repeating: 0, count: 64 * 48 * 4)
    target.getBytes(&bytes, bytesPerRow: 64 * 4, from: MTLRegionMake2D(0, 0, 64, 48), mipmapLevel: 0)
    for pixel in [0, 64 * 24 + 32, 64 * 48 - 1] {
        let bgra = Array(bytes[pixel * 4 ..< pixel * 4 + 4])
        check(bgra[0] == 64 && (bgra[1] == 127 || bgra[1] == 128) && bgra[2] == 255 && bgra[3] == 255,
              "storage \\(mode.rawValue) read back \\(bgra) at pixel \\(pixel)")
    }

    // A layer in the high half of each pixel's number and its label in the low one.
    let structures = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Uint, width: 64, height: 48, mipmapped: false)
    structures.storageMode = mode; structures.usage = .shaderWrite
    guard let hits = device.makeTexture(descriptor: structures) else { check(false, "no structure image of storage \\(mode.rawValue)"); continue }
    do {
        let library = try device.makeLibrary(source: """
            #include <metal_stdlib>
            using namespace metal;
            kernel void mark(texture2d<uint, access::write> hits [[texture(0)]], uint2 gid [[thread_position_in_grid]]) {
                hits.write(uint4((gid.y << 16) | (gid.x + 1)), gid);
            }
            """, options: nil)
        let pipeline = try device.makeComputePipelineState(function: library.makeFunction(name: "mark")!)
        let command = queue.makeCommandBuffer()!, encoder = command.makeComputeCommandEncoder()!
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(hits, index: 0)
        encoder.dispatchThreadgroups(MTLSize(width: 8, height: 6, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        encoder.endEncoding()
        command.commit(); command.waitUntilCompleted()
        try MetalReadback.bringToCPU(hits, queue: queue, failure: failure())
    } catch { check(false, "the structure image of storage \\(mode.rawValue): \\(error)") }
    var hit: UInt32 = 0
    hits.getBytes(&hit, bytesPerRow: 4, from: MTLRegionMake2D(40, 17, 1, 1), mipmapLevel: 0)
    check(hit == 17 << 16 | 41, "storage \\(mode.rawValue): the structure at a pixel read back \\(hit)")
}
print("ok")
'''
with tempfile.TemporaryDirectory(prefix='horos-readback-') as folder:
    # MTLStorageMode: shared 0, managed 1.
    source = Path(folder) / 'main.swift'
    source.write_text(program.replace('EXPECTED', '1'))
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-warnings-as-errors', '-target', 'x86_64-apple-macos26.0',
                            '-typecheck', str(source)], capture_output=True, text=True)
    check(built.returncode == 0, 'the readback helpers do not compile for x86_64:\n' + built.stderr[-1500:])
    for name, text in (('shared', program.replace('EXPECTED', '0')),
                       ('managed', program.replace('EXPECTED', '1').replace('#if arch(x86_64)', '#if true'))):
        source = Path(folder) / name / 'main.swift'
        source.parent.mkdir()
        source.write_text(text)
        binary = source.parent / 'readback'
        built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-target', 'arm64-apple-macos26.0', str(source), '-o', str(binary)],
                               capture_output=True, text=True)
        check(built.returncode == 0, f'{name}: the readback helpers do not compile:\n' + built.stderr[-1500:])
        if built.returncode != 0:
            continue
        ran = subprocess.run([str(binary)], capture_output=True, text=True)
        if ran.returncode == 2:
            print(f'{name}: skipped the readback itself: ' + ran.stdout.strip())
        else:
            check(ran.returncode == 0 and ran.stdout.strip().endswith('ok'), f'{name} readback: ' + (ran.stdout + ran.stderr).strip()[-800:])

if failures:
    for failure in failures:
        print(f'FAIL: {failure}')
    sys.exit(1)
print('ok: captures read back on every GPU, and a failed one writes nothing')
