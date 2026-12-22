#!/usr/bin/env python3
"""Load test for zim: HTTP message throughput + WebSocket handshake/1001.

Standard library only. Run against a disposable database — it creates users.

    python3 scripts/load_test.py --users 20 --seconds 10 --conns 200

Output is a JSON summary (throughput + p50/p95/p99), suitable for a CI artifact.
"""
import argparse
import base64
import resource
import json
import os
import socket
import struct
import threading
import time
from collections import Counter
import urllib.request

HOST = "127.0.0.1"

# The WS phase keeps every socket open; the default 256 fd limit would fail
# around ~160 connections and look like a server problem.
try:
    resource.setrlimit(resource.RLIMIT_NOFILE, (4096, 4096))
except (ValueError, OSError):
    pass


class RateLimitError(RuntimeError):
    """Per-IP auth rate limit rejected a credential endpoint (errCode 429)."""


def is_rate_limit_error(code, msg):
    if code in (429, "429"):
        return True
    return isinstance(msg, str) and "too many requests" in msg.lower()


def post(api, path, payload, token=None, timeout=10):
    req = urllib.request.Request(
        f"http://{HOST}:{api}{path}",
        data=json.dumps(payload).encode(),
        headers={"Content-Type": "application/json", **({"token": token} if token else {})},
    )
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        body = json.loads(resp.read())
    code = body.get("errCode")
    if code not in (0, None):
        msg = body.get("errMsg")
        if is_rate_limit_error(code, msg):
            raise RateLimitError(
                f"{path}: {code} {msg} — per-IP auth rate limit hit (default "
                f"[auth] ip_rate_limit=60 per IP per window). Run the benchmark via "
                f"scripts/bench_http.sh (starts an isolated server with the limit "
                f"disabled locally) or lower --users so fewer accounts are registered "
                f"from this IP.")
        raise RuntimeError(f"{path}: {code} {msg}")
    return body


def register_login(api, uid):
    try:
        post(api, "/account/register", {"platform": 1, "user": {
            "nickname": uid, "password": "test1234", "account": uid}})
    except RateLimitError:
        raise
    except Exception:
        pass
    body = post(api, "/account/login", {"account": uid, "password": "test1234", "platform": 1})
    return body["data"]["imToken"]


def make_friends(api, a, b, token_a, token_b):
    post(api, "/friend/add_friend", {"fromUserID": a, "toUserID": b, "reqMsg": "load"}, token_a)
    post(api, "/friend/add_friend_response",
         {"fromUserID": a, "toUserID": b, "handleResult": 1}, token_b)


def ws_connect(ws_port, uid, token):
    sock = socket.create_connection((HOST, ws_port), timeout=10)
    key = base64.b64encode(os.urandom(16)).decode()
    sock.sendall((
        f"GET /?sendID={uid}&token={token}&platformID=1 HTTP/1.1\r\n"
        f"Host: {HOST}:{ws_port}\r\n"
        "Upgrade: websocket\r\nConnection: Upgrade\r\n"
        f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n"
    ).encode())
    resp = b""
    while b"\r\n\r\n" not in resp:
        chunk = sock.recv(4096)
        if not chunk:
            raise RuntimeError("handshake closed")
        resp += chunk
    if b" 101 " not in resp.split(b"\r\n", 1)[0]:
        raise RuntimeError(resp.split(b"\r\n", 1)[0].decode(errors="replace"))
    return sock


def ws_send_text(sock, text):
    payload = text.encode()
    header = bytearray([0x81])
    if len(payload) < 126:
        header.append(0x80 | len(payload))
    else:
        header.append(0x80 | 126)
        header += struct.pack(">H", len(payload))
    mask = os.urandom(4)
    header += mask
    sock.sendall(bytes(header) + bytes(b ^ mask[i % 4] for i, b in enumerate(payload)))


def ws_recv(sock):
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
            raise RuntimeError("closed mid-frame")
        payload += chunk
    return opcode, payload


