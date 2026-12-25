//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.
import CryptoKit
import Foundation
import Synchronization

/// What a retrieve left out once it ended, of what the node listed: read from
/// an inventory whose listing was confirmed.
public struct RetrieveShortfall: Equatable, Sendable {
    public var study: String
    /// The series retrieved; empty when the whole study was.
    public var series: String
    /// The instances the retrieve was to leave here: what the node listed,
    /// less the series its rules leave out and what it cannot send.
    public var expected: Int
    /// Those that are not here, by series.
    public var missing: [String: [String]]

    public init(study: String, series: String, expected: Int, missing: [String: [String]]) {
        self.study = study
        self.series = series
        self.expected = expected
        self.missing = missing.filter { !$0.value.isEmpty }
    }
}

/// A study a retrieve left incomplete: for each node, what it listed and did
/// not arrive. Only what a retrieve did not bring is in it, so an image the user
/// deletes later never is.
public struct IncompleteStudy: Codable, Equatable, Sendable {
    /// The last retrieve of the study, or of one of its series, from a node.
    public struct Retrieve: Codable, Equatable, Sendable {
        /// The node, as the retrieve inventories name it.
        public var endpoint: String
        /// The series retrieved; empty when the whole study was.
        public var series: String
        public var expected: Int
        public var missing: [String: [String]]
        /// The user dismissed the mark: it comes back only when another
        /// retrieve leaves out something else.
        public var dismissed: Bool?

        var instances: Set<String> { Set(missing.values.joined()) }
    }

    /// What the mark says.
    public struct Mark: Equatable, Sendable {
        /// How many of the `expected` instances are here.
        public var here: Int
        public var expected: Int
        /// The instances that are not, by series.
        public var missing: [String: Set<String>]
        /// Whether `expected` is of the whole study, or only of series that
        /// were retrieved by themselves.
        public var ofWholeStudy: Bool

        public var missingCount: Int { missing.values.reduce(0) { $0 + $1.count } }

        /// The mark of a study that holds `images`. A series retrieved by itself
        /// tells nothing of the others of its study: the images of those are here,
        /// and only what the series misses adds to them.
        public func counting(imagesOfStudy images: @autoclosure () -> Int) -> Mark {
            guard !ofWholeStudy else { return self }
            var mark = self
            mark.here = max(images(), here)
            mark.expected = mark.here + missingCount
            return mark
        }

        /// How many instances are missing from a selection of the study: all of
        /// them when it is the whole study, those of its `series` otherwise.
        public func missingCount(ofSeries series: Set<String>, wholeStudy: Bool) -> Int {
            wholeStudy ? missingCount : missing.reduce(0) { series.contains($1.key) ? $0 + $1.value.count : $0 }
        }
    }

    var version = 1
    public var study: String
    public var retrieves: [Retrieve]

    init(study: String, retrieves: [Retrieve] = []) {
        self.study = study
        self.retrieves = retrieves
    }

    /// The retrieves the mark stands for: those not dismissed.
    public var shown: [Retrieve] { retrieves.filter { $0.dismissed != true } }

    /// Nil when nothing is missing, or the user dismissed it.
    public var mark: Mark? {
        let shown = self.shown
        var missing: [String: Set<String>] = [:]
        for retrieve in shown {
            for (series, uids) in retrieve.missing { missing[series, default: []].formUnion(uids) }
        }
        guard missing.contains(where: { !$0.value.isEmpty }) else { return nil }
        // Series retrieved by themselves add up; two nodes, or a series of a
        // study retrieved whole, list the same instances.
        let whole = shown.filter(\.series.isEmpty).map(\.expected).max()
        let expected = whole ?? Dictionary(shown.map { ($0.series, $0.expected) }, uniquingKeysWith: max).values.reduce(0, +)
        var mark = Mark(here: 0, expected: expected, missing: missing, ofWholeStudy: whole != nil)
        mark.here = max(expected - mark.missingCount, 0)
        return mark
    }

    /// Takes the end of a retrieve from `endpoint`.
    mutating func record(_ shortfall: RetrieveShortfall, endpoint: String) {
        if shortfall.missing.isEmpty {
            // Complete: whatever another retrieve left out of the same is here,
            // or the study is whole without it.
            if shortfall.series.isEmpty {
                retrieves = []
            } else {
                for index in retrieves.indices { retrieves[index].missing[shortfall.series] = nil }
            }
        } else if !shortfall.series.isEmpty,
                  let whole = retrieves.firstIndex(where: { $0.endpoint == endpoint && $0.series.isEmpty }) {
            // One series of a study this node was asked for whole.
            let before = retrieves[whole].instances
            retrieves[whole].missing[shortfall.series] = shortfall.missing.values.flatMap { $0 }.sorted()
            if !retrieves[whole].instances.isSubset(of: before) { retrieves[whole].dismissed = nil }
        } else {
            var next = Retrieve(endpoint: endpoint, series: shortfall.series, expected: shortfall.expected,
                                missing: shortfall.missing.mapValues { $0.sorted() })
            let replaced = retrieves.filter { $0.endpoint == endpoint && (shortfall.series.isEmpty || $0.series == shortfall.series) }
            let dismissed = replaced.filter { $0.dismissed == true }.reduce(into: Set<String>()) { $0.formUnion($1.instances) }
            if next.instances.isSubset(of: dismissed) { next.dismissed = true }
            retrieves.removeAll { replaced.contains($0) }
            retrieves.append(next)
        }
        retrieves.removeAll { $0.instances.isEmpty }
    }

