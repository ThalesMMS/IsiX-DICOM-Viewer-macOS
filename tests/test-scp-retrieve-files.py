#!/usr/bin/env python3
"""Exercise the application's C-MOVE/C-GET providers with an independent loopback peer.

A second C-MOVE sends what no fixed list of storage classes covers: a label map
segmentation, an object of a private class and an MPEG-4 video. All three reach
the destination on the contexts the database chose for the files, the video as
it is stored; on the list alone, each is a failed sub-operation.

A third goes to a Storage SCP that speaks TLS alone, and asks for a client
certificate: it gets the instance when its certificate is trusted. When it is
not, or this end's key does not load, nothing is sent: no connection is made
without TLS, the log names the destination and the reason, the peer that asked
reads one, and the files of the key and certificates are gone in every case.
"""
import ast
import os
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

import dcmtk_scp_adapter

try:
    from pydicom import Dataset, FileMetaDataset, dcmwrite
    from pydicom.encaps import encapsulate
    from pydicom.uid import SecondaryCaptureImageStorage, ExplicitVRLittleEndian
    from pynetdicom import AE, build_role, evt, register_uid
    from pynetdicom.service_class import StorageServiceClass
    from pynetdicom.sop_class import StudyRootQueryRetrieveInformationModelGet as GET
    from pynetdicom.sop_class import StudyRootQueryRetrieveInformationModelMove as MOVE, Verification
except ModuleNotFoundError:
    print('skipped: needs pydicom and pynetdicom')
    raise SystemExit(2)

LABEL_MAP, PRIVATE, VIDEO = '1.2.840.10008.5.1.4.1.1.66.7', '1.2.826.0.1.3680043.8.498.77', '1.2.840.10008.5.1.4.1.1.77.1.1.1'
MPEG4 = '1.2.840.10008.1.2.4.102'
register_uid(PRIVATE, 'SyntheticPrivateStorage', StorageServiceClass)

# Reuse the listener, database and synthetic host exercised by the adapter test.
source = Path(__file__).with_name('test-dcmtk-scp-adapter.py').read_text()
base = next(ast.literal_eval(node.value) for node in ast.parse(source).body
            if isinstance(node, ast.Assign) and node.targets[0].id == 'DRIVER')
