/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, �version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. �See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. �If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: � OsiriX
 �Copyright (c) OsiriX Team
 �All rights reserved.
 �Distributed under GNU - LGPL
 �
 �See http://www.osirix-viewer.com/copyright.html for details.
 � � This software is distributed WITHOUT ANY WARRANTY; without even
 � � the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 � � PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Cocoa
import IsiXDICOMDataset
import IsiXDICOMFile
import IsiXImaging
import IsiXPreferences

/// A frame of the Pixel Data into the image's buffer. Turning the frame a
/// decoder produced into the buffer - photometric interpretation, sign
/// extension, 8 to 16 bits, RGB to ARGB, the rescale, 32-bit integers,
/// short and empty frames - is FrameLoad, in the IsiXImaging module. The
/// overlays are no part of it: OverlayLayer lays them over what is shown.
/// What stays here is what only the app has: the decoders, the LUTs, the
/// sentences explaining missing pixels, and the object's state.
extension DCMPix {

    final func frameLoad() -> FrameLoad {
        let load = FrameLoad()
        load.file = srcFile
        load.setSamples(width: horos_width, height: horos_height, bitsAllocated: horos_bitsAllocated, bitsStored: horos_bitsStored,
                        signed: horos_fIsSigned)
        load.setModalityLUT(slope: horos_slope, offset: horos_offset)
        load.planarConfiguration = horos_fPlanarConf
        load.inverts = horos_inverseVal
        load.externalImage = horos_fExternalOwnedImage
        let preferences = PreferencesSource.process.preferences
        load.keepsNuclearMedicinePolarity = preferences[ViewerPreferences.opacityTableNM]
        load.thirtyTwoBitPixelsAreIntegers = preferences[ViewerPreferences.thirtyTwoBitImagesAreIntegers]
        return load
    }

    /// The frame's bytes, from the decoder its transfer syntax needs.
    ///
    /// A frame without bytes is shown empty, and named. What was here once
    /// filled it with a ramp of 0..width-1 repeated on every row: a picture of
    /// bands, which is what the reports of "lines instead of the examination"
    /// describe, with nothing saying the pixels were missing.
    final func decodedFrame(_ imageNb: Int, of pixelAttr: DCMPixelDataAttribute?) -> NSData? {
        var pixData: NSData?
        var videoFailure: String?
        var shortIndices: DCMPixelDataAttribute.ShortIndices?
        let syntax = pixelAttr?.transferSyntax?.transferSyntax
        let carriesAVideoStream = H264StreamDecoder.isVideo(transferSyntax: syntax)
        if carriesAVideoStream {
            pixData = videoFrame(imageNb, ofStreamIn: pixelAttr, reason: &videoFailure) as NSData?
        } else {
            pixData = pixelAttr?.decodeFrame(at: Int32(clamping: imageNb), shortIndices: &shortIndices)
        }

        // A palette colour frame comes whole, black where its indices end: only
        // here is it known to be short, or to have none.
        if (pixData?.length ?? 0) == 0 || shortIndices?.carried == 0 {
            missingPixelsReason = videoFailure ?? MissingPixelsReason.reasonForEmptyFrame(imageNb)
            NSLog("---- %@ frame %d carries no pixels; it is shown empty%@%@", ((srcFile ?? "") as NSString).lastPathComponent as NSString,
                  Int32(clamping: imageNb), (videoFailure != nil ? ": " : "") as NSString, (videoFailure ?? "") as NSString)
        } else if let shortIndices {
            reportShortFrame(shortIndices.carried, of: shortIndices.needed)
        }
        return pixData
    }

