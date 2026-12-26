// zynq_main.cpp - Verilator testbench for rv_soc_zynq with an AXI4 DDR slave model.
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <vector>
#include <deque>
#include <string>
#include <unistd.h>
#include <poll.h>
#include "Vrv_soc_zynq.h"
#include "verilated.h"

static const uint32_t DDR_BASE = 0x10000000u; // AXI address of RISC-V 0x80000000
static const uint32_t DDR_SIZE = 32u * 1024u * 1024u;

static std::vector<uint8_t> ddr;
static std::deque<uint8_t> rxq;
static uint64_t rx_next_cyc = 0;
static bool use_stdin = false;
static bool trace = false;
static bool ts_out = false;

static inline uint32_t ddr_read(uint32_t axi_addr)
{
    uint32_t off = axi_addr - DDR_BASE;
    if (off + 4 > DDR_SIZE) return 0;
    uint32_t v;
    memcpy(&v, &ddr[off], 4);
    return v;
}

static inline void ddr_write(uint32_t axi_addr, uint32_t data, uint8_t strb)
{
    // AXI4: strobe lanes are relative to the word-aligned address.
    uint32_t off = (axi_addr & ~3u) - DDR_BASE;
    if (off + 4 > DDR_SIZE) return;
    for (int i = 0; i < 4; i++)
        if (strb & (1 << i)) ddr[off + i] = (data >> (8 * i)) & 0xff;
}

static void emit_char(uint8_t c)
{
    fputc(c, stdout);
    fflush(stdout);
}

static void poll_stdin()
{
    struct pollfd pfd;
    pfd.fd = 0;
    pfd.events = POLLIN;
    pfd.revents = 0;
    while (poll(&pfd, 1, 0) > 0 && (pfd.revents & POLLIN)) {
        char buf[128];
        ssize_t r = read(0, buf, sizeof(buf));
        if (r <= 0) break;
        for (ssize_t i = 0; i < r; i++) rxq.push_back((uint8_t)buf[i]);
        if (r < (ssize_t)sizeof(buf)) break;
    }
}

// AXI4 slave model state
struct AxiSlave {
    int rd_busy = 0;
    uint32_t rd_addr = 0;
    int rd_rem = 0;
    int rd_delay = 0;
    int wr_state = 0; // 0 idle, 1 wait W, 2 wait B delay, 3 B valid
    uint32_t wr_addr = 0;
    int wr_delay = 0;
    int rd_lat = 4;
    int wr_lat = 2;
};

