#include "HorosDIMSEAssociation.h"
#include "HorosDICOMStoreSource.h"
/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, Êversion 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. ÊSee the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. ÊIf not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: Ê OsiriX
 ÊCopyright (c) OsiriX Team
 ÊAll rights reserved.
 ÊDistributed under GNU - LGPL
 Ê
 ÊSee http://www.osirix-viewer.com/copyright.html for details.
 Ê Ê This software is distributed WITHOUT ANY WARRANTY; without even
 Ê Ê the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 Ê Ê PURPOSE.
 ============================================================================*/
/*
 *
 *  Copyright (C) 1993-2005, OFFIS
 *
 *  This software and supporting documentation were developed by
 *
 *    Kuratorium OFFIS e.V.
 *    Healthcare Information and Communication Systems
 *    Escherweg 2
 *    D-26121 Oldenburg, Germany
 *
 *  THIS SOFTWARE IS MADE AVAILABLE,  AS IS,  AND OFFIS MAKES NO  WARRANTY
 *  REGARDING  THE  SOFTWARE,  ITS  PERFORMANCE,  ITS  MERCHANTABILITY  OR
 *  FITNESS FOR ANY PARTICULAR USE, FREEDOM FROM ANY COMPUTER DISEASES  OR
 *  ITS CONFORMITY TO ANY SPECIFICATION. THE ENTIRE RISK AS TO QUALITY AND
 *  PERFORMANCE OF THE SOFTWARE IS WITH THE USER.
 *
 *  Module:  dcmqrdb
 *
 *  Author:  Marco Eichelberg
 *
 *  Purpose: class IsiXDCMTKMoveContext
 *
 *  Last Update:      $Author: lpysher $
 *  Update Date:      $Date: 2006/03/01 20:16:07 $
 *  Source File:      $Source: /cvsroot/osirix/osirix/Binaries/dcmtk-source/dcmqrdb/dcmqrcbm.cc,v $
 *  CVS/RCS Revision: $Revision: 1.1 $
 *  Status:           $State: Exp $
 *
 *  CVS/RCS Log at end of file
 *
 */

// Part of the DCMTK adapter: the sub-association and C-STOREs of the
// listener's C-MOVE. The destination and the syntaxes it is offered come from
// the application's lookup block. Compiled without ARC, as the server that
// includes the header is.

#import <Foundation/Foundation.h>

#include "HorosDCMTKCompatibility.h"
#include <dcmtk/config/osconfig.h>    /* make sure OS specific configuration is included first */
#include "IsiXDCMTKMoveContext.hpp"
#import "IsiXDCMTKQueryRetrieveSCU.h"
#include "IsiXDCMTKClientTLS.hpp"
#include <Block.h>
#include <os/log.h>
#include <string>
#include <vector>

#include <dcmtk/dcmqrdb/dcmqrcnf.h>
#include <dcmtk/dcmdata/dcdeftag.h>
#include <dcmtk/dcmqrdb/dcmqropt.h>
#include <dcmtk/dcmnet/diutil.h>
#include <dcmtk/dcmdata/dcfilefo.h>
#include <dcmtk/dcmqrdb/dcmqrdbs.h>
#include <dcmtk/dcmqrdb/dcmqrdbi.h>

#include <dcmtk/ofstd/ofstring.h>
#include <dcmtk/dcmnet/dimse.h>
#include <dcmtk/dcmnet/diutil.h>
#include <dcmtk/dcmdata/dcdatset.h>
#include <dcmtk/dcmdata/dcmetinf.h>
#include <dcmtk/dcmdata/dcfilefo.h>
#include "HorosDCMTKCompatibility.h"
#include <dcmtk/dcmdata/dcuid.h>
#include <dcmtk/dcmdata/dcdict.h>
#include <dcmtk/dcmdata/dcdeftag.h>

#include <dcmtk/ofstd/ofconapp.h>
#include <dcmtk/dcmdata/dcuid.h>     /* for dcmtk version name */
#include <dcmtk/dcmnet/dicom.h>     /* for DICOM_APPLICATION_REQUESTOR */
#include <dcmtk/dcmdata/dcostrmz.h>  /* for dcmZlibCompressionLevel */
#include <dcmtk/dcmnet/dcasccfg.h>  /* for class DcmAssociationConfiguration */
#include <dcmtk/dcmnet/dcasccff.h>  /* for class DcmAssociationConfigurationFile */


