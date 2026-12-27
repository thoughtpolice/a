// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

/*
 * A fozzie harness for t1kc (src/fozzie): coverage-guided fuzzing of the
 * self-hosted compiler, compiled to C with its runtime under ASan and
 * UBSan, on T1K programs (fuzz/README.md).
 *
 * t1kc runs in its --fuzz mode: it reads the kernel, interprets it once,
 * and yields; for each input the harness forks, and the child gives t1kc
 * the input as one program, which it interprets and analyses as --check
 * does. So every run starts from the same world, the kernel's, at the cost
 * of a fork rather than of interpreting the kernel again. The portable
 * collector manages the heap: the concurrent one's threads would not
 * survive a fork.
 *
 * What fozzie learns of a run comes back from the child through shared
 * memory: the counters of t1kc's own code, which its VM bumps on each
 * jump, case and call (rt/vm.c, T1K_COVERAGE), in a mapping both share;
 * the comparisons its jumps decide on, which the parent hands fozzie as
 * SanitizerCoverage's trace-cmp would; and the SanitizerCoverage counters
 * of the C code, the runtime's, which the child copies back.
 *
 * t1kc must not fail. A program's own errors end it with a message and a
 * status, as they should; a failure of t1kc's code (an index out of
 * bounds, an uninitialized field, an overflow, a case it has no branch
 * for, a compiler bug the VM reaches) is a finding, the harness's result
 * 16 plus the error's code, after t1kc's message and where it failed on
 * standard error. A crash or a sanitizer's report in the child is one in
 * the parent too. A program that runs out of steps (T1K_FUZZ_STEPS) or of
 * heap (T1K_FUZZ_HEAP) is not.
 */

#define _GNU_SOURCE

#include <errno.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/wait.h>
#include <unistd.h>

#include "fozzie/runtime/target.h"
#include "t1kc.h"

/* As rt/vm.c has them. */
#define T1K_COV_EDGES ((uint32_t)1 << 20)
#define T1K_COV_CMPS 16384

/* The steps and the heap a program may take; output past the buffer is
 * dropped. A heap no larger keeps one that a program fills from making
 * the collector work for seconds before it gives up. */
#define T1K_FUZZ_STEPS 4000000
#define T1K_FUZZ_HEAP ((size_t)64 << 20)

/* What the VM's coverage hooks write (rt/vm.c), in memory the child
 * shares with the parent. */
unsigned char *t1k_cov_edges;
uint64_t *t1k_cov_cmps;
uint32_t *t1k_cov_ncmps;

extern void __sanitizer_cov_8bit_counters_init(char *begin, char *end);
extern void __sanitizer_cov_pcs_init(const uintptr_t *begin, const uintptr_t *end);
extern void __sanitizer_cov_trace_cmp1(uint8_t a, uint8_t b);
extern void __sanitizer_cov_trace_cmp2(uint16_t a, uint16_t b);
extern void __sanitizer_cov_trace_cmp4(uint32_t a, uint32_t b);
extern void __sanitizer_cov_trace_cmp8(uint64_t a, uint64_t b);
extern void __sanitizer_cov_trace_const_cmp1(uint8_t a, uint8_t b);
extern void __sanitizer_cov_trace_const_cmp2(uint16_t a, uint16_t b);
extern void __sanitizer_cov_trace_const_cmp4(uint32_t a, uint32_t b);
extern void __sanitizer_cov_trace_const_cmp8(uint64_t a, uint64_t b);

/* The C code's own counters, which the instrumentation places in this
 * section; their copy, which the child writes back. */
extern unsigned char __start___sancov_cntrs[] __attribute__((weak));
extern unsigned char __stop___sancov_cntrs[] __attribute__((weak));
static unsigned char *c_counters;

static t1kc_ctx ctx;
static void *heap;

static void *
shared(size_t n)
{
	void *p = mmap(0, n, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS, -1, 0);

	if (p == MAP_FAILED) {
		perror("t1kc-fuzz: mmap");
		abort();
	}
	return p;
}

/*
 * The VM's counters, registered before fozzie's runtime starts, as the
 * instrumentation registers its own; with a table of as many entries, so
 * that fozzie still has one for every counter. Its "PCs" are the counters'
 * offsets in the code, which is what they stand for.
 */
