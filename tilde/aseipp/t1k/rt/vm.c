// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

/*
 * The VM loop of T1K's threaded VM (docs/vm.md), and the host interface
 * that needs the program: initializing, starting, running, the hosted
 * main.
 *
 * Not compiled on its own: t1k makes it part of every C file it writes
 * (docs/vm.md, "The compiled code"), after
 * - the configuration: T1K_RUNTIME, T1K_INT_BITS, T1K_STRING_TYPE, and
 *   T1K_ALLOCATES, T1K_HOSTED and T1K_C4 where they apply;
 * - t1k.h, and for a program that allocates the collectors (gc_portable.c,
 *   and gc_c4.c where T1K_C4 says);
 * - a T1K_OP_name macro for every opcode the program uses: only those
 *   instructions are compiled;
 * - the program's tables: t1k_code, t1k_notes (T1K_NOTES of them, if
 *   any), t1k_fns, t1k_types and what they point to, t1k_consts,
 *   t1k_entries (the functions of its T1K_ENTRIES entry points), and
 *   t1k_ops, the functions of the instructions it uses, by opcode; and,
 *   declared, t1k_extern_call, for a program with externs.
 * After it, the program's file defines its context, t1k_extern_call, and
 * its descriptor (prefix_program), which points to the functions of the
 * host interface below.
 */
#ifdef T1K_TRACE
#include <stdio.h>
#endif

#if T1K_INT_BITS <= 32
#define T1K_INT_CELLS 1
#else
#define T1K_INT_CELLS 2
#endif
#define T1K_INT_MAX ((int64_t)((((uint64_t)1) << (T1K_INT_BITS - 1)) - 1))

/*
 * The write barrier of the portable collector (gc_portable.c): a reference
 * stored in the old generation marks its card, so that a minor collection
 * finds what it refers to in the young one; with any other heap, the
 * cards cover nothing. A range of them, for references copied in bulk.
 */
#define T1K_CARD(slot) \
	do { \
		size_t o_ = (size_t)((uintptr_t)(slot) - (uintptr_t)vm->portable.card_base); \
		if (o_ < vm->portable.card_len) { \
			vm->portable.cards[o_ >> T1K_CARD_SHIFT] = 1; \
		} \
	} while (0)

static inline void
t1k_cards(t1k_vm *vm, unsigned char *p, size_t n)
{
	size_t o = (size_t)((uintptr_t)p - (uintptr_t)vm->portable.card_base), e;

	if (n && o < vm->portable.card_len) {
		e = o + n - 1 < vm->portable.card_len ? o + n - 1 : vm->portable.card_len - 1;
		memset(vm->portable.cards + (o >> T1K_CARD_SHIFT), 1, (e >> T1K_CARD_SHIFT) - (o >> T1K_CARD_SHIFT) + 1);
	}
}

#ifdef T1K_C4
/*
 * The VM's side of the concurrent collector (gc_c4.c): while it marks, a
 * reference about to be overwritten in memory is logged first (frames are
 * roots, and need not be); and the program parks at its next step when the
 * collector asks it to stop (t1k_poll). A reference store is atomic, since
 * the collector's thread may read it.
 */
#define T1K_OVERWRITE(slot) \
	do { \
		T1K_CARD(slot); \
		if (vm->marking) { \
			t1k_c4_log(vm, (unsigned char *)(slot)); \
		} \
	} while (0)
#define T1K_STORE_REF(slot, v) __atomic_store_n((void **)(void *)(slot), (v), __ATOMIC_RELAXED)

/*
 * The load barrier, as C4's: while objects move, a reference read from
 * memory to a region something moves out of (or its tail) goes to
 * gc_c4.c, which forwards it and heals the slot. Outside a cycle that
 * moves objects, it costs a test of a flag.
 */
static inline void *
t1k_load_ref(t1k_vm *vm, void *slot)
{
	unsigned char *v = __atomic_load_n((unsigned char **)slot, __ATOMIC_RELAXED);

	if (__builtin_expect(vm->relocating, 0)) {
		const t1k_c4 *g = vm->c4;

		if (v >= g->lo && v < g->hi && g->moving[(size_t)(v - g->lo) >> T1K_RSHIFT]) {
			v = t1k_c4_barrier(vm, (unsigned char *)slot, v);
		}
	}
	return v;
}
#define T1K_DATA(a) ((unsigned char *)t1k_load_ref(vm, (void *)&(a)->data))

/*
 * Moves n bytes that hold references, a multiple of a pointer's size and
 * aligned to it, from src to dst, which may overlap: while the collector
 * marks, a word at a time, each atomically; else at once.
 */
static inline void
t1k_move_refs(t1k_vm *vm, unsigned char *dst, const unsigned char *src, size_t n)
{
	void **d = (void **)(void *)dst;
	void *const *s = (void *const *)(const void *)src;
	size_t i, k = n / sizeof(void *);

	if (!vm->marking && !vm->relocating) {
		memmove(dst, src, n);
	} else if (dst < src) {
		for (i = 0; i < k; i++) {
			__atomic_store_n(&d[i], __atomic_load_n(&s[i], __ATOMIC_RELAXED), __ATOMIC_RELAXED);
		}
	} else {
		for (i = k; i-- > 0;) {
			__atomic_store_n(&d[i], __atomic_load_n(&s[i], __ATOMIC_RELAXED), __ATOMIC_RELAXED);
		}
	}
}
#else
#define T1K_OVERWRITE(slot) T1K_CARD(slot)
#define T1K_STORE_REF(slot, v) \
	do { \
		void *v_ = (v); \
		memcpy((slot), &v_, sizeof v_); \
	} while (0)
#define T1K_DATA(a) ((unsigned char *)(a)->data)
#endif

/*
 * Steps: at every call and backward jump, the program takes one of the
 * steps its run may (vm->fuel), and looks for what other threads ask of it
 * (vm->signal, t1k.h), which t1k_poll answers. The requests are atomic,
 * and the program clears the host's.
 */
#if defined __GNUC__
#define T1K_UNLIKELY(x) __builtin_expect(!!(x), 0)
#define T1K_SIGNALS(vm) __atomic_load_n(&(vm)->signal, __ATOMIC_RELAXED)
#define T1K_CLEAR_SIGNAL(vm, bit) __atomic_fetch_and(&(vm)->signal, ~(unsigned)(bit), __ATOMIC_RELAXED)
#else
#define T1K_UNLIKELY(x) (x)
#define T1K_SIGNALS(vm) (*(volatile unsigned *)&(vm)->signal)
#define T1K_CLEAR_SIGNAL(vm, bit) (*(volatile unsigned *)&(vm)->signal &= ~(unsigned)(bit))
#endif
#define T1K_POLL(at) \
	do { \
		if (T1K_UNLIKELY((--vm->fuel < 0) | (T1K_SIGNALS(vm) != 0))) { \
			int r_ = t1k_poll(vm, (at)); \
			if (r_ != T1K_RUNNING) { \
				return r_; \
			} \
		} \
	} while (0)

/* The most cells a permutation takes, which the compiler respects. */
#define T1K_PERM_MAX 32
#define T1K_INT_MIN (-T1K_INT_MAX - 1)

/* Storage classes (docs/vm.md). */
enum {
	T1K_U8, T1K_U16, T1K_U32, T1K_U64, T1K_I8, T1K_I16, T1K_I32, T1K_I64,
	T1K_BOOL, T1K_INT, T1K_REF
};

static inline int
t1k_signed(unsigned s)
{
	return (s >= T1K_I8 && s <= T1K_I64) || s == T1K_INT;
}

/* The width of a restricted class (booleans are bytes). */
static inline unsigned
t1k_width(unsigned s)
{
	switch (s) {
	case T1K_U8: case T1K_I8: case T1K_BOOL:
		return 8;
	case T1K_U16: case T1K_I16:
		return 16;
	case T1K_U32: case T1K_I32:
		return 32;
	case T1K_INT:
		return T1K_INT_BITS;
	default:
		return 64;
	}
}

static inline unsigned
t1k_cells(unsigned s)
{
	if (s == T1K_INT) {
		return T1K_INT_CELLS;
	}
	return (s == T1K_U64 || s == T1K_I64) ? 2 : 1;
}

/* The bytes a slot of a class takes. */
static inline size_t
t1k_size(unsigned s)
{
	return s == T1K_REF ? sizeof(void *) : t1k_width(s) / 8;
}

/* A value reduced to the class: wrapped to its width, then extended. */
static inline int64_t
t1k_norm(unsigned s, uint64_t v)
{
	unsigned w = s == T1K_BOOL ? 64 : t1k_width(s);
	uint64_t mask, sign;

	if (s == T1K_BOOL) {
		return v != 0;
	}
	if (w >= 64) {
		return (int64_t)v;
	}
	mask = (((uint64_t)1) << w) - 1;
	v &= mask;
	if (t1k_signed(s)) {
		sign = ((uint64_t)1) << (w - 1);
		if (v & sign) {
			v |= ~mask;
		}
	}
	return (int64_t)v;
}

static inline void
t1k_pushv(t1k_vm *vm, unsigned s, int64_t v)
{
	if (t1k_cells(s) == 2) {
		memcpy(vm->ws + vm->wsp, &v, 8);
		vm->wsp += 2;
	} else {
		vm->ws[vm->wsp++] = (uint32_t)(uint64_t)v;
	}
}

static inline int64_t
t1k_popv(t1k_vm *vm, unsigned s)
{
	int64_t v;
	uint32_t c;

	if (t1k_cells(s) == 2) {
		vm->wsp -= 2;
		memcpy(&v, vm->ws + vm->wsp, 8);
		return v;
	}
	c = vm->ws[--vm->wsp];
	return t1k_signed(s) ? (int64_t)(int32_t)c : (int64_t)c;
}

static inline int64_t
t1k_load(unsigned s, const void *p)
{
	uint8_t b;
	uint16_t h;
	uint32_t w;
	uint64_t d;

	switch (t1k_width(s)) {
	case 8:
		memcpy(&b, p, 1);
		return t1k_norm(s, b);
	case 16:
		memcpy(&h, p, 2);
		return t1k_norm(s, h);
	case 32:
		memcpy(&w, p, 4);
		return t1k_norm(s, w);
	default:
		memcpy(&d, p, 8);
		return t1k_norm(s, d);
	}
}

static inline void
t1k_store(unsigned s, void *p, int64_t v)
{
	uint8_t b = (uint8_t)v;
	uint16_t h = (uint16_t)v;
	uint32_t w = (uint32_t)v;

	switch (t1k_width(s)) {
	case 8:
		memcpy(p, &b, 1);
		break;
	case 16:
		memcpy(p, &h, 2);
		break;
	case 32:
		memcpy(p, &w, 4);
		break;
	default:
		memcpy(p, &v, 8);
		break;
	}
}

static inline uint64_t
t1k_var(const uint8_t **pp)
{
	const uint8_t *p = *pp;
	uint64_t x = 0;

	for (;;) {
		uint8_t b = *p++;
		x = (x << 7) | (b & 0x7F);
		if (!(b & 0x80)) {
			break;
		}
	}
	*pp = p;
	return x;
}

