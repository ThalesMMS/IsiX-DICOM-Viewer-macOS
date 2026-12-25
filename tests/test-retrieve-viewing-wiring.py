#!/usr/bin/env python3
"""Retrieve-and-view reaches the host viewer through the existing routes.

Source level, on the real methods, with `<git revision>` as an optional
argument for the negative control:

* the query controller begins one viewing session per selected item, opens a
  pending item on the database batch that brings its study (not only on the
  one-second timer), keeps polling while the transfer runs, records the
  opening, and settles the state from the peer's counters and the confirmed
  inventory when the transfer thread ends; a completed C-STORE for a pending
  study nudges the importer;
* the viewer coalesces same-series reloads, restores the operator's image by
  SOP instance and frame instead of resetting to the first, and reports the
  new local count;
  (its -retrieveStatusOverlay, -isReceivingPartialSeries and
  -retrieveViewingStateChanged: are Swift, in
  ViewerController+RetrieveAndView.swift, declared for Objective-C in
  ViewerController+RetrieveAndView.h, which ViewerController.h imports; the
  refresh and the status are the viewer's ProgressiveRetrieveState;)
* the image view draws the retrieve status over the image;
* every 3D window opened from the viewer (volume rendering, surface, the
  MPRs, PET-CT, curved MPR, endoscopy) follows the state of its source series,
  from its opening only, and asks it before a DICOM export;
* the preference that gates the new arrival behaviour is registered on.
"""
from pathlib import Path
import re
import subprocess
import sys

root = Path(__file__).resolve().parents[1]


def read(path):
    if len(sys.argv) > 1:
        return subprocess.run(['git', '-C', str(root), 'show', sys.argv[1] + ':' + path], capture_output=True).stdout.decode('latin1')
    return ((root / path).read_bytes() if (root / path).exists() else b'').decode('latin1')


def read_if_present(path):
    """A file added by the Swift migration: absent at an older revision given for the negative control."""
    if len(sys.argv) > 1:
        shown = subprocess.run(['git', '-C', str(root), 'show', sys.argv[1] + ':' + path], capture_output=True)
        return shown.stdout.decode('latin1') if shown.returncode == 0 else ''
    return (root / path).read_bytes().decode('latin1')


# The Query window is Swift, split by responsibility; what it exposes to the
# Objective-C callers is its @objc declarations.
query = ''.join(read('Horos/Sources/%s.swift' % name) for name in (
    'QueryController', 'QueryController+Retrieve', 'QueryController+Results'))
viewer = read('Horos/Sources/ViewerController.m')
viewer_header = read('Horos/Sources/ViewerController.h')
viewer_retrieve = read_if_present('Horos/Sources/ViewerController+RetrieveAndView.swift')
viewer_retrieve_header = read_if_present('Horos/Sources/ViewerController+RetrieveAndView.h')
# -drawOrientation:, which draws the status, is Swift; a revision
# before it has the Objective-C in DCMView.m, which is read only then.
ORIENTATION = 'Horos/Sources/DCMView+WindowLevel+Coordinates.swift'
if len(sys.argv) > 1:
    shown = subprocess.run(['git', '-C', str(root), 'show', sys.argv[1] + ':' + ORIENTATION], capture_output=True)
    orientation = shown.stdout.decode('utf-8') if shown.returncode == 0 else None
else:
    orientation = (root / ORIENTATION).read_text(encoding='utf-8') if (root / ORIENTATION).is_file() else None
sys.path.insert(0, str(Path(__file__).resolve().parent))
import default_preferences  # noqa: E402
defaults = default_preferences.registered()
failures = []


def method(source, signature, terminator='\n}\n'):
    start = source.find(signature)
    if start < 0:
        return ''
    return source[start:source.find(terminator, start) + len(terminator)]


# --- query controller ---------------------------------------------------------
END = '\n    }\n'
begin = method(query, '    public func retrieveAndView(_ sender: Any?) {\n', END)
if 'RetrieveViewing.shared.begin(studyUID: QueryController.viewingStudyUID(item), seriesUID: QueryController.viewingSeriesUID(item), at: now)' not in begin:
    failures.append('retrieveAndView: does not begin a viewing session per selected item')
