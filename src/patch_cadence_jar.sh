#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 the mcmetal-ios authors. Part of mcmetal-ios; see LICENSE and NOTICE.
#
# Retarget natives/libmcmetal.dylib inside a Cadence jar from macOS to iOS.
# Usage: patch_cadence_jar.sh <in.jar> <libmcshim.dylib> <out.jar>
# Needs Xcode command line tools (vtool, install_name_tool, codesign, nm, otool, zip).
set -euo pipefail

JAR_IN="${1:?usage: $0 <in.jar> <libmcshim.dylib> <out.jar>}"
SHIM="${2:?missing shim dylib}"
JAR_OUT="${3:?missing output jar}"

mkdir -p "$(dirname "$JAR_OUT")"
JAR_OUT="$(cd "$(dirname "$JAR_OUT")" && pwd)/$(basename "$JAR_OUT")"
WORK="$(mktemp -d)"
mkdir -p "$WORK/natives"

echo "== Extract natives/libmcmetal.dylib"
unzip -q -o "$JAR_IN" natives/libmcmetal.dylib -d "$WORK"
LIB="$WORK/natives/libmcmetal.dylib"
lipo -info "$LIB"
vtool -show-build "$LIB" || true

echo "== 1/4 Retarget platform macOS -> iOS 16.0"
SDKVER="$(xcrun --sdk iphoneos --show-sdk-version)"
vtool -set-build-version ios 16.0 "$SDKVER" -replace -output "$LIB.ios" "$LIB"
mv "$LIB.ios" "$LIB"

echo "== 2/4 Rewrite load commands"
SYS=/System/Library/Frameworks
# Cadence extracts libmcmetal.dylib to <app data container>/tmp/mcmetalXXXX/, so "../../Documents" is the app's
# Documents folder on every install. Put libmcshim.dylib there (visible in the Files app next to "instances").
# Override with SHIM_LOAD_PATH if you want another location.
SHIM_ID="${SHIM_LOAD_PATH:-@loader_path/../../Documents/libmcshim.dylib}"
chg() { install_name_tool -change "$1" "$2" "$LIB"; }
# macOS-only frameworks -> our shim (it re-exports CoreVideo)
chg "$SYS/AppKit.framework/Versions/C/AppKit"                "$SHIM_ID"
chg "$SYS/CoreGraphics.framework/Versions/A/CoreGraphics"    "$SHIM_ID"
chg "$SYS/IOKit.framework/Versions/A/IOKit"                  "$SHIM_ID"
chg "$SYS/CoreVideo.framework/Versions/A/CoreVideo"          "$SHIM_ID"
# frameworks that exist on iOS but with flat (non-"Versions") paths
chg "$SYS/Foundation.framework/Versions/C/Foundation"        "$SYS/Foundation.framework/Foundation"
chg "$SYS/Metal.framework/Versions/A/Metal"                  "$SYS/Metal.framework/Metal"
chg "$SYS/MetalFX.framework/Versions/A/MetalFX"              "$SYS/MetalFX.framework/MetalFX"
chg "$SYS/QuartzCore.framework/Versions/A/QuartzCore"        "$SYS/QuartzCore.framework/QuartzCore"
chg "$SYS/CoreFoundation.framework/Versions/A/CoreFoundation" "$SYS/CoreFoundation.framework/CoreFoundation"
# where dyld looks for the shim: next to the dylib, or in the app's Frameworks dir
install_name_tool -add_rpath "@loader_path" "$LIB"
install_name_tool -add_rpath "@executable_path/Frameworks" "$LIB"

echo "== 3/4 Verify"
otool -L "$LIB"
if otool -L "$LIB" | grep -E "Versions/|AppKit|IOKit"; then
  echo "ERROR: macOS-only dependency still present"; exit 1
fi
vtool -show-build "$LIB"
# every symbol we redirected to the shim must really be exported by it
nm -gU "$SHIM" | awk '{print $NF}' | sort -u > "$WORK/shim.exports"
nm -u "$LIB" | awk '{print $NF}' | grep -E '^_(CVDisplayLink|IO[A-Za-z]+|kIO|CGMainDisplayID|OBJC_CLASS_\$_NSScreen)' | sort -u > "$WORK/needed.txt" || true
echo "symbols redirected to shim:"; cat "$WORK/needed.txt"
MISSING="$(comm -23 "$WORK/needed.txt" "$WORK/shim.exports" || true)"
if [ -n "$MISSING" ]; then echo "ERROR: shim is missing:"; echo "$MISSING"; exit 1; fi

echo "== 4/4 Ad-hoc sign + repack jar"
codesign --force --sign - "$LIB"
codesign -dv "$LIB" 2>&1 | head -5
cp "$SHIM" "$WORK/natives/libmcshim.dylib"
codesign --force --sign - "$WORK/natives/libmcshim.dylib"
cp "$JAR_IN" "$JAR_OUT"
( cd "$WORK" && zip -q -X -u "$JAR_OUT" natives/libmcmetal.dylib natives/libmcshim.dylib )
unzip -l "$JAR_OUT" | grep -E "natives/"
echo "OK -> $JAR_OUT"
