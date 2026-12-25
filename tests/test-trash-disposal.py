#!/usr/bin/env python3
"""Trashing an item never deletes another one, and a failure leaves it in place.

Links NSFileManager (N2) - Swift, compiled with the classes it
calls into a library; the Objective-C .mm with --revision - and drives both
forms of -moveItemAtPathToTrash: on synthetic items:

  * a Unicode file and a nested Unicode folder go to the Trash with every byte;
  * two items with the same name both survive in the Trash;
  * empty, nil and missing paths, a refused move (read-only parent) and a
    read-only volume report failure and leave the source untouched;
  * on a second, disposable APFS volume the system chooses that volume's own
    Trash, and two same-named items trashed there both survive.

Only items this test creates are touched. Each is identified by a random name;
the ones the system put in the home Trash are moved back out by the path it
returned and removed from the scratch folder; the disk images are detached.

    python3 tests/test-trash-disposal.py                  # the Swift source, with the built objects it calls
    python3 tests/test-trash-disposal.py --revision REV   # NSFileManager+N2.mm at REV (before its move to Swift)

Against the revision before the fix only the void form exists, so only the
same-name scenario on the disposable volume runs - and it must fail.
"""
import argparse
import atexit
import hashlib
import json
import os
import plistlib
import shutil
import stat
import subprocess
import time
import sys
import tempfile
import unicodedata
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
# Plugin removal uses the same system Trash API exercised below. Keep this
# consumer wired to it: a privileged forced mv could replace an existing item.
plugin_source = (ROOT / "Horos/Sources/PluginManager.swift").read_text()
plugin_removal = plugin_source.split("public class func deletePlugin(withName", 1)[1].split("// MARK: plugins", 1)[0]
assert "trashing: { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }" in plugin_source
assert "PluginManager.folderChange().moveToTrash(pluginURL)" in plugin_removal
assert 'executeCommand("/bin/mv"' not in plugin_removal
assert "performFileOperation" not in plugin_removal
assert plugin_removal.index("moveToTrash(pluginURL") < plugin_removal.index("} catch {") < plugin_removal.index("askForRestartAfterPluginChanges()")
assert "return nil" in plugin_removal.split("} catch {", 1)[1].split("askForRestartAfterPluginChanges()", 1)[0]
sys.path.insert(0, str(ROOT / "tools"))
import object_probe  # noqa: E402
sys.path.insert(0, str(ROOT / "tests"))
import isix_modules  # noqa: E402

SOURCE = "Nitrogen/Sources/NSFileManager+N2.mm"  # --revision: the Objective-C before its move to Swift
HOME_TRASH = Path.home() / ".Trash"

parser = argparse.ArgumentParser()
parser.add_argument("--revision")
parser.add_argument("--configuration")
arguments = parser.parse_args()

scratch = Path(tempfile.mkdtemp(prefix="horos-trash-test-"))
# Removed however the test ends, skips included.
atexit.register(shutil.rmtree, scratch, ignore_errors=True)
if arguments.revision:
    configuration = arguments.configuration or "Debug"
    try:
        command = object_probe.compile_command(SOURCE, configuration)
    except (LookupError, FileNotFoundError) as error:
        print(f"needs a {configuration} build log with the compile command: {error}", file=sys.stderr)
        raise SystemExit(2)
    source = object_probe.revision_source(SOURCE, arguments.revision, scratch / "NSFileManager+N2.mm")
    obj = scratch / "NSFileManager+N2.o"
    object_probe.compile_source(command, source, obj)
else:
    # NSFileManager (N2) is Swift: its source and the Swift classes it calls
    # (N2DirectoryEnumerator, HorosStorageFailure) make one library.
    # IsiXStorage's path alias resolution resolves aliases for it.
    helpers = []
    bridging = scratch / "bridging.h"
    bridging.write_text('#define HOROS_BRIDGING_HEADER 1\n#import <Cocoa/Cocoa.h>\n'
                        '#import "N2DirectoryEnumerator.h"\n#import "NSFileManager+N2.h"\n')
    obj = object_probe.swift_dylib([ROOT / "Nitrogen/Sources/NSFileManager+N2.swift",
                                    ROOT / "Nitrogen/Sources/N2DirectoryEnumerator.swift",
                                    ROOT / "Horos/Sources/StorageFailure.swift"],
                                   helpers, scratch / "libNSFileManagerN2.dylib", bridging_header=bridging,
                                   include_dirs=(ROOT / "Nitrogen/Sources", ROOT / "Horos/Sources"),
                                   frameworks=("Cocoa",),
                                   # The extension is reached by selector only: load all of it.
                                   flags=[*isix_modules.module_flags("IsiXStorage", scratch / "modules",
                                                                     ["-target", "arm64-apple-macos15.0"]),
                                          "-Xlinker", "-all_load"])
