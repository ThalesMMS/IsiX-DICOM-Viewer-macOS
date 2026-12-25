#!/usr/bin/env python3
"""A curved MPR window keeps several paths with names, and opens a coronary MIP from them.

A window had one path. A coronary CT is read along three or four vessels:
the window keeps a path for each, chosen from a menu of its toolbar, and its
path file - the one kept with the series and the one Save Path writes - holds
them all. The storage and the tube of the MIP are the module's
(`CurvedPathSet`, `VesselTube`, with tests of their own: several paths
written and read back, the former file of one path still read, the voxels
outside the tube left out). What is checked here is their place in the
application:

- the window reads and writes its path file through its path library, which
  keeps the set and decodes only curved paths;
- choosing, adding, renaming and deleting a path keep the path shown before
  they change it, and show the path chosen through the window, with its slab;
- an entry of the undo queue has all the paths, and Reset, Load Path and a
  file dropped ask before they drop one the file does not have by name (what
  they and an undo leave is run in test-cpr-slab-path-thickness.py);
- the toolbar offers the Paths menu and the Coronary MIP button, by default
  and in its palette;
- the coronary MIP copies the volume, keeps the voxels within the tube
  around every path with points and opens a MIP of the copy: the series
  itself is not changed. In 4D the volume, the images and the files are those
  of the curved MPR's time point, which the title names: the 2D viewer can
  show another, where the vessel lies out of the tube. The copy is that
  window's alone: the library, which lives as long as the curved MPR, has no
  property that keeps it;
- the texts are in the twelve catalogs. The menu and the button are made in
  code, so no nib has a copy of them.
"""
from pathlib import Path
import re
import sys

root = Path(__file__).resolve().parents[1]
failures = []


def text(path):
    return (root / path).read_text(encoding='utf-8')


