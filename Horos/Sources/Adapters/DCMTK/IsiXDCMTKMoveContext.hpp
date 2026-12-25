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
 *  Source File:      $Source: /cvsroot/osirix/osirix/Binaries/dcmtk-source/dcmqrdb/dcmqrcbm.h,v $
 *  CVS/RCS Revision: $Revision: 1.1 $
 *  Status:           $State: Exp $
 *
 *  CVS/RCS Log at end of file
 *
 */

// The move context of the listener's C-MOVE (IsiXDCMTKQueryRetrieveSCP.mm): the
// sub-association to the move destination and the C-STOREs on it, called by
// DCMTK's DIMSE_moveProvider for each response. Where the destination is and
// which transfer syntaxes to offer it come from the application through a
// lookup block. Part of the DCMTK adapter; only Objective-C++ files include
// this header.

#ifndef ISIX_DCMTK_MOVE_CONTEXT_HPP
#define ISIX_DCMTK_MOVE_CONTEXT_HPP

#ifndef __cplusplus
#error "IsiXDCMTKMoveContext.hpp is for Objective-C++ files"
#endif

#import "IsiXDCMTKMoveDestination.h"

#include "HorosDCMTKCompatibility.h"
#include <dcmtk/config/osconfig.h>    /* make sure OS specific configuration is included first */
#include <dcmtk/dcmnet/dimse.h>
#include <dcmtk/ofstd/oflist.h>

class DcmQueryRetrieveDatabaseHandle;
class DcmTLSTransportLayer;
class DcmQueryRetrieveOptions;
class DcmQueryRetrieveConfig;
class DcmQueryRetrieveDatabaseStatus;

/** this class maintains the context information that is passed to the
 *  callback function called by DIMSE_moveProvider.
 */
class IsiXDCMTKMoveContext
{
public:
    size_t completedCount() const { return nCompleted; }
    size_t failedCount() const { return nFailed; }
    /** constructor
     *  @param handle reference to database handle
     *  @param options options for the Q/R service
     *  @param cfg configuration for the Q/R service
     *  @param priorstatus prior DIMSE status
     *  @param assoc pointer to DIMSE association
     *  @param msgid DIMSE message ID
     *  @param pr DIMSE priority
     *  @param lookup finds the move destination of an AE title (copied)
     */
    IsiXDCMTKMoveContext(
      DcmQueryRetrieveDatabaseHandle& handle,
      const DcmQueryRetrieveOptions& options,
      const DcmQueryRetrieveConfig *cfg,
      DIC_US priorstatus,
      T_ASC_Association *assoc,
      DIC_US msgid,
      T_DIMSE_Priority pr,
      IsiXDCMTKMoveDestinationLookup lookup);

    ~IsiXDCMTKMoveContext();

    /** callback handler called by the DIMSE_storeProvider callback function.
     *  A C++ exception thrown on the way ends the move with
     *  STATUS_MOVE_Failed_UnableToProcess instead of reaching DCMTK.
     *  @param cancelled (in) flag indicating whether a C-CANCEL was received
     *  @param request original move request (in)
     *  @param requestIdentifiers original move request identifiers (in)
     *  @param responseCount move response count (in)
     *  @param response move response (out)
     *  @param stDetail status detail for move response (out)
     *  @param responseIdentifiers move response identifiers (out)
     */
    void callbackHandler(
	/* in */
	OFBool cancelled, T_DIMSE_C_MoveRQ *request,
	DcmDataset *requestIdentifiers, int responseCount,
	/* out */
	T_DIMSE_C_MoveRSP *response, DcmDataset **stDetail,
	DcmDataset **responseIdentifiers);

    /// check whether verbose mode is enabled
    OFBool isVerbose() const;

    /** set the AEtitle under which this application operates
     *  @param ae AEtitle, is copied into this object.
     */
    void setOurAETitle(const char *ae)
    {
      if (ae) ourAETitle = ae; else ourAETitle.clear();
    }

    /** set whether the datasets of the move are printed to the standard
     *  output: the identifier it was asked with, which holds the values of
     *  the keys a peer sent (a patient's name or ID, an accession number), the
     *  identifiers it answers and the status details. Off unless set; the
     *  progress lines follow the level of DCMTK's log, not this.
     *  @param dumps whether the listener was asked for the datasets
     */
    void setDumpsDatasets(OFBool dumps)
    {
      dumpsDatasets = dumps;
    }

    /** set what chooses the presentation contexts of the sub-association
     *  from the instances the move sends. Without it, DCMTK's long list of
     *  storage classes is offered, which leaves out many.
     *  @param plan asked once the database found the instances (copied)
     */
    void setContextPlan(IsiXDCMTKMoveContextPlan plan);

private:
    IsiXDCMTKMoveContext(const IsiXDCMTKMoveContext&) = delete;
    IsiXDCMTKMoveContext& operator=(const IsiXDCMTKMoveContext&) = delete;

