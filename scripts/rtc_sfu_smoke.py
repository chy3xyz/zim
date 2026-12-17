#!/usr/bin/env python3
"""RTC media-plane smoke probe (fake SFU harness, scripts/fake_sfu.py).

Scenario:
  1. Host creates + joins a meeting with [rtc] SFU configured; the fake
     SFU must see CreateRoom with a valid roomCreate admin JWT, and the
     join response must carry a verifiable LiveKit-style access token
     (HS256/fakesecret, iss, room grant, publish rights, sfuUrl).
  2. A correctly LiveKit-signed participant_joined webhook relays a
     1004/2001 roster signal to the other WS client.
  3. A wrongly-signed webhook is rejected (401) and relays nothing.
  4. A static-secret participant_left webhook relays likewise.
  5. Meeting close reaches the fake as DeleteRoom (roomCreate grant).
  6. A second room's room_finished webhook relays to its member.

Usage: rtc_sfu_smoke.py <api_port> <ws_port> <fake_base> <calls_file>
Exit 1 on any failed assertion. Stdlib only.
"""
import base64
import hashlib
import hmac
import json
import os
import socket
import sys
import time
import urllib.request
import urllib.error

sys.path.insert(0, os.path.join(os.path.dirname(__file__)))
from ws_smoke import ws_connect, ws_send_text, ws_recv_text  # noqa: E402

API = int(sys.argv[1]) if len(sys.argv) > 1 else 10000
WS = int(sys.argv[2]) if len(sys.argv) > 2 else 10001
FAKE = (sys.argv[3] if len(sys.argv) > 3 else "http://127.0.0.1:18080").rstrip("/")
CALLS_FILE = sys.argv[4] if len(sys.argv) > 4 else "/tmp/zim-fake-sfu-calls.jsonl"
FAKE_SECRET = os.environ.get("FAKE_SFU_SECRET", "fakesecret")
STAMP = str(os.getpid())


def http_post(port, path, tok, body):
    req = urllib.request.Request(
        "http://localhost:%d%s" % (port, path), json.dumps(body).encode(),
        headers={"Content-Type": "application/json", "token": tok})
    with urllib.request.urlopen(req, timeout=15) as resp:
        return json.load(resp)


def login(uid):
    try:
        http_post(API, "/account/register", "", {"platform": 1, "user": {
            "nickname": uid, "account": uid, "password": "test1234"}})
    except Exception:
        pass
    return http_post(API, "/account/login", "", {
        "account": uid, "password": "test1234", "platform": 1})["data"]["imToken"]


def upsert_ok(resp, what):
    if resp.get("errCode") != 0:
        print(f"FAIL {what}: {resp}")
        sys.exit(1)
    return resp["data"]


def b64url_decode(s):
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))


def verify_token(token, expect_sub, expect_room):
    parts = token.split(".")
    assert len(parts) == 3, f"token segments {len(parts)}"
    signing_input = f"{parts[0]}.{parts[1]}".encode()
    expected = hmac.new(FAKE_SECRET.encode(), signing_input, hashlib.sha256).digest()
    got = base64.urlsafe_b64encode(expected).rstrip(b"=").decode()
    assert hmac.compare_digest(got, parts[2]), "token signature mismatch"
    claims = json.loads(b64url_decode(parts[1]))
    assert claims["iss"] == "fakekey", claims
    assert claims["sub"] == expect_sub, claims
    assert claims["exp"] > claims["nbf"], claims
    video = claims["video"]
    assert video["room"] == expect_room, video
    assert video["roomJoin"] is True, video
    assert video["canPublish"] is True, video
    assert video["canSubscribe"] is True, video
    return claims


def fake_calls():
    out = []
    try:
        with open(CALLS_FILE) as f:
            for line in f:
                line = line.strip()
                if line:
                    out.append(json.loads(line))
    except FileNotFoundError:
        pass
    return out


def find_call(path_suffix, name=None):
    for c in fake_calls():
        if c["path"].endswith(path_suffix) and (name is None or c["body"].get("name") == name or c["body"].get("room") == name):
            return c
    return None


def control_webhook(mode, body):
    req = urllib.request.Request(
        FAKE + "/control/webhook",
        data=json.dumps({"mode": mode, "body": body,
                         "zim_url": f"http://127.0.0.1:{API}"}).encode(),
        method="POST", headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=15) as resp:
        return json.load(resp)


def recv_marker(sock, marker, timeout=10):
    """Read text frames until one's decoded data contains marker (bytes)."""
    deadline = time.time() + timeout
    sock.settimeout(2)
    while time.time() < deadline:
        try:
            text = ws_recv_text(sock)
        except (socket.timeout, OSError, RuntimeError):
            continue
        if marker.decode() in text:
            return True
        try:
            obj = json.loads(text)
            raw = base64.b64decode(obj.get("data") or "")
            if marker in raw:
                return True
        except Exception:
            continue
    return False


