#!/bin/bash
# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0
#
# Create a demo repository for testing qq hunt's flake-aware bisection.
#
# This script creates a git repository with:
#   - A configurable number of commits
#   - A bug introduced at a random position
#   - A test script with configurable flaky behavior
#
# Usage:
#   ./create-hunt-demo.sh [--commits N] [--flake-percent P] [--miss-percent P]
#                         [--output-dir DIR]
#
# The repository is built with jj, or with qq when there is no jj. Set JJ to
# use another one.

set -euo pipefail

# =============================================================================
# Configuration
# =============================================================================

NUM_COMMITS=100
FLAKE_PERCENT=10
MISS_PERCENT=0
OUTPUT_DIR=""
JJ="${JJ:-}"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
BOLD='\033[1m'
NC='\033[0m' # No Color

# =============================================================================
# Argument parsing
# =============================================================================

print_usage() {
    cat << EOF
Usage: $(basename "$0") [OPTIONS]

Create a demo repository for qq hunt flake-aware bisection.

Options:
    --commits N        Number of commits to generate (default: 100)
    --flake-percent P  Flake rate percentage 0-99 (default: 10)
    --miss-percent P   Miss rate percentage 0-99 (default: 0)
    --output-dir DIR   Output directory (default: a new one under ${TMPDIR:-/tmp})
    -h, --help         Show this help message

A demo repository from an earlier run at DIR is replaced. Any other non-empty
directory is an error.

Examples:
    $(basename "$0")                          # Use defaults
    $(basename "$0") --commits 50             # Shorter history
    $(basename "$0") --flake-percent 20       # More flakiness
    $(basename "$0") --miss-percent 50        # An intermittent bug
    $(basename "$0") --output-dir ~/demo      # Custom location
EOF
}

need_value() {
    if [[ $# -lt 2 ]]; then
        echo "Error: $1 needs a value"
        exit 1
    fi
}

while [[ $# -gt 0 ]]; do
    case $1 in
        --commits)
            need_value "$@"
            NUM_COMMITS="$2"
            shift 2
            ;;
        --flake-percent)
            need_value "$@"
            FLAKE_PERCENT="$2"
            shift 2
            ;;
        --miss-percent)
            need_value "$@"
            MISS_PERCENT="$2"
            shift 2
            ;;
        --output-dir)
            need_value "$@"
            OUTPUT_DIR="$2"
            shift 2
            ;;
        -h|--help)
            print_usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1"
            print_usage
            exit 1
            ;;
    esac
done

# Validate arguments. The 10# keeps a leading zero from making a number octal.
if ! [[ "$NUM_COMMITS" =~ ^[0-9]+$ ]] || [[ "$((10#$NUM_COMMITS))" -lt 10 ]]; then
    echo "Error: Need at least 10 commits for a meaningful demo"
    exit 1