static inline int64_t
t1k_unzigzag(uint64_t z)
{
	return (z & 1) ? -(int64_t)(z >> 1) - 1 : (int64_t)(z >> 1);
}

/* Stops the program for good, for the reason code (T1K_ERR_*) and with a
 * message of n bytes, in the function running. */
static inline int
t1k_abort_bytes(t1k_vm *vm, int code, const void *msg, size_t n)
{
	if (n >= sizeof vm->error) {
		n = sizeof vm->error - 1;
	}
	memcpy(vm->error, msg, n);
	vm->error[n] = 0;
	vm->error_code = code;
	vm->error_fn = vm->fn;
	vm->status = T1K_ERROR;
	return T1K_ERROR;
}

static inline int
t1k_abort(t1k_vm *vm, int code, const char *msg)
{
	return t1k_abort_bytes(vm, code, msg, strlen(msg));
}

/* Slots in memory: a field, an element, a local. */

/* Pushes the slot of class s at q; 0 if it is an uninitialized reference. */
static inline int
t1k_get(t1k_vm *vm, unsigned s, const unsigned char *q)
{
	void *v;

	if (s != T1K_REF) {
		t1k_pushv(vm, s, t1k_load(s, q));
		return 1;
	}
#ifdef T1K_C4
	v = t1k_load_ref(vm, (void *)q);
#else
	memcpy(&v, q, sizeof v);
#endif
	if (!v) {
		return 0;
	}
	vm->os[vm->osp++] = v;
	return 1;
}

/* Pops a value of class s into the slot at q. */
static inline void
t1k_set(t1k_vm *vm, unsigned s, unsigned char *q)
{
	if (s == T1K_REF) {
		T1K_OVERWRITE(q);
		T1K_STORE_REF(q, vm->os[--vm->osp]);
	} else {
		t1k_store(s, q, t1k_popv(vm, s));
	}
}

/* Whether a slot is initialized: integers always are. */
static inline uint32_t
t1k_test(unsigned s, const unsigned char *q)
{
	void *v;

	if (s != T1K_REF) {
		return 1;
	}
#ifdef T1K_C4
	v = __atomic_load_n((void *const *)(const void *)q, __ATOMIC_RELAXED);
#else
	memcpy(&v, q, sizeof v);
#endif
	return v != 0;
}

static inline int
t1k_index_ok(int64_t i, uint64_t n)
{
	return i >= 0 && (uint64_t)i < n;
}

/* Arithmetic on std::int, as int64_t values within the target's range. */

static inline int
t1k_int_ok(int64_t v)
{
	return v >= T1K_INT_MIN && v <= T1K_INT_MAX;
}

/* a + b, a - b, a * b without overflowing int64_t; 0 on overflow. */
static inline int
t1k_add64(int64_t a, int64_t b, int64_t *r)
{
	if ((b > 0 && a > INT64_MAX - b) || (b < 0 && a < INT64_MIN - b)) {
		return 0;
	}
	*r = a + b;
	return 1;
}

static inline int
t1k_sub64(int64_t a, int64_t b, int64_t *r)
{
	if ((b < 0 && a > INT64_MAX + b) || (b > 0 && a < INT64_MIN + b)) {
		return 0;
	}
	*r = a - b;
	return 1;
}

static inline int
t1k_mul64(int64_t a, int64_t b, int64_t *r)
{
	if (a > 0) {
		if (b > 0 ? a > INT64_MAX / b : b < INT64_MIN / a) {
			return 0;
		}
	} else if (b > 0) {
		if (a < INT64_MIN / b) {
			return 0;
		}
	} else if (a != 0 && b < INT64_MAX / a) {
		return 0;
	}
	*r = a * b;
	return 1;
}

/* Sign-extension of the low T1K_INT_BITS bits: the bitwise operations. */
static inline int64_t
t1k_int_bits(uint64_t v)
{
	return t1k_norm(T1K_INT, v);
}

/* x >> n, rounding toward minus infinity. */
static inline int64_t
t1k_asr(int64_t x, unsigned n)
{
	return x >= 0 ? x >> n : ~((~x) >> n);
}

/*
 * The full product of two 64-bit numbers, high and low halves, from
 * 32-bit limbs; for signed operands, the high half is corrected.
 */
static inline void
t1k_mul128(uint64_t a, uint64_t b, int sgn, uint64_t *hi, uint64_t *lo)
{
	uint64_t a0 = a & 0xFFFFFFFF, a1 = a >> 32;
	uint64_t b0 = b & 0xFFFFFFFF, b1 = b >> 32;
	uint64_t p00 = a0 * b0, p01 = a0 * b1, p10 = a1 * b0, p11 = a1 * b1;
	uint64_t mid = (p00 >> 32) + (p01 & 0xFFFFFFFF) + (p10 & 0xFFFFFFFF);
	uint64_t h = p11 + (p01 >> 32) + (p10 >> 32) + (mid >> 32);

	if (sgn) {
		if ((int64_t)a < 0) {
			h -= b;
		}
		if ((int64_t)b < 0) {
			h -= a;
		}
	}
	*hi = h;
	*lo = (mid << 32) | (p00 & 0xFFFFFFFF);
}

/* The high half of the product of two values of a modular class. */
static inline uint64_t
t1k_mulh(unsigned k, int64_t a, int64_t b)
{
	unsigned w = t1k_width(k);
	uint64_t hi, lo;

	if (w < 64) {
		/* Operands of at most 32 bits: the product fits 64 bits. */
		if (!t1k_signed(k)) {
			return ((uint64_t)a * (uint64_t)b) >> w;
		}
		return (uint64_t)t1k_asr(a * b, w);
	}
	t1k_mul128((uint64_t)a, (uint64_t)b, t1k_signed(k), &hi, &lo);
	return hi;
}

static inline unsigned
t1k_popcount(uint64_t x)
{
	unsigned n = 0;

	while (x) {
		x &= x - 1;
		n++;
	}
	return n;
}

/* Decimal digits of a value of a class, into buf; returns the length. */
static inline size_t
t1k_fmt(uint8_t *buf, unsigned s, int64_t v)
{
	uint8_t tmp[20];
	size_t n = 0, len = 0;
	uint64_t u;

	if (s == T1K_BOOL) {
		memcpy(buf, v ? "true" : "false", v ? 4 : 5);
		return v ? 4 : 5;
	}
	if (t1k_signed(s) && v < 0) {
		buf[len++] = '-';
		u = (uint64_t)0 - (uint64_t)v;
	} else {
		u = (uint64_t)v;
	}
	do {
		tmp[n++] = (uint8_t)('0' + u % 10);
		u /= 10;
	} while (u);
	while (n) {
		buf[len++] = tmp[--n];
	}
	return len;
}

/*
 * Messages with numbers in them, in the interpreter's words for the same
 * errors: built in a buffer the size of the error, then stopping with it.
 */
typedef struct {
	char text[sizeof ((t1k_vm *)0)->error];
	size_t n;
} t1k_msg;

static void
t1k_say(t1k_msg *m, const char *s)
{
	while (*s && m->n < sizeof m->text) {
		m->text[m->n++] = *s++;
	}
}

/* A value of class s, in decimal. */
static void
t1k_say_num(t1k_msg *m, unsigned s, int64_t v)
{
	uint8_t d[24];
	size_t i, len = t1k_fmt(d, s, v);

	for (i = 0; i < len && m->n < sizeof m->text; i++) {
		m->text[m->n++] = (char)d[i];
	}
}

/* A two's complement number of 128 bits, hi and lo, in decimal. */
static void
t1k_say_wide(t1k_msg *m, uint64_t hi, uint64_t lo)
{
	uint32_t w[4];
	char d[40];
	size_t n = 0;
	int i, more;

	if (hi >> 63) {
		t1k_say(m, "-");
		lo = ~lo + 1;
		hi = ~hi + (lo == 0);
	}
	w[0] = (uint32_t)(hi >> 32);
	w[1] = (uint32_t)hi;
	w[2] = (uint32_t)(lo >> 32);
	w[3] = (uint32_t)lo;
	do {
		uint64_t r = 0;

		more = 0;
		for (i = 0; i < 4; i++) {
			uint64_t cur = (r << 32) | w[i];

			w[i] = (uint32_t)(cur / 10);
			r = cur % 10;
			more |= w[i] != 0;
		}
		d[n++] = (char)('0' + r);
	} while (more);
	while (n--) {
		if (m->n < sizeof m->text) {
			m->text[m->n++] = d[n];
		}
	}
}

static int
t1k_abort_msg(t1k_vm *vm, int code, const t1k_msg *m)
{
	return t1k_abort_bytes(vm, code, m->text, m->n);
}

/* before, a value of class s, after. */
static int
t1k_abort_num(t1k_vm *vm, int code, const char *before, unsigned s, int64_t v, const char *after)
{
	t1k_msg m = { { 0 }, 0 };

	t1k_say(&m, before);
	t1k_say_num(&m, s, v);
	t1k_say(&m, after);
	return t1k_abort_msg(vm, code, &m);
}

/* "array index 3 out of bounds (length 2)", or "index ..." for embedded
 * arrays and local arrays. */
static int
t1k_abort_index(t1k_vm *vm, const char *what, int64_t i, uint64_t len)
{
	t1k_msg m = { { 0 }, 0 };

	t1k_say(&m, what);
	t1k_say_num(&m, T1K_I64, i);
	t1k_say(&m, " out of bounds (length ");
	t1k_say_num(&m, T1K_U64, (int64_t)len);
	t1k_say(&m, ")");
	return t1k_abort_msg(vm, T1K_ERR_BOUNDS, &m);
}

/* A std::int result out of range, with its exact value. */
static int
t1k_abort_overflow(t1k_vm *vm, uint64_t hi, uint64_t lo)
{
	t1k_msg m = { { 0 }, 0 };

	t1k_say(&m, "std::int overflow (");
	t1k_say_wide(&m, hi, lo);
	t1k_say(&m, ")");
	return t1k_abort_msg(vm, T1K_ERR_ARITH, &m);
}

/* The exact sum and difference of two int64_t values, in 128 bits. */
static inline void
t1k_add128(int64_t a, int64_t b, uint64_t *hi, uint64_t *lo)
{
	*lo = (uint64_t)a + (uint64_t)b;
	*hi = (a < 0 ? UINT64_MAX : 0) + (b < 0 ? UINT64_MAX : 0) + (*lo < (uint64_t)a);
}

static inline void
t1k_sub128(int64_t a, int64_t b, uint64_t *hi, uint64_t *lo)
{
	*lo = (uint64_t)a - (uint64_t)b;
	*hi = (a < 0 ? UINT64_MAX : 0) - (b < 0 ? UINT64_MAX : 0) - ((uint64_t)a < (uint64_t)b);
}

/*
 * Reading an uninitialized reference, in the instruction at vm->pc: what
 * the compiler noted it reads (t1k_notes, by offset), after the element's
 * index for an array.
 */
