#!/usr/bin/env python3
"""License texts, credits and bundle notices stay complete and are not a blind origin replace."""
from pathlib import Path
import html
import hashlib
import importlib.util
import subprocess
import sys
import tempfile
import shutil

root = Path(__file__).resolve().parents[1]
# Public-distribution check. Internal donor snapshots and audit manifests are
# verified separately, not required by these checks of distributed notices.
origin_copying_sha = 'c9f740e3eddbb3a01de0d3924a9afd17782567e20c28e55d0e2436376b5c9000'
# COPYING is https://www.gnu.org/licenses/gpl-3.0.txt, byte for byte: the GNU GPL
# the LGPLv3 supplements, which its section 4 asks to accompany the combined work.
gpl_sha = '3972dc9744f6499f0f9b2dbf76696f2ae7ad8af9b23dde66d6af86c9dfb36986'


def fail(message):
    print('FAIL:', message, file=sys.stderr)
    sys.exit(1)


for name in ('LICENSE', 'COPYING.LESSER', 'COPYING', 'NOTICE', 'Binaries/Splash/about.html',
             'Binaries/Splash/licenses.html', 'Binaries/Splash/OpenSSL-LICENSE.txt',
             'Binaries/Splash/DICOM-Swift-LICENSE.txt'):
    if not (root / name).is_file():
        fail('required distributed notice is missing: ' + name)
if hashlib.sha256((root / 'COPYING.LESSER').read_bytes()).hexdigest() != origin_copying_sha:
    fail('COPYING.LESSER no longer contains the unchanged LGPLv3 and GPLv3 texts')
if hashlib.sha256((root / 'COPYING').read_bytes()).hexdigest() != gpl_sha:
    fail('COPYING is not the unchanged official GPLv3 text')

fork_license = (root / 'LICENSE').read_text(encoding='utf-8')
if 'Purview' not in fork_license or 'HorosCloud' not in fork_license:
    fail('root LICENSE dropped the Purview/HorosCloud notice')
if 'Yves Starreveld' not in fork_license:
    fail('root LICENSE does not credit Yves Starreveld')
# Nothing links Grok: LICENSE and NOTICE must not say it does.
if 'Grok' in fork_license:
    fail('root LICENSE still says Horos is linked against Grok')
if 'Lesser General Public License' not in fork_license:
    fail('root LICENSE dropped the Horos LGPLv3 terms')

notice = (root / 'NOTICE').read_text(encoding='utf-8')
readme = (root / 'README.md').read_text(encoding='utf-8')
about = (root / 'Binaries/Splash/about.html').read_text(encoding='utf-8')
licenses_html = (root / 'Binaries/Splash/licenses.html').read_text(encoding='utf-8')
for text, label in ((notice, 'NOTICE'), (readme, 'README.md'), (about, 'about.html'),
                    (licenses_html, 'licenses.html')):
    if 'Yves Starreveld' not in text:
        fail('%s does not credit Yves Starreveld' % label)
    if 'OsiriX' not in text:
        fail('%s dropped OsiriX credit' % label)

if 'HorosCloud' not in notice or 'Do not import that removal' not in notice and 'not imported' not in notice:
    if 'not imported' not in notice.lower() and 'not import' not in notice:
        fail('NOTICE does not keep the HorosCloud/Purview disposition')
if 'Grok' in notice:
    fail('NOTICE still lists Grok')
if 'Do not treat the tree as uniformly LGPL' not in notice:
    fail('NOTICE no longer says the tree is not uniformly LGPL')
if 'ONNX' not in notice:
    fail('NOTICE does not record that model weights were not imported')

for text, label in ((notice, 'NOTICE'), (licenses_html, 'licenses.html')):
    for credit in ('KFSplitView', 'Ken Ferry', 'Kirk Baker', 'John Pannell', 'CC BY-NC 1.0'):
        if credit not in text:
            fail(label + ' omitted split compatibility credit: ' + credit)

# The contributors the Horos release notes thanked stay acknowledged.
for text, label in ((notice, 'NOTICE'), (licenses_html, 'licenses.html')):
    for credit in ('Alessandro Volz', '@aglv', '@dpatriarche', '@air-h-128k-il'):
        if credit not in text:
            fail(label + ' omitted a Horos release notes acknowledgment: ' + credit)

