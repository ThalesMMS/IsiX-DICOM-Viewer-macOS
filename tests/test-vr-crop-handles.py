#!/usr/bin/env python3
"""The VR crop box stays within reach: its button on the bar, its handles large
enough to see and to take.

- The «Crop» toolbar item is the only way to the box. ToolbarPolicy.prepare
  raises every item with a control to .high, and together they can be wider
  than a notebook's window, so a plain button at the standard priority went to
  the overflow menu first. The item asks for .high itself, and prepare only
  ever raises a priority. These are source checks.
- The box (HorosBoxWidget, IsiXVTKVolumeInteraction.mm) sizes its handles by
  the volume, a few pixels on a large display. It draws each one at
  HorosCropHandleFloorPoints at least, at the render window's DPI (the VR view
  keeps it at 72 times its backing scale, on every size or scale change and
  before each render), inside a dark ring of one pixel, and picks it on the
  same disc, ring included. Where handles overlap, the one drawn on top is the
  one picked.

The box's production code (its handles' placement, radius, pick and drawing,
with the projection calls of HorosVRInteractor) is compiled here against
stand-in VTK types: a renderer with a sheared orthographic projection, whose
render window has a size and a DPI, and a canvas that records the discs Draw
paints. The run draws the box at 1x and 2x, zoomed in and out, with a handle
moving, and on a box a few pixels across whose handles all overlap; for every
pixel around it, the handle painted on top must be the one PickHandle takes,
and none where nothing is painted.

`<git revision>` as an optional argument reads the adapter from that revision,
the negative control.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
failures = []


def need(condition, message):
    if not condition:
        failures.append(message)


def read(path):
    if len(sys.argv) > 1:
        return subprocess.check_output(['git', '-C', str(root), 'show', sys.argv[1] + ':' + path]).decode('utf-8')
    return (root / path).read_text(encoding='utf-8')


def swift_method(text, signature):
    """A method of a Swift extension: to the line that closes it at the
    extension's indentation; '' when absent."""
    at = text.find(signature)
    return text[at:text.index('\n    }\n', at)] if at >= 0 else ''


def braced(text, start):
    """The text from `start` to the brace that closes the first one after it."""
    at = text.index(start)
    depth, index = 0, text.index('{', at)
    while True:
        if text[index] == '{':
            depth += 1
        elif text[index] == '}':
            depth -= 1
            if depth == 0:
                return text[at:index + 1]
        index += 1


# The toolbar item.
toolbar = read('Horos/Sources/VRController+Toolbar.swift')
crop_case = re.search(r'case Self\.croppingItem:\n(.*?)\n        case ', toolbar, re.S)
need(crop_case and 'showCropCube' in crop_case.group(1)
     and re.search(r'^\s*item\.visibilityPriority = \.high$', crop_case.group(1), re.M),
     'the Crop item must ask for .high visibility priority when it is built')
policy = read('Horos/Sources/ToolbarPolicy.swift')
prepare = swift_method(policy, 'public static func prepare(_ item: NSToolbarItem?)')
assignments = re.findall(r'item\.visibilityPriority = ([^\n]+)', prepare)
need(prepare and assignments == ['.high']
     and 'item.visibilityPriority.rawValue < NSToolbarItem.VisibilityPriority.high.rawValue' in prepare,
     'ToolbarPolicy.prepare must only raise priorities, never lower the Crop item\'s')

# The DPI the box reads: the VR view keeps it at 72 times its backing scale,
# whenever its size or scale changes.
render = read('Horos/Sources/VRView+Render.swift')
prepare_window = swift_method(render, 'func prepareRenderWindow() -> Bool')
need('vtk.setWindowWidth(width, height: height, dpi: lround(72.0 * Double(scale)))' in prepare_window,
     'the VR view must set its render window\'s DPI at 72 times its backing scale')
need('prepareRenderWindow()' in swift_method(render, 'override func viewDidChangeBackingProperties()'),
     'the VR view must set its render window\'s DPI again when its backing scale changes')

