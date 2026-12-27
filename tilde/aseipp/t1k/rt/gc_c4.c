// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

/*
 * The concurrent collector (docs/gc.md), for a heap in the system's memory
 * (T1K_HEAP_SYSTEM): regions in address space the runtime reserves, bump
 * allocation, and a compacting collector that evacuates sparse regions,
 * sized from the program's cgroup and the machine. Linux only.
 *
 * Not compiled on its own: t1k makes it part of the C file of a program
 * that allocates (T1K_C4, on Linux), after t1k.h, whose blocks it shares
 * (T1K_RUNTIME), and gc_portable.c, the other collector.
 *
 * Steps 1 to 4 of docs/gc.md: the collector's threads mark while the
 * program runs, from a snapshot of what is reachable that a write barrier
 * keeps (vm.c logs each reference the program overwrites while marking
 * goes on), sharing the work; then move objects while it runs too. In a
 * short pause, objects get new addresses and the roots are updated; then
 * the pages of the new addresses are built as they are touched
 * (userfaultfd missing faults, served by a thread of their own) or in
 * order, and a load barrier (vm.c) forwards any old address the program
 * reads from memory, as the collector's threads heal the rest of the
 * heap. Cycles start early enough that the program need not wait for one
 * short of its limit.
 *
 * The heap is a reservation of address space far larger than the memory
 * it may use, in regions of T1K_REGION bytes: free, allocating (the one
 * the program bumps a pointer in), full, part of a run holding one large
 * block (huge), or being evacuated. Beside it, two bitmaps with a bit per
 * granule: where blocks start, so that a pointer anywhere into a block
 * finds it; and, during a collection, every granule of every live block,
 * so that the live granules before an address give its new address.
 *
 * A block the program allocates never crosses into the next region, but
 * evacuation packs blocks across the regions it moves them to: the
 * granules a region starts with may belong to a block of the region
 * before, its lead. A region with a live lead is evacuated only with the
 * region before it.
 *
 * Fresh memory is zero, as allocation needs: the program allocates only
 * above a region's top, and a region given back has its pages dropped.
 */
#ifdef T1K_C4
#include <errno.h>
#include <fcntl.h>
#include <linux/userfaultfd.h>
#include <poll.h>
#include <pthread.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/eventfd.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/syscall.h>
#include <time.h>
#include <unistd.h>

#define T1K_RSHIFT 21
#define T1K_REGION ((size_t)1 << T1K_RSHIFT)
/* Granules in a region, and words of a bitmap over one. */
#define T1K_RGRANULES (T1K_REGION / T1K_GRANULE)
#define T1K_RWORDS (T1K_RGRANULES / 64)
/* A block this large gets a run of regions of its own, and never moves. */
#define T1K_HUGE (T1K_REGION / 2)
/* A region at most this live is evacuated. */
#define T1K_SPARSE (T1K_REGION / 4 * 3)
/* What the heap may reach before its first collection, and at least
 * before any, unless its limit is less than sixteen times as much. */
#define T1K_MIN_TARGET ((size_t)16 << 20)
#define T1K_NONE ((size_t)-1)
/* References the program logs before it hands them to the collector. */
#define T1K_SATB 1024

/* A region: free, allocated in, full, of a huge run, evacuated, or of a
 * huge run found dead, to be given back once the pause is over. */
enum { T1K_R_FREE, T1K_R_ALLOC, T1K_R_FULL, T1K_R_HUGE, T1K_R_EVAC, T1K_R_DEAD };

/* Where the program is, for a pause: running (it must reach a safepoint
 * first), parked at one, or outside t1k_run (stopped already). */
enum { T1K_M_RUNNING, T1K_M_PARKED, T1K_M_OUTSIDE };

/*
 * What the collector's thread and the program share while it marks is read
 * and written atomically: the frontier, the regions' states and tops at
 * mark start, the starts bitmap, and the reference slots of objects.
 */
#define T1K_ACQUIRE(x) __atomic_load_n(&(x), __ATOMIC_ACQUIRE)
#define T1K_RELEASE(x, v) __atomic_store_n(&(x), (v), __ATOMIC_RELEASE)
#define T1K_RELAXED(x) __atomic_load_n(&(x), __ATOMIC_RELAXED)

typedef struct {
	/* The end of what is allocated in the region; its top when marking
	 * started: what is above that was allocated since, and is live,
	 * though unmarked (the region is young, and not evacuated in that
	 * cycle); and its top in the pause that ended marking, as far as the
	 * collector's thread heals it while objects move. */
	unsigned char *top;
	unsigned char *tams;
	unsigned char *fin;
	/* After marking: the bytes of the live blocks that start here. */
	size_t live;
	uint32_t state;
	/* In a huge run: the run's first region. */
	uint32_t first;
	/* Evacuated: the granules it starts with that belong to a live block
	 * of the region before; where its first moving granule goes, as
	 * granules into the run blocks move to, then as an address; and for
	 * each word of the live bitmap over it, the moving granules before
	 * that word. */
	uint32_t lead;
	size_t off;
	unsigned char *to;
	uint32_t *prefix;
	/* Evacuated: the granules that move out of it, and of those, the tail
	 * of its last block in the next region. */
	size_t len, tail;
	/* Holds what this collection moved: blocks all live, unmarked. */
	int fresh;
} t1k_region;

/* Blocks to scan that a worker with many gives up to one with none. */
#define T1K_CHUNK 256

typedef struct t1k_chunk {
	struct t1k_chunk *next;
	size_t n;
	unsigned char *items[T1K_CHUNK];
} t1k_chunk;

/* A thread of the collector's, and what it keeps of its own: its mark
 * stack, what it marked, the page it builds in. */
typedef struct {
	t1k_c4 *g;
	pthread_t thread;
	unsigned char **stack;
	size_t len, cap;
	size_t marked;
	/* Live bytes marked in one region and not yet added to its count,
	 * which every worker adds to. */
	size_t live_r, live_bytes;
	unsigned char *buf;
} t1k_c4_worker;

struct t1k_c4 {
	unsigned char *lo, *hi;
	size_t nregions;
	/* Regions from here on have never been used. */
	size_t frontier;
	t1k_region *r;
	uint64_t *starts, *live;
	/* A bit per region below the frontier: free. */
	uint64_t *freemap;
	size_t nfree;
	/* Evacuation's tables: every region's prefixes, and the candidates;
	 * the regions of dead huge runs to give back after the pause. */
	uint32_t *prefixes;
	t1k_region **cand;
	size_t *dead;
	size_t ndead;
	/* The allocating region, or T1K_NONE. */
	size_t alloc;
	/* What the heap may use; what it keeps free of that for evacuation;
	 * what it lets itself use before collecting (at least min_target, at
	 * most the limit less the reserve); and what it uses (regions not
	 * free, in bytes). */
	size_t limit, reserve, min_target, target, used;
	/* What the last marking found live, and the run of regions a round of
	 * evacuation moves blocks to. */
	size_t marked;
	size_t to_first, to_count;
	size_t page;
	unsigned ncpus;
	size_t collections, moved;
	/* For tests: check the heap after every collection (T1K_GC_VERIFY);
	 * start one every so many allocations (T1K_GC_STRESS), and count them. */
	int verify;
	size_t stress, ticks;
	size_t bad;
	/* The collector's thread, if it runs, and what it shares with the
	 * program under lock: where the program is; whether a pause is wanted,
	 * a cycle is, a cycle runs, the thread must end; cycles done. */
	t1k_vm *vm;
	pthread_t thread;
	pthread_mutex_t lock;
	pthread_cond_t cond;
	int threaded, stopped;
	int mutator, request, wanted, cycling, quit;
	size_t cycles;
	/* Once the heap uses this much, a cycle starts. */
	size_t trigger;
	/* What the program logged and has not handed over, and what it has:
	 * the queue, and the collector's second one, which it swaps in. */
	size_t satb_len;
	unsigned char *satb[T1K_SATB];
	unsigned char **queue;
	size_t queue_len, queue_cap;
	/* Pauses: how many, and their nanoseconds, in all and at most; and
	 * how often, and how long, the program waited in an allocation for a
	 * cycle to end. */
	size_t pauses;
	uint64_t pause_ns, pause_max, pause_at;
	size_t stalls;
	uint64_t stall_ns;
	/*
	 * Moving objects while the program runs: the userfaultfd (-1 without
	 * one) and the thread that serves its faults, with an eventfd that
	 * ends it; a byte per region, set where what moves may be referred to
	 * (an evacuated region, and the next, for its tail); the evacuated
	 * regions in order; the run they move to, as far as its content goes;
	 * a bit per page of it, claimed by whoever builds it; whether objects
	 * move now (for the pager, under the lock); pages installed in this
	 * round, faults served, pages built.
	 */
	int uffd, wakefd;
	pthread_t pager;
	int paging;
	unsigned char *moving;
	size_t *evlist;
	size_t nev;
	unsigned char *to_lo, *to_end;
	uint64_t *built;
	int relocating;
	size_t installed, faults, pages;
	/* The bytes of the regions evacuated in this round, which count
	 * towards the limit until they are given back, but not towards the
	 * trigger or target, as they are as good as free. */
	size_t evacuating;
	/* For tests (T1K_GC_MODE): without the thread (stopped), or without
	 * moving objects while the program runs (marking). */
	int mode;
	/*
	 * The collector's threads: the first is its own thread (or the
	 * program, without one), the others help it with each phase, which it
	 * starts by number (marking, building pages, healing) and waits for
	 * them to finish. Shared in marking, under the lock: chunks of blocks
	 * to scan, spare chunks, how many workers are idle, and whether all
	 * were at once (marking done). In building and healing, atomic: the
	 * next page, the next region and how many there are.
	 */
	t1k_c4_worker *workers;
	size_t nworkers;
	int phase;
	size_t phase_gen, finished;
	t1k_chunk *chunks, *spare;
	size_t idle;
	int mark_done;
	size_t page_cursor, heal_cursor, heal_end;
	/* Pacing: the regions in use (but those evacuated) when the cycle
	 * started, and how much more a cycle needs before it frees memory,
	 * what the program allocates and what it moves objects to, each
	 * cycle's measure weighing half. */
	size_t cycle_used;
	double need;
	/* When the cycle started, and the nanoseconds of cycles, in all and
	 * at most, until they freed memory. */
	uint64_t cycle_start, cycle_ns, cycle_max;
	/* What was mapped, to give back (prefix_stop): the reservation, and
	 * its size. The limit from the process's memory (and T1K_GC_LIMIT),
	 * and the host's. What the program's host reads of the heap,
	 * published under the lock after each pause. */
	unsigned char *map;
	size_t map_len, base_limit, host_limit;
	t1k_heap_stats published;
};

/* The worker this thread is, for the marking that pushes onto its stack. */
static _Thread_local t1k_c4_worker *t1k_c4_self;

enum { T1K_P_MARK = 1, T1K_P_BUILD, T1K_P_HEAL };

/* ------------------------------------------------------------------ */
/* Sizing: the machine and the cgroup */

/* The numbers a file starts with, "max" as UINT64_MAX; 0 if unreadable. */
static uint64_t
t1k_c4_read(const char *path, uint64_t *second)
{
	FILE *f = fopen(path, "r");
	char buf[128];
	uint64_t n = 0;

	*second = 0;
	if (!f) {
		return 0;
	}
	if (fgets(buf, sizeof buf, f)) {
		char *p = buf;

		if (strncmp(p, "max", 3) == 0) {
			n = UINT64_MAX;
			p += 3;
		} else {
			n = strtoull(p, &p, 10);
		}
		*second = strtoull(p, 0, 10);
	}
	fclose(f);
	return n;
}

/* The directory of the process's cgroup (v2). */
static int
t1k_c4_cgroup(char *out, size_t cap)
{
	FILE *f = fopen("/proc/self/cgroup", "r");
	char line[512];
	int found = 0;

	if (!f) {
		return 0;
	}
	while (fgets(line, sizeof line, f)) {
		if (strncmp(line, "0::", 3) == 0) {
			int n = (int)strcspn(line + 3, "\n");

			snprintf(out, cap, "/sys/fs/cgroup%.*s", n, line + 3);
			found = 1;
		}
	}
	fclose(f);
	return found;
}

