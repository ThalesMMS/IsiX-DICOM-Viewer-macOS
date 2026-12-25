#!/usr/bin/env python3
"""A probe can replace an app class without loading its Swift categories or subclasses.

Build small object files with the symbols the link helpers inspect. Exercise
the same cached objects with a real ROI, a probe ROI, then a real ROI again.
"""
from pathlib import Path
import os
import shutil
import subprocess
import tempfile

import app_object_probe
import harness_cache

if not shutil.which('xcrun'):
    print('skipped: needs xcrun (clang, nm)')
    raise SystemExit(2)


def make_object(folder, name, defines, needs=''):
    path = folder / f'{name}.o'
    symbols = '.data\n'
    for symbol in defines.split():
        # Any datum: nothing is linked here, and a zeroed one is a placeholder's.
        symbols += f'.globl {symbol}\n{symbol}:\n.quad 1\n'
    for symbol in needs.split():
        symbols += f'.quad {symbol}\n'
    subprocess.run(['xcrun', 'clang', '-c', '-x', 'assembler', '-', '-o', path], input=symbols, text=True, check=True)
    path.with_suffix('.swiftdeps').touch()
    return path


with tempfile.TemporaryDirectory(prefix='horos-probe-classes-') as work:
    folder = Path(work).resolve()
    os.environ['HOROS_TEST_HARNESS_CACHE'] = str(folder / 'cache')
    harness_cache.BUILD = folder
    pix = make_object(folder, 'DCMPix', '_pixel')
    make_object(folder, 'DCMPix+CAPI', '_bridge')
    make_object(folder, 'DCMPix+ROIMeasure', '_measure', '_label _category _length _path _other _view')
    make_object(folder, 'ROI', '_$s5Horos3ROICN _OBJC_METACLASS_$_ROI')
    make_object(folder, 'ROI+Label', '_label', '_$s5Horos3ROICN')
    make_object(folder, 'Annotation', '_category __CATEGORY_ROI_$_Horos1', '_$s5Horos3ROICN')
    make_object(folder, 'Length', '_length _OBJC_METACLASS_$_Length', '_$s5Horos3ROICN _OBJC_METACLASS_$_ROI')
    make_object(folder, 'Path', '_path', '_OBJC_METACLASS_$_Length')
    make_object(folder, 'Other', '_other')
    make_object(folder, 'DCMView', '_view')

    common = {'DCMPix+CAPI', 'DCMPix+ROIMeasure', 'Other'}
    real = common | {'ROI', 'ROI+Label', 'Annotation', 'Length', 'Path'}
    for replacements, expected in [((), real), (('ROI',), common), ((), real)]:
        actual = {obj.stem for obj in app_object_probe.dcmpix_extensions(pix, replacements)}
        if actual != expected:
            raise SystemExit(f'FAIL: replacements {replacements}, expected {sorted(expected)}, got {sorted(actual)}')

print('PASS: the same build links the real ROI hierarchy only when the probe leaves it in place')