# The shipped provenance records are verified offline, without internal docs.
import json
manifest = json.loads((root / 'Horos/Sources/ThirdParty/Libarchive/UPSTREAM.json').read_text())
if manifest['revision'] != '5649597e7975dd1f8c24ab0176f131f47a1cdae0': fail('unexpected Apple libarchive revision')
for name, record in manifest['files'].items():
    data = (root / 'Horos/Sources/ThirdParty/Libarchive' / name).read_bytes()
    if len(data) != record['size'] or hashlib.sha256(data).hexdigest() != record['sha256'] or hashlib.sha1(b'blob %d\0' % len(data) + data).hexdigest() != record['git_blob_sha1']:
        fail('libarchive header differs from Apple pin: ' + name)
if manifest['header_version'] != '3.7.4' or 'macOS' not in manifest['runtime']: fail('libarchive header/runtime distinction missing')
# FeedbackReporter is gone: nothing of it is built, bundled or credited as shipped.
for gone in ('FeedbackReporter', 'Horos/FeedbackReporter', 'Horos/Scripts/FeedbackReporter',
             'Binaries/Splash/ThirdParty/Native/FeedbackReporter'):
    if (root / gone).exists(): fail('FeedbackReporter remains: ' + gone)
if 'FeedbackReporter' in (root / 'Horos.xcodeproj/project.pbxproj').read_text(errors='replace'):
    fail('the project still builds FeedbackReporter')
provenance = json.loads((root / 'Binaries/Splash/ThirdParty/Provenance.json').read_text())
rendered = (root / 'Binaries/Splash/ThirdParty/Rendered/Provenance.json.html').read_text(encoding='utf-8')
if json.loads(html.unescape(rendered[rendered.index('<pre>') + 5:rendered.index('</pre>')])) != provenance:
    fail('the rendered copy of Provenance.json is not that of the file')
ids = set()
for component in provenance['components']:
    ids.add(component['id'])
    if not component['origin'] or not component['license'] or not component['roles'] or not component['consumer']:
        fail('incomplete source/resource classification: ' + component['id'])
    for name, record in component['files'].items():
        path = root / name
        if component['roles'] == ['stored-only'] and not path.exists(): continue
        data = path.read_bytes()
        if len(data) != record['size'] or hashlib.sha256(data).hexdigest() != record['sha256']:
            fail('distributed provenance mismatch: ' + name)
        if 'members' in record:
            import zipfile
            with zipfile.ZipFile(path) as archive:
                members = {entry.filename for entry in archive.infolist() if not entry.is_dir()}
                if members != set(record['members']): fail('archive member inventory mismatch: ' + name)
                for member, expected in record['members'].items():
                    content = archive.read(member)
                    if len(content) != expected['size'] or hashlib.sha256(content).hexdigest() != expected['sha256']:
                        fail('archive member content mismatch: ' + name + '/' + member)
plugin_entries = [component for component in provenance['components'] if component['id'] == 'isix-plugins']
if len(plugin_entries) != 1:
    fail('expected one provenance record for the incorporated plugins')
plugins = plugin_entries[0]
plugin_license = 'Binaries/Splash/ThirdParty/IsiXPlugins/LICENSE.txt'
plugin_author = 'Copyright (c) 2026 Oleksandr Berezovskyi'
plugin_sha = '89165dbf638d9eb0d69e56fe1c58c7f8e54f5f82987a4274c590e7d779d99269'
if plugins['license'] != 'MIT' or plugins['copyright'] != plugin_author or plugin_author not in notice:
    fail('the original MIT grant and plugin author must be credited')
if plugins['revision'] != '84b89815c8a5a4e1632913d9dee4f88a24a9d800' or plugins['revision'] not in notice or \
        plugins['evaluation']['revision'] != '737ce365261cd9f08aa151a65bf25e535ab0effe':
    fail('the upstream revision and the local evaluation copy need separate provenance')
if plugins['notice'] != 'IsiXPlugins/LICENSE.txt' or plugin_license not in notice or \
        plugins['files'].get(plugin_license) != {'size': 1078, 'sha256': plugin_sha}:
    fail('the preserved MIT notice must match the reviewed upstream license byte for byte')
fixes = {
    'DicomFix': '4f3c77b201bea92cdc9d028452653a40b53f6944',
    'MSK Measure': '7c2ce402c26e35b6eaca7cb44c98bbbd9a5eb221',
    'CaseAnon': plugins['evaluation']['revision'],
    'CineRender': '3a7e918fc6c009fbeac3af4005469bfffa049f46',
    'PerfMap': 'b437828f92475e5644e82fd355801d8eef9d8f18',
}
if sorted(item['component'] for item in plugins['adaptations']) != sorted(fixes):
    fail('the native plugin credit inventory has changed')
