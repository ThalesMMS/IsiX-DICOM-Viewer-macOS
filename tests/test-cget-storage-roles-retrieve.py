#!/usr/bin/env python3
"""The application's C-GET association in each form of its storage roles, against two synthetic nodes.

A C-GET receives its images on storage presentation contexts of its own
association. The adapter proposes them with a role selection item naming this
end the SCP, as the standard asks, or, when the caller asks, with both roles
or with no role selection item; it tells how many of them the node accepted,
and its C-GET loop stores what arrives on any accepted context.

The adapter's own files (IsiXDCMTKQueryRetrieveSCU.mm, the C-GET loop of
IsiXDCMTKGetUser.mm and the store of IsiXDCMTKSCPDatabase.mm) are compiled
here against the DCMTK the Debug build installed, with a driver that opens
one association in the form it is given, sends the C-GET when a storage
context was accepted, publishes what arrives into a folder and releases.
tools/serve-cget-fixture.py is the node, under a Python with pynetdicom:

- as a node that follows the standard, the first form is accepted and the
  study arrives on that one association;
- with --refuse-storage-roles scp, the first form is associated with no storage
  context accepted, and released without a C-GET; both roles and no role
  selection are answered without a role selection item and the study arrives
  on contexts accepted with the default roles;
- with --video, a node that converts nothing also serves a video, which arrives
  in the syntax it is stored in, MPEG-4.

Which form follows which, and what is remembered of a node, is the rule of
GetStorageRoles in IsiXDICOMNetwork, tested there; the Swift that applies it
to these associations (DCMTKQueryNode+Network.swift) is not compiled here.
The check of the association answer is stubbed to accept (see
test-dcmtk-role-parser.py). Exits 2 without the build or without pynetdicom.

A node that refuses every form is asked by one C-GET of a retrieve and told in
one notice: the rule is GetRetrieveRefusal's, tested in IsiXDICOMNetwork too.
That the retrieve applies it at each place it asks again is read in its
source, before anything is built.

In a retrieve of several studies the refusal is of the batch: the studies that
follow from the same node are not asked, and the batch gives the notice once,
with how many did not come. The rule is GetBatchRefusal's, tested in
IsiXDICOMNetwork; that the query window's retrieve applies it is read in its
source too.
"""
import json
import socket
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from dcmtk_scp_adapter import ADAPTERS, ROOT, build  # noqa: E402
from python_with import interpreter_or_skip  # noqa: E402

