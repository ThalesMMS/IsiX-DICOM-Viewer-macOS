#!/usr/bin/env python3
"""Patient-space ROI reorientation: axial/coronal/sagittal, oblique, spacing, parse vs transform."""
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

func image(sop: String?, z: Double, iop: [Double], ipp: [Double],
           spacingX: Double = 1, spacingY: Double = 1, rows: Int = 256,
           time: Int = 0, index: Int = 0) -> ROIAssociationImage {
    let image = ROIAssociationImage()
    image.index = index
    image.temporalIndex = time
    image.sopInstanceUID = sop
    image.frame = 0
    image.seriesInstanceUID = "1.2.series"
    image.frameOfReferenceUID = "1.2.for"
    image.rows = rows
    image.columns = 256
    image.pixelSpacingX = spacingX
    image.pixelSpacingY = spacingY
    image.imagePosition = ipp
    image.imageOrientation = iop
    image.hasImageOrigin = true
    if iop.count == 6, ipp.count == 3 {
        image.imageOriginX = ipp[0]*iop[0] + ipp[1]*iop[1] + ipp[2]*iop[2]
        image.imageOriginY = ipp[0]*iop[3] + ipp[1]*iop[4] + ipp[2]*iop[5]
    }
    return image
}

func lengthItem(sop: String?, points: [[Double]], patient: [[Double]], iop: [Double], ipp: [Double]) -> ROIAssociationItem {
    let item = ROIAssociationItem()
    item.name = "QA Length"
    item.typeCode = 5
    item.image = image(sop: sop, z: ipp[2], iop: iop, ipp: ipp)
    item.points = points
    item.patientPoints = patient
    return item
}

let axialIOP = [1.0, 0, 0, 0, 1.0, 0]
let coronalIOP = [1.0, 0, 0, 0, 0, -1.0]
let sagittalIOP = [0.0, 1.0, 0, 0, 0, -1.0]

let axial = image(sop: "sop-ax", z: 0, iop: axialIOP, ipp: [0, 0, 0], index: 0)
let coronal = image(sop: "sop-cor", z: 20, iop: coronalIOP, ipp: [0, 20, 50], index: 0)
let sagittal = image(sop: "sop-sag", z: 10, iop: sagittalIOP, ipp: [10, 0, 50], index: 0)

// A ROI's points count from the corner of the first pixel, whose centre is the image's
// position: the centre of pixel (10,20), its point (10.5, 20.5), is patient (10, 20, 0).
let axialSource = lengthItem(sop: "sop-ax",
                             points: [[10.5, 20.5], [40.5, 20.5]],
                             patient: [[10, 20, 0], [40, 20, 0]],
                             iop: axialIOP, ipp: [0, 0, 0])

// Same orientation: points unchanged.
let same = ROIAssociation.plan(sources: [axialSource], targets: [axial])
precondition(same.canApply)
precondition(!same.bindings[0].reoriented)
close(same.bindings[0].points[0][0], 10.5)
close(same.bindings[0].points[0][1], 20.5)

// Axial → coronal through Y=20. Origin (0,20,50), col −Z: row 50, columns 10 and 40, at their centres.
let toCoronal = ROIAssociation.plan(sources: [axialSource], targets: [coronal])
precondition(toCoronal.canApply)
precondition(toCoronal.bindings[0].reoriented)
close(toCoronal.bindings[0].points[0][0], 10.5)
close(toCoronal.bindings[0].points[0][1], 50.5)
close(toCoronal.bindings[0].points[1][0], 40.5)
close(toCoronal.bindings[0].points[1][1], 50.5)

// Return to the original axial orientation.
let back = ROIAssociation.plan(sources: [axialSource], targets: [axial])
precondition(back.canApply)
close(back.bindings[0].points[0][0], 10.5)
close(back.bindings[0].points[0][1], 20.5)

// Sagittal at X=10 contains the first point; second point X=40 is 30 mm off-plane.
let toSagittal = ROIAssociation.plan(sources: [axialSource], targets: [sagittal])
precondition(!toSagittal.canApply)
precondition(toSagittal.bindings[0].status == .orientationIncompatible)
precondition(!toSagittal.summary.lowercased().contains("json"))
precondition(!toSagittal.summary.lowercased().contains("parse"))

// Coronal that does not contain Y=20 (origin Y=0 → through-plane 20 mm).
let otherCoronal = image(sop: "sop-cor2", z: 0, iop: coronalIOP, ipp: [0, 0, 50], index: 0)
let missPlane = ROIAssociation.plan(sources: [axialSource], targets: [otherCoronal])
precondition(!missPlane.canApply)
precondition(missPlane.bindings[0].status == .orientationIncompatible)

