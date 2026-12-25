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

/// The window level presets (the WLWW3 preference) as the WL/WW menu of the
/// Protocols pane lists them: in the order of their names, each under its
/// position, after the items that are no preset's.
///
/// While the pane is open a hanging protocol holds the tag of its item, and a
/// tag means a preset only in the menu it was taken from: a preset added or
/// removed moves the ones after it. The pane therefore keeps the menu its
/// protocols were tagged by, and carries every tag over to the next one.
public final class HangingProtocolPresetMenu: Sendable, Equatable {
    /// «Other»: a window that is no preset's.
    public static let otherTag = 0
    /// «Default WL & WW», which a protocol stores as 0/0.
    public static let defaultTag = 100
    /// «Full dynamic», which a protocol stores as 1/1.
    public static let fullDynamicTag = 101

    /// The names in menu order: without regard to case, and names that differ
    /// only in case in the order of their characters. The first has tag 1.
    public let names: [String]
    private let entries: [String: PropertyListValue]

    public init(entries: [String: PropertyListValue]) {
        self.entries = entries
        names = entries.keys.sorted { first, second in
            switch first.caseInsensitiveCompare(second) {
            case .orderedAscending: return true
            case .orderedDescending: return false
            case .orderedSame: return first < second
            }
        }
    }

    /// The menu of the presets `store` holds now.
    public convenience init(in store: any PreferenceStore) {
        self.init(entries: PresetTable(ImagePresetPreferences.windowLevelPresets, in: store).entries ?? [:])
    }

    public static func == (first: HangingProtocolPresetMenu, second: HangingProtocolPresetMenu) -> Bool {
        first.entries == second.entries
    }

    /// The tag of the preset `name`.
    public func tag(ofPreset name: String) -> Int? {
        names.firstIndex(of: name).map { $0 + 1 }
    }

    /// The name of the preset under `tag`; nil for the items that are none.
    public func name(ofTag tag: Int) -> String? {
        tag > 0 && tag <= names.count ? names[tag - 1] : nil
    }

    /// The preset under `tag`; nil for the items that are none, and for an
    /// entry that is no level and width.
    public func preset(ofTag tag: Int) -> WindowLevelPreset? {
        name(ofTag: tag).flatMap(preset(named:))
    }

    /// The tag of the item that shows this window: the first preset that has
    /// it, «Other» when none does.
    public func tag(level: Float, width: Float) -> Int {
        if level == 0 && width == 0 { return Self.defaultTag }
        if level == 1 && width == 1 { return Self.fullDynamicTag }
        let index = names.firstIndex { name in
            preset(named: name).map { Float($0.level) == level && Float($0.width) == width } ?? false
        }
        return index.map { $0 + 1 } ?? Self.otherTag
    }

    /// The tag, in this menu, of a protocol that has `tag` in `former` and
    /// the window `level`/`width`. The window it shows does not change: a
    /// preset is followed by its name while it keeps its window, and by its
    /// window when it was given another or is gone. `preset` is the one the
    /// protocol was on, which holds its window from then on.
    public func carry(_ tag: Int, from former: HangingProtocolPresetMenu,
                      level: Float, width: Float) -> (tag: Int, preset: WindowLevelPreset?) {
        if tag == Self.otherTag { return (self.tag(level: level, width: width), nil) }
        guard let name = former.name(ofTag: tag) else { return (tag, nil) }
        guard let shown = former.preset(named: name) else { return (self.tag(ofPreset: name) ?? Self.otherTag, nil) }
        if let kept = preset(named: name), kept.level == shown.level, kept.width == shown.width,
           let same = self.tag(ofPreset: name) {
            return (same, shown)
        }
        return (self.tag(level: Float(shown.level), width: Float(shown.width)), shown)
    }

    private func preset(named name: String) -> WindowLevelPreset? {
        entries[name].flatMap(WindowLevelPreset.init(propertyList:))
    }
}
