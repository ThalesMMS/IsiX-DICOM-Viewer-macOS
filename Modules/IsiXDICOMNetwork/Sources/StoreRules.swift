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

/// The transfer syntaxes the send and the move sub-operations name.
public enum TransferSyntaxUID {
    public static let implicitLittleEndian = "1.2.840.10008.1.2"
    public static let explicitLittleEndian = "1.2.840.10008.1.2.1"
    public static let deflatedExplicitLittleEndian = "1.2.840.10008.1.2.1.99"
    public static let explicitBigEndian = "1.2.840.10008.1.2.2"
    /// JPEG Baseline (Process 1).
    public static let jpegBaseline = "1.2.840.10008.1.2.4.50"
    /// JPEG Extended (Process 2 & 4).
    public static let jpegExtended = "1.2.840.10008.1.2.4.51"
    /// JPEG Lossless, Non-Hierarchical, First-Order Prediction (Process 14, selection value 1).
    public static let jpegLossless = "1.2.840.10008.1.2.4.70"
    public static let jpegLSLossless = "1.2.840.10008.1.2.4.80"
    public static let jpegLSLossy = "1.2.840.10008.1.2.4.81"
    public static let jpeg2000Lossless = "1.2.840.10008.1.2.4.90"
    public static let jpeg2000 = "1.2.840.10008.1.2.4.91"
    public static let jpegXLLossless = "1.2.840.10008.1.2.4.110"
    /// JPEG XL JPEG Recompression: a JPEG bitstream kept, losslessly, in JPEG XL.
    public static let jpegXLJPEGRecompression = "1.2.840.10008.1.2.4.111"
    public static let jpegXL = "1.2.840.10008.1.2.4.112"
    public static let rleLossless = "1.2.840.10008.1.2.5"

    /// Whether the syntax holds a video stream: MPEG-2, H.264 or HEVC, whole or
    /// in fragments (1.2.840.10008.1.2.4.100 to .108). The application has no
    /// codec for one, so such a file goes out as it is or not at all.
    public static func isVideo(_ uid: String) -> Bool {
        let family = "1.2.840.10008.1.2.4."
        guard uid.hasPrefix(family), let profile = Int(uid.dropFirst(family.count).prefix { $0 != "." }) else { return false }
        return (100...108).contains(profile)
    }
}

/// The transfer syntax a send proposes, and the image quality its encoder is
/// given (the DCM_CompressionQuality value for JPEG 2000 and JPEG-LS, 0
/// lossless; 0 for JPEG XL Lossless, whose encoder takes none; the JPEG
/// quality otherwise).
public struct StoreNetworkSyntax: Equatable, Sendable {
    public let transferSyntax: String
    public let quality: Int

    public init(transferSyntax: String, quality: Int) {
        self.transferSyntax = transferSyntax
        self.quality = quality
    }
}

/// Which files a lossy transfer syntax may be written for.
///
/// The pixels of some storage classes are not a picture to look at: in a
/// segmentation each value is a segment number (or a bit saying whether the
/// pixel belongs to one), in a parametric map and an RT Dose it is a computed
/// quantity. A loss no eye would see on a CT gives a label another structure,
/// or none. HorosDICOMRepresentation.h refuses the same classes to every
/// encoder of the application.
public enum LossyCompressionRules {
    /// The storage classes whose pixel values must arrive as they are.
    static let exactClasses: Set<String> = [
        "1.2.840.10008.5.1.4.1.1.66.4",  // Segmentation
        "1.2.840.10008.5.1.4.1.1.66.7",  // Label Map Segmentation
        "1.2.840.10008.5.1.4.1.1.30",  // Parametric Map
        "1.2.840.10008.5.1.4.1.1.481.2",  // RT Dose
    ]