if begin.find('retrieve(self, onlyIfNotAvailable: true, forViewing: true)') < begin.find('RetrieveViewing.shared.begin('):
    failures.append('the session must exist before the transfer starts, or the first batch cannot open it')

added = method(query, '    nonisolated func observeDatabaseAddNotification(_ notification: Notification) {\n', END)
if 'concernsPending(studyUIDs:' not in added or '#selector(openPendingRetrieveAndViewItems(forStudyUIDs:))' not in added:
    failures.append('a database batch does not open the pending items it concerns')
if 'series.study.studyInstanceUID' not in added:
    failures.append('the batch must be matched by study instance UID')

check = method(query, '    func checkAndView(_ item: Any?) {\n', END) + \
    method(query, '    private func checkAndView(_ item: Any?, in context: NSManagedObjectContext,', END)
if 'if checkAndViewTry < 0 && !pending {' not in check:
    failures.append('checkAndView: still gives up on the timer alone')
if check.count('browser?.database = db') != 1 or check.find('if hidden {') > check.find('browser?.database = db') or check.count('hidden = true') != 2:
    failures.append('checkAndView: brings the window back to the local database before there is an image to open')
if check.count('RetrieveViewing.shared.viewerOpened(studyUID:') != 2:
    failures.append('both the study and the series opening must be recorded (found %d)' % check.count('RetrieveViewing.shared.viewerOpened(studyUID:'))
if 'let tries = self.checkAndViewTry\n                    self.checkAndViewTry -= 1\n                    if (tries > 0 || stillPending || arriving) && self.sendToPopup.indexOfSelectedItem == 0 {' not in check:
    failures.append('checkAndView: does not keep polling while the transfer runs')
if 'browser.showEntireDatabase()\n' not in check or 'browser.refreshStudyList(whileHidden: true)\n' not in check.split('browser.showEntireDatabase()\n', 1)[-1].split('if browser.findAndSelectFile', 1)[0]:
    failures.append('checkAndView: a study in the database stays unlisted, and unopened, while the server mode hides the browser')

perform = method(query, '    private nonisolated func performRetrieveOnThisThread(_ given: [Any], to destination: DICOMNode?, turns: RetrieveQueue.Turns?, getRefusals: GetBatchRefusal?) {\n', END)
settle = method(query, '    nonisolated func settleRetrieveViewing(forItems items: [Any]!, cancelled: Bool) {\n', END)
# Cancellation is read on the transfer thread, as the argument; settling hops
# to the main thread itself.
if 'settleRetrieveViewing(forItems: Self.comingHere(given, to: destination), cancelled: refused || Thread.current.isCancelled)' not in perform \
        or 'DispatchQueue.main.async' not in settle:
    failures.append('the end of the transfer thread does not settle the viewing state on the main thread')
# One way out: both forms go through it, no early exit skips it, and what may
# leave early (the refusals, the transfer itself) is called from inside it.
for signature in ('    nonisolated func performRetrieve(_ array: [Any], to destination: DICOMNode?, turns: RetrieveQueue.Turns, getRefusals: GetBatchRefusal) {\n',
                  '    public nonisolated func performRetrieve(_ array: [Any]!) {\n',
                  '    nonisolated func performRetrieve(_ array: [Any], to destination: DICOMNode?) {\n'):
    form = method(query, signature, END)
    if not re.search(r'performRetrieveOnThisThread\(|performRetrieve\(array \?\? \[\], to: windowState\.sendToNode\)', form) or 'return' in form:
        failures.append('a retrieve can leave without ending its viewing: %s' % signature.strip())
