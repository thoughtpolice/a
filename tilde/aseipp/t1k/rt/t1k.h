// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

/*
 * The runtime of T1K's threaded VM (docs/vm.md, docs/design.md section 6).
 *
 * The runtime is three files, which t1k makes part of every C file it
 * writes: this header (the types and the host interface, which a program's
 * own header repeats for its host), heap.c (the heap and its collector),
 * then, after the program's tables, vm.c (the VM loop, with only the
 * opcodes the program uses). All of it is static in the program.
 *
 * The runtime needs nothing from the C library but memcpy, memset and
 * strlen, and never allocates: the host provides the context, whose size
 * the compiler computed, and for a program that allocates, the heap.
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

/* What a type descriptor describes. */
enum { T1K_KIND_STRUCT = 0, T1K_KIND_ARRAY = 1, T1K_KIND_OTHER = 2, T1K_KIND_ARENA = 3 };

/*
 * An arena, a local instance: its header, the bytes it has handed out,
 * then its bytes from T1K_ARENA_DATA on, which hold blocks laid out as the
 * heap's (heap.c), so that the collector can walk them.
 */
#define T1K_ARENA_DATA ((sizeof(void *) + 4 + 7) / 8 * 8)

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
	uint32_t kind;		/* T1K_KIND_STRUCT, T1K_KIND_ARRAY or T1K_KIND_OTHER */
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

/* What the instruction at offset pc reads, for its message ("field x"). */
typedef struct {
	uint32_t pc;
	const char *what;
} t1k_note;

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

/* The heap (heap.c). */
typedef struct t1k_block t1k_block;

typedef struct {
	unsigned char *lo, *hi;	/* the blocks */
	unsigned char *starts;	/* a bit per granule: where blocks start */
	t1k_block **stack;	/* the mark stack */
	size_t stack_cap, stack_len;
	int overflow;
	t1k_block *free;
	size_t used;		/* bytes in blocks in use */
	size_t since;		/* bytes allocated since the last collection */
	size_t budget;		/* what since may reach before the next one */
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
	/* The status exit gave, else 0. */
	int exit;

	/* The error port: where write-error-byte writes, if the host gave one. */
	uint8_t *eout;
	size_t eout_cap, eout_len;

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

/* Where write-error-byte writes (standard error, for the hosted main); with
 * none, what it writes is dropped. */
static inline void
t1k_error_output(t1k_vm *vm, uint8_t *buf, size_t cap)
{
	vm->eout = buf;
	vm->eout_cap = cap;
	vm->eout_len = 0;
}

static inline size_t
t1k_error_output_len(const t1k_vm *vm)
{
	return vm->eout_len;
}

/* After T1K_DONE: the status the program gave exit, else 0. */
static inline int
t1k_exit_status(const t1k_vm *vm)
{
	return vm->exit;
}

static inline const char *
t1k_error(const t1k_vm *vm)
{
	return vm->error;
}

/* After T1K_YIELD: whether the program needs input, room for output (on
 * either output port), or yielded of its own accord. */
static inline int
t1k_wait(const t1k_vm *vm)
{
	return vm->wait;
}

/*
 * The heap, for a program that allocates, is heap.c's: t1k_heap gives it a
 * region (the host calls the program's prefix_heap after starting it),
 * t1k_alloc allocates, t1k_collect collects.
 */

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
