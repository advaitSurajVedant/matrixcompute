PYTHON ?= python3
CORE ?= exact
A_BITS ?= 8
B_BITS ?= 4
ROWS ?= 16
TOP ?= matrix_processor
CONFIG = --a-bits $(A_BITS) --b-bits $(B_BITS) --rows $(ROWS)

.PHONY: test doctor model compile sim synth fpga compare uvm
test doctor model compile sim:
	$(PYTHON) run.py $@ --core $(CORE) $(CONFIG)
synth fpga:
	$(PYTHON) run.py $@ --top $(TOP) --core $(CORE) $(CONFIG)
compare:
	$(PYTHON) bench/compare.py $(CONFIG)
uvm:
	bash tb/uvm/run.sh $(CORE) $(A_BITS) $(B_BITS) $(ROWS)
