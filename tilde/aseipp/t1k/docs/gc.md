<!-- SPDX-FileCopyrightText: © 2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# The collectors

A compiled program that allocates has one of two collectors, which its
host chooses when it initializes the program's context (`t1k_init` and
its `t1k_heap_config`, [vm.md](vm.md), "The host interface"):

- **The portable collector** (`rt/gc_portable.c`, "The portable
  collector" below), for a region of memory the host gives: generational,
  as Java's serial collector, needing nothing of the system, no threads
  and no C library, for bare metal as much as for any system.
- **The concurrent collector** (`rt/gc_c4.c`), for the system's memory on
  Linux: concurrent, compacting, region-based, built on userfaultfd, and
  sized by itself, whose plan, decided with the user on 2026-10-31, the
  rest of this document is.

The user's choice of 2026-11-01: the two share what `rt/t1k.h` holds in
the C file (`T1K_RUNTIME`: the blocks, arenas, the walking of references),
the host chooses explicitly, and the portable collector replaced the
non-moving mark-and-sweep that managed a host's region before.

## The portable collector

In the region: the starts and marks bitmaps (a bit per granule), per card
of 64 granules a count for compaction and the first block it holds, a
byte per card for the write barrier, and a mark stack (a 64th of the
region); then the heap.

- **The young generation**, at the top: a quarter of the heap, or half of
  what is free if less, eden eight tenths of it and two survivor spaces.
  The program bumps a pointer in eden. A minor collection copies what
  lives in eden to the survivor space not in use, and what lives in the
  one in use, which has survived a collection already, to the old
  generation, as does what the survivor space cannot take: Cheney's scan,
  the new address left in the header of the block copied (`T1K_FORWARDED`).
- **The old generation**, at the bottom, grows by bumping a pointer: what
  minor collections promote, and blocks of a quarter of eden or more. The
  VM's write barrier marks the card of any reference it stores there; a
  minor collection takes the references of marked cards into the young
  generation as roots, and a card stays marked while it has some.
- **A full collection**, when the old generation might not take all a
  minor collection could promote: marks from the roots (a fixed stack,
  and rescans when it overflows), counts the live granules before each 64,
  forwards every reference by those counts and a popcount, then slides
  each live block down in address order. The old generation is then
  without holes, and the young generation laid out again over what is
  free.
- **Finding a block** in the old generation goes by the first block of
  the card, then forward, since it has no gaps; in the young generation,
  where blocks are small, by the starts bitmap.
- With no clock it measures no pause; with no C library, a failed heap
  check (`T1K_HEAP_VERIFY`) says so as the program's error, and traps.
- The hosted `main` takes it with `T1K_GC_MODE=portable` (a region of
  `T1K_GC_LIMIT` bytes or 256 MiB), and where the concurrent collector is
  not (`T1K_NO_C4`, other systems).

## What it must be

- **Concurrent.** Marking and moving run on threads of their own while
  the program runs. The program stops only for short pauses, whose length
  depends on its roots (stacks bounded when it is compiled), not on its
  heap.
- **Compacting.** Live objects move out of sparse regions into dense
  ones, so memory never fragments and allocation is a pointer bump.
- **Scalable.** Work is parallel across GC threads, and copying is
  proportional to what is evacuated, not to the whole live set, so large
  heaps on large machines are no worse than small ones.
- **Automatic.** No options: it reads its cgroup (memory and CPU limits,
  and what its ancestors allow) and the machine, sizes the heap and its
  threads, and paces collections from what it measures, again every cycle.
  t1k's `--heap` is gone (the user, 2026-10-31). A host may still choose
  the limit, the reservation and the workers itself (`t1k_heap_config`,
  each 0 for automatic, 2026-11-01); the collector reads no environment,
  and the hosted `main`, a host like any other, maps `T1K_GC_LIMIT` and
  the tests' variables ("Testing") into its configuration.
- **Linux only**, on userfaultfd (the user's choice; no other platform is
  a goal).

## Who gets it

- **Hosted programs**, those with t1k's C `main` (t1kc among them): the
  runtime owns the process.
- **Embedded programs**, through the host interface by which the host
  lets the runtime map memory and run GC threads in its process, and stops
  them when it is done with the program ("Step 5, as built").
- A host that gives a region has the portable collector.
- Later, other platforms get a collector of their own, without
  userfaultfd, behind the same interface as embedded hosts (the user,
  2026-10-31).

## The kernel

On this machine (Fedora, Linux 7.2.13) userfaultfd works unprivileged
with `UFFD_USER_MODE_ONLY` (`vm.unprivileged_userfaultfd` is 0, and
`/dev/userfaultfd` is root's), and reports features up to `UFFDIO_MOVE`
(missing and write-protect faults, minor faults, poison, SIGBUS mode,
moving pages). Linux 7.2's read-write protection (`UFFDIO_RWPROTECT`,
traps on any access to a present page) is documented but not there, not
even in this kernel's uapi header; the user expects a kernel with it soon.
The collector detects it at startup and works without it. With
`UFFD_USER_MODE_ONLY`, a fault the kernel itself takes on a registered
range fails: a C function (`extern`) must not hand heap memory to a system
call.

## The design

Region-based concurrent evacuation, as in C4 and ZGC: new pages built on
page faults, and old addresses forwarded by a load barrier in the VM, as
C4's LVB (the user's choice for step 3, 2026-10-31, over trapping pages,
which stays a later option: "Evacuation").

