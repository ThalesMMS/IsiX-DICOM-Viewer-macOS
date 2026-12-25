//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

// The listener over stock DCMTK: DCMTK negotiates and runs DIMSE; this file
// takes the connections, runs each association on a thread of its own and
// answers its commands through IsiXDCMTKSCPDatabaseHandle and the
// application's IsiXDCMTKListenerHost.

#import "IsiXDCMTKQueryRetrieveSCP.h"
#import "IsiXDCMTKInternal.hpp"
#import "IsiXDCMTKSCPDatabase.hpp"
#import "IsiXDCMTKMoveContext.hpp"

#include "HorosDIMSEAssociation.h"
#include "HorosDICOMStoreSource.h"
#include "HorosDICOMGlobalAbort.h"
#include "HorosTLSConfiguration.h"

#include <dcmtk/dcmdata/dcdict.h>
#include <dcmtk/dcmdata/dcdeftag.h>
#include <dcmtk/dcmdata/dcuid.h>
#include <dcmtk/dcmdata/dcxfer.h>
#include <dcmtk/dcmnet/assoc.h>
#include <dcmtk/dcmnet/dcasccfg.h>
#include <dcmtk/dcmnet/dcmlayer.h>
#include <dcmtk/dcmnet/diutil.h>
#include <dcmtk/dcmnet/scpthrd.h>
#include <dcmtk/dcmqrdb/dcmqrcbf.h>
#include <dcmtk/dcmqrdb/dcmqrcnf.h>
#include <dcmtk/dcmqrdb/dcmqrdbs.h>
#include <dcmtk/dcmqrdb/dcmqropt.h>
#include <dcmtk/dcmtls/tlslayer.h>
#include <dcmtk/ofstd/ofstd.h>

#include <algorithm>
#include <atomic>
#include <cerrno>
#include <chrono>
#include <condition_variable>
#include <cstdarg>
#include <cstdio>
#include <cstring>
#include <memory>
#include <mutex>
#include <netdb.h>
#include <os/log.h>
#include <poll.h>
#include <sys/socket.h>
#include <thread>
#include <unistd.h>
#include <vector>

#if !__has_feature(objc_arc)
#error "IsiXDCMTKQueryRetrieveSCP.mm is compiled with ARC (-fobjc-arc)"
#endif

NSString * const IsiXDCMTKListenerFileKey = @"IsiXDCMTKListenerFile";

// The system log shows the string arguments of NSLog as <private>. A line that
// tells which peer was not served and why goes here, readable whole, beside
// those of the listener's host (ListenerLog of IsiXDICOMNetwork): addresses, AE
// titles, conditions and settings, never a value of a dataset.
static void IsiXDCMTKListenerNotice(NSString* line)
{
    static os_log_t log = os_log_create("org.isix.DICOMListener", "Associations");
    os_log(log, "%{public}@", line);
}

// MARK: - Configuration

// The only AE title the listener's DCMTK configuration names. The user's AE
// title is never written there: see IsiXDCMTKLoadListenerConfiguration.
static const char* const IsiXDCMTKListenerConfigurationAETitle = "LISTENER";

// DCMTK's Q/R classes read their AE table from a file, whose parser ends a
// value at a space, '=' or ',', and a quoted one at any quote or parenthesis.
// An AE title may hold all of them, and a database folder most of them, so
// neither is written here: the table names IsiXDCMTKListenerConfigurationAETitle,
// the listener matches its own AE title through its host, and the storage area
// is a placeholder, as received files are written through the database
// handle, never there. Returns nil, or what went wrong.
static NSString* IsiXDCMTKLoadListenerConfiguration(DcmQueryRetrieveConfig& config, int port,
                                                    unsigned long maxPDU, int maxAssociations)
{
    NSString* path = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"Horos-dcmqrscp-%@.cfg", [[NSUUID UUID] UUIDString]]];
    NSString* text = [NSString stringWithFormat:
        @"NetworkTCPPort %d\n"
        @"MaxPDUSize %lu\n"
        @"MaxAssociations %d\n"
        @"HostTable BEGIN\n"
        @"HostTable END\n"
        @"VendorTable BEGIN\n"
        @"VendorTable END\n"
        @"AETable BEGIN\n"
        @"%s /dev/null RW (20000, 1024mb) ANY\n"
        @"AETable END\n",
        port, maxPDU, maxAssociations, IsiXDCMTKListenerConfigurationAETitle];
    NSError* error = nil;
    if (![text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&error])
        return [NSString stringWithFormat:@"Unable to create DICOM listener configuration in %@: %@",
                NSTemporaryDirectory(), error.localizedDescription];
    const bool read = config.init(path.fileSystemRepresentation);
    [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
    return read ? nil : @"Unable to read DICOM listener configuration.";
}

static const char *IsiXDCMTKIncomingAssociationProfile = "HOROS_INCOMING";
static const char *IsiXDCMTKIncomingPresentationContexts = "HOROS_INCOMING_CONTEXTS";
static const char *IsiXDCMTKIncomingTransferSyntaxes = "HOROS_INCOMING_TRANSFER_SYNTAXES";
static const char *IsiXDCMTKIncomingRoles = "HOROS_INCOMING_ROLES";

static OFBool IsiXDCMTKSupportsIncomingTransferSyntax(E_TransferSyntax syntax)
{
    const int syntaxValue = OFstatic_cast(int, syntax);
    if (syntaxValue < OFstatic_cast(int, EXS_LittleEndianImplicit) ||
        syntaxValue > OFstatic_cast(int, EXS_HighThroughputJPEG2000))
        return OFFalse;
    if (syntax == EXS_BigEndianImplicit || syntax == EXS_JPIPReferenced || syntax == EXS_JPIPReferencedDeflate)
        return OFFalse;
    DcmXfer xfer(syntax);
    return xfer.isValid() && xfer.getXferID()[0] != '\0' && xfer.getStreamCompression() != ESC_unsupported;
}

static OFCondition IsiXDCMTKAddIncomingTransferSyntax(DcmAssociationConfiguration &configuration,
                                                      OFBool *addedSyntaxes, E_TransferSyntax syntax)
{
    if (!IsiXDCMTKSupportsIncomingTransferSyntax(syntax)) return EC_Normal;
    const int syntaxValue = OFstatic_cast(int, syntax);
    if (addedSyntaxes[syntaxValue]) return EC_Normal;
    DcmXfer xfer(syntax);
    OFCondition condition = configuration.addTransferSyntax(IsiXDCMTKIncomingTransferSyntaxes, xfer.getXferID());
    if (condition.good()) addedSyntaxes[syntaxValue] = OFTrue;
    return condition;
}

// The profile of incoming C-STOREs, and of the C-STOREs a C-GET sends back:
// every storage SOP class, in every transfer syntax DCMTK can read, the
// preferred one first, then the uncompressed ones. A context takes the first of
// these it proposes, before anything says which files it is for. A video is sent
// in its own syntax or not at all, so of a context with several video syntaxes,
// which is how a C-GET asks for videos, the one videos are mostly stored in is
// taken: H.264 comes before the other video syntaxes, after those of images. A
// peer that proposes a context for each video syntax has each accepted, and
// takes a video in any of them.
static OFCondition IsiXDCMTKConfigureIncomingAssociationProfile(DcmAssociationConfiguration &configuration,
                                                                E_TransferSyntax preferredSyntax)
{
    // Most C-STORE senders use the default requestor-SCU role, while C-GET
    // requires the requestor to act as Storage SCP. Accept both forms.
    configuration.setAlwaysAcceptDefaultRole(OFTrue);

    OFBool addedSyntaxes[OFstatic_cast(int, EXS_HighThroughputJPEG2000) + 1];
    memset(addedSyntaxes, 0, sizeof(addedSyntaxes));

    OFCondition condition = IsiXDCMTKAddIncomingTransferSyntax(configuration, addedSyntaxes, preferredSyntax);
    // From one syntax to another of DCMTK's enumeration, without those listed already.
    const auto add = [&](E_TransferSyntax first, E_TransferSyntax last) {
        for (int value = OFstatic_cast(int, first); condition.good() && value <= OFstatic_cast(int, last); ++value)
            condition = IsiXDCMTKAddIncomingTransferSyntax(configuration, addedSyntaxes, OFstatic_cast(E_TransferSyntax, value));
    };
    add(EXS_LittleEndianExplicit, EXS_BigEndianExplicit);
    add(EXS_LittleEndianImplicit, EXS_JPEG2000Multicomponent);
    add(EXS_MPEG4HighProfileLevel4_1, EXS_FragmentableMPEG4StereoHighProfileLevel4_2);
    add(EXS_MPEG2MainProfileAtMainLevel, EXS_HighThroughputJPEG2000);

    for (int index = 0; condition.good() && index < numberOfDcmAllStorageSOPClassUIDs; ++index) {
        const char *sopClass = dcmAllStorageSOPClassUIDs[index];
        condition = configuration.addPresentationContext(IsiXDCMTKIncomingPresentationContexts, sopClass,
                                                         IsiXDCMTKIncomingTransferSyntaxes, OFFalse);
        if (condition.good())
            condition = configuration.addRole(IsiXDCMTKIncomingRoles, sopClass, ASC_SC_ROLE_SCUSCP);
    }
    if (condition.good())
        condition = configuration.addProfile(IsiXDCMTKIncomingAssociationProfile, IsiXDCMTKIncomingPresentationContexts,
                                             IsiXDCMTKIncomingRoles);
    return condition;
}

