#!/usr/bin/env python3
"""Exercise the database popover's controls with an in-memory image source.

Run the AppKit view, series actions, wheel, decoder scheduling and frame reuse.
Only the database rows and pixel source are synthetic. The view receives
wheel events directly, without moving the mouse.
"""
from pathlib import Path
import subprocess
import tempfile

import isix_modules
import private_tmpdir  # noqa: F401
import sources

preview = sources.source_text('StudyPreview')
fields = preview[preview.index('    private var series:'):preview.index('    private var privacy:')]
navigation = preview[preview.index('    private func prepare('):preview.index('    @objc private nonisolated func revalidate(')]
loading = preview[preview.index('    private func identity('):preview.rindex('\n}')]
wheel = preview[preview.index('    private func handlesWheel('):preview.index('    private var matches:')]
monitor_start = preview.index('        preview.eventMonitor =')
monitor = preview[monitor_start:preview.index('\n    }\n', monitor_start)]
driver = r'''
import AppKit
import Synchronization
import IsiXDatabase
import IsiXImaging

final class Wheel: NSEvent {
    var point = NSPoint.zero
    weak var destination: NSWindow?
    override var window: NSWindow? { destination }
    override var locationInWindow: NSPoint { point }
    override var type: NSEvent.EventType { .scrollWheel }
    var delta: CGFloat = 1
    override var deltaY: CGFloat { delta }
    override var hasPreciseScrollingDeltas: Bool { false }
    var finished = true
    override var phase: NSEvent.Phase { finished ? .ended : [] }
    override var momentumPhase: NSEvent.Phase { [] }
}
final class MyOutlineView: NSOutlineView {
    func previewRow(at point: NSPoint, flags: NSEvent.ModifierFlags) -> Int? { nil }
}
enum ViewerPreferences { case scrollWheelReversed }
@MainActor final class PreferencesSource: NSObject {
    static let process = PreferencesSource()
    var preferences: PreferencesSource { self }
    subscript(key: ViewerPreferences) -> Bool { false }
}
final class DicomStudy {
    let modality: String? = "CT", date: Date? = Date(), managedObjectContext = NSObject()
    var rows = [DicomSeries]()
    func imageSeriesContainingPixels(_ pixels: Bool) -> NSArray { rows as NSArray }
}
final class DicomSeries {
    let name: String?, modality: String? = "CT", isDeleted = false
    weak var study: DicomStudy?
    var images: [DicomImage]?
    init(_ study: DicomStudy, _ name: String, count: Int, frames: Int = 1) {
        self.study = study
        self.name = name
        self.images = (0..<count).map { DicomImage(self, frames, row: $0) }
        study.rows.append(self)
    }
    func sortedImages() -> [Any]? { images }
}
final class DicomImage {
    let numberOfFrames: NSNumber, row: Int
    var isDeleted = false, frameID: NSNumber?
    var uid = UUID().uuidString
    weak var series: DicomSeries?
    init(_ series: DicomSeries, _ frames: Int, row: Int) {
        self.series = series
        self.row = row
        numberOfFrames = NSNumber(value: frames)
    }
    func completePathWithNoDownloadAndLocalOnly() -> String? { #filePath }
}
enum BrowserController {
    static func horos_previewFrame(for image: DicomImage, frame: Int32) -> PreviewFrame? {
        PreviewFrame(path: #filePath, sopInstanceUID: image.uid, seriesInstanceUID: image.series!.name!,
                     sopClassUID: "1.2.840.10008.5.1.4.1.1.2", modality: "CT", frameNumber: Int(frame),
                     frameCount: image.numberOfFrames.intValue, rows: 512, columns: 512, seriesID: image.row)
    }
}
final class DCMPix {
    static let reads = Mutex<[Int]>([])
    let sample: Int
    let pixelRatio = 1.0
    init?(path: String, _ pos: Int, _ total: Int, _ pointer: UnsafePointer<Float>?, _ number: Int, _ row: Int,
          isBonjour: Bool, imageObj: Any?) {
        precondition(!isBonjour && imageObj == nil && !Thread.isMainThread)
        sample = number + row
    }
    func image() -> NSImage? {
        Self.reads.withLock { $0.append(sample) }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 512, pixelsHigh: 512,
                                   bitsPerSample: 8, samplesPerPixel: 1, hasAlpha: false, isPlanar: false,
                                   colorSpaceName: .deviceWhite, bytesPerRow: 512, bitsPerPixel: 8)!
        memset(rep.bitmapData!, Int32(sample), 512 * 512)
        let result = NSImage()
        result.addRepresentation(rep)
        return result
    }
}
@MainActor final class Preview: NSViewController {
    let popover = NSPopover(), hovering = false, matches = true
    var hidden = false, study: DicomStudy?, outline: MyOutlineView?
    var row = 0
    var eventMonitor: Any?
    @objc func scrolled() {}
    @objc func revalidate() {}
    FIELDS
    WHEEL
    NAVIGATION
    LOADING

    func open(over list: MyOutlineView) {
        outline = list
        popover.animates = false
        popover.behavior = .transient
        popover.contentViewController = self
        popover.show(relativeTo: list.bounds, of: list, preferredEdge: .maxY)
        precondition(popover.isShown && view.window != nil)
        let preview = self
        MONITOR
    }

    func close() {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        resetFrames()
        popover.close()
    }

    func drain() {
        let deadline = Date().addingTimeInterval(3)
        while imageRequest != nil && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        precondition(imageRequest == nil, "the decoder did not drain")
        precondition(frames.count <= 7)
    }

    func expect(_ index: Int) {
        precondition(shown == index && imageLabel.stringValue.hasSuffix(" \(index + 1)/\(stack.count)"))
        guard let frame = frames[index], let bytes = frame.picture.pixels.dataProvider?.data else { preconditionFailure() }
        precondition(CFDataGetBytePtr(bytes)[0] == index)
        precondition(picture.image?.size == NSSize(width: 512, height: 512))
        precondition(picture.bounds.height >= 256 && frame.picture.pixels.width == 512 && frame.picture.pixels.height == 512)
        precondition(picture.image?.representations.allSatisfy { $0.pixelsWide == 512 && $0.pixelsHigh == 512 } == true)
    }

    func wheelOverPicture() {
        guard let panel = view.window, let content = panel.contentView, let outline, let parent = outline.window
            else { preconditionFailure("missing popover or parent") }
        let center = picture.convert(NSPoint(x: picture.bounds.midX, y: picture.bounds.midY), to: content.superview)
        guard let hit = content.hitTest(center) else { preconditionFailure("nothing under the pointer") }
        let event = Wheel()
        event.point = picture.convert(NSPoint(x: picture.bounds.midX, y: picture.bounds.midY), to: nil)
        event.destination = panel
        precondition(handlesWheel(event, in: panel, outline: outline))
        let before = stack.position
        NSApp.sendEvent(event)
        expect((before + 1) % stack.count)
        // The same point may arrive in the coordinates of the database window.
        event.point = parent.convertPoint(fromScreen: panel.convertPoint(toScreen: event.point))
        event.destination = parent
        event.finished = false
        precondition(handlesWheel(event, in: parent, outline: outline))
        NSApp.sendEvent(event)
        expect((before + 2) % stack.count)
        event.point = NSPoint(x: 10, y: 15)
        precondition(!handlesWheel(event, in: parent, outline: outline))
        precondition(hit === picture || hit.isDescendant(of: picture))
    }

    static func check() {
        let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 360, height: 30),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let list = MyOutlineView()
        window.contentView = list
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        defer { window.close() }
        let study = DicomStudy()
        let first = DicomSeries(study, "First", count: 3)
        let second = DicomSeries(study, "Second", count: 1, frames: 8)
        let whole = Preview()
        whole.study = study
        whole.prepare(study, only: nil)
        whole.open(over: list)
        whole.drain()
        whole.expect(1)
        precondition(whole.frames[1]?.identity.sopInstanceUID == first.images?[1].uid)
        precondition(!whole.view.subviews.contains { $0 is NSScrollView })
        precondition(!whole.previous.isEnabled && whole.next.isEnabled)
        precondition(whole.view.subviews.compactMap { $0 as? NSButton }.count == 2)
        whole.wheelOverPicture()
        whole.expect(0)
        precondition(DCMPix.reads.withLock { $0.count } == 3, "reread a cached slice")
        whole.next.performClick(nil)
        precondition(whole.previous.isEnabled && !whole.next.isEnabled)
        whole.drain()
        whole.expect(4)
        precondition(whole.frames[4]?.identity.sopInstanceUID == second.images?[0].uid)
        whole.wheelOverPicture()
        whole.expect(6)
        whole.previous.performClick(nil)
        whole.drain()
        whole.expect(1)
        precondition(whole.frames[1]?.identity.seriesInstanceUID == "First")
        first.images![2].isDeleted = true
        whole.scrollWheel(with: Wheel())
        precondition(whole.picture.image == nil && !whole.placeholder.isHidden)
        whole.close()

        let single = Preview()
        single.study = study
        single.prepare(study, only: second)
        single.open(over: list)
        precondition(single.view.subviews.compactMap { $0 as? NSButton }.isEmpty)
        single.drain()
        single.expect(4)
        single.wheelOverPicture()
        single.expect(6)
        single.close()
        let burst = Preview()
        let third = DicomSeries(study, "Long", count: 101)
        burst.study = study
        DCMPix.reads.withLock { $0 = [] }
        burst.prepare(study, only: third)
        for _ in 0..<23 { burst.scrollWheel(with: Wheel()) }
        burst.drain()
        burst.expect(73)
        let reads = DCMPix.reads.withLock { $0 }
        precondition(reads.prefix(2) == [50, 73] && reads.count == 8, "queued obsolete destinations")
        let reverse = Wheel()
        reverse.delta = -1
        burst.scrollWheel(with: reverse)
        burst.expect(72)
        burst.close()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        precondition(burst.frames.isEmpty && burst.picture.image == nil)
        let hidden = Preview()
        hidden.hidden = true
        hidden.study = study
        hidden.prepare(study, only: second)
        hidden.open(over: list)
        hidden.picture.scrollWheel(with: Wheel())
        precondition(hidden.imageRequest == nil && hidden.picture.image == nil && hidden.seriesLabel.stringValue.isEmpty)
        hidden.close()
        print("PASS: study buttons, series isolation, 512px images, cached wheel, bursts, single-file frames and privacy")
    }
}
MainActor.assumeIsolated {
    _ = NSApplication.shared
    Preview.check()
}
'''.replace('LOADING', loading).replace('FIELDS', fields).replace('NAVIGATION', navigation).replace('WHEEL', wheel).replace('MONITOR', monitor)

with tempfile.TemporaryDirectory(prefix='study-preview-') as folder:
    work = Path(folder)
    (work / 'main.swift').write_text(driver)
    target = ['-target', 'arm64-apple-macos15.0']
    flags = isix_modules.module_flags('IsiXDatabase', work / 'modules', extra=target)
    flags += [flag for flag in isix_modules.module_flags('IsiXImaging', work / 'modules', extra=target)
              if flag not in flags]
    identity = Path(__file__).resolve().parents[1] / 'Horos/Sources/PreviewIdentity.swift'
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', *target, *flags, str(identity), str(work / 'main.swift'),
                    '-o', str(work / 'test')], check=True)
    subprocess.run([str(work / 'test')], check=True, timeout=30)
