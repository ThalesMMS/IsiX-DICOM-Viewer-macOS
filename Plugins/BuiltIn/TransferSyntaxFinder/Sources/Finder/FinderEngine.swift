import Foundation
import CryptoKit

struct MatchedFile {
    let url: URL
    let stamp: FileStamp
    let meta: FileMeta
    let ownedByDatabase: Bool
}
struct StudyResult {
    let uid: String
    let patient: String
    let patientID: String
    let description: String
    let date: Date?
    var modalities: Set<String>
    var syntaxes: Set<String> = []
    var files: [MatchedFile]
    /// Files read in this study; in a sampled scan, one per series.
    var inspected = 0
}
struct ScanReport {
    let criteria: ScanCriteria
    var studies: [StudyResult] = []
    var scanned = 0
    var unreadable = 0
    var duplicates = 0
    var examples: [String] = []
    var cancelled = false
    init(criteria: ScanCriteria) { self.criteria = criteria }
    var matchCount: Int { studies.reduce(0) { $0 + $1.files.count } }
    var summary: String {
        (criteria.sampled ? L10n.string("report.sample") + " · " : "")
            + L10n.format("report.summary", studies.count, matchCount, scanned, unreadable, duplicates)
            + (cancelled ? " · " + L10n.string("report.partial") : "")
    }
}

enum FinderEngine {
    static func scan(session: FinderSession, criteria: ScanCriteria, token: CancellationToken,
                     progress: @escaping (String) -> Void) throws -> ScanReport {
        var result = ScanReport(criteria: criteria)
        var grouped: [String: StudyResult] = [:]
        var inspected: [String: Int] = [:]
        var seen = Set<String>()
        var lastUpdate = Date.distantPast
        try session.enumerateImages(sampled: criteria.sampled, visitor: { row in
            guard !token.isCancelled else { return }
            let path = row["path"] as? String ?? ""
            let studyUID = row["studyUID"] as? String ?? ""
            let key = studyUID.isEmpty ? path : studyUID
            do {
                guard path.hasPrefix("/") else { throw FinderError.message(L10n.string("error.noLocalPath")) }
                let url = URL(fileURLWithPath: path)
                let before = try FileStamp.read(url)
                guard seen.insert(before.identity).inserted else { result.duplicates += 1; return }
                result.scanned += 1
                inspected[key, default: 0] += 1
                let meta = try DICOMReader.meta(at: url)
                guard before == (try FileStamp.read(url)) else { throw FinderError.message(L10n.string("error.changedDuringSearch")) }
                if criteria.matches(meta.transferSyntaxUID) {
                    if grouped[key] == nil { grouped[key] = StudyResult(uid: studyUID, patient: row["patient"] as? String ?? "",
                        patientID: row["patientID"] as? String ?? "", description: row["description"] as? String ?? "",
                        date: row["date"] as? Date, modalities: [], files: []) }
                    grouped[key]?.modalities.insert(row["modality"] as? String ?? "")
                    grouped[key]?.syntaxes.insert(meta.transferSyntaxUID)
                    grouped[key]?.files.append(MatchedFile(url: url, stamp: before, meta: meta,
                        ownedByDatabase: (row["owned"] as? NSNumber)?.boolValue ?? false))
                }
            } catch {
                result.unreadable += 1
                if result.examples.count < 20 { result.examples.append("\(URL(fileURLWithPath: path).lastPathComponent): \(error.localizedDescription)") }
            }
            if Date().timeIntervalSince(lastUpdate) > 0.25 {
                lastUpdate = Date()
                progress(L10n.format("report.progress", result.scanned, grouped.count, result.unreadable))
            }
        }, cancelled: { token.isCancelled })
        for key in grouped.keys { grouped[key]?.inspected = inspected[key] ?? 0 }
        result.studies = grouped.values.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        result.cancelled = token.isCancelled
        return result
    }
}

