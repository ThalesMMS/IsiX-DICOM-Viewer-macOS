#!/usr/bin/env python3
"""When a C-MOVE gives up on a peer, measured on the loopback with the application's own requestor and listener.

The driver asks for the study with a DICOM timeout of 2 s and receives it with
the listener in the same process; what the listener reports of each C-STORE,
under way or ended, is the activity the C-MOVE waits by, as the retrieve
inventory counts it in the application. A synthetic node (pynetdicom) serves it:

- silent: one response, then nothing: ended by the DICOM timeout;
- pending: a response for each instance;
- arrivals: the final response alone, instances arriving;
- single: the final response alone, and one instance that takes more than the
  timeout to arrive, its bytes held back between the node and the listener;
- slow start: nothing for longer than the timeout, then the study;
- mute: nothing at all: ended by the longer limit of the start;
- elsewhere: sent to another node, with a gap longer than the timeout;
- cancel: cancelled while nothing has been seen of the peer.
"""
from pathlib import Path
import socket
import subprocess
import tempfile
import threading
import time

import dcmtk_scp_adapter
from dcmtk_scp_adapter import ADAPTERS as adapter

try:
    from pydicom import Dataset, FileMetaDataset
    from pydicom.uid import SecondaryCaptureImageStorage, ExplicitVRLittleEndian
    from pynetdicom import AE, evt
    from pynetdicom.sop_class import StudyRootQueryRetrieveInformationModelMove as MOVE
except ModuleNotFoundError:
    print('skipped: needs pydicom and pynetdicom')
    raise SystemExit(2)

