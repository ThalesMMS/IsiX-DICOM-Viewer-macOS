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

/// The rules of a 2D viewer's series load and of the change of the series it
/// shows, without the viewer: how many decoders a compressed series gets, the
/// share decoded, where a new series of the same study opens, whether only key
/// images are listed, the tables a series opens with, the tiling a study saved
/// for its series, the screen a new viewer opens on and the resampling of
/// small images.
public enum SeriesLoadRules {

    // MARK: - Decoding

    /// The decoders of a compressed series on `processors` processors: one
    /// processor is left to the rest of the application above four.
    public static func compressedDecoders(processors: Int) -> Int {
        processors > 4 ? processors - 1 : max(1, processors)
    }

    /// The share of `total` slices that `decoded` are; a series of no slice is
    /// entirely decoded.
    public static func decodedShare(decoded: Int, of total: Int) -> Float {
        total != 0 ? Float(decoded) / Float(total) : 1
    }

    // MARK: - Changing the series shown

    /// Whether two image orientations (the six direction cosines and the
    /// normal) are equal, and whether the new one is set at all (a vector of
    /// zeros means none).
    public static func compareOrientations(_ previous: [Float], _ new: [Float]) -> (equal: Bool, newIsSet: Bool) {
        var equal = true, set = false
        for index in 0..<min(previous.count, new.count) {
            if previous[index] != new[index] { equal = false }
            if new[index] != 0 { set = true }
        }
        return (equal, set)
    }

    /// The slice nearest to `location` (mm), the first of equally near ones,
    /// when it lies between the locations of the first and the last slices,
    /// give or take `tolerance`. Nil when it does not.
    public static func nearestSlice(to location: Float, sliceLocations: [Float], tolerance: Float = 0) -> Int? {
        guard var start = sliceLocations.first, var end = sliceLocations.last else { return nil }
        if start > end { swap(&start, &end) }
        guard location >= start - tolerance && location <= end + tolerance else { return nil }
        var index = 0
        var smallest: Float = -1
        for (candidate, slice) in sliceLocations.enumerated() {
            let difference = abs(slice - location)
            if difference < smallest || smallest == -1 {
                smallest = difference
                index = candidate
            }
        }
        return index
    }

    /// A stack of slices as its first and last image place it in the patient
    /// (mm): their origins and the normal of their planes.
    public struct SliceStack: Sendable {
        let first, last, normal: SIMD3<Double>

        public init(first: SIMD3<Double>, last: SIMD3<Double>, normal: SIMD3<Double>) {
            (self.first, self.last, self.normal) = (first, last, normal)
        }

        /// The step from the first to the last slice when it leaves the
        /// normal, as in a computed tomography with a tilted gantry; nil for a
        /// stack along its normal.
        var shear: SIMD3<Double>? {
            let step = last - first
            let length = (step * step).sum().squareRoot(), along = abs((step * normal).sum())
            // Within 1.8 degrees the two readings differ by a thousandth.
            return length > 0.001 && along > 0.001 && along < 0.9995 * length ? step : nil
        }
    }

    /// The slice a new series of the same study opens on, to stay on the plane
    /// where the operator was: the one nearest to `point` (a point of that
    /// plane, in patient coordinates) along the normal of the new series, when
    /// the series covers it. Nil when it does not.
    ///
    /// `sliceLocations` are the ones the database recorded: the coordinate of
    /// each image's corner along the axis its normal is nearest to. In an
    /// oblique series the corner of one same plane moves along that axis with
    /// the field of view, so they are not compared with those of another
    /// series: they only say how far each slice is from the first one, whose
    /// corner is `firstOrigin`. That way no other slice has to be read. They do
    /// not say whether the slices follow the normal: `reference`, the stack
    /// `point` was taken from, does.
    public static func nearestSlice(to point: SIMD3<Double>, normal: SIMD3<Double>, firstOrigin: SIMD3<Double>,
                                    sliceLocations: [Float], reference: SliceStack? = nil) -> Int? {
        guard let first = sliceLocations.first, let axis = dominantAxis(of: normal) else { return nil }
        var normalPerLocation = 1 / normal[axis]
        if let step = reference?.shear, abs(step[axis]) > 0.001 {
            normalPerLocation = (step * normal).sum() / step[axis]
        }
        // To the micrometre: two equally near slices stay equally near.
        func rounded(_ position: Double) -> Float { Float((position * 1000).rounded() / 1000) }
        return nearestSlice(to: rounded(((point - firstOrigin) * normal).sum()),
                            sliceLocations: sliceLocations.map { rounded(Double($0 - first) * normalPerLocation) },
                            tolerance: 0.05)
    }

