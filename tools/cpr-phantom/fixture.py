#!/usr/bin/env python3
"""Make a synthetic dental CT series and a sibling JSON file with reference points.

Requires numpy and pydicom 3. All pixel indices are zero-based (column, row, slice).
"""
import argparse
import hashlib
import json
from pathlib import Path
import uuid
from dataclasses import dataclass

import numpy as np
from pydicom import dcmread
from pydicom.dataset import FileDataset, FileMetaDataset
from pydicom.uid import CTImageStorage, ExplicitVRLittleEndian


SIZE, MIDDLE, MM = 320, 100, 0.4
ARCH = [(78, 178), (89, 137), (119, 107), (160, 96), (201, 107), (231, 137), (242, 178)]
ORIENTATION = [1, 0, 0, 0, 1, 0]
PLANES = {
    "axial": ORIENTATION,
    "sagittal": [0, 1, 0, 0, 0, 1],
    "coronal": [1, 0, 0, 0, 0, 1],
    "oblique": [1, 0, 0, 0, 0.939692620786, 0.342020143326],  # 20 degrees
}


@dataclass(frozen=True)
class Grid:
    plane: str = "axial"
    reverse: bool = False
    dz: float = MM

    def index(self, k):
        return 2 * MIDDLE - k if self.reverse else k

    def point(self, x, y, k):
        u, v = np.asarray(PLANES[self.plane], dtype=float).reshape(2, 3)
        offset = (self.index(k) - MIDDLE) * self.dz
        p = (x - 160) * MM * u + (y - 160) * MM * v + offset * np.cross(u, v)
        return np.round(p, 9).tolist()


def uid(label, crest=None, grid=Grid()):
    prefix = "isix-jaw-phantom-v1/"
    if grid != Grid():
        prefix += f"{grid.plane}/{grid.reverse}/{grid.dz}/"
    if crest is not None:
        prefix += "single/" if crest == 0 else f"single-{crest}/"
    return "2.25." + str(uuid.uuid5(uuid.NAMESPACE_URL, prefix + label).int)


def patient_point(x, y, k):
    return Grid().point(x, y, k)


def slices(crest=None, dz=MM):
    row, col = np.indices((SIZE, SIZE), dtype=float)
    x, y = (col - 160) * MM, (row - 178) * MM
    # Half-circle with short straight extensions at the two posterior ends.
    distance = np.abs(np.hypot(x, np.minimum(y, 0)) - 82 * MM)
    arc = 82 * MM * np.arctan2(x, np.maximum(-y, 0)) + np.sign(x) * np.maximum(y, 0)
    tooth = np.hypot(distance, (arc + 4) % 8 - 4)
    speckle = np.random.default_rng(42)
    for k in range(2 * MIDDLE + 1):
        z = (k - MIDDLE) * dz
        head = (x / 55) ** 2 + ((y - 3) / 57) ** 2 + (z / 82) ** 2
        pixels = np.where(head < 1, 40, -1000)
        pixels[(head > 0.86) & (head < 1)] = -90
        pixels[(np.abs(z) < 6) & (distance < 10) & (y < 12)] = -885
        pixels[(x / 13) ** 2 + ((y - 29) / 9) ** 2 < 1] = -975
        if crest is not None:
            # The flat crest provides a known first contact for descending
            # rays. A 2 mm cortical cap covers the core, with a rounded base below.
            if k <= MIDDLE + crest:
                bone = (distance / 6.5) ** 2 + (min(z + 16, 0) / 12) ** 2
                pixels[(bone < 1) & (y < 12)] = 1170
                pixels[(bone < 0.63) & (y < 10) & (k <= MIDDLE + crest - 5)] = 430
        else:
            bone = (distance / 6.5) ** 2 + ((abs(z) - 16) / 12) ** 2
            pixels[(bone < 1) & (y < 12)] = 1170
            pixels[(bone < 0.63) & (y < 10)] = 430
            crown = (tooth < 3.5) & (y < 8) & (abs(z) < 5)
            pixels[crown] = 1720
            pixels[(tooth < 3.5 - 0.15 * abs(z)) & (y < 8) & (abs(z) < 17)] = 1330
        pixels += speckle.integers(-15, 16, size=pixels.shape)
        # The monotonic marker intensities also identify reversals in a panorama.
        for index, (cx, cy) in enumerate(ARCH):
            circle = ((col - cx) * MM) ** 2 + ((row - cy) * MM) ** 2
            pixels[circle + z ** 2 <= 1.3 ** 2] = 2200 + 100 * index
        yield k, pixels.astype("<i2")


