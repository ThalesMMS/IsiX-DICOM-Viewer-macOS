#!/usr/bin/env python3
"""Build the plugins the store package carries inside itself, and embed them in it.

    tools/build-isix-builtin-plugins.py --kit <SDK folder or IsiXPluginKit.framework> --output <folder>
        [--arch arm64|x86_64|universal] [--plugin IsiXBackup ...] [--sign IDENTITY]
    tools/build-isix-builtin-plugins.py --embed <IsiX DICOM Viewer.app> [--sign IDENTITY]

Plugins/BuiltIn/BuiltInPlugins.json lists them, one line each: a folder of
Plugins/BuiltIn and the Swift language mode of its sources. A folder holds the
plugin's Info.plist, its Swift sources under Sources/ (in folders of their own
or not), any Objective-C there (.m files and their headers, with at most one
*-Bridging-Header.h through which the Swift sees them), the files of its
<language>.lproj and Resources folders there, its licence and ORIGIN.md.
tools/build-isix-example-plugin.py builds each one into <Module>.isixplugin,
the module being the one Info.plist's NSPrincipalClass names: optimized, for
macOS 15, exporting no symbol (the application finds the entry class through
the Objective-C runtime), linking IsiXPluginKit and carrying no copy of it. The
Objective-C is compiled with ARC and hidden symbols, as the plugin template's
Xcode settings compile it. The strings of a <language>.lproj folder go to the
bundle's Contents/Resources/<language>.lproj, and any other file of a
Resources folder to Contents/Resources, as Xcode copies them.

--kit takes an SDK folder made by tools/export-isix-plugin-kit.py, or an
IsiXPluginKit.framework. A framework that Xcode embedded in an application has
no .swiftinterface (it leaves Modules out): the plugins then compile against
the interface of this checkout's IsiXPluginKit sources, the ones that framework
was built from, and link the framework's own binary, so that a symbol the
binary lacks fails the build. --arch defaults to the architectures of the kit's
binary: universal when it has both.

A plugin whose build needs a separate engine, Metal or a Swift package
names its repository, the revision the package carries and the script that
builds it. The tool checks out that revision, including pinned submodules,
under build/builtin-plugins/<folder>. For TotalSegmentator it verifies the
local adapters against ORIGIN.md and applies them to a disposable copy.
For AnySeg it stages the package and build script with private MLX class
names so both plugins can be active in one application.
It then runs the repository's script in the resulting source tree:

    <script> --sdk <SDK folder> --arch arm64|x86_64|universal --output <folder>
             --build-dir <folder> --sign IDENTITY [--dsyms FOLDER]

which leaves one signed .isixplugin in --output, exporting no symbol, linking
IsiXPluginKit without carrying it, and refuses an architecture it cannot make.
The tool gives the bundle the toolchain's platform keys, as the others get
them, signs it again with IDENTITY and checks it.

--embed builds them against the IsiXPluginKit inside the application, for the
architectures of its binary, into the application's Contents/PlugIns, replacing
the bundles of the same name; signs each with IDENTITY; signs the application
again with IDENTITY, keeping its identifier, entitlements, flags and hardened
runtime, so that its seal covers them; and checks the whole with
codesign --verify --deep --strict. IDENTITY defaults to the one the application
is signed with: ad hoc, or the certificate of its signature, which must then be
in the keychain. script/build_appstore.sh calls this on the store package only;
the GitHub package and the development build carry none of these plugins.
"""
from pathlib import Path
import argparse
import hashlib
import importlib.util
import json
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
BUILT_IN = ROOT / 'Plugins' / 'BuiltIn'
MANIFEST = BUILT_IN / 'BuiltInPlugins.json'
# Where a fetched plugin's checkout and build stay between builds, one folder each.
WORK = ROOT / 'build' / 'builtin-plugins'
KIT = 'IsiXPluginKit'
# What a plugin's Sources folder may hold besides Swift: Objective-C (.m and its
# .h), which the Swift sees through the one header named *-Bridging-Header.h,
# and the files of these folders, which are resources. Code in another language
# is refused.
OBJC_SOURCE = '.m'
OBJC_HEADER = '.h'
BRIDGING_HEADER = '-Bridging-Header.h'
LOCALIZED = '.lproj'
RESOURCES = 'Resources'
IGNORED = ('.DS_Store',)


