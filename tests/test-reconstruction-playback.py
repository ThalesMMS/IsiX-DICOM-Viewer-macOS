#!/usr/bin/env python3
"""Reconstruction playback schedules a single repeating timer at the current rate."""

from pathlib import Path
import subprocess
import tempfile
from isix_modules import module_flags

root = Path(__file__).resolve().parents[1] / 'Horos/Sources'
for name in ('VRController+Movie', 'CPRController', 'MPRController',
             'OrthogonalMPRViewer', 'OrthogonalMPRPETCTViewer'):
    text = (root / f'{name}.swift').read_text()
    for expression in ('CinePlayback.playbackTimer(', 'CinePlayback.updateRate(',
                       'timer === movieTimer'):
        if expression not in text:
            raise SystemExit(f'{name} missing {expression}')
    if 'timeInterval: 0, target: self, selector: #selector(performMovieAnimation' in text:
        raise SystemExit(f'{name} still polls continuously')

source = (root / 'CinePlayback.swift').read_text()
modes = next(line for line in source.splitlines() if 'static let timerModes:' in line)
methods = source[source.index('    static func playbackTimer('):source.index('    /// Wakes a player')]
probe = '''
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
import IsiXImaging
@MainActor enum CinePlayback {
''' + modes + '\n' + methods + '''
}
@MainActor final class Player: NSObject {
    var calls = 0
    @objc func advance(_ timer: Timer) { calls += 1 }
}
let player = Player()
let selector = #selector(Player.advance(_:))
let slow = CinePlayback.playbackTimer(rate: 5, target: player, selector: selector)
precondition(slow.timeInterval == 0.2)
precondition(CinePlayback.updateRate(5, timer: slow, target: player, selector: selector) === slow)
let fast = CinePlayback.updateRate(20, timer: slow, target: player, selector: selector)!
precondition(!slow.isValid && fast.timeInterval == 0.05)
for mode in [RunLoop.Mode.default, .modalPanel, .eventTracking] {
    let previous = player.calls
    fast.fireDate = Date()
    let deadline = Date(timeIntervalSinceNow: 1)
    while player.calls == previous && Date() < deadline {
        RunLoop.current.run(mode: mode, before: Date(timeIntervalSinceNow: 0.01))
    }
    precondition(player.calls > previous)
}
fast.invalidate()
precondition(CinePlayback.updateRate(5, timer: fast, target: player, selector: selector) == nil)
precondition(CinePlayback.updateRate(5, timer: nil, target: player, selector: selector) == nil)
'''
with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    (work / 'main.swift').write_text(probe)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6',
                    *module_flags('IsiXImaging', work / 'modules'),
                    str(work / 'main.swift'), '-o', str(work / 'test')], check=True)
    subprocess.run([str(work / 'test')], check=True, timeout=10)
print('PASS: five reconstruction players, three timer modes, live rate change and stop')
