#!/usr/bin/env python3
"""Quitting sends the files received and not imported to the Trash, and deletes TEMP.

The cleanup listed INCOMING.noindex and then deleted and trashed each name
inside TEMP.noindex. Compiles Horos/Sources/IncomingFolderOnQuit.swift with a
driver and runs it on a disposable APFS volume, so the Trash involved is that
volume's own: an empty folder and one holding only .DS_Store stay put; a folder
with received files goes to the Trash whole, contents intact. Then checks that
AppController's quit cleanup asks it, and composes no TEMP.noindex path from the
INCOMING listing any more (AppController is Swift: the check reads
ApplicationLifecycle.swift, whose willTerminate() it calls).

DECOMPRESSION.noindex holds the only copy of files taken from INCOMING to be
converted, and was deleted. The cleanup of the reception folders itself,
ApplicationLifecycle's clearReceptionFolders(of:), is compiled over stand-ins and
run on the same volume, on whole databases.

The import paused, by a full volume or an index that did not open, tells the
user that incoming files are preserved: the folders are then the queue of the
next opening and stay, where an ordinary quit sent them to the Trash.

    python3 tests/test-incoming-folder-on-quit.py [REV]
"""
import hashlib
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tests"))
from sources import source_path  # noqa: E402
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(relative):
    if revision:
        result = subprocess.run(["git", "-C", str(ROOT), "show", f"{revision}:{relative}"], capture_output=True)
        return result.stdout.decode("latin1") if result.returncode == 0 else None
    path = ROOT / relative
    return path.read_bytes().decode("latin1") if path.exists() else None


failures = []


def block_of(source, signature):
    """`signature` with the block it opens; the blocks read here end at a brace of its column."""
    at = source.find(signature)
    indent = signature[:len(signature) - len(signature.lstrip())]
    return source[at:source.index("\n" + indent + "}\n", at) + len(indent) + 3] if at >= 0 else ""


def check(condition, message):
    if not condition:
        failures.append(message)
        print("FAIL:", message)


swift = read("Horos/Sources/IncomingFolderOnQuit.swift")
# The quit cleanup is ApplicationLifecycle's willTerminate(), which an older
# revision kept in AppController.swift.
controller = (read(str(source_path("AppController").relative_to(ROOT))) or "") + (read("Horos/Sources/ApplicationLifecycle.swift") or "")
check(swift is not None, "there is no IncomingFolderOnQuit.swift")

block = controller.split("// EMPTY THE INCOMING.noindex DIRECTORY", 1)[1].split("confirmDirectory(atPath: incomingDirectoryPath", 1)[0]
check("tempDirectory" not in block, "the INCOMING cleanup still composes paths in TEMP.noindex")
check("sendToTrashIfPending(incomingDirectoryPath" in block or "ApplicationLifecycle.sendToTrash(incomingDirectoryPath)" in block,
      "the INCOMING cleanup does not ask HorosIncomingFolderOnQuit")
check("removeItem(at" not in block, "the INCOMING cleanup deletes received files instead of trashing them")

check("clearReceptionFolders(of: database)" in block_of(controller, "    func willTerminate() {"),
      "quitting does not clear the reception folders through clearReceptionFolders(of:)")
check("empty(database?.decompressionDirPath()" not in controller, "quitting deletes the files waiting to be converted")

# The two states that pause the import are those the import itself refuses on.
incoming = read("Horos/Sources/IncomingAdmission.swift") or ""
closed = "database.managedObjectContext?.persistentStoreCoordinator?.persistentStores.isEmpty != false"
check(closed in block_of(incoming, "    var indexIsClosed: Bool {")
      and closed in block_of(incoming, "    func importFolder(showGUI: NSNumber!, listenerCompressionSettings: Int32) -> Int {"),
      "quitting and the import do not agree on what a closed index is")
check("new DICOM transfers will be rejected" not in incoming, "the log says that a full volume refuses transfers, which the listener accepts")

