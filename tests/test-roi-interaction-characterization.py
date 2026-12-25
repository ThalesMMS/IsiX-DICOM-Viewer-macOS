#!/usr/bin/env python3
"""A ROI is drawn, picked, moved, resized and labelled as it was before its
class left Objective-C.

Every kind of ROI (length, arrow, angle, dynamic angle, axis, TAGT, oval,
rectangle, open and closed polygons, pencil, text, 2D point, brush, layer and
the patient-space length) goes through what the viewer does with it: it is
created with the mouse, completed, picked by its outline, its handles and its
label, moved, dragged by a handle (with and without the constraint keys),
rotated, resized, flipped, its points added and deleted, hidden, locked and
made unselectable. After each step the probe records the ROI's state (its
mode, points, rectangle, texture, selected handle, label lines and offset),
what each call answered, the change notifications it posted, and a picture:
the ROI drawn by the canvas and its label laid out and written by the view's
text overlay, composited as captures composite them, in every mode it can be
drawn in.

Two harnesses run the same probe: the revision before the ROI became Swift,
read from git, and this checkout, both linked with the application's own
canvas, overlay and label layout (see tests/roi_harness.py). Each runs it under
two sets of preferences (spline outlines, label boxes, labels only when
selected, the brush's edge, the oval's centre). Every value and
every picture must be the same; pictures are compared by a hash of their
pixels, and `--dump DIR` writes them as PPM files for a difference to be seen.

One answer changed on purpose since: a click on a patient-space length's label
is no longer refused. Its label is the base class's text box, so the click hits
like any other ROI's (see LABEL_RULE_CASE below).
Another did too: a length or an area inside a 2D region of an ultrasound image
is measured with that region's physical deltas, not with the image's pixel
spacing, which is that of one region only (see US_REGION_CASES below).
A text is picked where its letters are shown, upright in a view turned or
mirrored too; the reference turned the area with the image, and on a display of
two pixels a point took half of the text's width and height (see textClicks).
Point positions in M-mode and spectral panels use the signed deltas and
physical reference values (see US_POINT_EXPECTED below).
For the synthetic image with physical spacing and no origin, the old renderer
is given the expected scale suffix before layout. Its wrapping, drawing and
hit testing still have to match down to the pixel.
And the two-line ROI of type 27, now the Cobb's Angle tool, tells as its second
angle the other angle its lines make, 180° less the first; the reference told
360° less it (see SECOND_ANGLE below). It also tells the length of each line,
which the old renderer is given before layout as the scale is. Both runs turn off the optional angle
with the first Length so the baseline compares the lengths alone.
The area of a polygon is summed in double precision from its first vertex, and
the reference is given that sum, which may change the last digit of a label (see
EXACT_AREA in tests/roi_harness.py).
Merging two brushes keeps the last column and the last row of the union, which
the reference dropped (see mergeWithLastPixels below), and a brush is picked by
its pixels there too (see brushClicks below).
A vertex added or deleted, by a click on the outline too, and a merge leave the
statistics to be computed again; the reference kept those of the former outline or
mask in the label, and is told to compute them (see addPoint, deletePoint, up and
mergeWithLastPixels).
The picture of a layer is one whose colours are not multiplied by their alpha, as
those of a PNG are: the reference took the samples of any picture for such ones,
and drew darker the translucent ones of a picture whose colours are multiplied
(test-roi-layer-pictures.py has those).
A corner of a rectangle dragged past the opposite side turns the rectangle over
that side; the reference lost the fixed corner there (see crossings).
Whether a ROI shows its label is its own choice, and drawing an angle no
longer writes it (see LABEL_CHOICE_CASE below).
The image of a patient-space length is placed where its points are the same in
the patient for both harnesses: the points of an image are counted from the
corner of its first pixel, and the reference counted them from its position.

`<git revision>` compares with that revision instead. Needs a Debug build of
this checkout (HOROS_TEST_CONFIGURATION=Release for a Release one) and a
window server session, for the overlay's view; without either it is skipped.

A contour marked as made by Generate Missing ROIs loses the mark with each edit
the user makes, and keeps it when it is only moved, rotated or resized by the
application, its label is moved, or it is locked (see handEdits; the drag of the
view is run by test-roi-missing-components.py).

`--scale` runs just the current renderer with rulers, shapes and points. It
checks the visible scale and its export code as measurements move between
two ultrasound regions, and calibrated positions on the drawn point labels.

`--harnesses DIR [revision]` only builds the two harnesses into DIR/reference
and DIR/current, for a timing campaign with tools/ab_protocol.py: `harness
bench N` prints, as JSON, N timings in milliseconds of drawing ten frames
of fifteen ROIs with their labels (draw_ms), and of dragging a handle of
five of them four hundred steps each (drag_ms).
"""
from pathlib import Path
import json
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import history_reference  # noqa: E402
import roi_harness  # noqa: E402

root = roi_harness.ROOT
arguments = sys.argv[1:]
scale_only = arguments == ['--scale']
if scale_only:
    arguments = []
keep = dump = None
if arguments[:1] == ['--harnesses']:
    keep, arguments = Path(arguments[1]), arguments[2:]
if arguments[:1] == ['--dump']:
    dump, arguments = Path(arguments[1]), arguments[2:]
if scale_only:
    reference = None
elif arguments:
    reference = arguments[0]
else:
    # The revision before ROI.m was removed; while it is here, this checkout.
    reference = history_reference.before_removal(roi_harness.ROI_SOURCE) or 'HEAD'

try:
    roi_harness.objc_command()
    roi_harness.objects_dir()
except LookupError as error:
    print(f'skipped: {error}', file=sys.stderr)
    sys.exit(roi_harness.SKIPPED)

