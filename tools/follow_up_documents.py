"""Independent, synthetic linear measurements for the DICOM authoring checks."""

from copy import deepcopy
from pathlib import Path
import json

from pydicom import Dataset, FileDataset, FileMetaDataset, dcmread
from pydicom.uid import ComprehensiveSRStorage, CTImageStorage, EnhancedCTImageStorage, ExplicitVRLittleEndian

PREFIX = '1.2.826.0.1.3680043.10.511.88.'
TRACK = PREFIX + '23'
EXPECTED = [
    {'mm': 10, 'coordinates': [2.5, 4.5, 22.5, 4.5], 'concept': '410668003', 'track': TRACK},
    {'mm': 16, 'coordinates': [3.5, 5.5, 3.5, 25.5], 'concept': '103339001', 'track': PREFIX + '24'},
    {'mm': 10, 'coordinates': [2.5, 4.5, 22.5, 4.5], 'concept': '103340004', 'track': PREFIX + '25', 'frame': 3},
]


def item(**fields):
    row = Dataset()
    for key, value in fields.items():
        setattr(row, key, value)
    return row


def file(path, sop, uid, study, series):
    meta = FileMetaDataset()
    meta.MediaStorageSOPClassUID = sop
    meta.MediaStorageSOPInstanceUID = uid
    meta.TransferSyntaxUID = ExplicitVRLittleEndian
    ds = FileDataset(str(path), {}, file_meta=meta, preamble=bytes(128))
    ds.SOPClassUID = sop
    ds.SOPInstanceUID = uid
    ds.StudyInstanceUID = study
    ds.SeriesInstanceUID = series
    ds.StudyDate = '20261122'
    ds.StudyTime = '123000'
    ds.PatientID = 'SYNTHETIC-FOLLOW-UP'
    ds.PatientName = 'FOLLOWUP^SYNTHETIC'
    ds.PatientBirthDate = '20000223'
    ds.PatientSex = ''
    ds.SpecificCharacterSet = 'ISO_IR 192'
    ds.StudyID = 'Test'
    ds.ReferringPhysicianName = ''
    ds.AccessionNumber = ''
    ds.SeriesNumber = 8
    ds.InstanceNumber = 1
    ds.Manufacturer = 'Synthetic'
    return ds


