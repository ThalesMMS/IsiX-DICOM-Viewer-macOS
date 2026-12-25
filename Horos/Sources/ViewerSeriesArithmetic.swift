//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import IsiXImaging
import IsiXPreferences

/// The subtraction, multiplication and division of the series of a 2D viewer
/// by one dropped on it, pixel by pixel and in place. Which image goes with
/// which is settled, and asked when it is not certain, before any pixel
/// changes: by the position of the images in the patient, whatever the other
/// window shows and whether or not it follows this one. Images whose pixels are
/// not at the same points of the patient are never combined unsaid: within a
/// study the other series is resampled onto this one, between studies the user
/// is asked. What the other series does not reach keeps its values, a whole
/// image or a part of one: the resampling has only a background there. All the times of a 4D viewer are combined.
@MainActor struct ViewerSeriesArithmetic {
    let viewer: ViewerController
    let preferences: any PreferenceStore
    /// The operation's name, the title of what it asks.
    let title: String

    /// An image and the one to combine it with. `rows` are the pixels of each
    /// row that are in the field of the other series, when it was resampled.
    private struct Pair {
        let image: DCMPix, other: DCMPix
        var rows: [Range<Int>]?

        /// Combines the two, but for the pixels outside the field.
        func combine(_ operation: (DCMPix, DCMPix) -> Void) {
            let width = image.pwidth
            guard let rows, let pixels = image.fImage, rows.contains(where: { $0 != 0..<width }) else { return operation(image, other) }
            let own = Array(UnsafeBufferPointer(start: pixels, count: width * rows.count))
            operation(image, other)
            own.withUnsafeBufferPointer { own in
                for (row, inside) in rows.enumerated() {
                    for outside in [0..<inside.lowerBound, inside.upperBound..<width] where !outside.isEmpty {
                        let first = row * width + outside.lowerBound
                        (pixels + first).update(from: own.baseAddress! + first, count: outside.count)
                    }
                }
            }
        }
    }

    /// Combines each image of the viewer with its image of `dropped`:
    /// `operation` gets the two, and changes the first. `byIndex` takes them
    /// in the order of the series, as many as both have, with no question.
    /// `showsFullRange` gives the result a window of its own.
    /// False when nothing was done: refused, cancelled, or a resampling failed.
    @discardableResult
    func combine(with dropped: ViewerController?, byIndex: Bool, showsFullRange: Bool = false, _ operation: (DCMPix, DCMPix) -> Void) -> Bool {
        guard let dropped else { return false }
        viewer.checkEverythingLoaded()
        dropped.checkEverythingLoaded()
        guard let pairs = pairs(with: dropped, byIndex: byIndex) else { return false }

        var changed: [UInt: DCMPix] = [:]
        for pair in pairs {
            // Reading the pixels loads them; those two images share change once.
            guard let pixels = pair.image.fImage, changed[UInt(bitPattern: pixels)] == nil else { continue }
            changed[UInt(bitPattern: pixels)] = pair.image
            pair.combine(operation)
        }
        // Two images that share their pixels changed together, and their unit with them.
        let images = pairs.map(\.image).filter { image in
            guard let combined = changed[UInt(bitPattern: image.fImage)] else { return false }
            image.calculatedUnit = combined.calculatedUnit
            return true
        }
        ViewerChangedPixels.show(images, in: viewer) {
            // A product or a quotient is not in the unit the title may name.
            viewer.setWindowTitle(viewer)
            viewer.updateImage(viewer)
            if showsFullRange { viewer.horos_imageView?.setWLWW(0, 0) }
        }
        return true
    }

    /// The times of a 4D viewer, each with the time of `dropped` it goes with:
    /// the only one, or the one of the same number, as in a fusion. A viewer
    /// of one time takes the one the other window shows. Nil when the two have
    /// other numbers of times, which has been said.
    func times(with dropped: ViewerController) -> [(own: Int, other: Int)]? {
        let count = viewer.horos_movieCount, others = dropped.horos_movieCount
        guard count > 1 else { return [(Int(viewer.horos_curMovieIndex), Int(dropped.horos_curMovieIndex))] }
        if let reason = FourDSeriesGuard.fusionRefusal(hostTimes: count, overlayTimes: others) {
            refuse(reason)
            return nil
        }
        return (0..<count).map { ($0, FourDSeriesGuard.fusionOverlayIndex(hostTime: $0, hostCount: count, overlayCount: others)) }
    }

