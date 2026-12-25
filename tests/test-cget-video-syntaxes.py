#!/usr/bin/env python3
"""The listener sends a video by C-GET in the syntax it is stored in, to a client that has a context for it.

A presentation context carries one transfer syntax, taken before the C-GET says
what it asks for. The application's own client, whose storage classes leave room
for one context of video syntaxes for each class, gets H.264 there; what the
listener names as not sent it asks for on an association with a context for each
video syntax.

The two adapters (IsiXDCMTKQueryRetrieveSCP.mm and IsiXDCMTKQueryRetrieveSCU.mm)
are compiled against the DCMTK the build installed and talk over the loopback,
about a CT image and five Video Endoscopic Images, whose streams nothing decodes:

- the ordinary association brings the image and the H.264 video of level 4.1; the
  HEVC, the MPEG-2 and the H.264 video of level 4.2 are counted as failed and
  named, and the log says each syntax and what the client takes;
- the association for the videos alone brings those, in their syntaxes, in each
  form of the storage roles.

A listener and a C-GET that prefer JPEG 2000, JPEG-LS, JPEG Baseline or RLE, each
named by its UID, also agree on that syntax for an ordinary storage class: neither
adapter takes the number the application stores for the one of the library.

What is asked for again, and how both answers are counted, is GetVideoPass of
IsiXDICOMNetwork, tested there; that the retrieve goes by it is read here in its
source. Exits 2 without the build.
"""
import socket
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from dcmtk_scp_adapter import ADAPTERS, ROOT, build  # noqa: E402

STUBS = r'''
#import <Foundation/Foundation.h>
#include <cstddef>
#import "Horos-Swift.h"
extern "C" BOOL HorosDIMSEAssociationPDUIsValid(const unsigned char *, ptrdiff_t) noexcept { return YES; }
// As the application's: the syntax of the file first, and pixels are converted for any other.
@implementation HorosDIMSEPolicy
+ (NSInteger)rankAccepted:(NSString *)accepted original:(NSString *)original { return [accepted isEqual:original] ? 0 : 1; }
+ (BOOL)requiresConversionAccepted:(NSString *)accepted original:(NSString *)original { return ![accepted isEqual:original]; }
@end
'''