PROBE = roi_harness.PRELUDE + roi_harness.EXACT_AREA + r'''

// Give the old renderer the known text on the ordinary synthetic image.
// Leave the current renderer intact, and keep the original comparison for
// other tools, patient-space lengths and hidden measurements. With names only,
// the angles and the perpendicular lines tell theirs alone, as the others did.
static void expectScaleOnReference( BOOL namesOnly)
{
    if( [ROI instancesRespondToSelector: NSSelectorFromString( @"measurementScaleCode")]) return;
    SEL lines = NSSelectorFromString( @"displayedTextualLines");
    Method method = class_getInstanceMethod( [ROI class], lines);
    if( !method) return;
    NSArray *(*original)( ROI *, SEL) = (void *)method_getImplementation( method);
    if( namesOnly)
    {
        // The three kinds whose label told its measures all the same.
        method_setImplementation( method, imp_implementationWithBlock( ^NSArray *(ROI *roi) {
            if( roi.type == tAngle || roi.type == tDynAngle || roi.type == tTAGT)
                roi.textualBoxLine2 = roi.textualBoxLine3 = roi.textualBoxLine4 = roi.textualBoxLine5 = nil;
            return original( roi, lines);
        }));
        return;
    }
    method_setImplementation( method, imp_implementationWithBlock( ^NSArray *(ROI *roi) {
        NSArray *result = original( roi, lines);
        if( [view.curDCM hasUSRegions] || roi.textNameOnly || roi.displayCalciumScoring ||
            [roi isKindOfClass: [HorosVolumeLengthROI class]]) return result;
        if( roi.type == tDynAngle)
        {
            // The length of each line, which the reference did not tell: in its
            // text lines, and in what it shows unless that is the primary measure.
            BOOL physical = roi.pixelSpacingX > 0 && roi.pixelSpacingY > 0;
            BOOL primary = [[NSUserDefaults standardUserDefaults] boolForKey: @"ROIPRIMARYMEASUREMENTONLY"];
            NSString *(*told)( Class, SEL, float) = (void *)[ROI methodForSelector: @selector(formattedLength:)];
            NSMutableArray *label = [[result mutableCopy] autorelease];
            for( NSUInteger i = 0; i < 2; i++)
            {
                NSString *text = nil;
                if( result.count > 3 + i) label[ 3 + i] = @"";
                if( roi.points.count > 2*i + 1)
                {
                    NSPoint a = [roi.points[ 2*i] point], b = [roi.points[ 2*i + 1] point];
                    text = [NSString stringWithFormat: @"Length %d: %@", (int) i + 1, physical
                        ? told( [ROI class], @selector(formattedLength:), hypot( (b.x - a.x) * roi.pixelSpacingX, (b.y - a.y) * roi.pixelSpacingY) / 10)
                        : [NSString stringWithFormat: @"%0.3f px", hypot( b.x - a.x, b.y - a.y)]];
                    if( result.count > 3 + i && !primary) label[ 3 + i] = physical ? [text stringByAppendingString: @" · Scale ?"] : text;
                }
                if( i) roi.textualBoxLine5 = text; else roi.textualBoxLine4 = text;
            }
            return label;
        }
        switch( roi.type) {
            case tMesure: case tROI: case tOval: case tPlain: case tCPolygon: case tPencil: case tOPolygon: break;
            default: return result;
        }
        NSUInteger index = result.count == 1 ? 0 : (roi.type == tOPolygon ? 4 : 1);
        if( index >= result.count || ![result[index] length]) return result;
        NSMutableArray *label = [[result mutableCopy] autorelease];
        label[index] = [label[index] stringByAppendingString: @" · Scale ?"];
        return label;
    }));
}

static NSDictionary *stateOf( ROI *roi)
{
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"class"] = NSStringFromClass( [roi class]);
    d[@"type"] = @(roi.type);
    d[@"mode"] = @(roi.ROImode);
    d[@"name"] = roi.name ?: @"<nil>";
    d[@"points"] = pointsOf( roi.points);
    d[@"rect"] = R( roi.rect);
    d[@"thickness"] = F( roi.thickness);
    d[@"opacity"] = F( roi.opacity);
    RGBColor c = roi.rgbcolor;
    d[@"color"] = [NSString stringWithFormat: @"%d,%d,%d", c.red, c.green, c.blue];
    d[@"zPositions"] = [roi.zPositions description];
    d[@"clickInTextBox"] = @(roi.clickInTextBox);
    d[@"clickPoint"] = P( roi.clickPoint);
    d[@"spacing"] = [NSString stringWithFormat: @"%@,%@", F( roi.pixelSpacingX), F( roi.pixelSpacingY)];
    d[@"origin"] = P( roi.imageOrigin);
    for( NSString *key in @[@"selectedModifyPoint", @"PointUnderMouse", @"offsetTextBox_x", @"offsetTextBox_y", @"previousMode",
                            @"displayTextualData", @"hidden", @"locked", @"selectable", @"mousePosMeasure"])
        d[key] = [[roi valueForKey: key] description] ?: @"<nil>";
    d[@"textualBoxLines"] = @[roi.textualBoxLine1 ?: @"<nil>", roi.textualBoxLine2 ?: @"<nil>", roi.textualBoxLine3 ?: @"<nil>",
                              roi.textualBoxLine4 ?: @"<nil>", roi.textualBoxLine5 ?: @"<nil>", roi.textualBoxLine6 ?: @"<nil>"];
    d[@"valid"] = @"";
    if( roi.type == tPlain)
    {
        d[@"texture"] = [NSString stringWithFormat: @"%d x %d at %d,%d to %d,%d", roi.textureWidth, roi.textureHeight,
                         roi.textureUpLeftCornerX, roi.textureUpLeftCornerY, roi.textureDownRightCornerX, roi.textureDownRightCornerY];
        d[@"textureHash"] = roi.textureBuffer ? [NSString stringWithFormat: @"%016llx", hashBytes( roi.textureBuffer, (size_t) roi.textureWidth * roi.textureHeight)] : @"<null>";
    }
    return d;
}

static NSMutableDictionary *cases;
static NSMutableArray *trace;
static ROI *current;
static NSString *caseName;

/// Whether the ROI is the reference's.
static BOOL isReference( void) { return ![ROI instancesRespondToSelector: NSSelectorFromString( @"measurementScaleCode")]; }

/// The two edits of a vertex. The reference left the statistics of the former
/// outline in the label until something else measured it again.
static void addPoint( NSPoint p)
{
    [current addPointUnderMouse: p scale: gScale];
    if( isReference()) [current recompute];
}
static BOOL deletePoint( void)
{
    BOOL valid = [current deleteSelectedPoint];
    if( isReference()) [current recompute];
    return valid;
}

/// Records a step: what the call answered, the ROI's state, the notifications
/// it posted, and, unless `draw` is NO, the frame drawn highlighted.
static void step( NSString *what, id answer, BOOL draw)
{
    NSMutableDictionary *s = [NSMutableDictionary dictionary];
    s[@"step"] = what;
    s[@"answer"] = answer ? [answer description] : @"";
    s[@"state"] = stateOf( current);
    s[@"notifications"] = [[notes copy] autorelease];
    [notes removeAllObjects];
    if( draw)
    {
        NSString *label = [NSString stringWithFormat: @"%@ %03lu %@", caseName, (unsigned long) trace.count, what];
        s[@"picture"] = picture( label, YES);
        s[@"stateAfterDrawing"] = stateOf( current);
    }
    [trace addObject: s];
}

static void begin( NSString *name, ROI *roi)
{
    trace = [NSMutableArray array];
    cases[ name] = trace;
    caseName = name;
    current = roi;
    roi.name = name;
    showAlone( roi);
}

/// The viewer's click on a ROI: which mode it answers, and the mode the ROI is put in.
static void click( NSString *what, NSPoint p, BOOL text)
{
    __block long m = ROI_sleep;
    id answer = ATTEMPT_VOID( m = [current clickInROI: p : kSide / 2. : kSide / 2. : gScale : text]);
    if( m != ROI_sleep) [current setROIMode: m];
    step( [NSString stringWithFormat: @"click %@ at %@%@", what, P( p), text ? @" (label)" : @""], answer ?: @(m), YES);
}

/// Clicks around the hit tolerances: off the middle of a-b, and off its end a.
static void nearMisses( NSPoint a, NSPoint b)
{
    double dx = b.x - a.x, dy = b.y - a.y, l = hypot( dx, dy);
    if( l == 0) return;
    NSPoint n = NSMakePoint( -dy / l, dx / l), mid = NSMakePoint( (a.x + b.x) / 2, (a.y + b.y) / 2);
    for( NSNumber *d in @[@0.9, @1.4, @1.6, @1.7, @2.5])
    {
        [current setROIMode: ROI_sleep];
        click( [NSString stringWithFormat: @"%@ off the outline", d], NSMakePoint( mid.x + n.x * d.doubleValue, mid.y + n.y * d.doubleValue), NO);
    }
    for( NSNumber *d in @[@0.4, @0.9, @1.2, @1.6, @2.6])
    {
        [current setROIMode: ROI_selected];
        click( [NSString stringWithFormat: @"%@ off a handle", d], NSMakePoint( a.x + d.doubleValue, a.y - d.doubleValue / 2), NO);
    }
}

static void drag( NSString *what, NSPoint p, unsigned int modifiers)
{
    id r = ATTEMPT( @([current mouseRoiDragged: p : modifiers : gScale]));
    step( [NSString stringWithFormat: @"drag %@ to %@ (%x)", what, P( p), modifiers], r, YES);
}

static void up( NSPoint p)
{
    NSUInteger vertices = current.points.count;
    id r = ATTEMPT( @([current mouseRoiUp: p scaleValue: gScale]));
    // The second click on an outline adds a vertex there (see addPoint).
    if( isReference() && current.points.count > vertices) [current recompute];
    step( [NSString stringWithFormat: @"up at %@", P( p)], r, YES);
}

static void down( NSPoint p, int slice)
{
    id r = ATTEMPT( @([current mouseRoiDown: p : slice : gScale]));
    step( [NSString stringWithFormat: @"down at %@ slice %d", P( p), slice], r, YES);
}

static void hover( NSPoint p)
{
    [current displayPointUnderMouse: p : kSide / 2. : kSide / 2. : gScale];
    NSPoint v = [view ConvertFromGL2View: p];
    gMouse = NSMakePoint( (v.x + kFrame / 2.) / 2, (kFrame / 2. - v.y) / 2);
    step( [NSString stringWithFormat: @"hover at %@", P( p)], nil, YES);
}

/// The same ROI drawn in each mode, unhighlighted too, and its label picked.
static void modes( void)
{
    for( NSNumber *m in @[@(ROI_sleep), @(ROI_selected), @(ROI_selectedModify), @(ROI_drawing)])
    {
        [current setROIMode: m.longValue];
        step( [NSString stringWithFormat: @"mode %@", m], nil, YES);
    }
    [current setROIMode: ROI_selected];
    NSMutableDictionary *s = [NSMutableDictionary dictionary];
    s[@"step"] = @"not highlighted";
    s[@"picture"] = picture( [caseName stringByAppendingString: @" not highlighted"], NO);
    [trace addObject: s];
    // The label: picked by its box, then dragged by an offset.
    picture( [caseName stringByAppendingString: @" layout"], YES);
    NSRect box = [[current valueForKey: @"drawRect"] rectValue];
    if( !NSIsEmptyRect( box))
    {
        NSPoint centre = [view ConvertFromView2GL: NSMakePoint( NSMidX( box), NSMidY( box))];
        click( @"label", centre, YES);
        [current setTextBoxOffset: NSMakePoint( 3.5, -2.25)];
        step( @"label moved", nil, YES);
    }
}

static void common( void)
{
    [current setROIMode: ROI_selected];
    [current roiMove: NSMakePoint( 2.5, -1.75)];
    step( @"move", nil, YES);
    [current roiMove: NSMakePoint( -1, 1) :NO];
    step( @"move quietly", nil, YES);
    [current setROIMode: ROI_sleep];
    [current roiMove: NSMakePoint( 4, 4)];
    step( @"move while asleep", nil, NO);
    [current setROIMode: ROI_selected];
    [current setThickness: 3.6 globally: NO];
    [current setOpacity: 0.75 globally: NO];
    RGBColor c = { 65535, 32768, 4096 };
    [current setColor: c globally: NO];
    step( @"thickness, opacity, colour", nil, YES);
    current.hidden = YES;
    step( @"hidden", @([current clickInROI: [[current.points firstObject] point] : kSide / 2. : kSide / 2. : gScale : NO]), YES);
    current.hidden = NO;
    current.locked = YES;
    [current roiMove: NSMakePoint( 1, 1)];
    step( @"locked move", @([current mouseRoiDragged: NSMakePoint( 40, 40) : 0 : gScale]), YES);
    current.locked = NO;
    current.selectable = NO;
    step( @"unselectable", @([current clickInROI: [[current.points firstObject] point] : kSide / 2. : kSide / 2. : gScale : NO]), YES);
    current.selectable = YES;
    [current setROIMode: ROI_selected];
}

static void transform( void)
{
    NSPoint centre = NSMakePoint( 31.5, 30.25);
    [current setROIMode: ROI_selected];
    step( @"rotate", ATTEMPT_VOID( [current rotate: 33 : centre]), YES);
    step( @"resize", ATTEMPT_VOID( [current resize: 1.35 : centre]), YES);
    step( @"flip vertically", ATTEMPT_VOID( [current flipVertically: YES]), YES);
    step( @"flip horizontally", ATTEMPT_VOID( [current flipVertically: NO]), YES);
    step( @"valid", @([current valid]), NO);
}

static const unsigned int kConstrain = NSEventModifierFlagShift | NSEventModifierFlagOption;

static void twoPointTool( NSString *name, ToolMode type)
{
    begin( name, newROI( type));
    down( NSMakePoint( 20.25, 22.5), 0);
    drag( @"end", NSMakePoint( 30.5, 26.75), 0);
    drag( @"end", NSMakePoint( 42.25, 31.5), kConstrain);
    drag( @"end", NSMakePoint( 40.75, 44.5), 0);
    up( NSMakePoint( 40.75, 44.5));
    modes();
    hover( NSMakePoint( 40.75, 44.5));
    hover( NSMakePoint( 10, 10));
    click( @"outline", NSMakePoint( 30.5, 33.5), NO);
    click( @"nothing", NSMakePoint( 5, 50), NO);
    nearMisses( [current.points[ 0] point], [current.points[ 1] point]);
    click( @"first end", NSMakePoint( 20.5, 22.25), NO);
    drag( @"first end", NSMakePoint( 15.25, 18), 0);
    drag( @"first end", NSMakePoint( 14.5, 30.25), kConstrain);
    up( NSMakePoint( 14.5, 30.25));
    current.mousePosMeasure = 0.3;
    step( @"position along the length", nil, YES);
    current.mousePosMeasure = -1;
    common();
    transform();
    [current setROIMode: ROI_selectedModify];
    step( @"delete a point", ATTEMPT( @( deletePoint())), YES);
}

/// Where the point the ROI did not have in `before` is now, with the place it is expected at and
/// whether the outline is smoothed.
static NSString *placed( NSArray *before, int expected)
{
    int at = -1;
    for( NSUInteger i = 0; i < current.points.count; i++)
        if( [before indexOfObjectIdenticalTo: current.points[ i]] == NSNotFound) at = (int) i;
    return [NSString stringWithFormat: @"spline=%d at=%d expected=%d", (int) [current isSpline], at, expected];
}

static void polygonTool( NSString *name, ToolMode type, double *xy, int count, BOOL close)
{
    begin( name, newROI( type));
    for( int i = 0; i < count; i++)
    {
        NSPoint p = NSMakePoint( xy[ 2*i], xy[ 2*i+1]);
        down( p, i % 3);
        if( type == tPencil) for( int k = 1; k < 4; k++)
            drag( @"stroke", NSMakePoint( p.x + k * 0.75, p.y + k * 0.5), 0);
        up( p);
    }
    if( close) down( NSMakePoint( xy[ 0] + 0.1, xy[ 1] - 0.1), 0);
    // On the slice of the last vertex: over it on another slice, the click of an open
    // polygon adds a vertex of a path through the slices instead of ending the drawing.
    else down( NSMakePoint( xy[ 2*count-2], xy[ 2*count-1]), (count - 1) % 3);
    up( NSMakePoint( 0, 0));
    modes();
    hover( NSMakePoint( xy[ 2], xy[ 3]));
    nearMisses( NSMakePoint( xy[ 2], xy[ 3]), NSMakePoint( xy[ 4], xy[ 5]));
    click( @"outline", NSMakePoint( (xy[ 0] + xy[ 2]) / 2, (xy[ 1] + xy[ 3]) / 2), NO);
    // A click on the outline where it was clicked again adds a point there. Both points added
    // here are on the first segment, where the reference and the current rule agree; the later
    // segments, where they differ on purpose, have their own steps at the end.
    NSPoint onEdge = NSMakePoint( xy[ 0] + (xy[ 2] - xy[ 0]) / 4, xy[ 1] + (xy[ 3] - xy[ 1]) / 4);
    click( @"edge", onEdge, NO);
    up( onEdge);
    click( @"vertex", NSMakePoint( xy[ 4], xy[ 5]), NO);
    drag( @"vertex", NSMakePoint( xy[ 4] + 3.25, xy[ 5] - 2.5), 0);
    up( NSMakePoint( xy[ 4] + 3.25, xy[ 5] - 2.5));
    addPoint( NSMakePoint( xy[ 0] + (xy[ 2] - xy[ 0]) / 8, xy[ 1] + (xy[ 3] - xy[ 1]) / 8));
    step( @"add a point under the mouse", nil, YES);
    click( @"vertex", NSMakePoint( xy[ 2], xy[ 3]), NO);
    step( @"delete a point", ATTEMPT( @( deletePoint())), YES);
    [current setROIMode: ROI_selected];
    step( @"delete the last point", ATTEMPT( @( deletePoint())), YES);
    common();
    transform();
    // The last steps of the case, which nothing follows: a point added on the fourth segment,
    // and one on the segment that closes the outline.
    if( current.points.count >= 4)
    {
        NSArray *before = [[current.points copy] autorelease];
        NSPoint a = [before[ 3] point], b = [before[ 4 % before.count] point];
        addPoint( NSMakePoint( (a.x + b.x) / 2, (a.y + b.y) / 2));
        step( @"add a point on a later segment", placed( before, 4), NO);
        if( type != tOPolygon)
        {
            before = [[current.points copy] autorelease];
            a = [before.lastObject point]; b = [before[ 0] point];
            addPoint( NSMakePoint( (a.x + b.x) / 2, (a.y + b.y) / 2));
            step( @"add a point on the closing segment", placed( before, (int) before.count), NO);
        }
    }
}

static void rectangleTool( NSString *name, ToolMode type)
{
    begin( name, newROI( type));
    down( NSMakePoint( 30.5, 31.25), 0);
    drag( @"corner", NSMakePoint( 38.25, 36.5), 0);
    drag( @"corner", NSMakePoint( 40.25, 37.5), kConstrain);
    drag( @"corner", NSMakePoint( 22.75, 24.5), kConstrain);
    drag( @"corner", NSMakePoint( 41.5, 39.75), 0);
    up( NSMakePoint( 41.5, 39.75));
    modes();
    NSRect r = current.rect;
    NSPoint corner = type == tOval ? NSMakePoint( r.origin.x + r.size.width, r.origin.y + r.size.height) : NSMakePoint( r.origin.x, r.origin.y);
    hover( corner);
    nearMisses( type == tOval ? NSMakePoint( r.origin.x + r.size.width, r.origin.y) : NSMakePoint( r.origin.x, r.origin.y), 
                type == tOval ? NSMakePoint( r.origin.x + r.size.width, r.origin.y + 0.01) : NSMakePoint( r.origin.x + r.size.width, r.origin.y));
    click( @"corner", corner, NO);
    drag( @"corner", NSMakePoint( corner.x - 3.5, corner.y + 2.25), 0);
    drag( @"corner", NSMakePoint( corner.x - 4.5, corner.y + 1.25), kConstrain);
    up( NSMakePoint( corner.x - 4.5, corner.y + 1.25));
    NSPoint other = type == tOval ? NSMakePoint( r.origin.x - r.size.width, r.origin.y + r.size.height) : NSMakePoint( r.origin.x + r.size.width, r.origin.y + r.size.height);
    click( @"other corner", other, NO);
    drag( @"other corner", NSMakePoint( other.x + 2, other.y + 3), 0);
    up( NSMakePoint( other.x + 2, other.y + 3));
    click( @"outline", NSMakePoint( r.origin.x + (type == tOval ? r.size.width : r.size.width / 2), r.origin.y + (type == tOval ? 0 : r.size.height)), NO);
    click( @"centre", r.origin, NO);
    click( @"nothing", NSMakePoint( 2, 2), NO);
    common();
    step( @"delete a point", ATTEMPT( @( deletePoint())), YES);
    begin( [name stringByAppendingString: @" transformed"], newROI( type));
    current.rect = NSMakeRect( 30.5, 28.25, 12.75, 9.5);
    [current setROIMode: ROI_selected];
    step( @"set", nil, YES);
    transform();
}

/// Merges `other` into `roi`. The reference took the lower right corners, which
/// are the last pixels, for the end of the union, and dropped its last column
/// and row; it is told one more, and the corner it leaves is then put back, so
/// that what follows is compared on the same pixels, and measured on them.
static void mergeWithLastPixels( ROI *roi, ROI *other)
{
    BOOL reference = isReference();
    NSArray *corner = @[@"textureDownRightCornerX", @"textureDownRightCornerY"];
    if( reference)
        for( NSString *key in corner)
        {
            [roi setValue: @([[roi valueForKey: key] intValue] + 1) forKey: key];
            [other setValue: @([[other valueForKey: key] intValue] + 1) forKey: key];
        }
    [roi mergeWithTexture: other];
    if( reference) [roi recompute];
    if( reference)
    {
        [roi setValue: @(roi.textureUpLeftCornerX + roi.textureWidth - 1) forKey: corner[ 0]];
        [roi setValue: @(roi.textureUpLeftCornerY + roi.textureHeight - 1) forKey: corner[ 1]];
    }
}

/// The pixels a click hits of a brush of w x h pixels at (20, 30), those `hole`
/// numbers not painted: how many of the painted ones, and how many of the
/// others, two pixels around the mask included.
static NSString *brushClicks( int w, int h, int hole)
{
    unsigned char *mask = malloc( w * h);
    memset( mask, 255, w * h);
    if( hole >= 0) mask[ hole] = 0;
    ROI *brush = [[[ROI alloc] initWithTexture: mask textWidth: w textHeight: h textName: @"tight" positionX: 20 positionY: 30
                                       spacingX: 0.5 spacingY: 0.625 imageOrigin: NSMakePoint( -30.5, 12.25)] autorelease];
    showAlone( brush);
    int painted = 0, others = 0;
    for( int y = -2; y < h + 2; y++) for( int x = -2; x < w + 2; x++)
    {
        [brush setROIMode: ROI_sleep];
        long m = [brush clickInROI: NSMakePoint( 20.5 + x, 30.5 + y) : kSide / 2. : kSide / 2. : gScale : NO];
        BOOL inside = x >= 0 && y >= 0 && x < w && y < h && mask[ y * w + x];
        if( m == ROI_selected) { if( inside) painted++; else others++; }
    }
    free( mask);
    return [NSString stringWithFormat: @"%dx%d: %d and %d", w, h, painted, others];
}

static void brushTool( void)
{
    view.currentTool = tPlain;
    ROI *brush = [[[ROI alloc] initWithType: tPlain : 0.5 : 0.625 : NSMakePoint( -30.5, 12.25)] autorelease];
    begin( @"brush", brush);
    down( NSMakePoint( 20, 22), 0);
    for( int k = 0; k < 6; k++) drag( @"paint", NSMakePoint( 20 + k * 2.5, 22 + k * 1.5), 0);
    view.eraserFlag = YES;
    drag( @"erase", NSMakePoint( 26, 25), 0);
    view.eraserFlag = NO;
    drag( @"erase with Command", NSMakePoint( 28, 24), NSEventModifierFlagCommand);
    drag( @"paint left and up", NSMakePoint( 8, 9), 0);
    up( NSMakePoint( 8, 9));
    step( @"reduce", @([current reduceTextureIfPossible]), YES);
    modes();
    click( @"painted pixel", NSMakePoint( 22, 23), NO);
    view.currentTool = tWL;
    click( @"painted pixel with another tool", NSMakePoint( 22, 23), NO);
    click( @"empty pixel", NSMakePoint( 50, 50), NO);
    down( NSMakePoint( 30, 30), 0);
    up( NSMakePoint( 30, 30));
    // Another stroke, merged.
    int w = 9, h = 7;
    unsigned char *mask = calloc( w * h, 1);
    for( int y = 0; y < h; y++) for( int x = 0; x < w; x++) mask[ y * w + x] = (x + y) % 3 ? 255 : 0;
    ROI *other = [[[ROI alloc] initWithTexture: mask textWidth: w textHeight: h textName: @"other" positionX: 40 positionY: 35
                                       spacingX: 0.5 spacingY: 0.625 imageOrigin: NSMakePoint( -30.5, 12.25)] autorelease];
    free( mask);
    mergeWithLastPixels( current, other);
    step( @"merge", nil, YES);
    [current addMarginToBuffer: 3];
    step( @"margin", nil, YES);
    current.textNameOnly = YES;
    step( @"name only", nil, YES);
    current.textNameOnly = NO;
    current.displayCalciumScoring = YES;
    current.calciumThreshold = 130;
    step( @"calcium", nil, YES);
    current.displayCalciumScoring = NO;
    common();
    [current setOriginAndSpacing: 0.25 : 0.3125 : NSMakePoint( -28.5, 10.25)];
    step( @"respaced", nil, YES);
    unsigned char *t = malloc( 4 * 3); memset( t, 255, 12);
    [current setTexture: t width: 4 height: 3];
    step( @"texture replaced", nil, NO);
}

static void layerTool( void)
{
    ROI *layer = [[[ROI alloc] initWithType: tLayerROI : 0.5 : 0.625 : NSZeroPoint] autorelease];
    NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes: NULL pixelsWide: 8 pixelsHigh: 6 bitsPerSample: 8 samplesPerPixel: 4
                                                                       hasAlpha: YES isPlanar: NO colorSpaceName: NSDeviceRGBColorSpace
                                                                   bitmapFormat: NSBitmapFormatAlphaNonpremultiplied bytesPerRow: 0 bitsPerPixel: 0] autorelease];
    for( int i = 0; i < rep.bytesPerRow * 6; i++) rep.bitmapData[ i] = (unsigned char)( i * 37 % 256) | ((i % 4 == 3) ? 0x80 : 0);
    NSImage *image = [[[NSImage alloc] initWithSize: NSMakeSize( 8, 6)] autorelease];
    [image addRepresentation: rep];
    begin( @"layer", layer);
    layer.layerImage = image;
    step( @"image", nil, YES);
    layer.canColorizeLayer = YES;
    [layer setNSColor: [NSColor colorWithCalibratedRed: 0.25 green: 0.5 blue: 0.75 alpha: 1] globally: NO];
    step( @"colour", nil, YES);
    layer.isLayerOpacityConstant = NO;
    [layer setOpacity: 0.5 globally: NO];
    step( @"opacity", nil, YES);
    double corners[] = { 22, 24, 46, 24, 46, 40, 22, 40};
    [layer setPoints: myPoints( corners, 4)];
    step( @"placed", nil, YES);
    click( @"opaque pixel", NSMakePoint( 30, 30), NO);
    click( @"outside", NSMakePoint( 5, 5), NO);
    modes();
    [layer setCanResizeLayer: YES];
    step( @"can resize", @([layer canResize]), NO);
    common();
}

static void textTool( void)
{
    ROI *text = newROI( tText);
    begin( @"text", text);
    down( NSMakePoint( 30.5, 26.25), 0);
    up( NSMakePoint( 30.5, 26.25));
    text.name = @"A text ROI";
    text.comments = @"its comment";
    text.name = @"A text ROI";
    step( @"named", nil, YES);
    modes();
    click( @"inside", NSMakePoint( 30.5, 26.25), NO);
    nearMisses( NSMakePoint( 30.5, 26.25), NSMakePoint( 34.5, 26.25));
    click( @"outside", NSMakePoint( 5, 5), NO);
    [text setThickness: 4 globally: NO];
    step( @"bigger", nil, YES);
    view.rotation = 30;
    view.origin = NSMakePoint( 12, -8);
    step( @"rotated view", nil, YES);
    view.xFlipped = YES;
    step( @"flipped view", nil, YES);
    view.xFlipped = NO; view.rotation = 0; view.origin = NSZeroPoint;
    common();
}

static void pointTool( void)
{
    begin( @"2D point", newROI( t2DPoint));
    down( NSMakePoint( 21.25, 33.5), 0);
    up( NSMakePoint( 21.25, 33.5));
    modes();
    click( @"point", NSMakePoint( 21.75, 33), NO);
    nearMisses( NSMakePoint( 21.25, 33.5), NSMakePoint( 23.25, 33.5));
    click( @"nothing", NSMakePoint( 50, 5), NO);
    common();
    step( @"delete", ATTEMPT( @( deletePoint())), YES);
}

static void fourPointTool( NSString *name, ToolMode type, double *xy)
{
    begin( name, newROI( type));
    [current setPoints: myPoints( xy, 4)];
    [current setROIMode: ROI_selected];
    step( @"set", nil, YES);
    modes();
    click( @"outline", NSMakePoint( (xy[ 0] + xy[ 2]) / 2, (xy[ 1] + xy[ 3]) / 2), NO);
    nearMisses( NSMakePoint( xy[ 2], xy[ 3]), NSMakePoint( xy[ 0], xy[ 1]));
    click( @"vertex", NSMakePoint( xy[ 2], xy[ 3]), NO);
    drag( @"vertex", NSMakePoint( xy[ 2] + 2, xy[ 3] - 1.5), 0);
    up( NSMakePoint( xy[ 2] + 2, xy[ 3] - 1.5));
    hover( NSMakePoint( xy[ 4], xy[ 5]));
    common();
    transform();
    // A fifth point: drawing removes what is past the fourth.
    [current.points addObject: [MyPoint point: NSMakePoint( 12, 12)]];
    [current.points addObject: [MyPoint point: NSMakePoint( 13, 14)]];
    step( @"extra points", nil, YES);
    [current setROIMode: ROI_selectedModify];
    [current setValue: @5 forKey: @"selectedModifyPoint"];
    step( @"delete", ATTEMPT( @( deletePoint())), YES);
}

static void tagtTool( void)
{
    begin( @"tagt", newROI( tTAGT));
    down( NSMakePoint( 18.25, 20.5), 0);
    up( NSMakePoint( 18.25, 20.5));
    modes();
    NSPoint p = [current.points[ 3] point];
    click( @"handle", p, NO);
    drag( @"handle", NSMakePoint( p.x + 2.5, p.y + 1.75), 0);
    up( NSMakePoint( p.x + 2.5, p.y + 1.75));
    hover( [current.points[ 5] point]);
    click( @"outline", NSMakePoint( 25, 20.5), NO);
    nearMisses( [current.points[ 4] point], [current.points[ 5] point]);
    common();
    transform();
}

static void angleTool( void)
{
    double xy[] = { 40.5, 12.25, 20.25, 30.5, 50.75, 45.125};
    begin( @"angle", newROI( tAngle));
    for( int i = 0; i < 3; i++)
    {
        down( NSMakePoint( xy[ 2*i], xy[ 2*i+1]), 0);
        drag( @"next", NSMakePoint( xy[ 2*i] + 1, xy[ 2*i+1] + 1), 0);
        up( NSMakePoint( xy[ 2*i] + 1, xy[ 2*i+1] + 1));
    }
    modes();
    nearMisses( NSMakePoint( 20.25, 30.5), NSMakePoint( 40.5, 12.25));
    click( @"vertex", NSMakePoint( 20.25, 30.5), NO);
    drag( @"vertex", NSMakePoint( 22.5, 28.25), 0);
    up( NSMakePoint( 22.5, 28.25));
    click( @"outline", NSMakePoint( 30.5, 21.5), NO);
    hover( NSMakePoint( 51.75, 46.125));
    common();
    transform();
}

static void cobb( void)
{
    double a[] = { 10, 12, 50, 18.5}, b[] = { 12, 40, 48, 36.25};
    ROI *first = newROI( tMesure), *second = newROI( tMesure);
    [first setPoints: myPoints( a, 2)];
    [second setPoints: myPoints( b, 2)];
    begin( @"two lengths", second);
    first.name = @"first";
    [first setCurView: (DCMView*) view];
    first.pix = view.curDCM;
    view.curRoiList = [NSMutableArray arrayWithObjects: first, second, nil];
    [second setROIMode: ROI_selected];
    step( @"both", nil, YES);
    [first setROIMode: ROI_selected];
    [second setROIMode: ROI_sleep];
    step( @"first selected", nil, YES);
    // An open polygon with three points becomes one when drawn as a length.
    double three[] = { 10, 50, 20, 55, 30, 50};
    ROI *line = newROI( tMesure);
    begin( @"length of three points", line);
    [line setPoints: myPoints( three, 3)];
    step( @"drawn", nil, YES);
}

/// Isolate the extra scale text from the legacy pixel-for-pixel fixture.
/// It changes the label dimensions. Move the *same* ROI between regions.
static NSArray *scaleLabels( void)
{
    NSMutableArray *labels = [NSMutableArray array];
    ROI *ruler = newROI( tMesure);
    double xy[] = {4, 10, 24, 10};
    [ruler setPoints: myPoints( xy, 2)];
    showAlone( ruler);
    [ruler setROIMode: ROI_selected];
    void (^record)(ROI*) = ^(ROI *roi) {
        picture( @"scale", YES);
        NSArray *lines = [roi valueForKey: @"measurementLabelLines"];
        [labels addObject: @[[roi valueForKey: @"measurementScaleCode"], [lines componentsJoinedByString: @" "]]];
    };
    record( ruler);
    // The Cobb's Angle on the same image, 0.5 mm a pixel: each length with the scale's source.
    ROI *spine = newROI( tDynAngle);
    double pair[] = {4, 10, 24, 10, 4, 30, 34, 30};
    [spine setPoints: myPoints( pair, 4)];
    showAlone( spine);
    [spine setROIMode: ROI_selected];
    record( spine);
    showAlone( ruler);
    [ruler setROIMode: ROI_selected];
    ruler.pixelSpacingX = ruler.pixelSpacingY = 0;
    record( ruler);
    ProbeUSPix *us = (ProbeUSPix*) [ProbeUSPix pixWithSpacing: 1 originZ: 7];
    ProbeUSRegion *left = [ProbeUSRegion format: 1 x0: 0 y0: 0 x1: 31 y1: 63 unitsX: 3 unitsY: 3];
    ProbeUSRegion *right = [ProbeUSRegion format: 1 x0: 32 y0: 0 x1: 63 y1: 63 unitsX: 3 unitsY: 3];
    left.physicalDeltaX = -0.05; right.physicalDeltaX = 0.1;
    left.physicalDeltaY = right.physicalDeltaY = 0.1;
    us.regions = @[left, right];
    view.curDCM = us;
    showAlone( ruler);
    ruler.pixelSpacingX = ruler.pixelSpacingY = 1;
    record( ruler);
    xy[0] += 32; xy[2] += 32;
    [ruler setPoints: myPoints( xy, 2)];
    record( ruler);
    xy[0] = 24; xy[2] = 44;
    [ruler setPoints: myPoints( xy, 2)];
    record( ruler);
    ROI *box = newROI( tROI);
    showAlone( box);
    [box setROIMode: ROI_selected];
    box.rect = NSMakeRect( 4, 10, 20, 10);
    record( box);
    box.rect = NSMakeRect( 36, 10, 20, 10);
    record( box);
    box.rect = NSMakeRect( 24, 10, 20, 10);
    record( box);

    showAlone( ruler);
    ruler.displayCMOrPixels = YES;
    record( ruler);
    xy[0] = 4; xy[2] = 24;
    [ruler setPoints: myPoints( xy, 2)];
    record( ruler);

    // A and B-C cross the boundary, while B and C each stay on one side.
    ROI *tagt = newROI( tTAGT);
    double segments[] = {26, 25, 26, 35, 38, 25, 38, 45, 24, 25, 44, 25};
    [tagt setPoints: myPoints( segments, 6)];
    showAlone( tagt);
    [tagt setROIMode: ROI_selected];
    record( tagt);

    // The Cobb's Angle: a line in each panel, both in one, and one that crosses.
    ROI *cobb = newROI( tDynAngle);
    double lines[][ 8] = {{4, 10, 24, 10, 36, 20, 56, 20}, {36, 10, 56, 10, 36, 20, 56, 20}, {4, 10, 24, 10, 24, 20, 44, 20}};
    showAlone( cobb);
    [cobb setROIMode: ROI_selected];
    for( int i = 0; i < 3; i++)
    {
        [cobb setPoints: myPoints( lines[ i], 4)];
        record( cobb);
    }

    // The square fits when straight. The smoothed curve extends outside
    // the calibrated panel despite all four control points being inside.
    ProbeUSRegion *panel = [ProbeUSRegion format: 1 x0: 10 y0: 10 x1: 54 y1: 54 unitsX: 3 unitsY: 3];
    panel.physicalDeltaX = panel.physicalDeltaY = 0.1;
    us.regions = @[panel];
    ROI *square = newROI( tCPolygon);
    double vertices[] = {12, 12, 52, 12, 52, 52, 12, 52};
    [square setPoints: myPoints( vertices, 4)];
    showAlone( square);
    [square setROIMode: ROI_selected];
    square.isSpline = NO;
    record( square);
    square.isSpline = YES;
    record( square);
    return labels;
}

/// The two lines of a kind drawn click by click: what each press answers and
/// the mode it leaves; then the fourth point dragged before the button is up.
static NSArray *fourClicks( ToolMode type)
{
    ROI *roi = newROI( type);
    showAlone( roi);
    double at[] = {4, 10, 24, 10, 4, 30, 34, 30};
    NSMutableArray *told = [NSMutableArray array];
    for( int i = 0; i < 4; i++)
    {
        NSPoint p = NSMakePoint( at[ 2*i], at[ 2*i + 1]);
        BOOL drawing = [roi mouseRoiDown: p : 0 : gScale];
        long pressed = roi.ROImode;
        if( i == 3)
        {
            p = NSMakePoint( 30, 40);
            [roi mouseRoiDragged: p : 0 : gScale];
        }
        [roi mouseRoiUp: p scaleValue: gScale];
        [told addObject: [NSString stringWithFormat: @"%d %ld %ld", drawing, pressed, (long) roi.ROImode]];
    }
    for( MyPoint *p in roi.points) [told addObject: [NSString stringWithFormat: @"%g,%g", p.point.x, p.point.y]];
    return told;
}

static void ultrasound( void)
{
    DCMPix *saved = [view.curDCM retain];
    ProbeUSPix *us = (ProbeUSPix*) [ProbeUSPix pixWithSpacing: 0.5 originZ: 7];
    us.regions = @[[ProbeUSRegion format: 1 x0: 0 y0: 0 x1: 31 y1: 63 unitsX: 3 unitsY: 3],
                   [ProbeUSRegion format: 2 x0: 32 y0: 0 x1: 63 y1: 31 unitsX: 4 unitsY: 7],
                   [ProbeUSRegion format: 3 x0: 32 y0: 32 x1: 63 y1: 63 unitsX: 13 unitsY: 5]];
    ((ProbeUSRegion*) us.regions[ 1]).physicalDeltaY = -4.5;   // past a metre per second
    view.curDCM = us;
    struct { NSString *name; ToolMode type; double xy[ 4]; } shapes[] = {
        { @"US length in 2D", tMesure, { 5, 10, 25, 40}},
        { @"US length in M-mode", tMesure, { 35, 3, 60, 28}},
        { @"US length in spectral", tMesure, { 35, 35, 60, 60}},
        { @"US length across", tMesure, { 5, 10, 60, 40}},
        { @"US rectangle in 2D", tROI, { 5, 10, 20, 25}},
        { @"US rectangle across", tROI, { 25, 10, 20, 25}},
        { @"US oval in 2D", tOval, { 15, 30, 6, 8}},
        { @"US point in M-mode", t2DPoint, { 40, 20, 0, 0}},
        { @"US point in spectral", t2DPoint, { 50, 50, 0, 0}},
        { @"US point in 2D", t2DPoint, { 10, 10, 0, 0}}};
    for( int i = 0; i < 10; i++)
    {
        ROI *roi = newROI( shapes[ i].type);
        begin( shapes[ i].name, roi);
        if( shapes[ i].type == tMesure) [roi setPoints: myPoints( shapes[ i].xy, 2)];
        else roi.rect = NSMakeRect( shapes[ i].xy[ 0], shapes[ i].xy[ 1], shapes[ i].xy[ 2], shapes[ i].xy[ 3]);
        [roi setROIMode: ROI_selected];
        step( @"drawn", nil, YES);
        [roi setOriginAndSpacing: 0 : 0 : NSZeroPoint];
        roi.pixelSpacingX = 0; roi.pixelSpacingY = 0;
        step( @"uncalibrated", nil, YES);
    }
    ProbeUSRegion *reference = us.regions[ 2];
    reference.physicalDeltaY = 1.5;
    begin( @"US point with positive delta", newROI( t2DPoint));
    [current setROIMode: ROI_selected];
    current.rect = NSMakeRect( 50, 50, 0, 0);
    step( @"drawn", nil, YES);
    reference.physicalDeltaY = -1.5;
    reference.isReferencePixelX0Present = NO;
    begin( @"US point without X reference", newROI( t2DPoint));
    [current setROIMode: ROI_selected];
    current.rect = NSMakeRect( 50, 50, 0, 0);
    step( @"drawn", nil, YES);
    reference.isReferencePixelY0Present = NO;
    step( @"without either reference", nil, YES);
    reference.isReferencePixelX0Present = YES;
    step( @"without Y reference", nil, YES);
    double polygon[] = { 4, 4, 20, 6, 22, 30, 6, 28};
    begin( @"US polygon in 2D", newROI( tCPolygon));
    [current setPoints: myPoints( polygon, 4)];
    step( @"drawn", nil, YES);
    begin( @"US open polygon in 2D", newROI( tOPolygon));
    [current setPoints: myPoints( polygon, 4)];
    step( @"drawn", nil, YES);
    int w = 10, h = 8;
    unsigned char *mask = calloc( w * h, 1);
    memset( mask, 255, w * h);
    ROI *brush = [[[ROI alloc] initWithTexture: mask textWidth: w textHeight: h textName: @"US brush" positionX: 5 positionY: 5
                                       spacingX: 0.5 spacingY: 0.625 imageOrigin: NSZeroPoint] autorelease];
    free( mask);
    begin( @"US brush in 2D", brush);
    step( @"drawn", nil, YES);
    view.curDCM = saved;
    [saved release];
}

static void mouseOver( void)
{
    double line[] = { 10, 40, 30, 52};
    begin( @"mouse over", newROI( tMesure));
    [current setPoints: myPoints( line, 2)];
    step( @"asleep", nil, YES);
    current.mouseOverROI = YES;
    step( @"pointer over it", nil, YES);
    current.displayCMOrPixels = YES;
    step( @"length in centimetres", nil, YES);
}

// The points of an image are counted from the corner of its first pixel, and
// the image's position is that pixel's centre; the reference revision counted
// them from the position itself. The image is placed where the point (0, 0)
// is at the same place in the patient under either rule, so that the measure
// compared lies over the same pixels in both harnesses.
static void placeForPatientPoints( DCMPix *pix)
{
    NSArray *first = [HorosVolumeLengthROI patientPoint: NSZeroPoint pix: pix];
    PIX_IVAR( pix, double, originX) += PIX_IVAR( pix, double, originX) - [first[ 0] doubleValue];
    PIX_IVAR( pix, double, originY) += PIX_IVAR( pix, double, originY) - [first[ 1] doubleValue];
    PIX_IVAR( pix, double, originZ) += PIX_IVAR( pix, double, originZ) - [first[ 2] doubleValue];
}

static void volumeLength( void)
{
    HorosVolumeLengthROI *volume = [[[HorosVolumeLengthROI alloc] initWithType: tMesure : 0.5 : 0.625 : NSZeroPoint] autorelease];
    volume.volumeLength = @{@"version": @1, @"id": @"V1", @"series": @"1.2.3", @"frameOfReference": @"1.2.826.0.1.3680043.2.1125.1",
                            @"a": @[@-25, @20.5, @7], @"b": @[@-12.5, @31.25, @7], @"temporalIndex": @0};
    view.is2DViewer = YES;
    placeForPatientPoints( view.curDCM);
    view.dcmPixList = [NSMutableArray arrayWithObject: view.curDCM];
    view.curImage = 0;
    begin( @"patient-space length", volume);
    step( @"projected", nil, YES);
    modes();
    NSPoint a = NSMakePoint( (-25 + 30.5) / 0.5, (20.5 - 12.25) / 0.625);
    click( @"endpoint", a, NO);
    drag( @"endpoint", NSMakePoint( a.x + 4, a.y + 2), 0);
    up( NSMakePoint( a.x + 4, a.y + 2));
    click( @"line", NSMakePoint( a.x + 10, a.y + 6), NO);
    nearMisses( NSMakePoint( a.x + 4, a.y + 2), NSMakePoint( a.x + 29, a.y + 20));
    click( @"label", a, YES);
    [current roiMove: NSMakePoint( 3, 3)];
    step( @"move", nil, YES);
    step( @"delete", ATTEMPT( @( deletePoint())), YES);
    view.curDCM = [ProbePix pixWithSpacing: 0.5 originZ: 30];
    placeForPatientPoints( view.curDCM);
    step( @"another plane", nil, YES);
    view.is2DViewer = NO;
}

static void creation( void)
{
    // What a new ROI of each kind is before it is drawn.
    trace = [NSMutableArray array];
    cases[@"new"] = trace;
    for( NSNumber *t in @[@(tMesure), @(tArrow), @(tROI), @(tOval), @(tOPolygon), @(tCPolygon), @(tAngle), @(tText), @(tPencil),
                          @(t2DPoint), @(tPlain), @(tLayerROI), @(tAxis), @(tDynAngle), @(tTAGT)])
    {
        current = newROI( (ToolMode) t.intValue);
        step( [NSString stringWithFormat: @"type %@", t], nil, NO);
        ROI *copy = [[current copy] autorelease];
        if( copy) current = copy;
        step( [NSString stringWithFormat: @"copy of type %@", t], copy ? @"copied" : @"no copy", NO);
    }
    ROI *unselectable = newROI( tCPolygon);
    unselectable.selectable = NO;
    current = unselectable;
    step( @"unselectable down", @([unselectable mouseRoiDown: NSMakePoint( 3, 3) : 0 : gScale]), NO);
    ROI *locked = newROI( tCPolygon);
    locked.locked = YES;
    current = locked;
    step( @"locked down", @([locked mouseRoiDown: NSMakePoint( 3, 3) : 0 : gScale]), NO);
    [ROI setDefaultName: @"Default"];
    step( @"default name", [ROI defaultName], NO);
    [ROI setDefaultName: nil];
    step( @"spline default", @([ROI splineForROI]), NO);
    ROI *morph = newROI( tMesure);
    morph.comments = @"morphing generated";
    current = morph;
    [morph mouseRoiDown: NSMakePoint( 3, 3) : 0 : gScale];
    step( @"morphing comment cleared", morph.comments, NO);
}

/// The comment of a contour marked as generated after each thing done to it.
static NSDictionary *handEdits( void)
{
    double square[] = { 10, 10, 30, 10, 30, 30, 10, 32};
    NSDictionary *steps = @{
        @"kept vertical flip": ^(ROI *r) { [r flipVertically: YES]; },
        @"kept horizontal flip": ^(ROI *r) { [r flipVertically: NO]; },
        @"kept new vertex": ^(ROI *r) { [r addPointUnderMouse: NSMakePoint( 20, 10) scale: gScale]; },
        @"kept vertex removed": ^(ROI *r) { [r deleteSelectedPoint]; },
        @"kept handle": ^(ROI *r) { [r clickInROI: NSMakePoint( 10, 10) : kSide / 2. : kSide / 2. : gScale : YES];
            [r setROIMode: ROI_selectedModify]; [r mouseRoiDragged: NSMakePoint( 8, 8) : 0 : gScale]; },
        @"generated move": ^(ROI *r) { [r roiMove: NSMakePoint( 3, 3)]; },
        @"generated rotation": ^(ROI *r) { [r rotate: 10 : NSMakePoint( 20, 20)]; },
        @"generated resize": ^(ROI *r) { [r resize: 1.5 : NSMakePoint( 20, 20)]; },
        @"generated label": ^(ROI *r) { [r setTextBoxOffset: NSMakePoint( 5, 5)]; },
        @"generated locked": ^(ROI *r) { r.locked = YES; [r flipVertically: YES]; }};
    NSMutableDictionary *told = [NSMutableDictionary dictionary];
    for( NSString *name in steps)
    {
        ROI *r = newROI( tCPolygon);
        r.isSpline = NO;
        [r setPoints: myPoints( square, 4)];
        showAlone( r);
        [r setROIMode: ROI_selected];
        r.comments = @"morphing generated";
        ((void (^)( ROI *)) steps[ name])( r);
        told[ name] = r.comments ? r.comments : @"none";
    }
    return told;
}

/// A rectangle dragged by each corner to the mirror of that corner in the one
/// opposite it, across first and then along, and back the same way: its frame
/// at each turn of the way.
static NSArray *crossings( void)
{
    NSMutableArray *told = [NSMutableArray array];
    NSPoint corners[] = {{20, 20}, {20, 30}, {40, 30}, {40, 20}};
    for( int i = 0; i < 4; i++)
    {
        ROI *r = newROI( tROI);
        r.rect = NSMakeRect( 20, 20, 20, 10);
        showAlone( r);
        [r setROIMode: ROI_selected];
        NSPoint a = corners[ i], o = corners[ (i + 2) % 4], past = NSMakePoint( 2 * o.x - a.x, 2 * o.y - a.y);
        [r setROIMode: [r clickInROI: a : kSide / 2. : kSide / 2. : gScale : NO]];
        NSPoint way[] = { a, NSMakePoint( past.x, a.y), past, NSMakePoint( past.x, a.y), a};
        NSMutableArray *frames = [NSMutableArray array];
        for( int leg = 1; leg < 5; leg++)
        {
            for( int k = 1; k <= 5; k++)
                [r mouseRoiDragged: NSMakePoint( way[ leg-1].x + (way[ leg].x - way[ leg-1].x) * k / 5, way[ leg-1].y + (way[ leg].y - way[ leg-1].y) * k / 5) : 0 : gScale];
            [frames addObject: [NSString stringWithFormat: @"%g,%g %gx%g", r.rect.origin.x, r.rect.origin.y, r.rect.size.width, r.rect.size.height]];
        }
        [told addObject: [frames componentsJoinedByString: @" | "]];
    }
    return told;
}

/// The points an outline has after each of three clicks at different places of
/// it, locked or not: the first one selects it.
static NSArray *outlineClicks( void)
{
    NSMutableArray *told = [NSMutableArray array];
    double square[] = { 10, 10, 40, 10, 40, 40, 10, 40};
    for( NSNumber *type in @[@(tCPolygon), @(tOPolygon), @(tPencil)]) for( int locked = 0; locked < 2; locked++)
    {
        ROI *r = newROI( (ToolMode) type.intValue);
        r.isSpline = NO;
        [r setPoints: myPoints( square, 4)];
        r.locked = locked;
        showAlone( r);
        [r setROIMode: ROI_sleep];
        NSMutableArray *counts = [NSMutableArray array];
        for( int x = 16; x < 40; x += 8)
        {
            NSPoint p = NSMakePoint( x, 10);
            long m = [r clickInROI: p : kSide / 2. : kSide / 2. : gScale : NO];
            if( m != ROI_sleep) [r setROIMode: m];
            [r mouseRoiUp: p scaleValue: gScale];
            [counts addObject: [NSString stringWithFormat: @"%d%@", (int) r.points.count, r.ROImode == ROI_selected ? @"" : @" not selected"]];
        }
        [told addObject: [counts componentsJoinedByString: @" "]];
    }
    return told;
}

/// How a click far from every segment of a measure, one at the corner of the
/// image, one on its line and one on a handle find it, in a large image shown
/// at `scale`.
static NSArray *clicksAtScale( float scale)
{
    double line[] = { 1000, 1000, 1000, 3000}, square[] = { 1000, 1000, 3000, 1000, 3000, 3000, 1000, 3000};
    struct { NSString *name; ToolMode type; double *xy; int count; NSPoint on;} kinds[] = {
        { @"length", tMesure, line, 2, {1000, 2000}}, { @"arrow", tArrow, line, 2, {1000, 2000}},
        { @"rectangle", tROI, NULL, 0, {1000, 2000}}, { @"oval", tOval, NULL, 0, {3000, 2000}},
        { @"closed polygon", tCPolygon, square, 4, {2000, 1000}}, { @"open polygon", tOPolygon, square, 4, {2000, 1000}},
        { @"pencil", tPencil, square, 4, {2000, 1000}}};
    NSMutableArray *told = [NSMutableArray array];
    for( int i = 0; i < 7; i++)
    {
        ROI *r = newROI( kinds[ i].type);
        r.isSpline = NO;
        if( kinds[ i].xy) [r setPoints: myPoints( kinds[ i].xy, kinds[ i].count)];
        else r.rect = kinds[ i].type == tOval ? NSMakeRect( 2000, 2000, 1000, 1000) : NSMakeRect( 1000, 1000, 2000, 2000);
        showAlone( r);
        NSPoint places[] = { NSMakePoint( 8000, 9000), NSMakePoint( 1, 1), kinds[ i].on, NSMakePoint( 1000, 1000)};
        NSMutableArray *found = [NSMutableArray array];
        for( int k = 0; k < 4; k++)
        {
            [r setROIMode: ROI_sleep];
            long m = [r clickInROI: places[ k] : kSide / 2. : kSide / 2. : scale : NO];
            [found addObject: m == ROI_sleep ? @"none" : m == ROI_selected ? @"line" : m == ROI_selectedModify ? @"handle" : @"other"];
        }
        [told addObject: [NSString stringWithFormat: @"%@: %@", kinds[ i].name, [found componentsJoinedByString: @" "]]];
    }
    return told;
}

/// A view turned and mirrored, whose conversions follow as DCMView's do.
@interface TurnedView : ProbeView
@end
@implementation TurnedView
- (NSPoint) ConvertFromGL2View:(NSPoint) a
{
    NSPoint p = [super ConvertFromGL2View: a];
    double r = self.rotation * M_PI / 180;
    NSPoint q = NSMakePoint( p.x * cos( r) - p.y * sin( r), p.x * sin( r) + p.y * cos( r));
    return NSMakePoint( self.xFlipped ? -q.x : q.x, self.yFlipped ? -q.y : q.y);
}
- (NSPoint) ConvertFromView2GL:(NSPoint) a
{
    NSPoint q = NSMakePoint( self.xFlipped ? -a.x : a.x, self.yFlipped ? -a.y : a.y);
    double r = self.rotation * M_PI / 180;
    return [super ConvertFromView2GL: NSMakePoint( q.x * cos( r) + q.y * sin( r), q.y * cos( r) - q.x * sin( r))];
}
@end

/// How many of the clicks on the letters of a text as the view shows them, from
/// the first to the last, and of those around it, select it, in views turned
/// and mirrored; then, on a display of one pixel a point and in a view not
/// turned, the clicks that answer otherwise than by the ROI's rectangle.
static NSArray *textClicks( void)
{
    NSMutableArray *told = [NSMutableArray array];
    ProbeView *square = view;
    TurnedView *turned = [[[TurnedView alloc] initWithFrame: square.frame] autorelease];
    turned.curDCM = square.curDCM;
    turned.currentTool = tWL;
    [square addSubview: turned];
    view = turned;
    ROI *text = newROI( tText);
    showAlone( text);
    [text mouseRoiDown: NSMakePoint( 26, 30) : 0 : gScale];
    [text mouseRoiUp: NSMakePoint( 26, 30) scaleValue: gScale];
    text.name = @"A long text of a ROI";
    // A click at a pixel of the picture, from its upper left corner.
    BOOL (^hit)( double, double) = ^BOOL( double x, double y) {
        [text setROIMode: ROI_sleep];
        NSPoint p = [view ConvertFromView2GL: NSMakePoint( x + 0.5 - kFrame / 2., y + 0.5 - kFrame / 2.)];
        return [text clickInROI: p : kSide / 2. : kSide / 2. : gScale : NO] == ROI_selected;
    };
    struct { float rotation; BOOL x, y; } views[] = { {0, NO, NO}, {90, NO, NO}, {45, NO, NO}, {180, NO, NO}, {0, YES, NO}, {0, NO, YES}, {30, YES, NO}, {90, NO, YES}};
    for( int i = 0; i < 8; i++)
    {
        view.rotation = views[ i].rotation; view.xFlipped = views[ i].x; view.yFlipped = views[ i].y;
        view.origin = NSMakePoint( 12, -8);
        [text setROIMode: ROI_sleep];
        NSDictionary *shown = picture( @"text clicks", NO);
        long x0 = 0, y0 = 0, x1 = 0, y1 = 0;
        sscanf( [shown[@"bounds"] UTF8String], "%ld,%ld,%ld,%ld", &x0, &y0, &x1, &y1);
        int letters = 0, around = 0;
        for( int c = 0; c < 5; c++) for( int l = 0; l < 3; l++)
            letters += hit( x0 + 3 + (x1 - x0 - 6) * c / 4., y0 + 3 + (y1 - y0 - 6) * l / 2.);
        // Past the margins of the text's picture, which are of 12 pixels at most.
        for( int c = 0; c < 5; c++) around += hit( x0 + (x1 - x0) * c / 4., y0 - 16) + hit( x0 + (x1 - x0) * c / 4., y1 + 16);
        for( int l = 0; l < 3; l++) around += hit( x0 - 16, y0 + (y1 - y0) * l / 2.) + hit( x1 + 16, y0 + (y1 - y0) * l / 2.);
        [told addObject: [NSString stringWithFormat: @"%g%@%@: %@ %d and %d", views[ i].rotation, views[ i].x ? @" x" : @"", views[ i].y ? @" y" : @"",
                          x1 - x0 > 150 ? @"wide" : @"not shown", letters, around]];
    }
    gBacking = 1;
    view.rotation = 0; view.xFlipped = view.yFlipped = NO;
    text.name = @"A long text of a ROI";
    NSSize half = NSMakeSize( text.rect.size.width / (2 * gScale), text.rect.size.height / (2 * gScale));
    int inside = 0, changed = 0;
    for( double dx = -2 * half.width; dx < 2 * half.width; dx += 0.3717) for( double dy = -2 * half.height; dy < 2 * half.height; dy += 0.1719)
    {
        [text setROIMode: ROI_sleep];
        BOOL selected = [text clickInROI: NSMakePoint( text.rect.origin.x + dx, text.rect.origin.y + dy) : kSide / 2. : kSide / 2. : gScale : NO] == ROI_selected;
        BOOL expected = fabs( dx) < half.width && fabs( dy) < half.height;
        inside += expected;
        changed += selected != expected;
    }
    [told addObject: [NSString stringWithFormat: @"one pixel a point: %@, %d changed", inside > 100 ? @"scanned" : @"not scanned", changed]];
    gBacking = 2;
    [turned removeFromSuperview];
    view = square;
    return told;
}

/// A frame of fifteen ROIs drawn and labelled, and a drag of handles of four
/// of them, timed `repetitions` times each, in milliseconds.
static NSDictionary *bench( int repetitions)
{
    NSMutableArray *rois = [NSMutableArray array];
    double polygon[] = { 18.5, 19.25, 40.75, 16.5, 47.125, 38.375, 30.5, 46.25, 16.25, 36.5};
    double pencil[] = { 20, 20, 24.5, 18.25, 30, 21, 33.75, 27.5, 31.5, 34, 25, 36.25, 21, 30, 19, 25};
    double line[] = { 10.25, 12.5, 40.75, 31.125}, angle[] = { 40.5, 12.25, 20.25, 30.5, 50.75, 45.125};
    double dyn[] = { 10, 10, 50, 22.5, 12.5, 40, 46.25, 48.75}, axis[] = { 15, 15, 45.5, 17.25, 47.75, 44.5, 13.25, 43};
    struct { ToolMode type; double *xy; int count; } kinds[] = {
        { tMesure, line, 2}, { tArrow, line, 2}, { tAngle, angle, 3}, { tCPolygon, polygon, 5}, { tOPolygon, polygon, 5},
        { tPencil, pencil, 8}, { tDynAngle, dyn, 4}, { tAxis, axis, 4}};
    for( int i = 0; i < 8; i++)
    {
        ROI *roi = newROI( kinds[ i].type);
        [roi setPoints: myPoints( kinds[ i].xy, kinds[ i].count)];
        [rois addObject: roi];
    }
    ROI *oval = newROI( tOval); oval.rect = NSMakeRect( 30.5, 28.25, 12.75, 9.5); [rois addObject: oval];
    ROI *rectangle = newROI( tROI); rectangle.rect = NSMakeRect( 12.5, 14.25, 20.75, 30.5); [rois addObject: rectangle];
    ROI *point = newROI( t2DPoint); point.rect = NSMakeRect( 21.25, 33.5, 0, 0); [rois addObject: point];
    ROI *text = newROI( tText); text.rect = NSMakeRect( 18, 22.5, 30, 12); text.name = @"A text"; [rois addObject: text];
    ROI *tagt = newROI( tTAGT); [tagt setCurView: (DCMView*) view]; [tagt mouseRoiDown: NSMakePoint( 18, 40) : 0 : gScale]; [rois addObject: tagt];
    int w = 21, h = 17;
    unsigned char *mask = calloc( w * h, 1);
    for( int y = 0; y < h; y++) for( int x = 0; x < w; x++) mask[ y * w + x] = (x - 10) * (x - 10) + (y - 8) * (y - 8) <= 49 ? 255 : 0;
    [rois addObject: [[[ROI alloc] initWithTexture: mask textWidth: w textHeight: h textName: @"Brush" positionX: 30 positionY: 30
                                          spacingX: 0.5 spacingY: 0.625 imageOrigin: NSMakePoint( -30.5, 12.25)] autorelease]];
    free( mask);
    ROI *pencilROI = rois[ 5];
    for( int k = 0; k < 40; k++) [pencilROI.points addObject: [MyPoint point: NSMakePoint( 30 + 10 * cos( k * 0.157), 40 + 8 * sin( k * 0.157))]];
    for( ROI *roi in rois) { [roi setCurView: (DCMView*) view]; roi.pix = view.curDCM; [roi setROIMode: ROI_selected]; }
    view.curRoiList = rois;
    HorosAnnotationOverlay *overlay = [HorosAnnotationOverlay overlayForView: view];
    NSMutableArray *draw = [NSMutableArray array], *dragTimes = [NSMutableArray array];
    for( int repetition = 0; repetition < repetitions; repetition++)
    {
        @autoreleasepool {
            NSTimeInterval start = [NSProcessInfo processInfo].systemUptime;
            for( int frame = 0; frame < 10; frame++)
            {
                [overlay beginFrameWidth: kFrame height: kFrame];
                HorosROICanvas *canvas = [HorosROICanvas current];
                [canvas setModelview: CGAffineTransformIdentity viewport: NSMakeRect( 0, 0, kFrame, kFrame)];
                [canvas resetFrameState];
                [view applyImageTransformation];
                for( ROI *r in [rois reverseObjectEnumerator])
                {
                    [r recompute];
                    [r drawROI: gScale : kSide / 2. : kSide / 2. : r.pixelSpacingX : r.pixelSpacingY];
                }
                view.rectArray = [NSMutableArray array];
                for( ROI *r in rois) [r drawTextualData];
                [overlay commitInverted: NO scale: 2];
            }
            [draw addObject: @(([NSProcessInfo processInfo].systemUptime - start) * 1000)];
        }
        @autoreleasepool {
            NSTimeInterval start = [NSProcessInfo processInfo].systemUptime;
            for( ROI *r in @[rois[ 0], rois[ 3], oval, rectangle, rois[ 5]])
            {
                NSPoint handle = r.type == tOval ? NSMakePoint( r.rect.origin.x + r.rect.size.width, r.rect.origin.y + r.rect.size.height)
                    : r.type == tROI ? r.rect.origin : [r.points[ 1] point];
                long m = [r clickInROI: handle : kSide / 2. : kSide / 2. : gScale : NO];
                [r setROIMode: m == ROI_sleep ? ROI_selectedModify : m];
                for( int k = 0; k < 400; k++)
                {
                    NSPoint p = NSMakePoint( handle.x + (k % 10) * 0.25, handle.y - (k % 7) * 0.25);
                    [r mouseRoiDragged: p : 0 : gScale];
                    [r displayPointUnderMouse: p : kSide / 2. : kSide / 2. : gScale];
                }
                [r mouseRoiDragged: handle : 0 : gScale];
                [r mouseRoiUp: handle scaleValue: gScale];
                [r setROIMode: ROI_selected];
            }
            [dragTimes addObject: @(([NSProcessInfo processInfo].systemUptime - start) * 1000)];
        }
    }
    return @{@"draw_ms": draw, @"drag_ms": dragTimes};
}

int main( int argc, const char **argv) { @autoreleasepool {
    if( argc > 1 && strcmp( argv[ 1], "--probe-link") == 0) return 0;
    NSString *profile = argc > 1 ? @(argv[ 1]) : @"first";
    BOOL second = ![profile isEqualToString: @"first"];
    if( argc > 2 && strcmp( argv[ 1], "bench") != 0) dumpFolder = [@(argv[ 2]) retain];
    // The preferences the ROIs read, in the argument domain: nothing is saved.
    NSDictionary *preferences = @{
        @"ROIThickness": @2.5, @"ROIOpacity": @0.9, @"ROIColorR": @65535, @"ROIColorG": @12000, @"ROIColorB": @30000,
        @"ROITextThickness": @1, @"ROITextColorR": @60000, @"ROITextColorG": @60000, @"ROITextColorB": @0,
        @"ROIRegionThickness": @3, @"ROIRegionOpacity": @0.6, @"ROIRegionColorR": @0, @"ROIRegionColorG": @50000, @"ROIRegionColorB": @65535,
        @"ROIArrowThickness": @4, @"ROIColorRotation": @NO, @"ANNOTATIONS": @2,
        @"ROITEXTIFSELECTED": @(second), @"ROITextIfMouseIsOver": @NO, @"ROITEXTNAMEONLY": @NO,
        @"displayCobbAngle": @NO, @"ROILengthAngles": @NO,
        @"splineForROI": @(second), @"ROIDrawPlainEdge": @(second),
        @"drawROICircleCenter": @(second), @"NOINTERPOLATION": @(second), @"ROIPRIMARYMEASUREMENTONLY": @NO,
        @"ROILabelBackground": @(second), @"ROILabelBackgroundOpacity": @0.6,
        @"LabelFONTNAME": @"Helvetica", @"LabelFONTSIZE": @12, @"ROIComputeSkewnessAndKurtosis": @YES};
    NSMutableDictionary *chosen = [[preferences mutableCopy] autorelease];
    if( [profile isEqualToString: @"third"])
    {
        // The primary measurement only, some statistics hidden, labels for the ROI under the pointer.
        [chosen addEntriesFromDictionary: @{@"ROIPRIMARYMEASUREMENTONLY": @YES, @"ROITextIfMouseIsOver": @YES,
                                            @"ROILabelShowSDev": @NO, @"ROILabelShowMedian": @NO, @"ROILabelShowMin": @NO}];
    }
    if( [profile isEqualToString: @"fourth"])
        [chosen addEntriesFromDictionary: @{@"ROITEXTNAMEONLY": @YES, @"ROILabelShowMean": @NO, @"ROITEXTIFSELECTED": @NO}];
    ProbeWindow *window = setUp( chosen);

    if( [profile isEqualToString: @"scale"])
    {
        cases = [NSMutableDictionary dictionary];
        ultrasound();
        NSDictionary *checks = @{@"ultrasound": cases, @"scale": scaleLabels(), @"clicks": @[fourClicks( tDynAngle), fourClicks( tAxis)],
                                 @"edits": handEdits(), @"crossings": crossings(), @"outlines": outlineClicks(),
                                 @"scaled clicks": @[clicksAtScale( 6), clicksAtScale( 0.04)],
                                 @"brushes": @[brushClicks( 1, 4, -1), brushClicks( 4, 1, -1), brushClicks( 3, 3, -1), brushClicks( 3, 3, 4), brushClicks( 10, 10, 99)],
                                 @"text clicks": textClicks(),
                                 @"modes": @[@(ROI_drawing), @(ROI_selectedModify), @(ROI_selected)]};
        NSData *json = [NSJSONSerialization dataWithJSONObject: checks options: 0 error: nil];
        fwrite( json.bytes, 1, json.length, stdout);
        return 0;
    }

    if( argc > 2 && strcmp( argv[ 1], "bench") == 0)
    {
        NSData *json = [NSJSONSerialization dataWithJSONObject: bench( atoi( argv[ 2])) options: NSJSONWritingSortedKeys error: nil];
        fwrite( json.bytes, 1, json.length, stdout);
        return 0;
    }
    expectExactAreaOnReference();
    expectScaleOnReference( [chosen[@"ROITEXTNAMEONLY"] boolValue]);
    cases = [NSMutableDictionary dictionary];
    creation();
    twoPointTool( @"length", tMesure);
    twoPointTool( @"arrow", tArrow);
    double polygon[] = { 18.5, 19.25, 40.75, 16.5, 47.125, 38.375, 30.5, 46.25, 16.25, 36.5};
    polygonTool( @"closed polygon", tCPolygon, polygon, 5, YES);
    polygonTool( @"open polygon", tOPolygon, polygon, 5, NO);
    double pencil[] = { 20, 20, 24.5, 18.25, 30, 21, 33.75, 27.5, 31.5, 34, 25, 36.25};
    polygonTool( @"pencil", tPencil, pencil, 6, NO);
    angleTool();
    rectangleTool( @"oval", tOval);
    rectangleTool( @"rectangle", tROI);
    double dyn[] = { 10, 10, 50, 22.5, 12.5, 40, 46.25, 48.75};
    fourPointTool( @"dynamic angle", tDynAngle, dyn);
    double axis[] = { 15, 15, 45.5, 17.25, 47.75, 44.5, 13.25, 43};
    fourPointTool( @"axis", tAxis, axis);
    tagtTool();
    textTool();
    pointTool();
    brushTool();
    layerTool();
    cobb();
    ultrasound();
    mouseOver();
    volumeLength();
    [window release];

    NSData *json = [NSJSONSerialization dataWithJSONObject: @{@"cases": cases} options: NSJSONWritingSortedKeys error: nil];
    fwrite( json.bytes, 1, json.length, stdout);
    return 0;
}}
'''


