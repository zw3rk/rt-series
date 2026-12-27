#!/bin/sh
# tools/grind_suites.sh — Tier N (nightly) / Tier W (weekly) payload-heavy suite runners.
#
# Sourced by tools/run_grind.sh near the top (after remote_bench_common.sh).
# Holds the payload-builder / differential / soak suite functions so that both
# run_grind.sh and this file stay well below the 900-line ceiling:
#   run_testfloat_one_engine, run_testfloat_suite, run_builtins_suite,
#   run_libc_ltp_suite, run_ltp_one_binary, run_lmbench_suite,
#   run_differential_binary, run_upstream_adapter_check, run_weekly_soak.
# Copyright 2026 Moritz Angermann <moritz@zw3rk.com>, zw3rk pte. ltd.
# SPDX-License-Identifier: Apache-2.0

grind_pass() {
    GRIND_PASS=$((GRIND_PASS + 1))
    echo "PASS [$CURRENT_ARCH/$1]: $2"
}
grind_fail() {
    GRIND_FAIL=$((GRIND_FAIL + 1))
    echo "FAIL [$CURRENT_ARCH/$1]: $2" >&2
}
grind_skip() {
    GRIND_SKIP=$((GRIND_SKIP + 1))
    echo "SKIP [$CURRENT_ARCH/$1]: $2"
}

