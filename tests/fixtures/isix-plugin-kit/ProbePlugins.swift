//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

// Plugins that misbehave on purpose, compiled into one probe bundle by
// tests/test-isix-plugin-kit.py; the host harness picks one by class name.

import Foundation
import IsiXPluginKit
import Synchronization
import CoreGraphics

struct ProbeFailure: Error, CustomStringConvertible {
    var description: String { "the probe refused to activate" }
}

/// Registers a command and an observation, then refuses to activate.
public final class ThrowingPlugin: IsiXPlugin {
    private var observation: IsiXObservation?
    public init() {}
    public func activate(with context: IsiXPluginContext) throws {
        try context.register(IsiXCommand(id: "never", title: "Never shown")) { _ in }
        observation = try context.observe { _ in }
        throw ProbeFailure()
    }
}

/// Not a plugin: the entry must adopt IsiXPlugin.
public final class NotAPlugin {
    public init() {}
}

/// Counts events; drops its observation token after the first one, keeps a
/// second token until it is invalidated, and starts a task that waits to be
/// cancelled.
public final class ObserverPlugin: IsiXPlugin, CustomStringConvertible {
    private var dropped: IsiXObservation?
    private var kept: IsiXObservation?
    private var context: IsiXPluginContext?
    private var droppedCount = 0
    private var keptCount = 0
    private var cancelled = false
    private var deactivated = false
    private var offMain = false
    private var errors: [String] = []
    /// The line `description` shows, refreshed on the main actor after each change.
    private let summary = Mutex("")

    public init() {}

    public nonisolated var description: String { summary.withLock { $0 } }

    private func refresh() {
        let line = "dropped \(droppedCount) kept \(keptCount) cancelled \(cancelled) offMain \(offMain) deactivated \(deactivated) errors \(errors.joined(separator: ","))"
        summary.withLock { $0 = line }
    }

    public func activate(with context: IsiXPluginContext) throws {
        self.context = context
        dropped = try context.observe([.sliceChanged]) { [weak self] _ in
            self?.droppedCount += 1
            self?.dropped = nil
            self?.refresh()
        }
        kept = try context.observe([.sliceChanged, .roiChanged]) { [weak self] _ in
            self?.keptCount += 1
            self?.refresh()
        }
        try context.startTask(named: "Wait for cancellation") { progress in
            let ranOffMain = pthread_main_np() == 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
            let sawFlag = progress.isCancelled
            await MainActor.run { [weak self] in
                self?.cancelled = sawFlag
                self?.offMain = ranOffMain
                self?.refresh()
            }
        }
        // Undeclared capabilities are refused, not silently granted.
        do { _ = try context.database() } catch { errors.append("\(error)") }
        try context.register(IsiXCommand(id: "invalidate", title: "Invalidate")) { [weak self] _ in
            self?.kept?.invalidate()
        }
        do {
            try context.register(IsiXCommand(id: "invalidate", title: "Again")) { _ in }
        } catch {
            errors.append("\(error)")
        }
        // The Report menu is a capability of its own.
        do {
            try context.register(IsiXCommand(id: "report", title: "Report", placement: .report)) { _ in }
        } catch {
            errors.append("\(error)")
        }
        refresh()
    }

    public func deactivate() {
        deactivated = true
        refresh()
    }
}

/// Registers commands with and without a suggested keyboard shortcut, and
/// starts a task that reports a fraction, then, once its "plain" command has
/// run, that it is under way without one, and then waits to be cancelled.
public final class ShortcutTaskPlugin: IsiXPlugin, CustomStringConvertible {
    private var notes: [String] = []
    private let summary = Mutex("")
    private let advance = Mutex(false)

    public init() {}

    public nonisolated var description: String { summary.withLock { $0 } }

    private func note(_ text: String) {
        notes.append(text)
        let line = notes.joined(separator: "|")
        summary.withLock { $0 = line }
    }

    public func activate(with context: IsiXPluginContext) throws {
        func register(_ command: IsiXCommand) {
            do {
                try context.register(command) { [weak self] invocation in
                    self?.advance.withLock { $0 = true }
                    self?.note("ran \(invocation.command.id)")
                }
                note("registered \(command.id)")
            } catch {
                note("\(command.id): \(error)")
            }
        }
        // As a plugin built before shortcuts existed writes a command.
        register(IsiXCommand(id: "plain", title: "Plain"))
        register(IsiXCommand(id: "toggle", title: "Toggle", placement: .roiTools,
                             shortcut: IsiXKeyboardShortcut("K", modifiers: [.command, .shift])))
        register(IsiXCommand(id: "default-modifier", title: "Default", shortcut: IsiXKeyboardShortcut("j")))
        register(IsiXCommand(id: "no-shortcut", title: "None", shortcut: nil))
        // A shortcut needs a character that is not a space.
        register(IsiXCommand(id: "space", title: "Space", shortcut: IsiXKeyboardShortcut(" ")))
        try context.startTask(named: "Segment") { progress in
            progress.report(0.25, message: "quarter")
            while !self.advance.withLock({ $0 }), !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
            let step: String
            do {
                try progress.reportIndeterminate(message: "thinking")
                step = "indeterminate"
            } catch {
                step = "indeterminate \(error)"
            }
            await MainActor.run { [weak self] in self?.note(step) }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
            let sawFlag = progress.isCancelled
            await MainActor.run { [weak self] in self?.note("cancelled \(sawFlag)") }
        }
    }

    public func deactivate() {}
}

/// Observes every event, and says which of the database's it was told.
public final class DatabaseEventPlugin: IsiXPlugin, CustomStringConvertible {
    private var observation: IsiXObservation?
    private let summary = Mutex("")

    public init() {}

    public nonisolated var description: String { summary.withLock { $0 } }

    public func activate(with context: IsiXPluginContext) throws {
        observation = try context.observe { [weak self] event in
            let told: String
            switch event {
            case .imagesAdded(let added): told = "images complete \(added.isComplete)"
            case .studyArrived(let arrival): told = "study \(arrival.study.studyInstanceUID)"
            default: told = "other"
            }
            self?.summary.withLock { $0 += ($0.isEmpty ? "" : "|") + told }
        }
    }

    public func deactivate() {}
}

/// Asks the database to open series together in one viewer: too few, one
/// named twice, one the database lacks, then three it has, last first.
public final class FourDPlugin: IsiXPlugin, CustomStringConvertible {
    private let summary = Mutex("")

    public init() {}

    public nonisolated var description: String { summary.withLock { $0 } }

    public func activate(with context: IsiXPluginContext) throws {
        let database = try context.database()
        var lines: [String] = []
        for series in [[], ["1.2.1"], ["1.2.1", "1.2.2", "1.2.1"], ["1.2.1", "1.2.9"], ["1.2.3", "1.2.1", "1.2.2"]] {
            do {
                let viewer = try database.open4DViewer(forSeries: series)
                lines.append(viewer.map { "viewer open \($0.isOpen)" } ?? "no viewer")
            } catch {
                lines.append("\(error)")
            }
        }
        summary.withLock { $0 = lines.joined(separator: "|") }
    }

    public func deactivate() {}
}

/// Asks for a derived series of one image, with windows and geometries the
/// files cannot hold and with one they can.
public final class DerivedSeriesPlugin: IsiXPlugin, CustomStringConvertible {
    private let summary = Mutex("")

    public init() {}

    public nonisolated var description: String { summary.withLock { $0 } }

