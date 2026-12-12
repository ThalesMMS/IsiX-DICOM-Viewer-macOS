//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

// The codecs DCMTK decodes and encodes pixel data with in the application:
// JPEG, JPEG-LS, RLE and JPEG 2000, and JPEG XL, whose frames a library
// outside DCMTK decodes and encodes through the functions it registers. The
// Decompress service registers the same ones through this adapter. Objective-C
// and C types only, for the bridging headers.

#import <Foundation/Foundation.h>
#import "IsiXDCMTKError.h"

NS_ASSUME_NONNULL_BEGIN

/// The functions through which a JPEG XL library decodes and encodes single
/// frames for DCMTK's JPEG XL codec. They may run on several threads at once,
/// must not throw or stop the process on bad data, and answer with a status:
/// 0 or 1 for success as described below, or a refusal, -1 when the frame is
/// outside what the library supports, -2 when the stream does not match the
/// image (Rows, Columns, bits or Samples per Pixel), -3 when it is malformed.
/// With a refusal, `message` receives a NUL-terminated reason, truncated to
/// `messageLength` bytes.
///
/// Samples are laid out as native Pixel Data: little-endian, interleaved
/// (Planar Configuration 0), one sample per Bits Allocated container (8 or
/// 16 bits), signed samples sign-extended to their container.
typedef struct IsiXJPEGXLFunctions {
    /// Decodes one frame. `syntax` is 110, 111 or 112, for the transfer
    /// syntaxes 1.2.840.10008.1.2.4.110 (Lossless), .111 (JPEG Recompression)
    /// and .112. `codestream` is the frame's fragment, which may end with the
    /// zero byte that pads it to an even length. Rows, Columns, Bits Allocated,
    /// Bits Stored, Samples per Pixel and `isSigned` (Pixel Representation 1)
    /// come from the dataset and have been checked.
    ///
    /// Returns 0 with the frame written to `pixels`, exactly `pixelsLength`
    /// bytes. One sample per pixel is grey, as the dataset's MONOCHROME1 or
    /// MONOCHROME2 says. Three samples per pixel must be RGB whatever the
    /// Photometric Interpretation: the library converts YCbCr and XYB itself,
    /// and the codec reports RGB and rewrites the dataset to RGB. Returns 1,
    /// for a .111 frame or a .112 frame that carries JPEG reconstruction data,
    /// with the reconstructed JPEG stream in `*jpeg` and its length in
    /// `*jpegLength`, allocated by the library and given back through
    /// `release`; the codec decodes that stream itself, and refuses it for a
    /// .110 or XYB frame. Otherwise a refusal.
    int (* _Nonnull decode)(const unsigned char * _Nonnull codestream, size_t codestreamLength, int syntax,
                            int rows, int columns, int bitsAllocated, int bitsStored, int samplesPerPixel,
                            int isSigned, unsigned char * _Nonnull pixels, size_t pixelsLength,
                            unsigned char * _Nullable * _Nonnull jpeg, size_t * _Nonnull jpegLength,
                            char * _Nonnull message, size_t messageLength);
    /// Encodes one frame losslessly as JPEG XL Lossless (.110). `pixels` holds
    /// `pixelsLength` bytes, every sample within Bits Stored. Returns 0 with
    /// the codestream in `*codestream` and its length in `*codestreamLength`,
    /// allocated by the library and given back through `release`, or a
    /// refusal, after which a send tries its next presentation context.
    int (* _Nonnull encode)(const unsigned char * _Nonnull pixels, size_t pixelsLength, int rows, int columns,
                            int bitsAllocated, int bitsStored, int samplesPerPixel, int isSigned,
                            unsigned char * _Nullable * _Nonnull codestream, size_t * _Nonnull codestreamLength,
                            char * _Nonnull message, size_t messageLength);
    /// Frees a buffer that `decode` or `encode` returned.
    void (* _Nonnull release)(void * _Nonnull buffer);
} IsiXJPEGXLFunctions;

@interface IsiXDCMTKCodecs : NSObject

- (instancetype)init NS_UNAVAILABLE;

/// Registers the decoders and encoders with DCMTK's global codec list.
/// Registering again is a no-op: a plugin may need them before the
/// application has finished launching. JPEG XL is not among them: it is
/// registered with its functions, by +registerJPEGXLFunctions:error:.
+ (BOOL)registerCodecs:(NSError **)error NS_SWIFT_NAME(registerCodecs());

/// Registers the JPEG XL decoder of 1.2.840.10008.1.2.4.110, .111 and .112
/// and the JPEG XL Lossless (.110) encoder with DCMTK's codec list, which
/// decode and encode frames through `functions`. The encoder is lossless,
/// takes no parameters and is never chosen by default: it serves the sends and
/// conversions that ask for .110. Without this registration DCMTK refuses the
/// three syntaxes. Registering again is a no-op that keeps the first
/// functions; a table with a NULL function is refused. +cleanupCodecs removes
/// them.
+ (BOOL)registerJPEGXLFunctions:(IsiXJPEGXLFunctions)functions
                          error:(NSError **)error NS_SWIFT_NAME(registerJPEGXL(_:));

/// Removes them all again, JPEG XL included, when the application quits.
+ (BOOL)cleanupCodecs:(NSError **)error NS_SWIFT_NAME(cleanupCodecs());

/// Whether a lossy JPEG whose JFIF or Adobe marker contradicts its Photometric
/// Interpretation is decoded by the marker. On until it is set.
@property (class) BOOL markersDecideColour;

@end

NS_ASSUME_NONNULL_END
