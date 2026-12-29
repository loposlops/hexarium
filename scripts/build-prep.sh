#!/bin/bash
# libhexprep.a: Chestnut v0.0.16's firmware preparation (Rust), patched to run its boots in the app's own process
# (scripts/patch-chestnut.py), plus Hexarium's C entry (prep/), for arm64 iOS. Output: out/prep.
set -euo pipefail
R=$PWD; W=$R/work/chestnut; O=$R/out/prep
rm -rf "$W" "$O"; mkdir -p "$O" "$(dirname "$W")"
git clone -q --depth 1 --branch v0.0.16 https://github.com/blake-lucas/Chestnut "$W"
python3 scripts/patch-chestnut.py "$W"
cp -R prep "$W/crates/hexprep"
rustup target add aarch64-apple-ios
export IPHONEOS_DEPLOYMENT_TARGET=15.0
(cd "$W" && cargo build -p hexprep --release --target aarch64-apple-ios 2>&1 | tail -40)
cp "$W/target/aarch64-apple-ios/release/libhexprep.a" "$O/"
cp "$W/LICENSE" "$O/Chestnut-LICENSE.txt"
ls -la "$O"
