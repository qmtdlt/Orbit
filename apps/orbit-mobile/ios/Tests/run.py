"""Run native UI tests against a loopback TLS proxy, Orbit Core and synthetic ACP.
Requires macOS, Xcode, Go and OpenSSL. Uses and removes a dedicated simulator."""
import contextlib
import functools
import http.client
import http.server
import json
import os
from pathlib import Path
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request

ios = Path(__file__).resolve().parents[1]
module = ios.parents[2] / "services/orbit-core"
run = functools.partial(subprocess.run, check=True)

def port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]

def start_host(temp, stack, binary, tls, platform=None):
    project = temp / "Orbit"
    project.mkdir()
    (project / "生成 预览.png").write_bytes((ios / "Orbit/Assets.xcassets/AppIcon.appiconset/orbit.png").read_bytes())
    (project / "预览 game.html").write_text('''<!doctype html><meta name="viewport" content="width=device-width">
        <button onclick="this.textContent='Game running'">Start game</button>''', encoding="utf-8")
    if platform:
        (temp / "history.json").write_text(json.dumps([["user_message", "marker", platform[0] + " 上的消息"]]))
    backend, admin = port(), port()
    retry_id = None
    class Proxy(http.server.BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass
        def forward(self):
            nonlocal retry_id
            with contextlib.closing(http.client.HTTPConnection("127.0.0.1", backend, timeout=40)) as conn:
                body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
                prompt = json.loads(body) if temp.name == "ORBIT_SEND_INVITE" and self.path.endswith("/prompts") else None
                if prompt and prompt["text"] == "Second":
                    if retry_id is None:
                        # The first attempt never reaches Core. Retry must reuse its ID.
                        retry_id = prompt["requestId"]
                        time.sleep(5)
                        self.send_response(503)
                        self.end_headers()
                        self.wfile.write(b"{}")
                        return
                    assert retry_id == prompt["requestId"]
                conn.request(self.command, self.path, body, dict(self.headers))
                res = conn.getresponse()
                if prompt and prompt["text"] == "First":
                    time.sleep(5)  # Let live/history and typing race the HTTP reply.
                elif prompt and prompt["text"] == "Second":
                    # Core accepted the retry but only history can confirm it.
                    assert res.status in (200, 202)
                    res.read()
                    self.send_response(503)
                    self.end_headers()
                    self.wfile.write(b"{}")
                    return
                self.send_response(res.status)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                payload = res.read()
                if platform and res.status == 200 and self.path in ("/v1/host", "/pair/status"):
                    info = json.loads(payload)
                    info.update(name=platform[0], os=platform[1])
                    if platform[1] == "linux":
                        # Exercise the per-project fallback on a host without the bulk index.
                        info.pop("conversationIndex", None)
                    payload = json.dumps(info).encode()
                self.wfile.write(payload)
        do_GET = do_POST = forward

    proxy = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Proxy)
    stack.callback(proxy.server_close)
    public = f"https://localhost:{proxy.server_port}"
    proxy.socket = tls.wrap_socket(proxy.socket, server_side=True)
    threading.Thread(target=proxy.serve_forever, daemon=True).start()
    stack.callback(proxy.shutdown)
    # Keep the fixture independent of any local Antigravity installation and history.
    process = subprocess.Popen([binary, "-port", str(backend), "-admin-port", str(admin), "-public", public,
                                "-state", temp/"devices.json", "-antigravity", "off", "--",
                                sys.executable, ios/"Tests/adapter.py", temp/"history.json"])
    stack.callback(process.wait)
    stack.callback(process.terminate)
    manager = f"http://127.0.0.1:{admin}"
    def api(path, data=None):
        req = urllib.request.Request(manager+path, None if data is None else json.dumps(data).encode(), {"Origin": manager})
        with urllib.request.urlopen(req, timeout=4) as response:
            return json.load(response)
    stop = threading.Event()
    def approve():
        while not stop.wait(0.15):
            pending = api("/state")["pending"]
            if pending:
                api("/decision", {"id": pending["id"], "approve": True})
                api("/prompt-permission", {"id": pending["id"], "allow": True})
                return
    thread = threading.Thread(target=approve, daemon=True)
    thread.start()
    stack.callback(thread.join, 2)
    stack.callback(stop.set)
    return api

def main(temp, stack):
    cert, key = temp / "server.pem", temp / "server.key"
    config = temp / "tls.conf"
    config.write_text("[req]\ndistinguished_name=dn\nx509_extensions=ext\nprompt=no\n[dn]\nCN=localhost\n[ext]\nsubjectAltName=DNS:localhost\nbasicConstraints=critical,CA:TRUE\nkeyUsage=digitalSignature,keyCertSign,keyEncipherment\nextendedKeyUsage=serverAuth\n")
    run(["openssl", "req", "-x509", "-nodes", "-newkey", "rsa:2048", "-days", "1", "-keyout", key, "-out", cert, "-config", config], stderr=subprocess.DEVNULL)
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain(cert, key)
    run(["go", "build", "-o", temp/"core", "./cmd/orbit-core"], cwd=module)
    hosts = {}
    for key, platform in [("ORBIT_UI_INVITE", None), ("ORBIT_KEYBOARD_INVITE", None),
                          ("ORBIT_SCROLL_INVITE", None), ("ORBIT_SEND_INVITE", None),
                          ("ORBIT_PASSIVE_INVITE", None), ("ORBIT_EDGE_INVITE", None),
                          ("ORBIT_WIN_INVITE", ("Studio PC", "windows")), ("ORBIT_LINUX_INVITE", ("Linux 开发机", "linux"))]:
        directory = temp / key
        directory.mkdir()
        hosts[key] = start_host(directory, stack, temp/"core", tls, platform)
    device = ["xcrun","simctl","create","Orbit UI Test","com.apple.CoreSimulator.SimDeviceType.iPhone-17"]
    if runtime := os.getenv("ORBIT_SIM_RUNTIME"):
        device.append(runtime)
    sim = subprocess.check_output(device, text=True).strip()
    stack.callback(run, ["xcrun","simctl","delete",sim])
    run(["xcrun","simctl","bootstatus",sim,"-b"])
    run(["xcrun", "simctl", "addmedia", sim, ios/"Orbit/Assets.xcassets/AppIcon.appiconset/orbit.png", ios/"Orbit/Assets.xcassets/OrbitMark.imageset/mark.png"])
    run(["xcrun","simctl","keychain",sim,"add-root-cert",cert])
    run(["xcodebuild","-project",ios/"Orbit.xcodeproj","-scheme","Orbit","-derivedDataPath",temp/"Build","-destination",f"id={sim}","-quiet","build-for-testing"])
    invites = {"TEST_RUNNER_" + key: api("/invite", {})["link"] for key, api in hosts.items()}
    args = ["xcodebuild","-project",ios/"Orbit.xcodeproj","-scheme","Orbit","-derivedDataPath",temp/"Build","-destination",f"id={sim}","-parallel-testing-enabled","NO","test-without-building"]
    if os.getenv("ORBIT_TEST_RESULT"): args.extend(["-resultBundlePath", os.environ["ORBIT_TEST_RESULT"]])
    run(args, env=dict(os.environ, **invites), timeout=480)

if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="orbit-ios-test-") as directory, contextlib.ExitStack() as stack:
        main(Path(directory), stack)
