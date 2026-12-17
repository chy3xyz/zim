#!/usr/bin/env python3
"""Object storage E2E against a real S3-compatible server (RustFS).

Boots the whole chain the Flutter client uses for media:
  login -> /object/auth_sign (PUT presign) -> PUT bytes to the S3 server
        -> /object/access_url (GET presign) -> GET bytes back identical
        -> /object/auth_sign (GET presign)  -> GET bytes back identical
        -> /object/auth_sign (DELETE)       -> GET now 404s

The bucket is ensured with a minimal SigV4 signer (stdlib only) so the
probe is self-contained. Credentials/endpoint come from the environment
(ZIM_S3_ACCESS_KEY / ZIM_S3_SECRET_KEY / ZIM_S3_ENDPOINT / ZIM_S3_BUCKET /
ZIM_S3_REGION), defaulting to the repo's local-dev values that match
scripts/object_smoke.sh's container.

Usage: python3 scripts/object_smoke.py [api_port]
Exit 1 on any failure.
"""
import hashlib
import hmac
import json
import os
import sys
import urllib.request
import urllib.error
from datetime import datetime, timezone

API = int(sys.argv[1]) if len(sys.argv) > 1 else 10000
AK = os.environ.get("ZIM_S3_ACCESS_KEY", "zim")
SK = os.environ.get("ZIM_S3_SECRET_KEY", "zim-secret")
ENDPOINT = os.environ.get("ZIM_S3_ENDPOINT", "localhost:9000")
BUCKET = os.environ.get("ZIM_S3_BUCKET", "zim-files")
REGION = os.environ.get("ZIM_S3_REGION", "us-east-1")


def sigv4_headers(method, path, payload=b""):
    now = datetime.now(timezone.utc)
    amzdate = now.strftime("%Y%m%dT%H%M%SZ")
    datestamp = now.strftime("%Y%m%d")
    payload_hash = hashlib.sha256(payload).hexdigest()
    signed = "host;x-amz-content-sha256;x-amz-date"
    canonical_headers = (
        f"host:{ENDPOINT}\n"
        f"x-amz-content-sha256:{payload_hash}\n"
        f"x-amz-date:{amzdate}\n"
    )
    canonical_request = "\n".join(
        [method, path, "", canonical_headers, signed, payload_hash])
    scope = f"{datestamp}/{REGION}/s3/aws4_request"
    string_to_sign = "\n".join([
        "AWS4-HMAC-SHA256", amzdate, scope,
        hashlib.sha256(canonical_request.encode()).hexdigest()])

    def sign(k, m):
        return hmac.new(k, m.encode(), hashlib.sha256).digest()

    kdate = sign(("AWS4" + SK).encode(), datestamp)
    kregion = sign(kdate, REGION)
    kservice = sign(kregion, "s3")
    ksigning = sign(kservice, "aws4_request")
    signature = hmac.new(ksigning, string_to_sign.encode(), hashlib.sha256).hexdigest()
    return {
        "Authorization": (
            f"AWS4-HMAC-SHA256 Credential={AK}/{scope}, "
            f"SignedHeaders={signed}, Signature={signature}"),
        "X-Amz-Date": amzdate,
        "X-Amz-Content-Sha256": payload_hash,
    }


def s3_request(method, path, payload=b""):
    req = urllib.request.Request(
        f"http://{ENDPOINT}{path}", data=payload if payload else None,
        method=method, headers=sigv4_headers(method, path, payload))
    try:
        with urllib.request.urlopen(req, timeout=15) as resp:
            return resp.status, resp.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()


def ensure_bucket():
    status, _ = s3_request("HEAD", f"/{BUCKET}")
    if status == 200:
        return
    status, body = s3_request("PUT", f"/{BUCKET}")
    if status not in (200, 409):
        print(f"FAIL create bucket {BUCKET}: HTTP {status} {body[:200]!r}")
        sys.exit(1)
    print(f"bucket {BUCKET} ensured (create HTTP {status})")


def http_post(path, tok, body):
    req = urllib.request.Request(
        "http://localhost:%d%s" % (API, path),
        json.dumps(body).encode(),
        headers={"Content-Type": "application/json", "token": tok})
    return json.load(urllib.request.urlopen(req, timeout=15))


def api_url(path, tok, body):
    resp = http_post(path, tok, body)
    if resp.get("errCode") != 0:
        print(f"FAIL {path}: {resp}")
        sys.exit(1)
    return resp["data"]["url"]


def http_bytes(url, method="GET", data=None):
    req = urllib.request.Request(url, data=data, method=method)
    with urllib.request.urlopen(req, timeout=15) as resp:
        return resp.status, resp.read()


