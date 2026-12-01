#!/usr/bin/env python3
"""A view that outlives its series does not read the pixels of a freed volume.

A slice of a series points into the series' volume, which the viewer owns.
When the viewer closes or takes another series it lets the volume go, and a
view or a window may still hold a slice: one closed in the same pass of the run
loop, a window opened from the viewer. AppKit goes on displaying such views,
and the planar snapshot then compared and copied bytes of memory given back:
the application ended with a segmentation fault, seen while quitting.

What must stay true:

* the viewer tells every slice which volume it lets go, before the list of
  slices and the volume are released (ReleasedVolume, whose tests cover the
  rule: a volume another owner still holds is read, a freed one is not, and
  pixels outside it are not taken for it);
* the planar snapshot refuses such an image before it reads anything of it,
  and the image a fused series contributes goes through the same refusal;
* the note keeps neither the volume nor the image's pixels.
"""
import private_tmpdir  # noqa: F401
from pathlib import Path
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from sources import source_text  # noqa: E402

root = Path(__file__).resolve().parents[1]
failures = []


def body(text, signature):
    start = text.index(signature)
    depth = 0
    for end in range(text.index('{', start), len(text)):
        depth += {'{': 1, '}': -1}.get(text[end], 0)
        if depth == 0:
            return text[start:end + 1]
    raise ValueError(signature)


def check(condition, message):
    if not condition:
        failures.append(message)


release = body(source_text('ViewerSeriesLoad'), 'func finalize(viewerStays: Bool)')
noted = release.find('pix.noteReleased(volume: volume)')
check(noted >= 0, 'the viewer does not tell its slices which volume it lets go')
check(0 <= noted < release.find('viewer.horos_setPixList(nil, at: movieIndex)') < release.find('viewer.horos_setVolumeData(nil, at: movieIndex)'),
      'the slices are told after their list or their volume is released')
check('viewer.horos_volumeData(at: movieIndex) as? NSData' in release and 'viewer.horos_pixArray(movieIndex)' in release,
      'the volume and the slices told are not those of the movie index being released')

snapshot = body(source_text('DCMView+PlanarSnapshot'), 'private func horosPlanarSnapshot(drawnIn host: DCMView) -> NSDictionary')
refusal = snapshot.find('guard let pix = view.curDCM, !pix.readsReleasedVolume else { return refused }')
check(refusal >= 0, 'the planar snapshot reads an image whose volume was freed')
for read in ('pix.fImage', 'pix.isLUT12Bit', 'pix.baseAddr', 'pix.seriesList', 'pix.horosPlanarThickSlab()', 'pix.pwidth'):
    at = snapshot.find(read)
    check(at < 0 or refusal < at, 'the planar snapshot reads %s before it refuses a freed volume' % read)
check('let view = self' in snapshot and snapshot.find('let view = self') < refusal,
      'the image refused is not the one this view contributes, its own or a fused series')

note = source_text('DCMPix+ReleasedVolume')
check('guard horos_fExternalOwnedImage != nil, volume.length > 0 else { return }' in body(note, 'func noteReleased(volume: NSData)'),
      'an image with pixels of its own is noted as a slice of the volume')
check('note.hasFreed(horos_fImage)' in body(note, 'var readsReleasedVolume: Bool'),
      'the image asks about pixels it would load, not those it holds')
rule = (root / 'Modules/IsiXImaging/Sources/ViewSeries/ReleasedVolume.swift').read_text(encoding='utf-8')
check('private weak var volume: AnyObject?' in rule, 'the note keeps the volume alive')

run = subprocess.run(['swift', 'test', '--package-path', str(root / 'Modules'), '--filter', 'ReleasedVolumeTests'],
                     capture_output=True, text=True)
if run.returncode:
    sys.stderr.write(run.stdout[-4000:] + run.stderr[-4000:])
    failures.append('ReleasedVolumeTests failed')

if failures:
    print('FAIL:')
    for failure in failures:
        print('  ' + failure)
    raise SystemExit(1)
print('ok')
