// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

/*
 * The runtime of T1K's register VM (docs/vm.md, docs/design.md section 6).
 *
 * The runtime is four files, which t1k makes part of every C file it
 * writes: this header (the types and the host interface, which a
 * program's own header repeats for its host, and, in the C file only,
 * under T1K_RUNTIME, what the collectors share: the blocks of the heap,
 * arenas, walking what objects refer to); for a program that allocates,
 * its collectors, gc_portable.c (in a block of memory the host gives,
 * needing nothing of the system) and gc_c4.c (concurrent, in memory it
 * maps, on Linux, docs/gc.md); then, after the program's tables, vm.c (the
 * VM loop, with only the opcodes the program uses). All of it is static: a
 * program's file exports only its descriptor (prefix_program).
 *
 * The runtime with the portable collector needs nothing from the C
 * library but memcpy, memset and strlen, and never allocates: the host
 * provides the context, whose size the compiler computed, and the block.
 */

#ifndef T1K_H
#define T1K_H

#include <stddef.h>
#include <stdint.h>
#include <string.h>

/*
 * The version of this interface: a program's header and the runtime it
 * was compiled with must agree, which the preprocessor checks for a host
 * that includes the headers of several programs, and t1k_init for one
 * that is given a program's descriptor.
 */
#define T1K_ABI 4

/* What t1k_run returns. */
enum { T1K_DONE = 0, T1K_YIELD = 1, T1K_ERROR = 2, T1K_RUNNING = 3 };

/*
 * Why a program yielded, what t1k_wait returns: it needs input; room for
 * output, on either output port; it yielded of its own accord; the host
 * interrupted it (t1k_interrupt); its run took the steps it was allowed
 * (t1k_budget).
 */
enum {
	T1K_WAIT_NONE = 0, T1K_WAIT_INPUT = 1, T1K_WAIT_OUTPUT = 2, T1K_WAIT_YIELD = 3,
	T1K_WAIT_INTERRUPT = 4, T1K_WAIT_BUDGET = 5
};

/* Why a program failed, what t1k_error_code returns beside the message. */
enum {
	T1K_ERR_NONE = 0,
	T1K_ERR_FAIL = 1,	/* the program failed (fail), with a message of its own */
	T1K_ERR_BOUNDS = 2,	/* an index or a sub-array out of bounds */
	T1K_ERR_UNINIT = 3,	/* reading an uninitialized reference */
	T1K_ERR_ARITH = 4,	/* std::int overflow, division by zero, a negative shift */
	T1K_ERR_LENGTH = 5,	/* an array of negative length */
	T1K_ERR_CASE = 6,	/* no case for the type of an object */
	T1K_ERR_ARENA = 7,	/* an arena exhausted */
	T1K_ERR_MEMORY = 8,	/* the heap is full */
	T1K_ERR_NO_HEAP = 9,	/* allocating with no heap */
	T1K_ERR_INPUT = 10,	/* reading past the end of the input */
	T1K_ERR_EXIT = 11,	/* an exit status out of range */
	T1K_ERR_EXTERN = 12,	/* calling an extern the host gave no function for */
	T1K_ERR_BUG = 13,	/* unreachable code reached: a compiler bug */
	T1K_ERR_STATE = 14	/* running a program not started, or finished with */
};

/*
 * What t1k_init and t1k_start return: done; or why not: the kind of heap
 * is not in this program (the concurrent collector off Linux), or the
 * system refused it; the region is too small; the program was compiled
 * with another version of the runtime; there is no such entry point; the
 * context was not initialized, or was finished with.
 */
enum {
	T1K_OK = 0, T1K_HEAP_UNAVAILABLE = 1, T1K_HEAP_TOO_SMALL = 2, T1K_BAD_ABI = 3, T1K_BAD_ENTRY = 4,
	T1K_BAD_STATE = 5
};

typedef struct t1k_type t1k_type;

