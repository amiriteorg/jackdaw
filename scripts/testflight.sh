#!/usr/bin/env bash
# Archive Jackdaw and upload it to App Store Connect for TestFlight.
#
# Usage: scripts/testflight.sh [build-number]
# The build number defaults to the UTC date and time (YYYYMMDD.HHMM), so every upload is unique.
#
# Auth: an App Store Connect API key (Developer or App Manager role). Set ASC_KEY_ID and
# ASC_ISSUER_ID, or keep them as KEY=value lines in $ASC_ENV (default
# ~/.appstoreconnect/quod.env, the account's shared key). The .p8 stays outside the repo at
# ~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8, or at $ASC_KEY_PATH.
# Without a key, the Apple account signed into Xcode is used.
#
# The App Store Connect app record for org.amirite.jackdaw must already exist: Apple's API
# cannot create app records. The bundle IDs it needs are registered.
set -euo pipefail
cd "$(dirname "$0")/.."

BUILD="${1:-$(date -u +%Y%m%d.%H%M)}"
ASC_ENV="${ASC_ENV:-$HOME/.appstoreconnect/quod.env}"

if [[ -z "${ASC_KEY_ID:-}" && -f "$ASC_ENV" ]]; then
  # shellcheck disable=SC1090
  set -a; source "$ASC_ENV"; set +a
fi
AUTH=()
if [[ -n "${ASC_KEY_ID:-}" && -n "${ASC_ISSUER_ID:-}" ]]; then
  KEY_PATH="${ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8}"
  [[ -f "$KEY_PATH" ]] || { echo "No API key at $KEY_PATH" >&2; exit 1; }
  AUTH=(-authenticationKeyPath "$KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
fi

xcodegen generate
rm -rf build/Jackdaw.xcarchive build/export

xcodebuild archive \
  -project Jackdaw.xcodeproj -scheme Jackdaw -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath build/Jackdaw.xcarchive \
  -allowProvisioningUpdates ${AUTH[@]+"${AUTH[@]}"} \
  CURRENT_PROJECT_VERSION="$BUILD"

scripts/check-archive.sh build/Jackdaw.xcarchive

if [[ "${ARCHIVE_ONLY:-}" == 1 ]]; then
  echo "Archived build $BUILD at build/Jackdaw.xcarchive (ARCHIVE_ONLY=1: not uploaded)."
  exit 0
fi

xcodebuild -exportArchive \
  -archivePath build/Jackdaw.xcarchive \
  -exportOptionsPlist scripts/ExportOptions.plist \
  -exportPath build/export \
  -allowProvisioningUpdates ${AUTH[@]+"${AUTH[@]}"}

echo "Uploaded Jackdaw build $BUILD. It appears in TestFlight once Apple finishes processing."
