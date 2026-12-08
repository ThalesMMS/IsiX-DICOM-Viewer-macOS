#!/usr/bin/env python3
"""The two C-GET nodes of tools/serve-cget-fixture.py, as a requestor meets them.

A C-GET receives its images on storage presentation contexts of its own
association. The standard has the requestor propose them with a role
selection item naming itself the SCP (SCU 0, SCP 1). The fixture is such a
node by default. With --refuse-storage-roles scp it is a node that refuses a storage
context proposed that way, accepts one proposed with both roles or with no
role selection, answers with no role selection item, and sends the
sub-operations all the same.

A pynetdicom requestor asks each node for the synthetic study in the three
forms, and what the node recorded of each association is read back:

- the standard node accepts the first form and sends every instance; asked
  with no role selection it has no context it may send on, which is why that
  form cannot be the first;
- the refusing node refuses every storage context of the first form and
  accepts the association all the same, and sends every instance in the two
  other forms, with no role selection item in its answer;
- a node told to refuse two forms sends in the third alone, and one told to
  refuse the three accepts the association and no storage context in any.

This is the behaviour of the fixture that the checks of the application's
C-GET rely on: the application's own association is not exercised here (see
test-cget-storage-roles-retrieve.py, which needs the build's DCMTK). Needs a
Python with pynetdicom; without one it exits 2.
"""
import json
import socket
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from python_with import require  # noqa: E402

require('import pynetdicom', packages="'pydicom>=3,<4' numpy pynetdicom")

from pydicom.dataset import Dataset  # noqa: E402
from pydicom.uid import (CTImageStorage, MRImageStorage, UltrasoundImageStorage,  # noqa: E402
                         UltrasoundMultiFrameImageStorage)
from pynetdicom import AE, build_role, evt  # noqa: E402
from pynetdicom.sop_class import StudyRootQueryRetrieveInformationModelGet  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
STORAGE = [CTImageStorage, MRImageStorage, UltrasoundImageStorage, UltrasoundMultiFrameImageStorage]
INSTANCES = 6
failures = []


def check(condition, what):
    if not condition:
        failures.append(what)


def free_port():
    with socket.socket() as probe:
        probe.bind(('127.0.0.1', 0))
        return probe.getsockname()[1]