if any(private in json.dumps(plugins).lower() for private in ('/users/', '/volumes/', 'work' + 'bench')):
    fail('the distributed plugin record refers to a local checkout')
for item in plugins['adaptations']:
    if item.get('local_fix') != fixes[item['component']]:
        fail('the evaluated revision is missing or changed for ' + item['component'])
    if not item['source'] or not item['scope'] or not item['destinations'] or item['component'] not in notice:
        fail('missing source, native adaptation or credit for ' + item['component'])
    for name in item['source'] + item['destinations']:
        if Path(name).is_absolute() or '..' in Path(name).parts:
            fail('plugin provenance paths must be relative to the source tree: ' + name)
    for destination in item['destinations']:
        if not (root / destination).is_file():
            fail('missing native adaptation of ' + item['component'] + ': ' + destination)

selected_data = next(component for component in provenance['components']
                     if component['id'] == 'selected-anonymization-data')
if selected_data['version'] != '3.2.11' or selected_data['license'] != 'BSD-3-Clause' or \
        selected_data['roles'] != ['source', 'build', 'runtime-data']:
    fail('selected anonymization data provenance changed its scope or terms')
if selected_data['notice'] != 'Compatibility/SelectedAnonymizationCatalog-Copyright.txt' or \
        'Horos/Sources/HorosSelectedAnonymizationCatalog.h' not in selected_data['files']:
    fail('derived dictionary data provenance lacks source and independent notice')
if selected_data.get('runtime_library') is not False:
    fail('selected dictionary data is falsely classified as a runtime library')
vtk = next(component for component in provenance['components'] if component['id'] == 'vtk')
vtk_source = json.loads((root / vtk['source_manifest']).read_text())['VTK']
vtk_freetype = json.loads((root / vtk['freetype_source_manifest']).read_text())
if vtk['source_selection'] != vtk_source or vtk_source['sourcePatches'] != [] or not vtk_source['readOnly']:
    fail('VTK provenance differs from the selected original read-only source')
if vtk['freetype_source_selection'] != vtk_freetype or vtk_freetype['archiveSha256'] != vtk_source['sha256']:
    fail('FreeType source does not belong to the selected original VTK release')
vtk_license = root / 'Binaries/Splash/ThirdParty/Native/VTK/Copyright.txt'
if hashlib.sha256(vtk_license.read_bytes()).hexdigest() != vtk_source['licenseSha256']:
    fail('bundled VTK copyright differs from the original source selection')
if vtk['host_binary_adaptation']['bundled_record'] != 'Contents/Resources/CompiledSources/VTK/freetype-host-adaptation.json':
    fail('VTK binary adaptation is not identified separately in the product')
installer = next(component for component in provenance['components'] if component['id'] == 'lets-move')
if installer['implementation'] != 'native-host':
    fail('installer provenance does not identify the native host engine')
if installer['upstream_sources_shipped'] is not False:
    fail('installer catalog falsely claims the inspected provider is shipped')
if installer['inspected_candidate'].get('revision') != '70c5772c2ce84613ba539cb122e4065a9e33db5b':
    fail('installer candidate decision lost its inspected revision')
if installer['source'] not in installer['files']:
    fail('installer provenance omits the actual Swift implementation')
# The converted compatibility files keep the notices of their authors.
for name, credit in (('Horos/Sources/HorosApplicationInstaller+Move.swift', 'Andy Kim at Potion Factory'),
                     ('Horos/Sources/NSApplication+Dock.swift', 'Matt Brewer'),
                     ('Modules/IsiXInstallation/Sources/DockTile.swift', 'Matt Brewer'),
                     ('Modules/IsiXStorage/Sources/PathAliasResolution.swift', 'Copyright 2010 Matt Gallagher')):
    if name not in installer['files'] or credit not in (root / name).read_text(encoding='utf-8'):
        fail('installer provenance or notice missing: ' + name)
if 'feedback-reporter' in ids:
    fail('the provenance record still lists FeedbackReporter')
if not {'libarchive-headers', 'nifti', 'portal-javascript', 'legacy-controls', 'weasis-portable', 'validator'} <= ids:
    fail('source/resource catalog omits active families')
print('PASS: offline upstream headers, FeedbackReporter removed and distributed source/payload hashes')

