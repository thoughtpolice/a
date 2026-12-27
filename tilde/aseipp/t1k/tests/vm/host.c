// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

/*
 * A C host of two compiled programs, tests/vm/host.t1 and
 * tests/basics/sensor.t1, linked together: each exports only its
 * descriptor, and the host drives both through the calls of t1k.h. It
 * looks entry points up, runs a program before it is started and after it
 * is finished with, gives it a budget of steps, interrupts it from an
 * extern, before it runs and from another thread, and reads the codes of
 * its failures.
 */

#define _POSIX_C_SOURCE 200809L

#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

#include "host.h"
#include "host-sensor.h"

static host_ctx ctx;

/* The extern tick: counts, and interrupts the program if the user pointer
 * is its machine. */
static int ticks;

static void
tick(void *user, int32_t i)
{
	(void)i;
	ticks++;
	if (user) {
		t1k_interrupt(user);
	}
}

static const host_externs externs = { .tick = tick };

static const char *
code(int c)
{
	switch (c) {
	case T1K_ERR_STATE: return "T1K_ERR_STATE";
	case T1K_ERR_FAIL: return "T1K_ERR_FAIL";
	case T1K_ERR_EXTERN: return "T1K_ERR_EXTERN";
	case T1K_BAD_ENTRY: return "T1K_BAD_ENTRY";
	case T1K_BAD_STATE: return "T1K_BAD_STATE";
	default: return "another code";
	}
}

/*
 * Runs the program until it ends or fails, resuming it when it yields,
 * into out (cap bytes, *len written); counts the yields for each reason.
 */
static int
finish(t1k_vm *vm, unsigned yields[6], char *out, size_t cap, size_t *len)
{
	*len = 0;
	for (;;) {
		int r;

		t1k_output(vm, (uint8_t *)out + *len, cap - *len);
		r = t1k_run(vm);
		*len += t1k_output_len(vm);
		if (r != T1K_YIELD) {
			return r;
		}
		yields[t1k_wait(vm)]++;
	}
}

static void *
interrupter(void *arg)
{
	struct timespec t = { 0, 20 * 1000 * 1000 };

	nanosleep(&t, 0);
	t1k_interrupt(arg);
	return 0;
}

