#!/usr/bin/env python3
"""The pictures of the DICOM print preview, and what its window does with them.

The rendering keeps the pixels of an image that is not zoomed nor turned. The
window reads the pictures of a job from its files: it holds those of the page on
screen, no larger than their tiles, and tells what the user wants of each image.
The buttons are clicked as the user does, in a window that is not shown.

A film is gray: a capture with color is known as such, and the window says so. It
does not of a gray one, nor of the few levels a conversion can leave between the
channels. The print window offers no color option in any copy of its nib.

The preview opens with the annotations of the viewer on every image, or without
them when the viewer shows none. One click sets all the images, Reset image goes
back to how the preview opened, and a line tells when no image has annotations.
"""
from pathlib import Path
import subprocess
import tempfile
import isix_modules
root=Path(__file__).resolve().parent.parent
program=r'''
import AppKit
import IsiXDICOMNetwork
// The code under test is the main actor's.
MainActor.assumeIsolated {
setbuf(stdout,nil)
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 256, bitsPerPixel: 32)!
for y in 0..<32 { for x in 0..<64 {
 let value = CGFloat((y < 16 ? 40 : 120) + (x < 32 ? 0 : 60)) / 255
 bitmap.setColor(NSColor(deviceRed: value, green: value, blue: value, alpha: 1), atX: x, y: y)
} }
let source = NSImage(size: NSSize(width: 64, height: 32)); source.addRepresentation(bitmap)
let before = Array(UnsafeBufferPointer(start: bitmap.bitmapData!, count: bitmap.bytesPerRow * bitmap.pixelsHigh))
@MainActor func pixels(_ image: NSImage) -> NSBitmapImageRep { NSBitmapImageRep(data: image.tiffRepresentation!)! }
@MainActor func level(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> Int { var pixel = [UInt](repeating: 0, count: 4); rep.getPixel(&pixel, atX: x, y: y); return Int(pixel[0]) }
let identity = pixels(DICOMPrintPreview.render(source, zoom: 1, quarterTurns: 0))
for y in 0..<32 { for x in 0..<64 { precondition(abs(level(identity,x,y)-level(bitmap,x,y)) <= 1) } }
let turned = pixels(DICOMPrintPreview.render(source, zoom: 1, quarterTurns: 2))
for (x,y) in [(8,8),(48,8),(8,24),(48,24)] { precondition(abs(level(turned,x,y)-level(bitmap,63-x,31-y)) <= 1) }
let odd = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 65, pixelsHigh: 33, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 260, bitsPerPixel: 32)!
for y in 0..<33 { for x in 0..<65 { let v = CGFloat((x * 13 + y * 7) % 256) / 255; odd.setColor(NSColor(deviceRed: v, green: v, blue: v, alpha: 1), atX: x, y: y) } }
let oddImage = NSImage(size: NSSize(width: 65, height: 33)); oddImage.addRepresentation(odd)
let oddTurned = pixels(DICOMPrintPreview.render(oddImage, zoom: 1, quarterTurns: 2))
for y in 0..<33 { for x in 0..<65 { precondition(level(oddTurned,x,y) == level(odd,64-x,32-y)) } }
let zoomed = pixels(DICOMPrintPreview.render(source, zoom: 0.5, quarterTurns: 0))
precondition(level(zoomed,1,1) == 0)
precondition(zoomed.pixelsWide == 64 && zoomed.pixelsHigh == 32)
let invalid = pixels(DICOMPrintPreview.render(source, zoom: .nan, quarterTurns: 4))
precondition(abs(level(invalid,8,8)-level(bitmap,8,8)) <= 1)
precondition(before == Array(UnsafeBufferPointer(start: bitmap.bitmapData!, count: before.count)))
precondition(abs(DICOMPrintPreview.filmAspectRatio("14INX17IN", landscape: false) - 14.0/17.0) < 0.00001)
precondition(abs(DICOMPrintPreview.filmAspectRatio("8_5INX11IN", landscape: true) - 11.0/8.5) < 0.00001)
precondition(abs(DICOMPrintPreview.filmAspectRatio("A4", landscape: false) - 1/sqrt(2)) < 0.00001)
let large = DICOMPrintPreview.reduced(oddImage, width: 13, height: 400)
precondition(large.size == NSSize(width: 13, height: 6) && DICOMPrintPreview.reduced(oddImage, width: 65, height: 33) === oddImage)
WINDOW
COLOR
print("PASS: exact identity pixels, rotation, zoom canvas, invalid-value handling, unchanged source and film aspect ratios")
}
'''
window=r'''
_ = NSApplication.shared
let job = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("preview")
// Seven images of 64 by 32, four a page: each has a level of its own in every pixel, 100 more with annotations.
var captures = try! DICOMPrintCaptures(directory: job)
for index in 0..<7 {
 func capture(_ level: Int) -> DICOMPrintCapture { DICOMPrintCapture(width: 64, height: 32, pixels: Data((0..<2048).map { UInt8($0 == 0 ? 0 : level + $0 % 7) }))! }
 try! captures.append(plain: capture(10 * index + 20), annotated: capture(10 * index + 120), color: false)
}
let window = { () -> NSWindow in NSApp.windows.first { $0.title == "DICOM Print Preview" }! }
@MainActor func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
@MainActor func button(_ title: String) -> NSButton { views(window().contentView!).compactMap { $0 as? NSButton }.first { $0.title == title }! }
@MainActor func tiles() -> [NSButton] { views(window().contentView!).compactMap { $0 as? NSButton }.filter { $0.image != nil && $0.action == Selector(("selectTile:")) }.sorted { $0.tag < $1.tag } }
@MainActor func shown() -> [Int] { tiles().map { level(pixels($0.image!), 7, 3) } }
@MainActor func texts() -> String { views(window().contentView!).compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: "\n") }
let preview = DICOMPrintPreview(captures: captures, annotated: false, columns: 2, rows: 2, filmSize: "14INX17IN", landscape: false)
let place = (3 * 64 + 7) % 7
precondition(shown() == (0..<4).map { 10 * $0 + 20 + place }, "the first page: \(shown())")
for tile in tiles() {
 let picture = pixels(tile.image!), printed = try! captures.capture(at: tile.tag, annotated: false)
 for y in 0..<32 { for x in 0..<64 { precondition(level(picture, x, y) == Int(printed.pixels[y * 64 + x])) } }
}
button("Next page").performClick(nil)
precondition(shown() == (4..<7).map { 10 * $0 + 20 + place }, "the second page: \(shown())")
button("Annotations").performClick(nil)
precondition(shown() == [160 + place, 70 + place, 80 + place] && preview.edits[4].annotations && !preview.edits.isUnedited(4), "annotations of the fifth image: \(shown())")
tiles()[1].performClick(nil)
button("Rotate 90°").performClick(nil)
precondition(preview.edits[5].quarterTurns == 1 && !preview.edits[5].annotations && preview.edits[4].quarterTurns == 0)
button("Reset image").performClick(nil)
precondition(preview.edits.isUnedited(5) && !preview.edits.isUnedited(4))
button("Previous page").performClick(nil)
precondition(shown() == (0..<4).map { 10 * $0 + 20 + place }, "the first page again: \(shown())")
// The viewer shows annotations: they are on for all the images.
let warning = "No image has annotations: the film will show no side letters, patient data or measurements."
let all = "Annotations on all images"
precondition(button(all).state == .mixed && !texts().contains(warning), "one image of seven has annotations")
window().title = "closed"
let annotated = DICOMPrintPreview(captures: captures, annotated: true, columns: 2, rows: 2, filmSize: "14INX17IN", landscape: false)
let on = (0..<4).map { 10 * $0 + 120 + place }, off = (0..<4).map { 10 * $0 + 20 + place }
precondition(shown() == on && (0..<7).allSatisfy { annotated.edits.isUnedited($0) && annotated.edits[$0].annotations }, "every image opens with annotations: \(shown())")
precondition(button("Annotations").state == .on && button(all).state == .on && !texts().contains(warning))
button("Annotations").performClick(nil)
precondition(shown() == [off[0]] + on[1...] && button(all).state == .mixed && !texts().contains(warning), "one image without them: \(shown())")
button("Reset image").performClick(nil)
precondition(shown() == on && button(all).state == .on, "Reset image brings them back: \(shown())")
tiles()[2].performClick(nil); button("Rotate 90°").performClick(nil)
button(all).performClick(nil)
precondition(shown()[0] == off[0] && annotated.edits.annotatedCount == 0 && annotated.edits[2].quarterTurns == 1, "none of the images has them: \(shown())")
precondition(button(all).state == .off && button("Annotations").state == .off && texts().contains(warning), "and the window says so: \(texts())")
button("Annotations").performClick(nil)
precondition(annotated.edits.annotatedCount == 1 && button(all).state == .mixed && !texts().contains(warning))
button(all).performClick(nil)
precondition(shown()[0] == on[0] && annotated.edits.annotatedCount == 7 && button(all).state == .on, "all the images have them again: \(shown())")
window().title = "closed"
let bare = DICOMPrintPreview(captures: captures, annotated: false, columns: 2, rows: 2, filmSize: "14INX17IN", landscape: false)
precondition(shown() == off && button(all).state == .off && texts().contains(warning) && bare.edits.annotatedCount == 0, "a viewer without annotations opens without them")
print("PASS: the annotations of the viewer are on every image, set for all at once, and back with Reset image")
print("PASS: the window shows the pictures the files of the job hold, page by page, and keeps what the user did to each image")
'''
color=r'''
@MainActor func view(_ red: Int, _ green: Int, _ blue: Int) -> NSImage {
 let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 21, pixelsHigh: 9, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .calibratedRGB, bytesPerRow: 63, bitsPerPixel: 24)!
 memset(rep.bitmapData!, 90, 63 * 9)
 // The last pixel alone.
 for (sample, value) in [red, green, blue].enumerated() { rep.bitmapData![63 * 9 - 3 + sample] = UInt8(value) }
 let image = NSImage(); image.addRepresentation(rep); return image
}
precondition(DICOMPrintPreview.hasColor(view(200, 90, 90)) && DICOMPrintPreview.hasColor(view(90, 90, 80)))
precondition(!DICOMPrintPreview.hasColor(view(90, 90, 90)) && !DICOMPrintPreview.hasColor(view(200, 202, 199)) && !DICOMPrintPreview.hasColor(nil))
precondition(!texts().contains("grayscale"), "a gray job says nothing of color: \(texts())")
window().title = "closed"
var colored = try! DICOMPrintCaptures(directory: job)
for index in 0..<2 { let gray = DICOMPrintCapture(width: 2, height: 2, pixels: Data(count: 4))!; try! colored.append(plain: gray, annotated: gray, color: index == 0) }
let coloredPreview = DICOMPrintPreview(captures: colored, annotated: true, columns: 1, rows: 1, filmSize: "A4", landscape: false)
precondition(texts().contains("Some images are in color: the film is printed in grayscale."), "a job with an image in color says it: \(texts())")
_ = coloredPreview
print("PASS: an image with color is told from a gray one, and the window says that the film is gray only then")
'''
program=program.replace('WINDOW',window).replace('COLOR',color)
nibs=sorted((root/'Horos/Resources').glob('*.lproj/AYDicomPrint.xib'))
assert len(nibs)==9,nibs
for nib in nibs:
 assert 'keyPath="selection.colorPrint"' not in nib.read_text(encoding='utf-8'),str(nib)+' offers a color print, which the job does not do'
with tempfile.TemporaryDirectory(prefix='horos-print-preview-') as directory:
 p=Path(directory);(p/'main.swift').write_text(program)
 subprocess.run(['xcrun','swiftc','-swift-version','6','-sanitize=address',str(root/'Horos/Sources/DICOMPrintPreview.swift'),str(p/'main.swift'),
                 *isix_modules.module_flags('IsiXDICOMNetwork',p/'modules'),'-o',str(p/'test')],check=True)
 subprocess.run([str(p/'test'),str(p)],check=True)
