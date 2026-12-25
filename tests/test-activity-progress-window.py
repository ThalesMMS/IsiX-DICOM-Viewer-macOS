#!/usr/bin/env python3
"""The activity list keeps a thread started off the main thread, the progress window follows its status and localizes its buttons, and the transfer log saves its last line.

ThreadsManager.swift, ThreadModalForWindowController.swift and LogManager.swift
are compiled as they are, each with HorosObjCException and doubles for what
they call in the rest of the app, and driven as the app drives them:
- threads: -addThreadAndStart: called off the main thread starts the thread
  there and asks the main thread to add it. Until the new thread enters its
  main it is neither executing nor finished, and -subAddThread: started it
  again: -start raised, and the @catch took the thread out of the list. A
  thread whose isExecuting stays NO until the main thread has added it must
  be started once and stay listed until it exits, then leave the list.
- main: the same thread added from the main thread is started there, once,
  and listed until it exits.
- cancel: the rebuild sheet cancels the operations and waits for them on the
  main thread, 10 seconds at the most. A thread that ended leaves the list from
  the main thread, which that wait held, so it always took the 10 seconds. The
  wait must end as soon as a thread that heeds the cancel has ended, and at its
  limit with one that does not.
- status: the progress window kept NSTextView's live backing string as the
  status it had last sized the box for, so every later status compared equal
  and the box kept the height of the first one. Five lines of status must
  make the box taller than one line, and one line again shorter.
- bar: a progress told less than 0.1 s after the last one drawn was dropped,
  the change to an unknown progress too, so the bar stood still through the
  last phase of a database upgrade or rebuild. 0.99 followed at once by -1 must
  leave the bar animated, a value after -1 the bar at that value, and a fast
  run of values the last of them, drawn about ten times a second.
- titles: the initializer set the Cancel and Background titles before the
  nib loaded, on nil outlets, so the English titles of the xib stayed. Run in
  Spanish, with the app's es catalog, the buttons must carry the catalog's
  titles. The window is the en ThreadModalForWindow.xib, compiled with
  ibtool, attached as a sheet to a window off screen.
- busy: the window of work that holds the main thread, such as the upgrade of a
  database at launch, answered that it was visible and was never on the screen:
  AppKit waited for the run loop to order it in. The window server must have it on
  the screen while the thread is busy, taller once the status is there, and not
  have it any more once it closes, all before the run loop turns. The bar in its
  picture must be filled to the progress: one that was animated went on so, and
  one with a value stood at the start, as its animations never ended.
- served, served-sheet: long work of code that has the main thread, such as the
  upgrade of a database, goes to a thread of its own while the main thread serves
  the window. As the application launches, inside the loading of a nib and before
  the application runs, and with the sheet a caller opened on its window, which
  stayed without its text and its bar at the start: the window server must have the
  window all the time the work lasts, taller once the status is there, with the text
  drawn and the bar filled to the progress. The main queue is served, a quit is
  refused, with the sheet by AppKit itself, and the call returns when the work has ended,
  also when a timer, a message or an event served meanwhile raises: a modal session
  lets an exception through, and the caller would go on with the work half done.
- threads: while the list has a transfer the Mac is kept from sleeping for
  inactivity (IsiXInstallation's IdleSleepHold), until some seconds after the
  last one, ended or cancelled; a wait between two tries is listed and does not.
- log: a transfer that passes a new dictionary for each line. On Complete,
  -addLogLine: saved the dictionary of the line before, still In Progress,
  and the entry stayed so. The entry must say Complete with the final count
  and an end time. The same mutable dictionary filled line after line, as
  the app's own callers do, must give the same entry.

`<git revision>` as an optional argument reads the four sources from that
revision, the negative control.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
import former_sdk_objects
import isix_modules
import objc_exception_guards
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

SKIPPED = 2
root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def source(path):
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}']).decode()
    return (root / path).read_text()


def present(path):
    """Whether the revision (or the working tree) has `path`."""
    try:
        source(path)
        return True
    except (OSError, subprocess.CalledProcessError):
        return False


if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc, clang, ibtool)', file=sys.stderr)
    sys.exit(SKIPPED)

EXCEPTION_HEADER = '#import <AppKit/AppKit.h>\n#import <CoreData/CoreData.h>\n#import "HorosObjCException.h"\n'

# --- threads -----------------------------------------------------------------

THREADS_DRIVER = r'''
import AppKit

/// A thread that answers isExecuting NO until the harness lets its main go
/// on: the moment between -start and the new thread's main, held open.
final class LateThread: Thread {
    private let lock = NSLock()
    private var _running = false
    private var _starts = 0
    let proceed = DispatchSemaphore(value: 0)
    let finish = DispatchSemaphore(value: 0)

    var running: Bool { lock.lock(); defer { lock.unlock() }; return _running }
    var starts: Int { lock.lock(); defer { lock.unlock() }; return _starts }

    override var isExecuting: Bool { running && super.isExecuting }

    override func start() {
        lock.lock(); _starts += 1; lock.unlock()
        super.start()
    }

    override func main() {
        proceed.wait()
        lock.lock(); _running = true; lock.unlock()
        finish.wait()
    }
}

func spin(_ seconds: TimeInterval, until done: () -> Bool = { false }) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if done() { return true }
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    return done()
}

@main struct Harness {
    static func main() {
        let manager = ThreadsManager.default()!
        if CommandLine.arguments[1] == "awake" { awake(manager) }
        if CommandLine.arguments[1] == "cancel" { cancelled(manager) }
        let thread = LateThread()
        let listed = { manager.threads().contains(thread) }

        if CommandLine.arguments[1] == "threads" {
            let caller = Thread { manager.addThreadAndStart(thread) }
            caller.start()
            _ = spin(5) { thread.starts >= 1 }
            _ = spin(0.5)   // the main thread's -subAddThread: runs here
        } else {
            manager.addThreadAndStart(thread)
        }
        let listedBefore = listed()
        thread.proceed.signal()
        _ = spin(5) { thread.running }
        let listedRunning = listed()
        thread.finish.signal()
        let removed = spin(5) { !listed() && thread.isFinished }

        let ok = thread.starts == 1 && listedBefore && listedRunning && removed
        print("\(ok ? "ok" : "wrong") starts=\(thread.starts) listed before running=\(listedBefore) while running=\(listedRunning) removed after exit=\(removed)")
        exit(ok ? 0 : 1)
    }
}
'''

AWAKE_DRIVER = r'''
import AppKit
import IsiXInstallation

/// The Mac is kept awake while the list has a transfer, however it ends,
/// and not by a wait between two tries.
func awake(_ manager: ThreadsManager) -> Never {
    var wrong: [String] = []
    func check(_ held: Bool, _ what: String, within seconds: TimeInterval = 1) {
        if !spin(seconds, until: { IdleSleepHold.process.isHeld == held }) { wrong.append(what) }
    }
    let settled = IdleSleepHold.settleSeconds + 5
    _ = spin(0.5)
    check(false, "held with nothing listed")
    ActivityThread.startListed(name: "wait", keepsAwake: false) { while !Thread.current.isCancelled { usleep(1000) } }
    _ = spin(0.5)
    if manager.threads().count != 1 { wrong.append("the wait is not listed") }
    check(false, "held by a wait")
    let ends = [DispatchSemaphore(value: 0), DispatchSemaphore(value: 0)]
    for end in ends { ActivityThread.startListed(name: "transfer") { end.wait() } }
    check(true, "not held by two transfers")
    ends[0].signal()
    _ = spin(settled) { false }
    check(true, "let go with a transfer running")
    ends[1].signal()
    check(false, "still held after the last transfer", within: settled)
    ActivityThread.startListed(name: "cancelled") { while !Thread.current.isCancelled { usleep(1000) } }
    check(true, "not held by a third transfer")
    for case let thread as Thread in manager.threads() { thread.cancel() }
    check(false, "still held after a cancelled transfer", within: settled)
    print(wrong.isEmpty ? "ok" : "wrong: " + wrong.joined(separator: ", "))
    exit(wrong.isEmpty ? 0 : 1)
}
'''

CANCEL_DRIVER = r'''
import AppKit

func seconds(_ body: () -> Void) -> TimeInterval {
    let start = Date()
    body()
    return Date().timeIntervalSince(start)
}

/// The wait of the rebuild sheet, on the main thread and without its run loop.
func cancelled(_ manager: ThreadsManager) -> Never {
    manager.addThreadAndStart(Thread { while !Thread.current.isCancelled { usleep(1000) } })
    let heeded = manager.threads().count
    let quick = seconds { manager.cancelThreads(waitingAtMost: 10) }
    let left = manager.threads().count

    // Under way before the cancel: a thread cancelled before its main never enters it.
    let begun = DispatchSemaphore(value: 0), end = DispatchSemaphore(value: 0)
    let deaf = Thread { begun.signal(); end.wait() }
    manager.addThreadAndStart(deaf)
    begun.wait()
    let limited = seconds { manager.cancelThreads(waitingAtMost: 1) }
    let ok = heeded == 1 && quick < 1 && left == 0 && limited >= 1 && limited < 2 && deaf.isCancelled && manager.threads().count == 1
    end.signal()
    print("\(ok ? "ok" : "wrong") a thread that heeds the cancel \(quick) s, \(left) left; one that does not, with a limit of 1 s, \(limited) s")
    exit(ok ? 0 : 1)
}
'''

# A revision whose wait, in the rebuild sheet, never sees a thread end.
UNSEEN_DRIVER = '''
import Foundation
func cancelled(_ manager: ThreadsManager) -> Never { print("wrong: the wait of the rebuild sheet does not take the ended threads out of the list"); exit(1) }
'''

# A revision whose list does not keep the Mac awake.
ASLEEP_DRIVER = '''
import Foundation
func awake(_ manager: ThreadsManager) -> Never { print("wrong: the list does not keep the Mac awake"); exit(1) }
'''

# --- progress window ---------------------------------------------------------

PROGRESS_DOUBLES = r'''
import AppKit

// NSThread+N2+CAPI.m and ThreadModalForWindowController+CAPI.m.
public let NSThreadNameKey = "name"
public let NSThreadIsCancelledKey = "isCancelled"
public let NSThreadSupportsCancelKey = "supportsCancel"
public let NSThreadSupportsBackgroundingKey = "supportsBackgrounding"
public let NSThreadStatusKey = "status"
public let NSThreadProgressKey = "progress"
public let NSThreadProgressDetailsKey = "progressDetails"
public let NSThreadModalForWindowControllerKey = "ThreadModalForWindowController"

@objc(N2Debug) public final class N2Debug: NSObject {
    @objc public class func isActive() -> Bool { false }
}

// NSThread (N2): the values in the thread dictionary, notified by KVO.
public extension Thread {
    @objc dynamic var status: String? {
        get { threadDictionary["status"] as? String }
        set { threadDictionary["status"] = newValue }
    }
    @objc dynamic var progressDetails: String? {
        get { threadDictionary["progressDetails"] as? String }
        set { threadDictionary["progressDetails"] = newValue }
    }
    @objc dynamic var progress: CGFloat {
        get { threadDictionary["progress"] as? CGFloat ?? -1 }
        set { threadDictionary["progress"] = newValue }
    }
    @objc var subthreadsAwareProgress: CGFloat { progress }
    @objc dynamic var supportsCancel: Bool {
        get { threadDictionary["supportsCancel"] as? Bool ?? false }
        set { threadDictionary["supportsCancel"] = newValue }
    }
    @objc dynamic var supportsBackgrounding: Bool {
        get { threadDictionary["supportsBackgrounding"] as? Bool ?? false }
        set { threadDictionary["supportsBackgrounding"] = newValue }
    }
    @objc(setIsCancelled:) func setIsCancelled(_ cancelled: Bool) { if cancelled { cancel() } }
}

// NSTextView (N2): one 16-point line per line of text.
public extension NSTextView {
    @objc(optimalSizeForWidth:)
    func optimalSize(forWidth width: CGFloat) -> NSSize {
        NSSize(width: width, height: CGFloat(string.components(separatedBy: "\n").count) * 16)
    }
}
'''

PROGRESS_DRIVER = r'''
import AppKit

/// The height on the screen, as the window server has it, of the one window of
/// this process that is there; 0 with none.
func heightOnScreen() -> Double {
    let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
    let mine = windows.first { ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == getpid() }
    return (mine?[kCGWindowBounds as String] as? [String: Double])?["Height"] ?? 0
}

/// How much of `bar`, from its left end, is filled in the picture the window
/// server has of its window, against the empty right end; nil without a picture.
/// The function is of every macOS, though later SDKs no longer declare it.
@MainActor func filled(_ bar: NSProgressIndicator) -> Double? {
    typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    guard let window = bar.window, let symbol = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage"),
          let image = unsafeBitCast(symbol, to: Capture.self)(.null, 8, UInt32(window.windowNumber), 1)?.takeRetainedValue() else { return nil }
    let picture = NSBitmapImageRep(cgImage: image), frame = bar.convert(bar.bounds, to: nil)
    let scale = Double(picture.pixelsHigh) / window.frame.height, row = Int((window.frame.height - frame.midY) * scale)
    let brightness = (0...50).map { step -> Double in
        let x = frame.minX + 4 + (frame.width - 8) * Double(step) / 50
        return Double(picture.colorAt(x: Int(x * scale), y: row)?.usingColorSpace(.genericGray)?.whiteComponent ?? 0)
    }
    return Double(brightness.prefix { abs($0 - brightness[50]) > 0.1 }.count) / 51
}

/// Whether anything is drawn in `view`, in the picture the window server has.
@MainActor func drawn(_ view: NSView) -> Bool {
    typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    guard let window = view.window, let symbol = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage"),
          let image = unsafeBitCast(symbol, to: Capture.self)(.null, 8, UInt32(window.windowNumber), 1)?.takeRetainedValue() else { return false }
    let picture = NSBitmapImageRep(cgImage: image), frame = view.convert(view.bounds, to: nil)
    let scale = Double(picture.pixelsHigh) / window.frame.height
    var levels: [Double] = []
    for x in stride(from: frame.minX + 2, to: frame.minX + 120, by: 1) {
        for y in stride(from: frame.minY + 1, to: frame.maxY - 1, by: 1) {
            levels.append(Double(picture.colorAt(x: Int(x * scale), y: Int((window.frame.height - y) * scale))?.usingColorSpace(.genericGray)?.whiteComponent ?? 0))
        }
    }
    return (levels.max() ?? 0) - (levels.min() ?? 0) > 0.3
}

/// The height the window server has for the window `number` on the screen; 0 without it.
func heightOnScreen(of number: Int) -> Double {
    let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
    let window = windows.first { ($0[kCGWindowNumber as String] as? NSNumber)?.intValue == number }
    return (window?[kCGWindowBounds as String] as? [String: Double])?["Height"] ?? 0
}

/// Refuses the quit, as the application does while the index is copied. AppKit asks
/// before the application has finished launching, and not later in a modal session.
final class QuitAsked: NSObject, NSApplicationDelegate {
    var times = 0
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        times += 1
        return .terminateCancel
    }
}

/// What a plugin has in the main run loop, and raises.
final class Raising: NSObject {
    @MainActor static var times = 0
    @MainActor @objc func raise(_ sender: Any?) {
        Raising.times += 1
        NSException(name: .genericException, reason: "raised while the window is served", userInfo: nil).raise()
    }
}

/// Work of code on the main thread, done on another while the window is served.
/// `parent` is the window the sheet of a caller is on.
@MainActor func served(parent: NSWindow?) -> Never {
    let quit = QuitAsked()
    NSApp.delegate = quit
    let thread = Thread.current
    thread.name = "Upgrading"
    let controller = ThreadModalForWindowController(thread: Thread.main, window: parent)
    let number = controller.window!.windowNumber
    var heights: [Double] = [], bars: [String] = [], follows = true, text = false, offMain = false, ended = false, missing = 0
    let raising = Raising()
    RunLoop.main.add(Timer(timeInterval: 0.2, target: raising, selector: #selector(Raising.raise(_:)), userInfo: nil, repeats: false), forMode: .common)
    raising.performSelector(onMainThread: #selector(Raising.raise(_:)), with: nil, waitUntilDone: false)
    let monitor = NSEvent.addLocalMonitorForEvents(matching: .applicationDefined) { event in
        if event.data1 == 77 { MainActor.assumeIsolated { raising.raise(nil) } }
        return event
    }
    NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 77, data2: 0)!, atStart: false)
    controller.serve {
        offMain = !Thread.isMainThread
        usleep(700_000)   // a sheet comes down
        heights.append(heightOnScreen(of: number))
        thread.status = "Upgrading 3 studies...\nof the index"
        for part in [0.0, 0.5] {
            for step in 1...14 {
                thread.progress = CGFloat(part + Double(step) / 56)
                usleep(40_000)
                if heightOnScreen(of: number) == 0 { missing += 1 }
            }
            usleep(700_000)   // the bar goes to its value
            DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    let bar = controller.progressIndicator!, value = Double(thread.progress)
                    guard let shown = filled(bar) else { print("skipped: no picture of the window"); exit(2) }
                    follows = follows && !bar.isIndeterminate && abs(shown - value) < 0.08
                    bars.append(String(format: "%.2f at %.2f", shown, value))
                    text = drawn(controller.statusFieldScroll)
                    NSApp.terminate(nil)
                }
            }
        }
        heights.append(heightOnScreen(of: number))
        ended = true
    }
    let returned = ended
    if let monitor { NSEvent.removeMonitor(monitor) }
    controller.invalidate()
    controller.window?.orderOut(nil)
    RunLoop.main.run(until: Date().addingTimeInterval(1))
    let closed = heightOnScreen(of: number)
    let ok = offMain && returned && heights.count == 2 && heights[0] > 0 && heights[1] > heights[0] && missing == 0 && follows && text && Raising.times == 3 && (parent == nil || quit.times == 0) && closed == 0
    print("\(ok ? "ok" : "wrong") off the main thread \(offMain), returned at the end \(returned), height on the screen \(heights), missing \(missing) times, closed \(closed); text \(text); bar filled \(bars.joined(separator: ", ")); quit asked \(quit.times) times; raised \(Raising.times) times")
    exit(ok ? 0 : 1)
}

/// The object of the main nib whose initializer has the long work.
@objc(LaunchProbe) final class LaunchProbe: NSObject {
    override init() {
        super.init()
        MainActor.assumeIsolated { served(parent: nil) }
    }
}

/// Work on the main thread that lets no run loop turn until it ends. The window
/// server is given a moment to take each change in.
@MainActor func busy() -> Never {
    func work(_ thread: Thread) {
        for step in 1...30 {
            thread.progress = CGFloat(step) / 30
            usleep(10_000)
        }
    }
    let thread = Thread.current
    thread.name = "Upgrading"
    let controller = ThreadModalForWindowController(thread: Thread.main, window: nil)
    work(thread)
    let opened = heightOnScreen()
    thread.status = "Upgrading 3 studies..."
    work(thread)
    let withStatus = heightOnScreen()
    // Long enough with nothing known for the bar to be animated, then known.
    thread.progress = -1
    usleep(400_000)
    var bars: [String] = [], follows = true
    for part in [0.0, 0.5] {
        for step in 1...14 {
            thread.progress = CGFloat(part + Double(step) / 56)
            usleep(40_000)
        }
        let bar = controller.progressIndicator!
        guard let drawn = filled(bar) else { print("skipped: no picture of the window"); exit(2) }
        follows = follows && !bar.isIndeterminate && bar.doubleValue > part + 0.1 && abs(drawn - bar.doubleValue) < 0.08
        bars.append(String(format: "%.2f at %.2f", drawn, bar.doubleValue))
    }
    controller.invalidate()
    controller.window?.orderOut(nil)
    CATransaction.flush()
    usleep(300_000)
    let closed = heightOnScreen()
    let ok = opened > 0 && withStatus > opened && follows && closed == 0
    print("\(ok ? "ok" : "wrong") height on the screen: opened \(opened), with a status \(withStatus), closed \(closed); bar filled \(bars.joined(separator: ", "))")
    exit(ok ? 0 : 1)
}

@main struct Harness {
    static func main() {
        _ = NSApplication.shared
        if ["busy", "served", "served-sheet"].contains(CommandLine.arguments[1]) {
            guard !NSScreen.screens.isEmpty else {
                print("skipped: no screen")
                exit(2)
            }
            // Never in front of what the person is using.
            NSApp.setActivationPolicy(.prohibited)
            if CommandLine.arguments[1] == "served" {
                Bundle.main.loadNibNamed("Launch", owner: NSApp, topLevelObjects: nil)
                print("the nib made no object")
                exit(1)
            }
            NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: nil) { _ in
                MainActor.assumeIsolated {
                    if CommandLine.arguments[1] == "busy" { busy() }
                    let parent = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
                    parent.orderFrontRegardless()
                    served(parent: parent)
                }
            }
            NSApp.run()
        }
        let document = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 480, height: 320),
                                styleMask: [.titled], backing: .buffered, defer: true)
        let thread = Thread { }
        thread.name = "Harness"
        thread.supportsCancel = true
        thread.supportsBackgrounding = true
        let controller = ThreadModalForWindowController(thread: thread, window: document)

        if CommandLine.arguments[1] == "titles" {
            let cancel = NSLocalizedString("Cancel", comment: ""), background = NSLocalizedString("Background", comment: "")
            guard cancel != "Cancel", background != "Background" else {
                print("skipped: the es catalog is not in use (\(cancel), \(background))")
                exit(2)
            }
            let got = (controller.cancelButton?.title ?? "nil", controller.backgroundButton?.title ?? "nil")
            let ok = got.0 == cancel && got.1 == background
            print("\(ok ? "ok" : "wrong") buttons \(got.0) / \(got.1), catalog \(cancel) / \(background)")
            exit(ok ? 0 : 1)
        }

        if CommandLine.arguments[1] == "bar" {
            func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
            let bar = controller.progressIndicator!
            func shown() -> String { bar.isIndeterminate ? "animated" : "\(bar.doubleValue)" }
            spin(0.15)
            thread.progress = 0.5
            thread.progress = 0.99
            thread.progress = -1
            spin(0.2)
            let ending = shown()
            spin(0.15)
            thread.progress = -1
            thread.progress = 0.25
            spin(0.2)
            let known = shown()
            var draws = 0
            let drawn = bar.observe(\.doubleValue) { _, _ in draws += 1 }
            let start = Date()
            for step in 1...100 {
                thread.progress = CGFloat(step) / 128
                spin(0.002)
            }
            spin(0.2)
            let last = shown(), most = Int(Date().timeIntervalSince(start) / 0.1) + 2
            drawn.invalidate()
            let ok = ending == "animated" && known == "0.25" && last == "0.78125" && draws >= 2 && draws <= most
            print("\(ok ? "ok" : "wrong") bar: \(ending) after 0.99 and -1, \(known) after -1 and 0.25, \(last) after 100 fast steps, drawn \(draws) times of \(most) at the most")
            exit(ok ? 0 : 1)
        }

        func height() -> CGFloat { controller.statusFieldScroll.frame.size.height }
        thread.status = "Sending 1 of 4"
        let one = height()
        thread.status = "Sending 2 of 4\nPatient\nStudy\nSeries\nImage"
        let five = height()
        thread.status = "Sending 3 of 4"
        let oneAgain = height()
        let ok = five > one && oneAgain < five && oneAgain == one
        print("\(ok ? "ok" : "wrong") status box height: one line \(one), five lines \(five), one line again \(oneAgain)")
        exit(ok ? 0 : 1)
    }
}
'''

# The main nib of an application, as far as one object goes.
LAUNCH_XIB = '''<?xml version="1.0" encoding="UTF-8"?>
<document type="com.apple.InterfaceBuilder3.Cocoa.XIB" version="3.0" toolsVersion="14460.31" targetRuntime="MacOSX.Cocoa" propertyAccessControl="none">
    <dependencies><plugIn identifier="com.apple.InterfaceBuilder.CocoaPlugin" version="14460.31"/></dependencies>
    <objects>
        <customObject id="-2" userLabel="File's Owner" customClass="NSApplication"/>
        <customObject id="-1" userLabel="First Responder" customClass="FirstResponder"/>
        <customObject id="-3" userLabel="Application" customClass="NSObject"/>
        <customObject id="10" userLabel="Launch Probe" customClass="LaunchProbe"/>
    </objects>
</document>
'''

# --- log ---------------------------------------------------------------------

LOG_HEADER = EXCEPTION_HEADER + r'''
extern void _N2LogExceptionImpl(NSException *e, BOOL logStack, const char *pf);
// Nitrogen's; here the block runs where it is called, on the one test context.
extern void N2ManagedObjectContextPerformAndWait(NSManagedObjectContext *context, void (NS_NOESCAPE ^block)(void));

@interface DicomDatabase : NSObject
@property (readonly) NSManagedObjectContext *managedObjectContext;
- (BOOL)isLocal;
- (NSManagedObjectContext *)independentContext;
- (id)privateQueueIndependentDatabase;
- (NSArray *)objectsForEntity:(NSEntityDescription *)entity predicate:(NSPredicate *)predicate;
- (NSEntityDescription *)logEntryEntity;
- (id)objectWithID:(id)objectID;  // N2ManagedDatabase.h
@end

@interface BrowserController : NSObject
+ (BrowserController *)currentBrowser;
@property (retain) DicomDatabase *database;
- (BOOL)isNetworkLogsActive;
@end
'''

LOG_DOUBLES = r'''
#import "harness.h"

void _N2LogExceptionImpl(NSException *e, BOOL logStack, const char *pf) { fprintf(stderr, "exception in %s: %s\n", pf, e.reason.UTF8String); }
void N2ManagedObjectContextPerformAndWait(NSManagedObjectContext *context, void (NS_NOESCAPE ^block)(void)) { block(); }

static NSAttributeDescription *attribute(NSString *name, NSAttributeType type) {
    NSAttributeDescription *a = [NSAttributeDescription new];
    a.name = name; a.attributeType = type; a.optional = YES;
    return a;
}

@implementation DicomDatabase {
    NSManagedObjectContext *_context;
    NSEntityDescription *_logEntry;
}
- (instancetype)init {
    self = [super init];
    _logEntry = [NSEntityDescription new];
    _logEntry.name = @"LogEntry";
    NSMutableArray *attributes = [NSMutableArray array];
    for (NSString *name in @[@"message", @"type", @"originName", @"destinationName", @"patientName", @"studyName"])
        [attributes addObject:attribute(name, NSStringAttributeType)];
    for (NSString *name in @[@"numberImages", @"numberSent", @"numberError"])
        [attributes addObject:attribute(name, NSInteger32AttributeType)];
    for (NSString *name in @[@"startTime", @"endTime"])
        [attributes addObject:attribute(name, NSDateAttributeType)];
    _logEntry.properties = attributes;
    NSManagedObjectModel *model = [NSManagedObjectModel new];
    model.entities = @[_logEntry];
    NSPersistentStoreCoordinator *coordinator = [[NSPersistentStoreCoordinator alloc] initWithManagedObjectModel:model];
    [coordinator addPersistentStoreWithType:NSInMemoryStoreType configuration:nil URL:nil options:nil error:NULL];
    _context = [[NSManagedObjectContext alloc] initWithConcurrencyType:NSMainQueueConcurrencyType];
    _context.persistentStoreCoordinator = coordinator;
    return self;
}
- (NSManagedObjectContext *)managedObjectContext { return _context; }
- (BOOL)isLocal { return YES; }
- (NSManagedObjectContext *)independentContext { return _context; }
- (id)privateQueueIndependentDatabase { return self; }
- (NSEntityDescription *)logEntryEntity { return _logEntry; }
- (NSArray *)objectsForEntity:(NSEntityDescription *)entity predicate:(NSPredicate *)predicate {
    NSFetchRequest *request = [NSFetchRequest fetchRequestWithEntityName:entity.name];
    request.predicate = predicate;
    return [_context executeFetchRequest:request error:NULL];
}
- (id)objectWithID:(id)objectID { return [_context objectWithID:objectID]; }
@end

@implementation BrowserController
+ (BrowserController *)currentBrowser {
    static BrowserController *browser;
    if (!browser) { browser = [BrowserController new]; browser.database = [DicomDatabase new]; }
    return browser;
}
- (BOOL)isNetworkLogsActive { return YES; }
@end
'''

# The process graph LogManager reads the browser's switch and database through,
# from any thread, as the application's graph answers them from the browser.
LOG_GRAPH = r'''
import Foundation

final class ProcessGraph: @unchecked Sendable {
    static let process = ProcessGraph()
    var networkLogsActive: Bool { BrowserController.currentBrowser()?.isNetworkLogsActive() ?? false }
    var browserDatabase: DicomDatabase? { BrowserController.currentBrowser()?.database }
}
'''

LOG_DRIVER = r'''
import Foundation

@main struct Harness {
    static func main() {
        let manager = LogManager.currentLogManager() as! LogManager
        let database = BrowserController.currentBrowser()!.database!
        let start = Date()
        let common: [String: Any] = ["logType": "Receive", "logStartTime": start, "logCallingAET": "SCU",
                                     "logCalledAET": "HOROS", "logPatientName": "Harness^Patient",
                                     "logStudyDescription": "Study", "logNumberTotal": 3, "logNumberError": 0]

        let uid: String
        if CommandLine.arguments[1] == "new-dictionaries" {
            uid = "transfer-new-dictionaries"
            for (received, message) in [(1, "In Progress"), (2, "In Progress"), (3, "Complete")] {
                var line = common
                line["logUID"] = uid; line["logMessage"] = message; line["logNumberReceived"] = received
                manager.addLogLine(line as NSDictionary)
            }
        } else {
            uid = "transfer-same-dictionary"
            let line = NSMutableDictionary(dictionary: common)
            line["logUID"] = uid
            for (received, message) in [(1, "In Progress"), (2, "In Progress"), (3, "Complete")] {
                line["logMessage"] = message; line["logNumberReceived"] = received
                manager.addLogLine(line)
            }
        }

        let entries = database.objects(forEntity: database.logEntryEntity(), predicate: NSPredicate(value: true)) as? [NSManagedObject] ?? []
        let entry = entries.first
        let message = entry?.value(forKey: "message") as? String ?? "nil"
        let sent = (entry?.value(forKey: "numberSent") as? NSNumber)?.intValue ?? -1
        let ended = entry?.value(forKey: "endTime") != nil
        let ok = entries.count == 1 && message == "Complete" && sent == 3 && ended
        print("\(ok ? "ok" : "wrong") \(entries.count) entry, message \(message), numberSent \(sent), endTime \(ended ? "set" : "missing")")
        exit(ok ? 0 : 1)
    }
}
'''

CASES = [
    ('threads', 'threads', 'a thread added off the main thread is started once and stays listed until it exits'),
    ('threads', 'main', 'a thread added on the main thread is started once and listed until it exits'),
    ('threads', 'awake', 'the Mac is kept awake while a transfer is listed, until the last one ends or is cancelled, and not by a wait'),
    ('threads', 'cancel', 'the wait for the cancelled operations ends with them, and at its limit when one goes on'),
    ('progress', 'status', 'the status box grows with a longer status and shrinks back'),
    ('progress', 'bar', 'the bar is animated as soon as the progress is not known, and ends a fast run at its last value'),
    ('progress', 'titles', 'the Cancel and Background buttons carry the localized titles'),
    ('progress', 'busy', 'the window of work that holds the main thread is on the screen while the work runs, with its bar filled to the progress, and gone when it closes'),
    ('progress', 'served', 'long work at the launch goes on another thread, with its window on the screen, its text and its bar drawn, while the main nib loads'),
    ('progress', 'served-sheet', 'the same with the sheet a caller opened on its window'),
    ('log', 'new-dictionaries', 'a transfer logged with a new dictionary per line ends Complete'),
    ('log', 'same-dictionary', 'a transfer logged with one mutable dictionary ends Complete'),
]


def run(command, **kwargs):
    return subprocess.run(command, check=True, capture_output=True, **kwargs)


failures = []
skipped = []
with tempfile.TemporaryDirectory(prefix='horos-activity-progress-') as tmp:
    tmp = Path(tmp)
    exception_o = tmp / 'exception.o'
    for name in ('HorosObjCException.h', 'HorosObjCException.m'):
        shutil.copy(root / 'Horos/Sources' / name, tmp / name)
    (tmp / 'harness.h').write_text(EXCEPTION_HEADER)
    (tmp / 'log.h').write_text(LOG_HEADER)
    # The progress window's KVO context token, where the revision has it.
    token = []
    if revision is None or subprocess.run(['git', '-C', str(root), 'cat-file', '-e',
                                           f'{revision}:Horos/Sources/IdentityToken.swift']).returncode == 0:
        token = [('IdentityToken.swift', source('Horos/Sources/IdentityToken.swift'))]
    # The main-actor callbacks the window uses, where the revision has them.
    if revision is None or subprocess.run(['git', '-C', str(root), 'cat-file', '-e',
                                           f'{revision}:Horos/Sources/MainActorCallbacks.swift']).returncode == 0:
        token.append(('MainActorCallbacks.swift', source('Horos/Sources/MainActorCallbacks.swift')))
    # Current sources make the real operation-thread class a dependency of the
    # manager and panel. Historical controls without that dependency keep their doubles.
    thread_implementation = source('Horos/Sources/ThreadsManager.swift')
    panel_implementation = source('Horos/Sources/ThreadModalForWindowController.swift')
    real_threads = 'N2BlockThread' in thread_implementation or 'N2BlockThread' in panel_implementation
    thread_companions = []
    progress_doubles = PROGRESS_DOUBLES
    thread_objects = []
    include_dirs = [str(root / 'Nitrogen/Sources'), str(root / 'Horos/Sources')]
    if real_threads:
        thread_companions.append(('NSThread+N2.swift', source('Nitrogen/Sources/NSThread+N2.swift')))
        if revision is None or subprocess.run(['git', '-C', str(root), 'cat-file', '-e',
                                               f'{revision}:Horos/Sources/UnifiedLogNSLog.swift'],
                                              capture_output=True).returncode == 0:
            thread_companions.append(('UnifiedLogNSLog.swift', source('Horos/Sources/UnifiedLogNSLog.swift')))
        # N2Debug and NSException (N2) are Swift where the revision has them so.
        for path in ('Nitrogen/Sources/N2Debug.swift', 'Nitrogen/Sources/NSException+N2.swift'):
            if present(path):
                thread_companions.append((Path(path).name, source(path)))
        (tmp / 'harness.h').write_text(EXCEPTION_HEADER + '#define HOROS_BRIDGING_HEADER 1\n'
                                       '#import "NSThread+N2.h"\n#import "N2Debug.h"\n#import "NSException+N2.h"\n'
                                       '#import "ThreadModalForWindowController.h"\n')
        # All thread keys, N2Debug and the extension now come from production.
        start = progress_doubles.index('// NSThread+N2+CAPI.m')
        end = progress_doubles.index('// NSTextView (N2):', start)
        progress_doubles = progress_doubles[:start] + progress_doubles[end:]
        # The Objective-C of the revision: the thread keys went to the header,
        # N2Debug and NSException (N2) to Swift but for N2Debug's variadic part.
        production_objc = [path for path in ('Nitrogen/Sources/NSThread+N2+CAPI.m', 'Nitrogen/Sources/N2Debug.mm',
                                             'Nitrogen/Sources/N2Debug+CAPI.m', 'Nitrogen/Sources/NSException+N2.mm')
                           if present(path)]
        # Where the header declares the thread keys extern, Nitrogen+CAPI.m defines
        # them, beside callbacks that call the N3 geometry this slice does not link.
        if present('Nitrogen/Sources/Nitrogen+CAPI.m') and 'NSThreadNameKey' in source('Nitrogen/Sources/Nitrogen+CAPI.m'):
            production_objc.append('Nitrogen/Sources/Nitrogen+CAPI.m')
            thread_objects.append(former_sdk_objects.bezier_stubs(tmp))
        # Where the Swift class does not define the key, it is an Objective-C
        # constant: in ThreadModalForWindowController+CAPI.m in older revisions,
        # in Notifications.m (exported for plugins) in current ones.
        if 'NSThreadModalForWindowControllerKey = ' not in panel_implementation:
            production_objc.append(next(path for path in ('Horos/Sources/ThreadModalForWindowController+CAPI.m',
                                                          'Horos/Sources/Notifications.m')
                                        if present(path) and 'NSThreadModalForWindowControllerKey = ' in source(path)))
        for path in production_objc:
            local = tmp / Path(path).name
            local.write_text(source(path))
            obj = tmp / (local.stem + '.o')
            command = ['xcrun', 'clang', '-c', '-fno-objc-arc', '-DHOROS_BRIDGING_HEADER=1']
            for directory in include_dirs:
                command += ['-I', directory]
            command += [str(local), '-o', str(obj)]
            run(command)
            thread_objects.append(str(obj))
    # The app's NSLog writes through IsiXLogging, in revisions that have it.
    logging_flags = (isix_modules.module_flags('IsiXLogging', tmp / 'modules')
                     if any('import IsiXLogging' in text for _, text in thread_companions) else [])
    # The list keeps the Mac awake through IsiXInstallation.
    keeps_awake = 'IdleSleepHold' in thread_implementation
    awake_flags = isix_modules.module_flags('IsiXInstallation', tmp / 'modules') if keeps_awake else []
    # The guards of HorosObjCException, where the revision has them.
    def guards(log):
        text = objc_exception_guards.source_at(revision, root, log)
        return [('HorosObjCException+Guards.swift', text)] if text else []
    # The panel loads its nib through these, where the tree has them.
    nib_loading = [(path.name, path.read_text(encoding='utf-8'))
                   for path in (root / 'Horos/Sources/WindowNibCatalog.swift', root / 'Preference Panes/PaneCatalogTranslation.swift')
                   if 'loadWindowReadingCatalog' in panel_implementation]
    builds = {
        'threads': ('Horos/Sources/ThreadsManager.swift', [('driver.swift', THREADS_DRIVER),
                                                           ('awake.swift', AWAKE_DRIVER if keeps_awake else ASLEEP_DRIVER),
                                                           ('cancel.swift', CANCEL_DRIVER if 'func cancelThreads(' in thread_implementation else UNSEEN_DRIVER)]
                    + ([('ActivityThread.swift', source('Horos/Sources/ActivityThread.swift'))] if keeps_awake else [])
                    + thread_companions + guards(False), 'harness.h', None),
        'progress': ('Horos/Sources/ThreadModalForWindowController.swift',
                     [('doubles.swift', progress_doubles), ('driver.swift', PROGRESS_DRIVER)] + token + thread_companions + guards(False)
                     + nib_loading,
                     'harness.h', None),
        'log': ('Horos/Sources/LogManager.swift', [('graph.swift', LOG_GRAPH), ('driver.swift', LOG_DRIVER)] + guards(True), 'log.h', LOG_DOUBLES),
    }
    executables = {}
    try:
        run(['xcrun', 'clang', '-x', 'objective-c', '-fobjc-exceptions', '-c',
             str(tmp / 'HorosObjCException.m'), '-o', str(exception_o)])
        for name, (path, swift_files, header, objc) in builds.items():
            folder = tmp / name
            folder.mkdir()
            sources = [folder / Path(path).name]
            sources[0].write_text(source(path))
            for file_name, text in swift_files:
                (folder / file_name).write_text(text)
                sources.append(folder / file_name)
            objects = [str(exception_o)] + (thread_objects if name in ('threads', 'progress') else [])
            if objc:
                (folder / 'harness.h').write_text((tmp / header).read_text())
                (folder / 'doubles.m').write_text(objc)
                run(['xcrun', 'clang', '-x', 'objective-c', '-fobjc-arc', '-iquote', str(tmp), '-iquote', str(folder),
                     '-c', str(folder / 'doubles.m'), '-o', str(folder / 'doubles.o')])
                objects.append(str(folder / 'doubles.o'))
            run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', '-module-name', 'Horos',
                 '-import-objc-header', str(tmp / header), '-Xcc', '-iquote', '-Xcc', str(tmp),
                 *[item for directory in include_dirs for item in ('-I', directory)],
                 *(logging_flags if name in ('threads', 'progress') else []),
                 *(awake_flags if name == 'threads' else []),
                 *map(str, sources), *objects, '-lc++', '-framework', 'AppKit', '-framework', 'CoreData',
                 '-o', str(folder / 'harness')])
            executables[name] = folder / 'harness'
        # The progress window's nib next to the executable, the main bundle of
        # a tool, with the app's es catalog.
        progress = tmp / 'progress'
        xib = 'Horos/Resources/en.lproj/ThreadModalForWindow.xib'
        (progress / 'ThreadModalForWindow.xib').write_bytes(
            subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{xib}']) if revision else (root / xib).read_bytes())
        run(['xcrun', 'ibtool', '--compile', str(progress / 'ThreadModalForWindow.nib'), str(progress / 'ThreadModalForWindow.xib')])
        (progress / 'Launch.xib').write_text(LAUNCH_XIB)
        run(['xcrun', 'ibtool', '--compile', str(progress / 'Launch.nib'), str(progress / 'Launch.xib')])
        (progress / 'es.lproj').mkdir()
        shutil.copy(root / 'Horos/Resources/es.lproj/Localizable.strings', progress / 'es.lproj/Localizable.strings')
    except subprocess.CalledProcessError as e:
        print('FAIL: the harness did not build:', (e.stderr or b'').decode(errors='replace')[-3000:])
        sys.exit(1)

    for build, case, claim in CASES:
        command = [str(executables[build]), case]
        if build == 'progress':
            command += ['-AppleLanguages', '(es)']
        try:
            result = subprocess.run(command, capture_output=True, text=True, timeout=60)
        except subprocess.TimeoutExpired:
            failures.append(f'{claim}: timed out')
            continue
        lines = (result.stdout.strip() or result.stderr.strip()).splitlines()
        detail = lines[-1] if lines else f'exit {result.returncode}'
        if result.returncode == 0:
            print('ok:', claim, '-', detail)
        elif result.returncode == SKIPPED:
            skipped.append(f'{claim}: {detail}')
        else:
            failures.append(f'{claim}: {detail}')

for item in skipped:
    print('skipped:', item, file=sys.stderr)
if failures:
    for failure in failures:
        print('FAIL:', failure)
    sys.exit(1)
if skipped:
    sys.exit(SKIPPED)
print('PASS: threads started off the main thread stay listed, the progress window follows its status in localized buttons, and the log saves the Complete line')
