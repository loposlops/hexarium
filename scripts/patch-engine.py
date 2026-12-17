"""Hexarium's changes to the engine. Every one must apply, or the build stops."""
import sys
root = sys.argv[1]

def sub(path, *pairs):
    p = f"{root}/{path}"; s = open(p).read()
    for a, b in pairs:
        assert s.count(a) == 1, f"{path}: expected exactly one match for: {a[:70]!r}"
        s = s.replace(a, b)
    open(p, "w").write(s)

# JIT: StikDebug's universal.js protocol (brk #0xf00d, command in x16) instead of the older brk #0x69,
# then let the debugger go. A debugged process traps to it on every signal, and QEMU uses signals.
sub("tcg/region.c",
    ('"brk #0x69" :: "r" (addr), "r" (len) : "x0", "x1");',
     '"mov x16, #1\\n"\n         "brk #0xf00d\\n"\n         "mov x16, #0\\n"\n         "brk #0xf00d" :: "r" (addr), "r" (len) : "x0", "x1", "x16", "memory");'),
    ("            break_prepare_jit_region(buf_rx, size);",
     '            break_prepare_jit_region(buf_rx, size);\n'
     '            for (int i = 0; i < 200 && is_debugger_attached(); i++) {\n                usleep(10000);\n            }\n'
     '            fprintf(stderr, "[hexarium] JIT buffer %zu MB ready, debugger %s\\n", size >> 20,\n'
     '                    is_debugger_attached() ? "still attached" : "released");'))

# ANGLE comes as frameworks on iOS.
sub("hw/arm/gles-host-angle.c.inc",
    ('*egl_name = "libEGL.dylib", *gles_name = "libGLESv2.dylib"',
     '*egl_name = "libEGL.framework/libEGL", *gles_name = "libGLESv2.framework/libGLESv2"'))

# The library script is written for macOS. "-undefined dynamic_lookup" would also hide missing symbols.
sub("contrib/macos-app/make-dylib-macos.sh",
    ("    -mmacosx-version-min=12.0\n", "    $HEX_CFLAGS\n"),
    ("-Wl,-undefined,dynamic_lookup)", "-Wl,-rpath,@loader_path)"),
    ("_qemu_ios_main\n", "_qemu_ios_main\n_qemu_ios_set_foreground\n"))
