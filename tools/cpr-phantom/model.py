#!/usr/bin/env python3
"""Generate paired STL casts or measure a registration against their landmarks.

Requires numpy, pydicom 3, scikit-image and trimesh 4. Coordinates are patient
LPS millimetres. Import study.stl and shifted.stl, then check the exported
source against the original, unshifted waxup.stl in the same fixture folder.
"""
import argparse
from io import BytesIO
import json
from pathlib import Path
import struct

import numpy as np
from skimage.measure import marching_cubes
import trimesh

from fixture import ARCH, MIDDLE, MM, patient_point, slices


def lower_arch():
    first = MIDDLE - round(16 / MM)
    last = MIDDLE + round(4 / MM)
    frames = []
    for k, pixels in slices():
        if first <= k <= last:
            frames.append(pixels)
        if k == last:
            break
    hu = np.stack(frames)
    z = (np.arange(first, last + 1)[:, None, None] - MIDDLE) * MM
    # The synthetic cancellous core exceeds 400 HU and the soft tissue stays
    # below 60 HU. Cut at the occlusal plane, keeping all seven marker domes.
    markers = hu >= 2000
    study = ((hu >= 300) & (z <= 0)) | markers
    # Support the posterior markers where they span interdental gaps.
    study |= markers.any(axis=0) & (z < 0)
    # An ellipsoidal addition over a single incisor makes the paired model
    # distinguishable without displacing any registration landmark.
    row, col = np.indices(hu.shape[1:])
    cusp = ((col - 180) * MM / 3.3) ** 2 + ((row - 98) * MM / 2.9) ** 2 + (z / 3.1) ** 2 < 1
    return patient_point(0, 0, first), {"study": study, "waxup": study | cusp}


def binary_stl(mask, origin):
    # Padding closes the cut base. Reverse the array axes to get column, row,
    # slice coordinates before converting to the fixture's axial LPS frame.
    vertices, faces, _, _ = marching_cubes(np.pad(mask, 1), 0.5, allow_degenerate=False)
    xyz = (vertices[:, ::-1] - 1) * MM + origin
    data = trimesh.Trimesh(xyz, faces, process=False).export(file_type="stl")
    mesh = trimesh.load_mesh(BytesIO(data), file_type="stl")
    if len(data) != 84 + 50 * len(faces) or struct.unpack_from("<I", data, 80)[0] != len(faces):
        raise ValueError("Unexpected binary STL record count")
    if not (mesh.is_volume and mesh.body_count == 1 and mesh.euler_number == 2
            and np.all(mesh.nondegenerate_faces()) and np.all(mesh.unique_faces())):
        raise ValueError("Expected one closed, consistently oriented genus-zero surface")
    return data, mesh


def generate(output):
    output.mkdir(parents=True, exist_ok=True)
    if any((output / name).exists() for name in ("study.stl", "waxup.stl", "shifted.stl", "landmarks.json")):
        raise SystemExit("Choose a directory without an existing model pair or landmark file.")
    origin, masks = lower_arch()
    centers = [patient_point(x, y, MIDDLE) for x, y in ARCH]
    reference = {"ct_centers_lps_mm": centers, "registration_indices": [0, 3, 6]}
    for name, mask in masks.items():
        data, mesh = binary_stl(mask, origin)
        tops = []
        for x, y, _ in centers:
            selection = np.all(np.isclose(mesh.vertices[:, :2], [x, y], atol=1e-4), axis=1)
            tops.append([x, y, round(float(mesh.vertices[selection, 2].max()), 3)])
        if name == "waxup" and tops != reference["surface_tops_lps_mm"]:
            raise ValueError("Registration landmarks changed between casts")
        reference["surface_tops_lps_mm"] = tops
        reference[name] = {"triangles": len(mesh.faces), "bounds_lps_mm": mesh.bounds.round(3).tolist(),
                           "volume_mm3": round(float(mesh.volume), 3)}
        (output / f"{name}.stl").write_bytes(data)
        print(name, reference[name])
    reference["source_translation_mm"] = [16.0, 0.0, 0.0]
    shifted = trimesh.load_mesh(output / "waxup.stl", process=False)
    shifted.apply_translation(reference["source_translation_mm"])
    shifted.export(output / "shifted.stl")
    (output / "landmarks.json").write_text(json.dumps(reference, indent=2) + "\n")


def verify(folder, export):
    """Infer the exported pose without aligning away errors in that pose."""
    reference = json.loads((folder / "landmarks.json").read_text())
    markers = np.array(reference["surface_tops_lps_mm"])
    x, y = (trimesh.load_mesh(path, process=False).vertices
            for path in (folder / "waxup.stl", export))
    if (x.shape != y.shape or len(x) != 3 * reference["waxup"]["triangles"]
            or markers.shape != (7, 3) or not np.isfinite(y).all()):
        raise ValueError("Expected the original triangle count and seven reference markers")
    # The exporter preserves triangle order. Check the assumption over all
    # corners before using the recovered rigid transform on the known tops.
    a, b = x.mean(axis=0), y.mean(axis=0)
    u, _, vt = np.linalg.svd((x - a).T @ (y - b))
    rotation = u @ vt
    translation = b - a @ rotation
    residual = np.linalg.norm(x @ rotation + translation - y, axis=1).max()
    if np.linalg.det(rotation) <= 0 or not residual < 0.001:
        raise ValueError("Reflected, reordered or deformed export")
    errors = np.linalg.norm(markers @ rotation + translation - markers, axis=1)
    report = {
        "triangles": len(y) // 3, "max_fit_residual_mm": float(residual),
        "translation_mm": translation.tolist(),
        "rotation_deg": float(np.degrees(np.arccos(np.clip((np.trace(rotation) - 1) / 2, -1, 1)))),
        "landmark_errors_mm": errors.tolist(), "max_error_mm": float(errors.max()),
        "passed": bool(errors.max() <= 0.2),
    }
    print(json.dumps(report, indent=2, allow_nan=False))
    return report["passed"]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--check-export", type=Path, help="Check a registered wax-up STL against existing casts")
    args = parser.parse_args()
    if args.check_export:
        raise SystemExit(0 if verify(args.output, args.check_export) else 1)
    generate(args.output)