#include <dcmtk/dcmjpeg/djdecode.h>  /* for dcmjpeg decoders */
#include <dcmtk/dcmjpeg/djencode.h>  /* for dcmjpeg encoders */
#include <dcmtk/dcmdata/dcrledrg.h>  /* for DcmRLEDecoderRegistration */
#include <dcmtk/dcmdata/dcrleerg.h>  /* for DcmRLEEncoderRegistration */
#include <dcmtk/dcmjpeg/djrploss.h>
#include <dcmtk/dcmjpeg/djrplol.h>
#include <dcmtk/dcmdata/dcpixel.h>
#include <dcmtk/dcmdata/dcrlerp.h>

BEGIN_EXTERN_C
#ifdef HAVE_FCNTL_H
#include <fcntl.h>       /* needed on Solaris for O_RDONLY */
#endif
END_EXTERN_C

static void HorosDumpDIMSECondition(OFCondition condition)
{
    OFString text;
    DimseCondition::dump(text, condition);
    ofConsole.lockCerr() << text << OFendl;
    ofConsole.unlockCerr();
}

// A line the log shows whole, beside the others of the listener
// (IsiXDCMTKQueryRetrieveSCP.mm): AE titles, addresses, conditions and
// settings, never a value of a dataset.
static void IsiXDCMTKListenerNotice(NSString *line)
{
    static os_log_t log = os_log_create("org.isix.DICOMListener", "Associations");
    os_log(log, "%{public}@", line);
}

@implementation IsiXDCMTKMoveDestination
{
    void (^_removeFiles)(void);
}

- (instancetype)initWithHost:(NSString *)host port:(int)port transferSyntaxes:(NSArray<NSString *> *)transferSyntaxes
{
    return [self initWithHost:host port:port transferSyntaxes:transferSyntaxes secureTransport:nil removeFiles:nil];
}

- (instancetype)initWithHost:(NSString *)host port:(int)port transferSyntaxes:(NSArray<NSString *> *)transferSyntaxes
             secureTransport:(IsiXDCMTKAssociationParameters *)secureTransport removeFiles:(void (^)(void))removeFiles
{
    if ((self = [super init])) {
        _host = [host copy];
        _port = port;
        _transferSyntaxes = [transferSyntaxes copy];
        _secureTransport = [secureTransport retain];
        _removeFiles = [removeFiles copy];
    }
    return self;
}

- (void)removeSecureTransportFiles
{
    void (^removeFiles)(void) = _removeFiles;
    _removeFiles = nil;
    if (removeFiles) removeFiles();
    [removeFiles release];
}

- (void)dealloc
{
    [_removeFiles release];
    [_secureTransport release];
    [_host release];
    [_transferSyntaxes release];
    [super dealloc];
}

@end

static void moveSubOpProgressCallback(void *callbackData, 
    T_DIMSE_StoreProgress *progress,
    T_DIMSE_C_StoreRQ * /*req*/)
{
  IsiXDCMTKMoveContext *context = OFstatic_cast(IsiXDCMTKMoveContext *, callbackData);
  if (context->isVerbose())
  {
    switch (progress->state)
    {
      case DIMSE_StoreBegin:
        printf("XMIT:");
        break;
      case DIMSE_StoreEnd:
        printf("\n");
        break;
      default:
        putchar('.');
        break;
    }
    fflush(stdout);
  }
}

IsiXDCMTKMoveContext::IsiXDCMTKMoveContext(
  DcmQueryRetrieveDatabaseHandle& handle,
  const DcmQueryRetrieveOptions& options,
  const DcmQueryRetrieveConfig *cfg,
  DIC_US priorstatus,
  T_ASC_Association *assoc,
  DIC_US msgid,
  T_DIMSE_Priority pr,
  IsiXDCMTKMoveDestinationLookup lookup)
: dbHandle(handle)
, options_(options)
, priorStatus(priorstatus)
, origAssoc(assoc)
, subAssoc(NULL)
, config(cfg)
, assocStarted(OFFalse)
, origMsgId(msgid)
, priority(pr)
, failedUIDs(NULL)
, nRemaining(0)
, nCompleted(0)
, nFailed(0)
, nWarning(0)
, destinationLookup(lookup ? (void *)Block_copy(lookup) : NULL)
{
    origAETitle[0] = '\0';
    origHostName[0] = '\0';
    dstAETitle[0] = '\0';
}

IsiXDCMTKMoveContext::~IsiXDCMTKMoveContext()
{
    if (destinationLookup) Block_release(destinationLookup);
    if (contextPlan) Block_release(contextPlan);
    // A move whose own association broke ends without its last callback.
    ASC_destroyAssociation(&subAssoc);
    closeSecureNetwork();
    discardSecureDestination();
    free(failedUIDs);
}

