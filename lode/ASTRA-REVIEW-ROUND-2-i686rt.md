# Round 2 Clean-Context 4-Subagent Review — i686rt (042c22f)

## Subagent 1
- **HIGH — `src/os/host_bridge.c:299–304,510`** — LDT synchronization updates descriptors, but resume reloads ES/CS/SS/DS only when their selectors change. Replacing an active descriptor in place leaves its cached base and width stale, while `snapshot()` reads the new descriptor flags and limit. Refresh affected segment caches after synchronization, including unchanged selectors, before resuming execution.
- **MEDIUM — `src/os/host_bridge.c:127–133,303–304`** — FS and GS sharing a GDT TLS slot can overwrite each other’s descriptor. If the host edits only FS’s base, restoring unchanged GS writes the old base back into the slot. A subsequent FS selector reload loses the update. Resolve shared-slot updates once and preserve the authoritative per-register bases.
- **MEDIUM — `src/dbt/aot/aot.c:247,273–284`** — The CRC covers only code and site records. A corrupted personality or ABI hash can therefore match another context while retaining a valid CRC, defeating cache isolation. Include the personality and full ABI hash in the integrity check and version the format accordingly.
- **LOW — `src/dbt/aot/aot.c:294–295`** — The reader casts an arbitrary byte-buffer offset to `const dbt_mem_site_t *` without checking alignment. An unaligned buffer or code length produces an invalid pointer conversion under C11. Validate alignment before returning the typed pointer or deserialize into aligned storage.
---

## Subagent 2
## HIGH

