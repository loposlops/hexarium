#!/bin/bash
# Phase 1: build the qemu-ios engine for a real iPhone (arm64-apple-ios). No Apple firmware is used or included here.
set -uo pipefail
ROOT=$PWD; W=$ROOT/work; P=$W/prefix; LOG=$ROOT/logs; mkdir -p "$W" "$P" "$LOG"
MIN=15.0; SDK=$(xcrun --sdk iphoneos --show-sdk-path); CLANG=$(xcrun --sdk iphoneos --find clang); CXX=$(xcrun --sdk iphoneos --find clang++)
T="-target arm64-apple-ios$MIN -isysroot $SDK"
export PKG_CONFIG_LIBDIR=$P/lib/pkgconfig PKG_CONFIG_PATH=
step(){ local n=$1; shift; echo "::group::$n"; if "$@" > "$LOG/$n.log" 2>&1; then echo "OK $n" | tee -a "$LOG/summary.txt"; echo "::endgroup::"; else echo "FAIL $n" | tee -a "$LOG/summary.txt"; tail -60 "$LOG/$n.log"; echo "::endgroup::"; exit 1; fi; }
get(){ curl -fsSL --retry 3 --connect-timeout 20 -o "$W/$2" "$1" && mkdir -p "$W/$3" && tar xf "$W/$2" -C "$W/$3" --strip-components 1; }

cat > "$W/ios.ini" <<C
[binaries]
c = ['$CLANG','-target','arm64-apple-ios$MIN','-isysroot','$SDK']
cpp = ['$CXX','-target','arm64-apple-ios$MIN','-isysroot','$SDK']
objc = ['$CLANG','-target','arm64-apple-ios$MIN','-isysroot','$SDK']
ar = '$(xcrun --sdk iphoneos --find ar)'
strip = '$(xcrun --sdk iphoneos --find strip)'
pkg-config = '$(command -v pkg-config)'
[host_machine]
system = 'darwin'
subsystem = 'ios'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'
[properties]
needs_exe_wrapper = true
pkg_config_libdir = '$P/lib/pkgconfig'
C
M(){ local src=$1; shift; meson setup "$src/b" "$src" --cross-file "$W/ios.ini" --prefix "$P" --libdir lib --default-library static --buildtype release "$@" && ninja -k 0 -C "$src/b" && meson install --no-rebuild -C "$src/b"; }

step selftest python3 "$ROOT/tests/run.py"
step fetch-glib   get https://download.gnome.org/sources/glib/2.84/glib-2.84.4.tar.xz glib.txz glib
step fetch-pixman get https://www.cairographics.org/releases/pixman-0.46.4.tar.gz pixman.tgz pixman
step glib   M "$W/glib" -Dpcre2:jit=disabled -Dtests=false -Dintrospection=disabled -Dnls=disabled -Dglib_debug=disabled -Ddtrace=disabled -Dsysprof=disabled -Dman-pages=disabled
step pixman M "$W/pixman" -Dtests=disabled -Ddemos=disabled -Dgtk=disabled -Dlibpng=disabled -Da64-neon=disabled
# Chestnut keeps the iPhone 4's storage in an AES-encrypted qcow2 container, so the engine needs a crypto library.
# ftp.gnu.org is often slow or down: try its mirror network and a second mirror too
fetch_nettle(){ for u in https://ftp.gnu.org/gnu/nettle https://ftpmirror.gnu.org/nettle https://mirrors.kernel.org/gnu/nettle; do
  get "$u/nettle-3.10.2.tar.gz" nettle.tgz nettle && return 0; sleep 5; done; return 1; }
step fetch-nettle fetch_nettle
nettle(){ ( cd "$W/nettle" && CC="$CLANG $T" CC_FOR_BUILD="$(xcrun --sdk macosx --find clang) -isysroot $(xcrun --sdk macosx --show-sdk-path)" \
  ./configure --host=aarch64-apple-darwin --prefix="$P" --libdir="$P/lib" --disable-shared --enable-static --enable-mini-gmp \
  --disable-documentation --disable-openssl --enable-arm64-crypto && make -j"$(sysctl -n hw.ncpu)" && make install ) }
step nettle nettle

