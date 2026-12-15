// Copyright (c) 2026 Thales Matheus M Santos. LGPL-3.0-only.
import Foundation
import IsiXPluginKit
import zlib

/// The source identity is deliberately local-only. Never serialize or attach
/// this value to an API request: it includes DICOM identifiers and positions.
struct CTSourceBinding: Sendable {
    let viewerID: IsiXViewerID
    let phase: Int
    let seriesUID: String
    let attributes: [IsiXImageAttributes]
    let geometries: [IsiXImageGeometry]

    /// Validate the retained viewer, not whichever viewer happens to be frontmost.
    /// Geometry and attributes can be read without copying the pixel arrays.
    @MainActor
    func validate(viewer: IsiXViewer) throws {
        guard viewer.id == viewerID else {
            throw AIReportError("O resultado pertence a outra janela do IsiX. Nenhuma ROI foi aplicada.")
        }
        let summary = try viewer.series()
        let position = try viewer.currentPosition()
        guard summary.sliceCount == geometries.count,
              summary.seriesInstanceUID == seriesUID,
              position.phase == phase else {
            throw AIReportError("A série ou a fase mudou desde a exportação. Volte à série analisada antes de aplicar as ROIs.")
        }
        var currentAttributes: [IsiXImageAttributes] = []
        var currentGeometries: [IsiXImageGeometry] = []
        currentAttributes.reserveCapacity(attributes.count)
        currentGeometries.reserveCapacity(geometries.count)
        for slice in geometries.indices {
            currentAttributes.append(try viewer.attributes(slice: slice, phase: phase))
            currentGeometries.append(try viewer.geometry(slice: slice, phase: phase))
        }
        try validateSnapshot(viewerID: viewer.id, phase: position.phase,
                             seriesUID: summary.seriesInstanceUID,
                             attributes: currentAttributes, geometries: currentGeometries)
    }

    /// Shared by the live-viewer check and deterministic tests. SOP UIDs are
    /// compared at every original slice index; InstanceNumber is never used.
    /// Repeated SOP UIDs are allowed for enhanced multi-frame DICOM images.
    func validateSnapshot(viewerID: IsiXViewerID, phase: Int, seriesUID: String?,
                          attributes: [IsiXImageAttributes], geometries: [IsiXImageGeometry]) throws {
        guard viewerID == self.viewerID, phase == self.phase, seriesUID == self.seriesUID,
              attributes == self.attributes, geometries == self.geometries else {
            throw AIReportError("As imagens de origem mudaram desde a exportação. Nenhuma ROI foi aplicada.")
        }
    }
}

struct ExportedCTVolume: Sendable {
    let fileURL: URL
    let descriptor: CTVolumeDescriptor
    let binding: CTSourceBinding
    let temporaryDirectory: URL

    /// The directory is unique to this run; no source DICOM files live here.
    func removeTemporaryFiles() throws {
        if FileManager.default.fileExists(atPath: temporaryDirectory.path) {
            try FileManager.default.removeItem(at: temporaryDirectory)
        }
    }
}

enum CTVolumeExporter {
    /// Conservative byte limit checked against the completed compressed file.
    static let maximumUploadBytes: Int64 = 512_000_000
    private static let chunkVoxelCount = 65_536
    private static let directionTolerance = 0.0001

