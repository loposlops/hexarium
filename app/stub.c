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
bool qemu_ios_agent_request(const char *r) { return false; }
void qemu_ios_agent_cancel(const char *id) {}
char *qemu_ios_agent_result(void) { return 0; }
void qemu_ios_agent_free_result(char *r) {}
int qemu_ios_agent_status(void) { return 0; }
void qemu_ios_ui_paste(const char *t) {}
char *qemu_ios_ui_guest_pasteboard(uint64_t *s) { return 0; }
int qemu_ios_portable_touch(uint64_t id, uint64_t ts, const QemuIosPortableContact *c, size_t n) { return 1; }
int qemu_ios_portable_motion(const QemuIosPortableMotion *m) { return 1; }
#include <stdint.h>
uint64_t qemu_ios_audio_capture_start(void) { return 0; }
int qemu_ios_audio_capture_read(uint64_t g, void *b, int c, double *s) { return 0; }
void qemu_ios_audio_capture_stop(uint64_t g) {}
int qemu_ios_state_save(int (*w)(void *, const void *, size_t), void *o, char *e, unsigned long n) { return -1; }
int qemu_ios_state_load(long (*r)(void *, void *, size_t), void *o, char *e, unsigned long n) { return -1; }
void qemu_ios_state_resume(bool a) {}
const char *hexprep_catalog(void) { return "{\"format\":1,\"entries\":[]}"; }
int hexprep_create(const char *a, const char *b, const char *c, const char *d, const char *e, const char *f, uintptr_t g, uintptr_t h, size_t i, bool j, const char *k, void (*l)(const char *, void *), void *m) { return 1; }
void hexarium_jit_buffer(void **rw, void **rx, size_t *size) { *rw = *rx = 0; *size = 0; }