    public func activate(with context: IsiXPluginContext) throws {
        let database = try context.database()
        var lines: [String] = []
        func write(_ change: (inout IsiXDerivedSeriesRequest) -> Void) throws {
            var request = IsiXDerivedSeriesRequest(studyInstanceUID: "1.2", seriesDescription: "Derived",
                                                   images: [.float32(try IsiXPixelBuffer(width: 1, height: 1, samples: [1]))])
            change(&request)
            do { lines.append("written \(try database.writeDerivedSeries(request).count)") } catch { lines.append("\(error)") }
        }
        func geometry(x: Double = 0, spacing: Double = 1, row: Double = 1) -> IsiXImageGeometry {
            IsiXImageGeometry(columns: 1, rows: 1, columnSpacing: spacing, rowSpacing: 1, imagePosition: IsiXVector3(x: x, y: 0, z: 0),
                              rowDirection: IsiXVector3(x: row, y: 0, z: 0), columnDirection: IsiXVector3(x: 0, y: 1, z: 0),
                              sliceThickness: 1, sliceInterval: 1, sliceLocation: 0)
        }
        for (center, width) in [(Double.nan, 1), (1, .nan), (1, .infinity), (1e30, 1), (-1e30, 1), (40.5, 400)] {
            try write { $0.windowLevel = IsiXWindowLevel(center: center, width: width) }
        }
        for one in [geometry(x: .nan), geometry(spacing: .infinity), geometry(row: 1e300), geometry()] { try write { $0.geometries = [one] } }
        // The modality of the source: with the source, without it, and in colour.
        try write { $0.keepsSourceModality = true; $0.sourceSOPInstanceUID = "1.2.1" }
        try write { $0.keepsSourceModality = true }
        let colour = IsiXPixelData.rgba8(try IsiXPixelBuffer(width: 1, height: 1, channels: 4, samples: [1, 2, 3, 255]))
        try write { $0.keepsSourceModality = true; $0.sourceSOPInstanceUID = "1.2.1"; $0.images = [colour] }
        summary.withLock { $0 = lines.joined(separator: "|") }
    }

    public func deactivate() {}
}

/// Colours ROIs of the frontmost viewer: one left to the application's
/// colour, one created with a colour and an opacity, the same ROI recoloured
/// and then renamed, and colours and opacities out of 0...1.
public final class ROIColorPlugin: IsiXPlugin, CustomStringConvertible {
    private let summary = Mutex("")

    public init() {}

    public nonisolated var description: String { summary.withLock { $0 } }

    private static func style(_ roi: IsiXROI) -> String {
        let color = roi.color.map { "\($0.red),\($0.green),\($0.blue)" } ?? "nil"
        return "\(roi.name) \(color) \(roi.opacity.map { "\($0)" } ?? "nil")"
    }

    public func activate(with context: IsiXPluginContext) throws {
        guard let viewer = try context.frontmostViewer() else { return }
        let corners = [IsiXPixelPoint(x: 1, y: 1), IsiXPixelPoint(x: 3, y: 3)]
        var lines: [String] = []
        func attempt(_ body: () throws -> IsiXROI) {
            do { lines.append(Self.style(try body())) } catch { lines.append("\(error)") }
        }
        attempt { try viewer.addROI(IsiXROIDraft(kind: .rectangle, points: corners, name: "default")) }
        var colored: IsiXROI?
        attempt {
            let roi = try viewer.addROI(IsiXROIDraft(kind: .rectangle, points: corners, name: "orange",
                                                     color: IsiXROIColor(red: 1, green: 0.5, blue: 0), opacity: 0.25))
            colored = roi
            return roi
        }
        if let id = colored?.id {
            attempt { try viewer.updateROI(id, IsiXROIUpdate(color: IsiXROIColor(red: 0, green: 0, blue: 1), opacity: 0.75)) }
            attempt { try viewer.updateROI(id, IsiXROIUpdate(name: "renamed")) }
            attempt { try viewer.updateROI(id, IsiXROIUpdate(opacity: 1.5)) }
        }
        attempt { try viewer.addROI(IsiXROIDraft(kind: .rectangle, points: corners, color: IsiXROIColor(red: 1.5, green: 0, blue: 0))) }
        attempt { try viewer.addROI(IsiXROIDraft(kind: .rectangle, points: corners, opacity: .nan)) }
        lines.append("listed " + ((try? viewer.rois().map(Self.style).joined(separator: ";")) ?? "none"))
        summary.withLock { $0 = lines.joined(separator: "|") }
    }

    public func deactivate() {}
}

/// ROIs many at a time. Each command leaves one line, the plugin's
/// description, and logs it: what it did, and for the two that make ROIs how
/// long that took, so that making them together and one by one can be
/// compared. `IsiXROIBatchProbeCount` in the user defaults is how many ROIs
/// a command makes, 5000 without it.
public final class ROIBatchPlugin: IsiXPlugin, CustomStringConvertible {
    private let summary = Mutex("")
    private var group: IsiXROIGroup?

    public init() {}

    public nonisolated var description: String { summary.withLock { $0 } }

    static let batchPrefix = "probe-batch-", singlePrefix = "probe-single-"

    private var count: Int {
        let asked = UserDefaults.standard.integer(forKey: "IsiXROIBatchProbeCount")
        return asked > 0 ? asked : 5000
    }

    /// Small ovals in rows, over every image of the series in turn.
    private func drafts(_ count: Int, prefix: String, group: IsiXROIGroup?, in viewer: IsiXViewer) throws -> [IsiXROIDraft] {
        let series = try viewer.series()
        let image = try viewer.geometry()
        let slices = max(series.sliceCount, 1), perRow = 25
        return (0..<count).map { index in
            let place = index / slices
            let x = Double(image.columns) * (0.1 + 0.8 * Double(place % perRow) / Double(perRow))
            let y = Double(image.rows) * (0.1 + 0.8 * Double((place / perRow) % perRow) / Double(perRow))
            let size = Double(max(image.columns, 25)) / 100
            let corners = [IsiXPixelPoint(x: x, y: y), IsiXPixelPoint(x: x + size, y: y + size)]
            guard let group else { return IsiXROIDraft(kind: .oval, points: corners, name: prefix + "\(index)", slice: index % slices) }
            return IsiXROIDraft(kind: .oval, points: corners, name: prefix + "\(index)", slice: index % slices, group: group)
        }
    }

    /// The group of the ROIs made together: the one this session made, or
    /// the one the ROIs kept from an earlier session belong to.
    private func batchGroup(in viewer: IsiXViewer) throws -> IsiXROIGroup {
        if let group { return group }
        if let kept = try viewer.rois(matching: IsiXROIQuery(namePrefix: Self.batchPrefix)).first?.group {
            group = kept
            return kept
        }
        let made = IsiXROIGroup()
        group = made
        return made
    }

    private static func milliseconds(_ duration: Duration) -> String {
        String(format: "%.1f", Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15)
    }

    private func batch(_ viewer: IsiXViewer) throws -> String {
        let drafts = try drafts(count, prefix: Self.batchPrefix, group: try batchGroup(in: viewer), in: viewer)
        var made: [IsiXROI] = []
        let elapsed = try ContinuousClock().measure { made = try viewer.addROIs(drafts) }
        let grouped = made.filter { $0.group == group }.count
        return "batch made \(made.count) grouped \(grouped) on \(Set(made.map(\.slice)).count) images ms \(Self.milliseconds(elapsed))"
    }

    private func single(_ viewer: IsiXViewer) throws -> String {
        let drafts = try drafts(count, prefix: Self.singlePrefix, group: nil, in: viewer)
        var made = 0
        let elapsed = try ContinuousClock().measure {
            for draft in drafts {
                _ = try viewer.addROI(draft)
                made += 1
            }
        }
        return "single made \(made) ms \(Self.milliseconds(elapsed))"
    }

