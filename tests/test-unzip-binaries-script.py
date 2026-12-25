#!/usr/bin/env python3
"""The phases that expand and pack the archives of Binaries/ fail when they do not do their work.

Runs the real Unzip.sh in a scratch checkout with small synthetic archives, and
the real text of the phase that packs the portable viewer's resources:

  * a corrupt or missing archive fails the phase, naming it, and leaves what was
    expanded before as it was;
  * after an expansion cut short, by the script itself or by an earlier one that
    left a partial file with today's date, the next run leaves every file equal
    to the archive's;
  * a run with nothing new changes no date;
  * the viewer's phase fails without its resources folder, and packs nothing.
"""
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = "Horos/Scripts/Horos/Unzip.sh"
WEASIS = "weasis-portable-1.0.zip"
ARCHIVES = {
    "DB_Previous_Models.zip": {"DB_Previous_Models/one.mom": b"1" * 15866, "DB_Previous_Models/two.mom": b"2" * 900},
    "PAGES.zip": {"PAGES/F2x2.template/index.xml.gz": os.urandom(5000), "PAGES/._F2x2.template": b"fork"},
    "OsiriXReport.template.zip": {"OsiriX Report.template/index.xml.gz": b"report" * 50,
                                  "__MACOSX/OsiriX Report.template/._x": b"fork"},
    WEASIS: {"weasis/felix.jar": os.urandom(9000), "Autorun.inf": b"[autorun]",
             "weasis/__MACOSX/._felix.jar": b"fork", "viewer-mac.app/Contents/Info.plist": b"<plist/>"},
}
DROPPED = re.compile(r"__MACOSX|/\._|viewer-mac\.app")


def pack(path, files):
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as archive:
        for name, data in files.items():
            archive.writestr(zipfile.ZipInfo(name, (2010, 5, 4, 12, 0, 0)), data)


def expected():
    return {("weasis/" if archive == WEASIS else "") + name: data
            for archive, files in ARCHIVES.items() for name, data in files.items() if not DROPPED.search(name)}


def tree(binaries):
    """Every file the archives gave; the script's own folder is hidden."""
    return {str(p.relative_to(binaries)): p.read_bytes() for p in binaries.rglob("*")
            if p.is_file() and p.parent != binaries and ".unzip" not in p.parts}


def dates(binaries):
    return {str(p): p.stat().st_mtime_ns for p in binaries.rglob("*") if ".unzip" not in p.parts}


