#!/usr/bin/env python3
"""Exercise the production Swift mask extractor and its VTK bridge, including borders."""
from pathlib import Path
import argparse
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import isix_modules  # noqa: E402  - DicomSEG.swift reads text with IsiXDICOMFile's DICOMCharacterSet

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--build-root', type=Path, default=root)
parser.add_argument('--roi-source', type=Path, default=root/'Horos/Sources/ROIVolumeView.swift')
args = parser.parse_args()
install = next((args.build_root / f'build/Build/Intermediates.noindex/Horos.build/{mode}/VTK.build/Install'
                for mode in ('Debug', 'Release')
                if (args.build_root / f'build/Build/Intermediates.noindex/Horos.build/{mode}/VTK.build/Install/lib').is_dir()), None)
if install is None:
    print('needs built VTK libraries; optionally supply --build-root CHECKOUT')
    raise SystemExit(2)

# Bounds and the volume/topology tolerance are fixed before either extraction.
# All fixtures touch x/y/z image boundaries: the former Black 3D Frame lost them.
swift = r'''
import Foundation
import simd
func expect(_ ok: Bool, _ reason: String) { if !ok { fatalError(reason) } }
let out = URL(fileURLWithPath: CommandLine.arguments[1])
var expected = ""
for (name, size, expectedCount, components, euler) in [
    ("solid", 4, 64, 1, 2), ("tube", 4, 48, 1, 0),
    ("cavity", 4, 56, 2, 4), ("separate", 5, 16, 2, 4),
    ("edge-contact", 4, 32, 1, 3)] {
    var frames: [Data] = []
    for z in 0..<size {
        var plane = Data(repeating: 0, count: size * size)
        for y in 0..<size { for x in 0..<size {
            let inside: Bool
            switch name {
            case "tube": inside = x == 0 || y == 0 || x == size - 1 || y == size - 1
            case "cavity": inside = x == 0 || y == 0 || z == 0 || x == size - 1 || y == size - 1 || z == size - 1
            case "separate": inside = (x < 2 && y < 2 && z < 2) || (x >= 3 && y >= 3 && z >= 3)
            case "edge-contact": inside = (x < 2 && y < 2) || (x >= 2 && y >= 2)
            default: inside = true
            }
            if inside { plane[y * size + x] = 1 }
        }}
        frames.append(plane)
    }
    let offsets = (0..<size).map { NSNumber(value: Double($0) * 3) }
    let surface = HorosSEGSurface.mesh(binaryFrames: frames, rows: size, columns: size,
        spacingX: 1.5, spacingY: 2, frameOffsets: offsets, singleFrameThickness: 3)!
    // Diagonally touching regions have a valid voxel boundary for display,
    // but their shared edge is non-manifold, so mesh volume is unavailable.
    expect(surface.closed == (name != "edge-contact"), "topology \(name)")
    let volume = Double(expectedCount) * 1.5 * 2 * 3 / 1000
    expect(abs(surface.meshVolumeCm3 - (surface.closed ? volume : 0)) < 1e-12, "Swift volume \(name)")
    expect(abs(surface.maskVolumeCm3 - volume) < 1e-12, "mask volume \(name)")
    try surface.vertices.write(to: out.appendingPathComponent(name + ".points"))
    try surface.triangles.write(to: out.appendingPathComponent(name + ".faces"))
    expected += "\(name) \(volume * 1000) \(components) \(euler) \(size)\n"
}
try expected.write(to: out.appendingPathComponent("expected.txt"), atomically: true, encoding: .utf8)

// Oblique and translated patient coordinates, asymmetric voxel spacing, actual
// nonuniform plane centres: origin is a sample centre, never its lower corner.
let geometry = DicomSEGGeometry(rows: 1, columns: 1, frames: 3,
    spacingRow: 2, spacingCol: 1.5, sliceThickness: 3, origin: [100, -20, 8],
    orientation: [0, 1, 0, -1, 0, 0], frameOfReferenceUID: "synthetic",
    frameOrigins: [[100, -20, 8], [100, -20, 10], [100, -20, 15]])
let segment = DicomSEGSegment(number: 1, label: "oblique", trackingUID: "synthetic",
    color: (1,0,0), visible: true, kind: .binary, algorithm: "MANUAL", provenance: "synthetic",
    referencedSOPInstanceUIDs: [], frames: [Data([1]),Data([1]),Data([1])], maximumFractionalValue: 1)
let mesh = HorosSEGSurface.extract(segment: segment, geometry: geometry)
let minPoint = mesh.vertices.reduce(SIMD3<Double>(repeating: .infinity), simd_min)
let maxPoint = mesh.vertices.reduce(SIMD3<Double>(repeating: -.infinity), simd_max)
expect(simd_length(minPoint - SIMD3(99, -20.75, 7)) < 1e-12, "patient lower boundaries")
expect(simd_length(maxPoint - SIMD3(101, -19.25, 17.5)) < 1e-12, "patient upper boundaries")
expect(abs(HorosSEGSurface.maskVolumeCm3(segment: segment, geometry: geometry) - 0.0315) < 1e-12, "nonuniform mask volume")
expect(abs(ROISurfaceAlgorithm.volumeCm3(mesh)! - 0.0315) < 1e-12, "nonuniform mesh volume")
let pin = mesh.vertices[0]
expect(HorosSEGSurface.refine(mesh, keeping: [pin]).vertices.contains(pin), "pinned landmark unchanged")
expect(HorosSEGSurface.mesh(binaryFrames:[Data([1])], rows:1, columns:1,
    spacingX:1, spacingY:1, frameOffsets:[NSNumber(value: Double.nan)], singleFrameThickness:1) == nil, "invalid offset")
expect(HorosSEGSurface.mesh(binaryFrames:[Data([1]),Data([1])], rows:1, columns:1,
    spacingX:1, spacingY:1, frameOffsets:[0,0], singleFrameThickness:1) == nil, "coincident planes")
print("PASS: shared Swift mesh preserves patient boundaries, mask volume and pinned landmark")
'''
# No mesh reconstruction in this driver: exactly the header used by ROIVolumeView.
cpp = r'''
#import "Adapters/VTK/IsiXVTKSEGSurface.hpp"
#include "seg_surface_nets.hpp"
#include <vtkFeatureEdges.h>
#include <vtkCutter.h>
#include <vtkPlane.h>
#include <vtkPolyDataConnectivityFilter.h>
#include <vtkMassProperties.h>
#include <set>
#include <fstream>
#include <string>
#include <cassert>
using namespace SEGComparison;

// The original mask supplies the reference volume. Each label must remain
// watertight on its own, including after hiding the other side of a boundary.
void compareNets(bool edgeOnly, int iterations) {
    Grid g = {16,16,8,1.5,2,{100,-20,8},{1,0,0},{0,0.8,0.6},{0,-0.6,0.8},{0,3,6,9,12,15,18,21}};
    std::map<uint16_t, Mask> masks = {{7,Mask(2048)}, {650,Mask(2048)}};
    for (int z=0; z<8; ++z) for (int y=0; y<16; ++y) for (int x=0; x<16; ++x) {
        const int i=(z*16+y)*16+x;
        const bool cavity = x>=2 && x<5 && y>=2 && y<5 && z>=2 && z<5;
        masks[7][i] = x<8 && (!edgeOnly || y<8) && !cavity;
        masks[650][i] = x>=8 && (!edgeOnly || y>=8);
    }
    auto meshes = extract(g, masks, iterations);
    assert(meshes.size()==2 && meshes.count(7) && meshes.count(650));
    auto& a=meshes.at(7);
    auto& b=meshes.at(650);
    assert(a.shared.size()==b.shared.size());
    assert(a.shared.size()==(edgeOnly ? 0 : 2*16*8));
    for (size_t i=0; i<a.shared.size(); ++i) for (int j=0; j<3; ++j) {
        SEGComparison::Point p=a.points[a.shared[i][j]];
        assert(p==b.points[b.shared[i][2-j]]);
        assert(std::abs(p[0]-111.25)<1e-4);
    }
    for (auto& [label, mesh] : meshes) {
        NSData* xyz=[NSData dataWithBytes:mesh.points.data() length:mesh.points.size()*sizeof(SEGComparison::Point)];
        NSData* triangles=[NSData dataWithBytes:mesh.faces.data() length:mesh.faces.size()*sizeof(Face)];
        auto poly=HorosSEGSurfacePolyData(xyz,triangles);
        vtkNew<vtkFeatureEdges> edges;
        edges->SetInputData(poly); edges->BoundaryEdgesOn(); edges->NonManifoldEdgesOn();
        edges->ManifoldEdgesOff(); edges->FeatureEdgesOff(); edges->Update();
        assert(edges->GetOutput()->GetNumberOfCells()==0);
        vtkNew<vtkPolyDataConnectivityFilter> components;
        components->SetInputData(poly); components->SetExtractionModeToAllRegions(); components->Update();
        assert(components->GetNumberOfExtractedRegions()==(label==7 ? 2 : 1));
        const int count=std::count(masks.at(label).begin(),masks.at(label).end(),1);
        assert(count==(edgeOnly?512:1024)-(label==7?27:0));
        double minZ=1000, maxZ=-1000;
        for (auto& p : mesh.points) {
            const double z=-0.6*(p[1]+20)+0.8*(p[2]-8);
            minZ=std::min(minZ,z); maxZ=std::max(maxZ,z);
        }
        const double inset=std::max(std::abs(minZ+1.5),std::abs(maxZ-22.5));
        // The smoothed boundary may move inwards, but must still contain
        // the outermost row of voxel centres on the oblique axis.
        assert(inset < (iterations ? 1.5 : 1e-4));
        vtkNew<vtkMassProperties> mass;
        mass->SetInputData(poly); mass->Update();
        if (!iterations) assert(std::abs(mass->GetVolume()-count*9.0)<1e-3);
        printf("Surface Nets %s iterations=%d label=%d faces=%zu shared=%zu mask=%.3f mesh=%.3f mm3 inset=%.6f mm\n",
               edgeOnly?"edge":"face",iterations,label,mesh.faces.size(),mesh.shared.size(),count*9.0,mass->GetVolume(),inset);
    }
    Grid irregular=g; irregular.offsets[7]+=0.5;
    assert(extract(irregular,masks,iterations).empty());
    masks[650][0]=1;
    assert(extract(g,masks,iterations).empty());
}
int main(int argc, char **argv) { @autoreleasepool {
    for (int n : {0,8}) for (bool edgeOnly : {false,true}) compareNets(edgeOnly,n);
    std::string directory=argv[1], name; double volume; int components, euler, size;
    std::ifstream expected(directory+"/expected.txt");
    while(expected >> name >> volume >> components >> euler >> size) {
        auto points=[NSData dataWithContentsOfFile:@((directory+"/"+name+".points").c_str())];
        auto triangles=[NSData dataWithContentsOfFile:@((directory+"/"+name+".faces").c_str())];
        auto data=HorosSEGSurfacePolyData(points, triangles);
        assert(data->GetNumberOfPolys()>0);
        auto edges=vtkSmartPointer<vtkFeatureEdges>::New();
        edges->SetInputData(data);edges->BoundaryEdgesOn();edges->NonManifoldEdgesOn();
        edges->FeatureEdgesOff();edges->ManifoldEdgesOff();edges->Update();
        assert((edges->GetOutput()->GetNumberOfCells()==0) == (name!="edge-contact"));
        edges->NonManifoldEdgesOff();edges->Update();
        assert(edges->GetOutput()->GetNumberOfCells()==0); // no missing voxel faces
        auto connectivity=vtkSmartPointer<vtkPolyDataConnectivityFilter>::New();
        connectivity->SetInputData(data);connectivity->SetExtractionModeToAllRegions();connectivity->Update();
        assert(connectivity->GetNumberOfExtractedRegions()==components);
        std::set<std::pair<vtkIdType,vtkIdType>> undirected;
        vtkIdType count;const vtkIdType *ids;data->GetPolys()->InitTraversal();
        while(data->GetPolys()->GetNextCell(count,ids)) {
            assert(count==3);
            for(int i=0;i<3;++i) undirected.insert(std::minmax(ids[i],ids[(i+1)%3]));
        }
        assert(data->GetNumberOfPoints()-undirected.size()+data->GetNumberOfPolys()==euler);
        auto mass=vtkSmartPointer<vtkMassProperties>::New();mass->SetInputData(data);mass->Update();
        assert(fabs(mass->GetVolume()-volume)<1e-8);
        double bounds[6]; data->GetBounds(bounds);
        assert(fabs(bounds[0]+0.75)<1e-12 && fabs(bounds[1]-(size-0.5)*1.5)<1e-12);
        assert(fabs(bounds[2]+1)<1e-12 && fabs(bounds[3]-(size-0.5)*2)<1e-12);
        assert(fabs(bounds[4]+1.5)<1e-12 && fabs(bounds[5]-(size-0.5)*3)<1e-12);
        printf("PASS: VTK %s complete boundary, components=%d, Euler=%d, volume=%.6f mm3\n",name.c_str(),components,euler,mass->GetVolume());
        auto plane=vtkSmartPointer<vtkPlane>::New();plane->SetOrigin(0,0,3);plane->SetNormal(0,0,1);
        auto cut=vtkSmartPointer<vtkCutter>::New();cut->SetInputData(data);cut->SetCutFunction(plane);cut->Update();
        auto contour=cut->GetOutput();contour->GetLines()->InitTraversal();double length=0;
        while(contour->GetLines()->GetNextCell(count,ids))for(vtkIdType i=1;i<count;++i) {
            double a[3],b[3];contour->GetPoint(ids[i-1],a);contour->GetPoint(ids[i],b);
            assert(fabs(a[2]-3)<1e-12 && fabs(b[2]-3)<1e-12);
            length+=hypot(hypot(a[0]-b[0],a[1]-b[1]),a[2]-b[2]);
        }
        double expectedLength=(name=="solid" || name=="edge-contact")?28:(name=="separate"?14:42);
        assert(fabs(length-expectedLength)<1e-9);
        // The MPR's default planes sit on voxel faces (z=1.5 here); the shared cut
        // must still return the section of the row just past the face.
        double faceOrigin[3]={0,0,1.5}, faceNormal[3]={0,0,1};
        auto faceCut=HorosSEGSurfaceCut(data,faceOrigin,faceNormal);faceCut->GetLines()->InitTraversal();double faceLength=0;
        while(faceCut->GetLines()->GetNextCell(count,ids))for(vtkIdType i=1;i<count;++i) {
            double a[3],b[3];faceCut->GetPoint(ids[i-1],a);faceCut->GetPoint(ids[i],b);
            assert(fabs(a[2]-1.5)<1e-3 && fabs(b[2]-1.5)<1e-3);
            faceLength+=hypot(a[0]-b[0],a[1]-b[1]);
        }
        assert(fabs(faceLength-expectedLength)<1e-9);
        double zeroNormal[3]={0,0,0};
        assert(HorosSEGSurfaceCut(data,faceOrigin,zeroNormal)->GetNumberOfLines()==0);
        uint64_t invalid[]={UINT64_MAX,1,2};
        assert(HorosSEGSurfacePolyData(points,[NSData dataWithBytes:invalid length:sizeof(invalid)])->GetNumberOfPoints()==0);
        assert(HorosSEGSurfacePolyData([points subdataWithRange:NSMakeRange(0,points.length-1)],triangles)->GetNumberOfPoints()==0);
    }
    assert(HorosSEGSurfacePolyData(nil,nil)->GetNumberOfPoints()==0);
}}
'''
with tempfile.TemporaryDirectory(prefix='horos-seg-vtk-') as folder:
    tmp = Path(folder)
    (tmp/'main.swift').write_text(swift)
    (tmp/'test.mm').write_text(cpp)
    subprocess.run(['xcrun', 'swiftc', *isix_modules.module_flags('IsiXDICOMFile', tmp/'modules'), *[str(root/'Horos/Sources'/name) for name in
        ('HorosSEGSurface.swift', 'DicomSEG.swift', 'ROISurfaceAlgorithm.swift')],
        str(tmp/'main.swift'), '-o', str(tmp/'extract')], check=True)
    subprocess.run([str(tmp/'extract'), str(tmp)], check=True)
    # VTK as the app links it: the one archive Horos/Scripts/VTK/Make.sh wraps.
    libs = [install / 'wlib' / 'libVTK.a']
    subprocess.run(['xcrun', 'clang++', '-std=c++17', '-fsanitize=address,undefined',
        '-I'+str(install/'include'), '-I'+str(root/'Horos/Sources'), '-I'+str(root/'tests'), str(tmp/'test.mm'),
        *map(str,libs), '-framework', 'Foundation', '-o', str(tmp/'test')], check=True)
    subprocess.run([str(tmp/'test'), str(tmp)], check=True)

