#!/usr/bin/env python3
"""Test production nearest-plane selection with equal-position image types.

The plane selection's façades are Swift (DCMView+WindowLevel+Coordinates.swift)
and its rules SliceSynchronizer (IsiXImaging, ViewerNavigation): the methods are
compiled as written into a Swift stand-in for DCMView, with the module's
sources. A git revision as argument (the baseline without the type preference)
reads the sources of that revision: the Objective-C of DCMView.m when the Swift
file does not exist there, the Swift otherwise.
"""
from pathlib import Path
import subprocess,tempfile,sys,re
import harness_defaults  # the harness's preferences stay in its own process
root=Path(__file__).resolve().parents[1]
SWIFT='Horos/Sources/DCMView+WindowLevel+Coordinates.swift'
revision=sys.argv[1] if len(sys.argv)>1 else None
def show(path): return subprocess.check_output(['git','-C',str(root),'show',revision+':'+path]).decode('latin1' if path.endswith('.m') else 'utf-8')
swift=revision is None or subprocess.run(['git','-C',str(root),'cat-file','-e',revision+':'+SWIFT],capture_output=True).returncode==0

objc_code=r'''
#import <Foundation/Foundation.h>
#include <math.h>
#define N2LogExceptionWithStackTrace(e) ((void)0)
@interface DCMPix:NSObject
@property(copy) NSString *imageType;
@property float z,sliceThickness;
-(void)orientation:(float*)v;-(void)origin:(float*)v;
@end
@implementation DCMPix
-(void)orientation:(float*)v{for(int i=0;i<9;i++)v[i]=0;v[0]=v[4]=v[8]=1;}
-(void)origin:(float*)v{v[0]=v[1]=0;v[2]=self.z;}
@end
@interface DCMView:NSObject { @public NSArray *dcmPixList,*cleanedOutDcmPixArray;int volumicData; }
@property(retain) DCMPix *curDCM;
+(float)angleBetweenVector:(float*)a andVector:(float*)b;
+(float)pbase_Plane:(float*)p :(float*)o :(float*)v :(float*)l;
-(int)findPlaneForPoint:(float*)p preferParallelTo:(float*)o localPoint:(float*)l distanceWithPlane:(float*)d preferImageType:(NSString*)t;
@end
@implementation DCMView
+(float)angleBetweenVector:(float*)a andVector:(float*)b{return 0;}
+(float)pbase_Plane:(float*)p :(float*)o :(float*)v :(float*)l{l[0]=p[0];l[1]=p[1];l[2]=o[2];return fabsf(p[2]-o[2]);}
METHODS
@end
static DCMPix *pix(NSString*t,float z){DCMPix*p=[DCMPix new];p.imageType=t;p.z=z;p.sliceThickness=1;return p;}
#define check(...) do{if(!(__VA_ARGS__)){NSLog(@"FAIL: %s",#__VA_ARGS__);return 1;}}while(0)
int main(){@autoreleasepool{
 [[NSUserDefaults standardUserDefaults] setFloat:1 forKey:@"PARALLELPLANETOLERANCE"];
 DCMView*v=[DCMView new];v->volumicData=1;
 // Interleave types to exercise original array mapping and deterministic fallback.
 v->dcmPixList=@[pix(@"F",0),pix(@"W",0),pix(@"IP",0),pix(@"IP",1),pix(@"F",1),pix(@"W",1)];v.curDCM=v->dcmPixList[0];
 float p[3]={0,0,0},o[9]={1,0,0,0,1,0,0,0,1},distance;
 check([[DCMView cleanedOutDcmPixArray:v->dcmPixList] isEqual:v->dcmPixList]);
 for(NSString*t in @[@"F",@"W",@"IP"]){
  int i=[v findPlaneForPoint:p preferParallelTo:o localPoint:NULL distanceWithPlane:&distance preferImageType:t];
  check([[(DCMPix*)v->dcmPixList[i] imageType] isEqual:t] && distance==0);
 }
 check([v findPlaneForPoint:p preferParallelTo:o localPoint:NULL distanceWithPlane:NULL preferImageType:@"missing"]==0);
 check([v findPlaneForPoint:p preferParallelTo:o localPoint:NULL distanceWithPlane:NULL]==0);
 p[2]=1;check([v findPlaneForPoint:p preferParallelTo:o localPoint:NULL distanceWithPlane:NULL preferImageType:@"W"]==5);
 // Matching type on a farther plane must not override geometry.
 v->dcmPixList=@[pix(@"F",0),pix(@"W",1)];v->cleanedOutDcmPixArray=nil;p[2]=0;
 check([v findPlaneForPoint:p preferParallelTo:o localPoint:NULL distanceWithPlane:NULL preferImageType:@"W"]==0);
 p[2]=100;check([v findPlaneForPoint:p preferParallelTo:o localPoint:NULL distanceWithPlane:NULL preferImageType:@"W"]==-1);
 NSLog(@"PASS: equal-plane type preference, original indices, stable fallback and geometric priority");
}}
'''

