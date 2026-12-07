#!/usr/bin/env python3
"""Replace the iPhone 6.9" App Store screenshots with assets/app-store/*.png (in name order).

Usage: scripts/asc-screenshots.py

The PNGs must be 1320 x 2868. They are generated in the Simulator from the debug
-JackdawSeed samples, so they show no one's real captures. Auth as scripts/asc-metadata.py.
"""
import glob
import hashlib
import os
import struct
import sys
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
asc = __import__("asc-metadata")

DISPLAY = "APP_IPHONE_67"   # the 6.9" and 6.7" slot


def png_size(path):
    with open(path, "rb") as f:
        head = f.read(24)
    return struct.unpack(">II", head[16:24])


def main():
    files = sorted(glob.glob(os.path.join(asc.ROOT, "assets/app-store/*.png")))
    if not files:
        sys.exit("no screenshots in assets/app-store")
    for f in files:
        if png_size(f) != (1320, 2868):
            sys.exit(f"{os.path.basename(f)} is {png_size(f)}, not 1320x2868")

    version = next(v for v in asc.call("GET", f"/v1/apps/{asc.APP_ID}/appStoreVersions?filter[platform]=IOS")["data"]
                   if v["attributes"]["appStoreState"] in ("PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED"))
    loc = next(l for l in asc.call("GET", f"/v1/appStoreVersions/{version['id']}/appStoreVersionLocalizations")["data"]
               if l["attributes"]["locale"] == asc.LOCALE)
    sets = asc.call("GET", f"/v1/appStoreVersionLocalizations/{loc['id']}/appScreenshotSets")["data"]
    target = next((s for s in sets if s["attributes"]["screenshotDisplayType"] == DISPLAY), None)
    if target is None:
        target = asc.call("POST", "/v1/appScreenshotSets", {"data": {"type": "appScreenshotSets",
            "attributes": {"screenshotDisplayType": DISPLAY},
            "relationships": {"appStoreVersionLocalization": {"data": {"type": "appStoreVersionLocalizations", "id": loc["id"]}}}}})["data"]
    for old in asc.call("GET", f"/v1/appScreenshotSets/{target['id']}/appScreenshots")["data"]:
        asc.call("DELETE", f"/v1/appScreenshots/{old['id']}")

    for path in files:
        data = open(path, "rb").read()
        shot = asc.call("POST", "/v1/appScreenshots", {"data": {"type": "appScreenshots",
            "attributes": {"fileName": os.path.basename(path), "fileSize": len(data)},
            "relationships": {"appScreenshotSet": {"data": {"type": "appScreenshotSets", "id": target["id"]}}}}})["data"]
        for op in shot["attributes"]["uploadOperations"]:
            chunk = data[op["offset"]:op["offset"] + op["length"]]
            req = urllib.request.Request(op["url"], data=chunk, method=op["method"],
                                         headers={h["name"]: h["value"] for h in op["requestHeaders"]})
            urllib.request.urlopen(req).read()
        asc.call("PATCH", f"/v1/appScreenshots/{shot['id']}", {"data": {"type": "appScreenshots", "id": shot["id"],
            "attributes": {"uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()}}})
        print("uploaded", os.path.basename(path))


if __name__ == "__main__":
    main()
