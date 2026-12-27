// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

/*
 * The runtime of T1K's threaded VM (docs/vm.md, docs/design.md section 6).
 *
 * A compiled program is one C file that includes this header twice. The
 * first time gives the types and the host interface. The program then
 * defines its tables (t1k_code, t1k_fns, t1k_types and what they point
 * to, t1k_consts), the sizes of its stacks, and a T1K_OP_name macro for
 * every opcode it uses, and includes the header again with
 * T1K_IMPLEMENTATION defined, which gives the VM loop with only those
 * opcodes.
 *
 * The runtime needs nothing from the C library but memcpy, memset and
 * strlen, and never allocates: the host provides the context, whose size
 * the compiler computed, and for a program that allocates, the heap, which
 * t1k.c manages.
 */

#ifndef T1K_H
#define T1K_H

#include <stddef.h>
#include <stdint.h>
#include <string.h>

/* What t1k_run returns. */
enum { T1K_DONE = 0, T1K_YIELD = 1, T1K_ERROR = 2, T1K_RUNNING = 3 };

/* Why a program yielded: what t1k_wait returns. */
enum { T1K_WAIT_NONE = 0, T1K_WAIT_INPUT = 1, T1K_WAIT_OUTPUT = 2, T1K_WAIT_YIELD = 3 };

typedef struct t1k_type t1k_type;

/* Instances at offset off: count of them, stride bytes apart. */
typedef struct {
	uint32_t off;
	const t1k_type *type;
	uint32_t count;
	uint32_t stride;
} t1k_init;

/* References at offset off: count of them, stride bytes apart. */
typedef struct {
	uint32_t off;
	uint32_t count;
	uint32_t stride;
} t1k_span;

/* The elements of an array type. */
enum { T1K_ELEM_REFS = 1, T1K_ELEM_INSTANCES = 2 };

/*
 * A type descriptor. Descriptors are objects of type std::type, the
 * first one, so they start with a header like every object. A structure
 * lists the instances it embeds, whose headers t1k_init_obj writes, and
 * its reference slots, which the collector follows; an array type, its
 * elements; a program that uses subtype? lists every type's strict
 * super-types, by index.
 */
struct t1k_type {
	const t1k_type *hdr;
	uint32_t index;
	uint32_t kind;		/* 0: structure, 1: array, 2: other */
	uint32_t size;		/* of an instance */
	uint32_t ninits;
	const t1k_init *inits;
	uint32_t nspans;
	const t1k_span *spans;
	uint32_t nsupers;
	const uint32_t *supers;
	const t1k_type *elem;	/* arrays of instances: the element type */
	uint32_t esize;		/* arrays: the size of an element */
	uint32_t eflags;	/* arrays: T1K_ELEM_REFS or T1K_ELEM_INSTANCES */
	const char *name;
};

/* An array instance: a view of elements, or of nothing (data null). */
typedef struct {
	const t1k_type *hdr;
	void *data;
	uintptr_t len;
} t1k_array;

/*
 * A compiled function: entry point, frame size, the instances in its
 * frame (whose headers are written on entry) and its reference slots.
 */
typedef struct {
	uint32_t code;
	uint32_t frame;
	uint32_t ninits;
	const t1k_init *inits;
	uint32_t nspans;
	const t1k_span *spans;
} t1k_fn;

/* A return-stack entry: where to resume, the caller and its frame. */
typedef struct {
	uint32_t pc;
	uint32_t fp;
	uint32_t fn;
} t1k_ret;

/* The unit of the frame stack, aligned for anything a frame holds. */
typedef union {
	uint64_t u;
	void *p;
} t1k_cell;

/* The heap (t1k.c). */
typedef struct t1k_block t1k_block;

typedef struct {
	unsigned char *lo, *hi;	/* the blocks */
	unsigned char *starts;	/* a bit per granule: where blocks start */
	t1k_block **stack;	/* the mark stack */
	size_t stack_cap, stack_len;
	int overflow;
	t1k_block *free;
	size_t used;		/* bytes in blocks in use */
	size_t collections;
	size_t rescans;		/* heap scans after the mark stack overflowed */
} t1k_heap_state;

typedef struct {
	/* The ports. */
	const uint8_t *in;
	size_t in_len;
	int in_end;
	uint8_t *out;
	size_t out_cap, out_len;

	/* The stacks, and the positions in them. */
	void **os;
	uint32_t *ws;
	t1k_ret *rs;
	unsigned char *fs;
	uint32_t osp, wsp, rsp, fp, fsp, pc;

	/* The functions, and the one running. */
	const t1k_fn *fns;
	uint32_t fn;

	t1k_heap_state heap;

	int status;
	int wait;
	char error[96];

	/*
	 * Output of print not yet written to the output port: up to two
	 * pieces (a string, then its newline).
	 */
	const uint8_t *pend;
	size_t pend_len;
	const uint8_t *pend2;
	size_t pend2_len;
	uint8_t pbuf[96];

	/* For the host's own use. */
	void *user;
} t1k_vm;

/*
 * The host interface. t1k_start (in the implementation, called by the
 * program's prefix_start_name) resets the machine, ports and user pointer
 * included; set them after it.
 */

