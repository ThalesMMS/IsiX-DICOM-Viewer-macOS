"""Check an axial 298 lung crop with the original nnU-Net CPU predictor."""
import argparse
import json
from pathlib import Path
import sys

import numpy as np
from scipy.ndimage import zoom
import torch
from nnunetv2.inference.predict_from_raw_data import nnUNetPredictor
from nnunetv2.utilities.plans_handling.plans_handler import PlansManager

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from prepare_crop import PIN


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--tools', type=Path, required=True)
    parser.add_argument('--source', type=Path, required=True)
    parser.add_argument('--volume', type=Path, required=True)
    args = parser.parse_args()
    sys.path.insert(0, str(args.tools.resolve()))
    from mlx_bundle_equivalence import torch_network
    from prepare_mlx_model import catalog_source, model_directory, load_checkpoint, model_specification, verify_file

    torch.set_num_threads(2)
    source = catalog_source(298)
    root = args.source / model_directory(source)
    for name, digest in PIN['files'].items():
        verify_file(root / name, digest)
    dataset = json.loads((root / 'dataset.json').read_text())
    plans = json.loads((root / 'plans.json').read_text())
    name = 'fold_0/checkpoint_final.pth'
    checkpoint, _ = load_checkpoint(root / name, PIN['files'][name], trainer=source['trainer'],
                                    configuration=source['configuration'])
    _, spec = model_specification(plans, dataset, source['configuration'])
    network = torch_network(spec)
    network.load_state_dict(checkpoint['network_weights'], strict=True)
    del checkpoint
    manager = PlansManager(plans)
    configuration = manager.get_configuration(source['configuration'])
    predictor = nnUNetPredictor(tile_step_size=0.8, use_gaussian=True, use_mirroring=False,
                               perform_everything_on_device=False, device=torch.device('cpu'),
                               verbose=False, allow_tqdm=False)
    predictor.manual_initialization(network, manager, configuration, None, dataset, source['trainer'], None)

    case = json.loads(args.volume.read_text())
    spacing = np.array(case['spacing'], dtype='f').astype('d')
    shape = tuple(case['dimensions'][::-1])
    image = np.memmap(args.volume.parent / case['input'], mode='r', dtype='<f4', shape=shape)
    outer = zoom(image.T[::-1, ::-1].astype('d'), spacing / 6, mode='nearest', order=1).T
    outer = outer.astype('i4').astype('f')
    support = np.nonzero(outer)
    crop = tuple(slice(v.min(), v.max() + 1) for v in support)
    stats = plans['foreground_intensity_properties_per_channel']['0']
    data = np.clip(outer[crop], np.float32(stats['percentile_00_5']), np.float32(stats['percentile_99_5']))
    data -= np.float32(stats['mean'])
    data /= np.float32(stats['std'])
    logits = predictor.predict_sliding_window_return_logits(torch.from_numpy(data[None].copy()))
    labels = np.zeros(outer.shape, dtype='u1')
    labels[crop] = logits.argmax(dim=0).numpy()
    restored = zoom(labels, np.array(shape) / np.array(labels.shape), mode='nearest', order=0)[:, ::-1, ::-1]
    lobes = [number for name, number in dataset['labels'].items() if name.startswith('lung_') and '_lobe_' in name]
    if len(lobes) != 5:
        raise ValueError('Unexpected lung labels')
    locations = np.nonzero(np.isin(restored, lobes))[::-1]
    margin = (20 / spacing).astype(int)
    lower = np.maximum(0, np.array([v.min() for v in locations]) - margin)
    upper = np.minimum(case['dimensions'], np.array([v.max() + 1 for v in locations]) + margin)
    print('CPU minus native lower and upper bounds', lower - case['lower'], upper - case['upper'])
    if not np.array_equal(lower, case['lower']) or not np.array_equal(upper, case['upper']):
        raise ValueError('Crop boxes differ')


if __name__ == '__main__':
    main()
