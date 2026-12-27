# Astra Clean-Context Multi-Subagent Defect Analysis — Round 7

- **Date**: 2026-12-27
- **Auditors**: 6 focused clean-context read-only `codex#gpt-6.3-astra` lanes (S1a `i686rt`, S1b `a32rt`, S2 `rvrt`/`ppc32rt`/`ppc64rt`, S3a `mips32/64`/`loongarch64`, S3b `sparc32/64`/`s390x`, S4 `rt-series`)
- **Total Verified Findings**: **28**

---

## Lane S1a — `i686rt` (2 Findings)

**Round 7 — two mismatches found by static review of six files.**

1. **`src/interp/h_string.c:80–82` — Partial MOVS/STOS writes.** A cross-page word or dword store can modify earlier bytes before a later byte faults. The emitter uses a single width-sized store (`src/dbt/emit_string.c:122–124`). Validate the entire destination before committing the element.

2. **`src/interp/h_bit.c:91–100` — Nonportable negative bit offsets.** BT/BTS/BTR/BTC rely on implementation-defined signed right shifts. A logical shift produces the wrong address for negative indices. Use explicit sign extension and floor division. [C11 §6.5.7](https://open-std.org/jtc1/sc22/wg14/www/docs/n1570.pdf#page=112)

No verified arithmetic or flag defects in CMPS/SCAS, BSF/BSR, or interpreter DIV/IDIV. The six-file limit excluded the divide emitter. No runtime tests performed.

---

## Lane S1b — `a32rt` (5 Findings)

**Five verified mismatches** at `e8ce062`. Reviewed eight source files. Verified decoder masks statically and instruction encodings with `llvm-mc`. No runtime execution.

### 1. A32 QADD family incorrectly raises UNDEF

- **Interpreter:** `src/interp/interp_a32.c:289`
- **Emitter:** `src/interp/interp_a32_dp.c:199`

Missing saturation decode causes QADD/QSUB/QDADD/QDSUB to reach the invalid test-instruction guard.

**Repro:** `QADD r0,r1,r2` (`0xE1020051`), `r1=INT32_MAX`, `r2=1`. Expected `r0=INT32_MAX`, `Q=1`. Interpreter returns `A32_EXIT_UNDEF`.

**Fix:** Decode `0x0F900FF0 == 0x01000050` before generic data processing. Use `int64_t` intermediates and sticky Q. [ARMv7 ARM A8-250](https://www.cs.utexas.edu/~simon/378/resources/ARMv7-AR_TRM.pdf)

### 2. A32 SSAT/USAT missing from interpreter

- **Interpreter:** `src/interp/interp_a32.c:663-760`
- **Working Thumb equivalent:** `src/interp/interp_t32_step.c:536-565`

Both valid A32 saturation instructions fall through the media decoder to UNDEF.

**Repro:** `SSAT r0,#8,r1` (`0xE6A70011`), `r1=128`. Expected `r0=127`, `Q=1`. Likewise `USAT r0,#8,r1` (`0xE6E80011`), `r1=-1`, expects zero and Q set.

**Fix:** Add A32 saturation decoding, including immediate shifts and signed versus unsigned saturation widths. [ARM SSAT specification](https://fooptrvoid.github.io/arm-mra-2024-12-isa-aarch32/ssat.html)

### 3. A32 SMULW/SMLAW incorrectly raises UNDEF

- **Interpreter:** `src/interp/interp_a32.c:490,289`
- **Emitter:** `src/interp/interp_a32_dp.c:226-235`

The interpreter recognizes halfword-by-halfword multiplication but misses word-by-halfword variants.

**Repro:** `SMULWB r0,r1,r2` (`0xE12002A1`), `r1=65536`, `r2=2`. Expected `r0=2`. Interpreter returns UNDEF.

**Fix:** Multiply signed 32-bit and selected signed 16-bit operands in `int64_t`, extract bits `[47:16]`, and implement accumulation with Q overflow detection. [ARMv7 ARM A8-358](https://www.cs.utexas.edu/~simon/378/resources/ARMv7-AR_TRM.pdf)

### 4. A32 SMLALxy missing from interpreter

- **Interpreter:** `src/interp/interp_a32.c:490,289`
- **Emitter:** `src/interp/interp_a32_dp.c:236-240`

All four signed halfword long-accumulate variants miss the specialized decoder.

**Repro:** `SMLALBB r0,r1,r2,r3` (`0xE1410382`), `r0=r1=0`, `r2=2`, `r3=3`. Expected `r1:r0=6`. Interpreter returns UNDEF.

**Fix:** Decode the emitter's `0x0FF00090/0x01400080` mask-value pair and accumulate the signed product modulo `2^64` using `uint64_t`. [ARM SMLALxy specification](https://support.arm.com/documentation/ddi0406/cb/Application-Level-Architecture/Instruction-Details/Alphabetical-list-of-instructions/SMLALBB--SMLALBT--SMLALTB--SMLALTT)

### 5. Thumb-2 BLX accepts an invalid H bit

- **Interpreter:** `src/interp/interp_t32_step.c:406-408`
- **Emitter:** `src/interp/interp_t32_dp.c:138-160`

The emitter silently masks the invalid displacement bit, writes LR and branches. The interpreter correctly rejects it.

**Repro:** `.inst.w 0xF000E801` at `PC=0x1000`. Expected UNDEF. Emitter produces `LR=0x1005` and an ARM-state branch to `0x1004`.

**Fix:** Reject `is_blx && (hw2 & 1U)` before emitting the LR write. [ARM BLX specification](https://support.arm.com/documentation/ddi0597/2026-09/Base-Instructions/BL--BLX--immediate---Branch-with-Link-and-optional-Exchange--immediate--?lang=en)

**Coverage limit:** No additional verified mismatch in the inspected block-transfer, doubleword, exclusive-monitor or divide paths. Shared emitter internals and concurrent monitor behavior remain unverified. No files changed.

---

## Lane S2 — `rvrt` / `ppc32rt` / `ppc64rt` (5 Findings)

**Five verified ISA mismatches** in eight source files. LLVM `llvm-mc -triple=powerpc64 -mcpu=pwr10 -show-encoding` independently confirmed the instruction encodings.

| Location | Mismatch and minimal reproducer | Suggested fix |
|---|---|---|
| `ppc32rt/src/interp/altivec.c:598` | `vmladduhm v0,v1,v2,v3` uses XO **34**, which falls through to `UNDEF`. Halfword inputs `2,3,4` should produce `10`. | Dispatch XO 34 and implement halfword multiply-add modulo 65536. |
| `ppc32rt/src/interp/altivec.c:598` | `vmsumubm` and `vmsummbm` use XO **36/37**, both missing. Four `0xff` bytes multiplied by four `1` bytes with zero accumulator should yield `1020` and `-4`, respectively. | Dispatch 36/37 with unsigned and mixed-sign byte products. |
| `ppc32rt/src/interp/altivec.c:619–624` | `vaddsws`/`vsubsws` omit XO **896/1920**. `INT32_MAX + 1` should saturate to `INT32_MAX` and set `VSCR.SAT`. | Add signed-word saturation using widened arithmetic and sticky SAT. |
| `ppc32rt/src/interp/altivec.c:619–624` | `vaddcuw`/`vsubcuw` omit XO **384/1408**. `0xffffffff + 1` should produce carry lane `1`. | Implement unsigned carry and complement-of-borrow per word. |
| `ppc64rt/src/interp/fp_vsx.c:123–133` | `xxinsertw 0,1,0` (`0xf0000ad4`) and `xxspltib 0,1` (`0xf0000ad0`) both match `xo8 == 90`. With zeroed VSRs, the former incorrectly splats `0x01` in this helper. | Match the full XXSPLTIB encoding and dispatch XXINSERTW separately. |

The first four are confirmed against the [AltiVec programming manual](https://www.nxp.com/docs/en/reference-manual/ALTIVECPOWERISAPEM.pdf#page=324). The VSX collision is confirmed against the [PowerPC opcode table](https://raw.githubusercontent.com/RTEMS/sourceware-mirror-binutils-gdb/master/opcodes/ppc-opc.c).

**Limits:** Static interpreter review with assembler verification. The VSX finding is helper-level. I did not execute guest binaries or establish emitter divergence. No additional mismatch was verified in the inspected RISC-V atomic, compressed-expansion, FP-routing, or PowerPC rotate paths.

---

## Lane S3a — `mips32rt` / `mips64rt` / `loongarch64rt` (5 Findings)

## Round 7 — 5 findings

1. **MIPS32 — missed reservation invalidation.** `mips32rt/src/dbt/emit_mem.c:654-668` loads the word before publishing `ll_active`. A concurrent same-value store can bypass epoch tracking, allowing `SC` to succeed incorrectly. Serialize reservation establishment with competing stores.

2. **MIPS32 — unlocking an unowned lock.** `mips32rt/src/dbt/emit_mem.c:400,479-485` checks `ll_active` independently before and after `SWL/SWR`. A concurrent `LL` can flip the flag between checks, causing an unlock without acquisition. Preserve the original branch decision through completion.

3. **MIPS32 — failed `SC` skips write permission validation.** `mips32rt/src/dbt/emit_mem.c:715-742` probes with a load and can return failure before attempting a store. The interpreter requires write validation at `mips32rt/src/interp/interp.c:571-575`. Validate write access before every reservation check.

4. **MIPS64 — same permission defect in `SC/SCD`.** `mips64rt/src/interp/unaligned.c:577,639,726,779` uses loads for failed reservations, silently accepting read-only destinations. Perform store-access validation before testing reservation validity, as required by the [MIPS64 ISA](https://studylib.net/doc/26120432/mips64%E4%BD%8D%E6%8C%87%E4%BB%A4%E9%9B%86%E6%89%8B%E5%86%8Cv6.06-md00087-2b-mips64bis-afp-6.06).

5. **LoongArch64 — incorrect AM overlap exemption.** `loongarch64rt/src/interp/interp_amo.c:220` exempts `rd == rj == 0`. For word/doubleword AM operations, the [ISA §2.2.7.1](https://loongson.github.io/LoongArch-Documentation/LoongArch-Vol1-EN.pdf#page=63) requires an undefined-instruction exception whenever `rd == rj`. Remove the zero-register exemption for that comparison.

**Scope:** Exactly six source files inspected. Static review only. No additional verified arithmetic or bit-manipulation mismatches within that scope.

---

## Lane S3b — `sparc32rt` / `sparc64rt` / `s390xrt` (5 Findings)

### Round 7 — 5 verified mismatches

| Location | Mismatch | Suggested fix |
|---|---|---|
| `sparc32rt/src/interp/interp_mem.c:28–35` | `LDSTUB` dereferences a previously accessed `active_cell`, which may have since been unmapped. An unrelated atomic can fault. | Remove the global tracking and exchange directly on `cell`. |
| `sparc64rt/src/interp/interp_win.c:151,198` | `SAVE` decrements CWP and `RESTORE` increments it. [SPARC V9 requires the reverse](https://docs.oracle.com/cd/E19683-01/816-1681/sparcv9-15505/index.html). | Reverse both rotations and adjust window indexing consistently. |
| `sparc64rt/src/interp/interp_win.c:176–180,203–211` | `SAVE` leaves caller `%o` registers live as callee outputs. `RESTORE` never saves the popped window’s outputs for reuse. | Preserve per-window `%o` values and reload them on `SAVE`, as SPARC32 does. |
| `s390xrt/src/interp/interp_ss.c:230,285` | `MVCL`/`CLCL` extract the padding byte with `>> 32`. IBM bits 32–39 occupy host bits 24–31. | Use `(uint8_t)(g[r2 + 1] >> 24)`. |
| `s390xrt/src/interp/interp_ss.c:259–264,313–318` | `MVCL`/`CLCL` length writeback clears 40 bits, destroying the source padding byte and unrelated register bits. | Preserve the upper 40 bits with `0xffffffffff000000ULL` when replacing the 24-bit length. |

**Scope:** Exactly six repository files inspected, static review only. `MLG`/`DLG` preserve CC correctly. `ALC`/`SLB`, SPARC32 CAS/SWAP, and emitter paths remain unverified under the file limit.

---

## Lane S4 — `rt-series` Builders, Torture, TCG & E2E (6 Findings)

## Round 7 · Lane S4 — 6 verified defects

Reviewed exactly the seven requested files. No changes made.

### 1. High — PPC64 BE guest fails compilation
`tools/build_uniform_guests.sh:274–276` · `tests/p3_torture.c:829,840`

The `sed` substitution expands `BE_MKFN(fn, p)` twice in the same scope, redeclaring both descriptor variables.

- **Repro** — Compiled the extracted expansion with `clang -target powerpc64-linux-gnu -std=gnu11 -fsyntax-only`. Confirmed `redefinition of '_opd_fn'` and `redefinition of '_opdp_fn'`.
- **Fix** — Declare one ELFv1 descriptor with function-scope lifetime and reuse it across both calls.
- **Tests** — (+) Forced PPC64 BE rebuild and SMC execution returning 42 then 99. (−) Reject duplicate descriptor declarations during compilation.

### 2. High — Cleanup can remove unrelated containers
`tools/build_uniform_guests.sh:69–85,191–194`

The suffix sweep treats every `rt-u-` matching container ending in the current PID as owned. Names are also recorded before Docker confirms successful creation.

- **Repro** — Confirmed `/rt-u-unrelated-$$` matches the removal case. A pre-existing exact-name collision also enters the ownership list before `docker run` fails.
- **Fix** — Track successfully created container IDs using private `--cidfile` paths. Remove the PID suffix sweep.
- **Tests** — (+) Interrupted build removes its container. (−) Unrelated suffix matches and pre-existing name collisions survive.

### 3. High — Cross-page store test never exercises a cross-page store
`tests/p3_torture.c:574–604`

The descending byte loop first writes `base + ps + 2`, entirely inside the protected page. It faults before reaching the boundary. The unchanged first-page assertion is consequently vacuous.

- **Repro** — Extracted AArch64 `-O1` assembly confirms `strb` starting at `base + ps + 2`.
- **Fix** — Use an ISA-specific single straddling store where supported, with architecture-appropriate fault and partial-write expectations.
- **Tests** — (+) Verify instruction width and RW success. (−) Detect incorrect permission handling on the second page.

### 4. High — Unexpected synchronous faults can loop indefinitely
`tests/p3_torture.c:154–165` · `tests/tcg/smoke_tcg.c:102–113`

Both fault handlers return normally when unarmed. An unexpected synchronous memory fault can repeatedly execute the same faulting instruction.

- **Repro** — Leave the restored page inaccessible before `smoke_tcg.c:241`. The installed handler has `g_armed == 0` and returns without resolving the fault.
- **Fix** — Terminate unexpected faults with async-signal-safe `_exit(128 + signo)`. Arm only after establishing the jump target.
- **Tests** — (+) Expected faults recover. (−) Unexpected faults terminate promptly with nonzero status.

### 5. Medium — Nonfinite floating-to-integer conversions invoke undefined behavior
`tests/tcg/smoke_tcg.c:495–508`

Casting NaN and ±infinity to `long` has no portable C11 result. `volatile` does not make those conversions defined.

- **Repro** — Extracted Clang LLVM IR contains three `fptosi` operations and three corresponding `-fsanitize=float-cast-overflow` checks.
- **Fix** — Use `NAN` and `INFINITY` for floating conversions. Move nonfinite integer-conversion probes into ISA-specific assembly with explicit expectations.
- **Tests** — (+) Finite boundary conversions pass UBSan. (−) Nonfinite inputs never enter portable integer casts.

### 6. Medium — Unknown ABI filter silently succeeds
`tools/build_uniform_guests.sh:176–178,283–304`

An unsupported filter skips every builder without recording whether anything matched. The final `find | sort` can also mask `find` failure.

- **Repro** — Evaluated the actual filter against the dispatch list. `riscv32` matched one, `risv32` matched zero, and `all` matched sixteen. Confirmed a failing pipeline producer returns success through `sort` under `sh -e`.
- **Fix** — Validate the ABI filter before dispatch and propagate inventory-generation failures separately.
- **Tests** — (+) Valid single ABI, cached ABI, and `all` succeed. (−) Typo exits 2 and missing inventory exits nonzero.

**Verification limits:** All three shell scripts passed `sh -n`. Compiler and shell probes ran read-only in memory. Docker, Lima, and guest execution were not run.
