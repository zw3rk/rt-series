# Round 4 Clean-Context 4-Subagent Review — i686rt (9a16482)

## Subagent 1
- **HIGH — `src/os/host_bridge.c:186`** — Whole-context `memcpy` reads `pending_signals` nonatomically during worker creation. A concurrent interrupt request causes a C11 data race. Copy around the signal fields, load `sig_mask` atomically, and initialize the child’s pending set atomically.
- **MEDIUM — `src/dbt/aot/aot.c:297`** — Returning a `dbt_mem_site_t *` into a declared `uint8_t` array permits typed reads that violate C11 effective-type rules, even when aligned. Decode records with `memcpy` into actual `dbt_mem_site_t` objects.
- **MEDIUM — `src/main.c:96–101,176–180`** — `strtoull` accepts negative input through unsigned negation. For example, `-0xffffffff00000000` becomes a valid 4 GiB window base, bypassing the VM parser’s negative-value rejection. Reject negative signs explicitly and check `errno == ERANGE`.
- **LOW — `src/main.c:259`** — Unchecked `strdup` failure leaves `ctx->exec_path` null. Subsequent `%s` diagnostics can invoke undefined behavior. Check allocation before assigning the path.
- **LOW — `src/main.c:364–365`** — C11 permits `argc == 0`, in which case `argv[0]` is null. Passing it to `strrchr` invokes undefined behavior. Guard `argc` before basename detection.

The ABI headers are byte-identical. Findings are from static review at `9a16482`; no runtime tests were run.
---

## Subagent 2
## HIGH

- **`src/dbt/translate.c:466-485`, `src/dbt/emit_alu_ext.c:262-265`** — Dead-flag elimination loses CF across `CMP → SETcc → INC → INC → JC`. The comparison omits its lazy descriptor, then the first INC discards the live NZCV state. Preserve CF across skipped partial flag writers.
- **`src/interp/x87_80_conv.c:572-588`** — Subnormal rounding into the minimum normal value corrupts the significand. Converting `2^-126 − 2^-150` to binary32 produces `0xFFC00000` (NaN) instead of `0x00800000`. Handle the subnormal-to-normal carry separately.
- **`src/interp/x87_80.c:519-524`** — `FSCALE` converts an unsigned magnitude of `2^63` to `int64_t` before saturation. Positive scales can reverse direction, and `-2^63` triggers signed-negation UB on the target. Saturate before conversion and sign application.
- **`src/interp/x87_80_conv.c:63`** — `F2XM1(1.0)` evaluates signed `INT64_C(1) << 63`, which is undefined in C11. Cast `n` to `uint64_t` before shifting.
- **`src/interp/h_sse_internal.h:259-274`, `src/dbt/emit_sse.c:344-353`** — Interpreter MMX accesses use `(TOP + register) & 7`, while DBT `PSHUFW` and interpreter `CVTTPS2PI` use physical registers directly. Nonzero TOP produces different register contents and tags. Unify physical MMX access and tag updates.

## MEDIUM

- **`src/interp/h_x87_internal.h:435-437`** — Directed division rounding uses the remainder sign without accounting for a negative divisor. Round-down of `1 / -3` returns `0xBFD5555555555555` instead of `0xBFD5555555555556`. Reverse the residual sign for negative divisors.
- **`src/interp/h_x87_internal.h:381`** — Default x87 arithmetic compares double results against `FLT_MIN`. An inexact normal result such as `2^-200 / 3` spuriously raises underflow. Use the active precision’s exponent range and proper tininess detection.
- **`src/interp/h_x87_math.c:672-679`** — Default `FSCALE` clamps extreme exponents to ±1075, insufficient across binary64’s full range. Scaling `2^-100` by `2^31` produces finite `2^975` instead of infinity. Use a bound covering the full exponent span.
- **`src/interp/h_x87_internal.h:511,527`, `src/interp/h_x87_arith.c:82-87`** — x87 memory loads and arithmetic discard the conversion helpers’ `X_DE` status. Subnormal operands consequently lose their denormal exception. Propagate conversion status and respect exception masks.
- **`src/interp/x87_80.c:118-123`** — Exact cancellation inherits the first operand’s sign. Under nearest-even, `-1 + 1` incorrectly produces negative zero. Select the zero sign from the rounding mode when opposite magnitudes cancel.
- **`src/dbt/emit_alu_ext2.c:422-437`, `src/interp/h_bit.c:277-283`** — Zero-count memory `SHLD/SHRD` skips the destination read in DBT, while the interpreter performs it. Fault behavior diverges for counts `0` and `32`. Preserve the memory access before the DBT zero-count exit.
- **`src/interp/h_sse.c:99-101`** — `CVTSD2SS/CVTPD2PS` replace every NaN with `0xFFC00000`, losing the source sign and representable payload. Preserve both while quieting signaling NaNs and recording IE.

