#!/usr/bin/env python3
"""Exercise the actual Camera/Point3D/N3Geometry plist codec.

The time of a 4D series and the shift of the view a camera was captured with
are in the file as the rest is, and are 0 when a file of an earlier version
does not have them.

Camera and Point3D are Swift: they are compiled with ASan and the
check reaches them through their compatibility headers and the generated
interface.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from sources import is_swift, source_path  # noqa: E402
import n3_geometry_harness as harness  # noqa: E402

root = Path(__file__).resolve().parents[1]
assert is_swift("Camera") and is_swift("Point3D"), "Camera and Point3D are expected in Swift"
main = r'''
#import "Camera.h"
#include <math.h>
static int failures = 0;
#define CHECK(c, m) do { if (!(c)) { fprintf(stderr, "FAIL: %s\n", m); failures++; } } while (0)

static BOOL samePlane(N3Plane a, N3Plane b) {
    return N3VectorDistance(a.point, b.point) < 1e-12 &&
           N3VectorDistance(a.normal, b.normal) < 1e-12;
}

int main(void) { @autoreleasepool {
    Camera *original = [[[Camera alloc] init] autorelease];
    original.position = [Point3D pointWithX:12.25 y:-19.5 z:450.75];
    original.focalPoint = [Point3D pointWithX:1.5 y:2.25 z:3.75];
    original.viewUp = [Point3D pointWithX:0 y:0 z:1];
    original.clippingRangeNear = 2.25;
    original.clippingRangeFar = 512.5;
    original.viewAngle = 30;
    original.eyeAngle = 2;
    original.parallelScale = 74.25;
    original.wl = -40.25;
    original.ww = 350.5;
    original.fusionPercentage = 63.75;
    original.movieIndexIn4D = 8;
    original.windowCenterX = -0.125;
    original.windowCenterY = 0.375;
    N3Vector normals[6] = {{.6,.8,0}, {-.6,-.8,0}, {-.8,.6,0},
                           {.8,-.6,0}, {0,0,1}, {0,0,-1}};
    N3Plane expected[6];
    NSMutableDictionary *independent = [NSMutableDictionary dictionary];
    CHECK(original.croppingPlanes.count == 6, "default plane count");
    for (int i=0; i<6; ++i) {
        CHECK(samePlane([original.croppingPlanes[i] N3PlaneValue], N3PlaneInvalid),
              "default plane must be invalid");
        expected[i] = N3PlaneMake(N3VectorMake(-11.5+i*7.25, 23.125-i, 5.25+i*2), normals[i]);
        original.croppingPlanes[i] = [NSValue valueWithN3Plane:expected[i]];
        independent[[NSString stringWithFormat:@"croppingPlanes %d", i]] =
            [(id)N3PlaneCreateDictionaryRepresentation(expected[i]) autorelease];
    }
    NSDictionary *exported = [original exportToXML];
    NSUInteger planeKeys = 0;
    for (NSString *key in exported) if ([key hasPrefix:@"croppingPlanes "]) ++planeKeys;
    CHECK(planeKeys == 6, "export must contain six distinct plane keys");
    for (int i=0; i<6; ++i) {
        NSString *key = [NSString stringWithFormat:@"croppingPlanes %d", i];
        CHECK([exported[key] isEqual:independent[key]], "exported plane order/value");
    }

    // Independently populated input catches the loader even if the exporter is broken.
    Camera *loaded = [[[Camera alloc] initWithDictionary:independent] autorelease];
    CHECK(loaded.croppingPlanes.count == 6, "loader must initialize its plane collection");
    if (loaded.croppingPlanes.count == 6) for (int i=0; i<6; ++i)
        CHECK(samePlane([loaded.croppingPlanes[i] N3PlaneValue], expected[i]), "loaded plane");

    // The real flythrough wire format is a plist array under Step Cameras.
    NSDictionary *wire = @{@"Step Cameras": @[exported, exported]};
    NSError *error = nil;
    NSData *xml = [NSPropertyListSerialization dataWithPropertyList:wire
        format:NSPropertyListXMLFormat_v1_0 options:0 error:&error];
    CHECK(xml != nil && error == nil, "serialize flythrough XML plist");
    NSDictionary *decoded = [NSPropertyListSerialization propertyListWithData:xml
        options:NSPropertyListImmutable format:NULL error:&error];
    CHECK([decoded[@"Step Cameras"] count] == 2, "decode two keyframes");
    for (NSDictionary *step in decoded[@"Step Cameras"]) {
        Camera *roundtrip = [[[Camera alloc] initWithDictionary:step] autorelease];
        CHECK([[roundtrip exportToXML] isEqual:exported], "all supported camera fields round-trip");
        CHECK(roundtrip.movieIndexIn4D == 8, "the time of the 4D series is lost");
        CHECK(roundtrip.windowCenterX == -0.125f && roundtrip.windowCenterY == 0.375f, "the shift of the view is lost");
    }

    // A step of an earlier version has none of the three: the first time, a centred view, the rest as it was.
    NSMutableDictionary *former = [NSMutableDictionary dictionaryWithDictionary:exported];
    [former removeObjectsForKeys:@[@"movieIndexIn4D", @"windowCenterX", @"windowCenterY"]];
    CHECK(former.count == 17, "the keys of an earlier version");
    Camera *earlier = [[[Camera alloc] initWithDictionary:former] autorelease];
    CHECK(earlier.movieIndexIn4D == 0 && earlier.windowCenterX == 0 && earlier.windowCenterY == 0, "defaults of an earlier version");
    CHECK(earlier.fusionPercentage == 63.75f && earlier.position.z == 450.75f, "the rest of an earlier version");

    // Old exports only kept the last plane in key 0; missing planes stay invalid.
    NSDictionary *legacy = @{@"croppingPlanes 0": independent[@"croppingPlanes 5"]};
    Camera *old = [[[Camera alloc] initWithDictionary:legacy] autorelease];
    CHECK(old.croppingPlanes.count == 6, "legacy collection must have six slots");
    if (old.croppingPlanes.count == 6) {
        CHECK(samePlane([old.croppingPlanes[0] N3PlaneValue], expected[5]), "retain legacy key as stored");
        for (int i=1; i<6; ++i)
            CHECK(samePlane([old.croppingPlanes[i] N3PlaneValue], N3PlaneInvalid), "do not invent missing planes");
    }
    for (NSDictionary *partial in @[@{}, @{@"croppingPlanes 2": @{}},
                                   @{@"croppingPlanes 4": @"invalid"}]) {
        Camera *empty = [[[Camera alloc] initWithDictionary:partial] autorelease];
        CHECK(empty.croppingPlanes.count == 6, "empty/incomplete input slots");
        for (NSValue *v in empty.croppingPlanes)
            CHECK(samePlane(v.N3PlaneValue, N3PlaneInvalid), "incomplete plane is invalid");
    }
    if (!failures) puts("PASS: six ordered planes, independent loader, two-keyframe plist round-trip with the 4D time and the shift of the view, legacy defaults");
    return failures ? 1 : 0;
} }
'''

with tempfile.TemporaryDirectory(prefix="horos-camera-roundtrip-") as temp:
    folder = Path(temp)
    (folder / "main.m").write_text(main)
    (folder / "bridging.h").write_text('#define HOROS_BRIDGING_HEADER 1\n#import <Cocoa/Cocoa.h>\n#import "Camera.h"\n')
    executable = folder / "test"
    subprocess.run([
        "xcrun", "swiftc", "-module-name", "Horos", "-parse-as-library", "-wmo", "-sanitize=address", "-g",
        "-import-objc-header", str(folder / "bridging.h"),
        "-Xcc", "-I" + str(root / "Horos/Sources"), "-Xcc", "-I" + str(root / "Nitrogen/Sources"),
        "-emit-objc-header-path", str(folder / "Horos-Swift.h"),
        "-c", str(source_path("Camera")), str(source_path("Point3D")), "-o", str(folder / "camera.o"),
    ], check=True)
    harness.build(folder / "n3")
    objects = harness.libraries(folder / "n3")
    for source in (folder / "main.m",):
        obj = folder / (source.stem + ".o")
        subprocess.run([
            "xcrun", "clang", "-fno-objc-arc", "-fsanitize=address", "-g",
            "-Wno-deprecated-declarations", "-include", "Cocoa/Cocoa.h",
            "-I", str(folder), "-I", str(root / "Horos/Sources"), "-I", str(root / "Nitrogen/Sources"),
            "-c", str(source), "-o", str(obj),
        ], check=True)
        objects.append(str(obj))
    subprocess.run([
        "xcrun", "swiftc", "-sanitize=address", str(folder / "camera.o"), *objects,
        "-framework", "Cocoa", "-framework", "QuartzCore", "-framework", "Accelerate",
        "-o", str(executable),
    ], check=True)
    subprocess.run([str(executable)], check=True)