    /// Write an owned SDK snapshot off the main actor. NIfTI x/y/z are exactly
    /// SDK column/row/slice (zero based), including a descending slice order.
    /// Float32 samples already contain modality values; do not rescale twice.
    /// IsiXViewer.volume() rejects RGB images before producing this scalar type.
    static func export(_ volume: IsiXVolume, window: IsiXWindowLevel,
                       progress: @Sendable (Double) -> Void = { _ in }) throws -> ExportedCTVolume {
        try Task.checkCancellation()
        progress(0)
        let descriptor = try describe(volume, window: window)
        let binding = CTSourceBinding(viewerID: volume.viewerID, phase: volume.phase,
                                      seriesUID: volume.attributes[0].seriesInstanceUID!,
                                      attributes: volume.attributes, geometries: volume.geometries)
        try Task.checkCancellation()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("isix-ai-report-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: NSNumber(value: 0o700)])
        let file = directory.appendingPathComponent("volume-\(descriptor.volumeID).nii.gz")
        var completed = false
        var stream: gzFile?
        defer {
            if let stream { _ = gzclose(stream) }
            if !completed { try? FileManager.default.removeItem(at: directory) }
        }
        guard let opened = gzopen(file.path, "wb6") else {
            throw AIReportError("Não foi possível criar o volume temporário.")
        }
        stream = opened
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o600)],
                                             ofItemAtPath: file.path)
        try write(header(for: descriptor), to: opened)

        // A bounded working buffer avoids a second full-volume copy. Explicit
        // little-endian bit patterns keep output independent of CPU endianness.
        var start = 0
        while start < volume.voxels.count {
            try Task.checkCancellation()
            let end = min(start + chunkVoxelCount, volume.voxels.count)
            var bits: [UInt32] = []
            bits.reserveCapacity(end - start)
            for sample in volume.voxels[start..<end] {
                guard sample.isFinite else {
                    throw AIReportError("A série contém pixels não finitos e não pode ser enviada.")
                }
                bits.append(sample.bitPattern.littleEndian)
            }
            try bits.withUnsafeBufferPointer { buffer in
                let byteCount = buffer.count * MemoryLayout<UInt32>.stride
                guard let address = buffer.baseAddress,
                      gzwrite(opened, address, UInt32(byteCount)) == Int32(byteCount) else {
                    throw AIReportError("Falha ao comprimir o volume temporário.")
                }
            }
            // gzoffset reports the position in the compressed file, excluding
            // buffered output. The exact size is checked again after gzclose.
            let compressedOffset = gzoffset(opened)
            guard compressedOffset >= 0 else {
                throw AIReportError("Não foi possível verificar o arquivo comprimido.")
            }
            guard compressedOffset <= maximumUploadBytes else {
                throw AIReportError("O volume comprimido ultrapassa o limite de envio de 512 MB.")
            }
            start = end
            progress(Double(start) / Double(volume.voxels.count))
        }
        try Task.checkCancellation()
        let closeResult = gzclose(opened)
        stream = nil
        guard closeResult == Z_OK else {
            throw AIReportError("Não foi possível concluir a compressão do volume.")
        }
        let fileAttributes = try FileManager.default.attributesOfItem(atPath: file.path)
        guard let size = fileAttributes[.size] as? NSNumber,
              size.int64Value <= maximumUploadBytes else {
            throw AIReportError("O volume comprimido ultrapassa o limite de envio de 512 MB.")
        }
        try Task.checkCancellation()
        completed = true
        return ExportedCTVolume(fileURL: file, descriptor: descriptor, binding: binding,
                                temporaryDirectory: directory)
    }

    /// A NIfTI affine can describe a uniform oblique or sheared stack. It cannot
    /// describe varying orientations, spacing, or an irregularly ordered stack.
    /// Refuse those inputs rather than silently resample or move a finding.
    private static func describe(_ volume: IsiXVolume, window: IsiXWindowLevel) throws -> CTVolumeDescriptor {
        guard (1...Int(Int16.max)).contains(volume.columns),
              (1...Int(Int16.max)).contains(volume.rows),
              (1...Int(Int16.max)).contains(volume.slices), volume.phase >= 0,
              volume.geometries.count == volume.slices,
              volume.attributes.count == volume.slices,
              window.center.isFinite, window.width.isFinite, window.width > 0 else {
            throw AIReportError("Dimensões, fase ou janela inválidas para a exportação NIfTI.")
        }
        let (plane, planeOverflow) = volume.columns.multipliedReportingOverflow(by: volume.rows)
        let (count, countOverflow) = plane.multipliedReportingOverflow(by: volume.slices)
        guard !planeOverflow, !countOverflow, count == volume.voxels.count,
              let first = volume.geometries.first, let firstAttributes = volume.attributes.first,
              let series = firstAttributes.seriesInstanceUID, !series.isEmpty else {
            throw AIReportError("O volume não possui uma série de origem identificável ou dimensões consistentes.")
        }
        try checkGeometry(first, columns: volume.columns, rows: volume.rows)
        let xAxis = first.rowDirection * first.columnSpacing
        let yAxis = first.columnDirection * first.rowSpacing
        let zAxis: IsiXVector3
        if volume.slices > 1 {
            // DICOM decimal positions can be rounded independently at each
            // slice. Extrapolating the first pair multiplies that rounding
            // error over a long stack. Fit the endpoints, then validate every
            // slice against this affine below; irregular stacks still fail.
            zAxis = (volume.geometries[volume.slices - 1].imagePosition - first.imagePosition)
                * (1.0 / Double(volume.slices - 1))
        } else {
            let depth = abs(first.sliceInterval) > 0 ? abs(first.sliceInterval) : abs(first.sliceThickness)
            guard depth.isFinite, depth > 0 else {
                throw AIReportError("O corte isolado não informa uma espessura válida.")
            }
            zAxis = first.normal * depth
        }
        guard finite(zAxis), zAxis.length > 0,
              abs(zAxis.dot(first.normal)) > 0.000001 else {
            throw AIReportError("A pilha contém cortes sobrepostos ou espaçamento inválido.")
        }
        let positionTolerance = max(0.01, zAxis.length * 0.001)
        for index in volume.geometries.indices {
            try Task.checkCancellation()
            let geometry = volume.geometries[index]
            let attributes = volume.attributes[index]
            try checkGeometry(geometry, columns: volume.columns, rows: volume.rows)
            guard attributes.modality == "CT", !attributes.isSUV,
                  attributes.rescaleSlope.isFinite, attributes.rescaleSlope != 0,
                  attributes.rescaleIntercept.isFinite,
                  attributes.seriesInstanceUID == series,
                  attributes.studyInstanceUID == firstAttributes.studyInstanceUID,
                  let sop = attributes.sopInstanceUID, !sop.isEmpty else {
                throw AIReportError("Selecione uma única série de TC em unidades de modalidade, com identificação de cada imagem.")
            }
            let expectedPosition = first.imagePosition + zAxis * Double(index)
            guard close(geometry.columnSpacing, first.columnSpacing),
                  close(geometry.rowSpacing, first.rowSpacing),
                  (geometry.rowDirection - first.rowDirection).length <= directionTolerance,
                  (geometry.columnDirection - first.columnDirection).length <= directionTolerance,
                  (geometry.imagePosition - expectedPosition).length <= positionTolerance else {
                throw AIReportError("A série possui geometria irregular. A exportação foi interrompida para preservar a localização dos achados.")
            }
        }

        // DICOM uses LPS. NIfTI sform uses RAS. Keep voxel order and reflect
        // the first two physical axes. The first voxel is the relative origin:
        // no original patient-space translation or DICOM text is exported.
        let affine: [Double] = [
            -xAxis.x, -yAxis.x, -zAxis.x, 0,
            -xAxis.y, -yAxis.y, -zAxis.y, 0,
             xAxis.z,  yAxis.z,  zAxis.z, 0,
             0, 0, 0, 1
        ]
        let spacing = [xAxis.length, yAxis.length, zAxis.length]
        guard affine.allSatisfy({ Float($0).isFinite }),
              spacing.allSatisfy({ Float($0).isFinite && Float($0) > 0 }) else {
            throw AIReportError("A geometria não pode ser representada no formato NIfTI-1.")
        }
        return CTVolumeDescriptor(volumeID: UUID().uuidString.lowercased(), columns: volume.columns,
                                  rows: volume.rows, slices: volume.slices, spacing: spacing,
                                  voxelToRAS: affine, windowCenter: window.center, windowWidth: window.width)
    }

    private static func checkGeometry(_ geometry: IsiXImageGeometry, columns: Int, rows: Int) throws {
        guard geometry.columns == columns, geometry.rows == rows,
              geometry.columnSpacing.isFinite, geometry.columnSpacing > 0,
              geometry.rowSpacing.isFinite, geometry.rowSpacing > 0,
              finite(geometry.imagePosition), finite(geometry.rowDirection), finite(geometry.columnDirection),
              geometry.sliceThickness.isFinite, geometry.sliceInterval.isFinite, geometry.sliceLocation.isFinite,
              abs(geometry.rowDirection.length - 1) <= directionTolerance,
              abs(geometry.columnDirection.length - 1) <= directionTolerance,
              abs(geometry.rowDirection.dot(geometry.columnDirection)) <= directionTolerance else {
            throw AIReportError("A série contém dimensões, espaçamentos ou direções DICOM inválidos.")
        }
    }

    private static func finite(_ point: IsiXVector3) -> Bool {
        point.x.isFinite && point.y.isFinite && point.z.isFinite
    }

    private static func close(_ a: Double, _ b: Double) -> Bool {
        abs(a - b) <= max(0.000001, max(abs(a), abs(b)) * 0.00001)
    }

    private static func write(_ bytes: Data, to stream: gzFile) throws {
        try bytes.withUnsafeBytes { buffer in
            guard let address = buffer.baseAddress,
                  gzwrite(stream, address, UInt32(buffer.count)) == Int32(buffer.count) else {
                throw AIReportError("Falha ao escrever o cabeçalho NIfTI.")
            }
        }
    }

    /// NIfTI-1 single-file header plus its four-byte empty extension marker.
    /// qform stays disabled because quaternion transforms cannot encode shear;
    /// sform contains the complete affine. All free-text fields remain zero.
    private static func header(for volume: CTVolumeDescriptor) -> Data {
        var data = Data(repeating: 0, count: 352)
        put(UInt32(348), at: 0, into: &data)
        let dimensions = [3, volume.columns, volume.rows, volume.slices, 1, 1, 1, 1]
        for (index, dimension) in dimensions.enumerated() {
            put(UInt16(dimension), at: 40 + 2 * index, into: &data)
        }
        put(UInt16(16), at: 70, into: &data) // NIFTI_TYPE_FLOAT32
        put(UInt16(32), at: 72, into: &data)
        put(Float(1), at: 76, into: &data)
        for (index, spacing) in volume.spacing.enumerated() {
            put(Float(spacing), at: 80 + 4 * index, into: &data)
        }
        put(Float(352), at: 108, into: &data)
        put(Float(1), at: 112, into: &data) // HU are already rescaled by the host.
        data[123] = 2 // NIFTI_UNITS_MM
        put(UInt16(2), at: 254, into: &data) // NIFTI_XFORM_ALIGNED_ANAT, relative origin.
        for index in 0..<12 {
            put(Float(volume.voxelToRAS[index]), at: 280 + 4 * index, into: &data)
        }
        data.replaceSubrange(344..<348, with: [0x6e, 0x2b, 0x31, 0x00]) // n+1\0
        return data
    }

    private static func put<T: FixedWidthInteger>(_ value: T, at offset: Int, into data: inout Data) {
        var littleEndian = value.littleEndian
        withUnsafeBytes(of: &littleEndian) { bytes in
            data.replaceSubrange(offset..<(offset + bytes.count), with: bytes)
        }
    }

    private static func put(_ value: Float, at offset: Int, into data: inout Data) {
        put(value.bitPattern, at: offset, into: &data)
    }
}
