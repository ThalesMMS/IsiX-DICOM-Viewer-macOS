#pragma once

#include <dcmtk/dcmdata/dcfilefo.h>
#include <dcmtk/dcmdata/dcdatset.h>
#include <dcmtk/dcmdata/dcdeftag.h>
#include <dcmtk/dcmdata/dcuid.h>
#include <dcmtk/dcmdata/dcxfer.h>
#include <dcmtk/dcmjpls/djrparam.h>
#include "HorosJPEG2000Codec.hpp"
#include "HorosJPEGColourModel.h"

// Changes the pixel encoding of the dataset in memory through the DCMTK codecs
// the host registers, JPEG 2000 included (HorosJPEG2000Codec). `quality` takes
// the DCM_CompressionQuality values (0 lossless) and chooses the JPEG 2000 and
// JPEG-LS parameters, whose representation parameter classes callers do not
// build; for the other syntaxes `parameters` is passed through. On failure the
// dataset keeps its current representation, and publication and source-file
// ownership stay with the caller.
inline OFCondition HorosChooseDICOMRepresentationThroughCodecs(DcmDataset* dataset,
    E_TransferSyntax target, const DcmRepresentationParameter* parameters, int quality)
{
    if (target == EXS_JPEG2000LosslessOnly || target == EXS_JPEG2000)
    {
        HorosJPEG2000RepresentationParameter jpeg2000(target == EXS_JPEG2000LosslessOnly ? 0 : quality);
        return dataset->chooseRepresentation(target, &jpeg2000);
    }
    if (target == EXS_JPEGLSLossless || target == EXS_JPEGLSLossy)
    {
        // The former JPEG parameter class is not a JPEG-LS parameter object.
        DJLSRepresentationParameter jpegLS(Uint16(quality < 0 ? 0 : quality),
            target == EXS_JPEGLSLossless || quality == 0);
        return dataset->chooseRepresentation(target, &jpegLS);
    }
    return dataset->chooseRepresentation(target, parameters);
}

// Whether `target` at `quality` would change pixel values that are not a
// picture: segment numbers in a segmentation, computed quantities in a
// parametric map or an RT Dose. An invisible loss on a CT turns a label into
// another structure, or into the background. The same classes as
// LossyCompressionRules of IsiXDICOMNetwork, which sends them uncompressed;
// this header also serves callers that link no Swift. JPEG 2000 and JPEG-LS
// at quality 0 are coded without loss in their lossy syntaxes too.
inline bool HorosRepresentationWouldChangeValues(DcmDataset* dataset, E_TransferSyntax target, int quality)
{
    if (!DcmXfer(target).isPixelDataLossyCompressed()) return false;
    if ((target == EXS_JPEG2000 || target == EXS_JPEGLSLossy) && quality <= 0) return false;
    const char* sopClass = NULL;
    if (dataset->findAndGetString(DCM_SOPClassUID, sopClass).bad() || sopClass == NULL) return false;
    for (const char* exact : {UID_SegmentationStorage, UID_LabelMapSegmentationStorage, UID_ParametricMapStorage, UID_RTDoseStorage})
        if (strcmp(sopClass, exact) == 0) return true;
    return false;
}

// Lossy JPEG is decoded with the colour model its markers state when they
// contradict the Photometric Interpretation and UseJPEGColorSpace is on, as
// the viewer decodes it (HorosJPEGColourModel.h). The decoder then
// writes the Photometric Interpretation of what it produced; on failure the
// stated one is put back.
//
// Refuses to compress with loss a class whose pixels are not a picture; one
// already in the syntax stays in the representation it has.
inline OFCondition HorosChooseDICOMRepresentation(DcmFileFormat& file,
    E_TransferSyntax target, const DcmRepresentationParameter* parameters = NULL, int quality = 0)
{
    DcmDataset* dataset = file.getDataset();
    if (HorosRepresentationWouldChangeValues(dataset, target, quality))
        return dataset->canWriteXfer(target) ? dataset->chooseRepresentation(target, NULL) : OFCondition(EC_CannotChangeRepresentation);
    HorosJPEGDecodingColour colour(dataset, target);
    OFCondition result = HorosChooseDICOMRepresentationThroughCodecs(dataset, target, parameters, quality);
    if (result.good())
        colour.keep();
    return result;
}
