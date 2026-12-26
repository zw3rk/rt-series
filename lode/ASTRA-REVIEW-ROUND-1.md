# i686rt — Round 1 functional and ISA review

**Verdict: Changes required.** The shared ABI header matches exactly, and the source passes the inspected C11 compilation checks. The review identified consequential defects in guest address-space handling, exception precision, TLS, floating-point state, Linux ABI emulation, and test coverage.

| Review detail | Result |
|---|---|
| Repository | `/tmp/rt-astra-r1-i686rt` |
| Revision | `e42a4ff9e9162c01f2b5ad102b342ff8c31435dd` |
| Reference | `/tmp/rt-astra-r1-rt/include/a32host.h` |
| Review mode | Read-only functional correctness and specification compliance |
| Working tree | Clean before and after review |
| Security review | Excluded as requested |

Four subsystem reviewers were launched. The session supported three concurrent subagents, so the fourth started when a slot became available. The host-bridge reviewer returned partial findings before an automatic content filter stopped it. I completed the remaining bridge inspection and cross-checked the reported defects.

## Executive summary

| Severity | Findings |
|---|---:|
| CRITICAL | 2 |
| HIGH | 14 |
| MEDIUM | 18 |
| LOW | 3 |
| **Total** | **37** |

Severity reflects functional consequences. CRITICAL covers loss of the executing guest image or fundamental address-window correctness. HIGH covers incorrect execution, state corruption, hangs, and major ABI incompatibilities. MEDIUM covers narrower semantic defects and unreliable acceptance checks.

Findings are verified through source inspection and specification comparison unless an executed check is explicitly identified.

---

# 1. CRITICAL

### C01 — `execve` tears down the wrong address window

**Location:** `src/rt32/rt32_vm.c:728–760`

`rt32_vm_reset_for_exec()` calls:

```c
(void)munmap((void *)(uintptr_t)I686_LOW_GUARD_SIZE,
             (size_t)(RT32_WINDOW_SIZE - (uint64_t)I686_LOW_GUARD_SIZE));
```

The address omits `ctx->guest_base`.

At the required offset-mode configuration `G = 4 GiB`, the operation addresses the low host range while the previous guest image remains mapped at `G + guest_va`.

The function also retains `[vdso]` bookkeeping at lines 733–738 while clearing `ctx->vdso_base` at line 755.

**Impact:** A successful guest `execve` can inherit stale mappings, inconsistent vDSO records, and an incorrect reservation state. This violates SPEC D4.

**Fix:** Perform teardown relative to `G`, preserve the guest-window reservation with appropriate `PROT_NONE` coverage, and consistently retain or recreate the vDSO. Check every mapping operation.

**Regression:** Execute two different images successively at `G=0` and `G=4 GiB`. Verify that mappings unique to the first image disappear and exactly one vDSO remains.

### C02 — Failed `execve` can resume a discarded guest image

**Location:** `src/os/syscalls.c:749–778`, `src/rt32/rt32_elf32.c:435–461`

The syscall destroys the current mappings before establishing that the replacement executable and its interpreter can load successfully.

An invalid ELF returns `-ENOEXEC` after `guest_regions_teardown(ctx)`. Stack setup can subsequently return `-ENOMEM` after the new image has already replaced the old one.

**Impact:** The engine can attempt to resume the caller at an EIP belonging to an image that no longer exists.

**Fix:** Separate executable validation and resource preparation from image replacement. Preserve the original image until the commit point. If an irreversible failure occurs afterward, terminate the affected execution according to Linux semantics.

**Regression:** Attempt execution of invalid ELF data, an executable with a missing `PT_INTERP`, and an image whose stack setup fails. Verify that recoverable failures leave the original caller executable.

