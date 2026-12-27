# `rt-series` + 11 `<arch>rt` Engines — Clean-Context Astra Deep Defect Analysis & Remediation Summary (Rounds 6–10)

- **Date**: 2026-12-27
- **Scope**: `rt-series` umbrella repository + all 11 `<arch>rt` binary translators (`a32rt`, `i686rt`, `mips32rt`, `ppc32rt`, `sparc32rt`, `rvrt`, `loongarch64rt`, `ppc64rt`, `mips64rt`, `sparc64rt`, `s390xrt`)
- **Methodology**: 5 sequential clean-context rounds (Rounds 6–10), each with parallel read-only `codex#gpt-6.3-astra` auditors across rotated subsystems (zero shared history across rounds), followed by 100% remediation with dedicated positive (`+`), negative (`-`), and regression tests, full fleet verification (`make check`, `make check-p3-torture`, `make check-tcg-smoke`, `make test-e2e` `52/52` incl. 3-way `interp == dbt == qemu`, and `make catalogue-smoke` `11/11`), and clean commits per round.

---

## 1. Convergence Ledger (Rounds 6–10)

| Round | Audit Report | Subsystem Focus | Findings Found / Fixed | CRITICAL | `rt-series` S4 Findings | Fleet Verification (`check` + `p3` + `tcg` + `e2e` + `catalogue-smoke`) |
|---|---|---|---:|---:|---:|---|
| **Round 6** | [`ASTRA-REVIEW-ROUND-6.md`](ASTRA-REVIEW-ROUND-6.md) | ALU/flags, x87/SSE/VFP/NEON/PPC64 FP, delay slots, s390x atomics/EX, LASX sigframes, harness rigor | **36 / 36** | 1 → 0 | 10 | **PASS** (`52/52` E2E, `11/11` smoke; caught & fixed `ppc64rt` DBT `FPSCR.FR` divergence) |
| **Round 7** | [`ASTRA-REVIEW-ROUND-7.md`](ASTRA-REVIEW-ROUND-7.md) | String/bit ops, A32 DSP/Thumb-2 BLX, AltiVec/VSX, MIPS/LA64 LL-SC/AMO, SPARC V9 windows/LDSTUB, s390x MVCL/CLCL, torture/TCG builders | **28 / 28** | 0 | 6 | **PASS** (`52/52` E2E, `11/11` smoke; caught & fixed `a32rt` split-PUSH NZCV bug) |
| **Round 8** | [`ASTRA-REVIEW-ROUND-8.md`](ASTRA-REVIEW-ROUND-8.md) | Linux/Darwin syscall UAPI marshaling, custom errno tables, signal frames/`rt_sigreturn`, ELF auxv/ELFv1 `.opd`, VM EOF `SIGBUS`, tooling | **31 / 31** | 0 | 5 | **PASS** (`52/52` E2E, `11/11` smoke first-shot) |
| **Round 9** | [`ASTRA-REVIEW-ROUND-9.md`](ASTRA-REVIEW-ROUND-9.md) | Code-cache/IBTC races, AOT v12 relocation/rollback/hashing, VM quiescence, futex/clone/thread lifecycle, harness/YAML rigor | **31 / 31** | 0 | 5 | **PASS** (`52/52` E2E, `11/11` smoke first-shot) |
| **Round 10** | [`ASTRA-REVIEW-ROUND-10.md`](ASTRA-REVIEW-ROUND-10.md) | `mmap`/`mremap`/`mprotect`/`brk`, `execve`/`vfork`/`CLOEXEC`, `/proc/self/*` synthesis, final E2E/ELF convergence | **29 / 29** | 0 | 3 | **PASS** (`52/52` E2E, `11/11` smoke) |
| **Total** | **5 clean-context rounds** | **Full-stack ISA + DBT + OS/ABI + VM/AOT + Harness** | **155 / 155 (100%)** | **0 open** | **10 → 3** | **All 12 repos 100% green (`dirty=0`)** |

---

## 2. Per-Repository Highlights Across Rounds 6–10

