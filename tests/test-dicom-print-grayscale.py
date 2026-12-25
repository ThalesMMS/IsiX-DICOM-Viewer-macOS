#!/usr/bin/env python3
"""The grays of a DICOM print, and the memory a job takes to write its images.

The capture of the viewer is converted to grayscale as the application does it,
and the film images are written by the application's own methods, with a stand-in
viewer and an exporter that writes the pixels alone. A film image that was not
edited in the preview has the pixels it always had, those of the conversion of
the capture. Jobs of 20 and 60 images of 2000 by 2000 reach the same peak of
memory: the pictures stay in files, and the copies each conversion leaves go
before the next image. They added 74 MB for each image of the job. The pixels
are those a TIFF of the capture gives, which is how they were read.
"""
from pathlib import Path
import re,subprocess,tempfile
import isix_modules
from sources import source_text
root=Path(__file__).resolve().parent.parent
# AYNSImageToDicom is Swift: the method is compiled as it is in the app.
source=source_text('AYNSImageToDicom')
start=source.index('    func _convertRGB(toGrayscale image: NSImage!) -> rawData {',source.index('public final class AYNSImageToDicom'))
end=source.find('\n    //********',start)
method=source[start:end]
begin=source.index('private func ayBitmap(')
bitmap=source[begin:source.index('\n}\n',begin)+3]
program=r'''
import AppKit
BITMAP
struct rawData { var bytesWritten = 0, height = 0, width = 0 }
final class Converter: NSObject {
 var m_ImageDataBytes: NSMutableData?
 func data() -> NSData? { return m_ImageDataBytes }
METHOD
}
func check(_ v: Bool, _ what: String) { if !v { print("failed: " + what); exit(1) } }
for channels in 3...4 {
 let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:64,pixelsHigh:32,bitsPerSample:8,samplesPerPixel:channels,hasAlpha:channels==4,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:64*channels+16,bitsPerPixel:channels*8)!
 for y in 0..<32 { for x in 0..<64 { var pixel:[Int]=[40,100,180,255]; rep.setPixel(&pixel,atX:x,y:y) } }
 let image=NSImage(size:NSMakeSize(32,16));image.addRepresentation(rep)
 let converter=Converter();let raw=converter._convertRGB(toGrayscale:image)
 check(raw.width==64 && raw.height==32 && raw.bytesWritten==2048, "raw.width==64 && raw.height==32 && raw.bytesWritten==2048")
 let bytes=converter.data()!.bytes.assumingMemoryBound(to:UInt8.self)
 for i in 0..<2048 { check(bytes[i]==91, "bytes[i]==91") }
}
print("PASS: RGB/RGBA, row padding, grayscale weights and pixel dimensions independent of logical image size")
'''.replace('METHOD',method).replace('BITMAP',bitmap)
def piece(start,end):
 begin=source.index(start);return source[begin:source.index(end,begin)]
