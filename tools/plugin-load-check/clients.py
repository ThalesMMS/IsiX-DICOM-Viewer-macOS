#!/usr/bin/env python3
"""Build disposable clients for Launch.swift --clients [--intel] DIRECTORY.

Pass DIRECTORY and a fixtures folder from generate-plugin-load-fixtures.py
--deferred. For arm64 copy a verified development app as DIRECTORY/Viewer.app.
For Intel use --intel here and on Launch.swift after building the Intel package.
No plugins are installed. Optionally include a signed external plugin as a
negative control in the same discovery pass. Inspect its result in launch-*/log.
"""
import argparse
from pathlib import Path
import plistlib
import subprocess

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def run(*args):
    subprocess.run(args, check=True)


def client(folder, name, suffix, info):
    contents = folder / (name + suffix) / 'Contents'
    (contents / 'MacOS').mkdir(parents=True)
    (contents / 'Info.plist').write_bytes(plistlib.dumps({
        'CFBundleName': name, 'CFBundleExecutable': name, 'CFBundlePackageType': 'BNDL',
        'CFBundleIdentifier': 'org.isix.qa.' + name, 'CFBundleVersion': '1',
        'CFBundleShortVersionString': '1.0', 'LSMinimumSystemVersion': '15.0', **info}))
    return contents / 'MacOS' / name


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    parser.add_argument('fixtures', type=Path)
    parser.add_argument('--intel', action='store_true')
    parser.add_argument('--extra', type=Path)
    args = parser.parse_args()
    root = args.directory.resolve()
    if (ROOT / 'local-validation').resolve() not in root.parents:
        parser.error('Use a fresh directory under local-validation')
    folder = root / 'clients'
    folder.mkdir(parents=True)
    build = ROOT / 'build'
    if args.intel:
        build /= 'x86_64'
    arch = 'x86_64' if args.intel else 'arm64'
    include = build / 'Intermediates.noindex/Horos.build/Release/VTK.build/Install/include'
    products = build / 'Build/Products/Release'

    for case in ('Required', 'Optional', 'Provider', 'Consumer'):
        name = 'QADeferred' + case + '.horosplugin'
        run('ditto', args.fixtures / name, folder / name)
    matrix = client(folder, 'QAMatrix', '.horosplugin', {
        'pluginType': 'Database', 'MenuTitles': ['QAMatrix'], 'NSPrincipalClass': 'QAMatrix'})
    run('xcrun', 'clang++', '-arch', arch, '-mmacosx-version-min=15.0', '-bundle',
        '-undefined', 'dynamic_lookup', '-Wl,-no_fixup_chains', '-std=c++17', '-fobjc-arc',
        '-I', include, '-framework', 'Foundation', HERE / 'MatrixClient.mm', '-o', matrix)
    imports = subprocess.check_output(['xcrun', 'llvm-objdump', '--macho', '--lazy-bind', matrix], text=True)
    if not any('__la_symbol_ptr' in line and 'vtkMatrix4x4' in line and 'MultiplyPoint' in line
               for line in imports.splitlines()):
        raise SystemExit('Missing deferred VTK import')

    commands = client(folder, 'QACommands', '.isixplugin', {
        'IsiXPluginAPIVersion': 1, 'IsiXPluginCapabilities': [], 'NSPrincipalClass': 'QACommands.Client'})
    target = ['xcrun', 'swiftc', '-target', arch + '-apple-macosx15.0', '-F', products]
    obj = root / 'QACommands.o'
    run(*target, '-parse-as-library', '-module-name', 'QACommands', '-emit-object',
        HERE / 'CommandClient.swift', '-o', obj)
    run(*target, '-Xlinker', '-bundle', '-framework', 'IsiXPluginKit', '-Xlinker', '-rpath',
        '-Xlinker', '@executable_path/../Frameworks', obj, '-o', commands)
    for executable in (matrix, commands):
        run('codesign', '--force', '--sign', '-', executable.parents[2])
    if args.extra:
        if args.extra.suffix != '.horosplugin' or (folder / args.extra.name).exists():
            parser.error('Expected a distinct external bundle')
        run('codesign', '--verify', '--strict', '--deep', args.extra)
        run('ditto', args.extra, folder / args.extra.name)
    for plugin in folder.iterdir():
        run('codesign', '--verify', '--strict', '--deep', plugin)


if __name__ == '__main__':
    main()
