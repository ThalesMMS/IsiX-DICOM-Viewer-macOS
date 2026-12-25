#!/usr/bin/env python3
"""The syncro index modes, in one place and answered the same way.

`-[DCMView sync:]` maps the key viewer's slice onto its own. The two index
formulas -- absolute and ratio -- were written out **four** times in that method,
twice for volumic series and twice again in the fallback for non-volumic ones.
Four copies of one rule is how two of them end up different.

`HorosSyncSeriesIndex` is the single answer. This checks it, and checks that the
method asks it rather than computing again. `syncroLOC`, the default, is not
here: it maps by patient geometry, not by index.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
failures = []

source = root / 'Horos/Sources/SyncSeriesIndex.swift'
if not source.is_file():
    failures.append('Horos/Sources/SyncSeriesIndex.swift is missing')
else:
    driver = r'''
import Foundation

@main struct Check {
    static func main() {
        typealias S = SyncSeriesIndex

        // Absolute: the same slice number, counted from the other end when this
        // series is reversed.
        precondition(S.absoluteIndex(position: 3, count: 16, flippedData: false) == 3)
        precondition(S.absoluteIndex(position: 3, count: 16, flippedData: true) == 12)
        precondition(S.absoluteIndex(position: 0, count: 16, flippedData: true) == 15)
        // A longer source than this series: clamped, not out of range.
        precondition(S.absoluteIndex(position: 40, count: 16, flippedData: false) == 15)
        precondition(S.absoluteIndex(position: 40, count: 16, flippedData: true) == 0)
        precondition(S.absoluteIndex(position: 0, count: 0, flippedData: false) == S.noIndex)

        // Ratio: the same fraction of the way through. Equal lengths must be the
        // identity, or synchronising two copies of a series would drift.
        for position in 0..<16 {
            precondition(S.ratioIndex(position: position, sourceCount: 16, count: 16,
                                      flippedData: false) == position)
        }
        precondition(S.ratioIndex(position: 5, sourceCount: 10, count: 100, flippedData: false) == 50)
        precondition(S.ratioIndex(position: 50, sourceCount: 100, count: 10, flippedData: false) == 5)
        precondition(S.ratioIndex(position: 5, sourceCount: 10, count: 100, flippedData: true) == 49)
        // The divisor used to be unguarded: an empty source gave a NaN and then
        // an undefined conversion to int.
        precondition(S.ratioIndex(position: 3, sourceCount: 0, count: 16, flippedData: false) == S.noIndex)
        precondition(S.ratioIndex(position: 3, sourceCount: 16, count: 0, flippedData: false) == S.noIndex)
        // Never out of range, whatever the two lengths are.
        for sourceCount in [1, 2, 7, 16, 200] {
            for count in [1, 2, 7, 16, 200] {
                for position in [0, sourceCount / 2, sourceCount - 1] {
                    for flipped in [false, true] {
                        let index = S.ratioIndex(position: position, sourceCount: sourceCount,
                                                 count: count, flippedData: flipped)
                        precondition(index >= 0 && index < count)
                    }
                }
            }
        }

        // Relative: move by the same number of slices, in this series' own
        // direction, wrapping around either end.
        precondition(S.relativeIndex(current: 5, difference: 3, count: 16, flippedData: false) == 8)
        precondition(S.relativeIndex(current: 5, difference: 3, count: 16, flippedData: true) == 2)
        precondition(S.relativeIndex(current: 15, difference: 3, count: 16, flippedData: false) == 2)
        precondition(S.relativeIndex(current: 1, difference: 3, count: 16, flippedData: true) == 14)
        precondition(S.relativeIndex(current: 0, difference: 0, count: 0, flippedData: false) == S.noIndex)

        // Long source jumps must still map onto a slice, in both directions.
        for (difference, normal, flipped) in [(3, 8, 2), (100, 5, 5), (-100, 5, 5),
                                              (103, 8, 2), (-103, 2, 8), (27, 2, 8)] {
            precondition(S.relativeIndex(current: 5, difference: difference,
                                          count: 10, flippedData: false) == normal)
            precondition(S.relativeIndex(current: 5, difference: difference,
                                          count: 10, flippedData: true) == flipped)
        }
        // Overflow controls: no abs(Int.min), negation of Int.min, or unchecked sum.
        precondition(S.relativeIndex(current: 5, difference: Int.min, count: 10, flippedData: false) == 7)
        precondition(S.relativeIndex(current: 5, difference: Int.min, count: 10, flippedData: true) == 3)
        precondition(S.relativeIndex(current: Int.max - 1, difference: Int.max - 1,
                                      count: Int.max, flippedData: false) == Int.max - 2)
        precondition(S.relativeIndex(current: Int.max - 1, difference: Int.min,
                                      count: Int.max, flippedData: true) == 0)
        for difference in [Int.min, Int.max] {
            for flipped in [false, true] {
                precondition(S.relativeIndex(current: 0, difference: difference,
                                              count: 1, flippedData: flipped) == 0)
            }
        }
        // The legacy size predicate remains available, without gating valid moves.
        precondition(S.relativeMoveFitsInOneWrap(difference: 3, count: 16))
        precondition(S.relativeMoveFitsInOneWrap(difference: -15, count: 16))
        precondition(!S.relativeMoveFitsInOneWrap(difference: 16, count: 16))
        precondition(!S.relativeMoveFitsInOneWrap(difference: -100, count: 10))
        precondition(!S.relativeMoveFitsInOneWrap(difference: 0, count: 0))
        precondition(!S.relativeMoveFitsInOneWrap(difference: Int.min, count: 10))
        // Compare against repeated single-step movement, independently of modulo.
        for count in [1, 2, 7, 16] {
            for current in 0..<count {
                for difference in [-103, -100, -27, -16, -3, 0, 3, 16, 27, 100, 103] {
                    for flipped in [false, true] {
                        var expected = current
                        let step = (difference < 0 ? -1 : 1) * (flipped ? -1 : 1)
                        for _ in 0..<abs(difference) {
                            expected += step
                            if expected == count { expected = 0 }
                            if expected == -1 { expected = count - 1 }
                        }
                        let index = S.relativeIndex(current: current, difference: difference,
                                                    count: count, flippedData: flipped)
                        precondition(index == expected && index >= 0 && index < count)
                    }
                }
            }
        }

        print("rule ok")
    }
}
'''
    with tempfile.TemporaryDirectory(prefix='horos-sync-index-') as folder:
        path = Path(folder)
        (path / 'Check.swift').write_text(driver)
        build = subprocess.run(['xcrun', 'swiftc', '-parse-as-library', str(source),
                                str(path / 'Check.swift'), '-o', str(path / 'check')],
                               capture_output=True, text=True)
        if build.returncode:
            failures.append('the rule does not compile: %s' % build.stderr.strip().splitlines()[-3:])
        else:
            run = subprocess.run([str(path / 'check')], capture_output=True, text=True)
            if run.returncode:
                failures.append('the rule does not answer: %s' % run.stderr.strip())

# -sync: is Swift, in DCMView+WindowLevel.swift.
sys.path.insert(0, str(Path(__file__).resolve().parent))
from sources import source_text  # noqa: E402


def swift_method(text, signature):
    """A Swift method's body, from its @objc name to the brace that closes it."""
    start = text.find(signature)
    if start < 0:
        return None
    depth = 0
    for end in range(text.index('{', start), len(text)):
        if text[end] == '{':
            depth += 1
        elif text[end] == '}':
            depth -= 1
            if depth == 0:
                return text[text.index('{', start) + 1:end]
    return None


