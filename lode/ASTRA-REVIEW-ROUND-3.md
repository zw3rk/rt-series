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


---

# Round 3 — Functional and cross-repo integration review

**Verdict: Integration has release-blocking functional defects.** The A32H 1.3 headers match byte for byte, but the current Haiku G02 build omits required translator objects. Real OS/2 NE executables fail identification, BANNER loses its arguments, and native Haiku startup fails with ordinary host environments.

I completed all four subsystem reviews using four subagents, staggered to accommodate the session’s three concurrent worker slots. I independently checked the findings and ran focused read-only probes.

| Severity | Verified findings |
|---|---:|
| CRITICAL | 0 |
| HIGH | 10 |
| MEDIUM | 16 |
| LOW | 4 |
| **Total** | **30** |

Security and vulnerability discovery were excluded. No source files were modified.

## 1. Review scope and evidence

| Repository | Reviewed revision |
|---|---|
| hyper-linux-integrate | `cbe1ef1ee0aad15b6e4cb8671d86817f3ff907ba` |
| rt-series | `c7db150188aceff8b90c8cbba2c68af1a67cd69b` |
| i686rt | `c8e2d1d2c7aa3587389f6595e7928449c4879896` |

The detached checkout had no `_build/` directory. I located a clean sibling `hyper-linux-integrate` checkout at the identical commit and used its existing binaries for focused execution. I checked the i686rt interface against the committed revision because its working tree contains unrelated ongoing changes.

### Direct execution results

| Probe | Observed result |
|---|---|
| A32H header comparison across all three repositories | **PASS** |
| i686rt `test_g02 --difftest` | **PASS** — 100,000 round trips, zero ESP drift |
| Trap transport | **PASS** — 153 checks, zero failures |
| Linux i386 hello through i686rt | **PASS** — `hello`, exit 0 |
| Synthetic OS/2 LX hello | **PASS** — exit 0 |
| Synthetic OS/2 NE hello | **PASS** — exit 0 |
| Same LX hello through `i686rt-slim` | **FAIL** — exit 2 |
| Genuine Hobbes `jigsaw.exe` | **FAIL** — rejected as non-ELF |
| Hobbes BANNER with and without `HELLO` | **FAIL** — identical usage output |
| Synthetic native Haiku arm64 loader, minimal environment | **PASS** — expected exit 37 |
| Same loader with 65 additional environment entries | **FAIL** — boot validation, exit 1 |
| Darwin32 static Thumb-2 guest, automatic selection | **PASS** — `PASS test_ios_static` |
| Same Darwin32 guest with `--guest-os darwin` | **FAIL** — rejected as 32-bit |
| arm64 iOS bundle dry-run | **PASS** |
| arm64 iOS execution | **BLOCKED** — incomplete local Simulator sysroot |
| OS/2 scale and AppKit coordinate conversion unit | **PASS** |

The passing synthetic NE test and failing genuine NE executable are particularly important. The former does not establish compatibility with historical OS/2 executables.

---

# 2. CRITICAL

No verified critical functional defect that disables every supported workload or the entire runtime.

---

# 3. HIGH

## H01 — Haiku G02 cannot link against current i686rt

**Locations:** `test/haiku/g02.mk:8–15,22–23`, `test/haiku/g02/runtime.objects:38–67`, `i686rt/Makefile:262–268,292`.

The checked-in manifest lists 89 Darwin objects. The translator's `G02_RUNTIME` contains 91.

Missing objects:

- `os/vfork.o`
- `os/native_futex.o`

`nm -g` confirmed that the selected `clone.o` and `syscalls.o` reference `_i686_vfork_start` and `_i686_vfork_release`. Their definitions reside in the omitted `vfork.o`.

Both `g02_live` and `check-traps` inherit this incomplete link set.

**Fix:** Synchronize the manifest with the producer and add an exact set comparison against i686rt's declared `G02_RUNTIME`. Retain the current missing-object and header-parity checks.

## H02 — The official `i686rt-slim` entry point receives invalid arguments

**Locations:** `src/os2_x86.c:208,584–590`, `i686rt/src/main.c:364–369`, `i686rt/Makefile:287–288`.

`hl` always constructs a two-element translator argument vector containing `--g02-x86`. The slim entry point recognizes its basename and requires `argc == 1`.

**Reproduced:** The same `hello_lx.exe` returned 0 through `i686rt` and 2 through its official `i686rt-slim` symlink.

