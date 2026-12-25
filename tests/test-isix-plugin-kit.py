#!/usr/bin/env python3
"""The version 1 plugin path, end to end, without the application.

IsiXPluginKit is compiled with library evolution, as the Xcode target builds
it, and exported as the SDK a plugin sees: the public .swiftinterface and the
binary, without the host's private interface. The example plugin of
Examples/IsiXPluginExample is built against that SDK by
tools/build-isix-example-plugin.py, and so are misbehaving probe plugins and
bundles the loader must refuse. A host harness then runs the application's
loading path - IsiXPluginLoading's inspection, the bundle load, entry
resolution and the kit's runtime - with a synthetic viewer standing in for the
application's (tests/fixtures/isix-plugin-kit/HostHarness.swift), and this
test checks what it reports:

- metadata and diagnostics: missing, zero, string and future API versions,
  unknown capabilities, an embedded copy of the kit, a former plugin renamed
  to .isixplugin, and the wrong architecture are refused before any of their
  code is mapped;
- entry: the module-qualified Swift class resolves; an unqualified name, a
  class of another image and a class that does not adopt IsiXPlugin do not;
- lifecycle: activation registers commands and observations; a failing
  activation leaves nothing behind; deactivation cancels tasks and removes
  observations and commands, and nothing is delivered afterwards;
- commands and tasks: a suggested keyboard shortcut reaches the host with its
  command, needs its capability and a key of one character; the host is told
  when a task starts and when it ends, reads its progress as a bar that fills
  or one with no known end, and its cancel reaches the operation;
- the API: geometry, pixels copied and measured off the main actor, ROIs
  created and measured, a commit and the refusal of a stale one, events,
  capabilities enforced, a viewer handle and a snapshot used after the viewer
  closed; input handlers asked for their kinds only and taking events, an
  overlay drawing in the image's pixels in a graphics state of its own, both
  gone once their token is invalidated or the plugin deactivated; the same
  overlay and input on a viewer the plugin opened through the database;
- the events of the database: a batch of images, and a study that stopped
  arriving, told only with its capability;
- ROIs many at a time: made all or none, named by a query, changed and
  removed together, told to the host once and drawn once; their comment,
  group, lock and hidden state; the identifier that finds a ROI again; text
  and angle ROIs; the same answers from a host that predates the calls, one
  ROI at a time; each addition refused without its capability;
- mask layers: a label volume laid over the viewer's series, its labels and
  opacity checked, one label hidden by an update that gives it alone, voxels
  replaced by slices, four layers at most, a removed layer not found again;
  refused by a host that predates the calls and without the capability;
- segmentation series: a layer saved as a label map and as BINARY through
  a fake database, listed and laid again with the same voxels; refused by a
  host that predates the calls and without the capability;
- volumes: a phase read as one block off the main actor equals its images
  read one by one, with their geometry and attributes; the statistics of
  rectangles over the volume equal their 2D statistics combined, a pixel
  inside two of them counted once, with the volume of their voxels; those of
  a mask label equal the volume's voxels under it; a segmentation series
  read with what overlap left out; a host that predates the calls copies the
  images one at a time and measures nothing; each refused without the
  capability;
- results of a task: a mask, ROIs and a derived series given with the geometry
  of the images they were computed from are made while the images lie there,
  whatever slice interval was measured since, and refused as stale, with
  nothing made, once the stack was turned end for end; without the geometry
  they are made as before, and with it refused without the capability; a
  derived series carries the unit declared, none by default, and needs a
  capability to declare one;
- the network in a task: cancelling the task stops a send at its next file
  and throws CancellationError, a send called after the cancellation sends
  nothing, one left alone answers what it sent, and a cancelled query returns
  while the node has not answered;
- the same for x86_64 under Rosetta, when Rosetta is installed.
"""
from pathlib import Path
import importlib.util
import json
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from isix_modules import build_module  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / 'tests' / 'fixtures' / 'isix-plugin-kit'
failures = []


def load_tool(name, file):
    spec = importlib.util.spec_from_file_location(name, ROOT / 'tools' / file)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def check(condition, message):
    if not condition:
        failures.append(message)


def rosetta_available():
    return subprocess.run(['arch', '-x86_64', '/usr/bin/true'], capture_output=True).returncode == 0


if shutil.which('xcrun') is None:
    sys.stderr.write('needs xcrun (Xcode command line tools)\n')
    sys.exit(2)

exporter = load_tool('exporter', 'export-isix-plugin-kit.py')
builder = load_tool('builder', 'build-isix-example-plugin.py')


