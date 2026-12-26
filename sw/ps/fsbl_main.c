/* fsbl_main.c - minimal first-stage loader running from OCM on the PS.
 *
 * No SD card is required: after the bitstream is programmed over JTAG, xsdb
 * downloads this ELF to the Cortex-A9 (OCM is always accessible) and runs it.
 * It performs the same steps as a Xilinx FSBL:
 *   1. ps7_init()          - PLL/clock/MIO/DDR controller calibration
 *   2. ps7_post_config()   - release FPGA output resets, enable level shifters
 *                            and AFI0 32-bit mode (required for HP0!)
 *   3. initializes PS UART1 (onboard CP2102, MIO48/49) for status logging
 *   4. writes a ready magic to the end of OCM and parks
 *
 * xsdb then stops the CPU, downloads rv_loader.elf to DDR 0x1800_0000 and
 * continues it; the loader copies the RISC-V images to DDR 0x1000_0000 and
 * releases the RISC-V core.
 */
typedef unsigned int u32;

#include "ps7_init.h"

/* ---- PS UART1 (Zynq UARTPS, 100 MHz ref clock) ---- */
#define UART1_BASE        0xE0001000u
#define UART_CR           (*(volatile u32 *)(UART1_BASE + 0x00))
#define UART_MR           (*(volatile u32 *)(UART1_BASE + 0x04))
#define UART_IDR          (*(volatile u32 *)(UART1_BASE + 0x0C))
#define UART_BAUDGEN      (*(volatile u32 *)(UART1_BASE + 0x18))
#define UART_RXTOUT       (*(volatile u32 *)(UART1_BASE + 0x1C))
#define UART_RXWM         (*(volatile u32 *)(UART1_BASE + 0x20))
#define UART_SR           (*(volatile u32 *)(UART1_BASE + 0x2C))
#define UART_FIFO         (*(volatile u32 *)(UART1_BASE + 0x30))
#define UART_BAUDDIV      (*(volatile u32 *)(UART1_BASE + 0x34))
#define UART_SR_TXFULL    0x00000010u

/* Fixed handshake words at the end of the low OCM (Zynq OCM: only 192 KB,
 * 0x0000_0000..0x0002_FFFF, is mapped at the low address; the remaining
 * 64 KB lives at 0xFFFF_0000. Stack top is 0x2F000). */
#define FSBL_MAGIC_ADDR   0x0002FFE0u
#define FSBL_RESULT_ADDR  0x0002FFE4u
#define FSBL_MAGIC        0x52564653u   /* "RVFS" */

static void uart_init(void)
{
    UART_CR = 0x00000000u;
    UART_BAUDGEN = 124;             /* 100 MHz / (124 * (6+1)) = 115207 baud */
    UART_BAUDDIV = 6;
    UART_CR = 0x00000003u;          /* TXRST | RXRST */
    UART_MR = 0x00000020u;          /* 8N1, no parity */
    UART_RXWM = 0x08u;
    UART_RXTOUT = 0x01u;
    UART_IDR = 0x00000FFFu;
    UART_CR = 0x00000014u;          /* TX_EN | RX_EN */
}

static void putc(char c)
{
    while (UART_SR & UART_SR_TXFULL)
        ;
    UART_FIFO = (u32)(unsigned char)c;
}

static void puts(const char *s)
{
    while (*s)
        putc(*s++);
}

static void puthex(u32 v)
{
    static const char hex[] = "0123456789abcdef";
    int i;
    for (i = 28; i >= 0; i -= 4)
        putc(hex[(v >> i) & 0xFu]);
}

static void putdec(u32 v)
{
    char buf[12];
    int n = 0;
    if (v == 0) {
        putc('0');
        return;
    }
    while (v) {
        buf[n++] = (char)('0' + (v % 10u));
        v /= 10u;
    }
    while (n)
        putc(buf[--n]);
}

int main(void)
{
    volatile u32 *magic = (volatile u32 *)FSBL_MAGIC_ADDR;
    volatile u32 *result = (volatile u32 *)FSBL_RESULT_ADDR;
    int ret, ret2;

    magic[0] = 0u;
    result[0] = 0xFFFFFFFFu;

    ret = ps7_init();               /* DDR calibration, clocks, MIO */
    ret2 = ps7_post_config();       /* release FPGA resets / AFI0 32-bit / level shifters */

    /* Keep the FCLK0 output enabled: FPGA0_CLK_CTRL.CLKACT0 is bit0 of
     * 0xF8000178 and is active-low ("set-to-disable", cf. Linux
     * clk_register_gate(..., CLK_GATE_SET_TO_DISABLE) in clkc.c): bit0 = 0
     * means the clock is running, bit0 = 1 disables FCLK_CLK0 and with it
     * the whole PL (RISC-V core, cache, UART, GP0 slave).  Vivado's ps7_init
     * only programs the FCLK0 mux/dividers at 0xF8000170, leaving this bit
     * at its reset value 0 (enabled); clear it explicitly so a stale 1 can
     * never kill the PL clock. */
    *(volatile u32 *)0xF8000008u = 0xDF0Du;   /* SLCR_UNLOCK */
    *(volatile u32 *)0xF8000178u =
        *(volatile u32 *)0xF8000178u & ~0x1u; /* FCLK0 CLKACT0 = 0 (run) */
    *(volatile u32 *)0xF8000004u = 0x767Bu;   /* SLCR_LOCK */

    uart_init();
    puts("\r\n[FSBL] ps7_init() = ");
    putdec((u32)ret);
    puts("  ps7_post_config() = ");
    putdec((u32)ret2);
    puts("\r\n");
    puts("[FSBL] FPGA_RST_CTRL = 0x");
    puthex(*(volatile u32 *)0xF8000240u);
    puts("  LVL_SHFTR_EN = 0x");
    puthex(*(volatile u32 *)0xF8000900u);
    puts("  FCLK0_CLKACT(0x178) = 0x");
    puthex(*(volatile u32 *)0xF8000178u);
    puts("\r\n");

    result[0] = (u32)ret;
    if (ret == 0) {
        puts("[FSBL] DDR ready, waiting for loader via JTAG\r\n");
        magic[0] = FSBL_MAGIC;
    } else {
        puts("[FSBL] ERROR: ps7_init failed\r\n");
    }

    for (;;)
        ;
}
