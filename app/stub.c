/* Simulator only: the app opens without the emulator, to check the interface. */
#include "qemu-ios-ui.h"
int hexarium_jit_prepare(size_t size) { return 0; }
int qemu_ios_main(int c, char **v) { return 0; }
void qemu_ios_ui_attach(qemu_ios_frame_cb cb, void *o) {}
bool qemu_ios_ui_ready(void) { return false; }
bool qemu_ios_ui_frame(const void **p, int *w, int *h, uint64_t *s) { return false; }
void qemu_ios_ui_touch(int s, int p, double x, double y) {}
void qemu_ios_ui_button(int b, bool d) {}
void qemu_ios_set_foreground(bool f) {}
