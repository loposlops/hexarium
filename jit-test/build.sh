#!/bin/bash
# Builds the JIT test IPA, plus a simulator copy that only checks that the app opens.
set -euo pipefail
cd "$(dirname "$0")"; rm -rf out; mkdir -p out/Payload out/sim
make(){ # sdk target folder
  local app="$3/HexariumJIT.app"; mkdir -p "$app"; cp Info.plist "$app/"
  xcrun --sdk "$1" clang -target "$2" -isysroot "$(xcrun --sdk "$1" --show-sdk-path)" -fobjc-arc -O2 -Wall -Wno-unused-variable main.m \
    -framework UIKit -framework Foundation -o "$app/HexariumJIT"
  sips -z 120 120 ../assets/icon-1024.png --out "$app/Icon60@2x.png" >/dev/null
  sips -z 180 180 ../assets/icon-1024.png --out "$app/Icon60@3x.png" >/dev/null
}
make iphoneos arm64-apple-ios15.0 out/Payload
cat > out/ent.plist <<'P'
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>get-task-allow</key><true/></dict></plist>
P
codesign -f -s - --entitlements out/ent.plist out/Payload/HexariumJIT.app
(cd out && zip -qry Hexarium-JIT-test.ipa Payload)
make iphonesimulator "$(uname -m)-apple-ios15.0-simulator" out/sim