enum PublicationMode { case export, replace }
struct JobOptions {
    let mode: PublicationMode
    let destination: URL
    let allowLossyExport: Bool
    /// Replace mode only. false = the user waived the backup: originals cannot be restored.
    let keepBackup: Bool
    let databaseRoot: URL
    let databaseBase: URL
}
struct JobReport {
    let directory: URL
    var published = 0
    var unchanged = 0
    var failed = 0
    var cancelled = false
    var firstError: String?
    var summary: String {
        L10n.format("job.summary", published, unchanged, failed) + (cancelled ? " · " + L10n.string("job.cancelled") : "")
            + "\n" + L10n.format("job.folder", directory.path)
    }
}

/// Batched conversion. Originals are NEVER given to the host codec.
/// Like DicomDatabase.processFilesAtPaths, each codec stage hands a whole batch to the host's
/// Decompress helper in parallel chunks; every file is still validated and journaled on its own.
final class CompressionJob {
    private final class Item {
        let file: MatchedFile
        let id = UUID().uuidString
        let area: URL
        let entryURL: URL
        var entry: [String: Any] = [:]
        var failure: Error?
        var unchanged = false
        var needsDecode = false
        var source: URL!
        var originalHash = ""
        var encodedHash = ""
        var originalPixels: DICOMReader.PixelInfo!
        var plan: CompressionPolicy!
        var outputMeta: FileMeta!
        var equalPixels = false
        var active: Bool { failure == nil && !unchanged }
        var pristine: URL { area.appendingPathComponent("original.dcm") }
        var encoded: URL { area.appendingPathComponent("encoded.dcm") }
        var decodedResult: URL { area.appendingPathComponent("decoded-result.dcm") }
        init(file: MatchedFile, work: URL, records: URL) {
            self.file = file
            area = work.appendingPathComponent(id, isDirectory: true)
            entryURL = records.appendingPathComponent(id + ".json")
        }
    }
    /// Little-endian native sources are already decoded: skip the first helper pass.
    private static let decodedSyntaxes: Set<String> = ["1.2.840.10008.1.2", "1.2.840.10008.1.2.1"]
    private let fm = FileManager.default
    private let options: JobOptions
    private let token: CancellationToken
    private let codec: FinderCodec
    private let workers = max(ProcessInfo.processInfo.activeProcessorCount - 1, 1)
    init(options: JobOptions, codec: FinderCodec, token: CancellationToken) { self.options = options; self.codec = codec; self.token = token }

