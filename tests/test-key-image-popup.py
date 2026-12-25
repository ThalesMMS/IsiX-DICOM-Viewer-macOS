#!/usr/bin/env python3
"""What the 2D viewer shows when its popup asks for the key images alone, and
the commands that mark every image of its series.

The whole ViewerController+KeyImages.swift is compiled over doubles of the
viewer, the database window and the records, with the real modules it imports.
The database window of the test puts in the viewer the lists it is asked to
open, and decides by the real rule (SeriesLoadRules.showsOnlyKeyImages) whether
they are key images alone, as the loading of a series does; or it refuses, as
while a 3D window uses the volume. It is checked that:

- in a series without key images the popup says so and goes back to all images,
  and the next series opens whole: the strip has the marks made meanwhile;
- with key images they are shown alone, and the next series opens so too;
- a viewer that keeps its series goes back to the choice it had, either way;
- marking or unmarking every image asks first when some are key images and not
  all, saying how many; Cancel changes and saves nothing; "Do not ask again"
  is kept for the next times; all the images are marked in one go;
- a 4D series, of one series or of several, shows the key images of all its
  time points, and comes back with the same time points; without an image
  deleted meanwhile; and a series opened after it is only itself.

No app and no DICOM file are needed.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs

sys.path.insert(0, str(Path(__file__).resolve().parent))
import isix_modules  # noqa: E402

root = Path(__file__).resolve().parents[1]

DOUBLES = r'''
import AppKit
import CoreData
import IsiXImaging
import IsiXPreferences

final class DicomDatabase { var saves = 0; func save(_ error: Any?) -> Bool { saves += 1; return true } }
final class RemoteDicomDatabase {
    static func database(of object: NSManagedObject?) -> RemoteDicomDatabase? { nil }
    func object(_ object: NSManagedObject?, setValue value: Any?, forKey key: String) {}
}
final class N2ManagedObjectContext: NSManagedObjectContext, @unchecked Sendable { var database: DicomDatabase? }

@objc(DicomSeries) final class DicomSeries: NSManagedObject {
    var images: [DicomImage] = []
    func keyImages() -> NSSet? { NSSet(array: images.filter(\.isKey)) }
}
@objc(DicomImage) final class DicomImage: NSManagedObject {
    var isKey = false
    @objc var isKeyImage: NSNumber { get { isKey as NSNumber } set { isKey = newValue.boolValue } }
    @objc var series: DicomSeries?
    func completePath() -> String! { "" }
    /// The marks made, one entry each time, with the images it was made of.
    nonisolated(unsafe) static var marked: [Int] = []
    static func setIsKey(_ f: NSNumber?, of images: [DicomImage]) {
        marked.append(images.count)
        for image in images { image.isKey = f?.boolValue ?? false }
    }
}

final class Preferences: PreferenceStore, @unchecked Sendable {
    var values: [String: Any] = [:]
    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
    func isGivenAsLaunchArgument(_ key: String) -> Bool { false }
}
@MainActor final class ProcessGraph { var currentBrowser: BrowserController? }
@MainActor final class ViewerSessionGraph {
    let processGraph = ProcessGraph()
    let preferences: any PreferenceStore = Preferences()
}

final class ImageNavigationSlider: NSSlider { var keyImagesFrame = -1, keyImages = IndexSet(), flippedData = false }
@MainActor final class ImageView {
    var curImage = 0, flippedData = false, needsDisplay = false
    var series: NSManagedObject?
    func seriesObj() -> NSManagedObject? { series }
    func setIndex(_ index: Int) { curImage = index }
    func sendSyncMessage(_ increment: Int) {}
    func displayIfNeeded() {}
}
enum ViewerSender {
    static func state(_ sender: Any?) -> Int { (sender as? NSButton)?.state.rawValue ?? 0 }
    static func tag(_ sender: Any?) -> Int { (sender as? NSControl)?.tag ?? 0 }
}
/// What the user was told.
@MainActor enum HorosAlertPanel {
    static var told: [String] = []
    @discardableResult
    static func run(title: String?, message: String?, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        told.append(message ?? "")
        return 1
    }
}
final class ViewerGeometryState { let keyImagePhases = KeyImagePhases() }

@MainActor public class ViewerController: NSObject {
    var lists: [NSMutableArray] = []
    let sessionGraph: ViewerSessionGraph! = ViewerSessionGraph()
    var horos_imageView: ImageView? = ImageView()
    var horos_slider: NSSlider? = ImageNavigationSlider()
    var horos_curMovieIndex: Int16 = 0
    var horos_maxMovieIndex: Int16 { Int16(lists.count) }
    var horos_postprocessed = false, horos_displayOnlyKeyImages = false
    var keyImageCheck: NSButton? = NSButton()
    var horos_keyImagePopUpButton: NSPopUpButton? = { let p = NSPopUpButton(); p.addItems(withTitles: ["All Images", "Key Images"]); return p }()
    let geometryState = ViewerGeometryState()

    func horos_fileList(at index: Int) -> NSMutableArray? { lists.indices.contains(index) ? lists[index] : nil }
    func horos_roiList(at index: Int) -> NSMutableArray? { nil }
    func buildMatrixPreview(_ show: Bool) {}
    func checkEverythingLoaded() {}
    func showCurrentThumbnail(_ sender: Any?) {}
    func updateNavigator() {}
    func adjustSlider() {}
}

@MainActor final class BrowserController {
    static var horos_dontShowOpenSubSeries = false
    /// A window uses the volume of the viewer, which keeps its series.
    var refuses = false
    func childrenArray(_ item: Any?) -> [Any]? { (item as? DicomSeries)?.images }
    func loadSeries(_ series: NSManagedObject?, _ viewer: ViewerController, _ first: Bool, keyImagesOnly: Bool) -> ViewerController? {
        let images = childrenArray(series) ?? [], keys = images.filter { ($0 as! DicomImage).isKey }
        return openViewer(fromImages: [keyImagesOnly && !keys.isEmpty ? keys : images], movie: false, viewer: viewer, keyImagesOnly: keyImagesOnly)
    }
    func openViewer(fromImages lists: [[Any]], movie: Bool, viewer: ViewerController, keyImagesOnly: Bool, tryToFlipData: Bool = false) -> ViewerController? {
        if refuses { return nil }
        precondition(movie || lists.count == 1)
        viewer.lists = lists.map { NSMutableArray(array: $0) }
        viewer.horos_curMovieIndex = 0
        viewer.horos_imageView?.curImage = 0
        let first = lists[0] as! [DicomImage]
        viewer.horos_displayOnlyKeyImages = SeriesLoadRules.showsOnlyKeyImages(listed: first.map(\.isKey), seriesCount: first[0].series!.images.count, postprocessed: false)
        viewer.horos_keyImagePopUpButton?.selectItem(at: viewer.horos_displayOnlyKeyImages ? 1 : 0)
        viewer.geometryState.keyImagePhases.seriesShown(viewer.horos_fileList(at: 0) as? [Any] ?? [])
        return viewer
    }
}

/// The question asked over a choice made by hand, and the answer given.
@MainActor final class NSAlert {
    enum Style { case warning }
    static var asked: [String] = [], answer = NSApplication.ModalResponse.alertFirstButtonReturn, suppresses = false
    var alertStyle = Style.warning, messageText = "", informativeText = "", showsSuppressionButton = false
    let suppressionButton: NSButton? = NSButton()
    func addButton(withTitle title: String) {}
    func runModal() -> NSApplication.ModalResponse {
        Self.asked.append(informativeText)
        suppressionButton?.state = Self.suppresses ? .on : .off
        return Self.answer
    }
}
'''

DRIVER = r'''
import AppKit
import CoreData

@MainActor func run() -> Int32 {
    var failures = 0
    func check(_ condition: Bool, _ what: String) {
        if !condition { print("FAIL: \(what)"); failures += 1 }
    }

    let model = NSManagedObjectModel()
    model.entities = ["DicomSeries", "DicomImage"].map { name in
        let e = NSEntityDescription(); e.name = name; e.managedObjectClassName = name; return e
    }
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    _ = try! coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
    let context = N2ManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
    context.persistentStoreCoordinator = coordinator
    let database = DicomDatabase()
    context.database = database
    /// A series of `count` images, those at `keys` marked.
    func series(_ count: Int, keys: Set<Int> = []) -> DicomSeries {
        let series = DicomSeries(entity: model.entitiesByName["DicomSeries"]!, insertInto: context)
        series.images = (0..<count).map { place in
            let image = DicomImage(entity: model.entitiesByName["DicomImage"]!, insertInto: context)
            (image.series, image.isKey) = (series, keys.contains(place))
            return image
        }
        return series
    }

    let viewer = ViewerController(), browser = BrowserController()
    viewer.sessionGraph.processGraph.currentBrowser = browser
    let slider = viewer.horos_slider as! ImageNavigationSlider
    func open(_ lists: [[DicomImage]]) { _ = browser.openViewer(fromImages: lists, movie: lists.count > 1, viewer: viewer, keyImagesOnly: false) }
    func choose(_ item: Int) {
        viewer.horos_keyImagePopUpButton?.selectItem(at: item)
        viewer.keyImageDisplayButton(nil)
    }
    /// The next series, opened as the viewer shows this one.
    func next(_ series: DicomSeries) { _ = browser.loadSeries(series, viewer, true, keyImagesOnly: viewer.horos_displayOnlyKeyImages) }
    var shown: [Int] { viewer.lists.map(\.count) }
    var popup: Int { viewer.horos_keyImagePopUpButton?.indexOfSelectedItem ?? -1 }

    // The key images of a series that has none.
    let none = series(5), some = series(8, keys: [1, 2, 6])
    open([none.images])
    choose(1)
    check(HorosAlertPanel.told == ["No key images have been selected in this series."], "the alert: \(HorosAlertPanel.told)")
    check(!viewer.horos_displayOnlyKeyImages && popup == 0 && shown == [5], "all images again: \(viewer.horos_displayOnlyKeyImages), popup \(popup), \(shown)")
    viewer.horos_imageView?.curImage = 3
    viewer.keyImageCheck?.state = .off
    viewer.setKeyImage(nil)
    check(slider.keyImages == IndexSet([3]), "the strip has the image marked next: \(Array(slider.keyImages))")
    next(some)
    check(shown == [8] && popup == 0, "the next series opens whole: \(shown)")

    // Key images there are, and the next series.
    choose(1)
    check(shown == [3] && viewer.horos_displayOnlyKeyImages && popup == 1, "the key images alone: \(shown), popup \(popup)")
    next(none)
    check(shown == [1] && viewer.horos_displayOnlyKeyImages, "the next series opens with its key image: \(shown)")
    choose(0)
    check(shown == [5] && !viewer.horos_displayOnlyKeyImages && popup == 0, "all its images: \(shown), popup \(popup)")

    // The viewer keeps its series.
    browser.refuses = true
    choose(1)
    check(shown == [5] && !viewer.horos_displayOnlyKeyImages && popup == 0, "key images refused: \(viewer.horos_displayOnlyKeyImages), popup \(popup)")
    browser.refuses = false
    choose(1)
    browser.refuses = true
    choose(0)
    check(shown == [1] && viewer.horos_displayOnlyKeyImages && popup == 1, "all images refused: \(viewer.horos_displayOnlyKeyImages), popup \(popup)")
    browser.refuses = false
    choose(0)
    check(HorosAlertPanel.told.count == 1, "one alert in all: \(HorosAlertPanel.told)")

    // Marking every image over a choice made by hand.
    let chosen = series(8, keys: [1, 2, 6])
    func marks() -> [Int] { chosen.images.indices.filter { chosen.images[$0].isKey } }
    open([chosen.images])
    (DicomImage.marked, database.saves) = ([], 0)
    NSAlert.answer = .alertSecondButtonReturn
    NSAlert.suppresses = true
    viewer.setAllKeyImages(nil)
    viewer.setAllNonKeyImages(nil)
    check(NSAlert.asked.count == 2 && NSAlert.asked.allSatisfy { $0.hasPrefix("3 of 8 images") }, "asked each time, with the numbers: \(NSAlert.asked)")
    check(marks() == [1, 2, 6] && DicomImage.marked.isEmpty && database.saves == 0, "Cancel changes nothing: \(marks()), \(DicomImage.marked), \(database.saves)")
    NSAlert.answer = .alertFirstButtonReturn
    NSAlert.suppresses = false
    viewer.setAllKeyImages(nil)
    check(NSAlert.asked.count == 3 && marks().count == 8 && DicomImage.marked == [8] && database.saves == 1,
          "all marked in one go: \(NSAlert.asked.count), \(marks().count), \(DicomImage.marked), \(database.saves)")
    viewer.setAllNonKeyImages(nil)
    viewer.setAllKeyImages(nil)
    viewer.setAllNonKeyImages(nil)
    check(NSAlert.asked.count == 3 && marks().isEmpty, "nothing asked with every image marked, or none: \(NSAlert.asked.count)")
    chosen.images[4].isKey = true
    NSAlert.suppresses = true
    viewer.setAllKeyImages(nil)
    chosen.images[4].isKey = false
    viewer.setAllNonKeyImages(nil)
    check(NSAlert.asked.count == 4 && marks().isEmpty, "not asked again: \(NSAlert.asked.count)")

    // Three time points of five images, of one series and of three.
    func same(_ lists: [NSMutableArray], _ phases: [[DicomImage]]) -> Bool {
        lists.count == phases.count && zip(lists, phases).allSatisfy { ($0 as! [DicomImage]).elementsEqual($1, by: ===) }
    }
    let one = series(15, keys: [1, 6, 7, 14])
    let several = [series(5, keys: [0]), series(5, keys: [2]), series(5, keys: [0, 1, 4])]
    for (name, phases) in [("one series", (0..<3).map { Array(one.images[$0 * 5..<$0 * 5 + 5]) }), ("three series", several.map(\.images))] {
        let keys = phases.flatMap { $0 }.filter(\.isKey)
        open(phases)
        viewer.horos_curMovieIndex = 1
        choose(1)
        check(same(viewer.lists, [keys]) && viewer.horos_displayOnlyKeyImages && popup == 1, "\(name): the key images of every time: \(shown), popup \(popup)")
        choose(1)
        check(same(viewer.lists, [keys]) && popup == 1, "\(name): asked again: \(shown)")
        browser.refuses = true
        choose(0)
        browser.refuses = false
        choose(0)
        check(same(viewer.lists, phases) && !viewer.horos_displayOnlyKeyImages && popup == 0, "\(name): the time points again: \(shown), popup \(popup)")
        choose(1)
        open([none.images])
        choose(0)
        check(same(viewer.lists, [none.images]), "\(name): a series opened after it: \(shown)")
    }
    // A time point of key images alone is not the choice of them.
    let first = series(4, keys: [0, 1])
    open([Array(first.images[0..<2]), Array(first.images[2..<4])])
    choose(0)
    check(shown == [2, 2] && !viewer.horos_displayOnlyKeyImages && popup == 0, "a time point of key images: \(shown), popup \(popup)")
    choose(1)
    context.delete(first.images[3])
    choose(0)
    check(shown == [2, 1], "an image deleted meanwhile: \(shown)")
    // A row for a whole file is in the list once for each frame, and opens once.
    let cine = series(2, keys: [1])
    open(cine.images.map { [$0, $0, $0] })
    choose(1)
    choose(0)
    check(same(viewer.lists, cine.images.map { [$0] }), "the rows of whole files: \(shown)")

    if failures == 0 { print("ok") }
    return failures == 0 ? 0 : 1
}

exit(MainActor.assumeIsolated { run() })
'''


def main():
    with tempfile.TemporaryDirectory(prefix='horos-key-popup-') as directory:
        work = Path(directory)
        (work / 'doubles.swift').write_text(DOUBLES)
        (work / 'main.swift').write_text(DRIVER)
        flags = []
        for module in ('IsiXPreferences', 'IsiXImaging'):
            flags += isix_modules.module_flags(module, work / 'internal')
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '5', '-module-cache-path', str(work / 'cache'), *flags,
                                str(root / 'Horos/Sources/ViewerController+KeyImages.swift'), str(work / 'doubles.swift'), str(work / 'main.swift'),
                                '-o', str(work / 'check')], capture_output=True, text=True, timeout=600)
        if built.returncode:
            print('FAIL: the source does not compile with its doubles\n' + built.stderr[-4000:])
            return 1
        run = subprocess.run([str(work / 'check')], capture_output=True, text=True, timeout=60)
        if run.returncode or run.stdout.strip() != 'ok':
            print((run.stdout + run.stderr).strip()[-4000:] or f'FAIL: the check exited with {run.returncode}')
            return 1
    print('PASS: the popup and the choice for the next series are what the viewer shows, after an alert or a refusal too; '
          'marking every image over a choice made by hand asks first; a 4D series shows the key images of all its time points and comes back with them')
    return 0


if __name__ == '__main__':
    sys.exit(main())
