#!/usr/bin/env python3
"""Copy synthetic volume slices through the app's DCMPix and render each shutter."""
from pathlib import Path
import subprocess
import sys
import tempfile

import roi_harness


PROBE = roi_harness.PIX_IVARS + r'''
#import <Cocoa/Cocoa.h>
#import "DCMPix.h"

#define CHECK(test) do { if (!(test)) { fprintf(stderr, "FAIL at line %d: %s\n", __LINE__, #test); exit(1); } } while (0)
enum { side = 64, count = side * side, black = 9 };
enum Shape { circle, triangle, rectangle };

static DCMPix *slice(float *volume)
{
    for (int i = 0; i < count; i++) volume[i] = 110 + i % 100;
    return [[DCMPix alloc] initWithData:volume :32 :side :side :1 :1 :0 :0 :20 :YES];
}

static void availability(NSString *reason, BOOL unreadable)
{
    float original[count], reduced[count];
    DCMPix *source = slice(original);
    source.missingPixelsReason = reason;
    PIX_IVAR(source, BOOL, notAbleToLoadImage) = unreadable;
    source.sliceInterval = 5;

    // A reduced viewer redirects the copied slice to its own volume.
    DCMPix *copy = [source copy];
    memcpy(reduced, source.fImage, sizeof reduced);
    copy.fImage = reduced;
    CHECK(copy.originZ == 20 && copy.sliceInterval == 5);
    copy.sliceInterval *= 2;
    CHECK(copy.sliceInterval == 10 && source.sliceInterval == 5);
    CHECK(copy.fImage != source.fImage && memcmp(copy.fImage, original, sizeof original) == 0);
    copy.fImage[0] = -1;
    CHECK(source.fImage[0] == 110);
    source.missingPixelsReason = @"Changed after copying";
    CHECK(reason ? [copy.missingPixelsReason isEqualToString:reason] : copy.missingPixelsReason == nil);
    CHECK(copy.notAbleToLoadImage == unreadable);
    [source release];
    [copy release];
}

static void checkMask(DCMPix *pix, enum Shape shape, BOOL enabled)
{
    CHECK(pix.shutterEnabled == enabled);
    [pix changeWLWW:128 :256];
    const unsigned char *image = (const unsigned char *)pix.baseAddr;
    CHECK(image != NULL);
    int visible = 0;
    for (int y = 0; y < side; y++) {
        for (int x = 0; x < side; x++) {
            int dx = x - 26, dy = y - 34;
            BOOL inside = !enabled || (shape == circle ? dx * dx + dy * dy < 64 :
                          shape == triangle ? x >= 2 && y >= 2 && x + y < 64 :
                          x >= 16 && x < 48 && y >= 16 && y < 48);
            CHECK(inside ? image[y * side + x] > black : image[y * side + x] == black);
            visible += inside;
        }
    }
    CHECK(visible == (!enabled ? count : shape == circle ? 193 : shape == triangle ? 1830 : 1024));
}

static void shutter(enum Shape shape, BOOL enabled)
{
    float original[count];
    DCMPix *source = slice(original);
    [source setBlackIndex:black];
    source.shutterEnabled = enabled;
    source.shutterRect = NSMakeRect(0, 0, side, side);
    if (shape == circle) {
        PIX_IVAR(source, NSPoint, shutterCircular) = NSMakePoint(26, 34);
        PIX_IVAR(source, long, shutterCircular_radius) = 8;
    } else if (shape == triangle) {
        NSPoint points[] = {{2, 2}, {62, 2}, {2, 62}};
        PIX_IVAR(source, NSPoint *, shutterPolygonal) = malloc(sizeof points);
        memcpy(source.shutterPolygonal, points, sizeof points);
        PIX_IVAR(source, long, shutterPolygonalSize) = 3;
    } else {
        source.shutterRect = NSMakeRect(16, 16, 32, 32);
    }

    DCMPix *copy = [source copy];
    checkMask(source, shape, enabled);
    checkMask(copy, shape, enabled);
    CHECK(memcmp(source.baseAddr, copy.baseAddr, count) == 0);
    if (shape == triangle) {
        CHECK(copy.shutterPolygonal && copy.shutterPolygonal != source.shutterPolygonal);
        CHECK(PIX_IVAR(copy, long, shutterPolygonalSize) == 3);
        source.shutterPolygonal[0].x = 20;
        CHECK(copy.shutterPolygonal[0].x == 2);
    }
    [source release];
    // Turning a disabled shutter back on must recover the original geometry.
    copy.shutterEnabled = !enabled;
    checkMask(copy, shape, !enabled);
    [copy release];
}

int main(int argc, const char *argv[])
{
    if (argc > 1 && !strcmp(argv[1], "--probe-link")) return 0;
    @autoreleasepool {
        [NSApplication sharedApplication];
        availability(nil, NO);
        availability(@"Missing slice", NO);
        availability(@"Unreadable frame", YES);
        for (enum Shape shape = circle; shape <= rectangle; shape++) {
            shutter(shape, YES);
            shutter(shape, NO);
        }
    }
    puts("PASS: valid, missing and unreadable copies, independent volume and polygon, three 64x64 masks on and off");
    return 0;
}
'''


def main():
    with tempfile.TemporaryDirectory(prefix='dcmpix-copy-') as folder:
        try:
            harness = roi_harness.build(roi_harness.WORKTREE, Path(folder) / 'probe', PROBE,
                                        app_swift=('PreviewWindowing', 'FileRevision', 'MissingPixelsReason'))
        except LookupError as error:
            print(f'skipped: {error}', file=sys.stderr)
            return roi_harness.SKIPPED
        return subprocess.run([str(harness)], timeout=60).returncode


if __name__ == '__main__':
    sys.exit(main())