def connect_ws(uid, tok):
    sock = ws_connect("localhost", WS, f"sendID={uid}&token={tok}&platformID=1")
    sock.settimeout(2)
    return sock


def main():
    uid_a = f"rtcsfu_a_{STAMP}"
    uid_b = f"rtcsfu_b_{STAMP}"
    tok_a = login(uid_a)
    tok_b = login(uid_b)

    room = upsert_ok(http_post(API, "/rtc-meeting/create", tok_a,
                               {"hostUserID": uid_a, "meetingName": "sfu smoke"}),
                     "create")["roomID"]
    call = find_call("CreateRoom", room)
    assert call is not None, "fake SFU never saw CreateRoom"
    assert call["jwt_valid"] and (call["video"] or {}).get("roomCreate") is True, call
    print("CreateRoom at fake SFU with valid roomCreate grant")

    joined_a = upsert_ok(http_post(API, "/rtc-meeting/join", tok_a,
                                   {"roomID": room, "userID": uid_a}), "join A")
    assert joined_a["sfuUrl"] == FAKE, joined_a
    assert joined_a["role"] == "host", joined_a
    verify_token(joined_a["sfuToken"], uid_a, room)
    print("host join token verified (iss/sub/room grants/exp)")

    joined_b = upsert_ok(http_post(API, "/rtc-meeting/join", tok_b,
                                   {"roomID": room, "userID": uid_b}), "join B")
    verify_token(joined_b["sfuToken"], uid_b, room)
    print("participant join token verified")

    # C never HTTP-joins: it "joins the SFU" purely via webhook, which is
    # the relay path under test (HTTP-joined members are already-present
    # rows, and planWebhook correctly suppresses their joined replay).
    uid_c = f"rtcsfu_c_{STAMP}"
    tok_c = login(uid_c)

    sock_a = connect_ws(uid_a, tok_a)
    sock_b = connect_ws(uid_b, tok_b)
    sock_c = connect_ws(uid_c, tok_c)

    # LiveKit-signed join webhook -> relay to the other member (1004/2001).
    resp = control_webhook("livekit", {
        "event": "participant_joined",
        "room": {"sid": "RM_fake", "name": room},
        "participant": {"identity": uid_c},
    })
    assert resp["zim_status"] == 200, resp
    assert recv_marker(sock_a, b"rtc_participant_joined"), "joined relay missing on A"
    print("livekit-signed participant_joined relayed to peer")

    # Wrongly-signed webhook: rejected (envelope errCode 401), nothing relayed.
    resp = control_webhook("bad", {
        "event": "participant_left",
        "room": {"name": room},
        "participant": {"identity": uid_c},
    })
    bad_err = json.loads(resp["zim_body"]).get("errCode")
    assert bad_err == 401, resp
    assert not recv_marker(sock_a, b"rtc_participant_left", timeout=3), \
        "bad-signature webhook must not relay"
    print("bad-signature webhook rejected (401, no relay)")

    # Static-secret left webhook -> relay.
    resp = control_webhook("static", {
        "event": "participant_left",
        "roomID": room,
        "userID": uid_c,
    })
    assert resp["zim_status"] == 200, resp
    assert recv_marker(sock_a, b"rtc_participant_left"), "left relay missing on A"
    print("static-secret participant_left relayed")

    # Close reaches the fake as DeleteRoom with a valid roomCreate grant.
    upsert_ok(http_post(API, "/rtc-meeting/close", tok_a,
                        {"roomID": room, "userID": uid_a}), "close")
    call = find_call("DeleteRoom", room)
    assert call is not None, "fake SFU never saw DeleteRoom"
    assert call["jwt_valid"] and (call["video"] or {}).get("roomCreate") is True, call
    print("DeleteRoom at fake SFU with valid roomCreate grant")

    # Second room: room_finished relays to members.
    room2 = upsert_ok(http_post(API, "/rtc-meeting/create", tok_a,
                                {"hostUserID": uid_a, "meetingName": "sfu smoke 2"}),
                      "create2")["roomID"]
    upsert_ok(http_post(API, "/rtc-meeting/join", tok_a,
                        {"roomID": room2, "userID": uid_a}), "join room2")
    resp = control_webhook("livekit", {
        "event": "room_finished",
        "room": {"sid": "RM_fake2", "name": room2},
    })
    assert resp["zim_status"] == 200, resp
    assert recv_marker(sock_a, b"rtc_room_finished"), "finished relay missing on A"
    print("room_finished relayed to members")

    sock_a.close()
    sock_b.close()
    sock_c.close()
    print("RTC SFU SMOKE PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