driver = base[:base.index('static bool answers(')]
driver = driver.replace('@implementation Database { int _responses; }', '''
static int destinationPort, instances, listedClasses;
// The TLS settings of a node, as the adapter reads them of an
// IsiXDCMTKAssociationParameters.
@interface SecureSettings : NSObject
@property (copy) NSString *seedFile, *dhParameterFile, *privateKeyFile, *certificateFile, *privateKeyPassword;
@property (copy) NSArray<NSString *> *trustedCertificateFiles, *cipherSuites;
@property int certificateVerification;
@end
@implementation SecureSettings
@end
@interface PlannedContext : NSObject
@property uint8_t identifier;
@property (copy) NSString *abstractSyntax;
@property (copy) NSArray<NSString *> *transferSyntaxes;
@end
@implementation PlannedContext
@end
@implementation Database { int _responses; int _next; }
''').replace('return IsiXDCMTKSCPRequestStartNoMatch;', '''
    _next = 0;
    return IsiXDCMTKSCPRequestStartMatches;
''').replace('retrieveCount { return 0; }', 'retrieveCount { return instances; }').replace(
    'nextRetrievePath { return nil; }', '''
nextRetrievePath { return [receiving stringByAppendingPathComponent:[NSString stringWithFormat:@"%d.dcm", ++_next]]; }
- (NSString *)retrieveUIDForPath:(NSString *)path { return [NSString stringWithFormat:@"1.2.3.4.%d", _next]; }
// The contexts the application chooses for the files of the second C-MOVE
// (MoveSubOperationPlan), when the test asks for them.
- (NSArray *)moveContextsWithTransferSyntaxes:(NSArray<NSString *> *)transferSyntaxes sopClasses:(NSArray<NSString *> *)sopClasses {
    const char *planned = getenv("PLANNED_CONTEXTS");
    if (!planned) return nil;
    listedClasses = (int)sopClasses.count;
    NSMutableArray *contexts = [NSMutableArray array];
    for (NSString *entry in [@(planned) componentsSeparatedByString:@","]) {
        NSArray<NSString *> *parts = [entry componentsSeparatedByString:@"="];
        PlannedContext *context = [PlannedContext new];
        context.identifier = (uint8_t)(2 * contexts.count + 1);
        context.abstractSyntax = parts[0];
        context.transferSyntaxes = parts.count > 1 ? @[parts[1]] : transferSyntaxes;
        [contexts addObject:context];
    }
    return contexts;
}
- (void)retrieveCompleted:(NSUInteger)completed failed:(NSUInteger)failed status:(uint16_t)status {
    if (status != 0xff00) {
        printf("result %lu %lu %04x\\n", (unsigned long)completed, (unsigned long)failed, status);
        fflush(stdout);
    }
}
''').replace('peerAddress:(NSString *)peerAddress { return nil; }', '''
peerAddress:(NSString *)peerAddress {
    if (const char *folder = getenv("DESTINATION_TLS")) {
        // The files the application exports for this connection, removed after it.
        NSString *files = @(folder);
        SecureSettings *settings = [SecureSettings new];
        settings.trustedCertificateFiles = @[[files stringByAppendingPathComponent:@"trusted.pem"]];
        settings.cipherSuites = @[];
        settings.certificateVerification = 0;
        settings.privateKeyFile = [files stringByAppendingPathComponent:@"client.key"];
        settings.certificateFile = [files stringByAppendingPathComponent:@"client.pem"];
        settings.privateKeyPassword = @"";
        return [[IsiXDCMTKMoveDestination alloc] initWithHost:@"127.0.0.1" port:destinationPort
            transferSyntaxes:@[@"1.2.840.10008.1.2.1", @"1.2.840.10008.1.2"]
            secureTransport:(IsiXDCMTKAssociationParameters *)(id)settings
            removeFiles:^{ [NSFileManager.defaultManager removeItemAtPath:files error:NULL]; }];
    }
    return [[IsiXDCMTKMoveDestination alloc] initWithHost:@"127.0.0.1" port:destinationPort
        transferSyntaxes:@[@"1.2.840.10008.1.2.1", @"1.2.840.10008.1.2"]];
}
''').replace('{ return proposed; }', '{ return failed ? 0xb000 : proposed; }')
driver = driver.replace('settings.port = port;', 'settings.port = port; settings.secureConnection = secure;')
driver = 'static bool secure = false;\n' + driver
driver += r'''
#import "IsiXDCMTKSCPDatabase.hpp"
#include <dcmtk/dcmqrdb/dcmqrdbs.h>
#include <sys/resource.h>
int main(int argc, char **argv) {
    @autoreleasepool {
        receiving = @(argv[1]);
        published = [receiving stringByAppendingPathComponent:@"published"];
        destinationPort = atoi(argv[3]);
        instances = 65538;
        {
            IsiXDCMTKSCPDatabaseHandle handle([Database new]);
            DcmQueryRetrieveDatabaseStatus status;
            DcmDataset request;
            handle.startMoveRequest(UID_GETStudyRootQueryRetrieveInformationModel, &request, &status);
            DIC_UI sopClass = {}, sopInstance = {};
            char path[MAXPATHLEN + 1] = {};
            unsigned short remaining = 0;
            if (handle.nextMoveResponse(sopClass, sizeof(sopClass), sopInstance, sizeof(sopInstance), path,
                    sizeof(path), &remaining, &status).bad() || remaining != 65535) return 2;
            handle.cancelMoveRequest(&status);
            if (status.status() != 0xfe00) return 3;
        }
        instances = atoi(argv[4]);
        Host *host = [Host new];
        secure = argc == 7;
        IsiXDCMTKListener *listener = makeListener(atoi(argv[2]), host, argc > 5 ? 2 : 10);
        NSError *error = nil;
        if (![listener openNetwork:&error]) return 4;
        if (secure && (![listener createTLSLayer:&error] ||
            ![listener setPrivateKeyFile:@(argv[5]) certificateFile:@(argv[6]) password:@"" error:&error] ||
            ![listener setCipherSuites:@[] verification:2 error:&error] ||
            ![listener attachTLSLayer:&error])) { NSLog(@"%@", error); return 5; }
        if (![listener configure:&error]) return 6;
        puts("ready"); fflush(stdout);
        static std::atomic<bool> done{false};
        [NSThread detachNewThreadWithBlock:^{ getchar(); done = true; }];
        [listener serveUntil:^BOOL { return done.load(); }];
        [listener close];
        struct rusage usage = {};
        getrusage(RUSAGE_SELF, &usage);
        if (getenv("PLANNED_CONTEXTS") && listedClasses < 100) return 7;
        printf("peak RSS %ld bytes\n", usage.ru_maxrss);
    }
    return 0;
}
'''


