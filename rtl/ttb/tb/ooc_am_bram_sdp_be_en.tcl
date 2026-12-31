# Out-of-context synthesis check for am_bram_sdp_be_en
# Supports overriding W and AW via environment variables (e.g., W=64 AW=15).
set_param general.maxThreads 4

set W  [expr {[info exists ::env(OOC_W)]  ? $::env(OOC_W)  : 64}]
set AW [expr {[info exists ::env(OOC_AW)] ? $::env(OOC_AW) : 10}]
set RPT [expr {[info exists ::env(OOC_RPT)] ? $::env(OOC_RPT) : "build/tmp/ooc_am_bram_sdp_be_en_w${W}_aw${AW}_util.rpt"}]

read_verilog rtl/lib/lib-v003-ultrascale+/mem/am_bram_sdp_be_en.v
synth_design -top am_bram_sdp_be_en -part xcku5p-ffvb676-2-i -mode out_of_context \
    -generic W=$W -generic AW=$AW -generic PIPE=1 -generic INIT_ZERO=0

create_clock -name clk -period 10.0 [get_ports clk]
set_input_delay 0.0 -clock clk [filter [all_inputs] {NAME != clk}]

file mkdir [file dirname $RPT]
report_utilization -file $RPT

set brams [get_cells -quiet -hier -filter {REF_NAME == RAMB36E2 || REF_NAME == RAMB18E2}]
set n_brams [llength $brams]
puts "=== OOC am_bram_sdp_be_en (W=$W AW=$AW) BRAM_CELLS_COUNT: $n_brams ==="
if {$n_brams == 0} {
    error "ERROR: No RAMB36E2/RAMB18E2 cells inferred for am_bram_sdp_be_en (W=$W, AW=$AW)"
}

foreach c $brams {
    set ref [get_property REF_NAME $c]
    puts "CELL: $c  REF: $ref"
    foreach p [get_pins -quiet -of_objects $c -filter {NAME =~ *ENARDEN* || NAME =~ *ENBWREN*}] {
        set net [get_nets -quiet -of_objects $p]
        set drv [get_pins -quiet -of_objects $net -filter {DIRECTION == OUT}]
        set prt [get_ports -quiet -of_objects $net]
        set tp  [get_timing_paths -quiet -to $p -max_paths 1]
        set lvls [expr {[llength $tp] > 0 ? [get_property LOGIC_LEVELS $tp] : "N/A"}]
        set lut_fanin [llength [get_cells -quiet -filter {IS_PRIMITIVE && PRIMITIVE_GROUP == LUT} [all_fanin -quiet -flat -only_cells -to $p]]]
        puts "  PIN=[get_property NAME $p]  NET=$net  PORT_DRV=$prt  PIN_DRV=$drv  LOGIC_LEVELS=$lvls  LUT_FANIN=$lut_fanin"
    }
}

puts "=== PORT_LOADS ==="
foreach pn {ena re} {
    set prt [get_ports -quiet $pn]
    set net [get_nets -quiet -of_objects $prt]
    set loads [get_pins -quiet -of_objects $net -filter {DIRECTION == IN}]
    puts "PORT=$pn  NET=$net  LOADS=$loads"
}
exit
