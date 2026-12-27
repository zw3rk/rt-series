#!/bin/sh
# tools/remote_bench_common.sh — Shared benchmark matrix definitions, parser,
# bounded-execution helpers, and centralized translator CLI/env invocation
# policy for bench_harness.sh, run_grind.sh, remote_bench.sh, and
# remote_linux_inner.sh.
#
# Copyright 2026 Moritz Angermann <moritz@zw3rk.com>, zw3rk pte. ltd.
# SPDX-License-Identifier: Apache-2.0

ARCH_LIST="armhf:a32rt:qemu-arm i686:i686rt:qemu-i386 mipsel:mips32rt:qemu-mipsel ppc32:ppc32rt:qemu-ppc sparc32:sparc32rt:qemu-sparc riscv64:rvrt:qemu-riscv64 riscv32:rvrt:qemu-riscv32 loongarch64:loongarch64rt:qemu-loongarch64 ppc64le:ppc64rt:qemu-ppc64le ppc64be:ppc64rt:qemu-ppc64 mips64el:mips64rt:qemu-mips64el sparc64:sparc64rt:qemu-sparc64 s390x:s390xrt:qemu-s390x"

ALL_RT_REPOS="a32rt i686rt mips32rt ppc32rt sparc32rt rvrt loongarch64rt ppc64rt mips64rt sparc64rt s390xrt"

REMOTE_BENCH_TIMEOUT="${REMOTE_BENCH_TIMEOUT:-90}"
REMOTE_LIMA_TIMEOUT="${REMOTE_LIMA_TIMEOUT:-600}"

run_bounded() {
    _rb_secs="$1"
    shift
    if command -v timeout >/dev/null 2>&1; then
        timeout --kill-after=30s "${_rb_secs}s" "$@"
    elif command -v gtimeout >/dev/null 2>&1; then
        gtimeout --kill-after=30s "${_rb_secs}s" "$@"
    else
        _rb_nix_to="$(ls -d /nix/store/*coreutils*/bin/timeout 2>/dev/null | head -n 1 || true)"
        if [ -n "$_rb_nix_to" ] && [ -x "$_rb_nix_to" ]; then
            "$_rb_nix_to" --kill-after=30s "${_rb_secs}s" "$@"
        else
            # These scripts also ship separately. Keep the alarm in a supervisor
            # and signal the whole command group, including stubborn descendants.
            perl -MPOSIX=setpgid -MTime::HiRes=alarm -e '
                my $seconds = shift;
                exit 125 unless @ARGV && $seconds =~ /\A\d+(?:\.\d+)?\z/ && $seconds > 0;
                my $pid = fork // die "fork: $!\n";
                if (!$pid) {
                    setpgid(0, 0) or die "setpgid: $!\n";
                    exec { $ARGV[0] } @ARGV or do {
                        warn "exec $ARGV[0]: $!\n";
                        exit 127;
                    };
                }
                setpgid($pid, $pid);  # The child may already have execed.
                my $expired = 0;
                $SIG{ALRM} = sub {
                    $expired = 1;
                    kill "TERM", -$pid;
                    sleep 1;
                    kill "KILL", -$pid;
                };
                alarm $seconds;
                waitpid($pid, 0) == $pid or die "waitpid: $!\n";
                alarm 0;
                exit 124 if $expired;
                exit (($? & 127) ? 128 + ($? & 127) : $? >> 8);
            ' -- "$_rb_secs" "$@"
        fi
    fi
}

# Shared translator environment block (written once): runs `run_bounded "$@"`
# with the canonical cross-translator engine env. Callers stage the engine
# selection in globals `_rt_a32`, `_rt_i686`, `_rt_eng` first.
_rt_env_run() {
    A32_INTERP="$_rt_a32" I686_NO_JIT="$_rt_i686" \
    I686RT_ENGINE="$_rt_eng" RVRT_ENGINE="$_rt_eng" MIPS32RT_ENGINE="$_rt_eng" \
    PPC32RT_ENGINE="$_rt_eng" SPARC32RT_ENGINE="$_rt_eng" LOONGARCH64RT_ENGINE="$_rt_eng" \
    PPC64RT_ENGINE="$_rt_eng" MIPS64RT_ENGINE="$_rt_eng" SPARC64RT_ENGINE="$_rt_eng" \
    S390XRT_ENGINE="$_rt_eng" \
    run_bounded "$@"
}

