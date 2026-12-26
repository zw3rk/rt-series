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


---

# Round 4 Clean-Context 4-Subagent Review — hyper-linux-integrate (243e1f90)

## Subagent 1
### HIGH

- `test/haiku/g02/g02_live_load.c:345–346`, `test/haiku/g02/g02_live_mm.c:517–522` — Growing a 16 KiB area to 32 KiB leaves the allocation cursor inside its new tail. The next automatic allocation aliases live memory. Search for an unoccupied range and test create → grow → create.
- `test/haiku/g02/g02_live_sem.c:179–191` — Parked acquisitions never decrement the count. `RELEASE_IF_WAITING_ONLY` skips waiters, while `RELEASE_ALL` leaves them unable to acquire. Track pending requests and grant them explicitly.
- `test/haiku/g02/g02_live_sem.c:77,98–99,130` — Immediate semaphore ID reuse lets a woken waiter acquire a replacement semaphore. Allocate fresh IDs and test deletion followed by recreation before retry.
- `test/haiku/g02/g02_live_mutex.c:64–76,92` — Unlock never recycles slots. After 64 distinct mutexes, subsequent acquisitions return success without recording ownership. Recycle idle entries and handle exhaustion explicitly.
- `test/haiku/g02/g02_live_present.c:469`, `test/haiku/g02/g02_live_bitmap.c:542` — At `2^24` pixels, the floating-point loop counter stops advancing, hanging line drawing. Clip endpoints and use bounded integer iteration.

### MEDIUM

- `test/haiku/g02/g02_live_svc_fs.c:504–511` — `write_stat32` truncates file size to 32 bits and block count to 16 bits. A 4 GiB file reports zero size, and 32 MiB reports zero blocks. Encode both complete 64-bit fields.
- `test/haiku/g02/g02_live_svc.c:182–189`, `test/haiku/g02/g02_live_svc_fs.c:122` — `F_DUPFD` applies its minimum only to the host descriptor. Guest minimum 10 can return 3. Enforce the minimum during guest allocation.
- `test/haiku/g02/g02_live_mm.c:446,451,496` — Exact 4 KiB reservations are rounded to 16 KiB, while unreserve compares the original size directly. Preserve guest-page granularity and normalize both operations consistently.
- `test/haiku/g02/g02_live_load.c:358–382`, `test/haiku/g02/g02_live_mm.c:233` — Recreating a deleted anonymous area at the same address retains previous contents. Zero the newly allocated guest interval while preserving adjacent live mappings.
- `test/haiku/g02/g02_live_sem.c:189,250–252,270` — Releasing one unit at `INT32_MAX` produces contradictory counts. `get_sem_count` saturates while `sem_info.count` wraps to `INT32_MIN`. Enforce one representable count policy.
- `test/haiku/g02/g02_live_port.c:230–241`, `test/haiku/g02/g02_live_sem.c:290–302` — Enumeration ignores the requested team. Filter by owner before advancing the enumeration cursor.
- `test/haiku/g02/g02_live_roster.c:628–643` — Runner delivery assumes every message of at least 48 bytes uses the native layout. A 64-byte R5 message has its declared size changed to 80 and its `what` overwritten. Select the layout by magic and retarget accordingly.
- `test/haiku/g02/g02_live_roster.c:676` — An accepted `INT64_MAX` interval overflows when added to a positive timestamp. Reject unrepresentable deadlines or saturate the addition.
- `test/haiku/g02/g02_live_r5.c:95–103,143` — Parsing uses the backing-buffer length after reading `flat_size`. A 17-byte declared message can consume its terminator from byte 18. Bound the cursor to the declared size.
- `test/haiku/g02/g02_live_bitmap.c:840`, `test/haiku/g02/g02_live_viewgeom.c:838` — Both blitters discard valid inclusive rectangles with a one-pixel axis. Handle singleton axes explicitly and test `1×1`, `1×N`, and `N×1`.
- `test/haiku/g02/g02_live_viewgeom.c:773` — `AS_FILL_REGION` paints the bounding frame alongside its member rectangles, filling gaps between disjoint regions. Consume the frame separately.

### LOW

- `src/a32host.h:101–104` — `a32h_proc_t` relies on implicit tail padding. Clang's i686 C11 layout check fails with `60 == 64`. Use `_reserved[32]` in both shared headers. ARM64 layout checks passed.
- `test/haiku/g02/g02_live_svc_attr.c:74` — `%i` requires `int *`, but receives `unsigned int *`. Clang confirms the format mismatch. Parse with `strtoul` and validate against `UINT32_MAX`.
- `test/haiku/g02/check/traps.c:231–232` — The child `receive_data` fixture omits the cdecl return-address slot. The bridge receives `(OUT, 16, G02L_THREAD_EXIT_VA)` instead of `(NULL, OUT, 16)`. Push a dummy word, clean up 16 bytes, and verify a nonempty payload.

