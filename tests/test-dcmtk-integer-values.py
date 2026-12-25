#!/usr/bin/env python3
"""Exercise the installed toolkit's numeric VR boundaries and a dataset round trip."""
import argparse
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

from dcmtk_build import codec_slice, dcmtk_flags

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--arch', choices=['arm64', 'x86_64'])
args = parser.parse_args()
probe = r'''
#include "dcmtk/config/osconfig.h"
#include "dcmtk/dcmdata/dctk.h"
#include <cassert>
#include <limits>
#include <string>

int main(int argc, char **argv) {
    DcmFileFormat file;
    auto &data = *file.getDataset();
    DcmIntegerString number(DCM_InstanceNumber);
    Sint32 value = 0;
    for (const char *v : {"2147483648", "-2147483649", "4294967297"}) {
        assert(number.putString(v).good());
        assert(number.getSint32(value).bad());
    }
    for (auto v : {std::numeric_limits<Sint32>::min(), std::numeric_limits<Sint32>::max()}) {
        assert(number.putString(std::to_string(v).c_str()).good());
        assert(number.getSint32(value).good() && value == v);
    }
    DcmUnsignedShort rows(DCM_Rows);
    assert(rows.putString("65536").bad());
    assert(rows.putString("65535").good());
    assert(data.insert(new DcmUnsignedShort(rows)).good());
    assert(data.insert(new DcmIntegerString(number)).good());
    assert(data.putAndInsertString(DCM_SOPClassUID, UID_SecondaryCaptureImageStorage).good());
    assert(data.putAndInsertString(DCM_SOPInstanceUID, "2.25.1780900101").good());
    assert(file.saveFile(argv[1], EXS_LittleEndianExplicit).good());
    DcmFileFormat reopened;
    assert(reopened.loadFile(argv[1]).good());
    Uint16 result = 0;
    assert(reopened.getDataset()->findAndGetUint16(DCM_Rows, result).good() && result == 65535);
    assert(reopened.getDataset()->findAndGetSint32(DCM_InstanceNumber, value).good());
    assert(value == std::numeric_limits<Sint32>::max());
}
'''
with TemporaryDirectory() as folder:
    exe = Path(folder) / 'check'
    flags = codec_slice(args.arch)
    subprocess.run(['xcrun', 'clang++', '-std=c++17', *flags, '-x', 'c++', '-', '-x', 'none',
                    *dcmtk_flags(), '-o', str(exe)], input=probe, text=True, check=True)
    subprocess.run([str(exe), str(exe.with_suffix('.dcm'))], check=True)
print('PASS: IS and US limits and DICOM save/reopen')