void IsiXDCMTKMoveContext::setContextPlan(IsiXDCMTKMoveContextPlan plan)
{
    void *copy = plan ? (void *)Block_copy(plan) : NULL;
    if (contextPlan) Block_release(contextPlan);
    contextPlan = copy;
}

OFBool IsiXDCMTKMoveContext::isVerbose() const 
{ 
  return DCM_dcmnetLogger.isEnabledFor(OFLogger::INFO_LOG_LEVEL) ? OFTrue : OFFalse; 
}

void IsiXDCMTKMoveContext::callbackHandler(
	/* in */
	OFBool cancelled,
	T_DIMSE_C_MoveRQ *request,
	DcmDataset *requestIdentifiers,
	int responseCount,
	/* out */
	T_DIMSE_C_MoveRSP *response,
	 DcmDataset **stDetail,
	DcmDataset **responseIdentifiers)
{
    // DIMSE_moveProvider is DCMTK's C code: no C++ exception may reach it.
    try {
        handleCallback(cancelled, request, requestIdentifiers, responseCount, response, stDetail, responseIdentifiers);
    } catch (const std::exception &exception) {
        HorosDIMSEError("moveSCP: C-MOVE ended on a C++ exception: %s", exception.what());
        closeSubAssociation();
        response->DimseStatus = STATUS_MOVE_Failed_UnableToProcess;
    } catch (...) {
        HorosDIMSEError("moveSCP: C-MOVE ended on a C++ exception");
        closeSubAssociation();
        response->DimseStatus = STATUS_MOVE_Failed_UnableToProcess;
    }
}

void IsiXDCMTKMoveContext::handleCallback(
	OFBool cancelled,
	T_DIMSE_C_MoveRQ *request,
	DcmDataset *requestIdentifiers,
	int responseCount,
	T_DIMSE_C_MoveRSP *response,
	 DcmDataset **stDetail,
	DcmDataset **responseIdentifiers)
{
    OFCondition cond = EC_Normal;
    OFCondition dbcond = EC_Normal;
    DcmQueryRetrieveDatabaseStatus dbStatus(priorStatus);
    
    if (responseCount == 1) {
        /* start the database search */
	if (dumpsDatasets) {
	    printf("Move SCP Request Identifiers:\n");
	    requestIdentifiers->print(COUT);
        }
		
        dbcond = dbHandle.startMoveRequest(
	    request->AffectedSOPClassUID, requestIdentifiers, &dbStatus);
        if (dbcond.bad()) {
	    HorosDIMSEError("moveSCP: Database: startMoveRequest Failed (%s):",
		DU_cmoveStatusString(dbStatus.status()));
        }

        if (dbStatus.status() == STATUS_Pending) {
            /* If we are going to be performing sub-operations, build
             * a new association to the move destination.
             */
	    cond = buildSubAssociation(request);
	    if (cond == QR_EC_InvalidPeer) {
	        dbStatus.setStatus(STATUS_MOVE_Failed_MoveDestinationUnknown);
	    } else if (cond.bad()) {
	        /* failed to build association, must fail move */
		failAllSubOperations(&dbStatus);
	    }
        }
    }
    
    /* only cancel if we have pending status */
    if (cancelled && dbStatus.status() == STATUS_Pending) {
	dbHandle.cancelMoveRequest(&dbStatus);
    }

    if (dbStatus.status() == STATUS_Pending) {
        moveNextImage(&dbStatus);
    }

    if (dbStatus.status() != STATUS_Pending) {
	/*
	 * Tear down sub-association (if it exists).
	 */
	closeSubAssociation();

	/*
	 * Need to adjust the final status if any sub-operations failed or
	 * had warnings 
	 */
	if (dbStatus.status() == STATUS_Success && (nFailed > 0 || nWarning > 0)) {
	    dbStatus.setStatus(STATUS_MOVE_Warning_SubOperationsCompleteOneOrMoreFailures);
	}
        /*
         * if all the sub-operations failed then we need to generate a failed or refused status.
         * cf. DICOM part 4, C.4.2.3.1
         * we choose to generate a "Refused - Out of Resources - Unable to perform suboperations" status.
         */
        if (dbStatus.status() == STATUS_MOVE_Warning_SubOperationsCompleteOneOrMoreFailures &&
            (nFailed > 0) && ((nCompleted + nWarning) == 0)) {
	    dbStatus.setStatus(STATUS_MOVE_Refused_OutOfResourcesSubOperations);
	}
    }
    
    if (dbStatus.status() != STATUS_Success && 
        dbStatus.status() != STATUS_Pending) {
	/* 
	 * May only include response identifiers if not Success 
	 * and not Pending 
	 */
	buildFailedInstanceList(responseIdentifiers);
    }

    /* set response status */
    response->DimseStatus = dbStatus.status();
    response->NumberOfRemainingSubOperations = nRemaining;
    response->NumberOfCompletedSubOperations = MIN(nCompleted, UINT16_MAX);
    response->NumberOfFailedSubOperations = MIN(nFailed, UINT16_MAX);
    response->NumberOfWarningSubOperations = MIN(nWarning, UINT16_MAX);
    *stDetail = dbStatus.extractStatusDetail();
    if (!*stDetail && !failureComment.empty() && dbStatus.status() != STATUS_Success && dbStatus.status() != STATUS_Pending) {
	*stDetail = new DcmDataset;
	(*stDetail)->putAndInsertString(DCM_ErrorComment, failureComment.c_str());
    }

    if (DCM_dcmnetLogger.isEnabledFor(OFLogger::INFO_LOG_LEVEL)) {
        printf("Move SCP Response %d [status: %s]\n", responseCount,
	    DU_cmoveStatusString(dbStatus.status()));
    }
    if (DCM_dcmnetLogger.isEnabledFor(OFLogger::INFO_LOG_LEVEL)) {
        DIMSE_printCMoveRSP(stdout, response);
    }
    if (dumpsDatasets) {
        if (DICOM_PENDING_STATUS(dbStatus.status()) && (*responseIdentifiers != NULL)) {
            printf("Move SCP Response Identifiers:\n");
            (*responseIdentifiers)->print(COUT);
        }
        if (*stDetail) {
            printf("Status detail:\n");
            (*stDetail)->print(COUT);
        }
    }    
}

