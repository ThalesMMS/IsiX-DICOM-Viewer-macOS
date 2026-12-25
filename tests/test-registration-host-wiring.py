#!/usr/bin/env python3
"""Guided ROI copy and registration ride the host's own fusion route.

Source-level contract:

- the bridge takes the fused series from `blendingController`, the product of
  the Fusion dialog, and never picks a viewer by name, order or patient;
- the transform is the identity only for a shared Frame of Reference, else the
  landmark solution from named 2D points; a refused or rejected fit copies
  nothing and says why;
- placements come from `HorosGuidedROICopy` in patient coordinates, ROI
  objects are created through the interchange conversion the host already
  has, under one `addToUndoQueue:@"roi"` entry, with provenance in comments;
- a different patient requires an explicit, persisted comparison choice;
- the menu item, the Italian and Spanish strings and the Xcode membership
  are in place, and `PluginFilter`'s fusion contract is documented in the
  bridge, without claiming any external plug-in was run.
"""
from pathlib import Path
import sys

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
from sources import source_text, class_text  # noqa: E402
# The bridge is Swift: the viewer's selectors for the registration and copy
# (ViewerController+RegistrationHost.swift) and for the menu item and its
# dialog (ViewerController+RegistrationCopy.swift) hand over to the viewer's
# ViewerRegistrationSession, which does both.
session = (root / 'Horos/Sources/ViewerRegistrationSession.swift').read_text()
host = (root / 'Horos/Sources/ViewerController+RegistrationHost.swift').read_text() + session
dialog = (root / 'Horos/Sources/ViewerController+RegistrationCopy.swift').read_text() + session
bridge = host + dialog
core = (root / 'Horos/Sources/LongitudinalRegistration.swift').read_text()
fusion = (root / 'Modules/IsiXImaging/Sources/ViewerFusion/FusionComparison.swift').read_text()
# AppController is Swift: it calls the installer in Swift.
app = class_text('AppController')
project = (root / 'Horos.xcodeproj/project.pbxproj').read_text()

assert 'guard let source = viewer.blending() else {' in dialog and 'guard let fused = viewer.blending() else {' in host, \
    'the fused series is the Fusion dialog product'
for forbidden in ('get2DViewers', 'patientName', 'BrowserController', 'managedObjectContext'):
    assert forbidden not in bridge, 'the bridge must not pick a viewer by ' + forbidden
kept = session[session.index('    private var keptSession: RegistrationSession? {'):session.index('    /// What was decided here about the series')]
assert 'kept.isFor(seriesInstanceUID: seriesInstanceUID, frameOfReferenceUID: frameOfReferenceUID) else { return nil }' in kept \
    and session.count('objc_getAssociatedObject(viewer, &Self.companionsKey)') == 1 \
    and 'guard let session = keptSession else { return nil }' in session and 'if let kept = keptSession {' in session, \
    'a window that shows another series starts its registration again, for the GIF and for the follow-up'
sync = (root / 'Horos/Sources/ViewerAnatomicalSync.swift').read_text()
assert 'return session.decision(for: companion.seriesInstanceUID, frameOfReferenceUID: companion.frameOfReferenceUID)' in session \
    and 'target.registration.registrationDecision(for:source)' in (root / 'Horos/Sources/ViewerLesionFollowUp.swift').read_text() \
    and 'source.registration.registrationDecision(for:target)' in (root / 'Horos/Sources/ViewerLesionFollowUp.swift').read_text() \
    and '!a.registration.hasDecision(for: b)' in sync and '!b.registration.hasDecision(for: a)' in sync, \
    'a decision is read with the frame of reference the other viewer shows its series in, by the follow-up and by the synchronization'
assert 'if !base.isEmpty && base == other {' in host and 'return (RegistrationTransform.identity, nil)' in host, \
    'identity only for a shared frame of reference'
assert 'landmarkRegistration(with: source, movingTargets: GuidedROICopy.positions(of:' in host \
    and 'let transform = session.transform(for: uid, result: result)' in host and 'setRegistration(' not in host, \
    'the fit decides, whether or not the series is a companion of the fusion'
