#!/usr/bin/env python3
"""An alert nobody answered does not keep the application alive at the quit.

AppKit waits for the reply to its question in a loop of its own. An alert that
comes up during the stops of quitting holds that loop with a modal one: once
the stops ended, its window was closed with the others and the reply was given,
but nothing read it. The process stayed in the Dock without any window.

The reply given to OrderlyQuit is taken from ApplicationLifecycle.swift and run
in an application of its own, asked to quit by the Quit command and by an Apple
event, with no alert, one, and two on top of each other. It must terminate once,
through -applicationWillTerminate:, without answering the alerts: what showed
one would act on the answer while the application ends. The plain reply is the
control, and must be still alive when its time is up.
"""
from pathlib import Path
import subprocess
import sys
import tempfile
import time

root = Path(__file__).resolve().parents[1]
source = (root / 'Horos/Sources/ApplicationLifecycle.swift').read_text(encoding='utf-8')


def closure(label):
    start = source.index(label)
    opening = source.index('{', start)
    depth, end = 1, opening + 1
    while depth:
        depth += {'{': 1, '}': -1}.get(source[end], 0)
        end += 1
    return source[opening:end]


program = r'''
import AppKit

let route = CommandLine.arguments[1], alerts = Int(CommandLine.arguments[2])!
func say(_ line: String) { print(line); fflush(stdout) }

@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    let reply: @MainActor (Bool) -> Void = REPLY
    var stopped = false

    func after(_ delay: TimeInterval, _ body: @escaping @MainActor () -> Void) {
        RunLoop.main.add(Timer(timeInterval: delay, repeats: false) { _ in MainActor.assumeIsolated(body) }, forMode: .common)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        after(0.1) {
            guard route == "event" else { return NSApp.terminate(nil) }
            let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEQuitApplication),
                                               targetDescriptor: NSAppleEventDescriptor(processIdentifier: getpid()),
                                               returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            _ = try? event.sendEvent(options: .noReply, timeout: 2)
        }
    }

    /// Alerts that come up one over the other while the stops are waited for.
    func ask(_ left: Int) {
        guard left > 0 else { return }
        after(0.1) {
            let alert = NSAlert()
            alert.messageText = "Quit test \(left)"
            self.ask(left - 1)
            say("answered \(alert.runModal().rawValue)")
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if stopped { return .terminateNow }
        ask(alerts)
        after(0.8) {
            say("on screen \(NSApp.modalWindow != nil)")
            for window in NSApp.windows {
                if window.windowController == nil, window.delegate == nil { window.isReleasedWhenClosed = false }
                window.close()
            }
            self.stopped = true
            self.reply(true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) { say("will terminate") }
}

let delegate = MainActor.assumeIsolated { Delegate() }
NSApplication.shared.delegate = delegate
NSApplication.shared.setActivationPolicy(.accessory)
NSApplication.shared.run()
'''

failures = []
with tempfile.TemporaryDirectory(prefix='isix-quit-alert-') as folder:
    folder = Path(folder)
    replies = {'app': closure('reply: { terminate in'),
               'control': '{ terminate in NSApp.reply(toApplicationShouldTerminate: terminate) }'}
    builds = []
    for name, reply in replies.items():
        file = folder / f'{name}.swift'
        file.write_text(program.replace('REPLY', reply), encoding='utf-8')
        builds.append(subprocess.Popen(['xcrun', 'swiftc', '-swift-version', '5', str(file), '-o', str(folder / name)]))
    if any(build.wait(timeout=180) for build in builds):
        sys.exit('FAIL: the reply of the quit does not compile on its own')

    cases = [('app', route, alerts) for route in ('command', 'event') for alerts in (0, 1, 2)]
    cases += [('control', 'command', 0), ('control', 'command', 1), ('control', 'event', 1)]
    running = [(case, subprocess.Popen([str(folder / case[0]), case[1], str(case[2])], stdout=subprocess.PIPE, text=True)) for case in cases]
    # They run at the same time, against one deadline.
    deadline = time.monotonic() + 8
    for (name, route, alerts), process in running:
        ended = True
        try:
            output, _ = process.communicate(timeout=max(0.1, deadline - time.monotonic()))
        except subprocess.TimeoutExpired:
            ended = False
            process.kill()
            output, _ = process.communicate()
        case = f'{name}, quit by {route}, {alerts} alert(s)'
        lines = output.split('\n')
        if f'on screen {"true" if alerts else "false"}' not in lines:
            failures.append(f'{case}: the alerts were not on screen as meant: {output!r}')
        elif name == 'control' and alerts:
            if ended:
                failures.append(f'{case}: the plain reply ended the application, so the test exercises nothing')
        elif not ended:
            failures.append(f'{case}: still alive after the reply: {output!r}')
        elif process.returncode or lines.count('will terminate') != 1 or 'answered' in output:
            failures.append(f'{case}: ended with {process.returncode}: {output!r}')

if failures:
    sys.exit('FAIL: ' + '\nFAIL: '.join(failures))
print('PASS: the quit ends with no alert, one or two on screen, by command and by Apple event, and answers none of them')