/* Instances at offset off: count of them, stride bytes apart. */
typedef struct {
	uint32_t off;
	const t1k_type *type;
	uint32_t count;
	uint32_t stride;
} t1k_inst;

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
 * heap's (t1k_block), so that the collectors can walk them.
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
	const t1k_inst *inits;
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
 * A compiled function: where its code starts, in words; the size of its
 * window of object slots, which the collectors look at; its frame of bytes,
 * for local instances and arrays, the instances in it (whose headers are
 * written on entry) and its reference slots.
 */
typedef struct {
	uint32_t code;
	uint32_t nr;
	uint32_t frame;
	uint32_t ninits;
	const t1k_inst *inits;
	uint32_t nspans;
	const t1k_span *spans;
} t1k_fn;

/* What the instruction at offset pc reads, for its message ("field x"). */
typedef struct {
	uint32_t pc;
	const char *what;
} t1k_note;

/* From offset pc on, the code is function fn's, inlined into the one it is
in, or that one's own again (t1k_origin_at). */
typedef struct {
	uint32_t pc;
	uint32_t fn;
} t1k_origin;

/* A return-stack entry: where to resume, the caller's windows of object
and word slots, and its frame of bytes. The caller is the function the
code to resume is in (t1k_fn_at). */
typedef struct {
	const uint32_t *pc;
	void **R;
	uint64_t *W;
	uint32_t fp;
} t1k_ret;

/* The unit of the frame stack, aligned for anything a frame holds. */
typedef union {
	uint64_t u;
	void *p;
} t1k_cell;

/*
 * The heap of a program that allocates, which its host chooses when it
 * initializes the context (t1k_config): none; a region of memory it gives,
 * which the portable collector manages (gc_portable.c), needing nothing of
 * the system; or the system's memory, which the concurrent collector maps
 * and manages with threads of its own (gc_c4.c, Linux).
 */
enum { T1K_HEAP_NONE = 0, T1K_HEAP_REGION = 1, T1K_HEAP_SYSTEM = 2 };

/*
 * The heap's flags: for tests, check it after every collection; the region
 * is zero already (from calloc, or fresh from the system), so that the
 * portable collector need not clear its tables in it, which would touch
 * some 5% of it at once.
 */
enum { T1K_HEAP_VERIFY = 1, T1K_HEAP_ZEROED = 2 };

/*
 * When the concurrent collector moves objects: while the program runs; or,
 * for tests, in its pauses, after marking while the program runs; or
 * everything in pauses, with no threads of its own.
 */
enum { T1K_HEAP_CONCURRENT = 0, T1K_HEAP_MARKING = 1, T1K_HEAP_STOPPED = 2 };

typedef struct {
	int kind;		/* T1K_HEAP_NONE, T1K_HEAP_REGION or T1K_HEAP_SYSTEM */
	/* T1K_HEAP_REGION: the region, which stays the heap's until t1k_fini. */
	void *buf;
	size_t size;
	/*
	 * T1K_HEAP_SYSTEM, each 0 for what the system allows: the most bytes
	 * the heap may hold (seven eighths of the memory the process may use,
	 * from its cgroup); the address space it reserves (eight times that
	 * memory, 64 GiB to 64 TiB, and twice the limit at least); the
	 * collector's threads (a quarter of the processors the process may
	 * use, 1 to 16); and when it moves objects (T1K_HEAP_CONCURRENT).
	 */
	size_t limit;
	size_t reserve;
	unsigned workers;
	int mode;
	/* Both: T1K_HEAP_VERIFY and T1K_HEAP_ZEROED; and, for tests, a
	 * collection every stress allocations (0: only when it is time). */
	unsigned flags;
	unsigned stress;
} t1k_heap_config;

