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
import IsiXVolumeRendering

@Test func cinematicSequenceAveragesColourAndOpacity() {
    let sequence = CinematicSequence()
    let sample = [UInt16(24000), 6000, 800, 32000].withUnsafeBytes { Data($0) }
    let mean = [UInt16(12000), 3000, 400, 16000].withUnsafeBytes { Data($0) }
    for index in 1...64 {
        let result = sequence.append(index % 2 == 1 ? sample : Data(count: 8))
        if index == 16 || index == 64 { #expect(result == mean) }
    }
    #expect(sequence.append(sample) == nil)
    sequence.reset()
    #expect(sequence.append(sample) == sample)
    #expect(sequence.append(Data(count: 16)) == Data(count: 16))
    #expect(sequence.count == 1)
}

@Test func shadowControlsDoNotReplaceCinematicOrProjectionLighting() {
    #expect(VolumeShadowSettings().strength == 0)
    #expect(VolumeShadowSettings(enabled: true, intensity: .nan).strength == 0)
    #expect(VolumeShadowSettings(enabled: true, intensity: -1).strength == 0)
    #expect(VolumeShadowSettings(enabled: true, intensity: 2).strength == 1)
    for flag in 0...7 {
        let supported = VolumeShadowSettings.supported(composite: flag != 1, shaded: flag != 2, rgb: flag == 3,
                                                       fused: flag == 4, stereo: flag == 5, masks: flag == 6, cinematic: flag == 7)
        #expect(supported == (flag == 0))
    }
}