# Each report covers one stressor. Read all its integer counters before
# publishing a count, including any failure records after the metrics.
verified_stress_ops() {
    LC_ALL=C awk '
        {
            sub(/^[[:space:]]*(-[[:space:]]+)?/, "")
            key = tolower($0)
            if (key !~ /^(bogo[-_]ops|verify[_ -]?fail(ed)?|failed|errors?)[[:space:]]*:/) next
            sub(/^[^:]*:/, "")
            sub(/[[:space:]]+#.*/, "")
            sub(/^[[:space:]]+/, "")
            sub(/[[:space:]]+$/, "")
            if ($0 !~ /^[0-9]+$/) { bad = 1; exit }
            # Compare decimal strings exactly, even beyond awk integer precision.
            sub(/^0+/, "")
            if (key ~ /^bogo/) {
                if (!length || (seen && ("x" ops != "x" $0))) { bad = 1; exit }
                ops = $0
                seen = 1
            } else if (length) { bad = 1; exit }
        }
        END {
            if (bad || !seen) exit 1
            print ops
        }
    ' "$1"
}

# One stressor passes only if every executed engine independently verified
# the workload. Timed runs need not complete the same number of operations.
check_stress_reports() {
    _stress_name=$1
    shift
    if [ "$#" -eq 0 ]; then
        grind_fail "stress-ng" "--$_stress_name no reports"
        return 0
    fi
    _stress_ops=""
    for _report do
        if [ ! -s "$_report" ]; then
            grind_fail "stress-ng" "--$_stress_name missing or empty ${_report##*/}"
            return 0
        fi
        if ! _bogo=$(verified_stress_ops "$_report"); then
            grind_fail "stress-ng" "--$_stress_name invalid counters or verification failure in ${_report##*/}"
            return 0
        fi
        _stress_ops="${_stress_ops:+$_stress_ops,}$_bogo"
    done
    grind_pass "stress-ng" "--$_stress_name bogo_ops=$_stress_ops verify=0"
}

# Match the complete testfloat_ver stdout record. Progress and runner
# diagnostics are separate streams and cannot supply verification evidence.
testfloat_verified() {
    awk -v count="$1" -v op="$2" -v rounding="$3" '
        NR == 1 {
            prefix = "In " count " tests, no errors found in " op
            if (count <= 0 || index($0, prefix) != 1) exit 1
            suffix = substr($0, length(prefix) + 1)
            sub(/^, precision (32|64|80)/, "", suffix)
            if (index(suffix, ", rounding ") == 1) {
                mode = ", rounding " rounding
                if (index(suffix, mode) != 1) exit 1
                suffix = substr(suffix, length(mode) + 1)
                sub(/^, tininess (before|after) rounding/, "", suffix)
            }
            if (suffix !~ /^(, (not )?exact)?[.]$/) exit 1
        }
        END { if (NR != 1) exit 1 }
    ' "$4"
}

# Publish only verified results. Both engines use the same generated operands.
run_testfloat_one_engine() {
    _tfo_label="$1"
    _tfo_wrap="$2"
    _tfo_res="$_vec.$_tfo_label"
    _tfo_rc=0
    if [ -n "$_tfo_wrap" ]; then
        grind_run_guest 600 "$_tfo_wrap" "$TESTFLOAT_RUNNER" \
            <"$_vec" >"$_tfo_res" 2>"$_tfo_res.runner.log" || _tfo_rc=$?
    else
        timeout --kill-after=30s 600s "$TESTFLOAT_RUNNER" \
            <"$_vec" >"$_tfo_res" 2>"$_tfo_res.runner.log" || _tfo_rc=$?
    fi
    if [ "$_tfo_rc" -ne 0 ]; then
        grind_fail "$_tfo_label" "guest runner exited non-zero (rc=$_tfo_rc)"
        return 0
    fi
    if ! timeout --kill-after=30s 600s "$_ver" "${TESTFLOAT_CHECK_FLAGS:--checkAll}" "-r${_rm}" "$_op" \
        <"$_tfo_res" >"$_tfo_res.report" 2>"$_tfo_res.verifier.log"; then
        grind_fail "$_tfo_label" "verifier exited non-zero for $_op"
    else
        finish_testfloat_results "$_tfo_label" "$_tfo_res"
    fi
}

finish_testfloat_results() {
    _tfo_label=$1
    _tfo_res=$2
    _tfo_cases=$(awk 'END {print NR}' "$_tfo_res")
    if [ "$_tfo_cases" -ne "$_generated" ]; then
        grind_fail "$_tfo_label" "generated=$_generated returned=$_tfo_cases for $_op"
        return 0
    fi
    if ! testfloat_verified "$_generated" "$_op" "$_rm" "$_tfo_res.report"; then
        grind_fail "$_tfo_label" "expected $_generated verified cases for $_op ($_rm)"
    elif ! mv "$_tfo_res" "$_tfo_res.verified" || [ ! -f "$_tfo_res.verified" ]; then
        grind_fail "$_tfo_label" "could not preserve results for $_op"
    else
        grind_pass "$_tfo_label" "'$_op' ($_rm): $_tfo_cases cases verified clean"
    fi
}

run_testfloat_suite() {
    echo "== Grind [$CURRENT_ARCH]: Berkeley TestFloat (host testfloat_gen <type> | guest runner | host testfloat_ver <function>, per-engine) =="
    _gen="${TESTFLOAT_GEN:-}"
    _ver="${TESTFLOAT_VER:-}"
    if [ -z "$_gen" ] || [ ! -x "$_gen" ]; then
        if command -v testfloat_gen >/dev/null 2>&1; then
            _gen="testfloat_gen"
        else
            grind_skip "testfloat" "TESTFLOAT_GEN not set (host testfloat_gen missing)"
            return 0
        fi
    fi
    if [ -z "$_ver" ]; then
        grind_skip "testfloat" "TESTFLOAT_VER not set (host testfloat_ver binary missing)"
        return 0
    fi
    if [ -z "${TESTFLOAT_RUNNER:-}" ]; then
        grind_skip "testfloat" "TESTFLOAT_RUNNER not set (guest FP executor required; refusing vacuous SoftFloat-vs-SoftFloat pass)"
        return 0
    fi
    if [ "$CURRENT_ARCH" != "host" ] && [ -z "${GRIND_INTERP:-}" ] && [ -z "${GRIND_DBT:-}" ]; then
        grind_skip "testfloat" "translator wrapper missing for $CURRENT_ARCH ($BACKEND)"
        return 0
    fi
    _op="${TESTFLOAT_OP:-f32_add}"
    _rm="${TESTFLOAT_ROUNDING:-near_even}"
    case "$_rm" in
        near_even | near_maxMag | minMag | min | max | odd) ;;
        *)
            grind_fail "testfloat" "invalid TESTFLOAT_ROUNDING '$_rm' (expected near_even|near_maxMag|minMag|min|max|odd)"
            return 0
            ;;
    esac
    _op_base="${_op%%_*}"
    case "$_op" in
        *_mulAdd) _nops=3 ;;
        *sqrt* | *roundToInt* | *_to_*) _nops=1 ;;
        *) _nops=2 ;;
    esac
    _type="${TESTFLOAT_TYPE:-${_op_base} ${_nops}}"
    # The guest runner contract: a single binary path (like TESTFLOAT_GEN)
    # that reads testfloat_gen operand lines on stdin, executes $_op on the
    # guest under rounding $_rm, and writes testfloat_ver result lines on
    # stdout. Op and rounding travel via TESTFLOAT_OP/TESTFLOAT_ROUNDING.
    TESTFLOAT_OP="$_op"
    TESTFLOAT_ROUNDING="$_rm"
    export TESTFLOAT_OP TESTFLOAT_ROUNDING
    _rounds="${TESTFLOAT_ROUNDS:-10000}"
    if [ "$TIER" = "weekly" ]; then _rounds="${TESTFLOAT_ROUNDS_WEEKLY:-$_rounds}"; fi
    case "$_rounds" in
        '' | *[!0-9]* | 0)
            grind_fail "testfloat" "TESTFLOAT_ROUNDS must be a positive integer"
            return 0
            ;;
    esac
    _vec="$grind_tmp/testfloat_vec_${CURRENT_ARCH}"
    # shellcheck disable=SC2086
    if ! timeout --kill-after=30s 300s "$_gen" -n "$_rounds" $_type >"$_vec" 2>"$grind_tmp/testfloat.log"; then
        grind_fail "testfloat" "testfloat_gen failed to produce vectors (see $grind_tmp/testfloat.log)"
        rm -f "$_vec" "$grind_tmp/testfloat.log"
        return 0
    fi
    _generated=$(awk 'END {print NR}' "$_vec")
    if ! [ "$_generated" -gt 0 ] || ! [ "$_generated" -eq "$_rounds" ]; then
        grind_fail "testfloat" "requested=$_rounds generated=$_generated for $_op"
        return 0
    fi
    _tf_before=$GRIND_FAIL
    # Feed the same generated vectors to both configured engines and report
    # their outcomes separately. Dual-engine qualification needs both; a job
    # with only one engine configured is explicitly labelled single-engine.
    if [ "$CURRENT_ARCH" = "host" ]; then
        run_testfloat_one_engine "testfloat" ""
    else
        if [ -n "${GRIND_INTERP:-}" ]; then
            run_testfloat_one_engine "testfloat-interp" "$GRIND_INTERP"
        else
            grind_skip "testfloat-interp" "GRIND_INTERP not configured for $CURRENT_ARCH ($BACKEND); single-engine run"
        fi
        if [ -n "${GRIND_DBT:-}" ]; then
            if [ "$GRIND_DBT" = "${GRIND_INTERP:-}" ]; then
                grind_skip "testfloat-dbt" "GRIND_DBT duplicates GRIND_INTERP (single-engine run)"
            else
                run_testfloat_one_engine "testfloat-dbt" "$GRIND_DBT"
            fi
        else
            grind_skip "testfloat-dbt" "GRIND_DBT not configured for $CURRENT_ARCH ($BACKEND); single-engine run"
        fi
    fi
    # A failed engine has already recorded a failure. Never qualify a pair
    # based on matching partial output or rerun a runner for comparison.
    if [ "$GRIND_FAIL" -eq "$_tf_before" ] && [ "$CURRENT_ARCH" != host ] &&
        [ -n "$GRIND_INTERP" ] && [ -n "$GRIND_DBT" ] && [ "$GRIND_INTERP" != "$GRIND_DBT" ]; then
        if cmp -s "$_vec.testfloat-interp.verified" "$_vec.testfloat-dbt.verified"; then
            grind_pass "testfloat" "interp-vs-dbt runner outputs match on shared vectors"
        else
            grind_fail "testfloat" "missing or divergent verified runner output"
        fi
    fi
}