static int
t1k_abort_uninit(t1k_vm *vm, int indexed, int64_t i)
{
	const char *what = "field";
	t1k_msg m = { { 0 }, 0 };
#ifdef T1K_NOTES
	uint32_t lo = 0, hi = T1K_NOTES;

	while (lo < hi) {
		uint32_t mid = lo + (hi - lo) / 2;

		if (t1k_notes[mid].pc < vm->pc) {
			lo = mid + 1;
		} else {
			hi = mid;
		}
	}
	if (lo < T1K_NOTES && t1k_notes[lo].pc == vm->pc) {
		what = t1k_notes[lo].what;
	}
#endif
	t1k_say(&m, "reading uninitialized ");
	if (indexed) {
		t1k_say(&m, "element ");
		t1k_say_num(&m, T1K_I64, i);
		t1k_say(&m, " of ");
	}
	t1k_say(&m, what);
	return t1k_abort_msg(vm, T1K_ERR_UNINIT, &m);
}

/*
 * Writes the header of a zeroed instance, and of the instances embedded
 * in it, recursively: the depth is that of the embedding of types.
 */
static void
t1k_init_obj(unsigned char *p, const t1k_type *d)
{
	uint32_t i, j;

	memcpy(p, &d, sizeof d);
	for (i = 0; i < d->ninits; i++) {
		const t1k_inst *e = &d->inits[i];

		for (j = 0; j < e->count; j++) {
			t1k_init_obj(p + e->off + (size_t)j * e->stride, e->type);
		}
	}
}

static inline void
t1k_enter(t1k_vm *vm, uint32_t f)
{
	const t1k_fn *fn = &t1k_fns[f];
	uint32_t i, j;

	vm->fn = f;
	vm->fp = vm->fsp;
	vm->fsp += fn->frame;
	memset(vm->fs + vm->fp, 0, fn->frame);
	for (i = 0; i < fn->ninits; i++) {
		const t1k_inst *e = &fn->inits[i];

		for (j = 0; j < e->count; j++) {
			t1k_init_obj(vm->fs + vm->fp + e->off + (size_t)j * e->stride, e->type);
		}
	}
	vm->pc = fn->code;
}

/*
 * A new block of zeros from the heap the host chose (t1k_config), or null
 * when that has no room even after collecting, or there is none. Either
 * collector may move objects: an instruction that allocates reads its
 * operands from the stacks again after.
 */
static void *
t1k_alloc(t1k_vm *vm, const t1k_type *type, uint32_t count, size_t bytes, int storage)
{
#ifdef T1K_ALLOCATES
	if (vm->heap_kind == T1K_HEAP_REGION) {
		return t1k_portable_alloc(vm, type, count, bytes, storage);
	}
#endif
#ifdef T1K_C4
	if (vm->heap_kind == T1K_HEAP_SYSTEM) {
		return t1k_c4_alloc(vm, type, count, bytes, storage);
	}
#endif
	(void)vm;
	(void)type;
	(void)count;
	(void)bytes;
	(void)storage;
	return 0;
}

/* Fails for an allocation that found no room, or no heap at all. */
static int
t1k_abort_alloc(t1k_vm *vm)
{
	return vm->heap_kind ? t1k_abort(vm, T1K_ERR_MEMORY, "out of memory")
	    : t1k_abort(vm, T1K_ERR_NO_HEAP, "no heap: the host gave the program none (t1k_config)");
}

/*
 * Pushes a new string of len bytes, and returns its bytes for the caller
 * to fill, before it allocates again; null when the heap is full. A
 * collection may move objects, so the caller reads what it copies only
 * after: from the object stack, or print's pending output, which the
 * collectors update too.
 */
static inline unsigned char *
t1k_push_string(t1k_vm *vm, size_t len)
{
	const t1k_type *d = &t1k_types[T1K_STRING_TYPE];
	unsigned char *data;
	t1k_array *s;

	if (len >= ((size_t)1 << 29)) {
		return 0;
	}
	data = (unsigned char *)t1k_alloc(vm, d, (uint32_t)len, len, 1);
	if (!data) {
		return 0;
	}
	/* The storage stays reachable while the instance is allocated. */
	vm->os[vm->osp++] = data;
	s = (t1k_array *)t1k_alloc(vm, d, 1, sizeof(t1k_array), 0);
	if (!s) {
		return 0;
	}
	data = (unsigned char *)vm->os[vm->osp - 1];
	s->hdr = d;
	s->data = data;
	/* The instance may be old, if the young generation is small. */
	T1K_CARD(&s->data);
	s->len = len;
	vm->os[vm->osp - 1] = s;
	return data;
}

/* Suspends the program at the instruction at, which runs again when it
 * resumes, for the reason why (T1K_WAIT_*). */
static inline int
t1k_suspend(t1k_vm *vm, const uint8_t *at, int why)
{
	vm->pc = (uint32_t)(at - t1k_code);
	vm->wait = why;
	vm->status = T1K_YIELD;
	return T1K_YIELD;
}

/*
 * A step the program may not take at once (T1K_POLL), at the instruction
 * at: it parks for the pause the collector asked for, then stops for the
 * host's interrupt, or at the end of the steps its run may take;
 * T1K_RUNNING if it goes on. A step it does not take is not counted.
 */
static int
t1k_poll(t1k_vm *vm, const uint8_t *at)
{
	unsigned sig = T1K_SIGNALS(vm);

#ifdef T1K_C4
	if (sig & T1K_SIGNAL_SAFEPOINT) {
		t1k_c4_park(vm);
	}
#endif
	if (sig & T1K_SIGNAL_INTERRUPT) {
		T1K_CLEAR_SIGNAL(vm, T1K_SIGNAL_INTERRUPT);
		vm->fuel++;
		return t1k_suspend(vm, at, T1K_WAIT_INTERRUPT);
	}
	if (vm->fuel < 0) {
		vm->fuel = 0;
		return t1k_suspend(vm, at, T1K_WAIT_BUDGET);
	}
	return T1K_RUNNING;
}

/* Writes pending print output; 0 while the output port is full. */
static inline int
t1k_drain(t1k_vm *vm)
{
	for (;;) {
		size_t n = vm->out_cap - vm->out_len;

		if (n > vm->pend_len) {
			n = vm->pend_len;
		}
		if (n) {
			memcpy(vm->out + vm->out_len, vm->pend, n);
			vm->out_len += n;
			vm->pend += n;
			vm->pend_len -= n;
		}
		if (vm->pend_len) {
			return 0;
		}
		if (!vm->pend2_len) {
			return 1;
		}
		vm->pend = vm->pend2;
		vm->pend_len = vm->pend2_len;
		vm->pend2_len = 0;
	}
}

/* Appends to the print buffer, as far as it goes. */
static inline size_t
t1k_put(t1k_vm *vm, size_t at, const char *s, size_t n)
{
	if (n > sizeof vm->pbuf - at) {
		n = sizeof vm->pbuf - at;
	}
	memcpy(vm->pbuf + at, s, n);
	return at + n;
}

/*
 * What print writes for a reference, as the pending output: a string's
 * bytes, a type's name, or the type of anything else in angle brackets,
 * as the interpreter does.
 */
static inline void
t1k_render_ref(t1k_vm *vm, const void *o)
{
	const t1k_type *d;
	const t1k_array *a = (const t1k_array *)o;
	size_t n = 0;

	memcpy(&d, o, sizeof d);
	vm->pend2_len = 0;
	if (d == &t1k_types[0]) {
		d = (const t1k_type *)o;
		vm->pend = (const uint8_t *)d->name;
		vm->pend_len = strlen(d->name);
		return;
	}
	if (d->index == T1K_STRING_TYPE && T1K_DATA(a)) {
		vm->pend = (const uint8_t *)T1K_DATA(a);
		vm->pend_len = a->len;
		return;
	}
	n = t1k_put(vm, n, "<", 1);
	n = t1k_put(vm, n, d->name, strlen(d->name));
	if (d->kind == T1K_KIND_ARRAY) {
		if (T1K_DATA(a)) {
			uint8_t num[24];

			n = t1k_put(vm, n, " length ", 8);
			size_t len = t1k_fmt(num, T1K_U64, (int64_t)a->len);

			n = t1k_put(vm, n, (const char *)num, len);
		} else {
			n = t1k_put(vm, n, " uninitialized", 14);
		}
	}
	n = t1k_put(vm, n, ">", 1);
	vm->pend = vm->pbuf;
	vm->pend_len = n;
}

/*
 * The VM loop, as functions: each instruction the program uses is a
 * function, t1k_op_name, that runs it and ends by calling the function of
 * the next one through t1k_ops, the table by opcode that t1k writes with
 * the program. The call is a tail call, which musttail guarantees (clang
 * 13 and GCC 15 on), so that the stack never grows, each instruction has
 * its own indirect jump, which branch prediction tells apart, and what
 * every instruction needs stays in registers: the instruction pointer,
 * after the opcode, and the stacks (blog.reverberate.org, "Parsing
 * Protobuf at 2+GB/s: How I Learned To Love Tail Calls in C", 2021).
 *
 * vm->pc is only written when the program stops: when it suspends, at
 * the instruction to run when it resumes (the same one, for one that
 * cannot proceed); when it fails, at the instruction that failed, which
 * the message may name (t1k_abort_uninit). A compiler without musttail
 * gets a loop instead: each function returns, having set vm->pc, and the
 * loop calls the next.
 */
#if defined __has_attribute
#if __has_attribute(musttail)
#define T1K_MUSTTAIL __attribute__((musttail))
#endif
#endif

#ifdef T1K_TRACE
/* Debugging: each instruction, with the depths of the stacks. */
#define T1K_SEE(at) \
	fprintf(stderr, "t1k: pc %u op %u fn %u os %u ws %u rs %u\n", \
	    (unsigned)((at) - t1k_code), (unsigned)*(at), (unsigned)vm->fn, \
	    (unsigned)vm->osp, (unsigned)vm->wsp, (unsigned)vm->rsp)
#else
#define T1K_SEE(at) ((void)0)
#endif

#ifdef T1K_MUSTTAIL
#define T1K_NEXT() \
	do { \
		T1K_SEE(p); \
		T1K_MUSTTAIL return t1k_ops[*p](vm, p + 1, os, ws); \
	} while (0)
#else
#define T1K_NEXT() \
	do { \
		vm->pc = (uint32_t)(p - t1k_code); \
		return T1K_RUNNING; \
	} while (0)
#endif

/* Fails with the status an abort gives, at the instruction ip. */
#define T1K_ABORT(e) return (vm->pc = (uint32_t)(ip - t1k_code), (e))

#define T1K_OPDEF(name) \
	static int t1k_op_##name(t1k_vm *vm, const uint8_t *p, void **os, uint32_t *ws)

/* The start of an instruction's function: where the instruction starts,
 * and the scratch the instructions share. */
#define T1K_START \
	const uint8_t *const ip = p - 1; \
	uint64_t a = 0, b = 0, c = 0; \
	int64_t x = 0, y = 0, z = 0; \
	unsigned s = 0, k = 0; \
	unsigned char *q = 0; \
	t1k_array *arr = 0, *src = 0; \
	(void)ip; (void)os; (void)ws; (void)a; (void)b; (void)c; (void)x; (void)y; \
	(void)z; (void)s; (void)k; (void)q; (void)arr; (void)src

