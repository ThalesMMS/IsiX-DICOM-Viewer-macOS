#!/usr/bin/env python3
"""A link in the incoming folder never moves nor deletes what it points at.

Every way out of the incoming scan moves the entry it is given, keeps it aside
or deletes it. The scan used to resolve a link first and hand on the target, so
a link to a file that was not DICOM deleted the file, and a link to a folder
deleted the folder. `IncomingLinkEntry.takeIn` now replaces a link at the door
by a copy of the file it points at, and removes a link to anything else.

The type is compiled from the app's source with what it reads, and run on a
temporary incoming folder with links to a file, a folder, a device, nothing, an
unreadable file, a file locked in the Finder, one under a deny-delete ACL, a
file whose extension the link's name lacks, header and image pairs whose
halves are links, a Finder alias, and a link that is not followed. Every target must be where it was, with the bytes it had.
The scan's own source must take links in before anything else touches an entry,
follow only links at the top of the folder (archives expand into folders of it,
under names that do not always say so), and no longer resolve links itself.
"""
from pathlib import Path
import os
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
failures = []
sources = [root / 'Horos/Sources/IncomingLinkEntry.swift',
           root / 'Horos/Sources/HeaderImagePair.swift',
           root / 'Modules/IsiXStorage/Sources/PathAliasResolution.swift']

