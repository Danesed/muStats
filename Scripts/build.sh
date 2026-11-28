#!/bin/bash
# Builds μStats and assembles a launchable .app bundle.
#
# SwiftPM cannot produce an app bundle, and a menu bar app needs one: LSUIElement,
# a bundle identifier for UserDefaults and notifications, and a code signature so
# macOS will grant it a status item. So we build the binary and wrap it here.
#
#   Scripts/build.sh            → debug build
#   Scripts/build.sh release    → optimised build
#   Scripts/build.sh release --arch arm64 --arch x86_64
#                               → optimised build for Apple silicon and Intel Macs
set -euo pipefail

cd "$(dirname "$0")/.."
CONFIG="${1:-debug}"

swift build -c "$CONFIG" "${@:2}"

BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
APP="$BIN_DIR/muStats.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"

cp "$BIN_DIR/muStats" "$APP/Contents/MacOS/muStats"

# The fan helper travels inside the bundle, uninstalled: copying it into
# /Library/PrivilegedHelperTools is the one privileged step, and it happens only
# when the user asks for fan control in the Tools tab.
if [ -f "$BIN_DIR/MuStatsFanHelper" ]; then
  cp "$BIN_DIR/MuStatsFanHelper" "$APP/Contents/Resources/MuStatsFanHelper"
fi

# SwiftPM's swiftbuild backend (the default from Xcode 27) links with the deployment
# target as the SDK version, so the binary claims it was built against macOS 14.
# AppKit reads that claim to decide whether the app gets the current system design or
# the compatibility look, so it is put back to the SDK the build actually used.
# A universal binary reports one build version per architecture; they are the same.
MIN_OS="$(vtool -show-build "$APP/Contents/MacOS/muStats" | awk '/minos/ { print $2; exit }')"
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
vtool -set-build-version macos "$MIN_OS" "$SDK_VERSION" -replace \
  -output "$APP/Contents/MacOS/muStats" "$APP/Contents/MacOS/muStats"