/* What a program's heap has been through (t1k_stats). */
typedef struct {
	size_t collections;	/* collections (cycles) started */
	size_t minor;		/* of them, of the young generation alone */
	size_t live;		/* bytes live after the last that marked */
	size_t in_use;		/* bytes of memory the heap holds */
	size_t limit;		/* what it may hold */
	size_t moved;		/* bytes moved, in all */
	size_t pauses;		/* times the program was stopped */
	uint64_t pause_ns;	/* for how long, in all (0 without a clock) */
	uint64_t pause_max_ns;	/* and at most */
	size_t stalls;		/* allocations that waited for a cycle */
	uint64_t stall_ns;	/* for how long, in all */
	unsigned workers;	/* the collector's threads */
	/* What the concurrent collector found the system allows: the memory
	 * and processors the process may use, and the address space it
	 * reserved. */
	size_t memory;
	unsigned cpus;
	size_t reserve;
} t1k_heap_stats;

/*
 * The portable collector's heap (gc_portable.c), in the region: an old
 * generation from lo up to old_top, then free memory, then the young one
 * from young to hi: eden, where the program allocates up to eden_top, and
 * two survivor spaces of surv_size bytes, the one in use (from) filled to
 * from_top. Beside it, in the region too: where blocks start and which
 * are live (a bit per granule), what a full collection counts to compact,
 * for each card of the old generation (64 granules) the block its first
 * granule is in, the mark stack, and a byte per card the program may have
 * stored a reference to the young generation in, which the VM's write
 * barrier sets for any address from card_base on, card_len bytes.
 */
typedef struct {
	unsigned char *lo, *hi;
	unsigned char *old_top, *young, *eden_top, *eden_end;
	unsigned char *surv[2];
	size_t surv_size;
	int from;
	unsigned char *from_top;
	uint64_t *starts, *marks;
	uint32_t *prefix, *first;
	unsigned char **stack;
	size_t stack_cap, stack_len;
	int overflow;
	unsigned char *cards, *card_base;
	size_t card_len;
	unsigned flags, stress;
	size_t ticks, forced;
	size_t collections, minor, moved, live, rescans;
} t1k_portable;

/* The concurrent collector's heap (gc_c4.c, docs/gc.md). */
typedef struct t1k_c4 t1k_c4;

typedef struct t1k_vm t1k_vm;

/*
 * What a host chooses for a program, once, when it initializes its
 * context (t1k_init): a pointer of its own, which every extern function
 * receives; the functions the program calls (extern), a structure of
 * pointers to them laid out as the program's header says (prefix_externs),
 * or null, as any of them may be, which fails the program when it calls
 * one; and its heap.
 */
typedef struct {
	void *user;
	const void *externs;
	t1k_heap_config heap;
} t1k_config;

/*
 * A compiled program, as its C file describes it (prefix_program), so
 * that one host can run any program through the same calls: the version
 * of the runtime it was compiled with; its prefix; the size of its context
 * (prefix_ctx, which starts with its t1k_vm); the names of its entry
 * points, by index, which t1k_start takes; the C names of its externs, in
 * the order of prefix_externs; the names of its functions, which
 * t1k_error_function gives; whether it allocates, needing a heap; and the
 * runtime's functions, which the calls below go through.
 */
typedef struct {
	unsigned abi;
	const char *name;
	size_t ctx_size;
	uint32_t nentries;
	const char *const *entries;
	uint32_t nexterns;
	const char *const *externs;
	uint32_t nfns;
	const char *const *fns;
	int allocates;
	int (*init)(t1k_vm *vm, const t1k_config *config);
	int (*start)(t1k_vm *vm, uint32_t entry);
	int (*run)(t1k_vm *vm);
	void (*stats)(const t1k_vm *vm, t1k_heap_stats *stats);
	void (*fini)(t1k_vm *vm);
} t1k_program;

/* The requests the program answers at its next step (vm->signal): the
 * concurrent collector's, to stop for a pause, and the host's. */
enum { T1K_SIGNAL_SAFEPOINT = 1, T1K_SIGNAL_INTERRUPT = 2 };

/*
 * The machine, which starts a program's context: what follows is the
 * runtime's, which the host reads and writes only through the calls below.
 */
struct t1k_vm {
	/* The program, and what its host chose for it (t1k_config). */
	const t1k_program *program;
	void *user;
	const void *externs;

