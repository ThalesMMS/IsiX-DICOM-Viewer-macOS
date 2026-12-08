#!/usr/bin/env python3
"""Validate Spanish formats, current nib structure, and optional built resources."""
import importlib.util
import json
from pathlib import Path
import re
import subprocess
import sys
import xml.etree.ElementTree as ET
root=Path(__file__).resolve().parents[1]
def strings(path):
    return json.loads(subprocess.check_output(['plutil','-convert','json','-o','-',str(path)]))
en=strings(root/'Horos/Resources/en.lproj/Localizable.strings')
it=strings(root/'Horos/Resources/es.lproj/Localizable.strings')
assert en.keys()<=it.keys(), 'Catalog keys must contain the current English catalog'
spec=importlib.util.spec_from_file_location('residual',root/'tools/host-localization-residual.py')
residual=importlib.util.module_from_spec(spec)
spec.loader.exec_module(residual)
# Labels of the Viewers settings and of the 2D viewer with a literal percentage, not a format: the number and the sign stay.
literal_percent={'At 100% of resolution','At 150% of resolution','At 200% of resolution',
                 '% subtraction [0.80 ... 1.00] (default 1.00 %)','Fusion : from 0% to 100% (in 20 images)'}
for key in it:
    original=en.get(key,key)
    if key in literal_percent:
        assert re.findall(r'\d+',original)==re.findall(r'\d+',it[key]) and it[key].count('%')==original.count('%'),repr(key)
        continue
    assert residual.format_arguments(original)==residual.format_arguments(it[key]),repr(key)
    assert it[key] or not original, f'Unexpected empty translation: {key}'
subprocess.run([sys.executable,str(root/'tools/localize-main-menu.py'),'--check','--language','es'],check=True)
visible={'title','label','toolTip','placeholderString','alternateTitle','stringValue'}
# The string elements the generator translates: long titles and tooltips, and what a binding shows.
visible_strings=visible|{'NSDisplayName','NSDisplayPattern','NSNullPlaceholder','NSNoSelectionPlaceholder'}
def structural(node):
    text='' if node.tag=='string' and node.get('key') in visible_strings else (node.text or '').strip()
    return (node.tag, sorted((k,v) for k,v in node.attrib.items() if k not in visible),
            text, [structural(child) for child in node])
en_tree=ET.parse(root/'Horos/Resources/en.lproj/MainMenu.xib').getroot()
it_tree=ET.parse(root/'Horos/Resources/es.lproj/MainMenu.xib').getroot()
assert structural(en_tree)==structural(it_tree), 'Localization changed nib structure/connections'
# A manager of something is "Gestor de ...": the words are not left in the English order.
for key, value in it.items():
    assert not re.search(r'\b(?:Plugin|ROI) Gestor\b', value), f'English word order in {key!r}: {value!r}'
assert it['Plugin Manager']=='Gestor de plugins' and it['Plugins Manager...']=='Gestor de plugins...'
assert it_tree.find('.//menuItem[@identifier="org.horos.menu.viewer"]').get('title')=='Visor 2D'
if len(sys.argv)>1:
    resources=Path(sys.argv[1])/'Contents/Resources'
    assert (resources/'es.lproj/MainMenu.nib').exists()
    assert strings(resources/'es.lproj/Localizable.strings')==it
print(f'PASS: {len(it)} catalog keys, format arguments, regenerated menu, unchanged non-text nib structure'+('; built Spanish resources' if len(sys.argv)>1 else ''))