DRIVER = r'''
#import <Foundation/Foundation.h>
#import "IsiXDCMTKDataset.h"
#import "IsiXDCMTKQueryRetrieveSCU.h"
#include "IsiXDCMTKRetrieveLoops.hpp"
#include <cstdio>
#include <cstdlib>
#include <cstring>

// The C-MOVE loop is the application's own and is not exercised here.
OFCondition HorosDIMSEMoveUser(T_ASC_Association*, T_ASC_PresentationContextID, T_DIMSE_C_MoveRQ*, DcmDataset*,
    DIMSE_MoveUserCallback, void*, T_DIMSE_BlockingMode, int, T_ASC_Network*, DIMSE_SubOpProviderCallback, void*,
    T_DIMSE_C_MoveRSP*, DcmDataset**, DcmDataset**, OFBool, NSUInteger (NS_NOESCAPE ^)(void), int) { return EC_IllegalCall; }

static NSString *receiving, *published;
static int stored = 0;

@interface Database : NSObject <IsiXDCMTKSCPDatabase>
@end
@implementation Database
- (IsiXDCMTKSCPRequestStart)startFindWithSOPClass:(NSString *)sopClass identifier:(IsiXDCMTKDataset *)identifier
{
    return IsiXDCMTKSCPRequestStartNoMatch;
}
- (BOOL)nextFindResponse:(IsiXDCMTKDataset *)response { return NO; }
- (IsiXDCMTKSCPRequestStart)startRetrieveWithSOPClass:(NSString *)sopClass identifier:(IsiXDCMTKDataset *)identifier
                                     moveDestination:(NSData *)moveDestination
{
    return IsiXDCMTKSCPRequestStartNoMatch;
}
- (NSInteger)retrieveCount { return 0; }
- (NSString *)nextRetrievePath { return nil; }
- (void)cancelRetrieve {}
- (NSString *)receivingDirectory { return receiving; }
- (NSString *)publishReceivedFileAtPath:(NSString *)path
{
    NSError *error = nil;
    NSString *destination = [published stringByAppendingPathComponent:path.lastPathComponent];
    return [NSFileManager.defaultManager moveItemAtPath:path toPath:destination error:&error] ? nil : error.localizedDescription;
}
- (BOOL)namesSenderInReceivedFiles { return NO; }
- (BOOL)namesCalledTitleInReceivedFiles { return NO; }
- (void)didStoreInstanceWithAttributes:(NSDictionary<NSNumber *, NSData *> *)attributes { stored++; }
- (void)didEndStoreOfInstance:(NSString *)sopInstanceUID study:(NSString *)studyInstanceUID
                       series:(NSString *)seriesInstanceUID status:(uint16_t)status {}
- (void)associationEndedIncomplete {}
- (void)close {}
@end

static NSData *bytes(const char *text) { return [NSData dataWithBytes:text length:strlen(text)]; }

// port, called AE title, study, form (0 SCP, 1 both roles, 2 no role selection), receiving folder, published folder
int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc != 7) return 2;
        receiving = [NSString stringWithUTF8String:argv[5]];
        published = [NSString stringWithUTF8String:argv[6]];
        IsiXDCMTKAssociationParameters *parameters = [[IsiXDCMTKAssociationParameters alloc] init];
        parameters.callingAETitle = @"ROLETEST";
        parameters.calledAETitle = [NSString stringWithUTF8String:argv[2]];
        parameters.peerHost = @"127.0.0.1";
        parameters.peerPort = atoi(argv[1]);
        parameters.abstractSyntax = @"1.2.840.10008.5.1.4.1.2.2.3";
        parameters.acseTimeout = parameters.dimseTimeout = 20;
        parameters.getStorageRoles = atoi(argv[4]);
        NSError *error = nil;
        IsiXDCMTKAssociation *association = [[IsiXDCMTKAssociation alloc] initWithParameters:parameters error:&error];
        if (!association) {
            printf("associated=0 reason=%s\n", error.localizedDescription.UTF8String ?: "");
            return 1;
        }
        NSError *requested = [association request];
        const BOOL associated = requested == nil && association.hasAssociation;
        const BOOL service = associated && [association acceptsAbstractSyntax:parameters.abstractSyntax];
        const NSUInteger storage = association.acceptedGetStorageContextCount;
        int sent = 0, good = 0;
        unsigned completed = 0, failed = 0, status = 0xffff;
        if (service && storage > 0) {
            IsiXDCMTKDataset *identifier = [[IsiXDCMTKDataset alloc] init];
            [identifier putValue:bytes("STUDY") forTag:0x00080052 error:NULL];
            [identifier putValue:bytes(argv[3]) forTag:0x0020000D error:NULL];
            IsiXDCMTKRetrieveResult *result = [association getWithIdentifier:identifier
                storage:^id<IsiXDCMTKSCPDatabase>(NSString *calledAETitle) { return [[Database alloc] init]; }
                progress:^(BOOL counted, NSUInteger accounted, NSUInteger finished) {}
                incoming:^{}];
            sent = 1;
            good = result.conditionGood ? 1 : 0;
            completed = result.completed;
            failed = result.failed;
            status = result.status;
        }
        const int released = associated && [association releaseAssociation] == nil ? 1 : 0;
        printf("associated=%d service=%d storage=%lu sent=%d good=%d completed=%u failed=%u status=%u stored=%d released=%d\n",
               associated ? 1 : 0, service ? 1 : 0, (unsigned long)storage, sent, good, completed, failed, status, stored, released);
    }
    return 0;
}
'''

INSTANCES = 6
# One for each of the four classes served, and one more for the video of the
# multiframe ultrasound.
SERVED_CONTEXTS = 5
VIDEO_CLASS, VIDEO_SYNTAX = b'1.2.840.10008.5.1.4.1.1.77.1.1.1', b'1.2.840.10008.1.2.4.102'
failures = []


def check(condition, what):
    if not condition:
        failures.append(what)


def free_port():
    with socket.socket() as probe:
        probe.bind(('127.0.0.1', 0))
        return probe.getsockname()[1]