# The box, compiled and run.
adapter_path = 'Horos/Sources/Adapters/VTK/'
interaction = read(adapter_path + 'IsiXVTKVolumeInteraction.mm')
header = read(adapter_path + 'IsiXVTKVolumeInteraction.hpp')
presenter = read(adapter_path + 'IsiXVTKFramePresenter.h')
try:
    production = '\n'.join(
        [re.search(r'^static const int BoxFaces\[6\]\[4\].*$', interaction, re.M).group(0),
         re.search(r'^static const int BoxEdges\[12\]\[2\].*$', interaction, re.M).group(0)]
        + [braced(interaction, signature) for signature in (
            'void HorosVRInteractor::ComputeWorldToDisplay(',
            'void HorosVRInteractor::ComputeDisplayToWorld(',
            'HorosBoxWidget::HorosBoxWidget()',
            'HorosBoxWidget::~HorosBoxWidget()',
            'vtkRenderer *HorosBoxWidget::CurrentRenderer()',
            'void HorosBoxWidget::PlaceWidget(double bds[6])',
            'void HorosBoxWidget::PositionHandles()',
            'void HorosBoxWidget::ComputeNormals()',
            'double HorosBoxWidget::HandleRadius()',
            'double HorosBoxWidget::HandleDisplayRadius(',
            'int HorosBoxWidget::PickHandle(',
            'void HorosBoxWidget::Draw(')])
except (AttributeError, ValueError) as error:
    production = None
    failures.append('the box\'s drawing and picking are missing from IsiXVTKVolumeInteraction.mm: %s' % error)

STUB_OBJECT = r'''
#pragma once
// What the box needs of vtkObject: a virtual destructor and Delete.
class vtkObject { public: virtual ~vtkObject() {} void Delete() { delete this; } };
#define vtkTypeMacro(thisClass, superclass) typedef superclass Superclass
'''
STUB_COMMAND = '#pragma once\n#include <vtkObject.h>\nclass vtkCommand : public vtkObject {};\n'

