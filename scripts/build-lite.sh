#!/bin/bash
#
# Build OpenInTerminal-Lite and OpenInEditor-Lite as arm64-only,
# ad-hoc signed .app bundles using ONLY the Command Line Tools (swiftc, lipo,
# iconutil, codesign). No Xcode needed.
#
# Sources and settings are read from the Xcode projects:
#   - Swift files: the "... in Sources" entries of each project.pbxproj
#     (the Lite target and the OpenInTerminalCore framework target)
#   - bundle id / version / entitlements: build settings in project.pbxproj
#   - Info.plist: the target's Info.plist with $(VAR) placeholders resolved
#   - icon: AppIcon.appiconset PNGs, assembled with iconutil
#
# Known gaps compared with an Xcode build (these need actool/ibtool):
#   - Assets.car is not produced. OpenInEditor-Lite references
#     OpenInTerminal/Icons.xcassets (NSImage(named:) fallback icons for editors
#     that are not installed); these are missing, installed apps still get their
#     real icon via NSWorkspace.
#   - The Core framework's own Icons.xcassets is not compiled either
#     (SF.cube image literal and context_menu_icon_terminal fallbacks).
#   - The Icon Composer file AppIcon.icon is not compiled; the classic
#     AppIcon.appiconset PNGs are used instead.
#
# Usage: scripts/build-lite.sh [output-dir]
#
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:-/private/tmp/claude-501/s/019295650812/scratchpad/oit-build}"
DEPLOY="12.0"
ARCHS_LIST="arm64"
CORE_NAME="OpenInTerminalCore"
CORE_PBXPROJ="$REPO/OpenInTerminal.xcodeproj/project.pbxproj"
CORE_DIR="$REPO/OpenInTerminalCore"
APPS="OpenInTerminal-Lite OpenInEditor-Lite"

WORK="$OUT/work"
rm -rf "$OUT"
mkdir -p "$WORK"

# setting <pbxproj> <KEY>: first value of a build setting (unquoted)
setting() {
  grep -E "^[[:space:]]*\"?$2\"? = " "$1" | head -1 \
    | sed -E 's/^[^=]*= *//; s/;[[:space:]]*$//; s/^"//; s/"$//'
}

