#!/usr/bin/env python3
"""Patient directions and marker positions of the production scroll preview."""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
import reslice_pixel_harness
from pathlib import Path
import subprocess
import argparse
import contextlib
import sys
import tempfile
import xml.etree.ElementTree as ET

sys.path.insert(0, str(Path(__file__).resolve().parent))
from sources import is_swift  # noqa: E402
import isix_modules  # noqa: E402  - the policy reads the catalog's key

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--revision')
parser.add_argument('--benchmark', action='store_true')
parser.add_argument('--optimization', choices=('debug','release'), default='release')
parser.add_argument('--keep', type=Path)
args = parser.parse_args()
sanitize_swift = [] if args.benchmark else ['-sanitize=address']
sanitize_clang = [] if args.benchmark else ['-fsanitize=address,undefined']
optimization = '-O' if args.optimization == 'release' else '-Onone'
def read_source(path):
    if args.revision:
        return subprocess.check_output(['git','-C',str(root),'show',f'{args.revision}:{path}'])
    return (root/path).read_bytes()
code = r'''
#include "ScrollPositionPreviewGeometry.h"
#include <assert.h>
#include <stdio.h>
static void point(HorosPreviewOrientation o, double x, double y, double u, double v) {
 double actualU, actualV; HorosPreviewMapPoint(o,x,y,&actualU,&actualV);
 assert(fabs(actualU-u)<1e-9 && fabs(actualV-v)<1e-9);
}
int main(void) {
 float axial[9]={1,0,0,0,1,0,0,0,1};
 float coronal[9]={1,0,0,0,0,-1,0,1,0};
 float sagittal[9]={0,1,0,0,0,-1,-1,0,0};
 float acquiredRotated[9]={0,0,1,1,0,0,0,1,0};
 assert(HorosPreviewResliceAxis(axial)==0);
 assert(HorosPreviewResliceAxis(coronal)==0);
 assert(HorosPreviewResliceAxis(sagittal)==0);
 assert(HorosPreviewResliceAxis(acquiredRotated)==1);
 // A coronal preview has S at the top, I at the bottom, R on the left.
 HorosPreviewOrientation o=HorosPreviewDisplayOrientation(coronal);
 point(o,.25,.75,.25,.75);
 // A coronal source's reformat has an A-directed column: flip vertically.
 float fromCoronal[9]={1,0,0,0,-1,0,0,0,-1};
 o=HorosPreviewDisplayOrientation(fromCoronal);
 point(o,.25,.75,.25,.25);
 // A sagittal source produces Y across and X down: transpose. Its slice
 // marker must therefore become a vertical line in the axial thumbnail.
 float fromSagittal[9]={0,1,0,1,0,0,0,0,-1};
 o=HorosPreviewDisplayOrientation(fromSagittal);
 point(o,0,.3,.3,0); point(o,1,.3,.3,1); point(o,.2,.3,.3,.2);
 // All permutations and sign combinations preserve the patient coordinates
 // and the four corners, including upside-down and reversed acquisition.
 for(int transpose=0;transpose<2;transpose++) for(int fx=0;fx<2;fx++) for(int fy=0;fy<2;fy++) {
  float plane[9]={0};
  int row=transpose?3:0, col=transpose?0:3;
  plane[row]=fx?-1:1; plane[col+1]=fy?-1:1; plane[8]=1;
  o=HorosPreviewDisplayOrientation(plane);
  for(int i=0;i<11;i++) for(int j=0;j<11;j++) {
   double x=i/10.,y=j/10.;
   double expectedX=(transpose?y:x)*(fx?-1:1)+(fx?1:0);
   double expectedY=(transpose?x:y)*(fy?-1:1)+(fy?1:0);
   point(o,x,y,expectedX,expectedY);
  }
 }
 puts("PASS: three planes, rotated acquisition, marker direction and 968 orientation mappings");
}
'''
with tempfile.TemporaryDirectory(prefix='horos-scroll-preview-') as folder:
    folder = Path(folder)
    (folder/'test.c').write_text(code)
    subprocess.run(['xcrun','clang','-Wall','-Wextra','-Werror','-fsanitize=address,undefined',
                    '-I',str(root/'Horos/Sources'),str(folder/'test.c'),'-o',str(folder/'test')],check=True)
    subprocess.run([str(folder/'test')],check=True)

