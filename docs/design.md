# 自研 RV32IMA Linux SoC 设计文档

> **署名声明：本项目全部由 AI 完成。** 架构设计、RTL 实现、软件栈适配、FPGA 工程、脚本、本文档及全部调试与性能收敛工作均由 AI 自主完成；人类仅提供目标硬件平台、工具链环境与必要的操作授权。

| 项目 | 内容 |
|---|---|
| 实现方式 | **全部由 AI 完成** |
| 许可证 | MIT（见 `LICENSE`；Xilinx 生成文件与第三方工具链遵循各自上游许可） |
| 文档版本 | 2.0（2026-12-26，完整重构版） |
| 当前目标板 | MicroZus-20（XC7Z020-2CLG400I，Zynq-7000，PL 85K LC + PS 双核 Cortex-A9 + 1 GB DDR3） |
| 设计目标 | 以尽可能少的逻辑资源实现一颗可运行 Linux 的自研 RV32IMA 处理器与最小 SoC |
| 当前工作点 | 38.095238 MHz｜RV32IMA + Sv32 + PMP｜32 KB D-cache｜Linux 6.1.44 + OpenSBI 1.2 + musl/busybox |
| 验证状态 | 核心裸机 11/11、Zynq 仿真 3/3、Linux 端到端仿真、实板全量 `demo` 连续两次 PASS |
| 代码仓库 | `riscv-linux-soc/`（RTL、软件、FPGA 工程、脚本、本文档） |

> 本文件以**当前最终实现**为主线组织；早期平台探索、设计权衡、负结果与板级问题根因归档于第 9 章与附录 A，便于按主题查阅而不干扰主线阅读。

---

## 目录