DRIVER = r'''
#import <Foundation/Foundation.h>
#import "IsiXDCMTKDataset.h"
#import "IsiXDCMTKQueryRetrieveSCP.h"
#import "IsiXDCMTKQueryRetrieveSCU.h"
#include "IsiXDCMTKRetrieveLoops.hpp"
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <unistd.h>

// The C-MOVE loop is the application's own and is not exercised here.
OFCondition HorosDIMSEMoveUser(T_ASC_Association*, T_ASC_PresentationContextID, T_DIMSE_C_MoveRQ*, DcmDataset*,
    DIMSE_MoveUserCallback, void*, T_DIMSE_BlockingMode, int, T_ASC_Network*, DIMSE_SubOpProviderCallback, void*,
    T_DIMSE_C_MoveRSP*, DcmDataset**, DcmDataset**, OFBool, NSUInteger (NS_NOESCAPE ^)(void), int) { return EC_IllegalCall; }

/// The database of the listener, which serves `files`, and of the client, which receives into `folder`.
@interface Database : NSObject <IsiXDCMTKSCPDatabase>
@property (copy) NSString *folder;
@property (strong) NSMutableArray<NSString *> *files;
@end
@implementation Database
- (IsiXDCMTKSCPRequestStart)startFindWithSOPClass:(NSString *)sopClass identifier:(IsiXDCMTKDataset *)identifier { return IsiXDCMTKSCPRequestStartNoMatch; }
- (BOOL)nextFindResponse:(IsiXDCMTKDataset *)response { return NO; }
- (IsiXDCMTKSCPRequestStart)startRetrieveWithSOPClass:(NSString *)sopClass identifier:(IsiXDCMTKDataset *)identifier
                                     moveDestination:(NSData *)moveDestination { return IsiXDCMTKSCPRequestStartMatches; }
- (NSInteger)retrieveCount { return (NSInteger)self.files.count; }
- (NSString *)nextRetrievePath
{
    NSString *path = self.files.firstObject;
    if (path) [self.files removeObjectAtIndex:0];
    return path;
}
- (void)cancelRetrieve {}
- (NSString *)receivingDirectory { return [self.folder stringByAppendingPathComponent:@"receiving"]; }
- (NSString *)publishReceivedFileAtPath:(NSString *)path
{
    NSError *error = nil;
    return [NSFileManager.defaultManager moveItemAtPath:path toPath:[self.folder stringByAppendingPathComponent:path.lastPathComponent] error:&error]
        ? nil : error.localizedDescription;
}
- (BOOL)namesSenderInReceivedFiles { return NO; }
- (BOOL)namesCalledTitleInReceivedFiles { return NO; }
- (void)didStoreInstanceWithAttributes:(NSDictionary<NSNumber *, NSData *> *)attributes {}
- (void)didEndStoreOfInstance:(NSString *)sopInstanceUID study:(NSString *)studyInstanceUID
                       series:(NSString *)seriesInstanceUID status:(uint16_t)status {}
- (void)associationEndedIncomplete {}
- (void)close {}
@end

/// What the listener serves to the next C-GET.
static NSArray<NSString *> *served = nil;

@interface Host : NSObject <IsiXDCMTKListenerHost>
@end
@implementation Host
- (id<IsiXDCMTKSCPDatabase>)databaseForCallingAETitle:(NSString *)callingAETitle
{
    Database *database = [Database new];
    @synchronized (Host.class) { database.files = [served mutableCopy]; }
    return database;
}
- (IsiXDCMTKMoveDestination *)moveDestinationForAETitle:(NSString *)aeTitle peerAddress:(NSString *)peerAddress { return nil; }
- (BOOL)answersCommand:(IsiXDCMTKListenerCommand)command fromAddress:(NSString *)peerAddress { return YES; }
- (NSUInteger)maximumConcurrentAssociations { return 4; }
- (BOOL)isListenerAETitle:(NSData *)calledAETitle { return YES; }
- (uint16_t)finalStatusOfGet:(uint16_t)proposed completed:(NSUInteger)completed failed:(NSUInteger)failed
                    warnings:(NSUInteger)warnings { return failed ? (completed ? 0xB000 : 0xA702) : proposed; }
- (void)associationEndedWithError:(NSError *)error message:(NSString *)message { printf("ended %s\n", message.UTF8String); }
- (void)startAssociationThread:(NSThread *)thread peer:(NSString *)peer { [thread start]; }
- (void)association:(NSString *)peer willServe:(IsiXDCMTKListenerCommand)command secure:(BOOL)secure {}
- (void)associationDidEnd {}
@end

static NSData *bytes(const char *text) { return [NSData dataWithBytes:text length:strlen(text)]; }

/// One association that asks for `files` into `folder`, for the videos alone or not, in a form of the roles.
static void get(int port, const char *name, NSArray<NSString *> *files, NSString *folder, BOOL videosAlone, int roles)
{
    @synchronized (Host.class) { served = files; }
    [NSFileManager.defaultManager createDirectoryAtPath:[folder stringByAppendingPathComponent:@"receiving"]
                            withIntermediateDirectories:YES attributes:nil error:NULL];
    IsiXDCMTKAssociationParameters *parameters = [[IsiXDCMTKAssociationParameters alloc] init];
    parameters.callingAETitle = @"VIDEOSCU";
    parameters.calledAETitle = @"VIDEOSCP";
    parameters.peerHost = @"127.0.0.1";
    parameters.peerPort = port;
    parameters.abstractSyntax = @"1.2.840.10008.5.1.4.1.2.2.3";
    parameters.acseTimeout = parameters.dimseTimeout = 20;
    parameters.getStorageRoles = roles;
    parameters.getsVideosAlone = videosAlone;
    IsiXDCMTKAssociation *association = [[IsiXDCMTKAssociation alloc] initWithParameters:parameters error:NULL];
    NSError *requested = [association request];
    IsiXDCMTKDataset *identifier = [[IsiXDCMTKDataset alloc] init];
    [identifier putValue:bytes("STUDY") forTag:0x00080052 error:NULL];
    [identifier putValue:bytes("1.2.3") forTag:0x0020000D error:NULL];
    const BOOL videos = association.acceptsVideosOfGet;
    IsiXDCMTKRetrieveResult *result = requested ? nil : [association getWithIdentifier:identifier
        storage:^id<IsiXDCMTKSCPDatabase>(NSString *calledAETitle) { Database *own = [Database new]; own.folder = folder; return own; }
        progress:^(BOOL counted, NSUInteger accounted, NSUInteger finished) {}
        incoming:^{}];
    printf("%s videos=%d good=%d completed=%u failed=%u status=%x released=%d named=%s\n", name, videos, result.conditionGood, result.completed,
           result.failed, result.status, [association releaseAssociation] == nil, (result.failedSOPInstanceUIDs ?: @"").UTF8String);
    fflush(stdout);
}

/// The syntax a listener and a C-GET that both prefer `syntax` agree on for the first storage class.
static NSString *agreed(int port, NSString *syntax)
{
    IsiXDCMTKListenerSettings *settings = [IsiXDCMTKListenerSettings new];
    settings.port = port;
    settings.aeTitle = @"VIDEOSCP";
    settings.preferredTransferSyntax = syntax;
    settings.timeout = 20;
    settings.connectionTimeout = 5;
    settings.maxAssociations = 8;
    IsiXDCMTKListener *listener = [[IsiXDCMTKListener alloc] initWithSettings:settings host:[Host new]];
    if (![listener openNetwork:NULL] || ![listener configure:NULL]) return @"no listener";
    std::atomic<bool> stop{false}, stopped{false};
    std::atomic<bool> *stopping = &stop, *ended = &stopped;
    [NSThread detachNewThreadWithBlock:^{
        [listener serveUntil:^BOOL { return stopping->load(); }];
        [listener close];
        *ended = true;
    }];
    IsiXDCMTKAssociationParameters *parameters = [[IsiXDCMTKAssociationParameters alloc] init];
    parameters.callingAETitle = @"VIDEOSCU";
    parameters.calledAETitle = @"VIDEOSCP";
    parameters.peerHost = @"127.0.0.1";
    parameters.peerPort = port;
    parameters.abstractSyntax = @"1.2.840.10008.5.1.4.1.2.2.3";
    parameters.preferredTransferSyntax = syntax;
    parameters.acseTimeout = parameters.dimseTimeout = 20;
    IsiXDCMTKAssociation *association = [[IsiXDCMTKAssociation alloc] initWithParameters:parameters error:NULL];
    NSString *accepted = [association request] ? @"no association" : [association acceptedTransferSyntaxOfPresentationContext:3];
    [association releaseAssociation];
    stop = true;
    while (!stopped) usleep(25000);
    return accepted ?: @"none";
}

// port, output folder, the files
int main(int argc, char **argv)
{
    @autoreleasepool {
        const int port = atoi(argv[1]);
        NSString *folder = @(argv[2]);
        NSMutableArray<NSString *> *files = [NSMutableArray array];
        for (int i = 3; i < argc; i++) [files addObject:@(argv[i])];
        IsiXDCMTKListenerSettings *settings = [IsiXDCMTKListenerSettings new];
        settings.port = port;
        settings.aeTitle = @"VIDEOSCP";
        settings.preferredTransferSyntax = @"1.2.840.10008.1.2.1";
        settings.timeout = 20;
        settings.connectionTimeout = 5;
        settings.maxAssociations = 8;
        IsiXDCMTKListener *listener = [[IsiXDCMTKListener alloc] initWithSettings:settings host:[Host new]];
        if (![listener openNetwork:NULL] || ![listener configure:NULL]) return 2;
        static std::atomic<bool> stop{false}, stopped{false};
        [NSThread detachNewThreadWithBlock:^{
            [listener serveUntil:^BOOL { return stop.load(); }];
            [listener close];
            stopped = true;
        }];
        get(port, "ordinary", files, [folder stringByAppendingPathComponent:@"ordinary"], NO, 0);
        for (int roles = 0; roles < 3; roles++) {
            NSString *name = [NSString stringWithFormat:@"videos-%d", roles];
            get(port, name.UTF8String, [files subarrayWithRange:NSMakeRange(2, files.count - 2)], [folder stringByAppendingPathComponent:name], YES, roles);
        }
        stop = true;
        for (int i = 0; i < 400 && !stopped; i++) usleep(25000);
        for (NSString *syntax in @[@"1.2.840.10008.1.2.4.91", @"1.2.840.10008.1.2.4.80", @"1.2.840.10008.1.2.4.50", @"1.2.840.10008.1.2.5"])
            printf("prefers-%s %s\n", syntax.UTF8String, agreed(port, syntax).UTF8String);
    }
    return 0;
}
'''

