#!/usr/bin/env python3
"""A disc, a disc image and a protected ZIP have the name typed for the disc.

All three take it from the folder they are made of, which had the internal name
of the burn's workspace. The folder is now one inside that workspace, named as
the disc (ExportWorkspace.mediaRoot), and the workspace keeps the name that lets
the next launch clear what an ended process left.

The real ExportWorkspace is compiled: typed names, those with separators, empty
or that would lead out of the workspace, and the recovery of a workspace with
such a folder. Two small images, one name with accents, are then made by the
very commands of BurnerWindowController, for both builds of the application, and
mounted to read their volume's name.

While hdiutil fills an image it mounts it, and the Sources list must not ask
about it as about a disc: the volume is watched during the making, with the
rule of the list (SourceListRules), which has to turn it down.
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
from sources import source_text  # noqa: E402

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

burner = source_text('BurnerWindowController')
failures = []


def need(fragment, what):
    if fragment not in burner:
        failures.append(f'{what} ({fragment!r} not found)')


need('return ExportWorkspace.mediaRoot(named: cdName, in: mediaWorkspace).path', 'the folder of the medium is not named as the disc')
need('"folderWithPath:", folderToBurn())', 'the CD or DVD is not made of that folder')
need('makeDiskImage(job.writeDMGPath, from: job.folder,', 'the disc image is not made of that folder')
need('ProtectedZipArchiver().archive(items: [burnFolder]', 'the ZIP is not made of that folder')
need('try manager.createDirectory(atPath: job.workspace, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])',
     'the workspace is not made private before the folder inside it')
# What is cleared is the workspace: its folder alone would leave the workspace behind.
for wrong in re.findall(r'removeItem\(atPath: (?:folderToBurn\(\)|job\.folder)[^\n]*', burner):
    failures.append('a cleaning leaves the workspace: ' + wrong)
making = burner[burner.index('private static func makeDiskImage('):burner.index('@objc(initWithFiles:)')]
branches = re.search(r'#if MACAPPSTORE\n(.*?)#else\n(.*?)#endif', making, re.S)
sources = (root / 'Horos/Sources/SourceList.swift').read_text(encoding='utf-8')
if 'guard SourceListRules.isMountedForTheUser(volumeAtPath: path) else { return nil }' not in sources:
    failures.append('the Sources list reads a volume that was not mounted for the user')
if failures:
    print('\n'.join('FAIL: ' + failure for failure in failures))
    sys.exit(1)

rules = (root / 'Modules/IsiXDatabase/Sources/SourceListRules.swift').read_text(encoding='utf-8')
rule = rules[rules.index('    public static func isMountedForTheUser('):]
rule = rule[:rule.index('\n    }\n') + 7]

DRIVER = r'''
import Foundation

enum SourceListRules {
RULE}
struct Staged { let archivePath: String }

func appStoreCommands(_ staged: Staged, _ temporaryImage: String, _ source: String) -> [[String]] {
APPSTORE
    return commands
}
func directCommands(_ staged: Staged, _ temporaryImage: String, _ source: String) -> [[String]] {
DIRECT
    return commands
}

let files = FileManager.default
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let ended = CommandLine.arguments[2]

// The names.
let workspace = ExportWorkspace.media.location(in: folder)
for (typed, expected) in [("TESTE 01", "TESTE 01"), ("Crânio É 01", "Crânio É 01"), ("A/B:C", "A-B-C"), ("", "UNTITLED"), ("  ", "UNTITLED"),
                          (".", "UNTITLED"), ("..", "UNTITLED"), ("../../x", "-..-x"), (".hidden", "hidden"), ("a\nb\0", "ab"), ("/", "-")] {
    let made = ExportWorkspace.mediaRoot(named: typed, in: workspace)
    precondition(made.lastPathComponent == expected, "\(typed) became \(made.lastPathComponent)")
    precondition(made.deletingLastPathComponent().standardizedFileURL.path == workspace.standardizedFileURL.path, "\(typed) left the workspace")
}
precondition(ExportWorkspace.mediaRoot(named: nil, in: workspace).lastPathComponent == "UNTITLED")

func make(_ name: String, in workspace: URL) throws -> URL {
    try files.createDirectory(at: workspace, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let made = ExportWorkspace.mediaRoot(named: name, in: workspace)
    try files.createDirectory(at: made, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    try Data(count: 1 << 20).write(to: made.appendingPathComponent("00000"))
    return made
}
// A name at the limit is one the disk takes, with the extension of the ZIP too.
let long = try make(String(repeating: "É", count: 300), in: ExportWorkspace.media.location(in: folder))
try Data().write(to: URL(fileURLWithPath: long.path + ".zip"))

// What an ended process left is cleared whole; the workspace of this one stays.
let current = try make("TESTE 01", in: workspace)
let left = folder.appendingPathComponent(ExportWorkspace.media.location(in: folder).lastPathComponent
    .replacingOccurrences(of: "-p\(getpid())-", with: "-p\(ended)-"))
_ = try make("TESTE 01", in: left)
ExportWorkspace.recover(in: folder)
precondition(files.fileExists(atPath: current.path) && !files.fileExists(atPath: left.path))

func hdiutil(_ arguments: [String], while watching: () -> Void = {}) -> Data {
    let task = Process(), output = Pipe()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
    task.arguments = arguments
    task.standardOutput = output
    task.standardError = FileHandle.nullDevice
    try! task.run()
    while task.isRunning { watching(); usleep(5000) }
    precondition(task.terminationStatus == 0, "hdiutil \(arguments) exited \(task.terminationStatus)")
    return output.fileHandleForReading.readDataToEndOfFile()
}
/// The name of the volume of the image at `path`.
func volumeName(_ path: String) -> String? {
    let plist = try! PropertyListSerialization.propertyList(from: hdiutil(["attach", "-plist", "-nobrowse", "-readonly", path]), options: [], format: nil)
    let entities = (plist as! [String: Any])["system-entities"] as! [[String: Any]]
    let mount = entities.compactMap { $0["mount-point"] as? String }.first!
    defer { _ = hdiutil(["detach", mount, "-force"]) }
    return try? URL(fileURLWithPath: mount).resourceValues(forKeys: [.volumeNameKey]).volumeName
}

let accented = try make("Crânio É 01", in: ExportWorkspace.media.location(in: folder))
var seen = 0
for (number, source) in [current, accented].enumerated() {
    for (build, commands) in [("direct", directCommands), ("app-store", appStoreCommands)] {
        let staged = Staged(archivePath: folder.appendingPathComponent("\(number)-\(build)").path), image = staged.archivePath + ".dmg"
        for arguments in commands(staged, image, source.path) {
            _ = hdiutil(arguments) {
                for volume in files.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? []
                    where volume.lastPathComponent.hasPrefix(source.lastPathComponent) {
                    seen += 1
                    let isAsked = SourceListRules.isMountedForTheUser(volumeAtPath: volume.path)
                    // The list reads the volume next: unmounted meanwhile, it holds nothing to ask about.
                    let isRead = files.fileExists(atPath: volume.appendingPathComponent("00000").path)
                    precondition(!isAsked || !isRead, "the image being made would be asked about: \(volume.path)")
                }
            }
        }
        let name = volumeName(image)
        precondition(name == source.lastPathComponent, "\(build): the volume is named \(name ?? "nil"), not \(source.lastPathComponent)")
    }
}
print("ok: the volumes, the folder of the disc and the ZIP have the typed name; the image being made was seen mounted \(seen > 0 ? "and" : "never, and") not asked about")
'''
driver = (DRIVER.replace('RULE', rule, 1).replace('APPSTORE', branches.group(1), 1).replace('DIRECT', branches.group(2), 1))
with tempfile.TemporaryDirectory(prefix='burn-media-name-') as folder:
    tmp = Path(folder)
    (tmp / 'main.swift').write_text(driver)
    subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', str(root / 'Modules/IsiXDatabase/Sources/ExportWorkspace.swift'),
                    str(tmp / 'main.swift'), '-o', str(tmp / 'check')], check=True)
    child = subprocess.Popen(['true'])
    child.wait()
    (tmp / 'work').mkdir()
    sys.exit(subprocess.run([tmp / 'check', tmp / 'work', str(child.pid)]).returncode)
