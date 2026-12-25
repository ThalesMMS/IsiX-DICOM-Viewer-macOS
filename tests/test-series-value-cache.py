#!/usr/bin/env python3
"""A measured zero must cache, an assigned zero must invalidate only its bound."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / 'Horos/Sources/DCMPix.swift').read_text()
bounds = source[source.index('    var minValueOfSeries: Float {'):source.index('    var needToCompute8bitRepresentation: Bool {')]
storage = '\n'.join(line.replace('@nonobjc ', '') for line in source.splitlines()
                    if 'private var seriesMinimumKnown' in line or 'private var seriesMaximumKnown' in line)
probe = '''import Foundation
final class DCMPix {
    var horos_minValueOfSeries: Float = 0, horos_maxValueOfSeries: Float = 0
    var horos_pixArray: NSArray?
    var level: Float = 5
    var reads = 0
    var fullwl: Float { reads += 1; return level }
    var fullww: Float { reads += 1; return 10 }
''' + storage + '\n' + bounds + '''
}
let a = DCMPix(), b = DCMPix()
a.horos_pixArray = [a, b]
b.horos_pixArray = a.horos_pixArray
precondition(a.minValueOfSeries == 0 && b.maxValueOfSeries == 10)
let first = a.reads + b.reads
precondition(first > 0)
for _ in 0..<100 {
    precondition(b.minValueOfSeries == 0 && a.maxValueOfSeries == 10)
}
precondition(a.reads + b.reads == first)
a.level = -5
b.level = -5
a.minValueOfSeries = 0
precondition(a.minValueOfSeries == -10 && b.minValueOfSeries == -10)
precondition(a.maxValueOfSeries == 10)
b.maxValueOfSeries = 0
precondition(b.maxValueOfSeries == 0)
let second = a.reads + b.reads
precondition(second > first)
for _ in 0..<100 { precondition(a.maxValueOfSeries == 0 && b.maxValueOfSeries == 0) }
precondition(a.reads + b.reads == second)
a.maxValueOfSeries = 7
precondition(a.maxValueOfSeries == 7 && b.maxValueOfSeries == 0)
print("PASS: computed zero, explicit invalidation and independent extrema on both slices")
'''
with tempfile.TemporaryDirectory() as directory:
    main = Path(directory) / 'main.swift'
    main.write_text(probe)
    subprocess.run(['xcrun', 'swift', str(main)], check=True)
