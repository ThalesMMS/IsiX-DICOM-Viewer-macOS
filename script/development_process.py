#!/usr/bin/env python3
"""Find or quit the development instance that runs from one checkout.

usage: development_process.py list|quit EXECUTABLE

EXECUTABLE is the development executable of the calling checkout, for example
build/Development/HorosDevelopment.app/Contents/MacOS/IsiX DICOM Viewer.

`ps` reports an executable as it was invoked, so an instance started by a
relative path does not equal the absolute one, and every worktree ends in the
same build/Development/... components. Comparing the spelling either misses the
relative launch or takes the instance of another worktree for this one. The
kernel knows which file each process runs: that path, resolved, is compared
with the resolved EXECUTABLE, so only this checkout's bundle matches - not the
installed application and not another checkout's development bundle.

list prints "Development process: PID" per match and exits 1 without one.
quit sends SIGTERM to each match and waits for it to end, exiting 1 if one stays.
"""
from contextlib import closing
import ctypes
import os
import select
import signal
import subprocess
import sys

PROC_PIDPATHINFO_MAXSIZE = 4096
_libc = ctypes.CDLL(None, use_errno=True)


def running_executable(pid):
    """The resolved path of the file PID executes, or None when it cannot be read."""
    buffer = ctypes.create_string_buffer(PROC_PIDPATHINFO_MAXSIZE)
    length = _libc.proc_pidpath(pid, buffer, len(buffer))
    if length <= 0:
        return None
    return os.path.realpath(os.fsdecode(buffer.raw[:length]))


def development_processes(executable):
    target = os.path.realpath(executable)
    name = os.path.basename(target)
    matches = []
    for line in subprocess.check_output(['/bin/ps', '-axo', 'pid=,comm='], text=True).splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) != 2 or os.path.basename(parts[1]) != name:
            continue
        pid = int(parts[0])
        path = running_executable(pid)
        # Without the kernel's answer only the exact absolute spelling is this
        # bundle for certain; a shared suffix is not.
        if path == target or (path is None and parts[1] == target):
            matches.append(pid)
    return matches


def terminate(pid, timeout):
    """Send SIGTERM and observe exit without collecting the parent's status."""
    # A terminated process still answers kill(pid, 0) until its parent waits.
    # Subscribe before signalling so even an immediate exit reaches the queue.
    event = select.kevent(pid, filter=select.KQ_FILTER_PROC,
                          flags=select.KQ_EV_ADD | select.KQ_EV_ONESHOT, fflags=select.KQ_NOTE_EXIT)
    with closing(select.kqueue()) as queue:
        try:
            queue.control([event], 0, 0)
            os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            return True
        return bool(queue.control(None, 1, max(0, timeout)))


def main():
    if len(sys.argv) != 3 or sys.argv[1] not in ('list', 'quit'):
        print(__doc__.strip().splitlines()[2], file=sys.stderr)
        return 2
    matches = development_processes(sys.argv[2])
    if sys.argv[1] == 'list':
        for pid in matches:
            print('Development process:', pid)
        return 0 if matches else 1
    for pid in matches:
        if not terminate(pid, timeout=5):
            print('Development process did not stop; build not started.', file=sys.stderr)
            return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
