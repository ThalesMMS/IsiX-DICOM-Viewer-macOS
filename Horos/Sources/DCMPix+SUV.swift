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
import IsiXDICOMFile
import IsiXImaging

/// The standardized uptake value of a PET image: the dose decay-corrected to
/// the reference of its series, whether the image has what an SUV needs, and
/// the parameters carried from another image. The arithmetic is IsiXImaging's SUVComputation.
extension DCMPix {

    /// The instant the dose of a START image decays to: the acquisition time
    /// given in place of the file's (the SUV sheet, a plugin), or else the one
    /// its whole series was corrected to. An image without its series has only
    /// its own acquisition.
    @nonobjc final var suvDecayTime: Date? {
        (acquisitionTimeIsGiven ? nil : suvDecayReference?.date) ?? horos_acquisitionTime as Date?
    }

    /// Gives `slices`, all those of a viewer in every phase, the instant their
    /// START series were corrected to, which takes a whole series to tell. A
    /// slice made from others keeps the one it was copied with: it can have
    /// the acquisition time of a single slice of the series. So does a slice
    /// of another viewer whose pixels were converted or whose values were
    /// edited with the one it has.
    @nonobjc static func settleDecayReferences(of slices: [DCMPix]) {
        let read = slices.filter { !$0.horos_generated || $0.suvDecayReference == nil }
        let references = SUVDecayReference.references(for: read.map(\.suvSource)) { DICOMCalendarDate.dicomDateTime($0) as NSDate? as Date? }
        for (pix, reference) in zip(read, references)
        where reference != nil && pix.suvDecayReference != reference && !pix.horos_SUVConverted && !pix.suvEdited {
            pix.horos_checking?.lock()
            defer { pix.horos_checking?.unlock() }
            pix.suvDecayReference = reference
            pix.placeInjectionOnReferenceDay()
            pix.computeTotalDoseCorrected()
            pix.checkSUV()
        }
    }

    /// Takes the acquisition time of `other`, what its dose decays to, and
    /// whether its times are the file's: after the injection time, if that is
    /// taken too.
    @nonobjc final func copyDecayTime(from other: DCMPix?) {
        acquisitionTime = other?.acquisitionTime
        acquisitionTimeIsGiven = other?.acquisitionTimeIsGiven ?? false
        injectionTimeIsGiven = other?.injectionTimeIsGiven ?? false
        suvDecayReference = other?.suvDecayReference
    }

    /// The dose decays from the injection to suvDecayTime for START, which the
    /// injection of a dynamic series may follow: only the whole series tells
    /// until when, so a slice without it needs an earlier injection. ADMIN
    /// uses the injected dose. Without a usable correction it is zero, which the
    /// SUV callers treat as "no SUV" rather than dividing by it.
    final func correctTotalDose() {
        horos_radionuclideTotalDoseCorrected = horos_radionuclideTotalDose
        SUVComputationBridge.correct(dose: &horos_radionuclideTotalDoseCorrected, decayFactor: &horos_decayFactor,
                                     decayCorrection: horos_decayCorrection as String?, halflife: horos_halflife,
                                     injection: horos_radiopharmaceuticalStartTime as Date?, acquisition: suvDecayTime,
                                     acquisitionEnd: suvDecayReference?.acquisitionEnd(for: horos_radiopharmaceuticalStartTime as Date?))
    }

    final func checkSUVParameters() {
        var correctsDose: ObjCBool = false
        let has = SUVComputationBridge.hasSUV(units: units, decayCorrection: decayCorrection, philipsFactor: horos_philipsFactor,
                                              decayFactor: horos_decayFactor, halflife: horos_halflife,
                                              injection: horos_radiopharmaceuticalStartTime as Date?,
                                              acquisition: horos_acquisitionTime as Date?, dose: radionuclideTotalDose,
                                              isRGB: horos_isRGB, correctsDose: &correctsDose)
        // ADMIN does not depend on the acquisition time.
        if correctsDose.boolValue { computeTotalDoseCorrected() }
        horos_hasSUV = has && !suvSource.multipleAdministrations &&
            (suvSource.suvType == nil || suvSource.suvType == "BW") &&
            (units == "CNTS" || (radionuclideTotalDoseCorrected.isFinite && radionuclideTotalDoseCorrected > 0))
    }