    /// One frame of an object that has Pixel Data. Where reading an attribute
    /// raised, what was decided up to there is kept, and the exception is answered.
    /// The frame number is the object's own: a 16-bit copy of it, as there
    /// once was, asked the decoder for frame -32 768 instead of 32 768.
    final func loadFrame(_ imageNb: Int, of dcmObject: DCMObject) -> NSException? {
        let load = frameLoad()
        let source = dcmObject.attributeSource

        if !load.readFrameOffset(imageNb, from: source) { return load.raisedException }
        if load.hasFrameOffset {
            // A plane of a dose grid: along the normal of the grid from its
            // first plane, which is not the z axis for an oblique grid, and by
            // its element less the first one, which is not zero when the
            // vector holds z coordinates.
            let place = load.frameOrigin(from: [horos_originX, horos_originY, horos_originZ],
                                         orientation: Array(UnsafeBufferPointer(start: horos_arrays.orientation, count: 6)))
            horos_originX = place[0]
            horos_originY = place[1]
            horos_originZ = place[2]
            computeSliceLocation()
        }

        let pixelAttr = dcmObject.attribute(withName: "PixelData") as? DCMPixelDataAttribute
        let isDrawn = horos_bitsAllocated != 1
            || OneBitPixels.areDrawn(samplesPerPixel: Int(pixelAttr?.samplesPerPixel ?? 1),
                                     photometricInterpretation: dcmObject.attributeValue(withName: "PhotometricInterpretation") as? String,
                                     encapsulated: pixelAttr?.transferSyntax?.isEncapsulated == true)
        if !isDrawn {
            missingPixelsReason = MissingPixelsReason.reasonForOneBitPixels()
            NSLog("---- %@ has compressed or colour pixels of 1 bit; it is shown empty", ((srcFile ?? "") as NSString).lastPathComponent as NSString)
        }
        // Before the frame is decoded: an object read whole takes the pixel
        // module and the transfer syntax of its decoded copy then.
        load.readHighBit(from: source, transferSyntax: pixelAttr?.transferSyntax?.transferSyntax,
                         isEncapsulated: pixelAttr?.transferSyntax?.isEncapsulated == true)
        let pixData = isDrawn ? decodedFrame(imageNb, of: pixelAttr) : nil
        quantitativeFrame = load.measurements(of: pixData, dataset: source, frame: imageNb)

        var voiLUT: ((UnsafeMutablePointer<UInt16>) -> Bool)?
        if DCMPixSettings.useVOILUT {
            voiLUT = { samples in self.applyVOILUT(from: dcmObject, to: samples) }
        }

        modalityLUTIsUnreadable = false
        replacedFileWindow = nil
        let stated = (level: horos_savedWL, width: horos_savedWW)
        if dcmObject.attribute(withName: "ModalityLUTSequence") != nil {
            load.modalityLUT = { samples in self.applyModalityLUT(from: dcmObject, to: samples) }
        }

        let loaded = load.load(pixData, of: source, applyingVOILUT: voiLUT)

        horos_isRGB = load.isRGB
        horos_inverseVal = load.inverts
        horos_bitsAllocated = load.bitsAllocated
        horos_fPlanarConf = load.planarConfiguration
        if !loaded { return load.raisedException }

        horos_fImage = load.image
        if load.ranOutOfMemory { N2LogStackTraceMessage("*** Not enough memory - malloc failed") }
        if load.shortFrameNeeded > 0 { reportShortFrame(load.shortFrameCarried, of: load.shortFrameNeeded) }

        // Window Center and Width are for grey values (PS 3.3 C.11.2.1.2). A
        // colour object that states them all the same, as a capture of a CT may,
        // keeps its colours: with no window it is shown through the full one.
        // Only here is the frame known to be colour, whatever its header says.
        if horos_isRGB { (horos_savedWL, horos_savedWW, windowIsSigmoid) = (0, 0, false) }
        if stated.width != 0 && stated != (horos_savedWL, horos_savedWW) { replacedFileWindow = stated }

        horos_wl = 0
        horos_ww = 0    // Computed later, only if needed.
        if horos_savedWW != 0 {
            horos_wl = horos_savedWL
            horos_ww = horos_savedWW
        }
        return nil
    }