    /// The images to combine, of every time of the viewer; nil when there is
    /// nothing to do.
    private func pairs(with dropped: ViewerController, byIndex: Bool) -> [Pair]? {
        guard let times = times(with: dropped) else { return nil }
        let sameStudy = viewer.studyInstanceUID() == dropped.studyInstanceUID()
        var hasOtherMatrix = false
        if let (own, other) = imagesShown(with: dropped) {
            hasOtherMatrix = Self.haveOtherMatrices(own, other)
            // The resampling settles the direction of the two stacks, which can
            // turn the order of their images, and leaves out a scout at an end
            // of either: before any is given a place.
            if hasOtherMatrix || (!byIndex && sameStudy && !Self.haveOneGrid(own, other)) {
                if sameStudy, leaveOutEndImages(of: dropped), let (own, other) = imagesShown(with: dropped) {
                    // It may have been the scout alone that had another matrix.
                    hasOtherMatrix = Self.haveOtherMatrices(own, other)
                }
                _ = viewer.computeInterval()
                _ = dropped.computeInterval()
            }
        }
        let series = times.map { (images: viewer.horos_pixArray($0.own), others: dropped.horos_pixArray($0.other)) }
        let count = series.reduce(0) { $0 + $1.images.count }
        // The operations need one matrix. A series of the same study with
        // another is first resampled onto this viewer's grid.
        if hasOtherMatrix {
            guard canResample(dropped, unlessSeveralTimes: NSLocalizedString("The dropped series has several times and images of another size. Only a series with one time can be resampled onto this one.", comment: "Subtraction, multiplication or division of two 4D series")) else { return nil }
            guard sameStudy, let others = series.first?.others, let field = Self.field(of: others) else {
                // Another study, or images without a place: the resampling refuses them and says why.
                _ = resampled(dropped)
                return nil
            }
            let reached = series.flatMap { time -> [Placed] in
                let found = SeriesImagePairing.pairs(of: time.images.map(Self.place), in: time.others.map(Self.place), shown: 0,
                                                     tolerance: preferences[ViewerPreferences.parallelPlaneTolerance])
                // Planes that cross those of the other series are resampled as well, wherever they are in its field.
                let areParallel = found.contains { $0 != nil }
                return time.images.enumerated().compactMap { place, image in
                    areParallel && found[place] == nil ? nil : Self.placed(image, at: place, in: field)
                }
            }
            if reached.isEmpty { return refuseUnreached() }
            guard reached.count == count || goesOn(unreached(count - reached.count, of: count)) else { return nil }
            return resampledPairs(reached, with: dropped)
        }
        let inOrder = series.flatMap { zip($0.images, $0.others).map { Pair(image: $0, other: $1) } }
        if byIndex { return inOrder }

        let otherGrid = NSLocalizedString("The pixels of the two series are not at the same points of the patient: their size, position or orientation in the plane differs. If you continue, the images are combined pixel by pixel as they are, and the result mixes different points of the patient.", comment: "Subtraction, multiplication or division of two series")
        let found = series.compactMap { positions(of: $0.images, in: $0.others, of: dropped) }
        guard found.count == series.count else {
            if let uneven = series.first(where: { $0.images.count != $0.others.count }) {
                refuse(String(format: NSLocalizedString("The two series cannot be related by their position in the patient, and they do not have the same number of images (%ld and %ld). Register them first.", comment: "Subtraction, multiplication or division of two series"),
                              uneven.images.count, uneven.others.count))
                return nil
            }
            var questions = [NSLocalizedString("The two series cannot be related by their position in the patient. If you continue, their images are combined in order, the first with the first, and can be at different levels of the patient.", comment: "Subtraction, multiplication or division of two series")]
            if !inOrder.allSatisfy(Self.haveOneGrid) { questions.append(otherGrid) }
            return goesOn(questions.joined(separator: "\n\n")) ? inOrder : nil
        }

        // Each image with its place in the viewer, which is the place of its
        // image in a series resampled onto the viewer.
        let matched = zip(series, found).flatMap { time, found in
            zip(time.images, found).enumerated().compactMap { place, pair in
                pair.1.map { (place: place, images: Pair(image: pair.0, other: time.others[$0])) }
            }
        }
        let pairs = matched.map(\.images)
        if pairs.isEmpty { return refuseUnreached() }
        // Only the series of one study are resampled, by the positions of
        // their one frame of reference; a series of one image only onto its
        // own plane, beside which the resampling finds nothing but background.
        let oneGrid = pairs.allSatisfy(Self.haveOneGrid)
        let resamples = !oneGrid && sameStudy
            && series.allSatisfy { shareSpace($0.images, $0.others, of: dropped) }
            && (series.allSatisfy { $0.others.count > 1 } || pairs.allSatisfy { SeriesImagePairing.lies(Self.grid($0.image), inPlaneOf: Self.grid($0.other)) })
        if resamples {
            guard canResample(dropped, unlessSeveralTimes: NSLocalizedString("The dropped series has several times, and its pixels are not at the same points of the patient as those of this one. Only a series with one time can be resampled onto this one.", comment: "Subtraction, multiplication or division of two 4D series")) else { return nil }
            // The images on the screen did not tell that a scout is among the others.
            if leaveOutEndImages(of: dropped) { return self.pairs(with: dropped, byIndex: byIndex) }
        }
        let field = resamples ? series.first.flatMap { Self.field(of: $0.others) } : nil
        let reached = matched.compactMap { Self.placed($0.images.image, at: $0.place, in: field) }
        if reached.isEmpty { return refuseUnreached() }
        var questions: [String] = []
        if reached.count < count { questions.append(unreached(count - reached.count, of: count)) }
        if !oneGrid && !resamples { questions.append(otherGrid) }
        guard questions.isEmpty || goesOn(questions.joined(separator: "\n\n")) else { return nil }
        return resamples ? resampledPairs(reached, with: dropped) : pairs
    }