def check_deadline(folder, executable, secure):
    with socket.socket() as probe:
        probe.bind(('127.0.0.1', 0))
        port = probe.getsockname()[1]
    options, tls = ['plain'], None
    if secure:
        key, cert = folder / 'key.pem', folder / 'cert.pem'
        subprocess.run([dcmtk_scp_adapter.openssl(), 'req', '-x509', '-newkey', 'rsa:2048', '-nodes',
                        '-days', '1', '-subj', '/CN=localhost', '-addext', 'subjectAltName=DNS:localhost',
                        '-keyout', str(key), '-out', str(cert)],
                       capture_output=True, check=True)
        options = [str(key), str(cert)]
        context = ssl.create_default_context(cafile=str(cert))
        tls = (context, 'localhost')
    process = subprocess.Popen([str(executable), str(folder), str(port), '0', '0', *options],
                               stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    try:
        assert process.stdout.readline().strip() == 'ready'
        slow = socket.create_connection(('127.0.0.1', port), timeout=5)
        if secure:
            slow = context.wrap_socket(slow, server_hostname='localhost')
        with slow:
            start = time.monotonic()
            slow.sendall(b'\x01\x00\x00\x00\x00\x90\x00')
            time.sleep(0.1)
            peer = AE()
            peer.add_requested_context(Verification)
            peer.acse_timeout = 3
            assoc = peer.associate('127.0.0.1', port, ae_title='ADAPTERSCP', tls_args=tls)
            assert assoc.is_established and assoc.send_c_echo().Status == 0
            assoc.release()
            assert time.monotonic() - start < 1.8
            while time.monotonic() - start < 3.5:
                try:
                    slow.sendall(b'\x00')
                except OSError:
                    break
                time.sleep(0.12)
            else:
                raise AssertionError('association stayed open past the total deadline')
            print('PASS concurrent C-ECHO and deadline', 'TLS' if secure else 'plain', f'{time.monotonic() - start:.2f}s')
    finally:
        process.communicate('\n', timeout=5)
    assert process.returncode == 0


def exercise(folder):
    # A failure to construct the presentation contexts precedes the
    # association that would otherwise take ownership of the parameters.
    move = (dcmtk_scp_adapter.ADAPTERS / 'IsiXDCMTKMoveContext.mm').read_text(encoding='latin1')
    setup = move.split('cond = addAllStoragePresentationContexts(params);', 1)[1].split('return cond;', 1)[0]
    assert 'if (cond.bad())' in setup and 'ASC_destroyAssociationParameters(&params);' in setup
    # The accepted context of the file's own syntax is the one to send it on.
    stubs = dcmtk_scp_adapter.STUBS.replace('{ return 0; }', '{ return [accepted isEqual:original] ? 0 : 1; }')
    assert stubs != dcmtk_scp_adapter.STUBS
    executable = dcmtk_scp_adapter.build(folder, driver, stubs=stubs)
    if '--deadlines' in sys.argv:
        for secure in [False, True]:
            check_deadline(folder, executable, secure)
        return
    (folder / 'published').mkdir()
    measure = '--measure' in sys.argv
    count = 48 if measure else 4
    dim = 1024 if measure else 32
    for i in range(1, count + 1):
        if not measure and i == 2:
            continue
        file = folder / f'{i}.dcm'
        ds = Dataset()
        ds.file_meta = FileMetaDataset()
        ds.file_meta.TransferSyntaxUID = ExplicitVRLittleEndian
        ds.SOPClassUID = SecondaryCaptureImageStorage
        ds.SOPInstanceUID = f'1.2.3.4.{i}'
        ds.StudyInstanceUID = '1.2.3'
        ds.SeriesInstanceUID = '1.2.3.4'
        ds.Rows = ds.Columns = dim
        ds.BitsAllocated = ds.BitsStored = 16
        ds.HighBit, ds.PixelRepresentation = 15, 0
        ds.PhotometricInterpretation, ds.SamplesPerPixel = 'MONOCHROME2', 1
        ds.PixelData = bytes(dim * dim * 2)
        dcmwrite(file, ds, enforce_file_format=True)
        if not measure and i == 3:
            file.write_bytes(file.read_bytes()[:-300])

    received = []

    def store(event):
        received.append(event.request.AffectedSOPInstanceUID)
        return 0

    handlers = [(evt.EVT_C_STORE, store)]
    receiver = AE(ae_title='DEST')
    receiver.add_supported_context(SecondaryCaptureImageStorage)
    server = receiver.start_server(('127.0.0.1', 0), block=False, evt_handlers=handlers)
    with socket.socket() as probe:
        probe.bind(('127.0.0.1', 0))
        port = probe.getsockname()[1]
    process = subprocess.Popen([str(executable), str(folder), str(port), str(server.server_address[1]), str(count)],
                               stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    try:
        assert process.stdout.readline().strip() == 'ready'
        client = AE()
        client.add_requested_context(GET)
        client.add_requested_context(MOVE)
        client.add_requested_context(SecondaryCaptureImageStorage)
        role = build_role(SecondaryCaptureImageStorage, scu_role=False, scp_role=True)
        query = Dataset()
        query.QueryRetrieveLevel = 'STUDY'
        query.StudyInstanceUID = ds.StudyInstanceUID
        if '--store' in sys.argv:
            ds.Rows, ds.Columns = 4096, 8192
            ds.PixelData = bytes(64 * 1024 * 1024)
            assoc = client.associate('127.0.0.1', port, ae_title='ADAPTERSCP')
            assert assoc.is_established
            for _ in range(2):
                start = time.monotonic()
                assert assoc.send_c_store(ds).Status == 0
                print(f'PASS C-STORE 64 MiB {time.monotonic() - start:.3f}s')
            assoc.release()
            assert len(list((folder / 'published').iterdir())) == 2
            return
        for service in [GET, MOVE] * (2 if measure else 1):
            received.clear()
            assoc = client.associate('127.0.0.1', port, ae_title='ADAPTERSCP', ext_neg=[role], evt_handlers=handlers)
            assert assoc.is_established
            start = time.monotonic()
            answers = list(assoc.send_c_get(query, service) if service == GET else assoc.send_c_move(query, 'DEST', service))
            elapsed = time.monotonic() - start
            assoc.release()
            status, details = answers[-1]
            assert status.Status == (0 if measure else 0xb000), (answers[-1], received)
            assert status.NumberOfFailedSuboperations == (0 if measure else 2)
            assert status.NumberOfCompletedSuboperations == len(received)
            assert received == [f'1.2.3.4.{i}' for i in range(1, count + 1) if measure or i not in (2, 3)], received
            if not measure:
                assert list(details.FailedSOPInstanceUIDList) == ['1.2.3.4.2', '1.2.3.4.3'], details
            log = process.stdout.readline().strip()
            assert log == f'result {len(received)} {status.NumberOfFailedSuboperations} {status.Status:04x}', log
            print('PASS', service.name, log, f'{elapsed:.3f}s')
    finally:
        print(process.communicate('\n', timeout=10)[0].strip())
        server.shutdown()
    assert process.returncode == 0


def exercise_classes(folder, executable):
    folder.mkdir()
    (folder / 'published').mkdir()
    fragment = bytes(range(256)) * 4
    sent = [(SecondaryCaptureImageStorage, ExplicitVRLittleEndian), (LABEL_MAP, ExplicitVRLittleEndian),
            (PRIVATE, ExplicitVRLittleEndian), (VIDEO, MPEG4)]
    for i, (sop_class, syntax) in enumerate(sent, 1):
        ds = Dataset()
        ds.file_meta = FileMetaDataset()
        ds.file_meta.TransferSyntaxUID = syntax
        ds.SOPClassUID, ds.SOPInstanceUID = sop_class, f'1.2.3.4.{i}'
        ds.StudyInstanceUID, ds.SeriesInstanceUID = '1.2.3', '1.2.3.4'
        ds.Rows = ds.Columns = 32
        ds.BitsAllocated = ds.BitsStored = 8
        ds.HighBit, ds.PixelRepresentation, ds.SamplesPerPixel = 7, 0, 1
        ds.PhotometricInterpretation = 'MONOCHROME2'
        ds.PixelData = encapsulate([fragment]) if syntax == MPEG4 else bytes(32 * 32)
        ds['PixelData'].VR = 'OB'
        if syntax == MPEG4:
            ds['PixelData'].is_undefined_length = True
        dcmwrite(folder / f'{i}.dcm', ds, enforce_file_format=True)

    received = {}

    def store(event):
        received[event.request.AffectedSOPInstanceUID] = (event.request.AffectedSOPClassUID, event.context.transfer_syntax,
                                                          fragment in event.request.DataSet.getvalue())
        return 0

    receiver = AE(ae_title='DEST')
    for sop_class, syntax in sent:
        receiver.add_supported_context(sop_class, syntax)
    server = receiver.start_server(('127.0.0.1', 0), block=False, evt_handlers=[(evt.EVT_C_STORE, store)])
    planned = ','.join([SecondaryCaptureImageStorage, LABEL_MAP, PRIVATE, VIDEO, VIDEO + '=' + MPEG4])
    try:
        for plan, completed in ((None, 1), (planned, 4)):
            received.clear()
            with socket.socket() as probe:
                probe.bind(('127.0.0.1', 0))
                port = probe.getsockname()[1]
            environment = {key: value for key, value in os.environ.items() if key != 'PLANNED_CONTEXTS'}
            if plan:
                environment['PLANNED_CONTEXTS'] = plan
            process = subprocess.Popen([str(executable), str(folder), str(port), str(server.server_address[1]), str(len(sent))],
                                       stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env=environment)
            try:
                assert process.stdout.readline().strip() == 'ready'
                client = AE()
                client.add_requested_context(MOVE)
                query = Dataset()
                query.QueryRetrieveLevel, query.StudyInstanceUID = 'STUDY', '1.2.3'
                assoc = client.associate('127.0.0.1', port, ae_title='ADAPTERSCP')
                assert assoc.is_established
                status = list(assoc.send_c_move(query, 'DEST', MOVE))[-1][0]
                assoc.release()
            finally:
                process.communicate('\n', timeout=10)
            assert process.returncode == 0, process.returncode
            assert status.Status == (0 if plan else 0xb000), (plan, status, received)
            assert (status.NumberOfCompletedSuboperations, status.NumberOfFailedSuboperations) == (completed, 4 - completed), (plan, status)
            assert received == {f'1.2.3.4.{i}': (sop_class, syntax, syntax == MPEG4)
                                for i, (sop_class, syntax) in enumerate(sent[:completed], 1)}, (plan, received)
            print('PASS C-MOVE of a label map, a private class and a video:', completed, 'of 4', 'as planned' if plan else 'on the list alone')
    finally:
        server.shutdown()


class Relay:
    """Passes connections on to `port` and keeps the first byte each one sends: 0x16 opens TLS, 0x01 a DICOM association."""

    def __init__(self, port):
        self.first, self.target = [], port
        self.listening = socket.create_server(('127.0.0.1', 0))
        self.port = self.listening.getsockname()[1]
        threading.Thread(target=self.accept, daemon=True).start()

    def accept(self):
        while True:
            try:
                near, _ = self.listening.accept()
            except OSError:
                return
            threading.Thread(target=self.serve, args=(near,), daemon=True).start()

    def serve(self, near):
        with near, socket.create_connection(('127.0.0.1', self.target)) as far:
            data = near.recv(65536)
            self.first.append(data[:1])
            far.sendall(data)
            back = threading.Thread(target=self.copy, args=(far, near), daemon=True)
            back.start()
            self.copy(near, far)
            back.join(10)

    @staticmethod
    def copy(source, target):
        try:
            while data := source.recv(65536):
                target.sendall(data)
            target.shutdown(socket.SHUT_WR)
        except OSError:
            pass


def exercise_tls(folder, executable, files):
    """`files` holds 1.dcm, an instance of 1.2.3."""
    folder.mkdir()
    for name in ('server', 'client', 'other'):
        subprocess.run([dcmtk_scp_adapter.openssl(), 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1',
                        '-subj', '/CN=synthetic ' + name, '-keyout', str(folder / (name + '.key')), '-out', str(folder / (name + '.pem'))],
                       capture_output=True, check=True)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(folder / 'server.pem', folder / 'server.key')
    context.load_verify_locations(folder / 'client.pem')
    context.verify_mode = ssl.CERT_REQUIRED
    received = []

    def store(event):
        received.append(event.request.AffectedSOPInstanceUID)
        return 0

    receiver = AE(ae_title='DEST')
    receiver.add_supported_context(SecondaryCaptureImageStorage)
    server = receiver.start_server(('127.0.0.1', 0), block=False, ssl_context=context, evt_handlers=[(evt.EVT_C_STORE, store)])
    try:
        # What the destination shows, the certificate it is checked against, the
        # key of this end, and what the log and the peer that asked are told.
        for case, trusted, key, comment in (('trusted', 'server', 'client', None),
                                            ('refused', 'other', 'client', 'TLS connection to the move destination failed'),
                                            ('rejected', 'server', 'client', 'The move destination rejected the association'),
                                            ('no key', 'server', None, 'TLS to the move destination could not be set up')):
            received.clear()
            # TLS is good in this case: the destination does not know the title of this end.
            receiver.require_calling_aet = ['OTHER'] if case == 'rejected' else []
            exported = folder / 'exported'
            exported.mkdir()
            shutil.copy(folder / (trusted + '.pem'), exported / 'trusted.pem')
            shutil.copy(folder / 'client.pem', exported / 'client.pem')
            if key:
                shutil.copy(folder / (key + '.key'), exported / 'client.key')
            relay = Relay(server.server_address[1])
            with socket.socket() as probe:
                probe.bind(('127.0.0.1', 0))
                port = probe.getsockname()[1]
            process = subprocess.Popen([str(executable), str(files), str(port), str(relay.port), '1'], stdin=subprocess.PIPE,
                                       stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                                       env={**os.environ, 'DESTINATION_TLS': str(exported)})
            try:
                assert process.stdout.readline().strip() == 'ready'
                client = AE()
                client.add_requested_context(MOVE)
                query = Dataset()
                query.QueryRetrieveLevel, query.StudyInstanceUID = 'STUDY', '1.2.3'
                assoc = client.associate('127.0.0.1', port, ae_title='ADAPTERSCP')
                assert assoc.is_established
                status = list(assoc.send_c_move(query, 'DEST', MOVE))[-1][0]
                assoc.release()
            finally:
                _, log = process.communicate('\n', timeout=20)
                relay.listening.close()
            assert process.returncode == 0, (case, process.returncode, log)
            assert not exported.exists(), (case, 'the key and the certificates stay on the disk')
            assert relay.first == ([] if case == 'no key' else [b'\x16']), (case, 'connections made', relay.first)
            if comment is None:
                assert status.Status == 0 and received == ['1.2.3.4.1'], (case, status, received, log)
            else:
                assert status.Status == 0xa702 and not received, (case, status, received)
                assert status.NumberOfFailedSuboperations == 1 and status.get('ErrorComment') == comment, (case, status)
                told = 'destination DEST (127.0.0.1:%d) not reached over TLS: ' % relay.port
                assert told in log and log.split(told, 1)[1].split('\n', 1)[0].strip(), (case, log)
            print('PASS C-MOVE to a destination with TLS:', case)
    finally:
        server.shutdown()


with tempfile.TemporaryDirectory(prefix='scp-files-') as tmp:
    exercise(Path(tmp))
    if len(sys.argv) == 1:
        exercise_classes(Path(tmp) / 'classes', Path(tmp) / 'check')
        exercise_tls(Path(tmp) / 'tls', Path(tmp) / 'check', Path(tmp) / 'classes')