    final func loadFloatingFrame(_ imageNb: Int, of dcmObject: DCMObject) {
        horos_isRGB = false
        horos_inverseVal = false
        horos_wl = horos_savedWW != 0 ? horos_savedWL : 0
        horos_ww = horos_savedWW
        quantitativeFrame = QuantitativeFrame.floating(dcmObject.attributeSource, frame: imageNb, width: horos_width,
                                                       height: horos_height, bits: Int(horos_bitsAllocated))
        horos_fImage = FrameLoad.emptyImage(width: horos_width, height: horos_height, external: horos_fExternalOwnedImage)
        guard let image = horos_fImage else { return }
        if quantitativeFrame?.display(into: image) != true {
            memset(image, 0, horos_width * horos_height * MemoryLayout<Float>.size)
            missingPixelsReason = MissingPixelsReason.reasonForUnreadableFrame()
            NSLog("---- Invalid floating pixel layout or no finite pixels in frame %ld", imageNb)
        }
    }

    /// An object with no Pixel Data element at all: a Hardcopy record or a
    /// structured document. It gets an empty frame of the size it declares,
    /// and a sentence saying why; nothing filled it once, which left whatever
    /// the view had drawn last on screen, under this object's annotations.
    final func loadAbsentPixelData() {
        missingPixelsReason = MissingPixelsReason.reasonForAbsentPixelData()
        NSLog("---- %@ carries no Pixel Data element; it is shown empty", ((srcFile ?? "") as NSString).lastPathComponent as NSString)
        if horos_fImage == nil {
            horos_fImage = FrameLoad.emptyImage(width: horos_width, height: horos_height, external: horos_fExternalOwnedImage)
        }
    }

    /// A frame shorter than the picture it has to fill leaves the rest black.
    /// Saying so on the image is the difference between an examination that is
    /// dark and a frame that arrived incomplete; only the log said it before.
    final func reportShortFrame(_ carried: Int, of needed: Int) {
        if carried < needed && missingPixelsReason == nil {
            missingPixelsReason = MissingPixelsReason.reasonForShortFrame(carried, of: needed)
            frameIsShort = true
        }
    }

    // MARK: - The VOI LUT

    /// The table a LUT item carries, entered by signed or unsigned values.
    private func lookupTable(in item: DCMObject, signed: Bool) -> VOILookupTable? {
        // US supplies one number per entry. OW supplies the whole table as a single value.
        let values = item.attributeArray(withName: "LUTData")
        return VOILookupTable(descriptor: item.attributeArray(withName: "LUTDescriptor") as? [NSNumber],
                              data: values?.first as? Data ?? values, signed: signed)
    }

