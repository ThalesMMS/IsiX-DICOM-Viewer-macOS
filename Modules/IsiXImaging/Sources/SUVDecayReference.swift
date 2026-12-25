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

/// The instant the images of a PET series with Decay Correction START were
/// corrected to, and where it was read.
///
/// PS3.3 C.8.9.1 corrects every image of the series to one event, the start of
/// the acquisition, while each bed position or dynamic frame has an acquisition
/// time of its own. The dose of every image decays to that one instant: decayed
/// to the image's own acquisition, it would lose again what the pixels already
/// had back, and the SUV would grow from bed to bed.
public struct SUVDecayReference: Equatable, Sendable {
    /// The instant as a DICOM date-time, with its UTC offset if it has one.
    public let dateTime: String
    /// In seconds, not as a Date: DCMPix stores this structure, and a field of
    /// a type of another library's layout would leave the layout of the class,
    /// whose fields legacy plugins read, to be settled at run time.
    private let secondsSinceReferenceDate: TimeInterval
    public var date: Date { Date(timeIntervalSinceReferenceDate: secondsSinceReferenceDate) }
    private let endSinceReferenceDate: TimeInterval?
    /// When the last frame of the series ended; nil when that frame does not
    /// state its duration.
    public var acquisitionEnd: Date? { endSinceReferenceDate.map { Date(timeIntervalSinceReferenceDate: $0) } }
    /// The end for `injection`, nil when the series had not started by then.
    /// Such an injection is not of a dynamic series: with another acquisition
    /// time given in place of `date`, it still cannot come after that one.
    public func acquisitionEnd(for injection: Date?) -> Date? {
        injection.map { !($0 < date) } == true ? acquisitionEnd : nil
    }
    /// The name of the attribute it was read from.
    public let source: String
    /// Whether an image of the series states a Decay Factor (0054,1321) that
    /// was not counted from this instant.
    public let contradictsDecayFactor: Bool

    /// The reference of each of `images`, which are all the images at hand of
    /// one or more series, in any order: one for the START images of a Series
    /// Instance UID, nil for an image of another correction or without an
    /// acquisition time. `parse` reads a DICOM date-time.
    ///
    /// The time chosen in the preferences (Series Time, unless changed) is the
    /// reference if it is not later than the first acquisition: it also stands
    /// when the first bed was not loaded. A derived series can have the time
    /// it was created instead; the first acquisition is the reference then.
    public static func references(for images: [SUVParameters], parse: (String) -> Date?) -> [SUVDecayReference?] {
        var read: [String: Date?] = [:]
        func instant(_ text: String?, _ source: String?) -> Instant? {
            guard let text else { return nil }
            let date = read[text] ?? parse(text)
            read.updateValue(date, forKey: text)
            return date.map { Instant(date: $0, text: text, source: source ?? "") }
        }

        var references = [SUVDecayReference?](repeating: nil, count: images.count)
        let start = images.indices.filter { images[$0].decayCorrection == "START" }
        for series in Dictionary(grouping: start, by: { images[$0].seriesInstanceUID }).values {
            let acquired = series.compactMap { index in
                instant(images[index].acquisitionDateTime, images[index].acquisitionSource).map { (index: index, instant: $0) }
            }
            guard let first = acquired.map(\.instant).min(), let last = acquired.map(\.instant.date).max() else { continue }
            let ends = acquired.compactMap { image in
                images[image.index].frameDuration.map { (start: image.instant.date, end: image.instant.date + $0) }
            }
            let end = ends.contains { $0.start == last } ? ends.map(\.end).max() : nil
            let preferred = series.compactMap { instant(images[$0].referenceDateTime, images[$0].referenceSource) }.min()
            let chosen = preferred.flatMap { !($0.date > first.date) ? $0 : nil } ?? first
            let reference = SUVDecayReference(
                dateTime: chosen.text, secondsSinceReferenceDate: chosen.date.timeIntervalSinceReferenceDate,
                endSinceReferenceDate: end?.timeIntervalSinceReferenceDate, source: chosen.source,
                contradictsDecayFactor: acquired.contains {
                    !images[$0.index].decayFactorAgrees(acquired: $0.instant.date, reference: chosen.date)
                })
            for image in acquired { references[image.index] = reference }
        }
        return references
    }

    /// A time read from an image. Two texts of one instant are ordered too, so
    /// that the choice does not depend on the order of the images.
    private struct Instant: Comparable {
        let date: Date, text: String, source: String

        static func < (a: Instant, b: Instant) -> Bool {
            (a.date, a.text, a.source) < (b.date, b.text, b.source)
        }
    }
}

extension SUVParameters {
    /// The injection when the object gives only its time of day: on the day of
    /// the reference, which for an image acquired after midnight is not its
    /// own, or on the day before or after when that one is within six hours of
    /// the reference, with midnight between them. Taken on the wrong side of
    /// midnight, the dose would decay for a day more. Nil when the object
    /// gives the date as well.
    public func injection(for reference: SUVDecayReference, parse: (String) -> Date?) -> Date? {
        let style = Date.ISO8601FormatStyle().year().month().day().dateSeparator(.omitted)
        guard let injectionTimeOfDay, let day = try? Date(String(reference.dateTime.prefix(8)), strategy: style) else { return nil }
        func injected(_ days: Double) -> Date? { parse(day.addingTimeInterval(days * 86400).formatted(style) + injectionTimeOfDay) }
        for days in [0.0, -1, 1] {
            if let date = injected(days), abs(date.timeIntervalSince(reference.date)) <= 6 * 3600 { return date }
        }
        return injected(0)
    }

    /// Whether the Decay Factor the image states takes it to `reference`. It
    /// is the decay up to a moment within the frame, which scanners choose
    /// differently, so any moment of the frame agrees; a frame of unknown
    /// duration is given ten minutes. The margin is for rounded times.
    fileprivate func decayFactorAgrees(acquired: Date, reference: Date) -> Bool {
        guard statedDecayFactor > 0, halflife > 0 else { return true }
        let elapsed = acquired.timeIntervalSince(reference), rate = log(2) / Double(halflife)
        let atStart = exp(rate * (elapsed - 5)), atEnd = exp(rate * (elapsed + (frameDuration ?? 600) + 5))
        return Double(statedDecayFactor) >= atStart * 0.99 && Double(statedDecayFactor) <= atEnd * 1.01
    }
}
