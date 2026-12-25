#!/usr/bin/env python3
"""A picture of a 3D or reconstruction window that could not be saved is told, and leaves the file there was.

The 3D MPR, the curved MPR, the orthogonal MPR, volume rendering, surface
rendering, the endoscopy and the volume of an ROI wrote the picture themselves
and dropped the error: the panel closed as if the file were there, and the
app went on to open it. Volume and surface rendering, and the 3D MPR, wrote a
TIFF over the file there was, which a full disk left cut short.

PictureFileExport.swift is compiled as it stands, with stand-ins of the alert
and of what opens a file. Through it, in JPEG and in TIFF:
- a picture is written, read back with its size, and opened when asked;
- a folder that does not exist or refuses the file, and a picture there is
  not, that is empty or cannot be captured, show one alert with a reason and
  open nothing;
- the file that was at the destination stays as it was after each failure,
  and is replaced by a picture that is written.

The seven windows end their panels in it, and none writes a file by itself.

    python3 tests/test-picture-file-export.py
"""
import re
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the compiler

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / 'Horos/Sources'
failures = []


def member(text, signature):
    """What `signature` begins, up to its closing brace; nothing when it is not there."""
    at = text.find(signature)
    if at < 0:
        return ''
    depth = 0
    for index in range(text.index('{', at), len(text)):
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        if depth == 0:
            return text[at:index + 1]
    raise ValueError(signature)


for name, formats in (('MPRController', 'JPEG TIFF'), ('CPRController', 'JPEG TIFF'), ('OrthogonalMPRViewer', 'JPEG'),
                      ('VRController+Export', 'JPEG TIFF'), ('SRController+Points', 'JPEG TIFF'), ('EndoscopyMPRView', 'JPEG'),
                      ('ROIVolumeView', 'JPEG')):
    source = (SOURCES / f'{name}.swift').read_text(encoding='utf-8')
    for kind in formats.split():
        body = re.sub(r'\s+', ' ', member(source, f'func export{kind}(_ sender: Any'))
        if body.count(f'as: .{kind.lower()}, to: url, opensFile: ') != 1 or 'PictureFileExport.save(' not in body:
            failures.append(f'{name}: export{kind}: does not save through PictureFileExport')
        if '.write(' in body or 'NSWorkspace' in body:
            failures.append(f'{name}: export{kind}: writes or opens the file by itself')

STAND_IN = r'''
import Foundation

@MainActor enum Told { static var alerts: [String] = [], opened: [URL] = [] }
enum HorosAlertPanel {
    @MainActor static func run(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) {
        Told.alerts.append(message)
    }
}
@MainActor final class NSWorkspace {
    static let shared = NSWorkspace()
    func open(_ url: URL) { Told.opened.append(url) }
}
func onMainRunLoop(_ body: @escaping @MainActor @Sendable () -> Void) { MainActor.assumeIsolated(body) }
'''

MAIN = r'''
import AppKit

@MainActor func run() throws -> Bool {
    var failed = false
    func check(_ condition: Bool, _ what: String) { if !condition { failed = true; print("FAIL: " + what) } }
    let files = FileManager.default, root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)

    let pixels = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 16, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
                                  isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 96, bitsPerPixel: 24)!
    memset(pixels.bitmapData!, 90, 96 * 16)
    let picture = NSImage(size: NSSize(width: 32, height: 16))
    picture.addRepresentation(pixels)

    let refusing = root.appendingPathComponent("refusing", isDirectory: true)
    try files.createDirectory(at: refusing, withIntermediateDirectories: true)
    let former = Data("the picture of before".utf8)

    for (format, name, type) in [(PictureFileExport.Format.jpeg, "picture.jpg", "public.jpeg"), (.tiff, "picture.tif", "public.tiff")] {
        // Written, over a file or not, and opened only when asked.
        let url = root.appendingPathComponent(name)
        for (opensFile, isThere) in [(false, false), (true, true)] {
            if isThere { try former.write(to: url) }
            (Told.alerts, Told.opened) = ([], [])
            PictureFileExport.save(picture, as: format, to: url, opensFile: opensFile)
            let written = CGImageSourceCreateWithURL(url as CFURL, nil), image = written.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
            check(written.flatMap(CGImageSourceGetType) as String? == type && image?.width == 32 && image?.height == 16, "\(name): not the picture, over \(isThere ? "a file" : "nothing")")
            check(Told.alerts.isEmpty && Told.opened == (opensFile ? [url] : []), "\(name): a picture written gives \(Told.alerts) and opens \(Told.opened)")
        }

        // Not written: the alert, nothing opened, and the former file there.
        let kept = refusing.appendingPathComponent(name)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: refusing.path)
        try former.write(to: kept)
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: refusing.path)
        try former.write(to: url)
        let nowhere = root.appendingPathComponent("gone").appendingPathComponent(name)
        for (what, image, destination) in [("a folder without permission", picture, kept), ("a folder that is gone", picture, nowhere),
                                           ("no picture", nil, url), ("an empty picture", NSImage(), url),
                                           ("a picture that was not captured", NSImage(size: NSSize(width: 32, height: 16)), url)] as [(String, NSImage?, URL)] {
            (Told.alerts, Told.opened) = ([], [])
            PictureFileExport.save(image, as: format, to: destination, opensFile: true)
            let parts = Told.alerts.first?.components(separatedBy: "\n\n") ?? []
            check(Told.alerts.count == 1 && parts.count == 2 && parts[0] == "Failed to export this file." && !parts[1].isEmpty, "\(name), \(what): the user is told \(Told.alerts)")
            check(Told.opened.isEmpty, "\(name), \(what): a file that was not written is opened")
            check(destination == nowhere || (try? Data(contentsOf: destination)) == former, "\(name), \(what): the file there was is no longer whole")
        }
        check(try files.contentsOfDirectory(atPath: refusing.path).allSatisfy { $0.hasPrefix("picture.") }, "\(name): a failure leaves a piece of a file behind")
    }
    try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: refusing.path)
    return !failed
}
exit(try MainActor.assumeIsolated { try run() } ? 0 : 1)
'''

with tempfile.TemporaryDirectory(prefix='horos-picture-file-') as folder:
    folder = Path(folder)
    (folder / 'StandIn.swift').write_text(STAND_IN)
    (folder / 'main.swift').write_text(MAIN)
    (folder / 'files').mkdir()
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-suppress-warnings', '-target', 'arm64-apple-macos15.0', str(SOURCES / 'PictureFileExport.swift'),
                    str(folder / 'StandIn.swift'), str(folder / 'main.swift'), '-o', str(folder / 'probe')], check=True)
    ran = subprocess.run([str(folder / 'probe'), str(folder / 'files'), '-AppleLanguages', '(en)'], capture_output=True, text=True, timeout=60)
    failures += [line[6:] for line in ran.stdout.splitlines() if line.startswith('FAIL: ')]
    if ran.returncode and not failures:
        failures.append(f'the probe ended with {ran.returncode}: ' + ran.stderr[-1000:])

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print('PASS: a picture of the 3D and reconstruction windows is saved whole, or the user is told and the file there was stays')
