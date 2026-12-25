import Foundation
import CryptoKit
import zlib

public struct InstanceFile: Hashable, Sendable {
    public let series: String
    public let sop: String
    public let url: URL

    public init(series: String, sop: String, url: URL) {
        self.series = series
        self.sop = sop
        self.url = url
    }
}

public struct Fingerprint: Codable, Equatable, Sendable {
    public let series: String
    public let sha256: String
    public let bytes: Int64
}

/// Keys are SOP Instance UIDs, never paths. A multi-frame file is one instance.
public typealias InstanceManifest = [String: Fingerprint]

struct Inventory: Sendable {
    private(set) var manifest: InstanceManifest = [:]
    private(set) var files: [InstanceFile] = []

    init(_ input: [InstanceFile], archive: URL? = nil) throws {
        var seen = Set<InstanceFile>()
        for file in input where seen.insert(file).inserted {
            try Task.checkCancellation()
            guard !file.sop.isEmpty, !file.series.isEmpty, file.url.isFileURL else {
                throw BackupServiceError.invalid(L10n.string("failure.invalidInstance"))
            }
            let digest = try Self.hash(file)
            if let previous = manifest[file.sop] {
                guard previous == digest else {
                    throw BackupServiceError.invalid(L10n.string("failure.conflict"))
                }
                continue
            }
            manifest[file.sop] = digest
            files.append(file)
            if let archive {
                try CompressedCopy.store(file, fingerprint: digest, directory: archive)
            }
        }
    }

    private static func hash(_ file: InstanceFile) throws -> Fingerprint {
        var hash = SHA256()
        var size: Int64 = 0
        try readChunks(file.url) { data in
            size += Int64(data.count)
            hash.update(data: data)
        }
        guard size > 0 else { throw BackupServiceError.invalid(L10n.string("failure.emptyFile")) }
        return Fingerprint(series: file.series, sha256: hex(hash.finalize()), bytes: size)
    }

    func changes(since baseline: InstanceManifest?, latest: InstanceManifest?) -> [InstanceFile] {
        files.filter { file in
            let current = manifest[file.sop]
            return current != baseline?[file.sop] || current != latest?[file.sop]
        }
    }
}

private func hex(_ digest: SHA256.Digest) -> String {
    digest.map { String(format: "%02x", $0) }.joined()
}

private func readChunks(_ url: URL, consume: (Data) throws -> Void) throws {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
        try Task.checkCancellation()
        try consume(chunk)
    }
}

/// Optional, content-addressed local copies. A standard gzip reader can recover
/// the original DICOM file. Only publish after reading the compressed file back.
enum CompressedCopy {
    static func store(_ file: InstanceFile, fingerprint: Fingerprint, directory: URL) throws {
        let target = directory.appendingPathComponent(fingerprint.sha256 + ".dcm.gz")
        if FileManager.default.fileExists(atPath: target.path) {
            try verify(target, fingerprint: fingerprint)
            return
        }
        let temp = directory.appendingPathComponent(UUID().uuidString + ".part")
        defer { try? FileManager.default.removeItem(at: temp) }
        guard let output = gzopen(temp.path, "wbx") else { throw failure }
        do {
            try readChunks(file.url) { data in
                let written = data.withUnsafeBytes { gzwrite(output, $0.baseAddress, UInt32($0.count)) }
                guard written == data.count else { throw failure }
            }
        } catch {
            gzclose(output)
            throw error
        }
        guard gzclose(output) == Z_OK else { throw failure }
        try FileManager.default.setAttributes([.posixPermissions: PluginStorage.filePermissions], ofItemAtPath: temp.path)
        try verify(temp, fingerprint: fingerprint)
        try FileManager.default.moveItem(at: temp, to: target)
    }

    static func verify(_ url: URL, fingerprint: Fingerprint) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let input = gzopen(url.path, "rb") else { throw failure }
        defer { gzclose(input) }
        guard gzdirect(input) == 0 else { throw failure }
        var hash = SHA256()
        var buffer = [UInt8](repeating: 0, count: 1024 * 1024)
        var total: Int64 = 0
        while true {
            try Task.checkCancellation()
            let count = buffer.withUnsafeMutableBytes { gzread(input, $0.baseAddress, UInt32($0.count)) }
            guard count >= 0 else { throw failure }
            if count == 0 {
                var code: Int32 = 0
                gzerror(input, &code)
                guard code == Z_OK else { throw failure }
                break
            }
            total += Int64(count)
            guard total <= fingerprint.bytes else { throw failure }
            buffer.withUnsafeBytes { hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0.prefix(Int(count)))) }
        }
        guard total == fingerprint.bytes, hex(hash.finalize()) == fingerprint.sha256 else { throw failure }
    }

    private static var failure: BackupServiceError { .invalid(L10n.string("failure.archive")) }
}
