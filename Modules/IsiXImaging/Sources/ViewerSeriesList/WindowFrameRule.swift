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

/// A study as the frame of a window compares it: which one, and of what day.
public struct StudyReference: Sendable, Equatable {
    public var uid: String
    public var date: Date?

    public init(uid: String, date: Date?) {
        self.uid = uid
        self.date = date
    }
}

/// The studies of a 2D window: the one it was opened with and the one it
/// shows. A series taken from the window's own lists changes the second only,
/// so the window can tell that it no longer shows the study it was opened for.
public struct WindowStudies: Sendable, Equatable {
    /// The study of the opening the user asked for last; nil before any.
    public private(set) var opening: StudyReference?
    /// The study the window shows; nil while it shows none.
    public private(set) var shown: StudyReference?

    public init() {}

    /// The window shows `study`. The first study it shows is the one it was
    /// opened with.
    public mutating func show(_ study: StudyReference?) {
        shown = study
        if opening == nil { opening = study }
    }

    /// An opening the user asked for put the study shown in the window: it is
    /// the one the window was opened with from now on.
    public mutating func reopen() {
        if shown != nil { opening = shown }
    }

    /// Whether the window shows a study other than the one it was opened with.
    public var showsAnotherStudy: Bool {
        guard let opening, let shown else { return false }
        return opening.uid != shown.uid
    }

    /// Whether the study shown is of an earlier day than the one the window
    /// was opened with. Two studies of one day are not older than each other,
    /// and a study without a date is older than none.
    public func shownIsOlder(calendar: Calendar = Calendar(identifier: .gregorian)) -> Bool {
        guard showsAnotherStudy, let then = shown?.date, let reference = opening?.date else { return false }
        return calendar.startOfDay(for: then) < calendar.startOfDay(for: reference)
    }
}

/// The frame around the views of a 2D window and around the thumbnail of its
/// series: who has one, of which colour and how wide. The image and the series
/// list ask the same rule, so the two never disagree.
///
/// With several windows on screen the frame tells the active one. With one
/// window there is nothing to tell apart, and the frame says something else:
/// that the window shows a study other than the one it was opened with, or,
/// unless the user turned it off, that it shows a previous exam.
public enum WindowFrameRule {

    // MARK: - Widths

    /// The width of the frame of the active window, in points.
    public static let activeWidth = 3.0
    /// The width of the frame of the other windows, in points.
    public static let inactiveWidth = 2.0
    /// The room between the frame and the annotations, in points.
    public static let annotationClearance = 2.0

    /// What the annotations of a view that can have a frame leave free along
    /// each of its sides, in points, frame or no frame: the text does not move
    /// when the frame comes or goes.
    public static var annotationReserve: Double { activeWidth + annotationClearance }

    public static func width(active: Bool) -> Double {
        active ? activeWidth : inactiveWidth
    }

    // MARK: - The windows on screen

    /// What a 2D window says of itself.
    public struct Presence: Sendable, Equatable {
        public var isVisible: Bool
        public var isMiniaturized: Bool
        /// A window on another display is on the active Space of that display.
        public var isOnActiveSpace: Bool
        public var isClosing: Bool
        public var isFullScreen: Bool

        public init(isVisible: Bool, isMiniaturized: Bool, isOnActiveSpace: Bool, isClosing: Bool = false, isFullScreen: Bool = false) {
            self.isVisible = isVisible
            self.isMiniaturized = isMiniaturized
            self.isOnActiveSpace = isOnActiveSpace
            self.isClosing = isClosing
            self.isFullScreen = isFullScreen
        }
    }

    /// Whether the user sees the window among the others: ordered in, not in
    /// the Dock, on the Space shown, not closing, and not the full screen one.
    public static func isOnScreen(_ window: Presence) -> Bool {
        window.isVisible && !window.isMiniaturized && window.isOnActiveSpace && !window.isClosing && !window.isFullScreen
    }

    /// Whether more than one of `windows` is on screen. The windows are asked
    /// in order, and no further than the second one that is.
    public static func severalOnScreen(_ windows: some Sequence<Presence>) -> Bool {
        var seen = false
        for window in windows where isOnScreen(window) {
            if seen { return true }
            seen = true
        }
        return false
    }

    // MARK: - The frame

    public enum Frame: Sendable, Equatable {
        /// No frame.
        case none
        /// The thin frame of a view that is not the active one.
        case neutral
        /// The frame of the active view, in the colour of a study.
        case study(SeriesIdentity.Study)
    }

    /// The frame of a view of a window, or of the thumbnail of its series.
    ///
    /// - `severalOnScreen`: more than one 2D window is on screen.
    /// - `isActive`: the view is the key one of the front window; asked only
    ///   where a frame is drawn.
    /// - `study`: whether the study the window shows is a previous exam, as
    ///   its "Previous" mark has it.
    /// - `studies`: the study the window was opened with and the one it shows.
    /// - `coloursLoneWindow`: a window alone on screen that shows a previous
    ///   exam has its colours; true unless the user turned it off.
    ///
    /// The frame of the active view has the colour of the study the window
    /// stands for (`study(severalOnScreen:marked:studies:coloursLoneWindow:)`).
    /// A window alone on screen has one when it shows a study other than the
    /// one it was opened with, and when it is given the colours of a previous
    /// exam.
    public static func frame(severalOnScreen: Bool, isActive: @autoclosure () -> Bool, study: SeriesIdentity.Study,
                             studies: WindowStudies, coloursLoneWindow: Bool) -> Frame {
        let shown = self.study(severalOnScreen: severalOnScreen, marked: study, studies: studies, coloursLoneWindow: coloursLoneWindow)
        guard severalOnScreen || studies.showsAnotherStudy || shown == .previous else { return .none }
        return isActive() ? .study(shown) : .neutral
    }

    // MARK: - The study of a window

    /// Whether a window shows a previous exam of its patient: what "Previous"
    /// on its image says.
    ///
    /// - `marked`: the study by the window's "Previous" mark, which compares
    ///   the study of the window with the newest one of the patient, in the
    ///   database or among the open windows as the user chose.
    ///
    /// The mark says so; and a window alone on screen that shows a study older
    /// than the one it was opened with shows a previous exam whatever its
    /// mark, which with the open windows as the reference has nothing to
    /// compare that window with.
    public static func showsPreviousStudy(severalOnScreen: Bool, marked: SeriesIdentity.Study, studies: WindowStudies) -> Bool {
        marked == .previous || (!severalOnScreen && studies.shownIsOlder())
    }

    /// Which of the patient's studies the colours of a window stand for, the
    /// current one or a previous one. Every colour of the study of a window
    /// asks this one answer, so none contradicts another: the frame of its
    /// active view and of the thumbnail of its series, the fill of the series
    /// it shows in its list and the colour behind the number of a series it
    /// shows.
    ///
    /// With several windows on screen the mark is the answer. A window alone
    /// on screen has the colours of a previous exam when the study it shows
    /// is older than the one it was opened with; when its mark alone says
    /// previous, as long as `coloursLoneWindow` is true, as it is unless the
    /// user turned it off, so that "Previous" on the image and the colours
    /// say the same. Turned off, "Previous" on the image alone says it, and
    /// the colours stay those of the current study.
    public static func study(severalOnScreen: Bool, marked: SeriesIdentity.Study, studies: WindowStudies,
                             coloursLoneWindow: Bool) -> SeriesIdentity.Study {
        if severalOnScreen { return marked }
        if studies.shownIsOlder() { return .previous }
        return coloursLoneWindow ? marked : .current
    }
}