# The sets of preferences the probe runs under (see its main()).
PROFILES = ('first', 'second', 'third', 'fourth')

# Changed on purpose after the reference revision: a patient-space length
# answered no to every label test, and now its label is the base class's text
# box, laid out by prepareTextualData, so a click on it hits like any other
# ROI's. With the Length tool a click on a ROI's label then selects that ROI
# instead of starting a new Length. The base class's label test leaves three
# fields behind: whether the click was in the box, the click point and the mode
# the click found. The patient-space length's own outline and handle tests do
# not touch them, so they stay until the next label test.
LABEL_RULE_CASE = 'patient-space length'
LABEL_FIELDS = ('clickInTextBox', 'clickPoint', 'previousMode')
ROI_SELECTED = 2


def with_label_rule(cases):
    """The reference's records with the patient-space length's label clicks as
    the current rule answers them; every other record is left as it is."""
    cases = json.loads(json.dumps(cases))
    carried = None
    label_clicks = 0
    for record in cases.get(LABEL_RULE_CASE, []):
        what = record.get('step', '')
        if what.endswith(' (label)') and 'state' in record:
            # The first is the probe's modes(), aimed at the centre of the
            # label's box; the other is at an endpoint, off the label.
            hit = label_clicks == 0
            label_clicks += 1
            point = what[len('click label at '):-len(' (label)')]
            # The reference answered no and left the mode as the click found it.
            carried = {'clickInTextBox': hit, 'clickPoint': point, 'previousMode': str(record['state']['mode'])}
            if hit:
                record['answer'] = str(ROI_SELECTED)
                for key in ('state', 'stateAfterDrawing'):
                    if key in record:
                        record[key]['mode'] = ROI_SELECTED
        if carried:
            for key in ('state', 'stateAfterDrawing'):
                if key in record:
                    record[key].update(carried)
    if label_clicks != 2:
        raise SystemExit(f'FAIL: the {LABEL_RULE_CASE} case made {label_clicks} label clicks, not the 2 its rule describes')
    return cases


