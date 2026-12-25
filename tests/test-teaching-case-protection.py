#!/usr/bin/env python3
"""Exercise the native teaching writer on synthetic files and read them independently."""
import datetime
import hashlib
import os
from pathlib import Path
import subprocess
import tempfile

import isix_modules
import python_with
from dcmtk_build import INSTALL, ROOT, dcmtk_flags

python_with.require("import pydicom", "assert int(pydicom.__version__.split('.')[0]) >= 3", "import numpy")
import pydicom
from pydicom.dataset import Dataset, FileDataset, FileMetaDataset
from pydicom.uid import (CTImageStorage, EnhancedCTImageStorage, ExplicitVRLittleEndian,
                         ImplicitVRLittleEndian, DeflatedExplicitVRLittleEndian, RLELossless, NuclearMedicineImageStorage,
                         DigitalMammographyXRayImageStorageForPresentation, PositronEmissionTomographyImageStorage)

MARKERS = ("SECRET", "Xu^A", "секрет", "SECRÉT", "FREE-STUDY", "FREE-SERIES", "FREE-COMMENT",
           "FIELD-AFTER", "META-APPLICATION", "CLEAR-PREAMBLE", "PRIVATE-INNER")

DRIVER = r"""
import Foundation
import IsiXDICOMFile

let base = CommandLine.arguments[1]
func input(_ id: String) -> String { base + "/SECRET-" + id }
func output(_ id: String) -> String { base + "/copy-" + id }
let batch = TeachingFileProtection(caseID: "Case-05", preserveAge: true, preserveWeight: true)
for id in ["basic", "second", "follow", "undated", "frames", "implicit", "deflated", "rle", "extended", "odd",
           "nm", "view", "viewtext", "pet", "pettext", "petpadded", "phase10", "phase20"] {
    precondition(TeachingFileProtection.classify(source: input(id)) == .image, "Unexpected preview refusal in \(id)")
    do {
        let result = try batch.write(source: input(id), destination: output(id))
        precondition(Set([result.studyUID, result.seriesUID, result.instanceUID]).count == 3)
    } catch { fatalError("Unexpected refusal in \(id)") }
}
for id in ["petcounts", "petunknown", "pettype", "petdose"] {
    precondition(TeachingFileProtection.classify(source: input(id)) == .imageWithoutSUV, "No warning for \(id)")
}
for id in ["badorientation", "shortorientation", "rootorientation"] {
    precondition(TeachingFileProtection.classify(source: input(id)) == .withoutOrientation, "No reason for \(id)")
}
for id in ["sr", "pdf", "pr", "ko"] {
    precondition(TeachingFileProtection.classify(source: input(id)) == .document)
}
let other = TeachingFileProtection(caseID: "Case-06", preserveAge: false, preserveWeight: false)
// A malformed file tries to reserve the next study's UID as its series.
do {
    _ = try other.write(source: input("nested"), destination: output("nested"))
    fatalError("Accepted a malformed nested attribute")
} catch TeachingFileProtection.Failure.refused { }
_ = try other.write(source: input("basic"), destination: output("other"))
_ = try other.write(source: input("pet"), destination: output("petother"))
let study = "1.2.3.5.1", series = "1.2.3.6.1", instance = "1.2.3.4.1"
// The copies of the phases stay as many series; those told apart by a description would be one.
func copyKey(_ id: String, _ settings: ImportSettings) -> String? {
    TeachingFileProtection.seriesKeyOfCopy(source: input(id), sourceKey: nil, settings: settings)
}
var phases = ImportSettings()
phases.separateCardiac4D = true
precondition(copyKey("phase10", phases) == "00000008 1.2.3.6.1 10" && copyKey("phase20", phases) == "00000008 1.2.3.6.1 20")
var described = ImportSettings()
described.useSeriesDescription = true
precondition(copyKey("phase10", described) != nil && copyKey("phase10", described) == copyKey("phase20", described))
precondition(copyKey("missing", phases) == nil && copyKey("unknown", phases) == nil)
let current = TeachingFileProtection.Identity(study: study, series: series, instance: instance)
precondition(TeachingFileProtection.classify(source: input("basic"), expected: current) == .image)
for stale in [
    TeachingFileProtection.Identity(study: "2.25.10", series: series, instance: instance),
    TeachingFileProtection.Identity(study: study, series: "2.25.20", instance: instance),
    TeachingFileProtection.Identity(study: study, series: series, instance: "2.25.30")
] {
    precondition(TeachingFileProtection.classify(source: input("basic"), expected: stale) == .refused)
    do {
        _ = try batch.write(source: input("basic"), destination: output("changed"), expected: stale)
        fatalError("Accepted a different object at the selected path")
    } catch TeachingFileProtection.Failure.refused { }
    precondition(!FileManager.default.fileExists(atPath: output("changed")))
}
let refused = ["missing", "truncated", "unknown", "nested", "invalid", "lut", "segmented", "nestedlut",
               "nativeoffset", "badoffset", "badbasic", "excess", "short", "badtime", "badzone", "badrole",
               "privatepointer", "removedpointer", "badrows", "badgroups"]
let beforePreview = try FileManager.default.contentsOfDirectory(atPath: base).sorted()
for id in refused {
    precondition(TeachingFileProtection.classify(source: input(id)) == .refused, "Unsafe preview for \(id)")
}
let afterPreview = try FileManager.default.contentsOfDirectory(atPath: base).sorted()
precondition(beforePreview == afterPreview)
for id in ["series-conflict", "instance-conflict"] {
    do {
        _ = try batch.write(source: input(id), destination: output(id))
        fatalError("Accepted an inconsistent UID hierarchy")
    } catch TeachingFileProtection.Failure.refused { }
}
for id in ["sr", "pdf", "pr", "ko", "basic", "badorientation", "shortorientation", "rootorientation"] + refused {
    do {
        _ = try other.write(source: input(id), destination: output(id))
        fatalError("Unsafe output for \(id)")
    } catch TeachingFileProtection.Failure.refused { }
}
do {
    _ = try batch.write(source: input("basic"), destination: input("basic"))
    fatalError("Overwrote original")
} catch TeachingFileProtection.Failure.refused { }
"""

