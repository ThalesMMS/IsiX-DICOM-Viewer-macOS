"""Small disposable volumes, for what a full disk does to the code under test."""
from contextlib import contextmanager
from pathlib import Path
import subprocess
import tempfile
import time


@contextmanager
def small_volume(directory, file_system, megabytes=32):
    """The mount point, `hfs` or `apfs`, of a new volume of `file_system` ('HFS+' or 'APFS') on an image in
    `directory`, detached and deleted at the end. It is under /private/tmp, whatever TMPDIR says: a volume that
    ignores owners, as an external disk does, refuses a mount to a user who is not root."""
    name = file_system.lower().rstrip('+')
    image, folder = Path(directory) / (name + '.dmg'), Path(tempfile.mkdtemp(prefix='isix-volume-', dir='/private/tmp'))
    mount = folder / name
    mount.mkdir()
    subprocess.run(['hdiutil', 'create', '-quiet', '-size', '%dm' % megabytes, '-fs', file_system,
                    '-volname', 'IsiXTest', str(image)], check=True, timeout=120)
    try:
        subprocess.run(['hdiutil', 'attach', '-quiet', '-nobrowse', '-mountpoint', str(mount), str(image)], check=True, timeout=120)
        yield mount
    finally:
        # Just after a write the volume can still be held.
        for attempt in range(5):
            force = ['-force'] if attempt == 4 else []
            if subprocess.run(['hdiutil', 'detach', '-quiet', *force, str(mount)], capture_output=True, timeout=120).returncode == 0:
                break
            if not mount.is_mount():
                break
            time.sleep(1)
        image.unlink(missing_ok=True)
        # Only empty folders: nothing of a volume that stayed mounted is touched.
        for left in (mount, folder):
            try:
                left.rmdir()
            except OSError:
                pass