def source(folder, index, multi=False, study='1', size=64):
    path = folder / f'ct{index}.dcm'
    sop = EnhancedCTImageStorage if multi else CTImageStorage
    ds = file(path, sop, PREFIX + f'10{index}', PREFIX + study, PREFIX + f'2{index}')
    ds.Modality = 'CT'
    ds.Rows, ds.Columns = size, size
    # Orthonormal oblique plane, normal (0.48, -0.36, 0.8).
    ds.ImageOrientationPatient = [0.6, 0.8, 0, -0.64, 0.48, 0.6]
    ds.ImagePositionPatient = [8, 11, 12]
    ds.SamplesPerPixel = 1
    ds.PixelSpacing = [0.8, 0.5]
    ds.WindowCenter, ds.WindowWidth = 60, 350
    ds.RescaleIntercept, ds.RescaleSlope, ds.RescaleType = -1024, 1, 'HU'
    ds.PhotometricInterpretation = 'MONOCHROME2'
    ds.BitsAllocated = ds.BitsStored = 16
    ds.HighBit = 15
    ds.PixelRepresentation = 0
    if multi:
        ds.NumberOfFrames = 3
        ds.SharedFunctionalGroupsSequence = [item(PixelMeasuresSequence=[item(PixelSpacing=[0.8, 0.5])])]
    ds.PixelData = bytes(range(256)) * (size * size // 128 * (3 if multi else 1))
    ds.save_as(path, enforce_file_format=True)
    return ds


def code(value, name, scheme='DCM'):
    return [item(CodingSchemeDesignator=scheme, CodeValue=value, CodeMeaning=name)]


def hierarchy(ds):
    reference = item(ReferencedSOPClassUID=ds.SOPClassUID, ReferencedSOPInstanceUID=ds.SOPInstanceUID)
    series = item(SeriesInstanceUID=ds.SeriesInstanceUID, ReferencedSOPSequence=[reference])
    return [item(StudyInstanceUID=ds.StudyInstanceUID, ReferencedSeriesSequence=[series])]


def tree(kind, relationship, concept=None, children=None, **kwargs):
    node = item(ValueType=kind, RelationshipType=relationship, **kwargs)
    if concept:
        node.ConceptNameCodeSequence = concept
    if kind == 'CONTAINER':
        node.ContinuityOfContent = 'SEPARATE'
    if children:
        node.ContentSequence = children
    return node


def fixture(folder, source, index, value, previous=None):
    path = folder / f'incoming-{index}.dcm'
    ds = file(path, ComprehensiveSRStorage, PREFIX + f'55{index}', source.StudyInstanceUID, PREFIX + f'7{index}')
    for name in ('PatientID', 'PatientName', 'PatientBirthDate', 'PatientSex', 'StudyID', 'StudyDate', 'StudyTime'):
        setattr(ds, name, getattr(source, name, ''))
    ds.Modality = 'SR'
    ds.ContentDate = '20261201'
    ds.ContentTime = '152301'
    ds.ReferencedPerformedProcedureStepSequence = []
    ds.PerformedProcedureCodeSequence = []
    ds.CompletionFlag, ds.VerificationFlag = 'COMPLETE', 'UNVERIFIED'
    ds.CurrentRequestedProcedureEvidenceSequence = hierarchy(source)
    if previous:
        ds.PredecessorDocumentsSequence = hierarchy(previous)
    ds.ValueType = 'CONTAINER'
    ds.ContinuityOfContent = 'SEPARATE'
    ds.ConceptNameCodeSequence = code('126000', 'Imaging Measurement Report')
    ds.ContentTemplateSequence = [item(MappingResource='DCMR', TemplateIdentifier='1500')]
    reference = item(ReferencedSOPClassUID=source.SOPClassUID, ReferencedSOPInstanceUID=source.SOPInstanceUID)
    if 'frame' in value:
        reference.ReferencedFrameNumber = value['frame']
    image = tree('IMAGE', 'SELECTED FROM', ReferencedSOPSequence=[reference])
    region = tree('SCOORD', 'INFERRED FROM', code('111030', 'Image Region'), [image],
                  GraphicType='POLYLINE', GraphicData=value['coordinates'])
    measured = item(NumericValue=str(value['mm']), MeasurementUnitsCodeSequence=code('mm', 'millimeter', 'UCUM'))
    names = {'410668003': 'Length', '103339001': 'Long Axis', '103340004': 'Short Axis'}
    length = tree('NUM', 'CONTAINS', code(value['concept'], names[value['concept']], 'SCT'), [region],
                  MeasuredValueSequence=[measured])
    name = tree('TEXT', 'HAS OBS CONTEXT', code('112039', 'Tracking Identifier'), TextValue='Régua')
    uid = tree('UIDREF', 'HAS OBS CONTEXT', code('112040', 'Tracking Unique Identifier'), UID=value['track'])
    group = tree('CONTAINER', 'CONTAINS', code('125007', 'Measurement Group'), [name, uid, length])
    ds.ContentSequence = [
        tree('CODE', 'HAS OBS CONTEXT', code('121005', 'Observer Type'), ConceptCodeSequence=code('121007', 'Device')),
        tree('UIDREF', 'HAS OBS CONTEXT', code('121012', 'Device Observer UID'), UID=PREFIX + '999'),
        tree('CONTAINER', 'CONTAINS', code('126010', 'Imaging Measurements'), [group])]
    ds.save_as(path, enforce_file_format=True)
    return ds


def generate(folder):
    first = source(folder, 1)
    later = source(folder, 2, study='2')
    multi = source(folder, 3, multi=True)
    source(folder, 4, study='4', size=1024)
    report = fixture(folder, first, 1, EXPECTED[0])
    current = fixture(folder, later, 2, dict(EXPECTED[1], track=TRACK))
    fixture(folder, later, 3, EXPECTED[0], previous=current)
    fixture(folder, multi, 4, EXPECTED[2])
    fixture(folder, first, 5, EXPECTED[1])
    for label in ('unit', 'code', 'relation', 'collision', 'patient', 'unavailable', 'fork', 'zero-frame'):
        ds = deepcopy(report)
        num = ds.ContentSequence[2].ContentSequence[0].ContentSequence[2]
        if label == 'unit':
            num.MeasuredValueSequence[0].MeasurementUnitsCodeSequence[0].CodeValue = 'cm'
        if label == 'code':
            num.ConceptNameCodeSequence[0].CodeValue = 'UNKNOWN'
        if label == 'relation':
            num.ContentSequence[0].RelationshipType = 'CONTAINS'
        if label == 'collision':
            num.MeasuredValueSequence[0].NumericValue = '8'
        if label == 'patient':
            ds.PatientID = 'SYNTHETIC-OTHER'
            ds.SOPInstanceUID = PREFIX + '557'
        if label == 'fork':
            ds.SOPInstanceUID = PREFIX + '559'
        if label == 'zero-frame':
            num.ContentSequence[0].ContentSequence[0].ReferencedSOPSequence[0].ReferencedFrameNumber = 0
        if label == 'unavailable':
            ds.SOPInstanceUID = PREFIX + '558'
            ds.ContentSequence[2].ContentSequence[0].ContentSequence[1].UID = PREFIX + '26'
            num.ContentSequence[0].ContentSequence[0].ReferencedSOPSequence[0].ReferencedSOPInstanceUID = PREFIX + '404'
            evidence = ds.CurrentRequestedProcedureEvidenceSequence[0].ReferencedSeriesSequence[0]
            evidence.ReferencedSOPSequence[0].ReferencedSOPInstanceUID = PREFIX + '404'
        ds.save_as(folder / (label + '.dcm'), enforce_file_format=True)
    (folder / 'expected.json').write_text(json.dumps(EXPECTED, indent=2))


def viewer_fixture(folder, fixture_folder):
    """A separate external report for a one-millimetre synthetic native ruler."""
    original = dcmread(fixture_folder / 'series-a' / '008.dcm')
    assert original.PatientID == 'SYNTHETIC-378'
    fixture(folder, original, 1, dict(EXPECTED[0], coordinates=[2.5, 4.5, 12.5, 4.5]))
    return source(folder, 3, multi=True)


if __name__ == '__main__':
    import argparse
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('folder', type=Path)
    parser.add_argument('--viewer-fixture', type=Path)
    args = parser.parse_args()
    args.folder.mkdir(parents=True, exist_ok=True)
    if args.viewer_fixture:
        viewer_fixture(args.folder, args.viewer_fixture)
    else:
        if any(args.folder.iterdir()):
            parser.error('Choose an empty disposable folder.')
        generate(args.folder)