def build(work):
    flags = dcmtk_flags("dcmnet")
    modules = isix_modules.module_flags("IsiXDICOMFile", work / "modules")
    app = ROOT / "Horos/Sources"
    adapters = app / "Adapters/DCMTK"
    objects = []
    for name in ("IsiXDCMTKAnonymizer", "IsiXDCMTKError"):
        obj = work / (name + ".o")
        subprocess.run(["xcrun", "clang++", "-std=gnu++17", "-fobjc-arc", "-Wall", "-Werror",
                        "-Wno-unused-parameter", "-mmacosx-version-min=15.0", *flags[:2],
                        "-c", adapters / (name + ".mm"), "-o", obj], check=True)
        objects.append(obj)
    (work / "main.swift").write_text(DRIVER)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-import-objc-header",
                    adapters / "IsiXDCMTKAnonymizer.h", app / "TeachingFileProtection.swift",
                    work / "main.swift", *modules, *objects, *flags[2:], "-lc++", "-o", work / "verify"], check=True)


def fixture(directory, name, number, *, syntax=ExplicitVRLittleEndian, storage=CTImageStorage, modality="CT"):
    meta = FileMetaDataset()
    meta.MediaStorageSOPClassUID = storage
    meta.MediaStorageSOPInstanceUID = f"1.2.3.4.{number}"
    meta.TransferSyntaxUID = syntax
    meta.SourceApplicationEntityTitle = "META-APPLICATION"
    meta.PrivateInformationCreatorUID = "1.2.3.8"
    meta.PrivateInformation = b"SECRET"
    path = directory / ("SECRET-" + name)
    ds = FileDataset(str(path), {}, file_meta=meta, preamble=b"CLEAR-PREAMBLE".ljust(128, b"\0"))
    ds.SOPClassUID = storage
    ds.SOPInstanceUID = meta.MediaStorageSOPInstanceUID
    ds.StudyInstanceUID = "1.2.3.5.2" if name == "follow" else "1.2.3.5.1"
    ds.SeriesInstanceUID = "1.2.3.6.2" if name == "follow" else "1.2.3.6.1"
    ds.FrameOfReferenceUID = "1.2.3.7"
    ds.SpecificCharacterSet = "ISO_IR 100" if name == "second" else "ISO_IR 192"
    ds.PatientName = "Xu^A"
    ds.PatientID = "SECRÉT" if name == "second" else "секрет"
    ds.PatientSex = "M"
    ds.AccessionNumber = "SECRET"
    ds.InstitutionName = "SECRET"
    ds.SeriesDescription = "FREE-SERIES"
    ds.StudyDescription = "FREE-STUDY"
    ds.ImageComments = "FREE-COMMENT"
    ds.add_new(0x00324000, "LT", "SECRET")
    ds.PatientAge = "099Y"
    ds.add_new(0x00201070, "IS", "123456")
    if name != "undated":
        ds.StudyDate = "20250402" if name == "follow" else "20240301"
        ds.PatientBirthDate = "19810301"
    ds.Modality = modality
    ds.SeriesNumber = 8
    ds.InstanceNumber = number
    ds.Rows = ds.Columns = 256 if name == "frames" else 32
    ds.SamplesPerPixel = 1
    ds.BitsAllocated = ds.BitsStored = 16
    ds.HighBit = 15
    ds.PixelRepresentation = 0
    ds.PhotometricInterpretation = "MONOCHROME2"
    ds.ImagePositionPatient = [10, 20, number]
    ds.ImageOrientationPatient = [1, 0, 0, 0, 1, 0]
    ds.PixelSpacing = [0.6, 0.9]
    ds.BurnedInAnnotation = "YES"
    ds.AcquisitionDateTime = "20240301143259.123456+0530"
    ref = Dataset()
    ref.ReferencedSOPClassUID = CTImageStorage
    ref.ReferencedSOPInstanceUID = "1.2.3.4.2"
    ref.PatientName = "Xu^A"
    ref.add_new(0x00111010, "LO", ds.PatientID)
    ref.add_new(0x00111011, "LO", "PRIVATE-INNER")
    ds.ReferencedImageSequence = [ref]
    series = Dataset()
    series.SeriesInstanceUID = "1.2.3.6.1"
    series.ReferencedInstanceSequence = [ref.copy()]
    ds.ReferencedSeriesSequence = [series]
    ds.RequestAttributesSequence = [ref.copy()]
    ds.add_new(0x00111010, "LO", ds.PatientID)
    ds.add_new(0x80011010, "LO", "FIELD-AFTER")
    ds.add_new(0xFFFCFFFC, "OB", b"SECRET")
    if name == "frames":
        shared = Dataset()
        measures = Dataset()
        measures.PixelSpacing = [0.6, 0.9]
        measures.SliceThickness = 2
        shared.PixelMeasuresSequence = [measures]
        ds.SharedFunctionalGroupsSequence = [shared]
        ds.NumberOfFrames = 3
        ds.PerFrameFunctionalGroupsSequence = []
        organization = Dataset()
        organization.DimensionOrganizationUID = '2.25.77777777'
        ds.DimensionOrganizationSequence = [organization]
        dimension = organization.copy()
        dimension.DimensionIndexPointer = 0x00209057
        dimension.FunctionalGroupPointer = 0x00209111
        ds.DimensionIndexSequence = [dimension]
        for z in [1, 3, 5]:
            group = Dataset()
            position = Dataset()
            position.ImagePositionPatient = [10, 20, z]
            position.PatientName = "Xu^A"
            group.PlanePositionSequence = [position]
            content = Dataset()
            content.StackID = "SECRET-1" if z < 5 else "SECRET-2"
            content.InStackPositionNumber = z
            content.DimensionIndexValues = [z]
            group.FrameContentSequence = [content]
            ds.PerFrameFunctionalGroupsSequence.append(group)
    if name in ("nm", "badorientation", "shortorientation"):
        # A reconstruction: only the detector says where the slices are.
        del ds.ImagePositionPatient, ds.ImageOrientationPatient
        ds.NumberOfFrames = 3
        ds.FrameIncrementPointer = 0x00540080
        ds.SliceVector = [1, 2, 3]
        ds.NumberOfSlices = 3
        ds.SpacingBetweenSlices = 4.8
        detector = Dataset()
        detector.ImagePositionPatient = [-150, -100, 50]
        detector.ImageOrientationPatient = [1, 0, 0, 0, 1, 0]
        detector.CollimatorGridName = "SECRET"
        detector.add_new(0x00111011, "LO", "PRIVATE-INNER")
        view = Dataset()
        view.CodeMeaning = "SECRET"
        detector.ViewCodeSequence = [view]
        if name == "badorientation":
            detector.add_new(0x00200037, "LO", ["1", "0", "0", "0", "1", "0"])
        if name == "shortorientation":
            detector.ImageOrientationPatient = [1, 0, 0]
        ds.DetectorInformationSequence = [detector]
    if name.startswith("phase"):
        # The phases of a cardiac acquisition, in one series.
        ds.ScanOptions = ["TP" + name[5:], "SECRET"]
    if name == "rootorientation":
        ds.add_new(0x00200037, "LO", ["1", "0", "0", "0", "1", "0"])
    if name == "view":
        ds.ViewPosition = "MLO"
        ds.PatientOrientation = ["A", "FR"]
    if name == "viewtext":
        ds.ViewPosition = "SECRET"
        ds.PatientOrientation = ["RALPH", "ALF"]
    if modality == "PT":
        ds.Units, ds.SUVType, ds.DecayCorrection = "BQML", "BW", "START"
        ds.PatientWeight = 70.5
        ds.StudyTime, ds.SeriesTime, ds.AcquisitionTime = "142000", "142500", "143259.123456"
        ds.SeriesDate = ds.AcquisitionDate = "20240301"
        ds.TimezoneOffsetFromUTC = "+0530"
        injection = Dataset()
        injection.RadionuclideTotalDose = 370000000
        injection.RadionuclideHalfLife = 6586.2
        injection.RadiopharmaceuticalStartDateTime = "20240229233000+0530"
        injection.RadiopharmaceuticalStartTime = "233000"
        injection.Radiopharmaceutical = "SECRET"
        injection.add_new(0x00111011, "LO", "PRIVATE-INNER")
        nuclide = Dataset()
        nuclide.CodeMeaning = "SECRET"
        injection.RadionuclideCodeSequence = [nuclide]
        ds.RadiopharmaceuticalInformationSequence = [injection]
    if name in ("petcounts", "petunknown"):
        # The scale is a private element, of unknown representation without its creator.
        ds.Units = "CNTS"
        if name == "petcounts":
            ds.add_new(0x70530010, "LO", "Philips PET Private Group")
        ds.add_new(0x70531000, "DS", "0.000523")
    if name == "pettext":
        ds.Units, ds.SUVType, ds.DecayCorrection = "GML", "SECRET", "SECRET"
        ds.PatientWeight = 123456
        ds.TimezoneOffsetFromUTC = "SECRET"
        ds.add_new(0x00080032, "LO", "SECRET")
    ds.PixelData = b"BURNED".ljust(ds.Rows * ds.Columns * 2 * int(ds.get("NumberOfFrames", 1)), b"\x08")
    if name == "unknown":
        ds.add_new(0x80000002, "UN", b"SECRET")
    if name == "nested":
        ds.StudyInstanceUID = "2.25.42"
        ds.SeriesInstanceUID = "1.2.3.5.1"
        ref.add_new(0x80000002, "UN", b"SECRET")
    if name == "invalid":
        ds.FrameOfReferenceUID = "1.2.3"
        ref.ReferencedSOPInstanceUID = "1.2.3"
    if name == "odd":
        ds.Rows = ds.Columns = 3
        ds.BitsAllocated = ds.BitsStored = 8
        ds.HighBit = 7
        ds.PixelData = bytes(range(9))
    if name in ("rle", "extended", "badbasic", "badoffset"):
        ds.compress(RLELossless, generate_instance_uid=False, encapsulate_ext=name in ("extended", "badoffset"))
    if name == "lut":
        ds.add_new(0x00281201, "OW", b"SECRET-LUT")
    if name == "segmented":
        ds.add_new(0x00281221, "OW", b"SECRET-SEG")
    if name == "nestedlut":
        ref.add_new(0x00283006, "OW", b"SECRET-NESTED")
    if name in ("nativeoffset", "badoffset"):
        ds.add_new(0x7fe00001, "OV", b"SECRET-X")
    if name == "badbasic":
        ds.PixelData = ds.PixelData[:8] + b"SECR" + ds.PixelData[12:]
    if name == "excess":
        ds.PixelData += b"SECRET-AFTER"
    if name == "short":
        ds.PixelData = ds.PixelData[:-4]
    if name == "badrole":
        ds.FrameOfReferenceUID = ds.StudyInstanceUID
    if name == "privatepointer":
        ds.FrameIncrementPointer = 0x00111010
    if name == "removedpointer":
        ds.FrameIncrementPointer = 0x00100010
    if name == "badrows":
        ds.Rows = [32, 32, 32]
    if name == "badgroups":
        ds.PerFrameFunctionalGroupsSequence = [Dataset(), Dataset()]
    if name == "series-conflict":
        ds.StudyInstanceUID = "2.25.98765"
    if name == "instance-conflict":
        ds.SeriesInstanceUID = "2.25.87654"
        ds.SOPInstanceUID = ds.file_meta.MediaStorageSOPInstanceUID = "1.2.3.4.1"
    ds.save_as(path, enforce_file_format=True)
    if name == "truncated":
        path.write_bytes(path.read_bytes()[:path.read_bytes().index(b"BURNED") + 10])
    if name == "invalid":
        path.write_bytes(path.read_bytes().replace(b"1.2.3\0", b"1.A.3\0"))
    if name == "petpadded":
        # Text padded with NULs, as many files have it.
        data = path.read_bytes()
        for text in (b"START", b"370000000.0", b"MONOCHROME2"):
            assert data.count(text + b" ") == 1
            data = data.replace(text + b" ", text + b"\0")
        path.write_bytes(data)
    if name == "pettype":
        path.write_bytes(path.read_bytes().replace(b"CS\x02\0BW", b"CS\x02\0\xe9W"))
    if name == "petdose":
        path.write_bytes(path.read_bytes().replace(b"370000000.0 ", b"3.7.00000000"))
    if name in ("badtime", "badzone"):
        bad = b"20240301123456789012345678" if name == "badtime" else b"20240301143259.123456+9960"
        path.write_bytes(path.read_bytes().replace(b"20240301143259.123456+0530", bad))


