#!/usr/bin/env python3
"""The reasons the plugins list shows for a version 1 plugin that did not load are localized.

IsiXPluginHost.loadPlugin(at:) answers the state and the reason the plugin
manager records for the bundle. Five of its reasons were written in English in
the code and never passed through the string catalogs: another plugin with the
same identifier, a bundle that could not be opened, a bundle the loader
refused without an error, a plugin that failed to start and one that raised an
exception while starting. Each is asked from the catalogs now, with what
changes (the identifier, what the plugin reported, the exception) as an
argument of the sentence and not as a piece of it.

The placeholders of the empty plugin menus are read here too: choosing one
used to open a page of plugins that this application cannot install, and the
plugin manager's sources name that page no more.

    python3 tests/test-plugin-load-reasons-localized.py
"""
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
failures = []


def check(condition, message):
    if not condition:
        failures.append(message)
        print('FAIL:', message)


host = (ROOT / 'Horos/Sources/IsiXPluginHost.swift').read_text(encoding='utf-8')
start = host.index('    func loadPlugin(at url: URL) -> Outcome {')
loader = host[start:host.index('\n    }\n', start)]

def refusal_reasons(source):
    # A reason can span several lines. Keep the check inside the returns so
    # unrelated constants such as the fallback toolbar symbol are out of scope.
    return re.findall(r'return Outcome\(state: \.(?:incompatible|duplicate|failed),\s*reason:\s*(.+?)\)'
                      r'(?=\n\s*(?:\}|case |default:))', source, re.DOTALL)


def has_literal(reason):
    return re.search(r'(^|\?\?|\+)\s*"', reason) is not None


# Direct, fallback and appended user-facing literals must all be rejected.
for sample in ('"Error"', 'description\n    ?? "Error"', 'description + "Error"'):
    extracted = refusal_reasons('return Outcome(state: .failed, reason: ' + sample + ')\n}')
    check(extracted == [sample] and has_literal(extracted[0]), f'undetected literal in refusal: {sample}')

outcomes = refusal_reasons(loader)
check(len(outcomes) == 7, f'loadPlugin(at:) no longer answers seven reasons for a plugin that did not load: {len(outcomes)}')
for reason in outcomes:
    check(not has_literal(reason), f'a reason of loadPlugin(at:) includes a literal outside the catalogs: {reason[:60]}')

KEYS = {
    'Another plugin with the identifier %@ is already loaded. Remove the duplicate and restart IsiX DICOM Viewer.': 'manifest.identifier as NSString',
    'The plugin bundle could not be opened. Reinstall a complete compatible copy from its author.': None,
    'The bundle loader refused the plugin.': None,
    'The plugin failed to start: %@ Obtain an updated plugin from its author.': 'IsiXUserMessage(for: error) as NSString',
    'The plugin stopped with %@ while starting, and was not loaded. Obtain an updated plugin from its author.': 'exception.description as NSString',
}
for key, argument in KEYS.items():
    asked = f'NSLocalizedString("{key}", comment: '
    check(loader.count(asked) == 1, f'loadPlugin(at:) no longer asks the catalogs for "{key}"')
    if argument is None:
        check(key.count('%@') == 0, f'"{key}" takes an argument nobody gives')
        continue
    at = loader.find(asked)
    sentence = loader[loader.rfind('String(format:', 0, at):loader.find('\n', loader.find('\n', at) + 1)] if at >= 0 else ''
    check(sentence.startswith('String(format: ' + asked) and argument + '))' in sentence and key.count('%@') == 1,
          f'"{key}" is not formatted with {argument} alone')
# What the plugin said is in the sentence the catalogs give, not appended in English.
check('\\(IsiXUserMessage(for: error))' not in loader and '\\(exception)' not in loader and '\\(manifest.identifier)' not in loader,
      'a reason of loadPlugin(at:) is put together by interpolation, outside the catalogs')

# A plugin made with a newer SDK: the sentence is the catalogs', given to the rule that knows
# what the loader of the system missed, which no longer writes English itself.
NEWER = ('The plugin was made with a newer plugin SDK than this application has. Update the application, '
         'or obtain a version of the plugin made for this one. (%@)')
check(loader.count(f'NSLocalizedString("{NEWER}", comment: ') == 1 and 'newerKitFormat: newerKit)' in loader,
      'the reason of a plugin made with a newer SDK is not asked from the catalogs')
failure = (ROOT / 'Modules/IsiXPluginLoading/Sources/LegacyPluginLoadFailure.swift').read_text(encoding='utf-8')
check('newer plugin SDK' not in failure and 'String(format: newerKitFormat, ' in failure,
      'IsiXPluginLoading still writes the reason of a plugin made with a newer SDK in English')