# Changed on purpose after the reference revision: what is drawn inside a 2D
# region of an ultrasound image is measured with that region's own physical
# deltas, a length and an area alike. The reference measured it with the
# image's pixel spacing, which on an image of several such regions is that of
# one of them, and told an area of nothing where the ROI itself had no spacing.
# The probe's region is 0.0125 cm a pixel across and 1.5 cm down, its image
# 0.5 mm by 0.625 mm:
# - the line, 20 pixels by 30, was 2.125 cm and is sqrt(0.25^2 + 45^2) = 45.001 cm;
# - the rectangle, 20 pixels by 25, was 1.562 cm2 and is 0.25 cm by 37.5 cm, 9.375 cm2;
# - the oval, of radii 6 and 8 pixels, is 0.15 cm by 24 cm across, pi x 0.075 x 12 = 2.827 cm2.
# The polygons and the brush follow the same scale. A label's text changes, and
# with it its box and the picture that shows it.
# Crossing a region uses the Euclidean pixel distance (55 by 30), never
# the image aspect. Time and frequency deltas are local to their own panel
# even when the image itself lacks spatial spacing.
US_REGION_EXPECTED = {'US length in 2D': 'Length: 45.001 cm',
                      'US length across': 'Length: 62.650 px',
                      'US rectangle across': 'Area: 500.000 px² (W: 20.000 px H: 25.000 px)',
                      'US length in M-mode': 'Length: X=0.312 sec, Y=1.125 m/sec',
                      'US length in spectral': 'Length: X=0.312 unknown, Y=37.500 hertz',
                      'US rectangle in 2D': 'Area: 9.375 cm\u00b2 (W: 0.250 cm H: 37.500 cm)',
                      'US oval in 2D': 'Area: 2.827 cm\u00b2 (W: 0.150 cm H: 24.000 cm)'}
