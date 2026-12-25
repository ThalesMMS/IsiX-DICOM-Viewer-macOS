#!/usr/bin/env python3
"""DCMPix's geometry and coordinates, bit for bit.

What this compares, between this checkout and the last revision of DCMPix.m that
did it in Objective-C, running the same probe against both:

* the orientation: -orientation:, -orientationDouble:, -setOrientation:,
  -setOrientationDouble: (unit, unnormalised, without a normal),
  -identicalOrientationTo: and -is3DPlane;
* the coordinates: pixel to patient (-convertPixX:pixY:toDICOMCoords: and its
  double version, with and without the pixel centre), patient to slice
  (-convertDICOMCoords:toSliceCoords: and its double version),
  -getSliceCenter3DCoords:, +nearestSliceInPixelList:withDICOMCoords:sliceCoords:,
  +originDeltaBetween:And:, +originCorrectedAccordingToOrientation:,
  -rectCoordinates and +rotatePoint:aroundPoint:angle:;
* the rendering: -orientationCorrected:rotation:xFlipped:yFlipped:,
  -usefulRectWithRotation:..., -renderWithRotation:... (rotations, scales,
  flips, background, shutter), -renderInRectSize:... with and without the smart
  crop, -renderNSImageInRectSize:..., -mergeWithDCMPix:offset: and
  -drawImage:inImage:offset:background:transparency:.

Five things are not the Objective-C's and are checked on their own instead: the
origin of a rendering, by where it puts the rendering's centre, the pixels of a
whole number of quarter turns, which are the source's values moved, the
shift between the centres of two images where one is not axial, by the centres
themselves, the merge of two images in different windows, by that of the
same images in one, and where -renderInRectSize:... puts an image mirrored one
way, turned and panned, by where a view draws its pixels.

Every value is recorded as hexadecimal floating point and every buffer by a hash
of its bytes. ArbitraryRotate, which the orientation correction rotates with, is
DCMView's in the application; the probe gives both revisions the same one, the
IsiXImaging rotation DCMView calls.

    python3 tests/test-dcmpix-geometry.py [REFERENCE_REVISION]

Once DCMPix itself is Swift, no revision of DCMPix.m links with this checkout's
Swift: the reference is then what the probe answered against the last
Objective-C class, kept for each configuration in
tests/fixtures/dcmpix-geometry-records.json (HOROS_RECORD_GOLDEN=1 on a checkout
of that class writes them).

HOROS_TEST_CONFIGURATION=Release compares the Release builds.
"""
from pathlib import Path
import json
import os
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tests'))
import roi_harness  # noqa: E402
from history_reference import before_text_removed, show  # noqa: E402

PIX = 'Horos/Sources/DCMPix.m'
# The records of the last Objective-C class, in tests/fixtures.
GOLDEN = 'dcmpix-geometry'
# What DCMPix.m defines while it still renders and converts coordinates itself.
OBJC_MARKER = '- (DCMPix*) renderWithRotation:(float) r scale:(float) scale xFlipped:(BOOL) xF yFlipped: (BOOL) yF backgroundOffset: (float) bgO'
# The Swift extension of DCMPix that took this part out of DCMPix.m.
MOVED = ('DCMPix+Geometry',)
SKIPPED = 2
configuration = roi_harness.configuration()

# The rotation ArbitraryRotate does in the application (DCMView), for both revisions.
ROTATION = r'''
import CoreGraphics
import IsiXImaging

@_cdecl("probeArbitraryRotate")
public func probeArbitraryRotate(_ px: Double, _ py: Double, _ pz: Double, _ theta: Double,
                                 _ rx: Double, _ ry: Double, _ rz: Double, _ out: UnsafeMutablePointer<Double>) {
    let q = PlaneGeometry.arbitraryRotate(SIMD3(px, py, pz), theta: theta, axis: SIMD3(rx, ry, rz))
    out[0] = q.x
    out[1] = q.y
    out[2] = q.z
}

/// Where a view of `width` x `height` draws the point (`x`, `y`) of an image of
/// square pixels at scale 1, from its upper left corner.
@_cdecl("probeImageToView")
public func probeImageToView(_ x: Double, _ y: Double, _ imageWidth: Int, _ imageHeight: Int, _ width: Double, _ height: Double,
                             _ panX: Double, _ panY: Double, _ rotation: Double, _ flips: Int32, _ out: UnsafeMutablePointer<Double>) {
    let viewport = ViewportState(scale: 1, origin: CGPoint(x: panX, y: panY), rotation: Float(rotation),
                                 xFlipped: flips & 1 != 0, yFlipped: flips & 2 != 0)
    let q = ViewTransform.imageToView(CGPoint(x: x, y: y), viewport: viewport, drawingSize: CGSize(width: width, height: height),
                                      image: .init(width: imageWidth, height: imageHeight, pixelRatio: 1), deg2rad: Double.pi / 180)
    out[0] = Double(q.x) + width / 2
    out[1] = Double(q.y) + height / 2
}
'''