def serve(python, folder, *options):
    """Starts the node; gives the process, its port and the study it serves."""
    port = free_port()
    process = subprocess.Popen([python, str(ROOT / 'tools/serve-cget-fixture.py'), str(folder), '--port', str(port), *options],
                               stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    study = None
    for line in process.stdout:
        if line.startswith('study '):
            study = line.split()[1]
        if 'listening on' in line:
            return process, port, study
    process.wait(timeout=10)
    print('FAIL: the node did not start (exit %s)' % process.returncode)
    sys.exit(1)


def ask(executable, port, study, form, folder):
    """One association of the driver in `form`; its answer as numbers, and the files it published."""
    receiving, published = folder / ('receiving-%d' % form), folder / ('published-%d' % form)
    receiving.mkdir()
    published.mkdir()
    try:
        run = subprocess.run([str(executable), str(port), 'CGETFIX', study, str(form), str(receiving), str(published)],
                             capture_output=True, text=True, timeout=120)
    except subprocess.TimeoutExpired:
        print('FAIL: the association in form %d did not end within 120 s' % form)
        sys.exit(1)
    line = next((text for text in run.stdout.splitlines() if text.startswith('associated=')), '')
    if run.returncode or not line:
        print(run.stdout[-1500:], run.stderr[-1500:])
        print('FAIL: the driver failed in form %d (exit %d)' % (form, run.returncode))
        sys.exit(1)
    answer = {key: int(value) for key, _, value in (pair.partition('=') for pair in line.split()) if value.isdigit()}
    answer['files'] = len(list(published.iterdir()))
    answer['left'] = len(list(receiving.iterdir()))
    return answer


network = (ROOT / 'Horos/Sources/DCMTKQueryNode+Network.swift').read_text()
retrieve = (ROOT / 'Horos/Sources/DCMTKQueryNode+Retrieve.swift').read_text()
get = network[network.index('private func associateForGet('):network.index('private func associate(')]
check(get.index('getRetrieveRefusal?.asksAgain == false') < get.index('GetStorageRoleMemory.process.attempts('),
      'a C-GET is associated before the retrieve is asked whether its node refused every form')
check('getRetrieveRefusal?.record(negotiation, endOf: storageRoles)' in network, 'the refusal of the last form is not recorded for the retrieve')
check('if quietly && !failure.refusedInEveryForm {' in network, 'a refusal of every form met by a quiet attempt is not told')
check('if failure.refusedInEveryForm { getRetrieveRefusal?.markTold() }' in network, 'the notice of the refusal is not recorded as told')
again = retrieve[:retrieve.index('try retryMissingDIMSEInstances(')].rsplit('if localRetrieve', 1)[-1]
check('getRefusal?.asksAgain != false' in again, 'what is missing is asked again of a node that refused every form')
level = retrieve[retrieve.index('// The STUDY or SERIES level'):]
check('getRetrieveRefusal?.asksAgain != false' in level[:level.index('{')], 'the STUDY level follows an IMAGE level refused in every form')
incomplete = retrieve[:retrieve.index('Self.postNotice(NSLocalizedString("Retrieve Incomplete"')].rsplit('if incomplete', 1)[-1]
check('getRefusal?.tellsIncompleteRetrieve != false' in incomplete, 'a second notice follows the one of the refusal')

# Several studies in one retrieve.
query = (ROOT / 'Horos/Sources/QueryController+Retrieve.swift').read_text()
check('getBatchRefusal?.record(negotiation, endOf: storageRoles, by: getStorageRoleNode)' in network,
      'the refusal of the last form is not recorded for the retrieve of several studies')
told = network[network.index('if quietly && !failure.refusedInEveryForm {'):]
told = told[:told.index('if failure.refusedInEveryForm { getRetrieveRefusal?.markTold() }')]
check('failure.refusedInEveryForm && getBatchRefusal?.hold(notice: response, of: getStorageRoleNode) == true' in told
      and 'if !held && !failure.toldByGet { Self.postNotice(NSLocalizedString("Query Failed (1)"' in told,
      'in a retrieve of several studies each study refused in every form gives its own notice')
# One memory for a retrieve: made where a queued retrieve begins, for all its
# turns, or by the retrieve itself when it has no turns.
queued = query[query.index('nonisolated func performQueuedRetrieve('):query.index('nonisolated func performRetrieve(_ array: [Any], to destination: DICOMNode?, turns:')]
check(query.count('GetBatchRefusal()') == 2 and 'let getRefusals = batch ? batchRefusals ?? GetBatchRefusal() : nil' in query,
      'the refusals of a retrieve of several studies are not of that retrieve alone')
check(queued.index('let getRefusals = GetBatchRefusal()') < queued.index('while true {')
      and 'self.performRetrieve(handed.items, to: destination, turns: turns, getRefusals: getRefusals)' in queued,
      'a queued retrieve makes a new memory of the refusals in each turn')
batch = query[query.index('let getRefusals = batch ? batchRefusals ?? GetBatchRefusal() : nil'):]
asked = batch.index('object.move(d as? [AnyHashable: Any]')
check(batch.index('if byGet, getRefusals?.asksRetrieve(ObjectIdentifier(object), from: getNode) == false {') < asked,
      'a study is asked before the batch is asked whether its node refused every form')
left = batch[batch.index('if byGet, getRefusals?.asksRetrieve(ObjectIdentifier(object), from: getNode) == false {'):batch.index('var status: String?')]
for line in ('object.lastRetrieveIncomplete = true', 'turns?.markEnded(object)', 'continue'):
    check(line in left, 'a study that is not asked does not end as one that brought nothing (%s)' % line)
check(batch.index('object.getBatchRefusal = getRefusals') < asked < batch.index('object.getBatchRefusal = nil'),
      'the retrieve of a study does not know the batch it is part of while it runs')
check("allowNonCMOVE && !DICOMwebSources.isDICOMwebServer(object.extraParameters())" in batch
      and "== Int32(DICOMRetrieveMode.cGet.rawValue)" in batch[:asked],
      'a study that is not retrieved by C-GET is left out with the ones a C-GET was refused')
notice = batch[batch.index('for refusal in getRefusals?.refusals ?? [] where told {'):]
check('refusal.retrieves, moveArray.count' in notice[:notice.index('var incomplete')]
      and notice.index('DCMTKQueryNode.postNotice(NSLocalizedString("Query Failed (1)"') < notice.index('var incomplete'),
      'the batch does not tell the refusal with how many did not come')
check('if let node = getRefusals?.node(refusing: ObjectIdentifier(object)), toldRefusals.contains(node) { continue }' in notice
      and 'if byGet { getRefusals?.leave(ObjectIdentifier(object), to: getNode) }' in batch[asked:batch.index('for refusal in getRefusals?.refusals')],
      'the studies told with the refusal are told again as incomplete')
# A turn that yields tells nothing, unless nothing is left for another turn.
check("let ended = !Thread.current.isCancelled || turns?.remaining.isEmpty == true" in batch
      and 'let told = ended && HorosDICOMGlobalAbortRequested() == 0' in batch and 'if !incomplete.isEmpty && told {' in batch,
      'a batch whose last turn was cancelled once every study had ended tells nothing of how it ended')
# The notice in the user's language: its title line, the sentence of the refusal and the heading of the settings.
check('\\(failure.localizedCategory)\\r\\(failure.localizedReason)\\r\\r\\(nodeConfigurationDescription)' in network
      and 'NSLocalizedString(GetStorageRoles.refusedInEveryFormReason,' in network
      and 'NSLocalizedString("DICOM Network Failure (query)"' in network,
      'the notice of a refusal in every form is not in the language of the user')
check('NSLocalizedString("Node configuration:"' in (ROOT / 'Horos/Sources/DicomNodeConfiguration.swift').read_text(),
      'the heading of the node settings in a notice is not in the language of the user')
# Met while the retrieve is given up, as a turn that yields is: held by the batch, not told nor lost.
yielded = network[network.index('Self.applicationNotices.notify(title: NSLocalizedString("Query Failed (1)"'):]
yielded = yielded[:yielded.index('NSLog("---- DCMTKQueryNode failed: %@", failure.reason)')]
check('} else if failure.refusedInEveryForm && !verifying,' in yielded
      and 'getBatchRefusal?.hold(notice: response, of: getStorageRoleNode) == true {' in yielded
      and 'getRetrieveRefusal?.markTold()' in yielded and 'postNotice' not in yielded,
      'a refusal of every form met while a turn yields is neither told nor held for the batch')
check('NSLog("---- DCMTKQueryNode failed: %@", failure.reason)' in network, 'the log does not keep the fixed text of the failure')
# The node writes its record again at each event, and is stopped below with
# SIGTERM: a write in place, which empties the file first, could be cut there.
fixture = (ROOT / 'tools/serve-cget-fixture.py').read_text()
check("joinpath('cget-negotiation.json').write_text" not in fixture and 'os.replace(temporary, target)' in fixture
      and "target = arguments.evidence / 'cget-negotiation.json'" in fixture,
      'the node does not replace its record in one step')
if failures:
    print('FAIL: ' + '; '.join(failures))
    sys.exit(1)

python = interpreter_or_skip('import pynetdicom', need='the synthetic nodes need', packages="'pydicom>=3,<4' numpy pynetdicom")
with tempfile.TemporaryDirectory(prefix='isix-cget-storage-roles-') as temporary:
    work = Path(temporary)
    (work / 'build').mkdir()
    executable = build(work / 'build', DRIVER, extra=[ADAPTERS / 'IsiXDCMTKQueryRetrieveSCU.mm'],
                       extra_mrc=[ADAPTERS / 'IsiXDCMTKGetUser.mm'])
    arrived = {'associated': 1, 'service': 1, 'storage': SERVED_CONTEXTS, 'sent': 1, 'good': 1, 'completed': INSTANCES,
               'failed': 0, 'status': 0, 'stored': INSTANCES, 'released': 1, 'files': INSTANCES, 'left': 0}
    refused = {'associated': 1, 'service': 1, 'storage': 0, 'sent': 0, 'stored': 0, 'released': 1, 'files': 0, 'left': 0}
    for name, options, forms in (('standard', (), (0,)), ('video', ('--video',), (0, 1)), ('refusing', ('--refuse-storage-roles', 'scp'), (0, 1, 2))):
        folder = work / name
        folder.mkdir()
        process, port, study = serve(python, folder / 'node', *options)
        try:
            answers = [ask(executable, port, study, form, folder) for form in forms]
        finally:
            process.terminate()
            process.wait(timeout=10)
        record = json.loads((folder / 'node/cget-negotiation.json').read_text())
        associations = record['associations']
        check(len(associations) == len(forms), '%s: the node saw %d associations for %d asked' % (name, len(associations), len(forms)))
        check(all(a.get('released') for a in associations), '%s: an association was not released' % name)
        proposed = [a['storageRolesProposed'] for a in associations]
        check(proposed == [[('scp', 'both', 'none')[form]] for form in forms], '%s: the node saw the forms %r' % (name, proposed))
        for association, form in zip(associations, forms):
            # One role selection item for each storage class proposed, or none at all.
            classes = len({context['abstractSyntax'] for context in association['contexts']}) - 1
            check(classes > 100, '%s: %d storage classes were proposed' % (name, classes))
            check(association['roleSelectionItems'] == (0 if form == 2 else classes),
                  '%s: form %d carried %d role selection items for %d storage classes'
                  % (name, form, association['roleSelectionItems'], classes))
        accepted = [a['storageContextsAccepted'] for a in associations]
        retrievals = record.get('retrievals', [])
        if name == 'video':
            # Its class has one accepted context, the one of the video syntaxes.
            whole = {**arrived, **{key: INSTANCES + 1 for key in ('completed', 'stored', 'files')}, 'storage': SERVED_CONTEXTS + 1}
            for form in forms:
                check({k: answers[form].get(k) for k in whole} == whole, 'video: form %d did not bring the study with its video: %r'
                      % (form, answers[form]))
                # The file meta information names the class and the syntax, and
                # the stream is the one the node holds.
                videos = [data for data in (path.read_bytes() for path in (folder / ('published-%d' % form)).iterdir())
                          if VIDEO_CLASS in data[:1024]]
                check(len(videos) == 1 and VIDEO_SYNTAX in videos[0][:1024] and bytes(range(256)) * 64 in videos[0],
                      'video: form %d did not keep the video in the syntax it is stored in' % form)
        elif name == 'standard':
            check({k: answers[0].get(k) for k in arrived} == arrived, 'standard: the first form did not bring the study: %r' % answers[0])
            check(accepted == [SERVED_CONTEXTS], 'standard: the node accepted %r storage contexts' % accepted)
            check(len(retrievals) == 1, 'standard: the node served %d C-GETs' % len(retrievals))
        else:
            check({k: answers[0].get(k) for k in refused} == refused,
                  'refusing: the first form was not refused and released without a C-GET: %r' % answers[0])
            for form in (1, 2):
                check({k: answers[form].get(k) for k in arrived} == arrived,
                      'refusing: form %d did not bring the study on contexts of the default roles: %r' % (form, answers[form]))
            check(accepted == [0, SERVED_CONTEXTS, SERVED_CONTEXTS], 'refusing: the node accepted %r storage contexts' % accepted)
            check(all(a['roleSelectionItemsAnswered'] == 0 for a in associations),
                  'refusing: the node answered role selection items')
            check(len(retrievals) == 2, 'refusing: the node served %d C-GETs, expected the two of the accepted forms' % len(retrievals))

for failure in failures:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: a standard node brings the study to the SCP role on one association; a node that refuses that role is '
      'released without a C-GET, and brings the study with both roles and without role selection; a video '
      'arrives in its own syntax')
