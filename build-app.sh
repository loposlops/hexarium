#!/bin/bash
# Packs the app, the engine (out/engine) and ANGLE (out/angle) into an IPA, plus an engine-less simulator copy.
set -euo pipefail
R=$PWD; O=$R/out/app; rm -rf "$O"; mkdir -p "$O/Payload" "$O/sim"
make(){ # sdk target folder extra...
  local sdk=$1 t=$2 app="$3/Hexarium.app"; shift 3; mkdir -p "$app"
  n=${BUILD_NUMBER:-1}; sed -e "s#<string>1</string>#<string>$n</string>#" -e "s#<string>1.0</string>#<string>0.$n</string>#" app/Info.plist > "$app/Info.plist"; cp app/selftest.bin "$app/"
  xcrun --sdk $sdk clang -target $t -isysroot "$(xcrun --sdk $sdk --show-sdk-path)" -fobjc-arc -O2 -Wall -I"$R/out/engine" app/main.m "$@" \
    -framework UIKit -framework Foundation -framework QuartzCore -framework CoreGraphics -framework UniformTypeIdentifiers -framework CoreMotion -framework Photos -framework AVFoundation -framework IOSurface -lz \
    -Wl,-rpath,@executable_path/Frameworks -o "$app/Hexarium"
  sips -z 120 120 assets/icon-1024.png --out "$app/Icon60@2x.png" >/dev/null; sips -z 180 180 assets/icon-1024.png --out "$app/Icon60@3x.png" >/dev/null
}
make iphoneos arm64-apple-ios15.0 "$O/Payload" "$R/out/engine/libqemu-arm.dylib" "$R/out/prep/libhexprep.a" -framework Security -framework SystemConfiguration -lresolv
A="$O/Payload/Hexarium.app"; mkdir -p "$A/Frameworks"; cp LICENSE "$A/LICENSE.txt"
cp "$R/out/engine/libqemu-arm.dylib" "$A/Frameworks/"; strip -x "$A/Frameworks/libqemu-arm.dylib" || true
# Copies of the engine for a firmware preparation's boots: each copy has its own QEMU, and a QEMU starts once.
for k in 1 2 3; do cp "$A/Frameworks/libqemu-arm.dylib" "$A/Frameworks/libqemu-prep$k.dylib"; install_name_tool -id "@rpath/libqemu-prep$k.dylib" "$A/Frameworks/libqemu-prep$k.dylib"; done
cp "$R/out/prep/Chestnut-LICENSE.txt" "$A/" 2>/dev/null || true
[ -d "$R/out/guest" ] && cp -R "$R/out/guest" "$A/Guest" || echo "NO GUEST TOOLS IN THIS BUILD"
[ -d "$R/out/angle/libEGL.framework" ] && cp -R "$R"/out/angle/*.framework "$A/Frameworks/" && cp "$R/out/angle/ANGLE-LICENSE.txt" "$A/" || echo "NO ANGLE IN THIS BUILD"
echo '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>get-task-allow</key><true/></dict></plist>' > "$O/ent.plist"
for f in "$A"/Frameworks/*; do codesign -f -s - "$f"; done
codesign -f -s - --entitlements "$O/ent.plist" "$A"
(cd "$O" && zip -qry Hexarium.ipa Payload); unzip -l "$O/Hexarium.ipa"
make iphonesimulator "$(uname -m)-apple-ios15.0-simulator" "$O/sim" app/stub.c 
