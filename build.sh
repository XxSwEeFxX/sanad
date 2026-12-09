#!/bin/sh
# Cross build of the sanad daemon deb on Linux: clang, the iPhoneOS SDK,
# ld64.lld and ldid. No macOS, no Theos.
set -e
SDK=${SDK:-/tmp/sdks/iPhoneOS16.5.sdk}
CC=${CC:-clang}
LDID=${LDID:-ldid}
ROOT=$(cd "$(dirname "$0")" && pwd)
OUT=$ROOT/out
# A version has to name exactly one artifact. CI passes a per-build suffix
# (0.2.1.ci.4817...), so two builds never share a version string.
VERSION=${SANAD_VERSION:-$(awk '/^Version:/{print $2}' "$ROOT/debian/control")}
ARCH=$(awk '/^Architecture:/{print $2}' "$ROOT/debian/control")

rm -rf "$OUT"
mkdir -p "$OUT/sign" "$OUT/obj" "$OUT/pkg/DEBIAN" "$OUT/pkg/usr/libexec/sanad" "$OUT/pkg/basebin/LaunchDaemons"

# the logger is plain C and is also built and tested on the host, so it gets
# its own compile step rather than riding along in the ObjC one
$CC -target arm64-apple-ios16.3 -isysroot "$SDK" -O2 -Wall -c \
  -o "$OUT/obj/sanadlog.o" "$ROOT/daemon/sanadlog.c"

$CC -target arm64-apple-ios16.3 -isysroot "$SDK" -fobjc-arc -O2 -Wall -fuse-ld=lld \
  -sectcreate __TEXT __info_plist "$ROOT/daemon/Info.plist" \
  -o "$OUT/sanadd" "$ROOT/daemon/sanad.m" "$ROOT/daemon/sanadrelay.m" \
     "$ROOT/daemon/sanadprobe_core.m" "$OUT/obj/sanadlog.o" \
  -framework Foundation -framework UserNotifications -framework CoreFoundation \
  -framework CoreGraphics

cp "$OUT/sanadd" "$OUT/sign/sanadd"
# ldid resolves its argument oddly when the working directory holds a file of
# the same name, so sign from a neutral directory with absolute paths, and the
# entitlements flag takes no space.
(cd /tmp && "$LDID" -S"$ROOT/daemon/entitlements.plist" "$OUT/sign/sanadd")

# the remote control helper runs as mobile and is the only part that uses the
# network. It is signed like the daemon so it can also be run from a root shell
# on this phone: a binary launched from a shell is judged by that shell's
# signing context, and an empty entitlement set was killed at exec.
$CC -target arm64-apple-ios16.3 -isysroot "$SDK" -fobjc-arc -O2 -Wall -fuse-ld=lld \
  -o "$OUT/sanadctl" "$ROOT/daemon/sanadctl.m" \
  -framework Foundation -framework CoreFoundation
$CC -target arm64-apple-ios16.3 -isysroot "$SDK" -fobjc-arc -O2 -Wall -fuse-ld=lld \
  -o "$OUT/sanadprobe" "$ROOT/daemon/sanadprobe.m" "$ROOT/daemon/sanadprobe_core.m" \
  -framework Foundation -framework CoreFoundation -framework CoreGraphics
cp "$OUT/sanadprobe" "$OUT/sign/sanadprobe"
(cd /tmp && "$LDID" -S"$ROOT/daemon/entitlements.plist" "$OUT/sign/sanadprobe")
cp "$OUT/sign/sanadprobe" "$OUT/pkg/usr/libexec/sanad/sanadprobe"

cp "$OUT/sanadctl" "$OUT/sign/sanadctl"
(cd /tmp && "$LDID" -S"$ROOT/daemon/entitlements.plist" "$OUT/sign/sanadctl")
cp "$OUT/sign/sanadctl" "$OUT/pkg/usr/libexec/sanad/sanadctl"

cp "$OUT/sign/sanadd" "$OUT/pkg/usr/libexec/sanad/sanadd"
cp "$ROOT/tools/diag" "$OUT/pkg/usr/libexec/sanad/diag"
cp "$ROOT/launchd/com.abdullah.sanad.daemon.plist" "$OUT/pkg/basebin/LaunchDaemons/"
cp "$ROOT/launchd/com.abdullah.sanad.control.plist" "$OUT/pkg/basebin/LaunchDaemons/"
sed "s/^Version: .*/Version: $VERSION/" "$ROOT/debian/control" > "$OUT/pkg/DEBIAN/control"
sed "s/^VERSION=.*/VERSION=$VERSION/" "$ROOT/debian/postinst" > "$OUT/pkg/DEBIAN/postinst"
cp "$ROOT/debian/postrm" "$OUT/pkg/DEBIAN/"

chmod 755 "$OUT/pkg/usr/libexec/sanad/sanadd" "$OUT/pkg/usr/libexec/sanad/diag" "$OUT/pkg/usr/libexec/sanad/sanadctl" "$OUT/pkg/usr/libexec/sanad/sanadprobe"
chmod 755 "$OUT/pkg/DEBIAN/postinst" "$OUT/pkg/DEBIAN/postrm"
chmod 644 "$OUT/pkg/basebin/LaunchDaemons/com.abdullah.sanad.daemon.plist" \
         "$OUT/pkg/basebin/LaunchDaemons/com.abdullah.sanad.control.plist"
chmod 644 "$OUT/pkg/DEBIAN/control"

mkdir -p "$ROOT/pool/com.abdullah.sanad"
DEB="$ROOT/pool/com.abdullah.sanad/com.abdullah.sanad_${VERSION}_${ARCH}.deb"
rm -f "$DEB"
dpkg-deb --build --root-owner-group "$OUT/pkg" "$DEB"
echo "built $DEB"
