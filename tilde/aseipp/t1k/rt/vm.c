// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

/*
 * The VM loop of T1K's register VM (docs/vm.md), and the host interface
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
 *   any), t1k_origins (T1K_ORIGINS, if it inlines any function), t1k_fns, t1k_types and what they point to, t1k_consts,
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
 * steps its run may (fuel), and looks for what other threads ask of it
 * (vm->signal, t1k.h), which t1k_slow_poll answers. The requests are
 * atomic, and the program clears the host's.
 */
#if defined __GNUC__
#define T1K_LIKELY(x) __builtin_expect(!!(x), 1)
#define T1K_UNLIKELY(x) __builtin_expect(!!(x), 0)
#define T1K_SIGNALS(vm) __atomic_load_n(&(vm)->signal, __ATOMIC_RELAXED)
#define T1K_CLEAR_SIGNAL(vm, bit) __atomic_fetch_and(&(vm)->signal, ~(unsigned)(bit), __ATOMIC_RELAXED)
#else
#define T1K_LIKELY(x) (x)
#define T1K_UNLIKELY(x) (x)
#define T1K_SIGNALS(vm) (*(volatile unsigned *)&(vm)->signal)
#define T1K_CLEAR_SIGNAL(vm, bit) (*(volatile unsigned *)&(vm)->signal &= ~(unsigned)(bit))
#endif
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
	vm->status = T1K_ERROR;
	return T1K_ERROR;
}

static inline int
t1k_abort(t1k_vm *vm, int code, const char *msg)
{
	return t1k_abort_bytes(vm, code, msg, strlen(msg));
}

/* Whether i indexes n elements: one unsigned comparison, as n is far below
 * 2^63 (an array has fewer than 2^29 elements), so a negative i is too
 * large. */
static inline int
t1k_index_ok(int64_t i, uint64_t n)
{
	return (uint64_t)i < n;
}

/* Arithmetic on std::int, as int64_t values within the target's range. */

static inline int
t1k_int_ok(int64_t v)
{
	return v >= T1K_INT_MIN && v <= T1K_INT_MAX;
}

/* a + b, a - b, a * b without overflowing int64_t; 0 on overflow. With
 * GCC and clang, the processor's overflow flag says so. */
#if defined __has_builtin
#if __has_builtin(__builtin_add_overflow) && __has_builtin(__builtin_mul_overflow)
#define T1K_OVERFLOW_BUILTINS 1
#endif
#endif

#ifdef T1K_OVERFLOW_BUILTINS
static inline int
t1k_add64(int64_t a, int64_t b, int64_t *r)
{
	return !__builtin_add_overflow(a, b, r);
}

static inline int
t1k_sub64(int64_t a, int64_t b, int64_t *r)
{
	return !__builtin_sub_overflow(a, b, r);
}

static inline int
t1k_mul64(int64_t a, int64_t b, int64_t *r)
{
	return !__builtin_mul_overflow(a, b, r);
}
#else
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
#endif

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

/* A function's frame of bytes, at vm->fp: zeroed, with the headers of
 * its local instances written. */
