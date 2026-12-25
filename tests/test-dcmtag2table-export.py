#!/usr/bin/env python3
"""How a dcmtag2table export reads the database, from the choice of the file to the CSV.

Nothing but the selection is read before the user names the CSV. The task then
reads the database one study's series or one series' images at a time, and the
work queued on the main queue meanwhile runs before the next read: with a hundred
series of a thousand images no read waits for another. It reports how far it is,
stops when it is cancelled, and stops when another database is selected, without
writing a CSV in either case.

The message at the end counts the series left out of the table by reason, those
with no file, with a missing one and with one that cannot be read, and names the
first ones; with none left out it says only where the table is and its rows. A
CSV that cannot be written in full leaves the one it was to replace as it was.

The plugin's own sources are compiled with the kit's, over a host that answers
with synthetic records and small DICOM files.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs

root = Path(__file__).resolve().parents[1]
SOURCES = root / 'Plugins/BuiltIn/Dcmtag2table/Sources'

DRIVER = r'''
import AppKit
import os

/// A database of studies with the series given, each with the files given (nil: an image without one).
@MainActor final class Host {
    var series: [IsiXSeries] = []
    var files: [String: [String?]] = [:]
    var selected = IsiXDatabaseSelection(studies: [], series: [])
    var name = "Main"

    /// The reads of the database so far, and what to do at each one.
    var reads = 0
    var atRead: (Int) -> Void = { _ in }
    /// Reads made before the main queue served what was queued at the one before.
    var crowded = 0
    private var served = true

    private func read() {
        if !served { crowded += 1 }
        served = false
        DispatchQueue.main.async { self.served = true }
        reads += 1
        atRead(reads)
    }

    func add(_ uid: String, study: String, files: [String?]) {
        var record = IsiXSeries(seriesInstanceUID: uid, studyInstanceUID: study, seriesDescription: nil, modality: "CT",
                                seriesNumber: series.count, imageCount: files.count)
        record.databaseID = IsiXDatabaseRecordID(study: study, series: uid)
        series.append(record)
        self.files[uid] = files
    }

    func studies(matching query: IsiXStudyQuery) throws -> [IsiXStudy] {
        read()
        return Set(series.map(\.studyInstanceUID)).sorted().map { uid in
            var study = IsiXStudy(studyInstanceUID: uid, patientID: nil, patientName: nil, studyDescription: nil, studyDate: nil, modalities: [], seriesCount: 1)
            study.databaseID = IsiXDatabaseRecordID(study: uid)
            return study
        }
    }

    func seriesRecords(of study: IsiXStudy) throws -> [IsiXSeries] {
        read()
        return series.filter { $0.studyInstanceUID == study.studyInstanceUID }
    }

    /// The first file has the highest instance number.
    func images(of series: IsiXSeries) throws -> [IsiXDatabaseImage] {
        read()
        let files = self.files[series.seriesInstanceUID]!
        return files.enumerated().map { index, file in
            IsiXDatabaseImage(sopInstanceUID: "\(series.seriesInstanceUID).\(index)", seriesInstanceUID: series.seriesInstanceUID,
                              studyInstanceUID: series.studyInstanceUID, instanceNumber: files.count - index, frame: 0, numberOfFrames: 1,
                              file: file.map { URL(fileURLWithPath: $0) }, modality: "CT", columns: 4, rows: 4,
                              sliceLocation: nil, isKeyImage: false, comments: [], date: nil)
        }
    }

    func databaseInfo() throws -> IsiXDatabaseInfo { IsiXDatabaseInfo(name: name, identifier: "/" + name, isDefault: true) }
    func databaseSelection() throws -> IsiXDatabaseSelection { selected }
}

/// The rest of the host, which nothing here asks for.
extension Host: IsiXHostBackend, IsiXDatabaseBackend {
    private func none<T>() throws -> T { throw IsiXPluginError.noDatabase }
    func frontmostViewer() -> (any IsiXViewerBackend)? { nil }
    func openViewers() -> [any IsiXViewerBackend] { [] }
    func viewer(withID id: IsiXViewerID) -> (any IsiXViewerBackend)? { nil }
    func parentWindow(forViewer id: IsiXViewerID?) -> NSWindow? { nil }
    func selectedStudies() async throws -> [IsiXStudy] { try none() }
    func study(withInstanceUID uid: String) async throws -> IsiXStudy? { try none() }
    func series(inStudy studyInstanceUID: String) async throws -> [IsiXSeries] { try none() }
    func importFiles(at urls: [URL]) async throws -> IsiXImportResult { try none() }
    func commandsDidChange() {}
    func seriesRecords(inStudy studyInstanceUID: String) throws -> [IsiXSeries] { try none() }
    func seriesRecord(withInstanceUID uid: String) throws -> IsiXSeries? { try none() }
    func images(inSeries seriesInstanceUID: String) throws -> [IsiXDatabaseImage] { try none() }
    func images(withSOPInstanceUID uid: String) throws -> [IsiXDatabaseImage] { try none() }
    func updateStudy(_ studyInstanceUID: String, _ update: IsiXStudyUpdate) throws -> IsiXStudy { try none() }
    func updateSeries(_ seriesInstanceUID: String, _ update: IsiXSeriesUpdate) throws -> IsiXSeries { try none() }
    func updateImage(_ sopInstanceUID: String, frame: Int, _ update: IsiXImageUpdate) throws -> IsiXDatabaseImage { try none() }
    func albums() throws -> [IsiXAlbum] { try none() }
    func studies(inAlbum name: String) throws -> [IsiXStudy] { try none() }
    func createAlbum(named name: String) throws -> IsiXAlbum { try none() }
    func addStudies(_ studyInstanceUIDs: [String], toAlbum name: String) throws { throw IsiXPluginError.noDatabase }
    func removeStudies(_ studyInstanceUIDs: [String], fromAlbum name: String) throws { throw IsiXPluginError.noDatabase }
    func importFilesNow(at urls: [URL]) throws -> IsiXImportResult { try none() }
    func writeDerivedSeriesNow(_ request: IsiXDerivedSeriesRequest) throws -> [URL] { try none() }
    func openViewer(forSeries seriesInstanceUID: String) throws -> (any IsiXViewerBackend)? { nil }
}

@main @MainActor struct Driver {
    static var failed = false
    static func check(_ ok: Bool, _ message: String) { if !ok { print("FAIL: " + message); failed = true } }

    static let folder = URL(fileURLWithPath: CommandLine.arguments[1])

    /// A DICOM file of the series, or one whose transfer syntax the reader does not take.
    static func dicom(_ uid: String, transferSyntax: String = "1.2.840.10008.1.2.1") -> String {
        func element(_ group: UInt16, _ number: UInt16, _ value: String) -> [UInt8] {
            let data = Array(value.utf8) + (value.utf8.count % 2 == 1 ? [0] : [])
            return [group, number].flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] } + Array("UI".utf8) + [UInt8(data.count), 0] + data
        }
        let url = folder.appendingPathComponent(uid + ".dcm")
        try! Data([UInt8](repeating: 0, count: 128) + Array("DICM".utf8) + element(2, 0x10, transferSyntax) + element(0x20, 0x0E, uid)).write(to: url)
        return url.path
    }

    static func exporter(_ host: Host, _ name: String) throws -> Exporter {
        let kit = try IsiXDatabase(host: host, capabilities: [.databaseRead, .databaseRecord, .databaseIdentity], registry: nil).pinned()
        return Exporter(source: SeriesFiles(database: kit, selection: try kit.selection(), log: Logger()),
                        destination: folder.appendingPathComponent(name), log: Logger())
    }

    /// The Series Instance UIDs of the rows of a CSV.
    static func rows(_ exporter: Exporter) throws -> [String] {
        let lines = try String(contentsOf: exporter.destination, encoding: .utf8).split(separator: "\n").map { $0.split(separator: ",", omittingEmptySubsequences: false) }
        let column = lines[0].firstIndex(of: "SeriesInstanceUID")!
        return lines.dropFirst().map { String($0[column]) }.sorted()
    }

    static func main() async throws {
        try await largeDatabase()
        try await selection()
        try await stopped()
        try await leftOut()
        try await notWritten()
        if !failed { print("ok") }
    }

    /// Nothing selected, a hundred series of a thousand images.
    static func largeDatabase() async throws {
        let host = Host(), uids = (0..<100).map { "1.\($0 / 10 + 1).\($0 + 1)" }
        for uid in uids {
            // The lowest number has no file: the row is that of the one after it.
            host.add(uid, study: String(uid.prefix { $0 != "." }) + "." + uid.split(separator: ".")[1],
                     files: Array(repeating: "/not/the/first/file", count: 998) + [dicom(uid), nil])
        }
        let progress = IsiXTaskProgress(), all = try exporter(host, "all.csv")
        check(host.reads == 0, "\(host.reads) reads before the export")
        var fractions: [Double] = [], messages = Set<String>()
        host.atRead = { _ in
            fractions.append(progress.fractionCompleted)
            messages.insert(progress.message ?? "")
        }
        _ = try await all.run(progress: progress)
        check(host.reads == 111, "\(host.reads) reads of a hundred series of ten studies")
        check(host.crowded == 0, "\(host.crowded) reads held the main queue with the one before")
        check(fractions == fractions.sorted() && fractions.last! > 0.4 && fractions.last! < 0.5 && progress.fractionCompleted == 1,
              "the progress: \(fractions.suffix(3)), \(progress.fractionCompleted)")
        check(messages.count == 101 && messages.contains("Finding the file of series 42 of 100…"), "\(messages.count) messages")
        check(try rows(all) == uids.sorted(), "the rows of the whole database: \(try rows(all).count)")
    }

    /// The series selected, once each, also of a study selected with them.
    static func selection() async throws {
        let host = Host()
        for (uid, study) in [("2.1.1", "2.1"), ("2.1.2", "2.1"), ("2.2.1", "2.2"), ("2.3.1", "2.3")] { host.add(uid, study: study, files: [dicom(uid)]) }
        host.selected = IsiXDatabaseSelection(studies: try host.studies(matching: IsiXStudyQuery()).filter { $0.studyInstanceUID == "2.1" },
                                              series: [host.series[1], host.series[2]])
        let some = try exporter(host, "some.csv")
        // What is selected later is not what the command was given.
        host.selected = IsiXDatabaseSelection(studies: [], series: [host.series[3]])
        _ = try await some.run(progress: IsiXTaskProgress())
        check(try rows(some) == ["2.1.1", "2.1.2", "2.2.1"], "the rows of a selection: \(try rows(some))")
    }

    /// Cancelled, or left without its database, half way through the reads.
    static func stopped() async throws {
        let host = Host()
        for number in 1...20 { host.add("3.1.\(number)", study: "3.1", files: [dicom("3.1.\(number)")]) }
        let progress = IsiXTaskProgress(), cancelled = try exporter(host, "cancelled.csv")
        host.atRead = { if $0 == 6 { progress.markCancelled() } }
        do { _ = try await cancelled.run(progress: progress); check(false, "a cancelled export ended") } catch {
            check(error is CancellationError && host.reads == 6, "cancelled at the sixth read, \(host.reads) made: \(error)")
        }
        let moved = try exporter(host, "moved.csv")
        host.reads = 0
        host.atRead = { if $0 == 6 { host.name = "Other" } }
        do { _ = try await moved.run(progress: IsiXTaskProgress()); check(false, "an export went on in another database") } catch {
            check(error as? IsiXPluginError == .databaseChanged("Main"), "another database selected: \(error)")
        }
        for export in [cancelled, moved] {
            check(!FileManager.default.fileExists(atPath: export.destination.path), "\(export.destination.lastPathComponent) was written")
        }
    }

    static func leftOut() async throws {
        let host = Host()
        host.add("4.1", study: "4", files: [dicom("4.1")])
        host.add("4.2", study: "4", files: [dicom("4.2")])
        let whole = try exporter(host, "whole.csv")
        var report = try await whole.run(progress: IsiXTaskProgress())
        check(report.message == "CSV generated at:\n\(whole.destination.path)\nRows: 2" && !report.isIncomplete, "with no series left out: \(report)")

        host.add("4.3", study: "4", files: [folder.path + "/moved.dcm"])
        host.add("4.4", study: "4", files: [dicom("4.4", transferSyntax: "1.2.840.10008.1.2.1.99")])
        host.add("4.5", study: "4", files: [nil, nil])
        let partial = try exporter(host, "partial.csv")
        report = try await partial.run(progress: IsiXTaskProgress())
        check(report.message == """
              CSV generated at:
              \(partial.destination.path)
              Rows: 2

              3 series were left out: 1 with no file in the database, 1 with a missing file, 1 with a file that could not be read.
              4.5
              4.3
              4.4
              """ && report.isIncomplete, "with three series left out: \(report)")
        check(try rows(partial) == ["4.1", "4.2"], "the rows without them: \(try rows(partial))")
        let one = partial.report(rowCount: 0, leftOut: [("with a missing file", ["1"]), ("unread", [])]).message
        check(one.hasSuffix("Rows: 0\n\n1 series was left out: 1 with a missing file.\n1"), one)
        let many = partial.report(rowCount: 9, leftOut: [("with a missing file", (1...7).map(String.init))]).message
        check(many.hasSuffix("7 series were left out: 7 with a missing file.\n1\n2\n3\n4\n5\nand 2 more"), many)
    }

    /// No room for more than a few bytes, as on a volume that fills up.
    static func notWritten() async throws {
        let host = Host()
        host.add("5.1", study: "5", files: [dicom("5.1")])
        let export = try exporter(host, "kept.csv"), before = Data("the table of before".utf8)
        try before.write(to: export.destination)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        signal(SIGXFSZ, SIG_IGN)
        var limit = rlimit()
        getrlimit(RLIMIT_FSIZE, &limit)
        var short = rlimit(rlim_cur: 32, rlim_max: limit.rlim_max)
        setrlimit(RLIMIT_FSIZE, &short)
        do { _ = try await export.run(progress: IsiXTaskProgress()); check(false, "a table cut short was taken as written") } catch {
            check(error is ExportError, "no room for the table: \(error)")
        }
        setrlimit(RLIMIT_FSIZE, &limit)
        check(try Data(contentsOf: export.destination) == before, "the table of before was replaced by one cut short")
        check(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == names, "a file was left beside the table")
    }
}
'''
# Only the exporter, in its task, asks for the files.
entry = (SOURCES / 'Dcmtag2tablePlugin.swift').read_text(encoding='utf-8')
if re.search(r'\.collect\(|\.images\(|\.series\(|\.studies\(', entry):
    print('FAIL: the command reads the database itself, before or after the save panel')
    sys.exit(1)
with tempfile.TemporaryDirectory(prefix='horos-dcmtag2table-') as directory:
    folder = Path(directory)
    # The plugin is one module, apart from the kit's: here both are one.
    for source in SOURCES.glob('*.swift'):
        (folder / source.name).write_text(source.read_text(encoding='utf-8').replace('import IsiXPluginKit\n', ''), encoding='utf-8')
    (folder / 'driver.swift').write_text(DRIVER, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-module-name', 'Probe', '-parse-as-library', '-suppress-warnings', '-swift-version', '6',
                            '-module-cache-path', str(folder / 'cache'), *map(str, sorted((root / 'IsiXPluginKit/Sources').glob('*.swift'))),
                            *map(str, sorted(folder.glob('*.swift'))), '-o', str(folder / 'tool')], capture_output=True, text=True)
    if built.returncode != 0:
        print('FAIL: the plugin does not compile with its host\n' + built.stderr[-3500:])
        sys.exit(1)
    (folder / 'data').mkdir()
    ran = subprocess.run([str(folder / 'tool'), str(folder / 'data')], capture_output=True, text=True, timeout=120)
    if ran.stdout.strip() != 'ok':
        print((ran.stdout + ran.stderr)[-4000:])
        sys.exit(1)
print('PASS: an export reads the database after the choice of the file, a piece at a time, can be stopped, and says what it left out')
