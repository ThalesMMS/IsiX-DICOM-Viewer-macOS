#!/usr/bin/env python3
"""Viewer asks Swift for projection vs 3D between t2DPoint ROIs on distinct slices."""
from pathlib import Path
import sys
root = Path(__file__).resolve().parents[1]
controller = (((root / 'Horos/Sources/ViewerController.m').read_text(encoding='latin1')) if (root / 'Horos/Sources/ViewerController.m').exists() else '')
header = (root / 'Horos/Sources/ViewerController.h').read_text(encoding='latin1')
pbx = (root / 'Horos.xcodeproj/project.pbxproj').read_text(encoding='utf-8')
xib = (root / 'Horos/Resources/en.lproj/Viewer.xib').read_text(encoding='latin1', errors='replace')
if '- (IBAction) measureBetweenSelectedSlices:' in controller:
    source = controller
    start = controller.index('- (IBAction) measureBetweenSelectedSlices:')
    needed = [
        'HorosROIIntersliceGeometry measureFrom',
        'measureBetweenSelectedSlices:',
        't2DPoint',
        'tText',
        'projectedDistance',
        'distance3D',
        'NSLocalizedString(@"%.2f mm projection / %.2f mm 3D (%@)"',
        'addToUndoQueue: @"roi"',
    ]
else:
    # The measure is Swift (ViewerController+ROIGeometry.swift); Objective-C
    # sees it by its @objc name, through the generated interface.
    source = (root / 'Horos/Sources/ViewerController+ROIGeometry.swift').read_text()
    header = source
    start = source.index('    @objc(measureBetweenSelectedSlices:)')
    needed = [
        'ROIIntersliceGeometry.measure(from:',
        'measureBetweenSelectedSlices:',
        '.t2DPoint',
        '.tText',
        'projectedDistance',
        'distance3D',
        'NSLocalizedString("%.2f mm projection / %.2f mm 3D (%@)"',
        'add(toUndoQueue: "roi")',
    ]
method = source[start:start + 3500]
missing = [item for item in needed if item not in source]
if missing:
    print('FAIL: ViewerController is missing', ', '.join(missing), file=sys.stderr)
    sys.exit(1)
if 'measureBetweenSelectedSlices:' not in header:
    print('FAIL: action is not declared on ViewerController', file=sys.stderr)
    sys.exit(1)
if 'measureBetweenSelectedSlices:' not in method:
    print('FAIL: could not isolate measureBetweenSelectedSlices:', file=sys.stderr)
    sys.exit(1)
if 'stringTex' in method or 'textString' in method or 'HorosROILabelPresentation' in method:
    print('FAIL: interslice measure must not touch the ROI label matrix', file=sys.stderr)
    sys.exit(1)
menus = controller
menu_action = 'measureBetweenSelectedSlices:'
if '-(NSMenu*)contextualMenuForROI:(ROI*)roi\n{' in controller:
    menu_roi = controller[controller.index('-(NSMenu*)contextualMenuForROI:(ROI*)roi\n{'):
                         controller.index('- (IBAction) generateGeometryFromSelectedLine:')]
    point_check = 'type == t2DPoint'
else:
    # The contextual menus are Swift: the viewer's ViewerContextualMenuBuilder.
    menus = (root / 'Horos/Sources/ViewerContextualMenuBuilder.swift').read_text()
    menu_roi = menus[menus.index('    func contextualMenu(for roi: ROI?'):menus.index('    func removeROI(of source:')]
    menu_action = 'ViewerController.measureBetweenSelectedSlices(_:)'
    point_check = 'type == .t2DPoint'
if menu_action not in menu_roi:
    print('FAIL: point ROI contextual menu does not offer interslice measure', file=sys.stderr)
    sys.exit(1)
if point_check not in menu_roi:
    print('FAIL: ROI contextual menu does not special-case a 2D point', file=sys.stderr)
    sys.exit(1)
if menu_action not in menus[menus.index('/******************* Tools menu ***************************/'):
                            menus.index('/******************* WW/WL menu items **********************/')]:
    print('FAIL: image contextual menu does not offer interslice measure', file=sys.stderr)
    sys.exit(1)
if 'frameOfReference: frameOfReference(of: record.pix as? DCMPix))' not in source:
    print('FAIL: the pair is chosen without the Frame of Reference of its images', file=sys.stderr)
    sys.exit(1)
if 'ROIIntersliceSelection.sharesPositions(study: viewer.studyInstanceUID(), withStudy: fused.studyInstanceUID(),' not in source:
    print('FAIL: a fused viewer takes part whatever its study', file=sys.stderr)
    sys.exit(1)
validation = (root / 'Horos/Sources/ViewerMenuValidation.swift').read_text()
if 'viewer.horosPickInterslicePreferred(item.representedObject as? ROI,' not in validation:
    print('FAIL: the menu is not enabled by the pair the measure would take', file=sys.stderr)
    sys.exit(1)
if 'ROIIntersliceGeometry.swift' not in pbx:
    print('FAIL: ROIIntersliceGeometry.swift is not in the app target', file=sys.stderr)
    sys.exit(1)
if 'measureBetweenSelectedSlices' in xib:
    print('FAIL: Viewer.xib must stay untouched', file=sys.stderr)
    sys.exit(1)
print('PASS: viewer measures two slice points through Swift and labels projection vs 3D')
