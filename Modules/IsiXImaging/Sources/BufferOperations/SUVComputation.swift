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

/// Whether a PET image's values can be read as SUV, and the injected dose
/// decay-corrected to the acquisition (PS 3.3 C.8.9.1, C.8.9.2).
public enum SUVComputation {
    /// The dose and decay factor after correction.
    ///
    /// ADMIN refers to the administration. START needs the activity remaining
    /// at acquisition. NONE needs a frame-specific effective time that this
    /// interface cannot establish. Zero is the legacy unavailable sentinel.
    ///
    /// A dynamic study is injected as its acquisition starts, or during it.
    /// The pixels are still corrected to the start, so the dose is taken back
    /// to it: more than was injected. That holds up to `acquisitionEnd`, the
    /// end of the last frame of the series; an injection after it, or not
    /// before `acquisition` when the end is unknown, is a wrong time.
    public static func correctedDose(decayCorrection: String?, dose: Float, halflife: Float, injection: Date?, acquisition: Date?,
                                     acquisitionEnd: Date? = nil) -> (dose: Float, decayFactor: Float?) {
        guard dose.isFinite, dose > 0 else { return (0, nil) }
        if decayCorrection == "ADMIN" { return (dose, 1) }
        guard decayCorrection == "START", let injection, let acquisition else { return (0, nil) }
        let elapsed = Float(acquisition.timeIntervalSince(injection))
        let injectedInTime = elapsed > 0 || acquisitionEnd.map { !(injection > $0) } == true
        guard halflife.isFinite, halflife > 0, elapsed.isFinite, injectedInTime else { return (0, nil) }
        // Float arithmetic in the exponent, the exponential and the product in double.
        let corrected = Float(Double(dose) * exp(Double(-elapsed * logf(2) / halflife)))
        return (corrected.isFinite ? corrected : 0, nil)
    }

    /// What deciding whether an image has SUV found: whether it has, and
    /// whether the dose correction has to run first (ADMIN).
    public struct Availability: Equatable, Sendable {
        public let hasSUV: Bool
        public let correctsDose: Bool
    }

    /// An image has SUV when its values are activity concentrations (BQML, or
    /// Philips CNTS with a scale factor), its decay correction is one SUV can
    /// undo, it has a dose, and it is not colour.
    public static func availability(units: String?, decayCorrection: String?, philipsFactor: Float, decayFactor: Float,
                                    halflife: Float, hasInjectionAndAcquisition: Bool, dose: Float,
                                    isRGB: Bool) -> Availability {
        let none = Availability(hasSUV: false, correctsDose: false)
        if units == "CNTS" {
            return Availability(hasSUV: philipsFactor.isFinite && philipsFactor > 0 && !isRGB, correctsDose: false)
        }
        guard units == "BQML", decayCorrection == "START" || decayCorrection == "ADMIN" else { return none }
        let corrects = decayCorrection == "ADMIN"
        if !corrects {
            guard decayFactor.isFinite, decayFactor > 0, halflife.isFinite, halflife > 0,
                  hasInjectionAndAcquisition else { return none }
        }
        return Availability(hasSUV: dose.isFinite && dose > 0 && !isRGB, correctsDose: corrects)
    }

    /// The factor that converts the image's values to SUV, once they have
    /// been converted; one before.
    public static func appliedFactor(converted: Bool, factor: Float) -> Float {
        converted ? factor : 1
    }

    /// `-[date timeIntervalSinceDate: other]` as Objective-C answered it: zero
    /// when `date` is nil, and measured from the reference date when `other` is.
    static func interval(_ date: Date?, since other: Date?) -> Double {
        guard let date else { return 0 }
        return date.timeIntervalSinceReferenceDate - (other?.timeIntervalSinceReferenceDate ?? 0)
    }
}