/*
 * The memory the process may use: the least of the machine's and the
 * memory.max and memory.high of its cgroup and each ancestor; and the
 * processors, the least of those online, each cpu.max quota, and those it
 * may run on (its cgroup's cpuset among them).
 */
static void
t1k_c4_limits(uint64_t *mem, unsigned *cpus)
{
	long pages = sysconf(_SC_PHYS_PAGES), psize = sysconf(_SC_PAGESIZE);
	long online = sysconf(_SC_NPROCESSORS_ONLN);
	uint64_t m = pages > 0 && psize > 0 ? (uint64_t)pages * (uint64_t)psize : (uint64_t)1 << 32;
	double cpu = online > 0 ? (double)online : 1;
	char dir[512], file[600];
	size_t root = strlen("/sys/fs/cgroup");

	if (t1k_c4_cgroup(dir, sizeof dir)) {
		for (;;) {
			static const char *const caps[] = { "memory.max", "memory.high" };
			uint64_t v, period;
			char *slash;
			unsigned i;

			for (i = 0; i < 2; i++) {
				snprintf(file, sizeof file, "%s/%s", dir, caps[i]);
				v = t1k_c4_read(file, &period);
				if (v && v < m) {
					m = v;
				}
			}
			snprintf(file, sizeof file, "%s/cpu.max", dir);
			v = t1k_c4_read(file, &period);
			if (v && v != UINT64_MAX && period && (double)v / (double)period < cpu) {
				cpu = (double)v / (double)period;
			}
			slash = strrchr(dir, '/');
			if (!slash || (size_t)(slash - dir) < root) {
				break;
			}
			*slash = 0;
		}
	}
	{
		cpu_set_t set;

		if (sched_getaffinity(0, sizeof set, &set) == 0 && CPU_COUNT(&set) > 0
		    && (double)CPU_COUNT(&set) < cpu) {
			cpu = (double)CPU_COUNT(&set);
		}
	}
	*mem = m;
	*cpus = cpu < 1 ? 1 : (unsigned)cpu;
}

/* A size from the environment, with an optional k, m or g; 0 if unset. */
static uint64_t
t1k_c4_env_size(const char *name)
{
	const char *e = getenv(name);
	char *end;
	uint64_t n;

	if (!e || !*e) {
		return 0;
	}
	n = strtoull(e, &end, 10);
	switch (*end) {
	case 'g': case 'G': n <<= 30; break;
	case 'm': case 'M': n <<= 20; break;
	case 'k': case 'K': n <<= 10; break;
	default: break;
	}
	return n;
}

/* ------------------------------------------------------------------ */
/* Bitmaps and regions */

static inline size_t
t1k_c4_granule(const t1k_c4 *g, const void *p)
{
	return (size_t)((const unsigned char *)p - g->lo) / T1K_GRANULE;
}

static inline unsigned char *
t1k_c4_at(const t1k_c4 *g, size_t granule)
{
	return g->lo + granule * T1K_GRANULE;
}

static inline void
t1k_c4_set(uint64_t *m, size_t i)
{
	m[i / 64] |= (uint64_t)1 << (i % 64);
}

/* Sets (on) or clears bits [i, i + n). */
static void
t1k_c4_fill(uint64_t *m, size_t i, size_t n, int on)
{
	while (n) {
		unsigned a = (unsigned)(i % 64), b = n < 64 - a ? a + (unsigned)n : 64;

		if (a == 0 && n >= 64) {
			size_t words = n / 64;

			memset(m + i / 64, on ? 0xff : 0, words * sizeof *m);
			i += words * 64;
			n -= words * 64;
			continue;
		}
		if (on) {
			m[i / 64] |= t1k_mask(a, b);
		} else {
			m[i / 64] &= ~t1k_mask(a, b);
		}
		i += b - a;
		n -= b - a;
	}
}

static inline size_t
t1k_c4_region_of(const t1k_c4 *g, const void *p)
{
	return (size_t)((const unsigned char *)p - g->lo) >> T1K_RSHIFT;
}

static inline unsigned char *
t1k_c4_base(const t1k_c4 *g, size_t r)
{
	return g->lo + (r << T1K_RSHIFT);
}

static inline int
t1k_c4_in_use(const t1k_c4 *g, const void *p)
{
	const unsigned char *q = (const unsigned char *)p;

	return q >= g->lo && q < t1k_c4_base(g, T1K_ACQUIRE(g->frontier))
	    && T1K_ACQUIRE(g->r[t1k_c4_region_of(g, q)].state) != T1K_R_FREE;
}

/*
 * The block holding an address in the heap, or null: the last start at or
 * before it, if the block reaches it. A huge run's block starts in the
 * run's first region; any other block, at most a region before the
 * address.
 */
static t1k_block *
t1k_c4_block_of(const t1k_c4 *g, const void *v)
{
	const unsigned char *p = (const unsigned char *)v;
	size_t r, i, w, stop;
	t1k_block *b;

	if (!t1k_c4_in_use(g, p)) {
		return 0;
	}
	r = t1k_c4_region_of(g, p);
	if (T1K_ACQUIRE(g->r[r].state) == T1K_R_HUGE) {
		b = (t1k_block *)(void *)t1k_c4_base(g, T1K_RELAXED(g->r[r].first));
		return p < (unsigned char *)b + (size_t)b->size * T1K_GRANULE ? b : 0;
	}
	i = t1k_c4_granule(g, p);
	stop = (r ? r - 1 : 0) * T1K_RWORDS;
	for (w = i / 64;; w--) {
		uint64_t m = T1K_RELAXED(g->starts[w]);

		if (w == i / 64) {
			m &= t1k_mask(0, (unsigned)(i % 64) + 1);
		}
		if (m) {
			b = (t1k_block *)(void *)t1k_c4_at(g, w * 64 + 63 - (size_t)__builtin_clzll(m));
			return p < (unsigned char *)b + (size_t)b->size * T1K_GRANULE ? b : 0;
		}
		if (w == stop) {
			return 0;
		}
	}
}

static inline void
t1k_c4_free_bit(t1k_c4 *g, size_t r, int on)
{
	if (on) {
		g->freemap[r / 64] |= (uint64_t)1 << (r % 64);
	} else {
		g->freemap[r / 64] &= ~((uint64_t)1 << (r % 64));
	}
}

/* The bytes of the regions in use, and of those evacuated and not yet
 * given back, which the program reads while the collector's thread
 * changes them (under the lock). */
static inline size_t
t1k_c4_used(const t1k_c4 *g)
{
	return T1K_RELAXED(g->used);
}

static inline size_t
t1k_c4_evacuating(const t1k_c4 *g)
{
	return T1K_RELAXED(g->evacuating);
}

/*
 * Takes a run of n free regions, as low as there is one, else at the
 * frontier (with the free regions just below it): its first, or T1K_NONE
 * when the reservation is exhausted. The regions are full and empty, and
 * all they will hold is allocated after any marking going on started.
 * Under the lock, as the collector's thread frees regions while the
 * program runs.
 */
static size_t
t1k_c4_take(t1k_c4 *g, size_t n)
{
	size_t r, start = 0, run = 0, i;

	pthread_mutex_lock(&g->lock);
	for (r = 0; r < g->frontier && g->nfree; r++) {
		if (r % 64 == 0 && !g->freemap[r / 64]) {
			r += 63;
			run = 0;
			continue;
		}
		if (!t1k_bit(g->freemap, r)) {
			run = 0;
			continue;
		}
		if (!run++) {
			start = r;
		}
		if (run == n) {
			break;
		}
	}
	if (run < n) {
		/* A run of free regions that reaches the frontier goes on past it. */
		if (!run || start + run != g->frontier) {
			start = g->frontier;
		}
		if (start + n > g->nregions) {
			pthread_mutex_unlock(&g->lock);
			return T1K_NONE;
		}
	}
	for (i = start; i < start + n; i++) {
		if (i < g->frontier) {
			t1k_c4_free_bit(g, i, 0);
			g->nfree--;
		}
		g->r[i].top = t1k_c4_base(g, i);
		T1K_RELEASE(g->r[i].tams, t1k_c4_base(g, i));
		T1K_RELEASE(g->r[i].fin, t1k_c4_base(g, i));
		/* Not fresh: only a round's run is, until it ends, and the
		 * collector's thread reads that while the program takes regions. */
		g->r[i].live = 0;
		g->r[i].lead = 0;
		T1K_RELEASE(g->r[i].state, (uint32_t)T1K_R_FULL);
	}
	if (start + n > g->frontier) {
		T1K_RELEASE(g->frontier, start + n);
	}
	__atomic_store_n(&g->used, g->used + n * T1K_REGION, __ATOMIC_RELAXED);
	pthread_mutex_unlock(&g->lock);
	return start;
}

/*
 * Gives a region back: its bits cleared and its pages to the system, which
 * is slow (they may be many, and the TLB is shot down), then, under the
 * lock, it is free. An evacuated region is as good as free before: it
 * stays out of the program's reach, and counts no more towards its
 * trigger and target.
 */
static void
t1k_c4_release(t1k_c4 *g, size_t r)
{
	unsigned char *base = t1k_c4_base(g, r);
	size_t n = (size_t)(g->r[r].top - base);
	int evac = g->r[r].state == T1K_R_EVAC || g->r[r].state == T1K_R_DEAD;

	t1k_c4_fill(g->starts, r * T1K_RGRANULES, T1K_RGRANULES, 0);
	t1k_c4_fill(g->live, r * T1K_RGRANULES, T1K_RGRANULES, 0);
	/* All of it: a huge page backs it whole once it is touched, and every
	 * page must be missing again, for a run to fault in when built. */
	if (n) {
		poison(base, n);
		madvise(base, T1K_REGION, MADV_DONTNEED);
	}
	pthread_mutex_lock(&g->lock);
	T1K_RELEASE(g->r[r].state, (uint32_t)T1K_R_FREE);
	g->r[r].top = base;
	g->r[r].live = 0;
	t1k_c4_free_bit(g, r, 1);
	g->nfree++;
	__atomic_store_n(&g->used, g->used - T1K_REGION, __ATOMIC_RELAXED);
	if (evac) {
		__atomic_store_n(&g->evacuating, g->evacuating - T1K_REGION, __ATOMIC_RELAXED);
	}
	pthread_mutex_unlock(&g->lock);
}

/* ------------------------------------------------------------------ */
/* What blocks, instances and roots refer to */

/* A reference slot's value, which the program may be writing. */
static inline unsigned char *
t1k_c4_load(unsigned char *slot)
{
	return __atomic_load_n((unsigned char **)(void *)slot, __ATOMIC_RELAXED);
}

static void *
t1k_c4_map(size_t bytes)
{
	void *p = mmap(0, bytes, PROT_READ | PROT_WRITE,
	    MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);

	return p == MAP_FAILED ? 0 : p;
}

/* ------------------------------------------------------------------ */
/* Marking */

/* A chunk to fill: a spare one, else a new one; under the lock. */
static t1k_chunk *
t1k_c4_chunk(t1k_c4 *g)
{
	t1k_chunk *c = g->spare;

	if (c) {
		g->spare = c->next;
	} else if (!(c = (t1k_chunk *)t1k_c4_map(sizeof *c))) {
		fprintf(stderr, "t1k: no memory for the collector's mark stack\n");
		abort();
	}
	c->n = 0;
	return c;
}

/* The oldest blocks of a worker's stack, nearest the roots and so the
 * most work, given up as a chunk to the workers that have none. */
static void
t1k_c4_share(t1k_c4 *g, t1k_c4_worker *w)
{
	t1k_chunk *c;

	pthread_mutex_lock(&g->lock);
	c = t1k_c4_chunk(g);
	memcpy(c->items, w->stack, T1K_CHUNK * sizeof *w->stack);
	c->n = T1K_CHUNK;
	c->next = g->chunks;
	g->chunks = c;
	pthread_cond_broadcast(&g->cond);
	pthread_mutex_unlock(&g->lock);
	w->len -= T1K_CHUNK;
	memmove(w->stack, w->stack + T1K_CHUNK, w->len * sizeof *w->stack);
}

