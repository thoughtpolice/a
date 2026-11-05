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
    "third-party//rust:blake3",
    "third-party//rust:bytes",
    "third-party//rust:crc-fast",
    "third-party//rust:sha2",
    "third-party//rust:thiserror",
    "third-party//rust:zstd",
]

depot.rust_library(
    name = "blob-pack",
    srcs = SRCS,
    crate_root = "lib.rs",
    edition = "2024",
    tests = [":tests"],
    visibility = ["PUBLIC"],
    deps = DEPS,
)

TEST_DEPS = DEPS + [
    "third-party//rust:hegeltest",
]

depot.rust_test(
    name = "tests",
    srcs = glob(["*.rs"]),
    crate_root = "lib.rs",
    edition = "2024",
    deps = TEST_DEPS,
)

# Packs through S3 against chaos3, an S3-compatible server process that
# Buck starts as a local resource (see //src/chaos3:defs.bzl). Fault
# budgets belong to a server, so each scenario gets its own server and test
# target, and test_chaos3.rs selects a scenario's test by the
# `chaos3_scenario` cfg. The S3 client is a dependency of these tests only.
CHAOS3_BUCKET = "blob-pack"

CHAOS3_SCENARIOS = {
    "healthy": {},
    # GET bodies cut short, twice, after the first two.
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
    deps = TEST_DEPS + [
        "third-party//rust:futures",
        "third-party//rust:tokio",
        "//src/crates/s3-client",
    ],
) for name in CHAOS3_SCENARIOS]

# Fuzzing with fozzie. Each target runs as a short smoke test from seed
# corpora of real packs; for a longer campaign, give it a work directory:
#
#   buck2 run //src/gonzo/blob-pack:fuzz-footer -- \
#       --workdir /var/tmp/blob-pack-footer --jobs 2 --duration 600
depot.rust_binary(
    name = "fuzz-seeds",
    srcs = [
        "fuzz/common.rs",
        "fuzz/seeds.rs",
    ],
    crate_root = "fuzz/seeds.rs",
    edition = "2024",
    deps = [
        "third-party//rust:arbitrary",
        "third-party//rust:bytes",
        ":blob-pack",
    ],
)

[depot.genrule(
    name = "fuzz-seeds-" + corpus,
    out = corpus,
    cmd = "$(exe :fuzz-seeds) {} $OUT".format(corpus),
) for corpus in [
    "entries",
    "packs",
    "structured",
]]

FUZZ_DEPS = [
    ":blob-pack",
    "third-party//rust:arbitrary",
    "third-party//rust:bytes",
    "third-party//rust:zstd",
]

# Each target's source, seed corpus, smoke-test runs and per-input timeout.
FUZZ_TARGETS = {
    "entry": ("entry.rs", "entries", 256, 2000),
    "footer": ("footer.rs", "packs", 512, 1000),
    "mutate": ("mutate.rs", "structured", 128, 5000),
    "plan": ("plan.rs", "structured", 512, 1000),
    "roundtrip": ("roundtrip.rs", "structured", 64, 10000),
    "stream": ("stream.rs", "structured", 64, 10000),
    "verify": ("verify.rs", "packs", 512, 1000),
}

[rust_fuzz_binary(
    name = "fuzz-" + name,
    srcs = [
        "fuzz/" + src,
        "fuzz/common.rs",
    ],
    corpus = [":fuzz-seeds-" + corpus],
    crate_root = "fuzz/" + src,
    duration_seconds = 0,
    edition = "2024",
    jobs = 1,
    max_input = 1 << 20,
    runs = runs,
    timeout_ms = timeout_ms,
    deps = FUZZ_DEPS,
) for name, (src, corpus, runs, timeout_ms) in FUZZ_TARGETS.items()]

# AddressSanitizer builds of the parsers and the mutation target, which run
# slower, so fewer runs with longer timeouts.
[rust_fuzz_binary(
    name = "fuzz-" + name + "-asan",
    srcs = [
        "fuzz/" + FUZZ_TARGETS[name][0],
        "fuzz/common.rs",
    ],
    corpus = [":fuzz-seeds-" + FUZZ_TARGETS[name][1]],
    crate_root = "fuzz/" + FUZZ_TARGETS[name][0],
    duration_seconds = 0,
    edition = "2024",
    jobs = 1,
    max_input = 1 << 20,
    runs = 32,
    sanitizer = "address",
    timeout_ms = 4 * FUZZ_TARGETS[name][3],
    deps = FUZZ_DEPS,
) for name in [
    "entry",
    "footer",
    "mutate",
    "verify",
]]
