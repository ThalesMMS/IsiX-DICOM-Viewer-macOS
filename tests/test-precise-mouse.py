#!/usr/bin/env python3
"""Compile the production sensitivity helper and its ROI/zoom event consumers.

The sensitivity is reduced for measuring, for zoom, or for both: each has its
preference, and they share the factor. Measuring is the drag of a measurement's
point; zoom is the 2D zoom drag, the horizontal wheel and the dolly of the 3D
views. Each consumer is checked with the other group's preference on and its
own off, when it must not slow down.

A precise drag keeps the system cursor on the point it moves: the cursor is
detached from the mouse, the point advances by the mouse's movement times the
factor, and the cursor is put back on it. The ROI handlers then take that point
as it is.
"""
from pathlib import Path
import re
import subprocess
import tempfile
import harness_defaults  # the harness's preferences stay in its own process
import process_graph_stand_in  # the 2D viewer's sources read the catalog's keys through PreferencesSource

root = Path(__file__).resolve().parents[1]
dragging = (root / 'Horos/Sources/DCMView+MouseDragging.swift').read_text()

def block(source, signature):
    start = source.index(signature)
    pos = source.index('{', start) + 1
    depth = 1
    while depth:
        depth += (source[pos] == '{') - (source[pos] == '}')
        pos += 1
    return source[start:pos]

