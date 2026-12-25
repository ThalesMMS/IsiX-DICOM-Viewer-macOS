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
import Testing
@testable import IsiXImaging

/// A DT value with a day and a time, as the parser's date type answers it.
private final class FakeDateTime: NSObject, DICOMDateTimeValue {
    let text: String
    init(_ text: String) { self.text = text }
    func dicomDateTimeString(defaultOffset: String) -> String? {
        text.contains("+") || text.contains("-") ? text : text + defaultOffset
    }
}

/// YYYYMMDDHHMMSS with an optional offset; without one, the clock of UTC+9.
private func parse(_ text: String) -> Date? {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 9 * 3600)
    formatter.dateFormat = text.count > 14 ? "yyyyMMddHHmmssZ" : "yyyyMMddHHmmss"
    return formatter.date(from: text)
}

/// Minutes from the first day's midnight as a DICOM day and time of day.
private func clock(_ minutes: Double) -> (day: String, time: String) {
    let seconds = Int((minutes * 60).rounded()), day = 20_260_105 + seconds / 86_400, rest = seconds % 86_400
    return (String(day), String(format: "%02d%02d%02d", rest / 3600, rest / 60 % 60, rest % 60))
}

private struct Nuclide: Sendable {
    let halflife: Double, dose: Double
    static let f18 = Nuclide(halflife: 6586.2, dose: 370e6)
    static let ga68 = Nuclide(halflife: 4057.7, dose: 150e6)
    static let rb82 = Nuclide(halflife: 76.4, dose: 1110e6)
    static let o15 = Nuclide(halflife: 122.24, dose: 740e6)
    /// The SUV of 5000 Bq/ml in 70 kg, `minutes` after the injection.
    func suv(after minutes: Double) -> Double { 5000 * 70 * 1000 / (dose * exp2(-minutes * 60 / halflife)) }
}

/// One image of a START series: every time in minutes, and the injection on
/// the clock alone, as most scanners write it.
private func image(_ nuclide: Nuclide = .f18, series: Double?, acquired: Double, injected: Double, uid: String = "1.2.3",
                   correction: String = "START", field: Int = 0, extra: [String: Any] = [:]) throws -> SUVParameters {
    var values: [String: Any] = ["PatientsWeight": "70", "Units": "BQML", "DecayCorrection": correction, "0020,000E": uid,
                                 "AcquisitionDate": FakeDate(date: clock(acquired).day), "AcquisitionTime": FakeDate(time: clock(acquired).time)]
    if let series {
        values["SeriesDate"] = FakeDate(date: clock(series).day)
        values["SeriesTime"] = FakeDate(time: clock(series).time)
    }
    values.merge(extra) { $1 }
    let injection = FakeDataset(["RadionuclideTotalDose": NSNumber(value: nuclide.dose), "RadionuclideHalfLife": NSNumber(value: nuclide.halflife),
                                 "RadiopharmaceuticalStartTime": FakeDate(time: clock(injected).time)])
    var context = ImageAttributeReadingContext()
    context.suvAcquisitionTimeField = field
    return try read(FakeDataset(values, sequences: ["RadiopharmaceuticalInformationSequence": [injection]]), context: context).attributes.suv
}

/// The SUV of 5000 Bq/ml in each image, as a viewer that shows them all
/// computes it; nil where it has none.
private func suvs(_ images: [SUVParameters]) -> [Double?] {
    zip(images, SUVDecayReference.references(for: images, parse: parse)).map { image, reference in
        let injection = reference.flatMap { image.injection(for: $0, parse: parse) } ?? image.radiopharmaceuticalStartDateTime.flatMap(parse)
        let dose = SUVComputation.correctedDose(decayCorrection: image.decayCorrection, dose: image.radionuclideTotalDose, halflife: image.halflife,
                                                injection: injection,
                                                acquisition: reference?.date ?? image.acquisitionDateTime.flatMap(parse),
                                                acquisitionEnd: reference?.acquisitionEnd).dose
        guard dose > 0 else { return nil }
        return 5000 * PETSUVConversion.factor(units: image.units, philipsFactor: 0, patientsWeight: image.patientsWeight,
                                              radionuclideTotalDoseCorrected: dose, decayFactor: 1)
    }
}