# Every Swift file of this fork names its author: a new file carries the
# new-file header, a file converted from Objective-C keeps the Horos/OsiriX block
# of its original with the author's line right below it. None of them is
# attributed to the Horos Project, which did not write it.
earlier_header = '''//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.
'''
# The current new-file header names no one else; files created earlier keep
# the header that also said they were part of a fork of Horos.
new_header = earlier_header.replace(
    '//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).\n//\n//  It is free software',
    '//  This file is free software', 1)
modifications = '*/\n//\n//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork\n'
# Third-party sources keep their original licenses; the resolved public client
# has no Swift source in the host checkout. The built-in plug-ins are copies of
# their own repositories, at the revision each ORIGIN.md records, and keep the
# headers of that origin.
vendored = ('VTK/', 'ITK/', 'DCMTK/', 'OpenSSL/', 'OpenJPEG/', 'Plugins/BuiltIn/')
swift_files = [name for name in subprocess.run(['git', '-C', str(root), 'ls-files', '*.swift'], check=True,
                                               capture_output=True, text=True).stdout.splitlines()
               if not name.startswith(vendored)]
if len(swift_files) < 400:
    fail('found only %d Swift files of this fork' % len(swift_files))
unattributed = []
for name in swift_files:
    text = (root / name).read_text(encoding='utf-8')
    if text.startswith(('#!', '// swift-tools-version:')):
        text = text[text.index('\n') + 1:]
    if 'Copyright (c) 2026 Horos Project' in text:
        unattributed.append(name + ' (Horos Project)')
    elif text.startswith('/*===='):
        if text[text.index('*/'):].find(modifications) != 0:
            unattributed.append(name + ' (no author line below the Horos block)')
    elif not text.startswith((new_header, earlier_header)):
        unattributed.append(name + ' (no new-file header)')
if unattributed:
    fail('%d Swift files do not name the fork author: %s' % (len(unattributed), ', '.join(unattributed[:5])))

# The public client is resolved as a package; only unchanged license/provenance
# snapshots belong in the host. No embedded client source remains.
apache = (root / 'Binaries/Splash/DICOM-Swift-LICENSE.txt').read_text(encoding='utf-8')
if 'Apache License' not in apache or 'Version 2.0, January 2004' not in apache or 'Thales Matheus Mendon' not in apache:
    fail('the bundled DICOM-Swift license lacks original Apache terms/credit')
if (root / 'Horos/Sources/DICOM-Swift').exists():
    fail('the embedded DICOMweb client coexists with the public package')
import json
package_lock = json.loads((root / 'Horos.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved').read_text())
client_pin = next(pin for pin in package_lock['pins'] if pin['identity'] == 'dicom-swift')
if client_pin['location'] != 'https://github.com/ThalesMMS/DICOM-Swift.git' or client_pin['state']['version'] != '5.0.0':
    fail('the public client pin is not the approved exact release')
if client_pin['state']['revision'] != 'a087f006f1c63f8a2444cb2627d3c16f521721d2':
    fail('the public client revision differs from the selected release')
client_family = next(component for component in provenance['components'] if component['id'] == 'dicom-swift')
if client_family['selected_pin'] != client_pin:
    fail('delivered public client provenance differs from the actual host pin')
# SwiftNIO and its packages resolve in the same lock for the web servers.
nio_identities = ('swift-nio', 'swift-nio-transport-services', 'swift-collections', 'swift-atomics')
resolved_only = [pin for pin in package_lock['pins']
                 if pin['identity'] not in ('dicom-swift', 'swift-system') + nio_identities]
if client_family['resolved_only_dependencies'] != resolved_only:
    fail('optional resolution was conflated with selected package products')
spec = importlib.util.spec_from_file_location('release_metadata', root / 'script/release-metadata.py')
release_metadata = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release_metadata)
notice_files = {str(Path('Binaries') / bundled): source
                for source, bundled in release_metadata.PACKAGE_NOTICE_PATHS.items()}
if client_family['package_notice_files'] != notice_files:
    fail('delivered client notices differ from the effective release selection')
objects = release_metadata.project_objects(root)
host_target = next(item for item in objects.values() if item.get('isa') == 'PBXNativeTarget' and item.get('name') == 'Horos')
# The internal modules (a local package in this tree) are not third-party products.
def linked_products(url):
    return sorted(objects[ref]['productName'] for ref in host_target['packageProductDependencies']
                  if objects[objects[ref]['package']].get('repositoryURL') == url)
products = linked_products(client_pin['location'])
if client_family['direct_products'] != products or client_family['transitive_products'] != ['DicomCodecs', 'DicomData', 'DicomObjects']:
    fail('delivered client product scope differs from the Horos target selection')
