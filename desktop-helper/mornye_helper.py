#!/usr/bin/env python3
"""Mornye Music PC companion: curate public Drive links and transfer them to an LG webOS TV.

Python 3.10+, standard library only. Run with: python mornye_helper.py
"""
from __future__ import annotations

import argparse
import ipaddress
import json
import os
import re
import secrets
import socket
import threading
import time
import webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

APP_DIR = Path.home() / ".mornye-helper"
CATALOG_PATH = APP_DIR / "public_sources.json"
MAX_BODY = 65536
TOKEN_TTL = 12 * 60 * 60
MAX_FAILED = 5
LOCKOUT_SECONDS = 60


def parse_sources(raw: str) -> list[dict]:
    sources: list[dict] = []
    for source_line in raw.splitlines()[:100]:
        line = source_line.strip()
        if not line:
            continue
        label = ""
        if "|" in line:
            label, line = (part.strip() for part in line.split("|", 1))
        forced_type = ""
        match = re.match(r"(?i)^(folder|file)\s*:\s*(.+)$", line)
        if match:
            forced_type, line = match.group(1).lower(), match.group(2).strip()
        parsed = urlparse(line)
        resource_key = (parse_qs(parsed.query).get("resourcekey") or [""])[0]
        ident = line if re.fullmatch(r"[A-Za-z0-9_-]{10,}", line) else ""
        if not ident and parsed.hostname and parsed.hostname.lower() in {"drive.google.com", "docs.google.com"}:
            found = re.search(r"(?:/folders/|/file/d/|/d/|[?&]id=)([A-Za-z0-9_-]{10,})", line)
            ident = found.group(1) if found else ""
        if not ident:
            continue
        inferred = "folder" if "/folders/" in parsed.path.lower() else "file"
        item = {
            "id": ident,
            "type": forced_type or inferred,
            "resourceKey": resource_key,
            "url": line,
        }
        if label:
            item["label"] = label
        sources.append(item)
    return sources


def load_catalog() -> dict:
    try:
        data = json.loads(CATALOG_PATH.read_text(encoding="utf-8"))
        if not isinstance(data, dict):
            raise ValueError("catalog root is not an object")
        return data
    except (OSError, ValueError, json.JSONDecodeError):
        return {"apiKey": "", "sources": []}


def save_catalog(api_key: str, raw: str) -> dict:
    APP_DIR.mkdir(parents=True, exist_ok=True)
    catalog = {"apiKey": api_key.strip(), "sources": parse_sources(raw)}
    temporary = CATALOG_PATH.with_suffix(".tmp")
    temporary.write_text(json.dumps(catalog, ensure_ascii=False, indent=2), encoding="utf-8")
    try:
        os.chmod(temporary, 0o600)
    except OSError:
        pass
    temporary.replace(CATALOG_PATH)
    try:
        os.chmod(CATALOG_PATH, 0o600)
    except OSError:
        pass
    return catalog


def lan_addresses() -> list[str]:
    found: set[str] = set()
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, type=socket.SOCK_STREAM):
            address = info[4][0].split("%", 1)[0]
            try:
                parsed = ipaddress.ip_address(address)
                if parsed.is_private and not parsed.is_loopback and not parsed.is_link_local:
                    found.add(str(parsed))
            except ValueError:
                pass
    except OSError:
        pass
    # UDP connect discovers the preferred LAN interface without sending any data.
    for destination in ("192.0.2.1", "8.8.8.8"):
        probe = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            probe.connect((destination, 80))
            address = probe.getsockname()[0]
            parsed = ipaddress.ip_address(address)
            if parsed.is_private and not parsed.is_loopback and not parsed.is_link_local:
                found.add(str(parsed))
        except (OSError, ValueError):
            pass
        finally:
            probe.close()
    return sorted(found)