run_builtins_suite() {
    echo "== Grind [$CURRENT_ARCH]: compiler-rt builtin ABI helpers =="
    _cc="${GRIND_CC:-}"
    if ! grind_has_compiler "$_cc"; then
        grind_skip "compiler-rt" "compiler '$_cc' for $CURRENT_ARCH not on PATH"
        return 0
    fi
    if [ "$CURRENT_ARCH" != "host" ] && [ -z "${GRIND_INTERP:-}" ] && [ -z "${GRIND_DBT:-}" ]; then
        grind_skip "compiler-rt" "translator wrapper (GRIND_INTERP/GRIND_DBT) missing for $CURRENT_ARCH ($BACKEND)"
        return 0
    fi
    _src="$grind_tmp/builtins_${CURRENT_ARCH}.c"
    _bin="$grind_tmp/builtins_${CURRENT_ARCH}"
    cat << 'EOF' > "$_src"
#include <stdio.h>
#include <stdint.h>
extern int32_t __divsi3(int32_t, int32_t);
extern int32_t __modsi3(int32_t, int32_t);
extern int64_t __divdi3(int64_t, int64_t);
extern int __mulosi4(int32_t, int32_t, int32_t *);
int main(void) {
    int fails = 0;
    /* Boundary patterns: never trigger C signed-division UB in the harness. */
    if (__divsi3((int32_t)0x80000000u, -1) != (int32_t)0x80000000u) fails++;
    if (__modsi3((int32_t)0x80000000u, -1) != 0) fails++;
    if (__divsi3(-7, 3) != -2) fails++;
    if (__modsi3(-7, 3) != -1) fails++;
    if (__divdi3((int64_t)0x8000000000000000ull, -1) != (int64_t)0x8000000000000000ull) fails++;
    {
        int32_t ov = 0;
        /* __mulosi4 returns the wrapped product; overflow flag via pointer. */
        int32_t prod = __mulosi4(1000000, 1000000, &ov);
        if (ov != 1 || prod != (int32_t)0xD4A51000u) fails++;
        ov = 0;
        prod = __mulosi4(100, 200, &ov);
        if (ov != 0 || prod != 20000) fails++;
    }
    if (fails != 0) { printf("BUILTINS_FAIL:%d\n", fails); return 1; }
    printf("BUILTINS_OK\n");
    return 0;
}
EOF
    if grind_run_compiler "$_cc" -std=c11 -O1 "$_src" -o "$_bin" -lm >/dev/null 2>&1; then :; else _br_cc_rc=$?
        rm -f "$_src" "$_bin"
        if [ "$_br_cc_rc" -eq 124 ] || [ "$_br_cc_rc" -eq 137 ]; then grind_fail "compiler-rt" "builtin probe compilation timed out with $_cc"; else grind_skip "compiler-rt" "builtin probe did not compile with $_cc"; fi
        return 0
    fi
    _wrap="${GRIND_INTERP:-${GRIND_DBT:-}}"
    if run_dual_or_single_guest 60 "compiler-rt" "builtins" "$_bin"; then
        if grep -q "BUILTINS_OK" "$grind_tmp/dual_out"; then
            grind_pass "compiler-rt" "div/mod/mulosi boundary patterns OK (interp-vs-dbt match)"
        else
            grind_fail "compiler-rt" "unexpected output (see $grind_tmp/dual_out)"
        fi
        rm -f "$grind_tmp/dual_out"
    elif [ "$?" -eq 1 ]; then
        :
    elif [ -n "$_wrap" ]; then
        if grind_run_guest 60 "$_wrap" "$_bin" > "$grind_tmp/builtins_out" 2>&1; then
            _brc=0
        else
            _brc=$?
        fi
        if [ "$_brc" -eq 0 ]; then
            if grep -q "BUILTINS_OK" "$grind_tmp/builtins_out"; then
                grind_pass "compiler-rt" "div/mod/mulosi boundary patterns OK"
            else
                grind_fail "compiler-rt" "unexpected output (see $grind_tmp/builtins_out)"
            fi
        else
            grind_fail "compiler-rt" "builtin probe exit!=0 (see $grind_tmp/builtins_out)"
        fi
    else
        if timeout --kill-after=10s 60s "$_bin" > "$grind_tmp/builtins_out" 2>&1; then
            _brc=0
        else
            _brc=$?
        fi
        if [ "$_brc" -eq 0 ]; then
            if grep -q "BUILTINS_OK" "$grind_tmp/builtins_out"; then
                grind_pass "compiler-rt" "div/mod/mulosi boundary patterns OK"
            else
                grind_fail "compiler-rt" "unexpected output (see $grind_tmp/builtins_out)"
            fi
        else
            grind_fail "compiler-rt" "builtin probe exit!=0 (see $grind_tmp/builtins_out)"
        fi
    fi
    rm -f "$_src" "$_bin" "$grind_tmp/builtins_out" "$grind_tmp/dual_out"
}