# The same stand-ins and checks in Swift. The helpers the methods call
# (objcObject, objcProperty, objcArray and the imageType getter) are the
# production ones; the exception log is a no-op, as N2LogExceptionWithStackTrace
# was in the Objective-C harness.
swift_code=r'''
import Foundation
enum HorosObjCException { static func perform(_ block: () -> Void) throws { block() } }
func logException(_ error: Error, _ function: StaticString) {}
HELPERS
class DCMPix: NSObject {
 @objc var imageType: String?
 var z: Float = 0, sliceThickness: Double = 0
 func orientation(_ v: UnsafeMutablePointer<Float>!) { for i in 0..<9 { v[i] = 0 }; v[0] = 1; v[4] = 1; v[8] = 1 }
 func origin(_ v: UnsafeMutablePointer<Float>!) { v[0] = 0; v[1] = 0; v[2] = self.z }
}
IMAGE_TYPE_GETTER
SYNC_PLANES
// What DCMView+WindowLevel.swift gives the plane search: the images' planes
// and the tolerance of the preferences.
func horosPlaneNormal(_ pix: DCMPix?) -> SIMD3<Float> { var o = [Float](repeating: 0, count: 9); o.withUnsafeMutableBufferPointer { pix?.orientation($0.baseAddress) }; return SIMD3(o[6], o[7], o[8]) }
func horosPlaneOrigin(_ pix: DCMPix) -> SIMD3<Float> { var o = [Float](repeating: 0, count: 3); o.withUnsafeMutableBufferPointer { pix.origin($0.baseAddress) }; return SIMD3(o[0], o[1], o[2]) }
extension DCMView { var sliceSynchronizer: SliceSynchronizer { SliceSynchronizer(parallelPlaneTolerance: UserDefaults.standard.float(forKey: "PARALLELPLANETOLERANCE"), syncPlaneTolerance: 0.1) } }
class DCMView: NSObject {
 var horos_dcmPixList: NSMutableArray! = nil
 var horos_cleanedOutDcmPixArray: NSArray! = nil { didSet { horos_syncPlanes = nil } }
 var horos_syncPlanes: SyncPlanes?
 var horos_volumicData: Int32 = 0
 var curDCM: DCMPix? = nil
 @objc(angleBetweenVector:andVector:) class func angleBetweenVector(_ a: UnsafeMutablePointer<Float>!, andVector b: UnsafeMutablePointer<Float>!) -> Float { return 0 }
 @objc(pbase_Plane::::) class func pbase_Plane(_ p: UnsafeMutablePointer<Float>!, _ o: UnsafeMutablePointer<Float>!, _ v: UnsafeMutablePointer<Float>!, _ l: UnsafeMutablePointer<Float>!) -> Float { l[0] = p[0]; l[1] = p[1]; l[2] = o[2]; return fabsf(p[2] - o[2]) }
METHODS
}
func pix(_ t: String, _ z: Float) -> DCMPix { let p = DCMPix(); p.imageType = t; p.z = z; p.sliceThickness = 1; return p }
func check(_ condition: Bool, _ text: String) { if !condition { NSLog("FAIL: %@", text); exit(1) } }
autoreleasepool {
 UserDefaults.standard.set(Float(1), forKey: "PARALLELPLANETOLERANCE")
 let v = DCMView(); v.horos_volumicData = 1
 // Interleave types to exercise original array mapping and deterministic fallback.
 v.horos_dcmPixList = NSMutableArray(array: [pix("F", 0), pix("W", 0), pix("IP", 0), pix("IP", 1), pix("F", 1), pix("W", 1)]); v.curDCM = (v.horos_dcmPixList[0] as! DCMPix)
 var p: [Float] = [0, 0, 0], o: [Float] = [1, 0, 0, 0, 1, 0, 0, 0, 1], distance: Float = 0
 check(DCMView.cleanedOutDcmPixArray(v.horos_dcmPixList).isEqual(v.horos_dcmPixList), "[[DCMView cleanedOutDcmPixArray:v->dcmPixList] isEqual:v->dcmPixList]")
 for t in ["F", "W", "IP"] {
  let i = v.findPlane(forPoint: &p, preferParallelTo: &o, localPoint: nil, distanceWithPlane: &distance, preferImageType: t as NSString)
  check((v.horos_dcmPixList[Int(i)] as! DCMPix).imageType == t && distance == 0, "[[(DCMPix*)v->dcmPixList[i] imageType] isEqual:t] && distance==0")
 }
 check(v.findPlane(forPoint: &p, preferParallelTo: &o, localPoint: nil, distanceWithPlane: nil, preferImageType: "missing") == 0, "[v findPlaneForPoint:p preferParallelTo:o localPoint:NULL distanceWithPlane:NULL preferImageType:@\"missing\"]==0")
 check(v.findPlane(forPoint: &p, preferParallelTo: &o, localPoint: nil, distanceWithPlane: nil) == 0, "[v findPlaneForPoint:p preferParallelTo:o localPoint:NULL distanceWithPlane:NULL]==0")
 p[2] = 1; check(v.findPlane(forPoint: &p, preferParallelTo: &o, localPoint: nil, distanceWithPlane: nil, preferImageType: "W") == 5, "[v findPlaneForPoint:p preferParallelTo:o localPoint:NULL distanceWithPlane:NULL preferImageType:@\"W\"]==5")
 // Matching type on a farther plane must not override geometry.
 v.horos_dcmPixList = NSMutableArray(array: [pix("F", 0), pix("W", 1)]); v.horos_cleanedOutDcmPixArray = nil; p[2] = 0
 check(v.findPlane(forPoint: &p, preferParallelTo: &o, localPoint: nil, distanceWithPlane: nil, preferImageType: "W") == 0, "[v findPlaneForPoint:p preferParallelTo:o localPoint:NULL distanceWithPlane:NULL preferImageType:@\"W\"]==0")
 p[2] = 100; check(v.findPlane(forPoint: &p, preferParallelTo: &o, localPoint: nil, distanceWithPlane: nil, preferImageType: "W") == -1, "[v findPlaneForPoint:p preferParallelTo:o localPoint:NULL distanceWithPlane:NULL preferImageType:@\"W\"]==-1")
 NSLog("PASS: equal-plane type preference, original indices, stable fallback and geometric priority")
 // Phases stacked in one series repeat every position: each viewer stays in
 // the phase it shows, whatever the order of the stack.
 for reversed in [false, true] {
  var stack: [DCMPix] = []
  for phase in 0..<3 { for z in 0..<3 { stack.append(pix("T", Float(z) + Float(phase) * 0.001)) } }
  if reversed { stack.reverse() }
  v.horos_dcmPixList = NSMutableArray(array: stack); v.horos_cleanedOutDcmPixArray = nil
  for current in 0..<stack.count {
   v.curDCM = stack[current]
   p[2] = 2
   let i = Int(v.findPlane(forPoint: &p, preferParallelTo: &o, localPoint: nil, distanceWithPlane: nil, preferImageType: "T"))
   check(i / 3 == current / 3 && stack[i].z.rounded() == 2, "phase kept: current \(current), reversed \(reversed), got \(i)")
  }
 }
 // A nearer plane still wins over the current phase, and the type over both.
 let phases = [pix("T", 0), pix("T", 1), pix("T", 0.5), pix("T", 1.5)]
 v.horos_dcmPixList = NSMutableArray(array: phases); v.horos_cleanedOutDcmPixArray = nil; v.curDCM = phases[3]
 p[2] = 1; check(v.findPlane(forPoint: &p, preferParallelTo: &o, localPoint: nil, distanceWithPlane: nil, preferImageType: "T") == 1, "nearer plane in another phase")
 let types = [pix("F", 0), pix("F", 1), pix("W", 0), pix("W", 1)]
 v.horos_dcmPixList = NSMutableArray(array: types); v.horos_cleanedOutDcmPixArray = nil; v.curDCM = types[0]
 check(v.findPlane(forPoint: &p, preferParallelTo: &o, localPoint: nil, distanceWithPlane: nil, preferImageType: "W") == 3, "type before nearness to the current image")
 check(v.findPlane(forPoint: &p, preferParallelTo: &o, localPoint: nil, distanceWithPlane: nil, preferImageType: "") == 1, "no type: the receiver's own sub-stack")
 // The planes are kept between messages, and read again when the stack moves in place.
 let moved = [pix("T", 0), pix("T", 1), pix("T", 2)]
 v.horos_dcmPixList = NSMutableArray(array: moved); v.horos_cleanedOutDcmPixArray = nil; v.curDCM = moved[0]
 p[2] = 2; check(v.findPlane(forPoint: &p, preferParallelTo: &o, localPoint: nil, distanceWithPlane: nil, preferImageType: "T") == 2, "before the stack moved")
 check(v.horos_syncPlanes?.planes.count == 3, "the planes are kept for the next message")
 moved[2].z = 9
 p[2] = 9; check(v.findPlane(forPoint: &p, preferParallelTo: &o, localPoint: nil, distanceWithPlane: nil, preferImageType: "T") == 2, "a plane kept from before the stack moved")
 v.horos_cleanedOutDcmPixArray = nil; check(v.horos_syncPlanes == nil, "the planes go with the cleaned array")
 // The manual and partly loaded path applies the same rule.
 let locations: [Float] = [0, 1, 2, 0, 1, 2, 0, 1, 2]
 for current in 0..<9 {
  let expected = EXPECTED(current: current, count: 9, target: 2) { locations[$0] }
  check(Int(expected.rounded()) == current / 3 * 3 + 2, "fallback expected index from \(current): \(expected)")
 }
 check(WINS(distance: 0, selectedDistance: 0.005, matchingType: false, selectedMatchingType: false, index: 5, selectedIndex: 2, expectedIndex: 5), "fallback tie goes to the current phase")
 check(!WINS(distance: 0.5, selectedDistance: 0, matchingType: true, selectedMatchingType: false, index: 5, selectedIndex: 2, expectedIndex: 5), "fallback keeps the nearer plane")
 check(!WINS(distance: 0, selectedDistance: 0, matchingType: false, selectedMatchingType: false, index: 5, selectedIndex: 2, expectedIndex: .nan), "unknown place keeps the first")
 NSLog("PASS: stacked phases keep each viewer in its own phase; geometry and type still come first")
}
'''

