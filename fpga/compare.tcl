# Vivado out-of-context comparison for the F2 device, one core per invocation.
set cores [dict create exact 0 direct 1 standard 2]
lassign $argv core rows period
if {![dict exists $cores $core] || $rows ni {1 2 4 8 16} ||
    ![string is double -strict $period] || $period <= 0} {
    error "Expected exact|direct|standard ROWS PERIOD_NS"
}
set root [file normalize [file join [file dirname [info script]] ..]]
set out [file join $root build vivado ${core}_r${rows}_${period}ns]
file mkdir $out
read_verilog -sv [glob [file join $root rtl compute *.sv]]
read_verilog -sv [file join $root rtl processor matrix_multiply.sv]
set xdc [file join $out clock.xdc]
set f [open $xdc w]
puts $f [format {create_clock -period %s -name clk [get_ports clk]} $period]
close $f
read_xdc $xdc
synth_design -top matrix_multiply -part xcvu47p-fsvh2892-2-e -mode out_of_context \
    -generic CORE=[dict get $cores $core] -generic ROWS=$rows -generic A_BITS=8 -generic B_BITS=4
opt_design
place_design
phys_opt_design
route_design
report_utilization -hierarchical -file [file join $out utilization.rpt]
report_timing_summary -file [file join $out timing.rpt]
report_route_status -file [file join $out route.rpt]
write_checkpoint -force [file join $out routed.dcp]
puts "Core-only W4A8 reports in $out"