    /// What the calls promise, on a few ROIs of the current image.
    private func contract(_ viewer: IsiXViewer) throws -> String {
        var lines: [String] = []
        func attempt(_ body: () throws -> String) {
            do { lines.append(try body()) } catch { lines.append("\(error)") }
        }
        let group = IsiXROIGroup()
        let at = [IsiXPixelPoint(x: 1, y: 1), IsiXPixelPoint(x: 3, y: 1), IsiXPixelPoint(x: 3, y: 4)]
        var noted: IsiXROI?
        attempt {
            let text = try viewer.addROI(IsiXROIDraft(kind: .text, points: [at[0]], name: "contract-text"))
            let angle = try viewer.addROI(IsiXROIDraft(kind: .angle, points: at, name: "contract-angle"))
            return "\(text.kind) \(text.points.count) \(angle.kind) \(angle.points.count)"
        }
        attempt {
            let roi = try viewer.addROI(IsiXROIDraft(kind: .line, points: Array(at.prefix(2)), name: "contract-noted", comment: "liver",
                                                     group: group, isLocked: true, isHidden: true))
            noted = roi
            return "\(roi.comment) \(roi.group == group) \(roi.isLocked) \(roi.isHidden)"
        }
        attempt {
            guard let id = noted?.id else { return "no ROI" }
            let roi = try viewer.updateROI(id, IsiXROIUpdate(comment: "spleen", group: IsiXROIGroup.none, isLocked: false, isHidden: false))
            return "\(roi.comment) \(roi.group == nil) \(roi.isLocked) \(roi.isHidden)"
        }
        // The identifier names the ROI, by its text too.
        attempt {
            guard let id = noted?.id, let again = IsiXROIID(uuidString: id.description) else { return "no ROI" }
            return "\(try viewer.roi(withID: again).name) \(IsiXROIID(uuidString: "no") == nil)"
        }
        // One draft refused: none of the ROIs is made.
        attempt {
            let before = try viewer.rois(matching: .all).count
            do {
                _ = try viewer.addROIs([IsiXROIDraft(kind: .point, points: [at[0]], name: "contract-point", group: group),
                                        IsiXROIDraft(kind: .angle, points: Array(at.prefix(2)), name: "contract-bad", group: group)])
                return "made"
            } catch {
                return "\(error) \(try viewer.rois(matching: .all).count - before)"
            }
        }
        attempt {
            let made = try viewer.addROIs([
                IsiXROIDraft(kind: .point, points: [at[0]], name: "contract-point", slice: 0, group: group),
                IsiXROIDraft(kind: .text, points: [at[1]], name: "contract-label", slice: 1, group: group, isLocked: true),
                IsiXROIDraft(kind: .rectangle, points: Array(at.suffix(2)), name: "contract-box", slice: 3),
            ])
            return made.map { "\($0.name)@\($0.slice)" }.joined(separator: ",") + " \(try viewer.addROIs([]).count)"
        }
        func names(_ query: IsiXROIQuery) throws -> String { try viewer.rois(matching: query).map(\.name).joined(separator: ",") }
        attempt { try names(IsiXROIQuery(group: group)) }
        attempt { try names(IsiXROIQuery(group: IsiXROIGroup.none, kinds: [.rectangle, .angle])) }
        attempt { try names(IsiXROIQuery(namePrefix: "contract-", slices: 1...3, isLocked: false)) }
        attempt { try names(IsiXROIQuery(ids: Set([noted?.id].compactMap { $0 }), phase: 0)) + ";" + names(IsiXROIQuery(phase: 1)) }
        attempt { "\(try viewer.updateROIs(matching: IsiXROIQuery(group: group), IsiXROIUpdate(isHidden: true))) " + (try names(IsiXROIQuery(isHidden: true))) }
        attempt { "\(try viewer.updateROIs(matching: .all, IsiXROIUpdate(points: [at[0]])))" }
        attempt { "\(try viewer.removeROIs(matching: IsiXROIQuery(group: group, isLocked: true))) \(try viewer.removeROIs(matching: IsiXROIQuery(name: "nobody")))" }
        attempt { "\(try viewer.removeROIs(matching: IsiXROIQuery(namePrefix: "contract-"))) left \(try viewer.rois(matching: .all).count)" }
        attempt {
            guard let id = noted?.id else { return "no ROI" }
            return try viewer.roi(withID: id).name
        }
        return "contract " + lines.joined(separator: "|")
    }

    public func activate(with context: IsiXPluginContext) throws {
        func register(_ id: String, _ title: String, _ body: @escaping @MainActor (ROIBatchPlugin, IsiXViewer) throws -> String) throws {
            try context.register(IsiXCommand(id: id, title: title, requirement: .viewer)) { [weak self] invocation in
                guard let self, let viewer = invocation.viewer else { return }
                let line: String
                do { line = try body(self, viewer) } catch { line = "\(id): \(error)" }
                self.summary.withLock { $0 = line }
                NSLog("ROIBatchPlugin %@", line)
            }
        }
        try register("batch", "ROI probe: make ROIs together") { try $0.batch($1) }
        try register("single", "ROI probe: make ROIs one by one") { try $0.single($1) }
        try register("hide", "ROI probe: hide the group") {
            "hid \(try $1.updateROIs(matching: IsiXROIQuery(group: try $0.batchGroup(in: $1)), IsiXROIUpdate(isHidden: true)))"
        }
        try register("show", "ROI probe: show the group") {
            "showed \(try $1.updateROIs(matching: IsiXROIQuery(group: try $0.batchGroup(in: $1)), IsiXROIUpdate(isHidden: false)))"
        }
        try register("lock", "ROI probe: lock the group") {
            "locked \(try $1.updateROIs(matching: IsiXROIQuery(group: try $0.batchGroup(in: $1)), IsiXROIUpdate(isLocked: true)))"
        }
        try register("remove", "ROI probe: remove the locked ROIs of the group") {
            "removed \(try $1.removeROIs(matching: IsiXROIQuery(group: try $0.batchGroup(in: $1), isLocked: true)))"
        }
        try register("remove-single", "ROI probe: remove the ROIs made one by one") {
            "removed \(try $1.removeROIs(matching: IsiXROIQuery(namePrefix: Self.singlePrefix)))"
        }
        try register("ids", "ROI probe: identifiers of this image's ROIs") { _, viewer in
            let rois = try viewer.rois()
            // Each identifier finds its ROI again.
            let found = try rois.filter { try viewer.roi(withID: $0.id).name == $0.name }.count
            return "ids \(rois.count) found \(found) ms 0 " + rois.map { "\($0.name)=\($0.id)" }.joined(separator: " ")
        }
        try register("contract", "ROI probe: contract check") { try $0.contract($1) }
    }

    public func deactivate() {}
}

/// Lays a synthetic mask of a hundred labels over the viewer's series, hides
/// label 7, shows it again and removes the layers; one more command checks
/// what the mask calls promise. Each slice shows the hundred labels as a
/// ten-by-ten grid of blocks, shifted by one label per slice, so that the
/// mask changes as the viewer scrolls. Four more save the last layer laid as
/// a DICOM segmentation series (label map, BINARY), list the segmentation
/// series of the viewer's series and load the first one as layers, telling
/// whether its voxels are the grid's.
public final class MaskLayerPlugin: IsiXPlugin, CustomStringConvertible {
    private let summary = Mutex("")
    private var laid: [IsiXMaskLayerID] = []

