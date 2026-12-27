/*
 * tests/check_abi_invariants.c — Compile-time and runtime verification of frozen
 * ABI structures, offsets, signal frames, context layouts, and HWCAP masks in
 * `rt-series` (docs/ARCHITECTURE.md, docs/HOST-CONTRACT.md).
 *
 * Copyright 2026 Moritz Angermann <moritz@zw3rk.com>, zw3rk pte. ltd.
 * SPDX-License-Identifier: Apache-2.0
 */

#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

#include "a32host.h"

/* --------------------------------------------------------------------------
 * 1. /dev/a32host wire layout (A32H_ABI 1.0 through 1.3)
 * -------------------------------------------------------------------------- */
_Static_assert(sizeof(a32h_info_t) == 256, "a32h_info_t must be 256 bytes");
_Static_assert(A32H_GET_INFO == 0x81006101UL, "A32H_GET_INFO ioctl number");
_Static_assert(A32H_DARWIN_BOOT == 0xc0806105UL, "A32H_DARWIN_BOOT ioctl number");
_Static_assert(A32H_DARWIN_TRAP == 0xc0806106UL, "A32H_DARWIN_TRAP ioctl number");
_Static_assert(sizeof(a32h_darwin_vmap_t) == 16, "a32h_darwin_vmap_t is 16 B");
_Static_assert(sizeof(a32h_darwin_boot_t) == 128, "a32h_darwin_boot_t is 128 B");
_Static_assert(sizeof(a32h_darwin_cpu_state_t) == 1024, "a32h_darwin_cpu_state_t is 1024 B");
_Static_assert(sizeof(a32h_darwin_trap_t) == 128, "a32h_darwin_trap_t is 128 B");

/* G02-x86 extends the 1.x requests without moving any Darwin fields. */
_Static_assert(A32H_ABI_MINOR_X86_G02 == 3 && A32H_ARCH_I686 == 3, "x86 version");
_Static_assert(A32H_X86_BOOT == 0xc0806107UL, "x86 BOOT");
_Static_assert(A32H_X86_TRAP == 0xc0806108UL, "x86 TRAP");
_Static_assert(A32H_X86_SYNC_LDT == 0xc0406109UL, "x86 SYNC_LDT");
_Static_assert(A32H_ABI_MAJOR == 1 && A32H_ABI_MINOR == 0, "minimum Linux handshake");
_Static_assert(A32H_CAP_X86_G02 == (1ULL << 13), "x86 execution capability");
_Static_assert(A32H_CAP_X86_SYNC_LDT == (1ULL << 14), "x86 descriptor capability");
_Static_assert(A32H_DACT_SYNC_LDT == (1U << 6), "x86 descriptor refresh");
_Static_assert(A32H_X86_INT_OS2 == 0x81 && A32H_X86_INT_HAIKU == 0x63 &&
               A32H_X86_CALL_GATE == 0xff, "x86 service vectors");
_Static_assert(A32H_X86_FEAT_UNRESERVE_LDT_LOW32 == 1 && A32H_X86_FEAT_OS2_TILED_512M == 2 &&
               A32H_X86_FEAT_HAIKU_INT63 == 4 && A32H_X86_FEAT_OS2_TRAP_GATE == 8,
               "x86 BOOT feature bits");
_Static_assert(sizeof(((a32h_x86_cpu_state_t *)0)->gate_args) == 31 * 4, "31 gate dwords");

_Static_assert(A32H_COMPAT_IOCTL == 0xc0186102UL, "A32H_COMPAT_IOCTL ioctl number");
_Static_assert(A32H_SET_ROBUST_LIST32 == 0x40106103UL, "A32H_SET_ROBUST_LIST32 ioctl number");
_Static_assert(A32H_SET_PROC == 0x40406104UL, "A32H_SET_PROC ioctl number");
_Static_assert(_Alignof(a32h_darwin_cpu_state_t) == 16, "Darwin CPU state alignment");