int main(int argc, char** argv)
{
    Verilated::commandArgs(argc, argv);

    std::string rom_path, bin_path, bios_path, kernel_path, dtb_path, initrd_path, dump_path;
    uint32_t bin_addr = 0x80000000u;
    uint32_t kernel_addr = 0x80400000u;
    uint32_t dtb_addr = 0x81F00000u;
    uint32_t initrd_addr = 0x81900000u;
    uint64_t max_cycles = 200000000ull;
    uint32_t watch_lo = 0, watch_hi = 0;
    bool watch_on = false;
    uint64_t trace_start = 0, trace_left = 0, trace_step = 1;
    uint64_t gate_delay = 0; // 0 = pre-write gate before reset; >0 = write at cycle N
    AxiSlave axi;

    for (int i = 1; i < argc; i++) {
        std::string a = argv[i];
        if (a == "+stdin") use_stdin = true;
        else if (a == "+trace") trace = true;
        else if (a == "+ts") ts_out = true;
        else if (a.rfind("+rom=", 0) == 0) rom_path = a.substr(5);
        else if (a.rfind("+bin=", 0) == 0) bin_path = a.substr(5);
        else if (a.rfind("+bin_addr=", 0) == 0) bin_addr = (uint32_t)strtoul(a.c_str() + 10, nullptr, 0);
        else if (a.rfind("+bios=", 0) == 0) bios_path = a.substr(6);
        else if (a.rfind("+kernel=", 0) == 0) kernel_path = a.substr(8);
        else if (a.rfind("+kernel_addr=", 0) == 0) kernel_addr = (uint32_t)strtoul(a.c_str() + 13, nullptr, 0);
        else if (a.rfind("+dtb=", 0) == 0) dtb_path = a.substr(5);
        else if (a.rfind("+dtb_addr=", 0) == 0) dtb_addr = (uint32_t)strtoul(a.c_str() + 10, nullptr, 0);
        else if (a.rfind("+initrd=", 0) == 0) initrd_path = a.substr(8);
        else if (a.rfind("+initrd_addr=", 0) == 0) initrd_addr = (uint32_t)strtoul(a.c_str() + 13, nullptr, 0);
        else if (a.rfind("+max_cycles=", 0) == 0) max_cycles = strtoull(a.c_str() + 12, nullptr, 0);
        else if (a.rfind("+rd_lat=", 0) == 0) axi.rd_lat = atoi(a.c_str() + 8);
        else if (a.rfind("+wr_lat=", 0) == 0) axi.wr_lat = atoi(a.c_str() + 8);
        else if (a.rfind("+dump=", 0) == 0) dump_path = a.substr(6);
        else if (a.rfind("+watch_lo=", 0) == 0) { watch_lo = (uint32_t)strtoul(a.c_str() + 10, nullptr, 0); watch_on = true; }
        else if (a.rfind("+watch_hi=", 0) == 0) watch_hi = (uint32_t)strtoul(a.c_str() + 10, nullptr, 0);
        else if (a.rfind("+trace_start=", 0) == 0) trace_start = strtoull(a.c_str() + 13, nullptr, 0);
        else if (a.rfind("+trace_left=", 0) == 0) trace_left = strtoull(a.c_str() + 12, nullptr, 0);
        else if (a.rfind("+trace_step=", 0) == 0) trace_step = strtoull(a.c_str() + 12, nullptr, 0);
        else if (a.rfind("+gate_delay=", 0) == 0) gate_delay = strtoull(a.c_str() + 12, nullptr, 0);
    }

    ddr.assign(DDR_SIZE, 0);

    Vrv_soc_zynq* top = new Vrv_soc_zynq;
    top->clk = 0;
    top->rst_n = 0;
    top->start_i = 0;
    top->uart_rx_vld = 0;
    top->uart_rx_data = 0;
    top->uart_rxd = 1;
    top->m_axi_awready = 0;
    top->m_axi_wready = 0;
    top->m_axi_bresp = 0;
    top->m_axi_bvalid = 0;
    top->m_axi_arready = 0;
    top->m_axi_rdata = 0;
    top->m_axi_rresp = 0;
    top->m_axi_rlast = 0;
    top->m_axi_rvalid = 0;
    top->eval();

    auto load_ddr = [&](const std::string& path, uint32_t rv_addr) -> bool {
        if (path.empty()) return true;
        if (rv_addr < 0x80000000u || rv_addr >= 0x80000000u + DDR_SIZE) {
            fprintf(stderr, "ERROR: load addr %08x outside 32MB RAM\n", rv_addr);
            return false;
        }
        FILE* f = fopen(path.c_str(), "rb");
        if (!f) { fprintf(stderr, "ERROR: cannot open %s\n", path.c_str()); return false; }
        uint32_t off = rv_addr - 0x80000000u;
        size_t max = DDR_SIZE - off;
        size_t n = fread(&ddr[off], 1, max, f);
        fclose(f);
        fprintf(stderr, "LOAD %s @ RV %08x (AXI %08x, %zu bytes)\n",
                path.c_str(), rv_addr, DDR_BASE + off, n);
        return true;
    };

    if (!rom_path.empty()) {
        FILE* f = fopen(rom_path.c_str(), "rb");
        if (!f) { fprintf(stderr, "ERROR: cannot open %s\n", rom_path.c_str()); return 2; }
        size_t n = fread(&top->rv_soc_zynq__DOT__rom[0], 1, 4096, f);
        fclose(f);
        fprintf(stderr, "LOAD %s @ ROM ( %zu bytes)\n", rom_path.c_str(), n);
    }
    if (!load_ddr(bin_path, bin_addr)) return 2;
    if (!load_ddr(bios_path, 0x80000000u)) return 2;
    if (!load_ddr(kernel_path, kernel_addr)) return 2;
    if (!load_ddr(dtb_path, dtb_addr)) return 2;
    if (!load_ddr(initrd_path, initrd_addr)) return 2;

    // Boot gate word (RISC-V 0x81FF_FF00, uncached window).  The boot ROM
    // requires a two-phase handshake: "RVLD" (loader started, about to copy)
    // then "RVGO" (all images in DDR).  Pre-write RVLD here and release RVGO
    // at +gate_delay=N (or shortly after reset when N=0).
    if (gate_delay == 0)
        gate_delay = 1000;
    ddr_write(0x11FFFF00u, 0x52564C44u, 0xFu);

    // Reset
    for (int i = 0; i < 8; i++) {
        top->clk = 0; top->eval();
        top->clk = 1; top->eval();
    }
    top->rst_n = 1;
    for (int i = 0; i < 8; i++) {
        top->clk = 0; top->eval();
        top->clk = 1; top->eval();
    }
    top->start_i = 1;

    int exit_code = 3;
    bool done = false;
    uint64_t cyc = 0;

    for (cyc = 0; cyc < max_cycles && !done; cyc++) {
        if (gate_delay != 0 && cyc == gate_delay)
            ddr_write(0x11FFFF00u, 0x474F5652u, 0xFu);
        top->clk = 0;
        top->eval();

        if (use_stdin && (cyc & 0xFF) == 0) poll_stdin();

        bool feed = false;
        if (!rxq.empty() && cyc >= rx_next_cyc) {
            top->uart_rx_vld = 1;
            top->uart_rx_data = rxq.front();
            feed = true;
        } else {
            top->uart_rx_vld = 0;
        }

        if (trace && cyc >= trace_start && cyc < trace_start + trace_left &&
            ((cyc - trace_start) % trace_step) == 0)
            fprintf(stderr, "[%llu] pc=%08x\n", (unsigned long long)cyc, top->dbg_pc);

        // ---- AXI slave combinational outputs ----
        top->m_axi_arready = (!axi.rd_busy) ? 1 : 0;
        top->m_axi_rvalid  = (axi.rd_busy && axi.rd_delay == 0 && axi.rd_rem > 0) ? 1 : 0;
        top->m_axi_rdata   = top->m_axi_rvalid ? ddr_read(axi.rd_addr) : 0;
        top->m_axi_rlast   = (top->m_axi_rvalid && axi.rd_rem == 1) ? 1 : 0;
        top->m_axi_rresp   = 0;
        top->m_axi_awready = (axi.wr_state == 0) ? 1 : 0;
        top->m_axi_wready  = (axi.wr_state == 1) ? 1 : 0;
        top->m_axi_bvalid  = (axi.wr_state == 3) ? 1 : 0;
        top->m_axi_bresp   = 0;

        // Sample handshakes before the rising edge changes master outputs
        bool ar_hs = top->m_axi_arvalid && top->m_axi_arready;
        uint32_t ar_addr = top->m_axi_araddr;
        int ar_len = top->m_axi_arlen;
        bool r_hs = top->m_axi_rvalid && top->m_axi_rready;
        bool aw_hs = top->m_axi_awvalid && top->m_axi_awready;
        uint32_t aw_addr = top->m_axi_awaddr;
        bool w_hs = top->m_axi_wvalid && top->m_axi_wready;
        uint32_t w_data = top->m_axi_wdata;
        uint8_t w_strb = (uint8_t)top->m_axi_wstrb;
        bool b_hs = top->m_axi_bvalid && top->m_axi_bready;

        top->eval();
        top->clk = 1;
        top->eval();

        if (feed) { rxq.pop_front(); rx_next_cyc = cyc + 2048; }

        if (top->uart_tx_vld) {
            emit_char((uint8_t)top->uart_tx_data);
            if (ts_out && top->uart_tx_data == '\n')
                fprintf(stderr, "\n[ts cyc=%llu]\n", (unsigned long long)cyc);
        }

        // ---- AXI slave state update ----
        if (axi.rd_busy && axi.rd_delay > 0) axi.rd_delay--;
        if (ar_hs) {
            axi.rd_busy = 1;
            axi.rd_addr = ar_addr;
            axi.rd_rem = ar_len + 1;
            axi.rd_delay = axi.rd_lat;
        }
        if (r_hs) {
            axi.rd_addr += 4;
            axi.rd_rem--;
            if (axi.rd_rem <= 0) axi.rd_busy = 0;
        }
        if (aw_hs) {
            axi.wr_addr = aw_addr;
            axi.wr_state = 1;
        }
        if (w_hs) {
            if (watch_on) {
                uint32_t rv = aw_addr - DDR_BASE + 0x80000000u;
                if (rv >= watch_lo && rv < watch_hi)
                    fprintf(stderr, "[%llu] WR %08x data=%08x strb=%x\n",
                            (unsigned long long)cyc, rv, w_data, w_strb);
            }
            ddr_write(axi.wr_addr, w_data, w_strb);
            axi.wr_state = 2;
            axi.wr_delay = axi.wr_lat;
        }
        if (axi.wr_state == 2) {
            if (axi.wr_delay > 0) axi.wr_delay--;
            else axi.wr_state = 3;
        }
        if (b_hs) axi.wr_state = 0;

        if (top->test_finish) {
            uint8_t code = top->test_code;
            if (code == 0) { fprintf(stderr, "\nZYNQ SOC: FINISH PASS (cycles=%llu)\n", (unsigned long long)cyc); exit_code = 0; }
            else if (code == 1) { fprintf(stderr, "\nZYNQ SOC: FINISH FAIL (cycles=%llu)\n", (unsigned long long)cyc); exit_code = 1; }
            else { fprintf(stderr, "\nZYNQ SOC: FINISH SHUTDOWN (cycles=%llu)\n", (unsigned long long)cyc); exit_code = 0; }
            done = true;
        }
    }

    if (!done) {
        fprintf(stderr, "\nZYNQ SOC: TIMEOUT after %llu cycles, pc=%08x\n",
                (unsigned long long)cyc, top->dbg_pc);
        exit_code = 3;
    }
    {
        uint32_t ms = top->rv_soc_zynq__DOT__u_core__DOT__u_csr__DOT__mscratch_q;
        fprintf(stderr, "CSR mscratch=%08x mtvec=%08x mepc=%08x mcause=%08x\n",
                ms,
                top->rv_soc_zynq__DOT__u_core__DOT__u_csr__DOT__mtvec_q,
                top->rv_soc_zynq__DOT__u_core__DOT__u_csr__DOT__mepc_q,
                top->rv_soc_zynq__DOT__u_core__DOT__u_csr__DOT__mcause_q);
        fprintf(stderr, "CSR stvec=%08x sepc=%08x scause=%08x stval=%08x mtval=%08x\n",
                top->rv_soc_zynq__DOT__u_core__DOT__u_csr__DOT__stvec_q,
                top->rv_soc_zynq__DOT__u_core__DOT__u_csr__DOT__sepc_q,
                top->rv_soc_zynq__DOT__u_core__DOT__u_csr__DOT__scause_q,
                top->rv_soc_zynq__DOT__u_core__DOT__u_csr__DOT__stval_q,
                top->rv_soc_zynq__DOT__u_core__DOT__u_csr__DOT__mtval_q);
    }
    fflush(stdout);
    if (!dump_path.empty()) {
        FILE* f = fopen(dump_path.c_str(), "wb");
        if (f) { fwrite(ddr.data(), 1, ddr.size(), f); fclose(f); }
    }
    delete top;
    return exit_code;
}
