#!/usr/bin/env python3
"""The listener sends what a C-MOVE asks for to a node of Locations, never to one only found through Bonjour.

Any computer of the network can announce itself through Bonjour with any AE
title. MoveDestinations.swift, compiled unchanged with the IsiXDICOMNetwork
rules, is asked for destinations over a node list that holds what the user
registered and, when Bonjour's nodes are asked for too, one that announced
itself with a title no registered node has and one with a registered title at
another address:

- the title only Bonjour knows has no destination, which the DCMTK adapter
  answers with "Move Destination unknown" (0xA801; test-dcmtk-scu-adapter.py)
  before any sub-operation, and the log says which title was missing;
- the registered title goes to the registered address, whichever peer asks,
  the computer that announced the same title included;
- a node with TLS gives a destination with the TLS settings of its entry, whose
  files are removed when the move is over, and a node without it none: without
  them the images went out on a plain connection.
"""
import subprocess
import tempfile
from pathlib import Path

import isix_modules

ROOT = Path(__file__).resolve().parents[1]

MAIN = r'''
import Foundation
import IsiXDICOMNetwork
import IsiXPreferences

// What the application gives MoveDestinations.
final class IsiXDCMTKMoveDestination: NSObject {
    let host: String
    let port: Int32
    let secureTransport: IsiXDCMTKAssociationParameters?
    let removeFiles: (() -> Void)?
    init(host: String, port: Int32, transferSyntaxes: [String]) {
        self.host = host; self.port = port; secureTransport = nil; removeFiles = nil
    }
    init(host: String, port: Int32, transferSyntaxes: [String], secureTransport: IsiXDCMTKAssociationParameters?, removeFiles: (() -> Void)?) {
        self.host = host; self.port = port; self.secureTransport = secureTransport; self.removeFiles = removeFiles
    }
}
final class IsiXDCMTKAssociationParameters: NSObject { var files = "" }
// The settings of a node's queries and the files they write, named by the node and the association.
struct DICOMAssociationSettings {
    nonisolated(unsafe) static var onDisk: [String] = []
    let verification: Int
    init(extraParameters: [AnyHashable: Any]?) {
        verification = (extraParameters?["TLSCertificateVerification"] as? NSNumber)?.intValue ?? -1
    }
    static func name(_ host: String?, _ port: Int32, _ aeTitle: String?, _ id: String) -> String { "\(host ?? "")/\(port)/\(aeTitle ?? "")/\(id)" }
    func prepareSecureTransport(_ parameters: IsiXDCMTKAssociationParameters, host: String?, port: Int32, aeTitle: String?, uniqueStringID: String) {
        parameters.files = "\(verification) " + Self.name(host, port, aeTitle, uniqueStringID)
        Self.onDisk.append(Self.name(host, port, aeTitle, uniqueStringID))
    }
    static func removeSecureTransportFiles(host: String?, port: Int32, aeTitle: String?, uniqueStringID: String) {
        onDisk.removeAll { $0 == name(host, port, aeTitle, uniqueStringID) }
    }
}
struct PreferencesSource {
    static var process: PreferencesSource { PreferencesSource() }
    var preferences: UserDefaults { UserDefaults(suiteName: "isix.tests.move-destination")! }
}
func node(_ title: String, _ address: String, _ port: Int, _ description: String) -> DICOMNode {
    DICOMNode(entry: ["AETitle": .string(title), "Address": .string(address), "Port": .integer(port),
                      "Description": .string(description), "Activated": .integer(1)])
}
enum DICOMNodeService {
    static func dicomNodes(sendOnly: Bool, queryRetrieveOnly: Bool, includesBonjour: Bool = true) -> [DICOMNode] {
        let announced = [node("ONLYBONJOUR", "192.0.2.66", 104, "announced"), node("WORKSTATION", "192.0.2.67", 104, "announced")]
        // The announced node with a registered title comes first here: the
        // order of the list must not be what protects the registered one.
        var secured = node("SECURED", "192.0.2.11", 2762, "over TLS")
        secured.entry["TLSEnabled"] = .integer(1)
        secured.entry["TLSCertificateVerification"] = .integer(1)
        return (includesBonjour ? announced : []) + [node("WORKSTATION", "192.0.2.10", 11112, "registered"), secured]
    }
}
var logged: [String] = []
enum ListenerLog { static func notice(_ line: String) { logged.append(line) } }

var failures = 0
func check(_ condition: Bool, _ what: String) { if !condition { print("FAIL:", what); failures += 1 } }

@main enum Program {
    static func main() {
        for peer in ["192.0.2.66", "192.0.2.10", nil] {
            logged = []
            check(MoveDestinations.destination(forAETitle: "ONLYBONJOUR", peerAddress: peer) == nil,
                  "a title only Bonjour knows has a destination")
            check(logged.count == 1 && logged.first?.contains("\"ONLYBONJOUR\"") == true, "the log names the missing title: \(logged)")
        }
        for peer in ["192.0.2.67", "::ffff:192.0.2.67", "192.0.2.10", "198.51.100.7", nil] {
            logged = []
            let destination = MoveDestinations.destination(forAETitle: "WORKSTATION", peerAddress: peer)
            check(destination?.host == "192.0.2.10" && destination?.port == 11112,
                  "asked from \(peer ?? "an unknown address"), the registered title goes to \(destination?.host ?? "nowhere")")
            check(logged.isEmpty, "one registered node is no reason for a log line: \(logged)")
            check(destination?.secureTransport == nil && DICOMAssociationSettings.onDisk.isEmpty, "a node without TLS has TLS settings")
        }
        let first = MoveDestinations.destination(forAETitle: "SECURED", peerAddress: nil)
        let second = MoveDestinations.destination(forAETitle: "SECURED", peerAddress: nil)
        check(first?.host == "192.0.2.11" && first?.port == 2762
              && first?.secureTransport?.files.hasPrefix("1 192.0.2.11/2762/SECURED/") == true,
              "a node with TLS is reached without its settings: \(first?.secureTransport?.files ?? "none")")
        check(Set(DICOMAssociationSettings.onDisk).count == 2, "two moves share the TLS files")
        first?.removeFiles?()
        check(DICOMAssociationSettings.onDisk.count == 1 && second?.secureTransport?.files.hasSuffix(DICOMAssociationSettings.onDisk[0]) == true,
              "the end of a move leaves its files, or takes another's: \(DICOMAssociationSettings.onDisk)")
        second?.removeFiles?()
        check(DICOMAssociationSettings.onDisk.isEmpty, "TLS files stay after the moves")
        exit(failures == 0 ? 0 : 1)
    }
}
'''


def main():
    with tempfile.TemporaryDirectory(prefix='isix-move-destination-') as folder:
        folder = Path(folder)
        (folder / 'Program.swift').write_text(MAIN)
        subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-suppress-warnings',
                        *isix_modules.module_flags('IsiXDICOMNetwork', folder / 'modules'),
                        str(ROOT / 'Horos/Sources/MoveDestinations.swift'), str(folder / 'Program.swift'),
                        '-o', str(folder / 'probe')], check=True)
        subprocess.run([str(folder / 'probe')], check=True, timeout=60)
    print('PASS: a C-MOVE goes to a node of Locations, over TLS when the node has it, never to one only found through Bonjour')


if __name__ == '__main__':
    main()
