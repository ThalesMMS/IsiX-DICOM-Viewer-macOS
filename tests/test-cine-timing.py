#!/usr/bin/env python3
"""Exercise production cine callbacks with a synthetic monotonic clock and a civil-clock jump.

Cadence steps a fake systemUptime so suite load cannot starve a production
timer. A real run-loop timer still checks that playback
continues across a civil-clock rollback.

While the series loads, a player gives a moment to an image the load has not
reached and then shows it, and gives none to the images that follow until it
finds one loaded: with a load that never ends and no image loaded it waits a
second once and then plays at its rate, as it does with its next images loaded.

Every image the "Browse" player shows sends the other viewers how far it moved,
looping or bouncing off the ends, in a series shown in either order, so that a
viewer that follows by relative index stays as many images away as it was. So
does a jump the user asks for (ViewerSlices, ViewerController+SeriesNavigation),
and an image shown for a layout, a print or a plugin sends no move.

This isolates scheduling from DICOM decoding and GPU rendering.
"""
from pathlib import Path
import math
import re
import subprocess
import tempfile

# Same 3.2 s window as the original wall-clock run. The bound is still one
# missed or extra frame around elapsed*rate — not extra wall-clock slack.
# A loaded machine no longer changes the count, because time is simulated.
# Selecting 20/s and getting ~1/s or ~5/s still fails.
SIMULATED_SECONDS = 3.2


def cadence_ok(count, elapsed, selected):
    expected = elapsed * selected
    return math.floor(expected) - 1 <= count <= math.ceil(expected)


# Hand-checked literals for the 3.2 s window. 63 at 20/s is one missed frame
# (the original bound). 16 or 3 at 20/s is a truly wrong cadence.
assert cadence_ok(3, 3.2, 1) and cadence_ok(16, 3.2, 5) and cadence_ok(64, 3.2, 20)
assert cadence_ok(63, 3.2, 20)
assert not cadence_ok(62, 3.2, 20)
assert not cadence_ok(16, 3.2, 20) and not cadence_ok(3, 3.2, 20)
assert not cadence_ok(3, 3.2, 5)

root = Path(__file__).resolve().parents[1]

# -performAnimation: (the "Browse" player, ViewerController+SeriesNavigation.swift)
# and -performMovieAnimation: (the 4D player, ViewerController+FourDNavigation.swift)
# are Swift façades of the viewer's CinePlayback (CinePlayback.swift). The
# façades, the viewer's `cine` (ViewerController+PlaybackState.swift) and the
# players' ticks with the wait they share are taken as they stand and compiled
# with swiftc over an Objective-C double of the viewer, which reaches its
# instance variables through accessors spelled as in
# ViewerController+SwiftIvars.h; IsiXImaging (SliceNavigation) and
# IsiXPreferences are the app's own.
import sys
sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the tools it runs
from isix_modules import module_flags  # noqa: E402

root = Path(__file__).resolve().parents[1]
browse = (root / 'Horos/Sources/ViewerController+SeriesNavigation.swift').read_text(encoding='utf-8')
player = (root / 'Horos/Sources/ViewerController+FourDNavigation.swift').read_text(encoding='utf-8')
playback = (root / 'Horos/Sources/ViewerController+PlaybackState.swift').read_text(encoding='utf-8')
cine = (root / 'Horos/Sources/CinePlayback.swift').read_text(encoding='utf-8')


def method(text, start):
    found = re.search(re.escape(start) + r'.*?\n    \}\n', text, re.S)
    if not found:
        raise SystemExit('FAIL: no %r' % start)
    return found.group(0)


uptime = 'ProcessInfo.processInfo.systemUptime'
facades = (method(browse, '    @objc(performAnimation:)') + method(player, '    @objc(performMovieAnimation:)')
           + method(playback, '    var cine: CinePlayback {'))
for facade, tick in (('@objc(performAnimation:)', 'cine.advanceSlice()'), ('@objc(performMovieAnimation:)', 'cine.advanceMovie()')):
    if tick not in method(facades, '    ' + facade):
        raise SystemExit(f'{facade} no longer ticks the viewer\'s CinePlayback')