static void IsiXDCMTKListenerMessage(const char* message)
{
    fprintf(stderr, "dcmqrscp: %s\n", message);
}

static void IsiXDCMTKDumpDIMSECondition(OFCondition condition)
{
    OFString text;
    DimseCondition::dump(text, condition);
    ofConsole.lockCerr() << text << OFendl;
    ofConsole.unlockCerr();
}

// Held while dcmExternalSocketHandle names a socket for DCMTK to adopt, and
// while an acceptor network is initialized: DCMTK reads that variable in both.
// Never destroyed, so that a listener thread still running when the process
// exits does not lock a mutex the static destructors have already torn down.
static std::mutex& IsiXDCMTKAdoptedSocketMutex()
{
    static std::mutex *mutex = new std::mutex;
    return *mutex;
}

// MARK: - Associations

// The associations being served in the process, over every listener: each
// association's thread counts itself as it starts and uncounts itself as it
// ends. What waits for the listeners to be idle reads it.
static std::atomic<NSInteger> IsiXDCMTKAssociationsInProgress{0};

namespace {

// DCMTK obtains the external descriptor before it calls createConnection
// on this same worker. Withdraw it there, before the TLS handshake and the
// first association PDU. On an earlier failure the scope releases it instead.
class AdoptedSocket
{
public:
    explicit AdoptedSocket(int descriptor) : lock(IsiXDCMTKAdoptedSocketMutex())
    {
        current = this;
        dcmExternalSocketHandle.set(descriptor);
    }
    ~AdoptedSocket() { release(); }
    static void release()
    {
        if (!current) return;
        dcmExternalSocketHandle.set(DCMNET_INVALID_SOCKET);
        current->lock.unlock();
        current = nullptr;
    }
private:
    std::unique_lock<std::mutex> lock;
    static thread_local AdoptedSocket *current;
};
thread_local AdoptedSocket *AdoptedSocket::current = nullptr;

class ListenerTransport final : public DcmTransportLayer
{
public:
    explicit ListenerTransport(DcmTLSTransportLayer *layer) : tls(layer) {}
    DcmTransportConnection *createConnection(DcmNativeSocketType socket, OFBool secure) override
    {
        AdoptedSocket::release();
        if (secure) return tls ? tls->createConnection(socket, secure) : nullptr;
        return DcmTransportLayer::createConnection(socket, secure);
    }
private:
    DcmTLSTransportLayer *tls;
};

// A peer may keep restarting the per-read timeout. Bound the entire handshake
// and request, even on TLS. Watch a duplicate to avoid acting on a descriptor
// already closed and reused by another worker.
class AssociationDeadline
{
public:
    AssociationDeadline(int descriptor, std::chrono::steady_clock::time_point deadline,
                        const std::atomic<bool>& stopping)
    {
        worker = std::thread([this, descriptor, deadline, &stopping] {
            std::unique_lock<std::mutex> lock(mutex);
            while (!done) {
                const auto now = std::chrono::steady_clock::now();
                if (stopping.load() || now >= deadline) {
                    shutdown(descriptor, SHUT_RDWR);
                    break;
                }
                changed.wait_until(lock, std::min(deadline, now + std::chrono::milliseconds(100)));
            }
            close(descriptor);
        });
    }
    ~AssociationDeadline()
    {
        {
            std::lock_guard<std::mutex> lock(mutex);
            done = true;
        }
        changed.notify_one();
        worker.join();
    }
private:
    std::mutex mutex;
    std::condition_variable changed;
    bool done = false;
    std::thread worker;
};

/// The association threads of one listener, and the connections it took whose
/// association request has not been read yet.
class AssociationProcesses
{
public:
    std::atomic<unsigned> active{0};
    std::atomic<unsigned> receiving{0};
    std::atomic<bool> stopping{false};
    // The association limit is checked and the association started as one step.
    std::mutex startMutex;

    void addThread(NSThread* thread)
    {
        std::lock_guard<std::mutex> lock(mutex_);
        [threads_ addObject:thread];
    }
    void removeThread(NSThread* thread)
    {
        std::lock_guard<std::mutex> lock(mutex_);
        [threads_ removeObjectIdenticalTo:thread];
    }
    void requestStop()
    {
        stopping = true;
        std::lock_guard<std::mutex> lock(mutex_);
        for (NSThread* thread in threads_) [thread cancel];
    }

private:
    std::mutex mutex_;
    NSMutableArray<NSThread*>* threads_ = [NSMutableArray array];
};

/// What every association of a listener shares.
struct ListenerContext
{
    DcmQueryRetrieveConfig config;
    DcmQueryRetrieveOptions options;
    DcmAssociationConfiguration profiles;
    OFBool secureConnection = OFFalse;
    // Whether the datasets of what the listener serves are printed.
    OFBool dumpsDatasets = OFFalse;
    OFString aeTitle;
    id<IsiXDCMTKListenerHost> host;
    AssociationProcesses processes;
};

bool Cancelled(const AssociationProcesses& processes)
{
    return processes.stopping || [NSThread currentThread].isCancelled || HorosDICOMGlobalAbortRequested();
}

void reportRetrieve(IsiXDCMTKSCPDatabaseHandle& database, NSUInteger completed, NSUInteger failed, Uint16 status)
{
    id<IsiXDCMTKSCPDatabase> session = database.database();
    @try {
        if ([session respondsToSelector:@selector(retrieveCompleted:failed:status:)])
            [session retrieveCompleted:completed failed:failed status:status];
    } @catch (NSException *exception) {
        NSLog(@"DICOM listener: updating the retrieve log failed: %@", IsiXDCMTKLoggedException(exception));
    }
}

// Why an instance has no context to go on: the syntax of its file, those the
// contexts of its class were accepted in, and DCMTK's condition. Names of
// classes and of syntaxes, never a value of the dataset.
OFString UnsentReason(T_ASC_Association* association, const char* sopClass, DcmFileFormat& file, const OFCondition& condition)
{
    const auto named = [](const char* uid) { return OFString(dcmFindNameOfUID(uid, uid)); };
    const E_TransferSyntax original = file.getDataset()->getOriginalXfer();
    if (!DcmXfer(original).isValid()) return condition.text();
    OFString accepted;
    for (int index = 0; index < ASC_countPresentationContexts(association->params); ++index) {
        T_ASC_PresentationContext context;
        if (ASC_getPresentationContext(association->params, index, &context).bad() ||
            context.resultReason != ASC_P_ACCEPTANCE || strcmp(context.abstractSyntax, sopClass) != 0) continue;
        if (!accepted.empty()) accepted += ", ";
        accepted += named(context.acceptedTransferSyntax);
    }
    return named(sopClass) + " in " + named(DcmXfer(original).getXferID()) + ", which the peer takes in " +
        (accepted.empty() ? OFString("no transfer syntax") : accepted) + " on this association (" + condition.text() + ")";
}

/// The C-GET of one request: each pending response sends the next instance
/// as a C-STORE sub-operation on the same association.
class GetContext
{
public:
    GetContext(IsiXDCMTKSCPDatabaseHandle& database, const DcmQueryRetrieveOptions& options,
               T_ASC_Association* association, T_ASC_PresentationContextID presentationID, id<IsiXDCMTKListenerHost> host)
        : database_(database), options_(options), association_(association), presentationID_(presentationID), host_(host) {}

