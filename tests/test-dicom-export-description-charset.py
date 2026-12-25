#!/usr/bin/env python3
"""The series an export writes has the description it was given, in any script.

DICOMExport writes over the attributes of its source, whose texts are in the
character set the source declares. A description that has no place there was
written empty, without a word: a dash or a Japanese title over an exam in
Latin-1, and a Japanese title over a Japanese exam, whose first term is empty.

DICOMExport.swift and DICOMExport+Dataset.swift are compiled as they are written
(tests/dicom_export_harness.py; exit 2 without the DCMTK of the Debug build),
and pydicom reads what they write:

- a description that fits, in any term of the source's character set: that set
  stays as the source declares it;
- one that does not: the file is in UTF-8, with the other texts of the source
  converted, those of its sequences and the ones written back included;
- the same over a source with a text that cannot be converted: every byte of
  the source's texts stays, and the description is in ASCII, not empty.
"""
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import python_with  # noqa: E402

python_with.require('import pydicom')
import pydicom  # noqa: E402
from pydicom.dataset import Dataset, FileMetaDataset  # noqa: E402
from pydicom.uid import ExplicitVRLittleEndian  # noqa: E402
from dicom_export_harness import build, driver  # noqa: E402

DRIVER = r'''
import Foundation

UserDefaults.standard.set(true, forKey: "useDCMTKForDicomExport")
let exporter = DICOMExport()
var pixels = [UInt8](repeating: 7, count: 24)
let arguments = Array(CommandLine.arguments.dropFirst())
for index in stride(from: 0, to: arguments.count, by: 3) {
    exporter.setSourceFile(arguments[index])
    exporter.setModalityAsSource(true)
    exporter.setSeriesDescription(arguments[index + 2])
    let written = pixels.withUnsafeMutableBufferPointer { buffer -> Bool in
        _ = exporter.setPixelData(buffer.baseAddress, samplesPerPixel: 1, bitsPerSample: 16, width: 4, height: 3)
        return exporter.writeDCMFile(arguments[index + 1]) != nil
    }
    if !written { print("not written: " + arguments[index + 1]); exit(1) }
}
'''
KANJI = 'Yamada^Tarou=山田^太郎=やまだ^たろう'
# What: character set, name, another text, description, character set written (None: ASCII takes its place).
CASES = [
    ('a Japanese title over Latin-1', 'ISO_IR 100', 'João^da Silva', 'Crânio', 'ROIとキー画像', 'ISO_IR 192'),
    ('a dash over Latin-1', 'ISO_IR 100', 'João^da Silva', 'Crânio', 'Zwischenablage – 2026', 'ISO_IR 192'),
    ('an accent over Latin-1', 'ISO_IR 100', 'João^da Silva', 'Crânio', 'Série pós', 'ISO_IR 100'),
    ('a Japanese title over a Japanese exam', ['', 'ISO 2022 IR 87'], KANJI, '頭部', 'ROIとキー画像', ['', 'ISO 2022 IR 87']),
    ('a Korean title over a Japanese exam', ['', 'ISO 2022 IR 87'], KANJI, '頭部', 'ROI 및 핵심 이미지', 'ISO_IR 192'),
    ('an Arabic title over UTF-8', 'ISO_IR 192', 'João^da Silva', 'Crânio', 'صور', 'ISO_IR 192'),
    ('ASCII over nothing declared', None, 'SILVA^JOAO', 'HEAD', 'ROIs', None),
    ('an accent over nothing declared', None, 'SILVA^JOAO', 'HEAD', 'Série', 'ISO_IR 100'),
    ('a Russian title over nothing declared', None, 'SILVA^JOAO', 'HEAD', 'ROI и ключевые', 'ISO_IR 192'),
]


