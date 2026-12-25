"""Compiles the core of the bundled AI chat with a probe and runs it.

`run(probe)` builds Plugins/BuiltIn/IsiXAIChat/Sources/Core as it is in the
checkout with the Swift text given, whose `@main` the caller writes, and stops
the test with what the probe printed unless that is `ok`. HOST is a database of
made-up studies for the probe: what the chat reads and changes through the
plug-in API, held in arrays, with a list of the album changes it was asked for.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

CORE = Path(__file__).resolve().parents[1] / 'Plugins/BuiltIn/IsiXAIChat/Sources/Core'

HOST = r'''
import CoreData
import Foundation

@MainActor final class Host: MirrorSource {
    let databaseName = "Made-up studies"
    var exams: [(study: MirrorStudy, series: [MirrorSeries])] = []
    var members: [(name: String, uids: [String])] = []
    /// The album changes asked for, in order.
    var changes: [String] = []
    /// What happens in the application right after the chat read the list of studies.
    var afterStudies: (() -> Void)?

    func add(_ uid: String, name: String? = nil, sex: String? = nil, series: [(modality: String?, description: String?)] = []) {
        let modalities = Array(Set(series.compactMap(\.modality))).sorted()
        exams.append((MirrorStudy(studyInstanceUID: uid, patientName: name, patientSex: sex, modalities: modalities, seriesCount: series.count),
                      series.enumerated().map { MirrorSeries(seriesInstanceUID: "\(uid).\($0 + 1)", seriesDescription: $1.description, modality: $1.modality) }))
    }

    func studies() throws -> [MirrorStudy] {
        defer { afterStudies?(); afterStudies = nil }
        return exams.map(\.study)
    }
    private lazy var seriesByStudy = Dictionary(exams.map { ($0.study.studyInstanceUID, $0.series) }, uniquingKeysWith: { first, _ in first })
    func series(ofStudy uid: String) throws -> [MirrorSeries] {
        seriesByStudy[uid] ?? exams.first { $0.study.studyInstanceUID == uid }?.series ?? []
    }
    func albums() throws -> [MirrorAlbum] { members.map { MirrorAlbum(name: $0.name, isSmart: false, studyInstanceUIDs: $0.uids) } }
    func createAlbum(named name: String) throws {
        changes.append("create \(name)")
        members.append((name, []))
    }
    func addStudies(_ uids: [String], toAlbum name: String) throws {
        changes.append("add \(uids.joined(separator: ",")) to \(name)")
        members[members.firstIndex { $0.name == name }!].uids += uids
    }
    func removeStudies(_ uids: [String], fromAlbum name: String) throws {
        changes.append("remove \(uids.joined(separator: ",")) from \(name)")
        members[members.firstIndex { $0.name == name }!].uids.removeAll { uids.contains($0) }
    }
}

@MainActor var failures = 0
@MainActor func check(_ condition: Bool, _ message: @autoclosure () -> String) {
    if !condition { failures += 1; print("FAIL: " + message()) }
}
@MainActor func finish() -> Never {
    if failures == 0 { print("ok") }
    exit(failures == 0 ? 0 : 1)
}
'''


def run(probe, *options):
    if shutil.which('xcrun') is None:
        print('skipped: needs xcrun (swiftc)', file=sys.stderr)
        sys.exit(2)
    with tempfile.TemporaryDirectory(prefix='isix-ai-chat-') as folder:
        folder = Path(folder)
        (folder / 'Host.swift').write_text(HOST, encoding='utf-8')
        (folder / 'Probe.swift').write_text(probe, encoding='utf-8')
        built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', '-suppress-warnings', *options,
                                *map(str, sorted(CORE.glob('*.swift'))), str(folder / 'Host.swift'), str(folder / 'Probe.swift'),
                                '-o', str(folder / 'probe')], capture_output=True, text=True, timeout=400)
        if built.returncode:
            sys.exit('FAIL: the chat does not compile with the probe\n' + built.stderr[-4000:])
        ran = subprocess.run([str(folder / 'probe')], capture_output=True, text=True, timeout=300)
    if ran.returncode or ran.stdout.strip() != 'ok':
        sys.exit((ran.stdout.strip() or f'FAIL: the probe ended with {ran.returncode}: ' + ran.stderr)[-3000:])
