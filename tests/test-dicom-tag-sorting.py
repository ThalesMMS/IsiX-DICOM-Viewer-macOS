#!/usr/bin/env python3
"""Exercise production tag sorting, including duplicate values and pixel identity.

-sortSeriesByDICOMGroup:element: and -sortSeriesByValue:ascending: are Swift,
in ViewerController+Export+PrintMovie.swift. Both are taken from there as they
stand, with the file's own fileprivate helpers (viewerSortCompare,
viewerSortValue, viewerSortedPositions, ViewerSortedFrame, ViewerSortFusions) and the bridge that
hands the sorted volume to -changeImageData:::: and -addMovieSerie::: as the
NSData object itself (ViewerController+ImagePipelineSupport.swift), and
compiled with swiftc as an extension of an Objective-C double of
ViewerController, beside the real AcquisitionTimeOrdering.swift. The doubles
keep the declarations of the application's headers (DCMPix, DCMAttributeTag,
DCMAttribute, DCMObject, HorosDCMTKObject, DicomFile, DCMView and the
ViewerController+SwiftIvars accessors), so the Swift code is checked against
the names it sees in the app. The cases and their checks are the Objective-C
driver the test always had.

After the new order is in, the series opens on the first image of the order
displayed (-setImageIndex: 0, after -computeInterval, which may flip the
display), and the fusions the change of data ended are made again: the
viewer's own, and that of a viewer which shows it over its images, each with
its overlay and its mode.

Only the order changes, so the ROIs stay with their images. The ROISortCases
run every item of the Sort By menu and the sort by an attribute on a series of
two time points, with ROIs drawn on one image, on every image (an alias) and
between images (a volume length), saved or not. The change of series of the
double saves and reads the ROIs as the viewer's does, with the application's
own code: ViewerROIArchives and ViewerROISlices, the deferred ROISaveJob, the
ROIStoring port over a store in memory, and the states of ViewerVolumeLengths.
A ROI drawn after a sort is there when the series opens again, one deleted is
not, a slice of a file is not marked as a reslice nor its series as post
processed, a resliced series stays marked, a report that cannot be written
loses no ROI, the ROIs another viewer saved meanwhile are not written over, and
a sort the viewer refuses moves nothing.

The same doubles run the ROIs of a series corrected for a gantry tilt
(GantryTiltROIs.swift, as it stands): they go with the content of their slices,
are stored in the pixels of the files, through a sort too, are not written
again when nobody edited them, and come back with a revert.
A series without an end slice of another matrix (ViewerSortedFrame.leaveOut) has
the other images as they were, in every time point, with their ROIs: those drawn
after are saved, and those of the slice left out are in its own report.

Duplicate Series is run from the ROIs it copies (ViewerSeriesDuplicate.swift):
what is drawn, edited or deleted in the duplicate is saved beside what is drawn
in the original, whichever closes first, nothing is written for a ROI nobody
edited, and the duplicate of a reslice saves none.
The marks of an applied presentation state, in the lists of the images beside
the ROIs of the user, are never stored, at once or by the deferred save, until
they are kept.
`--without-the-conversion` reads and stores them as they are shown, as before:
the run fails.

The order asked for stays. The series of 24 slices taken in two interleaved
packages, two time points, goes through the application's own computation of the
interval (ViewerController+SliceInterval.swift) and arrangement
(ViewerStackArrangement.swift, SliceStack.swift): by Acquisition Time, by an
Instance Number that follows it and by the attribute, either way, the images
shown are those asked for, after the next waits for the load too, 5 mm apart,
each with its own pixels and ROIs. A 3D window gets the slices along their
normal, with nothing to warn of, and a slab that was on goes off, but not when
the order is that of the positions.
`--sorted-along-the-normal` leaves the choice out: the run fails.
"""
import importlib.util
from pathlib import Path
import re
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from isix_modules import module_flags
from sources import source_text

root = Path(__file__).resolve().parents[1]
s = source_text('ViewerController+Export+PrintMovie')
helpers = s[s.index('/// `[a compare: b]` of two values'):s.index('public extension ViewerController {')]
a = s.index('    @objc(sortSeriesByValue:)\n')
method = s[a:s.index('    // MARK: Printing', a)]
pipeline = source_text('ViewerController+ImagePipelineSupport')
b = pipeline.index('/// `[viewer changeImageData: f :d :v :b]`')
bridge = pipeline[b:pipeline.index('\nextension ViewerController {', b)] + '\n'


def between(name, start, end=None):
    """The text of the source `name` from `start` up to `end`, or to its end."""
    text = source_text(name)
    first = text.index(start)
    return text[first:text.index(end, first) if end else len(text)]


spec = importlib.util.spec_from_file_location('swift_idiom_indicator', root / 'tools/swift-idiom-indicator.py')
indicator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(indicator)


def member(name, signature):
    """The declaration of `signature` in the source `name`, from its line through its closing brace."""
    source = source_text(name)
    code = indicator.swift_code(source)
    at = source.rindex('\n', 0, source.index(signature)) + 1
    depth, index = 0, code.index('{', at)
    while True:
        depth += {'{': 1, '}': -1}.get(code[index], 0)
        index += 1
        if depth == 0:
            return source[at:index] + '\n'


# How the viewer saves, reads and keeps its ROIs, as it stands in the application.
lengths = between('ViewerVolumeLengths', '/// The key of the volume length states', '    /// The identifier of a volume length and') + '}\n'
for start, end in (('    /// The ROIs of the archive at', '    /// Forgets the states'),
                   ('    /// Registers one volumetric Length', '    /// Puts back the volume lengths')):
    lengths = lengths[:lengths.index(start)] + lengths[lengths.index(end):]
post = re.search(r'\n    static func post\(.*?\n    }\n', between('ViewerController+ROI', '@MainActor enum ViewerROIEdits {'), re.S).group(0)
storage = '\n'.join((
    between('ViewerPrintJob', '@MainActor func viewerActionTag(', '/// The print of a 2D viewer'),
    between('IdentityToken', 'struct IdentityToken'),
    between('ViewerController+ROI', '@MainActor final class ViewerROISaveSnapshot', '// MARK: - Creation'),
    '@MainActor enum ViewerROIEdits {' + post + '}\n',
    between('ViewerController+ROIState', '/// The ROI lists of one time point of a viewer'),
    between('ROISaveJob', '@MainActor\nfinal class ROISaveJob', '/// For the Objective-C side.'),
    lengths,
    # What Duplicate Series gives the copy of a viewer.
    '@MainActor struct ViewerSeriesDuplicate {\n    let source: ViewerController\n'
    + between('ViewerSeriesDuplicate', '    static func keepMeasurements(', '    /// The volume lengths of each time point')
    + between('ViewerSeriesDuplicate', '    /// Puts in each image of time point').replace('    private func copyROIs(', '    func copyROIs(')))
# How the viewer computes the interval of its slices and arranges them.
arrangement = source_text('ViewerStackArrangement').replace('import IsiXImaging\n', 'import AppKit\nimport IsiXImaging\n')
if '--sorted-along-the-normal' in sys.argv:
    choice = next(line for line in arrangement.splitlines(True) if 'guard !hasChosenOrder else' in line)
    arrangement = arrangement.replace(choice, '')
interval = 'import AppKit\nimport IsiXImaging\n\n' + ''.join(member('ViewerController+SliceInterval', signature) for signature in (
    'fileprivate func orientationDouble(', 'fileprivate func origin(')) + '''
@MainActor struct SliceIntervalFields {
    let viewer: ViewerController
    func select(_ orientation: SliceStackOrientation, hasInterval: Bool) { viewer.horos_orientationVector = orientation.rawValue }
}
@MainActor struct ViewerThickSlab {
    let viewer: ViewerController, preferences: ProbePreferences
    func imagesMoved() {}
}
/// The states to undo, which test-roi-undo-follows-slice-order.py moves with the slices.
@MainActor enum ViewerUndoQueue {
    static func keepingRedo(in viewer: ViewerController, while move: () -> Void) { move() }
    static func slicesMoved(in viewer: ViewerController, movie: Int, to places: [Int], follow: ([[ROI]]) -> Void) {}
}
func viewerSetArrayPix(_ pix: DCMPix, _ array: NSArray, _ i: Int) {}
@MainActor extension ViewerController {
    func isGantryTitled() -> Bool { false }
''' + ''.join(member('ViewerController+SliceInterval', signature) for signature in (
    'func computeIntervalFlipNow(', 'func reverseSeries(', 'func flipData(_ ptr', 'func beginReconstructionOrderCheck()', 'func reconstructionOrderWarning()',
    'func putSlicesInSpatialOrder()', 'func computeInterval() -> Float', 'func computeIntervalInOrderShown()')) + '}\n'
for name, signature, call in (('ViewerController+StudyNavigation', 'func waitUntilLoaded()', 'viewer.computeIntervalInOrderShown()'),
                              ('ViewerController+ThickSlab', 'func setMode(_ requested', 'viewer.putSlicesInSpatialOrder()'),
                              ('ViewerController+Resampling', 'func resample(xFactor', 'viewer.putSlicesInSpatialOrder()'),
                              ('ViewerController+Orientation', 'func change(to', 'viewer.putSlicesInSpatialOrder()'),
                              ('ViewerSpacingGapFill', 'func fill()', 'viewer.putSlicesInSpatialOrder()')):
    if call not in member(name, signature):
        sys.exit(f'FAIL: {signature} of {name}.swift no longer calls {call}')
