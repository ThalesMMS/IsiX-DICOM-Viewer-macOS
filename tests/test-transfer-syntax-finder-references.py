#!/usr/bin/env python3
"""The Transfer Syntax Finder reads each file of the database once.

The database keeps the clips of one DICOM series as series of its own, all with
its UID, and images(inSeries:) gives the images of all of them. Going through
the series the finder visited each of the N files N times: the report counted
"duplicate references" that do not exist, and the main actor read the series
again for each part.

The finder's engine and its host over the plugin kit are compiled with the kit's
own sources, over a database that counts what it is asked:

- a series of four clips is read with one question, and gives four files and no
  duplicate, also in a sampled search, which reads one;
- a file that two images of the database name is still a duplicate reference.
"""
from pathlib import Path
import plistlib
import shutil
import struct
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs

ROOT = Path(__file__).resolve().parents[1]
FINDER = ROOT / 'Plugins/BuiltIn/TransferSyntaxFinder/Sources'
if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)


def dicom(instance):
    """An Explicit VR Little Endian file, of a header alone."""
    def element(group, number, vr, value):
        data = value.encode() if isinstance(value, str) else value
        data += b'\0' * (len(data) % 2)
        length = struct.pack('<HI', 0, len(data)) if vr == 'OB' else struct.pack('<H', len(data))
        return struct.pack('<HH', group, number) + vr.encode() + length + data

    meta = (element(2, 1, 'OB', b'\0\1') + element(2, 2, 'UI', '1.2.840.10008.5.1.4.1.1.3.1')
            + element(2, 3, 'UI', f'1.1.1.{instance}') + element(2, 0x10, 'UI', '1.2.840.10008.1.2.1'))
    return (b'\0' * 128 + b'DICM' + element(2, 0, 'UL', struct.pack('<I', len(meta))) + meta
            + element(8, 0x16, 'UI', '1.2.840.10008.5.1.4.1.1.3.1') + element(8, 0x18, 'UI', f'1.1.1.{instance}')
            + element(0x20, 0x0d, 'UI', '1.1') + element(0x20, 0x0e, 'UI', '1.1.1'))


