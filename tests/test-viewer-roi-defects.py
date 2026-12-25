#!/usr/bin/env python3
"""Defects of the 2D viewer's ROI block kept by its translation to Swift.

The Swift methods are taken as they stand from ViewerController+ROI.swift and
ViewerController+ROI+Editing.swift, with the files' own helpers, and compiled
with swiftc as an extension of an Objective-C double of ViewerController, with
doubles of ROI and MyPoint, beside the real HorosObjCException. The façades of
ViewerController+ROI+Editing.swift are compiled with the types they go through
(ViewerShownROIs, the order of ViewerROISelection, the morphing of
ViewerROIQueries) and the rules of IsiXROI they use (ROIGroups for the order,
ROIPlanarGeometry for interpolation, ROIPropagationPlan for the ranges and
the time point). The names a viewer
offers are ViewerROINames (ViewerController+ROI.swift) over the rule of
ROINameCatalog (IsiXPreferences), and the layer's bounds are ROIFromMask's
(IsiXROI), compiled from those modules' files:

- -sendToBackROI: moves an ungrouped ROI to the end of its slice, where it
  removed it, and keeps the order of a group, which it reversed;
- -roiMorphingBetween:and:ratio: preserves the input ROIs, aligns winding
  and start vertices, and keeps straight corners and open endpoints. Between
  two smoothed contours of different numbers of vertices it keeps the area of
  the curves drawn, not that of the polygons of their vertices;
  ROIVolumeGeometry integrates all three planes at 1 mm per pixel;
- -setRoiList:array: stores the array through the setter that retains it
  before releasing the one it holds (a source check: the run, under
  NSZombieEnabled, keeps the array alive before and after the fix);
- -generateROINamesArray skips a ROI without a name, where adding the nil name
  raised;
- the range of -roiPropagate: reaches the first image for a destination before
  it, where nothing was propagated, and reaches the image the panel names ("up
  to image number:", counted from 1 as the viewer shows it, from the other end
  when the data is flipped) in both directions, where it was left out after the
  current image and one more image was taken before it;
- the range of -roiPropagateSlab: is the thick slab the viewer shows, which
  is centred on the current image and kept inside the series (IsiXImaging's
  ThickSlabSpan, compiled with it): the ROIs go to the images the slab is made
  of, where they went to the stack images from the current one on;
- -roiList: and -setRoiList:array: stay inside the C array when the viewer has
  no movie frame, where maxMovieIndex - 1 made the index -1;
- -roiLoadFromFiles: gives each file to the importer of its own extension
  (ViewerROIFiles), where the last file's extension chose the importer for all;
- -createLayerROIFromROI: takes its bounds from the finite points
  (ROIFromMask.Layer), where a NaN first point made the bitmap nil and the loop
  wrote through NULL, and gives up when the bitmap has no buffer.

-loadROI: with an archive holding something else than ROIs is checked by
test-roi-volume-persistence.py, which runs it with its database doubles.
`<git revision>` as an optional argument reads the sources from that revision,
the negative control.
"""
from pathlib import Path
import os
import re
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None
if shutil.which('xcrun') is None:
    print('needs xcrun and the macOS SDK', file=sys.stderr)
    raise SystemExit(2)


def read(name):
    path = f'Horos/Sources/{name}'
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}']).decode('utf-8')
    return (root / path).read_text(encoding='utf-8')


def read_module(name):
    """A file of Modules/, or nothing in a revision that does not have it."""
    path = f'Modules/{name}'
    if revision:
        shown = subprocess.run(['git', '-C', str(root), 'show', f'{revision}:{path}'], capture_output=True)
        return shown.stdout.decode('utf-8') if shown.returncode == 0 else ''
    return (root / path).read_text(encoding='utf-8')


editing = read('ViewerController+ROI+Editing.swift')
first_half = read('ViewerController+ROI.swift')
failures = []


def method(source, selector):
    """The Swift method from @objc(selector) up to the next @objc( or the end of the extension."""
    marker = '    @objc(' + selector + ')\n'
    assert marker in source, f'missing implementation: {marker.strip()}'
    start = source.index(marker)
    ends = [i for i in (source.find('\n    @objc(', start + 1), source.find('\n}\n', start)) if i != -1]
    return source[start:min(ends) + 1]


def helper(source, name):
    """A fileprivate helper of `source`, or one that answers nothing useful when it is missing."""
    match = re.search(r'(?:@inline\(__always\)\n)?fileprivate func ' + name + r'\b.*?\n}\n', source, re.S)
    if match is None:
        failures.append(f'missing helper {name}')
        return ('fileprivate func roiImportGroups(_ urls: [URL]) -> (json: [String], xml: [String], series: [String], roi: [String]) '
                '{ return ([], [], [], []) }\n')
    return match.group(0)


def top_level(source, name):
    """A top-level function of `source` (fileprivate or not), up to its closing brace."""
    match = re.search(r'(?:@MainActor )?(?:fileprivate )?func ' + name + r'\b.*?\n}\n', source, re.S)
    if match is None:
        failures.append(f'missing function {name}')
        return ''
    return match.group(0)


def type_body(source, declaration):
    """The type that `declaration` opens, up to its closing brace at the start of a line."""
    at = source.find(declaration)
    if at < 0:
        failures.append(f'missing {declaration}')
        return ''
    return source[at:source.index('\n}\n', at) + 3]


def static(source, name):
    """A static function of an enum of `source`, up to its closing brace."""
    match = re.search(r'\n(    static func ' + name + r'\b.*?\n    }\n)', source, re.S)
    if match is None:
        failures.append(f'missing static func {name}')
        return ''
    return match.group(1)


