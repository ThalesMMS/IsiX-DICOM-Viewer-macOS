#!/usr/bin/env python3
"""Exercise the bundled chat client with two local HTTP servers and synthetic data."""
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler
from pathlib import Path
import subprocess
import sys
import tempfile
import threading

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'tools'))
from local_http import LocalHTTPServer  # noqa: E402  - binds without the DNS

CORE = Path(__file__).resolve().parents[1] / "Plugins/BuiltIn/IsiXAIChat/Sources/Core"
PROBE = r'''
import Foundation

@main struct Probe {
    static func main() async throws {
        for status in [200, 301, 302, 307, 308] {
            for scope in ["same", "other"] {
                let url = CommandLine.arguments[1] + "/\(scope)/\(status)"
                let client = OpenAIClient(configuration: LLMConfiguration(
                    baseURL: url, model: "fixture", apiKey: "", temperature: nil, timeout: 4))
                for chat in [false, true] {
                    do {
                        if chat {
                            let reply = try await client.complete(messages: [.user("synthetic")], tools: [])
                            precondition(reply.content == "ok")
                        } else {
                            let models = try await client.listModels()
                            precondition(models.first?.id == "fixture")
                        }
                        precondition(status == 200)
                    } catch LLMError.redirect {
                        precondition(status != 200)
                    }
                }
            }
        }
    }
}
'''


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.server.requests.append((self.command, self.path))
        self.rfile.read(int(self.headers.get("Content-Length", 0)))
        if self.path == "/redirected":
            self.send_error(404)
            return
        _, scope, status, endpoint = self.path.split("/", 3)
        self.send_response(int(status))
        if status != "200":
            target = "" if scope == "same" else self.server.other
            self.send_header("Location", target + "/redirected")
        self.end_headers()
        if status == "200":
            if endpoint == "models":
                self.wfile.write(b'{"data":[{"id":"fixture"}]}')
            else:
                self.wfile.write(b'{"choices":[{"message":{"content":"ok"}}]}')

    do_POST = do_GET


@contextmanager
def serve():
    with LocalHTTPServer(("127.0.0.1", 0), Handler) as server:
        server.requests = []
        server.url = f"http://127.0.0.1:{server.server_port}"
        thread = threading.Thread(target=server.serve_forever, args=(0.05,))
        thread.start()
        try:
            yield server
        finally:
            server.shutdown()
            thread.join()


with tempfile.TemporaryDirectory() as directory:
    probe = Path(directory) / "Probe.swift"
    binary = Path(directory) / "probe"
    probe.write_text(PROBE)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", *sorted(CORE.glob("*.swift")),
                    probe, "-o", binary], check=True)
    with serve() as receiver, serve() as source:
        source.other = receiver.url
        subprocess.run([binary, source.url], check=True, timeout=40)
        assert receiver.requests == []
        assert source.requests == [
            (method, f"/{scope}/{code}/{path}")
            for code in (200, 301, 302, 307, 308)
            for scope in ("same", "other")
            for method, path in (("GET", "models"), ("POST", "chat/completions"))
        ]
print("AI Chat accepted direct replies and refused all 16 redirects.")
