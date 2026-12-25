/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, �version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. �See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. �If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: � OsiriX
 �Copyright (c) OsiriX Team
 �All rights reserved.
 �Distributed under GNU - LGPL
 �
 �See http://www.osirix-viewer.com/copyright.html for details.
 � � This software is distributed WITHOUT ANY WARRANTY; without even
 � � the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 � � PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Foundation

/// What a PET object says that an SUV is computed from: the patient's weight,
/// the unit of the pixels, how they were decay corrected, the dose and when it
/// was injected, and when the image was acquired.
public struct SUVParameters: Equatable, Sendable {
    public var patientsWeight: Float = 0
    public var units: String?
    public var suvType: String?
    public var multipleAdministrations = false
    public var acquisitionSource: String?
    /// PS3.3 C.8.9.1 specifies BW when GML lacks an explicit SUV Type.
    public var alreadyNormalized: Bool { units == "GML" && (suvType == nil || suvType == "BW") }
    public var decayCorrection: String?
    public var decayFactor: Float = 0
    public var radionuclideTotalDose: Float = 0
    public var halflife: Float = 0
    /// Injection and acquisition as DICOM date-times with optional UTC offsets,
    /// set when the object carries all three of a date, an acquisition time
    /// and an injection time; the app parses them with its own date type.
    public var radiopharmaceuticalStartDateTime: String?
    public var acquisitionDateTime: String?
    /// What tells the one instant a START series was corrected to
    /// (SUVDecayReference): the series, the time the preference puts before
    /// the acquisition and its attribute, the Decay Factor of the object (0
    /// when it has none), the duration of its frame in seconds, and the
    /// injection when the object gives its time of day alone.
    public var seriesInstanceUID: String?
    public var referenceDateTime: String?
    public var referenceSource: String?
    public var statedDecayFactor: Float = 0
    public var frameDuration: Double?
    public var injectionTimeOfDay: String?
    /// Only the injection or only the acquisition states its UTC offset, and
    /// the object has no Timezone Offset From UTC: the other was read with it.
    public var utcOffsetIsInferred = false
    /// Philips' own SUV scale factor (7053,1000).
    public var philipsFactor: Float = 0

    public init() {}

    /// The date and time attributes, in pairs, that the decay is counted to,
    /// by preference: series, acquisition, content or study first, as chosen
    /// in the preferences.
    public static func acquisitionTimePriority(_ field: Int) -> [String] {
        switch field {
        case 0: return ["SeriesDate", "SeriesTime", "AcquisitionDate", "AcquisitionTime", "ContentDate", "ContentTime", "StudyDate", "StudyTime"]
        case 1: return ["AcquisitionDate", "AcquisitionTime", "SeriesDate", "SeriesTime", "ContentDate", "ContentTime", "StudyDate", "StudyTime"]
        case 2: return ["ContentDate", "ContentTime", "SeriesDate", "SeriesTime", "AcquisitionDate", "AcquisitionTime", "StudyDate", "StudyTime"]
        case 3: return ["StudyDate", "StudyTime", "SeriesDate", "SeriesTime", "AcquisitionDate", "AcquisitionTime", "ContentDate", "ContentTime"]
        default: return []
        }
    }
}

extension ImageAttributeReader {
    /// The values needed for SUV.
    public mutating func readSUVParameters(from dataset: DICOMAttributeSource) throws {
        attributes.suv = SUVParameters()
        needsTotalDoseCorrection = false
        if dataset.attributeValue(withName: "PatientsWeight") != nil {
            attributes.suv.patientsWeight = AttributeValueCoercion.float(AttributeValueCoercion.numberValue(dataset, "PatientsWeight", file: file))
        } else {
            attributes.suv.patientsWeight = 0
        }
        attributes.suv.units = dataset.attributeValue(withName: "Units") as? String
        attributes.suv.suvType = (dataset.attributeValue(forKey: "0054,1006") as? String)?.trimmingCharacters(in: .whitespaces)
        attributes.suv.decayCorrection = dataset.attributeValue(withName: "DecayCorrection") as? String

        // The object's Decay Factor is not used: the correction is computed
        // from the times, and statedDecayFactor only checks them.
        attributes.suv.decayFactor = 1

        let radiopharmaceutical: DICOMAttributeSource
        switch dataset.sequence(named: "RadiopharmaceuticalInformationSequence") {
        case .absent:
            return
        case .notASequence(let attribute):
            throw AttributeReadException.unrecognizedSelector("sequence", sentTo: attribute)
        case .items(let items):
            guard items.count <= 1 else {
                attributes.suv.multipleAdministrations = true
                return
            }
            guard let first = items.first else { return }
            radiopharmaceutical = first
        }

        attributes.suv.radionuclideTotalDose = try ParsedValue.float(radiopharmaceutical.attributeValue(withName: "RadionuclideTotalDose"))
        attributes.suv.halflife = try ParsedValue.float(radiopharmaceutical.attributeValue(withName: "RadionuclideHalfLife"))
        try readSUVTimes(from: dataset, radiopharmaceutical: radiopharmaceutical)
        needsTotalDoseCorrection = true
    }

