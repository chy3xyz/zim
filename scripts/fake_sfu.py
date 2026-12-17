#!/usr/bin/env python3
"""Fake LiveKit-style SFU for the zim RTC media-plane smoke.

Implements the exact slice of the LiveKit HTTP surface zim's adapter
(`src/modules/gateway/rtc_sfu.zig`) calls:

  POST /twirp/livekit.RoomService/CreateRoom        -> {}
  POST /twirp/livekit.RoomService/DeleteRoom        -> {}
  POST /twirp/livekit.RoomService/RemoveParticipant -> {}
  POST /twirp/livekit.RoomService/MutePublishedTrack -> {}
  POST /twirp/livekit.RoomService/UpdateParticipant -> {}
  POST /twirp/livekit.Egress/StartRoomCompositeEgress -> {"egressId": ...}
  POST /twirp/livekit.Egress/StopEgress             -> {}

Every Twirp call's bearer JWT is verified (HS256 with the fake API
secret) and recorded as one JSON line in the calls file so the probe can
assert call shapes + grants.

Control surface for the probe:
  POST /control/webhook {"mode": "livekit"|"static"|"bad", "body": {...},
                         "zim_url": "http://127.0.0.1:10000"}
      -> forwards the body to zim's /rtc-meeting/sfu/webhook signed per
         mode ( correctly-signed LiveKit JWT / static secret / wrong
         secret ) and returns {"zim_status": ..., "zim_body": ...}.
  GET  /control/calls -> {"calls": [...]}

Stdlib only. Usage: fake_sfu.py <port> <calls_file>
"""
import base64
import hashlib
import hmac
import json
import os
import sys
import threading
import time
import urllib.request
import urllib.error
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

API_KEY = os.environ.get("FAKE_SFU_KEY", "fakekey")
API_SECRET = os.environ.get("FAKE_SFU_SECRET", "fakesecret")
WEBHOOK_SECRET = os.environ.get("FAKE_SFU_WEBHOOK_SECRET", "whsec")
PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 18080
CALLS_FILE = sys.argv[2] if len(sys.argv) > 2 else "/tmp/zim-fake-sfu-calls.jsonl"

lock = threading.Lock()
calls = []


def b64url_decode(s):
    s = s.strip()
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))


def b64url_encode(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def verify_jwt(token):
    """Returns (valid, claims-dict-or-None)."""
    try:
        header_b64, payload_b64, sig_b64 = token.split(".")
    except ValueError:
        return False, None
    signing_input = f"{header_b64}.{payload_b64}".encode()
    expected = hmac.new(API_SECRET.encode(), signing_input, hashlib.sha256).digest()
    if not hmac.compare_digest(b64url_encode(expected), sig_b64):
        return False, None
    try:
        claims = json.loads(b64url_decode(payload_b64))
    except Exception:
        return False, None
    return True, claims


def mint_webhook_jwt(body_bytes, secret):
    claims = {
        "iss": API_KEY,
        "exp": int(time.time()) + 300,
        "sha256": hashlib.sha256(body_bytes).hexdigest(),
    }
    header = {"alg": "HS256", "typ": "JWT"}
    signing_input = (
        b64url_encode(json.dumps(header, separators=(",", ":")).encode())
        + "."
        + b64url_encode(json.dumps(claims, separators=(",", ":")).encode())
    )
    sig = hmac.new(secret.encode(), signing_input.encode(), hashlib.sha256).digest()
    return f"{signing_input}.{b64url_encode(sig)}"


def record(entry):
    with lock:
        calls.append(entry)
        with open(CALLS_FILE, "a") as f:
            f.write(json.dumps(entry) + "\n")


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):  # keep smoke logs readable
        pass

    def _send_json(self, status, obj):
        body = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _read_body(self):
        length = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(length) if length > 0 else b""

    def do_GET(self):
        if self.path == "/control/calls":
            with lock:
                snapshot = list(calls)
            self._send_json(200, {"calls": snapshot})
            return
        self._send_json(404, {"error": "not found"})

    def do_POST(self):
        if self.path == "/control/webhook":
            self._control_webhook()
            return
        if self.path.startswith("/twirp/"):
            self._twirp()
            return
        self._send_json(404, {"error": "not found"})

    def _twirp(self):
        raw = self._read_body()
        auth = self.headers.get("Authorization") or ""
        token = auth[len("Bearer "):] if auth.startswith("Bearer ") else ""
        valid, claims = verify_jwt(token) if token else (False, None)
        try:
            parsed_body = json.loads(raw) if raw else {}
        except Exception:
            parsed_body = {"_raw": raw.decode("utf-8", "replace")}
        video = (claims or {}).get("video") if isinstance(claims, dict) else None
        record({
            "path": self.path,
            "body": parsed_body,
            "jwt_valid": valid,
            "iss": (claims or {}).get("iss") if isinstance(claims, dict) else None,
            "sub": (claims or {}).get("sub") if isinstance(claims, dict) else None,
            "video": video,
        })
        if self.path.endswith("StartRoomCompositeEgress"):
            self._send_json(200, {"egressId": "EG_fake_1", "status": "EGRESS_ACTIVE"})
        else:
            self._send_json(200, {})

    def _control_webhook(self):
        raw = self._read_body()
        try:
            req = json.loads(raw)
        except Exception:
            self._send_json(400, {"error": "bad control body"})
            return
        mode = req.get("mode", "livekit")
        zim_url = req.get("zim_url", "http://127.0.0.1:10000")
        body_bytes = json.dumps(req.get("body") or {}, separators=(",", ":")).encode()
        headers = {"Content-Type": "application/json"}
        if mode == "livekit":
            headers["Authorization"] = "Bearer " + mint_webhook_jwt(body_bytes, API_SECRET)
        elif mode == "static":
            headers["X-SFU-Secret"] = WEBHOOK_SECRET
        elif mode == "bad":
            headers["Authorization"] = "Bearer " + mint_webhook_jwt(body_bytes, "wrong-secret")
        else:
            self._send_json(400, {"error": f"unknown mode {mode}"})
            return
        forward = urllib.request.Request(
            zim_url.rstrip("/") + "/rtc-meeting/sfu/webhook",
            data=body_bytes, method="POST", headers=headers)
        try:
            with urllib.request.urlopen(forward, timeout=10) as resp:
                self._send_json(200, {"zim_status": resp.status,
                                      "zim_body": resp.read().decode("utf-8", "replace")})
        except urllib.error.HTTPError as e:
            self._send_json(200, {"zim_status": e.code,
                                  "zim_body": e.read().decode("utf-8", "replace")})
        except Exception as e:
            self._send_json(200, {"zim_status": 0, "zim_body": f"forward failed: {e}"})


if __name__ == "__main__":
    with open(CALLS_FILE, "w"):
        pass
    server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    print(f"fake-sfu listening on {PORT} calls={CALLS_FILE}", flush=True)
    server.serve_forever()