# Execute the real OrthogonalReslice implementation against an owned ramp.
# Only DCMPix's storage/metadata shell is substituted; reslicing, threading,
# boundaries and the cache layout are production code. OrthogonalReslice is
# Swift: it is compiled with ResliceCacheLayout against this
# DCMPix interface, which declares the members it reaches as DCMPix.h does.
assert is_swift('OrthogonalReslice'), 'OrthogonalReslice is expected in Swift'
interface = reslice_pixel_harness.HEADER
pixel = r'''
#import "DCMPix.h"
#import "Horos-Swift.h"
#include <assert.h>
''' + reslice_pixel_harness.IMPLEMENTATION + r'''
-(float*)fImage{return _pixels;}
@end
'''
driver = r'''
static void verifyPatientCoordinates(void) {
    enum { width = 7, height = 5, depth = 4, column = 4, line = 3 };
    int checked[3] = {0}, wrong[3] = {0};
    double maxError[3] = {0};
    for (int oblique = 0; oblique < 2; oblique++) for (int descending = 0; descending < 2; descending++) {
        float c = oblique ? 0.8f : 1, s = oblique ? 0.6f : 0;
        float axes[] = {1,0,0, 0,c,s, 0,-s,c};
        NSMutableArray *slices = [NSMutableArray array];
        for (int k = 0; k < depth; k++) {
            int z = descending ? depth-1-k : k;
            DCMPix *p = [[[DCMPix alloc] initWithData:NULL :32 :width :height :0.5 :1.25
                                               :20 :(-4-5*z*s) :(10+5*z*c) :NO] autorelease];
            [p setOrientation:axes];
            p.sliceInterval = descending ? -5 : 5;
            p.anatomicalOrientation = TestAnatomyHead;
            [p computeSliceLocation];
            for (int y = 0; y < height; y++) for (int x = 0; x < width; x++)
                p.fImage[y*width+x] = 100*z+10*y+x;
            [slices addObject:p];
        }
        OrthogonalReslice *r = [[[OrthogonalReslice alloc] initWithOriginalDCMPixList:slices] autorelease];
        for (int phase = 0; phase < 3; phase++) {
            if (phase) [r flipVolume];
            [r reslice:column :line];
            for (int axis = 0; axis < 2; axis++) {
                DCMPix *plane = (axis ? r.yReslicedDCMPixList : r.xReslicedDCMPixList).firstObject;
                assert(plane.pwidth == (axis ? height : width) && plane.pheight == depth);
                assert(plane.anatomicalOrientation == TestAnatomyHead);
                float o[9];
                [plane orientation:o];
                double origin[] = {plane.originX, plane.originY, plane.originZ};
                for (int row = 0; row < depth; row++) for (int u = 0; u < plane.pwidth; u++) {
                    int x = axis ? column : u, y = axis ? u : line, z = phase == 1 ? row : depth-1-row;
                    assert(plane.fImage[row*plane.pwidth+u] == 100*z+10*y+x);
                    double expected[] = {20+0.5*x, -4+1.25*y*c-5*z*s, 10+1.25*y*s+5*z*c};
                    double distance = 0;
                    for (int j = 0; j < 3; j++) {
                        double actual = origin[j] + u*plane.pixelSpacingX*o[j] + row*plane.pixelSpacingY*o[j+3];
                        distance = hypot(distance, actual-expected[j]);
                    }
                    if (!(distance < 1e-4)) wrong[phase]++;
                    maxError[phase] = fmax(maxError[phase], distance);
                    checked[phase]++;
                }
            }
        }
        ((DCMPix *)slices.lastObject).anatomicalOrientation = TestAnatomyUnknown;
        [r reslice:column :line];
        assert(((DCMPix *)r.xReslicedDCMPixList.firstObject).anatomicalOrientation == TestAnatomyUnknown);
        assert(((DCMPix *)r.yReslicedDCMPixList.firstObject).anatomicalOrientation == TestAnatomyUnknown);
    }
    for (int phase = 0; phase < 3; phase++) {
        assert(checked[phase] == 192);
        printf("%s: %s, %d/%d incorrect patient coordinates, max %.6g mm, all samples match\n",
               wrong[phase] ? "FAIL" : "PASS", (const char*[]){"initial","flipped","restored"}[phase],
               wrong[phase], checked[phase], maxError[phase]);
    }
    if (wrong[0] || wrong[1] || wrong[2]) exit(1);
}
int main(void){@autoreleasepool{
 NSUserDefaults *defaults=[[[NSUserDefaults alloc]initWithSuiteName:@"org.horosproject.scroll-preview-test"]autorelease];
 [defaults setVolatileDomain:@{} forName:NSArgumentDomain];
 assert(HorosScrollPreviewIsEnabled(defaults));
 for(id off in @[@NO, @"NO", @"0"]) {
  [defaults setVolatileDomain:@{@"ShowScrollPositionPreview":off} forName:NSArgumentDomain];
  assert(!HorosScrollPreviewIsEnabled(defaults));
 }
 for(id on in @[@YES, @"YES", @"1"]) {
  [defaults setVolatileDomain:@{@"ShowScrollPositionPreview":on} forName:NSArgumentDomain];
  assert(HorosScrollPreviewIsEnabled(defaults));
 }
 for(int reversed=0;reversed<2;reversed++) {
  NSMutableArray *slices=[NSMutableArray array];
  for(int z=0;z<3;z++) {
   DCMPix *p=[[[DCMPix alloc]initWithData:NULL :32 :7 :5 :1 :1 :0 :0 :(reversed?-z:z) :NO]autorelease];
   p.sliceInterval=reversed?-1:1;[p computeSliceLocation];
   for(int y=0;y<5;y++)for(int x=0;x<7;x++)p.fImage[y*7+x]=x+10*y+100*z;
   [slices addObject:p];
  }
  OrthogonalReslice *r=[[[OrthogonalReslice alloc]initWithOriginalDCMPixList:slices]autorelease];
  r.useYcache=NO;
  for(int axis=0;axis<2;axis++)for(int requested=-1;requested<=(axis?7:5);requested++) {
   int position=MAX(0,MIN(requested,(axis?7:5)-1));
   [r axeReslice:axis :requested];
   NSArray *planes=axis?r.yReslicedDCMPixList:r.xReslicedDCMPixList;assert(planes.count==1);
   DCMPix *p=planes[0];assert(p.pheight==3 && p.pwidth==(axis?5:7));
   for(int y=0;y<3;y++)for(int x=0;x<p.pwidth;x++) {
    int z=reversed?y:2-y;
    float expected=axis?position+10*x+100*z:x+10*position+100*z;
    assert(p.fImage[y*p.pwidth+x]==expected);
   }
  }
 }
 puts("PASS: production orthogonal reslicer, all rows/columns, both stack orders and endpoint clamps");
 verifyPatientCoordinates();
}}
'''