private func expectAll(_ found: [Double?], _ expected: Double, _ location: SourceLocation = #_sourceLocation) {
    for value in found {
        #expect(value.map { abs($0 / expected - 1) < 1e-5 } == true, "\(String(describing: value)) for \(expected)", sourceLocation: location)
    }
}

@Suite struct SUVDecayReferenceTests {
    private static let nuclides = [Nuclide.f18, .ga68]
    /// Ten in the morning, and eight beds of two and a half minutes.
    private static let ten = 600.0, beds = (0..<8).map { 600 + 2.5 * Double($0) }

    @Test(arguments: nuclides) private func everyBedHasOneSUV(_ nuclide: Nuclide) throws {
        let images = try Self.beds.map { try image(nuclide, series: Self.ten, acquired: $0, injected: 540) }
        expectAll(suvs(images), nuclide.suv(after: 60))
        // In any order, and without the first beds.
        for order in [Array(images.reversed()), Array(images[3...] + images[..<3]), Array(images[5...])] {
            expectAll(suvs(order), nuclide.suv(after: 60))
        }
        #expect(SUVDecayReference.references(for: images, parse: parse).allSatisfy { $0?.source == "SeriesTime" && $0?.contradictsDecayFactor == false })
    }

    /// A derived series can carry the time it was made.
    @Test(arguments: nuclides) private func aSeriesTimeAfterTheAcquisitionsIsNotTheReference(_ nuclide: Nuclide) throws {
        let images = try Self.beds.reversed().map { try image(nuclide, series: 700, acquired: $0, injected: 540) }
        expectAll(suvs(images), nuclide.suv(after: 60))
        #expect(SUVDecayReference.references(for: images, parse: parse).allSatisfy { $0?.source == "AcquisitionTime" && $0?.dateTime == "20260105100000" })
        // The same without a Series Time.
        expectAll(suvs(try Self.beds.map { try image(nuclide, series: nil, acquired: $0, injected: 540) }), nuclide.suv(after: 60))
    }

    /// Beds from 23:55 to 0:12: the injection of 22:55 is of the first day for all.
    @Test(arguments: nuclides, [1435.0, 1500.0]) private func aSeriesMayPassMidnight(_ nuclide: Nuclide, seriesTime: Double) throws {
        let images = try (0..<8).map { try image(nuclide, series: seriesTime, acquired: 1435 + 2.5 * Double($0), injected: 1375) }
        #expect(images.last?.acquisitionDateTime == "20260106001230")
        expectAll(suvs(images), nuclide.suv(after: 60))
    }

    /// Midnight between the injection and the reference: the day of the
    /// reference is not that of the injection.
    @Test(arguments: nuclides) private func theInjectionMayBeOnTheOtherSideOfMidnight(_ nuclide: Nuclide) throws {
        let late = try (0..<8).map { try image(nuclide, series: 1470, acquired: 1470 + 2.5 * Double($0), injected: 1410) }
        expectAll(suvs(late), nuclide.suv(after: 60))
        // Injected three minutes after the Series Time, in frames that do not state how long they are: no SUV, as at
        // any other hour, and not that of a day of decay.
        for start in [1438.0, 600] {
            #expect(suvs(try (0..<8).map { try image(nuclide, series: start, acquired: start + 4 + 2.5 * Double($0), injected: start + 3) }).allSatisfy { $0 == nil })
        }
        // A long uptake, or a wrong clock, stays on the day of the reference.
        expectAll(suvs([try image(nuclide, series: 1260, acquired: 1260, injected: 480)]), nuclide.suv(after: 780))
        #expect(suvs([try image(nuclide, series: 600, acquired: 600, injected: 1020)]) == [nil])
    }

    /// Frames up to an hour after the first, in the phases of one viewer.
    @Test(arguments: nuclides) private func everyFrameOfADynamicSeriesHasOneSUV(_ nuclide: Nuclide) throws {
        let frames = [0, 0.5, 1, 2, 5, 10, 30, 60].map { Self.ten + $0 }
        expectAll(suvs(try frames.map { try image(nuclide, series: Self.ten, acquired: $0, injected: 599) }), nuclide.suv(after: 1))
    }