    /// What the location of an image's centre is ahead of the one of its
    /// corner, `origin`, which the database recorded: 0 for a plane that is
    /// not oblique.
    public static func centreOffset(centreLocation: Double, origin: SIMD3<Double>, normal: SIMD3<Double>) -> Double {
        dominantAxis(of: normal).map { centreLocation - origin[$0] } ?? 0
    }

    /// The patient axis a normal is nearest to; nil when two are equally near.
    private static func dominantAxis(of normal: SIMD3<Double>) -> Int? {
        let size = (0..<3).map { abs(normal[$0]) }
        return (0..<3).first { axis in (0..<3).allSatisfy { $0 == axis || size[axis] > size[$0] } }
    }

    /// `index` in a list of `count` images shown upside down (a flipped series).
    public static func flippedIndex(_ index: Int, count: Int) -> Int {
        count &- 1 &- index
    }

    /// The index a viewer is put on to open on image `index` of the list of
    /// `count` it was just given. A loader that reversed the list (a series
    /// recorded from the other end) has the viewer read it backwards right
    /// after, which turns the index over without moving the list: it is turned
    /// over here too, so that the image is still the one shown then. Nothing
    /// else counts, least of all how the former series was read.
    public static func openingIndex(_ index: Int, count: Int, reversedByLoader: Bool) -> Int {
        reversedByLoader ? flippedIndex(index, count: count) : index
    }

    /// Whether a list of images shows only the key images of its series: it
    /// lists fewer or more images than the series has (`seriesCount`), was not
    /// made by post-processing, and every one is a key image.
    public static func showsOnlyKeyImages(listed: [Bool], seriesCount: Int, postprocessed: Bool) -> Bool {
        guard listed.count != seriesCount && !postprocessed else { return false }
        return listed.allSatisfy { $0 }
    }

    // MARK: - One patient at a time

    /// A patient as the database identifies one: the key it makes (patientUID)
    /// and the Patient ID.
    public struct Patient: Sendable {
        let uid, id: String?

        public init(uid: String?, id: String?) {
            (self.uid, self.id) = (uid, id)
        }

        /// Whether `other` is known to be another patient: neither the key
        /// (case, diacritics and width ignored) nor the Patient ID, when there
        /// is one, is the same. A patient without a key is not told from any.
        public func isAnother(than other: Patient) -> Bool {
            guard let shown = other.uid as NSString? else { return false }
            if let uid, shown.compare(uid, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) == .orderedSame { return false }
            guard let id, !id.isEmpty, let otherID = other.id else { return true }
            return !(id as NSString).isEqual(to: otherID)
        }
    }

    /// The viewers to close, by their index in `earlier` (the patients of the
    /// ones on screen before a command), once the command has opened images of
    /// `opened`: those of another patient than all of them and than the ones
    /// `chosen` together in the command. None when nothing opened.
    public static func viewersOfOtherPatients(_ earlier: [Patient], opened: [Patient], chosen: [Patient] = []) -> [Int] {
        guard !opened.isEmpty else { return [] }
        return earlier.indices.filter { index in (opened + chosen).allSatisfy { earlier[index].isAnother(than: $0) } }
    }

    // MARK: - Tables a series opens with

    /// A table applied when a series opens: the one of no colour (No CLUT) or
    /// the linear opacity table, or one by its stored name.
    public enum OpeningTable: Equatable, Sendable {
        case plain
        case named(String?)
    }

