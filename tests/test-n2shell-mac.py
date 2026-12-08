#!/usr/bin/env python3
"""+[N2Shell mac] answers the hardware address of en0 whenever en0 has one.

The method read the address from the packet of en0's DHCP lease, as
`ipconfig getpacket en0` prints it. That packet is there only while en0 holds
a lease: on a Mac connected through another interface, or whose en0 has an
address set by hand, the method answered nil, though en0 has its address all
the same. The plugins of the former interface that ask for it got nothing.

It now reads the address of the interface itself. N2Shell.swift is compiled
here with its header and run, and what +mac answers is compared with the
address `ifconfig en0` shows:

* en0 has an address: +mac answers it, each byte in two digits, in lower
  case, whether or not en0 holds a DHCP lease;
* this Mac has no en0, or en0 has no hardware address: +mac answers nil.

+ip and +userId, beside it, answer. +ip read the host's address through a
pointer rebound to in_addr, which traps in a build without optimization when
the resolver's entry is not aligned for it: it is run here in such a build.
The source no longer runs ipconfig for the hardware address.

+ip answered the address the host's own name resolves to, which with many
resolvers is the loopback: no address to reach the computer at. For such a
name it now answers the address the traffic leaves from, else the first of an
interface that is up; a name that resolves elsewhere is answered as it was.
The rule is run with given addresses, and on this Mac: with an interface that
is up and has an IPv4 address, +ip does not answer the loopback.
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

SKIPPED = 2
ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / 'Nitrogen/Sources/N2Shell.swift'
HEADER = ROOT / 'Nitrogen/Sources/N2Shell.h'
failures = []

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(SKIPPED)

text = SOURCE.read_text(encoding='utf-8')
method = re.search(r'^    class func mac\(\) -> String! \{\n.*?^    \}\n', text, re.S | re.M)
if not method:
    raise SystemExit('FAIL: no +mac in N2Shell.swift')
if 'ipconfig' in method.group(0) or 'execute(' in method.group(0):
    failures.append('+mac still reads the address from a DHCP packet, which en0 has only with a lease')
if 'withMemoryRebound(to: in_addr.self' in text:
    failures.append('+ip reads the host\'s address through a pointer rebound to in_addr, which traps when it is not aligned')
if '+(NSString*)mac;' not in HEADER.read_text(encoding='utf-8'):
    failures.append('N2Shell.h no longer declares +mac')

# The address of en0 as the system shows it; None when there is no en0 or it has no address.
shown = subprocess.run(['/sbin/ifconfig', 'en0'], capture_output=True, text=True)
ether = re.search(r'^\s*ether\s+((?:[0-9a-fA-F]{1,2}:){5}[0-9a-fA-F]{1,2})\b', shown.stdout, re.M) if shown.returncode == 0 else None
expected = ':'.join(part.zfill(2) for part in ether.group(1).lower().split(':')) if ether else None
leased = subprocess.run(['/usr/sbin/ipconfig', 'getpacket', 'en0'], capture_output=True, text=True).returncode == 0

MAIN = r'''
import Foundation

let mac: String? = N2Shell.mac()
let ip: String? = N2Shell.ip()
print("mac=\(mac ?? "nil")")
print("ip=\(ip == nil ? 0 : 1) user=\(N2Shell.userId() == Int32(bitPattern: getuid()) ? 1 : 0)")
print("loopback=\(N2HostAddress.isLoopback(ip ?? "") ? 1 : 0)")

// The rule, with given addresses. Neither source is asked for a name that resolves elsewhere.
var asked = 0
func answer(_ resolved: String, _ routed: String?, _ interfaces: [String]) -> String {
    N2HostAddress.answer(resolved: resolved, routed: { asked += 1; return routed }, interfaces: { asked += 1; return interfaces })
}
var rule = answer("10.1.2.3", "192.168.0.9", ["192.168.0.9"]) == "10.1.2.3" && asked == 0
rule = rule && answer("127.0.0.1", "192.168.0.9", ["172.16.0.4", "192.168.0.9"]) == "192.168.0.9"
rule = rule && answer("127.0.0.1", nil, ["127.0.0.1", "172.16.0.4", "192.168.0.9"]) == "172.16.0.4"
rule = rule && answer("127.0.0.1", "127.0.0.1", ["172.16.0.4"]) == "172.16.0.4"
rule = rule && answer("127.0.1.1", nil, []) == "127.0.1.1"
print("rule=\(rule ? 1 : 0)")
let listed = N2HostAddress.interfaceAddresses()
print("listed=\(listed.count) plain=\(listed.allSatisfy { !N2HostAddress.isLoopback($0) && $0.split(separator: ".").count == 4 } ? 1 : 0)")
if let routed = N2HostAddress.routed() { print("routed=\(listed.contains(routed) ? 1 : 0)") } else { print("routed=none") }
'''

with tempfile.TemporaryDirectory(prefix='n2shell-mac-') as folder:
    work = Path(folder)
    (work / 'main.swift').write_text(MAIN)
    built = subprocess.run(['xcrun', 'swiftc', '-Onone', '-suppress-warnings', '-module-name', 'Probe', '-import-objc-header', str(HEADER),
                            str(SOURCE), str(work / 'main.swift'), '-o', str(work / 'probe')], capture_output=True, text=True, timeout=600)
    if built.returncode != 0:
        raise SystemExit('FAIL: N2Shell.swift does not compile with its header\n' + built.stderr[-4000:])
    ran = subprocess.run([str(work / 'probe')], capture_output=True, text=True, timeout=60)
    if ran.returncode != 0:
        raise SystemExit('FAIL: the probe ended with %d\n%s' % (ran.returncode, (ran.stdout + ran.stderr)[-2000:]))
    values = dict(re.findall(r'(\w+)=(\S+)', ran.stdout))

answered = values.get('mac')
lease = 'holds a DHCP lease' if leased else 'holds no DHCP lease'
if expected is None:
    if answered != 'nil':
        failures.append('en0 has no hardware address here, and +mac answered one')
elif answered == 'nil':
    failures.append(f'en0 has a hardware address and {lease}: +mac answered nil')
elif answered != expected:
    # Neither address is printed: it identifies the machine.
    failures.append(f'+mac does not answer the address of en0 as ifconfig shows it ({len(answered)} characters for {len(expected)})')
if values.get('ip') != '1' or values.get('user') != '1':
    failures.append(f'+ip or +userId no longer answer: {ran.stdout.splitlines()[-1]}')

if values.get('rule') != '1':
    failures.append('+ip no longer answers the address the traffic leaves from, or an interface\'s, for a name that resolves to the loopback, '
                    'or changes the answer for a name that resolves elsewhere')
# The IPv4 addresses of the interfaces that are up, as the system shows them; none is printed.
interfaces = subprocess.run(['/sbin/ifconfig', '-u'], capture_output=True, text=True).stdout
up = [address for address in re.findall(r'^\s*inet\s+(\d+\.\d+\.\d+\.\d+)', interfaces, re.M) if not address.startswith('127.')]
if values.get('plain') != '1' or (up and values.get('listed') == '0'):
    failures.append(f'the addresses of the interfaces that are up are not read: {values.get("listed")} read, {len(up)} shown by ifconfig')
if values.get('routed') == '0':
    failures.append('the address the traffic leaves from is not one of an interface that is up')
if up and values.get('loopback') == '1':
    failures.append('this Mac has an interface that is up with an IPv4 address, and +ip answers the loopback')

for failure in failures:
    print('FAIL: ' + failure)
if failures:
    raise SystemExit(1)
print('ok: +[N2Shell mac] answers ' + ('nil, this Mac having no address on en0' if expected is None
                                       else f'the address of en0, which {lease}')
      + '; +ip answers ' + ('no loopback, ' if up else 'as it can, ') + f'{len(up)} interface address(es) being up')