# Source checks where the method cannot run without the app (a panel, a DCMPix).
load_files = method(first_half, 'roiLoadFromFiles:')
choose = static(first_half, 'chooseAndLoad')
if 'ViewerROIFiles.chooseAndLoad(into: self)' not in load_files or 'lastURL' in choose \
        or 'load(panel.urls, into: viewer)' not in choose:
    failures.append('-roiLoadFromFiles: must give every chosen file to the importer of its extension')
if 'roiImportGroups(urls)' not in static(first_half, r'load(?=\(_ urls)'):
    failures.append('the chosen files must be grouped by roiImportGroups')
layer = static(first_half, 'layer')
if 'ViewerROICreation.layer(from: roi, in: self)' not in method(first_half, 'createLayerROIFromROI:') \
        or 'ROIFromMask.Layer(locations: locations, count: count)' not in layer:
    failures.append('-createLayerROIFromROI: must take its bounds from the finite points')
if not re.search(r'guard let bitmap = NSBitmapImageRep\(.*?\n\s*let pixels = bitmap\.bitmapData else \{ return nil \}', layer, re.S):
    failures.append('-createLayerROIFromROI: must not write when the bitmap has no buffer')
# The range of the propagation to an image is ROIPropagationPlan's (IsiXROI),
# over the image number typed in the panel; the range of the propagation
# through the slab is the slab the viewer shows (ThickSlabSpan, IsiXImaging).
propagate = method(editing, 'roiPropagate:')
propagate_sheet = static(editing, r'endSheet(?=\(_ tag: Int, sender: Any\?, in viewer: ViewerController\) \{\n        viewer\.horos_roiPropaWindow)')
if 'ViewerROIPropagation.endSheet(' not in propagate \
        or not re.search(r'ROIPropagationPlan\.imageRange\(current: shown\.index, imageNumber: imageNumber, count: count,\s*'
                         r'flipped: viewer\.horos_imageView\?\.flippedData \?\? false\)', propagate_sheet) \
        or 'cInt32(viewer.horos_roiPropaDest?.floatValue ?? 0)' not in propagate_sheet:
    failures.append('-roiPropagate: must take its range from the typed image number with ROIPropagationPlan.imageRange')
propagate_slab = method(editing, 'roiPropagateSlab:')
slab = static(editing, 'propagateThroughSlab')
if 'ViewerROIPropagation.propagateThroughSlab(in: self)' not in propagate_slab \
        or not re.search(r'ThickSlabSpan\(images: stack, at: shown\.index, of: count,\s*'
                         r'towardsStart: viewer\.horos_imageView\?\.flippedData \?\? false\)', slab) \
        or 'range: slab.first..<(slab.last + 1)' not in slab \
        or not 0 < slab.find('guard stack >= 2 else') < slab.find('ThickSlabSpan('):
    failures.append('-roiPropagateSlab: must take its range from the slab the viewer shows (ThickSlabSpan), once it knows there is one')

# -setRoiList:array: stores the array through the retaining setter, which
# retains the new array before it releases the old one. Released first, the
# array given back was freed when the controller alone held it; in the Swift
# translation a local strong reference happens to keep it alive, which the
# optimizer may drop, so the run below cannot show the defect by itself.
set_roi_list = method(editing, 'setRoiList:array:')
if 'horos_setRoiList(a, at: ROIPropagationPlan.movieIndex(i, movieCount: Int(horos_maxMovieIndex)))' not in set_roi_list \
        or 'release()' in set_roi_list:
    failures.append('-setRoiList:array: must store the array through horos_setRoiList')
ivars_path = root / 'Horos/Sources/ViewerController+SwiftIvars.m'
if revision or ivars_path.exists():
    ivars = ivars_path.read_text(encoding='latin1') if not revision else \
        subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:Horos/Sources/ViewerController+SwiftIvars.m']).decode('latin1')
    setter = re.search(r'- \(void\)horos_setRoiList:.*?\n}', ivars, re.S)
    retains_first = setter is not None and re.search(r'\[value retain\];\s*\[roiList\[index\] release\];', setter.group(0))
else:
    # The class is Swift: horos_setRoiList stores through the manually
    # retained slots of ViewerControllerStorage.swift.
    series_state = (root / 'Horos/Sources/ViewerController+SeriesState.swift').read_text()
    storage = (root / 'Horos/Sources/ViewerControllerStorage.swift').read_text()
    slot_set = re.search(r'    func set\(_ value: Value\?, at index: Int\) \{\n(.*?)\n    \}', storage, re.S)
    retains_first = ('func horos_setRoiList(_ value: NSMutableArray?, at index: Int) { ViewerFrameListFields.roiList(of: self).set(value, at: index) }' in series_state
                     and slot_set is not None
                     and re.search(r'\.retain\(\)\.toOpaque\(\) \}\n\s*if let old = slots\[index\] \{ Unmanaged<Value>\.fromOpaque\(old\)\.release\(\) \}',
                                   slot_set.group(1)))
if not retains_first:
    failures.append('horos_setRoiList:at: must retain the new array before releasing the old one')

# The façades of the ROI order, the lists and the morphing, with the types
# they go through (ViewerShownROIs, ViewerROISelection's order, ViewerROIQueries),
# their helpers, and the rules of IsiXROI (ROIGroups, ROIPropagationPlan),
# compiled from the module's files.
undo = read('ViewerController+UndoQueue.swift')
selection = type_body(editing, '@MainActor enum ViewerROISelection {')
queries = type_body(editing, '@MainActor enum ViewerROIQueries {')
geometry = read('ROI+Geometry.swift')


def private_static(source, name):
    match = re.search(r'\n(    private static func ' + name + r'\b.*?\n    }\n)', source, re.S)
    if match is None:
        failures.append(f'missing private static func {name}')
        return ''
    return match.group(1)


