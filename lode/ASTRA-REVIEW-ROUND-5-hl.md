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

