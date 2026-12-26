// sim_main.cpp - Verilator testbench for rv_core
// Memory model: flat 1MB RAM at 0x80000000, combinational read, write on posedge.
// Test devices (word stores):
//   0x8000F000  tohost   : 1 = PASS, other = FAIL code, simulation ends
//   0x8000F004  putchar  : print low byte to stdout
//   0x8000F008  mtimecmp : 64-bit compare value (lo at +8, hi at +C)
//   0x8000F010  irq_msip : drive irq_msip level (bit0)
//   0x8000F014  irq_meip : drive irq_meip level (bit0)
//   0x8000F018  irq_seip : drive irq_seip level (bit0)
#include "Vrv_core.h"
#include "verilated.h"

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>

static const uint32_t MEM_BASE = 0x80000000u;
static const uint32_t MEM_SIZE = 0x00100000u; // 1 MB
static uint8_t  mem[MEM_SIZE];

static uint64_t mtime    = 0;
static uint64_t mtimecmp = ~0ull;
static bool     trace    = false;
static uint64_t max_cycles = 2000000;

static inline uint32_t mem_read32(uint32_t addr)
{
    uint32_t off = addr - MEM_BASE;
    if (off > MEM_SIZE - 4) return 0u;
    return (uint32_t)mem[off] |
           ((uint32_t)mem[off + 1] << 8) |
           ((uint32_t)mem[off + 2] << 16) |
           ((uint32_t)mem[off + 3] << 24);
}

static inline void mem_write(uint32_t addr, uint32_t data, uint8_t be)
{
    uint32_t off = (addr & ~3u) - MEM_BASE;
    if (off > MEM_SIZE - 4) return;
    for (int i = 0; i < 4; i++) {
        if (be & (1u << i)) mem[off + i] = (uint8_t)(data >> (8 * i));
    }
}

int main(int argc, char** argv)
{
    Verilated::commandArgs(argc, argv);

    std::string bin_path;
    for (int i = 1; i < argc; i++) {
        std::string a = argv[i];
        if (a == "+trace") trace = true;
        else if (a.rfind("+bin=", 0) == 0) bin_path = a.substr(5);
        else if (a.rfind("+max_cycles=", 0) == 0) max_cycles = strtoull(a.c_str() + 12, nullptr, 0);
    }
    if (bin_path.empty()) {
        fprintf(stderr, "ERROR: +bin=<test.bin> required\n");
        return 2;
    }
    memset(mem, 0, sizeof(mem));
    FILE* f = fopen(bin_path.c_str(), "rb");
    if (!f) { fprintf(stderr, "ERROR: cannot open %s\n", bin_path.c_str()); return 2; }
    size_t n = fread(mem, 1, sizeof(mem), f);
    fclose(f);
    if (n == 0) { fprintf(stderr, "ERROR: empty binary\n"); return 2; }

    Vrv_core* top = new Vrv_core;
    top->clk       = 0;
    top->rst       = 1;
    top->imem_rdata = 0;
    top->dmem_rdata = 0;
    top->irq_msip  = 0;
    top->irq_mtip  = 0;
    top->irq_meip  = 0;
    top->irq_seip  = 0;
    top->mtime_i   = 0;

    // Reset for 4 cycles
    for (int i = 0; i < 4; i++) {
        top->clk = 0; top->eval();
        top->clk = 1; top->eval();
    }
    top->rst = 0;

    bool done = false;
    int exit_code = 3; // timeout default

    for (uint64_t cyc = 0; cyc < max_cycles && !done; cyc++) {
        // Low phase: settle combinational paths with memory data
        top->clk = 0;
        top->eval();
        top->mtime_i    = mtime;
        top->irq_mtip   = (mtime >= mtimecmp) ? 1 : 0;
        top->imem_rdata = mem_read32(top->imem_addr);
        top->dmem_rdata = mem_read32(top->dmem_addr & ~3u);
        top->eval();
        // One more settle in case outputs depended on new inputs (they do not, but be safe)
        top->imem_rdata = mem_read32(top->imem_addr);
        top->dmem_rdata = mem_read32(top->dmem_addr & ~3u);
        top->eval();

        uint32_t waddr = top->dmem_addr;
        uint32_t wdata = top->dmem_wdata;
        uint8_t  wbe   = top->dmem_be;
        bool     we    = top->dmem_we != 0;

        if (trace) {
            printf("[%8llu] pc=%08x %s\n", (unsigned long long)cyc, top->dbg_pc,
                   top->dbg_trap ? "TRAP" : "");
        }

        // Posedge
        top->clk = 1;
        top->eval();

        // Commit memory write (after posedge, visible next cycle)
        if (we) {
            if (waddr >= 0x8000F000u && waddr < 0x8000F100u) {
                if (waddr == 0x8000F000u) {
                    if (wdata == 1) {
                        printf("RESULT: PASS (cycles=%llu)\n", (unsigned long long)cyc);
                        exit_code = 0;
                    } else {
                        printf("RESULT: FAIL code=0x%08x (cycles=%llu)\n", wdata,
                               (unsigned long long)cyc);
                        exit_code = 1;
                    }
                    done = true;
                } else if (waddr == 0x8000F004u) {
                    putchar((int)(wdata & 0xFF));
                    fflush(stdout);
                } else if (waddr == 0x8000F008u) {
                    mtimecmp = (mtimecmp & 0xFFFFFFFF00000000ull) | (uint64_t)wdata;
                } else if (waddr == 0x8000F00Cu) {
                    mtimecmp = (mtimecmp & 0x00000000FFFFFFFFull) | ((uint64_t)wdata << 32);
                } else if (waddr == 0x8000F010u) {
                    top->irq_msip = wdata & 1;
                } else if (waddr == 0x8000F014u) {
                    top->irq_meip = wdata & 1;
                } else if (waddr == 0x8000F018u) {
                    top->irq_seip = wdata & 1;
                }
            } else {
                mem_write(waddr, wdata, wbe);
            }
        }
        mtime++;
    }

    if (!done) {
        printf("RESULT: FAIL timeout (pc=%08x, cycles=%llu)\n", top->dbg_pc,
               (unsigned long long)max_cycles);
        exit_code = 3;
    }
    delete top;
    return exit_code;
}