	/* The ports. */
	const uint8_t *in;
	size_t in_len;
	int in_end;
	uint8_t *out;
	size_t out_cap, out_len;

	/*
	 * The slots, of objects and of 64-bit words; the return stack; the
	 * frames of bytes. Where the running function's windows of slots
	 * start, the depth of the return stack, its frame and the end of the
	 * frames, and where it stopped (in words of code): the instructions
	 * keep the windows, the depth and where they are in registers, and
	 * write them here when they stop, or when the collector may look; the
	 * frames, which only CALLF and RETF change, stay here.
	 */
	void **os;
	uint64_t *ws;
	t1k_ret *rs;
	unsigned char *fs;
	uint32_t ro, wo, rsp, fp, fsp, pc;
	/* The object slots the context has. */
	uint32_t nos;

	/* The code, and the functions: the one running is the one the code at
	 * pc is in. */
	const uint32_t *code;
	const t1k_fn *fns;

	/*
	 * The heap the host chose (T1K_HEAP_*): the portable collector's, or
	 * the concurrent one's, with what its write and load barriers ask of
	 * the VM: whether it marks, so that the program logs what it
	 * overwrites; whether objects move, so that it forwards old addresses
	 * it reads.
	 */
	int heap_kind;
	t1k_portable portable;
	t1k_c4 *c4;
	int marking;
	int relocating;

	/*
	 * Steps (calls and backward jumps): what other threads ask of the
	 * program at its next one (T1K_SIGNAL_*), atomically; how many this
	 * run may still take, and how many each may (0: no limit); how many
	 * it has taken since it started.
	 */
	unsigned signal;
	int64_t fuel;
	uint64_t budget, steps;

	int status;
	int wait;
	/* Why it failed (T1K_ERR_*), in which function, and the message. */
	int error_code;
	uint32_t error_fn;
	char error[96];
	/* The status exit gave, else 0. */
	int exit;

	/* The error port: where write-error-byte writes, if the host gave one. */
	uint8_t *eout;
	size_t eout_cap, eout_len;

	/* Objects an instruction holds while it allocates, which the
	 * collectors see. */
	void *temp[2];

	/*
	 * Output of print not yet written to the output port: up to two
	 * pieces (a string, then its newline).
	 */
	const uint8_t *pend;
	size_t pend_len;
	const uint8_t *pend2;
	size_t pend2_len;
	uint8_t pbuf[96];
};

/*
 * The host interface (docs/vm.md). The host gives the context: prefix_ctx,
 * static or allocated, or program->ctx_size bytes aligned as a pointer.
 */

/*
 * Makes the context program's, with what the host chose (config; null for
 * nothing: no user pointer, externs or heap), whatever it held: T1K_OK, or
 * why not, and the context is then as it was. It has a heap until
 * t1k_fini, and runs nothing until t1k_start.
 */
static inline int
t1k_init(t1k_vm *vm, const t1k_program *program, const t1k_config *config)
{
	return program->abi != T1K_ABI ? T1K_BAD_ABI : program->init(vm, config);
}

/*
 * Makes the program ready to run the entry point entry (an index in
 * program->entries; the program's header names them PREFIX_ENTRY_NAME), from
 * the start, as many times as the host likes: T1K_OK, or T1K_BAD_ENTRY. It
 * resets the machine: stacks, status, exit status, error, and a pending
 * interrupt; never what the host set: ports, budget, heap.
 */
static inline int
t1k_start(t1k_vm *vm, uint32_t entry)
{
	return vm->program->start(vm, entry);
}

/* Runs until the program ends (T1K_DONE), fails (T1K_ERROR) or suspends
 * (T1K_YIELD, and t1k_wait says why). */
static inline int
t1k_run(t1k_vm *vm)
{
	return vm->program->run(vm);
}

/* What the heap has been through, as of now. */
static inline void
t1k_stats(const t1k_vm *vm, t1k_heap_stats *stats)
{
	vm->program->stats(vm, stats);
}