static void
t1k_c4_push(t1k_c4 *g, unsigned char *b)
{
	t1k_c4_worker *w = t1k_c4_self;

	if (w->len == w->cap) {
		size_t cap = w->cap ? w->cap * 2 : 4096;
		unsigned char **s = (unsigned char **)t1k_c4_map(cap * sizeof *s);

		if (!s) {
			fprintf(stderr, "t1k: no memory for the collector's mark stack\n");
			abort();
		}
		if (w->stack) {
			memcpy(s, w->stack, w->len * sizeof *s);
			munmap(w->stack, w->cap * sizeof *s);
		}
		w->stack = s;
		w->cap = cap;
	}
	w->stack[w->len++] = b;
	if (w->len >= 2 * T1K_CHUNK && T1K_RELAXED(g->idle)) {
		t1k_c4_share(g, w);
	}
}

/* Sets bits [i, i + n) of a bitmap other workers set bits in too. */
static void
t1k_c4_fill_atomic(uint64_t *m, size_t i, size_t n)
{
	while (n) {
		unsigned a = (unsigned)(i % 64), b = n < 64 - a ? a + (unsigned)n : 64;

		if (a == 0 && b == 64) {
			__atomic_store_n(&m[i / 64], ~(uint64_t)0, __ATOMIC_RELAXED);
		} else {
			__atomic_fetch_or(&m[i / 64], t1k_mask(a, b), __ATOMIC_RELAXED);
		}
		i += b - a;
		n -= b - a;
	}
}

/* What a worker marked in a region, added to the region's count. */
static void
t1k_c4_live_flush(t1k_c4 *g, t1k_c4_worker *w)
{
	if (w->live_bytes) {
		__atomic_fetch_add(&g->r[w->live_r].live, w->live_bytes, __ATOMIC_RELAXED);
		w->live_bytes = 0;
	}
}

/*
 * The block an address is in, marked: claimed by its start's bit, which
 * one worker sets first, then every other granule of it live, but for a
 * huge block, which never moves, and so needs only its start marked.
 * What was allocated since marking started is live already, and its
 * blocks are left alone, since the program may be filling them.
 */
static void
t1k_c4_mark_ptr(t1k_c4 *g, unsigned char *p)
{
	t1k_block *b;
	t1k_c4_worker *w;
	size_t s, r, bytes;
	uint64_t bit;

	if (!t1k_c4_in_use(g, p) || p >= T1K_ACQUIRE(g->r[t1k_c4_region_of(g, p)].tams)) {
		return;
	}
	b = t1k_c4_block_of(g, p);
	if (!b) {
		return;
	}
	s = t1k_c4_granule(g, b);
	bit = (uint64_t)1 << (s % 64);
	if (T1K_RELAXED(g->live[s / 64]) & bit) {
		return;
	}
	r = t1k_c4_region_of(g, b);
	/* The claim sets the block's granules in its start's word at once. */
	{
		size_t a = s % 64, e = T1K_RELAXED(g->r[r].state) == T1K_R_HUGE ? a + 1 : a + b->size;

		if (__atomic_fetch_or(&g->live[s / 64], t1k_mask((unsigned)a, e > 64 ? 64 : (unsigned)e),
		    __ATOMIC_RELAXED) & bit) {
			return;
		}
		if (e > 64) {
			t1k_c4_fill_atomic(g->live, s - a + 64, e - 64);
		}
	}
	bytes = (size_t)b->size * T1K_GRANULE;
	w = t1k_c4_self;
	if (w->live_r != r) {
		t1k_c4_live_flush(g, w);
		w->live_r = r;
	}
	w->live_bytes += bytes;
	w->marked += bytes;
	t1k_c4_push(g, (unsigned char *)b);
}

static void
t1k_c4_mark_visit(void *cx, unsigned char *slot)
{
	t1k_c4 *g = (t1k_c4 *)cx;
	t1k_c4_mark_ptr(g, t1k_c4_load(slot));
}

/*
 * A worker's marking: it scans what its stack holds, then takes a chunk
 * another gave up, or what the program logged, a chunk's worth at a time;
 * with none of that, it waits idle. Once every worker is idle at once,
 * marking is done, as far as it can go while the program runs.
 */
static void
t1k_c4_mark_work(t1k_c4 *g)
{
	t1k_c4_worker *w = t1k_c4_self;
	unsigned char *logs[T1K_CHUNK];

	for (;;) {
		size_t n = 0, i;
		t1k_chunk *c = 0;

		while (w->len) {
			t1k_refs_block(g, (t1k_block *)(void *)w->stack[--w->len], t1k_c4_mark_visit);
		}
		pthread_mutex_lock(&g->lock);
		for (;;) {
			if (g->chunks) {
				c = g->chunks;
				g->chunks = c->next;
				break;
			}
			if (g->queue_len) {
				n = g->queue_len < T1K_CHUNK ? g->queue_len : T1K_CHUNK;
				g->queue_len -= n;
				memcpy(logs, g->queue + g->queue_len, n * sizeof *logs);
				break;
			}
			/* Idle, with every count it adds to up to date. */
			if (w->live_bytes) {
				pthread_mutex_unlock(&g->lock);
				t1k_c4_live_flush(g, w);
				pthread_mutex_lock(&g->lock);
				continue;
			}
			__atomic_store_n(&g->idle, g->idle + 1, __ATOMIC_RELAXED);
			if (g->idle == g->nworkers) {
				g->mark_done = 1;
				pthread_cond_broadcast(&g->cond);
			}
			while (!g->mark_done && !g->chunks && !g->queue_len && !T1K_RELAXED(g->quit)) {
				pthread_cond_wait(&g->cond, &g->lock);
			}
			if (g->mark_done || T1K_RELAXED(g->quit)) {
				pthread_mutex_unlock(&g->lock);
				t1k_c4_live_flush(g, w);
				return;
			}
			__atomic_store_n(&g->idle, g->idle - 1, __ATOMIC_RELAXED);
		}
		pthread_mutex_unlock(&g->lock);
		if (c) {
			for (i = 0; i < c->n; i++) {
				t1k_c4_push(g, c->items[i]);
			}
			pthread_mutex_lock(&g->lock);
			c->next = g->spare;
			g->spare = c;
			pthread_mutex_unlock(&g->lock);
		}
		for (i = 0; i < n; i++) {
			t1k_c4_mark_ptr(g, logs[i]);
		}
	}
}

static void t1k_c4_phase_work(t1k_c4 *g, int phase);

/*
 * Runs a phase on every worker: the collector's thread (or the program,
 * without one) starts it, does its part as the first worker, and waits
 * for the others to finish theirs.
 */
static void
t1k_c4_run_phase(t1k_c4 *g, int phase)
{
	pthread_mutex_lock(&g->lock);
	g->phase = phase;
	g->phase_gen++;
	g->finished = 0;
	g->mark_done = 0;
	__atomic_store_n(&g->idle, 0, __ATOMIC_RELAXED);
	pthread_cond_broadcast(&g->cond);
	pthread_mutex_unlock(&g->lock);
	t1k_c4_phase_work(g, phase);
	pthread_mutex_lock(&g->lock);
	while (g->finished < g->nworkers - 1 && !T1K_RELAXED(g->quit)) {
		pthread_cond_wait(&g->cond, &g->lock);
	}
	__atomic_store_n(&g->idle, 0, __ATOMIC_RELAXED);
	pthread_mutex_unlock(&g->lock);
}

/* A helper: it does its part of each phase the collector's thread runs. */
static void *
t1k_c4_helper(void *arg)
{
	t1k_c4_worker *w = (t1k_c4_worker *)arg;
	t1k_c4 *g = w->g;
	size_t seen = 0;

	t1k_c4_self = w;
	pthread_mutex_lock(&g->lock);
	for (;;) {
		int phase;

		while (g->phase_gen == seen && !T1K_RELAXED(g->quit)) {
			pthread_cond_wait(&g->cond, &g->lock);
		}
		if (T1K_RELAXED(g->quit)) {
			break;
		}
		seen = g->phase_gen;
		phase = g->phase;
		pthread_mutex_unlock(&g->lock);
		t1k_c4_phase_work(g, phase);
		pthread_mutex_lock(&g->lock);
		g->finished++;
		pthread_cond_broadcast(&g->cond);
	}
	pthread_mutex_unlock(&g->lock);
	return 0;
}

/* ------------------------------------------------------------------ */
/* Evacuation */

/* The granules region r starts with that belong to a live block of the
 * region before. */
static uint32_t
t1k_c4_lead(const t1k_c4 *g, size_t r)
{
	size_t base = r * T1K_RGRANULES, i;

	for (i = base; i < base + T1K_RGRANULES; i++) {
		if (t1k_bit(g->starts, i) || !t1k_bit(g->live, i)) {
			break;
		}
	}
	return (uint32_t)(i - base);
}

/* The granules past region r of a live block that starts in it at or
 * after granule from. */
static size_t
t1k_c4_tail(const t1k_c4 *g, size_t r, size_t from)
{
	size_t end = (r + 1) * T1K_RGRANULES, w;

	for (w = end / 64; w-- > from / 64;) {
		uint64_t m = g->starts[w];

		if (w == from / 64) {
			m &= t1k_mask((unsigned)(from % 64), 64);
		}
		if (m) {
			size_t s = w * 64 + 63 - (size_t)__builtin_clzll(m);
			const t1k_block *b = (const t1k_block *)(const void *)t1k_c4_at(g, s);

			return t1k_bit(g->live, s) && s + b->size > end ? s + b->size - end : 0;
		}
	}
	return 0;
}

/* The granules that move out of an evacuated region, its tail included. */
static size_t
t1k_c4_moving(const t1k_c4 *g, size_t r)
{
	size_t base = r * T1K_RGRANULES, from = base + g->r[r].lead, n = 0, w;

	for (w = from / 64; w < (base + T1K_RGRANULES) / 64; w++) {
		uint64_t m = g->live[w];

		if (w == from / 64) {
			m &= t1k_mask((unsigned)(from % 64), 64);
		}
		n += (size_t)__builtin_popcountll(m);
	}
	return n + t1k_c4_tail(g, r, from);
}

/* The new address of a live block that starts in an evacuated region. */
static unsigned char *
t1k_c4_forward(const t1k_c4 *g, const t1k_block *b)
{
	size_t s = t1k_c4_granule(g, b), r = s / T1K_RGRANULES, base = r * T1K_RGRANULES;
	const t1k_region *x = &g->r[r];
	size_t from = base + x->lead, ws = s - s % 64;
	unsigned a = from > ws ? (unsigned)(from - ws) : 0;
	uint64_t m = g->live[s / 64] & t1k_mask(a, (unsigned)(s % 64));

	return x->to + ((size_t)x->prefix[(s - base) / 64] + (size_t)__builtin_popcountll(m)) * T1K_GRANULE;
}

/*
 * An address forwarded, if what is at it moves: into a live block of an
 * evacuated region, or into the tail of one that runs into the next.
 */
static unsigned char *
t1k_c4_forwarded(const t1k_c4 *g, unsigned char *v)
{
	t1k_block *b;
	size_t r;

	if (v < g->lo || v >= g->hi || !g->moving[r = t1k_c4_region_of(g, v)]) {
		return v;
	}
	/* In the region after an evacuated one, only the tail of that one's
	 * last block moves; past it, the program may be allocating. */
	if (T1K_RELAXED(g->r[r].state) != T1K_R_EVAC
	    && (r == 0 || T1K_RELAXED(g->r[r - 1].state) != T1K_R_EVAC
		|| v >= t1k_c4_base(g, r) + g->r[r - 1].tail * T1K_GRANULE)) {
		return v;
	}
	b = t1k_c4_block_of(g, v);
	if (!b || T1K_RELAXED(g->r[t1k_c4_region_of(g, b)].state) != T1K_R_EVAC) {
		return v;
	}
	return t1k_c4_forward(g, b) + (v - (unsigned char *)b);
}

/* A reference forwarded, with the program stopped. */
static void
t1k_c4_fix_visit(void *cx, unsigned char *slot)
{
	t1k_c4 *g = (t1k_c4 *)cx;
	unsigned char *v = t1k_c4_load(slot), *n = t1k_c4_forwarded(g, v);

	if (n != v) {
		memcpy(slot, &n, sizeof n);
	}
}

/* A reference forwarded while the program runs, unless it has stored
 * another meanwhile. */
