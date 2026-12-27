# Copyright 2026 Moritz Angermann <moritz@zw3rk.com>, zw3rk pte. ltd.
# SPDX-License-Identifier: Apache-2.0
"""Run from the series root. Only the private results directory is writable."""

import os
import re
import shlex
import signal
import subprocess
import sys
import tempfile
import uuid
from collections import Counter
from pathlib import Path

from fixtures import (ABI, DIFF, DYN, POSIX, DYNAMIC, HOST_SMOKE, P3, TARGETS,
                      TCG, THREADS, check_arm_elf, check_uniform_arm, golden, interpreter)

ROOT = Path.cwd()
BUILD = ROOT / "_build"
FLAGS = "-std=c11 -Werror=vla -pedantic -Wall -Wextra -Werror -pthread".split()
BOUND = ["timeout", "--kill-after=15s"]


def command(*args, seconds=20, script=None):
    proc = subprocess.run([*BOUND, f"{seconds}s", *args], input=script,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if proc.returncode:
        raise ValueError(f"{args[0]} exit={proc.returncode} "
                         f"{(proc.stderr or proc.stdout)[-400:]!r}")
    return proc.stdout, proc.stderr


class Results:
    def __init__(self):
        self.passed = self.failed = self.skipped = 0

    def row(self, category, name, status, details=""):
        print(f"E2E_ROW category={category} case={name} status={status} {details}".rstrip(),
              flush=True)
        if status == "PASS":
            self.passed += 1
        elif status == "SKIP":
            self.skipped += 1
        else:
            self.failed += 1

    def check(self, category, name, test, *args):
        try:
            details = test(*args)
        except (OSError, ValueError) as exc:
            self.row(category, name, "FAIL", f"reason={exc}")
        else:
            self.row(category, name, "PASS", details or "")


def lifecycle(out):
    binary = out / "lifecycle"
    command(*shlex.split(os.getenv("CC", "cc")), *FLAGS,
            "tests/e2e/e2e_posix_lifecycle.c", "-o", binary)
    stdout, _ = command(binary)
    if stdout != b"lifecycle checksum=1b064c44\n":
        raise ValueError(f"unexpected output {stdout!r}")
    return "checksum=1b064c44 exit=0"


def headers():
    data = Path("include/a32host.h").read_bytes()
    for macro, number in ((b"MAJOR", b"1"), (b"MINOR_X86_G02", b"3")):
        if not re.search(rb"^#define\s+A32H_ABI_" + macro + rb"\s+" + number + rb"U$",
                         data, re.MULTILINE):
            raise ValueError("expected A32H_ABI 1.3")
    for repo in ("a32rt", "i686rt", "mips32rt", "ppc32rt", "sparc32rt"):
        if (ROOT.parent / repo / "include/a32host.h").read_bytes() != data:
            raise ValueError(f"{repo}/include/a32host.h differs")
    return "abi=1.3 identical=6"


# Only these native checks print subtest results besides the required markers.
# Match whole lines so a failure next to a PASS cannot hide in the transcript.
NATIVE_SUBTESTS = {
    ("a32rt", "test-g02"): b"""PASS g02 units
PASS g02 it-str (itstate + 24 classifier vectors)
PASS g02 svc-storm (400 same-pc svc, exit=42)
PASS g02 exit-thread (rc=7)
PASS g02 worker-exit-process (status=42)
PASS g02 unmap-prot (is_prot=0, exit=42)
PASS g02 dt-interp (exit=42 traps=18)
PASS g02 dt-dbt (exit=42 traps=18)
PASS g02 dt-lockstep (exit=42 traps=18)
PASS g02 difftest-genuine (18 traps)
PASS g02 interp (exit=42 traps=18)
PASS g02 dbt (exit=42 traps=18)
PASS g02 difftest (exit=42 traps=18)""".splitlines(),
    ("ppc32rt", "check_p32_darwin_g02"): b"""darwin-g02-a (engine 0): PASS
darwin-g02-a (engine 1): PASS
darwin-g02-b (engine 0): PASS
darwin-g02-b (engine 1): PASS
darwin-g02-c (engine 0): PASS
darwin-g02-c (engine dbt): PASS
darwin-g02-d (interp): PASS
darwin-g02-e (difftest): PASS""".splitlines(),
    ("ppc32rt", "check_p32_darwin_tlsvm"): b"""altivec-k (engine 0): PASS
altivec-k (engine 1): PASS
altivec-m (engine 0): PASS
altivec-m (engine 1): PASS
altivec-l (thread exit): PASS
altivec-lp (worker exit process): PASS
altivec-n (difftest): PASS
altivec-o (cli helpers): PASS""".splitlines(),
}


def contract(repo, program, markers, *args):
    binary = ROOT.parent / repo / "_build" / program
    stdout, stderr = command(binary, *args, seconds=90)
    if stderr:
        raise ValueError(f"unexpected stderr {stderr[:250]!r}")
    check_native_stdout(repo, program, markers, stdout)
    return "exit=0"


def check_native_stdout(repo, program, markers, stdout):
    lines = stdout.splitlines()
    allowed = NATIVE_SUBTESTS.get((repo, program), ())
    if repo == "ppc32rt":
        # Both PPC checks must report every subtest exactly once, in any order.
        expected = Counter([*allowed, *markers])
        actual = Counter(lines)
        if actual != expected:
            raise ValueError(f"missing={expected - actual} extra={actual - expected}")
        return
    for line in lines:
        if line not in markers and line not in allowed:
            raise ValueError(f"unexpected stdout {line[:250]!r}")
    if not all(marker in lines for marker in markers):
        raise ValueError(f"missing success marker in {lines[-3:]!r}")


def native_checks(results, out):
    results.check(POSIX, "host", lifecycle, out)
    results.check(ABI, "a32host.h", headers)
    checks = [
        ("a32rt", "test-g02", [b"PASS g02 interp==dbt (18 traps)",
                                b"PASS g02 darwin bridge: 0 divergences", b"PASS g02 all"]),
        ("i686rt", "test_g02", [b"100000 thunk round-trips, ESP drift 0, DIFFTEST: EQUAL",
                                b"G02-I686 OK"], "--difftest"),
        ("ppc32rt", "check_p32_darwin_g02", [b"check_p32_darwin_g02: ALL OK"]),
        ("ppc32rt", "check_p32_darwin_tlsvm", [b"check_p32_darwin_tlsvm: ALL OK"]),
        ("rvrt", "test-linux-restart", [b"Linux syscall restart decision checks passed"]),
        ("rvrt", "test-signal-frame", [b"signal frame codec tests passed"]),
    ]
    for repo, program, *args in checks:
        results.check(ABI, f"{repo}/{program}", contract, repo, program, *args)


# Both benchmark revisions in the series cache have a frozen smoke CRC.
# Check every byte except the three decimal measurements, including the
# newline after ALL_PASS. A full run accidentally selected as smoke fails.
def benchmark(data):
    stable, fields = re.subn(rb" (us|ops_sec|total_us)=[0-9]+", rb" \1=*", data)
    expected = b"""BENCH coremark us=* ops_sec=* crc=0x%08x PASS
BENCH chacha20 us=* ops_sec=* crc=0x5ff8eba4 PASS
BENCH vfp_simd us=* ops_sec=* crc=0xfffff160 PASS
BENCH calls_ibtc us=* ops_sec=* crc=0x5b06486e PASS
BENCH syscalls us=* ops_sec=* crc=0x00000064 PASS
BENCH total_us=* ALL_PASS
"""
    if fields != 11 or stable not in (expected % 0x8def, expected % 0xedd5):
        raise ValueError(f"invalid smoke transcript {data[:360]!r}")
    return stable


def engine(abi, mode, root=None):
    repo, qemu = TARGETS[abi]
    if mode == "qemu":
        return [f"/build/qemu/qemu-{qemu}"]
    opt = ["--engine", mode] if repo in ("i686rt", "sparc32rt") else ["--" + mode]
    if root:
        opt += ["--sysroot", root]
    return [f"/build/rt-linux/{repo}", *opt, "--"]


class Matrix:
    """One container, independent status/stdout/stderr files for every process."""

    def __init__(self, out):
        self.out = out
        self.jobs = []
        self.script = ["set -eu", "ulimit -c 0", "export LC_ALL=C"]
        self.mounts = {BUILD / name: "/build/" + name for name in
                       ("bench", "uniform", "qemu", "rt-linux")}
        for repo, _ in TARGETS.values():
            self.mounts[ROOT.parent / repo] = "/" + repo

    def add(self, category, name, commands, expected, cwd="/tmp"):
        # sh -s reads the batch from stdin. Keep guest stdin separate. For
        # pipelines record the producer status even when the consumer succeeds.
        paths = {}
        for mode, stages in commands.items():
            key = f"{len(self.jobs)}-{mode}"
            prefix = f"/out/{key}"
            paths[mode] = (self.out / key, len(stages))
            parts = []
            for i, argv in enumerate(stages):
                cmd = shlex.join([*BOUND, "20s", *argv])
                parts.append(f'(rc=0; {cmd} 2>{prefix}.{i}.err || rc=$?; '
                             f'printf "%s\\n" "$rc" >{prefix}.{i}.rc)')
            self.script.append(f"(cd {shlex.quote(cwd)} && " + " | ".join(parts) +
                               f") </dev/null >{prefix}.out")
        self.jobs.append((category, name, paths, expected))

    def parity(self, abi, name, program, expected, *args):
        commands = {}
        for mode in ("interp", "dbt", "qemu"):
            # a32rt consumes the path separately from the guest argv vector.
            argv0 = [program] if abi.startswith("arm") and mode != "qemu" else []
            commands[mode] = [[*engine(abi, mode), program, *argv0, *args]]
        self.add(DIFF if expected is None else POSIX, f"{abi}/{name}", commands, expected)

    def dynamic(self, abi, cwd, program, answer, args):
        repo = TARGETS[abi][0]
        base = ROOT.parent / repo
        root = f"/{repo}/tests/sysroot" + ("-be" if abi == "ppc64" else "")
        guest = base / cwd / program.lstrip("/")
        if abi == "s390x":
            guest = ROOT.parent / program[1:]
        loader = interpreter(guest)
        if abi == "riscv64":
            # The sibling linker embeds its build path in PT_INTERP.
            local = base / "_build/aot-cache-dynamic-loader"
            if loader != str(local):
                raise ValueError(f"stale RV64 interpreter path {loader}")
            self.mounts[local] = loader
            root = "/"
        env = {"mips": ["P5_MARKER=p5-lane-l5b"], "mipsel": ["P5_MARKER=p5-lane-l5b"],
               "mips64el": ["P5_SENTINEL=dyn-env-ok"]}.get(abi, [])
        commands = {mode: [["env", *env, *engine(abi, mode, root), program, *args]]
                    for mode in ("interp", "dbt")}
        self.add(DYN, f"{abi}/PT_INTERP", commands, golden(repo, answer), f"/{repo}/{cwd}")

    def pipeline(self):
        root = "/a32rt/_build/sysroot-armv7"
        busybox = root + "/bin/busybox"
        interpreter(ROOT.parent / busybox[1:])
        commands = {}
        for mode in ("interp", "dbt"):
            run = [*engine("armhf", mode, root), busybox, "busybox"]
            commands[mode] = [[*run, "printf", "zeta\\nalpha\\nalpha\\n"],
                              [*run, "sort", "-u"], [*run, "tr", "a-z", "A-Z"]]
        self.add(DYN, "armhf/busybox-printf-sort-tr", commands, b"ALPHA\nZETA\n")

    def plan(self):
        check_uniform_arm(BUILD)
        check_arm_elf(BUILD / "bench/bench-armhf", "armhf")
        family = "/rvrt/_build/rvrt-linux-aarch64-family-owner"
        if not (ROOT.parent / family[1:]).is_file():
            family = "/build/rt-linux/rvrt-family"
        self.add(ABI, "rvrt/selftest-host",
                 {"linux": [[family, "--selftest-host"]]}, HOST_SMOKE)
        self.pipeline()
        for abi, fixture in DYNAMIC.items():
            self.dynamic(abi, *fixture)
        for abi, (repo, _) in TARGETS.items():
            if abi in THREADS:
                path, answer = THREADS[abi]
                self.parity(abi, "threads", f"/{repo}/{path}", golden(repo, answer))
            elif abi.startswith("arm"):
                self.parity(abi, "p3_torture", f"/build/uniform/{abi}/p3_torture", P3)
            else:
                page = 8192 if abi == "sparc64" else 4096
                self.parity(abi, "smoke_tcg", f"/build/uniform/{abi}/smoke_tcg",
                            TCG % page, str(page))
            if abi not in ("armel", "mips", "mips64eb"):
                suffix = "ppc64be" if abi == "ppc64" else abi
                self.parity(abi, "bench", f"/build/bench/bench-{suffix}", None, "--smoke")

    def execute(self, results):
        name = "rt-e2e-" + uuid.uuid4().hex
        args = ["docker", "run", "--name", name, "--rm", "--platform", "linux/arm64",
                "--network=none", "--pull=never", "-i", "-v", f"{self.out}:/out"]
        for path, mount in self.mounts.items():
            if not path.exists():
                raise ValueError(f"missing {path}")
            args += ["-v", f"{path}:{mount}:ro"]
        try:
            command(*args, "debian:trixie-slim", "sh", "-s", seconds=180,
                    script=("\n".join(self.script) + "\n").encode())
        finally:
            results.check("cleanup", "docker", cleanup, name)
        for category, case, paths, expected in self.jobs:
            results.check(category, case, compare, paths, expected, case)


def cleanup(name):
    def leftovers():
        return command("docker", "ps", "-aq", "--filter", f"name=^/{name}$", seconds=5)[0]
    if leftovers():
        command("docker", "rm", "-f", name, seconds=5)
        if leftovers():
            raise ValueError(f"container still present: {name}")
        raise ValueError(f"container required forced cleanup: {name}")
    return "leftovers=0"


# These glibc P3 guests probe clone3 before falling back to clone. Both
# a32rt engines must agree, including when the probe stops emitting a warning.
P3_PROBE = {
    "armhf/p3_torture": b"a32rt: unimplemented ARM EABI syscall 435 (0x1b3) at pc=0x00024c56\n",
    "armel/p3_torture": b"a32rt: unimplemented ARM EABI syscall 435 (0x1b3) at pc=0x0002f80c\n",
}


def compare(paths, expected, case=None):
    if not paths:
        raise ValueError("no executions")
    reference = expected
    probe = None
    for mode, (prefix, stages) in paths.items():
        data = prefix.with_suffix(".out").read_bytes()
        for i in range(stages):
            rc = prefix.with_suffix(f".{i}.rc").read_bytes()
            error = prefix.with_suffix(f".{i}.err").read_bytes()
            if case in P3_PROBE and mode in ("interp", "dbt") and i == 0:
                if probe is None and error in (b"", P3_PROBE[case]):
                    probe = error
                allowed = probe
            else:
                allowed = b""
            if rc != b"0\n" or error != allowed:
                raise ValueError(f"{mode} stage={i} exit={rc.strip()!r} "
                                 f"stderr={error[:250]!r} stdout={data[-180:]!r}")
        if expected is None:
            data = benchmark(data)
        if reference is None:
            reference = data
        if data != reference:
            raise ValueError(f"{mode} stdout mismatch got={data[:320]!r} want={reference[:320]!r}")
    details = f"modes={','.join(paths)} exit=0"
    if expected is None:
        details += " crc=" + ",".join(re.findall(r"crc=(0x[0-9a-f]+)", reference.decode()))
    return details


def interrupted(signum, frame):
    raise RuntimeError(f"received signal {signum}")


def main():
    results = Results()
    signal.signal(signal.SIGTERM, interrupted)
    signal.signal(signal.SIGINT, interrupted)
    try:
        BUILD.mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=BUILD, prefix="e2e-") as tmp:
            out = Path(tmp)
            native_checks(results, out)
            matrix = Matrix(out)
            matrix.plan()
            matrix.execute(results)
    except Exception as exc:
        results.row("suite", "runner", "FAIL", f"reason={exc}")
    print(f"E2E_SUMMARY pass={results.passed} fail={results.failed} skip={results.skipped}")
    return 0 if results.passed > 0 and results.failed == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