DRIVER = r'''
#import <Foundation/Foundation.h>
#import "IsiXDCMTKDataset.h"
#import "IsiXDCMTKQueryRetrieveSCP.h"
#import "IsiXDCMTKQueryRetrieveSCU.h"
#include "IsiXDCMTKRetrieveLoops.hpp"
#include <atomic>
#include <cstdio>
#include <cstdlib>

// The C-GET loop is the application's own and is not exercised here.
OFCondition HorosDIMSEGetUser(T_ASC_Association*, T_ASC_PresentationContextID, T_DIMSE_C_GetRQ*, DcmDataset*,
    DIMSE_GetUserCallback, void*, T_DIMSE_BlockingMode, int, T_ASC_Network*, DIMSE_SubOpProviderCallback, void*,
    T_DIMSE_C_GetRSP*, DcmDataset**, DcmDataset**, IsiXDCMTKIncomingCallback, void*, id<IsiXDCMTKSCPDatabase>) { return EC_IllegalCall; }

static std::atomic<int> parts{0}, stored{0};
static NSString *receiving;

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
- (NSString *)publishReceivedFileAtPath:(NSString *)path { return nil; }
- (BOOL)namesSenderInReceivedFiles { return YES; }
- (BOOL)namesCalledTitleInReceivedFiles { return NO; }
- (void)didStoreInstanceWithAttributes:(NSDictionary<NSNumber *, NSData *> *)attributes {}
- (void)didReceivePartOfInstance:(NSString *)sopInstanceUID { if (sopInstanceUID.length) parts++; }
- (void)didEndStoreOfInstance:(NSString *)sopInstanceUID study:(NSString *)studyInstanceUID
                       series:(NSString *)seriesInstanceUID status:(uint16_t)status { stored++; }
- (void)associationEndedIncomplete {}
- (void)close {}
@end

@interface Host : NSObject <IsiXDCMTKListenerHost>
@end
@implementation Host
- (id<IsiXDCMTKSCPDatabase>)databaseForCallingAETitle:(NSString *)callingAETitle { return [Database new]; }
- (IsiXDCMTKMoveDestination *)moveDestinationForAETitle:(NSString *)aeTitle peerAddress:(NSString *)peerAddress { return nil; }
- (BOOL)answersCommand:(IsiXDCMTKListenerCommand)command fromAddress:(NSString *)peerAddress { return YES; }
- (NSUInteger)maximumConcurrentAssociations { return 4; }
- (BOOL)isListenerAETitle:(NSData *)calledAETitle { return YES; }
- (uint16_t)finalStatusOfGet:(uint16_t)proposed completed:(NSUInteger)completed failed:(NSUInteger)failed
                    warnings:(NSUInteger)warnings { return proposed; }
- (void)associationEndedWithError:(NSError *)error message:(NSString *)message {}
- (void)startAssociationThread:(NSThread *)thread peer:(NSString *)peer { [thread start]; }
- (void)association:(NSString *)peer willServe:(IsiXDCMTKListenerCommand)command secure:(BOOL)secure {}
- (void)associationDidEnd {}
@end

// Node's port, listener's port, receiving folder, limit while nothing is seen,
// whether arrivals are seen here, seconds until the request is cancelled (0: never)
static int retrieve(char **argv)
{
    IsiXDCMTKAssociationParameters *parameters = [IsiXDCMTKAssociationParameters new];
    parameters.callingAETitle = @"ADAPTERTEST";
    parameters.calledAETitle = @"LOOPBACK";
    parameters.peerHost = @"127.0.0.1";
    parameters.peerPort = atoi(argv[1]);
    parameters.abstractSyntax = @"1.2.840.10008.5.1.4.1.2.2.2";
    parameters.acseTimeout = 5;
    parameters.dimseTimeout = 2;
    IsiXDCMTKAssociation *association = [[IsiXDCMTKAssociation alloc] initWithParameters:parameters error:NULL];
    if (!association || [association request]) return 2;
    IsiXDCMTKDataset *query = [IsiXDCMTKDataset new];
    [query putValue:[@"STUDY" dataUsingEncoding:NSASCIIStringEncoding] forTag:0x00080052 error:NULL];
    [query putValue:[@"1.2.3" dataUsingEncoding:NSASCIIStringEncoding] forTag:0x0020000D error:NULL];
    __block int pending = 0;
    NSUInteger (^arrivals)(void) = nil;
    if (atoi(argv[5])) arrivals = ^NSUInteger { return (NSUInteger)(parts.load() + stored.load()); };
    NSDate *start = [NSDate date];
    IsiXDCMTKRetrieveResult *result = [association moveWithIdentifier:query destination:@"DEST"
        arrivals:arrivals unseenTimeout:atoi(argv[4])
        progress:^(BOOL counted, NSUInteger, NSUInteger) { if (counted) pending++; }];
    const NSTimeInterval elapsed = -start.timeIntervalSinceNow;
    if (result.conditionGood) [association releaseAssociation]; else [association closeTransportConnection];
    [association invalidate];
    printf("RESULT %d %d %d %d %d %.2f\n", result.conditionGood, result.status, pending, parts.load(), stored.load(), elapsed);
    return 0;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        // The signature legacy plugins call, without what the application adds.
        if (HorosDIMSEMoveUser(nullptr, 0, nullptr, nullptr, nullptr, nullptr, DIMSE_NONBLOCKING, 2,
            nullptr, nullptr, nullptr, nullptr, nullptr, nullptr) != DIMSE_NULLKEY) return 3;
        if (argc != 7) return 4;
        receiving = @(argv[3]);
        IsiXDCMTKListenerSettings *settings = [IsiXDCMTKListenerSettings new];
        settings.port = atoi(argv[2]);
        settings.aeTitle = @"DEST";
        settings.preferredTransferSyntax = @"1.2.840.10008.1.2.1";
        settings.timeout = 10;
        settings.connectionTimeout = 5;
        settings.maxAssociations = 4;
        IsiXDCMTKListener *listener = [[IsiXDCMTKListener alloc] initWithSettings:settings host:[Host new]];
        if (![listener openNetwork:NULL] || ![listener configure:NULL]) return 5;
        [NSThread detachNewThreadWithBlock:^{ [listener serveUntil:^BOOL { return NO; }]; }];
        __block int code = 0;
        NSThread *request = [[NSThread alloc] initWithBlock:^{ code = retrieve(argv); }];
        [request start];
        if (atoi(argv[6])) { sleep(atoi(argv[6])); [request cancel]; }
        while (!request.isFinished) usleep(20000);
        fflush(stdout);
        _exit(code);
    }
}
'''


