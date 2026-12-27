# rt-series Makefile
#
# Copyright 2026 Moritz Angermann <moritz@zw3rk.com>, zw3rk pte. ltd.
# SPDX-License-Identifier: Apache-2.0

.DEFAULT_GOAL := help

CC      ?= cc
CFLAGS  ?= -std=c11 -Wall -Wextra -Werror -Werror=vla -pedantic
BUILD   := _build
I686RT_DIR ?= ../i686rt

REQUIRED_DOCS := \
	README.md \
	AGENTS.md \
	CLAUDE.md \
	LICENSE \
	include/a32host.h \
	docs/ARCHITECTURE.md \
	docs/DEFECTS.md \
	docs/FEATURE-MATRIX.md \
	docs/HOST-CONTRACT.md \
	docs/PERF.md \
	docs/SOFTWARE-CATALOGUE.md \
	docs/CONVERGENCE-AUDIT-PROCESS.md \
	docs/bench/results-darwin5-full.tsv \
	docs/archive/plans/SPEC.md \
	docs/archive/plans/PLAN.md \
	docs/archive/plans/UNIFICATION-PLAN.md \
	docs/archive/plans/PERF-PLAN.md \
	docs/archive/plans/PERF-PLAN-P13.md \
	docs/archive/defects/rounds-01-12.md \
	docs/archive/defects/rounds-13-18.md \
	docs/archive/defects/round-19-a32rt-ios.md \
	docs/archive/defects/round-20-a32rt-perf.md \
	docs/archive/defects/round-21-expansion.md \
	docs/archive/defects/round-22-parity-t14.md \
	docs/plans/README.md \
	docs/plans/darwin-personality-boundary.md \
	docs/plans/os2-haiku-personality-boundary.md \
	lode/README.md \
	lode/ISA-TRAP-AND-ABI-MATRIX.md \
	lode/STATE-OF-PLAY-2026-10-23.md \
	tests/check_abi_invariants.c \
	tests/bench_sys.h \
	tests/bench_suite.c \
	tools/bench_harness.sh \
	tools/remote_bench_common.sh \
	tools/run_catalogue.sh \
	tools/run_grind.sh \
	tools/grind_suites.sh

SIBLING_REPOS := \
	../a32rt \
	../i686rt \
	../rvrt \
	../mips32rt \
	../ppc32rt \
	../sparc32rt \
	../loongarch64rt \
	../ppc64rt \
	../mips64rt \
	../sparc64rt \
	../s390xrt \
	../hyper-linux

.PHONY: help all build test check check-headers check-abi-invariants check-bench-host check-docs check-siblings status bench-build bench-smoke bench-run catalogue-smoke catalogue-qualify catalogue-grind-nightly catalogue-grind-weekly check-catalogue check-p3-torture check-tcg-smoke clean

##@ General

help: ## Display this help message
	@awk 'BEGIN {FS = ":.*##"; printf "\nUsage:\n  make \033[36m<target>\033[0m\n"} \
		/^[a-zA-Z0-9_-]+:.*?##/ { printf "  \033[36m%-20s\033[0m %s\n", $$1, $$2 } \
		/^##@/ { printf "\n\033[1m%s\033[0m\n", substr($$0, 5) } ' $(MAKEFILE_LIST)

all: check ## Run default umbrella verification checks

build: check-headers check-abi-invariants ## Validate shared C11 headers and frozen ABI layout invariants

##@ Verification

test: check ## Alias for check

.PHONY: test-e2e
test-e2e: ## Run POSIX, dynamic ELF, G02 and interpreter/DBT/QEMU checks across 16 ABIs
	@CC="$(CC)" timeout --kill-after=15s 360s python3 -B tests/e2e/run.py

check: check-line-limits check-headers check-abi-invariants check-harness check-docs ## Validate umbrella headers, frozen ABI struct layouts, host benchmark smoke, and documentation presence
	@echo "rt-series: umbrella header, ABI-layout, bench-smoke, and document presence checks passed."

.PHONY: check-line-limits check-i686-header check-harness

check-harness: check-bench-host ## Exercise harness success and failure paths
	@CC="$(CC)" timeout --kill-after=30s 120s python3 -B tests/test_harness_regressions.py

check-line-limits: ## Enforce 900 lines per C, header, assembly or shell file
	@find include tests tools -type f \( -name '*.c' -o -name '*.h' -o -name '*.S' -o -name '*.sh' \) \
		-exec awk 'FNR == 901 {print "OVER LIMIT: " FILENAME; failed = 1} END {exit failed}' {} +
	@echo "CHECK-LINE-LIMITS OK"

check-i686-header: ## Compare the vendored G02-x86 header with the sibling checkout
	cmp include/a32host.h "$(I686RT_DIR)/include/a32host.h"
	@echo "CHECK-I686-HEADER OK"

# Keep standalone source archives usable. A present sibling must agree.
ifneq ($(wildcard $(I686RT_DIR)/Makefile),)
check: check-i686-header
endif

check-headers: ## Compile-check shared C11 headers under strict Curated C11 flags
	@mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -Iinclude -fsyntax-only include/a32host.h
	@touch $(BUILD)/headers.ok
	@echo "CHECK-HEADERS OK"