def main():
    ensure_bucket()

    uid = f"objsmoke{os.getpid()}"
    try:
        http_post("/account/register", "", {"platform": 1, "user": {
            "nickname": "Object Smoke", "account": uid, "password": "test1234"}})
    except Exception:
        pass
    tok = http_post("/account/login", "", {
        "account": uid, "password": "test1234", "platform": 1})["data"]["imToken"]

    key = f"smoke/object-e2e-{os.getpid()}.bin"
    content = (b"zim-rustfs-e2e\x00\x01\x02" * 64) + f"pid={os.getpid()}".encode()

    put_url = api_url("/object/auth_sign", tok,
                      {"objectKey": key, "method": "PUT", "expirySeconds": 3600})
    status, _ = http_bytes(put_url, method="PUT", data=content)
    if status != 200:
        print(f"FAIL presigned PUT HTTP {status}")
        return 1
    print("presigned PUT ok")

    get_url = api_url("/object/access_url", tok,
                      {"objectKey": key, "expirySeconds": 3600})
    status, got = http_bytes(get_url)
    if status != 200 or got != content:
        print(f"FAIL access_url GET status={status} len={len(got)} want={len(content)}")
        return 1
    print("access_url GET bytes identical")

    sign_url = api_url("/object/auth_sign", tok,
                       {"objectKey": key, "method": "GET", "expirySeconds": 3600})
    status, got = http_bytes(sign_url)
    if status != 200 or got != content:
        print(f"FAIL auth_sign GET status={status} len={len(got)}")
        return 1
    print("auth_sign GET bytes identical")

    del_url = api_url("/object/auth_sign", tok,
                      {"objectKey": key, "method": "DELETE", "expirySeconds": 3600})
    status, _ = http_bytes(del_url, method="DELETE")
    if status not in (200, 204):
        print(f"FAIL presigned DELETE HTTP {status}")
        return 1
    try:
        http_bytes(get_url)
        print("FAIL object still readable after DELETE")
        return 1
    except urllib.error.HTTPError as e:
        if e.code != 404:
            print(f"FAIL post-DELETE GET HTTP {e.code}, want 404")
            return 1
    print("presigned DELETE ok (GET now 404)")

    # ── Multipart: initiate -> presigned part PUTs -> complete -> GET ──
    # 6 MiB first part (S3 minimum for non-final parts) + a short tail.
    part1 = b"0123456789abcdef" * (6 * 1024 * 1024 // 16)
    tail = f"--multipart-tail-{os.getpid()}".encode()
    mp_content = part1 + tail
    mp_key = f"smoke/multipart-e2e-{os.getpid()}.bin"

    init_resp = http_post("/object/initiate_multipart_upload", tok, {"objectKey": mp_key})
    if init_resp.get("errCode") != 0:
        print(f"FAIL initiate_multipart_upload: {init_resp}")
        return 1
    upload_id = init_resp["data"]["uploadID"]
    print(f"multipart initiated uploadID={upload_id[:24]}...")

    parts_meta = []
    for part_no, chunk in ((1, part1), (2, tail)):
        part_url = api_url("/object/auth_sign", tok, {
            "objectKey": mp_key, "method": "PUT", "uploadID": upload_id,
            "partNumber": part_no, "expirySeconds": 3600})
        req = urllib.request.Request(part_url, data=chunk, method="PUT")
        with urllib.request.urlopen(req, timeout=30) as resp:
            etag = resp.headers.get("ETag")
            if resp.status != 200 or not etag:
                print(f"FAIL part {part_no} PUT status={resp.status} etag={etag}")
                return 1
        parts_meta.append({"partNumber": part_no, "eTag": etag})
        print(f"part {part_no} uploaded etag={etag}")

    comp_resp = http_post("/object/complete_multipart_upload", tok, {
        "objectKey": mp_key, "uploadID": upload_id, "parts": parts_meta})
    if comp_resp.get("errCode") != 0:
        print(f"FAIL complete_multipart_upload: {comp_resp}")
        return 1
    print("multipart completed")

    mp_url = api_url("/object/access_url", tok,
                     {"objectKey": mp_key, "expirySeconds": 3600})
    status, got = http_bytes(mp_url)
    if status != 200 or got != mp_content:
        print(f"FAIL multipart GET status={status} len={len(got)} want={len(mp_content)}")
        return 1
    print("multipart GET bytes identical")

    # Abort path: an aborted upload must not be completable afterwards.
    init2 = http_post("/object/initiate_multipart_upload", tok, {"objectKey": mp_key + ".abort"})
    if init2.get("errCode") != 0:
        print(f"FAIL second initiate: {init2}")
        return 1
    uid2 = init2["data"]["uploadID"]
    abort_resp = http_post("/object/abort_multipart_upload", tok,
                           {"objectKey": mp_key + ".abort", "uploadID": uid2})
    if abort_resp.get("errCode") != 0:
        print(f"FAIL abort_multipart_upload: {abort_resp}")
        return 1
    comp2 = http_post("/object/complete_multipart_upload", tok, {
        "objectKey": mp_key + ".abort", "uploadID": uid2,
        "parts": [{"partNumber": 1, "eTag": "\"deadbeef\""}]})
    if comp2.get("errCode") == 0:
        print("FAIL completing an aborted upload unexpectedly succeeded")
        return 1
    print("multipart abort ok (complete afterwards rejected)")

    print("OBJECT SMOKE PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
