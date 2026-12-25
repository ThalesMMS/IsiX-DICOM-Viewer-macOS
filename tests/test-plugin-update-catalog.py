#!/usr/bin/env python3
"""Use the production catalog transport and admission checks against a local TLS server."""
import hashlib
from http.server import BaseHTTPRequestHandler
import io
import json
import os
from pathlib import Path
import plistlib
import ssl
import subprocess
import sys
import tempfile
import threading
import zipfile

from isix_modules import module_driver
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'tools'))
from local_http import ThreadingLocalHTTPServer

driver = r'''
import Foundation
import Security

// Only this test process recognizes the ephemeral certificate of its fixture.
extension CatalogTransport {
    public func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                           completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if ["localhost", "127.0.0.1"].contains(challenge.protectionSpace.host),
           let trust = challenge.protectionSpace.serverTrust,
           let cert = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first,
           SecCertificateCopyData(cert) as Data == (try? Data(contentsOf: URL(fileURLWithPath: "leaf.der"))) {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else { completionHandler(.cancelAuthenticationChallenge, nil) }
    }
}

let transport = CatalogTransport()
let catalog = try await transport.load()
precondition(catalog.ignored == 1 && catalog.entries.count == 6)
for entry in catalog.entries {
    let folder = URL(fileURLWithPath: entry.name)
    do {
        let result = try await transport.stage(entry, in: folder)
        precondition(["good", "redirect"].contains(entry.name))
        precondition(PluginCatalog.identity(at: result)?.id == entry.identifier)
        if entry.name == "good" {
            let manager = FileManager.default
            let absent = try entry.installedEntry(in: [])
            precondition(absent == nil)
            var copies: [(entry: URL, bundle: URL)] = []
            for location in ["User/Active", "User/Inactive", "System/Active", "System/Inactive"] {
                let directory = folder.appendingPathComponent(location)
                try manager.createDirectory(at: directory, withIntermediateDirectories: true)
                let installed = directory.appendingPathComponent("Renamed.horosplugin")
                try manager.copyItem(at: result, to: installed)
                let target = try entry.installedEntry(in: [(installed, installed)])
                precondition(target == installed)
                copies.append((installed, installed))
            }
            let alias = folder.appendingPathComponent("Alias.horosplugin")
            let target = try entry.installedEntry(in: [(alias, copies[0].bundle)])
            precondition(target == alias)
            do {
                _ = try entry.installedEntry(in: copies)
                preconditionFailure("ambiguous installation accepted")
            } catch PluginCatalog.Failure.duplicates {}
        }
    } catch let error as PluginCatalog.Failure {
        precondition(error == (entry.name == "hash" ? .hash : .bundle))
        precondition(["hash", "version", "identifier", "two"].contains(entry.name))
        if entry.name == "hash" { precondition(!FileManager.default.fileExists(atPath: folder.path)) }
    }
}
print("PASS: TLS, redirect, hash, identity, version, single root, refusal of HTTP, installation paths and duplicates")
'''


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path.endswith('/redirect.zip'):
            self.send_response(302)
            self.send_header('Location', f'https://localhost:{self.server.server_port}/releases/download/v1/target.zip')
            self.end_headers()
            return
        payload = packages[self.path.split('/')[-1]]
        self.send_response(200)
        self.send_header('Content-Length', str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)


with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    try:
        binary = module_driver('IsiXPluginCatalog', driver, work/'validate', extra=['-D', 'DEBUG'])
    except subprocess.CalledProcessError as e:
        sys.exit(e.stderr)
    subprocess.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1',
                    '-subj', '/CN=localhost', '-keyout', 'key.pem', '-out', 'cert.pem'],
                   cwd=work, check=True, stderr=subprocess.DEVNULL)
    subprocess.run(['openssl', 'x509', '-in', 'cert.pem', '-outform', 'der', '-out', 'leaf.der'], cwd=work, check=True)
    server = ThreadingLocalHTTPServer(('127.0.0.1', 0), Handler)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(work/'cert.pem', work/'key.pem')
    server.socket = context.wrap_socket(server.socket, server_side=True)
    base = f'https://127.0.0.1:{server.server_port}'
    subprocess.run(['xcrun', 'clang', '-bundle', '-x', 'c', '-', '-o', 'Example'], input=b'int example(void){return 1;}',
                   cwd=work, check=True)
    packages = {}
    entries = []
    for name in ('good', 'redirect', 'hash', 'identifier', 'version', 'two', 'http'):
        identifier = 'org.example.' + name
        info = dict(CFBundleIdentifier=identifier, CFBundleVersion='1', CFBundleExecutable='Example',
                    CFBundlePackageType='BNDL', NSPrincipalClass='Example', pluginType='Database')
        if name == 'identifier':
            info['CFBundleIdentifier'] = 'org.example.other'
        if name == 'version':
            info['CFBundleVersion'] = '2'
        data = io.BytesIO()
        bundle = 'Example.horosplugin'
        with zipfile.ZipFile(data, 'w') as z:
            z.writestr(bundle + '/Contents/Info.plist', plistlib.dumps(info))
            z.write(work/'Example', bundle + '/Contents/MacOS/Example')
            if name == 'two':
                z.writestr('Second.isixplugin/Contents/Info.plist', plistlib.dumps(info))
        payload = data.getvalue()
        packages[name + '.zip'] = payload
        if name == 'redirect':
            packages['target.zip'] = payload
        url = base + '/releases/download/v1/' + name + '.zip'
        entries.append(dict(identifier=identifier, name=name, version='1', minimumIsiXVersion='6',
                            license='MIT', author='Test', source=dict(url=base, revision='1'*40),
                            bundle=bundle, summary={'en': 'Test'}, architectures=['arm64'],
                            download=dict(url=url.replace('https:', 'http:') if name == 'http' else url,
                                          sha256='0'*64 if name == 'hash' else hashlib.sha256(payload).hexdigest(),
                                          size=len(payload))))
    packages['index.json'] = json.dumps(dict(format=1, plugins=entries)).encode()
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        subprocess.run([binary], cwd=work, check=True, timeout=40,
                       env=dict(os.environ, HOROS_PLUGIN_CATALOG_TEST_URL=base+'/index.json'))
    finally:
        server.shutdown()
        server.server_close()