    /// Whether the values are SUV: a normalized or divided series that had
    /// been converted keeps the factor of the conversion, not its unit.
    @nonobjc final var valuesAreSUV: Bool { suvConverted && calculatedUnit == nil }

    /// The unit to write beside a value of the image, empty when none is known
    /// and for a colour picture, as a plane is in volume rendering.
    @nonobjc final func valueUnit(suv: String = "SUV") -> String {
        isRGB ? "" : PixelValueUnit.name(rescaleType: rescaleType, suvConverted: suvConverted, calculated: calculatedUnit, suv: suv)
    }

    /// Takes from `source`, an image of the series this one is cut from (a
    /// plane, a curved view, a section), what tells the unit of its values and
    /// no more: the range, the slope and the annotations of a slice are not
    /// those of the picture. Where a Real World Value Mapping measures the
    /// slices, the picture has the values they are shown with, which are not
    /// in the unit of the mapping, and has no unit to say.
    @nonobjc final func takeValueUnit(from source: DCMPix?) {
        let isMapped = source?.quantitativeFrame?.isMapped == true
        rescaleType = isMapped ? "" : source?.rescaleType ?? ""
        suvConverted = !isMapped && source?.suvConverted == true
        calculatedUnit = isMapped ? nil : source?.calculatedUnit
        factorPET2SUV = source?.factorPET2SUV ?? 1
        units = source?.units
        modalityString = source?.modalityString
    }

    /// A missing or unrepresentable scale must never reach display or pixel mutation.
    @nonobjc final var bodyWeightScale: Double? {
        // What the scale converts, activity, is what a calculated image no longer has.
        guard calculatedUnit == nil else { return nil }
        if !isRGB && suvSource.alreadyNormalized { return 1 }
        guard PETSUVConversion.canConvert(isRGB: isRGB, units: units, philipsFactor: philipsFactor,
                radionuclideTotalDoseCorrected: radionuclideTotalDoseCorrected,
                patientsWeight: patientsWeight, hasSUV: hasSUV) else { return nil }
        let scale = PETSUVConversion.factor(units: units, philipsFactor: philipsFactor, patientsWeight: patientsWeight,
            radionuclideTotalDoseCorrected: radionuclideTotalDoseCorrected, decayFactor: decayFactor)
        return Float(scale).isFinite && Float(scale) > 0 ? scale : nil
    }

    final func copySUV(from other: DCMPix?) {
        suvSource = other?.suvSource ?? SUVParameters()
        suvEdited = other?.suvEdited ?? false
        horos_philipsFactor = other?.philipsFactor ?? 0
        radiopharmaceuticalStartTime = other?.radiopharmaceuticalStartTime
        copyDecayTime(from: other)
        acquisitionDate = other?.acquisitionDate
        rescaleType = other?.rescaleType
        radionuclideTotalDose = other?.radionuclideTotalDose ?? 0
        radionuclideTotalDoseCorrected = other?.radionuclideTotalDoseCorrected ?? 0
        patientsWeight = other?.patientsWeight ?? 0
        units = other?.units
        displaySUVValue = other?.displaySUVValue ?? false
        suvConverted = other?.suvConverted ?? false
        calculatedUnit = other?.calculatedUnit
        valuesWereReplaced = other?.valuesWereReplaced ?? false
        factorPET2SUV = other?.factorPET2SUV ?? 0
        slope = other?.slope ?? 0
        decayCorrection = other?.decayCorrection
        maxValueOfSeries = other?.maxValueOfSeries ?? 0
        minValueOfSeries = other?.minValueOfSeries ?? 0
        decayFactor = other?.decayFactor ?? 0
        halflife = other?.halflife ?? 0
        horos_annotationsDictionary = other?.annotationsDictionary
        checkSUV()
    }
}
