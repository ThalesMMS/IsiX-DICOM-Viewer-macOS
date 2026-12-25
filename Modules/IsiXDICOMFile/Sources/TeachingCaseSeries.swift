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

/// The series that the import will file teaching copies in, known before any
/// copy is written: series that the import separated by something the copies
/// lose, such as their descriptions, would come back as one.
public enum TeachingCaseSeries {
    /// The import's key of the copy of a file, from what the policy leaves of
    /// its dataset (`value`). `seriesUID` is that of the original, which stands
    /// for the new one: the copies of a series share theirs too. `sourceKey` is
    /// the key of the original, which says how a multiframe file was filed.
    public static func key(seriesUID: String, sourceKey: String?, instance: String, settings: ImportSettings,
                           value: (UInt32) -> String?) -> String {
        let modality = value(0x00080060) ?? "OT"
        let sopClass = value(0x00080016)
        let imageType = value(0x00080008)?.components(separatedBy: "\\") ?? []
        let hidden = sopClass.map { DICOMSOPClass.hiddenImageSyntaxes()?.contains($0) == true } ?? false

        var grouping = DICOMImportRules.SeriesGrouping()
        grouping.seriesInstanceUID = seriesUID
        grouping.cardiacTime = DICOMImportRules.cardiacTime(scanOptions: Array((value(0x00180022) ?? "").utf8))
        grouping.separateCardiac4D = settings.separateCardiac4D
        grouping.modality = modality
        grouping.seriesNumber = value(0x00200011) ?? "0"
        grouping.imageType = imageType.count > 2 ? imageType[2] : nil
        // What the import calls a series without a description: a copy has none.
        grouping.seriesDescription = "unnamed"
        grouping.useSeriesDescription = settings.useSeriesDescription
        grouping.hiddenSOPClassUID = hidden ? sopClass : nil
        grouping.echoTime = value(0x00180081)
        grouping.splitMultiEchoMR = settings.splitMultiEchoMR
        var key = grouping.identifier ?? seriesUID

        if (value(0x00280008).flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } ?? 1) > 1 {
            // A volume shares its series with the files of its geometry, which
            // the copies keep. Any other file is a series of its own.
            if let volume = sourceKey?.range(of: "-volume-", options: .backwards) {
                key += sourceKey?[volume.lowerBound...] ?? ""
            } else {
                key += "-" + instance
            }
        } else if settings.noLocalizer, DICOMSOPClass.isImageStorage(sopClass),
                  DICOMImportRules.isLocalizer(modality: modality, imageType: imageType, seriesDescription: nil, names: nil) {
            key = "LOCALIZER"
        }

        if modality == "US", settings.oneFileOnSeriesForUS { return key + instance }
        guard settings.combineProjectionSeries, DICOMImportRules.projectionModalities.contains(modality) else { return key }
        if settings.combineProjectionSeriesMode == 0 { return hidden ? key : "study" }
        return key + imageIdentifier(value)
    }

    private static func imageIdentifier(_ value: (UInt32) -> String?) -> String {
        let read = value(0x00200013).map { DICOMImportRules.imageIdentifier(instanceNumber: ($0 as NSString).intValue) }
        guard let read, !DICOMImportRules.needsLocationIdentifier(read) else {
            func numbers(_ tag: UInt32) -> [Double] {
                (value(tag) ?? "").components(separatedBy: "\\").map { ($0 as NSString).doubleValue }
            }
            return DICOMImportRules.imageIdentifier(sliceLocation: DICOMImportRules.sliceLocation(
                origin: numbers(0x00200032), orientation: numbers(0x00200037)))
        }
        return read
    }

    /// The rows that share their study and key with another: their copies
    /// would be one series.
    public static func joined(_ rows: [(study: Int, key: String?)]) -> Set<Int> {
        var first = [String: Int]()
        var joined = Set<Int>()
        for (index, row) in rows.enumerated() {
            guard let key = row.key else { continue }
            if let other = first["\(row.study) \(key)"] {
                joined.formUnion([other, index])
            } else {
                first["\(row.study) \(key)"] = index
            }
        }
        return joined
    }
}
