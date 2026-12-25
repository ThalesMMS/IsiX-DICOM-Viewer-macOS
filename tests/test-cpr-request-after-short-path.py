#!/usr/bin/env python3
"""The curved view and the sections come back with the path they had.

Each view of the curved MPR keeps the last picture it asked for and does not ask
for the same one twice. A path cut to less than three nodes clears the view: the
request it kept named a picture no longer shown, so the same path, back by a
Cmd-Z, a redo or the Paths menu, was not drawn. The requests of the three views,
the start of what the two asynchronous ones do with a picture received and the
Escape of the straightened one are compiled from the source over stand-ins of
the path, the generator and the pixels:
- three nodes, two, and the same three ask for the picture again, once;
- a picture that was being made as the path was cut is cancelled and, when it
  comes all the same, not shown; the path back before a draw is asked again;
- the same path drawn twice asks once;
- after an Escape the same picture can be asked for;
- the height given to the sections, in mm, is the one the picture asked for
  covers, with the path level and with the path upright.

`<git revision>` as an optional argument reads the views from that revision,
the negative control.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

import isix_modules

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(path):
    if revision is None:
        return (root / path).read_text(encoding='utf-8')
    return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}'], text=True)


def function(text, signature):
    """The function that `signature` begins, up to its closing brace."""
    at = text.index(signature)
    opening = text.index('{', at)
    depth = 0
    for index in range(opening, len(text)):
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        if depth == 0:
            return text[at:index + 1]
    raise ValueError(signature)


straightened, stretched, transverse = (read(f'Horos/Sources/CPR{name}View.swift') for name in ('Straightened', 'Stretched', 'Transverse'))
SEND = 'private func _sendNewRequest()'
RECEIVE = 'public func generator(_ generator: CPRGenerator, didGenerateVolume'


def received(text):
    """What the view does with a picture before it takes its pixels."""
    head = function(text, RECEIVE)
    return head[:head.index('var i: UInt')] + 'shown = request\n    }'


def height(text):
    frame = 'private var pictureFrame: CurvedReformatFrame'
    return [function(text, 'private func _updateGeneratedHeight()')] + ([function(text, frame)] if frame in text else [])


PROGRAM = r'''
import AppKit
import IsiXImaging

struct N3Vector: Equatable {
    var x: CGFloat = 0, y: CGFloat = 0, z: CGFloat = 0
    init() {}
    init(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat) { (self.x, self.y, self.z) = (x, y, z) }
    init(_ other: N3Vector) { self = other }
}
func N3VectorCrossProduct(_ a: N3Vector, _ b: N3Vector) -> N3Vector { N3Vector(0, 0, 1) }
func N3VectorNormalize(_ a: N3Vector) -> N3Vector { a }
func N3VectorScalarMultiply(_ a: N3Vector, _ s: CGFloat) -> N3Vector { N3Vector(a.x * s, a.y * s, a.z * s) }
func N3VectorLerp(_ a: N3Vector, _ b: N3Vector, _ t: CGFloat) -> N3Vector { a }
extension NSValue { func n3VectorValue() -> N3Vector { N3Vector(pointValue.x, pointValue.y, 0) } }
let N3BezierDefaultSubdivideSegmentLength = 1, N3BezierDefaultFlatness = 1

final class N3MutableBezierPath {
    let points: [NSPoint]
    init(_ points: [NSPoint]) { self.points = points }
    func elementCount() -> Int { points.count }
    func mutableCopy() -> Any { self }
    func subdivide(_ value: Int) {}
    func flatten(_ value: Int) {}
    func vector(atRelativePosition value: CGFloat) -> N3Vector { N3Vector(points.last!.x, points.last!.y, 0) }
    func tangent(atRelativePosition value: CGFloat) -> N3Vector { N3Vector(1, 0, 0) }
    func normal(atRelativePosition value: CGFloat, initialNormal: N3Vector) -> N3Vector { N3Vector(0, 1, 0) }
    func topBoundingPlane(forNormal normal: N3Vector) -> (point: N3Vector, normal: N3Vector) { (N3Vector(), normal) }
    func bottomBoundingPlane(forNormal normal: N3Vector) -> (point: N3Vector, normal: N3Vector) { (N3Vector(), normal) }
    func length() -> CGFloat { 100 }
}
final class CPRCurvedPath {
    let nodes: NSArray, bezierPath: N3MutableBezierPath?
    let thickness: CGFloat = 1, initialNormal = N3Vector(0, 1, 0)
    init(_ points: [NSPoint]) { nodes = points.map { NSValue(point: $0) } as NSArray; bezierPath = N3MutableBezierPath(points) }
    func stretchedProjectionNormal() -> N3Vector { N3Vector(0, 0, 1) }
}

class CPRGeneratorRequest: Equatable {
    var pixelsWide: UInt = 0, pixelsHigh: UInt = 0, interpolationMode = 0, slabWidth: CGFloat = 0, slabSampleDistance: CGFloat = 0
    var bezierPath: N3MutableBezierPath?, projectionMode = 0, center = N3Vector()
    var initialNormal = N3Vector(), projectionNormal = N3Vector(), midHeightPoint = N3Vector()
    /// The same picture: its size and its path, whichever objects hold them.
    func isEqual(_ other: CPRGeneratorRequest) -> Bool {
        pixelsWide == other.pixelsWide && pixelsHigh == other.pixelsHigh && bezierPath?.points == other.bezierPath?.points && center == other.center
    }
    static func == (a: CPRGeneratorRequest, b: CPRGeneratorRequest) -> Bool { a.isEqual(b) }
}
final class CPRStraightenedGeneratorRequest: CPRGeneratorRequest {}
final class CPRStretchedGeneratorRequest: CPRGeneratorRequest {}
final class CPRObliqueSliceGeneratorRequest: CPRGeneratorRequest {
    init(center: N3Vector, pixelsWide: UInt, pixelsHigh: UInt, xBasis: N3Vector, yBasis: N3Vector) {
        super.init()
        (self.center, self.pixelsWide, self.pixelsHigh) = (center, pixelsWide, pixelsHigh)
    }
}
final class CPRVolumeData {}
final class CPRGenerator {
    var asked: [CPRGeneratorRequest] = [], cancelled = 0
    func requestInteractiveVolume(_ request: CPRGeneratorRequest) { asked.append(request) }
    func cancelOutstandingRequests() { cancelled = asked.count }
    static func synchronousRequestVolume(_ request: CPRGeneratorRequest, volumeData: CPRVolumeData?) -> CPRVolumeData? { CPRVolumeData() }
}

typealias ViewsPosition = Int
struct Position { let rawValue: Int }
let VerticalPosition = Position(rawValue: 1)
final class Controller { let selectedInterpolationMode = 2; var viewsPosition = 0 }
@objc protocol CPRViewDelegate: NSObjectProtocol { @objc optional func cprViewDidChangeGeneratedHeight(_ view: Any) }

@MainActor class View {
    let _generator: CPRGenerator? = CPRGenerator(), controller: Controller? = Controller()
    var _curvedPath: CPRCurvedPath? { didSet { _needsNewRequest = true } }
    var _needsNewRequest = true, bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
    let _clippingRangeMode = 0
    /// The picture on screen.
    var shown: CPRGeneratorRequest?
    var cprController: Controller? { controller }
    var cprWindowController: Controller? { controller }
    func windowController() -> Any? { controller }
    func cUInt(_ value: Double) -> UInt { UInt(value) }
    func setPixels(_ pixels: Any?, files: Any?, rois: Any?, firstImage: Int, level: CChar, reset: Bool) { shown = nil }
    func send() {}
    func draw() { if _needsNewRequest { send() } }
    var asked: Int { _generator!.asked.count }
    let _delegate: CPRViewDelegate? = nil
    var _generatedHeight: CGFloat = 0
    var curvedPathLength: CGFloat { _curvedPath?.bezierPath?.length() ?? 0 }
    func updateHeight() {}
    /// The generator gives the last picture asked for.
    func deliver() {}
}

final class Straightened: View {
    var _lastRequest: CPRStraightenedGeneratorRequest?, straightenedSession: CPRStraightenedSession?
    var lastRequest: CPRStraightenedGeneratorRequest? { get { _lastRequest } set { _lastRequest = newValue } }
    func horosStraightenedSession() -> CPRStraightenedSession! {
        if straightenedSession == nil { straightenedSession = CPRStraightenedSession() }
        return straightenedSession
    }
    @@STRAIGHTENED@@
    override func updateHeight() { _updateGeneratedHeight() }
    override func send() { _sendNewRequest() }
    override func deliver() { generator(_generator!, didGenerateVolume: CPRVolumeData(), request: _generator!.asked.last!) }
}

final class Stretched: View {
    struct Picture { let midHeightPoint: N3Vector }
    let _extraWidthFactor = 1.2, _nodeDragPicture: Picture? = nil
    var _lastRequest: CPRStretchedGeneratorRequest?
    var lastRequest: CPRStretchedGeneratorRequest? { get { _lastRequest } set { _lastRequest = newValue } }
    @@STRETCHED@@
    override func updateHeight() { _updateGeneratedHeight() }
    override func send() { _sendNewRequest() }
    override func deliver() { generator(_generator!, didGenerateVolume: CPRVolumeData(), request: _generator!.asked.last!) }
}

/// A section is made at once, as it is asked for.
final class Section: View {
    var _lastRequest: CPRObliqueSliceGeneratorRequest?, made = 0
    var lastRequest: CPRObliqueSliceGeneratorRequest? { get { _lastRequest } set { _lastRequest = newValue } }
    let _volumeData: CPRVolumeData? = nil, _sectionWidth: CGFloat = 60, _renderingScale: CGFloat = 1
    func convertToBacking(_ size: CGSize) -> CGSize { size }
    func _relativeSegmentPosition() -> CGFloat { 0.5 }
    func takeROIs(to section: Any?) -> [Any] { [] }
    func generator(_ generator: Any?, didGenerateVolume volume: CPRVolumeData?, request: CPRGeneratorRequest?) { made += 1; shown = request }
    @@SECTION@@
    override func send() { _sendNewRequest() }
    override var asked: Int { made }
}

@main @MainActor struct Probe {
    static var failed = false
    static func check(_ condition: Bool, _ message: String) { if !condition { print("FAIL:", message); failed = true } }

    static func main() {
        let nodes = [NSPoint(x: 0, y: 0), NSPoint(x: 30, y: 10), NSPoint(x: 60, y: 40)]
        // Each time another object, as the views copy the path they are given.
        func path(_ count: Int) -> CPRCurvedPath { CPRCurvedPath(Array(nodes.prefix(count))) }

        for (name, view) in [("straightened", Straightened()), ("stretched", Stretched()), ("section", Section())] as [(String, View)] {
            view._curvedPath = path(3)
            view.draw(); view.deliver()
            check(view.shown != nil && view.asked == 1, "\(name): three nodes do not show one picture")
            view._curvedPath = path(3)
            view.draw(); view.draw()
            check(view.asked == 1, "\(name): the same path drawn again asks for \(view.asked - 1) more pictures")
            // Undone and redone, a new path of the Paths menu and back.
            for (count, short) in [2, 0].enumerated() {
                view._curvedPath = path(short)
                view.draw()
                check(view.shown == nil, "\(name): a path of \(short) nodes shows a picture")
                view._curvedPath = path(3)
                view.draw(); view.draw(); view.deliver()
                check(view.shown != nil && view.asked == count + 2,
                      "\(name): the path back after one of \(short) nodes asks for \(view.asked - count - 1) pictures and shows \(view.shown == nil ? "none" : "one")")
            }
        }

        for (name, view) in [("straightened", Straightened()), ("stretched", Stretched())] as [(String, View)] {
            view._curvedPath = path(3)
            view.draw()
            // Cut while the picture is being made.
            view._curvedPath = path(2)
            view.draw()
            check(view._generator!.cancelled == 1, "\(name): the picture of a path cut short goes on being made")
            view.deliver()
            check(view.shown == nil, "\(name): the picture of a path that is no more is shown")
            // It came before the view drew the cut, and the path is back.
            view._curvedPath = path(3)
            view.draw()
            view._curvedPath = path(2)
            view.deliver()
            check(view.shown == nil, "\(name): the picture of a path cut short is shown before the view draws it")
            let asked = view.asked
            view._curvedPath = path(3)
            view.draw(); view.deliver()
            check(view.asked == asked + 1 && view.shown != nil, "\(name): a path back before the view drew the cut is not shown")
        }

        let escaped = Straightened()
        escaped._curvedPath = path(3)
        escaped.draw()
        check(escaped.cancelStraightenedGeneration(), "straightened: Escape does not stop a picture being made")
        escaped._needsNewRequest = true
        escaped.draw(); escaped.deliver()
        check(escaped.asked == 2 && escaped.shown != nil, "straightened: the picture an Escape stopped cannot be asked for again")

        // The path of 100 mm in a view of 600 × 900 points: 150 mm across it when it is level, 66.7 mm when it is upright.
        for (name, view) in [("straightened", Straightened()), ("stretched", Stretched())] as [(String, View)] {
            for (position, across) in [(0, 150.0), (VerticalPosition.rawValue, 66.67)] {
                view.bounds.size = CGSize(width: 600, height: 900)
                view.controller!.viewsPosition = position
                view._curvedPath = path(3)
                view.draw()
                view.updateHeight()
                let picture = view._generator!.asked.last!, covered = Double(picture.pixelsHigh) * 100 / Double(picture.pixelsWide)
                check(abs(view._generatedHeight - across) < 0.01 && abs(covered - across) < 0.01 * across,
                      "\(name), arrangement \(position): the sections are \(view._generatedHeight) mm wide over a picture of \(covered) mm")
            }
        }
        exit(failed ? 1 : 0)
    }
}
'''

program = PROGRAM
for mark, parts in (('@@STRAIGHTENED@@', [function(straightened, SEND), received(straightened),
                                          function(straightened, 'public dynamic func cancelStraightenedGeneration()').replace('dynamic ', '')]
                                         + height(straightened)),
                    ('@@STRETCHED@@', [function(stretched, SEND), received(stretched)] + height(stretched)),
                    ('@@SECTION@@', [function(transverse, SEND)])):
    program = program.replace(mark, '\n    '.join(parts))

with tempfile.TemporaryDirectory(prefix='cpr-short-path-') as work:
    folder = Path(work)
    (folder / 'Probe.swift').write_text(program, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', '-parse-as-library', *isix_modules.module_flags('IsiXImaging', folder / 'modules'),
                            folder / 'Probe.swift', root / 'Horos/Sources/CPRStraightenedGeneration.swift',
                            root / 'Horos/Sources/VolumeAllocation.swift', '-o', folder / 'probe'], capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the probe does not compile:\n' + built.stderr[-3000:])
    ran = subprocess.run([folder / 'probe'], capture_output=True, text=True, timeout=60)
    if ran.returncode:
        sys.exit(ran.stdout + ran.stderr)
print('PASS: a path that comes back is drawn again, once, in the curved view and in the sections, a picture of a path cut short is not shown, '
      'and the sections are as wide as the picture is high, level or upright')
