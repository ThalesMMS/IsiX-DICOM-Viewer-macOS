#!/usr/bin/env python3
"""The factory settings are the ones +[DefaultsOsiriX getDefaults] registered.

The defaults the application registers beneath the user's preferences, and the
ones the Decompress helper starts from, moved from DefaultsOsiriX.m to the
IsiXPreferences module (DefaultPreferences). This builds both and compares the
dictionaries they return as XML property lists, so a string, an integer, a
float and a boolean are told apart and every nested table is compared:

* the application (OSIRIX_VIEWER), direct and Mac App Store (MACAPPSTORE);
* the helper (OSIRIX_LIGHT and DECOMPRESS_APP, as Decompress/prefix.pch).

The reference is DefaultsOsiriX.m of the last revision that has it, compiled
with clang as Xcode compiled it (manual retain and release), with stand-ins for
the headers it imports: the constants it read from them are taken from the same
revision. Both probes run beside copies of the application's colour tables and
default annotations, which they look up in their main bundle. The reference has
a super-sampling above the default in its argument domain, as it writes the
default over a lower one. A key the application dropped on purpose
since that revision (DROPPED, with its reason) is taken out of the reference,
and one it added since (ADDED, with its reason) out of what it registers,
whatever the type it is registered with: text, a Boolean, an integer or a real
number. Each key of ADDED must be registered once, as one of those, by the
application: one that is not there, or that holds a list or a table, fails
here by its name instead of as a difference in the comparison. A key whose
registered value the application changed on purpose (CHANGED, with the new
value and its reason) is compared with that value.

    python3 tests/test-default-preferences-equivalence.py [--reference REV]
"""
import argparse
import difflib
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the tools it runs
import history_reference  # noqa: E402
import isix_modules  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
SOURCE = 'Horos/Sources/DefaultsOsiriX.m'
VARIANTS = [('application', ['-DOSIRIX_VIEWER'], 'true', 'false'),
            ('application, App Store', ['-DOSIRIX_VIEWER', '-DMACAPPSTORE'], 'true', 'true'),
            ('Decompress helper', ['-DOSIRIX_LIGHT', '-DDECOMPRESS_APP'], 'false', 'false')]
REFERENCE_ARGUMENTS = ['-superSampling', '9']
# Keys DefaultsOsiriX.m registered that the application dropped on purpose
# since, with the reason. They are taken out of the reference before comparing.
DROPPED = {
    'displayCobbAngle': 'the old toolbar switch was retired and cannot opt a user into length comparisons',
    'PreciseMouseForMeasuringAndZoom': 'measurement and zoom sensitivity have separate switches',
    'dontDeleteStudiesIfInAlbum': 'the automatic cleanup never read it: studies in an album are always kept',
    'SeriesListIdentificationMode': 'the series are identified in one way now: the study by its colour, the series by its number',
}

# Keys the application registers that DefaultsOsiriX.m never had, with the
# feature that added them. They are taken out of what it registers before comparing.
# SCALAR is what one of them may be registered as.
SCALAR = r'(?:<string>[^<]*</string>|<string/>|<(?:true|false)/>|<integer>-?\d+</integer>|<real>[^<]*</real>)'
ADDED = {
    'ROILengthAngles': 'the independent choice to compare length measurements with the first line',
    'PreciseMouseForMeasuring': 'reduced mouse sensitivity while measuring',
    'PreciseMouseForZoom': 'reduced mouse sensitivity while zooming',
    'SendRetryOnFailure': 'retry files that failed to arrive from the Send sheet',
    'studyListNameIcon': 'the optional unread marker in the study list',
    'ModalityWorklistRefreshMinutes': 'the Modality Worklist window, which that revision did not have',
    'ArchiveExpansionLimitMegabytes': 'the most megabytes one import expands out of ZIP archives, a limit made since',
    'ArchiveExpansionLimitFiles': 'the most files one import expands out of ZIP archives, a limit made since',
    'ArchiveExpansionLimitNesting': 'how many archives a ZIP archive being imported may be inside of, a limit made since',
    'XMLRPCRetrieveOpenWaitSeconds': 'the seconds an XML-RPC retrieve waits for the first images before it gives up opening the study, made since',
    'FirstClickOnlyActivatesViewer': 'the choice of whether the click that activates a viewer also uses the tool, made since',
    'TwoClickLengthMeasurement': 'the choice of whether a click of the Length tool places an end of a measure, made since',
    'CommandShiftHidesROILabels': 'the choice of whether Command-Shift held hides the labels of the measures, made since',
    'SyntheticDWIBValue': 'the b-value the last synthetic diffusion-weighted image was asked at, an export made since',
    'PatientNameAnyWordOrder': 'the choice of whether a patient name is found whatever the order of its words, made since',
    'InvertsDocumentPagesInDarkMode': 'the choice of whether PDF pages and rendered structured reports are shown inverted in Dark Mode, made since',
    'PreviousExamReference': 'the choice of what a previous exam is compared with, the database or the open viewers, made since',
    'PreviousExamColoursLoneWindow': 'the choice of whether a viewer alone on screen has the colours of a previous exam, made since',
    'ListenerQueryScope': 'whose queries and retrieves the DICOM listener answers, a choice made since; that revision answered any address',
    'LinkSchemeSupport': 'the switch of the isix://, horos:// and osirix:// links, which that revision turned on with the XML-RPC server',
}

