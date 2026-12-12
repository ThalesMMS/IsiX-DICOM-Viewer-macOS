//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import DicomJPEGXLCodec
import Foundation

/// The codecs the application and its Decompress service register, the same in
/// both: those of IsiXDCMTKCodecs (JPEG with the colour model the Photometric
/// Interpretation decides, JPEG-LS, RLE and JPEG 2000), then JPEG XL through the
/// frame codec of DICOM-Swift. A codec that cannot be registered is logged and
/// leaves the others registered; registering twice is a no-op.
enum CodecRegistration {
    static func registerAll(logPrefix: String) {
        do {
            try IsiXDCMTKCodecs.registerCodecs()
        } catch {
            NSLog("%@ the DCMTK codecs could not be registered: %@", logPrefix, error.localizedDescription)
        }
        do {
            try JPEGXLCodecBridge.register()
        } catch {
            NSLog("%@ the JPEG XL codec could not be registered: %@", logPrefix, error.localizedDescription)
        }
    }
}

/// Gives DCMTK's JPEG XL codec (IsiXJPEGXLCodec.cpp) the frame codec of
/// DICOM-Swift, through the C function table of `IsiXDCMTKCodecs`.
/// CodecRegistration registers it right after the other codecs.
enum JPEGXLCodecBridge {
    /// Registers the JPEG XL decoder (.110, .111, .112) and the lossless
    /// encoder (.110). Registering twice is a no-op, as for the other codecs.
    static func register() throws {
        try IsiXDCMTKCodecs.registerJPEGXL(IsiXJPEGXLFunctions(
            decode: { codestream, length, syntax, rows, columns, bitsAllocated, bitsStored, samples, isSigned,
                      pixels, pixelsLength, jpeg, jpegLength, message, messageLength in
                let shape = DicomJPEGXLFrameCodec.FrameShape(rows: Int(rows), columns: Int(columns),
                                                             bitsAllocated: Int(bitsAllocated), bitsStored: Int(bitsStored),
                                                             samplesPerPixel: Int(samples), isSigned: isSigned != 0)
                return JPEGXLCodecBridge.decode(UnsafeRawBufferPointer(start: codestream, count: length), syntax: syntax,
                                                shape: shape, into: UnsafeMutableRawBufferPointer(start: pixels, count: pixelsLength),
                                                jpeg: jpeg, jpegLength: jpegLength,
                                                message: UnsafeMutableBufferPointer(start: message, count: messageLength))
            },
            encode: { pixels, length, rows, columns, bitsAllocated, bitsStored, samples, isSigned,
                      codestream, codestreamLength, message, messageLength in
                let shape = DicomJPEGXLFrameCodec.FrameShape(rows: Int(rows), columns: Int(columns),
                                                             bitsAllocated: Int(bitsAllocated), bitsStored: Int(bitsStored),
                                                             samplesPerPixel: Int(samples), isSigned: isSigned != 0)
                return JPEGXLCodecBridge.encode(UnsafeRawBufferPointer(start: pixels, count: length), shape: shape,
                                                codestream: codestream, codestreamLength: codestreamLength,
                                                message: UnsafeMutableBufferPointer(start: message, count: messageLength))
            },
            release: { buffer in free(buffer) }))
    }

    /// The status codes of the C table for a refusal.
    private static func status(_ failure: DicomJPEGXLFrameCodec.Failure) -> Int32 {
        switch failure.kind {
        // The codec calls these functions outside any Swift task, so a
        // cancellation can only come from the caller's thread being torn
        // down: the frame is left undecoded, as for an unsupported one.
        case .unsupported, .cancelled: return -1
        case .mismatch: return -2
        case .malformed: return -3
        }
    }

    /// Copies `text`, cut to fit and NUL-terminated, into the caller's buffer.
    private static func write(_ text: String, to message: UnsafeMutableBufferPointer<CChar>) {
        guard let base = message.baseAddress, message.count > 0 else { return }
        let bytes = text.utf8.prefix(message.count - 1)
        var index = 0
        for byte in bytes {
            base[index] = CChar(bitPattern: byte)
            index += 1
        }
        base[index] = 0
    }

    /// A buffer the codec gives back through `release`.
    private static func allocated(_ data: Data) -> UnsafeMutablePointer<UInt8>? {
        guard let buffer = malloc(max(data.count, 1))?.assumingMemoryBound(to: UInt8.self) else { return nil }
        data.copyBytes(to: buffer, count: data.count)
        return buffer
    }

    /// The fragment as `Data`, without copying it: the call returns before
    /// the codec frees it.
    private static func data(_ bytes: UnsafeRawBufferPointer) -> Data {
        guard let base = bytes.baseAddress, bytes.count > 0 else { return Data() }
        return Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: bytes.count, deallocator: .none)
    }

    private static func decode(_ codestream: UnsafeRawBufferPointer, syntax: Int32, shape: DicomJPEGXLFrameCodec.FrameShape,
                               into pixels: UnsafeMutableRawBufferPointer,
                               jpeg: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>, jpegLength: UnsafeMutablePointer<Int>,
                               message: UnsafeMutableBufferPointer<CChar>) -> Int32 {
        guard let codecSyntax = DicomJPEGXLFrameCodec.Syntax(rawValue: "1.2.840.10008.1.2.4.\(syntax)") else {
            write("JPEG XL: no transfer syntax 1.2.840.10008.1.2.4.\(syntax)", to: message)
            return -1
        }
        do {
            switch try DicomJPEGXLFrameCodec.decodeFrame(data(codestream), syntax: codecSyntax, shape: shape) {
            case .pixels(let frame):
                guard frame.count == pixels.count, let base = pixels.baseAddress else {
                    write("JPEG XL: \(frame.count) decoded bytes for a frame of \(pixels.count)", to: message)
                    return -2
                }
                frame.copyBytes(to: base.assumingMemoryBound(to: UInt8.self), count: frame.count)
                return 0
            case .jpeg(let stream):
                guard let buffer = allocated(stream) else {
                    write("JPEG XL: no memory for the reconstructed JPEG", to: message)
                    return -1
                }
                jpeg.pointee = buffer
                jpegLength.pointee = stream.count
                return 1
            }
        } catch {
            write(error.reason, to: message)
            return status(error)
        }
    }

    private static func encode(_ pixels: UnsafeRawBufferPointer, shape: DicomJPEGXLFrameCodec.FrameShape,
                               codestream: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>, codestreamLength: UnsafeMutablePointer<Int>,
                               message: UnsafeMutableBufferPointer<CChar>) -> Int32 {
        do {
            let coded = try DicomJPEGXLFrameCodec.encodeLosslessFrame(data(pixels), shape: shape)
            guard let buffer = allocated(coded) else {
                write("JPEG XL: no memory for the coded frame", to: message)
                return -1
            }
            codestream.pointee = buffer
            codestreamLength.pointee = coded.count
            return 0
        } catch {
            write(error.reason, to: message)
            return status(error)
        }
    }
}
