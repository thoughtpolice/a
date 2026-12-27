// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

/*
 * gcbench: a benchmark of T1K's two collectors (docs/gc.md), driving the
 * runtime directly from C as compiled code would (the write and load
 * barriers, safepoints, roots in the object slots), so that what it
 * measures is the collectors rather than a program's interpretation.
 *
 *   gcbench WORKLOAD COLLECTOR HEAP THREADS ALLOC [LIVE]
 *
 * WORKLOAD is churn, live or mixed; COLLECTOR, portable or c4; HEAP, the
 * size of each thread's heap (the portable collector's region, the
 * concurrent one's limit), with k, m or g; THREADS, how many threads run
 * the workload at once, each with a heap of its own; ALLOC, the bytes each
 * allocates; LIVE, for live, the bytes of nodes each keeps alive, for
 * churn and mixed, the slots of the window of what stays alive. It prints
 * one line of what it measured (see the end of main), for bench/gcbench.sh
 * to tabulate.
 *
 * - churn: nodes of 48 bytes, every eighth of them stored in a window of
 *   LIVE slots at random, replacing what was there: almost all of it dies
 *   young.
 * - live: half the LIVE bytes of nodes linked in one list and held by
 *   arrays of arrays, then ALLOC bytes of new nodes, one in four stored
 *   over random slots: the old generation and old regions refer to new
 *   objects, and the live set stays under LIVE.
 * - mixed: blobs of 16 bytes to 8 KiB, and one in a hundred of 64 KiB to
 *   4 MiB, each filled, stored in a window of LIVE slots at random: sizes
 *   and lifetimes that fragment a heap.
 *
 * Pauses: the concurrent collector measures its own and the allocations
 * that waited for it (stalls); the portable collector has no clock, so
 * this times the allocations that collect.
 */
#define _GNU_SOURCE 1
#define T1K_RUNTIME 1
#define T1K_C4 1

#if defined __GNUC__
/* What of the runtime this does not use is not worth a warning. */
#pragma GCC diagnostic ignored "-Wunused-function"
#endif

#include "rt/t1k.h"
#include "rt/gc_portable.c"
#include "rt/gc_c4.c"

#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <time.h>

/* A node: its descriptor, a value, and two references. */
static const t1k_span node_spans[] = { { 16, 2, 8 } };
static const t1k_type type_node = {
	.kind = T1K_KIND_STRUCT, .size = 32, .nspans = 1, .spans = node_spans, .name = "node"
};
/* Storage of references, and of bytes. */
static const t1k_type type_refs = {
	.kind = T1K_KIND_ARRAY, .size = sizeof(t1k_array), .esize = 8, .eflags = T1K_ELEM_REFS, .name = "refs"
};
static const t1k_type type_bytes = {
	.kind = T1K_KIND_ARRAY, .size = sizeof(t1k_array), .esize = 1, .name = "bytes"
};
enum { W_CHURN, W_LIVE, W_MIXED };
enum { ROOTS = 8 };

/* The one function, whose window holds the roots, of a program of one. */
static const t1k_fn fns[1] = { { .nr = ROOTS } };
static const t1k_program prog = { .nfns = 1 };

typedef struct {
	t1k_vm vm;
	void *os[ROOTS];
	uint64_t fs[2];
	t1k_ret rs[1];
	int workload;
	size_t heap, alloc, live;
	void *region;
	uint64_t rng;
	/* What this thread allocated, and the portable collector's pauses. */
	size_t allocated;
	size_t pauses;
	uint64_t pause_ns, pause_max;
	double seconds;
	t1k_heap_stats stats;
	/* The concurrent collector's cycles: nanoseconds in all, and at most. */
	uint64_t cycle_ns, cycle_max;
} bench;

static uint64_t
now_ns(void)
{
	struct timespec t;

	clock_gettime(CLOCK_MONOTONIC, &t);
	return (uint64_t)t.tv_sec * 1000000000u + (uint64_t)t.tv_nsec;
}

static inline uint64_t
next_rand(bench *b)
{
	b->rng ^= b->rng << 13;
	b->rng ^= b->rng >> 7;
	b->rng ^= b->rng << 17;
	return b->rng;
}

/* The barriers and safepoint of vm.c (T1K_OVERWRITE, t1k_load_ref,
 * T1K_POLL), for references this stores, loads and holds. */