refuses = method(query, '    private nonisolated func refusesRetrieve(_ given: [Any], to destination: DICOMNode?) -> Bool {\n', END)
if re.findall(r'.*\breturn\b.*', perform) != ['        guard turns == nil else { return }'] \
        or perform.index('guard turns == nil') < perform.index('forgetRetrieveInTransfer(given, to: destination)') or 'let refused = turns == nil && isGone(destination, for: given) || refusesRetrieve(turns?.remaining ?? given, to: destination)' not in perform or 'askNodes(for: given' not in perform \
        or 'forgetRetrieveInTransfer(given, to: destination)' not in perform:
    failures.append('performRetrieve: an exit leaves its items in transfer or their viewing waiting')
# A queued retrieve ends them once, after its last turn: one that yields to
# another is still to bring what the viewer waits for.
queued = method(query, '    nonisolated func performQueuedRetrieve(_ items: [Any], to destination: DICOMNode?, ticket: RetrieveQueue.Ticket, status: String) {\n', END)
turns_over = queued[queued.rfind('\n            }\n'):]
if queued.count('settleRetrieveViewing(') != 2 \
        or 'settleRetrieveViewing(forItems: Self.comingHere(items, to: destination).filter { turns.hasEnded($0 as AnyObject) }, cancelled: false)' not in turns_over \
        or 'settleRetrieveViewing(forItems: Self.comingHere(turns.remaining, to: destination), cancelled: true)' not in turns_over:
    failures.append('a queued retrieve does not end its viewings once, after its last turn')
if 'browserDatabase != nil' not in refuses or 'listenerRequired(forEveryRetrieveMode:' not in refuses:
    failures.append('the refusals of a retrieve are not decided before its one way out')
if 'if refused { stopLookingForImages(of: given) }' not in perform:
    failures.append('after a refusal the tries to open the study go on')
if 'viewing.transferEnded(studyUID:' not in settle:
    failures.append('settling does not end the viewing session')
for needed in ('countOfSuboperations', 'countOfSuccessfulSuboperations', 'imageInventoryConfirmed', 'localCompleteness(forItem:',
               'node.retrieveInventory', 'inventory.inventoryConfirmed', 'inventory.scopeImportedCount', 'inventory.scopeExpectedCount'):
    if needed not in settle:
        failures.append('the settled state ignores %s' % needed)
refresh = method(query, '    nonisolated func retrieveInventoryDidRefresh(_ notification: Notification) {\n', END)
if 'importedCountChanged(studyUID:' not in refresh or 'inventory.scopeImportedCount' not in refresh:
    failures.append('what is indexed after the transfer ended does not reach the viewing state')
if '} else if !inventory.needsAttention && inventory.receivedAwaitingImportCount == 0 {' not in settle \
        or '(expected, failed) = (inventory.scopeImportedCount, 0)' not in settle:
    failures.append('a study without what its node cannot send ends as interrupted')
if 'expected = max(expected, inventory.reportedCount)' not in settle:
    failures.append('a study its node lists short of its count ends as whole')
if 'guard Thread.isMainThread else {' not in settle:
    failures.append('settling can run off the main thread, where the state is not read')

# A transfer that never starts still has to end the session it was begun for:
# an already complete study, or a selection refused because the destination is
# another node. Not that of a study already in transfer, or in line: the
# retrieve that brings it ends it, and it goes ahead.
retrieve = method(query, '    func retrieve(_ sender: Any?, onlyIfNotAvailable: Bool, forViewing: Bool, items: [Any]!, showGUI: Bool) {\n', END)
if 'settleRetrieveViewing(forItems: unstarted' not in retrieve:
    failures.append('a viewing session whose transfer never starts is never settled; the viewer keeps saying "transfer in progress"')
if 'startedTransfer = true' not in retrieve or 'if startedTransfer {' not in retrieve:
    failures.append('the items handed to the transfer thread are not told apart from the ones that were not')
if 'unstarted.removeObjects(in: selectedItems' not in retrieve:
    failures.append('items that did start a transfer would be settled twice')
if retrieve.count('into: selectedItems) { arrivingItems.append(item) }') + retrieve.count('into: selectedItems) {\n                arrivingItems.append(item)') != 2 \
        or 'if !forViewing || destination == nil { unstarted.removeObjects(in: arrivingItems) }' not in retrieve:
    failures.append('a double click on a study already in transfer says "interrupted" while its images arrive')