HARNESS = r'''
#import <Foundation/Foundation.h>
#import "IsiXVTKFramePresenter.h"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <set>
#include <utility>
#include <vector>
#include <vtkObject.h>
#include <vtkCommand.h>

// Stand-in VTK types: a sheared orthographic camera looking down -z, `Scale`
// display pixels a world unit, the view's centre at the window's; display z
// grows away from the eye, as VTK's does.
class vtkRenderWindow { public: int Size[2] = {800, 600}; int DPI = 72;
    int *GetSize() { return Size; } int GetDPI() { return DPI; } };
class vtkCamera { public: void GetViewUp(double up[3]) { up[0] = 0; up[1] = 1; up[2] = 0; } };
class vtkProperty { public: double Colour[3] = {1, 1, 1};
    static vtkProperty *New() { return new vtkProperty; } void Delete() { delete this; }
    void SetColor(double r, double g, double b) { Colour[0] = r; Colour[1] = g; Colour[2] = b; }
    void GetColor(double c[3]) { for (int k = 0; k < 3; k++) c[k] = Colour[k]; } };
class vtkProp3D {};
class vtkMath { public: static double Normalize(double v[3]) {
    double n = std::sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
    if (n != 0) for (int k = 0; k < 3; k++) v[k] /= n;
    return n; } };
static const double Shear = 0.3;
class vtkRenderer { public:
    vtkRenderWindow Window; vtkCamera Camera; double Viewport[4] = {0, 0, 1, 1}, Scale = 1;
    double World[4] = {0, 0, 0, 1}, Display[3] = {0, 0, 0};
    double cx() { return Window.Size[0] / 2.0; } double cy() { return Window.Size[1] / 2.0; }
    void SetWorldPoint(double x, double y, double z, double w) { World[0] = x; World[1] = y; World[2] = z; World[3] = w; }
    void WorldToDisplay() { double x = World[0] / World[3], y = World[1] / World[3], z = World[2] / World[3];
        Display[0] = cx() + Scale * (x + Shear * z); Display[1] = cy() + Scale * y; Display[2] = 0.5 - z / 1000.0; }
    void GetDisplayPoint(double d[3]) { for (int k = 0; k < 3; k++) d[k] = Display[k]; }
    void SetDisplayPoint(double x, double y, double z) { Display[0] = x; Display[1] = y; Display[2] = z; }
    void DisplayToWorld() { double z = (0.5 - Display[2]) * 1000.0;
        World[0] = (Display[0] - cx()) / Scale - Shear * z; World[1] = (Display[1] - cy()) / Scale; World[2] = z; World[3] = 1; }
    void GetWorldPoint(double w[4]) { for (int k = 0; k < 4; k++) w[k] = World[k]; }
    vtkRenderWindow *GetRenderWindow() { return &Window; }
    vtkCamera *GetActiveCamera() { return &Camera; }
    double *GetViewport() { return Viewport; } };

// The box's own state is set here as the adapter's calls would leave it.
#define private public
#define protected public
#include "IsiXVTKVolumeInteraction.hpp"
#undef private
#undef protected

HorosBoxWidget *HorosBoxWidget::New() { return new HorosBoxWidget; }
void HorosVRInteractor::RemoveWidget(HorosBoxWidget *) {}

PRODUCTION

// The discs Draw paints, in order.
struct Dot { double x, y, size, colour[3]; bool smooth; };
static std::vector<Dot> Dots;
static std::vector<double> Pending;
static double Colour[3], PointSize;
static uint32_t Mode;
static bool Smooth;

@interface RecordingCanvas : NSObject <IsiXVTKLineCanvas>
@end
@implementation RecordingCanvas
- (void)begin:(uint32_t)mode { Mode = mode; Pending.clear(); }
- (void)end
{
    if (Mode == 0)
        for (size_t k = 0; k + 1 < Pending.size(); k += 2)
            Dots.push_back({Pending[k], Pending[k + 1], PointSize, {Colour[0], Colour[1], Colour[2]}, Smooth});
}
- (void)vertexX:(CGFloat)x y:(CGFloat)y { Pending.push_back(x); Pending.push_back(y); }
- (void)colorR:(CGFloat)r g:(CGFloat)g b:(CGFloat)b a:(CGFloat)a { Colour[0] = r; Colour[1] = g; Colour[2] = b; }
- (void)lineWidth:(CGFloat)width {}
- (void)pointSize:(CGFloat)size { PointSize = size; }
- (void)enable:(uint32_t)capability { if (capability == 0x0B10) Smooth = true; }
- (void)disable:(uint32_t)capability { if (capability == 0x0B10) Smooth = false; }
- (void)blendSource:(uint32_t)source destination:(uint32_t)destination {}
@end

static int Failures = 0;
static void check(bool condition, const char *what, const char *scene)
{
    if (!condition) { std::printf("FAIL (%s): %s\n", scene, what); Failures++; }
}
static bool near(double a, double b, double tolerance = 1e-3) { return std::fabs(a - b) <= tolerance; }

/// Draws `box` and checks its handles: drawn at `expected` radius (each a dark
/// ring of the outline's width, then its disc), the moving one red, and for
/// every pixel around them the one painted on top is the one PickHandle
/// takes. Returns the pixels two handles or more cover.
static int checkBox(HorosBoxWidget *box, vtkRenderer &renderer, double expected, const char *scene)
{
    Dots.clear();
    RecordingCanvas *canvas = [RecordingCanvas new];
    box->Draw(canvas);
    check(Dots.size() == 14, "seven handles are painted, each a ring and a disc", scene);
    if (Dots.size() != 14) return 0;

    // Each pair: the ring, black, one outline wider than the disc, then the disc.
    double centres[7][3];
    for (int i = 0; i < 7; i++)
        HorosVRInteractor::ComputeWorldToDisplay(&renderer, box->Points[8 + i][0], box->Points[8 + i][1], box->Points[8 + i][2], centres[i]);
    std::vector<int> painted;
    for (size_t k = 0; k < 14; k += 2)
    {
        const Dot &ring = Dots[k], &disc = Dots[k + 1];
        int handle = -1;
        for (int i = 0; i < 7; i++)
            if (near(ring.x, centres[i][0]) && near(ring.y, centres[i][1])) handle = i;
        check(handle >= 0 && ring.x == disc.x && ring.y == disc.y, "a ring and its disc are at a handle's centre", scene);
        if (handle < 0) return 0;
        painted.push_back(handle);
        check(ring.colour[0] == 0 && ring.colour[1] == 0 && ring.colour[2] == 0, "the ring is black", scene);
        bool red = disc.colour[0] == 1 && disc.colour[1] == 0 && disc.colour[2] == 0;
        bool green = disc.colour[0] == 0 && disc.colour[1] == 1 && disc.colour[2] == 0;
        check(handle == box->CurrentHandle ? red : green, "the moving handle is red, the others green", scene);
        check(ring.smooth && disc.smooth, "the handles are round", scene);
        check(near(disc.size, 2 * expected), "the disc has the handle's radius", scene);
        check(near(ring.size, disc.size + 2 * HorosCropHandleOutline), "the ring is the outline wider", scene);
    }
    std::vector<int> sorted = painted;
    std::sort(sorted.begin(), sorted.end());
    check(std::unique(sorted.begin(), sorted.end()) == sorted.end(), "each handle is painted once", scene);

    // What shows is what takes the click: every pixel within a few of a
    // handle's ring, once.
    std::set<std::pair<int, int>> pixels;
    int around = (int)std::ceil(expected + HorosCropHandleOutline + 3);
    for (int i = 0; i < 7; i++)
        for (int x = (int)std::floor(centres[i][0]) - around; x <= (int)std::ceil(centres[i][0]) + around; x++)
            for (int y = (int)std::floor(centres[i][1]) - around; y <= (int)std::ceil(centres[i][1]) + around; y++)
                pixels.insert({x, y});
    int overlapping = 0, covered = 0, mismatches = 0;
    for (const auto &pixel : pixels)
        {
            int x = pixel.first, y = pixel.second;
            int top = -1, under = 0;
            bool edge = false;
            for (size_t k = 0; k < 14; k += 2)
            {
                double distance = std::hypot(x - Dots[k].x, y - Dots[k].y), reach = Dots[k].size / 2;
                if (std::fabs(distance - reach) < 1e-3) edge = true;
                if (distance <= reach) { top = painted[k / 2]; under++; }
            }
            if (edge) continue;
            double pick[3] = {0, 0, 0};
            int picked = box->PickHandle(x, y, pick);
            if (top >= 0) covered++;
            if (under > 1) overlapping++;
            if (picked != top)
            {
                if (mismatches++ < 3) std::printf("  at (%d, %d) handle %d shows and handle %d is picked\n", x, y, top, picked);
            }
            else if (picked >= 0)
                check(pick[0] == box->Points[8 + picked][0] && pick[1] == box->Points[8 + picked][1]
                      && pick[2] == box->Points[8 + picked][2], "the pick is the handle's centre", scene);
        }
    check(mismatches == 0, "the handle painted on top is the one picked, and none where none is painted", scene);
    check(covered > 0, "the handles cover pixels", scene);
    return overlapping;
}

int main()
{
    vtkRenderer renderer;
    HorosBoxWidget *box = HorosBoxWidget::New();
    // As the adapter makes it (IsiXVTKVolumePipeline.mm).
    box->GetHandleProperty()->SetColor(0, 1, 0);
    box->SetPlaceFactor(1.0);
    box->SetHandleSize(0.005);
    double bounds[6] = {-40, 40, -30, 30, -20, 20};
    box->PlaceWidget(bounds);
    box->Renderer = &renderer;
    box->Enabled = 1;
    const double sphere = 0.005 * 1.5 * std::sqrt(80.0 * 80.0 + 60.0 * 60.0 + 40.0 * 40.0);

    // 1x: a sphere of under a pixel is drawn at the floor, 10 points.
    check(sphere < 1, "the stand-in's handles project to under a pixel", "setup");
    renderer.Window.DPI = 72;
    int overlapping = checkBox(box, renderer, 5, "1x");
    check(overlapping > 0, "the face handles in front of and behind the middle one overlap it", "1x");

    // 2x, the same picture in twice the pixels: still 10 points.
    renderer.Window.Size[0] = 1600; renderer.Window.Size[1] = 1200; renderer.Window.DPI = 144; renderer.Scale = 2;
    checkBox(box, renderer, 10, "2x");

    // Back to 1x, with nothing told to the box but the window's DPI.
    renderer.Window.Size[0] = 800; renderer.Window.Size[1] = 600; renderer.Window.DPI = 72; renderer.Scale = 1;
    checkBox(box, renderer, 5, "back to 1x");

    // Zoomed in: a sphere larger than the floor keeps its size.
    renderer.Scale = 40;
    check(sphere * 40 > 5, "the zoomed handles project beyond the floor", "setup");
    checkBox(box, renderer, sphere * 40, "zoomed in");
    renderer.Scale = 1;

    // While a handle moves, the sphere is sized by the window around the
    // picked point: 1.5 % of its diagonal, the same points at either scale.
    box->ValidPick = 1;
    box->CurrentHandle = 2;
    checkBox(box, renderer, 0.005 * 1.5 * 1000, "moving, 1x");
    renderer.Window.Size[0] = 1600; renderer.Window.Size[1] = 1200; renderer.Window.DPI = 144; renderer.Scale = 2;
    checkBox(box, renderer, 2 * 0.005 * 1.5 * 1000, "moving, 2x");
    renderer.Window.Size[0] = 800; renderer.Window.Size[1] = 600; renderer.Window.DPI = 72; renderer.Scale = 1;
    box->ValidPick = 0;
    box->CurrentHandle = -1;

    // A box a few pixels across: all seven handles overlap.
    double small[6] = {-2, 2, -1.5, 1.5, -1, 1};
    box->PlaceWidget(small);
    for (int dpi : {72, 144})
    {
        renderer.Window.DPI = dpi; renderer.Scale = dpi / 72.0;
        renderer.Window.Size[0] = 800 * dpi / 72; renderer.Window.Size[1] = 600 * dpi / 72;
        int many = checkBox(box, renderer, 5.0 * dpi / 72, dpi == 72 ? "small box, 1x" : "small box, 2x");
        check(many > 50, "the handles of a small box overlap", "small box");
    }

    // The rule on its own: at least one pixel, the floor at the window's DPI.
    check(near(HorosCropHandleDisplayRadius(0.2, 0), 1.0), "without a density a handle is at least one pixel", "rule");
    check(near(HorosCropHandleDisplayRadius(NAN, 72), 5.0), "a sphere off the screen keeps the floor", "rule");
    check(near(HorosCropHandleDisplayRadius(3.0, 216), 15.0), "a 3x screen keeps 10 points", "rule");

    box->Delete();
    if (Failures) return 1;
    std::puts("ok");
    return 0;
}
'''

