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
import IsiXDICOMFile

/// Serial, short-lived context for one patient within a teaching batch.
/// The caller owns the staging directory and commits whole verified series.
final class TeachingFileProtection {
    struct Identity: Equatable {
        let study: String
        let series: String
        let instance: String
    }

    enum Classification {
        case image, document, refused
        /// Refused because the copy could not keep the orientation of the image.
        case withoutOrientation
        /// An image with SUV whose copy cannot have it.
        case imageWithoutSUV
    }

    enum Failure: Error {
        case refused
    }

    private let policy: TeachingCasePolicy

    init(caseID: String, preserveAge: Bool, preserveWeight: Bool) {
        policy = TeachingCasePolicy(caseID: caseID, preserveAge: preserveAge, preserveWeight: preserveWeight)
    }

    static func classify(source: String, expected: Identity? = nil) -> Classification {
        autoreleasepool {
            guard let image = IsiXDCMTKAnonymizationFile(teachingPath: source) else { return .refused }
            let result = classify(image, expected: expected)
            guard result == .image else { return result }
            // Exercise the writer's recursive filter on a disposable dataset.
            // Preview mappings must never enter the confirmed patient's batch.
            let preview = TeachingCasePolicy(caseID: "Preview", preserveAge: false, preserveWeight: false)
            let hadSUV = image.hasSUV
            var refused: UInt32?
            guard image.applyTeachingRule(preview.teachingRule(for: image, refusing: { refused = $0 })) else {
                return refused.map(TeachingCasePolicy.statesOrientation) == true ? .withoutOrientation : .refused
            }
            return hadSUV && !image.hasSUV ? .imageWithoutSUV : .image
        }
    }

    /// The series that the import would file the copy of `source` in, so that
    /// the preview can tell the series whose copies would be one. `sourceKey`
    /// is the key the original is filed under. Nil when no copy can be made.
    static func seriesKeyOfCopy(source: String, sourceKey: String?, settings: ImportSettings) -> String? {
        autoreleasepool {
            guard let image = IsiXDCMTKAnonymizationFile(teachingPath: source),
                  let series = image.teachingValue(forTag: 0x0020000E),
                  let instance = image.teachingValue(forTag: 0x00080018) else { return nil }
            let preview = TeachingCasePolicy(caseID: "Preview", preserveAge: false, preserveWeight: false)
            guard image.applyTeachingRule(preview.teachingRule(for: image)) else { return nil }
            return TeachingCaseSeries.key(seriesUID: series, sourceKey: sourceKey, instance: instance, settings: settings,
                                          value: image.teachingValue(forTag:))
        }
    }

    private static func classify(_ image: IsiXDCMTKAnonymizationFile, expected: Identity?) -> Classification {
        guard let storage = image.teachingValue(forTag: 0x00080016),
              TeachingCasePolicy.isUID(storage) else { return .refused }
        let modality = image.teachingValue(forTag: 0x00080060)
        if TeachingCasePolicy.isDocument(modality: modality, sopClass: storage) { return .document }
        guard image.supportsTeachingImage, let modality, !modality.isEmpty,
              let instance = image.teachingValue(forTag: 0x00080018),
              let study = image.teachingValue(forTag: 0x0020000D),
              let series = image.teachingValue(forTag: 0x0020000E),
              expected == nil || expected == Identity(study: study, series: series, instance: instance),
              [study, series, instance].allSatisfy(TeachingCasePolicy.isUID),
              Set([study, series, instance]).count == 3 else { return .refused }
        return .image
    }

    func write(source: String, destination: String, expected: Identity? = nil) throws
        -> (studyUID: String, seriesUID: String, instanceUID: String) {
        try policy.withFileMappings {
            try autoreleasepool { try writeOne(source: source, destination: destination, expected: expected) }
        }
    }

    private func writeOne(source: String, destination: String, expected: Identity?) throws -> (String, String, String) {
        guard let image = IsiXDCMTKAnonymizationFile(teachingPath: source), Self.classify(image, expected: expected) == .image,
              let study = image.teachingValue(forTag: 0x0020000D),
              let series = image.teachingValue(forTag: 0x0020000E),
              let instance = image.teachingValue(forTag: 0x00080018),
              let values = policy.rootValues(study: study, series: series, instance: instance,
                                             studyDate: image.teachingValue(forTag: 0x00080020),
                                             studyTime: image.teachingValue(forTag: 0x00080030),
                                             birthDate: image.teachingValue(forTag: 0x00100030)),
              let newStudy = values[0x0020000D], let newSeries = values[0x0020000E],
              let newInstance = values[0x00080018] else { throw Failure.refused }
        let root = Dictionary(uniqueKeysWithValues: values.map { (NSNumber(value: $0.key), $0.value) })
        guard image.writeTeachingCopy(to: destination, rootValues: root, rule: policy.teachingRule(for: image)) else {
            throw Failure.refused
        }
        return (newStudy, newSeries, newInstance)
    }
}

private extension TeachingCasePolicy {
    func teachingRule(for image: IsiXDCMTKAnonymizationFile,
                      refusing: @escaping (UInt32) -> Void = { _ in }) -> IsiXDCMTKTeachingRule {
        // A type that is not readable as text is removed too.
        let losesUnit = image.teachingValue(forTag: 0x00541006).map(Self.losesSUVType)
            ?? image.element(forTag: 0x00541006).exists
        return { tag, vr, ascii, isRoot, replacement in
            if losesUnit, tag == 0x00541001 { return .remove }
            switch self.action(tag: tag, vr: vr, ascii: ascii, root: isRoot) {
            case .remove: return .remove
            case .refuse:
                refusing(tag)
                return .refuse
            case .keep: return .keep
            case .replace(let value):
                replacement.pointee = value as NSString
                return .replace
            }
        }
    }
}

private extension IsiXDCMTKAnonymizationFile {
    /// Read from the dataset as it is now: before or after the rule.
    var hasSUV: Bool {
        TeachingCasePolicy.hasSUV(teachingValue(forTag:), administrations: { self.teachingValues(forTag: $0, inItemsOf: 0x00540016) })
    }
}