/* Ends the heap: the concurrent collector's threads end and its memory
 * goes back, and the host has its region back. The context may then be
 * initialized again. */
static inline void
t1k_fini(t1k_vm *vm)
{
	vm->program->fini(vm);
}

/* The index of program's entry point name, for t1k_start, or -1. */
static inline int
t1k_entry(const t1k_program *program, const char *name)
{
	uint32_t i;

	for (i = 0; i < program->nentries; i++) {
		if (strcmp(program->entries[i], name) == 0) {
			return (int)i;
		}
	}
	return -1;
}

/*
 * The most steps (calls and backward jumps, of which every loop takes one
 * per turn) each run takes before it yields with T1K_WAIT_BUDGET; 0, no
 * limit. A program runs the same steps whatever its budget: only where it
 * stops for the host changes.
 */
static inline void
t1k_budget(t1k_vm *vm, uint64_t steps)
{
	vm->budget = steps;
}

/* The steps the program has taken since it started. */
static inline uint64_t
t1k_steps(const t1k_vm *vm)
{
	return vm->steps;
}

/*
 * Asks the program to stop at its next step, where t1k_run returns
 * T1K_YIELD with T1K_WAIT_INTERRUPT; if it is not running, at its next
 * run's first step. From any thread, or a signal handler.
 */
static inline void
t1k_interrupt(t1k_vm *vm)
{
#if defined __GNUC__
	__atomic_fetch_or(&vm->signal, (unsigned)T1K_SIGNAL_INTERRUPT, __ATOMIC_RELAXED);
#else
	*(volatile unsigned *)&vm->signal |= T1K_SIGNAL_INTERRUPT;
#endif
}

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

/* Where write-byte and print write next, from the start of buf. */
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

/* After T1K_YIELD: why the program suspended (T1K_WAIT_*). */
static inline int
t1k_wait(const t1k_vm *vm)
{
	return vm->wait;
}

/* After T1K_DONE: the status the program gave exit, else 0. */
static inline int
t1k_exit_status(const t1k_vm *vm)
{
	return vm->exit;
}

/* After T1K_ERROR: why (T1K_ERR_*), the message, the same as the
 * interpreter's for the same failure, and where: the function, and the
 * offset in words of the instruction that failed in the code (the C
 * file's listing says which). */
static inline int
t1k_error_code(const t1k_vm *vm)
{
	return vm->error_code;
}

static inline const char *
t1k_error(const t1k_vm *vm)
{
	return vm->error;
}

static inline const char *
t1k_error_function(const t1k_vm *vm)
{
	return vm->error_code && vm->error_code != T1K_ERR_STATE && vm->error_fn < vm->program->nfns
	    ? vm->program->fns[vm->error_fn] : "";
}

static inline uint32_t
t1k_error_offset(const t1k_vm *vm)
{
	return vm->pc;
}

#ifdef T1K_RUNTIME
/* ------------------------------------------------------------------ */
/* What the collectors share (in the program's C file only) */

/*
 * Under AddressSanitizer, what a collector frees or leaves behind is
 * poisoned, so that a program touching it traps at once.
 */
#if defined __SANITIZE_ADDRESS__
#define T1K_ASAN 1
#elif defined __has_feature
#if __has_feature(address_sanitizer)
#define T1K_ASAN 1
#endif
#endif
#ifdef T1K_ASAN
/*
 * AddressSanitizer's interface (sanitizer/asan_interface.h), declared here
 * because not every compiler that links its runtime has the header on its
 * include path.
 */
void __asan_poison_memory_region(void const volatile *addr, size_t size);
void __asan_unpoison_memory_region(void const volatile *addr, size_t size);
#define poison(p, n) __asan_poison_memory_region((p), (n))
#define unpoison(p, n) __asan_unpoison_memory_region((p), (n))
#else
#define poison(p, n) ((void)(p), (void)(n))
#define unpoison(p, n) ((void)(p), (void)(n))
#endif