__attribute__((constructor)) static void
register_coverage(void)
{
	static uintptr_t pcs[2 * T1K_COV_EDGES];
	uint32_t i;

	t1k_cov_edges = shared(T1K_COV_EDGES);
	t1k_cov_cmps = shared(3 * sizeof(uint64_t) * T1K_COV_CMPS);
	t1k_cov_ncmps = shared(sizeof *t1k_cov_ncmps);
	for (i = 0; i < T1K_COV_EDGES; i++) {
		pcs[2 * i] = (uintptr_t)0x7100000000 + i;
		pcs[2 * i + 1] = 0;
	}
	__sanitizer_cov_8bit_counters_init((char *)t1k_cov_edges, (char *)t1k_cov_edges + T1K_COV_EDGES);
	__sanitizer_cov_pcs_init(pcs, pcs + 2 * T1K_COV_EDGES);
}

/* A file's bytes, or exits. */
static uint8_t *
slurp(const char *path, size_t *len)
{
	FILE *f = fopen(path, "rb");
	uint8_t *buf = 0;
	size_t cap = 0, n = 0;

	if (!f) {
		fprintf(stderr, "t1kc-fuzz: cannot read %s: %s\n", path, strerror(errno));
		exit(2);
	}
	for (;;) {
		if (n == cap) {
			cap = cap ? 2 * cap : 1 << 20;
			buf = realloc(buf, cap);
			if (!buf) {
				abort();
			}
		}
		size_t k = fread(buf + n, 1, cap - n, f);
		if (k == 0) {
			break;
		}
		n += k;
	}
	fclose(f);
	*len = n;
	return buf;
}

/*
 * Runs t1kc until it ends, fails or yields of its own accord, with the
 * input given, within a number of steps (0: as many as it takes), which
 * counts across the runs that resuming it after output takes; its output
 * goes nowhere, its error output to standard error. Returns what t1k_run
 * last did.
 */
static int
drive(uint64_t steps)
{
	static uint8_t out[1 << 16], eout[1 << 12];
	uint64_t start = t1k_steps(&ctx.vm);

	for (;;) {
		int r;

		if (steps) {
			uint64_t used = t1k_steps(&ctx.vm) - start;

			if (used >= steps) {
				return T1K_YIELD;
			}
			t1k_budget(&ctx.vm, steps - used);
		}
		t1k_output(&ctx.vm, out, sizeof out);
		t1k_error_output(&ctx.vm, eout, sizeof eout);
		r = t1k_run(&ctx.vm);
		if (t1k_error_output_len(&ctx.vm)) {
			fwrite(eout, 1, t1k_error_output_len(&ctx.vm), stderr);
		}
		if (r != T1K_YIELD) {
			return r;
		}
		switch (t1k_wait(&ctx.vm)) {
		case T1K_WAIT_INPUT:
			/* All the input was given at once. */
			t1k_input_end(&ctx.vm);
			break;
		case T1K_WAIT_YIELD:
		case T1K_WAIT_BUDGET:
			return r;
		default:
			break;
		}
	}
}

/*
 * Boots t1kc: the kernel's bundle, the resource "kernel" (a line of
 * options, --fuzz among them, then the kernel's sources and "@@"), which
 * it interprets before it yields.
 */
int
LLVMFuzzerInitialize(int *argc, char ***argv)
{
	static const char prefix[] = "--fozzie-resource=kernel=";
	static t1k_config config;
	const char *path = 0;
	uint8_t *bundle;
	size_t len;
	int i, r;

	for (i = 1; i < *argc; i++) {
		if (strncmp((*argv)[i], prefix, sizeof prefix - 1) == 0) {
			path = (*argv)[i] + sizeof prefix - 1;
		}
	}
	if (!path) {
		fprintf(stderr, "t1kc-fuzz: no kernel bundle (--fozzie-resource=kernel=PATH)\n");
		exit(2);
	}
	bundle = slurp(path, &len);
	if (__start___sancov_cntrs && __stop___sancov_cntrs > __start___sancov_cntrs) {
		c_counters = shared((size_t)(__stop___sancov_cntrs - __start___sancov_cntrs));
	}
	heap = calloc(1, T1K_FUZZ_HEAP);
	config.heap.kind = T1K_HEAP_REGION;
	config.heap.buf = heap;
	config.heap.size = T1K_FUZZ_HEAP;
	config.heap.flags = T1K_HEAP_ZEROED;
	if (!heap || t1k_init(&ctx.vm, &t1kc_program, &config) != T1K_OK ||
	    t1k_start(&ctx.vm, T1KC_ENTRY_MAIN) != T1K_OK) {
		fprintf(stderr, "t1kc-fuzz: cannot start t1kc\n");
		exit(2);
	}
	t1k_input(&ctx.vm, bundle, len);
	r = drive(0);
	if (r != T1K_YIELD || t1k_wait(&ctx.vm) != T1K_WAIT_YIELD) {
		fprintf(stderr, "t1kc-fuzz: t1kc did not boot: %s\n", t1k_error(&ctx.vm));
		exit(2);
	}
	/* The bundle stays the input's until the program replaces it. */
	return 0;
}

