"""Puts the texts, pictures and settings of ios/store into the app's page in App Store Connect.

Only what is empty there, or an earlier text from here, is written, so that nothing written there by hand is lost; FORCE=yes replaces it.
Nothing is submitted, and a version Apple has approved waits for a person to release it. Needs what asc.py
needs, and BUNDLE_ID.
"""
import hashlib
import json
import os
import pathlib
import sys
import time
import urllib.parse

from asc import ask, upload

STORE = pathlib.Path("ios/store")
FORCE = os.environ.get("FORCE") == "yes"
EDITABLE = {"PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED", "INVALID_BINARY"}
failed = False


def write(path, method, data, included=None):
    global failed
    answer = ask(path, method, data, included)
    failed |= answer is None
    return answer


def state(x):
    a = x["attributes"]
    return a.get("state") or a.get("appVersionState") or a.get("appStoreState")


def ours(text):
    """Nothing written there, or an earlier text of ours (its SHA-256 is under "earlier" in store.json)."""
    return not text or hashlib.sha256(text.strip().encode()).hexdigest() in settings["earlier"]


def fill(kind, parent, parent_kind, children, wanted, always=None):
    """The localizations `children` of `parent`: `wanted` by locale, a new one with `always` too."""
    here = {x["attributes"]["locale"]: x for x in ask(f"{parent_kind}/{parent['id']}/{children}?limit=50")["data"]}
    for locale, texts in wanted.items():
        old = here.get(locale)
        if old is None:
            write(kind, "POST", {"type": kind, "attributes": {"locale": locale, **(always or {}), **texts},
                                 "relationships": {parent_kind[:-1]: {"data": {"type": parent_kind, "id": parent["id"]}}}})
            print(f"{kind} {locale}: new")
            continue
        new = {k: v for k, v in texts.items() if v != old["attributes"].get(k) and (FORCE or ours(old["attributes"].get(k)))}
        kept = [k for k, v in texts.items() if old["attributes"].get(k) not in (None, "", v) and k not in new]
        if new:
            write(f"{kind}/{old['id']}", "PATCH", {"type": kind, "id": old["id"], "attributes": new})
        print(f"{kind} {locale}: filled in {', '.join(new) or 'nothing'}" + (f"; left as it is: {', '.join(kept)}" if kept else ""))


def pictures(localization, locale):
    """The pictures of ios/store/<locale>, in the order of their names; others put there by hand stay."""
    global failed
    files = sorted((STORE / locale).glob("*.jpg"))
    if not files:
        return
    sums = [hashlib.md5(f.read_bytes()).hexdigest() for f in files]
    sets = ask(f"appStoreVersionLocalizations/{localization['id']}/appScreenshotSets?limit=50")["data"]
    group = next((x for x in sets if x["attributes"]["screenshotDisplayType"] == settings["screenshots"]), None)
    if group is None:
        answer = write("appScreenshotSets", "POST", {"type": "appScreenshotSets", "attributes": {"screenshotDisplayType": settings["screenshots"]},
            "relationships": {"appStoreVersionLocalization": {"data": {"type": "appStoreVersionLocalizations", "id": localization["id"]}}}})
        if answer is None:
            return
        group = answer["data"]
    there = ask(f"appScreenshotSets/{group['id']}/appScreenshots?limit=50")["data"]
    was = [x["attributes"].get("sourceFileChecksum") for x in there]
    print(f"Pictures {locale}:", ", ".join(str((x["attributes"].get("assetDeliveryState") or {}).get("state")) for x in there) or "none yet")
    if was == sums:
        print(f"Pictures {locale}: up to date")
        return
    by_hand = [x["attributes"].get("fileName") for x in there if not str(x["attributes"].get("fileName")).startswith("kawanav-")]
    if by_hand and not FORCE:
        print(f"Pictures {locale}: left as they are: {', '.join(map(str, by_hand))}")
        return
    for x in there:
        write(f"appScreenshots/{x['id']}", "DELETE", None)
    done = [upload("appScreenshots", f, {"appScreenshotSet": {"data": {"type": "appScreenshotSets", "id": group["id"]}}}) for f in files]
    failed |= not all(done)
    print(f"Pictures {locale}: {sum(done)} of {len(files)} sent")