DRIVER = r'''
import Foundation

let incoming = CommandLine.arguments[1]
let outside = CommandLine.arguments[2]
let manager = FileManager.default
var problems: [String] = []

func path(_ folder: String, _ name: String) -> String { (folder as NSString).appendingPathComponent(name) }
func write(_ file: String, _ text: String) { try! Data(text.utf8).write(to: URL(fileURLWithPath: file)) }
func read(_ file: String) -> String? { (try? Data(contentsOf: URL(fileURLWithPath: file))).map { String(decoding: $0, as: UTF8.self) } }
func link(_ name: String, to target: String, in folder: String = incoming) -> String {
    let entry = path(folder, name)
    try! manager.createSymbolicLink(atPath: entry, withDestinationPath: target)
    return entry
}
func isLink(_ file: String) -> Bool {
    var info = stat()
    return lstat(file, &info) == 0 && (info.st_mode & S_IFMT) == S_IFLNK
}
func exists(_ file: String) -> Bool {
    var info = stat()
    return lstat(file, &info) == 0
}
func flags(_ file: String) -> UInt32 {
    var info = stat()
    return stat(file, &info) == 0 ? info.st_flags : 0
}
func hidden() -> [String] { (try! manager.contentsOfDirectory(atPath: incoming)).filter { $0.hasPrefix(".") } }
func expect(_ condition: Bool, _ what: String) { if !condition { problems.append(what) } }

// A file: the link becomes a copy, the file stays.
let file = path(outside, "notes.dcm"); write(file, "not dicom")
var entry = link("to-file.dcm", to: file)
expect(IncomingLinkEntry.takeIn(entry) == .replacedByCopy(at: entry), "link to a file: not replaced by a copy in place")
expect(!isLink(entry) && read(entry) == "not dicom", "link to a file: the entry is not a copy of the file")
expect(read(file) == "not dicom", "link to a file: the target was changed")

// A folder: the link goes, the folder and its file stay.
let folder = path(outside, "folder"); try! manager.createDirectory(atPath: folder, withIntermediateDirectories: true)
write(path(folder, "a.txt"), "kept")
entry = link("to-folder", to: folder)
expect(IncomingLinkEntry.takeIn(entry) == .removed(.notAFile), "link to a folder: not removed as not a file")
expect(!exists(entry), "link to a folder: the link is still there")
expect(read(path(folder, "a.txt")) == "kept", "link to a folder: the folder was changed")

// A device, a link to nothing, a link to itself.
entry = link("to-device.dcm", to: "/dev/null")
expect(IncomingLinkEntry.takeIn(entry) == .removed(.notAFile), "link to a device: not removed as not a file")
expect(!exists(entry) && exists("/dev/null"), "link to a device: wrong entries")
entry = link("to-nothing.dcm", to: path(outside, "missing.dcm"))
expect(IncomingLinkEntry.takeIn(entry) == .removed(.notAFile), "link to nothing: not removed")
expect(!exists(entry), "link to nothing: the link is still there")
entry = link("loop.dcm", to: path(incoming, "loop.dcm"))
expect(IncomingLinkEntry.takeIn(entry) == .removed(.notAFile), "link to itself: not removed")

// A file that cannot be read: the link goes, the file stays, no copy is left behind.
let locked = path(outside, "locked.dcm"); write(locked, "locked")
chmod(locked, 0)
entry = link("to-locked.dcm", to: locked)
expect(IncomingLinkEntry.takeIn(entry) == .removed(.cannotBeRead), "link to an unreadable file: not removed as unreadable")
expect(!exists(entry), "link to an unreadable file: the link is still there")
chmod(locked, 0o644)
expect(read(locked) == "locked", "link to an unreadable file: the target was changed")
expect(hidden().isEmpty, "a failed copy left a hidden file behind")

// A file locked in the Finder, and one under a deny-delete ACL: the copy takes
// neither, so it is renamed into place and can be moved on.
let immutable = path(outside, "immutable.dcm"); write(immutable, "immutable")
chflags(immutable, UInt32(UF_IMMUTABLE))
entry = link("to-immutable.dcm", to: immutable)
expect(IncomingLinkEntry.takeIn(entry) == .replacedByCopy(at: entry), "link to a locked file: not replaced")
expect(read(entry) == "immutable" && flags(entry) & UInt32(UF_IMMUTABLE) == 0, "link to a locked file: the copy is locked too")
expect(flags(immutable) & UInt32(UF_IMMUTABLE) != 0, "link to a locked file: the target lost its lock")
chflags(immutable, 0)
let guarded = path(outside, "guarded.dcm"); write(guarded, "guarded")
let acl = Process(); acl.executableURL = URL(fileURLWithPath: "/bin/chmod"); acl.arguments = ["+a", "everyone deny delete", guarded]
try! acl.run(); acl.waitUntilExit()
entry = link("to-guarded.dcm", to: guarded)
expect(IncomingLinkEntry.takeIn(entry) == .replacedByCopy(at: entry), "link to a deny-delete file: not replaced")
expect((try? manager.removeItem(atPath: entry)) != nil, "link to a deny-delete file: the copy cannot be deleted")
expect(hidden().isEmpty, "a locked or guarded target left a hidden file behind")

// A link whose name lacks the target's extension: the copy takes it, as the readers go by it.
let picture = path(outside, "photo.png"); write(picture, "png")
entry = link("photo alias", to: picture)
expect(IncomingLinkEntry.takeIn(entry) == .replacedByCopy(at: path(incoming, "photo alias.png")), "link without the extension: the copy has no extension")
expect(!exists(entry) && read(path(incoming, "photo alias.png")) == "png", "link without the extension: wrong entries")

// A header and image pair, linked by its header only: both halves come.
write(path(outside, "volume.hdr"), "header"); write(path(outside, "volume.img"), "voxels")
entry = link("brain.hdr", to: path(outside, "volume.hdr"))
expect(IncomingLinkEntry.takeIn(entry) == .replacedByCopy(at: entry), "link to a header: not replaced")
expect(read(path(incoming, "brain.hdr")) == "header" && read(path(incoming, "brain.img")) == "voxels", "link to a header: the pair did not come")

// Both halves linked: the image link brings the header over the header link.
let image = link("pair.img", to: path(outside, "volume.img"))
let header = link("pair.hdr", to: path(outside, "volume.hdr"))
expect(IncomingLinkEntry.takeIn(image) == .replacedByCopy(at: image), "link to an image: not replaced")
expect(!isLink(header) && read(header) == "header", "link to an image: the header link was not replaced by the header")
expect(IncomingLinkEntry.takeIn(header) == .notALink, "a copied header is taken as a link")

// A header of the folder whose image is a link: the image is replaced by a copy.
write(path(incoming, "scan.hdr"), "header")
let linkedImage = link("scan.img", to: path(outside, "volume.img"))
expect(IncomingLinkEntry.takeIn(path(incoming, "scan.hdr")) == .notALink, "a plain header is taken as a link")
expect(!isLink(linkedImage) && read(linkedImage) == "voxels", "a plain header: its linked image was not replaced")

// A linked header whose image is itself a link elsewhere: the copy holds the voxels, not a link.
let elsewhere = path(outside, "deep"); try! manager.createDirectory(atPath: elsewhere, withIntermediateDirectories: true)
write(path(elsewhere, "real.img"), "deep voxels"); write(path(outside, "chain.hdr"), "chain header")
_ = link("chain.img", to: path(elsewhere, "real.img"), in: outside)
entry = link("chain.hdr", to: path(outside, "chain.hdr"))
expect(IncomingLinkEntry.takeIn(entry) == .replacedByCopy(at: entry), "linked header with a linked image: not replaced")
expect(!isLink(path(incoming, "chain.img")) && read(path(incoming, "chain.img")) == "deep voxels", "linked header with a linked image: the image came as a link")
expect(read(path(outside, "chain.hdr")) == "chain header" && read(path(elsewhere, "real.img")) == "deep voxels"
       && read(path(outside, "volume.hdr")) == "header" && read(path(outside, "volume.img")) == "voxels", "pairs: the targets were changed")

// A Finder alias to a file.
let aliased = path(outside, "aliased.dcm"); write(aliased, "aliased")
let alias = path(incoming, "alias.dcm")
let bookmark = try! URL(fileURLWithPath: aliased).bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
try! URL.writeBookmarkData(bookmark, to: URL(fileURLWithPath: alias))
expect(IncomingLinkEntry.takeIn(alias) == .replacedByCopy(at: alias), "alias to a file: not replaced by a copy")
expect(read(alias) == "aliased" && read(aliased) == "aliased", "alias to a file: wrong contents")

// Not followed: removed without reading the target.
entry = link("from-archive.dcm", to: file)
expect(IncomingLinkEntry.takeIn(entry, follow: false) == .removed(.notFollowed), "link not followed: not removed")
expect(!exists(entry) && read(file) == "not dicom", "link not followed: wrong entries")

// A plain file is left alone.
let plain = path(incoming, "plain.dcm"); write(plain, "plain")
expect(IncomingLinkEntry.takeIn(plain) == .notALink && read(plain) == "plain", "a plain file was touched")

// The temporary folder is removed afterwards: the ACL has to go first.
let clear = Process(); clear.executableURL = URL(fileURLWithPath: "/bin/chmod"); clear.arguments = ["-N", guarded]
try! clear.run(); clear.waitUntilExit()

print(problems.isEmpty ? "OK" : problems.joined(separator: "\n"))
'''