start = cine.index('@MainActor final class CinePlayback {')
shell = cine[start:cine.index('\n    /// The "Browse" player\'s timer', start)]
# The ticks wake their timer through the player's own helper, in the modes the timer fires in.
modes = re.search(r'\n    private static let timerModes: \[RunLoop\.Mode\] = \[[^\n]*\]\n', cine)
if not modes:
    raise SystemExit('FAIL: no timerModes')
for tick in ('    func advanceSlice()', '    func advanceMovie()'):
    if 'defer { wake(' not in method(cine, tick) or 'CineCadence.wake(' in method(cine, tick):
        raise SystemExit(f'{tick.strip()} no longer wakes its timer through the helper that waits for the callback to return')
if 'CineCadence.wake(timer, afterCallbackIn: Self.timerModes' not in method(cine, '    private func wake(_ timer: Timer?'):
    raise SystemExit('the ticks no longer wake their timer after the callback, in every mode it fires in')
callbacks = (modes.group(0) + method(cine, '    private func wake(_ timer: Timer?')
             + method(cine, '    func advanceSlice()') + method(cine, '    func advanceMovie()')
             + method(cine, '    func waitsForLoad(ofImage index: Int') + method(cine, '    private static func imagesPerSecond('))
if callbacks.count(uptime) < 3:
    raise SystemExit(f'expected systemUptime in cine callbacks, found {callbacks.count(uptime)}')
callbacks = callbacks.replace(uptime, 'testUptime()')
if 'systemUptime' in callbacks:
    raise SystemExit('missed a systemUptime substitution')
# The players start from the uptime, as -PlayStop: and -MoviePlayStop: set it
# through the viewer's CinePlayback.
slice_start = method(cine, '    func toggleSlices(')
phase_start = method(cine, '    func toggleMovie()')
for field, body in [('horos_lastTime', slice_start), ('horos_lastTimeFrame', slice_start), ('horos_lastMovieTime', phase_start)]:
    if f'{field} = {uptime}' not in body:
        raise SystemExit(f'the player no longer starts {field} from the uptime')
initializers = 'v->lastTime=testUptime(); v->lastTimeFrame=testUptime(); v->lastMovieTime=testUptime();'

# The image shown for the user (a ROI or a mask he goes to), or for a layout, a print or a plugin.
place = method(browse, '    func show(index: Int')
facades += method(browse, '    @objc(setImageIndex:)')
for source in ('ROIManagerController.swift', 'ViewerMasksPanel.swift'):
    text = (root / 'Horos/Sources' / source).read_text(encoding='utf-8')
    if not re.search(r'ViewerSlices\(viewer: viewer\)\.show\(index: [^\n]*, movingOthers: true[,)]', text) or 'setImageIndex(' in text:
        raise SystemExit(f'{source} goes to an image without taking the synchronized viewers along')

