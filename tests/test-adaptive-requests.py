#!/usr/bin/env python3
"""A node's automatic request limit follows its answers, within the operator's ceiling.

NodeRequestLimiter, compiled alone, on a clock the test moves:
- the window starts at the node's limit and never leaves 1...limit;
- a busy answer (429/503) or a transient failure halves it, at most once per
  cooldown, so a burst of busy answers counts once; neutral answers
  (authentication, certificate, cancellation) change nothing;
- the node then waits: a valid Retry-After in seconds or as an HTTP date, at
  most 60 s; without one, or with an invalid one, 1, 2, 4... s, at most 30 s;
  no request starts meanwhile, and a cancelled wait takes no slot;
- answered requests add one at a time, after as many answers as the window and
  a cooldown since the last decrease, back up to the limit;
- an answer is slow against the median of the last ones: a small object before
  the images, or one slow answer among others, leaves the window at the limit
  and does not stop its growth; a rise that lasts takes one off, and the
  window grows back once the times are what they were;
- five minutes without a request start over; a lower limit clamps the window;
- the fixed mode keeps the limit and ignores every answer; nodes are apart;
- a free slot goes to whoever has waited for it the longest, woken for it, and
  not to the one that gave it back and asks for another; one that leaves, or
  whose wait is cancelled, holds nobody behind it;
- HTTP statuses map to outcomes: 2xx answered, 429/503 busy, 408/425/5xx
  transient, the rest neutral.

And in the sources: WADO-RS acquires in the node's mode, reports each
request's outcome (an instance's latency only), asks a busy request that
brought nothing again at most three more times and lets anything else end the
retrieve; its status shows the window; WADO-URI acquires in the node's mode,
reports statuses, failures and answers, and allows more retry passes in the
automatic mode; the client carries a busy answer's Retry-After; both editors
offer the mode, localized in every catalog.
"""
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