    static void callback(void* data, OFBool cancelled, T_DIMSE_C_GetRQ* request, DcmDataset* identifiers,
                         int responseCount, T_DIMSE_C_GetRSP* response, DcmDataset** detail,
                         DcmDataset** responseIdentifiers)
    {
        static_cast<GetContext*>(data)->respond(cancelled, request, identifiers, responseCount, response,
                                                responseIdentifiers, detail);
    }

private:
    void respond(OFBool cancelled, T_DIMSE_C_GetRQ* request, DcmDataset* identifiers, int responseCount,
                 T_DIMSE_C_GetRSP* response, DcmDataset** responseIdentifiers, DcmDataset** detail)
    {
        DcmQueryRetrieveDatabaseStatus status(STATUS_Pending);
        OFCondition result = EC_Normal;
        if (responseCount == 1)
            result = database_.startMoveRequest(request->AffectedSOPClassUID, identifiers, &status);
        if (result.bad() && status.status() == STATUS_Pending)
            status.setStatus(STATUS_GET_Refused_OutOfResourcesNumberOfMatches);

        cancelled = cancelled || [NSThread currentThread].isCancelled || HorosDICOMGlobalAbortRequested();
        if (cancelled && status.status() == STATUS_Pending) cancel(status);
        if (status.status() == STATUS_Pending) {
            DIC_UI sopClass = {}, sopInstance = {};
            char path[MAXPATHLEN + 1] = {};
            result = database_.nextMoveResponse(sopClass, sizeof(sopClass), sopInstance, sizeof(sopInstance),
                                                path, sizeof(path), &remaining_, &status);
            if (result.bad()) status.setStatus(STATUS_GET_Refused_OutOfResourcesSubOperations);
            else if (status.status() == STATUS_Pending) {
                if (!path[0]) failed(sopInstance);
                else sendImage(request, sopClass, sopInstance, path, status);
            }
        }

        // Do not turn a cancellation or database error into success/warning.
        if (status.status() == STATUS_Success && (failed_ || warnings_))
            status.setStatus([host_ finalStatusOfGet:status.status() completed:completed_ failed:failed_ warnings:warnings_]);
        if (status.status() != STATUS_Success && status.status() != STATUS_Pending && !failedUIDs_.empty()) {
            *responseIdentifiers = new DcmDataset;
            (*responseIdentifiers)->putAndInsertString(DCM_FailedSOPInstanceUIDList, failedUIDs_.c_str());
        }
        response->DimseStatus = status.status();
        response->NumberOfRemainingSubOperations = remaining_;
        response->NumberOfCompletedSubOperations = MIN(completed_, UINT16_MAX);
        response->NumberOfFailedSubOperations = MIN(failed_, UINT16_MAX);
        response->NumberOfWarningSubOperations = MIN(warnings_, UINT16_MAX);
        reportRetrieve(database_, completed_, failed_, status.status());
        *detail = status.extractStatusDetail();
    }

    void cancel(DcmQueryRetrieveDatabaseStatus& status)
    {
        database_.cancelMoveRequest(&status);
        status.setStatus(STATUS_GET_Cancel_SubOperationsTerminatedDueToCancelIndication);
    }

    void failed(const char* sopInstance)
    {
        ++failed_;
        if (sopInstance[0]) {
            if (!failedUIDs_.empty()) failedUIDs_ += "\\";
            failedUIDs_ += sopInstance;
        }
    }

    void sendImage(T_DIMSE_C_GetRQ* request, const char* sopClass, const char* sopInstance, const char* path,
                   DcmQueryRetrieveDatabaseStatus& status)
    {
        HorosDICOMStoreSource source(path);
        OFCondition result = source.prepare(association_, sopClass, path);
        if (result.bad()) {
            failed(sopInstance);
            const OFString reason = UnsentReason(association_, sopClass, source.file, result);
            DCMQRDB_ERROR("Horos C-GET: cannot prepare instance " << sopInstance << ": " << reason);
            // Once for the instances of a request that are left for one reason.
            if (reason != unsentReason_) {
                unsentReason_ = reason;
                const auto& parameters = association_->params->DULparams;
                IsiXDCMTKListenerNotice([NSString stringWithFormat:@"DICOM listener: C-GET from %.64s (%.64s), not sent: %s",
                    parameters.callingAPTitle, parameters.callingPresentationAddress, reason.c_str()]);
            }
            return;
        }
        T_DIMSE_C_StoreRQ storeRequest = {};
        storeRequest.MessageID = association_->nextMsgID++;
        storeRequest.Priority = request->Priority;
        storeRequest.DataSetType = DIMSE_DATASET_PRESENT;
        OFStandard::strlcpy(storeRequest.AffectedSOPClassUID, sopClass, sizeof(storeRequest.AffectedSOPClassUID));
        OFStandard::strlcpy(storeRequest.AffectedSOPInstanceUID, sopInstance, sizeof(storeRequest.AffectedSOPInstanceUID));
        T_DIMSE_C_StoreRSP response = {};
        T_DIMSE_DetectedCancelParameters cancellation = {};
        DcmDataset* detail = NULL;
        result = DIMSE_storeUser(association_, source.presentationID, &storeRequest,
            source.datasetToSend ? NULL : path, source.datasetToSend, NULL, NULL,
            options_.blockMode_, options_.dimse_timeout_, &response, &detail, &cancellation);
        delete detail;

        if (result.good() && response.DimseStatus == STATUS_Success) ++completed_;
        else if (result.good() && DICOM_WARNING_STATUS(response.DimseStatus)) ++warnings_;
        else {
            failed(sopInstance);
            DCMQRDB_ERROR("Horos C-GET: store sub-operation failed: " << result.text() << ", status " << response.DimseStatus);
        }
        if (result.bad()) {
            // A failed DIMSE exchange may have left the association unusable.
            // Stop rather than consuming the remaining database results.
            DcmQueryRetrieveDatabaseStatus cleanup;
            database_.cancelMoveRequest(&cleanup);
            status.setStatus(STATUS_GET_Refused_OutOfResourcesSubOperations);
        }
        if (cancellation.cancelEncountered && cancellation.presId == presentationID_ &&
            cancellation.req.MessageIDBeingRespondedTo == request->MessageID)
            cancel(status);
    }

