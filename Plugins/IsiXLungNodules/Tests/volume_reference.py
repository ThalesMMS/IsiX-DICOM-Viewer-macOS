"""Compare a supplied native mask with the original CPU network, holding the crop fixed."""
from itertools import product
import json
from pathlib import Path
from time import monotonic

import numpy as np
from scipy.ndimage import zoom
from skimage.transform import resize
import torch
from nnunetv2.inference.sliding_window_prediction import compute_gaussian, compute_steps_for_sliding_window


def load_case(path):
    metadata = json.loads(path.read_text())
    shape = tuple(reversed(metadata['dimensions']))
    spacing = np.array(metadata['spacing'][::-1], dtype='f').astype('d')
    original = np.memmap(path.parent / metadata['input'], mode='r', dtype='<f4', shape=shape)
    actual = np.memmap(path.parent / metadata['labels'], mode='r', dtype='u1', shape=shape)
    if (actual > 2).any() or not np.all(np.isfinite(spacing) & (spacing > 0)):
        raise ValueError('Expected a three-class mask and a regular CT grid')
    bounds = tuple(zip(metadata['lower'][::-1], metadata['upper'][::-1]))
    if not all(0 <= lo < hi <= axis for (lo, hi), axis in zip(bounds, shape)):
        raise ValueError('Invalid crop')
    box = tuple(slice(lo, hi) for lo, hi in bounds)

    # Crop before canonicalization. Both image axes reverse from LPS to RAS.
    source = original[box][:, ::-1, ::-1].astype('i4').astype('d')
    outer = zoom(source, spacing / 1.5, order=1, mode='nearest').astype('i4').astype('f')
    del source
    occupied = outer != 0
    inner = []
    for i in range(3):
        active = np.where(occupied.any(axis=tuple(j for j in range(3) if j != i)))[0]
        inner.append(slice(active[0], active[-1] + 1))
    inner = tuple(inner)
    values = np.clip(outer[inner], -1024, 100)
    values -= np.float32(-199105.703125)
    values /= np.float32(13220217.0)
    training = np.rint(np.array(values.shape) * 1.5 / [1.25, 0.7421877384185791, 0.7421877384185791]).astype(int)
    image = resize(values.astype('d'), training, order=3, mode='edge', anti_aliasing=False).astype('f')
    return image, actual, box, outer.shape, inner


def restore(scores, shape, box, outer, inner):
    target = tuple(s.stop - s.start for s in inner)
    restored = np.empty((3,) + target, dtype=scores.dtype)
    for i in range(3):
        restored[i] = resize(scores[i].astype('d'), target, order=1, mode='edge', anti_aliasing=False)
    working = np.zeros(outer, dtype='u1')
    working[inner] = restored.argmax(axis=0)
    output = np.zeros(shape, dtype='u1')
    target = np.array([s.stop - s.start for s in box])
    output[box] = zoom(working, target / np.array(outer), order=0, mode='nearest')[:, ::-1, ::-1]
    return output


def agreement(output, reference):
    matrix = np.bincount((output * 3 + reference).ravel(), minlength=9).reshape(3, 3)
    counts = matrix.sum(axis=0) + matrix.sum(axis=1)
    dice = [float(2 * matrix[i, i] / counts[i]) if counts[i] else None for i in range(3)]
    return dict(confusion=matrix.tolist(), dice=dice, agreement=float(matrix.trace() / matrix.sum()))


@torch.inference_mode()
def compare(network, path: Path, folder: Path):
    image, native, box, outer, inner = load_case(path)
    patch = (128, 192, 192)
    needed = np.maximum(0, np.array(patch) - image.shape)
    padded = np.pad(image, tuple(zip(needed // 2, needed - needed // 2)))
    steps = compute_steps_for_sliding_window(padded.shape, patch, 0.5)
    gaussian = compute_gaussian(patch, sigma_scale=1/8, value_scaling_factor=10, device=torch.device('cpu'))
    unpad = tuple(slice(int(n//2), int(n//2 + length)) for n, length in zip(needed, image.shape))
    del image
    pairs = [(torch.zeros((3,) + padded.shape, dtype=dtype), torch.zeros(padded.shape, dtype=dtype))
             for dtype in (torch.float32, torch.float16)]
    started = monotonic()
    total = int(np.prod([len(s) for s in steps]))
    for i, start in enumerate(product(*steps)):
        window = tuple(slice(a, a + n) for a, n in zip(start, patch))
        logits = network(torch.from_numpy(padded[window].copy())[None, None])[0]
        logits *= gaussian
        for scores, weights in pairs:
            scores[(slice(None),) + window] += logits
            weights[window] += gaussian
        del logits
        print('Window', i + 1, 'of', total, 'seconds', round(monotonic() - started, 2), flush=True)

    result = dict(windows=total)
    for name, (scores, weights) in zip(('float32', 'float16'), pairs):
        torch.div(scores, weights, out=scores)
        values = scores[(slice(None),) + unpad].numpy()
        if not np.isfinite(values).all():
            raise ValueError('Nonfinite prediction')
        restored = restore(values, native.shape, box, outer, inner)
        result[name] = agreement(restored, native)
    print(json.dumps(result))
    (folder / 'comparison.json').write_text(json.dumps(result, indent=2))
    if result['float32']['agreement'] < 0.999:
        raise ValueError('Class agreement below 99.9 percent')
