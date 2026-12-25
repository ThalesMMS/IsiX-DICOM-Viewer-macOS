//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

// The TLS settings of a node applied to the layer of an association asked of
// it: by the query nodes and the sends (IsiXDCMTKQueryRetrieveSCU.mm), and by
// the C-MOVE the listener serves (IsiXDCMTKMoveContext.mm). Included by files
// compiled with ARC and without it.

#pragma once

#ifndef __cplusplus
#error "IsiXDCMTKClientTLS.hpp is for the Objective-C++ files of the DCMTK adapters"
#endif

#import "IsiXDCMTKQueryRetrieveSCU.h"
#include "HorosTLSConfiguration.h"

/// Gives `layer` the trusted certificates, the identity, the cipher suites and
/// the verification of `parameters`, whose files it reads now: they are not
/// needed after. nil, or why the layer must not be used.
static inline NSString *IsiXDCMTKConfigureClientTLS(DcmTLSTransportLayer &layer, IsiXDCMTKAssociationParameters *parameters)
{
    if (parameters.certificateVerification == 0 || parameters.certificateVerification == 1) {
        for (NSString *file in parameters.trustedCertificateFiles)
            if (layer.addTrustedCertificateFile(file.fileSystemRepresentation, DCF_Filetype_PEM).bad())
                return [NSString stringWithFormat:@"Unable to load certificate file %@", file];
    }
    if (parameters.dhParameterFile && !layer.setTempDHParameters(parameters.dhParameterFile.UTF8String))
        return [NSString stringWithFormat:@"Unable to load temporary DH parameter file %@", parameters.dhParameterFile];
    if (parameters.privateKeyFile && parameters.certificateFile) {
        layer.setPrivateKeyPasswd(parameters.privateKeyPassword.UTF8String);
        if (layer.setPrivateKeyFile(parameters.privateKeyFile.UTF8String, DCF_Filetype_PEM).bad())
            return [NSString stringWithFormat:@"Unable to load private TLS key from %@", parameters.privateKeyFile];
        if (layer.setCertificateFile(parameters.certificateFile.UTF8String, DCF_Filetype_PEM, TSP_Profile_BCP_195_RFC_8996).bad())
            return [NSString stringWithFormat:@"Unable to load certificate from %@", parameters.certificateFile];
        if (!layer.checkPrivateKeyMatchesCertificate())
            return [NSString stringWithFormat:@"private key '%@' and certificate '%@' do not match",
                    parameters.privateKeyFile, parameters.certificateFile];
    }
    // The condition names the suite that was refused.
    const OFCondition condition = HorosConfigureTLSCipherSuites(layer, parameters.cipherSuites);
    if (condition.bad())
        return [NSString stringWithFormat:@"Unable to set selected cipher suites: %s", condition.text()];
    layer.setCertificateVerification(parameters.certificateVerification == 0 ? DCV_requireCertificate
                                     : parameters.certificateVerification == 1 ? DCV_checkCertificate : DCV_ignoreCertificate);
    return nil;
}