if production is not None:
    with tempfile.TemporaryDirectory(prefix='horos-vr-crop-handles-') as folder:
        folder = Path(folder)
        (folder / 'stubs').mkdir()
        (folder / 'stubs' / 'vtkObject.h').write_text(STUB_OBJECT)
        (folder / 'stubs' / 'vtkCommand.h').write_text(STUB_COMMAND)
        (folder / 'adapter').mkdir()
        (folder / 'adapter' / 'IsiXVTKVolumeInteraction.hpp').write_text(header)
        (folder / 'adapter' / 'IsiXVTKFramePresenter.h').write_text(presenter)
        (folder / 'harness.mm').write_text(HARNESS.replace('PRODUCTION', production))
        built = subprocess.run(['xcrun', 'clang++', '-x', 'objective-c++', '-std=c++17', '-fobjc-arc',
                                '-I', str(folder / 'stubs'), '-I', str(folder / 'adapter'),
                                str(folder / 'harness.mm'), '-framework', 'Foundation', '-o', str(folder / 'harness')],
                               capture_output=True, text=True, timeout=600)
        if built.returncode != 0:
            failures.append('the box does not compile against the stand-in VTK types: ' + built.stderr[-2500:])
        else:
            run = subprocess.run([str(folder / 'harness')], capture_output=True, text=True, timeout=120)
            if run.returncode != 0:
                failures.append((run.stdout + run.stderr).rstrip() or 'the box\'s run failed')

if failures:
    print('FAIL:')
    print('\n'.join(failures))
    sys.exit(1)
print('PASS: Crop stays on the bar at .high; the box draws its handles at 10 points at least at the window\'s DPI, '
      'at 1x and 2x and after a change of scale, inside a dark ring, and the handle painted on top is the one picked')