cp Resources/Info.plist "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Translations: each language's strings table goes where Bundle.main looks for it.
for lproj in Resources/*.lproj; do
  [ -d "$lproj" ] && ditto "$lproj" "$APP/Contents/Resources/$(basename "$lproj")"
done

# An Icon Composer file is the Liquid Glass icon. actool compiles it into the asset
# catalog macOS 26 draws the glass from, plus a flattened AppIcon.icns that macOS 14
# and 15 use instead, and naming it in CFBundleIconName is what makes the system pick
# the catalog over the .icns. Without one, the plain .icns is all there is.
if [ -d Resources/AppIcon.icon ]; then
  xcrun actool "$PWD/Resources/AppIcon.icon" --compile "$APP/Contents/Resources" \
    --app-icon AppIcon --platform macosx --target-device mac \
    --minimum-deployment-target "$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' Resources/Info.plist)" \
    --output-partial-info-plist "$BIN_DIR/AppIcon-partial.plist" >/dev/null
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconName string AppIcon" "$APP/Contents/Info.plist"
  # actool's flattened .icns scales the one design to every size. A hand-cut .icns
  # beside the .icon replaces it, so macOS 14 and 15 get the simpler small sizes.
  if [ -f Resources/AppIcon.icns ]; then
    cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
  fi
elif [ -f Resources/AppIcon.icns ]; then
  cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi

# SwiftPM emits the UI target's resources as a bundle beside the binary. A signed app
# may hold resources only under Contents/Resources: putting this beside Contents leaves
# an unsealed object at the bundle root. Logo resolves this packaged location before it
# falls back to SwiftPM's development accessor.
#
# Named exactly rather than globbed: a tree built under an earlier package name leaves
# that name's bundle in the bin directory forever, and a glob ships both.
BUNDLE="$BIN_DIR/muStats_MuStatsUI.bundle"
if [ -d "$BUNDLE" ]; then
  cp -R "$BUNDLE" "$APP/Contents/Resources/"
  # SwiftPM names the bundle after the checkout folder ("<folder>.MuStatsUI.resources"),
  # so a clone in a differently named folder would ship a different identifier.
  # A plain `swift build` lays the bundle out flat, with no Info.plist and so no
  # identifier to fix.
  for PLIST in "$APP/Contents/Resources/muStats_MuStatsUI.bundle/Contents/Info.plist" \
               "$APP/Contents/Resources/muStats_MuStatsUI.bundle/Info.plist"; do
    if [ -f "$PLIST" ]; then
      /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.danesed.muStats.resources" "$PLIST"
    fi
  done
else
  echo "error: $BUNDLE is missing; the app would launch with no logo" >&2
  exit 1
fi

# Sparkle is a framework, and the binary asks for it at @rpath. SwiftPM leaves a copy
# beside the binary, which is why the bare `.build/debug/muStats` runs; the bundle
# needs its own, because the executable inside it resolves @rpath through
# @executable_path/../Frameworks (see Package.swift).
#
# ditto rather than cp -R: a framework is a tree of symlinks into Versions/, and the
# ones that go missing here are the ones codesign refuses to sign later.
SPARKLE="$BIN_DIR/Sparkle.framework"
if [ -d "$SPARKLE" ]; then
  rm -rf "$APP/Contents/Frameworks/Sparkle.framework"
  ditto "$SPARKLE" "$APP/Contents/Frameworks/Sparkle.framework"
else
  echo "error: $SPARKLE is missing; the app would not launch" >&2
  exit 1
fi

# Sparkle writes "1.2 is now available—you have 1.1", and nothing else this app puts on
# screen uses an em dash. Only the English values are rewritten: the keys are what the
# framework looks strings up by, so changing one loses the translation entirely, and the
# other languages are somebody else's prose. Patched here rather than upstream because
# Scripts/release.sh signs the framework after this runs, so the signature covers it.
python3 - "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/Resources/Base.lproj/Sparkle.strings" <<'PY'
import plistlib, sys

path = sys.argv[1]
with open(path, 'rb') as handle:
    strings = plistlib.load(handle)

patched = {key: value.replace('available—you have', 'available, you have')
           for key, value in strings.items()}
if patched != strings:
    with open(path, 'wb') as handle:
        plistlib.dump(patched, handle, fmt=plistlib.FMT_BINARY)
PY

# The WidgetKit extension. An app extension is a bundle inside the app's PlugIns, with
# its own Info.plist naming the WidgetKit extension point, its own strings, and a
# sandbox entitlement: WidgetKit loads only sandboxed extensions. It is signed before
# the app, whose signature then seals it.
EXT="$APP/Contents/PlugIns/MuStatsWidgets.appex"
mkdir -p "$EXT/Contents/MacOS" "$EXT/Contents/Resources"
cp "$BIN_DIR/MuStatsWidgets" "$EXT/Contents/MacOS/MuStatsWidgets"
WIDGET_MIN_OS="$(vtool -show-build "$EXT/Contents/MacOS/MuStatsWidgets" | awk '/minos/ { print $2; exit }')"
vtool -set-build-version macos "$WIDGET_MIN_OS" "$SDK_VERSION" -replace \
  -output "$EXT/Contents/MacOS/MuStatsWidgets" "$EXT/Contents/MacOS/MuStatsWidgets"
cp Resources/Widgets/Info.plist "$EXT/Contents/Info.plist"
# The extension carries the app's version, so the system never sees the two disagree.
for key in CFBundleShortVersionString CFBundleVersion; do
  /usr/libexec/PlistBuddy -c "Set :$key $(/usr/libexec/PlistBuddy -c "Print :$key" "$APP/Contents/Info.plist")" \
    "$EXT/Contents/Info.plist"
done
for lproj in Resources/Widgets/*.lproj; do
  [ -d "$lproj" ] && ditto "$lproj" "$EXT/Contents/Resources/$(basename "$lproj")"
done
codesign --force --sign - --timestamp=none --entitlements Resources/Widgets/Widgets.entitlements \
  "$EXT" >/dev/null 2>&1 || {
  echo "error: could not sign the widget extension" >&2
  exit 1
}

# Ad-hoc signature. Without any signature macOS refuses some window-server
# privileges a status item needs. The framework first: the strings patch above broke
# its seal, and signing only the outer bundle leaves `codesign --verify --deep`
# failing on a local build.
codesign --force --sign - --timestamp=none \
  "$APP/Contents/Frameworks/Sparkle.framework" >/dev/null 2>&1 || true
codesign --force --sign - --timestamp=none "$APP" >/dev/null 2>&1 || {
  echo "warning: codesign failed; the app may still run" >&2
}

echo "$APP"
