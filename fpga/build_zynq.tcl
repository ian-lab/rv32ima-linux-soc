# build_zynq.tcl - create the Vivado 2018.3 project for the MicroZus-20 port
# of the self-developed RV32IMA Linux SoC.
#
# Usage (batch):
#   vivado -mode batch -source fpga/build_zynq.tcl
# Optional environment variables:
#   RV_DO_IMPL=1   run synthesis + implementation + write_bitstream
#
# The generated project lives in fpga/proj (rv_zynq.xpr) and the bitstream
# (if RV_DO_IMPL=1) in fpga/proj/rv_zynq.runs/impl_1/rv_soc_bd_wrapper.bit.

set script_dir [file dirname [file normalize [info script]]]
set root_dir   [file normalize "$script_dir/.."]
set proj_dir   "$script_dir/proj"
set part       "xc7z020clg400-2"

file mkdir $proj_dir
create_project rv_zynq $proj_dir -part $part -force
set_property target_language Verilog [current_project]
set_property default_lib xil_defaultlib [current_project]

# ----------------------------------------------------------------------------
# RTL sources
# ----------------------------------------------------------------------------
set rtl_files [list \
    "$root_dir/rtl/core/rv_defs.vh" \
    "$root_dir/rtl/core/rv_alu.v" \
    "$root_dir/rtl/core/rv_csr.v" \
    "$root_dir/rtl/core/rv_regfile.v" \
    "$root_dir/rtl/core/rv_core.v" \
    "$root_dir/rtl/soc/rv_clint.v" \
    "$root_dir/rtl/soc/rv_plic.v" \
    "$root_dir/rtl/soc/rv_uart.v" \
    "$root_dir/rtl/soc/rv_uart_phy.v" \
    "$root_dir/rtl/soc/rv_clk_gate.v" \
    "$root_dir/rtl/soc/rv_cache.v" \
    "$root_dir/rtl/soc/rv_soc_zynq.v" \
    "$root_dir/rtl/soc/rv_axi_ctrl.v" \
    "$root_dir/rtl/soc/rv_zynq_top.v" \
]
add_files -fileset sources_1 -norecurse $rtl_files
set_property include_dirs [list "$root_dir/rtl/core"] [get_filesets sources_1]

# Boot ROM contents for $readmemh("bootrom.mem") in rv_soc_zynq.v
if {![file exists "$root_dir/rtl/soc/bootrom.mem"]} {
    error "Missing rtl/soc/bootrom.mem - run scripts/make_bootrom_mem.py first"
}
add_files -fileset sources_1 -norecurse [list "$root_dir/rtl/soc/bootrom.mem"]
file copy -force "$root_dir/rtl/soc/bootrom.mem" "$proj_dir/bootrom.mem"

# ----------------------------------------------------------------------------
# Block design: PS7 + SmartConnect + rv_zynq_top
# ----------------------------------------------------------------------------
create_bd_design "rv_soc_bd"

