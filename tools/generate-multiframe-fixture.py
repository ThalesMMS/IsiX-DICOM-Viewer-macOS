#!/usr/bin/env python3
"""One synthetic multiframe CT or quantitative map.

A single enhanced-style multiframe object of `--frames` frames; frame k is a
uniform block of value 100·k plus a small square in a position that depends on
k, so the frame on screen can be identified from the pixels alone. The preview
reuses pixels from an open viewer by file path, and this fixture is how one
proves it reuses the *requested* frame.

With --map integer, float or double it writes a pair of oblique planes and
the expected millimetres for the first six columns of each plane. A null
entry is padding, a non-finite sample or a gap in the mapping.

    local-validation/venv/bin/python tools/generate-multiframe-fixture.py <empty dir>
"""
import argparse
import hashlib
import json
from pathlib import Path

import numpy as np
import pydicom
from pydicom.dataset import Dataset, FileDataset, FileMetaDataset
from pydicom.uid import ExplicitVRLittleEndian, generate_uid

MULTIFRAME_CT = '1.2.840.10008.5.1.4.1.1.2.1'  # Enhanced CT Image Storage
PARAMETRIC_MAP = '1.2.840.10008.5.1.4.1.1.30'


def mapping(first, last, *, floating=False, slope=1., lut=None):
    item = Dataset()
    item.LUTLabel = 'Length'
    item.LUTExplanation = 'Synthetic length'
    units = Dataset()
    units.CodingSchemeDesignator = 'UCUM'
    units.CodeValue = 'mm'
    units.CodeMeaning = 'millimeter'
    item.MeasurementUnitsCodeSequence = [units]
    if floating:
        item.DoubleFloatRealWorldValueFirstValueMapped = float(first)
        item.DoubleFloatRealWorldValueLastValueMapped = float(last)
    else:
        item.RealWorldValueFirstValueMapped = first
        item.RealWorldValueLastValueMapped = last
    if lut is None:
        item.RealWorldValueSlope = slope
        item.RealWorldValueIntercept = 0.
    else:
        item.RealWorldValueLUTData = lut
    return item


def quantitative(ds, kind):
    """Two oblique planes. Each row cycles through the same six samples."""
    ds.PatientName = 'QUANTITATIVE^SYNTHETIC'
    ds.PatientID = 'SYNTHETIC-QUANT-' + kind
    ds.StudyDescription = ds.SeriesDescription = 'Synthetic ' + kind
    ds.Modality = 'OT'
    ds.ImageType = ['DERIVED', 'PRIMARY', 'QUANTITY', 'NONE']
    ds.ContentLabel = 'QUANTITATIVE'
    ds.ContentDate = ds.StudyDate
    ds.ContentTime = ds.StudyTime
    shared = Dataset()
    measures = Dataset()
    measures.PixelSpacing = [0.5, 0.75]
    measures.SliceThickness = 5
    shared.PixelMeasuresSequence = [measures]
    ds.SharedFunctionalGroupsSequence = [shared]
    ds.PerFrameFunctionalGroupsSequence = []
    for index in range(2):
        position, orientation, group = Dataset(), Dataset(), Dataset()
        position.ImagePositionPatient = [10, 20 - 3 * index, 30 + 4 * index]
        orientation.ImageOrientationPatient = [1, 0, 0, 0, 0.8, 0.6]
        group.PlanePositionSequence = [position]
        group.PlaneOrientationSequence = [orientation]
        if kind == 'integer':
            group.RealWorldValueMappingSequence = [
                mapping(-1, 0, slope=2.), mapping(2, 4, lut=[2., 9., 16.])
            ] if index == 0 else [mapping(-1, 4, slope=3.)]
        elif kind == 'float':
            group.RealWorldValueMappingSequence = [mapping(-3, 8, floating=True, slope=float(index + 1))]
        else:
            shared.RealWorldValueMappingSequence = [mapping(-3, 8, floating=True)]
        ds.PerFrameFunctionalGroupsSequence.append(group)
    if kind == 'integer':
        ds.BitsAllocated, ds.BitsStored, ds.HighBit, ds.PixelRepresentation = 16, 12, 11, 1
        samples = np.array([[-1, 0, 1, 2, 3, 4]] * 2, dtype='<i2')
        expected = [[-2, 0, None, 2, 9, 16], [-3, 0, 3, 6, 9, 12]]
        tag = 'PixelData'
    else:
        ds.BitsAllocated = 32 if kind == 'float' else 64
        tag = 'FloatPixelData' if kind == 'float' else 'DoubleFloatPixelData'
        padding = 'FloatPixelPaddingValue' if kind == 'float' else 'DoubleFloatPixelPaddingValue'
        setattr(ds, padding, -999.)
        next_value = 1.5 if kind == 'float' else np.nextafter(1., 2.)
        samples = np.array([[-2.25, 0., 1., next_value, np.nan, -999.],
                            [-0.75, 0., 0.375, 2.5, np.inf, -999.]], dtype='<f4' if kind == 'float' else '<f8')
        expected = [[-2.25, 0., 1., next_value, None, None], [-0.75, 0., 0.375, 2.5, None, None]]
        if kind == 'float':
            expected[1] = [-1.5, 0., 0.75, 5., None, None]
    image = np.tile(samples[:, None, :], (1, ds.Rows, 11))[:, :, :ds.Columns]
    setattr(ds, tag, image.tobytes())
    return expected