    /// The seconds of a dynamic series: when each frame starts and how long it is.
    private static let dynamicFrames: [(start: Double, duration: Double)] = [
        (0, 10), (10, 10), (20, 10), (30, 10), (40, 20), (60, 60), (120, 60), (180, 120), (300, 300)]

    /// The dynamic series that starts at `start`, injected `delay` seconds later; `timed` says which frames state a duration.
    private static func dynamic(_ nuclide: Nuclide, start: Double = ten, delay: Double, correction: String = "START",
                                timed: (Int) -> Bool = { _ in true }) throws -> [SUVParameters] {
        try dynamicFrames.enumerated().map { index, frame in
            try image(nuclide, series: start, acquired: start + frame.start / 60, injected: start + delay / 60, correction: correction,
                      extra: timed(index) ? ["0018,1242": NSNumber(value: frame.duration * 1000)] : [:])
        }
    }

    /// The injection of a dynamic series comes as it starts, or during it. Its pixels are corrected to the start all
    /// the same, when there would have been more of the dose. Also across midnight.
    @Test(arguments: [Nuclide.f18, .rb82, .o15], [ten, 1439.75]) private func aDynamicSeriesMayBeInjectedDuringIt(_ nuclide: Nuclide, start: Double) throws {
        for delay in [0.0, 30, 599, 600] {
            let images = try Self.dynamic(nuclide, start: start, delay: delay)
            expectAll(suvs(images), nuclide.suv(after: -delay / 60))
            expectAll(suvs(images.reversed()), nuclide.suv(after: -delay / 60))
        }
        expectAll(suvs(try Self.dynamic(nuclide, start: start, delay: 0)), 5000 * 70 * 1000 / nuclide.dose)
        // Before it, as in a series that does not say how long its frames are; ADMIN never depends on it.
        expectAll(suvs(try Self.dynamic(nuclide, start: start, delay: -60)), nuclide.suv(after: 1))
        #expect(try suvs(Self.dynamic(nuclide, start: start, delay: -60)) == suvs(Self.dynamic(nuclide, start: start, delay: -60) { _ in false }))
        expectAll(suvs(try Self.dynamic(nuclide, start: start, delay: 30, correction: "ADMIN")), nuclide.suv(after: 0))
    }

    @Test func anInjectionAfterTheLastFrameOrWithoutItsEndHasNoSUV() throws {
        #expect(suvs(try Self.dynamic(.f18, delay: 601)).allSatisfy { $0 == nil })
        // The last frame does not say how long it is, or no frame does; the others may not.
        let last = Self.dynamicFrames.count - 1
        for delay in [0.0, 30] {
            #expect(suvs(try Self.dynamic(.f18, delay: delay) { $0 != last }).allSatisfy { $0 == nil })
            #expect(suvs(try Self.dynamic(.f18, delay: delay) { _ in false }).allSatisfy { $0 == nil })
            expectAll(suvs(try Self.dynamic(.f18, delay: delay) { $0 == last }), Nuclide.f18.suv(after: -delay / 60))
        }
        #expect(SUVDecayReference.references(for: try Self.dynamic(.f18, delay: 0), parse: parse)[0]?.acquisitionEnd == parse("20260105101000"))
    }

    @Test func eachSeriesHasItsOwnReference() throws {
        let early = try Self.beds.map { try image(series: Self.ten, acquired: $0, injected: 540) }
        let late = try Self.beds.map { try image(series: 660, acquired: $0 + 60, injected: 540, uid: "1.2.4") }
        let found = suvs(zip(early, late).flatMap { [$0, $1] })
        expectAll(stride(from: 0, to: 16, by: 2).map { found[$0] }, Nuclide.f18.suv(after: 60))
        expectAll(stride(from: 1, to: 16, by: 2).map { found[$0] }, Nuclide.f18.suv(after: 120))
    }