### Heap and regions

- One large reservation of address space (`mmap`, no reserve), far beyond
  the memory the heap may use: address space is cheap, and evacuation
  takes contiguous runs of it.
- Fixed-size regions (2 MiB, or larger for very large heaps). Each has a
  state (free, allocating, full, evacuating), a bump pointer, its live
  bytes after marking, and its top at mark start.
- Side tables, outside the heap: a bit per 8-byte granule where blocks
  start (interior pointers find their block, as today), and a live bitmap
  marking every granule of every live block.
- Blocks keep today's 16-byte header (size, flags, element count,
  descriptor), so instances and array storage are walked as today.
- Large objects (half a region or more) get runs of regions of their own,
  and are never copied.

### Allocation

The program bumps a pointer in its allocation region, and takes a free
region when it is full. When no memory is left, the allocating instruction
gives way to the collector and runs again from its start once memory is
free: allocating instructions become restartable, their first effect the
allocation, and none keeps a raw heap pointer across one (today `concat`,
`to-string` and `make` do).

### Safepoints and pauses

The program stops only at instruction boundaries, where every reference
it holds is in its stacks and frames: it polls a flag at calls, backward
jumps and allocations. A program outside `t1k_run` (its host doing input
or output) is stopped already. A pause is a handshake: the collector sets
the flag, the program parks, the collector works on its roots, and lets it
go.

### Marking

Concurrent, snapshot-at-the-beginning:

1. **Pause:** every region's top is recorded (what is allocated after it
   is live, allocated black), and the roots marked: the object slots of
   the frames' windows, the frames of bytes and the arenas in them, the
   pending output.
2. **Concurrent:** GC threads trace from the roots through the live
   bitmap, in parallel with work stealing, counting each region's live
   bytes. While marking runs, every reference store the program makes
   logs the reference it overwrites (`put` on fields and elements, their
   clears, `copy`), which keeps every object of the snapshot reachable.
3. **Remark pause:** the logs are drained, marking finishes, the
   evacuation set is chosen (regions mostly garbage, as much as the free
   space allows), and evacuation begins in the same pause.

### Evacuation

The evacuation set's live objects get new addresses in one contiguous run
of fresh address space, in their order: the new address of any address
in an evacuated region (interior ones included) is its chunk's new base
plus the live granules before it in its chunk (one popcount), from a table
per evacuated region.

In the evacuation pause, the roots are updated to the new addresses, and
from then on the program sees nothing but new addresses. Two things then
need work before the program may use them:

- **New pages**, in the run: not there yet. The run is registered for
  missing-page faults, GC threads build its pages in order (copy the
  objects that land there, update the references in them, install the page
  with `UFFDIO_COPY`), and a program touching a page not yet built faults,
  and has it built first.
- **References that stay**, in objects not evacuated, which may still be
  old addresses. The VM checks every reference it reads from memory while
  objects move against a byte per region; an old one is forwarded and the
  slot healed, as the collector's thread heals the rest of the heap. The
  check is a flag's test outside such a cycle.

When every new page is built and every old reference healed, a short
pause turns the barrier off, and the evacuated regions are free.

Trapping the pages that may hold old references instead, with no barrier
in the code, is the later option the user asked to keep (a switch, then
benchmarked against the barrier): protection keys first (this machine's
Zen 5 has them: writing PKRU denies a key's pages to the program at once,
and its faults arrive as SIGSEGV on its own thread, which fixes the page
and retags it), and read-write protection (`UFFDIO_RWPROTECT`) once the
kernel has it, else moving pages aside and back with `UFFDIO_MOVE`.

### Sizing and pacing

- Memory: the least of the cgroup's `memory.max` and `memory.high` (and
  its ancestors'), and the machine's memory; the heap keeps headroom below
  it, and grows with the live set while collections cost little.
- Threads: from the cgroup's `cpu.max` quota, `cpuset.cpus.effective` and
  the processors online.
- A cycle starts when the heap, at the allocation rate measured, would
  reach its target before a cycle, at the rate measured, could finish.
- All of it is read again every cycle, so a cgroup changed under the
  program is followed.

### Without userfaultfd

Where userfaultfd is refused, and under AddressSanitizer, evacuation is
done in the pause: objects copied and every trapped page updated before
the program resumes. Slower pauses, the same heap, still compacting.

## Step 1, as built

`rt/gc_c4.c` (then `rt/gc.c`), part of the C file of every program that
has t1k's C `main` and allocates (`T1K_C4`, then `T1K_GC`):

- **Sizing.** The memory the process may use is the least of the
  machine's and every `memory.max` and `memory.high` from its cgroup up;
  the processors, likewise from `cpu.max`. The heap reserves eight times
  that memory in address space (64 GiB to 64 TiB, halved until the system
  grants it, and twice the limit at least), and uses at most seven
  eighths of the memory, or the host's limit (the hosted `main`'s
  `T1K_GC_LIMIT`, with `k`, `m` or `g`), and half the reservation at
  most, but four regions at least; the host may choose the reservation
  too. Of that limit an eighth (a region at least) is a reserve,
  which collecting early keeps free for evacuation.
- **Regions** of 2 MiB: free, allocating, full, huge (a run holding one
  block of 1 MiB or more, never moved, freed whole when dead) or
  evacuating. A free region's pages go back to the system (`MADV_DONTNEED`),
  so fresh memory is zero, and the program allocates only above a
  region's top, a pointer it bumps. Free regions are taken lowest first.
- **Blocks** are those `rt/t1k.h` lays out. Array storage has a granule more than its
  elements need, so that a view past the last element, of none, still
  points into its block.
- **Collecting**: the target is twice what the last collection found
  live (16 MiB at least, or a sixteenth of the limit if less; at most the
  limit less the reserve). Step 1 collected in the allocation that would
  pass it, or found no region left; step 2 starts cycles earlier
  ("Step 2, as built"). Marking sets every granule of every live block in
  the live bitmap (only the start of a huge one) and counts each region's
  live bytes, from the roots and with a mark stack that grows.
- **Evacuation** goes in rounds, as long as they free memory, each
  making room for the next, so that a heap at its limit still compacts.
  A round takes the regions at most three quarters live, the sparsest
  first, as many as the memory left below the limit can take.
  Their live blocks go, in order, to one run of fresh regions: a block's
  new address is its region's place in the run plus the live granules
  before it in its region, a prefix per 64 granules and a popcount. Blocks
  packed into the run may cross into the next region; the granules a
  region starts with that belong to a live block of the region before
  (its lead) move with that region, so a region with a lead is evacuated
  only with the one before it. Then every reference is updated: the roots,
  and the live blocks of every region that stays, the run included, and
  the evacuated regions are given back.
  Interior references move with their block. Allocation goes on in its
  region if that stays, else after the last block moved.
