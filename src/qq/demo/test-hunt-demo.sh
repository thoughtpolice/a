#!/usr/bin/env bash
# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0
#
# Runs the demo script, then the hunt command it prints, and checks that the
# hunt finds the commit the demo put the bug in. Also checks what the script
# does to a directory that is already there.
#
# Usage: test-hunt-demo.sh <path to create-hunt-demo.sh> <path to qq>

set -euo pipefail

DEMO=$(realpath "$1")
QQ=$(realpath "$2")
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# Nothing from the machine's own jj setup, and nothing left in its /tmp.
export HOME="$WORK/home" JJ_CONFIG="$WORK/config.toml" TMPDIR="$WORK/tmp"
mkdir -p "$HOME" "$TMPDIR"
cat > "$JJ_CONFIG" <<'EOF'
[user]
name = "Demo Test"
email = "demo-test@example.com"
EOF

# The demo builds its repository with the jj it is told to use.
export JJ="$QQ"

fail() {
    echo "FAILED: $*" >&2
    for output in "$WORK/demo.out" "$WORK/hunt.out"; do
        if [[ -f "$output" ]]; then
            echo "--- $output ---" >&2
            cat "$output" >&2
        fi
    done
    exit 1
}

# Runs the demo script with the given arguments. Output goes to
# $WORK/demo.out and the exit status to $STATUS.
demo() {
    STATUS=0
    bash "$DEMO" "$@" > "$WORK/demo.out" 2>&1 || STATUS=$?
}

info() {
    sed -n "s/^$1=//p" "$2/.hunt-demo-info"
}

# The hunt command the demo printed, run as printed, with `qq` being the one
# under test.
qq() {
    "$QQ" "$@"
}

run_printed_hunt() {
    local printed
    printed=$(grep -F 'qq hunt run' "$WORK/demo.out") || fail "the demo printed no hunt command"
    STATUS=0
    (cd "$1" && eval "$printed") > "$WORK/hunt.out" 2>&1 < /dev/null || STATUS=$?
}

# -----------------------------------------------------------------------------

COMMITS=24

demo --commits "$COMMITS" --flake-percent 0 --output-dir "$WORK/demo"
[[ "$STATUS" == 0 ]] || fail "the demo script exited with $STATUS"
BUG=$(info BUG_POSITION "$WORK/demo")
[[ -n "$BUG" ]] || fail "no bug position in the demo's metadata"
grep -qF "Expected result: position $BUG" "$WORK/demo.out" \
    || fail "the demo does not say to expect position $BUG"

run_printed_hunt "$WORK/demo"
[[ "$STATUS" == 0 ]] || fail "the printed hunt command exited with $STATUS"
grep -qF "Found culprit at position $BUG/$COMMITS" "$WORK/hunt.out" \
    || fail "the hunt did not find position $BUG of $COMMITS"
grep -qF "Description: feat: commit $BUG (BUG INTRODUCED)" "$WORK/hunt.out" \
    || fail "the hunt did not name the commit with the bug"

# A test that never flakes is one for a traditional bisect, and the demo
# says how to get it. That finds the same commit.
grep -qF -- "so --bisect works" "$WORK/demo.out" \
    || fail "the demo does not offer --bisect for a test that never flakes"
STATUS=0
(cd "$WORK/demo" && "$QQ" hunt run --bisect -r 'root()+..@-' ./test.sh) \
    > "$WORK/hunt.out" 2>&1 < /dev/null || STATUS=$?
[[ "$STATUS" == 0 ]] || fail "the hunt with --bisect exited with $STATUS"
grep -qF "Found culprit at position $BUG/$COMMITS" "$WORK/hunt.out" \
    || fail "the hunt with --bisect did not find position $BUG of $COMMITS"