# SwiftNIO: the delivered provenance is the actual lock and target selection,
# and its notices are the packages' own texts.
nio = next(component for component in provenance['components'] if component['id'] == 'swift-nio')
pins_by_identity = {pin['identity']: pin for pin in package_lock['pins']}
if nio['selected_pins'] != [pins_by_identity[identity] for identity in nio_identities]:
    fail('delivered SwiftNIO provenance differs from the actual host pins')
if nio['resolved_only_dependencies'] != [pins_by_identity['swift-system']]:
    fail('SwiftNIO resolution was conflated with linked products')
nio_products = sorted(product for pin in nio['selected_pins'] for product in linked_products(pin['location']))
if nio['direct_products'] != nio_products:
    fail('delivered SwiftNIO product scope differs from the Horos target selection')
requirements = {item['repositoryURL']: item['requirement'] for item in objects.values()
                if item.get('isa') == 'XCRemoteSwiftPackageReference'}
for pin in nio['selected_pins']:
    requirement = requirements.get(pin['location'])
    if requirement is not None and requirement != {'kind': 'exactVersion', 'version': pin['state']['version']}:
        fail('a SwiftNIO package is not pinned to its exact locked version: ' + pin['identity'])
for bundled, original in nio['package_notice_files'].items():
    text = (root / bundled).read_text(encoding='utf-8')
    if 'Apache License' not in text and 'The SwiftNIO Project' not in text:
        fail('a bundled SwiftNIO notice is not the package text: ' + original)
    checkout = root / 'build/SourcePackages/checkouts' / original
    if checkout.is_file() and checkout.read_bytes() != (root / bundled).read_bytes():
        fail('a bundled SwiftNIO notice differs from the pinned checkout: ' + original)
public_provenance = json.loads((root / 'Binaries/Splash/ThirdParty/DICOMSwift/DistributionProvenance.json').read_text())
materials = {item['id']: item for item in public_provenance['materials']}
dictionary_origins = {item['id'] for item in public_provenance['embeddedOrigins']
                      if any(path.startswith('Sources/DicomData/Resources/') for path in item.get('destinationPatterns', []))}
if set(client_family['dictionary_origin_ids']) != dictionary_origins:
    fail('generated dictionary data lost its separate original origins')
for identifier, bundled in {
    'pydicom/LICENSE': 'pydicom/LICENSE', 'DCMTK/COPYRIGHT': 'DCMTK/COPYRIGHT',
    'GDCM/Copyright.txt': 'GDCM/Copyright.txt',
    'GDCM/Source/DataDictionary/COPYRIGHT.dicom3tools': 'GDCM/COPYRIGHT.dicom3tools',
}.items():
    path = root / 'Binaries/Splash/ThirdParty/DICOMSwift' / bundled
    if hashlib.sha256(path.read_bytes()).hexdigest() != materials[identifier]['sha256']:
        fail('public generated-dictionary material does not match its provenance: ' + identifier)
# DicomJPEGXLCodec compiles the vendored JPEG XL core: every origin of that core
# is named, and each of its materials ships byte for byte with the app.
third_party_index = (root / 'Binaries/Splash/ThirdParty/licenses.html').read_text(encoding='utf-8')
# The sources of the linked modules that are ports of another project name it, and its license ships byte for byte.
linked_sources = tuple(f'Sources/{product}/' for product in client_family['direct_products'] + client_family['transitive_products'])
port_origins = [item for item in public_provenance['embeddedOrigins'] if item['id'] not in dictionary_origins
                and any(path.startswith(linked_sources) for path in item.get('destinationPatterns', []))]
if set(client_family['port_origin_ids']) != {item['id'] for item in port_origins}:
    fail('the ports in the linked modules lost one of their original origins')
for identifier in sorted({material for item in port_origins for material in item['materials']}):
    bundled = materials[identifier]['path'].removeprefix('ThirdPartyLicenses/')
    path = root / 'Binaries/Splash/ThirdParty/DICOMSwift' / bundled
    if not path.is_file() or hashlib.sha256(path.read_bytes()).hexdigest() != materials[identifier]['sha256']:
        fail('the license of a port is missing or differs from its provenance: ' + identifier)
    if 'href="DICOMSwift/' + bundled + '"' not in third_party_index:
        fail('the license of a port has no link in the third-party index: ' + identifier)
codec_origins = [item for item in public_provenance['embeddedOrigins']
                 if any(path.startswith('Sources/DicomJPEGXL/') for path in item.get('destinationPatterns', []))]