PROBE = r'''
#import <Cocoa/Cocoa.h>
#import <Accelerate/Accelerate.h>
#import "DCMPix.h"

// Declared by no header of a revision that keeps them in DCMPix.m: without this,
// their float arguments would be passed as doubles.
@interface DCMPix (GeometryProbe)
- (void) orientationCorrected:(float*) correctedOrientation rotation:(float) rotation xFlipped: (BOOL) xFlipped yFlipped: (BOOL) yFlipped;
- (void) drawImage: (vImage_Buffer*) src inImage: (vImage_Buffer*) dst offset:(NSPoint) oo background:(float) b transparency: (BOOL) t;
- (void) drawImage: (vImage_Buffer*) src inImage: (vImage_Buffer*) dst offset:(NSPoint) oo background:(float) b;
@end

extern void probeArbitraryRotate( double px, double py, double pz, double theta, double rx, double ry, double rz, double *out);
extern void probeImageToView( double x, double y, long imageWidth, long imageHeight, double width, double height,
                              double panX, double panY, double rotation, int flips, double *out);

XYZ ArbitraryRotate( XYZ p, double theta, XYZ r)
{
    double o[ 3];
    probeArbitraryRotate( p.x, p.y, p.z, theta, r.x, r.y, r.z, o);
    XYZ q = { o[ 0], o[ 1], o[ 2]};
    return q;
}

static NSMutableArray *gRecords = nil;

static void record( NSString *name, id value) { [gRecords addObject: @{@"name": name, @"value": value ?: [NSNull null]}]; }
static NSString *hd( double v) { return [NSString stringWithFormat: @"%a", v]; }
static NSArray *fl( const float *f, int n) { NSMutableArray *a = [NSMutableArray array]; for( int i = 0; i < n; i++) [a addObject: hd( f[ i])]; return a; }
static NSArray *dl( const double *d, int n) { NSMutableArray *a = [NSMutableArray array]; for( int i = 0; i < n; i++) [a addObject: hd( d[ i])]; return a; }
static NSArray *pt( NSPoint p) { return @[hd( p.x), hd( p.y)]; }
static NSArray *rc( NSRect r) { return @[hd( r.origin.x), hd( r.origin.y), hd( r.size.width), hd( r.size.height)]; }

static NSString *hashOf( const void *bytes, long count)
{
    if( bytes == NULL) return @"none";
    unsigned long long h = 1469598103934665603ULL;
    const unsigned char *b = bytes;
    for( long i = 0; i < count; i++) { h ^= b[ i]; h *= 1099511628211ULL; }
    return [NSString stringWithFormat: @"%016llx", h];
}

static DCMPix *makePix( long w, long h, float sx, float sy, double ox, double oy, double oz, const double *cosines, float seed)
{
    float *data = malloc( w * h * sizeof( float));
    for( long i = 0; i < w * h; i++) data[ i] = seed + (float) ((i * 37 + (i / w) * 11) % 251) * 1.5f - 100.f;
    DCMPix *p = [[[DCMPix alloc] initWithData: data :32 :w :h :sx :sy :0 :0 :0] autorelease];
    free( data);
    double o[ 3] = { ox, oy, oz};
    [p setOriginDouble: o];
    if( cosines) [p setOrientationDouble: (double*) cosines];
    p.minValueOfSeries = -1024;
    p.srcFile = @"probe.dcm";    // -copyWithZone: copies both
    [p setValue: @"CT" forKey: @"modalityString"];
    return p;
}

static NSDictionary *pixState( DCMPix *p)
{
    if( p == nil) return (id) [NSNull null];
    double o[ 9], origin[ 3];
    [p orientationDouble: o];
    [p originDouble: origin];
    return @{@"size": @[@([p pwidth]), @([p pheight])], @"pixels": hashOf( [p fImage], [p pwidth] * [p pheight] * 4),
             @"orientation": dl( o, 9), @"origin": dl( origin, 3), @"spacing": @[hd( [p pixelSpacingX]), hd( [p pixelSpacingY])],
             @"ratio": hd( [p pixelRatio]), @"rgb": @([p isRGB])};
}

static const double kAxial[ 6] = { 1, 0, 0, 0, 1, 0};
static const double kCoronal[ 6] = { 1, 0, 0, 0, 0, -1};
static const double kSagittal[ 6] = { 0, 1, 0, 0, 0, -1};
static const double kOblique[ 6] = { 0.8660254, 0.5, 0.1, -0.4924038, 0.8528685, 0.17364818};
static const double kUnnormalised[ 6] = { 2, 0, 0, 0, 3, 0.5};

static NSArray *pixes( void)
{
    return @[makePix( 64, 48, 0.703125, 0.6640625, -120.25, 33.125, 17.5, kAxial, 0),
             makePix( 40, 30, 1, 1, 10, -20.5, 300.75, kCoronal, 7),
             makePix( 33, 21, 0.5, 0.8, -7.3, 0.1, -55.55, kSagittal, -3),
             makePix( 37, 23, 0.7, 0.9, 101.1, -77.7, 12.34, kOblique, 11),
             makePix( 25, 35, 1.25, 0.6, 0, 0, 0, kUnnormalised, 5),
             makePix( 20, 16, 0.9, 0.9, 3.3, 4.4, 5.5, NULL, 2)];
}

static void orientations( NSArray *list)
{
    int index = 0;
    for( DCMPix *p in list)
    {
        float f[ 9]; double d[ 9];
        [p orientation: f];
        [p orientationDouble: d];
        record( [NSString stringWithFormat: @"orientation-%d", index], @{@"float": fl( f, 9), @"double": dl( d, 9), @"3D": @([p is3DPlane])});
        index++;
    }
    DCMPix *p = makePix( 8, 8, 1, 1, 0, 0, 0, NULL, 0);
    float cosines[ 9] = { 0.6f, 0.8f, 0, -0.8f, 0.6f, 0.25f, 9, 9, 9};
    [p setOrientation: cosines];
    double d[ 9]; [p orientationDouble: d];
    record( @"set-orientation-float", dl( d, 9));
    NSMutableArray *same = [NSMutableArray array];
    DCMPix *near = makePix( 8, 8, 1, 1, 0, 0, 0, kOblique, 0);
    double nudged[ 6] = { 0.8660254 + 0.0004, 0.5, 0.1, -0.4924038, 0.8528685, 0.17364818};
    DCMPix *nudgedPix = makePix( 8, 8, 1, 1, 0, 0, 0, nudged, 0);
    double far[ 6] = { 0.8660254 + 0.01, 0.5, 0.1, -0.4924038, 0.8528685, 0.17364818};
    DCMPix *farPix = makePix( 8, 8, 1, 1, 0, 0, 0, far, 0);
    for( DCMPix *a in list) for( DCMPix *b in @[near, nudgedPix, farPix, list[ 0]]) [same addObject: @([a identicalOrientationTo: b])];
    record( @"identical-orientation", same);
}

// Where the centre of an image lies along its own rows and columns, in mm. The origin is the centre of
// the first pixel; an image without cosines is taken by its corner, at zero.
static NSPoint centreInPlane( DCMPix *p)
{
    NSPoint o = [DCMPix originCorrectedAccordingToOrientation: p];
    double half = [p is3DPlane] ? 0.5 : 0;
    return NSMakePoint( o.x + ([p pwidth] / 2. - half) * [p pixelSpacingX], o.y + ([p pheight] / 2. - half) * [p pixelSpacingY]);
}

// How far +originDeltaBetween:And: is from the way between the two centres, in pixels of `q`.
static NSNumber *shiftError( DCMPix *p, DCMPix *q)
{
    NSPoint d = [DCMPix originDeltaBetween: p And: q], a = centreInPlane( p), b = centreInPlane( q);
    return @(fmax( fabs( d.x - (a.x - b.x) / [q pixelSpacingX]), fabs( d.y - (a.y - b.y) / [q pixelSpacingY] * [q pixelRatio])));
}

static void coordinates( NSArray *list)
{
    float points[][ 2] = { {0, 0}, {10.5, 20.25}, {-3.7, 511.9}, {255.5, 0.125}, {1e4, -1e-3}, {31, 23}};
    double patient[][ 3] = { {0, 0, 0}, {1.5, -2.25, 17.5}, {-120.25, 33.125, 17.5}, {101.1, -77.7, 12.34}, {1e3, -1e3, 0.333}};
    int index = 0;
    for( DCMPix *p in list)
    {
        NSMutableArray *out = [NSMutableArray array];
        for( int i = 0; i < 6; i++)
        {
            float x = points[ i][ 0], y = points[ i][ 1];
            float a[ 3], b[ 3], c[ 3]; double da[ 3], db[ 3], dc[ 3];
            [p convertPixX: x pixY: y toDICOMCoords: a];
            [p convertPixX: x pixY: y toDICOMCoords: b pixelCenter: YES];
            [p convertPixX: x pixY: y toDICOMCoords: c pixelCenter: NO];
            [p convertPixDoubleX: x * 1.000001 pixY: y toDICOMCoords: da];
            [p convertPixDoubleX: x pixY: y * 0.999 toDICOMCoords: db pixelCenter: YES];
            [p convertPixDoubleX: x pixY: y toDICOMCoords: dc pixelCenter: NO];
            [out addObject: @[fl( a, 3), fl( b, 3), fl( c, 3), dl( da, 3), dl( db, 3), dl( dc, 3)]];
        }
        for( int i = 0; i < 5; i++)
        {
            float f[ 3] = { patient[ i][ 0], patient[ i][ 1], patient[ i][ 2]};
            float a[ 3], b[ 3], c[ 3]; double da[ 3], db[ 3], dc[ 3];
            [p convertDICOMCoords: f toSliceCoords: a];
            [p convertDICOMCoords: f toSliceCoords: b pixelCenter: YES];
            [p convertDICOMCoords: f toSliceCoords: c pixelCenter: NO];
            [p convertDICOMCoordsDouble: patient[ i] toSliceCoords: da];
            [p convertDICOMCoordsDouble: patient[ i] toSliceCoords: db pixelCenter: YES];
            [p convertDICOMCoordsDouble: patient[ i] toSliceCoords: dc pixelCenter: NO];
            [out addObject: @[fl( a, 3), fl( b, 3), fl( c, 3), dl( da, 3), dl( db, 3), dl( dc, 3)]];
        }
        float center[ 3];
        [p getSliceCenter3DCoords: center];
        [p getSliceCenter3DCoords: NULL];
        [out addObject: fl( center, 3)];
        [out addObject: pt( [DCMPix originCorrectedAccordingToOrientation: p])];
        [out addObject: rc( [p rectCoordinates])];
        NSMutableArray *deltas = [NSMutableArray array];
        for( DCMPix *q in list) [deltas addObject: pt( [DCMPix originDeltaBetween: p And: q])];
        [out addObject: deltas];
        record( [NSString stringWithFormat: @"coordinates-%d", index], out);
        index++;
    }
    NSMutableArray *shifts = [NSMutableArray array];
    for( DCMPix *p in list) for( DCMPix *q in list) [shifts addObject: shiftError( p, q)];
    record( @"origin-shifts", shifts);
    DCMPix *flat = makePix( 10, 10, 0, 0, 1, 2, 3, kAxial, 0);
    record( @"no-spacing", @[rc( [flat rectCoordinates]), pt( [DCMPix originDeltaBetween: flat And: list[ 0]]), pt( [DCMPix originDeltaBetween: list[ 0] And: flat])]);

    NSMutableArray *stack = [NSMutableArray array];
    for( int i = 0; i < 5; i++) [stack addObject: makePix( 16, 16, 0.8, 0.8, -6, -6, 2.5 * i - 1, kAxial, i)];
    [stack addObject: makePix( 16, 16, 0.8, 0.8, 0, 0, 3.7, kOblique, 9)];
    float targets[][ 3] = { {1, 2, 3.6}, {0, 0, -4}, {5, 5, 8.76}, {0, 0, 6.25}, {1, 1, 1.25}, {-2, 7, 3.7}};
    NSMutableArray *nearest = [NSMutableArray array];
    for( int i = 0; i < 6; i++)
    {
        float sc[ 3] = { 7, 7, 7};
        int n = [DCMPix nearestSliceInPixelList: stack withDICOMCoords: targets[ i] sliceCoords: sc];
        [nearest addObject: @[@(n), fl( sc, 3)]];
    }
    float sc[ 3] = { 7, 7, 7};
    [nearest addObject: @[@([DCMPix nearestSliceInPixelList: @[] withDICOMCoords: targets[ 0] sliceCoords: sc]), fl( sc, 3)]];
    record( @"nearest-slice", nearest);

    NSMutableArray *rotated = [NSMutableArray array];
    NSPoint centers[] = { {0, 0}, {12.5, -3.25}, {256, 256}};
    NSPoint ps[] = { {0, 0}, {1, 0}, {10.75, -20.5}, {-300.125, 77.3}};
    float angles[] = { 0, 0.5f, -1.0471976f, 3.14159265f, 7.5f, 1.5707964f};
    for( int c = 0; c < 3; c++) for( int p = 0; p < 4; p++) for( int a = 0; a < 6; a++)
        [rotated addObject: pt( [DCMPix rotatePoint: ps[ p] aroundPoint: centers[ c] angle: angles[ a]])];
    record( @"rotate-point", rotated);
}

static const float kRotations[] = { 0, 90, 45, -30, 180, 270, 12.5};
static const float kScales[] = { 1, 0.75, 1.6};

// How far the centre of a rendering lies from the centre of its source, in pixels of the source.
static NSNumber *centreShift( DCMPix *source, DCMPix *render)
{
    if( render == nil) return @(1e9);
    double a[ 3], b[ 3];
    [source convertPixDoubleX: ([source pwidth] - 1) / 2. pixY: ([source pheight] - 1) / 2. toDICOMCoords: a pixelCenter: NO];
    [render convertPixDoubleX: ([render pwidth] - 1) / 2. pixY: ([render pheight] - 1) / 2. toDICOMCoords: b pixelCenter: NO];
    return @(sqrt( (a[ 0] - b[ 0]) * (a[ 0] - b[ 0]) + (a[ 1] - b[ 1]) * (a[ 1] - b[ 1]) + (a[ 2] - b[ 2]) * (a[ 2] - b[ 2])) / [source pixelSpacingX]);
}

// Whether a rendering holds the values of its source and no other: moved, not interpolated.
static NSNumber *sameValues( DCMPix *source, DCMPix *render)
{
    long n = [source pwidth] * [source pheight];
    if( render == nil || [render pwidth] * [render pheight] != n) return @NO;
    float *a = malloc( n * sizeof( float)), *b = malloc( n * sizeof( float));
    memcpy( a, [source fImage], n * sizeof( float));
    memcpy( b, [render fImage], n * sizeof( float));
    vDSP_vsort( a, n, 1);
    vDSP_vsort( b, n, 1);
    BOOL same = memcmp( a, b, n * sizeof( float)) == 0;
    free( a);
    free( b);
    return @(same);
}

// The pan that shows an image mirrored one way and turned by `degrees` where the Objective-C put it with
// `pan`: it mirrored the pan before turning it, and a view does so after.
static NSPoint formerPan( NSPoint pan, float degrees)
{
    return [DCMPix rotatePoint: pan aroundPoint: NSZeroPoint angle: 2 * degrees * (float) M_PI / 180];
}

static long pixelsOf( DCMPix *p, float value)
{
    long n = 0;
    for( long i = 0; i < [p pwidth] * [p pheight]; i++) if( [p fImage][ i] == value) n++;
    return n;
}

// The column and the row of the first pixel of `value` in `p`, or -1000 where it has none.
static NSPoint firstPixelOf( DCMPix *p, float value)
{
    const long width = [p pwidth];
    for( long i = 0; i < width * [p pheight]; i++) if( [p fImage][ i] == value) return NSMakePoint( i % width, i / width);
    return NSMakePoint( -1000, -1000);
}

// Four squares of 5 x 5 pixels, each of a value of its own, in an image that a view smaller than it shows
// mirrored, turned and panned: what -renderInRectSize:... gives without them where the view draws them, by
// turn and mirrors, and whether some were in the view and some out of it. They are there to the half pixel
// that an odd number of rows or columns leaves around the centre, and in the crop at the same place of the
// image, which begins where the view first shows it.
static NSArray *misplacedMarkers( void)
{
    const long w = 81, h = 61, corners[ 4][ 2] = { {4, 4}, {70, 8}, {10, 50}, {44, 34}};
    const NSSize view = NSMakeSize( 70, 50);
    const NSPoint pan = NSMakePoint( 21, -13);
    float *data = calloc( w * h, sizeof( float));
    for( int m = 0; m < 4; m++) for( long y = 0; y < 5; y++) for( long x = 0; x < 5; x++)
        data[ (corners[ m][ 1] + y) * w + corners[ m][ 0] + x] = 100 * (m + 1);
    DCMPix *image = [[[DCMPix alloc] initWithData: data :32 :w :h :1 :1 :0 :0 :0] autorelease];
    free( data);
    image.minValueOfSeries = 0;
    image.srcFile = @"probe.dcm";
    [image setValue: @"CR" forKey: @"modalityString"];

    NSMutableArray *wrong = [NSMutableArray array];
    long inside = 0, outside = 0;
    for( int turn = 0; turn < 360; turn += 90) for( int f = 0; f < 4; f++)
    {
        DCMPix *whole = [image renderInRectSize: view atPosition: pan rotation: turn scale: 1 xFlipped: f & 1 yFlipped: f & 2 smartCrop: NO];
        DCMPix *cut = [image renderInRectSize: view atPosition: pan rotation: turn scale: 1 xFlipped: f & 1 yFlipped: f & 2 smartCrop: YES];
        double first[ 2], last[ 2];
        probeImageToView( 0, 0, w, h, view.width, view.height, pan.x, pan.y, turn, f, first);
        probeImageToView( w, h, w, h, view.width, view.height, pan.x, pan.y, turn, f, last);
        const double left = fmax( 0, fmin( first[ 0], last[ 0])), top = fmax( 0, fmin( first[ 1], last[ 1]));
        for( int m = 0; m < 4; m++)
        {
            double q[ 2];
            probeImageToView( corners[ m][ 0] + 2.5, corners[ m][ 1] + 2.5, w, h, view.width, view.height, pan.x, pan.y, turn, f, q);
            const float value = 100 * (m + 1);
            const long x = floor( q[ 0]), y = floor( q[ 1]), shown = pixelsOf( whole, value);
            BOOL right = whole != nil && cut != nil && [whole pwidth] == 70 && [whole pheight] == 50 && pixelsOf( cut, value) == shown;
            if( x >= 4 && y >= 4 && x < 66 && y < 46)
            {
                const NSPoint a = firstPixelOf( whole, value), b = firstPixelOf( cut, value);
                inside++;
                right = right && shown == 25 && fabs( a.x - (q[ 0] - 2.5)) < 0.51 && fabs( a.y - (q[ 1] - 2.5)) < 0.51
                    && fabs( a.x - b.x - left) < 0.51 && fabs( a.y - b.y - top) < 0.51;
            }
            else if( x < -4 || y < -4 || x >= 74 || y >= 54) { outside++; right = right && shown == 0; }
            if( !right) [wrong addObject: [NSString stringWithFormat: @"%d degrees, mirrors %d, marker %d", turn, f, m]];
        }
    }
    return @[wrong, @(inside > 16 && outside > 0)];
}

static void rendering( NSArray *list)
{
    DCMPix *oblique = list[ 3], *axial = list[ 0], *square = list[ 1];
    for( DCMPix *p in @[axial, oblique])
    {
        NSMutableArray *corrected = [NSMutableArray array], *useful = [NSMutableArray array];
        for( int r = 0; r < 7; r++) for( int f = 0; f < 4; f++)
        {
            float o[ 9];
            [p orientationCorrected: o rotation: kRotations[ r] + 3.3f * f xFlipped: f & 1 yFlipped: f & 2];
            [corrected addObject: fl( o, 9)];
            for( int s = 0; s < 3; s++)
                [useful addObject: rc( [p usefulRectWithRotation: kRotations[ r] scale: kScales[ s] xFlipped: f & 1 yFlipped: f & 2])];
        }
        record( [NSString stringWithFormat: @"orientation-corrected-%ld", [p pwidth]], corrected);
        record( [NSString stringWithFormat: @"useful-rect-%ld", [p pwidth]], useful);
    }

    NSMutableArray *renders = [NSMutableArray array];
    for( int r = 0; r < 7; r++) for( int s = 0; s < 3; s++) for( int f = 0; f < 4; f++)
        [renders addObject: pixState( [oblique renderWithRotation: kRotations[ r] scale: kScales[ s] xFlipped: f & 1 yFlipped: f & 2])];
    record( @"render", renders);
    NSMutableArray *squareCentres = [NSMutableArray array], *tallCentres = [NSMutableArray array], *moved = [NSMutableArray array];
    for( int r = 0; r < 7; r++) for( int f = 0; f < 4; f++)
    {
        DCMPix *turned = [square renderWithRotation: kRotations[ r] scale: 1 xFlipped: f & 1 yFlipped: f & 2];
        [squareCentres addObject: centreShift( square, turned)];
        [tallCentres addObject: centreShift( axial, [axial renderWithRotation: kRotations[ r] scale: 1 xFlipped: f & 1 yFlipped: f & 2])];
        if( fmodf( kRotations[ r], 90) == 0) [moved addObject: sameValues( square, turned)];
    }
    record( @"render-centres", @[squareCentres, tallCentres]);
    record( @"render-quarter-values", moved);
    record( @"render-background", @[pixState( [oblique renderWithRotation: 30 scale: 1.2 xFlipped: NO yFlipped: YES backgroundOffset: 0]),
                                    pixState( [oblique renderWithRotation: 90 scale: 1 xFlipped: YES yFlipped: NO backgroundOffset: 55.5])]);

    DCMPix *shuttered = makePix( 37, 23, 0.7, 0.9, 101.1, -77.7, 12.34, kOblique, 11);
    shuttered.shutterEnabled = YES;
    shuttered.shutterRect = NSMakeRect( 3.4, -2.2, 20.6, 30.7);
    NSDictionary *shutterRender = pixState( [shuttered renderWithRotation: 45 scale: 1.1 xFlipped: YES yFlipped: NO]);
    record( @"render-shutter", @[shutterRender, rc( shuttered.shutterRect)]);

    float rgbData[ 4 * 4];
    memset( rgbData, 0, sizeof rgbData);
    DCMPix *rgb = [[[DCMPix alloc] initWithData: rgbData :8 :4 :4 :1 :1 :0 :0 :0] autorelease];
    rgb.srcFile = @"probe.dcm";
    [rgb setValue: @"CT" forKey: @"modalityString"];
    record( @"render-rgb", @[@([rgb renderWithRotation: 10 scale: 1 xFlipped: NO yFlipped: NO] == nil),
                             @([rgb renderInRectSize: NSMakeSize( 8, 8) atPosition: NSZeroPoint rotation: 0 scale: 1 xFlipped: NO yFlipped: NO] == nil),
                             @([rgb renderNSImageInRectSize: NSMakeSize( 8, 8) atPosition: NSZeroPoint rotation: 0 scale: 1 xFlipped: NO yFlipped: NO] == nil),
                             @([axial mergeWithDCMPix: rgb offset: NSZeroPoint] == nil), @([rgb mergeWithDCMPix: axial offset: NSZeroPoint] == nil),
                             @([axial mergeWithDCMPix: nil offset: NSZeroPoint] == nil)]);

    NSMutableArray *inRect = [NSMutableArray array];
    NSSize sizes[] = { {64, 48}, {20, 10}};
    NSPoint positions[] = { {0, 0}, {5.5, -3.2}};
    for( int z = 0; z < 2; z++) for( int q = 0; q < 2; q++) for( int r = 0; r < 2; r++) for( int f = 0; f < 2; f++) for( int c = 0; c < 2; c++)
        [inRect addObject: pixState( [oblique renderInRectSize: sizes[ z] atPosition: f ? formerPan( positions[ q], r * 30) : positions[ q]
                                                     rotation: r * 30 scale: 1 + 0.3 * r
                                                     xFlipped: f yFlipped: NO smartCrop: c])];
    [inRect addObject: pixState( [oblique renderInRectSize: NSMakeSize( 50, 40) atPosition: formerPan( NSMakePoint( 2, 3), 15) rotation: 15 scale: 0.9 xFlipped: NO yFlipped: YES])];
    record( @"render-in-rect", inRect);
    record( @"render-in-rect-markers", misplacedMarkers());

    NSImage *image = [oblique renderNSImageInRectSize: NSMakeSize( 50, 40) atPosition: formerPan( NSMakePoint( 2, 3), 15) rotation: 15 scale: 0.9 xFlipped: NO yFlipped: YES];
    NSBitmapImageRep *bitmap = (NSBitmapImageRep*) [[image representations] firstObject];
    record( @"render-image", @[@([image size].width), @([image size].height), NSStringFromClass( [bitmap class]) ?: @"",
                               [bitmap isKindOfClass: [NSBitmapImageRep class]] ? hashOf( [bitmap bitmapData], [bitmap bytesPerRow] * [bitmap pixelsHigh]) : @""]);

    DCMPix *base = makePix( 40, 30, 0.8, 0.8, -10, 5, 2, kAxial, 0);
    DCMPix *other = makePix( 25, 35, 0.8, 0.8, -3, 8, 2, kAxial, 40);
    DCMPix *otherWindow = makePix( 25, 35, 0.8, 0.8, -3, 8, 2, kAxial, 40);
    [base changeWLWW: 40 :400];
    [other changeWLWW: 40 :400];
    [otherWindow changeWLWW: 100 :1000];
    NSMutableArray *merged = [NSMutableArray array];
    NSPoint offsets[] = { {0, 0}, {7.6, -4.2}, {-30, 50}, {3, 3}};
    for( int i = 0; i < 4; i++)
    {
        [merged addObject: pixState( [base mergeWithDCMPix: other offset: offsets[ i]])];
        [merged addObject: pixState( [base mergeWithDCMPix: otherWindow offset: offsets[ i]])];
    }
    record( @"merge", merged);
    // The values of the second image in the window of the first, by hand.
    DCMPix *inBaseWindow = makePix( 25, 35, 0.8, 0.8, -3, 8, 2, kAxial, 40);
    [inBaseWindow changeWLWW: 40 :400];
    for( int i = 0; i < 25 * 35; i++) [inBaseWindow fImage][ i] = ([otherWindow fImage][ i] - 100) * 400 / 1000 + 40;
    NSMutableArray *windows = [NSMutableArray array];
    for( int i = 0; i < 4; i++)
    {
        DCMPix *made = [base mergeWithDCMPix: otherWindow offset: offsets[ i]], *wanted = [base mergeWithDCMPix: inBaseWindow offset: offsets[ i]];
        BOOL sameSize = made != nil && [made pwidth] == [wanted pwidth] && [made pheight] == [wanted pheight];
        float worst = sameSize ? 0 : INFINITY;
        for( long k = 0; sameSize && k < [made pwidth] * [made pheight]; k++) worst = fmaxf( worst, fabsf( [made fImage][ k] - [wanted fImage][ k]));
        [windows addObject: @[@(sameSize && worst < 0.001), @([made wl]), @([made ww])]];
    }
    record( @"merge-windows", windows);

    NSMutableArray *drawn = [NSMutableArray array];
    float srcData[ 8 * 6], dstData[ 20 * 15];
    for( int i = 0; i < 48; i++) srcData[ i] = (i % 3 == 0) ? 2000.5f + i : -50.25f + i;
    NSPoint origins[] = { {-3, -2}, {5, 4}, {15, 12}, {30, 30}, {-20, 3}, {2.9, 1.7}};
    for( int o = 0; o < 6; o++) for( int t = 0; t < 2; t++)
    {
        for( int i = 0; i < 300; i++) dstData[ i] = 0.5f * i - 7;
        vImage_Buffer src = { srcData, 6, 8, 8 * 4}, dst = { dstData, 15, 20, 20 * 4};
        [base drawImage: &src inImage: &dst offset: origins[ o] background: 1000.25f transparency: t];
        [drawn addObject: hashOf( dstData, sizeof dstData)];
    }
    for( int i = 0; i < 300; i++) dstData[ i] = 1;
    vImage_Buffer src = { srcData, 6, 8, 8 * 4}, dst = { dstData, 15, 20, 20 * 4};
    [base drawImage: &src inImage: &dst offset: NSMakePoint( 4, 4) background: -3];
    [drawn addObject: hashOf( dstData, sizeof dstData)];
    record( @"draw-image", drawn);
}

int main( int argc, const char *argv[])
{
    @autoreleasepool
    {
        if( argc > 1 && strcmp( argv[ 1], "--probe-link") == 0) return 0;
        [NSApplication sharedApplication];
        gRecords = [[NSMutableArray alloc] init];
        NSArray *list = pixes();
        orientations( list);
        coordinates( list);
        rendering( list);
        for( NSDictionary *r in gRecords)
        {
            NSData *json = [NSJSONSerialization dataWithJSONObject: r options: NSJSONWritingSortedKeys error: nil];
            printf( "%s\n", [[[[NSString alloc] initWithData: json encoding: NSUTF8StringEncoding] autorelease] UTF8String]);
        }
        fflush( stdout);
    }
    return 0;
}
'''


