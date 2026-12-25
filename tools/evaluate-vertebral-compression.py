#!/usr/bin/env python3
"""Fit or evaluate the local review rule on VerSe 2019, with the original split.

Requires macOS, Xcode, numpy, scipy, nibabel, openpyxl. Supply a local folder
containing metadata.xlsx (Appendix E1, DOI 10.1148/ryai.2020190138) and the
dataset-verse19{training,validation,test}.zip files. The tool emits aggregate
measurements only. No network requests. See --help for the two separate runs.
"""
import argparse
from collections import Counter
import gzip
import json
from pathlib import Path
import re
import warnings
import subprocess
import sys
import tempfile
import zipfile

import nibabel as nib
import numpy as np
from openpyxl import load_workbook
from scipy import ndimage, optimize, special

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tests'))
from isix_modules import module_flags  # noqa: E402

LEVELS = [f'T{i}' for i in range(1, 13)] + [f'L{i}' for i in range(1, 6)]
SPLITS = {'training': 'training', 'validation': 'validation public', 'test': 'test secret'}


def compile_reader(folder):
    flags = module_flags('IsiXSegmentation', folder, ('-enable-testing', '-O'))
    reader = folder / 'measure'
    subprocess.run(['xcrun', 'swiftc', '-O', Path(__file__).with_name('VertebralCompressionStudy.swift'),
                    *flags, '-o', reader], check=True)
    return reader


def read_reference(path, split):
    sheet = load_workbook(path, read_only=True, data_only=True).worksheets[0]
    subjects, exams = {}, {}
    for row in sheet.values:
        if row[2] not in SPLITS.values():
            continue
        if subjects.setdefault(row[1], row[2]) != row[2]:
            raise ValueError('patient belongs to more than one partition')
        if row[2] == SPLITS[split]:
            if row[0] in exams:
                raise ValueError('duplicate examination')
            exams[row[0]] = (row[1], bool(row[10]), row[12:29])
    if len(subjects) != 141 or len(exams) != (80 if split == 'training' else 40):
        raise ValueError('unexpected partition')
    return exams


def body_crop(mask, box, code, transform, ct):
    """Approximate body from a whole-vertebra annotation, not from the grades.

    Sample in LPS at 1 mm. Keep the anterior part up to a central void at
    the canal. This proxy cannot measure the accuracy of the segmenter.
    """
    if box is None:
        return 'absent'
    if any(s.start == 0 or s.stop == n for s, n in zip(box, mask.shape)):
        return 'edge'
    local = mask[box] == code
    if np.count_nonzero(local) < 64:
        return 'small'
    matrix = transform[:3, :3]
    offset = transform[:3, 3] + matrix @ [s.start for s in box]
    corners = np.indices((2, 2, 2)).reshape(3, -1) * (np.array(local.shape)[:, None] - 1)
    points = matrix @ corners + offset[:, None]
    origin = np.floor(points.min(axis=1)) - 2
    shape = (np.ceil(points.max(axis=1)) - origin + 3).astype(int)
    if shape.max() > 160:
        return 'extent'
    inverse = np.linalg.inv(matrix)
    grid = ndimage.affine_transform(local, inverse, inverse @ (origin - offset),
                                    output_shape=shape, order=0, prefilter=False)
    x, y, _ = np.nonzero(grid)
    if not len(y):
        return 'small'
    first = y.min()
    center = np.median(x[y <= first + 0.3 * np.ptp(y)])
    chord = np.bincount(y[np.abs(x - center) <= 3], minlength=shape[1])
    peak = np.max(chord[first:first + 16])
    if peak < 24:
        return 'unclear'
    gap = np.convolve((chord < 0.20 * peak).astype(int), [1, 1, 1], mode='valid')
    ends = np.flatnonzero(gap[first + 10:first + 48] == 3)
    if not len(ends):
        return 'canal'
    grid[:, first + 10 + ends[0]:] = False
    labels, count = ndimage.label(grid)
    if not count:
        return 'empty'
    grid = labels == (1 + np.argmax(np.bincount(labels.ravel())[1:]))
    index = ndimage.find_objects(grid, max_label=1)[0]
    inner = tuple(slice(s.start - 1, s.stop + 1) for s in index)
    grid = grid[inner]
    origin += [s.start for s in inner]
    if grid.sum() < 64:
        return 'small'
    image = None
    if ct is not None:
        # Same nearest-neighbour samples as the body, no interpolation
        # across the endplate when checking for high-density material.
        image = ndimage.affine_transform(ct[box], inverse, inverse @ (origin - offset),
                                         output_shape=grid.shape, order=0,
                                         prefilter=False, output=np.float32)
    return grid, origin, image


