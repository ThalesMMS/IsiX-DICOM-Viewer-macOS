#!/usr/bin/env python3
"""Import a patient-space xyz centerline and match the interactive CPR path."""
from pathlib import Path
import subprocess
import tempfile
root = Path(__file__).resolve().parents[1]
code = r'''
import Foundation

func expect(_ ok: Bool, _ message: String) {
    precondition(ok, message)
}

func identity(from points: [(Double, Double, Double)]) -> String {
    let session = CurvedMPRPathSession()
    var packed: [NSNumber] = []
    for point in points {
        let decision = session.addPatientNodeX(point.0, y: point.1, z: point.2)
        expect(decision.accepted, "interactive node refused: \(decision.diagnosis)")
        packed.append(contentsOf: [NSNumber(value: point.0), NSNumber(value: point.1),
                                   NSNumber(value: point.2)])
    }
    expect(session.complete().phase == "complete", "interactive path must complete")
    return CPRCenterlineImport.viewIdentity(from: packed)
}

let interactivePoints = [(0.0, 0.0, 0.0), (10.0, 0.0, 0.0), (10.0, 8.0, 4.0)]
let interactiveID = identity(from: interactivePoints)

let text = """
# space=patient
# units=mm
0 0 0
10 0 0
10 8 4
"""
let imported = CPRCenterlineImport.importPatientSpaceText(text)
expect(imported.accepted && imported.phase == "complete",
       "patient-space file must complete: \(imported.diagnosis)")
expect(imported.space == "patient" && imported.nodeCount == 3,
       "imported nodes stay in patient space")
expect(imported.viewIdentity == interactiveID,
       "imported views must match the interactive centerline\n\(imported.viewIdentity)\n---\n\(interactiveID)")

let defaultSpace = CPRCenterlineImport.importPatientSpaceText("0 0 0\n10 0 0\n10 8 4\n")
expect(defaultSpace.accepted && defaultSpace.viewIdentity == interactiveID,
       "omitted space header defaults to patient millimetres")

let csv = CPRCenterlineImport.importPatientSpaceText("x,y,z\n0,0,0\n10,0,0\n10,8,4\n")
expect(csv.accepted && csv.viewIdentity == interactiveID, "csv patient nodes import")

for separator in [",", ";", "\t", " "] {
    let normals = "X,Y,Z,nx,ny,nz\n0,0,0,0,1,0\n10,0,0,0,0,1\n10,8,4,0,1,0\n"
        .replacingOccurrences(of: ",", with: separator)
    let path = CPRCenterlineImport.importPatientSpaceText(normals)
    expect(path.accepted && path.nodeCount == 3 && path.packedNodes == imported.packedNodes
           && path.viewIdentity == interactiveID, "normal columns must never become nodes")
}

for row in ["10,,5,2", "10,  ,5,2", "10,NA,5,2", ",10,5,2", "10,5,,2", "10,5",
            "10,5,inf,2", "10,5,nan,2", "10,5 4,,2", "10\t\t5\t2", "\t10\t5\t2"] {
    let path = CPRCenterlineImport.importPatientSpaceText(
        "x,y,z,radius\n0,0,0,1\n\(row)\n10,8,4,2\n11,9,5,3\n")
    expect(!path.accepted && path.nodeCount == 0 && path.packedNodes.isEmpty,
           "an invalid XYZ cell refuses the entire table: \(row)")
}

let commas = CPRCenterlineImport.importPatientSpaceText("0, 0, 0; 10, 0, 0; 10, 8, 4\n")
expect(commas.accepted && commas.viewIdentity == interactiveID,
       "semicolon groups are patient nodes")

for ending in ["", ";"] {
    let groups = CPRCenterlineImport.importPatientSpaceText("0 0 0; 10 0 0; 10 8 4\(ending)\n")
    expect(groups.accepted && groups.viewIdentity == interactiveID,
           "space-separated triples in semicolon groups import")
}
let damaged = CPRCenterlineImport.importPatientSpaceText("0,0,0; 10,,0; 10,8,4;\n0,2,4\n2,3,5\n")
expect(!damaged.accepted && damaged.packedNodes.isEmpty, "a missing packed coordinate is refused")

let oneLine = CPRCenterlineImport.importPatientSpaceText("0 0 0 10 0 0 10 8 4\n")
expect(oneLine.accepted && oneLine.viewIdentity == interactiveID,
       "one-line xyz triplets import")

let extra = CPRCenterlineImport.importPatientSpaceText("0 0 0 1.2\n10 0 0 1.1\n10 8 4 0.9\n")
expect(extra.accepted && extra.viewIdentity == interactiveID,
       "a radius column is ignored")

let lps = CPRCenterlineImport.importPatientSpaceText("# space=lps\n0 0 0\n10 0 0\n10 8 4\n")
expect(lps.accepted && lps.space == "patient" && lps.viewIdentity == interactiveID,
       "LPS is the DICOM patient frame")

let pixel = CPRCenterlineImport.importPatientSpaceText("# space=pixel\n0 0 0\n10 0 0\n10 8 4\n")
expect(!pixel.accepted && pixel.nodeCount == 0,
       "pixel space is refused: \(pixel.diagnosis)")
expect(pixel.diagnosis == "coordinates are not patient space",
       "pixel refusal keeps its diagnosis: \(pixel.diagnosis)")

let voxels = CPRCenterlineImport.importPatientSpaceText("# units=px\n0 0 0\n10 0 0\n10 8 4\n")
expect(!voxels.accepted && voxels.diagnosis == "coordinates are not patient millimetres",
       "pixel units are refused")

for unit in ["MM", "millimeters", "millimetre", "millimeter", "millimetres"] {
    let path = CPRCenterlineImport.importPatientSpaceText("// Unit = \(unit) \n0 0 0\n10 0 0\n10 8 4\n")
    expect(path.accepted && path.viewIdentity == interactiveID, "millimetre unit: \(unit)")
}
for metadata in ["# units=cm", "unit=m", "# units=voxel", "// unit=unknown", "units= ",
                 "# units=cm\n# units=mm"] {
    let path = CPRCenterlineImport.importPatientSpaceText("\(metadata)\n0 0 0\n1 0 0\n1 0.8 0.4\n")
    expect(!path.accepted && path.nodeCount == 0 && path.packedNodes.isEmpty
           && path.diagnosis == "coordinates are not patient millimetres",
           "unsupported units must refuse the entire path: \(metadata)")
}

// A spreadsheet in a language with a decimal comma.
let decimals = [[10.5, 20.3, 30.1], [11.5, 21.0, 31.1], [12.5, 22.3, -32.0]]
let decimalNodes = decimals.joined().map { NSNumber(value: $0) }
for header in ["", "x y z\n"] {
    for separator in [";", "; ", "\t", " "] {
        let rows = decimals.map { $0.map { "\($0)".replacingOccurrences(of: ".", with: ",") }.joined(separator: separator) }
        let text = header.replacingOccurrences(of: " ", with: separator) + rows.joined(separator: "\r\n") + "\n"
        let path = CPRCenterlineImport.importPatientSpaceText(text)
        expect(path.accepted && path.packedNodes == decimalNodes, "decimal commas: \(text) gave \(path.packedNodes)")
    }
}
for (text, nodes) in [("10;20;30;1,5;2\n11;21;31;1,5;2\n12;22;32;1,5;2\n", [10, 20, 30, 11, 21, 31, 12, 22, 32]),
                      ("x;y;z;note\n10,5;1;2;a, b\n11,5;1;2;c. 1,5\n12,5;1;2;\n", [10.5, 1, 2, 11.5, 1, 2, 12.5, 1, 2]),
                      ("1,5 2 3; 4 5,5 6; 7 8 9,5\n", [1.5, 2, 3, 4, 5.5, 6, 7, 8, 9.5]),
                      // Commas that separate, as before.
                      ("0,0,0; 10,0,0; 10,8,4\n", [0, 0, 0, 10, 0, 0, 10, 8, 4]),
                      ("0 0 0,10 0 0,10 8 4\n", [0, 0, 0, 10, 0, 0, 10, 8, 4]),
                      ("0.5,0,0; 10,0.5,0; 10,8,4\n", [0.5, 0, 0, 10, 0.5, 0, 10, 8, 4]),
                      ("x,y,z,note\n0,0,0,a b\n10,0,0,c d\n10,8,4,e\n", [0, 0, 0, 10, 0, 0, 10, 8, 4])] {
    let path = CPRCenterlineImport.importPatientSpaceText(text)
    expect(path.accepted && path.packedNodes == nodes.map { NSNumber(value: $0) }, "\(text) gave \(path.packedNodes)")
}
for text in ["10,5;20.3;30,1\n11,5;21,3;31,1\n12,5;22,3;32,1\n", "10.5;20.3;30.1\n11,5;21,3;31,1\n12.5;22.3;32.1\n",
             "x\ty\tz\n10,5\t20,3\t30,1\n11.5\t21.3\t31.1\n12,5\t22,3\t32,1\n", "1.010,5;2;3\n1.011,5;2;3\n1.012,5;2;3\n",
             "10,5;20,3;30,1\n11,5;21,3\n12,5;22,3;32,1\n13;23;33\n", "10,5;20,3;30,1\n0,0,0\n12,5;22,3;32,1\n13;23;33\n"] {
    let path = CPRCenterlineImport.importPatientSpaceText(text)
    expect(!path.accepted && path.packedNodes.isEmpty, "decimal marks mixed or a damaged row: \(text) gave \(path.packedNodes)")
}

let short = CPRCenterlineImport.importPatientSpaceText("0 0 0\n10 0 0\n")
expect(!short.accepted && short.diagnosis == "need at least 3 nodes",
       "two nodes cannot produce CPR views")

let nan = CPRCenterlineImport.importPatientSpaceText("0 0 0\n10 nan 0\n10 8 4\n")
expect(!nan.accepted && nan.nodeCount == 0, "NaN refuses the whole file")

let coincident = CPRCenterlineImport.importPatientSpaceText("0 0 0\n10 0 0\n10 0 0\n10 8 4\n")
expect(coincident.accepted && coincident.nodeCount == 3 && coincident.viewIdentity == interactiveID,
       "a coincident node is skipped like the interactive path")

let empty = CPRCenterlineImport.importPatientSpaceText("# space=patient\n")
expect(!empty.accepted, "an empty file is refused")

let malformed = CPRCenterlineImport.importPatientSpaceText("0 0\n10 0 0\n10 8 4\n")
expect(!malformed.accepted && malformed.diagnosis == "malformed centerline line",
       "a short line is refused")

// What the window tells the user: the reason, and the line of the file that has it.
func refusal(_ text: String) -> String {
    let result = CPRCenterlineImport.importPatientSpaceText(text)
    return "\(result.refusal.map { "\($0)" } ?? "taken") \(result.refusedLine.map { "\($0.number): \($0.text)" } ?? "-")"
}
for (text, told) in [("# made by hand\n\n# units=cm\n0 0 0\n1 0 0\n1 1 0\n", "notMillimetres 3: # units=cm"),
                     ("# space=voxel\r\n0 0 0\r\n1 0 0\r\n", "notPatientSpace 1: # space=voxel"),
                     ("frame=scanner\n0 0 0\n", "notPatientSpace 1: frame=scanner"),
                     ("id;x;y;z\n1;0;0;0\n", "malformedLine 1: id;x;y;z"),
                     ("\"x\",\"y\",\"z\"\n0,0,0\n", "malformedLine 1: \"x\",\"y\",\"z\""),
                     ("0 0 0\n\n  10 0\n10 8 4\n", "malformedLine 3: 10 0"),
                     ("0 0 0\n10 nan 0\n10 8 4\n", "notFinite -"), ("0 0 0\n10 0 0\n", "tooFewPoints -"), ("", "tooFewPoints -"),
                     ("0 0 0\n10 0 0\n10 8 4\n", "taken -")] {
    expect(refusal(text) == told, "\(told) is told as \(refusal(text))")
}

let roundTrip = CPRCenterlineImport.importPatientSpaceText(
    CPRCenterlineImport.patientSpaceText(from: imported.packedNodes))
expect(roundTrip.accepted && roundTrip.viewIdentity == interactiveID,
       "exported patient-space text reimports to the same views")

let artery = [
    (4.0, 16.0, 0.0), (8.0, 16.0, 6.0), (12.0, 16.0, 12.0),
    (18.0, 14.0, 18.0), (24.0, 12.0, 24.0), (28.0, 12.0, 30.0),
]
let arteryID = identity(from: artery)
let arteryText = """
# space=patient
4 16 0
8 16 6
12 16 12
18 14 18
24 12 24
28 12 30
"""
let arteryImport = CPRCenterlineImport.importPatientSpaceText(arteryText)
expect(arteryImport.accepted && arteryImport.nodeCount == 6,
       "volume-geometry centerline imports")
expect(arteryImport.viewIdentity == arteryID,
       "longer imported path matches the interactive session")
expect(arteryImport.viewIdentity.contains("transverse=0.5"),
       "imported views keep the CPR transverse default")
expect(arteryImport.viewIdentity.contains("spacing=2.0") || arteryImport.viewIdentity.contains("spacing=2"),
       "imported views keep the 2 mm transverse spacing")

print("PASS: patient-space xyz imports the same CPR views as the interactive centerline")
'''
with tempfile.TemporaryDirectory(prefix='horos-cpr-centerline-import-') as d:
    p = Path(d)
    (p / 'main.swift').write_text(code)
    subprocess.run([
        'xcrun', 'swiftc',
        str(root / 'Horos/Sources/CurvedMPRPath.swift'),
        str(root / 'Horos/Sources/CPRCenterlineImport.swift'),
        str(p / 'main.swift'), '-o', str(p / 'test')
    ], check=True)
    subprocess.run([str(p / 'test')], check=True)
