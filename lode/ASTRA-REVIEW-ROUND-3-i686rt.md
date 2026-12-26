# Round 3 Clean-Context 4-Subagent Review — i686rt (a4221d8)

## Subagent 1
- **HIGH** — `src/os/host_bridge.c:534–539,588–589` — The bridge rejects `A32H_DACT_SPAWN_THREAD` and treats `EXIT_THREAD` identically to `EXIT_PROCESS`, contrary to `include/a32host.h:155–158,251,368–373`. Multithreaded OS/2 and Haiku workloads cannot complete the ABI thread lifecycle. Implement worker creation using the supplied registers and FS/GS bases, and distinguish thread termination from process termination.
- **MEDIUM** — `src/os/host_bridge.c:236,262,546` — Boot and protection validation reject the valid final guest page `[0xfffff000, 0x100000000)`. The exclusive endpoint exceeds `UINT32_MAX`. Use 64-bit exclusive endpoints throughout validation and region recording.
- **MEDIUM** — `src/dbt/aot/aot.c:135–151` — `i686_span_mapped_writable()` truncates an exclusive endpoint of `0x100000000` to zero, skipping all region checks and returning true even for an unmapped span. Keep the cursor and endpoint comparison in 64 bits.

**Verification:** `cmp include/a32host.h /tmp/rt-astra-r3-rt/include/a32host.h` passed. No cross-personality AOT key mismatch was found. Static review only, with no guest binaries executed.
---

## Subagent 2
## HIGH

