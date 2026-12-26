"""Asks App Store Connect whether the API key is good, and what the App IDs of the app may do.

Needs what asc.py needs, and BUNDLE_ID.
"""
import os
import sys
import urllib.parse

from asc import ask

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