void IsiXDCMTKMoveContext::addFailedUIDInstance(const char *sopInstance)
{
    if (!sopInstance || !sopInstance[0]) return;

    if (failedUIDs == NULL) {
	if ((failedUIDs = (char*)malloc(DIC_UI_LEN+1)) == NULL) {
	    HorosDIMSEError("malloc failure: addFailedUIDInstance");
	    return;
	}
	strcpy(failedUIDs, sopInstance);
    } else {
	char *grown = (char*)realloc(failedUIDs, strlen(failedUIDs) + strlen(sopInstance) + 2);
	if (!grown) {
	    HorosDIMSEError("realloc failure: addFailedUIDInstance");
	    return;
	}
	failedUIDs = grown;
	/* tag sopInstance onto end of old with '\' between */
	strcat(failedUIDs, "\\");
	strcat(failedUIDs, sopInstance);
    }
}

OFCondition IsiXDCMTKMoveContext::performMoveSubOp(DIC_UI sopClass, DIC_UI sopInstance, char *fname)
{
    OFCondition cond = EC_Normal;
    T_DIMSE_C_StoreRQ req;
    T_DIMSE_C_StoreRSP rsp;
    DIC_US msgId;
    T_ASC_PresentationContextID presId;
    DcmDataset *stDetail = NULL;

    HorosDICOMStoreSource source(fname);
    cond = source.prepare(subAssoc, sopClass, fname, false);
    if (cond.bad())
    {
        ++nFailed;
        addFailedUIDInstance(sopInstance);
        // No DIMSE exchange started. The association remains usable.
        return EC_Normal;
    }
    msgId = subAssoc->nextMsgID++;
    presId = source.presentationID;

    req.MessageID = msgId;
    strcpy(req.AffectedSOPClassUID, sopClass);
    strcpy(req.AffectedSOPInstanceUID, sopInstance);
    req.DataSetType = DIMSE_DATASET_PRESENT;
    req.Priority = priority;
    req.opts = (O_STORE_MOVEORIGINATORAETITLE | O_STORE_MOVEORIGINATORID);
    strcpy(req.MoveOriginatorApplicationEntityTitle, origAETitle);
    req.MoveOriginatorID = origMsgId;

    if (DCM_dcmnetLogger.isEnabledFor(OFLogger::INFO_LOG_LEVEL)) {
	printf("Store SCU RQ: MsgID %d, (%s)\n", 
	    msgId, dcmSOPClassUIDToModality(sopClass));
    }

    cond = DIMSE_storeUser(subAssoc, presId, &req,
        source.datasetToSend ? NULL : fname, source.datasetToSend, moveSubOpProgressCallback, this, 
	options_.blockMode_, options_.dimse_timeout_, 
	&rsp, &stDetail);
	

	
    if (cond.good()) {
        if (DCM_dcmnetLogger.isEnabledFor(OFLogger::INFO_LOG_LEVEL)) {
	    printf("Move SCP: Received Store SCU RSP [Status=%s]\n",
	        DU_cstoreStatusString(rsp.DimseStatus));
        }
	if (rsp.DimseStatus == STATUS_Success) {
	    /* everything ok */
	    nCompleted++;
	} else if ((rsp.DimseStatus & 0xf000) == 0xb000) {
	    /* a warning status message */
	    nWarning++;
	    HorosDIMSEError("Move SCP: Store Waring: Response Status: %s", 
		DU_cstoreStatusString(rsp.DimseStatus));
	} else {
	    nFailed++;
	    addFailedUIDInstance(sopInstance);
	    /* print a status message */
	    HorosDIMSEError("Move SCP: Store Failed: Response Status: %s", 
		DU_cstoreStatusString(rsp.DimseStatus));
	}
    } else {
	nFailed++;
	addFailedUIDInstance(sopInstance);
	HorosDIMSEError("Move SCP: storeSCU: Store Request Failed:");
	HorosDumpDIMSECondition(cond);
    }
    if (stDetail != NULL) {
        if (dumpsDatasets) {
	    printf("  Status Detail:\n");
	    stDetail->print(COUT);
	}
        delete stDetail;
    }
    return cond;
}