    IsiXDCMTKSCPDatabaseHandle& database_;
    const DcmQueryRetrieveOptions& options_;
    T_ASC_Association* association_;
    T_ASC_PresentationContextID presentationID_;
    id<IsiXDCMTKListenerHost> host_;
    unsigned short remaining_ = 0;
    NSUInteger completed_ = 0, failed_ = 0, warnings_ = 0;
    OFString failedUIDs_, unsentReason_;
};

void findCallback(void* data, OFBool cancelled, T_DIMSE_C_FindRQ* request, DcmDataset* identifiers,
                  int count, T_DIMSE_C_FindRSP* response, DcmDataset** responseIdentifiers, DcmDataset** detail)
{
    static_cast<DcmQueryRetrieveFindContext*>(data)->callbackHandler(
        cancelled || [NSThread currentThread].isCancelled || HorosDICOMGlobalAbortRequested(),
        request, identifiers, count, response, responseIdentifiers, detail);
}

struct MoveCallbackContext
{
    IsiXDCMTKMoveContext* move;
    IsiXDCMTKSCPDatabaseHandle* database;
};

void moveCallback(void* data, OFBool cancelled, T_DIMSE_C_MoveRQ* request, DcmDataset* identifiers,
                  int count, T_DIMSE_C_MoveRSP* response, DcmDataset** detail, DcmDataset** responseIdentifiers)
{
    auto* context = static_cast<MoveCallbackContext*>(data);
    // The destination the database's log names, given before the move asks it
    // for the instances.
    if (count == 1) context->database->setMoveDestination(request->MoveDestination);
    context->move->callbackHandler(
        cancelled || [NSThread currentThread].isCancelled || HorosDICOMGlobalAbortRequested(),
        request, identifiers, count, response, detail, responseIdentifiers);
    reportRetrieve(*context->database, context->move->completedCount(), context->move->failedCount(), response->DimseStatus);
}

// Refused: Not Authorized (0124H), with the comment the peer may show.
Uint16 NotAuthorized(DcmDataset** detail)
{
    *detail = new DcmDataset;
    (*detail)->putAndInsertString(DCM_ErrorComment, "This node does not answer that request from this address");
    return STATUS_MOVE_Refused_NotAuthorized;
}

IsiXDCMTKListenerCommand CommandOf(const T_DIMSE_Message* message)
{
    switch (message->CommandField) {
        case DIMSE_C_STORE_RQ: return IsiXDCMTKListenerCommandStore;
        case DIMSE_C_FIND_RQ: return IsiXDCMTKListenerCommandFind;
        case DIMSE_C_MOVE_RQ: return IsiXDCMTKListenerCommandMove;
        case DIMSE_C_GET_RQ: return IsiXDCMTKListenerCommandGet;
        default: return IsiXDCMTKListenerCommandEcho;
    }
}

// The request a message is, as the message of an association's end names it.
const char* RequestNameOf(const T_DIMSE_Message* message)
{
    switch (message->CommandField) {
        case DIMSE_C_ECHO_RQ: return "a C-ECHO-RQ";
        case DIMSE_C_STORE_RQ: return "a C-STORE-RQ";
        case DIMSE_C_FIND_RQ: return "a C-FIND-RQ";
        case DIMSE_C_MOVE_RQ: return "a C-MOVE-RQ";
        case DIMSE_C_GET_RQ: return "a C-GET-RQ";
        default: return "a command the listener does not serve";
    }
}

// Where an association is in its exchange, which the message of its end says.
// A peer that stops sending leaves one DCMTK condition whether it withheld the
// rest of a command, the identifier of a query or the data set of a C-STORE:
// only the phase tells them apart.
struct AssociationPhase
{
    enum Kind { Waiting, Command, Service, Ending };
    Kind kind;
    // In Service: the command of the message served and the name of its request.
    IsiXDCMTKListenerCommand command;
    const char* request;
    // In Waiting: the seconds without a command that close the association.
    int idleLimit;
};

// What the message of an association's end says after the DCMTK condition:
// the phase, and the time the listener waits for the peer. `starved` is the
// condition of a wait that ended with nothing received.
NSString* EndDetail(const AssociationPhase& phase, bool starved, int timeout)
{
    if (phase.kind == AssociationPhase::Waiting)
        return [NSString stringWithFormat:@": after %d s without a command", phase.idleLimit];
    NSString* serving = [NSString stringWithFormat:@"serving %s", phase.request ?: "a command"];
    if (starved) {
        // What the peer began and did not send the rest of.
        NSString* awaited = @"ending the association";
        if (phase.kind == AssociationPhase::Command) awaited = @"reading the rest of a command";
        else if (phase.kind == AssociationPhase::Service) {
            switch (phase.command) {
                case IsiXDCMTKListenerCommandStore:
                    awaited = [NSString stringWithFormat:@"reading the data set of %s", phase.request ?: "a C-STORE-RQ"];
                    break;
                case IsiXDCMTKListenerCommandFind:
                case IsiXDCMTKListenerCommandMove:
                case IsiXDCMTKListenerCommandGet:
                    awaited = [NSString stringWithFormat:@"reading the identifier of %s", phase.request ?: "a query"];
                    break;
                default:
                    awaited = serving;
                    break;
            }
        }
        return [NSString stringWithFormat:@": nothing received for %d s while %@", timeout, awaited];
    }
    NSString* doing = @"ending the association";
    if (phase.kind == AssociationPhase::Command) doing = @"reading a command";
    else if (phase.kind == AssociationPhase::Service) doing = serving;
    return [NSString stringWithFormat:@" while %@ (DIMSE timeout %d s)", doing, timeout];
}

class QueryRetrieveAssociation : public DcmThreadSCP
{
public:
    QueryRetrieveAssociation(T_ASC_Association* association, ListenerContext& listener)
        : association_(association), listener_(listener)
    {
        const DcmQueryRetrieveOptions& options = listener_.options;
        setRespondWithCalledAETitle(OFTrue);
        forceAssociationRefuse(options.refuse_);
        setACSETimeout(options.acse_timeout_);
        setDIMSEBlockingMode(options.blockMode_);
        setDIMSETimeout(options.dimse_timeout_);
        setProgressNotificationMode(OFFalse);
    }

protected:
    void notifyDIMSEError(const OFCondition& condition) override
    {
        DcmSCP::notifyDIMSEError(condition);
        if (cancelled()) return;
        [listener_.host associationEndedWithError:IsiXDCMTKErrorFromCondition(condition) message:endMessage(condition)];
    }

    NSString* endMessage(const OFCondition& condition) const
    {
        // Both AE titles, the peer's address as DCMTK gives it (a host name or
        // an IP address), the condition, and where the association was.
        const auto& parameters = association_->params->DULparams;
        return [NSString stringWithFormat:@"DICOM association from %.64s (%.64s) to %.64s ended: %04x:%04x %s%@",
            parameters.callingAPTitle, parameters.callingPresentationAddress, parameters.calledAPTitle,
            condition.module(), condition.code(), condition.text(),
            EndDetail(phase_, condition == DIMSE_NODATAAVAILABLE, listener_.options.dimse_timeout_)];
    }

    void notifyAssociationRequest(const T_ASC_Parameters& parameters, DcmSCPActionType& action) override
    {
        // The number of associations at once is limited where they are
        // accepted (receiveAssociation): the listener does not fork.
        if (listener_.options.rejectWhenNoImplementationClassUID_ && !parameters.theirImplementationClassUID[0])
            action = DCMSCP_ACTION_REFUSE_ASSOCIATION;
    }

    // Any called AE title is accepted, as Horos always did: some PACS send the
    // C-STORE sub-operations of a C-MOVE to another title than the move
    // destination, and the calling AE is not restricted either, so refusing
    // them protects nothing. The association answers with the title it was
    // called by (setRespondWithCalledAETitle); a difference is only logged.
    OFBool checkCalledAETitleAccepted(const OFString& calledAE) override
    {
        const auto& parameters = association_->params->DULparams;
        NSData* called = [NSData dataWithBytes:calledAE.c_str() length:calledAE.length()];
        if (![listener_.host isListenerAETitle:called])
            IsiXDCMTKListenerNotice([NSString stringWithFormat:
                @"DICOM listener: association from %.64s (%.64s) calls AE title \"%s\", not \"%s\"; accepted",
                parameters.callingAPTitle, parameters.callingPresentationAddress, calledAE.c_str(), listener_.aeTitle.c_str()]);
        return listener_.config.peerInAETitle(IsiXDCMTKListenerConfigurationAETitle, parameters.callingAPTitle,
                                              parameters.callingPresentationAddress);
    }

    OFCondition negotiateAssociation() override
    {
        const DcmQueryRetrieveOptions& options = listener_.options;
        OFCondition result = listener_.profiles.evaluateAssociationParameters(options.incomingProfile.c_str(), *association_);
        if (result.bad()) {
            DCMQRDB_ERROR("Horos listener: association profile failed: " << result.text());
            refuseAssociation(DCMSCP_INTERNAL_ERROR);
            return result;
        }
        std::vector<const char*> syntaxes;
        DcmXfer preferred(options.networkTransferSyntax_);
        if (preferred.isValid()) syntaxes.push_back(preferred.getXferID());
        if (options.networkTransferSyntax_ != EXS_LittleEndianImplicit) {
            syntaxes.push_back(UID_LittleEndianExplicitTransferSyntax);
            syntaxes.push_back(UID_BigEndianExplicitTransferSyntax);
            syntaxes.push_back(UID_LittleEndianImplicitTransferSyntax);
        }
        // Verification and the Study Root model's C-FIND, C-MOVE and C-GET.
        const char* services[] = {
            UID_VerificationSOPClass, UID_FINDStudyRootQueryRetrieveInformationModel,
            UID_MOVEStudyRootQueryRetrieveInformationModel, UID_GETStudyRootQueryRetrieveInformationModel,
        };
        result = ASC_acceptContextsWithPreferredTransferSyntaxes(association_->params, services,
            static_cast<int>(sizeof(services) / sizeof(services[0])), syntaxes.data(), static_cast<int>(syntaxes.size()));
        if (result.bad()) return result;

        const bool refuseStorage = !listener_.config.writableStorageArea(IsiXDCMTKListenerConfigurationAETitle);
        for (int index = 0; index < ASC_countPresentationContexts(association_->params); ++index) {
            T_ASC_PresentationContext context;
            if (ASC_getPresentationContext(association_->params, index, &context).bad() ||
                context.resultReason != ASC_P_ACCEPTANCE) continue;
            if (refuseStorage && dcmIsaStorageSOPClassUID(context.abstractSyntax) && context.acceptedRole != ASC_SC_ROLE_SCP)
                ASC_refusePresentationContext(association_->params, context.presentationContextID, ASC_P_USERREJECTION);
        }
        return EC_Normal;
    }