set ps7 [create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7:5.5 processing_system7_0]
# DDR3 / board-delay settings follow the values proven on this MicroZus-20
# board by the earlier riscv-soc-z7020 project:
#   H5TQ4G63CFR-RDC x2 (4096 Mb, 16-bit, 32-bit bus, DDR3-1600T, CL=11)
#   BOARD_DELAY = 0.40 ns, DQS_TO_CLK_DELAY = 0.15 ns (swept optimum)
# Without the tuned board delays the default calibration reads corrupted data.
set_property -dict [list \
    CONFIG.PCW_USE_M_AXI_GP0 {1} \
    CONFIG.PCW_USE_S_AXI_HP0 {1} \
    CONFIG.PCW_S_AXI_HP0_DATA_WIDTH {32} \
    CONFIG.PCW_EN_CLK0_PORT {1} \
    CONFIG.PCW_EN_RST0_PORT {1} \
    CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ {38.095} \
    CONFIG.PCW_EN_DDR {1} \
    CONFIG.PCW_DDR_RAM_BASEADDR {0x00100000} \
    CONFIG.PCW_DDR_RAM_HIGHADDR {0x3FFFFFFF} \
    CONFIG.PCW_UIPARAM_DDR_ENABLE {1} \
    CONFIG.PCW_UIPARAM_DDR_MEMORY_TYPE {DDR 3} \
    CONFIG.PCW_UIPARAM_DDR_PARTNO {Custom} \
    CONFIG.PCW_UIPARAM_DDR_BUS_WIDTH {32 Bit} \
    CONFIG.PCW_UIPARAM_DDR_DRAM_WIDTH {16 Bits} \
    CONFIG.PCW_UIPARAM_DDR_DEVICE_CAPACITY {4096 MBits} \
    CONFIG.PCW_UIPARAM_DDR_BL {8} \
    CONFIG.PCW_UIPARAM_DDR_ROW_ADDR_COUNT {15} \
    CONFIG.PCW_UIPARAM_DDR_COL_ADDR_COUNT {10} \
    CONFIG.PCW_UIPARAM_DDR_BANK_ADDR_COUNT {3} \
    CONFIG.PCW_UIPARAM_DDR_SPEED_BIN {DDR3_1600T} \
    CONFIG.PCW_UIPARAM_DDR_FREQ_MHZ {533.333313} \
    CONFIG.PCW_UIPARAM_DDR_CL {11} \
    CONFIG.PCW_UIPARAM_DDR_CWL {8} \
    CONFIG.PCW_UIPARAM_DDR_T_RCD {11} \
    CONFIG.PCW_UIPARAM_DDR_T_RP {11} \
    CONFIG.PCW_UIPARAM_DDR_T_RC {48.75} \
    CONFIG.PCW_UIPARAM_DDR_T_RAS_MIN {33.0} \
    CONFIG.PCW_UIPARAM_DDR_T_FAW {30.0} \
    CONFIG.PCW_UIPARAM_DDR_TRAIN_WRITE_LEVEL {1} \
    CONFIG.PCW_UIPARAM_DDR_TRAIN_READ_GATE {1} \
    CONFIG.PCW_UIPARAM_DDR_TRAIN_DATA_EYE {1} \
    CONFIG.PCW_UIPARAM_DDR_USE_INTERNAL_VREF {1} \
    CONFIG.PCW_UIPARAM_DDR_BOARD_DELAY0 {0.40} \
    CONFIG.PCW_UIPARAM_DDR_BOARD_DELAY1 {0.40} \
    CONFIG.PCW_UIPARAM_DDR_BOARD_DELAY2 {0.40} \
    CONFIG.PCW_UIPARAM_DDR_BOARD_DELAY3 {0.40} \
    CONFIG.PCW_UIPARAM_DDR_DQS_TO_CLK_DELAY_0 {0.15} \
    CONFIG.PCW_UIPARAM_DDR_DQS_TO_CLK_DELAY_1 {0.15} \
    CONFIG.PCW_UIPARAM_DDR_DQS_TO_CLK_DELAY_2 {0.15} \
    CONFIG.PCW_UIPARAM_DDR_DQS_TO_CLK_DELAY_3 {0.15} \
    CONFIG.PCW_PRESET_BANK1_VOLTAGE {LVCMOS 1.8V} \
    CONFIG.PCW_UART1_PERIPHERAL_ENABLE {1} \
    CONFIG.PCW_UART1_UART1_IO {MIO 48 .. 49} \
    CONFIG.PCW_QSPI_PERIPHERAL_ENABLE {1} \
    CONFIG.PCW_QSPI_QSPI_IO {MIO 1 .. 6} \
    CONFIG.PCW_QSPI_GRP_SINGLE_SS_ENABLE {1} \
    CONFIG.PCW_MIO_1_SLEW {fast} \
    CONFIG.PCW_MIO_2_SLEW {fast} \
    CONFIG.PCW_MIO_3_SLEW {fast} \
    CONFIG.PCW_MIO_4_SLEW {fast} \
    CONFIG.PCW_MIO_5_SLEW {fast} \
    CONFIG.PCW_MIO_6_SLEW {fast} \
] $ps7

