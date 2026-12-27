#!/bin/sh
# remote_bench.sh — Execute the 4-target x 11-architecture benchmark matrix on
# aarch64-darwin-5.lan (macOS host + Apple Virtualization.framework Lima VM).
#
# Copyright 2026 Moritz Angermann <moritz@zw3rk.com>, zw3rk pte. ltd.
# SPDX-License-Identifier: Apache-2.0

set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -r "$SCRIPT_DIR/remote_bench_common.sh" ]; then
    # shellcheck source=tools/remote_bench_common.sh
    . "$SCRIPT_DIR/remote_bench_common.sh"
elif [ -r "/Users/angerman/rt-bench/remote_bench_common.sh" ]; then
    . "/Users/angerman/rt-bench/remote_bench_common.sh"
else
    echo "ERROR: remote_bench_common.sh not found" >&2
    exit 1
fi

MODE="${1:---smoke}"
PHASE="${2:-all}"
B="/Users/angerman/rt-bench"
LIMACTL="/Users/angerman/.nix-profile/bin/limactl"

case "$PHASE" in
    all|baseline|darwin|darwin-interp|hl|linux|linux-interp|qemu) ;;
    *)
        echo "ERROR: Invalid PHASE '$PHASE' (expected all|baseline|darwin|darwin-interp|hl|linux|linux-interp|qemu)" >&2
        exit 2
        ;;
esac
REMOTE_BENCH_COUNT=0

run_darwin_engine() {
    arch="$1"
    rt="$2"
    eng="$3"
    guest="$B/bench/bench-$arch"
    bin="$B/rt-darwin/${rt}-darwin"
    rt_run_bounded_translator "$REMOTE_BENCH_TIMEOUT" "$rt" "$eng" "$bin" "$guest" "$MODE"
}

run_hl_engine() {
    arch="$1"
    rt="$2"
    eng="$3"
    guest="$B/bench/bench-$arch"
    lrt="$B/rt-linux/$rt"
    rt_run_bounded_hl "$REMOTE_BENCH_TIMEOUT" "$B/hl" "$rt" "$eng" "$lrt" "$guest" "$MODE"
}

if [ "$PHASE" = "all" ] || [ "$PHASE" = "baseline" ]; then
    out=$(run_bounded "$REMOTE_BENCH_TIMEOUT" "$B/bench/bench-darwin-arm64" "$MODE")
    parse_and_print "native-darwin" "arm64" "native" "$out" "$MODE"
    REMOTE_BENCH_COUNT=$((REMOTE_BENCH_COUNT + 1))
    out=$(run_bounded "$REMOTE_BENCH_TIMEOUT" "$LIMACTL" shell --workdir /tmp/rt-bench bench /tmp/rt-bench/bench/bench-aarch64 "$MODE")
    parse_and_print "native-linux" "aarch64" "native" "$out" "$MODE"
    REMOTE_BENCH_COUNT=$((REMOTE_BENCH_COUNT + 1))
fi

if [ "$PHASE" = "all" ] || [ "$PHASE" = "darwin" ]; then
    for item in $ARCH_LIST; do
        arch=${item%%:*}
        rest=${item#*:}
        rt=${rest%%:*}
        out=$(run_darwin_engine "$arch" "$rt" "dbt")
        parse_and_print "darwin" "$arch" "dbt" "$out" "$MODE"
        REMOTE_BENCH_COUNT=$((REMOTE_BENCH_COUNT + 1))
    done
fi

if [ "$PHASE" = "all" ] || [ "$PHASE" = "darwin-interp" ]; then
    for item in $ARCH_LIST; do
        arch=${item%%:*}
        rest=${item#*:}
        rt=${rest%%:*}
        out=$(run_darwin_engine "$arch" "$rt" "interp")
        parse_and_print "darwin" "$arch" "interp" "$out" "$MODE"
        REMOTE_BENCH_COUNT=$((REMOTE_BENCH_COUNT + 1))
    done
fi

if [ "$PHASE" = "all" ] || [ "$PHASE" = "hl" ]; then
    for item in $ARCH_LIST; do
        arch=${item%%:*}
        rest=${item#*:}
        rt=${rest%%:*}
        out=$(run_hl_engine "$arch" "$rt" "dbt")
        parse_and_print "hl" "$arch" "dbt" "$out" "$MODE"
        REMOTE_BENCH_COUNT=$((REMOTE_BENCH_COUNT + 1))
    done
fi

if [ "$PHASE" = "all" ] || [ "$PHASE" = "linux" ]; then
    run_bounded "$REMOTE_LIMA_TIMEOUT" "$LIMACTL" shell --workdir /tmp/rt-bench bench sh /tmp/rt-bench/remote_linux_inner.sh "$MODE" "dbt"
    REMOTE_BENCH_COUNT=$((REMOTE_BENCH_COUNT + 1))
fi

if [ "$PHASE" = "all" ] || [ "$PHASE" = "linux-interp" ]; then
    run_bounded "$REMOTE_LIMA_TIMEOUT" "$LIMACTL" shell --workdir /tmp/rt-bench bench sh /tmp/rt-bench/remote_linux_inner.sh "$MODE" "interp"
    REMOTE_BENCH_COUNT=$((REMOTE_BENCH_COUNT + 1))
fi

if [ "$PHASE" = "all" ] || [ "$PHASE" = "qemu" ]; then
    run_bounded "$REMOTE_LIMA_TIMEOUT" "$LIMACTL" shell --workdir /tmp/rt-bench bench sh /tmp/rt-bench/remote_linux_inner.sh "$MODE" "qemu"
    REMOTE_BENCH_COUNT=$((REMOTE_BENCH_COUNT + 1))
fi

if [ "$REMOTE_BENCH_COUNT" -eq 0 ]; then
    echo "ERROR: no benchmarks executed for PHASE='$PHASE'" >&2
    exit 1
fi