def load_tool(name, file):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).resolve().parent / file)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


builder = load_tool('builder', 'build-isix-example-plugin.py')
exporter = load_tool('exporter', 'export-isix-plugin-kit.py')


FETCHED_KEYS = {'folder', 'repository', 'revision', 'script'}


def is_fetched(entry):
    """Whether the entry is built by its repository's own script rather than copied into its folder."""
    return 'repository' in entry


def manifest(path=MANIFEST):
    """The entries of the list, checked: a copied plugin's folder and Swift language mode, or a fetched plugin's
    folder, repository, revision and build script."""
    entries = json.loads(Path(path).read_text())['plugins']
    folders = [entry.get('folder') for entry in entries]
    if len(set(folders)) != len(folders):
        raise SystemExit(f'{path}: a folder is listed twice')
    for entry in entries:
        if is_fetched(entry):
            script = Path(str(entry.get('script', '')))
            if (set(entry) != FETCHED_KEYS or not re.fullmatch(r'[0-9a-f]{40}', str(entry['revision']))
                    or script.is_absolute() or '..' in script.parts or not script.parts):
                raise SystemExit(f'{path}: {entry} is not {{"folder": ..., "repository": ..., '
                                 f'"revision": <40 hexadecimal digits>, "script": <path in the repository>}}')
            if not (BUILT_IN / entry['folder'] / 'ORIGIN.md').is_file():
                raise SystemExit(f'{path}: Plugins/BuiltIn/{entry["folder"]} has no ORIGIN.md')
            continue
        if set(entry) != {'folder', 'swiftVersion'} or entry['swiftVersion'] not in ('5', '6'):
            raise SystemExit(f'{path}: {entry} is not {{"folder": ..., "swiftVersion": "5" or "6"}}')
        if not (BUILT_IN / entry['folder'] / 'Info.plist').is_file():
            raise SystemExit(f'{path}: Plugins/BuiltIn/{entry["folder"]} has no Info.plist')
    return entries


def fetch(entry, work):
    """<work>/checkout: the entry's repository at its revision, with the submodules it pins at theirs, and nothing
    else (what an earlier build left there is cleaned)."""
    checkout = Path(work) / 'checkout'
    revision = entry['revision']

    def git(*arguments, cwd=checkout):
        return subprocess.run(['git', *arguments], cwd=cwd, check=True, capture_output=True, text=True).stdout

    if not (checkout / '.git').exists():
        if checkout.exists():
            shutil.rmtree(checkout)
        checkout.parent.mkdir(parents=True, exist_ok=True)
        git('clone', '--quiet', '--no-checkout', entry['repository'], str(checkout), cwd=checkout.parent)
    if git('remote', 'get-url', 'origin').strip() != entry['repository']:
        git('remote', 'set-url', 'origin', entry['repository'])
    if subprocess.run(['git', 'cat-file', '-e', f'{revision}^{{commit}}'], cwd=checkout, capture_output=True).returncode:
        git('fetch', '--quiet', 'origin')
    git('checkout', '--quiet', '--force', '--detach', revision)
    git('clean', '-ffdxq')
    git('submodule', 'sync', '--quiet', '--recursive')
    git('submodule', 'update', '--init', '--recursive', '--force', '--quiet')
    git('submodule', 'foreach', '--quiet', '--recursive', 'git clean -ffdxq')
    if git('rev-parse', 'HEAD').strip() != revision:
        raise SystemExit(f'{entry["repository"]}: the checkout is not at {revision}')
    changed = git('status', '--porcelain', '--ignore-submodules=none').strip()
    if changed:
        raise SystemExit(f'{checkout}: not the revision as it is: {changed.splitlines()[:3]}')
    return checkout