static void
t1k_c4_heal_visit(void *cx, unsigned char *slot)
{
	t1k_c4 *g = (t1k_c4 *)cx;
	unsigned char *v = t1k_c4_load(slot), *n = t1k_c4_forwarded(g, v);

	if (n != v) {
		__atomic_compare_exchange_n((unsigned char **)(void *)slot, &v, n, 0, __ATOMIC_RELAXED,
		    __ATOMIC_RELAXED);
	}
}

/* The live granules of word w of the live bitmap, in region r: those
 * marked, and those allocated since marking started, which are live
 * without marks. */
static inline uint64_t
t1k_c4_live_word(const t1k_c4 *g, size_t r, size_t w)
{
	size_t young = t1k_c4_granule(g, T1K_ACQUIRE(g->r[r].tams));

	if (w * 64 >= young) {
		return ~(uint64_t)0;
	}
	if (w * 64 + 64 <= young) {
		return g->live[w];
	}
	return g->live[w] | t1k_mask((unsigned)(young % 64), 64);
}

/* Whether the block at granule s of region r is live: marked, or young. */
static inline int
t1k_c4_young_or_live(const t1k_c4 *g, size_t r, size_t s)
{
	return t1k_bit(g->live, s) || s >= t1k_c4_granule(g, T1K_ACQUIRE(g->r[r].tams));
}

/* Calls f on the references of the live blocks of region r: those whose
 * start is marked, or every block in the run evacuation moved to. */
static void
t1k_c4_region_refs(t1k_c4 *g, size_t r, t1k_visit *f)
{
	size_t base = r * T1K_RGRANULES, end = t1k_c4_granule(g, g->r[r].top), w;
	int all = g->r[r].fresh;

	if (g->r[r].state == T1K_R_HUGE) {
		if (g->r[r].first == r && t1k_c4_young_or_live(g, r, base)) {
			t1k_refs_block(g, (t1k_block *)(void *)t1k_c4_base(g, r), f);
		}
		return;
	}
	for (w = base / 64; w * 64 < end; w++) {
		uint64_t m = all ? g->starts[w] : g->starts[w] & t1k_c4_live_word(g, r, w);

		while (m) {
			size_t s = w * 64 + (size_t)__builtin_ctzll(m);

			m &= m - 1;
			if (s < end) {
				t1k_refs_block(g, (t1k_block *)(void *)t1k_c4_at(g, s), f);
			}
		}
	}
}

/* The references of every live block, given to f. */
static void
t1k_c4_heap_refs(t1k_c4 *g, t1k_visit *f)
{
	size_t r;

	for (r = 0; r < g->frontier; r++) {
		if (g->r[r].state != T1K_R_FREE && g->r[r].state != T1K_R_EVAC && g->r[r].state != T1K_R_DEAD) {
			t1k_c4_region_refs(g, r, f);
		}
	}
}

static int
t1k_c4_by_live(const void *a, const void *b)
{
	const t1k_region *x = *(t1k_region *const *)a, *y = *(t1k_region *const *)b;

	return x->live < y->live ? -1 : x->live > y->live;
}

/* No region evacuated whose lead would stay behind: in order, so that
 * one kept keeps the next if that one's lead is its tail. */
static void
t1k_c4_settle(t1k_c4 *g)
{
	size_t r;

	for (r = 0; r < g->frontier; r++) {
		if (g->r[r].state == T1K_R_EVAC && g->r[r].lead
		    && (r == 0 || g->r[r - 1].state != T1K_R_EVAC)) {
			g->r[r].state = T1K_R_FULL;
		}
	}
}

static void t1k_c4_check(t1k_c4 *g, t1k_vm *vm);

/* Gives back a region evacuated, and drops the marks of the tail of its
 * last block in the next region, which moved with it. */
static void
t1k_c4_vacate(t1k_c4 *g, size_t r)
{
	if (g->r[r].tail && r + 1 < g->frontier) {
		t1k_c4_fill(g->live, (r + 1) * T1K_RGRANULES, g->r[r].tail, 0);
	}
	t1k_c4_release(g, r);
}

/*
 * Plans a round of evacuation: chooses the sparsest regions left, as many
 * as the memory free below the limit can take, gives their live blocks
 * new addresses in one run of fresh regions, in order (a region's place
 * in the run, then a prefix per 64 granules), and takes the run, which is
 * empty if what is evacuated holds nothing live. Marks where what moves
 * may be referred to, and lists the evacuated regions. 0 if there is
 * nothing to evacuate.
 */
static int
t1k_c4_plan(t1k_c4 *g)
{
	size_t n = g->frontier, r, k, ncand = 0, moving = 0, budget, at = 0, chosen = 0;

	for (r = 0; r < n; r++) {
		if (g->r[r].state == T1K_R_FULL && !g->r[r].fresh && g->r[r].live <= T1K_SPARSE
		    && g->r[r].tams >= g->r[r].top) {
			g->cand[ncand++] = &g->r[r];
		}
	}
	qsort(g->cand, ncand, sizeof *g->cand, t1k_c4_by_live);
	budget = g->limit > t1k_c4_used(g) ? (g->limit - t1k_c4_used(g)) / T1K_REGION : 0;
	for (k = 0; k < ncand; k++) {
		if ((moving + g->cand[k]->live + T1K_REGION - 1) / T1K_REGION > budget) {
			break;
		}
		moving += g->cand[k]->live;
		g->cand[k]->state = T1K_R_EVAC;
	}
	for (r = 0; r < n; r++) {
		if (g->r[r].state == T1K_R_EVAC) {
			g->r[r].lead = t1k_c4_lead(g, r);
		}
	}
	t1k_c4_settle(g);
	for (r = 0; r < n; r++) {
		t1k_region *x = &g->r[r];
		size_t base = r * T1K_RGRANULES, from = base + x->lead, w;

		if (x->state != T1K_R_EVAC) {
			continue;
		}
		chosen++;
		x->off = at;
		x->prefix = g->prefixes + r * T1K_RWORDS;
		for (w = 0; w < T1K_RWORDS; w++) {
			size_t ws = base + w * 64;
			unsigned a = from > ws ? (from - ws >= 64 ? 64 : (unsigned)(from - ws)) : 0;

			x->prefix[w] = (uint32_t)(at - x->off);
			at += (size_t)__builtin_popcountll(g->live[ws / 64] & t1k_mask(a, 64));
		}
		x->tail = t1k_c4_tail(g, r, from);
		at += x->tail;
		x->len = at - x->off;
	}
	if (!chosen) {
		return 0;
	}
	g->to_count = (at * T1K_GRANULE + T1K_REGION - 1) / T1K_REGION;
	g->to_first = g->to_count ? t1k_c4_take(g, g->to_count) : T1K_NONE;
	if (g->to_count && g->to_first == T1K_NONE) {
		/* Nowhere to move to: only regions that hold nothing live go. */
		for (r = 0; r < n; r++) {
			if (g->r[r].state == T1K_R_EVAC && t1k_c4_moving(g, r)) {
				g->r[r].state = T1K_R_FULL;
			}
		}
		t1k_c4_settle(g);
		g->to_count = 0;
	}
	g->nev = 0;
	for (r = 0; r < n; r++) {
		if (g->r[r].state == T1K_R_EVAC) {
			__atomic_store_n(&g->evacuating, g->evacuating + T1K_REGION, __ATOMIC_RELAXED);
			g->evlist[g->nev++] = r;
			g->moving[r] = 1;
			if (r + 1 < g->nregions) {
				g->moving[r + 1] = 1;
			}
			if (g->to_count) {
				g->r[r].to = t1k_c4_base(g, g->to_first) + g->r[r].off * T1K_GRANULE;
			}
		}
	}
	if (g->to_count) {
		g->to_lo = t1k_c4_base(g, g->to_first);
		g->to_end = g->to_lo + at * T1K_GRANULE;
		for (k = 0; k < g->to_count; k++) {
			t1k_region *x = &g->r[g->to_first + k];
			unsigned char *base = t1k_c4_base(g, g->to_first + k), *end = base + T1K_REGION;

			x->top = g->to_end > end ? end : g->to_end;
			x->live = (size_t)(x->top - base);
			x->fresh = 1;
		}
	}
	return 1;
}

/* What moves, copied with the program stopped, and where the copies
 * start. */
static void
t1k_c4_copy(t1k_c4 *g)
{
	size_t e, w;

	for (e = 0; e < g->nev; e++) {
		size_t base = g->evlist[e] * T1K_RGRANULES;

		for (w = base / 64; w < (base + T1K_RGRANULES) / 64; w++) {
			uint64_t m = g->starts[w] & g->live[w];

			while (m) {
				t1k_block *b = (t1k_block *)(void *)t1k_c4_at(g, w * 64 + (size_t)__builtin_ctzll(m));
				size_t bytes = (size_t)b->size * T1K_GRANULE;
				unsigned char *d = t1k_c4_forward(g, b);

				m &= m - 1;
				unpoison(d, bytes);
				memcpy(d, b, bytes);
				t1k_c4_set(g->starts, t1k_c4_granule(g, d));
				g->moved += bytes;
			}
		}
	}
}

/* A round done: the evacuated regions go, and the marks of where what
 * moved could be referred to. */
static void
t1k_c4_vacate_all(t1k_c4 *g)
{
	size_t e;

	for (e = 0; e < g->nev; e++) {
		size_t r = g->evlist[e];

		g->moving[r] = 0;
		if (r + 1 < g->nregions) {
			g->moving[r + 1] = 0;
		}
		t1k_c4_vacate(g, r);
	}
	g->nev = 0;
}

/* A round of evacuation with the program stopped. 0 if it had nothing to
 * evacuate. */
static int
t1k_c4_evacuate(t1k_c4 *g, t1k_vm *vm)
{
	if (!t1k_c4_plan(g)) {
		return 0;
	}
	if (g->to_count) {
		t1k_c4_copy(g);
		t1k_refs_roots(g, vm, t1k_c4_fix_visit);
		t1k_c4_heap_refs(g, t1k_c4_fix_visit);
	}
	if (g->verify) {
		t1k_c4_check(g, vm);
	}
	t1k_c4_vacate_all(g);
	return 1;
}

/* ------------------------------------------------------------------ */
/* Building the pages of the run while the program runs */

/* The granule from which the k-th granule that moves out of evacuated
 * region r comes: the prefixes find its word, then its bit. */
static size_t
t1k_c4_source(const t1k_c4 *g, size_t r, size_t k)
{
	const t1k_region *x = &g->r[r];
	size_t base = r * T1K_RGRANULES, from = base + x->lead, nlive = x->len - x->tail;
	size_t lo = 0, hi = T1K_RWORDS - 1, ws, j;
	uint64_t m;

	if (k >= nlive) {
		return base + T1K_RGRANULES + (k - nlive);
	}
	while (lo < hi) {
		size_t mid = (lo + hi + 1) / 2;

		if (x->prefix[mid] <= k) {
			lo = mid;
		} else {
			hi = mid - 1;
		}
	}
	ws = base + lo * 64;
	m = g->live[ws / 64] & t1k_mask(from > ws ? (from - ws >= 64 ? 64 : (unsigned)(from - ws)) : 0, 64);
	for (j = k - x->prefix[lo]; j; j--) {
		m &= m - 1;
	}
	return ws + (size_t)__builtin_ctzll(m);
}

/* Where the builder of this thread copies to: the source run, its end,
 * and the place in the page buffer it went to. */
static _Thread_local unsigned char *t1k_c4_bsrc, *t1k_c4_bend, *t1k_c4_bbuf;

/* A reference copied into the page buffer, forwarded there. */
static void
t1k_c4_build_visit(void *cx, unsigned char *slot)
{
	t1k_c4 *g = (t1k_c4 *)cx;
	unsigned char *p, *v, *n;

	if (slot < t1k_c4_bsrc || slot >= t1k_c4_bend) {
		return;
	}
	p = t1k_c4_bbuf + (slot - t1k_c4_bsrc);
	memcpy(&v, p, sizeof v);
	n = t1k_c4_forwarded(g, v);
	if (n != v) {
		memcpy(p, &n, sizeof n);
	}
}

/*
 * Builds the page of the run at dst in buf: the granules that move to it,
 * copied run by run of live granules, with their references forwarded,
 * and where its blocks start marked; zeros past the run's content.
 */