    /// Whether the syntax may lose pixel values, of those a send can be set to.
    public static func isLossy(transferSyntax: String) -> Bool {
        typealias UID = TransferSyntaxUID
        return [UID.jpegBaseline, UID.jpegExtended, UID.jpegLSLossy, UID.jpeg2000, UID.jpegXL].contains(transferSyntax)
    }

    /// Whether files of the storage class `sopClass` may be compressed with loss.
    public static func admitsLoss(sopClass: String) -> Bool {
        !exactClasses.contains(sopClass)
    }
}

extension StoreNetworkSyntax {
    /// The syntax a file of `sopClass` held in `fileSyntax` is to go out in:
    /// the send's, or Explicit VR Little Endian, which the association offers
    /// each class next to a compressed one, when the send's would lose values
    /// the class must keep. A file already in the send's syntax loses nothing
    /// more and goes as it is.
    public func forFile(ofSOPClass sopClass: String, in fileSyntax: String) -> StoreNetworkSyntax {
        guard LossyCompressionRules.isLossy(transferSyntax: transferSyntax),
              !LossyCompressionRules.admitsLoss(sopClass: sopClass), fileSyntax != transferSyntax else { return self }
        return StoreNetworkSyntax(transferSyntax: TransferSyntaxUID.explicitLittleEndian, quality: 0)
    }
}

/// The transfer syntax settings of the Send sheet and of Locations
/// (TransferSyntaxCodes: SendExplicitLittleEndian = 0 … SendJPEGXLLossless = 17).
public enum StoreSendSyntax {
    /// What a send with the setting `code` proposes; an unknown code sends
    /// Explicit VR Little Endian.
    public static func network(forSetting code: Int) -> StoreNetworkSyntax {
        typealias UID = TransferSyntaxUID
        // The encoders' quality when the setting names none.
        let standard = 90
        switch code {
        case 1: return StoreNetworkSyntax(transferSyntax: UID.jpeg2000Lossless, quality: 0)
        case 2: return StoreNetworkSyntax(transferSyntax: UID.jpeg2000, quality: 1)
        case 3: return StoreNetworkSyntax(transferSyntax: UID.jpeg2000, quality: 2)
        case 4: return StoreNetworkSyntax(transferSyntax: UID.jpeg2000, quality: 3)
        case 13: return StoreNetworkSyntax(transferSyntax: UID.jpegLSLossless, quality: 0)
        case 14: return StoreNetworkSyntax(transferSyntax: UID.jpegLSLossy, quality: 1)
        case 15: return StoreNetworkSyntax(transferSyntax: UID.jpegLSLossy, quality: 2)
        case 16: return StoreNetworkSyntax(transferSyntax: UID.jpegLSLossy, quality: 3)
        case 5: return StoreNetworkSyntax(transferSyntax: UID.jpegLossless, quality: standard)
        case 6: return StoreNetworkSyntax(transferSyntax: UID.jpegExtended, quality: 90)
        case 7: return StoreNetworkSyntax(transferSyntax: UID.jpegExtended, quality: 80)
        case 8: return StoreNetworkSyntax(transferSyntax: UID.jpegExtended, quality: 70)
        case 9: return StoreNetworkSyntax(transferSyntax: UID.implicitLittleEndian, quality: standard)
        case 10: return StoreNetworkSyntax(transferSyntax: UID.rleLossless, quality: standard)
        case 11: return StoreNetworkSyntax(transferSyntax: UID.explicitBigEndian, quality: standard)
        case 12: return StoreNetworkSyntax(transferSyntax: UID.deflatedExplicitLittleEndian, quality: standard)
        case 17: return StoreNetworkSyntax(transferSyntax: UID.jpegXLLossless, quality: 0)
        default: return StoreNetworkSyntax(transferSyntax: UID.explicitLittleEndian, quality: standard)
        }
    }