def build_refused(sdk, folder, arch, other_arch):
    """Bundles the loader must refuse, by file name."""
    bundles = []

    def example(name, **changes):
        bundles.append(builder.build(sdk, folder, arch, name=name, module='Refused' + name, **changes))

    example('NoVersion', info_changes={'IsiXPluginAPIVersion': None})
    example('ZeroVersion', info_changes={'IsiXPluginAPIVersion': 0})
    example('StringVersion', info_changes={'IsiXPluginAPIVersion': '1'})
    example('FutureVersion', info_changes={'IsiXPluginAPIVersion': 2})
    example('UnknownCapability', info_changes={'IsiXPluginCapabilities': ['viewer.read', 'network.dicom']})
    example('NoEntry', info_changes={'NSPrincipalClass': None})
    bundles.append(builder.build(sdk, folder, other_arch, name='OtherArchitecture', module='RefusedOtherArchitecture'))
    if arch == 'arm64':
        # macOS runs arm64 code only signed: refused before loading, with that reason.
        example('Unsigned')
        subprocess.run(['codesign', '--remove-signature', str(bundles[-1])], check=True)
    embedded = builder.build(sdk, folder, arch, name='EmbeddedKit', module='RefusedEmbeddedKit')
    shutil.copytree(sdk / 'IsiXPluginKit.framework', embedded / 'Contents/Frameworks/IsiXPluginKit.framework', symlinks=True)
    bundles.append(embedded)

    # A former plugin renamed to .isixplugin: former keys, a former SDK
    # linked, no API version, not linked against the kit.
    legacy_sdk = folder / 'legacy-sdk'
    horos = legacy_sdk / 'Horos.framework' / 'Versions' / 'A'
    horos.mkdir(parents=True)
    (folder / 'Horos.swift').write_text('public func horosLegacySymbol() -> Int { 1 }\n')
    subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-module-name', 'Horos', '-emit-library',
                    '-target', f'{arch}-apple-macos15.0', '-Xlinker', '-install_name', '-Xlinker',
                    '@executable_path/../Frameworks/Horos.framework/Versions/A/Horos',
                    '-o', str(horos / 'Horos'), str(folder / 'Horos.swift')], check=True, cwd=folder)
    (legacy_sdk / 'Horos.framework' / 'Horos').symlink_to('Versions/A/Horos')
    (folder / 'Legacy.swift').write_text('import Foundation\n@objc(LegacyFilter) public final class LegacyFilter: NSObject {}\n')
    legacy = builder.build(sdk, folder, arch, name='LegacyRenamed', module='LegacyRenamed', link_kit=False,
                           sources=[folder / 'Legacy.swift'],
                           info_changes={'IsiXPluginAPIVersion': None, 'IsiXPluginCapabilities': None,
                                         'NSPrincipalClass': 'LegacyFilter', 'pluginType': 'imageFilter',
                                         'MenuTitles': ['Run']},
                           extra=['-F', str(legacy_sdk), '-Xlinker', '-needed_framework', '-Xlinker', 'Horos'])
    bundles.append(legacy)
    return bundles


mpr_only = '--mpr' in sys.argv[1:]


def scenario(arch, work, host_kit, sdk):
    folder = work / arch
    folder.mkdir()
    other = 'x86_64' if arch == 'arm64' else 'arm64'
    example = "--mpr" if mpr_only else builder.build(sdk, folder, arch)
    probe = builder.build(sdk, folder, arch, name='ProbePlugins', module='ProbePlugins',
                          sources=[FIXTURES / 'ProbePlugins.swift'],
                          info_changes={'CFBundleIdentifier': 'org.isix.plugin-probe',
                                        'NSPrincipalClass': 'ProbePlugins.ObserverPlugin',
                                        'IsiXPluginCapabilities': ['viewer.read', 'roi']})
    refused = [] if mpr_only else build_refused(sdk, folder, arch, other)

    loading = folder / 'loading'
    build_module('IsiXPluginLoading', loading, extra=['-target', f'{arch}-apple-macos15.0'])
    harness = folder / 'HostHarness'
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-target', f'{arch}-apple-macos15.0',
                    '-F', str(host_kit), '-framework', 'IsiXPluginKit', '-Xlinker', '-rpath', '-Xlinker', str(host_kit),
                    '-I', str(loading), '-L', str(loading), '-lIsiXPluginLoading',
                    '-o', str(harness), str(FIXTURES / 'HostHarness.swift')], check=True)
    command = [str(harness), str(example), str(probe), *map(str, refused)]
    if arch == 'x86_64':
        command = ['arch', '-x86_64', *command]
    run = subprocess.run(command, capture_output=True, text=True, timeout=120)
    if run.returncode != 0:
        failures.append(f'{arch}: harness exited {run.returncode}: {run.stderr[-2000:]}')
        return None
    return json.loads(run.stdout)


# What the probe's contract command answers, call by call.
ROI_CONTRACT = 'contract ' + '|'.join([
    'text 1 angle 3',                         # the two kinds, with one point and three
    'liver true true true',                   # comment, group, lock and hidden state of a draft
    'spleen true false false',                # changed by an update; no group again
    'contract-noted true',                    # found by its identifier, made again from its text
    'invalidROI("points") 0',                 # one draft refused: no ROI of the batch is left
    'contract-point@0,contract-label@1,contract-box@3 0',
    'contract-point,contract-label',          # by group
    'contract-angle,contract-box',            # of no group, by kind
    'contract-text,contract-angle,contract-noted,contract-box',  # by name, images and lock
    'contract-noted;',                        # by identifier; no ROI on a phase the series lacks
    '2 contract-point,contract-label',        # hidden together
    'invalidROI("Points and a kind are given to one ROI, with updateROI.")',
    '1 0',                                    # the locked ROI of the group removed; nobody by that name
    '5 left 0',
    'roiNotFound',
])
ROI_REFUSED = 'contract ' + '|'.join(['text 1 angle 3', 'capabilityNotDeclared(roi.attributes)', 'no ROI', 'no ROI']
                                     + ['capabilityNotDeclared(roi.batch)'] * 10 + ['no ROI'])


def roi_batch_lines(contract, batch, change, single='[12 notices, 6 redraws]'):
    return [f'{ROI_CONTRACT} {contract}', f'batch made 6 grouped 6 on 4 images {batch}', 'ids 1 found 1 [0 notices, 0 redraws]',
            f'hid 6 {change}', f'locked 6 {change}', f'removed 6 {change}', f'single made 6 {single}', f'removed 6 {change}']


