#!/usr/bin/env python3
"""Create synthetic images and a CAD content tree for viewer geometry checks."""
from pathlib import Path
import argparse
import numpy as np
from pydicom.dataset import Dataset, FileMetaDataset
from pydicom.uid import ExplicitVRLittleEndian, generate_uid

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('output', type=Path)
args = parser.parse_args()
args.output.mkdir(parents=True, exist_ok=True)
if any(args.output.iterdir()):
    parser.error("choose an empty output directory")
study, images, reports = generate_uid(), generate_uid(), generate_uid()
mg = "1.2.840.10008.5.1.4.1.1.1.2"
cad = "1.2.840.10008.5.1.4.1.1.88.50"


def item(**fields):
    d = Dataset()
    for key, value in fields.items():
        setattr(d, key, value)
    return d


def dataset(storage, number):
    is_image = storage == mg
    d = item(SOPClassUID=storage, SOPInstanceUID=generate_uid(), StudyInstanceUID=study,
             SeriesInstanceUID=images if is_image else reports, PatientName="CAD^Synthetic",
             PatientID="CAD-TEST", StudyDate="20261201", StudyTime="120000", StudyID="1",
             AccessionNumber="", ReferringPhysicianName="", Manufacturer="", PatientBirthDate="", PatientSex="",
             StudyDescription="Synthetic CAD", Modality="MG" if is_image else "SR",
             SeriesNumber=1 if is_image else 2, InstanceNumber=number,
             SeriesDescription="Synthetic projections" if is_image else "Synthetic CAD report")
    d.file_meta = FileMetaDataset()
    d.file_meta.TransferSyntaxUID = ExplicitVRLittleEndian
    d.file_meta.MediaStorageSOPClassUID = storage
    d.file_meta.MediaStorageSOPInstanceUID = d.SOPInstanceUID
    return d


def code(value, meaning):
    return [item(CodeValue=value, CodeMeaning=meaning, CodingSchemeDesignator="DCM")]


library = []
for n, (side, view) in enumerate([("L", "CC"), ("R", "MLO"), ("L", "MLO"), ("R", "CC")], 1):
    d = dataset(mg, n)
    d.ViewPosition, d.ImageLaterality = view, side
    d.PresentationIntentType = "FOR PRESENTATION"
    d.Rows = d.Columns = 256
    d.BitsAllocated = d.BitsStored = 16
    d.HighBit, d.SamplesPerPixel, d.PixelRepresentation = 15, 1, 0
    d.PhotometricInterpretation = "MONOCHROME2"
    d.ImagerPixelSpacing = [0.1, 0.1]
    data = np.zeros((256, 256), dtype="<u2")
    data[80, 64] = 2048
    data[120:161, 140:181] = 1024
    d.PixelData = data.tobytes()
    d.save_as(args.output / f"{n}.dcm", enforce_file_format=True)
    ref = item(ReferencedSOPClassUID=mg, ReferencedSOPInstanceUID=d.SOPInstanceUID)
    if n == 4:
        ref.ReferencedFrameNumber = 9
    library.append(item(ValueType="IMAGE", RelationshipType="CONTAINS", ReferencedSOPSequence=[ref]))


def finding(index, outline=False):
    intent = item(ValueType="CODE", RelationshipType="HAS CONCEPT MOD",
                  ConceptNameCodeSequence=code("111056", "Rendering Intent"),
                  ConceptCodeSequence=code("111150", "Presentation Required"))
    def coordinate(kind, name, data):
        ref = item(RelationshipType="SELECTED FROM", ReferencedContentItemIdentifier=[1, 1, index])
        return item(ValueType="SCOORD", RelationshipType="HAS PROPERTIES",
                    ConceptNameCodeSequence=name, GraphicType=kind, GraphicData=data, ContentSequence=[ref])
    parts = [intent, coordinate("POINT", code("111010", "Center"), [160.5, 140.5] if outline else [64.5, 80.5])]
    if outline:
        parts.append(coordinate("POLYLINE", code("111041", "Outline"),
                                [140, 120, 181, 120, 181, 161, 140, 161, 140, 120]))
    return item(ValueType="CODE", RelationshipType="CONTAINS",
                ConceptNameCodeSequence=code("111059", "Single Image Finding"),
                ConceptCodeSequence=[item(CodeValue="4147007", CodingSchemeDesignator="SCT", CodeMeaning="Mass")],
                ContentSequence=parts)


sr = dataset(cad, 1)
sr.ValueType, sr.ContinuityOfContent = "CONTAINER", "SEPARATE"
sr.ConceptNameCodeSequence = code("111036", "Mammography CAD Report")
sr.ContentDate, sr.ContentTime = sr.StudyDate, sr.StudyTime
sr.CompletionFlag, sr.VerificationFlag = "COMPLETE", "UNVERIFIED"
sr.PerformedProcedureCodeSequence = []
sr.ReferencedPerformedProcedureStepSequence = []
sr.ContentTemplateSequence = [item(MappingResource="DCMR", TemplateIdentifier="4000")]
sr.ContentSequence = [item(ValueType="CONTAINER", RelationshipType="CONTAINS", ContinuityOfContent="SEPARATE",
                           ConceptNameCodeSequence=code("111028", "Image Library"), ContentSequence=library),
                      finding(1), finding(2, True), finding(99), finding(4)]
sr.save_as(args.output / "report.dcm", enforce_file_format=True)
