// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

/*
 * The heap of compiled T1K programs: an allocator over a region the host
 * provides (t1k_heap, which a compiled program offers its host as
 * prefix_heap), and a precise, non-moving mark-and-sweep collector
 * (docs/vm.md, "The heap").
 *
 * Not compiled on its own: t1k makes it part of every C file it writes,
 * after t1k.h.
 *
 * The region holds, in order: a bitmap with one bit per 8-byte granule
 * telling where blocks start, the mark stack, then the blocks. A block is
 * a 16-byte header (its size, whether it is in use or marked, and the
 * descriptor of what it holds) followed by its contents: one instance (a
 * structure or an array view), or the storage of an array, `count`
 * elements of the array type's element.
 *
 * Objects never move, because compiled code holds pointers into them (an
 * array view's data, an embedded instance). Any pointer into a block keeps
 * it alive: the bitmap finds the block's start.
 *
 * The roots are exact: every cell of the object stack is a reference, and
 * each frame's reference slots and instances are listed in its function's
 * entry. Static data cannot point into the heap, since it is read-only.
 * Marking uses an explicit stack; when it overflows, the heap is scanned
 * for marked blocks with unmarked children until none remain, so a long
 * list never exhausts the C stack.
 */


/*
 * Under AddressSanitizer, the contents of free blocks are poisoned, so
 * that a program touching an object the collector freed traps at once.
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

#define T1K_GRANULE 8
#define T1K_HDR 16
/* The least a program allocates between two collections. */
#define T1K_MIN_BUDGET ((size_t)1 << 20)

enum {
	T1K_USED = 1,
	T1K_MARK = 2,
	T1K_STORAGE = 4,
	T1K_FLAGS = 3
};

struct t1k_block {
	uint32_t size;		/* in granules, the header included */
	uint32_t info;		/* the flags, then the element count */
	union {
		const t1k_type *type;	/* in use: the descriptor */
		t1k_block *next;	/* free: the next free block */
	} u;
};

static size_t
granules(size_t bytes)
{
	return (bytes + T1K_GRANULE - 1) / T1K_GRANULE;
}

static void
set_start(t1k_heap_state *h, unsigned char *p, int on)
{
	size_t g = (size_t)(p - h->lo) / T1K_GRANULE;

	if (on) {
		h->starts[g / 8] |= (unsigned char)(1u << (g % 8));
	} else {
		h->starts[g / 8] &= (unsigned char)~(1u << (g % 8));
	}
}

static t1k_block *
next_block(t1k_block *b)
{
	return (t1k_block *)((unsigned char *)b + (size_t)b->size * T1K_GRANULE);
}

static void
t1k_heap(t1k_vm *vm, void *buf, size_t size)
{
	t1k_heap_state *h = &vm->heap;
	unsigned char *p = (unsigned char *)buf;
	size_t skip = (size_t)((uintptr_t)p % T1K_GRANULE), map, stack, n;
	t1k_block *b;

	memset(h, 0, sizeof *h);
	if (size < skip + 1024) {
		return;
	}
	p += skip ? T1K_GRANULE - skip : 0;
	size -= skip ? T1K_GRANULE - skip : 0;
	/* One bit per granule of what follows, and a mark stack of 1/64. */
	map = granules(size / (T1K_GRANULE * 8) + 1) * T1K_GRANULE;
	stack = granules(size / 64) * T1K_GRANULE;
	h->starts = p;
	h->stack = (t1k_block **)(void *)(p + map);
	h->stack_cap = stack / sizeof(t1k_block *);
	h->lo = p + map + stack;
	n = (size - map - stack) / T1K_GRANULE;
	h->hi = h->lo + n * T1K_GRANULE;
	memset(h->starts, 0, map);
	b = (t1k_block *)(void *)h->lo;
	unpoison(b, n * T1K_GRANULE);
	b->size = (uint32_t)n;
	b->info = 0;
	b->u.next = 0;
	h->free = b;
	h->budget = T1K_MIN_BUDGET;
	set_start(h, h->lo, 1);
	poison((unsigned char *)b + T1K_HDR, n * T1K_GRANULE - T1K_HDR);
}

