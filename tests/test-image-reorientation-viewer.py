#!/usr/bin/env python3
"""Reorient synthetic 4D series with the production command and geometry.

The window double propagates its phase to the source and sorts the output
slices. A half-turn double stands in for ITK, tested independently by
test-image-reorientation-itk.py. Both orders include a defined zero origin.
"""
from pathlib import Path
import subprocess
import tempfile

import private_tmpdir  # noqa: F401
import isix_modules

HARNESS = r'''
import AppKit
import IsiXImaging

final class DCMPix {
    let phase: Int, slice: Int
    var pwidth = 80, pheight = 64, id = 0, tot = 4
    var pixelSpacingX = 0.5, pixelSpacingY = 1.25, sliceInterval = 5.0
    var isOriginDefined = true, isRGB = false, frameofReferenceUID: String? = "1.2.3"
    var wl: Float = 10, ww: Float = 20
    var originX: Double, originY: Double, originZ: Double
    var orientation: [Double]
    var fImage: UnsafeMutablePointer<Float>?
    var overlayLayer: OverlayLayer?
    var base: Int { (phase + 1) * 1000 + slice * 100 }

    init(_ phase: Int, _ slice: Int) {
        self.phase = phase
        self.slice = slice
        let sign = slice == 3 ? -1.0 : 1.0
        orientation = [sign, 0, 0, 0, sign, 0, 0, 0, 1]
        originX = slice == 3 ? 39.5 : 0
        originY = slice == 3 ? 78.75 : 0
        originZ = Double(slice * 5)
    }

    func copy() -> Any { DCMPix(phase, slice) }
    func orientationDouble(_ o: inout [Double]) { o = orientation }
    func setOrientationDouble(_ o: inout [Double]) { orientation = o }
    func setOriginDouble(_ p: inout [Double]) { originX = p[0]; originY = p[1]; originZ = p[2] }
    func computeSliceLocation() {}
    /// The slice whose annotations this one took, and its own geometry as it took them: the lines tell it.
    var annotated: (slice: Int, placed: Bool, geometry: [Double])?
    var geometry: [Double] { orientation + [originX, originY, originZ, pixelSpacingX, pixelSpacingY, sliceInterval, Double(pwidth), Double(pheight)] }
    func takeAnnotations(from source: DCMPix, placed: Bool) { annotated = (source.slice, placed, geometry) }
}

@MainActor enum ITKTransform {
    static var calls = 0
    static var failOnSecondPhase = false
    static func reorient2Dimage(_ parameters: inout [Double], firstObject: DCMPix, firstObjectOriginal image: DCMPix,
                                 length: inout Int) -> UnsafeMutableRawPointer? {
        calls += 1
        if failOnSecondPhase && image.phase == 1 { return nil }
        precondition(image.slice == 3 && firstObject.slice == 1)
        let count = image.pwidth * image.pheight
        length = count * MemoryLayout<Float>.stride
        let bytes = malloc(length)!
        let p = bytes.assumingMemoryBound(to: Float.self)
        for i in 0..<count { p[i] = image.fImage![count - 1 - i] }
        return bytes
    }
}

@MainActor enum HorosAlertPanel {
    static var alerts: [String] = []
    static func runCritical(title: String, message: String, defaultButton: String, alternateButton: String?, otherButton: String?) {
        alerts.append(message)
    }
    static func runInformational(title: String, message: String, defaultButton: String, alternateButton: String?, otherButton: String?) {
        fatalError(message)
    }
}

@MainActor struct ViewerLoadingWait {
    let viewer: ViewerController
    let computesInterval: Bool
    func waitUntilLoaded() { precondition(!computesInterval) }
}

@MainActor final class View {
    var slices: [DCMPix] = []
    var curDCM: DCMPix?
    func setIndex(_ i: Int) { curDCM = slices[i] }
}

@MainActor final class ViewerController {
    static var source: ViewerController!
    static var opened: ViewerController?
    static var denyOpening = false
    var movies: [[DCMPix]] = [], files: [[Int]] = [], volumes: [NSData] = []
    var horos_curMovieIndex: Int16 = 0
    var horos_movieCount: Int { movies.count }
    let horos_imageView: View? = View()
    var horos_requestLoadingCancel = false, horos_curCLUTMenu = "", horos_curOpacityMenu = ""
    var window: NSWindow?
    func windowWillClose() -> Bool { false }
    func horos_pixArray(_ i: Int) -> [DCMPix] { movies[i] }
    func horos_fileList(at i: Int) -> Any? { files[i] }
    func startWaitProgressWindow(_ title: String, _ count: Int) -> Int { count }
    func waitIncrement(by wait: Int, _ step: Int) {}
    func endWaitWindow(_ wait: Int) {}
    func adjustSlider() {}
    func setPostprocessed(_ flag: Bool) {}
    func setWindowTitle(_ viewer: ViewerController) {}
    func setWL(_ wl: Float, ww: Float) {}
    func applyOpacityString(_ value: String) {}
    func applyCLUTString(_ value: String) { Self.source.setMovieIndex(horos_curMovieIndex) }

    func setMovieIndex(_ m: Int16) {
        horos_curMovieIndex = m
        horos_imageView!.slices = movies[Int(m)]
        horos_imageView!.setIndex(0)
    }

    static func newWindow(_ pixels: NSMutableArray, _ files: NSMutableArray, _ volume: NSData) -> ViewerController? {
        source.setMovieIndex(0)
        guard !denyOpening else { return nil }
        let viewer = ViewerController()
        viewer.addMovieSerie(pixels, files, volume)
        viewer.setMovieIndex(0)
        opened = viewer
        return viewer
    }
    func addMovieSerie(_ pixels: NSMutableArray, _ names: NSMutableArray, _ volume: NSData) {
        movies.append(pixels as! [DCMPix])
        files.append(names as! [Int])
        volumes.append(volume)
    }
    func computeInterval() {
        precondition(self !== Self.source)
        for m in movies.indices {
            movies[m].sort { $0.originZ < $1.originZ }
            files[m].sort()
        }
        setMovieIndex(0)
    }
}

@main enum Run {
    @MainActor static func main() {
        for order in [[0,1,2,3], [3,2,1,0]] {
            for scenario in ["valid", "frame", "position", "copyFailure", "windowFailure"] {
                check(order, scenario)
            }
        }
    }
    @MainActor static func check(_ order: [Int], _ scenario: String) {
        let src = ViewerController()
        ViewerController.source = src
        ViewerController.opened = nil
        ViewerController.denyOpening = scenario == "windowFailure"
        ITKTransform.calls = 0
        ITKTransform.failOnSecondPhase = scenario == "copyFailure"
        HorosAlertPanel.alerts = []
        let n = 80 * 64
        for t in 0..<2 {
            let data = NSMutableData(length: 4 * n * MemoryLayout<Float>.stride)!
            src.volumes.append(data)
            src.files.append(order)
            src.movies.append(order.enumerated().map { slot, i in
                let pix = DCMPix(t, i)
                let pixels = data.mutableBytes.assumingMemoryBound(to: Float.self) + slot * n
                for j in 0..<n { pixels[j] = Float(pix.base + (i == 3 ? n - 1 - j : j)) }
                pix.fImage = pixels
                return pix
            })
        }
        let other = src.movies[1].first { $0.slice == 0 }!
        if scenario == "frame" { other.frameofReferenceUID = "1.2.4" }
        if scenario == "position" { other.isOriginDefined = false }
        src.setMovieIndex(1)
        src.horos_imageView!.setIndex(order.firstIndex(of: 1)!)
        let model = src.horos_imageView!.curDCM!
        let syncKey = "org.isix.viewer.independentNavigation"
        Thread.current.threadDictionary[syncKey] = false
        ViewerSeriesReorientation(viewer: src).run()
        precondition(Thread.current.threadDictionary[syncKey] as? Bool == false)
        precondition(src.horos_curMovieIndex == 1 && src.horos_imageView!.curDCM === model)
        for t in 0..<2 {
            precondition(src.files[t] == order && src.movies[t].map(\.slice) == order)
            for p in src.movies[t] {
                for j in 0..<n { precondition(p.fImage![j] == Float(p.base + (p.slice == 3 ? n - 1 - j : j))) }
            }
        }
        if scenario == "valid" {
            let dst = ViewerController.opened!
            defer { Unmanaged.passUnretained(dst).release() }
            precondition(HorosAlertPanel.alerts.isEmpty && ITKTransform.calls == 2)
            precondition(dst.horos_curMovieIndex == 1 && dst.horos_imageView!.curDCM === dst.movies[1][1])
            precondition(dst.horos_imageView!.curDCM!.fImage![0] == 2100)
            for t in 0..<2 {
                precondition(dst.files[t] == [0,1,2,3])
                for i in 0..<4 {
                    let p = dst.movies[t][i]
                    precondition(p.phase == t && p.slice == i && p.orientation == model.orientation)
                    precondition(p.originX == 0 && p.originY == 0 && p.originZ == Double(5 * i))
                    // The annotations of the image resampled tell its new place; those of the others are their own.
                    if i == 3 {
                        precondition(p.annotated?.slice == 3 && p.annotated?.placed == true && p.annotated?.geometry == p.geometry)
                    } else {
                        precondition(p.annotated == nil)
                    }
                    for j in 0..<n { precondition(p.fImage![j] == Float((t + 1) * 1000 + i * 100 + j)) }
                }
            }
        } else {
            precondition(ViewerController.opened == nil && HorosAlertPanel.alerts.count == 1)
            if scenario == "position" || scenario == "frame" {
                precondition(ITKTransform.calls == 0)
                precondition(HorosAlertPanel.alerts[0].contains(scenario == "frame" ? "frame of reference" : "image position"))
            }
        }
        print("PASS: \(scenario), order \(order), reference 1:2100")
    }
}
'''

with tempfile.TemporaryDirectory() as tmp:
    folder = Path(tmp)
    target = ['-target', 'arm64-apple-macos15.0']
    flags = isix_modules.module_flags('IsiXImaging', folder / 'modules', target)
    (folder / 'Harness.swift').write_text(HARNESS)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-parse-as-library', *target, *flags,
                    isix_modules.ROOT / 'Horos/Sources/ViewerSeriesReorientation.swift', folder / 'Harness.swift',
                    '-o', folder / 'check'], check=True)
    subprocess.run([folder / 'check'], check=True, timeout=20)