if 'DicomJPEGXLCodec' in client_family['direct_products']:
    if set(client_family['codec_origin_ids']) != {item['id'] for item in codec_origins}:
        fail('the JPEG XL core lost one of its original origins')
    for identifier in sorted({material for item in codec_origins for material in item['materials']}):
        bundled = materials[identifier]['path'].removeprefix('ThirdPartyLicenses/')
        path = root / 'Binaries/Splash/ThirdParty/DICOMSwift' / bundled
        if not path.is_file() or hashlib.sha256(path.read_bytes()).hexdigest() != materials[identifier]['sha256']:
            fail('a JPEG XL core material is missing or differs from its provenance: ' + identifier)
        if 'href="DICOMSwift/' + bundled + '"' not in third_party_index:
            fail('a JPEG XL core material has no link in the third-party index: ' + identifier)

code = r'''
import Foundation

precondition(LicenseAttribution.donorRevision == "23722fb552d96fa2d60c7f58a6d4ac2c27950f86")
precondition(LicenseAttribution.donorAuthor == "Yves Starreveld")
precondition(LicenseAttribution.catalogID == "L368")
precondition(LicenseAttribution.originLicenseSHA256 == "d885acd3300b5464fe5e6774610b35fb2d83192f272be3325d69b89d2d666f38")
precondition(LicenseAttribution.originCopyingLesserSHA256 == "c9f740e3eddbb3a01de0d3924a9afd17782567e20c28e55d0e2436376b5c9000")
precondition(!LicenseAttribution.treatsAllComponentsAsLGPL())

let components = LicenseAttribution.components()
let ids = Set(components.map(\.identifier))
for needed in ["fork", "horos", "osirix", "donor", "dcmtk", "itk", "vtk",
               "openjpeg", "openssl", "charls", "dicom-swift", "horoscloud", "weights",
               "cocoa-http-server", "dicom3tools", "weasis", "kfsplitview", "swift-nio"] {
    precondition(ids.contains(needed), "missing \(needed)")
}
precondition(!ids.contains("feedback-reporter"), "the removed FeedbackReporter is listed")

let plugins = components.first { $0.identifier == "isix-plugins" }!
precondition(plugins.incorporated && plugins.license == "MIT" && plugins.origin == "adapted-source")
precondition(plugins.sourcePath == "Binaries/Splash/ThirdParty/IsiXPlugins/LICENSE.txt")
for name in ["Oleksandr Berezovskyi", "DicomFix", "MSK Measure", "CaseAnon", "CineRender", "PerfMap"] {
    precondition(plugins.name.contains(name) && LicenseAttribution.aboutCreditsHTML().contains(name))
}
precondition(LicenseAttribution.requiredThirdPartyResourceNames.contains("IsiXPlugins/LICENSE.txt"))
precondition(LicenseAttribution.requiredThirdPartyResourceNames.contains("Rendered/IsiXPlugins/LICENSE.txt.html"))

let split = components.first { $0.identifier == "kfsplitview" }!
precondition(split.origin == "independent-implementation" && split.incorporated)
precondition(split.license.contains("historical CC BY-NC 1.0"))
precondition(split.distributionNote.contains("Ken Ferry") && split.distributionNote.contains("Kirk Baker") && split.distributionNote.contains("John Pannell"))

precondition(!ids.contains("gdcm"), "the retired GDCM runtime is listed")
let vtk = components.first { $0.identifier == "vtk" }!
precondition(vtk.sourcePath == "Horos/Scripts/external-sources.json")
precondition(vtk.origin == "upstream release archive")
precondition(vtk.distributionNote.contains("binary adaptation record"))
let selectedData = components.first { $0.identifier == "selected-anonymization-data" }!
precondition(selectedData.license == "BSD-3-Clause" && selectedData.incorporated)
precondition(selectedData.origin == "derived-dictionary-data")
precondition(selectedData.sourcePath == "Binaries/Splash/ThirdParty/Compatibility/SelectedAnonymizationCatalog-Copyright.txt")
precondition(LicenseAttribution.requiredThirdPartyResourceNames.contains("Compatibility/SelectedAnonymizationCatalog-Copyright.txt"))

precondition(!ids.contains("grok"), "Grok is listed, but nothing links it")
let openssl = components.first { $0.identifier == "openssl" }!
precondition(openssl.license == "Apache-2.0")
precondition(openssl.sourcePath == "Horos/Scripts/external-sources.json")
precondition(openssl.origin == "upstream release archive")
precondition(openssl.distributionNote.contains("CompiledSources/OpenSSL") && openssl.distributionNote.contains("Splash/OpenSSL-LICENSE.txt"))
let dcmtk = components.first { $0.identifier == "dcmtk" }!
precondition(dcmtk.license == "BSD-style (OFFIS)" && dcmtk.incorporated)
precondition(dcmtk.sourcePath == "Horos/Scripts/external-sources.json")
precondition(dcmtk.origin == "upstream archive")
precondition(dcmtk.distributionNote.contains("CompiledSources/DCMTK") && dcmtk.distributionNote.contains("Native/DCMTK/COPYRIGHT"))
// CharLS reaches the app inside DCMTK's archive; its catalog source is the
// bundled copy of that notice, which the repository versions.
let charls = components.first { $0.identifier == "charls" }!
precondition(charls.license == "BSD-3-Clause" && charls.incorporated)
precondition(charls.sourcePath == "Binaries/Splash/ThirdParty/Native/DCMTK/dcmjpls/docs/License.txt")
precondition(FileManager.default.fileExists(atPath: repositoryRoot + "/" + charls.sourcePath))
precondition(FileManager.default.fileExists(atPath: repositoryRoot + "/" + dcmtk.sourcePath))

let dicomSwift = components.first { $0.identifier == "dicom-swift" }!
precondition(dicomSwift.license == "Apache-2.0" && dicomSwift.incorporated)
precondition(dicomSwift.sourcePath == "Binaries/Splash/DICOM-Swift-LICENSE.txt")
precondition(dicomSwift.origin == "remote-package")
precondition(dicomSwift.distributionNote.contains("5.0.0") && dicomSwift.distributionNote.contains("a087f006f1c63f8a2444cb2627d3c16f521721d2"))
precondition(!dicomSwift.distributionNote.contains("Horos/Sources/DICOM-Swift"))

let nio = components.first { $0.identifier == "swift-nio" }!
precondition(nio.license == "Apache-2.0" && nio.incorporated && nio.origin == "remote-package")
precondition(nio.sourcePath == "Binaries/Splash/ThirdParty/SwiftNIO/swift-nio/LICENSE.txt")
precondition(nio.distributionNote.contains("2.105.0") && nio.distributionNote.contains("NOTICE"))
precondition(LicenseAttribution.requiredThirdPartyResourceNames.contains("SwiftNIO/swift-nio/NOTICE.txt"))

let fork = components.first { $0.identifier == "fork" }!
precondition(fork.incorporated && fork.license == "LGPLv3" && fork.origin == "fork")
precondition(LicenseAttribution.creditsForkAuthor(in: forkLicense))
precondition(LicenseAttribution.creditsForkAuthor(in: LicenseAttribution.aboutCreditsHTML()))
precondition(!LicenseAttribution.aboutCreditsHTML().contains("published by the Horos Project"))
precondition(!LicenseAttribution.creditsForkAuthor(in: "Copyright Horos Project"))

let donor = components.first { $0.identifier == "donor" }!
precondition(donor.incorporated)
precondition(donor.sourcePath == "LICENSE")
precondition(donor.origin == "adapted-source")
precondition(donor.name.contains("Yves Starreveld"))

let cloud = components.first { $0.identifier == "horoscloud" }!
precondition(cloud.incorporated)
precondition(cloud.origin == "local-fork")

let weights = components.first { $0.identifier == "weights" }!
precondition(!weights.incorporated)

precondition(LicenseAttribution.preservesPurviewNotice(in: forkLicense))
precondition(LicenseAttribution.creditsDonor(in: forkLicense))
precondition(!LicenseAttribution.isBlindOriginReplacement(originLicense: "Copyright Horos Project",
                                                        workbenchLicense: forkLicense))
precondition(LicenseAttribution.isBlindOriginReplacement(originLicense: forkLicense,
                                                       workbenchLicense: forkLicense))
precondition(LicenseAttribution.creditsDonor(in: LicenseAttribution.aboutCreditsHTML()))
precondition(donor.license == "LGPLv3" && donor.sourcePath == "LICENSE")
precondition(LicenseAttribution.snapshotDirectory == "docs/third-party/donor-horos-23722fb552d96fa2d60c7f58a6d4ac2c27950f86")
precondition(!LicenseAttribution.aboutCreditsHTML().contains("License texts from that revision are versioned"))
precondition(!components.contains { $0.sourcePath.hasPrefix("docs/") })
precondition(LicenseAttribution.materialQuestions().count >= 3)

let package = URL(fileURLWithPath: packageRoot)
precondition(LicenseAttribution.missingNotices(inDirectory: package).isEmpty)
// Every required resource is a real omission, even without internal audit files.
let required = LicenseAttribution.requiredRootResourceNames
    + LicenseAttribution.requiredSplashResourceNames.map { "Splash/\($0)" }
    + LicenseAttribution.requiredThirdPartyResourceNames.map { "Splash/ThirdParty/\($0)" }
for name in required {
    let file = package.appendingPathComponent(name)
    let saved = try Data(contentsOf: file)
    try FileManager.default.removeItem(at: file)
    precondition(LicenseAttribution.missingNotices(inDirectory: package) == [name])
    try Data().write(to: file)
    precondition(LicenseAttribution.missingNotices(inDirectory: package) == [name])
    try saved.write(to: file)
}
// A transitive notice is required through its real index link, too.
let transitive = package.appendingPathComponent("Splash/ThirdParty/Native/VTK/ThirdParty/freetype/vtkfreetype/docs/FTL.TXT")
let transitiveData = try Data(contentsOf: transitive)
try FileManager.default.removeItem(at: transitive)
precondition(LicenseAttribution.missingNotices(inDirectory: package).contains("Splash/ThirdParty/Native/VTK/ThirdParty/freetype/vtkfreetype/docs/FTL.TXT"))
try transitiveData.write(to: transitive)


let incomplete = URL(fileURLWithPath: incompleteRoot)
precondition(LicenseAttribution.missingNotices(inDirectory: incomplete).contains("NOTICE"))
precondition(LicenseAttribution.missingNotices(inDirectory: incomplete).contains("Splash/licenses.html"))
precondition(LicenseAttribution.missingNotices(inDirectory: incomplete).contains("Splash/OpenSSL-LICENSE.txt"))
precondition(LicenseAttribution.missingNotices(inDirectory: incomplete).contains("Splash/DICOM-Swift-LICENSE.txt"))

print("PASS: license catalog, Purview, donor credit, distinct component terms, bundle notices")
'''