    private func imagesShown(with dropped: ViewerController) -> (DCMPix, DCMPix)? {
        guard let own = viewer.horos_imageView?.curDCM, let other = dropped.imageView()?.curDCM else { return nil }
        return (own, other)
    }

    private static func haveOtherMatrices(_ image: DCMPix, _ other: DCMPix) -> Bool {
        image.pwidth != other.pwidth || image.pheight != other.pheight
    }

    /// Leaves out of the two series the first or last image of another matrix,
    /// a scout, which the resampling's volume check takes from them: it puts
    /// copies of the others in the viewer, at other places when it was the
    /// first. Each viewer goes on showing its image, when that is still there.
    /// True when either had one.
    private func leaveOutEndImages(of dropped: ViewerController) -> Bool {
        let own = viewer.horos_imageView?.imageObj(), other = dropped.imageView()?.imageObj()
        let changed = [viewer, dropped].map { SeriesVolumeCheck(viewer: $0).dropEndSlice() }
        guard changed.contains(true) else { return false }
        // One can follow the other: once both have changed.
        dropped.setImage(other)
        viewer.setImage(own)
        return true
    }

    /// An image of the viewer, its place in it, and its pixels in the field of the other series.
    private typealias Placed = (image: DCMPix, place: Int, rows: [Range<Int>]?)

    /// Nil when no pixel of `image` is in `field`.
    private static func placed(_ image: DCMPix, at place: Int, in field: SeriesField?) -> Placed? {
        guard let rows = field?.rows(of: grid(image)) else { return (image, place, nil) }
        return rows.allSatisfy(\.isEmpty) ? nil : (image, place, rows)
    }

    /// The part of the patient the resampling finds the values of `images` in.
    private static func field(of images: [DCMPix]) -> SeriesField? {
        images.first.flatMap { SeriesField(first: grid($0), normal: place($0).normal, interval: $0.sliceInterval, count: images.count) }
    }

    /// `images`, each with the one resampled onto it.
    private func resampledPairs(_ images: [Placed], with dropped: ViewerController) -> [Pair]? {
        guard let resampled = resampled(dropped) else { return nil }
        return images.compactMap { resampled.indices.contains($0.place) ? Pair(image: $0.image, other: resampled[$0.place], rows: $0.rows) : nil }
    }

    private func unreached(_ images: Int, of count: Int) -> String {
        String(format: NSLocalizedString("%ld of the %ld images have no image of the other series at their position. If you continue, they keep their values.", comment: "Subtraction, multiplication or division of two series"),
               images, count)
    }

    private func refuseUnreached() -> [Pair]? {
        refuse(NSLocalizedString("No image of this series has an image of the other series at its position.", comment: "Subtraction, multiplication or division of two series"))
        return nil
    }

    /// The resampling takes the time the other window shows; two series of
    /// several times are refused with `reason`.
    private func canResample(_ dropped: ViewerController, unlessSeveralTimes reason: String) -> Bool {
        guard viewer.horos_movieCount > 1 && dropped.horos_movieCount > 1 else { return true }
        refuse(reason)
        return false
    }

    /// The images of `dropped` resampled onto this viewer's grid, as the
    /// panel's Resample does: one for each image of the viewer, in their
    /// order. It resamples the time the other window shows. Nil when it was not
    /// done, which has been said: what it could not do, the resampling explains.
    private func resampled(_ dropped: ViewerController) -> [DCMPix]? {
        let view = viewer.horos_imageView, shown = view?.curImage ?? 0
        guard let resampled = viewer.resampleSeries(dropped, rescale: true) else { return nil }
        // The window of the resampled series opens on its first image, and
        // this one can follow it there: back to the image it showed.
        if let view, view.curImage != shown {
            view.setIndex(shown)
            view.sendSyncMessage(0)
            viewer.adjustSlider()
        }
        return resampled.horos_pixArray(Int(resampled.horos_curMovieIndex))
    }