settings = json.loads((STORE / "store.json").read_text())
texts = {d.name: {f.stem: f.read_text().strip() for f in sorted(d.glob("*.txt"))} for d in sorted(STORE.iterdir()) if d.is_dir()}
limits = {"subtitle": 30, "keywords": 100, "promotionalText": 170, "description": 4000}
for locale, t in texts.items():
    for k, most in limits.items():
        if len(t[k]) > most:
            sys.exit(f"::error::{locale}/{k}: {len(t[k])} characters, Apple takes {most}")
if "check" in sys.argv:
    sys.exit("the texts are fine" and 0)

found = ask("apps?limit=1&filter[bundleId]=" + urllib.parse.quote(os.environ["BUNDLE_ID"]))
if not found or not found["data"]:
    sys.exit("::error::no such app in App Store Connect")
app = found["data"][0]
print("App:", app["attributes"]["name"], "- main language", app["attributes"]["primaryLocale"])

info = next((x for x in ask(f"apps/{app['id']}/appInfos")["data"] if state(x) in EDITABLE), None)
if info:
    fill("appInfoLocalizations", info, "appInfos", "appInfoLocalizations",
         {l: {"subtitle": t["subtitle"], "privacyPolicyUrl": settings["privacyPolicyUrl"][l]} for l, t in texts.items()},
         {"name": app["attributes"]["name"]})
    write(f"appInfos/{info['id']}", "PATCH", {"type": "appInfos", "id": info["id"], "relationships": {
        k: {"data": {"type": "appCategories", "id": settings[k]}} for k in ("primaryCategory", "secondaryCategory")}})
    age = ask(f"appInfos/{info['id']}/ageRatingDeclaration")
    if age and age.get("data"):
        have = age["data"]["attributes"]
        new = {k: v for k, v in settings["ageRating"].items() if k in have and have[k] is None}
        if new:
            write(f"ageRatingDeclarations/{age['data']['id']}", "PATCH", {"type": "ageRatingDeclarations", "id": age["data"]["id"], "attributes": new})
            have = ask(f"appInfos/{info['id']}/ageRatingDeclaration")["data"]["attributes"]
        print("Age rating, not answered:", ", ".join(k for k, v in have.items() if v is None) or "nothing")

# free, everywhere; what was set by hand stays
territory = settings["territory"]
schedule = ask(f"apps/{app['id']}/appPriceSchedule", quiet=True)
prices = schedule and schedule.get("data") and ask(f"appPriceSchedules/{schedule['data']['id']}/manualPrices?limit=1", quiet=True)
if not prices or not prices["data"]:
    points = ask(f"apps/{app['id']}/appPricePoints?limit=200&filter[territory]={territory}")["data"]
    free = next(x for x in points if float(x["attributes"]["customerPrice"]) == 0)
    write("appPriceSchedules", "POST", {"type": "appPriceSchedules", "relationships": {
        "app": {"data": {"type": "apps", "id": app["id"]}}, "baseTerritory": {"data": {"type": "territories", "id": territory}},
        "manualPrices": {"data": [{"type": "appPrices", "id": "${price}"}]}}},
        [{"type": "appPrices", "id": "${price}", "attributes": {"startDate": None},
          "relationships": {"appPricePoint": {"data": {"type": "appPricePoints", "id": free["id"]}}}}])
    print("Price: free")
everywhere = [x["id"] for x in ask("territories?limit=200")["data"]]
if not ask(f"apps/{app['id']}/appAvailabilityV2", quiet=True):
    write("v2/appAvailabilities", "POST", {"type": "appAvailabilities", "attributes": {"availableInNewTerritories": True}, "relationships": {
        "app": {"data": {"type": "apps", "id": app["id"]}},
        "territoryAvailabilities": {"data": [{"type": "territoryAvailabilities", "id": "${" + t + "}"} for t in everywhere]}}},
        [{"type": "territoryAvailabilities", "id": "${" + t + "}", "attributes": {"available": True},
          "relationships": {"territory": {"data": {"type": "territories", "id": t}}}} for t in everywhere])
    print("Countries: all")

versions = ask(f"apps/{app['id']}/appStoreVersions?limit=10&filter[platform]=IOS")["data"]
version = next((x for x in versions if state(x) in EDITABLE), None)
if version is None and not versions:
    version = write("appStoreVersions", "POST", {"type": "appStoreVersions", "attributes": {"platform": "IOS", "versionString": settings["version"]},
                                                 "relationships": {"app": {"data": {"type": "apps", "id": app["id"]}}}})["data"]
