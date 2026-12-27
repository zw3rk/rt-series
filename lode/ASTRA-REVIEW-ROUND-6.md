# Astra Clean-Context Multi-Subagent Defect Analysis — Round 6

- **Date**: 2026-12-27
- **Auditors**: 4 clean-context read-only `codex#gpt-6.3-astra` lanes (S1a `i686rt`, S1b `a32rt`, S2 `rvrt`/`ppc32rt`/`ppc64rt`, S3 `mips32/64`/`sparc32/64`/`loongarch64`/`s390x`, S4 `rt-series`)
- **Total Verified Findings**: **36** (1 CRITICAL, 24 HIGH, 11 MEDIUM)

---

## Lane S1a — `i686rt` (3 Findings)

## Round 6 — 3 findings

Reviewed eight source files. Static verification only.

1. **SSE misses unmasked exact underflow** — `src/interp/h_sse.c:80–89,289–295`. `FLT_MIN × 0.5` produces an exact subnormal without host `FE_UNDERFLOW`, but IA-32 requires `#XM` when underflow is unmasked. Explicitly detect tiny results and raise `MXCSR_UE`. Gate FTZ on the underflow mask. [Intel SDM](https://cdrdv2-public.intel.com/843827/253665-sdm-vol-1-dec-24.pdf#page=282)

2. **FCOMI preserves stale OF/SF/AF on unmasked invalid** — `src/interp/h_x87_arith.c:631–634,653–660`. Both precision paths return before clearing these flags. IA-32 clears them even on invalid-operation exceptions. Materialize flags and clear OF/SF/AF before the exception return, preserving ZF/PF/CF. [Intel SDM](https://cdrdv2-public.intel.com/874240/325462-090-sdm-vol-1-2abcd-3abcd-4.pdf#page=1027)

3. **LOCK-prefixed zero-count rotates bypass rejection** — `src/dbt/emit_alu_ext.c:351–357` versus `src/interp/h_shift.c:239–246`. The emitter accepts `LOCK ROL [mem],0` and emits a load. The interpreter returns `I686_EXIT_UNDEF`. Reject `pfx_lock` before checking the count, including register forms. [IA-32 rotate rules](https://www.felixcloutier.com/x86/rcl:rcr:rol:ror)

Finding 3 is verified at the emitter boundary. Upstream rejection was outside the eight-file scope.

---

## Lane S1b — `a32rt` (5 Findings)

## Round 6 — Five findings

1. **Thumb `TST` clears V.** `src/interp/interp_thumb.c:200,254-255` initializes overflow to false and writes it back. The emitter preserves V at `src/interp/interp_t16.c:149`. Use `i_set_nz()` for `TST`.

2. **IT-block merging permits flag writers.** `src/interp/interp_t16.c:632,704-717` treats conditional `CMP`, `CMN`, and `TST` as mergeable. An `ITT EQ` containing `CMPEQ` can change the next instruction’s predicate. Reject these flag writers from merging. [ARM IT rules](https://support.arm.com/documentation/ddi0597/2026-09/Base-Instructions/IT--If-Then-?lang=en)

3. **Undefined 32-bit shift.** `src/interp/interp_pred_imm.c:28,36` evaluates `rep << 32` on the first iteration of every logical-immediate encoding. Initialize `rep = elem` and start replication at `r = 1`.

4. **NEON unsigned conversion raises the wrong exception.** `src/interp/interp_vfp_neon_shift.c:234` tests `sc < 0` before truncation. `VCVT.U32.F32` with `-0.25` and `#1` should produce zero with IXC, not IOC. Test `tr < 0.0` instead.

5. **VFP `VCVTR` raises spurious IXC on overflow.** `src/interp/interp_vfp_core.c:605-612` emits `FRINTX` before integer conversion. With nearest-even rounding, `2147483647.75` raises IXC then IOC instead of IOC alone. Use direct rounding-mode-specific conversions. [ARM conversion pseudocode](https://www.scs.stanford.edu/~zyedidia/arm64/shared_pseudocode.html)

**Verification:** Eight files inspected. Clang confirmed instruction encodings and shift sanitizer instrumentation. Static review only, with no runtime differential tests. Finding 2 establishes incorrect merge eligibility, but actual merged execution remains unverified.

---

## Lane S2 — `rvrt` / `ppc32rt` / `ppc64rt` (6 Findings)

**Round 6 found six verified ISA mismatches**, all in `ppc64rt` scalar floating-point arithmetic.

| Location | Mismatch and suggested fix |
|---|---|
| `ppc64rt/src/interp/fp_single.c:390–392` | `fnmadds`/`fnmsubs` negate before binary32 rounding. Under round-toward-positive, `-(1×1 + 2⁻²⁴)` yields `-1` instead of `-(1 + 2⁻²³)`. Round first, then negate. |
| `ppc64rt/src/interp/fp_single.c:324,342` | Arithmetic canonicalizes operand NaNs, losing sign and payload. Propagate the first applicable NaN in FRA, FRB, FRC order and quiet it. |
| `ppc64rt/src/interp/fp_single.c:323–337` | The fused NaN early return misses `VXIMZ` for `∞ × 0 + SNaN`. Record both `VXIMZ` and `VXSNAN` before returning. |
| `ppc64rt/src/interp/fp_single.c:187–188` | `FLT_MAX + 2¹⁰²` rounds to `FLT_MAX` under nearest-even but incorrectly sets `OX`. Test overflow after rounding with an unbounded exponent. |
| `ppc64rt/src/interp/fp_single.c:95–97` | `FR` is always cleared. Rounding `1 + 3×2⁻²⁵` to binary32 nearest-even must set both `FR` and `FI`. Track fraction increments. |
| `ppc64rt/src/interp/fp_single.c:98–106` | Repeating an existing sticky exception incorrectly reasserts a manually cleared `FX`. Set `FX` only when an exception bit transitions from zero to one. |

Verified against [Power ISA Book I, §§4.2–4.4 and floating-point multiply-add](https://fileadmin.cs.lth.se/cs/education/EDAN25/PowerISA_V2.07_PUBLIC.pdf#page=146).

**Scope:** Eight source files inspected. No verified integer, CR/XER, rotate-mask, or RV sign-extension mismatch in that sample. The inspected PPC64 emitter handles FP moves and memory operations only. Findings are static ISA checks, without runtime differential testing.

---

## Lane S3 — `mips32rt` / `mips64rt` / `sparc32rt` / `sparc64rt` / `loongarch64rt` / `s390xrt` (12 Findings)

### R6-S3-01 — CRITICAL — sparc64rt — `src/dbt/emit_int.c:534–544`
**A fault in a JMPL or RETURN delay slot leaves the host stack unbalanced**

- **Root cause.** `e_emit_jmpl_ret()` emits `sb_push64(b, ES0)` before window restoration and delay-slot execution. The matching `sb_pop64()` appears only on the successful path. `src/dbt/emit_priv.h:526–534` confirms a 16-byte stack adjustment. A zero divisor in `sparc64_fast_alu()` at `src/dbt/emit_fast.c:110–118` reaches `e_fault_here()` at `src/dbt/emit_priv.h:781–786`, which emits a direct return. The trampoline epilogue at `src/dbt/trampoline_a64.S:126–142` consequently restores registers from incorrect stack offsets.
- **Trigger.** Execute `jmpl %g1,%g0` with an aligned destination and `udivx %g2,%g0,%g3` in its delay slot under the native DBT. The guest divide exception exits the fragment with an outstanding host stack allocation.
- **Minimal fix.** Preserve the computed target in per-context storage across faultable operations, or route every early exit through a balanced cleanup path.
- **Regression tests.** Verify guest `SIGFPE/FPE_INTDIV`, precise delay-slot PC and destination nPC, and unchanged host SP on the exceptional path. Verify successful division still reaches the destination. Repeat with a faulting RETURN window fill.

### R6-S3-02 — HIGH — s390xrt — `src/interp/interp_sys.c:69–98`, `src/dbt/dbt_fp.c:168–187`
**CDSG does not perform an indivisible 128-bit compare-and-swap**

- **Root cause.** Interpreter `exec_cs()` performs two independent 64-bit reads and two independent writes under `s390x_vm_lock()`. Overlapping `CS` and `CSG` operations use `s390x_vm_cas()` at `src/vm/vm64.c:679–702` without that lock. Portable DBT `f_cs()` performs the split operation without even acquiring the VM lock. Both violate the [z/Architecture interlocked-update requirement](https://www.ibm.com/docs/en/SSQ2R2_15.0.0/com.ibm.tpf.toolkit.hlasm.doc/dz9zr006.pdf#page=422).
- **Trigger.** Two threads compare the same aligned 16-byte value `(0,0)` and attempt replacements `(1,1)` and `(2,2)`. The portable DBT permits both comparisons to succeed before either replacement completes. An overlapping `CSG` can also intervene between the interpreter's comparison and writes.
- **Minimal fix.** Implement a shared, correctly aligned 128-bit atomic compare-and-swap primitive with explicit big-endian register-pair conversion. Ensure atomicity against overlapping narrower operations.
- **Regression tests.** Require exactly one success for competing identical expectations. Verify mismatches return both original words and CC=1. Exercise overlapping `CSG`, distinct high/low patterns, and misaligned operands.

### R6-S3-03 — HIGH — s390xrt — `src/dbt/jit_core.c:113–140,688–710`
**Cross-thread JIT invalidation can recompile stale decoded instructions**

- **Root cause.** `src/dbt/dbt.c:32–42` makes the decoded block cache thread-local. `src/dbt/dbt_aot.c:41–53` increments only the calling thread's decoded-cache epoch before publishing a global JIT flush. Other threads handle that flush through `s390x_jit_sync()` and `flush_local()`, which clear native code and its map but retain decoded blocks. `compile()` subsequently calls `s390x_dbt_note_block()`, whose cache-hit path at `src/dbt/dbt.c:241–253` returns the old decoded instructions.
- **Trigger.** Thread A executes and caches `LGFI %r2,1`. Thread B replaces the code mapping at the same guest VA with `LGFI %r2,2`, then wakes A. A observes the global flush and can regenerate the original immediate from its surviving decoded block. A six-byte instruction beginning two bytes before a page boundary also exercises replacement of its trailing page.
- **Minimal fix.** Invalidate the receiving thread's decoded-cache epoch whenever it consumes a global translation flush. Apply the same generation check to every decoded-block lookup.
- **Regression tests.** Require the updated immediate after synchronized cross-thread replacement. Verify a removed trailing page produces a fetch fault. Include same-thread replacement, unchanged mappings, and 2/4/6-byte boundary cases.

### R6-S3-04 — HIGH — loongarch64rt — `src/dbt/a64_emit.c:372–383`, `src/interp/fp.c:279–319`
**Scalar fused multiply-add uses the wrong multiplier and subtraction semantics**

- **Root cause.** `a64e_ffma()` validates `rm` but omits its five-bit encoding at bits 20–16. `src/dbt/emit_fp.c:203–215` loads the multiplier into V2, while the emitted instruction always reads V0. The calculated `FMADD.D` encoding is `0x1f400c20` instead of `0x1f420c20`. Separately, interpreter kind 1 executes `fma(x,y,z0)` or `fmaf(x,y,z0)`, adding the operand that FMSUB must subtract. `src/interp/fp_vec.c:480–522` repeats that error for LSX. The DBT also reverses subtraction direction for kinds 1 and 3. See the [LoongArch FMA definitions](https://loongson.github.io/LoongArch-Documentation/LoongArch-Vol1-EN.html) and Arm [FMADD encoding](https://www.scs.stanford.edu/~zyedidia/arm64/fmadd_float.html), [FMSUB](https://www.scs.stanford.edu/~zyedidia/arm64/fmsub_float.html) and [FNMSUB](https://www.scs.stanford.edu/~zyedidia/arm64/fnmsub_float.html) operations.
- **Trigger.** Use `fj=2`, `fk=3`, `fa=1`. A preceding native FP operation leaving V0 zero makes FMADD produce 1 instead of 7. Interpreter FMSUB produces 7 instead of 5.
- **Minimal fix.** Encode `((rm & 31u) << 16)`. Correct the Arm subtraction opcode mapping and negate the finite FMSUB addend before fused evaluation in both interpreter kernels. Preserve NaN selection before sign transformations.
- **Regression tests.** Check encoding with Rm=0, 2 and 31. Require results `7, 5, -7, -5` for FMADD, FMSUB, FNMADD and FNMSUB in both precisions. Include LSX, changed preceding FP results, NaN payloads and directed rounding.

### R6-S3-05 — HIGH — loongarch64rt — `src/os/sigframe.c:234–238,443–463`
**Signal return silently discards the upper half of LASX registers**

- **Root cause.** Delivery zeroes the frame at line 208 and writes LSX at offset 864. `src/os/sigframe_loongarch64rt.h:73` declares its size as 544, so the parser advances to offset **1408**. The LASX record actually starts at **1424**, per `src/os/sigframe.h:97`. The intervening zero-filled 16 bytes satisfy the terminator check at lines 445–450. Consequently `sf_restore_record()` never reaches its LASX case. Its alignment check at line 363 also ignores the frame base, which line 195 aligns to only 16 bytes. The [Linux extension parser](https://codebrowser.dev/linux/linux/arch/loongarch/kernel/signal.c.html#704) advances by the advertised record size.
- **Trigger.** Populate all four 64-bit lanes of an LASX register with distinct values. Deliver a signal whose handler overwrites that register. After `rt_sigreturn`, the lower 128 bits are restored while the upper 128 bits retain handler state.
- **Minimal fix.** Generate a contiguous, size-described extension chain. Include alignment padding in the preceding record's advertised size and validate payload alignment using the actual guest address.
- **Regression tests.** Round-trip all 32 LASX registers with incoming SP residues 0 and 16 modulo 32. Verify handler modifications to the saved LASX context, LSX-only frames, malformed lengths and misaligned payload rejection.

### R6-S3-06 — HIGH — mips64rt — `src/os/signal_core.c:621–623`
**Default-fatal signals sent to the current process are silently skipped**

- **Root cause.** `l4a_kill()` at `src/os/sigact.c:704–717` routes self-directed signals through `l4a_raise_self()` and `mips_sig_enqueue()` at lines 530–552. A default-disposition `SIGTERM` is queued successfully. `mips64_sc_deliver_pending()` then skips every signal whose `mips_signal_has_handler()` result is zero. That predicate at `src/os/sigact.c:488–494` represents installed handlers. The sweep never applies the default termination action required by [Linux signal semantics](https://man7.org/linux/man-pages/man7/signal.7.html).
- **Trigger.** Run a single-threaded N64 or N32 guest with default signal dispositions. Call `kill(getpid(), SIGTERM)` followed by `_exit(0)`. The guest can reach `_exit(0)`.
- **Minimal fix.** Evaluate the disposition of each eligible unblocked signal. Consume ignored signals, execute the appropriate default action, or build a caught-signal frame.
- **Regression tests.** Check default termination, blocked-then-unblocked termination, explicit `SIG_IGN`, an installed handler, and `kill(getpid(),0)` for both ABIs.

### R6-S3-07 — HIGH — mips64rt — `src/os/signal_core.c:647–650`
**Pending-signal delivery advances an already restored program counter**

- **Root cause.** `mips_rt_sigreturn()` restores the saved mask and absolute PC at `src/os/sigframe.c:509–531`. The dispatcher at `src/os/syscall_min.c:686–688,863–866` subsequently invokes the ordinary syscall-completion signal sweep. Its unconditional `ctx->pc += 4U` advances the restored PC before `mips_raise_guest()` records it at `src/os/sigframe.c:394–409`. This violates [sigreturn context restoration](https://man7.org/linux/man-pages/man2/sigreturn.2.html).
- **Trigger.** Handler A blocks signal B through `sa_mask` and sends B to itself. Returning from A restores a mask allowing B and a saved PC `P`. B's frame records `P+4`. Returning from B skips the instruction at `P`.
- **Minimal fix.** Distinguish ordinary syscall completion, restored contexts and restartable syscalls when computing the resume PC. Never advance a successfully restored context.
- **Regression tests.** Place a marker increment at `P` and require exactly one execution. Cover N64/N32, both byte orders, ordinary syscall completion, nested handlers and `SA_RESTART`.

### R6-S3-08 — HIGH — mips32rt — `src/interp/fp.c:817–833`
**BC1 delay-slot syscalls can save a stale signal-return address**

- **Root cause.** `fp_bc1()` sets `in_delay_slot`, `pc` and `next_pc`, but never initializes `delay_target`. Integer branches initialize that field at `src/interp/interp.c:797–799`. A slot syscall that unblocks a pending signal reaches `src/os/signals.c:385–387`. `mips_sc_advance_pc_once()` at `src/os/syscalls.c:52–64` reads the stale `delay_target`, clears the slot flag and passes the incorrect PC to frame construction at `src/os/signals.c:565–566`.
- **Trigger.** With FCC0 clear and a caught pending `SIGUSR1`, execute `bc1f target` with `rt_sigprocmask(SIG_UNBLOCK, …)` as its delay-slot syscall. Returning from the handler resumes at the previous branch destination or an uninitialized destination.
- **Minimal fix.** Assign `ctx->delay_target = taken ? target : pc + 8u` before executing every non-annulled BC1 slot.
- **Regression tests.** Prime `delay_target` with an unrelated destination. Check taken and untaken `BC1F/BC1T`, annulled likely branches, signal-frame EPC and post-handler execution under LE and BE.

### R6-S3-09 — HIGH — sparc32rt / sparc64rt — `src/interp/interp.c:800–813` / `src/dbt/dbt.c:703–738`
**Nested delayed control transfers lose the outer branch destination**

- **Root cause.** SPARC32 `interp_cti()` computes `succ` but publishes `ctx->npc = npc + 4U` before recursively executing the inner transfer. SPARC64's interpreter correctly preserves `(npc,target)` at `src/interp/interp.c:315–325`. Its DBT dispatcher subsequently selects a block by PC alone, and `src/dbt/dbt.c:258–265` fetches the inner delay instruction from `a+4`, discarding the pending nPC. The unconditional-first case has defined execution order in [SPARC V8 Table 5-12](https://download.gaisler.com/technical_notes/external/sparc_manuals/sparcv8.pdf#page=55) and the original [V9 compatibility rules](https://www.oracle.com/technetwork/sparc-architecture-2015-2868130.pdf#page=105).
- **Trigger.** Place `ba A` at `P`, `ba B` at `P+4`, `mov 1,%g1` at `P+8`, and `mov 2,%g1` at `A`. At `B`, `%g1` must equal 2. SPARC32 interpretation and SPARC64 native translation execute the sequential marker instead.
- **Minimal fix.** SPARC32 should publish `(npc,succ)` and defer the nested transfer. SPARC64 should dispatch through the interpreter whenever `npc != pc+4`, including `sparc64_dbt_step_one()` at lines 575–592.
- **Regression tests.** Compare both engines for the sequence above, an annulled inner branch, an annulled outer branch and a fault at `A` reporting `(PC,nPC)=(A,B)`. Include SPARC64 signal return with a nonsequential restored nPC.

### R6-S3-10 — HIGH — s390xrt — `src/interp/interp_ss.c:422–458`
**EX and EXRL resolve relative operands against the executing instruction**

- **Root cause.** `exec_target()` fetches and decodes the target at `at`, applies the register-byte OR, then calls `s390x_exec_one()` with `ctx->cpu.pc` still naming the outer instruction. `LARL` at `src/interp/interp_mem.c:340–342` computes its address directly from that PC. Relative branches at `src/interp/interp_branch.c:286–295` have the same dependency. Relative operands must use the target instruction address, as independently established by the [QEMU s390x EXECUTE correction](https://patchew.org/QEMU/20230316210751.302423-1-iii%40linux.ibm.com/20230316210751.302423-2-iii%40linux.ibm.com/).
- **Trigger.** Execute an `EX` at `0x1000` targeting `LARL %r2,relative-offset-4` at `0x2000`. With a displacement field of four halfwords, `%r2` becomes `0x1008` instead of `0x2008`.
- **Minimal fix.** Supply a separate relative-address base to target execution while preserving the outer instruction's continuation, exception attribution and link semantics.
- **Regression tests.** Exercise EX and EXRL targeting LARL, relative loads and taken relative branches. Include zero and nonzero register modifiers, a cross-page target, and ordinary sequential completion after the outer instruction.

### R6-S3-11 — HIGH — s390xrt — `src/interp/interp_sys.c:263–268`, `src/dbt/dbt_fp.c:331–333`
**CDS and CDSY incorrectly use CSG single-register operands**

- **Root cause.** Both dispatchers select `wide=true, dbl=false`. Interpreter lines 100–111 and portable DBT lines 188–205 consequently compare the complete 64-bit value of `R1` and store the complete value of `R3`. [IBM's CDS/CDSY definition](https://www.ibm.com/docs/en/SSQ2R2_15.0.0/com.ibm.tpf.toolkit.hlasm.doc/dz9zr006.pdf#page=422) instead combines the low 32 bits of consecutive even/odd registers for each operand.
- **Trigger.** Set `r2=1`, `r3=2`, `r4=3`, `r5=4`, and the aligned storage doubleword to `0x0000000100000002`. Execute `CDS %r2,%r4,0(%r6)`. The implementation reports CC=1. The required result is CC=0 and storage `0x0000000300000004`.
- **Minimal fix.** Pack each register pair into a 64-bit comparison or replacement value. On failure, distribute the observed doubleword into the two low halves while preserving both upper halves. Validate even register designators.
- **Regression tests.** Exercise successful and unsuccessful CDS/CDSY with nonzero upper-half sentinels, odd register operands, doubleword alignment and a CSG control case.

### R6-S3-12 — HIGH — mips64rt — `src/interp/fp_cvt.c:33–40,76–91,156–176`
**NAN2008 integer conversions return legacy indefinite values**

- **Root cause.** `src/loader.c:783` records the ELF `MIPS_EF_NAN2008` mode. Neither `fp_to_int()` nor the NaN shortcuts in `fp_cvt_sd()` consult it. They always return the maximum signed integer for NaNs, negative infinity and negative overflow. The [MIPS64 conversion rules](https://s3-eu-west-1.amazonaws.com/downloads-mips/documents/MIPS_Architecture_MIPS64_InstructionSet_%20AFP_P_MD00087_06.05.pdf#page=165) require zero for NaNs and the signed minimum for negative overflow in NAN2008 mode.
- **Trigger.** With NAN2008 enabled and Invalid masked, convert single-precision `0x7fc12345` using `CVT.W.S`. The result is `0x7fffffff` instead of zero. `TRUNC.L.D` on negative infinity similarly produces `INT64_MAX` instead of `INT64_MIN`.
- **Minimal fix.** Centralize invalid integer conversion results by NaN mode, operand classification, sign and destination width. Retain the existing Invalid exception accounting and enabled-trap destination suppression.
- **Regression tests.** Cover NaN, both infinities, finite overflow in both directions and exact signed boundaries for CVT, ROUND, TRUNC, CEIL and FLOOR. Check legacy and NAN2008 results, FCSR causes and flags, enabled Invalid traps and DBT fallback parity.

---

## Lane S4 — `rt-series` Umbrella, ABI, Harness & E2E (10 Findings)

### R6-S4-01 · HIGH · rt-series · `tools/run_grind.sh:11–14` — Cleanup can recursively delete an unrelated directory

**Root cause.** `grind_cleanup()` executes `rm -rf ... "${_ydir:-}" ...` from the EXIT, INT and TERM traps. `_ydir` is never initialized before installing those traps. Its only assignment occurs inside the optional Yarpgen suite at `tools/grind_suites.sh:650`. Consequently, an inherited environment value becomes a recursive deletion target, even during argument validation.

**Reproducer.** Export `_ydir` pointing to a disposable sentinel directory and invoke the runner with an invalid architecture. A read-only probe substituting a logging function for `rm` confirmed that the sentinel path reaches the deletion command.

**Minimal fix.** Initialize cleanup state before installing traps. Allocate one private `mktemp -d` directory and restrict recursive cleanup to that directory.

**Regression tests.** (+) Successful runs remove their own temporary files. (−) Inherited `_ydir` survives invalid arguments, ordinary failure, SIGINT and SIGTERM.

### R6-S4-02 · HIGH · rt-series · `tools/bench_harness.sh:475–479,495–499`, `tools/run_grind.sh:207–209` — Launcher wrappers discard failures and timeouts

**Root cause.** Both `rt_run_bounded_translator()` and `rt_run_bounded_hl()` finish with `unset _rt_a32 _rt_i686 _rt_eng` at `tools/remote_bench_common.sh:90,128`. In the callers’ conditional execution contexts, the successful `unset` replaces the child status. The benchmark consequently accepts a valid transcript followed by a crash. The HL grind path can accept two failed executions with identical empty output.

**Reproducer.** Substituting a controlled `run_bounded()` returning `1`, `124` or `137` produced wrapper status `0` for both helpers in all six cases.

**Minimal fix.** Save the execution status inside each helper, perform cleanup, then explicitly return the saved status.

**Regression tests.** (+) Successful child returns zero. (−) Preserve `1`, `124`, `137` and signal-derived statuses, including when stdout contains a complete `ALL_PASS` transcript. Reject matching nonzero grind executions.

### R6-S4-03 · HIGH · rt-series · `tools/bench_harness.sh:419–436,474–479,494–499,514–517` — ARM smoke silently executes the full benchmark

**Root cause.** The harness constructs `a32rt --interp -- guest --smoke`. The sibling parser at `../a32rt/src/main.c:373–379` consumes the executable path separately and treats `--smoke` as guest `argv[0]`. Benchmark option parsing starts at index 1 in `tests/bench_suite.c:601–608,614–618`. The validator at `tools/remote_bench_common.sh:134–149` checks CRC syntax without checking the expected smoke values.

**Reproducer.** Executed against the cached ARM guest and Darwin interpreter.

| Guest arguments after `--` | CoreMark CRC | Syscalls CRC | Exit |
|---|---|---|---|
| `bench-armhf --smoke` | `0x000041dd` | `0x00000fa0` | 0 |
| `bench-armhf bench-armhf --smoke` | `0x0000edd5` | `0x00000064` | 0 |

Both produced `ALL_PASS`. Independently, `check_bench_output` accepted all five CRCs replaced with `0xdeadbeef`.

**Minimal fix.** Supply explicit ARM guest `argv[0]` across Darwin, HL and Linux, following `tests/e2e/run.py:163–165`. Validate workload CRCs against the requested mode and supported benchmark revisions.

**Regression tests.** (+) ARM smoke and full produce their respective known CRCs. (−) Reject full output presented as smoke, arbitrary CRCs and a missing guest `argv[0]`.

### R6-S4-04 · HIGH · rt-series · `tools/grind_suites.sh:299–320,356` — Guest stdin can consume remaining manifest entries

**Root cause.** Both manifest loops read from standard input using `done < "$_manifest"` or `done < "$LTP_MANIFEST"`. Their guest executions inherit that same descriptor through `grind_run_guest()` at `tools/run_grind.sh:188–215`. A guest reading stdin consumes subsequent test entries without recording a skip or failure.

**Reproducer.** A read-only probe using the actual guest-launch helper and a two-entry manifest containing `/bin/cat` followed by `/usr/bin/false` executed only `cat`. It consumed the second entry and returned success.

**Minimal fix.** Read manifests through a dedicated descriptor and provide `/dev/null` as guest stdin unless the case explicitly supplies input.

**Regression tests.** (+) Two passing entries produce two passes. (−) An stdin-consuming first entry followed by a failing entry must execute both and fail the suite. Cover libc, LTP and dual-engine execution.

### R6-S4-05 · HIGH · rt-series · `tests/e2e/run.py:160–166,213–221`, `tests/e2e/fixtures.py:15–16`, `Makefile:187–190` — Duplicate ARM binaries can qualify both float ABIs

**Root cause.** `armhf` and `armel` share `a32rt`, `qemu-arm`, the `P3` golden and identical execution options. Their lifecycle commands differ only by fixture path. `armel` is excluded from benchmark coverage at line 219. Neither the runner nor `check-catalogue` verifies ELF float-ABI flags. The Makefile checks only executability.

**Reproducer.** Install the hard-float `p3_torture` under both ABI paths. Inspection of the generated matrix confirmed identical commands after path substitution. The current distinct fixtures have ELF `e_flags` values `0x05000400` and `0x05000200`, respectively, which the runner never examines.

**Minimal fix.** Validate ELF class, byte order, machine and ARM float-ABI flags before scheduling. Require `(e_flags & 0x600)` to equal `0x400` for hard-float and `0x200` for soft-float.

**Regression tests.** (+) Current distinct fixtures pass validation. (−) Reject duplicate, swapped, unmarked, contradictory and wrong-machine fixtures.

### R6-S4-06 · HIGH · rt-series · `tools/grind_suites.sh:60–76,132–147,171–189` — TestFloat accepts truncated and zero-verified coverage

**Root cause.** `_tfo_cases` counts runner output lines. The verifier acceptance condition searches a combined runner/verifier log for `no errors found`, without parsing the verified count or comparing it with generated vectors. The differential check merely compares the two saved outputs.

**Reproducer.** With `_rounds=10000`, a one-line runner output and verifier diagnostic `In 1 tests, no errors found in f32_add.` passed the extracted acceptance logic. Replacing the diagnostic count with `0` also passed. Identical truncation by both engines satisfies the subsequent comparison.

**Minimal fix.** Separate runner and verifier diagnostics. Require a complete verifier success record and equality between generated, returned and verified case counts. Treat failed result preservation at line 55 as a failure.

**Regression tests.** (+) Complete vectors with matching positive counts pass. (−) Reject identical truncation, zero verified cases, runner-only success text and failed output preservation.

### R6-S4-07 · HIGH · rt-series · `tools/run_grind.sh:372–390,403–420` — Dual-engine stress qualification ignores interpreter verification

**Root cause.** The interpreter and DBT write separate YAML reports. Once both exit zero, line 390 assigns `_yaml="$_work/$s.dbt.yaml"`. All subsequent existence, verification-failure and positive-bogo-operation checks examine only that file.

**Reproducer.** Both engines exit zero. The interpreter produces no report or reports `failed: 1`, while DBT reports positive operations without errors. A controlled probe confirmed that both engines launch but only the DBT report is checked before `PASS`.

**Minimal fix.** Extract the existing YAML checks into a helper and apply them independently to every executed engine.

**Regression tests.** (+) Two valid reports pass with independent operation counts. (−) Missing, empty, zero-operation and verification-failing reports must fail independently on either engine.

### R6-S4-08 · MEDIUM · rt-series · `include/a32host.h:73–104,198,353–354`, `tests/check_abi_invariants.c:28–36,71–80` — Frozen wire-layout checks accept incompatible ABI changes

**Root cause.** The invariant test omits legacy request numbers, several trap offsets, Darwin CPU alignment and signed field types. Additionally, `a32h_proc_t` contains 32 bytes of named fields followed by `_reserved[28]`. Its advertised 64-byte size depends on four implicit tail-padding bytes.

**Reproducer.** Strict C11 Clang syntax checks accepted each independent in-memory mutation below.

- Change `A32H_COMPAT_IOCTL` to `0xc01861ffUL`.
- Exchange `trap_vector` and `trap_cookie`.
- Change `result` from `int64_t` to `uint64_t`.
- Reduce Darwin CPU alignment from 16 to 8.

Changing the asserted Darwin BOOT request failed as a positive control. AArch64 Clang with `-Wpadded` explicitly reported four padding bytes in `a32h_proc`.

**Minimal fix.** Pin the three legacy request numbers, remaining wire offsets and Darwin alignment. Check signed field types through C11-compatible typed pointer assignments under `-Werror`. Extend `_reserved` to 32 bytes across synchronized copies and assert its end offset.

**Regression tests.** (+) Preserve all existing supported-host sizes, offsets and request numbers. (−) Reject each mutation independently. Verify that the process record has no implicit tail padding.

### R6-S4-09 · MEDIUM · rt-series · `tests/e2e/run.py:154–157,251–268`, `tools/parity_contract.sh:73–86` — Successful executions can hide divergent error output

**Root cause.** `Matrix.add()` captures every stage’s stderr, but `compare()` reads it only when the corresponding exit status is nonzero. Separately, `parity_norm_stderr()` removes every line matching `^(hl: |note: )`, including substantive diagnostics. The i686 sibling uses this normalized stream for golden comparison at `../i686rt/tests/parity_suite.sh:100–114`.

**Reproducer.** A controlled `compare()` call with matching `PASS\n` stdout, zero statuses and DBT-only stderr `FAIL: guest thread mismatch\n` returned `modes=interp,dbt,qemu exit=0`. The parity filter likewise removes `note: guest thread mismatch` completely.

**Minimal fix.** Check stderr on successful executions against explicit expected output or narrowly documented harness-noise patterns. Restrict normalization to recognized diagnostic formats.

**Regression tests.** (+) Empty stderr and known harness noise pass. (−) Reject DBT-only diagnostics, unexpected `note:` or `hl:` messages and pipeline-producer diagnostics despite zero exits.

### R6-S4-10 · MEDIUM · rt-series · `tools/run_catalogue.sh:620–633`, `tools/catalogue_payloads.sh:374–378` — LoongArch64 bypasses mandatory LuaJIT qualification

**Root cause.** `is_luajit_expected_missing()` includes `loongarch64` in its expected-unavailable list. Both missing LuaJIT and interpreter-only execution therefore increment `expected_skip` instead of failing strict qualification. This contradicts the explicit LA64 trace requirement in `docs/SOFTWARE-CATALOGUE.md:49,95,146`.

**Reproducer.** Calling the helper with `CATALOGUE_ARCH=loongarch64` returned zero, selecting the exemption. With the other Tier 3 checks passing, missing LuaJIT or `LUAJIT_OK:675631440:interp` can consequently produce `ALL_OK` with strict skips enabled.

**Minimal fix.** Remove `loongarch64` from the exemption and synchronize the runner’s introductory comment with the qualification matrix.

**Regression tests.** (+) LA64 with the expected checksum and positive trace count passes. (−) Missing LuaJIT, disabled JIT and zero traces fail strict LA64 qualification. Preserve the documented SPARC exemptions.
