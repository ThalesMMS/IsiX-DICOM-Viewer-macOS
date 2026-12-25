"""Launch the isolated development bundle against a private database, headless.

`script/build_and_run.sh` builds, signs and opens the bundle through
LaunchServices, which sends the app's stderr nowhere. Scenario scripts that
must read what the app logged, choose a fresh database per case, or add
preferences to the argument domain run the bundle's executable directly with
the same isolation arguments instead. Nothing here touches the user's real
database, preferences domain, plugins folders or Trash: the plugins come from
"Isolated Plugins" in the test root, and `--LoadPlugin <bundle>` in the extra
arguments loads a given one.
"""
from __future__ import annotations

import os
import signal
import sqlite3
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "script"))
import development_process  # noqa: E402
DEVELOPMENT_APP = ROOT / "build/Development/HorosDevelopment.app"


def isolation_arguments(test_root: Path) -> list[str]:
    """The arguments build_and_run.sh passes, so a direct launch is equally isolated."""
    root = str(test_root)
    return ["-hideListenerError", "NO", "-moveToApplicationsFolderAlertSuppress", "YES",
            "-DATABASELOCATION", "1", "-DATABASELOCATIONURL", root,
            "-DEFAULT_DATABASELOCATION", "1", "-DEFAULT_DATABASELOCATIONURL", root,
            "-WebPortalDatabasePath", f"{root}/WebUsers.sql", "-AUTOCLEANINGSPACE", "NO",
            "-AUTOCLEANINGDATE", "NO", "-AUTOROUTINGACTIVATED", "NO", "-STORESCP", "NO", "-USESTORESCP", "NO",
            "-checkForUpdatesPlugins", "NO", "-SUEnableAutomaticChecks", "NO",
            "-IsolatedPluginsFolder", f"{root}/Isolated Plugins"]


def outdated_bundle(app: Path = DEVELOPMENT_APP) -> str | None:
    """Why `app` is not the application as built now, or None.

    The development bundle is a copy of a built product, signed again, which
    keeps the executable's LC_UUID. When no product of build/Build/Products has
    that UUID and one of them was linked after the copy, the bundle is of an
    earlier build: what it lacks says nothing of the tree, and a test that
    launches it would report as a defect what the build already has.
    """
    name = "Contents/MacOS/IsiX DICOM Viewer"

    def uuid(executable: Path) -> str | None:
        found = subprocess.run(["xcrun", "dwarfdump", "--uuid", str(executable)], capture_output=True, text=True)
        words = found.stdout.split()
        return words[1] if found.returncode == 0 and len(words) > 1 else None

    executable = app / name
    products = [path for path in (ROOT / "build/Build/Products").glob("*/IsiX DICOM Viewer.app/" + name) if path.is_file()]
    own = uuid(executable)
    if own is None or any(uuid(product) == own for product in products):
        return None
    newer = [product for product in products if product.stat().st_mtime > executable.stat().st_mtime]
    if not newer:
        return None
    built = " and ".join(sorted(product.parents[3].name for product in newer))
    return (f"{app} is a copy of an earlier build than the {built} of build/Build/Products: "
            "prepare it again with script/build_and_run.sh --verify")


def user_temporary_directory() -> str:
    return subprocess.run(["/usr/bin/getconf", "DARWIN_USER_TEMP_DIR"], capture_output=True,
                          text=True, check=True).stdout.strip()


def running_development_pids(app: Path = DEVELOPMENT_APP) -> list[int]:
    # The launcher's lookup compares the file each process runs, so a bundle of
    # another worktree that ends in the same path components is not this one.
    return development_process.development_processes(str(app / "Contents/MacOS/IsiX DICOM Viewer"))


def stop_pid(pid: int, timeout: float = 20.0) -> None:
    if development_process.terminate(pid, timeout):
        return
    try:
        os.kill(pid, signal.SIGKILL)
    except ProcessLookupError:
        pass


def stop_all(app: Path = DEVELOPMENT_APP) -> None:
    for pid in running_development_pids(app):
        stop_pid(pid)


def launch(test_root: Path, log: Path, extra_arguments: list[str] = (), app: Path = DEVELOPMENT_APP,
           environment: dict[str, str] | None = None) -> subprocess.Popen:
    test_root.mkdir(parents=True, exist_ok=True)
    log.parent.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ, TMPDIR=user_temporary_directory())
    env.update(environment or {})
    handle = open(log, "wb")
    return subprocess.Popen([str(app / "Contents/MacOS/IsiX DICOM Viewer")] + isolation_arguments(test_root) + list(extra_arguments),
                            stdout=handle, stderr=subprocess.STDOUT, env=env, start_new_session=True)


def stop(process: subprocess.Popen, timeout: float = 20.0) -> int | None:
    # A direct child answers kill(pid, 0) even after exiting until its
    # parent collects the status. Wait on our handle during the grace period.
    if process.poll() is not None:
        return process.returncode
    process.terminate()
    try:
        return process.wait(timeout=timeout)
    except subprocess.TimeoutExpired:
        process.kill()
    try:
        return process.wait(timeout=5)
    except subprocess.TimeoutExpired:
        return None


def wait_for(predicate, timeout: float, interval: float = 0.25, description: str = "condition"):
    """Poll a predicate with a hard deadline; return its last truthy value or raise."""
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        value = predicate()
        if value:
            return value
        time.sleep(interval)
    raise TimeoutError(f"timed out after {timeout:.0f} s waiting for {description}")


def database_folder(test_root: Path) -> Path:
    # A test root made under an earlier application name keeps that name.
    return next((test_root / n for n in ("IsiX Data", "IsiX DICOM Viewer Data", "Isis DICOM Viewer Data", "Horos Data") if (test_root / n).is_dir()), test_root / "IsiX Data")


def image_count(test_root: Path) -> int | None:
    sql = database_folder(test_root) / "Database.sql"
    if not sql.is_file():
        return None
    try:
        with sqlite3.connect(f"file:{sql}?mode=ro", uri=True, timeout=1) as connection:
            return connection.execute("SELECT COUNT(*) FROM ZIMAGE").fetchone()[0]
    except sqlite3.Error:
        return None