- **`src/dbt/translate.c:392–396`, `src/dbt/emit_mov.c:282–290`** — CS-overridden stores bypass segment write protection. `2E 89 08` writes memory instead of raising `#GP(0)`. Route CS overrides through the interpreter before flag-liveness analysis. [MOV](https://www.felixcloutier.com/x86/mov)
- **`src/interp/h_x87_env.c:54–73,128–146,183–189`** — `FLDENV`, `FRSTOR` and `FXRSTOR` modify architectural state while reading potentially faulting guest memory. A later page fault leaves partially restored state. Read and validate the complete required image before committing any changes.
- **`src/interp/h_mov.c:452–459`** — `PUSHA` commits eight pushes independently. A later stack-limit fault leaves earlier stores visible and can leave ESP modified during standalone stepping. Preflight all eight destinations using SS.B-aware arithmetic, then commit the stores and SP.
- **`src/dbt/emit_sse2.c:139–140,395–396`** — Native `CVTSI2SS` and `CVTSD2SS` ignore guest rounding control and precision flags. Converting `16777217` with upward rounding can produce `16777216` instead of `16777218`. Guard MXCSR controls and propagate exceptions, or fall back to interpretation. [CVTSI2SS](https://www.felixcloutier.com/x86/cvtsi2ss)
- **`src/interp/interp.c:538,577,754`, `src/dbt/engine.c:748,822`** — Engine returns leave the thread-local fault checkpoint pointing into an expired stack frame. Subsequent standalone stepping can jump through that stale checkpoint on a fault. Restore or disarm the checkpoint on every return path.

## MEDIUM

- **`src/interp/h_mov.c:526,535,567`** — Operand-size-32 `ENTER` with SS.B=0 loses ESP’s upper half when constructing the frame pointer. With ESP=`0x12340100`, EBP should become `0x123400fc`. Separate the wrapped stack offset from the full frame value. [ENTER](https://www.felixcloutier.com/x86/enter)
- **`src/interp/h_x87_math.c:696–712`** — Default-mode `FPREM`/`FPREM1` spuriously raise precision whenever the remainder changes and derive quotient bits from rounded division. Even `5 % 2` raises PE. Use exact remainder reduction with quotient-bit extraction and remove the precision raise. [FPREM](https://www.felixcloutier.com/x86/fprem)
- **`src/interp/h_x87.c:197`, `src/interp/h_branch.c:329`** — `FLDCW` changes masks without recomputing pending exceptions. Unmasking an existing sticky exception can make the following `FWAIT` miss `#MF`. Recompute ES/B from the exception flags and new masks. [FLDCW](https://www.felixcloutier.com/x86/fldcw)
- **`src/interp/h_x87.c:397–400,414–420`** — `FUCOM`/`FUCOMP` publish unordered condition codes before detecting an unmasked signaling-NaN exception. Defer condition-code updates until exception handling succeeds. [FUCOM](https://www.felixcloutier.com/x86/fucom:fucomp:fucompp)
- **`src/interp/h_sse.c:178–184`** — Binary64 intermediate arithmetic loses information before directed binary32 rounding. `ADDSS(1, 2^-60)` under upward rounding returns `1` instead of `0x3f800001`. Perform correctly rounded binary32 arithmetic under guest rounding control.
- **`src/interp/h_sse_ext.c:75–102`** — `RCP`/`RSQRT` incorrectly inherit SQRT exception and denormal handling. `RSQRTSS(-1)` can spuriously raise invalid. Implement their exception-free approximation rules separately. [RSQRTSS](https://www.felixcloutier.com/x86/rsqrtss)
- **`src/dbt/emit_sse2.c:87–119`** — `COMISS` and `UCOMISS` share an `FCMP` implementation without updating MXCSR. A quiet NaN must set IE for `COMISS` only. Distinguish signaling behavior and handle DAZ before comparison. [COMISS](https://www.felixcloutier.com/x86/comiss)
- **`src/dbt/emit_sse2.c:284–289`** — `CVTTPD2PI` narrows converted 64-bit integers by truncation. `4294967296.0` becomes zero instead of integer indefinite `0x80000000` with IE set. Check signed-32-bit representability before narrowing. [CVTTPD2PI](https://www.felixcloutier.com/x86/cvttpd2pi)
- **`src/x86/decode.c:625–628`** — Register-only `LOCK XCHG`, including `F0 87 C1`, incorrectly passes legality checks. Require a memory operand and reject accumulator-register forms with `#UD`. [LOCK](https://www.felixcloutier.com/x86/lock)

## LOW

- **`src/interp/seg.c:97,108`, `src/interp/h_seg.c:387`** — Flat descriptors advertise a 4 GiB limit with granularity cleared, so `LAR` returns an inconsistent access-rights image. Set `I686_DESC_G` for the flat code and data descriptors. [LAR](https://www.felixcloutier.com/x86/lar)

Read-only static review of `042c22f`. No tests executed. No verified `x18` preservation defect found.
---

## Subagent 3
## HIGH

- `src/rt32/rt32_vm_mmap.c:619–654` — `mremap` temporarily changes the source to `PROT_READ` but leaves it changed if destination protection or recording fails. Restore the original source protection on every failure path.
- `src/rt32/rt32_vm.c:99` — A failed staged shared-file mapping zeroes the existing guest mapping before returning an error. Stage reads separately and commit only after success.
- `src/os/sys_pass.c:348–350` — The timeout command mask omits `FUTEX_LOCK_PI2`, causing timed acquisitions to become indefinite waits. Include opcode 13 in both time32 and time64 marshalling. [Linux ABI](https://man7.org/linux/man-pages/man2/FUTEX_LOCK_PI2.2const.html)
- `src/os/backend_linux_sys.c:499–501` — `FUTEX_CMP_REQUEUE` passes the comparison pointer as `val2` and the requeue count as `val3`. Pass `requeue_count` and the dereferenced comparison value in their correct positions. [Linux ABI](https://man7.org/linux/man-pages/man2/FUTEX_CMP_REQUEUE.2const.html)
- `src/os/backend_darwin_net.c:548–581` — Futex wake ignores the bitset and positive wake limit, always wakes all waiters, and reports zero. Requeue ignores the comparison and destination. Implement counted, bitset-aware waiter management and actual requeue semantics.
- `src/os/backend_linux.c:394–397`, `src/os/backend_darwin.c:559–562` — `rt_host_exit_thread` calls `_exit`, terminating the entire process. Use `pthread_exit` for individual worker termination. [Exit semantics](https://man7.org/linux/man-pages/man2/_exit.2.html)
- `src/os/clone.c:728–733` — Fork preserves the parent's `clear_child_tid` registration. Child teardown subsequently clears and wakes that inherited address, which can affect shared mappings. Reset it in the fork child and install explicit clone registrations separately. [Linux fork implementation](https://github.com/torvalds/linux/blob/v6.12/kernel/fork.c#L2092-L2096)

## MEDIUM

- `src/os/clone.c:268,354–370` — Robust-list traversal stops at 1,024 entries and treats PI-tagged pointers as ordinary addresses. Use Linux's 2,048-entry limit and decode the low-bit tag on every link, including the pending entry. [Kernel traversal](https://github.com/torvalds/linux/blob/v6.12/kernel/futex/core.c#L828-L884) · [Limit](https://github.com/torvalds/linux/blob/v6.12/include/uapi/linux/futex.h#L158)
- `src/os/signals_i386.c:220–221,303–307` — Signal delivery substitutes a stack trampoline for the vDSO restorer and leaves handler argument registers unchanged. Select the appropriate vDSO restorer and initialize EAX, EDX and ECX according to the frame type. [i386 kernel implementation](https://github.com/torvalds/linux/blob/master/arch/x86/kernel/signal_32.c)
- `src/os/signals_i386.c:156–161,252–254` — Delivery always blocks the current signal and rejects same-signal nesting, breaking `SA_NODEFER`. Honor the flag and explicit action mask when determining permitted nesting. [Signal semantics](https://man7.org/linux/man-pages/man2/sigaction.2.html)
- `src/os/sys_misc.c:487–491` — `epoll_pwait` applies the guest mask only to the host syscall. Guest pending-signal delivery still uses the previous mask. Reuse the guest-mask swap, pending check and restoration logic from `pselect_common`.
- `src/os/backend_darwin_net.c:389–413,447–471` — Epoll modification leaves removed kqueue filters active, and read/write readiness produces separate records for one registration. Delete obsolete filters and combine readiness by registration before packing. [Epoll semantics](https://man7.org/linux/man-pages/man7/epoll.7.html)
- `src/os/backend_darwin.c:354–356,544–545`, `src/os/backend_linux.c:310–312,385–386` — Failed pthread operations read unrelated `errno`, potentially reporting success or the wrong error. Translate the pthread return code directly. [pthread_create](https://man7.org/linux/man-pages/man3/pthread_create.3.html) · [pthread_sigmask](https://man7.org/linux/man-pages/man3/pthread_sigmask.3.html)

**Review limits:** Static, read-only review of `042c22f`. No runtime tests performed. The guest `execve` implementation and shared futex deadline helper fall outside the specified files. No defect was established in the declared signal-frame offsets or epoll byte-packing converters.
---

## Subagent 4
- **HIGH** — `Makefile:122`, `Makefile:214`, `Makefile:224` — `test-p1-lima`, `test-p1-hl`, and `test-p4-hl` only echo instructions. All three returned success with no fixtures present. Execute the actual tests, require their expected output, and propagate failures.
- **HIGH** — `Makefile:155–156` — `test-p3-lima` accepts identical failing ISA runs. The differential harness accepts matching nonzero exit statuses (`tools/difftest.sh:97–113`). Require successful guest exits and an exact `PASS` line before accepting RC3.
- **MEDIUM** — `Makefile:21` — Setting `CFLAGS=-O2` removes mandatory C11, VLA, feature-test and include flags. Reproduced `fatal error: 'dbt/aot/aot.h' file not found`. Separate mandatory build flags from user-overridable optimization flags.
- **MEDIUM** — `Makefile:116`, `Makefile:181` — The P1 fixture omits its shared header dependency, and P5 rebuilds only when its executable is absent. Both can test stale binaries after source changes. Declare complete fixture prerequisites and use Make’s timestamp tracking.
- **MEDIUM** — `tests/unit/test_l1d.c:714`, `tests/unit/test_l1d_cases.c:480–481`, `tests/unit/test_l3a.c:156,175` — These tests retain obsolete HLT semantics. The current handler raises `#GP(0)` with unchanged EIP (`src/interp/h_seg.c:521–527`), and branch initialization alone does not register it. Initialize the appropriate handlers and assert the fault at the sentinel PC.
- **MEDIUM** — `tests/unit/test_l3b.c:94,342–344` — The interpreter oracle relies on repeated `0xD8` bytes being undecodable. `D8 D8` now decodes as x87 FCOMP. Use `i686_interp_step()` and verify exactly one successful instruction.
- **MEDIUM** — `tests/unit/test_u3_sites.c:348–371` — A fixed 50 ms sleep does not establish that the waiter has entered the kernel. A delayed waiter can receive `-EAGAIN` and fail a correct implementation. Synchronize waiter enrollment or use a bounded wake protocol.
- **LOW** — `tests/unit/test_u3_sites.c:163–167` — The COW address-stability assertion compares identical constant expressions. Exercise an actual mapping and verify its address and contents across promotion.
- **LOW** — `tests/unit/test_l3c.c:216,256` — The memory comparison covers only the instruction slot, excluding CALL return addresses pushed near `T_STACK_TOP`. Snapshot and compare the affected stack bytes independently.
- **LOW** — `tests/unit/test_l3c.c:354,463–468` — The named MOVSW cases encode unprefixed `A5` in 32-bit mode, exercising MOVSD. Add the `0x66` operand-size prefix and verify two-byte transfers.
---