    /// The table the object carries in place of a rescale (ModalityLUT),
    /// applied to the stored samples of a frame before its VOI LUT. Answers
    /// whether they are the table's output now: the values the image measures,
    /// in the unit the table names, unsigned and with no rescale left. The
    /// object's window is in them, and stays. One that cannot be read leaves
    /// the stored values, and the view says so over the image.
    final func applyModalityLUT(from dcmObject: DCMObject, to samples: UnsafeMutablePointer<UInt16>) -> Bool {
        guard horos_width > 0, horos_height > 0,
              let item = ModalityLUT.item(of: dcmObject.attributeSource, sopClassUID: sopClassUID, slope: horos_slope,
                                          offset: horos_offset) as? DCMObject else { return false }
        guard let table = lookupTable(in: item, signed: horos_fIsSigned) else {
            modalityLUTIsUnreadable = true
            NSLog("---- %@ carries a modality LUT this cannot read; its stored values are shown",
                  ((srcFile ?? "") as NSString).lastPathComponent as NSString)
            return false
        }
        let lut = ModalityLUT(firstMapped: table.firstMapped, entries: table.table.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) },
                              unit: ModalityLUT.unit(of: item))
        guard lut.apply(to: samples, count: horos_width * horos_height, signed: horos_fIsSigned) else { return false }
        horos_fIsSigned = false
        rescaleType = lut.unit
        return true
    }

    /// The table the object carries instead of a window, applied to the samples
    /// of a frame. Answers whether they are the table's output now.
    ///
    /// PS 3.3 C.11.2: a VOI LUT Sequence is how the object says its values are
    /// meant to be shown, and Window Center and Width are the alternative. The
    /// table's input is the output of the modality LUT, so a sample enters it
    /// by its rescaled value (a slope of 0 is no rescale read). What the image holds afterwards is the table's
    /// output: unsigned, and no longer in the units of the rescale, which is
    /// the identity from there on.
    final func applyVOILUT(from dcmObject: DCMObject, to samples: UnsafeMutablePointer<UInt16>?) -> Bool {
        guard let samples, !horos_VOILUTApplied, horos_width > 0, horos_height > 0 else { return false }
        guard let item = dcmObject.voiLUTItem(ofFrame: horos_frameNo) else { return false }

        let slope = horos_slope == 0 ? 1 : Double(horos_slope)
        let offset = Double(horos_offset)
        // An explicit descriptor declares its sign. With implicit VR the
        // reader's guess may have used Pixel Representation before rescale.
        let explicitVR = dcmObject.transferSyntax?.isExplicit == true ? item.attribute(withName: "LUTDescriptor")?.vr : nil
        let inputSigned: Bool
        switch explicitVR {
        case "SS": inputSigned = true
        case "US": inputSigned = false
        default:
            inputSigned = VOILUTMapping.inputIsSigned(bitsStored: Int(horos_bitsStored), signed: horos_fIsSigned,
                                                     slope: slope, offset: offset)
        }
        guard let lut = lookupTable(in: item, signed: inputSigned) else {
            NSLog("---- %@ carries a VOI LUT this cannot read; its window is used instead",
                  ((srcFile ?? "") as NSString).lastPathComponent as NSString)
            return false
        }

        if let old = horos_VOILUT_table { free(old) }
        horos_VOILUT_table = malloc(lut.entries * MemoryLayout<UInt32>.size)?.assumingMemoryBound(to: UInt32.self)
        guard let table = horos_VOILUT_table else { return false }
        lut.table.copyBytes(to: UnsafeMutableRawBufferPointer(start: table, count: lut.entries * MemoryLayout<UInt32>.size))
        horos_VOILUT_first = Int32(truncatingIfNeeded: lut.firstMapped)
        horos_VOILUT_number = UInt32(truncatingIfNeeded: lut.entries)
        horos_VOILUT_depth = UInt32(truncatingIfNeeded: lut.depth)

        // Every sample has an entry, those outside the table its first or its
        // last: a frame that lies wholly outside it, or on its first entry, is
        // a uniform one, and not a sign of a table that cannot be trusted.
        VOILUTMapping.apply(first: Int(horos_VOILUT_first), number: Int(horos_VOILUT_number), table: table, to: samples,
                            count: horos_width * horos_height, signed: horos_fIsSigned,
                            slope: slope, offset: offset)
        horos_VOILUTApplied = true
        horos_useVOILUT = true
        // The values are the table's output now, and the object's Window
        // Center and Width describe its input, so they no longer say
        // anything about what is on screen.
        horos_savedWL = Float(lut.windowCenter)
        horos_savedWW = Float(lut.windowWidth)
        windowIsSigmoid = false
        horos_fIsSigned = false
        horos_slope = 1
        horos_offset = 0
        // Nor are they in the unit of the rescale: a CT number that went
        // through the table is a shade, and no measurement may call it HU.
        // The unit is read again with the attributes when the image is.
        rescaleType = ""
        return true
    }

    // MARK: - Images carried whole

    /// Draws the image file a private transfer syntax wraps in the Pixel Data
    /// fragments, when the fragments are one image file of the object's size.
    final func loadImageFileWrapped(inPixelDataOf dcmObject: DCMObject) -> Bool {
        guard let pixelAttr = dcmObject.attribute(withName: "PixelData") as? DCMPixelDataAttribute,
              WrappedImageFragments.isPrivateTransferSyntax(pixelAttr.transferSyntax?.transferSyntax) else { return false }
        let fragments = (pixelAttr.values as? [Any] ?? []).compactMap { $0 as? Data }
        guard let image = WrappedImageFragments.image(
            fromFragments: fragments,
            width: Int(intValue(DICOMAttributeValues.numberValue(of: dcmObject.attributeSource, name: "Columns", file: srcFile))),
            height: Int(intValue(DICOMAttributeValues.numberValue(of: dcmObject.attributeSource, name: "Rows", file: srcFile))))
        else { return false }
        getData(from: image)
        return true
    }

    /// -intValue of a value the attribute guards answered: a number or a string.
    private func intValue(_ value: Any?) -> Int32 {
        if let number = value as? NSNumber { return number.int32Value }
        if let string = value as? NSString { return string.intValue }
        return 0
    }

    /// A frame of the video an instance carries whole.
    ///
    /// Transfer syntaxes 1.2.840.10008.1.2.4.100 and up put the entire stream in
    /// the Pixel Data element - one fragment for the lot, not one fragment per
    /// frame - so asking the framework for a frame of it hands back the
    /// compressed stream for every index. Nil, with a sentence for the viewer to
    /// draw over the empty frame, when the stream is of a codec this does not
    /// decode, cannot be decoded, or decodes to another size than the object states.
    final func videoFrame(_ index: Int, ofStreamIn pixelAttr: DCMPixelDataAttribute?, reason: inout String?) -> Data? {
        let syntax = pixelAttr?.transferSyntax?.transferSyntax
        guard H264StreamDecoder.handles(transferSyntax: syntax) else {
            reason = MissingPixelsReason.reasonForUndecodableVideoStream(syntax)
            return nil
        }
        // One decoder per file: the frames of a multi-frame object are loaded by
        // one DCMPix each, and a decoder built for a single frame would have no
        // reference pictures to decode a predicted one from.
        guard let key = (horos_cachedFileKey as String?) ?? cacheKey(),
              let decoder = H264StreamDecoder.cachedDecoder(forKey: key, streamProvider: { pixelAttr?.encapsulatedStream() }),
              let count = pixelAttr?.numberOfFrames, count > 0, decoder.frameCount == Int(count)
        else {
            reason = MissingPixelsReason.reasonForUndecodableVideoStream(syntax)
            return nil
        }
        if decoder.width != horos_width || decoder.height != horos_height {
            reason = MissingPixelsReason.reasonForVideoSizeMismatch(decoder.width, by: decoder.height,
                                                                     expectedWidth: horos_width, by: horos_height)
            return nil
        }
        let frame = decoder.rgbFrame(at: index)
        if frame == nil { reason = MissingPixelsReason.reasonForUndecodableVideoStream(syntax) }
        return frame
    }
}

extension DCMObject {
    /// The item of the VOI LUT Sequence `frame` is shown through. An enhanced
    /// object, a breast tomosynthesis among them, states it in the Frame VOI
    /// LUT of its functional groups (PS 3.3 C.7.6.16.2.10): the frame's own
    /// first, then the shared one, then the sequence of the object itself,
    /// where a single image has it.
    func voiLUTItem(ofFrame frame: Int) -> DCMObject? {
        func item(_ name: String, of object: DCMObject?, at index: Int = 0) -> DCMObject? {
            guard let items = (object?.attribute(withName: name) as? DCMSequenceAttribute)?.sequence, items.indices.contains(index)
            else { return nil }
            return items[index] as? DCMObject
        }
        let groups = [item("Per-frameFunctionalGroupsSequence", of: self, at: frame), item("SharedFunctionalGroupsSequence", of: self)]
        for group in groups {
            if let table = item("VOILUTSequence", of: item("FrameVOILUTSequence", of: group)) { return table }
        }
        return item("VOILUTSequence", of: self)
    }
}
