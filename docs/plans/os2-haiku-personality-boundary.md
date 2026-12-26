# Class-A `i686rt` & `hyper-linux` OS/2 and BeOS/Haiku Personality Boundary (`docs/plans/os2-haiku-personality-boundary.md`)

**Status** — The phase 1 and 2 CPU work has landed in `rt-series` and
`i686rt`. The [ABI 1.3 header](../HOST-CONTRACT.md#45-g02-x86-for-class-a-i686-guests-abi-13)
and `i686rt-slim` use a standalone mock for verification. The host-side
milestones below remain separate. No live personality or HVF result is claimed.

In `i686rt`, `make test-g02` runs hand-encoded instruction streams through
the real decoder and mock host. On AArch64, 100,000 flat-to-16-bit round-trips
compare interpreter and DBT registers, flags and return addresses at every
service exit. The nested 386 and 286 gates return with zero ESP drift.
These are synthetic thunk fixtures. Vendor binaries remain a host integration gate.

**Reference suite**: the contract-first `v2` specification archived at
`hyper-linux-goals/` (master DAG `personalities.goal`, milestone plan
`personalities.plan`, stratified corpus `corpus/corpus-manifest.yaml` +
`corpus/fetch_corpus.sh`, `40` OS/2 + `40` Haiku `.goal` cards).
Executable `.plan` / `.goal` cards live in their owning repositories;
this document is the cross-repo contract until converged.

**Companion**: [`darwin-personality-boundary.md`](darwin-personality-boundary.md)
(the `G02` / `A32H_ABI 1.2` precedent this document extends to `G02-x86`).

## 1. Core Architectural Rule & Sequencing Gate

1. **`i686rt` Stays a Small, Zero-Dependency Class-A Translator**:
   - Owns **only** x86 CPU execution: portable Curated C11 interpreter
     (`src/interp/`), AArch64 `dbt` + persistent AOT (`src/dbt/`,
     `src/core/`), `--difftest` oracle, 4 GiB guest VM / Soft-TLB
     (`src/vm/`), Linux `i686` ELF userspace (`src/os/`), and the narrow
     versioned external guest-execution & trap contract below
     (`i686rt-slim`, `A32H_ABI 1.3` / `G02-x86`).
   - Carries **zero** `LX` / `NE` loader code, `.RES` / `.hpkg` / BeOS
     `.pkg` parsing, `DOSCALLS` / `PMWIN` / `VIOCALLS` / `DIVE` / `MMOS2` /
     `SOM` / `REXX` emulation, Haiku `_kern_*` syscalls, `runtime_loader`
     logic, GUI, or audio code. `LX` / `NE` / `.RES` / `.hpkg` /
     `DOSCALLS` / `PMWIN` / `_kern_*` / GUI / audio code never enters
     `rt-series`.
2. **`hyper-linux` (`hl`) Owns Both OS Personalities & UI**:
   - Owns all binary loaders (`LX` + fixups, 16-bit `NE`, `.RES`,
     `.hpkg` / `runtime_loader`, BeOS `.pkg` / PackageValet, Haiku
     `packagefs` + `package_daemon`), VFS/path/EA codecs (HPFS/JFS
     case-insensitive paths, host `xattr` / BFS live index), IPC
     (CPIS semaphores, Haiku Areas / Ports / benaphores / `watch_node`),
     Wine-style OS/2 DLLs (`DOSCALLS`, `VIOCALLS`, `KBDCALLS`/`MOUCALLS`,
     `PMGPI`, `PMWIN`, `DIVE`, `MMOS2`, `SOM`, `REXX`, `SO32DLL` sockets),
     Haiku `_kern_*` + `libroot` + `registrar` / `app_server` /
     `media_server` bring-up, and unified macOS UI/audio presentation.
3. **Sequencing Gate (Hard Dependency)**:
   - No `hyper-linux` runtime code changes for `os2` / `haiku` begin
     until the active **Android** and **iOS / `darwin32`** (`ppc-darwin` +
     `a32rt-slim`) workstreams in `hyper-linux` conclude and merge
     cleanly. `os2` and `haiku` then build directly atop the converged
     `/dev/a32host` `G02` server and the unified `hl` host
     surface/audio/xattr layer instead of duplicating or conflicting
     with them.
   - `i686rt`-side `G02-x86` work (`§4` deltas) is **not** gated: it is
     Linux-only CPU work verifiable with the standalone in-process mock
     handler (`§3.5`), so `i686rt` arrives at Phase 1 already capable.

## 2. Guest Architecture Routing Matrix

`HKU-05`'s original `"rt-series x86_64"` assumption is corrected here.
Each Haiku / BeOS guest ISA takes exactly one execution path:

| Guest | Path | Mechanism |
|---|---|---|
| Haiku `arm64` (`r1beta6` / `master`) | Native on Apple Silicon | `hl` HVF (`TPIDR_EL0` TLS, `svc #0` `_kern_*`) |
| Haiku `x86_64` (`r1beta6` / `master`) | Rosetta | `hl`'s existing Apple Rosetta 2 Linux integration (`src/rosetta.c`) |
| Haiku `x86_gcc2` (`r1beta6` / `master`) | `i686rt` via `G02-x86` | 32-bit hybrid ABI, GS TLS, 32-to-64 struct thunks (`HKU-34`) |
| Classic BeOS R5 `x86` (`HKU-33..38`) | `i686rt` via `G02-x86` | PE/ELF quirks + legacy syscall boot (`HKU-33`, `HKU-36`) |
| OS/2 Warp 32-bit `LX` + 16-bit `NE` (`OS2-01..40`) | `i686rt` via `G02-x86` | `0:32` flat on fast AArch64 DBT; `16:16` (`CS.D=0`) seamlessly via `i686rt`'s validated protected-mode engine |
| Haiku `riscv64` (optional follow-on) | `rvrt` | `HL_MEMORY_POLICY_RVRT`, shared-arena AOT path |
| Classic BeOS R4/R5 PowerPC `PEF` (optional follow-on) | `ppc32rt` | `A32H_ARCH_PPC32` bridge, same pattern as `ppc-darwin` |

Routing consequences:
- `hl` dispatches on guest ISA **before** translator selection; no
  64-bit Haiku guest is ever forced into a 32-bit window, and no x86
  guest is ever executed natively under HVF.
- The BeOS R5 `BDirectWindow` fast path (`HKU-37`) and `x86_gcc2`
  compat thunks (`HKU-34`/`HKU-35`) are `hl`-side adapters over the
  same `G02-x86` CPU surface, not translator forks.

## 3. Narrow Cross-Repo Execution Contract (`A32H_ABI 1.3` / `G02-x86`)

`include/a32host.h` extends `A32H_ABI 1.2` (`G02`, `A32H_ARCH_ARM32 = 1`,
`A32H_ARCH_PPC32 = 2`) to `A32H_ABI 1.3` (`A32H_ARCH_I686 = 3U`) with
zero changes to the `1.2` layouts (minor-version handshake only).

### 3.1 x86 CPU State (`a32h_x86_cpu_state_t`)

Flat, fixed-layout, 16-byte aligned struct carrying exactly:
- `eax`, `ecx`, `edx`, `ebx`, `esp`, `ebp`, `esi`, `edi`, `eip`,
  `eflags` (with `VM`/`IOPL` masked on sync);
- x87 / SSE control: `fcw`, `fsw`, `ftw`, `mxcsr`, eight `st[8]`
  80-bit slots (byte image), eight `xmm[8]` 128-bit slots;
- Segments: `seg_sel[6]` (`ES CS SS DS FS GS`), `seg_base[6]`,
  `seg_limit[6]`, `seg_flags[6]` (present / `D` / `B` / type / DPL),
  plus `cs_d` (CS default-size cache) and `ss_b` (SS stack-size cache);
- Thread identity: `tls_fs_base`, `tls_gs_base` (authoritative copies
  of the `FS`/`GS` bases; `hl` restores TIB / Haiku TLS slots from
  these on every exit).
- `state_flags`: `A32H_X86_F_VM86` (guest in `v86` mode; exits report
  real-mode `CS:IP`), `A32H_X86_F_TILED` (thread owns tiled `OS2-09`
  selectors; `hl` keeps them across `execve`-style respawns).

### 3.2 Shared / Synced 8,192-Entry LDT

- `i686rt` keeps the per-process shadow LDT (`ldt[8192]`, free bitmap,
  entries `0..31` pre-reserved under the Linux/Wine policy); `hl`
  mirrors it for ordinal/DLL thunk synthesis. The translator pulls a
  validated batch at BOOT and on
  `A32H_DACT_SYNC_LDT`. The generation travels with each request. Implicit
  tiles need no table copy and explicit entries take precedence.
- `A32H_X86_FEAT_OS2_TILED_512M` capability bit: deterministic O(1)
  tiled selector synthesis `(flat >> 13) | 7` (`OS2-09`). Each 64 KiB
  tile of the bottom 512 MB arena maps to exactly one LDT selector;
  the offset is `flat & 0xffff`. Flat and tiled views stay aliased, and
  writes through either view are immediately visible through the other.
- `A32H_X86_FEAT_UNRESERVE_LDT_LOW32` releases slots `0..31`. Tiling
  implies this feature. Linux keeps the Wine reservation.

### 3.3 Typed Exit Reasons

`run-until-exit` returns one typed reason; `hl` resumes with an action
(`continue`, `deliver-signal`, `exit-process`, `exit-thread`):

- `EXIT_SVC_TRAP`: Haiku `INT 0x63` / commpage `sysenter`; OS/2
  synthetic ordinal trap (DOSCALLS ordinal dispatch) / 16-bit Host
  Call Gate (`type = 0x4` / `0xC`) with copied stack args.
- `EXIT_FAULT`: `#GP(sel)` trapno `13`, `#NP(sel)` trapno `11`,
  `#SS(sel)` trapno `12`, `#PF(va, r/w/x, is_prot)` trapno `14` (guard
  pages, demand fixup, SEH `OS2-06` / `OS2-12`), `#DE` trapno `0`.
  Fault VA, access kind, and selector ride the exit payload so `hl`
  classifies without re-decoding the faulting instruction.
- `EXIT_BKPT` (`int3`, `__builtin_trap` equivalents), `EXIT_ILLEGAL`
  (undefined opcode incl. unhandled `0F` escapes → `hl` may emulate or
  kill), `EXIT_THREAD_EXIT` (`sys_exit` / `DosExitList` thread teardown).
- `EXIT_INTERRUPT` (async cancellation / pending-signal delivery /
  quiescence) is inherited unchanged from `G02`.

### 3.4 AOT Cache Isolation

The v2 AOT block serializer checks both the personality tag (`I686_LINUX`,
`I686_OS2` or `I686_HAIKU_X86GCC2`) and the full BOOT ABI hash. Hosts
must assign distinct hashes to incompatible ABIs sharing a tag. The mock
tests cross-personality rejection for identical code. The file cache backend
remains outside this slice.

### 3.5 Standalone In-Process Mock Handler

`a32h_darwin_handler_fn` is generalized to an arch-tagged
`a32h_trap_handler_fn`: `i686rt` tests all of `OS2-07..11` and `HKU-34`
behavior against a mock that synthesizes ordinal traps, call-gate
transitions, `#GP`/`#PF` faults, and GS-base switches **without `hl`
or HVF**. Every `§4` delta lands with its mock-harness test; `hl`
integration then only proves the real handler matches the mock.

## 4. Baseline Audit: `i686rt` (`src/interp/seg.h` `L7a`) vs. the 5 Surgical Deltas

Already implemented and frozen (evidence in `../i686rt/src/`):
- `ldt[8192]` shadow + free bitmap with `0..31` pre-reserved (Wine
  policy), `i686_desc_t` (`base` / byte `limit` / `type` / `dpl` /
  `d_bit` / present), `i686_seg_load` SDM validation, generation
  counter for decode-affecting changes (`seg.h`, `seg.c`).
- `CS.D=0` decode routing: non-flat or 16-bit `CS` (or any LDT `CS`)
  routes the block to the interpreter; flat `CS` keeps fast DBT
  eligibility (`seg.h` design pins, `cs_d`/`ss_b` follow CS/SS at
  `seg.c`; operand-size-aware target checks in `h_seg.c`).
- `i686_far_call` / `i686_far_jmp` / `i686_far_ret` with limit/type/DPL
  checks raising `#GP`/`#NP`/`#SS` guest faults; `seg_limit_check`
  alignment path (`R7-43`); `FS`/`GS` bases cached in
  `seg_base[]` on load (`seg.c`) and honored by the DBT flat fast
  path (`[x20, w4, uxtw]` in `emit_mov.c`).

Exactly 5 surgical deltas (all else is `hl` work):
1. **`OS2-07`** — The host populates the TIB. The translator installs
   `initial_fs_base` and loads the per-thread base for `FS:[disp]`.
2. **`OS2-08`** — User-mode descriptor queries include `LAR`,
   `LSL`, `VERR`, `VERW` plus segment-load validation against the
   frozen descriptor cache (the interpreter handles all four).
3. **`OS2-10`** — 16-bit protected-mode decoder completion in the
   translator: honor `CS.D=0` (16-bit operand/address defaults),
   `SS.B=0` (`SP` wrap-around), `0x66`/`0x67` prefixes, and segment
   limit `#GP` enforcement on the hot path.
4. **CPU half of `OS2-11`** — `CALL FAR` / `JMP FAR` / `RET FAR` /
   286 and 386 call gates switch code descriptors at CPL 3. Same-level
   transfers retain the caller’s stack. Host gates receive a checked copy
   of up to 31 parameters. The mock uses hand-encoded 32→16→32 thunks.
5. **CPU half of `HKU-34`** — `x86_gcc2` GS-based 32-bit TLS slots in
   `i686rt` alongside 64-bit hosts (`hl` owns the 32↔64 `_kern_*`
   struct thunks: `stat`, `iovec`, `area_info`, `port_info`,
   `sigaction`).

`OS2-09` (tiled allocator) needs **no** translator decoder delta: it is
`O(1)` selector arithmetic over the `OS2-08` LDT model plus `hl`-side
arena policy, with LDT auto-population as its only `i686rt` touch.

## 5. Exact Ownership Split (6 `rt-series` / `i686rt` Goals vs. 74 `hyper-linux` Goals)

| Subsystem | `i686rt` (`rt-series`) | `hyper-linux` (`hl`) |
|---|---|---|
| x86 CPU, `interp`, AArch64 `dbt`, `--difftest`, Soft-TLB, AOT | **Owner** (`OS2-07`, `OS2-08`, `OS2-10`, CPU halves of `OS2-11` / `HKU-34`, LDT half of `OS2-09` = `6` goals) | Consumer via `G02-x86` |
| Linux `i686` ELF | **Owner** | Auto-dispatches via `hl` |
| `LX` / `NE` / `.RES` / `.hpkg` / `.pkg` loaders, fixups, ordinal linking, `runtime_loader`, `packagefs` | — | **Owner** (`OS2-01..06`, `HKU-01`, `HKU-02`, `HKU-05`, `HKU-06`, `HKU-33`) |
| Tiled arena policy, `DosFlatToSel`, demand paging, SEH dispatch | LDT auto-population only | **Owner** (`OS2-09` policy, `OS2-06`, `OS2-12`, `OS2-15`) |
| Threads, CPIS semaphores, Areas/Ports/benaphores, `watch_node`, sockets | TLS-base hooks only | **Owner** (`OS2-17`, `HKU-08..14`, `HKU-28`, `OS2-37`, `HKU-18`) |
| `VIO` / `KBD` / `MOU`, PM controls/dialogs/`PMGPI`, clipboard/DnD, `DIVE`, `MMOS2`, `REXX`, `SOM`, INI/IPF profile | **None** | **Owner** (`OS2-19..32`, `OS2-35`, `OS2-36`, `HKU-22..31`, `HKU-37`, minus CPU halves above) |
| Shells, toolchains, daemons, flagship certification, CI harness | Mock-harness vectors only | **Owner** (`OS2-13`, `OS2-14`, `OS2-16`, `OS2-18`, `OS2-33`, `OS2-34`, `OS2-38..40`, `HKU-03`, `HKU-04`, `HKU-07`, `HKU-15..17`, `HKU-20`, `HKU-21`, `HKU-32`, `HKU-38..40`) |

Shared `hl` host services (unified once; `os2` / `haiku` reuse, never fork):
- **`hl_surface`**: rootless Cocoa/Metal windows + headless CI PNG sink
  (extends `ppc-darwin-ui`, iOS presentation; serves `OS2-24`,
  `OS2-29`, `HKU-23..26`, `HKU-32`, `HKU-37`).
- **`hl_audio`**: CoreAudio lock-free ringbuffer PCM sink/source
  (serves `OS2-32`, `HKU-30`, `HKU-31`).
- **`hl_xattr`**: typed BFS `xattr` codec over host extended attributes
  (serves `OS2-13`, `HKU-03`, `HKU-07`, plus iOS/`darwin32` metadata).

## 6. Phased Vertical-Slice Execution Plan (`Step 0` → `Phase 1..5`)

Wave 0 packs `21` mostly disconnected parsers/engines (`OS2-01..04`,
`HKU-01..02`, …); run alone they prove nothing end-to-end. The
corrected schedule below cuts **rung-by-rung vertical slices** — each
phase pairs its `i686rt` CPU delta with the `hl` loader/personality
work needed to run a real guest binary one rung higher.

- **Step 0 — Frozen contracts & corpus staging (`M0`)**:
  `A32H_ABI 1.3` header frozen; `G02-x86` mock harness live in `i686rt`;
  `./corpus/fetch_corpus.sh --tier smoke` populates
  `$HYPER_LINUX_CORPUS_DIR` (Haiku base `.hpkg` + Netlabs
  `kLIBC`/`coreutils` + `20` small Hobbes/BeBits binaries, `<250 MB`).
  Zero proprietary binaries in git (SHA-256 manifest pinned).
  `M0` gate: `OS2-01` unpacks `100%` of sampled Hobbes archives;
  `HKU-01`/`HKU-02` extract `haiku.hpkg` preserving typed `xattr`;
  all Wave 0 unit suites green in CI.
- **Phase 1 — Rung 0 flat CLI end-to-end (`M1`)**:
  `i686rt` lands `OS2-07` + `OS2-08` (+ `OS2-10` decoder start);
  `hl` lands synthetic ordinal trampolines (`OS2-05`), tiled allocator
  policy (`OS2-09`), Rung 0 `DosWrite`/`DosAllocMem`/`DosExit`
  (`OS2-14`, `OS2-15`), `VIO`/`KBD` scancode (`OS2-20`, `OS2-21`),
  Haiku `runtime_loader` + Areas/mmap/threads (`HKU-05`, `HKU-06`,
  `HKU-09`, `HKU-12`) + `x86_gcc2` CPU half (`HKU-34`).
  `--tier ci` (`~3.5 GB`: `500` Hobbes CLI/VIO/PM archives, `200`
  HaikuPorts `.hpkg`, `200` BeOS R5 apps).
  `M1` gate: `hl /boot/system/bin/echo hello` succeeds on `arm64`,
  `x86_64`, and `x86_gcc2`; `hl hello_lx.exe` passes the Rung 0
  `DOSCALLS` smoke; `DosFlatToSel`/`DosSelToFlat` property tests pass
  over the full 512 MB arena.
- **Phase 2 — Rung 2 TUI/shell + 16-bit thunk Rubicon (`M2`)**:
  `i686rt` lands CPU half of `OS2-11` + completes `OS2-10`;
  `hl` lands mixed `LX`/`NE` demand loader (`OS2-06`), file/threading
  (`OS2-16`, `OS2-17`), PM core controls + `PMGPI` bitmaps + `DIVE`
  blitter + `SOM` (`OS2-26`, `OS2-29`, `OS2-31`, `OS2-36`), Haiku shell
  (`HKU-15`), `registrar` + `<50 ms` `launch_daemon` (`HKU-20`,
  `HKU-21`), single-window `app_server` framebuffer (`HKU-23`,
  `HKU-24`), compat struct marshaling (`HKU-35`).
  `M2` gate: `100,000` Watcom/VisualAge 32→16→32 call-gate round-trips
  with zero `ESP` drift; unmodified `app_server` boots `Deskbar` +
  `Tracker` in one host framebuffer window.
- **Phase 3 — Rung 4/5 rootless desktop, audio, toolchains (`M3`)**:
  `hl` lands SEH (`OS2-12`), `EMX`/`kLIBC` self-hosting (`OS2-18`),
  thunked `VIO` TUI (`OS2-22`), dialogs/advanced controls (`OS2-27`,
  `OS2-28`), clipboard/DnD (`OS2-30`), `MMOS2` audio (`OS2-32`), `INI`
  (`OS2-33`), `REXX` (`OS2-35`), sockets (`OS2-37`), `haikuporter`
  (`HKU-17`), networking (`HKU-18`), headless `BApplication` suite
  (`HKU-22`), rootless `HyperLinuxHWInterface` (`HKU-25`, `HKU-26`),
  `BGLView` GL (`HKU-29`), `BDirectWindow` (`HKU-37`).
  `M3` gate: `haikuporter` builds a valid `.hpkg` with networking;
  `StyledEdit` / `WonderBrush` / `Pe` + OS/2 `EPM` run side-by-side as
  rootless host windows with bidirectional clipboard + audio.
- **Phase 4 — Rung 6 flagship certification (`M4`)**:
  `--tier full` (`~28 GB`: commercial OS/2 + BeOS ISOs, full dumps);
  Hobbes CLI/TUI harness (`OS2-38`), *SimCity 2000* / *Galactic
  Civilizations* / *PMView* (`OS2-39`), *VisualAge C++* / *Lotus
  SmartSuite* / *StarOffice 5.1* (`OS2-40`), BeOS R5 flagships
  (`HKU-38`), WebPositive/WebKit SMP stress (`HKU-39`), depot CI
  matrix (`HKU-40`).
  `M4` gate: flagship suites certified; `500+` Hobbes apps green.
- **Phase 5 — Sustained conformance (no gate; regression only)**:
  nightly `--tier ci` + weekly `--tier full` sampling, corpus manifest
  SHA-256 re-pin, zero-regression rule against Linux/X11/Android/iOS
  personalities; headless CI via virtual surface capture throughout.

Concurrency: at most `16` parallel tracks per the master DAG; every
Wave 0/1 goal passes isolated unit/property tests against mock traits
before integration; GUI goals certify deterministically headless.