if swift:
    s=show(SWIFT) if revision else (root/SWIFT).read_text(encoding='utf-8')
    a=s.index('    @objc(cleanedOutDcmPixArray:)\n');b=s.index('    @objc(drawOrientation:)\n',a)
    h=s.index('@inline(__always)\nprivate func objcObject<T: AnyObject>')
    # The helpers end before the dictionary reader of the former annotations,
    # or, since the annotations left the file, before the exception logger,
    # or, since the plane search left it, before the image type getter.
    end=next(m for m in ('/// `[[dictionary objectForKey:', '/// N2LogExceptionWithStackTrace', 'private let kImageTypeGetter') if m in s[h:])
    helpers=s[h:s.index(end,h)]
    getter=re.search(r'private let kImageTypeGetter = .*',s).group(0)
    # The planes a view keeps for the search are a type of their own, after the
    # getter; a revision from before has them among the methods.
    kept=s.find('/// What a synchronization message searches',h)
    planes=s[kept:s.index('\n}\n',kept)+3] if 0<=kept<a else ''
    code=swift_code.replace('METHODS',s[a:b]).replace('HELPERS',helpers).replace('IMAGE_TYPE_GETTER',getter).replace('SYNC_PLANES',planes)
    # The sub-stack rules are SliceSynchronizer's; a revision from before has them on DCMView.
    rules='SliceSynchronizer.' if 'SliceSynchronizer.' in s[a:b] else 'DCMView.sync'
    code=code.replace('EXPECTED(', 'SliceSynchronizer.expectedIndex(' if rules=='SliceSynchronizer.' else 'DCMView.syncExpectedIndex(')
    code=code.replace('WINS(', 'SliceSynchronizer.candidateWins(' if rules=='SliceSynchronizer.' else 'DCMView.syncCandidateWins(')
    if revision:
        # Baseline has only the original spatial selector, which has no type input.
        code=re.sub(r', preferImageType: (?:t as NSString|"[^"]*")', '', code)
        code=code.replace('check(DCMView.cleanedOutDcmPixArray(v.horos_dcmPixList).isEqual(v.horos_dcmPixList), "[[DCMView cleanedOutDcmPixArray:v->dcmPixList] isEqual:v->dcmPixList]")', '_ = 0')