    /// The colour table a series of `modality` opens with: PET and, when the
    /// preference says so, NM take the inverted grey ramp or the PET default;
    /// the others and RGB images, none.
    public static func colourTable(modality: String?, isRGB: Bool, nmAsPET: Bool, petMode: String?, petDefault: String?) -> OpeningTable {
        guard !isRGB, modality == "PT" || (nmAsPET && modality == "NM") else { return .plain }
        return petMode == "B/W Inverse" ? .named("B/W Inverse") : .named(petDefault)
    }

    /// The opacity table a series of `modality` opens with: PET and, when the
    /// preference says so, NM take the PET default when its preference is on;
    /// the others and RGB images, the linear table.
    public static func opacityTable(modality: String?, isRGB: Bool, nmAsPET: Bool, petOpacity: Bool, petDefault: String?) -> OpeningTable {
        guard !isRGB, modality == "PT" || (nmAsPET && modality == "NM"), petOpacity else { return .plain }
        return .named(petDefault)
    }

    /// Whether a series of `modality` opens on the 12-bit display: the
    /// projection radiography modalities, grey images, when asked for and the
    /// display can show it.
    public static func opensTwelveBit(modality: String?, isRGB: Bool, automatic: Bool, displayCanShow: () -> Bool) -> Bool {
        guard !isRGB, let modality, ["CR", "DR", "DX", "MG", "XA", "RF"].contains(modality), automatic else { return false }
        return displayCanShow()
    }

    // MARK: - Saved tiling

    /// The rows and columns a study's saved windows state gives the series
    /// `seriesUID` of study `studyUID`: the last of its viewers that showed it.
    /// A count is a number or a string, read as an integer.
    public static func savedTiling(in viewers: [Any], studyUID: String?, seriesUID: String?) -> (rows: Int32, columns: Int32)? {
        var found: (rows: Int32, columns: Int32)?
        for case let viewer as [String: Any] in viewers {
            guard sameText(viewer["studyInstanceUID"], studyUID), sameText(viewer["seriesInstanceUID"], seriesUID) else { continue }
            found = (integer(viewer["rows"]), integer(viewer["columns"]))
        }
        return found
    }

    // MARK: - Opening a viewer

    /// The screen, by its index among `screenCount`, a new viewer opens on
    /// for the MULTIPLESCREENS preference: the second for 1 (the only one when
    /// there is one), the first otherwise.
    public static func openingScreen(multipleScreens: Int, screenCount: Int) -> Int {
        multipleScreens == 1 && screenCount > 1 ? 1 : 0
    }

    /// The legacy preference names a screen in system order. When that
    /// screen is excluded, start on the first eligible tiling screen even
    /// if automatic tiling is off.
    public static func openingScreen<Screen: Equatable>(multipleScreens: Int, screens: [Screen],
                                                       viewerScreens: [Screen]) -> Screen? {
        guard !screens.isEmpty else { return nil }
        let preferred = screens[openingScreen(multipleScreens: multipleScreens, screenCount: screens.count)]
        return viewerScreens.contains(preferred) ? preferred : viewerScreens.first
    }

    /// The factor a series of `width` × `height` pixels is resampled by when
    /// it opens: when the smaller side is at most `smallerOrEqual`, the ratio
    /// of it to `destination`; nil when it is larger or the ratio is not positive.
    public static func resampleRatio(width: Int32, height: Int32, smallerOrEqual: Int32, destination: Float) -> Float? {
        guard width <= smallerOrEqual || height <= smallerOrEqual else { return nil }
        let ratio = width < height ? Float(width) / destination : Float(height) / destination
        return ratio > 0 ? ratio : nil
    }

    // MARK: - Values as Objective-C read them

    /// `[a isEqualToString: b]`: false when either is not a string.
    private static func sameText(_ a: Any?, _ b: String?) -> Bool {
        guard let a = a as? String, let b else { return false }
        return (a as NSString).isEqual(to: b)
    }

    /// `[value intValue]` of a number or a string, 0 otherwise.
    private static func integer(_ value: Any?) -> Int32 {
        if let number = value as? NSNumber { return number.int32Value }
        if let string = value as? String { return (string as NSString).intValue }
        return 0
    }
}