    public init() {}

    public nonisolated var description: String { summary.withLock { $0 } }

    static let hidden = 7

    /// Saturated colours with hues spread so that neighbouring labels differ.
    static func labels(_ count: Int) -> [IsiXMaskLabel] {
        (1...count).map { value in
            let hue = Double((value * 37) % count) / Double(count) * 6
            func channel(_ offset: Double) -> Double {
                let k = (offset + hue).truncatingRemainder(dividingBy: 6)
                return 1 - max(0, min(k, 4 - k, 1))
            }
            return IsiXMaskLabel(value: value, name: "Label \(value)",
                                 color: IsiXROIColor(red: channel(5), green: channel(3), blue: channel(1)),
                                 group: value <= count / 2 ? "first half" : "second half")
        }
    }

    /// The grid of blocks: label 1 + (block + slice) % 100, and 0 on a line
    /// between blocks when they are 4 pixels wide or more.
    static func gridVolume(columns: Int, rows: Int, slices: Int) throws -> IsiXLabelVolume {
        var data = Data(count: columns * rows * slices)
        let blockWidth = columns / 10, blockHeight = rows / 10
        data.withUnsafeMutableBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for slice in 0..<slices {
                for row in 0..<rows {
                    let rowBorder = blockHeight >= 4 && row % blockHeight == 0
                    for column in 0..<columns {
                        let border = rowBorder || (blockWidth >= 4 && column % blockWidth == 0)
                        let block = (row * 10 / rows) * 10 + column * 10 / columns
                        bytes[(slice * rows + row) * columns + column] = border ? 0 : UInt8(1 + (block + slice) % 100)
                    }
                }
            }
        }
        return try IsiXLabelVolume(columns: columns, rows: rows, slices: slices, storage: .uint8(data))
    }

    private func lay(_ viewer: IsiXViewer) throws -> String {
        let series = try viewer.series()
        let image = try viewer.geometry()
        let volume = try Self.gridVolume(columns: image.columns, rows: image.rows, slices: series.sliceCount)
        let layer = try viewer.addMaskLayer(IsiXMaskLayerDraft(name: "Probe grid", labels: Self.labels(100), volume: volume, opacity: 0.6))
        laid.append(layer.id)
        var hidden = Self.labels(100)[Self.hidden - 1]
        hidden.isVisible = false
        let after = try viewer.updateMaskLayer(layer.id, IsiXMaskLayerUpdate(labels: [hidden]))
        let visible = after.labels.filter(\.isVisible).count
        return "laid \(after.name) \(after.columns)x\(after.rows)x\(after.slices) bytes \(after.bytesPerLabel) labels \(after.labels.count) "
            + "visible \(visible) hidden \(after.labels.filter { !$0.isVisible }.map(\.value)) layers \(try viewer.maskLayers().count)"
    }

    private func show(_ viewer: IsiXViewer) throws -> String {
        guard let id = laid.last else { return "show: no layer" }
        var label = Self.labels(100)[Self.hidden - 1]
        label.isVisible = true
        let after = try viewer.updateMaskLayer(id, IsiXMaskLayerUpdate(labels: [label]))
        return "showed visible \(after.labels.filter(\.isVisible).count)"
    }

    private func remove(_ viewer: IsiXViewer) throws -> String {
        let layers = try viewer.maskLayers()
        for layer in layers { try viewer.removeMaskLayer(layer.id) }
        laid.removeAll()
        return "removed \(layers.count) left \(try viewer.maskLayers().count)"
    }

    /// What the calls promise, on small volumes of the viewer's grid.
    private func contract(_ viewer: IsiXViewer) throws -> String {
        var lines: [String] = []
        func attempt(_ body: () throws -> String) {
            do { lines.append(try body()) } catch { lines.append("\(error)") }
        }
        let series = try viewer.series()
        let image = try viewer.geometry()
        let (columns, rows, slices) = (image.columns, image.rows, series.sliceCount)
        let plane = columns * rows
        let three = Self.labels(3)
        func volume(_ value: UInt8, slices count: Int = slices) throws -> IsiXLabelVolume {
            try IsiXLabelVolume(columns: columns, rows: rows, slices: count, storage: .uint8(Data(repeating: value, count: plane * count)))
        }
        // The volume checks its own size.
        attempt { "\(try IsiXLabelVolume(columns: columns, rows: rows, slices: slices, storage: .uint8(Data(count: 3))).slices)" }
        attempt { try viewer.addMaskLayer(IsiXMaskLayerDraft(name: "short", labels: three, volume: try volume(1, slices: slices - 1))).name }
        attempt { try viewer.addMaskLayer(IsiXMaskLayerDraft(name: "zero", labels: [IsiXMaskLabel(value: 0, name: "0", color: three[0].color)],
                                                            volume: try volume(1))).name }
        attempt { try viewer.addMaskLayer(IsiXMaskLayerDraft(name: "wide", labels: [IsiXMaskLabel(value: 256, name: "256", color: three[0].color)],
                                                            volume: try volume(1))).name }
        attempt { try viewer.addMaskLayer(IsiXMaskLayerDraft(name: "twice", labels: three + [three[1]], volume: try volume(1))).name }
        attempt { try viewer.addMaskLayer(IsiXMaskLayerDraft(name: "opaque", labels: three, volume: try volume(1), opacity: 2)).name }
        attempt { try viewer.addMaskLayer(IsiXMaskLayerDraft(name: "phase", labels: three, volume: try volume(1), phase: 1)).name }
        var first: IsiXMaskLayer?
        attempt {
            let wide = Data(repeating: 0, count: plane * slices * 2)
            let layer = try viewer.addMaskLayer(IsiXMaskLayerDraft(
                name: "contract", labels: Array(three.reversed()),
                volume: try IsiXLabelVolume(columns: columns, rows: rows, slices: slices, storage: .uint16(wide))))
            first = layer
            return "\(layer.name) \(layer.labels.map(\.value)) \(layer.bytesPerLabel) \(layer.phase) \(layer.opacity) \(layer.isVisible)"
        }
        guard let first else { return "contract " + lines.joined(separator: "|") }
        // An update gives one label: the others stay.
        attempt {
            var label = three[1]
            label.isVisible = false
            label.opacity = 0.25
            let layer = try viewer.updateMaskLayer(first.id, IsiXMaskLayerUpdate(name: "renamed", opacity: 0.75, labels: [label]))
            return "\(layer.name) \(layer.opacity) " + layer.labels.map { "\($0.value):\($0.isVisible):\($0.opacity ?? 1)" }.joined(separator: ",")
        }
        attempt {
            let layer = try viewer.updateMaskLayer(first.id, IsiXMaskLayerUpdate(isVisible: false, labels: [IsiXMaskLabel(value: 300, name: "300",
                                                                                                                         color: three[2].color)]))
            return "\(layer.isVisible) \(layer.labels.map(\.value))"
        }
        attempt { "\(try viewer.updateMaskLayer(first.id, IsiXMaskLayerUpdate(opacity: -1)).opacity)" }
        // Voxels of some slices; of another kind or size they are refused.
        attempt {
            var labels = Data(count: plane * 2)
            labels.withUnsafeMutableBytes { $0.bindMemory(to: UInt16.self).update(repeating: 300) }
            try viewer.replaceMaskVoxels(first.id, slices: 1..<2, with: .uint16(labels))
            return "replaced"
        }
        attempt { try viewer.replaceMaskVoxels(first.id, slices: 0..<1, with: .uint8(Data(count: plane))); return "replaced" }
        attempt { try viewer.replaceMaskVoxels(first.id, slices: 0..<2, with: .uint16(Data(count: plane * 2))); return "replaced" }
        attempt { try viewer.replaceMaskVoxels(first.id, slices: 1..<1, with: .uint16(Data())); return "replaced" }
        // Four layers at most.
        attempt {
            var made: [String] = []
            for index in 2...5 {
                do { made.append(try viewer.addMaskLayer(IsiXMaskLayerDraft(name: "layer \(index)", labels: three, volume: try volume(UInt8(index % 4)))).name) }
                catch { made.append("\(error)") }
            }
            return made.joined(separator: ";") + " \(try viewer.maskLayers().map(\.name))"
        }
        // A layer removed is not found again.
        attempt {
            try viewer.removeMaskLayer(first.id)
            return "\(try viewer.maskLayers().count)"
        }
        attempt { try viewer.removeMaskLayer(first.id); return "removed twice" }
        attempt { try viewer.updateMaskLayer(first.id, IsiXMaskLayerUpdate(name: "gone")).name }
        attempt { try viewer.replaceMaskVoxels(first.id, slices: 0..<1, with: .uint16(Data(count: plane * 2))); return "replaced" }
        attempt { try remove(viewer) }
        return "contract " + lines.joined(separator: "|")
    }

    // MARK: segmentation series

    /// Saves the last layer laid; the series UID goes to the log only.
    private func save(_ viewer: IsiXViewer, _ encoding: IsiXSegmentationOptions.Encoding,
                      _ progress: IsiXTaskProgress) async throws -> String {
        guard let id = laid.last else { return "save: no layer" }
        let options = encoding == .binary
            ? IsiXSegmentationOptions(encoding: .binary, seriesDescription: "Probe grid (binary)", algorithmName: "Mask probe",
                                      algorithmVersion: "1")
            : IsiXSegmentationOptions(seriesDescription: "Probe grid (label map)")
        let uid = try await viewer.saveMaskLayer(id, as: options, progress: progress)
        NSLog("MaskLayerPlugin saved %@ as series %@", "\(encoding)", uid)
        let marked = try viewer.maskLayers().first { $0.id == id }?.savedSeriesInstanceUID == uid
        return "saved \(encoding) marked \(marked) progress \(progress.fractionCompleted)"
    }

    private func list(_ viewer: IsiXViewer, _ database: IsiXDatabase) async throws -> String {
        guard let series = try viewer.series().seriesInstanceUID else { return "list: no series" }
        let found = try await database.segmentations(forSeries: series)
        var refused: [String] = []
        do { _ = try await database.segmentations(forSeries: "not a UID") } catch { refused.append("\(error)") }
        do { _ = try await database.readSegmentation(seriesInstanceUID: series, ontoSeries: series, phase: -1) } catch {
            refused.append("\(error)")
        }
        return "listed \(found.count): " + found.map { "\($0.kind) \($0.segmentCount) \($0.seriesDescription)" }.joined(separator: ", ")
            + " refused " + refused.joined(separator: ",")
    }

    /// Lays the first segmentation series of the viewer's series as layers;
    /// equal says whether the first layer holds the grid this probe lays.
    private func load(_ viewer: IsiXViewer, _ database: IsiXDatabase, _ progress: IsiXTaskProgress) async throws -> String {
        let series = try viewer.series()
        guard let uid = series.seriesInstanceUID else { return "load: no series" }
        guard let first = try await database.segmentations(forSeries: uid).first else { return "load: no segmentation" }
        let drafts = try await database.readSegmentation(seriesInstanceUID: first.seriesInstanceUID, ontoSeries: uid,
                                                         phase: try viewer.currentPosition().phase, progress: progress)
        let image = try viewer.geometry()
        let grid = try Self.gridVolume(columns: image.columns, rows: image.rows, slices: series.sliceCount)
        let equal = drafts.first.map { $0.volume.storage.bytesPerLabel == 1 && $0.volume.storage.data == grid.storage.data } ?? false
        for draft in drafts { laid.append(try viewer.addMaskLayer(draft).id) }
        return "loaded \(first.kind) drafts \(drafts.count) labels \(drafts.map(\.labels.count)) equal \(equal) "
            + "layers \(try viewer.maskLayers().count)"
    }

    private func perform(_ id: String, _ viewer: IsiXViewer, _ progress: IsiXTaskProgress,
                         _ body: @MainActor @Sendable (MaskLayerPlugin, IsiXViewer, IsiXTaskProgress) async throws -> String) async {
        let line: String
        do { line = try await body(self, viewer, progress) } catch { line = "\(id): \(error)" }
        summary.withLock { $0 = line }
        NSLog("MaskLayerPlugin %@", line)
    }

    public func activate(with context: IsiXPluginContext) throws {
        func registerTask(_ id: String, _ title: String,
                          _ body: @escaping @MainActor @Sendable (MaskLayerPlugin, IsiXViewer, IsiXTaskProgress) async throws -> String) throws {
            try context.register(IsiXCommand(id: id, title: title, requirement: .viewer)) { [weak self] invocation in
                guard let self, let viewer = invocation.viewer else { return }
                self.summary.withLock { $0 = "\(id) started" }
                do {
                    try context.startTask(named: title) { [weak self] progress in
                        await self?.perform(id, viewer, progress, body)
                    }
                } catch {
                    self.summary.withLock { $0 = "\(id): \(error)" }
                }
            }
        }
        func register(_ id: String, _ title: String, _ body: @escaping @MainActor (MaskLayerPlugin, IsiXViewer) throws -> String) throws {
            try context.register(IsiXCommand(id: id, title: title, requirement: .viewer)) { [weak self] invocation in
                guard let self, let viewer = invocation.viewer else { return }
                let line: String
                do { line = try body(self, viewer) } catch { line = "\(id): \(error)" }
                self.summary.withLock { $0 = line }
                NSLog("MaskLayerPlugin %@", line)
            }
        }
        try register("mask", "Mask probe: lay 100 labels with label 7 hidden") { try $0.lay($1) }
        try register("show", "Mask probe: show label 7") { try $0.show($1) }
        try register("remove", "Mask probe: remove the layers") { try $0.remove($1) }
        try register("contract", "Mask probe: contract check") { try $0.contract($1) }
        try registerTask("seg-labelmap", "Mask probe: save the layer as SEG (label map)") { try await $0.save($1, .labelMap, $2) }
        try registerTask("seg-binary", "Mask probe: save as SEG (binary)") { try await $0.save($1, .binary, $2) }
        try registerTask("seg-list", "Mask probe: list segmentations of this series") { plugin, viewer, _ in
            try await plugin.list(viewer, try context.database())
        }
        try registerTask("seg-load", "Mask probe: load the first segmentation of this series") { plugin, viewer, progress in
            try await plugin.load(viewer, try context.database(), progress)
        }
    }
}

