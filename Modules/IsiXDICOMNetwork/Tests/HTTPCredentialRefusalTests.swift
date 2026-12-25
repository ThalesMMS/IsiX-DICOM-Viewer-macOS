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
import Testing
@testable import IsiXDICOMNetwork

@Suite struct HTTPCredentialRefusalTests {
    private func server(_ method: String) -> URLProtectionSpace {
        URLProtectionSpace(host: "pacs.example", port: 443, protocol: "https", realm: "wado", authenticationMethod: method)
    }

    @Test func aRefusedCredentialIsNotSentAgain() {
        for method in [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest,
                       NSURLAuthenticationMethodNTLM, NSURLAuthenticationMethodNegotiate] {
            #expect(HTTPCredentialRefusal.isFinal(server(method), carriesAuthorization: true))
        }
    }

    @Test func withoutACredentialTheSystemMaySignInByItself() {
        #expect(HTTPCredentialRefusal.isFinal(server(NSURLAuthenticationMethodHTTPBasic), carriesAuthorization: false))
        #expect(!HTTPCredentialRefusal.isFinal(server(NSURLAuthenticationMethodNegotiate), carriesAuthorization: false))
        #expect(!HTTPCredentialRefusal.isFinal(server(NSURLAuthenticationMethodNTLM), carriesAuthorization: false))
    }

    @Test func certificatesAndProxiesAreHandledAsBefore() {
        for method in [NSURLAuthenticationMethodServerTrust, NSURLAuthenticationMethodClientCertificate] {
            #expect(!HTTPCredentialRefusal.isFinal(server(method), carriesAuthorization: true))
        }
        let proxy = URLProtectionSpace(proxyHost: "proxy.example", port: 3128, type: NSURLProtectionSpaceHTTPProxy, realm: "proxy",
                                       authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
        #expect(!HTTPCredentialRefusal.isFinal(proxy, carriesAuthorization: true))
    }
}