*Read-only review at `243e1f90`. Both ABI headers are byte-identical. Verification used source tracing and targeted Clang C11 probes. Guest execution was not performed.*
---

## Subagent 2
- **HIGH** — `src/guest_identity.c:127` — GNU ABI tags for GNU (1) and Solaris (2) resolve to Linux. Map supported OS values explicitly and reject unsupported ABIs.
- **HIGH** — `src/hl_haiku_probe.inc:60` — Ignoring the file-read failure loses Haiku identity evidence for images exceeding the 256 MiB limit. Distinguish unavailable evidence from a successful negative scan.
- **MEDIUM** — `src/os2/os2_lx_real.c:375–379` — Entry EIP and ESP use unchecked 32-bit addition, allowing wrapped initial addresses. Validate object-relative offsets and calculate addresses in `uint64_t` before narrowing.
- **MEDIUM** — `src/os2/os2_lx_real_fix.c:446–467` — Internal target overflow is checked only when an additive exists. Apply the representability check unconditionally before narrowing `taddr`.
- **MEDIUM** — `src/os2/lx_parse.c:163` — A validated absolute page offset exceeding `UINT32_MAX` is truncated when stored. Reject unrepresentable offsets or retain `size_t` throughout.
- **MEDIUM** — `src/os2/ne_parse.c:413–446` — Synthetic NE entry bundles use the entire file as their cursor limit. A truncated entry table can consume subsequent segment bytes and return success. Bound the cursor to the declared entry-table end.
- **MEDIUM** — `src/haiku/haiku_elf.c:142` — The mapper validates only the known program-header prefix, accepting a truncated final entry when `e_phentsize` exceeds that prefix. Validate the complete declared table extent.
- **MEDIUM** — `src/haiku/haiku_elf.c:228–229` — The mapper rejects zero-padded interpreter paths explicitly accepted by `src/haiku/haiku_ident_elf.h:159–162`. Share the interpreter validation rule.
- **MEDIUM** — `src/guest_identity.c:162–163` — Substring matching incorrectly classifies `/opt/linker64/ld-linux-aarch64.so.1` as Android. Match supported Android interpreter paths exactly.
- **LOW** — `src/haiku/haiku_hpkg_toc.c:34–40` — Zero-count string tables accept arbitrary declared contents. Validate the empty-table representation and terminator.
- **LOW** — `src/os2/os2_lx_real_fix.c:564` — Module lookup applies the destination capacity to preceding names, rejecting a requested short name that fits. Apply capacity checks only to the selected module.
- **LOW** — `src/guest_identity.c:731–732` — Positive ELF profile evidence retains stale provenance when the profile value remains unchanged. Set `profile_source` from evidence presence.

Read-only review of `243e1f90`. Selected cases were confirmed through Clang C11 constant-folding probes. Runtime suites were not executed.
---

## Subagent 3
### HIGH

