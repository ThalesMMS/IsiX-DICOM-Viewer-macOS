#!/usr/bin/env python3
"""Click and scissors stay aligned in VTK display pixels at 1x and 2x.

The Retina mismatch: NSEvent points versus the VTK backing framebuffer.
A click and the tool overlay must occupy the same display pixel; a scissors
stroke must reach every quadrant. Mixing AppKit frame points with backing mouse
coordinates is the failure this guards. The VR crop box draws and picks its
handles in the same display pixels, at a size taken from the render window's
DPI; tests/test-vr-crop-handles.py runs the box itself at 1x and 2x.
"""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
code = r'''
import AppKit

@MainActor final class BackingView: NSView {
    var scale: CGFloat = 1
    override func convertToBacking(_ point: NSPoint) -> NSPoint {
        NSPoint(x: point.x * scale, y: point.y * scale)
    }
    override func convertToBacking(_ size: NSSize) -> NSSize {
        NSSize(width: size.width * scale, height: size.height * scale)
    }
    override func convertToBacking(_ rect: NSRect) -> NSRect {
        NSRect(origin: convertToBacking(rect.origin), size: convertToBacking(rect.size))
    }
}

// The code under test is the main actor's.
MainActor.assumeIsolated {
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                      styleMask: .borderless, backing: .buffered, defer: false)
let container = NSView(frame: NSRect(x: 80, y: 30, width: 600, height: 500))
window.contentView!.addSubview(container)
let view = BackingView(frame: NSRect(x: 20, y: 15, width: 400, height: 300))
container.addSubview(view)

let pointClicks = [
    NSPoint(x: 40, y: 50),
    NSPoint(x: 360, y: 50),
    NSPoint(x: 40, y: 250),
    NSPoint(x: 360, y: 250),
]

for scale in [CGFloat(1), CGFloat(2)] {
    view.scale = scale
    let displaySize = VTKRetinaGeometry.displaySize(of: view)
    precondition(abs(displaySize.width - 400 * scale) < 1e-8)
    precondition(abs(displaySize.height - 300 * scale) < 1e-8)
    precondition(abs(VTKRetinaGeometry.displayScale(of: view) - scale) < 1e-8)

    // A pane on a screen of this scale, and the VRView it shows in a hidden window
    // on a screen of any scale: at the pane's scale, its centre is the VTK window's.
    let paneCentre = view.convertToBacking(NSPoint(x: 200, y: 150))
    let hosted = VTKRetinaGeometry.backingRect(view.bounds, hostScale: scale).size
    let centred = VTKRetinaGeometry.windowCenterOffset(forDisplay: paneCentre, displaySize: hosted)
    precondition(abs(centred.x) < 1e-8 && abs(centred.y) < 1e-8)
    for hiddenScale in [CGFloat(1), CGFloat(2)] where hiddenScale != scale {
        let own = VTKRetinaGeometry.backingRect(view.bounds, hostScale: hiddenScale).size
        let jump = VTKRetinaGeometry.windowCenterOffset(forDisplay: paneCentre, displaySize: own)
        precondition(abs(abs(jump.x) - abs(200 * (scale - hiddenScale))) < 1e-8,
                     "The hidden window's own scale must be what moved the centre away")
    }

    let resizeThreshold = VTKRetinaGeometry.resizeHandleDisplayThreshold(pointThreshold: 20, scale: scale)
    precondition(abs(resizeThreshold - 20 * scale) < 1e-8)
    precondition(VTKRetinaGeometry.isViewportResizeHandle(x: 19 * scale, y: 3 * scale, threshold: resizeThreshold))
    precondition(!VTKRetinaGeometry.isViewportResizeHandle(x: 21 * scale, y: 3 * scale, threshold: resizeThreshold))

    let dragThreshold = VTKRetinaGeometry.scissorsDragThreshold(pointThreshold: 5, scale: scale)
    precondition(abs(dragThreshold - 5 * scale) < 1e-8)

    for viewPoint in pointClicks {
        let windowPoint = NSPoint(x: 80 + 20 + viewPoint.x, y: 30 + 15 + viewPoint.y)
        let display = VTKRetinaGeometry.displayPoint(fromWindowPoint: windowPoint, in: view)
        let expected = NSPoint(x: viewPoint.x * scale, y: viewPoint.y * scale)
        precondition(abs(display.x - expected.x) < 1e-8 && abs(display.y - expected.y) < 1e-8)

        let overlay = VTKRetinaGeometry.scissorsOverlay(forDisplay: display)
        precondition(abs(overlay.x - display.x) < 1e-8 && abs(overlay.y - display.y) < 1e-8)

        let quadrant = VTKRetinaGeometry.quadrant(ofDisplayX: display.x, y: display.y,
                                                  width: displaySize.width, height: displaySize.height)
        precondition(quadrant >= 0 && quadrant <= 3)

        if display.x > view.bounds.width || display.y > view.bounds.height {
            let mismatched = VTKRetinaGeometry.quadrant(ofDisplayX: display.x, y: display.y,
                                                        width: view.bounds.width, height: view.bounds.height)
            precondition(mismatched != quadrant,
                         "Frame points used as VTK display size must miss a Retina click past the point midline")
        }

        let offset = VTKRetinaGeometry.windowCenterOffset(forDisplay: display, displaySize: displaySize)
        let recovered = NSPoint(x: displaySize.width / 2 - offset.x,
                                y: displaySize.height / 2 - offset.y)
        precondition(abs(recovered.x - display.x) < 1e-8 && abs(recovered.y - display.y) < 1e-8)
        if scale > 1 {
            let legacy = VTKRetinaGeometry.windowCenterOffset(forDisplay: display, displaySize: view.bounds.size)
            precondition(abs(legacy.x - offset.x) > 1 || abs(legacy.y - offset.y) > 1,
                         "Window-center math in frame points cannot match a Retina display click")
        }
    }

    let seen = NSMutableSet()
    for viewPoint in pointClicks {
        let windowPoint = NSPoint(x: 80 + 20 + viewPoint.x, y: 30 + 15 + viewPoint.y)
        let display = VTKRetinaGeometry.displayPoint(fromWindowPoint: windowPoint, in: view)
        seen.add(VTKRetinaGeometry.quadrant(ofDisplayX: display.x, y: display.y,
                                            width: displaySize.width, height: displaySize.height))
    }
    precondition(seen.count == 4, "Scissors must reach every quadrant at scale \(scale)")
}

precondition(VTKRetinaGeometry.cropBoxEnabled(afterToggle: false))
precondition(!VTKRetinaGeometry.cropBoxEnabled(afterToggle: true))
print("PASS: VTK display pixels coincide at 1x/2x; scissors reach four quadrants; enabled state toggles")
}
'''

with tempfile.TemporaryDirectory(prefix='horos-vtk-retina-') as d:
    p = Path(d)
    (p / 'main.swift').write_text(code)
    subprocess.run([
        'xcrun', 'swiftc',
        str(root / 'Horos/Sources/VRInteractionGeometry.swift'),
        str(root / 'Horos/Sources/VTKRetinaGeometry.swift'),
        str(p / 'main.swift'),
        '-o', str(p / 'test'),
    ], check=True)
    subprocess.run([str(p / 'test')], check=True)