# Keys whose registered value the application changed on purpose since, with
# the value it registers now and the reason. The reference is given that value.
CHANGED = {
    'checkForUpdatesPlugins': ('1', 'check for updates in the plugin catalog by default'),
    'LAST_3D_PRESET': ('Soft Tissue CT', 'the name of the group of presets, which that revision misspelt'),
    'httpXMLRPCServerAccessScope': ('0', 'the XML-RPC server answers this Mac only until told otherwise; it answered any address'),
}

parser = argparse.ArgumentParser()
parser.add_argument('--reference', help='revision whose DefaultsOsiriX.m is the reference')
arguments = parser.parse_args()


def exists(revision, path):
    return subprocess.run(['git', '-C', str(ROOT), 'cat-file', '-e', f'{revision}:{path}'],
                          capture_output=True).returncode == 0


reference = arguments.reference or history_reference.before_removal(SOURCE) or ('HEAD' if exists('HEAD', SOURCE) else None)
if reference is None:
    print('skipped: no revision of this history has DefaultsOsiriX.m', file=sys.stderr)
    raise SystemExit(2)


def text(path):
    return history_reference.show(reference, path).decode('latin1')


def constant(path, name):
    match = re.search(r'\b%s\s*=\s*@"([^"]*)"' % re.escape(name), text(path))
    if not match:
        raise SystemExit(f'FAIL: {name} not found in {path} at {reference}')
    return match.group(1)


KEYS = ['OsirixWebPortalEnabledDefaultsKey', 'OsirixWebPortalPortNumberDefaultsKey', 'OsirixWadoServiceEnabledDefaultsKey',
        'OsirixWebPortalUsesWeasisDefaultsKey', 'OsirixWebPortalPrefersFlashDefaultsKey']
syncro = re.search(r'syncroRatio\s*=\s*(\d+)', text('Horos/Sources/DCMView.h')).group(1)
STUBS = {
    'PluginManager.h': f'enum {{ syncroRatio = {syncro} }};\n',
    'DCMNetServiceDelegate.h': '',
    'NSUserDefaults+OsiriX.h': '#import <Foundation/Foundation.h>\n'
                               + ''.join(f'extern NSString* const {key};\n' for key in KEYS),
    'DCMAbstractSyntaxUID.h': '#import <Foundation/Foundation.h>\n'
                              '@interface DCMAbstractSyntaxUID : NSObject\n+ (NSString*) MRSpectroscopyStorage;\n@end\n',
}
STANDINS = ('#import "NSUserDefaults+OsiriX.h"\n#import "DCMAbstractSyntaxUID.h"\n'
            + ''.join(f'NSString* const {key} = @"{constant("Horos/Sources/NSUserDefaults+OsiriX.mm", key)}";\n' for key in KEYS)
            + '@implementation DCMAbstractSyntaxUID\n+ (NSString*) MRSpectroscopyStorage { return @"%s"; }\n@end\n'
            % constant('DCM Framework/DCMAbstractSyntaxUID.m', 'MRSpectroscopyStorage'))
OBJC_DUMP = r'''
#import <Foundation/Foundation.h>
#import "DefaultsOsiriX.h"
int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSData *xml = [NSPropertyListSerialization dataWithPropertyList: [DefaultsOsiriX getDefaults]
                                                                 format: NSPropertyListXMLFormat_v1_0 options: 0 error: NULL];
        fwrite(xml.bytes, 1, xml.length, stdout);
    }
    return 0;
}
'''
SWIFT_DUMP = r'''
import Foundation
import IsiXPreferences
let values = DefaultPreferences.defaults(forViewer: CommandLine.arguments[1] == "true", appStore: CommandLine.arguments[2] == "true")
let xml = try! PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
FileHandle.standardOutput.write(xml)
'''


def run(command, cwd):
    result = subprocess.run(command, capture_output=True, text=True, cwd=cwd, timeout=60)
    if result.returncode:
        sys.stderr.write(result.stderr[-4000:])
        raise SystemExit(f'FAIL: {command[0]} exited {result.returncode}')
    return result.stdout


def compile_checked(command):
    result = subprocess.run(command, capture_output=True, text=True)
    if result.returncode:
        sys.stderr.write(result.stderr[-6000:])
        raise SystemExit('FAIL: a probe does not compile')