class MornyeServer(ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True

    def __init__(self, host: str, port: int):
        super().__init__((host, port), MornyeHandler)
        self.pairing_code = f"{secrets.randbelow(100_000_000):08d}"
        self.failed_attempts = 0
        self.locked_until = 0.0
        self.library_tokens: dict[str, float] = {}


class MornyeHandler(BaseHTTPRequestHandler):
    server: MornyeServer
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt: str, *args) -> None:
        # Never log authorization headers or submitted catalog/API-key bodies.
        print("[mornye] " + (fmt % args))

    def _json(self, status: int, payload: dict, cors: bool = False) -> None:
        body = json.dumps(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        if cors:
            self.send_header("Access-Control-Allow-Origin", "*")
            self.send_header("Access-Control-Allow-Headers", "Authorization, Content-Type")
            self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
            self.send_header("Vary", "Origin")
        self.end_headers()
        self.wfile.write(body)

    def _html(self, body: str) -> None:
        encoded = body.encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(encoded)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        self.wfile.write(encoded)

    def _read_json(self) -> dict | None:
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if length < 0 or length > MAX_BODY:
                return None
            data = json.loads(self.rfile.read(length).decode("utf-8"))
            return data if isinstance(data, dict) else None
        except (ValueError, UnicodeDecodeError, json.JSONDecodeError):
            return None

    def _peer_ip(self):
        try:
            return ipaddress.ip_address(self.client_address[0].split("%", 1)[0])
        except ValueError:
            return None

    def _is_private_peer(self) -> bool:
        address = self._peer_ip()
        return bool(address and (address.is_private or address.is_loopback))

    def _is_loopback_peer(self) -> bool:
        address = self._peer_ip()
        return bool(address and address.is_loopback)

    def _authorized(self) -> bool:
        header = self.headers.get("Authorization", "")
        token = header[7:].strip() if header.lower().startswith("bearer ") else ""
        expiry = self.server.library_tokens.get(token, 0.0)
        if not token or time.time() > expiry:
            self.server.library_tokens.pop(token, None)
            return False
        return True

    def do_OPTIONS(self) -> None:
        # Never grant cross-origin access to the local catalog editor endpoints.
        if self.path.startswith("/api/local/"):
            self._json(403, {"error": "Local editor endpoints are not exposed cross-origin."})
            return
        self.send_response(204)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Headers", "Authorization, Content-Type")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Access-Control-Max-Age", "300")
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_GET(self) -> None:
        if not self._is_private_peer():
            self._json(403, {"error": "LAN clients only."})
            return
        if self.path == "/":
            self._html(PAGE)
        elif self.path == "/api/state":
            addresses = [f"http://{addr}:{self.server.server_port}" for addr in lan_addresses()]
            self._json(200, {
                "service": "mornye-pc-helper",
                "status": "running",
                "port": self.server.server_port,
                "urls": addresses,
                "pairingCode": self.server.pairing_code,
            }, cors=True)
        elif self.path == "/api/public-sources":
            if not self._authorized():
                self._json(401, {"error": "Pair this TV with the current PC helper code first."}, cors=True)
                return
            catalog = load_catalog()
            self._json(200, {
                "sources": catalog.get("sources", []),
                "apiKey": catalog.get("apiKey", ""),
                "count": len(catalog.get("sources", [])),
            }, cors=True)
        elif self.path == "/api/local/public-sources":
            if not self._is_loopback_peer():
                self._json(403, {"error": "Catalog changes are allowed only from the local PC browser."})
                return
            catalog = load_catalog()
            self._json(200, catalog)
        else:
            self._json(404, {"error": "Not found."})

    def do_POST(self) -> None:
        if not self._is_private_peer():
            self._json(403, {"error": "LAN clients only."})
            return
        if self.path == "/api/library/pair":
            data = self._read_json()
            if data is None:
                self._json(400, {"error": "Send the 8-digit pairing code as JSON."}, cors=True)
                return
            now = time.time()
            if now < self.server.locked_until:
                self._json(429, {"error": "Pairing is temporarily locked. Try again in one minute."}, cors=True)
                return
            submitted = str(data.get("code", ""))
            if not secrets.compare_digest(submitted, self.server.pairing_code):
                self.server.failed_attempts += 1
                if self.server.failed_attempts >= MAX_FAILED:
                    self.server.failed_attempts = 0
                    self.server.locked_until = now + LOCKOUT_SECONDS
                self._json(401, {"error": "Incorrect pairing code."}, cors=True)
                return
            self.server.failed_attempts = 0
            token = secrets.token_urlsafe(32)
            self.server.library_tokens[token] = now + TOKEN_TTL
            self._json(200, {"token": token, "expiresIn": TOKEN_TTL}, cors=True)
        elif self.path == "/api/local/public-sources":
            if not self._is_loopback_peer():
                self._json(403, {"error": "Catalog changes are allowed only from the local PC browser."})
                return
            data = self._read_json()
            if data is None:
                self._json(400, {"error": "Send apiKey and links as JSON."})
                return
            catalog = save_catalog(str(data.get("apiKey", "")), str(data.get("links", "")))
            self._json(200, {"count": len(catalog["sources"]), "sources": catalog["sources"]})
        else:
            self._json(404, {"error": "Not found."})