/* Pin each field independently, including equal-width neighboring fields. */
#define WIRE_OFFSET(record, field, offset) \
    _Static_assert(offsetof(a32h_##record##_t, field) == (offset), #record "." #field)

WIRE_OFFSET(compat_ioctl, fd, 0x000);
WIRE_OFFSET(compat_ioctl, cmd, 0x004);
WIRE_OFFSET(compat_ioctl, arg, 0x008);
WIRE_OFFSET(compat_ioctl, result, 0x010);

WIRE_OFFSET(robust_list32, head_hva, 0x000);
WIRE_OFFSET(robust_list32, len, 0x008);
WIRE_OFFSET(robust_list32, _pad, 0x00c);

WIRE_OFFSET(proc, exe_path_ptr, 0x000);
WIRE_OFFSET(proc, cmdline_ptr, 0x008);
WIRE_OFFSET(proc, cmdline_len, 0x010);
WIRE_OFFSET(proc, pid, 0x014);
WIRE_OFFSET(proc, tgid, 0x018);
WIRE_OFFSET(proc, ppid, 0x01c);
WIRE_OFFSET(proc, _reserved, 0x020);

WIRE_OFFSET(info, abi_major, 0x000);
WIRE_OFFSET(info, abi_minor, 0x002);
WIRE_OFFSET(info, flags, 0x004);
WIRE_OFFSET(info, caps, 0x008);
WIRE_OFFSET(info, window_hint, 0x010);
WIRE_OFFSET(info, page_size, 0x018);
WIRE_OFFSET(info, _pad, 0x01c);
WIRE_OFFSET(info, aot_socket, 0x020);
WIRE_OFFSET(info, _reserved, 0x08c);

WIRE_OFFSET(darwin_vmap, va, 0x000);
WIRE_OFFSET(darwin_vmap, len, 0x004);
WIRE_OFFSET(darwin_vmap, prot, 0x008);
WIRE_OFFSET(darwin_vmap, flags, 0x00c);

WIRE_OFFSET(darwin_boot, arch, 0x000);
WIRE_OFFSET(darwin_boot, abi_minor, 0x004);
WIRE_OFFSET(darwin_boot, window_base, 0x008);
WIRE_OFFSET(darwin_boot, vmap_ptr, 0x010);
WIRE_OFFSET(darwin_boot, vmap_cap, 0x018);
WIRE_OFFSET(darwin_boot, vmap_count, 0x01c);
WIRE_OFFSET(darwin_boot, entry_pc, 0x020);
WIRE_OFFSET(darwin_boot, entry_sp, 0x024);
WIRE_OFFSET(darwin_boot, entry_r0, 0x028);
WIRE_OFFSET(darwin_boot, entry_cpsr_or_msr, 0x02c);
WIRE_OFFSET(darwin_boot, commpage_va, 0x030);
WIRE_OFFSET(darwin_boot, commpage_size, 0x034);
WIRE_OFFSET(darwin_boot, aot_personality_hash, 0x038);
WIRE_OFFSET(darwin_boot, initial_tid, 0x040);
WIRE_OFFSET(darwin_boot, _pad0, 0x044);
WIRE_OFFSET(darwin_boot, _reserved, 0x048);

WIRE_OFFSET(darwin_cpu_state, gpr, 0x000);
WIRE_OFFSET(darwin_cpu_state, pc, 0x080);
WIRE_OFFSET(darwin_cpu_state, next_pc, 0x084);
WIRE_OFFSET(darwin_cpu_state, lr, 0x088);
WIRE_OFFSET(darwin_cpu_state, ctr, 0x08c);
WIRE_OFFSET(darwin_cpu_state, cpsr_or_cr, 0x090);
WIRE_OFFSET(darwin_cpu_state, xer, 0x094);
WIRE_OFFSET(darwin_cpu_state, fpscr, 0x098);
WIRE_OFFSET(darwin_cpu_state, vrsave, 0x09c);
WIRE_OFFSET(darwin_cpu_state, vscr, 0x0a0);
WIRE_OFFSET(darwin_cpu_state, tls_tp, 0x0a4);
WIRE_OFFSET(darwin_cpu_state, state_flags, 0x0a8);
WIRE_OFFSET(darwin_cpu_state, _pad0, 0x0ac);
WIRE_OFFSET(darwin_cpu_state, fpr, 0x0b0);
WIRE_OFFSET(darwin_cpu_state, vr, 0x1b0);
WIRE_OFFSET(darwin_cpu_state, _reserved, 0x3b0);

WIRE_OFFSET(darwin_trap, arch, 0x000);
WIRE_OFFSET(darwin_trap, tid, 0x004);
WIRE_OFFSET(darwin_trap, exit_reason, 0x008);
WIRE_OFFSET(darwin_trap, trap_imm, 0x00c);
WIRE_OFFSET(darwin_trap, fault_va, 0x010);
WIRE_OFFSET(darwin_trap, fault_kind, 0x014);
WIRE_OFFSET(darwin_trap, fault_is_prot, 0x018);
WIRE_OFFSET(darwin_trap, fault_syndrome, 0x01c);
WIRE_OFFSET(darwin_trap, cpu_state_ptr, 0x020);
WIRE_OFFSET(darwin_trap, reply_action, 0x028);
WIRE_OFFSET(darwin_trap, exit_status, 0x02c);
WIRE_OFFSET(darwin_trap, flush_va, 0x030);
WIRE_OFFSET(darwin_trap, flush_len, 0x034);
WIRE_OFFSET(darwin_trap, prot_va, 0x038);
WIRE_OFFSET(darwin_trap, prot_len, 0x03c);
WIRE_OFFSET(darwin_trap, prot_flags, 0x040);
WIRE_OFFSET(darwin_trap, spawn_tid, 0x044);
WIRE_OFFSET(darwin_trap, spawn_pc, 0x048);
WIRE_OFFSET(darwin_trap, spawn_sp, 0x04c);
WIRE_OFFSET(darwin_trap, spawn_r0, 0x050);
WIRE_OFFSET(darwin_trap, spawn_tls, 0x054);
WIRE_OFFSET(darwin_trap, _reserved, 0x058);

WIRE_OFFSET(x86_ldt_entry, base, 0x000);
WIRE_OFFSET(x86_ldt_entry, limit, 0x004);
WIRE_OFFSET(x86_ldt_entry, type, 0x008);
WIRE_OFFSET(x86_ldt_entry, dpl, 0x009);
WIRE_OFFSET(x86_ldt_entry, d_bit, 0x00a);
WIRE_OFFSET(x86_ldt_entry, flags, 0x00b);
WIRE_OFFSET(x86_ldt_entry, selector, 0x00c);
WIRE_OFFSET(x86_ldt_entry, gate_id, 0x00e);

WIRE_OFFSET(x86_ldt_sync, entries_ptr, 0x000);
WIRE_OFFSET(x86_ldt_sync, count, 0x008);
WIRE_OFFSET(x86_ldt_sync, flags, 0x00c);
WIRE_OFFSET(x86_ldt_sync, capacity, 0x010);
WIRE_OFFSET(x86_ldt_sync, generation, 0x014);
WIRE_OFFSET(x86_ldt_sync, _reserved, 0x018);

WIRE_OFFSET(x86_boot, arch, 0x000);
WIRE_OFFSET(x86_boot, abi_minor, 0x004);
WIRE_OFFSET(x86_boot, window_base, 0x008);
WIRE_OFFSET(x86_boot, vmap_ptr, 0x010);
WIRE_OFFSET(x86_boot, vmap_cap, 0x018);
WIRE_OFFSET(x86_boot, vmap_count, 0x01c);
WIRE_OFFSET(x86_boot, entry_eip, 0x020);
WIRE_OFFSET(x86_boot, entry_esp, 0x024);
WIRE_OFFSET(x86_boot, entry_eflags, 0x028);
WIRE_OFFSET(x86_boot, x86_features, 0x02c);
WIRE_OFFSET(x86_boot, initial_fs_base, 0x030);
WIRE_OFFSET(x86_boot, initial_gs_base, 0x034);
WIRE_OFFSET(x86_boot, initial_cs, 0x038);
WIRE_OFFSET(x86_boot, initial_ss, 0x03a);
WIRE_OFFSET(x86_boot, initial_ds, 0x03c);
WIRE_OFFSET(x86_boot, initial_es, 0x03e);
WIRE_OFFSET(x86_boot, initial_fs, 0x040);
WIRE_OFFSET(x86_boot, initial_gs, 0x042);
WIRE_OFFSET(x86_boot, initial_tid, 0x044);
WIRE_OFFSET(x86_boot, aot_personality_hash, 0x048);
WIRE_OFFSET(x86_boot, _reserved, 0x050);

WIRE_OFFSET(x86_cpu_state, gpr, 0x000);
WIRE_OFFSET(x86_cpu_state, eip, 0x020);
WIRE_OFFSET(x86_cpu_state, next_eip, 0x024);
WIRE_OFFSET(x86_cpu_state, eflags, 0x028);
WIRE_OFFSET(x86_cpu_state, seg_sel, 0x02c);
WIRE_OFFSET(x86_cpu_state, seg_base, 0x038);
WIRE_OFFSET(x86_cpu_state, seg_limit, 0x050);
WIRE_OFFSET(x86_cpu_state, seg_flags, 0x068);
WIRE_OFFSET(x86_cpu_state, cs_d, 0x06e);
WIRE_OFFSET(x86_cpu_state, ss_b, 0x06f);
WIRE_OFFSET(x86_cpu_state, tls_fs_base, 0x070);
WIRE_OFFSET(x86_cpu_state, tls_gs_base, 0x074);
WIRE_OFFSET(x86_cpu_state, fcw, 0x078);
WIRE_OFFSET(x86_cpu_state, fsw, 0x07a);
WIRE_OFFSET(x86_cpu_state, ftw, 0x07c);
WIRE_OFFSET(x86_cpu_state, fop, 0x07e);
WIRE_OFFSET(x86_cpu_state, mxcsr, 0x080);
WIRE_OFFSET(x86_cpu_state, state_flags, 0x084);
WIRE_OFFSET(x86_cpu_state, _pad_simd, 0x088);
WIRE_OFFSET(x86_cpu_state, st, 0x090);
WIRE_OFFSET(x86_cpu_state, xmm, 0x110);
WIRE_OFFSET(x86_cpu_state, gate_arg_bytes, 0x190);
WIRE_OFFSET(x86_cpu_state, gate_args, 0x194);
WIRE_OFFSET(x86_cpu_state, _reserved, 0x210);

WIRE_OFFSET(x86_trap, arch, 0x000);
WIRE_OFFSET(x86_trap, tid, 0x004);
WIRE_OFFSET(x86_trap, exit_reason, 0x008);
WIRE_OFFSET(x86_trap, trap_vector, 0x00c);
WIRE_OFFSET(x86_trap, trap_cookie, 0x010);
WIRE_OFFSET(x86_trap, fault_va, 0x014);
WIRE_OFFSET(x86_trap, fault_kind, 0x018);
WIRE_OFFSET(x86_trap, fault_is_prot, 0x01c);
WIRE_OFFSET(x86_trap, x86_trapno, 0x020);
WIRE_OFFSET(x86_trap, x86_errcode, 0x024);
WIRE_OFFSET(x86_trap, cpu_state_ptr, 0x028);
WIRE_OFFSET(x86_trap, reply_action, 0x030);
WIRE_OFFSET(x86_trap, exit_status, 0x034);
WIRE_OFFSET(x86_trap, flush_va, 0x038);
WIRE_OFFSET(x86_trap, flush_len, 0x03c);
WIRE_OFFSET(x86_trap, prot_va, 0x040);
WIRE_OFFSET(x86_trap, prot_len, 0x044);
WIRE_OFFSET(x86_trap, prot_flags, 0x048);
WIRE_OFFSET(x86_trap, spawn_tid, 0x04c);
WIRE_OFFSET(x86_trap, spawn_eip, 0x050);
WIRE_OFFSET(x86_trap, spawn_esp, 0x054);
WIRE_OFFSET(x86_trap, spawn_eax, 0x058);
WIRE_OFFSET(x86_trap, spawn_fs_base, 0x05c);
WIRE_OFFSET(x86_trap, spawn_gs_base, 0x060);
WIRE_OFFSET(x86_trap, fault_selector, 0x064);
WIRE_OFFSET(x86_trap, _reserved, 0x068);
#undef WIRE_OFFSET

/* Frozen ABI 1.x: _reserved ends at byte 60. The last four bytes are
 * implicit tail padding. Changing that requires synchronized headers. */
_Static_assert(sizeof(a32h_proc_t) == 64, "process record size");
_Static_assert(offsetof(a32h_proc_t, _reserved) + sizeof(((a32h_proc_t *)0)->_reserved)
               == sizeof(a32h_proc_t) - 4, "process record tail padding");

/* Incompatible pointer assignments catch signedness drift under -Werror
 * even when size and offset are unchanged. No field values are read. */
static void check_signed_fields(void)
{
    a32h_compat_ioctl_t ioctl_record;
    a32h_darwin_trap_t darwin;
    a32h_x86_trap_t x86;
    int32_t *fd = &ioctl_record.fd;
    int64_t *result = &ioctl_record.result;
    int32_t *darwin_status = &darwin.exit_status;
    int32_t *x86_status = &x86.exit_status;
    (void)fd;
    (void)result;
    (void)darwin_status;
    (void)x86_status;
}

/* --------------------------------------------------------------------------
 * 2. i386 Linux UAPI _fpstate_32 layout (arch/x86/include/uapi/asm/sigcontext.h)
 *    624 bytes total (pure FXSR mode: status = sw, magic = 0x0000 = X86_FXSR_MAGIC;
 *    sw_reserved[12] zeroed when no XSAVE tail is appended; legacy 80B _st[8]
 *    and cw/sw/tag at 0x00..0x6b are authoritative for x87 restoration on 32-bit
 *    sigreturn while _xmm[8] and mxcsr at 0x88..0x18f are authoritative for SSE):
 *      0x000..0x01b: 7 x u32 legacy FPU env (cw..fos)
 *      0x01c..0x06b: 8 x 10-byte legacy _st[8] (80 B, authoritative x87 state)
 *      0x06c..0x06f: u16 status + u16 magic (0x0000 = X86_FXSR_MAGIC)
 *      0x070..0x087: u32 _fxsr_env[6] (24 B)
 *      0x088..0x08f: u32 mxcsr + u32 reserved (8 B)
 *      0x090..0x10f: 8 x 16-byte _fxsr_st[8] (128 B)
 *      0x110..0x18f: 8 x 16-byte _xmm[8] (128 B, authoritative XMM state)
 *      0x190..0x23f: u32 padding1[44] (176 B)
 *      0x240..0x26f: u32 sw_reserved[12] (48 B, zeroed when XSAVE is absent)
 * -------------------------------------------------------------------------- */
typedef struct {
    uint32_t cw, sw, tag, ipoff, cssel, dataoff, datasel;
    uint8_t  _st[80];
    uint16_t status;
    uint16_t magic;
    uint32_t _fxsr_env[6];
    uint32_t mxcsr;
    uint32_t reserved;
    uint8_t  _fxsr_st[128];
    uint8_t  _xmm[128];
    uint32_t padding1[44];
    uint32_t sw_reserved[12];
} i386_uapi_fpstate_t;

_Static_assert(offsetof(i386_uapi_fpstate_t, _st) == 0x1c, "_st at 0x1c");
_Static_assert(offsetof(i386_uapi_fpstate_t, status) == 0x6c, "status at 0x6c");
_Static_assert(offsetof(i386_uapi_fpstate_t, magic) == 0x6e, "magic at 0x6e");
_Static_assert(offsetof(i386_uapi_fpstate_t, _fxsr_env) == 0x70, "_fxsr_env at 0x70");
_Static_assert(offsetof(i386_uapi_fpstate_t, mxcsr) == 0x88, "mxcsr at 0x88");
_Static_assert(offsetof(i386_uapi_fpstate_t, _fxsr_st) == 0x90, "_fxsr_st at 0x90");
_Static_assert(offsetof(i386_uapi_fpstate_t, _xmm) == 0x110, "_xmm at 0x110");
_Static_assert(offsetof(i386_uapi_fpstate_t, padding1) == 0x190, "padding1 at 0x190");
_Static_assert(offsetof(i386_uapi_fpstate_t, sw_reserved) == 0x240, "sw_reserved at 0x240");
_Static_assert(sizeof(i386_uapi_fpstate_t) == 624, "_fpstate_32 is 624 bytes");

/* --------------------------------------------------------------------------
 * 3. RV32 Linux UAPI signal structures (Linux v6.18 arch/riscv/include/uapi/asm/)
 * -------------------------------------------------------------------------- */
typedef struct {
    uint32_t sa_handler;
    uint32_t sa_flags;
    uint64_t sa_mask;
} rv32_kernel_sigaction_t;

_Static_assert(sizeof(rv32_kernel_sigaction_t) == 16, "rv32 kernel sigaction is 16 B");

typedef struct {
    uint64_t f[32];
    uint32_t fcsr;
    uint32_t _pad;
} rv32_d_ext_state_t;

_Static_assert(sizeof(rv32_d_ext_state_t) == 264, "rv32 __riscv_d_ext_state is 264 B");

typedef struct __attribute__((aligned(16))) {
    uint64_t f[64];
    uint32_t fcsr;
    uint32_t reserved[3];
} rv32_q_ext_state_t;

typedef union __attribute__((aligned(16))) {
    rv32_d_ext_state_t d;
    rv32_q_ext_state_t q;
} rv32_fp_state_t;

_Static_assert(sizeof(rv32_fp_state_t) == 528, "rv32 union __riscv_fp_state is 528 B");

typedef struct __attribute__((aligned(16))) {
    uint32_t        gregs[32];
    rv32_fp_state_t fpregs;
} rv32_sigcontext_t;

_Static_assert(sizeof(rv32_sigcontext_t) == 656, "rv32 sigcontext is 656 B");

typedef struct {
    uint32_t ss_sp;
    int32_t  ss_flags;
    uint32_t ss_size;
} rv32_stack_t;

_Static_assert(sizeof(rv32_stack_t) == 12, "rv32 stack_t is 12 B");

typedef struct __attribute__((aligned(16))) {
    uint32_t          uc_flags;
    uint32_t          uc_link;
    rv32_stack_t      uc_stack;
    uint32_t          uc_sigmask[2];
    uint8_t           uc_sigmask_ext[128 - 8];
    rv32_sigcontext_t uc_mcontext;
} rv32_ucontext_t;

_Static_assert(offsetof(rv32_ucontext_t, uc_mcontext) == 160, "rv32 uc_mcontext at 160");
_Static_assert(sizeof(rv32_ucontext_t) == 816, "rv32 ucontext is 816 B");

typedef struct __attribute__((aligned(16))) {
    uint8_t         info[128];
    rv32_ucontext_t uc;
} rv32_rt_sigframe_t;

_Static_assert(sizeof(rv32_rt_sigframe_t) == 944, "rv32 rt_sigframe is 944 B");

/* --------------------------------------------------------------------------
 * 4. MIPS32 frozen context layout (SPEC §5.1.2) — no overlapping fields
 * -------------------------------------------------------------------------- */
typedef struct __attribute__((aligned(16))) {
    uint32_t gpr[32];        /* 0x000..0x07f */
    uint32_t pc;             /* 0x080..0x083 */
    uint32_t next_pc;        /* 0x084..0x087 */
    uint32_t hi;             /* 0x088..0x08b */
    uint32_t lo;             /* 0x08c..0x08f */
    uint32_t ulr;            /* 0x090..0x093 */
    uint32_t fcsr;           /* 0x094..0x097 */
    uint8_t  in_delay_slot;  /* 0x098 */
    uint8_t  fr_mode;        /* 0x099 */
    uint8_t  llbit;          /* 0x09a */
    uint8_t  nan2008;        /* 0x09b */
    uint32_t lladdr;         /* 0x09c..0x09f */
    uint32_t llval;          /* 0x0a0..0x0a3 */
    uint32_t cp0_config1;    /* 0x0a4..0x0a7 */
    uint64_t guest_base;     /* 0x0a8..0x0af */
    uint64_t ibtc_ptr;       /* 0x0b0..0x0b7 */
    uint32_t exit_reason;    /* 0x0b8..0x0bb */
    uint32_t exit_info;      /* 0x0bc..0x0bf */
    uint64_t fpr[32];        /* 0x0c0..0x1bf */
} mips32_ctx_layout_t;

_Static_assert(offsetof(mips32_ctx_layout_t, pc) == 0x080, "mips32 pc at 0x080");
_Static_assert(offsetof(mips32_ctx_layout_t, ulr) == 0x090, "mips32 ulr at 0x090");
_Static_assert(offsetof(mips32_ctx_layout_t, fcsr) == 0x094, "mips32 fcsr at 0x094");
_Static_assert(offsetof(mips32_ctx_layout_t, in_delay_slot) == 0x098, "mips32 delay_slot at 0x098");
_Static_assert(offsetof(mips32_ctx_layout_t, lladdr) == 0x09c, "mips32 lladdr at 0x09c");
_Static_assert(offsetof(mips32_ctx_layout_t, llval) == 0x0a0, "mips32 llval at 0x0a0");
_Static_assert(offsetof(mips32_ctx_layout_t, guest_base) == 0x0a8, "mips32 guest_base at 0x0a8");
_Static_assert(offsetof(mips32_ctx_layout_t, fpr) == 0x0c0, "mips32 fpr at 0x0c0");
_Static_assert(sizeof(mips32_ctx_layout_t) == 0x1c0, "mips32_ctx_layout_t is 0x1c0 B");

/* --------------------------------------------------------------------------
 * 5. SPARC32 & SPARC64 signal frame prefix `sparc_stackf` and complete
 *    fixed `rt_signal_frame` layouts (Linux arch/sparc/include/uapi/asm/ptrace.h,
 *    arch/sparc/kernel/signal_32.c, arch/sparc/kernel/signal_64.c)
 * -------------------------------------------------------------------------- */
typedef struct {
    uint32_t locals[8];
    uint32_t ins[6];
    uint32_t fp;
    uint32_t callers_pc;
    uint32_t structptr;
    uint32_t xargs[6];
    uint32_t xxargs[1];
} sparc32_stackf_t;

_Static_assert(sizeof(sparc32_stackf_t) == 96, "sparc32_stackf_t is 96 B");

typedef struct {
    uint32_t psr;
    uint32_t pc;
    uint32_t npc;
    uint32_t y;
    uint32_t u_regs[16];
} sparc32_pt_regs_t;

_Static_assert(sizeof(sparc32_pt_regs_t) == 80, "sparc32_pt_regs_t is 80 B");

typedef struct {
    uint32_t ss_sp;
    int32_t  ss_flags;
    uint32_t ss_size;
} sparc32_stack_t;

typedef struct {
    sparc32_stackf_t  ss;            /* 0x000..0x05f (96 B) */
    uint8_t           info[128];     /* 0x060..0x0df (128 B) */
    sparc32_pt_regs_t regs;          /* 0x0e0..0x12f (80 B) */
    uint32_t          mask[2];       /* 0x130..0x137 (8 B sigset_t) */
    uint32_t          fpu_save;      /* 0x138..0x13b (4 B ptr) */
    uint32_t          insns[2];      /* 0x13c..0x143 (8 B) */
    sparc32_stack_t   stack;         /* 0x144..0x14f (12 B) */
    uint32_t          extra_size;    /* 0x150..0x153 (4 B) */
    uint32_t          rwin_save;     /* 0x154..0x157 (4 B ptr) */
} sparc32_rt_signal_frame_t;

_Static_assert(offsetof(sparc32_rt_signal_frame_t, regs) == 0xe0, "sparc32 regs at 0xe0");
_Static_assert(offsetof(sparc32_rt_signal_frame_t, mask) == 0x130, "sparc32 mask at 0x130");
_Static_assert(offsetof(sparc32_rt_signal_frame_t, fpu_save) == 0x138, "sparc32 fpu_save at 0x138");
_Static_assert(offsetof(sparc32_rt_signal_frame_t, stack) == 0x144, "sparc32 stack at 0x144");
_Static_assert(offsetof(sparc32_rt_signal_frame_t, extra_size) == 0x150, "sparc32 extra_size at 0x150");
_Static_assert(offsetof(sparc32_rt_signal_frame_t, rwin_save) == 0x154, "sparc32 rwin_save at 0x154");
_Static_assert(sizeof(sparc32_rt_signal_frame_t) == 344, "sparc32_rt_signal_frame_t is 344 B");

typedef struct {
    uint64_t locals[8];
    uint64_t ins[6];
    uint64_t fp;
    uint64_t callers_pc;
    uint64_t structptr;
    uint64_t xargs[6];
    uint64_t xxargs[1];
} sparc64_stackf_t;

_Static_assert(sizeof(sparc64_stackf_t) == 192, "sparc64_stackf_t is 192 B");

typedef struct {
    uint64_t u_regs[16];
    uint64_t tstate;
    uint64_t tpc;
    uint64_t tnpc;
    uint32_t y;
    uint32_t magic;
} sparc64_pt_regs_t;

_Static_assert(sizeof(sparc64_pt_regs_t) == 160, "sparc64_pt_regs_t is 160 B");

typedef struct {
    uint64_t ss_sp;
    int32_t  ss_flags;
    int32_t  _pad;
    uint64_t ss_size;
} sparc64_stack_t;

typedef struct {
    sparc64_stackf_t  ss;         /* 0x000..0x0bf (192 B) */
    uint8_t           info[128];  /* 0x0c0..0x13f (128 B) */
    sparc64_pt_regs_t regs;       /* 0x140..0x1df (160 B) */
    uint64_t          fpu_save;   /* 0x1e0..0x1e7 (8 B ptr) */
    sparc64_stack_t   stack;      /* 0x1e8..0x1ff (24 B) */
    uint64_t          mask;       /* 0x200..0x207 (8 B sigset_t) */
    uint64_t          rwin_save;  /* 0x208..0x20f (8 B ptr) */
} sparc64_rt_signal_frame_t;

_Static_assert(offsetof(sparc64_rt_signal_frame_t, regs) == 0x140, "sparc64 regs at 0x140");
_Static_assert(offsetof(sparc64_rt_signal_frame_t, fpu_save) == 0x1e0, "sparc64 fpu_save at 0x1e0");
_Static_assert(offsetof(sparc64_rt_signal_frame_t, stack) == 0x1e8, "sparc64 stack at 0x1e8");
_Static_assert(offsetof(sparc64_rt_signal_frame_t, mask) == 0x200, "sparc64 mask at 0x200");
_Static_assert(offsetof(sparc64_rt_signal_frame_t, rwin_save) == 0x208, "sparc64 rwin_save at 0x208");
_Static_assert(sizeof(sparc64_rt_signal_frame_t) == 528, "sparc64_rt_signal_frame_t is 528 B");

/* --------------------------------------------------------------------------
 * 6. LoongArch64 & PPC64 symbolic HWCAP / CPUCFG masks (Phase 2 integer vs Phase 3 FP/SIMD)
 * -------------------------------------------------------------------------- */
enum {
    LA_HWCAP_CPUCFG  = (1U << 0),
    LA_HWCAP_LAM     = (1U << 1),
    LA_HWCAP_UAL     = (1U << 2),
    LA_HWCAP_FPU     = (1U << 3),
    LA_HWCAP_LSX     = (1U << 4),
    LA_HWCAP_LASX    = (1U << 5),
    LA_HWCAP_CRC32   = (1U << 6),
    LA_HWCAP_P2_INT_PROFILE = (LA_HWCAP_CPUCFG | LA_HWCAP_LAM | LA_HWCAP_UAL |
                               LA_HWCAP_CRC32),
    LA_HWCAP_BASE_PROFILE   = (LA_HWCAP_P2_INT_PROFILE | LA_HWCAP_FPU),
    LA_HWCAP_SIMD_PROFILE   = (LA_HWCAP_BASE_PROFILE | LA_HWCAP_LSX | LA_HWCAP_LASX),
    LA_CPUCFG2_LAM          = (1U << 22)
};

_Static_assert(LA_HWCAP_P2_INT_PROFILE == 0x0047U, "LoongArch P2 int HWCAP == 0x0047");
_Static_assert(LA_HWCAP_BASE_PROFILE == 0x004fU, "LoongArch scalar+FPU HWCAP == 0x004f");
_Static_assert(LA_HWCAP_SIMD_PROFILE == 0x007fU, "LoongArch SIMD HWCAP == 0x007f");
_Static_assert((LA_CPUCFG2_LAM & (1U << 22)) != 0U, "CPUCFG2_LAM is bit 22");

#define PPC_FEAT_32           0x80000000U
#define PPC_FEAT_64           0x40000000U
#define PPC_FEAT_ALTIVEC      0x10000000U
#define PPC_FEAT_FPU          0x08000000U
#define PPC_FEAT_MMU          0x04000000U
#define PPC_FEAT_ICACHE_SNOOP 0x00002000U
#define PPC_FEAT_ARCH_2_05    0x00001000U
#define PPC_FEAT_ARCH_2_06    0x00000100U
#define PPC_FEAT_VSX          0x00000080U
#define PPC_FEAT_TRUE_LE      0x00000002U
#define PPC64_HWCAP_PROFILE   (PPC_FEAT_32 | PPC_FEAT_64 | PPC_FEAT_ALTIVEC | \
                               PPC_FEAT_FPU | PPC_FEAT_MMU | PPC_FEAT_ICACHE_SNOOP | \
                               PPC_FEAT_ARCH_2_05 | PPC_FEAT_ARCH_2_06 | \
                               PPC_FEAT_VSX | PPC_FEAT_TRUE_LE)

_Static_assert(PPC64_HWCAP_PROFILE == 0xdc003182U, "PPC64 HWCAP == 0xdc003182");

int main(void) {
    check_signed_fields();
    /* Verify i386 signal stack alignment formula: ((sp + 4) & ~15) - 4 */
    for (uint32_t raw_sp = 0xbfff0000U; raw_sp < 0xbfff0020U; ++raw_sp) {
        uint32_t sp = ((raw_sp + 4U) & ~15U) - 4U;
        if ((sp & 15U) != 12U || sp > raw_sp) {
            fprintf(stderr, "FAIL: i386 signal sp alignment for 0x%08x -> 0x%08x\n",
                    raw_sp, sp);
            return 1;
        }
    }
    printf("CHECK-ABI-INVARIANTS OK\n");
    return 0;
}
