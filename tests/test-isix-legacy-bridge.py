#!/usr/bin/env python3
"""IsiXLegacyBridge: legacy Horos/OsiriX plugins built from their original source
as plugins of the IsiX plugin API 1, without the application.

    python3 tests/test-isix-legacy-bridge.py HOROSPLUGINS_DIR

HOROSPLUGINS_DIR is a checkout of horosproject/horosplugins; it is external
input and not part of this repository. Without it the test exits with 2.

The test exports the SDK a plugin sees (as tests/test-isix-plugin-kit.py does)
and builds with tools/build-isix-legacy-plugin.py, which converts each plugin
with tools/port-legacy-plugin.py (the build, the Info.plist and the mechanical
rewrites of deprecated calls; nothing by hand):

- four plugins of horosplugins: Cardiac Tagging MRI (an image filter that
  works on the whole series and opens a new viewer), ROIRotation (a ROI tool
  with its own dialog from a nib), ROICorrectDisplayTextualData (every ROI of
  every image of every viewer) and Vertebra (the series copied into a new
  viewer); all are written for manual reference counting;
- the test's own probe (tests/fixtures/isix-legacy-bridge/KitProbe), once with
  manual reference counting and once with ARC: pixels changed and given back,
  window level, ROIs created, renamed, selected and removed; and a second
  command run again after the viewer was calibrated and after its stack was
  turned, neither of which the application announces, and then on a viewer
  with polygons, a pencil stroke and a brush ROI, whose areas are compared
  with the application's own (ROISpline.swift and ROIPlanarGeometry.swift);
  how often the kit asks for the pixels of an image it draws or measures; the
  statistics of ROIs in the viewer and in none, on the viewer's pixels, on a
  copy's and on changed ones, and the error of a ROI that cannot be measured.

It checks that the kit compiles without warnings; that each bundle links only
the kit and the system, carries no former Info.plist key and no former SDK;
and, through tests/fixtures/isix-legacy-bridge/LegacyHarness.swift, which runs
the application's loading path with synthetic viewers, that the loader accepts
each one and that each does what the original did.
"""
from pathlib import Path
import importlib.util
import json
import math
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from isix_modules import build_module  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / 'tests' / 'fixtures' / 'isix-legacy-bridge'
KIT = ROOT / 'IsiXLegacyBridge'
PROOFS = {'Cardiac Tagging MRI': 'CardiacTaggingMRI', 'ROIRotation': 'ROIRotation',
          'ROICorrectDisplayTextualData': 'ROICorrectDisplayTextualData', 'Vertebra': 'Vertebra'}
ALLOWED_LIBRARY = re.compile(r'^(@rpath/IsiXPluginKit\.framework/Versions/A/IsiXPluginKit'
                             r'|/usr/lib/(libSystem\.B|libobjc\.A|swift/libswift\w+)\.dylib'
                             r'|/System/Library/Frameworks/\w+\.framework/Versions/\w+/\w+)$')
FORMER_KEYS = {'pluginType', 'MenuTitles', 'ToolbarNames', 'FileFormats', 'HorosCompatiblePlugin', 'Requirements'}
failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


def load_tool(name, file):
    spec = importlib.util.spec_from_file_location(name, ROOT / 'tools' / file)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


if len(sys.argv) < 2 or not Path(sys.argv[1]).is_dir() or not all((Path(sys.argv[1]) / p / 'Info.plist').is_file() for p in PROOFS):
    sys.stderr.write('SKIP: needs a horosplugins checkout as argument (HOROSPLUGINS_DIR)\n')
    sys.exit(2)
if shutil.which('xcrun') is None:
    sys.stderr.write('SKIP: needs xcrun (Xcode command line tools)\n')
    sys.exit(2)
collection = Path(sys.argv[1])
exporter = load_tool('exporter', 'export-isix-plugin-kit.py')
builder = load_tool('legacy_builder', 'build-isix-legacy-plugin.py')