static inline void
store_ref(bench *b, unsigned char *slot, void *v)
{
	t1k_vm *vm = &b->vm;
	size_t o = (size_t)((uintptr_t)slot - (uintptr_t)vm->portable.card_base);

	if (o < vm->portable.card_len) {
		vm->portable.cards[o >> T1K_CARD_SHIFT] = 1;
	}
	if (vm->marking) {
		t1k_c4_log(vm, slot);
	}
	__atomic_store_n((void **)(void *)slot, v, __ATOMIC_RELAXED);
}

static inline unsigned char *
load_ref(bench *b, unsigned char *slot)
{
	t1k_vm *vm = &b->vm;
	unsigned char *v = __atomic_load_n((unsigned char **)(void *)slot, __ATOMIC_RELAXED);

	if (__builtin_expect(vm->relocating, 0)) {
		const t1k_c4 *g = vm->c4;

		if (v >= g->lo && v < g->hi && g->moving[(size_t)(v - g->lo) >> T1K_RSHIFT]) {
			v = t1k_c4_barrier(vm, slot, v);
		}
	}
	return v;
}

static inline void
safepoint(bench *b)
{
	if (__builtin_expect(__atomic_load_n(&b->vm.signal, __ATOMIC_RELAXED) & T1K_SIGNAL_SAFEPOINT, 0)) {
		t1k_c4_park(&b->vm);
	}
}

/*
 * A new block, as t1k_alloc gives one. With the portable collector, an
 * allocation that will collect is timed: that is its pause. Any raw
 * pointer held across it is stale after; roots are not.
 */
static unsigned char *
alloc(bench *b, const t1k_type *t, uint32_t count, size_t bytes, int storage)
{
	size_t need = (t1k_granules(T1K_HDR) + t1k_granules(bytes) + (storage ? 1 : 0)) * T1K_GRANULE;
	unsigned char *p;

	if (b->vm.heap_kind == T1K_HEAP_REGION) {
		const t1k_portable *h = &b->vm.portable;
		int large = need * 4 > (size_t)(h->eden_end - h->young);

		if (large ? h->old_top + need > h->young : h->eden_top + need > h->eden_end) {
			uint64_t t0 = now_ns(), dt;

			p = (unsigned char *)t1k_portable_alloc(&b->vm, t, count, bytes, storage);
			dt = now_ns() - t0;
			b->pauses++;
			b->pause_ns += dt;
			b->pause_max = dt > b->pause_max ? dt : b->pause_max;
		} else {
			p = (unsigned char *)t1k_portable_alloc(&b->vm, t, count, bytes, storage);
		}
	} else {
		p = (unsigned char *)t1k_c4_alloc(&b->vm, t, count, bytes, storage);
	}
	if (!p) {
		fprintf(stderr, "gcbench: out of memory after %zu bytes\n", b->allocated);
		exit(1);
	}
	b->allocated += need;
	return p;
}

static unsigned char *
new_node(bench *b, int64_t value)
{
	unsigned char *q = alloc(b, &type_node, 1, 32, 0);
	const t1k_type *d = &type_node;

	memcpy(q, &d, sizeof d);
	memcpy(q + 8, &value, sizeof value);
	return q;
}

static unsigned char *
new_refs(bench *b, size_t n)
{
	return alloc(b, &type_refs, (uint32_t)n, n * sizeof(void *), 1);
}

/* churn: every eighth node into the window (root 0). */
static void
run_churn(bench *b)
{
	size_t i;

	b->os[0] = new_refs(b, b->live);
	for (i = 0; b->allocated < b->alloc; i++) {
		unsigned char *q;

		safepoint(b);
		q = new_node(b, (int64_t)i);
		if (!(i & 7)) {
			store_ref(b, (unsigned char *)b->os[0] + (next_rand(b) % b->live) * sizeof(void *), q);
		}
	}
}

/*
 * live: chunks of 4096 nodes, the arrays in root 0, the last node in root
 * 1, each node's next the one before it, so that all stay alive: half the
 * LIVE bytes. Then new nodes: one in four stored over a random slot of a
 * chunk, which the list or nothing then holds; the others garbage at
 * once, each referring to an old one. The live set stays under LIVE.
 */
