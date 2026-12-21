PYTHON ?= python3
JOBS ?= 3
CORE ?= exact
A_BITS ?= 8
B_BITS ?= 4
ROWS ?= 16
TOP ?= matrix_processor
CONFIG = --a-bits $(A_BITS) --b-bits $(B_BITS) --rows $(ROWS)

.PHONY: test doctor model compile sim demo profile golden synth fpga compare compare-fast uvm
test doctor model compile sim demo profile golden:
	$(PYTHON) run.py $@ --core $(CORE) $(CONFIG)
synth fpga:
	$(PYTHON) run.py $@ --top $(TOP) --core $(CORE) $(CONFIG)
compare:
	$(PYTHON) bench/compare.py $(CONFIG) --jobs $(JOBS)
compare-fast:
	$(PYTHON) bench/compare.py $(CONFIG) --jobs $(JOBS) --sim-only
uvm:
	bash tb/uvm/run.sh $(CORE) $(A_BITS) $(B_BITS) $(ROWS)

GOLDEN_RUNS = golden-exact golden-direct golden-standard
.PHONY: golden-all $(GOLDEN_RUNS)
golden-all: $(GOLDEN_RUNS)
$(GOLDEN_RUNS):
	$(PYTHON) run.py golden --core $(@:golden-%=%) $(CONFIG)