editing_swift = ('import AppKit\n\n'
                 + 'extension ROI {\n' + static(geometry, 'points') + static(geometry, 'point') + static(geometry, 'myPoints') + '}\n'
                 + top_level(undo, 'viewerRaiseNilInsertion') + '\n'
                 + top_level(undo, 'viewerArrayAdd') + '\n'
                 + type_body(editing, '@MainActor struct ViewerShownROIs {') + '\n'
                 + '@MainActor enum ViewerROISelection {\n' + static(selection, 'bringToFront') + static(selection, 'sendToBack')
                 + private_static(selection, 'raiseForNil') + '}\n\n'
                 # The finders by name read DCMPix, which the doubles leave out.
                 + '@MainActor enum ViewerROIQueries {\n' + static(queries, 'isoContour') + static(queries, 'morphing')
                 + (private_static(queries, 'contour') if 'private static func contour(' in queries else '')
                 + private_static(queries, 'polygon') + private_static(queries, 'styled') + '}\n'
                 + '\n@MainActor public extension ViewerController {\n'
                 + ''.join(method(editing, selector) for selector in (
                     'roiList:', 'setRoiList:array:', 'isoContourROI:numberOfPoints:', 'roiMorphingBetween:and:ratio:',
                     'bringToFrontROI:', 'sendToBackROI:'))
                 + '}\n' + r'''
@_cdecl("probe_contour_volume")
func probeContourVolume(_ a: ROI, _ middle: ROI, _ b: ROI) -> Double {
    let slices = [a, middle, b].enumerated().map { index, roi in
        let points = ROI.points(of: roi.points)
        let area = points.withUnsafeBufferPointer { ROIPlanarGeometry.area(ofPolygon: $0.baseAddress, count: $0.count) }
        return ROIVolumeSlice(areaCm2: Double(area) / 100, originX: 0, originY: 0, originZ: Double(10 + 5 * index),
                              normalX: 0, normalY: 0, normalZ: 1, componentCount: 1, maskPixelCount: 0, pixelAreaMm2: 1,
                              spacingBetweenSlicesMm: 5)
    }
    return ROIVolumeGeometry.volume(from: slices, seriesOrigins: nil, interpolateMissing: false, meshPointCount: 0)?.volumeCm3 ?? 0
}

/// The outline of `roi` as the application samples it (-splinePoints:), put in `outline`.
@_cdecl("probe_spline_points")
func probeSplinePoints(_ roi: ROI, _ scale: Float, _ outline: NSMutableArray) {
    var points = ROI.points(of: roi.points)
    if roi.isSpline, points.count >= 3, [.tOPolygon, .tCPolygon, .tPencil].contains(roi.type) {
        if roi.type != .tOPolygon { points.append(points[0]) }
        points = ROISpline.smooth(points, scale: Double(scale)).points
    }
    outline.addObjects(from: ROI.myPoints(points) as! [Any])
}

@_cdecl("probe_area")
func probeArea(_ roi: ROI) -> Double {
    ROI.points(of: roi.splinePoints()).withUnsafeBufferPointer { Double(ROIPlanarGeometry.area(ofPolygon: $0.baseAddress, count: $0.count)) }
}

@_cdecl("probe_propagation_range")
func probePropagationRange(_ pos: Int, _ imageNumber: Int, _ count: Int, _ flipped: Bool,
                           _ start: UnsafeMutablePointer<Int>, _ upTo: UnsafeMutablePointer<Int>) {
    let range = ROIPropagationPlan.imageRange(current: pos, imageNumber: imageNumber, count: count, flipped: flipped)
    start.pointee = range.lowerBound
    upTo.pointee = range.upperBound
}

@_cdecl("probe_slab_range")
func probeSlabRange(_ pos: Int, _ stack: Int, _ count: Int, _ flipped: Bool,
                    _ start: UnsafeMutablePointer<Int>, _ upTo: UnsafeMutablePointer<Int>) {
    let slab = ThickSlabSpan(images: stack, at: pos, of: count, towardsStart: flipped)
    let range = slab.first..<(slab.last + 1)
    start.pointee = range.lowerBound
    upTo.pointee = range.upperBound
}
''')

# The names: ViewerROINames over the slice lists, with the default names of a
# plugin, and the rule of ROINameCatalog; the catalog's keys stay in its module.
catalog = read_module('IsiXPreferences/Sources/ROINameCatalog.swift')
names_rule = re.search(r'\n(    public static func names\(.*?\n    }\n)', catalog, re.S)
if names_rule is None:
    failures.append('missing ROINameCatalog.names(defaults:found:)')