with tempfile.TemporaryDirectory(prefix="unzip-binaries-") as directory:
    checkout = Path(directory) / "a checkout"
    binaries = checkout / "Binaries"
    (checkout / SCRIPT).parent.mkdir(parents=True)
    binaries.mkdir()
    shutil.copy(ROOT / SCRIPT, checkout / SCRIPT)
    # The validator has its own test; here its stage only has to succeed.
    (checkout / SCRIPT).with_name("stage-dciodvfy.py").write_text("")
    for name, files in ARCHIVES.items():
        pack(binaries / name, files)

    def run(path=None):
        environment = {k: v for k, v in os.environ.items() if k != "BUILT_PRODUCTS_DIR"}
        environment.update(SRCROOT=str(checkout), PATH=path or os.environ["PATH"])
        return subprocess.run(["sh", SCRIPT], cwd=checkout, env=environment, capture_output=True, text=True, timeout=60)

    def whole(case):
        result = run()
        assert result.returncode == 0, f"{case}: {result.stdout}{result.stderr}"
        got, want = tree(binaries), expected()
        assert got == want, f"{case}: {sorted(k for k in got.keys() | want.keys() if got.get(k) != want.get(k))}"

    # What an interrupted build left before: a partial file dated today, and no stamp.
    (binaries / "DB_Previous_Models").mkdir()
    (binaries / "DB_Previous_Models/one.mom").write_bytes(b"1" * 1000)
    whole("partial file of an earlier build")
    assert os.access(binaries / "weasis/weasis/felix.jar", os.X_OK)

    before = dates(binaries)
    time.sleep(1.1)
    whole("second run")
    assert dates(binaries) == before, "a run with nothing new changed a date"

    # The same damage once the archive has been expanded and stamped.
    (binaries / "DB_Previous_Models/one.mom").write_bytes(b"1" * 1000)
    (binaries / "PAGES/F2x2.template/index.xml.gz").unlink()
    shutil.rmtree(binaries / "weasis/weasis")
    whole("files cut short and removed")

    # Cut short while the script expands: an unzip that writes half a file and hangs.
    ARCHIVES["DB_Previous_Models.zip"]["DB_Previous_Models/one.mom"] = b"3" * 20000
    pack(binaries / "DB_Previous_Models.zip", ARCHIVES["DB_Previous_Models.zip"])
    slow = Path(directory) / "slow"
    slow.mkdir()
    reached = Path(directory) / "reached"
    (slow / "unzip").write_text('#!/bin/sh\nwhile [ "$1" != -d ]; do shift; done\nmkdir -p "$2/DB_Previous_Models"\n'
                                f'printf 333 > "$2/DB_Previous_Models/one.mom"\ntouch "{reached}"\nexec sleep 60\n')
    (slow / "unzip").chmod(0o755)
    before = tree(binaries)
    build = subprocess.Popen(["sh", SCRIPT], cwd=checkout, start_new_session=True,
                             env={**os.environ, "SRCROOT": str(checkout), "PATH": f"{slow}:{os.environ['PATH']}"})
    try:
        limit = time.monotonic() + 30
        while not reached.exists() and time.monotonic() < limit:
            time.sleep(0.05)
        assert reached.exists(), "the script never ran unzip"
    finally:
        os.killpg(build.pid, signal.SIGKILL)
        build.wait()
    assert tree(binaries) == before, "a partial file reached Binaries/"
    whole("expansion cut short")

    # An archive that cannot be read fails the phase and names itself.
    for name in ARCHIVES:
        archive = binaries / name
        good = archive.read_bytes()
        before = tree(binaries)
        archive.write_bytes(good[:len(good) // 2])
        result = run()
        assert result.returncode != 0 and f"error: Binaries/{name}" in result.stderr, (name, result)
        archive.unlink()
        result = run()
        shown = "weasis-portable" if name == WEASIS else name
        assert result.returncode != 0 and f"error: Binaries/{shown}" in result.stderr, (name, result)
        assert tree(binaries) == before, f"{name}: a failed expansion changed what was there"
        archive.write_bytes(good)
    whole("archives back")

    # The phase of the portable viewer, as Xcode runs it: in the checkout, with the product elsewhere.
    project = (ROOT / "Horos.xcodeproj/project.pbxproj").read_text()
    body = re.search(r"7183153F161065BE0098576F /\* [^*]* \*/ = \{(.*?)\n\t\t\};", project, re.S).group(1)
    lines = re.findall(r'^\t+"(.*)",$', re.search(r"shellScript = \((.*?)\n\t\t\t\);", body, re.S).group(1), re.M)
    phase = "\n".join(line.replace('\\"', '"') for line in lines)
    (checkout / "Horos/Resources").mkdir()
    (checkout / "Horos/Resources/weasis-ext-config.properties").write_text("config")
    products = Path(directory) / "products"
    viewer = products / "App.app/Contents/Resources/weasis/weasis"
    environment = {**os.environ, "PROJECT_DIR": str(checkout), "TARGET_BUILD_DIR": str(products),
                   "UNLOCALIZED_RESOURCES_FOLDER_PATH": "App.app/Contents/Resources"}

    def pack_viewer():
        return subprocess.run(["/bin/sh", "-c", phase], cwd=checkout, env=environment,
                              capture_output=True, text=True, timeout=60)

    for present in ([], ["conf"], ["resources"]):
        shutil.rmtree(products, ignore_errors=True)
        products.mkdir()
        for folder in present:
            (viewer / folder).mkdir(parents=True)
        if "resources" in present:
            (viewer / "resources/luts.txt").write_text("luts")
        result = pack_viewer()
        assert result.returncode != 0, f"the phase passed with only {present}"
        assert not list(Path(directory).rglob("resources.zip")), f"the phase packed something with only {present}"
    (viewer / "conf").mkdir()
    for attempt in range(2):
        result = pack_viewer()
        assert result.returncode == 0, result.stdout + result.stderr
        assert "luts.txt" in zipfile.ZipFile(viewer / "resources.zip").namelist()
    assert (viewer / "conf/ext-config.properties").read_text() == "config"

print("PASS: archives expanded whole or not at all, dates kept, failures named, viewer resources packed in place")