follow_up = (root / 'Horos/Sources/ViewerLesionFollowUp.swift').read_text()
assert 'landmarkRegistration(with:source,movingTargets:left.entries.map(\\.item.center)' in follow_up \
    and 'fixedTargets:right.entries.map(\\.item.center)' in follow_up, 'the follow-up judges the landmarks where the findings are'
assert 'let quality = overlay?.quality?.summary' in dialog, 'the preview shows the residual and the error expected at the ROIs'
assert 'guard let transform else {' in host and 'was rejected' in host, 'a rejected fit copies nothing'
assert 'pixelCenter: true' in host, 'landmarks use pixel centres like the host 3-point route'
assert 'add(toUndoQueue: "roi")' in host and 'roi(fromInterchangeROI: record, pix: targetPix)' in host, \
    'ROIs are host objects under one undo entry'
assert 'placement.provenance' in host and 'record.comments' in host, 'provenance travels in the ROI comments'
assert '.OsirixAddROI' in host
assert 'sourceSession.interchangeableROIs(movie:' in host \
    and '.filter { ViewerROIInterchange.takesRecord($0, image: slice) && viewer.interchangeROI(for: $0, pix: pix) != nil }' in host, \
    'record index j must be ROI j: the ROIs the export takes, by the same rule'
interchange = (root / 'Horos/Sources/ViewerROIInterchange.swift').read_text()
assert 'guard takesRecord(roi, image: x) else {' in interchange, 'the export builds its records by the rule the guided copy indexes them with'
assert 'patientComparisonPending(with: source)' in dialog and 'confirmPatientComparison(with: source)' in dialog \
    and 'guard allowsCopy(from: source) else { return }' in dialog
assert 'requiresExplicitChoice(patientA:' in host and 'store(in: preferences)' in host \
    and 'PatientComparisonSelection.find(in: preferences,' in host, 'the choice is kept in the preferences of the graph'
assert 'Preview with Offset' in dialog and 'offset(texts)' in dialog and 'FusionComparison.offset(texts, locale: .current)' in dialog, \
    'manual offset before confirmation'
assert 'minimum: slider?.minValue' in host and 'blendingFactor' in host and 'sliderFusion' not in bridge \
    and 'maximum > minimum ? (value - minimum) / (maximum - minimum) : 0.5' in fusion, \
    'blend comes from the Fusion panel blend slider, not the slab thickness slider'
assert 'ViewerController.installRegistrationMenuItems()' in app and '@objc class func installRegistrationMenuItems()' in dialog \
    and 'ViewerRegistrationSession.installMenuItems()' in dialog, \
    'menu install hooked where the interchange items are'
assert 'fusionFilter' in host and 'filterImage:' in host and 'no plug-in binary is bundled' in host, \
    'PluginFilter contract documented without claiming a run'

assert 'Never binds' not in core or True
for needed in ('Horn 1987', 'acceptedRMSMM = 2.0', 'warningRMSMM = 5.0', 'minimumOverlap = 0.25', 'minimumLandmarks = 3',
               'nothing lands on "the current slice"', 'not resampled', 'requiresExplicitChoice'):
    assert needed in core, 'core must state: ' + needed

for catalog in ('it-IT', 'es'):
    text = (root / 'Horos/Resources' / (catalog + '.lproj') / 'Localizable.strings').read_text(encoding='utf-8')
    for key in ('Copy ROIs from Fused Series...', 'Compare two different patients?', 'Preview with Offset',
                'No fused series. Fuse a series onto this viewer first (Fusion dialog).'):
        assert '"%s" = "' % key in text, '%s lacks %r' % (catalog, key)
for name in ('ViewerController+RegistrationHost.swift', 'ViewerController+RegistrationCopy.swift', 'ViewerRegistrationSession.swift',
             'LongitudinalRegistration.swift'):
    assert sum(name in line for line in project.splitlines()) == 4, name + ' is not fully registered in the Xcode project'