    /// The send setting that matches the listener's preferred syntax for
    /// incoming images (`uid`, "" for one DCMTK does not name): what the
    /// Bonjour and remote-database sends to this application use.
    public static func setting(forListenerTransferSyntax uid: String) -> Int {
        typealias UID = TransferSyntaxUID
        switch uid {
        case UID.jpeg2000, UID.jpeg2000Lossless: return 1
        case UID.jpegLossless, UID.jpegBaseline, UID.jpegExtended: return 5
        case UID.rleLossless: return 10
        case UID.implicitLittleEndian: return 9
        case UID.jpegLSLossless, UID.jpegLSLossy: return 13
        default: return 0
        }
    }
}

/// One presentation context a send proposes: an odd identifier, a storage
/// SOP class and the transfer syntaxes offered for it, in order of preference.
public struct StoragePresentationContext: Equatable, Sendable {
    public let identifier: Int
    public let abstractSyntax: String
    public let transferSyntaxes: [String]

    public init(identifier: Int, abstractSyntax: String, transferSyntaxes: [String]) {
        self.identifier = identifier
        self.abstractSyntax = abstractSyntax
        self.transferSyntaxes = transferSyntaxes
    }
}

/// The presentation contexts a send asks the peer for.
///
/// Each SOP class is proposed in two presentation contexts: one with the
/// preferred transfer syntax, one with the fallbacks (the uncompressed
/// syntaxes other than it), unless the syntaxes are combined into one context.
/// Implicit VR Little Endian, which every application must accept, needs no
/// fallback. Some SCP implementations take the first transfer syntax they
/// support, so the order matters.
///
/// The SOP classes of the files being sent come first, each once: DCMTK's
/// short list of storage classes does not hold every one (Segmentation, for
/// one), and optional classes must not use the association's 128 contexts
/// before the batch is represented. More than 64 classes with fallbacks are
/// combined so that up to 128 fit; more than that is refused before the
/// association is asked for.
///
/// A video cannot be converted, so the syntax each one is held in is proposed
/// too, in a context of its own next to those of its class. These come before
/// the optional classes and never displace a class of the files.
public enum StoragePresentationPlan {
    public enum Failure: Error, Equatable, Sendable {
        /// The files hold more SOP classes than one association can propose.
        case tooManyRequiredContexts
        /// The identifiers ran past 255.
        case tooManyContexts
    }

    /// The SOP class of a video of the send and the syntax it is held in.
    public struct Video: Hashable, Sendable {
        public let sopClass: String
        public let transferSyntax: String

        public init(sopClass: String, transferSyntax: String) {
            self.sopClass = sopClass
            self.transferSyntax = transferSyntax
        }
    }