/* The block holding an address in the heap, or null. */
static t1k_block *
block_of(t1k_heap_state *h, const void *v)
{
	const unsigned char *p = (const unsigned char *)v;
	size_t g;

	if (p < h->lo || p >= h->hi) {
		return 0;
	}
	g = (size_t)(p - h->lo) / T1K_GRANULE;
	for (;;) {
		if (h->starts[g / 8] & (1u << (g % 8))) {
			t1k_block *b = (t1k_block *)(void *)(h->lo + g * T1K_GRANULE);

			return (b->info & T1K_USED) ? b : 0;
		}
		if (g == 0) {
			return 0;
		}
		g--;
	}
}

static void
mark_ptr(t1k_heap_state *h, const void *v)
{
	t1k_block *b = block_of(h, v);

	if (!b || (b->info & T1K_MARK)) {
		return;
	}
	b->info |= T1K_MARK;
	if (h->stack_len < h->stack_cap) {
		h->stack[h->stack_len++] = b;
	} else {
		h->overflow = 1;
	}
}

static void
mark_slots(t1k_heap_state *h, const unsigned char *p, const t1k_span *s, uint32_t n)
{
	uint32_t i, j;

	for (i = 0; i < n; i++) {
		for (j = 0; j < s[i].count; j++) {
			void *v;

			memcpy(&v, p + s[i].off + (size_t)j * s[i].stride, sizeof v);
			mark_ptr(h, v);
		}
	}
}

static void scan_block(t1k_heap_state *h, const t1k_block *b);

/*
 * The references in an instance: an array view's data, a structure's
 * reference slots and, recursively, those of its embedded instances (as
 * deep as the embedding of types), or those of the blocks an arena holds.
 */
static void
mark_instance(t1k_heap_state *h, const unsigned char *p, const t1k_type *d)
{
	uint32_t i, j;

	if (d->kind == T1K_KIND_ARRAY) {
		mark_ptr(h, ((const t1k_array *)(const void *)p)->data);
		return;
	}
	if (d->kind == T1K_KIND_ARENA) {
		const unsigned char *b = p + T1K_ARENA_DATA;
		uint32_t used;

		memcpy(&used, p + sizeof(void *), sizeof used);
		while (b < p + T1K_ARENA_DATA + used) {
			scan_block(h, (const t1k_block *)(const void *)b);
			b += (size_t)((const t1k_block *)(const void *)b)->size * T1K_GRANULE;
		}
		return;
	}
	mark_slots(h, p, d->spans, d->nspans);
	for (i = 0; i < d->ninits; i++) {
		const t1k_init *e = &d->inits[i];

		for (j = 0; j < e->count; j++) {
			mark_instance(h, p + e->off + (size_t)j * e->stride, e->type);
		}
	}
}

static void
scan_block(t1k_heap_state *h, const t1k_block *b)
{
	const unsigned char *p = (const unsigned char *)b + T1K_HDR;
	const t1k_type *d = b->u.type;
	uint32_t count = b->info >> 3, i;

	if (!(b->info & T1K_STORAGE)) {
		mark_instance(h, p, d);
	} else if (d->eflags & T1K_ELEM_REFS) {
		for (i = 0; i < count; i++) {
			void *v;

			memcpy(&v, p + (size_t)i * sizeof v, sizeof v);
			mark_ptr(h, v);
		}
	} else if (d->eflags & T1K_ELEM_INSTANCES) {
		for (i = 0; i < count; i++) {
			mark_instance(h, p + (size_t)i * d->esize, d->elem);
		}
	}
}

static void
drain(t1k_heap_state *h)
{
	while (h->stack_len) {
		scan_block(h, h->stack[--h->stack_len]);
	}
}

static void
mark_frame(t1k_heap_state *h, const t1k_vm *vm, uint32_t f, uint32_t fp)
{
	const t1k_fn *fn = &vm->fns[f];
	const unsigned char *base = vm->fs + fp;
	uint32_t i, j;

	mark_slots(h, base, fn->spans, fn->nspans);
	for (i = 0; i < fn->ninits; i++) {
		const t1k_init *e = &fn->inits[i];

		for (j = 0; j < e->count; j++) {
			mark_instance(h, base + e->off + (size_t)j * e->stride, e->type);
		}
	}
}