def run(harness):
    try:
        done = subprocess.run([str(harness)], capture_output=True, text=True, timeout=60)
    except subprocess.TimeoutExpired:
        raise RuntimeError('the probe did not finish in 60 s')
    if done.returncode:
        raise RuntimeError(f'the probe ended with {done.returncode}:\n{done.stderr[-3000:]}')
    records = {}
    for line in done.stdout.splitlines():
        record = json.loads(line)
        records[record['name']] = record['value']
    return records


def build(revision, folder):
    rotation = folder.parent / 'rotation.swift'
    rotation.write_text(ROTATION)
    if revision == roi_harness.WORKTREE:
        return roi_harness.build(revision, folder, PROBE, config=configuration, extra_swift=(str(rotation),))
    # The revision's DCMPix.m already calls the Swift that left it before this
    # part did; it gets this checkout's, without the extension that took this.
    keep = [name for name in roi_harness.swift_dcmpix_files() if name not in MOVED]
    return roi_harness.build(revision, folder, PROBE, config=configuration, extra_swift=(str(rotation),), dcmpix_swift=keep)


# The shift between the centres of two images. The Objective-C took the origin
# to the corner of the first pixel along the patient's x and y, and not along
# the image's rows and columns: images of different pixel sizes, prone, coronal
# or sagittal, were shifted by up to half the difference of the pixels. The
# shifts between the axial image and the one without cosines are still its own;
# the others are checked against the centres.
SHIFTS = 'origin-shifts'
KEPT_SHIFTS = (0, 5)    # of the probe's images: the axial one and the one without cosines


