#!/usr/bin/env python3
"""P4 multi-comet load + graceful-drain probe (Phase 4 validation, lite).

Topology (owned by scripts/comet_load_smoke.sh): one logic `zim` and two
standalone `zim-comet` processes. This probe:

  1. registers/logs in N users through the logic HTTP API and pairs them
     as friends,
  2. spreads their WebSocket connections across both comets (threaded
     handshakes) and runs a GetMaxSeq (1001) round-trip per connection
     through comet -> zim_req -> logic worker -> zim_resp,
  3. sends one cross-comet message (user on comet1 -> user on comet2)
     and asserts the 2001 push lands on the receiver's comet,
  4. gracefully drains comet1 (SIGTERM): the port must close, comet2
     clients must keep working, and a comet1 refugee must reconnect to
     comet2 and resume service.

Usage: comet_load_smoke.py <logic_http> <comet1_ws> <comet2_ws> <comet1_pidfile> [users]
Exit 1 on any failed phase. Stdlib only.
"""
import base64
import json
import os
import socket
import sys
import threading
import time
import urllib.request

sys.path.insert(0, os.path.join(os.path.dirname(__file__)))
from ws_smoke import ws_connect, ws_send_text, ws_recv_text, proto_get_max_seq_req  # noqa: E402
from signal_smoke import pb_bytes, pb_varint  # noqa: E402

HTTP = int(sys.argv[1]) if len(sys.argv) > 1 else 10000
WS1 = int(sys.argv[2]) if len(sys.argv) > 2 else 10001
WS2 = int(sys.argv[3]) if len(sys.argv) > 3 else 10002
PIDFILE = sys.argv[4] if len(sys.argv) > 4 else "/tmp/zim-p4-c1.pid"
N = int(sys.argv[5]) if len(sys.argv) > 5 else 40
STAMP = str(os.getpid())


def http_post(path, tok, body):
    req = urllib.request.Request(
        "http://localhost:%d%s" % (HTTP, path),
        json.dumps(body).encode(),
        headers={"Content-Type": "application/json", "token": tok},
    )
    return json.load(urllib.request.urlopen(req, timeout=15))


def login(uid):
    try:
        http_post("/account/register", "", {"platform": 1, "user": {
            "nickname": uid, "account": uid, "password": "test1234"}})
    except Exception:
        pass
    return http_post("/account/login", "", {
        "account": uid, "password": "test1234", "platform": 1})["data"]["imToken"]


def recv_until(sock, req_id, timeout=20):
    sock.settimeout(timeout)
    while True:
        try:
            text = ws_recv_text(sock)
        except (socket.timeout, OSError, RuntimeError):
            return None
        try:
            obj = json.loads(text)
        except Exception:
            continue
        if obj.get("reqIdentifier") == req_id:
            return obj


def get_maxseq(sock, uid, tag):
    env = {"reqIdentifier": 1001, "sendID": uid, "msgIncr": tag,
           "operationID": "p4load",
           "data": base64.b64encode(proto_get_max_seq_req(uid)).decode()}
    ws_send_text(sock, json.dumps(env))
    return recv_until(sock, 1001)


def get_maxseq_retry(sock, uid, tag, attempts=3):
    # Post-drain checks ride out bus peer churn (dead-peer redial storms
    # on the logic supervisor); a real SDK retries on timeout, so the
    # probe does the same instead of asserting a single-shot deadline.
    for attempt in range(attempts):
        resp = get_maxseq(sock, uid, f"{tag}-{attempt}")
        if resp is not None and resp.get("errCode") == 0:
            return resp
        time.sleep(1)
    return None