    /// The contexts for the files' SOP classes `required` (in the order of the
    /// files, repeats allowed), followed, unless `proposeOnlyRequired`, by the
    /// classes of `optional` that still fit, and by the syntaxes of `videos`
    /// (repeats allowed), which leave the optional classes that much less room.
    public static func contexts(preferredTransferSyntax preferred: String, required: [String], videos: [Video] = [], optional: [String],
                                proposeOnlyRequired: Bool = false,
                                combineTransferSyntaxes: Bool = false) -> Result<[StoragePresentationContext], Failure> {
        typealias UID = TransferSyntaxUID
        var fallback = [UID.explicitLittleEndian, UID.explicitBigEndian, UID.implicitLittleEndian].filter { $0 != preferred }
        if preferred == UID.implicitLittleEndian { fallback.removeAll() }
        var combined = [preferred]
        for syntax in fallback where !combined.contains(syntax) { combined.append(syntax) }

        var classes: [String] = []
        for sopClass in required where !classes.contains(sopClass) { classes.append(sopClass) }
        let combine = combineTransferSyntaxes || (!fallback.isEmpty && classes.count > 64)
        let maximum = (combine || fallback.isEmpty) ? 128 : 64
        if classes.count > maximum { return .failure(.tooManyRequiredContexts) }
        let contextsPerClass = 128 / maximum
        var ownSyntaxes: [Video] = []
        for video in videos where !ownSyntaxes.contains(video) && (classes.count * contextsPerClass + ownSyntaxes.count) < 128 {
            ownSyntaxes.append(video)
        }
        if !proposeOnlyRequired {
            let room = (128 - ownSyntaxes.count) / contextsPerClass
            for sopClass in optional where classes.count < room && !classes.contains(sopClass) { classes.append(sopClass) }
        }

        var contexts: [StoragePresentationContext] = []
        var identifier = 1  // only odd presentation context identifiers
        for sopClass in classes {
            if identifier > 255 { return .failure(.tooManyContexts) }
            if combine {
                contexts.append(StoragePresentationContext(identifier: identifier, abstractSyntax: sopClass, transferSyntaxes: combined))
                identifier += 2
            } else {
                contexts.append(StoragePresentationContext(identifier: identifier, abstractSyntax: sopClass, transferSyntaxes: [preferred]))
                identifier += 2
                if !fallback.isEmpty {
                    if identifier > 255 { return .failure(.tooManyContexts) }
                    contexts.append(StoragePresentationContext(identifier: identifier, abstractSyntax: sopClass, transferSyntaxes: fallback))
                    identifier += 2
                }
            }
        }
        for video in ownSyntaxes {
            contexts.append(StoragePresentationContext(identifier: identifier, abstractSyntax: video.sopClass, transferSyntaxes: [video.transferSyntax]))
            identifier += 2
        }
        return .success(contexts)
    }
}

/// How the pixel data of a transfer syntax is held.
public struct TransferSyntaxTraits: Equatable, Sendable {
    /// Not encapsulated: the pixel data is in the dataset as is (deflated or not).
    public let native: Bool
    public let encapsulated: Bool
    public let pixelDataCompressed: Bool

    public init(native: Bool, encapsulated: Bool, pixelDataCompressed: Bool) {
        self.native = native
        self.encapsulated = encapsulated
        self.pixelDataCompressed = pixelDataCompressed
    }
}

extension TransferSyntaxTraits {
    /// Whether a dataset held in `syntax`, whose traits these are, can go out on
    /// a context accepted in `contextSyntax`. DCMTK writes an uncompressed
    /// dataset in any uncompressed syntax and any other only in its own; asked
    /// for a context, it answers with one of the class even when none can carry
    /// the file, and then refuses the C-STORE before sending anything, with the
    /// condition of a connection that broke.
    public func canGoOut(heldIn syntax: String, onContextIn contextSyntax: String, traits context: TransferSyntaxTraits) -> Bool {
        (native && context.native) || syntax == contextSyntax
    }
}

/// What a file is turned into before it goes out in the accepted syntax.
public enum StoreConversion: Equatable, Sendable {
    /// Sent as it is.
    case none
    /// Compressed pixel data, an uncompressed syntax accepted: written in
    /// Explicit VR Little Endian.
    case decompress
    /// Written in the send's syntax. `warns` when a compressed file is
    /// compressed again in another family of syntaxes (the log says so).
    case compress(warns: Bool)

    /// The conversion of a file in `fileSyntax` for the send's syntax
    /// `networkSyntax`, given the syntax the peer accepted for it in the
    /// send's syntax (nil when it accepted none).
    ///
    /// A deflated send counts an uncompressed file as deflated, so that it
    /// looks for a context in Deflated Explicit VR Little Endian first; the
    /// caller passes the file's syntax and traits adjusted that way.
    public static func of(fileSyntax: String, file: TransferSyntaxTraits, accepted: TransferSyntaxTraits?,
                          networkSyntax: String) -> StoreConversion {
        typealias UID = TransferSyntaxUID
        guard let accepted else { return .none }
        if file.native && accepted.native { return .none }
        if file.encapsulated && file.pixelDataCompressed && accepted.native { return .decompress }
        if file.native && accepted.encapsulated && accepted.pixelDataCompressed { return .compress(warns: false) }
        if fileSyntax == networkSyntax { return .none }
        // A lossless and a lossy syntax of the same family are not worth a
        // word. JPEG XL JPEG Recompression stays out of JPEG XL's pair: it
        // keeps a JPEG bitstream, which a send in JPEG XL Lossless decodes and
        // codes again, as it does a JPEG Baseline file sent in JPEG Lossless.
        let sameFamily: Set<Set<String>> = [[UID.jpeg2000Lossless, UID.jpeg2000], [UID.jpegLSLossless, UID.jpegLSLossy],
                                            [UID.jpegXLLossless, UID.jpegXL]]
        return .compress(warns: !sameFamily.contains([fileSyntax, networkSyntax]))
    }
}

