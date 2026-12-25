//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import IsiXPreferences

/// The colours of the three axes of a reconstruction window (Axis Colors, in
/// its toolbar). A colour well gives what the colour panel picked: a grey, a
/// CMYK or a named colour too, and NSColor raises an exception when one that is
/// not RGB is asked for its red. The planes ask at every redraw, and lost their
/// lines and texts from there on. So the window keeps, draws and stores the
/// colour in the RGB space it makes the stored one in as it opens.
enum ReconstructionAxisColour {
    /// `chosen` in RGB, stored in `store` as the colour of `axis`, 1 to 3. One
    /// that has no RGB, as a pattern, leaves `current` and what is stored as they are.
    static func chosen(_ chosen: NSColor?, over current: NSColor?, axis: Int, in store: any PreferenceStore) -> NSColor? {
        guard let colour = chosen?.usingColorSpace(.deviceRGB) else { return current }
        let components = [colour.redComponent, colour.greenComponent, colour.blueComponent, colour.alphaComponent]
        for (key, component) in zip(ReconstructionPreferences.axisColour(axis), components) { store.set(Float(component), for: key) }
        return colour
    }
}