check-abi-invariants: ## Build and run compile-time/runtime frozen ABI layout & HWCAP assertions
	@mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -Iinclude -o $(BUILD)/check_abi_invariants tests/check_abi_invariants.c
	$(BUILD)/check_abi_invariants

check-bench-host: ## Build and smoke-test unified 5-workload benchmark suite on host CC
	@mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -O2 -o $(BUILD)/bench_host tests/bench_suite.c
	$(BUILD)/bench_host --smoke
	@echo "CHECK-BENCH-HOST OK"

check-docs: ## Verify all required specifications, lane cards, and lode records exist and are non-empty
	@for f in $(REQUIRED_DOCS); do \
		if [ ! -s "$$f" ]; then \
			echo "MISSING OR EMPTY: $$f" >&2; \
			exit 1; \
		fi; \
	done
	@echo "CHECK-DOCS OK ($(words $(REQUIRED_DOCS)) files verified)"

check-siblings: ## Inspect git status and HEAD across existing sibling repositories
	@for d in $(SIBLING_REPOS); do \
		if [ -d "$$d/.git" ] || [ -f "$$d/.git" ]; then \
			printf "=== %-16s (%s) ===\n" "$$d" "$$(git -C "$$d" rev-parse --short HEAD 2>/dev/null)"; \
			git -C "$$d" status -sb 2>/dev/null | head -n 20; \
		else \
			printf "=== %-16s (missing) ===\n" "$$d"; \
		fi; \
	done

status: check-siblings ## Alias for check-siblings

##@ Benchmarks & Software Catalogue

bench-build: ## Cross-compile unified guest benchmark ELFs into _build/bench/ (any host load)
	./tools/bench_harness.sh build

bench-smoke: ## Fast deterministic --smoke verification across available targets (<1s/run)
	./tools/bench_harness.sh smoke

bench-run: ## Full 5-trial timed benchmark campaign (requires calm host, BENCH_MAX_LOAD<=2.5)
	./tools/bench_harness.sh run

catalogue-smoke: ## Run Tier S host-side parity smoke across <arch>rt repos (per-repo 240s)
	./tools/run_catalogue.sh smoke

catalogue-qualify: ## Run Tier M merge/phase-gate qualification (per-repo 600s + P3/tcg fixtures)
	./tools/run_catalogue.sh qualify

catalogue-grind-nightly: ## Run Tier N nightly grind (stress-ng, torture, testfloat, builtins, libc/LTP, lmbench)
	./tools/run_catalogue.sh grind-nightly

catalogue-grind-weekly: ## Run Tier W weekly soak (Tier N + Csmith/Yarpgen + upstream make check)
	./tools/run_catalogue.sh grind-weekly

check-catalogue: ## Syntax-check catalogue runners, verify wrappers, line limits, and uniform guests
	sh -n tools/run_catalogue.sh
	sh -n tools/catalogue_payloads.sh
	sh -n tools/run_grind.sh
	sh -n tools/grind_suites.sh
	sh -n tools/build_uniform_guests.sh
	sh -n tools/parity_contract.sh
	sh -n tools/remote_bench_common.sh
	sh -n tools/remote_bench.sh
	sh -n tools/remote_linux_inner.sh
	bash -n tools/bench_harness.sh
	@for f in include/*.h tests/*.c tests/*.h tests/tcg/*.c tools/*.sh; do \
		lines=$$(wc -l < "$$f" | tr -d ' '); \
		if [ "$$lines" -gt 900 ]; then \
			echo "FAIL: $$f exceeds 900 lines ($$lines)" >&2; \
			exit 1; \
		fi; \
	done
	test -x tests/catalogue/run_catalogue.sh
	test -x tools/build_uniform_guests.sh
	for abi in armhf armel i686 mipsel mips ppc32 sparc32 riscv64 riscv32 loongarch64 ppc64le ppc64 mips64el mips64eb sparc64 s390x; do \
		test -x _build/uniform/$$abi/p3_torture || { echo "MISSING _build/uniform/$$abi/p3_torture (run tools/build_uniform_guests.sh)" >&2; exit 1; }; \
		test -x _build/uniform/$$abi/smoke_tcg || { echo "MISSING _build/uniform/$$abi/smoke_tcg (run tools/build_uniform_guests.sh)" >&2; exit 1; }; \
	done
	python3 -B tests/e2e/fixtures.py
	@echo "CHECK-CATALOGUE OK (32 uniform guests present)"

check-p3-torture: ## Build and run the P3 signal/VM/atomic torture suite on the host
	@mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -O1 -pthread -o $(BUILD)/p3_torture tests/p3_torture.c -lm
	$(BUILD)/p3_torture

check-tcg-smoke: ## Build and run the curated tests/tcg multiarch smoke on the host
	@mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -O1 -pthread -o $(BUILD)/smoke_tcg tests/tcg/smoke_tcg.c -lm
	$(BUILD)/smoke_tcg 4096
	$(BUILD)/smoke_tcg 8192

##@ Cleanup

clean: ## Remove build artifacts
	rm -rf $(BUILD)
