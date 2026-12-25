#!/usr/bin/env python3
"""Draw a transverse view before the curved image supplies its physical height."""
from pathlib import Path
import subprocess
import tempfile

import isix_modules

sources = Path(__file__).resolve().parents[1] / 'Horos/Sources'
view = (sources / 'CPRTransverseView.swift').read_text()
send = view[view.index('private func _sendNewRequest()'):view.index('private func _relativeSegmentPosition()')]
scale = view[view.index('public dynamic func pixelsPerMm()'):view.index('public override func mouseMoved')]

# Keep the request and its pending flag as in the app. Replace only the path
# evaluation, generator, and UI with one straight section and a recording sink.
program = r'''
import Foundation
import IsiXImaging

typealias N3Vector = CGFloat
func N3VectorCrossProduct(_ a: CGFloat, _ b: CGFloat) -> CGFloat { 1 }
func N3VectorNormalize(_ value: CGFloat) -> CGFloat { value }
func N3VectorScalarMultiply(_ value: CGFloat, _ scale: CGFloat) -> CGFloat { value * scale }
let N3BezierDefaultSubdivideSegmentLength = 1, N3BezierDefaultFlatness = 1
struct N3MutableBezierPath {
    func elementCount() -> Int { 3 }
    func mutableCopy() -> Any { self }
    func subdivide(_ value: Int) {}
    func flatten(_ value: Int) {}
    func vector(atRelativePosition value: CGFloat) -> CGFloat { 0 }
    func tangent(atRelativePosition value: CGFloat) -> CGFloat { 1 }
    func normal(atRelativePosition value: CGFloat, initialNormal: CGFloat) -> CGFloat { 1 }
}
struct Path {
    let bezierPath: N3MutableBezierPath? = N3MutableBezierPath()
    let initialNormal: CGFloat = 1
}
struct CPRObliqueSliceGeneratorRequest {
    let center: CGFloat, pixelsWide: UInt, pixelsHigh: UInt, xBasis: CGFloat, yBasis: CGFloat
    var interpolationMode = 0
    func isEqual(_ other: Self) -> Bool { false }
}
struct CPRVolumeData { let pwidth: Int }
enum CPRGenerator {
    static func synchronousRequestVolume(_ request: CPRObliqueSliceGeneratorRequest,
                                         volumeData: CPRVolumeData?) -> CPRVolumeData {
        CPRVolumeData(pwidth: Int(request.pixelsWide))
    }
}
@MainActor final class Panel {
    let _curvedPath: Path? = Path()
    let _volumeData: CPRVolumeData? = nil
    var _needsNewRequest = true
    var _sectionWidth: CGFloat = 0, _renderingScale: CGFloat = 1
    var bounds = CGRect(x: 0, y: 0, width: 143, height: 143)
    var _lastRequest: CPRObliqueSliceGeneratorRequest?
    var lastRequest: CPRObliqueSliceGeneratorRequest?
    var curDCM: CPRVolumeData?
    var calls = 0
    var cprController: Panel? { self }
    let selectedInterpolationMode = 2
    func convertToBacking(_ value: CGSize) -> CGSize { value }
    func _relativeSegmentPosition() -> CGFloat { 0.5 }
    func takeROIs(to section: Int?) -> [Int] { preconditionFailure("A pending request must not take the ROIs off the view") }
    func setPixels(_ image: Any?, files: Any?, rois: Any?, firstImage: Int, level: CChar, reset: Bool) {
        preconditionFailure("A pending request must not clear the view")
    }
    func generator(_ source: Any?, didGenerateVolume volume: CPRVolumeData?, request: CPRObliqueSliceGeneratorRequest) {
        calls += 1
        curDCM = volume
    }
    ''' + send + scale + r'''
    func verify() {
        func pending() {
            _sendNewRequest()
            precondition(_needsNewRequest && calls == 0 && lastRequest == nil)
            precondition(pixelsPerMm() == 0)
        }
        pending()
        for invalid: CGFloat in [0, -1, .nan, .infinity, .greatestFiniteMagnitude, .leastNormalMagnitude] {
            _sectionWidth = invalid
            pending()
            _sectionWidth = 20.57360533239008
            _renderingScale = invalid
            pending()
            _renderingScale = 1
            bounds.size.width = invalid
            pending()
            bounds.size.width = 143
            bounds.size.height = invalid
            pending()
            bounds.size.height = 143
        }
        _sendNewRequest()
        let section = lastRequest!
        precondition(calls == 1 && !_needsNewRequest)
        precondition(section.pixelsWide == 200 && section.pixelsHigh == 200)
        precondition(abs(section.xBasis - 20.57360533239008 / 200.2) < 1e-10)
        precondition(section.yBasis == section.xBasis && section.interpolationMode == 2)
        precondition(abs(pixelsPerMm() - 200 / Float(_sectionWidth)) < 0.00001)
        _sectionWidth = 0
        precondition(pixelsPerMm() == 0)
    }
}
Panel().verify()
'''

with tempfile.TemporaryDirectory(prefix='cpr-transverse-') as work:
    folder = Path(work)
    main = folder / 'main.swift'
    main.write_text(program)
    flags = isix_modules.module_flags('IsiXImaging', folder / 'modules')
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', *flags, main, sources / 'VolumeAllocation.swift',
                    '-o', folder / 'test'], check=True)
    subprocess.run([folder / 'test'], check=True)
print('PASS: the transverse section waits for valid geometry and uses the first real dimensions and scale')
