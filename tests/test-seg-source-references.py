#!/usr/bin/env python3
"""Prove frame-level provenance refusal and multiframe round trips in the real SEG codec,
and that the series a segmentation was made from is read and written as PS 3.3 C.12.2 names it.
It also proves that an export is of the patient and the study of the open series, keeps what the object imported says
its segments are, numbers them from 1, and has no attribute missing for dciodvfy, the validator the application ships.

The second part needs a reader and a writer that are not this codec: objects written with
pydicom are imported, exported again, and the exports read back with pydicom."""
from pathlib import Path
import sys
sys.path.insert(0, str(Path(__file__).resolve().parent))
import isix_modules  # noqa: E402  - ROIInterchange.swift writes IsiXROI's ROIInterchangeDocument
import argparse
import subprocess
import tempfile
from python_with import interpreter_or_skip  # noqa: E402

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--baseline', help='run the original-API refusal case against a Git revision')
args = parser.parse_args()
setup = r'''
import Foundation
func expect(_ ok: Bool, _ reason: String) { if !ok { fatalError(reason) } }
let domain = "org.horos.test.seg-source.\(UUID().uuidString)"
let preferences = UserDefaults(suiteName: domain)!
defer { preferences.removePersistentDomain(forName: domain) }
let registry = VolumeSessionRegistry()
let volume = registry.open(identity: VolumeIdentity(studyInstanceUID:"1.2.3",seriesInstanceUID:"1.2.3.8",
    frameOfReferenceUID:"1.2.3.4",timeIndex:0,generation:0)!,owner:"viewer")!
let refs = ["1.2.3.10", "1.2.3.11"]
let geometry = DicomSEGGeometry(rows:2,columns:2,frames:2,spacingRow:1,spacingCol:1,sliceThickness:2,
    origin:[0,0,0],orientation:[1,0,0,0,1,0],frameOfReferenceUID:"1.2.3.4",frameOrigins:[[0,0,0],[0,0,2]])
let identity = DicomSEGIdentity(sopInstanceUID:"1.2.3.5",seriesInstanceUID:"1.2.3.6",studyInstanceUID:"1.2.3",
    frameOfReferenceUID:"1.2.3.4",sourceSOPInstanceUIDs:refs)
let segment = DicomSEGSegment(number:1,label:"Original",trackingUID:"1.2.3.7",color:(1,0,0),visible:true,
    kind:.binary,algorithm:"MANUAL",provenance:"synthetic",referencedSOPInstanceUIDs:refs,
    frames:[Data([1,1,1,1]),Data([1,1,1,1])],maximumFractionalValue:1)
var document = DicomSEGDocument(identity:identity,geometry:geometry,kind:.binary,segments:[segment],diagnoses:[],sourceBytes:nil)
let session = SEGViewerSession(volume:volume,sourceSOPInstanceUIDs:refs,preferences:preferences)
expect(session.load(try DicomSEGCodec.encode(document)) == nil, "valid classic source")
document.segments[0].label = "Wrong source"
document.segments[0].referencedSOPInstanceUIDs[0] = "9.8.7"
expect(session.load(try DicomSEGCodec.encode(document)) != nil, "per-frame foreign SOP accepted despite valid general list")
expect(session.snapshots[0].label == "Original", "refusal replaced current state")
print("PASS: frame provenance is checked independently of the general reference list")
'''
# The setup above is also run against revisions that know no class of a source. The one here is refused for the image it
# names, whose class is stated too, and not for want of it.
stated = r'''sourceSOPInstanceUIDs:refs,sourceSeries:[DicomSEGSourceSeries(seriesInstanceUID:"",
    instances:(refs+["9.8.7"]).map { DicomSEGSourceInstance(sopInstanceUID:$0,sopClassUID:"1.2.840.10008.5.1.4.1.1.2") })])
let segment ='''
multiframe = r'''
let enhancedCT = "1.2.840.10008.5.1.4.1.1.2.1"
func reference(_ uid: String, _ frames: [Int]) -> DicomSEGSourceReference {
    DicomSEGSourceReference(sopInstanceUID:uid,sopClassUID:enhancedCT,frameNumbers:frames)
}
document.segments = [segment]
document.segments[0].frameReferences = [[reference(refs[0],[]),reference("9.8.7",[])], [reference(refs[1],[])]]
expect(session.load(try DicomSEGCodec.encode(document)) != nil, "second SourceImage item escaped validation")
let uid = "1.2.3.20"
document.identity.sourceSOPInstanceUIDs = [uid]
document.segments[0].referencedSOPInstanceUIDs = [uid,uid]
document.segments[0].frameReferences = [[reference(uid,[1])], [reference(uid,[2])]]
let sourceSeriesUID = "1.2.3.8", segmentationSeriesUID = "1.2.3.6"
let partial = SEGViewerSession(volume:volume,sourceFrames:[1,2].map {
    SEGSourceFrame(sopInstanceUID:uid,frameNumber:$0,frameCount:4)!
},preferences:preferences,origins:[uid: DicomSEGSourceSeries(seriesInstanceUID:sourceSeriesUID,
    instances:[DicomSEGSourceInstance(sopInstanceUID:uid,sopClassUID:enhancedCT)])])
expect(partial.load(try DicomSEGCodec.encode(document)) == nil, "matching multiframe timepoint refused")
partial.rename(1,label:"Derived")
let derived = try partial.exportDerived()
let decoded = DicomSEGCodec.decode(derived)
expect(decoded.segments[0].frameReferences == document.segments[0].frameReferences, "derived SEG lost SOP class/frame numbers")
// The series the sources are of, which the viewer knows and the document did not state, with its
// instances under Referenced Instance Sequence: one item, one instance, and neither list empty.
let generalItems = DicomBinary.sequence(DicomBinary.parse(derived),0x0008,0x1115)
expect(generalItems.count == 1, "the derived SEG names \(generalItems.count) source series")
let general = generalItems[0]
expect(DicomBinary.string(general,0x0020,0x000E) == sourceSeriesUID, "the derived SEG names \(DicomBinary.string(general,0x0020,0x000E)) as its source series")
expect(decoded.identity.seriesInstanceUID != sourceSeriesUID && decoded.identity.seriesInstanceUID != segmentationSeriesUID,
    "the derived SEG is not in a series of its own")
let generalInstances = DicomBinary.sequence(general,0x0008,0x114A)
expect(generalInstances.count == 1 && DicomBinary.string(generalInstances[0],0x0008,0x1155) == uid
    && DicomBinary.string(generalInstances[0],0x0008,0x1150) == enhancedCT, "general reference lost the instance or its Enhanced CT SOP class")
expect(DicomBinary.sequence(general,0x0008,0x1140).isEmpty, "the instances are still under Referenced Image Sequence")
expect(decoded.identity.sourceSeries == [DicomSEGSourceSeries(seriesInstanceUID:sourceSeriesUID,
    instances:[DicomSEGSourceInstance(sopInstanceUID:uid,sopClassUID:enhancedCT)])], "source series not read back: \(decoded.identity.sourceSeries)")
try derived.write(to: URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("derived-frames.dcm"))
expect(partial.load(derived) == nil, "derived multiframe SEG cannot reopen")
document.segments[0].frameReferences[0] = [reference(uid,[1,3])]
expect(partial.load(try DicomSEGCodec.encode(document)) != nil, "out-of-timepoint frame accepted")
expect(partial.snapshots[0].label == "Derived", "bad frame import changed prior document")
document.segments[0].frameReferences[0] = [reference(uid,[0])]
expect(DicomSEGCodec.decode(try DicomSEGCodec.encode(document)).diagnoses.contains(.invalidSourceReference), "zero DICOM frame accepted")
document.segments[0].frameReferences = [[reference(uid,[])], [reference(uid,[])]]
expect(partial.load(try DicomSEGCodec.encode(document)) != nil, "whole object accepted in partial timepoint")
let complete = SEGViewerSession(volume:volume,sourceFrames:(1...4).map {
    SEGSourceFrame(sopInstanceUID:uid,frameNumber:$0,frameCount:4)!
},preferences:preferences)
expect(complete.load(try DicomSEGCodec.encode(document)) == nil, "whole object refused with every source frame open")
document.segments[0].frameReferences = [[reference(uid,[1,2])], [reference(uid,[3,4])]]
expect(complete.load(try DicomSEGCodec.encode(document)) == nil, "valid frame list refused")
expect(DicomSEGCodec.decode(try complete.exportDerived()).segments[0].frameReferences == document.segments[0].frameReferences,
    "multi-valued frame list changed")
expect(SEGSourceFrame(sopInstanceUID:uid,frameNumber:0,frameCount:4) == nil, "zero-based native ID leaked")
expect(SEGSourceFrame(sopInstanceUID:uid,frameNumber:5,frameCount:4) == nil, "invalid source frame accepted")
print("PASS: all SourceImage items, multiframe timepoint boundaries, whole-object references and derived frame identity")
'''
series = r'''
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
func file(_ name: String) -> Data { try! Data(contentsOf: folder.appendingPathComponent(name)) }
let ct = "1.2.840.10008.5.1.4.1.1.2", mr = "1.2.840.10008.5.1.4.1.1.4"
func instance(_ uid: String, _ sopClass: String) -> DicomSEGSourceInstance { DicomSEGSourceInstance(sopInstanceUID:uid,sopClassUID:sopClass) }
func origins(_ sopClass: String) -> [String: DicomSEGSourceSeries] {
    Dictionary(uniqueKeysWithValues: refs.map { ($0, DicomSEGSourceSeries(seriesInstanceUID:sourceSeriesUID,instances:[instance($0,sopClass)])) })
}
// An object another program wrote: the sources under Referenced Instance Sequence, of a series that
// is not the segmentation's.
let independent = DicomSEGCodec.decode(file("independent.dcm"))
expect(independent.diagnoses.isEmpty, "the independent SEG is diagnosed \(independent.diagnoses)")
expect(independent.identity.seriesInstanceUID == "1.2.3.60", "the segmentation's own series")
expect(independent.identity.sourceSeries == [DicomSEGSourceSeries(seriesInstanceUID:sourceSeriesUID,
    instances:[instance(refs[0],ct),instance(refs[1],ct)])], "Referenced Instance Sequence not read: \(independent.identity.sourceSeries)")
expect(independent.identity.sourceSOPInstanceUIDs == refs, "sources not read: \(independent.identity.sourceSOPInstanceUIDs)")
let other = SEGViewerSession(volume:volume,sourceSOPInstanceUIDs:refs,preferences:preferences)
let refusal = other.load(file("independent.dcm"))
expect(refusal == nil, "a segmentation with Referenced Instance Sequence is refused: \(refusal ?? "")")
try other.exportDerived().write(to: folder.appendingPathComponent("derived-independent.dcm"))
// For the patient and the study of the open series, which the object imported does not state as they are.
let image: [Int: String] = [0x0010_0010: "Yamada^Tarou=\u{5C71}\u{7530}^\u{592A}\u{90CE}", 0x0010_0020: "ID-3312 ", 0x0010_0030: "19700102", 0x0010_0040: "M", 0x0010_1010: "056Y",
    0x0008_0020: "20261224", 0x0008_0030: "101112.5", 0x0008_0050: "ACC-7", 0x0008_0090: "Referring^Dr", 0x0008_1030: "T\u{F3}rax", 0x0008_0080: "",
    0x0020_0010: "ST-9", 0x0020_1040: "XY", 0x0008_0070: "Scanner maker"]
expect(other.store!.duplicate(segment: 1) == 2, "a second segment")
try other.exportDerived(header: DicomSEGHeader(seriesNumber: 41) { image[$0] }).write(to: folder.appendingPathComponent("derived-header.dcm"))
expect(other.load(try other.exportDerived(header: DicomSEGHeader { image[$0] })) == nil && other.store!.document.segments[0].propertyType == independent.segments[0].propertyType
    && other.store!.document.segments.map(\.trackingID) == ["Liver lesion", "Independent copy"], "the export with a header reopened")
// Without the first segment, the second is the first of the export.
other.remove(1)
try other.exportDerived(header: DicomSEGHeader { image[$0] }).write(to: folder.appendingPathComponent("derived-second.dcm"))
let sourceUntouched = DicomSEGCodec.decode(file("independent.dcm"))
expect(sourceUntouched == independent, "the object imported changed")

// Sources of two series.
let two = DicomSEGCodec.decode(file("two.dcm"))
expect(two.identity.sourceSeries == [DicomSEGSourceSeries(seriesInstanceUID:sourceSeriesUID,instances:[instance(refs[0],ct)]),
    DicomSEGSourceSeries(seriesInstanceUID:"1.2.3.9",instances:[instance(refs[1],mr)])], "two source series not read: \(two.identity.sourceSeries)")
expect(two.identity.sourceSOPInstanceUIDs == refs, "sources of two series not read")
let both = SEGViewerSession(volume:volume,sourceSOPInstanceUIDs:refs,preferences:preferences)
expect(both.load(file("two.dcm")) == nil, "a segmentation of two source series is refused")
try both.exportDerived().write(to: folder.appendingPathComponent("derived-two.dcm"))

// What this application wrote before: the instances under Referenced Image Sequence, and the
// segmentation's own series for theirs. The sources are kept and no series is taken for theirs.
let legacy = DicomSEGCodec.decode(file("legacy.dcm"))
expect(legacy.diagnoses.isEmpty, "the legacy SEG is diagnosed \(legacy.diagnoses)")
expect(legacy.identity.sourceSOPInstanceUIDs == refs, "legacy sources not read: \(legacy.identity.sourceSOPInstanceUIDs)")
expect(legacy.identity.sourceSeries == [DicomSEGSourceSeries(seriesInstanceUID:"",instances:[instance(refs[0],ct),instance(refs[1],ct)])],
    "the segmentation's own series is taken for the source's: \(legacy.identity.sourceSeries)")
// A viewer that does not know the series of its images: nothing is stated, and the sources are still read back.
let unknowing = SEGViewerSession(volume:volume,sourceSOPInstanceUIDs:refs,preferences:preferences)
expect(unknowing.load(file("legacy.dcm")) == nil, "a legacy SEG is refused")
let unstated = try unknowing.exportDerived()
try unstated.write(to: folder.appendingPathComponent("derived-legacy-unstated.dcm"))
expect(DicomSEGCodec.decode(unstated).identity.sourceSOPInstanceUIDs == refs, "sources lost with no series stated")
expect(unknowing.load(unstated) == nil, "a SEG that states no source series cannot reopen")
// The viewer the application opens knows it, and the export says it.
let knowing = SEGViewerSession(volume:volume,sourceFrames:refs.map { SEGSourceFrame(sopInstanceUID:$0,frameNumber:1,frameCount:1)! },
    preferences:preferences,origins:origins(ct))
expect(knowing.load(file("legacy.dcm")) == nil, "a legacy SEG is refused by a viewer that knows its series")
try knowing.exportDerived().write(to: folder.appendingPathComponent("derived-legacy.dcm"))

// The class of the images is their own, whatever their modality: for ROIs, whose document states none, and for what this
// application wrote before, which states CT Image Storage for all.
let pet = "1.2.840.10008.5.1.4.1.1.128"
let rois = ROIInterchangeSeries()
rois.studyInstanceUID = "1.2.3"; rois.seriesInstanceUID = sourceSeriesUID; rois.frameOfReferenceUID = "1.2.3.4"
rois.images = refs.enumerated().map { index, sop in
    let image = ROIInterchangeImage(), roi = ROIInterchangeROI()
    image.index = index; image.sopInstanceUID = sop; image.rows = 2; image.columns = 2
    image.pixelSpacingX = 1; image.pixelSpacingY = 1; image.sliceThickness = 2
    image.imagePosition = [0, 0, Double(index) * 2]; image.imageOrientation = [1, 0, 0, 0, 1, 0]
    roi.name = "Lesion"; roi.typeCode = ROIInterchangeType.rectangle.rawValue
    roi.hasRect = true; roi.rect = NSRect(x: 0, y: 0, width: 2, height: 2); image.rois = [roi]
    return image
}
let roiDocument = try ROIInterchange.encode(rois, generator: nil)
for (name, sopClass) in [("ct", ct), ("mr", mr), ("pet", pet)] {
    let open = SEGViewerSession(volume:volume,sourceFrames:refs.map { SEGSourceFrame(sopInstanceUID:$0,frameNumber:1,frameCount:1)! },
        preferences:preferences,origins:origins(sopClass))
    for (what, data) in [("rois", roiDocument), ("legacy", file("legacy.dcm"))] {
        let refusal = open.load(data)
        expect(refusal == nil, "\(what) of \(name): \(refusal ?? "")")
        let exported = try open.exportDerived()
        try exported.write(to: folder.appendingPathComponent("class-\(what)-\(name).dcm"))
        expect(open.load(exported) == nil, "the export of \(what) of \(name) cannot reopen")
    }
}
// The class of another program's object stands where it is not the one written without looking.
expect(DicomSEGSourceInstance.sopClass(stated: mr, known: pet) == mr && DicomSEGSourceInstance.sopClass(stated: ct, known: "") == ct
    && DicomSEGSourceInstance.sopClass(stated: "", known: pet) == pet, "the class stated and the one known")
// Of images whose class nothing states the surfaces open, and the export names none rather than give them a class.
let unclassed = SEGViewerSession(volume:volume,sourceSOPInstanceUIDs:refs,preferences:preferences)
expect(unclassed.load(roiDocument) == nil && unclassed.snapshots.count == 2, "ROIs on images of no known class are refused")
try unclassed.exportDerived().write(to: folder.appendingPathComponent("class-rois-unknown.dcm"))
print("PASS: source series read from Referenced Instance Sequence and from legacy objects, one or two, and written for another reader, with the class of the images")
'''
MAKE = r'''
"""Three binary segmentations of 2 x 2 x 2 written without this application's codec."""
import sys
from pathlib import Path
from pydicom.dataset import Dataset, FileDataset, FileMetaDataset
from pydicom.sequence import Sequence
from pydicom.uid import ExplicitVRLittleEndian
out = Path(sys.argv[1])
SEG, CT, MR = '1.2.840.10008.5.1.4.1.1.66.4', '1.2.840.10008.5.1.4.1.1.2', '1.2.840.10008.5.1.4.1.1.4'
SOURCES = ['1.2.3.10', '1.2.3.11']
def item(**values):
    ds = Dataset()
    for key, value in values.items(): setattr(ds, key, value)
    return ds
def code(value, meaning, **more): return item(CodeValue=value, CodingSchemeDesignator='SCT', CodeMeaning=meaning, **more)
def segmentation(name, instance, referenced):
    meta = FileMetaDataset(); meta.MediaStorageSOPClassUID = SEG; meta.MediaStorageSOPInstanceUID = instance
    meta.TransferSyntaxUID = ExplicitVRLittleEndian
    ds = FileDataset(name, {}, file_meta=meta, preamble=b'\0' * 128)
    ds.SOPClassUID = SEG; ds.SOPInstanceUID = instance; ds.Modality = 'SEG'
    ds.StudyInstanceUID = '1.2.3'; ds.SeriesInstanceUID = '1.2.3.60'; ds.FrameOfReferenceUID = '1.2.3.4'
    ds.PatientName = 'SEG^SYNTHETIC'; ds.PatientID = 'SEG-2033'; ds.SpecificCharacterSet = 'ISO_IR 100'
    ds.Rows = 2; ds.Columns = 2; ds.NumberOfFrames = 2; ds.SamplesPerPixel = 1; ds.PhotometricInterpretation = 'MONOCHROME2'
    ds.BitsAllocated = 1; ds.BitsStored = 1; ds.HighBit = 0; ds.PixelRepresentation = 0
    ds.SegmentationType = 'BINARY'
    ds.SegmentSequence = Sequence([item(SegmentNumber=1, SegmentLabel='Independent', SegmentAlgorithmType='MANUAL',
                                        TrackingID='Liver lesion', TrackingUID='1.2.3.70',
                                        SegmentedPropertyCategoryCodeSequence=Sequence([code('49755003', 'Alteraç\u00e3o morfol\u00f3gica')]),
                                        SegmentedPropertyTypeCodeSequence=Sequence([code('52988006', 'Les\u00e3o',
                                            SegmentedPropertyTypeModifierCodeSequence=Sequence([code('7771000', 'Esquerda')]))]))])
    ds.SharedFunctionalGroupsSequence = Sequence([item(
        PixelMeasuresSequence=Sequence([item(PixelSpacing=[1, 1], SliceThickness=2)]),
        PlaneOrientationSequence=Sequence([item(ImageOrientationPatient=[1, 0, 0, 0, 1, 0])]))])
    ds.PerFrameFunctionalGroupsSequence = Sequence([item(
        PlanePositionSequence=Sequence([item(ImagePositionPatient=[0, 0, 2 * k])]),
        SegmentIdentificationSequence=Sequence([item(ReferencedSegmentNumber=1)]),
        DerivationImageSequence=Sequence([item(SourceImageSequence=Sequence([
            item(ReferencedSOPClassUID=referenced[k][2], ReferencedSOPInstanceUID=SOURCES[k])]))]))
        for k in range(2)])
    ds.PixelData = b'\xff'
    return ds
def instances(*numbers): return Sequence([item(ReferencedSOPClassUID=CT if n == 0 else SOURCE_CLASS[n], ReferencedSOPInstanceUID=SOURCES[n]) for n in numbers])
SOURCE_CLASS = [CT, CT]
one = [('1.2.3.8', 0, CT), ('1.2.3.8', 1, CT)]
ds = segmentation('independent', '1.2.3.61', one)
ds.ReferencedSeriesSequence = Sequence([item(SeriesInstanceUID='1.2.3.8', ReferencedInstanceSequence=instances(0, 1))])
ds.save_as(out / 'independent.dcm', enforce_file_format=True)
SOURCE_CLASS = [CT, MR]
ds = segmentation('two', '1.2.3.62', [('1.2.3.8', 0, CT), ('1.2.3.9', 1, MR)])
ds.ReferencedSeriesSequence = Sequence([item(SeriesInstanceUID='1.2.3.8', ReferencedInstanceSequence=instances(0)),
                                        item(SeriesInstanceUID='1.2.3.9', ReferencedInstanceSequence=instances(1))])
ds.save_as(out / 'two.dcm', enforce_file_format=True)
SOURCE_CLASS = [CT, CT]
ds = segmentation('legacy', '1.2.3.63', one)
ds.ReferencedSeriesSequence = Sequence([item(SeriesInstanceUID='1.2.3.60', ReferencedImageSequence=instances(0, 1))])
ds.save_as(out / 'legacy.dcm', enforce_file_format=True)
'''
CHECK = r'''
"""What another reader finds in the segmentations this application exported."""
import subprocess, sys
from pathlib import Path
from pydicom import dcmread
out = Path(sys.argv[1])
CT, MR, ENHANCED = '1.2.840.10008.5.1.4.1.1.2', '1.2.840.10008.5.1.4.1.1.4', '1.2.840.10008.5.1.4.1.1.2.1'
def referenced(ds):
    return [(str(s.SeriesInstanceUID), [(str(i.ReferencedSOPClassUID), str(i.ReferencedSOPInstanceUID)) for i in s.ReferencedInstanceSequence])
            for s in ds.get('ReferencedSeriesSequence', [])]
def frames(ds):
    return [[(str(i.ReferencedSOPClassUID), str(i.ReferencedSOPInstanceUID), [int(n) for n in i.get('ReferencedFrameNumber', []) or []]
              if not isinstance(i.get('ReferencedFrameNumber'), int) else [int(i.ReferencedFrameNumber)])
             for i in f.DerivationImageSequence[0].SourceImageSequence] for f in ds.PerFrameFunctionalGroupsSequence]
def check(name, series, per_frame):
    ds = dcmread(out / name)
    assert ds.SOPClassUID == '1.2.840.10008.5.1.4.1.1.66.4', name
    own = str(ds.SeriesInstanceUID)
    got = referenced(ds)
    assert got == series, '%s names %r as its sources, expected %r' % (name, got, series)
    assert all(uid and uid != own for uid, _ in got), '%s names its own series %s as a source' % (name, own)
    assert all(instances for _, instances in got), '%s has a source series without instances' % name
    assert all('ReferencedImageSequence' not in s for s in ds.get('ReferencedSeriesSequence', [])), name
    assert frames(ds) == per_frame, '%s frames are made from %r, expected %r' % (name, frames(ds), per_frame)
    tags = [e.tag for e in ds]
    assert tags == sorted(tags), '%s is not written in the order of its tags' % name
    return ds
classic = [[(CT, '1.2.3.10', [])], [(CT, '1.2.3.11', [])]]
ds = check('derived-independent.dcm', [('1.2.3.8', [(CT, '1.2.3.10'), (CT, '1.2.3.11')])], classic)
assert ds.SeriesInstanceUID not in ('1.2.3.60', '1.2.3.8') and ds.SOPInstanceUID != '1.2.3.61', 'the export is not an object of its own'
check('derived-two.dcm', [('1.2.3.8', [(CT, '1.2.3.10')]), ('1.2.3.9', [(MR, '1.2.3.11')])], [[(CT, '1.2.3.10', [])], [(MR, '1.2.3.11', [])]])
check('derived-legacy.dcm', [('1.2.3.8', [(CT, '1.2.3.10'), (CT, '1.2.3.11')])], classic)
check('derived-legacy-unstated.dcm', [], classic)
check('derived-frames.dcm', [('1.2.3.8', [(ENHANCED, '1.2.3.20')])], [[(ENHANCED, '1.2.3.20', [1])], [(ENHANCED, '1.2.3.20', [2])]])

for name, sop_class in dict(ct=CT, mr=MR, pet='1.2.840.10008.5.1.4.1.1.128').items():
    source = [('1.2.3.8', [(sop_class, '1.2.3.10'), (sop_class, '1.2.3.11')])]
    own = [[(sop_class, '1.2.3.10', [])], [(sop_class, '1.2.3.11', [])]]
    check('class-legacy-%s.dcm' % name, source, own)
    # Each ROI is a segment, which has a frame on both images.
    check('class-rois-%s.dcm' % name, source, own * 2)
unknown = dcmread(out / 'class-rois-unknown.dcm')
assert 'ReferencedSeriesSequence' not in unknown and len(unknown.SegmentSequence) == 2
assert all('DerivationImageSequence' not in f for f in unknown.PerFrameFunctionalGroupsSequence), 'a source is named without its class'

ds = check('derived-header.dcm', [('1.2.3.8', [(CT, '1.2.3.10'), (CT, '1.2.3.11')])], classic * 2)
for name, value in dict(PatientName='Yamada^Tarou=\u5c71\u7530^\u592a\u90ce', PatientID='ID-3312', PatientBirthDate='19700102', PatientSex='M', PatientAge='056Y',
                        StudyDate='20261224', StudyTime='101112.5', AccessionNumber='ACC-7', ReferringPhysicianName='Referring^Dr', StudyDescription='T\u00f3rax',
                        StudyID='ST-9', PositionReferenceIndicator='XY', StudyInstanceUID='1.2.3', SeriesNumber=41, InstanceNumber=1, Modality='SEG').items():
    assert ds.get(name) == value, '%s is %r, not %r' % (name, ds.get(name), value)
assert ds.Manufacturer and ds.Manufacturer != 'Scanner maker' and 'InstitutionName' not in ds
assert ds.SOPInstanceUID not in ('1.2.3.61', dcmread(out / 'derived-independent.dcm').SOPInstanceUID) and ds.SeriesInstanceUID not in ('1.2.3.60', '1.2.3.8')
def code(items): return [(c.CodeValue, c.CodingSchemeDesignator, c.CodeMeaning) for c in items]
for segment, tracking in zip(ds.SegmentSequence, ['Liver lesion', 'Independent copy'], strict=True):
    assert code(segment.SegmentedPropertyCategoryCodeSequence) == [('49755003', 'SCT', 'Alteraç\u00e3o morfol\u00f3gica')]
    kind = segment.SegmentedPropertyTypeCodeSequence
    assert code(kind) == [('52988006', 'SCT', 'Les\u00e3o')] and code(kind[0].SegmentedPropertyTypeModifierCodeSequence) == [('7771000', 'SCT', 'Esquerda')]
    assert segment.TrackingID == tracking and segment.TrackingUID
assert [list(f.FrameContentSequence[0].DimensionIndexValues) for f in ds.PerFrameFunctionalGroupsSequence] == [[1, 1], [1, 2], [2, 1], [2, 2]]
second = check('derived-second.dcm', [('1.2.3.8', [(CT, '1.2.3.10'), (CT, '1.2.3.11')])], classic)
assert [(s.SegmentNumber, s.TrackingID) for s in second.SegmentSequence] == [(1, 'Independent copy')]
assert [f.SegmentIdentificationSequence[0].ReferencedSegmentNumber for f in second.PerFrameFunctionalGroupsSequence] == [1, 1]
# A segment of which nothing is said, and a viewer that knows no header: every attribute is there all the same.
plain = dcmread(out / 'derived-frames.dcm')
assert code(plain.SegmentSequence[0].SegmentedPropertyCategoryCodeSequence) == code(plain.SegmentSequence[0].SegmentedPropertyTypeCodeSequence) == [('85756007', 'SCT', 'Tissue')]
assert plain.PatientName == '' and plain.PatientID == ''
validator = Path(sys.argv[2])
if validator.is_file():
    for name in ('derived-header.dcm', 'derived-second.dcm', 'derived-two.dcm', 'derived-frames.dcm', 'class-rois-mr.dcm', 'class-rois-unknown.dcm'):
        report = subprocess.run([validator, out / name], capture_output=True, text=True, errors='replace')
        errors = [line for line in (report.stdout + report.stderr).splitlines() if line.startswith('Error')]
        assert 'Segmentation' in report.stdout + report.stderr, report.stdout + report.stderr
        assert not errors, 'dciodvfy %s:\n%s' % (name, '\n'.join(errors))
    print('PASS: dciodvfy finds no error in the exports')
else:
    print('dciodvfy not present; the independent validator did not run')
print('PASS: another reader finds the source series, classes, instances and frames in every export')
'''
with tempfile.TemporaryDirectory(prefix='horos-seg-source-') as folder:
    tmp = Path(folder)
    files = []
    for name in ('VolumeSession.swift', 'DicomSEG.swift', 'ROISurfaceAlgorithm.swift',
                 'HorosSEGSurface.swift', 'SEGViewerSession.swift',
                 'ROIInterchange.swift', 'ROIArchiveFormat.swift', 'HorosLegacyROISeg.swift'):
        path = tmp / name
        source = root / 'Horos/Sources' / name
        path.write_bytes(subprocess.check_output(['git','show',f'{args.baseline}:Horos/Sources/{name}'],cwd=root)
                         if args.baseline else source.read_bytes())
        files.append(str(path))
    python = None if args.baseline else interpreter_or_skip('import pydicom', need='the independent SEG reader and writer need')
    (tmp/'main.swift').write_text(setup if args.baseline else setup.replace('sourceSOPInstanceUIDs:refs)\nlet segment =', stated) + multiframe + series)
    subprocess.run(['xcrun','swiftc',*isix_modules.module_flags('IsiXROI',tmp/'modules'),*isix_modules.module_flags('IsiXDICOMFile',tmp/'modules'),*files,str(tmp/'main.swift'),'-o',str(tmp/'probe')],check=True)
    objects = tmp/'objects'
    objects.mkdir()
    if python:
        (tmp/'make.py').write_text(MAKE)
        subprocess.run([python,str(tmp/'make.py'),str(objects)],check=True)
    subprocess.run([str(tmp/'probe'),str(objects)],check=True)
    if python:
        (tmp/'check.py').write_text(CHECK)
        subprocess.run([python,str(tmp/'check.py'),str(objects),str(root/'Binaries/dciodvfy')],check=True)