# The kit talks to the application through the public plugin API only; objc is
# the system's Objective-C runtime, for the lookups by name.
for source in sorted((KIT / 'Sources').iterdir()) + sorted((KIT / 'Headers').iterdir()):
    text = source.read_text()
    check('@_spi' not in text and 'IsiXHost' not in text, f'{source.name} reaches the host interface')
    imports = set(re.findall(r'^\s*import (\w+)', text, re.M)) | set(re.findall(r'#import <(\w+)/', text))
    check(imports <= {'AppKit', 'Foundation', 'Cocoa', 'CoreData', 'UniformTypeIdentifiers', 'IsiXPluginKit',
                      'objc'}, f'{source.name} imports {sorted(imports)}')
for header in sorted((KIT / 'Headers').glob('*.h')):
    if header.stem in ('PluginFilter', 'ViewerController', 'DCMPix', 'DCMView', 'ROI', 'MyPoint'):
        check(f'@compatibility_alias {header.stem} IsiXLegacy{header.stem};' in header.read_text(),
              f'{header.name} does not give the legacy name')


# The outlines LegacyHarness.swift draws and the probe makes, at half coordinates.
def ellipse(count, turn=1):
    return [(80.5 + 60 * math.cos(2 * math.pi * turn * i / count), 50.5 + 28 * math.sin(2 * math.pi * turn * i / count)) for i in range(count)]


OUTLINES = {'polygon': (11, ellipse(8), True), 'polyline': (10, ellipse(6, 0.75), False), 'pencil': (15, ellipse(40), True)}
TURNED = [(40.5, 40.5), (52.5, 56.5), (44.5, 62.5), (32.5, 46.5)]
APPLICATION = '''
import Foundation
let shapes = try! JSONSerialization.jsonObject(with: FileHandle.standardInput.readDataToEndOfFile()) as! [[[Double]]]
let shown = shapes.map { shape -> [String: Any] in
    let outline = ROISpline.smooth(shape.map { CGPoint(x: $0[0], y: $0[1]) }, scale: 5).points
    let area = outline.withUnsafeBufferPointer { ROIPlanarGeometry.area(ofPolygon: $0.baseAddress, count: $0.count) }
    return ["area": area, "outline": outline.map { [$0.x, $0.y] }]
}
FileHandle.standardOutput.write(try! JSONSerialization.data(withJSONObject: shown))
'''


def application_outlines(work):
    """The smoothed outlines and their areas in pixels, by the application's own code."""
    work.mkdir()
    (work / 'main.swift').write_text(APPLICATION)
    sources = [ROOT / 'Modules/IsiXROI/Sources' / name for name in ('ROISpline.swift', 'ROIPlanarGeometry.swift')]
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-o', str(work / 'shown'), str(work / 'main.swift'), *map(str, sources)], check=True)
    shapes = [points + points[:1] if closed else points for _, points, closed in OUTLINES.values()]
    run = subprocess.run([str(work / 'shown')], input=json.dumps(shapes).encode(), capture_output=True, check=True, timeout=60)
    return dict(zip(OUTLINES, json.loads(run.stdout)))


def inside(outline):
    """How many pixels of the 160 x 100 image have their centre inside the outline."""
    count = 0
    edges = list(zip(outline, outline[1:] + outline[:1]))
    for y in (row + 0.5 for row in range(100)):
        crossings = sorted((b[0] - a[0]) * (y - a[1]) / (b[1] - a[1]) + a[0] for a, b in edges if (a[1] > y) != (b[1] > y))
        for low, high in zip(crossings[::2], crossings[1::2]):
            count += sum(low <= column + 0.5 < high for column in range(160))
    return count


def shoelace(outline):
    return abs(sum(a[0] * b[1] - b[0] * a[1] for a, b in zip(outline, outline[1:] + outline[:1]))) / 2


