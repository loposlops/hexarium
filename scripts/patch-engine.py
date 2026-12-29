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

# The debugger may be asleep by the time a virtual machine starts, so the app takes the buffer when it opens
# and the engine picks up the ready one.
sub("tcg/region.c",
    ("static int alloc_code_gen_buffer_splitwx_vmremap(size_t size, Error **errp)\n{\n", r'''static uint8_t *hex_rw, *hex_rx;
static size_t hex_size;

int hexarium_jit_prepare(size_t size);
/* 0, or the number of the step that failed. Blocks until the debugger answers. */
int hexarium_jit_prepare(size_t size)
{
    mach_vm_address_t rx = 0;
    vm_prot_t cur, max;
    void *rw = mmap(NULL, size, PROT_READ | PROT_EXEC, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);

    if (rw == MAP_FAILED) {
        return 1;
    }
    if (mach_vm_remap(mach_task_self(), &rx, size, 0, VM_FLAGS_ANYWHERE, mach_task_self(),
                      (mach_vm_address_t)rw, false, &cur, &max, VM_INHERIT_NONE) != KERN_SUCCESS) {
        return 2;
    }
    if (mprotect((void *)rx, size, PROT_READ | PROT_EXEC) != 0) {
        return 3;
    }
#if TARGET_OS_IPHONE && !TARGET_OS_SIMULATOR
    /* iOS 26+: StikDebug's script stays attached and answers this. Before 26 the debugger has already
     * enabled JIT and left: the mapping is allowed as it is, and a trap with nobody to catch it would kill us. */
    if (is_debugger_attached()) {
        break_prepare_jit_region(rx, size);
    }
#endif
    if (mprotect(rw, size, PROT_READ | PROT_WRITE) != 0) {
        return 4;
    }
    hex_rx = (uint8_t *)rx;
    hex_size = size;
    hex_rw = rw;
    return 0;
}

/* The buffer passed between copies of this library: the app's own copy takes it at launch, and the copies that
 * run a firmware preparation's boots (one after another, before the device starts) use the same one. */
void hexarium_jit_buffer(void **rw, void **rx, size_t *size);
void hexarium_jit_adopt(void *rw, void *rx, size_t size);
void hexarium_jit_buffer(void **rw, void **rx, size_t *size)
{
    *rw = hex_rw;
    *rx = hex_rx;
    *size = hex_size;
}
void hexarium_jit_adopt(void *rw, void *rx, size_t size)
{
    hex_rw = rw;
    hex_rx = rx;
    hex_size = size;
}

static int alloc_code_gen_buffer_splitwx_vmremap(size_t size, Error **errp)
{
    if (hex_rw) {
        region.start_aligned = hex_rw;
        region.total_size = hex_size;
        tcg_splitwx_diff = hex_rx - hex_rw;
        fprintf(stderr, "[hexarium] using the JIT buffer taken at launch, %zu MB\n", hex_size >> 20);
        return PROT_READ | PROT_WRITE;
    }
'''))

# Milestones, so a log shows how far a start got.
sub("system/vl.c",
    ("    configure_accelerators(argv[0]);\n",
     '    fprintf(stderr, "[hexarium] machine created\\n");\n    configure_accelerators(argv[0]);\n'
     '    fprintf(stderr, "[hexarium] processor ready\\n");\n'))

# An ANGLE-only build has no CGL renderer to define the A6 flag, so define it here.
sub("hw/arm/gles-host.c",
    ("#else\nextern bool gles_host_a6;\n#endif\n#define gles_a6 gles_host_a6",
     "#else\nbool gles_host_a6;\n\nvoid gles_host_set_a6(bool on)\n{\n    gles_host_a6 = on;\n}\n#endif\n#define gles_a6 gles_host_a6"))

# Games: the ANGLE renderer above speaks ES 1.1 only and refuses ES 2.0 contexts. The engine's native-ES
# renderer (made for Android's EGL, with a desktop variant) gives the guest ES 1.1 and 2.0 alike, and ANGLE
# is an EGL with both, so build that one over ANGLE instead.
sub("meson.build",
    ("compile_args: ['-DGLES_HOST_ANGLE=1', '-I' + angle_prefix / 'include']",
     "compile_args: ['-DGLES_HOST_EGL=1', '-DGLES_HOST_EGL_ES=1', '-I' + angle_prefix / 'include']"))

# The library script is written for macOS. "-undefined dynamic_lookup" would also hide missing symbols.
sub("contrib/macos-app/make-dylib-macos.sh",
    ("    -mmacosx-version-min=12.0\n", "    $HEX_CFLAGS\n"),
    ("-Wl,-undefined,dynamic_lookup)", "-Wl,-rpath,@loader_path)"),
    ("_qemu_ios_main\n", "_qemu_ios_main\n_qemu_ios_set_foreground\n_hexarium_jit_prepare\n_qemu_ios_state_save\n_qemu_ios_state_load\n_qemu_ios_state_resume\n_qemu_ios_state_ram_bytes\n_hexarium_jit_buffer\n_hexarium_jit_adopt\n"))
