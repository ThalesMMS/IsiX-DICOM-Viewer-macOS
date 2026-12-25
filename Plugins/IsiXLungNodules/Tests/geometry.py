"""Independent synthetic geometry fixture. No model weights, images or network."""
import argparse
from pathlib import Path
import numpy as np
from scipy.ndimage import zoom
from skimage.transform import resize

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('directory', type=Path)
out = parser.parse_args().directory
out.mkdir(exist_ok=True, parents=True)

# DICOM LPS ordered by increasing Z. The network receives the canonical
# orientation with both axial axes flipped. Keep the phantom asymmetric.
shape = (21, 29, 37)
spacing = np.array([2.5, 1.125, 0.75])
source = np.random.default_rng(228).integers(-1300, 400, size=shape).astype('f')
source[:, :2, :2] = -961
source.tofile(out / 'grid.f32')
ras = source[:, ::-1, ::-1].astype('d')
outer = zoom(ras, spacing / 1.5, order=1).astype('i4').astype('f')
assert np.all(np.any(outer != 0, axis=(1, 2)))
normalized = (np.clip(outer, -1024, 100) + np.float32(199105.703125)) / np.float32(13220217.0)
training = np.rint(np.array(outer.shape)*1.5 / [1.25, 0.7421877384185791, 0.7421877384185791]).astype(int)
expected = resize(normalized.astype('d'), training, order=3, mode='edge', anti_aliasing=False)
expected.astype('f').tofile(out / 'prepared.f32')

# Three analytic logits with distinct, off-center peaks. Linearly restore
# logits first. The outer resize acts on the winning class only.
z, y, x = np.indices(training)
scores = np.stack([np.zeros_like(z), 79.75-(x-10)**2-(y-25)**2-(z-13)**2,
                   38.9-(x-28)**2-(y-14)**2-(z-33)**2], axis=-1).astype('f')
scores.tofile(out / 'scores.f32')
working = np.stack([resize(channel.astype('d'), outer.shape, order=1, mode='edge', anti_aliasing=False)
                    for channel in np.moveaxis(scores, -1, 0)], axis=0).argmax(axis=0)
restored = zoom(working, np.array(shape)/np.array(outer.shape), order=0)
restored[:, ::-1, ::-1].astype('u1').tofile(out / 'restored.u8')
print('Synthetic DHW', shape, outer.shape, tuple(map(int, training)), np.bincount(restored.ravel()))