def dataset(path, crest=None, grid=Grid()):
    meta = FileMetaDataset()
    meta.MediaStorageSOPClassUID = CTImageStorage
    meta.TransferSyntaxUID = ExplicitVRLittleEndian
    ds = FileDataset(str(path), {}, file_meta=meta, preamble=bytes(128))
    ds.SOPClassUID = CTImageStorage
    ds.StudyInstanceUID = uid("study", crest, grid)
    ds.SeriesInstanceUID = uid("series", crest, grid)
    ds.FrameOfReferenceUID = uid("frame", crest, grid)
    ds.PatientName, ds.PatientID = "SYNTHETIC^Arch", "ISIX-JAW-01"
    ds.PatientBirthDate = ds.PatientSex = ds.ReferringPhysicianName = ds.AccessionNumber = ""
    ds.StudyDate = ds.SeriesDate = ds.AcquisitionDate = ds.ContentDate = "20261221"
    ds.StudyTime = ds.SeriesTime = ds.AcquisitionTime = ds.ContentTime = "120000"
    ds.StudyDescription, ds.SeriesDescription = "Synthetic CT", "Dental arch phantom"
    ds.StudyID, ds.SeriesNumber, ds.AcquisitionNumber = "JAW", 1, 1
    if crest is not None:
        ds.StudyID, ds.SeriesDescription = "JAW-SINGLE", "Single lower arch phantom"
        if crest:
            ds.StudyID = f"JAW-CREST-{crest}"
            ds.SeriesDescription += f" (+{crest * MM:.1f} mm)"
    ds.Modality, ds.BodyPartExamined, ds.PatientPosition = "CT", "HEAD", "HFS"
    ds.Manufacturer, ds.ImageType = "Synthetic phantom", ["DERIVED", "PRIMARY", "AXIAL"]
    ds.PositionReferenceIndicator, ds.KVP = "ISOCENTER", 95
    ds.Rows = ds.Columns = SIZE
    ds.SamplesPerPixel, ds.PhotometricInterpretation = 1, "MONOCHROME2"
    ds.PixelSpacing, ds.ImageOrientationPatient = [MM, MM], PLANES[grid.plane]
    ds.SliceThickness = ds.SpacingBetweenSlices = grid.dz
    ds.BitsAllocated = ds.BitsStored = 16
    ds.HighBit, ds.PixelRepresentation = 15, 1
    ds.RescaleSlope, ds.RescaleIntercept, ds.RescaleType = 1, 0, "HU"
    ds.WindowCenter, ds.WindowWidth = 900, 3900
    return ds


