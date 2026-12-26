# Round 5 Final Clean-Slate 4-Subagent Sign-Off — i686rt (4fb3509)

## Subagent 1
**VERDICT: FAIL (3 verified findings)**

1. **MEDIUM — `src/os/host_bridge.c:671,710–713`**  
   A worker receiving `EXIT_THREAD | SYNC_LDT` that removes its active DS descriptor fails `reload_segments()`. This suppresses `THREAD_EXIT` and terminates the entire process with status 1. Reproduced against a control returning status 77.  
   **Fix:** Preserve the retiring CPU snapshot before descriptor synchronization and deliver its exit notification without reloading removed descriptors.

2. **MEDIUM — `src/os/host_bridge.c:287–292,374–376`**  
   BOOT and resume load DS/ES/SS before installing new TLS descriptors. A valid shared DS/FS selector therefore fails when both are supplied together. Reproduced with selectors `0x33` and `0x43`.  
   **Fix:** Install incoming TLS descriptors before resolving dependent segment selectors.

3. **LOW — `src/dbt/aot/aot.c:227–245,286–289`**  
   The writer accepts misaligned site tables, and the reader checks alignment only when `out_sites` is supplied. The same 76-byte payload returned 76 during metadata-only validation and 0 during full decoding.  
   **Fix:** Enforce nonempty site-table alignment consistently during serialization and deserialization, independently of `out_sites`.

The ABI headers are byte-identical. All three findings were reproduced with bounded, in-memory Clang/LLVM probes using the reviewed functions and isolated dependencies. Full integration tests were not run in the read-only workspace.
---

## Subagent 2
**VERDICT: FAIL (16 findings)**

Reviewed detached HEAD `4fb3509f8d08af73a7bb93587b869622c54c48b7`. Findings were verified by static execution-path analysis against ISA references. No runtime tests were performed.

| CRITICAL | HIGH | MEDIUM | LOW |
|---:|---:|---:|---:|
| 0 | 3 | 12 | 1 |

## HIGH

