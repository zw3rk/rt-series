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