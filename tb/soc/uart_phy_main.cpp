// uart_phy_main.cpp - Verilator testbench for rv_uart_phy.
// Wires txd -> rxd (loopback) and checks that every transmitted byte is
// received intact (bit order + start/stop bit timing).
#include <cstdio>
#include <cstdint>
#include "Vrv_uart_phy.h"
#include "verilated.h"

int main(int argc, char** argv)
{
    Verilated::commandArgs(argc, argv);
    Vrv_uart_phy* top = new Vrv_uart_phy;
    top->clk = 0; top->rst = 1;
    top->tx_vld = 0; top->tx_data = 0; top->rxd = 1;
    top->eval();
    for (int i = 0; i < 4; i++) {
        top->clk = 0; top->eval(); top->clk = 1; top->eval();
    }
    top->rst = 0;
    for (int i = 0; i < 4; i++) {
        top->clk = 0; top->eval(); top->clk = 1; top->eval();
    }

    const uint8_t pat[] = {0x00, 0xFF, 0x55, 0xAA, 0x75, 0x0D, 0x80, 0x01, 0x7E, 0x3A};
    int fails = 0;

    auto tick = [&]() {
        top->clk = 0; top->eval();
        top->rxd = top->txd;   // loopback
        top->clk = 1; top->eval();
    };

    for (unsigned t = 0; t < sizeof(pat); t++) {
        uint8_t b = pat[t];
        int got = 0, got_v = -1;
        // pulse tx_vld for one cycle
        top->tx_vld = 1; top->tx_data = b;
        top->clk = 0; top->eval(); top->clk = 1; top->eval();
        top->tx_vld = 0;
        // wait for the frame (start + 8 data + stop = 10 bits)
        int guard = 0;
        while (guard++ < 16 * 12 + 20) {
            tick();
            if (top->rx_vld) { got++; got_v = top->rx_data; }
        }
        bool ok = (got == 1) && (got_v == (int)b);
        printf("  byte %02x -> rx_vld count=%d data=%02x  %s\n",
               b, got, got_v < 0 ? 0 : got_v, ok ? "OK" : "FAIL");
        if (!ok) fails++;
    }
    printf("UART PHY TEST: %s\n", fails == 0 ? "PASS" : "FAIL");
    delete top;
    return fails == 0 ? 0 : 1;
}
