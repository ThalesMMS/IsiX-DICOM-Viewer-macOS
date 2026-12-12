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

extension CTStructureTrace.Result {
    /// These labels belong to the verified CT plans. The fine plan and
    /// the extended plan share the first 24 entries, including laterality.
    public var localizedName: String? { Self.localizedName(for: label) }

    /// Names that appeared in automatic brush archives before they carried
    /// an explicit structure identifier.
    public static let localizedAnatomy = Set((UInt8(1)...117).compactMap(localizedName(for:)))

    static func localizedName(for label: UInt8) -> String? {
        switch label {
        case 1: return NSLocalizedString("Spleen", comment: "CT anatomy")
        case 2: return NSLocalizedString("Right kidney", comment: "CT anatomy")
        case 3: return NSLocalizedString("Left kidney", comment: "CT anatomy")
        case 4: return NSLocalizedString("Gallbladder", comment: "CT anatomy")
        case 5: return NSLocalizedString("Liver", comment: "CT anatomy")
        case 6: return NSLocalizedString("Stomach", comment: "CT anatomy")
        case 7: return NSLocalizedString("Pancreas", comment: "CT anatomy")
        case 8: return NSLocalizedString("Right adrenal gland", comment: "CT anatomy")
        case 9: return NSLocalizedString("Left adrenal gland", comment: "CT anatomy")
        case 10: return NSLocalizedString("Left upper lung lobe", comment: "CT anatomy")
        case 11: return NSLocalizedString("Left lower lung lobe", comment: "CT anatomy")
        case 12: return NSLocalizedString("Right upper lung lobe", comment: "CT anatomy")
        case 13: return NSLocalizedString("Right middle lung lobe", comment: "CT anatomy")
        case 14: return NSLocalizedString("Right lower lung lobe", comment: "CT anatomy")
        case 15: return NSLocalizedString("Esophagus", comment: "CT anatomy")
        case 16: return NSLocalizedString("Trachea", comment: "CT anatomy")
        case 17: return NSLocalizedString("Thyroid gland", comment: "CT anatomy")
        case 18: return NSLocalizedString("Small intestine", comment: "CT anatomy")
        case 19: return NSLocalizedString("Duodenum", comment: "CT anatomy")
        case 20: return NSLocalizedString("Colon", comment: "CT anatomy")
        case 21: return NSLocalizedString("Urinary bladder", comment: "CT anatomy")
        case 22: return NSLocalizedString("Prostate", comment: "CT anatomy")
        case 23: return NSLocalizedString("Left renal cyst", comment: "CT anatomy")
        case 24: return NSLocalizedString("Right renal cyst", comment: "CT anatomy")
        case 25: return NSLocalizedString("Sacrum", comment: "CT anatomy")
        case 26...50:
            let level: String
            switch Int(label) {
            case 26: level = "S1"
            case 27...31: level = "L\(32 - Int(label))"
            case 32...43: level = "T\(44 - Int(label))"
            default: level = "C\(51 - Int(label))"
            }
            return String(format: NSLocalizedString("Vertebra %@", comment: "CT anatomy"), level)
        case 51: return NSLocalizedString("Heart", comment: "CT anatomy")
        case 52: return NSLocalizedString("Aorta", comment: "CT anatomy")
        case 53: return NSLocalizedString("Pulmonary vein", comment: "CT anatomy")
        case 54: return NSLocalizedString("Brachiocephalic trunk", comment: "CT anatomy")
        case 55: return NSLocalizedString("Right subclavian artery", comment: "CT anatomy")
        case 56: return NSLocalizedString("Left subclavian artery", comment: "CT anatomy")
        case 57: return NSLocalizedString("Right common carotid artery", comment: "CT anatomy")
        case 58: return NSLocalizedString("Left common carotid artery", comment: "CT anatomy")
        case 59: return NSLocalizedString("Left brachiocephalic vein", comment: "CT anatomy")
        case 60: return NSLocalizedString("Right brachiocephalic vein", comment: "CT anatomy")
        case 61: return NSLocalizedString("Left atrial appendage", comment: "CT anatomy")
        case 62: return NSLocalizedString("Superior vena cava", comment: "CT anatomy")
        case 63: return NSLocalizedString("Inferior vena cava", comment: "CT anatomy")
        case 64: return NSLocalizedString("Portal and splenic veins", comment: "CT anatomy")
        case 65: return NSLocalizedString("Left iliac artery", comment: "CT anatomy")
        case 66: return NSLocalizedString("Right iliac artery", comment: "CT anatomy")
        case 67: return NSLocalizedString("Left iliac vein", comment: "CT anatomy")
        case 68: return NSLocalizedString("Right iliac vein", comment: "CT anatomy")
        case 69: return NSLocalizedString("Left humerus", comment: "CT anatomy")
        case 70: return NSLocalizedString("Right humerus", comment: "CT anatomy")
        case 71: return NSLocalizedString("Left scapula", comment: "CT anatomy")
        case 72: return NSLocalizedString("Right scapula", comment: "CT anatomy")
        case 73: return NSLocalizedString("Left clavicle", comment: "CT anatomy")
        case 74: return NSLocalizedString("Right clavicle", comment: "CT anatomy")
        case 75: return NSLocalizedString("Left femur", comment: "CT anatomy")
        case 76: return NSLocalizedString("Right femur", comment: "CT anatomy")
        case 77: return NSLocalizedString("Left hip bone", comment: "CT anatomy")
        case 78: return NSLocalizedString("Right hip bone", comment: "CT anatomy")
        case 79: return NSLocalizedString("Spinal cord", comment: "CT anatomy")
        case 80: return NSLocalizedString("Left gluteus maximus", comment: "CT anatomy")
        case 81: return NSLocalizedString("Right gluteus maximus", comment: "CT anatomy")
        case 82: return NSLocalizedString("Left gluteus medius", comment: "CT anatomy")
        case 83: return NSLocalizedString("Right gluteus medius", comment: "CT anatomy")
        case 84: return NSLocalizedString("Left gluteus minimus", comment: "CT anatomy")
        case 85: return NSLocalizedString("Right gluteus minimus", comment: "CT anatomy")
        case 86: return NSLocalizedString("Left deep back muscles", comment: "CT anatomy")
        case 87: return NSLocalizedString("Right deep back muscles", comment: "CT anatomy")
        case 88: return NSLocalizedString("Left iliopsoas", comment: "CT anatomy")
        case 89: return NSLocalizedString("Right iliopsoas", comment: "CT anatomy")
        case 90: return NSLocalizedString("Brain", comment: "CT anatomy")
        case 91: return NSLocalizedString("Skull", comment: "CT anatomy")
        case 92...103: return String(format: NSLocalizedString("Left rib %ld", comment: "CT anatomy"), Int(label) - 91)
        case 104...115: return String(format: NSLocalizedString("Right rib %ld", comment: "CT anatomy"), Int(label) - 103)
        case 116: return NSLocalizedString("Sternum", comment: "CT anatomy")
        case 117: return NSLocalizedString("Costal cartilages", comment: "CT anatomy")
        default: return nil
        }
    }
}
