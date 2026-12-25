#!/usr/bin/env python3
"""Write BUILD-INFO.txt and SHA256SUMS.txt for a bundle script/build_release.sh made.

    release-metadata.py ROOT CONFIGURATION_TEMP_DIR STAGING_DIR AUDIT_JSON SOURCE_PACKAGES

ROOT is the checkout, CONFIGURATION_TEMP_DIR the intermediates of the Release
build (where the dependencies were installed), STAGING_DIR the folder holding
the signed and audited IsiX DICOM Viewer.app, and AUDIT_JSON the report
tools/audit-release-bundle.py wrote for it. Both files are written into
STAGING_DIR, beside the application, so that the script moves the three
together.

BUILD-INFO.txt identifies the artifact: source commit and tree, configuration,
toolchain and SDK, the versions of the dependencies as installed by this build,
the libraries embedded in the bundle with the bottles they came from, how it is
signed, what the audit found and the SHA-256 of the executable and of each
embedded library. SHA256SUMS.txt lists every file of the bundle and BUILD-INFO
itself, so that `shasum -a 256 -c SHA256SUMS.txt`, run in the folder that
holds them, checks the whole artifact.

    release-metadata.py --update-feed TAG ROOT ARCHIVE [ARCHIVE]

writes stable.plist beside the archives, the final signed and notarized zips of
the release TAG: the arm64 package and, when there is one, the x86_64 package,
each holding one slice. Published as an asset of that release, it is what the
application's update check reads: the build number it compares and, for each
slice under Archives, the name, address, size and SHA-256 of the archive it may
download. The older top-level keys name the arm64 archive, the one the copies
installed before the two packages read. The archives are named for the people
who download them, IsiX-DICOM-Viewer-VERSION-Apple-Silicon-Macs.zip and
IsiX-DICOM-Viewer-VERSION-Intel-Macs.zip; the feed tells the slices apart by
the executable each holds, never by the name.

Add --release-assets DESTINATION --source-materials LICENSE_ZIP to prepare a
new publication folder with the application ZIPs, stable.plist,
Technical-Apple-Silicon.txt, Technical-Intel.txt, Licenses-and-source.zip and
Verification.txt. Build reports default to ROOT/build/Release/ARCH/BUILD-INFO.txt;
--arm64-info and --intel-info select the final reports after distribution signing.
Each report must be of the version, build and slice of its ZIP, and one that says
the application is not notarized, as the one of the local build does, is refused;
so is a ZIP whose application has no notarized and stapled Developer ID signature,
which no installed copy would accept as an update. --skip-notarization-check
leaves out that last check of the ZIPs, for tests and rehearsals only.
An application ZIP is refused when it holds AppleDouble, __MACOSX or .DS_Store
entries; script/release_archive.py writes the ZIPs without them and checks them.
--sdk-zip adds the plugin SDK script/build_release.sh wrote in build/Release,
IsiXPluginKit-SDK-VERSION.zip, VERSION being the tag without its leading v; it
is refused unless it holds the framework, SDK.json and LegacyPorting/PORTING.json
under that one folder, without AppleDouble or __MACOSX entries.
The input archives and reports are copied without changing their contents.

Public package URLs and verified public revisions identify remote dependencies.
Local Horos builds do not expose private checkout commits or paths. An optional
public source ref must match the source used by this build before it is recorded.
"""
import argparse
import datetime
import hashlib
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import struct
import tempfile
import urllib.parse
import xml.etree.ElementTree as ET
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import release_archive  # noqa: E402 - the sibling that writes and checks the application ZIPs

def run(*command, cwd=None):
    try:
        result = subprocess.run(command, capture_output=True, text=True, cwd=cwd)
    except OSError:
        return ''
    return result.stdout.strip() if result.returncode == 0 else ''


def sha256(path):
    digest = hashlib.sha256()
    with open(path, 'rb') as handle:
        for block in iter(lambda: handle.read(1 << 20), b''):
            digest.update(block)
    return digest.hexdigest()


def first_match(folder, names, pattern):
    """The first group of `pattern` in the first file called one of `names` under `folder`."""
    if not folder.is_dir():
        return ''
    for name in names:
        for path in sorted(folder.rglob(name)):
            found = re.search(pattern, path.read_text(errors='replace'), re.M)
            if found:
                return '.'.join(group for group in found.groups() if group)
    return ''


PUBLIC_PACKAGE_URL = 'https://github.com/ThalesMMS/DICOM-Swift.git'
LOCKFILE = 'Horos.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved'
INTERNAL_MODULES = 'Modules'


