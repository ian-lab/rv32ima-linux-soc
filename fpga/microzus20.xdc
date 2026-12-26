# microzus20.xdc - pin constraints for MicroZus-20 (XC7Z020-2CLG400I)
#
# The PL design is clocked by PS FCLK_CLK0 (38.095 MHz, generated inside the
# PS7), so clk/rst_n are internal nets in the block design; only the board
# I/O that goes to physical pins is constrained here.
#
# UART uses the same two JM1 pins as the earlier riscv-soc-z7020 project:
#   JM1 pin 9   R19  FPGA_GPIO_0_34   -> uart_txd (to USB-TTL RXD)
#   JM1 pin 10  T19  FPGA_GPIO_25_34  <- uart_rxd (from USB-TTL TXD)
#   JM1 pin 12  GND                   -> USB-TTL GND   (VCC not connected)
# The on-board CP2102 (PS UART1, MIO48/49) is only used for the PS loader log.
#
# LEDs (hardware is active low: PNP base pulled low to light):
#   LED1 M15 (led[0] core running), LED2 G14 (led[1] test_finish),
#   LED3 M17 (led[2] dbg_trap),     LED4 G15 (led[3] uart activity)
# The inversion is handled in rtl/soc/rv_zynq_top.v.

# ---------------- LEDs ----------------
set_property PACKAGE_PIN M15 [get_ports {led[0]}]
set_property PACKAGE_PIN G14 [get_ports {led[1]}]
set_property PACKAGE_PIN M17 [get_ports {led[2]}]
set_property PACKAGE_PIN G15 [get_ports {led[3]}]
set_property IOSTANDARD LVCMOS33 [get_ports {led[*]}]

# ---------------- UART on JM1 ----------------
set_property PACKAGE_PIN R19 [get_ports uart_txd]
set_property PACKAGE_PIN T19 [get_ports uart_rxd]
set_property IOSTANDARD LVCMOS33 [get_ports {uart_txd uart_rxd}]
# Keep RX idle-high when no USB-TTL adapter is plugged in
set_property PULLUP true [get_ports uart_rxd]