# The physical reference is (0.25, -2) at (35, 5) and (35, 37). Removing
# the image spacing leaves each panel's own time and vertical axis intact.
US_POINT_EXPECTED = {
    'US point in M-mode': ['2D Pos: X:0.312 sec Y:-69.500 cm/sec'] * 2,
    'US point in spectral': ['2D Pos: X:0.438 unknown Y:-21.500 hertz'] * 2,
    'US point with positive delta': ['2D Pos: X:0.438 unknown Y:17.500 hertz'],
    'US point without X reference': ['2D Pos: X:n/a unknown Y:-21.500 hertz',
                                     '2D Pos: X:n/a unknown Y:n/a hertz',
                                     '2D Pos: X:0.438 unknown Y:n/a hertz'],
}
US_REGION_CASES = (*US_REGION_EXPECTED, *US_POINT_EXPECTED, 'US polygon in 2D', 'US open polygon in 2D', 'US brush in 2D')
MEASURES = ('Area:', 'Length:')
LABEL_PICTURE_FIELDS = ('labelRects', 'lit', 'hash', 'bounds', 'overlayItems')


def with_region_scale(cases, current, seen):
    """The reference's records with ultrasound lengths, areas and positions
    as the current run tells them, where both tell the same measure and
    only its value differs; the picture of a step whose label changed is the
    current one's where it shows the label. Nothing else is touched. `seen`
    collects the lines the current run told for the cases worked out by hand."""
    for name in US_REGION_CASES:
        now = current.get(name, [])
        for index, record in enumerate(cases.get(name, [])):
            if index >= len(now):
                continue
            relabelled = False
            for key in ('state', 'stateAfterDrawing'):
                before = record.get(key, {}).get('textualBoxLines') if isinstance(record.get(key), dict) else None
                after = now[index].get(key, {}).get('textualBoxLines') if isinstance(now[index].get(key), dict) else None
                if not before or not after or len(before) != len(after):
                    continue
                for line, (old, new) in enumerate(zip(before, after)):
                    if isinstance(new, str):
                        seen.setdefault(name, set()).add(new)
                    if old == new or not isinstance(old, str) or not isinstance(new, str):
                        continue
                    if name in US_POINT_EXPECTED:
                        changed = line == 3 and old.startswith('2D Pos:') and new in US_POINT_EXPECTED[name]
                    else:
                        changed = old.startswith(MEASURES) and old.split(':')[0] == new.split(':')[0]
                    if changed:
                        before[line] = new
                        relabelled = True
            if relabelled and isinstance(record.get('picture'), dict):
                for field in LABEL_PICTURE_FIELDS:
                    if field in now[index].get('picture', {}):
                        record['picture'][field] = now[index]['picture'][field]
    return cases


