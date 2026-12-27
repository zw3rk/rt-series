#!/bin/sh
# tools/build_uniform_guests.sh — Wave C2-1: cross-compile shared torture guests.
#
# Builds tests/p3_torture.c (-lm) and tests/tcg/smoke_tcg.c (-lm) into
#   _build/uniform/<abi>/{p3_torture,smoke_tcg}
# for all 16 guest ABIs (11 translators):
#   armhf, armel (a32rt), i686 (i686rt), mipsel, mips (mips32rt),
#   ppc32 (ppc32rt), sparc32 (sparc32rt), riscv64, riscv32 (rvrt),
#   loongarch64 (loongarch64rt), ppc64le, ppc64 (ppc64rt),
#   mips64el, mips64eb (mips64rt), sparc64 (sparc64rt), s390x (s390xrt).
#
# Every ABI builds inside one bounded Docker run:
#   timeout --kill-after=30s 180s docker run --rm --name ... --cidfile ...
#
# Already-built guests are skipped unless FORCE=1, FORCE_REBUILD=1, or a source
# file is newer than the binary. Leftover containers fail the gate.
#
# Copyright 2026 Moritz Angermann <moritz@zw3rk.com>, zw3rk pte. ltd.
# SPDX-License-Identifier: Apache-2.0

set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_DIR="$ROOT_DIR/_build/uniform"
P3_SRC="$ROOT_DIR/tests/p3_torture.c"
TCG_SRC="$ROOT_DIR/tests/tcg/smoke_tcg.c"
P3_LLSC_H="$ROOT_DIR/tests/p3_llsc.h"
P3_STORE_H="$ROOT_DIR/tests/p3_store.h"
SIG_FAULT_H="$ROOT_DIR/tests/sig_fault_addr.h"
BUILD_RECIPE="$SCRIPT_DIR/build_uniform_guests.sh"
FORCE="${FORCE:-${FORCE_REBUILD:-0}}"
ABI_FILTER="${1-all}"
ABIS="armhf armel i686 mipsel mips ppc32 sparc32 riscv64 riscv32 loongarch64 ppc64le ppc64 mips64el mips64eb sparc64 s390x"
valid=0
for abi in all $ABIS; do
    if [ "$ABI_FILTER" = "$abi" ]; then valid=1; break; fi
done
if [ "$valid" != 1 ] || [ "$#" -gt 1 ]; then
    echo "Usage: $0 [all | $ABIS] (unknown ABI or extra argument: $*)" >&2
    exit 2
fi

if [ ! -f "$P3_SRC" ]; then
    echo "GAP: $P3_SRC missing" >&2
    exit 1
fi
if [ ! -f "$TCG_SRC" ]; then
    echo "GAP: $TCG_SRC missing" >&2
    exit 1
fi

