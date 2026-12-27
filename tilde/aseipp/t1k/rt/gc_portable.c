// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

/*
 * The portable collector (docs/gc.md, "The portable collector"), for a
 * heap in a block of memory the host gives (T1K_HEAP_REGION): it needs
 * nothing of the system, no threads, no clock and no C library, and runs
 * in the allocation that needs it, the program stopped. Generational, as
 * Java's serial collector:
 *
 * - The young generation, at the top of the block: eden, where the program
 *   allocates by bumping a pointer, and two survivor spaces. A minor
 *   collection copies what lives in eden to the survivor space not in use,
 *   and what lives in the one in use, which has survived a collection
 *   already, to the old generation: Cheney's scan, with the new address of
 *   a copy left in the header of the block it was copied from. What the
 *   survivor space cannot take goes to the old generation too.
 * - The old generation, at the bottom, allocated by bumping a pointer. The
 *   program's write barrier (vm.c) marks the cards of it it stores
 *   references in; the references of a marked card into the young
 *   generation are roots of a minor collection, and a card stays marked as
 *   long as it has some.
 * - When the old generation might not take all a minor collection could
 *   promote, a full collection marks everything from the roots, then slides
 *   every live block down to the bottom, in order: the new address of a
 *   granule is the live granules before it, a count per 64 granules and a
 *   popcount, as gc_c4.c moves objects, so that headers need no forwarding
 *   word. That leaves the old generation without holes, and the young one
 *   empty, laid out again over what is free.
 * - Large blocks are allocated in the old generation.
 *
 * Any pointer into a block keeps it alive: the starts bitmap finds its
 * start. Not compiled on its own: t1k makes it part of the C file of a
 * program that allocates, after t1k.h, whose blocks it lays out.
 */

/* Every so many collections the tests' stress forces is full. */
#define T1K_PORTABLE_FULL_EVERY 8

static inline size_t
t1k_portable_granule(const t1k_portable *h, const void *p)
{
	return (size_t)((const unsigned char *)p - h->lo) / T1K_GRANULE;
}

static inline unsigned char *
t1k_portable_at(const t1k_portable *h, size_t granule)
{
	return h->lo + granule * T1K_GRANULE;
}

static inline void
t1k_portable_set(uint64_t *m, size_t i, int on)
{
	if (on) {
		m[i / 64] |= (uint64_t)1 << (i % 64);
	} else {
		m[i / 64] &= ~((uint64_t)1 << (i % 64));
	}
}

/* Sets (on) or clears bits [i, i + n). */
static void
t1k_portable_fill(uint64_t *m, size_t i, size_t n, int on)
{
	while (n) {
		unsigned a = (unsigned)(i % 64), b = n < 64 - a ? a + (unsigned)n : 64;

		if (a == 0 && b == 64) {
			m[i / 64] = on ? ~(uint64_t)0 : 0;
		} else if (on) {
			m[i / 64] |= t1k_mask(a, b);
		} else {
			m[i / 64] &= ~t1k_mask(a, b);
		}
		i += b - a;
		n -= b - a;
	}
}

static inline t1k_block *
t1k_portable_next(t1k_block *b)
{
	return (t1k_block *)(void *)((unsigned char *)b + (size_t)b->size * T1K_GRANULE);
}

/* The bytes of the survivor space in use, and the start of the other. */
static inline unsigned char *
t1k_portable_to(const t1k_portable *h)
{
	return h->surv[1 - h->from];
}

/*
 * Lays the young generation out, empty, at the top of what the old one
 * leaves free: a quarter of the heap, or half of what is free if less;
 * eden, eight tenths of it, then the two survivor spaces. The write
 * barrier marks cards up to it.
 */
static void
t1k_portable_young(t1k_portable *h)
{
	size_t heap = (size_t)(h->hi - h->lo), free = (size_t)(h->hi - h->old_top);
	size_t y = heap / 4 < free / 2 ? heap / 4 : free / 2, surv, eden;

	surv = y / 10 / T1K_GRANULE * T1K_GRANULE;
	eden = (y - 2 * surv) / T1K_GRANULE * T1K_GRANULE;
	h->young = h->hi - eden - 2 * surv;
	h->eden_top = h->young;
	h->eden_end = h->young + eden;
	h->surv[0] = h->eden_end;
	h->surv[1] = h->eden_end + surv;
	h->surv_size = surv;
	h->from = 0;
	h->from_top = h->surv[0];
	h->card_base = h->lo;
	h->card_len = (size_t)(h->young - h->lo);
}

