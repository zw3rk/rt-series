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


---

# Round 2 — Functional correctness and ABI review

**Revision** `8431594f103373e9b8e02a7137d79f83a4b28b1f`  
**Repository** `hyper-linux-integrate`  
**Disposition** **Changes required before compatibility qualification.**

The most consequential findings affect native Haiku startup, G02 scheduling, OS/2 relocations, and AppKit shutdown. Several regression tests can also report success despite incorrect behavior.

| Severity | Findings |
|---|---:|
| CRITICAL | 0 |
| HIGH | 13 |
| MEDIUM | 22 |
| LOW | 5 |
| **Total** | **40** |

All four requested subsystem reviews were completed. The session supports three simultaneous subagents, so the fourth started when a slot became available. I consolidated overlapping findings and independently checked the relevant source paths.

This was a clean-context, read-only functional review. Security and vulnerability discovery were excluded.

## CRITICAL

No critical defect was verified.

## HIGH

### H01 — Native Haiku startup constructs the wrong argument ABI

**Locations** `src/haiku/haiku_loader.h:65–79`, `src/haiku/haiku_loader.c:70–125`, `src/haiku/haiku_vm_arm64.c:95–120,247–251,288–297`

The documented stock runtime loader expects argument counts at offsets `0x428` and `0x42c`, with the argument-vector pointer at `0x430`. The native builder emits an eight-byte `argc` at offset zero followed immediately by inline vectors. The boot stub passes this incompatible image in X0.

Ordinary short argument lists consequently leave the loader's expected fields outside the serialized argument image.

**Fix.** Implement the stock LP64 `user_space_program_args` layout, including correctly relocated 64-bit pointers. Replace the compact-layout assertions at `test/host/test-haiku-vm-arm64.c:187–201` with an independent stock-layout oracle.

### H02 — Native Haiku stack overlaps TLS

**Locations** `src/haiku/haiku_boot.c:110–117`, `src/haiku/haiku_vm_arm64.c:259–274,289–297`, `src/hl_stack.inc:159`, `src/hl_vcpu.inc:184`

The TLS block occupies `[stack_top−4096, stack_top)`, while the initial stack pointer remains `stack_top`. Normal descending stack frames therefore overwrite TLS, including the errno and stack-guard slots.

**Fix.** Place TLS outside the usable stack or lower the initial aligned SP to the TCB boundary. Test TLS retention after allocating and populating multiple stack pages.

### H03 — G02 finite waits can retry indefinitely

**Locations** `test/haiku/g02/g02_live_sched.c:283–348`, `g02_live_sem.c:146–153`, `g02_live_port.c:293,443–449,525–530`, `g02_live_thread.c:379–385`

The service computes a fresh relative deadline on each retry. The scheduler substitutes the original deadline only after the service has performed its expiry comparison. Once the original deadline expires, the scheduler immediately wakes the thread, which calculates another future deadline.

An empty semaphore with a finite timeout can therefore loop indefinitely.

**Fix.** Establish one absolute deadline per logical syscall. Reuse it before every expiry comparison and clear the continuation state on every terminal result. Exercise both inline retries and actual thread switches.

### H04 — G02 mixes wall-clock and monotonic deadlines

**Locations** `test/haiku/g02/g02_live_sched.c:43–68`, `g02_live_load.c:534–545`, `g02_live_svc.c:538–545`, `g02_live_thread.c:581–608`

The commpage provides monotonic system time, while the scheduler and `_kern_system_time` use `gettimeofday()`. Absolute deadlines obtained through the commpage can already appear expired when compared against Unix epoch time. Snooze also ignores its timebase argument.