/// The transfer syntaxes the move sub-operations of the listener's C-MOVE
/// offer the destination, for every storage SOP class.
public enum MoveSubOperationSyntaxes {
    /// `withoutJPEG`: the DontSupportJPEGForCSMove preference.
    public static func proposed(withoutJPEG: Bool) -> [String] {
        typealias UID = TransferSyntaxUID
        let uncompressed = [UID.explicitLittleEndian, UID.explicitBigEndian, UID.implicitLittleEndian]
        if withoutJPEG { return uncompressed + [UID.jpeg2000, UID.jpeg2000Lossless] }
        return uncompressed + [UID.jpegLossless, UID.jpegBaseline, UID.jpegExtended, UID.jpeg2000, UID.jpeg2000Lossless, UID.rleLossless]
    }
}

/// The presentation contexts of the association a C-MOVE sends its instances
/// on, for the instances it is about to send.
///
/// DCMTK's long list of storage classes leaves out dozens of them to fit one
/// association, a Label Map Segmentation among them, and holds no private one:
/// proposed alone, an instance of such a class never reached the destination.
/// The classes of the instances come first, then the syntax each video is held
/// in, which nothing here can convert, in a context of its own next to that of
/// its class; the classes of the list take the contexts that remain.
public enum MoveSubOperationPlan {
    /// The most presentation contexts one association proposes: their
    /// identifiers are the odd numbers up to 255.
    public static let maximumContexts = 128

    /// The contexts for the classes `required` of the instances and the
    /// syntaxes of the `videos` among them (repeats allowed in both), each class
    /// offered in `transferSyntaxes`, followed by the classes of `optional` that
    /// still fit. An instance whose class finds no room fails alone, and so does
    /// one whose class is not a UID, for which a destination may refuse the
    /// whole association.
    public static func contexts(transferSyntaxes: [String], required: [String], videos: [StoragePresentationPlan.Video],
                                optional: [String]) -> [StoragePresentationContext] {
        var proposed = Set<String>()
        var offers: [(sopClass: String, transferSyntaxes: [String])] = []
        for sopClass in required where offers.count < maximumContexts && isUID(sopClass) && proposed.insert(sopClass).inserted {
            offers.append((sopClass, transferSyntaxes))
        }
        var ownSyntaxes = Set<StoragePresentationPlan.Video>()
        for video in videos where offers.count < maximumContexts && isUID(video.sopClass) && ownSyntaxes.insert(video).inserted {
            offers.append((video.sopClass, [video.transferSyntax]))
        }
        for sopClass in optional where offers.count < maximumContexts && proposed.insert(sopClass).inserted {
            offers.append((sopClass, transferSyntaxes))
        }
        return offers.enumerated().map { index, offer in
            StoragePresentationContext(identifier: 2 * index + 1, abstractSyntax: offer.sopClass, transferSyntaxes: offer.transferSyntaxes)
        }
    }

    private static func isUID(_ value: String) -> Bool {
        (1...64).contains(value.utf8.count) && value.utf8.allSatisfy { (0x30...0x39).contains($0) || $0 == 0x2E }
    }
}