def source(path, declared, name, other):
    """A radiograph of 4 x 3 whose texts, one of a sequence and one of its pixel module included, are `other`."""
    data = Dataset()
    data.file_meta = FileMetaDataset()
    data.file_meta.TransferSyntaxUID = ExplicitVRLittleEndian
    data.file_meta.MediaStorageSOPClassUID = data.SOPClassUID = '1.2.840.10008.5.1.4.1.1.1.1'
    data.file_meta.MediaStorageSOPInstanceUID = data.SOPInstanceUID = '1.2.826.0.1.3680043.8.498.102.1'
    if declared is not None:
        data.SpecificCharacterSet = declared
    data.StudyInstanceUID, data.SeriesInstanceUID = '1.2.826.0.1.3680043.8.498.102.2', '1.2.826.0.1.3680043.8.498.102.3'
    data.Modality, data.PatientID, data.PatientName, data.InstitutionName = 'DX', 'DESCRIPTION-QA', name, other
    region = Dataset()
    region.CodeMeaning = other
    data.AnatomicRegionSequence = [region]
    data.Rows, data.Columns, data.SamplesPerPixel, data.PhotometricInterpretation = 3, 4, 1, 'MONOCHROME2'
    data.BitsAllocated = data.BitsStored = 16
    data.HighBit, data.PixelRepresentation = 15, 0
    data.ImagerPixelSpacing, data.PixelSpacing = [0.2, 0.2], [0.1, 0.1]
    data.PixelSpacingCalibrationType, data.PixelSpacingCalibrationDescription = 'FIDUCIAL', other
    data.PixelData = bytes(24)
    data.save_as(path, enforce_file_format=True)


def texts(data):
    return [str(data.PatientName), data.InstitutionName, data.AnatomicRegionSequence[0].CodeMeaning, data.PixelSpacingCalibrationDescription]


failures = []
with tempfile.TemporaryDirectory(prefix='isix-export-description-') as folder:
    folder = Path(folder)
    arguments = []
    for index, (_, declared, name, other, description, _) in enumerate(CASES):
        source(folder / f'source{index}.dcm', declared, name, other)
        arguments += [folder / f'source{index}.dcm', folder / f'export{index}.dcm', description]
    # A name that is no Korean, after a text that is: the first would be converted, and the second not.
    broken = pydicom.dcmread(folder / 'source2.dcm')
    broken.SpecificCharacterSet = ['', 'ISO 2022 IR 149']
    korean, no_korean = b'\x1b$)C\xba\xb4\xbf\xf8', b'KIM^\x1b$)C\xff\xff'
    broken.AnatomicRegionSequence[0].CodeMeaning = broken.PixelSpacingCalibrationDescription = 'HEAD'
    for tag, value in ((0x0008_0080, korean), (0x0010_0010, no_korean)):
        broken[tag] = pydicom.DataElement(tag, 'OB', value)
    broken.save_as(folder / 'broken.dcm', enforce_file_format=True)
    raw = (folder / 'broken.dcm').read_bytes()
    for tag, vr, value in ((b'\x08\x00\x80\x00', b'LO', korean), (b'\x10\x00\x10\x00', b'PN', no_korean)):
        long = tag + b'OB\0\0' + len(value).to_bytes(4, 'little')
        assert raw.count(long) == 1
        raw = raw.replace(long, tag + vr + len(value).to_bytes(2, 'little'))
    (folder / 'broken.dcm').write_bytes(raw)
    arguments += [folder / 'broken.dcm', folder / 'kept.dcm', 'Série — 画像']

    driver(build(folder, DRIVER), *arguments)

    for index, (what, _, name, other, description, expected) in enumerate(CASES):
        data = pydicom.dcmread(folder / f'export{index}.dcm')
        declared = data.get('SpecificCharacterSet')
        declared = list(declared) if isinstance(declared, pydicom.multival.MultiValue) else declared
        read = data.get('SeriesDescription')
        if read != description:
            failures.append(f'{what}: the description is {read!r}')
        if declared != expected:
            failures.append(f'{what}: declares {declared!r}')
        if texts(data) != [name, other, other, other]:
            failures.append(f'{what}: the other texts are {texts(data)}')

    kept = pydicom.dcmread(folder / 'kept.dcm')
    stored = {tag: kept.get_item(tag).value.rstrip(b' ') for tag in (0x0008_0080, 0x0010_0010, 0x0008_103e)}
    if stored[0x0008_103e] != b'Serie - hua xiang':
        failures.append(f'over a text that cannot be converted, the description is {stored[0x0008_103e]!r}')
    # pydicom splits the character set as it reads, whatever is asked of it.
    declared = list(kept.SpecificCharacterSet)
    if (declared, stored[0x0008_0080], stored[0x0010_0010]) != (['', 'ISO 2022 IR 149'], korean, no_korean):
        failures.append(f'a source that cannot be converted is not as it was: {declared}, {stored}')

for failure in failures:
    print('FAIL: ' + failure)
if failures:
    sys.exit(1)
print('PASS: an exported series has its description in any script, and the texts of its source read as they did')
