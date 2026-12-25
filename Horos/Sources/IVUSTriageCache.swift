//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import IsiXImaging

/// The ultrasound gate of the images being loaded, asked once per file: every
/// frame of a multiframe file is an image that asks it before the decoder sees
/// the file, and the answer takes a pass over the whole header, which is as
/// long as the frames are many.
///
/// The last answers are kept by file revision, so that a file replaced under
/// its path is assessed again, and frames loaded at once wait for one pass.
enum IVUSTriageCache {
    private static let assessments = SharedWork<String, IVUSImportAssessment>(keeping: 32)

    /// The assessment of the file as it is now. That of a file that could not
    /// be read, or that changed meanwhile, is not kept. `open` starts the read
    /// of a file.
    static func assessment(ofPath path: String,
                           opening open: (String) -> DICOMTriageFile = { DICOMTriageFile(path: $0) }) -> IVUSImportAssessment {
        guard let key = FileRevision.cacheKey(forPath: path) else { return IVUSImportTriage.assess(open(path)) }
        var read: IVUSImportAssessment?
        let shared = assessments.value(for: key) {
            let file = open(path)
            let assessment = IVUSImportTriage.assess(file)
            read = assessment
            return file.parsed != nil && !file.readFailed && FileRevision.cacheKey(forPath: path) == key ? assessment : nil
        }
        return read ?? shared ?? IVUSImportTriage.assess(open(path))
    }
}