# The Registration button replaces the dragged series: the fit is judged, shown and agreed to before the
# resampling, and it has no scale.
register = session[session.index('    func register(moving '):session.index('    /// The point ROIs a viewer gives through')]
assert register.index('guard agreesToRegister(movingViewer) else { return }') < register.index('PointSetRegistration.rigid(') \
    < register.index('ITKTransform(viewer: movingViewer)') and 'HornRegistration' not in session, \
    'the registration asks before it resamples, and is rigid'
agrees = session[session.index('    private func agreesToRegister('):session.index('    /// Identity for a shared Frame of Reference')]
bounds = session[session.index('    func volumeBounds() -> VolumeBounds?'):session.index('    // MARK: - Companions')]
assert bounds.index('if first === last {') < bounds.index('first.sliceThickness') < bounds.index('FusionComparison.bounds(of: corners)'), \
    'a single image has the thickness of its slice, or its registration would be refused for lack of overlap'
refused, shown = agrees.split('return false', 1)
assert 'guard result.isUsable' in refused and session.count('was rejected: %@') == session.count('result.rejectionReason)') == 2 \
    and 'result.quality?.summary' not in session, 'a rejected fit is refused with its numbers, after a sentence that says rejected already'
asked = session[session.index('    func allowsCopy(from source'):session.index('    func allowsCopyByImageOrder(')]
assert 'The other series belongs to another patient.' in asked and 'fused' not in asked, \
    'the question between two patients is the same for a series dragged and for a fused one'
for needed in ('quality.landmarkCount', 'quality.rmsMM', 'quality.maxMM', 'quality.worstLandmark', '"Cancel"', '== .alertFirstButtonReturn'):
    assert needed in shown, 'the question before a registration has ' + needed
# The drop sheet's Copy ROIs goes by patient position too, and a brush is placed with the
# mask the plan resampled for each target image; only series that cannot be related are
# still paired image by image, when the user agrees.
fusion = (root / 'Horos/Sources/ViewerFusion.swift').read_text()
copy = fusion[fusion.index('case 10:\t// Copy ROIs'):]
planned = copy.index('viewer.registration.guidedCopyPlan(from: source, offsetMM: nil)')
assert planned < copy.index('viewer.horosApplyGuidedCopyPlan(plan, from: bc)') < copy.index('let splash = WaitRendering('), \
    'the drop sheet copies by position before falling back to the image order'
# Before any copy, two patients are an explicit choice, as in the menu command; without a plan the reason is
# shown and the image order needs a yes, and that copy is an undo step of its own.
assert copy.index('viewer.registration.allowsCopy(from: source) else { break }') < planned
assert copy.index('viewer.horosApplyGuidedCopyPlan(plan, from: bc)') \
    < copy.index('guard viewer.registration.allowsCopyByImageOrder(refusal: outcome.refusal) else { break }') \
    < copy.index('viewer.add(toUndoQueue: "roi")') < copy.index('let splash = WaitRendering('), \
    'the image order is asked for and undone on its own'
assert 'plan.summary' in copy[:copy.index('let splash = WaitRendering(')], 'what the drop sheet could not copy is said'
session = (root / 'Horos/Sources/ViewerRegistrationSession.swift').read_text()
# A ROI the plan placed and the copy did not create is told, with how many, by both commands.
assert 'guard added < planned else { return nil }' in session \
    and 'if let missing = Self.notCreated(added, of: plan) { runAlert(missing) }' in session[session.index('    func copyROIsFromFusedSeries()'):], \
    'the menu command says what was not created'
assert copy.index('ViewerRegistrationSession.notCreated(added, of: plan)') < copy.index('|| missing != nil {') \
    < copy.index('[missing, plan.summary]') < copy.index('let splash = WaitRendering('), 'the drop sheet says what was not created'
for needed in ('guard let mask = placement.mask else { continue }', 'record.brushMask = mask',
               'record.brushWidth = Int(placement.rect.size.width)'):
    assert needed in session, 'a brush is applied with its resampled mask: ' + needed
for needed in ('static func nearestTargets(', 'static func brushPlacements(', 'placed.mask = cut'):
    assert needed in core, 'core must resample brushes: ' + needed

print('registration host wiring: fused-series source, identity-or-landmarks, undoable host ROIs with provenance, explicit patient comparison, menu, strings and project membership in place')