job=(piece('    @objc(_createDicomImageWithViewer:','\n    //********')+piece('    @objc(writePreviewImages:','\n    //********')+method).replace('    private func ','    func ')
job=re.sub(r'(?m)^    @objc\(.*\)\n','',job)
job_program=r'''
import AppKit
import IsiXDICOMNetwork
BITMAP
struct rawData { var bytesWritten = 0, height = 0, width = 0 }
let annotNone = 0, annotFull = 3
let HorosObjCExceptionKey = "HorosObjCException"
enum HorosObjCException { static func perform(_ block: () -> Void) throws { block() } }
enum LogText { static func error(_ error: any Error) -> String { "\(error)" } }
final class DicomImage: NSObject { @objc let completePath = "/source.dcm" }
final class ImageView {
 var annotationType: Int32 = 2, picture: (Int32) -> NSImage = { _ in NSImage() }
 func display() {}
 func nsimage() -> NSImage! { picture(annotationType) }
 func imageObj() -> DicomImage? { DicomImage() }
}
final class ViewerController { let view = ImageView(); func imageView() -> ImageView! { view } }
/// Writes the source it was given, the size and the pixels; of a large image, only its first row.
final class DICOMExport {
 var source = "", width = 0, height = 0, data: UnsafeMutablePointer<UInt8>?
 func setSourceFile(_ path: String!) { source = path }
 func setPixelData(_ data: UnsafeMutablePointer<UInt8>!, samplesPerPixel: Int32, bitsPerSample: Int32, width: Int, height: Int) -> Int { (self.data, self.width, self.height) = (data, width, height); return samplesPerPixel == 1 ? 0 : 1 }
 func writeDCMFile(_ path: String!) -> String! {
  guard let data else { return nil }
  try! (Data([UInt8(width & 255), UInt8(height & 255)]) + Data(bytes: data, count: width * (width > 1000 ? 1 : height))).write(to: URL(fileURLWithPath: path)); return path
 }
}
@MainActor final class Converter: NSObject {
 var m_ImageDataBytes: NSMutableData?, prepareForDCMTK = true, captures: DICOMPrintCaptures?
 var previewImages: NSMutableArray! = NSMutableArray(), annotatedPreviewImages: NSMutableArray! = NSMutableArray()
 func _convertImage(toBitmap image: NSImage!) -> rawData { rawData() }
 func _getAnnotationDictionary(_ viewer: ViewerController!) -> NSDictionary! { nil }
 func _writeDICOMHeaderAndData(_ dictionary: NSDictionary!, destinationPath: String!, imageData: NSImage!, colorPrint: Bool) -> String! { nil }
JOB
}
func ayLong(_ value: Double) -> Int { Int(value) }
func check(_ v: Bool, _ what: String) { if !v { print("failed: " + what); exit(1) } }
/// A view with a black surround and a gradient of colours in the middle; `seed` makes each one another.
@MainActor func view(_ width: Int, _ height: Int, seed: Int) -> NSImage {
 let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .calibratedRGB, bytesPerRow: width * 3, bitsPerPixel: 24)!
 let data = rep.bitmapData!
 memset(data, 0, width * height * 3)
 for y in height / 4..<height * 3 / 4 { for x in width / 4..<width * 3 / 4 { for c in 0..<3 { data[(y * width + x) * 3 + c] = UInt8(truncatingIfNeeded: x * (c + 1) + y * 5 + seed * 11) } } }
 let image = NSImage(); image.addRepresentation(rep); return image
}
func peak() -> UInt64 {
 var usage = rusage_info_v4()
 withUnsafeMutablePointer(to: &usage) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { _ = proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }
 return usage.ri_lifetime_max_phys_footprint >> 20
}
MainActor.assumeIsolated {
let folder = CommandLine.arguments[1], count = Int(CommandLine.arguments[2])!, side = Int(CommandLine.arguments[3])!
let viewer = ViewerController(), converter = Converter()
converter.captures = try! DICOMPrintCaptures(directory: URL(fileURLWithPath: folder).appendingPathComponent("preview"))
let height = side - 1
/// The film image the conversion of a view gives, as the exporter writes it.
@MainActor func film(_ image: NSImage) -> Data { let raw = converter._convertRGB(toGrayscale: image); return Data([UInt8(raw.width & 255), UInt8(raw.height & 255)]) + Data(bytes: converter.m_ImageDataBytes!.bytes, count: raw.width * raw.height) }
var files: [String] = []
for index in 0..<count { autoreleasepool {
 viewer.view.picture = { view(side, height, seed: index + 100 * Int($0)) }
 files.append(converter._createDicomImage(with: viewer, toDestinationPath: folder, asColorPrint: false, withAnnotations: false))
} }
check(viewer.view.annotationType == 2 && files.count == count && converter.captures!.count == count && converter.previewImages.count == 0, "the images are captured, and none is held in memory")
check(converter.captures!.hadColor, "the captures had color")
var edits = DICOMPrintEdits(imageCount: count, annotated: false)
if side < 100 {
 func file(_ path: String) -> Data { try! Data(contentsOf: URL(fileURLWithPath: path)) }
 edits[1].annotations = true; edits[2].quarterTurns = 2
 let written = converter.writeCaptures(edits, sourceFiles: files, destinationPath: folder)!
 check(written.count == count && written[0] == files[0] && written[3] == files[3] && Set(written).count == count, "an image that was not edited is printed from its first file: \(written)")
 for index in [0, 3] { check(file(written[index]) == film(view(side, height, seed: index)), "the film image has the pixels of the conversion of the capture") }
 check(file(written[1]) == film(view(side, height, seed: 1 + 200)), "so has the one with annotations, those of the viewer's level")
 check(file(written[2]).dropFirst(2) == Data(film(view(side, height, seed: 2)).dropFirst(2).reversed()), "and the one turned upside down")
 for index in 0..<count { for annotated in [false, true] {
  let shown = DICOMPrintPreview.picture(from: converter.captures!)(index, annotated)!
  check(film(shown) == film(view(side, height, seed: index + (annotated ? 200 : 0))), "the preview shows the grays of the film image")
 } }
 for image in [view(side, height, seed: 5), DICOMPrintPreview.render(view(side, height, seed: 6), zoom: 0.7, quarterTurns: 1)] {
  let tiff = NSImage(); tiff.addRepresentation(NSBitmapImageRep(data: image.tiffRepresentation!)!)
  check(film(image) == film(tiff), "the pixels are those of a TIFF of the image")
 }
 // With the annotations of the viewer: the first file has them. A viewer without any keeps the full ones aside.
 for (level, annotated) in [(1, true), (2, true), (3, true), (0, false)] as [(Int32, Bool)] {
  converter.captures = try! DICOMPrintCaptures(directory: URL(fileURLWithPath: folder).appendingPathComponent("preview \(level)"))
  viewer.view.annotationType = level
  viewer.view.picture = { view(side, height, seed: 100 * Int($0)) }
  let first = converter._createDicomImage(with: viewer, toDestinationPath: folder, asColorPrint: false, withAnnotations: annotated)!
  let kept = level == 0 ? 3 : level
  check(viewer.view.annotationType == level && file(first) == film(view(side, height, seed: annotated ? 100 * Int(level) : 0)), "the film image has the annotations of level \(level)")
  check(try! converter.captures!.capture(at: 0, annotated: true).pixels == film(view(side, height, seed: 100 * Int(kept))).dropFirst(2), "level \(level) keeps the annotations of level \(kept)")
  check(try! converter.captures!.capture(at: 0, annotated: false).pixels == film(view(side, height, seed: 0)).dropFirst(2), "and the image without them")
  check(converter.writeCaptures(DICOMPrintEdits(imageCount: 1, annotated: annotated), sourceFiles: [first], destinationPath: folder)! == [first], "and is printed from that file")
 }
 viewer.view.annotationType = 2
 // Without files, the pictures are whole in the two arrays, and written from there.
 converter.captures = nil
 viewer.view.picture = { view(side, height, seed: Int($0)) }
 let single = converter._createDicomImage(with: viewer, toDestinationPath: folder, asColorPrint: false, withAnnotations: false)!
 check(converter.previewImages.count == 1 && converter.annotatedPreviewImages.count == 1, "the arrays have the pictures of a job without files")
 let again = converter.writePreviewImages(converter.annotatedPreviewImages, sourceFiles: [single] as NSArray, destinationPath: folder)!
 check(again.count == 1 && file(again[0] as! String) == film(view(side, height, seed: 2)), "and are written from them")
 print("PASS: the film images have the pixels of the conversion, edited or not, and the preview shows them")
} else {
 let preview = DICOMPrintPreview(captures: converter.captures!, annotated: false, columns: 5, rows: 4, filmSize: "14INX17IN", landscape: false)
 _ = preview
 for index in 0..<count { edits[index].annotations = true }
 check(converter.writeCaptures(edits, sourceFiles: files, destinationPath: folder)?.count == count, "the edited images are written")
 let one = view(side, height, seed: 1)
 check(converter.writePreviewImages(Array(repeating: one, count: count) as NSArray, sourceFiles: files as NSArray, destinationPath: folder)?.count == count, "the images of an array are written")
 print(peak())
}
}
'''.replace('JOB',job).replace('BITMAP',bitmap)
with tempfile.TemporaryDirectory(prefix='horos-print-gray-') as directory:
 p=Path(directory);(p/'main.swift').write_text(program)
 subprocess.run(['xcrun','swiftc','-sanitize=address',str(p/'main.swift'),'-o',str(p/'test')],check=True)
 subprocess.run([str(p/'test')],check=True)
 (p/'job').mkdir();(p/'job/main.swift').write_text(job_program)
 subprocess.run(['xcrun','swiftc','-O',str(root/'Horos/Sources/DICOMPrintPreview.swift'),str(p/'job/main.swift'),
                 *isix_modules.module_flags('IsiXDICOMNetwork',p/'modules'),'-o',str(p/'job/test')],check=True)
 subprocess.run([str(p/'job/test'),str(p/'job/small'),'4','33'],check=True)
 peaks=[int(subprocess.run([str(p/'job/test'),str(p/'job'/count),count,'2000'],check=True,capture_output=True,text=True).stdout.split()[-1]) for count in ('20','60')]
 assert peaks[1]-peaks[0]<100,'the peak of memory grows with the images of the job: %d MB with 20, %d MB with 60'%tuple(peaks)
print('PASS: a job of 60 images of 2000 by 2000 peaks at %d MB, one of 20 at %d MB'%(peaks[1],peaks[0]))
