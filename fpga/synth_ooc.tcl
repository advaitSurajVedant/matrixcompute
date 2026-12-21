# Vivado batch synthesis of a standalone block for AWS F2 resource studies.
# Usage: vivado -mode batch -source fpga/synth_ooc.tcl -tclargs 4 4.0
set root [file normalize [file join [file dirname [info script]] ..]]
set p 4
set ns 4.0
set part xcvu47p-fsvh2892-2-e
if {$argc >= 1} {set p [lindex $argv 0]}
if {$argc >= 2} {set ns [lindex $argv 1]}
if {$argc >= 3} {set part [lindex $argv 2]}
if {![string is integer -strict $p] || $p < 1} {error "Expected a positive tile side"}
if {![string is double -strict $ns] || $ns <= 0} {error "Expected a positive clock period in ns"}
set out [file join $root build vivado_p${p}]
file mkdir $out
read_verilog -sv [file join $root rtl legacy log8_product.sv]
read_verilog -sv [file join $root rtl legacy log8_tile.sv]
set xdc [file join $out tile_clock.xdc]
set fp [open $xdc w]
puts $fp [format {create_clock -name clk -period %s [get_ports clk]} $ns]
close $fp
read_xdc $xdc
synth_design -mode out_of_context -top log8_tile -part $part -generic P=$p
write_checkpoint -force [file join $out tile.dcp]
report_utilization -hierarchical -file [file join $out utilization.rpt]
report_timing_summary -file [file join $out timing_post_synth.rpt]
puts "Reports in $out. Timing is estimated before placement and routing."