    bool cancelled() const
    {
        return Cancelled(listener_.processes);
    }

    void handleAssociation() override
    {
        // Poll before receiving commands so idle connections can be cancelled.
        // The actual DIMSE receive retains its configured command timeout.
        OFCondition result = EC_Normal;
        bool closedForIdling = false;
        auto idleSince = std::chrono::steady_clock::now();
        int idleTimeout = dcmConnectionTimeout.get() > 0 ? dcmConnectionTimeout.get() : 5;
        while (result.good() && !cancelled()) {
            // Between commands again: an association closed as idle does not
            // inherit the phase of the command it served before.
            phase_ = {AssociationPhase::Waiting, IsiXDCMTKListenerCommandEcho, NULL, idleTimeout};
            if (!ASC_dataWaiting(association_, 1)) {
                if (idleTimeout > 0 && std::chrono::duration_cast<std::chrono::seconds>(
                        std::chrono::steady_clock::now() - idleSince).count() >= idleTimeout) {
                    result = DIMSE_NODATAAVAILABLE;
                    closedForIdling = true;
                }
                continue;
            }
            T_DIMSE_Message message = {};
            T_ASC_PresentationContextID id = 0;
            phase_.kind = AssociationPhase::Command;
            result = receiveDIMSECommand(&id, &message, NULL);
            if (result.good()) {
                phase_ = {AssociationPhase::Service, CommandOf(&message), RequestNameOf(&message), 0};
                DcmPresentationContextInfo context;
                if (!getPresentationContextInfo(association_, id, context)) result = DIMSE_NOVALIDPRESENTATIONCONTEXTID;
                else result = handleIncomingCommand(&message, context);
                idleSince = std::chrono::steady_clock::now();
                idleTimeout = listener_.options.dimse_timeout_;
            }
        }
        // An association its sender did not release, aborted, timed out or
        // cancelled here, leaves its log entry "Incomplete".
        if (result != DUL_PEERREQUESTEDRELEASE && database_) [database_->database() associationEndedIncomplete];
        if (result == DUL_PEERREQUESTEDRELEASE) {
            notifyReleaseRequest();
            phase_.kind = AssociationPhase::Ending;
            result = ASC_acknowledgeRelease(association_);
            if (result.bad()) notifyDIMSEError(result);
        } else if (result == DUL_PEERABORTEDASSOCIATION) {
            notifyAbortRequest();
            phase_.kind = AssociationPhase::Ending;
            notifyDIMSEError(result);
        } else {
            // A peer that goes quiet between commands has lost nothing: as in
            // Horos, closing its association is not an error to show. A timeout
            // inside a message comes back from the receive with the same
            // condition, which the host tells from the other failures.
            if (closedForIdling) IsiXDCMTKListenerNotice([endMessage(result) stringByAppendingString:@" - closed as idle"]);
            else if (!cancelled()) notifyDIMSEError(result);
            ASC_closeTransportConnection(association_);
        }
        database_.reset();
    }

    OFCondition handleIncomingCommand(T_DIMSE_Message* message, const DcmPresentationContextInfo& context) override
    {
        if (message->CommandField == DIMSE_C_CANCEL_RQ) return EC_Normal; // Late cancellation.
        const IsiXDCMTKListenerCommand command = CommandOf(message);
        NSString* peer = [NSString stringWithUTF8String:association_->params->DULparams.callingPresentationAddress];
        const bool answered = [listener_.host answersCommand:command fromAddress:peer];
        if (answered)
            [listener_.host association:peer ?: @"" willServe:command secure:listener_.secureConnection ? YES : NO];
        const char* sopClass = NULL;
        switch (message->CommandField) {
            case DIMSE_C_ECHO_RQ: sopClass = message->msg.CEchoRQ.AffectedSOPClassUID; break;
            case DIMSE_C_STORE_RQ: sopClass = message->msg.CStoreRQ.AffectedSOPClassUID; break;
            case DIMSE_C_FIND_RQ: sopClass = message->msg.CFindRQ.AffectedSOPClassUID; break;
            case DIMSE_C_MOVE_RQ: sopClass = message->msg.CMoveRQ.AffectedSOPClassUID; break;
            case DIMSE_C_GET_RQ: sopClass = message->msg.CGetRQ.AffectedSOPClassUID; break;
            default: return DIMSE_BADCOMMANDTYPE;
        }
        if (context.abstractSyntax != sopClass) return DIMSE_BADMESSAGE;
        T_ASC_PresentationContext accepted;
        if (ASC_findAcceptedPresentationContext(association_->params, context.presentationContextID, &accepted).bad() ||
            accepted.acceptedRole == ASC_SC_ROLE_SCP)
            return DIMSE_NOVALIDPRESENTATIONCONTEXTID;
        if (!answered) return refuse(message, context.presentationContextID);

        if (!database_) {
            NSString* calling = [NSString stringWithUTF8String:association_->params->DULparams.callingAPTitle] ?: @"";
            database_.reset(new IsiXDCMTKSCPDatabaseHandle([listener_.host databaseForCallingAETitle:calling]));
        }
        OFCondition result = dispatch(message, context);
        if (!listener_.options.keepDBHandleDuringAssociation_) database_.reset();
        return result;
    }

private:
    // Refuses a C-FIND, C-MOVE or C-GET without opening the database: DCMTK's
    // provider reads the identifier that follows the command, and the first
    // response is the last.
    OFCondition refuse(T_DIMSE_Message* message, T_ASC_PresentationContextID presentation)
    {
        const DcmQueryRetrieveOptions& options = listener_.options;
        switch (message->CommandField) {
            case DIMSE_C_FIND_RQ:
                return DIMSE_findProvider(association_, presentation, &message->msg.CFindRQ,
                    [](void*, OFBool, T_DIMSE_C_FindRQ*, DcmDataset*, int, T_DIMSE_C_FindRSP* response, DcmDataset**, DcmDataset** detail) {
                        response->DimseStatus = NotAuthorized(detail);
                    }, NULL, options.blockMode_, options.dimse_timeout_);
            case DIMSE_C_MOVE_RQ:
                return DIMSE_moveProvider(association_, presentation, &message->msg.CMoveRQ,
                    [](void*, OFBool, T_DIMSE_C_MoveRQ*, DcmDataset*, int, T_DIMSE_C_MoveRSP* response, DcmDataset** detail, DcmDataset**) {
                        response->DimseStatus = NotAuthorized(detail);
                    }, NULL, options.blockMode_, options.dimse_timeout_);
            case DIMSE_C_GET_RQ:
                return DIMSE_getProvider(association_, presentation, &message->msg.CGetRQ,
                    [](void*, OFBool, T_DIMSE_C_GetRQ*, DcmDataset*, int, T_DIMSE_C_GetRSP* response, DcmDataset** detail, DcmDataset**) {
                        response->DimseStatus = NotAuthorized(detail);
                    }, NULL, options.blockMode_, options.dimse_timeout_);
            default:
                return DIMSE_BADCOMMANDTYPE;
        }
    }