# Changed on purpose after the reference revision, two rules of the length an
# open polygon has through the slices its vertices were clicked on:
# - a point added on the outline of a polygon goes in with the slice on
#   screen. The reference added the point alone, which left one slice fewer
#   than points: the length through the slices then paired each later point
#   with the slice of the one before and left the last vertex out, and a point
#   deleted afterwards took the slice of another with it, or none;
# - the 3D length is told for a smoothed outline too, measured along the
#   spline. The reference told none when the outline was smoothed.
# The slices are told as the description of an array, one number a line. The
# picture of a step whose label changed is the current one's.
POINT_SLICE_CASES = ('closed polygon', 'open polygon', 'pencil')
THROUGH_SLICES = '3D Length:'


def slices_of(description):
    return re.findall(r'-?\d+', description) if isinstance(description, str) else None


def with_length_through_slices(cases, current):
    """The reference's records with the slices of the current run from the
    step that adds a point on the outline on, where the current run tells a
    slice for each point (at that step, the reference's are those without one
    of them); and with the 3D length the current run tells, where the
    reference tells another or none. Nothing else is touched."""
    for name in POINT_SLICE_CASES:
        now = current.get(name, [])
        added = False
        for index, record in enumerate(cases.get(name, [])):
            if index >= len(now):
                continue
            relabelled = False
            for key in ('state', 'stateAfterDrawing'):
                before, after = record.get(key), now[index].get(key)
                if not isinstance(before, dict) or not isinstance(after, dict):
                    continue
                old, new = slices_of(before.get('zPositions')), slices_of(after.get('zPositions'))
                if old is not None and new is not None and old != new and len(new) == len(after.get('points', [])):
                    if added or (len(new) == len(old) + 1 and any(new[:i] + new[i + 1:] == old for i in range(len(new)))):
                        added = True
                        before['zPositions'] = after['zPositions']
                lines, told = before.get('textualBoxLines'), after.get('textualBoxLines')
                if not isinstance(lines, list) or not isinstance(told, list):
                    continue
                for line, becomes in enumerate(told):
                    was = lines[line] if line < len(lines) else None
                    if (isinstance(becomes, str) and becomes.startswith(THROUGH_SLICES) and was != becomes
                            and (was is None or was == '<nil>' or (isinstance(was, str) and was.startswith(THROUGH_SLICES)))
                            and line <= len(lines)):
                        lines[line:line + 1] = [becomes]
                        relabelled = True
            if relabelled and isinstance(record.get('picture'), dict):
                for field in LABEL_PICTURE_FIELDS:
                    if field in now[index].get('picture', {}):
                        record['picture'][field] = now[index]['picture'][field]
    return cases


