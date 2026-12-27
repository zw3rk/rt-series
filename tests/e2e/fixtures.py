# Copyright 2026 Moritz Angermann <moritz@zw3rk.com>, zw3rk pte. ltd.
# SPDX-License-Identifier: Apache-2.0
"""Guest fixture inventory. All paths below are relative to read-only mounts."""

import struct
from pathlib import Path

POSIX = "e2e_posix_lifecycle"
DYN = "e2e_dyn_pipeline"
ABI = "e2e_g02_abi_contract"
DIFF = "e2e_difftest_parity"

# uniform ABI -> (translator, QEMU suffix). ppc64 is ELFv1 big-endian.
TARGETS = {
    "armhf": ("a32rt", "arm"),
    "armel": ("a32rt", "arm"),
    "i686": ("i686rt", "i386"),
    "mipsel": ("mips32rt", "mipsel"),
    "mips": ("mips32rt", "mips"),
    "ppc32": ("ppc32rt", "ppc"),
    "sparc32": ("sparc32rt", "sparc"),
    "riscv64": ("rvrt", "riscv64"),
    "riscv32": ("rvrt", "riscv32"),
    "loongarch64": ("loongarch64rt", "loongarch64"),
    "ppc64le": ("ppc64rt", "ppc64le"),
    "ppc64": ("ppc64rt", "ppc64"),
    "mips64el": ("mips64rt", "mips64el"),
    "mips64eb": ("mips64rt", "mips64"),
    "sparc64": ("sparc64rt", "sparc64"),
    "s390x": ("s390xrt", "s390x"),
}

# Class A uses its ISA-specific thread/signal guests. In particular the
# uniform SPARC32 glibc binary targets SPARC32PLUS, not the V8 engine.
THREADS = {
    "i686": ("_build/test_p4_threads_signals", "golden/test_p4_threads_signals.out"),
    "mipsel": ("_build/parity/p4-le", "p4_golden_le.txt"),
    "mips": ("_build/parity/p4-be", "p4_golden_be.txt"),
    "ppc32": ("_build/parity/p4_threads", "golden/p4_threads-750.txt"),
    "sparc32": ("tests/guests/p4_threads", "golden/p4_threads.out"),
}

# Guest cwd matters for relative dlopen paths. The MIPS64 loader resolves
# argv[0] inside its sysroot. RV64's tiny interpreter has an absolute path.
# ABI -> (cwd, program, golden relative to tests/, arguments)
DYNAMIC = {
    "i686": ("_build", "./test_p5_dyn", "golden/test_p5_dyn.out", ()),
    "mipsel": ("_build/parity", "./p5-le", "p5_golden_le.txt", ("./p5helper-le.so",)),
    "mips": ("_build/parity", "./p5-be", "p5_golden_be.txt", ("./p5helper-be.so",)),
    "ppc32": ("_build/parity", "./p5_dyn", "golden/p5_dyn-750.txt", ()),
    "sparc32": ("tests/guests", "./p5_dyn", "golden/p5_dyn.out", ()),
    "riscv64": ("_build", "./aot-cache-dynamic-main-a",
                "golden/aot-cache-dynamic-main-a.stdout", ()),
    "loongarch64": ("_build", "./test_p5_dyn", "golden/p5_dyn.out", ("./p5_dynlib.so", "MARKER")),
    "ppc64le": ("_build/parity", "./p5_dyn", "golden/p5_dyn.out", ()),
    "ppc64": ("_build/pbe", "./p5_dyn", "golden-be/p5_dyn.out", ()),
    "mips64el": ("tests/sysroot", "/p5-n64le", "golden/p5-dyn-n64le.out", ("p5arg1", "p5arg2")),
    "sparc64": ("tests/guests", "./guest_p5_dyn", "golden/p5_dyn.out", ()),
    "s390x": ("tests/sysroot", "/s390xrt/_build/parity/p5_dyn",
              "golden/p5_dyn.out", ("./p5_dynlib.so", "MARKER")),
}

TCG = b"""== TCG multiarch smoke (guest pagesize=%d) ==
PASS [tcg]: signals SIGUSR1 x1
PASS [tcg]: segfault si_signo + si_addr page offset
PASS [tcg]: prot-none trap + restore
PASS [tcg]: test-mmap sub-page permissions
PASS [tcg]: testthread join exact + munmap-pthread
PASS [tcg]: float_convs double->long goldens + accum interval
PASS [tcg]: sha1 KAT abc=a9993e36...
TCG_SMOKE RESULT: pass=7 fail=0 skip=0
TCG_SMOKE ALL_OK
"""

