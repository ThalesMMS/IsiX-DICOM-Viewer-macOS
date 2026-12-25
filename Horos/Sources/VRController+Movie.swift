/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, ?version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. ?See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. ?If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: ? OsiriX
 ?Copyright (c) OsiriX Team
 ?All rights reserved.
 ?Distributed under GNU - LGPL
 ?
 ?See http://www.osirix-viewer.com/copyright.html for details.
 ? ? This software is distributed WITHOUT ANY WARRANTY; without even
 ? ? the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 ? ? PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork


import Cocoa

/// The 4D player of the VR window: one volume per time, the slider, the play
/// button and the times added after the window opened.
extension VRController {

    public override func movieFrames() -> Int { Int(maxMovieIndex) }

    public override func setMovieFrame(_ l: Int) {
        if maxMovieIndex < 1 { return }
        curMovieIndexStorage = Int16(truncatingIfNeeded: FourDSeriesGuard.wrappedIndex(l, count: Int(maxMovieIndex)))
        moviePosSlider?.intValue = Int32(curMovieIndexStorage)
        titleFollows(time: Int(curMovieIndexStorage))
        guard let volume = volumeData[Int(curMovieIndexStorage)] else { return }
        vrView?.showMovieFrame(UnsafeMutablePointer(mutating: volume.bytes.assumingMemoryBound(to: Float.self)))
        displayROIVolumes()
        notifyVolumeManager()
    }

    /// The images of this window's volume as the 2D viewer shows them: those of
    /// its time, whose slices are in the same places at every time, or, when it
    /// shows none of this window's, those of the window's own time.
    final func imagesShownIn2D() -> AnyObject? {
        let shown = viewer2DStorage?.pixList()
        return (0..<Int(maxMovieIndex)).contains { shown != nil && pixLists[$0] === shown } ? shown : curPixList()
    }