int
main(void)
{
	static char out1[64], out2[64];
	static sensor_ctx sensor;
	unsigned yields[6] = { 0 };
	t1k_config config = { .externs = &externs };
	t1k_config interrupting = { .externs = &externs, .user = &ctx.vm };
	uint64_t steps;
	size_t n1, n2;
	pthread_t thread;
	int r;

	printf("host: %u entry points, count is %d, nothing is %d, the context's size: %s\n",
	    host_program.nentries, t1k_entry(&host_program, "count"), t1k_entry(&host_program, "nothing"),
	    host_program.ctx_size == sizeof(host_ctx) ? "right" : "wrong");

	/* Before it is started, and an entry point it does not have. */
	t1k_init(&ctx.vm, &host_program, &config);
	r = t1k_run(&ctx.vm);
	printf("host: before starting: %s, %s (%s)\n", r == T1K_ERROR ? "failed" : "ran",
	    code(t1k_error_code(&ctx.vm)), t1k_error(&ctx.vm));
	printf("host: entry point 99: %s\n", code(t1k_start(&ctx.vm, 99)));

	/* All at once, then with a budget: the same steps and output. */
	t1k_start(&ctx.vm, HOST_ENTRY_COUNT);
	finish(&ctx.vm, yields, out1, sizeof out1, &n1);
	steps = t1k_steps(&ctx.vm);
	printf("host: count: %.*s, %d ticks\n", (int)n1 - 1, out1, ticks);
	t1k_budget(&ctx.vm, 100);
	t1k_start(&ctx.vm, HOST_ENTRY_COUNT);
	finish(&ctx.vm, yields, out2, sizeof out2, &n2);
	printf("host: with a budget of 100 steps: yielded %s, %s steps, %s output\n",
	    yields[T1K_WAIT_BUDGET] == (steps - 1) / 100 ? "as often as the steps allow" : "too often or too rarely",
	    t1k_steps(&ctx.vm) == steps ? "the same" : "other", n1 == n2 && memcmp(out1, out2, n1) == 0 ? "the same" : "other");
	t1k_fini(&ctx.vm);

	/* Interrupted by its extern, at each tick. */
	t1k_init(&ctx.vm, &host_program, &interrupting);
	t1k_start(&ctx.vm, HOST_ENTRY_COUNT);
	memset(yields, 0, sizeof yields);
	finish(&ctx.vm, yields, out2, sizeof out2, &n2);
	printf("host: interrupted by its extern: %u times, %s output\n", yields[T1K_WAIT_INTERRUPT],
	    n1 == n2 && memcmp(out1, out2, n1) == 0 ? "the same" : "other");
	t1k_fini(&ctx.vm);

	/* Interrupted before it starts, which starting forgets, and before it
	 * runs, which stops it at its first step. */
	t1k_init(&ctx.vm, &host_program, &config);
	t1k_interrupt(&ctx.vm);
	t1k_start(&ctx.vm, HOST_ENTRY_MAIN);
	memset(yields, 0, sizeof yields);
	r = finish(&ctx.vm, yields, out2, sizeof out2, &n2);
	printf("host: interrupted before starting: %s\n",
	    r == T1K_DONE && !yields[T1K_WAIT_INTERRUPT] ? "forgotten" : "not forgotten");
	t1k_start(&ctx.vm, HOST_ENTRY_MAIN);
	t1k_interrupt(&ctx.vm);
	t1k_output(&ctx.vm, (uint8_t *)out2, sizeof out2);
	r = t1k_run(&ctx.vm);
	printf("host: interrupted before running: %s, %s\n",
	    r == T1K_YIELD && t1k_wait(&ctx.vm) == T1K_WAIT_INTERRUPT && t1k_steps(&ctx.vm) == 0 ? "at its first step" : "not at once",
	    finish(&ctx.vm, yields, out2, sizeof out2, &n2) == T1K_DONE ? "then done" : "then not done");

	/* A loop that never ends, interrupted from another thread. */
	t1k_start(&ctx.vm, HOST_ENTRY_SPIN);
	pthread_create(&thread, 0, interrupter, &ctx.vm);
	r = t1k_run(&ctx.vm);
	pthread_join(thread, 0);
	printf("host: spinning: %s\n", r == T1K_YIELD && t1k_wait(&ctx.vm) == T1K_WAIT_INTERRUPT
	    ? "interrupted from another thread" : "not interrupted");

	/* Its own failure. */
	t1k_start(&ctx.vm, HOST_ENTRY_FAILS);
	t1k_run(&ctx.vm);
	printf("host: failing: %s (%s in %s)\n", code(t1k_error_code(&ctx.vm)), t1k_error(&ctx.vm),
	    t1k_error_function(&ctx.vm));
	t1k_fini(&ctx.vm);

	/* No externs, then finished with. */
	t1k_init(&ctx.vm, &host_program, 0);
	t1k_start(&ctx.vm, HOST_ENTRY_MAIN);
	finish(&ctx.vm, yields, out2, sizeof out2, &n2);
	printf("host: no externs: %s (%s)\n", code(t1k_error_code(&ctx.vm)), t1k_error(&ctx.vm));
	t1k_fini(&ctx.vm);
	r = t1k_start(&ctx.vm, HOST_ENTRY_MAIN);
	t1k_run(&ctx.vm);
	printf("host: finished with: %s, %s (%s)\n", code(r), code(t1k_error_code(&ctx.vm)), t1k_error(&ctx.vm));

	/* The other program, through the same calls, without its externs. */
	t1k_init(&sensor.vm, &sensor_program, 0);
	t1k_start(&sensor.vm, SENSOR_ENTRY_MAIN);
	t1k_input(&sensor.vm, (const uint8_t *)"0", 1);
	t1k_input_end(&sensor.vm);
	finish(&sensor.vm, yields, out2, sizeof out2, &n2);
	printf("host: another program, %s: %s (%s)\n", sensor_program.name, code(t1k_error_code(&sensor.vm)),
	    t1k_error(&sensor.vm));
	t1k_fini(&sensor.vm);
	return 0;
}