- **Instructions that allocate** read their operands from the stacks again
  after allocating (`AMAKE`, `SCAT`, `TOSTR`); print's pending output is a
  root the collector updates.

## Step 2, as built

Marking runs on a thread of the collector's own, started with the heap
(without one, the program collects by itself, as in step 1):

- **Cycles.** Once the regions in use pass the trigger, halfway from what
  the last cycle found live to the target, the program asks for a cycle
  and goes on; only at the target does it wait for one, and after that
  it may use the whole limit before it runs out.
- **Pauses** are a handshake under a mutex: the collector sets the
  program's safepoint flag and waits until it has parked, at a call or a
  backward jump (`T1K_POLL` in vm.c), or in an allocation that waits, or
  is outside `t1k_run`, where the hosted `main` does input and output.
  A program that leaves `t1k_run` cannot come back during a pause.
- **The snapshot pause** records every region's top (what is allocated
  above it from then on is live, and never scanned while marking) and
  marks the roots, then turns the barrier on.
- **Marking** follows references through the live bitmap while the
  program runs. The program logs each reference it is about to overwrite
  in memory (`T1K_OVERWRITE`: puts, clears, `copy`, `acopy`, and stores of
  a view's data), a thousand at a time, into a queue the collector
  drains; frames are roots, and need no barrier. The collector's thread
  and the program share the frontier, region states and tops, the starts
  bitmap and reference slots, all read and written atomically
  (relaxed, which costs nothing on x86 and ARM); references are moved a
  word at a time, atomically, only while marking.
- **The final pause** turns the barrier off, marks what was logged and
  what is still queued, and evacuates as in step 1. What was allocated
  since the snapshot is live without marks, so that the pause need not
  walk it: a region allocated in since (young) is not evacuated in that
  cycle, its bytes above its top at the snapshot count as live, and
  walks of the heap take its blocks there as live.
- `T1K_STATS` adds the pauses: how many, their time in all and at most.
- A C function the program calls (`extern`) runs as the program does: a
  pause waits for it to return, and it must not overwrite references in
  the heap, which would escape the barrier.

## Step 3, as built

Objects move while the program runs, when the kernel gives a userfaultfd
(unprivileged, for the program's faults only), else in the pause as in
step 1:

- **The final pause** plans one round of evacuation (step 1's choice and
  forwarding), registers the run for missing faults, records each
  region's top (what the collector's thread will heal), updates the roots
  and turns the load barrier on. A region the round evacuates, and the
  next (for the tail of its last block), are marked in a byte per region.
- **Pages of the run** are built by the collector's thread in order and,
  for those the program touches first, by a second thread that serves its
  faults; a bit per page says who builds it, claimed atomically (the
  pager under the lock, so that a fault read late never claims a page of
  the next round). A page is the live granules that move to it, found by
  the prefixes and a select in a word, copied a run of live granules at a
  time, with their references forwarded and their starts marked.
- **The load barrier** (`t1k_load_ref` in vm.c): references read by gets,
  every read of a view's data, and what `copy` and `acopy` copy.
- **The heap heals**: the collector's thread forwards every reference of
  every live block (marked, or young) below the tops of the final pause
  with a compare-and-swap, which loses to anything the program stored
  meanwhile. In the region after an evacuated one, only the tail of its
  last block is forwarded: past it, the program may be allocating.
- **The end**: once every page is installed, the run is unregistered, and
  a pause turns the barrier off. The evacuated regions are given back
  after it (their pages dropped, which is slow, then freed under the lock
  the program takes regions under), and the marks cleared; only then does
  the cycle count as done, for a program that waits for one. Those
  regions count towards the limit until free, but not towards the
  trigger or the target.
- **Pauses** are then the snapshot (the roots, and a pass over the
  regions), the final one (what marking has left, the plan, whose
  prefixes are work in proportion to the regions evacuated, and the
  roots), and the end (a pass over the regions): with 115 MB live and
  some 900 MB of garbage made a second, 0.3 ms at most against step 2's
  20 ms.
- `T1K_STATS` adds the pages built and the faults served; the mode
  `T1K_HEAP_MARKING` or `T1K_HEAP_STOPPED` (the hosted `main`'s
  `T1K_GC_MODE=marking` or `stopped`), for tests, moves objects in the
  pause, or does without the thread.

## Step 4, as built

The collector's work is shared among workers, a quarter of the
processors the process may use (those online, each `cpu.max` quota, and
its affinity, which its cgroup's cpuset sets), one to 16 (two at least
under the tests' stress), or as many as the host chooses: the
collector's thread, and helpers that do their part of each phase it
runs, marking, building pages, healing.

- **Marking.** A worker claims a block by setting, in one atomic
  operation, the granules of it in its start's word of the live bitmap;
  the first to set the start's bit scans it. Each has a stack of its own;
  one with many blocks gives up its 256 oldest (nearest the roots, so the
  most work) as a chunk when another is idle; an idle one takes chunks,
  and what the program logged, a chunk's worth at a time. Marking is done
  when every worker is idle at once. The final pause marks in parallel
  too. Live bytes per region are added up per worker and added to the
  region's count when it moves on to another region.
- **Building and healing** take pages and regions from shared counters.
- **The region allocated in** is retired at the snapshot, so that it may
  be evacuated in that cycle; the program goes on in a young one.
- **Pacing.** A cycle starts halfway from what is live to the target, or
  earlier if what a cycle needs before it frees memory, as measured (what
  the program allocates and what objects move to), with half again to
  spare, would not fit; never later, since a cycle the program waited for
  measures short.
- **Waiting.** The program waits for a cycle only at the limit, less the
  reserve, as in ZGC and C4: the target says when cycles start, and a
  program that outruns one grows the heap meanwhile rather than stop.
  (Waiting at the target cost t1kc's analysis of search 9 stalls and 4%.)
  Without the collector's thread, the program collects at the target.
- `T1K_STATS` adds the stalls (allocations that waited for a cycle), the
  workers, and the cycles' times.

With 700 MB live and churning, four workers against one (both waiting
at the target, as then): cycles of 89 ms on average against 140 (218 at
most against 505), 14 ms of stalls against 433, 2.33 s against 2.73, and
1.3 GB at most against 1.7.

## Step 5, as built

Embedded programs have the concurrent collector too, each context its
own heap with its threads (the user, 2026-11-01); since the collectors'
reorganization, the host chooses it explicitly:

- **`t1k_init`**, with `T1K_HEAP_SYSTEM` (and a limit, a reservation
  and workers, or 0 for each), maps the heap and starts the threads;
  `t1k_run` does the handshake (the program counts as stopped outside
  it), for the hosted `main` and a host alike.
- **`t1k_fini`** ends the threads (abandoning a cycle), closes the
  userfaultfd, and unmaps every mapping; the host may then initialize the
  context again, with another heap.
- **`t1k_stats`** gives `t1k_heap_stats`, published under the lock
  after each pause, with the memory and processors the collector found
  and the address space it reserved.
- The collector stops the program at its next step (a call or a
  backward jump) through the same word as the host's interrupts
  (`vm->signal`), which the program reads at each.

## Benchmarks

`bench/gcbench.c` drives the runtime directly from C, as compiled code
would (the barriers, safepoints, roots in the object slots), so that it
measures the collectors and not a program's interpretation; it is built
by `buck2 build depot-tilde//aseipp/t1k:gcbench`, and `bench/gcbench.sh
GCBENCH [SCALE]` runs its workloads with each collector, one 16 GiB heap
or 8 threads of a 1 GiB heap each, every run in a scope of 24 GiB:

- **churn**: nodes of 48 bytes, every eighth kept in a window of slots (1
  Mi, or 128 Ki each), replacing what was there; 32 GiB allocated, or
  8 GiB each.
- **live**: half the live bytes (4 GiB, or 256 MiB each) of nodes in one
  list held by arrays of arrays, then new nodes, one in four stored over
  random slots, the others garbage referring to old ones; 16 GiB, or
  4 GiB each.
- **mixed**: filled blobs of 16 bytes to 8 KiB, and one in a hundred of
  64 KiB to 4 MiB, kept at random in a window of a quarter of the heap's
  bytes; 32 GiB, or 4 GiB each.

Pauses are what the program stopped for: the concurrent collector's
pauses, which it measures, and the portable collector's collections,
which the benchmark times around the allocations that collect. Stalls
are allocations that waited for a concurrent cycle; a cycle's time runs
from its snapshot to the memory it frees. Measured 2026-11-01 on a Ryzen 9
9950X3D2 (16 processors, 30 GiB), both heaps with transparent huge pages:

| workload | collector | heap | threads | wall s | CPU s | GB/s | collections | minor | pauses | pauses ms | max pause ms | stalls | stalls ms | cycle ms | max cycle ms | live MB | peak RSS MB |
| --- | --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| churn | portable | 16g | 1 | 4.70 | 4.68 | 7.31 | 10 | 10 | 10 | 725.2 | 74.847 | 0 | 0.0 | 0.0 | 0.0 | 0 | 3255 |
| churn | c4 | 16g | 1 | 6.14 | 22.36 | 5.60 | 46 | 0 | 136 | 94.4 | 2.515 | 0 | 0.0 | 127.0 | 146.7 | 500 | 1747 |
| live | portable | 16g | 1 | 20.95 | 20.91 | 0.94 | 6 | 6 | 6 | 8668.9 | 1732.471 | 0 | 0.0 | 0.0 | 0.0 | 0 | 8927 |
| live | c4 | 16g | 1 | 16.66 | 69.41 | 1.18 | 8 | 0 | 23 | 50.7 | 19.655 | 0 | 0.0 | 1045.8 | 3968.7 | 6357 | 14497 |
| mixed | portable | 16g | 1 | 4.11 | 4.10 | 8.36 | 10 | 8 | 10 | 2347.6 | 487.044 | 0 | 0.0 | 0.0 | 0.0 | 4183 | 14253 |
| mixed | c4 | 16g | 1 | 2.47 | 7.21 | 13.91 | 36 | 0 | 104 | 49.0 | 3.802 | 0 | 0.0 | 60.0 | 153.9 | 5116 | 9829 |
| churn | portable | 1g | 8 | 3.03 | 23.81 | 22.67 | 336 | 336 | 336 | 6778.8 | 25.572 | 0 | 0.0 | 0.0 | 0.0 | 0 | 1844 |
| churn | c4 | 1g | 8 | 4.50 | 68.07 | 15.26 | 494 | 0 | 1467 | 627.9 | 23.319 | 0 | 0.0 | 64.9 | 130.7 | 606 | 2540 |
| live | portable | 1g | 8 | 6.83 | 53.66 | 5.21 | 176 | 168 | 176 | 26167.3 | 788.214 | 0 | 0.0 | 0.0 | 0.0 | 2212 | 6595 |
| live | c4 | 1g | 8 | 9.95 | 152.31 | 3.58 | 122 | 0 | 355 | 237.8 | 11.963 | 66 | 21292.9 | 472.3 | 1201.5 | 3473 | 7863 |
| mixed | portable | 1g | 8 | 3.16 | 24.78 | 10.86 | 168 | 131 | 168 | 15585.1 | 179.077 | 0 | 0.0 | 0.0 | 0.0 | 2003 | 7211 |
| mixed | c4 | 1g | 8 | 2.59 | 34.14 | 13.28 | 848 | 0 | 2532 | 500.9 | 3.741 | 0 | 0.0 | 13.5 | 30.6 | 2121 | 3462 |

What it says:

- **Pauses.** With one heap, the concurrent collector's longest pause is
  20 to 500 times shorter: 2.5 ms against 75 for churn, 20 ms against
  1.7 s for live (a full collection of some 4 GiB), 3.8 ms against
  487 ms for mixed. The portable collector's minor collections cost what
  survives (tens of milliseconds), its full ones what lives.
- **Throughput and processor time.** The portable collector does more
  with less: on churn, 7.3 GB/s against 5.6 on one processor against
  some four, since a young generation collects garbage that dies young
  without marking the old one. The concurrent collector marks and heals
  the whole heap every cycle, so its processor time grows with the live
  heap (69 s against 21 for live). On mixed it is faster, as its large
  blocks get regions of their own that are never copied.
- **Eight heaps at once.** Each concurrent heap has its own workers
  (eight heaps, 48 threads of collectors on 16 processors), which then
  compete with the programs: on live, cycles take 0.5 to 1.2 s and the
  programs stall for 21 s in all; pauses still stay at 12 ms or less.
- **Memory.** The concurrent collector waits only at its limit, so a
  program that outruns it grows towards the limit (14.5 GB for live);
  the portable collector uses the region it is given.
- Found by the benchmark and fixed: the concurrent collector gave
  regions back to the system and faulted them in again a page at a time
  (2.1 million faults for 8 GB of churn; it now asks for huge pages, and
  takes 25 thousand), and released dead huge runs in the final pause
  (35 ms; now after it).

What to do next, for the concurrent collector: generations (young
regions evacuated often, without marking the old ones), which the
throughput and processor time call for; one pool of workers shared by
every heap of a process, sized to the machine, which the eight heaps call
for; and finding what is left in its longest pauses with a large live
heap (20 ms).

## Testing

- The whole suite runs with the new collector in every compiled program.
- `T1K_GC_STRESS=N` collects every N allocations (1: at each) and checks
  the heap after every collection, which `T1K_GC_VERIFY` alone also asks
  for: every reference is into a block in use, in a region that stays.
  The hosted `main` maps them into its heap's configuration (`.stress`
  and `T1K_HEAP_VERIFY`), which a host gives the same way
  (tests/vm/gc-embed.t1, gc-host.t1).
  Every sanitized test that allocates runs with `T1K_GC_STRESS=1`; under
  AddressSanitizer, what evacuation leaves is poisoned.
- `T1K_STATS` reports collections, bytes moved, bytes live and the limit
  when the program ends.
- `T1K_GC_STRESS` starts a cycle every N allocations without waiting, so
  that cycles run back to back alongside the program; the GC-heavy tests
  also run with ThreadSanitizer (`%{exe-tsan}`).
- Stress programs: lists and maps that grow and shrink, views into the
  middle of storage, embedded instances, arenas, large arrays, output
  pending while objects move.
- The fuzzer runs compiled programs under the stress mode too.
- ThreadSanitizer builds of the runtime for the concurrent phases.

## Steps

1. **Regions, stopped** (done, "Step 1, as built"). The heap in regions
   with bump allocation, marking and region evacuation in the pause (no
   threads, no faults), restartable allocation, the sizing, the heap
   check, the stress mode. Already compacting: no more fragmentation.
2. **Concurrent marking** (done, "Step 2, as built"): the GC thread,
   safepoints and handshakes, the snapshot barrier.
3. **Concurrent evacuation** (done, "Step 3, as built"): missing-page
   faults for new pages, a load barrier for old references. Later, behind
   a switch and compared with it: trapped pages by protection keys, then
   by read-write protection once the kernel has it.
4. **Parallel and paced** (done, "Step 4, as built"): several GC
   threads, shared marking, pacing from what cycles need.
5. **Embedded hosts** (done, "Step 5, as built"): the interface, and
   stopping the threads.
6. Later: generations (young regions evacuated often), and the program's
   own faults served in a SIGBUS handler rather than by a GC thread.
7. A collector for other platforms, behind the embedded interface.