# Changed on purpose after the reference revision: the second angle of the
# two-line ROI of type 27 (the dynamic angle, now the Cobb's Angle tool) is the
# other angle its lines make, 180° less the acute one its first line tells; the
# reference told 360° less it. The line is taken from the current run where
# both runs tell the second angle and each value is the one its rule gives for
# the first angle the current run tells; the picture of a step whose label
# changed is the current one's.
FIRST_ANGLE = 'Angle: '
SECOND_ANGLE = 'Angle 2: '


def degrees(line, prefix):
    told = re.fullmatch(re.escape(prefix) + r'(-?\d+(?:\.\d+)?)\u00b0', line) if isinstance(line, str) else None
    return float(told.group(1)) if told else None


def with_supplementary_angle(cases, current, seen):
    """The reference's records with the second angle of a two-line ROI as the
    current run tells it, where both runs tell it and their values are 360° and
    180° less the first angle; `seen` collects the cases where that happened.
    A step that only draws the ROI again (not highlighted) records no state:
    its label is the one of the step before it, and so is its picture's rule.
    Nothing else is touched."""
    for name, records in cases.items():
        now = current.get(name, [])
        relabelled = False
        for index, record in enumerate(records):
            if index >= len(now):
                continue
            # Without a state of its own, the step keeps the answer of the one before.
            if any(isinstance(record.get(key), dict) for key in ('state', 'stateAfterDrawing')):
                relabelled = False
            for key in ('state', 'stateAfterDrawing'):
                before, after = record.get(key), now[index].get(key)
                if not isinstance(before, dict) or not isinstance(after, dict):
                    continue
                lines, told = before.get('textualBoxLines'), after.get('textualBoxLines')
                if not isinstance(lines, list) or not isinstance(told, list) or len(lines) != len(told):
                    continue
                acute = next((degrees(line, FIRST_ANGLE) for line in told if degrees(line, FIRST_ANGLE) is not None), None)
                for line, (was, becomes) in enumerate(zip(lines, told)):
                    old, new = degrees(was, SECOND_ANGLE), degrees(becomes, SECOND_ANGLE)
                    if acute is None or old is None or new is None or was == becomes:
                        continue
                    if abs(old - (360 - acute)) <= 0.011 and abs(new - (180 - acute)) <= 0.011:
                        lines[line] = becomes
                        relabelled = True
                        seen.add(name)
            if relabelled and isinstance(record.get('picture'), dict):
                for field in LABEL_PICTURE_FIELDS:
                    if field in now[index].get('picture', {}):
                        record['picture'][field] = now[index]['picture'][field]
    return cases


# Changed on purpose after the reference revision: whether a ROI shows its
# label is the ROI's own choice, which the ROI panel writes, and drawing an
# angle no longer writes it. The reference's drawing turned the choice off
# while the angle had not its three points and on again with the third; an
# angle without its three points now draws no label whatever the choice is,
# so the pictures are the same. The reference's records are compared with the
# choice as the current run tells it, where the reference's own rule explains
# its value: after a drawing, the angle has not three points; before one, the
# drawing before it left the choice off.
LABEL_CHOICE_CASE = 'angle'
LABEL_CHOICE = 'displayTextualData'