# ROIVolumeView is Swift: its Iso Contour is isoContourActor(for:...), whose
# mesh the VTK adapter turns into polygon data with the bridge tested above.
source = args.roi_source.read_text(encoding='utf-8')
assert '// Iso Contour:' in source, 'legacy border-erasing Iso Contour must use the shared extractor'
assert 'isoContourActor(for:' in source.split('// Iso Contour:')[1].split('case 1:')[0]
start = source.index('private static func isoContourActor(')
iso = source[start:source.index('\n    }\n', start)]
assert 'HorosSEGSurface.mesh(binaryFrames:' in iso
# The mesh carries texture coordinates for the view's texture.
assert 'IsiXVTKActor.sphereMappedMesh(vertices: surface.vertices, triangles: surface.triangles)' in iso
gate = iso[iso.index('guard !surface.vertices'):iso.index('IsiXVTKActor.sphereMappedMesh(')]
assert 'surface.closed' not in gate, 'non-manifold voxel contacts must not suppress the ROI volume window'
assert 'surface.vertices.isEmpty' in gate and 'surface.triangles.isEmpty' in gate
assert 'z = 1' not in iso and 'count - 1' not in iso
assert 'clipMin: NSPoint(x: 0, y: 0), clipMax: NSPoint(x: p.pwidth, y: p.pheight)' in iso
assert 'delaunayHull' not in iso and 'Delaunay' not in iso
adapter = (root / 'Horos/Sources/Adapters/VTK/IsiXVTKSceneActors.mm').read_text()
assert 'mapper->SetInputData(HorosSEGSurfacePolyData(vertices, triangles));' in adapter
sphere_mapped = adapter[adapter.index('+ (instancetype)sphereMappedMeshWithVertices:'):]
assert 'HorosSEGSurfacePolyData(vertices, triangles);' in sphere_mapped.split('\n}\n')[0]
print('PASS: active ROIVolumeView uses the tested shared extractor and keeps all border voxels')
