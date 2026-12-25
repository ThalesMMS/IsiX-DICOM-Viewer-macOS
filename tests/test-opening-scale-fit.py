#!/usr/bin/env python3
"""Execute production fit geometry and deferred-opening lifecycle with real run-loop delivery.

The workspace loader that cancels the opening fit is in databaseOpenStudy:,
Swift (the browser's ViewerOpener, ViewerOpener.swift).

+openingContentBoundsForPixLists:loadThread:, -cancelOpeningScaleToFit,
-requestOpeningScaleToFit, -finishOpeningScaleToFit and -horosRecordSeriesShown:
are Swift façades in ViewerController+RetrieveAndView.swift, of the viewer's
ViewerSeriesLoad (ViewerSeriesLoad.swift: cancelOpeningScaleToFit,
requestOpeningScaleToFit, finishOpeningScaleToFit, recordSeriesShown) and of
SeriesImageLoader's openingContentBounds (SeriesImageLoader.swift). The façades,
with -updateTilingViewsValue/-setUpdateTilingViewsValue: and the file's
objcAssert, are taken as they stand and compiled with swiftc as an extension of
an Objective-C double of ViewerController; the series load's methods as they
stand in a double of ViewerSeriesLoad that reads the harness's preferences
through IsiXPreferences; with the @try of ViewerController+ImagePipelineSupport.swift
and the real HorosObjCException. The double reaches its instance variables through
accessors spelled as in ViewerController+SwiftIvars.h, and the DCMPix, DCMView
and SeriesView doubles keep the declarations Swift reads in the app's headers.
The DCMView double and the driver stay Objective-C, compiled with clang as
before, with the same cases and checks.

The fit geometry (-scaleToFitForDCMPix:, -isScaledFit, -scaleToFit,
-prepareForWorkspacePresentation, -applyOpeningScaleToFit:) is Swift too, in
DCMView+Geometry.swift, with its arithmetic in IsiXImaging (ViewGeometry):
taken from there and compiled against the module as an extension of the DCMView
double, or from DCMView.m where it still is.

Windows that open together, of one study and modality, open at one scale per
millimetre: shareOpeningScale and ViewerOpeningFit run as they stand over two
windows with contents of different sizes; which windows share it is
SettingsPropagation's (IsiXImaging's tests), and the harness's here. The scales
are in pixels of each window's screen: the one a series fused over another is
drawn on (ViewerSettingsPropagator's backingScale(of:), as it stands).
"""
from pathlib import Path
import re
import subprocess
import sys
sys.path.insert(0, str(__import__('pathlib').Path(__file__).resolve().parent))
import objc_exception_guards
import tempfile
import xml.etree.ElementTree as ET

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
import sources
import isix_modules
import harness_defaults  # the harness's preferences stay in its own process

root = Path(__file__).resolve().parents[1]
# DCMView.m is gone once the class is Swift.
view = (root/'Horos/Sources/DCMView.m').read_text() if (root/'Horos/Sources/DCMView.m').exists() else ''
controller = sources.source_text('ViewerController+RetrieveAndView')
series_load = (root/'Horos/Sources/ViewerSeriesLoad.swift').read_text()
loader = (root/'Horos/Sources/SeriesImageLoader.swift').read_text()
support = sources.source_text('ViewerController+ImagePipelineSupport')

def method(source, signature):
    start = source.index(signature)
    end = re.search(r'\n[-+]\s*\(', source[start+len(signature):])
    return source[start:start+len(signature)+end.start()]

def swift_methods(first, following):
    """The Swift methods from @objc(first) up to the next method's @objc(following)."""
    start = controller.index('    @objc(' + first + ')\n')
    return controller[start:controller.index('    @objc(' + following + ')\n', start)]

def member(source, signature):
    """The member of a Swift type from its signature line up to its closing brace."""
    start = source.index(signature)
    return source[start:source.index('\n    }\n', start) + 7]

def swift_helper(name):
    return re.search(r'(?:@inline\(__always\)\n)?fileprivate func ' + name + r'\b.*?\n}\n', controller, re.S).group(0)

# The fit geometry: Swift once it left DCMView.m.
geometry_swift = None
if '- (void) applyOpeningScaleToFit' in view:
    geometry = '\n'.join(method(view, s) for s in (
        '- (float) scaleToFitForDCMPix:', '- (void) scaleToFit\n', '- (void) prepareForWorkspacePresentation', '- (void) applyOpeningScaleToFit'))
else:
    geometry = ''
    swift_geometry = (root/'Horos/Sources/DCMView+Geometry.swift').read_text()
    def swift_method(selector):
        start = swift_geometry.index('    @objc(' + selector + ')\n')
        return swift_geometry[start:swift_geometry.index('\n    }\n', start) + 7]
    fit_origin = member(swift_geometry, '    private func fitOrigin(scale: Float) -> NSPoint {')
    geometry_swift = ('import AppKit\nimport IsiXImaging\n\nextension DCMView {\n'
                      + ''.join(swift_method(s) for s in ('scaleToFitForDCMPix:', 'isScaledFit', 'scaleToFit', 'prepareForWorkspacePresentation',
                                                          'applyOpeningScaleToFit:'))
                      + fit_origin + '}\n')
    if 'ViewerSettingsPropagator.' in geometry_swift:
        # A fit tells the settings handed between 2D viewers that the view is
        # framed afresh (tests/test-viewer-navigation-equivalence.py); there is
        # no other viewer here.
        geometry_swift += ('\nenum ViewerSettingsPropagator {\n'
                           '    static func reframed(_ view: DCMView) {}\n}\n')
    if 'ViewerFusedPair.' in geometry_swift:
        # Nothing is fused here (tests/test-fused-framing-follows.py).
        geometry_swift += ('\nenum ViewerFusedPair {\n'
                           '    static func frameAlong(with view: DCMView, fresh: Bool) {}\n'
                           '    static func frame(with viewer: ViewerController, fresh: Bool, baseLeads: Bool = false) {}\n}\n')
    if 'self.viewport.' in geometry_swift:
        # The view writes its scale and pan through its viewport of IsiXImaging,
        # which is its fields read and written back; here they are the stand-in's.
        geometry_swift += ('\nextension DCMView {\n    var viewport: ViewportState {\n'
                           '        get { ViewportState(scale: horos_scaleValue, origin: horos_origin) }\n'
                           '        set { horos_scaleValue = newValue.scale; horos_origin = newValue.origin }\n    }\n}\n')
