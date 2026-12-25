//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation

// What the Masks panel of a viewer decides without AppKit: which labels of a
// layer it lists for a search and a group, the labels shown or hidden
// together, what the user set of the labels of a segmentation series kept
// for when that series is loaded again, and the rows of the segmentation
// series of the study.

/// The labels of a layer as the Masks panel lists them, and the visibility
/// it gives many at once.
public enum MaskLabelBrowsing {
    /// The labels of `group` (nil: of every group) that `query` finds, in
    /// the order given: those whose name or group holds every word of the
    /// query, case and accents aside, and the label whose value the query
    /// is. An empty query finds every label.
    public static func labels(_ labels: [MaskLabel], matching query: String, group: String? = nil) -> [MaskLabel] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let value = Int(query.trimmingCharacters(in: .whitespaces))
        return labels.filter { label in
            if let group, label.group != group { return false }
            if words.isEmpty || label.value == value { return true }
            return words.allSatisfy { word in
                label.name.localizedStandardContains(word) || (label.group?.localizedStandardContains(word) ?? false)
            }
        }
    }

    /// The groups the labels name, each once, in the order the Finder sorts names.
    public static func groups(of labels: [MaskLabel]) -> [String] {
        Set(labels.compactMap { $0.group?.isEmpty == false ? $0.group : nil })
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Of `labels`, those whose visibility changes when all are shown, or
    /// hidden, changed so: what the layer's update takes, the labels
    /// already so left out.
    public static func setting(_ labels: [MaskLabel], visible: Bool) -> [MaskLabel] {
        labels.filter { $0.isVisible != visible }.map { label in
            var changed = label
            changed.isVisible = visible
            return changed
        }
    }
}

/// What the Masks panel runs while the user goes on, listed in Activity.
public enum MaskPanelWork: Sendable {
    /// A segmentation series read onto the images of the viewer.
    case load
    /// A layer written as a segmentation series of its study.
    case save

    /// Whether the work is stopped when the viewer's window closes. A load has
    /// no images left to lie on. A save took a copy of all it writes when it
    /// started, and the layer is nowhere else once the viewer is closed: the
    /// user asked to keep it, so it ends.
    public var stopsWithViewer: Bool { self == .load }
}

/// A segmentation was read for images the viewer no longer shows: another
/// series, phase or plane. Nobody asked to stop, so unlike a
/// `CancellationError` it is told to the user.
public struct MaskTargetChanged: Error, Equatable {
    public init() {}
}

/// What the user set of the labels of segmentation series, each label's
/// visibility and opacity, kept by series and segment number: a series
/// loaded again shows its labels as they were left. Only what differs from
/// a label as read (shown, at its layer's opacity) is kept, for the
/// `capacity` series changed last. A property list holds it between launches.
public struct MaskLabelPresentationMemory: Sendable, Equatable {
    public static let defaultCapacity = 100

    /// What one label was left as.
    public struct Presentation: Sendable, Equatable {
        public var isVisible: Bool
        /// Nil is 1, as for a label.
        public var opacity: Double?

        public init(isVisible: Bool, opacity: Double?) {
            self.isVisible = isVisible
            self.opacity = opacity
        }

        /// A label as read: nothing to keep.
        var isDefault: Bool { isVisible && opacity == nil }
    }

    private struct Entry: Sendable, Equatable {
        /// When the series was last changed, in seconds since 2001.
        var used: Double
        var labels: [Int: Presentation]
    }

    public let capacity: Int
    private var series: [String: Entry] = [:]

    /// The memory a property list written by `propertyList` holds; an empty
    /// one for anything else.
    public init(propertyList: Any? = nil, capacity: Int = MaskLabelPresentationMemory.defaultCapacity) {
        self.capacity = max(1, capacity)
        guard let stored = propertyList as? [String: Any] else { return }
        for (uid, value) in stored {
            guard !uid.isEmpty, let entry = value as? [String: Any], let used = (entry["used"] as? NSNumber)?.doubleValue,
                  let labels = entry["labels"] as? [String: Any] else { continue }
            var presentations: [Int: Presentation] = [:]
            for (key, value) in labels {
                guard let number = Int(key), let fields = value as? [String: Any],
                      let visible = (fields["visible"] as? NSNumber)?.boolValue else { continue }
                let opacity = (fields["opacity"] as? NSNumber)?.doubleValue
                let presentation = Presentation(isVisible: visible,
                                                opacity: opacity.flatMap { $0.isFinite && (0...1).contains($0) ? $0 : nil })
                if !presentation.isDefault { presentations[number] = presentation }
            }
            if !presentations.isEmpty { series[uid] = Entry(used: used, labels: presentations) }
        }
        prune()
    }