text = swift_method(source_text('DCMView+WindowLevel'), '@objc(sync:)')
if text is None:
    failures.append('-[DCMView sync:] is gone')
else:
    if len(re.findall(r'\bSyncSeriesIndex\.(?:absolute|ratio|relative)Index\(', text)) < 4:
        failures.append('sync: must ask HorosSyncSeriesIndex in every index mode, including the '
                        'non-volumic fallback')
    # The formulas must not come back. These are the exact shapes that were there,
    # in Swift: ratio * (float)[dcmPixList count], newImage += diff and
    # newImage = (long)[dcmPixList count] -1 -pos.
    if re.search(r'ratio\s*\*\s*Float\(\s*self\.horos_dcmPixList\?\.count', text):
        failures.append('sync: computes the ratio mapping again')
    if re.search(r'newImage\s*[+-]=\s*diff', text):
        failures.append('sync: computes the relative mapping again')
    if re.search(r'newImage\s*=[^\n]*self\.horos_dcmPixList\?\.count[^\n]*-\s*1\s*-\s*(?:Int(?:32)?\(\s*)?pos\b', text):
        failures.append('sync: computes the absolute mapping again')
    # And every mode has to still be reachable.
    for mode in ('syncroABS', 'syncroRatio', 'syncroREL', 'syncroLOC'):
        if not re.search(r'\b%s\b' % mode, text):
            failures.append('sync: no longer handles %s' % mode)

    # The two series of a fusion go by position whatever the mode, whichever window
    # is in front; what they do is FusedPairSync's (IsiXImaging), tested there.
    for rule in ('FusedPairSync.mode(SliceSyncSettings.mode,', 'FusedPairSync.movesReceiver(fusedPair?.receiver,',
                 'fusedPair?.checkLayer()', '.takeOverlayAlong(baseMoved: moved, after: noteObject)',
                 'ViewerFusedPair.settle(self, moved: moved, after: noteObject)'):
        if rule not in text:
            failures.append('sync: does not ask %s for the series of a fusion' % rule.split('(')[0])
    # One series can be drawn over two: only what the pair decides calls it back to one of them.
    if 'blendingView.hearSync(' in text:
        failures.append('sync: calls the fused series back to an image that did not place it')
    fused_pair = (root / 'Horos/Sources/ViewerFusedPair.swift').read_text(encoding='utf-8')
    for rule in ('FusedPairSync.takesOverlayAlong(baseMoved: baseMoved, senderPlacesOverlay: senderPlacesOverlay)',
                 'FusedPairSync.returnsToBase(moved: moved, bases: bases.count)'):
        if rule not in fused_pair:
            failures.append('ViewerFusedPair: does not ask %s' % rule.split('(')[0])