def measure(reader, mask_img, ct_img):
    if ct_img is not None:
        if ct_img.shape != mask_img.shape or not np.allclose(ct_img.affine, mask_img.affine, atol=0.01):
            return {i: {'result': 'grid'} for i in range(len(LEVELS))}
    mask = np.asarray(mask_img.dataobj, dtype=np.uint8)
    ct = np.asanyarray(ct_img.dataobj) if ct_img is not None else None
    boxes = ndimage.find_objects(mask, max_label=24)
    transform = np.diag([-1., -1., 1., 1.]) @ mask_img.affine
    crops, result = [], {}
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp)
        for i, name in enumerate(LEVELS):
            code = 8 + i
            crop = body_crop(mask, boxes[code - 1], code, transform, ct)
            if isinstance(crop, str):
                result[i] = {'result': crop}
                continue
            grid, origin, image = crop
            grid.ravel(order='F').tofile(path / (name + '.mask'))
            if image is not None:
                image.ravel(order='F').tofile(path / (name + '.hu'))
            x, y, z = grid.shape
            crops.append(dict(level=i, x=x, y=y, z=z, origin=origin.tolist(), ct=image is not None))
        (path / 'crops.json').write_text(json.dumps(crops))
        rows = json.loads(subprocess.check_output([reader, path]))
        for row in rows:
            result[row['level']] = row
        if sorted(result) != list(range(len(LEVELS))):
            raise ValueError('incomplete level accounting')
    return result


def dataset(data, reader, split, max_ct_mib=None):
    """Only consult the reference partition selected for this run."""
    exams = read_reference(data / 'metadata.xlsx', split)
    series = []
    with zipfile.ZipFile(data / f'dataset-verse19{split}.zip') as archive:
        # The training partitions only require the annotation entries.
        # Iterate them directly so a local mask-only archive also works.
        suffix = '_ct.nii.gz' if split == 'test' else '_seg-vert_msk.nii.gz'
        for member in archive.namelist():
            if not member.startswith('dataset-') or not member.endswith(suffix):
                continue
            ids = re.findall(r'verse(\d+)', Path(member).name)
            subject, material, grades = exams.pop(int(ids[-1]))
            if subject != int(ids[0]):
                raise ValueError('subject mismatch')
            def volume(filename):
                return nib.Nifti1Image.from_bytes(gzip.decompress(archive.read(filename)))
            seg_name = member.replace('/rawdata/', '/derivatives/').replace('_ct.nii.gz', '_seg-vert_msk.nii.gz')
            use_ct = (split == 'test' and
                      (max_ct_mib is None or archive.getinfo(member).file_size <= max_ct_mib * 2**20))
            rows = measure(reader, volume(seg_name), volume(member) if use_ct else None)
            if split == 'test' and not use_ct:
                # Preserve the entire denominator even in a transfer-limited
                # run. A measured contour alone never yields a proposal.
                for reading in rows.values():
                    if reading['result'] == 'features':
                        reading['result'] = 'missingCT'
            for i, grade in enumerate(grades):
                if grade is None:
                    continue
                if grade not in (0, 1, 2, 3, 'x'):
                    raise ValueError('unexpected reference')
                series.append(dict(subject=subject, material=material, grade=grade, exam=int(ids[-1]), ct=use_ct,
                                   known=grade != 'x', positive=grade in (1, 2, 3), **rows[i]))
    if exams:
        raise ValueError('missing exams')
    return series


def learn(rows):
    """Weighted, penalised logistic regression. Equal patient mass within class."""
    eligible = [r for r in rows if r['known'] and 'features' in r]
    counts = Counter((r['subject'], r['positive']) for r in eligible)
    weight = np.array([1 / counts[r['subject'], r['positive']] for r in eligible])
    values = np.array([r['features'] for r in eligible])
    y = np.array([float(r['positive']) for r in eligible])
    if min(np.sum(y), np.sum(1-y)) < 10:
        raise ValueError('insufficient examples to fit')
    weight[y == 0] /= 2 * weight[y == 0].sum()
    weight[y == 1] /= 2 * weight[y == 1].sum()
    center = values.mean(axis=0)
    scale = values.std(axis=0)
    z = (values - center) / scale
    design = np.column_stack((np.ones_like(y), z))

    def loss(beta):
        logit = design @ beta
        regularizer = np.r_[0., beta[1:]] * 0.05
        value = np.dot(weight, np.logaddexp(0., logit) - y * logit) + beta @ regularizer / 2
        derivative = design.T @ (weight * (special.expit(logit) - y)) + regularizer
        return value, derivative

    fit = optimize.minimize(loss, np.zeros(design.shape[1]), jac=True, method='BFGS')
    if not fit.success:
        raise ValueError(fit.message)
    coefficients = fit.x[1:] / scale
    return coefficients, fit.x[0] - coefficients @ center