def isolate_anyseg(checkout, scratch):
    """Give the statically linked engine its own Swift and Objective-C class names."""
    staged = Path(scratch) / 'sources'
    shutil.copytree(checkout, staged, ignore=shutil.ignore_patterns('.git', '.build', 'build', '.swiftpm'))
    manifest = staged / 'Package.swift'
    script = staged / 'script/build.py'
    # SwiftPM rewrites module references in the engine. The C target has two
    # Objective-C classes of its own, including the generated resource finder.
    for path, original, replacement in [
        (manifest, '.product(name: "MLX", package: "mlx-swift")',
         '.product(name: "MLX", package: "mlx-swift", moduleAliases: ["MLX": "IsiXAnySegMLX"])'),
        (script, "'AnySegEngine', 'MLX', 'Cmlx'", "'AnySegEngine', 'IsiXAnySegMLX', 'Cmlx'"),
        (script, "'EXCLUDED_SOURCE_FILE_NAMES=*_nax.cpp',",
         "'EXCLUDED_SOURCE_FILE_NAMES=*_nax.cpp',\n"
         "                 'OTHER_CFLAGS=$(inherited) -DCmlx=IsiXAnySegCmlx "
         "-Dmlx_swift_Cmlx_SWIFTPM_MODULE_BUNDLER_FINDER=IsiXAnySegBundleFinder',"),
    ]:
        text = path.read_text(encoding='utf-8')
        if text.count(original) != 1:
            raise SystemExit(f'{path}: review MLX class isolation for the new build configuration')
        path.write_text(text.replace(original, replacement), encoding='utf-8')
    return staged


def build_sources(entry, checkout, scratch):
    """Adapt the local mask workflow in a disposable tree, leaving the pinned engine intact."""
    if entry['folder'] == 'AnySeg':
        return isolate_anyseg(checkout, scratch)
    if entry['folder'] != 'TotalSegmentator':
        return checkout
    folder = BUILT_IN / entry['folder']
    origin = (folder / 'ORIGIN.md').read_text(encoding='utf-8')
    listed = {path: digest for digest, path in re.findall(r'^([0-9a-f]{64})  (Plugin/\S+)$', origin, re.M)}
    adapters = folder / 'Plugin'
    present = {}
    for path in adapters.rglob('*'):
        if path.is_symlink():
            raise SystemExit(f'{path}: local plugin sources must not contain symbolic links')
        if path.is_file():
            name = path.relative_to(folder).as_posix()
            present[name] = hashlib.sha256(path.read_bytes()).hexdigest()
    if not listed or present != listed or f'| Revision | `{entry["revision"]}` ' not in origin:
        raise SystemExit(f'{folder}: local plugin sources or revision do not match ORIGIN.md')
    staged = Path(scratch) / 'sources'
    shutil.copytree(checkout, staged, ignore=shutil.ignore_patterns('.git', '.build', 'build'))
    shutil.copytree(adapters, staged / 'Plugin', dirs_exist_ok=True)
    return staged


