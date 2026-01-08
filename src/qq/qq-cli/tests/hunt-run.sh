#!/usr/bin/env bash
# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0
#
# End-to-end test of `qq hunt run`. Builds small repositories with a known
# culprit and hunts in them, checking what the hunt reports and that it
# leaves the repository as it found it.
#
# Usage: hunt-run.sh <path to qq>

set -euo pipefail

QQ=$(realpath "$1")
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# Nothing from the machine's own jj setup, and nothing left in its /tmp.
export HOME="$WORK/home" JJ_CONFIG="$WORK/config.toml" TMPDIR="$WORK/tmp"
mkdir -p "$HOME" "$TMPDIR"
cat > "$JJ_CONFIG" <<'EOF'
[user]
name = "Hunt Test"
email = "hunt@example.com"
EOF

COMMITS=12
BUG=7

# -----------------------------------------------------------------------------
# Helpers

fail() {
    echo "FAILED: $CASE: $*" >&2
    if [[ -f "$WORK/out" ]]; then
        echo "--- output of the last hunt ---" >&2
        cat "$WORK/out" >&2
    fi
    exit 1
}

# Runs `qq hunt run --no-tui` with the given arguments in the current
# repository. Output goes to $WORK/out and the exit status to $STATUS.
hunt() {
    STATUS=0
    "$QQ" hunt run --no-tui "$@" > "$WORK/out" 2>&1 < /dev/null || STATUS=$?
}

expect_status() {
    [[ "$STATUS" == "$1" ]] || fail "exit status $STATUS, expected $1"
}

expect_output() {
    grep -qF -- "$1" "$WORK/out" || fail "no '$1' in the output"
}

expect_no_output() {
    ! grep -qF -- "$1" "$WORK/out" || fail "unexpected '$1' in the output"
}

# The same for an extended regular expression.
expect_match() {
    grep -qE -- "$1" "$WORK/out" || fail "nothing like '$1' in the output"
}

# Everything a hunt must put back: the working-copy commit, the visible
# heads, the bookmarks, and the files.
state() {
    "$QQ" log --no-graph -r '@' -T '"@ " ++ commit_id ++ " " ++ change_id ++ "\n"'
    "$QQ" log --no-graph -r 'heads(all())' -T '"head " ++ commit_id ++ "\n"' | sort
    "$QQ" bookmark list
    find . -path ./.jj -prune -o -path ./.git -prune -o -type f -print | sort | xargs sha256sum
}

expect_state() {
    local now
    now=$(state)
    [[ "$now" == "$1" ]] || fail "the repository changed:
--- before ---
$1
--- after ---
$now"
}

# A repository with $COMMITS revisions after an initial one, the bug going
# in at number $BUG.
make_repo() {
    mkdir -p "$1"
    cd "$1"
    "$QQ" git init --quiet .
    cat > test.sh <<'EOF'
#!/usr/bin/env bash
! grep -q CONTAINS_BUG code.txt
EOF
    chmod +x test.sh
    echo "version 0" > code.txt
    "$QQ" commit --quiet -m "init"
    for i in $(seq 1 "$COMMITS"); do
        echo "change $i" >> code.txt
        if [[ "$i" == "$BUG" ]]; then
            echo "CONTAINS_BUG" >> code.txt
        fi
        "$QQ" commit --quiet -m "commit $i"
    done
}

# Commands that wrap the repository's own test.

cat > "$WORK/skip-at.sh" <<'EOF'
#!/usr/bin/env bash
# The revisions at the positions in $SKIP_AT cannot be tested.
for position in $SKIP_AT; do
    [[ "$JJ_HUNT_POSITION" != "$position" ]] || exit 125
done
exec ./test.sh
EOF

cat > "$WORK/flaky.sh" <<'EOF'
#!/usr/bin/env bash
# Fails the first time it runs on a revision, whatever the revision holds.
if [[ ! -e "$FLAKY_STATE/$JJ_HUNT_TARGET" ]]; then
    touch "$FLAKY_STATE/$JJ_HUNT_TARGET"
    exit 1
fi
exec ./test.sh
EOF