def check_moves(module, moves):
    """The ROI after each way of moving it that KitProbeFilter.m has: one, where the plugin put it."""
    def at(place, kept=False, kind='rectangle', points='1.0000,1.0000 4.0000,3.0000'):
        return f'{place} {kind} moved [{points}] selected false text true' + (' kept' if kept else '')
    everywhere = [at('0:0'), at('0:1'), at('0:2')]
    expected = [('from image 2 to 1, lists read once', [at('0:1')]), ('from 1 to 2, lists read once', [at('0:2')]),
                ('from 2 to 1, added first', [at('0:1')]), ('from 1 to 2, added first', [at('0:2')]),
                ('from 2 to 1, removed first', [at('0:1')]), ('from 1 to 2, removed first', [at('0:2')]),
                ('one object on three images', everywhere[:2] + [at('0:2', kept=True)]), ('a new object on three images', everywhere),
                ('a move the application refuses', [at('0:2', kept=True)]),
                ('a move of a painted ROI', [at('0:2', kept=True, kind='brush', points='')]),
                ('from the first time to the second', [at('1:1')]), ('from the second time to the first', [at('0:1')]),
                ('a painted ROI to another time', [at('0:2', kept=True, kind='brush', points='')])]
    check(len(moves) == len(expected), f'{module}: {len(moves)} moves of a ROI')
    for (way, rois), (failure, *found) in zip(expected, moves):
        refused = 'refuses' in way or 'painted' in way
        check(found == rois and bool(failure) == refused, f'{module}: {way}: {found}, failure {failure!r}; expected {rois}')


def scan(bundle):
    tag = bundle.name + ': '
    info = plistlib.loads((bundle / 'Contents' / 'Info.plist').read_bytes())
    check(not FORMER_KEYS & info.keys(), tag + f'former keys {sorted(FORMER_KEYS & info.keys())}')
    check(info.get('IsiXPluginAPIVersion') == 1 and info.get('NSPrincipalClass') == f'{bundle.stem}.IsiXLegacyPluginEntry',
          tag + f'Info.plist {info}')
    binary = bundle / 'Contents' / 'MacOS' / bundle.stem
    libraries = [line.split(' (compatibility')[0].strip() for line in
                 subprocess.run(['otool', '-L', str(binary)], capture_output=True, text=True, check=True).stdout.splitlines()[1:]]
    bad = [library for library in libraries if not ALLOWED_LIBRARY.match(library)]
    check(not bad, tag + f'links {bad}')
    check(not list(bundle.rglob('*.framework')), tag + 'carries a framework')


