// Copyright (c) 2026 Thales Matheus M Santos. LGPL-3.0-only.
import Foundation
@_spi(IsiXHost) import IsiXPluginKit
import zlib

enum VolumeExportTests {
    @MainActor
    static func run() async throws {
        try voxelOrderAndHeader()
        try obliqueShearedGeometry()
        try roundedLongStackGeometry()
        try invalidInputsAreRejected()
        try sourceBindingRejectsOtherImages()
        try liveViewerBindingUsesRetainedSource()
        try await cancelledExportRemovesPartialFiles()
        print("VolumeExportTests: passed")
    }

    private static func voxelOrderAndHeader() throws {
        let voxels: [Float] = [-1024, -900, -123.5, 0, 100, 200, 300, 400, 500, 600, 700, 3071]
        let source = try volume(columns: 3, rows: 2, slices: 2, voxels: voxels,
                                step: vector(0, 0, -2.5), columnSpacing: 0.7, rowSpacing: 1.2)
        let result = try CTVolumeExporter.export(source, window: .init(center: 40, width: 400))
        defer { try? result.removeTemporaryFiles() }
        let bytes = try uncompressed(result.fileURL)
        try expect(bytes.count == 352 + 4 * voxels.count, "one little-endian float per source voxel")
        try expect(u32(bytes, 0) == 348, "NIfTI-1 header length")
        try expect(u16(bytes, 40) == 3 && u16(bytes, 42) == 3 && u16(bytes, 44) == 2 && u16(bytes, 46) == 2,
                   "column, row, slice dimensions")
        try expect(u16(bytes, 70) == 16 && u16(bytes, 72) == 32, "float32 datatype and bitpix")
        try expect(f32(bytes, 108) == 352 && f32(bytes, 112) == 1 && f32(bytes, 116) == 0,
                   "voxel offset and no second HU rescaling")
        try expect(u16(bytes, 252) == 0 && u16(bytes, 254) == 2, "only aligned sform is enabled")
        try expect(bytes[123] == 2 && Array(bytes[344..<348]) == [0x6e, 0x2b, 0x31, 0], "mm units and NIfTI magic")
        try expect(Array(bytes[348..<352]) == [0, 0, 0, 0], "no extension payload")
        try expect(Array(bytes[148..<252]).allSatisfy({ $0 == 0 }), "free-text fields remain blank")
        for (index, value) in voxels.enumerated() {
            try expect(f32(bytes, 352 + index * 4) == value, "column varies fastest; SDK slice order preserved")
        }
        try expect(near(Double(f32(bytes, 280)), -0.7), "LPS left maps to negative RAS x")
        try expect(near(Double(f32(bytes, 300)), -1.2), "LPS posterior maps to negative RAS y")
        try expect(f32(bytes, 320) == -2.5, "descending z order is encoded, never flipped")
        for offset in [292, 308, 324] {
            try expect(f32(bytes, offset) == 0, "original patient-space translation is removed")
        }
        try expect(result.descriptor.spacing == [0.7, 1.2, 2.5], "descriptor spacing matches affine lengths")
        let manifest = String(decoding: try JSONEncoder().encode(result.descriptor), as: UTF8.self)
        for identifier in ["1.2.840.1111", "1.2.840.2222", "1.2.840.3333"] {
            try expect(!manifest.contains(identifier), "descriptor never exports local DICOM UIDs")
        }
        let fileName = result.fileURL.lastPathComponent
        try expect(fileName == "volume-\(result.descriptor.volumeID).nii.gz", "generic random upload filename")
        let attributes = try FileManager.default.attributesOfItem(atPath: result.temporaryDirectory.path)
        try expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700, "private temporary directory")
        try result.removeTemporaryFiles()
        try expect(!FileManager.default.fileExists(atPath: result.temporaryDirectory.path), "explicit cleanup")
    }

    private static func obliqueShearedGeometry() throws {
        let h = sqrt(0.5)
        let row = vector(h, 0, h)
        let column = vector(0, 1, 0)
        let step = row.cross(column) * -1.8 + row * 0.2
        let source = try volume(columns: 4, rows: 3, slices: 4, row: row, column: column,
                                step: step, columnSpacing: 0.8, rowSpacing: 1.3)
        let result = try CTVolumeExporter.export(source, window: .init(center: 0, width: 1000))
        defer { try? result.removeTemporaryFiles() }
        let bytes = try uncompressed(result.fileURL)
        let m = result.descriptor.voxelToRAS
        for index in 0..<12 {
            try expect(near(Double(f32(bytes, 280 + 4 * index)), m[index]), "sform preserves all affine terms")
        }
        // Check physical positions instead of merely repeating header constants.
        for z in 0..<source.slices {
            let lps = source.geometries[z].patientPoint(of: .init(x: 2, y: 1)) - source.geometries[0].imagePosition
            let expected = vector(-lps.x, -lps.y, lps.z)
            let actual = vector(m[0] * 2 + m[1] + m[2] * Double(z),
                                m[4] * 2 + m[5] + m[6] * Double(z),
                                m[8] * 2 + m[9] + m[10] * Double(z))
            try expect((expected - actual).length < 0.00001, "oblique/sheared voxel maps to the correct relative physical point")
        }
        try expect(abs(m[2]) > 0 && abs(m[8]) > 0, "non-axial and shear terms remain nonzero")
    }

    private static func roundedLongStackGeometry() throws {
        let h = sqrt(0.5)
        let row = vector(h, 0, h)
        let column = vector(0, 1, 0)
        let step = row.cross(column) * -1.8 + row * 0.2
        let source = try volume(columns: 3, rows: 2, slices: 500,
                                row: row, column: column, step: step)
        let roundedGeometries = source.geometries.map { original in
            var geometry = original
            let p = geometry.imagePosition
            geometry.imagePosition = vector((p.x * 1000).rounded() / 1000,
                                            (p.y * 1000).rounded() / 1000,
                                            (p.z * 1000).rounded() / 1000)
            return geometry
        }
        let rounded = try IsiXVolume(viewerID: source.viewerID, phase: source.phase,
                                     columns: source.columns, rows: source.rows, voxels: source.voxels,
                                     geometries: roundedGeometries, attributes: source.attributes)
        let first = roundedGeometries[0].imagePosition
        let firstPairStep = roundedGeometries[1].imagePosition - first
        let last = roundedGeometries[rounded.slices - 1].imagePosition
        try expect((first + firstPairStep * Double(rounded.slices - 1) - last).length > 0.05,
                   "fixture reproduces accumulated error from rounded first-pair spacing")

        let result = try CTVolumeExporter.export(rounded, window: .init(center: 40, width: 400))
        defer { try? result.removeTemporaryFiles() }
        let bytes = try uncompressed(result.fileURL)
        let matrix = (0..<12).map { Double(f32(bytes, 280 + 4 * $0)) }
        for index in roundedGeometries.indices {
            let lps = roundedGeometries[index].imagePosition - first
            let expected = vector(-lps.x, -lps.y, lps.z)
            let actual = vector(matrix[2] * Double(index), matrix[6] * Double(index),
                                matrix[10] * Double(index))
            try expect((actual - expected).length < 0.002,
                       "long oblique stack retains millimetre geometry despite decimal rounding")
        }

        var irregular = roundedGeometries
        irregular[250].imagePosition.z += 0.1
        try rejected("endpoint fit must still reject an irregular interior slice") {
            try exportReplacing(rounded, geometries: irregular)
        }
    }

    private static func invalidInputsAreRejected() throws {
        let ordinary = try volume(columns: 3, rows: 2, slices: 3)
        var geometries = ordinary.geometries
        geometries[2].imagePosition.z += 0.3
        try rejected("nonuniform inter-slice positions") { try exportReplacing(ordinary, geometries: geometries) }
        geometries = ordinary.geometries
        geometries[1].rowSpacing *= 2
        try rejected("varying pixel spacing") { try exportReplacing(ordinary, geometries: geometries) }
        geometries = ordinary.geometries
        geometries[1].rowDirection = vector(-1, 0, 0)
        try rejected("varying orientation") { try exportReplacing(ordinary, geometries: geometries) }
        geometries = ordinary.geometries
        geometries[0].rowDirection.x = .nan
        try rejected("non-finite direction") { try exportReplacing(ordinary, geometries: geometries) }
        geometries = ordinary.geometries
        geometries[0].columnSpacing = 0
        try rejected("zero pixel spacing") { try exportReplacing(ordinary, geometries: geometries) }
        var attributes = ordinary.attributes
        attributes[1].modality = "PT"
        try rejected("non-CT slice") { try exportReplacing(ordinary, attributes: attributes) }
        attributes = ordinary.attributes
        attributes[1].isSUV = true
        try rejected("SUV data") { try exportReplacing(ordinary, attributes: attributes) }
        attributes = ordinary.attributes
        attributes[1].seriesInstanceUID = "1.2.840.OTHER"
        try rejected("mixed series") { try exportReplacing(ordinary, attributes: attributes) }
        attributes = ordinary.attributes
        attributes[1].sopInstanceUID = nil
        try rejected("missing source SOP identifier") { try exportReplacing(ordinary, attributes: attributes) }
        var samples = ordinary.voxels
        samples[0] = .infinity
        try rejected("non-finite pixel") { try exportReplacing(ordinary, voxels: samples) }
        let wide = try volume(columns: 32_768, rows: 1, slices: 2)
        try rejected("NIfTI-1 dimensions cannot overflow int16") { try exportReplacing(wide) }
        try rejected("invalid window") {
            let result = try CTVolumeExporter.export(ordinary, window: .init(center: .nan, width: 400))
            try result.removeTemporaryFiles()
        }
    }

    private static func sourceBindingRejectsOtherImages() throws {
        let source = try volume(columns: 3, rows: 2, slices: 3)
        let result = try CTVolumeExporter.export(source, window: .init(center: 40, width: 400))
        defer { try? result.removeTemporaryFiles() }
        let binding = result.binding
        try binding.validateSnapshot(viewerID: source.viewerID, phase: source.phase, seriesUID: binding.seriesUID,
                                     attributes: source.attributes, geometries: source.geometries)
        try rejected("a different viewer cannot receive this result") {
            try binding.validateSnapshot(viewerID: .init(rawValue: UUID()), phase: source.phase, seriesUID: binding.seriesUID,
                                         attributes: source.attributes, geometries: source.geometries)
        }
        try rejected("a different phase cannot receive this result") {
            try binding.validateSnapshot(viewerID: source.viewerID, phase: source.phase + 1, seriesUID: binding.seriesUID,
                                         attributes: source.attributes, geometries: source.geometries)
        }
        try rejected("a different series cannot receive this result") {
            try binding.validateSnapshot(viewerID: source.viewerID, phase: source.phase, seriesUID: "different-series",
                                         attributes: source.attributes, geometries: source.geometries)
        }
        var changedAttributes = source.attributes
        changedAttributes[1].sopInstanceUID = "different-image"
        try rejected("SOP identity is checked at the original index") {
            try binding.validateSnapshot(viewerID: source.viewerID, phase: source.phase, seriesUID: binding.seriesUID,
                                         attributes: changedAttributes, geometries: source.geometries)
        }
        var changedGeometry = source.geometries
        changedGeometry[1].imagePosition.x += 1
        try rejected("changed spatial geometry cannot receive this result") {
            try binding.validateSnapshot(viewerID: source.viewerID, phase: source.phase, seriesUID: binding.seriesUID,
                                         attributes: source.attributes, geometries: changedGeometry)
        }
        try rejected("reordered source slices cannot receive this result") {
            try binding.validateSnapshot(viewerID: source.viewerID, phase: source.phase, seriesUID: binding.seriesUID,
                                         attributes: Array(source.attributes.reversed()),
                                         geometries: Array(source.geometries.reversed()))
        }
    }

    private static func cancelledExportRemovesPartialFiles() async throws {
        let source = try volume(columns: 100, rows: 100, slices: 20)
        let before = try temporaryExports()
        let work = Task.detached {
            try CTVolumeExporter.export(source, window: .init(center: 40, width: 400)) { value in
                if value > 0 && value < 1 {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        }
        do {
            let unexpected = try await work.value
            try? unexpected.removeTemporaryFiles()
            throw Failure("a cancelled compression must fail")
        } catch is CancellationError {
            // Expected: not a generic export error.
        }
        try expect(try temporaryExports() == before, "cancelled export leaves no partial NIfTI or run directory")
    }

    @MainActor
    private static func liveViewerBindingUsesRetainedSource() throws {
        let source = try volume(columns: 3, rows: 2, slices: 3)
        let result = try CTVolumeExporter.export(source, window: .init(center: 40, width: 400))
        defer { try? result.removeTemporaryFiles() }
        let backend = BindingViewer(source)
        let viewer = IsiXViewer(backend: backend, capabilities: [.viewerRead])
        try result.binding.validate(viewer: viewer)
        try expect(backend.geometryReads == source.slices && backend.attributeReads == source.slices,
                   "live binding checks every slice without reading pixels")
        backend.phase = 1
        try rejected("changed live phase") { try result.binding.validate(viewer: viewer) }
        backend.phase = 0
        backend.attributes[1].sopInstanceUID = "replacement-sop"
        try rejected("changed live SOP") { try result.binding.validate(viewer: viewer) }
        backend.attributes = source.attributes
        backend.isOpen = false
        do {
            try result.binding.validate(viewer: viewer)
            throw Failure("closed source viewer must be rejected")
        } catch IsiXPluginError.viewerClosed {
            // The SDK supplies a typed lifecycle failure.
        }
    }

    @MainActor
    private final class BindingViewer: IsiXViewerBackend {
        let viewerID: IsiXViewerID
        var isOpen = true
        var phase = 0
        var attributes: [IsiXImageAttributes]
        let geometries: [IsiXImageGeometry]
        var geometryReads = 0
        var attributeReads = 0

        init(_ source: IsiXVolume) {
            viewerID = source.viewerID
            phase = source.phase
            attributes = source.attributes
            geometries = source.geometries
        }

        func seriesSummary() throws -> IsiXSeriesSummary {
            .init(sliceCount: geometries.count, phaseCount: 2, currentSlice: 0, currentPhase: phase,
                  studyInstanceUID: attributes[0].studyInstanceUID, seriesInstanceUID: attributes[0].seriesInstanceUID,
                  seriesDescription: nil, modality: "CT")
        }
        func currentPosition() throws -> IsiXSlicePosition { .init(slice: 0, phase: phase) }
        func geometry(slice: Int?, phase: Int?) throws -> IsiXImageGeometry {
            geometryReads += 1
            return geometries[slice ?? 0]
        }
        func attributes(slice: Int?, phase: Int?) throws -> IsiXImageAttributes {
            attributeReads += 1
            return attributes[slice ?? 0]
        }
        func image(slice: Int?, phase: Int?) throws -> IsiXImage { throw Failure("binding must not copy pixels") }
        func setCurrentSlice(_ slice: Int) throws { throw Failure("binding must not navigate") }
        func windowLevel() throws -> IsiXWindowLevel { .init(center: 40, width: 400) }
        func setWindowLevel(_ windowLevel: IsiXWindowLevel) throws { throw Failure("binding must not change window") }
        func commit(_ pixels: IsiXPixelData, replacing version: IsiXImageVersion) throws { throw Failure("binding must not edit pixels") }
        func rois(slice: Int?, phase: Int?) throws -> [IsiXROI] { [] }
        func addROI(_ draft: IsiXROIDraft) throws -> IsiXROI { throw Failure("binding must not create ROIs") }
        func removeROI(_ id: IsiXROIID) throws { throw Failure("binding must not remove ROIs") }
        func statistics(of id: IsiXROIID) throws -> IsiXROIStatistics { throw Failure("unused") }
        func setNeedsDisplay() {}
    }

    private static func exportReplacing(_ original: IsiXVolume, geometries: [IsiXImageGeometry]? = nil,
                                        attributes: [IsiXImageAttributes]? = nil, voxels: [Float]? = nil) throws {
        let replacement = try IsiXVolume(viewerID: original.viewerID, phase: original.phase,
                                         columns: original.columns, rows: original.rows,
                                         voxels: voxels ?? original.voxels,
                                         geometries: geometries ?? original.geometries,
                                         attributes: attributes ?? original.attributes)
        let result = try CTVolumeExporter.export(replacement, window: .init(center: 40, width: 400))
        try result.removeTemporaryFiles()
    }

    private static func volume(columns: Int, rows: Int, slices: Int, voxels: [Float]? = nil,
                               row: IsiXVector3 = .init(x: 1, y: 0, z: 0),
                               column: IsiXVector3 = .init(x: 0, y: 1, z: 0),
                               step: IsiXVector3 = .init(x: 0, y: 0, z: 1),
                               columnSpacing: Double = 0.75, rowSpacing: Double = 0.75) throws -> IsiXVolume {
        let geometries = (0..<slices).map { index in
            IsiXImageGeometry(columns: columns, rows: rows, columnSpacing: columnSpacing, rowSpacing: rowSpacing,
                              imagePosition: vector(153, -277, 421) + step * Double(index),
                              rowDirection: row, columnDirection: column, sliceThickness: 2,
                              sliceInterval: step.dot(row.cross(column)), sliceLocation: Double(index))
        }
        let attributes = (0..<slices).map { index in
            IsiXImageAttributes(modality: "CT", studyInstanceUID: "1.2.840.1111", seriesInstanceUID: "1.2.840.2222",
                                sopInstanceUID: "1.2.840.3333.\(index)", rescaleSlope: 1, rescaleIntercept: -1024)
        }
        let count = columns * rows * slices
        let samples = voxels ?? (0..<count).map { Float($0 % 4096) - 1024 }
        return try IsiXVolume(viewerID: .init(rawValue: UUID()), phase: 0, columns: columns, rows: rows,
                              voxels: samples, geometries: geometries, attributes: attributes)
    }

    private static func uncompressed(_ file: URL) throws -> Data {
        guard let stream = gzopen(file.path, "rb") else { throw Failure("open gzip output") }
        defer { _ = gzclose(stream) }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = buffer.withUnsafeMutableBufferPointer { pointer in
                gzread(stream, pointer.baseAddress, UInt32(pointer.count))
            }
            guard count >= 0 else { throw Failure("decompress output") }
            if count == 0 { break }
            result.append(contentsOf: buffer.prefix(Int(count)))
        }
        return result
    }

    private static func temporaryExports() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
            .filter { $0.hasPrefix("isix-ai-report-") })
    }

    private static func u16(_ bytes: Data, _ at: Int) -> UInt16 {
        UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8
    }
    private static func u32(_ bytes: Data, _ at: Int) -> UInt32 {
        UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
    }
    private static func f32(_ bytes: Data, _ at: Int) -> Float { Float(bitPattern: u32(bytes, at)) }
    private static func vector(_ x: Double, _ y: Double, _ z: Double) -> IsiXVector3 { .init(x: x, y: y, z: z) }
    private static func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.00001 }
    private static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !value() { throw Failure(message) }
    }
    private static func rejected(_ message: String, _ body: () throws -> Void) throws {
        do { try body() } catch is AIReportError { return }
        throw Failure("expected refusal: \(message)")
    }
    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}
