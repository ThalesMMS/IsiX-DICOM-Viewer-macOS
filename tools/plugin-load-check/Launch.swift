//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit

struct MeasurementError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

// Ordinary launch measurements have no plugin clients.
// The separate command check does not report performance samples.
struct Sample: Encodable {
    let pid: pid_t
    let launchMS: Double
    let residentBytes: UInt64
    let footprintBytes: UInt64
}

func waitFor(_ seconds: Double, _ done: () -> Bool) -> Bool {
    let end = CACurrentMediaTime() + seconds
    while !done() {
        if CACurrentMediaTime() > end { return false }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005))
    }
    return true
}

func quoted(_ url: URL) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    return String(decoding: try encoder.encode(url.path), as: UTF8.self)
}

func installClients(from folder: URL, in session: URL, for process: Process) throws {
    let fs = FileManager.default
    let clients = folder.appendingPathComponent("clients")
    let destination = session.appendingPathComponent("clients")
    let names = try fs.contentsOfDirectory(atPath: clients.path).filter { $0.hasSuffix("plugin") }
    let ordered = ["QADeferredRequired.horosplugin", "QADeferredOptional.horosplugin",
                   "QADeferredProvider.horosplugin", "QADeferredConsumer.horosplugin",
                   "QAMatrix.horosplugin", "QACommands.isixplugin"]
    guard Set(ordered).isSubset(of: names) else { throw MeasurementError("Prepare clients with clients.py") }
    try fs.createDirectory(at: destination, withIntermediateDirectories: false)
    for name in ordered + names.filter({ !ordered.contains($0) }) {
        let path = destination.appendingPathComponent(name)
        try fs.copyItem(at: clients.appendingPathComponent(name), to: path)
        process.arguments?.append(contentsOf: ["--LoadPlugin", path.path])
    }
    process.environment?["HOROS_PLUGIN_MARKER_DIR"] = session.path
}

func checkCommands(_ process: Process, in session: URL) throws {
    func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: session.appendingPathComponent(name).path)
    }
    let expected = ["QADeferredOptional.executed", "QADeferredConsumer.executed",
                    "QAMatrix.executed", "QACommands.executed", "complete", "refusal"]
    let forbidden = ["QADeferredRequired.loaded", "QADeferredRequired.created",
                     "unexpected-menu", "unexpected-alert"]
    guard waitFor(30, {
        !process.isRunning || forbidden.contains(where: exists) || expected.allSatisfy(exists)
    }), process.isRunning, !forbidden.contains(where: exists), expected.allSatisfy(exists),
        try String(contentsOf: session.appendingPathComponent("refusal"), encoding: .utf8).contains("_QAAbsentFunction"),
        try String(contentsOf: session.appendingPathComponent("log"), encoding: .utf8).contains("_QAAbsentFunction")
    else { throw MeasurementError("Command checks failed in \(session.path)") }
}