/* The bytes read-byte reads next; the buffer must stay until they are read. */
static inline void
t1k_input(t1k_vm *vm, const uint8_t *buf, size_t len)
{
	vm->in = buf;
	vm->in_len = len;
}

/* No more input will come: eof? is then true once the input is read. */
static inline void
t1k_input_end(t1k_vm *vm)
{
	vm->in_end = 1;
}

static inline size_t
t1k_input_left(const t1k_vm *vm)
{
	return vm->in_len;
}

static inline void
t1k_output(t1k_vm *vm, uint8_t *buf, size_t cap)
{
	vm->out = buf;
	vm->out_cap = cap;
	vm->out_len = 0;
}

static inline size_t
t1k_output_len(const t1k_vm *vm)
{
	return vm->out_len;
}

static inline const char *
t1k_error(const t1k_vm *vm)
{
	return vm->error;
}

/* After T1K_YIELD: whether the program needs input, room for output, or
 * yielded of its own accord. */
static inline int
t1k_wait(const t1k_vm *vm)
{
	return vm->wait;
}

/*
 * The heap, for a program that allocates: the host gives a region after
 * starting the program (8-byte aligned is best; a few KiB at least).
 * Without one, allocation fails with "out of memory".
 */
void t1k_heap(t1k_vm *vm, void *buf, size_t size);

/* Zeroed room for an instance, or for the storage of count elements of an
 * array type; null when the heap is full even after collecting. */
void *t1k_alloc(t1k_vm *vm, const t1k_type *type, uint32_t count, size_t bytes, int storage);

/* Reclaims what the program can no longer reach. */
void t1k_collect(t1k_vm *vm);

/* Bytes in use, and collections so far. */
static inline size_t
t1k_heap_used(const t1k_vm *vm)
{
	return vm->heap.used;
}

static inline size_t
t1k_heap_collections(const t1k_vm *vm)
{
	return vm->heap.collections;
}

#endif /* T1K_H */

#if defined T1K_IMPLEMENTATION && !defined T1K_IMPLEMENTATION_DONE
#define T1K_IMPLEMENTATION_DONE

#ifdef T1K_TRACE
#include <stdio.h>
#endif

#if T1K_INT_BITS <= 32
#define T1K_INT_CELLS 1
#else
#define T1K_INT_CELLS 2
#endif
#define T1K_INT_MAX ((int64_t)((((uint64_t)1) << (T1K_INT_BITS - 1)) - 1))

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

/* Stops the program for good with a message of n bytes. */
static inline int
t1k_abort_bytes(t1k_vm *vm, const void *msg, size_t n)
{
	if (n >= sizeof vm->error) {
		n = sizeof vm->error - 1;
	}
	memcpy(vm->error, msg, n);
	vm->error[n] = 0;
	vm->status = T1K_ERROR;
	return T1K_ERROR;
}

