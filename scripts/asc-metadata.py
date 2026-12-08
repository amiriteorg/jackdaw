#!/usr/bin/env python3
"""Push the App Store listing in docs/app-store.md to App Store Connect.

Usage: scripts/asc-metadata.py [--build BUILD_NUMBER]

Sets the en-US name, subtitle, privacy URL, description, keywords, promotional text, What's New,
support URL, copyright, categories, age rating, content rights and review notes of the version
being prepared, and with --build attaches that processed build. When no version is being
prepared, it creates one numbered as MARKETING_VERSION in project.yml. It never submits for
review: App Privacy answers, review contact details and the submission itself stay with the
account owner.

Auth: the same App Store Connect API key as scripts/testflight.sh (ASC_KEY_ID, ASC_ISSUER_ID,
from ~/.appstoreconnect/quod.env unless set). The token is made by scripts/asc-jwt.swift and
never printed.
"""
import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.request

APP_ID = "6843836160"
LOCALE = "en-US"
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
API = "https://api.appstoreconnect.apple.com"


def env():
    e = dict(os.environ)
    if "ASC_KEY_ID" not in e:
        path = os.path.expanduser(e.get("ASC_ENV", "~/.appstoreconnect/quod.env"))
        for line in open(path):
            if "=" in line and not line.startswith("#"):
                k, v = line.strip().split("=", 1)
                e[k] = v.strip().strip('"')
    return e


TOKEN = subprocess.run(["swift", os.path.join(ROOT, "scripts/asc-jwt.swift")], env=env(),
                       capture_output=True, text=True, check=True).stdout.strip()