admission = (root / 'Horos/Sources/IncomingAdmission.swift').read_text()
if 'resolvingSymlinksAndAliases' in admission:
    failures.append('IncomingAdmission.swift still resolves links and hands on their targets')
take_in = admission.find('IncomingLinkEntry.takeIn(srcPath')
if 'IncomingLinkEntry.takeIn(srcPath, follow: !pathname.contains("/"))' not in admission:
    failures.append('IncomingAdmission.swift follows links inside the folders of the incoming folder, where archives are expanded')
if take_in < 0:
    failures.append('IncomingAdmission.swift does not take links in with IncomingLinkEntry')
else:
    for later in ('let fattrs', 'unpackWADORSMultipart(srcPath', 'takeIncomingFile(srcPath'):
        position = admission.find(later)
        if position < take_in:
            failures.append('%s comes before links are taken in' % later)

with tempfile.TemporaryDirectory(prefix='horos-incoming-links-') as directory:
    folder = Path(directory) / 'driver-source'
    folder.mkdir()
    (folder / 'main.swift').write_text(DRIVER)
    binary = Path(directory) / 'driver'
    built = subprocess.run(['xcrun', '--sdk', 'macosx', 'swiftc', '-o', str(binary)]
                           + [str(s) for s in sources] + [str(folder / 'main.swift')],
                           capture_output=True, text=True, timeout=600)
    if built.returncode != 0:
        failures.append('the driver does not compile:\n%s' % built.stderr[-2000:])
    else:
        incoming = Path(directory) / 'INCOMING.noindex'
        outside = Path(directory) / 'elsewhere'
        incoming.mkdir()
        outside.mkdir()
        run = subprocess.run([str(binary), str(incoming), str(outside)], capture_output=True, text=True, timeout=120)
        output = (run.stdout + run.stderr).strip()
        if run.returncode != 0 or output != 'OK':
            failures.append('driver (exit %d):\n%s' % (run.returncode, output))

if failures:
    print('FAIL:\n' + '\n'.join(failures))
    sys.exit(1)
print('PASS: links in the incoming folder are replaced by copies or removed, and every target stays as it was')
