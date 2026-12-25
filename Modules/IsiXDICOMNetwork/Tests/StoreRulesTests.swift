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

/// The rules of a send and of the listener's move sub-operations. Their
/// comparison with the Objective-C++ they replaced, through DCMTK, is
/// tests/test-store-rules-equivalence.py.
struct StoreRulesTests {
    typealias UID = TransferSyntaxUID

    @Test func settingsNameTheirSyntaxAndQuality() {
        #expect(StoreSendSyntax.network(forSetting: 0) == StoreNetworkSyntax(transferSyntax: UID.explicitLittleEndian, quality: 90))
        #expect(StoreSendSyntax.network(forSetting: 3) == StoreNetworkSyntax(transferSyntax: UID.jpeg2000, quality: 2))
        #expect(StoreSendSyntax.network(forSetting: 8) == StoreNetworkSyntax(transferSyntax: UID.jpegExtended, quality: 70))
        #expect(StoreSendSyntax.network(forSetting: 99) == StoreSendSyntax.network(forSetting: 0))
        #expect(StoreSendSyntax.setting(forListenerTransferSyntax: UID.jpegBaseline) == 5)
        #expect(StoreSendSyntax.setting(forListenerTransferSyntax: "") == 0)
    }

    /// JPEG XL Lossless (SendJPEGXLLossless) is a choice of its own, lossless,
    /// that no default and no listener syntax lead to.
    @Test func jpegXLLosslessIsTheSeventeenthSetting() throws {
        #expect(StoreSendSyntax.network(forSetting: 17) == StoreNetworkSyntax(transferSyntax: UID.jpegXLLossless, quality: 0))
        #expect(StoreSendSyntax.network(forSetting: 18) == StoreSendSyntax.network(forSetting: 0))
        for syntax in [UID.jpegXLLossless, UID.jpegXLJPEGRecompression, UID.jpegXL] {
            #expect(StoreSendSyntax.setting(forListenerTransferSyntax: syntax) == 0)
        }
        let contexts = try StoragePresentationPlan.contexts(preferredTransferSyntax: UID.jpegXLLossless, required: ["1.2.3"],
                                                            optional: [], proposeOnlyRequired: true).get()
        #expect(contexts.map(\.transferSyntaxes) == [[UID.jpegXLLossless],
                                                     [UID.explicitLittleEndian, UID.explicitBigEndian, UID.implicitLittleEndian]])
    }

    @Test func eachClassHasAPreferredAndAFallbackContext() throws {
        let contexts = try StoragePresentationPlan.contexts(preferredTransferSyntax: UID.jpegLossless,
                                                            required: ["1.2.3", "1.2.3", "1.2.4"], optional: ["1.2.4", "1.2.5"]).get()
        #expect(contexts.map(\.abstractSyntax) == ["1.2.3", "1.2.3", "1.2.4", "1.2.4", "1.2.5", "1.2.5"])
        #expect(contexts.map(\.identifier) == [1, 3, 5, 7, 9, 11])
        #expect(contexts[0].transferSyntaxes == [UID.jpegLossless])
        #expect(contexts[1].transferSyntaxes == [UID.explicitLittleEndian, UID.explicitBigEndian, UID.implicitLittleEndian])
    }

    @Test func manyClassesCombineAndTooManyAreRefused() throws {
        let classes = (1...65).map { "1.2.826.0.1.3680043.8.498.\($0)" }
        let combined = try StoragePresentationPlan.contexts(preferredTransferSyntax: UID.explicitLittleEndian,
                                                            required: classes, optional: []).get()
        #expect(combined.count == 65 && combined.allSatisfy { $0.transferSyntaxes.count == 3 })
        let implicit = try StoragePresentationPlan.contexts(preferredTransferSyntax: UID.implicitLittleEndian,
                                                            required: classes, optional: []).get()
        #expect(implicit.allSatisfy { $0.transferSyntaxes == [UID.implicitLittleEndian] })
        let tooMany = (1...129).map { "1.2.826.0.1.3680043.8.498.\($0)" }
        #expect(StoragePresentationPlan.contexts(preferredTransferSyntax: UID.explicitLittleEndian, required: tooMany,
                                                 optional: []) == .failure(.tooManyRequiredContexts))
    }

    @Test func conversionFollowsTheAcceptedSyntax() {
        let native = TransferSyntaxTraits(native: true, encapsulated: false, pixelDataCompressed: false)
        let compressed = TransferSyntaxTraits(native: false, encapsulated: true, pixelDataCompressed: true)
        #expect(StoreConversion.of(fileSyntax: UID.explicitLittleEndian, file: native, accepted: native,
                                   networkSyntax: UID.explicitLittleEndian) == .none)
        #expect(StoreConversion.of(fileSyntax: UID.jpeg2000, file: compressed, accepted: native,
                                   networkSyntax: UID.explicitLittleEndian) == .decompress)
        #expect(StoreConversion.of(fileSyntax: UID.explicitLittleEndian, file: native, accepted: compressed,
                                   networkSyntax: UID.jpeg2000) == .compress(warns: false))
        #expect(StoreConversion.of(fileSyntax: UID.jpeg2000Lossless, file: compressed, accepted: compressed,
                                   networkSyntax: UID.jpeg2000) == .compress(warns: false))
        #expect(StoreConversion.of(fileSyntax: UID.jpegBaseline, file: compressed, accepted: compressed,
                                   networkSyntax: UID.jpeg2000) == .compress(warns: true))
        #expect(StoreConversion.of(fileSyntax: UID.jpeg2000, file: compressed, accepted: nil, networkSyntax: UID.jpeg2000) == .none)
    }

    /// JPEG XL and JPEG XL Lossless are a lossy and a lossless syntax of one
    /// family; JPEG XL JPEG Recompression holds a JPEG bitstream, which a send
    /// in JPEG XL Lossless decodes and codes again, and says so.
    @Test func jpegXLRecompressionWarnsOnlyAcrossFamilies() {
        let compressed = TransferSyntaxTraits(native: false, encapsulated: true, pixelDataCompressed: true)
        func conversion(_ file: String) -> StoreConversion {
            StoreConversion.of(fileSyntax: file, file: compressed, accepted: compressed, networkSyntax: UID.jpegXLLossless)
        }
        #expect(conversion(UID.jpegXLLossless) == .none)
        #expect(conversion(UID.jpegXL) == .compress(warns: false))
        #expect(conversion(UID.jpegXLJPEGRecompression) == .compress(warns: true))
        #expect(conversion(UID.jpeg2000Lossless) == .compress(warns: true))
        #expect(StoreConversion.of(fileSyntax: UID.jpegXLLossless, file: compressed, accepted: compressed,
                                   networkSyntax: UID.jpeg2000Lossless) == .compress(warns: true))
    }

    /// The pixels of a segmentation are segment numbers: a send in a lossy
    /// syntax takes it uncompressed, and the images beside it as it was set to.
    @Test func lossySendsLeaveSegmentNumbersAlone() {
        let binary = "1.2.840.10008.5.1.4.1.1.66.4", labelMap = "1.2.840.10008.5.1.4.1.1.66.7", ct = "1.2.840.10008.5.1.4.1.1.2"
        let uncompressed = StoreNetworkSyntax(transferSyntax: UID.explicitLittleEndian, quality: 0)
        // Every setting of the Send sheet and of Locations.
        for setting in 0...17 {
            let network = StoreSendSyntax.network(forSetting: setting)
            let lossy = [2, 3, 4, 6, 7, 8, 14, 15, 16].contains(setting)
            #expect(LossyCompressionRules.isLossy(transferSyntax: network.transferSyntax) == lossy)
            #expect(network.forFile(ofSOPClass: ct, in: UID.rleLossless) == network)
            for segmentation in [binary, labelMap] {
                #expect(network.forFile(ofSOPClass: segmentation, in: UID.rleLossless) == (lossy ? uncompressed : network))
                #expect(network.forFile(ofSOPClass: segmentation, in: network.transferSyntax) == network)
            }
        }
        #expect(!LossyCompressionRules.admitsLoss(sopClass: binary) && !LossyCompressionRules.admitsLoss(sopClass: labelMap))
        #expect(LossyCompressionRules.admitsLoss(sopClass: ct))

        // The label map in RLE is decompressed for the uncompressed context.
        let native = TransferSyntaxTraits(native: true, encapsulated: false, pixelDataCompressed: false)
        let compressed = TransferSyntaxTraits(native: false, encapsulated: true, pixelDataCompressed: true)
        let network = StoreSendSyntax.network(forSetting: 14).forFile(ofSOPClass: labelMap, in: UID.rleLossless)
        #expect(StoreConversion.of(fileSyntax: UID.rleLossless, file: compressed, accepted: native,
                                   networkSyntax: network.transferSyntax) == .decompress)
    }

    @Test func moveSubOperationsOfferJPEGUnlessTold() {
        #expect(MoveSubOperationSyntaxes.proposed(withoutJPEG: true).count == 5)
        #expect(MoveSubOperationSyntaxes.proposed(withoutJPEG: false).contains(UID.rleLossless))
    }

    @Test func aMoveProposesTheClassesOfItsInstancesBeforeTheList() {
        let syntaxes = MoveSubOperationSyntaxes.proposed(withoutJPEG: false)
        let labelMap = "1.2.840.10008.5.1.4.1.1.66.7", privateClass = "1.2.826.0.1.3680043.8.498.77", ct = "1.2.840.10008.5.1.4.1.1.2"
        let video = StoragePresentationPlan.Video(sopClass: "1.2.840.10008.5.1.4.1.1.77.1.1.1", transferSyntax: "1.2.840.10008.1.2.4.102")
        let list = [ct] + (0..<119).map { "1.2.3.\($0)" }
        let contexts = MoveSubOperationPlan.contexts(transferSyntaxes: syntaxes, required: [ct, labelMap, "", ct, "NOT A UID", privateClass, video.sopClass],
                                                     videos: [video, video], optional: list)
        #expect(contexts.prefix(5).map(\.abstractSyntax) == [ct, labelMap, privateClass, video.sopClass, video.sopClass])
        #expect(contexts.prefix(5).map(\.transferSyntaxes) == [syntaxes, syntaxes, syntaxes, syntaxes, [video.transferSyntax]])
        #expect(contexts.map(\.identifier) == (0..<contexts.count).map { 2 * $0 + 1 })
        #expect(contexts.count == 124)

        // A study of CT alone is offered what the list alone offered it.
        let plain = MoveSubOperationPlan.contexts(transferSyntaxes: syntaxes, required: [ct, ct], videos: [], optional: list)
        #expect(plain.map(\.abstractSyntax) == list && plain.allSatisfy { $0.transferSyntaxes == syntaxes })
    }

    @Test func aMoveNeverProposesMoreThanAnAssociationHolds() {
        let many = (0..<200).map { "1.2.4.\($0)" }
        let video = StoragePresentationPlan.Video(sopClass: many[0], transferSyntax: "1.2.840.10008.1.2.4.102")
        let full = MoveSubOperationPlan.contexts(transferSyntaxes: [UID.explicitLittleEndian], required: many, videos: [video], optional: ["1.2.5"])
        #expect(full.map(\.abstractSyntax) == Array(many.prefix(128)) && full.last?.identifier == 255)
        let withList = MoveSubOperationPlan.contexts(transferSyntaxes: [UID.explicitLittleEndian], required: [many[0]], videos: [video], optional: many)
        #expect(withList.count == 128 && withList[1].transferSyntaxes == [video.transferSyntax])
    }

    @Test func tlsSettingsAreReadOnlyWhenEnabled() {
        let off = TLSNodeSettings(extraParameters: ["TLSAuthenticated": NSNumber(value: true)])
        #expect(off == TLSNodeSettings())
        let on = TLSNodeSettings(extraParameters: [
            "TLSEnabled": NSNumber(value: true), "TLSAuthenticated": "YES", "TLSCertificateVerification": NSNumber(value: 1),
            "TLSCipherSuites": [["Supported": NSNumber(value: true), "Cipher": "A"], ["Supported": NSNumber(value: false), "Cipher": "B"]],
            "TLSUseDHParameterFileURL": NSNumber(value: true), "TLSDHParameterFileURL": "/dh.pem",
        ])
        #expect(on.enabled && on.authenticated && on.storedCertificateVerification == 1)
        #expect(on.cipherSuites == ["A"] && on.dhParameterFile == "/dh.pem")
    }

    @Test func aChoiceOfCipherSuitesIsReadAndSelectAllLeavesOutTheOneWithoutEncryption() {
        let saved: [[String: Any]] = [["Supported": "YES", "Cipher": "B"], ["Supported": NSNumber(value: false), "Cipher": "C"],
                                      ["Supported": NSNumber(value: true)], ["Supported": NSNumber(value: true), "Cipher": "A"]]
        #expect(TLSNodeSettings.markedCipherSuites(in: saved + ["D"] as [Any]) == ["B", "A"])
        #expect(TLSNodeSettings.markedCipherSuites(in: nil).isEmpty)
        #expect(TLSNodeSettings.selectAllMarks("TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256"))
        #expect(!TLSNodeSettings.selectAllMarks("TLS_RSA_WITH_NULL_SHA"))
    }
}