/*
 * Lays a heap out in the region a host gives: the starts and marks
 * bitmaps, the counts a full collection compacts by, the cards, and the
 * mark stack (a 64th of the region), then the heap itself. 0 if the region
 * is too small to be worth it.
 */
static int
t1k_portable_init(t1k_vm *vm, const t1k_heap_config *c)
{
	t1k_portable *h = &vm->portable;
	unsigned char *p = (unsigned char *)c->buf;
	size_t size = c->size, skip = (size_t)((uintptr_t)p % T1K_GRANULE), stack, n, words;

	memset(h, 0, sizeof *h);
	if (!p || size < skip + 4096) {
		return 0;
	}
	p += skip ? T1K_GRANULE - skip : 0;
	size -= skip ? T1K_GRANULE - skip : 0;
	stack = size / 64 / sizeof(void *) * sizeof(void *);
	/* Each 64 granules of heap, a card, cost 512 bytes, two bitmap words,
	 * a count, a first block and a card's byte. */
	words = (size - stack - 16) / (64 * T1K_GRANULE + 2 * sizeof(uint64_t) + 2 * sizeof(uint32_t) + 1);
	n = words * 64;
	h->starts = (uint64_t *)(void *)p;
	h->marks = h->starts + words;
	h->prefix = (uint32_t *)(void *)(h->marks + words);
	h->first = h->prefix + words;
	h->cards = (unsigned char *)(h->first + words);
	h->stack = (unsigned char **)(void *)(h->cards + (words + 7) / 8 * 8);
	h->stack_cap = stack / sizeof(void *);
	h->lo = (unsigned char *)(h->stack + h->stack_cap);
	h->hi = h->lo + n * T1K_GRANULE;
	if (h->hi > p + size || n < 512) {
		memset(h, 0, sizeof *h);
		return 0;
	}
	if (!(c->flags & T1K_HEAP_ZEROED)) {
		memset(h->starts, 0, words * sizeof(uint64_t));
		memset(h->marks, 0, words * sizeof(uint64_t));
		memset(h->cards, 0, words);
	}
	h->old_top = h->lo;
	h->flags = c->flags;
	h->stress = c->stress;
	t1k_portable_young(h);
	poison(h->lo, (size_t)(h->hi - h->lo));
	return 1;
}

/*
 * The block holding an address, or null: in the old generation, eden or
 * the survivor space in use, the last start at or before it, if the block
 * reaches it.
 */
static t1k_block *
t1k_portable_block_of(const t1k_portable *h, const unsigned char *p)
{
	const unsigned char *area;
	size_t s;
	t1k_block *b;

	if (p >= h->lo && p < h->old_top) {
		/* The block the card's first granule is in, then those after it:
		 * the old generation has no gaps. */
		b = (t1k_block *)(void *)t1k_portable_at(h, h->first[t1k_portable_granule(h, p) / 64]);
		while ((unsigned char *)b + (size_t)b->size * T1K_GRANULE <= p) {
			b = t1k_portable_next(b);
		}
		return b;
	}
	if (p >= h->young && p < h->eden_top) {
		area = h->young;
	} else if (p >= h->surv[h->from] && p < h->from_top) {
		area = h->surv[h->from];
	} else {
		return 0;
	}
	/* Young blocks are small: large ones are allocated old. */
	s = t1k_last_bit(h->starts, t1k_portable_granule(h, p), t1k_portable_granule(h, area) / 64 * 64);
	if (s == (size_t)-1 || t1k_portable_at(h, s) < area) {
		return 0;
	}
	b = (t1k_block *)(void *)t1k_portable_at(h, s);
	return p < (unsigned char *)b + (size_t)b->size * T1K_GRANULE ? b : 0;
}

/* A block of the old generation placed at d, of size bytes: the cards
 * whose first granule it holds point to it. */