    OFCondition dispatch(T_DIMSE_Message* message, const DcmPresentationContextInfo& context)
    {
        const DcmQueryRetrieveOptions& options = listener_.options;
        const auto presentation = context.presentationContextID;
        const char* calledAE = association_->params->DULparams.calledAPTitle;
        switch (message->CommandField) {
            case DIMSE_C_ECHO_RQ:
                return DcmSCP::handleIncomingCommand(message, context);
            case DIMSE_C_STORE_RQ:
                return IsiXDCMTKStoreSCP(association_, message->msg.CStoreRQ, presentation, *database_, options);
            case DIMSE_C_FIND_RQ: {
                DcmQueryRetrieveFindContext find(*database_, options, STATUS_Pending, listener_.config.getCharacterSetOptions());
                find.setOurAETitle(calledAE);
                return DIMSE_findProvider(association_, presentation, &message->msg.CFindRQ, findCallback, &find,
                                          options.blockMode_, options.dimse_timeout_);
            }
            case DIMSE_C_MOVE_RQ: {
                auto& request = message->msg.CMoveRQ;
                id<IsiXDCMTKListenerHost> host = listener_.host;
                IsiXDCMTKMoveContext move(*database_, options, &listener_.config, STATUS_Pending, association_,
                    request.MessageID, request.Priority, ^IsiXDCMTKMoveDestination *(NSString* aeTitle, NSString* peerAddress) {
                        return [host moveDestinationForAETitle:aeTitle peerAddress:peerAddress];
                    });
                move.setOurAETitle(calledAE);
                move.setDumpsDatasets(listener_.dumpsDatasets);
                id<IsiXDCMTKSCPDatabase> database = database_->database();
                if ([database respondsToSelector:@selector(moveContextsWithTransferSyntaxes:sopClasses:)])
                    move.setContextPlan(^NSArray<IsiXDCMTKPresentationContext *> *(NSArray<NSString *> *transferSyntaxes,
                                                                                   NSArray<NSString *> *sopClasses) {
                        return [database moveContextsWithTransferSyntaxes:transferSyntaxes sopClasses:sopClasses];
                    });
                MoveCallbackContext callback = {&move, database_.get()};
                return DIMSE_moveProvider(association_, presentation, &request, moveCallback, &callback,
                                          options.blockMode_, options.dimse_timeout_);
            }
            case DIMSE_C_GET_RQ: {
                GetContext get(*database_, options, association_, presentation, listener_.host);
                return DIMSE_getProvider(association_, presentation, &message->msg.CGetRQ, GetContext::callback, &get,
                                         options.blockMode_, options.dimse_timeout_);
            }
            default:
                return DIMSE_BADCOMMANDTYPE;
        }
    }

    T_ASC_Association* association_; // Borrowed; DcmThreadSCP owns it after run().
    ListenerContext& listener_;
    std::unique_ptr<IsiXDCMTKSCPDatabaseHandle> database_;
    // Read and written on the association's thread alone.
    AssociationPhase phase_ = {AssociationPhase::Waiting, IsiXDCMTKListenerCommandEcho, NULL, 0};
};

} // namespace

/// The thread of one association.
@interface IsiXDCMTKAssociationTask : NSObject
{
@public
    QueryRetrieveAssociation* worker;
    T_ASC_Association* association;
    ListenerContext* listener;
}
- (void)run;
@end

@implementation IsiXDCMTKAssociationTask
- (void)run
{
    ++IsiXDCMTKAssociationsInProgress;
    @autoreleasepool {
        @try {
            try { worker->run(association); }
            catch (const std::exception& error) { NSLog(@"DICOM association failed: %s", error.what()); }
            catch (...) { NSLog(@"DICOM association failed with a C++ exception"); }
        }
        @catch (NSException* exception) { NSLog(@"DICOM association failed: %@", IsiXDCMTKLoggedException(exception)); }
        @finally {
            // DcmThreadSCP owns the association after run, including refusal and errors.
            try { delete worker; }
            catch (...) { NSLog(@"DICOM association: its end threw a C++ exception"); }
            worker = NULL;
            @try { [listener->host associationDidEnd]; }
            @catch (NSException* exception) { NSLog(@"DICOM import scheduling failed: %@", IsiXDCMTKLoggedException(exception)); }
            listener->processes.removeThread([NSThread currentThread]);
            --listener->processes.active;
            --IsiXDCMTKAssociationsInProgress;
        }
    }
}
@end

static void IsiXDCMTKStartAssociationTask(QueryRetrieveAssociation* worker, T_ASC_Association* association,
                                          ListenerContext& listener)
{
    IsiXDCMTKAssociationTask* task = [[IsiXDCMTKAssociationTask alloc] init];
    task->worker = worker;
    task->association = association;
    task->listener = &listener;
    ++listener.processes.active;
    NSThread* thread = nil;
    @try {
        thread = [[NSThread alloc] initWithTarget:task selector:@selector(run) object:nil];
        listener.processes.addThread(thread);
        [listener.host startAssociationThread:thread
                                         peer:[NSString stringWithUTF8String:association->params->DULparams.callingPresentationAddress] ?: @""];
    }
    @catch (NSException* exception) {
        // Registering the thread can throw after it started. In that case the
        // worker still owns the association and its accounting.
        if (!thread.isExecuting && !thread.isFinished) {
            listener.processes.removeThread(thread);
            ASC_dropAssociation(association);
            ASC_destroyAssociation(&association);
            delete worker;
            --listener.processes.active;
        }
        @throw;
    }
}

// MARK: - The listener

// A connection waiting for its association request is one thread: past this
// many, new connections are closed at once.
static const unsigned IsiXDCMTKMaximumUnreadConnections = 64;

static void IsiXDCMTKReceiveAssociation(ListenerContext& listener, T_ASC_Network* network, int descriptor, const char* peer);

@implementation IsiXDCMTKListenerSettings
@end

@implementation IsiXDCMTKListener
{
    IsiXDCMTKListenerSettings *_settings;
    std::unique_ptr<ListenerContext> _listener;
    T_ASC_Network *_network;
    DcmTLSTransportLayer *_layer;
}

+ (NSInteger)associationsInProgress
{
    return IsiXDCMTKAssociationsInProgress.load();
}

+ (BOOL)dataDictionaryLoaded
{
    BOOL loaded = NO;
    IsiXDCMTKGuard(NULL, "DcmDataDictionary::isDictionaryLoaded", [&]() -> NSError * {
        loaded = dcmDataDict.isDictionaryLoaded() ? YES : NO;
        return nil;
    });
    return loaded;
}

- (instancetype)initWithSettings:(IsiXDCMTKListenerSettings *)settings host:(id<IsiXDCMTKListenerHost>)host
{
    if (!(self = [super init])) return nil;
    _settings = settings;
    if (!IsiXDCMTKGuard(NULL, "DcmQueryRetrieveOptions", [&]() -> NSError * {
        _listener.reset(new ListenerContext);
        _listener->host = host;
        _listener->secureConnection = settings.secureConnection ? OFTrue : OFFalse;
        _listener->aeTitle = settings.aeTitle.UTF8String ?: "";
        // Before the port opens: DCMTK starts its log at INFO, where its find
        // context prints the identifier of every C-FIND a peer sends, and the
        // listener does not wait for something else to lower it.
        _listener->dumpsDatasets = settings.dumpsDatasets ? OFTrue : OFFalse;
        IsiXDCMTKConfigureLog(settings.dumpsDatasets);
        DcmQueryRetrieveOptions& options = _listener->options;
        // One process, a thread per association, always: a process forked per
        // association could not run a Core Data context with a queue
        // (libdispatch is not safe after fork()).
        options.singleProcess_ = OFTrue;
        // No restriction on moves.
        options.restrictMoveToSameAE_ = OFFalse;
        options.restrictMoveToSameHost_ = OFFalse;
        options.restrictMoveToSameVendor_ = OFFalse;
        // Only the Study Root model.
        options.supportPatientRoot_ = OFFalse;
        options.supportPatientStudyOnly_ = OFFalse;
        options.networkTransferSyntax_ = DcmXfer(settings.preferredTransferSyntax.UTF8String ?: UID_LittleEndianExplicitTransferSyntax).getXfer();
        options.networkTransferSyntaxOut_ = EXS_LittleEndianExplicit;
        options.acse_timeout_ = settings.timeout;
        options.dimse_timeout_ = settings.timeout;
        options.blockMode_ = DIMSE_NONBLOCKING;
        options.bitPreserving_ = OFFalse;
        options.useMetaheader_ = OFTrue;
        options.writeTransferSyntax_ = EXS_Unknown;
        options.groupLength_ = EGL_withoutGL;
        options.maxAssociations_ = settings.maxAssociations;
        options.maxPDU_ = ASC_DEFAULTMAXPDU;
        dcmConnectionTimeout.set((Sint32)settings.connectionTimeout);
        dcmEnableUnknownVRGeneration.set(OFTrue);
        dcmEnableUnlimitedTextVRGeneration.set(OFTrue);
        return nil;
    })) return nil;
    return self;
}