# Docker writes a CID only after creation. Names (including a matching
# PID suffix) never establish ownership, even on a failed docker run.
cleanup_owned_containers() {
    _rc=0
    for _file in "$work"/*.cid; do
        [ -s "$_file" ] || continue
        _id=$(cat "$_file") || { _rc=1; continue; }
        case "$_id" in
            *[!0-9a-f]*|'') echo "FAIL: invalid container ID in $_file" >&2; _rc=1; continue ;;
        esac
        if [ "${#_id}" -ne 64 ]; then
            echo "FAIL: incomplete container ID in $_file" >&2
            _rc=1
            continue
        fi
        # --rm normally did the work. Check again after forced removal
        # because automatic removal can race the cleanup on interruption.
        if ! _left=$(timeout --kill-after=30s 30s docker ps -aq --no-trunc --filter "id=$_id"); then
            echo "FAIL: cannot check owned container $_id" >&2
            _rc=1
        elif [ -n "$_left" ]; then
            timeout --kill-after=30s 30s docker rm -f "$_id" >/dev/null || :
            if ! _left=$(timeout --kill-after=30s 30s docker ps -aq --no-trunc --filter "id=$_id") ||
                [ -n "$_left" ]; then
                echo "FAIL: cannot confirm removal of owned container $_id" >&2
                _rc=1
            fi
        fi
    done
    return "$_rc"
}

on_uniform_exit() {
    _exit_rc=$?
    trap - EXIT
    trap '' INT TERM HUP
    cleanup_owned_containers || _exit_rc=1
    rm -rf "$work" || _exit_rc=1
    exit "$_exit_rc"
}

work=$(mktemp -d "${TMPDIR:-/tmp}/rt-uniform.XXXXXXXX")
trap on_uniform_exit EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

already_built() {
    _abi="$1"
    [ "$FORCE" != "1" ] \
        && [ -x "$OUT_DIR/$_abi/p3_torture" ] \
        && [ -x "$OUT_DIR/$_abi/smoke_tcg" ] \
        && [ -f "$P3_STORE_H" ] \
        && ! [ "$P3_STORE_H" -nt "$OUT_DIR/$_abi/p3_torture" ] \
        && [ -f "$P3_LLSC_H" ] \
        && [ -f "$SIG_FAULT_H" ] \
        && ! [ "$P3_SRC" -nt "$OUT_DIR/$_abi/p3_torture" ] \
        && ! [ "$TCG_SRC" -nt "$OUT_DIR/$_abi/smoke_tcg" ] \
        && ! [ "$P3_LLSC_H" -nt "$OUT_DIR/$_abi/p3_torture" ] \
        && ! [ "$P3_LLSC_H" -nt "$OUT_DIR/$_abi/smoke_tcg" ] \
        && ! [ "$SIG_FAULT_H" -nt "$OUT_DIR/$_abi/p3_torture" ] \
        && ! [ "$SIG_FAULT_H" -nt "$OUT_DIR/$_abi/smoke_tcg" ] \
        && ! [ "$BUILD_RECIPE" -nt "$OUT_DIR/$_abi/p3_torture" ] \
        && ! [ "$BUILD_RECIPE" -nt "$OUT_DIR/$_abi/smoke_tcg" ]
}

want_abi() {
    [ "$ABI_FILTER" = "all" ] || [ "$ABI_FILTER" = "$1" ]
}

run_container() {
    _limit=$1
    _name=$2
    shift 2
    timeout --kill-after=30s "$_limit" docker run --rm --name "$_name" \
        --cidfile "$work/$_name.cid" "$@"
}

COMMON_CFLAGS="-std=c11 -O1 -static -pthread -Wall -Wextra -Werror -Werror=vla -pedantic"

# build_trixie_abi <abi> <apt_pkgs> <cc_cmd> [extra_libs] [platform] [timeout]
build_trixie_abi() {
    _abi="$1"
    _pkgs="$2"
    _cc="$3"
    _libs="${4:--lm}"
    if ! want_abi "$_abi"; then return 0; fi
    if already_built "$_abi"; then echo "SKIP [$_abi]: present and up-to-date"; return 0; fi
    mkdir -p "$OUT_DIR/$_abi"
    _cname="rt-u-${_abi}-$$"
    echo "== Building uniform guests for $_abi (container=$_cname) =="
    run_container "${6:-180s}" "$_cname" \
        --platform "${5:-linux/arm64}" \
        -v "$ROOT_DIR:/w" -w /w debian:trixie-slim bash -c "
            set -eu
            export DEBIAN_FRONTEND=noninteractive
            apt-get update -qq
            apt-get install -y -qq $_pkgs
            mkdir -p /w/_build/uniform/$_abi
            $_cc $COMMON_CFLAGS /w/tests/p3_torture.c $_libs -o /w/_build/uniform/$_abi/p3_torture.tmp.$$
            $_cc $COMMON_CFLAGS /w/tests/tcg/smoke_tcg.c $_libs -o /w/_build/uniform/$_abi/smoke_tcg.tmp.$$
            mv /w/_build/uniform/$_abi/p3_torture.tmp.$$ /w/_build/uniform/$_abi/p3_torture
            mv /w/_build/uniform/$_abi/smoke_tcg.tmp.$$ /w/_build/uniform/$_abi/smoke_tcg
        "
}

# build_image_abi <abi> <image> <cc_cmd> [extra_libs]
build_image_abi() {
    _abi="$1"
    _img="$2"
    _cc="$3"
    _libs="${4:--lm}"
    if ! want_abi "$_abi"; then return 0; fi
    if already_built "$_abi"; then echo "SKIP [$_abi]: present and up-to-date"; return 0; fi
    mkdir -p "$OUT_DIR/$_abi"
    _cname="rt-u-${_abi}-$$"
    echo "== Building uniform guests for $_abi (image=$_img, container=$_cname) =="
    run_container 180s "$_cname" \
        --platform linux/arm64 \
        -v "$ROOT_DIR:/w" -w /w "$_img" sh -c "
            set -eu
            mkdir -p /w/_build/uniform/$_abi
            $_cc $COMMON_CFLAGS /w/tests/p3_torture.c $_libs -o /w/_build/uniform/$_abi/p3_torture.tmp.$$
            $_cc $COMMON_CFLAGS /w/tests/tcg/smoke_tcg.c $_libs -o /w/_build/uniform/$_abi/smoke_tcg.tmp.$$
            mv /w/_build/uniform/$_abi/p3_torture.tmp.$$ /w/_build/uniform/$_abi/p3_torture
            mv /w/_build/uniform/$_abi/smoke_tcg.tmp.$$ /w/_build/uniform/$_abi/smoke_tcg
        "
}

build_riscv32() {
    if ! want_abi riscv32; then return 0; fi
    if already_built riscv32; then echo "SKIP [riscv32]: present and up-to-date"; return 0; fi
    mkdir -p "$OUT_DIR/riscv32"
    _cname="rt-u-riscv32-$$"
    echo "== Building uniform guests for riscv32 (container=$_cname) =="
    run_container 180s "$_cname" \
        --platform linux/amd64 \
        -v "$ROOT_DIR:/w" -w /w debian:trixie-slim bash -c "
            set -eu
            export DEBIAN_FRONTEND=noninteractive
            apt-get update -qq
            apt-get install -y -qq curl ca-certificates bzip2
            mkdir -p /opt/rv32 /w/_build/uniform/riscv32
            curl -fsSL -o /tmp/rv32.tgz https://musl.cc/riscv32-linux-musl-cross.tgz
            tar -xzf /tmp/rv32.tgz -C /opt/rv32 --strip-components=1
            rv32cc=\"\$(ls /opt/rv32/bin/*-gcc | head -n 1)\"
            [ -x \"\$rv32cc\" ] || { echo 'GAP: no *-gcc in musl.cc riscv32 toolchain' >&2; exit 1; }
            \"\$rv32cc\" $COMMON_CFLAGS /w/tests/p3_torture.c -lm -o /w/_build/uniform/riscv32/p3_torture.tmp.$$
            \"\$rv32cc\" $COMMON_CFLAGS /w/tests/tcg/smoke_tcg.c -lm -o /w/_build/uniform/riscv32/smoke_tcg.tmp.$$
            mv /w/_build/uniform/riscv32/p3_torture.tmp.$$ /w/_build/uniform/riscv32/p3_torture
            mv /w/_build/uniform/riscv32/smoke_tcg.tmp.$$ /w/_build/uniform/riscv32/smoke_tcg
        "
}

build_trixie_abi armhf   "gcc-arm-linux-gnueabihf libc6-dev-armhf-cross" "arm-linux-gnueabihf-gcc"
build_trixie_abi armel   "gcc-arm-linux-gnueabi libc6-dev-armel-cross"   "arm-linux-gnueabi-gcc"
build_trixie_abi i686    "gcc-i686-linux-gnu libc6-dev-i386-cross"       "i686-linux-gnu-gcc"
build_trixie_abi mipsel  "gcc-mipsel-linux-gnu libc6-dev-mipsel-cross"   "mipsel-linux-gnu-gcc -mips32r2"
build_trixie_abi mips    "gcc-mips-linux-gnu libc6-dev-mips-cross"       "mips-linux-gnu-gcc -mips32r2"
build_trixie_abi ppc32   "gcc-powerpc-linux-gnu libc6-dev-powerpc-cross" "powerpc-linux-gnu-gcc"
build_image_abi  sparc32 "sparc32rt-oracle:latest"                       "sparc64-linux-gnu-gcc -m32 -mcpu=v8" "-lm -latomic"
build_trixie_abi riscv64 "gcc-riscv64-linux-gnu libc6-dev-riscv64-cross" "riscv64-linux-gnu-gcc"
build_riscv32
build_image_abi  loongarch64 "loongarch64rt-l3a-tool:latest"             "loongarch64-linux-gnu-gcc"
build_image_abi  ppc64le     "ppc64rt-l3a-tool:latest"                   "powerpc64le-linux-gnu-gcc"
build_trixie_abi ppc64 "gcc-powerpc64-linux-gnu libc6-dev-ppc64-cross" "powerpc64-linux-gnu-gcc" "-lm" linux/amd64 240s
build_image_abi  mips64el    "mips64rt-parity-env:trixie"                "mips64el-linux-gnuabi64-gcc -mabi=64"
build_image_abi  mips64eb    "mips64rt-parity-env:trixie"                "mips64-linux-gnuabi64-gcc -mabi=64"
build_image_abi  sparc64     "sparc64rt-l6a-tool:latest"                 "sparc64-linux-gnu-gcc"
build_trixie_abi s390x       "gcc-s390x-linux-gnu libc6-dev-s390x-cross" "s390x-linux-gnu-gcc -march=z13"

echo "== Uniform guest inventory: $OUT_DIR =="
find "$OUT_DIR" -type f > "$work/inventory"
sort "$work/inventory"