fi
NUM_COMMITS=$((10#$NUM_COMMITS))

# qq hunt takes a flake rate below 1: a test that always fails says nothing.
if ! [[ "$FLAKE_PERCENT" =~ ^[0-9]+$ ]] || [[ "$((10#$FLAKE_PERCENT))" -gt 99 ]]; then
    echo "Error: Flake percent must be between 0 and 99"
    exit 1
fi
FLAKE_PERCENT=$((10#$FLAKE_PERCENT))

# The same goes for a test that always passes.
if ! [[ "$MISS_PERCENT" =~ ^[0-9]+$ ]] || [[ "$((10#$MISS_PERCENT))" -gt 99 ]]; then
    echo "Error: Miss percent must be between 0 and 99"
    exit 1
fi
MISS_PERCENT=$((10#$MISS_PERCENT))

# The test has to fail more often with the bug than without it.
if [[ $((FLAKE_PERCENT + MISS_PERCENT)) -ge 100 ]]; then
    echo "Error: Flake percent and miss percent must add up to less than 100"
    exit 1
fi

# Find a jj to build the repository with. qq has every jj command.
if [[ -z "$JJ" ]]; then
    if command -v jj &> /dev/null; then
        JJ=jj
    elif command -v qq &> /dev/null; then
        JJ=qq
    else
        echo "Error: neither jj nor qq is in PATH; set JJ to one of them"
        exit 1
    fi
elif ! command -v "$JJ" &> /dev/null; then
    echo "Error: JJ is set to '$JJ', which cannot be run"
    exit 1
fi

# Settle on the output directory. Only a directory this script made before,
# which its metadata file shows, is ever removed.
if [[ -z "$OUTPUT_DIR" ]]; then
    OUTPUT_DIR=$(mktemp -d "${TMPDIR:-/tmp}/hunt-demo-XXXXXX")
elif [[ -f "$OUTPUT_DIR/.hunt-demo-info" ]]; then
    REPLACE_OUTPUT_DIR=1
elif [[ -e "$OUTPUT_DIR" ]] && { [[ ! -d "$OUTPUT_DIR" ]] || [[ -n "$(ls -A "$OUTPUT_DIR")" ]]; }; then
    echo "Error: $OUTPUT_DIR exists and is not a demo repository from this script"
    echo "Remove it or pick another --output-dir."
    exit 1
fi

# =============================================================================
# Helper functions
# =============================================================================

log_info() {
    echo -e "${BLUE}==>${NC} $*"
}

log_success() {
    echo -e "${GREEN}==>${NC} $*"
}

log_warning() {
    echo -e "${YELLOW}==>${NC} $*"
}

# =============================================================================
# Main script
# =============================================================================

echo ""
echo -e "${BOLD}Creating hunt demo repository${NC}"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  Commits:     $NUM_COMMITS"
echo "  Flake rate:  ${FLAKE_PERCENT}%"
echo "  Miss rate:   ${MISS_PERCENT}%"
echo "  Location:    $OUTPUT_DIR"
echo ""

# Create output directory
if [[ -n "${REPLACE_OUTPUT_DIR:-}" ]]; then
    log_warning "Replacing the demo repository at $OUTPUT_DIR"
    rm -rf "$OUTPUT_DIR"
fi

mkdir -p "$OUTPUT_DIR"
cd "$OUTPUT_DIR"

# Initialize repository
log_info "Initializing jj repository..."
"$JJ" git init --quiet

# Calculate bug position (not too early, not too late)
MIN_BUG_POS=5
MAX_BUG_POS=$((NUM_COMMITS - 5))
BUG_POSITION=$(shuf -i "$MIN_BUG_POS"-"$MAX_BUG_POS" -n 1)

log_info "Bug will be introduced at commit ${BOLD}$BUG_POSITION${NC} of $NUM_COMMITS"
echo ""

# Create the test script (this stays constant across all commits). The rates
# asked for go in as its defaults, so that the hunt needs no settings of its
# own to get them.
sed -e "s/@FLAKE_PERCENT@/$FLAKE_PERCENT/" -e "s/@MISS_PERCENT@/$MISS_PERCENT/" > test.sh << 'TESTSCRIPT'
#!/bin/bash
# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0
#
# Test script for hunt demo - detects the bug, flakes, and can miss the bug
#
# Exit codes:
#   0   - PASS (test passed)
#   1   - FAIL (test failed - either real bug or flake)
#   125 - SKIP (untestable commit)
#   127 - ABORT (fatal error, stop bisection)

set -euo pipefail

# How often the test fails without the bug, and how often the bug stays
# hidden, in percent. These are the rates the repository was made with. Set
# the variables to try others.
FLAKE_PERCENT="${FLAKE_PERCENT:-@FLAKE_PERCENT@}"
MISS_PERCENT="${MISS_PERCENT:-@MISS_PERCENT@}"

# Bug check - if CONTAINS_BUG marker exists, fail, unless the bug hides this
# time. This simulates a bug that shows only on some runs (a race, say).
if grep -q 'CONTAINS_BUG' code.txt 2>/dev/null; then
    ROLL=$(shuf -i 1-100 -n 1)
    if [[ "$ROLL" -gt "$MISS_PERCENT" ]]; then
        echo "FAIL: Bug detected in code.txt"
        exit 1
    fi
    echo "PASS: Bug in code.txt did not show (roll=$ROLL <= threshold=$MISS_PERCENT)"
    exit 0
fi

# Flaky behavior - random failure even on good code
# This simulates real-world test flakiness (timing issues, resource exhaustion, etc.)
ROLL=$(shuf -i 1-100 -n 1)
if [[ "$ROLL" -le "$FLAKE_PERCENT" ]]; then
    echo "FAIL: Random flake (roll=$ROLL <= threshold=$FLAKE_PERCENT)"
    exit 1
fi

echo "PASS: All checks passed (roll=$ROLL > threshold=$FLAKE_PERCENT)"
exit 0
TESTSCRIPT
chmod +x test.sh

# Create initial code file
cat > code.txt << 'CODEFILE'
# Application Configuration
# =========================
# This file simulates application code that will have a bug introduced.

version = "1.0.0"
author = "Demo Author"
status = "stable"

# Feature flags
feature_alpha = true
feature_beta = false

# Performance settings
max_connections = 100
timeout_seconds = 30
CODEFILE

# Save metadata about this demo
cat > .hunt-demo-info << EOF
# Hunt Demo Repository Metadata
# Generated: $(date -Iseconds)
#
# This repository was created for demonstrating qq hunt's
# flake-aware bisection.
#
NUM_COMMITS=$NUM_COMMITS
BUG_POSITION=$BUG_POSITION
FLAKE_PERCENT=$FLAKE_PERCENT
MISS_PERCENT=$MISS_PERCENT
EOF

# Initial commit (suppress jj output for cleaner demo output)
"$JJ" commit -m 'init: initial commit with test framework' \
    --config=user.name=Demo --config=user.email=demo@example.com \
    > /dev/null 2>&1

# Generate commit history
log_info "Generating $NUM_COMMITS commits..."

for i in $(seq 1 "$NUM_COMMITS"); do
    # Add an innocuous change to simulate development activity
    echo "" >> code.txt
    echo "# Commit $i - development change $(date +%s%N | cut -c1-13)" >> code.txt

    if [[ "$i" -eq "$BUG_POSITION" ]]; then
        # Introduce the bug!
        echo "" >> code.txt
        echo "# WARNING: Bug introduced below" >> code.txt
        echo "CONTAINS_BUG = true" >> code.txt

        "$JJ" commit -m "feat: commit $i (BUG INTRODUCED)" \
            --config=user.name=Demo --config=user.email=demo@example.com \
            > /dev/null 2>&1
    else
        "$JJ" commit -m "feat: commit $i" \
            --config=user.name=Demo --config=user.email=demo@example.com \
            > /dev/null 2>&1
    fi

    # Progress indicator every 10 commits
    if [[ $((i % 10)) -eq 0 ]]; then
        echo -ne "\r  Progress: $i/$NUM_COMMITS commits..."
    fi
done

echo -e "\r  Progress: $NUM_COMMITS/$NUM_COMMITS commits... done!    "
echo ""

# Final summary
log_success "Demo repository created successfully!"
echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo -e "  ${BOLD}Bug location:${NC}  commit $BUG_POSITION of $NUM_COMMITS"
echo -e "  ${BOLD}Flake rate:${NC}    ${FLAKE_PERCENT}%"
echo -e "  ${BOLD}Miss rate:${NC}     ${MISS_PERCENT}%"
echo -e "  ${BOLD}Repository:${NC}    $OUTPUT_DIR"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""
echo -e "${GREEN}To find the bug with a flake-aware search:${NC}"
echo ""
echo "  cd $OUTPUT_DIR"

# Calculate the rates as decimals for qq hunt
printf -v FLAKE_DECIMAL '0.%02d' "$FLAKE_PERCENT"
printf -v MISS_DECIMAL '0.%02d' "$MISS_PERCENT"

# The range is the generated commits, so that a position in it is a commit
# number. It leaves out the initial commit, which the hunt tests as the
# revision the range starts from, and the empty working copy on top.
echo "  qq hunt run -r 'root()+..@-' ./test.sh"
echo ""
echo "The search uses Bayesian inference to find the culprit despite noisy"
echo "test results. Expected result: position $BUG_POSITION"
echo ""
# The hunt is told nothing, as someone with a real failure would start out.
# What the demo knows about its own test is offered as a way to save runs.
echo "With no options, it learns the flake rate and the miss rate from"
echo "the runs."
if [[ "$MISS_PERCENT" -gt 0 ]]; then
    echo "Passing the demo's rates with -f $FLAKE_DECIMAL -m $MISS_DECIMAL takes about half"
    echo "as many runs."
elif [[ "$FLAKE_PERCENT" -gt 0 ]]; then
    echo "The bug in this demo fails every run, so adding -m 0 takes about half"
    echo "as many runs. -f $FLAKE_DECIMAL -m 0 saves a few more."
else
    echo "This test never flakes and the bug fails every run, so --bisect works"
    echo "here and takes about half as many runs."
fi
echo ""

if [[ "$FLAKE_PERCENT" -gt 0 ]] || [[ "$MISS_PERCENT" -gt 0 ]]; then
    # A bisect halves the range with every run.
    BISECT_RUNS=0
    for ((left = NUM_COMMITS; left > 1; left = (left + 1) / 2)); do
        BISECT_RUNS=$((BISECT_RUNS + 1))
    done

    echo -e "${YELLOW}Why traditional bisect fails here:${NC}"
    echo "  A bisect of $NUM_COMMITS commits takes about $BISECT_RUNS runs."
    if [[ "$FLAKE_PERCENT" -gt 0 ]]; then
        echo "  A good commit fails ${FLAKE_PERCENT}% of the time. A traditional bisect treats one"
        echo "  such failure as proof of the bug and ends before the culprit."
    fi
    if [[ "$MISS_PERCENT" -gt 0 ]]; then
        echo "  A commit with the bug passes ${MISS_PERCENT}% of the time. A traditional bisect"
        echo "  treats one such pass as proof of no bug and ends after the culprit."
    fi
    echo ""
fi
