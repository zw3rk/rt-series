# Astra Clean-Context Multi-Subagent Defect Analysis — Round 9

- **Date**: 2026-12-27
- **Auditors**: 6 focused clean-context read-only `codex#gpt-6.3-astra` lanes (S1a `i686rt`, S1b `a32rt`, S2 `rvrt`/`ppc32rt`/`ppc64rt`, S3a `mips32/64`/`loongarch64`, S3b `sparc32/64`/`s390x`, S4 `rt-series`)
- **Total Verified Findings**: **31**

---

## Lane S1a — `i686rt` (5 Findings)

**Round 9 — five findings from six files reviewed.**

| Severity | Location | Bug and suggested fix |
|---|---|---|
| High | `src/dbt/engine.c:421–438,626–645` | A concurrent flush between cache synchronization or generation validation and epoch sampling can stamp stale code with the new IBTC epoch. Capture the epoch before validation and retry if it changes before publication. |
| High | `src/os/clone.c:555–556` | `exit_group` calls `_exit()` after walking only the caller’s robust list. Sibling-owned process-shared robust mutexes can remain locked indefinitely. Retire peers and complete their robust-list cleanup before terminating. |
| High | `src/dbt/engine.c:254–255` | Darwin’s fork child destroys and reinitializes a JIT mutex potentially held by a vanished sibling. Destroying a locked mutex is undefined behavior. Coordinate ownership through fork prepare/parent/child handlers. |
| Medium | `src/os/clone.c:376,399` | `base + hps` wraps to zero on the final guest host-page range because both operands are `uint32_t`. This breaks A2 robust-futex protection handling. Compute the exclusive end in `uint64_t`. |
| Medium | `src/dbt/aot/aot.c:284–298` | CRC-valid records with out-of-range fault-site offsets are accepted. Validate instruction offsets and sequence bounds against `code_len` before publishing any outputs. |

Static review only. Six source files inspected, no changes or tests run.

---

## Lane S1b — `a32rt` (5 Findings)

### Round 9 — Five findings

| Severity | Location | Bug and suggested fix |
|---|---|---|
| High | `src/dbt/dbt_jit_query.c:426–436` | **Execution lease race.** Compilation releases the JIT lock before acquiring the reader lease. A concurrent reset can recycle `snap.code` in that gap. Acquire the lease before unlocking or revalidate the snapshot and retry. |
| High | `src/dbt/dbt_aot_cache.c:517–530` | **Incorrect relocation.** The loader rebases every matching `MOVZ`/`MOVK` constant in the guest address range, including ordinary integer literals. Serialize explicit relocation records and patch only recorded addresses. |
| High | `src/dbt/dbt_aot_cache.c:553–566` | **Partial AOT installation survives failure.** With `allow_reloc=true`, malformed or truncated caches leave previously installed blocks active. Validate the entire stream before publishing or roll back installed blocks on failure. |
| High | `src/os/os_sys_thread_sig.c:232–248` | **Leader exit kills sibling threads.** Guest `exit` falls through to `SYS_exit_group` when `is_thread_clone` is false, even with live siblings. Implement thread-only termination for the initial thread too. |
| Medium | `src/os/os_sys_fork_time.c:824–829` | **Missing Darwin robust-futex wake.** Owner death sets `FUTEX_OWNER_DIED` but wakes waiters only on Linux. Invoke `a32_backend_darwin_futex_wake()` on Darwin, as the clear-child-TID path already does. |

Static review of exactly six source files. No runtime tests or modifications.

---

## Lane S2 — `rvrt` / `ppc32rt` / `ppc64rt` (6 Findings)

**Round 9 — six findings across six source files.** Static review only, with no builds or runtime tests.

| # | Location | Bug and suggested fix |
|---|---|---|
| 1 | `rvrt/src/runtime/scheduler.c:518–535` | Discarding a blocked ticket with an unacknowledged native hook leaves `native_hook_pending` outstanding indefinitely. Reject discard with `EBUSY` until acknowledgement. |
| 2 | `ppc32rt/src/dbt/cache.c:815–824` | A four-byte store at `0xfffffffc` produces an exclusive end of `2^32`, which narrows to zero and skips invalidation. Change `>` to `>=` for the full-flush fallback. |
| 3 | `ppc32rt/src/dbt/cache.c:484–492` | After unlocked snapshot verification, lookup accepts a replacement block at the same PC without verifying its snapshot. Check installation identity and retry if it changed. |
| 4 | `ppc32rt/src/os/threads.c:608–649` | Clone publishes guest TIDs and `*out_child` before allocation and `pthread_create` succeed. Failure leaves stale TIDs and a dangling output pointer. Defer publication until creation succeeds, synchronizing child startup. |
| 5 | `ppc64rt/src/dbt/cache.c:107–110` | The capacity check computes `offset + nbytes` with wrapping unsigned arithmetic. Validate `offset <= capacity` and `nbytes <= capacity - offset` before advancing the frontier. |
| 6 | `ppc64rt/src/os/syscalls_p4_futex.c:319–323` | The parent waiter rereads the original futex after requeue changes its address at line 401. Changing the old word can incorrectly complete the wait. Remove the post-enqueue value comparison and rely on explicit wake, timeout, or interruption. |

No verified defect in `rvrt/src/aot/relocate.c`. Reader, writer, and restart-frame implementations remain outside the six-file limit.