def with_label_choice(cases, current, seen):
    """The reference's records of an angle with the label choice as the
    current run keeps it, where the reference's drawing had turned it off;
    `seen` collects the steps where that happened. Nothing else is touched."""
    now = current.get(LABEL_CHOICE_CASE, [])
    left = None
    for index, record in enumerate(cases.get(LABEL_CHOICE_CASE, [])):
        for key in ('state', 'stateAfterDrawing'):
            before = record.get(key)
            after = now[index].get(key) if index < len(now) else None
            if not isinstance(before, dict):
                continue
            told = before.get(LABEL_CHOICE)
            explained = left == '0' if key == 'state' else len(before.get('points', ())) != 3
            if key == 'stateAfterDrawing':
                left = told
            if told == '0' and isinstance(after, dict) and after.get(LABEL_CHOICE) == '1' and explained:
                before[LABEL_CHOICE] = '1'
                seen.add((index, key))
    return cases


# Changed on purpose after the reference revision: hiding a ROI, or showing it
# again, tells the observers of the ROIs once. The reference only drew again.
# These steps are the first ones recorded after each switch.
VISIBILITY_STEPS = ('hidden', 'locked move')


def with_visibility_told(cases):
    """The reference's records with the change a switch of visibility posts."""
    for records in cases.values():
        for record in records:
            if record.get('step') in VISIBILITY_STEPS:
                record['notifications'] = [f'OsirixROIChangeNotification {record["state"]["name"]}'] + record['notifications']
    return cases


# Changed on purpose after the reference revision: a point added on an outline
# that is not smoothed goes after the segment clicked, and a closed outline is
# tested on its closing segment too, where the point goes last. The reference
# knew no segment without the spline: the point went second wherever the click
# was, and the closing segment added none. These are the last steps of their
# cases, told apart by their names; the reference's are not compared.
LATER_SEGMENT_STEPS = ('add a point on a later segment', 'add a point on the closing segment')


def without_later_segments(cases):
    return {name: [record for record in records if record.get('step') not in LATER_SEGMENT_STEPS]
            for name, records in cases.items()}


def later_segment_failures(profile, cases, exercised):
    """What the current run answers at the steps of the later segments: the
    point is at the place expected, or, on a smoothed outline, the chord's
    middle may be off the curve and add none. `exercised` collects the steps
    an outline that is not smoothed placed right."""
    failures = []
    for name, records in cases.items():
        for record in records:
            if record.get('step') not in LATER_SEGMENT_STEPS:
                continue
            told = re.fullmatch(r'spline=(\d) at=(-?\d+) expected=(\d+)', record.get('answer', ''))
            if not told:
                failures.append(f'{profile} preferences: {name}: {record["step"]} answers {record.get("answer")!r}')
                continue
            smoothed, at, expected = (int(group) for group in told.groups())
            if at == expected:
                if not smoothed:
                    exercised.add(record['step'])
            elif not (smoothed and at == -1):
                failures.append(f'{profile} preferences: {name}: {record["step"]}: the point is at {at}, not {expected} '
                                f'({"smoothed" if smoothed else "not smoothed"})')
    return failures


def main():
    failures = []
    log = []
    with tempfile.TemporaryDirectory(prefix='horos-roi-interaction-') as tmp:
        tmp = Path(tmp)
        folders = {'reference': keep / 'reference' if keep else tmp / 'reference',
                   'current': keep / 'current' if keep else tmp / 'current'}
        harnesses = {}
        for label, revision in (('reference', reference), ('current', roi_harness.WORKTREE)):
            if scale_only and label == 'reference':
                continue
            try:
                harnesses[label] = roi_harness.build(revision, folders[label], PROBE, log=log)
            except LookupError as error:
                print(f'skipped: {error}', file=sys.stderr)
                sys.exit(roi_harness.SKIPPED)
            except (subprocess.CalledProcessError, RuntimeError) as error:
                detail = (error.stderr.decode(errors='replace')[-4000:]
                          if isinstance(error, subprocess.CalledProcessError) and error.stderr else str(error))
                print(f'FAIL: the {label} harness ({revision}) did not build: {detail}')
                sys.exit(1)
        if not keep:
            result = subprocess.run([str(harnesses['current']), 'scale'], capture_output=True, text=True, timeout=90)
            if result.returncode:
                sys.exit(f'FAIL: the scale probe exited with {result.returncode}: {result.stderr[-3000:]}')
            checks = json.loads(result.stdout)
            for case, positions in US_POINT_EXPECTED.items():
                actual = [s['stateAfterDrawing']['textualBoxLines'][3] for s in checks['ultrasound'][case]]
                if actual != positions:
                    sys.exit(f'FAIL: {case} expected {positions!r}, got {actual!r}')
            print(f'PASS: {sum(map(len, US_POINT_EXPECTED.values()))} drawn ultrasound point positions')
            # The fourth press completes the two lines and holds its point, which the
            # drag moves alone; the reference waited there for one more click.
            drawing, held, selected = checks['modes']
            clicks = [f'1 {drawing} {drawing}'] * 3 + [f'0 {held} {selected}', '4,10', '24,10', '4,30', '30,40']
            for name, told in zip(("Cobb's Angle", 'Axis'), checks['clicks']):
                if told != clicks:
                    sys.exit(f'FAIL: {name} drawn click by click: expected {clicks!r}, got {told!r}')
            print("PASS: the fourth click ends a Cobb's Angle and an Axis, and its point goes with the mouse")
            wrong = {name: told for name, told in checks['edits'].items()
                     if told != ('morphing generated' if name.startswith('generated') else '')}
            if wrong or len(checks['edits']) != 10:
                sys.exit(f'FAIL: the mark of a generated contour after {wrong or checks["edits"]!r}')
            print("PASS: a generated contour is the user's after 5 edits by hand, and stays generated after 5 other changes")
            crossings = ['40,20 20x10 | 40,30 20x10 | 40,20 20x10 | 20,20 20x10', '40,20 20x10 | 40,10 20x10 | 40,20 20x10 | 20,20 20x10',
                         '0,20 20x10 | 0,10 20x10 | 0,20 20x10 | 20,20 20x10', '0,20 20x10 | 0,30 20x10 | 0,20 20x10 | 20,20 20x10']
            if checks['crossings'] != crossings:
                sys.exit(f'FAIL: a rectangle whose corners are dragged past the opposite sides and back: expected {crossings!r}, got {checks["crossings"]!r}')
            print('PASS: a rectangle turns over the side a corner is dragged past, for the four corners, and comes back')
            outlines = ['4 5 6', '4 4 4'] * 3
            if checks['outlines'] != outlines:
                sys.exit(f'FAIL: the points of a closed polygon, an open one and a pencil, each not locked and locked, after three clicks '
                         f'on the outline: expected {outlines!r}, got {checks["outlines"]!r}')
            print('PASS: the second click on an outline adds a point there, and none when the ROI is locked')
            found = [f'{kind}: none none line handle' for kind in ('length', 'arrow', 'rectangle', 'oval', 'closed polygon', 'open polygon', 'pencil')]
            if checks['scaled clicks'] != [found] * 2:
                sys.exit(f'FAIL: a click far from a measure, at the corner of the image, on its line and on a handle, at 6 and at 0.04 pixels of the screen '
                         f'a pixel of the image: expected {found!r}, got {checks["scaled clicks"]!r}')
            print('PASS: only a click on the line or a handle finds a measure, in a very reduced image too')
            hits = ['1x4: 4 and 0', '4x1: 4 and 0', '3x3: 9 and 0', '3x3: 8 and 0', '10x10: 99 and 0']
            if checks['brushes'] != hits:
                sys.exit(f'FAIL: the painted pixels, and the others, that select a brush: expected {hits!r}, got {checks["brushes"]!r}')
            print('PASS: every painted pixel of a brush selects it, on the last column and row too, and no other does')
            views = ('0', '90', '45', '180', '0 x', '0 y', '30 x', '90 y')
            texts = [f'{name}: wide 15 and 0' for name in views] + ['one pixel a point: scanned, 0 changed']
            if checks['text clicks'] != texts:
                sys.exit(f'FAIL: the clicks on the letters of a text, and those around it, that select it in a view turned and mirrored: '
                         f'expected {texts!r}, got {checks["text clicks"]!r}')
            print('PASS: a text is selected by a click on any of its letters and by none around it, however the view is turned or mirrored')
            lines = checks['scale']
            expected = [('Unknown', 'Scale ?'), ('Unknown', 'Length 1: 1.000 cm · Scale ? Length 2: 1.500 cm · Scale ?'), ('Pixels', '20.000 px'), ('US 1', '1.000 cm · US 1'),
                        ('US 2', '2.000 cm · US 2'), ('Pixels', '20.000 px'),
                        ('US 1', '1.000 cm²'), ('US 2', '2.000 cm²'), ('Pixels', '200.000 px²'),
                        ('Pixels', '20.000 px'), ('US 1', '1.000 cm · US 1'),
                        ('', 'A: 20.000 px B: 1.000 cm C: 2.000 cm B-C: 12.000 px'),
                        ('Pixels', 'Length 1: 1.000 cm · US 1 Length 2: 2.000 cm · US 2'),
                        ('US 2', 'Length 1: 2.000 cm · US 2 Length 2: 2.000 cm · US 2'),
                        ('Pixels', 'Length 1: 1.000 cm · US 1 Length 2: 20.000 px'),
                        ('US 1', 'Length: 16.000 cm'), ('Pixels', ' px²')]
            if len(lines) != len(expected):
                sys.exit(f'FAIL: expected {len(expected)} scale checks, got {lines!r}')
            for (code, text), (source, value) in zip(lines, expected):
                if code != source or value not in text or (source.startswith('US') and ' · ' + source not in text):
                    sys.exit(f'FAIL: expected {source!r} and {value!r} in the scale check, got {code!r} and {text!r}')
            if 'Length:' not in lines[-1][1] or ' px ' not in lines[-1][1] or ' cm' in lines[-1][1]:
                sys.exit(f'FAIL: smoothed contour crossed the panel and still shows physical length: {lines[-1]!r}')
            print(f'PASS: {len(expected)} scale checks covering missing spacing, two US panels, CPR, TAGT, the two-line angle and splines')
            if scale_only:
                return
        if keep:
            for harness in harnesses.values():
                print(harness)
            return
        outputs = {}
        for label, harness in harnesses.items():
            for profile in PROFILES:
                argv = [str(harness), profile]
                if dump:
                    (dump / label / profile).mkdir(parents=True, exist_ok=True)
                    argv.append(str(dump / label / profile))
                result = subprocess.run(argv, capture_output=True, text=True, timeout=900)
                if result.returncode:
                    if 'window' in result.stderr.lower() and 'server' in result.stderr.lower():
                        print('skipped: no window server session for the overlay view', file=sys.stderr)
                        sys.exit(roi_harness.SKIPPED)
                    print(f'FAIL: the {label} probe ({profile}) ended with {result.returncode}: {result.stderr[-3000:]}')
                    sys.exit(1)
                outputs[(label, profile)] = json.loads(result.stdout)['cases']
        steps = 0
        region_lines = {}
        later_segments = set()
        second_angles = set()
        label_choices = set()
        for profile in PROFILES:
            b = outputs[('current', profile)]
            failures += later_segment_failures(profile, b, later_segments)
            a = without_later_segments(with_label_choice(with_supplementary_angle(with_length_through_slices(
                with_region_scale(with_label_rule(with_visibility_told(outputs[('reference', profile)])), b, region_lines), b), b, second_angles),
                b, label_choices))
            b = without_later_segments(b)
            steps += sum(len(v) for v in a.values())
            for problem in roi_harness.diff(a, b):
                failures.append(f'{profile} preferences: differs from the reference: {problem}')
            # The probe must have drawn something: an empty canvas proves nothing.
            lit = [s for v in b.values() for s in v if isinstance(s, dict) and s.get('picture', {}).get('lit')]
            if len(lit) < 300:
                failures.append(f'{profile} preferences: only {len(lit)} steps drew anything')
    for step in LATER_SEGMENT_STEPS:
        if step not in later_segments:
            failures.append(f'no outline that is not smoothed placed a point right at the step «{step}»')
    if not second_angles:
        failures.append('no two-line ROI told its second angle as 180\u00b0 less the first')
    if not label_choices:
        failures.append('no angle kept its label choice where the reference\'s drawing turned it off')
    for name, line in US_REGION_EXPECTED.items():
        if line not in region_lines.get(name, set()):
            failures.append(f'the {name} case does not tell {line}, its measure by the region\'s own scale')
    for failure in failures[:80]:
        print('FAIL:', failure)
    if failures:
        print(f'{len(failures)} differences in all')
        sys.exit(1)
    print(f'PASS: {len(outputs[("current", "first")])} ROI scenarios, {steps} steps under four sets of preferences, '
          f'draw, pick, move, resize and label exactly as {reference} does ({"; ".join(log)})')


main()
