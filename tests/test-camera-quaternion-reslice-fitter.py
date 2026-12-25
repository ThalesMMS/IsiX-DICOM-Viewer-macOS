#!/usr/bin/env python3
"""Camera copies keep their state, a thick-slab Y reslice takes one path for
all its threads, and CurveFitter frees the simplex of the previous fit.

The real sources are compiled (Camera, Point3D, CurveFitter,
OrthogonalReslice and ResliceCacheLayout in Swift, and the N3 geometry,
Swift too, or the N3Geometry.m of a revision that has it), under
AddressSanitizer, and driven as the app
drives them:

- camera-copy: -[Camera initWithCamera:], which -copy is and the MPR undo
  stores, did not take the index, the 4D state and movie index, the roll,
  the LOD or forceUpdate. A copy must keep all of them, and every property
  the copy already kept.
- camera-planes: -setCroppingPlanes: stored -copy of the array, an immutable
  NSArray, under the NSMutableArray type (and so did -initWithCamera:), so
  VRView's -replaceObjectAtIndex:withObject: on the planes raised. The planes
  must be a mutable copy, independent of the array given and of the copies.
- reslice-race: the Y reslice's threads each asked the cache queue whether
  the cache was full. A thick-slab reslice started while the cache filled
  could have one thread read the images and another the cache, and with a
  positive slice interval the two paths fill mirrored bands, so some rows
  were written twice and others not at all. The double makes that happen on
  every run: the reslice runs on two threads (a detached one and the
  caller's); the cache fill blocks until the detached thread reads the images
  directly, which then lets the fill finish before the caller's thread goes
  on. Every row of every image must be right.
- reslice-cache: once the cache is full, the reslice reads it (no thread
  reads the images) and the rows are right.
- reslice-free: -freeYCache (setUseYcache:NO, which the 4D viewers call on a
  frame change) freed the cache under the operations still filling it, which
  then wrote into freed memory. It must cancel the pending ones and wait for
  the running ones; AddressSanitizer reports the write otherwise.
- reslice-slab-off: the cache is a second copy of the volume. It goes with the
  slab, and the next slab makes it again.
- reslice-memory: a volume whose copy would take more than a quarter of the
  memory is resliced from its images, with the same pixels as through the
  copy, in a stack of either order.
- reslice-dealloc: a reslicer released while its cache fills cancels what has
  not started, and waits for what runs only.
- reslice-edited: a voxel written after the cache was made is read once the
  cache is dropped, by the reslice from the images and by the next cache.
- No case logs a line for each slice of the cache.
- fitter-values: a straight line and a fourth-degree fit, repeated and
  alternated, find the known parameters of y = 2x + 1.
- fitter-leak: -doFit: called -initialize, which allocated a new simplex and
  next vertex over the previous ones. Run under `leaks --atExit`, 40 extra
  fits must leak no more blocks than one fit does (AddressSanitizer's leak
  detection is not supported on macOS).

`<git revision>` as an optional argument reads the sources from that
revision, the negative control.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
import reslice_pixel_harness
from pathlib import Path
import os
import argparse
import re
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import n3_geometry_harness  # noqa: E402

SKIPPED = 2
root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('revision', nargs='?')
parser.add_argument('--case', choices=('all', 'reslice'), default='all')
args = parser.parse_args()
revision = args.revision


def source(path):
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}'])
    return (root / path).read_bytes()


if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc, clang)', file=sys.stderr)
    sys.exit(SKIPPED)

GEOMETRY_SWIFT = ['Horos/Sources/Camera.swift', 'Horos/Sources/Point3D.swift', 'Horos/Sources/CurveFitter.swift']
GEOMETRY_HEADERS = ['Horos/Sources/Camera.h', 'Horos/Sources/Point3D.h', 'Horos/Sources/CurveFitter.h',
                    'Nitrogen/Sources/N3Geometry.h']


def present(path):
    if revision:
        return subprocess.run(['git', '-C', str(root), 'cat-file', '-e', f'{revision}:{path}'], capture_output=True).returncode == 0
    return (root / path).exists()


# The N3 geometry: the Objective-C of a revision that still has it, otherwise
# the Swift of this checkout (module IsiXGeometry and Nitrogen's N3*.swift).
GEOMETRY_OBJC = [path for path in ['Nitrogen/Sources/N3Geometry.m'] if present(path)]

RESLICE_SWIFT = ['Horos/Sources/OrthogonalReslice.swift', 'Horos/Sources/ResliceCacheLayout.swift']
RESLICE_HEADERS = ['Horos/Sources/HorosObjCException.h']
RESLICE_OBJC = ['Horos/Sources/HorosObjCException.m']

GEOMETRY_MAIN = r'''
#import <Cocoa/Cocoa.h>
#import "Camera.h"
#import "CurveFitter.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

static int failures = 0;
#define CHECK(c, ...) do { if (!(c)) { printf("FAIL: "); printf(__VA_ARGS__); printf("\n"); failures++; } } while (0)

static BOOL samePlane(N3Plane a, N3Plane b) {
    return N3VectorDistance(a.point, b.point) < 1e-12 && N3VectorDistance(a.normal, b.normal) < 1e-12;
}

static void cameraCopy(void) {
    Camera *c = [[[Camera alloc] init] autorelease];
    c.position = [Point3D pointWithX:12.25 y:-19.5 z:450.75];
    c.focalPoint = [Point3D pointWithX:1.5 y:2.25 z:3.75];
    c.viewUp = [Point3D pointWithX:0 y:0 z:1];
    c.clippingRangeNear = 2.25; c.clippingRangeFar = 512.5;
    c.viewAngle = 30; c.eyeAngle = 2; c.parallelScale = 74.25;
    c.wl = -40.25; c.ww = 350.5; c.fusionPercentage = 63.75;
    c.windowCenterX = 0.125; c.windowCenterY = -0.25;
    c.index = 7; c.is4D = YES; c.movieIndexIn4D = 3; c.rollAngle = 12.5; c.LOD = 2.5; c.forceUpdate = YES;

    Camera *copy = [[c copy] autorelease];
    CHECK(copy.index == 7, "the copy's index is %d, not 7", copy.index);
    CHECK(copy.is4D, "the copy is not 4D");
    CHECK(copy.movieIndexIn4D == 3, "the copy's 4D movie index is %ld, not 3", (long)copy.movieIndexIn4D);
    CHECK(copy.rollAngle == 12.5f, "the copy's roll is %g, not 12.5", copy.rollAngle);
    CHECK(copy.LOD == 2.5f, "the copy's LOD is %g, not 2.5", copy.LOD);
    CHECK(copy.forceUpdate, "the copy lost forceUpdate");
    // What the copy already kept.
    CHECK(copy.position != c.position && copy.position.x == 12.25f && copy.position.z == 450.75f, "position");
    CHECK(copy.focalPoint.y == 2.25f && copy.viewUp.z == 1, "focal point and view up");
    CHECK(copy.clippingRangeNear == 2.25f && copy.clippingRangeFar == 512.5f, "clipping range");
    CHECK(copy.viewAngle == 30 && copy.eyeAngle == 2 && copy.parallelScale == 74.25f, "angles and scale");
    CHECK(copy.wl == -40.25f && copy.ww == 350.5f && copy.fusionPercentage == 63.75f, "window and fusion");
    CHECK(copy.windowCenterX == 0.125f && copy.windowCenterY == -0.25f, "window center");
    CHECK([[copy exportToXML] isEqual:[c exportToXML]], "the copy exports differently");

    // A camera with nothing set copies as zeros, and a nil camera too.
    Camera *blank = [[[[Camera alloc] init] autorelease] copy];
    CHECK(blank.index == 0 && !blank.is4D && blank.movieIndexIn4D == 0 && blank.LOD == 0 && !blank.forceUpdate,
          "a blank camera copies as zeros");
    [blank release];
    if (!failures) printf("a copy keeps index 7, 4D frame 3, roll 12.5, LOD 2.5, forceUpdate and every other property\n");
}

static void cameraPlanes(void) {
    N3Plane given[6];
    NSMutableArray *planes = [NSMutableArray array];
    for (int i = 0; i < 6; i++) {
        given[i] = N3PlaneMake(N3VectorMake(i, 2 * i, 3 * i), N3VectorMake(0, 0, 1));
        [planes addObject:[NSValue valueWithN3Plane:given[i]]];
    }
    Camera *c = [[[Camera alloc] init] autorelease];
    c.croppingPlanes = planes;
    N3Plane replaced = N3PlaneMake(N3VectorMake(9, 9, 9), N3VectorMake(1, 0, 0));
    @try {
        [c.croppingPlanes replaceObjectAtIndex:0 withObject:[NSValue valueWithN3Plane:replaced]];
        CHECK(samePlane([c.croppingPlanes[0] N3PlaneValue], replaced), "the replaced plane did not stick");
    } @catch (NSException *e) {
        CHECK(0, "replacing a plane after -setCroppingPlanes: raised %s", e.reason.UTF8String);
    }
    CHECK(samePlane([planes[0] N3PlaneValue], given[0]), "the setter shares the array it was given");

    Camera *copy = [[c copy] autorelease];
    CHECK(copy.croppingPlanes != c.croppingPlanes, "the copy shares the planes");
    @try {
        [copy.croppingPlanes replaceObjectAtIndex:1 withObject:[NSValue valueWithN3Plane:replaced]];
    } @catch (NSException *e) {
        CHECK(0, "replacing a plane of a copy raised %s", e.reason.UTF8String);
    }
    CHECK(samePlane([c.croppingPlanes[1] N3PlaneValue], given[1]), "a copy's planes change the original's");
    CHECK(copy.croppingPlanes.count == 6, "the copy has %lu planes", (unsigned long)copy.croppingPlanes.count);

    c.croppingPlanes = nil;
    CHECK(c.croppingPlanes == nil, "nil planes are kept nil");
    if (!failures) printf("the planes are a mutable copy after the setter and after -copy\n");
}

static BOOL near(N3Vector a, N3Vector b, float tolerance) {
    return fabs(a.x - b.x) < tolerance && fabs(a.y - b.y) < tolerance && fabs(a.z - b.z) < tolerance;
}
#define VEC(v) (double)(v).x, (double)(v).y, (double)(v).z

static double xs[10], ys[10];

static CurveFitter *fitter(void) {
    for (int i = 0; i < 10; i++) { xs[i] = i; ys[i] = 2.0 * i + 1.0; }
    return [[CurveFitter alloc] initCurveFitterWithXData:xs andYData:ys length:10];
}

static void checkLine(CurveFitter *f, const char *after) {
    double *p = [f getParams];
    CHECK(fabs(p[0] - 1) < 1e-3 && fabs(p[1] - 2) < 1e-3, "after %s the line is y = %g + %g x, not 1 + 2x", after, p[0], p[1]);
}

static void fitterValues(void) {
    CurveFitter *f = fitter();
    [f doFit:0];                    // STRAIGHT_LINE, 3 vertices
    checkLine(f, "one fit");
    for (int i = 0; i < 5; i++) [f doFit:0];
    checkLine(f, "six fits");
    [f doFit:3];                    // POLY4, 6 vertices
    double *p = [f getParams];
    CHECK(fabs(p[0] - 1) < 0.05 && fabs(p[1] - 2) < 0.05 && fabs(p[2]) < 0.05 && fabs(p[3]) < 0.01 && fabs(p[4]) < 0.001,
          "the fourth-degree fit is %g + %g x + %g x2 + %g x3 + %g x4", p[0], p[1], p[2], p[3], p[4]);
    [f doFit:0];                    // back to 3 vertices
    checkLine(f, "a fourth-degree fit and a line");
    [f release];
    if (!failures) printf("repeated and alternated fits find y = 1 + 2x\n");
}

int main(int argc, char **argv) { @autoreleasepool {
    if (argc < 2) return 64;
    if (!strcmp(argv[1], "camera-copy")) cameraCopy();
    else if (!strcmp(argv[1], "camera-planes")) cameraPlanes();
    else if (!strcmp(argv[1], "fitter-values")) fitterValues();
    else if (!strcmp(argv[1], "fitter-leak")) {
        // The fitter is released: what is left unreachable at exit leaked.
        int fits = argc > 2 ? atoi(argv[2]) : 1;
        CurveFitter *f = fitter();
        for (int i = 0; i < fits; i++) [f doFit:(i % 2) ? 1 : 0];
        [f release];
        printf("%d fits\n", fits);
    }
    else { printf("FAIL: unknown case %s\n", argv[1]); return 64; }
    return failures ? 1 : 0;
} }
'''

# DCMPix as OrthogonalReslice reaches it, with the hooks that stage the cache
# fill against the reslice threads.
RESLICE_DCMPIX_H = reslice_pixel_harness.HEADER + r'''

// 0: the fill runs freely. 1: race -- the fill waits for the gate, and the
// first detached thread to read the images opens it, waits for the fill to
// finish, and only then lets the caller's thread go on. 2: the fill waits
// for the gate, which the driver opens.
void HarnessSetMode(int mode);
void HarnessOpenGate(void);
int HarnessWaitFill(void);
int HarnessDirectReads(void);
void HarnessResetDirectReads(void);
int HarnessFills(void);
int HarnessRaceRan(void);
int HarnessMainTimedOut(void);
void HarnessAfterDetach(void);
'''

RESLICE_DCMPIX_M = r'''
#import "DCMPix.h"
#include <stdatomic.h>
#include <unistd.h>

static int gMode;
static dispatch_semaphore_t gGate, gWorkerDone;
static atomic_int gGateOpened, gFills, gDirectReads, gRaceArmed, gRaceRan, gMainHeld, gMainTimedOut;
static NSOperationQueue *gFillQueue;
static NSLock *gLock;

__attribute__((constructor)) static void setUp(void) { gLock = [NSLock new]; HarnessSetMode(0); }

void HarnessSetMode(int mode) {
    gMode = mode;
    gGate = dispatch_semaphore_create(0);
    atomic_store(&gGateOpened, 0);
    atomic_store(&gFills, 0);
    if (mode == 0) HarnessOpenGate();
    gWorkerDone = dispatch_semaphore_create(0);
    atomic_store(&gRaceArmed, mode == 1);
    atomic_store(&gRaceRan, 0);
    atomic_store(&gMainHeld, 0);
    atomic_store(&gMainTimedOut, 0);
    [gLock lock]; [gFillQueue release]; gFillQueue = nil; [gLock unlock];
}

void HarnessOpenGate(void) {
    if (atomic_exchange(&gGateOpened, 1) == 0) dispatch_semaphore_signal(gGate);
}

int HarnessWaitFill(void) {
    for (int i = 0; i < 1000; i++) {
        [gLock lock]; NSOperationQueue *q = [gFillQueue retain]; [gLock unlock];
        if (q) {
            [q waitUntilAllOperationsAreFinished];
            for (int j = 0; j < 500 && q.operationCount > 0; j++) usleep(10000);
            [q release];
            return 1;
        }
        usleep(10000);
    }
    return 0;
}

int HarnessDirectReads(void) { return atomic_load(&gDirectReads); }
void HarnessResetDirectReads(void) { atomic_store(&gDirectReads, 0); }
int HarnessFills(void) { return atomic_load(&gFills); }
int HarnessRaceRan(void) { return atomic_load(&gRaceRan); }
int HarnessMainTimedOut(void) { return atomic_load(&gMainTimedOut); }

void HarnessAfterDetach(void) {
    if (gMode == 1 && atomic_exchange(&gMainHeld, 1) == 0) {
        if (dispatch_semaphore_wait(gWorkerDone, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)))
            atomic_store(&gMainTimedOut, 1);
    }
}

''' + reslice_pixel_harness.IMPLEMENTATION + r'''
-(float*)fImage {
    if (self.isSource) {
        NSOperationQueue *q = [NSOperationQueue currentQueue];
        if (q && q != [NSOperationQueue mainQueue]) {
            // A cache fill operation: remember its queue, wait for the gate.
            atomic_fetch_add(&gFills, 1);
            [gLock lock];
            if (gFillQueue != q) { [gFillQueue release]; gFillQueue = [q retain]; }
            [gLock unlock];
            dispatch_semaphore_wait(gGate, DISPATCH_TIME_FOREVER);
            dispatch_semaphore_signal(gGate);
        } else {
            // A reslice thread reading the images, not the cache.
            atomic_fetch_add(&gDirectReads, 1);
            if (![NSThread isMainThread] && atomic_exchange(&gRaceArmed, 0)) {
                HarnessOpenGate();
                if (HarnessWaitFill()) atomic_store(&gRaceRan, 1);
                dispatch_semaphore_signal(gWorkerDone);
            }
        }
    }
    return _pixels;
}
@end
'''

# Module-level types shadow Foundation's inside the module: the reslice runs
# on two threads, and the caller's thread passes through the hook right after
# it detaches the other.
RESLICE_SHIMS = r'''
import Foundation
import Dispatch

final class ProcessInfo {
    static let processInfo = ProcessInfo()
    var processorCount = 2
    var physicalMemory: UInt64 { 8 << 30 }
}

final class DispatchQueue {
    static func global() -> Dispatch.DispatchQueue { Dispatch.DispatchQueue.global() }
    let queue: Dispatch.DispatchQueue
    init(label: String, attributes: Dispatch.DispatchQueue.Attributes) {
        queue = Dispatch.DispatchQueue(label: label, attributes: attributes)
    }
    func async(execute work: @escaping @Sendable () -> Void) {
        queue.async(execute: work)
        HarnessAfterDetach()
    }
}

final class Thread {
    static func detachNewThreadSelector(_ selector: Selector, toTarget target: Any, with argument: Any?) {
        Foundation.Thread.detachNewThreadSelector(selector, toTarget: target, with: argument)
        HarnessAfterDetach()
    }

    static func sleep(forTimeInterval interval: TimeInterval) {
        Foundation.Thread.sleep(forTimeInterval: interval)
    }
}
'''

RESLICE_MAIN = r'''
import Foundation

func fail(_ message: String) -> Never {
    print("FAIL: \(message)")
    fflush(stdout)
    exit(1)
}

// 7 x 5 images, 4 slices 1 mm apart (a positive interval), voxel (x, y, z)
// = 1 + x + 10 y + 100 z, so no right value is 0.
let width = 7, height = 5, slices = 4

func makeVolume(slices: Int = slices, interval: Double = 1) -> NSMutableArray {
    let list = NSMutableArray()
    for z in 0..<slices {
        let p: DCMPix = DCMPix(data: nil, 32, width, height, 1, 1, 0, 0, Float(Double(z) * interval), false)
        p.sliceInterval = interval
        p.computeSliceLocation()
        let pixels: UnsafeMutablePointer<Float> = p.fImage
        for y in 0..<height { for x in 0..<width { pixels[y * width + x] = Float(1 + x + 10 * y + 100 * z) } }
        p.isSource = true
        list.add(p)
    }
    return list
}

/// A Y reslice at column c: rows are slices, last slice first; row r, x is
/// the source voxel (c, x, slices - 1 - r).
func wrongRows(_ r: OrthogonalReslice, columns: [Int]) -> String? {
    let planes = r.yReslicedDCMPixList!
    if planes.count != columns.count { return "\(planes.count) images, not \(columns.count)" }
    var problems = [String]()
    for (k, column) in columns.enumerated() {
        let p = planes.object(at: k) as! DCMPix
        let pixels: UnsafeMutablePointer<Float> = p.fImage
        var bad = [String]()
        for row in 0..<slices {
            for x in 0..<height {
                let expected = Float(1 + column + 10 * x + 100 * (slices - 1 - row))
                let actual = pixels[row * height + x]
                if actual != expected { bad.append("row \(row) reads \(actual) for \(expected)"); break }
            }
        }
        if !bad.isEmpty { problems.append("image \(k) (column \(column)): " + bad.joined(separator: ", ")) }
    }
    return problems.isEmpty ? nil : problems.joined(separator: "; ")
}

/// The pixels of every image of the last Y reslice.
func pixels(_ r: OrthogonalReslice) -> [[Float]] {
    r.yReslicedDCMPixList.map { Array(UnsafeBufferPointer(start: ($0 as! DCMPix).fImage, count: height * slices)) }
}

switch CommandLine.arguments[1] {
case "reslice-race":
    let list = makeVolume()
    let r = OrthogonalReslice(originalDCMPixList: list)
    r.thickSlab = 2
    HarnessSetMode(1)
    HarnessResetDirectReads()
    r.yReslice(3)
    if HarnessMainTimedOut() != 0 || HarnessRaceRan() == 0 {
        fail("the scenario did not run: the detached thread never read the images while the cache filled")
    }
    if let wrong = wrongRows(r, columns: [2, 3]) {
        fail("a thick-slab Y reslice started while the cache filled has wrong rows: \(wrong)")
    }
    _ = HarnessWaitFill()
    print("both threads read the images while the cache filled; every row of both images is right")

case "reslice-cache":
    let list = makeVolume()
    let r = OrthogonalReslice(originalDCMPixList: list)
    r.thickSlab = 2
    HarnessSetMode(0)
    r.yReslice(3)
    if HarnessWaitFill() == 0 { fail("the cache was never filled") }
    HarnessResetDirectReads()
    r.yReslice(4)
    if HarnessDirectReads() != 0 { fail("a full cache was not read: \(HarnessDirectReads()) direct image reads") }
    if let wrong = wrongRows(r, columns: [3, 4]) { fail("the reslice from the full cache has wrong rows: \(wrong)") }
    print("with the cache full, the reslice reads only the cache and every row is right")

case "reslice-free":
    let list = makeVolume()
    let r = OrthogonalReslice(originalDCMPixList: list)
    r.thickSlab = 2
    HarnessSetMode(2)
    r.yReslice(3)
    if let wrong = wrongRows(r, columns: [2, 3]) { fail("the reslice while the cache filled has wrong rows: \(wrong)") }
    // The fill is still running (held at the gate); let it go shortly after
    // the cache is released. Freed under it, its writes land in freed memory.
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { HarnessOpenGate() }
    r.useYcache = false
    _ = HarnessWaitFill()
    // And the cache comes back when it is allowed again.
    HarnessSetMode(0)
    r.useYcache = true
    r.yReslice(3)
    if HarnessWaitFill() == 0 { fail("the cache was not filled again") }
    HarnessResetDirectReads()
    r.yReslice(3)
    if HarnessDirectReads() != 0 { fail("the cache allowed again was not read") }
    if let wrong = wrongRows(r, columns: [2, 3]) { fail("the reslice from the new cache has wrong rows: \(wrong)") }
    print("releasing the cache while it filled waited for the fill; the cache came back and reads right")

case "reslice-slab-off":
    let list = makeVolume()
    let r = OrthogonalReslice(originalDCMPixList: list)
    let off: [(String, () -> Void)] = [("-setThickSlab: 0", { r.thickSlab = 0 }), ("one column", { r.setXThickSlab(2, yThickSlab: 1) })]
    for (name, turnOff) in off {
        HarnessSetMode(0)
        r.thickSlab = 2
        r.yReslice(3)
        if HarnessWaitFill() == 0 { fail("\(name): the slab did not make the cache") }
        HarnessResetDirectReads()
        r.yReslice(3)
        if HarnessDirectReads() != 0 { fail("\(name): the cache is not read") }
        turnOff()
        r.yReslice(3)
        if HarnessDirectReads() == 0 { fail("\(name): the cache is kept without a slab") }
        if let wrong = wrongRows(r, columns: [3]) { fail("\(name): the reslice without a slab has wrong rows: \(wrong)") }
    }
    print("the cache goes with the slab and comes back with the next one")

case "reslice-edited":
    let list = makeVolume()
    let r = OrthogonalReslice(originalDCMPixList: list)
    HarnessSetMode(0)
    r.thickSlab = 2
    r.yReslice(3)
    if HarnessWaitFill() == 0 { fail("the cache was never filled") }
    // Column 3, row 1 of slice 2: the second row from the top, its second pixel.
    (list.object(at: 2) as! DCMPix).fImage[width + 3] = -7
    r.freeYCache()
    HarnessSetMode(0)
    r.yReslice(3)
    if pixels(r)[1][height + 1] != -7 { fail("the reslice after the edit reads \(pixels(r)[1][height + 1])") }
    if HarnessWaitFill() == 0 { fail("the cache was not filled again") }
    HarnessResetDirectReads()
    r.yReslice(3)
    if HarnessDirectReads() != 0 || pixels(r)[1][height + 1] != -7 { fail("the cache made after the edit gives \(pixels(r)[1][height + 1])") }
    print("a voxel written after the first slab is read, from the images and from the new cache")

case "reslice-memory":
    let bytes = UInt64(width * height * slices * 4)
    for interval in [1.0, -1.0] {
        let list = makeVolume(interval: interval)
        let direct = OrthogonalReslice(originalDCMPixList: list), cached = OrthogonalReslice(originalDCMPixList: list)
        direct.physicalMemory = 4 * bytes - 1
        cached.physicalMemory = 4 * bytes
        HarnessSetMode(0)
        for r in [direct, cached] { r.thickSlab = 3 }
        for column in 0..<width { direct.yReslice(column) }
        if HarnessFills() != 0 { fail("interval \(interval): a volume of a quarter of the memory and more is copied") }
        cached.yReslice(3)
        if HarnessWaitFill() == 0 { fail("interval \(interval): a volume of a quarter of the memory is not copied") }
        for column in 0..<width {
            HarnessResetDirectReads()
            cached.yReslice(column)
            if HarnessDirectReads() != 0 { fail("interval \(interval): the copy is not read") }
            direct.yReslice(column)
            if pixels(cached) != pixels(direct) { fail("interval \(interval), column \(column): the copy and the images give other pixels") }
        }
    }
    print("a volume too large for a copy is read from its images, with the same pixels")

case "reslice-dealloc":
    let many = 1000, list = makeVolume(slices: many)
    HarnessSetMode(2)
    // The operations held at the gate take the threads of the pool: the reslice runs on this one alone.
    ProcessInfo.processInfo.processorCount = 1
    autoreleasepool {
        let r = OrthogonalReslice(originalDCMPixList: list)
        r.thickSlab = 2
        r.yReslice(3)
        // The operations under way are held at the gate until the release waits for them.
        Foundation.Thread.detachNewThread { Foundation.Thread.sleep(forTimeInterval: 0.3); HarnessOpenGate() }
    }
    if HarnessFills() >= many { fail("the release of the reslicer waited for the whole copy, of \(HarnessFills()) slices") }
    print("a reslicer released while its cache fills cancels the rest")

case "reslice-last-column":
    // A slab at the last column takes it: the end of the range is past the last column.
    let list = makeVolume()
    let r = OrthogonalReslice(originalDCMPixList: list)
    r.thickSlab = 2
    HarnessSetMode(0)
    r.yReslice(width - 1)
    _ = HarnessWaitFill()
    let made = r.yReslicedDCMPixList?.count ?? 0
    if made != 2 { fail("a slab of two at the last column has \(made) images, not 2") }
    if let wrong = wrongRows(r, columns: [width - 2, width - 1]) { fail("the slab at the last column has wrong rows: \(wrong)") }
    print("a slab of two at the last column fuses the last two columns")

case "reslice-axis-counts":
    // Each reformation fuses its own count; -setThickSlab: still gives both the same.
    let list = makeVolume()
    let r = OrthogonalReslice(originalDCMPixList: list)
    HarnessSetMode(0)
    r.setXThickSlab(2, yThickSlab: 3)
    r.reslice(3, 2)
    _ = HarnessWaitFill()
    let counts = (r.xReslicedDCMPixList?.count ?? 0, r.yReslicedDCMPixList?.count ?? 0)
    if counts != (2, 3) { fail("rows 2 and columns 3 made \(counts.0) and \(counts.1) images") }
    if r.xThickSlab != 2 || r.yThickSlab != 3 || r.thickSlab != 2 { fail("the counts read \(r.xThickSlab), \(r.yThickSlab) and \(r.thickSlab)") }
    if let wrong = wrongRows(r, columns: [2, 3, 4]) { fail("the Y reformation of three columns has wrong rows: \(wrong)") }
    r.thickSlab = 2
    if r.xThickSlab != 2 || r.yThickSlab != 2 { fail("-setThickSlab: left \(r.xThickSlab) rows and \(r.yThickSlab) columns") }
    print("each reformation fuses its own count, and one count sets both")

default:
    fail("unknown case \(CommandLine.arguments[1])")
}
exit(0)
'''

CASES = [
    ('camera-copy', 'a Camera copy keeps its index, 4D state, roll, LOD and forceUpdate'),
    ('camera-planes', 'a Camera keeps its cropping planes in a mutable copy'),
    ('fitter-values', 'CurveFitter finds the known line through repeated and alternated fits'),
    ('reslice-race', 'a thick-slab Y reslice started while the cache fills takes one path on all threads'),
    ('reslice-cache', 'a thick-slab Y reslice reads the full cache'),
    ('reslice-free', 'releasing the Y cache waits for the operations filling it'),
    ('reslice-slab-off', 'the Y cache goes with the slab'),
    ('reslice-edited', 'an edited voxel is read once the Y cache is dropped'),
    ('reslice-memory', 'the Y cache is not made for a volume above a quarter of the memory'),
    ('reslice-dealloc', 'releasing the reslicer cancels the fill of its cache'),
    ('reslice-last-column', 'a slab at the last column of the image takes that column'),
    ('reslice-axis-counts', 'the X and the Y reformation fuse a count each'),
]


def run(command, **kwargs):
    return subprocess.run(command, check=True, capture_output=True, **kwargs)


def detail(result):
    lines = [line for line in (result.stdout + result.stderr).splitlines() if line.strip()]
    return '; '.join(line[len('FAIL: '):] for line in lines if line.startswith('FAIL:')) or \
        next((line for line in lines if 'ERROR: AddressSanitizer' in line), None) or \
        (lines[-1] if lines else f'exit {result.returncode}')


failures = []
with tempfile.TemporaryDirectory(prefix='horos-geometry-775-') as tmp:
    tmp = Path(tmp)
    geometry, reslice = tmp / 'geometry', tmp / 'reslice'
    geometry.mkdir()
    reslice.mkdir()
    for path in GEOMETRY_SWIFT + GEOMETRY_HEADERS + GEOMETRY_OBJC:
        (geometry / Path(path).name).write_bytes(source(path))
    for path in RESLICE_SWIFT + RESLICE_HEADERS + RESLICE_OBJC:
        (reslice / Path(path).name).write_bytes(source(path))
    (geometry / 'bridging.h').write_text('#define HOROS_BRIDGING_HEADER 1\n#import <Cocoa/Cocoa.h>\n'
                                         '#import "Camera.h"\n#import "CurveFitter.h"\n')
    (geometry / 'main.mm').write_text(GEOMETRY_MAIN)
    (reslice / 'DCMPix.h').write_text(RESLICE_DCMPIX_H)
    (reslice / 'DCMPixDouble.m').write_text(RESLICE_DCMPIX_M)
    (reslice / 'bridging.h').write_text('#define HOROS_BRIDGING_HEADER 1\n#import "DCMPix.h"\n'
                                        '#import "HorosObjCException.h"\n')
    (reslice / 'Shims.swift').write_text(RESLICE_SHIMS)
    (reslice / 'main.swift').write_text(RESLICE_MAIN)
    try:
        # The geometry harness twice: with AddressSanitizer, and plain for
        # `leaks`, which cannot read ASan's allocator.
        for variant, sanitize in ((('asan', True), ('plain', False)) if args.case == 'all' else ()):
            out = geometry / variant
            out.mkdir()
            swift_asan = ['-sanitize=address'] if sanitize else []
            clang_asan = ['-fsanitize=address'] if sanitize else []
            run(['xcrun', 'swiftc', '-swift-version', '5', '-module-name', 'Horos', '-parse-as-library', '-wmo', '-g',
                 *swift_asan, '-import-objc-header', str(geometry / 'bridging.h'),
                 '-Xcc', '-I' + str(geometry), '-emit-objc-header-path', str(out / 'Horos-Swift.h'),
                 '-c', *[str(geometry / Path(p).name) for p in GEOMETRY_SWIFT], '-o', str(out / 'geometry.o')])
            objects = [str(out / 'geometry.o')]
            if not GEOMETRY_OBJC:
                n3_geometry_harness.build(out / 'n3')
                objects += n3_geometry_harness.libraries(out / 'n3')
            for name, language in ([('N3Geometry.m', 'objective-c')] if GEOMETRY_OBJC else []) + [('main.mm', 'objective-c++')]:
                obj = out / (Path(name).stem + '.o')
                run(['xcrun', 'clang', '-x', language, '-fno-objc-arc', '-g', *clang_asan,
                     '-Wno-deprecated-declarations', '-include', 'Cocoa/Cocoa.h',
                     '-I', str(out), '-I', str(geometry), '-c', str(geometry / name), '-o', str(obj)])
                objects.append(str(obj))
            run(['xcrun', 'swiftc', *swift_asan, *objects, '-lc++', '-framework', 'Cocoa', '-framework', 'QuartzCore',
                 '-framework', 'Accelerate', '-o', str(out / 'harness')])

        run(['xcrun', 'clang', '-fno-objc-arc', '-fsanitize=address', '-g', '-Wno-deprecated-declarations',
             '-I', str(reslice), '-c', str(reslice / 'DCMPixDouble.m'), '-o', str(reslice / 'double.o')])
        run(['xcrun', 'clang', '-fobjc-arc', '-fsanitize=address', '-g', '-I', str(reslice),
             '-c', str(reslice / 'HorosObjCException.m'), '-o', str(reslice / 'exception.o')])
        run(['xcrun', 'swiftc', '-swift-version', '5', '-module-name', 'Horos', '-sanitize=address', '-g', '-Onone',
             '-import-objc-header', str(reslice / 'bridging.h'), '-Xcc', '-I' + str(reslice),
             *[str(reslice / Path(p).name) for p in RESLICE_SWIFT], str(reslice / 'Shims.swift'),
             str(reslice / 'main.swift'), str(reslice / 'double.o'), str(reslice / 'exception.o'),
             '-framework', 'Cocoa', '-o', str(reslice / 'harness')])
    except subprocess.CalledProcessError as e:
        print('FAIL: the harness did not build:', (e.stderr or b'').decode(errors='replace')[-3000:])
        sys.exit(1)

    env = dict(os.environ, ASAN_OPTIONS='detect_leaks=0')
    for case, claim in CASES:
        if args.case == 'reslice' and not case.startswith('reslice'): continue
        binary = (reslice if case.startswith('reslice') else geometry / 'asan') / 'harness'
        try:
            result = subprocess.run([str(binary), case], capture_output=True, text=True, timeout=120, env=env)
        except subprocess.TimeoutExpired:
            failures.append(f'{claim}: timed out')
            continue
        if re.search(r'\] \+$', result.stderr, re.M):
            failures.append(f'{claim}: a line is logged for each slice of the cache')
        elif result.returncode == 0:
            lines = result.stdout.strip().splitlines()
            print('ok:', claim, '-', lines[-1] if lines else 'exit 0')
        else:
            failures.append(f'{claim}: {detail(result)}')

    # The leak: what one fit leaves unreachable against what 41 leave.
    claim = 'CurveFitter frees the previous simplex on every fit'
    if args.case == 'reslice':
        pass
    elif shutil.which('leaks') is None:
        failures.append(f'{claim}: needs leaks(1)')
    else:
        counts = {}
        for fits in (1, 41):
            result = subprocess.run(['leaks', '--atExit', '--', str(geometry / 'plain' / 'harness'), 'fitter-leak',
                                     str(fits)], capture_output=True, text=True, timeout=300,
                                    env=dict(os.environ, MallocStackLogging='0'))
            found = re.search(r'(\d+) leaks? for (\d+) total leaked bytes', result.stdout)
            if not found:
                failures.append(f'{claim}: leaks did not report on {fits} fits: '
                                f'{(result.stdout + result.stderr).strip().splitlines()[-1:]}')
                break
            counts[fits] = (int(found.group(1)), int(found.group(2)))
        if len(counts) == 2:
            extra = counts[41][0] - counts[1][0]
            if extra > 0:
                failures.append(f'{claim}: 40 more fits leaked {extra} more blocks '
                                f'({counts[41][1] - counts[1][1]} bytes): {counts[1][0]} after one fit, '
                                f'{counts[41][0]} after 41')
            else:
                print(f'ok: {claim} - leaks --atExit: {counts[1][0]} leaks after one fit, {counts[41][0]} after 41')

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print('PASS: focused reslice cache, completion and lifetime checks' if args.case == 'reslice' else
      'PASS: Camera copies keep their state and mutable planes, '
      'a Y reslice takes one path while its cache fills and waits for it before freeing it, and CurveFitter '
      'does not leak its simplex')
