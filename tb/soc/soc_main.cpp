// soc_main.cpp - Verilator testbench for rv_soc
// Loads OpenSBI / Linux kernel / DTB (or a bare-metal binary) into the 32 MB
// RAM model, feeds UART TX to stdout/log, and optionally forwards stdin to
// UART RX.
#include "Vrv_soc.h"
#include "verilated.h"

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include <deque>
#include <unistd.h>
#include <poll.h>

static const uint32_t RAM_BASE = 0x80000000u;
static const uint32_t RAM_SIZE = 0x02000000u; // 32 MB

static uint64_t max_cycles = 50000000ull;
static bool     trace      = false;
static bool     dbg_trap   = false;
static bool     use_stdin  = false;
static uint64_t trace_left = 200000;
static uint64_t trace_start = 0;
static uint32_t fdt_addr   = 0x81F00000u;
static FILE*    log_fp       = nullptr;
static std::vector<uint32_t> dump_addrs;
static bool     ring_en    = false;
static uint64_t stop_ill_after = 0;
static uint32_t ring_buf[1024];
static uint64_t ring_idx   = 0;

static std::deque<uint8_t> rxq;
static uint64_t rx_next_cyc = 0;

static void emit_char(uint8_t c)
{
    fputc(c, stdout);
    fflush(stdout);
    if (log_fp) {
        fputc(c, log_fp);
        if (c == '\n') fflush(log_fp);
    }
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

int main(int argc, char** argv)
{
    Verilated::commandArgs(argc, argv);

    std::string bios_path, kernel_path, dtb_path, bin_path, rom_path, log_path;
    std::string initrd_path;
    uint32_t bin_addr = RAM_BASE;
    uint32_t kernel_addr = 0x80400000u;
    uint32_t initrd_addr = 0x81900000u;
    for (int i = 1; i < argc; i++) {
        std::string a = argv[i];
        if (a == "+trace") trace = true;
        if (a == "+ring") ring_en = true;
        else if (a.rfind("+stop_ill_after=", 0) == 0) stop_ill_after = strtoull(a.c_str() + 16, nullptr, 0);
        else if (a == "+dbg_trap") dbg_trap = true;
        else if (a == "+stdin") use_stdin = true;
        else if (a.rfind("+bios=", 0) == 0) bios_path = a.substr(6);
        else if (a.rfind("+kernel=", 0) == 0) kernel_path = a.substr(8);
        else if (a.rfind("+dtb=", 0) == 0) dtb_path = a.substr(5);
        else if (a.rfind("+bin=", 0) == 0) bin_path = a.substr(5);
        else if (a.rfind("+bin_addr=", 0) == 0) bin_addr = (uint32_t)strtoul(a.c_str() + 10, nullptr, 0);
        else if (a.rfind("+initrd=", 0) == 0) initrd_path = a.substr(8);
        else if (a.rfind("+initrd_addr=", 0) == 0) initrd_addr = (uint32_t)strtoul(a.c_str() + 13, nullptr, 0);
        else if (a.rfind("+kernel_addr=", 0) == 0) kernel_addr = (uint32_t)strtoul(a.c_str() + 13, nullptr, 0);
        else if (a.rfind("+rom=", 0) == 0) rom_path = a.substr(5);
        else if (a.rfind("+log=", 0) == 0) log_path = a.substr(5);
        else if (a.rfind("+dtb_addr=", 0) == 0) fdt_addr = (uint32_t)strtoul(a.c_str() + 10, nullptr, 0);
        else if (a.rfind("+max_cycles=", 0) == 0) max_cycles = strtoull(a.c_str() + 12, nullptr, 0);
        else if (a.rfind("+trace_left=", 0) == 0) trace_left = strtoull(a.c_str() + 12, nullptr, 0);
        else if (a.rfind("+trace_start=", 0) == 0) trace_start = strtoull(a.c_str() + 13, nullptr, 0);
        else if (a.rfind("+dump=", 0) == 0) {
            std::string list = a.substr(6);
            size_t p = 0;
            while (p < list.size()) {
                size_t q = list.find(',', p);
                if (q == std::string::npos) q = list.size();
                dump_addrs.push_back((uint32_t)strtoul(list.substr(p, q - p).c_str(), nullptr, 0));
                p = q + 1;
            }
        }
    }
    if (log_path.size()) {
        log_fp = fopen(log_path.c_str(), "wb");
        if (!log_fp) { fprintf(stderr, "ERROR: cannot open log %s\n", log_path.c_str()); return 2; }
    }

    Vrv_soc* top = new Vrv_soc;
    top->clk = 0;
    top->rst = 1;
    top->uart_rx_vld = 0;
    top->uart_rx_data = 0;
    top->eval();

    // Helper: load a file into RAM at a physical address (direct array access)
    auto load_ram = [&](const std::string& path, uint32_t addr) -> bool {
        if (path.empty()) return true;
        FILE* f = fopen(path.c_str(), "rb");
        if (!f) { fprintf(stderr, "ERROR: cannot open %s\n", path.c_str()); return false; }
        if (addr < RAM_BASE || addr >= RAM_BASE + RAM_SIZE) {
            fprintf(stderr, "ERROR: load address %08x out of RAM\n", addr);
            fclose(f); return false;
        }
        uint32_t off = addr - RAM_BASE;
        size_t max = RAM_SIZE - off;
        uint8_t* dst = (uint8_t*)&top->rv_soc__DOT__ram[0] + off;
        size_t n = fread(dst, 1, max, f);
        fclose(f);
        fprintf(stderr, "LOAD %s @ 0x%08x (%zu bytes)\n", path.c_str(), addr, n);
        return true;
    };
    auto load_rom = [&](const std::string& path) -> bool {
        if (path.empty()) return true;
        FILE* f = fopen(path.c_str(), "rb");
        if (!f) { fprintf(stderr, "ERROR: cannot open %s\n", path.c_str()); return false; }
        size_t n = fread(&top->rv_soc__DOT__rom[0], 1, 65536, f);
        fclose(f);
        fprintf(stderr, "LOAD %s @ 0x00000000 (%zu bytes)\n", path.c_str(), n);
        return true;
    };

    if (!load_rom(rom_path)) return 2;
    if (!load_ram(bios_path, RAM_BASE)) return 2;
    if (!load_ram(bin_path, bin_addr)) return 2;
    if (!load_ram(dtb_path, fdt_addr)) return 2;
    if (!load_ram(kernel_path, kernel_addr)) return 2;
    if (!load_ram(initrd_path, initrd_addr)) return 2;

    // Reset for 8 cycles
    for (int i = 0; i < 8; i++) {
        top->clk = 0; top->eval();
        top->clk = 1; top->eval();
    }
    top->rst = 0;

    bool done = false;
    bool stopped_ill = false;
    int exit_code = 3; // timeout default
    uint64_t cyc = 0;

    for (cyc = 0; cyc < max_cycles && !done; cyc++) {
        top->clk = 0;
        top->eval();
        if (ring_en) { ring_buf[ring_idx & 1023] = top->dbg_pc; ring_idx++; }

        if (use_stdin && (cyc & 0xFF) == 0) poll_stdin();

        bool feed = false;
        if (!rxq.empty() && cyc >= rx_next_cyc) {
            top->uart_rx_vld = 1;
            top->uart_rx_data = rxq.front();
            feed = true;
        } else {
            top->uart_rx_vld = 0;
        }

        if (trace && cyc >= trace_start && cyc < trace_start + trace_left) {
            fprintf(stderr, "[%llu] pc=%08x trap=%d\n",
                    (unsigned long long)cyc, top->dbg_pc, top->dbg_trap);
        }
        if (dbg_trap && top->rv_soc__DOT__u_core__DOT__trap_taken) {
            fprintf(stderr, "TRAP cyc=%llu pc=%08x code=%x irq=%d to_s=%d mcause=%08x mepc=%08x\n",
                    (unsigned long long)cyc, top->dbg_pc,
                    top->rv_soc__DOT__u_core__DOT__trap_code,
                    top->rv_soc__DOT__u_core__DOT__trap_irq,
                    top->rv_soc__DOT__u_core__DOT__trap_to_s,
                    top->rv_soc__DOT__u_core__DOT__u_csr__DOT__mcause_q,
                    top->rv_soc__DOT__u_core__DOT__u_csr__DOT__mepc_q);
        }

        top->clk = 1;
        top->eval();

        if (feed) { rxq.pop_front(); rx_next_cyc = cyc + 2048; }

        if (top->uart_tx_vld) emit_char(top->uart_tx_data);

        if (stop_ill_after && cyc >= stop_ill_after &&
            top->rv_soc__DOT__u_core__DOT__trap_taken &&
            !top->rv_soc__DOT__u_core__DOT__trap_irq &&
            top->rv_soc__DOT__u_core__DOT__trap_code == 2) {
            fprintf(stderr, "\nSOC: STOP illegal insn at cyc=%llu pc=%08x\n",
                    (unsigned long long)cyc, top->dbg_pc);
            fprintf(stderr, "STOP m_pc=%08x m_tval=%08x m_cause=%x priv=%x satp=%08x sstatus=%08x ex_instr=%08x\n",
                    top->rv_soc__DOT__u_core__DOT__m_pc,
                    top->rv_soc__DOT__u_core__DOT__m_tval,
                    top->rv_soc__DOT__u_core__DOT__m_cause,
                    top->rv_soc__DOT__u_core__DOT__priv,
                    top->rv_soc__DOT__u_core__DOT__u_csr__DOT__satp_q,
                    top->rv_soc__DOT__u_core__DOT__u_csr__DOT__mstatus_q,
                    top->rv_soc__DOT__u_core__DOT__ex_instr);
            for (int ii = 0; ii < 8; ii++) {
                uint32_t v = (top->rv_soc__DOT__u_core__DOT__itlb_valid >> ii) & 1;
                if (!v) continue;
                fprintf(stderr, "ITLB[%d] super=%d vpn=%05x asid=%03x ppn=%06x u=%d x=%d g=%d\n", ii,
                        (top->rv_soc__DOT__u_core__DOT__itlb_super >> ii) & 1,
                        top->rv_soc__DOT__u_core__DOT__itlb_vpn[ii],
                        top->rv_soc__DOT__u_core__DOT__itlb_asid[ii],
                        top->rv_soc__DOT__u_core__DOT__itlb_ppn[ii],
                        (top->rv_soc__DOT__u_core__DOT__itlb_u >> ii) & 1,
                        (top->rv_soc__DOT__u_core__DOT__itlb_x >> ii) & 1,
                        (top->rv_soc__DOT__u_core__DOT__itlb_g >> ii) & 1);
            }
            uint32_t satp = top->rv_soc__DOT__u_core__DOT__u_csr__DOT__satp_q;
            uint32_t root_pa = (satp & 0x3fffff) << 12;
            fprintf(stderr, "PTE root=%08x L1[0x300]=%08x L1[0x255]=%08x\n", root_pa,
                    top->rv_soc__DOT__ram[((root_pa + 0x300 * 4) - RAM_BASE) >> 2],
                    top->rv_soc__DOT__ram[((root_pa + 0x255 * 4) - RAM_BASE) >> 2]);
            stopped_ill = true;
            done = true;
            exit_code = 4;
        }

        if (top->test_finish) {
            uint8_t code = top->test_code;
            if (code == 0) { fprintf(stderr, "\nSOC: FINISH PASS (cycles=%llu)\n", (unsigned long long)cyc); exit_code = 0; }
            else if (code == 1) { fprintf(stderr, "\nSOC: FINISH FAIL (cycles=%llu)\n", (unsigned long long)cyc); exit_code = 1; }
            else { fprintf(stderr, "\nSOC: FINISH RESET/SHUTDOWN (cycles=%llu)\n", (unsigned long long)cyc); exit_code = 0; }
            done = true;
        }
    }

    if (!done) {
        fprintf(stderr, "\nSOC: TIMEOUT after %llu cycles, pc=%08x\n",
                (unsigned long long)cyc, top->dbg_pc);
        exit_code = 3;
    } else if (stopped_ill) {
        fprintf(stderr, "SOC: stopped at illegal instruction, pc=%08x\n", top->dbg_pc);
    }
    if (ring_en) {
        uint64_t n = ring_idx < 1024 ? ring_idx : 1024;
        fprintf(stderr, "RING last %llu PCs:\n", (unsigned long long)n);
        for (uint64_t i = ring_idx - n; i < ring_idx; i++)
            fprintf(stderr, "  [%llu] %08x\n", (unsigned long long)i,
                    ring_buf[i & 1023]);
    }
    {
        uint32_t ms = top->rv_soc__DOT__u_core__DOT__u_csr__DOT__mscratch_q;
        fprintf(stderr, "CSR mscratch=%08x mtvec=%08x mepc=%08x mcause=%08x\n",
                ms,
                top->rv_soc__DOT__u_core__DOT__u_csr__DOT__mtvec_q,
                top->rv_soc__DOT__u_core__DOT__u_csr__DOT__mepc_q,
                top->rv_soc__DOT__u_core__DOT__u_csr__DOT__mcause_q);
        fprintf(stderr, "CSR stvec=%08x sepc=%08x scause=%08x stval=%08x mtval=%08x\n",
                top->rv_soc__DOT__u_core__DOT__u_csr__DOT__stvec_q,
                top->rv_soc__DOT__u_core__DOT__u_csr__DOT__sepc_q,
                top->rv_soc__DOT__u_core__DOT__u_csr__DOT__scause_q,
                top->rv_soc__DOT__u_core__DOT__u_csr__DOT__stval_q,
                top->rv_soc__DOT__u_core__DOT__u_csr__DOT__mtval_q);
        if (ms >= RAM_BASE && ms < RAM_BASE + RAM_SIZE - 16) {
            uint32_t idx = (ms - RAM_BASE) >> 2;
            fprintf(stderr, "SCRATCH [%08x]: %08x %08x %08x %08x\n", ms,
                    top->rv_soc__DOT__ram[idx], top->rv_soc__DOT__ram[idx + 1],
                    top->rv_soc__DOT__ram[idx + 2], top->rv_soc__DOT__ram[idx + 3]);
        }
    }
    for (uint32_t a : dump_addrs) {
        if (a >= RAM_BASE && a < RAM_BASE + RAM_SIZE - 4) {
            uint32_t idx = (a - RAM_BASE) >> 2;
            fprintf(stderr, "DUMP [%08x] = %08x\n", a, top->rv_soc__DOT__ram[idx]);
        }
    }
    fflush(stdout);
    if (log_fp) fclose(log_fp);
    delete top;
    return exit_code;
}