static void
t1k_c4_build(t1k_c4 *g, unsigned char *dst, unsigned char *buf)
{
	size_t per = g->page / T1K_GRANULE, pos = 0, kt = (size_t)(dst - g->to_lo) / T1K_GRANULE;
	size_t lo = 0, hi = g->nev - 1, e, k;

	memset(buf, 0, g->page);
	while (lo < hi) {
		size_t mid = (lo + hi + 1) / 2;

		if (g->r[g->evlist[mid]].off <= kt) {
			lo = mid;
		} else {
			hi = mid - 1;
		}
	}
	e = lo;
	k = kt - g->r[g->evlist[e]].off;
	while (pos < per && e < g->nev) {
		size_t r = g->evlist[e], src, n = 1;
		const t1k_region *x = &g->r[r];
		t1k_block *b;

		if (k >= x->len) {
			e++;
			k = 0;
			continue;
		}
		src = t1k_c4_source(g, r, k);
		while (pos + n < per && k + n < x->len && t1k_bit(g->live, src + n)) {
			n++;
		}
		memcpy(buf + pos * T1K_GRANULE, t1k_c4_at(g, src), n * T1K_GRANULE);
		/* The blocks of the run: where they start, their references. */
		t1k_c4_bsrc = t1k_c4_at(g, src);
		t1k_c4_bend = t1k_c4_bsrc + n * T1K_GRANULE;
		t1k_c4_bbuf = buf + pos * T1K_GRANULE;
		for (b = t1k_c4_block_of(g, t1k_c4_bsrc); b && (unsigned char *)b < t1k_c4_bend;
		    b = (t1k_block *)(void *)((unsigned char *)b + (size_t)b->size * T1K_GRANULE)) {
			if ((unsigned char *)b >= t1k_c4_bsrc) {
				size_t i = t1k_c4_granule(g, dst) + pos + (size_t)((unsigned char *)b - t1k_c4_bsrc) / T1K_GRANULE;

				__atomic_fetch_or(&g->starts[i / 64], (uint64_t)1 << (i % 64), __ATOMIC_RELAXED);
			}
			t1k_refs_block_in(g, b, t1k_c4_bsrc, t1k_c4_bend, t1k_c4_build_visit);
		}
		pos += n;
		k += n;
	}
}

/* Claims the page of the run at p, to build it: 0 if another has. */
static int
t1k_c4_claim(t1k_c4 *g, unsigned char *p)
{
	size_t i = (size_t)(p - g->to_lo) / g->page;

	uint64_t bit = (uint64_t)1 << (i % 64);

	return !(__atomic_fetch_or(&g->built[i / 64], bit, __ATOMIC_ACQ_REL) & bit);
}

/* Installs a page built, which wakes the program if it waits for it. */
static void
t1k_c4_install(t1k_c4 *g, unsigned char *dst, unsigned char *buf)
{
	struct uffdio_copy c;

	for (;;) {
		memset(&c, 0, sizeof c);
		c.dst = (uintptr_t)dst;
		c.src = (uintptr_t)buf;
		c.len = g->page;
		if (ioctl(g->uffd, UFFDIO_COPY, &c) == 0 || errno == EEXIST) {
			break;
		}
		if (errno != EAGAIN) {
			fprintf(stderr, "t1k: the collector cannot install a page: %s\n", strerror(errno));
			abort();
		}
	}
	__atomic_fetch_add(&g->pages, 1, __ATOMIC_RELAXED);
}

/* The thread that serves the program's faults on pages of the run not
 * built yet: it builds each, unless another builds it already, whose
 * installing wakes the program. */
static void *
t1k_c4_pager(void *arg)
{
	t1k_c4 *g = (t1k_c4 *)arg;
	unsigned char *buf = (unsigned char *)t1k_c4_map(g->page);
	struct pollfd pf[2];

	if (!buf) {
		fprintf(stderr, "t1k: no memory for the collector's pager\n");
		abort();
	}
	pf[0].fd = g->uffd;
	pf[0].events = POLLIN;
	pf[1].fd = g->wakefd;
	pf[1].events = POLLIN;
	for (;;) {
		struct uffd_msg m;
		unsigned char *p;
		int inrun, claimed;

		if (poll(pf, 2, -1) < 0) {
			continue;
		}
		if (pf[1].revents) {
			break;
		}
		if (read(g->uffd, &m, sizeof m) != (ssize_t)sizeof m || m.event != UFFD_EVENT_PAGEFAULT) {
			continue;
		}
		p = (unsigned char *)(uintptr_t)(m.arg.pagefault.address & ~(uint64_t)(g->page - 1));
		__atomic_fetch_add(&g->faults, 1, __ATOMIC_RELAXED);
		/* In the round the collector set up, claimed under the lock, so
		 * that a fault read late never claims a page of the next round
		 * the collector is clearing the claims of; a fault on a page
		 * installed since needs nothing. */
		pthread_mutex_lock(&g->lock);
		inrun = g->relocating && p >= g->to_lo && p < g->to_end;
		claimed = inrun && t1k_c4_claim(g, p);
		pthread_mutex_unlock(&g->lock);
		if (claimed) {
			t1k_c4_build(g, p, buf);
			t1k_c4_install(g, p, buf);
			__atomic_fetch_add(&g->installed, 1, __ATOMIC_RELEASE);
		} else if (!inrun) {
			struct uffdio_range w;

			w.start = (uintptr_t)p;
			w.len = g->page;
			ioctl(g->uffd, UFFDIO_WAKE, &w);
		}
	}
	return 0;
}

/* ------------------------------------------------------------------ */
/* Checking (T1K_GC_VERIFY) */

/* A reference into the heap must be into a block in use, in a region
 * that stays. */
static void
t1k_c4_check_visit(void *cx, unsigned char *slot)
{
	t1k_c4 *g = (t1k_c4 *)cx;
	unsigned char *v = t1k_c4_load(slot);
	t1k_block *b;
	size_t r;

	if (v < g->lo || v >= g->hi) {
		return;
	}
	r = t1k_c4_region_of(g, v);
	b = t1k_c4_block_of(g, v);
	if (b && g->r[t1k_c4_region_of(g, b)].state != T1K_R_EVAC && (b->info & T1K_USED)
	    && b->size >= t1k_granules(T1K_HDR) && b->u.type) {
		return;
	}
	if (g->bad++ < 8) {
		fprintf(stderr, "t1k: heap check: %p, at %p, in region %zu (%s), is in no block\n",
		    (void *)v, (void *)slot, r,
		    r >= g->frontier || g->r[r].state == T1K_R_FREE ? "free" :
		    g->r[r].state == T1K_R_EVAC ? "evacuated" : "in use");
	}
}

static void
t1k_c4_check(t1k_c4 *g, t1k_vm *vm)
{
	g->bad = 0;
	t1k_refs_roots(g, vm, t1k_c4_check_visit);
	t1k_c4_heap_refs(g, t1k_c4_check_visit);
	if (g->bad) {
		fprintf(stderr, "t1k: heap check failed after collection %zu: %zu bad references\n",
		    g->collections, g->bad);
		abort();
	}
}

/* ------------------------------------------------------------------ */
/* Collecting */

/*
 * The limit, from the process's memory or the host's cap if less: four
 * regions at least (one to allocate in, one to move to, and room for both
 * to fill), with a reserve, an eighth of it and a region at least, kept
 * free for evacuation, and the least target before collecting.
 */
static void
t1k_c4_set_limit(t1k_c4 *g)
{
	size_t l = g->host_limit && g->host_limit < g->base_limit ? g->host_limit : g->base_limit;

	g->limit = l < 4 * T1K_REGION ? 4 * T1K_REGION : l / T1K_REGION * T1K_REGION;
	g->reserve = g->limit / 8 / T1K_REGION * T1K_REGION;
	g->reserve = g->reserve < T1K_REGION ? T1K_REGION : g->reserve;
	g->min_target = T1K_MIN_TARGET < g->limit / 16 ? T1K_MIN_TARGET : g->limit / 16;
}

/* What the host may read of the heap, as of now; under the lock. */
static void
t1k_c4_publish(t1k_c4 *g)
{
	t1k_heap_stats *s = &g->published;

	s->collections = g->collections;
	s->live = g->marked;
	s->in_use = t1k_c4_used(g);
	s->limit = g->limit;
	s->moved = g->moved;
	s->pauses = g->pauses;
	s->pause_ns = g->pause_ns;
	s->pause_max_ns = g->pause_max;
	s->workers = (unsigned)g->nworkers;
}

/* Marking starts: each region's top recorded, the roots marked. */
static void
t1k_c4_begin(t1k_c4 *g, t1k_vm *vm)
{
	size_t r;

	g->collections++;
	/* The region allocated in is retired, so that it holds nothing
	 * allocated during marking and may be evacuated in this cycle; the
	 * program goes on in another, young one. */
	if (g->alloc != T1K_NONE) {
		T1K_RELEASE(g->r[g->alloc].state, (uint32_t)T1K_R_FULL);
		g->alloc = T1K_NONE;
	}
	for (r = 0; r < g->frontier; r++) {
		g->r[r].live = 0;
		T1K_RELEASE(g->r[r].tams, g->r[r].top);
	}
	for (r = 0; r < g->nworkers; r++) {
		g->workers[r].marked = 0;
	}
	t1k_refs_roots(g, vm, t1k_c4_mark_visit);
}

/* After evacuating: the marks go, allocation goes on where it was if that
 * stays, else after the last block moved, and the next target and trigger
 * follow from what is live. */
static void
t1k_c4_settle_heap(t1k_c4 *g, size_t old, size_t last)
{
	size_t r;

	for (r = 0; r < g->frontier; r++) {
		size_t base = r * T1K_RGRANULES;

		g->r[r].fresh = 0;
		if (g->r[r].state == T1K_R_HUGE) {
			t1k_c4_fill(g->live, base, 1, 0);
		} else if (g->r[r].state != T1K_R_FREE) {
			t1k_c4_fill(g->live, base, t1k_c4_granule(g, g->r[r].top) - base, 0);
		}
	}
	if (old != T1K_NONE && g->r[old].state == T1K_R_FULL) {
		g->alloc = old;
	} else if (last != T1K_NONE && g->r[last].state == T1K_R_FULL
	    && g->r[last].top < t1k_c4_base(g, last + 1)) {
		g->alloc = last;
	}
	if (g->alloc != T1K_NONE) {
		g->r[g->alloc].state = T1K_R_ALLOC;
	}
}

/*
 * Room to grow: as much again as is live, keeping the reserve. The next
 * cycle starts halfway there, or earlier when what a cycle needs before
 * it frees memory, as measured, with half again to spare and a region,
 * would not fit in the other half, so that the program does not wait for
 * it; but after an eighth of the room at least, so that cycles do not run
 * back to back for nothing. Never later: what a cycle needs is measured
 * short when the program waited, as it allocates nothing meanwhile.
 */
static void
t1k_c4_targets(t1k_c4 *g)
{
	size_t room, least;

	g->target = g->marked * 2 < g->min_target ? g->min_target : g->marked * 2;
	if (g->target > g->limit - g->reserve) {
		g->target = g->limit - g->reserve;
	}
	room = g->target > g->marked ? g->target - g->marked : 0;
	least = g->marked + room / 8;
	g->trigger = g->marked + room / 2;
	if (g->need > 0) {
		double need = g->need * 1.5 + (double)T1K_REGION;
		size_t paced = (double)g->target > need ? g->target - (size_t)need : 0;

		paced = paced < least ? least : paced;
		g->trigger = paced < g->trigger ? paced : g->trigger;
	}
}

/*
 * Objects start moving while the program runs: the run, registered for
 * missing faults, is built as it is touched; the roots are updated, and
 * the load barrier turned on. The tops now bound what the collector's
 * thread heals. 0 if the run cannot be registered.
 */
static int
t1k_c4_begin_moving(t1k_c4 *g, t1k_vm *vm)
{
	struct uffdio_register reg;
	size_t r;

	memset(&reg, 0, sizeof reg);
	reg.range.start = (uintptr_t)g->to_lo;
	reg.range.len = g->to_count * T1K_REGION;
	reg.mode = UFFDIO_REGISTER_MODE_MISSING;
	if (ioctl(g->uffd, UFFDIO_REGISTER, &reg) != 0) {
		return 0;
	}
	unpoison(g->to_lo, (size_t)(g->to_end - g->to_lo));
	g->installed = 0;
	for (r = 0; r < g->frontier; r++) {
		T1K_RELEASE(g->r[r].fin, g->r[r].top);
	}
	t1k_refs_roots(g, vm, t1k_c4_fix_visit);
	g->moved += (size_t)(g->to_end - g->to_lo);
	/* The pager claims under the lock, and sees the round from then on. */
	pthread_mutex_lock(&g->lock);
	memset(g->built, 0, (g->to_count * T1K_REGION / g->page + 63) / 64 * sizeof(uint64_t));
	g->relocating = 1;
	pthread_mutex_unlock(&g->lock);
	vm->relocating = 1;
	return 1;
}