run_libc_ltp_suite() {
    echo "== Grind [$CURRENT_ARCH]: libc-test + LTP syscalls manifest =="
    _wrap="${GRIND_DBT:-${GRIND_INTERP:-}}"
    if [ "$CURRENT_ARCH" != "host" ] && [ -z "$_wrap" ]; then
        grind_skip "libc-ltp" "translator wrapper missing for $CURRENT_ARCH ($BACKEND)"
        return 0
    fi
    _manifest="${GRIND_LIBC_MANIFEST:-$ROOT_DIR/tests/grind_libc_ltp.manifest}"
    if [ -f "$_manifest" ]; then
        _mfail=0
        while IFS= read -r _line <&3 || [ -n "$_line" ]; do
            case "$_line" in
                ""|"#"*) continue ;;
            esac
            _bin="$(printf '%s' "$_line" | awk '{print $1}')"
            if [ -x "$_bin" ]; then
                if run_dual_or_single_guest 120 "libc-ltp" "$_bin" "$_bin" 3<&-; then
                    cp "$grind_tmp/dual_out" "$grind_tmp/libc.log"
                    grind_pass "libc-ltp" "$_bin (interp-vs-dbt match)"
                    rm -f "$grind_tmp/dual_out"
                elif [ "$?" -eq 1 ]; then
                    _mfail=$((_mfail + 1))
                elif grind_run_guest 120 "$_wrap" "$_bin" 3<&- >"$grind_tmp/libc.log" 2>&1; then
                    grind_pass "libc-ltp" "$_bin"
                else
                    grind_fail "libc-ltp" "$_bin exit!=0"
                    _mfail=$((_mfail + 1))
                fi
            else
                grind_skip "libc-ltp" "$_bin not built"
            fi
        done 3< "$_manifest" </dev/null
        rm -f "$grind_tmp/libc.log"
        if [ "$_mfail" -gt 0 ]; then return 1; fi
        return 0
    fi
    _found=0
    if [ -n "${LIBC_TEST_DIR:-}" ] && [ -d "${LIBC_TEST_DIR:-}" ]; then _found=1; fi
    if [ "$_found" = "1" ]; then
        for _t in functional math pthread; do
            _b="$LIBC_TEST_DIR/bin/$_t"
            if [ -x "$_b" ]; then
                if [ "$CURRENT_ARCH" != "host" ] && [ -n "${GRIND_INTERP:-}" ] && [ -n "${GRIND_DBT:-}" ] && [ "${GRIND_INTERP}" != "${GRIND_DBT}" ]; then
                    if grind_run_guest 300 "$GRIND_INTERP" "$_b" >"$grind_tmp/libc_i" 2>&1; then _lci=0; else _lci=$?; fi
                    if grind_run_guest 300 "$GRIND_DBT" "$_b" >"$grind_tmp/libc_d" 2>&1; then _lcd=0; else _lcd=$?; fi
                    if [ "$_lci" -ne "$_lcd" ]; then grind_fail "libc-ltp" "libc-test $_t interp exit=$_lci vs dbt exit=$_lcd";
                    elif [ "$_lci" -ne 0 ]; then grind_fail "libc-ltp" "libc-test $_t exit=$_lci (both engines agree)";
                    elif ! cmp -s "$grind_tmp/libc_i" "$grind_tmp/libc_d"; then grind_fail "libc-ltp" "libc-test $_t interp vs dbt output mismatch";
                    elif [ ! -s "$grind_tmp/libc_i" ]; then grind_fail "libc-ltp" "libc-test $_t empty output";
                    else grind_pass "libc-ltp" "libc-test $_t (interp-vs-dbt output match)"; fi
                    rm -f "$grind_tmp/libc_i" "$grind_tmp/libc_d"
                elif grind_run_guest 300 "$_wrap" "$_b" >"$grind_tmp/libc.log" 2>&1; then
                    if [ -s "$grind_tmp/libc.log" ]; then grind_pass "libc-ltp" "libc-test $_t"; else grind_fail "libc-ltp" "libc-test $_t empty output"; fi
                else grind_fail "libc-ltp" "libc-test $_t exit!=0"; fi
            else
                grind_skip "libc-ltp" "libc-test $_t not built"
            fi
        done
        rm -f "$grind_tmp/libc.log"
    else
        grind_skip "libc-ltp" "LIBC_TEST_DIR unset (expected: functional, math, pthread)"
        if [ -z "${LTP_DIR:-}" ]; then grind_skip "ltp" "LTP_DIR unset (point at LTP install)"; return 0; fi
    fi
    if [ -n "${LTP_DIR:-}" ] && [ -d "${LTP_DIR:-}" ]; then
        export LTPROOT="$LTP_DIR"; TMPDIR="${TMPDIR:-/tmp}"; export TMPDIR
        _ln=0
        if [ -n "${LTP_MANIFEST:-}" ] && [ -f "$LTP_MANIFEST" ]; then
            while IFS= read -r _lb <&3 || [ -n "$_lb" ]; do
                case "$_lb" in ""|"#"*|*.sh) continue ;; esac
                [ -x "$_lb" ] || continue
                _ln=$((_ln+1))
                if [ "$_ln" -gt 50 ]; then break; fi
                run_ltp_one_binary "$_lb" "$_wrap" 3<&-
            done 3< "$LTP_MANIFEST" </dev/null
        else
            for _lb in "$LTP_DIR/testcases/bin"/* "$LTP_DIR/bin"/* "$LTP_DIR/testcases/kernel/syscalls"/*/*; do case "$_lb" in *.sh) continue ;; esac; [ -f "$_lb" ] && [ -x "$_lb" ] || continue; _ln=$((_ln+1)); if [ "$_ln" -gt 50 ]; then break; fi; run_ltp_one_binary "$_lb" "$_wrap"; done
        fi
        rm -f "$grind_tmp/ltp.log"
        if [ "$_ln" -eq 0 ]; then grind_fail "ltp" "LTP_DIR=$LTP_DIR yielded 0 binaries (check LTP install or LTP_MANIFEST)"; fi
    else
        grind_skip "ltp" "LTP_DIR unset (point at LTP install for syscall binaries)"
    fi
}

