#!/usr/bin/env python3
"""The panels name an image by the number the viewer writes on it.

A flipped series counts its images from the other end of the stack, so a text
made with the index of a slice, plus 1, names another image. The conversion is
SeriesBrowsing.shownNumber (ViewerNavigationTests in IsiXImaging); the draft of
the vertebral review, the DCE table and the summary of a guided copy are tested
where they are made (VertebralReviewTests, test-roi-enhancement-chart.py,
test-longitudinal-registration.py). Checked here, in the sources of the panels
that need the application:

* none makes a text of a slice's index plus 1;
* each takes its number from ShownSliceNumber, or from the masks of the viewer,
  which find the image a slice of a mask lies on also after the stack was
  turned end for end;
* a review of a mask, the layer it creates and the reader of its targets take
  the images the layer was laid on, which a stack brought back to its plane no
  longer names (AnatomyMaskReviewTests);
* the direction is announced where it is set for every view of a viewer, and
  each panel that stays open writes its numbers again when it hears of it.
"""
from pathlib import Path
import re
import sys

sources = Path(__file__).resolve().parents[1] / 'Horos/Sources'
failures = []
PANELS = {
    'ViewerVertebralReview.swift': 'masks.shownNumber(ofSlice: slice, of: model.source)',
    'ViewerAnatomyReview.swift': 'store?.shownNumber(ofSlice: part.component.representativeIndex / model.plane, of: layer)',
    'ViewerPulmonaryCandidates.swift': 'shownNumber(ofSlice: candidate.slice, of: layer)',
    'ViewerMuscleComposition.swift': 'shownNumber(ofSlice: slice, of: base)',
    'ViewerLesionFollowUp.swift': 'shownNumber(ofSlice:entry.slice,of:layer)',
    'ViewerMSKPanel.swift': 'ShownSliceNumber.of(slice, among: lists.count, in: viewer)',
    'DCEChartControls.swift': 'context.shownNumber(of: selected.slice)',
    'DCEMapWindow.swift': 'context.shownNumber(of: slice)',
    'ViewerROIInterchange.swift': 'record.shownNumber = ShownSliceNumber.of(x, among: pixes.count, in: viewer)',
}
# A slice's index made into a text: "\(slice + 1)", String(selected.slice + 1), "z \(index / plane + 1)".
INDEX_AS_NUMBER = re.compile(r'(?:\\\(\(?|String\()[^"\n]*?(?:\bslice|\bplane|ImageIndex)\s*\+\s*1\b')
for name, number in {**PANELS, 'ViewerLesionSources.swift': 'func display(image: String)',
                     'LongitudinalRegistration.swift': 'image(p.targetImageNumber, timePoint: p.targetTemporalIndex)'}.items():
    text = (sources / name).read_text()
    if number not in text:
        failures.append(f'{name}: the number is not the viewer\'s ({number})')
    for found in INDEX_AS_NUMBER.finditer(text):
        failures.append(f'{name}:{text[:found.start()].count(chr(10)) + 1}: {found.group(0)!r} is the index of a slice, not its number')

for name in PANELS:
    if name in ('ViewerVertebralReview.swift', 'ViewerROIInterchange.swift'):
        continue  # part of the anatomy review; the copy's question is modal
    if not re.search(r'name:\s*ShownSliceNumber\.changed', (sources / name).read_text()):
        failures.append(f'{name}: an open panel does not hear that the viewer numbers its images from the other end')
review = (sources / 'ViewerAnatomyReview.swift').read_text()
if 'self?.compression?.numbersChanged()' not in review:
    failures.append('ViewerAnatomyReview.swift: a draft offered with the former numbers can still be appended')
if 'guard let viewer, notification.object as? SeriesView === viewer.seriesView() else { return }' not in review:
    failures.append('ViewerAnatomyReview.swift: the flip of another viewer takes back the draft offered')
masks, adapter = ((sources / name).read_text() for name in ('ViewerMaskLayers.swift', 'IsiXViewerAdapter.swift'))
for name, text, needed in (
        ('ViewerAnatomyReview.swift', review, 'layer.sourceSlices(shown: shownSlices(for: layer, in: viewer))'),
        ('ViewerAnatomyReview.swift', review, 'return ViewerMaskLayers.reviewFrames(of: layer, in: viewer)'),
        ('ViewerAnatomyReview.swift', review, 'review: record, of: self.layer)'),
        ('ViewerMaskLayers.swift', masks, 'let placement = source?.placement'),
        ('ViewerMaskLayers.swift', masks, 'source?.sliceImages ?? images.map(Self.sliceImage)'),
        ('IsiXViewerAdapter.swift', adapter, 'let frames = ViewerMaskLayers.reviewFrames(of: layer, in: viewer)')):
    if needed not in text:
        failures.append(f'{name}: a reviewed mask takes its images from the stack on the screen ({needed})')
follow_up = (sources / 'ViewerLesionFollowUp.swift').read_text()
listing = follow_up[follow_up.index('private func listEntries() {'):]
if 'visits[i].flipped = visits[i].viewer?.imageView()?.flippedData ?? false' not in listing[:listing.index('\n    }\n')]:
    failures.append('ViewerLesionFollowUp.swift: a list made after a flip does not keep the direction it was numbered in')

series_view = (sources / 'SeriesView.swift').read_text()
setter = series_view[series_view.index('public func setFlippedData('):]
setter = setter[:setter.index('\n    }\n')]
if 'NotificationCenter.default.post(name: ShownSliceNumber.changed' not in setter:
    failures.append('SeriesView.swift: the direction of the images changes unannounced')

if failures:
    print('\n'.join('FAIL: ' + failure for failure in failures))
    sys.exit(1)
print(f'PASS: {len(PANELS)} sources name their images by the number the viewer writes, and follow its direction')