OFCondition IsiXDCMTKMoveContext::buildSubAssociation(T_DIMSE_C_MoveRQ *request)
{
    OFCondition cond = EC_Normal;
    OFString dstHostName;
    int dstPortNumber;
    DIC_NODENAME localHostName;
    T_ASC_Parameters *params;

    strcpy(dstAETitle, request->MoveDestination);

    /*
     * We must map the destination AE Title into a host name and port
     * address.  Further, we must make sure that the RSNA'93 demonstration
     * rules are observed regarding move destinations. 
     */

    DIC_AE aeTitle;
    aeTitle[0] = '\0';
    ASC_getAPTitles(origAssoc->params, origAETitle, sizeof(origAETitle), aeTitle, sizeof(aeTitle), NULL, 0);
    ourAETitle = aeTitle;

    ASC_getPresentationAddresses(origAssoc->params, origHostName, sizeof(origHostName), NULL, 0);
	
    if (!mapMoveDestination(origHostName, origAETitle, request->MoveDestination, dstHostName, &dstPortNumber))
	{
		return QR_EC_InvalidPeer;
    }

    // Over TLS or not at all: a node of Locations with TLS is never sent
    // images on a connection without it.
    const bool secure = secureDestination != NULL;
    if (secure)
	{
		cond = openSecureNetwork(dstHostName.c_str(), dstPortNumber);
		if (cond.bad()) return cond;
    }

    if (cond.good())
	{
		cond = ASC_createAssociationParameters(&params, ASC_DEFAULTMAXPDU, options_.acse_timeout_);
		if (cond.bad())
		{
			HorosDIMSEError("moveSCP: Cannot create Association-params for sub-ops:");
			HorosDumpDIMSECondition(cond);
		}
    }
	
    if (cond.good())
	{
		gethostname(localHostName, sizeof(localHostName) - 1);
		cond = HorosDIMSESetPeerAddress(params, localHostName, dstHostName.c_str(), dstPortNumber);
        if (cond.bad()) { ASC_destroyAssociationParameters(&params); return cond; }
		ASC_setAPTitles(params, ourAETitle.c_str(), dstAETitle,NULL);
		ASC_setTransportLayerType(params, secure ? OFTrue : OFFalse);
	
		cond = addAllStoragePresentationContexts(params);
		if (cond.bad())
		{
			HorosDumpDIMSECondition(cond);
			ASC_destroyAssociationParameters(&params);
			return cond;
		}
		if (DCM_dcmnetLogger.isEnabledFor(OFLogger::DEBUG_LOG_LEVEL))
		{
			printf("Request Parameters:\n");
			OFString parametersText;
			COUT << ASC_dumpParameters(parametersText, params, ASC_ASSOC_RQ) << OFendl;
		}
    }
	
    if (cond.good()) {
	/* create association */
	if (DCM_dcmnetLogger.isEnabledFor(OFLogger::INFO_LOG_LEVEL))
	    printf("Requesting Sub-Association\n");
	cond = HorosDIMSERequestAssociation(secure ? secureNetwork : options_.net_, params,
				      &subAssoc);
	if (cond.bad()) {
	    // A rejection comes over the TLS connection, which is then not at fault.
	    if (secure) noteSecureFailure(dstHostName.c_str(), dstPortNumber, cond.text(), cond == DUL_ASSOCIATIONREJECTED
	        ? "The move destination rejected the association" : "TLS connection to the move destination failed");
	    if (cond == DUL_ASSOCIATIONREJECTED) {
			T_ASC_RejectParameters rej;

			ASC_getRejectParameters(params, &rej);
			HorosDIMSEError("moveSCP: Sub-Association Rejected");
			OFString rejectionText;
			fprintf(stderr, "%s\n", ASC_printRejectParameters(rejectionText, &rej).c_str());
			fprintf(stderr, "\n");
	    } else {
			HorosDIMSEError("moveSCP: Sub-Association Request Failed:");
			HorosDumpDIMSECondition(cond);
		
	    }
	}
    }

    if (cond.good()) {
	assocStarted = OFTrue;
    }    
    return cond;
}

