"""Score class-2 masks on regular axial DICOM grids against the LUNA16 evaluation ZIP.

Input directories contain one series of *.dcm files and a byte mask per method,
in increasing patient Z, row-major within each image. Prints no UIDs or paths.
Uses the mass center, six neighbors, and one operating point per method.
"""

import argparse
import csv
import io
import zipfile
from pathlib import Path

import numpy as np
import pydicom


def read_grid(folder):
    slices = [pydicom.dcmread(p, stop_before_pixels=True) for p in folder.glob("*.dcm")]
    if len(slices) < 2:
        raise ValueError("Missing axial stack")
    slices.sort(key=lambda ds: float(ds.ImagePositionPatient[2]))
    ds = slices[0]
    origin = np.asarray(ds.ImagePositionPatient, float)
    dy, dx = map(float, ds.PixelSpacing)
    dz = float(slices[-1].ImagePositionPatient[2] - origin[2]) / (len(slices) - 1)
    if not np.isfinite([dx, dy, dz]).all() or min(dx, dy, dz) <= 0:
        raise ValueError("Invalid spacing")
    for z, image in enumerate(slices):
        if not (image.Modality == "CT" and image.SeriesInstanceUID == ds.SeriesInstanceUID
                and image.FrameOfReferenceUID == ds.FrameOfReferenceUID
                and (image.Rows, image.Columns) == (ds.Rows, ds.Columns)
                and np.allclose(image.PixelSpacing, [dy, dx], rtol=0, atol=1e-5)
                and np.allclose(image.ImageOrientationPatient, [1, 0, 0, 0, 1, 0], rtol=0, atol=1e-5)
                and np.allclose(image.ImagePositionPatient, origin + [0, 0, z * dz], rtol=0, atol=.01)):
            raise ValueError("Mixed series or non-regular axial grid")
    return ds.SeriesInstanceUID, (len(slices), ds.Rows, ds.Columns), origin, np.array([dx, dy, dz])


def centers(mask):
    if mask.max() > 2:
        raise ValueError("Unexpected class")
    points = set(zip(*[a.tolist() for a in np.nonzero(mask == 2)]))
    result = []
    while points:
        group = [points.pop()]
        for z, y, x in group:
            for neighbor in ((z, y, x + 1), (z, y, x - 1), (z, y + 1, x),
                             (z, y - 1, x), (z + 1, y, x), (z - 1, y, x)):
                if neighbor in points:
                    points.remove(neighbor)
                    group.append(neighbor)
        result.append(np.mean(group, axis=0)[::-1])
    if len(result) > 100:
        raise ValueError("Cannot rank more than 100 unscored marks")
    return np.asarray(result).reshape(-1, 3)


def annotations(archive, name):
    rows = {}
    with archive.open("evaluationScript/annotations/" + name + ".csv") as fp:
        for row in csv.DictReader(io.TextIOWrapper(fp, encoding="utf-8-sig")):
            data = [float(row[key]) for key in ("coordX", "coordY", "coordZ", "diameter_mm")]
            if not np.isfinite(data).all():
                raise ValueError("Invalid annotation")
            rows.setdefault(row["seriesuid"], []).append(data)
    return {uid: np.asarray(values) for uid, values in rows.items()}


def match(marks, reference):
    distance = np.linalg.norm(marks[None, :, :] - reference[:, None, :3], axis=2)
    diameter = reference[:, 3:4]
    return distance < np.where(diameter < 0, 10., diameter) / 2.


def score(marks, included, excluded):
    hits = match(marks, included)
    used = hits.any(axis=0)
    ignored = ~used & match(marks, excluded).any(axis=0)
    found = hits.any(axis=1)
    counts = [len(marks), int(ignored.sum()), int((~used & ~ignored).sum()),
              int(found.sum()), len(found)]
    sizes = included[:, 3]
    for subset in (sizes < 6, (sizes >= 6) & (sizes < 10), sizes >= 10):
        counts.extend([int(found[subset].sum()), int(subset.sum())])
    return counts, found


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("zip", type=Path)
    parser.add_argument("cases", nargs="+", type=Path)
    parser.add_argument("--mask", action="append", required=True, help="Mask filename in each folder")
    args = parser.parse_args()
    with zipfile.ZipFile(args.zip) as archive:
        included = annotations(archive, "annotations")
        excluded = annotations(archive, "annotations_excluded")
        known = set(archive.read("evaluationScript/annotations/seriesuids.csv").decode().splitlines())
    grids = [read_grid(folder) for folder in args.cases]
    if len(set(g[0] for g in grids)) != len(grids):
        raise ValueError("Duplicate CT")
    empty = np.empty((0, 4))
    baseline = None
    for arm, mask in enumerate(args.mask):
        print("arm", arm, "case, marks, ignored, FP, TP/N, <6, 6..<10, >=10 (mm)")
        records, found = [], []
        for index, (folder, (uid, shape, origin, spacing)) in enumerate(zip(args.cases, grids)):
            if uid not in known:
                raise ValueError("CT absent from the reference set")
            labels = np.fromfile(folder / mask, dtype=np.uint8).reshape(shape)
            marks = origin + centers(labels) * spacing
            counts, hits = score(marks, included.get(uid, empty), excluded.get(uid, empty))
            print(index + 1, *counts)
            records.append(counts)
            found.extend(hits)
        totals = np.sum(records, axis=0)
        print("total", *totals, "FP/CT", round(totals[2] / len(records), 3))
        current = np.asarray(found, dtype=bool)
        if baseline is None:
            baseline = current
        else:
            print("paired gains, losses", int((current & ~baseline).sum()), int((~current & baseline).sum()))


if __name__ == "__main__":
    main()