def auto_retrieve_slots(folder):
    """Run the real allocation and queueing code without starting a network request."""
    node = (adapter.parents[1] / 'DCMTKQueryNode.swift').read_text()
    registry = node[node.index('    private static let semaphores'):node.index('    // MARK: Inventory notification')]
    move = (adapter.parents[1] / 'DCMTKQueryNode+Retrieve.swift').read_text()
    wait = move[move.index('        var semaphore: DispatchSemaphore?'):move.index('        var reportedDICOMwebFailure')]
    main = folder / 'main.swift'
    main.write_text('''
import Foundation
import Synchronization
enum NetworkPreferences { static let maxConcurrentPODRetrieves = 0 }
class PreferencesSource {
    static let process = PreferencesSource()
    var preferences = [0]
}
func HorosDICOMGlobalAbortRequested() -> Int { 0 }
final class Node: NSObject {
    let isAutoRetrieve = true, _hostname: String? = "host", _port = 1
''' + registry + '''
    func retrieve() {
''' + wait + '''
        preconditionFailure("blocked request entered retrieval")
    }
}
let first = Node.semaphore(forServerHostAndPort: "host:1")
precondition(first.wait(timeout: .now()) == .success)
precondition(first.wait(timeout: .now()) == .timedOut)
let waiting = DispatchSemaphore(value: 0)
let done = DispatchSemaphore(value: 0)
let thread = Thread { waiting.signal(); Node().retrieve(); done.signal() }
thread.start()
waiting.wait()
precondition(done.wait(timeout: .now() + 0.3) == .timedOut)
thread.cancel()
precondition(done.wait(timeout: .now() + 0.6) == .success)
first.signal()
PreferencesSource.process.preferences = [2]
let more = Node.semaphore(forServerHostAndPort: "host:1")
precondition(more.wait(timeout: .now()) == .success && more.wait(timeout: .now()) == .success)
PreferencesSource.process.preferences = [0]
_ = Node.semaphore(forServerHostAndPort: "host:1")
let other = Node.semaphore(forServerHostAndPort: "host:2")
precondition(other.wait(timeout: .now()) == .success)
other.signal()
more.signal()
more.signal()
let reduced = Node.semaphore(forServerHostAndPort: "host:1")
precondition(reduced.wait(timeout: .now()) == .success && reduced.wait(timeout: .now()) == .timedOut)
reduced.signal()
print("PASS automatic retrieval with a zero limit, cancellation while queued and a reduced limit")
''')
    subprocess.run(['xcrun', 'swiftc', str(main), '-o', str(folder / 'slots')], check=True)
    subprocess.run([str(folder / 'slots')], check=True, timeout=4)


UNSEEN = 6  # the limit while nothing is seen, in the driver
HELD = 4.5  # seconds the bytes of the large instance take


def free_port():
    with socket.socket() as probe:
        probe.bind(('127.0.0.1', 0))
        return probe.getsockname()[1]


def held_back(port, total):
    """A port that passes everything on to `port`, `total` bytes in HELD seconds."""
    server = socket.create_server(('127.0.0.1', 0))
    step = 32768

    def forward(source, sink, delay):
        try:
            while data := source.recv(step):
                sink.sendall(data)
                time.sleep(delay * len(data) / step)
            sink.shutdown(socket.SHUT_WR)
        except OSError:
            pass

    def accept():
        while True:
            try:
                client, _ = server.accept()
            except OSError:
                return
            listener = socket.create_connection(('127.0.0.1', port))
            threading.Thread(target=forward, args=(client, listener, HELD * step / total), daemon=True).start()
            threading.Thread(target=forward, args=(listener, client, 0), daemon=True).start()

    threading.Thread(target=accept, daemon=True).start()
    return server


def image(index, side=2):
    ds = Dataset()
    ds.file_meta = FileMetaDataset()
    ds.file_meta.TransferSyntaxUID = ExplicitVRLittleEndian
    ds.SOPClassUID = SecondaryCaptureImageStorage
    ds.SOPInstanceUID = f'1.2.3.4.{index}'
    ds.StudyInstanceUID, ds.SeriesInstanceUID = '1.2.3', '1.2.3.4'
    ds.Rows = ds.Columns = side
    ds.BitsAllocated = ds.BitsStored = 8
    ds.HighBit, ds.PixelRepresentation, ds.SamplesPerPixel = 7, 0, 1
    ds.PhotometricInterpretation = 'MONOCHROME2'
    ds.PixelData = bytes(side * side)
    return ds


