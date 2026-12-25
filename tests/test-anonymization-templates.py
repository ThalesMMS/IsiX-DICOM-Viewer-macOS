#!/usr/bin/env python3
"""Round-trip anonymization keys and resolve the sheet's sample file without opening the app."""

from pathlib import Path
import subprocess
import tempfile


root = Path(__file__).resolve().parents[1]
panel = (root / 'Horos/Sources/Anonymization.swift').read_text()
tag = root / 'Modules/IsiXDICOMFile/Sources/DICOMAttributeTag.swift'
start = panel.index('struct AnonymizationSelection {')
selection = panel[start:panel.index('\n}\n', start) + 2]
conversion = panel[panel.index('    private static let oldKeys:'):panel.index('    @objc(tagsArrayFromStringsArray:)')]
header = tag.read_text().split('import Foundation', 1)[0]
harness = header + r'''
import Foundation
import CoreData

class DicomImage: NSManagedObject {}

// The host dictionary maps repeating groups to one keyword, and knows
// nothing about the private elements selected by group and element.
@objc(HorosDICOMDictionaries) final class DictionaryHost: NSObject {
    @objc static func tagDictionary() -> NSDictionary {
        ["0010,0020": ["Description": "PatientID", "VR": "LO"],
         "6000,1500": ["Description": "OverlayLabel", "VR": "LO"],
         "6002,1500": ["Description": "OverlayLabel", "VR": "LO"]]
    }

    @objc static func tagForNameDictionary() -> NSDictionary {
        ["PatientID": "0010,0020", "OverlayLabel": "6000,1500"]
    }
}
''' + selection + '\nfinal class Anonymization: NSObject {\n' + conversion + r'''
}

let fields: [Any] = [[DICOMAttributeTag(group: 0x7777, element: 0x1001)],
                     [DICOMAttributeTag(group: 0x7777, element: 0x1002)],
                     [DICOMAttributeTag(group: 0x6000, element: 0x1500), "first"],
                     [DICOMAttributeTag(group: 0x6002, element: 0x1500), "second"],
                     [DICOMAttributeTag(group: 0x10, element: 0x20), "newID"]]
let saved = Anonymization.tagsValuesDictionary(from: fields)
precondition(saved as? [String: String] == ["7777,1001": "", "7777,1002": "",
            "OverlayLabel": "first", "6002,1500": "second", "PatientID": "newID"])
let data = try PropertyListSerialization.data(fromPropertyList: saved, format: .binary, options: 0)
let restored = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as! [String: Any]
let pairs = Anonymization.tagsValuesArray(from: restored) as! [[Any]]
let values = Dictionary(uniqueKeysWithValues: pairs.map {
    (($0[0] as! DICOMAttributeTag).stringValue!, $0[1] as! String)
})
precondition(values == ["7777,1001": "", "7777,1002": "", "6000,1500": "first",
                        "6002,1500": "second", "0010,0020": "newID"])
let labels = Set(pairs.map { Anonymization.fieldKey(for: $0[0] as! DICOMAttributeTag) })
precondition(labels == Set(saved.keys))
precondition(Anonymization.tag(from: "Patient's ID")?.stringValue == "0010,0020")
precondition(Anonymization.tag(from: "(7777,1001)")?.stringValue == "7777,1001")
precondition(Anonymization.tag(from: "Unknown") == nil)

let paths = ["one.dcm", "two.dcm", "three.dcm"]
let sample = AnonymizationSelection.templatePath(for:)
precondition(sample(AnonymizationSelection(paths: paths, images: [], teachingScope: [])) == paths[1])
precondition(sample([paths, []] as NSArray) == paths[1])
precondition(sample([["left", "right"]] as NSArray) == "right")
precondition(sample(AnonymizationSelection(paths: [], images: [], teachingScope: [])) == nil)
precondition(sample([] as NSArray) == nil)
precondition(sample([[]] as NSArray) == nil)
precondition(sample([[NSNull()]] as NSArray) == nil)
precondition(sample(nil) == nil)
print("PASS: private and repeating tags, legacy keys, typed and legacy selections, empty selections")
'''

with tempfile.TemporaryDirectory() as temporary:
    directory = Path(temporary)
    source = directory / 'main.swift'
    source.write_text(harness)
    executable = directory / 'check'
    subprocess.run(['xcrun', 'swiftc', tag, source, '-o', executable], check=True)
    subprocess.run([executable], check=True)
