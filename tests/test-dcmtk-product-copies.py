#!/usr/bin/env python3
"""Every release channel ships the DCMTK tools of the current compilation.

The GitHub and App Store channels share the intermediates of DCMTK and keep
their own copy of its command line tools and dictionary. This runs the real
CMake.sh and Make.sh in a throwaway project, with stand-ins for the source
archive, cmake, make, the JPEG-LS isolation and the print helper, and changes
the pinned source between builds of the two channels. Nothing is compiled.
"""
from pathlib import Path
import os
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
TOOLS = ('dcmdump', 'dcmpsprt', 'dsr2html', 'echoscu', 'HorosStoredPrint', 'dicom.dic')


def write(path, text, mode=0o644):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    path.chmod(mode)


with tempfile.TemporaryDirectory(prefix='dcmtk-copies-') as directory:
    base = Path(directory)
    project = base / 'project'
    recipe = project / 'Horos/Scripts/DCMTK'
    recipe.mkdir(parents=True)
    for name in ('CMake.sh', 'Make.sh'):
        shutil.copy(root / 'Horos/Scripts/DCMTK' / name, recipe / name)
    shutil.copy(root / 'Horos/Scripts/dependency-hash.sh', project / 'Horos/Scripts/dependency-hash.sh')
    for name in ('main.swift', 'HorosStoredPrintBridge.h', 'HorosStoredPrintBridge.mm'):
        write(project / 'DICOMPrint/Helper' / name, 'helper\n')
    write(project / 'tools/isolate-dcmtk-jpegls.py', '')
    write(recipe / 'BuildStoredPrint.sh', 'cp "$1/pin" "$4"\n')
    # The resolver of the pinned archive: the pin is one word, found in every file.
    write(project / 'Horos/Scripts/external-inputs.sh', '''#!/bin/sh
set -e
prefix="$3"
mkdir -p "$prefix/share" "$prefix/source/CMake" "$prefix/source/dcmdata/data" \\
    "$prefix/source/dcmjpls/docs" "$prefix/source/dcmjpeg/docs"
for name in share/source.json source/CMakeLists.txt source/CMake/dcmtkPrepare.cmake source/COPYRIGHT \\
    source/dcmdata/data/dicom.dic source/dcmjpls/docs/License.txt source/dcmjpeg/docs/ijg_readme.txt; do
    cp "$PROJECT_DIR/pin" "$prefix/$name"
done
echo "$prefix/source"
''')
    binaries = base / 'bin'
    write(binaries / 'pkg-config', '#!/bin/sh\n', 0o755)
    write(binaries / 'cmake', '''#!/bin/sh
[ "$1" != --version ] || { echo "cmake version 0"; exit 0; }
echo cmake >> "$CALLS"
cp "$1/CMakeLists.txt" Makefile
''', 0o755)
    write(binaries / 'make', '''#!/bin/sh
set -e
echo make >> "$CALLS"
[ "$MAKE_FAILS" != 1 ] || exit 1
install="$TARGET_TEMP_DIR/Install"
mkdir -p "$install/bin" "$install/lib" "$install/include" "$install/share"
cp Makefile "$install/pin"
cp Makefile "$install/include/header.h"
for name in dcmdump dcmpsprt dsr2html echoscu; do cp Makefile "$install/bin/$name"; done
''', 0o755)
    intermediates = base / 'Intermediates.noindex/Release'
    write(intermediates / 'OpenSSL.build/Source/share/source.json', '{}\n')
    calls = base / 'calls'

    def build(channel, pin, fails=False):
        """Runs both phases as the DCMTK target does; returns what was run."""
        (project / 'pin').write_text(pin + '\n')
        calls.write_text('')
        environment = dict(
            os.environ, PATH=str(binaries) + os.pathsep + os.environ['PATH'], CALLS=str(calls),
            MAKE_FAILS='1' if fails else '0', PROJECT_DIR=str(project), TARGET_NAME='DCMTK',
            CONFIGURATION='Release', ARCHS='arm64', NATIVE_ARCH_ACTUAL='arm64',
            MACOSX_DEPLOYMENT_TARGET='15.0', OTHER_CFLAGS='', OTHER_CPLUSPLUSFLAGS='',
            PROJECT_TEMP_DIR=str(base / 'Intermediates.noindex'), CONFIGURATION_TEMP_DIR=str(intermediates),
            TARGET_TEMP_DIR=str(intermediates / 'DCMTK.build'), BUILT_PRODUCTS_DIR=str(base / channel))
        for script in ('CMake.sh', 'Make.sh'):
            result = subprocess.run(['/bin/sh', str(recipe / script)], env=environment, cwd=project,
                                    capture_output=True, text=True, timeout=60)
            if result.returncode:
                assert fails and script == 'Make.sh', script + ' failed:\n' + result.stderr
        return calls.read_text().split()

    def versions(channel):
        return {(base / channel / 'DCMTK' / name).read_text().strip() for name in TOOLS}

    # The two channels, then a new pin that the App Store channel builds first.
    assert build('github', 'A') == ['cmake', 'make'] and versions('github') == {'A'}
    build('appstore', 'A')
    assert versions('appstore') == {'A'}
    build('appstore', 'B')
    assert versions('appstore') == {'B'}
    assert build('github', 'B') == ['make'], 'a stale copy only needs the installation repeated'
    assert versions('github') == {'B'}, 'the GitHub channel kept the tools of the previous compilation'
    print('PASS: a pin built first by one channel also reaches the tools of the other')

    for channel in ('github', 'appstore'):
        marker = base / channel / 'DCMTK/dcmdump'
        before = marker.stat().st_mtime_ns
        assert build(channel, 'B') == [] and marker.stat().st_mtime_ns == before, channel
    print('PASS: a second build without changes neither compiles nor copies')

    # A copy made before the record existed.
    (base / 'github/DCMTK/.buildhash').unlink()
    (base / 'github/DCMTK/dcmdump').write_text('old\n')
    assert build('github', 'B') == ['make'] and versions('github') == {'B'}
    assert build('github', 'B') == []
    print('PASS: a copy without a record is refreshed once')

    # A refresh that stops halfway is not taken for the new compilation.
    build('appstore', 'C')
    assert build('github', 'C', fails=True) == ['make']
    assert build('github', 'C') == ['make'] and versions('github') == {'C'}
    print('PASS: an interrupted refresh is repeated')