set smartconnect_0 [create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 smartconnect_0]
set_property -dict [list CONFIG.NUM_SI {1} CONFIG.NUM_MI {1} CONFIG.NUM_CLKS {1}] $smartconnect_0

# PS M_AXI_GP0 is AXI3; convert to AXI4-Lite for our control slave.
set axi_pc [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_protocol_converter:2.1 axi_ctrl_pc]
set_property -dict [list \
    CONFIG.SI_PROTOCOL {AXI3} \
    CONFIG.MI_PROTOCOL {AXI4LITE} \
    CONFIG.ADDR_WIDTH {32} \
    CONFIG.DATA_WIDTH {32} \
] $axi_pc

# Our RTL top (AXI4 master m_axi -> HP0, AXI4-Lite slave s_axi <- GP0)
set rv_top [create_bd_cell -type module -reference rv_zynq_top rv_zynq_top_0]

# Synchronized reset from PS FCLK_RESET0_N
set proc_rst [create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 proc_sys_reset_0]
set const0 [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:1.1 const_zero]
set_property -dict [list CONFIG.CONST_VAL {0} CONFIG.CONST_WIDTH {1}] $const0
set const1 [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:1.1 const_one]
set_property -dict [list CONFIG.CONST_VAL {1} CONFIG.CONST_WIDTH {1}] $const1

# External ports
set led_port [create_bd_port -dir O -from 3 -to 0 led]
set txd_port [create_bd_port -dir O uart_txd]
set rxd_port [create_bd_port -dir I uart_rxd]
make_bd_intf_pins_external -name DDR [get_bd_intf_pins processing_system7_0/DDR]
make_bd_intf_pins_external -name FIXED_IO [get_bd_intf_pins processing_system7_0/FIXED_IO]

# Clocks / resets (single 38.095 MHz FCLK_CLK0 domain, 533.333/14)
connect_bd_net [get_bd_pins processing_system7_0/FCLK_CLK0] \
    [get_bd_pins rv_zynq_top_0/clk] \
    [get_bd_pins smartconnect_0/aclk] \
    [get_bd_pins axi_ctrl_pc/aclk] \
    [get_bd_pins proc_sys_reset_0/slowest_sync_clk] \
    [get_bd_pins processing_system7_0/M_AXI_GP0_ACLK] \
    [get_bd_pins processing_system7_0/S_AXI_HP0_ACLK]
connect_bd_net [get_bd_pins processing_system7_0/FCLK_RESET0_N] \
    [get_bd_pins proc_sys_reset_0/ext_reset_in]
# proc_sys_reset: aux_reset_in is ACTIVE_LOW (C_AUX_RESET_HIGH=0 propagated from
# the BD interface polarity), so it must be tied HIGH to stay inactive.  Tying
# it to const_zero (the old bug) held peripheral_aresetn asserted forever: the
# RISC-V core never ran, the UART stayed silent and the GP0 AXI4-Lite slave
# never answered (which is what wedged the A9/DAP on GP0 accesses).  Only
# mb_debug_sys_rst (active high) is tied low.
connect_bd_net [get_bd_pins const_one/dout] \
    [get_bd_pins proc_sys_reset_0/aux_reset_in]
connect_bd_net [get_bd_pins const_zero/dout] \
    [get_bd_pins proc_sys_reset_0/mb_debug_sys_rst]
connect_bd_net [get_bd_pins const_one/dout] \
    [get_bd_pins proc_sys_reset_0/dcm_locked]
connect_bd_net [get_bd_pins proc_sys_reset_0/peripheral_aresetn] \
    [get_bd_pins rv_zynq_top_0/rst_n] \
    [get_bd_pins smartconnect_0/aresetn] \
    [get_bd_pins axi_ctrl_pc/aresetn]

# Board I/O
connect_bd_net [get_bd_ports led] [get_bd_pins rv_zynq_top_0/led]
connect_bd_net [get_bd_ports uart_txd] [get_bd_pins rv_zynq_top_0/uart_txd]
connect_bd_net [get_bd_ports uart_rxd] [get_bd_pins rv_zynq_top_0/uart_rxd]

