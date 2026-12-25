#!/usr/bin/env python3
"""The 3D Scissor State is saved and loaded only in a window that holds the series as its files have it.

The state is one file for each series and holds the voxels alone, so its size
is all a load can check, and a reslice keeps the size: saved in the axial
plane, it was written over the volume of a window opened on the coronal
series, slice after slice, and the 2D viewer, which shares the volume, showed
the same jumble. Saved from there, it replaced the axial state.

The buttons, the menu and the action of the view, and the window's rule, are
compiled as written with the type that reads and writes the file, between
stand-ins for the window, the slices and the alerts, and driven through a
window on the series, one on the resliced series, and one whose 2D viewer
changed plane, or flipped its slices, since.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the compiler
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'


def member(file, name):
    text = (sources / file).read_text()
    found = re.search(r'\n    (?:final |static |private )*func ' + name + r'\(.*?\n    \}\n', text, re.S)
    assert found, f'{name} is no longer in {file}'
    return found.group(0)


rule = ''.join(member('VRController+State.swift', name) for name in ('horosStateIsSeries', 'horosScissorStateIsSeries')) + \
    ''.join(member('VRController+Editing.swift', name) for name in
            ('horosSliceGeometry', 'horosRecordSliceGeometry', 'horosSlicesKeepGeometryAsRead'))
view = (sources / 'VRView+Scissors.swift').read_text().split('    // MARK: - Saved state\n')
assert len(view) == 2, 'the view has one section for the saved state'

DRIVER = r'''
import AppKit

extension Notification.Name { static let OsirixUpdateVolumeData = Notification.Name("updated") }
let HorosAlertDefaultResponse = 1
@MainActor enum HorosAlertPanel {
    static var messages: [String] = []
    @discardableResult static func run(title: String, message: String, defaultButton: String?,
                                       alternateButton: String?, otherButton: String?) -> Int {
        messages.append(message)
        return HorosAlertDefaultResponse
    }
}
@MainActor final class WaitRendering {
    init?(_ text: String) {}
    func showWindow(_ sender: Any?) {}
    func close() {}
}
final class DicomImage: NSObject { func sopInstanceUID() -> String! { "1.2.3" } }
final class DCMPix: NSObject {
    let pwidth: Int, pheight: Int, isRGB = false, frameNo = 0
    var orientation: [Double]
    init(_ width: Int, _ height: Int, _ orientation: [Double]) { (pwidth, pheight, self.orientation) = (width, height, orientation) }
    func orientationDouble(_ c: UnsafeMutablePointer<Double>!) { for i in 0..<9 { c[i] = orientation[i] } }
    // A resliced slice keeps the image of the first slice of the series.
    func imageObj() -> DicomImage? { DicomImage() }
}
final class ViewerController {
    var processed = false
    func postprocessed() -> Bool { processed }
}
@MainActor final class VRController {
    static var file = ""
    static func getUniqueFilenameScissorState(for image: DicomImage) -> String! { file }
    let viewer2DStorage: ViewerController?
    let horosSlicesFromFiles: Bool
    var horosSliceGeometryAsRead: [Double] = []
    let pixLists: [NSMutableArray?], volumeData: [NSData?], maxMovieIndex: Int16 = 1
    var undoCopies = 0, ownChanges = 0, horosHasUndo = false
    func curPixList() -> NSMutableArray? { pixLists[0] }
    func curMovieIndex() -> Int16 { 0 }
    func prepareScissorLoadUndo(phase: Int, volume: NSData, count: Int) -> Bool { undoCopies += 1; return true }
    func horosChangingOwnVolume(_ change: () -> Void) { ownChanges += 1; change() }
    init(_ viewer: ViewerController?, width: Int, height: Int, slices: Int, orientation: [Double], first: Float) {
        viewer2DStorage = viewer
        horosSlicesFromFiles = viewer.map { !$0.postprocessed() } ?? false
        pixLists = [NSMutableArray(array: (0..<slices).map { _ in DCMPix(width, height, orientation) })]
        let voxels = (0..<(width * height * slices)).map { first + Float($0) }
        volumeData = [NSMutableData(data: voxels.withUnsafeBufferPointer { Data(buffer: $0) })]
        horosRecordSliceGeometry()
    }
    var voxels: Data { Data(bytes: volumeData[0]!.bytes, count: volumeData[0]!.length) }
    func cut() { memset(UnsafeMutableRawPointer(mutating: volumeData[0]!.bytes), 0, 64) }
    func turn() { for case let pix as DCMPix in pixLists[0]! { pix.orientation[0] *= -1 } }
''' + rule + r'''
}
final class VTK { func reapplyAppliedCrop() -> Bool { false }; func executeCropCallback() {} }
@MainActor final class VRView: NSObject {
    var horos_controller: VRController?
    let horos_vtk = VTK()
    let scissorStateMatrix: NSMatrix?
    var horos_firstObject: DCMPix? { horos_controller?.curPixList()?.firstObject as? DCMPix }
    init(_ controller: VRController) {
        horos_controller = controller
        let matrix = NSMatrix(frame: .zero, mode: .highlightModeMatrix, cellClass: NSButtonCell.self,
                              numberOfRows: 1, numberOfColumns: 3)
        for tag in 0..<3 { matrix.cell(atRow: 0, column: tag)?.tag = tag }
        scissorStateMatrix = matrix
        super.init()
        updateScissorStateButtons()
    }
    /// Save, Load and Delete, as the buttons and as the menu have them.
    var buttons: [Bool] { (0..<3).map { scissorStateMatrix!.cell(withTag: $0)!.isEnabled } }
    var menu: [Bool] { (0..<3).map { validateMenuItem(item($0)) } }
    @objc func undo(_ sender: Any?) {}
    func item(_ tag: Int) -> NSMenuItem {
        let item = NSMenuItem(title: "", action: #selector(scissorStateButtons(_:)), keyEquivalent: "")
        item.tag = tag
        return item
    }
''' + view[1] + r'''

@MainActor func check(_ condition: Bool, _ what: String, line: Int = #line) {
    if !condition { print("FAIL (line \(line)): \(what)"); exit(1) }
}
@MainActor func run() throws {
    let axial = [1.0, 0, 0, 0, 1, 0, 0, 0, 1], coronal = [1.0, 0, 0, 0, 0, -1, 0, 1, 0]
    let url = URL(fileURLWithPath: CommandLine.arguments[1])
    VRController.file = url.path
    func stored() -> Data? { try? Data(contentsOf: url) }

    // On the series: saved after a cut, and loaded.
    let viewer = ViewerController()
    let opened = VRController(viewer, width: 8, height: 8, slices: 6, orientation: axial, first: 1)
    let window = VRView(opened)
    let whole = opened.voxels
    check(window.buttons == [true, false, false] && window.menu == [true, false, false], "nothing saved yet")
    // The view answers for Undo while it has the keys: only with a copy to put back.
    for hasUndo in [false, true] {
        opened.horosHasUndo = hasUndo
        check(window.validateMenuItem(NSMenuItem(title: "", action: #selector(VRView.undo(_:)), keyEquivalent: "")) == hasUndo, "Undo with a copy: \(hasUndo)")
    }
    opened.cut()
    let cut = opened.voxels
    window.scissorStateButtons(window.item(0))
    check(stored() == cut, "the cut is saved, the voxels alone")
    check(window.buttons == [true, true, true] && window.menu == [true, true, true], "a state is there")
    try whole.write(to: url)          // a file of a former version: the voxels alone
    window.scissorStateButtons(window.item(1))
    check(opened.voxels == whole && opened.undoCopies == 1 && HorosAlertPanel.messages.isEmpty, "loaded, with its undo")
    check(opened.ownChanges == 1, "the window tells of the load as a change of its own, not as an edit made elsewhere")

    // On the coronal of the same series, with as many voxels: neither, by any way in.
    let resliced = ViewerController()
    resliced.processed = true
    let other = VRController(resliced, width: 8, height: 6, slices: 8, orientation: coronal, first: 1000)
    let plane = VRView(other), before = other.voxels
    check(before.count == whole.count, "premise: the reslice keeps the size")
    check(plane.buttons == [false, false, true] && plane.menu == [false, false, true], "resliced: only Delete")
    for tag in [1, 0] {
        HorosAlertPanel.messages = []
        plane.scissorStateButtons(plane.item(tag))
        check(other.voxels == before && other.undoCopies == 0, "resliced: the volume is left as it was")
        check(stored() == whole, "resliced: the state saved is left as it was")
        check(HorosAlertPanel.messages.count == 1 && HorosAlertPanel.messages[0].contains("resliced"), "resliced: it says why")
    }

    // The 2D viewer changed plane since the window opened: the window keeps the series.
    viewer.processed = true
    window.updateScissorStateButtons()
    check(window.buttons == [true, true, true] && window.menu == [true, true, true], "after a change of plane")
    opened.cut()
    window.scissorStateButtons(window.item(0))
    check(stored() == cut, "saved after a change of plane")
    try whole.write(to: url)
    window.scissorStateButtons(window.item(1))
    check(opened.voxels == whole, "loaded after a change of plane")

    // Its slices flipped in place: not the series' voxels, until flipped back.
    HorosAlertPanel.messages = []
    opened.turn()
    opened.cut()
    check(window.menu == [false, false, true], "flipped in place")
    window.scissorStateButtons(window.item(1))
    window.scissorStateButtons(window.item(0))
    check(opened.voxels == cut && stored() == whole && HorosAlertPanel.messages.count == 2, "flipped in place: refused")
    opened.turn()
    check(window.buttons == [true, true, true] && window.menu == [true, true, true], "flipped back")

    // A window given no 2D viewer, a plugin's: as before.
    let alone = VRView(VRController(nil, width: 8, height: 8, slices: 6, orientation: axial, first: 1))
    check(alone.buttons == [true, true, true] && alone.menu == [true, true, true], "without a 2D viewer")

    // Delete, from the resliced window.
    plane.scissorStateButtons(plane.item(2))
    check(stored() == nil && plane.buttons == [false, false, false] && plane.menu == [false, false, false], "deleted")
}
try MainActor.assumeIsolated { try run() }
print("PASS: the 3D Scissor State is saved and loaded only on the volume of the series, and deleted from any window")
'''

with tempfile.TemporaryDirectory(prefix='horos-vr-scissor-state-') as directory:
    folder = Path(directory)
    (folder / 'main.swift').write_text(DRIVER)
    subprocess.run(['xcrun', 'swiftc', '-Onone', '-suppress-warnings',
                    str(root / 'Modules/IsiXVolumeRendering/Sources/VolumeScissorState.swift'),
                    str(folder / 'main.swift'), '-o', str(folder / 'probe')], check=True)
    sys.exit(subprocess.run([str(folder / 'probe'), str(folder / 'state')]).returncode)
