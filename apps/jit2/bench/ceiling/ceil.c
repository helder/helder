// The ideal loops in C on jit2's words (gcc as the backend): same layout,
// checks, encoding and NaN canonicalization as Ideal.hx's variants
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
typedef uint64_t W;
#define INT_TAG 0xFFFF000000000000ull
#define DBL_OFF (1ull << 49)
#define NAN_W (0x7FFAull << 48)
#define T_WORDS 25
static W ARR_SHAPE = INT_TAG | 0x2000007ull, BODY_SHAPE = INT_TAG | 0x3000011ull;
static inline double bitsd(W w) { double d; memcpy(&d, &w, 8); return d; }
static inline W dbits(double d) { W w; memcpy(&w, &d, 8); return w; }
static inline W box(double d) { return d != d ? NAN_W : dbits(d) + DBL_OFF; }
#if defined(RAW) && defined(NONAN)
static inline W boxr(double d) { return dbits(d); }
#define BOX boxr
#elif defined(RAW)
static inline W boxr(double d) { if (__builtin_expect(d != d, 0)) return NAN_W; return dbits(d); }
#define BOX boxr
#elif defined(BRANCHY)
static inline W boxb(double d) { if (__builtin_expect(d != d, 0)) return NAN_W; return dbits(d) + DBL_OFF; }
#define BOX boxb
#else
#define BOX box
#endif
__attribute__((noinline)) static void fail(void) { fprintf(stderr, "check failed\n"); exit(1); }
#define CHECK(c) do { if (__builtin_expect(!(c), 0)) fail(); } while (0)
static inline W *ptr(W w) { return (W *)(uintptr_t)w; }
static inline void shaped(W w, W sw) {
	CHECK(w - 11 < (1ull << 48) - 11);
	CHECK(*(uint16_t *)((char *)ptr(w) - 8) == T_WORDS);
	CHECK(ptr(w)[0] == sw);
}
#if defined(RAW)
static inline double num(W w) { return bitsd(w); }
#elif defined(REP)
static inline double num(W w) { return bitsd(w - DBL_OFF); }
#else
static inline double num(W w) {
	CHECK(w >= DBL_OFF);
	return w >= INT_TAG ? (double)(int32_t)w : bitsd(w - DBL_OFF);
}
#endif
static W obj(int words, W shape) {
	W *p = calloc(words + 1, 8);
	*(uint16_t *)p = T_WORDS;
	p[1] = shape;
	return (W)(uintptr_t)(p + 1);
}
static W array(int n) {
	W a = obj(4, ARR_SHAPE);
	W *e = calloc(n, 8);
	ptr(a)[2] = (W)(uintptr_t)e;
	ptr(a)[3] = (W)n;
	return a;
}
#define LEN(a) ((int32_t)ptr(a)[3])
#define ELEMS(a) ptr(ptr(a)[2])
__attribute__((noinline)) void multiply(W a, W b, W c, int n) {
	shaped(a, ARR_SHAPE); shaped(b, ARR_SHAPE); shaped(c, ARR_SHAPE);
	CHECK(n <= LEN(a) && n <= LEN(b) && n <= LEN(c));
	W *ea = ELEMS(a), *eb = ELEMS(b), *ec = ELEMS(c);
	for (int i = 0; i < n; i++) {
		W ai = ea[i], ci = ec[i];
		shaped(ai, ARR_SHAPE); shaped(ci, ARR_SHAPE);
		CHECK(n <= LEN(ai) && n <= LEN(ci));
		W *eai = ELEMS(ai), *eci = ELEMS(ci);
		for (int j = 0; j < n; j++) {
			double s = 0;
			for (int k = 0; k < n; k++) {
				double x = num(eai[k]);
				W bk = eb[k];
				shaped(bk, ARR_SHAPE);
				CHECK((uint32_t)j < (uint32_t)LEN(bk));
				s += x * num(ELEMS(bk)[j]);
			}
			eci[j] = BOX(s);
		}
	}
}
// x y z vx vy vz inline at words 2..7, mass in the overflow array (word 1)
#define F(o, i) ptr(o)[2 + (i)]
#define MASS(o) ptr(ptr(o)[1])[0]
__attribute__((noinline)) void advance(W bodies, int n, double dt) {
	shaped(bodies, ARR_SHAPE);
	CHECK(n <= LEN(bodies));
	W *e = ELEMS(bodies);
	for (int i = 0; i < n; i++) {
		W bi = e[i];
		shaped(bi, BODY_SHAPE);
		for (int j = i + 1; j < n; j++) {
			W bj = e[j];
			shaped(bj, BODY_SHAPE);
			double dx = num(F(bi, 0)) - num(F(bj, 0)), dy = num(F(bi, 1)) - num(F(bj, 1)), dz = num(F(bi, 2)) - num(F(bj, 2));
			double d2 = dx * dx + dy * dy + dz * dz;
			double mag = dt / (d2 * sqrt(d2));
			double mj = num(MASS(bj));
			F(bi, 3) = BOX(num(F(bi, 3)) - dx * mj * mag);
			F(bi, 4) = BOX(num(F(bi, 4)) - dy * mj * mag);
			F(bi, 5) = BOX(num(F(bi, 5)) - dz * mj * mag);
			double mi = num(MASS(bi));
			F(bj, 3) = BOX(num(F(bj, 3)) + dx * mi * mag);
			F(bj, 4) = BOX(num(F(bj, 4)) + dy * mi * mag);
			F(bj, 5) = BOX(num(F(bj, 5)) + dz * mi * mag);
		}
	}
	for (int i = 0; i < n; i++) {
		W b = e[i];
		shaped(b, BODY_SHAPE);
		for (int q = 0; q < 3; q++) F(b, q) = BOX(num(F(b, q)) + dt * num(F(b, 3 + q)));
	}
}
int main(int argc, char **argv) {
	int reps = atoi(argv[2]);
	if (argv[1][0] == 'm') {
		W m[3];
		for (int s = 0; s < 3; s++) {
			m[s] = array(64);
			for (int i = 0; i < 64; i++) {
				W row = array(64);
				for (int j = 0; j < 64; j++) ELEMS(row)[j] = BOX(((i * 7 + j * 3 + (s == 2 ? 0 : s + 1)) % 11) * 0.5);
				ELEMS(m[s])[i] = row;
			}
		}
		double t = 0;
		for (int r = 0; r < reps; r++) {
			multiply(m[0], m[1], m[2], 64);
			for (int i = 0; i < 64; i++) t += num(ELEMS(ELEMS(m[2])[i])[(i * 5 + r) % 64]);
		}
		printf("%.2f\n", t);
	} else {
		double PI = 3.141592653589793, SM = 4 * PI * PI, D = 365.24;
		double init[5][7] = {{1e-9, 1e-9, 1e-9, 0, 0, 0, SM},
			{4.84143144246472090e+00, -1.16032004402742839e+00, -1.03622044471123109e-01, 1.66007664274403694e-03 * D, 7.69901118419740425e-03 * D, -6.90460016972063023e-05 * D, 9.54791938424326609e-04 * SM},
			{8.34336671824457987e+00, 4.12479856412430479e+00, -4.03523417114321381e-01, -2.76742510726862411e-03 * D, 4.99852801234917238e-03 * D, 2.30417297573763929e-05 * D, 2.85885980666130812e-04 * SM},
			{1.28943695621391310e+01, -1.51111514016986312e+01, -2.23307578892655734e-01, 2.96460137564761618e-03 * D, 2.37847173959480950e-03 * D, -2.96589568540237556e-05 * D, 4.36624404335156298e-05 * SM},
			{1.53796971148509165e+01, -2.59193146099879641e+01, 1.79258772950371181e-01, 2.68067772490389322e-03 * D, 1.62824170038242295e-03 * D, -9.51592254519715870e-05 * D, 5.15138902046611451e-05 * SM}};
		W bodies = array(5);
		double p[3] = {0, 0, 0};
		for (int i = 0; i < 5; i++) for (int q = 0; q < 3; q++) p[q] += init[i][3 + q] * init[i][6];
		for (int q = 0; q < 3; q++) init[0][3 + q] = -p[q] / SM;
		for (int i = 0; i < 5; i++) {
			W b = obj(8, BODY_SHAPE);
			W ovf = array(1);
			ptr(b)[1] = (W)(uintptr_t)ELEMS(ovf);
			for (int q = 0; q < 6; q++) F(b, q) = BOX(init[i][q]);
			MASS(b) = BOX(init[i][6]);
			ELEMS(bodies)[i] = b;
		}
		for (int r = 0; r < reps; r++) advance(bodies, 5, 0.01);
		double en = 0;
		for (int i = 0; i < 5; i++) {
			W bi = ELEMS(bodies)[i];
			en += 0.5 * num(MASS(bi)) * (num(F(bi, 3)) * num(F(bi, 3)) + num(F(bi, 4)) * num(F(bi, 4)) + num(F(bi, 5)) * num(F(bi, 5)));
			for (int j = i + 1; j < 5; j++) {
				W bj = ELEMS(bodies)[j];
				double dx = num(F(bi, 0)) - num(F(bj, 0)), dy = num(F(bi, 1)) - num(F(bj, 1)), dz = num(F(bi, 2)) - num(F(bj, 2));
				en -= num(MASS(bi)) * num(MASS(bj)) / sqrt(dx * dx + dy * dy + dz * dz);
			}
		}
		printf("%.12f\n", en);
	}
	return 0;
}
