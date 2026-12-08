#!/bin/sh
# Builds Sanad.tipa: a TrollStore package holding Payload/Sanad.app.
#
# Needs an iPhoneOS SDK, clang with lld, and ldid. Point at them with SDK, CC
# and LDID. The deb's daemon is a separate build (build.sh at the repo root).
set -e

ROOT=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$ROOT/.." && pwd)
SDK=${SDK:-/tmp/sdks/iPhoneOS16.5.sdk}
CC=${CC:-clang}
LDID=${LDID:-ldid}
TARGET=${TARGET:-arm64-apple-ios15.0}
VERSION=$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$ROOT/Info.plist" 2>/dev/null \
          || sed -n '/CFBundleShortVersionString/{n;s/.*<string>\(.*\)<\/string>.*/\1/p;}' "$ROOT/Info.plist")
# A version has to name exactly one artifact: CI passes the run number, which
# goes into CFBundleVersion and into the file name, so two builds of the same
# source are never the same .tipa.
BUILD=${BUILD_NUMBER:-$(sed -n '/CFBundleVersion/{n;s/.*<string>\(.*\)<\/string>.*/\1/p;}' "$ROOT/Info.plist")}

OUT="$REPO/out/tipa"
APP="$OUT/Payload/Sanad.app"
rm -rf "$OUT"
mkdir -p "$APP" "$REPO/dist"

echo "== compiling for $TARGET"
"$CC" -target "$TARGET" -isysroot "$SDK" -fobjc-arc -O2 -Wall -fuse-ld=lld \
    -o "$APP/Sanad" \
    "$ROOT/main.m" \
    "$ROOT/SanadAppDelegate.m" \
    "$ROOT/SanadChatViewController.m" \
    "$ROOT/SanadDiagnosticsViewController.m" \
    "$ROOT/SanadFileViewController.m" \
    "$ROOT/SanadDaemon.m" \
    "$ROOT/SanadNames.m" \
    -framework UIKit -framework Foundation -framework CoreGraphics -framework QuartzCore

sed "/CFBundleVersion/{n;s|<string>.*</string>|<string>'"$BUILD"'</string>|;}" "$ROOT/Info.plist" > "$APP/Info.plist"
cp "$ROOT/Icon-60@2x.png" "$ROOT/Icon-60@3x.png" "$APP/"
printf 'APPL????' > "$APP/PkgInfo"

echo "== signing"
( cd /tmp && "$LDID" -S"$ROOT/entitlements.plist" "$APP/Sanad" )

TIP="$REPO/dist/Sanad-$VERSION-b$BUILD.tipa"
rm -f "$TIP"
( cd "$OUT" && zip -qry "$TIP" Payload )

echo "== $TIP"
ls -l "$TIP"
shasum -a 256 "$TIP" 2>/dev/null || sha256sum "$TIP"
unzip -l "$TIP"