- **`src/dbt/translate.c:379,645`** — Bridge translation starting at page offsets `0xFF1–0xFFF` emits a branch to the unchanged EIP without executing an instruction. Redispatch cannot progress. Emit `I686_EXIT_UNDEF` for interpreter fallback when zero instructions were decoded.
- **`src/dbt/emit_alu.c:386,427`** — `skip_lazy == 2` suppresses CMP subtraction but saves stale `SCR_RES` in the lazy flags descriptor. A fault in a subsequent `add ecx,[esi]` exposes incorrect CMP flags. Emit a non-flag-setting `SUB` whenever the descriptor remains live.
- **`src/dbt/emit_sse.c:714,776`** — Native SSE comparisons ignore MXCSR DAZ and exception flags. `CMPSS` comparing the smallest positive subnormal with zero under DAZ returns false, and signaling predicates lose invalid-operation status on quiet NaNs. Guard exceptional inputs and controls or defer to the interpreter. [CMPPS semantics](https://www.felixcloutier.com/x86/cmpps)

## MEDIUM

- **`src/dbt/emit_sse2.c:376,385`** — `CVTSS2SD` and `CVTPS2PD` bypass floating-point environment handling when widening. DAZ-enabled subnormal inputs produce nonzero doubles. Apply the MXCSR guards and handle exceptional operands before conversion. [CVTSS2SD](https://www.felixcloutier.com/x86/cvtss2sd)
- **`src/dbt/emit_sse2.c:284,331`** — `CVTTSS2SI` and `CVTTSD2SI` discard host precision exceptions. Converting `1.5` produces `1` with MXCSR PE clear, diverging from `src/interp/h_sse.c:312`. Transfer FPSR inexact status into MXCSR. [CVTTSD2SI](https://www.felixcloutier.com/x86/cvttsd2si)
- **`src/interp/h_sse.c:288`** — Binary64 FTZ depends exclusively on host `FE_UNDERFLOW`. Exact subnormal results such as `2^-1022 × 0.5` escape flushing. Detect masked FTZ subnormal results explicitly, return signed zero and set UE/PE. [Intel SDM §11.5.2.5](https://cdrdv2-public.intel.com/843827/253665-sdm-vol-1-dec-24.pdf#page=282)
- **`src/interp/h_x87_math.c:370`** — Default-mode `FSQRT` uses host `sqrt()` without applying guest rounding control or recording precision exceptions. `sqrt(2)` under downward rounding can return the wrong adjacent double. Apply guest RC and propagate precision and rounding status. [FSQRT](https://www.felixcloutier.com/x86/fsqrt)
- **`src/interp/h_x87_math.c:405–406`** — Extended-mode `FRNDINT` converts through `int64_t`, losing negative zero and mishandling rounding across the positive signed-integer boundary. Round the extended significand directly, preserving sign and exponent carry. [FRNDINT](https://www.felixcloutier.com/x86/frndint)
- **`src/interp/h_x87_env.c:65`** — `FLDENV` and `FRSTOR` restore exception-summary bits verbatim. Loading FCW `0x037E` and FSW `0x0001` leaves the pending invalid exception invisible to `FWAIT`. Recompute ES/B using the existing `FLDCW` logic at `src/interp/h_x87.c:200`. [FLDENV](https://www.felixcloutier.com/x86/fldenv)
- **`src/interp/h_seg.c:132`** — Segment faults publish the raw selector as the error code, retaining RPL bits. `MOV SS,AX` with AX `0x0003` consequently reports `#GP(3)` instead of `#GP(0)`. Clear bits 0–1 for synchronous selector faults while preserving TI. [MOV segment-load rules](https://www.felixcloutier.com/x86/mov)
- **`src/interp/seg.c:224`** — Segment loads check descriptor presence before type and privilege. Loading SS with a non-present read-only data descriptor incorrectly raises `#SS` instead of `#GP`. Validate type and privilege before reporting absence. [MOV exception ordering](https://www.felixcloutier.com/x86/mov)

## LOW

- **`src/interp/h_x87_math.c:227`** — Extended-mode `FLDL2T` and `FLDLG2` widen binary64 literals, permanently losing significand bits. Nearest-rounded `FLDL2T` yields `0xD49A784BCD1B8800` instead of `0xD49A784BCD1B8AFE`. Supply extended-precision constants with guest-RC selection. [x87 constant loads](https://www.felixcloutier.com/x86/fld1%3Afldl2t%3Afldl2e%3Afldpi%3Afldlg2%3Afldln2%3Afldz)

*Read-only static review of `a4221d8`. No guest workloads were executed. No verified x18 clobber was found in the scoped files.*
---

## Subagent 3
### CRITICAL

- **`src/rt32/rt32_vm.c:99–104`** — On 16 KiB hosts, replacing a 4 KiB subpage of a writable `MAP_SHARED` file mapping with `MAP_FIXED|MAP_ANONYMOUS` zeroes the original file through its existing mapping. Detach the affected backing before initializing replacement pages, preserving neighboring mappings.

### HIGH

- **`src/os/clone.c:531–554`** — Fork-style `clone` ignores nonzero `newsp` without `CLONE_VM`. The child resumes on the parent's stack, breaking libc clone trampolines. Apply nonzero `newsp` independently of `CLONE_VM`, matching [Linux x86](https://codebrowser.dev/linux/linux/arch/x86/kernel/process.c.html#245).
- **`src/os/clone.c:546–570`** — `CLONE_VM|CLONE_VFORK` uses ordinary `fork()` without parent suspension or shared memory. Failed `posix_spawn` executions cannot propagate `args.err` to the parent. Implement child-exec synchronization and error propagation consistent with [glibc](https://codebrowser.dev/glibc/glibc/sysdeps/unix/sysv/linux/spawni.c.html#389).
- **`src/os/clone.c:92–95`** — Multithreaded `execve` unconditionally returns `-ENOSYS`. Stage the new image, quiesce sibling threads, and retire them on successful replacement, following [execve semantics](https://man7.org/linux/man-pages/man2/execve.2.html).
- **`src/os/clone.c:239–243`, `src/os/sys_pass.c:412–414`** — A wake signal arriving immediately before host `FUTEX_WAIT` is consumed before sleeping. The guest pending bit remains set indefinitely. Implement an interruptible wait protocol that closes the pending-check-to-sleep race.
- **`src/os/signals_i386.c:233–235`** — Thread-directed signals lose `SI_TKILL` and sender PID. [glibc's cancellation handler](https://codebrowser.dev/glibc/glibc/nptl/pthread_cancel.c.html#39) rejects these frames, breaking `pthread_cancel`. Preserve signal origin and populate the complete guest `siginfo_t`.
- **`src/os/signals_i386.c:475–476,510`** — Unconditional host `SA_RESTART` can restart an indefinite futex wait after `SIGALRM`, preventing guest handler execution. Interrupt the wait, deliver the signal, then honor the guest's restart disposition.
- **`src/os/sys_misc.c:66–78,453`** — Darwin guest epoll creation, control, and waits return `ENOSYS` despite the kqueue backend. Wire the syscall handlers to `backend_darwin_net.c` through a guest descriptor table that preserves opaque handles.

### MEDIUM

- **`src/rt32/rt32_elf32.c:449–453`, `src/rt32/rt32_exec.c:99–107`** — Missing `PT_INTERP` becomes `ENOEXEC` instead of `ENOENT`, breaking executable discovery and shell fallback behavior. Preserve interpreter-open errors through image staging. [Linux execve errors](https://man7.org/linux/man-pages/man2/execve.2.html).
- **`src/os/sys_misc.c:186–190,339–345`** — `pselect6` checks pending signals before entering host `pselect` with a null mask. A concurrent wake can disappear in that interval. Use the atomic host-mask transition already implemented for Linux `epoll_pwait`.
- **`src/os/signals_i386.c:298–307`** — Handler entry retains interrupted floating-point state and TF/RF. Initialize guest floating-point state and clear DF/TF/RF after saving the frame, matching [Linux x86 signal delivery](https://raw.githubusercontent.com/torvalds/linux/master/arch/x86/kernel/signal.c).
- **`src/os/backend_darwin.c:509–553`** — Darwin signal numbers and mask operations are passed through as Linux values, and mask bits use `i` instead of `i-1`. Translate signal numbers and operations explicitly and correct both mask conversion directions.

*Read-only source review at `a4221d8`. No runtime tests were executed. The sibling `hyper-linux` checkout was unavailable, so live cross-repository behavior remains unverified.*
---

## Subagent 4
- **HIGH** — `Makefile:365`, `src/os/sys_ipc_internal.h:33–34`, `src/os/structs_i386.h:46–50`, `src/os/sys_pass_io.c:123` — Both advertised native Linux architectures fail strict compilation against glibc 2.42. IPC member names differ, host timestamp macros collide with guest fields, and `dup3` lacks a declaration. Add libc-specific IPC accessors, isolate guest field names, and expose the required GNU declarations.

- **MEDIUM** — `Makefile:231` — `make -n test-p4-hl` fails with `No rule to make target '_build/test_p4_glibc'`. The recipe regression precreates the missing fixture, masking the defect. Add a dynamic i386 glibc fixture rule with source dependencies.

- **MEDIUM** — `Makefile:129–130` — RC1 never selects the interpreter. AArch64 defaults to DBT, so interpreter regressions can escape acceptance. Explicitly set `I686RT_ENGINE=interp`.

- **MEDIUM** — `Makefile:142–146` — Both BusyBox checks accept exit zero without verifying the required `ok` output. Capture stdout, preserve exit status, require an exact `ok` line, and bound execution.

- **MEDIUM** — `Makefile:193–195` — With inherited `I686RT_X87=80`, both golden comparisons exercise extended precision. Explicitly select `--x87-64` for the first invocation and retain `--x87-80` for the second.

- **MEDIUM** — `tests/unit/test_l3c.c:173,197,308,311–312` — Both backward-jump fixtures begin execution at their `HLT` sentinel. Neither engine executes the backward branch. Start at offsets 3 and 5 respectively and assert the destination.

- **MEDIUM** — `tests/unit/test_l3a.c:196–208,256–273` — The memory-destination ADD cases overwrite DBT results during oracle initialization and compare only registers, flags and EIP. Missing or incorrect stores can pass. Snapshot and compare affected guest memory.

- **LOW** — `tests/unit/test_l3b.c:110,130,151` — Three advertised scale-four addressing cases encode scale one. Change their SIB bytes from `0x11` to `0x91` and from `0x33` to `0xB3` respectively.

- **LOW** — `tests/unit/test_l2c.c:243–244` — The standalone IPC driver fails strict AArch64 musl compilation because `key` and `seq` are hidden under the prescribed feature macros. Use portable host-member accessors and include the driver in the build matrix.

Header `cmp` and `make check-line-limits` passed. Verification was read-only, using compiler syntax checks and Make dry runs. Guest workloads were not executed.
---

