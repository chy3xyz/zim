#!/usr/bin/env python3
"""Cross-replica WebSocket fanout probe for a multi-replica zim cluster.

Standard library only. Works from the host when container IPs are routable
(OrbStack/Docker Desktop with host networking) or inside the compose network:

    python3 scripts/cluster_ws_fanout.py \
        --api http://localhost:18000 \
        --recv ws://<zim-c-ip>:10001 \
        --sender ws://<zim-a-ip>:10001 \
        --direct-api http://<zim-a-ip>:10000

Flow:
  1. register/login two users through the load balancer (`--api`);
  2. make them friends;
  3. connect the receiver (B) to one replica and the sender (A) to another;
  4. POST /msg/send_msg through the load balancer N times;
  5. assert B receives every message, and report the replica that served each
     POST (nginx `X-Zim-Upstream` header). A receipt while the POST was served
     by a different replica is direct cross-replica fanout evidence.

The assertion is strict: every message must arrive on B. `cross_replica`
counts the receipts where the serving replica differed from B's replica.
"""
import argparse
import base64
import json
import os
import socket
import struct
import sys
import time
import urllib.parse
import urllib.request

PASSWORD = "test1234"


def post_json(base, path, payload, token=None, timeout=15):
    headers = {"Content-Type": "application/json"}
    if token:
        headers["token"] = token
    req = urllib.request.Request(
        base.rstrip("/") + path,
        data=json.dumps(payload).encode(),
        headers=headers,
    )
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        body = json.loads(resp.read())
        upstream = resp.headers.get("X-Zim-Upstream") or ""
    if body.get("errCode") not in (0, None):
        raise RuntimeError(f"{path}: {body.get('errCode')} {body.get('errMsg')}")
    return body, upstream


def register_login(base, uid):
    try:
        post_json(base, "/account/register", {"platform": 1, "user": {
            "nickname": uid, "password": PASSWORD, "account": uid}})
    except Exception:
        pass  # already registered (re-run)
    body, _ = post_json(base, "/account/login",
                        {"account": uid, "password": PASSWORD, "platform": 1})
    return body["data"]["imToken"]


def make_friends(base, a, b, token_a, token_b):
    try:
        post_json(base, "/friend/add_friend", {"fromUserID": a, "toUserID": b, "reqMsg": "cluster"}, token_a)
        post_json(base, "/friend/add_friend_response",
                  {"fromUserID": a, "toUserID": b, "handleResult": 1}, token_b)
    except Exception as exc:  # friendship may already exist on a re-run
        print(f"warn: friend setup: {exc}", file=sys.stderr)


class WSConn:
    """WebSocket client with a buffered reader.

    The server sends its 2100 ServerConfig frame immediately after the 101
    response, often in the same TCP segment. Any bytes read past the handshake
    header terminator are the start of a frame and must be kept, or the frame
    stream is misaligned and pushes are silently dropped.
    """

    def __init__(self, sock, leftover=b""):
        self.sock = sock
        self.buf = bytearray(leftover)

    def _read_exact(self, n, timeout):
        self.sock.settimeout(timeout)
        while len(self.buf) < n:
            chunk = self.sock.recv(65536)
            if not chunk:
                raise RuntimeError("closed mid-frame")
            self.buf += chunk
        out = bytes(self.buf[:n])
        del self.buf[:n]
        return out

    def send_text(self, text):
        payload = text.encode()
        header = bytearray([0x81])
        if len(payload) < 126:
            header.append(0x80 | len(payload))
        else:
            header.append(0x80 | 126)
            header += struct.pack(">H", len(payload))
        mask = os.urandom(4)
        header += mask
        self.sock.sendall(bytes(header) + bytes(b ^ mask[i % 4] for i, b in enumerate(payload)))

    def recv_frame(self, timeout):
        first = self._read_exact(2, timeout)
        opcode = first[0] & 0x0F
        length = first[1] & 0x7F
        if length == 126:
            length = struct.unpack(">H", self._read_exact(2, timeout))[0]
        elif length == 127:
            length = struct.unpack(">Q", self._read_exact(8, timeout))[0]
        payload = self._read_exact(length, timeout)
        return opcode, payload

    def close(self):
        try:
            self.sock.close()
        except Exception:
            pass


def ws_connect(ws_url, uid, token, path="/"):
    parsed = urllib.parse.urlparse(ws_url)
    host = parsed.hostname
    port = parsed.port or 80
    sock = socket.create_connection((host, port), timeout=10)
    key = base64.b64encode(os.urandom(16)).decode()
    target = f"{path}?sendID={uid}&token={token}&platformID=1"
    sock.sendall((
        f"GET {target} HTTP/1.1\r\n"
        f"Host: {host}:{port}\r\n"
        "Upgrade: websocket\r\nConnection: Upgrade\r\n"
        f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n"
    ).encode())
    resp = b""
    while b"\r\n\r\n" not in resp:
        chunk = sock.recv(4096)
        if not chunk:
            raise RuntimeError("handshake closed")
        resp += chunk
    head, _, rest = resp.partition(b"\r\n\r\n")
    status = head.split(b"\r\n", 1)[0]
    if b" 101 " not in status:
        raise RuntimeError(status.decode(errors="replace"))
    return WSConn(sock, rest)


