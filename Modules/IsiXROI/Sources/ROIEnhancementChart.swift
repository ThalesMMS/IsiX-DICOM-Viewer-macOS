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

/// The chart of the ROI Enhancement curves, without its window: for each ROI
/// of an image of a dynamic series, the minimum, mean and maximum of its
/// pixels at each phase. The app measures the ROIs and draws; the axes, the
/// place of each point between them, the rows of the legend and the CSV file
/// come from these rules alone.
///
/// The CSV follows `ROICSVExport`: RFC 4180, CRLF, UTF-8 with a byte order
/// mark, a dot as decimal separator in any locale. One record per ROI and
/// phase, the ROIs in the order of the chart: the time (`Time (s)`, seconds
/// from the first phase with 3 decimals, or `Phase`, the number of the phase
/// from 1, as the chart and the viewer count them, when the images carry no
/// time), `ROI` the name, then `Min`, `Mean` and `Max` with 3 decimals, in
/// the image's own values.
public enum ROIEnhancementChart {

    /// What the time of a sample is.
    public enum TimeAxis: Sendable, Equatable {
        /// Seconds from the first phase.
        case seconds
        /// The number of the phase, from 1: the images carry no time.
        case phase
    }

    /// The time a chart and its file give a sample that was measured at
    /// `measured`: seconds as they are; a phase, which is measured by its
    /// index from 0, by its number from 1, as the viewer counts its phases.
    public static func shownTime(_ measured: Double, axis: TimeAxis) -> Double {
        axis == .phase ? measured + 1 : measured
    }

    /// One phase of a curve.
    public struct Sample: Sendable, Equatable {
        public var time: Double
        public var minimum: Double
        public var mean: Double
        public var maximum: Double

        public init(time: Double, minimum: Double, mean: Double, maximum: Double) {
            self.time = time
            self.minimum = minimum
            self.mean = mean
            self.maximum = maximum
        }

        var isFinite: Bool { time.isFinite && minimum.isFinite && mean.isFinite && maximum.isFinite }
    }

    /// The curves of one ROI.
    public struct Series: Sendable, Equatable {
        public var name: String
        public var samples: [Sample]

        public init(name: String, samples: [Sample]) {
            self.name = name
            self.samples = samples
        }

        /// A missing phase breaks both the mean line and its range band.
        /// The table and CSV retain the original phase slots.
        public var segments: [Series] {
            guard !samples.allSatisfy(\.isFinite) else { return samples.isEmpty ? [] : [self] }
            return samples.split(whereSeparator: { !$0.isFinite }).map {
                Series(name: name, samples: Array($0))
            }
        }
    }

    // MARK: - Window

    /// The title of the chart window of the viewer titled `viewerTitle`: the
    /// feature's name, then the viewer's title without the spaces around it -
    /// a viewer pads its title at the end. The feature's name alone for a
    /// viewer without a title.
    public static func windowTitle(feature: String, viewerTitle: String) -> String {
        let viewer = viewerTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return viewer.isEmpty ? feature : feature + " \u{2014} " + viewer
    }

    // MARK: - Curves kept

    /// Where a viewer was when its ROIs were measured, or found missing: the
    /// image of the series and the phase, both from 0.
    public struct Place: Sendable, Equatable {
        public var slice: Int
        public var phase: Int

        public init(slice: Int, phase: Int) {
            self.slice = slice
            self.phase = phase
        }
    }

    /// Whether a chart keeps the curves it measured at `measured` when the
    /// viewer, now at `shown`, has no ROI to measure there. A ROI belongs to
    /// the phase it was drawn in: when the viewer comes to rest on another
    /// phase of the same image, the curves of that image are still the ones
    /// measured, and the chart keeps them, to be read and exported, until a
    /// ROI gives new ones. They are not kept on another image, whose curves
    /// they are not, nor at the place they were measured, where finding no
    /// ROI means it was removed. A chart that never had curves has none to
    /// keep.
    public static func keepsCurves(measuredAt measured: Place?, nowAt shown: Place?) -> Bool {
        guard let measured, let shown else { return false }
        return measured.slice == shown.slice && measured.phase != shown.phase
    }

    // MARK: - Axes

    /// An axis: its two ends, the values it marks and the decimals their
    /// labels need.
    public struct Axis: Sendable, Equatable {
        public var lower: Double
        public var upper: Double
        public var ticks: [Double]
        public var decimals: Int

        public init(lower: Double, upper: Double, ticks: [Double], decimals: Int) {
            self.lower = lower
            self.upper = upper
            self.ticks = ticks
            self.decimals = decimals
        }

        /// Where `value` falls along the axis: 0 at its lower end, 1 at its
        /// upper end.
        public func position(of value: Double) -> Double {
            upper > lower ? (value - lower) / (upper - lower) : 0
        }