roi_method = block(dragging, '    @objc(checkROIsForHitAtPoint:forEvent:)')
zoom_method = block(dragging, '    @objc(mouseDraggedZoom:)')
point_methods = block(dragging, '    func preciseDragApplies(')
code = r'''
import AppKit
let kRoi: NSString = "roi"
let kMouseClickZoomCentered: NSString = "MouseClickZoomCentered"
let ROI_selectedModify = 2, ROI_drawing = 1, ROI_selected = 3
enum Kind { case tPlain, tText, tMesure, tArrow, tROI, tOval, tAngle, tPencil, tOPolygon, t2DPoint }
final class TestROI: NSObject {
    var locked = false, clickInTextBox = false, roImode = ROI_selectedModify
    var type: Kind = .tMesure
    var received = NSPoint.zero
    func mouseRoiDragged(_ p: NSPoint, _ modifiers: UInt32, _ scale: Float) -> Bool { received = p; return true }
}
typealias ROI = TestROI
func asROI(_ object: Any) -> TestROI { object as! TestROI }
final class Controller { func draggingAddToUndoQueue(_ name: NSString) {} }
@MainActor func windowControllerOf(_ view: DCMView) -> Controller? { Controller() }
final class Defaults { func draggingBoolForKey(_ key: NSString) -> Bool { UserDefaults.standard.bool(forKey: key as String) } }
func standardDefaults() -> Defaults? { Defaults() }
struct Pixel { let pwidth = 512 }
@MainActor class DCMView: NSView {
    var horos_curRoiList: NSArray? = NSArray()
    var horos_mouseDraggedForROIUndo = false
    var horos_scaleValue: Float = 2
    var scaleValue: Float { get { horos_scaleValue } set { horos_scaleValue = newValue } }
    var horos_startScaleValue: Float = 2
    var horos_start = NSPoint(x: 40, y: 60)
    var eventPoint = NSPoint(x: 120, y: 140)
    var curDCM: Pixel? = Pixel()
    var horos_drawingFrameRect = NSRect(x: 0, y: 0, width: 512, height: 512)
    var horos_xFlipped = false, horos_yFlipped = false
    var horos_rotation: Float = 0
    static let horos_static_deg2rad = Double.pi / 180
    var horos_originStart = NSPoint.zero
    // The view's viewport (IsiXImaging's ViewportState, compiled with the test), from the state above.
    var viewport: ViewportState {
        var state = ViewportState(scale: horos_scaleValue, rotation: horos_rotation, xFlipped: horos_xFlipped, yFlipped: horos_yFlipped)
        state.scaleAtDragStart = horos_startScaleValue
        state.originAtDragStart = horos_originStart
        return state
    }
    func currentPoint(inView event: NSEvent!) -> NSPoint { eventPoint }
    // Exercise an affine image transform rather than only identical coordinate spaces.
    func convert(fromNSView2GL point: NSPoint) -> NSPoint { NSPoint(x: point.x * 2 + 7, y: -point.y * 3 + 11) }
    func setOriginX(_ x: Float, y: Float) {}
    POINT_METHODS
    ROI_METHOD
    ZOOM_METHOD
}
final class Recorder: PreciseDragCursor {
    var calls: [String] = []
    func detach(at p: CGPoint) { calls.append("detach \(p.x),\(p.y)") }
    func move(to p: CGPoint) { calls.append("move \(p.x),\(p.y)") }
    func attach() { calls.append("attach") }
}
MainActor.assumeIsolated {
    let defaults = UserDefaults.standard
    precondition(PreciseMouse.measuringKey == "PreciseMouseForMeasuring" && PreciseMouse.zoomKey == "PreciseMouseForZoom")
    defaults.removeObject(forKey: PreciseMouse.measuringKey)
    defaults.removeObject(forKey: PreciseMouse.zoomKey)
    defaults.removeObject(forKey: PreciseMouse.factorKey)
    precondition(PreciseMouse.factor(for: .measuring) == 1 && PreciseMouse.factor(for: .zoom) == 1 && PreciseMouse.effectiveFactor == 1)
    // The option that reduced both is gone: its key reduces nothing.
    defaults.set(true, forKey: "PreciseMouseForMeasuringAndZoom")
    precondition(PreciseMouse.factor(for: .measuring) == 1 && PreciseMouse.factor(for: .zoom) == 1)
    defaults.removeObject(forKey: "PreciseMouseForMeasuringAndZoom")
    let anchor = NSPoint(x: -10, y: 20), point = NSPoint(x: 70, y: -60)
    precondition(PreciseMouse.point(point, from: anchor) == point)
    let view = DCMView(frame: .zero)
    let roi = TestROI()
    view.horos_curRoiList = [roi] as NSArray
    let imageEnd = view.convert(fromNSView2GL: view.eventPoint)
    for (measuring, zoom) in [(false, false), (true, false), (false, true), (true, true)] {
        defaults.set(measuring, forKey: PreciseMouse.measuringKey)
        defaults.set(zoom, forKey: PreciseMouse.zoomKey)
        for selectedFactor in [0.25, 0.5, 0.75] {
            defaults.set(selectedFactor, forKey: PreciseMouse.factorKey)
            // Each group has the factor only while its own preference is on.
            let measuringFactor = measuring ? selectedFactor : 1, zoomFactor = zoom ? selectedFactor : 1
            precondition(PreciseMouse.factor(for: .measuring) == measuringFactor && PreciseMouse.factor(for: .zoom) == zoomFactor)
            precondition(PreciseMouse.effectiveFactor == min(measuringFactor, zoomFactor))
            precondition(PreciseMouse.appliedDelta(-80, for: .zoom) == -80 * zoomFactor)
            precondition(PreciseMouse.appliedDelta(-80, for: .measuring) == -80 * measuringFactor)
            // What Objective-C and the 3D interactors call is a zoom.
            precondition(PreciseMouse.appliedDelta(-80) == -80 * zoomFactor)
            precondition(PreciseMouse.point(point, from: anchor) == NSPoint(x: -10 + 80 * measuringFactor, y: 20 - 80 * measuringFactor))
            // The drag already scaled the point: a ROI takes it unchanged.
            for kind in [Kind.tMesure, .tROI, .tOval, .tPencil, .tOPolygon, .tPlain] {
                roi.type = kind
                roi.roImode = ROI_selectedModify
                _ = view.checkROIsForHit(at: imageEnd, for: nil)
                precondition(roi.received == imageEnd)
            }
            view.mouseDraggedZoom(nil)
            precondition(view.scaleValue == Float(2 + zoomFactor))
            view.scaleValue = 2
        }
    }
    defaults.set(false, forKey: PreciseMouse.zoomKey)
    // Which drags slow down: handles, measurements being drawn, 2D points moved.
    for kind in [Kind.tMesure, .tArrow, .tROI, .tOval, .tAngle, .tPencil, .tOPolygon, .t2DPoint] {
        roi.type = kind; roi.roImode = ROI_selectedModify
        precondition(view.preciseDragApplies(to: roi))
    }
    for kind in [Kind.tPlain, .tText] {
        roi.type = kind; roi.roImode = ROI_selectedModify
        precondition(!view.preciseDragApplies(to: roi))
    }
    for kind in [Kind.tMesure, .tArrow, .tROI, .tOval, .tAngle] {
        roi.type = kind; roi.roImode = ROI_drawing
        precondition(view.preciseDragApplies(to: roi))
    }
    for kind in [Kind.tPencil, .tOPolygon, .tPlain, .tText] {
        roi.type = kind; roi.roImode = ROI_drawing
        precondition(!view.preciseDragApplies(to: roi))
    }
    roi.type = .t2DPoint; roi.roImode = ROI_selected
    precondition(view.preciseDragApplies(to: roi))
    roi.clickInTextBox = true
    precondition(!view.preciseDragApplies(to: roi))
    roi.clickInTextBox = false
    roi.type = .tMesure
    precondition(!view.preciseDragApplies(to: roi))
    roi.type = .t2DPoint; roi.locked = true
    precondition(!view.preciseDragApplies(to: roi))
    roi.locked = false

    // The drag session, against a recorded cursor.
    let recorder = Recorder()
    PreciseDrag.cursor = recorder
    let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: true)
    let top = NSScreen.screens.first?.frame.maxY ?? 0
    func display(_ x: CGFloat, _ y: CGFloat) -> String { "\(x + 100),\(top - (y + 200))" }
    let start = NSPoint(x: 10, y: 10)
    // Reduced for zoom alone, the drag of a point is not precise: the cursor is never touched.
    defaults.set(false, forKey: PreciseMouse.measuringKey)
    defaults.set(true, forKey: PreciseMouse.zoomKey)
    defaults.set(0.5, forKey: PreciseMouse.factorKey)
    var at = PreciseDrag.step(in: window, location: NSPoint(x: 30, y: 50), delta: CGVector(dx: 20, dy: 40), dragged: true, anchor: start, precise: true)
    precondition(at == NSPoint(x: 30, y: 50) && recorder.calls.isEmpty)
    // Reduced for measuring alone, it is.
    defaults.set(true, forKey: PreciseMouse.measuringKey)
    defaults.set(false, forKey: PreciseMouse.zoomKey)
    // The first movement: the point takes half of what the cursor went, and the cursor goes there.
    at = PreciseDrag.step(in: window, location: NSPoint(x: 30, y: 50), delta: CGVector(dx: 20, dy: 40), dragged: true, anchor: start, precise: true)
    precondition(at == NSPoint(x: 20, y: 30) && recorder.calls == ["detach " + display(20, 30)])
    // Then the mouse's own movement, halved, whatever the event's location says.
    at = PreciseDrag.step(in: window, location: NSPoint(x: 20, y: 30), delta: CGVector(dx: 8, dy: -4), dragged: true, anchor: start, precise: true)
    precondition(at == NSPoint(x: 24, y: 28) && recorder.calls.last == "move " + display(24, 28))
    at = PreciseDrag.step(in: window, location: NSPoint(x: 99, y: 99), delta: .zero, dragged: false, anchor: start, precise: true)
    precondition(at == NSPoint(x: 24, y: 28) && recorder.calls.count == 2)
    precondition(PreciseDrag.trackedLocation(of: nil, in: window) == NSPoint(x: 24, y: 28))
    PreciseDrag.end()
    precondition(recorder.calls.last == "attach" && recorder.calls.count == 3)
    PreciseDrag.end()
    precondition(recorder.calls.count == 3, "the mouse is attached twice")
    precondition(PreciseDrag.trackedLocation(of: nil, in: window) == .zero)
    // The synthetic drags of a click and of a two-click length have no movement and start nothing.
    at = PreciseDrag.step(in: window, location: NSPoint(x: 30, y: 50), delta: .zero, dragged: true, anchor: start, precise: true)
    precondition(at == NSPoint(x: 30, y: 50) && recorder.calls.count == 3)
    // A drag that stops being precise gives the mouse back at once.
    _ = PreciseDrag.step(in: window, location: NSPoint(x: 30, y: 50), delta: CGVector(dx: 1, dy: 1), dragged: true, anchor: start, precise: true)
    at = PreciseDrag.step(in: window, location: NSPoint(x: 31, y: 51), delta: CGVector(dx: 1, dy: 1), dragged: true, anchor: start, precise: false)
    precondition(at == NSPoint(x: 31, y: 51) && recorder.calls.suffix(2) == ["detach " + display(20, 30), "attach"])
    // So does the application going to the background.
    _ = PreciseDrag.step(in: window, location: NSPoint(x: 30, y: 50), delta: CGVector(dx: 1, dy: 1), dragged: true, anchor: start, precise: true)
    NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: nil)
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    precondition(recorder.calls.last == "attach" && recorder.calls.count == 7)
    // Off, or at full speed, the cursor is never touched.
    defaults.set(false, forKey: PreciseMouse.measuringKey)
    at = PreciseDrag.step(in: window, location: NSPoint(x: 30, y: 50), delta: CGVector(dx: 20, dy: 40), dragged: true, anchor: start, precise: true)
    precondition(at == NSPoint(x: 30, y: 50) && recorder.calls.count == 7)
    for invalid in [0.0, -1, 1, 42, Double.infinity] {
        defaults.set(invalid, forKey: PreciseMouse.factorKey)
        for (movement, key) in [(PreciseMouse.Movement.measuring, PreciseMouse.measuringKey), (.zoom, PreciseMouse.zoomKey)] {
            precondition(PreciseMouse.factor(for: movement) == 1)
            defaults.set(true, forKey: key)
            precondition(PreciseMouse.factor(for: movement) == 0.5)
            defaults.set(false, forKey: key)
        }
    }
    defaults.removeObject(forKey: PreciseMouse.measuringKey)
    defaults.removeObject(forKey: PreciseMouse.zoomKey)
    defaults.removeObject(forKey: PreciseMouse.factorKey)
    print("PASS: measuring and zoom are reduced apart; ROIs take the dragged point, the precise drag keeps the cursor on it and always gives the mouse back")
}
'''.replace('POINT_METHODS', point_methods).replace('ROI_METHOD', roi_method).replace('ZOOM_METHOD', zoom_method)
# The interactor is the VTK adapter's; the view gives it the precise-mouse scale.
interaction = (root / 'Horos/Sources/Adapters/VTK/IsiXVTKVolumeInteraction.mm').read_text()
vr = (root / 'Horos/Sources/VRView.swift').read_text()
# The scroll wheel of DCMView is Swift (DCMView+Scrolling.swift).
scrolling = (root / 'Horos/Sources/DCMView+Scrolling.swift').read_text()
dolly = block(interaction, 'void HorosVRInteractor::Dolly()')
# The endoscopy's dolly (the right drag through the endoscope) moves the camera
# through the VTK adapter; the drag is Swift (VRView+Mouse.swift), and the check
# runs its expression on a stand-in camera.
mouse = (root / 'Horos/Sources/VRView+Mouse.swift').read_text()
endoscopy = re.search(r'vtk\.cameraDolly\((1\.0 \+ PreciseMouse\.appliedDelta\(-Double\(theEvent\.deltaY\), for: \.zoom\) / 1200\.0)\)', mouse).group(1)
wheel = re.search(r'deltaX = Float\(PreciseMouse\.appliedDelta\(Double\(deltaX\), for: \.zoom\)\)\s*self\.scaleValue = sScaleValue \+ deltaX \* self\.horos_scaleValue / 10\n', scrolling).group()
# The zoom drags of the 2D viewer and of the CPR's transverse view ask for the zoom's factor.
zoom_drag = 'self.viewport.zoomDragScale(delta: PreciseMouse.appliedDelta(Double(current.y - self.horos_start.y), for: .zoom),'
assert zoom_drag in zoom_method, 'the 2D zoom drag does not take the zoom factor'
assert zoom_drag in (root / 'Horos/Sources/CPRTransverseView.swift').read_text(), 'the CPR zoom drag does not take the zoom factor'
# No consumer is left on a factor that does not say which movement it scales.
for consumer in ['DCMView+MouseDragging.swift', 'DCMView+Scrolling.swift', 'CPRTransverseView.swift', 'VRView+Mouse.swift', 'VRView.swift', 'SceneView.swift']:
    text = (root / 'Horos/Sources' / consumer).read_text()
    calls = [line for line in text.split('\n') if 'PreciseMouse.appliedDelta(' in line]
    assert calls and all('for: .zoom)' in line for line in calls) and 'effectiveFactor' not in text, \
        f'{consumer} scales a movement without saying which'
