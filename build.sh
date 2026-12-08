#!/bin/sh
set -e
export PATH=/tmp/clang+llvm-17.0.6-x86_64-linux-gnu-ubuntu-22.04/bin:$PATH
SDK=/tmp/sdks/iPhoneOS16.5.sdk
SRC=/tmp/sanad/src
OUT=/tmp/sanad/out
rm -rf "$OUT"; mkdir -p "$OUT/sign"
clang -target arm64-apple-ios16.3 -isysroot $SDK -fobjc-arc -O2 -Wall -fuse-ld=lld \
  -sectcreate __TEXT __info_plist "$SRC/Info.plist" \
  -o "$OUT/sanadd" "$SRC/sanad.m" -framework Foundation -framework UserNotifications -framework CoreFoundation
cp "$OUT/sanadd" "$OUT/sign/sanadd"
cd /tmp
/tmp/ldid -S"$SRC/entitlements.plist" "$OUT/sign/sanadd"
cp "$OUT/sign/sanadd" "$OUT/sanadd"; chmod 755 "$OUT/sanadd"
echo '--- entitlements embedded:'
/tmp/ldid -e "$OUT/sanadd"
echo '--- info_plist section:'
llvm-objdump --macho --section-headers "$OUT/sanadd" | grep -i info_plist || echo missing
file "$OUT/sanadd"; ls -l "$OUT/sanadd"
