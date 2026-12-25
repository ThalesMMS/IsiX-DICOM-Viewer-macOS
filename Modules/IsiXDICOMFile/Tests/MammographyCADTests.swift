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
import Testing
import IsiXImaging
import IsiXDICOMFile

private final class CADItem: NSObject, DICOMAttributeSource {
    var fields: [String: Any]
    init(_ fields: [String: Any]) { self.fields = fields }
    func attributeValue(withName name: String) -> Any? { fields[name] }
    func attributeArray(withName name: String) -> [Any]? { fields[name] as? [Any] }
    func attributeValue(forKey key: String) -> Any? { nil }
    func attributeArray(forKey key: String) -> [Any]? { nil }
    func sequenceItems(withName name: String) -> Any? { fields[name] }
}

struct MammographyCADTests {
    private func code(_ value: String) -> [CADItem] {
        [CADItem(["CodingSchemeDesignator": "DCM", "CodeValue": value])]
    }

    private func image(_ uid: String = "1.3", frames: [String]? = nil) -> CADItem {
        let sop = CADItem(["ReferencedSOPInstanceUID": uid, "ReferencedSOPClassUID": "7"])
        sop.fields["ReferencedFrameNumber"] = frames
        return CADItem(["ValueType": "IMAGE", "ReferencedSOPSequence": [sop]])
    }

    private func shape(_ role: String, _ data: [Double], _ index: Int) -> CADItem {
        let ref = CADItem(["RelationshipType": "SELECTED FROM", "ReferencedContentItemIdentifier": [1, 1, index]])
        return CADItem(["ValueType": "SCOORD", "RelationshipType": "HAS PROPERTIES",
                        "ConceptNameCodeSequence": code(role), "ContentSequence": [ref],
                        "GraphicType": role == "111010" ? "POINT" : "POLYLINE", "GraphicData": data])
    }

    private func center(_ column: Double, image: Int = 1) -> CADItem {
        shape("111010", [column + 0.5, 80.5], image)
    }

    private func intent(_ value: String) -> CADItem {
        CADItem(["ValueType": "CODE", "RelationshipType": "HAS CONCEPT MOD",
                 "ConceptNameCodeSequence": code("111056"), "ConceptCodeSequence": code(value)])
    }

    private func finding(_ shapes: [CADItem], mode: String = "111150") -> CADItem {
        CADItem(["ValueType": "CODE", "ConceptNameCodeSequence": code("111059"),
                 "ContentSequence": [intent(mode)] + shapes])
    }

    private func group(_ children: [CADItem], mode: String = "111150", composite: Bool = false) -> CADItem {
        CADItem(["ValueType": composite ? "CODE" : "CONTAINER",
                 "ConceptNameCodeSequence": code(composite ? "111015" : "111034"),
                 "ContentSequence": [intent(mode)] + children])
    }

    private func cad(_ images: [CADItem], _ findings: [CADItem], expectedInstance: String? = nil) -> MammographyCAD {
        let library = CADItem(["ConceptNameCodeSequence": code("111028"), "ContentSequence": images])
        return MammographyCAD(CADItem(["SOPClassUID": MammographyCAD.storage, "SOPInstanceUID": "1.4",
                                      "ConceptNameCodeSequence": code("111036"), "ContentSequence": [library] + findings]),
                              expectedInstance: expectedInstance)
    }

    private func report(intent: String = "111150", frames: [String]? = ["2"], link: Int = 2,
                        points: [Double] = [0.5, 0.5]) -> MammographyCAD {
        cad([image("1.2"), image(frames: frames)],
            [finding([shape("111010", points, 2), shape("111041", [1, 2, 3, 4, 1, 2], link)], mode: intent)])
    }

    @Test func followsOnlyTheReferencedImageAndFrame() throws {
        let marks = report().marks
        #expect(marks.count == 2)
        let center = try #require(marks.first)
        #expect(center.points == [CGPoint(x: 0.5, y: 0.5)])
        #expect(marks.last?.points == [CGPoint(x: 1, y: 2), CGPoint(x: 3, y: 4), CGPoint(x: 1, y: 2)])
        for mark in marks {
            #expect(mark.matches(sopClass: "7", instance: "1.3", frameIndex: 1, count: 2, width: 10, height: 10))
            #expect(!mark.matches(sopClass: "7", instance: "1.2", frameIndex: 1, count: 2, width: 10, height: 10))
            #expect(!mark.matches(sopClass: "7", instance: "1.3", frameIndex: 0, count: 2, width: 10, height: 10))
            #expect(!mark.matches(sopClass: "8", instance: "1.3", frameIndex: 1, count: 2, width: 10, height: 10))
        }
        let unframed = try #require(report(frames: nil).marks.first)
        #expect(unframed.matches(sopClass: "7", instance: "1.3", frameIndex: 0, count: 2, width: 10, height: 10))
        #expect(!unframed.matches(sopClass: "7", instance: "1.3", frameIndex: 2, count: 2, width: 10, height: 10))
        #expect(unframed.matches(sopClass: "7", instance: "1.3", frameIndex: 0, count: 1, width: 10, height: 10))
    }