CT, VIDEO = '1.2.840.10008.5.1.4.1.1.2', '1.2.840.10008.5.1.4.1.1.77.1.1.1'
EXPLICIT, H264, H264_42, MPEG2, MPEG2_HIGH, HEVC = ('1.2.840.10008.1.2.1', '1.2.840.10008.1.2.4.102', '1.2.840.10008.1.2.4.104',
                                                    '1.2.840.10008.1.2.4.100', '1.2.840.10008.1.2.4.101', '1.2.840.10008.1.2.4.107')
STREAM = bytes(range(256)) * 32


def element(group, number, vr, payload):
    if len(payload) % 2:
        payload += b'\0' if vr == b'UI' else b' '
    if vr in (b'OB', b'OW'):
        return struct.pack('<HH2sHI', group, number, vr, 0, len(payload)) + payload
    return struct.pack('<HH2sH', group, number, vr, len(payload)) + payload


def instance(number, storage, syntax):
    """A file of `storage` in `syntax`; a video holds its stream as one fragment."""
    def short(value):
        return struct.pack('<H', value)
    uid, video = ('1.2.3.9.%d' % number).encode(), syntax != EXPLICIT
    meta = (element(2, 1, b'OB', b'\0\1') + element(2, 2, b'UI', storage.encode()) + element(2, 3, b'UI', uid)
            + element(2, 0x10, b'UI', syntax.encode()) + element(2, 0x12, b'UI', b'1.2.3'))
    if video:
        fragments = struct.pack('<HHI', 0xfffe, 0xe000, 0) + struct.pack('<HHI', 0xfffe, 0xe000, len(STREAM)) + STREAM
        pixels = struct.pack('<HH2sHI', 0x7fe0, 0x10, b'OB', 0, 0xffffffff) + fragments + struct.pack('<HHI', 0xfffe, 0xe0dd, 0)
    else:
        pixels = element(0x7fe0, 0x10, b'OW', bytes(16))
    data = (element(8, 0x16, b'UI', storage.encode()) + element(8, 0x18, b'UI', uid) + element(8, 0x60, b'CS', b'ES' if video else b'CT')
            + element(0x10, 0x10, b'PN', b'VIDEO^FIXTURE') + element(0x20, 0x0d, b'UI', b'1.2.3') + element(0x20, 0x0e, b'UI', b'1.2.3.1')
            + element(0x28, 2, b'US', short(3 if video else 1)) + element(0x28, 4, b'CS', b'YBR_PARTIAL_420' if video else b'MONOCHROME2')
            + (element(0x28, 6, b'US', short(0)) + element(0x28, 8, b'IS', b'2') if video else b'')
            + element(0x28, 0x10, b'US', short(4)) + element(0x28, 0x11, b'US', short(4)) + element(0x28, 0x100, b'US', short(8))
            + element(0x28, 0x101, b'US', short(8)) + element(0x28, 0x102, b'US', short(7)) + element(0x28, 0x103, b'US', short(0)) + pixels)
    return b'\0' * 128 + b'DICM' + element(2, 0, b'UL', struct.pack('<I', len(meta))) + meta + data