PAGE = """<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Mornye Music · PC Helper</title>
<style>
*{box-sizing:border-box}body{margin:0;padding:28px;background:#10151a;color:#edf3ee;font:16px/1.5 Arial,sans-serif}
main{max-width:780px;margin:auto}.card{background:#1b252a;border:1px solid #35454b;border-radius:16px;padding:22px;margin:16px 0}
h1{color:#b8f08a;margin:0 0 8px}h2{font-size:18px;margin:0 0 12px}.muted{color:#a5b4b3;font-size:13px}
input,textarea{width:100%;padding:12px;border-radius:9px;border:1px solid #506067;background:#0c1216;color:#fff;font:14px Arial}
textarea{min-height:190px;resize:vertical}.field{margin:14px 0}.field label{display:block;font-size:13px;margin-bottom:6px}
button{background:#b8f08a;color:#17200f;border:0;border-radius:9px;padding:12px 18px;font-weight:bold;cursor:pointer}
code,.code{color:#d9ffc9;font-weight:bold;overflow-wrap:anywhere}.urls{display:flex;flex-direction:column;gap:7px}.status{margin-top:12px;color:#b8f08a;white-space:pre-wrap}
</style></head><body><main>
<h1>Mornye Music · PC Helper</h1>
<p class="muted">Manage public Google Drive links on this computer, then transfer the catalog once to your LG TV. The TV accesses public files directly; this helper does not relay audio.</p>
<section class="card"><h2>Pairing information</h2><div id="urls" class="urls">Finding this computer's local address…</div>
<p>TV pairing code: <span id="code" class="code">--------</span></p>
<p class="muted">On the TV, Settings → Phone/PC helper. Enter a LAN URL above and this code, then choose “Import public library links”. Keep this PC on the same home network during import.</p></section>
<section class="card"><h2>Public audio library</h2><div class="field"><label for="apiKey">Google Drive API key</label><input id="apiKey" type="password" autocomplete="off"></div>
<div class="field"><label for="links">One public file/folder URL per line (optional: label | URL, or folder:/file: prefix)</label><textarea id="links" placeholder="https://drive.google.com/drive/folders/...&#10;https://drive.google.com/file/d/..."></textarea></div>
<button id="save">Save public library links</button><div id="status" class="status"></div></section>
<p class="muted">Recognised file types include FLAC, MP3, M4A/M4B, AAC, WAV, OGG/Opus, WebM audio, WMA, AIFF, ALAC, APE, WavPack, AMR, 3GP and MIDI. LG webOS 4.0 documents native support for FLAC, MP3, PCM WAV, OGG/Vorbis and WMA; AAC/AMR may work in compatible MP4/3GP containers. Other extensions are best-effort and depend on TV firmware codecs.</p>
</main><script>
function $(id){return document.getElementById(id)}
function load(){fetch('/api/state').then(function(r){return r.json()}).then(function(d){
$('code').textContent=d.pairingCode||'--------';$('urls').innerHTML='';
(d.urls||[]).forEach(function(url){var p=document.createElement('div');p.textContent=url;$('urls').appendChild(p)});
}).catch(function(){$('urls').textContent='Cannot read helper status.'});
fetch('/api/local/public-sources').then(function(r){return r.json()}).then(function(d){
$('apiKey').value=d.apiKey||'';$('links').value=(d.sources||[]).map(function(s){return (s.label?s.label+' | ':'')+(s.type==='folder'?'folder:':'file:')+s.url}).join('\\n');
});
}
$('save').addEventListener('click',function(){
$('status').textContent='Saving…';
fetch('/api/local/public-sources',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({apiKey:$('apiKey').value,links:$('links').value})})
.then(function(r){return r.json().then(function(d){return {status:r.status,data:d}})}).then(function(v){
if(v.status<200||v.status>=300)throw new Error(v.data.error||'Save failed');
$('status').textContent='Saved '+v.data.count+' valid public source(s). Import the list on the TV.';
}).catch(function(e){$('status').textContent=e.message});
});
load();
</script></body></html>"""


def self_test() -> None:
    parsed = parse_sources(
        "folder: https://drive.google.com/drive/folders/abcdefghijk?resourcekey=secretkey\n"
        "my song | https://drive.google.com/file/d/1234567890abcdef/view\n"
        "file: 1234567890ABCDEF\n"
        "not a drive link"
    )
    assert len(parsed) == 3, parsed
    assert parsed[0]["type"] == "folder" and parsed[0]["resourceKey"] == "secretkey", parsed
    assert parsed[1]["label"] == "my song" and parsed[1]["type"] == "file", parsed
    assert parsed[2]["id"] == "1234567890ABCDEF", parsed
    print("Mornye PC helper parser tests passed.")


def main() -> None:
    parser = argparse.ArgumentParser(description="Mornye Music public Drive catalog helper for PC")
    parser.add_argument("--host", default="0.0.0.0", help="Listen address (default: all LAN interfaces)")
    parser.add_argument("--port", type=int, default=8788)
    parser.add_argument("--no-browser", action="store_true", help="Do not open the local source-manager page automatically")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return
    server = MornyeServer(args.host, args.port)
    local_url = f"http://127.0.0.1:{args.port}/"
    print("Mornye PC Helper is running.")
    print("Open " + local_url + " on this computer.")
    for address in lan_addresses():
        print("TV helper URL: http://" + address + ":" + str(args.port))
    print("TV pairing code: " + server.pairing_code)
    print("Keep this app open until the public source catalog is imported.")
    if not args.no_browser:
        threading.Timer(1.0, lambda: webbrowser.open(local_url)).start()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nStopping Mornye PC Helper…")
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