def score(row, coefficients, constant):
    if 'features' not in row:
        return -np.inf
    a, b, loss = row['features'][:3]
    if max(a, b, loss) < 0.10:
        return -np.inf
    return coefficients @ row['features'] + constant


def calibrate(rows, coefficients, constant):
    # Among operating points with at most 0.5 false proposals per scan,
    # favour more true positives, then fewer false proposals, then the
    # largest threshold yielding the same calls.
    candidates = []
    for threshold in np.arange(-2., 3.01, 0.05):
        selected = [r for r in rows if r['known'] and score(r, coefficients, constant) >= threshold]
        tp = sum(r['positive'] for r in selected)
        fp = len(selected) - tp
        if fp <= 20:
            candidates.append((tp, -fp, threshold))
    threshold = max(candidates)[-1]
    return round(float(constant - threshold), 8), np.round(coefficients, 8)


def metrics(rows, decision):
    assessable = [r for r in rows if r['known']]
    selected = [r for r in assessable if decision(r)]
    tp = sum(r['positive'] for r in selected)
    positives = sum(r['positive'] for r in assessable)
    print(f"{tp}/{positives} detected, {len(selected)-tp} false proposals",
          f"({len(assessable)} reference grades)")


def train(train_rows, validation_rows):
    coefficients, constant = learn(train_rows)
    intercept, weights = calibrate(validation_rows, coefficients, constant)
    print(f'Intercept {intercept}, coefficients {list(map(float, weights))}')
    for label, subset in [('Training', train_rows), ('Validation', validation_rows)]:
        print(label, len(subset), dict(Counter(r['result'] for r in subset)))
        metrics(subset, lambda r: score(r, weights, intercept) >= 0)
    return intercept, weights


def evaluate(rows):
    for group, subset in [('All', rows), ('Material', [r for r in rows if r['material']]),
                          ('No material', [r for r in rows if not r['material']])]:
        scans = len({r['exam'] for r in subset})
        people = len({r['subject'] for r in subset})
        print(group, scans, 'scans,', people, 'subjects,', len(subset), 'levels', dict(Counter(r['result'] for r in subset)))
        print('CT supplied for', len({r['exam'] for r in subset if r['ct']}), 'scans')
        print('Calibrated rule')
        metrics(subset, lambda r: r['result'] == 'candidate')
        print('Evaluable', end=' ')
        metrics([r for r in subset if r['result'] in ('candidate', 'noCandidate')], lambda r: r['result'] == 'candidate')
        print('Geometric comparator')
        metrics(subset, lambda r: r['result'] in ('candidate', 'noCandidate') and
                min(r['heights'][:2]) <= 0.8 * r['heights'][2])
        print('No contour or rejected before Swift',
              sum(r['result'] in ('grid', 'absent', 'edge', 'small', 'extent', 'unclear', 'canal', 'empty') for r in subset))
        print('Foreign material at level', dict(Counter(r['result'] for r in subset if not r['known'])))
        for grade in (1, 2, 3):
            print('Grade', grade, dict(Counter(r['result'] for r in subset if r['grade'] == grade)))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('stage', choices=('fit', 'test'),
                        help='fit on training and calibrate on validation, or run frozen Swift on test')
    parser.add_argument('data', type=Path)
    parser.add_argument('--max-ct-mib', type=int,
                        help='For a transfer-limited test, abstain when the NIfTI .gz exceeds this size')
    args = parser.parse_args()
    warnings.filterwarnings('ignore', message='Unknown extension is not supported.*', module='openpyxl.*')
    with tempfile.TemporaryDirectory() as folder:
        reader = compile_reader(Path(folder))
        if args.stage == 'fit':
            train(dataset(args.data, reader, 'training'), dataset(args.data, reader, 'validation'))
        else:
            evaluate(dataset(args.data, reader, 'test', args.max_ct_mib))


if __name__ == '__main__':
    main()