with tempfile.TemporaryDirectory(prefix='horos-default-preferences-') as name:
    work = Path(name)
    old = work / 'old'
    old.mkdir()
    for path in (SOURCE, 'Horos/Sources/DefaultsOsiriX.h', 'Horos/Sources/options.h', 'Horos/Sources/url.h'):
        (old / Path(path).name).write_bytes(history_reference.show(reference, path))
    for header, content in STUBS.items():
        (old / header).write_text(content)
    (old / 'standins.m').write_text(STANDINS)
    (old / 'dump.m').write_text(OBJC_DUMP)

    # The resources the defaults look up in the main bundle: an unbundled
    # executable's is the folder it is in.
    bin = work / 'bin'
    bin.mkdir()
    for plist in (ROOT / 'Horos/Resources/CLUTs').glob('*.plist'):
        shutil.copy(plist, bin / plist.name)
    shutil.copy(ROOT / 'Horos/Resources/AnnotationsDefault.plist', bin / 'AnnotationsDefault.plist')

    frameworks = ['-framework', 'Foundation', '-framework', 'AppKit', '-framework', 'AVFoundation', '-framework', 'Metal',
                  '-framework', 'CoreGraphics', '-framework', 'IOKit']
    references = {}
    for label, flags, viewer, store in VARIANTS:
        probe = bin / ('reference-' + re.sub(r'\W+', '-', label))
        compile_checked(['xcrun', 'clang', '-fno-objc-arc', '-w', '-I', str(old), *flags, str(old / 'DefaultsOsiriX.m'),
                         str(old / 'standins.m'), str(old / 'dump.m'), *frameworks, '-o', str(probe)])
        reference_xml = run([str(probe), *REFERENCE_ARGUMENTS], bin)
        for key in DROPPED:
            reference_xml = re.sub(r'\n\t<key>%s</key>\n\t%s(?=\n)' % (re.escape(key), SCALAR), '', reference_xml)
        for key, (value, _) in CHANGED.items():
            reference_xml, count = re.subn(r'(\n\t<key>%s</key>\n\t<string>)[^<]*(</string>)' % re.escape(key),
                                           lambda match: match[1] + value + match[2], reference_xml)
            if count != 1:
                sys.exit(f'FAIL: {key} is not a string the reference registers once')
        references[label] = reference_xml

    modules = work / 'modules'
    (work / 'dump.swift').write_text(SWIFT_DUMP)
    swift_probe = bin / 'current'
    compile_checked(['xcrun', 'swiftc', '-swift-version', '6', *isix_modules.module_flags('IsiXPreferences', modules),
                     str(work / 'dump.swift'), '-o', str(swift_probe)])

    # The filter of ADDED takes a key of each type out, and only that key.
    sample = ('<dict>\n\t<key>A</key>\n\t<integer>-3</integer>\n\t<key>B</key>\n\t<string>0</string>\n\t<key>C</key>\n\t<true/>'
              '\n\t<key>D</key>\n\t<real>0.5</real>\n\t<key>E</key>\n\t<string></string>\n\t<key>F</key>\n\t<integer>7</integer>\n</dict>')
    for key in 'ABCDE':
        sample, count = re.subn(r'\n\t<key>%s</key>\n\t%s(?=\n)' % (re.escape(key), SCALAR), '', sample)
        if count != 1:
            sys.exit(f'FAIL: the filter of the added keys does not take out the sample key {key}')
    if sample != '<dict>\n\t<key>F</key>\n\t<integer>7</integer>\n</dict>':
        sys.exit(f'FAIL: the filter of the added keys left {sample!r}')

    failed = False
    for label, flags, viewer, store in VARIANTS:
        current = run([str(swift_probe), viewer, store], bin)
        for key in ADDED:
            current, count = re.subn(r'\n\t<key>%s</key>\n\t%s(?=\n)' % (re.escape(key), SCALAR), '', current)
            if count != 1 and label.startswith('application'):
                failed = True
                print(f'FAIL: {key}, a key added since, is not registered once as text, a Boolean or a number in the {label} defaults')
        expected = references[label]
        keys = expected.count('\n\t<key>')
        if current != expected:
            failed = True
            diff = difflib.unified_diff(expected.splitlines(), current.splitlines(), 'DefaultsOsiriX.m', 'IsiXPreferences',
                                        lineterm='', n=2)
            print('\n'.join(list(diff)[:80]))
            print(f'FAIL: the {label} defaults differ from DefaultsOsiriX.m at {reference[:12]}')
        else:
            print(f'PASS: the {label} defaults ({keys} keys, {len(expected)} bytes of property list) '
                  f'match DefaultsOsiriX.m at {reference[:12]}')
        if label == 'application' and ('<key>CLUT</key>' not in expected or '<key>NIH</key>' not in expected):
            failed = True
            print('FAIL: the colour tables were not found beside the probes; the comparison proves too little')

raise SystemExit(1 if failed else 0)
