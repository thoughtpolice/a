// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

/*
 * A C host that runs two contexts of tests/vm/gc.t1 at once, each with a
 * heap of the system's memory and its own collector's threads
 * (rt/gc_c4.c): it interleaves them through small output buffers, caps one
 * heap and gives it one worker, reads what both went through (t1k_stats),
 * ends them (t1k_fini), and initializes one again, with a new heap. With
 * an argument N, both collect every N allocations, checking their heaps.
 */

#define _POSIX_C_SOURCE 200809L

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "gc-embed.h"

struct prog {
	gc_ctx ctx;
	char out[256];
	size_t len;
	int done;
};

static unsigned stress;

/* Runs a program until its output buffer is full or it ends. */
static void
step(struct prog *p)
{
	uint8_t buf[16];
	int r;

	t1k_output(&p->ctx.vm, buf, sizeof buf);
	r = t1k_run(&p->ctx.vm);
	if (p->len + t1k_output_len(&p->ctx.vm) < sizeof p->out) {
		memcpy(p->out + p->len, buf, t1k_output_len(&p->ctx.vm));
		p->len += t1k_output_len(&p->ctx.vm);
	}
	if (r == T1K_ERROR) {
		fprintf(stderr, "error: %s\n", t1k_error(&p->ctx.vm));
		p->done = 1;
	} else if (r == T1K_DONE) {
		p->done = 1;
	}
}

/* Starts a program with a heap of the system's, of at most limit bytes and
 * with so many workers (0 for each: what the system allows). */
static void
start(struct prog *p, size_t limit, unsigned workers)
{
	t1k_config config = { .heap = { .kind = T1K_HEAP_SYSTEM, .limit = limit, .workers = workers,
		.stress = stress, .flags = stress ? T1K_HEAP_VERIFY : 0 } };

	if (t1k_init(&p->ctx.vm, &gc_program, &config) != T1K_OK) {
		fprintf(stderr, "error: no heap\n");
	}
	t1k_start(&p->ctx.vm, GC_ENTRY_MAIN);
	p->len = 0;
	p->done = 0;
}

/*
 * What the heap went through, once it has collected: a cycle the program
 * asked for may start after the program ends, which a busy machine makes
 * likely, as the collector runs on threads of its own; a second at most.
 */
static void
stats_after_a_cycle(struct prog *p, t1k_heap_stats *s)
{
	struct timespec ms = { 0, 1000 * 1000 };
	int i;

	for (i = 0; i < 1000; i++) {
		t1k_stats(&p->ctx.vm, s);
		if (s->collections) {
			return;
		}
		nanosleep(&ms, 0);
	}
}

int
main(int argc, char **argv)
{
	static struct prog a, b;
	t1k_heap_stats sa, sb;

	stress = argc > 1 ? (unsigned)atoi(argv[1]) : 0;
	start(&a, (size_t)32 << 20, 1);
	start(&b, 0, 0);
	while (!a.done || !b.done) {
		if (!a.done) {
			step(&a);
		}
		if (!b.done) {
			step(&b);
		}
	}
	fwrite(a.out, 1, a.len, stdout);
	printf("host: the same output: %s\n", a.len == b.len && memcmp(a.out, b.out, a.len) == 0 ? "yes" : "no");
	stats_after_a_cycle(&a, &sa);
	stats_after_a_cycle(&b, &sb);
	printf("host: collected: %s, %s\n", sa.collections ? "yes" : "no", sb.collections ? "yes" : "no");
	printf("host: limits: %zu MiB, %s\n", sa.limit >> 20, sb.limit > sa.limit ? "more" : "no more");
	printf("host: workers: %u, %s\n", sa.workers, sb.workers >= 1 ? "some" : "none");
	printf("host: found memory and processors: %s\n", sb.memory && sb.cpus && sb.reserve >= 2 * sb.limit ? "yes" : "no");
	t1k_fini(&a.ctx.vm);
	t1k_fini(&b.ctx.vm);
	start(&a, 0, 0);
	while (!a.done) {
		step(&a);
	}
	printf("host: started again: %s\n", a.len == b.len && memcmp(a.out, b.out, a.len) == 0 ? "the same" : "not the same");
	t1k_fini(&a.ctx.vm);
	return 0;
}
