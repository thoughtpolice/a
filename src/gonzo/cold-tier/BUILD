# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", depot = "shims")
load("@root//src/chaos3:defs.bzl", "chaos3_local_resource")
load("@root//src/fozzie:defs.bzl", "rust_fuzz_binary")

SRCS = glob(
    ["*.rs"],
    exclude = ["test_*.rs"],
)

DEPS = [
    "third-party//rust:async-trait",
    "third-party//rust:bytes",
    "third-party//rust:futures",
    "third-party//rust:hex",
    "third-party//rust:hmac",
    "third-party//rust:libc",
    "third-party//rust:rand",
    "third-party//rust:reqwest",
    "third-party//rust:sha2",
    "third-party//rust:tokio",
    "//src/gonzo/blob-pack:blob-pack",
    "//src/crates/s3-client:s3-client",
]

# Fault injection is compiled out of the library; `cold-tier-faults` is the
# same crate with it on, for tests and fuzzers here and in its users.
depot.rust_library(
    name = "cold-tier",
    srcs = SRCS,
    crate_root = "lib.rs",
    edition = "2024",
    tests = [":tests"],
    visibility = ["PUBLIC"],
    deps = DEPS + ["//src/crates/faultline:disabled"],
)

depot.rust_library(
    name = "cold-tier-faults",
    srcs = SRCS,
    crate = "cold_tier",
    crate_root = "lib.rs",
    edition = "2024",
    visibility = ["PUBLIC"],
    deps = DEPS + ["//src/crates/faultline"],
)

TEST_DEPS = DEPS + [
    "third-party//rust:chrono",
    "third-party//rust:hegeltest",
    "third-party//rust:tempfile",
    "//src/crates/faultline:faultline",
]

depot.rust_test(
    name = "tests",
    srcs = glob(["*.rs"]),
    crate_root = "lib.rs",
    edition = "2024",
    deps = TEST_DEPS,
)

# The S3 backend against chaos3, an S3-compatible server process that Buck
# starts as a local resource (see //src/chaos3:defs.bzl). Fault budgets
# belong to a server, so each scenario gets its own server and test
# target, and test_chaos3.rs selects a scenario's tests by the
# `chaos3_scenario` cfg.
CHAOS3_BUCKET = "cold-tier"

CHAOS3_SCENARIOS = {
    "healthy": {},
    # The first GET and the first PUT stall for four seconds, and a tenth
    # of the rest for a fifth of a second.
    "slow": {
        "failpoints": [
            "s3.get_object.before=1*sleep(4000)->10%sleep(200)",
            "s3.put_object.before=1*sleep(4000)->10%sleep(200)",
        ],
        "fault_seed": 42,
    },
    # GET bodies cut short, twice, after the first two chunks.
    "body-truncated": {
        "failpoints": ["s3.get_object.body=2*off->2*return(truncate)"],
    },
    # PUTs and a multipart completion that fail after taking effect.
    "put-after-commit": {
        "failpoints": [
            "s3.put_object.after_commit=1*off->2*return(InternalError)",
            "s3.complete_multipart_upload.after_commit=1*return(InternalError)",
        ],
    },
    # chaos3's adversarial profile, from throttling and delays to errors
    # after writes commit and truncated bodies. The seed is pinned so the
    # campaign is a regression test; sweep other seeds by hand.
    "storage-v1": {
        "chaos": "storage-v1",
        "chaos_requests": 4000,
        "chaos_trace": True,
        "chaos_warmup_requests": 10,
        "fault_seed": 42,
    },
}

[chaos3_local_resource(
    name = "chaos3-" + name,
    buckets = [CHAOS3_BUCKET],
    **settings
) for name, settings in CHAOS3_SCENARIOS.items()]

