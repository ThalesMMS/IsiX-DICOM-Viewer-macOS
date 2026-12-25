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
@testable import IsiXImaging

/// The items of 2D Viewer > Subtraction do to a subtracted image what their
/// titles say. An item is only a title and a tag: the tags are read from the
/// main menu of each language, and the titles from the English one.
@Suite struct SubtractionMenuTests {

    private struct Item: Equatable { let tag: Int, key: String }

    private static let languages = ["ar", "de", "en", "es", "fr", "hi", "it-IT", "ja-JP", "ko", "pt-BR", "ru", "zh-Hans"]

    /// The items that send `action` in the menu of `language`, by the English
    /// title of the item with the same identifier.
    private func items(sending action: String, in language: String) throws -> [String: Item] {
        let resources = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
            .appendingPathComponent("Horos/Resources")
        func elements(_ language: String) throws -> [XMLElement] {
            let menu = try XMLDocument(contentsOf: resources.appendingPathComponent("\(language).lproj/MainMenu.xib"))
            return try menu.nodes(forXPath: "//menuItem[connections/action/@selector='\(action)']").compactMap { $0 as? XMLElement }
        }
        func value(_ name: String, of element: XMLElement) -> String { element.attribute(forName: name)?.stringValue ?? "" }
        let titles = try Dictionary(uniqueKeysWithValues: elements("en").map { (value("id", of: $0), value("title", of: $0)) })
        return try Dictionary(uniqueKeysWithValues: elements(language).map {
            (try #require(titles[value("id", of: $0)]), Item(tag: try #require(Int(value("tag", of: $0))), key: value("keyEquivalent", of: $0)))
        })
    }

    @Test(arguments: languages) func contrastIsTheGammaAndBrightnessTheZero(language: String) throws {
        let items = try items(sending: "subCtrlSliders:", in: language)
        #expect(items.count == 6)
        // Away from the defaults, so that each default shows.
        let before = (level: Float(100), width: Float(200))
        let shown = SubtractionSliders.window(level: before.level, width: before.width)
        func after(_ title: String) throws -> (level: Float, width: Float, gamma: Float, zero: Float) {
            let tag = try #require(items[title]).tag
            let window = try #require(MaskSubtraction.window(afterSliderTag: tag, level: before.level, width: before.width))
            return SubtractionSliders.window(level: window.level, width: window.width)
        }

        let up = try after("Contrast Up"), down = try after("Contrast Down"), contrast = try after("Contrast Default")
        #expect(up.width == 205 && down.width == 195 && contrast.width == 256)
        #expect(up.gamma > shown.gamma && down.gamma < shown.gamma && contrast.gamma == 2)
        #expect([up, down, contrast].allSatisfy { $0.level == before.level && $0.zero == shown.zero })

        let brighter = try after("Brightness Up"), darker = try after("Brightness Down"), brightness = try after("Brightness Default")
        #expect(brighter.level == 95 && darker.level == 105 && brightness.level == 128)
        #expect(brighter.zero > shown.zero && darker.zero < shown.zero)
        #expect([brighter, darker, brightness].allSatisfy { $0.width == before.width && $0.gamma == shown.gamma })
    }

    /// The tags are the keys of a numeric keypad, as those of the buttons of
    /// the subtraction tool, and so are the shortcuts.
    @Test(arguments: languages) func aPixelShiftGoesWhereItsTitleSays(language: String) throws {
        let items = try items(sending: "subCtrlOffset:", in: language)
        let directions: [String: (x: CGFloat, y: CGFloat)] = [
            "Pixel Shift NW": (-1, 1), "Pixel Shift N": (0, 1), "Pixel Shift NE": (1, 1),
            "Pixel Shift W": (-1, 0), "No Pixel Shift": (0, 0), "Pixel Shift E": (1, 0),
            "Pixel Shift SW": (-1, -1), "Pixel Shift S": (0, -1), "Pixel Shift SE": (1, -1),
        ]
        #expect(Set(items.keys) == Set(directions.keys))
        for (title, item) in items {
            let direction = try #require(directions[title])
            #expect(item.key == String(item.tag), "\(title)")
            #expect(MaskSubtraction.shift(.zero, afterTag: item.tag) == CGPoint(x: direction.x, y: direction.y), "\(title)")
        }
    }
}
