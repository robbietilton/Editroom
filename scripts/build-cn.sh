#!/bin/bash
# Builds Editroom CN, the Chinese edition, from source with only the Command Line Tools: no Xcode, Sparkle or
# network needed. The sources stay English; CN/translations.json is applied to a copy at build time, so merging
# upstream stays clean.
#
#   scripts/build-cn.sh              build/Editroom CN.app, in Chinese
#   scripts/build-cn.sh --english    the same build with the interface left in English, to tell a translation
#                                    problem from a build problem
#   scripts/build-cn.sh --install    build, then replace /Applications/Editroom CN.app (quitting it first)
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
NAME="Editroom CN"
BUNDLE_ID="com.wonderassembly.EditroomCN"
BUILD="$ROOT/build"
APP="$BUILD/$NAME.app"
SRC="$BUILD/cn-src"
LANGUAGE=cn
INSTALL=0
for arg in "$@"; do
  case "$arg" in
    --english) LANGUAGE=en ;;
    --install) INSTALL=1 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

# The version is whatever the Xcode project would ship.
PROJECT="$ROOT/Editroom.xcodeproj/project.pbxproj"
VERSION=$(sed -n 's/.*MARKETING_VERSION = \([^;]*\);.*/\1/p' "$PROJECT" | head -1)
BUILD_NUMBER=$(sed -n 's/.*CURRENT_PROJECT_VERSION = \([^;]*\);.*/\1/p' "$PROJECT" | head -1)
[[ "$VERSION" =~ ^[0-9]+([.][0-9A-Za-z]+)*$ ]] || { echo "Can't read MARKETING_VERSION from $PROJECT" >&2; exit 1; }
[[ "$BUILD_NUMBER" =~ ^[0-9]+$ ]] || { echo "Can't read CURRENT_PROJECT_VERSION from $PROJECT" >&2; exit 1; }

rm -rf "$SRC" "$APP"
mkdir -p "$SRC" "$APP/Contents/MacOS" "$APP/Contents/Resources"

# A copy of the sources: the originals stay English so upstream merges cleanly.
rsync -a --include='*/' --include='*.swift' --exclude='*' "$ROOT/Editroom/" "$SRC/"
if [ "$LANGUAGE" = cn ]; then
  python3 -I "$ROOT/CN/apply_translations.py"
fi

set -- "$SRC"/*/*.swift
echo "Compiling $# Swift files…"
# Xcode 27's SDK makes @State a macro whose plugin ships with Xcode only. Xcode 26's still has it as a property
# wrapper, and the sources build with Xcode 26 or later: so build against the newest Xcode 26 SDK. What that SDK
# doesn't have is left out by NO_GENERABLE_MACROS (RecipeOut in LocalBrain.swift) and NO_SDK_27 (SceneTags.describe).
SDK="$(xcrun --show-sdk-path)"
for candidate in "$(dirname "$SDK")"/MacOSX26.*.sdk; do
  [ -d "$candidate" ] && SDK="$candidate"
done
xcrun swiftc \
  -module-name Editroom -parse-as-library -swift-version 5 \
  -target arm64-apple-macos14.0 -sdk "$SDK" \
  -O -whole-module-optimization -D NO_GENERABLE_MACROS -D NO_SDK_27 -D EDITROOM_CN \
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  -o "$APP/Contents/MacOS/Editroom" \
  "$@"

# What the Xcode target copies in: ffmpeg beside the executable, the base movie in Resources.
cp "$ROOT/Vendor/ffmpeg/ffmpeg" "$APP/Contents/MacOS/ffmpeg"
cp "$ROOT/Editroom/Resources/Base.mp4" "$APP/Contents/Resources/"

# Xcode compiles the asset catalog (icon, accent colour) with actool, which ships with Xcode only. An installed
# Editroom has the same catalog compiled, so take that; without one, iconutil can still make the icon.
INSTALLED="/Applications/Editroom.app/Contents/Resources/Assets.car"
if [ -f "$INSTALLED" ]; then
  cp "$INSTALLED" "$APP/Contents/Resources/Assets.car"
else
  ICONSET="$BUILD/AppIcon.iconset"
  rm -rf "$ICONSET"
  mkdir -p "$ICONSET"
  # iconutil wants pixel sizes: a 128-point icon at 2x is icon_256x256@2x.png.
  for spec in "16 1" "16 2" "32 1" "32 2" "128 1" "128 2" "256 1" "256 2" "512 1" "512 2"; do
    set -- $spec
    px=$(( $1 * $2 ))
    cp "$ROOT/Editroom/Assets.xcassets/AppIcon.appiconset/icon_$1x$1@$2x.png" "$ICONSET/icon_${px}x${px}$2x.png"
  done
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
fi

PLIST="$APP/Contents/Info.plist"
cp "$ROOT/CN/Info-CN.plist" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" -c "Set :CFBundleVersion $BUILD_NUMBER" "$PLIST"
plutil -convert binary1 "$PLIST"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Signed ad hoc: enough to run on this Mac. No hardened runtime, so nothing has to come from a Team ID.
codesign --force --sign - "$APP/Contents/MacOS/ffmpeg"
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"

if [ "$INSTALL" = 1 ]; then
  DEST="/Applications/$NAME.app"
  osascript -e "tell application id \"$BUNDLE_ID\" to quit" 2>/dev/null || true
  sleep 2
  rm -rf "$DEST"
  ditto "$APP" "$DEST"
  echo "Installed $DEST"
else
  echo "Built $APP"
fi
du -sh "$APP"
