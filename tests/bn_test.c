/* stdin lines: size sign_a sign_b hex(m) hex(a) hex(b), little-endian; prints a*b*2^(-8*size) mod m, big-endian */
#include <stdio.h>
#include <openssl/bn.h>
static void rd(const char *h, unsigned char *o, int n) { for (int i = 0; i < n; i++) { unsigned v; sscanf(h + 2 * i, "%2x", &v); o[i] = v; } }
int main(void) { int n, sa, sb; static char m[1100], a[1100], b[1100];
  while (scanf("%d %d %d %1099s %1099s %1099s", &n, &sa, &sb, m, a, b) == 6) { unsigned char x[512], out[512];
    rd(m, x, n); BIGNUM *M = BN_lebin2bn(x, n, NULL); rd(a, x, n); BIGNUM *A = BN_lebin2bn(x, n, NULL); rd(b, x, n); BIGNUM *B = BN_lebin2bn(x, n, NULL);
    BN_set_negative(A, sa); BN_set_negative(B, sb); BIGNUM *R = BN_new(), *I = BN_new(), *V = BN_new();
    int ok = BN_set_bit(R, 8 * n) && BN_mod_inverse(I, R, M, NULL) && BN_mod_mul(V, A, B, M, NULL) && BN_mod_mul(V, V, I, M, NULL) && BN_bn2binpad(V, out, n) == n;
    if (!ok) puts("FAIL"); else { for (int i = 0; i < n; i++) printf("%02x", out[i]); puts(""); }
    BN_free(M); BN_free(A); BN_free(B); BN_free(R); BN_free(I); BN_free(V); } return 0; }