static inline void
t1k_portable_first(t1k_portable *h, unsigned char *d, size_t size)
{
	size_t g = t1k_portable_granule(h, d), w = (g + 63) / 64, e = (g + size / T1K_GRANULE - 1) / 64;

	for (; w <= e; w++) {
		h->first[w] = (uint32_t)g;
	}
}

/* Bytes at the top of the old generation, which has room for them. */
static inline unsigned char *
t1k_portable_old(t1k_portable *h, size_t size)
{
	unsigned char *d = h->old_top;

	h->old_top += size;
	t1k_portable_first(h, d, size);
	return d;
}

static inline unsigned char *
t1k_portable_load(const unsigned char *slot)
{
	unsigned char *v;

	memcpy(&v, slot, sizeof v);
	return v;
}

/* ------------------------------------------------------------------ */
/* Minor collections */

typedef struct {
	t1k_portable *h;
	/* The survivor space being filled, to here. */
	unsigned char *to_top;
	/* Scanning a card: its bounds, and whether one of its slots refers to
	 * the young generation still; scanning promoted blocks, whether to
	 * mark the cards of such slots. */
	unsigned char *card_lo, *card_hi;
	int young, mark_cards;
} t1k_portable_minor_cx;

/* A block of eden or the survivor space in use, copied: to the other
 * survivor space if it came from eden and there is room, else promoted to
 * the old generation, which the collection made sure has room. */
static unsigned char *
t1k_portable_copy(t1k_portable_minor_cx *m, t1k_block *b)
{
	t1k_portable *h = m->h;
	size_t bytes = (size_t)b->size * T1K_GRANULE;
	unsigned char *to = t1k_portable_to(h), *d;

	if ((unsigned char *)b < h->eden_end && m->to_top + bytes <= to + h->surv_size) {
		d = m->to_top;
		m->to_top += bytes;
	} else {
		d = t1k_portable_old(h, bytes);
	}
	unpoison(d, bytes);
	memcpy(d, b, bytes);
	t1k_portable_set(h->starts, t1k_portable_granule(h, d), 1);
	b->info |= T1K_FORWARDED;
	b->u.to = d;
	h->moved += bytes;
	return d;
}

/* A reference into eden or the survivor space in use, forwarded to the
 * copy of its block, made now if not yet. */
static void
t1k_portable_minor_visit(void *cx, unsigned char *slot)
{
	t1k_portable_minor_cx *m = (t1k_portable_minor_cx *)cx;
	t1k_portable *h = m->h;
	unsigned char *v, *to;
	t1k_block *b;

	if (m->card_hi && (slot < m->card_lo || slot >= m->card_hi)) {
		return;
	}
	v = t1k_portable_load(slot);
	if (v < h->young || v >= h->hi) {
		return;
	}
	to = t1k_portable_to(h);
	if (v < to || v >= to + h->surv_size) {
		b = t1k_portable_block_of(h, v);
		if (!b) {
			return;
		}
		v = (b->info & T1K_FORWARDED ? b->u.to : t1k_portable_copy(m, b)) + (v - (unsigned char *)b);
		memcpy(slot, &v, sizeof v);
	}
	if (v >= h->young) {
		m->young = 1;
		if (m->mark_cards) {
			h->cards[(size_t)(slot - h->lo) >> T1K_CARD_SHIFT] = 1;
		}
	}
}

static void t1k_portable_full(t1k_vm *vm);
static void t1k_portable_check(t1k_vm *vm);

/*
 * A minor collection: the roots and the marked cards' references into the
 * young generation, then, by Cheney's scan, the references of every block
 * copied, until none is left to copy. Eden and the survivor space that was
 * in use are then empty. A full collection instead, when the old
 * generation might not take all of them.
 */