# A demo repository from an earlier run is replaced.
demo --commits 10 --flake-percent 10 --output-dir "$WORK/demo"
[[ "$STATUS" == 0 ]] || fail "replacing a demo repository exited with $STATUS"
[[ "$(info NUM_COMMITS "$WORK/demo")" == 10 ]] || fail "the demo repository was not replaced"
grep -qxF -- "  qq hunt run -r 'root()+..@-' ./test.sh" "$WORK/demo.out" \
    || fail "the hunt command does not leave the rates to the hunt"
# The test flakes that often without being told to.
grep -qxF 'FLAKE_PERCENT="${FLAKE_PERCENT:-10}"' "$WORK/demo/test.sh" \
    || fail "a flake rate of 10% is not the default of the test"
grep -qF -- "-f 0.10 -m 0 saves a few more" "$WORK/demo.out" \
    || fail "a flake rate of 10% is not printed as 0.10"

# Anything else is not.
mkdir "$WORK/precious"
echo "do not delete" > "$WORK/precious/notes.txt"
demo --output-dir "$WORK/precious"
[[ "$STATUS" == 1 ]] || fail "writing over a directory that is no demo exited with $STATUS"
[[ "$(cat "$WORK/precious/notes.txt")" == "do not delete" ]] || fail "the directory was touched"
[[ ! -e "$WORK/precious/.jj" ]] || fail "a repository was made in a directory that is no demo"

# With no directory given, the script makes one of its own.
demo --commits 10 --flake-percent 0
[[ "$STATUS" == 0 ]] || fail "the demo script with no output directory exited with $STATUS"
MADE=$(sed -n 's/^  cd //p' "$WORK/demo.out")
[[ "$MADE" == "$TMPDIR"/hunt-demo-* && -d "$MADE/.jj" ]] || fail "no repository at '$MADE'"

# A bug that hides now and then takes the same command. The rates are
# offered next to it.
demo --commits 10 --flake-percent 5 --miss-percent 30 --output-dir "$WORK/demo"
[[ "$STATUS" == 0 ]] || fail "a demo with a miss rate exited with $STATUS"
grep -qxF -- "  qq hunt run -r 'root()+..@-' ./test.sh" "$WORK/demo.out" \
    || fail "the hunt command for a bug that hides does not leave the rates to the hunt"
grep -qF -- "with -f 0.05 -m 0.30" "$WORK/demo.out" \
    || fail "the demo does not give the rates of a bug that hides"
grep -qxF 'MISS_PERCENT="${MISS_PERCENT:-30}"' "$WORK/demo/test.sh" \
    || fail "a miss rate of 30% is not the default of the test"
grep -qxF 'FLAKE_PERCENT="${FLAKE_PERCENT:-5}"' "$WORK/demo/test.sh" \
    || fail "a flake rate of 5% is not the default of the test"
[[ "$(info MISS_PERCENT "$WORK/demo")" == 30 ]] || fail "the miss rate is not in the metadata"

# The test it makes hides the bug that often: always, at 100%, which the
# script itself would not accept.
BUG=$(info BUG_POSITION "$WORK/demo")
(
    cd "$WORK/demo"
    "$QQ" new --quiet "description(substring:'commit $BUG (BUG INTRODUCED)')"
    FLAKE_PERCENT=0 MISS_PERCENT=0 ./test.sh > /dev/null && fail "the test passed on the bug"
    FLAKE_PERCENT=0 MISS_PERCENT=100 ./test.sh > /dev/null || fail "the test failed with the bug hidden"
)

# A test that says nothing about the bug is rejected.
demo --flake-percent 60 --miss-percent 40 --output-dir "$WORK/never"
[[ "$STATUS" == 1 ]] || fail "rates that add up to 100% exited with $STATUS"
[[ ! -e "$WORK/never" ]] || fail "a rejected run left a directory behind"

# A test that always fails is no flaky test.
demo --flake-percent 100 --output-dir "$WORK/never"
[[ "$STATUS" == 1 ]] || fail "a flake rate of 100% exited with $STATUS"
[[ ! -e "$WORK/never" ]] || fail "a rejected run left a directory behind"

echo "the hunt demo works"