header = r'''
#pragma clang diagnostic ignored "-Wnullability-completeness"
#import <AppKit/AppKit.h>
double testUptime(void);
// An image of the series: whether the load has reached it.
@interface DCMPix : NSObject
@property BOOL loaded;
- (BOOL)isLoaded;
@end
// The viewer's loading state: of each player, whether it is ahead of the load.
@interface LoadingStateProbe : NSObject
@property BOOL browseAheadOfLoad;
@property BOOL movieAheadOfLoad;
@end
@interface ImageProbe : NSObject
@property NSInteger curImage;
@property BOOL flippedData;
@property NSInteger sent, messages;
- (void)setIndex:(NSInteger)index;
- (void)sendSyncMessage:(NSInteger)value;
- (void)displayIfNeeded;
@end
// On the main actor, as the app's viewer is by its AppKit superclass.
NS_SWIFT_UI_ACTOR
@interface ViewerController : NSObject {
@public
 NSThread *loadingThread;
 NSTimeInterval lastTime, lastMovieTime, lastTimeFrame;
 NSSlider *speedSlider, *movieRateSlider;
 NSTextField *speedText;
 NSButton *loopButton;
 ImageProbe *imageView;
 NSMutableArray *pixList[3];
 short curMovieIndex, maxMovieIndex;
 float direction;
 BOOL windowWillClose;
 LoadingStateProbe *loadingState;
 long speedometer;
 int sliceCount, phaseCount;
}
- (void)setMovieIndex:(short)value;
- (void)propagateSettings;
- (void)adjustSlider;
- (short)getNumberOfImages;
// The accessors of ViewerController+SwiftIvars.h, on the same ivars.
@property(retain, nullable) NSThread* horos_loadingThread;
@property(assign) BOOL horos_windowWillClose;
- (nullable NSMutableArray*)horos_pixListAt:(NSInteger)index;
@property(assign) short horos_curMovieIndex;
@property(assign) short horos_maxMovieIndex;
@property(readonly, nullable) NSTimer* horos_timer;
@property(readonly, nullable) NSTimer* horos_movieTimer;
@property(assign) NSTimeInterval horos_lastTime;
@property(assign) NSTimeInterval horos_lastTimeFrame;
@property(assign) NSTimeInterval horos_lastMovieTime;
@property(readonly) LoadingStateProbe* loadingState;
@property(assign) long horos_speedometer;
@property(assign) float horos_direction;
@property(readonly, nullable) NSTextField* horos_speedText;
@property(readonly, nullable) NSSlider* horos_speedSlider;
@property(readonly, nullable) NSSlider* horos_movieRateSlider;
@property(readonly, nullable) ImageProbe* horos_imageView;
@property(readonly, nullable) NSButton* horos_loopButton;
@end
'''
code = r'''
#import "Harness.h"
#include <math.h>
#include <stdio.h>
static double clockOffset;
static double testClock;
static BOOL useTestClock;
double testUptime(void) {
 return useTestClock ? testClock : NSProcessInfo.processInfo.systemUptime;
}
@interface TestWallClock : NSObject
+ (NSTimeInterval)timeIntervalSinceReferenceDate;
@end
@implementation TestWallClock
+ (NSTimeInterval)timeIntervalSinceReferenceDate { return NSDate.timeIntervalSinceReferenceDate + clockOffset; }
@end
#define NSDate TestWallClock
@interface ViewerController (Players)
- (void)performAnimation:(id)sender;
- (void)performMovieAnimation:(id)sender;
- (void)setImageIndex:(NSInteger)index;
- (void)jumpToImage:(NSInteger)index;
@end
@implementation DCMPix
- (BOOL)isLoaded { return self.loaded; }
@end
@implementation LoadingStateProbe
@end
@implementation ImageProbe
- (void)setIndex:(NSInteger)index { self.curImage=index; }
- (void)sendSyncMessage:(NSInteger) value { self.sent=value; self.messages++; }
- (void)displayIfNeeded {}
@end
@implementation ViewerController
- (id)init { if ((self=[super init])) {
 speedSlider=[NSSlider new]; speedSlider.maxValue=60;
 movieRateSlider=[NSSlider new]; movieRateSlider.maxValue=60;
 speedText=[NSTextField new]; loopButton=[NSButton new]; loopButton.state=NSControlStateValueOn;
 imageView=[ImageProbe new]; loadingState=[LoadingStateProbe new]; direction=1; maxMovieIndex=3;
 for (int list=0; list<3; list++) {
  pixList[list]=[NSMutableArray array];
  for (int image=0; image<3; image++) { DCMPix *pix=[DCMPix new]; pix.loaded=YES; [pixList[list] addObject:pix]; }
 }
 } return self; }
- (void)setMovieIndex:(short)value { phaseCount++; }
- (void)propagateSettings {}
- (void)adjustSlider { sliceCount++; }
- (short)getNumberOfImages { return pixList[curMovieIndex].count; }
- (NSThread*)horos_loadingThread { return loadingThread; }
- (void)setHoros_loadingThread:(NSThread*)value { loadingThread=value; }
- (BOOL)horos_windowWillClose { return windowWillClose; }
- (void)setHoros_windowWillClose:(BOOL)value { windowWillClose=value; }
- (NSMutableArray*)horos_pixListAt:(NSInteger)index { return pixList[index]; }
- (short)horos_curMovieIndex { return curMovieIndex; }
- (void)setHoros_curMovieIndex:(short)value { curMovieIndex=value; }
- (short)horos_maxMovieIndex { return maxMovieIndex; }
- (void)setHoros_maxMovieIndex:(short)value { maxMovieIndex=value; }
- (NSTimer*)horos_timer { return nil; }
- (NSTimer*)horos_movieTimer { return nil; }
- (NSTimeInterval)horos_lastTime { return lastTime; }
- (void)setHoros_lastTime:(NSTimeInterval)value { lastTime=value; }
- (NSTimeInterval)horos_lastTimeFrame { return lastTimeFrame; }
- (void)setHoros_lastTimeFrame:(NSTimeInterval)value { lastTimeFrame=value; }
- (NSTimeInterval)horos_lastMovieTime { return lastMovieTime; }
- (void)setHoros_lastMovieTime:(NSTimeInterval)value { lastMovieTime=value; }
- (LoadingStateProbe*)loadingState { return loadingState; }
- (long)horos_speedometer { return speedometer; }
- (void)setHoros_speedometer:(long)value { speedometer=value; }
- (float)horos_direction { return direction; }
- (void)setHoros_direction:(float)value { direction=value; }
- (NSTextField*)horos_speedText { return speedText; }
- (NSSlider*)horos_speedSlider { return speedSlider; }
- (NSSlider*)horos_movieRateSlider { return movieRateSlider; }
- (ImageProbe*)horos_imageView { return imageView; }
- (NSButton*)horos_loopButton { return loopButton; }
@end
static void setLoaded(ViewerController *v, BOOL loaded) {
 for (int list=0; list<3; list++) for (DCMPix *pix in v->pixList[list]) pix.loaded=loaded;
}
// The advances of 3.2 s of simulated uptime, at 20 a second.
static int advancesIn(ViewerController *v, int mode) {
 int before=mode ? v->phaseCount : v->sliceCount;
 const double step=0.0001;
 const int ticks=(int)llround(3.2/step);
 for (int i=0;i<ticks;i++) {
  testClock+=step;
  if (mode) [v performMovieAnimation:nil]; else [v performAnimation:nil];
 }
 return (mode ? v->phaseCount : v->sliceCount)-before;
}
// The image of a viewer of `count` images that follows by relative index: it moves by what it is sent, around its ends.
static NSInteger followed(NSInteger image, NSInteger sent, NSInteger count) {
 return (((image+sent)%count)+count)%count;
}
// The "Browse" player over ten images, both ways, and a series of ten and one of twelve that follow it three images away.
static BOOL browseTakesFollowersAlong(void) {
 useTestClock=YES; testClock=3000;
 for (int loops=0; loops<2; loops++) for (int flipped=0; flipped<2; flipped++) for (int direction=-1; direction<2; direction+=2) {
  ViewerController *v=[ViewerController new];
  while (v->pixList[0].count<10) { DCMPix *pix=[DCMPix new]; pix.loaded=YES; [v->pixList[0] addObject:pix]; }
  v->speedSlider.floatValue=20; v->loopButton.state=loops ? NSControlStateValueOn : NSControlStateValueOff;
  v->direction=direction; v->imageView.flippedData=flipped; v->imageView.curImage=6;
  INITIALIZERS
  NSInteger same=9, longer=9, wraps=0, turns=0;
  for (int frame=1; frame<=25; frame++) {
   NSInteger before=v->imageView.curImage; float way=v->direction;
   testClock+=0.06; [v performAnimation:nil];
   NSInteger now=v->imageView.curImage, sent=v->imageView.sent;
   // A series shown in reverse stays a frame on the image it turns at.
   if (v->imageView.messages!=frame || (now==before && v->direction==way) || sent!=now-before) {
    fprintf(stderr,"FAIL: Browse from image %ld to %ld sends %ld (loops %d, flipped %d)\n",(long)before,(long)now,(long)sent,loops,flipped); return NO;
   }
   if (labs(sent)>1) wraps++;
   if (v->direction!=way) turns++;
   same=followed(same,sent,10); longer=followed(longer,sent,12);
   if (same!=(now+3)%10 || longer!=(now+3)%12) {
    fprintf(stderr,"FAIL: Browse at image %ld has the series that follow at %ld and %ld, not three images away\n",(long)now,(long)same,(long)longer); return NO;
   }
  }
  if (loops ? !(wraps>=2 && turns==0) : !(turns>=2 && wraps==0)) { fprintf(stderr,"FAIL: Browse did not reach the ends (loops %d: %ld wraps, %ld turns)\n",loops,(long)wraps,(long)turns); return NO; }
 }
 // The jump to a ROI or a mask takes them along; an image shown for a layout, a print or a plugin does not.
 for (int flipped=0; flipped<2; flipped++) {
  ViewerController *v=[ViewerController new];
  v->imageView.flippedData=flipped; v->imageView.curImage=0;
  [v jumpToImage:flipped ? 0 : 2];
  if (v->imageView.curImage!=2 || v->imageView.sent!=2 || v->imageView.messages!=1) { fprintf(stderr,"FAIL: a jump to image %ld sends %ld\n",(long)v->imageView.curImage,(long)v->imageView.sent); return NO; }
  [v setImageIndex:1];
  if (v->imageView.curImage!=1 || v->imageView.sent!=0 || v->imageView.messages!=2) { fprintf(stderr,"FAIL: an image placed sends %ld\n",(long)v->imageView.sent); return NO; }
 }
 useTestClock=NO;
 return YES;
}
static void runFor(double duration) {
 double end=NSProcessInfo.processInfo.systemUptime+duration;
 while (NSProcessInfo.processInfo.systemUptime < end)
  [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[(id)NSClassFromString(@"NSDate") dateWithTimeIntervalSinceNow:0.01]];
}
int main(void) { @autoreleasepool {
 [NSApplication sharedApplication];
 if (!(floor(3.2*20)-1 <= 63 && 63 <= ceil(3.2*20))) return 1;
 if (floor(3.2*20)-1 <= 16 && 16 <= ceil(3.2*20)) return 1;
 if (!browseTakesFollowersAlong()) return 1;
 for (int mode=0; mode<2; mode++) {
  for (NSNumber *rate in @[@1,@5,@20]) {
   ViewerController *v=[ViewerController new];
   v->speedSlider.floatValue=rate.floatValue; v->movieRateSlider.floatValue=rate.floatValue;
   useTestClock=YES; testClock=1000;
   INITIALIZERS
   const double step=0.0001;
   const int ticks=(int)llround(3.2/step);
   for (int i=0;i<ticks;i++) {
    testClock+=step;
    if (mode) [v performMovieAnimation:nil]; else [v performAnimation:nil];
   }
   int count=mode ? v->phaseCount : v->sliceCount;
   double elapsed=3.2;
   double expected=elapsed*rate.doubleValue;
   NSLog(@"%@ selected %@: %d advances / %.3f s simulated (%.3f/s)",mode ? @"phase" : @"slice",rate,count,elapsed,count/elapsed);
   if (!(count >= floor(expected)-1 && count <= ceil(expected))) {
    fprintf(stderr,"FAIL: count >= floor(expected)-1 && count <= ceil(expected) (%s %.0f : %d advances, expected %.3f, allow [%.0f, %.0f])\n",
      mode ? "phase" : "slice", rate.doubleValue, count, expected, floor(expected)-1, ceil(expected));
    return 1;
   }
   // An NTP/manual correction must not freeze cine until civil time catches up.
   useTestClock=NO;
   INITIALIZERS
   count=mode ? v->phaseCount : v->sliceCount;
   NSTimer *timer=[NSTimer scheduledTimerWithTimeInterval:0 target:v selector:mode ? @selector(performMovieAnimation:) : @selector(performAnimation:) userInfo:nil repeats:YES];
   clockOffset=-3600;
   runFor(1.2);
   int after=mode ? v->phaseCount : v->sliceCount;
   if (!(after > count)) {
    fprintf(stderr,"FAIL: after > count (%s %.0f : %d after civil-clock rollback, was %d)\n",
      mode ? "phase" : "slice", rate.doubleValue, after, count);
    return 1;
   }
   [timer invalidate]; clockOffset=0;
  }
 }
 // A load that has not reached the images a player shows next, and never does: the player gives the first a second,
 // shows it all the same, as the arrow keys would, and waits for none of those that follow; with the images there,
 // loading or not, it plays at its rate, and the next image it finds missing gets its second again.
 for (int mode=0; mode<2; mode++) {
  ViewerController *v=[ViewerController new];
  v->speedSlider.floatValue=20; v->movieRateSlider.floatValue=20;
  useTestClock=YES; testClock=2000;
  INITIALIZERS
  v->loadingThread=[NSThread new];
  for (int round=0; round<2; round++) {
   // One second of wait, then 2.2 s at 20 a second: 45 advances. One a second, as each image once waited, is 3.
   setLoaded(v, NO);
   INITIALIZERS
   int ahead=advancesIn(v, mode);
   if (!(ahead >= 43 && ahead <= 46)) {
    fprintf(stderr,"FAIL: a %s player whose load has stopped advanced %d times in 3.2 s (round %d), not at its rate after one second of wait\n", mode ? "phase" : "slice", ahead, round);
    return 1;
   }
   if (!(mode ? v->loadingState.movieAheadOfLoad : v->loadingState.browseAheadOfLoad)) { fprintf(stderr,"FAIL: a %s player that shows images the load has not reached is not ahead of the load\n", mode ? "phase" : "slice"); return 1; }
   setLoaded(v, YES);
   INITIALIZERS
   int following=advancesIn(v, mode);
   if (!(following >= 63 && following <= 64)) {
    fprintf(stderr,"FAIL: a %s player whose next images are loaded advanced %d times in 3.2 s while the series loads, not at its rate\n", mode ? "phase" : "slice", following);
    return 1;
   }
   if (mode ? v->loadingState.movieAheadOfLoad : v->loadingState.browseAheadOfLoad) { fprintf(stderr,"FAIL: a %s player that finds its images loaded is still ahead of the load\n", mode ? "phase" : "slice"); return 1; }
  }
  setLoaded(v, NO);
  v->loadingThread=nil;
  INITIALIZERS
  int loadedSeries=advancesIn(v, mode);
  if (!(loadedSeries >= 63 && loadedSeries <= 64)) {
   fprintf(stderr,"FAIL: a %s player with no load pending advanced %d times in 3.2 s\n", mode ? "phase" : "slice", loadedSeries);
   return 1;
  }
 }
 NSLog(@"PASS: slice and phase cadence on simulated uptime, playback continues across civil-clock rollback, a player follows the load of its series without being stopped by it, and Browse and the jumps send how far they moved");
} }
'''.replace('INITIALIZERS', initializers)
with tempfile.TemporaryDirectory(prefix='horos-cine-timing-') as directory:
    path = Path(directory)
    (path/'Harness.h').write_text(header)
    (path/'test.m').write_text(code)
    (path/'Players.swift').write_text('import AppKit\nimport IsiXImaging\nimport IsiXPreferences\n\n'
                                      '// The viewer\'s graph, whose preferences are the harness\'s.\n'
                                      'struct HarnessGraph {\n    var preferences: any PreferenceStore { UserDefaults.standard }\n}\n\n'
                                      '// The view\'s stack, which the player steps from.\n'
                                      'extension ImageProbe {\n    var stackNavigation: StackNavigation { StackNavigation(current: curImage) }\n}\n\n'
                                      'extension ViewerController {\n    var sessionGraph: HarnessGraph! { HarnessGraph() }\n\n'
                                      + facades
                                      + '\n    @objc(jumpToImage:) func jump(toImage index: Int) { ViewerSlices(viewer: self).show(index: index, movingOthers: true) }\n}\n\n'
                                      + '@MainActor struct ViewerSlices {\n    let viewer: ViewerController\n\n' + place + '}\n\n' + shell + callbacks + '}\n')
    subprocess.run(['xcrun','clang','-c','-fobjc-arc','-I',str(path),str(path/'test.m'),'-o',str(path/'test.o')],check=True)
    subprocess.run(['xcrun','swiftc','-parse-as-library',*module_flags('IsiXImaging', path / 'modules'),
                    *module_flags('IsiXPreferences', path / 'modules'),
                    '-import-objc-header',str(path/'Harness.h'),str(path/'Players.swift'),str(path/'test.o'),
                    '-framework','AppKit','-o',str(path/'test')],check=True)
    subprocess.run([str(path/'test')],check=True,timeout=300)
