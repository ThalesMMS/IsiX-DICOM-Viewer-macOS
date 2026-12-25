#!/usr/bin/env python3
"""The plugins the store package carries, built by tools/build-isix-builtin-plugins.py.

    tests/test-builtin-plugins-build.py [<SDK folder or IsiXPluginKit.framework>]

Needs an IsiXPluginKit: the one given, ISIX_PLUGIN_KIT, the framework Xcode
built in build/Build/Products/<configuration>, or the copy inside the
development application in build/Development, which is only read; of these the
last one built. Without one it exits with 2, skipped.

Transfer Syntax Finder is built against that kit (exported by the tool, or
given the interface of this checkout's kit sources when the kit is a copy an
application embeds) for this Mac's architecture, and checked as the store
package needs it: a .isixplugin named after its module, with the Info.plist of
its folder, the module as executable and the toolchain's platform keys; the
architecture asked for; the kit linked by its install name and not carried;
nothing but the kit and the system linked; no symbol exported; a valid
signature.

A plugin fetched from its repository and built by its own script, on a
repository made here: a plugin with an engine as submodule, the list pinning an
older revision than the branch's. The checkout is at that revision, with the
engine at the revision that one pins; what an earlier build left in it is
cleaned; the script gets the kit, the architecture, the identity and the work
folder; the bundle it leaves gets the toolchain's platform keys and a valid
signature; a line of the list without a revision of 40 digits, or whose folder
has no ORIGIN.md, is refused.

Then the step script/build_appstore.sh takes: a stand-in application, signed
ad hoc with the hardened runtime and entitlements of its own, gets the copied
plugins of the list in Contents/PlugIns by --embed (the fetched ones are built
by their repository's script, minutes of Xcode and the network: the fetched
plugin above stands for them); each is signed, the application is signed again
with the same identifier, entitlements and runtime, passes
codesign --verify --deep --strict, each Objective-C class of a plugin's .m files
is in its binary and not exported, and the application's executable loads each
plugin from there, and the fetched one, and finds its entry class.
"""
from pathlib import Path
import importlib.util
import json
import os
import plistlib
import platform
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
KIT = 'IsiXPluginKit'
failures = []

spec = importlib.util.spec_from_file_location('builtin_plugins', ROOT / 'tools/build-isix-builtin-plugins.py')
tool = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tool)

ALLOWED_LIBRARY = re.compile(r'^(@rpath/IsiXPluginKit\.framework/Versions/A/IsiXPluginKit'
                             r'|/usr/lib/(libSystem\.B|libobjc\.A|libz\.1|swift/libswift\w+)\.dylib'
                             r'|/System/Library/Frameworks/\w+\.framework/Versions/\w+/\w+)$')


def check(condition, message):
    if not condition:
        failures.append(message)
        print('FAIL:', message)


def text(*command):
    return subprocess.run(command, capture_output=True, text=True, check=True).stdout


def find_kit():
    given = sys.argv[1] if len(sys.argv) > 1 else os.environ.get('ISIX_PLUGIN_KIT')
    candidates = [Path(given)] if given else [
        ROOT / 'build/Build/Products/Release' / f'{KIT}.framework',
        ROOT / 'build/Build/Products/Debug' / f'{KIT}.framework',
        ROOT / 'build/Development/HorosDevelopment.app/Contents/Frameworks' / f'{KIT}.framework']
    found = []
    for candidate in candidates:
        framework = candidate / f'{KIT}.framework' if (candidate / f'{KIT}.framework').is_dir() else candidate
        if (framework / 'Versions/A' / KIT).is_file():
            found.append((candidate, framework))
    # The last one built: a configuration that was not built again since the kit gained a symbol does not have it, and
    # the plugins, which use the kit of the same sources, do not link against it.
    return max(found, key=lambda kit: (kit[1] / 'Versions/A' / KIT).stat().st_mtime, default=(None, None))


kit, framework = find_kit()
if kit is None:
    print('SKIP: no IsiXPluginKit; give an SDK folder or a framework, or set ISIX_PLUGIN_KIT')
    sys.exit(2)
