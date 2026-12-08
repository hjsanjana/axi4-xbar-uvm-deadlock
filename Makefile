# -----------------------------------------------------------------------------
# AXI4 2x2 crossbar: UVM + SVA verification with deadlock detection
#
#   make sim                          build the testbench (Verilator 5.x + UVM)
#   make run TEST=axi_ooo_test SEED=3
#   make regress                      every test x SEEDS seeds
#   make deadlock-demo                W_DEADLOCK_SAFE=0 build: the SVA must
#                                     catch the write deadlock
#   make sva-selftest                 checker unit test (legal + illegal traffic)
#   make bugs                         mutation testing (injected RTL bugs)
#   make lint
# -----------------------------------------------------------------------------
SHELL     := /bin/bash
SRC       ?= $(PWD)
BUILD     ?= build
VERILATOR ?= verilator
JOBS      ?= 2
UVM_HOME  ?= $(SRC)/third_party/uvm
TEST      ?= axi_random_test
SEED      ?= 1
SEEDS     ?= 3

RTL_SRCS = $(SRC)/rtl/axi_pkg.sv $(SRC)/rtl/axi_err_slave.sv $(SRC)/rtl/axi_xbar.sv \
           $(SRC)/rtl/axi_mem_slave.sv $(SRC)/rtl/axi_subsys.sv
DV_SRCS  = $(SRC)/dv/tb/axi_if.sv $(SRC)/dv/sva/axi_chk.sv $(SRC)/dv/tb/tb_top.sv
DV_HDRS  = $(wildcard $(SRC)/dv/env/*.svh $(SRC)/dv/tests/*.svh)
SIM      = $(BUILD)/obj/Vtb_top
SIM_UNSAFE = $(BUILD)/obj_unsafe/Vtb_top

VFLAGS := --binary --timing -j $(JOBS) --top-module tb_top \
          --assert --coverage-user -O2 --timescale 1ns/1ps \
          -Wno-fatal -Wno-lint -Wno-style -Wno-SYMRSVDWORD -Wno-CONSTRAINTIGN \
          +define+UVM_NO_DPI +define+UVM_REPORT_DISABLE_FILE_LINE \
          +incdir+$(UVM_HOME)/src +incdir+$(SRC)/dv/env +incdir+$(SRC)/dv/tests

.PHONY: all sim sim-unsafe run regress deadlock-demo sva-selftest lint bugs uvm clean
all: sim

uvm:
	@./scripts/fetch_uvm.sh $(UVM_HOME)

sim: $(SIM)
sim-unsafe: $(SIM_UNSAFE)

$(SIM): $(RTL_SRCS) $(DV_SRCS) $(DV_HDRS) | uvm
	@mkdir -p $(BUILD)
	$(VERILATOR) $(VFLAGS) -Mdir $(BUILD)/obj $(UVM_HOME)/src/uvm_pkg.sv $(RTL_SRCS) $(DV_SRCS) -o Vtb_top \
	  > $(BUILD)/build.log 2>&1 || (grep -m 30 -E "%Error|error:" $(BUILD)/build.log; exit 1)
	@echo "built $(SIM)"

$(SIM_UNSAFE): $(RTL_SRCS) $(DV_SRCS) $(DV_HDRS) | uvm
	@mkdir -p $(BUILD)
	$(VERILATOR) $(VFLAGS) +define+XBAR_UNSAFE -Mdir $(BUILD)/obj_unsafe $(UVM_HOME)/src/uvm_pkg.sv \
	  $(RTL_SRCS) $(DV_SRCS) -o Vtb_top \
	  > $(BUILD)/build_unsafe.log 2>&1 || (grep -m 30 -E "%Error|error:" $(BUILD)/build_unsafe.log; exit 1)
	@echo "built $(SIM_UNSAFE)"

run: sim
	@mkdir -p $(BUILD)/runs
	$(SIM) +UVM_TESTNAME=$(TEST) +verilator+seed+$(SEED) | tee $(BUILD)/runs/$(TEST)_$(SEED).log
	@grep -q "TEST PASSED" $(BUILD)/runs/$(TEST)_$(SEED).log

regress: sim
	@JOBS=$(JOBS) ./scripts/regress.sh $(SIM) $(BUILD)/regress $(SEEDS)

deadlock-demo: sim sim-unsafe
	@./scripts/deadlock_demo.sh $(SIM) $(SIM_UNSAFE) $(BUILD)/deadlock

sva-selftest:
	@./scripts/sva_selftest.sh $(SRC) $(BUILD)/selftest

lint:
	$(VERILATOR) --lint-only -Wall -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM \
	  -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC --top-module axi_subsys $(RTL_SRCS)

bugs:
	python3 scripts/mutation_test.py

clean:
	rm -rf $(BUILD)