/// Takes clicks in the left half of the image and the key x, draws over the
/// viewer of a command, and gives its input handler and overlay up when asked.
public final class InteractionPlugin: IsiXPlugin, CustomStringConvertible {
    private var input: IsiXObservation?
    private var overlay: IsiXObservation?
    private var seen: [String] = []
    private var drawn: [String] = []
    private var errors: [String] = []
    private let summary = Mutex("")

    public init() {}

    public nonisolated var description: String { summary.withLock { $0 } }

    private func refresh() {
        let line = "seen \(seen.joined(separator: ",")) drawn \(drawn.joined(separator: ",")) errors \(errors.joined(separator: ","))"
        summary.withLock { $0 = line }
    }

    public func activate(with context: IsiXPluginContext) throws {
        input = try context.interceptInput([.mouseDown, .keyDown]) { [weak self] event in
            guard let self else { return false }
            self.seen.append("\(event.kind) \(Int(event.location.x)),\(Int(event.location.y)) slice \(event.position.slice)\(event.characters ?? "")")
            self.refresh()
            return event.kind == .keyDown ? event.characters == "x" : event.location.x < 4
        }
        try context.register(IsiXCommand(id: "overlay", title: "Overlay", requirement: .viewer)) { [weak self] invocation in
            guard let self, let viewer = invocation.viewer else { return }
            self.overlay = try viewer.addOverlay { [weak self] overlay in
                // Pixel (1, 2): its centre is at (1, 2), its edges half a pixel away.
                overlay.cgContext.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
                overlay.cgContext.fill(CGRect(x: 0.5, y: 1.5, width: 1, height: 1))
                self?.drawn.append("slice \(overlay.position.slice) point \(overlay.pointSize)")
                self?.refresh()
            }
            do { try viewer.setCurrentPhase(0) } catch { self.errors.append("phase \(error)") }
            self.refresh()
        }
        try context.register(IsiXCommand(id: "drop", title: "Drop")) { [weak self] _ in
            self?.input?.invalidate()
            self?.overlay = nil
        }
        refresh()
    }

