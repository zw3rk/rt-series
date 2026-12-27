# Copyright 2026 Moritz Angermann <moritz@zw3rk.com>, zw3rk pte. ltd.
# SPDX-License-Identifier: Apache-2.0
"""Local harness contract tests. The translator matrix runs in make test-e2e."""

import os
import re
import shlex
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, "tests/e2e")
from fixtures import TARGETS, check_arm_elf
from run import FLAGS, NATIVE_SUBTESTS, P3_PROBE, check_native_stdout, compare, contract

BENCH = ". tools/remote_bench_common.sh\n"
PAYLOADS = ". tools/catalogue_payloads.sh\n"
SUITES = """. tools/grind_suites.sh
CURRENT_ARCH=host GRIND_FAIL=0 GRIND_PASS=0
"""
CHECK_COUNTS = '\n[ "$GRIND_FAIL" = 0 ] && [ "$GRIND_PASS" = 1 ]'


class Harness(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory(dir=Path("_build").resolve())
        self.addCleanup(scratch.cleanup)
        self.tmp = Path(scratch.name)
        self.env = {k: v for k, v in os.environ.items() if not k.startswith(
            ("GRIND_", "CATALOGUE_", "LTP_", "LIBC_TEST_", "TESTFLOAT_"))}
        self.env.update(TMPDIR=str(self.tmp), GRIND_BACKEND="linux")

    def command(self, *argv, rc=0, data=None):
        proc = subprocess.run(["timeout", "--kill-after=30s", "20s", *argv],
                              env=self.env, capture_output=True, input=data)
        self.assertEqual(proc.returncode, rc, (argv, proc.stdout, proc.stderr))
        return proc.stdout

    def shell(self, cmd, *args, **opts):
        return self.command("sh", "-eu", "-c", cmd, "check", *args, **opts)

    def executable(self, name, body):
        path = self.tmp / name
        path.write_text("#!/bin/sh\nset -eu\n" + body + "\n")
        path.chmod(0o700)
        return path

    def harness_copy(self, checkout, *scripts):
        tools = checkout / "tools"
        tools.mkdir(parents=True)
        for script in (*scripts, "remote_bench_common.sh"):
            shutil.copy2(Path("tools") / script, tools)
        return tools / scripts[0]

    def test_uniform_inventory(self):
        # Cache selection only inspects mode and mtime. Keep these fixtures
        # isolated from the actual guest inventory used by test-e2e.
        builder = self.tmp / "tools/build_uniform_guests.sh"
        builder.parent.mkdir()
        shutil.copy2("tools/build_uniform_guests.sh", builder)
        (self.tmp / "tests").symlink_to(Path("tests").resolve())
        self.env.update(FORCE="0", PATH=str(self.tmp) + os.pathsep + self.env["PATH"])
        for abi in TARGETS:
            cache = self.tmp / "_build/uniform" / abi
            cache.mkdir(parents=True)
            for guest in ("p3_torture", "smoke_tcg"):
                (cache / guest).touch(mode=0o700)
        for bad in ("risv32", "arm", "*", "", "armhf armel"):
            self.command("sh", builder, bad, rc=2)
        for arg, count in (("riscv32", 1), ("ppc64", 1), ("all", len(TARGETS))):
            out = self.command("sh", builder, arg)
            self.assertEqual(out.count(b"SKIP ["), count)
            if arg != "all":
                self.assertIn(f"SKIP [{arg}]".encode(), out)
        # Real find emits a partial listing before failing on a missing path.
        self.executable("find", f'exec {shlex.quote(shutil.which("find"))} "$1" "$1/missing" -type f')
        out = self.command("sh", builder, "all", rc=1)
        self.assertNotIn(b"/p3_torture", out)
        self.assertFalse(list(self.tmp.glob("rt-uniform.*")))

    def uniform_script(self, body, rc):
        builder = Path("tools/build_uniform_guests.sh")
        setup, dispatch, _ = builder.read_text().partition("\nbuild_trixie_abi armhf")
        self.assertTrue(dispatch, "could not isolate builder functions")
        self.command("sh", "-c", setup + "\n" + body, builder, rc=rc)
        self.assertFalse(list(self.tmp.glob("rt-uniform.*")))

    def test_uniform_cid_files(self):
        self.uniform_script('test -d "$work"; kill -TERM $$', 143)
        for bad in ("rt-u-other-$$", "abcd", "g" * 64):
            self.uniform_script(f'printf %s "{bad}" > "$work/bad.cid"', 1)

    @unittest.skipUnless(os.getenv("RT_TEST_DOCKER") == "1", "requires local debian:trixie-slim")
    def test_uniform_docker_ownership(self):
        # Exercise the real Docker client and daemon without pulling or building.
        def docker(*args):
            return self.command("docker", *args).strip()

        try:
            self.uniform_script("""
for kind in unrelated armhf; do
    timeout --kill-after=30s 10s docker create --pull=never --network=none \\
        --name "rt-u-$kind-$$" --cidfile "$TMPDIR/$kind.id" debian:trixie-slim true
done
collision=0
run_container 10s "rt-u-armhf-$$" --pull=never --network=none debian:trixie-slim true || collision=$?
test "$collision" = 125
run_container 10s "rt-u-test-$$" --pull=never --network=none -d debian:trixie-slim sleep 45 > "$TMPDIR/owned.id"
test -s "$work/rt-u-test-$$.cid"
kill -TERM $$
""", 143)
            for kind in ("unrelated", "armhf", "owned"):
                cid = (self.tmp / (kind + ".id")).read_text().strip()
                self.assertRegex(cid, "^[0-9a-f]{64}$")
                actual = docker("ps", "-aq", "--no-trunc", "--filter", "id=" + cid)
                self.assertEqual(actual, b"" if kind == "owned" else cid.encode())
        finally:
            for path in self.tmp.glob("*.id"):
                cid = path.read_text().strip()
                if re.fullmatch("[0-9a-f]{64}", cid) and docker("ps", "-aq", "--filter", "id=" + cid):
                    docker("rm", "-f", cid)
                    self.assertFalse(docker("ps", "-aq", "--filter", "id=" + cid))

    def compile_probe(self, code, *flags):
        return self.command(*shlex.split(os.getenv("CC", "cc")), *FLAGS, "-O1",
                            "-Itests", *flags, "-x", "c", "-", "-lm", data=code.encode())

    def test_elfv1_descriptor(self):
        builder = Path("tools/build_uniform_guests.sh").read_text()
        self.assertNotIn("BE_MKFN", builder)
        # Compile the actual ELFv1 branch, including both calls in one scope.
        compiler = [*shlex.split(os.getenv("CC", "cc")), *FLAGS, "-fsyntax-only",
                    "-DP3_FORCE_NO_LLSC", "-D__powerpc64__", "-U_CALL_ELF",
                    "-D_CALL_ELF=1", "-Itests", "-x", "c", "-"]
        source = Path("tests/p3_torture.c").read_bytes()
        self.command(*compiler, data=source)
        declaration = re.search(rb"uintptr_t opd\[3\] = [^;]+;", source)
        self.assertIsNotNone(declaration)
        duplicate = source.replace(declaration[0], declaration[0] * 2)
        self.command(*compiler, data=duplicate, rc=1)

    def test_cross_page_store(self):
        compiler = [*shlex.split(os.getenv("CC", "cc")), *FLAGS, "-O1", "-Itests"]
        asm = self.command(*compiler, "-S", "-o", "-", "-x", "c", "-", data=b"""
#include "p3_store.h"
void probe(unsigned char *p, uint32_t x) { store_word(p, x); }
""")
        if os.uname().machine in ("arm64", "aarch64"):
            self.assertRegex(asm, rb"\bstr\s+w\d+,\s*\[x\d+\]")
            self.assertNotIn(b"strb", asm)
        elif os.uname().machine in ("x86_64", "i686"):
            self.assertRegex(asm, rb"\bmovl\s+%\w+,\s*\(%\w+\)")
        binary = self.tmp / "cross"
        self.compile_probe("""
#define main p3_main
#include "p3_torture.c"
#undef main
int main(void) {
    t_unaligned_cross_page();
    if (g_pass != 1 || g_fail || g_skip) return 1;
    /* With both pages writable the negative control must report failure. */
    size_t ps = (size_t)sysconf(_SC_PAGESIZE);
    unsigned char *p = mmap(NULL, 2 * ps, PROT_READ | PROT_WRITE,
                            MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (p == MAP_FAILED) return 2;
    int accepted = check_ro_store(p + ps - 2, 0, UINT32_MAX);
    return munmap(p, 2 * ps) || accepted || g_fail != 1;
}
""", "-o", binary)
        self.assertIn(b"RO cross-page store did not trap", self.command(binary))

    def test_unarmed_faults(self):
        binary = self.tmp / "fault"
        for source, probe in (("p3_torture.c", "t_mprotect_munmap"),
                              ("tcg/smoke_tcg.c", "t_segfault")):
            self.compile_probe(f"""
#define main guest_main
#include "{source}"
#undef main
int main(int argc, char **argv) {{
    {probe}();
    if (g_pass != 1 || g_skip || g_fail) return 1;
    if (argc > 1) return raise(atoi(argv[1]));
    unsigned char *p = mmap(NULL, 4096, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (p == MAP_FAILED) return 2;
    *(volatile unsigned char *)p = 1;
    return 3;
}}
""", "-o", binary)
            for signo in (signal.SIGBUS, signal.SIGSEGV):
                self.command(binary, str(int(signo)), rc=128 + signo)
            self.command(binary, rc=128 + (signal.SIGBUS if sys.platform == "darwin" else signal.SIGSEGV))

    def test_float_conversions(self):
        binary = self.tmp / "float"
        self.compile_probe("""
#define main guest_main
#include "tcg/smoke_tcg.c"
#undef main
int main(void) {
    t_float_convs();
    return g_pass != 1 || g_fail || g_skip;
}
""", "-o", binary, "-fsanitize=undefined,float-cast-overflow", "-fno-sanitize-recover=all")
        self.assertIn(b"PASS [tcg]: float_convs", self.command(binary))

    def test_cleanup(self):
        sentinel = self.tmp / "keep"
        sentinel.mkdir()
        (sentinel / "marker").touch()
        manifest = self.tmp / "manifest"
        self.env.update(_ydir=str(sentinel), grind_tmp=str(sentinel),
                        GRIND_LIBC_MANIFEST=str(manifest))
        for arch, action, rc in [("invalid", ":", 2), ("host", "exit 1", 1),
                                 ("host", 'kill -INT "$parent"', 130),
                                 ("host", 'kill -TERM "$parent"', 143), ("host", ":", 0)]:
            manifest.write_text(str(self.executable("signal", action)) + "\n")
            self.shell('export parent=$$; exec sh tools/run_grind.sh nightly '
                       '--arch "$1" --suite libc', arch, rc=rc)
            self.assertTrue((sentinel / "marker").is_file())
            self.assertFalse(list(self.tmp.glob("rt-grind.*")))

    def test_manifest_stdin(self):
        manifest = self.tmp / "manifest"
        self.env["GRIND_LIBC_MANIFEST"] = str(manifest)
        for suite in ("libc", "ltp"):
            if suite == "ltp":
                self.env.update(GRIND_LIBC_MANIFEST=str(self.tmp / "absent"),
                                LTP_MANIFEST=str(manifest), LTP_DIR=str(self.tmp))
            for arch in ("host", "a32rt"):
                # Exercise both launch paths using ordinary stdin-consuming host
                # commands. The two env prefixes distinguish the dual invocations.
                self.env.update(GRIND_INTERP="env ENGINE=one", GRIND_DBT="env ENGINE=two")
                for second, rc in (("true", 0), ("false", 1)):
                    manifest.write_text(f"{shutil.which('cat')}\n{shutil.which(second)}")
                    out = self.command("sh", "tools/run_grind.sh", "nightly", "--arch",
                                       arch, "--suite", suite, rc=rc)
                    self.assertEqual(out.count(b"PASS ["), 2 - rc)
                    if arch != "host":
                        self.assertIn(b"interp-vs-dbt", out)

    def test_launchers(self):
        # Print the actual argv, run a complete host workload, then force
        # different child exits. Test the same conditional context as callers.
        child = self.executable("child", """
printf '%s\\n' "$@"
_build/bench_host --smoke
case "$STATUS" in
    signal) kill -TERM $$ ;;
    timeout) exec sleep 10 ;;
    *) exit "$STATUS" ;;
esac""")
        for cmd, prefix in [('rt_run_bounded_translator "$1" a32rt dbt "$2"', b""),
                            ('rt_run_bounded_hl "$1" "$2" a32rt dbt rt', b"rt\n")]:
            for status in ("0", "1", "124", "137", "signal", "timeout"):
                self.env["STATUS"] = status
                rc = {"signal": 143, "timeout": 124}.get(status, status)
                out = self.shell(BENCH + 'rc=0; ' + cmd +
                                 ' guest --smoke || rc=$?; exit "$rc"',
                                 "1" if status == "timeout" else "5", child, rc=int(rc))
                self.assertTrue(out.startswith(prefix + b"--dbt\n--\nguest\nguest\n--smoke\n"))
                self.assertIn(b" ALL_PASS\n", out)

    def test_perl_timeouts(self):
        # Also hide ls and head so the benchmark cannot select a Nix timeout.
        (self.tmp / "perl").symlink_to(shutil.which("perl"))
        for source, runner in ((BENCH, "run_bounded"), (PAYLOADS, "run_bounded_cmd")):
            with self.subTest(runner=runner):
                cmd = source + 'PATH=$TMPDIR\n' + runner + ' "$@"'
                self.assertEqual(self.shell(cmd, "3", "/bin/sh", "-c", "echo ok"), b"ok\n")
                self.shell(cmd, "3", self.tmp / "missing", rc=127)
                self.shell(cmd, "3", "/bin/sh", "-c", "exit 17", rc=17)
                self.shell(cmd, "3", "/bin/sh", "-c", "kill -TERM $$", rc=143)
                # A surviving descendant keeps the capture pipe open and
                # prints after the deadline. Only the leader is reaped by
                # our supervisor; PID 1 may reap the descendant later.
                out = self.shell(cmd, "1", "/bin/sh", "-c", """
trap '' ALRM TERM
( /bin/sleep 6; echo survived ) &
echo "$$"
wait
""", rc=124)
                self.assertRegex(out, rb"^[1-9][0-9]*\n\Z")
                with self.assertRaises(ProcessLookupError):
                    os.kill(int(out), 0)

    def test_tier4_git(self):
        self.env = {k: v for k, v in self.env.items() if not k.startswith("GIT_")}
        self.env.update(HOME=str(self.tmp), GIT_CONFIG_NOSYSTEM="1",
                        GIT_CONFIG_GLOBAL=os.devnull)
        caller, repo = self.tmp / "caller", self.tmp / "repo"
        caller.mkdir()
        repo.mkdir()
        readme = caller / "README.md"
        readme.write_text("keep\n")
        # Mirror the caller's || list, in which sh suppresses errexit.
        probe = PAYLOADS + 'cd "$1" && catalogue_git_probe "$2" || exit 1'
        self.shell(probe, caller, self.tmp / "missing", rc=1)
        self.assertEqual(readme.read_text(), "keep\n")
        self.assertFalse((caller / ".git").exists())
        self.shell(probe, caller, repo)
        log = ("git", "-C", repo, "log", "--pretty=%s")
        self.assertEqual(self.command(*log), b"Initial commit\n")
        # No changes to commit, but the old HEAD still has the expected subject.
        self.shell(probe, caller, repo, rc=1)
        self.assertEqual(self.command(*log), b"Initial commit\n")

    def test_tier4_tool_status(self):
        probe = PAYLOADS + 'catalogue_tool_matches "$@" || exit 1'
        for marker in ("ELF", "printf", "main"):
            for output, status, expected in ((marker, 0, 0), (marker, 7, 1), ("other", 0, 1)):
                with self.subTest(marker=marker, output=output, status=status):
                    self.shell(probe, marker, "sh", "-c", 'echo "$1"; exit "$2"',
                               "producer", output, str(status), rc=expected)

    def test_benchmark_records(self):
        parse = BENCH + 'parse_and_print host native host "$(cat)" "$1"'
        smoke = self.command("_build/bench_host", "--smoke")
        for crc in (b"00008def", b"0000edd5"):
            good = re.sub(b"crc=0x[0-9a-f]+", b"crc=0x" + crc, smoke, count=1)
            self.assertTrue(self.shell(parse, "smoke", data=good).endswith(b"\tALL_PASS\n"))
        for extra in (b"BENCH\tcoremark us=1 ops_sec=1 crc=0xBAD PASS",
                      b"BENCH\ttotal_us=1 ALL_PASS", smoke.splitlines()[0]):
            self.assertTrue(self.shell(parse, "smoke", data=extra + b"\n" + smoke,
                                       rc=1).endswith(b"\tFAIL\n"))
        self.shell(parse, "full", data=smoke, rc=1)

    def test_benchmark_worktree_paths(self):
        # Exercise the path mapper without requiring a Docker daemon.
        source = Path("tools/bench_harness.sh").read_text()
        mapper = re.search(r"(?ms)^bench_container_path\(\) \{.*?^\}", source)[0]
        projects = self.tmp / "projects [local]"
        standard = projects / "rt-series/_build/bench/bench-sparc32-smoke"
        lane = projects / "rt-series lane/_build/bench/bench-sparc32-smoke"
        for guest in (standard, lane):
            guest.parent.mkdir(parents=True)
            shutil.copy2("_build/bench_host", guest)
            if guest == lane:
                shutil.copyfile(shutil.which("false"), standard)
            path = self.command("bash", "-eu", "-c", mapper +
                                '\nPROJECTS_DIR=$1; bench_container_path "$2"',
                                "check", projects, guest).decode().rstrip("\n")
            self.assertEqual(path, "/p/" + str(guest.relative_to(projects)))
            selected = projects / Path(path).relative_to("/p")
            self.assertIn(b" ALL_PASS\n", self.command(selected, "--smoke"))

    def test_linux_engine_prefix(self):
        # Exercise the Linux argv assembly in the same || context as run_matrix.
        # Stop before Docker so these failure paths run in standalone checkouts.
        source = Path("tools/bench_harness.sh").read_text()
        start = source.index('            local c_lrt ')
        end = source.index('            local out=', start)
        mapper = re.search(r"(?ms)^bench_container_path\(\) \{.*?^\}", source)[0]
        probe = BENCH + mapper + '''
PROJECTS_DIR=/work lrt=/work/rt guest_bin=/work/guest guest_flag=--smoke
repo=$1 ENGINE=$2 arch=${1%rt}
case "$3" in
    fail) rt_format_cmd_prefix() { return 2; } ;;
    partial) rt_format_cmd_prefix() { printf ' --engine'; return 7; } ;;
    empty) rt_format_cmd_prefix() { printf ' '; } ;;
    read-error) read() { builtin read "$@"; return 1; } ;;
esac
assemble() {
''' + source[start:end] + '''
    printf '%s\\n' "${rt_cmd[@]}"
}
assemble || exit $?
'''
        for repo, flags in (("i686rt", "--engine\n"), ("ppc32rt", "")):
            for mode in ("dbt", "interp"):
                result = self.command("bash", "-eu", "-c", probe, "check", repo, mode, "ok")
                prefix = flags + mode if flags else "--" + mode
                self.assertEqual(result, f"/p/rt\n{prefix}\n--\n/p/guest\n--smoke\n".encode())
        for fault in ("fail", "partial", "empty", "read-error"):
            with self.subTest(fault=fault):
                result = self.command("bash", "-eu", "-c", probe, "check",
                                      "i686rt", "interp", fault, rc=1)
                self.assertEqual(result, b"")

    @unittest.skipUnless(os.getenv("RT_TEST_DOCKER") == "1", "requires local Linux guests")
    def test_benchmark_linux_worktree(self):
        for name in ("rt-series", "rt-series lane"):
            root = self.tmp / name
            harness = self.harness_copy(root, "bench_harness.sh")
            for binary in ("rt-linux/i686rt", "bench/bench-i686"):
                dest = root / "_build" / binary
                dest.parent.mkdir(parents=True)
                shutil.copy2(Path("_build") / binary, dest)
            out = self.command("bash", harness, "smoke", "--target", "linux", "--arch", "i686")
            self.assertIn(b"PASS [linux/i686/dbt]", out)
            if name == "rt-series":
                # A stale lookup in the next run would execute TCG.
                shutil.copy2("_build/uniform/i686/smoke_tcg", root / "_build/bench/bench-i686")

    def test_native_contract(self):
        def check(script):
            return contract("local", "/bin/sh", [b"G02-I686 OK"], "-c", script)

        ok = "echo G02-I686 OK"
        self.assertEqual(check(ok), "exit=0")
        for script in (ok + "; echo FAIL >&2", ok + "; echo FAIL", ok + " >&2",
                       ok + "; echo unexpected >&2", "echo missing", ok + "; exit 17"):
            with self.subTest(script=script), self.assertRaises(ValueError):
                check(script)

    def test_ppc_native_transcripts(self):
        for program in ("check_p32_darwin_g02", "check_p32_darwin_tlsvm"):
            subtests = NATIVE_SUBTESTS["ppc32rt", program]
            self.assertEqual(len(set(subtests)), 8)
            marker = f"{program}: ALL OK".encode()

            def check(lines):
                check_native_stdout("ppc32rt", program, [marker], b"\n".join(lines) + b"\n")

            check([*reversed(subtests), marker])
            for case, lines in (("summary only", [marker]),
                                ("duplicate replaces first", [subtests[1], *subtests[1:], marker]),
                                ("extra subtest", [*subtests, subtests[0], marker]),
                                ("extra summary", [*subtests, marker, marker]),
                                ("missing summary", subtests)):
                with self.subTest(program=program, case=case), self.assertRaises(ValueError):
                    check(lines)

    def test_benchmark_mode_and_crcs(self):
        check = BENCH + 'rt_validate_bench_output "$(cat)" "$1"'
        for mode, other, legacy in (("smoke", "full", b"0000edd5"),
                                    ("full", "smoke", b"000041dd")):
            out = self.command("_build/bench_host", "--" + mode)
            self.shell(check, mode, data=out)
            self.shell(check, "--" + mode, data=re.sub(b"crc=0x[0-9a-f]+",
                                                      b"crc=0x" + legacy, out, count=1))
            self.shell(check, other, data=out, rc=1)
            for crc in re.findall(b"crc=0x[0-9a-f]+", out):
                self.shell(check, mode, data=out.replace(crc, b"crc=0xdeadbeef"), rc=1)
            self.shell(check, mode, data=out + out, rc=1)

    def test_arm_elf(self):
        path = self.tmp / "elf"
        for abi, flags, opposite in (("armhf", 0x400, "armel"), ("armel", 0x200, "armhf")):
            # ELF32 header, one PT_LOAD, and ARM Linux exit(0).
            code = struct.pack("<III", 0xe3a00000, 0xe3a07001, 0xef000000)
            header = struct.pack("<16sHHIIIIIHHHHHH", b"\x7fELF\x01\x01\x01", 2, 40, 1,
                                 0x10054, 52, 0, 0x05000000 | flags, 52, 32, 1, 0, 0, 0)
            size = 52 + 32 + len(code)
            load = struct.pack("<8I", 1, 0, 0x10000, 0x10000, size, size, 5, 4096)
            image = header + load + code
            for kind in (2, 3):  # ET_EXEC, ET_DYN
                path.write_bytes(image[:16] + struct.pack("<H", kind) + image[18:])
                check_arm_elf(path, abi)
            with self.assertRaises(ValueError):
                check_arm_elf(path, opposite)
            for index, value in ((0, 0), (4, 2), (5, 2), (16, 1), (18, 3), (37, 0), (37, 6),
                                 (39, 0), (39, 4), (39, 6), (28, 0), (42, 0), (44, 0),
                                 (44, 2), (52, 4), (56, 1), (68, 0), (72, size - 1)):
                bad = bytearray(image)
                bad[index] = value
                path.write_bytes(bad)
                with self.subTest(abi=abi, index=index, value=value), self.assertRaises(ValueError):
                    check_arm_elf(path, abi)
            for length in (51, 52, 83, size - 1):
                path.write_bytes(image[:length])
                with self.subTest(abi=abi, length=length), self.assertRaises(ValueError):
                    check_arm_elf(path, abi)

    def test_testfloat_counts_and_preservation(self):
        cmd = SUITES + '''
_generated=2 _op=f32_add _rm=near_even
finish_testfloat_results "$1" "$2"''' + CHECK_COUNTS
        success = "In 2 tests, no errors found in f32_add, rounding near_even.\n"
        rows = "00000000 00000000 00000000 00\n" * 2
        for engine in ("interp", "dbt"):
            result = self.tmp / engine
            report = self.tmp / (engine + ".report")
            saved = self.tmp / (engine + ".verified")
            (self.tmp / (engine + ".runner.log")).write_text(success)
            for output, record in ((rows[:len(rows)//2], success), (rows, ""),
                                   (rows, success.replace("2 tests", "0 tests")),
                                   (rows, success.replace("2 tests", "1 tests")),
                                   (rows, success.replace("add", "mul")),
                                   (rows, success + success), (rows, success[:-2])):
                result.write_text(output)
                report.write_text(record)
                self.shell(cmd, engine, result, rc=1)
                self.assertFalse(saved.exists())
            report.write_text(success)
            saved.mkdir()
            self.shell(cmd, engine, result, rc=1)
            shutil.rmtree(saved)
            result.write_text(rows)
            self.shell(cmd, engine, result)
            self.assertEqual(saved.read_text(), rows)

    def test_stress_reports(self):
        cmd = SUITES + 'check_stress_reports cpu "$@"' + CHECK_COUNTS
        reports = [self.tmp / name for name in ("interp.yaml", "dbt.yaml")]
        for i, report in enumerate(reports):
            report.write_text(f"bogo-ops: {i+2}\nfailed: 0\n")
        self.assertIn(b"bogo_ops=2,3", self.shell(cmd, *reports))
        reports[0].write_text("metrics:\n  - bogo_ops: 002 # count\n    failed: 00\n"
                              "    bogo-ops: 2\n    # errors: 1\n    not-failed: 1\n")
        self.assertIn(b"bogo_ops=2,3", self.shell(cmd, *reports))
        for report in reports:
            good = report.read_text()
            for bad in (None, "", "bogo_ops: 0", good + "failed: 1",
                        good + "verify_fail: 2", good + "errors: 1",
                        "# bogo-ops: 5\nbogo-ops: 0", "  # bogo_ops: 5",
                        "not-bogo-ops: 9", "note: bogo-ops: 5", "bogo_ops: bad 5",
                        "bogo_ops: 0 # 8", "bogo_ops: 4 5", "bogo-ops: 5.0",
                        good + "failed: 01", good + "  - verify-failed: 0001",
                        good + "VERIFY FAIL: 001", good + "errors: 01",
                        good + "failed: -1", good + "error: bad", good + "errors: 0 1",
                        good + "bogo-ops: 0", good + "bogo_ops: 6",
                        "bogo-ops: 9007199254740992\nbogo_ops: 9007199254740993"):
                if bad is None:
                    report.unlink()
                else:
                    report.write_text(bad)
                self.shell(cmd, *reports, rc=1)
            report.write_text(good)

    def test_gcc_differential_wrappers(self):
        runner = self.harness_copy(self.tmp, "run_grind.sh", "grind_suites.sh")
        trace = self.tmp / "trace"
        self.env.update(GCC_TORTURE_DIR=str(self.tmp), GRIND_CC=os.getenv("CC", "cc"),
                        TRACE=str(trace))
        # A native C probe records every actual invocation of the same binary.
        (self.tmp / "probe.c").write_text("""
#include <stdio.h>
#include <stdlib.h>
int main(void) {
    FILE *f = fopen(getenv("TRACE"), "a");
    if (!f || fprintf(f, "%s\\n", getenv("ROLE")) < 0 || fclose(f)) return 1;
    return puts("done") < 0;
}
""")
        i, d, q = ("env ROLE=" + role for role in ("interp", "dbt", "oracle"))
        for interp, dbt, oracle, allow, expected in (
                (i, d, q, "0", ["oracle", "interp", "dbt"]),
                (i, d, "", "1", ["interp", "dbt"]),
                (i, i, i, "0", []), (i, i, q, "0", []), (i, i, "", "1", []),
                (i, d, i, "0", []), (i, d, d, "1", []),
                (i, " env  ROLE=interp ", "", "1", []),
                (i, d, shutil.which("env") + " ROLE=dbt", "0", [])):
            with self.subTest(interp=interp, dbt=dbt, oracle=oracle):
                trace.write_text("")
                self.env.update(GRIND_INTERP=interp, GRIND_DBT=dbt, GRIND_QEMU=oracle,
                                GRIND_ALLOW_NO_ORACLE=allow)
                out = self.command("sh", runner, "nightly", "--arch", "i686rt",
                                   "--suite", "gcc-torture", rc=0 if expected else 1)
                self.assertEqual(trace.read_text().splitlines(), expected * 2)
                self.assertIn(b"pass=2 fail=0" if expected else b"pass=0 fail=1", out)

    def test_lmbench_latency_output(self):
        runner = self.harness_copy(self.tmp, "run_grind.sh", "grind_suites.sh")
        self.env["LMBENCH_DIR"] = str(self.tmp)
        (self.tmp / "bin").mkdir()
        # Time real calls and emit the measurement on stderr like lmbench.
        self.compile_probe("""
#include <stdio.h>
#include <time.h>
#include <unistd.h>
int main(void) {
    clock_t start = clock();
    for (int i = 0; i < 10000; i++) (void)getpid();
    return fprintf(stderr, "%ld ticks\\n", (long)(clock() - start)) < 0;
}
""", "-o", self.tmp / "bin/lat_syscall")
        silent = str(self.executable("silent", 'exec "$@" >/dev/null 2>&1'))
        for interp, dbt, rc in (("env ROLE=i", "env ROLE=d", 0),
                                (silent, "env ROLE=d", 1), ("env ROLE=i", silent, 1)):
            self.env.update(GRIND_INTERP=interp, GRIND_DBT=dbt)
            out = self.command("sh", runner, "nightly", "--arch", "i686rt",
                               "--suite", "lmbench", rc=rc)
            self.assertIn(b"pass=0 fail=1" if rc else b"pass=1 fail=0", out)

    def test_s390x_parity_abi(self):
        source = Path("tools/run_catalogue.sh").read_text()
        check = source[source.index("required_repo_abis()"):source.index("\n# check_uniform_guests:")]
        check += '\ncheck_parity_categories "$1" s390xrt qualify'
        log = self.tmp / "parity.log"
        categories = "p3-torture tcg-smoke dyn-pie t1-busybox t2-core t3-system t4-compiler"
        for abi, rc in (("s390x", 0), ("s390x-linux-gnu", 0), ("s390x-linux-musl", 0),
                        ("s390x-invalid", 1), ("s390xjunk", 1), ("s390x-linux-gnu-extra", 1)):
            with self.subTest(abi=abi):
                log.write_text("".join(
                    f"PARITY_ROW\ts390xrt\t{abi}\tlinux\t{cat}\t{engine}\tPASS\n"
                    for cat in categories.split() for engine in ("interp", "dbt")))
                out = self.shell("exec 2>&1\n" + check, log, rc=rc)
                if rc:
                    self.assertIn(b"s390x/interp/p3-torture", out)
                    self.assertIn(b"s390x/dbt/t4-compiler", out)

    def test_frozen_wire_mutations(self):
        header = Path("include/a32host.h").read_text()
        source = Path("tests/check_abi_invariants.c").read_text()
        compiler = [*shlex.split(os.getenv("CC", "cc")), *FLAGS, "-fsyntax-only", "-x", "c", "-"]

        def compile_header(text, rc):
            unit = source.replace('#include "a32host.h"', text)
            self.command(*compiler, data=unit.encode(), rc=rc)

        compile_header(header, 0)
        for old, new in [("0xc0186102UL", "0xc01861ffUL"), ("0x40106103UL", "0x401061ffUL"),
                         ("0x40406104UL", "0x404061ffUL"), ("int32_t  fd;", "uint32_t fd;"),
                         ("int64_t  result;", "uint64_t result;"), ("_reserved[28]", "_reserved[32]"),
                         ("aligned(16)", "aligned(8)")]:
            changed = re.sub(r"(?m)^(?! \*).*?" + re.escape(old),
                             lambda m: m[0].replace(old, new), header, count=1)
            self.assertNotEqual(changed, header)
            compile_header(changed, 1)
        for match in re.finditer("int32_t  exit_status;", header):
            compile_header(header[:match.start()] + "u" + header[match.start():], 1)
        for a, b in (("trap_vector", "trap_cookie"), ("fault_kind", "fault_is_prot")):
            compile_header(header.replace(a, "swap", 1).replace(b, a, 1).replace("swap", b, 1), 1)

    def test_success_stderr(self):
        paths = {}
        for mode in ("interp", "dbt", "qemu"):
            prefix = self.tmp / mode
            paths[mode] = (prefix, 2)
            prefix.with_suffix(".out").write_bytes(b"PASS\n")
            for stage in (0, 1):
                prefix.with_suffix(f".{stage}.rc").write_bytes(b"0\n")
                prefix.with_suffix(f".{stage}.err").write_bytes(b"")
        compare(paths, b"PASS\n")
        for stage in (0, 1):
            err = self.tmp / f"dbt.{stage}.err"
            for text in (b"FAIL: guest thread mismatch\n", b"note: mismatch\n", b"hl: error\n"):
                err.write_bytes(text)
                with self.assertRaises(ValueError):
                    compare(paths, b"PASS\n")
            err.write_bytes(b"")
        for case, line in P3_PROBE.items():
            for mode in ("interp", "dbt"):
                (self.tmp / f"{mode}.0.err").write_bytes(line)
            compare(paths, b"PASS\n", case)
            with self.assertRaises(ValueError):
                compare(paths, b"PASS\n")
            (self.tmp / "dbt.0.err").write_bytes(b"")
            with self.assertRaises(ValueError):
                compare(paths, b"PASS\n", case)

    def test_parity_noise(self):
        src, dest = self.tmp / "input", self.tmp / "output"
        errors = b"note: thread mismatch\nhl: failed\nhl: binder: unexpected BC_REPLY\n"
        src.write_bytes(b'hl: binder: addService "service" -> handle 42\n' + errors)
        self.shell('. tools/parity_contract.sh; parity_norm_stderr "$1" "$2"', src, dest)
        self.assertEqual(dest.read_bytes(), errors)

    def test_luajit_strict(self):
        cmd = """. tools/catalogue_payloads.sh
pass=1 skip=0 expected_skip=0 CATALOGUE_ALLOW_SKIP=0
catalogue_luajit_result "$@"
catalogue_payload_summary"""
        self.env["CATALOGUE_ARCH"] = "loongarch64"
        self.assertIn(b"pass=2 skip=0 expected_skip=0 ALL_OK",
                      self.shell(cmd, "LUAJIT_OK:675631440:3"))
        for args in ((), ("LUAJIT_OK:675631440:interp",), ("LUAJIT_OK:675631440:0",),
                     ("LUAJIT_OK:1:5",), ("",)):
            self.shell(cmd, *args, rc=1)
        for arch in ("sparc32", "sparc64"):
            self.env["CATALOGUE_ARCH"] = arch
            for args in ((), ("LUAJIT_OK:675631440:interp",)):
                self.assertIn(b"skip=0 expected_skip=1 ALL_OK", self.shell(cmd, *args))


if __name__ == "__main__":
    unittest.main()