# Run one LTP syscall binary under both engines (dual-engine exit match)
# or the single configured wrapper, sharing one $grind_tmp/ltp log.
run_ltp_one_binary() {
    _lob_bin="$1"
    _lob_wrap="$2"
    if [ "$CURRENT_ARCH" != "host" ] && [ -n "${GRIND_INTERP:-}" ] && [ -n "${GRIND_DBT:-}" ] && [ "${GRIND_INTERP}" != "${GRIND_DBT}" ]; then
        if grind_run_guest 120 "$GRIND_INTERP" "$_lob_bin" >"$grind_tmp/ltp.log" 2>&1; then _li=0; else _li=$?; fi
        if grind_run_guest 120 "$GRIND_DBT" "$_lob_bin" >"$grind_tmp/ltp.log" 2>&1; then _ld=0; else _ld=$?; fi
        if [ "$_li" -ne "$_ld" ]; then grind_fail "ltp" "$(basename "$_lob_bin") interp exit=$_li vs dbt exit=$_ld"
        elif [ "$_li" -ne 0 ]; then grind_fail "ltp" "$(basename "$_lob_bin") exit=$_li (both engines agree)"
        else grind_pass "ltp" "$(basename "$_lob_bin") (interp-vs-dbt exit match)"
        fi
    elif grind_run_guest 120 "$_lob_wrap" "$_lob_bin" >"$grind_tmp/ltp.log" 2>&1; then
        grind_pass "ltp" "$(basename "$_lob_bin")"
    else
        grind_fail "ltp" "$(basename "$_lob_bin") exit!=0"
    fi
}

run_lmbench_suite() {
    echo "== Grind [$CURRENT_ARCH]: lmbench completion (lat_syscall, lat_ctx, lat_pagefault, lat_proc, bw_mmap) =="
    _wrap="${GRIND_DBT:-${GRIND_INTERP:-}}"
    if [ "$CURRENT_ARCH" != "host" ] && [ -z "$_wrap" ]; then
        grind_skip "lmbench" "translator wrapper missing for $CURRENT_ARCH ($BACKEND)"
        return 0
    fi
    _dir="${LMBENCH_DIR:-}"
    _bins=""
    if [ -n "$_dir" ] && [ -d "$_dir" ]; then
        _bins="$_dir/bin"
    elif [ "$CURRENT_ARCH" = "host" ] && command -v lat_syscall >/dev/null 2>&1; then
        _bins="PATH"
    else
        grind_skip "lmbench" "LMBENCH_DIR unset for $CURRENT_ARCH"
        return 0
    fi
    for _t in lat_syscall lat_ctx lat_pagefault lat_proc; do
        if [ "$_bins" = "PATH" ]; then _b="$_t"; else _b="$_bins/$_t"; fi
        if [ "$_bins" = "PATH" ] && command -v "$_t" >/dev/null 2>&1; then
            _have_lm=1
        elif [ -x "$_b" ]; then
            _have_lm=1
        else
            _have_lm=0
        fi
        if [ "$_have_lm" -eq 1 ]; then
            # Each tool takes its own arguments (upstream lat_*.c usage):
            # lat_syscall names a syscall, lat_proc names a procedure kind,
            # lat_ctx takes a process count, and lat_pagefault takes an
            # existing input file (>= 1 MiB) prepared here.
            case "$_t" in
                lat_syscall) set -- -P 1 null ;;
                lat_proc) set -- -P 1 procedure ;;
                lat_ctx) set -- -P 1 2 ;;
                lat_pagefault)
                    _lm_pf="$grind_tmp/pagefault_${CURRENT_ARCH}"
                    if ! dd if=/dev/zero of="$_lm_pf" bs=4096 count=1024 2>/dev/null || [ ! -s "$_lm_pf" ]; then
                        grind_fail "lmbench" "lat_pagefault input setup failed"
                        rm -f "$_lm_pf"
                        continue
                    fi
                    set -- -P 1 "$_lm_pf"
                    ;;
            esac
            if [ "$CURRENT_ARCH" != "host" ] && [ -n "${GRIND_INTERP:-}" ] && [ -n "${GRIND_DBT:-}" ] && [ "${GRIND_INTERP}" != "${GRIND_DBT}" ]; then
                if grind_run_guest 120 "$GRIND_INTERP" "$_b" "$@" >"$grind_tmp/lm_interp.log" 2>&1; then
                    _lmi=0
                else
                    _lmi=$?
                fi
                if grind_run_guest 120 "$GRIND_DBT" "$_b" "$@" >"$grind_tmp/lm_dbt.log" 2>&1; then
                    _lmd=0
                else
                    _lmd=$?
                fi
                if [ "$_lmi" -ne "$_lmd" ]; then
                    grind_fail "lmbench" "$_t interp exit=$_lmi vs dbt exit=$_lmd"
                elif [ "$_lmi" -ne 0 ]; then
                    grind_fail "lmbench" "$_t exited non-zero or timed out (both engines agree)"
                elif [ ! -s "$grind_tmp/lm_interp.log" ]; then
                    grind_fail "lmbench" "$_t empty interpreter output"
                elif [ ! -s "$grind_tmp/lm_dbt.log" ]; then
                    grind_fail "lmbench" "$_t empty DBT output"
                else
                    grind_pass "lmbench" "$_t completed (interp-vs-dbt exit match)"
                fi
            elif grind_run_guest 120 "$_wrap" "$_b" "$@" >"$grind_tmp/lm.log" 2>&1; then
                if [ -s "$grind_tmp/lm.log" ]; then
                    grind_pass "lmbench" "$_t completed"
                else
                    grind_fail "lmbench" "$_t empty output"
                fi
            else
                grind_fail "lmbench" "$_t exited non-zero or timed out"
            fi
            [ "$_t" = "lat_pagefault" ] && rm -f "$_lm_pf"
        else
            grind_skip "lmbench" "$_t not built"
        fi
    done
    if [ "$_bins" = "PATH" ]; then _b="bw_mmap"; else _b="$_bins/bw_mmap"; fi
    if { [ "$_bins" = "PATH" ] && command -v bw_mmap >/dev/null 2>&1; } || [ -x "$_b" ]; then
        if [ "$CURRENT_ARCH" != "host" ] && [ -n "${GRIND_INTERP:-}" ] && [ -n "${GRIND_DBT:-}" ] && [ "${GRIND_INTERP}" != "${GRIND_DBT}" ]; then
            if grind_run_guest 180 "$GRIND_INTERP" "$_b" 512m rdwr >"$grind_tmp/lm_bw_i" 2>&1; then
                _lmi=0
            else
                _lmi=$?
            fi
            if grind_run_guest 180 "$GRIND_DBT" "$_b" 512m rdwr >"$grind_tmp/lm_bw_d" 2>&1; then
                _lmd=0
            else
                _lmd=$?
            fi
            if [ "$_lmi" -ne "$_lmd" ]; then
                grind_fail "lmbench" "bw_mmap interp exit=$_lmi vs dbt exit=$_lmd"
            elif [ "$_lmi" -ne 0 ]; then
                grind_fail "lmbench" "bw_mmap exited non-zero or timed out (both engines agree)"
            elif [ ! -s "$grind_tmp/lm_bw_i" ] || [ ! -s "$grind_tmp/lm_bw_d" ]; then
                grind_fail "lmbench" "bw_mmap empty output"
            else
                grind_pass "lmbench" "bw_mmap completed (interp-vs-dbt exit match)"
            fi
        elif grind_run_guest 180 "$_wrap" "$_b" 512m rdwr >"$grind_tmp/lm_bw.log" 2>&1; then
            if [ -s "$grind_tmp/lm_bw.log" ]; then
                grind_pass "lmbench" "bw_mmap completed"
            else
                grind_fail "lmbench" "bw_mmap empty output"
            fi
        else
            grind_fail "lmbench" "bw_mmap exited non-zero or timed out"
        fi
    else
        grind_skip "lmbench" "bw_mmap not built"
    fi
    rm -f "$grind_tmp/lm.log" "$grind_tmp/lm_interp.log" "$grind_tmp/lm_dbt.log" \
        "$grind_tmp/lm_bw.log" "$grind_tmp/lm_bw_i" "$grind_tmp/lm_bw_d"
}