    /// A volume of this window changed elsewhere: the view reads the current
    /// one again, unless the view itself sent the notification. Only the
    /// current time's volume is the one the view shows: a change of all the
    /// times (a Revert, a filter, an undo) tells of each, and the view read
    /// the current one again once for every time of the series. Another
    /// time's volume is read when its time is shown, but its values count in
    /// the range of the window, which can be told of that time alone.
    @objc(updateVolumeData:)
    public final func updateVolumeData(_ note: Notification!) {
        horosVolumeMetalVoxelsChanged(in: note?.object as AnyObject?)
        if let tiltGone = note?.userInfo?[VRController.horosReadFromFilesKey] as? Bool,
           (0..<Int(maxMovieIndex)).contains(where: { pixLists[$0] === (note?.object as AnyObject?) }) {
            horosVolumeWasReadFromFiles(tiltGone: tiltGone)
        }
        if (note?.userInfo?["sender"] as AnyObject?) === vrView { return }
        let current = Int(curMovieIndexStorage), changed = note?.object as AnyObject?
        guard current < Int(maxMovieIndex), (0..<Int(maxMovieIndex)).contains(where: { pixLists[$0] === changed }) else { return }
        horosVolumeMayHaveChangedElsewhere()
        if changed === pixLists[current] {
            volumeValuesChanged(readsVolume: true)
        } else if !volumeRangeAwaited {
            // After every time that changed is told: the current one can be among them, and is read once.
            volumeRangeAwaited = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.volumeRangeAwaited = false
                if !self.horos_windowWillClose { self.volumeValuesChanged(readsVolume: false) }
            }
        }
    }

    /// The values of the volumes are others, on another scale perhaps (a
    /// conversion to SUV): the range is read again, and with it what turns a
    /// value into the 16 bits the view keeps. The former pair would round SUV
    /// to the steps of Bq/ml. The view reads the current volume when the pair
    /// changes and, with `readsVolume`, when it does not.
    final func volumeValuesChanged(readsVolume: Bool) {
        let first = pixLists[0]?.firstObject as? DCMPix
        // The undo copy would put values of the former unit back among those of the new one.
        if let first, undoScale?.describesValues(of: first) == false { horosForgetUndo() }
        if first?.isRGB == false { readRange() }
        if vrView?.recomputeValueFactorAfterRangeChange() == true || !readsVolume { return }
        guard let volume = volumeData[Int(curMovieIndexStorage)] else { return }
        vrView?.movieChangeSource(UnsafeMutablePointer(mutating: volume.bytes.assumingMemoryBound(to: Float.self)))
    }

    @IBAction @objc(movieRateSliderAction:)
    public final func movieRateSliderAction(_ sender: Any!) {
        movieTimer = CinePlayback.updateRate(movieRateSlider?.floatValue ?? 0, timer: movieTimer,
                                             target: self, selector: #selector(performMovieAnimation(_:)))
        movieTextSlide?.stringValue = String(format: NSLocalizedString("%0.0f im/s", comment: "im/s = images per second"),
                                             movieRateSlider?.floatValue ?? 0)
    }

    @IBAction @objc(moviePosSliderAction:)
    public final func moviePosSliderAction(_ sender: Any!) {
        setMovieFrame(Int(moviePosSlider?.intValue ?? 0))
    }

    @objc(performMovieAnimation:)
    public final func performMovieAnimation(_ sender: Any!) {
        guard let timer = sender as? Timer, timer === movieTimer, timer.isValid else { return }
        lastMovieTime = ProcessInfo.processInfo.systemUptime
        let next = FourDSeriesGuard.nextIndex(Int(curMovieIndexStorage), count: Int(maxMovieIndex))
        setMovieFrame(Int(Int16(truncatingIfNeeded: next)))
    }

    @IBAction @objc(MoviePlayStop:)
    public final func moviePlayStop(_ sender: Any!) {
        if let timer = movieTimer {
            timer.invalidate()
            movieTimer = nil
            moviePlayStop?.title = NSLocalizedString("Play", comment: "")
            movieTextSlide?.stringValue = String(format: NSLocalizedString("%0.0f im/s", comment: "im/s = images per second"),
                                                 movieRateSlider?.floatValue ?? 0)
        } else {
            movieTimer = CinePlayback.playbackTimer(rate: movieRateSlider?.floatValue ?? 0, target: self,
                                                     selector: #selector(performMovieAnimation(_:)))
            lastMovieTime = ProcessInfo.processInfo.systemUptime
            moviePlayStop?.title = NSLocalizedString("Stop", comment: "")
        }
    }

    /// Another time of the series: refused, after an alert, beyond the
    /// player's capacity or when its slices or its geometry differ from the
    /// first time's.
    @objc(addMoviePixList::)
    public final func addMoviePixList(_ pix: NSMutableArray!, _ vData: NSData!) {
        if !FourDSeriesGuard.canStoreTime(at: Int(maxMovieIndex), capacity: Int(MAX4D)) {
            HorosAlertPanel.run(title: NSLocalizedString("Volume Rendering", comment: ""),
                                message: FourDSeriesGuard.capacityReason(at: Int(maxMovieIndex), capacity: Int(MAX4D)) ?? "",
                                defaultButton: nil, alternateButton: nil, otherButton: nil)
            return
        }
        if let slices = FourDSeriesGuard.reasonForInconsistentSlices(pix, atTime: Int(maxMovieIndex)) {
            HorosAlertPanel.run(title: NSLocalizedString("Volume Rendering", comment: ""), message: slices,
                                defaultButton: nil, alternateButton: nil, otherButton: nil)
            return
        }
        let reference = FourDSeriesGuard.geometry(fromPixList: pixLists[0], volume: volumeData[0])
        let candidate = FourDSeriesGuard.geometry(fromPixList: pix, volume: vData)
        if let reason = FourDSeriesGuard.reconstructionRefusal(comparing: candidate, to: reference, at: Int(maxMovieIndex)) {
            HorosAlertPanel.run(title: NSLocalizedString("Volume Rendering", comment: ""), message: reason,
                                defaultButton: nil, alternateButton: nil, otherButton: nil)
            return
        }
        pixLists[Int(maxMovieIndex)] = pix
        volumeData[Int(maxMovieIndex)] = vData
        maxMovieIndex += 1

        moviePosSlider?.maxValue = Double(maxMovieIndex - 1)
        moviePosSlider?.numberOfTickMarks = Int(maxMovieIndex)
        movieRateSlider?.isEnabled = true
        moviePosSlider?.isEnabled = true
        moviePlayStop?.isEnabled = true

        computeMinMax()
        vrView?.recomputeValueFactorAfterRangeChange()

        roiVolumeLists[Int(maxMovieIndex) - 1] = NSMutableArray()
        computeROIVolumes()
    }
}