/*
 * Marking done, with the program stopped. Dead huge runs go. In a cycle
 * of the collector's thread with userfaultfd, a round of evacuation is
 * planned and objects start moving while the program runs (1). Else
 * rounds of evacuation compact the heap in the pause while they free
 * memory, each making room for the next, so that even a heap at its
 * limit compacts (0).
 */
static int
t1k_c4_finish(t1k_c4 *g, t1k_vm *vm, int concurrent)
{
	size_t r, k, last = T1K_NONE, old = g->alloc;

	if (old != T1K_NONE) {
		g->r[old].state = T1K_R_FULL;
		g->alloc = T1K_NONE;
	}
	if (!g->prefixes) {
		g->prefixes = (uint32_t *)t1k_c4_map(g->nregions * T1K_RWORDS * sizeof(uint32_t));
		g->cand = (t1k_region **)t1k_c4_map(g->nregions * sizeof *g->cand);
		g->evlist = (size_t *)t1k_c4_map(g->nregions * sizeof *g->evlist);
		g->dead = (size_t *)t1k_c4_map(g->nregions * sizeof *g->dead);
		g->built = (uint64_t *)t1k_c4_map((g->nregions * (T1K_REGION / g->page) + 63) / 64 * sizeof(uint64_t));
		if (!g->prefixes || !g->cand || !g->evlist || !g->dead || !g->built) {
			fprintf(stderr, "t1k: no memory for the collector's tables\n");
			abort();
		}
	}
	/* Dead huge runs go: with the collector's thread, after the pause,
	 * since giving pages back is slow; they are as good as free. */
	for (r = 0; r < g->frontier; r++) {
		if (g->r[r].state == T1K_R_HUGE && g->r[r].first == r
		    && !t1k_c4_young_or_live(g, r, r * T1K_RGRANULES)) {
			for (k = r; k < g->frontier && g->r[k].state == T1K_R_HUGE && g->r[k].first == r; k++) {
				if (g->threaded) {
					T1K_RELEASE(g->r[k].state, (uint32_t)T1K_R_DEAD);
					__atomic_store_n(&g->evacuating, g->evacuating + T1K_REGION, __ATOMIC_RELAXED);
					g->dead[g->ndead++] = k;
				} else {
					t1k_c4_release(g, k);
				}
			}
		}
	}
	/* What the workers marked, and what was allocated while marking went
	 * on, which is live. */
	g->marked = 0;
	for (r = 0; r < g->nworkers; r++) {
		g->marked += g->workers[r].marked;
	}
	for (r = 0; r < g->frontier; r++) {
		if (g->r[r].state != T1K_R_FREE && g->r[r].tams < g->r[r].top) {
			g->marked += (size_t)(g->r[r].top - g->r[r].tams);
		}
	}
	if (concurrent && g->uffd >= 0) {
		g->to_count = 0;
		if (t1k_c4_plan(g)) {
			if (g->to_count && t1k_c4_begin_moving(g, vm)) {
				if (old != T1K_NONE && g->r[old].state == T1K_R_FULL) {
					g->alloc = old;
					g->r[old].state = T1K_R_ALLOC;
				}
				t1k_c4_targets(g);
				return 1;
			}
			if (g->to_count) {
				t1k_c4_copy(g);
				t1k_refs_roots(g, vm, t1k_c4_fix_visit);
				t1k_c4_heap_refs(g, t1k_c4_fix_visit);
				last = g->to_first + g->to_count - 1;
			}
			if (g->verify) {
				t1k_c4_check(g, vm);
			}
			t1k_c4_vacate_all(g);
		}
	} else {
		for (;;) {
			size_t before = t1k_c4_used(g);

			g->to_count = 0;
			if (!t1k_c4_evacuate(g, vm)) {
				break;
			}
			if (g->to_count) {
				last = g->to_first + g->to_count - 1;
			}
			if (t1k_c4_used(g) >= before) {
				break;
			}
		}
	}
	g->to_count = 0;
	t1k_c4_settle_heap(g, old, last);
	t1k_c4_targets(g);
	return 0;
}

/* A whole collection, by the program itself, stopped: without a thread. */
static void
t1k_c4_collect(t1k_vm *vm)
{
	t1k_c4 *g = vm->c4;

	t1k_c4_self = &g->workers[0];
	t1k_c4_begin(g, vm);
	t1k_c4_run_phase(g, T1K_P_MARK);
	t1k_c4_finish(g, vm, 0);
}

/* ------------------------------------------------------------------ */
/* The collector's thread, and the program's side of it */

static uint64_t
t1k_c4_now(void)
{
	struct timespec t;

	clock_gettime(CLOCK_MONOTONIC, &t);
	return (uint64_t)t.tv_sec * 1000000000u + (uint64_t)t.tv_nsec;
}

/* Stops the program: asks it to park at its next safepoint, and waits
 * until it has, or is outside t1k_run. */
static void
t1k_c4_pause(t1k_c4 *g)
{
	pthread_mutex_lock(&g->lock);
	g->request = 1;
	__atomic_store_n(&g->vm->safepoint, 1, __ATOMIC_RELAXED);
	while (g->mutator == T1K_M_RUNNING) {
		pthread_cond_wait(&g->cond, &g->lock);
	}
	pthread_mutex_unlock(&g->lock);
	g->pause_at = t1k_c4_now();
}

/* Lets the program go on. */
static void
t1k_c4_resume(t1k_c4 *g)
{
	uint64_t ns = t1k_c4_now() - g->pause_at;

	g->pauses++;
	g->pause_ns += ns;
	g->pause_max = ns > g->pause_max ? ns : g->pause_max;
	pthread_mutex_lock(&g->lock);
	t1k_c4_publish(g);
	g->request = 0;
	__atomic_store_n(&g->vm->safepoint, 0, __ATOMIC_RELAXED);
	pthread_cond_broadcast(&g->cond);
	pthread_mutex_unlock(&g->lock);
}

/* The live blocks of region r that were there when objects started
 * moving, marked or young, healed: what has been allocated since refers
 * to nothing old. */
static void
t1k_c4_heal_region(t1k_c4 *g, size_t r)
{
	t1k_region *x = &g->r[r];
	size_t base = r * T1K_RGRANULES, end = t1k_c4_granule(g, T1K_ACQUIRE(x->fin)), w;

	if (T1K_ACQUIRE(x->state) == T1K_R_HUGE) {
		if (T1K_RELAXED(x->first) == r && end > base && t1k_c4_young_or_live(g, r, base)) {
			t1k_refs_block(g, (t1k_block *)(void *)t1k_c4_base(g, r), t1k_c4_heal_visit);
		}
		return;
	}
	for (w = base / 64; w * 64 < end; w++) {
		uint64_t m = T1K_RELAXED(g->starts[w]) & t1k_c4_live_word(g, r, w);

		while (m) {
			size_t s = w * 64 + (size_t)__builtin_ctzll(m);

			m &= m - 1;
			if (s >= end) {
				break;
			}
			t1k_refs_block(g, (t1k_block *)(void *)t1k_c4_at(g, s), t1k_c4_heal_visit);
		}
	}
}

static void t1k_c4_measure(t1k_c4 *g, size_t now);
static void t1k_c4_end_cycle(t1k_c4 *g);
static void t1k_c4_flush(t1k_c4 *g);

/* A worker's part of building the run: the next page not built yet,
 * until there are none. */
static void
t1k_c4_build_work(t1k_c4 *g)
{
	t1k_c4_worker *w = t1k_c4_self;

	for (;;) {
		size_t i = __atomic_fetch_add(&g->page_cursor, 1, __ATOMIC_RELAXED);
		unsigned char *p = g->to_lo + i * g->page;

		if (p >= g->to_end || T1K_RELAXED(g->quit)) {
			return;
		}
		if (t1k_c4_claim(g, p)) {
			t1k_c4_build(g, p, w->buf);
			t1k_c4_install(g, p, w->buf);
			__atomic_fetch_add(&g->installed, 1, __ATOMIC_RELEASE);
		}
	}
}

/* A worker's part of healing: the next region, until there are none. */
static void
t1k_c4_heal_work(t1k_c4 *g)
{
	for (;;) {
		size_t r = __atomic_fetch_add(&g->heal_cursor, 1, __ATOMIC_RELAXED);
		uint32_t st;

		if (r >= g->heal_end || T1K_RELAXED(g->quit)) {
			return;
		}
		st = T1K_ACQUIRE(g->r[r].state);
		if (st != T1K_R_FREE && st != T1K_R_EVAC && st != T1K_R_DEAD && !g->r[r].fresh) {
			t1k_c4_heal_region(g, r);
		}
	}
}

static void
t1k_c4_phase_work(t1k_c4 *g, int phase)
{
	if (phase == T1K_P_MARK) {
		t1k_c4_mark_work(g);
	} else if (phase == T1K_P_BUILD) {
		t1k_c4_build_work(g);
	} else if (phase == T1K_P_HEAL) {
		t1k_c4_heal_work(g);
	}
}

/*
 * Objects move while the program runs: the collector's thread builds the
 * pages of the run in order (the pager builds those the program touches
 * first) and heals every live block that was there in the pause. Then a
 * pause ends it: the barrier off, the evacuated regions given back. The
 * marks go after.
 */
static void
t1k_c4_relocate(t1k_c4 *g, t1k_vm *vm)
{
	size_t npages = (size_t)(g->to_end - g->to_lo + g->page - 1) / g->page, r, n;
	struct uffdio_range u;

	g->page_cursor = 0;
	t1k_c4_run_phase(g, T1K_P_BUILD);
	/* Regions the program takes from now on hold nothing old. */
	g->heal_cursor = 0;
	g->heal_end = T1K_ACQUIRE(g->frontier);
	t1k_c4_run_phase(g, T1K_P_HEAL);
	if (T1K_RELAXED(g->quit)) {
		return;
	}
	/* The pages the pager claimed, installed. */
	while (T1K_ACQUIRE(g->installed) < npages) {
		struct timespec t = { 0, 10000 };

		if (T1K_RELAXED(g->quit)) {
			return;
		}
		nanosleep(&t, 0);
	}
	u.start = (uintptr_t)g->to_lo;
	u.len = g->to_count * T1K_REGION;
	ioctl(g->uffd, UFFDIO_UNREGISTER, &u);
	t1k_c4_pause(g);
	pthread_mutex_lock(&g->lock);
	g->relocating = 0;
	pthread_mutex_unlock(&g->lock);
	vm->relocating = 0;
	if (g->verify) {
		t1k_c4_check(g, vm);
	}
	for (r = 0; r < g->frontier; r++) {
		g->r[r].fresh = 0;
		g->moving[r] = 0;
	}
	g->to_count = 0;
	t1k_c4_resume(g);
	t1k_c4_measure(g, t1k_c4_used(g) - t1k_c4_evacuating(g));
	/* The evacuated regions given back while the program runs: they stay
	 * evacuated, out of its reach, until free. */
	for (r = 0; r < g->nev; r++) {
		t1k_c4_vacate(g, g->evlist[r]);
	}
	g->nev = 0;
	/* The marks, cleared while the program runs, which never reads them. */
	n = T1K_ACQUIRE(g->frontier);
	for (r = 0; r < n; r++) {
		uint32_t st = T1K_ACQUIRE(g->r[r].state);
		size_t base = r * T1K_RGRANULES, end = t1k_c4_granule(g, T1K_ACQUIRE(g->r[r].tams));

		if (st == T1K_R_HUGE) {
			t1k_c4_fill(g->live, base, 1, 0);
		} else if (st != T1K_R_FREE && end > base) {
			t1k_c4_fill(g->live, base, end - base, 0);
		}
	}
	t1k_c4_end_cycle(g);
}

