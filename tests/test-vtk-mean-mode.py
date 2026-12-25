#!/usr/bin/env python3
"""The mean projection is a mode of each ray cast mapper, not of the process.

VTK's mean in Horos was a static flag in the MIP helper, `vtkMeanIPMode`, that
MPRController and CPRController wrote when their own window changed mode and
every mapper of the process read: a 3D viewer in MIP drew a mean once any MPR
or CPR had switched to mean, two MPR windows decided each other's projection,
and a 3D viewer's own mode 3 was a MinIP unless another window had turned the
flag on. Checked here:

* the helper keeps no mode of its own and reads the mode of the mapper that
  draws; the mapper declares it, off by default;
* the 3D view turns it on for mode 3 and off for 0-2, on its own mapper and on
  a fused series' mapper;
* the MPR and CPR controllers set the mode through the view, and nothing in
  the sources or tools writes a process-wide flag any more;
* a ray without a sample no longer divides by zero.

`<git revision>` as an optional argument reads the sources from that revision,
the negative control.
"""
from pathlib import Path
import re
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(path):
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', revision + ':' + path], stderr=subprocess.DEVNULL).decode('latin1')
    return (root / path).read_bytes().decode('latin1')


def files(pattern):
    if revision:
        listing = subprocess.check_output(['git', '-C', str(root), 'ls-tree', '-r', '--name-only', revision]).decode()
        return [name for name in listing.splitlines() if re.fullmatch(pattern, name)]
    return [str(path.relative_to(root)) for path in root.glob('**/*') if re.fullmatch(pattern, str(path.relative_to(root)))]


failures = []
helper = read('Horos/Sources/Adapters/VTK/vtkHorosFixedPointVolumeRayCastMIPHelper.cxx')
mapper = read('Horos/Sources/Adapters/VTK/vtkHorosFixedPointVolumeRayCastMapper.h')
try:
    view = read('Horos/Sources/VRView.m')
except (OSError, subprocess.CalledProcessError):
    # The class is Swift since (VRView.swift): its extensions are read below.
    view = ''

if re.search(r'static\s+int\s+vtkMeanIPMode', helper) or 'setvtkMeanIPMode' in helper:
    failures.append('the MIP helper still keeps a process-wide mean flag')
if 'int meanIP = HorosMeanIntensity(mapper);' not in helper:
    failures.append('the MIP helper does not read the mean mode of the mapper that draws')
if not re.search(r'dynamic_cast<vtkHorosFixedPointVolumeRayCastMapper \*>\(mapper\);\s*return horos && horos->GetMeanIntensity\(\);', helper):
    failures.append('the mean mode is not read from the Horos mapper')
if 'maxValue = hits ? total / hits : 0;' not in helper:
    failures.append('a ray without a sample still divides by zero')
for needle in ('void SetMeanIntensity(bool on) { this->MeanIntensity = on; }', 'bool GetMeanIntensity() const { return this->MeanIntensity; }',
               'bool MeanIntensity = false;'):
    if needle not in mapper:
        failures.append('the mapper does not keep its own mean mode, off by default: ' + needle)

def method(source, signature):
    start = source.find(signature)
    if start < 0: return ''
    depth, index = 0, source.index('{', start)
    while True:
        if source[index] == '{': depth += 1
        elif source[index] == '}':
            depth -= 1
            if depth == 0: return source[start:index + 1]
        index += 1

# The view's mappers are its VTK adapter's, which sets their mode.
pipeline = read('Horos/Sources/Adapters/VTK/IsiXVTKVolumePipeline.mm')
set_mode = method(pipeline, 'static void IsiXVTKSetBlendMode(vtkHorosFixedPointVolumeRayCastMapper *mapper, long modeID)')
if 'mapper->SetMeanIntensity( modeID == 3);' not in set_mode:
    failures.append('the adapter does not set a mapper\'s mean for mode 3 only')