static void
t1k_portable_minor(t1k_vm *vm)
{
	t1k_portable *h = &vm->portable;
	t1k_portable_minor_cx m;
	unsigned char *old = h->old_top, *to_scan, *promo_scan;
	size_t c, ncards;

	if (h->old_top + (size_t)(h->eden_top - h->young) + (size_t)(h->from_top - h->surv[h->from]) > h->young) {
		t1k_portable_full(vm);
		return;
	}
	memset(&m, 0, sizeof m);
	m.h = h;
	m.to_top = t1k_portable_to(h);
	t1k_refs_roots(&m, vm, t1k_portable_minor_visit);
	ncards = ((size_t)(old - h->lo) + ((size_t)1 << T1K_CARD_SHIFT) - 1) >> T1K_CARD_SHIFT;
	for (c = 0; c < ncards; c++) {
		t1k_block *b;

		if (!h->cards[c]) {
			continue;
		}
		m.card_lo = h->lo + (c << T1K_CARD_SHIFT);
		m.card_hi = m.card_lo + ((size_t)1 << T1K_CARD_SHIFT);
		m.card_hi = m.card_hi > old ? old : m.card_hi;
		m.young = 0;
		for (b = t1k_portable_block_of(h, m.card_lo); b && (unsigned char *)b < m.card_hi;
		    b = t1k_portable_next(b)) {
			t1k_refs_block_in(&m, b, m.card_lo, m.card_hi, t1k_portable_minor_visit);
		}
		h->cards[c] = (unsigned char)m.young;
	}
	m.card_hi = 0;
	to_scan = t1k_portable_to(h);
	promo_scan = old;
	while (to_scan < m.to_top || promo_scan < h->old_top) {
		while (to_scan < m.to_top) {
			t1k_block *b = (t1k_block *)(void *)to_scan;

			t1k_refs_block(&m, b, t1k_portable_minor_visit);
			to_scan += (size_t)b->size * T1K_GRANULE;
		}
		m.mark_cards = 1;
		while (promo_scan < h->old_top) {
			t1k_block *b = (t1k_block *)(void *)promo_scan;

			t1k_refs_block(&m, b, t1k_portable_minor_visit);
			promo_scan += (size_t)b->size * T1K_GRANULE;
		}
		m.mark_cards = 0;
	}
	/* Eden and the survivor space that was in use are free. */
	t1k_portable_fill(h->starts, t1k_portable_granule(h, h->young),
	    (size_t)(h->eden_top - h->young) / T1K_GRANULE, 0);
	t1k_portable_fill(h->starts, t1k_portable_granule(h, h->surv[h->from]),
	    (size_t)(h->from_top - h->surv[h->from]) / T1K_GRANULE, 0);
	poison(h->young, (size_t)(h->eden_top - h->young));
	poison(h->surv[h->from], (size_t)(h->from_top - h->surv[h->from]));
	h->eden_top = h->young;
	h->from = 1 - h->from;
	h->from_top = m.to_top;
	h->collections++;
	h->minor++;
	if (h->flags & T1K_HEAP_VERIFY) {
		t1k_portable_check(vm);
	}
}

/* ------------------------------------------------------------------ */
/* Full collections */

/* The areas that hold blocks, in the order of their addresses, each
 * [start, end); calls f on each block, live or not. */
typedef void t1k_portable_each(t1k_vm *vm, t1k_block *b);

static void
t1k_portable_walk(t1k_vm *vm, t1k_portable_each *f)
{
	t1k_portable *h = &vm->portable;
	unsigned char *area[4][2];
	int i;

	area[0][0] = h->lo;
	area[0][1] = h->old_top;
	area[1][0] = h->young;
	area[1][1] = h->eden_top;
	area[2][0] = area[2][1] = h->surv[0];
	area[3][0] = area[3][1] = h->surv[1];
	area[2 + h->from][1] = h->from_top;
	for (i = 0; i < 4; i++) {
		unsigned char *p = area[i][0];

		while (p < area[i][1]) {
			t1k_block *b = (t1k_block *)(void *)p;

			/* The block's size before f, which may move it. */
			p += (size_t)b->size * T1K_GRANULE;
			f(vm, b);
		}
	}
}

/* A block marked: every granule of it, for the count compaction goes by;
 * onto the mark stack, or, when that is full, left for a rescan. */
static void
t1k_portable_mark_visit(void *cx, unsigned char *slot)
{
	t1k_portable *h = (t1k_portable *)cx;
	t1k_block *b = t1k_portable_block_of(h, t1k_portable_load(slot));
	size_t s;

	if (!b) {
		return;
	}
	s = t1k_portable_granule(h, b);
	if (t1k_bit(h->marks, s)) {
		return;
	}
	t1k_portable_fill(h->marks, s, b->size, 1);
	if (h->stack_len < h->stack_cap) {
		h->stack[h->stack_len++] = (unsigned char *)b;
	} else {
		h->overflow = 1;
	}
}

