PYTHON ?= python3
P ?= 4
TOP ?= log8_tile

.PHONY: test doctor model compile sim synth fpga
test doctor model compile sim:
	$(PYTHON) run.py $@
synth fpga:
	$(PYTHON) run.py $@ --top $(TOP) --p $(P)