if args.benchmark:
    driver = r"""
#include <time.h>
int main(void) { @autoreleasepool {
 NSMutableDictionary *report=[NSMutableDictionary dictionary];
 for(int scenario=0;scenario<2;scenario++) {
  int w=scenario?256:7,h=scenario?256:5,d=scenario?64:3;
  NSMutableArray *slices=[NSMutableArray array];
  for(int z=0;z<d;z++) {
   DCMPix *p=[[[DCMPix alloc]initWithData:NULL :32 :w :h :1 :1 :0 :0 :z :NO]autorelease];
   p.sliceInterval=1; [p computeSliceLocation];
   for(int y=0;y<h;y++)for(int x=0;x<w;x++)p.fImage[y*w+x]=x+10*y+100*z;
   [slices addObject:p];
  }
  OrthogonalReslice *r=[[[OrthogonalReslice alloc]initWithOriginalDCMPixList:slices]autorelease]; r.useYcache=NO;
  NSMutableArray *wall=[NSMutableArray array],*cpu=[NSMutableArray array];
  for(int sample=0;sample<23;sample++) {
   double start=CFAbsoluteTimeGetCurrent(); clock_t c=clock();
   for(int j=0;j<10;j++) { [r axeReslice:j%2 :(j+sample)%MIN(w,h)]; }
   double ms=(CFAbsoluteTimeGetCurrent()-start)*1000/10, cm=(double)(clock()-c)/CLOCKS_PER_SEC*1000/10;
   if(sample>=3){[wall addObject:@(ms)];[cpu addObject:@(cm)];}
  }
  report[scenario?@"large":@"small"]=@{@"wall_ms":wall,@"cpu_ms":cpu};
 }
 NSData *json=[NSJSONSerialization dataWithJSONObject:report options:0 error:NULL];
 puts([[[NSString alloc]initWithData:json encoding:NSUTF8StringEncoding]autorelease].UTF8String);
} }
"""