static inline int
t1k_abort(t1k_vm *vm, const char *msg)
{
	return t1k_abort_bytes(vm, msg, strlen(msg));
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
	memcpy(&v, q, sizeof v);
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
		memcpy(q, &vm->os[--vm->osp], sizeof(void *));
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
	memcpy(&v, q, sizeof v);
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
 * Writes the header of a zeroed instance, and of the instances embedded
 * in it, recursively: the depth is that of the embedding of types.
 */
static void
t1k_init_obj(unsigned char *p, const t1k_type *d)
{
	uint32_t i, j;

	memcpy(p, &d, sizeof d);
	for (i = 0; i < d->ninits; i++) {
		const t1k_init *e = &d->inits[i];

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
		const t1k_init *e = &fn->inits[i];

		for (j = 0; j < e->count; j++) {
			t1k_init_obj(vm->fs + vm->fp + e->off + (size_t)j * e->stride, e->type);
		}
	}
	vm->pc = fn->code;
}

/*
 * Pushes a new string of two pieces of bytes. The pieces may be in the
 * heap, as long as what holds them is on the object stack: a collection
 * moves nothing. 0 when the heap is full.
 */
static inline int
t1k_new_string(t1k_vm *vm, const void *a, size_t la, const void *b, size_t lb)
{
	const t1k_type *d = &t1k_types[T1K_STRING_TYPE];
	unsigned char *data;
	t1k_array *s;

	data = (unsigned char *)t1k_alloc(vm, d, (uint32_t)(la + lb), la + lb, 1);
	if (!data) {
		return 0;
	}
	memcpy(data, a, la);
	memcpy(data + la, b, lb);
	/* The storage stays reachable while the instance is allocated. */
	vm->os[vm->osp++] = data;
	s = (t1k_array *)t1k_alloc(vm, d, 1, sizeof(t1k_array), 0);
	if (!s) {
		return 0;
	}
	s->hdr = d;
	s->data = data;
	s->len = la + lb;
	vm->os[vm->osp - 1] = s;
	return 1;
}

static inline void
t1k_start(t1k_vm *vm, void **os, uint32_t *ws, t1k_ret *rs, void *fs, uint32_t entry)
{
	vm->os = os;
	vm->ws = ws;
	vm->rs = rs;
	vm->fs = (unsigned char *)fs;
	vm->osp = vm->wsp = vm->rsp = vm->fp = vm->fsp = 0;
	vm->fns = t1k_fns;
	memset(&vm->heap, 0, sizeof vm->heap);
	vm->in = 0;
	vm->in_len = 0;
	vm->in_end = 0;
	vm->out = 0;
	vm->out_cap = vm->out_len = 0;
	vm->user = 0;
	vm->wait = T1K_WAIT_NONE;
	vm->status = T1K_RUNNING;
	vm->error[0] = 0;
	vm->pend_len = vm->pend2_len = 0;
	/* Tables a program may not otherwise use. */
	(void)t1k_consts;
	(void)t1k_supers;
	(void)t1k_spans;
	(void)t1k_inits;
	t1k_enter(vm, entry);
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
	if (d->index == T1K_STRING_TYPE && a->data) {
		vm->pend = (const uint8_t *)a->data;
		vm->pend_len = a->len;
		return;
	}
	n = t1k_put(vm, n, "<", 1);
	n = t1k_put(vm, n, d->name, strlen(d->name));
	if (d->kind == 1) {
		if (a->data) {
			uint8_t num[24];

			n = t1k_put(vm, n, " length ", 8);
			n = t1k_put(vm, n, (const char *)num, t1k_fmt(num, T1K_U64, (int64_t)a->len));
		} else {
			n = t1k_put(vm, n, " uninitialized", 14);
		}
	}
	n = t1k_put(vm, n, ">", 1);
	vm->pend = vm->pbuf;
	vm->pend_len = n;
}

/*
 * Runs until the program ends, suspends or fails. An instruction that
 * cannot proceed (no room for output) leaves pc on itself.
 */
static int
t1k_run(t1k_vm *vm)
{
	const uint8_t *code = t1k_code;
	const uint8_t *p;
	void **os = vm->os;
	uint32_t *ws = vm->ws;

	if (vm->status != T1K_RUNNING && vm->status != T1K_YIELD) {
		return vm->status;
	}
	vm->status = T1K_RUNNING;
	vm->wait = T1K_WAIT_NONE;
	for (;;) {
		uint64_t a = 0, b = 0, c = 0;
		int64_t x = 0, y = 0, z = 0;
		unsigned s = 0, k = 0;
		unsigned char *q = 0;
		t1k_array *arr = 0, *src = 0;

		(void)a; (void)b; (void)c; (void)x; (void)y; (void)z; (void)s; (void)k;
		(void)q; (void)arr; (void)src;

		if ((vm->pend_len || vm->pend2_len) && !t1k_drain(vm)) {
			vm->wait = T1K_WAIT_OUTPUT;
			vm->status = T1K_YIELD;
			return T1K_YIELD;
		}
		p = code + vm->pc;
#ifdef T1K_TRACE
		/* Debugging: each instruction, with the depths of the stacks. */
		fprintf(stderr, "t1k: pc %u op %u fn %u os %u ws %u rs %u\n", (unsigned)vm->pc,
		    (unsigned)*p, (unsigned)vm->fn, (unsigned)vm->osp, (unsigned)vm->wsp,
		    (unsigned)vm->rsp);
#endif
		switch (*p++) {

#ifdef T1K_OP_OPERM
		case T1K_OP_OPERM: {
			void *tmp[T1K_PERM_MAX];
			uint32_t n = (uint32_t)t1k_var(&p), m = (uint32_t)t1k_var(&p), i;

			vm->osp -= n;
			memcpy(tmp, os + vm->osp, n * sizeof(void *));
			for (i = 0; i < m; i++) {
				os[vm->osp++] = tmp[t1k_var(&p)];
			}
			break;
		}
#endif

#ifdef T1K_OP_WPERM
		case T1K_OP_WPERM: {
			uint32_t tmp[T1K_PERM_MAX];
			uint32_t n = (uint32_t)t1k_var(&p), m = (uint32_t)t1k_var(&p), i;

			vm->wsp -= n;
			memcpy(tmp, ws + vm->wsp, n * sizeof(uint32_t));
			for (i = 0; i < m; i++) {
				ws[vm->wsp++] = tmp[t1k_var(&p)];
			}
			break;
		}
#endif

#ifdef T1K_OP_CONST
		case T1K_OP_CONST:
			os[vm->osp++] = t1k_consts[t1k_var(&p)];
			break;
#endif

#ifdef T1K_OP_LIT
		case T1K_OP_LIT:
			ws[vm->wsp++] = (uint32_t)(uint64_t)t1k_unzigzag(t1k_var(&p));
			break;
#endif

#ifdef T1K_OP_LIT2
		case T1K_OP_LIT2:
			t1k_pushv(vm, T1K_I64, t1k_unzigzag(t1k_var(&p)));
			break;
#endif

#ifdef T1K_OP_LGET
		case T1K_OP_LGET:
			s = (unsigned)t1k_var(&p);
			a = t1k_var(&p);
			if (s == T1K_REF) {
				memcpy(os + vm->osp++, vm->fs + vm->fp + a, sizeof(void *));
			} else {
				t1k_pushv(vm, s, t1k_load(s, vm->fs + vm->fp + a));
			}
			break;
#endif

#ifdef T1K_OP_LPUT
		case T1K_OP_LPUT:
			s = (unsigned)t1k_var(&p);
			a = t1k_var(&p);
			if (s == T1K_REF) {
				memcpy(vm->fs + vm->fp + a, os + --vm->osp, sizeof(void *));
			} else {
				t1k_store(s, vm->fs + vm->fp + a, t1k_popv(vm, s));
			}
			break;
#endif

#ifdef T1K_OP_LREF
		case T1K_OP_LREF:
			os[vm->osp++] = vm->fs + vm->fp + t1k_var(&p);
			break;
#endif

#ifdef T1K_OP_FGET
		case T1K_OP_FGET:
			s = (unsigned)t1k_var(&p);
			q = (unsigned char *)os[--vm->osp] + t1k_var(&p);
			if (!t1k_get(vm, s, q)) {
				return t1k_abort(vm, "reading uninitialized field");
			}
			break;
#endif

#ifdef T1K_OP_FPUT
		case T1K_OP_FPUT:
			s = (unsigned)t1k_var(&p);
			q = (unsigned char *)os[--vm->osp] + t1k_var(&p);
			t1k_set(vm, s, q);
			break;
#endif

#ifdef T1K_OP_FCLR
		case T1K_OP_FCLR:
			s = (unsigned)t1k_var(&p);
			q = (unsigned char *)os[--vm->osp] + t1k_var(&p);
			memset(q, 0, t1k_size(s));
			break;
#endif

#ifdef T1K_OP_FTEST
		case T1K_OP_FTEST:
			q = (unsigned char *)os[--vm->osp] + t1k_var(&p);
			ws[vm->wsp++] = t1k_test(T1K_REF, q);
			break;
#endif

#ifdef T1K_OP_EREF
		case T1K_OP_EREF:
			os[vm->osp - 1] = (unsigned char *)os[vm->osp - 1] + t1k_var(&p);
			break;
#endif

#if defined T1K_OP_XGET || defined T1K_OP_XPUT || defined T1K_OP_XCLR \
    || defined T1K_OP_XTEST || defined T1K_OP_XREF || defined T1K_OP_XVIEW
		/*
		 * Embedded arrays: class or element size, offset, length; the
		 * object on top, the index below.
		 */
#ifdef T1K_OP_XGET
		case T1K_OP_XGET:
#endif
#ifdef T1K_OP_XPUT
		case T1K_OP_XPUT:
#endif
#ifdef T1K_OP_XCLR
		case T1K_OP_XCLR:
#endif
#ifdef T1K_OP_XTEST
		case T1K_OP_XTEST:
#endif
#ifdef T1K_OP_XREF
		case T1K_OP_XREF:
#endif
#ifdef T1K_OP_XVIEW
		case T1K_OP_XVIEW:
#endif
		{
			unsigned op = p[-1];

			s = (unsigned)t1k_var(&p);
			a = t1k_var(&p);
			b = t1k_var(&p);
			q = (unsigned char *)os[--vm->osp] + a;
#ifdef T1K_OP_XVIEW
			if (op == T1K_OP_XVIEW) {
				arr = (t1k_array *)os[--vm->osp];
				arr->data = q;
				arr->len = (uintptr_t)b;
				break;
			}
#endif
			x = t1k_popv(vm, T1K_INT);
			if (!t1k_index_ok(x, b)) {
				return t1k_abort(vm, "index out of bounds");
			}
#ifdef T1K_OP_XREF
			if (op == T1K_OP_XREF) {
				os[vm->osp++] = q + (size_t)x * s;
				break;
			}
#endif
			q += (size_t)x * t1k_size(s);
#ifdef T1K_OP_XGET
			if (op == T1K_OP_XGET && !t1k_get(vm, s, q)) {
				return t1k_abort(vm, "reading uninitialized field");
			}
#endif
#ifdef T1K_OP_XPUT
			if (op == T1K_OP_XPUT) {
				t1k_set(vm, s, q);
			}
#endif
#ifdef T1K_OP_XCLR
			if (op == T1K_OP_XCLR) {
				memset(q, 0, t1k_size(s));
			}
#endif
#ifdef T1K_OP_XTEST
			if (op == T1K_OP_XTEST) {
				ws[vm->wsp++] = t1k_test(s, q);
			}
#endif
			break;
		}
#endif

#if defined T1K_OP_AGET || defined T1K_OP_APUT || defined T1K_OP_ACLR \
    || defined T1K_OP_ATEST || defined T1K_OP_AREF
		/* Elements of a view: class or element size; the array on top. */
#ifdef T1K_OP_AGET
		case T1K_OP_AGET:
#endif
#ifdef T1K_OP_APUT
		case T1K_OP_APUT:
#endif
#ifdef T1K_OP_ACLR
		case T1K_OP_ACLR:
#endif
#ifdef T1K_OP_ATEST
		case T1K_OP_ATEST:
#endif
#ifdef T1K_OP_AREF
		case T1K_OP_AREF:
#endif
		{
			unsigned op = p[-1];

			s = (unsigned)t1k_var(&p);
			arr = (t1k_array *)os[--vm->osp];
			x = t1k_popv(vm, T1K_INT);
			if (!arr->data) {
				return t1k_abort(vm, "access to an uninitialized array");
			}
			if (!t1k_index_ok(x, arr->len)) {
				return t1k_abort(vm, "index out of bounds");
			}
			q = (unsigned char *)arr->data;
#ifdef T1K_OP_AREF
			if (op == T1K_OP_AREF) {
				os[vm->osp++] = q + (size_t)x * s;
				break;
			}
#endif
			q += (size_t)x * t1k_size(s);
#ifdef T1K_OP_AGET
			if (op == T1K_OP_AGET && !t1k_get(vm, s, q)) {
				return t1k_abort(vm, "reading uninitialized array element");
			}
#endif
#ifdef T1K_OP_APUT
			if (op == T1K_OP_APUT) {
				t1k_set(vm, s, q);
			}
#endif
#ifdef T1K_OP_ACLR
			if (op == T1K_OP_ACLR) {
				memset(q, 0, t1k_size(s));
			}
#endif
#ifdef T1K_OP_ATEST
			if (op == T1K_OP_ATEST) {
				ws[vm->wsp++] = t1k_test(s, q);
			}
#endif
			break;
		}
#endif

#ifdef T1K_OP_ALEN
		case T1K_OP_ALEN:
			arr = (t1k_array *)os[--vm->osp];
			if (!arr->data) {
				return t1k_abort(vm, "access to an uninitialized array");
			}
			t1k_pushv(vm, T1K_INT, (int64_t)arr->len);
			break;
#endif

#ifdef T1K_OP_AINIT
		case T1K_OP_AINIT:
			arr = (t1k_array *)os[--vm->osp];
			ws[vm->wsp++] = arr->data != 0;
			break;
#endif

#ifdef T1K_OP_ASUB
		case T1K_OP_ASUB:
#endif
#ifdef T1K_OP_ASUBS
		case T1K_OP_ASUBS:
#endif
#if defined T1K_OP_ASUB || defined T1K_OP_ASUBS
		{
			unsigned op = p[-1];

			a = t1k_var(&p);
			arr = (t1k_array *)os[--vm->osp];
			src = arr;
#ifdef T1K_OP_ASUB
			if (op == T1K_OP_ASUB) {
				src = (t1k_array *)os[--vm->osp];
			}
#endif
			y = t1k_popv(vm, T1K_INT);
			x = t1k_popv(vm, T1K_INT);
			if (!src->data) {
				return t1k_abort(vm, "access to an uninitialized array");
			}
			if (x < 0 || y < 0 || (uint64_t)x > src->len || (uint64_t)y > src->len - (uint64_t)x) {
				return t1k_abort(vm, "sub-array out of bounds");
			}
			arr->data = (unsigned char *)src->data + (size_t)x * a;
			arr->len = (uintptr_t)y;
			break;
		}
#endif

#ifdef T1K_OP_NEW
		case T1K_OP_NEW: {
			const t1k_type *d = (const t1k_type *)os[vm->osp - 1];

			q = (unsigned char *)t1k_alloc(vm, d, 1, d->size, 0);
			if (!q) {
				return t1k_abort(vm, "out of memory");
			}
			t1k_init_obj(q, d);
			os[vm->osp - 1] = q;
			break;
		}
#endif

#ifdef T1K_OP_AMAKE
		case T1K_OP_AMAKE: {
			const t1k_type *d;
			uint32_t i;

			/* The array stays on the stack, and reachable, meanwhile. */
			arr = (t1k_array *)os[vm->osp - 1];
			d = arr->hdr;
			x = t1k_popv(vm, T1K_INT);
			if (x < 0) {
				return t1k_abort(vm, "cannot make an array of negative length");
			}
			if ((uint64_t)x >= ((uint64_t)1 << 29) / (d->esize ? d->esize : 1)) {
				return t1k_abort(vm, "out of memory");
			}
			q = (unsigned char *)t1k_alloc(vm, d, (uint32_t)x, (size_t)x * d->esize, 1);
			if (!q) {
				return t1k_abort(vm, "out of memory");
			}
			if (d->eflags & T1K_ELEM_INSTANCES) {
				for (i = 0; i < (uint32_t)x; i++) {
					t1k_init_obj(q + (size_t)i * d->esize, d->elem);
				}
			}
			arr->data = q;
			arr->len = (uintptr_t)x;
			break;
		}
#endif

#ifdef T1K_OP_SCAT
		case T1K_OP_SCAT:
			arr = (t1k_array *)os[vm->osp - 2];
			src = (t1k_array *)os[vm->osp - 1];
			if (!arr->data || !src->data) {
				return t1k_abort(vm, "access to an uninitialized array");
			}
			if (!t1k_new_string(vm, arr->data, arr->len, src->data, src->len)) {
				return t1k_abort(vm, "out of memory");
			}
			os[vm->osp - 3] = os[vm->osp - 1];
			vm->osp -= 2;
			break;
#endif

#ifdef T1K_OP_TOSTR
		case T1K_OP_TOSTR:
			/* What print would write, as a new string; a reference stays
			 * on the stack while its bytes are copied. */
			s = (unsigned)t1k_var(&p);
			if (s == T1K_REF) {
				t1k_render_ref(vm, os[vm->osp - 1]);
			} else {
				vm->pend_len = t1k_fmt(vm->pbuf, s, t1k_popv(vm, s));
				vm->pend = vm->pbuf;
			}
			k = (unsigned)t1k_new_string(vm, vm->pend, vm->pend_len, "", 0);
			vm->pend_len = vm->pend2_len = 0;
			if (!k) {
				return t1k_abort(vm, "out of memory");
			}
			if (s == T1K_REF) {
				os[vm->osp - 2] = os[vm->osp - 1];
				vm->osp--;
			}
			break;
#endif

#ifdef T1K_OP_TNAME
		case T1K_OP_TNAME: {
			const t1k_type *d = (const t1k_type *)os[vm->osp - 1];

			if (!t1k_new_string(vm, d->name, strlen(d->name), "", 0)) {
				return t1k_abort(vm, "out of memory");
			}
			os[vm->osp - 2] = os[vm->osp - 1];
			vm->osp--;
			break;
		}
#endif

#ifdef T1K_OP_TRAP
		case T1K_OP_TRAP:
			return t1k_abort(vm, "unreachable code reached (a compiler bug)");
#endif

#ifdef T1K_OP_FAIL
		case T1K_OP_FAIL:
			arr = (t1k_array *)os[--vm->osp];
			return t1k_abort_bytes(vm, arr->data, arr->data ? arr->len : 0);
#endif

#ifdef T1K_OP_IBIN
		case T1K_OP_IBIN:
			k = (unsigned)t1k_var(&p);
			y = t1k_popv(vm, T1K_INT);
			x = t1k_popv(vm, T1K_INT);
			switch (k) {
			case 0:
				if (!t1k_add64(x, y, &z) || !t1k_int_ok(z)) {
					return t1k_abort(vm, "std::int overflow");
				}
				break;
			case 1:
				if (!t1k_sub64(x, y, &z) || !t1k_int_ok(z)) {
					return t1k_abort(vm, "std::int overflow");
				}
				break;
			case 2:
				if (!t1k_mul64(x, y, &z) || !t1k_int_ok(z)) {
					return t1k_abort(vm, "std::int overflow");
				}
				break;
			case 3:
			case 4:
				if (y == 0) {
					return t1k_abort(vm, "division by zero");
				}
				if (y == -1) {
					if (k == 3 && (x == INT64_MIN || !t1k_int_ok(-x))) {
						return t1k_abort(vm, "std::int overflow");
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
			break;
#endif

#ifdef T1K_OP_IUN
		case T1K_OP_IUN:
			k = (unsigned)t1k_var(&p);
			x = t1k_popv(vm, T1K_INT);
			if (k == 3) {
				z = t1k_int_bits(~(uint64_t)x);
			} else {
				int ok = k == 0 ? t1k_sub64(0, x, &z)
				    : k == 1 ? t1k_add64(x, 1, &z) : t1k_sub64(x, 1, &z);

				if (!ok || !t1k_int_ok(z)) {
					return t1k_abort(vm, "std::int overflow");
				}
			}
			t1k_pushv(vm, T1K_INT, z);
			break;
#endif

#ifdef T1K_OP_ICMP
		case T1K_OP_ICMP:
			k = (unsigned)t1k_var(&p);
			y = t1k_popv(vm, T1K_INT);
			x = t1k_popv(vm, T1K_INT);
			ws[vm->wsp++] = k == 0 ? x < y : k == 1 ? x <= y : k == 2 ? x > y : x >= y;
			break;
#endif

#ifdef T1K_OP_ISHIFT
		case T1K_OP_ISHIFT:
			k = (unsigned)t1k_var(&p);
			y = t1k_popv(vm, T1K_INT);
			x = t1k_popv(vm, T1K_INT);
			if (y < 0) {
				return t1k_abort(vm, "negative shift count");
			}
			if (k == 0) {
				if (x == 0) {
					z = 0;
				} else if (y >= T1K_INT_BITS
				    || x > T1K_INT_MAX / (int64_t)(((uint64_t)1) << y)
				    || x < T1K_INT_MIN / (int64_t)(((uint64_t)1) << y)) {
					return t1k_abort(vm, "std::int overflow");
				} else {
					z = x * (int64_t)(((uint64_t)1) << y);
				}
			} else {
				z = y >= T1K_INT_BITS ? (x < 0 ? -1 : 0) : t1k_asr(x, (unsigned)y);
			}
			t1k_pushv(vm, T1K_INT, z);
			break;
#endif

#ifdef T1K_OP_IDIVMOD
		case T1K_OP_IDIVMOD:
			y = t1k_popv(vm, T1K_INT);
			x = t1k_popv(vm, T1K_INT);
			if (y == 0) {
				return t1k_abort(vm, "division by zero");
			}
			if (y == -1) {
				if (x == INT64_MIN || !t1k_int_ok(-x)) {
					return t1k_abort(vm, "std::int overflow");
				}
				z = -x;
				x = 0;
			} else {
				z = x / y;
				x = x % y;
			}
			t1k_pushv(vm, T1K_INT, z);
			t1k_pushv(vm, T1K_INT, x);
			break;
#endif

#ifdef T1K_OP_WBIN
		case T1K_OP_WBIN:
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
					return t1k_abort(vm, "division by zero");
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
			break;
#endif

#ifdef T1K_OP_WUN
		case T1K_OP_WUN:
			s = (unsigned)t1k_var(&p);
			k = (unsigned)t1k_var(&p);
			a = (uint64_t)t1k_popv(vm, s);
			c = k == 0 ? (uint64_t)0 - a : k == 1 ? a + 1 : k == 2 ? a - 1 : ~a;
			t1k_pushv(vm, s, t1k_norm(s, c));
			break;
#endif

#ifdef T1K_OP_WCMP
		case T1K_OP_WCMP:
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
			break;
#endif

#ifdef T1K_OP_WSHIFT
		case T1K_OP_WSHIFT: {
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
				return t1k_abort(vm, "negative shift count");
			} else if (k == 0) {
				c = y >= (int64_t)w ? 0 : a << y;
			} else if (t1k_signed(s)) {
				c = (uint64_t)(y >= (int64_t)w ? (x < 0 ? -1 : 0) : t1k_asr(x, (unsigned)y));
			} else {
				c = y >= (int64_t)w ? 0 : a >> y;
			}
			t1k_pushv(vm, s, t1k_norm(s, c));
			break;
		}
#endif

#ifdef T1K_OP_WCOUNT
		case T1K_OP_WCOUNT: {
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
			break;
		}
#endif

#ifdef T1K_OP_WDIVMOD
		case T1K_OP_WDIVMOD:
			s = (unsigned)t1k_var(&p);
			y = t1k_popv(vm, s);
			x = t1k_popv(vm, s);
			if (y == 0) {
				return t1k_abort(vm, "division by zero");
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
			break;
#endif

#ifdef T1K_OP_MULX
		case T1K_OP_MULX:
			s = (unsigned)t1k_var(&p);
			y = t1k_popv(vm, s);
			x = t1k_popv(vm, s);
			/* The class of twice the width is the next one. */
			c = t1k_signed(s) ? (uint64_t)(x * y) : (uint64_t)x * (uint64_t)y;
			t1k_pushv(vm, s + 1, t1k_norm(s + 1, c));
			break;
#endif

#ifdef T1K_OP_MULH
		case T1K_OP_MULH:
			s = (unsigned)t1k_var(&p);
			y = t1k_popv(vm, s);
			x = t1k_popv(vm, s);
			t1k_pushv(vm, s, t1k_norm(s, t1k_mulh(s, x, y)));
			break;
#endif

#ifdef T1K_OP_MULHL
		case T1K_OP_MULHL:
			s = (unsigned)t1k_var(&p);
			y = t1k_popv(vm, s);
			x = t1k_popv(vm, s);
			t1k_pushv(vm, s, t1k_norm(s, t1k_mulh(s, x, y)));
			/* The low half is unsigned: the class four below a signed one. */
			k = t1k_signed(s) ? s - 4 : s;
			t1k_pushv(vm, k, t1k_norm(k, (uint64_t)x * (uint64_t)y));
			break;
#endif

#ifdef T1K_OP_CONV
		case T1K_OP_CONV:
			s = (unsigned)t1k_var(&p);
			k = (unsigned)t1k_var(&p);
			x = t1k_popv(vm, s);
			if (k == T1K_INT && ((s == T1K_U64 && x < 0) || !t1k_int_ok(x))) {
				return t1k_abort(vm, "overflow in conversion to std::int");
			}
			t1k_pushv(vm, k, t1k_norm(k, (uint64_t)x));
			break;
#endif

#ifdef T1K_OP_EQ
		case T1K_OP_EQ:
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
			break;
#endif

#ifdef T1K_OP_BOOL
		case T1K_OP_BOOL:
			k = (unsigned)t1k_var(&p);
			if (k == 0) {
				ws[vm->wsp - 1] ^= 1;
			} else {
				a = ws[--vm->wsp];
				b = ws[vm->wsp - 1];
				ws[vm->wsp - 1] = (uint32_t)(k == 1 ? a & b : k == 2 ? a | b : k == 3 ? a ^ b : (a ^ b) ^ 1);
			}
			break;
#endif

#ifdef T1K_OP_JMP
		case T1K_OP_JMP:
			x = t1k_unzigzag(t1k_var(&p));
			p += x;
			break;
#endif

#ifdef T1K_OP_JZ
		case T1K_OP_JZ:
			x = t1k_unzigzag(t1k_var(&p));
			if (!ws[--vm->wsp]) {
				p += x;
			}
			break;
#endif

#ifdef T1K_OP_JNZ
		case T1K_OP_JNZ:
			x = t1k_unzigzag(t1k_var(&p));
			if (ws[--vm->wsp]) {
				p += x;
			}
			break;
#endif

#ifdef T1K_OP_CALL
		case T1K_OP_CALL:
			a = t1k_var(&p);
			vm->rs[vm->rsp].pc = (uint32_t)(p - code);
			vm->rs[vm->rsp].fp = vm->fp;
			vm->rs[vm->rsp].fn = vm->fn;
			vm->rsp++;
			t1k_enter(vm, (uint32_t)a);
			continue;
#endif

#ifdef T1K_OP_RET
		case T1K_OP_RET:
			if (vm->rsp == 0) {
				vm->status = T1K_DONE;
				return T1K_DONE;
			}
			vm->fsp = vm->fp;
			vm->rsp--;
			vm->fp = vm->rs[vm->rsp].fp;
			vm->fn = vm->rs[vm->rsp].fn;
			vm->pc = vm->rs[vm->rsp].pc;
			continue;
#endif

#ifdef T1K_OP_TCASE
		case T1K_OP_TCASE: {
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
				return t1k_abort(vm, "no case for the type of an object");
			}
			p += x;
			break;
		}
#endif

#ifdef T1K_OP_TYPEOF
		case T1K_OP_TYPEOF: {
			const t1k_type *d;

			memcpy(&d, os[vm->osp - 1], sizeof d);
			os[vm->osp - 1] = (void *)d;
			break;
		}
#endif

#ifdef T1K_OP_SUBTYPE
		case T1K_OP_SUBTYPE: {
			const t1k_type *sup = (const t1k_type *)os[--vm->osp];
			const t1k_type *sub = (const t1k_type *)os[--vm->osp];
			uint32_t i;

			z = sub == sup;
			for (i = 0; !z && i < sub->nsupers; i++) {
				z = sub->supers[i] == sup->index;
			}
			ws[vm->wsp++] = (uint32_t)z;
			break;
		}
#endif

#ifdef T1K_OP_PRINT
		case T1K_OP_PRINT:
#endif
#ifdef T1K_OP_PRINTLN
		case T1K_OP_PRINTLN:
#endif
#if defined T1K_OP_PRINT || defined T1K_OP_PRINTLN
		{
			int nl = 0;

#ifdef T1K_OP_PRINTLN
			nl = p[-1] == T1K_OP_PRINTLN;
#endif
			s = (unsigned)t1k_var(&p);
			if (s == T1K_REF) {
				t1k_render_ref(vm, os[--vm->osp]);
				vm->pend2 = (const uint8_t *)"\n";
				vm->pend2_len = nl ? 1 : 0;
				break;
			}
			vm->pend_len = t1k_fmt(vm->pbuf, s, t1k_popv(vm, s));
			if (nl) {
				vm->pbuf[vm->pend_len++] = '\n';
			}
			vm->pend = vm->pbuf;
			vm->pend2_len = 0;
			break;
		}
#endif

#ifdef T1K_OP_READB
		case T1K_OP_READB:
			if (!vm->in_len) {
				if (vm->in_end) {
					return t1k_abort(vm, "end of input");
				}
				vm->wait = T1K_WAIT_INPUT;
				vm->status = T1K_YIELD;
				return T1K_YIELD;
			}
			ws[vm->wsp++] = *vm->in++;
			vm->in_len--;
			break;
#endif

#ifdef T1K_OP_EOF
		case T1K_OP_EOF:
			if (!vm->in_len && !vm->in_end) {
				vm->wait = T1K_WAIT_INPUT;
				vm->status = T1K_YIELD;
				return T1K_YIELD;
			}
			ws[vm->wsp++] = vm->in_len == 0;
			break;
#endif

#ifdef T1K_OP_WRITEB
		case T1K_OP_WRITEB:
			if (vm->out_len >= vm->out_cap) {
				vm->wait = T1K_WAIT_OUTPUT;
				vm->status = T1K_YIELD;
				return T1K_YIELD;
			}
			vm->out[vm->out_len++] = (uint8_t)ws[--vm->wsp];
			break;
#endif

#ifdef T1K_OP_EXTERN
		case T1K_OP_EXTERN:
			t1k_extern_call(vm, (uint32_t)t1k_var(&p));
			break;
#endif

#ifdef T1K_OP_YIELD
		case T1K_OP_YIELD:
			vm->pc = (uint32_t)(p - code);
			vm->wait = T1K_WAIT_YIELD;
			vm->status = T1K_YIELD;
			return T1K_YIELD;
#endif

		default:
			return t1k_abort(vm, "invalid instruction");
		}
		vm->pc = (uint32_t)(p - code);
	}
}

#ifdef T1K_HOSTED
#include <stdio.h>
#include <stdlib.h>

/* With T1K_STATS set, what the heap went through, on standard error. */
static void
t1k_stats(const t1k_vm *vm)
{
	if (getenv("T1K_STATS")) {
		fprintf(stderr, "t1k: %lu collections, %lu rescans, %lu bytes in use\n",
		    (unsigned long)vm->heap.collections, (unsigned long)vm->heap.rescans,
		    (unsigned long)vm->heap.used);
	}
}

/*
 * Runs a program with standard input and output as its ports, as the t1k
 * command does with --main.
 */
static int
t1k_hosted(t1k_vm *vm)
{
	static uint8_t in[256];
	uint8_t out[256];
#ifdef T1K_HOSTED_HEAP
	static uint64_t heap[(T1K_HOSTED_HEAP + 7) / 8];

	t1k_heap(vm, heap, sizeof heap);
#endif
	for (;;) {
		int r;

		t1k_output(vm, out, sizeof out);
		r = t1k_run(vm);
		fwrite(out, 1, t1k_output_len(vm), stdout);
		if (r == T1K_DONE) {
			fflush(stdout);
			t1k_stats(vm);
			return 0;
		}
		if (r == T1K_ERROR) {
			fflush(stdout);
			fprintf(stderr, "error: %s\n", t1k_error(vm));
			t1k_stats(vm);
			return 1;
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

#endif /* T1K_IMPLEMENTATION */