PACKAGE_NOTICE_PATHS = {
    'LICENSE': 'Splash/DICOM-Swift-LICENSE.txt',
    'ThirdPartyNotices.txt': 'Splash/ThirdParty/DICOMSwift/ThirdPartyNotices.txt',
    'DistributionProvenance.json': 'Splash/ThirdParty/DICOMSwift/DistributionProvenance.json',
    'ThirdPartyLicenses/pydicom/LICENSE': 'Splash/ThirdParty/DICOMSwift/pydicom/LICENSE',
    'ThirdPartyLicenses/DCMTK/COPYRIGHT': 'Splash/ThirdParty/DICOMSwift/DCMTK/COPYRIGHT',
    'ThirdPartyLicenses/GDCM/Copyright.txt': 'Splash/ThirdParty/DICOMSwift/GDCM/Copyright.txt',
    'ThirdPartyLicenses/GDCM/Source/DataDictionary/COPYRIGHT.dicom3tools': 'Splash/ThirdParty/DICOMSwift/GDCM/COPYRIGHT.dicom3tools',
    'ThirdPartyLicenses/libjxl/LICENSE': 'Splash/ThirdParty/DICOMSwift/libjxl/LICENSE',
    'ThirdPartyLicenses/libjxl/PATENTS': 'Splash/ThirdParty/DICOMSwift/libjxl/PATENTS',
    'ThirdPartyLicenses/libjxl/AUTHORS': 'Splash/ThirdParty/DICOMSwift/libjxl/AUTHORS',
    'ThirdPartyLicenses/brotli/LICENSE': 'Splash/ThirdParty/DICOMSwift/brotli/LICENSE',
    'ThirdPartyLicenses/brotli/SourceCopyright.txt': 'Splash/ThirdParty/DICOMSwift/brotli/SourceCopyright.txt',
    'ThirdPartyLicenses/JXLSwift/LICENSE': 'Splash/ThirdParty/DICOMSwift/JXLSwift/LICENSE',
    'ThirdPartyLicenses/DcmSwift/LICENSE': 'Splash/ThirdParty/DICOMSwift/DcmSwift/LICENSE',
}


def package_notices(checkout):
    notices = {}
    for source, bundled in PACKAGE_NOTICE_PATHS.items():
        path = checkout / source
        if not path.is_file() or not path.read_bytes().strip():
            raise ValueError('the resolved public package lacks a required license/provenance material')
        notices[bundled] = {'source': path, 'sha256': sha256(path)}
    return notices


def check_package_notices(records, app, stage=False):
    for record in records:
        for relative, notice in record.get('notices', {}).items():
            path = app / 'Contents/Resources' / relative
            if stage:
                if path.is_symlink():
                    raise ValueError('package notice destination must be a regular bundled file')
                path.parent.mkdir(parents=True, exist_ok=True)
                if path.exists(): path.chmod(0o644)
                path.write_bytes(notice['source'].read_bytes())
            if not path.is_file() or sha256(path) != notice['sha256']:
                raise ValueError('bundled package notice does not match the effective public package')


def project_objects(root):
    project = root / 'Horos.xcodeproj/project.pbxproj'
    if not project.is_file():
        raise ValueError('the versioned Xcode project is missing')
    result = subprocess.run(['plutil', '-convert', 'xml1', '-o', '-', str(project)],
                            capture_output=True)
    if result.returncode:
        raise ValueError('the Xcode project could not be read')
    return plistlib.loads(result.stdout)['objects']


def public_ref_revision(url, ref):
    # Ignore user/system URL rewrites and credential helpers for this public check.
    # Do not include git stderr: a configured remote can contain credentials.
    environment = dict(os.environ)
    for key in list(environment):
        if key.startswith('GIT_CONFIG') or key in ('GIT_DIR', 'GIT_WORK_TREE'):
            environment.pop(key)
    environment.update(GIT_CONFIG_NOSYSTEM='1', GIT_CONFIG_GLOBAL='/dev/null',
                       GIT_TERMINAL_PROMPT='0')
    with tempfile.TemporaryDirectory(prefix='horos-public-tag-') as neutral:
        result = subprocess.run(['git', '-c', 'credential.helper=', 'ls-remote', '--exit-code',
                                 url, ref, ref + '^{}'],
                                capture_output=True, text=True, env=environment, cwd=neutral, timeout=30)
    if result.returncode:
        raise ValueError('the approved public ref could not be verified over HTTPS')
    refs = dict(line.split()[::-1] for line in result.stdout.splitlines())
    revision = refs.get(ref + '^{}', refs.get(ref))
    if not revision or not re.fullmatch('[0-9a-f]{40}', revision):
        raise ValueError('the approved public ref has no valid revision')
    return revision