/*
 * A block of the heap: a 16-byte header, then its contents, one instance
 * or the storage of an array's elements. The header says the block's size
 * in granules of 8 bytes, the header included; its flags and, for
 * storage, the number of elements; and its descriptor (or, in a copy a
 * collector left behind, where the block went). Any pointer into a block
 * keeps it alive, and a collector finds its start by a bitmap with a bit
 * per granule.
 */
#define T1K_GRANULE 8
#define T1K_HDR 16
/* The cards of the portable collector's write barrier: 512 bytes each. */
#define T1K_CARD_SHIFT 9

enum {
	T1K_USED = 1,
	T1K_FORWARDED = 2,	/* a copy left behind: u.to says where it went */
	T1K_STORAGE = 4
};

typedef struct t1k_block {
	uint32_t size;
	uint32_t info;		/* the flags, then the element count */
	union {
		const t1k_type *type;
		unsigned char *to;
	} u;
} t1k_block;

static inline size_t
t1k_granules(size_t bytes)
{
	return (bytes + T1K_GRANULE - 1) / T1K_GRANULE;
}

/* The bits [a, b) of a word, 0 <= a <= b <= 64. */
static inline uint64_t
t1k_mask(unsigned a, unsigned b)
{
	uint64_t hi = b >= 64 ? ~(uint64_t)0 : (((uint64_t)1 << b) - 1);
	uint64_t lo = a >= 64 ? ~(uint64_t)0 : (((uint64_t)1 << a) - 1);

	return hi & ~lo;
}

static inline int
t1k_bit(const uint64_t *m, size_t i)
{
	return (int)((m[i / 64] >> (i % 64)) & 1);
}

/* The last bit set in m at or before i, and at or after stop, a multiple
 * of 64; (size_t)-1 if none. */
static inline size_t
t1k_last_bit(const uint64_t *m, size_t i, size_t stop)
{
	size_t w;

	for (w = i / 64;; w--) {
		uint64_t x = __atomic_load_n(&m[w], __ATOMIC_RELAXED);

		if (w == i / 64) {
			x &= t1k_mask(0, (unsigned)(i % 64) + 1);
		}
		if (x) {
			return w * 64 + 63 - (size_t)__builtin_clzll(x);
		}
		if (w * 64 <= stop) {
			return (size_t)-1;
		}
	}
}

/*
 * Allocates bytes of contents in an arena, a local instance (above): a
 * block laid out as the heap's, after those the arena holds already, so
 * that the collectors can walk them; the arena is in a frame, zeroed when
 * its function was entered, and never reuses its bytes, so the contents
 * are zero. Null when the arena has no room left.
 */
static inline void *
t1k_arena_alloc(unsigned char *arena, const t1k_type *type, uint32_t count, uint64_t bytes,
    int storage)
{
	const t1k_type *d;
	uint32_t used;
	uint64_t cap, need;
	t1k_block *b;

	memcpy(&d, arena, sizeof d);
	memcpy(&used, arena + sizeof(void *), sizeof used);
	cap = d->size - T1K_ARENA_DATA;
	if (bytes > cap) {
		return 0;
	}
	need = T1K_HDR + t1k_granules((size_t)bytes) * T1K_GRANULE;
	if (need > cap - used) {
		return 0;
	}
	b = (t1k_block *)(void *)(arena + T1K_ARENA_DATA + used);
	b->size = (uint32_t)(need / T1K_GRANULE);
	b->info = T1K_USED | (storage ? T1K_STORAGE : 0) | (count << 3);
	b->u.type = type;
	used += (uint32_t)need;
	memcpy(arena + sizeof(void *), &used, sizeof used);
	return (unsigned char *)b + T1K_HDR;
}

/*
 * What objects refer to, given to a visitor with the collector's context:
 * the address of each reference slot. An instance's: an array view's
 * data, a structure's slots and those of the instances it embeds, the
 * blocks an arena holds; a block's; the roots: the object slots of every
 * frame's window, every frame of bytes (its slots, instances and arenas),
 * the objects an instruction holds while it allocates, and print's pending
 * output, which may be a string's bytes.
 */