**Fix:** Omit `--g02-x86` when launching the slim basename. Exercise both entry points against the same LX and NE fixtures.

## H03 — Genuine OS/2 NE executables cannot enter the loader

**Locations:** `src/os2/ne_parse.c:56–76,98–117`, `src/os2/os2_a32host_srv.c:87–108`, `src/os2_x86.c:90,444–475`.

The NE parser implements a synthetic header and segment-table layout. Genuine OS/2 executables use different field offsets, linker-version encoding and segment descriptors.

I inspected the cached Hobbes archives directly.

| Executable | Linker field | Parser's segment count | Actual segment count |
|---|---:|---:|---:|
| `jigsaw.exe` | `0x0105` | 25999 | 7 |
| `PMWORLD.EXE` | `0x0105` | 61346 | 12 |
| `e2.exe` | `0x0105` | 20560 | 5 |
| `ecenter.exe` | `0x0105` | 42368 | 3 |
| `efill.exe` | `0x0105` | 35000 | 3 |

All five fail the existing version check. Their subsequent header fields would also be decoded incorrectly.

Actual `jigsaw.exe` launch produced:

```text
not an ELF file
hl: failed to load ELF
```

**Fix:** Implement a genuine NE adapter alongside the synthetic profile, covering shifted segment offsets, eight-byte descriptors, relocation chains, imports and ordinal trampolines. Require these five binaries in the corpus regression.

## H04 — NE stack segments are published as read-only executable memory

**Locations:** `src/os2/os2_load.c:194–207`, `src/os2_x86.c:483–500,658–679,800–804`, `i686rt/src/interp/h_mov.c:351`, `i686rt/src/os/host_bridge.c:419–431`.

The NE stack resides inside the loaded image. The LDT correctly supplies a writable SS descriptor, but `boot_maps()` marks the entire NE image with protection value `5`, meaning read and execute.

The translator independently checks memory writes. A stack-writing instruction such as `PUSH` therefore encounters a protection fault.

The existing hello fixture avoids this condition.

**Fix:** Publish page-aligned permissions derived from NE segment roles. Keep stack and writable data accessible to the interpreter. Add balanced `PUSH`/`POP` and `CALL`/`RET` regression guests.

## H05 — BANNER and other stock LX programs lose their command-line arguments

**Locations:** `src/os2/os2_pib_env.c:30–79`, `src/os2_x86.c:542–543,555–560,613–614`.

The PIB builder serializes a single `image arguments\0` string. BANNER's startup code scans past the executable-name terminator before parsing the argument tail.

The current representation leaves that tail empty.

**Reproduced:**

| Invocation | Output length | Result |
|---|---:|---|
| `BANNER.EXE` | 940 bytes | Usage |
| `BANNER.EXE HELLO` | 940 bytes | Identical usage |

Both outputs had the same SHA-256 digest and exit status 0. The executable's startup disassembly independently confirms the parsing convention.

The builder also silently abandons publication when either string exceeds its 512-byte limit.

**Fix:** Encode the executable name and argument tail as separate NUL-terminated strings. Preserve argument quoting, return construction errors and validate actual BANNER output.

## H06 — The public Haiku gcc2 launcher substitutes demonstration commands

**Locations:** `src/hl_haiku_probe.inc:113–116`, `src/haiku/haiku_x86_launch.c:124–140`, `test/haiku/g02/g02_live_main.c:148–160,216–220`.

The public launcher forwards the program basename without guest arguments. The runner supplies built-in commands:

- `echo` receives `hello`.
- `bash` receives `-c 'echo $((6*7))'`.

It also redirects stdout to `hl-x86.cap`.

Consequently, a request to run stock bash with `-c 'exit 17'` does not execute the requested command.

**Fix:** Forward the guest argument vector explicitly after `--`. Inherit stdout for ordinary launches. Reserve demonstration commands and capture files for explicit test options.

## H07 — Native Haiku rejects ordinary environments containing more than 64 entries

**Locations:** `src/hl_image.inc:426–430`, `src/hl.c:530–534`, `src/haiku/haiku_loader.h:29`, `src/haiku/haiku_loader.c:54–58,68–73`.

The native boot path serializes raw host `environ` before the normal guest environment is constructed. The loader imposes a maximum of 64 entries.

