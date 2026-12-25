"""Prepare the public FP32 crop model using a local, compatible TotalSegmentator-Swift source tree."""
import argparse
import hashlib
from pathlib import Path
import sys
import tempfile

PIN = {
    'archiveSHA256': 'b1832acde46c0f76cc9aba599e49e986c21c94e522ade4d920602b227e9d6c63',
    'files': {
        'plans.json': 'bfd9ab6cfc0e094ced3aff7d7ad23e00e4d50376110b9fdfce0fbca5564c8ca8',
        'dataset.json': 'e804e08ad8912e3a6f541741c8c78799d75acbd3f4f3f18ff5f211bbd3da961a',
        'fold_0/checkpoint_final.pth': '3489323a4b759506ab46b489eb78b72142f2143aea6e6d828604d754bd7a9270',
    },
}
MANIFEST = '0612b3d9755ba146a25c4fef447fe555fd4ba905bebda06f619227040963c943'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--tools', type=Path, required=True)
    parser.add_argument('--source', type=Path, required=True, help='Parent of the extracted Dataset298 folder')
    parser.add_argument('--license', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    sys.path.insert(0, str(args.tools.resolve()))
    from prepare_mlx_model import catalog_source, export_model, model_directory
    source = catalog_source(298)
    # The total CT predictor uses a 0.8 step on the coarse grid. The nodule
    # predictor uses 0.5. These are two independent sliding-window plans.
    source['step'] = 0.8
    if args.output.exists():
        parser.error('Choose a fresh directory.')
    args.output.parent.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(dir=args.output.parent) as root:
        stage = Path(root) / 'crop'
        manifest = export_model(source, args.source / model_directory(source), [0], PIN, stage,
                                dtype='float32', license_path=args.license)
        if hashlib.sha256((stage / 'mlx-manifest.json').read_bytes()).hexdigest() != MANIFEST:
            raise ValueError('Unexpected model manifest. Check the exporter revision and dependency versions.')
        if args.output.exists():
            raise FileExistsError(args.output)
        stage.rename(args.output)
    print(manifest['folds'][0]['weightsSHA256'])


if __name__ == '__main__':
    main()