def serve(folder, *options):
    """Starts the fixture; gives the process, its port and the study it serves."""
    port = free_port()
    process = subprocess.Popen([sys.executable, str(ROOT / 'tools/serve-cget-fixture.py'), str(folder), '--port', str(port),
                                *options], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    study = None
    for line in process.stdout:
        if line.startswith('study '):
            study = line.split()[1]
        if 'listening on' in line:
            return process, port, study
    process.wait(timeout=10)
    raise SystemExit('FAIL: the fixture did not start (exit %s)' % process.returncode)


def retrieve(port, study, form):
    """One association in `form` and, when a storage context was accepted, the C-GET of the study."""
    ae = AE(ae_title='ROLETEST')
    ae.acse_timeout = ae.dimse_timeout = ae.network_timeout = 20
    ae.add_requested_context(StudyRootQueryRetrieveInformationModelGet)
    roles = []
    for uid in STORAGE:
        ae.add_requested_context(uid)
        if form == 'scp':
            roles.append(build_role(uid, scp_role=True))
        elif form == 'both':
            roles.append(build_role(uid, scu_role=True, scp_role=True))
    stored = []

    def on_store(event):
        stored.append(str(event.request.AffectedSOPInstanceUID))
        return 0x0000

    association = ae.associate('127.0.0.1', port, ae_title='CGETFIX', ext_neg=roles,
                               evt_handlers=[(evt.EVT_C_STORE, on_store)])
    if not association.is_established:
        return {'established': False}
    accepted = [context for context in association.accepted_contexts if context.abstract_syntax in STORAGE]
    result = {'established': True, 'storage': len(accepted), 'rolesAnswered': len(association.acceptor.role_selection),
              'status': None}
    if accepted:
        # A C-STORE request is taken on any accepted context, whatever role
        # the answer gave for it, as the application's network library does.
        for context in accepted:
            context._as_scp = True
        query = Dataset()
        query.QueryRetrieveLevel = 'STUDY'
        query.StudyInstanceUID = study
        for status, _ in association.send_c_get(query, StudyRootQueryRetrieveInformationModelGet):
            if status and status.Status != 0xFF00:
                result['status'] = int(status.Status)
                result['completed'] = int(getattr(status, 'NumberOfCompletedSuboperations', 0) or 0)
    association.release()
    result['stored'] = len(set(stored))
    return result


with tempfile.TemporaryDirectory(prefix='isix-cget-role-fixture-') as temporary:
    for name, options in (('standard', ()), ('refusing', ('--refuse-storage-roles', 'scp')),
                          ('refusing two', ('--refuse-storage-roles', 'scp', 'both')),
                          ('refusing all', ('--refuse-storage-roles', 'scp', 'both', 'none'))):
        folder = Path(temporary) / name
        process, port, study = serve(folder, *options)
        try:
            results = {form: retrieve(port, study, form) for form in ('scp', 'both', 'none')}
        finally:
            process.terminate()
            process.wait(timeout=10)
        record = json.loads((folder / 'cget-negotiation.json').read_text())
        associations = record['associations']
        check(len(associations) == 3, '%s: %d associations recorded, expected 3' % (name, len(associations)))
        check([a['storageRolesProposed'] for a in associations] == [['scp'], ['both'], ['none']],
              '%s: the forms were recorded as %r' % (name, [a['storageRolesProposed'] for a in associations]))
        check([a['roleSelectionItems'] for a in associations] == [len(STORAGE), len(STORAGE), 0],
              '%s: role selection items received: %r' % (name, [a['roleSelectionItems'] for a in associations]))
        check(all(a.get('released') for a in associations), '%s: an association was not released' % name)
        check(all(r['established'] for r in results.values()), '%s: an association was not accepted: %r' % (name, results))
        if failures:
            break
        accepted = [a['storageContextsAccepted'] for a in associations]
        if name == 'standard':
            first = results['scp']
            check(first['storage'] == len(STORAGE) and first['rolesAnswered'] == len(STORAGE),
                  'standard: the SCP role was not accepted for every storage class: %r' % first)
            check(first['stored'] == INSTANCES and first['status'] == 0x0000 and first['completed'] == INSTANCES,
                  'standard: the first form did not bring the %d instances: %r' % (INSTANCES, first))
            check(accepted[0] == len(STORAGE), 'standard: the node recorded %r accepted storage contexts' % accepted)
            # Without role selection the standard node is the SCP of each
            # class: it may not send on those contexts, and sends nothing.
            last = results['none']
            check(last['stored'] == 0 and last['status'] != 0x0000,
                  'standard: the node sent on contexts without role selection: %r' % last)
        elif name != 'refusing':
            # Each form can be refused: what is left to a requestor is the
            # third form alone, or nothing.
            brought = [form for form in ('scp', 'both', 'none') if results[form]['stored'] == INSTANCES]
            check(brought == (['none'] if name == 'refusing two' else []), '%s: the study came in %r' % (name, brought))
            check(accepted == ([0, 0, len(STORAGE)] if name == 'refusing two' else [0, 0, 0]),
                  '%s: the node recorded %r accepted storage contexts' % (name, accepted))
        else:
            first = results['scp']
            check(first['storage'] == 0 and first['stored'] == 0,
                  'refusing: a storage context proposed in the SCP role was accepted: %r' % first)
            check(accepted == [0, len(STORAGE), len(STORAGE)], 'refusing: the node recorded %r accepted storage contexts' % accepted)
            for form in ('both', 'none'):
                answer = results[form]
                check(answer['storage'] == len(STORAGE), 'refusing: %s was not accepted for every storage class: %r' % (form, answer))
                check(answer['rolesAnswered'] == 0, 'refusing: the answer to %s carries role selection items: %r' % (form, answer))
                check(answer['stored'] == INSTANCES and answer['status'] == 0x0000 and answer['completed'] == INSTANCES,
                      'refusing: %s did not bring the %d instances: %r' % (form, INSTANCES, answer))
            check(all(a['roleSelectionItemsAnswered'] == 0 for a in associations),
                  'refusing: the node recorded role selection items in its answers')

for failure in failures:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: the standard node sends the study to the SCP role and nothing without role selection; the refusing node '
      'refuses the SCP role, and sends the study with both roles and without role selection, answering no role item')
