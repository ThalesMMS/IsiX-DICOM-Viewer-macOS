#!/usr/bin/env python3
"""A study a plugin takes out of an album does not come back with the next import.

The annotations SR of a study lists its albums, and each import that touches
the study applies the latest one again. The plugin API took the study out of
the album and left the SR as it was, so the study returned to the album with
the next image, ROI or report.

changeMembership of IsiXDatabaseAdapter is taken from the checkout as it is and
compiled with the album rules of IsiXDatabase and stand-ins of the rows, of the
SR and of the import that applies it. It is checked that the SR is written
again only for the studies taken out that were in the album and have one, once
the database has recorded the change, and that nothing changes when it could not.

`<file>` as an optional argument reads the adapter from there.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
adapter = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / 'Horos/Sources/IsiXDatabaseAdapter.swift').read_text(encoding='utf-8')
start = adapter.index('    private func changeMembership(')
method = adapter[start:adapter.index('\n    }\n', start) + len('\n    }\n')]

PROGRAM = r'''
import Foundation

@MainActor var log: [String] = []
final class DicomStudy: NSObject {
    let uid: String
    var albums: Set<DicomAlbum> = []
    /// The albums the annotations SR lists; nil without an SR.
    var archived: Set<String>?
    init(_ uid: String, archived: Set<String>?) { (self.uid, self.archived) = (uid, archived) }
    func annotationsSRImage() -> NSObject! { archived.map { _ in NSObject() } }
    func archiveAnnotationsAsDICOMSR() {
        archived = Set(albums.map(\.name))
        MainActor.assumeIsolated { log.append("SR of \(uid)") }
    }
    /// The end of an import that touches the study.
    func importImage(known: [DicomAlbum]) { for album in known where archived?.contains(album.name) ?? false { album.addStudiesObject(self) } }
}
final class DicomAlbum: NSObject {
    let name: String, smartAlbum: NSNumber? = false
    var studies: Set<DicomStudy>! = []
    init(_ name: String) { self.name = name }
    func addStudiesObject(_ study: DicomStudy) { studies.insert(study); study.albums.insert(self) }
    func removeStudiesObject(_ study: DicomStudy) { studies.remove(study); study.albums.remove(self) }
}
enum IsiXPluginError: Error { case notFound(String) }
final class DicomDatabase {}
struct BrowserDatabaseSource {
    struct Browser { func refreshAlbums() {} }
    struct Graph { let currentBrowser: Browser? = Browser() }
    @MainActor static let process = BrowserDatabaseSource()
    let processGraph = Graph()
}

@MainActor final class Adapter {
    var rows: [DicomStudy] = [], albums: [DicomAlbum] = [], isFull = false
    func database() throws -> DicomDatabase { DicomDatabase() }
    func album(named name: String) throws -> DicomAlbum { albums.first { $0.name == name }! }
    func fetchStudy(_ uid: String) throws -> DicomStudy? { rows.first { $0.uid == uid } }
    static func refusal(_ error: any Error) -> any Error { error }
    func save(_ database: DicomDatabase) throws {
        if isFull { throw CocoaError(.fileWriteOutOfSpace) }
        log.append("saved")
    }
    func change(_ uids: [String], add: Bool) throws { try changeMembership(uids, album: "To review", add: add) }

//METHOD
}

@MainActor func run() {
    var failures = 0
    func check(_ condition: Bool, _ message: String) { if !condition { failures += 1; print("FAIL: \(message); \(log)") } }
    let adapter = Adapter(), album = DicomAlbum("To review"), other = DicomAlbum("Teaching")
    adapter.albums = [album, other]
    let annotated = DicomStudy("annotated", archived: ["To review", "Teaching"]), plain = DicomStudy("plain", archived: nil)
    let outside = DicomStudy("outside", archived: []), stays = DicomStudy("stays", archived: ["To review"])
    adapter.rows = [annotated, plain, outside, stays]
    for study in [annotated, plain, stays] { album.addStudiesObject(study) }
    other.addStudiesObject(annotated)

    // The database is full: the album and the SR are as they were.
    adapter.isFull = true
    check((try? adapter.change(["annotated", "plain"], add: false)) == nil, "a change that was not saved is not told")
    check(album.studies == [annotated, plain, stays] && annotated.archived == ["To review", "Teaching"] && log.isEmpty, "a change that was not saved left something")
    adapter.isFull = false

    try! adapter.change(["annotated", "plain", "outside", "annotated"], add: false)
    check(log == ["saved", "SR of annotated"], "the SR is not written again once, after the database, for the study that has one")
    check(annotated.archived == ["Teaching"] && plain.archived == nil, "the SR still lists the album, or a study without one got it")
    for study in adapter.rows { study.importImage(known: adapter.albums) }
    check(album.studies == [stays] && other.studies == [annotated], "a study taken out came back with the next import")

    log = []
    try! adapter.change(["annotated"], add: true)
    check(log == ["saved"] && album.studies == [annotated, stays], "adding a study writes more than the album")
    if failures == 0 { print("ok") }
    exit(failures == 0 ? 0 : 1)
}
@main struct Main { @MainActor static func main() { run() } }
'''

rules = (ROOT / 'Modules/IsiXDatabase/Sources/PluginDatabaseAccess.swift').read_text(encoding='utf-8')
at = rules.index('public enum PluginAlbumRules')
refusal = rules.index('public enum PluginDatabaseRefusal')
with tempfile.TemporaryDirectory(prefix='horos-plugin-album-') as directory:
    work = Path(directory)
    (work / 'main.swift').write_text(PROGRAM.replace('//METHOD', method), encoding='utf-8')
    (work / 'rules.swift').write_text('import Foundation\n' + ''.join(rules[a:rules.index('\n}\n', a) + 3] for a in (refusal, at)), encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', '-suppress-warnings', '-module-cache-path', str(work / 'cache'),
                            str(work / 'main.swift'), str(work / 'rules.swift'), '-o', str(work / 'check')], capture_output=True, text=True, timeout=300)
    if built.returncode:
        sys.exit('FAIL: the method does not compile with its stand-ins\n' + built.stderr[-3000:])
    run = subprocess.run([str(work / 'check')], capture_output=True, text=True, timeout=30)
    if run.returncode or run.stdout.strip() != 'ok':
        sys.exit((run.stdout + run.stderr).strip()[-3000:] or f'FAIL: ended with {run.returncode}')
print('PASS: a study a plugin takes out of an album stays out: its annotations SR no longer lists the album')