def final_only(event):
    """The node counts no sub-operations: it sends no pending response."""
    original = event.assoc.dimse.send_msg

    def send(message, *args, **kwargs):
        if getattr(message, 'Status', None) != 0xff00:
            original(message, *args, **kwargs)
    event.assoc.dimse.send_msg = send


def run(folder):
    build = folder / 'build'
    build.mkdir()
    program = dcmtk_scp_adapter.build(build, DRIVER, extra=[adapter / 'IsiXDCMTKQueryRetrieveSCU.mm'],
                                      extra_mrc=[adapter / 'IsiXDCMTKMoveUser.mm'])
    side = 1024
    failures = []
    for mode in ('silent', 'pending', 'arrivals', 'single', 'slow start', 'mute', 'elsewhere', 'cancel'):
        inbox = folder / mode.replace(' ', '-')
        inbox.mkdir()
        listener = free_port()
        slow = held_back(listener, side * side) if mode == 'single' else None

        def send(event):
            if mode in ('mute', 'cancel'):
                # pynetdicom gives a C-CANCEL once: the answer is kept.
                deadline, cancelled = time.monotonic() + UNSEEN + 4, False
                while time.monotonic() < deadline and event.assoc.is_established and not cancelled:
                    cancelled = event.is_cancelled
                    time.sleep(0.05)
                if cancelled:
                    yield '127.0.0.1', listener
                    yield 1
                    yield 0xfe00, None
                    return
                yield None, None
                return
            if mode in ('arrivals', 'single'):
                final_only(event)
            if mode == 'slow start':
                time.sleep(3.5)
            yield '127.0.0.1', slow.getsockname()[1] if slow else listener
            if mode == 'single':
                yield 1
                yield 0xff00, image(0, side)
                return
            yield {'pending': 5, 'arrivals': 5}.get(mode, 2)
            for index in range({'pending': 5, 'arrivals': 5}.get(mode, 2)):
                if mode in ('pending', 'arrivals'):
                    time.sleep(0.72)
                elif index:
                    time.sleep({'silent': 5, 'elsewhere': 3.5}.get(mode, 0))
                yield 0xff00, image(index)

        peer = AE(ae_title='LOOPBACK')
        peer.add_supported_context(MOVE)
        peer.add_requested_context(SecondaryCaptureImageStorage)
        server = peer.start_server(('127.0.0.1', 0), block=False, evt_handlers=[(evt.EVT_C_MOVE, send)])
        try:
            # The large instance is held to the DICOM timeout from the start:
            # nothing but its bytes says that the peer is not silent.
            result = subprocess.run([str(program), str(server.server_address[1]), str(listener), str(inbox),
                                     '2' if mode == 'single' else str(UNSEEN), '0' if mode == 'elsewhere' else '1',
                                     '1' if mode == 'cancel' else '0'], timeout=30, capture_output=True, text=True)
            line = next((text for text in result.stdout.splitlines() if text.startswith('RESULT ')), None)
            assert result.returncode == 0 and line, (mode, result)
            good, status, pending, parts, stored = map(int, line.split()[1:6])
            elapsed = float(line.split()[6])
            passed = {
                'silent': not good and pending == 1 and stored == 1 and 1.8 < elapsed < 4,
                'pending': good and status == 0 and pending == 5 and elapsed > 3.4,
                'arrivals': good and status == 0 and pending == 0 and stored == 5 and elapsed > 3.4,
                'single': good and status == 0 and pending == 0 and parts > 1 and stored == 1 and elapsed > 3.4,
                'slow start': good and status == 0 and pending == 2 and elapsed > 3.4,
                'mute': not good and UNSEEN - 0.2 < elapsed < UNSEEN + 2.5,
                'elsewhere': good and status == 0 and pending == 2 and elapsed > 3.4,
                'cancel': good and status == 0xfe00 and 0.9 < elapsed < 4,
            }[mode]
            print('%s %s: %s' % ('PASS' if passed else 'FAIL', mode, line))
            if not passed:
                failures.append(mode)
        finally:
            server.shutdown()
            if slow:
                slow.close()
    if failures:
        raise SystemExit('FAIL: ' + ', '.join(failures))


with tempfile.TemporaryDirectory(prefix='move-inactivity-') as tmp:
    auto_retrieve_slots(Path(tmp))
    run(Path(tmp))