- `src/present_mac.m:382–384` — Borderless Haiku windows use plain `NSWindow`, which cannot become key by default. Keyboard input cannot reach the guest view. Use a subclass overriding `canBecomeKeyWindow`. [Apple documentation](https://developer.apple.com/documentation/appkit/nswindow/stylemask-swift.struct/borderless?language=objc)
- `src/os2/os2_ord_gpi.c:450–451,470–473`, `src/os2/os2_ord_pm.c:793` — Presentation spaces survive window destruction. Recycled HWNDs can inherit stale drawing state or another window’s framebuffer. Invalidate associated spaces before releasing the frame and track temporary versus explicitly owned spaces.

### MEDIUM

- `src/present_mac.m:108–120` — Desktop scaling only refreshes on screen changes and full-screen exit. A backing-scale change on the same display leaves stale sizing. Handle [`windowDidChangeBackingProperties:`](https://developer.apple.com/documentation/appkit/nswindowdelegate/windowdidchangebackingproperties%28_%3A%29?language=objc) through the same sizing routine.
- `src/present_mac.m:459–485` — An exception after assigning `st` sets `setupErr`, but `macOpen` still returns success. Roll back registration, close the partially initialized window, and check `setupErr` before returning.
- `src/os2/os2_ord_pm.c:471–474`, `src/os2/os2_ord_pm_paint.c:108–109`, `src/os2/os2_ord_pm_ext.c:727–728` — Native child creation adds the chrome border, movement omits it, and position queries expose it. Apply consistent client-to-frame conversion and its inverse.
- `src/os2/os2_rootless.c:536–542` — Modal input filtering discards Shift releases belonging to the previous window, leaving subsequent dialog typing capitalized. Process modifier releases before filtering the target.
- `src/os2/os2_ord_gpi.c:496–497` — Mini `WinFillRect` converts extents into inclusive endpoints incorrectly. A 1×1 fill paints 2×2 pixels. Subtract one from both endpoints using 64-bit arithmetic.
- `src/os2/os2_ord_gpi.c:418–428` — `GpiFullArc` reduces 360° to zero, loses negative sweep direction, and can overflow signed coordinate addition. Clamp sweep magnitude to 360°, preserve direction, and calculate coordinates in `int64_t`.
- `src/os2/os2_ord_pm.c:415–417,485–487` — Failed `WM_CREATE` callback setup leaves allocated windows, drawing resources, and active-window state behind. Unwind creation and clear published handles.
- `src/os2/os2_ord_pm_ext.c:541–543,559–560` — Timer wrappers expose internal `0`/`-1` results as PM return values, reversing success semantics. Return the installed [timer identifier](https://www.edm2.com/index.php/WinStartTimer) or Boolean success, and zero on failure.
- `src/os2/os2_ord_dos_ext.c:572–581`, `src/os2/os2_ord_dos_ext2.c:181–190` — `DosCloseMutexSem` never releases its allocation. Eight create/close cycles exhaust the table. Validate and reclaim the live slot on close.
- `src/haiku/haiku_rootless.c:315–321` — Resize commits the replacement buffer, dimensions, and generation before broker opening succeeds. A same-size retry skips reopening. Commit the replacement only after successful opening.
- `src/haiku/haiku_rootless.c:851–858` — PPM statistics consume the writer’s `255\n` header field as pixel data. A black 2×1 image counts as two nonblank pixels. Parse and validate the maximum value before reading the raster.

### LOW

- `src/os2/os2_ord_gpi.c:630` — The fixed 26-byte minimum rejects a valid 16-byte bitmap header with one padded 24-bit pixel row. Validate against `cb_fix` and the calculated raster size.
- `src/os2/os2_ord_live.c:81` — String lookup requires the entire destination capacity to be mapped, rejecting valid short strings near the guest arena boundary. Bound the scan by available mapped bytes and stop at NUL.
- `src/haiku/haiku_dispatch_ext.c:135,281–282` — Package creation time populates `st_ctime`, while macOS serialization reads `st_birthtimespec`. Populate the birth-time field from `e->crtime`.

*Read-only source review at `243e1f90`. No runtime or physical Retina transition tests were run.*
---

## Subagent 4
- **HIGH — `test/haiku/g02/g02_live_load.c:171–185`, `test/haiku/g02/g02_live_main.c:188`** — Missing corpus members leave previously extracted files intact. The aggregate threshold of 11 successful extractions allows stale executables or libraries to satisfy a stock regression run. Use a fresh staging directory and verify the required members individually.
- **HIGH — `test/haiku/g02.mk:14,24,29`** — Switching `RT` while reusing `OUT` can retain binaries linked against the previous translator when the replacement objects have older timestamps. The order-only ABI check cannot invalidate those binaries. Track the selected runtime path with a configuration stamp or isolate outputs per runtime.
- **MEDIUM — `test/haiku/g02/g02_live_mm.c:446,495–496`** — Reserving 4096 bytes records 16384 bytes, but unreserve compares the original size directly. A matching 4096-byte release fails. Preserve guest-range geometry and add an INT 63 reserve/release/re-reserve regression.
- **MEDIUM — `test/haiku/g02/g02_live_mm.c:156–162,477–483`** — Failed address writeback leaves an allocated area or reservation registered. Validate the destination before publication or roll back the state on failure. Test that a subsequent valid retry succeeds.
- **MEDIUM — `Makefile:7947–7949,8030,8280,8482`** — The broker fuzz and sanitizer targets omit `HL_BROKER_DEPS`. Make’s expanded dependency graph confirms that changes to the five broker `.inc` files can leave these test executables stale. Add the missing prerequisites separately from compiler inputs.
- **MEDIUM — `test/os2/check_launch.py:87–90`, `test/os2/run_os2_suite.sh:257–263`** — The non-strict offline suite unconditionally launches stock `BANNER.EXE` whenever the translator exists. An absent corpus consequently fails synthetic launch coverage. Grade BANNER separately, skipping absent prerequisites outside strict mode.
- **MEDIUM — `test/os2/capture_stock_os2.sh:102–106`** — The BANNER validator accepts a completely white 640×400 image. An in-memory probe reproduced exit status `0`. Require contrasting glyph and background pixels in the expected character rows.
- **LOW — `test/haiku/g02/check/traps.c:201–202,216,220`** — Both area-name assertions compare only the first four bytes of `area1` and `area2`, which are identical. Swapped or truncated names pass. Compare the complete names including their terminators.
- **LOW — `test/haiku/test_frame.py:38–45`** — Python optimization removes every framebuffer assertion, allowing the strict frame lane to report success without checking guest status or pixels. Use explicit failure checks or `unittest` assertions.

Header byte identity and the 900-line ceiling passed. The longest scoped C-family file has 895 lines. Full G02 compilation and live execution remain unverified because the paired runtime lacks `i686rt.h` and Darwin objects.
---