# A second copy of a plugin is no incompatible plugin: it has a state of its own, and the notice
# of the launch names it by where it is.
check(re.search(r'Outcome\(state: \.duplicate,\s*reason: String\(format: NSLocalizedString\("Another plugin with the identifier %@ is already loaded\.', loader) is not None,
      'a plugin left out for another with its identifier is not said to be a duplicate')
version1 = (ROOT / 'Horos/Sources/PluginManager+IsiXPlugins.swift').read_text(encoding='utf-8')
start = version1.index('        case .duplicate:')
duplicate = version1[start:version1.index('        case .failed:', start)]
check('state: NSLocalizedString("Duplicate plugin", comment: ' in duplicate and 'duplicate: true)' in duplicate
      and 'NSLocalizedString("Incompatible"' not in duplicate,
      'a duplicate is recorded as incompatible, or the notice is not told that it is one')
manager_source = (ROOT / 'Horos/Sources/PluginManager.swift').read_text(encoding='utf-8')
check('reason: reason, isDuplicate: duplicate))' in manager_source, 'the notice of the plugins not loaded is not told which are duplicates')
notice = (ROOT / 'Horos/Sources/PluginsNotLoadedNotice.swift').read_text(encoding='utf-8')
check('refusal.noticeName(noVersion: NSLocalizedString("no version", comment: ' in notice and '\\(refusal.name) (' not in notice,
      'the notice names every plugin by its file and a version in parentheses, a duplicate too')

# What the list says of a command that raised, and what a caller of a method of a plugin is
# answered when the plugin raised: sentences of the catalogs, with the plugin's text as an argument.
COMMAND = ("The command “%1$@” stopped with %2$@. The application caught it and the plugin stays loaded, "
           "but what the command left undone is lost. Report this to the plugin's author.")
start = host.index('    private static func exceptionMessage(')
message = host[start:host.index('\n    }\n', start)]
check(f'String(format: NSLocalizedString("{COMMAND}", comment: ' in message
      and 'command as NSString, exception.description as NSString)' in message and '\\(' not in message,
      'what the plugins list says of a command that raised is not a sentence of the catalogs')
adapter = (ROOT / 'Horos/Sources/IsiXNetworkAdapter.swift').read_text(encoding='utf-8')
check('String(format: NSLocalizedString("The plugin raised %@.", comment: ' in adapter and '"The plugin raised \\(' not in adapter,
      'what is answered for a method of a plugin that raised is not a sentence of the catalogs')

# The new sentences are in the twelve catalogs, each in its language.
import json  # noqa: E402
import subprocess  # noqa: E402
inspector = (ROOT / 'Modules/IsiXPluginLoading/Sources/PluginInspector.swift').read_text(encoding='utf-8')
architecture_reasons = re.findall(r'NSLocalizedString\("(The plugin is built for %@[^"]+)"', inspector)
check(len(architecture_reasons) == 3, 'missing Intel, translated Intel or translated universal plugin refusal')
for catalog in sorted((ROOT / 'Horos/Resources').glob('*.lproj/Localizable.strings')):
    strings = json.loads(subprocess.check_output(['plutil', '-convert', 'json', '-o', '-', str(catalog)]))
    for key in (NEWER, COMMAND, 'The plugin raised %@.', 'Duplicate plugin', *architecture_reasons):
        value = strings.get(key)
        check(bool(value) and (catalog.parent.name == 'en.lproj' or value != key),
              f'{catalog.parent.name} has no sentence of its own for "{key[:50]}"')
        check(not value or all(value.count(mark) == key.count(mark) for mark in ('%@', '%1$@', '%2$@')),
              f'{catalog.parent.name}: the arguments of "{key[:50]}" are not those of the sentence')

# The placeholders of the empty plugin menus open no page.
manager = (ROOT / 'Horos/Sources/PluginManager.swift').read_text(encoding='utf-8')
start = manager.index('    @objc(noPlugins:)\n')
placeholder = manager[start:manager.index('\n    }\n', start)]
check([line.strip() for line in placeholder.splitlines()] == ['@objc(noPlugins:)', 'class func noPlugins(_ sender: Any!) {'],
      '+noPlugins: does something: the placeholders of the empty plugin menus are text')
check('horos-content/plugins' not in manager and 'URL_HOROS_PLUGINS' not in manager and 'URL_HOROS_PROJECT' not in manager,
      'PluginManager.swift names the page of plugins of another project')
check(manager.count('item.action = NSSelectorFromString("noPlugins:")') == 6 and manager.count('NSLocalizedString("No plugins available for this menu", comment: "")') == 6,
      'the placeholders of the empty plugin menus are no longer six items that keep their action')
check('''    @MainActor @objc(validateMenuItem:)
    class func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action != NSSelectorFromString("noPlugins:")
    }
''' in version1, 'the placeholders of the empty plugin menus are not disabled in every channel')

if failures:
    sys.exit(1)
print('plugin load reasons passed: the reasons of the version 1 loader come from the catalogs, a duplicate is said to be one, '
      'and the placeholders open nothing')