# Run a compiled differential binary against an independent reference oracle
# (GRIND_QEMU) and every configured translator engine, verifying identical
# output. Unlike run_gcc_torture (which skips without GRIND_QEMU unless
# GRIND_ALLOW_NO_ORACLE=1), this gate must never silently treat GRIND_INTERP
# as an independent oracle: without GRIND_QEMU it requires an explicit
# GRIND_ALLOW_NO_ORACLE=1 opt-in and compares interp-vs-dbt only.
run_differential_binary() {
    _rdb_suite="$1"
    _rdb_label="$2"
    _rdb_bin="$3"
    if [ "$CURRENT_ARCH" != "host" ] && [ -z "${GRIND_QEMU:-}" ] && [ "${GRIND_ALLOW_NO_ORACLE:-0}" != "1" ]; then
        grind_skip "$_rdb_suite" "GRIND_QEMU oracle missing for $CURRENT_ARCH (GAP without independent oracle; set GRIND_ALLOW_NO_ORACLE=1 for interp-vs-dbt only)"
        return 0
    fi
    if [ -n "${GRIND_QEMU:-}" ]; then
        _rdb_engines=""
        if [ -n "${GRIND_INTERP:-}" ] && [ "${GRIND_INTERP}" != "$GRIND_QEMU" ]; then
            _rdb_engines="INTERP"
        fi
        if [ -n "${GRIND_DBT:-}" ] && [ "${GRIND_DBT}" != "$GRIND_QEMU" ]; then
            _rdb_engines="${_rdb_engines:+$_rdb_engines }DBT"
        fi
        if [ -z "$_rdb_engines" ]; then
            grind_skip "$_rdb_suite" "differential soak requires a translator engine (GRIND_INTERP/GRIND_DBT) distinct from GRIND_QEMU for $CURRENT_ARCH"
            return 0
        fi
        _rdb_ref_out="$grind_tmp/diff_ref.out"
        if ! grind_run_guest 60 "$GRIND_QEMU" "$_rdb_bin" >"$_rdb_ref_out" 2>&1; then
            grind_fail "$_rdb_suite" "$_rdb_label reference (GRIND_QEMU) wrapper exited non-zero"
            rm -f "$_rdb_ref_out"
            return 1
        fi
        _rdb_fail=0
        # shellcheck disable=SC2086
        for _rdb_eng in $_rdb_engines; do
            case "$_rdb_eng" in
                INTERP) _rdb_wrap="$GRIND_INTERP" ;;
                DBT)    _rdb_wrap="$GRIND_DBT" ;;
            esac
            _rdb_dbt_out="$grind_tmp/diff_dbt.out"
            if ! grind_run_guest 60 "$_rdb_wrap" "$_rdb_bin" >"$_rdb_dbt_out" 2>&1; then
                grind_fail "$_rdb_suite" "$_rdb_label $_rdb_eng wrapper exited non-zero"
                _rdb_fail=1
            elif ! cmp -s "$_rdb_ref_out" "$_rdb_dbt_out"; then
                grind_fail "$_rdb_suite" "$_rdb_label $_rdb_eng vs GRIND_QEMU output mismatch"
                _rdb_fail=1
            fi
            rm -f "$_rdb_dbt_out"
        done
        rm -f "$_rdb_ref_out"
        if [ "$_rdb_fail" -ne 0 ]; then
            return 1
        fi
        grind_pass "$_rdb_suite" "$_rdb_label QEMU-oracle differential OK"
        return 0
    fi
    # No QEMU oracle with GRIND_ALLOW_NO_ORACLE=1: interp-vs-dbt only.
    if [ -z "${GRIND_QEMU:-}" ] && [ "${GRIND_ALLOW_NO_ORACLE:-0}" != "1" ]; then
        grind_skip "$_rdb_suite" "GRIND_QEMU oracle missing for $CURRENT_ARCH (GAP without independent oracle; set GRIND_ALLOW_NO_ORACLE=1 for interp-vs-dbt only)"
        return 0
    fi
    if [ -z "${GRIND_INTERP:-}" ] || [ -z "${GRIND_DBT:-}" ] || [ "${GRIND_INTERP}" = "${GRIND_DBT}" ]; then
        grind_skip "$_rdb_suite" "differential soak requires distinct GRIND_INTERP and GRIND_DBT wrappers for $CURRENT_ARCH (no external oracle)"
        return 0
    fi
    _rdb_ref_out="$grind_tmp/diff_ref.out"
    _rdb_dbt_out="$grind_tmp/diff_dbt.out"
    if ! grind_run_guest 60 "$GRIND_INTERP" "$_rdb_bin" >"$_rdb_ref_out" 2>&1; then
        grind_fail "$_rdb_suite" "$_rdb_label interp wrapper exited non-zero"
        rm -f "$_rdb_ref_out" "$_rdb_dbt_out"
        return 1
    fi
    if ! grind_run_guest 60 "$GRIND_DBT" "$_rdb_bin" >"$_rdb_dbt_out" 2>&1; then
        grind_fail "$_rdb_suite" "$_rdb_label dbt wrapper exited non-zero"
        rm -f "$_rdb_ref_out" "$_rdb_dbt_out"
        return 1
    fi
    if ! cmp -s "$_rdb_ref_out" "$_rdb_dbt_out"; then
        grind_fail "$_rdb_suite" "$_rdb_label interp vs dbt output mismatch"
        rm -f "$_rdb_ref_out" "$_rdb_dbt_out"
        return 1
    fi
    rm -f "$_rdb_ref_out" "$_rdb_dbt_out"
    grind_pass "$_rdb_suite" "$_rdb_label interp-vs-dbt differential OK (no external oracle)"
    return 0
}

