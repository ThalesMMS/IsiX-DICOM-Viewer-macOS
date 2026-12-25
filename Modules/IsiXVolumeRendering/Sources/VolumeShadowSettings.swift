//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// Keep the selected intensity when shadows are switched off or a different
/// rendering mode owns the lighting.
public struct VolumeShadowSettings: Equatable, Sendable {
    public var enabled: Bool
    public let intensity: Float

    public init(enabled: Bool = false, intensity: Float = 0.6) {
        self.enabled = enabled
        self.intensity = intensity.isFinite ? min(1, max(0, intensity)) : 0
    }

    public var strength: Float { enabled ? intensity : 0 }

    public static func supported(composite: Bool, shaded: Bool, rgb: Bool, fused: Bool,
                                 stereo: Bool, masks: Bool, cinematic: Bool) -> Bool {
        composite && shaded && !rgb && !fused && !stereo && !masks && !cinematic
    }
}