if 'RetrieveQueue.shared.startAhead(whatBrings: QueryController.stringID(forStudy: item))' not in retrieve:
    failures.append('a double click on a study that waits in the queue waits for the others')

# The retrieve that brings it may be an automatic one, which may leave before it
# tells the viewers anything, over a viewer already open on part of the study.
automatic = method(read('Horos/Sources/QueryController+Network.swift'),
                   '    public nonisolated class func retrieveStudies(_ studies: [Any]!, showErrors: Bool, checkForPreviousAutoRetrieve: Bool) {\n', END)
left = automatic[automatic.rfind('RetrieveInTransfer.withLock { $0[transfer] = nil }'):]
if 'RetrieveViewing.shared.transferEnded(studyUID: viewingStudyUID(object)' not in left or 'isPending(' in left:
    failures.append('a study opened during an automatic retrieve that asks for nothing says "transfer in progress" for ever')

# Whoever asks for a retrieve, it goes through the query node's move, which
# tells the viewers from its first request to its end.
node = read('Horos/Sources/DCMTKQueryNode+Retrieve.swift')
move = method(node, '    func move(_ dictionary: [AnyHashable: Any]!, retrieveMode: Int32) {\n', END)
begins = method(node, '    private func beginArrivals(settles: Bool) -> RetrieveArrivals? {\n', END)
ends = method(node, '    private func endArrivals(_ arrivals: RetrieveArrivals, incomplete: Bool, broken: Bool, nodeCount: Int) {\n', END)
if 'if localRetrieve && !Thread.current.isCancelled && (noSmartMode || currentRetrieveInventory()?.isSatisfied != true) {\n                    viewing = beginArrivals(' not in move \
        or not 0 < move.find('beginRetrieveInventory(forCGET: get)') < move.find('beginArrivals(') < move.find('retrieveDICOMweb()') < move.find('try retrieveDIMSE('):
    failures.append('a retrieve to this computer does not tell the viewers before its first image, or tells them when nothing is to come')
if not 0 < move.find('inventory.finish()') < move.find('endArrivals(viewing,') \
        or re.search(r'\breturn\b', re.sub(r'//.*', '', move[move.find('beginArrivals('):])):
    failures.append('a retrieve can end, or be judged, without the viewers being told')
if 'RetrieveViewing.shared.transferBegan(' not in begins or 'NetworkPreferences.progressiveRetrieveViewing' not in begins \
        or 'viewersShow(studyInstanceUID: study)' not in begins or begins.find('viewersShow') > begins.find('refreshRetrieveInventoryWithoutWaiting()'):
    failures.append('the images that arrive are not counted for the viewers, or are counted for a study nobody looks at')
if 'RetrieveViewing.shared.transferFinished(' not in ends or 'removeObserver(arrivals.batches)' not in ends:
    failures.append('the end of a retrieve does not end what the viewers say of it')
if 'd[DCMTKQueryNode.settlesViewingKey] = true' not in query:
    failures.append('a retrieve of the window ends a double click before its last images open the viewer')
inventory_node = read('Horos/Sources/DCMTKQueryNode+RetrieveInventory.swift')
if inventory_node.count('tellCountHere()') != 2:
    failures.append('the count of what is here does not reach the viewers when the inventory is refreshed')
# A volume of a transfer nobody double-clicked is local again once it ended whole.
if 'let tracked = source.tracked || state?.opensViewer == true' not in read('Horos/Sources/ProgressiveRetrieveState.swift'):
    failures.append('a reconstruction stays unverified after a transfer that ended whole')

nudge = method(query, '    nonisolated func observeStoreCompletedNotification(_ notification: Notification) {\n', END)
if 'DatabaseIngest.process.instanceQueued(ofStudy: study)' not in nudge:
    failures.append('a completed C-STORE does not nudge the importer')