def build_fetched(entry, sdk, output, arch, identity, dsyms, platform):
    """Checks out a fetched plugin and builds it with its own script into `output`; returns the bundle."""
    work = WORK / entry['folder']
    checkout = fetch(entry, work)
    with tempfile.TemporaryDirectory(prefix='isix-builtin-fetched-') as scratch:
        checkout = build_sources(entry, checkout, scratch)
        made = Path(scratch) / 'products'
        command = [sys.executable, str(checkout / entry['script']), '--sdk', str(Path(sdk).resolve()), '--arch', arch,
                   '--output', str(made), '--build-dir', str(work / 'build'), '--sign', identity,
                   *(['--dsyms', str(Path(dsyms).resolve())] if dsyms else [])]
        if subprocess.run(command, cwd=checkout).returncode:
            raise SystemExit(f'{entry["folder"]}: {entry["script"]} of {entry["repository"]} at {entry["revision"]} failed')
        made_bundles = sorted(made.glob('*.isixplugin'))
        if len(made_bundles) != 1:
            raise SystemExit(f'{entry["folder"]}: {entry["script"]} left {len(made_bundles)} bundles, not one')
        made_bundle = made_bundles[0]
        info_path = made_bundle / 'Contents' / 'Info.plist'
        info = plistlib.loads(info_path.read_bytes())
        for key in ('CFBundleIdentifier', 'CFBundleName', 'CFBundleShortVersionString', 'CFBundleExecutable'):
            if not str(info.get(key, '')).strip():
                raise SystemExit(f'{made_bundle.name}: no {key} in its Info.plist')
        if info.get('IsiXPluginAPIVersion') != 1:
            raise SystemExit(f'{made_bundle.name}: IsiXPluginAPIVersion must be 1')
        info.update(platform)
        info_path.write_bytes(plistlib.dumps(info))
        subprocess.run(['codesign', '--force', '--sign', identity, str(made_bundle)], check=True, capture_output=True)
        bundle = Path(output) / made_bundle.name
        if bundle.exists():
            shutil.rmtree(bundle)
        shutil.move(str(made_bundle), str(bundle))
    return bundle


def plugin(entry):
    """What the build takes from a plugin's folder: its module, Info.plist, sources and resources."""
    folder = BUILT_IN / entry['folder']
    info = plistlib.loads((folder / 'Info.plist').read_bytes())
    module, _, entry_class = str(info.get('NSPrincipalClass', '')).partition('.')
    if not re.fullmatch(r'[A-Za-z_]\w*', module) or not re.fullmatch(r'[A-Za-z_]\w*', entry_class):
        raise SystemExit(f'{folder}/Info.plist: NSPrincipalClass must be Module.Class')
    for key in ('CFBundleIdentifier', 'CFBundleName', 'CFBundleShortVersionString'):
        if not str(info.get(key, '')).strip():
            raise SystemExit(f'{folder}/Info.plist: no {key}; the store package keeps each plugin\'s switch by its identifier')
    if info.get('IsiXPluginAPIVersion') != 1:
        raise SystemExit(f'{folder}/Info.plist: IsiXPluginAPIVersion must be 1')
    sources, objc, bridging, resources, seen = [], [], [], [], {}
    for path in sorted((folder / 'Sources').rglob('*')):
        if not path.is_file() or path.name in IGNORED or path.name.startswith('._'):
            continue
        relative = path.relative_to(folder / 'Sources')
        if path.suffix == '.swift':
            sources.append(path)
            continue
        if path.suffix == OBJC_SOURCE:
            objc.append(path)
            continue
        if path.suffix == OBJC_HEADER:
            if path.name.endswith(BRIDGING_HEADER):
                bridging.append(path)
            continue
        localized = next((part for part in relative.parts[:-1] if part.endswith(LOCALIZED)), None)
        if localized:
            destination = f'{localized}/{path.name}'
        elif RESOURCES in relative.parts[:-1]:
            destination = path.name
        else:
            raise SystemExit(f'{path}: neither a Swift source nor a file of a {RESOURCES} or <language>{LOCALIZED} folder')
        if destination in seen:
            raise SystemExit(f'{path} and {seen[destination]} would both be Contents/Resources/{destination}')
        seen[destination] = path
        resources.append((path, destination))
    if not sources:
        raise SystemExit(f'{folder}: no Swift source under Sources')
    if len(bridging) > 1:
        raise SystemExit(f'{folder}: more than one *{BRIDGING_HEADER}: {", ".join(map(str, bridging))}')
    return {'folder': folder, 'module': module, 'info': info, 'sources': sources, 'objc': objc,
            'bridgingHeader': bridging[0] if bridging else None, 'resources': resources,
            'swiftVersion': entry['swiftVersion']}