# Print the canonical command prefix `<rt_bin> <engine_flags>` for `<repo>` and `<engine>`.
rt_format_cmd_prefix() {
    _rfp_repo="$1"
    _rfp_eng="$2"
    _rfp_bin="$3"
    case "$_rfp_repo" in
        i686rt|sparc32rt)
            printf '%s --engine %s --' "$_rfp_bin" "$_rfp_eng"
            ;;
        *)
            printf '%s --%s --' "$_rfp_bin" "$_rfp_eng"
            ;;
    esac
}

# Execute `<rt_bin>` for `<repo>` with `<engine>` (`dbt` or `interp`) on `<guest_bin> [args...]`
# under `timeout --kill-after=30s <timeout_s>s`.
rt_run_bounded_translator() {
    _rrt_secs="$1"
    _rrt_repo="$2"
    _rrt_eng="$3"
    _rrt_bin="$4"
    _rrt_guest="$5"
    shift 5
    _rrt_a32=0
    _rrt_i686=0
    if [ "$_rrt_eng" = "interp" ]; then
        _rrt_a32=1
        _rrt_i686=1
    fi
    # i686rt|sparc32rt take `--engine <eng>`; every other repo takes `--<eng>`.
    # The shared environment block below is written once; only the engine
    # CLI flags vary by repo.
    _rt_a32="$_rrt_a32"
    _rt_i686="$_rrt_i686"
    _rt_eng="$_rrt_eng"
    # a32rt consumes the executable path before reading guest argv[0].
    if [ "$_rrt_repo" = a32rt ]; then set -- "$_rrt_guest" "$@"; fi
    _rrt_rc=0
    case "$_rrt_repo" in
        i686rt|sparc32rt)
            _rt_env_run "$_rrt_secs" "$_rrt_bin" --engine "$_rrt_eng" -- "$_rrt_guest" "$@"
            ;;
        *)
            _rt_env_run "$_rrt_secs" "$_rrt_bin" "--$_rrt_eng" -- "$_rrt_guest" "$@"
            ;;
    esac || _rrt_rc=$?
    unset _rt_a32 _rt_i686 _rt_eng
    return "$_rrt_rc"
}

# Execute `<hl_bin>` wrapping `<lrt_bin>` for `<repo>` with `<engine>` on `<guest_bin> [args...]`.
rt_run_bounded_hl() {
    _rrh_secs="$1"
    _rrh_hl="$2"
    _rrh_repo="$3"
    _rrh_eng="$4"
    _rrh_lrt="$5"
    _rrh_guest="$6"
    shift 6
    _rrh_a32=0
    _rrh_i686=0
    if [ "$_rrh_eng" = "interp" ]; then
        _rrh_a32=1
        _rrh_i686=1
    fi
    # Shared environment block via _rt_env_run (plus HL_EXACT_CLOCK=1); only
    # the hl/lrt engine CLI flags vary by repo.
    _rt_a32="$_rrh_a32"
    _rt_i686="$_rrh_i686"
    _rt_eng="$_rrh_eng"
    # a32rt consumes the executable path before reading guest argv[0].
    if [ "$_rrh_repo" = a32rt ]; then set -- "$_rrh_guest" "$@"; fi
    _rrh_rc=0
    case "$_rrh_repo" in
        i686rt|sparc32rt)
            HL_EXACT_CLOCK=1 _rt_env_run "$_rrh_secs" "$_rrh_hl" \
                "$_rrh_lrt" --engine "$_rrh_eng" -- "$_rrh_guest" "$@"
            ;;
        rvrt)
            HL_EXACT_CLOCK=1 _rt_env_run "$_rrh_secs" "$_rrh_hl" \
                --rvrt-native \
                "$_rrh_lrt" "--$_rrh_eng" -- "$_rrh_guest" "$@"
            ;;
        *)
            HL_EXACT_CLOCK=1 _rt_env_run "$_rrh_secs" "$_rrh_hl" \
                "$_rrh_lrt" "--$_rrh_eng" -- "$_rrh_guest" "$@"
            ;;
    esac || _rrh_rc=$?
    unset _rt_a32 _rt_i686 _rt_eng
    return "$_rrh_rc"
}