[depot.rust_test(
    name = "chaos3-" + name + "-tests",
    srcs = glob(["*.rs"]),
    crate_root = "lib.rs",
    edition = "2024",
    env = {"CHAOS3_BUCKET": CHAOS3_BUCKET},
    local_resources = {"chaos3": ":chaos3-" + name},
    rustc_flags = [
        "--cfg=test_module_chaos3",
        "--cfg=chaos3_scenario=\"{}\"".format(name.replace("-", "_")),
        "--check-cfg=cfg(test, test_module_chaos3)",
        "--check-cfg=cfg(chaos3_scenario, values({}))".format(
            ", ".join(['"{}"'.format(s.replace("-", "_")) for s in CHAOS3_SCENARIOS]),
        ),
        "-Dunexpected_cfgs",
    ],
    deps = TEST_DEPS,
) for name in CHAOS3_SCENARIOS]

# Fuzzing with fozzie. Each target runs as a short smoke test from its seed
# corpus; for a longer campaign, give it a work directory:
#
#   buck2 run //src/gonzo/cold-tier:fuzz-ops -- \
#       --workdir /var/tmp/cold-tier-ops --jobs 2 --duration 600
#
# The directory targets write to small temporary directories, which each
# input removes when it is done.
FUZZ_DEPS = [
    ":cold-tier-faults",
    "third-party//rust:arbitrary",
    "third-party//rust:bytes",
    "third-party//rust:tempfile",
    "third-party//rust:tokio",
    "//src/gonzo/blob-pack:blob-pack",
    "//src/crates/faultline:faultline",
]

depot.rust_binary(
    name = "fuzz-seeds",
    srcs = [
        "fuzz/common.rs",
        "fuzz/seeds.rs",
    ],
    crate_root = "fuzz/seeds.rs",
    edition = "2024",
    deps = FUZZ_DEPS,
)

[depot.genrule(
    name = "fuzz-seeds-" + corpus,
    out = corpus,
    cmd = "$(exe :fuzz-seeds) {} $OUT".format(corpus),
) for corpus in [
    "keys",
    "structured",
    "tails",
]]

# Each target's source, seed corpus, smoke-test runs and per-input timeout.
FUZZ_TARGETS = {
    "check": ("check.rs", "tails", 512, 1000),
    "grant": ("grant.rs", "structured", 512, 1000),
    "keys": ("keys.rs", "keys", 1024, 1000),
    "listing": ("listing.rs", "structured", 128, 5000),
    "ops": ("ops.rs", "structured", 128, 10000),
}

FUZZ_EXTRA_SRCS = {
    "ops": ["test_model_core.rs"],
}

[rust_fuzz_binary(
    name = "fuzz-" + name,
    srcs = [
        "fuzz/" + src,
        "fuzz/common.rs",
    ] + FUZZ_EXTRA_SRCS.get(name, []),
    corpus = [":fuzz-seeds-" + corpus],
    crate_root = "fuzz/" + src,
    duration_seconds = 0,
    edition = "2024",
    jobs = 1,
    max_input = 1 << 16,
    runs = runs,
    timeout_ms = timeout_ms,
    deps = FUZZ_DEPS,
) for name, (src, corpus, runs, timeout_ms) in FUZZ_TARGETS.items()]

# AddressSanitizer builds of the parsers and the differential target,
# which run slower, so fewer runs with longer timeouts.
[rust_fuzz_binary(
    name = "fuzz-" + name + "-asan",
    srcs = [
        "fuzz/" + FUZZ_TARGETS[name][0],
        "fuzz/common.rs",
    ] + FUZZ_EXTRA_SRCS.get(name, []),
    corpus = [":fuzz-seeds-" + FUZZ_TARGETS[name][1]],
    crate_root = "fuzz/" + FUZZ_TARGETS[name][0],
    duration_seconds = 0,
    edition = "2024",
    jobs = 1,
    max_input = 1 << 16,
    runs = 32,
    sanitizer = "address",
    timeout_ms = 4 * FUZZ_TARGETS[name][3],
    deps = FUZZ_DEPS,
) for name in [
    "check",
    "grant",
    "keys",
    "ops",
]]
