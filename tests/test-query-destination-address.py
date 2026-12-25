#!/usr/bin/env python3
"""Opening the destination menu must not wait for a host lookup or change the selection."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1] / 'Horos/Sources'
source = (root / 'QueryController+Query.swift').read_text()
definition = source[source.index('    private static let destinationAddress'):source.index('    /// The nodes of the window from Locations')]
menu = source[source.index('        let ae = UserDefaults.defaultAETitle()', source.index('public func refreshSources()')):]
menu = menu[:menu.index('        sendToPopup.menu?.addItem')]
api = (root / 'AppController+CAPI.m').read_text()
function = api[api.index('const char *GetPrivateIP(void)'):api.index('/* A process may only be signalled')]

with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    (work / 'Header.h').write_text('const char *GetPrivateIP(void);')
    (work / 'Host.m').write_text('''
#import <Foundation/Foundation.h>
#include <netdb.h>
#include <unistd.h>
#include <arpa/inet.h>
static struct hostent *lookup(const char *hostname) {
    if ([NSThread isMainThread]) abort();
    usleep(300000);
    static char address[] = { 10, 3, 2, 1 };
    static char *addresses[] = { address, NULL };
    static struct hostent host = { .h_addr_list = addresses };
    return getenv("OFFLINE") ? NULL : &host;
}
#define gethostbyname lookup
#define gethostname(buffer, size) strlcpy(buffer, "local-test", size)
''' + function)
    (work / 'Menu.swift').write_text('''
import AppKit
extension UserDefaults {
    static func defaultAETitle() -> String? { "LOCAL" }
    static func defaultAEPort() -> Int { 11112 }
}
@main @MainActor final class Query {
''' + definition + '''
    static func addLocal(to sendToPopup: NSPopUpButton) {
''' + menu + '''
    }
    static func main() async {
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        let start = ProcessInfo.processInfo.systemUptime
        addLocal(to: popup)
        let first = popup.lastItem!
        precondition(first.title.contains("…") && ProcessInfo.processInfo.systemUptime - start < 0.2)
        popup.addItem(withTitle: "Remote")
        let expected = getenv("OFFLINE") == nil ? "10.3.2.1" : "local-test"
        for _ in 0..<100 where first.title.contains("…") { try? await Task.sleep(for: .milliseconds(20)) }
        precondition(first.title.contains("LOCAL/" + expected + ":11112"))
        precondition(popup.lastItem?.title == "Remote")
        print("PASS nonblocking local destination", expected)
    }
}
''')
    subprocess.run(['xcrun', 'clang', '-c', 'Host.m', '-o', 'Host.o'], cwd=work, check=True)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-parse-as-library', '-import-objc-header',
                    'Header.h', 'Host.o', 'Menu.swift', '-o', 'check'], cwd=work, check=True)
    for command in [['./check'], ['env', 'OFFLINE=1', './check']]:
        subprocess.run(command, cwd=work, check=True, timeout=5)