state = read('ViewerController+ROIState.swift')
viewer_names = first_half[first_half.index('@MainActor enum ViewerROINames {'):first_half.index('// MARK: - Files')]
# The title of a window about them reads the series, which the doubles leave out.
viewer_names = re.sub(r'\n    /// What tells the series .*?\n    }\n(?=}\n)', '', viewer_names, flags=re.S)
first_half_swift = ('import AppKit\n\n'
                    + 'enum ROINameCatalog {\n    static let separator = "-"\n' + (names_rule.group(1) if names_rule else '') + '}\n\n'
                    + viewer_names.replace('static var defaults: NSArray? = nil', 'static var defaults: NSArray? = ["Liver"]')
                    + state[state.index('/// The ROI lists of one time point of a viewer'):]
                    + helper(first_half, 'roiImportGroups') + '\n'
                    + '@MainActor extension ViewerController {\n' + method(first_half, 'generateROINamesArray') + '}\n' + r'''
@_cdecl("probe_first_half_helpers")
func probeFirstHalfHelpers() -> Int32 {
    var failures: Int32 = 0
    func check(_ condition: Bool, _ message: String) {
        if !condition { print("FAIL: \(message)"); failures += 1 }
    }

    let urls = ["/a/one.json", "/a/two.xml", "/a/three.rois_series", "/a/four.roi", "/a/five.rois_series",
                "/a/six.ROI", "/a/seven.XML"].map { URL(fileURLWithPath: $0) }
    let groups = roiImportGroups(urls)
    check(groups.json == ["/a/one.json"], "the JSON file goes to the interchange importer")
    check(groups.xml == ["/a/two.xml", "/a/seven.XML"], "the XML files go to the XML importer")
    check(groups.series == ["/a/three.rois_series", "/a/five.rois_series"], "every .rois_series file is read")
    check(groups.roi == ["/a/four.roi", "/a/six.ROI"], "the .roi files go to the .roi importer")

    var nanFirst: [Float] = [.nan, .nan, 2, 3, 5, 7, .infinity, 1]
    let bounds = ROIFromMask.Layer(locations: &nanFirst, count: 4)
    check(bounds != nil && bounds!.minX == 2 && bounds!.minY == 3 && bounds!.maxX == 5 && bounds!.maxY == 7,
          "the bounds come from the finite points")
    var allNaN: [Float] = [.nan, 1, 2, .nan]
    check(ROIFromMask.Layer(locations: &allNaN, count: 2) == nil, "no finite point gives no bounds")
    var plain: [Float] = [4, 1, 2, 6, 3, 3]
    let plainBounds = ROIFromMask.Layer(locations: &plain, count: 3)
    check(plainBounds != nil && plainBounds!.minX == 2 && plainBounds!.minY == 1 && plainBounds!.maxX == 4 && plainBounds!.maxY == 6,
          "finite points keep their bounds")
    return failures
}
''')

HEADER = r'''
#pragma clang diagnostic ignored "-Wnullability-completeness"
#import <Cocoa/Cocoa.h>
#import "HorosObjCException.h"

// Spelled as in DCMView.h and the ROI.
typedef NS_ENUM(short, ToolMode) {
    tWL = 0, tTranslate, tZoom, tRotate, tNext, tMesure, tROI, t3DRotate, tCross, tOval, tOPolygon, tCPolygon,
    tAngle, tText, tArrow, tPencil, t3Dpoint, t3DCut, tCamera3D, t2DPoint, tPlain
};
enum { ROI_sleep = 0, ROI_drawing = 1, ROI_selected = 2, ROI_selectedModify = 3 };

@interface MyPoint : NSObject <NSCopying>
@property(assign) NSPoint point;
+ (nonnull MyPoint*)point:(NSPoint)a NS_SWIFT_NAME(point(_:)); // MyPoint is Swift in the app (MyPoint.swift)
- (nonnull instancetype)initWithPoint:(NSPoint)a;
@end

@interface ROI : NSObject <NSCopying>
@property ToolMode type;
@property(copy) NSString *name;
@property NSTimeInterval groupID;
@property(retain) NSMutableArray *points;
@property(nonatomic, setter=setColor:) RGBColor rgbcolor;
@property(nonatomic) float opacity;
@property(nonatomic) float thickness;
@property(assign) BOOL isSpline;
@property BOOL isAliased;
@property BOOL locked;
@property NSRect rect;
@property NSInteger roImode;
- (NSPoint)pointAtIndex:(NSUInteger)index;
- (void)addPoint:(NSPoint)point;
- (NSMutableArray*)splinePoints;
- (NSMutableArray*)splinePoints:(float)scale;
+ (NSPoint)pointBetweenPoint:(NSPoint)a and:(NSPoint)b ratio:(float)r;
+ (NSMutableArray*)resamplePoints:(NSArray*)points number:(int)no;
@end

@interface ProbeView : NSObject
@property NSInteger curImage;
@end

@interface ViewerController : NSObject
@property BOOL defaultSpline;
- (nullable NSMutableArray*)horos_pixListAt:(NSInteger)index;
- (nullable NSMutableArray*)horos_roiListAt:(NSInteger)index;
- (void)horos_setRoiList:(nullable NSMutableArray*)value at:(NSInteger)index;
- (void)horos_assignRoiList:(nullable NSMutableArray*)value at:(NSInteger)index;
@property(assign) short horos_curMovieIndex;
@property(assign) short horos_maxMovieIndex;
@property(retain, nullable) ProbeView* horos_imageView;
@property(retain, nullable) NSArray<NSString *>* horos_ROINamesArray;
- (ROI*)horos_unretainedNewROI:(ToolMode)type;
- (ROI*)convertBrushROItoPolygon:(ROI*)selectedROI numPoints:(int)numPoints;
- (ROI*)convertPolygonROItoBrush:(ROI*)selectedROI;
@end
'''