    @Test func refusesConflictsAndInvalidCoordinates() {
        #expect(report(link: 1).marks.isEmpty)
        #expect(report(link: 3).rejected == [.reference])
        #expect(report(intent: "111152").marks.isEmpty)
        for invalid in [[], ["0"], ["-1"], ["1", "bad"], ["2", "0"]] {
            #expect(report(frames: invalid).rejected == [.reference])
        }
        #expect(report(points: [Double.nan, 1]).rejected == [.geometry])
        #expect(report(points: [0]).rejected == [.geometry])
        #expect(report(points: [0]).marks.isEmpty)
        #expect(report(intent: "111151").marks.count == 2)
    }

    private func frame(_ index: Int?, count: Int = 4, width: Int = 256) -> MammographyCAD.Frame {
        MammographyCAD.Frame(index: index, count: count, width: width, height: 256)
    }

    @Test func countsReportFilesIndependentlyOfRenderedPages() {
        let pages: [(path: String?, instance: String?)] = Array(repeating: ("first.dcm", "1.4"), count: 3)
        let one = MammographyCAD.ReportFiles(pages: pages)
        #expect(one.instancesByPath == ["first.dcm": "1.4"])
        #expect(!one.hasMissingReports(readCount: 1))
        let two = MammographyCAD.ReportFiles(pages: pages + [("second.dcm", "1.5")])
        #expect(!two.hasMissingReports(readCount: 2))
        #expect(two.hasMissingReports(readCount: 1))
        let missing = MammographyCAD.ReportFiles(pages: pages + [(nil, "1.5")])
        #expect(missing.hasMissingReports(readCount: 1))
        let conflict = MammographyCAD.ReportFiles(pages: pages + [("first.dcm", "1.5")])
        #expect(conflict.instancesByPath.isEmpty)
        #expect(conflict.hasMissingReports(readCount: 0))
        let valid = finding([center(40)])
        #expect(cad([image()], [valid], expectedInstance: "1.4").marks.count == 1)
        let stale = cad([image()], [valid], expectedInstance: "1.5")
        #expect(stale.rejected == [.reference])
        #expect(stale.marks.isEmpty)
    }

    @Test func selectsSingleSubsetAndWholeInstanceByFrameNumber() throws {
        let result = cad([image(frames: ["2"]), image(frames: ["1", "3"]), image()], [
            finding([center(40)]), finding([center(90, image: 2)]), finding([center(140, image: 3)])
        ])
        #expect(result.rejected.isEmpty)
        let order = [3, 1, 0, 2]
        let rows = order.map { frame($0) }
        var columns = Array(repeating: [Int](), count: order.count)
        for finding in result.findings {
            let positions = try finding.targetIndices(sopClass: "7", in: rows).get()
            let point = try #require(finding.marks.first?.points.first)
            for position in positions { columns[order[position]].append(Int(point.x)) }
        }
        #expect(columns == [[90, 140], [40, 140], [90, 140], [140]])
    }

    @Test func rejectsMissingAndAmbiguousFramesWithoutSubstitution() throws {
        let subset = try #require(report(frames: ["1", "3"]).findings.first)
        let all = try #require(report(frames: nil).findings.first)
        let pair = [frame(2), frame(0)]
        #expect(subset.targetIndices(sopClass: "7", in: pair) == .success([0, 1]))
        #expect(subset.targetIndices(sopClass: "8", in: pair) == .failure(.reference))
        #expect(all.targetIndices(sopClass: "7", in: pair) == .failure(.reference))
        #expect(all.targetIndices(sopClass: "7", in: [frame(nil, count: 1)]) == .success([0]))
        for invalid in [[], [frame(0), frame(1)], [frame(2), frame(2)], pair + [frame(0)],
                        [frame(nil), frame(2)], [frame(0), frame(2, count: 3)], [frame(0), frame(3, count: 4)]] {
            #expect(subset.targetIndices(sopClass: "7", in: invalid) == .failure(.reference))
        }
        let invalid = try #require(report(frames: ["1", "5"]).findings.first)
        #expect(invalid.targetIndices(sopClass: "7", in: pair) == .failure(.reference))
        let badOutline = [frame(0), frame(2, width: 2)]
        #expect(subset.targetIndices(sopClass: "7", in: badOutline) == .failure(.geometry))
    }

    private func made(from uid: String = "1.3", sopClass: String = "7", preserved: String? = nil,
                      frames: [String]? = nil) throws -> MammographyCAD.SourceImage {
        let item = CADItem(["ReferencedSOPInstanceUID": uid, "ReferencedSOPClassUID": sopClass])
        item.fields["SpatialLocationsPreserved"] = preserved
        item.fields["ReferencedFrameNumber"] = frames
        let other = CADItem(["ReferencedSOPInstanceUID": "1.2", "ReferencedSOPClassUID": "7"])
        let all = MammographyCAD.SourceImage.all(of: CADItem(["SourceImageSequence": [other, item, CADItem([:])]]))
        #expect(all.map(\.instance) == ["1.2", uid])
        return try #require(all.last)
    }