def verified_swift_packages(root, packages):
    """Compare approval with SwiftPM state and the actual clean Git checkouts.

    The lockfile alone is not evidence: local substitutions retain a remote pin.
    Every resolved dependency must have an unchanged remote source checkout.
    """
    # Release uses the canonical project workspace. Development overrides belong
    # in an ignored sibling workspace and cannot enter this build through it.
    workspace = root / 'Horos.xcodeproj/project.xcworkspace/contents.xcworkspacedata'
    if workspace.is_file():
        try:
            references = list(ET.fromstring(workspace.read_bytes()).iter('FileRef'))
        except ET.ParseError:
            raise ValueError('the canonical Xcode workspace is invalid')
        if any(ref.get('location') != 'self:' for ref in references):
            raise ValueError('release does not accept additional workspace references or local overrides')
    objects = project_objects(root)
    # The app's internal modules are one package versioned in this tree,
    # Modules/, with no package dependencies of its own. Any other local
    # reference would substitute a dependency, and is refused.
    local = [obj for obj in objects.values() if obj.get('isa') == 'XCLocalSwiftPackageReference']
    for reference in local:
        if reference.get('relativePath') != INTERNAL_MODULES:
            raise ValueError('release does not accept local Swift package references')
        manifest = root / INTERNAL_MODULES / 'Package.swift'
        if run('git', '-C', str(root), 'ls-files', '--', f'{INTERNAL_MODULES}/Package.swift') != f'{INTERNAL_MODULES}/Package.swift':
            raise ValueError('the internal modules package is not versioned in this tree')
        if re.search(r'^\s*dependencies:', manifest.read_text(), re.M):
            raise ValueError('the internal modules package must not depend on other packages')
    requirements = {obj['repositoryURL']: obj['requirement'] for obj in objects.values()
                    if obj.get('isa') == 'XCRemoteSwiftPackageReference'}
    if not requirements:
        return []
    if PUBLIC_PACKAGE_URL not in requirements:
        raise ValueError('the DICOMweb client must resolve from its approved public URL')
    for requirement in requirements.values():
        if requirement.get('kind') != 'exactVersion':
            raise ValueError('release requires an Exact Version for each direct Swift package')
    lock = root / LOCKFILE
    try:
        pins = json.loads(lock.read_text())['pins']
        dependencies = json.loads((packages / 'workspace-state.json').read_text())['object']['dependencies']
    except (OSError, KeyError, ValueError):
        raise ValueError('the approved lockfile or effective SwiftPM workspace state is missing or invalid')
    # The internal modules package resolves from this tree and has no pin;
    # any other file-system package is an override and stays in the comparison.
    internal = (root / INTERNAL_MODULES).resolve()
    if local:
        dependencies = [entry for entry in dependencies
                        if not (entry['packageRef'].get('kind') == 'fileSystem'
                                and entry['state'].get('name') == 'fileSystem'
                                and Path(entry['packageRef'].get('location', '')).resolve() == internal
                                and Path(entry['state'].get('path', '')).resolve() == internal)]
    if len({pin['identity'] for pin in pins}) != len(pins):
        raise ValueError('duplicate package identities in the approved lockfile')
    state_by_identity = {entry['packageRef']['identity']: entry for entry in dependencies}
    if len(state_by_identity) != len(dependencies) or set(state_by_identity) != {p['identity'] for p in pins}:
        raise ValueError('effective SwiftPM dependencies do not match the approved lockfile')
    if not set(requirements).issubset({pin['location'] for pin in pins}):
        raise ValueError('a direct Swift package is absent from the approved lockfile')
    products = {}
    for obj in objects.values():
        if obj.get('isa') == 'PBXNativeTarget' and obj.get('name') == 'Horos':
            for identifier in obj.get('packageProductDependencies', []):
                product = objects[identifier]
                if objects[product['package']].get('isa') == 'XCLocalSwiftPackageReference':
                    continue  # an internal module, part of this source tree
                url = objects[product['package']]['repositoryURL']
                products.setdefault(url, []).append(product['productName'])
    records = []
    for pin in pins:
        identity, url, approved = pin['identity'], pin['location'], pin['state']
        if not re.fullmatch('[a-zA-Z0-9._-]+', identity):
            raise ValueError('invalid package identity')
        version, revision = approved.get('version'), approved.get('revision')
        if (pin.get('kind') != 'remoteSourceControl' or not version
                or not re.fullmatch('[0-9a-f]{40}', revision or '')
                or not re.fullmatch(r'https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:\.git)?', url)):
            raise ValueError('release requires versioned packages from public GitHub HTTPS URLs')
        if url in requirements and requirements[url].get('version') != version:
            raise ValueError('project Exact Version differs from the approved lockfile')
        entry = state_by_identity[identity]
        package_ref, state = entry['packageRef'], entry['state']
        if (package_ref.get('kind') != 'remoteSourceControl' or package_ref.get('location') != url
                or state.get('name') != 'sourceControlCheckout' or state.get('checkoutState') != approved):
            raise ValueError('effective SwiftPM resolution differs from approval or uses a local override')
        subpath = entry.get('subpath', '')
        checkout = packages / 'checkouts' / subpath
        if not subpath or Path(subpath).name != subpath or checkout.is_symlink() or not (checkout / '.git').exists():
            raise ValueError('effective package checkout is missing or outside SourcePackages')
        if run('git', '-C', str(checkout), 'rev-parse', 'HEAD') != revision:
            raise ValueError('effective package checkout revision differs from approval')
        origin = run('git', '-C', str(checkout), 'remote', 'get-url', 'origin')
        if origin.removesuffix('.git') != url.removesuffix('.git'):
            # Xcode clones its working copy from a local bare SourcePackages
            # repository. Follow exactly that cache hop, then check its effective
            # public remote; arbitrary filesystem origins remain overrides.
            cache = Path(origin)
            repositories = packages / 'repositories'
            if (not cache.is_absolute() or not cache.is_dir() or repositories.is_symlink()
                    or not cache.resolve().is_relative_to(repositories.resolve())
                    or run('git', '-C', str(cache), 'rev-parse', '--is-bare-repository') != 'true'
                    or run('git', '-C', str(cache), 'remote', 'get-url', 'origin').removesuffix('.git')
                    != url.removesuffix('.git')):
                raise ValueError('effective package origin was rewritten or is not the approved public URL')
        status = subprocess.run(['git', '-C', str(checkout), 'status', '--porcelain', '--untracked-files=all'],
                                capture_output=True, text=True)
        if status.returncode or status.stdout.strip():
            raise ValueError('effective package source checkout contains local changes')
        if public_ref_revision(url, 'refs/tags/' + version) != revision:
            raise ValueError('effective package revision does not match its public tag')
        if url in requirements and not products.get(url):
            raise ValueError('the Horos target does not link the approved package product')
        records.append({'identity': identity, 'url': url, 'version': version, 'revision': revision,
                        'products': sorted(products.get(url, [])), 'lockfileSHA256': sha256(lock),
                        'notices': package_notices(checkout) if url == PUBLIC_PACKAGE_URL else {}})
    return records


PUBLIC_HOROS_URL = 'https://github.com/ThalesMMS/horos.git'