DRIVER = r'''
#import "Harness.h"
#include <stdio.h>
#include <stdlib.h>

static int failures;
#define CHECK(condition, message) do { if (!(condition)) { fprintf(stderr, "FAIL: %s (line %d)\n", message, __LINE__); failures++; } } while(0)

extern void probe_propagation_range(NSInteger pos, NSInteger imageNumber, NSInteger count, BOOL flipped,
                                    NSInteger *start, NSInteger *upTo);
extern void probe_slab_range(NSInteger pos, NSInteger stack, NSInteger count, BOOL flipped,
                             NSInteger *start, NSInteger *upTo);
extern int probe_first_half_helpers(void);
extern double probe_contour_volume(ROI *a, ROI *middle, ROI *b);
extern double probe_area(ROI *roi);
extern void probe_spline_points(ROI *roi, float scale, NSMutableArray *outline);

// The Swift methods, as the Objective-C of the app sees them.
@interface ViewerController (ROI)
- (NSMutableArray*)roiList:(long)i;
- (void)setRoiList:(long)i array:(NSMutableArray*)a;
- (ROI*)roiMorphingBetween:(ROI*)a and:(ROI*)b ratio:(float)ratio;
- (void)bringToFrontROI:(ROI*)roi;
- (void)sendToBackROI:(ROI*)roi;
- (NSMutableArray*)generateROINamesArray;
@end

@implementation MyPoint
+ (MyPoint*)point:(NSPoint)a { return [[[self alloc] initWithPoint:a] autorelease]; }
- (id)initWithPoint:(NSPoint)a { if ((self = [super init])) self.point = a; return self; }
- (id)copyWithZone:(NSZone *)zone { return [[MyPoint point:self.point] retain]; }
@end

// The parts of the ROI these methods rely on: a rectangle and an oval compute
// their points from their rect, and ignore -setPoints:; a copy copies the
// points.
@implementation ROI {
    NSMutableArray *_points;
}
- (id)init { if ((self = [super init])) _points = [NSMutableArray new]; return self; }
- (void)dealloc { [_points release]; [_name release]; [super dealloc]; }
- (NSMutableArray*)points {
    if (self.type == tROI || self.type == tOval) {
        NSMutableArray *a = [NSMutableArray array];
        for (int i = 0; i < 8; i++) {
            double angle = i * 2 * M_PI / 8;
            [a addObject:[MyPoint point:NSMakePoint(self.rect.origin.x + self.rect.size.width * cos(angle),
                                                    self.rect.origin.y + self.rect.size.height * sin(angle))]];
        }
        return a;
    }
    return _points;
}
- (void)setPoints:(NSMutableArray*)pts {
    if (self.locked || self.type == tROI || self.type == tOval || self.type == t2DPoint) return;
    NSArray *copy = [[pts copy] autorelease];
    [_points removeAllObjects]; [_points addObjectsFromArray:copy];
}
- (NSPoint)pointAtIndex:(NSUInteger)index { return [[self.points objectAtIndex:index] point]; }
- (void)addPoint:(NSPoint)point { [_points addObject:[MyPoint point:point]]; }
- (NSMutableArray*)splinePoints { return [self splinePoints:5]; }
- (NSMutableArray*)splinePoints:(float)scale {
    NSMutableArray *outline = [NSMutableArray array];
    probe_spline_points(self, scale, outline);
    return outline;
}
+ (NSPoint)pointBetweenPoint:(NSPoint)a and:(NSPoint)b ratio:(float)r {
    return NSMakePoint(a.x + (b.x - a.x) * r, a.y + (b.y - a.y) * r);
}
+ (NSMutableArray*)resamplePoints:(NSArray*)points number:(int)no {
    NSMutableArray *a = [NSMutableArray array];
    for (int i = 0; i < no && points.count; i++) [a addObject:[[points[i * points.count / no] copy] autorelease]];
    return a;
}
- (id)copyWithZone:(NSZone *)zone {
    ROI *c = [ROI new];
    c.type = self.type; c.name = self.name; c.rect = self.rect; c.groupID = self.groupID;
    c.rgbcolor = self.rgbcolor; c.opacity = self.opacity; c.thickness = self.thickness;
    c.isSpline = self.isSpline; c.isAliased = self.isAliased; c.locked = self.locked;
    for (MyPoint *p in _points) [c->_points addObject:[[p copy] autorelease]];
    return c;
}
@end

@implementation ProbeView @end

// Indexes of roiList outside its slots, which the app's C array does not check.
static int outsideRoiList;

@implementation ViewerController {
    NSMutableArray *roiList[4], *pixList[4];
}
@synthesize horos_curMovieIndex, horos_maxMovieIndex, horos_imageView, horos_ROINamesArray;
- (NSMutableArray*)horos_pixListAt:(NSInteger)index { return pixList[index]; }
- (NSMutableArray*)horos_roiListAt:(NSInteger)index {
    if (index < 0 || index >= 4) { outsideRoiList++; return nil; }
    return roiList[index];
}
// As ViewerController+SwiftIvars.m does it.
- (void)horos_setRoiList:(NSMutableArray*)value at:(NSInteger)index {
    if (index < 0 || index >= 4) { outsideRoiList++; return; }
    [value retain]; [roiList[index] release]; roiList[index] = value;
}
- (void)horos_assignRoiList:(NSMutableArray*)value at:(NSInteger)index { roiList[index] = value; }
- (void)probeSetPixList:(NSMutableArray*)value at:(NSInteger)index { [pixList[index] release]; pixList[index] = [value retain]; }
- (ROI*)horos_unretainedNewROI:(ToolMode)type { ROI *r = [[ROI new] autorelease]; r.type = type; r.isSpline = self.defaultSpline; return r; }
- (ROI*)convertBrushROItoPolygon:(ROI*)selectedROI numPoints:(int)numPoints { return nil; }
- (ROI*)convertPolygonROItoBrush:(ROI*)selectedROI { return selectedROI; }
@end

static ROI *roi(NSString *name, ToolMode type, NSTimeInterval group) {
    ROI *r = [[ROI new] autorelease]; r.name = name; r.type = type; r.groupID = group;
    return r;
}

static NSString *names(NSArray *rois) {
    NSMutableArray *a = [NSMutableArray array];
    for (ROI *r in rois) [a addObject:r.name];
    return [a componentsJoinedByString:@" "];
}

static ViewerController *viewer(NSArray *slice) {
    ViewerController *v = [[ViewerController new] autorelease];
    v.horos_maxMovieIndex = 1; v.horos_imageView = [[ProbeView new] autorelease];
    [v horos_setRoiList:[NSMutableArray arrayWithObject:[[slice mutableCopy] autorelease]] at:0];
    [v probeSetPixList:[NSMutableArray arrayWithObject:@"pix"] at:0];
    return v;
}

// A smoothed contour of `count` vertices on a circle of radius 20.
static ROI *circle(int count, double start) {
    ROI *r = roi(@"circle", tCPolygon, 0);
    r.isSpline = YES;
    for (int i = 0; i < count; ++i) {
        double angle = start + i * 2 * M_PI / count;
        [r addPoint:NSMakePoint(50 + 20 * cos(angle), 50 + 20 * sin(angle))];
    }
    return r;
}

static void checkSmoothedContours(ViewerController *v) {
    int pairs[][2] = {{6, 8}, {6, 7}, {8, 9}, {8, 6}, {8, 8}};
    v.defaultSpline = YES;
    for (int i = 0; i < 5; ++i) {
        BOOL same = pairs[i][0] == pairs[i][1];
        // Vertices paired one to one are interpolated as they are: turned apart, they would draw nearer the centre.
        ROI *a = circle(pairs[i][0], 0), *b = circle(pairs[i][1], same ? 0 : 0.3), *middle = [v roiMorphingBetween:a and:b ratio:0.5];
        double expected = (probe_area(a) + probe_area(b)) / 2, area = middle ? probe_area(middle) : 0;
        if (fabs(area - expected) >= expected / 100) {
            fprintf(stderr, "FAIL: between circles of %d and %d vertices, of %.1f square pixels, the contour has %.1f\n", pairs[i][0], pairs[i][1], expected, area);
            failures++;
        }
        CHECK(middle.isSpline == same, "only a contour made of vertices is smoothed again");
        CHECK(same ? middle.points.count == 8 : middle.points.count < 600, "the vertices are kept, or the curve is sampled about twice a pixel");
        CHECK(a.isSpline && b.isSpline && (int) a.points.count == pairs[i][0] && (int) b.points.count == pairs[i][1], "the smoothed contours stay as drawn");
    }
}

static void checkContours(ViewerController *v) {
    NSPoint corners[] = {{10, 10}, {30, 10}, {30, 30}, {10, 30}};
    v.defaultSpline = YES;
    for (int n = 0; n < 9; ++n) {
        int step = n < 4 ? 1 : -1, dx = n == 8 ? 8 : 0;
        ROI *a = roi(@"square", tCPolygon, 0), *b = roi(@"square", tCPolygon, 0);
        NSPoint target[4];
        for (int i = 0; i < 4; ++i) {
            target[i] = corners[(n + 4 + step * i) % 4];
            target[i].x += dx;
            [a addPoint:corners[i]];
            [b addPoint:target[i]];
        }
        a.locked = YES;
        ROI *middle = [v roiMorphingBetween:a and:b ratio:0.5];
        CHECK(middle.type == tCPolygon && !middle.isSpline && middle.points.count == 4,
              "a square keeps its four corners and its own spline setting");
        CHECK(middle && probe_contour_volume(a, middle, b) == 4, "400 square millimetres at Z10, Z15 and Z20 give 4 cm3");
        CHECK(a.locked && !a.isSpline && !b.isSpline && a.points.count == 4 && b.points.count == 4,
              "the endpoint styles and point counts stay intact");
        for (int i = 0; i < 4; ++i) {
            NSPoint expected = corners[i]; expected.x += dx * 0.5;
            CHECK(middle.points.count == 4 && NSEqualPoints([middle pointAtIndex:i], expected),
                  "all starts and windings give the same translated square");
            CHECK(NSEqualPoints([a pointAtIndex:i], corners[i]) && NSEqualPoints([b pointAtIndex:i], target[i]),
                  "the input points retain their positions and drawing order");
        }
    }

    ROI *a = roi(@"path", tOPolygon, 0), *b = roi(@"path", tOPolygon, 0);
    NSPoint path[] = {{25, 10}, {5, 15}, {15, 25}};
    for (int i = 0; i < 3; ++i) {
        [a addPoint:path[i]];
        [b addPoint:NSMakePoint(path[2 - i].x + 8, path[2 - i].y)];
    }
    for (int spline = 0; spline <= 1; ++spline) {
        a.isSpline = b.isSpline = spline;
        v.defaultSpline = !spline;
        ROI *middle = [v roiMorphingBetween:a and:b ratio:0.25];
        CHECK(middle.type == tOPolygon && middle.isSpline == spline && middle.points.count == 3,
              "an open path keeps its type, controls and spline choice");
        for (int i = 0; i < 3; ++i) {
            CHECK(middle.points.count == 3 && NSEqualPoints([middle pointAtIndex:i], NSMakePoint(path[i].x + 2, path[i].y)),
                  "an open path starts and ends at the corresponding endpoints");
        }
    }
}

int main(void) { @autoreleasepool {
    // -sendToBackROI: and -bringToFrontROI:
    ROI *a = roi(@"a", tOval, 0), *b = roi(@"b", tOval, 0), *c = roi(@"c", tOval, 0);
    ViewerController *v = viewer(@[a, b, c]);
    [v sendToBackROI:a];
    CHECK([names([v roiList:0][0]) isEqual:@"b c a"], "an ungrouped ROI sent to back stays, at the end");
    [v bringToFrontROI:a];
    CHECK([names([v roiList:0][0]) isEqual:@"a b c"], "an ungrouped ROI brought to front goes first");
    ROI *g1 = roi(@"g1", tOval, 7), *g2 = roi(@"g2", tOval, 7), *x = roi(@"x", tOval, 0), *g3 = roi(@"g3", tOval, 7);
    v = viewer(@[g1, x, g2, g3]);
    [v sendToBackROI:g2];
    CHECK([names([v roiList:0][0]) isEqual:@"x g1 g2 g3"], "a group sent to back keeps its order");
    [v bringToFrontROI:g2];
    CHECK([names([v roiList:0][0]) isEqual:@"g1 g2 g3 x"], "a group brought to front keeps its order");

    // -roiMorphingBetween:and:ratio: leaves its inputs as they were.
    ROI *oval = roi(@"oval", tOval, 0); oval.rect = NSMakeRect(10, 10, 4, 4); oval.isSpline = YES;
    ROI *rect = roi(@"rect", tROI, 0); rect.rect = NSMakeRect(20, 20, 6, 6); rect.isSpline = YES; rect.locked = YES;
    ROI *morphed = [v roiMorphingBetween:oval and:rect ratio:0.5];
    CHECK(morphed != nil && morphed.type == tCPolygon, "the morphed ROI is a closed polygon");
    CHECK(oval.type == tOval && oval.points.count == 8, "the first input stays an oval");
    CHECK(rect.type == tROI && rect.isSpline && rect.locked, "the second input stays a locked rectangle with its spline setting");
    ROI *length = roi(@"length", tMesure, 0);
    [length.points addObject:[MyPoint point:NSMakePoint(0, 0)]]; [length.points addObject:[MyPoint point:NSMakePoint(10, 0)]];
    ROI *polygon = roi(@"polygon", tCPolygon, 0);
    for (int i = 0; i < 3; i++) [polygon.points addObject:[MyPoint point:NSMakePoint(i, i * i)]];
    morphed = [v roiMorphingBetween:length and:polygon ratio:0.25];
    CHECK(morphed != nil && morphed.type == tOPolygon, "a length morphs as an open polygon");
    CHECK(length.type == tMesure && length.points.count == 2, "the length stays a length of two points");
    CHECK(polygon.points.count == 3, "the polygon keeps its points");
    checkContours(v);
    checkSmoothedContours(v);

    // -setRoiList:array: with the array it already holds.
    ViewerController *owner = [ViewerController new];
    owner.horos_maxMovieIndex = 1;
    @autoreleasepool { [owner horos_setRoiList:[[[NSMutableArray alloc] initWithObjects:@"slice", nil] autorelease] at:0]; }
    NSMutableArray *held = [owner horos_roiListAt:0];
    CHECK([held retainCount] == 1, "the controller alone holds the array");
    [owner setRoiList:0 array:held];
    CHECK([[owner horos_roiListAt:0] retainCount] == 1 && [[owner horos_roiListAt:0][0] isEqual:@"slice"],
          "the array given back is kept, once");
    NSMutableArray *other = [[NSMutableArray alloc] initWithObjects:@"other", nil];
    [owner setRoiList:0 array:other];
    CHECK([owner horos_roiListAt:0] == other && [other retainCount] == 2, "a new array is retained");
    [other release];
    [owner release];

    // -roiList: and -setRoiList:array: before the viewer has a movie frame.
    ViewerController *empty = [[ViewerController new] autorelease];
    empty.horos_maxMovieIndex = 0;
    outsideRoiList = 0;
    CHECK([empty roiList:0] == nil && [empty roiList:3] == nil, "no frame lists no ROIs");
    NSMutableArray *first = [NSMutableArray arrayWithObject:@"first"];
    [empty setRoiList:2 array:first];
    CHECK(outsideRoiList == 0, "with maxMovieIndex 0 the index stays inside the array");
    CHECK([empty horos_roiListAt:0] == first, "with maxMovieIndex 0 the array goes to the first slot");
    [empty horos_setRoiList:nil at:0];
    empty.horos_maxMovieIndex = 3;
    outsideRoiList = 0;
    [empty setRoiList:7 array:first];
    CHECK(outsideRoiList == 0 && [empty horos_roiListAt:2] == first && [empty roiList:-4] == nil && [empty roiList:9] == first,
          "an index past the frames is clamped to the last frame, a negative one to the first");
    [empty horos_setRoiList:nil at:2];

    // -generateROINamesArray with a ROI without a name.
    v = viewer(@[roi(@"Kidney", tOval, 0), roi(nil, tOval, 0), roi(@"Liver", tOval, 0), roi(@"Spleen", tOval, 0)]);
    NSMutableArray *list = nil;
    @try { list = [v generateROINamesArray]; }
    @catch (NSException *e) { fprintf(stderr, "raised %s\n", e.reason.UTF8String); }
    CHECK([[list componentsJoinedByString:@","] isEqual:@"Liver,-,Kidney,Spleen"], "a ROI without a name is skipped");
    CHECK([v.horos_ROINamesArray isEqual:list], "the names are published");

    // The range of -roiPropagate:, from the current index (5 of 10) to the
    // image number typed in the panel, as the viewer shows it: "Im: 6/10", or
    // "Im: 5/10" when the data is flipped.
    NSInteger start = -1, upTo = -1;
    probe_propagation_range(5, -3, 10, NO, &start, &upTo);
    CHECK(start == 0 && upTo == 6, "a destination before the first image propagates from the first image");
    probe_propagation_range(5, 0, 10, NO, &start, &upTo);
    CHECK(start == 0 && upTo == 6, "image number 0 stops at the first image");
    probe_propagation_range(5, 3, 10, NO, &start, &upTo);
    CHECK(start == 2 && upTo == 6, "a destination before the current image is included (Im 3 is index 2)");
    probe_propagation_range(5, 9, 10, NO, &start, &upTo);
    CHECK(start == 5 && upTo == 9, "a destination after the current image is included (Im 9 is index 8)");
    NSInteger after = upTo - start;
    probe_propagation_range(5, 3, 10, NO, &start, &upTo);
    CHECK(upTo - start == after, "three images before and three images after cover as many images");
    probe_propagation_range(5, 40, 10, NO, &start, &upTo);
    CHECK(start == 5 && upTo == 10, "a destination after the last image stops at the last image");
    probe_propagation_range(5, 8, 10, YES, &start, &upTo);
    CHECK(start == 2 && upTo == 6, "flipped, Im 8 is index 2 and is included");
    probe_propagation_range(5, 2, 10, YES, &start, &upTo);
    CHECK(start == 5 && upTo == 9, "flipped, Im 2 is index 8 and is included");
    probe_propagation_range(5, 40, 10, YES, &start, &upTo);
    CHECK(start == 0 && upTo == 6, "flipped, a number past the series stops at index 0");
    probe_propagation_range(5, -3, 10, YES, &start, &upTo);
    CHECK(start == 5 && upTo == 10, "flipped, a number before the series stops at the last index");
    probe_propagation_range(0, 1, 0, NO, &start, &upTo);
    CHECK(start == upTo, "an empty series propagates nowhere");

    // The range of -roiPropagateSlab:, the slab DCMPix draws at index 5 of 10:
    // 5 ... 5 + (stack - 1), or 5 - (stack - 1) ... 5 when the data is flipped.
    probe_slab_range(5, 3, 10, NO, &start, &upTo);
    CHECK(start == 4 && upTo == 7, "a slab of 3 covers the current image, the one before and the one after");
    probe_slab_range(5, 3, 10, YES, &start, &upTo);
    CHECK(start == 4 && upTo == 7, "flipped, a slab of 3 covers the same images");
    probe_slab_range(5, 4, 10, NO, &start, &upTo);
    CHECK(start == 4 && upTo == 8, "an even slab has its image more after the current one");
    probe_slab_range(5, 4, 10, YES, &start, &upTo);
    CHECK(start == 3 && upTo == 7, "flipped, an even slab has its image more before the current one, where the slab goes");
    probe_slab_range(8, 5, 10, NO, &start, &upTo);
    CHECK(start == 5 && upTo == 10, "near the last image the slab is pulled back and keeps its 5 images");
    probe_slab_range(1, 5, 10, YES, &start, &upTo);
    CHECK(start == 0 && upTo == 5, "flipped, near the first image the slab is pulled back and keeps its 5 images");
    probe_slab_range(0, 4, 10, YES, &start, &upTo);
    CHECK(start == 0 && upTo == 4, "at the first image the slab is the first 4 images");
    probe_slab_range(2, 8, 5, NO, &start, &upTo);
    CHECK(start == 0 && upTo == 5, "a slab thicker than the series is the series");

    failures += probe_first_half_helpers();
    if (failures) return 1;
    puts("PASS: sendToBack/bringToFront, morphing inputs, 9 square interpolations at 4 cm3, open paths with and without splines and smoothed contours of different vertex counts, setRoiList with its own array, roiList without a frame, nameless ROI names, propagation range, slab range, import groups, layer bounds");
    return 0;
}}
'''