    /// Instances that are here now, by whatever way they came.
    mutating func arrived(_ uids: Set<String>) {
        for index in retrieves.indices {
            retrieves[index].missing = retrieves[index].missing.mapValues { $0.filter { !uids.contains($0) } }.filter { !$0.value.isEmpty }
        }
        retrieves.removeAll { $0.missing.isEmpty }
    }

    mutating func dismiss() {
        for index in retrieves.indices { retrieves[index].dismissed = true }
    }
}

/// The incomplete studies of each database, one file per study in
/// RetrieveManifests/IncompleteStudies of its folder: a manifest is named after
/// its node, study and series, and who knows only the study cannot find it.
public final class IncompleteStudyStore: Sendable {
    /// Posted, on the thread that changed it, when a study's file changes; the
    /// object is the Study Instance UID and "database" the database folder.
    public static let didChangeNotification = Notification.Name("IsiXIncompleteStudyDidChange")

    private let access = Mutex(())

    public init() {}

    static func folder(database: String) -> URL {
        URL(fileURLWithPath: database, isDirectory: true)
            .appendingPathComponent("RetrieveManifests", isDirectory: true)
            .appendingPathComponent("IncompleteStudies", isDirectory: true)
    }

    static func file(study: String, database: String) -> URL {
        let name = SHA256.hash(data: Data(study.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder(database: database).appendingPathComponent(name + ".json")
    }

    private static func read(_ url: URL) -> IncompleteStudy? {
        guard let data = try? Data(contentsOf: url), let study = try? JSONDecoder().decode(IncompleteStudy.self, from: data),
              study.version == 1 else { return nil }
        return study
    }

    /// Changes the study's file, removed once nothing is missing. Returns
    /// whether it changed.
    @discardableResult
    private func change(_ study: String, database: String, _ body: (inout IncompleteStudy) -> Void) -> Bool {
        guard !study.isEmpty, !database.isEmpty else { return false }
        let changed = access.withLock { _ -> Bool in
            let url = Self.file(study: study, database: database)
            let before = Self.read(url).flatMap { $0.study == study ? $0 : nil }
            var after = before ?? IncompleteStudy(study: study)
            body(&after)
            guard after != before ?? IncompleteStudy(study: study) else { return false }
            do {
                if after.retrieves.isEmpty {
                    try FileManager.default.removeItem(at: url)
                } else {
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try JSONEncoder().encode(after).write(to: url, options: .atomic)
                }
                return true
            } catch {
                NSLog("The record of what a retrieve left out could not be written: %@", (error as NSError).domain + " \((error as NSError).code)")
                return false
            }
        }
        if changed { NotificationCenter.default.post(name: Self.didChangeNotification, object: study, userInfo: ["database": database]) }
        return changed
    }

    /// How a retrieve from `endpoint` ended.
    public func record(_ shortfall: RetrieveShortfall, endpoint: String, database: String) {
        change(shortfall.study, database: database) { $0.record(shortfall, endpoint: endpoint) }
    }

    /// `uids` of the study are in the database.
    @discardableResult
    public func arrived(_ uids: Set<String>, study: String, database: String) -> Bool {
        change(study, database: database) { $0.arrived(uids) }
    }

    /// The user does not want the study marked.
    public func dismiss(study: String, database: String) {
        change(study, database: database) { $0.dismiss() }
    }

    /// The study was deleted.
    public func forget(study: String, database: String) {
        change(study, database: database) { $0.retrieves = [] }
    }

    public func study(_ study: String, database: String) -> IncompleteStudy? {
        guard !study.isEmpty, !database.isEmpty else { return nil }
        return access.withLock { _ in Self.read(Self.file(study: study, database: database)).flatMap { $0.study == study ? $0 : nil } }
    }

    /// Every incomplete study of a database, the dismissed ones included.
    public func studies(database: String) -> [IncompleteStudy] {
        guard !database.isEmpty else { return [] }
        return access.withLock { _ in
            let files = (try? FileManager.default.contentsOfDirectory(at: Self.folder(database: database), includingPropertiesForKeys: nil)) ?? []
            return files.filter { $0.pathExtension == "json" }.compactMap(Self.read)
        }
    }
}