static void
t1k_portable_drain(t1k_portable *h)
{
	while (h->stack_len) {
		t1k_refs_block(h, (t1k_block *)(void *)h->stack[--h->stack_len], t1k_portable_mark_visit);
	}
}

/* After the mark stack overflowed: a marked block's references, again. */
static void
t1k_portable_rescan(t1k_vm *vm, t1k_block *b)
{
	t1k_portable *h = &vm->portable;

	if (t1k_bit(h->marks, t1k_portable_granule(h, b))) {
		t1k_refs_block(h, b, t1k_portable_mark_visit);
		t1k_portable_drain(h);
	}
}

/* The new address of a live block: the bottom, and the live granules
 * before it. */
static unsigned char *
t1k_portable_forward(const t1k_portable *h, const t1k_block *b)
{
	size_t s = t1k_portable_granule(h, b);
	uint64_t m = h->marks[s / 64] & t1k_mask(0, (unsigned)(s % 64));

	return h->lo + ((size_t)h->prefix[s / 64] + (size_t)__builtin_popcountll(m)) * T1K_GRANULE;
}

/* A reference forwarded to where its block will be. */
static void
t1k_portable_fix_visit(void *cx, unsigned char *slot)
{
	t1k_portable *h = (t1k_portable *)cx;
	unsigned char *v = t1k_portable_load(slot);
	t1k_block *b = t1k_portable_block_of(h, v);

	if (b) {
		v = t1k_portable_forward(h, b) + (v - (unsigned char *)b);
		memcpy(slot, &v, sizeof v);
	}
}

static void
t1k_portable_fix(t1k_vm *vm, t1k_block *b)
{
	t1k_portable *h = &vm->portable;

	if (t1k_bit(h->marks, t1k_portable_granule(h, b))) {
		t1k_refs_block(h, b, t1k_portable_fix_visit);
	}
}

/* A block slid to where it goes, if live, and its start with it; in the
 * order of addresses, so that it never lands on one not yet moved. */
static void
t1k_portable_slide(t1k_vm *vm, t1k_block *b)
{
	t1k_portable *h = &vm->portable;
	size_t s = t1k_portable_granule(h, b), bytes = (size_t)b->size * T1K_GRANULE;
	unsigned char *d;

	t1k_portable_set(h->starts, s, 0);
	if (!t1k_bit(h->marks, s)) {
		return;
	}
	d = t1k_portable_forward(h, b);
	if (d != (unsigned char *)b) {
		unpoison(d, bytes);
		memmove(d, b, bytes);
		h->moved += bytes;
	}
	t1k_portable_set(h->starts, t1k_portable_granule(h, d), 1);
	t1k_portable_first(h, d, bytes);
}

/*
 * A full collection: marks from the roots, counts the live granules before
 * every 64, forwards every reference of the roots and of live blocks, and
 * slides the live blocks down. The old generation is then all there is,
 * without holes, and the young one is laid out again over what is free.
 */
static void
t1k_portable_full(t1k_vm *vm)
{
	t1k_portable *h = &vm->portable;
	size_t words = (size_t)(h->hi - h->lo) / T1K_GRANULE / 64, w, live = 0;

	h->stack_len = 0;
	h->overflow = 0;
	t1k_refs_roots(h, vm, t1k_portable_mark_visit);
	t1k_portable_drain(h);
	while (h->overflow) {
		h->overflow = 0;
		h->rescans++;
		t1k_portable_walk(vm, t1k_portable_rescan);
	}
	for (w = 0; w < words; w++) {
		h->prefix[w] = (uint32_t)live;
		live += (size_t)__builtin_popcountll(h->marks[w]);
	}
	t1k_refs_roots(h, vm, t1k_portable_fix_visit);
	t1k_portable_walk(vm, t1k_portable_fix);
	t1k_portable_walk(vm, t1k_portable_slide);
	memset(h->marks, 0, words * sizeof(uint64_t));
	memset(h->cards, 0, words);
	h->old_top = h->lo + live * T1K_GRANULE;
	h->live = live * T1K_GRANULE;
	t1k_portable_young(h);
	poison(h->old_top, (size_t)(h->hi - h->old_top));
	h->collections++;
	if (h->flags & T1K_HEAP_VERIFY) {
		t1k_portable_check(vm);
	}
}