with tempfile.TemporaryDirectory(prefix='isix-legacy-bridge-') as temporary:
    work = Path(temporary)
    host_kit = work / 'host'
    exporter.compile_framework(host_kit, ['arm64'])
    sdk = work / 'sdk'
    exporter.export(host_kit / 'IsiXPluginKit.framework', sdk, 'swiftc')
    plugins = work / 'plugins'
    plugins.mkdir()
    bundles = []
    for folder, module in PROOFS.items():
        warnings = {}
        try:
            bundles.append(builder.build(sdk, collection / folder, plugins, module, warnings=warnings))
        except RuntimeError as error:
            failures.append(f'{folder} does not build: {error}')
            continue
        check(not warnings['kit'], f'{folder}: the kit has warnings: {warnings["kit"]}')
    # The probe once more from a copy whose Info.plist names no principal class,
    # as some legacy plugins had none: the kit takes the plugin's only PluginFilter.
    unnamed = work / 'KitProbeUnnamed'
    shutil.copytree(FIXTURES / 'KitProbe', unnamed)
    info = plistlib.loads((unnamed / 'Info.plist').read_bytes())
    del info['NSPrincipalClass']
    (unnamed / 'Info.plist').write_bytes(plistlib.dumps(info))
    for module, arc, folder in (('KitProbeMRC', False, FIXTURES / 'KitProbe'), ('KitProbeARC', True, FIXTURES / 'KitProbe'),
                                ('KitProbeUnnamed', False, unnamed)):
        warnings = {}
        bundles.append(builder.build(sdk, folder, plugins, module, arc=arc, warnings=warnings))
        check(not warnings['kit'] and not warnings['plugin'], f'{module}: warnings {warnings}')
    for bundle in bundles:
        scan(bundle)

    application = application_outlines(work / 'application')
    loading = work / 'loading'
    build_module('IsiXPluginLoading', loading, extra=['-target', 'arm64-apple-macos15.0'])
    harness = work / 'LegacyHarness'
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-target', 'arm64-apple-macos15.0',
                    '-F', str(host_kit), '-framework', 'IsiXPluginKit', '-Xlinker', '-rpath', '-Xlinker', str(host_kit),
                    '-I', str(loading), '-L', str(loading), '-lIsiXPluginLoading',
                    '-o', str(harness), str(FIXTURES / 'LegacyHarness.swift')], check=True)
    probe_output = work / 'probe'
    environment = dict(os.environ, ISIX_LEGACY_PROBE_OUTPUT=str(probe_output), NSZombieEnabled='YES')
    run = subprocess.run([str(harness), *map(str, bundles)], capture_output=True, text=True, timeout=120, env=environment)
    if run.returncode != 0:
        failures.append(f'harness exited {run.returncode}: {run.stderr[-3000:]}')
        report = {}
    else:
        report = json.loads(run.stdout)
    check('deallocated instance' not in run.stderr, 'a zombie was messaged: ' + run.stderr[-2000:])
    probes = {arc: plistlib.loads(Path(f'{probe_output}-{arc}.plist').read_bytes())
              for arc in (0, 1) if Path(f'{probe_output}-{arc}.plist').is_file()}
    loops = {arc: [plistlib.loads(Path(f'{probe_output}-{arc}-{name}.plist').read_bytes()) for name in ('loop', 'later')
                   if Path(f'{probe_output}-{arc}-{name}.plist').is_file()] for arc in (0, 1)}
    again = {arc: [plistlib.loads(path.read_bytes()) for path in sorted(work.glob(f'probe-{arc}-again*.plist'))] for arc in (0, 1)}

    if report:
        check(report['unprefixedLegacyClasses'] == [], f'legacy names in the runtime: {report["unprefixedLegacyClasses"]}')
        for name, outcome in report.items():
            if isinstance(outcome, dict):
                check(outcome.get('state') == 'active', f'{name}: {outcome}')
                check('runError' not in outcome, f'{name}: {outcome.get("runError")}')
                check(outcome.get('kitClass') is True, f'{name}: the kit classes are not named after the plugin')

        cardiac = report.get('CardiacTaggingMRI', {})
        check(cardiac.get('commands') == ['Tagging MRI|imageFilters|viewer'], f'Cardiac commands {cardiac.get("commands")}')
        check(cardiac.get('viewers') == 2 and cardiac.get('derivedFrom') == [0, 1, 2, 3]
              and cardiac.get('derivedKeepsUnit') is True, f'Cardiac new viewer: {cardiac}')
        check(cardiac.get('maxDifference', 1) <= 1e-4 and cardiac.get('sourceUnchanged') is True, f'Cardiac values: {cardiac}')

        vertebra = report.get('Vertebra', {})
        check(vertebra.get('viewers') == 2 and vertebra.get('copyEqual') is True, f'Vertebra: {vertebra}')

        text = report.get('ROICorrectDisplayTextualData', {})
        check(text.get('commands') == ['ROI Info|imageFilters|viewer'], f'ROI Info commands {text.get("commands")}')
        check(text.get('textBoxesBefore') == 0 and text.get('textBoxesAfter') == text.get('rois') == 6
              and text.get('unchangedOtherwise') is True, f'ROI Info: {text}')

        rotation = report.get('ROIRotation', {})
        check(rotation.get('commands') == ['ROI Rotation|roiTools|viewer'], f'ROI Rotation commands {rotation.get("commands")}')
        check(rotation.get('dialog') != '', 'ROI Rotation did not show its dialog')
        check(rotation.get('turned') == f'polygon turned [{rotation.get("expected")}] selected true text true',
              f'ROI Rotation turned {rotation.get("turned")}, expected {rotation.get("expected")}')
        check(rotation.get('kept') == 'rectangle kept [0.0000,0.0000 1.0000,1.0000] selected false text true',
              f'ROI Rotation kept {rotation.get("kept")}')

        for module in ('KitProbeMRC', 'KitProbeARC', 'KitProbeUnnamed'):
            probe = report.get(module, {})
            check(probe.get('commits') == 1 and probe.get('slice1Doubled') is True and probe.get('othersUnchanged') is True,
                  f'{module} pixels: {probe}')
            check(probe.get('level') == [123, 456], f'{module} window level {probe.get("level")}')
            messages = probe.get('unmeasurable', [])
            check(len(messages) == 3 and all(f'unmeasurable {i} cannot be measured' in m for i, m in enumerate(messages)),
                  f'{module} ROIs that cannot be measured: {messages}')
            check(probe.get('roisLeft') == [], f'{module} left ROIs {probe.get("roisLeft")}')
            check_moves(module, probe.get('moves', []))
            check(probe.get('loopReads', 10 ** 6) <= 3 * 500, f'{module}: {probe.get("loopReads")} images asked for their ROIs by a loop over 500')
            # The first click is refused, for the user filtered the image; the second changes the user's pixels.
            check(probe.get('filtered') == {'commits': 1, 'first': 507, 'others': [500]}, f'{module}: an image filtered under a window: {probe.get("filtered")}')

    check(sorted(probes) == [0, 1], f'probe reports: {sorted(probes)}')
    for arc, probe in probes.items():
        tag = f'probe arc={arc}: '
        check(probe['images'] == 3 and probe['size'] == [6, 4] and probe['spacing'] == [0.5, 0.75] and probe['current'] == 2
              and probe['phases'] == 1, tag + f'{probe}')
        # Pixel (2.5, 1.5) at half coordinates is the centre of column 2, row 1 of slice 1.
        check(probe['patient'] == [-9.0, 20.75, 32.0], tag + f'patient point {probe["patient"]}')
        check(probe['volumeIsFirstImage'] == 1, tag + 'the volume is not the images one after the other')
        check(probe['windowLevel'] == [123, 456], tag + f'window level {probe["windowLevel"]}')
        # Rectangle (1.5, 1.5)-(4.5, 3.5) at half coordinates: columns 1-4, rows 1-3 of slice 2.
        expected_mean = sum(10 + 3 * 2 + 2 * r + c for r in (1, 2, 3) for c in (1, 2, 3, 4)) / 12
        check(abs(probe['rectangleMean'] - expected_mean) < 1e-4, tag + f'rectangle mean {probe["rectangleMean"]} != {expected_mean}')
        check(abs(probe['rectangleArea'] - 3 * 0.5 * 2 * 0.75 / 100) < 1e-6, tag + f'rectangle area {probe["rectangleArea"]}')
        check(probe['roisAfterAdd'] == ['probe rectangle', 'probe polygon'] and probe['sameObjectAfterRead'] == 1,
              tag + f'ROIs {probe["roisAfterAdd"]}')
        check(abs(probe['polygonCentroid'][0] - 2.5) < 1e-4 and abs(probe['polygonCentroid'][1] - 13 / 6) < 1e-4,
              tag + f'centroid {probe["polygonCentroid"]}')
        # The pixels are asked for once, whatever the size, in gray and in colour.
        small, large = probe['asked']
        for size, (gray, colour) in ((8, small), (32, large)):
            check(gray['values'] == [1, 2, size * (size - 2)] and gray['drawn'] and colour['drawn'], tag + f'gray values {gray}')
            check(all(abs(a - b) < 1e-4 for a, b in zip(colour['values'], [28 / 3, 29 / 3, size * (size - 2)])), tag + f'colour values {colour}')
        for kind in (0, 1):
            check(small[kind]['byValues'] == large[kind]['byValues'] == 1 and small[kind]['byDrawing'] == large[kind]['byDrawing'] > 0,
                  tag + f'pixels asked for {probe["asked"]}')
        # The application measures 12 pixels for this rectangle, its harness without a deviation;
        # the kit the 6 whose centres are inside: columns 1-3, rows 1-2, here 19 20 21 / 21 22 23.
        def near(key, expected):
            check(all(abs(a - b) < 1e-3 for a, b in zip(probe[key], expected, strict=True)), tag + f'{key} {probe[key]}, expected {expected}')
        hosts = [expected_mean, expected_mean * 12, 0, 19, 26]
        near('viewerROI', hosts)
        near('viewerROIOnCopy', hosts)
        near('ownROI', [21, 126, 2 ** 0.5, 19, 23])
        near('viewerROIOnOwnPixels', [11, 66, (58 / 5) ** 0.5, 7, 15])
        near('ownROIMean', [11, 7, 15])
        near('viewerROIOnChangedPixels', [31, 186, 554 ** 0.5, 20, 79])
        check(abs(probe['viewerROIMeanOnChangedPixels'] - 31) < 1e-4 and abs(probe['viewerROIMeanAfter'] - expected_mean) < 1e-4,
              tag + f'means {probe["viewerROIMeanOnChangedPixels"]} {probe["viewerROIMeanAfter"]}')
        check(probe['roisAtEnd'] == 0, tag + f'ROIs at the end {probe["roisAtEnd"]}')

    # The ROIs of a series of 500 images, asked for as a whole for each image, and
    # read later, after the application added one without a notice.
    for arc, reports in loops.items():
        check(len(reports) == 2, f'probe arc={arc}: {len(reports)} reports of the loop over the images')
        if len(reports) == 2:
            loop, later = reports
            check(loop['images'] == 500 and loop['rois'] == 0 and loop['seconds'] < 0.5, f'probe arc={arc}: the loop over the images: {loop}')
            check(later['names'] == ['added later'], f'probe arc={arc}: ROIs read later {later["names"]}')

    # The second command, on the images the first one kept: twice as the first
    # left the viewer, then calibrated, then with the stack turned. Slice 1 was doubled.
    for arc, runs in again.items():
        tag = f'probe arc={arc}, second command: '
        check(len(runs) == 5, tag + f'{len(runs)} runs')
        if len(runs) != 5:
            continue
        drawn = runs.pop()

        def measured(name, found, pixels, count, mm2=0.5 * 0.75):
            area = pixels * mm2 / 100
            check(abs(found[0] - area) < area * 0.001 and abs(found[1] - count) <= 2,
                  tag + f'{name} has the area and pixels {found}, expected {[area, count]}')
        rois = {roi['name']: roi for roi in drawn['rois']}
        check(sorted(rois) == sorted([*OUTLINES, 'turned', 'painted']), tag + f'ROIs {sorted(rois)}')
        for name, (kind, points, _) in OUTLINES.items():
            check(rois[name]['type'] == kind, tag + f'{name} is of type {rois[name]["type"]}')
            measured(name, rois[name]['shown'], application[name]['area'], inside(application[name]['outline']))
            measured(name + ' not smoothed', rois[name]['clicked'], shoelace(points), inside(points))
        # A rectangle turned in the viewer or by the plugin keeps straight sides.
        for state in ('shown', 'clicked'):
            measured('turned', rois['turned'][state], shoelace(TURNED), inside(TURNED))
        # The kit does not read a mask the user painted, so it has no values of it.
        measured('painted', rois['painted']['shown'], 6, 0)
        brush, polygon, turned = drawn['made']
        measured('the brush made', brush, 5, 5)
        measured('the polygon made', polygon, application['polygon']['area'], inside(application['polygon']['outline']))
        measured('the rectangle turned', turned, 200, 200)
        for number, (run, spacing, left, turned) in enumerate(zip(runs, ([0.5, 0.75], [0.5, 0.75], [1, 1.5], [1, 1.5]),
                                                                  (-10, -10, -20, -20), (False, False, False, True))):
            expected = [{'same': True, 'first': float((10 + 3 * s) * (2 if s == 1 else 1)), 'middle': (15.5 + 3 * s) * (2 if s == 1 else 1),
                         'spacing': spacing, 'origin': [left, 20, 30 + 2 * s], 'location': 2 * s, 'uid': f'1.2.3.4.{s}'}
                        for s in (range(2, -1, -1) if turned else range(3))]
            check(run['images'] == expected, tag + f'run {number} reads {run["images"]}, expected {expected}')
            area = 4 * spacing[0] * 2 * spacing[1] / 100
            rois = [(roi['name'], roi['image'], round(roi['area'], 6)) for roi in run['rois']]
            check(rois == [('kept', 2 if turned else 0, round(area, 6))], tag + f'run {number} has the ROIs {rois}')
        check([run['thickness'] for run in runs] == [2, 7, 7, 7], tag + f'thickness {[run["thickness"] for run in runs]}')

if failures:
    print('\n'.join(failures))
    sys.exit(1)
print(f'IsiXLegacyBridge: {", ".join(PROOFS)} and the probe (MRC, ARC) built from source and checked')