OFCondition IsiXDCMTKMoveContext::closeSubAssociation()
{
    OFCondition cond = EC_Normal;

    if (subAssoc != NULL) {
	/* release association */
	if (DCM_dcmnetLogger.isEnabledFor(OFLogger::INFO_LOG_LEVEL))
	    printf("Releasing Sub-Association\n");
	cond = ASC_releaseAssociation(subAssoc);
	if (cond.bad()) {
	    HorosDIMSEError("moveSCP: Sub-Association Release Failed:");
	    HorosDumpDIMSECondition(cond);
	}
	cond = ASC_dropAssociation(subAssoc);
	if (cond.bad()) {
	    HorosDIMSEError("moveSCP: Sub-Association Drop Failed:");
	    HorosDumpDIMSECondition(cond);
	}
	cond = ASC_destroyAssociation(&subAssoc);
	if (cond.bad()) {
	    HorosDIMSEError("moveSCP: Sub-Association Destroy Failed:");
	    HorosDumpDIMSECondition(cond);
	}

    }

    if (assocStarted) {
	assocStarted = OFFalse;
    }
    closeSecureNetwork();

    return cond;
}

OFCondition IsiXDCMTKMoveContext::openSecureNetwork(const char *host, int port)
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    IsiXDCMTKAssociationParameters *settings = ((IsiXDCMTKMoveDestination *)secureDestination).secureTransport;
    std::string reason;
    OFCondition cond = ASC_initializeNetwork(NET_REQUESTOR, 0, options_.acse_timeout_, &secureNetwork);
    if (cond.good())
    {
        secureLayer = new DcmTLSTransportLayer(NET_REQUESTOR, settings.seedFile.fileSystemRepresentation, OFTrue);
        if (NSString *refused = IsiXDCMTKConfigureClientTLS(*secureLayer, settings))
        {
            reason = refused.UTF8String;
            cond = makeDcmnetCondition(DULC_TLSERROR, OF_error, reason.c_str());
        }
        else cond = ASC_setTransportLayer(secureNetwork, secureLayer, 0);
    }
    // The layer holds what it read of the files: the key is on the disk no longer than that.
    discardSecureDestination();
    [pool release];
    if (cond.bad())
    {
        if (reason.empty()) reason = cond.text();
        noteSecureFailure(host, port, reason.c_str(), "TLS to the move destination could not be set up");
        closeSecureNetwork();
    }
    return cond;
}

void IsiXDCMTKMoveContext::closeSecureNetwork()
{
    if (secureNetwork) ASC_dropNetwork(&secureNetwork);
    delete secureLayer;
    secureLayer = NULL;
}

void IsiXDCMTKMoveContext::discardSecureDestination()
{
    IsiXDCMTKMoveDestination *destination = (IsiXDCMTKMoveDestination *)secureDestination;
    secureDestination = NULL;
    [destination removeSecureTransportFiles];
    [destination release];
}

// `reason` for whoever administers this Mac, `comment` (64 characters at most)
// for the peer that asked.
void IsiXDCMTKMoveContext::noteSecureFailure(const char *host, int port, const char *reason, const char *comment)
{
    HorosDIMSEError("moveSCP: destination %s (%s:%d) not reached over TLS: %s", dstAETitle, host, port, reason);
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    IsiXDCMTKListenerNotice([NSString stringWithFormat:@"DICOM listener: C-MOVE destination %s (%s:%d) not reached over TLS, nothing sent: %s",
        dstAETitle, host, port, reason]);
    [pool release];
    failureComment = comment;
}