P3 = b"""== P3 torture: signal frames, sigaltstack, VM, atomics ==
PASS [p3]: sig-frame-gpr si_signo/si_code/ucontext + stolen reservation
PASS [p3]: sig-frame-fpr FP env + values survive async handler
PASS [p3]: sigaltstack SS_ONSTACK verified
PASS [p3]: unaligned-cross-page straddling load/store exact
PASS [p3]: mprotect/munmap immediacy + si_addr page check
PASS [p3]: atomic-race 2x200000 fetch_add exact
P3_TORTURE RESULT: pass=6 fail=0 skip=0
P3_TORTURE ALL_OK
"""

HOST_SMOKE = b"""host-smoke: auxv-pagesize PASS
host-smoke: anonymous-mmap PASS
host-smoke: pthread-tls PASS
host-smoke: interrupted-read PASS
"""


def golden(repo, name):
    data = (Path("..") / repo / "tests" / name).read_bytes()
    if repo == "mips32rt":
        # These two oracle transcripts include compiler metadata and exit status.
        if name.startswith("p5_"):
            data = data[data.index(b"P5 shared-libc:"):]
        data, status, end = data.rsplit(b"\n", 2)
        if status not in (b"P4-EXIT=0", b"LE-EXIT=0", b"BE-EXIT=0") or end:
            raise ValueError(f"bad exit record in {name}")
        data += b"\n"
    if not data:
        raise ValueError(f"empty golden {repo}/{name}")
    return data


def interpreter(path):
    """Require an actual PT_INTERP, including for big-endian ELF32/ELF64."""
    data = path.read_bytes()
    if data[:4] != b"\x7fELF" or data[4] not in (1, 2) or data[5] not in (1, 2):
        raise ValueError(f"bad ELF {path}")
    endian = "<" if data[5] == 1 else ">"
    wide = data[4] == 2
    fmt = endian + ("Q" if wide else "I")
    offset, = struct.unpack_from(fmt, data, 32 if wide else 28)
    size, count = struct.unpack_from(endian + "HH", data, 54 if wide else 42)
    for i in range(count):
        start = offset + i * size
        if struct.unpack_from(endian + "I", data, start)[0] != 3:
            continue
        pos, = struct.unpack_from(fmt, data, start + (8 if wide else 4))
        length, = struct.unpack_from(fmt, data, start + (32 if wide else 16))
        value = data[pos:pos + length]
        if (len(value) == length and value.startswith(b"/") and
                value.endswith(b"\0") and value.count(b"\0") == 1):
            return value[:-1].decode()
    raise ValueError(f"missing or invalid PT_INTERP in {path}")


def check_arm_elf(path, abi):
    """Require a loadable little-endian ARM EABI5 executable for this float ABI."""
    with path.open("rb") as source:
        header = source.read(52)
        if len(header) != 52 or header[:7] != b"\x7fELF\x01\x01\x01":
            raise ValueError(f"{path}: expected little-endian ELF32")
        kind, machine, version = struct.unpack_from("<HHI", header, 16)
        if kind not in (2, 3) or machine != 40 or version != 1:  # ET_EXEC or ET_DYN
            raise ValueError(f"{path}: expected ARM executable")
        phoff, _, flags, ehsize, entsize, count = struct.unpack_from("<IIIHHH", header, 28)
        float_abi = {"armhf": 0x400, "armel": 0x200}[abi]
        if flags & 0xff000000 != 0x05000000 or flags & 0x600 != float_abi:
            raise ValueError(f"{path}: incompatible {abi} e_flags={flags:#010x}")

        size = source.seek(0, 2)
        if (ehsize != 52 or phoff < ehsize or entsize != 32 or not count or
                phoff + count * entsize > size):
            raise ValueError(f"{path}: invalid ELF32 program header table")
        source.seek(phoff)
        loaded = False
        for _ in range(count):
            entry = source.read(entsize)
            if len(entry) != entsize:
                raise ValueError(f"{path}: truncated program header")
            segment, offset, vaddr, _, filesz, memsz = struct.unpack_from("<6I", entry)
            if segment != 1:  # PT_LOAD
                continue
            if filesz > memsz or offset + filesz > size or vaddr + memsz > 1 << 32:
                raise ValueError(f"{path}: invalid PT_LOAD bounds")
            if filesz:
                loaded = True
        if not loaded:
            raise ValueError(f"{path}: missing file-backed PT_LOAD")


def check_uniform_arm(build):
    for abi in ("armhf", "armel"):
        for guest in ("p3_torture", "smoke_tcg"):
            check_arm_elf(build / "uniform" / abi / guest, abi)


if __name__ == "__main__":
    check_uniform_arm(Path("_build"))