**Reproduced:** The same arm64 synthetic loader returned its expected status 37 with a minimal environment. Adding 65 short variables caused:

```text
hl: Haiku arm64 boot image failed validation; refusing to boot
```

The launch regression constructs a deliberately small environment at `test/haiku/test_launch.py:79–85`, masking this failure.

**Fix:** Construct the guest environment before Haiku boot. Bound serialization by available argument-image space and ABI limits. Test realistic environments and guest HOME propagation.

## H08 — Native Haiku cannot populate subranges of reserved address space

**Locations:** `src/syscall_haiku.inc:44–48,85–117`, `src/haiku/haiku_area.c:329–337`, `src/syscall_mmap.inc:253–258,837–839`.

Reservation creates a tracked `PROT_NONE` mapping. A subsequent exact-address map normally uses `MAP_FIXED_NOREPLACE`. Replacement requires an exact match with the entire registered extent.

A valid sequence such as reserving 16 KiB and mapping a 4 KiB constituent region therefore fails.

The G02 implementation explicitly recognizes this loader behavior at `test/haiku/g02/g02_live_mm.c:355–359`.

**Fix:** Track owned reservation intervals, split them on partial commitment and preserve the remaining reserved ranges. Add reserve, partial map, second map and unreserve integration tests.

## H09 — Valid broker input bursts can disconnect and hang PM applications

**Locations:** `src/present_mac_broker.c:128,136`, `src/present_mac_broker_client.inc:176–212`, `src/os2/os2_rootless.c:136–141,630–633`, `src/os2/os2_ord_pm.c:534–535,567–574`, `src/os2/os2_ord_pm_dlg.c:362–372`.

The client drains the socket before parsing buffered input. Its receive buffer holds 4096 bytes, while each event occupies 48 bytes.

| Queued events | Bytes | Current behavior |
|---:|---:|---|
| 85 | 4080 | Parsed |
| 86 | 4128 | Buffer fills and returns `EIO` |

A socketpair model reproduced the boundary.

Broker loss clears the connection while leaving rootless mode enabled. An idle native message loop or modal dialog can then wait indefinitely.

**Fix:** Parse complete records before reading additional bytes. Deliver queued records before reporting EOF. Propagate broker loss into message and modal waits, with explicit reconnection or termination behavior.

## H10 — Native Haiku `--ui mac` never attaches its AppKit window

**Locations:** `src/hl_image.inc:438–449`, `src/haiku/haiku_ui_bridge.c:159–169`, `src/present.c:278–305,425–432`, `src/haiku/haiku_ui_pump.c:128–129,264–271`.

The native bridge allocates a presentation surface without calling `hl_present_mac_window_open()`. The Mac backend consequently returns `ENOSYS` for frames. The pump discards the result.

The hook also supplies synthetic status frames, leaving guest framebuffer presentation disconnected from this path.

**Fix:** Attach the surface through the AppKit main-thread lifecycle or the broker. Propagate presentation failures and connect actual guest frame producers. Verify a real visible frame before accepting this backend.

---

# 4. MEDIUM

