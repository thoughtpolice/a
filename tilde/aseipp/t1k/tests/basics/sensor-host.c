// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

/*
 * A C application embedding a compiled T1K program,
 * tests/basics/sensor.t1: it provides the C functions the program declares
 * with extern, feeds its input port two bytes at a time, and drains its
 * output port through an 8-byte buffer, resuming the program each time it
 * suspends.
 */

#include <stdio.h>

#include "sensor.h"

struct board {
	int led;
	int reads;
};

int32_t
sensor_read(void *user, uint8_t channel)
{
	struct board *b = user;

	b->reads++;
	return 100 * channel + b->reads;
}

void
led_set(void *user, uint8_t on)
{
	struct board *b = user;

	b->led = on;
}

int
main(void)
{
	static sensor_ctx ctx;
	static const char script[] = "0+12x-3";
	struct board board = { 0, 0 };
	size_t fed = 0;
	unsigned resumes = 0;
	uint8_t out[8];

	sensor_start_main(&ctx);
	ctx.vm.user = &board;
	for (;;) {
		int r;

		t1k_output(&ctx.vm, out, sizeof out);
		r = sensor_run(&ctx);
		fwrite(out, 1, t1k_output_len(&ctx.vm), stdout);
		if (r == T1K_DONE) {
			break;
		}
		if (r == T1K_ERROR) {
			fprintf(stderr, "error: %s\n", t1k_error(&ctx.vm));
			return 1;
		}
		resumes++;
		if (t1k_wait(&ctx.vm) == T1K_WAIT_INPUT) {
			/* Two bytes at a time, as from a slow line; then the end. */
			size_t n = sizeof script - 1 - fed;

			if (n == 0) {
				t1k_input_end(&ctx.vm);
			} else {
				n = n > 2 ? 2 : n;
				t1k_input(&ctx.vm, (const uint8_t *)script + fed, n);
				fed += n;
			}
		}
	}
	printf("host: %d readings, LED %s, %u resumptions\n",
	    board.reads, board.led ? "on" : "off", resumes);
	return 0;
}