1. [项目概述与设计约束](#1-项目概述与设计约束)
2. [系统总体架构](#2-系统总体架构)
3. [RV32IMA 处理器核设计](#3-rv32ima-处理器核设计)
4. [SoC 与存储层次](#4-soc-与存储层次)
5. [软件栈与启动流程](#5-软件栈与启动流程)
6. [FPGA 实现与时序收敛](#6-fpga-实现与时序收敛)
7. [验证方法与结果](#7-验证方法与结果)
8. [操作手册](#8-操作手册)
9. [设计权衡、已知限制与问题归档](#9-设计权衡已知限制与问题归档)
- [附录 A：文件索引、性能演进与历史基线](#附录-a文件索引性能演进与历史基线)

---

## 1. 项目概述与设计约束

### 1.1 目标与约束

本项目从零设计一颗自研 RV32 处理器及配套最小 SoC，目标是**用尽可能少的资源启动完整 Linux 并进入交互式 shell**。仅参考 `wujian100_open` 的板级约束与工程流程，不复用其 E902 RTL。

- **指令集约束**：RV32IMA + Zicsr + Zifencei + Zicntr，无 C（压缩）/F/D/V；ilp32 软浮点。软件栈（OpenSBI、Linux、musl、busybox）全部按此 ISA 编译，禁止编译器自动插入压缩指令（`-mno-relax`）。
- **资源约束**：不使用 BRAM 作为缓存（缓存全部由分布式 RAM/LUT 实现），不使用软核 CPU，PS 仅作为加载器；当前 LUT 占 xc7z020 的 57.83%、FF 9.79%、BRAM 0、DSP 12。
- **启动约束**：无 SD 卡、无外部非易失存储启动链路，全部通过 JTAG 两段加载（Cortex-A9 FSBL → DDR loader → PL 门握手释放 RISC-V 核）。

### 1.2 平台演进

| 阶段 | 平台 | 状态 |
|---|---|---|
| P0 | QEMU `-M virt` 软件基线 | 完成（OpenSBI 1.2 + Linux 6.1.44 + musl 1.2.5 + busybox 7/7 验证） |
| P1–P2 | 零等待 Verilator 自研 SoC（最初目标 FMX7AR3B / XC7A200T） | 完成（核心 11/11、SoC 3/3、Linux 端到端 shell） |
| P3 | MicroZus-20（XC7Z020）移植 + I/D cache + AXI4 master | 完成并实板稳定运行 |
| 当前 | 性能收敛（radix-256 除法、posted 写缓冲、32 KB D-cache、乘法 2 拍流水、38.095 MHz） | 完成，实板全量 `demo` 闭环 |

最初目标为 FMX7AR3B（XC7A200T-FBG484，20 MHz 晶振，PSRAM/NOR 共享总线）；当前实际交付与验证平台为 **MicroZus-20（XC7Z020-2CLG400I）**。P0/P1/P2 历史记录见附录 A.4。

### 1.3 关键指标一览

| 类别 | 指标 | 当前值 |
|---|---|---|
| 频率 | PS `FCLK_CLK0` | **38.095238 MHz**（533.333/14 精确整分频） |
| 时序 | WNS / WHS / 失败端点 | **+0.151 ns / +0.065 ns / 0** |
| 资源 | LUT / FF / BRAM / DSP | 30,763（57.83%）/ 10,414（9.79%）/ 0 / 12 |
| 吞吐 | `rvbench` full（2.58–2.60 M simple-ops/s） | **1.233–1.239 s**（crc 0.701、sieve 0.344、matmul 0.127、divmod 0.060） |
| 内存 | `mmu_stress` full | 4.740–4.741 s，`PASS (errors=0)` |
| 实时 | `irq_lat` full | avg 1.790–1.800 ms，`missed=0` |

---

## 2. 系统总体架构

### 2.1 PS / PL 协同分工

Zynq-7000 的 PL 无法直接访问板载 QSPI/SD/DDR 控制器，故采用 **PS 加载镜像、PL 运行 RISC-V Linux** 的协同架构：

```
              JTAG (FTDI JTAG-HS2, 0403:6014)
                           │
              ┌────────────▼─────────────┐
              │  Cortex-A9 (PS)          │
              │  FSBL.elf (OCM)          │  ps7_init() / ps7_post_config()
              │  rv_loader.elf (DDR)     │  拷贝镜像 → 写 RVLD/RVGO 门
              └────────────┬─────────────┘
                           │ 物理 DDR 0x1000_0000.. + 门字 0x11FF_FF00
        ┌──────────────────┼──────────────────┐
        │                  │                  │
┌───────▼────────┐  ┌──────▼──────────┐  ┌─────▼──────────┐
│ M_AXI_GP0      │  │ S_AXI_HP0 (32b) │  │ FCLK_CLK0      │
│ AXI3→AXI4-Lite │  │ ← SmartConnect  │  │ 38.095238 MHz  │
│ (仅调试口)      │  │ ← rv_cache      │  │ → PL clk       │
└────────────────┘  └─────────────────┘  └────────────────┘
                           │
              ┌────────────▼─────────────┐
              │  PL: rv_zynq_top         │
              │  rv_axi_ctrl  rv_soc_zynq│
              │   ├─ rv_core (RV32IMA)   │
              │   ├─ rv_cache (I/D+AXI4) │
              │   ├─ CLINT/PLIC/16550    │
              │   └─ 4 KB Boot ROM       │
              └────────────┬─────────────┘
                           │ JM1 pin9/10 → CH340 (COM4)
                      RISC-V Linux 控制台
```

- **PL**：自研 RV32IMA 核 + SoC + I/D cache + AXI4 master（经 SmartConnect 接 PS `S_AXI_HP0`）；16550 UART 经 `rv_uart_phy` 串行器引出至 JM1 扩展口。
- **PS**：Cortex-A9 裸机两段加载器，不依赖 SD 卡；**不访问 PS→PL GP0 控制口**（启动链路完全去 GP0 化），仅通过自身 DDR 端口写启动门。
- **两个串口**：板载 CP2102（PS UART1，MIO48/49）输出 `[FSBL]` / `[PS]` 加载日志；外接 3.3 V CH340（COM4，JM1 pin9/10）为 RISC-V Linux 控制台。

### 2.2 地址空间映射

RISC-V 核使用 32 位物理地址，经 `rv_cache` 中的 `DDR_BASE = 0x1000_0000` 平移到 PS 物理 DDR 地址，使 RISC-V 的 `0x8000_0000` 对应物理 DDR `0x1000_0000`：

| RISC-V 地址 | 物理 DDR / PL 位置 | 内容 |
|---|---|---|
| `0x0000_0000` | PL 4 KB Boot ROM | `bootrom.mem`（291 B 有效载荷） |
| `0x0010_0000` | AXI | syscon / `sifive,test` |
| `0x0200_0000` | AXI | CLINT |
| `0x0C00_0000` | AXI | PLIC（UART IRQ 10） |
| `0x1000_0000` | AXI | 16550 UART（PL） |
| `0x8000_0000` | DDR `0x1000_0000` | OpenSBI `fw_jump.bin`（155,848 B） |
| `0x8040_0000` | DDR `0x1040_0000` | Linux `Image`（4,753,240 B） |
| `0x8190_0000` | DDR `0x1190_0000` | initramfs（1,160,384 B） |
| `0x81F0_0000` | DDR `0x11F0_0000` | DTB（1,647 B） |
| `0x81FF_FF00`–`0x81FF_FFFF` | DDR `0x11FF_FF00`–`0x11FF_FFFF` | **未缓存启动门窗口**（`sel_gate`，经 PTW 单拍通路访问） |
| — | PS AXI `0x43C0_0000` / 64 KB | `rv_axi_ctrl` 调试寄存器（启动链路不访问） |

PS 加载器链接在 DDR `0x1800_0000`，避开上述 `0x1000_0000..` 镜像区。启动门窗口位于 Linux 物理内存 28 MB（`0x8000_0000..0x81C0_0000`）之外，不干扰内核。

### 2.3 时钟与复位域

- 全 PL 单一时钟域：`FCLK_CLK0 = 38.095238 MHz`，由 PS7 的 DDR PLL 533.333 MHz 经 14 分频精确产生；`proc_sys_reset_0` 同步 `FCLK_RESET0_N` 得到 `rst_n`。
- `rv_clk_gate` 受 `core_start` 门控；`rv_zynq_top` 默认 `AUTO_START=1`，核随 PL 复位释放即从 Boot ROM 运行，不依赖 PS 写 GP0。
- **FCLK0 门控极性**：UG585 中 `0xF8000170` 是 mux/分频，真正门控在 `0xF8000178` bit0（CLKACT0，**set-to-disable：0=运行、1=关闭**）。`ps7_init` 不写该寄存器，复位值 0 即运行；`fsbl_main.c` 在 `ps7_post_config()` 后显式清 bit0 再锁回作为保险。
- **复位连接要点**：`proc_sys_reset_0` 中 `aux_reset_in` 为 **ACTIVE_LOW**（XCI `C_AUX_RESET_HIGH=0`），必须接 `const_one`；`mb_debug_sys_rst` 接 `const_zero`，`dcm_locked` 接 `const_one`。若 `aux_reset_in` 接 0，PL 将永久复位（详见 9.3）。

---

## 3. RV32IMA 处理器核设计

### 3.1 流水线结构

采用 **IF / EX / MEM 三级流水**（`rtl/core/rv_core.v`），而非最初设想的五级：三级结构在 38.095 MHz 下可收敛，且显著减少冲刷/前递/冒险控制逻辑与寄存器面积，符合"资源最少"约束。

| 级 | 职责 |
|---|---|
| IF | `pc` 直接驱动指令总线组合读；静态分支预测；顺序取指与预测目标选择 |
| EX | 组合译码、寄存器堆组合读（含 MEM→EX 前递）、ALU、分支/跳转判定与重定向、CSR 读写、异常检测、MUL 流水拍、DIV 启动 |
| MEM | 访存（组合读、时钟沿写）、load 对齐与扩展、AMO 读改写、CSR 写提交、陷阱/中断提交、mret/sret 提交、寄存器堆写回并前递给 EX |

- **精确异常与串行化**：CSR 访问、`mret`、`sret`、`fence.i`、`sfence.vma` 在 MEM 提交时冲刷流水并重定向到 `pc+4`；中断与异常同样在 MEM 提交。
- **停顿机制**：`ex_stall` 由 `ex_stall_div` 与 `ex_stall_mul` 逻辑或产生，用于冻结 IF/EX、排空 MEM；`mem_mmu_stall` 冻结全流水（页表遍历）；`if_mmu_stall` 保持 IF/EX、排空 MEM。
- **取指缺页精确性**：`i_fault_pending` 分支先把停在 EX 的指令正常推进至 MEM 提交，再把取指缺页注入 EX（保证顺序落入不可执行页时前一条指令的写回不丢失、预测跳转 JAL 的 `ra` 正确写入）；若 EX 正被多周期除法占用，用 `ifault_wait` 锁存脉冲待除法完成后注入。

### 3.2 分支预测与取指

IF 级组合译码取出的指令：**JAL 与向后条件分支**（目标 4 字节对齐）预测跳转，`pc` 直接取预测目标；EX 校验 `ex_redirect` 与 `ex_pred_taken`，预测正确 0 代价，误预测冲刷 EX 一拍。取指缺页等停顿路径同步按预测结果放行/抑制 ITLB walk。

裸机探针（1000 次循环 × 5 条独立 `add` + `addi` + `bne`）验证 ALU/前递/load-use 均无额外停顿，紧循环严格达到 **1 CPI**（15,007 → 13,011 周期）。

### 3.3 前递与异常解耦

`mem_fwd_en` 与 `rf_we` 分离：`mem_fwd_en = m_valid && m_rd_we && !mem_mmu_stall` 仅作前递使能，`rf_we` 额外要求 `!m_exc_eff && !trap_taken`。异常/中断/陷阱周期 EX 必被冲刷，前递值不被使用。该解耦将 PMP 检查 → 异常 → 前递 → 乘法 → `m_result` 的关键路径 WNS 从 +0.747 ns 提升至 +1.658 ns，为后续预测逻辑留出余量。

### 3.4 M 扩展：乘法与除法

**乘法（2 拍流水）**：三组并行组合阵列（33×33 有符号 `mul_ss`、33×33 有符号×无符号 `mul_su`、32×32 无符号 `mul_uu`，Vivado 推断 12 个 DSP48E1）。组合结果 `mul_res` 在 `ex_stall_mul` 拍寄存入 `mul_q`，`ex_result` 中 `is_mul` 只取 `mul_q`，切断 DSP48E1 级联 → `m_result_reg` 的长组合路径。代价是 MUL 多 1 个 EX 周期，换取 38.095 MHz 收敛。

**除法（radix-256 恢复余数）**：每周期 8 位，4 次迭代，每次除法 **6 拍**（1 拍装载 + 4 拍迭代 + 1 拍提交）。每拍组合链为 8 级 34 位减法器 + 选择器（借位即商位），寄存器到寄存器 `div_q/div_r → div_q/div_r`，不经过 EX ALU/乘法路径；`div_cnt==5'd3` 完成，期间拉低 `ex_stall`。除零与 `INT_MIN/-1` 走单周期旁路。相比最初 radix-2 的 18 拍提速 3×，实板 `divmod` 由 0.140 s 降至 0.065 s（33.333 MHz）。

### 3.5 A 扩展

LR/SC + 全部 AMO（AMOSWAP/ADD/XOR/AND/OR/MIN/MAX/MINU/MAXU），在 MEM 级组合读-改-写完成；保留集为单字地址寄存器 `resv_addr`，陷阱、SC、普通 store/AMO 均清除保留。零等待平台 `dmem_re` 曾遗漏非 LR 的 AMO 读使能，接 cache 后暴露 OpenSBI `amoadd.w.aqrl` 自旋锁死锁；现 `dmem_re` 同时包含 `m_is_load` 与 `m_is_amo` 两项读使能。

### 3.6 CSR 与特权级

- M/S/U 三态，`misa = 0x40141101`；S 态视图按规范掩码。
- 实现 CSR：`mstatus`/`sstatus`、`medeleg`/`mideleg`、`mie`/`mip`/`sie`/`sip`、`mtvec`/`stvec`、`mepc`/`sepc`、`mscratch`/`sscratch`、`mcause`/`scause`、`mtval`/`stval`、`mcounteren`/`scounteren`/`mcountinhibit`、`satp`、`pmpcfg0-1`/`pmpaddr0-7`、`mcycle(h)`/`minstret(h)`/`cycle(h)`/`time(h)`/`instret(h)`、`mvendorid` 等。
- **`mip` 读改写隔离**：`rv_csr` 输出 `mip_sw_o`（仅 `mip_sw_q & 0x222`），`rv_core` 对 `CSR_MIP` 的 `csrs/csrc` 读改写基值取 `mip_sw` 而非 `csr_rdata`，避免把硬件挂起位（MEIP/MTIP/SEIP）锁进软件可写位导致中断风暴（回归 `sw/tests/test_mip_rmw.S`）。

### 3.7 存储管理：PMP、Sv32、TLB 与 PTW

- **PMP**：8 项，支持 TOR/NA4/NAPOT、R/W/X、L 锁定，检查 M/S/U 访问。
- **Sv32**：硬件两级页表遍历（状态机 `W_IDLE/W_L1/W_L0/W_WRITE`），硬件 A/D 位更新，`SFENCE.VMA` 与 `satp` 写时全 TLB 失效。
- **TLB**：I/D 各 **8 项**（全相联，ASID 匹配，支持超级页），PTW 访问旁路 cache（未缓存单拍 AXI）。TLB 8 项与未缓存单拍 PTW 是当前 `mmu_stress` 的主要剩余开销。

### 3.8 中断与精确异常

中断优先级 MEI > MSI > MTI > SEI > SSI > STI；`mcause` 中断位置 1（MTI=`0x80000007`、MSI=`0x80000003`、MEI=`0x8000000B`、SEI=`0x80000009`）。`dmem_re` 读选通表达式为：

```verilog
m_valid && !m_exc_eff && !trap_taken && !mem_mmu_stall &&
(m_is_load || m_is_amo) && (w_state == W_IDLE)
```

该读选通供外设读副作用（UART RBR 弹 FIFO、PLIC claim）与 cache 平台使用。

---

## 4. SoC 与存储层次

### 4.1 外设（`rtl/soc/`）

| 模块 | 功能 |
|---|---|
| `rv_soc.v` | 零等待平台：地址译码 + 32 MB RAM（按字节写）+ 64 KB Boot ROM + 外设 |
| `rv_soc_zynq.v` | Zynq 平台：4 KB ROM、`DDR_BASE` 地址平移、启动门窗口 `sel_gate`、16550 接 `rv_uart_phy` |
| `rv_clint.v` | `mtime` 每周期 +1（仿真中等于周期数）、`mtimecmp`、`msip`，支持字节写 |
| `rv_plic.v` | 31 个中断源，priority(3b)/pending/enable(M,S 两 context)/threshold/claim/complete；源 10 = UART IRQ |
| `rv_uart.v` | 16550A 兼容寄存器（RBR/THR/DLL、IER/DLM、IIR/FCR、LCR、MCR、LSR、MSR、SCR），16 字节 RX FIFO；**IIR 始终报告无 TX FIFO**（`IIR[7:6]=00`），与 1 字节保持寄存器硬件能力一致 |
| `rv_uart_phy.v` | 16550 ↔ 异步串口 PHY（TX 移位/忙标志、RX 2 级同步 + 中点采样，`CLKS_PER_BIT=331`） |
| `rv_clk_gate.v` | 核时钟门控 |
| `rv_axi_ctrl.v` | AXI4-Lite 调试从设备（AW/W 独立捕获、`wr_commit` 提交、按字节写支持） |

### 4.2 Cache 与 AXI4 主端口（`rtl/soc/rv_cache.v`）

| 项目 | I-cache | D-cache |
|---|---|---|
| 容量/结构 | 8 KB 直接映射 | **32 KB 直接映射** |
| 行大小 | 16 B（4 字，4-beat AXI fill，`ARLEN=3`） | 16 B（4 字，4-beat AXI fill，`ARLEN=3`） |
| 索引 / tag | `[12:4]` / `[31:13]` | `[14:4]` / `[31:15]`，数据地址 `[14:2]` |
| 写策略 | 只读，store/PTE 写时 snoop 失效 | **写直达 + 无写分配 + 8 条目 posted 写缓冲** |
| 冲突检测 | — | `wb_conflict` 按 16 B 行比较 FIFO 与在途写地址；读仅在同线冲突时等待，PTE 写等全部 posted B 响应 |

- **posted 写缓冲**：8 条目 FIFO；store 在 FIFO 未满时 1 拍提交，AXI posted write（AW/W 完成即返回 `A_IDLE`），B 响应由 `ow_cnt` 与行地址 FIFO 后台回收。
- **PTW 与门通路**：PTW 访问旁路 cache（未缓存单拍 AXI）；PTE 写后按行列失效 I/D cache；启动门窗口读并入 `ptw_re`。
- **AXI 对齐**：AR/AW 地址字对齐 `{addr[31:2], 2'b00}`，WSTRB 为对齐字内字节通道（AXI4 不接受非对齐 AWADDR）。
- **状态机**：`C_RUN` / `C_IFILL` / `C_DFILL` / `C_PTWR` / `C_PTWW`；fill 期间 `core_ce=0` 停核，**阻塞式**（无 MSHR）。

### 4.3 启动门窗口与两阶段握手

DDR 在 FPGA 重配置间不清零，旧版仅等 `RVGO` 导致上一轮残留魔数触发提前启动（运行脏 DDR 镜像并被 loader 覆盖）。现改为两阶段握手：

1. PS loader 开始拷贝前写 `0x11FF_FF00 = 0x52564C44`（`"RVLD"`） + `dsb`；
2. 逐段拷贝 OpenSBI / Linux / initramfs / DTB 至物理 DDR `0x1000_0000..`；
3. 拷贝完成后写 `0x11FF_FF00 = 0x474F5652`（`"RVGO"`） + `dsb sy`，OCM 进度镜像 `0x2FFE8 ← 0x33`；
4. PL Boot ROM 经未缓存窗口 `0x81FF_FF00` 先等 `RVLD` 再等 `RVGO`，打印 `[BOOT] magic ok, jumping to 0x80000000` 后以 `a0=0`、`a1=0x81F00000` 跳转 OpenSBI；`ptw_served` 在每次 `core_ce` 后清零，保证门读持续返回 DDR 最新值。

Boot ROM 还向 DDR `0x11FFFF10..0x11FFFF1C` 依次写进度标记 `0x11111111`/`0x22222222`/`0x33333333`/`0x44444444`，供 JTAG 经 A9 核对（Linux 启动后该尾页会被内核复用）。

### 4.4 调试寄存器（`rv_axi_ctrl`，PS 基址 `0x43C0_0000`）

启动链路不访问该端口，仅作可选状态/调试接口：

| 偏移 | 名称 | 说明 |
|---|---|---|
| `0x00` | CTRL | bit0 `start`（`AUTO_START=1` 时忽略）；bit1 `force_rst` |
| `0x04` | STATUS | bit0 `running`、bit1 `test_finish`、bit3:2 `test_code`（0=PASS/1=FAIL/2=SHUTDOWN）、bit4 `dbg_trap` |
| `0x08` | DBG_PC | 核最近一次提交的 PC（开 MMU 后为虚拟地址） |
| `0x0C` | ID | `0x52563332`（`"RV32"`） |
| `0x10` | SCRATCH | 通用 32 位寄存器，按字节写 |
| `0x14` | UART_DBG | `[7:0]` LSR、`[15:8]` IER、`[19:16]` tx_hold、`[20]` LCR[7]、`[25:21]` rx_count、`[26]` rx_irq、`[27]` thre_irq、`[28]` tx_busy、`[29]` rx_ready、`[30]` PHY `rx_in`、`[31]` PHY `rx_vld`（空闲典型值 `0x40000560`） |
| `0x18` | PLIC_DBG | `[4:0]` claim1、`[7:5]` thresh1、`[10:8]` prio[10]、`[11]` enable1[10]、`[12]` claimed[10]、`[13]` irq_seip、`[14]` src[10]（无中断时 `0x900`） |

---

## 5. 软件栈与启动流程

### 5.1 软件基线

在自研核接入 SoC 之前，先用 QEMU `-M virt` 建立并验证软件基线（P0）：

- 工具链：Buildroot 2024.02.9 构建 `riscv32-buildroot-linux-musl-gcc 12.4.0` + binutils 2.40 + musl 1.2.5，默认 `-march=rv32ima_zicsr_zifencei -mabi=ilp32`。
- Buildroot 适配：musl 1.2.5（1.2.4 无 riscv32 端口）；内核 6.1.44 `rv32_defconfig` + 片段关闭 `EFI`/`FPU`/`RISCV_ISA_C`/`RISCV_ISA_ZICBOM`/`SMP`；OpenSBI 1.2 `generic` 平台设 `PLATFORM_RISCV_ISA=rv32ima_zicsr_zifencei`；busybox 禁用 `CONFIG_HWCLOCK`（无 RTC）。
- ISA 合规：busybox/libc/OpenSBI 的 `Tag_RISCV_arch` 均为 `rv32i2p1_m2p0_a2p1_zicsr2p0_zifencei2p0_zmmul1p0`（无 F/D/C）；内核反汇编压缩指令 0、浮点指令 0、`cbo.*` 0，残留 232 条 `pause`（编码即 `fence w,0`，核按 FENCE 无操作执行）。
- 最小内核：关闭 `STRICT_KERNEL_RWX`/`STRICT_MODULE_RWX` 后 RV32 `SECTION_ALIGN` 由 4 MB 降至 64 B，`Image` 由 21.5 MB 降至 **4.75 MB**（`vmlinux` 5.43 MB），适配 32 MB RAM；启用 `SERIAL_8250`/`SERIAL_OF_PLATFORM`/`SIFIVE_PLIC`/`BLK_DEV_INITRD`/`RD_GZIP`/`DEVTMPFS`/`POWER_RESET` 等。
- initramfs：`scripts/make_initramfs.py` 生成 gzip newc cpio（1,160,384 B），含动态链接 busybox + musl libc + 常用 applet 软链 + `/dev` 节点 + `/init` 脚本 + 三个 demo 程序。

### 5.2 设备树要点（`sw/dts/rv_soc.dts`）

- `/aliases { serial0 = &serial0; }`（OpenSBI 解析 `stdout-path` 必需）。
- `timebase-frequency = <50000000>` 为源码占位值；板级 `scripts/make_zynq_images.sh` 替换为 **`<38095238>`**（匹配 38.095238 MHz PL 时钟；仿真模型仍为 50 MHz）。与 CLINT `mtime` 每周期 +1 一致，避免 1 MHz 时定时器过频。
- 串口节点 `compatible` **必须为 `"ns16550"`**（`PORT_16550`，`fifo_size=1`、`tx_loadsz=1`），不得为 `"ns16550a"`；`8250_of` 对设备树端口设 `UPF_FIXED_TYPE` 跳过 autoconfig，若为 16550A 则每次 THRE 中断连写 16 字节 THR，实板仅首字节发出（详见 9.3）。
- `/chosen` 含 `bootargs`、`stdout-path`、`linux,initrd-start = <0x81900000>` 与按实际 initrd 大小替换的 `linux,initrd-end`。

### 5.3 镜像打包与 PS 加载器

`scripts/make_zynq_images.sh` 生成 `rtl/soc/bootrom.mem`、修补 DTB，并调用 `scripts/make_ps_blob.py` 打包 `sw/ps/rv_images.bin`（头 `"RVIM"` + version=1 + count，后接 `{dst, offset, size}` 表与 4 字节对齐数据；`dst` 即物理 DDR 地址，见 2.2 表）。

`scripts/build_ps_app.sh` 用 Xilinx SDK `arm-none-eabi-gcc`（`-mcpu=cortex-a9 -marm -mfloat-abi=soft`）构建两个 ELF：

| ELF | 链接地址 / 脚本 | 内容 |
|---|---|---|
| `sw/ps/fsbl.elf` | OCM `0x0000_0000`，`lscript_fsbl.ld`（低 192 KB OCM，栈顶 `0x2F000`，握手字 `0x2FFE0`/`0x2FFE4`） | `startup.S + fsbl_main.c + ps7_init.c`；调用 `ps7_init()`（PLL/时钟/MIO/DDR 校准）与 `ps7_post_config()`（SLCR 解锁、电平转换、释放 FPGA 复位、AFI0 32 位）；UART1 打印 `[FSBL]`，`0x2FFE4 ← ps7_init()` 返回值、`0x2FFE0 ← 0x52564653`（`"RVFS"`） |
| `sw/ps/rv_loader.elf` | DDR `0x1800_0000`，`lscript.ld`（`LENGTH=0x07F0_0000`，栈顶 `0x1FF0_0000`） | `startup.S + main.c + blob.S`；校验 `"RVIM"`，按表逐段拷贝到 `0x1000_0000..`；写 RVLD/RVGO 门；OCM `0x2FFE8` 依次写 `0x11`/`0x22`/`0x33`（失败 `0xEE`） |

`sw/ps/startup.S` 设 VBAR、失效 TLB/I-cache/分支预测/D-cache、关 MMU/对齐检查/L1 缓存，若 FSBL 开启 PL310 L2 则按 way 清净失效并关闭，全程缓存关闭以保证 PS 写入对 PL master 立即可见。`ps7_init.c/.h/.tcl` 由 `build_zynq.tcl` 从 BD 导出。

### 5.4 完整启动链路

```
JTAG fpga -f bitstream
  → dow fsbl.elf @ OCM 0x0, con
      → ps7_init() / ps7_post_config() / 清 FCLK0 CLKACT0
      → 0x2FFE0 = "RVFS", 等待 loader
  → dow rv_loader.elf @ DDR 0x1800_0000, con
      → 校验 blob → 写 RVLD (0x11FF_FF00) → dsb
      → 拷贝 fw_jump / Image / initrd / DTB 到 DDR 0x1000_0000..
      → 写 RVGO → dsb sy, 0x2FFE8 = 0x33
  → PL Boot ROM (RV32) 依次见 RVLD → RVGO
      → 经未缓存门窗口跳 0x80000000 的 OpenSBI (a0=0, a1=0x81F00000)
  → OpenSBI 1.2 初始化 PLIC/CLINT/PMP/Domain0 → S 态跳 0x80400000
  → Linux 6.1.44 + initramfs → 用户态 shell (~ #)
```

---

## 6. FPGA 实现与时序收敛

### 6.1 Vivado 工程与 Block Design

`fpga/build_zynq.tcl`（Vivado 2018.3，`xc7z020clg400-2`）一键创建工程 `fpga/proj/rv_zynq.xpr`、导出 `ps7_init.c/.h/.tcl`；设 `RV_DO_IMPL=1` 继续综合/实现并生成 `fpga/proj/rv_zynq.runs/impl_1/rv_soc_bd_wrapper.bit`。实现策略默认 `Performance_Explore`（可由 `RV_IMPL_STRATEGY` 覆盖）。

Block Design `rv_soc_bd` 组成：

- `processing_system7_0`：M_AXI_GP0 + **S_AXI_HP0 32 位**、FCLK_CLK0 = 38.095 MHz、DDR3 自定义参数、UART1 MIO48/49、QSPI MIO1-6 单 SS、Bank1 1.8 V，不启用 SD0。
- `smartconnect_0`（`rv_zynq_top/m_axi` → PS `S_AXI_HP0`）。
- `axi_protocol_converter`（PS `M_AXI_GP0` AXI3 → AXI4-Lite，`ID_WIDTH=12`，`TRANSLATION_MODE=2`）。
- `proc_sys_reset_0`：`aux_reset_in` 与 `dcm_locked` 接 `const_one`，`mb_debug_sys_rst` 接 `const_zero`。
- `rv_zynq_top_0`：地址分配控制段 `0x43C0_0000`/64 KB，PL master 对 HP0 段 `0x0000_0000`/1 GB。

**DDR3 参数（必须沿用实测调优值）**：`Custom` / `DDR 3` / `32 Bit` 总线 / `16 Bits` DRAM / `4096 MBits` / `BL=8` / `ROW/COL/BANK=15/10/3` / `DDR3_1600T` / `FREQ_MHZ=533.333313` / `CL=11` / `CWL=8` / `T_RCD/T_RP=11` / `T_RC=48.75` / `T_RAS_MIN=33.0` / `T_FAW=30.0` / `TRAIN_WRITE_LEVEL/READ_GATE/DATA_EYE=1` / `USE_INTERNAL_VREF=1` / `BOARD_DELAY0..3=0.40` / `DQS_TO_CLK_DELAY_0..3=0.15` / `DDR_RAM_BASEADDR=0x00100000` / `HIGHADDR=0x3FFFFFFF`。默认参数下 PS 读写 DDR 数据损坏，板级延时扫描确定 `0.40/0.15` 为最优点。**HP0 必须 32 位**，与 `ps7_post_config()` 设置的 AFI0 32 位模式（`0xF8008000←1`、`0xF8008014←1`）匹配。

### 6.2 引脚约束（`fpga/microzus20.xdc`）

| 信号 | 引脚 | 说明 |
|---|---|---|
| `led[3:0]` | M15 / G14 / M17 / G15 | **低电平点亮**（反相在 `rv_zynq_top` 内完成） |
| `uart_txd` | **R19（JM1 pin9）** | PL 16550 TX → USB-TTL RXD，LVCMOS33 |
| `uart_rxd` | **T19（JM1 pin10）** | USB-TTL TXD → PL 16550 RX，LVCMOS33 + PULLUP |
| `clk` / `rst_n` | BD 内部网络 | 无需引脚约束 |

### 6.3 时序与资源

| 指标 | 当前值（38.095 MHz） |
|---|---|
| WNS / TNS | **+0.151 ns / 0.000 ns** |
| WHS / THS | **+0.065 ns / 0.000 ns** |
| 失败端点 | 0 / 135,240（setup 与 hold） |
| Slice LUTs | 30,763（57.83%） |
| Slice Registers | 10,414（9.79%） |
| Block RAM Tile / DSP | 0 / 12（5.45%） |
| Error / Critical Warning | 0 / 0 |

**关键路径**：`m_addr_reg[17]/C → w_state_reg[0]/D`（以及 `w_va`/`w_root` 控制端），逻辑仅约 4–5 ns、**布线占 80–83%**，跨约 50 个 SLICE 列，含 262 负载高扇出网络；属于布局布线瓶颈而非逻辑深度。

**频率选择依据**：50 MHz 目标下 WNS −5.295 ns（关键路径 TLB → load → 前递 → 组合乘法 → `m_result`，约 25 ns、43 级），无法收敛；乘法 2 拍流水后 40 MHz 在默认策略 WNS −1.177 ns、`Performance_Explore` −0.232 ns（12 个失败端点）、`Performance_NetDelay_high` −0.404 ns，均未收敛；38.095238 MHz 是 533.333/14 的 PS 精确整分频，周期 26.25 ns，留出正裕量且较 33.333 MHz 提速 14.3%。若要上 50 MHz，需拆 EX 为 EX1/EX2、寄存 CSR/TLB 控制路径并加 pblock 约束核心布局。

---

## 7. 验证方法与结果

### 7.1 验证环境

| 层级 | 环境与脚本 | 覆盖范围 |
|---|---|---|
| 核心裸机 | AlmaLinux-8 WSL Verilator 4.028，`scripts/build_sim.sh` + `scripts/run_tests.sh`；`tb/core/sim_main.cpp`（1 MB 内存、mtime/mtimecmp、IRQ 激励、tohost 协议、`+trace`） | 11 项 RV32IMA/特权/MMU 测试 |
| Zynq SoC 仿真 | `scripts/build_zynq_sim.sh` + `scripts/run_zynq.sh`（`/tmp/rv-zynq-sim/obj/rv_zynq_sim`，AXI4 从设备模型读延迟 4、写延迟 2，默认 50 MHz / `CLKS_PER_BIT=434`） | 4 项 SoC 测试、AXI 协议转换器 11 项联仿、OpenSBI、Linux 端到端 |
| 实板 | MicroZus-20 + JTAG 两段加载 + COM4 抓取（`board_run.sh` + `com4_auto.ps1`） | 全量 `demo`、稳定性与性能 |

工具链：`$RV_TOOLCHAIN`（`-march=rv32ima_zicsr_zifencei -mabi=ilp32 -mno-relax`）。构建目录置于 `/tmp` 以规避 GNU Make 不支持含空格路径的问题。

### 7.2 核心裸机测试（11/11 PASS）

| 测试 | 覆盖内容 |
|---|---|
| `test_arith` | RV32I 算术/逻辑/移位/比较、LUI/AUIPC、x0、前递链、load-use、全部条件分支、JAL/JALR（bit0 清零） |
| `test_mem` | lb/lbu/lh/lhu/lw、sb/sh/sw 字节通道、符号/零扩展、负偏移、背靠背访存 |
| `test_csr` | 六种 CSR 读写形式、mstatus/sstatus 掩码、misa、mie/mideleg/medeleg/sie/mip、计数器与 mcountinhibit、PMP CSR、tvec/mepc 对齐 |
| `test_trap` | ecall(M/S/U)、ebreak、非法指令、非对齐访存/跳转、mret/sret、M→S→U 切换、mcounteren、medeleg 委托 |
| `test_irq` | MSI/MEI（外部引脚）、MTI（定时器）、MIE 屏蔽、mideleg 委托 SSI 到 S |
| `test_muldiv` | MUL/MULH/MULHSU/MULHU、DIV/DIVU/REM/REMU、除零、有符号溢出、连续除法、前递 |
| `test_amo` | 全部 AMO、rd=x0、结果前递、LR/SC 成功/失败（无保留、地址不符、store 后失效） |
| `test_pmp` | PMP 8 项配置（TOR/NA4/NAPOT、RWX、L）与 M/S/U 访问检查 |
| `test_vm` | Sv32 遍历、TLB、硬件 A/D、SFENCE.VMA、缺页异常与委托；含顺序落入与预测跳转两类取指缺页回归 |
| `test_csrrw_s` | S 态 `csrrw tp, sscratch, tp`（rd==rs1 且 rd!=x0） |
| `test_mip_rmw` | 硬件 SEIP 置位时对 `mip` 做 `csrs/csrc/csrrw` 不得锁存硬件挂起位 |

### 7.3 SoC 与端到端仿真

- Zynq SoC 4/4：`hello`、`test_mem`、`test_smode`、`test_soc`（CLINT mtime/MTI/MSIP、PLIC M/S claim/complete、UART 中断、S 态入口）。
- `rv_axi_ctrl` 13 项与 Xilinx `axi_protocol_converter_v2_1_18` 真实 RTL 联仿 11 项 `RESULT: PASS (errors=0, cycles=111)`（`build/sim/conv_tb/`）。
- 门轮询：`hello +gate_delay=20000` → `FINISH PASS (cycles=20814)`；`+gate_delay=300000` → `FINISH PASS (cycles=300819)`，验证门读持续返回最新 DDR 值。
- OpenSBI 1.2 在 Zynq 模型上 `FINISH PASS`（5,320,506 周期）；Linux 6.1.44 启动到 `~ # `，执行 `uname -a`、`cat /proc/cpuinfo`（`isa: rv32ima`、`mmu: sv32`）、`echo` 并 `poweroff -f`，`ZYNQ SOC: FINISH PASS (cycles=524169215)`，退出码 0。
- `build/sim_demo_test.sh`（Linux `demo --quick`）`SIM_RC=0`，校验和与实板一致（`primes=3245`、`matmul=1fcd5000`、`crc=f13b292b`、`divmod=d61d5f1c`）。

### 7.4 实板 demo 套件与性能

initramfs 内置三个静态 musl 程序（`sw/demo/*.c`，`-Os -s -static`，各约 60–70 KB），启动到 `~ # ` 后输入 `demo` 运行全套（或 `/demo/run_all.sh [--quick]`）：

| 程序 | 负载 | 当前实板 full 结果（38.095 MHz） |
|---|---|---|
| `rvbench` | 埃氏筛 200000、64×64 int 矩阵乘、256 KB CRC32（重复校验）、80000 次除法/取模 | `sieve=0.344s`、`matmul=0.127–0.128s`、`crc=0.701–0.704s`、`divmod=0.060–0.062s`、**total=1.233–1.239s**（2.58–2.60 M simple-ops/s） |
| `mmu_stress` | 4 MB 匿名映射 1024 页首次缺页校验、64 轮 `mprotect`、4 次 `fork` 全页 COW | **PASS (total 4.740–4.741s, errors=0)** |
| `irq_lat` | `clock_nanosleep` 10 ms 周期 500 次（预热 20 次），统计唤醒迟到 | min 1038.5–1127.5 µs、**avg 1790.2–1799.6 µs**、p99 2203–2206 µs、missed=0，**PASS** |

校验和在各次优化中保持不变：`primes=17984 sum=1709600813`、`matmul=fd612000`、`crc=91fb30cb (repeat=91fb30cb OK)`、`divmod=e0af32d7`。连续两次全量 `demo`（`build/com4_clk38m_demo.log`、`build/com4_clk38m_demo2.log`）全 PASS、`poweroff -f` 干净关机。

> 注：`irq_lat` 周期不能设 1 ms——38 MHz 下每次循环 syscall/调度开销约 0.7 ms，绝对截止时间累积落后会使"迟到"线性增长到 ~1.5 s（误判为定时器缺陷）；10 ms 周期并对超期样本重锚定后反映真实唤醒延迟。

### 7.5 性能瓶颈构成

按当前 1.233 s `rvbench` 拆解：`crc32` 56.9%（逐 bit 移位，约 12.7 周期/bit）、`sieve` 27.9%（内存访问密集）、`matmul` 10.3%、`divmod` 4.9%（已接近 6 拍/除法下限）。CPU 微架构在无停顿指令上已达 **1 CPI**，剩余瓶颈集中在软件算法与内存层次/地址翻译（`mmu_stress` 4.740 s 主要来自 8 项 TLB 与未缓存单拍 PTW）。详见 9.4。

---

## 8. 操作手册

### 8.1 构建流程与顺序依赖

所有命令在 WSL `AlmaLinux-8` root 下执行，工作目录 `<repo>`（仓库根目录）。

**工具链路径配置**：脚本统一从 `scripts/rv_env.sh` 读取 `RV_TOOLCHAIN`、`RV_XILINX`、`RV_SDK`、`RV_VIVADO`、`RV_BUILDROOT`、`RV_P0`、`RV_USB_BUSID`、`RV_COM_PORT`，默认指向 `$HOME` 下的常规安装位置。本机如路径不同，可在 `scripts/rv_env.local.sh`（已被 `.gitignore` 排除，不会上传）中覆盖，或直接在环境中导出对应变量。

```bash
# 1. 重建比特流（RTL / BD / 时钟改动后），同时导出 ps7_init.c/.h/.tcl
bash build/build_bit.sh

# 2. 重建镜像与 PS ELF（时钟 / DTB / initramfs / demo 改动后，顺序不可颠倒）
bash scripts/make_zynq_images.sh && bash scripts/build_ps_app.sh
#    make_zynq_images.sh → bootrom.mem, rv_soc_linux.dtb, sw/ps/rv_images.bin
#    build_ps_app.sh     → sw/ps/fsbl.elf, sw/ps/rv_loader.elf（含新 ps7_init.c 与新 blob）

# 3. 只重编 demo / initramfs 时
bash scripts/build_demos.sh build/demos && bash scripts/build_initramfs.sh
```

**关键顺序约束**：改时钟后必须重跑 `make_zynq_images.sh`（更新 DTB `timebase-frequency`）与 `build_ps_app.sh`（重编 `fsbl.elf` 使 `ps7_init.c` 输出新分频，并重打 `rv_loader.elf` 内嵌 blob），否则 FSBL 仍按旧频率配置 PS。

### 8.2 仿真回归

```bash
# 核心裸机 11 项（加 REBUILD=1 重新编译 Verilator 模型）
REBUILD=1 bash scripts/run_tests.sh

# Zynq SoC 4 项 + Linux demo --quick 端到端
REBUILD=1 bash scripts/run_zynq.sh all && bash build/sim_demo_test.sh
# 单测加 trace: SIM_ARGS="+trace" bash scripts/run_zynq.sh hello
# Zynq 门延迟验证: bash scripts/run_zynq.sh hello +gate_delay=20000
# AXI-Lite 控制口: bash scripts/test_ctrl.sh；串口 PHY 环回: bash scripts/test_uart_phy.sh
```

### 8.3 上板步骤（JTAG 两段加载，无需 SD 卡）

1. **接线**：JM1 pin9（R19，PL `uart_txd`）→ CH340 USB-TTL RXD；JM1 pin10（T19，PL `uart_rxd`）← USB-TTL TXD；pin12（GND）↔ GND；**pin11 为 VCC，不接**；CH340 须为 3.3 V 电平（Windows **COM4**）。板载 CP2102（PS UART1）输出 `[FSBL]` / `[PS]` 日志。两路串口均 115200 8N1。
2. **启动模式**：SW4/J25（MIO4/MIO5）置 **On/On = JTAG**（Off/Off = SD，On/Off = QSPI）。
3. **Windows 侧准备**：`usbipd attach --wsl --busid <USB_BUSID>` 将 FTDI JTAG-HS2（0403:6014）挂进 WSL；保持 COM4 打开并启动抓取（烧录前必须打开，否则收不到启动日志）：

   ```powershell
   & "<repo>\build\com4_auto.ps1" `
     -OutFile "<repo>\build\com4_latest.log" `
     -Commands "demo;poweroff -f" -PromptTimeout 150 -CmdTimeout 150
   ```

4. **执行加载**（另一个终端）：

   ```bash
   MSYS_NO_PATHCONV=1 wsl -d AlmaLinux-8 -u root -- bash \
     "<repo>/scripts/board_run.sh"
   ```

   单个 xsdb 会话内完成：清理 `hw_server`（`ipcrm -a` + 删除 `/tmp/digilent-adept2-*`，确认 Adept 段 ≥8）→ `fpga -f` → 选 `*Cortex-A9*#0*` → `rst -cores` → `dow fsbl.elf` + `con` → 轮询 OCM `0x2FFE0` 等 `"RVFS"`（`0x52564653`）且 `0x2FFE4==0` → `dow rv_loader.elf` + `con` → 每 2 s 读 `0x2FFE8`：`0x33` 报 `BOARD_RESULT: BOOTED`，`0xEE` 报 blob magic 错误，超时报 `RUNNING`。
5. **预期现象**：CP2102 打印 `[FSBL] ps7_init() = 0 ...`、`[PS] MicroZus-20 RV32IMA loader` 与 `[PS] done - RISC-V core released ...`；COM4 先打印 `[BOOT] RV32 wait for PS magic @0x81FFFF00 ...` → `[BOOT] magic ok, jumping to 0x80000000`，随后 OpenSBI 与 Linux 启动日志并进入 `~ # `。LED 低电平点亮：LED1=核运行、LED2=`test_finish`、LED3=`dbg_trap`、LED4=UART 发送闪烁。
6. **抓串口要点**：CH340 串口日志为一次性流，抓取间隙的输出无法补回；抓取窗口需覆盖从 `board_run.sh` 开始到系统 idle 的全过程。Linux 启动中 `Unpacking initramfs...` / `workingset:` 后约 30–60 s 无输出是 `jitterentropy` 熵初始化（大量 `sbi_set_timer` ecall），并非死锁；COM4 抓取超时设置须足够长（建议 ≥150 s）。

### 8.4 调试辅助工具

| 工具 | 用途 |
|---|---|
| `build/run_check.sh` | 起 hw_server 后经 APU 读 ID/PC/STATUS/UART_DBG/PLIC_DBG 各 10 次 |
| `build/run_tcl.sh <tcl>` | 执行任意 xsdb tcl |
| `build/poll_dbg.tcl` | UART_DBG/PLIC_DBG 直方图 + PC 采样 |
| `build/dump_stack.tcl` | 读 OpenSBI 栈区（DDR `0x10039E00..0x1003A000`） |
| `build/resolv.sh <pc...>` | 按地址空间解析 Linux/OpenSBI 符号（`riscv-none-elf-addr2line -e vmlinux`） |
| `scripts/com_shell.ps1` | 等待 `~ # ` 提示符并逐条发送命令抓回显 |
| `scripts/com_capture.ps1` | 按秒抓取 COM4 原始日志 |
| `scripts/test_ctrl.sh` / `test_uart_phy.sh` | `rv_axi_ctrl` 单元测试 / 16550 PHY 环回测试 |

**DAP 使用规则**：经 A9 的 APU target 用 `mrd -force` 只能读 PS 地址空间内已映射地址；RISC-V 物理 `0x80000000` 在 PS 侧对应 DDR `0x10000000`（`DDR_BASE`），直接读 `0x80039E00` 会 AHB 超时并把 DAP 打到 `f0000021`，随后 xsdb 报 `no targets found`，只能**重新上电**恢复。读 OpenSBI 栈应读 `0x10039E00..0x1003A000`；`0x43C00008`（`DBG_PC`）与 `0x43C00004`（`STATUS`）可反复安全读取。`UART_DBG[31:30]` 位序为 `{rx_vld, rx_in}`，空闲 `0x40000560` 表示 `rx_vld=0, rx_in=1`（空闲高），不是 RX 有效。

---

## 9. 设计权衡、已知限制与问题归档

### 9.1 已放弃的方案与理由

| 方案 | 结果 | 结论 |
|---|---|---|
| **32 B 行 D-cache（2 路组相联）** | 16 KB 2 路 + 32 B 行（8-beat AXI，WNS +1.218 ns / LUT 22,046）、32 KB 2 路 + 32 B 行（WNS +0.135 ns）、16 KB 2 路 + 32 B 行拆两次 4-beat fill（WNS +0.297 ns）：仿真与 Linux `demo --quick` 全通，但**实板均确定性冻结于 OpenSBI→Linux 切换点**（停在 `Boot HART MIDELEG`，串口 1719 B）；16 KB 2 路 + 16 B 行（WNS +0.437 ns）实板通过但仅 +0.6% `rvbench` 且中断延迟变差 | **16 B 行 + 4-beat AXI fill 是本平台稳定边界**；最终采用 32 KB 直接映射 16 B 行 |
| **40 MHz 提频** | 乘法 2 拍流水后，默认策略 WNS −1.177 ns、`Performance_Explore` −0.232 ns（12 failing）、`Performance_NetDelay_high` −0.404 ns，均未收敛；关键路径布线占 80–83%，属布局瓶颈 | 取 PS 精确整分频 **38.095238 MHz**（533.333/14，+14.3%） |
| **50 MHz 提频** | 早期目标 WNS −5.295 ns（TLB → load → 前递 → 组合乘法 → `m_result`，约 25 ns / 43 级） | 需拆 EX 为 EX1/EX2、流水化 CSR/TLB 路径并加 pblock 约束布局，暂不实施 |

### 9.2 已知简化与后续限制

- **WFI**：当前按 NOP 执行，未实现真正休眠。
- **Cache miss 阻塞式**：fill 期间 `core_ce=0` 停核，无 MSHR/请求重放；无 write-allocate。
- **TLB/PTW**：I/D TLB 仅 8 项，PTW 走未缓存单拍 AXI，是 `mmu_stress` 的主要开销。
- **写策略**：D-cache 写直达 + posted 写缓冲，连续 store 仍消耗 AXI 写带宽。
- **AMO**：在 MEM 一拍内完成读-改-写，若接入多主端口需拆分读/写事务。
- **时序余量**：当前 WNS 仅 +0.151 ns，扩容核心逻辑前需先通过布局约束或降低目标频点腾出余量。

### 9.3 板级问题根因归档

以下为移植与调试过程中定位的关键问题，均已修复并纳入回归，记录以便后续避免重复踩坑：

1. **PL 永久复位（"串口无输出 + GP0 挂死"）**：`proc_sys_reset_0/aux_reset_in` 为 ACTIVE_LOW（`C_AUX_RESET_HIGH=0`），原 BD 接 `const_zero` → `peripheral_aresetn` 恒 0。表现为 CH340 0 字节、bootrom 进度标记恒 `0xFFFFFFFF`、DAP 读 `0x43C00000` 超时并进入 `f0000021/30000021`（需断电恢复）。修复为 `aux_reset_in`/`dcm_locked` 接 `const_one`、`mb_debug_sys_rst` 接 `const_zero`；修复后 GP0 恢复正常（读 `ID=0x52563332`），启动链路仍保留无 GP0 的门协议。
2. **`0xF8000178` CLKACT0 极性**：set-to-disable（0=运行、1=关闭）。曾误将该寄存器 bit0 置 1（按位或 1）关闭 FCLK0；对照 Linux `drivers/clk/zynq/clkc.c` 的 `CLK_GATE_SET_TO_DISABLE` 改为清 0。
3. **Linux 控制台乱码 / `ns16550` 兼容串**：DTS 原用 `"ns16550a"`，`8250_of` 设 `UPF_FIXED_TYPE` 跳过 autoconfig，驱动按 `tx_loadsz=16` 在每次 THRE 中断连写 16 字节 THR，而 RTL 只有 1 字节保持寄存器，实板仅首字节发出；仿真因 `SERIAL_PHY=0` 时 `tx_busy` 恒 0 而掩盖。修复：DTS 改 **`compatible="ns16550"`**（`fifo_size=1`/`tx_loadsz=1`），且 `rv_uart` 的 IIR 始终报告无 FIFO（`IIR[7:6]=00`）。
4. **串口命令无回显（RX PHY 两处缺陷）**：`rv_uart_phy` 起始位检测后计时 `CPB+CPB_HALF-1`（1.5 bit，采到数据 bit0）且末位拼字节写成 `{rx_in, rshift[7:1]}`（丢弃 bit0）。修复为 `CPB_HALF-1` 与 `{rx_in, rshift[6:0]}`；`scripts/test_uart_phy.sh` 环回 10 字节全对。仿真走 `+stdin` 旁路 PHY 故此前未暴露。
5. **`mip` 读改写锁存 SEIP → 中断风暴**：OpenSBI 在 UART 外部中断挂起时执行 `csr_clear(CSR_MIP, MIP_STIP)`，旧实现把 `csr_rdata` 中的硬件 `irq_seip` 锁进 `mip_sw_q[9]` 永久保持，内核反复进中断却 claim 不到源（shell 回显几个字符后卡死，`UART_DBG=0x40000560`、`PLIC_DBG=0x900` 恒定）。修复见 3.6，新增 `test_mip_rmw.S`。
6. **启动门残留魔数 → 随机冻结与内核 Oops**：DDR 在 FPGA 重配置间不清零，旧 RVGO 残留使核在 FSBL `ps7_init()` 后立刻运行上一轮脏镜像，随后 loader 覆盖正在运行的内核数据区（证据：`Freeing initrd memory: 1132K`、新程序 not found、`kmem_cache_free`/`unmap_page_range` Oops）。修复为 RVLD→RVGO 两阶段握手（见 4.3）。
7. **AMO 读使能与 AXI 写对齐**：`dmem_re` 补入 `m_is_amo` 读使能（与 `m_is_load` 逻辑或）解决 OpenSBI `spin_lock` 死锁；`rv_cache` AR/AW 字对齐解决 OpenSBI `firmware region` sanity check 失败。
8. **缓存平台暴露的核心修复**：取指缺页精确性（见 3.1）、`fetch_advance` 改用 `!(ex_valid && ex_exc)`、前递与异常解耦（见 3.3）。
9. **JTAG/串口稳定性**：`usbipd attach --wsl --busid <USB_BUSID>` 需 WSL 运行中；FTDI 空闲可能掉线（`usbipd list` 由 Attached 变 Shared、xsdb 显示 `(closed)`），重插 JTAG USB 线恢复；若 `hw_server` 被杀后 Adept 段不足 8，执行 `usbipd detach` 再 `attach`。

### 9.4 后续优化方向

按收益/成本排序（不改变 ISA 与软件栈的前提下）：

| 优先级 | 方向 | 目标瓶颈 | 预期收益 | 改动量 / 风险 |
|---|---|---|---|---|
| 1 | TLB 8 → 16/32 项 + PTW 优化（PTE 缓存/合并 AXI 读） | `mmu_stress` 4.740 s、`sieve` | `mmu_stress` −20~40%，`sieve` −5~10% | 中；需先腾出时序余量 |
| 2 | 非阻塞 cache fill（MSHR + 请求重放） | 阻塞式 4-beat AXI fill | `rvbench` −5~15%，真实负载更明显 | 高 |
| 3 | D-cache 写回（现为写直达） | 连续 store 占 AXI 写带宽 | 写密集负载 −10~20% | 高；脏行/I-cache snoop/DMA 一致性 |
| 4 | I-cache 8 → 16 KB | 指令缺失 | 2~5% | 低，但增加 LUT 与时序压力 |
| 5 | 动态分支预测（2 位 BHT） | 静态预测 | <3%（3 级流水惩罚仅 1 拍） | 中，收益低 |
| 6 | 提频至 50 MHz | 全局 | ~+31% | 很高；EX 拆级 + CSR/TLB 寄存 + pblock |

软件侧（不改变硬件）：将 `rvbench.c` 的逐 bit CRC32 改为 256 项查表法，可将 `crc` 从 0.701 s 降至约 0.10–0.15 s、`rvbench` 总降至约 0.63–0.68 s；这属于算法优化而非 CPU 能力提升。若允许扩展 ISA，加入 `Zbkb` 的 `clmul`/`clmulh` 可将 CRC 压至 0.02–0.05 s，但需同步工具链与软件栈。

---

## 附录 A：文件索引、性能演进与历史基线

### A.1 文件与目录索引

| 目录 / 文件 | 作用 |
|---|---|
| `rtl/core/rv_core.v`、`rv_csr.v`、`rv_alu.v`、`rv_regfile.v`、`rv_defs.vh` | RV32IMA 三级流水 CPU 核 |
| `rtl/soc/rv_cache.v` | I/D cache、posted 写缓冲、AXI4 master、PTW 未缓存通路 |
| `rtl/soc/rv_soc_zynq.v`、`rv_zynq_top.v`、`rv_soc.v` | Zynq 平台 SoC、PL 顶层、零等待仿真 SoC |
| `rtl/soc/rv_clint.v`、`rv_plic.v`、`rv_uart.v`、`rv_uart_phy.v`、`rv_clk_gate.v`、`rv_axi_ctrl.v` | 外设与辅助模块 |
| `rtl/soc/bootrom.mem`、`images/bootrom.bin` | PL Boot ROM（由 `sw/boot/bootrom.S` 汇编） |
| `sw/tests/*.S`、`sw/soc/*.S` | 核心裸机 11 项与 SoC 4 项测试 |
| `sw/demo/rvbench.c`、`mmu_stress.c`、`irq_lat.c` | initramfs 内置演示与基准套件 |
| `sw/boot/bootrom.S`、`sw/ps/*`、`sw/dts/rv_soc.dts` | Boot ROM、PS FSBL/loader、设备树 |
| `tb/core/sim_main.cpp`、`tb/soc/*` | Verilator 测试平台 |
| `fpga/build_zynq.tcl`、`fpga/microzus20.xdc`、`fpga/proj/` | Vivado 工程、约束、比特流与实现报告 |
| `scripts/` | 构建、镜像打包、仿真、上板与串口脚本 |
| `build/` | 构建脚本、COM4 捕获工具、调试辅助脚本、里程碑验证日志 |

### A.2 性能演进（实板 full 模式，33.333 MHz → 38.095 MHz）

| 阶段 | `rvbench` total | `divmod` | `matmul` | `mmu_stress` | 关键变化 |
|---|---|---|---|---|---|
| 优化前 | 3.136 s（1.02 M ops/s） | 0.279 s | 0.506 s | 16.345 s | 无 posted 写缓冲、静态预测、radix-2 除法、8 KB D-cache |
| CPU 优化后 | 1.544 s（2.07 M ops/s） | 0.140 s | 0.188 s | 5.798 s | 8 条目 posted 写缓冲、静态分支预测、radix-4 除法、16 KB D-cache |
| radix-256 除法 + 两阶段门 | 1.469 s（2.18 M ops/s） | **0.065 s** | 0.189 s | 5.758 s | 6 拍/除法、修复 DDR 残留魔数 |
| D-cache 32 KB | 1.412–1.416 s（2.26–2.27 M ops/s） | 0.066 s | **0.137–0.138 s** | 5.495–5.508 s | 消除冲突缺失 |
| **乘法 2 拍流水 + 38.095 MHz** | **1.233–1.239 s（2.58–2.60 M ops/s）** | 0.060–0.062 s | 0.127–0.128 s | **4.740–4.741 s** | 提频 +14.3%，时序 +0.151 ns |

各阶段校验和完全一致，见 7.4。验证日志：`build/com4_demo2.log`（优化前）、`build/com4_opt_demo.log`（CPU 优化）、`build/com4_final_demo.log`（radix-256 + 门修复）、`build/com4_dc32k_fixed_demo.log`/`_demo2.log`（32 KB D-cache）、`build/com4_clk38m_demo.log`/`_demo2.log`（当前）。

### A.3 P0 / P1 / P2 历史基线

- **P0（QEMU virt）**：`qemu-system-riscv32 -M virt -m 128M -bios fw_jump.elf -kernel Image ...`，`scripts/p0_qemu_boot.py` 自动等待 `login:` → root 登录 → `uname -a`/`cat /proc/cpuinfo`/`cat /proc/version`/`ls -l /` → `poweroff -f`，7/7 通过；`/proc/cpuinfo` 显示 `mmu: sv32`。构建环境适配：WSL 继承 Windows PATH 含空格导致 Buildroot 依赖检查失败（构建脚本重置 PATH）；wget 经代理 TLS 中断（用 curl shim + 阿里云镜像预下载）；Alma perl 模块离线补齐（`p0_get_perlmods3.sh` 保留）。
- **P1（核心）**：核心 10/10（后扩展至 11/11）通过，含 M/A、PMP、Sv32/TLB；关键修复为异常陷入 `stvec` 后 `fetch_advance` 误判 `!ex_exc`（残留 `ex_instr=0` 使 `ex_exc` 恒 1，抑制 `i_miss` 导致取指 0 死循环），改为 `!(ex_valid && ex_exc)`。
- **P2（零等待 SoC）**：`rtl/soc/rv_soc.v` + 32 MB RAM + Boot ROM + CLINT/PLIC/16550/`sifive_test`；`tb/soc/soc_main.cpp` 支持 `+bios/+kernel/+initrd/+dtb/+bin/+rom/+stdin/+trace/+max_cycles`；OpenSBI 1.2 以 `FW_JUMP_FDT_ADDR=0x81F00000` 作为 **make 命令行参数**重建（`PLATFORM=generic PLATFORM_RISCV_ISA=rv32ima_zicsr_zifencei`），`fw_jump` 跳 `0x80400000`；Linux 6.1.44 + initramfs 启动到 shell，端到端 `223,837,043` 周期（Verilator 约 78 s），关机经 SBI SRST → `sifive_test` 写 `0x7777`。当时 4.75 MB `Image` 的裁剪与 `STRICT_KERNEL_RWX` 对齐优化见 5.1。

