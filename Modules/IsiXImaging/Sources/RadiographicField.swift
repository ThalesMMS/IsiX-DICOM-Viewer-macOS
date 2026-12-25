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

/// Keep detector coordinates in their DICOM convention until the consumer
/// maps them to its own pixel indexing. Unknown shapes must remain explicit.
public struct RadiographicField: Equatable, Sendable {
    public let orientation: [String]
    public let apertures: [String:[Int]]

    /// The values of Patient Orientation (0020,0020), of an image of any modality.
    static func patientOrientation(_ data: DICOMAttributeSource) -> [String] {
        (data.attributeArray(withName:"PatientOrientation") as? [String] ?? []).map {
            $0.trimmingCharacters(in:.whitespaces).uppercased()
        }
    }

    static func read(_ data: DICOMAttributeSource) -> Self? {
        guard let modality = data.attributeValue(withName:"Modality") as? String,
              ["DX","CR","XR"].contains(modality) else { return nil }
        let orientation = patientOrientation(data)
        let raw = data.attributeArray(forKey:"0018,1700") ?? []
        var apertures = [String:[Int]]()
        for shape in raw {
            let name = (shape as? String)?.trimmingCharacters(in:.whitespaces).uppercased() ?? ""
            let tags: [String]
            switch name {
            case "RECTANGULAR": tags = ["1702","1704","1706","1708"]
            case "CIRCULAR": tags = ["1710","1712"]
            case "POLYGONAL": tags = ["1720"]
            default: apertures["UNKNOWN"] = []; continue
            }
            var coordinates = [Int]()
            for tag in tags {
                guard let values = data.attributeArray(forKey:"0018,"+tag),
                      tag == "1720" ? (6...2048).contains(values.count) && values.count.isMultiple(of:2) :
                        values.count == (tag == "1710" ? 2 : 1) else { coordinates = []; break }
                let numbers = values.compactMap { Int(String(describing:$0).trimmingCharacters(in:.whitespaces)) }
                guard numbers.count == values.count, numbers.allSatisfy({ Int32(exactly:$0) != nil }) else {
                    coordinates = []; break
                }
                coordinates += numbers
            }
            apertures[name] = apertures[name] == nil ? coordinates : []
        }
        return Self(orientation:orientation,apertures:apertures)
    }
}