/* ------------------------------------------------------------------ */
/* Checking (T1K_HEAP_VERIFY) */

/* A reference into the heap must be to a block in use where blocks are,
 * not one copied away. With no C library to report by, a failure says
 * what failed as the program's error, and traps. */
static void
t1k_portable_check_visit(void *cx, unsigned char *slot)
{
	t1k_vm *vm = (t1k_vm *)cx;
	t1k_portable *h = &vm->portable;
	unsigned char *v = t1k_portable_load(slot);
	t1k_block *b;

	if (v < h->lo || v >= h->hi) {
		return;
	}
	b = t1k_portable_block_of(h, v);
	if (!b || !(b->info & T1K_USED) || (b->info & T1K_FORWARDED) || b->size < 2) {
		static const char msg[] = "heap check failed: a reference to no block";

		memcpy(vm->error, msg, sizeof msg);
		__builtin_trap();
	}
}

static void
t1k_portable_check_block(t1k_vm *vm, t1k_block *b)
{
	t1k_refs_block(vm, b, t1k_portable_check_visit);
}

static void
t1k_portable_check(t1k_vm *vm)
{
	t1k_refs_roots(vm, vm, t1k_portable_check_visit);
	t1k_portable_walk(vm, t1k_portable_check_block);
}

/* ------------------------------------------------------------------ */
/* Allocation */

/*
 * A new block of zeros, or null when even a full collection leaves no
 * room: in eden, collecting the young generation when it is full, or, if
 * large (a quarter of eden or more), in the old generation. Array storage
 * has a granule more than its elements need, so that a view of none of
 * them, past the last, still points into the block.
 */
static void *
t1k_portable_alloc(t1k_vm *vm, const t1k_type *type, uint32_t count, size_t bytes, int storage)
{
	t1k_portable *h = &vm->portable;
	size_t need, size;
	t1k_block *b;

	if (count >= (1u << 29) || bytes / T1K_GRANULE >= ((size_t)1 << 31)) {
		return 0;
	}
	need = t1k_granules(T1K_HDR) + t1k_granules(bytes) + (storage ? 1 : 0);
	size = need * T1K_GRANULE;
	if (h->stress && ++h->ticks >= h->stress) {
		h->ticks = 0;
		if (++h->forced % T1K_PORTABLE_FULL_EVERY) {
			t1k_portable_minor(vm);
		} else {
			t1k_portable_full(vm);
		}
	}
	if (size * 4 <= (size_t)(h->eden_end - h->young) && h->eden_top + size > h->eden_end) {
		t1k_portable_minor(vm);
	}
	if (size * 4 <= (size_t)(h->eden_end - h->young) && h->eden_top + size <= h->eden_end) {
		b = (t1k_block *)(void *)h->eden_top;
		h->eden_top += size;
	} else {
		if (h->old_top + size > h->young) {
			t1k_portable_full(vm);
		}
		if (h->old_top + size > h->young) {
			return 0;
		}
		b = (t1k_block *)(void *)t1k_portable_old(h, size);
	}
	unpoison(b, size);
	memset(b, 0, size);
	b->size = (uint32_t)need;
	b->info = T1K_USED | (storage ? T1K_STORAGE : 0) | (count << 3);
	b->u.type = type;
	t1k_portable_set(h->starts, t1k_portable_granule(h, b), 1);
	return (unsigned char *)b + T1K_HDR;
}

/* What the heap has been through, for the host (t1k_stats). */
static void
t1k_portable_stats(const t1k_vm *vm, t1k_heap_stats *s)
{
	const t1k_portable *h = &vm->portable;

	s->collections = h->collections;
	s->minor = h->minor;
	s->live = h->live;
	s->in_use = (size_t)(h->old_top - h->lo) + (size_t)(h->eden_top - h->young)
	    + (size_t)(h->from_top - h->surv[h->from]);
	s->limit = (size_t)(h->hi - h->lo);
	s->moved = h->moved;
	s->pauses = h->collections;
}