        /// The label of a mark, in the reader's locale. A negative value that
        /// rounds to zero is written as zero.
        public func label(_ tick: Double, locale: Locale = .current) -> String {
            let text = String(format: "%.\(decimals)f", locale: locale, tick)
            let zero = String(format: "%.\(decimals)f", locale: locale, 0.0)
            return text == "-" + zero ? zero : text
        }
    }

    /// The distance between marks that divides `span` in at most `intervals`
    /// parts: 1, 2 or 5 times a power of ten, with that power.
    static func step(over span: Double, intervals: Int) -> (step: Double, exponent: Int) {
        let raw = span / Double(max(intervals, 1))
        guard raw.isFinite, raw > 0 else { return (1, 0) }
        var exponent = Int(log10(raw).rounded(.down))
        let fraction = raw / pow(10, Double(exponent))
        var mantissa = 10.0
        for candidate in [1.0, 2.0, 5.0] where fraction <= candidate * (1 + 1e-9) {
            mantissa = candidate
            break
        }
        if mantissa == 10 {
            mantissa = 1
            exponent += 1
        }
        return (mantissa * pow(10, Double(exponent)), exponent)
    }

    /// The marks at the multiples of `step` from `first` to `last`, each
    /// computed from its index so that none drifts.
    private static func marks(from first: Double, to last: Double, step: Double) -> [Double] {
        let start = (first / step - 1e-9).rounded(.up)
        let end = (last / step + 1e-9).rounded(.down)
        guard end >= start, end - start < 1000 else { return [] }
        return (0...Int(end - start)).map { (start + Double($0)) * step }
    }

    /// The axis of the pixel values of `series`: from a mark at or below the
    /// lowest minimum to a mark at or above the highest maximum, in at most
    /// `intervals` parts. Values that are all one get room on both sides.
    /// nil when no sample is finite.
    public static func valueAxis(of series: [Series], intervals: Int = 5) -> Axis? {
        let samples = series.flatMap(\.samples).filter(\.isFinite)
        guard var low = samples.map({ min($0.minimum, $0.mean, $0.maximum) }).min(),
              var high = samples.map({ max($0.minimum, $0.mean, $0.maximum) }).max() else { return nil }
        if high - low <= max(abs(low), abs(high)) * 1e-12 {
            let room = max(abs(low) * 0.05, 0.5)
            low -= room
            high += room
        }
        let (step, exponent) = step(over: high - low, intervals: intervals)
        let lower = (low / step + 1e-9).rounded(.down) * step
        let upper = (high / step - 1e-9).rounded(.up) * step
        return Axis(lower: lower, upper: upper, ticks: marks(from: lower, to: upper, step: step), decimals: max(0, -exponent))
    }

    /// The axis of the times of `series`: from the first time to the last, so
    /// that the curves take its whole length, with marks at round values
    /// between them, whole phases when the times are phase indices. nil when
    /// no sample is finite.
    public static func timeAxis(of series: [Series], kind: TimeAxis, intervals: Int = 6) -> Axis? {
        let samples = series.flatMap(\.samples)
        guard samples.contains(where: \.isFinite) else { return nil }
        let times = samples.map(\.time).filter(\.isFinite)
        guard let first = times.min(), var last = times.max() else { return nil }
        if last <= first { last = first + 1 }
        var (step, exponent) = step(over: last - first, intervals: intervals)
        if kind == .phase, step < 1 { (step, exponent) = (1, 0) }
        return Axis(lower: first, upper: last, ticks: marks(from: first, to: last, step: step), decimals: max(0, -exponent))
    }

    // MARK: - Curves

