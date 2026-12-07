#!/bin/sh
# The prebuilt C2PAC.framework (c2pa-swift 0.1.0) declares MinimumOSVersion 16.0 in its
# Info.plist while its binary is built for iOS 18.0. App Store validation rejects that
# mismatch ("does not support the minimum OS Version specified in the Info.plist").
# Set the plist to the minimum the binary actually declares, then re-sign the framework.
# Runs as a build phase after frameworks are embedded. Remove once upstream ships a fix.
set -eu
FW="${TARGET_BUILD_DIR}/${FRAMEWORKS_FOLDER_PATH}/C2PAC.framework"
[ -d "$FW" ] || exit 0
MINOS=$(xcrun vtool -show-build "$FW/C2PAC" | awk '/minos/ {print $2; exit}')
[ -n "$MINOS" ] || { echo "warning: could not read minos from C2PAC"; exit 0; }
CURRENT=$(/usr/libexec/PlistBuddy -c "Print :MinimumOSVersion" "$FW/Info.plist" 2>/dev/null || echo "")
[ "$CURRENT" = "$MINOS" ] && exit 0
/usr/libexec/PlistBuddy -c "Set :MinimumOSVersion $MINOS" "$FW/Info.plist"
echo "C2PAC.framework MinimumOSVersion: $CURRENT -> $MINOS"
if [ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ] && [ "${CODE_SIGNING_ALLOWED:-YES}" != "NO" ]; then
  codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" --preserve-metadata=identifier,flags "$FW"
fi