header = r'''
// Only the declarations the sorts use, as the application's headers write them.
#pragma clang diagnostic ignored "-Wnullability-completeness"
#import <AppKit/AppKit.h>
extern void _N2LogExceptionImpl(NSException* e, BOOL logStack, const char* pf);
// IsiXDICOMFile's tag, which the sort names as DICOMAttributeTag.
@interface DCMAttributeTag:NSObject
+ (instancetype)tagWithGroup:(int)group element:(int)element NS_SWIFT_NAME(tag(withGroup:element:));
@property(readonly) NSString *stringValue;
@end
@interface DCMAttribute:NSObject
@property(retain) NSMutableArray *values;
@end
@interface DCMObject:NSObject
@property(retain) DCMAttribute *attribute;
@property(readonly) NSMutableDictionary *attributes;
- (DCMAttribute *)attributeForTag:(DCMAttributeTag *)tag;
@end
// The reader the method uses, which +[DCMObject objectWithContentsOfFile:] forwards to.
@interface HorosDCMTKObject:DCMObject
+ (nullable instancetype)objectWithContentsOfFile:(NSString *)path;
@end
// The IsiXDICOMDataset model's factory, under the Swift name it has there.
@interface DCMObject (Reading)
+ (nullable instancetype)objectWithContentsOfFile:(NSString *)path NS_SWIFT_NAME(object(contentsOfFile:));
@end
@interface DicomFile:NSObject
+ (NSDictionary*) acquisitionTimingForFile: (NSString*) path;
@end
@interface DCMPix:NSObject <NSCopying>
@property(strong) NSString *srcFile;
@property(setter=setfImage:) float* fImage;
@property (nonatomic) long pwidth, pheight;
@property BOOL horos_generated;
// What the file says its pixels measure, which other pixels do not.
@property(copy) NSString *measured;
- (void) relocatePixelsTo:(float*)address NS_SWIFT_NAME(relocatePixels(to:));
@property(readonly) BOOL generated;
@property(copy) NSString *generatedName;
@property CGVector gantryTiltShift;
@property double originX, originY, originZ, sliceInterval, spacingBetweenSlices;
// Whether the file says where the slice is: axial, at its origin.
@property BOOL isOriginDefined, lacksSharedFile;
@property(setter=setID:) long ID;
- (void) orientationDouble:(double*)c;
- (void) setOrientation:(float*)c;
- (void) setOrigin:(float*)o;
@end
@class ViewerController;
@interface DCMView:NSObject
- (void) setIndex:(NSInteger) index;
- (void) sendSyncMessage:(NSInteger) inc;
- (void) stopROIEditingForce:(BOOL) force;
- (void) roiSet:(id) roi;
@property NSInteger blendingMode, curImage;
@property BOOL flippedData;
@end
@interface SeriesView:NSObject
@property int mode;
- (void) setBlendingMode:(int) value;
@end
@interface PopUpButton:NSObject
@property NSInteger tag;
- (void) selectItemWithTag:(NSInteger) tag;
@end
@interface ViewerRegistry:NSObject
@property(retain, nullable) NSArray<ViewerController*> *viewers;
@end
@interface ViewerSessionGraph:NSObject
@property(retain) ViewerRegistry *registry;
@property BOOL savesROIs;
@end
@interface ViewerController:NSObject {
@public
 short maxMovieIndex, curMovieIndex;
 NSMutableArray *pixList[2], *fileList[2], *roiList[2], *copyRoiList[2];
 NSData *volumeData[2];
 DCMView *imageView;
 BOOL postprocessed;
}
@property(retain) NSMutableArray *results;
@property(retain) NSMutableArray *calls;
@property(assign, nullable) ViewerController *horos_blending;
@property(retain, nullable) SeriesView *horos_seriesView;
@property(retain, nullable) PopUpButton *horos_blendingPopupMenu;
@property(retain) ViewerSessionGraph *sessionGraph;
@property(retain, nullable) DCMView* horos_imageView;
@property(assign) short horos_maxMovieIndex;
@property(readonly) short horos_curMovieIndex;
- (void) setMovieIndex:(short) index;
@property(assign) BOOL horos_postprocessed;
- (nullable NSMutableArray*)horos_fileListAt:(NSInteger)index;
- (nullable NSMutableArray<DCMPix *>*)horos_pixListAt:(NSInteger)index;
- (nullable NSObject*)horos_volumeDataAt:(NSInteger)index;
- (nullable NSMutableArray*)horos_roiListAt:(NSInteger)index;
- (nullable NSMutableArray*)horos_copyRoiListAt:(NSInteger)index;
// Another window uses the volume: the viewer keeps its series.
@property BOOL refusesChange;
// A viewer opened on a series of one or two time points.
+ (nonnull instancetype)viewerWithSlices:(NSArray<NSArray<DCMPix *> *> *)slices files:(NSArray<NSArray *> *)files volumes:(NSArray<NSData *> *)volumes savesROIs:(BOOL)saves NS_SWIFT_NAME(opened(slices:files:volumes:savesROIs:));
- (void) checkEverythingLoaded;
- (void) changeImageData:(NSMutableArray*)f :(NSMutableArray*)d :(NSData*) v :(BOOL) applyTransition;
- (void) addMovieSerie:(NSMutableArray*)f :(NSMutableArray*)d :(NSData*) v;
@property NSInteger horos_subCtrlMaskID;
@property short horos_orientationVector, horos_originalOrientation;
@property BOOL horos_titledGantry, horos_computeInterval;
@property(retain, nullable) NSMatrix *horos_orientationMatrix;
@property(retain, nullable) NSButton *horos_activatedFusion;
- (void) selectFirstTilingView;
- (BOOL) isEverythingLoaded;
- (void) setFusionMode:(NSInteger) mode;
- (void) flipDataSeries:(nullable id) sender;
- (void) setWindowTitle:(id) sender;
- (void) adjustSlider;
- (void) setImageIndex:(NSInteger) i;
- (void) ActivateBlending:(nullable ViewerController*) viewer NS_SWIFT_NAME(activateBlending(_:));
@end
// The first value of the attribute of each file, by path.
void ProbeSetAttributes(NSDictionary<NSString *, NSString *> *values);
'''
code = r'''
#import "Harness.h"
#define check(c) NSCAssert((c), @"failed: %s", #c)
void _N2LogExceptionImpl(NSException* e, BOOL logStack, const char* pf) { NSLog(@"%s %@", pf, e); }
static NSDictionary *attributes;
@implementation DCMAttributeTag
+ (instancetype)tagWithGroup:(int)group element:(int)element { return [[self new] autorelease]; }
- (NSString *)stringValue { return @"TAG"; }
@end
@implementation DCMAttribute
@end
@implementation DCMObject
- (DCMAttribute*)attributeForTag:(DCMAttributeTag *)tag {return self.attribute;}
// Every tag of the case reads the one attribute, by its key.
- (NSMutableDictionary *)attributes {
 return self.attribute ? [NSMutableDictionary dictionaryWithObject:self.attribute forKey:@"TAG"] : [NSMutableDictionary dictionary];
}
@end
@implementation DCMObject (Reading)
+ (instancetype)objectWithContentsOfFile:(NSString*)path { return [HorosDCMTKObject objectWithContentsOfFile:path]; }
@end
@implementation HorosDCMTKObject
+ (instancetype)objectWithContentsOfFile:(NSString*)path {
 HorosDCMTKObject *o=[self new];o.attribute=attributes[path];return [o autorelease];
}
@end
@implementation DicomFile
+ (NSDictionary*)acquisitionTimingForFile:(NSString*)path {
 NSArray *values=[(DCMAttribute*)attributes[path] values];
 return values.count ? @{@"AcquisitionDateTime":values[0]} : @{};
}
@end
@implementation DCMPix
- (id)init {if((self=[super init])){self.pwidth=1;self.pheight=1;}return self;}
// As the application's: a copy is marked as generated.
- (id)copyWithZone:(NSZone*)zone {DCMPix *p=[DCMPix new];p.srcFile=self.srcFile;p.pwidth=self.pwidth;p.pheight=self.pheight;p.fImage=self.fImage;p.measured=self.measured;p.horos_generated=YES;p.gantryTiltShift=self.gantryTiltShift;p.originX=self.originX;p.originY=self.originY;p.originZ=self.originZ;p.isOriginDefined=self.isOriginDefined;p.sliceInterval=self.sliceInterval;return p;}
- (void)orientationDouble:(double*)c {for(int i=0;i<9;i++) c[i]=self.isOriginDefined && i%4==0;}
- (void)setOrientation:(float*)c {}
- (void)setOrigin:(float*)o {}
@synthesize fImage;
- (void)setfImage:(float*)pixels {fImage=pixels;self.measured=nil;}
- (void)relocatePixelsTo:(float*)address {NSString *measured=[[self.measured retain] autorelease];self.fImage=address;self.measured=measured;}
- (BOOL)generated {return self.horos_generated;}
@end
void ProbeSetAttributes(NSDictionary<NSString *, NSString *> *values) {
 NSMutableDictionary *map=[NSMutableDictionary new];
 for(NSString *path in values){DCMAttribute *a=[DCMAttribute new];a.values=[NSMutableArray arrayWithObject:values[path]];map[path]=a;}
 attributes=map;
}
static NSMutableArray *calls;
// The saving and reading of the ROIs, in Swift (Storage.swift).
@interface ViewerController (Storage)
- (void)saveROI:(NSInteger)index later:(BOOL)later;
- (void)loadROI:(NSInteger)index;
- (void)clearVolumeLengthState;
@end
@interface ROISortCases:NSObject
+ (void)run;
@end
@implementation DCMView
- (void)setIndex:(NSInteger)index {[calls addObject:@"setIndex"];}
- (void)sendSyncMessage:(NSInteger) value {}
- (void)stopROIEditingForce:(BOOL)force {[calls addObject:@"stopROIEditing"];}
- (void)roiSet:(id)roi {}
@end
@implementation SeriesView
- (void)setBlendingMode:(int)value {self.mode=value;}
@end
@implementation PopUpButton
- (void)selectItemWithTag:(NSInteger)tag {self.tag=tag;}
@end
@implementation ViewerRegistry
@end
@implementation ViewerSessionGraph
@end
@implementation ViewerController
- (DCMView*)horos_imageView {return imageView;}
- (void)setHoros_imageView:(DCMView*)value {imageView=value;}
- (short)horos_maxMovieIndex {return maxMovieIndex;}
- (void)setHoros_maxMovieIndex:(short)value {maxMovieIndex=value;}
- (short)horos_curMovieIndex {return curMovieIndex;}
- (void)setMovieIndex:(short)index {curMovieIndex=index;}
- (BOOL)horos_postprocessed {return postprocessed;}
- (void)setHoros_postprocessed:(BOOL)value {postprocessed=value;}
- (NSMutableArray*)horos_fileListAt:(NSInteger)index {return fileList[index];}
- (NSMutableArray*)horos_pixListAt:(NSInteger)index {return pixList[index];}
- (NSObject*)horos_volumeDataAt:(NSInteger)index {return volumeData[index];}
- (NSMutableArray*)horos_roiListAt:(NSInteger)index {return roiList[index];}
- (NSMutableArray*)horos_copyRoiListAt:(NSInteger)index {return copyRoiList[index];}
- (void)checkEverythingLoaded {}
// A time point is shown: empty ROI lists, then the ROIs saved for its images.
- (void)show:(NSMutableArray*)p :(NSMutableArray*)f :(NSData*)d at:(NSInteger)index {
 pixList[index]=[p retain];fileList[index]=[f retain];volumeData[index]=[d retain];
 roiList[index]=[NSMutableArray new];copyRoiList[index]=[NSMutableArray new];
 for(NSUInteger i=0;i<p.count;i++){[roiList[index] addObject:[NSMutableArray array]];[copyRoiList[index] addObject:[NSData data]];}
 [self loadROI:index];
}
+ (instancetype)viewerWithSlices:(NSArray*)slices files:(NSArray*)files volumes:(NSArray*)volumes savesROIs:(BOOL)saves {
 ViewerController *v=[ViewerController new];
 v->imageView=[DCMView new];v.results=[NSMutableArray array];calls=[NSMutableArray new];
 v.sessionGraph=[ViewerSessionGraph new];v.sessionGraph.registry=[ViewerRegistry new];v.sessionGraph.savesROIs=saves;
 for(NSUInteger i=0;i<slices.count;i++) {
  [v show:[NSMutableArray arrayWithArray:slices[i]] :[NSMutableArray arrayWithArray:files[i]] :volumes[i] at:i];
  v->maxMovieIndex=i+1;
 }
 return v;
}
// As the viewer: the series is let go, its ROIs saved a few images at a time,
// and the new one is not post processed. The change of data ends this
// viewer's fusion, and its close notification the fusion of every viewer that
// shows this one.
- (void)changeImageData:(id)p :(id)f :(id)d :(BOOL)value {
 curMovieIndex=0; // As the viewer, before it can refuse.
 if(self.refusesChange) return;
 [self.results addObject:@[p,f,d]];
 for(short i=0;i<maxMovieIndex;i++) [self saveROI:i later:YES];
 for(short i=0;i<maxMovieIndex;i++) {pixList[i]=nil;fileList[i]=nil;roiList[i]=nil;copyRoiList[i]=nil;volumeData[i]=nil;}
 [self clearVolumeLengthState];
 maxMovieIndex=1;curMovieIndex=0;
 [self show:p :f :d at:0];
 postprocessed=NO;imageView.flippedData=NO;
 [self ActivateBlending:nil];
 for(ViewerController *other in self.sessionGraph.registry.viewers) if(other.horos_blending==self) [other ActivateBlending:nil];
}
- (void)addMovieSerie:(id)p :(id)f :(id)d {[self.results addObject:@[p,f,d]];[self show:p :f :d at:maxMovieIndex];maxMovieIndex++;}
// Where the computation of the interval begins.
- (void)selectFirstTilingView {[calls addObject:@"computeInterval"];}
- (BOOL)isEverythingLoaded {return YES;}
- (void)setFusionMode:(NSInteger)mode {self.horos_activatedFusion.state=mode?NSControlStateValueOn:NSControlStateValueOff;}
- (void)flipDataSeries:(id)sender {imageView.flippedData=!imageView.flippedData;}
- (void)setImageIndex:(NSInteger)i {[calls addObject:[NSString stringWithFormat:@"setImageIndex:%ld",(long)i]];}
// The activation takes its mode from the preferences (0 here).
- (void)ActivateBlending:(ViewerController*)viewer {
 self.horos_blending=viewer;
 if(viewer){self.horos_imageView.blendingMode=0;[calls addObject:@"ActivateBlending"];}
}
- (void)setWindowTitle:(id)sender {}
- (void)adjustSlider {}
@end
// The Swift extension (ViewerController+Export+PrintMovie.swift).
@interface ViewerController (Export)
- (BOOL) sortSeriesByValue: (NSString*) key ascending: (BOOL) ascending;
- (BOOL) sortSeriesByDICOMGroup: (int) gr element: (int) el;
@end
static BOOL acquisition, descriptor, fused;
static ViewerController *viewerDouble(ViewerRegistry *registry, NSInteger mode) {
 ViewerController *v=[ViewerController new];v->imageView=[DCMView new];v->imageView.blendingMode=mode;
 v.horos_seriesView=[SeriesView new];v.horos_blendingPopupMenu=[PopUpButton new];
 v.sessionGraph=[ViewerSessionGraph new];v.sessionGraph.registry=registry;
 return v;
}
static void runCase(NSArray *values, NSArray *expected) {
 // When fused, the sorted viewer shows `overlay` in mode 3, and `owner` shows the sorted viewer in mode 2.
 ViewerRegistry *registry=[ViewerRegistry new];
 ViewerController *v=viewerDouble(registry,3),*overlay=viewerDouble(registry,0),*owner=viewerDouble(registry,2);
 registry.viewers=@[owner,v,overlay];
 if(fused){v.horos_blending=overlay;owner.horos_blending=v;}
 calls=[NSMutableArray array];
 v->maxMovieIndex=2;v.results=[NSMutableArray array];
 NSMutableDictionary *map=[NSMutableDictionary dictionary];
 for(int phase=0;phase<2;phase++) {
  NSMutableData *data=[NSMutableData dataWithLength:values.count*sizeof(float)];
  v->volumeData[phase]=data;
  v->pixList[phase]=[NSMutableArray array];v->fileList[phase]=[NSMutableArray array];
  for(NSUInteger i=0;i<values.count;i++) {
   NSString *path=[NSString stringWithFormat:@"%d-%lu",phase,(unsigned long)i];
   DCMAttribute *attr=[DCMAttribute new];attr.values=values[i];map[path]=attr;
   DCMPix *p=[DCMPix new];p.srcFile=path;p.fImage=(float*)data.mutableBytes+i;
   *p.fImage=phase*100+i;
   [v->pixList[phase] addObject:p];[v->fileList[phase] addObject:path];
  }
 }
 attributes=map;
 check(descriptor ? [v sortSeriesByValue:@"self" ascending:NO] : acquisition ? [v sortSeriesByValue:nil ascending:YES] : [v sortSeriesByDICOMGroup:8 element:0x32]);
 check(v.results.count==2);check(!v->postprocessed);
 for(int phase=0;phase<2;phase++) {
  NSArray *r=v.results[phase];NSArray *pixels=r[0],*files=r[1];NSData *data=r[2];
  check(files.count==expected.count);
  check([NSSet setWithArray:files].count==files.count);
  for(NSUInteger i=0;i<expected.count;i++) {
   NSInteger old=[expected[i] integerValue];
   check(([files[i] isEqual:[NSString stringWithFormat:@"%d-%ld",phase,(long)old]]));
   check(((const float*)data.bytes)[i]==phase*100+old);
   check(*[(DCMPix*)pixels[i] fImage]==phase*100+old);
  }
 }
 // The first image of the displayed order, once -computeInterval has run; the fusions made again before it.
 check([calls.lastObject isEqual:@"setImageIndex:0"]);
 check(![calls containsObject:@"setIndex"]);
 check([calls indexOfObject:@"computeInterval"]<[calls indexOfObject:@"setImageIndex:0"]);
 if(fused) {
  check([calls filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF == 'ActivateBlending'"]].count==2);
  check(v.horos_blending==overlay);check(v->imageView.blendingMode==3);check(v.horos_seriesView.mode==3);check(v.horos_blendingPopupMenu.tag==3);
  check(owner.horos_blending==v);check(owner->imageView.blendingMode==2);check(owner.horos_seriesView.mode==2);check(owner.horos_blendingPopupMenu.tag==2);
  check(overlay.horos_blending==nil);
 } else {
  check(![calls containsObject:@"ActivateBlending"]);
  check(v.horos_blending==nil);check(owner.horos_blending==nil);
 }
}
int main(void) {@autoreleasepool {
 // Equal numeric values may share the same NSNumber object (tagged pointers).
 runCase(@[@[@"3"],@[@"1"],@[@"1"],@[@"2"]],@[@1,@2,@3,@0]);
 runCase(@[@[@"B"],@[@"A"],@[@"A"],@[@"C"]],@[@1,@2,@0,@3]);
 // Empty value arrays must follow the existing missing-value policy (numeric zero).
 runCase(@[@[@"2"],@[],@[@"0"],@[]],@[@1,@2,@3,@0]);
 acquisition=YES;
 runCase(@[@[@"20260907120000.000002"],@[@"20260907120000.000001"],@[@"20260907120000.000001"],@[]],@[@1,@2,@0,@3]);
 descriptor=YES;
 runCase(@[@[@"3"],@[@"1"],@[@"1"],@[@"2"]],@[@3,@2,@1,@0]);
 fused=YES;
 runCase(@[@[@"3"],@[@"1"],@[@"1"],@[@"2"]],@[@3,@2,@1,@0]);
 descriptor=NO;acquisition=NO;
 runCase(@[@[@"3"],@[@"1"],@[@"1"],@[@"2"]],@[@1,@2,@3,@0]);
 [ROISortCases run];
 NSLog(@"PASS: ROIs kept with their images, saved and read again; descriptor and acquisition pipeline; duplicate numeric/string keys, stable ties, empty values, two phases, unique files and pixel buffers; first displayed image; fusions kept");
}}
'''
# What the storage of the ROIs reads of the application, and the cases of the ROIs.
doubles = r'''
import AppKit
import IsiXImaging

typealias NSManagedObject = ProbeManagedObject
let MAX4D = 500

final class ProbeContext: NSObject { nonisolated(unsafe) static let shared = ProbeContext() }
@MainActor func N2ManagedObjectContextPerformAndWait(_ context: ProbeContext?, _ block: () -> Void) { block() }
class ProbeManagedObject: NSObject { let managedObjectContext: ProbeContext? = .shared }
final class DicomSeries: NSObject {}

/// An image of a series: a frame of a file, by the keys the menu sorts by.
final class DicomImage: ProbeManagedObject {
    let path: String, series: DicomSeries?, frameID: NSNumber?
    @objc let instanceNumber: NSNumber
    @objc let sliceLocation: NSNumber
    init(path: String, series: DicomSeries, frame: Int, instanceNumber: Int, sliceLocation: Double) {
        (self.path, self.series, frameID) = (path, series, NSNumber(value: frame))
        (self.instanceNumber, self.sliceLocation) = (NSNumber(value: instanceNumber), NSNumber(value: sliceLocation))
    }
    var objectID: NSString { "\(path)#\(frameID!)" as NSString }
    func sopInstanceUID() -> String? { path }
}

final class DicomDatabase: NSObject {
    let managedObjectContext: ProbeContext?
    init?(for context: ProbeContext?) { managedObjectContext = context }
}

@objc(ROI) class ROI: NSObject, NSCoding {
    var name: String, text = "", isAliased = false, originalIndexForAlias: Int32 = 0, pix: DCMPix!
    /// A point, in the pixels of its image.
    var pixelPlace = ROIPixelPlace(points: [CGPoint(x: 1, y: 1)], imageOrigin: .zero), tiltedPlace: (shown: ROIPixelPlace, file: ROIPixelPlace)?
    let pixelSpacingX = 0.5, pixelSpacingY = 0.7
    var isPresentationAnnotation = false, persistentID: UUID?, _hidden = false
    weak var curView: DCMView?
    var y: Double { get { pixelPlace.points[0].y } set { pixelPlace.points[0].y = newValue } }
    func pixelsMoved() {}
    init(name: String) { self.name = name }
    required init?(coder: NSCoder) {
        name = coder.decodeObject(forKey: "name") as? String ?? ""
        text = coder.decodeObject(forKey: "text") as? String ?? ""
        isAliased = coder.decodeBool(forKey: "aliased")
        _hidden = coder.decodeBool(forKey: "hidden")
        persistentID = (coder.decodeObject(forKey: "identifier") as? String).flatMap(UUID.init)
        pixelPlace.points[0] = CGPoint(x: coder.decodeDouble(forKey: "x"), y: coder.decodeDouble(forKey: "y"))
        pixelPlace.imageOrigin.y = coder.decodeDouble(forKey: "origin")
    }
    func encode(with coder: NSCoder) {
        coder.encode(name, forKey: "name")
        coder.encode(text, forKey: "text")
        coder.encode(isAliased, forKey: "aliased")
        coder.encode(_hidden, forKey: "hidden")
        coder.encode(persistentID?.uuidString, forKey: "identifier")
        coder.encode(Double(pixelPlace.points[0].x), forKey: "x")
        coder.encode(Double(pixelPlace.points[0].y), forKey: "y")
        coder.encode(Double(pixelPlace.imageOrigin.y), forKey: "origin")
    }
    var data: Data? { try? NSKeyedArchiver.archivedData(withRootObject: self, requiringSecureCoding: false) }
    func editedContent() -> Data? {
        let identifier = persistentID
        defer { persistentID = identifier }
        persistentID = nil
        return data
    }
    /// As the application's: a new ROI, without the identifier, shown, and not known to be moved.
    func undoCopy() -> ROI? {
        let copy = ROI(name: name)
        (copy.text, copy.isAliased, copy.originalIndexForAlias, copy.pixelPlace) = (text, isAliased, originalIndexForAlias, pixelPlace)
        copy.isPresentationAnnotation = isPresentationAnnotation
        return copy
    }
    static func releasingAnnounced(_ body: () -> Void) { body() }
    static func decodingQuietly<T>(_ body: () -> T) -> T { body() }
}

@objc(HorosVolumeLengthROI) final class HorosVolumeLengthROI: ROI {
    var volumeLength: [AnyHashable: Any]!
    var volumeIdentifier: String? { volumeLength?["id"] as? String }
    func bringPositionsUpToDate(with image: DCMPix?) {}
}

extension NSNotification.Name { static let OsirixRemoveROI = NSNotification.Name("removeROI") }

enum HistoricalArchive {
    static func archivedData(withRootObject root: Any) throws -> Data {
        try NSKeyedArchiver.archivedData(withRootObject: root, requiringSecureCoding: false)
    }
}
enum RestrictedUnarchiver {
    static func unarchiveROIs(with data: Data?) -> NSArray? {
        guard let data, !data.isEmpty, let archive = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        archive.requiresSecureCoding = false
        return archive.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? NSArray
    }
}
enum HorosObjCException { static func caught(_ body: () -> Void) -> NSException? { body(); return nil } }

enum IngestPreset { case generated, generatedQuiet }
struct DatabaseIngest {
    static let process = DatabaseIngest()
    func index(_ paths: [String], preset: IngestPreset, in database: DicomDatabase) {}
}

/// The ROI reports of the images, in memory: what is on disk outlives a viewer.
@MainActor final class ViewerROIArchiveStore: ROIStoring {
    static var disk: [ROIImageReference: Data] = [:]
    static var written = 0
    /// The reports cannot be written.
    static var refuses = false

    let database: DicomDatabase
    private let references: Set<ROIImageReference>
    init(images: [DicomImage], database: DicomDatabase) {
        self.database = database
        references = Set(images.map(Self.reference(of:)))
    }
    static func reference(of image: DicomImage) -> ROIImageReference {
        ROIImageReference(sopInstanceUID: image.sopInstanceUID() ?? "", frame: image.frameID?.intValue ?? 0)
    }
    func overlaps(_ other: ViewerROIArchiveStore) -> Bool { !references.isDisjoint(with: other.references) }
    func storedArchive(of image: ROIImageReference) -> StoredROIArchive? { Self.disk[image].map { StoredROIArchive(archive: $0, isReport: true) } }
    func destination(of image: ROIImageReference) -> ROIArchiveDestination? {
        ROIArchiveDestination(path: image.reportComment, exists: Self.disk[image] != nil, replacesFormerFile: false)
    }
    func write(_ archive: Data, to destination: ROIArchiveDestination, of image: ROIImageReference) throws(ROIArchiveFailure) -> String {
        if Self.refuses { throw .notWritten }
        Self.disk[image] = archive
        Self.written += 1
        return destination.path
    }
    static func failure(of image: DicomImage, at path: String?) -> ROIArchiveFailure { .notWritten }
    func forgetReports() {}
    func index(_ paths: [String]) {}
    func index(_ paths: [String], quietly: Bool) {}
}

enum ROINameCatalog { case savesROIs }
struct ProbePreferences {
    let saves: Bool
    subscript(_ key: ROINameCatalog) -> Bool { saves }
}
struct ProbeProcessGraph {
    @MainActor func roiArchives(of images: [DicomImage], in database: DicomDatabase) -> ViewerROIArchiveStore {
        ViewerROIArchiveStore(images: images, database: database)
    }
}
extension ViewerSessionGraph {
    var preferences: ProbePreferences { ProbePreferences(saves: savesROIs) }
    var processGraph: ProbeProcessGraph { ProbeProcessGraph() }
}

/// The overlays the copy of a slice keeps: none here.
extension DCMPix {
    var overlayLayer: Int? { get { nil } set {} }
    var imageType: String? { get { nil } set {} }
    var quantitativeFrame: String? { get { measured } set { measured = newValue } }
}

/// The selectors of the viewer over its storage.
@MainActor extension ViewerController {
    var horos_movieCount: Int { Int(horos_maxMovieIndex) }
    func horos_pixArray(_ index: Int) -> [DCMPix] { slices(index) }
    var horos_undoQueue: NSMutableArray? { undone }
    var horos_redoQueue: NSMutableArray? { nil }
    typealias ROISaveSnapshot = ViewerROISaveSnapshot
    static func archiveROIs(of i: Int, in snapshot: ROISaveSnapshot) -> ROIArchiveOutcome {
        ViewerROIArchives.archiveROIs(of: i, in: snapshot)
    }
    @objc(saveROI:later:) func saveROI(_ index: Int, later: Bool) { ViewerROIArchives.save(self, movieIndex: index, later: later) }
    @objc(loadROI:) func loadROI(_ index: Int) { ViewerROIArchives.load(self, movieIndex: index) }
    @objc(clearVolumeLengthState) func clearVolumeLengthState() { ViewerVolumeLengths.clear(self) }
    func volumeLengthState(forMovieIndex index: Int, create: Bool) -> NSMutableDictionary? {
        ViewerVolumeLengths.state(of: self, movieIndex: index, create: create)
    }
    func volumeLengthROIs(forMovieIndex index: Int) -> [HorosVolumeLengthROI]! { ViewerVolumeLengths.lengths(of: self, movieIndex: index) }
    func register(_ roi: HorosVolumeLengthROI!, movieIndex: Int, anchor: DicomImage!) {
        ViewerVolumeLengths.register(roi, movieIndex: movieIndex, anchor: anchor, in: self)
    }
    func attach(_ roi: HorosVolumeLengthROI!, movieIndex: Int) { ViewerVolumeLengths.attach(roi, movieIndex: movieIndex, in: self) }
    func restoreVolumeLengthSnapshot(_ snapshot: [AnyHashable: Any]!, movieIndex: Int) {
        ViewerVolumeLengths.restore(snapshot, movieIndex: movieIndex, in: self)
    }
}
// The archives of the volume lengths are test-roi-volume-persistence.py's, and so
// is what the question about ROIs that could not be saved does with its answer.
extension ViewerVolumeLengths {
    typealias Anchor = (identifier: String, image: DicomImage)
    static func anchors(of viewer: ViewerController, movieIndex: Int) -> [Anchor] {
        let anchors = state(of: viewer, movieIndex: movieIndex, create: false)?["anchors"] as? [String: DicomImage] ?? [:]
        return anchors.map { ($0.key, $0.value) }
    }
    static func save(_ current: [HorosVolumeLengthROI], anchors: [Anchor], stored: [String: Edits], anchorPaths: [AnyHashable: Any]?)
        -> (written: [String], failed: [(anchor: DicomImage, path: String?)], stored: [String: Edits]) { ([], [], [:]) }
}
@MainActor enum ViewerUnsavedROIs {
    static var asked = 0
    static func askAboutLeftSeries() {
        if !ROISaveJob.unsaved.isEmpty { asked += 1 }
        ROISaveJob.giveUp(ROISaveJob.unsaved)
    }
    static func askBeforeQuitting() { askAboutLeftSeries() }
}
@MainActor func onMainRunLoop(_ body: @escaping @MainActor @Sendable () -> Void) { body() }

func expect(_ condition: Bool, _ message: @autoclosure () -> String, line: Int = #line) {
    if condition { return }
    FileHandle.standardError.write(Data("failed (\(line)): \(message())\n".utf8))
    exit(1)
}

/// A series of two time points and four images each, in no order of its keys;
/// the images of the second are frames of one file.
@MainActor struct ProbeSeries {
    let files: [[DicomImage]]

    init() {
        let series = DicomSeries()
        let numbers = [3, 1, 4, 2], locations = [10.0, 40, 20, 30]
        files = (0..<2).map { movie in
            (0..<4).map { i in
                DicomImage(path: movie == 0 ? "a\(i)" : "b", series: series, frame: movie == 0 ? 0 : i,
                           instanceNumber: numbers[i], sliceLocation: locations[i])
            }
        }
        ProbeSetAttributes(["a0": "20260907120004+0000", "a1": "20260907120002+0000", "a2": "20260907120001+0000", "a3": "20260907120003+0000",
                            "b": "20260907120000+0000"])
    }

    func open(saves: Bool, generated: Bool = false) -> ViewerController {
        var slices: [[DCMPix]] = [], volumes: [Data] = []
        for images in files {
            let volume = NSMutableData(length: images.count * MemoryLayout<Float>.size)!
            let pixels = volume.mutableBytes.bindMemory(to: Float.self, capacity: images.count)
            slices.append(images.enumerated().map { i, image in
                let pix = DCMPix()
                pix.srcFile = image.path
                pix.fImage = pixels + i
                pix.horos_generated = generated
                return pix
            })
            volumes.append(volume as Data)
            kept.append(volume)
        }
        let viewer = ViewerController.opened(slices: slices, files: files, volumes: volumes, savesROIs: saves)
        viewer.horos_postprocessed = generated
        return viewer
    }
}
/// The undo states of the viewer.
@MainActor let undone = NSMutableArray()
/// The volumes the first slices point into.
@MainActor var kept: [NSMutableData] = []

@MainActor extension ViewerController {
    func files(_ movie: Int) -> [DicomImage] { horos_fileList(at: movie) as? [DicomImage] ?? [] }
    func slices(_ movie: Int) -> [DCMPix] { horos_pixList(at: movie) as? [DCMPix] ?? [] }
    func rois(_ movie: Int) -> [[ROI]] { ViewerROISlices(self, movie: movie)?.all ?? [] }
    /// The names of the ROIs of each image, whatever its position.
    var names: [NSString: [String]] {
        var names: [NSString: [String]] = [:]
        for movie in 0..<Int(horos_maxMovieIndex) {
            for (file, rois) in zip(files(movie), rois(movie)) { names[file.objectID] = rois.map(\.name).sorted() }
        }
        return names
    }
    @discardableResult func draw(_ name: String, on position: Int, movie: Int) -> ROI {
        let roi = ROI(name: name)
        roi.pix = slices(movie)[position]
        (horos_roiList(at: movie)![position] as! NSMutableArray).add(roi)
        return roi
    }
    /// As ROI > Show on All Images of the Series.
    @discardableResult func drawOnEveryImage(_ name: String, from position: Int, movie: Int) -> ROI {
        let roi = draw(name, on: position, movie: movie)
        roi.isAliased = true
        roi.originalIndexForAlias = Int32(position)
        for other in slices(movie).indices where other != position { (horos_roiList(at: movie)![other] as! NSMutableArray).add(roi) }
        return roi
    }
    func close() { for movie in 0..<Int(horos_maxMovieIndex) { saveROI(movie, later: false) } }

    /// Each ROI is with the slice it measures, and an alias knows its image.
    func checkPlaces(_ label: String, aliases: [NSString: NSString] = [:]) {
        for movie in 0..<Int(horos_maxMovieIndex) {
            let slices = slices(movie), files = files(movie)
            for (position, rois) in rois(movie).enumerated() {
                expect(slices[position].srcFile == files[position].path, "\(label): slice and file")
                expect(Set(rois.map(ObjectIdentifier.init)).count == rois.count, "\(label): a ROI twice on one image")
                for roi in rois where !roi.isAliased { expect(roi.pix === slices[position], "\(label): \(roi.name) measures another slice") }
                for roi in rois where aliases[roi.name as NSString] != nil {
                    let home = Int(roi.originalIndexForAlias)
                    expect(files[home].objectID == aliases[roi.name as NSString], "\(label): \(roi.name) belongs to \(files[home].objectID)")
                    expect(roi.pix === slices[home], "\(label): \(roi.name) measures another slice")
                }
            }
        }
    }
}

@objc(ROISortCases) final class ROISortCases: NSObject {
    typealias Store = ViewerROIArchiveStore

    /// The first time point sorted by each item of the menu, by tag, and by the attribute.
    private static let orders = [["a1", "a3", "a0", "a2"], ["a2", "a0", "a3", "a1"], ["a0", "a2", "a3", "a1"], ["a1", "a3", "a2", "a0"],
                                 ["a2", "a1", "a3", "a0"], ["a0", "a3", "a1", "a2"], ["a2", "a1", "a3", "a0"]]

    @MainActor @objc static func run() {
        // The items of the menu, by tag, and the sort by an attribute.
        for tag in 0...6 {
            for saves in [true, false] {
                for hasLength in [true, false] { everySort(tag, saves: saves, hasLength: hasLength) }
            }
        }
        deletedAfterTheSort()
        savedByAnotherViewer()
        reportNotWritten()
        reslice()
        refused()
        tilted()
        marksOfAPresentationState()
        endSliceLeftOut()
        duplicated()
        chosenOrder()
    }

    /// Slices 1 to 24 of two time points, 5 mm apart, taken 1, 3, 5 … 23 and
    /// then 2, 4 … 24, and numbered as they were taken: put by the menu, and
    /// by the attribute, in an order that is not that of their positions.
    @MainActor private static func chosenOrder() {
        let taken = Array(stride(from: 1, to: 25, by: 2)) + Array(stride(from: 2, to: 25, by: 2)), stacked = Array(1...24)
        let series = DicomSeries()
        var times: [String: String] = [:]
        let files = (0..<2).map { movie in
            stacked.map { slice -> DicomImage in
                let rank = taken.firstIndex(of: slice)!
                times["\(movie).\(slice)"] = String(format: "2026090712%02d00+0000", rank)
                return DicomImage(path: "\(movie).\(slice)", series: series, frame: 0, instanceNumber: rank + 1, sliceLocation: 5 * Double(slice))
            }
        }
        ProbeSetAttributes(times)
        func open() -> ViewerController {
            var volumes: [Data] = []
            let slices = (0..<2).map { movie in
                let volume = NSMutableData(length: 24 * MemoryLayout<Float>.size)!
                kept.append(volume)
                volumes.append(volume as Data)
                let pixels = volume.mutableBytes.bindMemory(to: Float.self, capacity: 24)
                return stacked.enumerated().map { i, slice in
                    let pix = DCMPix()
                    (pix.srcFile, pix.originZ, pix.isOriginDefined) = ("\(movie).\(slice)", 5 * Double(slice), true)
                    pixels[i] = Float(100 * movie + slice)
                    pix.fImage = pixels + i
                    return pix
                }
            }
            return ViewerController.opened(slices: slices, files: files, volumes: volumes, savesROIs: false)
        }
        /// The slices of the stack, each with its pixels in its place of the volume.
        func stack(_ viewer: ViewerController, _ movie: Int, _ label: String) -> [Int] {
            let slices = viewer.slices(movie)
            return slices.enumerated().map { i, pix in
                let slice = Int(pix.originZ / 5)
                expect(pix.fImage == slices[0].fImage + i && pix.fImage[0] == Float(100 * movie + slice), "\(label): slice \(slice) has other pixels")
                expect(abs(pix.sliceInterval - 5) < 1e-9, "\(label): the slices are \(pix.sliceInterval) mm apart")
                return slice
            }
        }
        func shown(_ viewer: ViewerController, _ movie: Int, _ label: String) -> [Int] {
            viewer.horos_imageView!.flippedData ? stack(viewer, movie, label).reversed() : stack(viewer, movie, label)
        }

        for (tag, order) in [(4, taken), (5, taken.reversed()), (0, taken), (1, taken.reversed()), (6, taken), (2, stacked), (3, stacked.reversed())] {
            let label = "interleaved, sort \(tag)", viewer = open()
            for movie in 0..<2 { viewer.draw("on 7", on: 6, movie: movie) }
            viewer.drawOnEveryImage("every", from: 9, movie: 0)
            sort(viewer, tag)
            for wait in 0..<3 {
                for movie in 0..<2 { expect(shown(viewer, movie, label) == order, "\(label), \(wait) waits: \(shown(viewer, movie, label))") }
                viewer.checkPlaces(label, aliases: ["every": "0.10#0"])
                viewer.computeIntervalInOrderShown()
            }

            // Without its first slice, as a volume check leaves it, the rest is as it was.
            let left = stack(viewer, 0, label)[0]
            expect(ViewerSortedFrame.leaveOut(slice: 0, of: viewer), label)
            expect(ViewerStackArrangement(viewer: viewer).hasChosenOrder, "\(label): the choice went with a slice")
            if order != stacked, order != stacked.reversed() {
                let rest = order.filter { $0 != left }, first = viewer.slices(0).map { Int($0.originZ / 5) }
                expect(first == rest || first == rest.reversed(), "\(label), one slice less: \(first)")
            }

            // What a 3D window asks before it reads the slices.
            viewer.beginReconstructionOrderCheck()
            for movie in 0..<2 { expect(stack(viewer, movie, label) == stacked.filter { $0 != left }, "\(label), in 3D: \(stack(viewer, movie, label))") }
            expect(viewer.reconstructionOrderWarning() == nil, "\(label): \(viewer.reconstructionOrderWarning() ?? "")")
            expect(!ViewerStackArrangement(viewer: viewer).hasChosenOrder, "\(label): the choice outlives the 3D window")
        }

        for (tag, state) in [(4, NSControl.StateValue.off), (2, .on)] {
            let viewer = open()
            viewer.horos_activatedFusion = NSButton()
            viewer.setFusionMode(1)
            sort(viewer, tag)
            expect(viewer.horos_activatedFusion?.state == state, "sort \(tag) with a slab on")
        }
    }

    /// A series of two time points of six images, the one at `odd` of another
    /// matrix, each with its values and a ROI, and a ROI shown on every image
    /// from the one at `odd` and from another; without that image.
    @MainActor private static func endSliceLeftOut() {
        for odd in [0, 5] {
            for saves in [true, false] {
                let label = "slice \(odd) left out, saved \(saves)"
                Store.disk = [:]
                let series = DicomSeries()
                let files = (0..<2).map { movie in
                    (0..<6).map { DicomImage(path: "\(movie)\($0)", series: series, frame: 0, instanceNumber: $0, sliceLocation: Double($0)) }
                }
                var volumes: [Data] = []
                let slices = (0..<2).map { movie in
                    let volume = NSMutableData(length: 100 * MemoryLayout<Float>.size)!
                    kept.append(volume)
                    volumes.append(volume as Data)
                    var pixels = volume.mutableBytes.bindMemory(to: Float.self, capacity: 100)
                    return (0..<6).map { i in
                        let pix = DCMPix()
                        (pix.srcFile, pix.pwidth, pix.pheight) = (files[movie][i].path, i == odd ? 5 : 2, 3)
                        pix.fImage = pixels
                        pix.measured = "\(movie)\(i)"
                        for k in 0..<pix.pwidth * 3 { pixels[k] = Float(100 * movie + i) }
                        pixels += pix.pwidth * 3
                        return pix
                    }
                }
                let viewer = ViewerController.opened(slices: slices, files: files, volumes: volumes, savesROIs: saves)
                viewer.setMovieIndex(1)
                for movie in 0..<2 { for i in 0..<6 { viewer.draw("\(movie)-\(i)", on: i, movie: movie) } }
                let home = odd == 0 ? 4 : 1
                viewer.drawOnEveryImage("every", from: home, movie: 0)
                viewer.drawOnEveryImage("leaves", from: odd, movie: 1)
                viewer.refusesChange = true
                expect(!ViewerSortedFrame.leaveOut(slice: odd, of: viewer) && viewer.slices(0).count == 6 && !viewer.horos_postprocessed,
                       "\(label): a change the viewer refused was taken for done")
                expect(viewer.horos_curMovieIndex == 1, "\(label): a refused change left the time point shown")
                viewer.refusesChange = false

                expect(ViewerSortedFrame.leaveOut(slice: odd, of: viewer), label)
                expect(viewer.horos_maxMovieIndex == 2 && viewer.horos_curMovieIndex == 1, "\(label): \(viewer.horos_maxMovieIndex) phases, \(viewer.horos_curMovieIndex) shown")
                expect(viewer.horos_postprocessed, "\(label): the series is taken for all of its files")
                let left = (0..<6).filter { $0 != odd }
                func check(_ viewer: ViewerController, late: String?) {
                    for movie in 0..<2 {
                        let names = left.map { i in
                            (["\(movie)-\(i)"] + (movie == 0 ? ["every"] : []) + (i == 3 && late != nil ? [late!] : [])).sorted()
                        }
                        let shown = viewer.slices(movie).count == 5 ? viewer.rois(movie) : left.map { viewer.rois(movie)[$0] }
                        expect(shown.map { $0.map(\.name).filter { $0 != "leaves" }.sorted() } == names, "\(label): the ROIs are \(shown.map { $0.map(\.name) })")
                    }
                }
                check(viewer, late: nil)
                viewer.checkPlaces(label, aliases: ["every": files[0][home].objectID])
                for movie in 0..<2 {
                    expect(viewer.files(movie).map(\.path) == left.map { "\(movie)\($0)" }, "\(label): the files are \(viewer.files(movie).map(\.path))")
                    expect(!viewer.rois(movie).joined().contains { $0.name == "leaves" }, "\(label): the ROI of the image left out went to another")
                    for (pix, i) in zip(viewer.slices(movie), left) {
                        expect((0..<6).allSatisfy { pix.fImage[$0] == Float(100 * movie + i) }, "\(label): image \(i) has other pixels")
                        expect(pix.measured == "\(movie)\(i)" && !pix.generated, "\(label): image \(i) is no more what its file has")
                    }
                    expect((viewer.horos_volumeData(at: movie) as? NSData)?.length == 5 * 6 * 4, "\(label): the volume has more than its images")
                    viewer.draw("late", on: viewer.files(movie).firstIndex { $0.path == "\(movie)3" }!, movie: movie)
                }
                viewer.close()
                ROISaveJob.finishRunning()
                expect(saves || Store.disk.isEmpty, "\(label): saved against the preference")
                guard saves else { continue }
                // Opened again whole: the ROIs drawn before and after, and those of the image left out.
                let reopened = ViewerController.opened(slices: slices, files: files, volumes: volumes, savesROIs: true)
                check(reopened, late: "late")
                expect(reopened.rois(1)[odd].map(\.name).sorted() == ["1-\(odd)", "leaves"], "\(label): the ROIs of the image left out are \(reopened.rois(1)[odd].map(\.name))")
            }
        }
    }

    /// The viewer Duplicate Series opens over `viewer`: copies of its slices,
    /// marked as reslices, given what they keep.
    @MainActor private static func duplicate(_ viewer: ViewerController) -> ViewerController {
        for movie in 0..<2 { viewer.saveROI(movie, later: false) }
        let slices = (0..<2).map { viewer.slices($0).compactMap { $0.copy() as? DCMPix } }
        let copy = ViewerController.opened(slices: slices, files: (0..<2).map(viewer.files), volumes: [Data(), Data()], savesROIs: true)
        for movie in 0..<2 {
            ViewerSeriesDuplicate.keepMeasurements(of: viewer.slices(movie), in: copy.slices(movie))
            ViewerSeriesDuplicate(source: viewer).copyROIs(ofMovie: movie, into: copy)
        }
        return copy
    }

    /// What is measured in a duplicated series is saved with it, beside what
    /// is measured in the original, whichever closes first.
    @MainActor private static func duplicated() {
        for duplicateFirst in [true, false] {
            let label = "duplicate closed \(duplicateFirst ? "first" : "last")"
            (Store.disk, Store.written) = ([:], 0)
            let series = ProbeSeries(), first = series.open(saves: true), identifier = UUID()
            first.draw("known", on: 0, movie: 0).persistentID = identifier
            first.draw("hidden", on: 1, movie: 0)._hidden = true
            for name in ["edited", "deleted", "both"] { first.draw(name, on: 2, movie: 0) }
            first.drawOnEveryImage("every", from: 1, movie: 1)
            first.close()

            let viewer = series.open(saves: true)
            viewer.draw("unsaved", on: 3, movie: 0)
            let mark = viewer.draw("mark", on: 3, movie: 0)
            mark.isPresentationAnnotation = true
            let copy = duplicate(viewer)
            expect(copy.names == viewer.names, "\(label): the duplicate shows \(copy.names)")
            Store.written = 0
            copy.close()
            viewer.close()
            expect(Store.written == 0, "\(label): \(Store.written) reports written for ROIs nobody edited")

            copy.draw("in the duplicate", on: 2, movie: 0)
            copy.rois(0)[2].first { $0.name == "edited" }!.text = "again"
            copy.rois(0)[0][0].text = "a comment"
            (copy.horos_roiList(at: 0)![2] as! NSMutableArray).remove(copy.rois(0)[2].first { $0.name == "deleted" }!)
            viewer.draw("in the original", on: 2, movie: 0)
            viewer.draw("elsewhere", on: 3, movie: 1)
            for closing in duplicateFirst ? [copy, viewer] : [viewer, copy] { closing.close() }

            let reopened = series.open(saves: true)
            expect(reopened.rois(0).map { $0.map(\.name).sorted() } == [["known"], ["hidden"], ["both", "edited", "in the duplicate", "in the original"], ["unsaved"]],
                   "\(label): opened again with \(reopened.rois(0).map { $0.map(\.name) })")
            expect(reopened.rois(1).map { $0.map(\.name).sorted() } == [["every"], ["every"], ["every"], ["elsewhere", "every"]], "\(label): the other time point")
            expect(reopened.rois(0)[2].first { $0.name == "edited" }?.text == "again", "\(label): the edit was lost")
            expect(reopened.rois(0)[0][0].persistentID == identifier && reopened.rois(0)[0][0].text == "a comment", "\(label): the ROI edited is another one")
            expect(reopened.rois(0)[1][0]._hidden, "\(label): a hidden ROI is shown")
        }

        // The slices of a reslice are of no file, in the duplicate either.
        Store.disk = [:]
        let reslice = ProbeSeries().open(saves: true, generated: true), copy = duplicate(reslice)
        copy.draw("reslice", on: 1, movie: 0)
        copy.close()
        expect(copy.slices(0).allSatisfy(\.generated) && Store.disk.isEmpty, "the ROIs of the duplicate of a reslice were saved with the file")
    }

    /// The marks of a presentation state are of the view: a save at once and
    /// the deferred one of a change of series write nothing for them, and the
    /// ROIs of the user beside them are saved.
    @MainActor private static func marksOfAPresentationState() {
        (Store.disk, Store.written) = ([:], 0)
        let series = ProbeSeries(), viewer = series.open(saves: true)
        let marks = (0..<4).map { i in viewer.draw("mark\(i)", on: i, movie: 0) }
        for mark in marks { mark.isPresentationAnnotation = true }
        viewer.close()
        expect(Store.written == 0 && Store.disk.isEmpty, "saved at once: a report was written for the marks of a state")
        sort(viewer, 2)
        ROISaveJob.finishRunning()
        expect(Store.written == 0 && Store.disk.isEmpty, "the deferred save wrote a report for the marks of a state")
        expect(viewer.rois(0).joined().count == 4, "the marks left the images with a sort")

        let place = viewer.files(0).firstIndex { $0.path == "a1" }!
        viewer.draw("user", on: place, movie: 0)
        sort(viewer, 3)
        ROISaveJob.finishRunning()
        expect(Store.written == 1, "\(Store.written) reports written for one ROI of the user")
        viewer.close()
        expect(Store.written == 1, "the ROI of the user was written again")
        expect(series.open(saves: true).rois(0).map { $0.map(\.name) } == [[], ["user"], [], []], "a mark was saved with the ROI of the user")

        // Kept, they are the user's.
        for mark in marks { mark.isPresentationAnnotation = false }
        viewer.close()
        expect(series.open(saves: true).rois(0).map { $0.map(\.name).sorted() } == [["mark0"], ["mark1", "user"], ["mark2"], ["mark3"]], "the marks kept were not saved")
    }

    /// Slice `i` of a corrected series is moved by 1.37 pixels for each slice from the third.
    private static func shift(_ i: Int) -> Double { 1.37 * Double(i - 2) }

    @MainActor private static func correct(_ viewer: ViewerController, by shift: (Int) -> Double) {
        let rois = GantryTiltROIs(of: viewer)
        for movie in 0..<viewer.horos_movieCount {
            for (i, pix) in viewer.slices(movie).enumerated() { pix.gantryTiltShift = CGVector(dx: 0, dy: shift(i)) }
        }
        rois.follow()
    }

    /// The ROIs of a series corrected for a gantry tilt.
    @MainActor private static func tilted() {
        Store.disk = [:]
        let series = ProbeSeries(), first = series.open(saves: true)
        for i in 0..<4 { first.draw("read\(i)", on: i, movie: 1).y = 20.7 }
        let everywhere = first.drawOnEveryImage("every", from: 0, movie: 0)
        everywhere.y = 8.1
        first.close()

        func find(_ name: String, in viewer: ViewerController) -> [ROI] {
            var seen = Set<ObjectIdentifier>()
            return (0..<2).flatMap { viewer.rois($0).flatMap { $0 } }.filter { $0.name == name && seen.insert(ObjectIdentifier($0)).inserted }
        }
        func places(_ viewer: ViewerController, _ name: String) -> [Double] { find(name, in: viewer).map(\.y) }

        let viewer = series.open(saves: true)
        undone.add("a state")
        correct(viewer, by: shift)
        for i in 0..<4 {
            expect(places(viewer, "read\(i)") == [20.7 + shift(i)], "corrected: the ROI of slice \(i) is at \(places(viewer, "read\(i)"))")
        }
        expect(places(viewer, "every") == [8.1], "corrected: a ROI shown on every image moved")
        expect(undone.count == 0, "corrected: the undo would bring the former places back")
        Store.written = 0
        viewer.close()
        expect(Store.written == 0, "corrected: \(Store.written) reports written for ROIs nobody edited")

        // Drawn on the corrected images: over the same point in the file.
        viewer.draw("drawn", on: 0, movie: 1).y = 30.1
        viewer.draw("model", on: 2, movie: 1).y = 30.1
        find("read1", in: viewer)[0].y += 2
        viewer.close()
        expect(places(viewer, "drawn") == [30.1], "saved: the ROI on the screen is where the file has it")
        let reopened = series.open(saves: true)
        expect(abs(places(reopened, "drawn")[0] - (30.1 - shift(0))) < 1e-9, "opened tilted: the ROI drawn on the corrected slice is at \(places(reopened, "drawn"))")
        expect(places(reopened, "model") == [30.1], "opened tilted: the ROI of the slice that did not move is at \(places(reopened, "model"))")
        expect(abs(places(reopened, "read1")[0] - 22.7) < 1e-9, "opened tilted: the ROI edited on the corrected slice is at \(places(reopened, "read1"))")
        expect(places(reopened, "read0") == [20.7] && places(reopened, "every") == [8.1], "opened tilted: a ROI nobody edited moved")

        // Again, and through a sort, whose slices stay corrected.
        Store.written = 0
        viewer.close()
        expect(Store.written == 0, "saved again: \(Store.written) reports written")
        let shown = places(viewer, "drawn") + places(viewer, "read0") + places(viewer, "read1")
        sort(viewer, 3)
        expect(places(viewer, "drawn") + places(viewer, "read0") + places(viewer, "read1") == shown, "sorted: the ROIs moved")
        viewer.close()
        expect(Store.written == 0, "sorted: \(Store.written) reports written")
        // The reports read on corrected slices.
        for case let list as NSMutableArray in viewer.horos_roiList(at: 1)! { list.removeAllObjects() }
        viewer.loadROI(1)
        expect(abs(places(viewer, "drawn")[0] - 30.1) < 1e-9 && places(viewer, "read0") == [20.7 + shift(0)], "read on corrected slices: \(places(viewer, "drawn"))")

        correct(viewer) { _ in 0 }
        expect(abs(places(viewer, "drawn")[0] - (30.1 - shift(0))) < 1e-9 && places(viewer, "read0") == [20.7], "reverted: the ROIs are at \(places(viewer, "drawn")), \(places(viewer, "read0"))")
        viewer.close()
        expect(Store.written == 0, "reverted: \(Store.written) reports written for ROIs nobody edited")
        expect(find("read0", in: viewer)[0].pixelPlace.imageOrigin == .zero, "reverted: the origin of the image is not the file's")
    }

    @MainActor private static func sort(_ viewer: ViewerController, _ tag: Int) {
        if tag == 6 {
            expect(viewer.sortSeries(byDICOMGroup: 8, element: 0x32), "sorted")
        } else {
            let item = NSMenuItem()
            item.tag = tag
            viewer.sortSeriesByValue(item)
        }
    }

    @MainActor private static func everySort(_ tag: Int, saves: Bool, hasLength: Bool) {
        let label = "sort \(tag), saved \(saves), volume length \(hasLength)"
        (Store.disk, Store.written) = ([:], 0)
        let series = ProbeSeries(), viewer = series.open(saves: saves)
        var all: [ROI] = [], aliases: [NSString: NSString] = [:]
        for movie in 0..<2 {
            for position in 0..<4 { all.append(viewer.draw("\(movie)-\(position)", on: position, movie: movie)) }
            all.append(viewer.drawOnEveryImage("every\(movie)", from: 2, movie: movie))
            aliases["every\(movie)" as NSString] = series.files[movie][2].objectID
            if hasLength {
                let length = HorosVolumeLengthROI(name: "between\(movie)")
                length.volumeLength = ["id": "length\(movie)"]
                viewer.register(length, movieIndex: movie, anchor: series.files[movie][1])
                viewer.attach(length, movieIndex: movie)
                all.append(length)
            }
        }
        let drawn = Set(all.map(ObjectIdentifier.init))
        let before = viewer.names

        // Twice: the second sort starts from the positions the first left.
        for again in [tag, 6 - tag] {
            sort(viewer, again)
            expect(viewer.files(0).map(\.path) == orders[again], "\(label): order \(viewer.files(0).map(\.path))")
            expect(viewer.horos_maxMovieIndex == 2, "\(label): time points")
            expect(viewer.names == before, "\(label): \(viewer.names) instead of \(before)")
            expect(Set((0..<2).flatMap { viewer.rois($0).flatMap { $0 } }.map(ObjectIdentifier.init)) == drawn, "\(label): the ROIs are other objects")
            viewer.checkPlaces(label, aliases: aliases)
            expect(!viewer.horos_postprocessed, "\(label): marked as post processed")
            expect((0..<2).allSatisfy { viewer.slices($0).allSatisfy { !$0.generated } }, "\(label): a slice is marked as generated")
        }
        for movie in 0..<2 where hasLength {
            let anchors = viewer.volumeLengthState(forMovieIndex: movie, create: false)?["anchors"] as? [String: DicomImage]
            expect(anchors?["length\(movie)"] === series.files[movie][1], "\(label): the anchor of the volume length")
        }

        for movie in 0..<2 {
            viewer.draw("late\(movie)", on: 0, movie: movie)
        }
        let after = viewer.names
        viewer.close()
        expect(saves || Store.disk.isEmpty, "\(label): saved against the preference")
        // Another viewer reads them from the disk, in the order of the files.
        let reopened = series.open(saves: true)
        let expected = saves ? after.mapValues { $0.filter { !$0.hasPrefix("between") } } : after.mapValues { _ in [] }
        expect(reopened.names == expected, "\(label): opened again, \(reopened.names) instead of \(expected)")
    }

    /// The report the sort wrote is what a later deletion is compared with.
    @MainActor private static func deletedAfterTheSort() {
        Store.disk = [:]
        let series = ProbeSeries(), viewer = series.open(saves: true)
        let roi = viewer.draw("deleted", on: 1, movie: 0)
        sort(viewer, 3)
        for case let list as NSMutableArray in viewer.horos_roiList(at: 0)! { list.remove(roi) }
        viewer.close()
        expect(series.open(saves: true).names.values.allSatisfy(\.isEmpty), "a ROI deleted after the sort came back")
    }

    /// Two viewers of a series: the one that only sorts writes nothing over
    /// what the other saved since it opened.
    @MainActor private static func savedByAnotherViewer() {
        Store.disk = [:]
        let series = ProbeSeries(), first = series.open(saves: true)
        first.draw("shared", on: 1, movie: 0)
        first.close()
        let sorting = series.open(saves: true), other = series.open(saves: true)
        other.rois(0)[1][0].text = "edited"
        other.close()
        Store.written = 0
        sort(sorting, 2)
        sorting.close()
        expect(Store.written == 0, "a sort wrote \(Store.written) reports that did not change")
        expect(series.open(saves: true).rois(0)[1].map(\.text) == ["edited"], "a sort wrote over the ROIs of another viewer")

        // One that also draws on the image adds its ROI, and keeps not having the other's after the sort.
        let drawing = series.open(saves: true), adding = series.open(saves: true)
        adding.draw("added", on: 1, movie: 0)
        adding.close()
        drawing.draw("drawn", on: 1, movie: 0)
        sort(drawing, 2)
        drawing.close()
        expect(series.open(saves: true).rois(0)[1].map(\.name).sorted() == ["added", "drawn", "shared"], "a viewer that sorted deleted the ROIs of another")
    }

    /// A report that cannot be written when the series is sorted: the ROI
    /// stays, and is saved when the viewer closes.
    @MainActor private static func reportNotWritten() {
        Store.disk = [:]
        let series = ProbeSeries(), viewer = series.open(saves: true)
        viewer.draw("unsaved", on: 3, movie: 1)
        let before = viewer.names
        Store.refuses = true
        sort(viewer, 1)
        expect(viewer.names == before, "a report not written lost its ROI")
        expect(ViewerUnsavedROIs.asked == 1, "the report not written was not told")
        Store.refuses = false
        viewer.close()
        expect(series.open(saves: true).names == before, "the ROI was not saved when the viewer closed")
    }

    /// The slices of a reslice stay marked, with their ROIs, which are not saved.
    @MainActor private static func reslice() {
        Store.disk = [:]
        let viewer = ProbeSeries().open(saves: true, generated: true)
        viewer.draw("reslice", on: 1, movie: 0)
        for movie in 0..<2 { for pix in viewer.slices(movie) { pix.generatedName = "Made" } }
        let before = viewer.names, originals = [viewer.files(1), viewer.files(0)]
        viewer.geometryState.planeChangeOriginals.keep(originals, of: viewer.horos_pixList(at: 0))
        sort(viewer, 0)
        expect(viewer.horos_postprocessed, "a resliced series lost its mark")
        expect(viewer.geometryState.planeChangeOriginals.images(of: viewer.horos_pixList(at: 0)) == originals,
               "a sort forgets the images that a change of plane made the slices of")
        expect((0..<2).allSatisfy { viewer.slices($0).allSatisfy(\.generated) }, "a slice of a reslice lost its mark")
        expect((0..<2).allSatisfy { viewer.slices($0).allSatisfy { $0.generatedName == "Made" } }, "a slice of a reslice lost its name")
        expect(viewer.names == before, "a reslice lost its ROIs")
        viewer.close()
        expect(Store.disk.isEmpty, "the ROIs of a reslice were saved with the file")
    }

    /// The viewer keeps its series: nothing moves, and no time point is added.
    @MainActor private static func refused() {
        Store.disk = [:]
        let viewer = ProbeSeries().open(saves: true)
        for position in 0..<4 { viewer.draw("\(position)", on: position, movie: 0) }
        let before = viewer.names
        viewer.refusesChange = true
        expect(!viewer.sortSeries(byValue: "instanceNumber", ascending: true), "a refused sort said it was done")
        expect(viewer.horos_maxMovieIndex == 2, "a refused sort added a time point")
        expect(!viewer.horos_postprocessed, "a refused sort marked the series")
        expect(viewer.names == before, "a refused sort moved the ROIs")
        viewer.checkPlaces("refused")
    }
}
'''
# The images the slices of another plane were made of, which a sort keeps.
geometry = between('ViewerController+GeometryState', 'final class PlaneChangeOriginals {', 'extension ViewerController {') + '''
@MainActor final class GeometryState { let planeChangeOriginals = PlaneChangeOriginals() }
@MainActor private var geometryStates: [ObjectIdentifier: GeometryState] = [:]
@MainActor extension ViewerController {
    var geometryState: GeometryState {
        let state = geometryStates[ObjectIdentifier(self)] ?? GeometryState()
        geometryStates[ObjectIdentifier(self)] = state
        return state
    }
}
'''
# On the main actor, as the real extension of the window controller.
extension = 'import AppKit\nimport IsiXImaging\n\ntypealias DICOMAttributeTag = DCMAttributeTag\n\n' + geometry + helpers + bridge + '@MainActor extension ViewerController {\n' + method + '}\n'
with tempfile.TemporaryDirectory(prefix='horos-tag-sort-') as directory:
    p = Path(directory)
    (p/'Harness.h').write_text(header)
    (p/'test.m').write_text(code)
    (p/'Sort.swift').write_text(extension, encoding='utf-8')
    if '--without-the-conversion' in sys.argv:
        storage = storage.replace('GantryTiltROIs.read(', '_ = (').replace('GantryTiltROIs.inFilePixels(', 'unconverted(')
        storage += '@MainActor func unconverted(_ rois: [ROI], of pix: DCMPix?, _ body: () -> Bool) -> Bool { body() }\n'
    tilt = source_text('GantryTiltROIs').replace('import IsiXROI\n', '')
    (p/'Storage.swift').write_text('import AppKit\nimport IsiXImaging\n\n' + storage + tilt[tilt.index('/// The ROIs of a series corrected'):], encoding='utf-8')
    (p/'ROICases.swift').write_text(doubles, encoding='utf-8')
    (p/'Interval.swift').write_text(interval, encoding='utf-8')
    (p/'Arrangement.swift').write_text(arrangement, encoding='utf-8')
    include = ['-I', str(p), '-I', str(root/'Horos/Sources')]
    subprocess.run(['xcrun', 'clang', '-c', '-fno-objc-arc', '-fblocks', *include, str(p/'test.m'), '-o', str(p/'test.o')], check=True, timeout=60)
    subprocess.run(['xcrun', 'swiftc', '-parse-as-library', *include, '-import-objc-header', str(p/'Harness.h'),
                    str(root/'Horos/Sources/AcquisitionTimeOrdering.swift'), str(root/'Modules/IsiXContracts/Sources/ROIStoring.swift'),
                    *(str(root/'Modules/IsiXROI/Sources'/name) for name in ('ROIArchiveMerge.swift', 'ROIPixelPlace.swift', 'ROIBrushMask.swift', 'ROISliceListCopy.swift')),
                    *(str(p/name) for name in ('Sort.swift', 'Storage.swift', 'ROICases.swift', 'Interval.swift', 'Arrangement.swift')),
                    *module_flags('IsiXImaging', p/'modules'),
                    str(p/'test.o'), '-o', str(p/'test')], check=True, timeout=180)
    subprocess.run([str(p/'test')], check=True, timeout=30)