# The DCMView category is a Swift extension; the production policy is
# IsiXPreferences' ScrollSettings.showsPositionPreview, which the extension
# asks, compiled with the reslicer under a C name the Objective-C driver calls.
assert is_swift('ScrollPositionPreview'), 'ScrollPositionPreview is expected in Swift'
preview = (root/'Horos/Sources/ScrollPositionPreview.swift').read_text()
assert '!ScrollSettings.showsPositionPreview(preferences: PreferencesSource.process.preferences) { return }' in preview, \
    'the preview no longer asks ScrollSettings whether it is on'
# The Viewer preferences show the switch, and it starts on.
for language in ('Base','ja-JP'):
    tree = ET.parse(root/f'Preference Panes/OSIViewerPreferencePane/{language}.lproj/OSIViewerPreferencePanePref.xib')
    assert len(tree.findall('.//binding[@keyPath="values.ShowScrollPositionPreview"]')) == 1, language
sys.path.insert(0, str(Path(__file__).resolve().parent))
import default_preferences  # noqa: E402
assert default_preferences.registered().get('ShowScrollPositionPreview') == '1'
# The policy reads a preference store; the C driver hands it UserDefaults.
policy_swift = ('import Foundation\nimport IsiXPreferences\n'
                + '@_cdecl("HorosScrollPreviewIsEnabled")\n'
                + 'public func horosScrollPreviewIsEnabledForC(_ defaults: UserDefaults) -> Bool {\n'
                + '    ScrollSettings.showsPositionPreview(preferences: defaults)\n}\n')
policy = 'BOOL HorosScrollPreviewIsEnabled(NSUserDefaults *defaults);\n'
if args.keep: args.keep.mkdir(parents=True, exist_ok=True)
with (contextlib.nullcontext(str(args.keep)) if args.keep else tempfile.TemporaryDirectory(prefix='horos-preview-reslice-')) as folder:
    folder = Path(folder)
    (folder/'DCMPix.h').write_text(interface)
    (folder/'bridge.h').write_text('#define HOROS_BRIDGING_HEADER 1\n#import "DCMPix.h"\n#import "HorosObjCException.h"\n')
    (folder/'test.m').write_text(pixel + policy + driver)
    (folder/'policy.swift').write_text(policy_swift)
    (folder/'OrthogonalReslice.swift').write_bytes(read_source('Horos/Sources/OrthogonalReslice.swift'))
    subprocess.run(['xcrun','swiftc','-parse-as-library','-wmo','-module-name','Horos',optimization,*sanitize_swift,
                    '-import-objc-header',str(folder/'bridge.h'),'-Xcc','-I'+str(folder),
                    '-Xcc','-I'+str(root/'Horos/Sources'),
                    '-emit-objc-header','-emit-objc-header-path',str(folder/'Horos-Swift.h'),
                    '-emit-module-path',str(folder/'Horos.swiftmodule'),
                    '-c',str(folder/'OrthogonalReslice.swift'),str(root/'Horos/Sources/ResliceCacheLayout.swift'),
                    str(folder/'policy.swift'), *isix_modules.module_flags('IsiXPreferences', folder/'isix'),
                    '-o',str(folder/'reslice.o')],check=True)
    subprocess.run(['xcrun','clang','-fno-objc-arc','-Wno-incompatible-pointer-types','-Wno-deprecated-declarations',
                    '-c',str(folder/'test.m'),'-I',str(folder),'-o',str(folder/'test.o'),
                    *sanitize_clang],check=True)
    subprocess.run(['xcrun','clang','-fobjc-arc','-c',str(root/'Horos/Sources/HorosObjCException.m'),
                    '-I',str(root/'Horos/Sources'),'-o',str(folder/'exception.o')],check=True)
    subprocess.run(['xcrun','swiftc',str(folder/'reslice.o'),str(folder/'test.o'),str(folder/'exception.o'),
                    *isix_modules.module_flags('IsiXPreferences', folder/'isix'),
                    '-framework','Cocoa',*sanitize_swift,'-o',str(folder/'test')],check=True)
    for _ in range(2 if args.benchmark else 1):
        subprocess.run([str(folder/'test')],check=True)