def without_corrected_shifts(name, value):
    if not name.startswith('coordinates-') or not isinstance(value, list):
        return value
    kept = KEPT_SHIFTS if int(name.split('-')[1]) in KEPT_SHIFTS else ()
    return value[:-1] + [[shift if i in kept else None for i, shift in enumerate(value[-1])]]


# Two things a rendering gives are not the Objective-C's, are left out of the
# comparison with its records and are checked on their own.
#
# Its origin. The Objective-C turned the corner of the turned image around half
# the image's size and read the result as a pixel index, which counts centres:
# a quarter turn gave the position of a pixel one pixel outside the image, and
# the rows of an image whose pixels are not square were not brought back to its
# own. The origin is now the position of the centre of the rendering's first
# pixel, checked by where it puts the centre of the rendering.
#
# The pixels of a whole number of quarter turns. The Objective-C resampled them
# as it does any turn; they are now the source's values, moved.
RENDERS = ('render', 'render-background', 'render-shutter', 'render-in-rect')
CENTRES, MOVED = 'render-centres', 'render-quarter-values'
# The merge of images in different windows, every other one of the merges. The
# Objective-C brought the first image to the window of the second with the wrong
# arithmetic, and only when the levels differed, and kept its window.
MERGES, WINDOWS = 'merge', 'merge-windows'
# Where an image mirrored, turned and panned goes in a rectangle.
MARKERS = 'render-in-rect-markers'
ROTATIONS = (0, 90, 45, -30, 180, 270, 12.5)