typedef void t1k_visit(void *cx, unsigned char *slot);

static inline void t1k_refs_block(void *cx, t1k_block *b, t1k_visit *f);

static inline void
t1k_refs_spans(void *cx, unsigned char *p, const t1k_span *s, uint32_t n, t1k_visit *f)
{
	uint32_t i, j;

	for (i = 0; i < n; i++) {
		for (j = 0; j < s[i].count; j++) {
			f(cx, p + s[i].off + (size_t)j * s[i].stride);
		}
	}
}

static inline void
t1k_refs_instance(void *cx, unsigned char *p, const t1k_type *d, t1k_visit *f)
{
	uint32_t i, j;

	if (d->kind == T1K_KIND_ARRAY) {
		f(cx, p + offsetof(t1k_array, data));
		return;
	}
	if (d->kind == T1K_KIND_ARENA) {
		unsigned char *b = p + T1K_ARENA_DATA;
		uint32_t used;

		memcpy(&used, p + sizeof(void *), sizeof used);
		while (b < p + T1K_ARENA_DATA + used) {
			t1k_refs_block(cx, (t1k_block *)(void *)b, f);
			b += (size_t)((t1k_block *)(void *)b)->size * T1K_GRANULE;
		}
		return;
	}
	t1k_refs_spans(cx, p, d->spans, d->nspans, f);
	for (i = 0; i < d->ninits; i++) {
		const t1k_inst *e = &d->inits[i];

		for (j = 0; j < e->count; j++) {
			t1k_refs_instance(cx, p + e->off + (size_t)j * e->stride, e->type, f);
		}
	}
}

static inline void
t1k_refs_block(void *cx, t1k_block *b, t1k_visit *f)
{
	unsigned char *p = (unsigned char *)b + T1K_HDR;
	const t1k_type *d = b->u.type;
	uint32_t count = b->info >> 3, i;

	if (!(b->info & T1K_STORAGE)) {
		t1k_refs_instance(cx, p, d, f);
	} else if (d->eflags & T1K_ELEM_REFS) {
		for (i = 0; i < count; i++) {
			f(cx, p + (size_t)i * sizeof(void *));
		}
	} else if (d->eflags & T1K_ELEM_INSTANCES) {
		for (i = 0; i < count; i++) {
			t1k_refs_instance(cx, p + (size_t)i * d->esize, d->elem, f);
		}
	}
}

/* A block's references between two addresses (the visitor filters those
 * of an instance): of large array storage, only the elements there. */
static inline void
t1k_refs_block_in(void *cx, t1k_block *b, unsigned char *lo, unsigned char *hi, t1k_visit *f)
{
	unsigned char *p = (unsigned char *)b + T1K_HDR;
	const t1k_type *d = b->u.type;
	size_t count = b->info >> 3, size, i, i0, i1;

	if (!(b->info & T1K_STORAGE)) {
		t1k_refs_instance(cx, p, d, f);
		return;
	}
	if (!(d->eflags & (T1K_ELEM_REFS | T1K_ELEM_INSTANCES))) {
		return;
	}
	size = d->eflags & T1K_ELEM_REFS ? sizeof(void *) : d->esize;
	i0 = lo > p ? (size_t)(lo - p) / size : 0;
	i1 = hi > p ? ((size_t)(hi - p) + size - 1) / size : 0;
	i1 = i1 > count ? count : i1;
	for (i = i0; i < i1; i++) {
		if (d->eflags & T1K_ELEM_REFS) {
			f(cx, p + i * sizeof(void *));
		} else {
			t1k_refs_instance(cx, p + i * d->esize, d->elem, f);
		}
	}
}

static inline void
t1k_refs_frame(void *cx, t1k_vm *vm, uint32_t fn, uint32_t fp, t1k_visit *f)
{
	const t1k_fn *e = &vm->fns[fn];
	unsigned char *base = vm->fs + fp;
	uint32_t i, j;

	t1k_refs_spans(cx, base, e->spans, e->nspans, f);
	for (i = 0; i < e->ninits; i++) {
		const t1k_inst *x = &e->inits[i];

		for (j = 0; j < x->count; j++) {
			t1k_refs_instance(cx, base + x->off + (size_t)j * x->stride, x->type, f);
		}
	}
}