    /// The memory as a property list: by series, when it was changed and
    /// what each of its labels was left as.
    public var propertyList: [String: Any] {
        series.mapValues { entry in
            [
                "used": entry.used,
                "labels": Dictionary(uniqueKeysWithValues: entry.labels.map { number, presentation -> (String, Any) in
                    var fields: [String: Any] = ["visible": presentation.isVisible]
                    if let opacity = presentation.opacity { fields["opacity"] = opacity }
                    return (String(number), fields)
                }),
            ] as [String: Any]
        }
    }

    /// How many series it keeps something of.
    public var count: Int { series.count }

    public func presentation(of value: Int, in seriesInstanceUID: String) -> Presentation? {
        series[seriesInstanceUID]?.labels[value]
    }

    /// Keeps what `labels` of the segmentation series `seriesInstanceUID`
    /// are left as; the other labels of the series stay as they were kept,
    /// as those of the other layers a BINARY series is read into.
    public mutating func remember(_ labels: [MaskLabel], of seriesInstanceUID: String, at date: Date = Date()) {
        guard !seriesInstanceUID.isEmpty, !labels.isEmpty else { return }
        var entry = series[seriesInstanceUID] ?? Entry(used: 0, labels: [:])
        for label in labels {
            let presentation = Presentation(isVisible: label.isVisible, opacity: label.opacity)
            entry.labels[label.value] = presentation.isDefault ? nil : presentation
        }
        entry.used = date.timeIntervalSinceReferenceDate
        series[seriesInstanceUID] = entry.labels.isEmpty ? nil : entry
        prune()
    }

    /// `labels` of the series `seriesInstanceUID`, each shown and as opaque
    /// as it was left; a label not kept stays as given.
    public func restoring(_ labels: [MaskLabel], of seriesInstanceUID: String) -> [MaskLabel] {
        guard let kept = series[seriesInstanceUID]?.labels else { return labels }
        return labels.map { label in
            guard let presentation = kept[label.value] else { return label }
            var restored = label
            restored.isVisible = presentation.isVisible
            restored.opacity = presentation.opacity
            return restored
        }
    }

    /// The series changed longest ago go first.
    private mutating func prune() {
        guard series.count > capacity else { return }
        let oldest = series.sorted { ($0.value.used, $0.key) < ($1.value.used, $1.key) }.prefix(series.count - capacity)
        for (uid, _) in oldest { series[uid] = nil }
    }
}

/// The segmentation series that refer to the series a viewer shows, as the
/// Masks panel lists them: the series read from their header, which of them a
/// layer of the viewer was read from or saved as, and which can be loaded.
public enum MaskSegmentationListing {
    public enum Kind: Sendable, Equatable {
        case labelMap
        case binary
        case fractional
    }

    public struct Row: Sendable, Equatable {
        public let seriesInstanceUID: String
        /// The series description, or its UID when it has none.
        public let title: String
        public let kind: Kind
        /// Without the background.
        public let segmentCount: Int
        public let date: Date?
        /// A layer of the viewer was read from the series, or saved as it.
        public var isLoaded: Bool

        public init(seriesInstanceUID: String, description: String, kind: Kind, segmentCount: Int, date: Date?,
                    isLoaded: Bool = false) {
            self.seriesInstanceUID = seriesInstanceUID
            let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
            title = trimmed.isEmpty ? seriesInstanceUID : trimmed
            self.kind = kind
            self.segmentCount = segmentCount
            self.date = date
            self.isLoaded = isLoaded
        }
    }

    /// The rows, the newest series first and those without a date last,
    /// marked loaded when their series is among `loaded`.
    public static func rows(_ rows: [Row], loaded: Set<String>) -> [Row] {
        rows.map { row in
            var marked = row
            marked.isLoaded = loaded.contains(row.seriesInstanceUID)
            return marked
        }.sorted { first, second in
            switch (first.date, second.date) {
            case let (a?, b?) where a != b: return a > b
            case (.some, nil): return true
            case (nil, .some): return false
            default: return (first.title, first.seriesInstanceUID) < (second.title, second.seriesInstanceUID)
            }
        }
    }

    /// The series the layers of a viewer stand for: those they were read
    /// from or saved as.
    public static func loadedSeries(of layers: [MaskLayer]) -> Set<String> {
        Set(layers.flatMap { [$0.segmentationSeriesInstanceUID, $0.savedSeriesInstanceUID].compactMap { $0 } })
    }

    /// Whether `row` can be loaded into a viewer holding `layerCount`
    /// layers: a series not loaded yet, while the viewer has room for a layer.
    public static func canLoad(_ row: Row, layerCount: Int) -> Bool {
        !row.isLoaded && layerCount < MaskLayerStore.maximumLayers
    }
}