# The nudge serves an item that waits for the study and a viewer that shows it,
# whoever asked for the retrieve; the listener gives it without a query window.
ingest = (root / 'Horos/Sources/DatabaseIngest.swift').read_text()
queued = method(ingest, '    func instanceQueued(ofStudy studyUID: String) {\n', '\n    }\n')
for what, needle in [('an item that waits for the study', 'RetrieveViewing.shared.importNudgeWanted(studyUID: studyUID, at: now)'),
                     ('the progressive display preference', 'NetworkPreferences.progressiveRetrieveViewing'),
                     ('the throttle of the viewer check', 'RetrieveViewing.shared.shownStudyCheckWanted(studyUID: studyUID, at: now)'),
                     ('a viewer that shows the study', 'processGraph.viewersShow(studyInstanceUID: studyUID)')]:
    if needle not in queued:
        failures.append(f'an instance queued for import does not nudge the importer for {what}')
if queued.find('onMainRunLoop') < 0 or queued.find('onMainRunLoop') > queued.find('viewersShow'):
    failures.append('the displayed viewers are read off the main run loop')
listener = (root / 'Horos/Sources/SCPDatabaseSession.swift').read_text()
if 'DatabaseIngest.process.instanceQueued(ofStudy: studyInstanceUID)' not in listener:
    failures.append('a C-STORE received with no query window open does not nudge the importer')
# A pass that gives way to a loading viewer is asked again, not dropped.
schedule = method(ingest, '    func schedulePass(over database: DicomDatabase) {\n', '\n    }\n')
if 'passesYieldedToViewers.yield(pass.ingestIdentifier)' not in schedule or 'ingest.schedulePass(over: pass.database)' not in schedule:
    failures.append('a pass that yields to a loading viewer is dropped instead of asked again')
if 'name: NSNotification.Name("HorosDICOMStoreCompleted")' not in query:
    failures.append('the store-completed notification is not observed')

for declaration in ('@objc(pendingRetrieveAndViewItems)\n    public nonisolated func pendingRetrieveAndViewItems() -> [Any] {',
                    '@objc(openPendingRetrieveAndViewItemsForStudyUIDs:)\n    public func openPendingRetrieveAndViewItems(forStudyUIDs studyUIDs: [Any]!) {'):
    if declaration not in query:
        failures.append('QueryController does not expose %r' % declaration.split('\n')[0])

# --- viewer -------------------------------------------------------------------
refresh = method(viewer, '-(void)refreshDatabase:(NSArray*)newImages\n')
# Since the class is Swift, -refreshDatabase: is in ViewerController+DatabaseRefresh.swift
# and the observers are registered by the viewer's graph (ViewerSessionGraph+ViewerLife.swift);
# the refresh itself is the viewer's ProgressiveRetrieveState since it left ViewerController,
# with -refreshDatabase: as its façade.
swift_refresh = read_if_present('Horos/Sources/ViewerController+DatabaseRefresh.swift') if not refresh else ''
swift_lifecycle = read_if_present('Horos/Sources/ViewerSessionGraph+ViewerLife.swift') if not refresh else ''
progressive = read_if_present('Horos/Sources/ProgressiveRetrieveState.swift') if not refresh else ''
if progressive:
    if 'ProgressiveRetrieveState.of(self).refresh(self, newImages: newImages) { super.refreshDatabase(newImages) }' not in swift_refresh:
        failures.append('-refreshDatabase: does not hand the refresh to the viewer\'s ProgressiveRetrieveState')
    refresh = progressive[progressive.index('    func refresh(_ viewer: ViewerController, newImages: [Any]?, passOn: () -> Void) {'):]
    spelled = {'[coalescer requestAt: now]': 'coalescer?.request(at: now)',
               'indexOfSOPInstanceUID: shownSOP frame: shownFrame': 'RetrieveViewing.index(ofSOPInstanceUID: shownSOP, frame: shownFrame',
               'shownSOP = ': 'let shownSOP = ',
               'openViewerFromImages:': '.openViewer(fromImages:',
               'localCountChangedForStudyUID:': 'RetrieveViewing.shared.localCountChanged(studyUID:',
               '[coalescer appliedAt:': 'coalescer?.applied(at:',
               'afterDelay: wait': 'refreshLater(viewer, newImages: newImages, after: wait, replacing: true)'}