    public func deactivate() {}
}

/// Opens a series, then two series together, and uses each viewer it is
/// handed at once, as it would one the context gave it: draws over it and
/// takes the clicks on it. Gives the overlays up when asked.
public final class OpenedViewerPlugin: IsiXPlugin, CustomStringConvertible {
    private var overlays: [IsiXObservation] = []
    private var input: IsiXObservation?
    private var names: [IsiXViewerID: String] = [:]
    private var opened: [String] = []
    private var drawn: [String] = []
    private var seen: [String] = []
    private let summary = Mutex("")

    public init() {}

    public nonisolated var description: String { summary.withLock { $0 } }

    private func refresh() {
        let line = "\(opened.joined(separator: "|")) drawn \(drawn.joined(separator: ",")) seen \(seen.joined(separator: ","))"
        summary.withLock { $0 = line }
    }

    public func activate(with context: IsiXPluginContext) throws {
        let database = try context.database()
        func drawOver(_ name: String, _ open: () throws -> IsiXViewer?) {
            do {
                guard let viewer = try open() else {
                    opened.append("\(name): no viewer")
                    return
                }
                names[viewer.id] = name
                overlays.append(try viewer.addOverlay { [weak self] _ in
                    self?.drawn.append(name)
                    self?.refresh()
                })
                opened.append("\(name): overlay")
            } catch {
                opened.append("\(name): \(error)")
            }
        }
        drawOver("one series") { try database.openViewer(forSeries: "1.2.1") }
        drawOver("two series") { try database.open4DViewer(forSeries: ["1.2.1", "1.2.2"]) }
        do {
            input = try context.interceptInput([.mouseDown]) { [weak self] event in
                guard let self, let name = self.names[event.viewerID] else { return false }
                self.seen.append(name)
                self.refresh()
                return true
            }
            opened.append("input")
        } catch {
            opened.append("input: \(error)")
        }
        try context.register(IsiXCommand(id: "drop", title: "Drop")) { [weak self] _ in
            self?.overlays = []
        }
        refresh()
    }

    public func deactivate() {}
}

/// Reads a viewer's phase as one volume and measures regions over it, and
/// checks each answer against what the calls that read one image at a time
/// give the same plugin: the volume against the images read one by one; the
/// statistics of rectangles on three images over the volume against their 2D
/// statistics, combined; the statistics of two mask labels against the
/// voxels of the volume under them. A last command reads the segmentation
/// series of the viewer's series and tells, for each, whether segments were
/// left out for want of layers. Each command runs as a task.
public final class VolumeProbePlugin: IsiXPlugin, CustomStringConvertible {
    private let summary = Mutex("")

    public init() {}

    public nonisolated var description: String { summary.withLock { $0 } }