for failure in failures:
    print('FAIL:', failure)

with tempfile.TemporaryDirectory(prefix='horos-viewer-roi-defects-') as directory:
    folder = Path(directory)
    (folder / 'Harness.h').write_text(HEADER)
    (folder / 'test.m').write_text(DRIVER)
    (folder / 'Editing.swift').write_text(editing_swift)
    (folder / 'FirstHalf.swift').write_text(first_half_swift)
    (folder / 'ThickSlabSpan.swift').write_text(read_module('IsiXImaging/Sources/ViewGeometry/ThickSlabSpan.swift'))
    (folder / 'ROIFromMask.swift').write_text(read_module('IsiXROI/Sources/ROIFromMask.swift'))
    (folder / 'ROIPlanarGeometry.swift').write_text(read_module('IsiXROI/Sources/ROIPlanarGeometry.swift'))
    (folder / 'ROISpline.swift').write_text(read_module('IsiXROI/Sources/ROISpline.swift'))
    (folder / 'ROIGroups.swift').write_text(read_module('IsiXROI/Sources/ROIGroups.swift'))
    (folder / 'ROISelection.swift').write_text(read_module('IsiXROI/Sources/ROISelection.swift'))
    (folder / 'ROIPropagationPlan.swift').write_text(read_module('IsiXROI/Sources/ROIPropagationPlan.swift'))
    volume_sources = ['VRMeasurementGeometry.swift', 'ROILineGeometry.swift', 'ROIIntersliceGeometry.swift', 'ROIVolumeGeometry.swift']
    for name in volume_sources:
        (folder / name).write_text(read(name))
    include = ['-I', str(folder), '-I', str(root / 'Horos/Sources')]
    try:
        subprocess.run(['xcrun', 'clang', '-c', '-fno-objc-arc', '-Wno-deprecated-declarations', *include,
                        str(folder / 'test.m'), '-o', str(folder / 'test.o')], check=True)
        subprocess.run(['xcrun', 'clang', '-c', '-fobjc-arc', *include, str(root / 'Horos/Sources/HorosObjCException.m'),
                        '-o', str(folder / 'HorosObjCException.o')], check=True)
        subprocess.run(['xcrun', 'swiftc', '-parse-as-library', *include,
                        '-import-objc-header', str(folder / 'Harness.h'),
                        str(folder / 'Editing.swift'), str(folder / 'FirstHalf.swift'), str(folder / 'ThickSlabSpan.swift'),
                        str(folder / 'ROIFromMask.swift'), str(folder / 'ROIGroups.swift'), str(folder / 'ROIPropagationPlan.swift'),
                        str(folder / 'ROISelection.swift'), str(folder / 'ROIPlanarGeometry.swift'), str(folder / 'ROISpline.swift'),
                        *(str(folder / name) for name in volume_sources),
                        str(folder / 'test.o'), str(folder / 'HorosObjCException.o'),
                        '-framework', 'Cocoa', '-o', str(folder / 'test')], check=True)
    except subprocess.CalledProcessError:
        print('FAIL: the extracted methods do not compile')
        raise SystemExit(1)
    run = subprocess.run([str(folder / 'test')], env={**os.environ, 'NSZombieEnabled': 'YES'})
    if run.returncode != 0:
        print(f'FAIL: the probe exited with {run.returncode}')
        raise SystemExit(1)

raise SystemExit(1 if failures else 0)