1. **16-bit bit-string addressing accesses the wrong guest memory.**  
   `src/interp/h_bit.c:81,96,99,108` and `src/x86/decode.c:139-145`  
   `BTS word [BX],CX` with `BX=0xfffe`, `CX=16` accesses `DS:10000` instead of `DS:0000`. The signed bit displacement is added after address truncation and segmentation. Apply it before address-size wrapping and segment-base addition. [Reference implementation](https://github.com/qemu/qemu/blob/master/target/i386/tcg/emit.c.inc#L62-L80)

2. **MMX register contents are corrupted by floating-point state serialization.**  
   `src/interp/x87.c:368-375,383-391,403-405` and `src/interp/h_x87_env.c:123,161`  
   Default-mode `FXSAVE` interprets raw MMX payloads as doubles. For example, `0x3ff0000000000000` becomes an extended significand of `0x8000000000000000`. Exact mode also leaves the MMX exponent stale. Preserve physical MMX payloads across save/restore and set bits 79–64 to `0xffff` on MMX writes. [Intel SDM §9.4](https://cdrdv2-public.intel.com/671436/253665-sdm-vol-1.pdf#page=245)

3. **Unmasked x87 arithmetic exceptions are delivered prematurely.**  
   `src/interp/h_x87_internal.h:168-172`, `src/interp/h_x87_arith.c:108-109,122-123`, `src/interp/h_x87.c:16-32`  
   With invalid-operation exceptions unmasked, `FLDZ; FLDZ; FDIVP; FNCLEX; FWAIT` faults at `FDIVP`. The pending exception should survive until a waiting instruction, allowing `FNCLEX` to clear it. Record the pending exception, suppress the result and pop, advance EIP, and defer delivery. [Intel SDM §8.7](https://cdrdv2-public.intel.com/671436/253665-sdm-vol-1.pdf#page=234)

## MEDIUM

4. **Zero-count memory shifts suppress required operand faults.**  
   `src/interp/h_shift.c:136-139`, `src/dbt/emit_alu.c:595-601`, `src/dbt/emit_alu_ext2.c:43-45`  
   `SHL dword [EAX],0` with unmapped `EAX` completes without accessing memory. Preserve the memory access and corresponding DBT fault site while leaving flags unchanged. [SHL specification](https://www.felixcloutier.com/x86/sal:sar:shl:shr)

5. **Masked x87 stack overflow writes an ordinary result.**  
   `src/interp/x87.c:106-119`, `src/interp/h_x87_internal.h:493-494`, `src/interp/h_x87_math.c:234-237`  
   Nine `FLD1` instructions after `FNINIT` leave `ST(0)=1.0`. Masked overflow requires floating-point indefinite. Return a distinct masked-overflow outcome and prevent callers from overwriting the indefinite result. [Intel SDM §8.5.1.1](https://cdrdv2-public.intel.com/671436/253665-sdm-vol-1.pdf#page=228)

6. **Masked x87 stack underflow produces the wrong indefinite encoding.**  
   `src/interp/h_x87_internal.h:104`, `src/interp/h_x87.c:69`, `src/interp/x87_80.c:610-614`  
   In `--x87-80` mode, `FNINIT; FLD ST(0)` constructs a positive quiet NaN. Architectural indefinite has sign bit one. Generate the canonical negative indefinite with `x87_80_nan(..., false, true)`. [Intel SDM Table 4-3](https://cdrdv2-public.intel.com/671436/253665-sdm-vol-1.pdf#page=92)

7. **Exact x87 constant loads ignore directed rounding.**  
   `src/interp/h_x87_math.c:213-220`, `src/interp/x87_80.c:584-596`  
   With downward rounding, `FLDPI` returns significand `0xc90fdaa22168c235` instead of `0xc90fdaa22168c234`. `FLDL2E` and `FLDLN2` likewise use fixed values. Select each constant according to RC without raising precision. [FLDPI specification](https://www.felixcloutier.com/x86/fld1:fldl2t:fldl2e:fldpi:fldlg2:fldln2:fldz)

8. **EMMS ignores pending x87 exceptions.**  
   `src/interp/h_x87.c:559`, `src/interp/h_sse_int.c:708,821`, `src/interp/interp.c:356`, `src/dbt/emit_sse.c:882-886`  
   With an unmasked exception pending after `FLDCW`, `EMMS` clears the tags and advances. It must raise `#MF` before modifying them. Register it for pending-exception checks and guard or decline the DBT emission. [EMMS specification](https://www.felixcloutier.com/x86/emms)

9. **SSE floating-point-to-integer conversions raise spurious denormal exceptions.**  
   `src/interp/h_sse.c:707,717,720`, `src/interp/h_sse_internal.h:143,317,328`  
   `CVTTSS2SI EAX,XMM0` with source bits `0x00000001` and MXCSR `0x1e80` raises `#XM`. The instruction should return zero with precision raised. Use conversion-specific source handling that applies DAZ without raising DE. [CVTTSS2SI specification](https://www.felixcloutier.com/x86/cvttss2si)

10. **MMX low-unpack instructions overread memory.**  
    `src/interp/h_sse_int.c:328,345-347`, `src/interp/h_sse_internal.h:291`  
    `PUNPCKLBW`, `PUNPCKLWD`, and `PUNPCKLDQ` consume an `m32` source but check and load eight bytes. A valid source at offset `0xfffc` in a 64 KiB segment spuriously faults. Load four bytes for these MMX forms. [PUNPCKL specification](https://www.felixcloutier.com/x86/punpcklbw:punpcklwd:punpckldq:punpcklqdq)

11. **Invalid unprefixed quadword-unpack encodings execute.**  
    `src/interp/h_sse_int.c:328-341,351-352`  
    `0F 6C C1` executes with `take=0`, clearing MM0 and changing x87 tags. `PUNPCKLQDQ` and `PUNPCKHQDQ` require `66`. Reject missing mandatory prefixes before reading operands or modifying state. [Encoding table](https://www.felixcloutier.com/x86/punpcklbw:punpcklwd:punpckldq:punpcklqdq)

12. **Protected-mode POPF modifies privileged flags.**  
    `src/interp/h_flagsops.c:28-29,184-187`  
    At CPL3 and IOPL0, `POPF` can clear IF and `POPFD` can modify VIF/VIP. Preserve VIF/VIP and permit IF changes only when CPL permits them. [POPF specification](https://www.felixcloutier.com/x86/popf:popfd:popfq)

13. **Decoder accepts reserved ModRM opcode extensions.**  
    `src/x86/decode.c:792-795`, `src/interp/h_mov.c:162,168,424`  
    `C7 C8 01 00 00 00` executes as `MOV EAX,1` despite using `/1`. The decoder likewise omits `/0` validation for `C6` and `8F`. Validate the opcode extension before dispatch. [MOV](https://www.felixcloutier.com/x86/mov) and [POP](https://www.felixcloutier.com/x86/pop)

14. **Two-byte INT 3 delivers the wrong exception.**  
    `src/interp/h_seg.c:475-479,494-499`, `src/dbt/emit_branch.c:706-715`  
    Flat Linux `CD 03` exits as undefined with unchanged EIP. It should deliver breakpoint vector 3 with EIP advanced by two. Route accessible vector 3 through the trap path. [INT specification](https://www.felixcloutier.com/x86/intn:into:int3:int1) and [Linux IDT](https://github.com/torvalds/linux/blob/master/arch/x86/kernel/idt.c#L61)

15. **Overlength instructions deliver the wrong exception class.**  
    `src/x86/decode.c:231-233,724-725`, `src/interp/interp.c:672-685`  
    Fifteen `66` prefixes followed by `90` produce `#UD` instead of `#GP(0)`. Distinguish exhaustion of the architectural instruction-length budget from invalid encoding and propagate the appropriate exception. [Instruction-length behavior](https://stackoverflow.com/questions/14698350/x86-64-asm-maximum-bytes-for-an-instruction/14698540)

## LOW

16. **DBT fault-site records contain incorrect access widths.**  
    `src/dbt/emit_alu_impl.h:230`, `src/dbt/emit_atomic.c:150`, `src/dbt/emit_branch.c:365-378,516`, `src/dbt/aot/aot.h:53`  
    ALU and atomic sites record bit widths such as `32` where the contract requires byte widths such as `4`. Indirect branch loads record zero. Convert bit widths to bytes and populate branch-load widths. The metadata violation is confirmed. A resulting guest recovery failure was not established.
---

## Subagent 3
**VERDICT: FAIL — 27 verified functional compatibility findings.**

Reviewed detached HEAD `4fb3509f8d08af73a7bb93587b869622c54c48b7`. Findings are based on source tracing, Linux kernel ABI verification, Darwin SDK headers, and bounded native Darwin probes. The read-only workspace prevented an integrated translator build.

### HIGH — 10 findings

| # | Location | Root cause and fix |
|---|---|---|
| 1 | `src/rt32/rt32_vm_mmap.c:256,458` | Waitable `CLONE_VM` peers receive mapping notifications only for anonymous `mmap`. `mremap` publishes none. Peers retain stale mappings after successful guest operations. Publish file-backed mappings and all remap changes through the shared VM observer, preserving backing identity. [Linux clone semantics](https://man7.org/linux/man-pages/man2/clone.2.html) |
| 2 | `src/rt32/rt32_vm_mmap.c:664,731` | Moving a private file mapping copies every mapped byte, including pages wholly beyond EOF. On Linux, that generates `SIGBUS` during `mremap` itself. Preserve the native mapping or copy only accessible pages while retaining EOF fault behavior. [Linux mmap semantics](https://man7.org/linux/man-pages/man2/mmap.2.html) |
| 3 | `src/rt32/rt32_vm_mmap.c:386,391` | Interior file unmapping replaces host memory with `PROT_NONE` before allocating the split tracking descriptor. Descriptor exhaustion then returns `-ENOMEM` with the original VMA still recorded but inaccessible. Prepare all split descriptors before changing host mappings. |
| 4 | `src/os/clone.c:599–626,714` | Process clones always use fork-based creation, while thread clones always use pthreads. Consequently, `CLONE_FILES`, `CLONE_FS`, and independent `CLONE_SIGHAND` sharing semantics are lost. Implement sharing according to each requested flag. [Linux clone semantics](https://man7.org/linux/man-pages/man2/clone.2.html) |
| 5 | `src/os/clone.c:599–620,679` | Non-thread clones ignore `CLONE_SETTLS` entirely. Thread clones silently accept a null TLS descriptor. Validate the descriptor before creation and install it in every requesting child. [Linux x86 copy_thread](https://github.com/torvalds/linux/blob/v6.12/arch/x86/kernel/process.c#L236-L238) |
| 6 | `src/os/signals_i386.c:317–328` | Signal entry retains the interrupted CS, SS, DS, ES and cached segment attributes. An interrupted non-flat or 16-bit LDT context therefore fetches the handler using the wrong base or operand size. Install flat 32-bit user segments and refresh their caches after saving the frame. [Linux IA32 signal entry](https://github.com/torvalds/linux/blob/v6.12/arch/x86/kernel/signal_32.c#L345-L350) |
| 7 | `src/os/syscalls.c:152,165` and `src/os/sys_pass.c:171–175` | Guest `SIGPIPE` dispositions are stored internally, but writes to closed pipes use unmediated host `write`. The default host disposition can terminate the translator even when the guest explicitly ignores `SIGPIPE`. Suppress host termination and deliver guest `SIGPIPE` with the appropriate `EPIPE` result. [Linux pipe semantics](https://man7.org/linux/man-pages/man7/pipe.7.html) |
| 8 | `src/os/backend_darwin_net.c:61,97,111,133,195,206` | Darwin socket domains and address layouts are passed through unchanged. Linux `AF_INET6` is 10, Darwin uses 30. Native IPv4 `getsockname` returned bytes `10 02`, interpreted by the guest as family 528. Translate domains and marshal socket addresses bidirectionally. |
| 9 | `src/os/sys_misc_conv.c:137–151,161–175,188–192` | File-status conversion assumes AArch64 Linux constants on every host. A Darwin probe confirmed guest `F_SETFL(O_NONBLOCK)` succeeds while leaving the pipe blocking. Use native host constants and complete bidirectional flag conversion, including Darwin and x86_64 Linux. |
| 10 | `src/os/sys_misc_conv.c:68–105,220–240` | Darwin record-lock commands, lock types and `struct flock` layout differ from Linux. Guest `F_SETLK` command 6 becomes Darwin `F_SETOWN`. Translate commands and lock types explicitly and construct native `struct flock` values. |

### MEDIUM — 14 findings

| # | Location | Root cause and fix |
|---|---|---|
| 11 | `src/rt32/rt32_vm_mmap.c:605–612` | Relocation unconditionally adds `PROT_WRITE`. Moving a read-only `MAP_SHARED` mapping opened with `O_RDONLY` fails with `EACCES`. Recreate shared file mappings using their original protections. [Linux mmap semantics](https://man7.org/linux/man-pages/man2/mmap.2.html) |
| 12 | `src/rt32/rt32_vm_mmap.c:438–440` | `old_len == 0` is unconditionally rejected. Linux permits this with a shareable mapping and `MREMAP_MAYMOVE` to create another mapping of the same pages. Implement the alias operation. [mremap(2)](https://man7.org/linux/man-pages/man2/mremap.2.html) |
| 13 | `src/rt32/rt32_vm.c:797–831` | A2 heap growth does not clear stale `I686_PAGE_EOF` metadata left by an earlier file mapping and subsequent unmap at the same address. The new anonymous heap page remains inaccessible. Reset backing flags and page state when installing heap storage. |
| 14 | `src/os/sys_misc.c:764–767` | Darwin receives Linux `madvise` values directly. A native probe confirmed `MADV_DONTNEED` returned success while preserving dirty anonymous bytes. Implement Linux discard semantics at guest-page granularity and translate supported advice values. [madvise(2)](https://man7.org/linux/man-pages/man2/madvise.2.html) |
| 15 | `src/os/clone.c:794–801` | Fork children inherit the parent's registered robust-list head. Linux initializes the child's robust-list registration to null. Clear the inherited head and initialize the guest ABI length correctly. [Linux futex initialization](https://codebrowser.dev/linux/linux/include/linux/futex.h.html#67) |
| 16 | `src/os/clone.c:287–291` and `src/os/signals_i386.c:659–661` | Repeated real-time signals use the same single pending bit and sender slot. Two blocked `tgkill` deliveries of the same real-time signal collapse into one. Maintain a per-thread real-time signal queue with ordered sender records. [Linux signal queuing](https://man7.org/linux/man-pages/man7/signal.7.html) |
| 17 | `src/os/sys_pass.c:166–175` | Installing `SIG_IGN` leaves existing blocked pending signals intact. Reinstalling a handler before unblocking can deliver a signal Linux would have discarded. Flush pending instances across affected threads when installing an ignoring disposition. [Linux do_sigaction](https://github.com/torvalds/linux/blob/v6.12/kernel/signal.c#L3954-L3975) |
| 18 | `src/os/signals_i386.c:237–253` | Synchronous `SIGILL` receives zero `si_code` and `si_addr`. Integer divide faults receive `FPE_INTDIV` but no instruction address. Populate the exception-specific code and faulting guest EIP. [Linux x86 traps](https://github.com/torvalds/linux/blob/v6.12/arch/x86/kernel/traps.c#L221-L240) |
| 19 | `src/os/signals_i386.c:367–370,396–400,727–732` | Sigreturn overrides a different stack-derived frame with the recorded frame, restores alternate-stack state only for `SS_AUTODISARM`, and returns `-EFAULT` for unreadable frames. Use the ABI-derived frame, restore valid RT alternate-stack state, and generate guest `SIGSEGV` for bad frames. [Linux IA32 sigreturn](https://github.com/torvalds/linux/blob/v6.12/arch/x86/kernel/signal_32.c#L139-L164) |
| 20 | `src/os/signals_i386.c:681–685` and `src/os/syscalls.c:349,359` | Darwin receives raw guest signal numbers during default termination and raw wait options/status during reaping. Guest `SIGUSR1` becomes Darwin `SIGBUS`. Linux `WCONTINUED` is `0x08`, Darwin uses `0x10`. Translate signals, wait options and encoded child statuses in both directions. |
| 21 | `src/os/backend_darwin_net.c:156–164,172–181` | Linux message flags are passed directly to Darwin. Linux `MSG_DONTWAIT` (`0x40`) becomes Darwin `MSG_WAITALL`, and the preceding readiness wait can block for 30 seconds. Translate message flags and bypass readiness waits for per-call nonblocking operations. [recv(2)](https://man7.org/linux/man-pages/man2/recv.2.html) |
| 22 | `src/os/backend_darwin_net.c:217,225` | Linux socket-option levels and names are forwarded unchanged. A native probe confirmed Linux `SOL_SOCKET/SO_REUSEADDR` (`1,2`) returns `EINVAL` on Darwin, where the corresponding values are `0xffff,4`. Translate option identifiers and payloads. |
| 23 | `src/os/backend_darwin_epoll.c:127–132,324–326` | Watches without `EPOLLIN` or `EPOLLOUT` install no filters. A successfully registered zero-interest pipe therefore cannot report mandatory `EPOLLHUP` when its writer closes. Register underlying hangup/error detection independently of requested readiness bits. [epoll_ctl(2)](https://man7.org/linux/man-pages/man2/epoll_ctl.2.html) |
| 24 | `src/os/sys_misc.c:631,666` | Darwin receives Linux resource numbers directly. Linux `RLIMIT_NOFILE` 7 selects Darwin `RLIMIT_NPROC`, while Linux `RLIMIT_MEMLOCK` 8 selects Darwin `RLIMIT_NOFILE`. Translate resources and infinity values explicitly. |

### LOW — 3 findings

| # | Location | Root cause and fix |
|---|---|---|
| 25 | `src/os/sys_misc.c:638–645` | Legacy i386 `getrlimit(76)` and `ugetrlimit(191)` share the same unsigned conversion. The legacy syscall must clamp both fields to `0x7fffffff`. Apply the signed compatibility clamp only to syscall 76. [Linux old_getrlimit](https://github.com/torvalds/linux/blob/v6.12/kernel/sys.c#L1524-L1544) |
| 26 | `src/os/sys_pass.c:131,306–322` | `PR_SET_NAME` and `PR_GET_NAME` use one process-global buffer and copy exactly 16 bytes without enforcing termination. Thread names overwrite one another, and valid short strings at page boundaries can fail. Maintain per-thread names with bounded 15-byte string reads and NUL padding. [PR_SET_NAME](https://man7.org/linux/man-pages/man2/PR_SET_NAME.2const.html) |
| 27 | `src/os/sys_pass.c:232–242` | `rt_sigpending` rejects every output size other than eight bytes. Linux accepts shorter sizes and copies the requested prefix. Reject oversized requests and copy exactly the requested byte count. [Linux compat_rt_sigpending](https://github.com/torvalds/linux/blob/v6.12/kernel/signal.c#L3086-L3097) |

**Final count — 0 CRITICAL, 10 HIGH, 14 MEDIUM, 3 LOW.** Zero-defect sign-off is withheld.
---

## Subagent 4
**VERDICT: FAIL — 9 verified findings**  
0 critical, 0 high, 3 medium, 6 low.

| Severity | Location | Root cause and fix |
|---|---|---|
| MEDIUM | `Makefile:158,164,168` | `difftest` does not export the computed `I686RT_BIN`. A custom `BUILD_DIR` can build one translator and test another. Pass `I686RT_BIN="$(I686RT_BIN)"` explicitly to every differential invocation. |
| MEDIUM | `tests/unit/test_l1c.c:49,59,157,166` | Decoder doubles interpret bit widths as byte counts. A 32-bit MOV produces shifts of 32 or more, invoking undefined behavior. Confirmed with Clang UBSan instrumentation. Convert widths to bytes before memory operations and use bit widths for register operations. |
| MEDIUM | `tests/unit/test_l4c.c:235,371,386` | Zeroed contexts leave DS null. LOCK memory operations can fault before execution, allowing the misaligned differential to compare identical premature faults. Initialize flat segments and require completion at the HLT sentinel. |
| LOW | `tests/unit/test_l1b.c:578`, `tests/unit/test_l1b_cases.c:331–337` | The test initializes only ALU handlers and expects CLI/STI to modify IF. Both instructions now belong to the segment handlers and raise `#GP(0)` at CPL3. Register those handlers and assert the architectural fault. |
| LOW | `tests/unit/test_l1c.c:867` | The driver omits segment-handler initialization while testing `POP_FS` and `MOV_SwEw`. Initialize the segment handlers and valid flat selectors. |
| LOW | `tests/unit/test_l5a.c:134–137` | The native-emission assertion accepts any three-byte instruction declined at the initial PC. Restrict that exception to the intended LDMXCSR case. |
| LOW | `tests/unit/test_l5a_cases.c:345` | The purported PAUSE bytes decode as `seto %al`, confirmed with `llvm-mc`. Replace them with `F3 90` and check unchanged state. |
| LOW | `tests/unit/test_l5a_cases.c:411,422,430` | Positive quiet NaNs incorrectly expect `0xFFC00000`, and infinity incorrectly requires native execution. Expect `0x7FC00000` and validate the current exceptional-value fallback. |
| LOW | `tests/unit/test_l5b.c:252`, `tests/unit/test_l5b_cases.c:33,135` | Hand-built SIMD instructions set `pfx_opsize` without setting `pfx_66`. Current handlers select the wrong instruction variants. Populate the mandatory prefix consistently or use the production decoder. |

Header comparison passed. All 275 tracked `.c`, `.h`, and `.S` files satisfy the 900-line ceiling. Strict C11 syntax checks passed for the Makefile-selected Darwin arm64 and Linux arm64/x86_64 sources.

The read-only sandbox prevented linking and executing the full test matrix. The standalone test defects above are outside `check-full`, so its success would not establish zero findings.
---


---

# Round 5 Final Clean-Slate 4-Subagent Sign-Off — hyper-linux-integrate (1068091a)

## Subagent 1
**VERDICT: FAIL (10 verified findings)**

0 Critical · 0 High · 5 Medium · 5 Low

### MEDIUM

1. **Expired waits can succeed on late events** — `test/haiku/g02/g02_live_sched.c:238`, `g02_live_port.c:281,419,480`, `g02_live_mutex.c:60`, `g02_live_thread.c:355`  
   Expiry makes a waiter runnable without recording its timeout. A subsequent event wins before retry. Reproduced late message consumption, mutex acquisition and thread reaping. **Fix:** Latch timeout completion when the deadline expires and consume it before retrying the operation.

2. **A granted semaphore acquisition can be lost** — `test/haiku/g02/g02_live_sem.c:142-150`  
   Deleting a semaphore after granting a waiter causes its retry to return `B_BAD_SEM_ID` despite the committed grant. **Fix:** Check the matching stored grant before looking up the semaphore.

3. **Self-suspension fails while another thread sleeps** — `test/haiku/g02/g02_live_thread.c:198-202`  
   The immediate runnable-thread lookup returns `B_BAD_THREAD_STATE` when the only other thread has a pending wake deadline. **Fix:** Use `g02l_wait_runnable()` to wait for the next eligible thread.

4. **Exact-address mappings silently relocate** — `test/haiku/g02/g02_live_mm.c:164-165,283-290`, `g02_live_load.c:366-370`  
   An exact request for zero returned `0x10000000`. A shared clone requesting `0x18000000` also returned `0x10000000`. **Fix:** Distinguish exact placement from automatic allocation and reject unsatisfiable exact requests.

5. **Standard descriptor lifecycle is inconsistent** — `test/haiku/g02/g02_live_svc_fs.c:184-185,198,270`, `g02_live_svc.c:110-111`  
   `dup(1)` returns `B_BAD_FD` while `F_DUPFD` succeeds. After successful `close(1)`, `F_GETFD` and another close still succeed. **Fix:** Track guest standard descriptors through the same lifecycle as other guest descriptors while preserving host capture ownership.

### LOW

6. **Foreign-team queries return local objects** — `test/haiku/g02/g02_live_mm.c:317,565,721`, `g02_live_svc.c:370`  
   Queries for team 42 returned team 1’s areas, threads and image. The handlers discard the team selector. **Fix:** Resolve the current-team alias and validate ownership before enumeration or lookup.

7. **Directory descriptors report regular-file mode** — `test/haiku/g02/g02_live_svc_fs.c:499-500,538`  
   A successfully opened directory returned `st_mode=0x81a4` (`S_IFREG|0644`). **Fix:** Translate the actual host file type into the guest stat layout.

8. **Parent-directory lookup uses the wrong path namespace** — `test/haiku/g02/g02_live_svc_fs.c:249,556-566`  
   `svc_open_dir()` stores the guest path, but `svc_open_parent_dir()` passes its dirname directly to host `open()`. Opening `/boot/system/lib` succeeded while its parent lookup returned `B_BAD_VALUE`. **Fix:** Resolve parent directories through the guest staging mapping.

9. **Relative path normalization disagrees with `getcwd`** — `test/haiku/g02/g02_live_port.c:608-609,629`  
   Normalizing `.` returned `/boot/system/bin` while `getcwd()` returned `/`. **Fix:** Use one guest working-directory source for both operations.

10. **Ready threads are reported as running** — `test/haiku/g02/g02_live_thread.c:476-477`  
    A resumed worker reported `G02L_THREAD_RUNNING` while the main thread remained current. **Fix:** Return `G02L_THREAD_READY` for noncurrent runnable threads.

**Verification scope:** HEAD `1068091a`. Both ABI headers matched byte-for-byte. Findings were reproduced using isolated in-memory Clang/LLVM handler probes with mocked guest-memory access. Full translator and stock guest execution remain unverified in the read-only checkout.
---

## Subagent 2
**VERDICT: FAIL — 14 verified functional findings**  
Commit `1068091a` · 0 CRITICAL · 1 HIGH · 5 MEDIUM · 8 LOW

### HIGH

1. **`src/os2/lx_parse.c:292–316`, `src/os2/os2_lx_real.c:320–323` — Incorrect EXEPACK2 decompression.** Genuine type-5 pages use the synthetic LZSS decoder, then silently fall back to copying compressed bytes. Stock `Clock.exe` page 1 returned `OS2_OK` with `48 55 8b ec` instead of `55 8b ec 83`. Implement the native [EXEPACK2 token grammar](https://cis.temple.edu/~wu/research/publications/Publication_files/The%20Effect%20of%20Compression%20on%20Performance%20in%20a%20Demand%20Paging%20System.pdf#page=9) separately and propagate decoding errors.

### MEDIUM

2. **`src/os2/os2_lx_real_fix.c:387–399` — Absent fixup tables reject valid images.** Zero table offsets cause the parser to interpret the LX signature as a fixup offset. The reproducer returned `OS2_ERR_FORMAT`. Return zero records for a consistently absent fixup section.

3. **`src/os2/os2_lx_real.c:215–217,277`, `src/os2/os2_lx_real_fix.c:346–353` — Physical and logical page counts are conflated.** An object containing one stored page and one explicit zero page returned `OS2_ERR_RANGE` with a physical count of one. Derive and validate the logical descriptor extent independently, then use it for fixup indexing.

4. **`src/os2/os2_lx_real.c:154–180,260–267` — Non-loadable modules are accepted.** Setting module flag `0x2000` on stock `Clock.exe` still returned `OS2_OK`. Read and reject the non-loadable flag before staging. Findings 2–4 follow the [IBM LX specification](https://komh.github.io/os2books/os2tk45/lxref.htm).

5. **`src/guest_identity.c:213–245` — ARM32 ELF incorrectly qualifies for FreeBSD.** `derive_backend()` assigns AArch64 HVF to every non-x86_64 machine. An `ELFCLASS32`/`EM_ARM` FreeBSD probe passed resolution and launch checks, routing the Linux a32rt translator through the FreeBSD personality. Restrict translated ARM32 ELF to supported Linux profiles.

6. **`src/hl_identity.inc:64–67,151–157`, `src/hl_haiku_probe.inc:113–123` — RVRT selection can dispatch a Haiku x86 guest.** The G02 delegation occurs before RVRT compatibility validation. A stock x86_gcc2 Bash probe with `--rvrt-native` reached the delegation callback. Reject incompatible RVRT selections before calling the runner.

### LOW

7. **`src/os2/os2_load.c:389–394,409` — LX gap handling depends on touch order.** An inter-object gap returned `OS2_ERR_RANGE` before touching the adjacent object and `OS2_OK` afterward, changing SEH behavior. Validate object membership before the present-page shortcut.

8. **`src/os2/os2_lx_real.c:381–390` — Zero ESP resolves to the stack object's base.** A 4096-byte stack object at `0x10000` produced `0x10000` instead of `0x11000`. Apply the [LX zero-ESP convention](https://komh.github.io/os2books/os2tk45/lxref.htm) using the object's virtual size. The live translator replaces this stack, limiting the impact to parsed metadata.

9. **`src/os2/os2_lx_real_fix.c:521–525` — Incorrect output-capacity error.** Stock `Clock.exe` decoded 879 fixups with sufficient capacity, but zero capacity returned `OS2_ERR_UNSUPPORTED` instead of `OS2_ERR_NOMEM`. Propagate `emit_for_sources()`’s original status.

10. **`src/haiku/haiku_hpkg_toc.c:205,364,411` — Incorrect default permissions.** Missing permissions leave directories and symlinks at `0644`. All 167 directories in the staged ARM64 Haiku package reported that mode. Apply [Haiku's defaults](https://github.com/haiku/haiku/blob/master/docs/develop/packages/FileFormat.rst#the-archive-format) of `0755` and `0777` respectively, preserving explicit permissions.

11. **`src/haiku/haiku_hpkg_toc.c:434` — Valid non-entry TOC attributes reject packages.** Adding a root `file:mtime` attribute caused `haiku_hpkg_open()` to fail. Follow the [TOC specification](https://github.com/haiku/haiku/blob/master/docs/develop/packages/FileFormat.rst#toc-attributes) by skipping non-entry attributes and their children.

12. **`src/haiku/haiku_loader.c:367–385,454` — Mixed-architecture dependency plans report completion.** Stock x86_64 `bin/true` resolved ARM64 `libbsd.so` and `libroot.so` with `complete=1`, `missing=0`. Retain the executable's machine type and reject incompatible dependency nodes.

13. **`src/haiku/haiku_loader.c:394`, `src/haiku/haiku_pkgview.c:65,89` — Valid filenames containing consecutive periods fail lookup.** A mounted `lib/lib..x.so` dependency was reported missing, while the equivalent single-period name resolved. Check whole path components for `..`.

14. **`src/haiku/haiku_loader.c:343–354,409` — Missing dependency paths are truncated.** A supported 127-byte SONAME produced a 131-byte `lib/` path, but the planner retained only 127 bytes. Size missing-path storage for the complete package-relative path.

Verification used read-only Clang/LLVM `lli` host probes and staged stock packages and executables. No source changes or live HVF execution.
---

## Subagent 3
**VERDICT: FAIL — 28 verified functional findings**  
Revision `1068091ada6fb8e6bff68837e0bae3a71b151ffb`

**CRITICAL: 0 · HIGH: 0 · MEDIUM: 17 · LOW: 11**

### AppKit and rootless lifecycle

| Severity | Location | Root cause and fix |
|---|---|---|
| MEDIUM | `tools/os2_mac_broker_main.m:53–56` | `hl_present_mac_available()` checks backend registration, so the linked broker cannot detect an unavailable WindowServer through this condition. Check actual display availability before selecting the backend. |
| LOW | `tools/os2_mac_broker_main.m:65–76`, `src/present_mac.m:205–215` | App-menu Quit calls `terminate:` directly, bypassing broker shutdown and socket removal. Register a quit handler that sets `s_stop`. |
| MEDIUM | `src/present_mac.m:157–164`, `src/os2/os2_rootless.c:561–565` | The broker vetoes every native close, but the VIO console surface `0x56494F43` has no HWND to receive `WM_CLOSE`. Handle console close separately. |
| MEDIUM | `src/os2/os2_rootless.c:644–650` | Buffered close events target recycled HWNDs. A probe delivered an old window’s close to its generation-2 replacement. Associate input with the originating surface lifetime and discard stale events. |
| MEDIUM | `src/os2/os2_rootless.c:533–545,770–777` | Destroying a window holding Shift leaves `s_shift` set when its release cannot reach the broker observer. A replacement dialog received `A` instead of `a`. Track modifier ownership and clear it on teardown. |
| LOW | `src/os2/os2_rootless.c:103–117` | The 64-entry generation cache evicts live history despite 256 possible HWND slots. A probe reset generation 2 to 1 after storing a 65th HWND. Store generations per HWND slot. |

### OS/2 PM, GUI and controls

| Severity | Location | Root cause and fix |
|---|---|---|
| MEDIUM | `src/os2/os2_ord_pm_ext.c:817–821`, `src/os2/os2_ord_pm_paint.c:110–114` | Showing an initially hidden native frame without resizing queues no initial `WM_PAINT`. The probe confirmed a visible frame with an empty queue. Schedule paint on the visibility transition. |
| MEDIUM | `src/os2/os2_ord_pm.c:503–518,818–823` | Child creation and destruction do not republish the parent surface. Controls can remain missing or visible after removal until an unrelated repaint. Recompose the surviving parent after either operation. |
| MEDIUM | `src/os2/os2_win.c:474–477` | Destroying a menu leaves `parent->menu` pointing at its recycled HWND. A replacement button is excluded from composition and hit testing. Clear the matching menu reference and invalidate the parent. |
| MEDIUM | `src/os2/os2_win.c:445–449,470–477` | Surviving owned windows retain destroyed owner handles. Reuse makes them inherit presentation parameters from unrelated windows. Clear owner references or retire the owned windows during destruction. |
| LOW | `src/os2/os2_ord_pm_dlg.c:533–543` | Failed `WM_INITDLG` callback setup destroys the dialog without restoring the previous active window. The probe observed a dead active HWND. Restore `d->previous` before freeing the dialog. |
| MEDIUM | `src/os2/os2_ord_pm.c:527–542`, `src/os2/os2_ord_pm_ext.c:541` | Timers start against the previous poll’s clock. A 50 ms timer fired immediately after a 100 ms pre-start delay. Synchronize queue time before starting or restarting timers. |
| MEDIUM | `src/os2/os2_ord_pm.c:563–564,787–793`, `src/os2/os2_win.c:283–288` | Queue creation discards the supplied HAB, polling selects the last queue, and terminating one HAB invalidates unrelated queues. Preserve HAB ownership throughout creation, lookup and termination. |
| MEDIUM | `src/os2/os2_ord_pm_ext.c:839–848` | `WinSubclassWindow` records and returns the new procedure without installing it. The probe returned 200 while procedure 100 remained bound. Return the previous procedure and bind the replacement. |
| LOW | `src/os2/os2_ord_pm.c:496–503` | Dynamic native child creation discards the original PM control style. A checkbox created with `0x80000002` retained `pm_style=0`. Preserve the original style separately from translated window flags. |
| LOW | `src/os2/os2_winctl.c:77,96–111` | Button subtype bits overlap visibility and disabled flags. Visible checkboxes reject input and visible radio buttons fail to check. Separate window flags from control subtypes. |
| LOW | `src/os2/os2_winctl.c:742–776` | Drag-and-drop registrations survive window destruction and reset. A replacement HWND inherited the previous window’s dropped filename. Release registration and paths with the window. |

### OS/2 VIO, GPI and profiles

| Severity | Location | Root cause and fix |
|---|---|---|
| MEDIUM | `src/os2/os2_ord_live.c:646–648,662` | `VioGetMode(mode, 0)` returns 87 because the handler interprets HVIO as buffer length and reads a third argument. Decode the two-argument getter independently. |
| MEDIUM | `src/os2/os2_ord_live.c:625–632` | `VioWrtNAttr` wraps writes across rows but performs unwrapped reads. Updating two cells starting at column 79 changed `AB` to `A `. Normalize both coordinates before reading and writing. |
| LOW | `src/os2/os2_ord_live.c:609` | `VioWrtNAttr` and `VioWrtNChar` map the repeat count as source length. A valid single byte at the guest-memory boundary returns 487 for count two. Map one byte. |
| MEDIUM | `src/os2/os2_ord_gpi.c:608,669` | Whole-file BMP decoding ignores `bfOffBits`. A 1×1 red bitmap with pixel offset 58 decoded as black. Preserve and validate the file’s pixel offset. |
| LOW | `src/os2/os2_ord_pmshapi.c:130` | `PrfQueryProfileSize` adds an extra byte to stored lengths, including already terminated strings. Return `e->len`. |
| LOW | `src/os2/os2_ord_pmshapi.c:314–323` | A failed `PrfWriteProfileData` replacement clears an existing valid entry. Validate the source mapping before allocating or modifying the entry. |

### Haiku dispatch and rootless rendering

| Severity | Location | Root cause and fix |
|---|---|---|
| MEDIUM | `src/haiku/haiku_dispatch_ext.c:152,392–397` | Read-only package members expose writable temporary descriptors. Writes alter subsequent reads while `fstat` retains original metadata. Reject writes to packaged descriptors when pinning them. |
| MEDIUM | `src/haiku/haiku_dispatch_ext.c:421–423` | Relative `_kern_read_stat` duplicates cwd sentinels as guest descriptors. Both `-1` and `-100` returned `BAD_FD` for a file successfully opened with the same arguments. Handle cwd sentinels explicitly. |
| LOW | `src/haiku/haiku_dispatch_ext.c:187,213` | Package lookup ignores directory-only and no-follow flags. Honor the requested member type and final-link traversal policy before materialization. |
| MEDIUM | `src/haiku/haiku_rootless.c:568–575` | A broadcast input event preceding a valid snapshot reply causes false `ENOENT`. The decoder probe reproduced this ordering. Consume complete input records until the snapshot reply arrives. |
| LOW | `src/haiku/haiku_rootless.c:195` | Bitmap title fallback ignores `tw`. A six-character title on a 100-pixel frame overwrote the zoom control at `(86,6)`. Clip fallback rendering to `tx + tw`. |

**Verification limits:** All scoped files passed `clang-21 -fsyntax-only`, including both AppKit build variants. The repository’s `test/os2/test_ui_scale.c` passed through LLVM’s in-memory interpreter. Focused C probes and direct source traces established the findings above. Live WindowServer and integrated LX guest tests remained unexecuted because the workspace is read-only and has no prebuilt products. No files were changed.
---

## Subagent 4
**VERDICT: FAIL (9 findings)** — 5 MEDIUM, 4 LOW.

| Severity | File:line | Verified defect and fix |
|---|---|---|
| MEDIUM | `Makefile:788` | `HL_INC` omits `src/os2_x86_ne.inc`. Incremental builds can retain stale NE code in `hl`, `hl-san`, `hl-ubsan` and `test-syscalls-checked`. Add the missing prerequisite. |
| MEDIUM | `Makefile:2416`, `2665`, `3674`, `8145`, `8234` | Host and sanitizer targets omit extracted implementation dependencies, including `elf_map.inc`, `proc_children.inc` and `syscall_mmap.inc`. Tests can execute stale binaries. Track the included files or generate compiler dependency files. |
| MEDIUM | `test/haiku/g02/runtime.objects:38–71` | The manifest contains 91 objects while the paired i686rt master `c9d9e64` requires 98. The mandatory comparison fails. Synchronize the manifest with the intended translator revision and retain the comparison. |
| MEDIUM | `test/os2/run_os2_rootless_proof.sh:93`, `capture_stock_os2.sh:45`, `run_appkit_modal.sh:16`, `capture_vio.py:65` | Checkout-derived socket paths exceed Darwin’s 104-byte `sun_path`. Reproduced `AF_UNIX path too long` with the default 139-byte proof path. Use a short private temporary directory for sockets. |
| MEDIUM | `test/os2/verify_os2_visual_gt.py:891–895` | The button-grid check accepts an erased keypad containing only two correctly positioned face-colored pixels. Verify each of the 16 button faces independently. |
| LOW | `test/os2/verify_os2_visual_gt.py:897–899` | An initial calculator screenshot already displaying 42 passes as zero. Compare the initial digit mask against a zero reference. |
| LOW | `test/haiku/g02/check/snapshot.py:113–119` | A single solid rectangle changing green intensity passes the four-meter Pulse check. Require four separated meter bands with independent segment gains. |
| LOW | `test/haiku/test_routes.py:60–61` | Both valid PT_INTERP cases pass when the launcher returns `-11` with empty output. Reject signal termination and require positive Linux identity evidence. |
| LOW | `test/haiku/test_suite.py:28–30` | Python optimization removes every grading assertion, allowing failed subprocesses to produce a passing result. Use explicit checks or `unittest` assertions. |

The read-only workspace prevented full linked builds and live guest execution. The findings above were verified through dependency inspection, compiler checks and targeted negative controls.
---

