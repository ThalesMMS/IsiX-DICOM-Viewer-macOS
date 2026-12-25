"""Build the arm64 research plugin from an existing local segmentation-engine build."""
import argparse
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
NAME = 'IsiXLungNodules'
CORE = 'TotalSegmentatorSwift_TotalSegmentatorCore.bundle'
OBJECTS = ['TotalSegmentatorPluginEngine', 'TotalSegmentatorCore', 'TotalSegmentatorMLXPipeline',
           'TotalSegmentatorMLX', 'MLX', 'Cmlx', 'cLogSupport', 'RealModule', 'ComplexModule',
           '_NumericsShims', 'Numerics']


def build():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--engine', type=Path, required=True, help='TotalSegmentator plugin build/engine')
    parser.add_argument('--products', type=Path, help='override engine/Products/Release')
    parser.add_argument('--source', type=Path, required=True, help='matching plugin sources with submodule')
    parser.add_argument('--sdk', type=Path, required=True, help='folder containing IsiXPluginKit.framework')
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--test', choices=['Equivalence', 'WindowTests', 'DetectorValidation', 'GeometryTests'])
    args = parser.parse_args()
    engine = args.engine.resolve()
    products = (args.products or engine / 'Products/Release').resolve()
    packs = engine / 'DerivedData/SourcePackages/checkouts'
    with tempfile.TemporaryDirectory() as tmp:
        exports = Path(tmp) / 'Exports.exp'
        exports.write_text('# Bundle entry via runtime only\n')
        args.output.mkdir(parents=True, exist_ok=True)
        command = ['xcrun', 'swiftc', '-swift-version', '6', '-parse-as-library', '-O',
                   '-target', 'arm64-apple-macos15.0', '-module-name', NAME, '-I', products,
                   '-Xcc', '-I' + str(packs / 'mlx-swift/Source/Cmlx/include'),
                   '-Xcc', '-I' + str(packs / 'swift-numerics/Sources/_NumericsShims/include'),
                   '-Xcc', '-fmodule-map-file=' + str(engine / 'Intermediates/GeneratedModuleMaps/cLogSupport.modulemap'),
                   '-lc++', '-Xlinker', '-dead_strip', '-framework', 'Metal', '-framework', 'Accelerate',
                   *(products / (name + '.o') for name in OBJECTS),
                   HERE / 'Sources/LungNetwork.swift', HERE / 'Sources/LungPipeline.swift']
        if args.test:
            binary = args.output / args.test
            resources = args.output
            command += [HERE / 'Tests' / (args.test + '.swift')]
        else:
            bundle = args.output / (NAME + '.isixplugin')
            if bundle.exists():
                parser.error('Choose a fresh output folder.')
            contents = bundle / 'Contents'
            binary = contents / 'MacOS' / NAME
            resources = contents / 'Resources'
            binary.parent.mkdir(parents=True)
            resources.mkdir()
            info = dict(CFBundleDevelopmentRegion='en', CFBundleExecutable=NAME,
                        CFBundleIdentifier='com.thalesmms.isix.lungnodules', CFBundleName='Lung Candidates',
                        CFBundleShortVersionString='0.2.0', CFBundleVersion='2', CFBundlePackageType='BNDL',
                        CFBundleInfoDictionaryVersion='6.0', LSMinimumSystemVersion='15.0',
                        NSPrincipalClass=NAME + '.LungPlugin', IsiXPluginAPIVersion=1,
                        NSHumanReadableCopyright='© 2026 Thales Matheus M Santos (ThalesMMS), LGPL-3.0-only',
                        IsiXPluginCapabilities=['viewer.read','viewer.volume','viewer.mask'])
            (contents / 'Info.plist').write_bytes(plistlib.dumps(info))
            command += ['-F', args.sdk, '-framework', 'IsiXPluginKit', '-framework', 'AppKit',
                        '-Xlinker', '-bundle', '-Xlinker', '-exported_symbols_list', '-Xlinker', exports,
                        HERE / 'Sources/LungPlugin.swift']
            licenses = resources / 'Licenses'
            licenses.mkdir()
            for folder, path, names in [
                    ('TotalSegmentator-Swift', args.source / 'Vendor/TotalSegmentator-Swift', ['LICENSE', 'NOTICE']),
                    ('TotalSegmentatorPlugin', args.source, ['LICENSE', 'NOTICE', 'COPYING', 'COPYING.LESSER']),
                    ('MLX', packs / 'mlx-swift/Source/Cmlx/mlx', ['LICENSE']),
                    ('mlx-swift', packs / 'mlx-swift', ['LICENSE']),
                    ('swift-numerics', packs / 'swift-numerics', ['LICENSE.txt'])]:
                for name in names:
                    shutil.copyfile(path / name, licenses / (folder + '-' + name))
        subprocess.run([*command, '-o', binary], check=True)
        shutil.copyfile(products / 'mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib', resources / 'mlx.metallib')
        shutil.copytree(products / CORE, resources / CORE, dirs_exist_ok=True)
        if not args.test:
            subprocess.run(['codesign','--sign','-','--force',bundle], check=True)
            subprocess.run(['codesign','--verify','--strict',bundle], check=True)
        print(binary)


if __name__ == '__main__':
    build()
