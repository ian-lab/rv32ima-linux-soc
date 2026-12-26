/* main.c - PS-side loader for the MicroZus-20 RV32IMA Linux SoC.
 *
 * Runs on the Cortex-A9 (PS) after FSBL / JTAG download:
 *   1. initializes PS UART1 (onboard CP2102, MIO 48/49) for log output
 *   2. copies the packed RISC-V images (OpenSBI, Linux, initrd, DTB) from
 *      the embedded blob into PS DDR at 0x1000_0000.. (== PL HP0 AXI
 *      addresses; RISC-V 0x8000_0000 maps to DDR 0x1000_0000)
 *   3. writes the "RVGO" gate word to DDR 0x11FF_FF00 (RISC-V 0x81FF_FF00,
 *      an uncached window polled by the PL boot ROM) to release the core
 *   4. parks, leaving progress markers in low OCM for the debugger
 *
 * No PS->PL GP0 (AXI-Lite control) transaction is issued: on this board a
 * GP0 access from the A9 has been observed to wedge the core, and the
 * boot flow no longer needs it (the RISC-V core auto-starts and waits for
 * the DDR gate word instead).
 *
 * The RISC-V console (16550A in PL) is on the external USB-TTL attached to
 * the MicroZus JM1 header: R19 (JM1-9) = uart_tx -> USB-TTL RXD,
 * T19 (JM1-10) = uart_rx <- USB-TTL TXD, GND = JM1-12 (115200 8N1).
 * The loader itself runs from DDR 0x1800_0000 so that the RISC-V images
 * written at 0x1000_0000 cannot overwrite it.
 */
typedef unsigned int  u32;
typedef unsigned char u8;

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

/* ---- RISC-V boot gate (PS DDR word, polled uncached by the boot ROM) ----
 * RISC-V 0x81FF_FF00 == PS DDR / HP0 AXI address 0x11FF_FF00. */
#define GATE_ADDR         0x11FFFF00u
#define GATE_START        0x52564C44u  /* "RVLD": loader started (fresh boot) */
#define GATE_MAGIC        0x474F5652u  /* "RVGO" (bytes R V G O) */

/* ---- OCM progress mirror (low OCM 0x0002_FFE8.., read by xsdb) ----
 * The loader never touches the PL GP0 aperture; it only writes plain OCM
 * so the debugger can follow progress without halting the A9.
 *   0x11 = loader running (about to copy images)
 *   0x22 = all images copied to DDR
 *   0x33 = gate word written (RISC-V core released)
 *   0xEE = bad image blob magic */
#define OCM_STAGE_ADDR    0x0002FFE8u
#define OCM_STAT_ADDR     0x0002FFECu  /* reserved / unused (0) */
#define STAGE_START       0x00000011u
#define STAGE_COPIED      0x00000022u
#define STAGE_GO          0x00000033u
#define STAGE_BAD_BLOB    0x000000EEu

extern const u8 rv_blob_start[];
extern const u8 rv_blob_end[];

static void uart_init(void)
{
    UART_CR = 0x00000000u;          /* disable TX/RX */
    UART_BAUDGEN = 124;             /* 100 MHz / (124 * (6+1)) = 115207 baud */
    UART_BAUDDIV = 6;
    UART_CR = 0x00000003u;          /* TXRST | RXRST */
    UART_MR = 0x00000020u;          /* 8N1, no parity, normal mode */
    UART_RXWM = 0x08u;
    UART_RXTOUT = 0x01u;
    UART_IDR = 0x00000FFFu;         /* no interrupts (polled) */
    UART_CR = 0x00000014u;          /* TX_EN | RX_EN */
}

static void putc(char c)
{
    while (UART_SR & UART_SR_TXFULL)
        ;
    UART_FIFO = (u32)(u8)c;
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

static u32 rd32(const u8 *p)
{
    return (u32)p[0] | ((u32)p[1] << 8) | ((u32)p[2] << 16) | ((u32)p[3] << 24);
}

static void copy_seg(u32 dst, const u8 *src, u32 size)
{
    volatile u32 *d = (volatile u32 *)dst;
    const u8 *s = src;
    u32 i, n = (size + 3u) >> 2;
    for (i = 0; i < n; i++) {
        d[i] = rd32(s + (i << 2));
    }
}

static void dsb(void)
{
    __asm__ volatile("dsb" ::: "memory");
}

int main(void)
{
    const u8 *blob = rv_blob_start;
    volatile u32 *ocm_stage = (volatile u32 *)OCM_STAGE_ADDR;
    volatile u32 *ocm_stat = (volatile u32 *)OCM_STAT_ADDR;
    u32 magic, count, i;

    ocm_stage[0] = 0u;
    ocm_stat[0] = 0u;

    uart_init();
    puts("\r\n[PS] MicroZus-20 RV32IMA loader\r\n");
    puts("[PS] blob size = ");
    putdec((u32)(rv_blob_end - rv_blob_start));
    puts(" bytes\r\n");

    magic = rd32(blob);
    if (magic != 0x4D495652u) {     /* "RVIM" little-endian */
        puts("[PS] ERROR: bad image blob magic 0x");
        puthex(magic);
        puts("\r\n");
        ocm_stage[0] = STAGE_BAD_BLOB;
        for (;;)
            ;
    }
    count = rd32(blob + 8);

    ocm_stage[0] = STAGE_START;
    puts("[PS] copying ");
    putdec(count);
    puts(" images to DDR 0x1000_0000..\r\n");

    /* Two-phase boot gate: signal "loader started" before touching DDR so a
     * stale RVGO word from a previous run can never release the core early. */
    *(volatile u32 *)GATE_ADDR = GATE_START;
    dsb();

    for (i = 0; i < count; i++) {
        const u8 *e = blob + 16 + i * 12;
        u32 dst = rd32(e);
        u32 off = rd32(e + 4);
        u32 size = rd32(e + 8);
        puts("     -> 0x");
        puthex(dst);
        puts("  ");
        putdec(size);
        puts(" bytes\r\n");
        copy_seg(dst, blob + off, size);
    }
    dsb();
    ocm_stage[0] = STAGE_COPIED;

    /* Release the RISC-V core: the boot ROM polls this word (uncached)
     * and jumps to OpenSBI at 0x8000_0000 once it reads the magic. */
    puts("[PS] writing RVGO gate word\r\n");
    *(volatile u32 *)GATE_ADDR = GATE_MAGIC;
    dsb();
    ocm_stage[0] = STAGE_GO;
    puts("[PS] done - RISC-V core released, see the JM1 USB-TTL console\r\n");

    for (;;)
        ;
}
