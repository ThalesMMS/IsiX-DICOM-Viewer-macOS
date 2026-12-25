#!/usr/bin/env python3
"""Physical Length JSON uses version 2 and series/phase identity, never coplanarity."""
from pathlib import Path
import subprocess,tempfile
import isix_modules  # noqa: E402  - ROIInterchange.swift writes IsiXROI's ROIInterchangeDocument
root=Path(__file__).resolve().parents[1]
code=r'''
import Foundation
import AppKit
let series=ROIInterchangeSeries(); series.seriesInstanceUID="series";series.frameOfReferenceUID="frame"
let image=ROIInterchangeImage();image.rows=32;image.columns=32;image.pixelSpacingX=1;image.pixelSpacingY=2
image.imagePosition=[0,0,0];image.imageOrientation=[1,0,0,0,1,0];image.temporalIndex=1
let roi=ROIInterchangeROI();roi.name="Length";roi.typeCode=5;roi.points=[NSValue(point:.zero),NSValue(point:NSPoint(x:3,y:2))];roi.patientPoints=[[0,0,0],[3,4,12]]
let reference:[String:Any] = ["sopInstanceUID":"sop","frame":0,"generated":NSNumber(value:0),"imagePositionPatient":[0,0,0],"imageOrientationPatient":[1,0,0,0,1,0],"pixelSpacing":[1,2]]
roi.volumeLength=["version":1,"id":"uuid","series":"series","frameOfReference":"frame","temporalIndex":1,"a":[0,0,0],"b":[3,4,12],"referenceA":reference,"referenceB":reference]
image.rois=[roi];series.images=[image]
let data=try ROIInterchange.encode(series,generator:nil)
let root=try JSONSerialization.jsonObject(with:data) as! [String:Any];precondition(root["version"] as! Int==2)
let decoded=try ROIInterchange.decode(data);let physical=decoded.images[0].rois[0].volumeLength!
precondition(physical["a"] as! [Double] == [0,0,0] && physical["b"] as! [Double] == [3,4,12])
precondition(physical["id"] as! String == "uuid")
let target=ROIInterchangeSeries();target.seriesInstanceUID="series";target.frameOfReferenceUID="frame"
let plane=ROIInterchangeImage();plane.temporalIndex=1;plane.rows=32;plane.columns=32;plane.pixelSpacingX=1;plane.pixelSpacingY=1;plane.imagePosition=[0,7,0];plane.imageOrientation=[1,0,0,0,0,1];target.images=[plane]
precondition(ROIAssociation.plan(document:decoded,against:target).canApply) // endpoints deliberately not coplanar with this coronal slice
plane.temporalIndex=0;precondition(!ROIAssociation.plan(document:decoded,against:target).canApply);plane.temporalIndex=1
target.seriesInstanceUID="other";precondition(!ROIAssociation.plan(document:decoded,against:target).canApply);target.seriesInstanceUID="series"
target.frameOfReferenceUID="other";precondition(!ROIAssociation.plan(document:decoded,against:target).canApply)
var invalid=root;invalid["version"]=1
var refused=false;do{_ = try ROIInterchange.decode(JSONSerialization.data(withJSONObject:invalid))}catch{refused=true};precondition(refused)
roi.volumeLength!["b"]=[0,0,0];refused=false;do{_=try ROIInterchange.encode(series,generator:nil)}catch{refused=true};precondition(refused)
roi.volumeLength=nil;roi.patientPoints=[[0,0,0],[3,4,0]]
let legacy=try ROIInterchange.encode(series,generator:nil);let old=try JSONSerialization.jsonObject(with:legacy) as! [String:Any];precondition(old["version"] as! Int==1)
precondition(try ROIInterchange.decode(legacy).images[0].rois[0].volumeLength==nil)
// A path through the volume: an open polygon whose vertices are on several
// images. Version 3, its vertices kept in patient coordinates, matched to its
// series and phase as a Length is; an older version or another kind refuses it.
let pathSeries=ROIInterchangeSeries(); pathSeries.seriesInstanceUID="series";pathSeries.frameOfReferenceUID="frame"
let pathImage=ROIInterchangeImage();pathImage.rows=32;pathImage.columns=32;pathImage.pixelSpacingX=1;pathImage.pixelSpacingY=1;pathImage.temporalIndex=1
let path=ROIInterchangeROI();path.name="Path";path.typeCode=10;path.points=[NSValue(point:.zero),NSValue(point:NSPoint(x:3,y:4)),NSValue(point:NSPoint(x:6,y:1))]
path.patientPoints=[[0,0,0],[3,4,10],[6,1,20]]
path.volumePath=["version":NSNumber(value:1),"id":"path","series":"series","frameOfReference":"frame","temporalIndex":NSNumber(value:1),"smoothed":NSNumber(value:1),"points":[[0,0,0],[3,4,10],[6,1,20]]]
pathImage.rois=[path];pathSeries.images=[pathImage]
let pathData=try ROIInterchange.encode(pathSeries,generator:nil)
let pathRoot=try JSONSerialization.jsonObject(with:pathData) as! [String:Any];precondition(pathRoot["version"] as! Int==3)
let pathRecord=((pathRoot["images"] as! [[String:Any]])[0]["rois"] as! [[String:Any]])[0]
precondition((pathRecord["volumePath"] as! [String:Any])["smoothed"] as! Bool == true)
precondition((pathRecord["volumePath"] as! [String:Any])["points"] as! [[Double]] == [[0,0,0],[3,4,10],[6,1,20]])
let pathDecoded=try ROIInterchange.decode(pathData);let kept=pathDecoded.images[0].rois[0].volumePath!
precondition(kept["id"] as! String=="path" && kept["points"] as! [[Double]] == [[0,0,0],[3,4,10],[6,1,20]] && kept["smoothed"] as! Bool)
precondition(pathDecoded.images[0].rois[0].volumeLength==nil)
let pathTarget=ROIInterchangeSeries();pathTarget.seriesInstanceUID="series";pathTarget.frameOfReferenceUID="frame"
let sagittal=ROIInterchangeImage();sagittal.temporalIndex=1;sagittal.rows=32;sagittal.columns=32;sagittal.pixelSpacingX=1;sagittal.pixelSpacingY=1;sagittal.imagePosition=[5,0,0];sagittal.imageOrientation=[0,1,0,0,0,1];pathTarget.images=[sagittal]
precondition(ROIAssociation.plan(document:pathDecoded,against:pathTarget).canApply)
sagittal.temporalIndex=0;precondition(!ROIAssociation.plan(document:pathDecoded,against:pathTarget).canApply);sagittal.temporalIndex=1
func refusedDecode(_ change:(inout [String:Any])->Void)->Bool{var root=pathRoot;change(&root);do{_=try ROIInterchange.decode(JSONSerialization.data(withJSONObject:root))}catch{return true};return false}
func editPath(_ root:inout [String:Any],_ edit:(inout [String:Any])->Void){var images=root["images"] as! [[String:Any]];var rois=images[0]["rois"] as! [[String:Any]];edit(&rois[0]);images[0]["rois"]=rois;root["images"]=images}
precondition(refusedDecode{$0["version"]=2})
precondition(refusedDecode{editPath(&$0){$0["typeCode"]=11;$0["type"]="closedPolygon"}})
precondition(refusedDecode{editPath(&$0){var v=$0["volumePath"] as! [String:Any];v["temporalIndex"]=0;$0["volumePath"]=v}})
precondition(refusedDecode{editPath(&$0){var v=$0["volumePath"] as! [String:Any];v["series"]="other";$0["volumePath"]=v}})
precondition(refusedDecode{editPath(&$0){var v=$0["volumePath"] as! [String:Any];v["points"]=[[0,0,0]];$0["volumePath"]=v}})
// A point no image reaches is refused, with the reason: smoothing the outline through it never ended.
func refusal(ofPoint point:[Double])->String{var root=old;var images=root["images"] as! [[String:Any]];var rois=images[0]["rois"] as! [[String:Any]];rois[0]["points"]=[[0,0],point];rois[0].removeValue(forKey:"pointsPatient");images[0]["rois"]=rois;root["images"]=images;do{_=try ROIInterchange.decode(JSONSerialization.data(withJSONObject:root))}catch{return error.localizedDescription};return "read"}
for far in [[1e200,3],[3,-1e200],[1e8,3],[16_777_217,0]] {precondition(refusal(ofPoint:far)=="ROI \"Length\" on image 1: point 2 is too far from the image.",refusal(ofPoint:far))}
for near in [[16_777_216,-16_777_216],[-40.5,65535]] {precondition(refusal(ofPoint:near)=="read",refusal(ofPoint:near))}
path.typeCode=11;refused=false;do{_=try ROIInterchange.encode(pathSeries,generator:nil)}catch{refused=true};precondition(refused);path.typeCode=10
path.volumePath!["points"]=[[1,1,1],[1,1,1]];refused=false;do{_=try ROIInterchange.encode(pathSeries,generator:nil)}catch{refused=true};precondition(refused)
print("PASS: archive BOOL normalization, version 2, endpoints, identity/phase, noncoplanar import, invalid and legacy payloads; path version 3, vertices, smoothing, identity/phase, kind and older version refused; points beyond any image refused")
'''.replace('precondition(try ROIInterchange.decode(legacy).images[0].rois[0].volumeLength==nil)','let oldDecoded=try ROIInterchange.decode(legacy);precondition(oldDecoded.images[0].rois[0].volumeLength==nil)')
with tempfile.TemporaryDirectory(prefix='horos-length-json-') as d:
 p=Path(d);(p/'main.swift').write_text(code)
 subprocess.run(['xcrun','swiftc',*isix_modules.module_flags('IsiXROI',p/'modules'),*[str(root/'Horos/Sources'/n) for n in ['ROIIntersliceGeometry.swift','ROIInterchange.swift','ROIArchiveFormat.swift','ROIAssociation.swift']],str(p/'main.swift'),'-o',str(p/'test')],check=True)
 subprocess.run([str(p/'test')],check=True)