def maxseq_payload(uid):
    # protobuf GetMaxSeqReq{ user_id = 1 }
    raw_uid = uid.encode()
    data = b"\x0a" + bytes([len(raw_uid)]) + raw_uid
    return json.dumps({
        "reqIdentifier": 1001,
        "sendID": uid,
        "data": base64.b64encode(data).decode(),
    })


def percentile(values, p):
    if not values:
        return 0.0
    ordered = sorted(values)
    idx = min(len(ordered) - 1, int(len(ordered) * p))
    return ordered[idx]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="127.0.0.1",
                    help="target host for HTTP and WS (default 127.0.0.1; set a "
                         "container IP to hit one replica directly)")
    ap.add_argument("--api", type=int, default=10000)
    ap.add_argument("--ws", type=int, default=10001)
    ap.add_argument("--users", type=int, default=20)
    ap.add_argument("--seconds", type=float, default=10.0)
    ap.add_argument("--conns", type=int, default=150)
    ap.add_argument("--ws-rate", type=float, default=20.0,
                    help="handshakes per second (server limit is 30/s per IP)")
    ap.add_argument("--threads", type=int, default=0)
    ap.add_argument("--reuse-users", action="store_true",
                    help="reuse a stable user set across runs (soak loops) instead of "
                         "creating a fresh timestamped set every iteration")
    ap.add_argument("--tag", default="",
                    help="stable suffix for --reuse-users (default: current ms timestamp)")
    ap.add_argument("--hold", type=float, default=0.0,
                    help="keep the WS sockets open this many seconds after the ramp "
                         "(lets a sidecar scrape per-instance connection counts)")
    ap.add_argument("--mode", choices=("single", "group"), default="single",
                    help="send phase mode: single = pair chat (default), "
                         "group = all users in one group (fan-out hot path)")
    args = ap.parse_args()
    global HOST
    HOST = args.host
    users = max(2, args.users - (args.users % 2))

    stamp = args.tag or str(int(time.time() * 1000))
    ids = [f"load_{stamp}_{i}" for i in range(users)]
    tokens = {}
    for uid in ids:
        tokens[uid] = register_login(args.api, uid)
    pairs = [(ids[i], ids[i + 1]) for i in range(0, users, 2)]
    gid = None
    if args.mode == "group":
        body = post(args.api, "/group/create_group", {
            "groupName": f"bench_group_{stamp}",
            "creatorUserID": ids[0],
            "memberUserIDs": ids[1:],
        }, tokens[ids[0]])
        data = body.get("data")
        gid = data.get("groupID") if isinstance(data, dict) else None
        if not gid:
            raise RuntimeError(f"/group/create_group: missing data.groupID in response: {body}")
    else:
        for a, b in pairs:
            try:
                make_friends(args.api, a, b, tokens[a], tokens[b])
            except Exception:
                # A soak iteration reuses the same users: the friendship already
                # exists, and add_friend/add_friend_response may reject a repeat.
                # Fresh-user mode keeps the strict behaviour.
                if not args.reuse_users:
                    raise

    # ── HTTP send throughput ──────────────────────────────────────────────
    latencies = []
    errors = [0]
    error_kinds = Counter()
    lock = threading.Lock()
    deadline = time.time() + args.seconds
    workers = args.threads or len(pairs)

    def sender(pair):
        a, b = pair
        n = 0
        while time.time() < deadline:
            started = time.perf_counter()
            try:
                post(args.api, "/msg/send_msg", {
                    "sendID": a, "recvID": b, "sessionType": 1,
                    "contentType": 101, "content": json.dumps({"content": "load"}),
                }, tokens[a])
            except Exception as exc:  # noqa: BLE001 - report, do not abort the run
                with lock:
                    errors[0] += 1
                    error_kinds[type(exc).__name__ + ": " + str(exc)[:80]] += 1
                continue
            elapsed = (time.perf_counter() - started) * 1000
            with lock:
                latencies.append(elapsed)
            n += 1
        return n

    def group_sender(uid):
        n = 0
        while time.time() < deadline:
            started = time.perf_counter()
            try:
                post(args.api, "/msg/send_msg", {
                    "sendID": uid, "recvID": "", "groupID": gid, "sessionType": 2,
                    "contentType": 101, "content": json.dumps({"content": "load"}),
                }, tokens[uid])
            except Exception as exc:  # noqa: BLE001 - report, do not abort the run
                with lock:
                    errors[0] += 1
                    error_kinds[type(exc).__name__ + ": " + str(exc)[:80]] += 1
                continue
            elapsed = (time.perf_counter() - started) * 1000
            with lock:
                latencies.append(elapsed)
            n += 1
        return n

    if args.mode == "group":
        threads = [threading.Thread(target=group_sender, args=(ids[i % len(ids)],))
                   for i in range(workers)]
    else:
        threads = [threading.Thread(target=sender, args=(pairs[i % len(pairs)],))
                   for i in range(workers)]
    started_all = time.perf_counter()
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    wall = time.perf_counter() - started_all

    # ── WS handshake + 1001 round-trip ────────────────────────────────────
    # One connection per user: the default login policy kicks a second
    # same-platform connection, which would look like a handshake failure.
    ws_ids = list(ids)
    while len(ws_ids) < args.conns:
        uid = f"loadws_{stamp}_{len(ws_ids)}"
        tokens[uid] = register_login(args.api, uid)
        ws_ids.append(uid)

    ws_latencies = []
    ws_errors = 0
    ws_error_kinds = Counter()
    sockets = []
    interval = 1.0 / args.ws_rate if args.ws_rate > 0 else 0.0
    for i in range(args.conns):
        if interval:
            time.sleep(interval)
        uid = ws_ids[i]
        started = time.perf_counter()
        try:
            sock = ws_connect(args.ws, uid, tokens[uid])
            ws_send_text(sock, maxseq_payload(uid))
            # The legacy JSON path also receives 2100 ServerConfig first;
            # wait for the 1001 response itself.
            for _ in range(5):
                opcode, payload = ws_recv(sock)
                if opcode == 0x1 and b'"reqIdentifier":1001' in payload:
                    break
            else:
                raise RuntimeError("no 1001 response")
            ws_latencies.append((time.perf_counter() - started) * 1000)
            sockets.append(sock)
        except Exception as exc:  # noqa: BLE001
            ws_errors += 1
            ws_error_kinds[type(exc).__name__ + ": " + str(exc)[:100]] += 1
    # Hold the sockets open so an operator can scrape per-instance
    # `zim_ws_connections` while the LB-distributed set is live.
    if args.hold > 0 and sockets:
        time.sleep(args.hold)
    for sock in sockets:
        try:
            sock.close()
        except Exception:
            pass

    summary = {
        "mode": args.mode,
        "users": users,
        "reuse_users": args.reuse_users,
        "tag": stamp,
        "seconds": round(wall, 3),
        "http": {
            "sent": len(latencies),
            "errors": errors[0],
            "error_kinds": dict(error_kinds.most_common(5)),
            "ops_per_sec": round(len(latencies) / wall, 1) if wall else 0,
            "p50_ms": round(percentile(latencies, 0.50), 2),
            "p95_ms": round(percentile(latencies, 0.95), 2),
            "p99_ms": round(percentile(latencies, 0.99), 2),
        },
        "ws": {
            "ok": len(ws_latencies),
            "errors": ws_errors,
            "error_kinds": dict(ws_error_kinds.most_common(5)),
            "p50_ms": round(percentile(ws_latencies, 0.50), 2),
            "p95_ms": round(percentile(ws_latencies, 0.95), 2),
            "p99_ms": round(percentile(ws_latencies, 0.99), 2),
        },
    }
    if gid:
        summary["group_id"] = gid
    print(json.dumps(summary, indent=2))


if __name__ == "__main__":
    main()
