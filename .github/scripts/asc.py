"""Talks to App Store Connect. Needs KEY_ID, ISSUER_ID and PRIVATE_KEY (the .p8 file's text). Prints no secret."""
import base64
import hashlib
import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request


def b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def token():
    now = int(time.time())
    head = {"alg": "ES256", "kid": os.environ["KEY_ID"], "typ": "JWT"}
    body = {"iss": os.environ["ISSUER_ID"], "iat": now - 30, "exp": now + 600, "aud": "appstoreconnect-v1"}
    text = b64(json.dumps(head).encode()) + "." + b64(json.dumps(body).encode())
    with tempfile.NamedTemporaryFile("w", suffix=".p8") as f:
        f.write(os.environ["PRIVATE_KEY"].strip() + "\n")
        f.flush()
        run = subprocess.run(["openssl", "dgst", "-sha256", "-sign", f.name], input=text.encode(), capture_output=True)
    if run.returncode:
        sys.exit("::error::ASC_PRIVATE_KEY is not the text of a .p8 file")
    # openssl writes the two numbers of the signature as ASN.1, the token wants them bare
    der, at, numbers = run.stdout, 2, b""
    for _ in range(2):
        size = der[at + 1]
        numbers += der[at + 2:at + 2 + size].lstrip(b"\0").rjust(32, b"\0")
        at += 2 + size
    return text + "." + b64(numbers)


def ask(path, method="GET", data=None, included=None, quiet=False):
    """The answer; None when Apple refuses, after saying why."""
    request = urllib.request.Request("https://api.appstoreconnect.apple.com/" + (path if path.startswith("v2/") else "v1/" + path), method=method,
                                     data=None if data is None and method != "PATCH" else json.dumps({"data": data, **({"included": included} if included else {})}).encode(),
                                     headers={"Authorization": "Bearer " + token(), "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=30) as answer:
            return json.loads(answer.read() or b"{}")
    except urllib.error.HTTPError as e:
        if quiet and e.code == 404:
            return None
        try:
            why = "; ".join(x.get("code", "") + ": " + x.get("detail", "") for x in json.load(e)["errors"])
        except (ValueError, KeyError):
            why = ""
        print(f"::error::App Store Connect says {e.code} to {method} {path.split('?')[0]}. {why}")
        return None


def upload(kind, picture, relationships):
    """A picture: reserved, sent in the parts Apple asks for, and closed. Whether it worked."""
    data = picture.read_bytes()
    answer = ask(kind, "POST", {"type": kind, "attributes": {"fileName": picture.name, "fileSize": len(data)}, "relationships": relationships})
    if answer is None:
        return False
    item = answer["data"]
    for part in item["attributes"]["uploadOperations"]:
        request = urllib.request.Request(part["url"], method=part["method"], data=data[part["offset"]:part["offset"] + part["length"]],
                                         headers={h["name"]: h["value"] for h in part["requestHeaders"]})
        try:
            urllib.request.urlopen(request, timeout=120).close()
        except urllib.error.URLError as e:
            print(f"::error::{picture} was not taken: {getattr(e, 'code', '')} {e.reason}")
            ask(f"{kind}/{item['id']}", "DELETE")
            return False
    return ask(f"{kind}/{item['id']}", "PATCH", {"type": kind, "id": item["id"], "attributes": {
        "uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()}}) is not None