/*
 * The function the code at offset pc is in: the last that starts at or
 * before it, as functions are laid out in order. Neither calls nor returns
 * keep the function running anywhere; what needs it finds it, rarely.
 */
static inline uint32_t
t1k_fn_at(const t1k_vm *vm, uint32_t pc)
{
	uint32_t lo = 0, hi = vm->program->nfns;

	while (hi - lo > 1) {
		uint32_t mid = lo + (hi - lo) / 2;

		if (vm->fns[mid].code <= pc) {
			lo = mid;
		} else {
			hi = mid;
		}
	}
	return lo;
}

/* Where a caller resumes, as an offset in the code: within the caller, as
 * a call is never a function's last instruction. */
static inline uint32_t
t1k_ret_at(const t1k_vm *vm, const t1k_ret *r)
{
	return (uint32_t)(r->pc - vm->code) - 1;
}

static inline void
t1k_refs_roots(void *cx, t1k_vm *vm, t1k_visit *f)
{
	uint32_t i, end;

	/*
	 * The object slots of every frame's window, once: a callee's window
	 * starts inside its caller's, at its first argument, so the windows
	 * cover the slots from the first to the furthest end of any. Those past
	 * them are cleared, so that none holds an object across a collection:
	 * every slot, in a window or not, is null or an object, and a call
	 * need not clear the window it enters (code never reads a slot it has
	 * not written). The collectors walk the roots only while the program
	 * is stopped. Only a program that runs, or waits, has frames.
	 */
	end = 0;
	if (vm->status == T1K_RUNNING || vm->status == T1K_YIELD) {
		uint32_t fn = t1k_fn_at(vm, vm->pc);

		end = vm->ro + vm->fns[fn].nr;
		t1k_refs_frame(cx, vm, fn, vm->fp, f);
		for (i = 0; i < vm->rsp; i++) {
			const t1k_ret *r = &vm->rs[i];
			uint32_t caller = t1k_fn_at(vm, t1k_ret_at(vm, r)), e;

			e = (uint32_t)(r->R - vm->os) + vm->fns[caller].nr;
			end = e > end ? e : end;
			t1k_refs_frame(cx, vm, caller, r->fp, f);
		}
		for (i = 0; i < end; i++) {
			f(cx, (unsigned char *)&vm->os[i]);
		}
	}
	for (i = end; i < vm->nos; i++) {
		vm->os[i] = 0;
	}
	for (i = 0; i < 2; i++) {
		f(cx, (unsigned char *)&vm->temp[i]);
	}
	if (vm->pend_len) {
		f(cx, (unsigned char *)&vm->pend);
	}
}

/*
 * The calling convention of the VM's instructions: with clang (x86-64 and
 * AArch64), every register carries arguments and none is saved, so that the
 * machine's registers stay in registers from one instruction to the next and
 * an instruction saves nothing it does not use.
 */
#if defined __has_attribute && (defined __x86_64__ || defined __aarch64__)
#if __has_attribute(preserve_none)
#define T1K_CC __attribute__((preserve_none))
#endif
#endif
#ifndef T1K_CC
#define T1K_CC
#endif

/*
 * An instruction of the VM: a function that runs it, given the machine's
 * registers (the code at the instruction, the windows of object and word
 * slots, the steps the run may still take) and the instruction's first
 * word, and ends by calling the next instruction's (vm.c). The program's file lists those it uses, by opcode,
 * in t1k_ops.
 */
typedef T1K_CC int t1k_op(t1k_vm *vm, const uint32_t *pc, void **R, uint64_t *W, t1k_ret *RS,
    int64_t fuel, uint32_t ins);
#endif /* T1K_RUNTIME */

#endif /* T1K_H */
