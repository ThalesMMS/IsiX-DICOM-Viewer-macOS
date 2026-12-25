//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation

/// Native ROI Enhancement time-attenuation curves, version and ABI of this checkout.
///
/// The public ROI Enhancement II plugin (`ROI_Enhancement_II` at horosplugins
/// `6b4036242ca4f821679bcd83942a4b842d7ffb2c`) targets the 10.6 SDK and
/// i386/x86_64, and draws through GraphX. It is not redistributed here. The
/// curve matches that chart: for each 4D phase, `computeROI` min/mean/max of
/// the same ROI on the current slice.
public enum ROIEnhancement {
    public static let version = "1.0"
    public static let abi = "arm64-native"
    public static let menuTitle = "ROI Enhancement"
    public static let legacyVersion = "2.3.1"
    public static let legacyPrincipalClass = "ROI_Enhancement_II"
    public static let sourceRevision = "6b4036242ca4f821679bcd83942a4b842d7ffb2c"

    public enum ErrorCode: Int {
        case success = 0
        case tooFewPhases = 1
        case missingROI = 2
        case emptySeries = 3
        case sizeMismatch = 4
        /// The file maps pixels of a ROI to values ambiguously.
        case ambiguousValues = 5
        /// The phases or the ROIs are measured in different quantities or units.
        case differentUnits = 6
    }

    public struct Phase {
        public var timeSeconds: Double
        public var pixels: [Float]
        public var width: Int
        public var height: Int
        public init(timeSeconds: Double, pixels: [Float], width: Int, height: Int) {
            self.timeSeconds = timeSeconds
            self.pixels = pixels
            self.width = width
            self.height = height
        }
    }

    public struct Region {
        public var name: String
        public var column: Int
        public var row: Int
        public var width: Int
        public var height: Int
        public init(name: String, column: Int, row: Int, width: Int, height: Int) {
            self.name = name
            self.column = column
            self.row = row
            self.width = width
            self.height = height
        }
    }

    public struct Sample: Sendable {
        public var timeSeconds: Double
        public var min: Double
        public var mean: Double
        public var max: Double
        public var count: Int
    }

    public struct Curve: Sendable {
        public var name: String
        public var samples: [Sample]
    }

    public struct Result: Sendable {
        public var code: Int
        public var reason: String
        public var curves: [Curve]
    }

    public static func statistics(pixels: [Float], width: Int, height: Int, region: Region) -> Sample? {
        guard width > 0, height > 0, pixels.count == width * height else { return nil }
        var total = 0.0
        var imin = Double.greatestFiniteMagnitude
        var imax = -Double.greatestFiniteMagnitude
        var count = 0
        let rowEnd = region.row + region.height
        let columnEnd = region.column + region.width
        var row = region.row
        while row < rowEnd {
            var column = region.column
            while column < columnEnd {
                if row >= 0, row < height, column >= 0, column < width {
                    let value = Double(pixels[row * width + column])
                    total += value
                    if value < imin { imin = value }
                    if value > imax { imax = value }
                    count += 1
                }
                column += 1
            }
            row += 1
        }
        guard count > 0 else { return nil }
        return Sample(timeSeconds: 0, min: imin, mean: total / Double(count), max: imax, count: count)
    }

    /// Each phase's time, in seconds from the first phase. The images'
    /// acquisition times when every phase has one; otherwise the dates the
    /// database filed the images under (acquisition, else content, series or
    /// study), which is also what the plugin API reports for an image without
    /// an acquisition time; and only without either, the phase's index. One
    /// source serves every phase, so the axis never mixes them. DCMPix keeps
    /// the acquisition time for some modalities only: a dynamic CT has none,
    /// and its curve was plotted against the phase index instead of seconds.
    public static func phaseTimes(acquisition: [Date?], filed: [Date?]) -> [Double] {
        func seconds(_ dates: [Date?]) -> [Double]? {
            guard let first = dates.first ?? nil, dates.allSatisfy({ $0 != nil }) else { return nil }
            return dates.map { $0!.timeIntervalSince(first) }
        }
        return seconds(acquisition) ?? seconds(filed) ?? acquisition.indices.map(Double.init)
    }

