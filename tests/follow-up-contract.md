# Manual CT follow-up

The links of a visit pair and the assessments of response are journals, one
JSON file each in `Lesion Follow-up.noindex` of the folder of the local database,
readable by their owner alone. The received measurement reports, the reviews of
their rulers and the Tracking UIDs are in `LinearReports.noindex` beside it. For
the exams of a disc that is browsed, both are in the default database, since the
copy of the disc goes away with it. A journal that an earlier version kept in the
preferences, under `IsiX.FollowUp.v1.` or `IsiX.CTResponse.v1.`, moves to its file
when it is opened, and leaves the preferences once the file is confirmed. Those
keys are left out of the reset, the export and the import of the preferences.
A journal that cannot be read is reported and never written over.

Nothing that can be corrected later leads to a journal. The visit-pair journal
is named by the Study and Series Instance UIDs and the temporal position of its
two visits, in the order of their dates, and is turned when a corrected date
changes that order. One named by the patient ID and the dates, as before, takes
the present name when the pair is opened. The optional source map associates each
entry of its opaque revision lists with a fingerprint of the study, series,
temporal position, SOP instance, one-based frame and persistent ROI UUID. Links,
readings of response and reviewed rulers of reports whose fingerprint had the
patient ID follow their ROI to the present one. The geometry and native measurement
participate in the revision, while display labels and viewer order do not.
Resolution requires the same CT identity checks as the comparison panel.
No patient name, report text or raw image is added to the journals.

Each exam is one visit. The series the panel is opened from stands for its exam.
Of another exam with several series open, the only one with ROIs or masks is
taken, and otherwise the panel offers the series in place of the intervals and
waits for a choice. The panel names the series of both visits of the interval.

A pair takes the track its measurements have in the interval before or after,
whichever was confirmed first. When these differ, confirming the pair again
offers to give the lesion one track in every stored journal, with its types,
categories and undo. The track of an imported report prevails, then that of an
exported one. Two imported tracks, or two tracks that one journal has for
different lesions, are refused with the reason.

An old entry can be upgraded only if every digest matches one unique source
on the corresponding visit. A missing identifier or a changed digest leaves
the stored entry in place for manual association. A revision change retains
the track but prevents calculation until review. The existing undo journal
stores edits of links and measurement choices. Guided copies retain source
and destination revisions, registration algorithm, row-major transform and
manual offset in millimetres. The host ROI undo entry removes the derived
association, and redo can propose it again.

The report selection names one revision per side and a manually chosen
measurement type and category. Linear measures use mm, areas use mm² and
volumes use mL. The viewer converts its native cm and cm² to mm and mm²
before comparison. Different types cannot be compared. Missing measurements
have no numeric value. Copy uses the current localized numbers, dates in
year-month-day order and an explicit sign for deltas. A zero denominator
omits the percentage. The preview is discarded if any input changes.

## Assisted time point response

