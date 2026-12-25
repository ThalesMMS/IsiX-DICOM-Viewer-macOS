#!/usr/bin/env python3
"""Both plugin tabs share a structure across localizations. Only the catalog tab triggers a fetch."""
from pathlib import Path
import re
import sys

root = Path(__file__).resolve().parents[1]
failures = []


def element(text, tag, ident):
    """The <tag ... id="ident"> element, to its closing tag, or ''."""
    start = re.search(r'\n([ ]*)<%s\b[^>]*\bid="%s"' % (tag, re.escape(ident)), text)
    if not start:
        return ''
    close = '\n%s</%s>' % (start.group(1), tag)
    end = text.find(close, start.end())
    return text[start.start():end + len(close)] if end >= 0 else ''


def structure(text):
    """The nib with its localized texts blanked."""
    return re.sub(r'\b(title|label|placeholderString|toolTip)="[^"]*"', r'\1=""', text)


xibs = sorted(root.glob('Horos/Resources/*.lproj/PluginManager.xib'))
# English and the eight languages that have a copy of the nib; the others read the English nib's texts from their
# catalog.
if len(xibs) != 9:
    failures.append(f'expected 9 copies of PluginManager.xib, found {len(xibs)}')
shapes = {}
for xib in xibs:
    name = xib.relative_to(root)
    text = xib.read_text(encoding='utf-8')
    shapes[name] = structure(text)
    ids = [item_id for _, item_id in re.findall(r'<tabViewItem label="[^"]*" identifier="([^"]*)" id="([^"]+)"', text)]
    if ids != ['14', 'catalog-tab']:
        failures.append(f'{name}: tabs {ids}, expected installed and available plugins')
    outlets = dict(re.findall(r'<outlet property="([^"]+)" destination="([^"]+)"', text))
    for outlet in outlets:
        if outlet.lower().startswith(('osirix', 'horosplugin')) or 'validatedInHorosBox' in outlet:
            failures.append(f'{name}: still connects {outlet}')
    if re.search(r'selector="(?:downloadOsiriXPlugin|changeOsiriXPluginWebView|downloadHorosPlugin|changeHorosPluginWebView):"', text):
        failures.append(f'{name}: still sends a catalog action')
    if '<wkWebView' in text or 'WebKit2IBPlugin' in text:
        failures.append(f'{name}: still has a catalog web view')
    installed = element(text, 'view', '15')
    for outlet, tag in (('downloadStatusTextField', 'textField'), ('downloadStatusProgressIndicator', 'progressIndicator')):
        destination = outlets.get(outlet)
        if not destination:
            failures.append(f'{name}: does not connect {outlet}')
        elif not re.search(r'<%s\b[^>]*\bid="%s"' % (tag, re.escape(destination)), installed):
            failures.append(f'{name}: {outlet} is not a {tag} of the Installed Plugins tab')
english = next((shape for name, shape in shapes.items() if name.parent.name == 'en.lproj'), None)
if english is None:
    failures.append('no English PluginManager.xib')
else:
    for name, shape in shapes.items():
        if shape != english:
            failures.append(f'{name}: its structure differs from the English nib')

controller = (root / 'Horos/Sources/PluginManagerController.swift').read_text(encoding='utf-8')
footer = 'NSLocalizedString("IsiX does not validate plugins for clinical use."'
if controller.count(footer) != 1 or not re.search(
        r'func addClinicalUseNotice\(\).*?tabView\.superview.*?' + re.escape(footer) + r'.*?content\.addSubview\(notice\)',
        controller, re.S):
    failures.append('the two tabs must share a single clinical use notice outside their lists')
if not re.search(r'func windowDidLoad\(\)\s*\{[^}]*addClinicalUseNotice\(\)', controller):
    failures.append('the manager must add the shared notice when loading its window')
focus = re.search(r'func windowDidBecomeMain\([^)]*\)\s*\{(.*?)\}', controller, re.S)
if not focus or 'Alert' in focus.group(1) or 'addClinicalUseNotice' in focus.group(1):
    failures.append('focusing the manager must neither show a dialog nor add another notice')
# Opening the manager is no reason to close what is being read: no plugin is unloaded while the application runs.
# The file has more than one window controller; the manager's is the one that lists the plugins.
show = next((body for body in re.findall(r'override func showWindow\(.*?\n    \}\n', controller, re.S)
             if 'refreshPluginList()' in body), '')
if 'super.showWindow(sender)' not in show:
    failures.append('PluginManagerController.swift no longer shows its window in showWindow: revisit the check below')
elif re.search(r'ViewerController|ViewerRegistry|viewerRegistry|closeAllWindows|ViewerUnstoredROIs', show):
    failures.append('opening the manager closes the viewers, or asks to')
for gone in ('OSIRIX_PLUGIN_LIST', 'osirixPlugin', 'availableOsiriXPlugins', 'downloadOsiriXPlugin',
             'setOsiriXPluginDownloadURL', 'validatedInHorosBox',
             'HOROS_PLUGIN_LIST', 'HorosLoadPluginCatalog', 'horosPlugin', 'availableHorosPlugins', 'downloadHorosPlugin',
             'setHorosPluginDownloadURL', 'loadSubmitPluginPage', 'sendPluginSubmission', 'WKWebView', 'import WebKit',
             'CatalogNavigation', 'DispatchQueue.global'):
    if gone in controller:
        failures.append(f'PluginManagerController.swift still has {gone}')
if '@objc(downloadPluginUpdate:)' not in controller:
    failures.append('PluginManagerController.swift has no -downloadPluginUpdate:')
if not re.search(r'func statusControls\(forPath path: String\)[^{]*\{\s*return \(downloadStatusTextField, downloadStatusProgressIndicator\)', controller):
    failures.append('PluginManagerController.swift does not report downloads in the Installed Plugins status line')

manager = (root / 'Horos/Sources/PluginManager.swift').read_text(encoding='utf-8')
if 'PluginCatalogPane.checkUpdates()' not in manager or 'catalogPane.reload()' not in controller:
    failures.append('Missing catalog update or tab selection action')
if 'downloadPluginUpdate:' in manager:
    failures.append('Updates must go through the verified catalog')
for gone in ('downloadOsiriXPlugin:', 'setOsiriXPluginDownloadURL:', 'downloadHorosPlugin:', 'setHorosPluginDownloadURL:'):
    if gone in manager:
        failures.append(f'PluginManager.swift still sends {gone}, which the controller no longer answers')
if '@objc(checkForOsiriXPluginsUpdates:)' not in manager:
    failures.append('PluginManager.swift no longer keeps -checkForOsiriXPluginsUpdates:')
if re.search(r'contains\("(horosplugin|osirixplugin)"\)', manager):
    failures.append('PluginManager.swift still downloads a former plugin package as an update')

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print(f'PASS: {len(xibs)} localized plugin managers include both tabs and keep the legacy actions disconnected')