    /// Whether `phaseTimes` gives these phases their seconds from the first
    /// one: every phase has an acquisition time, or every phase a date it is
    /// filed under. Otherwise the times are the phases' indices, and a chart
    /// names its axis accordingly.
    public static func phaseTimesAreSeconds(acquisition: [Date?], filed: [Date?]) -> Bool {
        func complete(_ dates: [Date?]) -> Bool {
            !dates.isEmpty && dates.allSatisfy { $0 != nil }
        }
        return complete(acquisition) || complete(filed)
    }

    public static func curves(phases: [Phase], regions: [Region]) -> Result {
        guard phases.count >= 2 else {
            return Result(code: ErrorCode.tooFewPhases.rawValue,
                          reason: "ROI Enhancement needs a dynamic (4D) series with at least two phases.",
                          curves: [])
        }
        guard !regions.isEmpty else {
            return Result(code: ErrorCode.missingROI.rawValue,
                          reason: "ROI Enhancement needs at least one ROI with area.",
                          curves: [])
        }
        let width = phases[0].width
        let height = phases[0].height
        let pixelCount = width * height
        guard width > 0, height > 0, pixelCount > 0 else {
            return Result(code: ErrorCode.emptySeries.rawValue,
                          reason: "ROI Enhancement needs a non-empty dynamic series.",
                          curves: [])
        }
        guard phases.allSatisfy({ $0.width == width && $0.height == height && $0.pixels.count == pixelCount }) else {
            return Result(code: ErrorCode.sizeMismatch.rawValue,
                          reason: "ROI Enhancement frames must share the same width and height.",
                          curves: [])
        }

        var curves: [Curve] = []
        curves.reserveCapacity(regions.count)
        for region in regions {
            var samples: [Sample] = []
            samples.reserveCapacity(phases.count)
            for phase in phases {
                guard var sample = statistics(pixels: phase.pixels, width: width, height: height, region: region) else {
                    return Result(code: ErrorCode.sizeMismatch.rawValue,
                                  reason: "ROI Enhancement needs the ROI to cover pixels on every phase.",
                                  curves: [])
                }
                sample.timeSeconds = phase.timeSeconds
                samples.append(sample)
            }
            curves.append(Curve(name: region.name, samples: samples))
        }
        return Result(code: ErrorCode.success.rawValue, reason: "", curves: curves)
    }
}

/// What shows a viewer's curves to its user. The filter measures; the
/// application's chart window draws, and tells on the viewer's window why a
/// series has no curves. The class that does it is found by name when the
/// filter runs (`ROIEnhancementFilter.presenterClassName`), so that the filter
/// and its rules stand without a window.
public protocol ROIEnhancementPresenting {
    /// Measures the ROIs of the image `viewer` shows and presents the curves,
    /// or the reason there are none. The result is what was presented; nil
    /// when `viewer` is not a viewer this can present for, and nothing was
    /// shown.
    static func present(for viewer: AnyObject) -> ROIEnhancement.Result?
}

@objc(ROIEnhancementFilter)
public final class ROIEnhancementFilter: NSObject {
    /// The Objective-C name of the class that presents the curves in the
    /// application.
    public static let presenterClassName = "ROIEnhancementChartPresenter"

    @objc public private(set) var lastReason = ""
    /// The code of the last run, as `ROIEnhancement.ErrorCode` numbers them:
    /// -filterImage: answers 0 for a refusal the user has been told.
    @objc public private(set) var lastCode = 0
    public private(set) var lastCurves: [ROIEnhancement.Curve] = []
    @objc public var viewerController: AnyObject?

    private var prepared: (phases: [ROIEnhancement.Phase], regions: [ROIEnhancement.Region])?

    @objc public static func filter() -> ROIEnhancementFilter {
        ROIEnhancementFilter()
    }

    @objc(registerIn:)
    public static func register(in plugins: NSMutableDictionary) {
        if plugins[ROIEnhancement.menuTitle] == nil {
            plugins[ROIEnhancement.menuTitle] = ROIEnhancementFilter()
        }
    }

    @objc public func prepareFilter(_ viewer: Any?) -> Int {
        viewerController = viewer as AnyObject?
        return 0
    }

    public func prepare(phases: [ROIEnhancement.Phase], regions: [ROIEnhancement.Region]) {
        prepared = (phases, regions)
    }

