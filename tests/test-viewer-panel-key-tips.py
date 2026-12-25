#!/usr/bin/env python3
"""The help tags of the 2D viewer's sheets name the key that presses the button, in every language.

In the comments sheet Return presses "study" and writes the text to the study.
The help tags said that Return was the key of "series" and Option-Return the
one of "study", so a text meant for the series replaced the comment of the
study. "Save", in the sheet of the workspace state, answers Return too and said
Option-Return.

In each copy of ViewerPanels.xib, "study" and "Save" have Return for their key,
without a modifier, and the same help tag, the name of that key; "series" has
no key and no help tag; no other button has that help tag. The numbers by
which the comments sheet writes to the series (1) or to the study (2) are as
before.
Spanish, Italian and Japanese have no copy: they read the English one with the
texts of their catalogs, which must have the word.
"""
from pathlib import Path
import plistlib
import subprocess
import sys
import xml.etree.ElementTree as ElementTree

RESOURCES = Path(__file__).resolve().parents[1] / 'Horos/Resources'
SERIES, STUDY, SAVE = '1075', '1957', 'jAv-BO-Ihr'
TAGS = {SERIES: '1', STUDY: '2'}     # of the comments sheet
NAMES = {'en': 'return', 'ar': 'العودة', 'de': 'Eingabe', 'fr': 'retour', 'hi': 'वापस करना', 'ko': 'Return', 'pt-BR': 'retornar',
         'ru': 'return', 'zh-Hans': '返回'}
failures = []


def key(cell):
    """The key equivalent of a button's cell and its modifiers."""
    text = cell.find("string[@key='keyEquivalent']")
    pressed = cell.get('keyEquivalent') or ('' if text is None else {'DQ': '\r'}.get(text.text.strip(), text.text.strip()))
    mask = cell.find("modifierMask[@key='keyEquivalentModifierMask']")
    return pressed, sorted(name for name, value in (mask.attrib if mask is not None else {}).items() if value == 'YES')


for language, name in NAMES.items():
    buttons = {button.get('id'): button for button in ElementTree.parse(RESOURCES / f'{language}.lproj/ViewerPanels.xib').iter('button')}
    for identifier in (SERIES, STUDY, SAVE):
        button = buttons[identifier]
        cell = button.find('buttonCell')
        expected = (('', []), None) if identifier == SERIES else (('\r', []), name)
        if (key(cell), button.get('toolTip')) != expected:
            failures.append(f'{language}: "{cell.get("title")}" has the key {key(cell)} and says {button.get("toolTip")!r}')
        if identifier in TAGS and cell.get('tag') != TAGS[identifier]:
            failures.append(f'{language}: "{cell.get("title")}" has the tag {cell.get("tag")}, not {TAGS[identifier]}')
    named = {identifier for identifier, button in buttons.items() if button.get('toolTip') == name}
    if named != {STUDY, SAVE}:
        failures.append(f'{language}: the buttons that say {name!r} are {sorted(named)}')
if len(list(RESOURCES.glob('*.lproj/ViewerPanels.xib'))) != len(NAMES):
    failures.append('a copy of ViewerPanels.xib is not checked')

for language in ('es', 'it-IT', 'ja-JP'):
    catalog = plistlib.loads(subprocess.run(['plutil', '-convert', 'xml1', '-o', '-', str(RESOURCES / f'{language}.lproj/Localizable.strings')],
                                            capture_output=True, check=True).stdout)
    if not catalog.get(NAMES['en']):
        failures.append(f'{language}: the catalog has no "{NAMES["en"]}"')

if failures:
    print(*(f'FAIL: {failure}' for failure in failures), sep='\n')
    sys.exit(1)
print(f'ok: the buttons that Return presses say so, and no other does, in {len(NAMES)} copies of the nib and three catalogs')