---

## Lane S3a — `mips32rt` / `mips64rt` / `loongarch64rt` (5 Findings)

**Round 9 — five findings from exactly six files.**

1. **High** — `loongarch64rt/src/os/clone.c:155,569,603` — Linux obtains `SYS_gettid` in the parent before creating the child. Sibling clones receive identical guest TIDs. Obtain the child’s TID inside its entry function and publish it through a handshake.

2. **High** — `mips32rt/src/dbt/dbt.c:312–315` — Invalidation covering the final address-space page wraps the `uint32_t` page counter to zero, causing an infinite loop. Use a `uint64_t` iterator.

3. **High** — `loongarch64rt/src/dbt/dbt_chain.c:47–49` — Concurrent inserts into the same IBTC slot can permanently pair one guest PC with another block’s host pointer. Publish the pair atomically or use a synchronized, versioned publication protocol.

4. **Medium** — `mips64rt/src/os/futex.c:293–299,543–547,576–577` — Darwin discards `val3` for both bitset operations. Disjoint masks can wake each other, and zero masks escape validation. Track per-waiter masks, filter wakes, and reject zero masks.

5. **Medium** — `mips32rt/src/dbt/aot/aot.c:115–125,150–153` — The writer accepts code and site tables, records nonzero lengths, then discards both payloads, contradicting lines 7–11. Serialize the relative site tables and payload offsets, or explicitly restrict the format to metadata.

Static review only. No builds or runtime tests performed.

---

## Lane S3b — `sparc32rt` / `sparc64rt` / `s390xrt` (5 Findings)

**Round 9 — 5 verified findings across 6 files.**

1. **High — `sparc32rt/src/dbt/dbt_cache.c:173–175`** — Arena reset clears `g_arena_published` without restoring RW permissions on non-Apple hosts. The next reservation skips `mprotect` and writes into RX memory. Restore RW before resetting publication state.

2. **High — `sparc32rt/src/dbt/aot/aot_cache.c:184,264–265,290`** — Recording discards `guest_hash`, and loading ignores `hash_fn`. Modified guest code passes warm-cache validation. Persist per-block hashes and verify them before accepting descriptors.

3. **High — `sparc64rt/src/vm/vm64.c:537–542,553`** — Quiescence preparation ignores preemption failures and never waits for parked acknowledgments before permitting the host operation. The big guest lock currently masks this protocol gap. Require confirmed quiescence or abort the transaction.

4. **Medium — `s390xrt/src/os/thread.c:152`, `s390xrt/src/os/futex.c:335`** — A blocked thread-directed signal forces `W_INTR` and returns `-EINTR`. Signal the condition variable and let the existing deliverability check at `futex.c:157` decide.

5. **Medium — `s390xrt/src/os/thread.c:544`** — Non-thread `clone` drops `tls` despite `CLONE_SETTLS`. Pass it through `do_fork` and initialize the child's ACR0/ACR1 as at lines 387–390.

Static review only. No builds or runtime tests performed.

---

## Lane S4 — `rt-series` Harnesses & Verification Tests (5 Findings)

## Round 9 — 5 verified defects

1. **High — `tools/bench_harness.sh:510,552` — Wrong worktree benchmark.** Linux and QEMU hardcode `/p/rt-series/` despite checking the current checkout’s binary. A lane can qualify master’s stale guest.  
   **Fix:** Derive the container path relative to `PROJECTS_DIR`.  
   **Tests:** + Standard checkout. − Renamed worktree with different guest binaries must execute its own copy.

2. **High — `tools/run_grind.sh:404–411,437–461` — Vacuous GCC differential.** Identical QEMU, interpreter and DBT wrappers are accepted. With `GRIND_ALLOW_NO_ORACLE=1`, identical interpreter and DBT wrappers also pass admission.  
   **Fix:** Require distinct engine wrappers and an independent oracle when configured.  
   **Tests:** + Three distinct wrappers. − Duplicate oracle or identical no-oracle engines.

3. **High — `tools/grind_suites.sh:26–36` — Stress verification bypass.** Reproduced `# bogo-ops: 5` followed by `bogo-ops: 0` yielding five operations. `failed: 01` also escapes failure detection.  
   **Fix:** Anchor recognized YAML keys, validate their numeric values and reject conflicting records.  
   **Tests:** Extend `tests/test_harness_regressions.py:396` with commented metrics, zero operations and leading-zero failures.

4. **Medium — `tools/grind_suites.sh:474–489` — Interpreter output discarded.** Both lmbench latency engines redirect to `lm.log`. DBT overwrites interpreter output before the nonempty check, allowing a silent interpreter to pass.  
   **Fix:** Preserve and validate separate logs, as already done for `bw_mmap`.  
   **Tests:** + Both produce measurements. − Either engine exits zero with empty output.

5. **Medium — `tools/run_catalogue.sh:188` — Overbroad ABI normalization.** Reproduced a complete `s390x-invalid` parity matrix passing qualification because every `^s390x` prefix normalizes to `s390x`.  
   **Fix:** Whitelist exact supported ABI aliases.  
   **Tests:** + Canonical and documented aliases. − `s390x-invalid` and `s390xjunk` must leave required tuples missing.

Reviewed only the six requested files. Used focused shell probes and control-flow inspection. No files changed or full translator matrix executed.