    /// Whether two runs of values hold the same bits, NaN included.
    static func same(_ a: ArraySlice<Float>, _ b: [Float]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0.bitPattern == $1.bitPattern }
    }

    static func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= 1e-5 * max(abs(a), abs(b), 1) }

    /// The distance between consecutive slices, from the first and the last.
    static func sliceSpacing(_ viewer: IsiXViewer, phase: Int) throws -> Double {
        let count = try viewer.series().sliceCount
        let first = try viewer.geometry(slice: 0, phase: phase)
        guard count > 1 else { return max(abs(first.sliceThickness), abs(first.sliceInterval)) }
        let last = try viewer.geometry(slice: count - 1, phase: phase)
        return abs(first.distanceFromPlane(last.imagePosition)) / Double(count - 1)
    }

    private func slices(_ viewer: IsiXViewer, _ progress: IsiXTaskProgress) async throws -> String {
        let clock = ContinuousClock()
        let started = clock.now
        let volume = try await viewer.volume(progress: progress)
        let read = clock.now - started
        let fraction = progress.fractionCompleted
        let oneByOne = clock.now
        var equal = try volume.slices == viewer.series().sliceCount
        for slice in 0..<volume.slices {
            let image = try viewer.image(slice: slice, phase: volume.phase)
            equal = equal && Self.same(volume.values(ofSlice: slice), image.scalarPixels?.samples ?? [])
                && volume.geometries[slice] == image.geometry && volume.attributes[slice] == image.attributes
        }
        NSLog("VolumeProbePlugin read the volume in %@ and the images one by one in %@", "\(read)", "\(clock.now - oneByOne)")
        let spacing = try Self.sliceSpacing(viewer, phase: volume.phase)
        return "volume \(volume.columns)x\(volume.rows)x\(volume.slices) phase \(volume.phase) equal \(equal) "
            + "spacing \(volume.columnSpacing) \(volume.rowSpacing) \((volume.sliceSpacing * 1000).rounded() / 1000) "
            + "agrees \(Self.close(spacing, volume.sliceSpacing)) "
            + "progress \(fraction)"
    }

    private func rois(_ viewer: IsiXViewer, _ progress: IsiXTaskProgress) async throws -> String {
        let series = try viewer.series(), phase = try viewer.currentPosition().phase
        let image = try viewer.geometry(slice: 0, phase: phase)
        let (w, h) = (Double(image.columns), Double(image.rows))
        func box(_ slice: Int, _ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> IsiXROIDraft {
            IsiXROIDraft(kind: .rectangle, points: [IsiXPixelPoint(x: (w * x0).rounded(.down), y: (h * y0).rounded(.down)),
                                                    IsiXPixelPoint(x: (w * x1).rounded(.down), y: (h * y1).rounded(.down))],
                         name: "volume probe", slice: slice, phase: phase)
        }
        // Two apart on the second image, none on the third.
        let drafts = [box(0, 1 / 8, 1 / 6, 3 / 8, 1 / 2), box(1, 0, 0, 1 / 4, 1 / 6), box(1, 1 / 2, 1 / 2, 7 / 8, 5 / 6),
                      box(series.sliceCount - 1, 1 / 4, 1 / 3, 3 / 4, 2 / 3)]
        var made: [IsiXROIID] = []
        defer { for id in made { try? viewer.removeROI(id) } }
        for draft in drafts { made.append(try viewer.addROI(draft).id) }

        // The 2D statistics combined: counts from sum and mean, deviations by
        // the sum of squares within and between the ROIs.
        var count = 0.0, sum = 0.0, minimum = Double.infinity, maximum = -Double.infinity
        var parts: [(n: Double, mean: Double, deviation: Double)] = []
        for id in made {
            let s = try viewer.statistics(of: id)
            let n = (s.sum / s.mean).rounded()
            parts.append((n, s.mean, s.standardDeviation))
            count += n
            sum += s.sum
            minimum = min(minimum, s.minimum)
            maximum = max(maximum, s.maximum)
        }
        let mean = sum / count
        let squares = parts.reduce(0.0) { $0 + ($1.n - 1) * $1.deviation * $1.deviation + $1.n * ($1.mean - mean) * ($1.mean - mean) }
        let measured = try await viewer.volumeStatistics(of: made, progress: progress)
        let voxel = abs(image.columnSpacing * image.rowSpacing) * (try Self.sliceSpacing(viewer, phase: phase))
        let equal = Double(measured.voxelCount) == count && Self.close(measured.sum, sum) && Self.close(measured.mean, mean)
            && Self.close(measured.standardDeviation, (squares / (count - 1)).squareRoot())
            && Self.close(measured.minimum, minimum) && Self.close(measured.maximum, maximum)
            && Self.close(measured.volume, count * voxel) && measured.volumeInMilliliters == measured.volume / 1000
        // The first ROI again, on its image: its pixels count once.
        made.append(try viewer.addROI(drafts[0]).id)
        let twice = try await viewer.volumeStatistics(of: made, progress: progress)
        return "rois \(made.count - 1) voxels \(measured.voxelCount) volume \(measured.volume) mm3 equal \(equal) "
            + "union \(twice == measured)"
    }

    private func labels(_ viewer: IsiXViewer, _ progress: IsiXTaskProgress) async throws -> String {
        let series = try viewer.series(), phase = try viewer.currentPosition().phase
        let image = try viewer.geometry(slice: 0, phase: phase)
        let count = image.columns * image.rows * series.sliceCount
        // Label 1 on every third voxel, 2 on every seventh of the others.
        let labels = Data((0..<count).map { UInt8($0 % 3 == 0 ? 1 : ($0 % 7 == 0 ? 2 : 0)) })
        let volumeLabels = try IsiXLabelVolume(columns: image.columns, rows: image.rows, slices: series.sliceCount, storage: .uint8(labels))
        let names = [IsiXMaskLabel(value: 1, name: "one", color: IsiXROIColor(red: 1, green: 0, blue: 0)),
                     IsiXMaskLabel(value: 2, name: "two", color: IsiXROIColor(red: 0, green: 0, blue: 1))]
        let layer = try viewer.addMaskLayer(IsiXMaskLayerDraft(name: "Volume probe", labels: names, volume: volumeLabels, phase: phase))
        defer { try? viewer.removeMaskLayer(layer.id) }
        let volume = try await viewer.volume(phase: layer.phase, progress: progress)
        let voxel = volume.voxelVolume
        var lines: [String] = []
        for value in [1, 2, 3] {
            let measured = try await viewer.volumeStatistics(ofLabel: value, inMaskLayer: layer.id, progress: progress)
            // The voxels under the label, from the volume, in two passes.
            var n = 0, sum = 0.0, low = Double.infinity, high = -Double.infinity
            labels.withUnsafeBytes { raw in
                for i in 0..<count where Int(raw[i]) == value {
                    let v = Double(volume.voxels[i])
                    n += 1
                    sum += v
                    low = min(low, v)
                    high = max(high, v)
                }
            }
            let mean = n > 0 ? sum / Double(n) : 0
            var squares = 0.0
            labels.withUnsafeBytes { raw in
                for i in 0..<count where Int(raw[i]) == value {
                    let d = Double(volume.voxels[i]) - mean
                    squares += d * d
                }
            }
            let deviation = n > 1 ? (squares / Double(n - 1)).squareRoot() : 0
            let equal = measured.voxelCount == n && Self.close(measured.sum, sum) && Self.close(measured.mean, mean)
                && Self.close(measured.standardDeviation, deviation)
                && (n == 0 ? measured.minimum == 0 && measured.maximum == 0 : measured.minimum == low && measured.maximum == high)
                && Self.close(measured.volume, Double(n) * voxel)
            lines.append("label \(value) voxels \(measured.voxelCount) equal \(equal)")
        }
        for value in [0, 300] {
            do { _ = try await viewer.volumeStatistics(ofLabel: value, inMaskLayer: layer.id) } catch { lines.append("\(error)") }
        }
        return lines.joined(separator: ", ")
    }

    private func segmentations(_ viewer: IsiXViewer, _ database: IsiXDatabase, _ progress: IsiXTaskProgress) async throws -> String {
        guard let series = try viewer.series().seriesInstanceUID else { return "segmentations: no series" }
        var lines: [String] = []
        for found in try await database.segmentations(forSeries: series) {
            let result = try await database.readSegmentationResult(seriesInstanceUID: found.seriesInstanceUID, ontoSeries: series,
                                                                   phase: try viewer.currentPosition().phase, progress: progress)
            let drafts = try await database.readSegmentation(seriesInstanceUID: found.seriesInstanceUID, ontoSeries: series,
                                                             phase: try viewer.currentPosition().phase, progress: progress)
            lines.append("\(found.seriesDescription) drafts \(result.drafts.count) incomplete \(result.isIncomplete) "
                         + "same \(result.drafts.map(\.name) == drafts.map(\.name))")
        }
        var refused: [String] = []
        do { _ = try await database.readSegmentationResult(seriesInstanceUID: "not a UID", ontoSeries: series) } catch {
            refused.append("\(error)")
        }
        do { _ = try await database.readSegmentationResult(seriesInstanceUID: series, ontoSeries: series, phase: -1) } catch {
            refused.append("\(error)")
        }
        return lines.joined(separator: ", ") + " refused " + refused.joined(separator: ",")
    }

    /// What the kit refuses before asking the host.
    private func contract(_ viewer: IsiXViewer, _ progress: IsiXTaskProgress) async -> String {
        var lines: [String] = []
        func attempt(_ body: () async throws -> String) async {
            do { lines.append(try await body()) } catch { lines.append("\(error)") }
        }
        await attempt { "\(try await viewer.volume(phase: -1).slices)" }
        await attempt { "\(try await viewer.volumeStatistics(of: []).voxelCount)" }
        let line = try? viewer.addROI(IsiXROIDraft(kind: .line, points: [IsiXPixelPoint(x: 0, y: 0), IsiXPixelPoint(x: 2, y: 2)],
                                                    name: "volume probe line", slice: 0))
        if let line {
            await attempt { "\(try await viewer.volumeStatistics(of: [line.id]).voxelCount)" }
            try? viewer.removeROI(line.id)
        }
        return "contract " + lines.joined(separator: "|")
    }

    private func perform(_ id: String, _ body: @MainActor () async throws -> String) async {
        let line: String
        do { line = try await body() } catch { line = "\(id): \(error)" }
        summary.withLock { $0 = line }
        NSLog("VolumeProbePlugin %@", line)
    }

    public func activate(with context: IsiXPluginContext) throws {
        func registerTask(_ id: String, _ title: String,
                          _ body: @escaping @MainActor @Sendable (VolumeProbePlugin, IsiXViewer, IsiXTaskProgress) async throws -> String) throws {
            try context.register(IsiXCommand(id: id, title: title, requirement: .viewer)) { [weak self] invocation in
                guard let self, let viewer = invocation.viewer else { return }
                self.summary.withLock { $0 = "\(id) started" }
                do {
                    try context.startTask(named: title) { [weak self] progress in
                        guard let self else { return }
                        await self.perform(id) { try await body(self, viewer, progress) }
                    }
                } catch {
                    self.summary.withLock { $0 = "\(id): \(error)" }
                }
            }
        }
        try registerTask("volume-slices", "Volume probe: the volume against the slices") { try await $0.slices($1, $2) }
        try registerTask("volume-rois", "Volume probe: ROIs over the volume against 2D") { try await $0.rois($1, $2) }
        try registerTask("volume-labels", "Volume probe: mask labels over the volume") { try await $0.labels($1, $2) }
        try registerTask("volume-segmentations", "Volume probe: segmentations read, with what was left out") { plugin, viewer, progress in
            try await plugin.segmentations(viewer, try context.database(), progress)
        }
        try registerTask("volume-contract", "Volume probe: contract check") { plugin, viewer, progress in
            await plugin.contract(viewer, progress)
        }
    }
}

