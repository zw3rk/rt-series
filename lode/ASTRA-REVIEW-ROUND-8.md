# Astra Clean-Context Multi-Subagent Defect Analysis — Round 8

- **Date**: 2026-12-27
- **Auditors**: 6 focused clean-context read-only `codex#gpt-6.3-astra` lanes (S1a `i686rt`, S1b `a32rt`, S2 `rvrt`/`ppc32rt`/`ppc64rt`, S3a `mips32/64`/`loongarch64`, S3b `sparc32/64`/`s390x`, S4 `rt-series`)
- **Total Verified Findings**: **31**

---

## Lane S1a — `i686rt` (5 Findings)

**Round 8 — five verified mismatches** across six files.

| File:line | Mismatch | Suggested fix |
|---|---|---|
| `src/os/sys_time_conv.c:186` | `time64` reads all 64 bits of `tv_nsec`. Linux i386 ignores the upper 32 padding bits. [Kernel](https://github.com/torvalds/linux/blob/v6.12/kernel/time/time.c#L824-L844) | Mask with `UINT32_MAX` before widening. |
| `src/os/sys_time_conv.c:37,52` | Legacy `timespec`/`timeval` seconds saturate instead of truncating to 32 bits. This is an intentional ABI divergence. [Kernel](https://github.com/torvalds/linux/blob/v6.12/kernel/time/time.c#L879-L887) | Preserve the low 32 bits. |
| `src/os/sys_stat.c:636` | `fstat64(-1, NULL)` returns `-EFAULT`; Linux validates the descriptor first and returns `-EBADF`. [Kernel](https://github.com/torvalds/linux/blob/v6.12/fs/stat.c#L605-L614) | Perform `fstat` before validating the output pointer. |
| `src/rt32/rt32_elf32.c:205,466` | `AT_BASE` includes the interpreter's lowest page-aligned virtual address. Linux supplies the relocation bias alone. [Kernel](https://github.com/torvalds/linux/blob/v6.12/fs/binfmt_elf.c#L638-L641) | Track mapping start and relocation bias separately. |
| `src/rt32/rt32_stack32.c:103–106` | A failed or short random read produces deterministic `AT_RANDOM` bytes. Linux supplies 16 random bytes. [Kernel](https://github.com/torvalds/linux/blob/v6.12/fs/binfmt_elf.c#L200-L207) | Retry interrupted/partial reads and fail stack setup on unrecoverable failure. |

Static review only. The six-file limit excluded the `termios` implementation and central errno translation table. No files changed.

---

## Lane S1b — `a32rt` (5 Findings)

**Round 8 — five verified mismatches.**

| File:line | Mismatch and suggested fix |
|---|---|
| `src/signals_frame.c:61-62` | **VFP layout.** `fpexc` is at offset 268 instead of 272. Insert four bytes of padding after `fpscr` and reduce trailing padding accordingly. [Linux layout](https://codebrowser.dev/linux/linux/arch/arm64/kernel/signal32.c.html#23) |
| `src/signals_frame.c:268,288-294` | **`rt_sigreturn`.** Accepts misaligned SP and invalid VFP headers. Require eight-byte SP alignment and valid VFP magic/size, delivering guest `SIGSEGV` on malformed frames. [Linux ARM](https://codebrowser.dev/linux/linux/arch/arm/kernel/signal.c.html#217) |
| `src/signals_frame.c:277-284` | **Alternate stack restoration.** Ignores guest edits to `uc_stack` and restores only private autodisarm metadata. Restore from `uc.uc_stack` using Linux semantics. [Linux ARM](https://codebrowser.dev/linux/linux/arch/arm/kernel/signal.c.html#240) |
| `src/os/os_sys_fork_time.c:793-794` | **`F_GETLK` narrowing.** Blindly truncates host 64-bit lock offsets and lengths. Return `-EOVERFLOW` for oversized starts and clamp oversized lengths to `INT32_MAX` under Linux compat semantics. [Linux fcntl](https://codebrowser.dev/linux/linux/fs/fcntl.c.html#734) |
| `src/stack32.c:140-143` | **`AT_RANDOM`.** A failed or short `getrandom()` produces deterministic bytes. Retry interrupted/partial reads and fail startup if 16 random bytes cannot be obtained. [Linux ELF loader](https://codebrowser.dev/linux/linux/fs/binfmt_elf.c.html#225) |

**Scope:** Six repository files inspected. `src/rt32/` is absent in this checkout, so I used the corresponding top-level signal and stack sources. `mmap2` and 64-bit syscall argument dispatch remain unverified. Static review only.

---

## Lane S2 — `rvrt` / `ppc32rt` / `ppc64rt` (6 Findings)

## Round 8 — 6 verified mismatches

| Severity | Location | Finding and suggested fix |
|---|---|---|
| High | `ppc32rt/src/os/signals.c:279,637` | Handler entry and `rt_sigreturn` both treat `r1` as the frame address. Linux reserves an additional 80 bytes for the caller frame. Set `r1 = frame - 80`, save the backchain, and restore from `r1 + 80`. [Kernel](https://codebrowser.dev/linux/linux/arch/powerpc/kernel/signal_32.c.html#807) |
| High | `ppc32rt/src/os/signals.c:331–390` | `rt_sigreturn` ignores saved `uc_stack`. Handler changes to the alternate stack survive return incorrectly. Restore it using Linux-compatible `restore_altstack` semantics. [Kernel](https://codebrowser.dev/linux/linux/arch/powerpc/kernel/signal_32.c.html#1176) |
| High | `ppc64rt/src/os/sigframe.c:363–367,395–400` | Restoration requires a canonical `v_regs` pointer and unconditionally reloads VMX/VSX state. Linux honors the supplied pointer and `MSR_VEC`/`MSR_VSX` validity bits. Follow those rules and clear inactive state. [Kernel](https://codebrowser.dev/linux/linux/arch/powerpc/kernel/signal_64.c.html#390) |
| High | `ppc64rt/src/run/load.c:443–455,626–643` | ELFv1 startup requires a readable 24-byte descriptor and silently retains the descriptor address as PC on failure. Linux startup reads only entry and TOC. Use a dedicated 16-byte startup decoder and reject failed resolution. [Kernel](https://github.com/torvalds/linux/blob/master/arch/powerpc/kernel/process.c) |
| Medium | `rvrt/src/linux/metadata.c:283–289` | `utimensat` rejects `AT_EMPTY_PATH` with `EINVAL` and empty paths with `ENOENT`. Support descriptor-based timestamp updates for both syscall variants. [Linux ABI](https://man7.org/linux/man-pages/man2/utimensat.2.html) |
| Medium | `rvrt/src/loader/stack.c:130–139,203–209` | Both RV32 and RV64 auxv tables omit `AT_CLKTCK` (17). Emit the guest `USER_HZ` value, normally 100. [Kernel](https://codebrowser.dev/linux/linux/fs/binfmt_elf.c.html#251) |

**Scope:** Exactly six repository files inspected, including `rvrt/src/aot/format.c`. No verified AOT mismatch found. PPC stat/stat64 and PPC32 ELF loading remain unreviewed under the file cap. Static review only, no runtime tests.

---

## Lane S3a — `mips32rt` / `mips64rt` / `loongarch64rt` (5 Findings)

**Round 8 — five verified mismatches** across six inspected repository files.

| Location | Mismatch and suggested fix |
|---|---|
| `loongarch64rt/src/os/sigframe.c:231–235` | Clears `sc_flags` and emits all three FPU/LSX/LASX records. Linux sets `SC_USED_FP` and saves only the widest live context. Match that selection to preserve handler edits across `sigreturn`. [Linux reference](https://codebrowser.dev/linux/linux/arch/loongarch/kernel/signal.c.html#853) |
| `mips32rt/src/os/syscalls_meta.c:316–320` | O32 `fstatat64` rejects valid `AT_EMPTY_PATH` and `AT_NO_AUTOMOUNT`, then forwards guest flags directly. Accept Linux flags and translate them and `AT_FDCWD` for Darwin. [Linux reference](https://man7.org/linux/man-pages/man2/fstatat.2.html) |
| `mips64rt/src/os/syscalls_stat.c:262–264` | N64/N32 `statx` preserves `STATX_MNT_ID_UNIQUE` (`0x4000`) but leaves `stx_mnt_id` zero unless `0x1000` is set. Copy offset 144 when either bit is present. [Linux reference](https://codebrowser.dev/linux/linux/fs/stat.c.html#303) |
| `mips64rt/src/os/errno_map.h:407–408` | Darwin `EREMOTE` becomes MIPS `ELOOP` (90). MIPS defines `EREMOTE` as **66**. Map it to generic 66. [MIPS UAPI](https://codebrowser.dev/linux/linux/arch/mips/include/uapi/asm/errno.h.html#44) |
| `mips32rt/src/dbt/aot/aot.c:139,180–184` | Writer records `is_be`, but lookup ignores it. Pass expected guest endianness into lookup and reject mismatched or invalid encodings before returning a record. |

Static review only. No runtime tests or separate relocation-reader inspection within the six-file limit.

---

## Lane S3b — `sparc32rt` / `sparc64rt` / `s390xrt` (5 Findings)

**Round 8 — five verified mismatches across six source files.**

| Location | Mismatch and suggested fix |
|---|---|
| `sparc32rt/src/os/syscalls_min.c:152` | Unmapped host errnos pass through unchanged. Linux `ECONNRESET` becomes 104 in `%o0` with carry set, but [SPARC requires 54](https://codebrowser.dev/linux/linux/arch/sparc/include/uapi/asm/errno.h.html). Complete the errno translation table. |
| `sparc64rt/src/os/syscalls_stat.c:148` | Unconditional `/proc/self/exe` substitution makes `lstat` and `lstat64` report executable metadata instead of [symlink metadata](https://man7.org/linux/man-pages/man5/proc_pid_exe.5.html). Handle `AT_SYMLINK_NOFOLLOW` before substitution. |
| `s390xrt/src/os/signals.c:225` | Vector registers are serialized while `uc_flags` remains zero. Set big-endian `UC_VXRS` (`2`) when saving vector state, as required by the [s390 UAPI](https://codebrowser.dev/linux/linux/arch/s390/include/uapi/asm/ucontext.h.html). |
| `s390xrt/src/os/syscall_mem.c:165` | Anonymous mappings accept missing mapping types, while file-backed `MAP_SHARED_VALIDATE` is rejected. Decode and validate `flags & MAP_TYPE` using [Linux semantics](https://codebrowser.dev/linux/linux/mm/mmap.c.html#434). |
| `s390xrt/src/vm/vm64.c:442–474` | Private file mappings leave entire pages beyond EOF accessible as zero-filled anonymous memory. Preserve file extent and raise guest `SIGBUS` on beyond-EOF pages, retaining zero-fill only for the final partial page per [mmap(2)](https://man7.org/linux/man-pages/man2/mmap.2.html). |

Static review only. No runtime tests or modifications. The six-file limit left some requested ABI paths unexamined.

---

## Lane S4 — `rt-series` Verification Tooling & E2E (5 Findings)

## Round 8 — 5 verified findings

1. **High — Failed execution returns success.** `tools/remote_bench_common.sh:29`, `tools/catalogue_payloads.sh:368`  
   Both Perl fallbacks silently return zero when `exec` fails. They also lack hard timeout enforcement.
   - **Repro:** `perl -e 'alarm shift; exec @ARGV' 2 /missing-round8-command; echo $?` → `0`.
   - **Fix:** Require a working timeout implementation or implement supervised execution with explicit exec failure and kill escalation.
   - **Tests:** + successful command returns 0. − missing executable and SIGALRM-ignoring command fail. Regression preserves exit 17.

2. **High — Git qualification continues after failed `cd`.** `tools/catalogue_payloads.sh:245–255`  
   The subshell is the left operand of `||`, suppressing `set -e`. Failed `cd` can leave subsequent Git commands operating in the caller’s directory. Failed commits can also be masked by an existing matching log entry.
   - **Repro:** `set -e; (cd /missing-round8-directory; echo continued) || exit 1` → prints `continued`, returns 0.
   - **Fix:** Explicitly chain every required operation with `&&` or `|| exit 1`.
   - **Tests:** + fresh repository passes. − failed `cd` leaves caller untouched. Regression rejects failed commit with matching prior HEAD.

3. **High — Tool failures masked by successful grep.** `tools/catalogue_payloads.sh:265,267,315,331,334`  
   `readelf`, `nm`, and `objdump` can emit matching partial output, then fail, while the pipeline succeeds.
   - **Repro:** `(printf 'ELF\n'; exit 7) | grep -q ELF; echo $?` → `0`.
   - **Fix:** Capture producer output with checked status before matching it.
   - **Tests:** + matching output with exit 0. − matching output with exit 7. Regression rejects missing markers.

4. **Medium — Malformed duplicate CRC record accepted.** `tools/remote_bench_common.sh:154–157`  
   `/^BENCH /` recognizes only a literal space. A tab-separated malformed record bypasses validation and can evade the extraction checks.
   - **Repro:** Prepend `BENCH\tcoremark us=1 ops_sec=1 crc=0xBAD PASS` (literal tab) to valid smoke output. `parse_and_print` returns `ALL_PASS`.
   - **Fix:** Recognize candidate records with `$1 == "BENCH"`, then enforce the existing strict format.
   - **Tests:** + both accepted CoreMark CRCs. − malformed tab-separated duplicate. Regression rejects ordinary duplicates and full/smoke mismatches.

5. **Medium — Native E2E accepts contradictory failure diagnostics.** `tests/e2e/run.py:80–84`  
   `contract()` merges stdout and stderr and checks only marker presence. Explicit failure diagnostics can coexist with a passing result.
   - **Repro:** `contract("x", "/bin/sh", [b"G02-I686 OK"], "-c", "echo G02-I686 OK; echo FAIL >&2")` → `PASS`.
   - **Fix:** Validate streams separately, allow known diagnostics explicitly, and reject failure records.
   - **Tests:** + clean markers. − markers accompanied by `FAIL` on stderr. Regression rejects missing markers and nonzero exits.

**Verification:** Inspected only the six requested files. Reproduced all five behaviors using bounded shell probes and isolated Python functions. No repository changes or full guest/container runs.
