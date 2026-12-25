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
import CoreData
import IsiXDatabase
import IsiXDICOMDataset
import IsiXDICOMFile

/// One import chunk. Frame decoding and conversion use the same in-process
/// codecs as the viewer. Only a validated, atomically published file enters
/// the indexer, and recovery counts are committed with its image rows.
final class DICOMImportRecovery {
    static let recordKey = "IsiXRecoveredPixelData"
    static let jpegKey = "IsiXJPEGTransferSyntax"

    enum Failure: Error {
        case malformed, writing, decoding, indexing, cancelled

        var message: String {
            switch self {
            case .malformed: return NSLocalizedString("Incomplete or ambiguous compressed frames", comment: "")
            case .writing: return NSLocalizedString("Could not create a verified DICOM copy", comment: "")
            case .decoding: return NSLocalizedString("Could not decode all compressed frames", comment: "")
            case .indexing: return NSLocalizedString("Could not index the recovered copy", comment: "")
            case .cancelled: return NSLocalizedString("Import cancelled", comment: "")
            }
        }
    }

    final class Record {
        let source: String
        let copy: String
        let frames: Int
        let decompressed: Bool
        private let identity: FileIdentity?
        private let original: FileIdentity?
        private(set) var indexed = 0
        private(set) var saved = false
        private var existingFrames = 0
        private var existingPath: String?
        var duplicate: Bool { existingFrames == frames }
        var accountedFor: Bool { indexed + existingFrames == frames }
        var ownsCopy: Bool { identity != nil && identity == FileIdentity(path: copy) }
        var ownsOriginal: Bool { original != nil && original == FileIdentity(path: source) }

        fileprivate struct FileIdentity: Equatable {
            let device: dev_t
            let inode: ino_t
            let bytes: off_t
            let seconds, nanoseconds: Int

            init?(path: String) {
                var attributes = stat()
                guard lstat(path, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG else { return nil }
                device = attributes.st_dev
                inode = attributes.st_ino
                bytes = attributes.st_size
                seconds = attributes.st_mtimespec.tv_sec
                nanoseconds = attributes.st_mtimespec.tv_nsec
            }
        }

        init(source: String, copy: String, frames: Int, decompressed: Bool) {
            self.source = source
            self.copy = copy
            self.frames = frames
            self.decompressed = decompressed
            self.identity = FileIdentity(path: copy)
            self.original = FileIdentity(path: source)
        }

        func indexedFrame(existing: String?) {
            if let existing {
                existingFrames += 1
                existingPath = existing
            } else {
                indexed += 1
            }
        }

        /// The ordinary batch logs a per-file exception and continues. A
        /// repaired object must never leave half its frames behind. Isolate
        /// this file's changes while keeping earlier, still unsaved files and
        /// any enclosing deferred-save transaction intact.
        func indexAtomically(in database: DicomDatabase, _ index: () -> Bool) -> Bool {
            guard ownsCopy, let context = database.managedObjectContext as? N2ManagedObjectContext else {
                discard()
                return false
            }
            let complete = DicomDatabaseWithImportUndoGroup(context) {
                index() && self.accountedFor && self.ownsCopy
            }
            guard complete else {
                existingFrames = 0
                indexed = 0
                discard()
                return false
            }

            let replacement = indexed == 0 ? (existingPath ?? copy) : copy
            // Imported-in-place paths (including prefix lookalikes and links)
            // remain untouched. Retire only a redundant managed input once no
            // database row refers to it and the replacement is durable.
            if ownsOriginal, DatabaseCopyRule.isManagedFile(source, in: database.dataDirPath()) {
                DicomDatabaseRetireImportedFileAfterSave(context, source, replacement)
            }
            if duplicate {
                discard()
            } else {
                context.perform(afterNextSuccessfulSave: { [self] in saved = true })
                context.perform(afterDiscardingChanges: { [self] in discard() })
            }
            return true
        }

        func discard() {
            if ownsCopy { try? FileManager.default.removeItem(atPath: copy) }
        }
    }

    private var records: [Record] = []
    private var errors: [Failure: Int] = [:]
    private(set) var interruptedPath: String?

    /// The ordinary reader may accept just the header. Only open a second
    /// reader for JPEG, an unreadable dataset or a reported pixel problem.
    func read(_ source: String, parsed: DicomFile?, database: DicomDatabase) throws -> DicomFile? {
        let header = parsed?.dicomElements()
        guard parsed == nil || header?[Self.jpegKey] != nil || header?["pixelDataProblem"] != nil else { return parsed }
        let original = Record.FileIdentity(path: source)
        let file = DICOMTriageFile(path: source)
        guard let reader = file.reader, EncapsulatedPixelRepair.supports(file.transferSyntax) else { return parsed }
        guard let metadata = file.parsed else {
            // A valid JPEG can contain deeper or more complex sequences than
            // the bounded triage parser understands. Keep the normal reader's
            // result unless the image itself has already failed.
            if parsed != nil, header?["pixelDataProblem"] == nil { return parsed }
            throw Failure.malformed
        }
        guard metadata.encapsulated, metadata.pixelDataEnd == nil else { return parsed }
        guard let plan = try metadata.openJPEGFrames(in: reader) else { throw Failure.malformed }
        guard let destination = database.uniquePathForNewDataFile(withExtension: "dcm") else { throw Failure.writing }

        let record = try Self.publish(reader: reader, plan: plan, source: source, destination: destination,
                                      validate: Self.canRead, decompress: Self.decompress)
        var imported: DicomFile?
        guard original == Record.FileIdentity(path: source), record.ownsCopy,
              HorosObjCException.caught({ imported = DicomFile(destination) }) == nil,
              let imported, let fields = imported.dicomElements(), fields["pixelDataProblem"] == nil,
              (fields["numberOfFrames"] as? NSNumber)?.intValue == plan.frames else {
            record.discard()
            throw Failure.indexing
        }
        fields[Self.recordKey] = record
        records.append(record)
        return imported
    }