def public_horos_source(root, ref):
    if not re.fullmatch(r'refs/(?:heads|tags)/[A-Za-z0-9._/-]+', ref):
        raise ValueError('public Horos source must name a full branch or tag ref')
    revision = public_ref_revision(PUBLIC_HOROS_URL, ref)
    # Internal records do not enter the app. Everything else, including the
    # native source pins and build recipes, must match the selected public revision.
    result = subprocess.run(['git', '-C', str(root), 'diff', '--quiet', revision, '--', '.',
                             ':!docs', ':!local-validation', ':!.codegraph', ':!AGENTS.md', ':!.github'],
                            capture_output=True)
    if result.returncode:
        raise ValueError('the build sources do not match the selected public Horos revision')
    return revision


def write_metadata(root, temp_dir, staging, audit_path, packages, public_source_ref=None):
    app = staging / 'IsiX DICOM Viewer.app'
    package_records = verified_swift_packages(root, packages)
    check_package_notices(package_records, app)

    def git(*arguments, cwd=root):
        return run('git', '-C', str(cwd), *arguments)

    lines = []
    add = lines.append
    info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    now = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0)

    add('Horos local release build')
    add('Built: %s' % now.isoformat().replace('+00:00', 'Z'))
    add('')
    add('Source')
    commit = git('rev-parse', 'HEAD')
    add('  public repository: %s' % PUBLIC_HOROS_URL)
    if public_source_ref:
        add('  public ref: %s' % public_source_ref)
        add('  verified public revision: %s' % public_horos_source(root, public_source_ref))
    else:
        add('  local development source; no public revision is asserted')
    add('')
    add('Artifact')
    add('  bundle: IsiX DICOM Viewer.app, %s %s (build %s)' % (info.get('CFBundleIdentifier', '?'),
                                                   info.get('CFBundleShortVersionString', '?'),
                                                   info.get('CFBundleVersion', '?')))
    add('  configuration: Release')
    architectures = run('lipo', '-archs', str(app / 'Contents/MacOS' / info.get('CFBundleExecutable', 'IsiX DICOM Viewer')))
    add('  architectures: %s' % (architectures or '?'))
    add('  minimum macOS: %s' % info.get('LSMinimumSystemVersion', '?'))
    add('')
    add('Toolchain')
    xcode = run('xcodebuild', '-version').replace('\n', ', ')
    add('  Xcode: %s' % (xcode or '?'))
    add('  SDK: macosx %s (%s)' % (run('xcrun', '--sdk', 'macosx', '--show-sdk-version') or '?',
                                   run('xcrun', '--sdk', 'macosx', '--show-sdk-build-version') or '?'))
    add('  clang: %s' % (run('xcrun', 'clang', '--version').split('\n')[0] or '?'))
    add('  swift: %s' % (run('xcrun', 'swift', '-version').split('\n')[0] or '?'))
    add('  cmake: %s' % (re.sub(r'^cmake version ', '', run('cmake', '--version').split('\n')[0]) or '?'))
    add('  on: macOS %s (%s), %s' % (run('sw_vers', '-productVersion') or '?', run('sw_vers', '-buildVersion') or '?',
                                     run('uname', '-m') or '?'))
    add('')

    add('Dependencies, as installed by this build (static unless embedded below)')
    dependencies = [
        ('OpenSSL', 'OpenSSL', ['opensslv.h'], r'OPENSSL_FULL_VERSION_STR "([^"]+)"'),
        ('DCMTK', 'DCMTK', ['osconfig.h'], r'PACKAGE_VERSION "([^"]+)"'),
        ('OpenJPEG', 'OpenJPEG', ['libopenjp2.pc'], r'^Version: (\S+)'),
        ('ITK', 'ITK', ['itkConfigure.h'],
         r'ITK_VERSION_MAJOR (\d+)\s*\n#define ITK_VERSION_MINOR (\d+)\s*\n#define ITK_VERSION_PATCH (\d+)'),
        ('VTK', 'VTK', ['vtkVersionMacros.h'], r'VTK_VERSION "([^"]+)"'),
    ]
    for label, target, names, pattern in dependencies:
        version = first_match(temp_dir / ('%s.build/Install' % target), names, pattern)
        if label == 'DCMTK' and version:
            version += first_match(temp_dir / 'DCMTK.build/Install', names, r'PACKAGE_VERSION_SUFFIX "([^"]*)"')
        origin = ''
        source_record = temp_dir / ('%s.build/Install/share/source.json' % target)
        if source_record.is_file():
            pin = json.loads(source_record.read_text())
            if pin['name'] != label or pin['version'] != version:
                sys.exit('error: installed %s does not match its compiled source record' % label)
            bundled = app / ('Contents/Resources/CompiledSources/%s/source.json' % label)
            if not bundled.is_file() or bundled.read_bytes() != source_record.read_bytes():
                sys.exit('error: bundle does not carry the compiled source record of ' + label)
            origin = 'upstream %s, commit %s, archive %s, sha256 %s' % (
                pin['upstream'], pin['revision'], pin['archive'], pin['sha256'])
            origin += '; source patches: %s' % (pin.get('sourcePatches') or 'none')
        elif version:
            # Every native dependency is compiled from a pinned original archive.
            sys.exit('error: installed %s has no compiled source record' % label)
        add('  %-16s %-10s %s' % (label, version or '(not found)', origin))
        if label == 'VTK' and version:
            adaptation = temp_dir / 'VTK.build/Install/share/freetype-host-adaptation.json'
            bundled = app / 'Contents/Resources/CompiledSources/VTK/freetype-host-adaptation.json'
            if not adaptation.is_file() or not bundled.is_file() or adaptation.read_bytes() != bundled.read_bytes():
                sys.exit('error: VTK has no matching bundled FreeType host adaptation record')
            details = json.loads(adaptation.read_text())
            add('    FreeType original %s; source archive sha256 %s; subtree sha256 %s' % (
                details['source']['version'], details['source']['archiveSha256'], details['source']['treeSha256']))
            add('    %s; public %s, local %s; source patches: none in FreeType' % (
                details['method'], details['publicSymbol'], details['localSymbol']))
            add('    installed module sha256 %s; recipe sha256 %s' % (
                details['installedArchiveSha256'], json.dumps(details['recipeSha256'], sort_keys=True)))
    dcmtk_record = root / 'Horos/Scripts/DCMTK/PREPARATION.json'
    if dcmtk_record.is_file():
        prepared = json.loads(dcmtk_record.read_text())
        revision = json.loads((root / 'Horos/Scripts/external-sources.json').read_text())['DCMTK']['revision']
        if prepared['patches']:
            add('  DCMTK declared preparation base %s; prepared source differs from base' % revision)
        else:
            add('  DCMTK compiled from the unmodified original archive of %s; source patches: none' % revision)
        for patch in prepared['patches']:
            add('    %s sha256 %s: %s' % (Path(patch['path']).name, patch['sha256'], ', '.join(patch['files'])))
        add('    JPEG-LS: partial link/symbol localization; no source transformation')
    provenance = app / 'Contents/Resources/Splash/ThirdParty/Provenance.json'
    if provenance.is_file():
        add('  incorporated source/resource provenance: Splash/ThirdParty/Provenance.json, sha256 %s' % sha256(provenance))
        for component in json.loads(provenance.read_text())['components']:
            if component['id'] == 'libarchive-headers':
                add('  libarchive headers source 3.7.4, Apple %s; runtime supplied by macOS' % component['revision'])

    add('')

    add('Resolved Swift packages (products identify those linked by Horos)')
    if package_records:
        for record in package_records:
            add('  %s: %s' % (record['identity'], record['url']))
            add('    products: %s; tag: %s; public revision: %s' % (
                ', '.join(record['products']) or '(resolved only; not a Horos product)', record['version'], record['revision']))
            add('    approved lockfile: %s; sha256: %s' % (LOCKFILE, record['lockfileSHA256']))
            for path, notice in sorted(record['notices'].items()):
                add('    notice sha256: %s  %s' % (notice['sha256'], path))
    else:
        add('  no Swift packages linked by the project')
    add('')

    add('Bundled DICOM validator (acquisition pin; signing changes the helper bytes)')
    # Both packages carry the pin of each slice; the record is the one of the
    # helper this package ships.
    helper = app / 'Contents/Resources/dciodvfy'
    helper_slices = run('lipo', '-archs', str(helper)).split() if helper.is_file() else []
    validator = None
    for validator_record in sorted((app / 'Contents/Resources').glob('dciodvfy*.lock.json')):
        candidate = json.loads(validator_record.read_text())
        if ([candidate.get('architecture')] == helper_slices if helper_slices
                else validator_record.name == 'dciodvfy.lock.json'):
            validator = candidate
    if validator is not None:
        add('  snapshot: %s; architecture: %s' % (validator['snapshot'], validator['architecture']))
        add('  source: %s; sha256 %s' % (validator['source']['url'], validator['source']['sha256']))
        add('  build revision: %s' % validator['build']['revision'])
        add('  artifact: %s; sha256 %s' % (validator['artifact']['url'], validator['artifact']['sha256']))
        add('  acquired helper sha256: %s' % validator['helperSHA256'])
        add('  signed bundle helper sha256: %s' % sha256(app / 'Contents/Resources/dciodvfy'))
    else:
        add('  no acquisition record found')
    add('')

    add('Embedded dynamic libraries (Contents/Frameworks; licenses in Resources/ExternalLibraries)')
    record = app / 'Contents/Resources/ExternalLibraries/embedded-libraries.txt'
    if record.is_file():
        for line in record.read_text().splitlines():
            if line and not line.startswith('#'):
                name, version, tag, digest, *files = line.split()
                add('  %s %s (%s), bottle sha256 %s: %s' % (name, version, tag, digest, ' '.join(files)))
    else:
        add('  none recorded')
    add('  macOS libraries (/usr/lib, /System) are the system\'s and are not embedded.')
    add('')

    audit = json.loads(audit_path.read_text()) if audit_path.is_file() else {}
    executable_signature = next((item for item in audit.get('binaries', [])
                                 if item['path'] == 'Contents/MacOS/IsiX DICOM Viewer'), {})
    add('Signing')
    add('  ad hoc (no certificate, no Team ID), hardened runtime; inside out: embedded libraries,')
    add('  frameworks, Quick Look extensions (app sandbox), helpers in Resources, then the app')
    built_in = sorted(path.name for path in (app / 'Contents/PlugIns').glob('*.isixplugin'))
    if built_in:
        # The store package's own plugins, built after the app and signed before
        # its seal was made again over them (tools/build-isix-builtin-plugins.py).
        add('  built-in plugins in Contents/PlugIns, each signed before the app: %s' % ', '.join(built_in))
    add('  app entitlements: %s' % (', '.join(executable_signature.get('entitlements', [])) or '?'))
    add('  disable-library-validation: in the GitHub channel\'s Horos.entitlements so third-party plugins')
    add('  signed by another team load; this ad hoc signature also needs it for the embedded code')
    add('  NOT signed with Developer ID, NOT notarized, NOT stapled: Gatekeeper on another Mac does')
    add('  not approve this artifact. Nothing was published or sent to Apple.')
    add('')
    add('Audit (tools/audit-release-bundle.py --strict --notices)')
    add('  Mach-O files: %s, architectures: %s' % (audit.get('binaryCount', '?'),
                                                ' '.join(audit.get('architectures', [])) or '?'))
    add('  loaded from outside the bundle and the macOS: %d; missing: %d; unsigned: %d' % (
        len(audit.get('external', [])), len(audit.get('missing', [])), len(audit.get('unsigned', []))))
    add('  codesign --verify --deep --strict: %s' % ('passed' if audit.get('signatureValid') else 'failed'))
    add('  notices and licenses: %s' % ('present' if not audit.get('missingNotices') else
                                        'missing ' + ', '.join(audit['missingNotices'])))
    add('')
    add('SHA-256')
    executable = app / 'Contents/MacOS' / info.get('CFBundleExecutable', 'IsiX DICOM Viewer')
    add('  %s  IsiX DICOM Viewer.app/Contents/MacOS/%s' % (sha256(executable), executable.name))
    for library in sorted((app / 'Contents/Frameworks').glob('*.dylib')):
        if library.is_file() and not library.is_symlink():
            add('  %s  IsiX DICOM Viewer.app/Contents/Frameworks/%s' % (sha256(library), library.name))
    add('  every file of the bundle: SHA256SUMS.txt (shasum -a 256 -c SHA256SUMS.txt)')

    text = '\n'.join(lines) + '\n'
    # The name of the development repository, put together here so that this
    # file does not carry it either.
    development_repository = '-'.join(('horos', 'work' + 'bench'))
    for forbidden in (str(Path.home()), '/Users/', development_repository):
        if forbidden in text:
            sys.exit('error: BUILD-INFO.txt would name %s' % forbidden)
    (staging / 'BUILD-INFO.txt').write_text(text)

    sums = []
    for path in sorted(app.rglob('*')):
        if path.is_file() and not path.is_symlink():
            sums.append('%s  %s' % (sha256(path), path.relative_to(staging).as_posix()))
    sums.append('%s  BUILD-INFO.txt' % sha256(staging / 'BUILD-INFO.txt'))
    (staging / 'SHA256SUMS.txt').write_text('\n'.join(sums) + '\n')
    print('BUILD-INFO.txt and SHA256SUMS.txt: %d files' % (len(sums)))