header = (root / 'Horos/Sources/DCMView.h').read_bytes().decode('latin1')
if 'ViewerAnatomicalSync.session(receiver)?.move' not in text:
    failures.append('a scoped CT pair must handle the message before the index modes')
pair = source_text('ViewerAnatomicalSync')
if 'SliceSyncSettings.mode =' in pair or '.setSyncro(' in pair or '.setRegistration(' in pair:
    failures.append('a temporary CT level match must not change the global mode or a rigid registration')
if not all(rule in pair for rule in ('a.identity.comparable(to:', 'CTViewerIdentity(viewer) == identity',
                                     'registration.hasDecision(for:', 'forward ? alignment.forward : alignment.reverse')):
    failures.append('the anatomical sync lost one of its identity, phase, registration or direction checks')
if 'syncroOFF = 0, syncroABS = 1, syncroREL = 2, syncroLOC = 3, syncroRatio = 4' not in header:
    failures.append('the syncro modes changed; the rule above names them by their old meaning')

project = (root / 'Horos.xcodeproj/project.pbxproj').read_text()
if 'SyncSeriesIndex.swift in Sources' not in project:
    failures.append('SyncSeriesIndex.swift is not compiled into the Horos target')

if failures:
    print('FAIL:')
    for item in failures:
        print(' ', item)
    raise SystemExit(1)

print('PASS: one rule for the syncro index modes, asked for in all four places, '
      'long relative moves match repeated steps without overflow')