ONCE, NOTHING = '[1 notices, 1 redraws]', '[0 notices, 0 redraws]'
ROI_BATCH = {
    'declared': {'lines': roi_batch_lines('[11 notices, 8 redraws]', ONCE, ONCE), 'left': []},
    'formerHost': {'lines': roi_batch_lines('[24 notices, 17 redraws]', '[12 notices, 6 redraws]', '[6 notices, 6 redraws]'), 'left': []},
    'undeclared': {'lines': [f'{ROI_REFUSED} [4 notices, 2 redraws]', f'batch: capabilityNotDeclared(roi.batch) {NOTHING}',
                             f'ids: capabilityNotDeclared(roi.identity) {NOTHING}', f'hide: capabilityNotDeclared(roi.batch) {NOTHING}',
                             f'lock: capabilityNotDeclared(roi.batch) {NOTHING}', f'remove: capabilityNotDeclared(roi.batch) {NOTHING}',
                             'single made 6 [12 notices, 6 redraws]', f'remove-single: capabilityNotDeclared(roi.batch) {NOTHING}'],
                   'left': ['contract-text', 'contract-angle'] + [f'probe-single-{index}' for index in range(6)]},
}

# What the mask probe's contract command answers, call by call, on the
# harness viewer of 8 x 6 pixels and 4 slices.
OPACITY_REFUSED = 'invalidValue("The opacity of the layer is not between 0 and 1.")'
MASK_CHECKED = [
    'invalidValue("Label 0 is outside 1...255; 0 is the background.")',
    'invalidValue("Label 256 is outside 1...255; 0 is the background.")',
    'invalidValue("Label 2 is given more than once.")',
    OPACITY_REFUSED,
]
MASK_CONTRACT = 'contract ' + '|'.join([
    'dimensionMismatch',                      # a volume whose bytes do not fill its grid
    'dimensionMismatch',                      # one slice short of the series
    *MASK_CHECKED,
    'phaseOutOfRange(1)',
    'contract [1, 2, 3] 2 0 0.5 true',        # labels in the order of their values, 16 bits
    'renamed 0.75 1:true:1.0,2:false:0.25,3:true:1.0',  # one label given: the others stay
    'false [1, 2, 3, 300]',                   # a label joins; the layer hidden
    OPACITY_REFUSED,
    'replaced',
    'dimensionMismatch',                      # 8 bits into a 16-bit layer
    'dimensionMismatch',                      # one slice of bytes for two
    'dimensionMismatch',                      # no slice
    'layer 2;layer 3;layer 4;invalidValue("A viewer holds at most 4 mask layers; remove one first.") '
    '["renamed", "layer 2", "layer 3", "layer 4"]',
    '3',
    'maskLayerNotFound', 'maskLayerNotFound', 'maskLayerNotFound',
    'removed 3 left 0',
]) + ' [11 redraws]'
NOT_SHOWN = 'hostFailure("This application cannot show masks for plugins.")'
MASK = {
    'declared': {'lines': [MASK_CONTRACT, 'laid Probe grid 8x6x4 bytes 1 labels 100 visible 99 hidden [7] layers 1 [2 redraws]',
                           'showed visible 100 [1 redraws]', 'removed 1 left 0 [1 redraws]'],
                 'voxels': [1, 89, 4]},
    'formerHost': {'lines': ['contract ' + '|'.join(['dimensionMismatch', NOT_SHOWN, *MASK_CHECKED, NOT_SHOWN, NOT_SHOWN]) + ' [0 redraws]',
                             f'mask: {NOT_SHOWN} [0 redraws]', 'show: no layer [0 redraws]', f'remove: {NOT_SHOWN} [0 redraws]'],
                   'voxels': [-1, -1, -1]},
    'undeclared': {'lines': ['contract ' + '|'.join(['dimensionMismatch'] + ['capabilityNotDeclared(viewer.mask)'] * 7) + ' [0 redraws]',
                             'mask: capabilityNotDeclared(viewer.mask) [0 redraws]', 'show: no layer [0 redraws]',
                             'remove: capabilityNotDeclared(viewer.mask) [0 redraws]'],
                   'voxels': [-1, -1, -1]},
}

LAID = 'laid Probe grid 8x6x4 bytes 1 labels 100 visible 99 hidden [7] layers 1'
NOT_SAVED = 'hostFailure("This application cannot save masks as DICOM segmentations.")'
NOT_READ = 'hostFailure("This application cannot read DICOM segmentations for plugins.")'
SEGMENTATION = {
    'declared': {'lines': [LAID, 'saved labelMap marked true progress 1.0', 'saved binary marked true progress 1.0',
                           'listed 2: labelMap 100 Probe grid (label map), binary 100 Probe grid (binary) '
                           'refused invalidValue("Not a series instance UID."),phaseOutOfRange(-1)',
                           'loaded labelMap drafts 1 labels [100] equal true layers 2', 'removed 2 left 0'],
                 'saved': ['labelMap Probe grid (label map) 100', 'binary Probe grid (binary) 100']},
    'formerHost': {'lines': [LAID, f'seg-labelmap: {NOT_SAVED}', f'seg-binary: {NOT_SAVED}', f'seg-list: {NOT_READ}',
                             f'seg-load: {NOT_READ}', 'removed 1 left 0'],
                   'saved': []},
    'undeclared': {'lines': [LAID] + [f'{command}: capabilityNotDeclared(dicom.seg)'
                                      for command in ['seg-labelmap', 'seg-binary', 'seg-list', 'seg-load']] + ['removed 1 left 0'],
                   'saved': []},
}