PUBLIC_RELEASES_URL = 'https://github.com/ThalesMMS/IsiX-DICOM-Viewer-macOS/releases'
# The archives keep the address under the repository's earlier name, which
# GitHub redirects: installed copies up to 5.2.1 accept no other prefix, and
# offer no download for an archive that has one. The application now accepts both.
ARCHIVE_RELEASES_URL = 'https://github.com/ThalesMMS/horos/releases'
CPU_NAMES = {0x0100000c: 'arm64', 0x01000007: 'x86_64'}


def architectures(header):
    """The architectures a Mach-O executable holds, read from its first bytes."""
    if header[:4] == b'\xcf\xfa\xed\xfe':
        types = [struct.unpack('<I', header[4:8])[0]]
    elif header[:4] in (b'\xca\xfe\xba\xbe', b'\xca\xfe\xba\xbf'):
        size = 20 if header[3] == 0xbe else 32
        count = struct.unpack('>I', header[4:8])[0]
        types = [struct.unpack('>I', header[8 + index * size:12 + index * size])[0] for index in range(count)]
    else:
        raise ValueError('the application executable is not a Mach-O file')
    if not types or any(cpu not in CPU_NAMES for cpu in types):
        raise ValueError('the application executable has an architecture this feed does not name')
    return [CPU_NAMES[cpu] for cpu in types]