The supported profile follows [RECIST 1.1, sections 3.1 and 4.2–4.4, table 1](https://recist.eortc.org/wp-content/uploads/sites/4/2015/03/RECISTGuidelines.pdf)
and the [committee clarifications on paired organs and lymph nodes](https://recist.eortc.org/recist-1-1/),
consulted 2026-12-22. The calculations concern synthetic, explicitly selected
inputs. They do not establish clinical efficacy or best overall response.

| Source | Input or condition | Expected result | Focused test |
| --- | --- | --- | --- |
| §3.1, §4.2 | CT thickness up to 5 mm, non-nodal long axis at least 10 mm, nodal short axis at least 15 mm | Up to five, two per organ group across both sides | baselineLimits |
| §4.3.1 | Non-nodal disappearance and all nodes below 10 mm | Target CR | targetThresholds |
| §4.3.1 | Increase at least 20% and 5 mm from previous nadir | Target PD before considering PR | targetThresholds |
| §4.3.1 | The same increase of a node that stayed below 10 mm in a complete response, with the other targets absent or not evaluated | Target PD. Below that increase NE, neither PR nor SD | targetThresholds |
| §4.3.1 | At least 30% below baseline without PD | Target PR | targetThresholds |
| §4.3.2 | Present and too small selected explicitly | Use 5 mm only for this state | targetThresholds |
| §4.4.1 | Unequivocal new disease, non-target PD or target PD | PD even if another component is missing | timePointTable |
| §4.4.1 | Target CR, no new disease | CR with non-target CR, PR with persistence or unknown non-target status | timePointTable |
| §4.4.1 | No PD and no new disease, other target status | PR, SD or NE as applicable | timePointTable |
| §4.4.2 | Missing target | No complete sum or nadir update | episodeRevisions |
| §4.3.1 | Target of 40 mm gone from the later exam, another unchanged at 40 mm | Sum 80 → 40 mm, PR | targetGoneFromTheLaterExam |

Indeterminate new lesions, possible reappearance after complete response (a
target that had disappeared is present again, whatever the sum) and a zero
nadir needing percentage comparison require explicit resolution outside this
limited profile. An episode without eligible baseline targets has no
table 1 response. Merged, split and locally treated lesions are unsupported.
The user explicitly selects the baseline and organ grouping. Only complete,
eligible sums enter the nadir, in visit date order. A changed episode replaces
no historical review and requires a fresh review of the result. A calculation is
stored when its preview is confirmed, as one reviewed revision. Cancel stores
nothing. An earlier version stored it before the preview: one it left unreviewed
is shown in the saved findings, where it can be deleted.

Every target of the earlier exam is listed, and in an episode that goes on every
one of its baseline, whether or not the later exam has a measurement of it. One
without is a linear measurement of the earlier exam that no measurement of the
later one is linked to: a target of the interval before, or any of at least 10
mm that was not reviewed as a non-target. The reader says that it disappeared,
was not assessed or is not a target. An absent ROI is never read as a lesion
that is gone. Nothing is calculated while a target has no organ and state, or is
linked without being reviewed as a target in both exams, and the panel names it.
A target of the interval before whose new pair has no category yet is one of
these. A pair reviewed as a non-target is not. The reading of such a target
keeps the revision of its last measurement and is marked as having none of its
own. It stands while that measurement does and no measurement of the later exam
is linked to it.

The journal of response is found by the exams it holds, never by the patient's
identity. It must hold one of the open exams. Among several, first comes the one
with both visits of the interval, then the one the later visit would continue,
and then the one with the latest visit. A visit takes the corrected date of its
exam as long as the order of the visits stays the same. Otherwise the episode is
kept as it was calculated and cannot be continued.

## DICOM interchange

The application adapter uses the existing DicomData parser, presentation
state validation and Part 10 encoder. The host reads the archived source
header. It does not copy Pixel Data or private elements. Output is staged
next to the destination, validated and moved without replacing another file.

| Feature | Attribute | Origin and limitation |
| --- | --- | --- |
| Grayscale source | Referenced Series and Image Sequences | One SOP, optionally restricted to the selected one-based frame |
| Linear window | Softcopy VOI LUT Sequence | Current center and width, no palette or nonlinear LUT |
| Orientation | Image Rotation, Image Horizontal Flip | Quarter turns and horizontal flip |
| View | Displayed Area, Presentation Pixel Magnification Ratio | Native pixel bounds, one-based inclusive corners after spatial transform |
| Annotations | Graphic and Text Object Sequences | Image-relative PIXEL units, text anchor and representable unfilled geometry |
| Report | Comprehensive SR, TID 1500 | Complete and unverified, no clinical signature |
| Measurement | TID 1501, 300, 320 | Tracking text and UID, one linear NUM with UCUM mm, INFERRED FROM SCOORD POLYLINE, SELECTED FROM IMAGE |

The graphics convention follows [PS3.3 C.10.5](https://dicom.nema.org/medical/dicom/current/output/chtml/part03/sect_C.10.5.html)
and the area follows [C.10.4](https://dicom.nema.org/medical/dicom/current/output/chtml/part03/sect_C.10.4.html).
Screen transformations never enter graphic coordinates. The linear profile
uses [PS3.16 templates](https://dicom.nema.org/medical/dicom/current/output/chtml/part16/chapter_A.html#sect_TID_1500)
and [PS3.5 UID syntax](https://dicom.nema.org/medical/dicom/current/output/chtml/part05/chapter_9.html).
Graphic Data is FL, so each coordinate of a report is the 32-bit value nearest
to the ruler's own, up to 0.00003 pixel away in an image of 1024 pixels. The
ruler and its stored copy must both agree with the reported distance within the
larger of 0.0001 mm and 0.001 percent. The 64 × 64 synthetic fixture uses
coordinates that FL holds exactly and expects them unchanged.

### Measurement reports and imported identities

The linear profile uses Comprehensive SR Storage, one study, a device
observer with a persistent generated Device Observer UID, a complete,
preliminary and unverified report, and current requested procedure evidence.
The content tree uses these codes from [PS3.16, TID 1500 and TID 1501](https://dicom.nema.org/medical/dicom/current/output/chtml/part16/chapter_A.html#sect_TID_1500)
and [CID 7470](https://dicom.nema.org/medical/dicom/current/output/chtml/part16/sect_CID_7470.html),
consulted 2026-12-22.

| Content | Code and relationship |
| --- | --- |
| Imaging Measurement Report | DCM 126000, root CONTAINER with DCMR 1500 |
| Observer | HAS OBS CONTEXT DCM 121005, device DCM 121007 and UID DCM 121012 |
| Imaging Measurements | CONTAINS DCM 126010 |
| Measurement Group | CONTAINS DCM 125007, one per reported track |
| Group context | HAS OBS CONTEXT DCM 112039 TEXT and DCM 112040 UIDREF |
| Two-point measurement | CONTAINS NUM, SCT 410668003 length, 103339001 long axis or 103340004 short axis |
| Region | INFERRED FROM SCOORD, DCM 111030 POLYLINE in native pixel coordinates |
| Source | SELECTED FROM IMAGE with references matching the evidence |

The closed profile omits qualifiers, inferred diagnoses, aggregate measures,
nonlinear geometry and alternate encodings. Unknown semantic content in a
measurement or a conflicting unit rejects the transaction. The source's
native pixel-edge coordinates are passed through once. The top-left edge is
zero and the centre of the first pixel is (0.5, 0.5). Absolute dates and the
birth date are copied from the archived header, without converting to a local
calendar. A reviewed general ruler exports as length until its axis is chosen.

The local database keeps the original bytes of an accepted external report,
an index of document revisions and a bijection of Tracking UID to local track.
The local UUID never dictates the DICOM UID syntax. An exact SOP UID and byte
digest replay changes nothing. The same UID with other bytes is a conflict.
For a given tracked occurrence, its successor in the same study must explicitly
reference the last document. A later study creates another occurrence. An
ambiguous association or a different patient is refused. Each new export
generates new series and SOP UIDs and references the previous report when
present. Sharing an identifier label has no effect on identity.

The import preview shows the measurement and whether the exact image can be
resolved in an open CT viewer. Import preserves the received measurement as
pending. Local confirmation materializes a ruler only after validating its
endpoints, physical length, patient, study, series, SOP and frame. A missing
source can be opened later before review. Generic reports, KOS and legacy
annotation support are independent of this profile.

### Focused reproduction

Use the development build and a Python environment containing pydicom 3 and
numpy. Use an empty temporary fixture directory outside the checkout. The
viewer probe clones the app into a new directory with its own database,
preferences and synthetic studies. It checks the real clipboard on the local
machine and restores the snapshot when the copied preview still matches.

```sh
python3 tools/generate-registration-fixture.py --follow-up /tmp/synthetic-follow-up
python3 tools/exercise-native-registration.py --app build/Development/HorosDevelopment.app --fixture /tmp/synthetic-follow-up follow-up
python3 tools/run-tests.py 'test-dicom-derived-documents.py'
```

The DICOM test builds its own 64 × 64 oblique anisotropic images, deliberately
distinct study and SOP UIDs, a third frame, and external reports with pydicom.
A 1024 × 1024 source checks rulers with fractional coordinates past 256 and 512.
The independent checks inspect the output tree, exact coordinates, device
context and successor references, verify source hashes and run the local
IOD validator. The AppKit probe separately uses the real archive, follow-up,
ROI undo, measurement choices, summary preview and report actions.
