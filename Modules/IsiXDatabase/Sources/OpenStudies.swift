//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Synchronization

/// The studies that the windows of the viewers show, by Study Instance UID, as
/// the automatic cleanup needs to know them: it deletes none of them.
///
/// The cleanup also runs on the thread of an import, which may hold what the main
/// thread waits for. So the windows publish what they show, and whoever asks
/// waits for no thread and reads no object of another one.
///
/// A window keeps one `Hold` for each list of images it shows. A window that goes
/// on showing images its viewer released keeps the hold with them.
public final class OpenStudies: Sendable {
    public static let shared = OpenStudies()

    /// How many holds there are on each study.
    private let holds = Mutex<[String: Int]>([:])

    public init() {}

    /// The studies are open while this object lives, whichever thread frees it.
    public final class Hold: Sendable {
        private let register: OpenStudies
        private let studies: Set<String>

        fileprivate init(_ studies: Set<String>, in register: OpenStudies) {
            self.register = register
            self.studies = studies
            register.holds.withLock { holds in
                for study in studies { holds[study, default: 0] += 1 }
            }
        }

        deinit {
            register.holds.withLock { holds in
                for study in studies { holds[study] = holds[study].flatMap { $0 > 1 ? $0 - 1 : nil } }
            }
        }
    }

    /// A window shows images of `studies` for as long as it keeps the hold.
    public func hold(_ studies: Set<String>) -> Hold {
        Hold(studies, in: self)
    }

    /// The studies open now.
    public var studies: Set<String> {
        holds.withLock { Set($0.keys) }
    }

    /// Whether a window shows the study `studyInstanceUID` now.
    public func contains(_ studyInstanceUID: String) -> Bool {
        holds.withLock { $0[studyInstanceUID] != nil }
    }
}
