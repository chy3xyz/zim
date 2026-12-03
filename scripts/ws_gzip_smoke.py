#!/usr/bin/env python3
"""Compressed GOB WebSocket smoke for the OpenIM wire protocol.

- login, connect with ?compression=gzip
- build a real GOB GeneralWsReq via zig-out/bin/gob_probe
- gzip it, send as a masked binary frame
- receive a gzip-compressed binary GOB response, decode it with gob_probe
- assert the 1001 GetMaxSeq response has errCode 0

Usage (from src/): python3 ../scripts/ws_gzip_smoke.py [api_port] [ws_port]
"""
import gzip
import json
import os
import socket
import struct
import subprocess
import sys
import urllib.request

API = int(sys.argv[1]) if len(sys.argv) > 1 else 10000
WS = int(sys.argv[2]) if len(sys.argv) > 2 else 10001
PROBE = os.environ.get("GOB_PROBE", "./zig-out/bin/gob_probe")


def http_post(path, payload):
    req = urllib.request.Request(
        f"http://localhost:{API}{path}",
        data=json.dumps(payload).encode(),
        headers={"Content-Type": "application/json"},
    )
    with urllib.request.urlopen(req, timeout=10) as resp:
        return json.loads(resp.read())


def ws_connect(query):
    sock = socket.create_connection(("localhost", WS), timeout=10)
    import base64 as b64

    key = b64.b64encode(os.urandom(16)).decode()
    handshake = (
        f"GET /?{query} HTTP/1.1\r\n"
        f"Host: localhost:{WS}\r\n"
        "Upgrade: websocket\r\n"
        "Connection: Upgrade\r\n"
        f"Sec-WebSocket-Key: {key}\r\n"
        "Sec-WebSocket-Version: 13\r\n\r\n"
    )
    sock.sendall(handshake.encode())
    resp = b""
    while b"\r\n\r\n" not in resp:
        chunk = sock.recv(4096)
        if not chunk:
            raise RuntimeError("connection closed during handshake")
        resp += chunk
    status = resp.split(b"\r\n", 1)[0].decode()
    if "101" not in status:
        raise RuntimeError(f"handshake failed: {status}")
    return sock


def ws_send_binary(sock, payload):
    header = bytearray([0x82])
    n = len(payload)
    if n < 126:
        header.append(n | 0x80)
    elif n < 65536:
        header.append(126 | 0x80)
        header += struct.pack(">H", n)
    else:
        header.append(127 | 0x80)
        header += struct.pack(">Q", n)
    mask = list(os.urandom(4))
    header += bytes(mask)
    masked = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
    sock.sendall(bytes(header) + masked)


def ws_recv_frame(sock):
    first = sock.recv(2)
    if len(first) < 2:
        raise RuntimeError("short read")
    opcode = first[0] & 0x0F
    length = first[1] & 0x7F
    if length == 126:
        length = struct.unpack(">H", sock.recv(2))[0]
    elif length == 127:
        length = struct.unpack(">Q", sock.recv(8))[0]
    payload = b""
    while len(payload) < length:
        chunk = sock.recv(length - len(payload))
        if not chunk:
            raise RuntimeError("connection closed mid-frame")
        payload += chunk
    if opcode == 0x8:
        raise RuntimeError("server sent close frame")
    if opcode == 0x9:
        return ws_recv_frame(sock)
    return opcode, payload


def probe_encode(uid):
    out = subprocess.run([PROBE, "encode", uid], check=True, capture_output=True, text=True)
    return out.stderr.strip()


def probe_decode(payload):
    import base64 as b64

    encoded = b64.b64encode(payload).decode()
    out = subprocess.run([PROBE, "decode", encoded], check=True, capture_output=True, text=True)
    parts = out.stderr.strip().split()
    return int(parts[0]), int(parts[1])


def main():
    uid = f"gzip_probe_{os.getpid()}"
    try:
        http_post("/account/register", {"platform": 1, "user": {
            "nickname": "Gzip Probe", "password": "test1234", "account": uid}})
    except Exception:
        pass
    login = http_post("/account/login", {"account": uid, "password": "test1234", "platform": 1})
    token = login["data"]["imToken"]
    sock = ws_connect(f"sendID={uid}&token={token}&platformID=1&compression=gzip")

    import base64 as b64

    gob_bytes = b64.b64decode(probe_encode(uid))
    ws_send_binary(sock, gzip.compress(gob_bytes))

    for _ in range(5):
        opcode, payload = ws_recv_frame(sock)
        if opcode != 0x2:
            continue
        plain = gzip.decompress(payload)
        if plain.startswith(b"{"):
            # 2100 ServerConfig is JSON even for GOB clients in this build.
            try:
                cfg = json.loads(plain)
            except Exception:
                continue
            if cfg.get("reqIdentifier") == 2100:
                continue
            continue
        req_id, err_code = probe_decode(plain)
        if req_id == 1001:
            if err_code != 0:
                raise RuntimeError(f"GetMaxSeq errCode={err_code}")
            print("WS GZIP GOB SMOKE PASS")
            sock.close()
            return
    raise RuntimeError("no 1001 GOB response")


if __name__ == "__main__":
    main()