    /// A point of the chart in the unit square of its axes: x along the time
    /// axis, y along the value axis, 0 at the lower end of each.
    public struct Point: Sendable, Equatable {
        public var x: Double
        public var y: Double

        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }
    }

    public enum Statistic: Sendable, Equatable {
        case minimum, mean, maximum
    }

    /// The curve of one statistic of `series`, phase after phase. A sample
    /// with a value that is not finite is left out.
    public static func line(_ series: Series, _ statistic: Statistic, time: Axis, value: Axis) -> [Point] {
        series.samples.filter(\.isFinite).map { sample in
            let measured: Double
            switch statistic {
            case .minimum: measured = sample.minimum
            case .mean: measured = sample.mean
            case .maximum: measured = sample.maximum
            }
            return Point(x: time.position(of: sample.time), y: value.position(of: measured))
        }
    }

    /// The outline of the band between the minimum and the maximum of
    /// `series`: the maximum from the first phase to the last, then the
    /// minimum back to the first.
    public static func band(_ series: Series, time: Axis, value: Axis) -> [Point] {
        line(series, .maximum, time: time, value: value) + line(series, .minimum, time: time, value: value).reversed()
    }

    // MARK: - Colours

    /// A colour in sRGB, each component from 0 to 1.
    public struct Colour: Sendable, Equatable {
        public var red: Double
        public var green: Double
        public var blue: Double

        public init(red: Double, green: Double, blue: Double) {
            self.red = red
            self.green = green
            self.blue = blue
        }

        init(_ hex: UInt32) {
            self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
        }

        /// The colour as a screen of 8 bits per component shows it: two
        /// colours that are one there are one to the reader.
        var shown: [Int] {
            [red, green, blue].map { Int(($0 * 255).rounded()) }
        }

        func distance(to other: Colour) -> Double {
            ((red - other.red) * (red - other.red) + (green - other.green) * (green - other.green)
                + (blue - other.blue) * (blue - other.blue)).squareRoot()
        }
    }

    /// The colours given to curves whose ROIs share one, in this order: eight
    /// hues told apart with any colour vision, each stepped for a light and
    /// for a dark background.
    public static let palette: [(light: Colour, dark: Colour)] = [
        (Colour(0x257DE0), Colour(0x338CED)), (Colour(0xF47230), Colour(0xE76624)),
        (Colour(0x00B894), Colour(0x00A888)), (Colour(0xF2A600), Colour(0xD28E05)),
        (Colour(0xEE7FAC), Colour(0xE24D8B)), (Colour(0x008A17), Colour(0x0AAC23)),
        (Colour(0x6A4CE2), Colour(0x9887EF)), (Colour(0xEC4647), Colour(0xEB6263)),
    ]

    /// How near a colour of the palette may be to a ROI's own colour that is
    /// kept before the two would be taken for one.
    static let paletteClearance = 0.25

    /// The colour of each curve, from the colour of its ROI. A ROI whose
    /// colour no other ROI shown has keeps it. ROIs that share a colour - new
    /// ROIs all have the default one - would draw curves no one could tell
    /// apart: each of them takes the next colour of the palette, in the order
    /// of the curves, leaving out those too near a colour that was kept. Past
    /// the palette its colours come again: the legend lists the curves in
    /// their order.
    public static func curveColours(own: [Colour], dark: Bool) -> [Colour] {
        var shared: [[Int]: Int] = [:]
        for colour in own { shared[colour.shown, default: 0] += 1 }
        let kept = own.filter { shared[$0.shown] == 1 }
        let steps = palette.map { dark ? $0.dark : $0.light }
        let clear = steps.filter { step in !kept.contains { $0.distance(to: step) < paletteClearance } }
        let available = clear.isEmpty ? steps : clear
        var next = 0
        return own.map { colour in
            guard shared[colour.shown] != 1 else { return colour }
            defer { next += 1 }
            return available[next % available.count]
        }
    }

    // MARK: - Legend

    /// Where an entry of the legend starts: its row, from 0, and the distance
    /// from the start of the row.
    public struct LegendPlacement: Sendable, Equatable {
        public var row: Int
        public var x: Double

        public init(row: Int, x: Double) {
            self.row = row
            self.x = x
        }
    }

    /// The entries of the legend, of the widths given, one after the other
    /// with `spacing` between them, a new row begun by the entry that would
    /// pass `available`. An entry wider than a row has a row to itself.
    public static func legend(widths: [Double], spacing: Double, available: Double) -> [LegendPlacement] {
        var placements: [LegendPlacement] = []
        var row = 0
        var x = 0.0
        for width in widths {
            if x > 0, x + width > available {
                row += 1
                x = 0
            }
            placements.append(LegendPlacement(row: row, x: x))
            x += width + spacing
        }
        return placements
    }

    // MARK: - CSV

    public static func header(_ axis: TimeAxis) -> [String] {
        [axis == .seconds ? "Time (s)" : "Phase", "ROI", "Min", "Mean", "Max"]
    }

    /// The records of the file, the header first.
    public static func rows(_ series: [Series], axis: TimeAxis) -> [[String]] {
        var rows = [header(axis)]
        for curve in series {
            for sample in curve.samples {
                rows.append([ROICSVExport.number(sample.time, decimals: axis == .seconds ? 3 : 0), curve.name,
                             ROICSVExport.number(sample.minimum, decimals: 3), ROICSVExport.number(sample.mean, decimals: 3),
                             ROICSVExport.number(sample.maximum, decimals: 3)])
            }
        }
        return rows
    }

    /// The file of the curves shown.
    public static func file(_ series: [Series], axis: TimeAxis) -> Data {
        ROICSVExport.data(ROICSVExport.csv(rows(series, axis: axis)))
    }

    /// The name the save panel proposes for the curves of the series named
    /// `seriesName`, without the characters a file name cannot hold.
    public static func fileName(seriesName: String) -> String {
        let name = seriesName.map { "/:".contains($0) ? "-" : $0 }.reduce(into: "") { $0.append($1) }
            .trimmingCharacters(in: .whitespaces)
        return (name.isEmpty ? "Series" : name) + " ROI Enhancement.csv"
    }
}
