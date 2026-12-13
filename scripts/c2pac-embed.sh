#!/bin/sh
# c2pa-swift ships C2PAC as a static library inside a .framework. The linker builds its code
# into the app's own binary (so the app's dSYM covers it), and Xcode embeds the framework as a
# stub dylib with no code that nothing loads. That stub made App Store Connect warn that the
# archive has no dSYM for C2PAC.framework, and its Info.plist (MinimumOSVersion 16.0, binary
# built for 18.0) once failed App Store validation.
#
# Runs after the frameworks are embedded. When the embedded C2PAC has no code and no
# executable in the app loads it, remove it. Otherwise (a future c2pa-swift that ships a real
# dynamic framework) keep it, and set its MinimumOSVersion to the one its binary declares.
set -eu
FW="${TARGET_BUILD_DIR}/${FRAMEWORKS_FOLDER_PATH}/C2PAC.framework"
[ -d "$FW" ] || exit 0
APP="${TARGET_BUILD_DIR}/${WRAPPER_NAME}"

TEXT=$(xcrun size -m "$FW/C2PAC" | awk '/Section __text:/ {print $3; exit}')
LOADED=no
for exe in "$APP/${EXECUTABLE_NAME}" "$APP/${EXECUTABLE_NAME}.debug.dylib"; do
  [ -f "$exe" ] || continue
  if otool -L "$exe" | grep -q "C2PAC.framework/C2PAC"; then LOADED=yes; fi
done
if [ "${TEXT:-}" = 0 ] && [ "$LOADED" = no ]; then
  rm -rf "$FW"
  echo "C2PAC.framework: removed the empty stub (its code is linked into ${EXECUTABLE_NAME})"
  exit 0
fi

MINOS=$(xcrun vtool -show-build "$FW/C2PAC" | awk '/minos/ {print $2; exit}')
[ -n "$MINOS" ] || { echo "warning: could not read minos from C2PAC"; exit 0; }
CURRENT=$(/usr/libexec/PlistBuddy -c "Print :MinimumOSVersion" "$FW/Info.plist" 2>/dev/null || echo "")
[ "$CURRENT" = "$MINOS" ] && exit 0
/usr/libexec/PlistBuddy -c "Set :MinimumOSVersion $MINOS" "$FW/Info.plist"
echo "C2PAC.framework MinimumOSVersion: $CURRENT -> $MINOS"
if [ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ] && [ "${CODE_SIGNING_ALLOWED:-YES}" != "NO" ]; then
  codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" --preserve-metadata=identifier,flags "$FW"
fi