elif swift_refresh:
    refresh = swift_refresh[swift_refresh.index('    public override func refreshDatabase(_ newImages: [Any]!) {'):]
    spelled = {'[coalescer requestAt: now]': 'coalescer?.request(at: now)',
               'indexOfSOPInstanceUID: shownSOP frame: shownFrame': 'RetrieveViewing.index(ofSOPInstanceUID: shownSOP, frame: shownFrame',
               'shownSOP = ': 'let shownSOP = ',
               'openViewerFromImages:': '.openViewer(fromImages:',
               'localCountChangedForStudyUID:': 'RetrieveViewing.shared.localCountChanged(studyUID:',
               '[coalescer appliedAt:': 'coalescer?.applied(at:',
               'afterDelay: wait': 'afterDelay: wait'}
else:
    spelled = {key: key for key in ('[coalescer requestAt: now]', 'indexOfSOPInstanceUID: shownSOP frame: shownFrame', 'shownSOP = ',
                                    'openViewerFromImages:', 'localCountChangedForStudyUID:', '[coalescer appliedAt:', 'afterDelay: wait')}
if spelled['[coalescer requestAt: now]'] not in refresh or spelled['afterDelay: wait'] not in refresh:
    failures.append('same-series reloads are not coalesced')
if spelled['indexOfSOPInstanceUID: shownSOP frame: shownFrame'] not in refresh:
    failures.append('the reload does not restore the operator\'s image by SOP instance and frame')
if refresh.find(spelled['shownSOP = ']) > refresh.find(spelled['openViewerFromImages:']):
    failures.append('the shown image must be captured before the reload replaces the lists')
if spelled['localCountChangedForStudyUID:'] not in refresh:
    failures.append('the reload does not report the new local count')
if spelled['[coalescer appliedAt:'] not in refresh:
    failures.append('the coalescer is never told a reload ran')

for signature in ('@objc(retrieveStatusOverlay)\n    func retrieveStatusOverlay() -> String! {\n',
                  '@objc(isReceivingPartialSeries)\n    func isReceivingPartialSeries() -> Bool {\n',
                  '@objc(retrieveViewingStateChanged:)\n    func retrieveViewingStateChanged(_ note: Notification!) {\n'):
    if not method(viewer_retrieve, signature, '\n    }\n'):
        failures.append('ViewerController+RetrieveAndView.swift lacks %s' % signature.strip().split('\n')[0])
if 'name:@"HorosRetrieveViewingStateDidChange"' not in viewer \
        and 'name: Notification.Name("HorosRetrieveViewingStateDidChange")' not in (swift_lifecycle or ''):
    failures.append('the viewer does not redraw on a state change')
if '#import "ViewerController+RetrieveAndView.h"' not in viewer_header:
    failures.append('ViewerController.h does not import ViewerController+RetrieveAndView.h')
# Objective-C sees the two by their @objc names, through the generated interface.
for declaration in ('@objc(retrieveStatusOverlay)', '@objc(isReceivingPartialSeries)'):
    if declaration not in (viewer_retrieve or ''):
        failures.append('ViewerController+RetrieveAndView.swift does not export %r' % declaration)

# --- image view ---------------------------------------------------------------
if orientation is None:
    view = read('Horos/Sources/DCMView.m')
    if 'retrieveStatusOverlay]' not in view or 'DrawNSStringGL: receiving' not in view:
        failures.append('DCMView does not draw the retrieve status')
    if view.find('DrawNSStringGL: receiving') < view.find('self.curDCM.missingPixelsReason.length'):
        failures.append('the retrieve status must follow the missing-pixels reason, both truthful about the frame')
