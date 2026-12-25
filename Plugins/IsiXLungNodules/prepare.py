"""Convert the pinned open CT research checkpoint to a local MLX bundle."""
import argparse
from hashlib import sha256
import io
import json
from pathlib import Path
import struct
import zipfile
import numpy as np
import torch

ARCH = 'dynamic_network_architectures.architectures.unet.ResidualEncoderUNet'
SOURCE = '8ff2651b4c0b48914b890f115cac94e7dad29c164b4eaa475ef68c11fd2680d4'
BASE = 'Dataset913_lung_nodules/nnUNetTrainer_MOSAIC_1k_QuarterLR_NoMirroring__nnUNetPlans__3d_fullres/'


def digest(path):
    checksum = sha256()
    with path.open('rb') as handle:
        for chunk in iter(lambda: handle.read(1048576), b''):
            checksum.update(chunk)
    return checksum.hexdigest()


def read_checkpoint(archive):
    if digest(archive) != SOURCE:
        raise ValueError('Unexpected archive. Use the pinned Dataset913 release.')
    with zipfile.ZipFile(archive) as z:
        plan = json.loads(z.read(BASE + 'plans.json'))
        settings = plan['configurations']['3d_fullres']
        a = settings['architecture']
        if (a['network_class_name'] != ARCH or settings['patch_size'] != [128, 192, 192]
                or a['arch_kwargs']['n_blocks_per_stage'] != [1, 3, 4, 6, 6, 6]
                or plan['transpose_forward'] != [0, 1, 2]):
            raise ValueError('Unsupported residual encoder')
        with torch.serialization.safe_globals([(np._core.multiarray.scalar, 'numpy.core.multiarray.scalar'),
                                               np.dtype, np.dtypes.Float64DType, np.dtypes.Float32DType]):
            state = torch.load(io.BytesIO(z.read(BASE + 'fold_0/checkpoint_final.pth')),
                               weights_only=True, map_location='cpu')
    return plan, state['network_weights']


def canonical(name):
    return (not name.startswith('decoder.encoder.') and '.all_modules.' not in name and
            (not name.startswith('decoder.seg_layers.') or name.startswith('decoder.seg_layers.4.')))


def convert(state, folder):
    # Stable tensor order and header independent of the installed safetensors library.
    header, offset, arrays = {}, 0, []
    for name in sorted(filter(canonical, state)):
        tensor = state[name].detach().numpy()
        if tensor.dtype != np.float32 or not np.isfinite(tensor).all():
            raise ValueError(name)
        if tensor.ndim == 5:
            axes = (1, 2, 3, 4, 0) if 'transpconvs' in name else (0, 2, 3, 4, 1)
            tensor = tensor.transpose(*axes)
        header[name] = dict(dtype='F32', shape=list(tensor.shape), data_offsets=[offset, offset + tensor.nbytes])
        offset += tensor.nbytes
        arrays.append(tensor)
    encoded = json.dumps(header, separators=(',', ':')).encode()
    encoded += b' ' * (-len(encoded) % 8)
    folder.mkdir(parents=True, exist_ok=True)
    target = folder / 'lung913.safetensors'
    with target.open('xb') as handle:
        handle.write(struct.pack('<Q', len(encoded)))
        handle.write(encoded)
        for array in arrays:
            handle.write(array.tobytes(order='C'))
    manifest = dict(architecture=ARCH, dataset=913, source=SOURCE, sha256=digest(target), count=len(header))
    (folder / 'manifest.json').write_text(json.dumps(manifest, indent=2))
    print(manifest)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('archive', type=Path)
    parser.add_argument('folder', type=Path)
    args = parser.parse_args()
    plan, state = read_checkpoint(args.archive)
    convert(state, args.folder)