| ID | Location and root cause | Recommended fix |
|---|---|---|
| **M01** | `src/hl_haiku_boot.inc:249–258,277–287` and `src/haiku/haiku_elf.c:131`. The initial probe supplies a nonzero base to every target. `ET_EXEC` immediately rejects it, making its later zero-base branch unreachable. | Inspect `e_type` before mapping. Supply zero for `ET_EXEC` and the packed address for `ET_DYN`. |
| **M02** | `src/hl_segments.inc:7–8,32,304–309` and `src/hl_mappings.inc:43–52,116–127,217–225,271–284`. Haiku skips generic ELF copying but still receives generic Linux mappings and instruction-cache invalidation at the Linux PIE address. | Exclude active Haiku images from both generic mapping loops. Invalidate the actual loader, target and entry-stub executable ranges. |
| **M03** | `src/haiku/haiku_dispatch.c:346–350` and `src/haiku/haiku_area.c:383–392`. Native `_kern_resize_area` reaches a manager that rejects every guest-owned mapping with a nonzero `guest_va`. | Implement native guest mapping resize with synchronized area metadata and page-table updates. Test growth and shrinkage through actual traps. |
| **M04** | `src/haiku/haiku_dispatch.c:256–266,397–398,413–414,439–440`, `src/haiku/haiku_sem.c:47–56,112–115`, `src/haiku/haiku_port.c:54–60,158–165,214–219`. Absolute deadlines become relative durations before locking and are restarted against realtime after locking. | Retain the original deadline and selected clock across lock acquisition and retries. Test delayed acquisition and expired waits against [Haiku timeout flags](https://github.com/haiku/haiku/blob/master/headers/os/kernel/OS.h#L24-L36). |
| **M05** | `test/haiku/g02/g02_live_mm.c:343–349`, `test/haiku/g02/g02_live_svc.c:344–346,677`. `_kern_area_for` writes the ID directly into EAX, then the common epilogue overwrites it with `L_OK`. | Return the area ID through `rc`. Verify `get_area_info(area_for(ptr))` with multiple distinct mappings. |
| **M06** | `test/haiku/g02/g02_live_thread.c:415,428–454`. `_kern_receive_data` returns payload length and always writes the sender pointer. Haiku returns the message code and permits a null sender pointer. | Return `msg_code` and conditionally copy the sender. Test `send_data(tid,42,NULL,0)` against the [upstream implementation](https://github.com/haiku/haiku/blob/master/src/system/kernel/thread.cpp#L3742-L3759). |
| **M07** | `test/haiku/g02/g02_live_port.c:95–99,149–155,308,465,541`. Closing a port retains queued messages, but read and peek operations reject the port before inspecting them. Native behavior at `src/haiku/haiku_port.c:225–229` drains the queue first. | Use a lookup that retains closed ports for reads and peeks. Reject new writes and return the closed-port error after draining. |
| **M08** | `src/haiku/haiku_dispatch_ext.c:113–135`, `src/haiku/haiku_pkgview.c:157–185,201–228`. Absolute package symlinks retain `boot/system/` during resolution. The staged arm64 system package contains real examples including `add-ons/Tracker/TextSearch` targeting `/boot/system/apps/TextSearch`. | Normalize `/boot/system/` and `/system/` at every absolute symlink hop. Preserve relative resolution and add real-package open/stat checks. |
| **M09** | `src/haiku/haiku_dispatch_ext.c:141–184,273–277,443–445`. Package path stat synthesizes zero device/inode values. Descriptor stat instead reports the temporary materialization file's identity and permissions. | Associate stable package-member metadata with open descriptors. Return matching identity and permissions from stat and fstat. |
| **M10** | `src/haiku/haiku_ident_elf.h:156–160`, `src/elf.c:633–639`, `src/hl_haiku_probe.inc:62–65`. Haiku detection rejects Linux `PT_INTERP` strings containing trailing NUL padding. A compiler-evaluated ELF probe returned 0 without padding and −1 with two extra NULs. | Accept zero padding following a terminated interpreter path, consistent with [Linux ELF loading](https://github.com/torvalds/linux/blob/master/fs/binfmt_elf.c#L840-L855). Preserve rejection of unterminated paths. |
| **M11** | `src/hl_identity.inc:79–95`, `src/macho.c:763–780`. The Darwin32 translator route requires automatic guest selection. Explicit `--guest-os darwin` reaches the native 64-bit refusal instead. | Accept a compatible explicit Darwin selection in the translated ARM32 route. Preserve the Linux execution identity of the translator. The automatic and explicit cases were reproduced. |
| **M12** | `src/os2/os2_ord_pm_ext.c:637–640`. PMCALC imports five clipboard ordinals that unconditionally return zero. | Implement clipboard open, empty, set, query and close with guest-accessible text storage. Verify copy/paste across PMCALC fields. |
| **M13** | `src/present_mac_input.inc:210,771,781,828`, `src/present_mac_broker_input.inc:216–223`, `src/os2/os2_rootless.c:641–645`. Keyboard events use surface zero, allowing routing to a previously focused PM window after a native window switch. | Send keyboard, modifier and synthesized release events through the originating `inputSurface`, matching the scoped pointer path. |
| **M14** | `src/os2/os2_ord_pm_ext.c:797–812`, `src/os2/os2_rootless.c:410–416,780–781`, `src/os2/os2_win.c:29–31`. `WinShowWindow(FALSE)` leaves an existing broker surface visible and eligible for input. | Retire hidden native surfaces as `WinSetWindowPos` does at `src/os2/os2_ord_pm_paint.c:102–105`. Republish on show and reject hidden input targets. |
| **M15** | `src/os2/os2_ord_pm.c:534–535,567–580,791–797`. Destroying the active second window clears `s_active`. A timerless `WinGetMsg` can return false after 5 ms while another native window remains alive. | Choose a remaining active window and base native blocking behavior on queue ownership. Test two-window destruction without `WM_QUIT`. |
| **M16** | `src/haiku/haiku_ui_bridge.c:236–257,276–289`. Per-frame PPM capture ignores directory, header, final-close and even explicit `shot_write_ppm()` failures. | Check path construction and all output operations. Propagate failure and count requested captures only after successful completion. |

---

# 5. LOW

| ID | Location and root cause | Recommended fix |
|---|---|---|
| **L01** | `src/haiku/haiku_compat.h:22–33`, `src/haiku/haiku_compat.c:28–36,54–62,80–89`. The helper codecs use ILP32 area/port/thread sizes of 80/72/68 bytes. The stock G02 implementation uses 72/52/76 at `test/haiku/g02/g02_live_entry.h:205–209`. `test/host/test-haiku-compat.c:34–85` round-trips the same incompatible definitions. | Consolidate the wire layouts and test literal stock byte fixtures. Also correct the compat32 argument header and vector terminators at `src/haiku/haiku_loader.h:83` and `src/haiku/haiku_loader.c:154–168`. The live G02 runner has its own implementation. |
| **L02** | `src/haiku/haiku_window.c:145–152`, `src/haiku/haiku_rootless.c:222,309–324`. Focus changes notify the new window only. The previous rootless decorator can remain painted as focused. | Notify and repaint both windows after releasing the window lock. |
| **L03** | `src/hl_app_preflight.inc:549–554`, `src/macho.c:458–473`. `--ipa-dry-run` labels every recognized 64-bit Mach-O as arm64, including incompatible CPU types and arm64e subtypes. | Report architecture from the decoded CPU type and subtype, including unsupported variants. |
| **L04** | `test/os2/verify_os2_visual_gt.py:73–75,790–791,852–853`, `test/os2/run_os2_suite.sh:310–314`. Missing non-strict visual comparisons print `PASS` with `SKIP` embedded in the message, inflating coverage. | Represent skipped comparisons separately and exclude them from successful comparison counts. |

---

# 6. Workload qualification and false-positive checks

Three additional **MEDIUM-priority test-coverage gaps** affect confidence in the runtime findings. They are tracked separately from the 30 functional findings above.

## T01 — OS/2 corpus grading hides loader failures

**Locations:** `test/host/test-os2-corpus.c:120–123,186–191,217–218,287–297`, `test/os2/run_os2_suite.sh:51–59`.

The corpus grader uses successful product identification as a prerequisite for grading. A failed identification becomes a silent skip.

I ran the existing corpus executable against the staged PMWORLD directory.

```text
corpus: 0 pass, 0 struct-only, 1 skip, 0 fail (1 files)
corpus: PASS
```

The combined directories containing the five genuine NE executables and one DLL produced:

```text
corpus: 0 pass, 0 struct-only, 6 skip, 0 fail (6 files)
corpus: PASS
```

The four named LX workloads received these loader grades:

| Workload | Format | Existing corpus grade |
|---|---|---|
| BANNER | LX | PASS |
| COLUMNS | LX | STRUCT — link skip |
| TETRIS | LX | STRUCT — link skip |
| PMCALC | LX | PASS |

The grader also touches only the base page. Actual execution touches all object-backed pages at `src/os2_x86.c:464–468`.

**Fix:** Identify expected OS/2 inputs independently from their MZ/LX/NE signatures. Require successful parsing of known fixtures, touch every object-backed page and distinguish structural, linked and executed coverage.

## T02 — Blank Haiku screenshots and unchanged Pulse frames pass validation

**Locations:** `test/haiku/g02/check/snapshot.py:17–20,36–40`, `test/haiku/g02/g02_live_gui.c:380–383`, `test/haiku/capture-g02.sh:42–45`.

The validator verifies PNG structure and log syntax without comparing decoded pixels against the recorded nonblank count or checksum.

**Reproduced:** An in-memory all-black 320×200 PNG passed with a synthetic `nonblank=0` record and unrelated digest.

The Pulse driver logs identical consecutive frames as a note. The capture script still accepts both.

**Fix:** Recompute pixel statistics, require meaningful client-area landmarks and exercise Pulse with controlled changing input. Require a corresponding change in the relevant display region.

## T03 — Haiku aggregate success includes missing stock workloads

**Locations:** `test/haiku/run_haiku_suite.sh:91–94,145–169`, `test/haiku/run-g02.sh:8–10`, `test/host/test-haiku-boot.c:430–433`.

The suite prints `PASS` for successful processes containing skipped stock checks. Missing translator prerequisites can also leave the aggregate green.

The offline behavior is intentional. Its summary cannot establish zero-skip integration qualification.

**Fix:** Add a strict integration mode requiring the selected corpora, translator, real CLI output, public `hl` launch and GUI workload checks. Report executed, skipped and failed counts independently.

---

# 7. ABI, build and Curated C11 verification

### Header parity

All three headers produced the same SHA-256 digest:

```text
f3f3aba8695e2cf7c932ce17cd44fb64fd616b6e988c68acaeea561113176cec
```

The following comparisons passed:

```sh
cmp src/a32host.h /tmp/rt-astra-r3-rt/include/a32host.h

cmp src/a32host.h \
  ~/Projects/zw3rk/i686rt/include/a32host.h

git -C ~/Projects/zw3rk/i686rt show \
  c8e2d1d:include/a32host.h | cmp - src/a32host.h
```

The A32H 1.3 wire-header requirement is satisfied.

### Source ceiling and syntax

For the touched-file inventory, I used `901a2ece..HEAD`, covering the integrated Haiku and OS/2 changes.

| Check | Result |
|---|---|
| Changed C-family files | 444 |
| Files exceeding 900 lines | **0** |
| Largest file | `test/haiku/g02/g02_live_win.c` — 900 |
| Targeted banned C spellings | None found |
| G02 C syntax with `-Werror` | PASS |
| OS/2 and Haiku runtime syntax | PASS |
| Selected Objective-C and AppKit syntax | PASS |
| 50 OS/2 and Haiku host test translation units | PASS |
| Runtime entry, ELF, syscall, device and Rosetta syntax | PASS using the matching sibling's generated shim header |

Representative compiler checks used:

```sh
clang -std=c11 -Werror=vla -pedantic -Wall -Wextra \
  -Isrc -I"$ZSTD_INCLUDE" -fsyntax-only \
  src/os2/*.c src/haiku/*.c

clang -std=c11 -Werror=vla -pedantic -Wall -Wextra \
  -Isrc -I"$ZSTD_INCLUDE" -fobjc-arc -fsyntax-only \
  tools/os2_mac_broker_main.m src/present_mac.m \
  src/haiku/haiku_clip_mac.m test/haiku/compare-g02.m \
  test/os2/test_appkit_scale.m
```

These results establish the checked syntax and line ceiling. They do not establish a complete successful link.

### Additional passing checks

- `test-os2-waveB`
- `test-os2-waveC-load`
- `test-os2-scale`
- `test-trap-transport`
- `test-haiku-compat`
- `test-haiku-vm-arm64`
- `test-haiku-loader`
- `test-haiku-audio`
- Stock Haiku x86_64 ELF mapping for runtime_loader, libroot, bash and true.

The compatibility helper passed its current tests despite the independent layout discrepancy in L01.

---

# 8. Recommended remediation order

1. **Restore cross-repo build and launch compatibility.** Address H01–H02 first so both translator entry points and the G02 harness are usable.
2. **Repair guest startup contracts.** Address H03–H08, including genuine NE parsing, stack permissions, argument serialization, native environment construction and reservations.
3. **Correct desktop lifecycle failures.** Address H09–H10 and the PM focus, visibility, clipboard and modal-loop defects.
4. **Correct syscall and package semantics.** Prioritize deadline handling, area identities, IPC delivery and package path resolution.
5. **Strengthen workload qualification.** Close T01–T03 and L04 before interpreting aggregate green results as real-workload compatibility.

## Verification limits

The read-only session prevented a clean rebuild, new on-disk fixtures, a fresh G02 link, extraction-based stock gcc2 execution and normal AppKit broker startup. The available arm64 iOS sysroot lacked readable Libsystem or shared-cache prerequisites.

I found no independently verified Retina 2× coordinate defect. The scale unit passed, while live Retina interaction, hardware audio playback, system clipboard exchange and complete stock GUI sessions remain unqualified.

The full compatibility matrix was not run. Both the detached review checkout and matching integration checkout remained clean.