#!/usr/bin/env python3
"""Recover abandoned private media workspaces, leaving active jobs untouched."""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'
host = (sources / 'IsiXDatabaseAdapter.swift').read_text()
plugin = (root / 'Plugins/Pilots/JPEGToDICOM/Sources/BatchedSeries.swift').read_text()

# Execute the host's scope of a series' folder with a write failure after a
# successful image, and the pilot's own import scope with a throwing database.
assert 'try DerivedSeriesFiles.write(request.images.count, ' in host and 'try await DerivedSeriesFiles.writeInTurns(request.images.count, ' in host, \
    'the host writes a derived series outside the scope that removes its folder'
a = plugin.index('        let files = try await database.writeDerivedSeries(request)')
pilot = plugin[a:plugin.index('        let result = try await database.importFiles(at: files)', a)]
driver = r'''
import Foundation
let files = FileManager.default
let tmp = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let pid = CommandLine.arguments[2]
func writeSeries(fail: Bool) throws -> URL {
    try DerivedSeriesFiles.write(2) { index, folder in
        if fail && index == 1 { throw CocoaError(.fileWriteOutOfSpace) }
        let file = folder.appendingPathComponent(index == 0 ? "first.dcm" : "second.dcm")
        try Data([1]).write(to: file)
        return file
    }[0].deletingLastPathComponent()
}
struct Database {
    let file: URL
    func writeDerivedSeries(_ request: Int) async throws -> [URL] { [file] }
    func importFiles(at: [URL]) async throws { throw CocoaError(.fileWriteOutOfSpace) }
}
func failImport(_ database: Database) async throws {
    let request = 1
''' + pilot + r'''
    try await database.importFiles(at: files)
}
do { _ = try writeSeries(fail: true); fatalError() } catch CocoaError.fileWriteOutOfSpace {}
let children = try files.contentsOfDirectory(atPath: files.temporaryDirectory.appendingPathComponent("IsiX Plugin Files").path)
precondition(children.isEmpty)
let pilotFolder = try writeSeries(fail: false)
let image = pilotFolder.appendingPathComponent("first.dcm")
precondition(files.fileExists(atPath: image.path))
do { try await failImport(Database(file: image)); fatalError() } catch CocoaError.fileWriteOutOfSpace {}
precondition(!files.fileExists(atPath: pilotFolder.path))

let docName = "contents.pdf"
func make(_ name: String) throws -> URL {
    let dir = tmp.appendingPathComponent(name, isDirectory: true)
    try files.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    try Data([1]).write(to: dir.appendingPathComponent(docName))
    return dir
}
var active: [URL] = [], dead: [URL] = []
for area in ExportWorkspace.allCases {
    var name = area.location(in: tmp).lastPathComponent
    if area == .template { name = "horos-report-template-isix-p\(getpid())-123abc" }
    active.append(try make(name))
    dead.append(try make(name.replacingOccurrences(of: "-p\(getpid())-", with: "-p\(pid)-")))
}
// A plugin's own temporary folder is the plugin's to reclaim.
let plugin = try make("SomePlugin-isix-p\(pid)-\(UUID().uuidString)")
let unowned = try make("isix-media-" + UUID().uuidString)
let symlink = tmp.appendingPathComponent("isix-media-isix-p\(pid)-\(UUID().uuidString)")
try files.createSymbolicLink(at: symlink, withDestinationURL: unowned)
let archive = tmp.appendingPathComponent("isix-media-isix-p\(pid)-\(UUID().uuidString).zip")
dead.append(try make("isix-media-isix-p\(pid)-\(UUID().uuidString)-anonymous"))
try Data([4]).write(to: archive)
ExportWorkspace.recover(in: tmp)
precondition(active.allSatisfy { files.fileExists(atPath: $0.appendingPathComponent(docName).path) })
precondition(dead.allSatisfy { !files.fileExists(atPath: $0.path) })
precondition(files.fileExists(atPath: plugin.appendingPathComponent(docName).path))
precondition(files.fileExists(atPath: symlink.path))
precondition(!files.fileExists(atPath: archive.path))
print("PASS: failed host and pilot writes, four stale workspaces and ZIP removed, active jobs, plugin folders and symlinks preserved")
'''
with tempfile.TemporaryDirectory(prefix='workspace-recovery-') as folder:
    tmp = Path(folder)
    (tmp / 'main.swift').write_text(driver)
    subprocess.run(['xcrun', 'swiftc', str(root / 'Modules/IsiXDatabase/Sources/ExportWorkspace.swift'),
                    str(root / 'Modules/IsiXDICOMFile/Sources/DerivedSeriesFiles.swift'),
                    str(tmp / 'main.swift'), '-o', str(tmp / 'check')], check=True)
    child = subprocess.Popen(['true'])
    child.wait()
    subprocess.run([tmp / 'check', tmp, str(child.pid)], check=True, env=dict(os.environ, TMPDIR=str(tmp)))
