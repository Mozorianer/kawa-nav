#!/usr/bin/env python3
"""Writes ios/KawaNav/Resources/MapRegions.json: Geofabrik's regions with the size of each download and
simplified borders, so that the app shows the list at once and without a network.

    python3 ios/scripts/map-regions.py

Needs download.geofabrik.de: its index, and one HEAD request per region."""
import concurrent.futures
import json
import pathlib
import time
import urllib.request

INDEX = "https://download.geofabrik.de/index-v1.json"
TARGET = pathlib.Path(__file__).resolve().parent.parent / "KawaNav/Resources/MapRegions.json"
TOLERANCE = 0.01  # degrees


def megabytes(url):
    for n in range(4):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, method="HEAD"), timeout=30) as r:
                return max(1, round(int(r.headers["Content-Length"]) / 1e6))
        except Exception:
            time.sleep(3 * (n + 1))
    return None


def simple(ring):
    """Douglas-Peucker, on the two halves of a closed ring."""
    if len(ring) < 5:
        return ring
    keep = {0, len(ring) // 2, len(ring) - 1}
    stack = [(0, len(ring) // 2), (len(ring) // 2, len(ring) - 1)]
    while stack:
        a, b = stack.pop()
        (ax, ay), (bx, by) = ring[a][:2], ring[b][:2]
        dx, dy = bx - ax, by - ay
        length = (dx * dx + dy * dy) ** 0.5
        far, at = 0, -1
        for i in range(a + 1, b):
            px, py = ring[i][0] - ax, ring[i][1] - ay
            d = abs(px * dy - py * dx) / length if length > 1e-12 else (px * px + py * py) ** 0.5
            if d > far:
                far, at = d, i
        if far > TOLERANCE:
            keep.add(at)
            stack += [(a, at), (at, b)]
    return [[round(p[0], 3), round(p[1], 3)] for p in (ring[i] for i in sorted(keep))]


features = [f for f in json.load(urllib.request.urlopen(INDEX))["features"] if f["properties"].get("urls", {}).get("pbf")]
with concurrent.futures.ThreadPoolExecutor(3) as pool:
    sizes = list(pool.map(lambda f: megabytes(f["properties"]["urls"]["pbf"]), features))
lines = []
for f, size in zip(features, sizes):
    p, g = f["properties"], f["geometry"]
    polygons = [g["coordinates"]] if g["type"] == "Polygon" else g["coordinates"]
    q = {"id": p["id"], "name": p["name"].split("<br")[0].strip(), "pbf": p["urls"]["pbf"]}
    if "parent" in p:
        q["parent"] = p["parent"]
    if len(p.get("iso3166-1:alpha2", [])) == 1:
        q["country"] = p["iso3166-1:alpha2"][0]
    if size:
        q["megabytes"] = size
    q["rings"] = [[x for point in simple(r) for x in point] for polygon in polygons for r in polygon[:1]]
    q["rings"] = [r for r in q["rings"] if len(r) >= 8]
    lines.append(json.dumps(q, ensure_ascii=False, separators=(",", ":")))
TARGET.write_text("[\n" + ",\n".join(sorted(lines)) + "\n]\n", encoding="utf-8")
print(len(lines), "regions,", sum(1 for s in sizes if s), "sizes,", TARGET.stat().st_size, "bytes")