# Foreign-arch upstream qualification (RTS-R3-1).
#
# An unwrapped host `make check` must never qualify a foreign translator:
# with --arch all the same host result would otherwise be recorded once per
# foreign repo under CURRENT_ARCH. Foreign jobs therefore require an
# explicit target-aware adapter (UPSTREAM_CHECK_ADAPTER, an executable)
# that runs the upstream suite for that target with the selected engine,
# guest artifacts, and execution wrapper. Without an adapter the suite is
# SKIPped, never passed; unwrapped `make check` is reserved for --arch host.
#
# Adapter contract: "$UPSTREAM_CHECK_ADAPTER" <arch> <upstream_dir> with
# GRIND_INTERP/GRIND_DBT/GRIND_QEMU wrappers, GRIND_CC/GRIND_CXX compilers,
# GRIND_RT_BIN/GRIND_HL_BIN binaries, and GRIND_BACKEND in the environment.
# Exit 0 qualifies the foreign arch; nonzero fails it.
run_upstream_adapter_check() {
    _up_adapter="${UPSTREAM_CHECK_ADAPTER:-}"
    if [ -z "$_up_adapter" ] || [ ! -x "$_up_adapter" ]; then
        grind_skip "upstream-check" "foreign arch $CURRENT_ARCH needs executable UPSTREAM_CHECK_ADAPTER (target-aware upstream test adapter); unwrapped host 'make check' refused"
        return 0
    fi
    if GRIND_INTERP="${GRIND_INTERP:-}" GRIND_DBT="${GRIND_DBT:-}" \
        GRIND_QEMU="${GRIND_QEMU:-}" GRIND_CC="${GRIND_CC:-}" GRIND_CXX="${GRIND_CXX:-}" \
        GRIND_RT_BIN="${GRIND_RT_BIN:-}" GRIND_HL_BIN="${GRIND_HL_BIN:-}" \
        GRIND_BACKEND="$BACKEND" \
        timeout --kill-after=30s 1800s "$_up_adapter" "$CURRENT_ARCH" "$UPSTREAM_CHECK_DIR" \
        >"$grind_tmp/upstream.log" 2>&1; then
        grind_pass "upstream-check" "$_up_adapter $CURRENT_ARCH passed"
    else
        grind_fail "upstream-check" "$_up_adapter $CURRENT_ARCH failed (see $grind_tmp/upstream.log)"
    fi
    rm -f "$grind_tmp/upstream.log"
}

