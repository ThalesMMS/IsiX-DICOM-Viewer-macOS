#!/usr/bin/env python3
"""Build the native AI report plugin, optionally running offline macOS tests.

    python3 Plugins/IsiXAIReport/build.py --test --arch universal

Requires Xcode command-line tools and macOS 15+. No Python packages, model
weights, API key or patient images are needed to build or test.
"""
from pathlib import Path
import argparse
import importlib.util
import platform
import subprocess
import sys

PLUGIN = Path(__file__).resolve().parent
ROOT = PLUGIN.parents[1]


def load_tool(name):
    spec = importlib.util.spec_from_file_location(name.replace('-', '_'), ROOT / 'tools' / f'{name}.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--sdk', type=Path, help='folder containing the public IsiXPluginKit.framework')
    parser.add_argument('--output', type=Path, default=ROOT / 'build' / 'IsiXAIReport')
    parser.add_argument('--arch', choices=('arm64', 'x86_64', 'universal'), default='arm64')
    parser.add_argument('--test', action='store_true', help='compile and run synthetic-volume and mocked-network tests')
    parser.add_argument('--identity', default='-', help='codesign identity; ad hoc by default')
    args = parser.parse_args()
    if sys.platform != 'darwin':
        parser.error('This plugin requires macOS and the Xcode command-line tools to compile.')
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    exporter = load_tool('export-isix-plugin-kit')
    builder = load_tool('build-isix-example-plugin')
    arches = ['arm64', 'x86_64'] if args.arch == 'universal' else [args.arch]
    native_arch = platform.machine()
    if native_arch not in ('arm64', 'x86_64'):
        parser.error(f'Unsupported test host architecture: {native_arch}')
    host_sdk = output / 'test-host-sdk'
    if args.sdk is None or args.test:
        host_arches = sorted(set(arches + ([native_arch] if args.test else [])))
        framework = exporter.compile_framework(host_sdk, host_arches, include_host_interface=True)
    if args.sdk is None:
        sdk = output / 'public-sdk'
        exporter.export(framework, sdk, 'swiftc')
    else:
        sdk = args.sdk.resolve()
    if not (sdk / 'IsiXPluginKit.framework').is_dir():
        parser.error(f'{sdk}: IsiXPluginKit.framework was not found')

    resources = [(PLUGIN / 'README.md', 'README.md'),
                 (ROOT / 'COPYING', 'COPYING'), (ROOT / 'COPYING.LESSER', 'COPYING.LESSER')]
    bundle = builder.build(sdk, output, args.arch, name='IsiXAIReport', module='IsiXAIReport',
                           principal_class='IsiXAIReport.AIReportPlugin', plugin=PLUGIN,
                           optimize=True, extra=['-lz'], resources=resources, identity=args.identity)
    subprocess.run(['codesign', '--verify', '--strict', str(bundle)], check=True)
    binary = bundle / 'Contents' / 'MacOS' / 'IsiXAIReport'
    subprocess.run(['xcrun', 'lipo', '-verify_arch', *arches, str(binary)], check=True)
    if (bundle / 'Contents' / 'Frameworks').exists():
        raise SystemExit('The plugin must use the host framework, never embed another copy.')

    if args.test:
        # Host SPI constructs synthetic SDK snapshots only in this executable.
        # The production bundle above compiles against the stripped public SDK.
        executable = output / 'AIReportTests'
        core = ['ReportModels.swift', 'VolumeExporter.swift', 'ReportPrompt.swift', 'OpenAIReportClient.swift']
        tests = sorted((PLUGIN / 'Tests').glob('*.swift'))
        subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-parse-as-library',
                        '-target', f'{native_arch}-apple-macos15.0',
                        '-F', str(host_sdk), '-framework', 'IsiXPluginKit',
                        '-Xlinker', '-rpath', '-Xlinker', str(host_sdk), '-lz',
                        '-o', str(executable),
                        *[str(PLUGIN / 'Sources' / source) for source in core],
                        *map(str, tests)], check=True)
        subprocess.run([str(executable)], check=True, timeout=180)

    archive = output / 'IsiXAIReport.isixplugin.zip'
    archive.unlink(missing_ok=True)
    subprocess.run(['ditto', '-c', '-k', '--keepParent', '--norsrc', str(bundle), str(archive)], check=True)
    print(f'Plugin: {bundle}')
    print(f'Archive: {archive}')


if __name__ == '__main__':
    main()
