#!/usr/bin/env python3
"""Identity matching for batch ROI import: SOP/frame/time, never name or file order.

A .roi archive goes on the displayed image and a .rois_series archive image by
image: neither stores which image its ROIs were drawn on.
"""
from pathlib import Path
import sys
sys.path.insert(0, str(Path(__file__).resolve().parent))
import isix_modules  # noqa: E402  - ROIInterchange.swift writes IsiXROI's ROIInterchangeDocument
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
code = r'''
import Foundation

func close(_ a: Double, _ b: Double, _ e: Double = 1e-6) {
    precondition(abs(a - b) < e, "\(a) != \(b)")
}

func axial(_ sop: String?, index: Int, z: Double, time: Int = 0, frame: Int = 0,
           originY: Double? = nil) -> ROIAssociationImage {
    let image = ROIAssociationImage()
    image.index = index
    image.temporalIndex = time
    image.sopInstanceUID = sop
    image.frame = frame
    image.seriesInstanceUID = "1.2.series"
    image.frameOfReferenceUID = "1.2.for"
    image.rows = 256
    image.columns = 256
    image.pixelSpacingX = 1
    image.pixelSpacingY = 1
    image.imagePosition = [0, 0, z]
    image.imageOrientation = [1, 0, 0, 0, 1, 0]
    image.imageOriginX = 0
    image.imageOriginY = originY ?? z
    image.hasImageOrigin = true
    return image
}

func item(name: String, sop: String?, z: Double, index: Int = 0, time: Int = 0,
          points: [[Double]] = [[10, 20]], patient: [[Double]] = [[10, 20, 0]],
          file: String? = nil) -> ROIAssociationItem {
    let source = ROIAssociationItem()
    source.sourceIndex = index
    source.name = name
    source.typeCode = 5
    source.fileName = file
    source.image = axial(sop, index: index, z: z, time: time)
    source.image.imagePosition = [0, 0, z]
    source.points = points
    source.patientPoints = patient.map { pts in
        var copy = pts
        if copy.count == 3 { copy[2] = z == 0 && pts[2] == 0 ? pts[2] : z }
        return copy
    }
    if z != 0 && patient.count == 1 && patient[0].count == 3 && patient[0][2] == 0 {
        source.patientPoints = [[patient[0][0], patient[0][1], z]]
    }
    source.red = 1; source.green = 0; source.blue = 0
    source.thickness = 2
    source.opacity = 1
    return source
}

let t0 = axial("sop-a", index: 0, z: 0)
let t1 = axial("sop-b", index: 1, z: 5)
let t2 = axial("sop-c", index: 0, z: 0, time: 1)
let targets = [t0, t1, t2]

// Unique SOP matches the image, not the listed index.
let bySOP = ROIAssociation.plan(sources: [item(name: "line", sop: "sop-a", z: 0, index: 99, file: "b.roi")],
                                targets: targets)
precondition(bySOP.canApply)
precondition(bySOP.bindings.count == 1)
precondition(bySOP.bindings[0].status == .mapped)
precondition(bySOP.bindings[0].targetIndex == 0)
precondition(bySOP.bindings[0].points[0][0] == 10)

// File order is reversed: first file is sop-b, second is sop-a.
let reversed = ROIAssociation.plan(
    sources: [item(name: "second", sop: "sop-b", z: 5, index: 0, file: "2.roi"),
              item(name: "first", sop: "sop-a", z: 0, index: 1, file: "1.roi")],
    targets: targets)
precondition(reversed.canApply)
precondition(reversed.bindings[0].targetIndex == 1)
precondition(reversed.bindings[1].targetIndex == 0)

// Homonyms: same display name, distinct SOP/frame.
let homonyms = ROIAssociation.plan(
    sources: [item(name: "lesion", sop: "sop-a", z: 0),
              item(name: "lesion", sop: "sop-b", z: 5)],
    targets: targets)
precondition(homonyms.canApply, homonyms.summary)
precondition(homonyms.bindings[0].targetIndex == 0, "homonym 0 -> \(homonyms.bindings[0].targetIndex) \(homonyms.bindings[0].reason)")
precondition(homonyms.bindings[1].targetIndex == 1, "homonym 1 -> \(homonyms.bindings[1].targetIndex) \(homonyms.bindings[1].reason)")

// Missing SOP reference is presented, not applied to slice 0.
let missing = ROIAssociation.plan(sources: [item(name: "gone", sop: "sop-missing", z: 0)],
                                  targets: targets)
precondition(!missing.canApply, missing.summary)
precondition(missing.bindings[0].status == .missingReference, "\(missing.bindings[0].status.rawValue) \(missing.bindings[0].reason)")
precondition(missing.bindings[0].targetIndex == -1)

// Duplicate SOP in the open series is ambiguous: never pick by order.
let dupA = axial("sop-a", index: 0, z: 0)
let dupA2 = axial("sop-a", index: 1, z: 5)
let ambiguous = ROIAssociation.plan(sources: [item(name: "lesion", sop: "sop-a", z: 0)],
                                    targets: [dupA, dupA2])
precondition(!ambiguous.canApply)
precondition(ambiguous.bindings[0].status == .ambiguous)
precondition(ambiguous.summary.lowercased().contains("ambigu"))

// No SOP/IPP/origin: insufficient, even with a unique name and index 0.
let bare = ROIAssociationItem()
bare.name = "lesion"
bare.typeCode = 5
bare.image = ROIAssociationImage()
bare.image.index = 0
bare.points = [[1, 1]]
let insufficient = ROIAssociation.plan(sources: [bare], targets: targets)
precondition(!insufficient.canApply)
precondition(insufficient.bindings[0].status == .insufficient)

// IPP + Frame of Reference when SOP is absent.
let byIPP = item(name: "ipp", sop: nil, z: 5)
byIPP.image.sopInstanceUID = nil
byIPP.image.imagePosition = [0, 0, 5]
byIPP.patientPoints = [[10, 20, 5]]
let ippPlan = ROIAssociation.plan(sources: [byIPP], targets: targets)
precondition(ippPlan.canApply)
precondition(ippPlan.bindings[0].targetIndex == 1)

// 4D: same IPP, different temporal index.
let tTime = item(name: "phase", sop: nil, z: 0, time: 1)
tTime.image.sopInstanceUID = nil
tTime.image.imagePosition = [0, 0, 0]
tTime.patientPoints = [[10, 20, 0]]
let timePlan = ROIAssociation.plan(sources: [tTime], targets: targets)
precondition(timePlan.canApply)
precondition(timePlan.bindings[0].targetIndex == 2)

// Archive 2D origin when SOP and IPP are absent.
let byOrigin = ROIAssociationItem()
byOrigin.name = "archive"
byOrigin.typeCode = 11
byOrigin.image.imageOriginX = 0
byOrigin.image.imageOriginY = 5
byOrigin.image.hasImageOrigin = true
byOrigin.image.pixelSpacingX = 1
byOrigin.image.pixelSpacingY = 1
byOrigin.image.temporalIndex = 0
byOrigin.image.rows = 256
byOrigin.image.columns = 256
byOrigin.points = [[3, 4]]
let originPlan = ROIAssociation.plan(sources: [byOrigin], targets: targets)
precondition(originPlan.canApply)
precondition(originPlan.bindings[0].targetIndex == 1)

// A parallel stack as the viewer describes it: every image has the same 2D
// origin, which is all a .roi or .rois_series archive stores about its image.
func stack(_ count: Int, time: Int = 0) -> [ROIAssociationImage] {
    (0..<count).map { axial("stack-\(time)-\($0)", index: $0, z: Double($0) * 5, time: time, originY: 0) }
}

func archived(_ placement: ROIAssociationPlacement, slice: Int = 0, of count: Int = 0, time: Int = 0,
              originX: Double = 0, spacing: Double = 1) -> ROIAssociationItem {
    let source = ROIAssociationItem()
    source.name = "oval"
    source.typeCode = 9
    source.placement = placement
    source.archiveSliceCount = count
    source.image.index = slice
    source.image.temporalIndex = time
    source.image.hasImageOrigin = true
    source.image.imageOriginX = originX
    source.image.imageOriginY = 0
    source.image.pixelSpacingX = spacing
    source.image.pixelSpacingY = spacing
    source.hasRect = true
    source.points = [[3, 4]]
    return source
}

let series = stack(41)

// The 2D origin alone cannot tell the images of a parallel stack apart.
let sharedOrigin = ROIAssociation.plan(sources: [archived(.identity)], targets: series)
precondition(!sharedOrigin.canApply)
precondition(sharedOrigin.bindings[0].status == .ambiguous)

// A .roi file goes on the displayed image, wherever it was saved.
let onDisplayed = ROIAssociation.plan(sources: [archived(.displayedImage), archived(.displayedImage)],
                                      targets: series, displayedIndex: 7)
precondition(onDisplayed.canApply, onDisplayed.summary)
precondition(onDisplayed.bindings.allSatisfy { $0.targetIndex == 7 && !$0.reoriented })
precondition(onDisplayed.bindings[0].points == [[3, 4]])

// ... including one saved on another acquisition, with another origin and spacing.
let template = ROIAssociation.plan(sources: [archived(.displayedImage, originX: 123.4, spacing: 0.5)],
                                   targets: series, displayedIndex: 40)
precondition(template.canApply, template.summary)
precondition(template.bindings[0].targetIndex == 40)

// With no image displayed there is nowhere to put it.
let nowhere = ROIAssociation.plan(sources: [archived(.displayedImage)], targets: series)
precondition(!nowhere.canApply)
precondition(nowhere.bindings[0].status == .insufficient)
precondition(nowhere.bindings[0].targetIndex == -1)

// A .rois_series archive laid out like the open series goes image by image,
// phase by phase.
let cine = stack(41) + stack(41, time: 1)
let slots = ROIAssociation.plan(
    sources: [archived(.seriesSlot, slice: 12, of: 41),
              archived(.seriesSlot, slice: 40, of: 41, time: 1)],
    targets: cine)
precondition(slots.canApply, slots.summary)
precondition(slots.bindings[0].targetIndex == 12)
precondition(slots.bindings[1].targetIndex == 41 + 40)

// Another number of images: the position means nothing, and nothing is applied.
let otherCount = ROIAssociation.plan(sources: [archived(.seriesSlot, slice: 12, of: 30)], targets: series)
precondition(!otherCount.canApply)
precondition(otherCount.bindings[0].status == .geometryMismatch)
precondition(otherCount.bindings[0].targetIndex == -1)
precondition(otherCount.summary.contains("30") && otherCount.summary.contains("41"), otherCount.summary)

// A whole volume of them: the first problems are written out and the rest counted,
// so that the alert fits the screen.
let volume = ROIAssociation.plan(sources: (0..<30).map { archived(.seriesSlot, slice: $0, of: 30) }, targets: series)
precondition(!volume.canApply && volume.bindings.count == 30)
let volumeLines = volume.summary.split(separator: "\n")
precondition(volumeLines.count == ROIAssociationPlan.problemsListed + 1, volume.summary)
precondition(volumeLines[0].hasPrefix("ROI 1: ") && volumeLines.last!.contains("30 of 30 ROI(s) could not be placed"), volume.summary)
precondition(otherCount.summary.split(separator: "\n").count == 1, "one problem is one line")

// A phase the open series does not have.
let otherPhase = ROIAssociation.plan(sources: [archived(.seriesSlot, slice: 0, of: 41, time: 3)], targets: cine)
precondition(!otherPhase.canApply)
precondition(otherPhase.bindings[0].status == .missingReference)

// The same number of images with another pixel spacing: the archive is placed
// by its layout all the same, and the binding carries both spacings for the
// warning the viewer shows after the import.
let otherSpacing = ROIAssociation.plan(sources: [archived(.seriesSlot, slice: 12, of: 41, spacing: 0.5)],
                                       targets: series)
precondition(otherSpacing.canApply, otherSpacing.summary)
precondition(otherSpacing.bindings[0].status == .mapped && otherSpacing.bindings[0].targetIndex == 12)
precondition(otherSpacing.bindings[0].spacingChanged)
close(otherSpacing.bindings[0].savedPixelSpacingX, 0.5); close(otherSpacing.bindings[0].savedPixelSpacingY, 0.5)
close(otherSpacing.bindings[0].openPixelSpacingX, 1); close(otherSpacing.bindings[0].openPixelSpacingY, 1)
precondition(!slots.bindings.contains { $0.spacingChanged }, "the same spacing is no change")

// A radiograph read at 0.125 mm, with ROIs saved on it when it read 0.124 mm
// (a calibration, a magnification factor) or on a 0.25 mm image.
func detector(_ spacing: Double, index: Int = 0) -> ROIAssociationImage {
    let image = ROIAssociationImage()
    image.index = index
    image.seriesInstanceUID = "1.2.dx"
    image.rows = 3480
    image.columns = 4248
    image.pixelSpacingX = spacing
    image.pixelSpacingY = spacing
    image.imagePosition = [0, 0, 0]
    image.imageOrientation = [1, 0, 0, 0, 1, 0]
    image.hasImageOrigin = true
    return image
}
let plate = [detector(0.125)]
for saved in [0.124, 0.25] {
    let calibrated = ROIAssociation.plan(sources: (0..<9).map { _ in archived(.seriesSlot, slice: 0, of: 1, spacing: saved) },
                                         targets: plate)
    precondition(calibrated.canApply, "\(saved) -> 0.125: \(calibrated.summary)")
    precondition(calibrated.bindings.count == 9 && calibrated.bindings.allSatisfy { $0.targetIndex == 0 && $0.spacingChanged })
    close(calibrated.bindings[8].savedPixelSpacingX, saved); close(calibrated.bindings[8].openPixelSpacingY, 0.125)
    precondition(calibrated.bindings[0].points == [[3, 4]], "the planner does not move the points; the viewer places them")

    // A .roi file on the displayed image, and a .rois_series of another
    // number of images placed by the origin only one image has.
    let flat = ROIAssociation.plan(sources: [archived(.displayedImage, spacing: saved)], targets: plate, displayedIndex: 0)
    precondition(flat.canApply && flat.bindings[0].spacingChanged, flat.summary)
    let byOriginOnly = ROIAssociation.plan(sources: [archived(.seriesSlot, slice: 4, of: 7, spacing: saved)], targets: plate)
    precondition(byOriginOnly.canApply && byOriginOnly.bindings[0].targetIndex == 0 && byOriginOnly.bindings[0].spacingChanged,
                 byOriginOnly.summary)
}

// Within the tolerance (0.04%) there is nothing to say.
let rounding = ROIAssociation.plan(sources: [archived(.seriesSlot, slice: 0, of: 1, spacing: 0.12505)], targets: plate)
precondition(rounding.canApply && !rounding.bindings[0].spacingChanged)
precondition(ROIAssociation.spacingDiffers(0.124, 0.124, 0.125, 0.125))
precondition(!ROIAssociation.spacingDiffers(0.12505, 0.125, 0.125, 0.125))
precondition(ROIAssociation.spacingDiffers(0.125, 0.25, 0.125, 0.125), "one axis is enough")
precondition(!ROIAssociation.spacingDiffers(0, 0, 0.125, 0.125), "an unknown spacing differs from none")

// A JSON document names its image: there another spacing is another image,
// and the document is refused.
let strict = item(name: "json", sop: "sop-a", z: 0)
strict.image.pixelSpacingX = 0.5
strict.image.pixelSpacingY = 0.5
let strictPlan = ROIAssociation.plan(sources: [strict], targets: targets)
precondition(!strictPlan.canApply && strictPlan.bindings[0].status == .geometryMismatch, strictPlan.summary)
precondition(strictPlan.summary.contains("pixel spacing of 0.5000 x 0.5000 mm") && !strictPlan.bindings[0].spacingChanged,
             strictPlan.summary)
let document = ROIInterchangeSeries()
document.seriesInstanceUID = "1.2.dx"
let documentImage = ROIInterchangeImage()
documentImage.sopInstanceUID = "dx-1"
documentImage.pixelSpacingX = 0.124
documentImage.pixelSpacingY = 0.124
let documentROI = ROIInterchangeROI()
documentROI.name = "field"
documentROI.points = [NSValue(point: NSPoint(x: 3, y: 4))]
documentImage.rois = [documentROI]
document.images = [documentImage]
let openSeries = ROIInterchangeSeries()
openSeries.seriesInstanceUID = "1.2.dx"
let openImage = ROIInterchangeImage()
openImage.sopInstanceUID = "dx-1"
openImage.pixelSpacingX = 0.125
openImage.pixelSpacingY = 0.125
openSeries.images = [openImage]
let documentPlan = ROIAssociation.plan(document: document, against: openSeries)
precondition(!documentPlan.canApply && documentPlan.bindings[0].status == .geometryMismatch, documentPlan.summary)
precondition(documentPlan.summary.contains("0.1240 x 0.1240 mm but the open image has 0.1250 x 0.1250 mm"), documentPlan.summary)
openImage.pixelSpacingX = 0.124
openImage.pixelSpacingY = 0.124
precondition(ROIAssociation.plan(document: document, against: openSeries).canApply, "the same spacing is the same image")

// A document written and read back: on its own series the points in pixels are the same; on a coronal series the
// centre of a pixel stays the centre of a pixel, also in a document written before, whose patient points lie half a
// pixel past the ROI.
func written(_ iop: [Double], uid: String, rois: Bool) -> ROIInterchangeSeries {
    let series = ROIInterchangeSeries()
    series.seriesInstanceUID = "1.2." + uid
    series.frameOfReferenceUID = "1.2.for"
    series.images = (0..<8).map { i in
        let image = ROIInterchangeImage()
        image.index = i; image.sopInstanceUID = uid + "-\(i)"; image.rows = 8; image.columns = 8
        image.pixelSpacingX = 0.977; image.pixelSpacingY = 0.977
        image.imageOrientation = iop
        image.imagePosition = iop[4] == 1 ? [0, 0, Double(i) * 0.977] : [0, Double(i) * 0.977, 0]
        return image
    }
    if rois {
        let line = ROIInterchangeROI()
        line.name = "row"; line.typeCode = ROIInterchangeType.length.rawValue
        line.points = [NSValue(point: NSPoint(x: 1.5, y: 5.5)), NSValue(point: NSPoint(x: 6.5, y: 5.5))]
        line.patientPoints = [[0.977, 5 * 0.977, 2 * 0.977], [6 * 0.977, 5 * 0.977, 2 * 0.977]]
        series.images[2].rois = [line]
    }
    return series
}
let rowSeries = written([1, 0, 0, 0, 1, 0], uid: "rows", rois: true), coronalSeries = written([1, 0, 0, 0, 0, 1], uid: "cor", rois: false)
let rowData = try ROIInterchange.encode(rowSeries, generator: nil)
var earlier = try JSONSerialization.jsonObject(with: rowData) as! [String: Any]
precondition(earlier.removeValue(forKey: "positionRevision") as? Int == 2, "the document says how its millimetres were worked out")
var earlierImages = earlier["images"] as! [[String: Any]]
var earlierROIs = earlierImages[0]["rois"] as! [[String: Any]]
earlierROIs[0]["pointsPatient"] = (earlierROIs[0]["pointsPatient"] as! [[Double]]).map { [$0[0] + 0.977 / 2, $0[1] + 0.977 / 2, $0[2]] }
earlierImages[0]["rois"] = earlierROIs
earlier["images"] = earlierImages
for data in [rowData, try JSONSerialization.data(withJSONObject: earlier)] {
    let read = try ROIInterchange.decode(data)
    let own = ROIAssociation.plan(document: read, against: rowSeries), across = ROIAssociation.plan(document: read, against: coronalSeries)
    precondition(own.canApply && own.bindings[0].targetIndex == 2 && own.bindings[0].points == [[1.5, 5.5], [6.5, 5.5]], own.summary)
    precondition(across.canApply && across.bindings[0].targetIndex == 5, across.summary)
    for (point, expected) in zip(across.bindings[0].points, [[1.5, 2.5], [6.5, 2.5]]) { close(point[0], expected[0]); close(point[1], expected[1]) }
}

// The warning: one line per file, pair of spacings and way of placing.
let posix = Locale(identifier: "en_US_POSIX")
let qc = ROISpacingChange(fileName: "QC.rois_series", savedPixelSpacingX: 0.124, savedPixelSpacingY: 0.124,
                          openPixelSpacingX: 0.125, openPixelSpacingY: 0.125, keptPixels: true)
var ct = qc
ct.fileName = "Template.roi"
ct.savedPixelSpacingX = 0.25; ct.savedPixelSpacingY = 0.25
ct.keptPixels = false
let notes = ROIAssociation.spacingNotes([qc, qc, qc, ct], locale: posix)
precondition(notes.count == 2, "\(notes)")
precondition(notes[0] == "QC.rois_series: 0.1240 x 0.1240 mm in the file, 0.1250 x 0.1250 mm in the open image. The ROIs stay on the same pixels, as the image has no position in the patient.", notes[0])
precondition(notes[1] == "Template.roi: 0.2500 x 0.2500 mm in the file, 0.1250 x 0.1250 mm in the open image. The ROIs keep their size and position in millimetres.", notes[1])
precondition(ROIAssociation.spacingNotes([], locale: posix).isEmpty)
// A pasted ROI has no file: its line says where it was copied and pasted.
var pastedDX = qc
pastedDX.fileName = ""
var pastedCT = ct
pastedCT.fileName = ""
let pastedNotes = ROIAssociation.spacingNotes([pastedDX, pastedCT], locale: posix)
precondition(pastedNotes == ["Copied at 0.1240 x 0.1240 mm, pasted on an image of 0.1250 x 0.1250 mm. The ROIs stay on the same pixels, as the image has no position in the patient.",
                             "Copied at 0.2500 x 0.2500 mm, pasted on an image of 0.1250 x 0.1250 mm. The ROIs keep their size and position in millimetres."],
             "\(pastedNotes)")
precondition(ROIAssociation.spacingNotes([qc], locale: Locale(identifier: "pt_BR"))[0].contains("0,1240 x 0,1240"),
             "the decimals are the user's")

// Another number of images, but an origin only one image has, still places it.
let uniqueOrigin = ROIAssociation.plan(sources: [archived(.seriesSlot, slice: 9, of: 30)],
                                       targets: [axial("u0", index: 0, z: 0, originY: 0),
                                                 axial("u1", index: 1, z: 5, originY: 5)])
precondition(uniqueOrigin.canApply, uniqueOrigin.summary)
precondition(uniqueOrigin.bindings[0].targetIndex == 0)

// Reimport of the same identity stays mapped; the planner does not consume targets.
let again = ROIAssociation.plan(sources: [item(name: "line", sop: "sop-a", z: 0)], targets: targets)
precondition(again.canApply && again.bindings[0].targetIndex == 0)

// Mixed batch: one unique and one missing. Nothing is applied.
let mixed = ROIAssociation.plan(
    sources: [item(name: "ok", sop: "sop-a", z: 0),
              item(name: "bad", sop: "nope", z: 0)],
    targets: targets)
precondition(!mixed.canApply)
precondition(mixed.bindings[0].status == .mapped)
precondition(mixed.bindings[1].status == .missingReference)

print("PASS: SOP/frame/time identity, reversed files, homonyms, missing and ambiguous refs, origin fallback, archive placement, reimport, archive spacing changes placed and noted, JSON spacing refused, JSON of now and of before placed by its pixels")
'''
with tempfile.TemporaryDirectory(prefix='horos-roi-assoc-') as d:
    p = Path(d)
    (p / 'main.swift').write_text(code)
    subprocess.run([
        'xcrun', 'swiftc', *isix_modules.module_flags('IsiXROI', p / 'modules'),
        str(root / 'Horos/Sources/ROIIntersliceGeometry.swift'),
        str(root / 'Horos/Sources/ROIInterchange.swift'),
        str(root / 'Horos/Sources/ROIArchiveFormat.swift'),
        str(root / 'Horos/Sources/ROIAssociation.swift'),
        str(p / 'main.swift'), '-o', str(p / 'test')
    ], check=True)
    subprocess.run([str(p / 'test')], check=True)