- **`i686rt`** (20 findings fixed): SSE unmasked exact underflow, `FCOMI` invalid flags, `LOCK` zero-count rotate rejection; `MOVS`/`STOS` full-dest validation & negative bit-offset floor division; `time64` nsec mask, legacy time truncation, `fstat64` `EBADF`, `AT_BASE` bias, `AT_RANDOM` retry; IBTC epoch race, `exit_group` sibling robust-list cleanup, Darwin fork JIT mutex, `clone` uint64 wrap, AOT fault-site bounds; `/proc/self/maps` lock snapshot, `brk` shrink rollback, `mremap` mixed-prot shrink, `execve` distinct `EFAULT`/`ENOMEM`/`E2BIG`, dynamic `/proc/self/cmdline`.
- **`a32rt`** (25 findings fixed + split-PUSH NZCV bonus): Thumb `TST` V-flag, IT merge eligibility, `pred_imm` shift UB, NEON/VFP conversion flags; A32 `QADD`/`SSAT`/`USAT`/`SMULW`/`SMLALxy`, Thumb-2 `BLX` `H=1` rejection; VFP sigframe `fpexc` offset 272, `rt_sigreturn` 8-byte SP/VFP validation + `uc_stack`, `F_GETLK` overflow, `AT_RANDOM`; JIT lease race, AOT v12 explicit relocations & atomic rollback, leader thread-only `exit`, Darwin robust-futex wake; `MAP_FIXED` fd pre-validation, `--execfn` `argv[0]` preservation, `CLONE_PARENT_SETTID` parent-only write, `mremap(old_len=0)` shared alias, `/proc/self/maps` file offset/dev/ino.
- **`rvrt`** (4 findings fixed): `utimensat` `AT_EMPTY_PATH`, `AT_CLKTCK=100` in RV32/RV64 auxv; scheduler `EBUSY` on blocked ticket discard with pending native hook; `mremap(old_len=0, MREMAP_MAYMOVE)` shared anonymous aliasing on RV32 & RV64.
- **`ppc32rt`** (12 findings fixed): AltiVec `vmladduhm`, `vmsumubm`/`mbm`, `vaddsws`/`vsubsws`, `vaddcuw`/`vsubcuw`; 80-byte signal caller frame + backchain & `uc_stack` restoration; 4 GiB invalidation wrap, cache replacement verification, deferred clone TID/`*out_child` publication; `CLONE_VM|CLONE_VFORK` shared guest address space, direct relative `readlinkat`, 52-field `/proc/self/stat`.
- **`ppc64rt`** (13 findings fixed): Binary32 FP `fnmadds`/`fnmsubs` rounding order, NaN propagation, `VXIMZ`+`VXSNAN`, post-round overflow, `FR`/`FX` parity across both interpreter and DBT (`emit_fp_vs.c`); VSX `XXINSERTW`/`XXSPLTIB` disambiguation; `sigreturn` guest `v_regs`/`MSR` vector bits & 16-byte ELFv1 startup descriptor; cache capacity overflow check & post-requeue futex wait; in-place `mremap` growth & nonblocking `execve` FIFO `EACCES`.
- **`loongarch64rt`** (9 findings fixed): FMA `rm` encoding + `FMSUB` sign + LSX/LASX FMA, LASX signal-frame 32-byte alignment chain & `SC_USED_FP` widest live context; `AM*` `rd==rj==0` overlap rejection; child Linux TID handshake & versioned atomic IBTC publication; `MAP_FIXED` fd pre-validation, `/proc/self/exe` binary open vs `readlink`, aligned zero-length `mprotect`.
- **`mips32rt`** (9 findings fixed): `BC1` delay-slot `delay_target`; DBT `LL`/`SC` ordering, `SWL`/`SWR` lock ownership, failed `SC` write permission validation; O32 `fstatat64` flag/dirfd translation & AOT endianness validation; 64-bit invalidation page iterator & AOT code/site payload serialization; unrestricted `CLOEXEC` fd enumeration.
- **`mips64rt`** (9 findings fixed): Default-fatal pending signals, `sigreturn` PC double-advance, `NAN2008` integer conversions; `SC`/`SCD` write permission checks; `statx` `STATX_MNT_ID_UNIQUE` mount ID & Darwin `EREMOTE`→MIPS 66; Darwin `val3` futex bitset masks; NULL `argv` termination & unrestricted `CLOEXEC` fd enumeration.
- **`sparc32rt`** (6 findings fixed): Nested delayed control transfers; `LDSTUB` stale `active_cell` removal; complete SPARC custom errno table; arena reset RW restoration & AOT per-block guest hashes; dynamic `execve` argv/envp vectors.
- **`sparc64rt`** (8 findings fixed, incl. **CRITICAL `R6-S3-01`**): `JMPL`/`RETURN` delay-slot host SP balance & nonsequential `nPC` dispatch; SPARC V9 `SAVE`/`RESTORE` CWP direction & per-window `%o` preservation; `lstat` `AT_SYMLINK_NOFOLLOW` before `/proc/self/exe` substitution; confirmed VM quiescence acknowledgments; `brk_cur` preservation across `munmap`/`mremap` & seekable `/proc/self/*` snapshots.
- **`s390xrt`** (13 findings fixed): `CDSG`/`CDS`/`CDSY` aligned atomic CAS & register pairs, cross-thread JIT decoded-cache sync, `EX`/`EXRL` relative base; `MVCL`/`CLCL` pad-byte shift & upper-40-bit length preservation; `UC_VXRS` signal flag, `MAP_TYPE` validation, private file beyond-EOF `SIGBUS`; blocked-signal futex wake & `CLONE_SETTLS` on process clone; `brk` shrink & file-backed `mremap` preservation.
- **`rt-series`** (29 findings fixed): Private grind scratch dir & fd-3 manifest loops, launcher exit propagation, ARM `argv[0]` & 5-CRC validation, ARM ELF `ET_EXEC`/`ET_DYN` + `PT_LOAD` + float-ABI checks, strict TestFloat/stress-ng YAML/lmbench/LA64 LuaJIT checks, strict `Counter`-verified PPC transcripts, Perl timeout supervision, Tier 4 `cd`/binutils checks, relative worktree bench paths, exact `s390x` ABI whitelist, and `30/30` harness regression tests in `tests/test_harness_regressions.py`.

---

## 3. Final Invariants Verified

- **Frozen Header Integrity**: `include/a32host.h` (`A32H_ABI 1.3`) remained byte-identical across all 6 Class-A repos (`rt-series`, `a32rt`, `i686rt`, `mips32rt`, `ppc32rt`, `sparc32rt`, SHA-256 `f3f3aba8695e2cf7c932ce17cd44fb64fd616b6e988c68acaeea561113176cec`).
- **Line-Limit & C11 Discipline**: All first-party `.c`, `.h`, and `.S` files across all 12 repos satisfy the `<= 900`-line ceiling, strict Curated C11 (`-std=c11 -Werror=vla -pedantic -Wall -Wextra -Werror`), and `x18` reservation on AArch64.
- **Boundary & Hygiene**: `/Users/angerman/Projects/zw3rk/hyper-linux` was never modified; zero leftover `rt-*` Docker containers; zero `git push`; all 12 repositories committed cleanly as `Moritz Angermann <moritz@zw3rk.com>` (`dirty=0`).