/* An instruction whose body is a function shared with others: it runs on,
 * unless the body stopped the program. */
#define T1K_SHARED(body) \
	do { \
		int r_ = (body); \
		if (r_ != T1K_RUNNING) { \
			return r_; \
		} \
		T1K_NEXT(); \
	} while (0)

#ifdef T1K_OP_OPERM
T1K_OPDEF(operm)
{
	T1K_START;
	void *tmp[T1K_PERM_MAX];
	uint32_t n = (uint32_t)t1k_var(&p), m = (uint32_t)t1k_var(&p), i;

	vm->osp -= n;
	memcpy(tmp, os + vm->osp, n * sizeof(void *));
	for (i = 0; i < m; i++) {
		os[vm->osp++] = tmp[t1k_var(&p)];
	}
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_WPERM
T1K_OPDEF(wperm)
{
	T1K_START;
	uint32_t tmp[T1K_PERM_MAX];
	uint32_t n = (uint32_t)t1k_var(&p), m = (uint32_t)t1k_var(&p), i;

	vm->wsp -= n;
	memcpy(tmp, ws + vm->wsp, n * sizeof(uint32_t));
	for (i = 0; i < m; i++) {
		ws[vm->wsp++] = tmp[t1k_var(&p)];
	}
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_CONST
T1K_OPDEF(const)
{
	T1K_START;
	os[vm->osp++] = t1k_consts[t1k_var(&p)];
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_LIT
T1K_OPDEF(lit)
{
	T1K_START;
	ws[vm->wsp++] = (uint32_t)(uint64_t)t1k_unzigzag(t1k_var(&p));
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_LIT2
T1K_OPDEF(lit2)
{
	T1K_START;
	t1k_pushv(vm, T1K_I64, t1k_unzigzag(t1k_var(&p)));
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_LGET
T1K_OPDEF(lget)
{
	T1K_START;
	s = (unsigned)t1k_var(&p);
	a = t1k_var(&p);
	if (s == T1K_REF) {
		memcpy(os + vm->osp++, vm->fs + vm->fp + a, sizeof(void *));
	} else {
		t1k_pushv(vm, s, t1k_load(s, vm->fs + vm->fp + a));
	}
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_LPUT
T1K_OPDEF(lput)
{
	T1K_START;
	s = (unsigned)t1k_var(&p);
	a = t1k_var(&p);
	if (s == T1K_REF) {
		memcpy(vm->fs + vm->fp + a, os + --vm->osp, sizeof(void *));
	} else {
		t1k_store(s, vm->fs + vm->fp + a, t1k_popv(vm, s));
	}
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_LREF
T1K_OPDEF(lref)
{
	T1K_START;
	os[vm->osp++] = vm->fs + vm->fp + t1k_var(&p);
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_FGET
T1K_OPDEF(fget)
{
	T1K_START;
	s = (unsigned)t1k_var(&p);
	q = (unsigned char *)os[--vm->osp] + t1k_var(&p);
	if (!t1k_get(vm, s, q)) {
		T1K_ABORT(t1k_abort_uninit(vm, 0, 0));
	}
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_FPUT
T1K_OPDEF(fput)
{
	T1K_START;
	s = (unsigned)t1k_var(&p);
	q = (unsigned char *)os[--vm->osp] + t1k_var(&p);
	t1k_set(vm, s, q);
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_FCLR
T1K_OPDEF(fclr)
{
	T1K_START;
	s = (unsigned)t1k_var(&p);
	q = (unsigned char *)os[--vm->osp] + t1k_var(&p);
	if (s == T1K_REF) {
		T1K_OVERWRITE(q);
		T1K_STORE_REF(q, (void *)0);
	} else {
		memset(q, 0, t1k_size(s));
	}
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_FTEST
T1K_OPDEF(ftest)
{
	T1K_START;
	q = (unsigned char *)os[--vm->osp] + t1k_var(&p);
	ws[vm->wsp++] = t1k_test(T1K_REF, q);
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_EREF
T1K_OPDEF(eref)
{
	T1K_START;
	os[vm->osp - 1] = (unsigned char *)os[vm->osp - 1] + t1k_var(&p);
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_COPY
T1K_OPDEF(copy)
{
	T1K_START;
	/* ( dst src -- ): the instance's elements, after the header. */
	a = t1k_var(&p);
#ifdef T1K_C4
	if (vm->marking) {
		t1k_c4_log_instance(vm, (unsigned char *)os[vm->osp - 2]);
	}
	t1k_move_refs(vm, (unsigned char *)os[vm->osp - 2] + sizeof(void *),
	    (unsigned char *)os[vm->osp - 1] + sizeof(void *), (size_t)a - sizeof(void *));
	t1k_cards(vm, (unsigned char *)os[vm->osp - 2], (size_t)a);
	/* What it copied may be old addresses. */
	if (vm->relocating) {
		t1k_c4_heal_instance(vm, (unsigned char *)os[vm->osp - 2]);
	}
#else
	memmove((unsigned char *)os[vm->osp - 2] + sizeof(void *),
	    (unsigned char *)os[vm->osp - 1] + sizeof(void *), (size_t)a - sizeof(void *));
	t1k_cards(vm, (unsigned char *)os[vm->osp - 2], (size_t)a);
#endif
	vm->osp -= 2;
	T1K_NEXT();
}
#endif

#if defined T1K_OP_XGET || defined T1K_OP_XPUT || defined T1K_OP_XCLR \
    || defined T1K_OP_XTEST || defined T1K_OP_XREF || defined T1K_OP_XVIEW
/*
 * Embedded arrays: class or element size, offset, length; the object on
 * top, the index below. One body for the six instructions, which call it
 * with their opcode, a constant once it is inlined.
 */
static inline int
t1k_xelem(t1k_vm *vm, void **os, uint32_t *ws, const uint8_t *ip, const uint8_t **pp, unsigned op)
{
	const uint8_t *p = *pp;
	unsigned s = (unsigned)t1k_var(&p);
	uint64_t a = t1k_var(&p), b = t1k_var(&p);
	unsigned char *q = (unsigned char *)os[--vm->osp] + a;
	int64_t x;

	*pp = p;
	(void)ws;
	(void)op;
#ifdef T1K_OP_XVIEW
	if (op == T1K_OP_XVIEW) {
		t1k_array *arr = (t1k_array *)os[--vm->osp];

		T1K_OVERWRITE(&arr->data);
		T1K_STORE_REF(&arr->data, q);
		arr->len = (uintptr_t)b;
		return T1K_RUNNING;
	}
#endif
	x = t1k_popv(vm, T1K_INT);
	if (!t1k_index_ok(x, b)) {
		T1K_ABORT(t1k_abort_index(vm, "index ", x, b));
	}
#ifdef T1K_OP_XREF
	if (op == T1K_OP_XREF) {
		os[vm->osp++] = q + (size_t)x * s;
		return T1K_RUNNING;
	}
#endif
	q += (size_t)x * t1k_size(s);
#ifdef T1K_OP_XGET
	if (op == T1K_OP_XGET && !t1k_get(vm, s, q)) {
		T1K_ABORT(t1k_abort_uninit(vm, 1, x));
	}
#endif
#ifdef T1K_OP_XPUT
	if (op == T1K_OP_XPUT) {
		t1k_set(vm, s, q);
	}
#endif
#ifdef T1K_OP_XCLR
	if (op == T1K_OP_XCLR) {
		if (s == T1K_REF) {
			T1K_OVERWRITE(q);
			T1K_STORE_REF(q, (void *)0);
		} else {
			memset(q, 0, t1k_size(s));
		}
	}
#endif
#ifdef T1K_OP_XTEST
	if (op == T1K_OP_XTEST) {
		ws[vm->wsp++] = t1k_test(s, q);
	}
#endif
	return T1K_RUNNING;
}
#endif

#ifdef T1K_OP_XGET
T1K_OPDEF(xget)
{
	T1K_SHARED(t1k_xelem(vm, os, ws, p - 1, &p, T1K_OP_XGET));
}
#endif

#ifdef T1K_OP_XPUT
T1K_OPDEF(xput)
{
	T1K_SHARED(t1k_xelem(vm, os, ws, p - 1, &p, T1K_OP_XPUT));
}
#endif

#ifdef T1K_OP_XCLR
T1K_OPDEF(xclr)
{
	T1K_SHARED(t1k_xelem(vm, os, ws, p - 1, &p, T1K_OP_XCLR));
}
#endif

#ifdef T1K_OP_XTEST
T1K_OPDEF(xtest)
{
	T1K_SHARED(t1k_xelem(vm, os, ws, p - 1, &p, T1K_OP_XTEST));
}
#endif

#ifdef T1K_OP_XREF
T1K_OPDEF(xref)
{
	T1K_SHARED(t1k_xelem(vm, os, ws, p - 1, &p, T1K_OP_XREF));
}
#endif

#ifdef T1K_OP_XVIEW
T1K_OPDEF(xview)
{
	T1K_SHARED(t1k_xelem(vm, os, ws, p - 1, &p, T1K_OP_XVIEW));
}
#endif

#if defined T1K_OP_AGET || defined T1K_OP_APUT || defined T1K_OP_ACLR \
    || defined T1K_OP_ATEST || defined T1K_OP_AREF
/*
 * Elements of a view: class or element size; the array on top, the index
 * below. One body for the five instructions, as for embedded arrays.
 */
static inline int
t1k_aelem(t1k_vm *vm, void **os, uint32_t *ws, const uint8_t *ip, const uint8_t **pp, unsigned op)
{
	const uint8_t *p = *pp;
	unsigned s = (unsigned)t1k_var(&p);
	t1k_array *arr = (t1k_array *)os[--vm->osp];
	int64_t x = t1k_popv(vm, T1K_INT);
	unsigned char *q;

	*pp = p;
	(void)ws;
	(void)op;
	q = T1K_DATA(arr);
	if (!q) {
		T1K_ABORT(t1k_abort(vm, T1K_ERR_UNINIT, "access to an uninitialized array"));
	}
	if (!t1k_index_ok(x, arr->len)) {
		T1K_ABORT(t1k_abort_index(vm, "array index ", x, arr->len));
	}
#ifdef T1K_OP_AREF
	if (op == T1K_OP_AREF) {
		os[vm->osp++] = q + (size_t)x * s;
		return T1K_RUNNING;
	}
#endif
	q += (size_t)x * t1k_size(s);
#ifdef T1K_OP_AGET
	if (op == T1K_OP_AGET && !t1k_get(vm, s, q)) {
		T1K_ABORT(t1k_abort(vm, T1K_ERR_UNINIT, "reading uninitialized array element"));
	}
#endif
#ifdef T1K_OP_APUT
	if (op == T1K_OP_APUT) {
		t1k_set(vm, s, q);
	}
#endif
#ifdef T1K_OP_ACLR
	if (op == T1K_OP_ACLR) {
		if (s == T1K_REF) {
			T1K_OVERWRITE(q);
			T1K_STORE_REF(q, (void *)0);
		} else {
			memset(q, 0, t1k_size(s));
		}
	}
#endif
#ifdef T1K_OP_ATEST
	if (op == T1K_OP_ATEST) {
		ws[vm->wsp++] = t1k_test(s, q);
	}
#endif
	return T1K_RUNNING;
}
#endif

#ifdef T1K_OP_AGET
T1K_OPDEF(aget)
{
	T1K_SHARED(t1k_aelem(vm, os, ws, p - 1, &p, T1K_OP_AGET));
}
#endif

#ifdef T1K_OP_APUT
T1K_OPDEF(aput)
{
	T1K_SHARED(t1k_aelem(vm, os, ws, p - 1, &p, T1K_OP_APUT));
}
#endif

#ifdef T1K_OP_ACLR
T1K_OPDEF(aclr)
{
	T1K_SHARED(t1k_aelem(vm, os, ws, p - 1, &p, T1K_OP_ACLR));
}
#endif

#ifdef T1K_OP_ATEST
T1K_OPDEF(atest)
{
	T1K_SHARED(t1k_aelem(vm, os, ws, p - 1, &p, T1K_OP_ATEST));
}
#endif

#ifdef T1K_OP_AREF
T1K_OPDEF(aref)
{
	T1K_SHARED(t1k_aelem(vm, os, ws, p - 1, &p, T1K_OP_AREF));
}
#endif

#ifdef T1K_OP_ALEN
T1K_OPDEF(alen)
{
	T1K_START;
	arr = (t1k_array *)os[--vm->osp];
	if (!T1K_DATA(arr)) {
		T1K_ABORT(t1k_abort(vm, T1K_ERR_UNINIT, "access to an uninitialized array"));
	}
	t1k_pushv(vm, T1K_INT, (int64_t)arr->len);
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_AINIT
T1K_OPDEF(ainit)
{
	T1K_START;
	arr = (t1k_array *)os[--vm->osp];
	ws[vm->wsp++] = T1K_DATA(arr) != 0;
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_ASUB
T1K_OPDEF(asub)
{
	T1K_START;
	a = t1k_var(&p);
	arr = (t1k_array *)os[--vm->osp];
	src = (t1k_array *)os[--vm->osp];
	y = t1k_popv(vm, T1K_INT);
	x = t1k_popv(vm, T1K_INT);
	q = T1K_DATA(src);
	if (!q) {
		T1K_ABORT(t1k_abort(vm, T1K_ERR_UNINIT, "access to an uninitialized array"));
	}
	if (x < 0 || y < 0 || (uint64_t)x > src->len
	    || (uint64_t)y > src->len - (uint64_t)x) {
		t1k_msg m = { { 0 }, 0 };

		t1k_say(&m, "sub-array (");
		t1k_say_num(&m, T1K_I64, x);
		t1k_say(&m, ", ");
		t1k_say_num(&m, T1K_I64, y);
		t1k_say(&m, ") does not fit in length ");
		t1k_say_num(&m, T1K_U64, (int64_t)src->len);
		T1K_ABORT(t1k_abort_msg(vm, T1K_ERR_BOUNDS, &m));
	}
	T1K_OVERWRITE(&arr->data);
	T1K_STORE_REF(&arr->data, q + (size_t)x * a);
	arr->len = (uintptr_t)y;
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_ACOPY
T1K_OPDEF(acopy)
{
	T1K_START;
	/* ( a b -- ): the first elements of a over those of b. */
	a = t1k_var(&p);
	arr = (t1k_array *)os[--vm->osp];
	src = (t1k_array *)os[--vm->osp];
	q = T1K_DATA(arr);
	if (!T1K_DATA(src) || !q) {
		T1K_ABORT(t1k_abort(vm, T1K_ERR_UNINIT, "access to an uninitialized array"));
	}
#ifdef T1K_C4
	if (arr->hdr->eflags & (T1K_ELEM_REFS | T1K_ELEM_INSTANCES)) {
		size_t n_ = src->len < arr->len ? src->len : arr->len;

		if (vm->marking) {
			t1k_c4_log_elems(vm, arr->hdr, q, n_);
		}
		t1k_move_refs(vm, q, T1K_DATA(src), n_ * a);
		t1k_cards(vm, q, n_ * a);
		/* What it copied may be old addresses. */
		if (vm->relocating) {
			t1k_c4_heal_elems(vm, arr->hdr, q, n_);
		}
		T1K_NEXT();
	}
#endif
	memmove(q, T1K_DATA(src), (size_t)(src->len < arr->len ? src->len : arr->len) * a);
	if (arr->hdr->eflags & (T1K_ELEM_REFS | T1K_ELEM_INSTANCES)) {
		t1k_cards(vm, q, (size_t)(src->len < arr->len ? src->len : arr->len) * a);
	}
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_NEW
T1K_OPDEF(new)
{
	T1K_START;
	const t1k_type *d = (const t1k_type *)os[vm->osp - 1];

	q = (unsigned char *)t1k_alloc(vm, d, 1, d->size, 0);
	if (!q) {
		T1K_ABORT(t1k_abort_alloc(vm));
	}
	t1k_init_obj(q, d);
	os[vm->osp - 1] = q;
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_AMAKE
T1K_OPDEF(amake)
{
	T1K_START;
	const t1k_type *d;
	uint32_t i;

	/* The array stays on the stack, and reachable, meanwhile. */
	arr = (t1k_array *)os[vm->osp - 1];
	d = arr->hdr;
	x = t1k_popv(vm, T1K_INT);
	if (x < 0) {
		T1K_ABORT(t1k_abort_num(vm, T1K_ERR_LENGTH, "cannot make an array of negative length ", T1K_I64, x, ""));
	}
	if ((uint64_t)x >= ((uint64_t)1 << 29) / (d->esize ? d->esize : 1)) {
		T1K_ABORT(t1k_abort_alloc(vm));
	}
	q = (unsigned char *)t1k_alloc(vm, d, (uint32_t)x, (size_t)x * d->esize, 1);
	if (!q) {
		T1K_ABORT(t1k_abort_alloc(vm));
	}
	if (d->eflags & T1K_ELEM_INSTANCES) {
		for (i = 0; i < (uint32_t)x; i++) {
			t1k_init_obj(q + (size_t)i * d->esize, d->elem);
		}
	}
	/* The allocation may have moved it. */
	arr = (t1k_array *)os[vm->osp - 1];
	T1K_OVERWRITE(&arr->data);
	T1K_STORE_REF(&arr->data, q);
	arr->len = (uintptr_t)x;
	T1K_NEXT();
}
#endif

#if defined T1K_OP_NEWIN || defined T1K_OP_MAKEIN
#define T1K_ARENA_FULL(ar) \
	t1k_abort_num(vm, T1K_ERR_ARENA, "arena of ", T1K_I64, \
	    (int64_t)((*(const t1k_type *const *)(const void *)(ar))->size - T1K_ARENA_DATA), \
	    " bytes exhausted")
#endif

#ifdef T1K_OP_NEWIN
T1K_OPDEF(newin)
{
	T1K_START;
	/* ( t a -- o ) */
	const t1k_type *d = (const t1k_type *)os[vm->osp - 2];
	unsigned char *ar = (unsigned char *)os[vm->osp - 1];

	q = (unsigned char *)t1k_arena_alloc(ar, d, 1, d->size, 0);
	if (!q) {
		T1K_ABORT(T1K_ARENA_FULL(ar));
	}
	t1k_init_obj(q, d);
	os[vm->osp - 2] = q;
	vm->osp--;
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_MAKEIN
T1K_OPDEF(makein)
{
	T1K_START;
	/* ( n a ar -- a ) */
	const t1k_type *d;
	unsigned char *ar = (unsigned char *)os[--vm->osp];
	uint32_t i;

	arr = (t1k_array *)os[vm->osp - 1];
	d = arr->hdr;
	x = t1k_popv(vm, T1K_INT);
	if (x < 0) {
		T1K_ABORT(t1k_abort_num(vm, T1K_ERR_LENGTH, "cannot make an array of negative length ", T1K_I64, x, ""));
	}
	if ((uint64_t)x > (uint64_t)UINT32_MAX / (d->esize ? d->esize : 1)) {
		T1K_ABORT(T1K_ARENA_FULL(ar));
	}
	q = (unsigned char *)t1k_arena_alloc(ar, d, (uint32_t)x, (uint64_t)x * d->esize, 1);
	if (!q) {
		T1K_ABORT(T1K_ARENA_FULL(ar));
	}
	if (d->eflags & T1K_ELEM_INSTANCES) {
		for (i = 0; i < (uint32_t)x; i++) {
			t1k_init_obj(q + (size_t)i * d->esize, d->elem);
		}
	}
	T1K_OVERWRITE(&arr->data);
	T1K_STORE_REF(&arr->data, q);
	arr->len = (uintptr_t)x;
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_SCAT
T1K_OPDEF(scat)
{
	T1K_START;
	arr = (t1k_array *)os[vm->osp - 2];
	src = (t1k_array *)os[vm->osp - 1];
	if (!T1K_DATA(arr) || !T1K_DATA(src)) {
		T1K_ABORT(t1k_abort(vm, T1K_ERR_UNINIT, "access to an uninitialized array"));
	}
	q = t1k_push_string(vm, (size_t)arr->len + (size_t)src->len);
	if (!q) {
		T1K_ABORT(t1k_abort_alloc(vm));
	}
	/* The pieces, read again: the allocation may have moved them. */
	arr = (t1k_array *)os[vm->osp - 3];
	src = (t1k_array *)os[vm->osp - 2];
	memcpy(q, T1K_DATA(arr), arr->len);
	memcpy(q + arr->len, T1K_DATA(src), src->len);
	os[vm->osp - 3] = os[vm->osp - 1];
	vm->osp -= 2;
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_TOSTR
T1K_OPDEF(tostr)
{
	T1K_START;
	/* What print would write, as a new string; a reference stays
	 * on the stack while its bytes are copied. */
	s = (unsigned)t1k_var(&p);
	if (s == T1K_REF) {
		t1k_render_ref(vm, os[vm->osp - 1]);
	} else {
		vm->pend_len = t1k_fmt(vm->pbuf, s, t1k_popv(vm, s));
		vm->pend = vm->pbuf;
	}
	q = t1k_push_string(vm, vm->pend_len);
	if (q) {
		memcpy(q, vm->pend, vm->pend_len);
	}
	vm->pend_len = vm->pend2_len = 0;
	if (!q) {
		T1K_ABORT(t1k_abort_alloc(vm));
	}
	if (s == T1K_REF) {
		os[vm->osp - 2] = os[vm->osp - 1];
		vm->osp--;
	}
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_TRAP
T1K_OPDEF(trap)
{
	T1K_START;
	T1K_ABORT(t1k_abort(vm, T1K_ERR_BUG, "unreachable code reached (a compiler bug)"));
}
#endif

#ifdef T1K_OP_FAIL
T1K_OPDEF(fail)
{
	T1K_START;
	arr = (t1k_array *)os[--vm->osp];
	q = T1K_DATA(arr);
	T1K_ABORT(t1k_abort_bytes(vm, T1K_ERR_FAIL, q, q ? arr->len : 0));
}
#endif

#ifdef T1K_OP_IBIN
T1K_OPDEF(ibin)
{
	T1K_START;
	k = (unsigned)t1k_var(&p);
	y = t1k_popv(vm, T1K_INT);
	x = t1k_popv(vm, T1K_INT);
	switch (k) {
	case 0:
		if (!t1k_add64(x, y, &z) || !t1k_int_ok(z)) {
			t1k_add128(x, y, &a, &b);
			T1K_ABORT(t1k_abort_overflow(vm, a, b));
		}
		break;
	case 1:
		if (!t1k_sub64(x, y, &z) || !t1k_int_ok(z)) {
			t1k_sub128(x, y, &a, &b);
			T1K_ABORT(t1k_abort_overflow(vm, a, b));
		}
		break;
	case 2:
		if (!t1k_mul64(x, y, &z) || !t1k_int_ok(z)) {
			t1k_mul128((uint64_t)x, (uint64_t)y, 1, &a, &b);
			T1K_ABORT(t1k_abort_overflow(vm, a, b));
		}
		break;
	case 3:
	case 4:
		if (y == 0) {
			T1K_ABORT(t1k_abort(vm, T1K_ERR_ARITH, "division by zero"));
		}
		if (y == -1) {
			if (k == 3 && (x == INT64_MIN || !t1k_int_ok(-x))) {
				t1k_sub128(0, x, &a, &b);
				T1K_ABORT(t1k_abort_overflow(vm, a, b));
			}
			z = k == 3 ? -x : 0;
		} else {
			z = k == 3 ? x / y : x % y;
		}
		break;
	case 5:
		z = t1k_int_bits((uint64_t)x & (uint64_t)y);
		break;
	case 6:
		z = t1k_int_bits((uint64_t)x | (uint64_t)y);
		break;
	case 7:
		z = t1k_int_bits((uint64_t)x ^ (uint64_t)y);
		break;
	case 8:
		z = t1k_int_bits(~((uint64_t)x ^ (uint64_t)y));
		break;
	case 9:
		z = x < y ? x : y;
		break;
	default:
		z = x > y ? x : y;
		break;
	}
	t1k_pushv(vm, T1K_INT, z);
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_IUN
T1K_OPDEF(iun)
{
	T1K_START;
	k = (unsigned)t1k_var(&p);
	x = t1k_popv(vm, T1K_INT);
	if (k == 3) {
		z = t1k_int_bits(~(uint64_t)x);
	} else {
		int ok = k == 0 ? t1k_sub64(0, x, &z)
		    : k == 1 ? t1k_add64(x, 1, &z) : t1k_sub64(x, 1, &z);

		if (!ok || !t1k_int_ok(z)) {
			if (k == 1) {
				t1k_add128(x, 1, &a, &b);
			} else {
				t1k_sub128(k == 0 ? 0 : x, k == 0 ? x : 1, &a, &b);
			}
			T1K_ABORT(t1k_abort_overflow(vm, a, b));
		}
	}
	t1k_pushv(vm, T1K_INT, z);
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_ICMP
T1K_OPDEF(icmp)
{
	T1K_START;
	k = (unsigned)t1k_var(&p);
	y = t1k_popv(vm, T1K_INT);
	x = t1k_popv(vm, T1K_INT);
	ws[vm->wsp++] = k == 0 ? x < y : k == 1 ? x <= y : k == 2 ? x > y : x >= y;
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_ISHIFT
T1K_OPDEF(ishift)
{
	T1K_START;
	k = (unsigned)t1k_var(&p);
	y = t1k_popv(vm, T1K_INT);
	x = t1k_popv(vm, T1K_INT);
	if (y < 0) {
		T1K_ABORT(t1k_abort(vm, T1K_ERR_ARITH, "negative shift count"));
	}
	if (k == 0) {
		if (x == 0) {
			z = 0;
		} else if (y >= T1K_INT_BITS) {
			T1K_ABORT(t1k_abort(vm, T1K_ERR_ARITH, "std::int overflow (shift)"));
		} else if (x > T1K_INT_MAX / (int64_t)(((uint64_t)1) << y)
		    || x < T1K_INT_MIN / (int64_t)(((uint64_t)1) << y)) {
			/* x times 2^y, in 128 bits; y is below 64. */
			b = (uint64_t)x << y;
			a = ((x < 0 ? UINT64_MAX : 0) << y) | (y ? (uint64_t)x >> (64 - y) : 0);
			T1K_ABORT(t1k_abort_overflow(vm, a, b));
		} else {
			z = x * (int64_t)(((uint64_t)1) << y);
		}
	} else {
		z = y >= T1K_INT_BITS ? (x < 0 ? -1 : 0) : t1k_asr(x, (unsigned)y);
	}
	t1k_pushv(vm, T1K_INT, z);
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_IDIVMOD
T1K_OPDEF(idivmod)
{
	T1K_START;
	y = t1k_popv(vm, T1K_INT);
	x = t1k_popv(vm, T1K_INT);
	if (y == 0) {
		T1K_ABORT(t1k_abort(vm, T1K_ERR_ARITH, "division by zero"));
	}
	if (y == -1) {
		if (x == INT64_MIN || !t1k_int_ok(-x)) {
			t1k_sub128(0, x, &a, &b);
			T1K_ABORT(t1k_abort_overflow(vm, a, b));
		}
		z = -x;
		x = 0;
	} else {
		z = x / y;
		x = x % y;
	}
	t1k_pushv(vm, T1K_INT, z);
	t1k_pushv(vm, T1K_INT, x);
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_WBIN
T1K_OPDEF(wbin)
{
	T1K_START;
	s = (unsigned)t1k_var(&p);
	k = (unsigned)t1k_var(&p);
	y = t1k_popv(vm, s);
	x = t1k_popv(vm, s);
	a = (uint64_t)x;
	b = (uint64_t)y;
	switch (k) {
	case 0:
		c = a + b;
		break;
	case 1:
		c = a - b;
		break;
	case 2:
		c = a * b;
		break;
	case 3:
	case 4:
		if (b == 0) {
			T1K_ABORT(t1k_abort(vm, T1K_ERR_ARITH, "division by zero"));
		}
		if (!t1k_signed(s)) {
			c = k == 3 ? a / b : a % b;
		} else if (y == -1) {
			c = k == 3 ? (uint64_t)0 - a : 0;
		} else {
			c = (uint64_t)(k == 3 ? x / y : x % y);
		}
		break;
	case 5:
		c = a & b;
		break;
	case 6:
		c = a | b;
		break;
	case 7:
		c = a ^ b;
		break;
	case 8:
		c = ~(a ^ b);
		break;
	default:
		if (t1k_signed(s)) {
			c = (k == 9) == (x < y) ? a : b;
		} else {
			c = (k == 9) == (a < b) ? a : b;
		}
		break;
	}
	t1k_pushv(vm, s, t1k_norm(s, c));
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_WUN
T1K_OPDEF(wun)
{
	T1K_START;
	s = (unsigned)t1k_var(&p);
	k = (unsigned)t1k_var(&p);
	a = (uint64_t)t1k_popv(vm, s);
	c = k == 0 ? (uint64_t)0 - a : k == 1 ? a + 1 : k == 2 ? a - 1 : ~a;
	t1k_pushv(vm, s, t1k_norm(s, c));
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_WCMP
T1K_OPDEF(wcmp)
{
	T1K_START;
	s = (unsigned)t1k_var(&p);
	k = (unsigned)t1k_var(&p);
	y = t1k_popv(vm, s);
	x = t1k_popv(vm, s);
	if (t1k_signed(s)) {
		z = k == 0 ? x < y : k == 1 ? x <= y : k == 2 ? x > y : x >= y;
	} else {
		a = (uint64_t)x;
		b = (uint64_t)y;
		z = k == 0 ? a < b : k == 1 ? a <= b : k == 2 ? a > b : a >= b;
	}
	ws[vm->wsp++] = (uint32_t)z;
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_WSHIFT
T1K_OPDEF(wshift)
{
	T1K_START;
	unsigned w;

	s = (unsigned)t1k_var(&p);
	k = (unsigned)t1k_var(&p);
	w = t1k_width(s);
	y = t1k_popv(vm, T1K_INT);
	x = t1k_popv(vm, s);
	a = (uint64_t)x & (w == 64 ? ~(uint64_t)0 : (((uint64_t)1) << w) - 1);
	if (k >= 2) {
		unsigned r = (unsigned)(((y % (int64_t)w) + w) % w);

		if (k == 3) {
			r = (w - r) % w;
		}
		c = r == 0 ? a : (a << r) | (a >> (w - r));
	} else if (y < 0) {
		T1K_ABORT(t1k_abort(vm, T1K_ERR_ARITH, "negative shift count"));
	} else if (k == 0) {
		c = y >= (int64_t)w ? 0 : a << y;
	} else if (t1k_signed(s)) {
		z = y >= (int64_t)w ? (x < 0 ? -1 : 0) : t1k_asr(x, (unsigned)y);
		c = (uint64_t)z;
	} else {
		c = y >= (int64_t)w ? 0 : a >> y;
	}
	t1k_pushv(vm, s, t1k_norm(s, c));
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_WCOUNT
T1K_OPDEF(wcount)
{
	T1K_START;
	unsigned w, n = 0;

	s = (unsigned)t1k_var(&p);
	k = (unsigned)t1k_var(&p);
	w = t1k_width(s);
	a = (uint64_t)t1k_popv(vm, s);
	if (w < 64) {
		a &= (((uint64_t)1) << w) - 1;
	}
	if (k == 0) {
		n = t1k_popcount(a);
	} else if (k == 1) {
		while (n < w && !(a & (((uint64_t)1) << (w - 1 - n)))) {
			n++;
		}
	} else {
		while (n < w && !(a & (((uint64_t)1) << n))) {
			n++;
		}
	}
	t1k_pushv(vm, T1K_INT, n);
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_WDIVMOD
T1K_OPDEF(wdivmod)
{
	T1K_START;
	s = (unsigned)t1k_var(&p);
	y = t1k_popv(vm, s);
	x = t1k_popv(vm, s);
	if (y == 0) {
		T1K_ABORT(t1k_abort(vm, T1K_ERR_ARITH, "division by zero"));
	}
	if (!t1k_signed(s)) {
		a = (uint64_t)x / (uint64_t)y;
		b = (uint64_t)x % (uint64_t)y;
	} else if (y == -1) {
		a = (uint64_t)0 - (uint64_t)x;
		b = 0;
	} else {
		a = (uint64_t)(x / y);
		b = (uint64_t)(x % y);
	}
	t1k_pushv(vm, s, t1k_norm(s, a));
	t1k_pushv(vm, s, t1k_norm(s, b));
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_MULX
T1K_OPDEF(mulx)
{
	T1K_START;
	s = (unsigned)t1k_var(&p);
	y = t1k_popv(vm, s);
	x = t1k_popv(vm, s);
	/* The class of twice the width is the next one. */
	c = t1k_signed(s) ? (uint64_t)(x * y) : (uint64_t)x * (uint64_t)y;
	t1k_pushv(vm, s + 1, t1k_norm(s + 1, c));
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_MULHL
T1K_OPDEF(mulhl)
{
	T1K_START;
	s = (unsigned)t1k_var(&p);
	y = t1k_popv(vm, s);
	x = t1k_popv(vm, s);
	t1k_pushv(vm, s, t1k_norm(s, t1k_mulh(s, x, y)));
	/* The low half is unsigned: the class four below a signed one. */
	k = t1k_signed(s) ? s - 4 : s;
	t1k_pushv(vm, k, t1k_norm(k, (uint64_t)x * (uint64_t)y));
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_CONV
T1K_OPDEF(conv)
{
	T1K_START;
	s = (unsigned)t1k_var(&p);
	k = (unsigned)t1k_var(&p);
	x = t1k_popv(vm, s);
	if (k == T1K_INT && ((s == T1K_U64 && x < 0) || !t1k_int_ok(x))) {
		T1K_ABORT(t1k_abort_num(vm, T1K_ERR_ARITH, "overflow in conversion of ", s, x, " to std::int"));
	}
	t1k_pushv(vm, k, t1k_norm(k, (uint64_t)x));
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_EQ
T1K_OPDEF(eq)
{
	T1K_START;
	s = (unsigned)t1k_var(&p);
	if (s == T1K_REF) {
		vm->osp -= 2;
		z = os[vm->osp] == os[vm->osp + 1];
	} else {
		y = t1k_popv(vm, s);
		x = t1k_popv(vm, s);
		z = x == y;
	}
	ws[vm->wsp++] = (uint32_t)z;
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_BOOL
T1K_OPDEF(bool)
{
	T1K_START;
	k = (unsigned)t1k_var(&p);
	if (k == 0) {
		ws[vm->wsp - 1] ^= 1;
	} else {
		a = ws[--vm->wsp];
		b = ws[vm->wsp - 1];
		c = k == 1 ? a & b : k == 2 ? a | b : k == 3 ? a ^ b : (a ^ b) ^ 1;
		ws[vm->wsp - 1] = (uint32_t)c;
	}
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_JMP
T1K_OPDEF(jmp)
{
	T1K_START;
	x = t1k_unzigzag(t1k_var(&p));
	if (x < 0) {
		T1K_POLL(ip);
	}
	p += x;
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_JZ
T1K_OPDEF(jz)
{
	T1K_START;
	x = t1k_unzigzag(t1k_var(&p));
	if (x < 0) {
		T1K_POLL(ip);
	}
	if (!ws[--vm->wsp]) {
		p += x;
	}
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_JNZ
T1K_OPDEF(jnz)
{
	T1K_START;
	x = t1k_unzigzag(t1k_var(&p));
	if (x < 0) {
		T1K_POLL(ip);
	}
	if (ws[--vm->wsp]) {
		p += x;
	}
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_CALL
T1K_OPDEF(call)
{
	const uint8_t *const ip = p - 1;
	uint32_t f = (uint32_t)t1k_var(&p);

	(void)os;
	(void)ws;
	T1K_POLL(ip);
	vm->rs[vm->rsp].pc = (uint32_t)(p - t1k_code);
	vm->rs[vm->rsp].fp = vm->fp;
	vm->rs[vm->rsp].fn = vm->fn;
	vm->rsp++;
	t1k_enter(vm, f);
	p = t1k_code + vm->pc;
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_RET
T1K_OPDEF(ret)
{
	(void)os;
	(void)ws;
	if (vm->rsp == 0) {
		vm->pc = (uint32_t)(p - 1 - t1k_code);
		vm->status = T1K_DONE;
		return T1K_DONE;
	}
	vm->fsp = vm->fp;
	vm->rsp--;
	vm->fp = vm->rs[vm->rsp].fp;
	vm->fn = vm->rs[vm->rsp].fn;
	p = t1k_code + vm->rs[vm->rsp].pc;
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_TCASE
T1K_OPDEF(tcase)
{
	T1K_START;
	const t1k_type *d;
	uint32_t depth = (uint32_t)t1k_var(&p), n = (uint32_t)t1k_var(&p), i;
	int found = 0;

	memcpy(&d, os[vm->osp - 1 - depth], sizeof d);
	/* Displacements count from the end of the instruction. */
	for (i = 0; i < n; i++) {
		a = t1k_var(&p);
		y = t1k_unzigzag(t1k_var(&p));
		if (!found && a == d->index) {
			x = y;
			found = 1;
		}
	}
	if (!found) {
		T1K_ABORT(t1k_abort(vm, T1K_ERR_CASE, "no case for the type of an object"));
	}
	p += x;
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_TYPEOF
T1K_OPDEF(typeof)
{
	T1K_START;
	const t1k_type *d;

	memcpy(&d, os[vm->osp - 1], sizeof d);
	os[vm->osp - 1] = (void *)d;
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_SUBTYPE
T1K_OPDEF(subtype)
{
	T1K_START;
	const t1k_type *sup = (const t1k_type *)os[--vm->osp];
	const t1k_type *sub = (const t1k_type *)os[--vm->osp];
	uint32_t i;

	z = sub == sup;
	for (i = 0; !z && i < sub->nsupers; i++) {
		z = sub->supers[i] == sup->index;
	}
	ws[vm->wsp++] = (uint32_t)z;
	T1K_NEXT();
}
#endif

#if defined T1K_OP_PRINT || defined T1K_OP_PRINTLN
/*
 * print and println: what print writes for a value becomes the pending
 * output, which the output port takes before the next instruction runs;
 * if it has no room, the program suspends at the next instruction, and
 * t1k_run gives the port the rest first when it resumes.
 */
static inline int
t1k_print(t1k_vm *vm, void **os, const uint8_t **pp, int nl)
{
	const uint8_t *p = *pp;
	unsigned s = (unsigned)t1k_var(&p);

	*pp = p;
	if (s == T1K_REF) {
		t1k_render_ref(vm, os[--vm->osp]);
		vm->pend2 = (const uint8_t *)"\n";
		vm->pend2_len = nl ? 1 : 0;
	} else {
		vm->pend_len = t1k_fmt(vm->pbuf, s, t1k_popv(vm, s));
		if (nl) {
			vm->pbuf[vm->pend_len++] = '\n';
		}
		vm->pend = vm->pbuf;
		vm->pend2_len = 0;
	}
	if ((vm->pend_len || vm->pend2_len) && !t1k_drain(vm)) {
		vm->pc = (uint32_t)(p - t1k_code);
		vm->wait = T1K_WAIT_OUTPUT;
		vm->status = T1K_YIELD;
		return T1K_YIELD;
	}
	return T1K_RUNNING;
}
#endif

#ifdef T1K_OP_PRINT
T1K_OPDEF(print)
{
	(void)ws;
	T1K_SHARED(t1k_print(vm, os, &p, 0));
}
#endif

#ifdef T1K_OP_PRINTLN
T1K_OPDEF(println)
{
	(void)ws;
	T1K_SHARED(t1k_print(vm, os, &p, 1));
}
#endif

#ifdef T1K_OP_READB
T1K_OPDEF(readb)
{
	T1K_START;
	if (!vm->in_len) {
		if (vm->in_end) {
			T1K_ABORT(t1k_abort(vm, T1K_ERR_INPUT, "end of input"));
		}
		vm->pc = (uint32_t)(ip - t1k_code);
		vm->wait = T1K_WAIT_INPUT;
		vm->status = T1K_YIELD;
		return T1K_YIELD;
	}
	ws[vm->wsp++] = *vm->in++;
	vm->in_len--;
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_EOF
T1K_OPDEF(eof)
{
	T1K_START;
	if (!vm->in_len && !vm->in_end) {
		vm->pc = (uint32_t)(ip - t1k_code);
		vm->wait = T1K_WAIT_INPUT;
		vm->status = T1K_YIELD;
		return T1K_YIELD;
	}
	ws[vm->wsp++] = vm->in_len == 0;
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_WRITEB
T1K_OPDEF(writeb)
{
	T1K_START;
	if (vm->out_len >= vm->out_cap) {
		vm->pc = (uint32_t)(ip - t1k_code);
		vm->wait = T1K_WAIT_OUTPUT;
		vm->status = T1K_YIELD;
		return T1K_YIELD;
	}
	vm->out[vm->out_len++] = (uint8_t)ws[--vm->wsp];
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_WRITEEB
T1K_OPDEF(writeeb)
{
	T1K_START;
	if (vm->eout && vm->eout_len >= vm->eout_cap) {
		vm->pc = (uint32_t)(ip - t1k_code);
		vm->wait = T1K_WAIT_OUTPUT;
		vm->status = T1K_YIELD;
		return T1K_YIELD;
	}
	c = ws[--vm->wsp];
	if (vm->eout)
		vm->eout[vm->eout_len++] = (uint8_t)c;
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_EXIT
T1K_OPDEF(exit)
{
	T1K_START;
	x = t1k_popv(vm, T1K_INT);
	if (x < 0 || x > 255)
		T1K_ABORT(t1k_abort_num(vm, T1K_ERR_EXIT, "exit status ", T1K_I64, x, " out of range (0 to 255)"));
	vm->exit = (int)x;
	vm->status = T1K_DONE;
	return T1K_DONE;
}
#endif

#ifdef T1K_OP_EXTERN
T1K_OPDEF(extern)
{
	T1K_START;
	if (t1k_extern_call(vm, (uint32_t)t1k_var(&p)) != T1K_RUNNING) {
		T1K_ABORT(T1K_ERROR);
	}
	T1K_NEXT();
}
#endif

#ifdef T1K_OP_YIELD
T1K_OPDEF(yield)
{
	T1K_START;
	vm->pc = (uint32_t)(p - t1k_code);
	vm->wait = T1K_WAIT_YIELD;
	vm->status = T1K_YIELD;
	return T1K_YIELD;
}
#endif

/*
 * The VM's part of t1k_run: gives the output port what print left
 * pending, then runs the instruction at vm->pc, which runs the rest.
 */
static int
t1k_vm_exec(t1k_vm *vm)
{
	const uint8_t *p;

	if (vm->status != T1K_RUNNING && vm->status != T1K_YIELD) {
		return vm->status;
	}
	vm->status = T1K_RUNNING;
	vm->wait = T1K_WAIT_NONE;
	if ((vm->pend_len || vm->pend2_len) && !t1k_drain(vm)) {
		vm->wait = T1K_WAIT_OUTPUT;
		vm->status = T1K_YIELD;
		return T1K_YIELD;
	}
	p = t1k_code + vm->pc;
	T1K_SEE(p);
#ifdef T1K_MUSTTAIL
	return t1k_ops[*p](vm, p + 1, vm->os, vm->ws);
#else
	for (;;) {
		int r = t1k_ops[*p](vm, p + 1, vm->os, vm->ws);

		if (r != T1K_RUNNING) {
			return r;
		}
		p = t1k_code + vm->pc;
		T1K_SEE(p);
	}
#endif
}

/*
 * The host interface (t1k.h), which the program's descriptor points to
 * (prefix_program, after the program's context in its C file).
 */

/* The heap the host chose, when it initializes the context: T1K_OK or why
 * not. A program that never allocates takes any, and has none. */
static int
t1k_heap_open(t1k_vm *vm, const t1k_heap_config *c)
{
	(void)vm;
	if (c->kind == T1K_HEAP_NONE) {
		return T1K_OK;
	}
	if (c->kind == T1K_HEAP_REGION) {
#ifdef T1K_ALLOCATES
		if (!t1k_portable_init(vm, c)) {
			return T1K_HEAP_TOO_SMALL;
		}
#endif
	} else if (c->kind == T1K_HEAP_SYSTEM) {
#ifdef T1K_C4
		if (!t1k_c4_start(vm, c)) {
			return T1K_HEAP_UNAVAILABLE;
		}
#elif defined T1K_ALLOCATES
		return T1K_HEAP_UNAVAILABLE;
#endif
	} else {
		return T1K_HEAP_UNAVAILABLE;
	}
#ifdef T1K_ALLOCATES
	vm->heap_kind = c->kind;
#endif
	return T1K_OK;
}

/*
 * The context made the program's (t1k_init), whatever it held, with its
 * stacks os, ws, rs and fs, and what the host chose (none if config is
 * null). It runs nothing until it is started.
 */
static int
t1k_vm_init(t1k_vm *vm, const t1k_program *program, const t1k_config *config,
    void **os, uint32_t *ws, t1k_ret *rs, void *fs)
{
	t1k_config none;
	int r;

	if (!config) {
		memset(&none, 0, sizeof none);
		config = &none;
	}
	memset(vm, 0, sizeof *vm);
	vm->program = program;
	vm->user = config->user;
	vm->externs = config->externs;
	vm->os = os;
	vm->ws = ws;
	vm->rs = rs;
	vm->fs = (unsigned char *)fs;
	t1k_abort(vm, T1K_ERR_STATE, "not started (t1k_start)");
	r = t1k_heap_open(vm, &config->heap);
	if (r == T1K_OK) {
		vm->fns = t1k_fns;
	}
	return r;
}

/* The program ready to run the entry point entry from the start
 * (t1k_start): the machine reset, and nothing the host set. */
static int
t1k_vm_start(t1k_vm *vm, uint32_t entry)
{
	if (vm->fns != t1k_fns) {
		return T1K_BAD_STATE;
	}
	if (entry >= T1K_ENTRIES) {
		return T1K_BAD_ENTRY;
	}
	vm->osp = vm->wsp = vm->rsp = vm->fp = vm->fsp = 0;
	vm->steps = 0;
	vm->exit = 0;
	vm->wait = T1K_WAIT_NONE;
	vm->status = T1K_RUNNING;
	vm->error_code = T1K_ERR_NONE;
	vm->error_fn = 0;
	vm->error[0] = 0;
	vm->pend_len = vm->pend2_len = 0;
	T1K_CLEAR_SIGNAL(vm, T1K_SIGNAL_INTERRUPT);
	t1k_enter(vm, t1k_entries[entry]);
	return T1K_OK;
}

/*
 * Runs the program until it ends, fails or suspends (t1k_run), with the
 * steps its budget allows, and counts those it takes. Outside, it is
 * stopped as far as the concurrent collector is concerned (gc_c4.c), which
 * may pause it only in here, at a step.
 */
static int
t1k_vm_run(t1k_vm *vm)
{
	int64_t fuel = vm->budget && vm->budget < (uint64_t)INT64_MAX ? (int64_t)vm->budget : INT64_MAX;
	int r;

	vm->fuel = fuel;
#ifdef T1K_C4
	t1k_c4_enter(vm);
#endif
	r = t1k_vm_exec(vm);
#ifdef T1K_C4
	t1k_c4_leave(vm);
#endif
	vm->steps += (uint64_t)(fuel - vm->fuel);
	return r;
}

/* What the heap has been through (t1k_stats). */
static void
t1k_vm_stats(const t1k_vm *vm, t1k_heap_stats *s)
{
	memset(s, 0, sizeof *s);
	(void)vm;
#ifdef T1K_C4
	if (vm->heap_kind == T1K_HEAP_SYSTEM) {
		t1k_c4_stats(vm, s);
	}
#endif
#ifdef T1K_ALLOCATES
	if (vm->heap_kind == T1K_HEAP_REGION) {
		t1k_portable_stats(vm, s);
	}
#endif
}

/* The heap ended (t1k_fini): the concurrent collector's threads end and
 * its memory goes back; the context may be initialized again. */
static void
t1k_vm_fini(t1k_vm *vm)
{
#ifdef T1K_C4
	t1k_c4_free(vm);
#endif
	memset(&vm->portable, 0, sizeof vm->portable);
	vm->heap_kind = T1K_HEAP_NONE;
	vm->fns = 0;
	t1k_abort(vm, T1K_ERR_STATE, "finished with (t1k_fini)");
}

#ifdef T1K_HOSTED
#include <stdio.h>
#include <stdlib.h>

/* With T1K_STATS set, what the heap went through, on standard error. */
static void
t1k_hosted_report(const t1k_vm *vm)
{
	if (!getenv("T1K_STATS")) {
		return;
	}
#ifdef T1K_C4
	if (vm->heap_kind == T1K_HEAP_SYSTEM && vm->c4) {
		const t1k_c4 *g = vm->c4;

		fprintf(stderr, "t1k: %zu collections, %zu bytes moved, %zu bytes live after the last, "
		    "%zu bytes in regions, limit %zu bytes; %zu pauses, %.3f ms in all, %.3f ms at most; "
		    "%zu pages built, %zu on faults; %zu stalls, %.3f ms; %zu workers, cycles of %.3f ms "
		    "on average, %.3f ms at most\n",
		    g->collections, g->moved, g->marked, g->used, g->limit, g->pauses,
		    (double)g->pause_ns / 1e6, (double)g->pause_max / 1e6, g->pages, g->faults,
		    g->stalls, (double)g->stall_ns / 1e6, g->nworkers,
		    g->collections ? (double)g->cycle_ns / 1e6 / (double)g->collections : 0.0,
		    (double)g->cycle_max / 1e6);
		return;
	}
#endif
#ifdef T1K_ALLOCATES
	if (vm->heap_kind == T1K_HEAP_REGION) {
		const t1k_portable *h = &vm->portable;

		fprintf(stderr, "t1k: %zu collections, %zu of the young generation, %zu bytes moved, "
		    "%zu bytes live after the last full one, %zu bytes old, region of %zu bytes; %zu rescans\n",
		    h->collections, h->minor, h->moved, h->live, (size_t)(h->old_top - h->lo),
		    (size_t)(h->hi - h->lo), h->rescans);
	}
#endif
	(void)vm;
}

/* A size from the environment, with an optional k, m or g; 0 if unset. */
static size_t
t1k_hosted_size(const char *name)
{
	const char *e = getenv(name);
	char *end;
	size_t n;

	if (!e || !*e) {
		return 0;
	}
	n = (size_t)strtoull(e, &end, 10);
	switch (*end) {
	case 'g': case 'G': n <<= 30; break;
	case 'm': case 'M': n <<= 20; break;
	case 'k': case 'K': n <<= 10; break;
	default: break;
	}
	return n;
}

/*
 * The heap of a program the hosted main runs, which it chooses as any host
 * does, from its environment, for tests: the system's, with the concurrent
 * collector, where there is one (Linux), of at most T1K_GC_LIMIT bytes,
 * moving objects as T1K_GC_MODE says (marking, stopped); else, or with
 * T1K_GC_MODE=portable, a region of the C library's, of T1K_GC_LIMIT bytes
 * or 256 MiB, with the portable one. T1K_GC_STRESS=N collects every N
 * allocations, and checks the heap after each collection, as
 * T1K_GC_VERIFY does.
 */
static void
t1k_hosted_heap(t1k_heap_config *c)
{
	const char *mode = getenv("T1K_GC_MODE"), *v = getenv("T1K_GC_VERIFY"), *st = getenv("T1K_GC_STRESS");

	memset(c, 0, sizeof *c);
	c->flags = v && *v && *v != '0' ? T1K_HEAP_VERIFY : 0;
	if (st && *st) {
		long n = strtol(st, 0, 10);

		c->stress = n > 0 ? (unsigned)n : 1;
		c->flags |= T1K_HEAP_VERIFY;
	}
#ifdef T1K_C4
	if (!mode || strcmp(mode, "portable") != 0) {
		c->kind = T1K_HEAP_SYSTEM;
		c->limit = t1k_hosted_size("T1K_GC_LIMIT");
		c->mode = !mode ? T1K_HEAP_CONCURRENT : strcmp(mode, "stopped") == 0 ? T1K_HEAP_STOPPED
		    : strcmp(mode, "marking") == 0 ? T1K_HEAP_MARKING : T1K_HEAP_CONCURRENT;
		return;
	}
#endif
	(void)mode;
	c->kind = T1K_HEAP_REGION;
	c->size = t1k_hosted_size("T1K_GC_LIMIT");
	c->size = c->size ? c->size : (size_t)256 << 20;
	c->buf = calloc(1, c->size);
	c->flags |= T1K_HEAP_ZEROED;
}

/*
 * Runs the first entry point of a program with standard input and output
 * as its ports, as the t1k command does with --main: a host like any other,
 * through the host interface.
 */
static int
t1k_hosted(const t1k_program *program, t1k_vm *vm)
{
	static uint8_t in[256];
	uint8_t out[256], eout[256];
	t1k_config c;

	memset(&c, 0, sizeof c);
#ifdef T1K_ALLOCATES
	t1k_hosted_heap(&c.heap);
#endif
	if (t1k_init(vm, program, &c) != T1K_OK) {
		fprintf(stderr, "error: the system gave the program no heap\n");
		return 1;
	}
	t1k_start(vm, 0);
	for (;;) {
		int r;

		t1k_output(vm, out, sizeof out);
		t1k_error_output(vm, eout, sizeof eout);
		r = t1k_run(vm);
		fwrite(out, 1, t1k_output_len(vm), stdout);
		if (t1k_error_output_len(vm)) {
			fflush(stdout);
			fwrite(eout, 1, t1k_error_output_len(vm), stderr);
		}
		if (r == T1K_DONE || r == T1K_ERROR) {
			int status = r == T1K_DONE ? t1k_exit_status(vm) : 1;

			fflush(stdout);
			if (r == T1K_ERROR) {
				fprintf(stderr, "error: %s\n", t1k_error(vm));
			}
			t1k_hosted_report(vm);
			t1k_fini(vm);
			free(c.heap.buf);
			return status;
		}
		if (t1k_wait(vm) == T1K_WAIT_INPUT) {
			size_t n;

			fflush(stdout);
			n = fread(in, 1, sizeof in, stdin);
			if (n) {
				t1k_input(vm, in, n);
			} else {
				t1k_input_end(vm);
			}
		}
	}
}
#endif