    @Test func followsTheImageReadToTheOneItWasMadeFrom() throws {
        let finding = try #require(cad([image()], [finding([center(40)])]).findings.first)
        let raw = frame(nil, count: 1), shown = [frame(nil, count: 1)]
        // The image read has a SOP class and an instance of its own: citing it directly fails.
        #expect(finding.targetIndices(sopClass: "9", in: shown) == .failure(.reference))
        #expect(MammographyCAD.SourceImage.all(of: CADItem([:])).isEmpty)
        for preserved in [nil, "", "YES"] {
            #expect(try finding.targetIndices(derivedFrom: made(preserved: preserved), original: raw, in: shown) == .success([0]))
        }
        for moved in ["NO", "REORIENTED_ONLY"] {
            #expect(try finding.targetIndices(derivedFrom: made(preserved: moved), original: raw, in: shown) == .failure(.geometry))
        }
        #expect(try finding.targetIndices(derivedFrom: made(), original: raw, in: [frame(nil, count: 1, width: 255)]) == .failure(.geometry))
        #expect(try finding.targetIndices(derivedFrom: made(from: "1.5"), original: raw, in: shown) == .failure(.reference))
        #expect(try finding.targetIndices(derivedFrom: made(sopClass: "8"), original: raw, in: shown) == .failure(.reference))
        // One frame of a stack is not the stack.
        #expect(try finding.targetIndices(derivedFrom: made(), original: frame(0), in: shown) == .failure(.reference))
        #expect(try finding.targetIndices(derivedFrom: made(frames: ["2"]), original: nil, in: shown) == .failure(.reference))
        #expect(try finding.targetIndices(derivedFrom: made(frames: ["1"]), original: raw, in: shown) == .success([0]))
    }

    @Test func checksTheSizeByTheLibraryWhenTheSourceIsNotInTheStudy() throws {
        func number(_ name: String, _ value: String) -> CADItem {
            CADItem(["ValueType": "NUM", "ConceptNameCodeSequence": code(name),
                     "MeasuredValueSequence": [CADItem(["NumericValue": [value]])]])
        }
        func result(_ library: [CADItem]) throws -> Result<[Int], MammographyCAD.Rejection> {
            let cited = image()
            cited.fields["ContentSequence"] = library
            let found = try #require(cad([cited], [finding([center(40)])]).findings.first)
            return try found.targetIndices(derivedFrom: made(), original: nil, in: [frame(nil, count: 1, width: 200)])
        }
        #expect(try result([number("110910", "256"), number("110911", "200")]) == .success([0]))
        #expect(try result([number("110910", "200"), number("110911", "256")]) == .failure(.geometry))
        #expect(try result([]) == .failure(.reference))
        #expect(try result([number("110910", "256")]) == .failure(.reference))
    }

    @Test func respectsIntentThroughImpressionsAndCompositeFeatures() {
        let required = finding([center(40)])
        let optional = finding([center(65)], mode: "111151")
        let permitted = cad([image()], [group([required, optional]), group([optional], mode: "111151")])
        #expect(permitted.rejected.isEmpty)
        #expect(permitted.marks.count == 3)
        let denied = group([required, optional], mode: "111152")
        let optionalParent = group([required], mode: "111151")
        let nested = group([group([optional], mode: "111152", composite: true)])
        let inconsistent = group([group([optional], composite: true)], mode: "111151")
        let missing = group([required])
        missing.fields["ContentSequence"] = [required]
        for invalid in [denied, optionalParent, nested, inconsistent, missing, group([required, intent("111150")]),
                        group([optional], mode: "unknown"), finding([center(140)], mode: "111152")] {
            let result = cad([image()], [invalid])
            #expect(result.rejected == [.intent])
            #expect(result.marks.isEmpty)
        }
    }

    @Test func requiresOneCenterAndKeepsValidSiblings() {
        let outline = shape("111041", [1, 2, 3, 4, 1, 2], 1)
        let other = shape("111041", [206, 130, 225, 130, 225, 150, 206, 150, 206, 130], 2)
        let quality = finding([])
        quality.fields["ConceptCodeSequence"] = code("111101")
        #expect(cad([image()], [quality]).rejected.isEmpty)
        for invalid in [[], [center(165), center(190)], [outline], [center(165), outline, outline],
                        [center(165), shape("111041", [1, 2, 3], 1)]] {
            let result = cad([image()], [finding(invalid)])
            #expect(result.rejected == [.geometry])
            #expect(result.marks.isEmpty)
        }
        let result = cad([image(), image("1.2")], [
            group([finding([center(40)])]),
            group([finding([center(65)], mode: "111151")], mode: "111151"),
            group([finding([center(90)]), finding([center(115)], mode: "111151")], mode: "111152"),
            group([finding([center(140)], mode: "111152"), finding([center(165), center(190)]), finding([outline]),
                   finding([center(215, image: 2), other]), finding([center(225), other])])
        ])
        #expect(result.rejected == [.reference, .geometry, .intent])
        #expect(result.marks.map(\.instance) == ["1.3", "1.3", "1.2", "1.2"])
        #expect(result.marks.map { $0.points.first?.x } == [40.5, 65.5, 215.5, 206])
    }
}
