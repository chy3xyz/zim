#!/usr/bin/env python3
"""Cross-comet RTC signaling scope smoke (Phase 3 follow-up).

Topology (owned by scripts/bus_cluster_smoke.sh): instance A terminates
the host + an outsider, instance B (the logic node) terminates the room
member. The host sends a 1004 SendSignalMsg on A; the frame is handled by
B's logic workers, and the captured peer frame must reach the member on B
via the `zim_signal` topic — while the outsider on A stays suppressed and
the host still gets its echo.

Usage: python3 scripts/signal_cross_smoke.py [httpA] [httpB] [wsA] [wsB]
Exit 1 on any assertion failure.
"""
import base64
import json
import os
import sys
import urllib.request

sys.path.insert(0, os.path.join(os.path.dirname(__file__)))
from signal_smoke import pb_bytes, pb_varint, recv_matching, drain_no_match  # noqa: E402
from ws_smoke import ws_connect, ws_send_text  # noqa: E402

HTTP_A = int(sys.argv[1]) if len(sys.argv) > 1 else 10000
HTTP_B = int(sys.argv[2]) if len(sys.argv) > 2 else 10100
WS_A = int(sys.argv[3]) if len(sys.argv) > 3 else 10001
WS_B = int(sys.argv[4]) if len(sys.argv) > 4 else 10101


def http_post(port, path, tok, body):
    req = urllib.request.Request(
        "http://localhost:%d%s" % (port, path),
        json.dumps(body).encode(),
        headers={"Content-Type": "application/json", "token": tok},
    )
    return json.load(urllib.request.urlopen(req, timeout=10))


def login(port, acct):
    try:
        http_post(port, "/account/register", "", {
            "platform": 1,
            "user": {"nickname": acct, "account": acct, "password": "test1234"},
        })
    except Exception:
        pass  # already registered from a previous run; login below is the check
    return http_post(port, "/account/login", "", {
        "account": acct, "password": "test1234", "platform": 1,
    })["data"]["imToken"]


def listen(ws_port, tok, uid):
    sock = ws_connect("localhost", ws_port, f"sendID={uid}&token={tok}&platformID=1")
    sock.settimeout(2)
    return sock


def main():
    a_tok = login(HTTP_A, "sigx_a")
    b_tok = login(HTTP_B, "sigx_b")
    c_tok = login(HTTP_A, "sigx_c")

    room = http_post(HTTP_A, "/rtc-meeting/create", a_tok, {
        "hostUserID": "sigx_a", "meetingName": "signal cross smoke",
    })["data"]["roomID"]
    http_post(HTTP_B, "/rtc-meeting/join", b_tok, {"roomID": room, "userID": "sigx_b"})

    sa = listen(WS_A, a_tok, "sigx_a")   # host on comet/instance A
    sb = listen(WS_B, b_tok, "sigx_b")   # member on instance B (remote logic)
    sc = listen(WS_A, c_tok, "sigx_c")   # outsider on A

    inner = pb_bytes(1, room) + pb_varint(2, 1) + pb_bytes(3, "sigx_a") + pb_bytes(4, "ready")
    sig = {"reqIdentifier": 1004, "sendID": "sigx_a",
           "data": base64.b64encode(inner).decode()}
    ws_send_text(sa, json.dumps(sig))

    b_got = recv_matching(sb, "1004")
    a_got = recv_matching(sa, "1004")
    ok_member = b_got is not None
    ok_echo = a_got is not None
    ok_outsider = drain_no_match(sc, "1004")

    print("cross-instance member received:", ok_member)
    print("outsider suppressed:", ok_outsider)
    print("sender echo received:", ok_echo)
    for s in (sa, sb, sc):
        s.close()
    try:
        http_post(HTTP_A, "/rtc-meeting/close", a_tok, {"roomID": room, "userID": "sigx_a"})
    except Exception:
        pass
    if not (ok_member and ok_outsider and ok_echo):
        raise SystemExit("SIGNAL CROSS SMOKE FAIL")


if __name__ == "__main__":
    main()
