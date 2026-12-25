//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreGraphics
import Foundation
import Testing
import IsiXROI

/// Which ROIs of an image stay when its RT structure set is converted again.
struct RTStructROIsTests {
    private typealias Content = RTStructROIs.Content
    private typealias Entry = RTStructROIs.Entry

    private let square = [CGPoint(x: 10, y: 10), CGPoint(x: 20, y: 10), CGPoint(x: 20, y: 20)]

    private func outline(_ points: [CGPoint], name: String = "Liver", id: UUID? = nil) -> Entry {
        Entry(identifier: id, contents: [Content(name: name, shape: .points(points))])
    }

    private func brush(_ mask: [UInt8] = [255, 0, 255, 255], x: Int = 3, name: String = "Liver") -> Content {
        Content(name: name, shape: .brush(x: x, y: 4, width: 2, height: 2, mask: Data(mask)))
    }

    private func moved(_ points: [CGPoint], by distance: CGFloat) -> [CGPoint] {
        points.map { CGPoint(x: $0.x + distance, y: $0.y) }
    }

    @Test func theIdentifierIsOfTheContourOnTheImage() throws {
        let one = try #require(RTStructROIs.identifier(structureSet: "1.2", number: "3", contour: 0, image: "9.1"))
        #expect(one == RTStructROIs.identifier(structureSet: "1.2", number: "3", contour: 0, image: "9.1"))
        let others = [RTStructROIs.identifier(structureSet: "1.3", number: "3", contour: 0, image: "9.1"),
                      RTStructROIs.identifier(structureSet: "1.2", number: "4", contour: 0, image: "9.1"),
                      RTStructROIs.identifier(structureSet: "1.2", number: "3", contour: 1, image: "9.1"),
                      RTStructROIs.identifier(structureSet: "1.2", number: "3", contour: 0, image: "9.2")]
        #expect(Set(others + [one]).count == 5)
        #expect(RTStructROIs.identifier(structureSet: "", number: "3", contour: 0, image: "9.1") == nil)
        #expect(RTStructROIs.identifier(structureSet: "1.2", number: "3", contour: 0, image: "") == nil)
    }

    @Test func aSecondConversionReplacesTheEditedContour() {
        let id = UUID()
        let previous = [outline(moved(square, by: 5), id: id), outline(square, name: "Renamed", id: UUID())]
        #expect(RTStructROIs.kept(of: previous, beside: [outline(square, id: id)]) == [1])
    }

    @Test func contoursOfFormerVersionsAreFoundByTheirContent() {
        let point = [CGPoint(x: 5, y: 6)]
        let previous = [outline(moved(square, by: 0.009)), outline(point, name: "Marker"),
                        Entry(identifier: nil, contents: [brush()]), outline(square)]
        let generated = [outline(square, id: UUID()), outline(point, name: "Marker", id: UUID()),
                         Entry(identifier: UUID(), contents: [brush()])]
        // The contour already there twice goes twice.
        #expect(RTStructROIs.kept(of: previous, beside: generated) == [])
    }

    @Test func theROIsOfTheUserStay() {
        let previous = [outline(moved(square, by: 0.02)), outline(Array(square.dropLast())), outline(square, name: "Spleen"),
                        outline([CGPoint(x: 5, y: 7)], name: "Marker"), Entry(identifier: UUID(), contents: []),
                        Entry(identifier: nil, contents: [brush([255, 255, 255, 255])]), Entry(identifier: nil, contents: [brush(x: 4)])]
        let generated = [outline(square, id: UUID()), outline([CGPoint(x: 5, y: 6)], name: "Marker", id: UUID()),
                         Entry(identifier: UUID(), contents: [brush()])]
        #expect(RTStructROIs.kept(of: previous, beside: generated) == Array(previous.indices))
    }

    @Test func aMovedCopyOfAContourStays() {
        let id = UUID()
        let previous = [outline(square, id: id), outline(moved(square, by: 30), id: id)]
        #expect(RTStructROIs.kept(of: previous, beside: [outline(square, id: id)]) == [1])
    }

    @Test func aContourChangesItsFormWithTheSetting() {
        let both = Entry(identifier: UUID(), contents: [Content(name: "Liver", shape: .points(square)), brush()])
        #expect(RTStructROIs.kept(of: [outline(square)], beside: [both]) == [])
        #expect(RTStructROIs.kept(of: [Entry(identifier: nil, contents: [brush()])], beside: [both]) == [])
    }
}