# swift_sources <pbxproj> <base-dir> <target-name>: Swift files in the target's
# "Sources" build phase (looked up via the PBXNativeTarget, not guessed)
swift_sources() {
  local phase
  phase="$(awk -v t="$3" '
    /isa = PBXNativeTarget;/ { inT=1; cur="" }
    inT && /\/\* Sources \*\/,/ { cur=$1 }
    inT && $1 == "name" { n=$3; gsub(/[";]/,"",n); if (n == t) { print cur; exit } }
    /^\t\t\};/ { inT=0 }
  ' "$1")"
  [ -n "$phase" ] || { echo "Sources phase not found for $3" >&2; exit 1; }
  awk -v id="$phase" '
    $1 == id && /\/\* Sources \*\/ = \{/ { f=1 }
    f && /\.swift in Sources/ { print $3 }
    f && /^\t\t\};/ { exit }
  ' "$1" | while IFS= read -r f; do
        found="$(find "$2" -name "$f" -not -path '*/build/*' | head -1)"
        [ -n "$found" ] || { echo "source not found: $f" >&2; exit 1; }
        echo "$found"
      done
}

# resolve_plist <in> <out> KEY=VALUE...: replace $(KEY) placeholders
resolve_plist() {
  local in="$1" out="$2"; shift 2
  cp "$in" "$out"
  for kv in "$@"; do
    local k="${kv%%=*}" v="${kv#*=}"
    sed -i '' "s|\$($k)|$v|g" "$out"
  done
  if grep -q '\$(' "$out"; then
    echo "unresolved placeholder in $out:" >&2; grep '\$(' "$out" >&2; exit 1
  fi
}

# make_icns <appiconset-dir> <out.icns>
make_icns() {
  local set="$1" out="$2" iconset; iconset="$WORK/$(basename "$out" .icns).iconset"
  rm -rf "$iconset"; mkdir -p "$iconset"
  /usr/bin/python3 -I - "$set" "$iconset" <<'PY'
import json, shutil, sys, os
src, dst = sys.argv[1:3]
for im in json.load(open(os.path.join(src, "Contents.json")))["images"]:
    if "filename" not in im or im.get("idiom") != "mac":
        continue
    size = im["size"].split("x")[0]
    suffix = "@2x" if im["scale"] == "2x" else ""
    shutil.copy(os.path.join(src, im["filename"]),
                os.path.join(dst, "icon_%sx%s%s.png" % (size, size, suffix)))
PY
  iconutil -c icns "$iconset" -o "$out"
}

# ---------------------------------------------------------------- Core framework
CORE_VERSION="$(setting "$CORE_PBXPROJ" MARKETING_VERSION | head -1)"
# the Core target is the one with PRODUCT_BUNDLE_IDENTIFIER wang.jianing.app.OpenInTerminalCore
CORE_VERSION="$(grep -B12 -A3 'PRODUCT_BUNDLE_IDENTIFIER = wang.jianing.app.OpenInTerminalCore;' "$CORE_PBXPROJ" \
  | grep MARKETING_VERSION | head -1 | sed -E 's/.*= *//; s/;.*//')"
CORE_BUNDLE_ID="wang.jianing.app.OpenInTerminalCore"
CORE_SRC=()
while IFS= read -r f; do CORE_SRC+=("$f"); done < <(
  # Sources phase of the Core target = the swift files under OpenInTerminalCore/
  swift_sources "$CORE_PBXPROJ" "$CORE_DIR" "$CORE_NAME")
echo "Core: ${#CORE_SRC[@]} source files, version $CORE_VERSION"

for arch in $ARCHS_LIST; do
  d="$WORK/core-$arch"; mkdir -p "$d"
  swiftc -O -swift-version 5 -target "$arch-apple-macos$DEPLOY" \
    -module-name "$CORE_NAME" -parse-as-library \
    -import-objc-header "$CORE_DIR/$CORE_NAME.h" \
    -emit-library -emit-module -emit-module-path "$d/$CORE_NAME.swiftmodule" \
    -Xlinker -install_name -Xlinker "@rpath/$CORE_NAME.framework/Versions/A/$CORE_NAME" \
    -framework ScriptingBridge -framework Cocoa -framework Carbon \
    "${CORE_SRC[@]}" -o "$d/$CORE_NAME"
done
cp "$WORK/core-arm64/$CORE_NAME" "$WORK/$CORE_NAME.universal"

# ---------------------------------------------------------------- Apps
for APP in $APPS; do
  PROJ_DIR="$REPO/$APP"
  PBX="$PROJ_DIR/$APP.xcodeproj/project.pbxproj"
  TGT_DIR="$PROJ_DIR/$APP"
  BUNDLE_ID="$(setting "$PBX" PRODUCT_BUNDLE_IDENTIFIER)"
  VERSION="$(setting "$PBX" MARKETING_VERSION)"
  ENT="$PROJ_DIR/$(setting "$PBX" CODE_SIGN_ENTITLEMENTS)"
  [ -f "$ENT" ] || { echo "entitlements not found: $ENT" >&2; exit 1; }

  SRC=()
  while IFS= read -r f; do SRC+=("$f"); done < <(swift_sources "$PBX" "$TGT_DIR" "$APP")
  echo "$APP: ${#SRC[@]} source files, $BUNDLE_ID $VERSION"

  for arch in $ARCHS_LIST; do
    d="$WORK/$APP-$arch"; mkdir -p "$d"
    swiftc -O -swift-version 5 -target "$arch-apple-macos$DEPLOY" \
      -module-name "${APP//-/_}" -I "$WORK/core-$arch" "$WORK/core-$arch/$CORE_NAME" \
      -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
      -framework Cocoa -framework ScriptingBridge \
      "${SRC[@]}" -o "$d/$APP"
  done

  BUNDLE="$OUT/$APP.app"
  C="$BUNDLE/Contents"
  mkdir -p "$C/MacOS" "$C/Resources" "$C/Frameworks"
  cp "$WORK/$APP-arm64/$APP" "$C/MacOS/$APP"

  # embedded framework (versioned layout)
  FW="$C/Frameworks/$CORE_NAME.framework"
  mkdir -p "$FW/Versions/A/Resources"
  cp "$WORK/$CORE_NAME.universal" "$FW/Versions/A/$CORE_NAME"
  resolve_plist "$CORE_DIR/Info.plist" "$FW/Versions/A/Resources/Info.plist" \
    "DEVELOPMENT_LANGUAGE=en" "EXECUTABLE_NAME=$CORE_NAME" "PRODUCT_NAME=$CORE_NAME" \
    "PRODUCT_BUNDLE_IDENTIFIER=$CORE_BUNDLE_ID" "MARKETING_VERSION=$CORE_VERSION" \
    "CURRENT_PROJECT_VERSION=1"
  # Core's localized strings (group OpenInTerminal/*.lproj in the Core target)
  for lproj in "$REPO"/OpenInTerminal/*.lproj; do
    mkdir -p "$FW/Versions/A/Resources/$(basename "$lproj")"
    cp "$lproj/Localizable.strings" "$FW/Versions/A/Resources/$(basename "$lproj")/"
  done
  ln -s A "$FW/Versions/Current"
  ln -s "Versions/Current/$CORE_NAME" "$FW/$CORE_NAME"
  ln -s "Versions/Current/Resources" "$FW/Resources"

  # Info.plist
  resolve_plist "$TGT_DIR/Info.plist" "$C/Info.plist" \
    "DEVELOPMENT_LANGUAGE=en" "EXECUTABLE_NAME=$APP" "PRODUCT_NAME=$APP" \
    "PRODUCT_BUNDLE_IDENTIFIER=$BUNDLE_ID" "MARKETING_VERSION=$VERSION" \
    "MACOSX_DEPLOYMENT_TARGET=$DEPLOY"
  plutil -replace LSMinimumSystemVersion -string "$DEPLOY" "$C/Info.plist"
  plutil -replace CFBundleIconFile -string "$APP" "$C/Info.plist"

  # resources: icon, localized strings
  make_icns "$TGT_DIR/Assets.xcassets/AppIcon.appiconset" "$C/Resources/$APP.icns"
  for lproj in "$TGT_DIR"/*.lproj; do
    [ -d "$lproj" ] || continue
    mkdir -p "$C/Resources/$(basename "$lproj")"
    cp "$lproj"/*.strings "$C/Resources/$(basename "$lproj")/"
  done
  # Xcode ships .strings as binary plists
  find "$C/Resources" -name '*.strings' -exec plutil -convert binary1 {} \;

  # ad-hoc signing: framework first, then app with hardened runtime + entitlements
  codesign --force --options runtime -s - "$FW"
  codesign --force --options runtime --entitlements "$ENT" -s - "$BUNDLE"
  echo "built $BUNDLE"
done

rm -rf "$WORK"

# ---------------------------------------------------------------- verification
for APP in $APPS; do
  B="$OUT/$APP.app"
  echo "== $APP"
  echo -n "archs: "; lipo -archs "$B/Contents/MacOS/$APP"
  plutil -lint "$B/Contents/Info.plist"
  codesign --verify --deep --strict "$B" && echo "codesign verify ok"
done