if version:
    if version["attributes"].get("versionString") != settings["version"]:
        # a build of the old number would hold the version to it
        write(f"appStoreVersions/{version['id']}/relationships/build", "PATCH", None)
    # released by hand only
    write(f"appStoreVersions/{version['id']}", "PATCH", {"type": "appStoreVersions", "id": version["id"],
          "attributes": {"versionString": settings["version"], "releaseType": "MANUAL", "copyright": settings["copyright"]}})
    fill("appStoreVersionLocalizations", version, "appStoreVersions", "appStoreVersionLocalizations",
         {l: {"description": t["description"], "keywords": t["keywords"], "promotionalText": t["promotionalText"],
              "supportUrl": settings["supportUrl"]} for l, t in texts.items()})
    for x in ask(f"appStoreVersions/{version['id']}/appStoreVersionLocalizations?limit=50")["data"]:
        pictures(x, x["attributes"]["locale"])
    review = ask(f"appStoreVersions/{version['id']}/appStoreReviewDetail", quiet=True)
    contact = ((review or {}).get("data") or {"attributes": {}})["attributes"]
    there = contact.get("contactPhone") and contact.get("contactEmail")
    print("Contact for Apple's review:", "there" if there else "MISSING")
    if not (review and review.get("data")):
        write("appStoreReviewDetails", "POST", {"type": "appStoreReviewDetails", "attributes": {"notes": settings["reviewNotes"], "demoAccountRequired": False},
              "relationships": {"appStoreVersion": {"data": {"type": "appStoreVersions", "id": version["id"]}}}})
    elif contact.get("notes") == settings["reviewNotes"] or not ours(contact.get("notes")):
        print("Notes for the review:", "up to date" if contact.get("notes") == settings["reviewNotes"] else "left as they are")
    elif not there:
        print("Notes for the review: an earlier text, Apple takes the new one once the contact is there")
    else:
        write(f"appStoreReviewDetails/{review['data']['id']}", "PATCH", {"type": "appStoreReviewDetails", "id": review["data"]["id"],
              "attributes": {"notes": settings["reviewNotes"]}})
    # just uploaded: Apple lists it after a moment and works on it for some minutes
    for _ in range(30 if os.environ.get("WAIT") == "yes" else 0):
        time.sleep(30)
        newest = ask(f"builds?limit=1&sort=-uploadedDate&filter[app]={app['id']}")["data"]
        if newest and newest[0]["attributes"]["version"] == os.environ["BUILD"] and newest[0]["attributes"]["processingState"] != "PROCESSING":
            break
    # the newest build Apple has worked through: the store page takes its icon from it
    ready = ask(f"builds?limit=1&sort=-uploadedDate&filter[app]={app['id']}&filter[processingState]=VALID"
                f"&filter[preReleaseVersion.version]={settings['version']}")["data"]
    if ready:
        write(f"appStoreVersions/{version['id']}/relationships/build", "PATCH", {"type": "builds", "id": ready[0]["id"]})
        print("Build of the version:", ready[0]["attributes"]["version"], "- icon", "yes" if ready[0]["attributes"].get("iconAssetToken") else "NO")
    print("Version", settings["version"], "- state", state(version))

for b in ask(f"builds?limit=5&sort=-uploadedDate&filter[app]={app['id']}")["data"]:
    print("Build", b["attributes"]["version"], b["attributes"]["uploadedDate"], b["attributes"]["processingState"])
# what became of the uploads: one Apple turned down never appears among the builds
for u in (ask(f"apps/{app['id']}/buildUploads?limit=5&sort=-uploadedDate") or {"data": []})["data"]:
    now = u["attributes"].get("state") or {}
    print("Upload", u["attributes"].get("cfBundleVersion"), u["attributes"].get("uploadedDate"), now.get("state"))
    for e in now.get("errors") or []:
        print("  error", e.get("code"), e.get("description"))
for g in ask(f"apps/{app['id']}/betaGroups?limit=20")["data"]:
    print("TestFlight group:", "internal" if g["attributes"].get("isInternalGroup") else "external",
          "- all builds" if g["attributes"].get("hasAccessToAllBuilds") else "- builds chosen by hand")