def moment(text):
    return datetime.datetime.strptime(text, "%Y%m%d%H%M%S%z")


def suv(ds, weight):
    """Of 12000 Bq/ml, corrected to the time of the series."""
    dose = ds.RadiopharmaceuticalInformationSequence[0]
    elapsed = moment(ds.SeriesDate + ds.SeriesTime + ds.TimezoneOffsetFromUTC) - moment(dose.RadiopharmaceuticalStartDateTime)
    left = float(dose.RadionuclideTotalDose) * 2 ** (-elapsed.total_seconds() / float(dose.RadionuclideHalfLife))
    return 12000 * weight * 1000 / left


def check(directory):
    files = {}
    for path in sorted(directory.glob("copy-*")):
        name = path.name[5:]
        source = pydicom.dcmread(directory / ("SECRET-" + {"other": "basic", "petother": "pet"}.get(name, name)))
        out = files[name] = pydicom.dcmread(path)
        assert path.stat().st_mode & 0o077 == 0
        data = path.read_bytes()
        assert all(marker.encode() not in data for marker in MARKERS)
        assert out.preamble == bytes(128)
        assert out.SOPClassUID == out.file_meta.MediaStorageSOPClassUID == source.SOPClassUID
        assert out.SOPInstanceUID == out.file_meta.MediaStorageSOPInstanceUID != source.SOPInstanceUID
        assert out.StudyInstanceUID != source.StudyInstanceUID and out.SeriesInstanceUID != source.SeriesInstanceUID
        assert out.FrameOfReferenceUID != source.FrameOfReferenceUID
        assert out.file_meta.TransferSyntaxUID == source.file_meta.TransferSyntaxUID
        assert str(out.PatientName) == out.PatientID == ("Case-06" if name.endswith("other") else "Case-05")
        assert out.PatientIdentityRemoved == "NO"
        assert out.PixelData == source.PixelData and out.BurnedInAnnotation == "YES"
        assert out.AcquisitionDateTime[8:] == "143259.123456+0530"
        assert out.AcquisitionDateTime[:8] != "20240301"
        assert out.PixelSpacing == source.PixelSpacing
        for item, original in [(out, source), *zip(out.get("DetectorInformationSequence", []),
                                                  source.get("DetectorInformationSequence", []), strict=True)]:
            for geometry in ("ImagePositionPatient", "ImageOrientationPatient"):
                assert item.get(geometry) == original.get(geometry)
        assert "StudyDescription" not in out and "ImageComments" not in out and 0x00324000 not in out
        assert "RequestAttributesSequence" not in out and not out.AccessionNumber and 0x00201070 not in out
        for data in (out.file_meta, out):
            for element in data.iterall():
                assert not element.tag.is_private
                assert all(marker not in str(element.value) for marker in MARKERS)
        assert out.ReferencedImageSequence[0].ReferencedSOPClassUID == CTImageStorage
    assert set(files) == {"basic", "second", "follow", "undated", "frames", "implicit", "deflated", "rle",
                          "extended", "odd", "other", "nm", "view", "viewtext",
                          "pet", "petother", "pettext", "petpadded", "phase10", "phase20"}
    assert (files["phase10"].ScanOptions, files["phase20"].ScanOptions) == ("TP10", "TP20")
    assert files["phase10"].SeriesInstanceUID == files["phase20"].SeriesInstanceUID
    assert all("ScanOptions" not in files[name] for name in files if not name.startswith("phase"))
    first, second, follow, other = (files[n] for n in ("basic", "second", "follow", "other"))
    assert first.StudyInstanceUID == second.StudyInstanceUID != follow.StudyInstanceUID
    assert first.SeriesInstanceUID == second.SeriesInstanceUID != follow.SeriesInstanceUID
    assert first.FrameOfReferenceUID == second.FrameOfReferenceUID != other.FrameOfReferenceUID
    assert first.StudyInstanceUID != other.StudyInstanceUID
    assert first.ReferencedImageSequence[0].ReferencedSOPInstanceUID == second.SOPInstanceUID
    for copy in (first, second, follow):
        series = copy.ReferencedSeriesSequence[0]
        assert series.SeriesInstanceUID == first.SeriesInstanceUID
        assert series.ReferencedInstanceSequence[0].ReferencedSOPInstanceUID == second.SOPInstanceUID
    assert other.ReferencedSeriesSequence[0].SeriesInstanceUID == other.SeriesInstanceUID
    assert other.ReferencedImageSequence[0].ReferencedSOPInstanceUID != second.SOPInstanceUID
    assert files["extended"].ExtendedOffsetTable == bytes(8)
    assert first.PatientAge == "043Y" and follow.PatientAge == "044Y"
    assert first.PatientBirthDate == follow.PatientBirthDate != "19810301"
    assert first.StudyDate != "20240301" and follow.StudyDate != "20250402"
    parse = lambda day: datetime.datetime.strptime(day, "%Y%m%d")
    assert parse(follow.StudyDate) - parse(first.StudyDate) == parse("20250402") - parse("20240301")
    for ds in (other, files["undated"]):
        assert not ds.PatientBirthDate and "PatientAge" not in ds
    assert not files["undated"].StudyDate
    frames = files["frames"]
    organization = frames.DimensionOrganizationSequence[0].DimensionOrganizationUID
    dimension = frames.DimensionIndexSequence[0]
    assert organization == dimension.DimensionOrganizationUID != '2.25.77777777'
    assert dimension.DimensionIndexPointer == 0x00209057 and dimension.FunctionalGroupPointer == 0x00209111
    assert frames.SharedFunctionalGroupsSequence[0].PixelMeasuresSequence[0].SliceThickness == 2
    assert [g.PlanePositionSequence[0].ImagePositionPatient[2] for g in frames.PerFrameFunctionalGroupsSequence] == [1, 3, 5]
    stacks = [g.FrameContentSequence[0].StackID for g in frames.PerFrameFunctionalGroupsSequence]
    assert stacks[0] == stacks[1] != stacks[2]
    nm = files["nm"]
    assert "ImageOrientationPatient" not in nm and nm.SliceVector == [1, 2, 3] and nm.SpacingBetweenSlices == 4.8
    assert {e.keyword for e in nm.DetectorInformationSequence[0]} == {"ImagePositionPatient", "ImageOrientationPatient"}
    assert files["view"].ViewPosition == "MLO" and files["view"].PatientOrientation == ["A", "FR"]
    assert "ViewPosition" not in files["viewtext"] and "PatientOrientation" not in files["viewtext"]
    pet, original = files["pet"], pydicom.dcmread(directory / "SECRET-pet")
    for copy in (pet, files["petother"], files["petpadded"]):
        assert (copy.Units, copy.SUVType, copy.DecayCorrection) == ("BQML", "BW", "START")
        assert (copy.StudyTime, copy.SeriesTime, copy.AcquisitionTime) == ("142000", "142500", "143259.123456")
        injection, given = (ds.RadiopharmaceuticalInformationSequence[0] for ds in (copy, original))
        assert {e.keyword for e in injection} == {"RadionuclideTotalDose", "RadionuclideHalfLife",
                                                  "RadiopharmaceuticalStartDateTime", "RadiopharmaceuticalStartTime"}
        assert injection.RadionuclideTotalDose == given.RadionuclideTotalDose
        assert injection.RadionuclideHalfLife == given.RadionuclideHalfLife
        shifts = {parse(new[:8]) - parse(old[:8]) for new, old in (
            (copy.StudyDate, original.StudyDate), (copy.SeriesDate, original.SeriesDate),
            (copy.AcquisitionDate, original.AcquisitionDate), (copy.AcquisitionDateTime, original.AcquisitionDateTime),
            (injection.RadiopharmaceuticalStartDateTime, given.RadiopharmaceuticalStartDateTime))}
        assert len(shifts) == 1 and shifts != {datetime.timedelta(0)}
        assert suv(copy, 70.5) == suv(original, float(original.PatientWeight))
    assert pet.PatientWeight == 70.5 and "PatientWeight" not in files["petother"]
    for keyword in ("Units", "SUVType", "DecayCorrection", "PatientWeight", "TimezoneOffsetFromUTC", "AcquisitionTime"):
        assert keyword not in files["pettext"]
    assert not list(directory.glob(".teaching-*"))