# AXI connections
connect_bd_intf_net [get_bd_intf_pins rv_zynq_top_0/m_axi] [get_bd_intf_pins smartconnect_0/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins smartconnect_0/M00_AXI] [get_bd_intf_pins processing_system7_0/S_AXI_HP0]
connect_bd_intf_net [get_bd_intf_pins processing_system7_0/M_AXI_GP0] [get_bd_intf_pins axi_ctrl_pc/S_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_ctrl_pc/M_AXI] [get_bd_intf_pins rv_zynq_top_0/s_axi]

# Address map
assign_bd_address
# Fix the control register block at 0x43C00000 (range 64 KB)
set ctrl_segs [get_bd_addr_segs -quiet -of_objects [get_bd_addr_spaces processing_system7_0/Data] -filter {NAME =~ "*rv_zynq_top*reg0*"}]
if {[llength $ctrl_segs] == 0} {
    set ctrl_segs [get_bd_addr_segs -quiet -filter {NAME =~ "*rv_zynq_top*reg0*"}]
}
foreach s $ctrl_segs {
    puts "INFO: control segment $s -> 0x43C00000"
    set_property offset 0x43C00000 $s
    set_property range 64K $s
}
# PL master (HP0) sees DDR at 0x0000_0000, 1 GB (default after assign_bd_address)
foreach s [get_bd_addr_segs -quiet -of_objects [get_bd_addr_spaces rv_zynq_top_0/m_axi]] {
    puts "INFO: PL master segment $s offset=[get_property offset $s] range=[get_property range $s]"
}

validate_bd_design
save_bd_design
generate_target all [get_files rv_soc_bd.bd]

# Export the generated PS7 init code for the OCM FSBL build (sw/ps/).
set ps7_ip_dir "$proj_dir/rv_zynq.srcs/sources_1/bd/rv_soc_bd/ip/rv_soc_bd_processing_system7_0_0"
foreach fname {ps7_init.c ps7_init.h ps7_init.tcl} {
    if {[file exists "$ps7_ip_dir/$fname"]} {
        set src "$ps7_ip_dir/$fname"
    } else {
        set hits [exec find $proj_dir -name $fname -type f 2>/dev/null]
        if {[llength $hits] == 0} {
            error "ps7_init export: $fname not found under $proj_dir"
        }
        set src [lindex $hits 0]
    }
    file copy -force $src "$root_dir/sw/ps/$fname"
    puts "INFO: exported $src -> sw/ps/$fname"
}

# ----------------------------------------------------------------------------
# HDL wrapper + constraints
# ----------------------------------------------------------------------------
set wrapper_file [make_wrapper -files [get_files rv_soc_bd.bd] -top]
add_files -fileset sources_1 -norecurse [list $wrapper_file]
set_property top rv_soc_bd_wrapper [current_fileset]
update_compile_order -fileset sources_1

add_files -fileset constrs_1 -norecurse [list "$script_dir/microzus20.xdc"]
set_property target_constrs_file "$script_dir/microzus20.xdc" [current_fileset -constrset]

puts "INFO: BD and project created in $proj_dir"

# ----------------------------------------------------------------------------
# Optional synthesis / implementation / bitstream
# ----------------------------------------------------------------------------
if {[info exists ::env(RV_DO_IMPL)] && $::env(RV_DO_IMPL) eq "1"} {
    launch_runs synth_1 -jobs 4
    wait_on_run synth_1
    if {[get_property PROGRESS [get_runs synth_1]] != "100%"} {
        error "Synthesis failed"
    }
    set impl_strategy [expr {[info exists ::env(RV_IMPL_STRATEGY)] ? $::env(RV_IMPL_STRATEGY) : "Performance_Explore"}]
    set_property strategy $impl_strategy [get_runs impl_1]
    puts "INFO: impl_1 strategy = $impl_strategy"
    launch_runs impl_1 -to_step write_bitstream -jobs 4
    wait_on_run impl_1
    if {[get_property PROGRESS [get_runs impl_1]] != "100%"} {
        error "Implementation failed"
    }
    puts "INFO: bitstream at $proj_dir/rv_zynq.runs/impl_1/rv_soc_bd_wrapper.bit"
}