root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('output', type=Path)
parser.add_argument('--frames', type=int, default=16)
parser.add_argument('--map', choices=['integer', 'float', 'double'], help='Two oblique parametric map frames')
args = parser.parse_args()
if args.map:
    args.frames = 2
if not 2 <= args.frames <= 64:
    parser.error('2-64 frames')
out = args.output.resolve()
if out == root or root in out.parents:
    raise SystemExit('output must be outside the repository')
if out.exists() and any(out.iterdir()):
    raise SystemExit('output must be empty')
out.mkdir(parents=True, exist_ok=True)

rows = columns = 64
volume = np.zeros((args.frames, rows, columns), dtype='<i2')
for k in range(args.frames):
    volume[k] = 100 * k
    x = 4 + (k % 8) * 6
    y = 4 + (k // 8) * 6
    volume[k, y:y + 5, x:x + 5] = 2000
study, series, sop = generate_uid(), generate_uid(), generate_uid()
meta = FileMetaDataset()
meta.MediaStorageSOPClassUID = MULTIFRAME_CT
meta.MediaStorageSOPInstanceUID = sop
meta.TransferSyntaxUID = ExplicitVRLittleEndian
path = out / 'multiframe.dcm'
ds = FileDataset(str(path), {}, file_meta=meta, preamble=b'\0' * 128)
ds.SOPClassUID = MULTIFRAME_CT; ds.SOPInstanceUID = sop
ds.StudyInstanceUID = study; ds.SeriesInstanceUID = series; ds.FrameOfReferenceUID = generate_uid()
ds.PatientName = 'PREVIEW^MULTIFRAME^SYNTHETIC'; ds.PatientID = 'SYNTHETIC-380-MF'
ds.StudyDate = '20260913'; ds.StudyTime = '140000'; ds.Modality = 'CT'
ds.StudyDescription = 'Synthetic multiframe preview'; ds.SeriesDescription = 'Multiframe preview'
ds.SeriesNumber = 1; ds.InstanceNumber = 1
ds.Rows = rows; ds.Columns = columns; ds.NumberOfFrames = args.frames
ds.SamplesPerPixel = 1; ds.PhotometricInterpretation = 'MONOCHROME2'
if args.map:
    meta.MediaStorageSOPClassUID = ds.SOPClassUID = PARAMETRIC_MAP
    reference = {'map': args.map, 'firstSixValuesMM': quantitative(ds, args.map)}
else:
    ds.PixelSpacing = [1, 1]; ds.SliceThickness = 1
    ds.ImageOrientationPatient = [1, 0, 0, 0, 1, 0]; ds.ImagePositionPatient = [-32, -32, 0]
    ds.BitsAllocated = 16; ds.BitsStored = 16; ds.HighBit = 15; ds.PixelRepresentation = 1
    ds.RescaleSlope = 1; ds.RescaleIntercept = 0; ds.WindowCenter = 800; ds.WindowWidth = 2200
    ds.PixelData = volume.tobytes()
    reference = {'frameMeanValue': [float(volume[k].mean()) for k in range(args.frames)]}
ds.save_as(path, enforce_file_format=True)
manifest = {'synthetic': True, 'frames': args.frames, 'rows': rows, 'columns': columns,
            'sopInstanceUID': sop, 'seriesInstanceUID': series, 'studyInstanceUID': study,
            **reference,
            'sha256': {path.name: hashlib.sha256(path.read_bytes()).hexdigest()}}
(out / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
print(json.dumps({'output': str(out), 'frames': args.frames, 'sopInstanceUID': sop}))