def maxseq_payload(uid):
    raw = uid.encode()
    data = b"\x0a" + bytes([len(raw)]) + raw
    return json.dumps({"reqIdentifier": 1001, "sendID": uid,
                       "data": base64.b64encode(data).decode()})


def drain_until(sock, markers, deadline):
    """Read frames until every marker is seen or the deadline passes."""
    seen = set()
    while time.time() < deadline and len(seen) < len(markers):
        try:
            opcode, payload = sock.recv_frame(max(0.1, deadline - time.time()))
        except socket.timeout:
            continue
        except Exception as exc:  # noqa: BLE001
            raise RuntimeError(f"recv failed: {exc}")
        if opcode == 0x9:  # ping -> pong (masked client frame)
            sock.sock.sendall(bytes([0x8A, 0x80]) + os.urandom(4))
            continue
        if opcode == 0x8:
            raise RuntimeError("server closed the socket")
        if opcode == 0x2:
            blob = payload
        elif opcode == 0x1:
            # Legacy (non-GOB) clients get pushes wrapped in JSON with the
            # protobuf body base64-encoded:
            #   {"reqIdentifier":2001,"data":"<base64 PushMessages>"}
            try:
                obj = json.loads(payload)
            except ValueError:
                continue
            blob = payload
            if obj.get("reqIdentifier") in (2001, 2101) and obj.get("data"):
                blob = base64.b64decode(obj["data"])
        else:
            continue
        for marker in markers:
            if marker.encode() in blob:
                seen.add(marker)
    return seen


def ip_map(hosts):
    out = {}
    for h in hosts:
        try:
            out[socket.gethostbyname(h)] = h
        except OSError:
            pass
    return out


def label(upstream, names):
    if not upstream:
        return ""
    ip = upstream.split(":")[0]
    return names.get(ip, upstream)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--api", default="http://nginx", help="load balancer base URL")
    ap.add_argument("--recv", default="ws://zim-c:10001",
                    help="WS URL of the replica the receiver connects to")
    ap.add_argument("--sender", default="ws://zim-a:10001",
                    help="WS URL of the replica the sender connects to")
    ap.add_argument("--ws-path", default="/", help="WS handshake path (default /)")
    ap.add_argument("--sends", type=int, default=9, help="messages to send via the LB")
    ap.add_argument("--direct-api", default="",
                    help="optional direct replica base URL (e.g. http://zim-a:10000) "
                         "for a deterministic cross-replica send")
    ap.add_argument("--tag", default=str(int(time.time())))
    args = ap.parse_args()

    names = ip_map(["zim-a", "zim-b", "zim-c"])
    recv_ip = socket.gethostbyname(urllib.parse.urlparse(args.recv).hostname or "")
    recv_name = names.get(recv_ip, recv_ip)
    direct_ip = socket.gethostbyname(urllib.parse.urlparse(args.direct_api).hostname) if args.direct_api else ""

    a = f"fan_a_{args.tag}"
    b = f"fan_b_{args.tag}"
    token_a = register_login(args.api, a)
    token_b = register_login(args.api, b)
    make_friends(args.api, a, b, token_a, token_b)

    sock_a = ws_connect(args.sender, a, token_a, args.ws_path)
    sock_b = ws_connect(args.recv, b, token_b, args.ws_path)
    for sock, uid in ((sock_a, a), (sock_b, b)):
        try:
            sock.send_text(maxseq_payload(uid))
        except Exception:
            pass

    markers = [f"cluster-fanout-{args.tag}-{i}" for i in range(args.sends)]
    plan = [(m, args.api) for m in markers]
    if args.direct_api:
        # Deterministic variant: POST straight to the sender's replica.
        plan.append((f"cluster-fanout-{args.tag}-direct", args.direct_api))
    all_markers = [m for m, _ in plan]

    served = []
    for marker, base in plan:
        body, upstream = post_json(base, "/msg/send_msg", {
            "sendID": a, "recvID": b, "sessionType": 1,
            "contentType": 101,
            "content": json.dumps({"content": marker}),
        }, token_a)
        served.append({
            "marker": marker,
            "via": "lb" if base == args.api else "direct",
            "upstream": label(upstream, names) or (names.get(direct_ip, direct_ip) if base != args.api else ""),
            "upstream_ip": (upstream.split(":")[0] if upstream else (direct_ip if base != args.api else "")),
        })
        time.sleep(0.02)

    seen = drain_until(sock_b, all_markers, time.time() + 15)
    for sock in (sock_a, sock_b):
        sock.close()

    messages = []
    cross = 0
    for item in served:
        got = item["marker"] in seen
        via_ip = item["upstream_ip"]
        crossed = got and via_ip != "" and via_ip != recv_ip
        if crossed:
            cross += 1
        item.pop("upstream_ip", None)
        messages.append({**item, "received": got, "cross_replica": crossed})

    summary = {
        "sender": a,
        "receiver": b,
        "sender_replica": names.get(socket.gethostbyname(urllib.parse.urlparse(args.sender).hostname or ""), ""),
        "receiver_replica": recv_name,
        "sent": len(all_markers),
        "received": len(seen),
        "missing": [m for m in all_markers if m not in seen],
        "cross_replica_receipts": cross,
        "messages": messages,
        "ok": len(seen) == len(all_markers) and cross > 0,
    }
    print(json.dumps(summary, indent=2))
    return 0 if summary["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())