controller = text('Horos/Sources/CPRController.swift')
library = text('Horos/Sources/CurvedPathLibrary.swift')
checks = [
    ('pathLibrary.save(toFile: path)' in controller and 'if !pathLibrary.load(fromFile: path) { _ = self.importPatientSpaceCenterline(fromFile: path) }' in controller,
     'the window reads and writes its path file through its path library'),
    # Load Path and a file dropped ask before they drop a path by its name, as Reset does; the selector plug-ins call asks nothing.
    ('pathLibrary.open(file)' in controller.split('func performDragOperation(')[1].split('func saveBezierPath(')[0]
     and 'self.pathLibrary.open(file)' in controller.split('func loadBezierPath(')[1].split('func saveBezierPathToFile(')[0]
     and 'pathLibrary.replacePaths(withFile: file)' in controller.split('private func restoreCurvedPath(')[1].split('private func savedCurvedPathFile(')[0],
     'Reset, Load Path and a dropped file replace the paths without a question'),
    ('pathLibrary.paths], forKeys: ["type" as NSString, "curvedPath" as NSString, "paths" as NSString]' in controller
     and 'if let paths = last?["paths"] as? CurvedPathSet { pathLibrary.bringBack(paths) }' in controller
     and all('keepForUndo()' in library.split(f'func {name}(')[1].split('rebuildMenu()')[0] for name in ('showPath', 'addPath', 'renameShownPath', 'deleteShown')),
     'an undo does not bring back every path under its own name'),
    ('self.pathLibrary.savePaths(to: file)' in controller.split('func saveBezierPath(')[1].split('func loadBezierPath(')[0]
     and 'savePaths' not in controller.split('func windowWillClose(')[1].split('func ')[0]
     and 'alert.beginSheetModal(for: window, completionHandler: nil)' in library.split('func tell(')[1].split('// MARK: - The menu')[0],
     'a Save Path that failed is not told in a sheet, or the close of the window tells it'),
    ('names(missingFrom: read.paths, defaultName: Self.defaultName)' in library and 'beginSheetModal(for: window)' in library,
     'the paths a file does not have are not named in a sheet before it replaces them'),
    ('NSKeyedArchiver' not in controller.split('func saveBezierPathToFile')[1].split('func importPatientSpaceCenterline')[0],
     'the window no longer archives its one path itself'),
    ('written.store(archive, isEmpty: shown.nodes.count == 0, defaultName: Self.defaultName)' in library and 'written.fileData(defaultName: Self.defaultName)' in library
     and 'CurvedPathSet(fileData: data, defaultName: Self.defaultName)' in library, 'the file is the set\'s, the path shown as it is now'),
    ('NSKeyedUnarchiver.unarchivedObject(ofClass: CPRCurvedPath.self, from: archive)' in library and 'requiringSecureCoding: true' in library,
     'a path of the file is decoded as a curved path and nothing else'),
    ('guard let current = read.current, let path = Self.path(from: current.path) else { return nil }' in library,
     'a file with no path that opens is left to the import of points'),
    (all(f'func {name}' in library for name in ('showPath(at index: Int)', 'addPath(named name: String)', 'renameShownPath(to name: String)', 'deleteShown('))
     and library.count('storeShown()') >= 5, 'choosing, adding and renaming keep the path shown first'),
    ('controller?.showLoadedPath(path)' in library and 'func showLoadedPath(_ newCurvedPath: CPRCurvedPath)' in controller
     and 'self.setClippingRangeThicknessInMm(slabWithinEnds(Double(newCurvedPath.thickness)))' in controller,
     'a path chosen is shown through the window, with its slab'),
    ('NSToolbarItem.Identifier(CurvedPathLibrary.pathsItem), NSToolbarItem.Identifier(CurvedPathLibrary.coronaryMIPItem)' in controller
     and 'CurvedPathLibrary.pathsItem, CurvedPathLibrary.coronaryMIPItem, "tbCPRPathMode"' in controller
     and 'pathLibrary.configure(toolbarItem, as: itemIdent.rawValue)' in controller, 'the toolbar has the Paths menu and the Coronary MIP button'),
    ('viewer.copyVolumeData(&volumeData, andDCMPix: &copied' in library and 'VesselTube.mask(of: grid, around: paths, radius: tubeRadius)' in library
     and 'VesselTube.keep(mask, of: voxels, elsewhere: outside)' in library
     and 'VRController(pix: copied, files, volumeData, nil, viewer, style: "standard", mode: "MIP")' in library,
     'the coronary MIP is a MIP of a copy of the volume with the voxels outside the tube left out'),
    # A property is declared one level in; the volume is a local of the method that opens the MIP.
    (re.search(r'^    \S[^\n]*\bvar \w+: *(?:NSData|NSMutableArray|\[DCMPix\]|VRController)\b', library, re.M) is None
     and '(lastMIPKeptVoxels, lastMIPVolumeVoxels, lastMIPOutsideValue) = (' in library,
     'the path library keeps the volume of the coronary MIP after its window closes, or no longer counts its voxels'),
    ('guard !paths.isEmpty, let controller, let viewer = controller.viewer() else { NSSound.beep(); return }' in library, 'no path with a point, no MIP'),
    ('let phase = Int(controller.curMovieIndex)' in library and 'forMovieIndex: Int32(phase))' in library
     and 'viewer.horos_fileList(at: phase)' in library and 'viewer.curMovieIndex()' not in library,
     'the coronary MIP takes the voxels, the images and the files of the curved MPR\'s time point, not of the 2D viewer\'s'),
    ('controller.maxMovieIndex > 0 ? title + " · " + String(format: NSLocalizedString("Frame %ld", comment: ""), phase + 1) : title' in library,
     'the title of the coronary MIP names the time point in 4D only'),
    ('(ReconstructionPreferences.cprToolbarPathsInserted, [CurvedPathLibrary.pathsItem, CurvedPathLibrary.coronaryMIPItem], "tbStenosis")'
     in text('Horos/Sources/CPRToolbarAdditions.swift') and 'CPRToolbarAdditions.insertOnce(into: toolbar, store: self.preferenceStore)' in controller,
     'a toolbar saved before them gets the two items once, after Stenosis'),
    ('import IsiXImaging' in library and 'struct CurvedPathSet' not in library and 'enum VesselTube' not in library, 'the set and the tube are the module\'s'),
]
languages = sorted(p.name[:-6] for p in (root / 'Horos/Resources').glob('*.lproj') if (p / 'Localizable.strings').exists())
checks.append((len(languages) == 12, f'twelve catalogs: {languages}'))
for key in ('Path', 'Paths', 'New Path', 'Other…', 'Rename…', 'Delete Path', 'Coronary MIP', 'Coronary MIP Radius', '%@ mm around the paths',
            'Name of the path:', 'Coronary MIP: %@', 'Frame %ld', 'Replace the paths of this window?',
            'The file does not have these paths, which leave the window: %@. Undo brings them back.', 'Replace Paths', 'Keep Paths',
            'The path was not loaded', 'The path was not saved', 'The path of this window was not changed.', 'The file is damaged, or is not a path file.',
            'Its coordinates are not those of the patient: they are in voxels or pixels, or in a space that is not known.', 'Its coordinates are not in millimeters.',
            'One of its lines does not begin with the three coordinates of a point: x, y and z.', 'One of its coordinates is not a finite number.',
            'A path needs at least 3 points in different places.', 'Line %ld: %@'):
    checks.append((f'NSLocalizedString("{key}"' in library, f'the library shows the text {key!r}'))
    for language in languages:
        raw = (root / f'Horos/Resources/{language}.lproj/Localizable.strings').read_bytes()
        catalog = raw.decode('utf-16') if raw[:2] in (b'\xff\xfe', b'\xfe\xff') else raw.decode('utf-8')
        checks.append((f'"{key}" = ' in catalog, f'{language} has the text {key!r}'))
for ok, what in checks:
    if not ok:
        failures.append(what)
if failures:
    sys.exit('FAIL:\n' + '\n'.join(failures))
print(f'PASS: the curved MPR window keeps its paths in its path library and opens the coronary MIP from them; {len(languages)} catalogs have the texts')