    static func publish(reader: DICOMTriageReader, plan: EncapsulatedPixelRepair,
                        source: String, destination: String,
                        validate: (String, EncapsulatedPixelRepair) -> Bool,
                        decompress: (String, String) -> Bool,
                        write: (EncapsulatedPixelRepair, DICOMTriageReader, String) throws -> Void = {
                            try $0.writeCopy(from: $1, to: $2, cancelled: { Thread.current.isCancelled })
                        }) throws -> Record {
        let parent = URL(fileURLWithPath: destination).deletingLastPathComponent()
        let staging = parent.appendingPathComponent(".\(UUID().uuidString).part", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: staging) }
        let repaired = staging.appendingPathComponent("repaired.dcm").path
        let native = staging.appendingPathComponent("native.dcm").path
        try write(plan, reader, repaired)
        let decompressed = !validate(repaired, plan)
        if decompressed {
            if Thread.current.isCancelled { throw Failure.cancelled }
            guard decompress(repaired, native), validate(native, plan) else { throw Failure.decoding }
        }
        if Thread.current.isCancelled { throw Failure.cancelled }
        let output = decompressed ? native : repaired
        guard chmod(output, 0o600) == 0, VolumeRename.system.withoutReplacing(output, destination) == 0 else {
            throw Failure.writing
        }
        return Record(source: source, copy: destination, frames: plan.frames, decompressed: decompressed)
    }

    private static func canRead(_ path: String, plan: EncapsulatedPixelRepair) -> Bool {
        var valid = false
        let exception = HorosObjCException.caught {
            guard let dataset = DCMObject.object(contentsOfFile: path, decodingPixelData: false, lastGroup: 0xffff),
                  let pixels = dataset.attribute(withName: "PixelData") as? DCMPixelDataAttribute else { return }
            for frame in 0..<plan.frames {
                guard !Thread.current.isCancelled,
                      autoreleasepool(invoking: { pixels.decodeFrame(at: Int32(frame))?.length == plan.decodedFrameBytes }) else {
                    return
                }
            }
            valid = true
        }
        return exception == nil && valid
    }

    private static func decompress(_ path: String, to destination: String) -> Bool {
        IsiXDCMTKTranscoding.transcodeFile(atPath: path, toTransferSyntax: "1.2.840.10008.1.2.1", quality: 0,
                                         destination: destination, servesOriginal: { _, _ in false }, error: nil) == .written
    }

    func refuse(_ error: Error, source: String) {
        let reason = Thread.current.isCancelled || error is CancellationError ? .cancelled : (error as? Failure ?? .writing)
        if reason == .cancelled { interruptedPath = source }
        errors[reason, default: 0] += 1
    }

    func cancel(_ fields: NSDictionary) -> String? {
        guard let record = fields[Self.recordKey] as? Record else { return nil }
        record.discard()
        return record.source
    }

    func finish(in database: DicomDatabase, stopped: Bool) {
        guard !records.isEmpty || !errors.isEmpty else { return }
        // If the batch never entered the per-file undo group, there is no
        // discard callback. A deferred save that rolls back never reports.
        for record in records where record.indexed == 0 { record.discard() }
        if !stopped, let context = database.managedObjectContext as? N2ManagedObjectContext, context.defersSaves {
            context.perform(afterNextSuccessfulSave: { [weak database] in
                if let database { self.report(in: database, stopped: false) }
            })
        } else {
            report(in: database, stopped: stopped)
        }
    }

    private func report(in database: DicomDatabase, stopped: Bool) {
        var recovered = 0, decompressed = 0, skipped = 0
        for record in records {
            if stopped {
                errors[.cancelled, default: 0] += 1
            } else if record.duplicate {
                skipped += 1
            } else if record.saved && record.accountedFor && record.ownsCopy {
                recovered += 1
                if record.decompressed { decompressed += 1 }
            } else {
                errors[.indexing, default: 0] += 1
            }
        }
        var summary = String(format: NSLocalizedString("DICOM recovery: %ld repaired, %ld decompressed, %ld skipped, %ld refused", comment: ""),
                             recovered, decompressed, skipped, errors.values.reduce(0, +))
        if skipped > 0 { summary += " · " + NSLocalizedString("Already in the database", comment: "") }
        for (reason, count) in errors.sorted(by: { $0.key.message < $1.key.message }) {
            summary += " · \(reason.message) (\(count))"
        }
        database.addImportRefusalSummary(summary)
        NSLog("%@", summary)
    }
}
