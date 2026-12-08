#!/usr/bin/env python3
"""No way out of the process destroys the DICOM library under an import.

exit() runs the static destructors of the DICOM library, its data dictionary
and its loggers, on the calling thread. An import still reading files on its
own threads then reads freed memory: accepting the move to the Applications
folder while files were being imported crashed so, the offer having called
exit() itself once the copy was installed.

What must stay true:

- the offer to move is not made while an import is inside the gate of the
  imports, and the application gives the offer that answer;
- a move that was accepted waits for an import that began while the offer was
  on screen, with a notice of the wait, and closes the gate of the imports at
  the moment it is empty: no import is cut short by this exit, and none begins
  behind it;
- it then ends the process through the orderly quit, which stops the
  listeners as the Quit command does; without the application the offer ends
  the process without running static destructors;
- every quit after which the application opens again at once (the move, a
  restart for a setting, an update) leaves what waits in the incoming folder
  to the copy that opens, on the same database, as soon as this one has ended;
- a launch abandoned once the database is open, when an import may be running
  behind the alert that says why, ends the process without running static
  destructors;
- an administrator of the Web Portal who asks the application to quit gets
  the orderly quit, from the main run loop;
- the only exit() left in the application's Swift sources are those of a
  launch refused before the database is opened, when nothing reads a file,
  and those of the entry point.

The gate's answer is compiled and run, and a control shows what the two ways
out do to a static object another thread reads.
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
from sources import source_text  # noqa: E402
failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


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


def code(text):
    """The text without its line comments."""
    return '\n'.join(line for line in text.splitlines() if not line.lstrip().startswith('//'))


PLAIN_EXIT = re.compile(r'(?<![\w.])exit\(')

installer = source_text('HorosApplicationInstaller')
move = body(installer, '@objc static func moveToApplicationsFolderIfNecessary()')
check(move, 'the offer to move to Applications not found')
check(not PLAIN_EXIT.search(code(installer)), 'the offer to move to Applications calls exit() itself')
check(re.search(r'case \.activatedExisting, \.installed:\s*(//[^\n]*\s*)*leave\(\)', move),
      'a move that was accepted does not end the process through what the application gave')
check('importing: importsUnderWay()' in move, 'the offer does not ask whether files are being imported')
check(re.search(r'static var leave: @MainActor \(\) -> Void = \{ _exit\(0\) \}', installer),
      'without the application, the offer no longer ends the process without static destructors')

lifecycle = source_text('ApplicationLifecycle')
launched = body(lifecycle, 'func didFinishLaunching()')
gives = launched.find('HorosApplicationInstaller.leave = {')
asks = launched.find('HorosApplicationInstaller.importsUnderWay = { IncomingImportGate.shared.isImporting }')
offer = launched.find('HorosApplicationInstaller.moveToApplicationsFolderIfNecessary()')
check(-1 < asks < offer, 'the application does not tell the offer whether an import is inside the gate, before the offer')
check(-1 < gives < offer, 'the application does not give the offer its way out, before the offer')
check('self.leaveForTheCopyInApplications()' in body(launched[gives:], 'HorosApplicationInstaller.leave ='),
      'the application no longer gives the offer its way out')
# The wait for the imports comes once the move is accepted and before the
# move touches the copy that runs: its notice is a nib of that copy, which the
# move puts in the Trash.
run = body(installer, 'static func run(_ context: HorosInstallContext')
consent = run.find('case .install: break')
awaits = run.find('awaitImports()')
check(-1 < consent < awaits, 'a move that was accepted does not wait for the imports under way')
for step in ('operations.isRunning(', 'operations.stage(', 'operations.commit(', 'operations.relaunch(', 'operations.trash('):
    check(awaits < run.find(step), f'the move reaches {step} before the wait for the imports, whose notice needs the copy in place')
check(re.search(r'static var awaitImports: @MainActor \(\) -> Void = \{\}', installer)
      and re.search(r'static var resumeImports: @MainActor \(\) -> Void = \{\}', installer),
      'without the application, the offer no longer goes on without a wait')
check(re.search(r'case \.failed\(let reason\):\s*resumeImports\(\)', move)
      and re.search(r'case \.authorizationCancelled:\s*resumeImports\(\)', move),
      'a move that was accepted and did not end this copy leaves the gate of the imports closed')
waits_gives = launched.find('HorosApplicationInstaller.awaitImports = { [unowned self] in self.waitForImportsBeforeTheMove() }')
resumes = launched.find('HorosApplicationInstaller.resumeImports = {')
check(-1 < waits_gives < offer and -1 < resumes < offer,
      'the application does not give the offer its wait for the imports, before the offer')
check('if self.quit.phase == .idle { IncomingImportGate.shared.reopen() }' in body(launched[resumes:], 'HorosApplicationInstaller.resumeImports ='),
      'a move that failed does not reopen the gate of the imports, or reopens it under a quit')
wait = body(lifecycle, 'private func waitForImportsBeforeTheMove()')
waits = wait.find('while !gate.stopWhenIdle()')
check(-1 < wait.find('if gate.stopWhenIdle() { return }') < waits,
      'the wait before the move does not close the gate of the imports at the moment it is empty')
check(-1 < wait.find('Waiting for the import to finish before reopening from Applications...') < waits,
      'the wait for the imports shows no notice')
waiting = body(wait[waits:], 'while !gate.stopWhenIdle()')
check('NSApp.runModalSession(session)' in waiting and 'RunLoop.current.run(' in waiting and 'waitUntilIdle' not in wait,
      'the wait for the imports does not serve the main run loop, which they need to go on')
check('gate.stop()' not in wait and '.cancel()' not in wait and 'reopen()' not in wait,
      'the wait before the move cancels the imports or lets new ones in')
way_out = body(lifecycle, 'private func leaveForTheCopyInApplications()')
leaves = way_out.find('finishTerminationToReopen(nil)')
check(-1 < way_out.find('if !gate.stopWhenIdle()') < leaves,
      'the way out no longer checks that no import is inside before the orderly quit')
check('WaitRendering(' not in way_out and 'Nib' not in way_out and 'NSImage(named' not in way_out,
      'the way out builds something from the bundle of this copy, which the move put in the Trash')
check('gate.stop()' not in way_out and '.cancel()' not in way_out, 'the move cancels the imports it should wait for')
check(way_out.find('reopen()') > leaves,
      'the gate of the imports is reopened between the move and the quit')
check(-1 < leaves < way_out.find('if quit.phase == .idle { gate.reopen() }'),
      'a move that could not quit leaves the gate of the imports closed')
reopening = body(lifecycle, 'func finishTerminationToReopen(_ sender: Any?)')
check(-1 < reopening.find('reopensAtOnce = true') < reopening.find('finishTermination(sender)') < reopening.find('reopensAtOnce = false'),
      'a quit that reopens at once does not leave the incoming folder to the copy that opens')
check('preferences[DatabasePreferences.keepsIncomingFolderFiles] || reopensAtOnce' in body(lifecycle, 'func willTerminate()'),
      'what waits in the incoming folder goes to the Trash when the application is about to open again on it')
check('quit: { self.finishTerminationToReopen(sender) }' in body(lifecycle, 'private func restart(_ sender: Any?, agree:'),
      'a restart for a setting puts what waits in the incoming folder in the Trash')
update = source_text('UpdateCheckScheduler')
check('quit: { graph.appController?.lifecycle.finishTerminationToReopen(graph.appController) })' in update,
      'the quit of an update puts what waits in the incoming folder in the Trash')
check('hasMacOSXElCapitan' not in lifecycle and '10.11' not in lifecycle,
      'the launch still checks for a system older than the application can run on')
check(not PLAIN_EXIT.search(code(launched)), 'the end of the launch calls exit() with the listener and the imports running')
finish = body(lifecycle, 'func finishTermination(_ sender: Any?)')
check(-1 < finish.find('quit.agree()') < finish.find('NSApp.terminate(sender)'),
      'the orderly quit no longer goes through AppKit, which asks for the stops')
abandon = body(lifecycle, 'static func abandonLaunch() -> Never')
check('_exit(0)' in abandon and not PLAIN_EXIT.search(code(abandon)),
      'a launch abandoned with the database open runs static destructors')

window = source_text('BrowserController+Window')
check(not PLAIN_EXIT.search(code(window)) and 'ApplicationLifecycle.abandonLaunch()' in window,
      'the database window that could not be made ends the process with exit()')

portal = source_text('WebPortalConnection')
asked = portal[portal.find('equals("/quitOsiriX")'):]
asked = asked[:asked.find('} else if')]
check('onMainRunLoop { PreferencesSource.process.processGraph.appController?.lifecycle.finishTermination(nil) }' in asked,
      'the Web Portal does not quit through the orderly quit, from the main run loop')

# Every exit() left, by the function it is in: a launch refused before the
# database is opened, and the entry point, whose first is the keychain helper
# and whose second is where AppKit's own exit never returns to.
allowed = {
    'main.swift': [('', 2)],
    'ApplicationLifecycle.swift': [
        ('func run()', 1),                       # the wait for the database's volume: Quit
        ('func willFinishLaunching()', 1),       # the first database's location refused
    ],
}
for path in sorted((root / 'Horos/Sources').glob('*.swift')):
    text = code(path.read_text(encoding='utf-8', errors='replace'))
    found = len(PLAIN_EXIT.findall(text))
    expected = 0
    for signature, count in allowed.get(path.name, []):
        whole = path.read_text(encoding='utf-8')
        inside = len(PLAIN_EXIT.findall(code(body(whole, signature) if signature else whole)))
        check(inside == count, f'{path.name}: {signature} has {inside} exit(), {count} known')
        expected += count
    check(found == expected,
          f'{path.name}: {found} exit() where {expected} are known to run before the database is opened; '
          'one that can run later goes through the orderly quit or ApplicationLifecycle.abandonLaunch()')
will = body(lifecycle, 'func willFinishLaunching()')
refusal = PLAIN_EXIT.search(will)
check(refusal and refusal.start() < will.find('DatabaseFirstUse.databaseDidOpen()'),
      'the launch refuses the first database after it is open')

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc, clang++)', file=sys.stderr)
    sys.exit(2)

driver = r'''
import Foundation

func expect(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: " + message) }
}

let gate = IncomingImportGate()
expect(!gate.isImporting, "an empty gate says an import is inside")
guard let whole = gate.admit(cancelling: .current) else {
    print("FAIL: the gate refused the import")
    exit(0)
}
expect(gate.isImporting, "an import inside is not told")
let part = gate.admitPart(cancelling: .current)
gate.leave(whole)
expect(gate.isImporting, "a part still indexing what was copied is not told")
gate.leave(part)
expect(!gate.isImporting, "the gate says an import is inside after it left")
gate.stop()
expect(!gate.isImporting, "a stopped, empty gate says an import is inside")

// The exit that cuts no import short: refused while one is inside, and no
// import begins once it was given.
let waited = IncomingImportGate()
guard let running = waited.admit(cancelling: .current) else {
    print("FAIL: the gate refused the import")
    exit(0)
}
expect(!waited.stopWhenIdle(), "the gate closed over an import")
expect(!waited.isStopped && !Thread.current.isCancelled, "asking whether the gate is empty stopped or cancelled the import inside")
let batch = waited.admitPart(cancelling: .current)
waited.leave(running)
expect(!waited.stopWhenIdle(), "the gate closed over a part still indexing")
waited.leave(batch)
expect(waited.stopWhenIdle(), "an empty gate did not close")
expect(waited.isStopped && waited.admit(cancelling: .current) == nil, "an import began behind the exit")
expect(waited.stopWhenIdle(), "a gate already closed and empty says it is not")
expect(waited.waitUntilIdle(before: Date()), "a gate closed empty is not idle")
waited.reopen()
expect(!waited.isStopped, "the gate did not reopen")
if let again = waited.admit(cancelling: .current) { waited.leave(again) } else { print("FAIL: a reopened gate refuses imports") }
print("done")
'''

# What the two ways out do to a static object a thread reads, as an import
# reads the library's dictionary: exit() destroys it under the reader, which
# says so with status 3; _exit() destroys nothing and the status is the one given.
control = r'''
#include <atomic>
#include <cstdlib>
#include <thread>
#include <unistd.h>

struct Dictionary {
    std::atomic<bool> alive{true};
    ~Dictionary() { alive = false; usleep(500000); }
};
static Dictionary dictionary;

int main(int argc, char **argv) {
    std::thread([] {
        for (;;) {
            if (!dictionary.alive) _exit(3);
            usleep(1000);
        }
    }).detach();
    usleep(50000);
    if (argc > 1) _exit(0);
    exit(0);
}
'''

with tempfile.TemporaryDirectory() as folder:
    folder = Path(folder)
    (folder / 'main.swift').write_text(driver)
    build = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', str(root / 'Horos/Sources/IncomingImportGate.swift'),
                            str(folder / 'main.swift'), '-o', str(folder / 'check')], capture_output=True, text=True, timeout=300)
    check(build.returncode == 0, 'IncomingImportGate.swift and its driver compile\n' + build.stderr[-3000:])
    if build.returncode == 0:
        run = subprocess.run([str(folder / 'check')], capture_output=True, text=True, timeout=60)
        check(run.returncode == 0 and run.stdout.strip().endswith('done'), 'the driver runs\n' + run.stdout + run.stderr[-2000:])
        failures.extend(line[len('FAIL: '):] for line in run.stdout.splitlines() if line.startswith('FAIL: '))

    (folder / 'control.cpp').write_text(control)
    build = subprocess.run(['xcrun', 'clang++', '-std=c++17', str(folder / 'control.cpp'), '-o', str(folder / 'control')],
                           capture_output=True, text=True, timeout=300)
    check(build.returncode == 0, 'the control compiles\n' + build.stderr[-3000:])
    if build.returncode == 0:
        plain = subprocess.run([str(folder / 'control')], timeout=30).returncode
        check(plain == 3, f'control: exit() no longer destroys a static object under a thread that reads it (status {plain})')
        at_once = subprocess.run([str(folder / 'control'), 'at-once'], timeout=30).returncode
        check(at_once == 0, f'_exit() destroyed a static object under a thread that reads it (status {at_once})')

if failures:
    for failure in failures:
        print('FAIL: ' + failure)
    sys.exit(1)
print('PASS: the offer to move is not made over an import, a move accepted waits for those that began since and leaves '
      'through the orderly quit; quits that reopen at once keep the incoming folder; a launch abandoned with the '
      'database open runs no static destructor; every exit() left runs before the database is opened')