def quarter_turns(name, count):
    """The renderings of `name` the probe made with a whole number of quarter turns, by index."""
    if name == 'render':             # rotation, scale, flips
        return {i for i in range(count) if ROTATIONS[i // 12] % 90 == 0}
    if name == 'render-background':  # 30 and 90 degrees
        return {1}
    if name == 'render-in-rect':     # size, position, rotation (0 or 30), flip, crop; then one of 15 degrees
        return {i for i in range(min(count, 32)) if (i // 4) % 2 == 0}
    return set()


def without(value, key):
    if isinstance(value, dict):
        return {name: without(item, key) for name, item in value.items() if name != key}
    if isinstance(value, list):
        return [without(item, key) for item in value]
    return value


def comparable(records):
    out = {}
    for name, value in records.items():
        if name in (CENTRES, MOVED, SHIFTS, WINDOWS, MARKERS):
            continue
        if name == MERGES:
            value = value[::2]
        value = without_corrected_shifts(name, value)
        if name in RENDERS and isinstance(value, list):
            value = without(value, 'origin')
            exact = quarter_turns(name, len(value))
            value = [without(item, 'pixels') if i in exact else item for i, item in enumerate(value)]
        out[name] = value
    return out


def check_renderings(records, failures):
    """The centre of a rendering at its own scale is the centre of its source; a quarter turn moves the values."""
    square, tall = records.get(CENTRES) or ([], [])
    if len(square) != 28 or len(tall) != 28:
        failures.append('the centres of the renderings were not recorded')
        return
    # Square pixels: exactly, but for single precision. Pixels that are not
    # square are drawn into a whole number of rows, which the size of a pixel
    # the rendering states does not follow: less than half a pixel.
    for name, shifts, limit in (('square', square, 0.01), ('not square', tall, 0.5)):
        worst = max(shifts)
        if worst >= limit:
            failures.append(f'a rendering of an image with {name} pixels has its centre {worst:.3f} pixels from its source\'s '
                            f'(rendering {shifts.index(worst)}): its origin is not its first pixel\'s')
    moved = records.get(MOVED) or []
    if len(moved) != 16 or not all(moved):
        failures.append(f'a mirror or a quarter turn at its own scale did not keep the values of its source: {moved}')


def check_merged_windows(records, failures):
    """The second image has the values of the first one's window, which the merged image keeps."""
    merges = records.get(WINDOWS)
    if merges != [[True, 40, 400]] * 4:
        failures.append(f'two images in different windows were not merged in the window of the first: {merges}')


def check_markers(records, failures):
    """An image rendered into a rectangle has its marks where a view of that size draws them, and the crop loses none."""
    wrong, exercised = records.get(MARKERS) or (['not recorded'], False)
    if wrong or not exercised:
        failures.append(f'marks of a mirrored, turned and panned image are not where the view shows them: {wrong or "none was in or out of the view"}')


def check_shifts(records, failures):
    """The shift between two images is the way between their centres, whatever their planes."""
    shifts = records.get(SHIFTS) or []
    if len(shifts) != 36:
        failures.append('the shifts between the images were not recorded')
    elif max(shifts) >= 1e-6:
        worst = shifts.index(max(shifts))
        failures.append(f'the shift from image {worst % 6} to image {worst // 6} is {max(shifts):.3f} pixels from the way between their centres')


def check_expectations(records, failures):
    """What the records must show whatever the revision: each part did its work."""
    renders = records.get('render', [])
    if len({str(r) for r in renders}) < len(renders) // 2:
        failures.append('the renders are mostly the same: the rotation, scale or flips had no effect')
    if records.get('identical-orientation', [None])[:3] == [True, True, True]:
        failures.append('an orientation 0.01 away is taken as identical')
    if not records.get('merge') or records['merge'][0] is None:
        failures.append('the merge made nothing')


def main():
    swift_class = not roi_harness.objc_class()
    current_text = '' if swift_class else (ROOT / PIX).read_bytes().decode('latin1')
    delegates = OBJC_MARKER not in current_text
    if swift_class:
        # No revision of DCMPix.m links with the Swift class: the reference is
        # what this test recorded against the last Objective-C class.
        reference = None
    elif len(sys.argv) > 1:
        reference = sys.argv[1]
    elif not delegates:
        reference = 'HEAD'
    elif OBJC_MARKER in show('HEAD', PIX).decode('latin1'):
        reference = 'HEAD'
    else:
        reference = before_text_removed(PIX, OBJC_MARKER)
    if reference is None and not swift_class:
        print('skipped: no revision of DCMPix.m in this history renders in Objective-C', file=sys.stderr)
        sys.exit(SKIPPED)

    failures = []
    outputs = {}
    with tempfile.TemporaryDirectory(prefix='horos-dcmpix-geometry-') as tmp:
        tmp = Path(tmp)
        for label, revision in ((('reference', reference),) if reference else ()) + (('current', roi_harness.WORKTREE),):
            (tmp / label).mkdir()
            try:
                harness = build(revision, tmp / label / 'harness')
            except LookupError as error:
                print('skipped: %s' % error, file=sys.stderr)
                sys.exit(SKIPPED)
            except (subprocess.CalledProcessError, RuntimeError) as error:
                print(f'FAIL: the {label} harness ({revision}) did not build: {str(error)[-4000:]}')
                sys.exit(1)
            try:
                outputs[label] = run(harness)
            except RuntimeError as error:
                print(f'FAIL: {label}: {error}')
                sys.exit(1)
        if os.environ.get('HOROS_GEOMETRY_RECORDS'):
            Path(os.environ['HOROS_GEOMETRY_RECORDS']).write_text(json.dumps(outputs, indent=1, sort_keys=True))

    current = outputs['current']
    against = reference[:12] if reference else 'the records of the last Objective-C class'
    try:
        previous = outputs['reference'] if reference else roi_harness.golden(GOLDEN, configuration)
    except LookupError as error:
        print(f'FAIL: {error}')
        sys.exit(1)
    check_expectations(current, failures)
    check_renderings(current, failures)
    check_merged_windows(current, failures)
    check_shifts(current, failures)
    check_markers(current, failures)
    for problem in roi_harness.diff(comparable(previous), comparable(current)):
        failures.append('differs from the reference: ' + problem)
    for failure in failures:
        print('FAIL:', failure)
    if failures:
        sys.exit(1)
    if roi_harness.recording_golden():
        roi_harness.golden(GOLDEN, configuration, current)
    print(f'PASS: {len(current)} records (orientation, coordinates, nearest slice, origins, rotations, renders, merges, '
          f'blits) identical to {against} in {configuration}')


if __name__ == '__main__':
    main()
