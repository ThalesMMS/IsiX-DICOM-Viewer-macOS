//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// The series that the captures of images of several studies are written in.
///
/// A capture is of the study its image is in, and a Series Instance UID names
/// one series, of one study. The captures of a selection of two studies had a
/// single one, and the images of the second study went on with the numbers of
/// the first: a server that takes that identifier as unique refuses the second
/// series, or puts it in the study of the first, of another patient.
public enum CaptureSeriesPlan {
    /// The images of each study, a series each: the studies in the order of
    /// their first images, and the images of a study in the order they had,
    /// also when those of several studies alternate. The images `study` finds
    /// in none are together.
    public static func series<Image, Study: Hashable>(of images: [Image], study: (Image) -> Study?) -> [[Image]] {
        var places: [Study?: Int] = [:]
        var series: [[Image]] = []
        for image in images {
            let place = places[study(image), default: series.count]
            if place == series.count {
                places[study(image)] = place
                series.append([])
            }
            series[place].append(image)
        }
        return series
    }
}
