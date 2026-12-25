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
import IsiXROI

/// The ROI interchange document as it is written and read.
struct ROIInterchangeDocumentTests {

    func reference(_ uid: String) -> [String: Any] {
        ["sopInstanceUID": uid, "frame": 0, "generated": NSNumber(value: 1),
         "imagePositionPatient": [0.0, 0.0, 0.0], "imageOrientationPatient": [1.0, 0.0, 0.0, 0.0, 1.0, 0.0],
         "pixelSpacing": [0.5, 0.5]]
    }

    func lengthPayload() -> [String: Any] {
        ["version": 1, "id": "L1", "a": [1.0, 2.0, 3.0], "b": [4.0, 5.0, 6.0], "series": "1.2.3",
         "frameOfReference": "1.2.3.4", "temporalIndex": 0, "referenceA": reference("1.2.3.5"), "referenceB": reference("1.2.3.6")]
    }

    func document(rois: [ROIInterchangeDocument.Region]) -> ROIInterchangeDocument {
        let image = ROIInterchangeDocument.Image(index: 2, temporalIndex: nil, sopInstanceUID: "1.2.3.5", frame: nil, instanceNumber: 3,
                                                 rows: 4, columns: 5, pixelSpacing: [0.5, 0.5], sliceThickness: nil, sliceLocation: 1.5,
                                                 imagePositionPatient: [0, 0, 1.5], imageOrientationPatient: nil, rois: rois)
        return ROIInterchangeDocument(version: ROIInterchangeDocument.version(for: [image]), generator: "IsiX DICOM Viewer 6.0",
                                      created: "2026-11-05T00:00:00Z", series: .init(seriesInstanceUID: "1.2.3", modality: "CT"),
                                      images: [image])
    }

    let polygon = ROIInterchangeDocument.Region(name: "A", type: "closedPolygon", typeCode: 11, comments: nil,
                                                points: [[1, 2], [3, 4.5]], pointsPatient: nil, volumeLength: nil, rect: nil,
                                                thickness: 2, opacity: 1, color: [1, 0, 0], isSpline: nil, groupID: nil, brush: nil)

    @Test func theDocumentIsWrittenPrettyPrintedWithItsKeysSortedAndItsAbsentValuesLeftOut() throws {
        let text = String(decoding: try document(rois: [polygon]).encoded(), as: UTF8.self)
        let expected = """
        {
          "coordinateSystems" : {
            "patient" : "DICOM patient coordinates (LPS), millimetres",
            "pixel" : "image pixels: x right, y down, origin at the top-left corner of pixel (0,0), one unit per pixel"
          },
          "created" : "2026-11-05T00:00:00Z",
          "format" : "org.horosproject.roi-interchange",
          "generator" : "IsiX DICOM Viewer 6.0",
          "images" : [
            {
              "columns" : 5,
              "imagePositionPatient" : [
                0,
                0,
                1.5
              ],
              "index" : 2,
              "instanceNumber" : 3,
              "pixelSpacing" : [
                0.5,
                0.5
              ],
              "rois" : [
                {
                  "color" : [
                    1,
                    0,
                    0
                  ],
                  "name" : "A",
                  "opacity" : 1,
                  "points" : [
                    [
                      1,
                      2
                    ],
                    [
                      3,
                      4.5
                    ]
                  ],
                  "thickness" : 2,
                  "type" : "closedPolygon",
                  "typeCode" : 11
                }
              ],
              "rows" : 4,
              "sliceLocation" : 1.5,
              "sopInstanceUID" : "1.2.3.5"
            }
          ],
          "series" : {
            "modality" : "CT",
            "seriesInstanceUID" : "1.2.3"
          },
          "version" : 1
        }
        """
        #expect(text == expected)
    }

    @Test func aDocumentReadsBackAsItWasWritten() throws {
        let written = document(rois: [polygon])
        #expect(try ROIInterchangeDocument.decoded(from: written.encoded()) == written)
    }

    @Test func aPhysicalLengthMakesTheDocumentVersionTwoAndKeepsItsPayload() throws {
        let length = try ROIInterchangeDocument.VolumeLength.from(payload: lengthPayload())
        #expect(length.defect == nil)
        #expect(length.referenceA.generated)
        var region = polygon
        region.volumeLength = length
        #expect(document(rois: [region]).version == 2)
        let payload = try length.validatedPayload()
        #expect(payload["id"] as? String == "L1")
        #expect((payload["referenceB"] as? [String: Any])?["generated"] as? Bool == true)
    }

    @Test func aLengthWithTheSameEndpointsOrABadReferenceIsRefused() throws {
        var length = try ROIInterchangeDocument.VolumeLength.from(payload: lengthPayload())
        length.b = length.a
        #expect(length.defect == .endpoints)
        #expect(throws: ROIInterchangeDocument.VolumeLength.Defect.endpoints) { try length.validatedPayload() }
        length = try ROIInterchangeDocument.VolumeLength.from(payload: lengthPayload())
        length.referenceB.pixelSpacing = [0.5, 0]
        #expect(length.defect == .referenceGeometry)
        #expect(length.defect?.reason == "Invalid Length endpoint reference geometry.")
    }

    /// A path as a ROI archive restores it: NSNumbers, the smoothing a BOOL
    /// read back as the number 1.
    func pathPayload() -> [AnyHashable: Any] {
        ["version": NSNumber(value: 1), "id": "P1", "series": "1.2.3", "frameOfReference": "1.2.3.4",
         "temporalIndex": NSNumber(value: 0), "smoothed": NSNumber(value: 1),
         "points": [[NSNumber(value: 1.5), NSNumber(value: 2), NSNumber(value: 3)], [NSNumber(value: 4), NSNumber(value: 6), NSNumber(value: 15)],
                    [NSNumber(value: 8), NSNumber(value: 1), NSNumber(value: 25)]]]
    }