probe = object_probe.link_probe(ROOT / "tools/probe-trash.m", [obj], scratch / "probe",
                                defines=() if obj.suffix == ".o" else ("HOROS_PROBE_SWIFT_FILE_MANAGER",))
print(f"object under test: {obj}")

failures = []
to_restore = []   # (path the system returned, expected digest) - moved back out at the end
home_leftovers = []  # exact home-Trash paths the old revision used, removed after checking their digest
images = []


def check(condition, message):
    if not condition:
        failures.append(message)
        print("FAIL:", message)


def digest(path: Path):
    if path.is_dir():
        entries = []
        for current, directories, files in os.walk(path):
            directories.sort()
            for name in sorted(files):
                item = Path(current) / name
                entries.append((str(item.relative_to(path)), hashlib.sha256(item.read_bytes()).hexdigest()))
        return hashlib.sha256(json.dumps(entries).encode()).hexdigest()
    return hashlib.sha256(path.read_bytes()).hexdigest()


def run(mode, path):
    output = subprocess.run([str(probe), mode, "<nil>" if path is None else str(path)],
                            check=True, capture_output=True, text=True).stdout
    return json.loads(output.strip().splitlines()[-1])


def unique(label):
    return f"horos-trash-test-{uuid.uuid4().hex[:12]}-{label}"


def make_file(folder: Path, name: str, size=4096):
    folder.mkdir(parents=True, exist_ok=True)
    path = folder / name
    path.write_bytes(os.urandom(size))
    return path


def make_folder(folder: Path, name: str):
    path = folder / name
    (path / "série" / "日本").mkdir(parents=True)
    (path / "série" / "日本" / "image.dcm").write_bytes(os.urandom(2048))
    (path / "notes.txt").write_text("synthetic")
    return path


def devices(image: Path):
    """The disk devices the system still has for this image, mounted or not."""
    info = plistlib.loads(subprocess.run(["hdiutil", "info", "-plist"], capture_output=True, check=True).stdout)
    wanted = os.path.realpath(image)
    return [entity["dev-entry"] for entry in info.get("images", [])
            if os.path.realpath(entry.get("image-path", "")) == wanted
            for entity in entry.get("system-entities", []) if "dev-entry" in entity]


def detach(image: Path):
    """Detach a disposable image until the system no longer has it. Right after
    a write the volume can still be held (hdiutil exits 16, resource busy), and
    a busy detach can unmount the volume yet leave its disk attached: wait and
    try again on the disk itself, then force."""
    for attempt in range(10):
        attached = devices(image)
        if not attached:
            return True
        subprocess.run(["hdiutil", "detach", "-quiet", min(attached, key=len)], capture_output=True)
        time.sleep(0.5)
    for device in devices(image):
        subprocess.run(["hdiutil", "detach", "-quiet", "-force", device], capture_output=True)
    return not devices(image)


def attach(label, readonly_with=None):
    image = scratch / f"{label}.dmg"
    mount = scratch / f"mnt-{label}"
    mount.mkdir()
    subprocess.run(["hdiutil", "create", "-quiet", "-size", "64m", "-fs", "APFS", "-volname", f"HorosTrash{label}",
                    "-type", "UDIF", str(image)], check=True)
    # Registered before anything can fail, so that the cleanup detaches it.
    images.append(image)
    if readonly_with:
        subprocess.run(["hdiutil", "attach", "-quiet", "-nobrowse", "-mountpoint", str(mount), str(image)], check=True)
        for name, data in readonly_with.items():
            (mount / name).write_bytes(data)
        assert detach(image), f"the {label} image could not be detached after writing it"
        mount.mkdir(exist_ok=True)
        subprocess.run(["hdiutil", "attach", "-quiet", "-readonly", "-nobrowse", "-mountpoint", str(mount), str(image)],
                       check=True)
    else:
        subprocess.run(["hdiutil", "attach", "-quiet", "-nobrowse", "-mountpoint", str(mount), str(image)], check=True)
    return mount


def volume_trash_items(mount: Path, prefix: str):
    """Items under this user's folder of a disposable volume's Trash.

    `.Trashes` itself is write-and-search only (1333), so it cannot be listed;
    the per-user folder inside it can.
    """
    folder = mount / ".Trashes" / str(os.getuid())
    return [folder / name for name in os.listdir(folder) if name.startswith(prefix)] if folder.is_dir() else []