elif 'AnnotationOverlayLayout(' in orientation:
    # The notices under the top letter are drawn in order by the layout.
    status = "if self.is2DViewer(), let receiving = (self.windowController() as? ViewerController)?.retrieveStatusOverlay(), !receiving.isEmpty {\n            notices.append(receiving)"
    missing = 'if let missing = self.curDCM?.missingPixelsReason, !missing.isEmpty {\n            notices.append(missing)'
    if status not in orientation or 'notices: notices)' not in orientation:
        failures.append('DCMView does not draw the retrieve status')
    if orientation.find(status) < orientation.find(missing) or orientation.find(missing) < 0:
        failures.append('the retrieve status must follow the missing-pixels reason, both truthful about the frame')
else:
    if ('private let kRetrieveStatusOverlay = #selector(ViewerController.retrieveStatusOverlay)' not in orientation
            or 'objcProperty(objcObject(self.windowController()), kRetrieveStatusOverlay)' not in orientation
            or 'self.drawNSStringGL(receiving as String?' not in orientation):
        failures.append('DCMView does not draw the retrieve status')
    if orientation.find('self.drawNSStringGL(receiving as String?') < orientation.find('if ((objcProperty(self.curDCM, kMissingPixelsReasonGetter) as! NSString?)?.length ?? 0) != 0 {'):
        failures.append('the retrieve status must follow the missing-pixels reason, both truthful about the frame')

# --- 3D windows ---------------------------------------------------------------
launcher = read('Horos/Sources/ThreeDViewerLauncher.swift')
for opening, needed in (('volumeRenderingWindow(mode: String?)', 'renderer'), ('surfaceRenderingWindow()', 'made'),
                        ('orthogonalMPRWindow()', 'made'), ('orthogonalPETCTWindow()', 'made'), ('endoscopyWindow()', 'made'),
                        ('obliqueMPRWindow()', 'made'), ('curvedMPRWindow()', 'made')):
    body = method(launcher, '    func %s -> ' % opening, END)
    monitor = '%s?.reconstructionSource = ReconstructionSourceMonitor(window: %s?.window, primary: viewer' % (needed, needed)
    # The orthogonal MPR is of one series; with a fused one the PET-CT opens.
    if opening != 'orthogonalMPRWindow()':
        monitor += ', fusion: '
    if body.count('ReconstructionSourceMonitor(') != 1 or monitor not in body:
        failures.append('%s does not say in its window that its source series is arriving or changed' % opening)
    elif body.find(monitor) < body.find('handOver(' + needed + ')'):
        failures.append('%s watches the source of a window it found open' % opening)
for name, signature, monitored in (
        ('VRController+Export', 'public final func exportDICOMFile(', 'reconstructionSource'),
        ('MPRController', 'private func beginExport(asMovie: Bool)', 'reconstructionSource'),
        ('OrthogonalMPRViewer', 'public dynamic func exportDICOMFile(', 'reconstructionSource'),
        ('OrthogonalMPRPETCTViewer', 'public dynamic func exportDICOMFile(', 'reconstructionSource'),
        ('CPRController', 'private dynamic func exportDICOMFile(', 'reconstructionSource'),
        ('SRView+Export', 'func exportDICOMFile(', 'controller?.reconstructionSource'),
        ('EndoscopyVRView', 'public func exportDICOMFile(', 'endoscopy?.reconstructionSource')):
    body = method(read('Horos/Sources/%s.swift' % name), '    ' + signature, END)
    asked = body.find('guard %s?.allowsVolumeOperation() != false else { return }' % monitored)
    if asked < 0 or 0 <= body.find('beginSheet(') < asked:
        failures.append('%s exports DICOM images of a volume that is incomplete or changed' % name)
if 'let endoscopy = window?.windowController as? Window3DController' not in read('Horos/Sources/EndoscopyVRView.swift'):
    failures.append('the endoscopy export asks the controller of its rendering, which follows no source')

# --- preference ---------------------------------------------------------------
if defaults.get('HorosProgressiveRetrieveViewing') != 'YES':
    failures.append('HorosProgressiveRetrieveViewing is not registered on by default')

if failures:
    for failure in failures:
        print('FAIL:', failure)
    raise SystemExit(1)
print('ok: retrieve-and-view is wired through the query window, the viewer reload and the image overlay')
