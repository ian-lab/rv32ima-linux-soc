// ctrl_main.cpp - Verilator testbench for rv_axi_ctrl (AXI4-Lite control slave)
#include <cstdio>
#include <cstdint>
#include "Vrv_axi_ctrl.h"
#include "verilated.h"

static Vrv_axi_ctrl* top;

static void tick()
{
    top->clk = 0; top->eval();
    top->clk = 1; top->eval();
}

static bool axi_write(uint32_t addr, uint32_t data)
{
    int guard = 0;
    top->s_axi_awaddr = addr;
    top->s_axi_awvalid = 1;
    top->s_axi_wdata = data;
    top->s_axi_wstrb = 0xF;
    top->s_axi_wvalid = 1;
    top->s_axi_bready = 1;
    bool aw_done = false, w_done = false;
    while (!(aw_done && w_done) && guard++ < 100) {
        top->clk = 0; top->eval();
        bool aw_hs = top->s_axi_awvalid && top->s_axi_awready;
        bool w_hs = top->s_axi_wvalid && top->s_axi_wready;
        top->clk = 1; top->eval();
        if (aw_hs) { aw_done = true; top->s_axi_awvalid = 0; }
        if (w_hs) { w_done = true; top->s_axi_wvalid = 0; }
    }
    if (!(aw_done && w_done)) return false;
    guard = 0;
    while (!top->s_axi_bvalid && guard++ < 100) tick();
    if (!top->s_axi_bvalid) return false;
    tick(); // consume bvalid with bready=1
    top->s_axi_bready = 0;
    return true;
}

static bool axi_read(uint32_t addr, uint32_t* data)
{
    int guard = 0;
    top->s_axi_araddr = addr;
    top->s_axi_arvalid = 1;
    top->s_axi_rready = 1;
    bool ar_done = false;
    while (!ar_done && guard++ < 100) {
        top->clk = 0; top->eval();
        bool ar_hs = top->s_axi_arvalid && top->s_axi_arready;
        top->clk = 1; top->eval();
        if (ar_hs) { ar_done = true; top->s_axi_arvalid = 0; }
    }
    if (!ar_done) return false;
    guard = 0;
    while (!top->s_axi_rvalid && guard++ < 100) tick();
    if (!top->s_axi_rvalid) return false;
    *data = top->s_axi_rdata;
    tick();
    top->s_axi_rready = 0;
    return true;
}

int main(int argc, char** argv)
{
    Verilated::commandArgs(argc, argv);
    top = new Vrv_axi_ctrl;
    top->clk = 0; top->rst_n = 0;
    top->s_axi_awaddr = 0; top->s_axi_awvalid = 0;
    top->s_axi_wdata = 0; top->s_axi_wstrb = 0; top->s_axi_wvalid = 0;
    top->s_axi_bready = 0;
    top->s_axi_araddr = 0; top->s_axi_arvalid = 0;
    top->s_axi_rready = 0;
    top->test_finish = 0; top->test_code = 0; top->dbg_trap = 0; top->dbg_pc = 0;
    top->dbg_uart = 0; top->dbg_plic = 0;
    top->eval();
    for (int i = 0; i < 4; i++) tick();
    top->rst_n = 1;
    for (int i = 0; i < 4; i++) tick();

    int fails = 0;
    uint32_t v = 0;

    auto check = [&](const char* name, bool cond) {
        printf("  %-28s %s\n", name, cond ? "OK" : "FAIL");
        if (!cond) fails++;
    };

    check("read ID", axi_read(0x0C, &v) && v == 0x52563332u);
    check("core_start initially 0", top->core_start == 0);

    check("write CTRL=1 (start)", axi_write(0x00, 1));
    tick();
    check("core_start = 1", top->core_start == 1);
    check("read CTRL = 1", axi_read(0x00, &v) && v == 1);

    top->test_finish = 1; top->test_code = 2; top->dbg_trap = 1; top->dbg_pc = 0x80401234;
    check("read STATUS", axi_read(0x04, &v) && v == (1u | 2u | (2u << 2) | 0x10u));
    check("read DBG_PC", axi_read(0x08, &v) && v == 0x80401234u);
    top->dbg_uart = 0x12345678u; top->dbg_plic = 0x9ABCDEF0u;
    check("read UART_DBG", axi_read(0x14, &v) && v == 0x12345678u);
    check("read PLIC_DBG", axi_read(0x18, &v) && v == 0x9ABCDEF0u);

    check("write CTRL=3 (force reset)", axi_write(0x00, 3));
    tick();
    check("core_start = 0 (force reset)", top->core_start == 0);
    check("read CTRL = 3", axi_read(0x00, &v) && v == 3);

    check("write SCRATCH", axi_write(0x10, 0xDEADBEEF));
    check("read SCRATCH", axi_read(0x10, &v) && v == 0xDEADBEEF);

    // partial strobe write to SCRATCH
    top->s_axi_awaddr = 0x10; top->s_axi_awvalid = 1;
    top->s_axi_wdata = 0x11223344; top->s_axi_wstrb = 0x3; top->s_axi_wvalid = 1;
    top->s_axi_bready = 1;
    {
        bool aw_done = false, w_done = false;
        for (int g = 0; g < 100 && !(aw_done && w_done); g++) {
            top->clk = 0; top->eval();
            bool aw_hs = top->s_axi_awvalid && top->s_axi_awready;
            bool w_hs = top->s_axi_wvalid && top->s_axi_wready;
            top->clk = 1; top->eval();
            if (aw_hs) { aw_done = true; top->s_axi_awvalid = 0; }
            if (w_hs) { w_done = true; top->s_axi_wvalid = 0; }
        }
        while (!top->s_axi_bvalid) tick();
        tick();
        top->s_axi_bready = 0;
    }
    check("read SCRATCH after strb=0x3", axi_read(0x10, &v) && v == 0xDEAD3344u);

    printf("CTRL TEST: %s\n", fails == 0 ? "PASS" : "FAIL");
    delete top;
    return fails == 0 ? 0 : 1;
}