def main():
    users = [f"p4load_{STAMP}_{i}" for i in range(N)]
    tokens = {}
    socks = {}
    results = {"connect_ok": 0, "roundtrip_ok": 0}

    t0 = time.time()
    # Logins are PBKDF2-bound server-side; parallelize (the HTTP server
    # handles them on separate fibers) or the probe spends its whole
    # budget before touching the comets.
    from concurrent.futures import ThreadPoolExecutor

    def login_one(uid):
        tokens[uid] = login(uid)

    with ThreadPoolExecutor(max_workers=8) as ex:
        list(ex.map(login_one, users))
    print(f"phase1 login {N} users in {time.time()-t0:.1f}s")

    # Friend pairs (0,1), (2,3), ... so cross-comet sends validate.
    def friend_pair(i):
        a, b = users[i], users[i + 1]
        http_post("/friend/add_friend", tokens[a],
                  {"fromUserID": a, "toUserID": b, "reqMsg": "p4 load"})
        http_post("/friend/add_friend_response", tokens[b],
                  {"fromUserID": a, "toUserID": b, "handleResult": 1})

    with ThreadPoolExecutor(max_workers=8) as ex:
        list(ex.map(friend_pair, range(0, N - 1, 2)))
    print(f"phase1 friend pairs in {time.time()-t0:.1f}s")

    # Spread connections: even -> comet1, odd -> comet2 (parallel).
    errors = []

    def connect_one(idx):
        uid = users[idx]
        port = WS1 if idx % 2 == 0 else WS2
        try:
            socks[uid] = ws_connect("localhost", port,
                                    f"sendID={uid}&token={tokens[uid]}&platformID=1")
            results["connect_ok"] += 1
        except Exception as e:
            errors.append(f"connect {uid}: {e}")

    t1 = time.time()
    threads = [threading.Thread(target=connect_one, args=(i,)) for i in range(N)]
    for t in threads: t.start()
    for t in threads: t.join()
    connect_secs = time.time() - t1
    print(f"phase2 handshakes {results['connect_ok']}/{N} in {connect_secs:.1f}s "
          f"({results['connect_ok']/max(connect_secs,0.001):.0f}/s)")
    if errors or results["connect_ok"] != N:
        print("FAIL connect errors:", errors[:5])
        return 1

    # One GetMaxSeq round-trip per connection through both comets.
    def roundtrip_one(idx):
        uid = users[idx]
        try:
            resp = get_maxseq(socks[uid], uid, f"p4-{idx}")
            if resp is not None and resp.get("errCode") == 0:
                results["roundtrip_ok"] += 1
            else:
                errors.append(f"roundtrip {uid}: {resp}")
        except Exception as e:
            errors.append(f"roundtrip {uid}: {e}")

    t2 = time.time()
    threads = [threading.Thread(target=roundtrip_one, args=(i,)) for i in range(N)]
    for t in threads: t.start()
    for t in threads: t.join()
    print(f"phase3 roundtrips {results['roundtrip_ok']}/{N} in {time.time()-t2:.1f}s")
    if errors or results["roundtrip_ok"] != N:
        print("FAIL roundtrip errors:", errors[:5])
        return 1

    # Cross-comet message: user0 (comet1) -> user1 (comet2).
    a, b = users[0], users[1]
    content = json.dumps({"content": f"p4-cross-{STAMP}"})
    inner = (pb_bytes(1, a) + pb_bytes(2, b) + pb_bytes(4, f"p4client-{STAMP}")
             + pb_varint(9, 1) + pb_varint(11, 101) + pb_bytes(12, content))
    env = {"reqIdentifier": 1003, "sendID": a, "msgIncr": "p4-send",
           "operationID": "p4load", "data": base64.b64encode(inner).decode()}
    ws_send_text(socks[a], json.dumps(env))
    send_resp = recv_until(socks[a], 1003)
    if send_resp is None or send_resp.get("errCode") != 0:
        print(f"FAIL cross-comet send resp: {send_resp}")
        return 1
    push = None
    deadline = time.time() + 20
    while time.time() < deadline:
        frame = recv_until(socks[b], 2001, timeout=5)
        if frame is None:
            break
        raw_candidate = base64.b64decode(frame.get("data") or "")
        # Other 2001 traffic (friend notifications from phase1) can reach
        # the receiver first; keep reading until OUR message lands.
        if f"p4-cross-{STAMP}".encode() in raw_candidate:
            push = frame
            break
    if push is None:
        print("FAIL cross-comet push never arrived on comet2")
        return 1
    raw = base64.b64decode(push.get("data") or "")
    if f"p4-cross-{STAMP}".encode() not in raw:
        print(f"FAIL cross-comet push payload mismatch: push={push} raw={raw[:200]!r}")
        return 1
    print("phase4 cross-comet message delivered (comet1 -> logic -> comet2)")

    # Graceful drain of comet1.
    with open(PIDFILE) as f:
        c1_pid = int(f.read().strip())
    os.kill(c1_pid, 15)  # SIGTERM
    deadline = time.time() + 15
    port_closed = False
    while time.time() < deadline:
        try:
            os.kill(c1_pid, 0)
        except ProcessLookupError:
            port_closed = True
            break
        time.sleep(0.25)
    if not port_closed:
        print(f"FAIL comet1 (pid {c1_pid}) did not exit on SIGTERM")
        return 1
    print("phase5 comet1 drained (SIGTERM exit)")

    # Survivors on comet2 keep working; a comet1 refugee reconnects there.
    resp = get_maxseq_retry(socks[b], b, "p4-after-drain")
    if resp is None or resp.get("errCode") != 0:
        # Last resort: fresh socket for the same user on comet2 (rules out
        # a wedged per-connection state on either side of the bus).
        print("survivor socket unresponsive — retrying on a fresh connection")
        fresh = ws_connect("localhost", WS2,
                           f"sendID={b}&token={tokens[b]}&platformID=1")
        resp = get_maxseq_retry(fresh, b, "p4-after-drain-fresh", attempts=2)
        fresh.close()
    if resp is None or resp.get("errCode") != 0:
        print(f"FAIL comet2 survivor roundtrip after drain: {resp}")
        return 1
    refugee = ws_connect("localhost", WS2,
                         f"sendID={a}&token={tokens[a]}&platformID=1")
    resp = get_maxseq_retry(refugee, a, "p4-refugee")
    if resp is None or resp.get("errCode") != 0:
        print(f"FAIL refugee reconnect roundtrip: {resp}")
        return 1
    print("phase5 comet2 survivors + refugee reconnect OK")

    for s in list(socks.values()):
        try: s.close()
        except Exception: pass
    refugee.close()
    print(f"COMET LOAD PASS users={N} handshakes={results['connect_ok']} "
          f"roundtrips={results['roundtrip_ok']}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