    private func sha256(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
        var hash = SHA256()
        while let chunk = try file.read(upToCount: 1_048_576), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    private func record(_ value: [String: Any], at url: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try SafeFiles.sync(url); try SafeFiles.sync(url.deletingLastPathComponent())
    }
    private func policy(_ source: DICOMReader.PixelInfo) throws -> CompressionPolicy {
        let rows = source.integer(0x00280010), columns = source.integer(0x00280011)
        guard rows > 0, columns > 0 else { throw FinderError.message(L10n.string("error.noImageSize")) }
        let setting = try codec.policy(modality: source.string(0x00080060), resolution: Int32(min(rows, columns)))
        return CompressionPolicy(codec: setting["codec"]?.intValue ?? -1, quality: setting["quality"]?.intValue ?? -1)
    }
    private func compatibleGeometry(_ source: DICOMReader.PixelInfo, _ result: DICOMReader.PixelInfo) -> Bool {
        guard source.bigEndian == result.bigEndian else { return false }
        let tags: [UInt32] = [0x00080016, 0x0020000D, 0x0020000E, 0x00280002, 0x00280004, 0x00280006,
                              0x00280008, 0x00280010, 0x00280011, 0x00280100, 0x00280101, 0x00280102, 0x00280103,
                              0x00180050, 0x00180088, 0x00200032, 0x00200037, 0x00200052, 0x00201041,
                              0x00280030, 0x00281052, 0x00281053, 0x00281054]
        return tags.allSatisfy { source.attributes[$0] == result.attributes[$0] }
            && !source.string(0x0020000D).isEmpty && !source.string(0x0020000E).isEmpty
    }
    /// Runs `body` concurrently on the items still in play; a thrown error retires only that item.
    private func each(_ items: [Item], _ body: (Item) throws -> Void) {
        let live = items.filter { $0.active }
        DispatchQueue.concurrentPerform(iterations: live.count) { index in
            do { try token.check(); try body(live[index]) } catch { live[index].failure = error }
        }
    }
    /// The helper's exit status is shared by a whole chunk, so it is ignored here:
    /// the next stage validates each output file individually.
    private func codec(_ urls: [URL], compress: Bool) {
        guard !urls.isEmpty, !token.isCancelled else { return }
        let size = (urls.count + workers - 1) / workers
        let chunks = stride(from: 0, to: urls.count, by: size).map { urls[$0..<min($0 + size, urls.count)].map(\.path) }
        DispatchQueue.concurrentPerform(iterations: chunks.count) { index in
            try? codec.convert(paths: chunks[index], compress: compress)
        }
    }
    private func prepare(_ item: Item) throws {
        let file = item.file
        guard try FileStamp.read(file.url) == file.stamp else { throw FinderError.message(L10n.string("error.changedSinceSearch")) }
        if options.mode == .replace {
            guard file.ownedByDatabase, file.stamp.links == 1, SafeFiles.isInside(file.url, directory: options.databaseRoot) else {
                throw FinderError.message(L10n.string("error.exportOnly"))
            }
        }
        try SafeFiles.privateDirectory(item.area)
        try SafeFiles.checkedCopy(file.url, to: item.pristine)
        guard try DICOMReader.meta(at: item.pristine) == file.meta else { throw FinderError.message(L10n.string("error.headerChanged")) }
        item.originalHash = try sha256(item.pristine)
        item.entry["originalSHA256"] = item.originalHash
        try record(item.entry, at: item.entryURL)
        if Self.decodedSyntaxes.contains(file.meta.transferSyntaxUID) {
            item.source = item.pristine
        } else {
            item.source = item.area.appendingPathComponent("decoded-source.dcm")
            item.needsDecode = true
            try SafeFiles.checkedCopy(item.pristine, to: item.source)
        }
    }
    private func analyze(_ item: Item) throws {
        let pixels = try DICOMReader.pixels(at: item.source)
        guard pixels.meta.sopInstanceUID == item.file.meta.sopInstanceUID,
              pixels.meta.sopClassUID == item.file.meta.sopClassUID else {
            throw FinderError.message(L10n.string("error.decoderChangedIdentity"))
        }
        item.originalPixels = pixels
        let plan = try policy(pixels)
        item.plan = plan
        item.entry["policy"] = plan.description
        if !plan.isSupported {
            // The journal is written in English, whatever the window's language.
            item.entry["reason"] = "Preferences: no compression, or a codec that is not supported."
            item.unchanged = true; return
        }
        if plan.isLossy && (options.mode == .replace || !options.allowLossyExport) {
            throw FinderError.message(L10n.string("error.lossyPreferences"))
        }
        try SafeFiles.checkedCopy(item.source, to: item.encoded)
    }
    private func inspectEncoded(_ item: Item) throws {
        item.outputMeta = try DICOMReader.meta(at: item.encoded)
        guard item.plan.accepts(item.outputMeta.transferSyntaxUID) else {
            throw FinderError.message(L10n.string("error.wrongCodecFamily"))
        }
        try SafeFiles.checkedCopy(item.encoded, to: item.decodedResult)
    }
    private func verify(_ item: Item) throws {
        let file = item.file, plan = item.plan!, outputMeta = item.outputMeta!, originalPixels = item.originalPixels!
        let outputPixels = try DICOMReader.pixels(at: item.decodedResult)
        guard outputPixels.meta.sopInstanceUID == outputMeta.sopInstanceUID,
              compatibleGeometry(originalPixels, outputPixels) else {
            throw FinderError.message(L10n.string("error.imageChanged"))
        }
        item.equalPixels = try DICOMReader.compareBytes(item.source, range: originalPixels.range,
                                                        item.decodedResult, range: outputPixels.range)
        if !plan.isLossy {
            guard item.equalPixels else { throw FinderError.message(L10n.string("error.pixelsDiffer")) }
            guard outputMeta.sopInstanceUID == file.meta.sopInstanceUID else {
                throw FinderError.message(L10n.string("error.encoderChangedUID"))
            }
        } else {
            guard outputMeta.sopInstanceUID != file.meta.sopInstanceUID, outputPixels.string(0x00282110) == "01" else {
                throw FinderError.message(L10n.string("error.noLossyMarking"))
            }
        }
        guard try policy(originalPixels) == plan else { throw FinderError.message(L10n.string("error.preferencesChanged")) }
        item.encodedHash = try sha256(item.encoded)
        item.entry["outputSHA256"] = item.encodedHash; item.entry["outputTransferSyntaxUID"] = outputMeta.transferSyntaxUID
        item.entry["outputSOPInstanceUID"] = outputMeta.sopInstanceUID
        item.entry["decodedPixelsEqual"] = item.equalPixels
        item.entry["sourceBytes"] = file.stamp.size; item.entry["outputBytes"] = try FileStamp.read(item.encoded).size
    }
    func run(files: [MatchedFile], progress: @escaping (String) -> Void) throws -> JobReport {
        guard codec.isAvailable() else { throw FinderError.message(L10n.string("error.noCodec")) }
        guard !SafeFiles.isInside(options.destination, directory: options.databaseBase),
              options.destination.resolvingSymlinksInPath() != options.databaseBase.resolvingSymlinksInPath(),
              !SafeFiles.isInside(options.destination, directory: options.databaseRoot),
              options.destination.resolvingSymlinksInPath() != options.databaseRoot.resolvingSymlinksInPath() else {
            throw FinderError.message(L10n.string("error.folderInsideDatabase"))
        }
        let run = options.destination.appendingPathComponent("TransferSyntaxFinder-\(UUID().uuidString)", isDirectory: true)
        try SafeFiles.privateDirectory(run)
        let records = run.appendingPathComponent("records", isDirectory: true)
        let backups = run.appendingPathComponent("backups", isDirectory: true)
        let outputs = run.appendingPathComponent("output", isDirectory: true)
        let work = run.appendingPathComponent("work", isDirectory: true)
        for directory in [records, backups, outputs, work] { try SafeFiles.privateDirectory(directory) }
        var report = JobReport(directory: run)
        let modeName = options.mode == .replace ? "replace" : "export"
        try record(["version":1, "started":ISO8601DateFormatter().string(from: Date()),
                    "mode":modeName, "backup":options.mode == .replace && options.keepBackup, "requestedFiles":files.count,
                    "database":options.databaseBase.path, "status":"running"], at: run.appendingPathComponent("manifest.json"))
        // Batches bound the working copies on disk (four per file) and keep cancellation responsive.
        let batchFiles = workers * 25, batchBytes: UInt64 = 2_000_000_000
        var start = 0
        batches: while start < files.count {
            if token.isCancelled { report.cancelled = true; break }
            var end = start, bytes: UInt64 = 0
            while end < files.count, end - start < batchFiles, end == start || bytes + files[end].stamp.size <= batchBytes {
                bytes += files[end].stamp.size; end += 1
            }
            let items = files[start..<end].map { Item(file: $0, work: work, records: records) }
            for item in items {
                item.entry = ["version":1, "id":item.id, "source":item.file.url.path,
                    "sourceTransferSyntaxUID":item.file.meta.transferSyntaxUID, "sourceSOPInstanceUID":item.file.meta.sopInstanceUID,
                    "mode":modeName, "databaseDataRoot":options.databaseRoot.path, "status":"started"]
            }
            let label = "\(start + 1)–\(end)/\(files.count)"
            progress("\(label) · " + L10n.string("job.copying"))
            each(items, prepare)
            progress("\(label) · " + L10n.string("job.decodingSource"))
            codec(items.filter { $0.active && $0.needsDecode }.map { $0.source }, compress: false)
            each(items, analyze)
            progress("\(label) · " + L10n.string("job.compressing"))
            codec(items.filter { $0.active }.map { $0.encoded }, compress: true)
            each(items, inspectEncoded)
            progress("\(label) · " + L10n.string("job.decodingResult"))
            codec(items.filter { $0.active }.map { $0.decodedResult }, compress: false)
            each(items, verify)
            progress("\(label) · " + L10n.string("job.publishing"))
            for item in items {
                defer { try? fm.removeItem(at: item.area) }
                var entry = item.entry
                var commitStarted = false
                do {
                    if let failure = item.failure { throw failure }
                    if item.unchanged || item.encodedHash == item.originalHash {
                        entry["status"] = "unchanged"; try record(entry, at: item.entryURL); report.unchanged += 1
                    } else if options.mode == .export {
                        try token.check()
                        let output = outputs.appendingPathComponent(item.id + ".dcm")
                        entry["output"] = output.path; entry["status"] = "prepared"
                        try record(entry, at: item.entryURL)
                        try SafeFiles.checkedCopy(item.encoded, to: output); try SafeFiles.sync(output)
                        try SafeFiles.sync(outputs)
                        entry["status"] = "exported"; try record(entry, at: item.entryURL); report.published += 1
                    } else {
                        var backup: URL?
                        if options.keepBackup {
                            let copy = backups.appendingPathComponent(item.id + ".dcm")
                            try SafeFiles.checkedCopy(item.pristine, to: copy)
                            guard try sha256(copy) == item.originalHash else { throw FinderError.message(L10n.string("error.backupChecksum")) }
                            try SafeFiles.sync(copy); try SafeFiles.sync(backups)
                            entry["backup"] = copy.path; backup = copy
                        } else {
                            entry["backupWaived"] = true
                        }
                        entry["output"] = item.file.url.path; entry["status"] = "prepared"
                        try record(entry, at: item.entryURL)
                        try token.check(); commitStarted = true
                        try SafeFiles.replace(item.file.url, with: item.encoded, expected: item.file.stamp, pristine: item.pristine,
                                              backup: backup, databaseRoot: options.databaseRoot)
                        entry["status"] = "replaced"; try record(entry, at: item.entryURL); report.published += 1
                    }
                } catch {
                    entry["status"] = commitStarted ? "commit-check-required" : (token.isCancelled ? "cancelled" : "failed")
                    entry["error"] = error.localizedDescription
                    // If journaling itself fails, abort the entire job. Never hide a storage failure.
                    try record(entry, at: item.entryURL)
                    if !token.isCancelled { report.failed += 1; if report.firstError == nil { report.firstError = error.localizedDescription } }
                    if commitStarted {
                        report.firstError = L10n.string("error.checkLogAndBackup")
                        report.cancelled = true
                        break batches
                    }
                }
            }
            start = end
        }
        report.cancelled = report.cancelled || token.isCancelled
        try record(["version":1, "status":report.cancelled ? "cancelled" : "finished", "published":report.published,
                    "unchanged":report.unchanged, "failed":report.failed, "mode":modeName,
                    "database":options.databaseBase.path, "finished":ISO8601DateFormatter().string(from: Date())],
                   at: run.appendingPathComponent("manifest.json"))
        try? fm.removeItem(at: work)
        return report
    }
}