failures = []


def check(condition, what):
    if not condition:
        failures.append(what)


network = (ROOT / 'Horos/Sources/DCMTKQueryNode+Network.swift').read_text()
get = network[network.index('private func getSCU('):network.index('static var storageClassesOfferedByCGET')]
again = network[network.index('private func askForVideos('):network.index('private func getSCU(')]
check(get.index('answer = askForVideos(after: answer') < get.index('inventory?.record(operation: "C-GET"'),
      'a C-GET is judged before its videos are asked for again')
check('GetVideoPass.requests(after: first, nodeTakesVideos: association.acceptsVideosOfGet)' in again
      and 'whole = GetVideoPass.merged(whole, with: ' in again, 'the retrieve does not go by the rule of the videos')
check(again.index('association.releaseAssociation() == nil') < again.index('released = true') < again.index('parameters.getsVideosAlone = true')
      and 'if released {' in network, 'the first association is not released once, before the second is asked for')
if failures:
    print('FAIL: ' + '; '.join(failures))
    sys.exit(1)

with tempfile.TemporaryDirectory(prefix='isix-cget-video-') as temporary:
    work = Path(temporary)
    (work / 'build').mkdir()
    executable = build(work / 'build', DRIVER, extra=[ADAPTERS / 'IsiXDCMTKQueryRetrieveSCU.mm'],
                       extra_mrc=[ADAPTERS / 'IsiXDCMTKGetUser.mm'], stubs=STUBS)
    plan = [(CT, EXPLICIT), (VIDEO, H264), (VIDEO, HEVC), (VIDEO, MPEG2), (VIDEO, H264_42), (VIDEO, MPEG2_HIGH)]
    paths = []
    for number, (storage, syntax) in enumerate(plan, 1):
        paths.append(work / ('%d.dcm' % number))
        paths[-1].write_bytes(instance(number, storage, syntax))
    with socket.socket() as probe:
        probe.bind(('127.0.0.1', 0))
        port = probe.getsockname()[1]
    try:
        run = subprocess.run([str(executable), str(port), str(work / 'out'), *map(str, paths)], capture_output=True, text=True, timeout=120)
    except subprocess.TimeoutExpired:
        sys.exit('FAIL: the driver did not end within 120 s')
    answers = {line.split()[0]: line.split(' ', 1)[1] for line in run.stdout.splitlines() if ' ' in line}

    def received(name):
        """The transfer syntaxes of the files that came, each with its stream."""
        syntaxes = []
        for path in (work / 'out' / name).glob('*'):
            if path.is_file():
                data = path.read_bytes()
                syntaxes += [syntax for syntax in {s for _, s in plan} if element(2, 0x10, b'UI', syntax.encode()) in data[:600]
                             and (syntax == EXPLICIT or STREAM in data)]
        return sorted(syntaxes)

    left = '\\'.join('1.2.3.9.%d' % number for number in (3, 4, 5, 6))
    check(answers.get('ordinary') == 'videos=1 good=1 completed=2 failed=4 status=b000 released=1 named=' + left,
          'the ordinary association: %s' % answers.get('ordinary'))
    check(received('ordinary') == sorted([EXPLICIT, H264]), 'the ordinary association brought %s' % received('ordinary'))
    reasons = [line for line in run.stderr.splitlines() if 'cannot prepare instance' in line]
    check(len(reasons) == 4 and all('which the peer takes in' in line and 'MPEG4HighProfile/Level4.1' in line.split('which the peer')[1] for line in reasons)
          and 'HEVC' in reasons[0].split('which the peer')[0] and 'MPEG2' in reasons[1].split('which the peer')[0],
          'the log does not say why the videos were not sent: %s' % (reasons or run.stderr[-1500:]))
    for form in range(3):
        name = 'videos-%d' % form
        check(answers.get(name) == 'videos=1 good=1 completed=4 failed=0 status=0 released=1 named=', '%s: %s' % (name, answers.get(name)))
        check(received(name) == sorted([HEVC, MPEG2, H264_42, MPEG2_HIGH]), '%s brought %s' % (name, received(name)))
    preferred = {name[len('prefers-'):]: syntax for name, syntax in answers.items() if name.startswith('prefers-')}
    check(len(preferred) == 4 and all(syntax == uid for uid, syntax in preferred.items()), 'the preferred syntaxes and those agreed on: %s' % preferred)
for failure in failures:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: HEVC, MPEG-2 and every H.264 video are sent by C-GET on a context of their syntax, and one without is counted, named and explained')