run_weekly_soak() {
    echo "== Grind weekly [$CURRENT_ARCH]: Csmith/Yarpgen soak + upstream check (host make check / foreign adapter) =="
    _cc="${GRIND_CC:-}"
    _cxx="${GRIND_CXX:-}"
    if want_suite csmith; then
    if command -v csmith >/dev/null 2>&1 && grind_has_compiler "$_cc"; then
        _cinc="${CSMITH_INCLUDE:-/usr/include/csmith}"
        if [ ! -f "$_cinc/csmith.h" ]; then
            grind_skip "csmith" "csmith.h not found in '$_cinc'"
        else
            _csrc="$grind_tmp/csmith_${CURRENT_ARCH}.c"
            _cbin="$grind_tmp/csmith_${CURRENT_ARCH}"
            if timeout --kill-after=30s 60s csmith --seed "${CSMITH_SEED:-1}" > "$_csrc" 2>/dev/null; then _cs_gen_rc=0; else _cs_gen_rc=$?; fi
            if [ "$_cs_gen_rc" -eq 124 ] || [ "$_cs_gen_rc" -eq 137 ]; then grind_fail "csmith" "seed=${CSMITH_SEED:-1} generation timed out"; rm -f "$_csrc" "$_cbin"
            elif [ "$_cs_gen_rc" -ne 0 ]; then grind_fail "csmith" "seed=${CSMITH_SEED:-1} generation failed with csmith"; rm -f "$_csrc" "$_cbin"
            elif grind_run_compiler "$_cc" -ffp-contract=off -O1 -I"$_cinc" "$_csrc" -o "$_cbin" -lm >/dev/null 2>&1; then run_differential_binary "csmith" "seed=${CSMITH_SEED:-1}" "$_cbin" || true; rm -f "$_csrc" "$_cbin"
            else _cs_cc_rc=$?; rm -f "$_csrc" "$_cbin"
                if [ "$_cs_cc_rc" -eq 124 ] || [ "$_cs_cc_rc" -eq 137 ]; then grind_fail "csmith" "seed=${CSMITH_SEED:-1} compilation timed out with $_cc"; else grind_fail "csmith" "seed=${CSMITH_SEED:-1} compilation failed with $_cc"; fi
            fi
        fi
    else
        grind_skip "csmith" "csmith or cross-compiler ($_cc) not installed"
    fi
    fi

    if want_suite yarpgen; then
    if command -v yarpgen >/dev/null 2>&1; then
        _ydir="$grind_tmp/yarpgen_${CURRENT_ARCH}"
        mkdir -p "$_ydir"
        if timeout --kill-after=30s 120s yarpgen --seed="${YARPGEN_SEED:-1}" -o "$_ydir" >/dev/null 2>&1; then _yg_rc=0; else _yg_rc=$?; fi
        if [ "$_yg_rc" -eq 124 ] || [ "$_yg_rc" -eq 137 ]; then grind_fail "yarpgen" "yarpgen --seed=${YARPGEN_SEED:-1} timed out"
        elif [ "$_yg_rc" -ne 0 ]; then grind_fail "yarpgen" "yarpgen --seed=${YARPGEN_SEED:-1} failed"
        else
            set -- "$_ydir"/*.c
            if [ -f "$1" ]; then
                if ! grind_has_compiler "$_cc"; then
                    grind_skip "yarpgen" "C compiler '$_cc' for $CURRENT_ARCH not on PATH"
                else
                    # shellcheck disable=SC2086
                    if grind_run_compiler "$_cc" -ffp-contract=off -O1 "$@" -o "$_ydir/yarp_bin" -lm >/dev/null 2>&1; then
                        run_differential_binary "yarpgen" "seed=${YARPGEN_SEED:-1}" "$_ydir/yarp_bin" || true
                    else
                        _yg_cc_rc=$?
                        if [ "$_yg_cc_rc" -eq 124 ] || [ "$_yg_cc_rc" -eq 137 ]; then
                            grind_fail "yarpgen" "seed=${YARPGEN_SEED:-1} C compilation timed out with $_cc"
                        else
                            grind_fail "yarpgen" "seed=${YARPGEN_SEED:-1} C compilation failed with $_cc"
                        fi
                    fi
                fi
            elif set -- "$_ydir"/*.cpp && [ -f "$1" ]; then
                if ! grind_has_compiler "$_cxx"; then
                    grind_skip "yarpgen" "C++ compiler '$_cxx' for $CURRENT_ARCH not on PATH"
                else
                    # shellcheck disable=SC2086
                    if grind_run_compiler "$_cxx" -ffp-contract=off -O1 "$@" -o "$_ydir/yarp_bin" -lm >/dev/null 2>&1; then
                        run_differential_binary "yarpgen" "seed=${YARPGEN_SEED:-1}" "$_ydir/yarp_bin" || true
                    else
                        _yg_cxx_rc=$?
                        if [ "$_yg_cxx_rc" -eq 124 ] || [ "$_yg_cxx_rc" -eq 137 ]; then
                            grind_fail "yarpgen" "seed=${YARPGEN_SEED:-1} C++ compilation timed out with $_cxx"
                        else
                            grind_fail "yarpgen" "seed=${YARPGEN_SEED:-1} C++ compilation failed with $_cxx"
                        fi
                    fi
                fi
            else
                grind_fail "yarpgen" "yarpgen produced no .c or .cpp files in $_ydir"
            fi
        fi
    else
        grind_skip "yarpgen" "yarpgen not installed (fixed-seed soak not run)"
    fi
    fi

    if want_suite upstream-check; then
    if [ -n "${UPSTREAM_CHECK_DIR:-}" ] && [ -f "${UPSTREAM_CHECK_DIR}/Makefile" ]; then
        if [ "$CURRENT_ARCH" = "host" ]; then
            if timeout --kill-after=30s 1800s make -C "$UPSTREAM_CHECK_DIR" check >"$grind_tmp/upstream.log" 2>&1; then
                grind_pass "upstream-check" "make -C $UPSTREAM_CHECK_DIR check passed"
            else
                grind_fail "upstream-check" "make -C $UPSTREAM_CHECK_DIR check failed"
            fi
            rm -f "$grind_tmp/upstream.log"
        else
            run_upstream_adapter_check
        fi
    else
        grind_skip "upstream-check" "UPSTREAM_CHECK_DIR not set (point at guest source tree for upstream make check)"
    fi
    fi
}