analysis_method = swift_methods('openingContentBoundsForPixLists:loadThread:', 'startLoadImageThread')
policy = swift_methods('updateTilingViewsValue', 'finalizeSeriesViewing') + swift_methods('horosRecordSeriesShown:', 'showWindowTransition')
assert 'func cancelOpeningScaleToFit()' in policy and 'func finishOpeningScaleToFit()' in policy
for facade in ('horosSeriesLoad.cancelOpeningScaleToFit()', 'horosSeriesLoad.requestOpeningScaleToFit()',
               'horosSeriesLoad.finishOpeningScaleToFit()', 'horosSeriesLoad.recordSeriesShown(series)'):
    assert facade in policy, facade
load_methods = ''.join(member(series_load, '    ' + signature) for signature in (
    'func recordSeriesShown(_ series: NSManagedObjectID?) -> Bool {', 'func cancelOpeningScaleToFit() {',
    'func requestOpeningScaleToFit() {', 'func finishOpeningScaleToFit() {', 'private func shareOpeningScale() {'))
density = member((root/'Horos/Sources/ViewerSettingsPropagator.swift').read_text(), '    func backingScale(of viewer: ViewerController) -> Double? {')
opening_fit = series_load[series_load.index('@MainActor private struct ViewerOpeningFit {'):]
opening_fit = opening_fit[:opening_fit.index('\n}\n') + 3]
loader_statics = ''.join(member(loader, '    nonisolated static func ' + name) for name in ('openingContentBounds(of ', 'keyed('))
try_helper = (lambda found: found.group(0) if found else objc_exception_guards.source(log=False))(re.search(r'\n/// Runs `body` as an @try block.*?\nfunc viewerObjCTry.*?\n}\n', support, re.S))
# Wiring guards accompany behavioral execution below. The input events are
# Swift: the keyboard, the mouse buttons and the scroll wheel and gestures.
events = ''.join((root/f'Horos/Sources/DCMView+{name}.swift').read_text() for name in ('Keyboard', 'Mouse', 'Scrolling'))
for signature in ['keyDown:', 'mouseDown:', 'rightMouseDown:', 'otherMouseDown:', 'scrollWheel:', 'magnifyWithEvent:', 'rotateWithEvent:']:
    start = events.index('    @objc(' + signature + ')\n')
    assert 'self.cancelOpeningScaleToFitForInteraction()' in events[start:events.index('\n    }\n', start)], signature
# -changeImageData:::: (Swift) asks for the fit of a series this window has
# not shown yet: one shown before comes back with its saved zoom and pan.
# It is the viewer's ViewerSeriesLoad that gives the viewer its new series.
switch = series_load[series_load.index('                if !sameSeries {\n'):]
switch = switch[:switch.index('\n                }\n')]
assert 'if !recordSeriesShown(series) {\n                        requestOpeningScaleToFit()' in switch
assert 'let series = firstImage()?.series?.objectID' in switch
assert '    private func firstImage(_ index: Int = 0) -> DicomImage? {\n        viewer.horos_fileList(at: index)?.firstObject as? DicomImage' in series_load
# The workspace loader of databaseOpenStudy: is the browser's ViewerOpener's.
browser = (root/'Horos/Sources/ViewerOpener.swift').read_text()
a=browser.index('v?.setImageRows(rows, columns: columns)')
assert 'v?.cancelOpeningScaleToFit()' in browser[a:browser.index('v?.setScaleValue(scale * factor)',a)]
for language in ('Base','ja-JP'):
    tree = ET.parse(root/f'Preference Panes/OSIViewerPreferencePane/{language}.lproj/OSIViewerPreferencePanePref.xib')
    for key in ('ScaleToFitOnOpen','AlwaysScaleToFit'):
        assert len(tree.findall(f'.//binding[@keyPath="values.{key}"]')) == 1
sys.path.insert(0, str(Path(__file__).resolve().parent))
import default_preferences  # noqa: E402
assert default_preferences.registered().get('ScaleToFitOnOpen') == '1'

# The doubles, as Swift and the driver see them. Only the declarations Swift
# reads are spelled as in the app's headers (DCMPix.h, DCMView.h,
# SeriesView.swift, ViewerController+SwiftIvars.h, AppController.h).
header = r'''
#pragma clang diagnostic ignored "-Wnullability-completeness"
#import <Cocoa/Cocoa.h>
#import <CoreData/CoreData.h>
#import "HorosObjCException.h"
#include "HorosContentBounds.h"
extern int delayedTileWindows;
extern BOOL sharesOpeningScale;
@class ViewerController;
extern NSArray<ViewerController*> *displayedViewers;
@interface DCMPix:NSObject {
@public BOOL loaded;
}
@property(nonatomic) long pwidth,pheight;
@property(nonatomic) double pixelRatio;
@property BOOL shutterEnabled;
@property NSRect shutterRect;
@property(nonatomic) float *fImage;
@property BOOL isRGB;
@property(copy) NSString *modalityString, *rescaleType, *calculatedUnit;
- (BOOL) isLoaded;
- (void) setIsLoaded:(BOOL)value;
@end
@class Window;
@interface DCMView:NSObject {
@public BOOL firstTimeDisplay,scaleToFitNoReentry; NSPoint origin; float scaleValue;
}
@property(retain) DCMPix *curDCM;
@property(retain) NSMutableArray *dcmPixList;
@property NSRect bounds;
@property double backing;
@property float rotation,storedRotation;
@property NSInteger fits,restores,savedOrigins;
@property float scaleValue;
@property NSPoint origin;
@property double pixelSpacing;
@property float horos_previousScalingFactor;
@property(retain) Window *window;
@property NSPoint horos_origin;
@property float horos_scaleValue;
@property BOOL horos_scaleToFitNoReentry, horos_firstTimeDisplay;
@property(nonatomic) BOOL needsDisplay;
- (NSRect) convertRectToBacking:(NSRect)r NS_SWIFT_NAME(convertToBacking(_:));
- (void) updatePresentationStateFromSeries;
- (void) setOriginX:(float)x Y:(float)y;
@end
@interface Series:NSObject {
@public NSMutableArray *views;
}
- (NSMutableArray*) imageViews;
- (void) setImageViews:(NSArray*)imageViews;
@end
@interface Content:NSObject
-(void)layoutSubtreeIfNeeded;
@end
@interface Window:NSObject
@property(retain) Content *contentView;
@property double backingScaleFactor;
@end
@interface ViewerController:NSObject {
@public BOOL openingScaleToFitRequested,windowWillClose,updateTilingViews; Series *seriesView;
 NSThread *loadingThread; NSDictionary *openingContentBoundsByPixels;
}
@property(retain) Window *window;
@property(assign, nullable) ViewerController *blending;
- (nullable DCMView*) imageView;
@property(assign) BOOL horos_openingScaleToFitRequested;
@property(retain, nullable) NSDictionary* horos_openingContentBoundsByPixels;
@property(retain, nullable) NSThread* horos_loadingThread;
@property(retain, nullable) Series* horos_seriesView;
@property(assign) BOOL horos_windowWillClose;
@property(assign) BOOL horos_updateTilingViews;
@end
'''