void IsiXDCMTKMoveContext::moveNextImage(DcmQueryRetrieveDatabaseStatus* status)
{
    DIC_UI sopClass = {}, sopInstance = {};
    char path[MAXPATHLEN + 1] = {};
    OFCondition result = dbHandle.nextMoveResponse(sopClass, sizeof(sopClass), sopInstance, sizeof(sopInstance),
        path, sizeof(path), &nRemaining, status);
    if (result.bad())
    {
        status->setStatus(STATUS_MOVE_Refused_OutOfResourcesSubOperations);
        return;
    }
    if (status->status() != STATUS_Pending) return;
    if (!path[0]) {
        ++nFailed;
        addFailedUIDInstance(sopInstance);
        return;
    }
    result = performMoveSubOp(sopClass, sopInstance, path);
    if (result.bad() && result != DIMSE_NOVALIDPRESENTATIONCONTEXTID && result != EC_CannotChangeRepresentation)
    {
        DcmQueryRetrieveDatabaseStatus cleanup;
        dbHandle.cancelMoveRequest(&cleanup);
        status->setStatus(STATUS_MOVE_Refused_OutOfResourcesSubOperations);
    }
}

void IsiXDCMTKMoveContext::failAllSubOperations(DcmQueryRetrieveDatabaseStatus * dbStatus)
{
    OFCondition dbcond = EC_Normal;
    DIC_UI subImgSOPClass;	/* sub-operation image SOP Class */
    DIC_UI subImgSOPInstance;	/* sub-operation image SOP Instance */
    char subImgFileName[MAXPATHLEN + 1];	/* sub-operation image file */

    /* clear out strings */
    bzero(subImgFileName, sizeof(subImgFileName));
    bzero(subImgSOPClass, sizeof(subImgSOPClass));
    bzero(subImgSOPInstance, sizeof(subImgSOPInstance));

    while (dbStatus->status() == STATUS_Pending) {
        /* get DB response */
        dbcond = dbHandle.nextMoveResponse(
	    subImgSOPClass, sizeof(subImgSOPClass), subImgSOPInstance, sizeof(subImgSOPInstance), subImgFileName, sizeof(subImgFileName),
	    &nRemaining, dbStatus);
        if (dbcond.bad()) {
	    HorosDIMSEError("moveSCP: Database: nextMoveResponse Failed (%s):",
	        DU_cmoveStatusString(dbStatus->status()));
            dbStatus->setStatus(STATUS_MOVE_Failed_UnableToProcess);
            return;
        }

	if (dbStatus->status() == STATUS_Pending) {
	    nFailed++;
	    addFailedUIDInstance(subImgSOPInstance);
	}
    }
    dbStatus->setStatus(STATUS_MOVE_Warning_SubOperationsCompleteOneOrMoreFailures);    
}

void IsiXDCMTKMoveContext::buildFailedInstanceList(DcmDataset ** rspIds)
{
    OFBool ok;

    if (failedUIDs != NULL) {
	*rspIds = new DcmDataset();
	ok = DU_putStringDOElement(*rspIds, DCM_FailedSOPInstanceUIDList,
	    failedUIDs);
	if (!ok) {
	    HorosDIMSEError("moveSCP: failed to build DCM_FailedSOPInstanceUIDList");
	}
	free(failedUIDs);
	failedUIDs = NULL;
    }
}

OFBool IsiXDCMTKMoveContext::mapMoveDestination(
  const char *origPeer, const char *origAE,
  const char *dstAE, OFString& dstPeer, int *dstPort)
{
    // The application finds the node of Locations with that title (or, failing
    // that, that name), and the transfer syntaxes to offer it. The numeric
    // address of the peer that asked chooses among nodes that share the title.
    if (!destinationLookup) return OFFalse;
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *moveDestination = [NSString stringWithCString:dstAE encoding:NSISOLatin1StringEncoding];
    NSString *peer = origPeer && origPeer[0] ? [NSString stringWithCString:origPeer encoding:NSISOLatin1StringEncoding] : nil;
    IsiXDCMTKMoveDestination *destination =
        moveDestination ? ((IsiXDCMTKMoveDestinationLookup)destinationLookup)(moveDestination, peer) : nil;
    // Kept until its TLS settings are read, or the move ends without that.
    if (destination.secureTransport)
    {
        discardSecureDestination();
        secureDestination = (void *)[destination retain];
    }
    const char *host = [destination.host cStringUsingEncoding:NSISOLatin1StringEncoding];
    OFBool found = destination != nil && host != NULL;
    if (found)
    {
        *dstPort = destination.port;
        dstPeer = host;
        transferSyntaxes.clear();
        for (NSString *syntax in destination.transferSyntaxes)
            transferSyntaxes.push_back(syntax.UTF8String);
    }
    [pool release];
    return found;
}