assert "PreciseMouse.factor(for: .measuring)" in block((root / 'Horos/Sources/PreciseMouse.swift').read_text(), '    static func step('), \
    'the precise drag does not take the measuring factor'
# The drag reads its point once, from the session, and every handler after it the same.
mouse_dragged = block(dragging, '    @objc(mouseDragged:)')
assert 'PreciseDrag.location(of: event, in: self.window' in mouse_dragged
assert 'event.locationInWindow\n' not in mouse_dragged.split('PreciseDrag.location(of:')[1]
assert 'PreciseDrag.trackedLocation(of: event, in: self.window)' in block(dragging, '    @objc(currentPointInView:)')
assert 'PreciseMouse.point' not in dragging, 'a ROI handler scales the point the drag already scaled'
# The generic camera operation also serves non-mouse inputs and keeps its factor unchanged.
assert 'PreciseMouse' not in block(interaction, 'void HorosVRInteractor::Dolly(double factor)')
assert 'DeltaTransform' not in block(interaction, 'void HorosVRInteractor::Dolly(double factor)')
# The VR view (VRView.swift) hands its interactor the precise-mouse scaling as
# a closure; the harness's transform is the closure's expression in Objective-C.
assert 'horos_vtk.setInteractorDeltaTransform { PreciseMouse.appliedDelta($0, for: .zoom) }' in vr and \
    'o->horosInteractor->SetDeltaTransform(o->deltaTransform);' in \
    (root / 'Horos/Sources/Adapters/VTK/IsiXVTKVolumeView.mm').read_text(), 'the VR view does not scale its dolly'
