#!/usr/bin/env python3
"""A series whose first image is empty opens with a window that shows the others.

An image of one value gets a window made up for it, 20 wide, and a series
without a window in its files took it from the image it opened on: a map of
values up to 0.002 was black in every slice. SeriesOpeningWindow.swift is
compiled here over stand-ins of the view and of its images, with the rule of
IsiXImaging's ImageWindow. Checked:

- once the images are read, the view has the range of the first image with more
  than one value; an image not read yet and a colour one say nothing;
- the window of the file, that of the user, that of a series with each image's
  own, and the view of another window than the 2D viewer stay;
- the end of a load and the first drawing ask for it.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import subprocess
import sys
import tempfile

import isix_modules

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'
geometry = (sources / 'DCMView+Geometry.swift').read_text(encoding='utf-8')
restore = geometry[geometry.index('func updatePresentationState(fromSeriesOnlyImageLevel onlyImage: Bool, scale: Bool, offset: Bool) {'):]
load = (sources / 'ViewerSeriesLoad.swift').read_text(encoding='utf-8')
deliver = load[load.index('    func deliver(_ result: SeriesLoadResult) {'):]
if 'if !onlyImage { SeriesOpeningWindow.settle(self) }' not in restore[:restore.index('\n    }\n')] \
        or 'SeriesOpeningWindow.settle(viewer.horos_imageView)' not in deliver[:deliver.index('\n    }\n')]:
    sys.exit('FAIL: a series opened on a flat image keeps the window made up for it')

program = r'''
import Foundation
import IsiXImaging

final class DCMPix {
    let pixels: UnsafeMutablePointer<Float>, pwidth = 2, pheight = 2
    var isRGB = false, savedWW: Float = 0, savedWL: Float = 0, loaded = true
    var horos_fImage: UnsafeMutablePointer<Float>? { pixels }
    init(_ values: [Float]) {
        pixels = .allocate(capacity: 4)
        for i in 0..<4 { pixels[i] = values[i % values.count] }
    }
    func isLoaded() -> Bool { loaded }
}
@MainActor final class DCMView {
    var twoD = true, horos_COPYSETTINGSINSERIES = true, windowLevelState = WindowLevelState(level: 10, width: 20), set = 0
    let horos_dcmPixList: NSMutableArray!, curDCM: DCMPix?
    init(_ images: [DCMPix]) { (horos_dcmPixList, curDCM) = (NSMutableArray(array: images), images.first) }
    func is2DViewer() -> Bool { twoD }
    func setWLWW(_ level: Float, _ width: Float) { (windowLevelState, set) = (WindowLevelState(level: level, width: width), set + 1) }
    func settled() -> [Float] {
        SeriesOpeningWindow.settle(self)
        return [windowLevelState.level, windowLevelState.width]
    }
}

@main @MainActor struct Test {
    static var failed = false
    static func check(_ condition: Bool, _ message: String) {
        if !condition { failed = true; print("FAIL:", message) }
    }
    static func map() -> [DCMPix] { [DCMPix([0]), DCMPix([0]), DCMPix([0, 0.002]), DCMPix([0, 0.001])] }
    static func main() {
        let view = DCMView(map())
        check(view.settled() == [0.001, 0.002], "a map whose first slice is empty is black")
        check(view.settled() == [0.001, 0.002] && view.set == 1, "the window is set again")

        let loading = map()
        loading[2].loaded = false
        loading[3].isRGB = true
        check(DCMView(loading).settled() == [10, 20], "an image not read, or a colour one, gives the window")
        let windowed = DCMView(map())
        (windowed.curDCM!.savedWL, windowed.curDCM!.savedWW) = (10, 20)
        check(windowed.settled() == [10, 20], "the window of the file is replaced")
        let made = DCMView(map())
        (made.curDCM!.savedWL, made.curDCM!.savedWW) = (40, 400)
        check(made.settled() == [0.001, 0.002], "a map made of a series with a window is black")
        let user = DCMView(map())
        user.windowLevelState = WindowLevelState(level: 0.01, width: 0.05)
        check(user.settled() == [0.01, 0.05], "the window of the user is replaced")
        let own = DCMView(map()), other = DCMView(map())
        (own.horos_COPYSETTINGSINSERIES, other.twoD) = (false, false)
        check(own.settled() == [10, 20] && other.settled() == [10, 20], "a view that is not one of the series takes its range")
        SeriesOpeningWindow.settle(nil)
        if failed { exit(1) }
        print("PASS: a series opened on a flat image takes the range of the first image that has one")
    }
}
'''

with tempfile.TemporaryDirectory(prefix='flat-first-image-') as folder:
    folder = Path(folder)
    (folder / 'Test.swift').write_text(program)
    module = isix_modules.module_flags('IsiXImaging', folder / 'module')
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-parse-as-library', str(folder / 'Test.swift'),
                    str(sources / 'SeriesOpeningWindow.swift'), *module, '-o', str(folder / 'test')], check=True)
    sys.exit(subprocess.run([str(folder / 'test')]).returncode)
