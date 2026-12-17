#!/bin/bash
# Builds ANGLE (OpenGL ES on top of Metal) for iPhone: libEGL.framework and libGLESv2.framework. Roughly 10 GB of disk.
set -euo pipefail
ROOT=$PWD; D=$ROOT/work-angle; mkdir -p "$D" "$ROOT/out/angle"; cd "$D"
ANGLE=3d5feae4378fee3404431223d908446041348761; DEPOT=9cb87e7cca51147a3b8f39033e561736f8460652   # as the engine was tested with
NINJA=$(command -v ninja)
fetch(){ git init -q "$1"; git -C "$1" fetch -q --depth 1 "$2" "$3"; git -C "$1" checkout -q --detach FETCH_HEAD; }
fetch angle https://github.com/google/angle.git $ANGLE
fetch depot_tools https://chromium.googlesource.com/chromium/tools/depot_tools.git $DEPOT
export PATH="$D/depot_tools:$PATH" DEPOT_TOOLS_UPDATE=0
(cd depot_tools && ./ensure_bootstrap >/dev/null 2>&1 || true)
cat > .gclient <<'C'
solutions=[{"name":"angle","url":"https://github.com/google/angle.git","managed":False,"custom_deps":{},"custom_vars":{"checkout_angle_cl_deps":False,"checkout_angle_dawn_deps":False,"checkout_angle_internal":False,"checkout_angle_restricted_traces":False,"checkout_angle_mesa":False,"download_remoteexec_cfg":False}}]
target_os=["ios"]
C
gclient sync --shallow --no-history -j6 2>&1 | tail -30
cd angle
# Find libGLESv2 next to libEGL, not next to the main program: inside LiveContainer those are different apps.
python3 - <<'P'
p = "src/common/system_utils_posix.cpp"; s = open(p).read()
a = 'directory = GetExecutableDirectory() + "/Frameworks/";'
assert s.count(a) == 1
open(p, "w").write(s.replace(a, 'directory = GetModuleDirectoryAndGetError(errorOut) + "../";'))
P
buildtools/mac/gn gen out/ios --args='target_os="ios" target_cpu="arm64" target_environment="device" ios_enable_code_signing=false is_debug=false is_component_build=false symbol_level=0 angle_enable_metal=true angle_enable_gl=false angle_enable_vulkan=false angle_enable_null=false angle_build_tests=false angle_build_all=false use_remoteexec=false use_siso=false clang_use_chrome_plugins=false use_custom_libcxx=false treat_warnings_as_errors=false'
"$NINJA" -C out/ios libEGL libGLESv2
for f in libEGL libGLESv2; do cp -R "out/ios/$f.framework" "$ROOT/out/angle/"; xcrun vtool -show-build "$ROOT/out/angle/$f.framework/$f"; xcrun otool -L "$ROOT/out/angle/$f.framework/$f"; done
cp LICENSE "$ROOT/out/angle/ANGLE-LICENSE.txt"