cat > "$WORK/intermittent.sh" <<'EOF'
#!/usr/bin/env bash
# A bug that shows on every second run: the first run on a revision passes
# whatever the revision holds, the next one tells the truth, and so on.
runs="$RUNS_STATE/$JJ_HUNT_TARGET"
echo run >> "$runs"
if (( $(wc -l < "$runs") % 2 == 1 )); then
    exit 0
fi
exec ./test.sh
EOF

cat > "$WORK/every-third.sh" <<'EOF'
#!/usr/bin/env bash
# Fails on about a third of its runs, whatever the revision holds. Which
# runs is fixed, and has no period for the order of the search to fall in
# step with.
echo run >> "$RUNS_STATE/all"
run=$(wc -l < "$RUNS_STATE/all")
(( $(echo "$run" | cksum | cut -d ' ' -f 1) % 3 != 0 ))
EOF

cat > "$WORK/writes.sh" <<'EOF'
#!/usr/bin/env bash
# Leaves a file behind, and changes one the repository tracks.
echo "built $JJ_HUNT_TARGET" > build-output.log
echo "touched" >> code.txt
! grep -q CONTAINS_BUG code.txt
EOF

cat > "$WORK/bookmarks.sh" <<'EOF'
#!/usr/bin/env bash
# Changes the repository while the hunt is running, the way a fetch or
# another workspace would.
"$JJ_EXECUTABLE_PATH" bookmark create "seen-$JJ_HUNT_POSITION" -r 'root()+' \
    --ignore-working-copy --quiet
exec ./test.sh
EOF

cat > "$WORK/describes.sh" <<'EOF'
#!/usr/bin/env bash
# Rewrites the commit the hunt started on, the way an edit from another
# workspace would.
"$JJ_EXECUTABLE_PATH" describe -r "$START_CHANGE" -m "described during the hunt" \
    --ignore-working-copy --quiet
exec ./test.sh
EOF

cat > "$WORK/abort.sh" <<'EOF'
#!/usr/bin/env bash
exit 127
EOF

cat > "$WORK/abort-later.sh" <<'EOF'
#!/usr/bin/env bash
# Gives up on the third run.
echo run >> "$RUNS_STATE/all"
if (( $(wc -l < "$RUNS_STATE/all") >= 3 )); then
    exit 127
fi
exec ./test.sh
EOF