    @Test func onlyStartImagesWithAnAcquisitionHaveAReference() throws {
        let administered = try Self.beds.map { try image(series: Self.ten, acquired: $0, injected: 540, correction: "ADMIN") }
        #expect(SUVDecayReference.references(for: administered, parse: parse).allSatisfy { $0 == nil })
        expectAll(suvs(administered), Nuclide.f18.suv(after: 0))
        var unknown = try image(series: Self.ten, acquired: 600, injected: 540)
        unknown.acquisitionDateTime = nil
        #expect(suvs([unknown]) == [nil])
        // One image is worth what it was: its acquisition is that of its series.
        expectAll(suvs([try image(series: Self.ten, acquired: 600, injected: 540)]), Nuclide.f18.suv(after: 60))
    }

    /// Preferences > PET: what it names is the reference unless it is later than the first acquisition.
    @Test func thePreferenceChoosesTheReference() throws {
        func reference(_ field: Int, content: Double = 601, study: Double = 595) throws -> SUVDecayReference? {
            let extra: [String: Any] = ["ContentDate": FakeDate(date: clock(content).day), "ContentTime": FakeDate(time: clock(content).time),
                                        "StudyDate": FakeDate(date: clock(study).day), "StudyTime": FakeDate(time: clock(study).time)]
            let images = try Self.beds.map { try image(series: 598, acquired: $0, injected: 540, field: field, extra: extra) }
            let found = SUVDecayReference.references(for: images, parse: parse)
            #expect(found.allSatisfy { $0 == found[0] })
            return found[0]
        }
        #expect(try reference(0)?.dateTime == "20260105095800")
        #expect(try reference(1)?.dateTime == "20260105100000")
        #expect(try reference(1)?.source == "AcquisitionTime")
        #expect(try reference(2)?.source == "AcquisitionTime")
        #expect(try reference(2, content: 599)?.dateTime == "20260105095900")
        #expect(try reference(3)?.dateTime == "20260105095500" && reference(3)?.source == "StudyTime")
        #expect(try reference(3, study: 800)?.source == "AcquisitionTime")
    }

    /// Acquisition DateTime can be the only value with an offset: the Series
    /// Time beside it is of the same clock, not of this computer's.
    @Test func theTimesOfAnImageShareOneClock() throws {
        let images = try Self.beds.map {
            try image(series: Self.ten, acquired: $0, injected: 540, extra: ["0008,002A": FakeDateTime(clock($0).day + clock($0).time + "-0300")])
        }
        let reference = try #require(SUVDecayReference.references(for: images.reversed(), parse: parse)[0])
        #expect(reference.source == "SeriesTime" && reference.date == parse("20260105130000+0000"))
        let zoned = try image(series: Self.ten, acquired: 600, injected: 540, extra: ["0008,0201": "-0300"])
        #expect(SUVDecayReference.references(for: [zoned], parse: parse)[0]?.date == reference.date)
        #expect(zoned.injectionTimeOfDay == "090000-0300")
    }

    /// The factor takes a bed to the reference from some moment of its frame.
    @Test func aDecayFactorOfAnotherReferenceIsReported() throws {
        func contradicts(series: Double = 600, seconds: Double? = 150, _ minutes: (Double) -> Double) throws -> Bool {
            let images = try Self.beds.map { bed in
                var extra: [String: Any] = ["0054,1321": NSNumber(value: exp2(minutes(bed) * 60 / Nuclide.f18.halflife))]
                if let seconds { extra["0018,1242"] = NSNumber(value: seconds * 1000) }
                return try image(series: series, acquired: bed, injected: 540, extra: extra)
            }
            return try #require(SUVDecayReference.references(for: images, parse: parse)[0]).contradictsDecayFactor
        }
        for moment in [0, 1.25, 2.5] {
            #expect(try !contradicts { $0 - 600 + moment })
            #expect(try !contradicts(seconds: nil) { $0 - 600 + moment })
        }
        // Each bed corrected to its own start; the whole series to the injection; to a first bed that is not here.
        #expect(try contradicts { _ in 1.25 })
        #expect(try contradicts { $0 - 540 })
        #expect(try contradicts(series: 700) { $0 - 590 })
        #expect(try image(series: 600, acquired: 600, injected: 540).statedDecayFactor == 0)
    }
}