sold = {x["attributes"]["productId"]: x for x in ask(f"apps/{app['id']}/inAppPurchasesV2?limit=50")["data"]}
for p in settings["purchases"]:
    product_id = f"{os.environ['BUNDLE_ID']}.{p['id']}"
    item = sold.get(product_id)
    if item is None:
        answer = write("v2/inAppPurchases", "POST", {
            "type": "inAppPurchases", "attributes": {"name": p["name"], "productId": product_id, "inAppPurchaseType": p.get("type", "NON_CONSUMABLE"),
                                                     "reviewNote": p["reviewNote"], "familySharable": False},
            "relationships": {"app": {"data": {"type": "apps", "id": app["id"]}}}})
        if answer is None:
            continue
        item = answer["data"]
    of = {"inAppPurchase": {"data": {"type": "inAppPurchases", "id": item["id"]}}}
    here = {x["attributes"]["locale"] for x in ask(f"v2/inAppPurchases/{item['id']}/inAppPurchaseLocalizations?limit=50")["data"]}
    for locale, t in p["texts"].items():
        if locale not in here:
            write("inAppPurchaseLocalizations", "POST", {"type": "inAppPurchaseLocalizations", "attributes": {"locale": locale, **t},
                  "relationships": {"inAppPurchaseV2": of["inAppPurchase"]}})
    # a price set by hand stays; Apple works the other countries' prices out from this one
    schedule = ask(f"inAppPurchasePriceSchedules/{item['id']}/manualPrices?limit=1", quiet=True)
    if not schedule or not schedule["data"]:
        points = ask(f"v2/inAppPurchases/{item['id']}/pricePoints?limit=8000&filter[territory]={p['territory']}")["data"]
        point = next(x for x in points if float(x["attributes"]["customerPrice"]) == p["price"])
        write("inAppPurchasePriceSchedules", "POST", {"type": "inAppPurchasePriceSchedules", "relationships": {
            **of, "baseTerritory": {"data": {"type": "territories", "id": p["territory"]}},
            "manualPrices": {"data": [{"type": "inAppPurchasePrices", "id": "${price}"}]}}},
            [{"type": "inAppPurchasePrices", "id": "${price}", "attributes": {"startDate": None}, "relationships": {
                "inAppPurchaseV2": of["inAppPurchase"],
                "inAppPurchasePricePoint": {"data": {"type": "inAppPurchasePricePoints", "id": point["id"]}}}}])
    if not ask(f"v2/inAppPurchases/{item['id']}/inAppPurchaseAvailability", quiet=True):
        write("inAppPurchaseAvailabilities", "POST", {"type": "inAppPurchaseAvailabilities", "attributes": {"availableInNewTerritories": True},
              "relationships": {**of, "availableTerritories": {"data": [{"type": "territories", "id": t} for t in everywhere]}}})
    picture = STORE / f"{p['id']}-review.jpg"
    if picture.exists() and not (ask(f"v2/inAppPurchases/{item['id']}/appStoreReviewScreenshot", quiet=True) or {}).get("data"):
        failed |= not upload("inAppPurchaseAppStoreReviewScreenshots", picture, {"inAppPurchaseV2": of["inAppPurchase"]})
    shown = (ask(f"v2/inAppPurchases/{item['id']}/appStoreReviewScreenshot", quiet=True) or {}).get("data")
    print("Picture for the purchase's review:", (shown["attributes"].get("assetDeliveryState") or {}).get("state") if shown else "MISSING")
    for x in ask(f"v2/inAppPurchases/{item['id']}/inAppPurchaseLocalizations?limit=50")["data"]:
        print("Purchase", x["attributes"]["locale"], "-", x["attributes"].get("name"), "-", x["attributes"].get("state"))
    price = ask(f"inAppPurchasePriceSchedules/{item['id']}/manualPrices?limit=5&include=inAppPurchasePricePoint", quiet=True) or {}
    print("Purchase price:", ", ".join(x["attributes"].get("customerPrice", "?") for x in price.get("included", [])) or "MISSING")
    available = ask(f"v2/inAppPurchases/{item['id']}/inAppPurchaseAvailability", quiet=True)
    print("Purchase on sale:", "yes" if available and available.get("data") else "NO")
    print("Purchase", product_id, "- state", ask(f"v2/inAppPurchases/{item['id']}")["data"]["attributes"]["state"])
sys.exit(1 if failed else 0)