HARNESS = r'''
import AppKit

/// One study: a series the database keeps in parts, and what it was asked.
@MainActor final class Host: IsiXHostBackend, IsiXDatabaseBackend {
    var parts = 0, images: [IsiXDatabaseImage] = [], reads: [String] = []

    /// A clip of two frames, a part of the series each.
    func add(_ instance: Int, _ file: URL) {
        parts += 1
        for frame in 0..<2 {
            images.append(IsiXDatabaseImage(sopInstanceUID: "1.1.1.\(instance)", seriesInstanceUID: "1.1.1", studyInstanceUID: "1.1",
                                            instanceNumber: instance, frame: frame, numberOfFrames: 2, file: file, modality: "US", columns: 4, rows: 4,
                                            sliceLocation: nil, isKeyImage: false, comments: [], date: nil))
        }
    }
    func studies(matching query: IsiXStudyQuery) throws -> [IsiXStudy] {
        [IsiXStudy(studyInstanceUID: "1.1", patientID: "1", patientName: "A", studyDescription: nil, studyDate: nil, modalities: ["US"], seriesCount: parts)]
    }
    func seriesRecords(inStudy uid: String) throws -> [IsiXSeries] {
        (0..<parts).map { _ in IsiXSeries(seriesInstanceUID: "1.1.1", studyInstanceUID: "1.1", seriesDescription: nil, modality: "US", seriesNumber: 1, imageCount: 2) }
    }
    func images(inSeries uid: String) throws -> [IsiXDatabaseImage] { reads.append(uid); return images }

    // The rest of the host, which nothing here asks for.
    private func none<T>() throws -> T { throw IsiXPluginError.noDatabase }
    func frontmostViewer() -> (any IsiXViewerBackend)? { nil }
    func openViewers() -> [any IsiXViewerBackend] { [] }
    func viewer(withID id: IsiXViewerID) -> (any IsiXViewerBackend)? { nil }
    func parentWindow(forViewer id: IsiXViewerID?) -> NSWindow? { nil }
    func commandsDidChange() {}
    func selectedStudies() async throws -> [IsiXStudy] { try none() }
    func study(withInstanceUID uid: String) async throws -> IsiXStudy? { try none() }
    func series(inStudy uid: String) async throws -> [IsiXSeries] { try none() }
    func importFiles(at urls: [URL]) async throws -> IsiXImportResult { try none() }
    func databaseSelection() throws -> IsiXDatabaseSelection { try none() }
    func seriesRecord(withInstanceUID uid: String) throws -> IsiXSeries? { try none() }
    func images(withSOPInstanceUID uid: String) throws -> [IsiXDatabaseImage] { try none() }
    func updateStudy(_ uid: String, _ update: IsiXStudyUpdate) throws -> IsiXStudy { try none() }
    func updateSeries(_ uid: String, _ update: IsiXSeriesUpdate) throws -> IsiXSeries { try none() }
    func updateImage(_ uid: String, frame: Int, _ update: IsiXImageUpdate) throws -> IsiXDatabaseImage { try none() }
    func albums() throws -> [IsiXAlbum] { try none() }
    func studies(inAlbum name: String) throws -> [IsiXStudy] { try none() }
    func createAlbum(named name: String) throws -> IsiXAlbum { try none() }
    func addStudies(_ uids: [String], toAlbum name: String) throws { throw IsiXPluginError.noDatabase }
    func removeStudies(_ uids: [String], fromAlbum name: String) throws { throw IsiXPluginError.noDatabase }
    func importFilesNow(at urls: [URL]) throws -> IsiXImportResult { try none() }
    func writeDerivedSeriesNow(_ request: IsiXDerivedSeriesRequest) throws -> [URL] { try none() }
    func openViewer(forSeries uid: String) throws -> (any IsiXViewerBackend)? { try none() }
}

@main @MainActor struct Driver {
    static func main() throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1]), host = Host()
        // The capabilities the plugin declares.
        let database = IsiXDatabase(host: host, capabilities: Set(CommandLine.arguments.dropFirst(2).map { IsiXCapability(rawValue: $0) }), registry: nil)
        var failed = false
        func search(sampled: Bool = false, _ scanned: Int, _ duplicates: Int, _ what: String) throws {
            host.reads = []
            let session = try IsiXFinderSession.capture(database: database, selectedStudies: false)
            let report = try FinderEngine.scan(session: session, criteria: CRITERIA, token: CancellationToken(), progress: { _ in })
            if (report.scanned, report.duplicates, report.unreadable, host.reads.count) != (scanned, duplicates, 0, 1) {
                print("FAIL: \(what): \(report.scanned) files read, \(report.duplicates) duplicates, \(report.unreadable) not verifiable, "
                      + "\(host.reads.count) reads of the series; \(report.examples)")
                failed = true
            }
        }
        for instance in 1...4 { host.add(instance, folder.appendingPathComponent("\(instance).dcm")) }
        try search(4, 0, "four clips of one series")
        try search(sampled: true, 1, 0, "a sample of them")
        host.add(5, folder.appendingPathComponent("1.dcm"))
        try search(4, 1, "a file two images name")
        if failed { exit(1) }
        print("ok")
    }
}
'''

capabilities = plistlib.loads((ROOT / 'Plugins/BuiltIn/TransferSyntaxFinder/Info.plist').read_bytes())['IsiXPluginCapabilities']
with tempfile.TemporaryDirectory(prefix='isix-finder-references-') as directory:
    folder = Path(directory)
    (folder / 'harness.swift').write_text(HARNESS.replace('CRITERIA', 'ScanCriteria(uid: "1.2.840.10008.1.2.1", excluding: false, sampled: sampled)'),
                                          encoding='utf-8')
    # The plugin is one module, apart from the kit's: here both are one.
    host = folder / 'IsiXFinderHost.swift'
    host.write_text((FINDER / 'IsiX/IsiXFinderHost.swift').read_text(encoding='utf-8').replace('import IsiXPluginKit\n', ''), encoding='utf-8')
    for instance in range(1, 5):
        (folder / f'{instance}.dcm').write_bytes(dicom(instance))
    built = subprocess.run(['xcrun', 'swiftc', '-module-name', 'Probe', '-parse-as-library', '-suppress-warnings', '-swift-version', '5',
                            '-module-cache-path', str(folder / 'cache'), *map(str, sorted((ROOT / 'IsiXPluginKit/Sources').glob('*.swift'))),
                            *map(str, sorted((FINDER / 'Core').glob('*.swift'))), *(str(FINDER / 'Finder' / f'Finder{part}.swift') for part in ('Engine', 'Host')),
                            str(host), str(folder / 'harness.swift'), '-o', str(folder / 'tool')], capture_output=True, text=True)
    if built.returncode != 0:
        print('FAIL: the finder does not compile with its stand-ins\n' + built.stderr[-3500:])
        sys.exit(1)
    ran = subprocess.run([str(folder / 'tool'), str(folder), *capabilities], capture_output=True, text=True, timeout=60)
    if ran.stdout.strip() != 'ok':
        print((ran.stdout + ran.stderr)[-4000:])
        sys.exit(1)
print('PASS: the finder reads a series the database split once, and still tells a file two images name')