# Only CoreMark changed between the cached and current benchmark revisions.
# Match every BENCH record against the selected workload, including on remote runs.
rt_validate_bench_output() {
    case "$2" in
        smoke|--smoke) set -- "$1" '00008def|0000edd5' 5ff8eba4 fffff160 5b06486e 00000064 ;;
        full|--full)   set -- "$1" '0000a77c|000041dd' 065fe64f fffdaf18 ed9c5a0a 00000fa0 ;;
        *) return 1 ;;
    esac
    printf '%s\n' "$1" | awk -v cm="$2" -v cc="$3" -v vf="$4" -v ib="$5" -v sc="$6" '
        BEGIN {
            crc["coremark"]=cm; crc["chacha20"]=cc; crc["vfp_simd"]=vf
            crc["calls_ibtc"]=ib; crc["syscalls"]=sc
        }
        /FAIL/ { exit 1 }
        /^BENCH total_us=[0-9]+ ALL_PASS$/ { total++; next }
        $1 == "BENCH" {
            if (!($2 in crc) || seen[$2]++ ||
                $0 !~ ("^BENCH " $2 " us=[0-9]+ ops_sec=[0-9]+ crc=0x(" crc[$2] ") PASS$"))
                exit 1
        }
        END {
            if (total != 1) exit 1
            for (w in crc) if (seen[w] != 1) exit 1
        }'
}

parse_and_print() {
    target="$1"
    arch="$2"
    engine="$3"
    out="$4"
    if ! rt_validate_bench_output "$out" "$5"; then
        printf "RESULT\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n" \
            "$target" "$arch" "$engine" "-" "-" "-" "-" "-" "-" "FAIL"
        return 1
    fi
    cm=$(printf '%s\n' "$out" | awk '$1=="BENCH" && $2=="coremark" && NF==6 && $3 ~ /^us=[0-9]+$/ && $4 ~ /^ops_sec=[0-9]+$/ && $5 ~ /^crc=0x[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]$/ && $6=="PASS" {sub(/^us=/,"",$3); print $3}')
    cc=$(printf '%s\n' "$out" | awk '$1=="BENCH" && $2=="chacha20" && NF==6 && $3 ~ /^us=[0-9]+$/ && $4 ~ /^ops_sec=[0-9]+$/ && $5 ~ /^crc=0x[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]$/ && $6=="PASS" {sub(/^us=/,"",$3); print $3}')
    vf=$(printf '%s\n' "$out" | awk '$1=="BENCH" && $2=="vfp_simd" && NF==6 && $3 ~ /^us=[0-9]+$/ && $4 ~ /^ops_sec=[0-9]+$/ && $5 ~ /^crc=0x[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]$/ && $6=="PASS" {sub(/^us=/,"",$3); print $3}')
    ib=$(printf '%s\n' "$out" | awk '$1=="BENCH" && $2=="calls_ibtc" && NF==6 && $3 ~ /^us=[0-9]+$/ && $4 ~ /^ops_sec=[0-9]+$/ && $5 ~ /^crc=0x[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]$/ && $6=="PASS" {sub(/^us=/,"",$3); print $3}')
    sc=$(printf '%s\n' "$out" | awk '$1=="BENCH" && $2=="syscalls" && NF==6 && $3 ~ /^us=[0-9]+$/ && $4 ~ /^ops_sec=[0-9]+$/ && $5 ~ /^crc=0x[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]$/ && $6=="PASS" {sub(/^us=/,"",$3); print $3}')
    tot=$(printf '%s\n' "$out" | awk '$1=="BENCH" && $2 ~ /^total_us=[0-9]+$/ && $3=="ALL_PASS" && NF==3 {sub(/^total_us=/,"",$2); print $2}')
    st=$(printf '%s\n' "$out" | awk '$1=="BENCH" && $2 ~ /^total_us=[0-9]+$/ && $3=="ALL_PASS" && NF==3 {print $3}')
    for _f in "$cm" "$cc" "$vf" "$ib" "$sc" "$tot"; do case "$_f" in ""|*[!0-9]*) printf "RESULT\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n" "$target" "$arch" "$engine" "-" "-" "-" "-" "-" "-" "FAIL"; return 1 ;; esac; done
    case "$st" in "ALL_PASS") ;; *) printf "RESULT\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n" "$target" "$arch" "$engine" "-" "-" "-" "-" "-" "-" "FAIL"; return 1 ;; esac
    printf "RESULT\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n" \
        "$target" "$arch" "$engine" "$cm" "$cc" "$vf" "$ib" "$sc" "$tot" "$st"
}