else:
    s=show('Horos/Sources/DCMView.m')
    a=s.index('+ (NSArray*)cleanedOutDcmPixArray:');b=s.index('\n- (void) drawOrientation:',a)
    code=objc_code.replace('METHODS',s[a:b])
    # Baseline has only the original spatial selector, which has no type input.
    code=re.sub(r' preferImageType:(?:t|@"[^"]*")', '', code)
    code=code.replace('check([[DCMView cleanedOutDcmPixArray:v->dcmPixList] isEqual:v->dcmPixList]);', '(void)0;')
if revision is None:
    # The manual and partly loaded sync applies the same rule, from the
    # receiver's current image.
    window_level=(root/'Horos/Sources/DCMView+WindowLevel.swift').read_text(encoding='utf-8')
    assert 'SliceSynchronizer.nearestLocation(count: fileCount, current: Int(self.horos_curImage), target: message.location,' in window_level, 'the fallback sync ignores the current sub-stack'
    # Two series locked by hand: told where the other stands, not that it was
    # scrolled, a view stays; and a series that changes opens level with the other.
    stays = window_level[window_level.index('if diff == 0, fusedPair == nil, let correction, let otherView'):][:900]
    assert 'SliceSynchronizer.showsNearest(to: here - correction, shown: message.location' in stays and 'index = prevImage' in stays, \
        'opening a series moves the exam locked with it'
    load = (root / 'Horos/Sources/ViewerSeriesLoad.swift').read_text(encoding='utf-8')
    assert load.index('settingsPropagator.followSeriesLockPlane()') < load.index('if !placed { goLevelWithLockedViewer() }') \
        < load.index('horos_imageView?.becomeMainWindow()'), 'the others are told of the first slice before the series goes level with them'
    # So does one that opens in a new viewer, before the viewers hear each other again.
    loader = (root / 'Horos/Sources/ViewerSeriesLoader.swift').read_text(encoding='utf-8')
    opens = loader[loader.index('DCMView.setDontListenToSyncMessage(true)'):loader.index('DCMView.setDontListenToSyncMessage(false)')]
    for made in ('createdViewer = allocateViewer(', 'movieController = allocateViewer('):
        assert 'horosSeriesLoad.goLevelWithLockedViewer()' in opens[opens.index(made):][:500], 'a new viewer moves the exam locked with it'
    assert opens.index('createdViewer?.flipDataSeries(') < opens.index('createdViewer?.horosSeriesLoad.goLevelWithLockedViewer()'), \
        'the slice of a new viewer is turned over after it goes level'
    synchronizer=(root/'Modules/IsiXImaging/Sources/ViewerNavigation/SliceSynchronizer.swift').read_text(encoding='utf-8')
    location=synchronizer[synchronizer.index('public static func nearestLocation('):]
    assert 'let expected = expectedIndex(current: current, count: count, target: target, position: corrected)' in location
    assert 'index: i, selectedIndex: found.index,' in location and 'expectedIndex: expected)' in location
with tempfile.TemporaryDirectory(prefix='horos-sync-type-') as d:
 p=Path(d)
 if swift:
  # The image types kept and the plane arithmetic are IsiXImaging's ViewTransform
  # (ViewGeometry), compiled with the methods.
  (p/'main.swift').write_text(harness_defaults.SWIFT + code)
  geometry=sorted(str(f) for f in (root/'Modules/IsiXImaging/Sources/ViewGeometry').glob('*.swift'))
  geometry+=[str(root/'Modules/IsiXImaging/Sources'/f) for f in ('ViewerNavigation/SliceSynchronizer.swift','Geometry/ImagePlaneCoordinates.swift')]
  subprocess.run(['xcrun','swiftc','-Onone','-sanitize=undefined',str(p/'main.swift'),*geometry,'-o',str(p/'test')],check=True)
 else:
  (p/'test.m').write_text(code + harness_defaults.OBJC)
  subprocess.run(['xcrun','clang','-fno-objc-arc','-fsanitize=undefined','-framework','Foundation',str(p/'test.m'),'-o',str(p/'test')],check=True)
 subprocess.run([str(p/'test')],check=True)