    /// For each of `images`, the index in `others`, the images of `operand`,
    /// of the one at its position; nil when the two series cannot be related.
    private func positions(of images: [DCMPix], in others: [DCMPix], of operand: ViewerController) -> [Int?]? {
        // Aligned by the user: by anatomy, which has its own levels.
        if let levels = ViewerAnatomicalSync.levels(of: viewer, in: operand), levels.count == images.count {
            return levels.map { $0.flatMap { others.indices.contains($0) ? $0 : nil } }
        }

        var own = images.map(Self.place), other = others.map(Self.place)
        guard let first = own.first, let second = other.first, !(own + other).contains(where: { $0.normal == .zero }) else { return nil }
        if !shareSpace(images, others, of: operand) {
            // Or series of two studies locked by hand (the Sync button), each
            // at the offset of its slice locations as it was locked.
            guard let view = viewer.horos_imageView, let otherView = operand.imageView(),
                  view.syncSeriesIndex != -1, otherView.syncSeriesIndex != -1,
                  !(SliceSynchronizer.angle(first.normal, second.normal) >= SliceSynchronizer.manualPlaneTolerance) else { return nil }
            func locked(_ places: [SeriesImagePairing.Image], _ pixels: [DCMPix], _ offset: Float) -> [SeriesImagePairing.Image] {
                zip(places, pixels).map { place, pix in
                    .init(normal: [0, 0, 1], center: [0, 0, Float(pix.sliceLocation) - offset], thickness: place.thickness, type: place.type)
                }
            }
            own = locked(own, images, view.syncRelativeDiff)
            other = locked(other, others, otherView.syncRelativeDiff)
        }
        return SeriesImagePairing.pairs(of: own, in: other, shown: Int(operand.imageView()?.curImage ?? 0),
                                        tolerance: preferences[ViewerPreferences.parallelPlaneTolerance])
    }

    /// Whether a position is the same point of the patient in `images` and in
    /// `others`, the images of `operand`: one frame of reference, or registered.
    private func shareSpace(_ images: [DCMPix], _ others: [DCMPix], of operand: ViewerController) -> Bool {
        viewer.registeredViewer() === operand || operand.registeredViewer() === viewer ||
            ViewerReferenceLines.sameThreeDWorld(destinationFrame: images.first?.frameofReferenceUID, sourceFrame: others.first?.frameofReferenceUID,
                                                 destinationStudy: viewer.studyInstanceUID(), sourceStudy: operand.studyInstanceUID(),
                                                 useFrameOfReference: preferences[ViewerPreferences.useFrameofReferenceUID])
    }

    private static func haveOneGrid(_ image: DCMPix, _ other: DCMPix) -> Bool {
        SeriesImagePairing.haveOneGrid(grid(image), grid(other))
    }

    private static func haveOneGrid(_ pair: Pair) -> Bool { haveOneGrid(pair.image, pair.other) }

    private static func grid(_ pix: DCMPix) -> SeriesImagePairing.Grid {
        func point(_ x: Int, _ y: Int) -> SIMD3<Float> {
            var point = [Float](repeating: 0, count: 3)
            pix.convertX(Float(x), pixY: Float(y), toDICOMCoords: &point)
            return SIMD3(point[0], point[1], point[2])
        }
        return .init(origin: point(0, 0), rowEnd: point(pix.pwidth, 0), columnEnd: point(0, pix.pheight), columns: pix.pwidth, rows: pix.pheight)
    }

    private static func place(_ pix: DCMPix) -> SeriesImagePairing.Image {
        var orientation = [Float](repeating: 0, count: 9), center = [Float](repeating: 0, count: 3)
        pix.orientation(&orientation)
        pix.convertX(Float(pix.pwidth) / 2, pixY: Float(pix.pheight) / 2, toDICOMCoords: &center)
        return .init(normal: [orientation[6], orientation[7], orientation[8]], center: [center[0], center[1], center[2]],
                     thickness: Float(pix.sliceThickness), type: pix.imageType ?? "")
    }

    private func refuse(_ reason: String) {
        HorosAlertPanel.runCritical(title: title, message: reason, defaultButton: NSLocalizedString("OK", comment: ""),
                                    alternateButton: nil, otherButton: nil)
    }

    private func goesOn(_ question: String) -> Bool {
        HorosAlertPanel.runCritical(title: title, message: question, defaultButton: NSLocalizedString("Continue", comment: ""),
                                    alternateButton: NSLocalizedString("Cancel", comment: ""), otherButton: nil) == HorosAlertPanel.defaultResponse
    }
}