# The viewer's state the extracted methods reach: the fit asked at opening
# waits in delayed calls of its own (ViewerImageViews in the app).
HARNESS_STATE = '''
@MainActor final class HarnessImageViews { let openingScaleToFit = DeferredCalls() }
@MainActor private var harnessImageViews: [ObjectIdentifier: HarnessImageViews] = [:]
@MainActor extension ViewerController {
    var imageViewsState: HarnessImageViews {
        if let state = harnessImageViews[ObjectIdentifier(self)] { return state }
        let state = HarnessImageViews()
        harnessImageViews[ObjectIdentifier(self)] = state
        return state
    }
}
// The window arranger's tiling put off, which the fit waits for: the
// harness's delayedTileWindows says whether one is waiting.
@MainActor final class HarnessArranger { var isTilingScheduled: Bool { delayedTileWindows != 0 } }
@MainActor final class HarnessAppController { let windowArranger = HarnessArranger() }
final class HarnessProcessGraph: Sendable { @MainActor var appController: HarnessAppController? { HarnessAppController() } }
func harnessDisplayed() -> [ViewerController] { (displayedViewers as? [ViewerController]) ?? [] }
func harnessShares() -> Bool { sharesOpeningScale.boolValue }
/// The viewers on screen, and whether two of them open at one scale (ViewerSettingsPropagator).
struct HarnessRegistry { var displayedViewers: [ViewerController] { harnessDisplayed() }; var aliveViewers: [ViewerController] { displayedViewers } }
@MainActor struct HarnessSettings {
    let registry = HarnessRegistry()
    func sharesOpeningScale(with other: ViewerController) -> Bool { harnessShares() }
DENSITY}
extension ViewerController {
    /// 0 when it is not known.
    @MainActor @objc func harnessBackingScale() -> Double { settingsPropagator.backingScale(of: self) ?? 0 }
}
@MainActor extension ViewerController { var settingsPropagator: HarnessSettings { HarnessSettings() } }
struct HarnessSessionGraph { let processGraph = HarnessProcessGraph(), registry = HarnessRegistry() }

OPENINGFIT

// The viewer's series load, with the methods under test; its preferences are
// the harness's own.
@MainActor final class ViewerSeriesLoad {
    unowned(unsafe) let viewer: ViewerController
    let preferences: any PreferenceStore = UserDefaults.standard
    private var shownSeries: Set<NSManagedObjectID> = []
    private var openingFits: [ViewerOpeningFit] = []
    var graph: HarnessSessionGraph { HarnessSessionGraph() }
    init(viewer: ViewerController) { self.viewer = viewer }
LOADMETHODS}
@MainActor private var harnessLoads: [ObjectIdentifier: ViewerSeriesLoad] = [:]
@MainActor extension ViewerController {
    var horosSeriesLoad: ViewerSeriesLoad {
        if let load = harnessLoads[ObjectIdentifier(self)] { return load }
        let load = ViewerSeriesLoad(viewer: self)
        harnessLoads[ObjectIdentifier(self)] = load
        return load
    }
}
enum SeriesImageLoader {
LOADERSTATICS}
'''.replace('OPENINGFIT', opening_fit).replace('DENSITY', density.replace('$0.blending()', '$0.blending')).replace('LOADMETHODS', load_methods).replace('LOADERSTATICS', loader_statics)

# The Swift under test: the extracted methods, with the helpers they call.
identity = (root/'Horos/Sources/IdentityToken.swift').read_text()
extension = ('import AppKit\nimport CoreData\nimport Synchronization\nimport IsiXImaging\nimport IsiXPreferences\n\n'
             + swift_helper('objcAssert') + '\n' + try_helper
             + HARNESS_STATE
             + '@MainActor extension ViewerController {\n' + policy + analysis_method + '}\n')