# Pinned, so a build only changes when we decide to update the engine
ENGINE=caccc2bd009c066718695ef20ac83e3541c45fcb   # Chestnut's engine: it reads the NAND containers Chestnut prepares
fetch_engine(){ git init -q "$W/qemu" && git -C "$W/qemu" fetch --depth 1 https://github.com/blake-lucas/qemu-ios "$ENGINE" && git -C "$W/qemu" checkout -q FETCH_HEAD; }
step fetch-engine fetch_engine
step patch-engine python3 "$ROOT/scripts/patch-engine.py" "$W/qemu"
# Graphics go through ANGLE (OpenGL ES on top of Metal): the engine's own iOS OpenGL ES path does not build.
# ANGLE must be built first (build-angle.sh, out/angle); the engine links its libraries and the app ships them.
ANGLE=3d5feae4378fee3404431223d908446041348761
angle_prefix(){ (
  for try in 1 2 3 4; do rm -rf "$W/angle"; git init -q "$W/angle" && cd "$W/angle" && git sparse-checkout set include && git fetch -q --depth 1 --filter=blob:none https://github.com/google/angle "$ANGLE" && git checkout -q FETCH_HEAD && [ -f include/GLES/gl.h ] && break; echo "angle headers: try $try failed"; sleep 10; done; [ -f "$W/angle/include/GLES/gl.h" ]
  mkdir -p out/ltm-metal
  cp "$ROOT/out/angle/libEGL.framework/libEGL" out/ltm-metal/libEGL.dylib
  cp "$ROOT/out/angle/libGLESv2.framework/libGLESv2" out/ltm-metal/libGLESv2.dylib
  ls -l out/ltm-metal
) }
step angle angle_prefix
# Upstream adds a macOS icon with Rez and signs for macOS here. An iOS binary needs neither, so just copy it.
cat > "$W/qemu/scripts/entitlement.sh" <<'C'
#!/bin/sh
[ "$1" = --install ] && shift
cp -f "$2" "$1"
C
chmod +x "$W/qemu/scripts/entitlement.sh"
git -C "$W/qemu" rev-parse HEAD > "$LOG/engine-commit.txt"
cfg(){ mkdir -p "$W/qemu/build" && cd "$W/qemu/build" && CC="$CLANG $T" CXX="$CXX $T" OBJCC="$CLANG $T" AR="$(xcrun --find ar)" RANLIB="$(xcrun --find ranlib)" STRIP="$(xcrun --find strip)" NM="$(xcrun --find nm)" \
  ../configure --cross-prefix="" --cpu=aarch64 --host-cc=cc --target-list=arm-softmmu --without-default-features --enable-system --enable-tcg --enable-slirp --enable-pixman --enable-fdt=internal \
  --disable-slirp-smbd --disable-cocoa --disable-coreaudio --disable-hvf --disable-vmnet --disable-tools --disable-guest-agent --disable-docs --disable-werror --with-coroutine=sigaltstack --audio-drv-list= --enable-nettle --disable-gcrypt --disable-gnutls -Dltm_angle_prefix="$W/angle" \
  --extra-cflags="-I$ROOT/compat -I$P/include" --extra-ldflags="-L$P/lib"; }
try(){ cfg && return; echo "---- meson log"; tail -150 "$W/qemu/build/meson-logs/meson-log.txt"; return 1; }
step configure try
cp "$W/qemu/build/meson-logs/meson-log.txt" "$LOG/" 2>/dev/null
# -k 0: collect every compile error in one run instead of stopping at the first
eng(){ cd "$W/qemu/build" && ninja -k 0 qemu-system-arm; }
echo "::group::engine"; if eng > "$LOG/engine.log" 2>&1; then echo "OK engine" | tee -a "$LOG/summary.txt"; else echo "FAIL engine" | tee -a "$LOG/summary.txt"; grep -nE "error:|undefined|Undefined|FAILED" "$LOG/engine.log" | sort -u -t: -k3 | head -120 | tee "$LOG/errors.txt"; echo "::endgroup::"; exit 1; fi; echo "::endgroup::"
step library env HEX_CFLAGS="-I$ROOT/compat -I$P/include" bash "$W/qemu/contrib/macos-app/make-dylib-macos.sh" "$W/qemu/build"
mkdir -p "$ROOT/out/engine" && cp "$W/qemu/build/libqemu-arm.dylib" "$W/qemu/contrib/ios-app/qemu-ios-ui.h" "$ROOT/out/engine/"
{ ls -l "$ROOT/out/engine"; xcrun vtool -show-build "$ROOT/out/engine/libqemu-arm.dylib"; xcrun otool -L "$ROOT/out/engine/libqemu-arm.dylib"; } | tee -a "$LOG/summary.txt"