/* The regions of dead huge runs given back, after the pause. */
static void
t1k_c4_release_dead(t1k_c4 *g)
{
	size_t i;

	for (i = 0; i < g->ndead; i++) {
		t1k_c4_release(g, g->dead[i]);
	}
	g->ndead = 0;
}

/* Only once the memory is free does a cycle end, for a program that
 * waits for one. */
static void
t1k_c4_end_cycle(t1k_c4 *g)
{
	pthread_mutex_lock(&g->lock);
	g->cycles++;
	g->cycling = 0;
	pthread_cond_broadcast(&g->cond);
	pthread_mutex_unlock(&g->lock);
}

/* A cycle about to free memory, with now in use (but what it evacuates):
 * how much more than when it started, which the next must have room for. */
static void
t1k_c4_measure(t1k_c4 *g, size_t now)
{
	double grew = now > g->cycle_used ? (double)(now - g->cycle_used) : 0;
	uint64_t ns = t1k_c4_now() - g->cycle_start;

	g->cycle_ns += ns;
	g->cycle_max = ns > g->cycle_max ? ns : g->cycle_max;

	g->need = g->need > 0 ? (g->need + grew) / 2 : grew;
}

/*
 * A cycle: a pause for the snapshot, marking while the program runs and
 * logs what it overwrites, then a pause to finish marking with what the
 * program logged (what it allocated meanwhile is live, unmarked), and to
 * start evacuating.
 */
static void
t1k_c4_cycle(t1k_c4 *g)
{
	t1k_vm *vm = g->vm;
	size_t before;

	t1k_c4_pause(g);
	g->cycle_used = t1k_c4_used(g) - t1k_c4_evacuating(g);
	g->cycle_start = t1k_c4_now();
	t1k_c4_begin(g, vm);
	vm->marking = 1;
	t1k_c4_resume(g);
	t1k_c4_run_phase(g, T1K_P_MARK);
	if (T1K_RELAXED(g->quit)) {
		return;
	}
	t1k_c4_pause(g);
	vm->marking = 0;
	/* What the program logged and kept, with what it handed over; all
	 * the workers finish marking. */
	t1k_c4_flush(g);
	t1k_c4_run_phase(g, T1K_P_MARK);
	before = t1k_c4_used(g) - t1k_c4_evacuating(g);
	if (t1k_c4_finish(g, vm, g->mode == 0)) {
		t1k_c4_resume(g);
		t1k_c4_release_dead(g);
		t1k_c4_relocate(g, vm);
	} else {
		t1k_c4_measure(g, before);
		t1k_c4_resume(g);
		t1k_c4_release_dead(g);
		t1k_c4_end_cycle(g);
	}
}

static void *
t1k_c4_main(void *arg)
{
	t1k_c4 *g = (t1k_c4 *)arg;

	t1k_c4_self = &g->workers[0];
	pthread_mutex_lock(&g->lock);
	for (;;) {
		while (!g->wanted && !g->quit) {
			pthread_cond_wait(&g->cond, &g->lock);
		}
		if (g->quit) {
			break;
		}
		g->wanted = 0;
		g->cycling = 1;
		pthread_mutex_unlock(&g->lock);
		t1k_c4_cycle(g);
		pthread_mutex_lock(&g->lock);
	}
	pthread_mutex_unlock(&g->lock);
	return 0;
}

/* Asks for a cycle, unless one runs or is asked for already. */
static void
t1k_c4_request(t1k_c4 *g)
{
	if (!g->threaded) {
		return;
	}
	pthread_mutex_lock(&g->lock);
	if (!g->cycling && !g->wanted) {
		g->wanted = 1;
		pthread_cond_broadcast(&g->cond);
	}
	pthread_mutex_unlock(&g->lock);
}

/* Waits, parked, until a cycle has ended: the one running, else a new
 * one. Without a thread, collects. */
static void
t1k_c4_wait(t1k_vm *vm)
{
	t1k_c4 *g = vm->c4;
	size_t want;
	uint64_t t0;

	if (!g->threaded) {
		t1k_c4_collect(vm);
		return;
	}
	t0 = t1k_c4_now();
	pthread_mutex_lock(&g->lock);
	want = g->cycles + 1;
	if (!g->cycling) {
		g->wanted = 1;
	}
	g->mutator = T1K_M_PARKED;
	pthread_cond_broadcast(&g->cond);
	while (g->cycles < want || g->request) {
		pthread_cond_wait(&g->cond, &g->lock);
	}
	g->mutator = T1K_M_RUNNING;
	pthread_mutex_unlock(&g->lock);
	g->stalls++;
	g->stall_ns += t1k_c4_now() - t0;
}

/* At a safepoint the collector asked for: parks until it lets go. */
static void
t1k_c4_park(t1k_vm *vm)
{
	t1k_c4 *g = vm->c4;

	pthread_mutex_lock(&g->lock);
	g->mutator = T1K_M_PARKED;
	pthread_cond_broadcast(&g->cond);
	while (g->request) {
		pthread_cond_wait(&g->cond, &g->lock);
	}
	g->mutator = T1K_M_RUNNING;
	pthread_mutex_unlock(&g->lock);
}

/* The program enters t1k_run, once no pause is going on, and leaves it. */
static void
t1k_c4_enter(t1k_vm *vm)
{
	t1k_c4 *g = vm->c4;

	if (!g || !g->threaded) {
		return;
	}
	pthread_mutex_lock(&g->lock);
	while (g->request) {
		pthread_cond_wait(&g->cond, &g->lock);
	}
	g->mutator = T1K_M_RUNNING;
	pthread_mutex_unlock(&g->lock);
}

static void
t1k_c4_leave(t1k_vm *vm)
{
	t1k_c4 *g = vm->c4;

	if (!g || !g->threaded) {
		return;
	}
	pthread_mutex_lock(&g->lock);
	g->mutator = T1K_M_OUTSIDE;
	pthread_cond_broadcast(&g->cond);
	pthread_mutex_unlock(&g->lock);
}

/* The program is done: the threads end, a cycle abandoned; once. */
static void
t1k_c4_stop(t1k_vm *vm)
{
	t1k_c4 *g = vm->c4;

	if (!g || g->stopped) {
		return;
	}
	g->stopped = 1;
	pthread_mutex_lock(&g->lock);
	/* Atomic: marking polls it without the lock. */
	__atomic_store_n(&g->quit, 1, __ATOMIC_RELAXED);
	pthread_cond_broadcast(&g->cond);
	pthread_mutex_unlock(&g->lock);
	if (g->threaded) {
		pthread_join(g->thread, 0);
	}
	for (size_t i = 1; i < g->nworkers; i++) {
		pthread_join(g->workers[i].thread, 0);
	}
	g->threaded = 0;
	if (g->paging) {
		uint64_t one = 1;

		if (write(g->wakefd, &one, sizeof one) == (ssize_t)sizeof one) {
			pthread_join(g->pager, 0);
		}
		g->paging = 0;
	}
}

/* Hands what the program logged to the collector's thread. */
static void
t1k_c4_flush(t1k_c4 *g)
{
	if (!g->satb_len) {
		return;
	}
	pthread_mutex_lock(&g->lock);
	if (g->queue_len + g->satb_len > g->queue_cap) {
		size_t cap = g->queue_cap ? g->queue_cap * 2 : 4 * T1K_SATB;
		unsigned char **q;

		while (cap < g->queue_len + g->satb_len) {
			cap *= 2;
		}
		q = (unsigned char **)t1k_c4_map(cap * sizeof *q);
		if (!q) {
			fprintf(stderr, "t1k: no memory for the collector's log\n");
			abort();
		}
		if (g->queue) {
			memcpy(q, g->queue, g->queue_len * sizeof *q);
			munmap(g->queue, g->queue_cap * sizeof *q);
		}
		g->queue = q;
		g->queue_cap = cap;
	}
	memcpy(g->queue + g->queue_len, g->satb, g->satb_len * sizeof *g->satb);
	g->queue_len += g->satb_len;
	g->satb_len = 0;
	if (g->idle) {
		pthread_cond_broadcast(&g->cond);
	}
	pthread_mutex_unlock(&g->lock);
}

/*
 * The snapshot barrier: while the collector marks, the program logs each
 * reference it is about to overwrite in the heap (vm.c), so that what was
 * reachable when marking started stays marked.
 */
static void
t1k_c4_log_visit(void *cx, unsigned char *slot)
{
	t1k_c4 *g = (t1k_c4 *)cx;
	unsigned char *v = t1k_c4_load(slot);

	if (v < g->lo || v >= g->hi) {
		return;
	}
	if (g->satb_len == T1K_SATB) {
		t1k_c4_flush(g);
	}
	g->satb[g->satb_len++] = v;
}

static void
t1k_c4_log(t1k_vm *vm, unsigned char *slot)
{
	t1k_c4_log_visit(vm->c4, slot);
}

/*
 * The load barrier's slow path (vm.c): a reference read from memory while
 * objects move, to where something moved from, forwarded, and the slot
 * healed, unless another has been stored there meanwhile.
 */
static unsigned char *
t1k_c4_barrier(t1k_vm *vm, unsigned char *slot, unsigned char *v)
{
	unsigned char *n = t1k_c4_forwarded(vm->c4, v);

	if (n != v) {
		__atomic_compare_exchange_n((unsigned char **)(void *)slot, &v, n, 0, __ATOMIC_RELAXED,
		    __ATOMIC_RELAXED);
	}
	return n;
}

/* The references of an instance, or of n elements of an array of type d,
 * which the program has just copied while objects move, healed. */
static void
t1k_c4_heal_instance(t1k_vm *vm, unsigned char *p)
{
	const t1k_type *d;

	memcpy(&d, p, sizeof d);
	t1k_refs_instance(vm->c4, p, d, t1k_c4_heal_visit);
}

static void
t1k_c4_heal_elems(t1k_vm *vm, const t1k_type *d, unsigned char *data, size_t n)
{
	size_t i;

	for (i = 0; i < n; i++) {
		if (d->eflags & T1K_ELEM_REFS) {
			t1k_c4_heal_visit(vm->c4, data + i * sizeof(void *));
		} else {
			t1k_refs_instance(vm->c4, data + i * d->esize, d->elem, t1k_c4_heal_visit);
		}
	}
}

/* The references of an instance (its header says its type), about to be
 * overwritten. */
static void
t1k_c4_log_instance(t1k_vm *vm, unsigned char *p)
{
	const t1k_type *d;

	memcpy(&d, p, sizeof d);
	t1k_refs_instance(vm->c4, p, d, t1k_c4_log_visit);
}

/* The references of n elements of an array of type d, about to be
 * overwritten. */
static void
t1k_c4_log_elems(t1k_vm *vm, const t1k_type *d, unsigned char *data, size_t n)
{
	size_t i;

	if (d->eflags & T1K_ELEM_REFS) {
		for (i = 0; i < n; i++) {
			t1k_c4_log_visit(vm->c4, data + i * sizeof(void *));
		}
	} else if (d->eflags & T1K_ELEM_INSTANCES) {
		for (i = 0; i < n; i++) {
			t1k_refs_instance(vm->c4, data + i * d->esize, d->elem, t1k_c4_log_visit);
		}
	}
}

/* ------------------------------------------------------------------ */
/* Allocation */

/* Whether the program may take n more regions before it waits for a
 * cycle: below the limit less the reserve with the collector's thread,
 * below the target without. */
static int
t1k_c4_room(const t1k_c4 *g, size_t n)
{
	if (g->threaded) {
		return t1k_c4_used(g) + n * T1K_REGION <= g->limit - g->reserve;
	}
	return t1k_c4_used(g) - t1k_c4_evacuating(g) + n * T1K_REGION <= g->target;
}

/*
 * A new block of zeros, or null when even a collection leaves no room.
 * Array storage has a granule more than its elements need, so that a view
 * of none of them, past the last, still points into the block.
 *
 * Regions: once the heap passes the trigger, a cycle starts. With the
 * collector's thread, the program waits for one only at the limit (less
 * the reserve evacuation needs), as ZGC and C4 do: the target only says
 * when cycles start, and a program that outruns one grows the heap
 * meanwhile rather than stop. Without it, the program collects at the
 * target. After a cycle, it may use all the limit; after two, it has no
 * room.
 */
