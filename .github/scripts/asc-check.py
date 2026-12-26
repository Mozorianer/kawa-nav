"""Asks App Store Connect whether the API key is good, and what the App IDs of the app may do.

Needs KEY_ID, ISSUER_ID, PRIVATE_KEY (the .p8 file's text) and BUNDLE_ID. Prints no secret.
"""
import base64
import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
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


def ask(path):
    request = urllib.request.Request("https://api.appstoreconnect.apple.com/v1/" + path,
                                     headers={"Authorization": "Bearer " + token()})
    try:
        with urllib.request.urlopen(request, timeout=30) as answer:
            return json.load(answer)
    except urllib.error.HTTPError as e:
        try:
            why = "; ".join(x.get("code", "") + ": " + x.get("detail", "") for x in json.load(e)["errors"])
        except (ValueError, KeyError):
            why = ""
        print(f"::error::App Store Connect says {e.code} to {path.split('?')[0]}. {why}")
        return None


bundle = os.environ["BUNDLE_ID"]
apps = ask("apps?limit=1&filter[bundleId]=" + urllib.parse.quote(bundle))
if apps is None:
    sys.exit(1)
print("The key is good. App in App Store Connect:", "yes" if apps["data"] else "NO")
ids = ask("bundleIds?limit=200&include=bundleIdCapabilities&filter[identifier]=" + urllib.parse.quote(bundle))
if ids is None:
    sys.exit(1)
kinds = {x["id"]: x["attributes"].get("capabilityType") for x in ids.get("included", [])}
for wanted in (bundle, bundle + ".share"):
    found = [x for x in ids["data"] if x["attributes"]["identifier"] == wanted]
    print(wanted + ":", "no such App ID" if not found else ", ".join(
        str(kinds.get(c["id"], "?")) for c in found[0]["relationships"].get("bundleIdCapabilities", {}).get("data", [])) or "no capabilities")
