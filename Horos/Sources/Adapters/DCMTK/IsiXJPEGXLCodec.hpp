//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

#pragma once

// JPEG XL codec for DCMTK, whose frames a library outside DCMTK decodes and
// encodes through three C functions given at registration.
//
// Upstream DCMTK knows the JPEG XL transfer syntaxes (1.2.840.10008.1.2.4.110
// Lossless, .111 JPEG Recompression and .112) but has no codec for them.
// Registering this one makes DcmDataset::chooseRepresentation and
// DcmPixelData::getUncompressedFrame decode the three to a native syntax, and
// encode native pixel data to .110, like the JPEG 2000 codec registered next to
// it. The encoder is lossless: it records no lossy compression.
//
// PS3.5 puts each JPEG XL frame in one fragment; a frame split over several is
// joined again, located by the Basic Offset Table or by the signature of the
// next codestream. A .111 frame, and a .112 frame that carries JPEG
// reconstruction data, come back from the library as the JPEG they were made
// from, which DCMTK's 8-bit JPEG decoder decodes here; its colour model then
// follows the Photometric Interpretation, as for JPEG, and the JFIF or Adobe
// marker when UseJPEGColorSpace is on (HorosJPEGColourModel.h); an XYB frame
// that comes back as JPEG is refused. Colour frames always decode to RGB.
// Decoding .111, or a .112 frame rebuilt as JPEG, records Lossy Image
// Compression 01 on the dataset, as DCMTK's JPEG decoder does.
//
// Nothing of the library is linked here: without its functions the codec is
// not registered, and DCMTK refuses the three syntaxes as it always has.

#include <dcmtk/config/osconfig.h>
#include <dcmtk/dcmdata/dccodec.h>
#include <dcmtk/dcmdata/dcpixel.h>
#include <cstddef>

/// The library's functions, with the signatures of IsiXJPEGXLFunctions in
/// IsiXDCMTKCodecs.h, which documents them; IsiXDCMTKCodecs.mm checks that the
/// two agree.
struct IsiXJPEGXLCodecFunctions
{
    int (*decode)(const unsigned char* codestream, size_t codestreamLength, int syntax, int rows, int columns,
                  int bitsAllocated, int bitsStored, int samplesPerPixel, int isSigned, unsigned char* pixels,
                  size_t pixelsLength, unsigned char** jpeg, size_t* jpegLength, char* message, size_t messageLength);
    int (*encode)(const unsigned char* pixels, size_t pixelsLength, int rows, int columns, int bitsAllocated,
                  int bitsStored, int samplesPerPixel, int isSigned, unsigned char** codestream,
                  size_t* codestreamLength, char* message, size_t messageLength);
    void (*release)(void* buffer);
};

/// The encoder's only representation: lossless. It is also the default the
/// codec list substitutes when a caller passes no parameter.
class IsiXJPEGXLRepresentationParameter : public DcmRepresentationParameter
{
public:
    DcmRepresentationParameter* clone() const override { return new IsiXJPEGXLRepresentationParameter(*this); }
    const char* className() const override { return "IsiXJPEGXLRepresentationParameter"; }
    OFBool operator==(const DcmRepresentationParameter& other) const override;
};

class IsiXJPEGXLRegistration
{
public:
    /// Registers the decoder of .110, .111 and .112 and the encoder of .110
    /// with DCMTK's codec list, working through `functions`. EC_IllegalParameter
    /// when one of them is NULL. Registering again is a no-op that keeps the
    /// first functions. Thread-safe.
    static OFCondition registerCodecs(const IsiXJPEGXLCodecFunctions& functions);
    /// Removes them again; a no-op when they are not registered. DCMTK waits
    /// for the decodes and encodes under way before the functions are let go.
    static void cleanup();
    static bool isRegistered();
};
