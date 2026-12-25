# Teaching copy protection

CaseAnon by Oleksandr Berezovskyi inspired this workflow. Its MIT notice is
preserved in the application's third-party attribution. The native policy
uses a recursive allowlist for local teaching copies. The separate
selected-field editor retains its root-only contract.

## Scope and limits

[DICOM PS3.15 Annex E](https://dicom.nema.org/medical/dicom/current/output/chtml/part15/chapter_E.html)
describes attribute confidentiality profiles and the limits of metadata
cleaning. This workflow makes no claim of conformity to a complete profile,
of clinical suitability, or of safe disclosure. Patient Identity Removed
remains NO. A human must review the images and the remaining metadata and
exclude unsuitable series before creating cases. Sharing them would require
a separate review of purpose, recipients and reidentification risk.

| Data | Expected treatment |
| --- | --- |
| Patient | Replace name and ID with the selected local case label. Empty sex and birth date by default. Never persist the source-to-case lookup. |
| Age | Only on explicit request and with usable study and birth dates, calculate age from the source dates and shift the birth date. Ignore any supplied age string. Missing dates must never produce an invented age. |
| Dates | Use one randomly selected nonzero day offset per patient and job. Maintain intervals between valid study dates. Shift the start of a radiopharmaceutical by the same days. Preserve time of day, fractional precision and UTC offsets only for supported date-time formats, and the study, series, acquisition, content and injection times only when each is a valid time of day. Reject arbitrary numeric suffixes. |
| Weight | Only on explicit request, and when it is a plausible number of kilograms. Without it, the SUV of a PET copy needs the weight to be typed. |
| PET quantification | Keep Units, SUV Type and Decay Correction when each is a standard term, the UTC offset of the object when valid, and the dose, half-life and start of the radiopharmaceutical, without its names and codes. The SUV of the copy, with the weight, is that of the original. Remove a malformed value of the injection instead of refusing the image. Remove the unit with an SUV Type that is not standard or not readable: without the type, the values would be read as SUV by body weight. A scale in a private field, as that of images in counts, is lost. The preview names the series that have SUV and whose copies will not. |
| Identity and references | Generate new study, series, instance, frame of reference and related instance UIDs in a single per-patient map. References may precede their targets. Refuse conflicting roles or parents and release new mappings when the file fails. References to excluded objects may have no target in the copy. Class UIDs and transfer syntax retain their meanings. Never relink a reference to its original. |
| Series | Keep the phase that Scan Options states for a cardiac acquisition (TP and two digits), which the import separates the series of one Series Instance UID by, and remove any other text of the field. Refuse, with the reason in the preview, series whose copies the import would join in one, such as those told apart only by their descriptions. |
| Comments and text | Discard descriptions, source comments, names, addresses, free text, private blocks, the source preamble and private file meta. The caller must separately exclude database comments. Only controlled codes, numeric fields and approved replacements may pass. |
| Geometry | Keep selected image measurements, spatial transforms, dimensions and functional groups. Check multiplicities and the number of per-frame groups. Refuse attribute pointers to private or missing tags. Replace stack labels with local identifiers. Keep the detector information of nuclear medicine, whose items can be the only place that states the position and orientation of the slices, without its texts and codes. Refuse, with the reason in the preview, an image whose stated orientation cannot be kept: the copy would not tell left from right. Keep View Position when it is a standard view, and Patient Orientation when each of its two values names at most one direction of each axis; remove any other text. Inspect the full dataset, including fields after Pixel Data. Remove unrelated sequences or apply the policy in every retained item. |
| Images | Keep the declared native pixel matrix with its required final padding, or the original encapsulated fragments. Validate nonempty offset tables against fragment boundaries. Refuse opaque color and display lookup tables. The writer cannot remove recognizable anatomy, burned-in text or identifiers inside image payloads. An absent or negative Burned In Annotation flag cannot establish safety. |
| Documents | Exclude reports, PDF, presentation states and key-object notes by class or modality. Reject unsupported objects and unverified copies. |

The writer is deliberately conservative. Unsupported VRs, incompatible
syntax, unrecognized mandatory codes, invalid UIDs, excessive nesting or
readback failures can exclude legitimate studies. Optional metadata can be
lost. Modality-specific processing, exact chronology and full IOD conformance
are outside this contract. Date intervals, acquisition parameters, age and
pixels can still identify or correlate an individual. Case labels must
themselves be free of personal information.

The checks use the native length and padding conventions in
[PS3.5 chapter 8](https://dicom.nema.org/medical/dicom/current/output/chtml/part05/chapter_8.html)
and the encapsulated item layout in
[PS3.5 section A.4](https://dicom.nema.org/medical/dicom/current/output/chtml/part05/sect_A.4.html).
They cannot distinguish identifiers embedded in the declared image payload
or arbitrary values disguised as otherwise valid measurements. Retained tag
targets do not prove clinical correctness of a dimension organization.

## Focused verification

Run `python3 tests/test-teaching-case-protection.py` with the application's
built DCMTK, pydicom 3 and NumPy. Set `HOROS_TEST_DCMTK_INSTALL` to the
DCMTK installation directory for a build outside the default tree. Use
`HOROS_PYTHON` to select a Python with the fixture dependencies.

The program invokes the production Swift policy and DCMTK adapter and
uses pydicom to check the copies independently. It covers native, deflated
and RLE transfer syntaxes, multiple character sets, an enhanced multiframe
geometry fixture, references across files, two study dates and distinct
case contexts, the geometry of a nuclear medicine reconstruction, and the view
and orientation of a mammogram. It compares the SUV of a PET in activity
concentration with that of its copy, also when its text is padded with NULs, checks the phases of a cardiac series, and checks the warning for one in counts and for one with a malformed dose. Cases include odd native pixel length, basic and extended
offset tables, extra binary payloads, invalid time components, UID role
collisions and failed-file retry. Truncated, unknown and malformed attributes, documents and
existing destinations must leave no new output. The originals must retain
their hashes. These checks concern files. The caller verifies complete series
and database links before reporting success.

Run `python3 tests/test-anonymization-diagnostics.py --empty-sequences`
to check that the selected-field editor still preserves unselected content.
