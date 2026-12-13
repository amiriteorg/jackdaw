#!/usr/bin/env bash
# Checks an archive before it is uploaded, for the two things App Store Connect only warns
# about after the upload:
#  - every Mach-O binary in the app has a dSYM with the same UUID, so crashes in it symbolicate;
#  - every ExtensionKit extension sits in the app's Extensions folder.
#
# Usage: scripts/check-archive.sh [path/to/Jackdaw.xcarchive]   (default build/Jackdaw.xcarchive)
set -euo pipefail
ARCHIVE="${1:-build/Jackdaw.xcarchive}"
APP=$(find "$ARCHIVE/Products/Applications" -maxdepth 1 -name '*.app' | head -1)
[[ -d "$APP" ]] || { echo "No app in $ARCHIVE" >&2; exit 1; }

have=$(find "$ARCHIVE/dSYMs" -path '*/Contents/Resources/DWARF/*' -type f -print0 2>/dev/null \
  | xargs -0 -n1 xcrun dwarfdump --uuid 2>/dev/null | awk '{print $2}' | sort -u)
failed=0
while IFS= read -r -d '' file; do
  file -b "$file" | grep -q 'Mach-O' || continue
  for uuid in $(xcrun dwarfdump --uuid "$file" | awk '{print $2}'); do
    if ! grep -qx "$uuid" <<<"$have"; then
      echo "No dSYM for ${file#"$APP"/} ($uuid)"; failed=1
    fi
  done
done < <(find "$APP" -type f -perm +111 -print0)

while IFS= read -r -d '' plist; do
  appex=$(dirname "$plist")  # iOS bundles are flat: Info.plist is at the top
  if /usr/libexec/PlistBuddy -c 'Print :EXAppExtensionAttributes' "$plist" >/dev/null 2>&1; then
    [[ "$(basename "$(dirname "$appex")")" == Extensions ]] \
      || { echo "ExtensionKit extension outside Extensions/: ${appex#"$APP"/}"; failed=1; }
  fi
done < <(find "$APP" -path '*.appex/Info.plist' -print0)

if [[ $failed == 0 ]]; then echo "Archive check passed: $APP"; fi
exit $failed
