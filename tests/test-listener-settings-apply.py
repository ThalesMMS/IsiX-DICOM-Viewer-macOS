#!/usr/bin/env python3
"""The DICOM listener takes its settings while the application runs.

Ticking or unticking the listener in Settings stored the value and showed, once
per session, "Restart IsiX DICOM Viewer to apply these changes": the listener
went on, or stayed off, until the next launch.

The preferences check now compares the listener's own settings with those the
running listeners were started with, and stops and starts them when they
differ. What it must keep true:

- the listener's keys no longer ask for a restart of the application;
- the stop is awaited on a thread of its own, on the locks the listener threads
  hold while they run, and only then are the listeners started again (quitting
  awaits the same stop, with a deadline);
- a stop asked for while a listener is still setting up its network is kept;
- another certificate for the TLS listener, which is in the Keychain and not among
  the settings, restarts them too, once its sheet closes, if that listener is on
  (tests/test-listener-tls-sheet-cancel.py runs the sheet);
- with "Same as Listener" on, the TLS listener's stored title follows AETITLE,
  typed or taken from the host's name, cut to 16 characters, and the listeners
  restart once for both; with the box off it stays. The controller's own code
  runs here for this, with stand-ins for the listeners.

The life cycle is DICOMListenerController's, the settings are IsiXDICOMNetwork's
ListenerSettings and the preferences check is AppController's; all are read in
the Swift spelling, with DCMTKQueryRetrieveSCP.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
from sources import source_text  # noqa: E402
import harness_defaults  # noqa: E402  the harness's preferences stay in its own process
failures = []
controller = source_text('DICOMListenerController')
settings = source_text('ListenerSettings')
scp = (root / 'Horos/Sources/DCMTKQueryRetrieveSCP.swift').read_text()


def body(source, signature):
    at = source.find(signature)
    if at < 0:
        return ''
    opening = source.index('{', at)
    depth = 0
    for index in range(opening, len(source)):
        if source[index] == '{':
            depth += 1
        elif source[index] == '}':
            depth -= 1
            if depth == 0:
                return source[opening:index + 1]
    return ''


def check(condition, message):
    if not condition:
        failures.append(message)


# The settings the listeners are restarted for: each key ListenerSettings reads,
# through the catalog of IsiXPreferences or its own ListenerPreferences.
catalog = source_text('NetworkPreferences') + settings
read = body(settings, 'public init(preferences: any PreferenceStore)')
names = {}
for constant, name in re.findall(r'static let (\w+) = PreferenceKey<[^>]+>\("([^"]+)"', catalog):
    names.setdefault(constant, name)
listed = {names[constant] for constant in re.findall(r'(?:NetworkPreferences|ListenerPreferences)\.(\w+)\]', read)
          if constant in names}
for key in ('STORESCP', 'STORESCPTLS', 'AETITLE', 'AEPORT', 'TLSStoreSCPAEPORT', 'DICOMTimeout',
            'preferredSyntaxForIncoming'):
    check(key in listed, f'{key} is not among the settings the listeners are restarted for')

update = body(source_text('PreferenceChangeResponder'), 'private func respond(to change: PreferenceChange')
check(update, 'the answer to a change of the preferences is not found')
check('listener.applySettingsIfChanged()' in update,
      'the preferences check does not apply changed listener settings')
changed = body(controller, 'func applySettingsIfChanged()')
check('ListenerSettings(preferences: preferences) != appliedSettings' in changed and 'applySettings()' in changed,
      'changed listener settings are not compared with those the listeners run with')
# What still marks listenerRestart asks the user to restart the application.
restart = body(source_text('PreferenceChange'), 'static var listenerKeys: [PreferenceKey<Int>]')
check(restart, 'the keys that ask for a restart are not found')
for constant in re.findall(r'NetworkPreferences\.(\w+)', restart):
    check(names.get(constant) not in listed, f'{names.get(constant)} still asks for a restart of the application')

apply = body(controller, 'private func applySettings()')
check(apply, 'applySettings not found')
check('Self.startThread(named:' in apply, 'the listeners are not stopped on a thread of their own')
stop = apply[:apply.find('onMainRunLoop')] if 'onMainRunLoop' in apply else ''
check('stopListeners(before: .distantFuture)' in stop,
      'the listeners are not stopped, and awaited without a deadline, before they start again')
stopping = body(controller, 'func stopListeners(before deadline: Date)')
check(stopping, 'stopListeners(before:) not found')
check('(STORESCP, {' in stopping and '(STORESCPTLS, {' in stopping and 'lock?.lock(before:' in stopping
      and 'lock?.unlock()' in stopping,
      'the stop is not awaited on the locks the listener threads hold')
check('pendingStarts' in stopping, 'a listener thread not yet holding its lock is not waited for')
check('.abort()' in stopping, 'the running listeners are not asked to stop')
check('restart()' in apply[len(stop):], 'the listeners are not started again once stopped')
check('applyingSettings' in apply and 'settingsChangedMeanwhile' in apply,
      'a change made while the listeners stop is not applied afterwards')
check('let thread = Thread(block: body)' in body(controller, 'private nonisolated static func startThread('),
      'a listener does not run on a thread of its own')

# The certificate is loaded when the listener starts, from the Keychain.
identity = body(controller, 'func applyTLSIdentity()')
check(re.search(r'if ListenerSettings\(preferences: preferences\)\.tlsListener \{ applySettings\(\) \}', identity),
      'another certificate does not restart the listeners, or does with the TLS listener off')
ended = apply[len(stop):]
check(0 <= ended.find('applyingSettings = false') < ended.find('restart()'),
      'a certificate chosen while the listeners stop may come after the start that has to load it')
pane = (root / 'Preference Panes/OSIListenerPreferencePane/OSIListenerPreferencePanePref.swift').read_text()
chosen = body(pane, 'public func chooseTLSCertificate(')
check(re.search(r'if KeychainIdentities\.setPreferredIdentity\([^\n]*\) == errSecSuccess \{\s*choseTLSIdentity = true\s*\}', chosen),
      'the choice of a certificate that the Keychain took is not noted')
check('defer { if choseTLSIdentity { PreferencesSource.process.processGraph.dicomListener.applyTLSIdentity() } }'
      in body(pane, 'public func editTLS('), 'the listeners are not asked to present the certificate chosen')

start = body(controller, 'private func start(tls: Bool, settings: ListenerSettings)')
check(start.count('pendingStarts += 1') == 1 and start.find('pendingStarts += 1') < start.find('Self.startThread('),
      'each listener thread is not counted as starting before it is started')
check(body(controller, 'func restart()').count('start(tls:') == 2, 'restart does not start both listeners')
check('pendingStarts -= 1' in body(controller, 'private nonisolated func serve(tls: Bool, settings: ListenerSettings)'),
      'a listener thread does not end its start')

run = body(scp, '@objc func run()')
check(run, '-[DCMTKQueryRetrieveSCP run] not found')
check(not re.search(r'aborted\s*=\s*false', run),
      '-run clears a stop asked for while it was setting up the network')

TITLES_STAND_INS = r'''
import Foundation

struct PreferenceKey<Value> { let name: String; init(_ name: String) { self.name = name } }
extension UserDefaults {
    subscript(key: PreferenceKey<Bool>) -> Bool { bool(forKey: key.name) }
    subscript(key: PreferenceKey<String?>) -> String? { string(forKey: key.name) }
    func set<Value>(_ value: Any, for key: PreferenceKey<Value>) { set(value, forKey: key.name) }
}
enum NetworkPreferences {
    static let aeTitle = PreferenceKey<String?>("AETITLE"), usesStoreSCP = PreferenceKey<Bool>("USESTORESCP")
}
enum ListenerPreferences {
    static let tlsAETitle = PreferenceKey<String?>("TLSStoreSCPAETITLE"), tlsUsesSameAETitle = PreferenceKey<Bool>("TLSUseSameAETITLE")
    static let usesHostNameForAETitle = PreferenceKey<Bool>("UseHostNameForAETitle")
}
/// The titles, compared as the application's settings compare them.
struct ListenerSettings: Equatable {
    let aeTitle, tlsAETitle: String?, usesHostName: Bool, publishesBonjour = false, port = 0
    init(preferences: UserDefaults) {
        usesHostName = preferences[ListenerPreferences.usesHostNameForAETitle]
        aeTitle = usesHostName ? nil : preferences[NetworkPreferences.aeTitle].map { String($0.prefix(16)) }
        tlsAETitle = preferences[ListenerPreferences.tlsAETitle]
    }
}
enum ProtectedMode { static let isActive = false; static func skip(_ what: String) {} }
enum ListenerStatus { static let protectedModeReason = "" }

@MainActor final class Controller {
    let preferences = UserDefaults.standard
    var appliedSettings: ListenerSettings?
    var pendingBonjour: Timer?
    var answersOnAdvertisedPort: Bool { false }
    var started: [String?] = []
    func markListenersNotStarted(_ reason: String) {}
    func withdrawBonjour() {}
    func publishBonjour() {}
    func start(tls: Bool, settings: ListenerSettings) { if tls { started.append(settings.tlsAETitle) } }
    /// The listeners stop, then start as they do in the application.
    func applySettings() {
        appliedSettings = ListenerSettings(preferences: preferences)
        restart()
    }
'''

TITLES_MAIN = r'''
}

@MainActor func scenario() -> Int32 {
    let defaults = UserDefaults.standard, controller = Controller()
    var problems = 0
    func check(_ condition: Bool, _ what: String) { if !condition { problems += 1; print(what) } }
    var tls: String? { defaults.string(forKey: "TLSStoreSCPAETITLE") }
    /// What the check of the preferences does after a change, and after the changes it makes itself.
    func change(_ values: [String: Any]) -> [String?] {
        for (key, value) in values { defaults.set(value, forKey: key) }
        controller.started = []
        for _ in 0..<3 { controller.applySettingsIfChanged() }
        return controller.started
    }
    defaults.set(true, forKey: "USESTORESCP")
    defaults.set(false, forKey: "UseHostNameForAETitle")
    defaults.set("PACS1", forKey: "AETITLE")
    defaults.set("PACSTLS", forKey: "TLSStoreSCPAETITLE")
    defaults.set(false, forKey: "TLSUseSameAETITLE")
    controller.restart()
    check(change(["AETITLE": "PACS2"]) == ["PACSTLS"] && tls == "PACSTLS", "with the box off, another AETITLE leaves the TLS title \(tls ?? "none")")
    check(change(["TLSUseSameAETITLE": true, "TLSStoreSCPAETITLE": "PACS2"]) == ["PACS2"], "the title of the sheet is not taken")
    let typed = change(["AETITLE": "PACS3"])
    check(typed == ["PACS3"] && tls == "PACS3", "with the box on, a typed AETITLE starts the TLS listener with \(typed), and stores \(tls ?? "none")")
    let long = change(["AETITLE": "ABCDEFGHIJKLMNOPQRST"])
    check(long == ["ABCDEFGHIJKLMNOP"] && tls == "ABCDEFGHIJKLMNOP", "a long AETITLE starts the TLS listener with \(long)")
    var name = [CChar](repeating: 0, count: 256)
    gethostname(&name, 255)
    let host = ListenerAETitle.fromHostName(String(cString: name))
    let hosted = change(["UseHostNameForAETitle": true])
    check(hosted == [host] && tls == host && defaults.string(forKey: "AETITLE") == host,
          "with the box on, the host's name \(host) starts the TLS listener with \(hosted), and stores \(tls ?? "none")")
    // A copy an earlier version left behind, at launch.
    defaults.set("OLD", forKey: "TLSStoreSCPAETITLE")
    controller.restart()
    check(tls == host, "a launch keeps the former title \(tls ?? "none")")
    defaults.set(false, forKey: "TLSUseSameAETITLE")
    defaults.set("PACSTLS", forKey: "TLSStoreSCPAETITLE")
    controller.restart()
    check(tls == "PACSTLS", "with the box off, a launch stores the TLS title \(tls ?? "none")")
    return problems == 0 ? 0 : 1
}
exit(MainActor.assumeIsolated { scenario() })
'''

titles = controller[controller.index('    /// The host\'s name as AETITLE'):controller.index('    // MARK: - Starting and stopping')]
program = harness_defaults.SWIFT + TITLES_STAND_INS + titles + '    func restart() ' + body(controller, 'func restart()') + (
    '\n    func applySettingsIfChanged() ') + changed + TITLES_MAIN
with tempfile.TemporaryDirectory(prefix='isix-listener-titles-') as temporary:
    main, executable = Path(temporary) / 'main.swift', Path(temporary) / 'titles'
    main.write_text(program, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(main),
                            str(root / 'Horos/Sources/ListenerAETitle.swift'), '-o', str(executable)], capture_output=True, text=True)
    check(built.returncode == 0, 'the titles of the controller and their stand-ins do not compile:\n' + built.stderr[-3000:])
    if built.returncode == 0:
        ran = subprocess.run([str(executable)], capture_output=True, text=True, timeout=60)
        check(ran.returncode == 0, 'the AE titles: ' + ran.stdout + ran.stderr[-2000:])

if failures:
    for failure in failures:
        print(f'FAIL: {failure}')
    sys.exit(1)
print('ok: listener settings are applied while the application runs')