VOLUME_READ = 'volume 8x6x4 phase 0 equal true spacing 0.75 0.5 2.0 agrees true progress 1.0'
SEGMENTATIONS_READ = ('Organs drafts 1 incomplete false same true, Overlapping drafts 4 incomplete true same true '
                      'refused invalidValue("Not a series instance UID."),phaseOutOfRange(-1)')
NOT_MEASURED = 'hostFailure("This application cannot measure ROIs over a volume.")'
VOLUME_REFUSED = 'capabilityNotDeclared(viewer.volume)'
VOLUME = {
    'declared': {'lines': [VOLUME_READ, 'rois 4 voxels 42 volume 31.5 mm3 equal true union true',
                           'label 1 voxels 64 equal true, label 2 voxels 18 equal true, label 3 voxels 0 equal true, '
                           'invalidValue("Label 0 is outside 1...65535; 0 is the background."), '
                           'invalidValue("Label 300 is beyond the labels of the layer.")',
                           SEGMENTATIONS_READ,
                           'contract phaseOutOfRange(-1)|invalidROI("No ROI to measure.")|unsupportedROIKind(IsiXPluginKit.IsiXROIKind.line)'],
                 'reads': 8},
    'formerHost': {'lines': [VOLUME_READ, f'volume-rois: {NOT_MEASURED}',
                             'volume-labels: hostFailure("This application cannot show masks for plugins.")',
                             f'volume-segmentations: {NOT_READ}',
                             f'contract phaseOutOfRange(-1)|invalidROI("No ROI to measure.")|{NOT_MEASURED}'],
                   'reads': 0},
    'undeclared': {'lines': [f'{command}: {VOLUME_REFUSED}' for command in ['volume-slices', 'volume-rois', 'volume-labels']]
                   + [SEGMENTATIONS_READ, 'contract ' + '|'.join([VOLUME_REFUSED] * 3)],
                   'reads': 0},
}

STALE = ','.join(['staleImage'] * 3) + ' made 0 0 0'
SOURCE = {
    'declared': ['as read read: 4 made 0 0 0', 'as read checked: ok,ok,ok made 1 2 1',
                 'as read short: ' + ','.join(['dimensionMismatch'] * 3) + ' made 0 0 0',
                 'interval checked: ok,ok,ok made 1 2 1', f'reversed checked: {STALE}',
                 'reversed unchecked: ok,ok,ok made 1 2 1', f'fewer checked: {STALE}'],
}
SOURCE['undeclared'] = ['as read read: 4 made 0 0 0', *(
    f'{call}: ' + ','.join(['capabilityNotDeclared(viewer.source)'] * 3) + ' made 0 0 0'
    for call in ['as read checked', 'as read short', 'interval checked', 'reversed checked'])]
SOURCE['undeclared'] += ['reversed unchecked: ok,ok,ok made 1 2 1', 'fewer checked: '
                         + ','.join(['capabilityNotDeclared(viewer.source)'] * 3) + ' made 0 0 0']