native = platform.machine()
kit_archs = tool.exporter.architectures((framework / 'Versions/A' / KIT).resolve())
if native not in kit_archs:
    print(f'SKIP: the kit at {kit} has {" ".join(kit_archs)}, not {native}')
    sys.exit(2)
entries = [entry for entry in tool.manifest() if not tool.is_fetched(entry)]
finder = next(entry for entry in entries if entry['folder'] == 'TransferSyntaxFinder')


def git(folder, *arguments):
    return subprocess.run(['git', '-C', str(folder), *arguments], check=True, capture_output=True, text=True).stdout.strip()


def fetched_plugin(scratch, sdk):
    """A plugin repository with an engine submodule, two revisions each; built from the older one."""
    # Local submodules need the file protocol, which git refuses by default; for this process only.
    os.environ.update({'GIT_CONFIG_COUNT': '1', 'GIT_CONFIG_KEY_0': 'protocol.file.allow', 'GIT_CONFIG_VALUE_0': 'always'})
    identity = ['-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', '-c', 'commit.gpgsign=false']
    engine = scratch / 'origin-engine'
    engine.mkdir()
    git(engine, 'init', '--quiet', '-b', 'main')
    (engine / 'VERSION').write_text('engine 1\n')
    git(engine, 'add', '.')
    git(engine, *identity, 'commit', '--quiet', '-m', 'engine 1')
    origin = scratch / 'origin-plugin'
    (origin / 'Plugin').mkdir(parents=True)
    (origin / 'script').mkdir()
    git(origin, 'init', '--quiet', '-b', 'main')
    git(origin, 'submodule', '--quiet', 'add', str(engine), 'Vendor/Engine')
    (origin / 'Plugin/Info.plist').write_bytes(plistlib.dumps({
        'CFBundleExecutable': 'IsiXFetchedSample', 'CFBundleIdentifier': 'org.example.isix.fetched-sample',
        'CFBundleName': 'Fetched Sample', 'CFBundleShortVersionString': '1.0', 'CFBundlePackageType': 'BNDL',
        'IsiXPluginAPIVersion': 1, 'NSPrincipalClass': 'IsiXFetchedSample.FetchedSample'}))
    (origin / 'Plugin/Entry.swift').write_text(
        'import IsiXPluginKit\n'
        'public final class FetchedSample: IsiXPlugin {\n'
        '    public init() {}\n'
        '    public func activate(with context: IsiXPluginContext) throws {}\n'
        '    public func deactivate() {}\n'
        '}\n')
    # The script of the contract: it records what it was given and the engine it found in the Info.plist.
    (origin / 'script/build.py').write_text(
        'import argparse, plistlib, shutil, subprocess, sys\n'
        'from pathlib import Path\n'
        'root = Path(__file__).resolve().parents[1]\n'
        'parser = argparse.ArgumentParser()\n'
        'for name in ("--sdk", "--arch", "--output", "--build-dir", "--sign", "--dsyms"):\n'
        '    parser.add_argument(name)\n'
        'args = parser.parse_args()\n'
        'bundle = Path(args.output) / "FetchedSample.isixplugin"\n'
        '(bundle / "Contents/MacOS").mkdir(parents=True)\n'
        'info = plistlib.loads((root / "Plugin/Info.plist").read_bytes())\n'
        'info["SampleEngine"] = (root / "Vendor/Engine/VERSION").read_text().strip()\n'
        'info["SampleArguments"] = [args.arch, args.sign, str(Path(args.build_dir).name), str(Path(args.sdk).is_dir())]\n'
        'info["SampleSource"] = (root / "Plugin/Entry.swift").read_text().count("deactivate")\n'
        '(bundle / "Contents/Info.plist").write_bytes(plistlib.dumps(info))\n'
        'Path(args.build_dir).mkdir(parents=True, exist_ok=True)\n'
        'subprocess.run(["xcrun", "swiftc", "-module-name", "IsiXFetchedSample", "-parse-as-library",\n'
        '                "-target", f"{args.arch}-apple-macos15.0", "-F", args.sdk, "-framework", "IsiXPluginKit",\n'
        '                "-Xlinker", "-bundle", "-o", str(bundle / "Contents/MacOS/IsiXFetchedSample"),\n'
        '                str(root / "Plugin/Entry.swift")], check=True)\n'
        'subprocess.run(["codesign", "--force", "--sign", args.sign, str(bundle)], check=True)\n')
    git(origin, 'add', '.')
    git(origin, *identity, 'commit', '--quiet', '-m', 'one')
    pinned = git(origin, 'rev-parse', 'HEAD')
    # The branch moves on: a newer engine and a plugin that no longer builds; the list keeps the older revision.
    (engine / 'VERSION').write_text('engine 2\n')
    git(engine, *identity, 'commit', '--quiet', '-am', 'engine 2')
    git(origin / 'Vendor/Engine', 'pull', '--quiet', 'origin', 'main')
    (origin / 'Plugin/Entry.swift').write_text('this is not Swift\n')
    git(origin, 'add', '.')
    git(origin, *identity, 'commit', '--quiet', '-m', 'two')

    folder = scratch / 'BuiltIn' / 'FetchedSample'
    folder.mkdir(parents=True)
    (folder / 'ORIGIN.md').write_text('# Origin\n')
    entry = {'folder': 'FetchedSample', 'repository': str(origin), 'revision': pinned, 'script': 'script/build.py'}
    saved = tool.BUILT_IN, tool.WORK
    tool.BUILT_IN, tool.WORK = scratch / 'BuiltIn', scratch / 'work'
    try:
        listed = scratch / 'BuiltIn' / 'BuiltInPlugins.json'
        listed.write_text(json.dumps({'plugins': [entry]}))
        check(tool.manifest(listed) == [entry], 'a fetched plugin\'s line is not accepted')
        for wrong in ({**entry, 'revision': 'main'}, {**entry, 'folder': 'Elsewhere'}, {**entry, 'script': '../build.py'}):
            listed.write_text(json.dumps({'plugins': [wrong]}))
            try:
                tool.manifest(listed)
                check(False, f'a fetched plugin\'s line is accepted as {wrong}')
            except SystemExit:
                pass
        platform_keys = tool.toolchain_info()
        built = tool.build_fetched(entry, sdk, scratch / 'fetched', native, '-', None, platform_keys)
        # A file left in the checkout by an earlier build is gone the next time.
        stray = tool.WORK / 'FetchedSample' / 'checkout' / 'Plugin' / 'stray.swift'
        stray.write_text('left by an earlier build\n')
        built = tool.build_fetched(entry, sdk, scratch / 'fetched', native, '-', None, platform_keys)
        check(not stray.exists(), 'what an earlier build left in the checkout is still there')
    finally:
        tool.BUILT_IN, tool.WORK = saved
    info = plistlib.loads((built / 'Contents/Info.plist').read_bytes())
    check(info.get('SampleEngine') == 'engine 1' and info.get('SampleSource') == 1,
          f'the fetched plugin was not built from the pinned revision and its engine: {info.get("SampleEngine")!r}')
    check(info.get('SampleArguments') == [native, '-', 'build', 'True'],
          f'the script did not get the architecture, identity, work folder and kit: {info.get("SampleArguments")}')
    check(all(info.get(key) == value for key, value in platform_keys.items()),
          'the fetched plugin did not get the toolchain\'s platform keys')
    check(subprocess.run(['codesign', '--verify', '--strict', str(built)], capture_output=True).returncode == 0,
          'the fetched plugin\'s signature is not valid after its platform keys')
    return built