def read_release_archive(archive, tag):
    """The application inside a release zip: its Info.plist and its single slice."""
    if archive.suffix != '.zip' or not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._-]*', archive.name):
        raise ValueError('the archive must be a .zip whose name a release asset keeps unchanged')
    with zipfile.ZipFile(archive) as bundle:
        foreign = release_archive.foreign_entries(bundle.namelist())
        if foreign:
            raise ValueError('%s holds %d AppleDouble, __MACOSX or .DS_Store entries (%s ...): an extractor that keeps '
                             'them breaks the seal of the signature; write the archive with script/release_archive.py'
                             % (archive.name, len(foreign), foreign[0]))
        plists = [name for name in bundle.namelist() if re.fullmatch(r'[^/]+\.app/Contents/Info\.plist', name)]
        if len(plists) != 1:
            raise ValueError('the archive must hold exactly one application at its top level')
        info = plistlib.loads(bundle.read(plists[0]))
        executable = plists[0][:-len('Info.plist')] + 'MacOS/' + info['CFBundleExecutable']
        with bundle.open(executable) as handle:
            archs = architectures(handle.read(4096))
    if len(archs) != 1:
        raise ValueError('%s holds %s; each release archive carries a single slice' % (archive.name, ' '.join(archs)))
    entry = {
        'Archive': archive.name,
        'ArchiveURL': '%s/download/%s/%s' % (ARCHIVE_RELEASES_URL, tag, urllib.parse.quote(archive.name)),
        'ArchiveSize': archive.stat().st_size,
        'ArchiveSHA256': sha256(archive),
    }
    return info, archs[0], entry