def verify(path, crest=None, grid=Grid()):
    files = sorted(path.glob("*.dcm"))
    assert len(files) == 2 * MIDDLE + 1
    for k, file in enumerate(files):
        ds = dcmread(file)
        assert ds.InstanceNumber == k + 1 and ds.SOPInstanceUID == uid(str(k), crest, grid)
        assert ds.SOPInstanceUID == ds.file_meta.MediaStorageSOPInstanceUID
        assert ds.StudyInstanceUID == uid("study", crest, grid)
        assert ds.SeriesInstanceUID == uid("series", crest, grid)
        assert ds.FrameOfReferenceUID == uid("frame", crest, grid)
        assert ds.ImageOrientationPatient == PLANES[grid.plane] and ds.PixelSpacing == [MM, MM]
        assert ds.ImagePositionPatient == grid.point(0, 0, k)
        assert ds.SliceThickness == ds.SpacingBetweenSlices == grid.dz
        if crest is not None and grid.index(k) > MIDDLE + crest:
            pixels = ds.pixel_array
            assert not np.any((pixels > 55) & (pixels < 2200))
            if grid.index(k) > MIDDLE + 3:
                assert pixels.max() <= 55
        if crest is not None and grid.index(k) == MIDDLE + crest:
            assert ds.pixel_array[96, 168] > 1000
        if k == MIDDLE:
            pixels = ds.pixel_array
            for index, (x, y) in enumerate(ARCH):
                rows, cols = np.where(pixels == 2200 + index * 100)
                assert (cols.mean(), rows.mean()) == (x, y)


def generate(path, crest=None, grid=Grid()):
    if crest is not None and grid.dz != MM:
        raise SystemExit("The single-arch crest requires 0.4 mm spacing")
    manifest = path.parent / (path.name + ".json")
    if manifest.exists() or (path.exists() and any(path.iterdir())):
        raise SystemExit("Choose an empty directory without a matching JSON manifest.")
    path.mkdir(parents=True, exist_ok=True)
    ds = dataset(path, crest, grid)
    for source_index, pixels in slices(crest, grid.dz):
        k = grid.index(source_index)
        ds.InstanceNumber = k + 1
        ds.SOPInstanceUID = ds.file_meta.MediaStorageSOPInstanceUID = uid(str(k), crest, grid)
        ds.ImagePositionPatient = grid.point(0, 0, k)
        ds.SliceLocation = round((source_index - MIDDLE) * grid.dz, 9)
        ds.PixelData = pixels.tobytes()
        ds.save_as(path / f"{k+1:04}.dcm", enforce_file_format=True)
    verify(path, crest, grid)
    info = {
        "PatientID": ds.PatientID, "SeriesInstanceUID": ds.SeriesInstanceUID,
        "StudyInstanceUID": ds.StudyInstanceUID, "FrameOfReferenceUID": ds.FrameOfReferenceUID,
        "shape_xyz": [SIZE, SIZE, 2 * MIDDLE + 1], "spacing_mm": MM,
        "middle_instance": MIDDLE + 1, "curve_xy_zero_based": ARCH,
        "markers_lps_mm": [grid.point(x, y, MIDDLE) for x, y in ARCH],
        "orientation": PLANES[grid.plane], "slice_mm": grid.dz,
        "origins_lps_mm": [grid.point(0, 0, k) for k in range(2 * MIDDLE + 1)],
        "markers_hu": [2200 + 100 * i for i in range(len(ARCH))],
        "sha256": {file.name: hashlib.sha256(file.read_bytes()).hexdigest() for file in sorted(path.glob("*.dcm"))},
    }
    manifest.write_text(json.dumps(info, indent=2) + "\n")
    print(f"Verified {len(info['sha256'])} CT slices. Reference points in {manifest}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--plane", choices=PLANES, default="axial")
    parser.add_argument("--reverse", action="store_true", help="Reverse the slice direction in patient space")
    parser.add_argument("--anisotropic", action="store_true", help="Sample every 0.8 mm along the slice normal")
    shape = parser.add_mutually_exclusive_group()
    shape.add_argument("--single-arch", dest="crest", action="store_const", const=0,
                       help="Only the lower arch with a crest at z=0 mm")
    shape.add_argument("--raised-arch", dest="crest", action="store_const", const=6,
                       help="Same landmarks with the lower crest six slices (2.4 mm) higher")
    args = parser.parse_args()
    generate(args.output, args.crest, Grid(args.plane, args.reverse, 2*MM if args.anisotropic else MM))