static void
run_live(bench *b)
{
	const size_t per = 4096;
	size_t nodes = b->live / 2 / 48, chunks = (nodes + per - 1) / per, c, k, i;
	size_t base;

	b->os[0] = new_refs(b, chunks);
	b->os[1] = 0;
	for (c = 0; c < chunks; c++) {
		unsigned char *chunk = new_refs(b, per);

		store_ref(b, (unsigned char *)b->os[0] + c * sizeof(void *), chunk);
		for (k = 0; k < per; k++) {
			unsigned char *q;

			safepoint(b);
			q = new_node(b, (int64_t)(c * per + k));
			store_ref(b, q + 16, b->os[1]);
			b->os[1] = q;
			chunk = load_ref(b, (unsigned char *)b->os[0] + c * sizeof(void *));
			store_ref(b, chunk + k * sizeof(void *), q);
		}
	}
	base = b->allocated;
	for (i = 0; b->allocated - base < b->alloc; i++) {
		unsigned char *q, *chunk, *old;
		size_t at = next_rand(b) % (chunks * per);

		safepoint(b);
		q = new_node(b, (int64_t)i);
		chunk = load_ref(b, (unsigned char *)b->os[0] + (at / per) * sizeof(void *));
		if (!(i & 3)) {
			store_ref(b, chunk + (at % per) * sizeof(void *), q);
		} else {
			old = load_ref(b, chunk + (at % per) * sizeof(void *));
			store_ref(b, q + 24, old);
		}
	}
}

/* mixed: blobs of random sizes into the window (root 0). */
static void
run_mixed(bench *b)
{
	b->os[0] = new_refs(b, b->live);
	while (b->allocated < b->alloc) {
		uint64_t r = next_rand(b);
		size_t n;
		unsigned char *q;

		safepoint(b);
		if (r % 100 == 0) {
			n = ((size_t)64 << 10) + (size_t)(r >> 8) % ((size_t)4 << 20);
		} else {
			/* 16 bytes to 8 KiB, small ones the most. */
			n = (size_t)16 << ((r >> 8) % 10);
			n += (size_t)(r >> 16) % n;
		}
		q = alloc(b, &type_bytes, (uint32_t)n, n, 1);
		/* A program fills what it allocates. */
		memset(q, (int)r, n);
		store_ref(b, (unsigned char *)b->os[0] + ((r >> 24) % b->live) * sizeof(void *), q);
	}
}

static void *
run(void *arg)
{
	bench *b = (bench *)arg;
	uint64_t t0;

	/* The roots: the window of one function, as running. */
	b->vm.program = &prog;
	b->vm.os = b->os;
	b->vm.nos = ROOTS;
	b->vm.status = T1K_RUNNING;
	b->vm.fs = (unsigned char *)b->fs;
	b->vm.rs = b->rs;
	b->vm.fns = fns;
	t0 = now_ns();
	if (b->vm.heap_kind == T1K_HEAP_SYSTEM) {
		t1k_c4_enter(&b->vm);
	}
	if (b->workload == W_CHURN) {
		run_churn(b);
	} else if (b->workload == W_LIVE) {
		run_live(b);
	} else {
		run_mixed(b);
	}
	if (b->vm.heap_kind == T1K_HEAP_SYSTEM) {
		t1k_c4_leave(&b->vm);
		t1k_c4_stop(&b->vm);
		t1k_c4_stats(&b->vm, &b->stats);
		b->cycle_ns = b->vm.c4->cycle_ns;
		b->cycle_max = b->vm.c4->cycle_max;
	} else {
		t1k_portable_stats(&b->vm, &b->stats);
	}
	b->seconds = (double)(now_ns() - t0) / 1e9;
	return 0;
}

static size_t
size_arg(const char *s)
{
	char *e;
	size_t n = (size_t)strtoull(s, &e, 10);

	switch (*e) {
	case 'g': case 'G': return n << 30;
	case 'm': case 'M': return n << 20;
	case 'k': case 'K': return n << 10;
	default: return n;
	}
}

