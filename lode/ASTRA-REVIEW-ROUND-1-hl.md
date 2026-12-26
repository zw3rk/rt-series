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