def toolchain_info():
    """The keys Xcode adds to the Info.plist of a bundle it builds: the platform, the SDK and the
    toolchain that built it, which the store's checks of a package read."""
    def run(*command):
        return subprocess.run(command, capture_output=True, text=True, check=True).stdout.strip()
    sdk_version = run('xcrun', '--sdk', 'macosx', '--show-sdk-version')
    sdk_build = run('xcrun', '--sdk', 'macosx', '--show-sdk-build-version')
    xcode = run('xcodebuild', '-version').splitlines()
    numbers = (re.findall(r'\d+', xcode[0]) + ['0', '0'])[:3]
    return {'CFBundleSupportedPlatforms': ['MacOSX'], 'DTCompiler': 'com.apple.compilers.llvm.clang.1_0',
            'DTPlatformName': 'macosx', 'DTPlatformVersion': sdk_version,
            'DTPlatformBuild': sdk_build, 'DTSDKName': f'macosx{sdk_version}', 'DTSDKBuild': sdk_build,
            'DTXcode': f'{int(numbers[0]):02d}{numbers[1]}{numbers[2]}', 'DTXcodeBuild': xcode[-1].split()[-1],
            'BuildMachineOSBuild': run('sw_vers', '-buildVersion')}


def kit_folder(kit, scratch):
    """(folder to compile and link against, architectures of the kit's binary) for `kit`, an SDK
    folder or an IsiXPluginKit.framework; what plugins must not see is never in that folder."""
    kit = Path(kit)
    framework = kit / f'{KIT}.framework' if (kit / f'{KIT}.framework').is_dir() else kit
    if framework.name != f'{KIT}.framework' or not framework.is_dir():
        raise SystemExit(f'{kit}: neither an SDK folder nor an {KIT}.framework')
    binary = (framework / 'Versions' / 'A' / KIT).resolve()
    archs = exporter.architectures(binary)
    folder = Path(scratch) / 'kit'
    if exporter.missing_interface(framework) is None:
        exporter.export(framework, folder, exporter.configuration_of(framework))
    else:
        # The embedded copy: the interface of the sources it was built from, and its own binary.
        built = exporter.compile_framework(folder, archs, include_host_interface=False)
        shutil.copy2(binary, built / 'Versions' / 'A' / KIT)
    missing = [arch for arch in archs
               if not (folder / f'{KIT}.framework/Modules/{KIT}.swiftmodule/{arch}-apple-macos.swiftinterface').is_file()]
    if missing:
        raise SystemExit(f'{kit}: no interface for {", ".join(missing)}')
    return folder, archs


def build(kit, output, arch=None, names=None, identity='-', dsyms=None):
    """Builds the listed plugins (those of `names` only, when given) into `output`; returns the bundles.
    With `dsyms`, a folder, each plugin's debug symbols go there as <bundle>.dSYM. A fetched plugin is checked
    out and built by its own script (build_fetched)."""
    entries = manifest()
    if names:
        unknown = sorted(set(names) - {entry['folder'] for entry in entries})
        if unknown:
            raise SystemExit(f'not in {MANIFEST.name}: {", ".join(unknown)}')
        entries = [entry for entry in entries if entry['folder'] in names]
    output = Path(output)
    output.mkdir(parents=True, exist_ok=True)
    bundles = []
    with tempfile.TemporaryDirectory(prefix='isix-builtin-') as scratch:
        sdk, archs = kit_folder(kit, scratch)
        if arch is None:
            arch = 'universal' if {'arm64', 'x86_64'} <= set(archs) else archs[0]
        wanted = ['arm64', 'x86_64'] if arch == 'universal' else [arch]
        if not set(wanted) <= set(archs):
            raise SystemExit(f'{kit}: the kit has {" ".join(archs)}, not {" ".join(wanted)}')
        exports = Path(scratch) / 'exports.exp'
        exports.write_text('# No symbol is exported: the application finds the entry class by name.\n')
        platform = toolchain_info()
        for entry in entries:
            if is_fetched(entry):
                bundle = build_fetched(entry, sdk, output, arch, identity, dsyms, platform)
                subprocess.run(['codesign', '--verify', '--strict', '--deep', str(bundle)], check=True)
                bundles.append(bundle)
                continue
            settings = plugin(entry)
            bundle = builder.build(sdk, output, arch, name=settings['module'], module=settings['module'],
                                   plugin=settings['folder'], sources=settings['sources'], info_changes=platform,
                                   swift_version=settings['swiftVersion'], optimize=True,
                                   objc_sources=settings['objc'], bridging_header=settings['bridgingHeader'],
                                   resources=settings['resources'], identity=identity, dsyms=dsyms,
                                   extra=['-Xlinker', '-exported_symbols_list', '-Xlinker', str(exports),
                                          '-Xlinker', '-dead_strip'])
            subprocess.run(['codesign', '--verify', '--strict', str(bundle)], check=True)
            bundles.append(bundle)
    return bundles


