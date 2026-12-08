#!/usr/bin/env python3
"""Built-in T2 Fit Map is registered; the former plugin it replaces is refused."""
from pathlib import Path
import sys

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
from sources import source_path, source_text  # noqa: E402

# PluginManager and ViewerController (T2FitMap) are Swift:
# the same calls, in Swift spelling.
manager = source_text('PluginManager')
viewer = source_path('ViewerController+T2FitMap')
header = root / 'Horos/Sources/ViewerController+T2FitMap.h'
pbx = (root / 'Horos.xcodeproj/project.pbxproj').read_text(encoding='utf-8')
xib = (root / 'Horos/Resources/en.lproj/Viewer.xib').read_text(encoding='latin1', errors='replace')

if 'T2FitMapFilter.register(in: plugins)' not in manager:
    print('FAIL: discoverPlugins does not register the built-in T2 Fit Map', file=sys.stderr)
    sys.exit(1)
# The former public plugin it replaces is refused like every former plugin,
# by its extension, before anything of it is read or loaded.
if 'T2FitMapCompatibility' in manager or 'PluginAdmission.isManaged(name)' not in manager:
    print('FAIL: the former T2 Fit Map plugin is not refused like every former plugin', file=sys.stderr)
    sys.exit(1)
if not viewer.is_file() or not header.is_file():
    print('FAIL: ViewerController+T2FitMap is missing', file=sys.stderr)
    sys.exit(1)
host = source_text('ViewerController+T2FitMap')
if 't2FitMapProcessCurrentSeries' not in host:
    print('FAIL: viewer category does not process the current multi-echo series', file=sys.stderr)
    sys.exit(1)
# The echo groups and the layout of the maps are IsiXImaging's T2FitMapping;
# each slice is fitted by T2FitMap.fitSeries.
mapping = root / 'Modules/IsiXImaging/Sources/BufferOperations/T2FitMapping.swift'
if not mapping.is_file() or 'public enum T2FitMapping' not in mapping.read_text(encoding='utf-8'):
    print('FAIL: T2FitMapping is missing from IsiXImaging', file=sys.stderr)
    sys.exit(1)
if 'T2FitMapping.map(' not in host or 'T2FitMapping.groups(' not in host:
    print('FAIL: viewer category must group and lay out the maps through T2FitMapping', file=sys.stderr)
    sys.exit(1)
if 'T2FitMap.fitSeries(' not in host:
    print('FAIL: viewer category must fit each slice through T2FitMap.fitSeries', file=sys.stderr)
    sys.exit(1)
if 'newWindow' not in host:
    print('FAIL: a successful fit must open the T2 map in a new 2D viewer', file=sys.stderr)
    sys.exit(1)
# A series without a map: the filter has the viewer tell the user why, in an alert titled as the
# menu item, and answers 0; the sentences are the catalogs', one for each thing that can be missing.
filter_source = source_text('T2FitMap')
if ('NSClassFromString("IsiXT2FitMapRefusalNotice")' not in filter_source or 'NSSelectorFromString("explainCode:reason:")' not in filter_source
        or '@objc(IsiXT2FitMapRefusalNotice) final class' not in host or '@objc(explainCode:reason:)' not in host):
    print('FAIL: the filter does not have the viewer explain a series without a map', file=sys.stderr)
    sys.exit(1)
explained = host[host.index('@objc(explainCode:reason:)'):]
if 'HorosAlertPanel.run(title: T2FitMap.menuTitle, message: message' not in explained[:explained.index('\n    }\n')]:
    print('FAIL: the reason of a series without a map is not told in an alert titled as the menu item', file=sys.stderr)
    sys.exit(1)
REASONS = ('T2 Fit Map needs the original files of the series to present the map.',
           'T2 Fit Map needs images that all have pixels and the same width and height.',
           'T2 Fit Map needs, for each slice, images at two or more echo times (TE): a series that holds every echo, '
           'or the series of the echoes opened together as a 4D series.')
for reason in REASONS:
    if f'NSLocalizedString("{reason}", comment: "")' not in host:
        print(f'FAIL: the viewer no longer says: {reason}', file=sys.stderr)
        sys.exit(1)
import subprocess  # noqa: E402
import json  # noqa: E402
untranslated = []
for catalog in sorted((root / 'Horos/Resources').glob('*.lproj/Localizable.strings')):
    strings = json.loads(subprocess.check_output(['plutil', '-convert', 'json', '-o', '-', str(catalog)]))
    language = catalog.parent.name
    for reason in REASONS:
        value = strings.get(reason)
        if not value or (language not in ('en.lproj', 'Base.lproj') and value == reason):
            untranslated.append(f'{language}: {reason[:48]}...')
if untranslated:
    print('FAIL: the reasons of a series without a T2 map are not in every catalog:\n  ' + '\n  '.join(untranslated), file=sys.stderr)
    sys.exit(1)
if 'T2FitMap.swift' not in pbx:
    print('FAIL: T2FitMap.swift is not in the app target', file=sys.stderr)
    sys.exit(1)
if viewer.name not in pbx:
    print(f'FAIL: {viewer.name} is not in the app target', file=sys.stderr)
    sys.exit(1)
if 'T2 Fit Map' in xib or 't2FitMap' in xib:
    print('FAIL: Viewer.xib must stay untouched', file=sys.stderr)
    sys.exit(1)
print('PASS: built-in T2 Fit Map is registered, the former plugin is refused, and fits from the viewer')