    private mutating func readSUVTimes(from dataset: DICOMAttributeSource, radiopharmaceutical: DICOMAttributeSource) throws {
        var preferredDate: String?
        var preferredTime: String?
        let zone = (dataset.attributeValue(forKey: "0008,0201") as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        guard zone.isEmpty || ParsedValue.utcOffset(zone) != nil else { return }
        let start = (radiopharmaceutical.attributeValue(forKey: "0018,1078") as? DICOMDateTimeValue)?.dicomDateTimeString(defaultOffset: zone)
        let acquisition = (dataset.attributeValue(forKey: "0008,002A") as? DICOMDateTimeValue)?.dicomDateTimeString(defaultOffset: zone)
        func statedOffset(_ dateTime: String?) -> String { String((dateTime ?? "").drop { $0 != "+" && $0 != "-" }) }
        // A series, study or content date cannot establish the acquisition of
        // a START image. The one the preference puts before the acquisition is
        // read apart, to be compared with those of the whole series.
        let priority = attributes.suv.decayCorrection == "START" ? ["AcquisitionDate", "AcquisitionTime"]
            : SUVParameters.acquisitionTimePriority(context.suvAcquisitionTimeField)
        var v = 0
        while v < priority.count {
            if priority[v] == "AcquisitionDate", let acquisition {
                preferredDate = String(acquisition.prefix(8))
                preferredTime = String(acquisition.dropFirst(8))
                attributes.suv.acquisitionSource = "AcquisitionDateTime"
                break
            }
            if let date = try ParsedValue.dicomString("dateString", of: dataset.attributeValue(withName: priority[v])),
               let time = try ParsedValue.dicomString("timeString", of: dataset.attributeValue(withName: priority[v+1])) {
                preferredDate = date
                preferredTime = time + zone
                attributes.suv.acquisitionSource = priority[v+1]
                break
            }
            v += 2
        }

        guard let preferredDate, var preferredTime else { return }
        // Both times are of the clock of the scanner. An offset that only one
        // of them states is the other's too: without it, that one would be
        // read in the time zone of this computer.
        let acquisitionOffset = statedOffset(preferredTime), startOffset = statedOffset(start)
        let offset = !zone.isEmpty ? zone : acquisitionOffset.isEmpty ? startOffset : acquisitionOffset
        if acquisitionOffset.isEmpty { preferredTime += offset }
        // A dose may have been administered on a different day. Only the
        // legacy TM needs to borrow the acquisition date.
        if let start {
            attributes.suv.radiopharmaceuticalStartDateTime = startOffset.isEmpty ? start + offset : start
        } else if let injection = try ParsedValue.dicomString("timeString", of: radiopharmaceutical.attributeValue(withName: "RadiopharmaceuticalStartTime")) {
            attributes.suv.radiopharmaceuticalStartDateTime = preferredDate + injection + offset
            attributes.suv.injectionTimeOfDay = injection + offset
        } else { return }
        attributes.suv.utcOffsetIsInferred = zone.isEmpty && acquisitionOffset.isEmpty != startOffset.isEmpty
        attributes.suv.acquisitionDateTime = preferredDate + preferredTime
        if attributes.suv.decayCorrection == "START" {
            // The other times of the object are of the same clock.
            readDecayReference(from: dataset, offset: offset)
        }
    }

    /// What this image says of the instant its whole series was corrected to.
    private mutating func readDecayReference(from dataset: DICOMAttributeSource, offset: String) {
        attributes.suv.seriesInstanceUID = dataset.attributeValue(forKey: "0020,000E") as? String
        attributes.suv.statedDecayFactor = (try? ParsedValue.float(dataset.attributeValue(forKey: "0054,1321"))) ?? 0
        if let milliseconds = try? ParsedValue.double(dataset.attributeValue(forKey: "0018,1242")), milliseconds > 0 {
            attributes.suv.frameDuration = milliseconds / 1000
        }
        let priority = SUVParameters.acquisitionTimePriority(context.suvAcquisitionTimeField)
        for v in stride(from: 0, to: priority.count, by: 2) where attributes.suv.referenceDateTime == nil {
            if priority[v] == "AcquisitionDate" { break }
            if let date = try? ParsedValue.dicomString("dateString", of: dataset.attributeValue(withName: priority[v])),
               let time = try? ParsedValue.dicomString("timeString", of: dataset.attributeValue(withName: priority[v+1])) {
                attributes.suv.referenceDateTime = date + time + offset
                attributes.suv.referenceSource = priority[v+1]
            }
        }
    }

    /// An NM object places its image by the detector that made it, slice by
    /// slice along the normal of the image; a frame is the next slice unless
    /// the object says which one it shows. The orientation of the detector
    /// replaces the object's own only when it states one. When nothing tells
    /// which of several detectors made the frame and they are oriented
    /// differently, as those of an anterior and a posterior view are, the image
    /// has no orientation: left and right could be the wrong way round.
    public mutating func readDetectorGeometry(from dataset: DICOMAttributeSource) throws {
        let detector: DICOMAttributeSource
        var place = context.frame
        var orientationIsUnknown = false
        switch dataset.sequence(named: "DetectorInformationSequence") {
        case .absent:
            return
        case .notASequence(let attribute):
            throw AttributeReadException.unrecognizedSelector("sequence", sentTo: attribute)
        case .items(let items):
            guard let first = items.first else { return }
            let frames = NuclearMedicineFrames(dataset)
            if let made = frames.detector(of: context.frame, among: items.count) {
                detector = items[made.item]
                place = made.framesBefore
            } else {
                detector = first
                let orientations = try items.map(Self.statedOrientation)
                orientationIsUnknown = !orientations.allSatisfy { stated in
                    stated.count == orientations[0].count && zip(stated, orientations[0]).allSatisfy { abs($0 - $1) < 0.001 }
                }
            }
            // The slice the frame shows, where the object numbers them: the
            // phases of a gated study are the same slices, one after the other.
            if let slice = frames.slice(of: context.frame) { place = slice }
        }

        if let ipp = detector.attributeArray(withName: "ImagePositionPatient"), ipp.count >= 3 {
            attributes.geometry.originX = AttributeValueCoercion.number(in: ipp, at: 0, name: "ImagePositionPatient", file: file)
            attributes.geometry.originY = AttributeValueCoercion.number(in: ipp, at: 1, name: "ImagePositionPatient", file: file)
            attributes.geometry.originZ = AttributeValueCoercion.number(in: ipp, at: 2, name: "ImagePositionPatient", file: file)
            attributes.geometry.isOriginDefined = true
        }

        if orientationIsUnknown {
            attributes.geometry.orientation.replaceSubrange(0..<6, with: repeatElement(0, count: 6))
        } else if let iop = detector.attributeArray(withName: "ImageOrientationPatient") {
            if try !Self.statedOrientation(of: detector).isEmpty {
                for j in 0..<6 { attributes.geometry.orientation[j] = 0 }
                readCosines(iop, name: "ImageOrientationPatient")
            } else if attributes.geometry.orientation[0..<6].allSatisfy({ $0 == 0 }) {
                // Neither the detector nor the object says: an axial image.
                attributes.geometry.orientation.replaceSubrange(0..<6, with: [1, 0, 0, 0, 1, 0])
            }
        }

        // Spacing Between Slices is measured along the normal of the first
        // slice, and its sign says to which side the others lie.
        let step = attributes.geometry.spacingBetweenSlices != 0 ? attributes.geometry.spacingBetweenSlices : attributes.geometry.sliceThickness
        let origin = FramePosition.origin(ofPlaneAt: Double(place) * step,
                                          from: [attributes.geometry.originX, attributes.geometry.originY, attributes.geometry.originZ],
                                          normal: FramePosition.normal(ofOrientation: attributes.geometry.orientation))
        attributes.geometry.originX = origin[0]
        attributes.geometry.originY = origin[1]
        attributes.geometry.originZ = origin[2]
    }

    /// The Image Orientation (Patient) of a detector; empty when it has none, or
    /// one of zeros, which states nothing.
    private static func statedOrientation(of detector: DICOMAttributeSource) throws -> [Float] {
        let cosines = try (detector.attributeArray(withName: "ImageOrientationPatient") ?? []).map { try ParsedValue.float($0) }
        return cosines.allSatisfy { $0 == 0 } ? [] : cosines
    }

    /// Philips writes its SUV scale factor in a private element, which comes as
    /// bytes from an Implicit VR file, or from one whose element passed through
    /// a system that did not know it and is marked UN. Bytes that are not a
    /// number are logged, and only a positive factor is taken.
    public mutating func readPhilipsFactor(from dataset: DICOMAttributeSource) {
        guard let value = dataset.attributeValue(forKey: "7053,1000") else { return }
        do {
            let factor = try ParsedValue.number(value).map { Float($0) } ?? ParsedValue.float(value)
            if factor.isFinite && factor > 0 { attributes.suv.philipsFactor = factor }
        } catch let exception as AttributeReadException {
            NSLog("philipsFactor exception")
            NSLog("%@", exception.reason)
        } catch {
            NSLog("philipsFactor exception")
        }
    }
}