static void *
t1k_c4_alloc(t1k_vm *vm, const t1k_type *type, uint32_t count, size_t bytes, int storage)
{
	t1k_c4 *g = vm->c4;
	size_t need, size, r;
	int waited = 0;
	t1k_block *b;

	if (count >= (1u << 29) || bytes / T1K_GRANULE >= ((size_t)1 << 31)) {
		return 0;
	}
	need = t1k_granules(T1K_HDR) + t1k_granules(bytes) + (storage ? 1 : 0);
	size = need * T1K_GRANULE;
	if (g->stress && ++g->ticks >= g->stress) {
		g->ticks = 0;
		if (g->threaded) {
			t1k_c4_request(g);
		} else {
			t1k_c4_collect(vm);
		}
	}
	if (size >= T1K_HUGE) {
		size_t n = (size + T1K_REGION - 1) / T1K_REGION, i;

		for (;;) {
			if (t1k_c4_used(g) - t1k_c4_evacuating(g) + n * T1K_REGION > g->trigger) {
				t1k_c4_request(g);
			}
			if (t1k_c4_used(g) + n * T1K_REGION <= g->limit
			    && (waited || t1k_c4_room(g, n))
			    && (r = t1k_c4_take(g, n)) != T1K_NONE) {
				break;
			}
			if (waited == 2) {
				return 0;
			}
			t1k_c4_wait(vm);
			waited++;
		}
		for (i = r; i < r + n; i++) {
			g->r[i].first = (uint32_t)r;
			g->r[i].top = i + 1 < r + n ? t1k_c4_base(g, i + 1) : t1k_c4_base(g, r) + size;
			T1K_RELEASE(g->r[i].state, (uint32_t)T1K_R_HUGE);
		}
		b = (t1k_block *)(void *)t1k_c4_base(g, r);
	} else {
		for (;;) {
			t1k_region *x = g->alloc != T1K_NONE ? &g->r[g->alloc] : 0;

			if (x && x->top + size <= t1k_c4_base(g, g->alloc + 1)) {
				b = (t1k_block *)(void *)x->top;
				x->top += size;
				break;
			}
			if (x) {
				T1K_RELEASE(x->state, (uint32_t)T1K_R_FULL);
				g->alloc = T1K_NONE;
			}
			if (t1k_c4_used(g) - t1k_c4_evacuating(g) + T1K_REGION > g->trigger) {
				t1k_c4_request(g);
			}
			if (t1k_c4_used(g) + T1K_REGION <= g->limit
			    && (waited || t1k_c4_room(g, 1))
			    && (r = t1k_c4_take(g, 1)) != T1K_NONE) {
				g->alloc = r;
				T1K_RELEASE(g->r[r].state, (uint32_t)T1K_R_ALLOC);
				continue;
			}
			if (waited == 2) {
				return 0;
			}
			/* A cycle may leave a region to allocate in. */
			t1k_c4_wait(vm);
			waited++;
		}
	}
	unpoison(b, size);
	b->size = (uint32_t)need;
	b->info = T1K_USED | (storage ? T1K_STORAGE : 0) | (count << 3);
	b->u.type = type;
	/* The collector's thread may read the word, never write it. */
	{
		size_t i = t1k_c4_granule(g, b);

		__atomic_store_n(&g->starts[i / 64], T1K_RELAXED(g->starts[i / 64]) | (uint64_t)1 << (i % 64),
		    __ATOMIC_RELAXED);
	}
	return (unsigned char *)b + T1K_HDR;
}

/* ------------------------------------------------------------------ */
/* Starting */

/*
 * The userfaultfd that builds pages as the program touches them, and the
 * thread that serves it; the program's faults only (unprivileged, as
 * vm.unprivileged_userfaultfd is 0 here), so that a system call given a
 * page not built fails rather than waits. Left -1 if any of it fails.
 */
static void
t1k_c4_uffd(t1k_c4 *g)
{
	struct uffdio_api api;
	int fd = (int)syscall(SYS_userfaultfd, O_CLOEXEC | O_NONBLOCK | UFFD_USER_MODE_ONLY);

	if (fd < 0) {
		return;
	}
	memset(&api, 0, sizeof api);
	api.api = UFFD_API;
	g->wakefd = eventfd(0, EFD_CLOEXEC);
	if (ioctl(fd, UFFDIO_API, &api) != 0 || g->wakefd < 0) {
		close(fd);
		return;
	}
	g->uffd = fd;
	if (pthread_create(&g->pager, 0, t1k_c4_pager, g) != 0) {
		close(fd);
		g->uffd = -1;
		return;
	}
	g->paging = 1;
}

/*
 * Gives a program its heap, which its host chose (prefix_heap, before it
 * runs): a reservation of address space, eight times the memory the
 * process may use (64 GiB at least, 64 TiB at most, less if the system
 * refuses as much), of which the heap uses at most seven eighths of that
 * memory, or T1K_GC_LIMIT bytes, or the host's limit, if less; and the
 * collector's threads. 0 if the system gives too little.
 */
static int
t1k_c4_start(t1k_vm *vm, size_t limit)
{
	uint64_t mem, want, cap = t1k_c4_env_size("T1K_GC_LIMIT");
	size_t reserve, n;
	unsigned char *p = 0;
	unsigned cpus;
	const char *e;
	t1k_c4 *g;

	t1k_c4_limits(&mem, &cpus);
	want = mem * 8;
	want = want < (uint64_t)64 << 30 ? (uint64_t)64 << 30 : want;
	want = want > (uint64_t)64 << 40 ? (uint64_t)64 << 40 : want;
	want = want > SIZE_MAX / 4 ? SIZE_MAX / 4 : want;
	for (reserve = (size_t)want; reserve >= ((size_t)64 << 20); reserve /= 2) {
		p = (unsigned char *)t1k_c4_map(reserve + T1K_REGION);
		if (p) {
			break;
		}
	}
	g = (t1k_c4 *)t1k_c4_map(sizeof *g);
	if (!p || !g) {
		return 0;
	}
	memset(g, 0, sizeof *g);
	g->map = p;
	g->map_len = reserve + T1K_REGION;
	g->lo = (unsigned char *)(((uintptr_t)p + T1K_REGION - 1) & ~(uintptr_t)(T1K_REGION - 1));
	g->hi = g->lo + reserve;
	/* Huge pages where the system gives them on asking: a region faults
	 * in at once rather than a page at a time. */
	madvise(g->lo, reserve, MADV_HUGEPAGE);
	n = reserve / T1K_REGION;
	g->nregions = n;
	g->r = (t1k_region *)t1k_c4_map(n * sizeof *g->r);
	g->starts = (uint64_t *)t1k_c4_map(reserve / T1K_GRANULE / 8);
	g->live = (uint64_t *)t1k_c4_map(reserve / T1K_GRANULE / 8);
	g->freemap = (uint64_t *)t1k_c4_map((n + 63) / 64 * sizeof(uint64_t));
	g->moving = (unsigned char *)t1k_c4_map(n);
	if (!g->r || !g->starts || !g->live || !g->freemap || !g->moving) {
		return 0;
	}
	mem = mem / 8 * 7;
	if (cap && cap < mem) {
		mem = cap;
	}
	g->vm = vm;
	g->base_limit = mem > reserve / 2 ? reserve / 2 : (size_t)mem;
	g->host_limit = limit;
	t1k_c4_set_limit(g);
	g->target = g->min_target;
	g->alloc = T1K_NONE;
	g->to_first = T1K_NONE;
	g->page = (size_t)sysconf(_SC_PAGESIZE);
	g->ncpus = cpus;
	e = getenv("T1K_GC_VERIFY");
	g->verify = e && *e && *e != '0';
	e = getenv("T1K_GC_STRESS");
	if (e && *e) {
		long s = strtol(e, 0, 10);

		g->stress = s > 0 ? (size_t)s : 1;
		g->verify = 1;
	}
	e = getenv("T1K_GC_MODE");
	g->mode = !e ? 0 : strcmp(e, "stopped") == 0 ? 2 : strcmp(e, "marking") == 0 ? 1 : 0;
	g->trigger = g->target / 2;
	g->mutator = T1K_M_OUTSIDE;
	g->uffd = g->wakefd = -1;
	if (pthread_mutex_init(&g->lock, 0) != 0 || pthread_cond_init(&g->cond, 0) != 0) {
		return 0;
	}
	/* Workers: a quarter of the processors the process may use, as many
	 * as 16; two at least for the tests' stress. Without a thread, the
	 * program collects by itself; without userfaultfd, objects move in
	 * the pause. */
	n = cpus / 4;
	n = n < 1 ? 1 : n > 16 ? 16 : n;
	n = g->stress && n < 2 ? 2 : n;
	n = g->mode == 2 ? 1 : n;
	g->workers = (t1k_c4_worker *)t1k_c4_map(n * sizeof *g->workers);
	if (!g->workers) {
		return 0;
	}
	for (g->nworkers = 0; g->nworkers < n; g->nworkers++) {
		t1k_c4_worker *w = &g->workers[g->nworkers];

		w->g = g;
		w->buf = (unsigned char *)t1k_c4_map(g->page);
		if (!w->buf || (g->nworkers && pthread_create(&w->thread, 0, t1k_c4_helper, w) != 0)) {
			break;
		}
	}
	if (!g->nworkers) {
		return 0;
	}
	if (g->mode != 2 && pthread_create(&g->thread, 0, t1k_c4_main, g) == 0) {
		g->threaded = 1;
	}
	if (g->threaded && g->mode == 0) {
		t1k_c4_uffd(g);
	}
	t1k_c4_publish(g);
	vm->c4 = g;
	return 1;
}

/*
 * The heap given back (prefix_stop): the threads end, if any, a cycle
 * abandoned; every mapping is unmapped and the userfaultfd closed. The
 * program is done with: starting it again makes a new heap.
 */
static void
t1k_c4_free(t1k_vm *vm)
{
	t1k_c4 *g = vm->c4;
	size_t i, reserve;
	t1k_chunk *c;

	if (!g) {
		return;
	}
	t1k_c4_stop(vm);
	if (g->uffd >= 0) {
		close(g->uffd);
	}
	if (g->wakefd >= 0) {
		close(g->wakefd);
	}
	reserve = (size_t)(g->hi - g->lo);
	munmap(g->map, g->map_len);
	munmap(g->r, g->nregions * sizeof *g->r);
	munmap(g->starts, reserve / T1K_GRANULE / 8);
	munmap(g->live, reserve / T1K_GRANULE / 8);
	munmap(g->freemap, (g->nregions + 63) / 64 * sizeof(uint64_t));
	munmap(g->moving, g->nregions);
	if (g->prefixes) {
		munmap(g->prefixes, g->nregions * T1K_RWORDS * sizeof(uint32_t));
		munmap(g->cand, g->nregions * sizeof *g->cand);
		munmap(g->evlist, g->nregions * sizeof *g->evlist);
		munmap(g->built, (g->nregions * (T1K_REGION / g->page) + 63) / 64 * sizeof(uint64_t));
	}
	if (g->queue) {
		munmap(g->queue, g->queue_cap * sizeof *g->queue);
	}
	while ((c = g->chunks) != 0) {
		g->chunks = c->next;
		munmap(c, sizeof *c);
	}
	while ((c = g->spare) != 0) {
		g->spare = c->next;
		munmap(c, sizeof *c);
	}
	for (i = 0; i < g->nworkers; i++) {
		if (g->workers[i].stack) {
			munmap(g->workers[i].stack, g->workers[i].cap * sizeof *g->workers[i].stack);
		}
		munmap(g->workers[i].buf, g->page);
	}
	munmap(g->workers, g->nworkers * sizeof *g->workers);
	pthread_mutex_destroy(&g->lock);
	pthread_cond_destroy(&g->cond);
	munmap(g, sizeof *g);
	vm->c4 = 0;
}

/* What the heap has been through, for the host (prefix_heap_stats). */
static void
t1k_c4_stats(t1k_vm *vm, t1k_heap_stats *s)
{
	t1k_c4 *g = vm->c4;

	pthread_mutex_lock(&g->lock);
	if (!g->threaded) {
		t1k_c4_publish(g);
	}
	*s = g->published;
	pthread_mutex_unlock(&g->lock);
	s->stalls = g->stalls;
	s->stall_ns = g->stall_ns;
}

#endif /* T1K_C4 */