def write_update_feed(archives, tag):
    if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._-]*', tag):
        raise ValueError('the release tag has characters a release address does not take')
    if len({archive.resolve().parent for archive in archives}) != 1:
        raise ValueError('the archives of a release must be in one folder, where stable.plist is written')
    infos, entries = {}, {}
    for archive in archives:
        info, arch, entry = read_release_archive(archive, tag)
        if arch in entries:
            raise ValueError('two archives hold the %s slice' % arch)
        infos[arch], entries[arch] = info, entry
    if 'arm64' not in entries:
        raise ValueError('the release needs its arm64 archive: copies installed earlier read only that one')
    info = infos['arm64']
    for arch, other in infos.items():
        for key in ('CFBundleIdentifier', 'CFBundleVersion', 'CFBundleShortVersionString', 'LSMinimumSystemVersion'):
            if other.get(key) != info.get(key):
                raise ValueError('the %s archive has another %s than the arm64 one' % (arch, key))
    build = info['CFBundleVersion']
    if not re.fullmatch(r'[1-9][0-9]{0,17}', build):
        raise ValueError('the application build number must be a positive decimal integer')
    slices = [arch for arch in ('arm64', 'x86_64') if arch in entries]
    feed = {
        'Horos': build,
        'Version': info['CFBundleShortVersionString'],
        'ReleaseTag': tag,
        'ReleaseURL': '%s/tag/%s' % (PUBLIC_RELEASES_URL, tag),
        'Architectures': slices,
        'MinimumSystemVersion': info['LSMinimumSystemVersion'],
        'Archives': {arch: entries[arch] for arch in slices},
        # Copies installed before the two packages are arm64 and read only these.
        **entries['arm64'],
    }
    destination = archives[0].with_name('stable.plist')
    with open(destination, 'wb') as handle:
        plistlib.dump(feed, handle, sort_keys=False)
    print('%s: %s %s (build %s), %s' % (destination, info['CFBundleIdentifier'], feed['Version'], build,
                                        ', '.join('%s %d bytes' % (arch, entries[arch]['ArchiveSize']) for arch in slices)))


def check_sdk_zip(sdk_zip, tag):
    """Refuses a plugin SDK zip that is not the one tools/export-isix-plugin-kit.py --zip makes for `tag`."""
    top = 'IsiXPluginKit-SDK-%s' % (tag[1:] if tag.startswith('v') else tag)
    if sdk_zip.name != top + '.zip':
        raise ValueError('the plugin SDK must be named %s.zip for this tag' % top)
    if not zipfile.is_zipfile(sdk_zip):
        raise ValueError('the plugin SDK must be a readable ZIP')
    with zipfile.ZipFile(sdk_zip) as bundle:
        names = bundle.namelist()
    if any(name.split('/', 1)[0] != top for name in names):
        raise ValueError('the plugin SDK must hold everything under %s/' % top)
    if any(part.startswith('._') or part in ('__MACOSX', '.DS_Store') for name in names for part in name.split('/')):
        raise ValueError('the plugin SDK holds AppleDouble, __MACOSX or .DS_Store entries')
    for required in ('SDK.json', 'IsiXPluginKit.framework/Versions/A/IsiXPluginKit', 'LegacyPorting/PORTING.json'):
        if '%s/%s' % (top, required) not in names:
            raise ValueError('the plugin SDK has no %s' % required)


def check_release_report(report, info, arch):
    """Refuses a build report that is not of the published application: its bundle, its slice, and signed for others."""
    text = report.read_text(errors='replace')
    bundle = re.search(r'^  bundle: .* (\S+) \(build ([^)\s]+)\)$', text, re.M)
    slices = re.search(r'^  architectures: (.+)$', text, re.M)
    if not bundle or not slices:
        raise ValueError('the %s build report %s does not say its version, build and architecture' % (arch, report))
    said = '%s (build %s), %s' % (bundle.group(1), bundle.group(2), slices.group(1).strip())
    expected = '%s (build %s), %s' % (info.get('CFBundleShortVersionString'), info.get('CFBundleVersion'), arch)
    if said != expected:
        raise ValueError('the %s build report %s is of %s, and the application is %s' % (arch, report, said, expected))
    if re.search(r'\bNOT\s+(signed\s+with\s+Developer\s+ID|notarized|stapled)\b', text):
        raise ValueError('the %s build report %s says that the application is not notarized: give the report of the '
                         'final signed and notarized application' % (arch, report))


