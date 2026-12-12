//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import IsiXImaging
import IsiXPreferences

/// "Previous" at the bottom of a 2D viewer that shows a previous exam of its
/// patient, so that the older exam is never read as the current one.
///
/// Which studies are previous exams is PreviousStudyRule's (IsiXImaging): a
/// study older than the newest one of the same patient, in the database the
/// study is in or among the studies open in 2D viewers, as the Viewers pane
/// has it. Studies are compared by calendar day: two studies of the same day
/// are not previous to each other. A study without a date, or without a
/// patient to compare, is never marked.
///
/// The mark is recorded here for each displayed viewer. What a window draws
/// goes by WindowFrameRule (IsiXImaging) over that mark: the label
/// (`SeriesListPresenter.showsPreviousStudy(in:)`), and the colours of the
/// study the window stands for (`SeriesListPresenter.windowStudy(of:)`), which
/// a window alone on screen has for a previous exam unless the user turned
/// that off in the Viewers pane.
@MainActor
@objc(HorosPreviousStudyMark)
public final class PreviousStudyMark: NSObject {

    /// The Viewers pane's check: on by default.
    @objc public static let defaultsKey = ViewerPreferences.showPreviousExamLabel.name

    @objc public static var isEnabled: Bool { PreferencesSource.process.preferences[ViewerPreferences.showPreviousExamLabel] }

    /// What a study is compared with to be a previous exam, as the Viewers
    /// pane has it: the newest study of the patient in the database unless
    /// the open windows were chosen.
    static var reference: PreviousStudyRule.Reference {
        PreviousStudyRule.Reference(stored: PreferencesSource.process.preferences[ViewerPreferences.previousExamReference])
    }

    /// Whether a window alone on screen that shows a previous exam has that
    /// study's frame and fill: the Viewers pane's check, on by default, so
    /// that the label and the colours of such a window say the same. Off,
    /// the label alone says it.
    static var coloursLoneWindow: Bool {
        PreferencesSource.process.preferences[ViewerPreferences.previousExamColoursLoneWindow]
    }

    private static let previousViewers = NSHashTable<AnyObject>.weakObjects()
    private static var box: AnnotationBox?
    private static var boxTitle = ""

    /// The indices of the entries older than the newest entry of their patient.
    /// `patients` and `dates` are parallel; a date is an `NSDate` or `NSNull`.
    /// The entries are compared with each other only, as the studies open in
    /// 2D viewers are when they are the reference.
    @objc(previousIndicesForPatients:dates:)
    public nonisolated static func previousIndices(patients: [String], dates: [Any]) -> IndexSet {
        let studies = patients.enumerated().map { index, patient in
            PreviousStudyRule.OpenStudy(patient: patient, date: index < dates.count ? dates[index] as? Date : nil)
        }
        return PreviousStudyRule.previousIndices(among: studies, reference: .openWindows)
    }

    /// Records which of the displayed viewers show a previous exam.
    @objc(setPrevious:forViewer:)
    public static func setPrevious(_ previous: Bool, for viewer: AnyObject) {
        if previous { previousViewers.add(viewer) } else { previousViewers.remove(viewer) }
    }

    @objc(isPreviousViewer:)
    public static func isPrevious(_ viewer: AnyObject?) -> Bool {
        guard let viewer else { return false }
        return previousViewers.contains(viewer)
    }

    /// The label: amber bold text on a dark box, legible over any window.
    @objc public static var label: AnnotationBox {
        let title = NSLocalizedString("Previous", comment: "Drawn at the bottom of a 2D viewer showing an older study of the patient than another open viewer")
        if let box, boxTitle == title { return box }
        let amber = NSColor(calibratedRed: 1, green: 0.78, blue: 0.2, alpha: 1)
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 18), .foregroundColor: amber]
        let made = AnnotationBox(attributedString: NSAttributedString(string: " " + title + " ", attributes: attributes),
                                 boxColor: NSColor(calibratedWhite: 0, alpha: 0.75), borderColor: amber)
        box = made
        boxTitle = title
        return made
    }
}