OFCondition IsiXDCMTKMoveContext::addAllStoragePresentationContexts(T_ASC_Parameters *params)
{
    OFCondition cond = EC_Normal;

    // The contexts the application chooses from the instances it is about to
    // send: the long list below leaves out many storage classes, the private
    // ones among them, and no syntax of an image fits a video.
    if (contextPlan)
    {
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        NSMutableArray<NSString *> *offered = [NSMutableArray array], *listed = [NSMutableArray array];
        for (OFListIterator(OFString) syntax = transferSyntaxes.begin(); syntax != transferSyntaxes.end(); ++syntax)
            [offered addObject:[NSString stringWithUTF8String:syntax->c_str()]];
        for (int i=0; i<numberOfDcmLongSCUStorageSOPClassUIDs; i++)
            if (dcmLongSCUStorageSOPClassUIDs[i]) [listed addObject:[NSString stringWithUTF8String:dcmLongSCUStorageSOPClassUIDs[i]]];
        NSArray<IsiXDCMTKPresentationContext *> *planned = ((IsiXDCMTKMoveContextPlan)contextPlan)(offered, listed);
        for (IsiXDCMTKPresentationContext *context in planned)
        {
            std::vector<const char *> syntaxes;
            for (NSString *syntax in context.transferSyntaxes) syntaxes.push_back(syntax.UTF8String);
            cond = ASC_addPresentationContext(params, context.identifier, context.abstractSyntax.UTF8String,
                syntaxes.data(), (int)syntaxes.size());
            if (cond.bad()) break;
        }
        const bool chosen = planned.count > 0;
        [pool release];
        if (chosen) return cond;
    }

    int i;
    int pid = 1;

    // The syntaxes the application chose for the destination, the same for
    // every storage SOP class.
    std::vector<const char *> syntaxes;
    for (OFListIterator(OFString) syntax = transferSyntaxes.begin(); syntax != transferSyntaxes.end(); ++syntax)
        syntaxes.push_back(syntax->c_str());

    for (i=0; i<numberOfDcmLongSCUStorageSOPClassUIDs && cond.good(); i++) {
	cond = ASC_addPresentationContext(
	    params, pid, dcmLongSCUStorageSOPClassUIDs[i],
	    syntaxes.data(), (int)syntaxes.size());
	pid += 2;	/* only odd presentation context id's */
    }
    return cond;
}


/*
 * CVS Log
 * $Log: dcmqrcbm.cc,v $
 * Revision 1.1  2006/03/01 20:16:07  lpysher
 * Added dcmtkt ocvs not in xcode  and fixed bug with multiple monitors
 *
 * Revision 1.9  2005/12/20 11:21:30  meichel
 * Removed duplicate parameter
 *
 * Revision 1.8  2005/12/08 15:47:06  meichel
 * Changed include path schema for all DCMTK header files
 *
 * Revision 1.7  2005/11/29 10:54:52  meichel
 * Added minimal support for compressed transfer syntaxes to dcmqrscp.
 *   No on-the-fly decompression is performed, but compressed images can
 *   be stored and retrieved.
 *
 * Revision 1.6  2005/11/17 13:44:40  meichel
 * Added command line options for DIMSE and ACSE timeouts
 *
 * Revision 1.5  2005/10/25 08:56:18  meichel
 * Updated list of UIDs and added support for new transfer syntaxes
 *   and storage SOP classes.
 *
 * Revision 1.4  2005/08/30 08:37:52  meichel
 * Fixed syntax error reported by Visual Studio 2003
 *
 * Revision 1.3  2005/06/16 08:02:43  meichel
 * Added system include files needed on Solaris
 *
 * Revision 1.2  2005/04/04 14:39:54  meichel
 * Fixed warning on Win32 platform
 *
 * Revision 1.1  2005/03/30 13:34:53  meichel
 * Initial release of module dcmqrdb that will replace module imagectn.
 *   It provides a clear interface between the Q/R DICOM front-end and the
 *   database back-end. The imagectn code has been re-factored into a minimal
 *   class structure.
 *
 *
 */