    @objc public func filterImage(_ menuName: String?) -> Int {
        if let series = prepared {
            let result = ROIEnhancement.curves(phases: series.phases, regions: series.regions)
            lastReason = result.reason
            lastCurves = result.curves
            lastCode = result.code
            return result.code
        }
        // In the application the curves go to the viewer's chart window, and
        // the reason a series has none is told on the viewer's window. Either
        // way the user has the answer: the filter did not fail, and the alert
        // of a failed plugin, which gives a number and no reason, must not
        // follow.
        if let viewer = viewerController,
           let presenter = NSClassFromString(Self.presenterClassName) as? ROIEnhancementPresenting.Type,
           let presented = presenter.present(for: viewer) {
            lastReason = presented.reason
            lastCurves = presented.curves
            lastCode = presented.code
            return ROIEnhancement.ErrorCode.success.rawValue
        }
        let selector = #selector(ROIEnhancementViewerProcessing.roiEnhancementProcessCurrentSeries)
        if let viewer = viewerController, viewer.responds(to: selector),
           let outcome = viewer.perform(selector)?.takeUnretainedValue() as? NSDictionary {
            lastReason = outcome["reason"] as? String ?? ""
            lastCurves = ROIEnhancementEngine.curves(from: outcome)
            lastCode = (outcome["code"] as? NSNumber)?.intValue ?? ROIEnhancement.ErrorCode.emptySeries.rawValue
            return lastCode
        }
        lastReason = "ROI Enhancement needs an open dynamic 2D viewer series with a ROI, or prepared phantom frames."
        lastCurves = []
        lastCode = ROIEnhancement.ErrorCode.emptySeries.rawValue
        return lastCode
    }
}

@objc(ROIEnhancementViewerProcessing)
public protocol ROIEnhancementViewerProcessing {
    func roiEnhancementProcessCurrentSeries() -> NSDictionary
}

@objc(ROIEnhancementEngine)
public final class ROIEnhancementEngine: NSObject {
    @objc(curveWithName:times:mins:means:maxs:counts:)
    public static func curve(name: String,
                             times: [NSNumber],
                             mins: [NSNumber],
                             means: [NSNumber],
                             maxs: [NSNumber],
                             counts: [NSNumber]) -> NSDictionary {
        let count = min(times.count, min(mins.count, min(means.count, min(maxs.count, counts.count))))
        var samples: [[String: Any]] = []
        samples.reserveCapacity(count)
        for index in 0..<count {
            samples.append([
                "timeSeconds": times[index],
                "min": mins[index],
                "mean": means[index],
                "max": maxs[index],
                "count": counts[index]
            ])
        }
        return ["name": name, "samples": samples]
    }

    @objc(resultWithCurves:)
    public static func result(curves: [NSDictionary]) -> NSDictionary {
        guard !curves.isEmpty else {
            return [
                "code": ROIEnhancement.ErrorCode.missingROI.rawValue,
                "reason": "ROI Enhancement needs at least one ROI with area.",
                "curves": []
            ]
        }
        for curve in curves {
            let samples = curve["samples"] as? [Any] ?? []
            if samples.count < 2 {
                return [
                    "code": ROIEnhancement.ErrorCode.tooFewPhases.rawValue,
                    "reason": "ROI Enhancement needs a dynamic (4D) series with at least two phases.",
                    "curves": []
                ]
            }
        }
        return ["code": ROIEnhancement.ErrorCode.success.rawValue, "reason": "", "curves": curves]
    }

    static func curves(from outcome: NSDictionary) -> [ROIEnhancement.Curve] {
        let raw = outcome["curves"] as? [NSDictionary] ?? []
        return raw.map { dictionary in
            let name = dictionary["name"] as? String ?? ""
            let samples = (dictionary["samples"] as? [NSDictionary] ?? []).map { sample in
                ROIEnhancement.Sample(timeSeconds: number(sample["timeSeconds"]),
                                      min: number(sample["min"]),
                                      mean: number(sample["mean"]),
                                      max: number(sample["max"]),
                                      count: Int(number(sample["count"])))
            }
            return ROIEnhancement.Curve(name: name, samples: samples)
        }
    }

    private static func number(_ value: Any?) -> Double {
        (value as? NSNumber)?.doubleValue ?? 0
    }
}