def prepare_release_assets(root, archives, tag, destination, source_materials, arm64_info=None, intel_info=None,
                           sdk_zip=None, require_notarized=True):
    """Stage public filenames and checksums without modifying the release inputs.

    Installed copies refuse an application without a notarized signature of the
    maintainer's team, so a ZIP without one is refused here, before anything is
    copied, unless `require_notarized` is off, for tests and rehearsals. The
    build reports are checked either way.
    """
    if destination.exists() or destination.is_symlink():
        raise ValueError('the release assets destination must not already exist')
    if not zipfile.is_zipfile(source_materials):
        raise ValueError('license and source materials must be a readable ZIP')
    if sdk_zip is not None:
        check_sdk_zip(sdk_zip, tag)
    reports = {
        'arm64': (arm64_info or root / 'build/Release/arm64/BUILD-INFO.txt', 'Technical-Apple-Silicon.txt'),
        'x86_64': (intel_info or root / 'build/Release/x86_64/BUILD-INFO.txt', 'Technical-Intel.txt'),
    }
    reserved = {'stable.plist', 'Licenses-and-source.zip', 'Verification.txt',
                *(name for _, name in reports.values())}
    copies = []
    for archive in archives:
        info, arch, _ = read_release_archive(archive, tag)
        report, public_name = reports[arch]
        if not report.is_file() or not report.stat().st_size:
            raise ValueError('the final %s build report is missing or empty' % arch)
        check_release_report(report, info, arch)
        if archive.name in reserved:
            raise ValueError('an application ZIP name conflicts with a supporting asset')
        copies.extend(((archive, archive.name), (report, public_name)))
    if sdk_zip is not None:
        copies.append((sdk_zip, sdk_zip.name))
    if len({name for _, name in copies}) != len(copies):
        raise ValueError('release assets must have distinct names and architectures')
    if require_notarized:
        for archive in archives:
            try:
                release_archive.check(archive, require_notarized=True)
            except release_archive.Refused as refusal:
                raise ValueError('%s cannot be published: %s' % (archive.name, refusal)) from refusal
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='.release-assets-', dir=destination.parent) as directory:
        staging = Path(directory) / 'assets'
        staging.mkdir()
        for source, name in copies:
            shutil.copy2(source, staging / name)
        shutil.copy2(source_materials, staging / 'Licenses-and-source.zip')
        write_update_feed([staging / archive.name for archive in archives], tag)
        sums = ['%s  %s' % (sha256(path), path.name) for path in sorted(staging.iterdir())]
        (staging / 'Verification.txt').write_text('\n'.join(sums) + '\n')
        staging.rename(destination)
    print('Release assets: %s%s' % (destination, '' if require_notarized else
                                    ' (notarization not checked: a rehearsal, not for publication)'))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--update-feed', metavar='TAG',
                        help='write stable.plist beside the final release archives (arm64, and x86_64 when '
                             'there is one) published under TAG')
    parser.add_argument('--release-assets', type=Path, metavar='DESTINATION',
                        help='with --update-feed, prepare all publication assets in a new folder')
    parser.add_argument('--source-materials', type=Path, metavar='ZIP',
                        help='license and source materials ZIP to publish as Licenses-and-source.zip')
    parser.add_argument('--arm64-info', type=Path,
                        help='final Apple Silicon build report; defaults to ROOT/build/Release/arm64/BUILD-INFO.txt')
    parser.add_argument('--intel-info', type=Path,
                        help='final Intel build report; defaults to ROOT/build/Release/x86_64/BUILD-INFO.txt')
    parser.add_argument('--sdk-zip', type=Path, metavar='ZIP',
                        help='with --release-assets, the plugin SDK zip script/build_release.sh wrote, '
                             'build/Release/IsiXPluginKit-SDK-VERSION.zip')
    parser.add_argument('--skip-notarization-check', action='store_true',
                        help='with --release-assets, for tests and rehearsals only: take application ZIPs without a '
                             'notarized Developer ID signature; the build reports are still checked')
    parser.add_argument('--verify-packages', action='store_true',
                        help='check the approved lockfile against effective public SwiftPM checkouts')
    parser.add_argument('--stage-package-notices', action='store_true',
                        help='copy license/provenance materials from effective public checkouts before signing')
    parser.add_argument('--public-source-ref', help='full public Horos branch/tag ref matching the build source')
    parser.add_argument('root', type=Path)
    parser.add_argument('paths', nargs='+', type=Path)
    args = parser.parse_args()
    if args.release_assets and (not args.update_feed or not args.source_materials):
        parser.error('--release-assets requires --update-feed TAG and --source-materials ZIP')
    if not args.release_assets and any((args.source_materials, args.arm64_info, args.intel_info, args.sdk_zip,
                                         args.skip_notarization_check)):
        parser.error('--source-materials, --arm64-info, --intel-info, --sdk-zip and --skip-notarization-check '
                     'require --release-assets')
    try:
        if args.update_feed:
            if len(args.paths) not in (1, 2):
                parser.error('--update-feed requires TAG ROOT ARCHIVE [ARCHIVE]')
            if args.release_assets:
                prepare_release_assets(args.root, args.paths, args.update_feed, args.release_assets,
                                       args.source_materials, args.arm64_info, args.intel_info, args.sdk_zip,
                                       require_notarized=not args.skip_notarization_check)
            else:
                write_update_feed(args.paths, args.update_feed)
        elif args.stage_package_notices:
            if len(args.paths) != 2:
                parser.error('--stage-package-notices requires ROOT SOURCE_PACKAGES APP')
            records = verified_swift_packages(args.root, args.paths[0])
            check_package_notices(records, args.paths[1], stage=True)
        elif args.verify_packages:
            if len(args.paths) != 1:
                parser.error('--verify-packages requires ROOT SOURCE_PACKAGES')
            records = verified_swift_packages(args.root, args.paths[0])
            print('Verified effective public Swift packages: %d' % len(records))
        else:
            if len(args.paths) != 4:
                parser.error('requires ROOT TEMP_DIR STAGING_DIR AUDIT_JSON SOURCE_PACKAGES')
            write_metadata(args.root, *args.paths, public_source_ref=args.public_source_ref)
    except (ValueError, KeyError, OSError, subprocess.TimeoutExpired, zipfile.BadZipFile) as error:
        # Errors describe the contract, never dump workspace/remote data.
        if isinstance(error, ValueError):
            sys.exit('error: ' + str(error))
        if isinstance(error, OSError):
            sys.exit('error: could not verify effective release inputs: ' + (error.strerror or 'filesystem failure'))
        if isinstance(error, KeyError):
            sys.exit('error: could not verify effective release input schema')
        if isinstance(error, zipfile.BadZipFile):
            sys.exit('error: the release archive is not a readable zip')
        sys.exit('error: could not verify effective release inputs')


if __name__ == '__main__':
    main()