def call(method, path, body=None):
    req = urllib.request.Request(API + path, method=method,
                                 data=json.dumps(body).encode() if body is not None else None,
                                 headers={"Authorization": "Bearer " + TOKEN, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req) as r:
            raw = r.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as err:
        detail = err.read().decode()
        sys.exit(f"{method} {path} failed ({err.code}): {detail}")


def sections():
    text = open(os.path.join(ROOT, "docs/app-store.md")).read()
    parts = re.split(r"^## +(.+)$", text, flags=re.M)
    return {parts[i].strip(): parts[i + 1].strip() for i in range(1, len(parts), 2)}


def field(block, name):
    m = re.search(rf"^- {re.escape(name)}: *(.+)$", block, flags=re.M)
    if not m:
        sys.exit(f"docs/app-store.md: no '{name}'")
    return m.group(1).strip()


def unwrap(block):
    """Markdown soft-wrapped paragraphs to App Store text: join wrapped lines, keep breaks."""
    out = []
    for para in block.split("\n\n"):
        lines = []
        for raw in para.split("\n"):
            line = raw.strip()
            starts = line.startswith(("•", "- ")) or (line.isupper() and len(line) < 40)
            if lines and not starts and not (lines[-1].isupper() and len(lines[-1]) < 40):
                lines[-1] += " " + line
            else:
                lines.append(line)
        out.append("\n".join(lines))
    return "\n\n".join(out)


def main():
    build = sys.argv[sys.argv.index("--build") + 1] if "--build" in sys.argv else None
    s = sections()
    names = s["Name and subtitle"]
    urls = s["URLs"]

    version = next((v for v in call("GET", f"/v1/apps/{APP_ID}/appStoreVersions?filter[platform]=IOS")["data"]
                    if v["attributes"]["appStoreState"] in ("PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED")), None)
    if version is None:
        marketing = re.search(r'MARKETING_VERSION: *"?([0-9.]+)"?', open(os.path.join(ROOT, "project.yml")).read()).group(1)
        version = call("POST", "/v1/appStoreVersions", {"data": {"type": "appStoreVersions",
                       "attributes": {"platform": "IOS", "versionString": marketing},
                       "relationships": {"app": {"data": {"type": "apps", "id": APP_ID}}}}})["data"]
        print(f"version {marketing} created")
    vid = version["id"]
    info = next(i for i in call("GET", f"/v1/apps/{APP_ID}/appInfos")["data"]
                if i["attributes"].get("appStoreState") != "READY_FOR_SALE")
    iid = info["id"]

    # App info: name, subtitle, privacy policy.
    loc = next(l for l in call("GET", f"/v1/appInfos/{iid}/appInfoLocalizations")["data"] if l["attributes"]["locale"] == LOCALE)
    call("PATCH", f"/v1/appInfoLocalizations/{loc['id']}", {"data": {"type": "appInfoLocalizations", "id": loc["id"], "attributes": {
        "name": field(names, "Name"), "subtitle": field(names, "Subtitle"), "privacyPolicyUrl": field(urls, "Privacy policy")}}})
    print("app info: name, subtitle, privacy policy URL")

    call("PATCH", f"/v1/appInfos/{iid}", {"data": {"type": "appInfos", "id": iid, "relationships": {
        "primaryCategory": {"data": {"type": "appCategories", "id": "PHOTO_AND_VIDEO"}},
        "secondaryCategory": {"data": {"type": "appCategories", "id": "PRODUCTIVITY"}}}}})
    print("categories: Photo & Video, Productivity")

    none = ["alcoholTobaccoOrDrugUseOrReferences", "contests", "gamblingSimulated", "gunsOrOtherWeapons",
            "horrorOrFearThemes", "matureOrSuggestiveThemes", "medicalOrTreatmentInformation", "profanityOrCrudeHumor",
            "sexualContentGraphicAndNudity", "sexualContentOrNudity", "violenceCartoonOrFantasy",
            "violenceRealisticProlongedGraphicOrSadistic", "violenceRealistic"]
    false = ["advertising", "gambling", "lootBox", "messagingAndChat", "parentalControls", "ageAssurance",
             "unrestrictedWebAccess", "userGeneratedContent", "healthOrWellnessTopics", "sharedLocation", "socialMedia",
             "datingAndRelationships", "socialMediaAgeRestricted"]
    attrs = {k: "NONE" for k in none} | {k: False for k in false}
    call("PATCH", f"/v1/ageRatingDeclarations/{iid}", {"data": {"type": "ageRatingDeclarations", "id": iid, "attributes": attrs}})
    print("age rating: every answer none/no")

    call("PATCH", f"/v1/apps/{APP_ID}", {"data": {"type": "apps", "id": APP_ID, "attributes": {
        "contentRightsDeclaration": "DOES_NOT_USE_THIRD_PARTY_CONTENT"}}})
    print("content rights: no third-party content")

    # Version: text, URLs, copyright.
    vloc = next(l for l in call("GET", f"/v1/appStoreVersions/{vid}/appStoreVersionLocalizations")["data"]
                if l["attributes"]["locale"] == LOCALE)
    text = {"description": unwrap(s["Description"]), "keywords": s["Keywords"].strip(),
            "promotionalText": unwrap(s["Promotional text"]), "supportUrl": field(urls, "Support")}
    released = any(v["attributes"]["appStoreState"] == "READY_FOR_SALE"
                   for v in call("GET", f"/v1/apps/{APP_ID}/appStoreVersions?filter[platform]=IOS")["data"])
    if released:  # Apple refuses What's New on an app's first version.
        text["whatsNew"] = unwrap(s["What's New"])
    call("PATCH", f"/v1/appStoreVersionLocalizations/{vloc['id']}", {"data": {"type": "appStoreVersionLocalizations", "id": vloc["id"], "attributes": text}})
    call("PATCH", f"/v1/appStoreVersions/{vid}", {"data": {"type": "appStoreVersions", "id": vid, "attributes": {
        "copyright": "2026 amirite", "usesIdfa": False}}})
    whats_new = " What's New," if released else ""
    print(f"version {version['attributes']['versionString']}: description, keywords, promotional text,{whats_new} support URL, copyright")

    # Review notes (contact details are left for the owner to fill in).
    notes = unwrap(s["Review notes"]).replace("\n- ", "\n• ")
    existing = call("GET", f"/v1/appStoreVersions/{vid}/appStoreReviewDetail").get("data")
    if existing and existing["attributes"].get("notes") == notes:
        print("review notes: unchanged")
    elif existing:
        # Apple requires the contact name, email and phone on every update of this record.
        # Those are the owner's to enter in App Store Connect; until they are, this fails here.
        call("PATCH", f"/v1/appStoreReviewDetails/{existing['id']}", {"data": {"type": "appStoreReviewDetails", "id": existing["id"],
             "attributes": {"notes": notes, "demoAccountRequired": False}}})
    else:
        call("POST", "/v1/appStoreReviewDetails", {"data": {"type": "appStoreReviewDetails",
             "attributes": {"notes": notes, "demoAccountRequired": False},
             "relationships": {"appStoreVersion": {"data": {"type": "appStoreVersions", "id": vid}}}}})
    if not (existing and existing["attributes"].get("notes") == notes):
        print("review notes")

    if build:
        found = call("GET", f"/v1/builds?filter[app]={APP_ID}&filter[version]={build}")["data"]
        if not found:
            sys.exit(f"build {build} not found (still processing?)")
        b = found[0]
        if b["attributes"]["processingState"] != "VALID":
            sys.exit(f"build {build} is {b['attributes']['processingState']}, not VALID yet")
        call("PATCH", f"/v1/appStoreVersions/{vid}/relationships/build", {"data": {"type": "builds", "id": b["id"]}})
        print(f"build {build} attached")


if __name__ == "__main__":
    main()