def verify(arch, report):
    tag = f'{arch}: '
    check(report['hostArchitecture'] == arch, tag + f'harness ran as {report["hostArchitecture"]}')
    check(report.get('mpr') == ['refused', 'refused', 'read,open,change,input,draw,closed|redraw',
                                'collinear,open,change,input,draw,closed|move,align,redraw'],
          tag + f'MPR: {report.get("mpr")}')
    if mpr_only:
        return
    example = report['example']
    check(example.get('state') == 'active', tag + f'example not active: {example}')
    check(example.get('commands') == ['inspect-image|imageFilters|viewer', 'mark-centre|roiTools|viewer',
                                      'negate-slice|imageFilters|viewer', 'report-image|report|viewer'],
          tag + f'commands {example.get("commands")}')
    check(example.get('observations') == 1, tag + 'the example observes once')
    check(example.get('commandChanges') == 4, tag + 'each registration tells the host to rebuild the menus')
    check(example.get('canRunWithoutViewer') is False and example.get('canRunWithViewer') is True,
          tag + 'a command that needs a viewer is disabled without one')
    # Refused by the runtime, as the menu disables it: the handler is not called.
    check(example.get('noViewerError') == 'viewerRequired("IsiX Example: Inspect Image")',
          tag + f'no viewer: {example.get("noViewerError")}')
    check(example.get('commandErrors') == [], tag + f'command errors {example.get("commandErrors")}')
    record = example.get('record', '')
    expected = [
        'activated org.isix.plugin-example 1.0',
        # Slice 2 of the synthetic series: 8 columns, 6 rows, spacing 0.5 mm
        # between rows and 0.75 between columns, oblique orientation; the centre
        # pixel (3.5, 2.5) maps to IPP + 3.5*0.75*row + 2.5*0.5*column.
        'image slice 2 phase 0 size 8x6 spacing 0.5000/0.7500 position -13.200,22.400,30.000 '
        'orientation 0.6000,0.8000,0.0000,0.0000,0.0000,-1.0000 centre -11.625,24.500,28.750',
        # Values 200 + 10*row + column: mean 228.5 over 48 pixels.
        'pixels 48 mean 228.5000 min 200.0000 max 257.0000',
        # Rectangle (2, 1.5)-(6, 4.5): rows 2-4, columns 2-6; 4 x 0.75 by 3 x 0.5 mm.
        ' mean 234.0000 min 222.0000 max 246.0000 area 4.5000 listed 2 point -11.625,24.500,28.750',
        'negated slice 2; second commit refused as stale',
        'slice 3',
        'roi added',
        'viewer closing',
        'deactivated',
    ]
    for line in expected:
        check(line in record, tag + f'the example did not report {line!r}:\n{record}')
    check(record.count('slice 1') == 0, tag + 'an event was delivered after deactivation')
    check(example.get('roisStored') == ['rectangle 2.0,1.5 6.0,4.5 IsiX Example', 'point 3.5,2.5 IsiX Example centre'],
          tag + f'ROIs {example.get("roisStored")}')
    check(example.get('negatedSlice') == [-200.0, -201.0, -202.0] and example.get('untouchedSlice') == [100.0, 101.0, 102.0],
          tag + 'the commit changed the wrong pixels')
    check(example.get('undeclaredWrite') == 'capabilityNotDeclared(viewer.write)',
          tag + f'undeclared write: {example.get("undeclaredWrite")}')
    check(example.get('afterClose') == ['viewerClosed'] * 3, tag + f'after close: {example.get("afterClose")}')
    check(example.get('snapshotAfterClose') == 48, tag + 'a snapshot is not readable after the viewer closed')
    check(example.get('isOpenAfterClose') is False and example.get('canRunAfterClose') is False,
          tag + 'the closed viewer still counts as open')
    check(example.get('afterDeactivate') == {'state': 'deactivated', 'commands': 0, 'observations': 0, 'tasks': 0},
          tag + f'after deactivation: {example.get("afterDeactivate")}')
    check(example.get('runAfterDeactivate') == 'pluginInactive', tag + 'a command ran after deactivation')

    probe = report['probe']
    throwing = probe['ProbePlugins.ThrowingPlugin']
    check(throwing.get('state', '').startswith('failed') and throwing.get('activationError') == 'the probe refused to activate',
          tag + f'throwing activation: {throwing}')
    check(throwing.get('commands') == [] and throwing.get('observations') == 0,
          tag + 'a failed activation left registrations behind')
    check(probe['ProbePlugins.NotAPlugin'].get('error') == 'entry: The entry class ProbePlugins.NotAPlugin does not adopt IsiXPlugin.',
          tag + f'not a plugin: {probe["ProbePlugins.NotAPlugin"]}')
    check(probe['NSObject'].get('error', '').startswith('entry: The entry class NSObject belongs to '),
          tag + f'a class of another image: {probe["NSObject"]}')
    check(probe['ThrowingPlugin'].get('error', '').startswith('entry: The entry class ThrowingPlugin was not found'),
          tag + 'an unqualified Swift class name resolved')
    check(probe['ProbePlugins.Missing'].get('error', '').startswith('entry: The entry class ProbePlugins.Missing was not found'),
          tag + 'a missing class resolved')
    observer = probe['observer']
    check(observer.get('observationsAfterDrop') == 1 and observer.get('observationsAfterInvalidate') == 0,
          tag + f'observation tokens: {observer}')
    check(observer.get('tasksBeforeDeactivate') == 1 and observer.get('tasksAfterDeactivate') == 0,
          tag + 'deactivation did not cancel the task')
    check(observer.get('record', '').startswith(
              'dropped 1 kept 2 cancelled true offMain true deactivated true errors capabilityNotDeclared(database.read),'
              'commandAlreadyRegistered("invalidate"),capabilityNotDeclared(report)'),
          tag + f'observer: {observer.get("record")}')
    # A task is announced to the host when it starts and when it ends, here
    # by the deactivation that cancelled it.
    check(observer.get('taskStarts') == ['org.isix.plugin-probe Wait for cancellation indeterminate true']
          and observer.get('taskEnds') == ['Wait for cancellation cancelled true finished true'],
          tag + f'the host was not told of the task: {observer.get("taskStarts")} {observer.get("taskEnds")}')
    # Shortcuts and listed tasks. With the capabilities: the commands carry
    # the shortcut suggested (the key in lower case, Command by default), one
    # written as before carries none, and a space is no key. The task starts
    # with a bar with no known end, shows the fraction and the message it
    # reports, goes back to no known end with a new message, and ends when the
    # host cancels it, the operation having seen the cancellation. Without the
    # capabilities: the commands with a shortcut are refused and the others
    # registered, and the task keeps its fraction.
    declared = probe['shortcutTask']['declared']
    undeclared = probe['shortcutTask']['undeclared']
    check(declared.get('shortcuts') == ['plain none', 'toggle k 3', 'default-modifier j 1', 'no-shortcut none'],
          tag + f'shortcuts: {declared.get("shortcuts")}')
    check(declared.get('commands') == ['plain|other|none', 'toggle|roiTools|none', 'default-modifier|other|none',
                                       'no-shortcut|other|none'], tag + f'commands with shortcuts: {declared.get("commands")}')
    check(declared.get('record') == 'registered plain|registered toggle|registered default-modifier|registered no-shortcut|'
          'space: invalidCommand("space")|ran plain|indeterminate|cancelled true', tag + f'shortcut and task: {declared.get("record")}')
    check(undeclared.get('shortcuts') == ['plain none', 'no-shortcut none'], tag + f'shortcuts undeclared: {undeclared.get("shortcuts")}')
    refused_shortcut = 'capabilityNotDeclared(command.shortcut)'
    check(undeclared.get('record') == f'registered plain|toggle: {refused_shortcut}|default-modifier: {refused_shortcut}|'
          f'registered no-shortcut|space: {refused_shortcut}|ran plain|indeterminate capabilityNotDeclared(task.indeterminate)|'
          'cancelled true', tag + f'shortcut and task undeclared: {undeclared.get("record")}')
    for name, output, after in (('declared', declared, '0.25 true thinking'), ('undeclared', undeclared, '0.25 false quarter')):
        check(output.get('started') == ['org.isix.plugin-probe Segment indeterminate true'],
              tag + f'{name}: task start {output.get("started")}')
        check(output.get('reported') == '0.25 false quarter' and output.get('afterIndeterminate') == after,
              tag + f'{name}: task progress {output.get("reported")} then {output.get("afterIndeterminate")}')
        check(output.get('tasksBeforeCancel') == 1 and output.get('endsBeforeCancel') == 0
              and output.get('finished') == ['Segment cancelled true finished true'] and output.get('tasksAfterCancel') == 0,
              tag + f'{name}: task end {output}')
    # Input: only the kinds asked for, taken when the handler says so, none
    # once the token is invalidated or the plugin deactivated. Drawing: in the
    # image's pixels, in a graphics state of its own, until the token goes.
    # The end of a study's arrival is told only to a plugin that declared
    # database.arrival besides database.read, also when it observes everything:
    # one built before the event existed goes on as it was.
    check(probe.get('databaseEvents') == {'declared': 'images complete true|study 1.2', 'read': 'images complete true', 'arrival': ''},
          tag + f'events of the database: {probe.get("databaseEvents")}')
    # Several series in one viewer: the kit refuses fewer than two series and
    # one named twice itself, the host says which one the database lacks, and
    # the series reach it in the order asked. Without viewer.read the viewer
    # opens and is not handed over; without viewer.4d nothing reaches the
    # host; a host that lacks the call answers so.
    four_d = probe['fourD']
    few = 'invalidValue("A 4D viewer needs at least two series.")'
    refused = [few, few, 'invalidValue("Series 1.2.1 is named more than once. '
               'The parts the database keeps of one series are named by their databaseKey.")']
    check(four_d.get('declared') == '|'.join(refused + ['notFound("series 1.2.9")', 'viewer open true']),
          tag + f'4D: {four_d.get("declared")}')
    check(four_d.get('hostOpened') == ['1.2.3 1.2.1 1.2.2'], tag + f'4D order: {four_d.get("hostOpened")}')
    check(four_d.get('withoutViewerRead') == '|'.join(refused + ['notFound("series 1.2.9")', 'no viewer'])
          and four_d.get('hostOpenedWithoutViewerRead') == 1, tag + f'4D without viewer.read: {four_d}')
    check(four_d.get('undeclared') == '|'.join(['capabilityNotDeclared(viewer.4d)'] * 5)
          and four_d.get('hostOpenedUndeclared') == 0, tag + f'4D undeclared: {four_d}')
    former = 'hostFailure("This application does not open several series in one viewer for plugins.")'
    check(four_d.get('formerHost') == '|'.join(refused + [former, former]), tag + f'4D on a former host: {four_d.get("formerHost")}')
    # A derived series: a window that is NaN, infinite or beyond any value, and a
    # geometry with a value no file can hold, never reach the host; others do.
    derived = probe['derivedSeries']
    window = f'invalidValue("The window of a derived series is not a finite centre and width of at most {2 ** 31 - 1}.")'
    geometry = 'invalidValue("The geometry of image 1 has a value that is not a finite number.")'
    # The modality of its source is kept only of a source named, in grayscale, with the capability.
    modality = {'': ['written 1', 'invalidValue("A derived series that keeps the modality of its source names that image.")',
                     'invalidValue("A colour image cannot keep the modality of its source.")'],
                'Undeclared': ['capabilityNotDeclared(database.modality)'] * 3}
    for name, answers in modality.items():
        check(derived.get('record' + name) == '|'.join([window] * 5 + ['written 1'] + [geometry] * 3 + ['written 1'] + answers),
              tag + f'derived series {name}: {derived.get("record" + name)}')
        check(derived.get('written' + name) == ['window 40.5 400.0, 0 geometries', 'window none, 1 geometries']
              + (['window none, 0 geometries, modality of 1.2.1'] if not name else []),
              tag + f'derived series written {name}: {derived.get("written" + name)}')
    # ROI colour and opacity: a draft's reach the host and come back with the
    # ROI, an update changes them and a later one without them keeps them,
    # nil leaves the host's default, values out of 0...1 are refused by the
    # kit, and without roi.color only the uncoloured ROI is made.
    roi_color = probe['roiColor']
    invalid = ['invalidROI("The opacity is not between 0 and 1.")',
               'invalidROI("A colour component is not between 0 and 1.")',
               'invalidROI("The opacity is not between 0 and 1.")']
    check(roi_color.get('declared') == '|'.join([
        'default 0.0,1.0,0.0 0.5', 'orange 1.0,0.5,0.0 0.25', 'orange 0.0,0.0,1.0 0.75', 'renamed 0.0,0.0,1.0 0.75',
        *invalid, 'listed default 0.0,1.0,0.0 0.5;renamed 0.0,0.0,1.0 0.75']), tag + f'ROI colour: {roi_color.get("declared")}')
    check(roi_color.get('undeclared') == '|'.join(['default 0.0,1.0,0.0 0.5'] + ['capabilityNotDeclared(roi.color)'] * 3
                                                  + ['listed default 0.0,1.0,0.0 0.5']),
          tag + f'ROI colour without roi.color: {roi_color.get("undeclared")}')
    # ROIs many at a time. With the capabilities, on a host that has the
    # calls: text and angle ROIs are made; a comment, a group, a lock and a
    # hidden state go in with a draft and change with an update; the
    # identifier finds its ROI, from its text too; a batch with a refused
    # draft makes nothing; queries name ROIs by group, kind, name, slice,
    # identifier and state; and each batch is told once and drawn once. On a
    # host that predates the calls the answers are the same, one notice and
    # one redraw per ROI. Without the capabilities each call is refused.
    roi_batch = probe['roiBatch']
    for key, expected in ROI_BATCH.items():
        got = roi_batch.get(key, {})
        for index, line in enumerate(expected['lines']):
            lines = got.get('lines', [])
            check(index < len(lines) and lines[index] == line,
                  tag + f'ROI batch, {key}, line {index}: {lines[index] if index < len(lines) else None!r}')
        check(got.get('left') == expected['left'], tag + f'ROI batch, {key}, left: {got.get("left")}')
    # Mask layers. With the capability, on a host that has the calls: the
    # labels, the opacity and the phase are checked before the host is asked;
    # the size, the kind and the cap of four layers by the host; an update
    # changes the labels it gives and keeps the others; voxels are replaced
    # slice by slice; a layer removed is not found again; each change is
    # drawn once; the probe's grid lies in the viewer's slices as laid. On a
    # host that predates the calls each call is refused by the host, and
    # without the capability by the kit.
    mask = probe['mask']
    for key, expected in MASK.items():
        got = mask.get(key, {})
        for index, line in enumerate(expected['lines']):
            lines = got.get('lines', [])
            check(index < len(lines) and lines[index] == line,
                  tag + f'mask, {key}, line {index}: {lines[index] if index < len(lines) else None!r}')
        check(got.get('voxels') == expected['voxels'] and got.get('left') == 0,
              tag + f'mask, {key}: voxels {got.get("voxels")}, left {got.get("left")}')
    # Segmentation series. With both capabilities, on a host that has the
    # calls: the last layer laid is saved as a label map and as BINARY, each
    # time marked saved with the progress at its end; both are listed with
    # their kind and segments; the first is laid again with the grid's
    # voxels; a UID that is none and a negative phase are refused by the kit.
    # On a host that predates the calls each is refused by its default, and
    # without `dicom.seg` by the kit.
    segmentation = probe['segmentation']
    for key, expected in SEGMENTATION.items():
        got = segmentation.get(key, {})
        check(got.get('lines') == expected['lines'], tag + f'segmentation, {key}: {got.get("lines")}')
        check(got.get('saved') == expected['saved'] and got.get('left') == 0,
              tag + f'segmentation, {key}: saved {got.get("saved")}, left {got.get("left")}')
    # Volumes. With the capability, on a host that has the calls: the block
    # read in a task equals the images read one by one, with their geometry
    # and attributes, and the spacing of its slices; four rectangles on three
    # images measured over the volume equal their 2D statistics combined,
    # with the volume of their voxels, and the first again counts once; two
    # mask labels equal the voxels of the volume under them, and a third,
    # absent, has none; label 0 is refused by the kit and one beyond the
    # layer's kind by the host; a segmentation series whose segments overlap
    # beyond four layers reads as four drafts and incomplete, the others
    # complete, with the drafts readSegmentation gives. On a host that
    # predates the calls the kit copies the images one at a time to the same
    # block and the statistics are refused by its defaults; without
    # `viewer.volume` the kit refuses the volume calls and only the
    # segmentation read, which needs `dicom.seg`, runs.
    volume = probe['volume']
    for key, expected in SOURCE.items():
        found = probe['source'][key].get('lines')
        check(found == expected, tag + f'source geometry, {key}: {found}')
        found = probe['source'][key].get('units')
        check(found == ("ok,ok,ok opened none|the source's|ml/100 ml/min" if key == 'declared' else
                        'ok,capabilityNotDeclared(viewer.unit),capabilityNotDeclared(viewer.unit) opened none'),
              tag + f'unit of a derived series, {key}: {found}')
    for key, expected in VOLUME.items():
        got = volume.get(key, {})
        check(got.get('lines') == expected['lines'], tag + f'volume, {key}: {got.get("lines")}')
        check(got.get('reads') == expected['reads'] and got.get('left') == 0,
              tag + f'volume, {key}: reads {got.get("reads")}, left {got.get("left")}')
    interaction = probe['interaction']
    check(interaction.get('inputKinds') == 9 and interaction.get('taken') == [True, False, False, True, False],
          tag + f'input: {interaction}')
    check(interaction.get('overlaysBefore') is False and interaction.get('overlaysAfter') is True
          and interaction.get('redrawsForOverlay') == 1, tag + f'overlay: {interaction}')
    check(interaction.get('greenPixels') == ['1,2'] and interaction.get('bluePixels') == ['7,5'],
          tag + f'overlay drawing: {interaction.get("greenPixels")} {interaction.get("bluePixels")}')
    check(interaction.get('inputKindsAfterDrop') == 0 and interaction.get('overlaysAfterDrop') is False
          and interaction.get('takenAfterDrop') is False and interaction.get('overlaysAfterDeactivate') is False
          and interaction.get('takenAfterDeactivate') is False, tag + f'after drop and deactivation: {interaction}')
    # The overlay command ran twice; this host cannot show another phase.
    phase = 'phase hostFailure("This application cannot show another phase for a plugin.")'
    check(interaction.get('record') == 'seen mouseDown 1,3 slice 2,mouseDown 6,3 slice 2,keyDown 0,3 slice 2x,keyDown 0,3 slice 2y '
          f'drawn slice 2 point 0.5 errors {phase},{phase}', tag + f'interaction: {interaction.get("record")}')

    # A viewer the plugin opened through the database, one series or several
    # together, is the plugin's as one the context gave it: an overlay is
    # added to it and drawn, with the redraw that shows it, its clicks reach
    # the input handler, and the overlay goes with its token.
    network = probe['network']
    check(network.get('record') == 'early: cancelled|half-way: cancelled|query: cancelled|whole: sent 5 failed 0',
          tag + f'network calls of tasks: {network}')
    check(network.get('early') == 0, tag + f'a send called after the cancellation sent {network.get("early")} files')
    check(network.get('filesAfterCancel') in (0, 1), tag + f'{network.get("filesAfterCancel")} files went after the send was cancelled')
    check(network.get('queryAnswered') == 0, tag + 'a cancelled query waited for the node')
    opened_viewer = probe['openedViewer']
    check(opened_viewer.get('record') == 'one series: overlay|two series: overlay|input '
          'drawn one series,two series seen one series,two series', tag + f'opened viewer: {opened_viewer.get("record")}')
    check(opened_viewer.get('overlays') == [True, True] and opened_viewer.get('redrawsForOverlay') == [1, 1]
          and opened_viewer.get('taken') == [True, True] and opened_viewer.get('overlaysAfterDrop') == [False, False],
          tag + f'opened viewer: {opened_viewer}')

    refused = report['refused']
    other_architecture = ('architectureMismatch(found: ["x86_64"], required: "arm64")'
                          if arch == 'arm64' else 'nativeCodeUnderRosetta(found: ["arm64"], hostHasArm64: false)')
    expected_refusals = {
        'NoVersion.isixplugin': ['missingAPIVersion'],
        'ZeroVersion.isixplugin': ['unsupportedAPIVersion(0)'],
        'StringVersion.isixplugin': ['invalidAPIVersion(found: "1")'],
        'FutureVersion.isixplugin': ['futureAPIVersion(2, newestSupported: 1)'],
        'UnknownCapability.isixplugin': ['unknownCapabilities(["network.dicom"])'],
        'NoEntry.isixplugin': ['missingPrincipalClass'],
        'OtherArchitecture.isixplugin': [other_architecture],
        'EmbeddedKit.isixplugin': ['embedsKitCopy'],
        'LegacyRenamed.isixplugin': ['legacyMetadata(keys: ["pluginType", "MenuTitles"])', 'missingAPIVersion',
                                     'legacyDependency(frameworks: ["Horos.framework"])', 'kitNotLinked'],
    }
    if arch == 'arm64':
        expected_refusals['Unsigned.isixplugin'] = ['unsignedExecutable(architecture: "arm64")']
    for name, diagnostics in expected_refusals.items():
        outcome = refused.get(name, {})
        check(outcome.get('diagnostics') == diagnostics, tag + f'{name}: {outcome.get("diagnostics")}')
        check(outcome.get('mapped') is False and outcome.get('loaded') is False, tag + f'{name} was loaded')
    check(refused['LegacyRenamed.isixplugin'].get('renamedLegacy') is True, tag + 'the renamed former plugin was not named as such')