## LOW

- **`src/interp/h_x87.c:101`** — `FXCH ST(0)` passes identical source and destination regions to `memcpy`, violating C11’s non-overlap requirement. Skip the exchange when `p0 == p1` after validating the operand.

*Read-only static review of `9a16482`. Arithmetic counterexamples were checked independently. No runtime regression suite or sanitizer build was run.*
---

## Subagent 3
## HIGH

- `src/os/clone.c:585–607` — `clone(CLONE_VM | SIGCHLD)` uses `fork()`, giving the child private memory. Invalid `CLONE_THREAD` combinations also succeed. Validate flag dependencies and preserve shared address spaces for non-thread clones. [clone(2)](https://www.man7.org/linux/man-pages/man2/clone.2.html)
- `src/rt32/rt32_exec.c:106–109`, `src/os/clone.c:132–134` — Successful `execve` discards the caller’s robust futex list without walking it. Other processes waiting on owned robust mutexes can hang indefinitely. Run robust-owner cleanup before replacing the old window. [Linux robust mutex semantics](https://man7.org/linux/man-pages/man3/pthread_mutexattr_setrobust.3.html)
- `src/rt32/rt32_vm_mmap.c:153–156`, `src/rt32/rt32_vm.c:110–120` — A2 tracks shared host backing only for files. Replacing a 4 KiB subpage of a fork-shared anonymous mapping with `MAP_PRIVATE | MAP_FIXED` can zero the original shared bytes in the peer. Track anonymous shared backing and detach replacement pages while preserving adjacent sharing. [mmap(2)](https://man7.org/linux/man-pages/man2/mmap.2.html)
- `src/os/sys_misc.c:450–471`, `src/os/backend_darwin_net.c:562` — Darwin checks pending signals before entering `kevent`, leaving a lost-wakeup window. Linux similarly omits `SIGALRM` from the preparation mask. An infinite `epoll_pwait` can hang despite a deliverable signal. Block both wake sources during preparation and provide an atomic or persistent Darwin wake mechanism. [epoll_wait(2)](https://man7.org/linux/man-pages/man2/epoll_wait.2.html)
- `src/os/backend_darwin_net.c:640–647,682–696,723–735` — Darwin futex waiters reside in a process-local list and sleep on private stack words. A second process cannot wake a waiter through shared memory. Implement process-shared wait and wake using shared backing identity. [futex(2)](https://man7.org/linux/man-pages/man2/futex.2.html)

## MEDIUM

- `src/os/backend_darwin_net.c:403–408,464–492` — Closing a monitored descriptor leaves its epoll registration allocated. Reusing that descriptor number causes a false `EEXIST`. Retire registrations when the last reference to the underlying open file description closes. [epoll(7)](https://man7.org/linux/man-pages/man7/epoll.7.html)
- `src/os/backend_darwin_net.c:480,504–519,588–597` — Darwin silently treats `EPOLLET` and `EPOLLONESHOT` registrations as level-triggered. Implement edge transitions and disable one-shot registrations until `EPOLL_CTL_MOD` rearms them. [epoll_ctl(2)](https://man7.org/linux/man-pages/man2/epoll_ctl.2.html)
- `src/os/syscalls.c:419–426` — Guest `SA_RESTART` handling covers only untimed futex waits. Interrupted blocking pipe reads, writes and `wait4` return `EINTR` even when restart is requested. Apply restart handling to eligible syscalls that transferred no data. [signal(7)](https://man7.org/linux/man-pages/man7/signal.7.html)
- `src/os/signals_i386.c:241–243,556–558` — Synchronous `SIGSEGV` always reports `SEGV_MAPERR`, including `mprotect` permission faults. Host `SIGBUS` also becomes guest `SIGSEGV`, including file accesses beyond EOF. Preserve the fault classification and populate the corresponding guest signal and `si_code`. [sigaction(2)](https://man7.org/linux/man-pages/man2/sigaction.2.html) · [mmap(2)](https://man7.org/linux/man-pages/man2/mmap.2.html)
- `src/os/signals_i386.c:262–266,394`, `src/os/sys_pass.c:258–270` — `SS_AUTODISARM` leaves `altstack_onstack` set, preventing installation of a replacement stack inside the handler. Nested `sigreturn` also clears that flag while the outer handler remains active. Derive stack activity from the current guest ESP and honor autodisarm state. [sigaltstack(2)](https://man7.org/linux/man-pages/man2/sigaltstack.2.html)

## LOW

- `src/rt32/rt32_vm_mmap.c:63` — Valid file-backed `MAP_SHARED_VALIDATE` mappings are rejected as conflicting flags. Decode the mapping type explicitly and reject unsupported validation flags with `EOPNOTSUPP`. [mmap(2)](https://man7.org/linux/man-pages/man2/mmap.2.html)
- `src/rt32/rt32_elf32.c:459–462` — An unrecognized ELF interpreter returns `ENOEXEC` instead of `ELIBBAD`. Distinguish interpreter-format failures from main-executable failures. [execve(2)](https://man7.org/linux/man-pages/man2/execve.2.html)

Static review of `9a16482` only. No runtime tests were executed, and test coverage outside the specified files was not inspected.
---

## Subagent 4
- **HIGH — `tests/test_p1_isa.c:88`, `tests/test_p1_isa_internal.h:76–77`, `tests/test_p1_isa_cases.c:289,301`** — The split ISA fixture fails C11 compilation. `ST_EQ`, scratch arrays and several helpers are invisible to the driver, and both `f_imul` prototypes conflict with their definitions. Correct the shared declarations, expose the required definitions and compile both translation units.
- **HIGH — `tests/run_c2_fixtures.sh:77,85`, `tests/c2_rt32_pthread_cancel_repro.c:22`** — Default fixture discovery includes a libc-test reproducer requiring an absent `test.h` and support library. This aborts the entire build. Give the reproducer its own build rule or exclude it from standalone discovery.
- **HIGH — `tests/test_p4_threads_signals.c:418–423`** — Deriving the signal context from `&sig + 4` accesses beyond the C parameter object. Clang `-O2` removes the saved-EIP update entirely. Use an assembly entry shim that passes the actual frame address to C.
- **HIGH — `tests/parity_suite.sh:312–330,333–368,381–406`** — Missing guest executables silently remove mandatory parity categories from the results. Emit a failing `GAP` for every missing required fixture.
- **MEDIUM — `tests/unit/test_l3a.c:268,323,352,361,372`** — Incorrect register initializers defeat the advertised overflow, byte-register, multiply and shift cases. For example, `add ebx,ecx` adds zero and the multiplication reads address zero instead of 21. Use designated register initializers and assert the intended results independently.
- **MEDIUM — `tests/unit/test_l3c.c:296–297,348`** — Both operands of the unequal `CMPSB` case start with `0xEE`. The test repeats the equality path. Change the low byte and assert the expected branch destination.
- **MEDIUM — `tests/test_p4_threads_signals.c:573,595,618–620`** — Parent and child use the same TLS base, allowing ignored `CLONE_SETTLS` to pass. Supply distinct TLS blocks and verify the parent remains unchanged.
- **MEDIUM — `tests/c2_futex_pi.c:244–248,259,283`** — Two waiters concurrently overwrite one `volatile` result, causing a C11 data race and masking individual failures. The prepared timeout is unused. Give each waiter its own result and bounded wait.
- **MEDIUM — `tests/test_recipes.sh:15–18,51–53`** — Both x87 mock modes produce identical 3,195-byte output. Invoking either mode twice passes the supposed dual-mode check. Record invocations and require exactly one of each mode.
- **MEDIUM — `Makefile:121`** — The native ISA oracle has no deadline, container identity, cleanup verification or `PASS` assertion. Use the bounded Docker runner and require successful exit plus an exact `PASS` line.
- **LOW — `tests/test_p4_threads_signals.c:293,491,512,535`** — The purported `IDIV` encoding is unsigned `DIV`, and three continuation assertions compare `1u` with itself. Encode `F7 F9` and verify observable post-return register or flag values.

Header comparison passed byte-for-byte. All in-scope source files satisfy the 900-line ceiling. Review was read-only, with targeted Clang checks and Make dry runs. Docker and runtime suites were not executed.
---

