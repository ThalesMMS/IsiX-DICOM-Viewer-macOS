/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Foundation
import IOKit

// N2Shell is implemented in Swift, over Process; the selectors and
// <Horos/N2Shell.h> are those of the former class.

@objc @implementation extension N2Shell {
    class func execute(_ path: String!) -> String! {
        execute(path, arguments: nil)
    }

    class func execute(_ path: String!, arguments: [Any]!) -> String! {
        execute(path, arguments: arguments, expectedStatus: 0)
    }

    /// Runs the executable at `path` and returns its standard output as UTF-8
    /// without the surrounding white space and new lines, or nil when it is not
    /// UTF-8. The standard error is discarded. An executable that cannot be
    /// launched raises NSInvalidArgumentException, as NSTask's -launch did.
    ///
    /// The output is read to its end before the wait, so that a process
    /// writing more than a pipe holds is not left blocked; the wait polls
    /// rather than calling -waitUntilExit, which runs the current run loop.
    class func execute(_ path: String!, arguments: [Any]!, outStatus: UnsafeMutablePointer<Int32>!) -> String! {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path ?? "")
        process.arguments = (arguments ?? []).map { argument in
            guard let argument = argument as? String else {
                raise(.invalidArgumentException, "N2Shell arguments must be strings, not \(type(of: argument))")
            }
            return argument
        }
        let standardOutput = Pipe()
        process.standardOutput = standardOutput
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            raise(.invalidArgumentException, "launch path not accessible: \(path ?? "(null)")")
        }
        let output = standardOutput.fileHandleForReading.readDataToEndOfFile()
        while process.isRunning {
            Thread.sleep(forTimeInterval: 0.01)
        }
        outStatus?.pointee = process.terminationStatus
        return String(data: output, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    class func execute(_ path: String!, arguments: [Any]!, expectedStatus: Int32) -> String! {
        var status: Int32 = 0
        let output = execute(path, arguments: arguments, outStatus: &status)
        if status != expectedStatus {
            raise(.genericException, "Task \(path ?? "(null)") exited with status \(status)")
        }
        return output
    }

    class func hostname() -> String! {
        var name = [CChar](repeating: 0, count: 128)
        gethostname(&name, 127)
        name[127] = 0
        // nil when the name is not UTF-8, as +stringWithCString:encoding: gave.
        return name.withUnsafeBufferPointer { String(validatingCString: $0.baseAddress!) }
    }

    class func serialNumber() -> String! {
        let platformExpert = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard platformExpert != 0 else { return nil }
        defer { IOObjectRelease(platformExpert) }
        return IORegistryEntryCreateCFProperty(platformExpert, kIOPlatformSerialNumberKey as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String
    }

    /// The IPv4 address of this computer: the one the host's own name
    /// resolves to, or that name when it resolves to none. A name that
    /// resolves to the loopback, as a computer's own name does with many
    /// resolvers, says nothing of where the computer is reached: the address
    /// of the interface its traffic leaves by is answered then.
    class func ip() -> String! {
        var name = [CChar](repeating: 0, count: 128)
        gethostname(&name, 127)
        guard let host = gethostbyname(name), let list = host.pointee.h_addr_list, let first = list.pointee,
              host.pointee.h_addrtype == AF_INET else {
            return name.withUnsafeBufferPointer { $0.baseAddress.map { String(cString: $0) } }
        }
        // The entry is bytes, at any address: read as they lie, since a
        // rebound pointer must be aligned for in_addr and traps when it is not.
        let address = UnsafeRawPointer(first).loadUnaligned(as: in_addr.self)
        return N2HostAddress.answer(resolved: String(cString: inet_ntoa(address)), routed: N2HostAddress.routed,
                                    interfaces: N2HostAddress.interfaceAddresses)
    }

    /// The hardware address of en0, each byte in two digits, in lower case; nil
    /// when en0 has none. It is read from the interface. The packet of en0's
    /// DHCP lease, where it was read before, names the same address, but is
    /// there only while en0 holds a lease: a Mac connected through another
    /// interface, or with an address set by hand, answered nil.
    class func mac() -> String! {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0 else { return nil }
        defer { freeifaddrs(interfaces) }
        var next = interfaces
        while let interface = next {
            next = interface.pointee.ifa_next
            guard let address = interface.pointee.ifa_addr, Int32(address.pointee.sa_family) == AF_LINK,
                  String(cString: interface.pointee.ifa_name) == "en0" else { continue }
            // The link-level address follows the interface's name in the data
            // of the sockaddr_dl, read byte by byte: the address handed over
            // is not always aligned for the structure.
            let link = UnsafeRawPointer(address)
            func byte(_ field: PartialKeyPath<sockaddr_dl>) -> Int {
                Int(link.load(fromByteOffset: MemoryLayout<sockaddr_dl>.offset(of: field)!, as: UInt8.self))
            }
            let start = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data)! + byte(\.sdl_nlen)
            let length = byte(\.sdl_alen)
            let bytes = length > 0 && start + length <= byte(\.sdl_len)
                ? Array(UnsafeRawBufferPointer(start: link + start, count: length)) : []
            guard !bytes.isEmpty else { return nil }
            return bytes.map { String(format: "%02x", $0) }.joined(separator: ":")
        }
        return nil
    }

    /// getuid().
    class func userId() -> Int32 {
        Int32(bitPattern: getuid())
    }
}