- (void)dealloc
{
    [self close];
}

// DCMTK closes its socket after a bind that failed, and errno no longer holds
// the bind's error then (it read EBADF); the condition's text ends with that
// error's description, which names it.
static int IsiXDCMTKErrnoOfCondition(const OFCondition& condition, int fallback)
{
    const char* text = condition.text();
    int found = 0;
    size_t length = 0;
    for (int code = 1; code <= ELAST; ++code) {
        const char* description = strerror(code);
        const size_t size = description ? strlen(description) : 0;
        if (size > length && strstr(text, description)) {
            found = code;
            length = size;
        }
    }
    return found ? found : fallback;
}

- (BOOL)openNetwork:(NSError **)error
{
    int code = 0;
    BOOL opened = IsiXDCMTKGuard(error, "ASC_initializeNetwork", [&]() -> NSError * {
        dcmIncomingProtocolFamily.set(ASC_AF_UNSPEC);
        // No reverse DNS lookup of the calling host when an association
        // arrives: while name resolution was slow, no peer got an answer
        // within its timeout. The peer is named by its numeric address; the
        // AE table accepts ANY.
        dcmDisableGethostbyaddr.set(OFTrue);
        OFCondition condition;
        {
            // No listening socket is created while DCMTK is being handed an accepted one.
            std::lock_guard<std::mutex> lock(IsiXDCMTKAdoptedSocketMutex());
            condition = ASC_initializeNetwork(NET_ACCEPTORREQUESTOR, _settings.port, _listener->options.acse_timeout_,
                                              &_listener->options.net_);
            code = errno;
        }
        if (condition.bad()) {
            code = IsiXDCMTKErrnoOfCondition(condition, code);
            IsiXDCMTKListenerMessage("Error initialising network:");
            IsiXDCMTKDumpDIMSECondition(condition);
            NSMutableDictionary *info = [IsiXDCMTKErrorFromCondition(condition).userInfo mutableCopy];
            info[NSUnderlyingErrorKey] = [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:nil];
            info[IsiXDCMTKOperationKey] = @"ASC_initializeNetwork";
            return [NSError errorWithDomain:IsiXDCMTKErrorDomain
                                       code:(NSInteger)(((unsigned)condition.module() << 16) | condition.code())
                                   userInfo:info];
        }
        _network = _listener->options.net_;
#if defined(HAVE_SETUID) && defined(HAVE_GETUID)
        // Back to the real user, should the program ever run setuid root.
        setuid(getuid());
#endif
        return nil;
    });
    return opened;
}

static NSError *IsiXDCMTKTLSFailure(const char *operation, NSString *file, const OFCondition *condition)
{
    NSMutableDictionary *info = condition ? [IsiXDCMTKErrorFromCondition(*condition, nil, YES).userInfo mutableCopy]
                                          : [NSMutableDictionary dictionaryWithObject:@YES forKey:IsiXDCMTKSecureTransportKey];
    info[IsiXDCMTKOperationKey] = [NSString stringWithUTF8String:operation];
    if (!info[NSLocalizedDescriptionKey]) info[NSLocalizedDescriptionKey] = info[IsiXDCMTKOperationKey];
    if (file) info[IsiXDCMTKListenerFileKey] = file;
    const NSInteger code = condition ? (NSInteger)(((unsigned)condition->module() << 16) | condition->code())
                                     : IsiXDCMTKErrorCodeFailure;
    return [NSError errorWithDomain:IsiXDCMTKErrorDomain code:code userInfo:info];
}

// A TLS step asked for before the layer, or the network, it works on.
static NSError *IsiXDCMTKTLSOutOfOrder(const char *operation)
{
    const OFCondition illegal = EC_IllegalCall;
    return IsiXDCMTKTLSFailure(operation, nil, &illegal);
}

- (BOOL)createTLSLayer:(NSError **)error
{
    return IsiXDCMTKGuard(error, "DcmTLSTransportLayer", [&]() -> NSError * {
        _layer = new DcmTLSTransportLayer(NET_ACCEPTOR, _settings.seedFile.fileSystemRepresentation, OFTrue);
        return _layer ? nil : IsiXDCMTKTLSFailure("DcmTLSTransportLayer", nil, NULL);
    });
}

- (BOOL)addTrustedCertificateFiles:(NSArray<NSString *> *)files error:(NSError **)error
{
    return IsiXDCMTKGuard(error, "DcmTLSTransportLayer::addTrustedCertificateFile", [&]() -> NSError * {
        if (!_layer) return IsiXDCMTKTLSOutOfOrder("addTrustedCertificateFile");
        for (NSString *file in files) {
            OFCondition condition = _layer->addTrustedCertificateFile([file cStringUsingEncoding:NSUTF8StringEncoding],
                                                                      DCF_Filetype_PEM);
            if (condition.bad()) return IsiXDCMTKTLSFailure("addTrustedCertificateFile", file, &condition);
        }
        return nil;
    });
}

- (BOOL)setPrivateKeyFile:(NSString *)privateKeyFile certificateFile:(NSString *)certificateFile
                 password:(NSString *)password error:(NSError **)error
{
    return IsiXDCMTKGuard(error, "DcmTLSTransportLayer::setPrivateKeyFile", [&]() -> NSError * {
        if (!_layer) return IsiXDCMTKTLSOutOfOrder("setPrivateKeyFile");
        _layer->setPrivateKeyPasswd([password cStringUsingEncoding:NSUTF8StringEncoding]);
        OFCondition condition = _layer->setPrivateKeyFile([privateKeyFile cStringUsingEncoding:NSUTF8StringEncoding],
                                                          DCF_Filetype_PEM);
        if (condition.bad()) return IsiXDCMTKTLSFailure("setPrivateKeyFile", privateKeyFile, &condition);
        condition = _layer->setCertificateFile([certificateFile cStringUsingEncoding:NSUTF8StringEncoding],
                                               DCF_Filetype_PEM, TSP_Profile_BCP_195_RFC_8996);
        if (condition.bad()) return IsiXDCMTKTLSFailure("setCertificateFile", certificateFile, &condition);
        if (!_layer->checkPrivateKeyMatchesCertificate())
            return IsiXDCMTKTLSFailure("checkPrivateKeyMatchesCertificate", certificateFile, NULL);
        return nil;
    });
}

- (BOOL)setCipherSuites:(NSArray<NSString *> *)cipherSuites verification:(int)verification error:(NSError **)error
{
    return IsiXDCMTKGuard(error, "HorosConfigureTLSCipherSuites", [&]() -> NSError * {
        if (!_layer) return IsiXDCMTKTLSOutOfOrder("HorosConfigureTLSCipherSuites");
        OFCondition condition = HorosConfigureTLSCipherSuites(*_layer, cipherSuites);
        if (condition.bad()) return IsiXDCMTKTLSFailure("HorosConfigureTLSCipherSuites", nil, &condition);
        // 0 require, 1 verify, 2 ignore (TLSCertificateVerificationType); any
        // other value requires, never ignores.
        _layer->setCertificateVerification(verification == 2 ? DCV_ignoreCertificate :
                                           verification == 1 ? DCV_checkCertificate : DCV_requireCertificate);
        return nil;
    });
}

- (BOOL)attachTLSLayer:(NSError **)error
{
    return IsiXDCMTKGuard(error, "ASC_setTransportLayer", [&]() -> NSError * {
        if (!_layer || !_network) return IsiXDCMTKTLSOutOfOrder("ASC_setTransportLayer");
        OFCondition condition = ASC_setTransportLayer(_network, _layer, 0);
        if (condition.bad()) {
            IsiXDCMTKDumpDIMSECondition(condition);
            return IsiXDCMTKTLSFailure("ASC_setTransportLayer", nil, &condition);
        }
        return nil;
    });
}