driver = r'''
import Foundation
func check(_ ok: Bool, _ what: String) { if !ok { print("FAIL: " + what); exit(1) } }
var clock: TimeInterval = 1000
let limiter = NodeRequestLimiter()
limiter.now = { clock }
let node = "A"
func fill() -> Int { var n = 0; while limiter.tryAcquire(node: node, limit: 8, adaptive: true) { n += 1 }; for _ in 0..<n { limiter.release(node: node) }; return n }
check(fill() == 8 && limiter.window(node: node) == 8, "starts at the limit")
// A burst of busy answers counts once; the node then waits its Retry-After.
check(limiter.report(node: node, outcome: .throttled, latency: 0, retryAfter: "3") == 4, "halved")
check(limiter.report(node: node, outcome: .throttled, latency: 0, retryAfter: "3") == 4, "once per cooldown")
check(fill() == 0 && abs(limiter.pause(node: node) - 3) < 0.01, "no request during Retry-After")
let started = Date()
check(!limiter.acquire(node: node, limit: 8, adaptive: true, cancelled: { Date().timeIntervalSince(started) > 0.2 }), "a cancelled wait takes no slot")
clock += 3.01
check(fill() == 4, "after the wait, the window")
// Neutral answers change nothing.
for _ in 0..<5 { limiter.report(node: node, outcome: .neutral, latency: 0, retryAfter: nil) }
check(limiter.window(node: node) == 4 && limiter.pause(node: node) == 0, "neutral")
// Answers add one per window's worth, after the cooldown.
for _ in 0..<4 { limiter.report(node: node, outcome: .success, latency: 0.1, retryAfter: nil) }
check(limiter.window(node: node) == 4, "not within the cooldown")
clock += 5
for _ in 0..<4 { limiter.report(node: node, outcome: .success, latency: 0.1, retryAfter: nil) }
check(limiter.window(node: node) == 5, "one more")
for _ in 0..<5 { limiter.report(node: node, outcome: .success, latency: 0.1, retryAfter: nil) }
check(limiter.window(node: node) == 6, "gradually")
for _ in 0..<50 { limiter.report(node: node, outcome: .success, latency: 0.1, retryAfter: nil) }
check(limiter.window(node: node) == 8, "never above the limit")
// Slow: one by itself changes nothing, four in a row take one off.
func answer(_ limiter: NodeRequestLimiter, _ latency: TimeInterval, times: Int = 1) {
    for _ in 0..<times { limiter.report(node: node, outcome: .success, latency: latency, retryAfter: nil) }
}
answer(limiter, 0.5); answer(limiter, 0.1); answer(limiter, 0.5, times: 3)
check(limiter.window(node: node) == 8, "an answer far slower by itself changes nothing")
answer(limiter, 0.5)
check(limiter.window(node: node) == 7, "four in a row take one off")
// A small object, then images of the usual size, from a steady node.
func automatic() -> NodeRequestLimiter {
    let made = NodeRequestLimiter()
    made.now = { clock }
    check(made.tryAcquire(node: node, limit: 8, adaptive: true), "a slot"); made.release(node: node)
    return made
}
let mixed = automatic()
answer(mixed, 0.012)
for image in 1...2000 {
    answer(mixed, 0.06)
    clock += 0.06 / 8
    check(mixed.window(node: node) == 8, "a small object first: window \(mixed.window(node: node)) after \(image) images")
}
// Mixed times: one in five ten times longer.
for image in 1...500 { answer(mixed, image % 5 == 0 ? 0.6 : 0.06); clock += 0.05 }
check(mixed.window(node: node) == 8, "slow answers among others: \(mixed.window(node: node))")
// They do not start the count of the growth again either.
mixed.report(node: node, outcome: .throttled, latency: 0, retryAfter: "0")
check(mixed.window(node: node) == 4, "halved")
clock += 5.01
answer(mixed, 0.06, times: 3); answer(mixed, 0.6); answer(mixed, 0.06)
check(mixed.window(node: node) == 5, "a slow answer does not stop the growth")
// A rise that lasts, and its end.
let rising = automatic()
answer(rising, 0.06, times: 40)
var lowest = 8
for _ in 0..<8 { answer(rising, 0.6); clock += 0.1; lowest = min(lowest, rising.window(node: node)) }
check(lowest == 7 && rising.window(node: node) == 7, "a rise that lasts takes one off: \(lowest)")
clock += 5.01
for _ in 0..<8 { answer(rising, 0.6); clock += 0.05 }
check(rising.window(node: node) == 6, "and another while it goes on")
for _ in 0..<200 { answer(rising, 0.06); clock += 0.1 }
check(rising.window(node: node) == 8, "back to the limit once it is over: \(rising.window(node: node))")
// Backoff without or with an invalid Retry-After: 1, 2, 4 s; HTTP date; caps.
clock += 10
limiter.report(node: node, outcome: .transient, latency: 0, retryAfter: nil)
check(abs(limiter.pause(node: node) - 1) < 0.01, "first backoff 1 s")
limiter.report(node: node, outcome: .throttled, latency: 0, retryAfter: "soon")
check(abs(limiter.pause(node: node) - 2) < 0.01, "invalid Retry-After: backoff 2 s")
limiter.report(node: node, outcome: .throttled, latency: 0, retryAfter: "")
check(abs(limiter.pause(node: node) - 4) < 0.01, "then 4 s")
for _ in 0..<10 { limiter.report(node: node, outcome: .throttled, latency: 0, retryAfter: nil) }
check(limiter.pause(node: node) <= 30.01, "backoff at most 30 s")
check(AdaptiveWindow.retryAfter("3600", at: Date()) == 60, "Retry-After at most 60 s")
let format = DateFormatter(); format.locale = Locale(identifier: "en_US_POSIX"); format.timeZone = TimeZone(identifier: "GMT")
format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
let date = format.string(from: Date().addingTimeInterval(10))
check(abs((AdaptiveWindow.retryAfter(date, at: Date()) ?? 0) - 10) < 1.5, "HTTP date: \(date)")
check(AdaptiveWindow.retryAfter("-5", at: Date()) == nil && AdaptiveWindow.retryAfter("Tomorrow", at: Date()) == nil, "invalid values")
check(limiter.window(node: node) >= 1, "never below 1")
// Expiry, a lower limit, the fixed mode, nodes apart.
clock += 301
check(fill() == 8, "five minutes later it starts over")
check(limiter.tryAcquire(node: node, limit: 3, adaptive: true) && limiter.window(node: node) == 3, "a lower limit clamps")
limiter.release(node: node)
check(limiter.tryAcquire(node: "B", limit: 2, adaptive: false), "fixed mode")
check(limiter.report(node: "B", outcome: .throttled, latency: 0, retryAfter: "9") == 0 && limiter.pause(node: "B") == 0, "the fixed mode ignores answers")
limiter.release(node: "B")
check(limiter.window(node: node) == 3, "another node's answers do not move this one")
check(NodeRequestLimiter.outcome(forStatus: 200) == .success && NodeRequestLimiter.outcome(forStatus: 429) == .throttled &&
      NodeRequestLimiter.outcome(forStatus: 503) == .throttled && NodeRequestLimiter.outcome(forStatus: 502) == .transient &&
      NodeRequestLimiter.outcome(forStatus: 408) == .transient && NodeRequestLimiter.outcome(forStatus: 401) == .neutral &&
      NodeRequestLimiter.outcome(forStatus: 403) == .neutral && NodeRequestLimiter.outcome(forStatus: 404) == .neutral, "statuses")
check(NodeRequestLimiter.adaptive(forStoredValue: NSNumber(value: true)) && !NodeRequestLimiter.adaptive(forStoredValue: nil) &&
      NodeRequestLimiter.adaptive(forStoredValue: "YES"), "stored mode")
// The picture of a series left out waits as the retrieves of its node do.
let pictures = automatic()
check(pictures.report(node: node, outcome: .throttled, latency: 0, retryAfter: "30") == 4, "busy")
let since = Date()
check(!pictures.acquire(node: node, limit: 8, adaptive: true, cancelled: { Date().timeIntervalSince(since) > 0.2 }), "a picture waits for the Retry-After")
check(pictures.window(node: node) == 4 && abs(pictures.pause(node: node) - 30) < 0.01, "and changes neither the window nor the wait")
clock += 30.01
check(pictures.acquire(node: node, limit: 8, adaptive: true, cancelled: { false }) && pictures.window(node: node) == 4, "then it has its slot")
pictures.release(node: node)
// Turns: the slot given back goes to the one that has waited the longest.
final class Wakes: @unchecked Sendable { let lock = NSLock(); var count = 0; func add() { lock.withLock { count += 1 } } }
for adaptive in [false, true] {
    let turns = NodeRequestLimiter(), wakes = Wakes()
    let giver = NodeSlotWaiter(), early = NodeSlotWaiter { wakes.add() }, late = NodeSlotWaiter()
    func asks(_ waiter: NodeSlotWaiter?, limit: Int = 1) -> Bool { turns.tryAcquire(node: "T", limit: limit, adaptive: adaptive, waiter: waiter) }
    check(asks(giver) && !asks(early) && !asks(late) && !asks(early), "the slot is taken, two wait")
    check(wakes.count == 0, "nobody is woken for nothing")
    turns.release(node: "T")
    check(wakes.count == 1, "the first in line is woken")
    check(!asks(giver) && !asks(late) && !asks(nil), "not to the one that gave it back, nor out of turn")
    check(asks(early), "to the one that has waited the longest")
    turns.release(node: "T")
    check(!asks(giver) && asks(late), "then to the next")
    turns.release(node: "T")
    check(asks(giver), "and back to the one that gave the first")
    check(!asks(early) && !asks(late), "both wait again")
    turns.leave(node: "T", waiter: early)
    turns.release(node: "T")
    check(asks(late), "one that left holds nobody")
    // A wait that holds its thread takes its turn too, and leaves when cancelled.
    check(!asks(early), "early waits again")
    let begun = Date()
    check(!turns.acquire(node: "T", limit: 1, adaptive: adaptive, cancelled: { Date().timeIntervalSince(begun) > 0.15 }), "cancelled")
    let ended = DispatchSemaphore(value: 0)
    Thread.detachNewThread { if turns.acquire(node: "T", limit: 1, adaptive: adaptive, cancelled: { false }) { ended.signal() } }
    Thread.sleep(forTimeInterval: 0.15)
    turns.release(node: "T")
    check(ended.wait(timeout: .now() + 0.2) == .timedOut, "the thread waits behind the one before it")
    check(asks(early), "early first")
    turns.release(node: "T")
    check(ended.wait(timeout: .now() + 5) == .success, "then the thread")
    turns.release(node: "T")
    check(turns.active(node: "T") == 0 && asks(nil), "every slot given back, nobody left in line")
}
print("PASS: turns; start, halving with hysteresis, Retry-After and backoff, gradual increase, slow, neutral, expiry, clamp, fixed, nodes apart")
'''