delta = 'static double HorosPreciseMouseDelta(double delta) { return [HorosPreciseMouse appliedDelta: delta]; }'
# The surface views' scene (HorosSceneView, Swift) hands the same scaling to
# its interactor through the VTK adapter.
assert 'scene.setDeltaTransform { delta in PreciseMouse.appliedDelta(delta, for: .zoom) }' in \
    (root / 'Horos/Sources/SceneView.swift').read_text(), 'the surface view does not scale its dolly'
assert '_interactor->SetDeltaTransform(transform);' in \
    (root / 'Horos/Sources/Adapters/VTK/IsiXVTKScene.mm').read_text(), 'the scene adapter drops the dolly scaling'
cpp = r'''
#import <Foundation/Foundation.h>
#import "PreciseMouse-Swift.h"
#include <cmath>
#include <cassert>
#include <initializer_list>
DELTA
struct Renderer { double center[2] = {256,256}; double *GetCenter() { return center; } };
struct HorosVRInteractor {
    Renderer renderer, *Renderer = &renderer;
    int EventPosition[2] = {0,120}, LastEventPosition[2] = {0,40};
    double MotionFactor = 10, result = 0;
    double (*DeltaTransform)(double) = HorosPreciseMouseDelta;
    void Dolly();
    void Dolly(double factor) { result = factor; }
};
DOLLY
struct Camera { double result = 0; void Dolly(double value) { result = value; } };
@interface Event: NSObject
-(double)deltaY;
@end
@implementation Event
-(double)deltaY { return -80; }
@end
int main() { @autoreleasepool {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    // The dolly is a zoom: the measuring preference alone leaves it as it is.
    for (int measuring = 0; measuring < 2; measuring++) for (int zoom = 0; zoom < 2; zoom++) {
        [defaults setBool:measuring forKey:@"PreciseMouseForMeasuring"];
        [defaults setBool:zoom forKey:@"PreciseMouseForZoom"];
        for (double selected : {0.25, 0.5, 0.75}) {
            [defaults setDouble:selected forKey:@"PreciseMouseFactor"];
            double factor = zoom ? selected : 1;
            HorosVRInteractor interactor; interactor.Dolly();
            assert(fabs(interactor.result - pow(1.1, 10*80*factor/256)) < 1e-12);
        }
    }
    [defaults removeObjectForKey:@"PreciseMouseForMeasuring"];
    [defaults removeObjectForKey:@"PreciseMouseForZoom"];
    [defaults removeObjectForKey:@"PreciseMouseFactor"];
    NSLog(@"PASS: actual VR/MPR Dolly consumers");
} }
'''.replace('DOLLY', dolly).replace('DELTA', delta)
# The horizontal wheel's zoom, as DCMView+Scrolling.swift writes it.
wheel_code = '''import Foundation
final class Event { let deltaY: CGFloat = -80 }
final class Camera { var result = 0.0; func dolly(_ value: Double) { result = value } }
final class Wheel {
    var horos_scaleValue: Float = 2
    var scaleValue: Float { get { horos_scaleValue } set { horos_scaleValue = newValue } }
    func apply() {
        var deltaX: Float = 2
        let sScaleValue = self.horos_scaleValue
        WHEEL
        _ = deltaX
    }
}
let defaults = UserDefaults.standard
for (measuring, zoom) in [(false, false), (true, false), (false, true), (true, true)] {
    defaults.set(measuring, forKey: "PreciseMouseForMeasuring")
    defaults.set(zoom, forKey: "PreciseMouseForZoom")
    for selected in [0.25, 0.5, 0.75] {
        defaults.set(selected, forKey: "PreciseMouseFactor")
        let factor = zoom ? selected : 1
        let wheel = Wheel()
        wheel.apply()
        precondition(abs(Double(wheel.scaleValue) - (2 + 0.4 * factor)) < 1e-6)
        let theEvent = Event()
        let camera = Camera()
        camera.dolly(ENDOSCOPY)
        precondition(abs(camera.result - (1 + 80 * factor / 1200)) < 1e-12)
    }
}
defaults.removeObject(forKey: "PreciseMouseForMeasuring")
defaults.removeObject(forKey: "PreciseMouseForZoom")
defaults.removeObject(forKey: "PreciseMouseFactor")
print("PASS: the horizontal-wheel zoom and the endoscopy's dolly consume the zoom factor, and not the measuring one")
'''.replace('WHEEL', wheel).replace('ENDOSCOPY', endoscopy)
with tempfile.TemporaryDirectory(prefix='horos-precise-mouse-') as directory:
    tmp = Path(directory)
    (tmp/'main.swift').write_text(code)
    (tmp/'test.mm').write_text(cpp)
    helper = root/'Horos/Sources/PreciseMouse.swift'
    preferences = process_graph_stand_in.swift_flags(tmp / 'isix')
    viewport = root / 'Modules/IsiXImaging/Sources/ViewGeometry/ViewportState.swift'
    subprocess.run(['xcrun','swiftc',str(helper),*preferences,str(viewport),str(tmp/'main.swift'),'-o',str(tmp/'swift-test')],check=True)
    subprocess.run([str(tmp/'swift-test')],check=True)
    subprocess.run(['xcrun','swiftc',str(helper),*preferences,'-emit-library','-module-name','PreciseMouse','-emit-objc-header','-emit-objc-header-path',str(tmp/'PreciseMouse-Swift.h'),'-o',str(tmp/'libPreciseMouse.dylib')],check=True)
    subprocess.run(['xcrun','clang++','-std=c++17','-framework','Foundation',str(tmp/'test.mm'),str(tmp/'libPreciseMouse.dylib'),'-o',str(tmp/'objc-test')],check=True)
    subprocess.run([str(tmp/'objc-test')],check=True)
    (tmp/'wheel').mkdir()
    (tmp/'wheel'/'main.swift').write_text(harness_defaults.SWIFT + wheel_code)
    subprocess.run(['xcrun','swiftc',str(helper),*preferences,str(tmp/'wheel'/'main.swift'),'-o',str(tmp/'wheel-test')],check=True)
    subprocess.run([str(tmp/'wheel-test')],check=True)