chmod +x "$WORK"/*.sh

# The revisions after the initial one, which is the base the hunt checks.
RANGE='root()+..@-'
FOUND="Found culprit at position $BUG/$COMMITS"

make_repo "$WORK/repo"
BEFORE=$(state)

# -----------------------------------------------------------------------------

CASE="finds the culprit"
hunt -r "$RANGE" --bisect ./test.sh
expect_status 0
expect_output "$FOUND (100.0% confidence)"
expect_output "Description: commit $BUG"
# Every run with the culprit failed, and none without it.
expect_match 'Evidence: failed ([0-9]+) of \1 runs with it, 0 of [0-9]+ runs without it'
expect_output "Working copy restored"
expect_state "$BEFORE"

CASE="falls back to plain output without a terminal"
STATUS=0
"$QQ" hunt run -r "$RANGE" --bisect ./test.sh > "$WORK/out" 2>&1 < /dev/null || STATUS=$?
expect_status 0
expect_output "$FOUND"
expect_state "$BEFORE"

CASE="numbers revisions from the oldest one in the range"
# Without a base to test, positions still start at 1, here at the initial
# revision; the empty working-copy commit is the last one.
hunt -r 'root()..@' --bisect ./test.sh
expect_status 0
expect_output "Found culprit at position $((BUG + 1))/$((COMMITS + 2))"
expect_output "Description: commit $BUG"
expect_state "$BEFORE"

CASE="finds the culprit when every first run fails"
export FLAKY_STATE="$WORK/flaky-state"
mkdir "$FLAKY_STATE"
hunt -r "$RANGE" -f 0.3 -m 0 "$WORK/flaky.sh"
expect_status 0
expect_output "$FOUND"
expect_state "$BEFORE"

CASE="learns the flake rate of a bug that always shows"
rm -r "$FLAKY_STATE"
mkdir "$FLAKY_STATE"
hunt -r "$RANGE" -m 0 "$WORK/flaky.sh"
expect_status 0
expect_output "flake_rate=learned, miss_rate=0"
expect_output "$FOUND"
# Without the culprit the test failed too, on the first run of a revision.
expect_match 'Evidence: failed ([0-9]+) of \1 runs with it, [1-9][0-9]* of [0-9]+ runs without it'
expect_state "$BEFORE"

CASE="sees through a failure that was a flake, told that the bug always shows"
# Nothing in this range has the bug, and the first run on each of its
# revisions fails all the same.
rm -r "$FLAKY_STATE"
mkdir "$FLAKY_STATE"
hunt -r "root()+..description(substring:'commit $((BUG - 1))')" -m 0 "$WORK/flaky.sh"
expect_status 0
expect_output "No culprit found"
expect_output "The original failure was likely a flake."
expect_no_output "Found culprit"
expect_state "$BEFORE"

CASE="sees through a failure that was a flake, told nothing"
rm -r "$FLAKY_STATE"
mkdir "$FLAKY_STATE"
hunt -r "root()+..description(substring:'commit $((BUG - 1))')" "$WORK/flaky.sh"
expect_status 0
expect_output "flake_rate=learned, miss_rate=learned"
expect_output "No revision in the range changes the failure rate by 20 points or more."
expect_no_output "Found culprit"
expect_state "$BEFORE"

CASE="finds the culprit, told nothing"
hunt -r "$RANGE" ./test.sh
expect_status 0
expect_output "$FOUND"
expect_output "Description: commit $BUG"
expect_match 'Evidence: failed ([0-9]+) of \1 runs with it, 0 of [0-9]+ runs without it'
expect_state "$BEFORE"

CASE="ends by itself when the test passes everywhere"
hunt -r "root()+..description(substring:'commit $((BUG - 1))')" ./test.sh
expect_status 0
expect_output "No culprit found"
expect_match 'Evidence: failed 0 of [0-9]+ runs'
expect_output "A bug that changes the failure rate by less than 20 points may still be in the range."
expect_output "threshold=0.99, min_change=0.2)"
expect_state "$BEFORE"
DEFAULT_RUNS=$(sed -n 's/^Search complete after \([0-9]*\) iterations.$/\1/p' "$WORK/out")

CASE="gives up sooner when told to look for a larger change"
hunt -r "root()+..description(substring:'commit $((BUG - 1))')" --min-change 0.5 ./test.sh
expect_status 0
expect_output "min_change=0.5)"
expect_output "No revision in the range changes the failure rate by 50 points or more."
RUNS=$(sed -n 's/^Search complete after \([0-9]*\) iterations.$/\1/p' "$WORK/out")
(( RUNS < DEFAULT_RUNS )) || fail "took $RUNS runs, against $DEFAULT_RUNS with the default"
expect_state "$BEFORE"

CASE="looks longer when told to look for a smaller change"
hunt -r "root()+..description(substring:'commit $((BUG - 1))')" --min-change 0.125 ./test.sh
expect_status 0
expect_output "No revision in the range changes the failure rate by 12.5 points or more."
RUNS=$(sed -n 's/^Search complete after \([0-9]*\) iterations.$/\1/p' "$WORK/out")
(( RUNS > DEFAULT_RUNS )) || fail "took $RUNS runs, against $DEFAULT_RUNS with the default"
expect_state "$BEFORE"

CASE="does not give up by itself with a min change of nothing"
hunt -r "root()+..description(substring:'commit $((BUG - 1))')" --min-change 0 \
    --max-runs "$((DEFAULT_RUNS + 10))" ./test.sh
expect_status 1
expect_output "Search stopped at the limit of $((DEFAULT_RUNS + 10)) runs"
expect_no_output "min_change"
expect_no_output "Probability that no revision changes"
expect_no_output "No culprit found"
expect_state "$BEFORE"

CASE="ends by itself when the test fails as often everywhere"
export RUNS_STATE="$WORK/everywhere-state"
mkdir "$RUNS_STATE"
hunt -r "root()+..description(substring:'commit $((BUG - 1))')" "$WORK/every-third.sh"
expect_status 0
expect_output "No culprit found"
expect_output "If those failures come from a bug, it is older than the range."
expect_no_output "Found culprit"
expect_state "$BEFORE"

CASE="takes a pass at its word when told to"
# Every first run passes, so a search that takes a pass as proof clears each
# revision it looks at, the one with the bug included.
export RUNS_STATE="$WORK/runs-state"
mkdir "$RUNS_STATE"
hunt -r "$RANGE" --bisect "$WORK/intermittent.sh"
expect_status 0
expect_output "No culprit found"
expect_output 'This assumes the bug fails every run. For an intermittent bug, rerun without `--bisect`.'
expect_no_output "Found culprit"
expect_state "$BEFORE"

CASE="finds a bug that shows only on some runs, given a miss rate"
rm -r "$RUNS_STATE"
mkdir "$RUNS_STATE"
hunt -r "$RANGE" -f 0 -m 0.5 "$WORK/intermittent.sh"
expect_status 0
expect_output "$FOUND"
expect_output "Description: commit $BUG"
expect_state "$BEFORE"

CASE="finds a bug that shows only on some runs, told nothing"
rm -r "$RUNS_STATE"
mkdir "$RUNS_STATE"
hunt -r "$RANGE" "$WORK/intermittent.sh"
expect_status 0
expect_output "flake_rate=learned, miss_rate=learned"
expect_output "$FOUND"
expect_output "Description: commit $BUG"
expect_state "$BEFORE"

CASE="learns the miss rate next to a flake rate that is given"
rm -r "$RUNS_STATE"
mkdir "$RUNS_STATE"
hunt -r "$RANGE" -f 0 "$WORK/intermittent.sh"
expect_status 0
expect_output "flake_rate=0, miss_rate=learned"
expect_output "$FOUND"
expect_state "$BEFORE"

CASE="stops at the run limit and says where it stood"
rm -r "$RUNS_STATE"
mkdir "$RUNS_STATE"
hunt -r "$RANGE" --max-runs 4 "$WORK/intermittent.sh"
expect_status 1
expect_output "Search stopped after 4 iterations without a result. Most likely answers so far:"
expect_output "Search stopped at the limit of 4 runs"
expect_match 'Probability that no revision changes the failure rate by 20 points or more: [0-9.]+%'
expect_no_output "#5"
expect_state "$BEFORE"

CASE="takes a verdict that comes with the last run it is allowed"
hunt -r "$RANGE" --bisect ./test.sh
expect_status 0
RUNS=$(sed -n 's/^Search complete after \([0-9]*\) iterations.$/\1/p' "$WORK/out")
hunt -r "$RANGE" --bisect --max-runs "$RUNS" ./test.sh
expect_status 0
expect_output "$FOUND"
hunt -r "$RANGE" --bisect --max-runs "$((RUNS - 1))" ./test.sh
expect_status 1
expect_output "Search stopped at the limit of $((RUNS - 1)) runs"
expect_state "$BEFORE"

CASE="runs the command in the workspace, not where it was started"
(
    cd "$WORK"
    hunt -R "$WORK/repo" -r "$RANGE" --bisect ./test.sh
    expect_status 0
    expect_output "$FOUND"
)
expect_state "$BEFORE"

CASE="keeps uncommitted changes"
echo "work in progress" >> code.txt
echo "not tracked yet" > notes.txt
DIRTY=$(state)
hunt -r "$RANGE" --bisect ./test.sh
expect_status 0
expect_output "$FOUND"
expect_state "$DIRTY"

CASE="goes back to the commit it started on as rewritten meanwhile"
# With changes in it, the commit stays visible during the hunt.
START_CHANGE=$("$QQ" log --no-graph -r '@' -T 'change_id')
export START_CHANGE
hunt -r "$RANGE" --bisect "$WORK/describes.sh"
expect_status 0
expect_output "$FOUND"
NOW=$("$QQ" log --no-graph -r '@' -T 'change_id ++ " " ++ description.first_line()')
[[ "$NOW" == "$START_CHANGE described during the hunt" ]] || fail "the working copy is at '$NOW'"
[[ "$(tail -n 1 code.txt)" == "work in progress" ]] || fail "the uncommitted change is gone"
[[ "$("$QQ" log --no-graph -r 'heads(all())' -T '"x"')" == "x" ]] || fail "more than one head"

# Taking the changes out again rewrites the working-copy commit.
"$QQ" restore --quiet
"$QQ" describe --quiet -m ''
BEFORE=$(state)

CASE="names both revisions when the one before the culprit is skipped"
SKIP_AT="$((BUG - 1))" hunt -r "$RANGE" --bisect "$WORK/skip-at.sh"
expect_status 0
expect_output "The culprit is one of these revisions (100.0% combined confidence)"
expect_output "commit $((BUG - 1))  (50.0%, skipped)"
expect_output "commit $BUG  (50.0%)"
expect_no_output "Found culprit"
expect_state "$BEFORE"

CASE="does not count a skipped revision as a failure"
# Far from the culprit, a skip changes nothing about the answer.
SKIP_AT="2 3 10" hunt -r "$RANGE" --bisect "$WORK/skip-at.sh"
expect_status 0
expect_output "$FOUND"
expect_state "$BEFORE"

CASE="gives up when every revision is skipped"
SKIP_AT="$(seq 0 "$COMMITS" | tr '\n' ' ')" hunt -r "$RANGE" "$WORK/skip-at.sh"
expect_status 1
expect_output "skipped every revision"
expect_state "$BEFORE"

CASE="reports a test that fails before the range"
hunt -r "description(substring:'commit $((BUG + 1))')..@-" --bisect ./test.sh
expect_status 1
expect_output "The test already fails before the range"
expect_output "The culprit is older than the range"
expect_no_output "Found culprit"
expect_state "$BEFORE"

CASE="leaves nothing of what the command writes"
hunt -r "$RANGE" --bisect "$WORK/writes.sh"
expect_status 0
expect_output "$FOUND"
expect_state "$BEFORE"

CASE="restores the working copy when the command cannot be started"
hunt -r "$RANGE" ./no-such-test.sh
expect_status 1
expect_output "Failed to run evaluation command './no-such-test.sh'"
expect_output "Working copy restored"
expect_state "$BEFORE"

CASE="restores the working copy when the command aborts the hunt"
hunt -r "$RANGE" "$WORK/abort.sh"
expect_status 1
expect_output "Search aborted by command (exit code 127)"
expect_state "$BEFORE"

CASE="says where it stood when the command aborts it later"
export RUNS_STATE="$WORK/abort-state"
mkdir "$RUNS_STATE"
hunt -r "$RANGE" "$WORK/abort-later.sh"
expect_status 1
expect_output "Search stopped after 2 iterations without a result. Most likely answers so far:"
expect_match '^ +[0-9]+/[0-9]+  .* commit [0-9]+  \([0-9.]+%\)$'
expect_output "Search aborted by command (exit code 127)"
expect_state "$BEFORE"

CASE="rejects a flake rate of one"
hunt -r "$RANGE" -f 1 ./test.sh
expect_status 1
expect_output "Flake rate must be at least 0.0 and below 1.0"
expect_state "$BEFORE"

CASE="rejects a threshold the first look already meets"
hunt -r "$RANGE" -t 0 ./test.sh
expect_status 1
expect_output "Threshold must be above 0.5"
expect_state "$BEFORE"

CASE="rejects certainty from a flaky test"
hunt -r "$RANGE" -t 1 -f 0.1 ./test.sh
expect_status 1
expect_output "A threshold of 1.0 requires a flake rate and a miss rate of 0.0"
expect_state "$BEFORE"

CASE="rejects certainty about a bug that hides"
hunt -r "$RANGE" -t 1 -f 0 -m 0.2 ./test.sh
expect_status 1
expect_output "A threshold of 1.0 requires a flake rate and a miss rate of 0.0"
expect_state "$BEFORE"

CASE="rejects certainty with a flake rate still to learn"
hunt -r "$RANGE" -t 1 ./test.sh
expect_status 1
expect_output "A threshold of 1.0 requires a flake rate and a miss rate of 0.0"
expect_state "$BEFORE"

CASE="asks for a flake rate to go with a miss rate"
hunt -r "$RANGE" -m 0.5 ./test.sh
expect_status 1
expect_output "A nonzero miss rate cannot be combined with a learned flake rate"
expect_output "omit both rates to learn them"
expect_state "$BEFORE"

CASE="rejects a rate that is neither a number nor learn"
hunt -r "$RANGE" -m sometimes ./test.sh
expect_status 2
expect_output 'expected a number such as 0.1, or `learn`'
expect_state "$BEFORE"

CASE="rejects certainty with a miss rate still to learn"
hunt -r "$RANGE" -t 1 -f 0 ./test.sh
expect_status 1
expect_output "A threshold of 1.0 requires a flake rate and a miss rate of 0.0"
expect_state "$BEFORE"

CASE="rejects rates next to --bisect"
hunt -r "$RANGE" --bisect -m 0.2 ./test.sh
expect_status 2
expect_output "cannot be used with"
expect_state "$BEFORE"

CASE="says what is missing when there is no terminal to ask in"
hunt ./test.sh
expect_status 2
expect_output 'Missing `--range`'
expect_output "a form asks for missing arguments"
expect_state "$BEFORE"
hunt -r "$RANGE"
expect_status 2
expect_output "Missing the command to run"
expect_state "$BEFORE"
hunt
expect_status 2
expect_output 'Missing `--range` and the command to run'
expect_state "$BEFORE"

CASE="rejects a min change next to --bisect"
hunt -r "$RANGE" --bisect --min-change 0.3 ./test.sh
expect_status 2
expect_output "cannot be used with"
expect_state "$BEFORE"

CASE="rejects a min change next to a miss rate that is given"
hunt -r "$RANGE" -m 0 --min-change 0.3 ./test.sh
expect_status 1
expect_output 'requires a learned miss rate'
expect_state "$BEFORE"

CASE="rejects a min change of one"
hunt -r "$RANGE" --min-change 1 ./test.sh
expect_status 1
expect_output "Min change must be at least 0.0 and below 1.0"
expect_state "$BEFORE"

CASE="rejects a miss rate of one"
hunt -r "$RANGE" -m 1 ./test.sh
expect_status 1
expect_output "Miss rate must be at least 0.0 and below 1.0"
expect_state "$BEFORE"

CASE="rejects rates that leave a failure meaning nothing"
hunt -r "$RANGE" -f 0.5 -m 0.5 ./test.sh
expect_status 1
expect_output "must add up to less than 1.0"
expect_state "$BEFORE"

CASE="--no-restore says how to get back"
hunt --no-restore -r "$RANGE" --bisect ./test.sh
expect_status 0
expect_output "$FOUND"
expect_output "The working copy is left at the last revision tested"
GO_BACK=$(grep -o 'qq edit [0-9a-f]*' "$WORK/out") || fail "no command to go back"
"$QQ" ${GO_BACK#qq } --quiet
expect_state "$BEFORE"

CASE="keeps what else happened in the repository meanwhile"
hunt -r "$RANGE" --bisect "$WORK/bookmarks.sh"
expect_status 0
expect_output "$FOUND"
"$QQ" bookmark list > "$WORK/bookmarks"
grep -q '^seen-' "$WORK/bookmarks" || fail "the bookmarks made during the hunt are gone"
"$QQ" bookmark forget --quiet 'glob:seen-*'
expect_state "$BEFORE"

# -----------------------------------------------------------------------------
# A range that is not a line.
#
#   init - a1 - a2 - a3 - merge - m1 - m2
#       \                /
#        b1 - b2 - b3 --
#
# Each side changes a file of its own, so that the merge is clean.

# Makes that history in the directory $1, with the bug going in at the
# revision named $2.
make_merged() {
    mkdir -p "$1"
    cd "$1"
    "$QQ" git init --quiet .
    cat > test.sh <<'EOF'
#!/usr/bin/env bash
! grep -q CONTAINS_BUG a.txt b.txt m.txt
EOF
    chmod +x test.sh
    touch a.txt b.txt m.txt
    "$QQ" commit --quiet -m "init"
    local name
    for name in a1 a2 a3; do
        add_revision "$name" a.txt "$2"
    done
    "$QQ" new --quiet 'description(substring:"init")'
    for name in b1 b2 b3; do
        add_revision "$name" b.txt "$2"
    done
    "$QQ" new --quiet 'description(substring:"a3")' 'description(substring:"b3")'
    for name in merge m1 m2; do
        add_revision "$name" m.txt "$2"
    done
}

# Commits a change to the file $2 as the revision $1, with the bug in it if
# that is the revision named $3.
add_revision() {
    echo "$1" >> "$2"
    if [[ "$1" == "$3" ]]; then
        echo "CONTAINS_BUG" >> "$2"
    fi
    "$QQ" commit --quiet -m "$1"
}

make_merged "$WORK/side" b2
SIDE=$(state)

CASE="finds the culprit on a side branch"
hunt -r 'root()+..@-' --bisect ./test.sh
expect_status 0
expect_output "Found culprit at position"
expect_output "Description: b2"
expect_state "$SIDE"

CASE="finds it in a range with more than one way in"
# From a2 on, the range starts from a2 and, for the side branch, from init.
hunt -r 'description(substring:"a2")..@-' --bisect ./test.sh
expect_status 0
expect_output "Starting flake-aware search with 7 suspects"
expect_output "Description: b2"
expect_state "$SIDE"

CASE="reports a test that fails on one of the ways in"
# What is not in b3 starts from init, where the test passes, and joins b3,
# where it fails already.
hunt -r 'description(substring:"b3")..@-' --bisect ./test.sh
expect_status 1
expect_output "The test already fails before the range"
expect_output "The culprit is older than the range"
expect_no_output "Found culprit"
expect_state "$SIDE"

CASE="finds a merge that is the culprit"
make_merged "$WORK/merge" merge
MERGE=$(state)
hunt -r 'root()+..@-' --bisect ./test.sh
expect_status 0
expect_output "Description: merge"
expect_state "$MERGE"

# -----------------------------------------------------------------------------
# Build products that some revisions ignore and others have checked in. Left
# behind by a run on a revision that ignores one, it is in the way when a
# revision that has it is checked out.
#
# Which revisions a hunt runs on, and in what order, is up to the search. So
# that every order has such a pair of runs, the commits from 5 on take turns:
# one has dist/a.js checked in and ignores dist/b.js, the next the other way
# round. The bug goes in at 6, and no hunt names it without a run on 5 and a
# run on 6. Commits 1 to 4 ignore all of dist/.

CASE="warns when files from an earlier run are in the way"
mkdir "$WORK/generated"
cd "$WORK/generated"
"$QQ" git init --quiet .
cp "$WORK/repo/test.sh" .
echo "version 0" > code.txt
echo "dist/" > .gitignore
"$QQ" commit --quiet -m "init"
for i in 1 2 3 4 5 6 7 8; do
    echo "change $i" >> code.txt
    if (( i >= 5 )); then
        if (( i % 2 == 1 )); then
            mine=a theirs=b
        else
            mine=b theirs=a
        fi
        mkdir -p dist
        rm -f "dist/$theirs.js"
        echo "dist/$theirs.js" > .gitignore
        echo "checked in at $i" > "dist/$mine.js"
    fi
    if [[ "$i" == 6 ]]; then
        echo "CONTAINS_BUG" >> code.txt
    fi
    "$QQ" commit --quiet -m "commit $i"
done
cat > "$WORK/generates.sh" <<'SCRIPT'
#!/usr/bin/env bash
# What a build would do: write its products, checked in or not.
mkdir -p dist
echo "generated at $JJ_HUNT_POSITION" > dist/a.js
echo "generated at $JJ_HUNT_POSITION" > dist/b.js
exec ./test.sh
SCRIPT
chmod +x "$WORK/generates.sh"
hunt -r 'root()+..@-' --bisect "$WORK/generates.sh"
expect_status 0
expect_output "Found culprit at position 6/8"
expect_output "does not match that revision"
expect_output "the working copy did not match the revision under test"

CASE="warns when the working copy does not come back clean"
# What the last hunt left on disk depends on where its last run was. Start
# from the working copy as it was committed.
rm -rf dist
"$QQ" restore --quiet
# Every revision in this range ignores dist/, so the last run leaves a file
# where the working copy the hunt returns to has one checked in.
hunt -r 'root()+..description(substring:"commit 4")' --bisect "$WORK/generates.sh"
expect_status 0
expect_output "No culprit found"
expect_output "They now show up as changes."
"$QQ" diff --summary > "$WORK/diff"
grep -qx 'M dist/b.js' "$WORK/diff" || fail "expected the leftover file as a change"

echo "all hunt run cases passed"
