//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation

/// The refusal of a request's credential, taken for the answer it is.
///
/// Every request carries its node's credential in `Authorization`. A 401 with
/// a Basic, Digest, NTLM or Negotiate challenge makes URLSession ask its
/// delegate for another one, and the default answer sends the same request
/// again, its body included, with the header that was just refused: one wrong
/// password counts twice against an account's lockout, and a store uploads its
/// batch twice. Cancelling the challenge sends nothing more; the task then
/// ends cancelled, without the response, which is the one returned here.
public enum HTTPCredentialRefusal {
    /// Whether nothing is left to answer a challenge of the server with. The
    /// proxy's credential, the server's certificate and the client's are the
    /// system's and the node's to give. Without a credential in the request,
    /// the system may still sign in by itself with Negotiate or NTLM.
    static func isFinal(_ space: URLProtectionSpace, carriesAuthorization: Bool) -> Bool {
        guard !space.isProxy() else { return false }
        switch space.authenticationMethod {
        case NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest: return true
        case NSURLAuthenticationMethodNTLM, NSURLAuthenticationMethodNegotiate: return carriesAuthorization
        default: return false
        }
    }

    /// The answer of the server that `task` is to end with, its challenge
    /// cancelled; nil for a challenge handled as any other.
    public static func answer(to challenge: URLAuthenticationChallenge, of task: URLSessionTask) -> HTTPURLResponse? {
        let request = task.currentRequest ?? task.originalRequest
        guard isFinal(challenge.protectionSpace, carriesAuthorization: request?.value(forHTTPHeaderField: "Authorization") != nil) else { return nil }
        return challenge.failureResponse as? HTTPURLResponse
    }
}