with tempfile.TemporaryDirectory(prefix='horos-adaptive-') as tmp:
    p = Path(tmp)
    (p / 'main.swift').write_text(driver)
    subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', str(root / 'Horos/Sources/NodeRequestLimiter.swift'),
                    str(p / 'main.swift'), '-o', str(p / 'test')], check=True, timeout=300)
    run = subprocess.run([str(p / 'test')], capture_output=True, text=True, timeout=60)
    print(run.stdout.strip())
    check(run.returncode == 0, 'the automatic limit check failed: ' + run.stdout[-300:])

# The query node is Swift: its DICOMweb retrieve and the session that runs its
# requests are in DCMTKQueryNode+DICOMweb, its WADO-URI retrieves in +WADO.
retrieve = (root / 'Horos/Sources/DCMTKQueryNode+DICOMweb.swift').read_text()
check('let adaptive = node?.adaptiveRequests ?? false' in retrieve
      and 'NodeRequestLimiter.shared.acquire(node: limiterNode, limit: limit, adaptive: adaptive' in retrieve,
      'WADO-RS acquires in the node mode')
check('NodeRequestLimiter.shared.report(node: limiterNode, outcome: outcome' in retrieve and
      'latency: request.uid != nil ? DICOMwebClient.timeToFirstByteOfLastRetrieve : 0' in retrieve,
      'WADO-RS reports, with an instance latency only')