    void handleCallback(
	OFBool cancelled, T_DIMSE_C_MoveRQ *request,
	DcmDataset *requestIdentifiers, int responseCount,
	T_DIMSE_C_MoveRSP *response, DcmDataset **stDetail,
	DcmDataset **responseIdentifiers);
    void addFailedUIDInstance(const char *sopInstance);
    OFCondition performMoveSubOp(DIC_UI sopClass, DIC_UI sopInstance, char *fname);
    OFCondition buildSubAssociation(T_DIMSE_C_MoveRQ *request);
    OFCondition closeSubAssociation();
    OFCondition openSecureNetwork(const char *host, int port);
    void closeSecureNetwork();
    void discardSecureDestination();
    void noteSecureFailure(const char *host, int port, const char *reason, const char *comment);
    void moveNextImage(DcmQueryRetrieveDatabaseStatus * dbStatus);
    void failAllSubOperations(DcmQueryRetrieveDatabaseStatus * dbStatus);
    void buildFailedInstanceList(DcmDataset ** rspIds);
    OFBool mapMoveDestination(
      const char *origPeer, const char *origAE,
      const char *dstAE, OFString& dstPeer, int *dstPort);
    OFCondition addAllStoragePresentationContexts(T_ASC_Parameters *params);

    /// reference to database handle
    DcmQueryRetrieveDatabaseHandle& dbHandle;

    /// reference to Q/R service options
    const DcmQueryRetrieveOptions& options_;

    /// prior DIMSE status
    DIC_US	priorStatus;

    /// pointer to original association on which the C-MOVE-RQ was received
    T_ASC_Association   *origAssoc;	/* association of requestor */

    /// pointer to sub-association for outgoing C-STORE-RQ
    T_ASC_Association   *subAssoc;	/* sub-association */

    /// pointer to Q/R configuration
    const DcmQueryRetrieveConfig *config;

    /// true if the association was started
    OFBool assocStarted;

    /// message id of request
    DIC_US origMsgId;

    /// title of requestor
    DIC_AE origAETitle;

    /// hostname of move requestor
    DIC_NODENAME origHostName;

    /// priority of move request
    T_DIMSE_Priority priority;

    /// our current title
    OFString ourAETitle;

    /// destination title for move
    DIC_AE dstAETitle;

    /// instance UIDs of failed store sub-ops
    char *failedUIDs;

    /// number of remaining sub-operations
    DIC_US nRemaining;

    /// number of completed sub-operations
    size_t nCompleted;

    /// number of failed sub-operations
    size_t nFailed;

    /// number of completed sub-operations that causes warnings
    size_t nWarning;

    /// finds the destination of an AE title (a copied block)
    void *destinationLookup;

    /// the destination, retained, when it asks for TLS and its settings were
    /// not read yet (an IsiXDCMTKMoveDestination); NULL otherwise
    void *secureDestination = NULL;

    /// the network of a sub-association over TLS, and its layer: the
    /// listener's has the certificate and the verification of a server
    T_ASC_Network *secureNetwork = NULL;
    DcmTLSTransportLayer *secureLayer = NULL;

    /// why the destination could not be reached over TLS, for the peer that asked
    OFString failureComment;

    /// chooses the presentation contexts (a copied block), or NULL
    void *contextPlan = NULL;

    /// the transfer syntaxes offered to the destination, from the lookup
    OFList<OFString> transferSyntaxes;

    /// whether the datasets of the move are printed to the standard output
    OFBool dumpsDatasets = OFFalse;
};

#endif

/*
 * CVS Log
 * $Log: dcmqrcbm.h,v $
 * Revision 1.1  2006/03/01 20:16:07  lpysher
 * Added dcmtkt ocvs not in xcode  and fixed bug with multiple monitors
 *
 * Revision 1.4  2005/12/20 11:21:30  meichel
 * Removed duplicate parameter
 *
 * Revision 1.3  2005/12/15 08:32:49  joergr
 * Fixed issue with initialization of array member variables, reported by egcs
 * on Solaris. Fixed missing/wrong initialization of member variables.
 *
 * Revision 1.2  2005/12/08 16:04:18  meichel
 * Changed include path schema for all DCMTK header files
 *
 * Revision 1.1  2005/03/30 13:34:50  meichel
 * Initial release of module dcmqrdb that will replace module imagectn.
 *   It provides a clear interface between the Q/R DICOM front-end and the
 *   database back-end. The imagectn code has been re-factored into a minimal
 *   class structure.
 *
 *
 */