- (BOOL)configure:(NSError **)error
{
    return IsiXDCMTKGuard(error, "DcmQueryRetrieveConfig::init", [&]() -> NSError * {
        DcmQueryRetrieveOptions& options = _listener->options;
        NSString *problem = IsiXDCMTKLoadListenerConfiguration(_listener->config, _settings.port,
            (unsigned long)options.maxPDU_, (int)options.maxAssociations_);
        if (problem) {
            NSMutableDictionary *info = [IsiXDCMTKFailure(problem).userInfo mutableCopy];
            info[IsiXDCMTKOperationKey] = @"DcmQueryRetrieveConfig::init";
            return [NSError errorWithDomain:IsiXDCMTKErrorDomain code:IsiXDCMTKErrorCodeFailure userInfo:info];
        }
        OFCondition condition = IsiXDCMTKConfigureIncomingAssociationProfile(_listener->profiles,
                                                                             options.networkTransferSyntax_);
        if (condition.bad()) {
            NSMutableDictionary *info = [IsiXDCMTKErrorFromCondition(condition,
                [NSString stringWithFormat:@"Unable to configure DICOM listener: %s", condition.text()]).userInfo mutableCopy];
            info[IsiXDCMTKOperationKey] = @"DcmAssociationConfiguration";
            return [NSError errorWithDomain:IsiXDCMTKErrorDomain
                                       code:(NSInteger)(((unsigned)condition.module() << 16) | condition.code())
                                   userInfo:info];
        }
        options.incomingProfile = IsiXDCMTKIncomingAssociationProfile;
        auto transport = std::make_unique<ListenerTransport>(_layer);
        condition = ASC_setTransportLayer(_network, transport.get(), 1);
        if (condition.bad()) return IsiXDCMTKErrorFromCondition(condition);
        transport.release(); // The network now owns the forwarding layer.
        return nil;
    });
}

// Takes a waiting connection and returns; its association request is read on
// a thread of its own.
- (void)acceptConnection
{
    T_ASC_Network *network = _network;
    ListenerContext *listener = _listener.get();
    if (!ASC_associationWaiting(network, 1)) return;

    // Only take the connection here. ASC_receiveAssociation also reads the
    // first PDU on its calling thread, for as long as the ACSE timeout: a peer
    // that connects and sends nothing kept every other peer, and a request to
    // stop the listener, waiting for it.
    struct sockaddr_storage from;
    socklen_t length = sizeof(from);
    int descriptor;
    do descriptor = accept(DUL_networkSocket(network->network), (struct sockaddr*)&from, &length);
    while (descriptor < 0 && errno == EINTR);
    if (descriptor < 0) return;

    char peer[NI_MAXHOST] = "unknown address";
    getnameinfo((struct sockaddr*)&from, length, peer, sizeof(peer), NULL, 0, NI_NUMERICHOST);
    if (listener->processes.stopping || listener->processes.receiving.load() >= IsiXDCMTKMaximumUnreadConnections) {
        if (!listener->processes.stopping)
            IsiXDCMTKListenerNotice([NSString stringWithFormat:
                @"DICOM listener: closed the connection from %s, %u others have not sent their association request yet",
                peer, listener->processes.receiving.load()]);
        close(descriptor);
        return;
    }
    ++listener->processes.receiving;
    const OFString address(peer);
    [NSThread detachNewThreadWithBlock:^{
        @try {
            try { IsiXDCMTKReceiveAssociation(*listener, network, descriptor, address.c_str()); }
            catch (...) { NSLog(@"***** C++ exception in %s", __PRETTY_FUNCTION__); }
        }
        @catch (NSException* exception) { NSLog(@"***** exception in %s: %@", __PRETTY_FUNCTION__, IsiXDCMTKLoggedException(exception)); }
        --listener->processes.receiving;
    }];
}

static void IsiXDCMTKReceiveAssociation(ListenerContext& listener, T_ASC_Network* network, int descriptor, const char* peer)
{
    const DcmQueryRetrieveOptions& options = listener.options;
    // A silent peer costs its own connection and this thread, nothing else.
    const int limit = options.acse_timeout_ > 0 ? options.acse_timeout_ : 30;
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(limit);
    bool readable = false;
    while (!readable && !listener.processes.stopping && std::chrono::steady_clock::now() < deadline) {
        struct pollfd waiting = {descriptor, POLLIN, 0};
        const int found = poll(&waiting, 1, 250);
        if (found > 0) readable = true;
        else if (found < 0 && errno != EINTR) break;
    }
    if (!readable) {
        if (!listener.processes.stopping)
            IsiXDCMTKListenerNotice([NSString stringWithFormat:
                @"DICOM listener: closed the connection from %s, which sent nothing in %d s", peer, limit]);
        close(descriptor);
        return;
    }

    T_ASC_Association* association = NULL;
    void *pdu = NULL;
    unsigned long pduSize = 0;
    OFCondition result;
    int watched = dup(descriptor);
    if (watched < 0) { close(descriptor); return; }
    try {
        AssociationDeadline bound(watched, deadline, listener.processes.stopping);
        watched = -1;
        AdoptedSocket handoff(descriptor);
        result = ASC_receiveAssociation(network, &association, options.maxPDU_, &pdu, &pduSize,
                                        listener.secureConnection, DUL_BLOCK, options.acse_timeout_);
    } catch (...) {
        if (watched >= 0) { close(watched); close(descriptor); }
        throw;
    }
    if (result.good()) result = HorosDIMSEValidateAssociationPDU(pdu, pduSize);
    free(pdu);
    if (result.bad()) {
        // Without an association DCMTK has already closed the socket.
        if (association) {
            ASC_dropAssociation(association);
            ASC_destroyAssociation(&association);
        }
        return;
    }
    QueryRetrieveAssociation* worker = new QueryRetrieveAssociation(association, listener);
    const NSUInteger maximum = listener.host.maximumConcurrentAssociations;
    std::lock_guard<std::mutex> lock(listener.processes.startMutex);
    if (listener.processes.active.load() >= maximum || listener.processes.stopping) {
        T_ASC_RejectParameters reject = {ASC_RESULT_REJECTEDTRANSIENT,
            ASC_SOURCE_SERVICEPROVIDER_PRESENTATION_RELATED, ASC_REASON_SP_PRES_LOCALLIMITEXCEEDED};
        ASC_rejectAssociation(association, &reject);
        ASC_dropAssociation(association);
        ASC_destroyAssociation(&association);
        delete worker;
        return;
    }
    IsiXDCMTKStartAssociationTask(worker, association, listener);
}

- (void)serveUntil:(BOOL (NS_NOESCAPE ^)(void))stop
{
    if (!_network || !_listener) return;
    while (!stop()) {
        @try {
            try { if (!stop()) [self acceptConnection]; }
            catch (...) { NSLog(@"***** C++ exception in %s", __PRETTY_FUNCTION__); }
        }
        @catch (NSException *exception) { NSLog(@"***** exception in %s: %@", __PRETTY_FUNCTION__, IsiXDCMTKLoggedException(exception)); }
    }
}

- (NSError *)close
{
    NSError *error = nil;
    IsiXDCMTKGuard(&error, "ASC_dropNetwork", [&]() -> NSError * {
        if (_listener) {
            // The associations end before the configuration they read is destroyed.
            _listener->processes.requestStop();
            while (_listener->processes.active.load() || _listener->processes.receiving.load())
                [NSThread sleepForTimeInterval:0.05];
        }
        NSError *failure = nil;
        if (_network) {
            OFCondition condition = ASC_dropNetwork(&_network);
            if (condition.bad()) {
                IsiXDCMTKListenerMessage("Error dropping network:");
                IsiXDCMTKDumpDIMSECondition(condition);
                failure = IsiXDCMTKErrorFromCondition(condition);
            }
            _network = NULL;
            if (_listener) _listener->options.net_ = NULL;
        }
        delete _layer;
        _layer = NULL;
        return failure;
    });
    return error;
}

@end
