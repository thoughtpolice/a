// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

/*
 * A C host that gives tests/vm/gc.t1 a region of 64 KiB to allocate in,
 * which the portable collector manages (rt/gc_portable.c): small enough
 * that it collects the young generation often, and the whole heap now and
 * then; and it asks for a heap again, and a heap of the other kind, which
 * the program, having one, refuses.
 */

#include <stdio.h>

#include "gc-host.h"

int
main(void)
{
	static gc_ctx ctx;
	static uint64_t heap[65536 / 8];
	t1k_heap_config config = { T1K_HEAP_REGION, heap, sizeof heap, 0, T1K_HEAP_VERIFY };
	t1k_heap_config system = { T1K_HEAP_SYSTEM, 0, 0, 0, 0 };
	t1k_heap_stats stats;
	uint8_t out[256];

	gc_start_main(&ctx);
	if (gc_heap(&ctx, &config) != T1K_HEAP_OK) {
		fprintf(stderr, "error: no heap\n");
		return 1;
	}
	for (;;) {
		int r;

		t1k_output(&ctx.vm, out, sizeof out);
		r = gc_run(&ctx);
		fwrite(out, 1, t1k_output_len(&ctx.vm), stdout);
		if (r == T1K_DONE) {
			break;
		}
		if (r == T1K_ERROR) {
			fprintf(stderr, "error: %s\n", t1k_error(&ctx.vm));
			return 1;
		}
	}
	gc_heap_stats(&ctx, &stats);
	printf("host: collected the young generation %s, all of it %s\n",
	    stats.minor > 10 ? "often" : "rarely", stats.collections > stats.minor ? "too" : "never");
	printf("host: another heap: %s\n", gc_heap(&ctx, &system) == T1K_HEAP_CHOSEN ? "refused" : "taken");
	gc_stop(&ctx);
	return 0;
}