DRIVER = r'''
import Foundation

// What the cleanup reaches of the application.
final class DicomDatabase {
    let folder: String
    init(_ folder: String) { self.folder = folder }
    func tempDirPath() -> String! { folder + "/TEMP.noindex" }
    func decompressionDirPath() -> String! { folder + "/DECOMPRESSION.noindex" }
    var incomingImportWaitingForSpace: Bool { folder.hasSuffix("/announced") }
}
struct Admission {
    let database: DicomDatabase
    func isVolumeFull() -> Bool { database.folder.hasSuffix("/full") }
    var indexIsClosed: Bool { database.folder.hasSuffix("/closed") }
}
struct Ingest {
    func admission(of database: DicomDatabase) -> Admission { Admission(database: database) }
    func incomingFolderPath(of database: DicomDatabase?) -> String? { database.map { $0.folder + "/INCOMING.noindex" } }
}
struct Graph { let databaseIngest = Ingest() }
enum ProtectedMode { static var isActive = false }
enum DatabasePreferences { static let keepsIncomingFolderFiles = "DoNotEmptyIncomingDir" }
extension FileManager {
    func confirmDirectory(atPath path: String?) -> Bool {
        (try? createDirectory(atPath: path ?? "", withIntermediateDirectories: true)) != nil
    }
    func moveItemAtPath(toTrash path: String?) {}
}
final class ApplicationLifecycle {
    let processGraph = Graph()
    struct Preferences { let keeps: Bool; subscript(key: String) -> Bool { keeps } }
    let preferences: Preferences
    let reopensAtOnce: Bool
    init(keeps: Bool, reopens: Bool) {
        preferences = Preferences(keeps: keeps)
        reopensAtOnce = reopens
    }
CLEANUP
}

let root = CommandLine.arguments[1]
for (name, keeps, reopens) in [("quit", false, false), ("preference", true, false), ("reopens", false, true),
                               ("announced", false, false), ("full", false, false), ("closed", false, false),
                               ("finder", false, false), ("stuck", false, false), ("protected", false, false)] {
    ProtectedMode.isActive = name == "protected"
    ApplicationLifecycle(keeps: keeps, reopens: reopens).clearReceptionFolders(of: DicomDatabase(root + "/" + name))
}
ProtectedMode.isActive = false
func report(_ label: String, _ path: String) {
    do {
        var resulting: NSString?
        try IncomingFolderOnQuit.sendToTrashIfPending(path, resultingPath: &resulting)
        print("\(label)\t\(resulting ?? "-")")
    } catch {
        print("\(label)\terror:\(error.localizedDescription)")
    }
}
func expect(_ queue: IncomingQueueOnQuit, stays: Bool, unfinished: Bool, _ label: String) {
    if queue.staysInPlace != stays || queue.keepsUnfinishedReceptions != unfinished { print("decision\t\(label)") }
}
expect(IncomingQueueOnQuit(), stays: false, unfinished: false, "none")
expect(IncomingQueueOnQuit(keptByPreference: true), stays: true, unfinished: true, "preference")
expect(IncomingQueueOnQuit(reopensAtOnce: true), stays: true, unfinished: true, "restart")
expect(IncomingQueueOnQuit(pauseAnnounced: true), stays: true, unfinished: false, "pause announced")
expect(IncomingQueueOnQuit(volumeFull: true), stays: true, unfinished: false, "limit reached")
expect(IncomingQueueOnQuit(indexClosed: true), stays: true, unfinished: false, "index closed")
expect(IncomingQueueOnQuit(importLeftOff: true), stays: true, unfinished: false, "protected mode")
report("empty", root + "/empty/INCOMING.noindex")
report("dsstore", root + "/dsstore/INCOMING.noindex")
report("received", root + "/received/INCOMING.noindex")
report("missing", root + "/missing/INCOMING.noindex")
print("pending\t" + IncomingFolderOnQuit.pendingEntries(inFolder: root + "/dsstore/INCOMING.noindex").joined(separator: ","))
'''

