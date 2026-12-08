#!/usr/bin/env python3
"""Brazilian Portuguese names a plug-in one way, and a bundle a package.

The menu bar, the manager's window and its tab write «Plug-ins», and the
states and reasons the manager lists used to write «plugin» in the same
window. Every pt-BR text now takes the spelling of the Plugins menu, in the
singular and the plural, and the manager is always «Gerenciador de plug-ins».
A bundle is a «pacote», as in the rest of the application, never the Finder's
«pacote configurável».

The catalogs and the localized nibs of pt-BR are read; only the texts a user
sees count, not class names, identifiers or image names.

    python3 tests/test-brazilian-portuguese-plugin-terms.py
"""
import base64
import json
from pathlib import Path
import re
import subprocess
import sys
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
LOCALE = ROOT / 'Horos/Resources/pt-BR.lproj'
failures = []


def check(condition, message):
    if not condition:
        failures.append(message)
        print('FAIL:', message)


def load_catalog(path):
    return json.loads(subprocess.check_output(['plutil', '-convert', 'json', '-o', '-', str(path)]))


VISIBLE = {'title', 'label', 'paletteLabel', 'toolTip', 'placeholderString', 'alternateTitle', 'stringValue'}
STRING_KEYS = VISIBLE | {'NSDisplayName', 'NSDisplayPattern', 'NSNullPlaceholder', 'NSNoSelectionPlaceholder'}


def nib_texts(path):
    for node in ET.parse(path).getroot().iter():
        for attribute in VISIBLE & node.attrib.keys():
            yield node.get(attribute)
        if node.tag == 'string' and node.get('key') in STRING_KEYS:
            value = node.text or ''
            if node.get('base64-UTF8') == 'YES':
                value = value.strip()
                value = base64.b64decode(value + '=' * (-len(value) % 4)).decode('utf-8')
            yield value


catalog = load_catalog(LOCALE / 'Localizable.strings')
texts = [(f'Localizable.strings "{key[:50]}"', value) for key, value in catalog.items()]
for strings in sorted(LOCALE.glob('*.strings')):
    if strings.name != 'Localizable.strings':
        texts += [(f'{strings.name} "{key[:50]}"', value) for key, value in load_catalog(strings).items()]
nibs = sorted(LOCALE.glob('*.xib'))
for nib in nibs:
    texts += [(nib.name, text) for text in nib_texts(nib) if text]

# The spelling is the one of the Plugins menu: its title in the menu bar is the catalog's.
menu = ET.parse(LOCALE / 'MainMenu.xib').getroot()
report = menu.find('.//menuItem[@identifier="org.horos.menu.plugins.report"]')
plugins_menu = next((item for item in menu.iter('menuItem')
                     if report is not None and report in item.iter('menuItem') and item is not report), None)
check(plugins_menu is not None and plugins_menu.get('title') == catalog.get('Plugins'),
      f'the Plugins menu is not titled by the catalog: {plugins_menu.get("title") if plugins_menu is not None else None!r}')
spelling = catalog.get('Plugins', '')
check(spelling == 'Plug-ins', f'the Plugins menu is no longer «Plug-ins»: {spelling!r}')
check(catalog.get('Plugin Manager') == 'Gerenciador de plug-ins', 'the window of the manager is not «Gerenciador de plug-ins»')

word = re.compile(r'\bplug-?ins?\b', re.IGNORECASE)
allowed = {'plug-in', 'plug-ins'}
used = {}
for where, text in texts:
    for found in word.findall(text):
        used.setdefault(found.lower(), []).append(where)
        check(found.lower() in allowed, f'{where}: «{found}» instead of «plug-in»: {text[:90]!r}')
    for manager in re.findall(r'Gerenciador de [Pp]lug-?ins?', text):
        check(manager == 'Gerenciador de plug-ins', f'{where}: the manager is named «{manager}»: {text[:90]!r}')
    check(not re.search(r'pacotes? configur[aá]ve(?:l|is)', text, re.IGNORECASE),
          f'{where}: a bundle is a «pacote», not a «pacote configurável»: {text[:90]!r}')
check(len(used) > 1 and set(used) <= allowed, f'spellings of plug-in in pt-BR: {sorted(used)}')

# The bundle of a plug-in is the plug-in's, not a package of plug-ins.
check(catalog.get('The plugin bundle could not be opened. Reinstall a complete compatible copy from its author.', '')
      .startswith('O pacote do plug-in '), 'the bundle of a plug-in is called a package of plug-ins')

if failures:
    sys.exit(1)
count = sum(len(places) for places in used.values())
print(f'PASS: {count} pt-BR plug-in words in {len(catalog)} catalog entries and {len(nibs)} nibs, all «plug-in(s)»; '
      'the manager is «Gerenciador de plug-ins»; no «pacote configurável».')