    @Test func aPathMakesTheDocumentVersionThreeAndReadsBackWithItsVertices() throws {
        let path = try #require(ROIInterchangeDocument.VolumePath.from(payload: pathPayload()))
        #expect(path.points == [[1.5, 2, 3], [4, 6, 15], [8, 1, 25]])
        #expect(path.smoothed)
        #expect(path.isValid)
        var region = polygon
        region.type = "openPolygon"
        region.typeCode = 10
        region.volumePath = path
        var length = polygon
        length.volumeLength = try ROIInterchangeDocument.VolumeLength.from(payload: lengthPayload())
        let written = document(rois: [region, length])
        #expect(written.version == 3)
        let read = try ROIInterchangeDocument.decoded(from: written.encoded())
        #expect(read == written)
        #expect(read.images[0].rois[0].volumePath == path)
        let text = String(decoding: try written.encoded(), as: UTF8.self)
        #expect(text.contains("\"smoothed\" : true"))
        // What a ROI keeps reads back as the same path.
        #expect(ROIInterchangeDocument.VolumePath.from(payload: path.payload) == path)
        #expect(ROIPatientSpacePath(payload: path.payload)?.vertices.count == 3)
    }

    @Test func aPathWithoutItsIdentityOrWithOneVertexIsNoPath() {
        for key in ["id", "series", "frameOfReference", "temporalIndex", "version"] {
            var payload = pathPayload()
            payload[key] = nil
            #expect(ROIInterchangeDocument.VolumePath.from(payload: payload) == nil, "without \(key)")
        }
        var payload = pathPayload()
        payload["points"] = [[NSNumber(value: 1), NSNumber(value: 2), NSNumber(value: 3)]]
        #expect(ROIInterchangeDocument.VolumePath.from(payload: payload) == nil)
        payload["points"] = [[NSNumber(value: 1), NSNumber(value: 2), NSNumber(value: 3)], [NSNumber(value: 1), NSNumber(value: 2), NSNumber(value: 3)]]
        #expect(ROIInterchangeDocument.VolumePath.from(payload: payload) == nil)
        var path = ROIInterchangeDocument.VolumePath(id: "P", series: "S", frameOfReference: "F", temporalIndex: -1,
                                                     points: [[0, 0, 0], [1, 1, 1]], smoothed: false)
        #expect(!path.isValid)
        path.temporalIndex = 0
        #expect(path.isValid)
        path.points[1] = [1, .nan, 1]
        #expect(!path.isValid)
    }

    @Test func theRevisionOfThePositionsGoesWithALengthAndAPath() throws {
        // A file written before says nothing of it, and is read as it was.
        #expect(try ROIInterchangeDocument.VolumeLength.from(payload: lengthPayload()).positionRevision == nil)
        #expect(try ROIInterchangeDocument.VolumeLength.from(payload: lengthPayload()).validatedPayload()[ROIPatientPositionRevision.key] == nil)
        #expect(ROIInterchangeDocument.VolumePath.from(payload: pathPayload())?.positionRevision == nil)
        #expect(ROIInterchangeDocument.VolumePath.from(payload: pathPayload())?.payload[ROIPatientPositionRevision.key] == nil)

        var marked = lengthPayload()
        marked[ROIPatientPositionRevision.key] = ROIPatientPositionRevision.current
        let length = try ROIInterchangeDocument.VolumeLength.from(payload: marked)
        #expect(length.positionRevision == ROIPatientPositionRevision.current)
        #expect(try length.validatedPayload()[ROIPatientPositionRevision.key] as? Int == ROIPatientPositionRevision.current)

        var markedPath = pathPayload()
        markedPath[ROIPatientPositionRevision.key] = NSNumber(value: ROIPatientPositionRevision.current)
        let path = try #require(ROIInterchangeDocument.VolumePath.from(payload: markedPath))
        #expect(path.isValid && path.payload[ROIPatientPositionRevision.key] as? Int == ROIPatientPositionRevision.current)

        var region = polygon
        region.volumeLength = length
        region.volumePath = path
        let written = document(rois: [region])
        let read = try ROIInterchangeDocument.decoded(from: written.encoded())
        #expect(read == written)
        #expect(read.images[0].rois[0].volumeLength?.positionRevision == ROIPatientPositionRevision.current)
        #expect(read.images[0].rois[0].volumePath?.positionRevision == ROIPatientPositionRevision.current)
    }

    @Test func theRevisionOfTheMillimetresIsWrittenAndReadBack() throws {
        var written = document(rois: [polygon])
        #expect(written.positionRevision == nil)
        #expect(!String(decoding: try written.encoded(), as: UTF8.self).contains("positionRevision"))
        written.positionRevision = ROIPatientPositionRevision.current
        #expect(String(decoding: try written.encoded(), as: UTF8.self).contains("\"positionRevision\" : 2"))
        #expect(try ROIInterchangeDocument.decoded(from: written.encoded()) == written)
    }

    @Test func aDocumentWithoutAPathIsWrittenAsBefore() throws {
        #expect(document(rois: [polygon]).version == 1)
        #expect(!String(decoding: try document(rois: [polygon]).encoded(), as: UTF8.self).contains("volumePath"))
    }

    @Test func aDocumentThatIsNotOneSaysWhere() {
        do {
            _ = try ROIInterchangeDocument.decoded(from: Data(#"{"format": "x", "version": 1}"#.utf8))
            Issue.record("decoded")
        } catch let error as DecodingError {
            #expect(ROIInterchangeDocument.describe(error) == "missing key \"coordinateSystems\" in document.")
        } catch {
            Issue.record("\(error)")
        }
    }
}