with tempfile.TemporaryDirectory(prefix='horos-license-') as d:
    package = Path(d) / 'Resources'
    (package / 'Splash').mkdir(parents=True)
    for name in ('LICENSE', 'COPYING.LESSER', 'COPYING', 'NOTICE'):
        (package / name).write_bytes((root / name).read_bytes())
    (package / 'Splash/about.html').write_bytes((root / 'Binaries/Splash/about.html').read_bytes())
    (package / 'Splash/licenses.html').write_bytes((root / 'Binaries/Splash/licenses.html').read_bytes())
    (package / 'Splash/OpenSSL-LICENSE.txt').write_bytes((root / 'Binaries/Splash/OpenSSL-LICENSE.txt').read_bytes())
    (package / 'Splash/DICOM-Swift-LICENSE.txt').write_bytes((root / 'Binaries/Splash/DICOM-Swift-LICENSE.txt').read_bytes())
    shutil.copytree(root / 'Binaries/Splash/ThirdParty', package / 'Splash/ThirdParty')
    incomplete = Path(d) / 'Incomplete'
    (incomplete / 'Splash').mkdir(parents=True)
    (incomplete / 'LICENSE').write_bytes((root / 'LICENSE').read_bytes())
    (incomplete / 'COPYING.LESSER').write_bytes((root / 'COPYING.LESSER').read_bytes())
    (incomplete / 'Splash/about.html').write_bytes((root / 'Binaries/Splash/about.html').read_bytes())

    swift = Path(d) / 'main.swift'
    swift.write_text(
        'let forkLicense = """\n%s\n"""\n'
        'let packageRoot = "%s"\n'
        'let incompleteRoot = "%s"\n'
        'let repositoryRoot = "%s"\n'
        '%s' % (
            fork_license.replace('\\', '\\\\'),
            str(package),
            str(incomplete),
            str(root),
            code,
        )
    )
    subprocess.run([
        'xcrun', 'swiftc',
        str(root / 'Horos/Sources/LicenseAttribution.swift'),
        str(swift), '-o', str(Path(d) / 'test'),
    ], check=True)
    subprocess.run([str(Path(d) / 'test')], check=True)

print('PASS: unchanged LGPL/GPL texts, consolidated LICENSE, credits, catalog L368, the author in %d Swift headers, DICOM-Swift public pin, licenses and dictionary provenance' % len(swift_files))