# The decisions are the module's: the queue of the retrieve's requests.
queue = (root / 'Modules/IsiXDICOMNetwork/Sources/DICOMwebRetrieveQueue.swift').read_text()
check('busyOrTransient && request.attempts < adaptiveRepeats && (failure?.objectsHandedOver ?? 0) == 0' in queue
      and 'public static let adaptiveRepeats = 3' in queue
      and 'if adaptive && DICOMwebRetrieveQueue.repeatsAdaptively(request, failure: failure,' in retrieve,
      'a busy request that brought nothing is asked again, a bounded number of times')
check('} else if let failure {\n                        recover(request, failure: failure)' in retrieve
      and 'var action = DICOMwebRecovery.action(for: failure, attempts: request.attempts + 1)' in queue,
      'anything else recovers as DICOMwebRecovery says')
check('requests at once (automatic)' in retrieve, 'the status shows the window')
# The pictures of the series left out, asked beside the retrieves of the node.
placeholders = retrieve[retrieve.index('func recordPlaceholdersOfExcludedSeries('):]
check('let adaptive = node?.adaptiveRequests ?? false' in placeholders and
      'acquire(node: limiterNode, limit: limit, adaptive: adaptive, cancelled:' in placeholders and
      retrieve.count('NodeRequestLimiter.shared.acquire(') == retrieve.count('adaptive: adaptive,') - 1 == 2 and
      'client?.repeatsBusyRequests = !adaptive' in placeholders,
      'the placeholder pictures are asked in the node mode')
check('if adaptive, error.kind == .http, NodeRequestLimiter.outcome(forStatus: error.code) == .throttled {' in placeholders and
      placeholders.count('.report(node: limiterNode') == 1, 'a picture reports a busy node, and nothing else')
client = (root / 'Horos/Sources/DICOMwebClient.swift').read_text()
check('firstByte.withLock { $0 = metrics.timeToFirstByte }' in client and
      'Thread.current.threadDictionary[Self.firstByteKey] = transport.timeToFirstByte' in client,
      'the client measures the time to the first byte, for the thread that asked')
wado = (root / 'Horos/Sources/DCMTKQueryNode+WADO.swift').read_text()
check('downloader.adaptiveRequests = NodeRequestLimiter.adaptive(forStoredValue:' in wado
      and wado.count('wadoDownloader(authorization: authorization)') == 3 and wado.count('WADODownload()') == 1,
      'WADO-URI uses the node mode')
download = (root / 'Horos/Sources/WADODownload.swift').read_text()
check('tryAcquire(node: node!, limit: Int(WADOMaximumConcurrentDownloads), adaptive: self.adaptiveRequests, waiter: self.slotWaiter)' in download and
      'report(NodeRequestLimiter.outcome(forStatus: statusCode), task: task, retryAfter:' in download and
      'WADORetrieveSettings.retryAttempts(preferences: processGraph.preferences, adaptive: adaptiveRequests)' in download
      and 'let latency = outcome == .success ? WADODownloadDictionary?[task]?.timeToFirstByte ?? 0 : 0' in download
      and 'if adaptive { attempts = max(attempts, adaptiveRetryAttempts) }' in
      (root / 'Modules/IsiXDICOMNetwork/Sources/WADORetrieveRules.swift').read_text(),
      'WADO-URI acquires, reports and retries in the automatic mode')
client = (root / 'Horos/Sources/DICOMwebClient.swift').read_text()
check('info[Self.retryAfterKey] = wait' in client and 'RequestOutcome' not in client, 'the client carries Retry-After and stays apart')
editor = (root / 'Horos/Sources/DICOMwebNodeEditor.swift').read_text()
check('node.adaptiveRequests = (object as? NSNumber)?.boolValue ?? false' in editor, 'the DICOMweb table edits the mode')
pane = (root / 'Preference Panes/OSILocationsPreferencePane/OSILocationsPreferencePanePref.swift').read_text()
check('automatic.bind(.value, to: self, withKeyPath: "WADOAdaptiveRequests"' in pane and
      'forKey: NodeRequestLimiter.wadoAdaptiveKey as NSString' in pane, 'the WADO sheet edits and saves the mode')
for catalog in sorted((root / 'Horos/Resources').glob('*.lproj/Localizable.strings')):
    data = catalog.read_bytes()
    text = data.decode('utf-16') if data[:2] in (b'\xff\xfe', b'\xfe\xff') else data.decode('utf-8')
    check('"Automatic Limit" =' in text and 'requests at once (automatic)" =' in text and
          'Automatic: fewer requests at once' in text, f'{catalog.parent.name}: strings missing')

for failure in failures:
    print('FAIL:', failure)
sys.exit(1 if failures else 0)
