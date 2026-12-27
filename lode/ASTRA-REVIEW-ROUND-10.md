# Astra Clean-Context Multi-Subagent Defect Analysis — Round 10 (Final)

- **Date**: 2026-12-27
- **Auditors**: 6 focused clean-context read-only `codex#gpt-6.3-astra` lanes (S1a `i686rt`, S1b `a32rt`, S2 `rvrt`/`ppc32rt`/`ppc64rt`, S3a `mips32/64`/`loongarch64`, S3b `sparc32/64`/`s390x`, S4 `rt-series`)
- **Total Verified Findings**: **29** (0 CRITICAL)

---

## Lane S1a — `i686rt` (5 Findings)

**Round 10 — Five verified findings** from six source files, by static inspection.

1. **High — `src/os/proc.c:148–165`** — `/proc/self/maps` reads regions without holding the VM lock. Concurrent mapping changes overwrite the root context at `src/rt32/rt32_vm.c:176–181`, creating a C11 data race. **Fix:** Snapshot the regions under the VM lock before formatting.

2. **High — `src/rt32/rt32_vm.c:844–850`** — `brk` shrink ignores failure from `rt32_vm_reserve_prot_none()` and commits the smaller break anyway. **Fix:** Preserve the previous break and mappings on failure, following [Linux brk semantics](https://man7.org/linux/man-pages/man2/brk.2.html).

3. **Medium — `src/rt32/rt32_vm_mmap.c:434–440`** — `mremap` rejects an in-place shrink across differently protected VMAs with `EFAULT`. [Linux 6.1](https://github.com/torvalds/linux/blob/v6.1/mm/mremap.c#L914-L935) simply unmaps the discarded tail. **Fix:** Handle non-fixed shrinking before checking uniform source protections.

4. **Medium — `src/os/sys_exec.c:279–286`** — Invalid `argv` or `envp` pointers return `E2BIG` because `marshal_strv()` collapses all failures into `NULL`. [Linux requires `EFAULT`](https://man7.org/linux/man-pages/man2/execve.2.html). **Fix:** Propagate distinct `EFAULT`, `ENOMEM`, and `E2BIG` errors.

5. **Medium — `src/os/proc.c:195–196,340–342`** — `/proc/self/cmdline` silently drops arguments exceeding its 4096-byte buffer, including valid argument lists totaling exactly 4096 bytes. **Fix:** Calculate the required NUL-separated length with overflow checks and allocate accordingly.

No files changed or tests run.

---

## Lane S1b — `a32rt` (5 Findings)

**Round 10 — 5 findings.** Inspected exactly six source files. Static verification only, with Linux ABI references. No runtime tests run.

| Severity | Location | Bug and suggested fix |
|---|---|---|
| High | `src/vm.c:653–673` | Failed `MAP_FIXED` replacement retires existing VMA and Soft-TLB state before mapping succeeds. Validate the backing descriptor before retirement and restore tracking on failure. [Linux mmap implementation](https://codebrowser.dev/linux/linux/mm/mmap.c.html#575) |
| High | `src/main.c:396–397` | With a sysroot and explicit `--execfn`, startup overwrites caller-supplied `argv[0]`. This breaks multicall executable dispatch. Restrict rewriting to the implicit executable-as-argv0 case. [execve(2)](https://man7.org/linux/man-pages/man2/execve.2.html) |
| Medium | `src/os/os_sys_fork_time.c:491–494` | Process `clone` writes `CLONE_PARENT_SETTID` into the child's private address space too. Remove the child-side write and retain the parent-side store at lines 502–504. [clone(2)](https://man7.org/linux/man-pages/man2/clone.2.html) |
| Medium | `src/vm/vm_mremap.c:126–128` | Unconditionally rejects `old_len == 0`. Linux permits duplicating a shareable mapping with `MREMAP_MAYMOVE`. Implement shared-backing alias creation while retaining the original mapping. [mremap(2)](https://man7.org/linux/man-pages/man2/mremap.2.html) |
| Medium | `src/os/os_sys_path.c:432–436` | `/proc/self/maps` hardcodes zero file offset, device and inode for every mapping. Populate these fields from backing metadata, adjusting offsets after VMA splits. [proc_pid_maps(5)](https://man7.org/linux/man-pages/man5/proc_pid_maps.5.html) |

No files modified.

---

## Lane S2 — `rvrt` / `ppc32rt` / `ppc64rt` (6 Findings)

## Round 10 — 6 verified Linux ABI mismatches

1. **High — `ppc64rt/src/os/syscalls_mm_map.c:574`**  
   Growing `mremap` without `MREMAP_MAYMOVE` always returns `ENOMEM`, even when adjacent pages are free. Attempt in-place expansion before requiring relocation. [mremap(2)](https://man7.org/linux/man-pages/man2/mremap.2.html)

2. **High — `ppc32rt/src/os/proc_fork.c:589–592,639`**  
   `CLONE_VM|CLONE_VFORK` uses COW fork with only a 64 KiB stack snapshot. Child writes to private heap or globals disappear. Implement shared guest address-space semantics until exec or exit. [clone(2)](https://man7.org/linux/man-pages/man2/clone.2.html)

3. **High — `ppc64rt/src/os/proc_exec.c:303`**  
   `execve` opens an executable FIFO with blocking `O_RDONLY`, potentially hanging indefinitely. Linux returns `EACCES` for nonregular executables. Open nonblocking and validate with `fstat` before reading. [execve(2)](https://man7.org/linux/man-pages/man2/execve.2.html) · [fifo(7)](https://man7.org/linux/man-pages/man7/fifo.7.html)

4. **Medium — `ppc32rt/src/os/procfs.c:406–419`**  
   Relative `readlinkat` reads `/proc/self/fd/N`, returning the opened object's pathname instead of the symlink target. Regular files incorrectly succeed too. Call `readlinkat` directly. [readlinkat(2)](https://man7.org/linux/man-pages/man2/readlink.2.html)

5. **Medium — `rvrt/src/linux/memory.c:388`**  
   `round_length` rejects zero `old_length` unconditionally. Linux permits `mremap(addr, 0, size, MREMAP_MAYMOVE)` on shareable mappings. Handle this case separately by aliasing the existing backing. [mremap(2)](https://man7.org/linux/man-pages/man2/mremap.2.html)

6. **Medium — `ppc32rt/src/os/procfs.c:189`**  
   `/proc/self/stat` emits 45 fields. Linux defines 52. Append fields 46–52 in ABI order and add a field-count regression. [proc_pid_stat(5)](https://man7.org/linux/man-pages/man5/proc_pid_stat.5.html)

**Scope:** Exactly six source files inspected. Static verification against Linux documentation, including an `awk` field-count check. No runtime tests executed. No additional verified `dup3`/`CLOEXEC` defect found.

---

## Lane S3a — `mips32rt` / `mips64rt` / `loongarch64rt` (5 Findings)

**Round 10 — 5 verified findings across 6 source files.**

| Severity | Location | Bug and suggested fix |
|---|---|---|
| High | `loongarch64rt/src/os/syscalls_mem.c:292,352` | `MAP_FIXED\|MAP_PRIVATE` with `PROT_WRITE` and an invalid positive fd can destroy the existing mapping before failing. Validate every file-backed fd and its read access before replacement. |
| High | `mips64rt/src/os/exec.c:234–249` | NULL `argv` allocates one pointer, fills it with an empty string, and omits the terminating NULL. Vector traversal can read out of bounds, and cleanup leaks the string. Allocate two slots and set `argc = 1`. |
| High | `mips64rt/src/os/exec.c:333–336`, `mips32rt/src/os/proc.c:283–286` | CLOEXEC sweeps silently skip descriptors ≥8192 and ≥65536 respectively. Enumerate all open guest descriptors while preserving runtime-owned descriptors. |
| Medium | `loongarch64rt/src/os/proc.c:302–304` | Opening `/proc/self/exe` returns pathname text instead of executable bytes. Open the guest executable read-only and reserve pathname output for `readlink`. |
| Medium | `loongarch64rt/src/os/syscalls_mem.c:497,545` | Both implementations reject zero-length `mprotect` with `EINVAL`. Linux accepts an aligned address and zero length. Validate alignment first, then return success for zero length. |

Static inspection only. No runtime tests or edits. The six-file limit left `mremap` and `brk` implementations unverified.

---

## Lane S3b — `sparc32rt` / `sparc64rt` / `s390xrt` (5 Findings)

**Round 10 — five verified ABI mismatches across six files.**

| Location | Finding | Suggested fix |
|---|---|---|
| `s390xrt/src/os/syscall_mem.c:213` | `brk` rejects every shrink because `brk_base` doubles as the current break. [Linux permits shrinking](https://man7.org/linux/man-pages/man2/brk.2.html). | Separate the initial and current break. Release discarded pages. |
| `s390xrt/src/os/syscall_mem.c:291,299` | `mremap` creates anonymous pages when growing or relocating file-backed mappings, losing file contents and sharing semantics. | Preserve the backing object, offset and sharing mode throughout [remapping](https://man7.org/linux/man-pages/man2/mremap.2.html). |
| `sparc64rt/src/os/guest_run_sysmem.c:473,671,820` | `munmap` and `mremap` silently change `brk_cur` when touching the heap tail. Linux maintains the program break independently. | Remove these three `brk_cur` updates. |
| `sparc64rt/src/os/guest_proc.c:443,462` | Synthetic `/proc/self/maps` or `cmdline` can hang during open. The writer fills a [blocking pipe](https://man7.org/linux/man-pages/man7/pipe.7.html) before returning its reader. | Use a seekable, memory-backed descriptor or equivalent snapshot. |
| `sparc32rt/src/os/threads_exec.c:29,68` | `execve` rejects 256 short arguments with `E2BIG`. [Linux argument limits](https://man7.org/linux/man-pages/man2/execve.2.html) permit substantially larger vectors. | Grow vectors dynamically and enforce Linux byte and string limits. |

Static verification only. No runtime tests performed. The six-file scope was insufficient to independently establish a fork/CLOEXEC defect.

---

## Lane S4 — `rt-series` Final Convergence Check (3 Findings)

**3 verified defects remain.**

1. **`tests/e2e/run.py:119–124` — Missing native subtests pass.** Both PPC checks accept the `ALL OK` marker alone, omitting all eight subtests. Require the complete expected transcript using `Counter`.
   - **+** Complete transcript. **−** Summary only. **Regression:** Replace one subtest with a duplicate.

2. **`tests/e2e/fixtures.py:135–140` — Invalid ARM executables pass validation.** A 52-byte `ET_REL` ELF with matching float flags passes despite having no program headers. Require executable ELF type, valid EABI version, and a bounded loadable segment.
   - **+** Valid armhf/armel executables. **−** `ET_REL`, truncated ELF. **Regression:** Matching float flags with zero program headers.

3. **`tools/bench_harness.sh:517–518` — Engine-prefix errors are swallowed.** Verified that a failed command substitution leaves `read` returning zero and constructs a translator invocation without engine flags. Capture and check the formatter status separately, then check `read`.
   - **+** Valid DBT/interpreter prefixes. **−** Formatter exits nonzero. **Regression:** Formatter emits partial flags before failing.
