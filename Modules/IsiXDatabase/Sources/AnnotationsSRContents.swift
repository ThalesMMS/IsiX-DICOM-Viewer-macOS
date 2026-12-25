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

/// What the annotations SR of a study says, as the property list it holds: the
/// comments, the state and the albums of the study, and the comments, the state
/// and the key images of its series.
public enum AnnotationsSRContents {
    public typealias Contents = [String: Any]

    /// What the edit that wrote the SR changed, in the form of the whole, beside
    /// it: a client of a shared database works on a copy of the index, and the
    /// rest of what its SR says can be older than what the server has. Earlier
    /// versions ignore it and take the whole SR.
    public static let changesKey = "changes"

    static let studyKey = "studyInstanceUID", stateKey = "stateText", albumsKey = "albums", seriesKey = "series"
    static let imagesKey = "images", imageKey = "sopInstanceUID", markKey = "isKeyImage"
    static let seriesKeys = ["seriesInstanceUID", "seriesDICOMUID"]
    static let commentKeys = ["comment", "comment2", "comment3", "comment4"]

    // MARK: What changed

    /// What `current` says that `former` did not: the comments and the states
    /// that differ, the albums the study came into, and the images marked or no
    /// longer marked. A comment and a mark that are gone are there, empty and 0;
    /// an album the study left cannot be said, and is not.
    public static func changes(from former: Contents, to current: Contents) -> Contents {
        var changes = changedFields(from: former, to: current)
        let albums = former[albumsKey] as? [String] ?? []
        let joined = (current[albumsKey] as? [String] ?? []).filter { !albums.contains($0) }
        if !joined.isEmpty { changes[albumsKey] = joined }

        let formerMarks = marks(in: former), currentMarks = marks(in: current)
        let formerSeries = series(of: former), currentSeries = series(of: current)
        var changed: [Contents] = []
        for one in currentSeries + formerSeries.filter({ former in !currentSeries.contains { isSame($0, former) } }) {
            let before = formerSeries.first { isSame($0, one) } ?? [:], now = currentSeries.first { isSame($0, one) } ?? [:]
            var fields = changedFields(from: before, to: now)
            let entries = images(of: now).filter { image in Image(image).map { (formerMarks[$0] ?? false) != isMarked(image) } ?? false }
                + unlisted(images(of: before).filter(isMarked), in: currentMarks)
            if !entries.isEmpty { fields[imagesKey] = entries }
            if !fields.isEmpty { changed.append(identified(fields, as: one)) }
        }
        if !changed.isEmpty { changes[seriesKey] = changed }
        changes[studyKey] = current[studyKey]
        return changes
    }

    /// Whether `changes` says nothing but its study.
    public static func isEmpty(_ changes: Contents) -> Bool {
        changes.keys.allSatisfy { $0 == studyKey }
    }

    /// Whether two SRs say the same, whatever the order of their series and
    /// images and what the edit that wrote each changed.
    public static func isSame(_ contents: Contents, as other: Contents) -> Bool {
        func unordered(_ contents: Contents) -> NSDictionary {
            var plain = contents
            plain[changesKey] = nil
            plain[seriesKey] = NSSet(array: series(of: contents).map { one in
                var one = one
                one[imagesKey] = NSSet(array: images(of: one))
                return one
            })
            return plain as NSDictionary
        }
        return unordered(contents).isEqual(unordered(other))
    }

    private static func changedFields(from former: Contents, to current: Contents) -> Contents {
        var changed: Contents = [:]
        for key in commentKeys where text(former[key]) != text(current[key]) { changed[key] = text(current[key]) }
        let state = (current[stateKey] as? NSNumber)?.int32Value ?? 0
        if state != (former[stateKey] as? NSNumber)?.int32Value ?? 0 { changed[stateKey] = NSNumber(value: state) }
        return changed
    }

    // MARK: Reading the property list

    /// An image an entry names: a frame of a multiframe object by its number too.
    struct Image: Hashable {
        let uid: String
        let frame: Int?

        init?(_ entry: Contents) {
            guard let uid = entry[imageKey] as? String else { return nil }
            self.uid = uid
            frame = (entry[KeyImageAnnotation.frameKey] as? NSNumber)?.intValue
        }
    }

    static func text(_ value: Any?) -> String { value as? String ?? "" }
    static func series(of contents: Contents) -> [Contents] { contents[seriesKey] as? [Contents] ?? [] }
    static func images(of series: Contents) -> [Contents] { series[imagesKey] as? [Contents] ?? [] }
    static func isMarked(_ entry: Contents) -> Bool { (entry[markKey] as? NSNumber)?.boolValue ?? false }

    static func isSame(_ series: Contents, _ other: Contents) -> Bool {
        seriesKeys.allSatisfy { series[$0] as? String == other[$0] as? String }
    }

    /// `fields` as those of the series `series` names.
    static func identified(_ fields: Contents, as series: Contents) -> Contents {
        fields.merging(series.filter { seriesKeys.contains($0.key) }) { $1 }
    }

    /// Every image `contents` lists, whatever its series, which a merge or a
    /// split can change, and whether it is marked: in one of them when it is in
    /// several.
    static func marks(in contents: Contents) -> [Image: Bool] {
        var marks: [Image: Bool] = [:]
        for image in series(of: contents).flatMap(images) {
            if let key = Image(image) { marks[key] = marks[key] == true || isMarked(image) }
        }
        return marks
    }

    /// Those of `entries` that `marks` does not list, each said to be `marked`. An
    /// entry of an earlier version names a multiframe object without the frame,
    /// which is not known: it is not said of the frames listed.
    static func unlisted(_ entries: [Contents], in marks: [Image: Bool], as marked: Bool = false) -> [Contents] {
        entries.filter { entry in
            guard let image = Image(entry) else { return false }
            return image.frame == nil ? !marks.keys.contains { $0.uid == image.uid } : marks[image] == nil
        }.map { $0.merging([markKey: NSNumber(value: marked)]) { $1 } }
    }
}
