#!/usr/bin/env python3
"""Verify production VR orientation positions with actual VTK font bounds."""
from pathlib import Path
import subprocess
import sys
import tempfile
root=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(root/'tests'))
import vtk_pattern_window
install=root/'build/Build/Intermediates.noindex/Horos.build/Release/VTK.build/Install'
if not (install/'lib').is_dir():
    print('needs built VTK libraries in', install, file=sys.stderr)
    sys.exit(2)
# The labels are placed where the VTK adapter makes the view's texts.
pipeline='Horos/Sources/Adapters/VTK/IsiXVTKVolumePipeline.mm'
source=(subprocess.check_output(['git','show',sys.argv[1]+':'+pipeline]) if len(sys.argv)>1 else (root/pipeline).read_bytes()).decode('latin1')
a=source.index('        o->oText[ 0]->GetPositionCoordinate()->SetValue( 0.01, 0.5);')
b=source.index('    });',a)
positions=source[a:b].replace('o->oText','oText')
actors='Horos/Sources/Adapters/VTK/IsiXVTKVolumeActors.mm'
actor_source=(subprocess.check_output(['git','show',sys.argv[1]+':'+actors]) if len(sys.argv)>1 else (root/actors).read_bytes()).decode('latin1')
start=actor_source.index('IsiXVTKVolumeRun("setOrientationText", {}, [&] {')+len('IsiXVTKVolumeRun("setOrientationText", {}, [&] {')
set_text=actor_source[start:actor_source.index('});',start)]
code=r'''
#include <vtkAutoInit.h>
#include "vtk_pattern_scene.h"
VTK_MODULE_INIT(vtkRenderingFreeType);
#include <vtkRenderWindow.h>
#include <vtkRenderer.h>
#include <vtkTextActor.h>
#include <vtkTextProperty.h>
#include <vtkCoordinate.h>
#include <cstdio>
#include <cstring>
int main(){
 for(int size:{256,512,768})for(int dpi:{72,144,288})for(auto label:{"S ","I ","PAPRLE ","CRDIRT "}){
  auto window=vtkRenderWindow::New();window->SetSize(size,size);window->SetDPI(dpi);
  auto renderer=vtkRenderer::New();window->AddRenderer(renderer);
  vtkTextActor *oText[5];for(int i=0;i<5;i++){
   oText[i]=vtkTextActor::New();oText[i]->GetTextProperty()->SetFontSize(16);
   oText[i]->SetTextScaleModeToNone();oText[i]->GetPositionCoordinate()->SetCoordinateSystemToNormalizedViewport();
   oText[i]->GetTextProperty()->SetBold(true);oText[i]->GetTextProperty()->SetShadow(true);oText[i]->GetTextProperty()->SetShadowOffset(1,1);
  }
POSITIONS
  for(int index=0;index<4;index++){
    auto actor = oText[index]; const char *text = label;
    SET_TEXT
  }
  for(int i:{0,1,2,3}){
   double box[4];oText[i]->GetBoundingBox(renderer,box);
   int *point=oText[i]->GetPositionCoordinate()->GetComputedDisplayValue(renderer);
   if(point[0]+box[0]<0 || point[0]+box[1]>=size){fprintf(stderr,"FAIL: %s at edge %d crosses %d-pixel viewport at DPI %d (x %.0f..%.0f)\n",label,i,size,dpi,point[0]+box[0],point[0]+box[1]);return 1;}
   if(point[1]+box[2]<0 || point[1]+box[3]>=size){fprintf(stderr,"FAIL: orientation %d crosses %d-pixel viewport at DPI %d (y %.0f..%.0f)\n",i,size,dpi,point[1]+box[2],point[1]+box[3]);return 1;}
  }
  for(auto actor:oText)actor->Delete();renderer->Delete();window->Delete();
 }
 puts("PASS: single and multi-character orientation bounds remain inside 256/512/768 viewports at DPI 72/144/288");
}
'''.replace('POSITIONS',positions).replace('SET_TEXT',set_text)
with tempfile.TemporaryDirectory(prefix='horos-orientation-bounds-') as directory:
    p=Path(directory);(p/'test.mm').write_text(code);(p/'vtk_pattern_scene.h').write_text(vtk_pattern_window.WINDOW+vtk_pattern_window.SCENE)
    # VTK as the app links it: the one archive Horos/Scripts/VTK/Make.sh wraps.
    libs = [install / 'wlib' / 'libVTK.a']
    subprocess.run(['xcrun','clang++','-std=c++17','-fsanitize=address','-I'+str(install/'include'),'-I'+str(root/'Horos/Sources'),str(p/'test.mm'),str(root/'Horos/Sources/Adapters/VTK/SceneFactory.cxx'),*[str(x) for x in libs],'-lz','-framework','Cocoa','-o',str(p/'test')],check=True)
    subprocess.run([str(p/'test')],check=True)
