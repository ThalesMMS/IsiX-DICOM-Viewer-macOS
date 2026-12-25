#!/usr/bin/env python3
"""The print of a 3D window puts an image on its page, or does not print.

Window3DController.print(_:) writes the page from the window's view. A 3D
view gives its rendering through nsimageQuicktime; the reformatting windows
(oblique MPR, CPR) answer with a 2D view, a DCMView, which has no such
method and gives what it shows through nsimage(_:), as its own print does.
A page written from neither would print an empty sheet, so print(_:) stops
before the print panel when no image could be written.

printedImage(of:) is taken from Window3DController.swift as it stands and
compiled with swiftc next to doubles of the views; the order in print(_:)
is read from the source. --source takes a Swift source of that type.
"""
import argparse
from pathlib import Path
import re
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from sources import source_path

parser = argparse.ArgumentParser()
parser.add_argument('--source', type=Path, default=source_path('Window3DController'))
args = parser.parse_args()
source = args.source.read_text(encoding='utf-8')

failures = []
start = source.find('    static func printedImage(of view: AnyObject?) -> NSImage? {')
if start < 0:
    print('FAIL: Window3DController has no printedImage(of:)', file=sys.stderr)
    sys.exit(1)
end = source.index('\n    }\n', start) + len('\n    }\n')
chooser = source[start:end]

body_start = source.index('    func print(_ sender: Any!) {')
body = source[body_start:source.index('\n    }\n', body_start)]
write_page = body[body.index('let tmpFolder = '):body.index('let pV = printView(')]
write_page = write_page.replace('NSSound.beep()', '').replace('return\n', 'return nil\n')
context = body[body.index('let context ='):body.index('printOperation.runModal')]
assert 'contextInfo: context)' in body
finish = source[source.index('private nonisolated func printOperationDidRun('):]
finish = finish[finish.index('guard let info'):finish.index('\n    }\n')]
choice = body.find('Self.printedImage(of:')
operation = body.find('NSPrintOperation(view:')
if choice < 0 or operation < 0 or choice > operation:
    failures.append('print(_:) does not take the page image from printedImage(of:) before it makes the print operation')
elif not re.search(r'guard let image = Self\.printedImage\(of:.*?\belse \{[^}]*\breturn\b', body[choice - 20:operation], re.S):
    failures.append('print(_:) does not stop before the print operation when no page image could be written')

code = r'''
import AppKit
func picture(_ side: CGFloat) -> NSImage { NSImage(size: NSSize(width: side, height: side)) }
class DCMView: NSView {
    var asked: [Bool] = []
    func nsimage(_ originalSize: Bool) -> NSImage! { asked.append(originalSize); return picture(2) }
}
final class RenderingView: NSView {
    @objc func nsimageQuicktime() -> NSImage! { picture(3) }
}
final class RenderingDCMView: DCMView {
    @objc func nsimageQuicktime() -> NSImage! { picture(4) }
}
final class Page: NSView {
    var colour = NSColor.red
    @objc func nsimageQuicktime() -> NSImage! {
        let fill = colour
        return NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
            fill.setFill()
            rect.fill()
            return true
        }
    }
}
enum Window3DController {
''' + chooser + r'''
    static func spool(view: () -> NSView) -> (String, UnsafeMutableRawPointer)? {
        ''' + write_page + context + r'''
        return (page, context)
    }
    static func discard(_ info: UnsafeMutableRawPointer?) {
        ''' + finish + r'''
    }
}
MainActor.assumeIsolated {
    var failures: [String] = []
    let reformatting = DCMView()
    if Window3DController.printedImage(of: reformatting)?.size.width != 2 || reformatting.asked != [false] {
        failures.append("a DCMView gives what it shows (nsimage(false)); asked \(reformatting.asked)")
    }
    if Window3DController.printedImage(of: RenderingView())?.size.width != 3 {
        failures.append("a 3D view gives its rendering (nsimageQuicktime)")
    }
    let both = RenderingDCMView()
    if Window3DController.printedImage(of: both)?.size.width != 4 || !both.asked.isEmpty {
        failures.append("a view with nsimageQuicktime is asked for its rendering first")
    }
    if Window3DController.printedImage(of: NSView()) != nil || Window3DController.printedImage(of: nil) != nil {
        failures.append("a view that gives no image, or none, gives nil")
    }
    for order in [[0, 1], [1, 0]] {
        let jobs = [NSColor.red, NSColor.blue].map { colour in
            let view = Page()
            view.colour = colour
            return Window3DController.spool { view }!
        }
        precondition(jobs[0].0 != jobs[1].0)
        for i in order {
            let (file, token) = jobs[i]
            let view = NSImageView(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
            view.image = NSImage(contentsOfFile: file)!
            let pdf = view.dataWithPDF(inside: view.bounds)
            let page = CGPDFDocument(CGDataProvider(data: pdf as CFData)!)!.page(at: 1)!
            let output = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 128,
                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            output.drawPDFPage(page)
            let center = output.data!.assumingMemoryBound(to: UInt8.self) + 128 * 16 + 4 * 16
            precondition(center[2 * i] > 200 && center[2 - 2 * i] < 50)
            Window3DController.discard(token)
            precondition(!FileManager.default.fileExists(atPath: (file as NSString).deletingLastPathComponent))
        }
    }
    for failure in failures { FileHandle.standardError.write(("FAIL: " + failure + "\n").data(using: .utf8)!) }
    exit(failures.isEmpty ? 0 : 1)
}
'''
with tempfile.TemporaryDirectory(prefix='horos-print-3d-page-image-') as temporary:
    folder = Path(temporary)
    (folder/'main.swift').write_text(code, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', str(source_path('PrintSelection')), str(folder/'main.swift'), '-o', str(folder/'check')],
                           capture_output=True, text=True, timeout=180)
    if built.returncode != 0:
        print(built.stderr[-3000:], file=sys.stderr)
        sys.exit(1)
    ran = subprocess.run([str(folder/'check')], capture_output=True, text=True, timeout=30)
    if ran.returncode != 0:
        failures.append(ran.stderr.strip() or f'the check exited with {ran.returncode}')

if failures:
    for failure in failures:
        print('FAIL:', failure, file=sys.stderr)
    sys.exit(1)
print('PASS: the print of a 3D window takes the rendering of a 3D view or what a DCMView shows, '
      'and does not open the print panel for an empty page')
