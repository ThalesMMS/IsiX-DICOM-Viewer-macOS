#!/usr/bin/env python3
"""Render mixed-image labels and count removal notifications from the frame.

The labels have the values of the fused series while it is drawn over the
image, none of them while it is hidden, and have them again when it is back.

Both images are measured in the same outline: over two images of the same
pixels the two halves of the label agree, for a rectangle turned into a polygon
of straight sides while the preference smooths polygons, for a smoothed polygon
while it does not, for an oval, and for the polygons that follow the preference.
"""
import sys
import roi_harness


result = roi_harness.run_probe(r'''
int main(int argc, char **argv) { @autoreleasepool {
    if (argc > 1 && !strcmp(argv[1], "--probe-link")) return 0;
    ProbeWindow *window = setUp(@{@"ANNOTATIONS": @2, @"ROITEXTNAMEONLY": @NO,
                                @"ROITEXTIFSELECTED": @NO, @"ROIPRIMARYMEASUREMENTONLY": @NO});
    ProbeView *other = [[ProbeView alloc] initWithFrame:view.frame];
    other.curDCM = [ProbePix pixWithSpacing:0.5 originZ:7];
    method_setImplementation(class_getInstanceMethod([ProbeView class], @selector(blendingView)),
                             imp_implementationWithBlock(^id(id object) { return other; }));
    __block BOOL drawn = YES;
    method_setImplementation(class_getInstanceMethod([ProbeView class], @selector(fusedViewShown)),
                             imp_implementationWithBlock(^id(id object) { return drawn ? other : nil; }));

    ROI *oval = newROI(tOval); oval.rect = NSMakeRect(30, 28, 12, 9);
    ROI *rectangle = newROI(tROI); rectangle.rect = NSMakeRect(12, 14, 20, 30);
    ROI *point = newROI(t2DPoint); point.rect = NSMakeRect(21, 33, 0, 0);
    double xy[] = {18, 19, 40, 16, 47, 38, 30, 46, 16, 36};
    ROI *polygon = newROI(tCPolygon); polygon.points = myPoints(xy, 5);
    ROI *pencil = newROI(tPencil); pencil.points = myPoints(xy, 5);
    unsigned char mask[256]; memset(mask, 255, sizeof(mask));
    ROI *brush = [[[ROI alloc] initWithTexture:mask textWidth:16 textHeight:16 textName:@"Brush"
        positionX:30 positionY:30 spacingX:0.5 spacingY:0.625 imageOrigin:NSMakePoint(-30.5, 12.25)] autorelease];

    int failures = 0;
    for (ROI *r in @[oval, rectangle, point, polygon, pencil, brush]) {
        showAlone(r);
        @autoreleasepool {
            picture(@"fusion", YES);
        }
        NSString *line = [r valueForKey:(r == point ? @"textualBoxLine3" : @"textualBoxLine5")];
        int removals = 0;
        for (NSString *note in notes) if ([note hasPrefix:OsirixRemoveROINotification]) removals++;
        printf("type %d, %d removals, %s\n", (int)r.type, removals, line.UTF8String ?: "");
        if (removals || ![line containsString:@"Fused Image"]) failures++;
        for (int again = 0; again < 2; again++) {
            drawn = again;
            @autoreleasepool {
                picture(@"fusion", YES);
            }
            BOOL fused = NO;
            for (int i = 1; i <= 6; i++)
                if ([[r valueForKey:[NSString stringWithFormat:@"textualBoxLine%d", i]] containsString:@"Fused Image"]) fused = YES;
            if (fused != drawn) { printf("type %d: %s\n", (int)r.type, drawn ? "no value of the fused series drawn again" : "values of a series that is not drawn"); failures++; }
        }
    }
    // The same pixels and geometry in both: the same outline gives the same values.
    drawn = YES;
    for (int smooth = 1; smooth >= 0; smooth--) {
        [[NSUserDefaults standardUserDefaults] setVolatileDomain:@{@"ANNOTATIONS": @2, @"ROITEXTNAMEONLY": @NO, @"ROITEXTIFSELECTED": @NO,
            @"ROIPRIMARYMEASUREMENTONLY": @NO, @"splineForROI": smooth ? @YES : @NO} forName:NSArgumentDomain];
        [ROI loadDefaultSettings];
        if ([ROI splineForROI] != smooth) { printf("the preference is not %d\n", smooth); failures++; }
        ROI *turned = newROI(tROI); turned.rect = NSMakeRect(16, 20, 28, 12);
        double open[] = {18, 19, 40, 16, 47, 38, 30, 46, 16, 36, 18, 22};
        ROI *closedByHand = newROI(tCPolygon); closedByHand.points = myPoints(xy, 5);
        ROI *openByHand = newROI(tOPolygon); openByHand.points = myPoints(open, 6);
        ROI *own = newROI(tCPolygon); own.points = myPoints(xy, 5); own.isSpline = !smooth;
        ROI *ownOpen = newROI(tOPolygon); ownOpen.points = myPoints(open, 6); ownOpen.isSpline = !smooth;
        ROI *ellipse = newROI(tOval); ellipse.rect = NSMakeRect(30, 28, 12, 9);
        NSDictionary *cases = @{@"rotated rectangle": turned, @"polygon": closedByHand, @"open polygon": openByHand,
            @"polygon of its own smoothing": own, @"open polygon of its own smoothing": ownOpen, @"oval": ellipse};
        for (NSString *name in cases) {
            ROI *r = cases[name];
            showAlone(r);
            if (r == turned) {
                r.ROImode = ROI_selected;
                [r rotate:20 :NSMakePoint(30, 26)];
                if (r.type != tCPolygon || r.isSpline) { printf("the rectangle did not become a polygon of straight sides\n"); failures++; }
            }
            @autoreleasepool {
                picture(@"fusion", YES);
            }
            // An open polygon has its length in the place of the fused mean.
            for (int line = r.type == tOPolygon ? 4 : 3; line <= 4; line++) {
                NSString *base = [r valueForKey:[NSString stringWithFormat:@"textualBoxLine%d", line]];
                NSString *fused = [r valueForKey:[NSString stringWithFormat:@"textualBoxLine%d", line + 2]];
                if (!base.length || ![fused containsString:@"Fused Image"] || ![fused hasSuffix:base]) {
                    printf("%s, preference %d: the image has %s, the fused image of the same pixels %s\n", name.UTF8String, smooth, base.UTF8String ?: "nothing",
                           fused.UTF8String ?: "nothing");
                    failures++;
                }
            }
        }
    }
    [window release];
    return failures;
}}
''')
print(result.stdout.strip())
if result.returncode:
    print(result.stderr[-1500:], file=sys.stderr)
    sys.exit(1)
