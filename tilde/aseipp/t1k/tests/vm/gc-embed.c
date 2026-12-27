// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

/*
 * A C host that runs two contexts of tests/vm/gc.t1 at once, each with a
 * heap of the system's memory and its own collector's threads
 * (rt/gc_c4.c): it interleaves them through small output buffers, caps one
 * heap, reads what both went through (gc_heap_stats), ends them (gc_stop),
 * and starts one again, which needs a heap again.
 */

#include <stdio.h>
#include <string.h>

#include "gc-embed.h"

struct prog {
	gc_ctx ctx;
	char out[256];
	size_t len;
	int done;
};

/* Runs a program until its output buffer is full or it ends. */
static void
step(struct prog *p)
{
	uint8_t buf[16];
	int r;

	t1k_output(&p->ctx.vm, buf, sizeof buf);
	r = gc_run(&p->ctx);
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

/* Starts a program with a heap of the system's, of at most limit bytes
 * (0: as much as the process may use). */
static void
start(struct prog *p, size_t limit)
{
	t1k_heap_config config = { T1K_HEAP_SYSTEM, 0, 0, limit, 0 };

	gc_start_main(&p->ctx);
	if (gc_heap(&p->ctx, &config) != T1K_HEAP_OK) {
		fprintf(stderr, "error: no heap\n");
	}
	p->len = 0;
	p->done = 0;
}

int
main(void)
{
	static struct prog a, b;
	t1k_heap_stats sa, sb;

	start(&a, (size_t)32 << 20);
	start(&b, 0);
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
	gc_heap_stats(&a.ctx, &sa);
	gc_heap_stats(&b.ctx, &sb);
	printf("host: collected: %s, %s\n", sa.collections ? "yes" : "no", sb.collections ? "yes" : "no");
	printf("host: limits: %zu MiB, %s\n", sa.limit >> 20, sb.limit > sa.limit ? "more" : "no more");
	gc_stop(&a.ctx);
	gc_stop(&b.ctx);
	start(&a, 0);
	while (!a.done) {
		step(&a);
	}
	printf("host: started again: %s\n", a.len == b.len && memcmp(a.out, b.out, a.len) == 0 ? "the same" : "not the same");
	gc_stop(&a.ctx);
	return 0;
}