int
main(int argc, char **argv)
{
	int workload, c4, threads, i;
	size_t heap, each, live;
	bench *b;
	pthread_t *t;
	struct rusage ru;
	double wall = 0, cpu;
	size_t allocated = 0, collections = 0, minor = 0, pauses = 0, stalls = 0, live_after = 0;
	uint64_t pause_ns = 0, pause_max = 0, stall_ns = 0, cycle_ns = 0, cycle_max = 0, t0;

	if (argc < 6) {
		fprintf(stderr, "usage: gcbench churn|live|mixed portable|c4 HEAP THREADS ALLOC [LIVE]\n");
		return 2;
	}
	workload = strcmp(argv[1], "live") == 0 ? W_LIVE : strcmp(argv[1], "mixed") == 0 ? W_MIXED : W_CHURN;
	c4 = strcmp(argv[2], "c4") == 0;
	heap = size_arg(argv[3]);
	threads = atoi(argv[4]);
	each = size_arg(argv[5]);
	live = argc > 6 ? size_arg(argv[6]) : (workload == W_LIVE ? heap / 4 : (size_t)1 << 20);
	b = (bench *)calloc((size_t)threads, sizeof *b);
	t = (pthread_t *)calloc((size_t)threads, sizeof *t);
	for (i = 0; i < threads; i++) {
		b[i].workload = workload;
		b[i].heap = heap;
		b[i].alloc = each;
		b[i].live = live;
		b[i].rng = 0x9e3779b97f4a7c15u * (uint64_t)(i + 1);
		b[i].vm.os = b[i].os;
		b[i].vm.fns = fns;
		if (c4) {
			t1k_heap_config c = { .kind = T1K_HEAP_SYSTEM, .limit = heap };

			if (!t1k_c4_start(&b[i].vm, &c)) {
				fprintf(stderr, "gcbench: no heap\n");
				return 1;
			}
			b[i].vm.heap_kind = T1K_HEAP_SYSTEM;
		} else {
			t1k_heap_config c = { .kind = T1K_HEAP_REGION, .size = heap, .flags = T1K_HEAP_ZEROED };

			b[i].region = calloc(1, heap);
			c.buf = b[i].region;
			/* Huge pages for it too, as the concurrent collector asks. */
			if (b[i].region) {
				madvise((void *)(((uintptr_t)b[i].region + 4095) & ~(uintptr_t)4095), heap - 4096, MADV_HUGEPAGE);
			}
			if (!b[i].region || !t1k_portable_init(&b[i].vm, &c)) {
				fprintf(stderr, "gcbench: no region\n");
				return 1;
			}
			b[i].vm.heap_kind = T1K_HEAP_REGION;
		}
	}
	t0 = now_ns();
	for (i = 0; i < threads; i++) {
		pthread_create(&t[i], 0, run, &b[i]);
	}
	for (i = 0; i < threads; i++) {
		pthread_join(t[i], 0);
	}
	wall = (double)(now_ns() - t0) / 1e9;
	getrusage(RUSAGE_SELF, &ru);
	cpu = (double)ru.ru_utime.tv_sec + (double)ru.ru_utime.tv_usec / 1e6
	    + (double)ru.ru_stime.tv_sec + (double)ru.ru_stime.tv_usec / 1e6;
	for (i = 0; i < threads; i++) {
		allocated += b[i].allocated;
		collections += b[i].stats.collections;
		minor += b[i].stats.minor;
		live_after += b[i].stats.live;
		if (c4) {
			pauses += b[i].stats.pauses;
			pause_ns += b[i].stats.pause_ns;
			pause_max = b[i].stats.pause_max_ns > pause_max ? b[i].stats.pause_max_ns : pause_max;
			stalls += b[i].stats.stalls;
			stall_ns += b[i].stats.stall_ns;
			cycle_ns += b[i].cycle_ns;
			cycle_max = b[i].cycle_max > cycle_max ? b[i].cycle_max : cycle_max;
		} else {
			pauses += b[i].pauses;
			pause_ns += b[i].pause_ns;
			pause_max = b[i].pause_max > pause_max ? b[i].pause_max : pause_max;
		}
	}
	/* workload collector heap threads | wall cpu GB/s | collections minor
	 * | pauses, ms in all, ms at most | stalls, ms | cycles' ms on average,
	 * at most | live MB | peak RSS MB */
	printf("%s\t%s\t%s\t%d\t%.2f\t%.2f\t%.2f\t%zu\t%zu\t%zu\t%.1f\t%.3f\t%zu\t%.1f\t%.1f\t%.1f\t%zu\t%ld\n",
	    argv[1], argv[2], argv[3], threads, wall, cpu, (double)allocated / wall / 1e9, collections, minor,
	    pauses, (double)pause_ns / 1e6, (double)pause_max / 1e6, stalls, (double)stall_ns / 1e6,
	    collections && c4 ? (double)cycle_ns / 1e6 / (double)collections : 0.0, (double)cycle_max / 1e6,
	    live_after >> 20, ru.ru_maxrss / 1024);
	return 0;
}