with tempfile.TemporaryDirectory(prefix='isix-plugin-kit-') as temporary:
    work = Path(temporary)
    host_kit = work / 'host'
    exporter.compile_framework(host_kit, ['arm64', 'x86_64'])
    sdk = work / 'sdk'
    exporter.export(host_kit / 'IsiXPluginKit.framework', sdk, 'swiftc')
    module = sdk / 'IsiXPluginKit.framework' / 'Modules' / 'IsiXPluginKit.swiftmodule'
    shipped = sorted(p.name for p in module.iterdir())
    check(shipped == ['arm64-apple-macos.swiftdoc', 'arm64-apple-macos.swiftinterface',
                      'x86_64-apple-macos.swiftdoc', 'x86_64-apple-macos.swiftinterface'],
          f'the SDK ships host-only files: {shipped}')
    check(all('IsiXHost' not in (module / name).read_text() for name in shipped if name.endswith('.swiftinterface')),
          'the public interface exposes the host SPI')
    description = json.loads((sdk / 'SDK.json').read_text())
    check(description['apiVersion'] == 1 and sorted(description['architectures']) == ['arm64', 'x86_64'],
          f'SDK.json: {description}')
    check(description.get('binarySHA256') == exporter.sha256(sdk / 'IsiXPluginKit.framework' / 'IsiXPluginKit')
          and len(description['binarySHA256']) == 64, f'SDK.json binary checksum: {description.get("binarySHA256")}')
    check(description.get('interfaceSHA256') == {name: exporter.sha256(module / name) for name in shipped
                                                 if name.endswith('.swiftinterface')},
          f'SDK.json interface checksums: {description.get("interfaceSHA256")}')

    architectures = ['arm64'] + (['x86_64'] if rosetta_available() else [])
    for arch in architectures:
        report = scenario(arch, work, host_kit, sdk)
        if report is not None:
            verify(arch, report)
    if 'x86_64' not in architectures:
        print('x86_64 not exercised: Rosetta is not installed')

if failures:
    print('\n'.join(failures))
    sys.exit(1)
print(f'IsiXPluginKit v1 plugin path checked for {", ".join(architectures)}')