/* In the child: the program, run to its end; exits with the result. */
static void
child(const uint8_t *data, size_t size)
{
	int r, code;

	prctl(PR_SET_PDEATHSIG, SIGKILL);
	t1k_input(&ctx.vm, data, size);
	t1k_input_end(&ctx.vm);
	r = drive(T1K_FUZZ_STEPS);
	code = 0;
	if (r == T1K_ERROR) {
		int e = t1k_error_code(&ctx.vm);

		if (e != T1K_ERR_MEMORY) {
			fprintf(stderr, "t1kc-fuzz: t1kc failed: %s (in %s, at %u)\n", t1k_error(&ctx.vm),
			    t1k_error_function(&ctx.vm), t1k_error_offset(&ctx.vm));
			code = 16 + e;
		}
	}
	if (c_counters) {
		memcpy(c_counters, __start___sancov_cntrs, (size_t)(__stop___sancov_cntrs - __start___sancov_cntrs));
	}
	fflush(stderr);
	_exit(code);
}

/* The comparisons the child recorded, each once (a loop repeats them),
 * handed to fozzie in the narrowest width both words fit. */
static void
replay_comparisons(void)
{
	static uint64_t seen[2 * T1K_COV_CMPS][2];
	uint32_t n = *t1k_cov_ncmps, i, mask = 2 * T1K_COV_CMPS - 1;

	memset(seen, 0, sizeof seen);
	for (i = 0; i < n && i < T1K_COV_CMPS; i++) {
		uint64_t a = t1k_cov_cmps[3 * i], b = t1k_cov_cmps[3 * i + 1], m = a | b;
		int k = t1k_cov_cmps[3 * i + 2] != 0;
		/* A pair is a slot's, by its hash: (0, 0) is never recorded, as
		 * the words it would compare are equal. */
		uint32_t h = (uint32_t)((a * 0x9E3779B97F4A7C15u ^ b * 0xC2B2AE3D27D4EB4Fu ^ (uint64_t)k) >> 40) & mask;

		if (a == b) {
			continue;
		}
		while (seen[h][0] | seen[h][1]) {
			if (seen[h][0] == a && seen[h][1] == (b ^ (uint64_t)k << 63)) {
				break;
			}
			h = (h + 1) & mask;
		}
		if (seen[h][0] | seen[h][1]) {
			continue;
		}
		seen[h][0] = a;
		seen[h][1] = b ^ (uint64_t)k << 63;

		if (m <= UINT8_MAX) {
			k ? __sanitizer_cov_trace_const_cmp1((uint8_t)a, (uint8_t)b) : __sanitizer_cov_trace_cmp1((uint8_t)a, (uint8_t)b);
		} else if (m <= UINT16_MAX) {
			k ? __sanitizer_cov_trace_const_cmp2((uint16_t)a, (uint16_t)b) : __sanitizer_cov_trace_cmp2((uint16_t)a, (uint16_t)b);
		} else if (m <= UINT32_MAX) {
			k ? __sanitizer_cov_trace_const_cmp4((uint32_t)a, (uint32_t)b) : __sanitizer_cov_trace_cmp4((uint32_t)a, (uint32_t)b);
		} else {
			k ? __sanitizer_cov_trace_const_cmp8(a, b) : __sanitizer_cov_trace_cmp8(a, b);
		}
	}
}

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	int status;
	pid_t pid;

	*t1k_cov_ncmps = 0;
	if (c_counters) {
		memset(c_counters, 0, (size_t)(__stop___sancov_cntrs - __start___sancov_cntrs));
	}
	fflush(stderr);
	pid = fork();
	if (pid < 0) {
		perror("t1kc-fuzz: fork");
		abort();
	}
	if (pid == 0) {
		child(data, size);
	}
	while (waitpid(pid, &status, 0) < 0) {
		if (errno != EINTR) {
			perror("t1kc-fuzz: waitpid");
			abort();
		}
	}
	if (c_counters) {
		size_t n = (size_t)(__stop___sancov_cntrs - __start___sancov_cntrs), i;

		for (i = 0; i < n; i++) {
			__start___sancov_cntrs[i] |= c_counters[i];
		}
	}
	replay_comparisons();
	if (WIFSIGNALED(status)) {
		/* The child's crash, or its sanitizer's abort, is the parent's. */
		signal(WTERMSIG(status), SIG_DFL);
		raise(WTERMSIG(status));
		abort();
	}
	return WIFEXITED(status) ? WEXITSTATUS(status) : 0;
}
