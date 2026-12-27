// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

/*
 * A C host that gives tests/vm/gc.t1 a region of 64 KiB to allocate in,
 * which the portable collector manages (rt/gc_portable.c): small enough
 * that it collects the young generation often, and the whole heap now and
 * then. It runs it again collecting at every allocation, which changes
 * nothing it writes; and gives it a region too small, then no heap, which
 * fails it when it allocates.
 */

#include <stdio.h>
#include <string.h>

#include "gc-host.h"

static gc_ctx ctx;
static uint64_t heap[65536 / 8];

/* Runs the program in the region with the heap's flags and stress, into
 * out (cap bytes); its length, or 0 if it failed. */
static size_t
run(unsigned flags, unsigned stress, char *out, size_t cap)
{
	t1k_heap_config h = { .kind = T1K_HEAP_REGION, .buf = heap, .size = sizeof heap,
		.flags = flags, .stress = stress };
	t1k_config config = { .heap = h };
	size_t len = 0;

	if (t1k_init(&ctx.vm, &gc_program, &config) != T1K_OK) {
		fprintf(stderr, "error: no heap\n");
		return 0;
	}
	t1k_start(&ctx.vm, GC_ENTRY_MAIN);
	for (;;) {
		int r;

		t1k_output(&ctx.vm, (uint8_t *)out + len, cap - len);
		r = t1k_run(&ctx.vm);
		len += t1k_output_len(&ctx.vm);
		if (r == T1K_DONE) {
			return len;
		}
		if (r == T1K_ERROR) {
			fprintf(stderr, "error: %s\n", t1k_error(&ctx.vm));
			return 0;
		}
	}
}

int
main(void)
{
	static char a[256], b[256];
	t1k_heap_config tiny = { .kind = T1K_HEAP_REGION, .buf = heap, .size = 1024 };
	t1k_heap_stats stats;
	size_t n, m;
	int r;

	n = run(T1K_HEAP_VERIFY, 0, a, sizeof a);
	fwrite(a, 1, n, stdout);
	t1k_stats(&ctx.vm, &stats);
	printf("host: collected the young generation %s, all of it %s\n",
	    stats.minor > 10 ? "often" : "rarely", stats.collections > stats.minor ? "too" : "never");
	t1k_fini(&ctx.vm);

	m = run(T1K_HEAP_VERIFY, 1, b, sizeof b);
	t1k_stats(&ctx.vm, &stats);
	printf("host: collecting at every allocation: %s, %s\n",
	    stats.collections > 1000 ? "often" : "rarely", m == n && memcmp(a, b, n) == 0 ? "the same" : "not the same");
	t1k_fini(&ctx.vm);

	r = t1k_init(&ctx.vm, &gc_program, &(t1k_config){ .heap = tiny });
	printf("host: a region of 1 KiB: %s\n", r == T1K_HEAP_TOO_SMALL ? "too small" : "taken");

	t1k_init(&ctx.vm, &gc_program, 0);
	t1k_start(&ctx.vm, GC_ENTRY_MAIN);
	t1k_output(&ctx.vm, (uint8_t *)a, sizeof a);
	r = t1k_run(&ctx.vm);
	printf("host: no heap: %s, %s (%s in %s)\n", r == T1K_ERROR ? "failed" : "did not fail",
	    t1k_error_code(&ctx.vm) == T1K_ERR_NO_HEAP ? "T1K_ERR_NO_HEAP" : "another code",
	    t1k_error(&ctx.vm), t1k_error_function(&ctx.vm));
	t1k_fini(&ctx.vm);
	return 0;
}