/// Reads where the images of the viewer lie, then delivers a mask, two ROIs
/// and a derived series computed from them, with that geometry or without it.
public final class SourceGeometryPlugin: IsiXPlugin, CustomStringConvertible {
    private let summary = Mutex("")
    private var read: [IsiXImageGeometry] = []

    public init() {}

    public nonisolated var description: String { summary.withLock { $0 } }

    private func deliver(to viewer: IsiXViewer, _ geometry: [IsiXImageGeometry]?) -> String {
        func attempt(_ body: () throws -> Void) -> String {
            do { try body(); return "ok" } catch { return "\(error)" }
        }
        let count = read.count, first = read[0]
        let mask = attempt {
            let volume = try IsiXLabelVolume(columns: first.columns, rows: first.rows, slices: count,
                                             storage: .uint8(Data(count: first.columns * first.rows * count)))
            var draft = IsiXMaskLayerDraft(name: "source", labels: [], volume: volume)
            draft.sourceGeometry = geometry
            try viewer.addMaskLayer(draft)
        }
        // On the second and the last image.
        let slices = [1, count - 1]
        let rois = attempt {
            let drafts = slices.map { IsiXROIDraft(kind: .point, points: [IsiXPixelPoint(x: 1, y: 1)], slice: $0) }
            if let geometry { try viewer.addROIs(drafts, sourceGeometry: slices.filter(geometry.indices.contains).map { geometry[$0] }) }
            else { try viewer.addROIs(drafts) }
        }
        let derived = attempt {
            var series = IsiXDerivedSeries(images: try slices.map {
                IsiXDerivedImage(sourceSlice: $0, pixels: try IsiXPixelBuffer(width: first.columns, height: first.rows,
                                                                              samples: [Float](repeating: 0, count: first.columns * first.rows)))
            })
            series.sourceGeometry = geometry.map { all in slices.filter(all.indices.contains).map { all[$0] } }
            _ = try viewer.openDerivedSeries(series)
        }
        return [mask, rois, derived].joined(separator: ",")
    }

    public func activate(with context: IsiXPluginContext) throws {
        func register(_ id: String, _ body: @escaping @MainActor (SourceGeometryPlugin, IsiXViewer) throws -> String) throws {
            try context.register(IsiXCommand(id: id, title: id, requirement: .viewer)) { [weak self] invocation in
                guard let self, let viewer = invocation.viewer else { return }
                let line = try body(self, viewer)
                self.summary.withLock { $0 = line }
            }
        }
        try register("read") { plugin, viewer in
            plugin.read = try (0..<viewer.series().sliceCount).map { try viewer.geometry(slice: $0) }
            return "\(plugin.read.count)"
        }
        try register("checked") { $0.deliver(to: $1, $0.read) }
        try register("short") { $0.deliver(to: $1, Array($0.read.dropLast())) }
        try register("unchecked") { $0.deliver(to: $1, nil) }
        try register("units") { _, viewer in
            let geometry = try viewer.geometry(slice: 0)
            let pixels = try IsiXPixelBuffer(width: geometry.columns, height: geometry.rows,
                                             samples: [Float](repeating: 0, count: geometry.columns * geometry.rows))
            return [nil, .source, .named("ml/100 ml/min")].map { (unit: IsiXValueUnit?) in
                var series = IsiXDerivedSeries(images: [IsiXDerivedImage(sourceSlice: 0, pixels: pixels)])
                series.valueUnit = unit
                do { _ = try viewer.openDerivedSeries(series); return "ok" } catch { return "\(error)" }
            }.joined(separator: ",")
        }
    }
}

public final class MPRPlugin: IsiXPlugin, CustomStringConvertible {
    private var tokens = [IsiXObservation]()
    private let events = Mutex([String]())
    public nonisolated var description: String { events.withLock { $0.joined(separator: ",") } }
    private func record(_ text: String) { events.withLock { $0.append(text) } }
    public init() {}

    public func activate(with context: IsiXPluginContext) throws {
        guard let window = try context.mprWindows().first,
              let plane = try window.snapshot().planes.first else { throw ProbeFailure() }
        let a = plane.geometry.imagePosition
        let b = a + plane.geometry.rowDirection
        let c = a + plane.geometry.columnDirection
        do {
            try window.moveCross(to: a)
            try window.align(0, through: a, b, c)
            do { try window.align(0, through: a, b, b) }
            catch IsiXPluginError.invalidValue { record("collinear") }
        } catch IsiXPluginError.capabilityNotDeclared(let missing) where missing == .viewerMPRDrive {
            record("read")
        }
        tokens.append(try context.observeMPR { [weak self] event in
            switch event {
            case .opened: self?.record("open")
            case .planesChanged: self?.record("change")
            case .willClose:
                do { _ = try window.snapshot() }
                catch IsiXPluginError.viewerClosed { self?.record("closed") }
                catch { self?.record("error") }
            @unknown default: break
            }
        })
        tokens.append(try context.interceptMPRInput { [weak self] input in
            guard input.windowID == window.id, input.patientPoint == a else { return false }
            self?.record("input")
            return true
        })
        tokens.append(try window.addOverlay(on: plane.index) { [weak self] _, _ in self?.record("draw") })
    }
}

/// Uses the network in four tasks, one for each case, and notes how each ended:
/// a send called once its task was cancelled, one the host cancels half-way,
/// one left alone, and a query of a node that does not answer.
public final class NetworkPlugin: IsiXPlugin, CustomStringConvertible {
    private let notes = Mutex<[String: String]>([:])

    public init() {}

    public nonisolated var description: String {
        notes.withLock { $0.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "|") }
    }

    public func activate(with context: IsiXPluginContext) throws {
        let network = try context.network()
        func start(_ name: String, _ body: @escaping @Sendable () async throws -> String) throws {
            try context.startTask(named: name) { [weak self] _ in
                let note: String
                do { note = try await body() } catch is CancellationError { note = "cancelled" } catch { note = "\(error)" }
                self?.notes.withLock { $0[name] = note }
            }
        }
        @Sendable func send(_ count: Int, to node: String) async throws -> String {
            let files = (0..<count).map { URL(fileURLWithPath: "/image-\($0)") }
            let result = try await network.send(IsiXSendRequest(files: files), to: node)
            return "sent \(result.sent) failed \(result.failed)"
        }
        try start("early") {
            while !Task.isCancelled { try? await Task.sleep(nanoseconds: 1_000_000) }
            return try await send(400, to: "early")
        }
        try start("half-way") { try await send(400, to: "half-way") }
        try start("whole") { try await send(5, to: "whole") }
        try start("query") { "found \(try await network.find(IsiXNetworkQuery(level: .study), on: "query").count)" }
    }

    public func deactivate() {}
}