// Spacing on the coronal target: x = 10/0.5 = 20, y = 50/2 = 25, plus the half pixel.
let spaced = image(sop: "sop-cor-sp", z: 20, iop: coronalIOP, ipp: [0, 20, 50],
                   spacingX: 0.5, spacingY: 2)
let spacedPlan = ROIAssociation.plan(sources: [axialSource], targets: [spaced])
precondition(spacedPlan.canApply)
precondition(spacedPlan.bindings[0].reoriented)
close(spacedPlan.bindings[0].points[0][0], 20.5)
close(spacedPlan.bindings[0].points[0][1], 25.5)

// A line along the centre of row 20, drawn on slice 3 of a stack, lies on the one coronal plane of that row, at the
// centre of the slice's row there, whatever the pixel size. The documents written before gave its patient points half
// a pixel past it, in x and in y: the points in pixels place it all the same.
for spacing in [0.977, 1.2] {
    let coronals = (0..<64).map { row in
        image(sop: "row-\(row)", z: 0, iop: [1, 0, 0, 0, 0, 1], ipp: [0, Double(row) * spacing, 0], spacingX: spacing, spacingY: 5, index: row)
    }
    for offset in [0, spacing / 2] {
        let line = lengthItem(sop: "slice-3", points: [[10.5, 20.5], [40.5, 20.5]],
                              patient: [10, 40].map { [Double($0) * spacing + offset, 20 * spacing + offset, 15] }, iop: axialIOP, ipp: [0, 0, 15])
        line.image.pixelSpacingX = spacing; line.image.pixelSpacingY = spacing
        let plan = ROIAssociation.plan(sources: [line], targets: coronals)
        precondition(plan.canApply && plan.bindings[0].targetIndex == 20, "\(spacing) mm: \(plan.summary)")
        close(plan.bindings[0].points[0][0], 10.5)
        close(plan.bindings[0].points[1][0], 40.5)
        close(plan.bindings[0].points[0][1], 3.5)
        close(plan.bindings[0].points[1][1], 3.5)
    }
}

// Another program's document may give the points in the patient and not the image's position: they place it.
let placedOnly = lengthItem(sop: "elsewhere", points: [[10.5, 20.5], [40.5, 20.5]], patient: [[10, 20, 0], [40, 20, 0]], iop: axialIOP, ipp: [0, 0, 0])
placedOnly.image.imagePosition = []
let byPatient = ROIAssociation.plan(sources: [placedOnly], targets: [coronal])
precondition(byPatient.canApply, byPatient.summary)
close(byPatient.bindings[0].points[0][0], 10.5)
close(byPatient.bindings[0].points[0][1], 50.5)

// Oblique: same plane as a tilted IOP, matched by IPP / SOP.
let obliqueIOP = [0.70710678118, 0.70710678118, 0, 0, 0, -1]
let oblique = image(sop: "sop-ob", z: 0, iop: obliqueIOP, ipp: [0, 0, 0], index: 0)
let obliqueItem = lengthItem(sop: "sop-ob",
                             points: [[4, 2], [8, 2]],
                             patient: [[2.828427, 2.828427, -2], [5.656854, 5.656854, -2]],
                             iop: obliqueIOP, ipp: [0, 0, 0])
let obliquePlan = ROIAssociation.plan(sources: [obliqueItem], targets: [oblique])
precondition(obliquePlan.canApply)
precondition(obliquePlan.bindings[0].targetIndex == 0)

// Frame association after reorientation: temporal index 1 is the only matching plane.
let corT0 = image(sop: "c0", z: 20, iop: coronalIOP, ipp: [0, 20, 50], time: 0, index: 0)
let corT1 = image(sop: "c1", z: 20, iop: coronalIOP, ipp: [0, 20, 50], time: 1, index: 0)
axialSource.image.temporalIndex = 1
let timed = ROIAssociation.plan(sources: [axialSource], targets: [corT0, corT1])
precondition(timed.canApply)
precondition(timed.bindings[0].targetIndex == 1)
axialSource.image.temporalIndex = 0

// Rectangle is refused on orientation change, not parsed as success.
let rect = ROIAssociationItem()
rect.name = "box"
rect.typeCode = 6
rect.hasRect = true
rect.image = image(sop: "sop-ax", z: 0, iop: axialIOP, ipp: [0, 0, 0])
rect.points = [[1, 2]]
rect.patientPoints = [[1, 2, 0]]
let rectPlan = ROIAssociation.plan(sources: [rect], targets: [coronal])
precondition(!rectPlan.canApply)
precondition(rectPlan.bindings[0].status == .orientationIncompatible)

print("PASS: axial round-trip, coronal reproject at the pixels' centres from new and old documents, sagittal refuse, spacing, oblique, frame, rect vs parse")
'''
with tempfile.TemporaryDirectory(prefix='horos-roi-reorient-') as d:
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