func measure(_ work: URL, intel: Bool, clients: Bool) throws -> Sample {
    let fs = FileManager.default
    // Match the working directory and plugin paths recorded by the host,
    // including the /private prefix that Foundation strips from /tmp.
    func physicalPath(_ url: URL) throws -> String {
        guard let path = realpath(url.path, nil) else {
            throw MeasurementError("Cannot resolve \(url.path)")
        }
        defer { free(path) }
        return String(cString: path)
    }
    let root = URL(fileURLWithPath: fs.currentDirectoryPath)
    let folder = URL(fileURLWithPath: try physicalPath(work))
    let app = intel ? root.appendingPathComponent("build/Release/x86_64/IsiX DICOM Viewer.app")
                    : folder.appendingPathComponent("Viewer.app")
    guard folder.path.hasPrefix(try physicalPath(root.appendingPathComponent("local-validation")) + "/"),
          try physicalPath(app) == app.path,
          let bundle = Bundle(url: app), let id = bundle.bundleIdentifier,
          let exe = bundle.executableURL, exe.lastPathComponent == "IsiX DICOM Viewer",
          NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else {
        throw MeasurementError("Expected a separate development session and an unused application in \(app.path)")
    }
    if intel {
        guard id == "thalesmms.isis.workstation",
              bundle.executableArchitectures?.map(\.intValue) == [Int(CPU_TYPE_X86_64)] else {
            throw MeasurementError("Expected the standalone Intel package")
        }
    } else if id != "thalesmms.isis.workstation.local-development" {
        throw MeasurementError("Expected the development application")
    }
    let session = folder.appendingPathComponent("launch-" + UUID().uuidString)
    let db = session.appendingPathComponent("db")
    let tmp = session.appendingPathComponent("tmp")
    let plugins = session.appendingPathComponent("plugins")
    for dir in [db, tmp, plugins, session.appendingPathComponent("Library/Preferences"),
                session.appendingPathComponent("Documents")] {
        try fs.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    let profile = session.appendingPathComponent("sandbox.sb")
    let home = try quoted(fs.homeDirectoryForCurrentUser)
    try """
    (version 1)
    (allow default)
    (deny network*)
    (deny user-preference-write)
    (deny user-preference-read (preference-domain "thalesmms.isis.workstation")
          (preference-domain "thalesmms.isis.workstation.local-development") (preference-domain "org.horosproject.horos"))
    (deny file-read* file-write* (subpath \(home)) (subpath "/Volumes")
          (subpath "/Library/Application Support/IsiX") (subpath "/Library/Application Support/Horos"))
    (deny file-write* (subpath "/Applications"))
    (allow file-read-metadata (subpath \(home)))
    (allow file-read* (subpath \(quoted(app))))
    (allow file-read* file-write* (subpath \(quoted(session))))
    """.write(to: profile, atomically: true, encoding: .utf8)

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
    process.currentDirectoryURL = session
    process.environment = ["HOME": session.path, "CFFIXED_USER_HOME": session.path, "TMPDIR": tmp.path + "/",
                           "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "USER": NSUserName(), "LANG": "en_US.UTF-8"]
    let disabled = ["AUTOCLEANINGSPACE", "AUTOCLEANINGDATE", "AUTOROUTINGACTIVATED", "STORESCP",
                    "USESTORESCP", "checkForUpdatesPlugins", "CheckHorosUpdates", "SUEnableAutomaticChecks",
                    "SUAutomaticallyUpdate", "WebPortalEnabled", "XMLRPCServer", "NSQuitAlwaysKeepsWindows"]
    process.arguments = ["-f", profile.path, exe.path, "-AppleLanguages", "(en)",
                         "-moveToApplicationsFolderAlertSuppress", "YES", "-IsolatedPluginsFolder", plugins.path,
                         "-DATABASELOCATION", "1", "-DATABASELOCATIONURL", db.path,
                         "-DEFAULT_DATABASELOCATION", "1", "-DEFAULT_DATABASELOCATIONURL", db.path,
                         "-WebPortalDatabasePath", db.appendingPathComponent("WebUsers.sql").path]
        + disabled.flatMap { ["-" + $0, "NO"] }
    if clients { try installClients(from: folder, in: session, for: process) }
    let log = session.appendingPathComponent("log")
    try Data().write(to: log)
    let file = try FileHandle(forWritingTo: log)
    defer { try? file.close() }
    process.standardOutput = file
    process.standardError = file
    let start = CACurrentMediaTime()
    try process.run()
    defer { if process.isRunning { process.terminate() } }
    let pid = process.processIdentifier
    // First launch of the Intel package may include Rosetta translation.
    guard waitFor(intel ? 120 : 45, {
        !process.isRunning || NSRunningApplication(processIdentifier: pid)?.isFinishedLaunching == true
    }), process.isRunning, let running = NSRunningApplication(processIdentifier: pid),
        running.bundleIdentifier == id else { throw MeasurementError("Launch did not finish for \(id) in \(session.path)") }
    let elapsed = (CACurrentMediaTime() - start) * 1000
    if clients { try checkCommands(process, in: session) }
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 1))
    var usage = rusage_info_v2()
    let status = withUnsafeMutablePointer(to: &usage) { pointer in
        pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
        }
    }
    guard process.isRunning, status == 0, usage.ri_phys_footprint > 0, usage.ri_resident_size > 0 else {
        throw MeasurementError("Could not read memory for PID \(pid)")
    }
    guard running.terminate(), waitFor(30, { !process.isRunning }),
          process.terminationReason == .exit, process.terminationStatus == 0 else {
        throw MeasurementError("Abnormal exit for PID \(pid) in \(session.path)")
    }
    guard fs.fileExists(atPath: db.appendingPathComponent("IsiX Data/Database.sql").path) else {
        throw MeasurementError("Expected a private database in \(session.path)")
    }
    if clients {
        // Only development builds honor the separate plugin directory.
        // The packaged viewer uses the disposable home of this session.
        let user = intel ? session : plugins.appendingPathComponent("User")
        let record = user.appendingPathComponent("Library/Application Support/IsiX/.RefusedPlugins.json")
        let refused = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: record))
        let expected = session.appendingPathComponent("clients/QADeferredRequired.horosplugin")
        guard refused[expected.path] == "1.0", !refused.keys.contains(where: {
            let name = URL(fileURLWithPath: $0).lastPathComponent
            return name.hasPrefix("QA") && name != expected.lastPathComponent
        }) else { throw MeasurementError("Unexpected refusals in \(record.path)") }
    } else if try !fs.contentsOfDirectory(atPath: plugins.path).isEmpty {
        throw MeasurementError("Expected an empty plugin folder in \(session.path)")
    }
    return Sample(pid: pid, launchMS: elapsed, residentBytes: usage.ri_resident_size,
                  footprintBytes: usage.ri_phys_footprint)
}

do {
    var args = CommandLine.arguments.dropFirst()
    let clients = args.first == "--clients"
    if clients { args = args.dropFirst() }
    let intel = args.first == "--intel"
    if intel { args = args.dropFirst() }
    guard args.count == 1, let path = args.last else {
        throw MeasurementError("Expected [--clients] [--intel] DIRECTORY")
    }
    let sample = try measure(URL(fileURLWithPath: path), intel: intel, clients: clients)
    if clients {
        print("PASS: missing function rejected, optional, dependent, native VTK and version 1 commands executed, normal exit")
    } else {
        print(String(decoding: try JSONEncoder().encode(sample), as: UTF8.self))
    }
} catch {
    FileHandle.standardError.write(Data("Launch sample failed: \(error)\n".utf8))
    exit(1)
}