def signing_identity(app):
    """'-' for an ad hoc signature, else the SHA-1 of the certificate that signed `app`."""
    shown = subprocess.run(['codesign', '-dvv', str(app)], capture_output=True, text=True)
    if shown.returncode:
        raise SystemExit(f'{app}: not signed ({shown.stderr.strip()})')
    if 'Signature=adhoc' in shown.stderr:
        return '-'
    with tempfile.TemporaryDirectory(prefix='isix-identity-') as scratch:
        prefix = Path(scratch) / 'certificate'
        subprocess.run(['codesign', '-d', f'--extract-certificates={prefix}', str(app)], capture_output=True, check=True)
        leaf = Path(f'{prefix}0')
        if not leaf.is_file():
            raise SystemExit(f'{app}: its signature has no certificate')
        return hashlib.sha1(leaf.read_bytes()).hexdigest().upper()


def embed(app, identity=None, dsyms=None, names=None):
    """Builds the plugins (those of `names` only, when given) into `app`'s Contents/PlugIns and signs them and
    the application with `identity` (by default the application's own); returns the bundles. With `dsyms`, the
    archive's dSYMs folder, each plugin's debug symbols go there beside the application's."""
    app = Path(app)
    kit = app / 'Contents' / 'Frameworks' / f'{KIT}.framework'
    if not kit.is_dir():
        raise SystemExit(f'{app}: no {KIT}.framework in Contents/Frameworks')
    identity = identity or signing_identity(app)
    bundles = build(kit, app / 'Contents' / 'PlugIns', names=names, identity=identity, dsyms=dsyms)
    # Inside out: the plugins were signed one by one; the application's seal now covers them.
    subprocess.run(['codesign', '--force', '--sign', identity, '--preserve-metadata=identifier,entitlements,flags,runtime',
                    str(app)], check=True)
    subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)
    return bundles


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument('--output', type=Path, help='with --kit: the folder that receives the bundles')
    mode.add_argument('--embed', type=Path, metavar='APP', help='the application to build them into and sign')
    parser.add_argument('--kit', type=Path, help='an SDK folder or an IsiXPluginKit.framework (with --output)')
    parser.add_argument('--arch', choices=('arm64', 'x86_64', 'universal'), help='with --output; by default the kit\'s')
    parser.add_argument('--plugin', action='append', help='a folder of the list; repeat for several (all by default)')
    parser.add_argument('--sign', metavar='IDENTITY',
                        help='the signing identity; with --output ad hoc by default, with --embed the application\'s')
    parser.add_argument('--dsyms', type=Path, metavar='FOLDER',
                        help='write each plugin\'s debug symbols there (the archive\'s dSYMs folder)')
    arguments = parser.parse_args()
    if arguments.embed:
        if arguments.kit or arguments.arch or arguments.plugin:
            parser.error('--embed builds every plugin of the list against the application\'s own kit')
        bundles = embed(arguments.embed, arguments.sign, arguments.dsyms)
    else:
        if not arguments.kit:
            parser.error('--output needs --kit')
        bundles = build(arguments.kit, arguments.output, arguments.arch, arguments.plugin, arguments.sign or '-',
                        arguments.dsyms)
    for bundle in bundles:
        print(bundle)


if __name__ == '__main__':
    main()