settings = tool.plugin(finder)

with tempfile.TemporaryDirectory(prefix='isix-builtin-test-') as scratch:
    scratch = Path(scratch)

    # Transfer Syntax Finder against the kit, for this Mac.
    bundle, = tool.build(kit, scratch / 'built', native, ['TransferSyntaxFinder'])
    module = settings['module']
    check(bundle.name == f'{module}.isixplugin', f'the bundle is {bundle.name}, not named after its module')
    info = plistlib.loads((bundle / 'Contents/Info.plist').read_bytes())
    for key, value in settings['info'].items():
        check(info.get(key) == value, f'Info.plist {key}: {info.get(key)!r}, the folder gives {value!r}')
    check(info.get('CFBundleExecutable') == module and info.get('NSPrincipalClass', '').startswith(module + '.'),
          'the executable or the entry class is not the module\'s')
    check(info.get('CFBundleSupportedPlatforms') == ['MacOSX'] and str(info.get('DTSDKName', '')).startswith('macosx'),
          'the toolchain\'s platform keys are missing')
    binary = bundle / 'Contents/MacOS' / module
    check(text('lipo', '-archs', str(binary)).split() == [native], f'{binary.name} is not {native} only')
    libraries = [line.split(' (')[0].strip() for line in text('otool', '-L', str(binary)).splitlines()[1:]]
    check(f'@rpath/{KIT}.framework/Versions/A/{KIT}' in libraries, 'the kit is not linked by its install name')
    check(all(ALLOWED_LIBRARY.match(library) for library in libraries),
          f'links something else than the kit and the system: {[l for l in libraries if not ALLOWED_LIBRARY.match(l)]}')
    check(not list(bundle.rglob(f'{KIT}*')), 'the bundle carries a copy of the kit')
    check(not text('nm', '-gU', str(binary)).strip(), 'the plugin exports symbols')
    check(subprocess.run(['codesign', '--verify', '--strict', str(bundle)], capture_output=True).returncode == 0,
          'the bundle\'s signature is not valid')

    # With a dSYMs folder, as the archive gives: the debug symbols go there,
    # matching the binary, and nothing of them stays inside the bundle.
    dsyms = scratch / 'dSYMs'
    dsyms.mkdir()
    symbolled, = tool.build(kit, scratch / 'symbolled', native, ['TransferSyntaxFinder'], dsyms=dsyms)
    dsym = dsyms / f'{symbolled.name}.dSYM'

    def uuids(path):
        return sorted(re.findall(r'UUID: ([0-9A-F-]+)', text('xcrun', 'dwarfdump', '--uuid', str(path))))
    check(dsym.is_dir() and uuids(dsym) and uuids(dsym) == uuids(symbolled / 'Contents/MacOS' / module),
          f'no dSYM matching the binary in the dSYMs folder: {sorted(p.name for p in dsyms.iterdir())}')
    check(not list(symbolled.rglob('*.dSYM')), 'a dSYM was left inside the bundle')
    check(subprocess.run(['codesign', '--verify', '--strict', str(symbolled)], capture_output=True).returncode == 0,
          'the bundle built with debug symbols is not validly signed')

    # A plugin fetched and built by its own script, against the kit as the tool exports it.
    (scratch / 'exported-kit').mkdir()
    sdk, _ = tool.kit_folder(kit, scratch / 'exported-kit')
    fetched = fetched_plugin(scratch, sdk)

    # The stand-in application: a host that loads plugins, beside the kit as Xcode embeds it.
    app = scratch / 'Stand-in.app'
    (app / 'Contents/MacOS').mkdir(parents=True)
    (app / 'Contents/Frameworks').mkdir()
    embedded = app / 'Contents/Frameworks' / f'{KIT}.framework'
    shutil.copytree(framework, embedded, symlinks=True)
    for name in ('Modules', 'Headers', '_CodeSignature'):
        for path in (embedded / name, embedded / 'Versions/A' / name):
            if path.is_symlink() or path.is_file():
                path.unlink()
            elif path.is_dir():
                shutil.rmtree(path)
    host = scratch / 'Host.swift'
    host.write_text('import Foundation\n'
                    'var failed = false\n'
                    'for path in CommandLine.arguments.dropFirst() {\n'
                    '    guard let bundle = Bundle(path: path), bundle.load(), let entry = bundle.principalClass else {\n'
                    '        print("NOT LOADED \\(path)"); failed = true; continue\n'
                    '    }\n'
                    '    print(NSStringFromClass(entry))\n'
                    '}\n'
                    'exit(failed ? 1 : 0)\n')
    subprocess.run(['xcrun', 'swiftc', '-O', '-target', f'{native}-apple-macos15.0',
                    '-Xlinker', '-rpath', '-Xlinker', '@executable_path/../Frameworks',
                    '-o', str(app / 'Contents/MacOS/Host'), str(host)], check=True, capture_output=True)
    (app / 'Contents/Info.plist').write_bytes(plistlib.dumps({
        'CFBundleExecutable': 'Host', 'CFBundleIdentifier': 'org.example.isix.stand-in', 'CFBundlePackageType': 'APPL'}))
    entitlements = scratch / 'entitlements.plist'
    granted = {'com.apple.security.cs.disable-library-validation': True, 'com.apple.security.network.client': True}
    entitlements.write_bytes(plistlib.dumps(granted))
    subprocess.run(['codesign', '--force', '--sign', '-', str(embedded)], check=True, capture_output=True)
    subprocess.run(['codesign', '--force', '--sign', '-', '--options', 'runtime', '--entitlements', str(entitlements),
                    str(app)], check=True, capture_output=True)

    def signed(path):
        shown = subprocess.run(['codesign', '-dvv', str(path)], capture_output=True, text=True).stderr
        values = subprocess.run(['codesign', '-d', '--entitlements', ':-', str(path)], capture_output=True).stdout
        start = values.find(b'<?xml')
        return {'identifier': re.search(r'^Identifier=(.+)$', shown, re.M).group(1),
                'adhoc': 'Signature=adhoc' in shown,
                'runtime': bool(re.search(r'flags=0x\w+\([^)]*runtime', shown)),
                'entitlements': plistlib.loads(values[start:]) if start >= 0 else {}}

    before = signed(app)
    bundles = tool.embed(app, names=[entry['folder'] for entry in entries])
    names = sorted(path.name for path in (app / 'Contents/PlugIns').glob('*.isixplugin'))
    check(names == sorted(f'{tool.plugin(entry)["module"]}.isixplugin' for entry in entries),
          f'Contents/PlugIns holds {names}, not every plugin of the list')
    check(all(signed(path)['adhoc'] for path in bundles), 'a plugin is not signed as the application is, ad hoc')
    after = signed(app)
    check(after == before and after['runtime'] and after['entitlements'] == granted,
          f'the application was signed again without its identifier, entitlements or runtime: {before} -> {after}')
    check(subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], capture_output=True).returncode == 0,
          'the application with its plugins does not pass codesign --verify --deep --strict')
    for entry in entries:
        built = tool.plugin(entry)
        binary = app / 'Contents/PlugIns' / f'{built["module"]}.isixplugin/Contents/MacOS' / built['module']
        defined = text('nm', '-arch', native, str(binary)) if binary.is_file() else ''
        for source in built['objc']:
            for name in re.findall(r'^@implementation\s+(\w+)', source.read_text(encoding='utf-8'), re.M):
                check(re.search(rf'^\w+ s _OBJC_CLASS_\$_{name}$', defined, re.M),
                      f'{binary.name} does not define the class {name} of {source.name}, or exports it')
    loaded = subprocess.run([str(app / 'Contents/MacOS/Host'), *map(str, sorted(bundles)), str(fetched)],
                            capture_output=True, text=True)
    expected = sorted(plistlib.loads((path / 'Contents/Info.plist').read_bytes())['NSPrincipalClass']
                      for path in [*bundles, fetched])
    check(loaded.returncode == 0 and sorted(loaded.stdout.split()) == expected,
          f'the application did not load the plugins and find their entry classes: {loaded.stdout}{loaded.stderr}')

if failures:
    sys.exit(1)
print(f'built-in plugins passed: Transfer Syntax Finder built for {native} against {kit}; a fetched plugin '
      f'built at its pinned revision by its own script; {len(entries)} copied plugins embedded, signed and loaded '
      f'by a stand-in application')
