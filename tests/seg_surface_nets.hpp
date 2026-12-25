// Evaluation only. Keep the viewer's measurements and default surfaces on
// the original masks. The input coordinates refer to voxel centres.
#pragma once
#include <vtkCellData.h>
#include <vtkDataArray.h>
#include <vtkImageData.h>
#include <vtkNew.h>
#include <vtkPolyData.h>
#include <vtkSurfaceNets3D.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <map>
#include <vector>

namespace SEGComparison {
using Point = std::array<double,3>;
using Face = std::array<uint64_t,3>;
using Mask = std::vector<uint8_t>;
struct Mesh {
    std::vector<Point> points;
    std::vector<Face> faces;
    std::vector<Face> shared;
};
struct Grid {
    int width, height, depth;
    double dx, dy;
    Point origin, column, row, normal;
    std::vector<double> offsets;
};

// No implicit priority between overlapping masks. An irregular slice grid
// does not have a single world-to-index transform.
inline std::map<uint16_t, Mesh> extract(const Grid& g, const std::map<uint16_t, Mask>& masks, int iterations)
{
    if (g.width <= 0 || g.height <= 0 || g.depth < 2 || g.offsets.size() != size_t(g.depth)) return {};
    const double dz = g.offsets[1] - g.offsets[0];
    if (!(dz > 0 && g.dx > 0 && g.dy > 0)) return {};
    for (int z=0; z<g.depth; ++z)
        if (std::abs(g.offsets[z] - g.offsets[0] - z*dz) > 1e-6) return {};
    // The exterior layer closes objects touching the edge of the image.
    vtkNew<vtkImageData> image;
    image->SetDimensions(g.width+2, g.height+2, g.depth+2);
    image->SetSpacing(g.dx, g.dy, dz);
    image->SetOrigin(-g.dx, -g.dy, -dz);
    image->AllocateScalars(VTK_UNSIGNED_SHORT, 1);
    std::fill_n(static_cast<uint16_t*>(image->GetScalarPointer()), image->GetNumberOfPoints(), 0);
    vtkNew<vtkSurfaceNets3D> net;
    net->SetInputData(image);
    int index = 0;
    for (auto& [label, mask] : masks) {
        if (!label || mask.size() != size_t(g.width)*g.height*g.depth) return {};
        net->SetLabel(index++, label);
        for (int z=0; z<g.depth; ++z) for (int y=0; y<g.height; ++y) {
            auto row = static_cast<uint16_t*>(image->GetScalarPointer(1, y+1, z+1));
            for (int x=0; x<g.width; ++x) if (mask[(z*g.height+y)*g.width+x]) {
                if (row[x]) return {};
                row[x] = label;
            }
        }
    }
    net->SetSmoothing(iterations > 0);
    net->SetNumberOfIterations(iterations);
    net->SetOutputMeshTypeToTriangles();
    net->Update();
    auto data = net->GetOutput();
    auto labels = data->GetCellData()->GetArray("BoundaryLabels");
    if (!labels || labels->GetNumberOfComponents()!=2) return {};
    std::map<uint16_t, Mesh> result;
    std::map<uint16_t,std::vector<int64_t>> indices;
    for (auto& [label, mask] : masks)
        indices[label].resize(data->GetNumberOfPoints(), -1);
    for (vtkIdType i=0; i<data->GetNumberOfCells(); ++i) {
        vtkIdType count; const vtkIdType* ids;
        data->GetCellPoints(i, count, ids);
        if (count != 3) return {};
        const bool internal = labels->GetComponent(i,1) != 0;
        for (int side=0; side<1+int(internal); ++side) {
            const uint16_t label = labels->GetComponent(i,side);
            if (!masks.count(label)) return {};
            auto& mesh = result[label];
            Face face;
            for (int j=0; j<3; ++j) {
                const auto id = ids[side==0 ? j : 2-j];
                auto& k = indices[label][id];
                if (k < 0) {
                    double q[3];
                    data->GetPoint(id,q);
                    Point p;
                    for (int c=0; c<3; ++c)
                        p[c] = g.origin[c] + g.column[c]*q[0] + g.row[c]*q[1] + g.normal[c]*q[2];
                    k = mesh.points.size();
                    mesh.points.push_back(p);
                }
                face[j] = uint64_t(k);
            }
            mesh.faces.push_back(face);
            if (internal) mesh.shared.push_back(face);
        }
    }
    return result;
}
}