/// The IPv4 address this computer is reached at, for a host name that
/// resolves to the loopback.
enum N2HostAddress {
    /// Whether `address`, in dotted form, is of the loopback network.
    static func isLoopback(_ address: String) -> Bool {
        address.hasPrefix("127.")
    }

    /// What is answered for the address the host name resolved to: itself,
    /// unless it is the loopback; then the address the traffic leaves from,
    /// else the first address of an interface that is up, else itself, on a
    /// computer with no network. The two are asked only when needed.
    static func answer(resolved: String, routed: () -> String?, interfaces: () -> [String]) -> String {
        guard isLoopback(resolved) else { return resolved }
        if let routed = routed(), !isLoopback(routed) { return routed }
        return interfaces().first { !isLoopback($0) } ?? resolved
    }

    /// The address the system would send from to a host outside every local
    /// network: that of the interface of the default route. A datagram
    /// socket is connected, which chooses the route and sends nothing, to an
    /// address reserved for documentation. Nil without a route.
    static func routed() -> String? {
        let descriptor = socket(AF_INET, SOCK_DGRAM, 0)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var destination = sockaddr_in()
        destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        destination.sin_family = sa_family_t(AF_INET)
        destination.sin_port = in_port_t(9).bigEndian
        destination.sin_addr = in_addr(s_addr: inet_addr("192.0.2.1"))
        let connected = withUnsafePointer(to: &destination) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { return nil }
        var local = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        guard named == 0, local.sin_family == sa_family_t(AF_INET), local.sin_addr.s_addr != 0 else { return nil }
        return String(cString: inet_ntoa(local.sin_addr))
    }

    /// The IPv4 addresses of the interfaces that are up and running and are
    /// not the loopback, in the order the system lists them.
    static func interfaceAddresses() -> [String] {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0 else { return [] }
        defer { freeifaddrs(interfaces) }
        var addresses: [String] = []
        var next = interfaces
        while let interface = next {
            next = interface.pointee.ifa_next
            let flags = Int32(interface.pointee.ifa_flags)
            guard let address = interface.pointee.ifa_addr, Int32(address.pointee.sa_family) == AF_INET,
                  flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0 else { continue }
            // Read as the bytes lie: the address handed over is not always
            // aligned for the structure.
            let inet = UnsafeRawPointer(address).loadUnaligned(as: sockaddr_in.self)
            addresses.append(String(cString: inet_ntoa(inet.sin_addr)))
        }
        return addresses
    }
}

/// `[NSException raise:name format:…]`: the callers catch it, as before.
private func raise(_ name: NSExceptionName, _ reason: String) -> Never {
    NSException(name: name, reason: reason, userInfo: nil).raise()
    fatalError("NSException.raise() returned")
}