code = r'''
#import "Harness.h"
#include <math.h>
#include <assert.h>
// The Swift methods, as the Objective-C of the app sees them.
@interface ViewerController (RetrieveAndView)
- (void) requestOpeningScaleToFit;
- (void) finishOpeningScaleToFit;
- (void) cancelOpeningScaleToFit;
- (BOOL) horosRecordSeriesShown:(NSManagedObjectID*)series;
- (double) harnessBackingScale;
+ (NSDictionary*) openingContentBoundsForPixLists:(NSArray*)lists loadThread:(NSThread*)thread;
@end
// The fit geometry, in DCMView.m or in Swift.
@interface DCMView (Geometry)
- (float) scaleToFitForDCMPix: (DCMPix*) d;
- (void) scaleToFit;
- (BOOL) isScaledFit;
- (void) prepareForWorkspacePresentation;
- (void) applyOpeningScaleToFit: (NSRect) content;
@end
int delayedTileWindows;
BOOL sharesOpeningScale;
NSArray<ViewerController*> *displayedViewers;
static NSCondition *contentGate;
static BOOL releaseContent;
static int contentReaders;
@implementation DCMPix
@synthesize fImage;
-(float *)fImage {
 if(contentGate){[contentGate lock];contentReaders++;[contentGate broadcast];while(!releaseContent)[contentGate wait];[contentGate unlock];}
 return fImage;
}
-(BOOL)isLoaded {return loaded;}
-(void)setIsLoaded:(BOOL)value {loaded=value;}
@end
@implementation DCMView
@synthesize scaleValue, origin;
-(NSRect)convertRectToBacking:(NSRect)r {return NSMakeRect(0,0,r.size.width*self.backing,r.size.height*self.backing);}
-(void)setNeedsDisplay:(BOOL)b {self.fits++;}
-(BOOL)needsDisplay {return NO;}
-(NSPoint)horos_origin {return origin;}
-(void)setHoros_origin:(NSPoint)value {origin=value;}
-(float)horos_scaleValue {return scaleValue;}
-(void)setHoros_scaleValue:(float)value {scaleValue=value;}
-(BOOL)horos_scaleToFitNoReentry {return scaleToFitNoReentry;}
-(void)setHoros_scaleToFitNoReentry:(BOOL)value {scaleToFitNoReentry=value;}
-(BOOL)horos_firstTimeDisplay {return firstTimeDisplay;}
-(void)setHoros_firstTimeDisplay:(BOOL)value {firstTimeDisplay=value;}
-(void)setOriginX:(float)x Y:(float)y {origin=NSMakePoint(x,y);self.savedOrigins++;} // saves the pan with the series
-(void)updatePresentationStateFromSeries {self.restores++;self.rotation=self.storedRotation;self.scaleValue=.1;origin=NSMakePoint(70,20);}
GEOMETRY
@end
@implementation Series
-(NSMutableArray*)imageViews {return views;}
-(void)setImageViews:(NSArray*)imageViews {[views release];views=[imageViews mutableCopy];}
@end
@implementation Content
-(void)layoutSubtreeIfNeeded {}
@end
@implementation Window
@end
@implementation ViewerController
@synthesize horos_openingScaleToFitRequested=openingScaleToFitRequested, horos_openingContentBoundsByPixels=openingContentBoundsByPixels;
@synthesize horos_loadingThread=loadingThread, horos_seriesView=seriesView, horos_windowWillClose=windowWillClose, horos_updateTilingViews=updateTilingViews;
-(DCMView*)imageView {return seriesView.imageViews.firstObject;}
@end
static void tick(void) { [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.12]]; }
#define check(...) do { if(!(__VA_ARGS__)) { NSLog(@"FAIL %s",#__VA_ARGS__); return 1; } } while(0)
int main(){@autoreleasepool{
 DCMView *v=[DCMView new];v.curDCM=[DCMPix new];v.curDCM.isLoaded=YES;v.dcmPixList=[NSMutableArray arrayWithObject:v.curDCM];v.curDCM.pwidth=640;v.curDCM.pheight=240;
 v.bounds=NSMakeRect(0,0,901,511);v.backing=1;
 int cases=0;
 for(int retina=1;retina<=2;retina++) for(int shutter=0;shutter<2;shutter++)
 for(int ratio=1;ratio<=3;ratio++) for(int angle=0;angle<360;angle+=15) {
  v.backing=retina;v.curDCM.pixelRatio=ratio*.5;v.rotation=angle;
  v.curDCM.shutterEnabled=shutter;v.curDCM.shutterRect=NSMakeRect(37,19,310,170);
  [v scaleToFit];
  double w=shutter?310:640,h=shutter?170:240,cx=shutter?192:320,cy=shutter?104:120;
  double maxX=0,maxY=0;
  for(int ix=0;ix<2;ix++)for(int iy=0;iy<2;iy++) {
   double x=(cx+(ix-.5)*w-320)*v.scaleValue+v->origin.x;
   double y=(cy+(iy-.5)*h-120)*v.scaleValue*v.curDCM.pixelRatio-v->origin.y;
   double r=angle*M_PI/180,xx=x*cos(r)-y*sin(r),yy=x*sin(r)+y*cos(r);
   maxX=fmax(maxX,fabs(xx));maxY=fmax(maxY,fabs(yy));
  }
  check(maxX<=901*retina/2.+.001 && maxY<=511*retina/2.+.001);
  check(fabs(maxX-901*retina/2.)<.001 || fabs(maxY-511*retina/2.)<.001);
  // Fitted, until it is zoomed or panned, on one axis too.
  check([v isScaledFit]);
  NSPoint fitOrigin=v->origin;float fitScale=v.scaleValue;
  v.scaleValue=fitScale*1.03;check(![v isScaledFit]);v.scaleValue=fitScale;
  v->origin=NSMakePoint(fitOrigin.x+40,fitOrigin.y);check(![v isScaledFit]);
  v->origin=NSMakePoint(fitOrigin.x,fitOrigin.y-40);check(![v isScaledFit]);
  v->origin=fitOrigin;check([v isScaledFit]);
  cases++;
 }
 v.curDCM.shutterEnabled=NO;v.curDCM.pixelRatio=1;v.backing=1;v.storedRotation=37;v->firstTimeDisplay=NO;
 v.fits=0;
 ViewerController *c=[ViewerController new];c->seriesView=[Series new];c->seriesView.imageViews=@[v];
 c.window=[Window new];c.window.contentView=[Content new];
 NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
 [defaults setBool:NO forKey:@"ScaleToFitOnOpen"];
 [c requestOpeningScaleToFit];tick();check(v.fits==0);
 [defaults setBool:YES forKey:@"ScaleToFitOnOpen"];
 [c requestOpeningScaleToFit];[c cancelOpeningScaleToFit];tick();check(v.fits==0); // manual/workspace cancellation
 delayedTileWindows=YES;[c requestOpeningScaleToFit];tick();check(v.fits==0);
 delayedTileWindows=NO;v.bounds=NSMakeRect(0,0,450,800); // final layout differs
 [c finishOpeningScaleToFit];check(v.fits==1 && v.restores==1 && v.rotation==37);
 check(fabs(v.scaleValue-[v scaleToFitForDCMPix:v.curDCM])<.0001);
 [c finishOpeningScaleToFit];check(v.fits==1); // consumed once
 v.scaleValue=.3;v->origin=NSMakePoint(4,5);tick();check(v.fits==1 && v.scaleValue==.3f && v->origin.x==4);
 // Workspace values written after preparation must survive the first draw.
 [v prepareForWorkspacePresentation];v.scaleValue=.4;v->origin=NSMakePoint(9,11);
 [v prepareForWorkspacePresentation];check(v.scaleValue==.4f && v->origin.x==9 && v.restores==1);
 // A replacement cancels old deferred callbacks and fits only the new tiles.
 DCMView *second=[DCMView new];second.curDCM=v.curDCM;second.bounds=NSMakeRect(0,0,300,200);second.backing=2;
 [c requestOpeningScaleToFit];[c cancelOpeningScaleToFit];c->seriesView.imageViews=@[second];
 [c requestOpeningScaleToFit];tick();check(second.fits==1 && v.fits==1);
 [c requestOpeningScaleToFit];[defaults setBool:NO forKey:@"ScaleToFitOnOpen"];tick();check(second.fits==1);
 [defaults setBool:YES forKey:@"ScaleToFitOnOpen"];
 [c requestOpeningScaleToFit];c->windowWillClose=YES;tick();check(second.fits==1);
 [c cancelOpeningScaleToFit];
 // Content inside the matrix: off-centre body, disconnected arm, isolated
 // bright marker, table line and noisy air. Exercise the production detector
 // and opening method, not a duplicate geometry calculation.
 float *pixels=malloc(512*512*sizeof(float));
 for(int y=0;y<512;y++)for(int x=0;x<512;x++) {
  double body=pow((x-280)/120.,2)+pow((y-210)/70.,2);
  double arm=pow((x-80)/20.,2)+pow((y-210)/22.,2);
  pixels[y*512+x]=(body<=1||arm<=1)?40:-1000+(x*7+y*3)%5;
  if(y==470 && x>10 && x<500)pixels[y*512+x]=500;
 }
 pixels[35*512+490]=3000;
 HorosContentRect box;
 check(HorosFindContentBounds(pixels,false,false,512,512,&box));
 check(box.x<60 && box.x+box.width>400 && box.y<140 && box.y+box.height>280);
 check(box.y+box.height<400 && box.x+box.width<480); // no table / marker zoom-out
 v.curDCM.pwidth=v.curDCM.pheight=512;v.curDCM.fImage=pixels;v->firstTimeDisplay=YES;
 v.curDCM.shutterEnabled=NO;v.bounds=NSMakeRect(0,0,901,511);
 for(int retina=1;retina<=2;retina++)for(int angle=0;angle<180;angle+=30) {
  v.backing=retina;v.rotation=angle;v.curDCM.pixelRatio=1.5;
  NSInteger saved=v.savedOrigins;
  [v applyOpeningScaleToFit:NSMakeRect(box.x,box.y,box.width,box.height)];
  check(v.scaleValue>[v scaleToFitForDCMPix:v.curDCM]*1.05);
  check(v.savedOrigins==saved+1); // the pan is saved with the series, as the zoom is
  for(int ix=0;ix<2;ix++)for(int iy=0;iy<2;iy++) {
   double x=(box.x+ix*box.width-256)*v.scaleValue+v->origin.x;
   double y=(box.y+iy*box.height-256)*v.scaleValue*1.5-v->origin.y;
   double r=angle*M_PI/180,xx=x*cos(r)-y*sin(r),yy=x*sin(r)+y*cos(r);
   check(fabs(xx)<=901*retina/2.+.01 && fabs(yy)<=511*retina/2.+.01);
  }
 }
 for(int i=0;i<512*512;i++)pixels[i]=-pixels[i];
 HorosContentRect inverted;check(HorosFindContentBounds(pixels,false,false,512,512,&inverted));
 check(fabs(inverted.x-box.x)<.01 && fabs(inverted.height-box.height)<.01);
 // A curved, hollow table has a large bounding box; a padded straight support
 // has real area. Neither should pull the body/arm fit down. Rotate the source
 // pixels too, so rejection is not tied to the bottom of an axial picture.
 for(int i=0;i<512*512;i++)pixels[i]=-pixels[i];
 float *tablePixels=malloc(512*512*sizeof(float));
 for(int table=0;table<2;table++)for(int turn=0;turn<4;turn++) {
  for(int y=0;y<512;y++)for(int x=0;x<512;x++) {
   double curve=440-.002*(x-256)*(x-256);
   BOOL support=table ? (y>=430 && y<=445) :
       (fabs(y-curve)<=3.5 || fabs(y-curve-18)<=3.5 ||
        ((x<=27 || x>=485) && y>=curve && y<=curve+18));
   float value=(support && x>=24 && x<=488)?500:pixels[y*512+x];
   int xx=x,yy=y;
   for(int r=0;r<turn;r++){int oldX=xx;xx=511-yy;yy=oldX;}
   tablePixels[yy*512+xx]=value;
  }
  HorosContentRect actual,expected=box;
  for(int r=0;r<turn;r++)expected=(HorosContentRect){512-expected.y-expected.height,expected.x,expected.height,expected.width};
  check(HorosFindContentBounds(tablePixels,false,false,512,512,&actual));
  check(fabs(actual.x-expected.x)<6 && fabs(actual.y-expected.y)<6);
  check(fabs(actual.width-expected.width)<6 && fabs(actual.height-expected.height)<6);
 }
 // CT padding/air can form a low-density bridge from the body to table rails.
 // Raw HU, not the displayed WL/WW, must break that bridge. Keep a hollow
 // chest wall enclosing aerated lungs as well as the detached arm.
 for(int y=0;y<512;y++)for(int x=0;x<512;x++) {
  double body=pow((x-280)/120.,2)+pow((y-210)/70.,2);
  double curve=440-.002*(x-256)*(x-256);
  float value=pixels[y*512+x];
  if(body<.7)value=-850;
  if(y>280 && y<curve && x>=24 && x<=488)value=-800+(x*7+y*3)%50;
  if(x>=24 && x<=488 && (fabs(y-curve)<=3.5 || fabs(y-curve-18)<=3.5 ||
     ((x<=27 || x>=485) && y>=curve && y<=curve+18)))value=500;
  tablePixels[y*512+x]=value;
 }
 HorosContentRect ct,relative;
 check(HorosFindContentBounds(tablePixels,false,true,512,512,&ct));
 check(HorosFindContentBounds(tablePixels,false,false,512,512,&relative));
 check(fabs(ct.x-box.x)<6 && fabs(ct.y-box.y)<6 && fabs(ct.width-box.width)<6 && fabs(ct.height-box.height)<6);
 check(relative.y+relative.height>450); // bridge reproduces the old fit
 v.curDCM.fImage=tablePixels;v.curDCM.modalityString=@"CT";v.curDCM.rescaleType=@"HU";
 v.rotation=0;v.curDCM.pixelRatio=1;v.backing=1;
 [v applyOpeningScaleToFit:NSMakeRect(ct.x,ct.y,ct.width,ct.height)];float ctZoom=v.scaleValue;
 check(fabs((ct.x+ct.width*.5-256)*ctZoom+v->origin.x)<.01);
 check(fabs((ct.y+ct.height*.5-256)*ctZoom-v->origin.y)<.01);
 [v applyOpeningScaleToFit:NSMakeRect(relative.x,relative.y,relative.width,relative.height)];check(v.scaleValue<ctZoom);

 v.curDCM.fImage=pixels;v.curDCM.modalityString=nil;v.curDCM.rescaleType=nil;
 // A compact component below the body and an elongated, solid detached limb
 // are anatomy candidates, not supports to remove because of their location.
 for(int y=0;y<512;y++)for(int x=0;x<512;x++) {
  double leg=pow((x-350)/45.,2)+pow((y-400)/55.,2);
  double limb=pow((x-80)/20.,2)+pow((y-210)/110.,2);
  tablePixels[y*512+x]=(leg<=1 || limb<=1)?40:pixels[y*512+x];
 }
 HorosContentRect anatomy;
 check(HorosFindContentBounds(tablePixels,false,false,512,512,&anatomy));
 check(anatomy.x<60 && anatomy.y<100 && anatomy.y+anatomy.height>455);
 free(tablePixels);
 for(int i=0;i<512*512;i++)pixels[i]=0;
 check(!HorosFindContentBounds(pixels,false,false,512,512,&box));
 pixels[210*512+280]=3000;check(!HorosFindContentBounds(pixels,false,false,512,512,&box));
 [v applyOpeningScaleToFit:NSZeroRect];check(v.scaleValue==[v scaleToFitForDCMPix:v.curDCM] && v->origin.x==0 && v->origin.y==0);
 for(int i=0;i<512*512;i++)pixels[i]=(i*7)%101;
 check(!HorosFindContentBounds(pixels,false,false,512,512,&box));
 for(int i=0;i<512*512;i++)pixels[i]=NAN;
 check(!HorosFindContentBounds(pixels,false,false,512,512,&box));
 unsigned char *rgb=(unsigned char*)pixels;
 for(int y=0;y<512;y++)for(int x=0;x<512;x++) {
  unsigned char *p=rgb+4*(y*512+x);p[0]=255;p[1]=p[2]=p[3]=0;
  if(x<300 && y>=180 && y<300){p[1]=140;p[2]=220;p[3]=80;}
 }
 check(HorosFindContentBounds(pixels,true,false,512,512,&box));check(box.x==0 && box.y<180 && box.y+box.height>=300);
 // The opening slice and the last slice are small; only an interior slice
 // spans the full anatomy. Execute the real series worker, then fit all its
 // cuts with a single stable presentation.
 NSMutableArray *stack=[NSMutableArray array];
 NSRect expected=NSZeroRect, firstBounds=NSZeroRect, middleBounds=NSZeroRect;
 for(int slice=0;slice<3;slice++) {
  DCMPix *p=[DCMPix new];p.pwidth=p.pheight=512;p.pixelRatio=1;p.isLoaded=YES;
  p.modalityString=@"CT";p.rescaleType=@"HU";p.fImage=malloc(512*512*sizeof(float));
  for(int y=0;y<512;y++)for(int x=0;x<512;x++) {
   double ellipse=slice==1 ? pow((x-290)/150.,2)+pow((y-300)/150.,2) : pow((x-200)/35.,2)+pow((y-120)/40.,2);
   p.fImage[y*512+x]=ellipse<=1?40:-1000;
  }
  HorosContentRect r;check(HorosFindContentBounds(p.fImage,false,true,512,512,&r));
  NSRect frame=NSMakeRect(r.x,r.y,r.width,r.height);expected=NSUnionRect(expected,frame);
  if(slice==0)firstBounds=frame;if(slice==1)middleBounds=frame;
  [stack addObject:p];
 }
 check(!NSContainsRect(firstBounds,middleBounds)); // regression in single-cut fit
 contentGate=[NSCondition new];releaseContent=NO;contentReaders=0;
 __block NSDictionary *envelopes=nil;__block BOOL heartbeat=NO;
 NSOperationQueue *worker=[NSOperationQueue new];
 [worker addOperationWithBlock:^{envelopes=[[ViewerController openingContentBoundsForPixLists:@[stack] loadThread:NSThread.currentThread] retain];}];
 NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:5];
 BOOL entered=NO;
 while(!entered && deadline.timeIntervalSinceNow>0){tick();[contentGate lock];entered=contentReaders>0;[contentGate unlock];}
 check(entered && worker.operationCount>0);
 [[NSOperationQueue mainQueue] addOperationWithBlock:^{heartbeat=YES;}];tick();
 check(heartbeat && worker.operationCount>0); // blocked pixel analysis leaves main loop usable
 [contentGate lock];releaseContent=YES;[contentGate broadcast];[contentGate unlock];
 while(worker.operationCount && deadline.timeIntervalSinceNow>0)tick();check(worker.operationCount==0);
 [contentGate release];contentGate=nil;
 NSRect envelope=[envelopes[[NSValue valueWithNonretainedObject:stack]] rectValue];
 check(NSEqualRects(envelope,expected));
 v.curDCM=stack.firstObject;v.dcmPixList=stack;v.backing=1;v.bounds=NSMakeRect(0,0,901,511);
 for(int angle=0;angle<180;angle+=30) {
  v.rotation=angle;[v applyOpeningScaleToFit:envelope];
  for(NSValue *r in @[[NSValue valueWithRect:firstBounds],[NSValue valueWithRect:middleBounds]]) {
   NSRect rect=r.rectValue;
   for(int ix=0;ix<2;ix++)for(int iy=0;iy<2;iy++) {
    double x=(rect.origin.x+ix*rect.size.width-256)*v.scaleValue+v->origin.x;
    double y=(rect.origin.y+iy*rect.size.height-256)*v.scaleValue-v->origin.y;
    double angleR=angle*M_PI/180,xx=x*cos(angleR)-y*sin(angleR),yy=x*sin(angleR)+y*cos(angleR);
    check(fabs(xx)<=901/2.+.01 && fabs(yy)<=511/2.+.01);
   }
  }
 }
 // A loading request first displays the full matrix. Manual interaction then
 // cancels the pending fit even if the completed envelope arrives later.
 c->windowWillClose=NO;c->seriesView.imageViews=@[v];c->loadingThread=[NSThread new];
 [c requestOpeningScaleToFit];tick();check(c->openingScaleToFitRequested);
 check(v.scaleValue==[v scaleToFitForDCMPix:v.curDCM]);
 [c cancelOpeningScaleToFit];v.scaleValue=.7;v->origin=NSMakePoint(31,47);
 c->openingContentBoundsByPixels=envelopes;c->loadingThread=nil;[c finishOpeningScaleToFit];
 check(v.scaleValue==.7f && v->origin.x==31 && v->origin.y==47);
 [c requestOpeningScaleToFit];tick();check(!c->openingScaleToFitRequested);
 // Windows that open together: one scale per millimetre, the content of each centred and whole.
 DCMView *sides[2];ViewerController *windows[2];
 const double spacing[2]={.1,.2};const NSRect contents[2]={NSMakeRect(20,60,400,400),NSMakeRect(250,30,250,200)};
 for(int i=0;i<2;i++) {
  DCMView *w=sides[i]=[DCMView new];w.curDCM=[DCMPix new];w.curDCM.isLoaded=YES;w.curDCM.pwidth=w.curDCM.pheight=512;w.curDCM.pixelRatio=1;
  w.dcmPixList=[NSMutableArray arrayWithObject:w.curDCM];w.bounds=NSMakeRect(0,0,800,800);w.backing=1;w.pixelSpacing=spacing[i];w->firstTimeDisplay=YES;
  ViewerController *o=windows[i]=[ViewerController new];o->seriesView=[Series new];o->seriesView.imageViews=@[w];o.window=[Window new];o.window.contentView=[Content new];
  o.horos_openingContentBoundsByPixels=@{[NSValue valueWithNonretainedObject:w.dcmPixList]:[NSValue valueWithRect:contents[i]]};
 }
 DCMView *left=sides[0],*right=sides[1];
 displayedViewers=[@[windows[0],windows[1]] retain];sharesOpeningScale=YES;
 #define centred(i,s) (fabs(sides[i]->origin.x-(256-NSMidX(contents[i]))*(s))<.01 && fabs(sides[i]->origin.y-(NSMidY(contents[i])-256)*(s))<.01)
 #define near(a,b) (fabs((a)-(b))<.0001)
 #define openBoth() do { for(int i=0;i<2;i++)[windows[i] requestOpeningScaleToFit]; } while(0)
 // Alone, the first fits at 2 and the second at 3.2: 20 and 16 pixels of the window per millimetre.
 windows[1].horos_loadingThread=[NSThread new];openBoth();tick();
 check(near(right.scaleValue,800/512.) && near(left.scaleValue/.1,right.scaleValue/.2)); // no closer than the one still loading can
 check(centred(0,left.scaleValue));
 windows[1].horos_loadingThread=nil;[windows[1] finishOpeningScaleToFit];
 check(near(left.scaleValue,1.6) && near(right.scaleValue,3.2));
 check(centred(0,1.6) && centred(1,3.2));
 // Panned or zoomed since it was fitted, a window stays as the user left it.
 windows[1].horos_loadingThread=[NSThread new];openBoth();tick();
 left->origin=NSMakePoint(3,4);float panned=left.scaleValue;
 windows[1].horos_loadingThread=nil;[windows[1] finishOpeningScaleToFit];
 check(left.scaleValue==panned && left->origin.x==3 && near(right.scaleValue,3.2) && centred(1,3.2));
 // The interaction cancels the fit of the window still loading, which the others leave alone too.
 windows[0].horos_loadingThread=windows[1].horos_loadingThread=[NSThread new];openBoth();tick();
 [windows[1] cancelOpeningScaleToFit];float untouched=right.scaleValue;
 windows[0].horos_loadingThread=windows[1].horos_loadingThread=nil;[windows[0] finishOpeningScaleToFit];[windows[1] finishOpeningScaleToFit];
 check(near(left.scaleValue,2) && centred(0,2) && right.scaleValue==untouched);
 // Without the propagation of the zoom, and after the windows that opened before.
 sharesOpeningScale=NO;openBoth();tick();
 check(near(left.scaleValue,2) && centred(0,2) && near(right.scaleValue,3.2) && centred(1,3.2));
 sharesOpeningScale=YES;[windows[1] requestOpeningScaleToFit];tick();
 check(near(left.scaleValue,2) && near(right.scaleValue,3.2));
 // The second on a screen of two pixels in a point: the scale per millimetre is the same in points.
 right.backing=2;right.horos_previousScalingFactor=2;left.horos_previousScalingFactor=1;openBoth();tick();
 check(near(left.scaleValue,1.6) && near(right.scaleValue,6.4) && centred(0,1.6) && centred(1,6.4));
 // The density is that of the screen the view was drawn on, or else of its window; fused, of the view it is drawn in.
 check(windows[0].harnessBackingScale==1 && windows[1].harnessBackingScale==2);
 windows[1].blending=windows[0];check(windows[0].harnessBackingScale==2 && windows[1].harnessBackingScale==2);
 windows[1].blending=nil;right.horos_previousScalingFactor=0;check(windows[1].harnessBackingScale==0);
 right.window=[Window new];right.window.backingScaleFactor=3;check(windows[1].harnessBackingScale==3);
 displayedViewers=nil;
 puts("PASS: windows that open together share the scale per millimetre at which the content of each fits; one the user framed, and one opened before, keep theirs");
 // A breast of 70 x 170 mm at the edge of a detector of 233 x 287 mm, and a side marker of 20 x 8 mm in the opposite
 // corner. The search for the content leaves the marker out, as it does the isolated marks of a slice; a projection
 // image is not framed by it, and the marker is in the window.
 const double mm=.28;const NSRect marker=NSMakeRect(205/mm,8/mm,20/mm,8/mm);
 DCMPix *projection=[DCMPix new];projection.pwidth=832;projection.pheight=1024;projection.pixelRatio=1;projection.isLoaded=YES;
 projection.fImage=malloc(832*1024*sizeof(float));
 for(int y=0;y<1024;y++)for(int x=0;x<832;x++) {
  double breast=pow(x*mm/70,2)+pow((y*mm-143)/85,2);
  projection.fImage[y*832+x]=(breast<=1 || NSPointInRect(NSMakePoint(x,y),marker))?2000:(x*7+y*3)%5;
 }
 DCMView *radiograph=[DCMView new];radiograph.curDCM=projection;radiograph.backing=1;radiograph->firstTimeDisplay=YES;
 radiograph.bounds=NSMakeRect(0,0,1250,1300);
 for(NSString *modality in @[@"MR",@"MG",@"US"]) {
  projection.modalityString=modality;NSArray *series=@[projection];
  [worker addOperationWithBlock:^{envelopes=[[ViewerController openingContentBoundsForPixLists:@[series] loadThread:NSThread.currentThread] retain];}];
  [worker waitUntilAllOperationsAreFinished];check(envelopes!=nil);
  NSValue *content=envelopes[[NSValue valueWithNonretainedObject:series]];
  [radiograph applyOpeningScaleToFit:content?content.rectValue:NSZeroRect];
  BOOL shown=YES;
  for(int ix=0;ix<2;ix++)for(int iy=0;iy<2;iy++) {
   double x=(marker.origin.x+ix*marker.size.width-416)*radiograph.scaleValue+radiograph->origin.x;
   double y=(marker.origin.y+iy*marker.size.height-512)*radiograph.scaleValue-radiograph->origin.y;
   shown=shown && fabs(x)<=1250/2. && fabs(y)<=1300/2.;
  }
  BOOL whole=![modality isEqualToString:@"MR"];
  check(shown==whole && [radiograph isScaledFit]==whole);
 }
 free(projection.fImage);
 puts("PASS: a projection image opens whole, with the side marker far from the anatomy; the same pixels as a slice are framed on their content");
 // Uncertain slices and incompatible geometry must not produce a tight fit.
 DCMPix *uncertain=stack.lastObject;
 for(int i=0;i<512*512;i++)uncertain.fImage[i]=-1000;
 [worker addOperationWithBlock:^{envelopes=[[ViewerController openingContentBoundsForPixLists:@[stack] loadThread:NSThread.currentThread] retain];}];
 [worker waitUntilAllOperationsAreFinished];
 check(NSEqualRects([envelopes[[NSValue valueWithNonretainedObject:stack]] rectValue],NSMakeRect(0,0,512,512)));
 uncertain.pixelRatio=2;
 [worker addOperationWithBlock:^{envelopes=[[ViewerController openingContentBoundsForPixLists:@[stack] loadThread:NSThread.currentThread] retain];}];
 [worker waitUntilAllOperationsAreFinished];check(envelopes.count==0);
 NSThread *cancelled=[NSThread new];[cancelled cancel];
 [worker addOperationWithBlock:^{envelopes=[[ViewerController openingContentBoundsForPixLists:@[stack] loadThread:cancelled] retain];}];
 [worker waitUntilAllOperationsAreFinished];check(envelopes==nil);
 for(DCMPix *p in stack)free(p.fImage);
 free(pixels);
 // Series this window has shown come back as they were left; a new one is fitted.
 NSEntityDescription *entity=[NSEntityDescription new];entity.name=@"Series";entity.managedObjectClassName=@"NSManagedObject";
 NSManagedObjectModel *model=[NSManagedObjectModel new];model.entities=@[entity];
 NSPersistentStoreCoordinator *store=[[NSPersistentStoreCoordinator alloc] initWithManagedObjectModel:model];
 [store addPersistentStoreWithType:NSInMemoryStoreType configuration:nil URL:nil options:nil error:nil];
 NSManagedObjectContext *context=[[NSManagedObjectContext alloc] initWithConcurrencyType:NSMainQueueConcurrencyType];context.persistentStoreCoordinator=store;
 NSManagedObject *seriesA=[[NSManagedObject alloc] initWithEntity:entity insertIntoManagedObjectContext:context];
 NSManagedObject *seriesB=[[NSManagedObject alloc] initWithEntity:entity insertIntoManagedObjectContext:context];
 [context obtainPermanentIDsForObjects:@[seriesA,seriesB] error:nil];
 ViewerController *other=[ViewerController new];
 check(![c horosRecordSeriesShown:seriesA.objectID] && ![c horosRecordSeriesShown:seriesB.objectID]);
 check([c horosRecordSeriesShown:seriesA.objectID] && [c horosRecordSeriesShown:seriesB.objectID]);
 check(![other horosRecordSeriesShown:seriesA.objectID] && ![c horosRecordSeriesShown:nil]);
 puts("PASS: a series shown again in its window keeps its saved zoom and pan; a new window or series is fitted");
 puts("PASS: complete-series envelope, interior extrema, background analysis, responsive main loop and cancelled late delivery");
 printf("PASS: %d rotated/shutter/anisotropic/Retina fits; deferred layout, cancellation, replacement and workspace policy\n",cases);
 puts("PASS: content bounds, detached anatomy, curved/padded/rotated table rejection, auto-zoom/centering, polarity, RGB and conservative fallback");
}}
'''.replace('GEOMETRY',geometry)
with tempfile.TemporaryDirectory(prefix='horos-opening-fit-') as temp:
    folder=Path(temp)
    (folder/'Harness.h').write_text(header)
    (folder/'check.m').write_text(code + harness_defaults.OBJC)
    (folder/'Fit.swift').write_text(extension)
    swift_sources = [str(folder/'Fit.swift')] + [str(root/'Horos/Sources'/name) for name in (
        'DeferredCalls.swift', 'ObservedThread.swift', 'OpeningContentBounds.swift') if (root/'Horos/Sources'/name).exists()]
    if geometry_swift is not None:
        (folder/'Geometry.swift').write_text(geometry_swift)
        swift_sources.append(str(folder/'Geometry.swift'))
    include=['-I',str(folder),'-I',str(root/'Horos/Sources')]
    subprocess.run(['xcrun','clang','-c',*include,'-Wno-deprecated-declarations',str(folder/'check.m'),'-o',str(folder/'check.o')],check=True)
    subprocess.run(['xcrun','clang','-c','-fobjc-arc',*include,str(root/'Horos/Sources/HorosObjCException.m'),'-o',str(folder/'HorosObjCException.o')],check=True)
    modules = isix_modules.module_flags('IsiXImaging', folder/'modules')
    modules += [flag for flag in isix_modules.module_flags('IsiXPreferences', folder/'modules') if flag not in modules]
    subprocess.run(['xcrun','swiftc','-parse-as-library',*include,*modules,'-import-objc-header',str(folder/'Harness.h'),*swift_sources,
                    str(folder/'check.o'),str(folder/'HorosObjCException.o'),'-framework','Cocoa','-o',str(folder/'check')],check=True)
    subprocess.run([str(folder/'check')],check=True)