Reference: [Linux execve(2)](https://man7.org/linux/man-pages/man2/execve.2.html).

---

# 2. HIGH

## Host bridge, interpreter and DBT

| ID | Location | Root cause and concrete fix |
|---|---|---|
| H01 | `src/interp/seg.c:348–361`, `src/dbt/emit_exit.c:180–190`, `src/dbt/emit_mov.c:232,765–766` | **DBT accepts invalid FS/GS accesses.** Null FS/GS remain DBT-eligible because the eligibility check assumes emitted code validates them. The emitter only adds the cached base. For example, `64 8B 00` with null FS can read mapped memory instead of raising `#GP(0)`. Non-bridge TLS descriptor bounds are also omitted. Emit runtime selector and descriptor checks, or route affected memory operations through the interpreter. |
| H02 | `src/dbt/emit_sse.c:138–145`, `src/dbt/translate.c:612–621`, `src/dbt/engine.c:381–383`, `src/os/host_bridge.c:429–432` | **SSE stores report read faults.** `MOVUPS [EAX],XMM0` receives a generic zero-initialized fault site without `I686_SITE_STORE`. Recovery consequently reports `A32H_DFAULT_READ`. Record access width, direction and the actual faulting host instruction for every emitted SIMD memory operation. |
| H03 | `src/x86/decode.c:55–58,185–188`, `src/interp/h_branch.c:133–162` | **Code-segment limits and faulting EIP are incorrect.** Linux instruction fetch checks no LDT CS limit. Taken JMP/Jcc instructions commit their target before validating its CS extent. Check every instruction-fetch span and validate taken targets before committing EIP, following `near_call()` at line 173. |
| H04 | `src/interp/h_mov.c:507–519`, `src/interp/interp.c:579–590`, `src/dbt/engine.c:691–702` | **POPAD leaves partially committed registers after a fault.** A successful first pop changes EDI even if the following ESI load faults. Linux rollback restores ESP, EBP and flags only. Stage the seven register values, advance over the saved ESP slot, then publish the completed result. |
| H05 | `src/interp/h_sse_internal.h:146–150`, `src/interp/h_sse.c:161–167,587–592` | **Repeated unmasked SSE exceptions disappear.** `raised = current & ~entry` loses an exception when its sticky bit was already set. With MXCSR `0x1d84`, `DIVSS 1.0/0.0` can commit infinity despite unmasked divide-by-zero. Track exceptions raised by the current operation separately, merge sticky bits, and test masks before destination commit. |

ISA references: [MOV](https://www.felixcloutier.com/x86/mov), [Jcc](https://www.felixcloutier.com/x86/jcc), [POPAD](https://www.felixcloutier.com/x86/popa:popad), [LDMXCSR](https://www.felixcloutier.com/x86/ldmxcsr).

## Linux ABI and virtual memory

| ID | Location | Root cause and concrete fix |
|---|---|---|
| H06 | `src/os/sigframe_i386.h:46–65`, `src/os/signals_i386.c:173–200,521–541` | **Linux FP signal-frame layout is incorrect.** `xmm_space` starts at `0x90`, while E05 and Linux place it at `0x110`. The 128-byte FXSR x87 register area is missing. Total size still passes because padding compensates. Restore the missing fields, align the FXSR image, populate both required representations and pin offsets with `_Static_assert`. |
| H07 | `src/os/sigframe_i386.h:67–76`, `src/os/signals_i386.c:278–286,317–328,481–484` | **Non-RT signal frames have the wrong size and lose signal-mask bits.** The structure is 112 bytes instead of the specified 732. Its four-byte `fpstate_ptr` replaces the kernel's 624-byte placeholder. Delivery and return also ignore `extramask`. Implement the measured layout and round-trip all 64 mask bits. |
| H08 | `src/rt32/rt32_vm_mmap.c:209–229`, `src/rt32/rt32_vm.c:507–509` | **Failed `mprotect` leaves false guest permissions.** VMA metadata and the page mirror change before host protection succeeds. A rejected writable protection on a read-only shared mapping leaves the guest metadata writable. Stage the change and publish it after success, or roll back both representations on failure. |
| H09 | `src/os/syscalls.c:261–276,865–866`, `src/os/clone.c:510–536`, `src/main.c:348–351,427` | **`exit` and `exit_group` have incorrect thread-group semantics.** Both use `r_exit`. A worker's `exit_group` can terminate only that worker, while the leader's raw `exit` returns from the process entry point and terminates peers. Implement separate thread and group termination paths. |
| H10 | `src/os/sys_thread.c:60–81`, `src/os/clone.c:110–115,166–179`, `src/os/syscalls.c:672–683` | **The multithreaded exec guard misses the main thread.** The main context initially lives separately from the worker registry. A sole worker can pass the sibling check and replace `s_main_ctx` before the requested pathname is validated. Include every live context in the check and delay registry changes until successful image replacement. |
| H11 | `src/os/clone.c:373–425`, `src/os/sys_pass.c:399–405` | **Robust futex owner-death processing is incorrect.** Recovery retains the old owner TID, retries CAS without rechecking ownership, and wakes only private Linux waiters. Revalidate ownership on each retry, construct `(old & FUTEX_WAITERS) \| FUTEX_OWNER_DIED`, and wake the appropriate waiter namespace. |
| H12 | `src/os/syscalls.c:73–75,106–112,120,846`, `src/os/backend_darwin_io.c:127–139` | **Darwin errno values reach Linux guests unchanged.** A nonblocking read can return Darwin `-35` for `EAGAIN`, while Linux i386 expects `-11`. Introduce a centralized host-to-Linux errno conversion at host syscall boundaries. Keep already encoded guest errors separate. |
| H13 | `src/os/sys_misc_internal.h:215–220`, `src/os/sys_misc_conv.c:41–60`, `src/os/sys_misc.c:438–463` | **x86_64 Linux epoll packing uses the AArch64 data offset.** The header selects a 12-byte host event with data at offset four, but both conversions access offset eight. Event cookies are truncated or mixed between records. Use the platform-specific offset and stride together, preferably derived from native `offsetof` and `sizeof`. |
| H14 | `src/os/backend_linux_sys.c:453–484`, `src/os/backend_darwin_net.c:503–531`, `src/vm/vm32.c:370–415` | **Timed futex waits use incorrect clock conventions.** Linux `FUTEX_WAIT_BITSET` expects an absolute deadline. The backend passes relative durations or converts absolute values to relative ones. Darwin truncates positive sub-microsecond intervals to zero, which means an indefinite wait. Preserve absolute Linux deadlines, convert relative waits using the selected clock, and round Darwin intervals upward with explicit zero-timeout handling. |

The repository's own `experiments/E05-fpstate/FINDINGS.md:60–65` independently establishes the expected FP and signal-frame offsets for H06–H07.

Supporting references: [Linux i386 signal context](https://github.com/torvalds/linux/blob/master/arch/x86/include/uapi/asm/sigcontext.h), [mprotect(2)](https://man7.org/linux/man-pages/man2/mprotect.2.html), [raw exit](https://man7.org/linux/man-pages/man2/_exit.2.html), [exit_group](https://man7.org/linux/man-pages/man2/exit_group.2.html), [Linux robust futex implementation](https://github.com/torvalds/linux/blob/master/kernel/futex/core.c#L1005-L1059), [Darwin errno](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/errno.h#L127), [Linux errno](https://github.com/torvalds/linux/blob/master/include/uapi/asm-generic/errno-base.h#L13), [Linux epoll UAPI](https://github.com/torvalds/linux/blob/master/include/uapi/linux/eventpoll.h), [FUTEX_WAIT_BITSET](https://man7.org/linux/man-pages/man2/FUTEX_WAIT_BITSET.2const.html), [XNU wait deadlines](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/sys_ulock.c#L678-L701).

---

# 3. MEDIUM

## x86 instruction semantics and bridge state

| ID | Location | Root cause and concrete fix |
|---|---|---|
| M01 | `src/interp/h_branch.c:214–242,260–269` | **LOOP and JCXZ fail 16-bit target wrapping.** In `CS.D=0`, `EIP=0xfffc`, `CX=2`, `E2 04` produces `0x10002` instead of `0x0002`. Apply effective operand-size truncation and CS validation before committing the counter and target. |
| M02 | `src/interp/h_mov.c:475–481` | **POP memory destinations can validate the wrong segment.** `POP [ESP]` computes an SS-relative address but checks DS when no override exists. Use `x86_ea_seg(insn)` for destination validation. |
| M03 | `src/interp/h_mov.c:335–346` | **XLAT bypasses segment validation.** It reads directly from the computed address without `i686_seg_check_data()`. This misses null selectors, segment limits and bridge read checks. Validate the selected segment and one-byte extent before accessing memory. |
| M04 | `src/interp/h_seg.c:233–247,272–276` | **Direct far transfers reject valid selectors.** The shared code-target validator requires RPL exactly three for nonconforming code. A direct far JMP to the DPL3 code descriptor through selector `0x20` is valid at CPL3. Apply transfer-specific privilege checks and normalize the loaded CS RPL to CPL. |
| M05 | `src/interp/h_seg.c:348–354` | **IRET overwrites protected EFLAGS bits.** The implementation replaces EFLAGS wholesale, allowing incorrect IF changes and clearing upper flags during IRETW. Merge the popped value into materialized entry flags using operand-size and CPL/IOPL-dependent writable masks. |
| M06 | `src/x86/decode.c:261–264,794–798`, `src/interp/h_mov.c:231–246`, `src/dbt/emit_mov.c:711–714` | **Invalid LEA register forms execute.** `8D C0` produces zero in EAX in both engines. Reject `mod=3` for LEA during decoding and deliver `#UD` with the destination and EIP unchanged. |
| M07 | `src/interp/h_x87.c:359,422`, `src/interp/h_x87_env.c:153,176` | **16-bit FRSTOR/FNSAVE validate 108 bytes.** Their operand-size-16 image occupies 94 bytes. The excess check creates false page or segment faults. Derive the checked extent from the effective operand size. |
| M08 | `src/interp/h_x87_env.c:84–90` | **FXSAVE overwrites software-owned bytes.** The 512-byte `memset` clears offsets 464–511, which the architecture reserves for software. Preserve that range and add sentinel assertions to the image test. |
| M09 | `src/interp/h_x87_env.c:29–35,53–60` | **The 14-byte protected-mode x87 environment has incorrect fields.** Offset 10 should contain FDP and offset 12 the data selector. The implementation stores FOP and FDP there. Correct both encoding and decoding using independent 14-byte golden images. |
| M10 | `src/interp/h_x87_env.c:156–161,180–184`, `src/interp/x87.c:364–394` | **FNSAVE/FRSTOR serialize physical register order.** Subtracting TOP before calling the logical ST accessors places physical register zero first. Legacy save images require ST(0) first. Serialize and restore logical `ST(i)` directly, retaining physical tag-word interpretation. Test with nonzero TOP and distinct register values. |
| M11 | `src/interp/h_x87.c:51–55`, `src/interp/h_x87_env.c:44–48`, `tests/unit/test_l5c_cases.c:277–290` | **x87 execution leaves saved instruction/data pointers stale.** A memory FLD does not record its FIP or FDP. FNSTENV subsequently exports old or zero values. Update the architectural pointers and opcode for applicable x87 instructions. Test an actual memory operation before saving the environment. |
| M12 | `src/os/ldt.c:329–352,423–429` | **TLS descriptor updates and segment caches disagree.** `set_thread_area` leaves a currently selected descriptor's cached base stale. Conversely, `CLONE_SETTLS` unconditionally selects GS even when the inherited selector names another slot. Refresh matching loaded selectors only and preserve unrelated selectors. |
| M13 | `src/interp/seg.c:72`, `src/os/ldt.c:251–268` | **Linux low-LDT reservation bookkeeping can be cleared.** Initialization reserves slots `0..31`, but a non-present `modify_ldt` write clears the corresponding reservation bit. Keep reservation policy separate from descriptor occupancy, preserving Linux-compatible explicit descriptor operations. Test the bitmap after an install/remove cycle in both personalities. |

ISA and implementation references: [LOOP](https://www.felixcloutier.com/x86/loop:loopcc), [XLAT](https://www.felixcloutier.com/x86/xlat:xlatb), [far JMP](https://www.felixcloutier.com/x86/jmp), [IRET](https://www.felixcloutier.com/x86/iret:iretd:iretq), [LEA](https://www.felixcloutier.com/x86/lea), [FNSAVE](https://www.felixcloutier.com/x86/fsave:fnsave), [FXSAVE](https://www.felixcloutier.com/x86/fxsave), [FNSTENV](https://www.felixcloutier.com/x86/fstenv:fnstenv), [QEMU x87 image implementation](https://github.com/qemu/qemu/blob/master/target/i386/tcg/fpu_helper.c#L2370-L2494), [Linux TLS descriptor refresh](https://github.com/torvalds/linux/blob/master/arch/x86/kernel/tls.c#L139-L171).

## Linux compatibility and build verification

| ID | Location | Root cause and concrete fix |
|---|---|---|
| M14 | `src/os/clone.c:684–706`, `src/os/signals_i386.c:143–154` | **A new thread inherits the parent's alternate signal stack.** The context copy retains enabled altstack fields. Linux clears this state for `CLONE_VM` without `CLONE_VFORK`. Reset the child stack fields and set `SS_DISABLE`. |
| M15 | `src/os/syscalls.c:369–389` | **`wait4(WNOHANG)` overwrites outputs when no child changed state.** The zero return path copies zero status and potentially uninitialized resource usage. Return immediately when `r == 0`, before either guest copy. |
| M16 | `src/os/sys_pass.c:331–335`, `src/rt32/rt32_vm_mmap.c:45–64` | **`personality(2)` omits required address-space behavior.** The handler rejects the query value `0xffffffff` and `ADDR_LIMIT_3GB`. Mapping checks always use the static upper limit. Store the Linux personality flags and apply the effective ceiling required by `SPEC.md:63`. |
| M17 | `src/os/sys_pass.c:370–376,534`, `src/os/syscalls_i386_nr.h:422`, `src/os/marshal.c:257–260` | **`futex_time64` is declared but unregistered.** Syscall 422 reaches `-ENOSYS` despite `SPEC.md:112`. Add a time64 adapter that decodes the correct timeout layout and reuses the common futex implementation. |
| M18 | `Makefile:142–154` | **The Phase 3 differential recipe fails shell parsing.** The unquoted space in `*DIFFTEST: EQUAL*)` terminates the shell pattern. Use `*"DIFFTEST: EQUAL"*)`. The extracted recipe failed `/bin/sh -n` at `EQUAL*`. |

References: [Linux clone(2)](https://man7.org/linux/man-pages/man2/clone.2.html), [Linux wait4 implementation](https://github.com/torvalds/linux/blob/master/kernel/exit.c#L1786-L1817), [personality(2)](https://man7.org/linux/man-pages/man2/personality.2.html).

---

# 4. LOW

| ID | Location | Root cause and concrete fix |
|---|---|---|
| L01 | `src/rt32/rt32_elf32.c:423–436`, `src/main.c:270–275`, `src/os/syscalls.c:749–763` | **Executable descriptor ownership is inconsistent.** The loader closes a caller-supplied descriptor, then callers close it again. The `strdup` failure path also leaves the descriptor open. Define borrowed ownership for supplied descriptors and close each descriptor exactly once. |
| L02 | `src/os/clone.c:78–80,535–536,678–684` | **Exited threads retain their allocated CPU contexts.** Registry lookup returns unowned pointers, and the implementation deliberately keeps all contexts alive. Introduce a lifetime-safe registry lookup mechanism and reclaim each context after teardown and its final outstanding reference. |
| L03 | `Makefile:105–108,293` | **`test-x87-cli` cannot resolve its fixture from a clean checkout.** `_build/hello` is produced as a side effect of `fixtures`, without its own target. Add an explicit file rule and make both targets depend on it. Confirmed with `make -n test-x87-cli`. |

---

# 5. Unit-test quality and dead code

These observations explain why existing checks can miss the defects above. They are separate from the 37 ranked findings.

| Location | Assessment | Recommended improvement |
|---|---|---|
| `tests/unit/test_g02.c:470–496,721–724` | The 100,000-round thunk differential compares useful architectural state, but `g_dbt_nactive > 0` does not establish native execution of the tested INC. Earlier DBT tests can populate the cache. | Assert a per-PC native execution or block-exit observation for the thunk's flat prefix. |
| `tests/unit/test_l2e.c:158–189` | Epoll fixtures hard-code a 16-byte stride and offset eight, reproducing the AArch64 assumption. | Construct native events using the host's actual layout and verify multiple distinct 64-bit cookies. |
| `tests/unit/test_u3_sites.c:298–317` | The timeout check accepts immediate `ETIMEDOUT` for an intended 50 ms wait. | Check elapsed monotonic time and exercise wake-before-deadline on Linux and Darwin. |
| `tests/unit/test_u3_sites.c:358–372` | The epoll smoke test also assumes offset eight. | Use the backend's native event representation and compare the complete returned cookie. |
| `tests/unit/test_l5c_cases.c:277–290` | FNSTENV explicitly expects a zero instruction pointer without exercising a preceding memory instruction. | Use a real FLD followed by FNSTENV and verify FIP/FDP. |
| `src/os/sigframe_i386.h:89–91` | Total-size assertions allow incorrect internal FP offsets and omit the non-RT frame size. | Add independent `offsetof` assertions for every kernel-facing field established by E05. |
| `Makefile:91–95,270–308` | The default `check` target excludes the G02 bridge and x87 suites. `test-p0-lima` is still a placeholder. | Provide an integrated correctness target with explicit platform and fixture requirements. |
| `src/interp/h_branch.c:342–346,411–416`, `src/interp/h_mov.c:695,720–726`, `src/interp/h_seg.c:555–564` | Earlier handler registrations are silently replaced by segment handlers during initialization. | Remove superseded production registrations or isolate them in explicitly limited test configurations. |

The overwritten `h_iret` stub is **not** evidence that production IRET is unimplemented. `i686_interp_init_all()` registers `h_seg.c` last at `src/interp/interp.c:426–437`.

# 6. Verified compliant areas

| Check | Result |
|---|---|
| `a32host.h` byte identity | **PASS** |
| `a32h_x86_ldt_entry_t` | **PASS** — 16 bytes |
| `a32h_x86_ldt_sync_t` | **PASS** — 64 bytes |
| `a32h_x86_boot_t` | **PASS** — 128 bytes |
| `a32h_x86_trap_t` | **PASS** — 128 bytes |
| `a32h_x86_cpu_state_t` | **PASS** — 1,024 bytes, alignment 16 |
| Selected ABI field offsets | **PASS** — including TLS, ST, XMM, gate arguments and ABI hash |
| 900-line source limit | **PASS** — 245 tracked files, maximum 900 |
| Default Curated C11 compiler flags | **PASS** — `Makefile:21` |
| Selected Darwin C translation units | **PASS** — strict syntax-only compilation |
| Explicit AArch64 `x18`/`w18` use | None identified in inspected assembly and emitter sources |
| AOT personality-key isolation | Both personality and ABI hash checked at `src/dbt/aot/aot.c:230–231,273–275` |
| Host LDT batch validation | Count, capacity, duplicate slots, low-slot policy and descriptor constraints checked before installation at `src/os/host_bridge.c:52–98` |
| Host call-gate parameter copying | Width and bounded argument copying implemented at `src/os/host_bridge.c:368–388` |
| Bridge FP/vector dirty state | Separate dirty-bit-controlled imports at `src/os/host_bridge.c:309–320` |
| Host opt-out and negotiation | `I686RT_HOST=none`, major-version checking and G02 capability requirements present |

The matching SHA-256 digest for both headers is:

```text
f3f3aba8695e2cf7c932ce17cd44fb64fd616b6e988c68acaeea561113176cec
```

The two files at the exact size limit are `src/os/syscalls.c` and `src/os/signals_subpage.c`.

# 7. Verification performed

| Command or inspection | Outcome |
|---|---|
| `git rev-parse HEAD` | Expected detached revision confirmed |
| `git status --short --branch` | Clean detached checkout |
| `cmp include/a32host.h /tmp/rt-astra-r1-rt/include/a32host.h` | Identical |
| `shasum -a 256` on both headers | Matching digest |
| `git ls-files -z -- '*.c' '*.h' '*.S' \| xargs -0 wc -l` | No file above 900 lines |
| `timeout 15s clang -std=c11 -Werror=vla -pedantic -Wall -Wextra -Werror -Iinclude -fsyntax-only -x c -` with additional ABI offset assertions | Passed. The macOS compiler launcher emitted sandbox cache diagnostics. |
| Direct Command Line Tools Clang with `-std=c11 -Wall -Wextra -Werror -Werror=vla -pedantic -fsyntax-only` across Darwin runtime C sources and five unit-test translation units | Passed, exit 0 |
| `timeout 12s make -n test-x87-cli` | Failed with missing `_build/hello` rule |
| Extracted Phase 3 recipe through `timeout 5s /bin/sh -n` | Failed at the unquoted case pattern |
| Final `git status --porcelain=v1` | Empty |

**Verification limits:** No binaries were linked or executed. No Lima, Docker, live `/dev/a32host`, native i386 oracle, or emitted AArch64 machine-code execution was performed. Consequently, the source-level `x18` inspection does not establish machine-code preservation, and the historical acceptance results in the repository were not independently reproduced.

# 8. Recommended repair order

1. **Guest address-space integrity** — C01, C02, H08 and H10.
2. **Execution precision** — H01–H05 and M01–M06.
3. **Linux signal and threading ABI** — H06–H07, H09, H11–H14.
4. **Floating-point and TLS interoperability** — M07–M13.
5. **Compatibility and acceptance coverage** — M14–M18, L01–L03, followed by the unit-test improvements.

The highest-value first regression batch should cover offset-mode `execve`, failed-image preservation, null-FS interpreter/DBT parity, SIMD write-fault classification, partial POPAD faults, and independently measured Linux signal-frame offsets.

**No repository files were modified, committed, or pushed.**
---

# Round 1 — `hyper-linux-integrate` review

**Verdict: Hold integration for ABI and functional correctness fixes.**

The shared A32H headers match exactly, and all inspected C-family files satisfy the 900-line ceiling. The most consequential problems are incomplete Haiku Rosetta execution, incompatible native Haiku syscall conventions, and incorrect OS/2 LX loading.

| Severity | Verified findings |
|---|---:|
| CRITICAL | 0 |
| HIGH | 7 |
| MEDIUM | 11 |
| LOW | 7 |
| **Total** | **25** |

## Scope and evidence

- **Reviewed commit** `cc9aa28e9e3cbca6d8d674d733e73cd514d9d02b`
- **Merge base with master** `901a2eceee7510d53d5dfd98ea9ba382b49f5e4c`
- **Working tree** Clean, detached HEAD.
- **Reviewers** All four requested subagents completed their reviews. Three ran concurrently, followed by the fourth when a session slot became available. I independently cross-checked their findings.
- **Method** Read-only source inspection, dependency tracing, header comparison, structural inventory and Clang syntax checks.

The review covers functional correctness, ABI interoperability, architecture, build behavior and test rigor. I excluded vulnerability discovery, including searches for exploitable memory-safety and concurrency defects. Consequently, the severity counts do not constitute security or memory-safety clearance.

---

## CRITICAL

No critical functional defect was established within the reviewed scope.

## HIGH

### H01 — Haiku x86_64 never enters its staged runtime loader

**Locations**

- `src/hl_haiku_boot.inc:403-451`
- `src/hl_haiku_boot.inc:535-538`
- `src/hl_stack.inc:31-43,55-67`
- `src/hl_vcpu.inc:9-14`
- `src/haiku/haiku_rosetta.c:180-198`
- `test/haiku/test_launch.py:61-77`

**Root cause.** The launcher constructs a Haiku x86_64 bootstrap containing the FS-base initialization, argument registers, commpage address and runtime-loader jump. It maps that bootstrap, but the Rosetta launch still supplies the original executable through fd 3 and builds the translator's Linux stack. No subsequent runtime path consumes the staged x86 bootstrap or calls `haiku_rosetta_dispatch()`.

The existing launch test executes an x86_64 Linux `exit(37)` instruction sequence. It establishes translator entry without establishing Haiku execution.

**Fix.** Implement the translated bootstrap handoff and Haiku x86_64 syscall transport. Until that path exists, reject unsupported Haiku x86_64 execution explicitly. Add a test using distinct loader and target images whose success requires a Haiku syscall.

### H02 — Native Haiku cannot execute `_kern_map_file`

**Locations**

- `src/haiku/haiku_kern_table.c:235`
- `src/syscall_frontends.inc:240-247,265-267`
- `src/haiku/haiku_boot.c:120-136`
- `src/haiku/haiku_dispatch_ext.c:538-565,579-586`
- `src/haiku/haiku_rosetta.h:90-96`
- `test/host/test-haiku-boot.c:649-670`

**Root cause.** The generated table declares nine arguments. The native trap frontend forwards six, and the Rosetta marshaler independently caps the count at six. The dispatcher rejects any call with fewer than nine arguments.

Even when called directly with nine arguments, the handler returns a simulation cookie in the address slot. The live loader requires a usable guest mapping.

**Fix.** Decode the complete argument list according to each architecture's ABI. Implement live guest mappings and return the resulting guest address. Exercise the operation through the actual trap frontend with a file-backed mapping and a nonzero file offset.

### H03 — Haiku's live dispatcher uses host-test calling conventions

**Locations**

- `src/haiku/haiku_dispatch.c:299-309,346-354,366-381,384-392,407-416`
- `src/haiku/haiku_kern_table.c:36,73,223,243,251`
- `test/host/test-haiku-dispatch.c:74-89,96-114`
- `test/haiku/g02/g02_live_mm.c:130-166`
- `test/haiku/g02/g02_live_port.c:110-126,454-494`
- `test/haiku/g02/g02_live_sem.c:62-80`
- `test/haiku/g02/g02_live_thread.c:57-89`

**Root cause.** Several dispatcher signatures differ from the stock conventions represented by the generated table and the independent G02 implementation.

| Operation | Integrated dispatcher behavior |
|---|---|
| `_kern_create_area` | Interprets the address-output argument as the allocation size |
| `_kern_create_port` | Treats queue capacity as the name argument |
| `_kern_create_sem` | Reverses count and name |
| `_kern_read_port_etc` | Discards the returned message code |
| `_kern_spawn_thread` | Expects separate team and name arguments despite the one-argument stock signature |

The host tests reproduce these private conventions and therefore cannot establish stock ABI compatibility.

**Fix.** Introduce architecture-specific stock syscall adapters ahead of the internal managers. Decode the appropriate guest structures and preserve output arguments. Replace the affected test inputs with independently verified stock signatures.

### H04 — Haiku finite waits repeatedly restart without honoring deadlines

**Locations**

- `src/haiku/haiku_dispatch.h:24-30`
- `src/haiku/haiku_dispatch.c:255-269,356-377,394-398`
- `src/syscall_frontends.inc:277-289`
- `src/trap_transport.c:368-371`

**Root cause.** Port reads, writes and semaphore acquisitions always invoke their managers with a zero timeout. The dispatcher combines timeout and would-block outcomes. The trap frontend converts every would-block result into `HL_TRAP_RESTART_SAME`, rewinding execution to the same syscall.

An unsatisfied finite wait has no deadline-driven completion path.

**Fix.** Preserve guest wait flags and deadlines. Return immediate poll outcomes directly, distinguish expired waits, and park genuinely blocking operations until progress, cancellation or expiry. Test an empty port and unavailable semaphore under immediate, finite and successful waits.

### H05 — OS/2 LX BSS initialization uses the image-wide page count

**Locations**

- `src/os2/os2_lx_real.c:218-222,319-345`
- `src/os2/os2_load.c:371-391,402-425,590-593`
- `src/os2_x86.c:468-478`

**Root cause.** The LX parser records each object's stored-page count. The loader determines whether an object page belongs to its zero-initialized tail using the global image page count.

For a valid object whose virtual extent exceeds its stored pages, a subsequent object's stored page can be selected as initial content for the first object's BSS.

**Fix.** Compare the object-relative page number against `o->page_count` before selecting an image page. Preserve the zero-initialized path and subsequent relocation processing. Add a multi-object LX regression with a partially file-backed first object.

### H06 — LX 16:32 far-pointer relocations lose their selector

**Locations**

- `src/os2/os2_lx_real_priv.h:39-46`
- `src/os2/os2_lx_real_fix.c:60-67,429-437,476-479`
- `src/os2/os2_load.c:440-452,501-518`

**Root cause.** The parser recognizes `REAL_SRC_PTR1632` but converts it into `OS2_FIX_INTERNAL32`. The loader consequently writes a four-byte value. A 16:32 far pointer also requires its selector.

**Fix.** Preserve the relocation's original shape and implement the complete six-byte representation. Return `OS2_ERR_UNSUPPORTED` for this relocation until it is implemented. Verify both the offset and selector in a real-format fixture.

### H07 — Haiku identity detection differs between launch and `execve`

**Locations**

- `src/hl_haiku_probe.inc:161-169`
- `src/elf.c:341-342,446-453,635-637`
- `src/syscall_exec.c:685,978-999`
- `src/guest_identity.c:139-142,676-701`
- `test/haiku/test_launch.py:20-30`

**Root cause.** Initial launch enriches the ELF probe with `haiku_ident`. The ordinary ELF parser used by `execve` does not perform that enrichment. The cross-kernel identity check therefore receives different evidence for the same executable.

The existing `libroot.so`-identified fixture demonstrates the relevant image format.

**Fix.** Share Haiku identity collection between launch and exec using the already-loaded ELF bytes. Add a regression that attempts a Linux-to-Haiku exec and verifies `ENOEXEC` while preserving the original process image.

---

## MEDIUM

### M01 — Explicit guest selections are ignored on translator routes

**Locations** `src/hl_identity.inc:46-62,125-135`, `src/hl_haiku_probe.inc:83-95`, `hl.1:403-422`.

**Root cause.** OS/2 routing rejects explicit Haiku selection but leaves other incompatible selections unresolved. Haiku x86 delegation can terminate the launcher before ordinary identity resolution.

**Fix.** Validate the complete guest-OS and profile selection before either translator route. Cover conflicting selections for LX, NE and Haiku x86 in CLI tests.

### M02 — OS/2 and Haiku reuse incompatible runner configuration

**Locations** `src/haiku/haiku_x86_launch.c:29-38,114-135`, `src/os2_x86.c:206-222`, `hl.1:1434-1451`.

**Root cause.** Haiku falls back to `HL_I686RT_BIN` and attempts to launch it with the Darwin G02 runner interface. OS/2 defines that variable as a Linux AArch64 translator executable.

**Fix.** Keep the two executable roles separate. Require or independently discover `HL_HAIKU_G02_RUNNER` and issue a specific diagnostic when unavailable.

### M03 — The default Haiku G02 working directory is never created

**Locations** `src/haiku/haiku_x86_launch.c:101-113,135`, `test/haiku/g02/g02_live_load.c:166-185`, `test/haiku/capture-g02.sh:12-15`.

**Root cause.** The launcher selects `$HOME/.cache/hl-g02-run` and passes it to the runner without creating it. The runner opens extracted members directly below that directory. The capture script creates the directory separately, masking the missing launcher setup.

**Fix.** Create and validate the selected working directory before launching the runner. Test with a fresh home directory.

### M04 — NE thread information describes the wrong stack

**Locations** `src/os2_x86.c:487-490,510-529,545-548`, `src/os2/os2_tib.c:41-43,73-75`.

**Root cause.** NE execution derives `SS` from the loaded NE segment while the TIB receives stack bounds from a separate allocation used for LX execution. An NE program observing its TIB receives bounds unrelated to its active stack.

**Fix.** Derive NE stack metadata from the same segment and extent used by its `SS:SP` entry state. Retain the independent stack allocation for LX only.

### M05 — `DosWaitEventSem` succeeds even when the event is unposted

**Locations** `src/os2/os2_ord_dos_ext2.c:239-267,271-299`.

**Root cause.** Ordinal 329 reads only the handle, clears the posted state and returns `OS2_NO_ERROR`. It ignores the requested timeout and never checks whether the semaphore was posted.

**Fix.** Implement poll and finite-wait results, preserve the posted state across successful waits, and clear it through `DosResetEventSem`. Test consecutive waits, query and reset.

### M06 — AppKit window close does not reach OS/2 modal dialogs

**Locations** `src/present_mac.m:139-155`, `tools/os2_mac_broker_main.m:59-74`, `src/present_mac_broker.c:2487-2531`, `src/os2/os2_rootless.c:545-555,629-635`, `src/os2/os2_ord_pm_dlg.c:368-385`.

**Root cause.** The dedicated broker permits AppKit to close a window without emitting the corresponding broker close event. The OS/2 receiver expects that event to post `WM_CLOSE`. A rootless modal dialog can consequently remain in its wait loop after its host window closes.

**Fix.** Deliver one close request scoped to the originating window. Let the guest complete destruction. Add an AppKit test that closes a modal dialog and verifies continuation of its owner.

### M07 — Broker clients discard two defined input event kinds

**Locations** `src/present_mac_broker.h:90-102`, `src/present_mac_broker.c:2404-2422,2516-2527,2765-2776`, `src/os2/os2_rootless.c:659-669`.

**Root cause.** Relative motion and mouse-button messages have values 6 and 7. The client accepts only values through `HL_PBRK_INPUT_CLOSE`, which is 5. The corresponding receiver branches are unreachable through this transport.

**Fix.** Decode every defined message kind explicitly. Correct the OS/2 relative-motion branch, which currently posts `OS2_WM_BUTTON1CLICK`, before enabling delivery. Test sender-to-client round trips.

### M08 — Haiku hover events report a pressed mouse button

**Locations** `src/present_mac_input.inc:545-555,575-584`, `src/haiku/haiku_ui_bridge.c:430-436,464-475`.

**Root cause.** The desktop presenter uses `down == 2` for both dragging and unpressed motion. The Haiku bridge considers every nonzero value a pressed button.

**Fix.** Track button state separately from movement. Verify hover, press, drag, release and subsequent hover through the in-process bridge.

### M09 — Haiku reparses guest arguments as host configuration

**Locations** `src/hl_image.inc:426-436`, `src/haiku/haiku_ui_pump.c:30-38`, `src/haiku/haiku_ui_bridge.c:68-106,145-148`, `hl.1:1487-1491`.

**Root cause.** The UI pump scans the entire original argument vector after host option parsing. A guest argument such as `--ui=text` can cause host UI initialization to fail.

**Fix.** Pass the previously resolved host backend settings directly into the pump. Test guest arguments sharing names with host options.

### M10 — Default incremental builds omit personality header dependencies

**Locations** `Makefile:128,755-756,767-798,1276`, `src/os2_x86.c:32-33`, `src/haiku/haiku_hpkg.c:12-13`.

**Root cause.** The default single-invocation build relies on `HL_HDRS`, which omits the OS/2 subdirectory headers and several Haiku package headers. Once the version stamp is unchanged, subsequent header-only edits can leave an existing executable stale.

**Fix.** Generate dependencies consistently or include the complete personality header sets in the single-invocation rule. Verify header-only rebuilds in both build modes.

### M11 — OS/2 rootless proof accepts failed interactions and incomplete shutdown

**Locations** `test/os2/run_os2_rootless_proof.sh:167-174,207,223-226,273-285`, `test/os2/apps/pm_hello_rootless.c:156-175`, `test/os2/apps/pm_studio.c:333-349`.

**Root cause.** The proof ignores click-command failures, accepts completion markers regardless of the expected interaction, signals the wrapper and discards its wait status. Hello can report success with zero clicks, and Studio reports completion without acknowledging its palette action.

**Fix.** Own the guest as a directly waitable child. Require successful interaction commands, explicit expected state transitions and a zero exit status after normal teardown.

---

## LOW

| ID | Location | Root cause and concrete fix |
|---|---|---|
| L01 | `test/host/test-haiku-elf.c:260-263` | The stock entry validation records `check(1, msg)` after mapping succeeds. Independently verify that the returned entry belongs to a readable, executable, non-writable segment. |
| L02 | `Makefile:10066-10067`, `test/os2/run_os2_rootless_proof.sh:44-51`, `test/os2/run_os2_suite.sh:70-90,102` | A missing runtime can produce `SKIP` and a successful shell exit, which the default suite counts as a pass. Preserve a distinct skip outcome and build the matching runtime prerequisite. |
| L03 | `test/haiku/run_haiku_suite.sh:144-158`, `test/haiku/run-g02.sh:6-7` | The Linux translator alone enables a gate that requires Darwin `test_g02` and its objects. Check the actual Darwin prerequisites and report missing components accurately. |
| L04 | `src/hl_haiku_probe.inc:330-354` | Directory scanning excludes every `.hpkg` filename containing `repo` and succeeds even when nothing mounts. Identify actual package indexes precisely and diagnose an empty explicit package directory. |
| L05 | `src/haiku/haiku_dispatch_ext.c:142-152,174-205,490-495` | Following `stat` uses temporary-file metadata while `lstat` uses package metadata. Synthesize both from the resolved package entry and verify executable permissions agree for an ordinary file. |
| L06 | `src/haiku/haiku_rootless.c:466-483,529-542,588-602` | Snapshot generation ignores PNG write results and final stream-close failures. Propagate write and close errors through both snapshot APIs. |
| L07 | `src/hl_image.inc:457-477` | Process titles label Haiku and OS/2 guests as Linux. Derive the displayed OS from the resolved identity and translator mode. |

---

## Verified positive results

### A32H header parity — PASS

```sh
cmp src/a32host.h /tmp/rt-astra-r1-rt/include/a32host.h
shasum -a 256 src/a32host.h /tmp/rt-astra-r1-rt/include/a32host.h
```

Both headers are **21,074 bytes** and byte-identical.

```text
f3f3aba8695e2cf7c932ce17cd44fb64fd616b6e988c68acaeea561113176cec
```

`A32H_ABI_MINOR_X86_G02` is `3` at `src/a32host.h:36`. Header synchronization passes for this pair of checkouts. Runtime interoperability remains a separate qualification.

### 900-line ceiling — PASS

```sh
git diff --name-only --diff-filter=ACMRT master...HEAD |
  grep -Ei '\.(c|h|inc|m|mm|cpp|cc)$' |
  xargs wc -l | sort -rn
```

All 423 changed C-family files examined satisfy the ceiling, including 323 paths specifically associated with OS/2 or Haiku.

| File | Lines |
|---|---:|
| `test/haiku/g02/g02_live_win.c` | 900 |
| `test/haiku/g02/g02_live_viewgeom.c` | 895 |
| `src/syscall.c` | 894 |
| `src/syscall_mmap.inc` | 888 |
| `test/haiku/g02/g02_live_present.c` | 882 |
| `src/os2/os2_ord_gpi.c` | 874 |
| `src/haiku/haiku_rootless.c` | 873 |

### Curated C11 syntax — PASS for 111 runtime translation units

```sh
timeout 45 /Library/Developer/CommandLineTools/usr/bin/clang \
  -isysroot /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk \
  -fsyntax-only -std=c11 -Werror=vla -pedantic -Wall -Wextra \
  -Isrc \
  -I/nix/store/13c71w14zlq656cs46gpzdp4q2hy6789-zstd-1.5.7-dev/include \
  src/os2/*.c src/haiku/*.c src/os2_x86.c
```

Exit status `0`, with no diagnostics. The scoped textual scan also found no uses of the checked prohibited string functions, `_Generic` or `<threads.h>`.

This establishes syntax and warning cleanliness for those translation units. It does not establish complete Curated C11 compliance.

---

## Recommended repair order

1. **Haiku execution and syscall ABI** — H01–H04. Establish genuine loader entry, stock argument conventions and meaningful timeout behavior.
2. **OS/2 loader correctness** — H05–H06 and M04. Correct object initialization, far-pointer relocations and NE stack metadata.
3. **Unified identity** — H07 and M01–M03. Consolidate detection, selection validation and translator configuration.
4. **Desktop behavior** — M05–M09. Correct semaphore results, window close, input transport and option ownership.
5. **Build and evidence quality** — M10–M11 and L01–L03. Ensure the resulting integration checks can reliably distinguish success, failure and skipped execution.

## Qualification limits

No signed `hl` build, live HVF guest, Rosetta execution, Darwin32/iOS launch, WindowServer interaction, Retina display transition, audio playback, sanitizer run or compatibility matrix was performed. The review establishes source-level findings and the checks reported above.

**No files were modified.** The detached working tree remains clean at `cc9aa28e`.