static void
t1k_frame(t1k_vm *vm, const t1k_fn *fn)
{
	uint32_t i, j;

	vm->fsp = vm->fp + fn->frame;
	memset(vm->fs + vm->fp, 0, fn->frame);
	for (i = 0; i < fn->ninits; i++) {
		const t1k_inst *e = &fn->inits[i];

		for (j = 0; j < e->count; j++) {
			t1k_init_obj(vm->fs + vm->fp + e->off + (size_t)j * e->stride, e->type);
		}
	}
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
 * A new string of len bytes, for the caller to fill before it allocates
 * again; null when the heap is full. Its storage is held where the
 * collectors see it while its instance is allocated, which may move it.
 */
static inline t1k_array *
t1k_new_string(t1k_vm *vm, size_t len)
{
	const t1k_type *d = &t1k_types[T1K_STRING_TYPE];
	t1k_array *s;

	if (len >= ((size_t)1 << 29)) {
		return 0;
	}
	vm->temp[0] = t1k_alloc(vm, d, (uint32_t)len, len, 1);
	if (!vm->temp[0]) {
		return 0;
	}
	s = (t1k_array *)t1k_alloc(vm, d, 1, sizeof(t1k_array), 0);
	if (s) {
		s->hdr = d;
		s->data = vm->temp[0];
		/* The instance may be old, if the young generation is small. */
		T1K_CARD(&s->data);
		s->len = len;
	}
	vm->temp[0] = 0;
	return s;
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
 * its own indirect jump, which branch prediction tells apart, and the
 * machine's registers stay in registers: the code at the instruction, the
 * windows of object and word slots, and the steps the run may still take
 * (blog.reverberate.org, "Parsing Protobuf at 2+GB/s: How I Learned To
 * Love Tail Calls in C", 2021). With clang they use preserve_none (t1k.h),
 * which saves no register: an instruction spends nothing on registers it
 * does not touch, and its rare paths (a pause, an error) are tail calls
 * too, which keep it from saving any for them.
 *
 * The registers go back to the machine (T1K_SAVE) only when the program
 * stops, at the instruction to run when it resumes (the same one, for one
 * that cannot proceed) or the one that failed, which the message may name
 * (t1k_abort_uninit); and before anything a collector may look at the
 * frames during. A compiler without musttail gets a loop instead: each
 * function returns, having saved them, and the loop calls the next.
 */
#if defined __has_attribute
#if __has_attribute(musttail)
#define T1K_MUSTTAIL __attribute__((musttail))
#endif
#endif

/* The fields of an instruction's first word, which every instruction's
 * function receives (ins), loaded with its opcode when the previous one
 * dispatched: the opcode, then bytes A, B and C, or a 16-bit D over B and
 * C; B, C and D signed. */
#define T1K_A(i) (((i) >> 8) & 0xFF)
#define T1K_B(i) (((i) >> 16) & 0xFF)
#define T1K_C(i) ((i) >> 24)
#define T1K_D(i) ((i) >> 16)
#define T1K_SB(i) ((int64_t)(int8_t)(uint8_t)((i) >> 16))
#define T1K_SC(i) ((int64_t)(int8_t)(uint8_t)((i) >> 24))
#define T1K_SD(i) ((int64_t)(int16_t)(uint16_t)((i) >> 16))

/* The machine's registers, back in the machine. */
#define T1K_SAVE() \
	(vm->pc = (uint32_t)(pc - t1k_code), vm->ro = (uint32_t)(R - vm->os), \
	    vm->wo = (uint32_t)(W - vm->ws), vm->rsp = (uint32_t)(RS - vm->rs), vm->fuel = fuel)

#ifdef T1K_TRACE
/* Debugging: each instruction, with the windows' places. */
#define T1K_SEE(at) \
	fprintf(stderr, "t1k: pc %u op %u fn %u ro %u wo %u rs %u\n", \
	    (unsigned)((at) - t1k_code), (unsigned)(*(at) & 0xFF), \
	    (unsigned)t1k_fn_at(vm, (uint32_t)((at) - t1k_code)), \
	    (unsigned)(R - vm->os), (unsigned)(W - vm->ws), (unsigned)(RS - vm->rs))
#else
#define T1K_SEE(at) ((void)0)
#endif

/* The instruction at pc runs next. */
#ifdef T1K_MUSTTAIL
#define T1K_JUMP() \
	do { \
		uint32_t n_ = *pc; \
		T1K_SEE(pc); \
		T1K_MUSTTAIL return t1k_ops[n_ & 0xFF](vm, pc, R, W, RS, fuel, n_); \
	} while (0)
#else
#define T1K_JUMP() \
	do { \
		T1K_SAVE(); \
		return T1K_RUNNING; \
	} while (0)
#endif

/* The next instruction runs, after this one's n words. */
#define T1K_NEXT(n) \
	do { \
		pc += (n); \
		T1K_JUMP(); \
	} while (0)

/*
 * Coverage of the program's own code, for a fuzzer (fuzz/README.md), in a
 * build that defines T1K_COVERAGE; nothing otherwise. The host defines
 * three variables:
 * - t1k_cov_edges, T1K_COV_EDGES counters, which the instructions bump as
 *   SanitizerCoverage's 8-bit counters are for C code (the host registers
 *   them with the fuzzer as such): each conditional jump, by its offset in
 *   the code and whether it jumps; each case of a type case taken; each
 *   call, by the call's offset;
 * - t1k_cov_cmps, room for T1K_COV_CMPS comparisons, three words each:
 *   the two words a compare-and-branch or an equality compares, and 1 if
 *   the second is a constant of the code, else 0; and t1k_cov_ncmps, how
 *   many it holds, which the host resets. The comparisons feed the
 *   fuzzer's dictionary, as SanitizerCoverage's trace-cmp does.
 */
#ifdef T1K_COVERAGE
#define T1K_COV_EDGES ((uint32_t)1 << 20)
#define T1K_COV_CMPS 16384
extern unsigned char *t1k_cov_edges;
extern uint64_t *t1k_cov_cmps;
extern uint32_t *t1k_cov_ncmps;
#define T1K_COV(at, k) \
	(t1k_cov_edges[((uint32_t)((at) - t1k_code) * 4u + (uint32_t)(k)) & (T1K_COV_EDGES - 1)]++)
#define T1K_COV_CMP(x, y, c) \
	do { \
		uint32_t n_ = *t1k_cov_ncmps; \
		if (n_ < T1K_COV_CMPS) { \
			t1k_cov_cmps[3 * n_] = (uint64_t)(x); \
			t1k_cov_cmps[3 * n_ + 1] = (uint64_t)(y); \
			t1k_cov_cmps[3 * n_ + 2] = (c); \
			*t1k_cov_ncmps = n_ + 1; \
		} \
	} while (0)
#else
#define T1K_COV(at, k) ((void)0)
#define T1K_COV_CMP(x, y, c) ((void)0)
#endif

/*
 * A conditional jump: n words on if cond fails, n + d if it holds, with a
 * dispatch for each, so that the next instruction is fetched where branch
 * prediction says, rather than once the condition's slot is loaded and
 * compared (a select of the next instruction would make every instruction
 * after it wait for that), and each outcome has its own indirect jump.
 */
#define T1K_BRANCH(cond, n, d) \
	do { \
		if (cond) { \
			T1K_COV(pc, 1); \
			T1K_NEXT((n) + (d)); \
		} \
		T1K_COV(pc, 0); \
		T1K_NEXT(n); \
	} while (0)

/* Stops the program, at this instruction, with what e returns (an abort,
 * which says why). */
#define T1K_ERR(e) return (T1K_SAVE(), (e))

/*
 * The instructions' functions keep none of the toolchain's hardening
 * (registers zeroed at every return, stack protectors), which a program's
 * build may ask for everywhere: each costs every instruction a few more,
 * and they hold no buffer an attacker could reach. The rest of the
 * program keeps it.
 */
#if defined __has_attribute
#if __has_attribute(zero_call_used_regs)
#define T1K_UNHARDENED_REGS __attribute__((zero_call_used_regs("skip")))
#endif
#if __has_attribute(no_stack_protector)
#define T1K_UNHARDENED_STACK __attribute__((no_stack_protector))
#endif
#endif
#ifndef T1K_UNHARDENED_REGS
#define T1K_UNHARDENED_REGS
#endif
#ifndef T1K_UNHARDENED_STACK
#define T1K_UNHARDENED_STACK
#endif
#define T1K_HANDLER T1K_UNHARDENED_REGS T1K_UNHARDENED_STACK

/* The machine's registers, as every instruction's function receives them;
 * a few have no use for their first word. */
#if defined __GNUC__
#define T1K_MAYBE_UNUSED __attribute__((unused))
#else
#define T1K_MAYBE_UNUSED
#endif
#define T1K_REGS \
	t1k_vm *vm, const uint32_t *pc, void **R, uint64_t *W, t1k_ret *RS, int64_t fuel, \
	    uint32_t ins T1K_MAYBE_UNUSED

#define T1K_OPDEF(name) T1K_HANDLER static T1K_CC int t1k_op_##name(T1K_REGS)

/*
 * An instruction's rare paths (a collector's barrier, an error, an
 * overflow) are a function of their own, t1k_slow_name, which the
 * instruction tail-calls with the machine's registers when its fast path
 * finds it cannot go on; it runs the instruction again, in full, from the
 * start, as nothing has changed yet. So the fast path calls nothing, and
 * with preserve_none it keeps everything in registers: no stack frame,
 * nothing saved, nothing spilled.
 */
#if defined __GNUC__
#define T1K_COLD __attribute__((cold, noinline))
#else
#define T1K_COLD
#endif
#define T1K_SLOWDEF(name) T1K_COLD T1K_HANDLER static T1K_CC int t1k_slow_##name(T1K_REGS)
#ifdef T1K_MUSTTAIL
#define T1K_SLOW(name) \
	do { \
		T1K_MUSTTAIL return t1k_slow_##name(vm, pc, R, W, RS, fuel, ins); \
	} while (0)
#else
#define T1K_SLOW(name) return t1k_slow_##name(vm, pc, R, W, RS, fuel, ins)
#endif

static T1K_CC int t1k_slow_poll(T1K_REGS);

/*
 * A step: a call or a backward jump. It takes one of the steps the run
 * may (fuel), and looks for what other threads ask of the program
 * (vm->signal); either sends it to t1k_slow_poll, by a tail call.
 */
#ifdef T1K_MUSTTAIL
#define T1K_POLL() \
	do { \
		if (T1K_UNLIKELY((--fuel < 0) | (T1K_SIGNALS(vm) != 0))) { \
			T1K_MUSTTAIL return t1k_slow_poll(vm, pc, R, W, RS, fuel, ins); \
		} \
	} while (0)
#else
#define T1K_POLL() \
	do { \
		if (T1K_UNLIKELY((--fuel < 0) | (T1K_SIGNALS(vm) != 0))) { \
			return t1k_slow_poll(vm, pc, R, W, RS, fuel, ins); \
		} \
	} while (0)
#endif

/* Suspends the program (whose registers are saved) for the reason why. */
static inline int
t1k_suspend(t1k_vm *vm, int why)
{
	vm->wait = why;
	vm->status = T1K_YIELD;
	return T1K_YIELD;
}

/*
 * A step the program may not take at once (T1K_POLL), at the instruction
 * at pc: it parks for the pause the collector asked for, then stops for
 * the host's interrupt, or at the end of the steps its run may take; or
 * runs the instruction again, which takes the step this time. A step it
 * does not take is not counted.
 */
T1K_HANDLER static T1K_CC int
t1k_slow_poll(T1K_REGS)
{
	unsigned sig = T1K_SIGNALS(vm);

	fuel++;
#ifdef T1K_C4
	if (sig & T1K_SIGNAL_SAFEPOINT) {
		T1K_SAVE();
		t1k_c4_park(vm);
	}
#endif
	if (sig & T1K_SIGNAL_INTERRUPT) {
		T1K_CLEAR_SIGNAL(vm, T1K_SIGNAL_INTERRUPT);
		T1K_SAVE();
		return t1k_suspend(vm, T1K_WAIT_INTERRUPT);
	}
	if (fuel <= 0) {
		fuel = 0;
		T1K_SAVE();
		return t1k_suspend(vm, T1K_WAIT_BUDGET);
	}
	T1K_JUMP();
}

/*
 * Values in memory, as word slots hold them: zero- or sign-extended to 64
 * bits (docs/vm.md). Each kind of load, by the name of its Ld (Reg.lean),
 * with its element size; each kind of store, by its Sw.
 */
static inline uint64_t
t1k_ld16(const unsigned char *p)
{
	uint16_t v;

	memcpy(&v, p, 2);
	return v;
}

static inline uint64_t
t1k_ld32(const unsigned char *p)
{
	uint32_t v;

	memcpy(&v, p, 4);
	return v;
}

static inline uint64_t
t1k_ld64(const unsigned char *p)
{
	uint64_t v;

	memcpy(&v, p, 8);
	return v;
}

#define T1K_LD_u8(p) ((uint64_t)*(const uint8_t *)(p))
#define T1K_LD_u16(p) t1k_ld16(p)
#define T1K_LD_u32(p) t1k_ld32(p)
#define T1K_LD_i8(p) ((uint64_t)(int64_t)*(const int8_t *)(p))
#define T1K_LD_i16(p) ((uint64_t)(int64_t)(int16_t)(uint16_t)t1k_ld16(p))
#define T1K_LD_i32(p) ((uint64_t)(int64_t)(int32_t)(uint32_t)t1k_ld32(p))
#define T1K_LD_x64(p) t1k_ld64(p)
#define T1K_SZ_u8 1
#define T1K_SZ_u16 2
#define T1K_SZ_u32 4
#define T1K_SZ_i8 1
#define T1K_SZ_i16 2
#define T1K_SZ_i32 4
#define T1K_SZ_x64 8

#define T1K_ST_b8(p, v) (*(uint8_t *)(p) = (uint8_t)(v))
#define T1K_ST_b16(p, v) \
	do { uint16_t v_ = (uint16_t)(v); memcpy((p), &v_, 2); } while (0)
#define T1K_ST_b32(p, v) \
	do { uint32_t v_ = (uint32_t)(v); memcpy((p), &v_, 4); } while (0)
#define T1K_ST_b64(p, v) \
	do { uint64_t v_ = (uint64_t)(v); memcpy((p), &v_, 8); } while (0)
#define T1K_SW_b8 1
#define T1K_SW_b16 2
#define T1K_SW_b32 4
#define T1K_SW_b64 8

/* A reference in memory, through the concurrent collector's load barrier. */
#ifdef T1K_C4
#define T1K_LOAD_REF(q) t1k_load_ref(vm, (void *)(q))
#else
static inline void *
t1k_load_ref_plain(const void *q)
{
	void *v;

	memcpy(&v, q, sizeof v);
	return v;
}
#define T1K_LOAD_REF(q) t1k_load_ref_plain(q)
#endif

/*
 * For fast paths: a reference in memory as it is, which is what the load
 * barrier gives while the concurrent collector moves nothing
 * (T1K_RELOCATING); and whether a reference about to be overwritten must
 * be logged, while it marks (T1K_MARKING). Either sends the instruction to
 * its slow path, which goes through the barriers.
 */
#ifdef T1K_C4
#define t1k_peek_ref(q) __atomic_load_n((void *const *)(const void *)(q), __ATOMIC_RELAXED)
#define T1K_RELOCATING(vm) ((vm)->relocating)
#define T1K_MARKING(vm) ((vm)->marking)
#else
#define t1k_peek_ref(q) t1k_load_ref_plain(q)
#define T1K_RELOCATING(vm) 0
#define T1K_MARKING(vm) 0
#endif

/* Whether a reference in memory is initialized. */
static inline uint64_t
t1k_is_set(const unsigned char *q)
{
	void *v;

#ifdef T1K_C4
	v = __atomic_load_n((void *const *)(const void *)q, __ATOMIC_RELAXED);
#else
	memcpy(&v, q, sizeof v);
#endif
	return v != 0;
}

/* Clears a slot of class s in memory: zero, false, uninitialized. */
static inline void
t1k_clear(t1k_vm *vm, unsigned s, unsigned char *q)
{
	if (s == T1K_REF) {
		T1K_OVERWRITE(q);
		T1K_STORE_REF(q, (void *)0);
	} else {
		memset(q, 0, t1k_size(s));
	}
	(void)vm;
}

/* ------------------------------------------------------------------ */
/* Moving values and constants */

#ifdef T1K_OP_MOVR
T1K_OPDEF(movr)
{
	uint32_t i = ins;

	R[T1K_A(i)] = R[T1K_B(i)];
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_MOVW
T1K_OPDEF(movw)
{
	uint32_t i = ins;

	W[T1K_A(i)] = W[T1K_B(i)];
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_KR
T1K_OPDEF(kr)
{
	uint32_t i = ins;

	R[T1K_A(i)] = t1k_consts[T1K_D(i)];
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_KW
T1K_OPDEF(kw)
{
	uint32_t i = ins;

	W[T1K_A(i)] = (uint64_t)T1K_SD(i);
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_KW32
T1K_OPDEF(kw32)
{
	uint32_t i = ins;

	W[T1K_A(i)] = (uint64_t)(int64_t)(int32_t)pc[1];
	T1K_NEXT(2);
}
#endif

#ifdef T1K_OP_KW64
T1K_OPDEF(kw64)
{
	uint32_t i = ins;

	W[T1K_A(i)] = (uint64_t)pc[1] | ((uint64_t)pc[2] << 32);
	T1K_NEXT(3);
}
#endif

#ifdef T1K_OP_LREF
T1K_OPDEF(lref)
{
	uint32_t i = ins;

	R[T1K_A(i)] = vm->fs + vm->fp + T1K_D(i);
	T1K_NEXT(1);
}
#endif

/* ------------------------------------------------------------------ */
/* Fields: the object in slot B, the offset C */

/* FGET_x A B C: word slot A gets the field. */
#define T1K_DEF_FGET(l) \
	T1K_OPDEF(fget_##l) \
	{ \
		uint32_t i = ins; \
		W[T1K_A(i)] = T1K_LD_##l((const unsigned char *)R[T1K_B(i)] + T1K_C(i)); \
		T1K_NEXT(1); \
	}

#ifdef T1K_OP_FGET_REF
T1K_SLOWDEF(fget_ref)
{
	uint32_t i = ins;
	void *v = T1K_LOAD_REF((unsigned char *)R[T1K_B(i)] + T1K_C(i));

	if (T1K_UNLIKELY(!v)) {
		T1K_ERR(t1k_abort_uninit(vm, 0, 0));
	}
	R[T1K_A(i)] = v;
	T1K_NEXT(1);
}

T1K_OPDEF(fget_ref)
{
	uint32_t i = ins;
	void *v = t1k_peek_ref((unsigned char *)R[T1K_B(i)] + T1K_C(i));

	if (T1K_UNLIKELY((v == 0) | (T1K_RELOCATING(vm) != 0))) {
		T1K_SLOW(fget_ref);
	}
	R[T1K_A(i)] = v;
	T1K_NEXT(1);
}
#endif

/* FPUT_x A B C: the field gets word slot A. */
#define T1K_DEF_FPUT(s) \
	T1K_OPDEF(fput_##s) \
	{ \
		uint32_t i = ins; \
		T1K_ST_##s((unsigned char *)R[T1K_B(i)] + T1K_C(i), W[T1K_A(i)]); \
		T1K_NEXT(1); \
	}

#ifdef T1K_OP_FPUT_REF
T1K_SLOWDEF(fput_ref)
{
	uint32_t i = ins;
	unsigned char *q = (unsigned char *)R[T1K_B(i)] + T1K_C(i);

	T1K_OVERWRITE(q);
	T1K_STORE_REF(q, R[T1K_A(i)]);
	T1K_NEXT(1);
}

T1K_OPDEF(fput_ref)
{
	uint32_t i = ins;
	unsigned char *q = (unsigned char *)R[T1K_B(i)] + T1K_C(i);

	if (T1K_UNLIKELY(T1K_MARKING(vm))) {
		T1K_SLOW(fput_ref);
	}
	T1K_CARD(q);
	T1K_STORE_REF(q, R[T1K_A(i)]);
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_FCLR
/* FCLR A B C: the field at offset B of the object in A, of class C. */
T1K_OPDEF(fclr)
{
	uint32_t i = ins;

	t1k_clear(vm, T1K_C(i), (unsigned char *)R[T1K_A(i)] + T1K_B(i));
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_FTEST
T1K_OPDEF(ftest)
{
	uint32_t i = ins;

	W[T1K_A(i)] = t1k_is_set((const unsigned char *)R[T1K_B(i)] + T1K_C(i));
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_EREF
T1K_OPDEF(eref)
{
	uint32_t i = ins;

	R[T1K_A(i)] = (unsigned char *)R[T1K_B(i)] + T1K_C(i);
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_EREFL
T1K_OPDEF(erefl)
{
	uint32_t i = ins;

	R[T1K_A(i)] = (unsigned char *)R[T1K_B(i)] + pc[1];
	T1K_NEXT(2);
}
#endif

#ifdef T1K_OP_COPY
/* COPY A B, size: the elements of the instance in B over those of A. */
T1K_OPDEF(copy)
{
	uint32_t i = ins;
	unsigned char *dst = (unsigned char *)R[T1K_A(i)], *src = (unsigned char *)R[T1K_B(i)];
	size_t size = pc[1];

#ifdef T1K_C4
	if (vm->marking) {
		t1k_c4_log_instance(vm, dst);
	}
	t1k_move_refs(vm, dst + sizeof(void *), src + sizeof(void *), size - sizeof(void *));
	t1k_cards(vm, dst, size);
	/* What it copied may be old addresses. */
	if (vm->relocating) {
		t1k_c4_heal_instance(vm, dst);
	}
#else
	memmove(dst + sizeof(void *), src + sizeof(void *), size - sizeof(void *));
	t1k_cards(vm, dst, size);
#endif
	T1K_NEXT(2);
}
#endif

/* ------------------------------------------------------------------ */
/* Embedded arrays: the object in B, the index in word slot C; then the
 * offset and the length, a word each */

static int t1k_xbounds(t1k_vm *vm, int64_t x, uint64_t n);

/* XGET_x A B C, off, n: word slot A gets the element. */
static int
t1k_xbounds(t1k_vm *vm, int64_t x, uint64_t n)
{
	return t1k_abort_index(vm, "index ", x, n);
}

#define T1K_DEF_XGET(l) \
	T1K_SLOWDEF(xget_##l) \
	{ \
		T1K_ERR(t1k_xbounds(vm, (int64_t)W[T1K_C(ins)], pc[2])); \
	} \
	T1K_OPDEF(xget_##l) \
	{ \
		uint32_t i = ins; \
		int64_t x = (int64_t)W[T1K_C(i)]; \
		if (T1K_UNLIKELY(!t1k_index_ok(x, pc[2]))) { \
			T1K_SLOW(xget_##l); \
		} \
		W[T1K_A(i)] = T1K_LD_##l((const unsigned char *)R[T1K_B(i)] + pc[1] + (size_t)x * T1K_SZ_##l); \
		T1K_NEXT(3); \
	}

/* XPUT_x A B C, off, n: the element gets word slot A. */
#define T1K_DEF_XPUT(s) \
	T1K_SLOWDEF(xput_##s) \
	{ \
		T1K_ERR(t1k_xbounds(vm, (int64_t)W[T1K_C(ins)], pc[2])); \
	} \
	T1K_OPDEF(xput_##s) \
	{ \
		uint32_t i = ins; \
		int64_t x = (int64_t)W[T1K_C(i)]; \
		if (T1K_UNLIKELY(!t1k_index_ok(x, pc[2]))) { \
			T1K_SLOW(xput_##s); \
		} \
		T1K_ST_##s((unsigned char *)R[T1K_B(i)] + pc[1] + (size_t)x * T1K_SW_##s, W[T1K_A(i)]); \
		T1K_NEXT(3); \
	}


#ifdef T1K_OP_XGET_REF
T1K_SLOWDEF(xget_ref)
{
	uint32_t i = ins;
	int64_t x = (int64_t)W[T1K_C(i)];
	void *v;

	if (T1K_UNLIKELY(!t1k_index_ok(x, pc[2]))) {
		T1K_ERR(t1k_xbounds(vm, x, pc[2]));
	}
	v = T1K_LOAD_REF((unsigned char *)R[T1K_B(i)] + pc[1] + (size_t)x * sizeof(void *));
	if (T1K_UNLIKELY(!v)) {
		T1K_ERR(t1k_abort_uninit(vm, 1, x));
	}
	R[T1K_A(i)] = v;
	T1K_NEXT(3);
}

T1K_OPDEF(xget_ref)
{
	uint32_t i = ins;
	int64_t x = (int64_t)W[T1K_C(i)];
	void *v;

	if (T1K_UNLIKELY(!t1k_index_ok(x, pc[2]) | (T1K_RELOCATING(vm) != 0))) {
		T1K_SLOW(xget_ref);
	}
	v = t1k_peek_ref((unsigned char *)R[T1K_B(i)] + pc[1] + (size_t)x * sizeof(void *));
	if (T1K_UNLIKELY(!v)) {
		T1K_SLOW(xget_ref);
	}
	R[T1K_A(i)] = v;
	T1K_NEXT(3);
}
#endif

#ifdef T1K_OP_XPUT_REF
T1K_SLOWDEF(xput_ref)
{
	uint32_t i = ins;
	int64_t x = (int64_t)W[T1K_C(i)];
	unsigned char *q;

	if (T1K_UNLIKELY(!t1k_index_ok(x, pc[2]))) {
		T1K_ERR(t1k_xbounds(vm, x, pc[2]));
	}
	q = (unsigned char *)R[T1K_B(i)] + pc[1] + (size_t)x * sizeof(void *);
	T1K_OVERWRITE(q);
	T1K_STORE_REF(q, R[T1K_A(i)]);
	T1K_NEXT(3);
}

T1K_OPDEF(xput_ref)
{
	uint32_t i = ins;
	int64_t x = (int64_t)W[T1K_C(i)];
	unsigned char *q;

	if (T1K_UNLIKELY(!t1k_index_ok(x, pc[2]) | (T1K_MARKING(vm) != 0))) {
		T1K_SLOW(xput_ref);
	}
	q = (unsigned char *)R[T1K_B(i)] + pc[1] + (size_t)x * sizeof(void *);
	T1K_CARD(q);
	T1K_STORE_REF(q, R[T1K_A(i)]);
	T1K_NEXT(3);
}
#endif

#ifdef T1K_OP_XCLR
/* XCLR A B C, off, n: the element of class C, of the object in A, index in B. */
T1K_OPDEF(xclr)
{
	uint32_t i = ins;
	int64_t x = (int64_t)W[T1K_B(i)];
	unsigned s = T1K_C(i);

	if (T1K_UNLIKELY(!t1k_index_ok(x, pc[2]))) {
		T1K_ERR(t1k_xbounds(vm, x, pc[2]));
	}
	t1k_clear(vm, s, (unsigned char *)R[T1K_A(i)] + pc[1] + (size_t)x * t1k_size(s));
	T1K_NEXT(3);
}
#endif

#ifdef T1K_OP_XTEST
/* XTEST A B C, off, n, class: whether the element is initialized. */
T1K_OPDEF(xtest)
{
	uint32_t i = ins;
	int64_t x = (int64_t)W[T1K_C(i)];
	unsigned s = pc[3] & 0xFF;

	if (T1K_UNLIKELY(!t1k_index_ok(x, pc[2]))) {
		T1K_ERR(t1k_xbounds(vm, x, pc[2]));
	}
	W[T1K_A(i)] = s != T1K_REF
	    || t1k_is_set((const unsigned char *)R[T1K_B(i)] + pc[1] + (size_t)x * sizeof(void *));
	T1K_NEXT(4);
}
#endif

#ifdef T1K_OP_XREF
/* XREF A B C, off, n, size: the embedded instance. */
T1K_OPDEF(xref)
{
	uint32_t i = ins;
	int64_t x = (int64_t)W[T1K_C(i)];

	if (T1K_UNLIKELY(!t1k_index_ok(x, pc[2]))) {
		T1K_ERR(t1k_xbounds(vm, x, pc[2]));
	}
	R[T1K_A(i)] = (unsigned char *)R[T1K_B(i)] + pc[1] + (size_t)x * pc[3];
	T1K_NEXT(4);
}
#endif

#ifdef T1K_OP_XVIEW
/* XVIEW A B, off, n: the array in A, a view of the elements of B. */
T1K_OPDEF(xview)
{
	uint32_t i = ins;
	t1k_array *arr = (t1k_array *)R[T1K_A(i)];

	T1K_OVERWRITE(&arr->data);
	T1K_STORE_REF(&arr->data, (unsigned char *)R[T1K_B(i)] + pc[1]);
	arr->len = (uintptr_t)pc[2];
	T1K_NEXT(3);
}
#endif

/* ------------------------------------------------------------------ */
/* Views: the array in B, the index in word slot C */

/* The elements of an array, or why not: null if it is uninitialized, or
 * the index is out of bounds, having stopped the program. */
static unsigned char *t1k_elems_fail(t1k_vm *vm, const t1k_array *arr, int64_t x);

#define T1K_ELEMS(arr, x, q) \
	do { \
		q = T1K_DATA(arr); \
		if (T1K_UNLIKELY(!q || !t1k_index_ok((x), (arr)->len))) { \
			T1K_ERR((t1k_elems_fail(vm, (arr), (x)), T1K_ERROR)); \
		} \
	} while (0)

static unsigned char *
t1k_elems_fail(t1k_vm *vm, const t1k_array *arr, int64_t x)
{
	if (!T1K_DATA(arr)) {
		t1k_abort(vm, T1K_ERR_UNINIT, "access to an uninitialized array");
	} else {
		t1k_abort_index(vm, "array index ", x, arr->len);
	}
	return 0;
}

/*
 * The fast path's elements: q, the array's elements as they are in memory,
 * if it is initialized, x is in bounds and no load must go through the
 * barrier; else the instruction goes to its slow path (T1K_ELEMS).
 */
#define T1K_ELEMS_FAST(name, arr, x, q) \
	do { \
		q = (unsigned char *)t1k_peek_ref(&(arr)->data); \
		if (T1K_UNLIKELY((q == 0) | !t1k_index_ok((x), (arr)->len) | (T1K_RELOCATING(vm) != 0))) { \
			T1K_SLOW(name); \
		} \
	} while (0)

/* AGET_x A B C: word slot A gets the element. */
#define T1K_DEF_AGET(l) \
	T1K_SLOWDEF(aget_##l) \
	{ \
		uint32_t i = ins; \
		const t1k_array *arr = (const t1k_array *)R[T1K_B(i)]; \
		int64_t x = (int64_t)W[T1K_C(i)]; \
		unsigned char *q; \
		T1K_ELEMS(arr, x, q); \
		W[T1K_A(i)] = T1K_LD_##l(q + (size_t)x * T1K_SZ_##l); \
		T1K_NEXT(1); \
	} \
	T1K_OPDEF(aget_##l) \
	{ \
		uint32_t i = ins; \
		const t1k_array *arr = (const t1k_array *)R[T1K_B(i)]; \
		int64_t x = (int64_t)W[T1K_C(i)]; \
		unsigned char *q; \
		T1K_ELEMS_FAST(aget_##l, arr, x, q); \
		W[T1K_A(i)] = T1K_LD_##l(q + (size_t)x * T1K_SZ_##l); \
		T1K_NEXT(1); \
	}

/* APUT_x A B C: the element gets word slot A. */
#define T1K_DEF_APUT(s) \
	T1K_SLOWDEF(aput_##s) \
	{ \
		uint32_t i = ins; \
		const t1k_array *arr = (const t1k_array *)R[T1K_B(i)]; \
		int64_t x = (int64_t)W[T1K_C(i)]; \
		unsigned char *q; \
		T1K_ELEMS(arr, x, q); \
		T1K_ST_##s(q + (size_t)x * T1K_SW_##s, W[T1K_A(i)]); \
		T1K_NEXT(1); \
	} \
	T1K_OPDEF(aput_##s) \
	{ \
		uint32_t i = ins; \
		const t1k_array *arr = (const t1k_array *)R[T1K_B(i)]; \
		int64_t x = (int64_t)W[T1K_C(i)]; \
		unsigned char *q; \
		T1K_ELEMS_FAST(aput_##s, arr, x, q); \
		T1K_ST_##s(q + (size_t)x * T1K_SW_##s, W[T1K_A(i)]); \
		T1K_NEXT(1); \
	}

#ifdef T1K_OP_AGET_REF
T1K_SLOWDEF(aget_ref)
{
	uint32_t i = ins;
	const t1k_array *arr = (const t1k_array *)R[T1K_B(i)];
	int64_t x = (int64_t)W[T1K_C(i)];
	unsigned char *q;
	void *v;

	T1K_ELEMS(arr, x, q);
	v = T1K_LOAD_REF(q + (size_t)x * sizeof(void *));
	if (T1K_UNLIKELY(!v)) {
		T1K_ERR(t1k_abort(vm, T1K_ERR_UNINIT, "reading uninitialized array element"));
	}
	R[T1K_A(i)] = v;
	T1K_NEXT(1);
}

T1K_OPDEF(aget_ref)
{
	uint32_t i = ins;
	const t1k_array *arr = (const t1k_array *)R[T1K_B(i)];
	int64_t x = (int64_t)W[T1K_C(i)];
	unsigned char *q;
	void *v;

	T1K_ELEMS_FAST(aget_ref, arr, x, q);
	v = t1k_peek_ref(q + (size_t)x * sizeof(void *));
	if (T1K_UNLIKELY(!v)) {
		T1K_SLOW(aget_ref);
	}
	R[T1K_A(i)] = v;
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_APUT_REF
T1K_SLOWDEF(aput_ref)
{
	uint32_t i = ins;
	const t1k_array *arr = (const t1k_array *)R[T1K_B(i)];
	int64_t x = (int64_t)W[T1K_C(i)];
	unsigned char *q;

	T1K_ELEMS(arr, x, q);
	q += (size_t)x * sizeof(void *);
	T1K_OVERWRITE(q);
	T1K_STORE_REF(q, R[T1K_A(i)]);
	T1K_NEXT(1);
}

T1K_OPDEF(aput_ref)
{
	uint32_t i = ins;
	const t1k_array *arr = (const t1k_array *)R[T1K_B(i)];
	int64_t x = (int64_t)W[T1K_C(i)];
	unsigned char *q;

	T1K_ELEMS_FAST(aput_ref, arr, x, q);
	if (T1K_UNLIKELY(T1K_MARKING(vm))) {
		T1K_SLOW(aput_ref);
	}
	q += (size_t)x * sizeof(void *);
	T1K_CARD(q);
	T1K_STORE_REF(q, R[T1K_A(i)]);
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_ACLR
/* ACLR A B C: the element of class C, of the array in A, index in B. */
T1K_OPDEF(aclr)
{
	uint32_t i = ins;
	const t1k_array *arr = (const t1k_array *)R[T1K_A(i)];
	int64_t x = (int64_t)W[T1K_B(i)];
	unsigned s = T1K_C(i);
	unsigned char *q;

	T1K_ELEMS(arr, x, q);
	t1k_clear(vm, s, q + (size_t)x * t1k_size(s));
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_ATEST
/* ATEST A B C, class: whether the element is initialized. */
T1K_OPDEF(atest)
{
	uint32_t i = ins;
	const t1k_array *arr = (const t1k_array *)R[T1K_B(i)];
	int64_t x = (int64_t)W[T1K_C(i)];
	unsigned s = pc[1] & 0xFF;
	unsigned char *q;

	T1K_ELEMS(arr, x, q);
	W[T1K_A(i)] = s != T1K_REF || t1k_is_set(q + (size_t)x * sizeof(void *));
	T1K_NEXT(2);
}
#endif

#ifdef T1K_OP_AREF
/* AREF A B C, size: the instance of the element. */
T1K_OPDEF(aref)
{
	uint32_t i = ins;
	const t1k_array *arr = (const t1k_array *)R[T1K_B(i)];
	int64_t x = (int64_t)W[T1K_C(i)];
	unsigned char *q;

	T1K_ELEMS(arr, x, q);
	R[T1K_A(i)] = q + (size_t)x * pc[1];
	T1K_NEXT(2);
}
#endif

#ifdef T1K_OP_ALEN
T1K_SLOWDEF(alen)
{
	uint32_t i = ins;
	const t1k_array *arr = (const t1k_array *)R[T1K_B(i)];

	if (T1K_UNLIKELY(!T1K_DATA(arr))) {
		T1K_ERR(t1k_abort(vm, T1K_ERR_UNINIT, "access to an uninitialized array"));
	}
	W[T1K_A(i)] = (uint64_t)arr->len;
	T1K_NEXT(1);
}

T1K_OPDEF(alen)
{
	uint32_t i = ins;
	const t1k_array *arr = (const t1k_array *)R[T1K_B(i)];

	if (T1K_UNLIKELY((t1k_peek_ref(&arr->data) == 0) | (T1K_RELOCATING(vm) != 0))) {
		T1K_SLOW(alen);
	}
	W[T1K_A(i)] = (uint64_t)arr->len;
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_AINIT
T1K_SLOWDEF(ainit)
{
	uint32_t i = ins;

	W[T1K_A(i)] = T1K_DATA((t1k_array *)R[T1K_B(i)]) != 0;
	T1K_NEXT(1);
}

T1K_OPDEF(ainit)
{
	uint32_t i = ins;

	if (T1K_UNLIKELY(T1K_RELOCATING(vm))) {
		T1K_SLOW(ainit);
	}
	W[T1K_A(i)] = t1k_peek_ref(&((t1k_array *)R[T1K_B(i)])->data) != 0;
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_ASUB
/* ASUB A B C, len, size: the array in A, a view of len elements of the
 * array in B from the index in C. */
T1K_OPDEF(asub)
{
	uint32_t i = ins;
	t1k_array *arr = (t1k_array *)R[T1K_A(i)];
	const t1k_array *src = (const t1k_array *)R[T1K_B(i)];
	int64_t x = (int64_t)W[T1K_C(i)], y = (int64_t)W[pc[1] & 0xFF];
	unsigned char *q = T1K_DATA(src);

	if (!q) {
		T1K_ERR(t1k_abort(vm, T1K_ERR_UNINIT, "access to an uninitialized array"));
	}
	if (x < 0 || y < 0 || (uint64_t)x > src->len || (uint64_t)y > src->len - (uint64_t)x) {
		t1k_msg m = { { 0 }, 0 };

		t1k_say(&m, "sub-array (");
		t1k_say_num(&m, T1K_I64, x);
		t1k_say(&m, ", ");
		t1k_say_num(&m, T1K_I64, y);
		t1k_say(&m, ") does not fit in length ");
		t1k_say_num(&m, T1K_U64, (int64_t)src->len);
		T1K_ERR(t1k_abort_msg(vm, T1K_ERR_BOUNDS, &m));
	}
	T1K_OVERWRITE(&arr->data);
	T1K_STORE_REF(&arr->data, q + (size_t)x * pc[2]);
	arr->len = (uintptr_t)y;
	T1K_NEXT(3);
}
#endif

#ifdef T1K_OP_ACOPY
/* ACOPY A B, size: the first elements of the array in B over those of A. */
T1K_OPDEF(acopy)
{
	uint32_t i = ins;
	const t1k_array *arr = (const t1k_array *)R[T1K_A(i)];
	const t1k_array *src = (const t1k_array *)R[T1K_B(i)];
	size_t size = pc[1];
	unsigned char *q = T1K_DATA(arr);
	size_t n;

	if (!T1K_DATA(src) || !q) {
		T1K_ERR(t1k_abort(vm, T1K_ERR_UNINIT, "access to an uninitialized array"));
	}
	n = src->len < arr->len ? src->len : arr->len;
#ifdef T1K_C4
	if (arr->hdr->eflags & (T1K_ELEM_REFS | T1K_ELEM_INSTANCES)) {
		if (vm->marking) {
			t1k_c4_log_elems(vm, arr->hdr, q, n);
		}
		t1k_move_refs(vm, q, T1K_DATA(src), n * size);
		t1k_cards(vm, q, n * size);
		/* What it copied may be old addresses. */
		if (vm->relocating) {
			t1k_c4_heal_elems(vm, arr->hdr, q, n);
		}
		T1K_NEXT(2);
	}
#endif
	memmove(q, T1K_DATA(src), n * size);
	if (arr->hdr->eflags & (T1K_ELEM_REFS | T1K_ELEM_INSTANCES)) {
		t1k_cards(vm, q, n * size);
	}
	T1K_NEXT(2);
}
#endif

/* ------------------------------------------------------------------ */
/* Allocation: the registers saved first, as a collector may look */

#if defined T1K_OP_NEW || defined T1K_OP_NEWK
/* What new says of an arena, which only a local instance is; the
 * analysis refuses new-in of one. */
#define T1K_ARENA_LOCAL "an arena is only a local instance (local NAME && (N arena) end)"

/* A new instance of type d into slot a, or the program stops. */
static int
t1k_new_instance(t1k_vm *vm, void **R, unsigned a, const t1k_type *d)
{
	unsigned char *q;

	if (d->kind == T1K_KIND_ARENA) {
		return t1k_abort(vm, T1K_ERR_ARENA, T1K_ARENA_LOCAL);
	}
	q = (unsigned char *)t1k_alloc(vm, d, 1, d->size, 0);
	if (!q) {
		return t1k_abort_alloc(vm);
	}
	t1k_init_obj(q, d);
	R[a] = q;
	return T1K_RUNNING;
}
#endif

#ifdef T1K_OP_NEW
T1K_OPDEF(new)
{
	uint32_t i = ins;

	T1K_SAVE();
	if (t1k_new_instance(vm, R, T1K_A(i), (const t1k_type *)R[T1K_B(i)]) != T1K_RUNNING) {
		return T1K_ERROR;
	}
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_NEWK
T1K_OPDEF(newk)
{
	uint32_t i = ins;

	T1K_SAVE();
	if (t1k_new_instance(vm, R, T1K_A(i), (const t1k_type *)t1k_consts[T1K_D(i)]) != T1K_RUNNING) {
		return T1K_ERROR;
	}
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_AMAKE
/* AMAKE A B: the array in A gets the elements, as many as word slot B says. */
static int
t1k_amake(t1k_vm *vm, void **R, unsigned a, int64_t x)
{
	t1k_array *arr = (t1k_array *)R[a];
	const t1k_type *d = arr->hdr;
	unsigned char *q;
	uint32_t k;

	if (x < 0) {
		return t1k_abort_num(vm, T1K_ERR_LENGTH, "cannot make an array of negative length ", T1K_I64, x, "");
	}
	if ((uint64_t)x >= ((uint64_t)1 << 29) / (d->esize ? d->esize : 1)) {
		return t1k_abort_alloc(vm);
	}
	q = (unsigned char *)t1k_alloc(vm, d, (uint32_t)x, (size_t)x * d->esize, 1);
	if (!q) {
		return t1k_abort_alloc(vm);
	}
	if (d->eflags & T1K_ELEM_INSTANCES) {
		for (k = 0; k < (uint32_t)x; k++) {
			t1k_init_obj(q + (size_t)k * d->esize, d->elem);
		}
	}
	/* The allocation may have moved it. */
	arr = (t1k_array *)R[a];
	T1K_OVERWRITE(&arr->data);
	T1K_STORE_REF(&arr->data, q);
	arr->len = (uintptr_t)x;
	return T1K_RUNNING;
}

T1K_OPDEF(amake)
{
	uint32_t i = ins;

	T1K_SAVE();
	if (t1k_amake(vm, R, T1K_A(i), (int64_t)W[T1K_B(i)]) != T1K_RUNNING) {
		return T1K_ERROR;
	}
	T1K_NEXT(1);
}
#endif

#if defined T1K_OP_NEWIN || defined T1K_OP_MAKEIN
#define T1K_ARENA_FULL(ar) \
	t1k_abort_num(vm, T1K_ERR_ARENA, "arena of ", T1K_I64, \
	    (int64_t)((*(const t1k_type *const *)(const void *)(ar))->size - T1K_ARENA_DATA), \
	    " bytes exhausted")
#endif

#ifdef T1K_OP_NEWIN
/* NEWIN A B C: a new instance of the type in B, in the arena in C. */
T1K_OPDEF(newin)
{
	uint32_t i = ins;
	const t1k_type *d = (const t1k_type *)R[T1K_B(i)];
	unsigned char *ar = (unsigned char *)R[T1K_C(i)];
	unsigned char *q = (unsigned char *)t1k_arena_alloc(ar, d, 1, d->size, 0);

	if (!q) {
		T1K_ERR(T1K_ARENA_FULL(ar));
	}
	t1k_init_obj(q, d);
	R[T1K_A(i)] = q;
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_MAKEIN
/* MAKEIN A B C: the array in A gets elements in the arena in C, as many
 * as word slot B says. */
T1K_OPDEF(makein)
{
	uint32_t i = ins;
	t1k_array *arr = (t1k_array *)R[T1K_A(i)];
	const t1k_type *d = arr->hdr;
	unsigned char *ar = (unsigned char *)R[T1K_C(i)];
	int64_t x = (int64_t)W[T1K_B(i)];
	unsigned char *q;
	uint32_t k;

	if (x < 0) {
		T1K_ERR(t1k_abort_num(vm, T1K_ERR_LENGTH, "cannot make an array of negative length ", T1K_I64, x, ""));
	}
	if ((uint64_t)x > (uint64_t)UINT32_MAX / (d->esize ? d->esize : 1)) {
		T1K_ERR(T1K_ARENA_FULL(ar));
	}
	q = (unsigned char *)t1k_arena_alloc(ar, d, (uint32_t)x, (uint64_t)x * d->esize, 1);
	if (!q) {
		T1K_ERR(T1K_ARENA_FULL(ar));
	}
	if (d->eflags & T1K_ELEM_INSTANCES) {
		for (k = 0; k < (uint32_t)x; k++) {
			t1k_init_obj(q + (size_t)k * d->esize, d->elem);
		}
	}
	T1K_OVERWRITE(&arr->data);
	T1K_STORE_REF(&arr->data, q);
	arr->len = (uintptr_t)x;
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_SCAT
/* SCAT A B C: slot A gets a new string, B's then C's. */
static int
t1k_scat(t1k_vm *vm, void **R, uint32_t i)
{
	const t1k_array *arr = (const t1k_array *)R[T1K_B(i)];
	const t1k_array *src = (const t1k_array *)R[T1K_C(i)];
	t1k_array *s;

	if (!T1K_DATA(arr) || !T1K_DATA(src)) {
		return t1k_abort(vm, T1K_ERR_UNINIT, "access to an uninitialized array");
	}
	s = t1k_new_string(vm, (size_t)arr->len + (size_t)src->len);
	if (!s) {
		return t1k_abort_alloc(vm);
	}
	/* The pieces, read again: the allocation may have moved them. */
	arr = (const t1k_array *)R[T1K_B(i)];
	src = (const t1k_array *)R[T1K_C(i)];
	memcpy(T1K_DATA(s), T1K_DATA(arr), arr->len);
	memcpy((unsigned char *)T1K_DATA(s) + arr->len, T1K_DATA(src), src->len);
	R[T1K_A(i)] = s;
	return T1K_RUNNING;
}

T1K_OPDEF(scat)
{
	T1K_SAVE();
	if (t1k_scat(vm, R, ins) != T1K_RUNNING) {
		return T1K_ERROR;
	}
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_TOSTR
/* TOSTR A B C: slot A gets a new string, what print writes for slot B, of
 * class C. A reference stays in its slot while its bytes are copied. */
static int
t1k_tostr(t1k_vm *vm, void **R, uint64_t *W, uint32_t i)
{
	unsigned s = T1K_C(i);
	t1k_array *str;

	if (s == T1K_REF) {
		t1k_render_ref(vm, R[T1K_B(i)]);
	} else {
		vm->pend_len = t1k_fmt(vm->pbuf, s, (int64_t)W[T1K_B(i)]);
		vm->pend = vm->pbuf;
	}
	str = t1k_new_string(vm, vm->pend_len);
	if (str) {
		memcpy(T1K_DATA(str), vm->pend, vm->pend_len);
	}
	vm->pend_len = vm->pend2_len = 0;
	if (!str) {
		return t1k_abort_alloc(vm);
	}
	R[T1K_A(i)] = str;
	return T1K_RUNNING;
}

T1K_OPDEF(tostr)
{
	T1K_SAVE();
	if (t1k_tostr(vm, R, W, ins) != T1K_RUNNING) {
		return T1K_ERROR;
	}
	T1K_NEXT(1);
}
#endif

/* ------------------------------------------------------------------ */
/* std::int: word slots A, B, C; aborts on overflow and division by zero */

/*
 * The operations, each as a function that returns its result, or ok 0
 * having stopped the program: one of these for each opcode below. They
 * return what they make, rather than storing it through a pointer, so that
 * no instruction's function hands the address of its own variable on.
 */
typedef struct {
	int64_t v;
	int ok;
} t1k_ires;

static inline t1k_ires
t1k_ires_of(int64_t v, int ok)
{
	t1k_ires r;

	r.v = v;
	r.ok = ok;
	return r;
}

static inline t1k_ires
t1k_iop_add(t1k_vm *vm, int64_t x, int64_t y)
{
	int64_t z;
	uint64_t a, b;

	if (T1K_LIKELY(t1k_add64(x, y, &z) && t1k_int_ok(z))) {
		return t1k_ires_of(z, 1);
	}
	t1k_add128(x, y, &a, &b);
	t1k_abort_overflow(vm, a, b);
	return t1k_ires_of(0, 0);
}

static inline t1k_ires
t1k_iop_sub(t1k_vm *vm, int64_t x, int64_t y)
{
	int64_t z;
	uint64_t a, b;

	if (T1K_LIKELY(t1k_sub64(x, y, &z) && t1k_int_ok(z))) {
		return t1k_ires_of(z, 1);
	}
	t1k_sub128(x, y, &a, &b);
	t1k_abort_overflow(vm, a, b);
	return t1k_ires_of(0, 0);
}

static inline t1k_ires
t1k_iop_mul(t1k_vm *vm, int64_t x, int64_t y)
{
	int64_t z;
	uint64_t a, b;

	if (T1K_LIKELY(t1k_mul64(x, y, &z) && t1k_int_ok(z))) {
		return t1k_ires_of(z, 1);
	}
	t1k_mul128((uint64_t)x, (uint64_t)y, 1, &a, &b);
	t1k_abort_overflow(vm, a, b);
	return t1k_ires_of(0, 0);
}

/* The quotient, and the remainder in r, of std::int division. */
typedef struct {
	int64_t q, r;
	int ok;
} t1k_idm;

static inline t1k_idm
t1k_iop_divmod(t1k_vm *vm, int64_t x, int64_t y)
{
	t1k_idm d = { 0, 0, 0 };
	uint64_t a, b;

	if (T1K_UNLIKELY(y == 0)) {
		t1k_abort(vm, T1K_ERR_ARITH, "division by zero");
		return d;
	}
	if (T1K_UNLIKELY(y == -1)) {
		if (x == INT64_MIN || !t1k_int_ok(-x)) {
			t1k_sub128(0, x, &a, &b);
			t1k_abort_overflow(vm, a, b);
			return d;
		}
		d.q = -x;
		d.ok = 1;
		return d;
	}
	d.q = x / y;
	d.r = x % y;
	d.ok = 1;
	return d;
}

static inline t1k_ires
t1k_iop_div(t1k_vm *vm, int64_t x, int64_t y)
{
	t1k_idm d = t1k_iop_divmod(vm, x, y);

	return t1k_ires_of(d.q, d.ok);
}

static inline t1k_ires
t1k_iop_mod(t1k_vm *vm, int64_t x, int64_t y)
{
	t1k_idm d;

	/* The remainder of division by -1 is 0, whatever overflows. */
	if (y == -1) {
		return t1k_ires_of(0, 1);
	}
	d = t1k_iop_divmod(vm, x, y);
	return t1k_ires_of(d.r, d.ok);
}

/*
 * The fast paths of the operations: the result, ok if the operation can be
 * done and it fits std::int; where not, the instruction's slow path does
 * it again with t1k_iop_name, which stops the program and says why. Only
 * the slow paths call anything.
 */
static inline t1k_ires
t1k_ifast_add(int64_t x, int64_t y)
{
	int64_t z;
	int ok = t1k_add64(x, y, &z) && t1k_int_ok(z);

	return t1k_ires_of(z, ok);
}

static inline t1k_ires
t1k_ifast_sub(int64_t x, int64_t y)
{
	int64_t z;
	int ok = t1k_sub64(x, y, &z) && t1k_int_ok(z);

	return t1k_ires_of(z, ok);
}

static inline t1k_ires
t1k_ifast_mul(int64_t x, int64_t y)
{
	int64_t z;
	int ok = t1k_mul64(x, y, &z) && t1k_int_ok(z);

	return t1k_ires_of(z, ok);
}

static inline t1k_ires
t1k_ifast_div(int64_t x, int64_t y)
{
	return y == 0 || y == -1 ? t1k_ires_of(0, 0) : t1k_ires_of(x / y, 1);
}

static inline t1k_ires
t1k_ifast_mod(int64_t x, int64_t y)
{
	return y == 0 ? t1k_ires_of(0, 0) : y == -1 ? t1k_ires_of(0, 1) : t1k_ires_of(x % y, 1);
}

#define T1K_IOP_PURE(name, expr) \
	static inline t1k_ires \
	t1k_iop_##name(t1k_vm *vm, int64_t x, int64_t y) \
	{ \
		(void)vm; \
		return t1k_ires_of((expr), 1); \
	} \
	static inline t1k_ires \
	t1k_ifast_##name(int64_t x, int64_t y) \
	{ \
		return t1k_ires_of((expr), 1); \
	}
T1K_IOP_PURE(and, t1k_int_bits((uint64_t)x & (uint64_t)y))
T1K_IOP_PURE(or, t1k_int_bits((uint64_t)x | (uint64_t)y))
T1K_IOP_PURE(xor, t1k_int_bits((uint64_t)x ^ (uint64_t)y))
T1K_IOP_PURE(eqv, t1k_int_bits(~((uint64_t)x ^ (uint64_t)y)))
T1K_IOP_PURE(min, x < y ? x : y)
T1K_IOP_PURE(max, x > y ? x : y)

/* IOP A B C: word slot A gets B op C. */
#define T1K_DEF_IBIN(op) \
	T1K_SLOWDEF(i##op) \
	{ \
		uint32_t i = ins; \
		t1k_ires z = t1k_iop_##op(vm, (int64_t)W[T1K_B(i)], (int64_t)W[T1K_C(i)]); \
		if (T1K_UNLIKELY(!z.ok)) { \
			T1K_ERR(T1K_ERROR); \
		} \
		W[T1K_A(i)] = (uint64_t)z.v; \
		T1K_NEXT(1); \
	} \
	T1K_OPDEF(i##op) \
	{ \
		uint32_t i = ins; \
		t1k_ires z = t1k_ifast_##op((int64_t)W[T1K_B(i)], (int64_t)W[T1K_C(i)]); \
		if (T1K_UNLIKELY(!z.ok)) { \
			T1K_SLOW(i##op); \
		} \
		W[T1K_A(i)] = (uint64_t)z.v; \
		T1K_NEXT(1); \
	}

/* IOPI A B C: word slot A gets B op the signed byte C. */
#define T1K_DEF_IBINI(op) \
	T1K_SLOWDEF(i##op##i) \
	{ \
		uint32_t i = ins; \
		t1k_ires z = t1k_iop_##op(vm, (int64_t)W[T1K_B(i)], T1K_SC(i)); \
		if (T1K_UNLIKELY(!z.ok)) { \
			T1K_ERR(T1K_ERROR); \
		} \
		W[T1K_A(i)] = (uint64_t)z.v; \
		T1K_NEXT(1); \
	} \
	T1K_OPDEF(i##op##i) \
	{ \
		uint32_t i = ins; \
		t1k_ires z = t1k_ifast_##op((int64_t)W[T1K_B(i)], T1K_SC(i)); \
		if (T1K_UNLIKELY(!z.ok)) { \
			T1K_SLOW(i##op##i); \
		} \
		W[T1K_A(i)] = (uint64_t)z.v; \
		T1K_NEXT(1); \
	}

static inline t1k_ires
t1k_iun_neg(t1k_vm *vm, int64_t x)
{
	return t1k_iop_sub(vm, 0, x);
}

static inline t1k_ires
t1k_iun_inc(t1k_vm *vm, int64_t x)
{
	return t1k_iop_add(vm, x, 1);
}

static inline t1k_ires
t1k_iun_dec(t1k_vm *vm, int64_t x)
{
	return t1k_iop_sub(vm, x, 1);
}

static inline t1k_ires
t1k_iun_not(t1k_vm *vm, int64_t x)
{
	(void)vm;
	return t1k_ires_of(t1k_int_bits(~(uint64_t)x), 1);
}

#define t1k_ufast_neg(x) t1k_ifast_sub(0, (x))
#define t1k_ufast_inc(x) t1k_ifast_add((x), 1)
#define t1k_ufast_dec(x) t1k_ifast_sub((x), 1)
#define t1k_ufast_not(x) t1k_ires_of(t1k_int_bits(~(uint64_t)(x)), 1)
#define T1K_DEF_IUN(op) \
	T1K_SLOWDEF(i##op) \
	{ \
		uint32_t i = ins; \
		t1k_ires z = t1k_iun_##op(vm, (int64_t)W[T1K_B(i)]); \
		if (T1K_UNLIKELY(!z.ok)) { \
			T1K_ERR(T1K_ERROR); \
		} \
		W[T1K_A(i)] = (uint64_t)z.v; \
		T1K_NEXT(1); \
	} \
	T1K_OPDEF(i##op) \
	{ \
		uint32_t i = ins; \
		t1k_ires z = t1k_ufast_##op((int64_t)W[T1K_B(i)]); \
		if (T1K_UNLIKELY(!z.ok)) { \
			T1K_SLOW(i##op); \
		} \
		W[T1K_A(i)] = (uint64_t)z.v; \
		T1K_NEXT(1); \
	}

/* Comparisons of std::int, signed words: the bool in word slot A. */
#define T1K_CMP_lt(x, y) ((x) < (y))
#define T1K_CMP_le(x, y) ((x) <= (y))
#define T1K_CMP_gt(x, y) ((x) > (y))
#define T1K_CMP_ge(x, y) ((x) >= (y))

#define T1K_DEF_ICMP(op) \
	T1K_OPDEF(i##op) \
	{ \
		uint32_t i = ins; \
		W[T1K_A(i)] = T1K_CMP_##op((int64_t)W[T1K_B(i)], (int64_t)W[T1K_C(i)]); \
		T1K_NEXT(1); \
	}

#define T1K_DEF_ICMPI(op) \
	T1K_OPDEF(i##op##i) \
	{ \
		uint32_t i = ins; \
		W[T1K_A(i)] = T1K_CMP_##op((int64_t)W[T1K_B(i)], T1K_SC(i)); \
		T1K_NEXT(1); \
	}

static t1k_ires
t1k_ishift(t1k_vm *vm, unsigned k, int64_t x, int64_t y)
{
	uint64_t a, b;

	if (y < 0) {
		t1k_abort(vm, T1K_ERR_ARITH, "negative shift count");
		return t1k_ires_of(0, 0);
	}
	if (k != 0) {
		return t1k_ires_of(y >= T1K_INT_BITS ? (x < 0 ? -1 : 0) : t1k_asr(x, (unsigned)y), 1);
	}
	if (x == 0) {
		return t1k_ires_of(0, 1);
	}
	if (y >= T1K_INT_BITS) {
		t1k_abort(vm, T1K_ERR_ARITH, "std::int overflow (shift)");
		return t1k_ires_of(0, 0);
	}
	if (x > T1K_INT_MAX / (int64_t)(((uint64_t)1) << y) || x < T1K_INT_MIN / (int64_t)(((uint64_t)1) << y)) {
		/* x times 2^y, in 128 bits; y is below 64. */
		b = (uint64_t)x << y;
		a = ((x < 0 ? UINT64_MAX : 0) << y) | (y ? (uint64_t)x >> (64 - y) : 0);
		t1k_abort_overflow(vm, a, b);
		return t1k_ires_of(0, 0);
	}
	return t1k_ires_of(x * (int64_t)(((uint64_t)1) << y), 1);
}

#define T1K_SHIFT_shl 0
#define T1K_SHIFT_shr 1
#define T1K_SHIFT_rotl 2
#define T1K_SHIFT_rotr 3

/* The fast path of a shift: a count from 0 to the width less 2, which
 * 2^count fits, a left shift that does not overflow. */
static inline t1k_ires
t1k_ifast_shift(unsigned k, int64_t x, int64_t y)
{
	int64_t z;
	int ok;

	if (y < 0 || y >= T1K_INT_BITS - 1) {
		return t1k_ires_of(0, 0);
	}
	if (k != 0) {
		return t1k_ires_of(t1k_asr(x, (unsigned)y), 1);
	}
	ok = t1k_mul64(x, (int64_t)((uint64_t)1 << y), &z) && t1k_int_ok(z);
	return t1k_ires_of(z, ok);
}
#define T1K_DEF_ISHIFT(op) \
	T1K_SLOWDEF(i##op) \
	{ \
		uint32_t i = ins; \
		t1k_ires z = t1k_ishift(vm, T1K_SHIFT_##op, (int64_t)W[T1K_B(i)], (int64_t)W[T1K_C(i)]); \
		if (!z.ok) { \
			T1K_ERR(T1K_ERROR); \
		} \
		W[T1K_A(i)] = (uint64_t)z.v; \
		T1K_NEXT(1); \
	} \
	T1K_OPDEF(i##op) \
	{ \
		uint32_t i = ins; \
		t1k_ires z = t1k_ifast_shift(T1K_SHIFT_##op, (int64_t)W[T1K_B(i)], (int64_t)W[T1K_C(i)]); \
		if (T1K_UNLIKELY(!z.ok)) { \
			T1K_SLOW(i##op); \
		} \
		W[T1K_A(i)] = (uint64_t)z.v; \
		T1K_NEXT(1); \
	}

#ifdef T1K_OP_IDIVMOD
/* IDIVMOD A B C: word slots A and A + 1 get the quotient and remainder. */
T1K_OPDEF(idivmod)
{
	uint32_t i = ins;
	t1k_idm d = t1k_iop_divmod(vm, (int64_t)W[T1K_B(i)], (int64_t)W[T1K_C(i)]);

	if (!d.ok) {
		T1K_ERR(T1K_ERROR);
	}
	W[T1K_A(i)] = (uint64_t)d.q;
	W[T1K_A(i) + 1] = (uint64_t)d.r;
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_IDIVP
/* IDIVP A B C: word slot A gets B divided by 2^C, rounded towards zero as
 * std::int division is: a shift, of B plus 2^C - 1 if B is negative. */
T1K_OPDEF(idivp)
{
	uint32_t i = ins;
	int64_t x = (int64_t)W[T1K_B(i)];
	unsigned k = T1K_C(i);
	int64_t bias = (int64_t)((uint64_t)(x >> 63) & (((uint64_t)1 << k) - 1));

	W[T1K_A(i)] = (uint64_t)((x + bias) >> k);
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_IMODP
/* IMODP A B C: word slot A gets the remainder of B divided by 2^C, of the
 * sign of B as std::int's is. */
T1K_OPDEF(imodp)
{
	uint32_t i = ins;
	int64_t x = (int64_t)W[T1K_B(i)];
	unsigned k = T1K_C(i);
	uint64_t m = ((uint64_t)1 << k) - 1;
	int64_t bias = (int64_t)((uint64_t)(x >> 63) & m);

	W[T1K_A(i)] = (uint64_t)((int64_t)((uint64_t)(x + bias) & m) - bias);
	T1K_NEXT(1);
}
#endif

/* ------------------------------------------------------------------ */
/* Modular words: word slots A, B, C, of the kind in the opcode's name */

/* A 64-bit result, wrapped to a kind and extended, as slots hold it. */
#define T1K_WRAP_u8(v) ((uint64_t)(uint8_t)(v))
#define T1K_WRAP_u16(v) ((uint64_t)(uint16_t)(v))
#define T1K_WRAP_u32(v) ((uint64_t)(uint32_t)(v))
#define T1K_WRAP_u64(v) ((uint64_t)(v))
#define T1K_WRAP_i8(v) ((uint64_t)(int64_t)(int8_t)(uint8_t)(v))
#define T1K_WRAP_i16(v) ((uint64_t)(int64_t)(int16_t)(uint16_t)(v))
#define T1K_WRAP_i32(v) ((uint64_t)(int64_t)(int32_t)(uint32_t)(v))
#define T1K_WRAP_i64(v) ((uint64_t)(v))
#define T1K_SIGNED_u8 0
#define T1K_SIGNED_u16 0
#define T1K_SIGNED_u32 0
#define T1K_SIGNED_u64 0
#define T1K_SIGNED_i8 1
#define T1K_SIGNED_i16 1
#define T1K_SIGNED_i32 1
#define T1K_SIGNED_i64 1
#define T1K_WIDTH_u8 8
#define T1K_WIDTH_u16 16
#define T1K_WIDTH_u32 32
#define T1K_WIDTH_u64 64
#define T1K_WIDTH_i8 8
#define T1K_WIDTH_i16 16
#define T1K_WIDTH_i32 32
#define T1K_WIDTH_i64 64

/* Each operation, on a and b to c, for kind k. */
#define T1K_WOP_add(k) c = a + b
#define T1K_WOP_sub(k) c = a - b
#define T1K_WOP_mul(k) c = a * b
#define T1K_WOP_and(k) c = a & b
#define T1K_WOP_or(k) c = a | b
#define T1K_WOP_xor(k) c = a ^ b
#define T1K_WOP_eqv(k) c = ~(a ^ b)
#define T1K_WOP_min(k) \
	c = (T1K_SIGNED_##k ? (int64_t)a < (int64_t)b : a < b) ? a : b
#define T1K_WOP_max(k) \
	c = (T1K_SIGNED_##k ? (int64_t)a > (int64_t)b : a > b) ? a : b
#define T1K_WOP_div(k) \
	do { \
		if (T1K_UNLIKELY(!b)) { \
			T1K_ERR(t1k_abort(vm, T1K_ERR_ARITH, "division by zero")); \
		} \
		c = !T1K_SIGNED_##k ? a / b : (int64_t)b == -1 ? (uint64_t)0 - a \
		    : (uint64_t)((int64_t)a / (int64_t)b); \
	} while (0)
#define T1K_WOP_mod(k) \
	do { \
		if (T1K_UNLIKELY(!b)) { \
			T1K_ERR(t1k_abort(vm, T1K_ERR_ARITH, "division by zero")); \
		} \
		c = !T1K_SIGNED_##k ? a % b : (int64_t)b == -1 ? 0 \
		    : (uint64_t)((int64_t)a % (int64_t)b); \
	} while (0)

#define T1K_DEF_WBIN(op, k) \
	T1K_OPDEF(w##op##_##k) \
	{ \
		uint32_t i = ins; \
		uint64_t a = W[T1K_B(i)], b = W[T1K_C(i)], c; \
		T1K_WOP_##op(k); \
		W[T1K_A(i)] = T1K_WRAP_##k(c); \
		T1K_NEXT(1); \
	}

#define T1K_WUN_neg(a) ((uint64_t)0 - (a))
#define T1K_WUN_inc(a) ((a) + 1)
#define T1K_WUN_dec(a) ((a) - 1)
#define T1K_WUN_not(a) (~(a))

#define T1K_DEF_WUN(op, k) \
	T1K_OPDEF(w##op##_##k) \
	{ \
		uint32_t i = ins; \
		W[T1K_A(i)] = T1K_WRAP_##k(T1K_WUN_##op(W[T1K_B(i)])); \
		T1K_NEXT(1); \
	}

#define T1K_DEF_WCMP(op, k) \
	T1K_OPDEF(w##op##_##k) \
	{ \
		uint32_t i = ins; \
		uint64_t a = W[T1K_B(i)], b = W[T1K_C(i)]; \
		W[T1K_A(i)] = T1K_SIGNED_##k ? T1K_CMP_##op((int64_t)a, (int64_t)b) : T1K_CMP_##op(a, b); \
		T1K_NEXT(1); \
	}

/* A shift or rotation of a value of width w, signed or not, by y: the
 * result, wrapped by the caller, or ok 0 having stopped the program. */
typedef struct {
	uint64_t v;
	int ok;
} t1k_wres;

static t1k_wres
t1k_wshift(t1k_vm *vm, unsigned k, unsigned w, int sgn, uint64_t a, int64_t y)
{
	uint64_t m = w == 64 ? ~(uint64_t)0 : (((uint64_t)1) << w) - 1;
	t1k_wres c = { 0, 1 };

	if (k >= 2) {
		unsigned r = (unsigned)(((y % (int64_t)w) + w) % w);

		if (k == 3) {
			r = (w - r) % w;
		}
		a &= m;
		c.v = r == 0 ? a : (a << r) | (a >> (w - r));
	} else if (y < 0) {
		t1k_abort(vm, T1K_ERR_ARITH, "negative shift count");
		c.ok = 0;
	} else if (k == 0) {
		c.v = y >= (int64_t)w ? 0 : a << y;
	} else if (sgn) {
		c.v = (uint64_t)(y >= (int64_t)w ? ((int64_t)a < 0 ? -1 : 0) : t1k_asr((int64_t)a, (unsigned)y));
	} else {
		c.v = y >= (int64_t)w ? 0 : (a & m) >> y;
	}
	return c;
}

#define T1K_DEF_WSHIFT(op, k) \
	T1K_OPDEF(w##op##_##k) \
	{ \
		uint32_t i = ins; \
		t1k_wres c = t1k_wshift(vm, T1K_SHIFT_##op, T1K_WIDTH_##k, T1K_SIGNED_##k, W[T1K_B(i)], \
		    (int64_t)W[T1K_C(i)]); \
		if (!c.ok) { \
			T1K_ERR(T1K_ERROR); \
		} \
		W[T1K_A(i)] = T1K_WRAP_##k(c.v); \
		T1K_NEXT(1); \
	}

#ifdef T1K_OP_WCOUNT
/* WCOUNT A B C: popcount, clz or ctz (C % 4) of B, of the kind C / 4. */
T1K_OPDEF(wcount)
{
	uint32_t i = ins;
	unsigned s = T1K_C(i) / 4, k = T1K_C(i) % 4, w = t1k_width(s), n = 0;
	uint64_t a = W[T1K_B(i)];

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
	W[T1K_A(i)] = n;
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_WDIVMOD
/* WDIVMOD A B C, kind: word slots A and A + 1 get the quotient and
 * remainder. */
T1K_OPDEF(wdivmod)
{
	uint32_t i = ins;
	unsigned s = pc[1] & 0xFF;
	int64_t x = (int64_t)W[T1K_B(i)], y = (int64_t)W[T1K_C(i)];
	uint64_t a, b;

	if (y == 0) {
		T1K_ERR(t1k_abort(vm, T1K_ERR_ARITH, "division by zero"));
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
	W[T1K_A(i)] = (uint64_t)t1k_norm(s, a);
	W[T1K_A(i) + 1] = (uint64_t)t1k_norm(s, b);
	T1K_NEXT(2);
}
#endif

#ifdef T1K_OP_MULX
/* MULX A B C, kind: the product, in the kind of twice the width. */
T1K_OPDEF(mulx)
{
	uint32_t i = ins;
	unsigned s = pc[1] & 0xFF;
	int64_t x = (int64_t)W[T1K_B(i)], y = (int64_t)W[T1K_C(i)];
	uint64_t c = t1k_signed(s) ? (uint64_t)(x * y) : (uint64_t)x * (uint64_t)y;

	/* The class of twice the width is the next one. */
	W[T1K_A(i)] = (uint64_t)t1k_norm(s + 1, c);
	T1K_NEXT(2);
}
#endif

#ifdef T1K_OP_MULHL
/* MULHL A B C, kind: word slots A and A + 1 get the product's halves. */
T1K_OPDEF(mulhl)
{
	uint32_t i = ins;
	unsigned s = pc[1] & 0xFF, k;
	int64_t x = (int64_t)W[T1K_B(i)], y = (int64_t)W[T1K_C(i)];

	W[T1K_A(i)] = (uint64_t)t1k_norm(s, t1k_mulh(s, x, y));
	/* The low half is unsigned: the class four below a signed one. */
	k = t1k_signed(s) ? s - 4 : s;
	W[T1K_A(i) + 1] = (uint64_t)t1k_norm(k, (uint64_t)x * (uint64_t)y);
	T1K_NEXT(2);
}
#endif

#ifdef T1K_OP_CONV
/* CONV A B C, class: B, of class C, as one of the class in the next word;
 * to std::int, aborts if out of range. */
T1K_OPDEF(conv)
{
	uint32_t i = ins;
	unsigned s = T1K_C(i), k = pc[1] & 0xFF;
	int64_t x = (int64_t)W[T1K_B(i)];

	if (k == T1K_INT && ((s == T1K_U64 && x < 0) || !t1k_int_ok(x))) {
		T1K_ERR(t1k_abort_num(vm, T1K_ERR_ARITH, "overflow in conversion of ", s, x, " to std::int"));
	}
	W[T1K_A(i)] = (uint64_t)t1k_norm(k, (uint64_t)x);
	T1K_NEXT(2);
}
#endif

/* ------------------------------------------------------------------ */
/* Equality and booleans: the bool in word slot A */

#ifdef T1K_OP_EQR
T1K_OPDEF(eqr)
{
	uint32_t i = ins;

	W[T1K_A(i)] = R[T1K_B(i)] == R[T1K_C(i)];
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_EQW
T1K_OPDEF(eqw)
{
	uint32_t i = ins;

	T1K_COV_CMP(W[T1K_B(i)], W[T1K_C(i)], 0);
	W[T1K_A(i)] = W[T1K_B(i)] == W[T1K_C(i)];
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_EQWI
T1K_OPDEF(eqwi)
{
	uint32_t i = ins;

	T1K_COV_CMP(W[T1K_B(i)], T1K_SC(i), 1);
	W[T1K_A(i)] = W[T1K_B(i)] == (uint64_t)T1K_SC(i);
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_BNOT
T1K_OPDEF(bnot)
{
	uint32_t i = ins;

	W[T1K_A(i)] = W[T1K_B(i)] ^ 1;
	T1K_NEXT(1);
}
#endif

#define T1K_BOP_and(a, b) ((a) & (b))
#define T1K_BOP_or(a, b) ((a) | (b))
#define T1K_BOP_xor(a, b) ((a) ^ (b))
#define T1K_BOP_eqv(a, b) (((a) ^ (b)) ^ 1)

#define T1K_DEF_BBIN(op) \
	T1K_OPDEF(b##op) \
	{ \
		uint32_t i = ins; \
		W[T1K_A(i)] = T1K_BOP_##op(W[T1K_B(i)], W[T1K_C(i)]); \
		T1K_NEXT(1); \
	}

/* ------------------------------------------------------------------ */
/* Control: displacements count words from the end of the instruction; a
 * backward one is a step */

#ifdef T1K_OP_JMP
T1K_OPDEF(jmp)
{
	int64_t d = T1K_SD(ins);

	if (d < 0) {
		T1K_POLL();
	}
	T1K_NEXT(1 + d);
}
#endif

#ifdef T1K_OP_JZ
T1K_OPDEF(jz)
{
	uint32_t i = ins;
	int64_t d = T1K_SD(i);

	if (d < 0) {
		T1K_POLL();
	}
	T1K_BRANCH(!W[T1K_A(i)], 1, d);
}
#endif

#ifdef T1K_OP_JNZ
T1K_OPDEF(jnz)
{
	uint32_t i = ins;
	int64_t d = T1K_SD(i);

	if (d < 0) {
		T1K_POLL();
	}
	T1K_BRANCH(W[T1K_A(i)], 1, d);
}
#endif

#ifdef T1K_OP_JMPL
T1K_OPDEF(jmpl)
{
	int64_t d = (int32_t)pc[1];

	if (d < 0) {
		T1K_POLL();
	}
	T1K_NEXT(2 + d);
}
#endif

#ifdef T1K_OP_JZL
T1K_OPDEF(jzl)
{
	int64_t d = (int32_t)pc[1];

	if (d < 0) {
		T1K_POLL();
	}
	T1K_BRANCH(!W[T1K_A(ins)], 2, d);
}
#endif

#ifdef T1K_OP_JNZL
T1K_OPDEF(jnzl)
{
	int64_t d = (int32_t)pc[1];

	if (d < 0) {
		T1K_POLL();
	}
	T1K_BRANCH(W[T1K_A(ins)], 2, d);
}
#endif

/* Compare and branch: slots A and B (word slots, or object slots for REQ
 * and RNE), or word slot A and the signed byte B; the displacement in the
 * next word. */
#define T1K_JC_eq(a, b) ((a) == (b))
#define T1K_JC_ne(a, b) ((a) != (b))
#define T1K_JC_lt(a, b) ((int64_t)(a) < (int64_t)(b))
#define T1K_JC_le(a, b) ((int64_t)(a) <= (int64_t)(b))
#define T1K_JC_gt(a, b) ((int64_t)(a) > (int64_t)(b))
#define T1K_JC_ge(a, b) ((int64_t)(a) >= (int64_t)(b))
#define T1K_JC_ltu(a, b) ((uint64_t)(a) < (uint64_t)(b))
#define T1K_JC_leu(a, b) ((uint64_t)(a) <= (uint64_t)(b))
#define T1K_JC_gtu(a, b) ((uint64_t)(a) > (uint64_t)(b))
#define T1K_JC_geu(a, b) ((uint64_t)(a) >= (uint64_t)(b))

#define T1K_DEF_JCMP(c) \
	T1K_OPDEF(j##c) \
	{ \
		uint32_t i = ins; \
		int64_t d = (int32_t)pc[1]; \
		if (d < 0) { \
			T1K_POLL(); \
		} \
		T1K_COV_CMP(W[T1K_A(i)], W[T1K_B(i)], 0); \
		T1K_BRANCH(T1K_JC_##c(W[T1K_A(i)], W[T1K_B(i)]), 2, d); \
	}

#define T1K_DEF_JCMPI(c) \
	T1K_OPDEF(j##c##i) \
	{ \
		uint32_t i = ins; \
		int64_t d = (int32_t)pc[1]; \
		if (d < 0) { \
			T1K_POLL(); \
		} \
		T1K_COV_CMP(W[T1K_A(i)], T1K_SD(i), 1); \
		T1K_BRANCH(T1K_JC_##c(W[T1K_A(i)], (uint64_t)T1K_SD(i)), 2, d); \
	}

#ifdef T1K_OP_JREQ
T1K_OPDEF(jreq)
{
	uint32_t i = ins;
	int64_t d = (int32_t)pc[1];

	if (d < 0) {
		T1K_POLL();
	}
	T1K_BRANCH(R[T1K_A(i)] == R[T1K_B(i)], 2, d);
}
#endif

#ifdef T1K_OP_JRNE
T1K_OPDEF(jrne)
{
	uint32_t i = ins;
	int64_t d = (int32_t)pc[1];

	if (d < 0) {
		T1K_POLL();
	}
	T1K_BRANCH(R[T1K_A(i)] != R[T1K_B(i)], 2, d);
}
#endif

#ifdef T1K_OP_TCASE
/* TCASE A n, then n type indices and displacements: jumps by the
 * displacement of the type of the object in slot A. */
T1K_OPDEF(tcase)
{
	uint32_t i = ins, n = T1K_D(i), k;
	const t1k_type *d;

	memcpy(&d, R[T1K_A(i)], sizeof d);
	for (k = 0; k < n; k++) {
		if (pc[1 + 2 * k] == d->index) {
			int64_t x = (int32_t)pc[2 + 2 * k];

			T1K_COV(&pc[1 + 2 * k], 3);
			if (x < 0) {
				T1K_POLL();
			}
			T1K_NEXT(1 + 2 * (int64_t)n + x);
		}
	}
	T1K_ERR(t1k_abort(vm, T1K_ERR_CASE, "no case for the type of an object"));
}
#endif

#ifdef T1K_OP_CALL
/*
 * CALL A B C, f: calls the function whose code starts at offset f, its
 * windows from object slot A and word slot B, where its arguments are; its
 * results come back there. The return stack's top is a register (RS); the
 * entry keeps the frame of bytes of the caller, or of the nearest caller
 * with one, which a collector reads (t1k_refs_roots), and a callee without
 * a frame (C is 0) leaves the frames alone.
 */
T1K_OPDEF(call)
{
	uint32_t i = ins, f = pc[1];

	T1K_POLL();
	T1K_COV(pc, 2);
	RS->pc = pc + 2;
	RS->R = R;
	RS->W = W;
	RS->fp = vm->fp;
	RS++;
	R += T1K_A(i);
	W += T1K_B(i);
	pc = t1k_code + f;
	T1K_JUMP();
}
#endif

#ifdef T1K_OP_CALLF
/* CALLF A B C, f: CALL of a function with a frame of bytes (C is 1),
 * which starts zeroed, with the headers of its instances. */
T1K_OPDEF(callf)
{
	uint32_t i = ins, f = pc[1];

	T1K_POLL();
	T1K_COV(pc, 2);
	RS->pc = pc + 2;
	RS->R = R;
	RS->W = W;
	RS->fp = vm->fp;
	RS++;
	R += T1K_A(i);
	W += T1K_B(i);
	vm->fp = vm->fsp;
	t1k_frame(vm, &t1k_fns[t1k_fn_at(vm, f)]);
	pc = t1k_code + f;
	T1K_JUMP();
}
#endif

#ifdef T1K_OP_RET
/* RET: back to the caller, whose window holds the results; from the
 * entry point, the program ends. */
T1K_OPDEF(ret)
{
	if (T1K_UNLIKELY(RS == vm->rs)) {
		T1K_SAVE();
		vm->status = T1K_DONE;
		return T1K_DONE;
	}
	RS--;
	R = RS->R;
	W = RS->W;
	pc = RS->pc;
	T1K_JUMP();
}
#endif

#ifdef T1K_OP_RETF
/* RETF: RET from a function with a frame of bytes, which ends. */
T1K_OPDEF(retf)
{
	vm->fsp = vm->fp;
	if (T1K_UNLIKELY(RS == vm->rs)) {
		T1K_SAVE();
		vm->status = T1K_DONE;
		return T1K_DONE;
	}
	RS--;
	vm->fp = RS->fp;
	R = RS->R;
	W = RS->W;
	pc = RS->pc;
	T1K_JUMP();
}
#endif

#ifdef T1K_OP_TYPEOF
T1K_OPDEF(typeof)
{
	uint32_t i = ins;
	const t1k_type *d;

	memcpy(&d, R[T1K_B(i)], sizeof d);
	R[T1K_A(i)] = (void *)d;
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_SUBTYPE
/* SUBTYPE A B C: whether the type in B is the one in C, or under it. */
T1K_OPDEF(subtype)
{
	uint32_t i = ins, k;
	const t1k_type *sub = (const t1k_type *)R[T1K_B(i)];
	const t1k_type *sup = (const t1k_type *)R[T1K_C(i)];
	uint64_t z = sub == sup;

	for (k = 0; !z && k < sub->nsupers; k++) {
		z = sub->supers[k] == sup->index;
	}
	W[T1K_A(i)] = z;
	T1K_NEXT(1);
}
#endif

/* ------------------------------------------------------------------ */
/* Ports */

#if defined T1K_OP_PRINT || defined T1K_OP_PRINTLN
/*
 * PRINT A B and PRINTLN A B: what print writes for slot A, of class B,
 * becomes the pending output, which the output port takes before the next
 * instruction runs; if it has no room, the program suspends at the next
 * instruction, and t1k_run gives the port the rest first when it resumes.
 */
static inline int
t1k_print(t1k_vm *vm, void **R, uint64_t *W, uint32_t i, int nl)
{
	unsigned s = T1K_B(i);

	if (s == T1K_REF) {
		t1k_render_ref(vm, R[T1K_A(i)]);
		vm->pend2 = (const uint8_t *)"\n";
		vm->pend2_len = nl ? 1 : 0;
	} else {
		vm->pend_len = t1k_fmt(vm->pbuf, s, (int64_t)W[T1K_A(i)]);
		if (nl) {
			vm->pbuf[vm->pend_len++] = '\n';
		}
		vm->pend = vm->pbuf;
		vm->pend2_len = 0;
	}
	return (vm->pend_len || vm->pend2_len) && !t1k_drain(vm) ? T1K_YIELD : T1K_RUNNING;
}
#endif

#ifdef T1K_OP_PRINT
T1K_OPDEF(print)
{
	if (t1k_print(vm, R, W, ins, 0) == T1K_YIELD) {
		pc += 1;
		T1K_SAVE();
		return t1k_suspend(vm, T1K_WAIT_OUTPUT);
	}
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_PRINTLN
T1K_OPDEF(println)
{
	if (t1k_print(vm, R, W, ins, 1) == T1K_YIELD) {
		pc += 1;
		T1K_SAVE();
		return t1k_suspend(vm, T1K_WAIT_OUTPUT);
	}
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_TRAP
T1K_OPDEF(trap)
{
	T1K_ERR(t1k_abort(vm, T1K_ERR_BUG, "unreachable code reached (a compiler bug)"));
}
#endif

#ifdef T1K_OP_FAIL
T1K_OPDEF(fail)
{
	const t1k_array *arr = (const t1k_array *)R[T1K_A(ins)];
	const unsigned char *q = T1K_DATA(arr);

	T1K_ERR(t1k_abort_bytes(vm, T1K_ERR_FAIL, q, q ? arr->len : 0));
}
#endif

#ifdef T1K_OP_READB
T1K_OPDEF(readb)
{
	if (!vm->in_len) {
		if (vm->in_end) {
			T1K_ERR(t1k_abort(vm, T1K_ERR_INPUT, "end of input"));
		}
		T1K_SAVE();
		return t1k_suspend(vm, T1K_WAIT_INPUT);
	}
	W[T1K_A(ins)] = *vm->in++;
	vm->in_len--;
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_EOF
T1K_OPDEF(eof)
{
	if (!vm->in_len && !vm->in_end) {
		T1K_SAVE();
		return t1k_suspend(vm, T1K_WAIT_INPUT);
	}
	W[T1K_A(ins)] = vm->in_len == 0;
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_WRITEB
T1K_OPDEF(writeb)
{
	if (vm->out_len >= vm->out_cap) {
		T1K_SAVE();
		return t1k_suspend(vm, T1K_WAIT_OUTPUT);
	}
	vm->out[vm->out_len++] = (uint8_t)W[T1K_A(ins)];
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_WRITEEB
T1K_OPDEF(writeeb)
{
	if (vm->eout && vm->eout_len >= vm->eout_cap) {
		T1K_SAVE();
		return t1k_suspend(vm, T1K_WAIT_OUTPUT);
	}
	if (vm->eout) {
		vm->eout[vm->eout_len++] = (uint8_t)W[T1K_A(ins)];
	}
	T1K_NEXT(1);
}
#endif

#ifdef T1K_OP_EXIT
T1K_OPDEF(exit)
{
	int64_t x = (int64_t)W[T1K_A(ins)];

	if (x < 0 || x > 255) {
		T1K_ERR(t1k_abort_num(vm, T1K_ERR_EXIT, "exit status ", T1K_I64, x, " out of range (0 to 255)"));
	}
	vm->exit = (int)x;
	T1K_SAVE();
	vm->status = T1K_DONE;
	return T1K_DONE;
}
#endif

#ifdef T1K_OP_EXTERN
/* EXTERN A B, e: calls extern e, its arguments from object slot A and word
 * slot B on, its results back to word slot B on. */
T1K_OPDEF(extern)
{
	uint32_t i = ins;

	T1K_SAVE();
	if (t1k_extern_call(vm, pc[1], R + T1K_A(i), W + T1K_B(i)) != T1K_RUNNING) {
		return T1K_ERROR;
	}
	T1K_NEXT(2);
}
#endif

#ifdef T1K_OP_YIELD
T1K_OPDEF(yield)
{
	pc += 1;
	T1K_SAVE();
	return t1k_suspend(vm, T1K_WAIT_YIELD);
}
#endif

/*
 * The VM's part of t1k_run: gives the output port what print left
 * pending, then runs the instruction at vm->pc, which runs the rest, with
 * the machine's registers.
 */
static int
t1k_vm_exec(t1k_vm *vm)
{
	const uint32_t *pc;
	void **R;
	uint64_t *W;
	t1k_ret *RS;
	int64_t fuel;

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
	pc = t1k_code + vm->pc;
	R = vm->os + vm->ro;
	W = vm->ws + vm->wo;
	RS = vm->rs + vm->rsp;
	fuel = vm->fuel;
	T1K_SEE(pc);
#ifdef T1K_MUSTTAIL
	return t1k_ops[*pc & 0xFF](vm, pc, R, W, RS, fuel, *pc);
#else
	for (;;) {
		int r = t1k_ops[*pc & 0xFF](vm, pc, R, W, RS, fuel, *pc);

		if (r != T1K_RUNNING) {
			return r;
		}
		pc = t1k_code + vm->pc;
		R = vm->os + vm->ro;
		W = vm->ws + vm->wo;
		RS = vm->rs + vm->rsp;
		fuel = vm->fuel;
		T1K_SEE(pc);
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
    void **os, uint32_t nos, uint64_t *ws, t1k_ret *rs, void *fs)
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
	vm->code = t1k_code;
	vm->os = os;
	vm->nos = nos;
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
	vm->ro = vm->wo = vm->rsp = vm->fp = vm->fsp = 0;
	vm->steps = 0;
	vm->exit = 0;
	vm->wait = T1K_WAIT_NONE;
	vm->status = T1K_RUNNING;
	vm->error_code = T1K_ERR_NONE;
	vm->error_fn = 0;
	vm->error[0] = 0;
	vm->pend_len = vm->pend2_len = 0;
	T1K_CLEAR_SIGNAL(vm, T1K_SIGNAL_INTERRUPT);
	{
		const t1k_fn *fn = &t1k_fns[t1k_entries[entry]];
		uint32_t k;

		/* Every object slot null, as the collectors expect (t1k.h). */
		for (k = 0; k < vm->nos; k++) {
			vm->os[k] = 0;
		}
		if (fn->frame) {
			t1k_frame(vm, fn);
		}
		vm->pc = fn->code;
	}
	return T1K_OK;
}

/*
 * The function an error at offset pc is in, as the program was written:
 * the one whose code it is (t1k_fn_at), or the one inlined there, which
 * t1k_origins says from the last point at or before pc in that code.
 */
static uint32_t
t1k_origin_at(const t1k_vm *vm, uint32_t pc)
{
	uint32_t fn = t1k_fn_at(vm, pc);
#ifdef T1K_ORIGINS
	uint32_t lo = 0, hi = T1K_ORIGINS;

	while (lo < hi) {
		uint32_t mid = lo + (hi - lo) / 2;

		if (t1k_origins[mid].pc <= pc) {
			lo = mid + 1;
		} else {
			hi = mid;
		}
	}
	if (lo > 0 && t1k_origins[lo - 1].pc >= vm->fns[fn].code) {
		return t1k_origins[lo - 1].fn;
	}
#endif
	return fn;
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
	/* Where it failed: the function the instruction is from. */
	if (r == T1K_ERROR && vm->error_code != T1K_ERR_STATE) {
		vm->error_fn = t1k_origin_at(vm, vm->pc);
	}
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