**Fix.** Use a common monotonic time source for normal waits and system time. Select realtime explicitly when requested by the guest, following [Haiku's timeout definitions](https://raw.githubusercontent.com/haiku/haiku/master/headers/os/kernel/OS.h).

### H05 — G02 semaphore switching repeats the release operation

**Locations** `test/haiku/g02/g02_live_sem.c:168–192,209–225`, `g02_live_sched.c:315–320`, `g02_live_entry.h:241–249`

`switch_sem` releases its first semaphore and then blocks acquiring the second. Resuming through the rewound INT instruction repeats the release. The `_etc` variant also passes timeout flags directly into release processing, where the same numeric bits represent different operations.

**Fix.** Record an acquire-only continuation after the first successful release. Translate acquisition and release flags independently. Verify semaphore counts across blocking, timeout and wakeup cases.

### H06 — NE relocations crossing a 512-byte boundary disappear

**Locations** `src/os2/ne_parse.c:160–170`, `src/os2/os2_load.c:288–300,323–328,539–562`

The parser accepts a four-byte relocation at offset 510 in a 1024-byte segment. The loader applies a relocation only when all four bytes fit in the currently touched tile. Both tiles skip this relocation and subsequently become present.

The guest receives an unpatched pointer despite successful loading.

**Fix.** Resolve the relocation and write the intersecting bytes into each affected tile. Test offsets 509–511 in both page-touch orders with adjacent-byte sentinels.

### H07 — LX imports can overwrite neighboring instructions

**Locations** `src/os2/os2_lx_real_fix.c:50–70,448–475`, `src/os2/os2_load.c:440–441,479–498,516–522`

The real-LX adapter accepts imported byte, 16-bit offset and non-alias selector source forms without preserving their widths. The loader subsequently defaults to a four-byte patch.

**Fix.** Preserve the actual source width and selector semantics throughout conversion, or reject unsupported combinations before publication. Add byte and word import fixtures with unchanged neighboring bytes.

### H08 — Failed OS/2 BOOT can become a successful partial retry

**Locations** `src/os2_x86.c:390–398,466–497,581–587,704–725`

`g_ctx.ld_live` is set before page expansion, relocation, guest publication, stack validation and runtime binding complete. A later failure leaves `booted` clear but `ld_live` set. A second BOOT skips publication and can return incompletely initialized state.

Earlier failures can also leave image and arena allocations behind.

**Fix.** Separate allocation ownership from successful publication. Serialize BOOT, publish the success state last, and unwind all earlier stages on failure. Add a two-attempt regression where the first publication fails.

### H09 — Haiku ELF identity can silently fall back to Linux

**Locations** `src/haiku/haiku_ident_elf.h:114–121,152–165,193–224`, `src/elf.c:637–639`, `src/guest_identity.c:274–292,672–694`

The detector records at most 16 load segments, 32 dependencies and 256 dynamic entries. A stock-style ELF whose `libroot.so` dependency occurs later can lose its Haiku identity during startup or `execve`.

**Fix.** Scan the complete bounded dynamic table through `DT_NULL`, independently of output-storage capacity. Distinguish malformed or unsupported scans from positive evidence that the image belongs to another ABI. Add late-dependency startup and exec tests.

### H10 — Native Haiku address reservations use the wrong syscall contract

**Locations** `src/haiku/haiku_kern_table.c:233–234`, `src/haiku/haiku_dispatch.c:355–364`, `src/syscall_haiku.inc:94–103`

The three-argument `_kern_reserve_address_range(address, addressSpec, size)` is interpreted as a two-argument named host-area request. The implementation treats the address slot as a string, uses the address specification as the size, and returns an area ID. No corresponding native unreserve operation exists.

For `B_ANY_ADDRESS`, the effective requested size becomes zero.

**Fix.** Implement VM-backed reservation and unreservation with checked address writeback and rollback. Follow the [Haiku syscall declarations](https://raw.githubusercontent.com/haiku/haiku/master/headers/private/system/syscalls.h#L421-L427).

### H11 — Native Haiku thread lifecycle reports operations that never execute

**Locations** `src/haiku/haiku_dispatch.c:445–478,522–532`, `src/haiku/haiku_team.c:95–151,176–184`, `src/syscall_frontends.inc:235–256`

Three connected lifecycle defects are present.

- Spawn records a thread but discards its execution context. Resume only changes bookkeeping state.
- `_kern_exit_thread` marks the record exited and returns to guest execution because the frontend checks only the team-exit latch.
- `_kern_wait_for_child` polls a thread record, treats an unfinished wait as status zero, and ignores three of its four ABI arguments.

The existing test at `test/host/test-haiku-dispatch.c:175–178` explicitly accepts the incorrect one-argument wait contract.

**Fix.** Connect thread creation and resumption to actual execution, propagate a non-returning thread-exit disposition, and implement the [four-argument child-wait ABI](https://raw.githubusercontent.com/haiku/haiku/master/headers/private/system/syscalls.h#L139-L140). Return an explicit unsupported status until each operation is available.

### H12 — AppKit broker shutdown can deadlock

**Locations** `tools/os2_mac_broker_main.m:67–75`, `src/present_mac_broker.c:471–500`, `src/present_mac_broker_surfaces.inc:344,449`, `src/present_mac.m:295–311,495`

SIGINT or SIGTERM stops the main-thread event pump and enters synchronous broker shutdown. Shutdown joins connection readers. A reader processing an OPEN or CLOSE can simultaneously be waiting on `dispatch_sync` to the main queue.

The main thread and reader can wait for each other permanently.

**Fix.** Run shutdown and reader joins on a worker while continuing to service AppKit on the main thread. Add deterministic shutdown tests with readers paused during window creation and destruction.

### H13 — G02 stdout capture deadlocks when the pipe fills

**Locations** `test/haiku/g02/g02_live_main.c:205–208,245–268`, `g02_live_svc_fs.c:271–282`

Guest stdout is redirected to a blocking pipe. The only reader drains the pipe after `i686_bridge_run()` finishes. A guest producing more output than the pipe can hold blocks inside `write()` and cannot reach the drain.

This affects the live runner used by `src/haiku/haiku_x86_launch.c:131–146`.

**Fix.** Write directly to the capture file or drain concurrently. Check final flush and close errors. Add a guest producing more than 1 MiB of output and verify exact contents and exit status.

## MEDIUM

### CPU bridge and syscall ABI

| ID | Location | Root cause and recommended fix |
|---|---|---|
| M01 | `test/haiku/g02/g02_live_svc.c:61–75,236–247` | The decoder reads either two or twelve stack words regardless of actual arity. Valid zero- and one-argument calls at a stack boundary can fail. Decode the exact ILP32 word count, including split 64-bit arguments. |
| M02 | `test/haiku/g02/g02_live_load.c:565–574`, `g02_live_thread.c:129–139`, `g02_live_svc.c:69–71,492` | The thread-return stub pushes EAX at ESP, but the decoder reads the first argument at ESP+4. A join can receive the original thread argument instead of its return status. Construct a complete syscall frame and test deliberately different argument and return values. |
| M03 | `test/haiku/g02/g02_live_svc.c:305–312`, `g02_live_svc_fs.c:451–467` | Failed 64-bit seeks leave EDX unchanged. Sign-extend negative results into EDX and test with a nonzero initial high register. |
| M04 | `test/haiku/g02/g02_live_thread.c:105–140,262–271,368–374`, `g02_live_sched.c:365–378` | Failed spawns strand suspended slots. Successful joins leave exited slots allocated. Reclaim owned stacks, TLS and scheduler slots on rollback and reap. Run more than 64 sequential spawn/join cycles. |
| M05 | `test/haiku/g02/g02_live_port.c:477–496,518–520` | Port reads remove the message before copyout. A copy failure returns without waking blocked writers despite newly available capacity. Validate copyout before committing dequeue, or guarantee writer notification on every dequeue path. |
| M06 | `src/haiku/haiku_dispatch.h:29–36`, `src/syscall_frontends.inc:243–251`, `src/trap_transport.c:456–468`, `test/haiku/g02/g02_live_svc_fs.h:30–31` | Internal errors such as `-2`, `-3` and `-5` reach guests verbatim. They disagree with the Haiku error constants already represented in `test/haiku/g02/g02_live_entry.h:224–238`. Translate manager errors into the appropriate guest `status_t` at the ABI boundary. |
| M07 | `src/haiku/haiku_dispatch.c:291–302,480–508` | The LP64 `thread_info` serializer assumes an 84-byte packed structure. The [Haiku field declaration](https://raw.githubusercontent.com/haiku/haiku/master/headers/os/kernel/OS.h#L286-L297) requires natural alignment of the time fields, producing 88 bytes on arm64. Serialize the full layout and verify every field offset, including trailing stack pointers. |
| M08 | `src/a32_x86.c:38–47`, `src/device.c:448–458,476–478`, `src/a32host.h:301–310,360` | The fallback ioctl validates output-only BOOT fields before filling them and rejects 64-bit translator CPU-state addresses above 4 GiB. Validate only input fields and retain the full translator VA width. This finding concerns the fallback adapter, distinct from the live OS/2 BOOT path. |

### Loaders, binary formats and cleanup

| ID | Location | Root cause and recommended fix |
|---|---|---|
| M09 | `src/os2/os2_load.c:113–130,437–446,516–522` | Only `PTR1632` receives full source-object extent validation. A four-byte fixup at offset 4094 of a 4096-byte object can be partially applied. Validate every record's object and encoded width before allocating or touching pages. |
| M10 | `src/os2/os2_lx_real_fix.c:112–115`, `src/os2/lx_fixup.c:24–29,41–54,109–112` | An `ORD8` record can consume a byte beyond its declared record extent. The synthetic parser likewise bounds its cursor by the whole file. Bound both decoders to the declared fixup section and reject incomplete records. |
| M11 | `src/os2/os2_load.c:23–40,124–131` | LX region allocation precedes the 1024-page limit check. An oversized page span can return unsupported while retaining a committed arena region. Validate the computed page count before allocation or free the region on rejection. |
| M12 | `src/haiku/haiku_ident_elf.h:100–107,132–136` | Searching an entire `PT_NOTE` payload for `Haiku` produces false positives from unrelated descriptions. The 4096-byte cutoff also misses legitimate larger note segments. Parse aligned note records and match the owner field. Replace the bare-string fixture at `test/host/test-haiku-commpage.c:70–73`. |
| M13 | `src/haiku/haiku_elf.c:385–387,403–421`, `src/haiku/haiku_loader.c:361–379,406–445` | Dependency collection silently truncates, duplicate edges exhaust queue capacity before deduplication, and the plan accepts `PT_INTERP` despite its documented exclusion. Reject truncated scans, accept correctly terminated maximum-length names, deduplicate before enqueue, and enforce the same interpreter rule as native launch. |
| M14 | `src/haiku/haiku_hpkg_toc.c:31–65,209–227,243–251,300–308` | Nonempty string tables ignore their declared byte extent. Unknown nested attributes rewind before subtree skipping, consuming an extra nesting level. Use an exact-length string subcursor and begin subtree skipping after the already-consumed container. |
| M15 | `src/haiku/haiku_loader.c:54–69,148–153` | `count_strv()` saturates at 64, making both builders' excessive-count checks unreachable. The 65th and subsequent arguments or environment entries disappear. Detect a non-null element at the limit and reject the overlong vector. |
| M16 | `src/haiku/haiku_area.c:170–175,341–372` | Private-area clone and growth map their destination with final permissions before copying. Copying into a read-only mapping can fault on the host. Stage with writable, non-executable memory, copy from accessible backing, restore final protection and roll back failures. |

### File descriptors, PM and presentation lifecycle

| ID | Location | Root cause and recommended fix |
|---|---|---|
| M17 | `src/haiku/haiku_dispatch.c:104–119,146–150`, `src/haiku/haiku_dispatch_ext.c:347,386,407,435,540` | File operations use a borrowed host descriptor after releasing the FD lock. Concurrent close and reuse can redirect an operation to a different file. Pin through `haiku_dispatch_dup_fd()` and release the duplicate on all exits. |
| M18 | `src/haiku/haiku_dispatch_ext.c:427–440` | `_kern_read_stat(-1, absolute_path, …)` rejects the descriptor before reaching absolute-path resolution. Resolve a descriptor only for descriptor-based or relative-path operations. Add an absolute-path test using `-1`. |
| M19 | `src/os2/os2_ord_dos_ext.c:493–537`, `src/os2/doscalls_base.c:288–296,328–369` | `DosFindFirst` discards the allocated HDIR and advances the cursor after the last record that fits. Repeated calls exhaust search slots and partial enumeration loses a result. Return the search handle, honor the requested count, advance only when space remains, and close failed searches. |
| M20 | `src/os2/os2_ord_dos.c:317–331`, `src/os2/os2_ord_dos_ext.c:176–199`, `src/os2/os2_ord_dos_ext2.c:261–267` | Memory and suballocation handlers allocate before validating result pointers. Subsequent mapping or copyout errors leak allocations. Preflight outputs and release acquired allocations on every later failure. |
| M21 | `src/os2/os2_ord_pm.c:265–284,378,809–821`, `src/os2/os2_win.c:344,384–395,417–421` | Recursive child destruction leaves guest callback bindings behind. Reused HWNDs can dispatch to an old procedure. `WinDestroyWindow` also exposes the core's zero-success convention directly as a guest BOOL. Remove every destroyed HWND's bindings before reuse, update existing bindings in place, and translate the return value to BOOL. |
| M22 | `src/os2/os2_rootless.c:390–396,440–448,533–543,686–695,750–756`, `src/os2/os2_ord_pm_dlg.c:390–393`, `src/os2/os2_menu.c:173–180` | Rootless close posts `WM_QUIT` before the application can handle or veto `WM_CLOSE`. Owner-menu input can become `WM_COMMAND` before the modal filter sees it. Route close through the guest/default procedure and enforce modal ownership before processing user input or changing focus. |

### Additional presentation defects

The following are separate failure mechanisms within the presentation lifecycle and require their own regression coverage.

- **Broker surface lifetime** — `src/haiku/haiku_rootless.c:257–263,280–285`, `src/os2/os2_rootless_broker.c:212–235`, `src/present_mac_broker_connections.inc:317–330`. Haiku constructs no actual CLOSE message. OS/2 sends CLOSE on a separate environment-selected connection, while sweep and shutdown omit it. Stale generations can survive disconnection and exhaust the broker's 64 slots. Send generation-tagged CLOSE on the owning stream before dropping each surface and invalidate open state on reconnect.
- **Broker resize accounting** — `src/present_mac_broker_surfaces.inc:202,288–296,310–335,394–402`. Resize removes the old slot without reserving its replacement. Allocation failure decrements the unsigned surface count a second time. Preserve the reservation across replacement and release it exactly once.
- **Unpaired AppKit mouse releases** — `src/present_mac_input.inc:235–264,558–580`, `src/os2/os2_rootless.c:444–448`. An outside DOWN is rejected, but UP and hover coordinates are clamped into the surface. A click entirely in the letterbox can therefore deliver an unmatched release and alter guest focus. Track accepted presses and clamp only active drags and their corresponding releases. Exercise the margin cases at both 1× and 2×.

These presentation findings are grouped under M22 in the severity summary.

## LOW

| ID | Location | Root cause and recommended fix |
|---|---|---|
| L01 | `src/os2/os2_a32host_srv.c:217–234` | The tiled-LDT helper silently returns success after filling only the supplied capacity. Reject insufficient capacity or define an explicit continuation protocol. The live BOOT sync path has separate validation. |
| L02 | `src/haiku/haiku_hpkg_toc.c:400–405,492–503`, `src/haiku/haiku_hpkg.c:225–241` | Repeated symlink targets overwrite owned strings. Failed package-attribute string duplication leaks the name before the entry count is committed. Reject duplicates and release partially constructed attributes. |
| L03 | `Makefile:4906,5165–5174,5423–5434`, `src/present_mac_broker.c:331–335,630–632` | Three incremental build targets omit the broker's included implementation files. Editing a broker `.inc` can leave a stale test executable. Add shared include prerequisites or generated dependency files. |
| L04 | `test/haiku/g02.mk:6–12` | ABI comparison runs only during relinking. Runtime objects are discovered with a wildcard, allowing removed inputs to disappear from the dependency list. Make parity an unconditional check and consume an explicit matching runtime object manifest. |
| L05 | `src/trap_transport.c:386–391`, `src/syscall_frontends.inc:220–256` | The restart commentary still describes replaying Haiku `WOULD_BLOCK` calls, while the active frontend completes polling and timeout results directly. Update the contract commentary and retain a regression asserting a single trap per completed wait. |

## Test rigor — verified false-positive paths

These test defects are presented separately from the runtime severity counts because they affect confidence in the existing evidence.

| Severity | Location | Finding and correction |
|---|---|---|
| HIGH | `test/haiku/g02/g02_live_gui.c:168–170,294–297,386–389`, `test/haiku/capture-g02.sh:39–48` | A failed snapshot is marked sent, and the shell accepts a log message ending in `FAILED`. Propagate snapshot failure, remove stale outputs before each run, and require a fresh decodable image. |
| HIGH | `test/haiku/g02/g02_live_gui.c:419–423`, `g02_live_main.c:259–261` | A lingering GUI guest is forcibly stopped with exit status zero, producing `LIVE-RC=0`. Preserve a distinct forced-stop result and require an actual guest exit for lifecycle qualification. |
| MEDIUM | `test/os2/run_os2_suite.sh:212–240` | Default mode classifies a post-start crash or timeout as a missing-lane SKIP when the completion marker is absent. Check the exit status first and reserve SKIP for positively identified missing prerequisites. |
| MEDIUM | `test/haiku/test_launch.py:148–165` | Wait tests observe only the low eight bits of process exit status. Positive `9` and `11` can satisfy the same assertions as the required negative Haiku errors. Compare the full X0 value inside the guest and verify that finite waits actually consume time. |
| MEDIUM | `test/os2/run_os2_suite.sh:168–178`, `test/os2/run_os2_rootless_proof.sh:213–216` | Both nonblank-image checks count distinct bytes. A completely solid red image contains two byte values and passes. Compare distinct RGB triples and assert expected visual landmarks. |
| MEDIUM | `test/haiku/g02/g02_live_main.c:82–100,267–270` | Capture ignores `fcntl`, read termination errors, final flush and close failures. Distinguish EOF from errors and propagate every finalization failure. |

I directly reproduced the two image-check weaknesses using in-memory inputs. Both OS/2 predicates returned success for a uniformly red 2×1 PPM. The Haiku snapshot grep also returned success for a message ending in `FAILED`.

## Confirmed invariants and scope boundaries

| Check | Result |
|---|---|
| Detached HEAD | **PASS** — `8431594f` |
| Shared A32H header byte identity | **PASS** |
| Matching i686rt header byte identity | **PASS** |
| Changed C-family file ceiling | **PASS** — 436 files, maximum 900 lines |
| OS/2 and Haiku runtime C syntax | **PASS** |
| G02 runner C11 syntax with matching i686rt headers | **PASS** |
| AppKit and broker Objective-C syntax | **PASS** |
| Host OS/2 and Haiku test syntax | **PASS** |
| Shared ABI invariant translation unit | **PASS** — syntax and compile-time assertions |
| OS/2 and Haiku shell syntax | **PASS** |
| Working tree preservation | **PASS** — clean before and after |

### Header parity

Both requested headers have SHA-256:

```text
f3f3aba8695e2cf7c932ce17cd44fb64fd616b6e988c68acaeea561113176cec
```

The matching `/tmp/rt-astra-r2-i686rt/include/a32host.h` also compares byte-for-byte equal.

The ABI defects above concern how the implementations consume the shared declarations. No header drift was found.

### Dead code and intentional exclusions

`src/guest_identity.c:217–222` explicitly rejects Haiku x86_64 execution, consistent with `hl.1:1448–1449`. Consequently, the x64 boot construction at `src/hl_haiku_boot.inc:371–443` remains dormant through normal launch. I treated this as an intentional unsupported configuration.

The live G02 implementation resides principally under `test/haiku/g02/`, despite its directory name. It is relevant to runtime correctness because the configured Haiku x86 launcher delegates execution to it.

The C11 checks exposed an existing GNU `void *` arithmetic warning at `src/syscall_exec.c:2193`. Git blame attributes that line to `0e061e5e`, before this integration. I did not classify it as a new integration defect.

## Verification commands and limits

Relevant commands included:

```sh
git rev-parse HEAD
git merge-base HEAD master
git --no-optional-locks status -sb
cmp src/a32host.h /tmp/rt-astra-r2-rt/include/a32host.h
cmp src/a32host.h /tmp/rt-astra-r2-i686rt/include/a32host.h
shasum -a 256 src/a32host.h /tmp/rt-astra-r2-rt/include/a32host.h

git diff --name-only --diff-filter=AMR master...HEAD |
  grep -E '\.(c|cc|cpp|h|hpp|inc|m|mm|S)$' |
  xargs awk 'FNR == 901 {print FILENAME}'
```

I used merge base `901a2ece` for the integration-wide line-ceiling check. Syntax checks used the installed Apple Clang and macOS SDK with `-fsyntax-only -std=c11 -Werror=vla -Wall -Wextra -Wpedantic`, the matching project include directories, and `-fobjc-arc` for Objective-C. The G02 check additionally used `-Werror` and the sibling i686rt include paths.

**Verification limits.** The read-only workspace prevented linked builds, generated build products, HVF guest execution, live AppKit interaction and runtime concurrency tests. The findings are based on source-level control-flow verification, ABI comparisons, compiler checks and the isolated assertion probes described above. No runtime reproduction is claimed for the scheduling or shutdown races.

No repository files were modified, committed or pushed.

## Recommended repair order

1. **Native Haiku ABI** — correct startup arguments, stack/TLS separation, address reservations and thread lifecycle.
2. **G02 execution** — fix deadline reuse, clock selection, semaphore continuations, return marshaling and output capture.
3. **OS/2 loading** — correct relocation widths and split patches, then make BOOT failure atomic.
4. **Desktop lifecycle** — resolve broker shutdown, surface ownership, callback reuse and modal input.
5. **Regression evidence** — close the false-positive paths before relying on aggregate suite results.

The shared header and file-size checks are satisfactory. The remaining high-severity defects prevent a positive functional compatibility qualification.