# The modes are Swift (VRView+Engine.swift), an extension of the view; a
# revision that still has them in VRView.m is read there.
if '- (void) setMode: (long) modeID' in view:
    view_mode = method(view, '- (void) setMode: (long) modeID')
    view_blending_mode = method(view, '- (void) setBlendingMode: (long) modeID')
    sets_volume, sets_blending = '[vtk setVolumeBlendMode: modeID];', '[vtk setBlendingBlendMode: modeID];'
else:
    view_engine = read('Horos/Sources/VRView+Engine.swift')
    view_mode = method(view_engine, 'func setMode(_ modeID: Int)')
    view_blending_mode = method(view_engine, 'func setBlendingMode(_ modeID: Int)')
    # The MPR's hidden view draws a slab of a single sample as the mean, whatever its projection (MPRPlaneRules.rayCastMode).
    sets_volume = 'horos_vtk.setVolumeBlendMode(rayCastMode(modeID, of: horos_firstObject))'
    sets_blending = 'horos_vtk.setBlendingBlendMode(rayCastMode(modeID, of: horos_blendingFirstObject))'
    ray_cast = method(view_engine, 'func rayCastMode(_ modeID: Int, of first: DCMPix?) -> Int')
    if 'horos_controller?.style() == "noNib" else { return modeID }' not in ray_cast or \
            'MPRPlaneRules.rayCastMode(modeID, thickness: getClippingRangeThicknessInMm(), sampleStep: step)' not in ray_cast:
        failures.append('the ray casters of the MPR\'s hidden view do not draw a slab of a single sample as the mean')
    thickness = method(read('Horos/Sources/VRView+Crop.swift'), 'private func applyClippingRangeThickness(_ thickness: Double)')
    if not 0 <= thickness.find('horos_clippingRangeThickness = c') < thickness.find('vtk.setVolumeBlendMode(rayCastMode(renderingMode, of: horos_firstObject))') \
            < thickness.find('setBlendingMode(renderingMode)'):
        failures.append('a new thickness of the slab leaves the ray casters in the mode of the one before')
if sets_volume not in view_mode or \
        'IsiXVTKSetBlendMode(mapper, mode);' not in method(pipeline, '- (void)setVolumeBlendMode:(long)mode') or \
        '_o->volumeMapper;' not in method(pipeline, '- (void)setVolumeBlendMode:(long)mode'):
    failures.append('the 3D view does not set its mapper\'s mean for mode 3 only')
if sets_blending not in view_blending_mode or \
        'IsiXVTKSetBlendMode(mapper, mode);' not in method(pipeline, '- (void)setBlendingBlendMode:(long)mode') or \
        '_o->blendingVolumeMapper;' not in method(pipeline, '- (void)setBlendingBlendMode:(long)mode'):
    failures.append('the 3D view does not set a fused series\' mean for mode 3 only')
# MPRController and CPRController are Swift; an earlier revision has the Objective-C.
for name, spellings in (('Horos/Sources/MPRController', (('.swift', 'mprView1?.vrView?.setMode(Int(_clippingRangeMode))'),
                                                         ('.m', '[mprView1.vrView setMode: clippingRangeMode];'))),
                        ('Horos/Sources/CPRController', (('.swift', 'mprView1?.vrView?.setMode(Int(_clippingRangeMode))'),
                                                         ('.m', '[mprView1.vrView setMode: clippingRangeMode];')))):
    for extension, spelling in spellings:
        try:
            controller = read(name + extension)
        except (FileNotFoundError, subprocess.CalledProcessError):
            continue
        if spelling not in controller:
            failures.append(name + extension + ' no longer sets its view\'s mode')
        break
    else:
        failures.append(name + ' has no source')
writers = [name for name in files(r'(Horos/Sources|tools)/.*\.(m|mm|h|cxx|cpp|c|py|swift)') if 'setvtkMeanIPMode' in read(name)]
if writers:
    failures.append('the process-wide mean flag is still written by: ' + ', '.join(sorted(writers)))

if failures:
    for failure in failures:
        print('FAIL: ' + failure)
    sys.exit(1)
print('ok: the mean projection is a mode of each mapper, set by its own view')
