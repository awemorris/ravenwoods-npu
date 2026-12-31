# Out-of-context synthesis, optimization and placement of one module.
# SPDX-License-Identifier: Zlib
lassign $argv root out part top period place flatten
set generics [lrange $argv 7 end]
set t0 [clock seconds]
set_part $part
set_param general.maxThreads 4

set files [glob [file join $root rtl ttb *.v]]
foreach d {arith fp mem bus} {
	set files [concat $files [glob -nocomplain [file join $root rtl lib lib-v003-ultrascale+ $d *.v]]]
}
read_verilog $files

set cmd [list synth_design -top $top -part $part -mode out_of_context -flatten_hierarchy $flatten]
foreach g $generics { lappend cmd -generic $g }
eval $cmd

foreach p [get_ports -quiet {clk clk_a clk_f}] {
	create_clock -name [get_property NAME $p] -period $period $p
}
opt_design
if {$place} { place_design }

proc col1 {text label} {
	foreach line [split $text "\n"] {
		if {[regexp "^\\|\\s*${label}\\s*\\|\\s*(\\d+(?:\\.\\d+)?)\\s*\\|" $line -> v]} { return $v }
	}
	return NA
}
report_utilization -file [file join $out utilization.rpt]
report_utilization -hierarchical -hierarchical_depth 6 -file [file join $out utilization_hier.rpt]
report_timing -max_paths 20 -nworst 1 -sort_by slack -input_pins -file [file join $out timing_worst20.rpt]
report_timing_summary -file [file join $out timing_summary.rpt]
report_control_sets -file [file join $out control_sets.rpt]
report_ram_utilization -file [file join $out ram.rpt]
write_checkpoint -force [file join $out ooc.dcp]

set f [open [file join $out utilization.rpt] r]; set u [read $f]; close $f
set path [get_timing_paths -quiet -max_paths 1 -nworst 1 -setup]
set f [open [file join $out summary.txt] w]
puts $f "TOP=$top"
puts $f "GENERICS=$generics"
puts $f "PERIOD=$period PLACED=$place"
foreach {k l} {CLB "CLB" LUT "CLB LUTs\\*?" LUT_LOGIC "LUT as Logic" LUT_MEM "LUT as Memory"
	FF "CLB Registers" CARRY8 "CARRY8" F7 "F7 Muxes" F8 "F8 Muxes" BRAM "Block RAM Tile"
	URAM "URAM" DSP "DSPs"} {
	puts $f "$k=[col1 $u $l]"
}
if {[llength $path]} {
	puts $f "WNS=[get_property SLACK $path]"
	puts $f "LEVELS=[get_property LOGIC_LEVELS $path]"
	puts $f "FROM=[get_property STARTPOINT_PIN $path]"
	puts $f "TO=[get_property ENDPOINT_PIN $path]"
}
puts $f "ELAPSED=[expr {[clock seconds] - $t0}]"
close $f