with tempfile.TemporaryDirectory(prefix="isix-teaching-") as tmp:
    work = Path(tmp)
    build(work)
    folder = work / "files"
    folder.mkdir()
    for i, name in enumerate(("basic", "second", "follow", "undated", "truncated", "unknown", "invalid"), 1):
        fixture(folder, name, i)
    fixture(folder, "frames", 8, storage=EnhancedCTImageStorage)
    fixture(folder, "implicit", 9, syntax=ImplicitVRLittleEndian)
    fixture(folder, "deflated", 10, syntax=DeflatedExplicitVRLittleEndian)
    fixture(folder, "rle", 15)
    fixture(folder, "nested", 16)
    for i, name in enumerate(("extended", "odd", "lut", "segmented", "nestedlut", "nativeoffset", "badoffset",
                              "badbasic", "excess", "short", "badtime", "badzone", "badrole", "privatepointer",
                              "removedpointer", "badrows", "badgroups", "series-conflict", "instance-conflict"), 17):
        fixture(folder, name, i)
    for i, (name, suffix) in enumerate([("sr", "88.11"), ("pdf", "104.1"), ("pr", "11.1"), ("ko", "88.59")], 11):
        fixture(folder, name, i, storage="1.2.840.10008.5.1.4.1.1." + suffix)
    for i, name in enumerate(("nm", "badorientation", "shortorientation"), 40):
        fixture(folder, name, i, storage=NuclearMedicineImageStorage, modality="NM")
    for i, name in enumerate(("view", "viewtext"), 43):
        fixture(folder, name, i, storage=DigitalMammographyXRayImageStorageForPresentation, modality="MG")
    fixture(folder, "rootorientation", 45)
    for i, name in enumerate(("pet", "pettext", "petcounts", "petunknown", "petpadded", "pettype", "petdose"), 46):
        fixture(folder, name, i, storage=PositronEmissionTomographyImageStorage, modality="PT",
                syntax=ImplicitVRLittleEndian if name == "petunknown" else ExplicitVRLittleEndian)
    for i, name in enumerate(("phase10", "phase20"), 53):
        fixture(folder, name, i)
    def hashes():
        return {p.name: hashlib.sha256(p.read_bytes()).digest() for p in folder.glob("SECRET-*")}
    originals = hashes()
    dictionary = next((INSTALL / "share").glob("*/dicom.dic"), None)
    env = dict(os.environ, DCMDICTPATH=str(dictionary)) if dictionary else os.environ
    run = subprocess.run([work / "verify", folder], capture_output=True, env=env)
    assert all(marker.encode() not in run.stdout + run.stderr for marker in MARKERS)
    assert run.returncode == 0, run.stderr.decode(errors="replace")[:1500]
    assert hashes() == originals
    check(folder)
print(f"PASS: teaching copies, {len(originals)} originals intact, 20 verified outputs, nested references, multiframe, nuclear medicine geometry, the SUV of PET, cardiac phases and preview refusals")