if swift is not None and not revision:
    work = Path(tempfile.mkdtemp(prefix="horos-incoming-quit-"))
    # The mount point is on the startup volume: one that ignores owners, as TMPDIR may be on, takes none.
    image, mount = work / "volume.dmg", Path(tempfile.mkdtemp(prefix="horos-incoming-quit-", dir="/private/tmp"))
    try:
        (work / "IncomingFolderOnQuit.swift").write_text(swift)
        cleanup = "".join(block_of(controller, signature) for signature in (
            "    private func clearReceptionFolders(of database: DicomDatabase?) {",
            "    private static func empty(_ folder: String?, named name: String) {",
            "    private static func sendToTrash(_ folder: String?) {"))
        (work / "main.swift").write_text(DRIVER.replace("CLEANUP", cleanup.replace("private func clear", "func clear")))
        subprocess.run(["xcrun", "swiftc", "-O", str(work / "IncomingFolderOnQuit.swift"), str(work / "main.swift"),
                        "-o", str(work / "driver")], check=True)
        subprocess.run(["hdiutil", "create", "-quiet", "-size", "32m", "-fs", "APFS", "-volname", "HorosIncoming629",
                        "-type", "UDIF", str(image)], check=True)
        subprocess.run(["hdiutil", "attach", "-quiet", "-nobrowse", "-mountpoint", str(mount), str(image)], check=True)
        (mount / "empty/INCOMING.noindex").mkdir(parents=True)
        (mount / "dsstore/INCOMING.noindex").mkdir(parents=True)
        (mount / "dsstore/INCOMING.noindex/.DS_Store").write_bytes(b"\0" * 64)
        received = mount / "received/INCOMING.noindex"
        (received / "study é").mkdir(parents=True)
        (received / ".transfer.dcm").write_bytes(os.urandom(2048))
        (received / "study é" / "image.dcm").write_bytes(os.urandom(4096))
        digests = {p.relative_to(received): hashlib.sha256(p.read_bytes()).hexdigest()
                   for p in received.rglob("*") if p.is_file()}

        # Whole databases, for the cleanup itself.
        folders = {"TEMP.noindex": "part.dcm", "DECOMPRESSION.noindex": "converting.zip", "INCOMING.noindex": "waiting.dcm"}
        bytes_of = {}
        for database in ("quit", "preference", "reopens", "announced", "full", "closed", "finder", "stuck", "protected"):
            for folder, name in folders.items():
                if database == "finder" and folder == "DECOMPRESSION.noindex":
                    name = ".DS_Store"
                (mount / database / folder).mkdir(parents=True)
                bytes_of[database, folder] = os.urandom(3000)
                (mount / database / folder / name).write_bytes(bytes_of[database, folder])
        # A folder that cannot be moved.
        subprocess.run(["chflags", "uchg", str(mount / "stuck/DECOMPRESSION.noindex")], check=True)

        ran = subprocess.run([str(work / "driver"), str(mount)], check=True, capture_output=True, text=True)
        subprocess.run(["chflags", "nouchg", str(mount / "stuck/DECOMPRESSION.noindex")], check=True)
        output = ran.stdout
        in_trash = {p.read_bytes() for p in (mount / ".Trashes" / str(os.getuid())).rglob("*") if p.is_file()}

        def in_place(database, folder):
            path = mount / database / folder / folders[folder]
            return path.exists() and path.read_bytes() == bytes_of[database, folder]

        for folder in ("DECOMPRESSION.noindex", "INCOMING.noindex"):
            check(not in_place("quit", folder) and bytes_of["quit", folder] in in_trash,
                  f"an ordinary quit did not send {folder} to the volume's Trash with its contents intact")
        check((mount / "quit/INCOMING.noindex").is_dir(), "an ordinary quit left no incoming folder")
        check(not (mount / "quit/TEMP.noindex").exists() and bytes_of["quit", "TEMP.noindex"] not in in_trash,
              "an ordinary quit does not delete the receptions that did not end")
        for database in ("preference", "reopens"):
            for folder in folders:
                check(in_place(database, folder), f"{database}: {folder} did not stay as it was")
        for database in ("announced", "full", "closed", "protected"):
            for folder in ("DECOMPRESSION.noindex", "INCOMING.noindex"):
                check(in_place(database, folder), f"import paused ({database}): the queue in {folder} left its place")
            check(not (mount / database / "TEMP.noindex").exists(), f"import paused ({database}): the receptions that did not end stay")
        check(ran.stderr.count("2 received file(s) or folder(s) not imported yet stay in place") == 6,
              "the log does not count the files that stay for the next opening")
        check((mount / "finder/DECOMPRESSION.noindex/.DS_Store").exists(), "a conversion folder with only .DS_Store went to the Trash")
        check(in_place("stuck", "DECOMPRESSION.noindex"), "a conversion folder that cannot be moved lost its files")
        check(re.search(r"FAILED to send the received files of \S*stuck/DECOMPRESSION\.noindex to the Trash: \S", ran.stderr),
              "a conversion folder that cannot be moved is not in the log")
        answers = dict(line.split("\t", 1) for line in output.rstrip("\n").split("\n"))
        check("decision" not in answers, f"what stays on quitting is decided wrongly: {answers.get('decision')}")
        check(answers["empty"] == "-" and (mount / "empty/INCOMING.noindex").is_dir(), f"empty folder: {answers['empty']}")
        check(answers["dsstore"] == "-" and (mount / "dsstore/INCOMING.noindex/.DS_Store").exists(),
              f".DS_Store only: {answers['dsstore']}")
        check(answers["pending"] == "", f".DS_Store counted as pending: {answers['pending']!r}")
        check(answers["missing"] == "-", f"missing folder: {answers['missing']}")
        trashed = Path(answers["received"])
        check(not received.exists(), "received folder still in place")
        check(os.path.realpath(trashed).startswith(os.path.realpath(mount) + "/.Trashes/"),
              f"received folder went to {trashed}, not the volume's Trash")
        check(trashed.is_dir() and {p.relative_to(trashed): hashlib.sha256(p.read_bytes()).hexdigest()
                                    for p in trashed.rglob("*") if p.is_file()} == digests,
              "received files changed on the way to the Trash")
    finally:
        subprocess.run(["hdiutil", "detach", "-quiet", "-force", str(mount)], check=False)
        shutil.rmtree(work, ignore_errors=True)
        if not os.path.ismount(mount):
            shutil.rmtree(mount, ignore_errors=True)

if failures:
    print(f"{len(failures)} failure(s)")
    raise SystemExit(1)
print("PASS: empty and .DS_Store-only folders stay, a folder with received files goes whole to its volume's Trash, "
      "the conversion folder too, both stay while the import is paused, only TEMP.noindex is deleted, and one that cannot be moved stays and is logged")