static void
t1k_collect(t1k_vm *vm)
{
	t1k_heap_state *h = &vm->heap;
	t1k_block *b, *prev = 0, **tail = &h->free;
	uint32_t i;

	if (!h->lo) {
		return;
	}
	h->collections++;
	/* Mark from the roots. */
	for (i = 0; i < vm->osp; i++) {
		mark_ptr(h, vm->os[i]);
	}
	mark_frame(h, vm, vm->fn, vm->fp);
	for (i = 0; i < vm->rsp; i++) {
		mark_frame(h, vm, vm->rs[i].fn, vm->rs[i].fp);
	}
	/* Output of print not written yet may be a string's bytes. */
	if (vm->pend_len) {
		mark_ptr(h, vm->pend);
	}
	drain(h);
	while (h->overflow) {
		h->overflow = 0;
		h->rescans++;
		b = (t1k_block *)(void *)h->lo;
		for (; (unsigned char *)b < h->hi; b = next_block(b)) {
			if ((b->info & (T1K_USED | T1K_MARK)) == (T1K_USED | T1K_MARK)) {
				scan_block(h, b);
				drain(h);
			}
		}
	}
	/* Sweep: free what is unmarked, merge neighbouring free blocks. */
	h->used = 0;
	h->free = 0;
	for (b = (t1k_block *)(void *)h->lo; (unsigned char *)b < h->hi; b = next_block(b)) {
		if ((b->info & T1K_USED) && (b->info & T1K_MARK)) {
			b->info &= ~(uint32_t)T1K_MARK;
			h->used += (size_t)b->size * T1K_GRANULE;
			prev = 0;
			continue;
		}
		b->info = 0;
		/* Free contents, and the header of a block merged into the
		 * previous one, are poisoned. */
		poison((unsigned char *)b + T1K_HDR, (size_t)b->size * T1K_GRANULE - T1K_HDR);
		if (prev) {
			prev->size += b->size;
			set_start(h, (unsigned char *)b, 0);
			poison(b, T1K_HDR);
			b = prev;
		} else {
			b->u.next = 0;
			*tail = b;
			tail = &b->u.next;
			prev = b;
		}
	}
	/* The next collection once as much is allocated as is now live, so
	 * that collecting costs in proportion to allocating, and the heap a
	 * program touches stays a few times what it keeps alive, however
	 * large the region its host gave. */
	h->since = 0;
	h->budget = h->used > T1K_MIN_BUDGET ? h->used : T1K_MIN_BUDGET;
}

/*
 * Allocates bytes of contents in an arena, a local instance (t1k.h): a
 * block laid out as the heap's, after those the arena holds already, so
 * that the collector can walk them; the arena is in a frame, zeroed when
 * its function was entered, and never reuses its bytes, so the contents
 * are zero. Null when the arena has no room left.
 */
static void *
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
	need = T1K_HDR + granules((size_t)bytes) * T1K_GRANULE;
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

/* First fit among the free blocks; the rest of a large block stays free. */
static void *
take(t1k_heap_state *h, size_t need, const t1k_type *type, uint32_t count, int storage)
{
	t1k_block **link, *b;

	for (link = &h->free; (b = *link) != 0; link = &b->u.next) {
		if (b->size < need) {
			continue;
		}
		if (b->size >= need + granules(T1K_HDR) + 1) {
			unsigned char *at = (unsigned char *)b + need * T1K_GRANULE;
			t1k_block *rest = (t1k_block *)(void *)at;

			unpoison(rest, T1K_HDR);
			rest->size = b->size - (uint32_t)need;
			rest->info = 0;
			rest->u.next = b->u.next;
			set_start(h, (unsigned char *)rest, 1);
			b->size = (uint32_t)need;
			*link = rest;
		} else {
			*link = b->u.next;
		}
		b->info = T1K_USED | (storage ? T1K_STORAGE : 0) | (count << 3);
		b->u.type = type;
		h->used += (size_t)b->size * T1K_GRANULE;
		unpoison((unsigned char *)b + T1K_HDR, (size_t)b->size * T1K_GRANULE - T1K_HDR);
		memset((unsigned char *)b + T1K_HDR, 0, (size_t)b->size * T1K_GRANULE - T1K_HDR);
		return (unsigned char *)b + T1K_HDR;
	}
	return 0;
}

static void *
t1k_alloc(t1k_vm *vm, const t1k_type *type, uint32_t count, size_t bytes, int storage)
{
	t1k_heap_state *h = &vm->heap;
	size_t need = granules(T1K_HDR) + granules(bytes);
	void *p;

	if (!h->lo || count >= (1u << 29) || need >= ((size_t)1 << 32)) {
		return 0;
	}
	if (h->since >= h->budget) {
		t1k_collect(vm);
	}
	p = take(h, need, type, count, storage);
	if (!p) {
		t1k_collect(vm);
		p = take(h, need, type, count, storage);
	}
	if (p) {
		h->since += need * T1K_GRANULE;
	}
	return p;
}