try:
    if not arguments.revision:
        home = scratch / "home"
        # 1-2. A Unicode file and a nested Unicode folder keep every byte.
        for label, item in [("file", make_file(home, unique(unicodedata.normalize("NFC", "exame é.dcm")))),
                            ("nfd-folder", make_folder(home, unique(unicodedata.normalize("NFD", "série é"))))]:
            before = digest(item)
            answer = run("trash", item)
            check(answer["ok"] and answer["error"] is None, f"{label}: {answer}")
            if answer["ok"]:
                resulting = Path(answer["resulting"])
                to_restore.append((resulting, before))
                check(not item.exists(), f"{label}: the source is still there")
                check(resulting.parent == HOME_TRASH, f"{label}: went to {resulting.parent}, not the home Trash")
                check(resulting.exists() and digest(resulting) == before, f"{label}: contents changed in the Trash")

        # 3. Two items with the same name both survive, with their own contents.
        name = unique("same.dcm")
        first, second = make_file(home / "a", name), make_file(home / "b", name)
        digests = [digest(first), digest(second)]
        answers = [run("trash", first), run("trash", second)]
        check(all(a["ok"] for a in answers), f"same name: {answers}")
        if all(a["ok"] for a in answers):
            paths = [Path(a["resulting"]) for a in answers]
            to_restore.extend(zip(paths, digests))
            check(paths[0] != paths[1], f"same name: both ended at {paths[0]}")
            check(all(p.exists() and digest(p) == d for p, d in zip(paths, digests)),
                  "same name: an earlier item was replaced or changed")

        # 4-5. Empty, nil and missing paths fail without effects.
        for label, value in [("empty", ""), ("nil", None), ("missing", str(home / unique("absent")))]:
            answer = run("trash", value)
            check(not answer["ok"] and answer["resulting"] is None and answer["error"], f"{label}: {answer}")
            check(run("trash-void", value) == {"exists_after": False}, f"{label}: void form misbehaved")

        # 6. A move the file system refuses leaves the item where it was.
        locked = home / "locked"
        item = make_file(locked, unique("kept.dcm"))
        before = digest(item)
        os.chmod(locked, stat.S_IRUSR | stat.S_IXUSR)
        try:
            answer = run("trash", item)
            void = run("trash-void", item)
        finally:
            os.chmod(locked, stat.S_IRWXU)
        check(not answer["ok"] and answer["error"], f"refused: reported success {answer}")
        check(item.exists() and digest(item) == before, "refused: the item was altered or removed")
        check(void == {"exists_after": True}, f"refused: void form lost the item {void}")

        # 7. A second volume: the system uses that volume's Trash.
        volume = attach("rw")
        item = make_file(volume, unique("volume é.dcm"))
        folder = make_folder(volume, unique("volume-folder"))
        for label, source in [("volume file", item), ("volume folder", folder)]:
            before = digest(source)
            answer = run("trash", source)
            check(answer["ok"], f"{label}: {answer}")
            if answer["ok"]:
                resulting = Path(answer["resulting"])
                check(os.path.realpath(resulting).startswith(os.path.realpath(volume) + "/"),
                      f"{label}: went to {resulting}, off its volume")
                check(resulting.exists() and digest(resulting) == before, f"{label}: contents changed")
                check(not source.exists(), f"{label}: source still there")

        # 8. A read-only volume: failure, source untouched.
        name = unique("readonly.dcm")
        payload = os.urandom(1024)
        readonly = attach("ro", readonly_with={name: payload})
        answer = run("trash", readonly / name)
        check(not answer["ok"] and answer["error"], f"read-only: {answer}")
        check((readonly / name).read_bytes() == payload, "read-only: the item changed")

    # 9. Same name twice through the void form, on a disposable volume: both
    #    items must still exist somewhere in a Trash. The revision before the
    #    fix deleted the first one to make room for the second.
    shared = attach("void")
    name = unique("void-same.dcm")
    first, second = make_file(shared / "one", name), make_file(shared / "two", name)
    digests = {digest(first), digest(second)}
    for item in (first, second):
        answer = run("trash-void", item)
        check(answer == {"exists_after": False}, f"void same name: {item} was not trashed ({answer})")
    survivors = volume_trash_items(shared, name.rsplit(".", 1)[0])
    home_copy = HOME_TRASH / name
    if home_copy.exists():
        home_leftovers.append(home_copy)
        survivors.append(home_copy)
    found = {digest(path) for path in survivors if path.is_file()}
    check(found == digests, f"void same name: {len(digests - found)} of 2 items no longer exist anywhere")
finally:
    for resulting, expected in to_restore:
        if resulting.exists() and digest(resulting) == expected:
            back = scratch / "restored" / resulting.name
            back.parent.mkdir(parents=True, exist_ok=True)
            shutil.move(str(resulting), str(back))
    for leftover in home_leftovers:
        # Created by this test under a random name and checked by content above.
        if leftover.name.startswith("horos-trash-test-") and leftover.is_file():
            leftover.unlink()
    for image in images:
        detach(image)
    shutil.rmtree(scratch, ignore_errors=True)

if failures:
    print(f"{len(failures)} failure(s)")
    raise SystemExit(1)
print("PASS: Unicode file and folder, same name twice, empty/nil/missing, refused move, second volume, "
      "read-only volume, void form keeps both same-named items")
