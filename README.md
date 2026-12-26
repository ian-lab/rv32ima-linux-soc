# 自研 RV32IMA Linux SoC

> 以尽可能少的逻辑资源，从零实现一颗可运行完整 Linux 并进入交互式 shell 的自研 RISC-V 处理器与最小 SoC。

> **署名声明：本项目全部由 AI 完成。** 处理器与 SoC RTL 设计、软件栈适配、FPGA 工程、构建与验证脚本、设计文档、调试分析与性能优化均由 AI 自主编写与完成；人类仅提供目标硬件平台、工具链环境与必要的操作授权。

| 项目 | 内容 |
|---|---|
| 实现方式 | **全部由 AI 完成**（架构设计、RTL、软件栈、FPGA 工程、脚本、文档、调试与优化） |
| 许可证 | MIT（见 [LICENSE](LICENSE)） |
| 目标板 | MicroZus-20（XC7Z020-2CLG400I，Zynq-7000：PL 85K LC + PS 双核 Cortex-A9 + 1 GB DDR3） |
| 当前工作点 | 38.095238 MHz｜RV32IMA + Sv32 + PMP｜32 KB D-cache｜Linux 6.1.44 + OpenSBI 1.2 + musl/busybox |
| 时序 | WNS +0.151 ns、WHS +0.065 ns、0 failing（xc7z020-2，Vivado 2018.3） |
| 资源 | LUT 30,763（57.83%）、FF 10,414（9.79%）、BRAM 0、DSP 12 |
| 验证状态 | 核心裸机 11/11、Zynq 仿真 3/3、Linux 端到端仿真、实板全量 `demo` 连续两次 PASS |

## 主要特性

- **自研三级流水核**（`rtl/core/rv_core.v`）：IF/EX/MEM，静态分支预测（JAL 与向后条件分支预测跳转）、MEM→EX 前递、精确异常与串行化、CSR/Sv32 MMU/PMP/CLINT/PLIC。
- **M/A 扩展**：单周期 ALU、2 拍流水乘法（12 个 DSP48E1）、radix-256 恢复余数除法（6 拍/次）、LR/SC 与全部 AMO。
- **存储层次**：8 KB 直接映射 I-cache、32 KB 直接映射 16 B 行 D-cache（写直达 + 无写分配 + 8 条目 posted 写缓冲）、AXI4 master 经 SmartConnect 接 PS `S_AXI_HP0`。
- **无 SD 卡两段加载启动**：Cortex-A9 FSBL（OCM）→ DDR loader → 两阶段 `RVLD`→`RVGO` 启动门握手释放 PL RISC-V 核。
- **固定 ISA 软件栈**：全套按 `-march=rv32ima_zicsr_zifencei -mabi=ilp32 -mno-relax` 编译，无 C/F/D/V 扩展，ilp32 软浮点。

## 硬件平台与启动架构

```
JTAG
  └─ Cortex-A9 FSBL (OCM) ─→ rv_loader.elf (DDR 0x1800_0000)
       ├─ ps7_init() / ps7_post_config()
       ├─ 拷贝 OpenSBI / Image / initramfs / DTB 至物理 DDR 0x1000_0000..
       └─ 写 RVLD → RVGO 启动门 (0x11FF_FF00)
            └─ PL Boot ROM (RV32) ─→ OpenSBI 1.2 ─→ Linux 6.1.44 ─→ ~ #
```

PL 使用 PS `FCLK_CLK0 = 38.095238 MHz`（533.333/14 精确整分频）；PS 不访问 PS→PL GP0 控制口，启动链路完全通过自身 DDR 端口与启动门完成。RISC-V 物理地址经 `DDR_BASE = 0x1000_0000` 平移到 PS DDR，完整地址映射见 `docs/design.md` 第 2.2 节。

## 目录结构

| 目录 | 内容 |
|---|---|
| `rtl/core/` | RV32IMA 三级流水 CPU 核、CSR、ALU、寄存器堆 |
| `rtl/soc/` | Cache/AXI4 master、Zynq SoC、CLINT/PLIC/16550、Boot ROM |
| `sw/` | Boot ROM、PS FSBL/loader、设备树、裸机测试、initramfs demo 程序 |
| `tb/` | Verilator 核心与 SoC 测试平台 |
| `fpga/` | Vivado 2018.3 一键构建脚本与 MicroZus-20 引脚约束 |
| `scripts/` | 镜像打包、仿真、上板与串口脚本；`rv_env.sh` 环境配置 |
| `build/` | 比特流构建脚本、COM4 自动抓取工具、里程碑验证日志 |
| `docs/design.md` | 完整设计文档（架构、实现、验证、操作手册、问题归档） |

## 快速开始

以下命令在 WSL `AlmaLinux-8` root 下执行，工作目录为本仓库根目录。Windows 侧 JTAG/串口操作见 `docs/design.md` 第 8.3 节。

### 1. 配置本机工具链路径

脚本统一从 `scripts/rv_env.sh` 读取以下变量，默认指向 `$HOME` 下的常规安装位置：

| 变量 | 用途 |
|---|---|
| `RV_TOOLCHAIN` | `xpack-riscv-none-elf-gcc` 目录 |
| `RV_XILINX` / `RV_SDK` / `RV_VIVADO` | Xilinx 2018.3 安装根目录及 SDK/Vivado 子目录 |
| `RV_BUILDROOT` / `RV_P0` | Buildroot 构建目录与预编译主机工具目录 |
| `RV_USB_BUSID` / `RV_COM_PORT` | Windows 侧 JTAG USB 总线号与串口号 |

本机路径不同时，在 `scripts/rv_env.local.sh`（已由 `.gitignore` 排除，不会提交）中覆盖即可，或直接导出环境变量。

### 2. 构建镜像与比特流

```bash
source scripts/rv_env.sh

# RTL / BD / 时钟改动后：重建比特流并导出 ps7_init.c/.h/.tcl
bash build/build_bit.sh

# 时钟 / DTB / initramfs / demo 改动后：重建启动镜像与 PS ELF（顺序不可颠倒）
bash scripts/make_zynq_images.sh && bash scripts/build_ps_app.sh

# 仅重编 demo / initramfs
bash scripts/build_demos.sh build/demos && bash scripts/build_initramfs.sh
```

> 修改时钟后必须重跑 `make_zynq_images.sh`（更新 DTB `timebase-frequency`）和 `build_ps_app.sh`（重编 `fsbl.elf` 使 `ps7_init.c` 输出新分频，并重打 loader 内嵌镜像）。

### 3. 仿真回归

```bash
export PATH="$RV_TOOLCHAIN/bin:$PATH"

REBUILD=1 bash scripts/run_tests.sh                 # 核心裸机 11 项
REBUILD=1 bash scripts/run_zynq.sh all              # Zynq SoC 4 项
bash build/sim_demo_test.sh                         # Linux demo --quick 端到端
```

### 4. 上板加载

Windows 侧用 `usbipd attach --wsl --busid <USB_BUSID>` 将 FTDI JTAG 挂入 WSL，保持 COM4 打开并启动抓取，然后在另一个终端执行：

```bash
scripts/board_run.sh
```

CP2102 输出 `[FSBL]` / `[PS]` 加载日志，外接 CH340（COM4）输出 RISC-V Linux 控制台。进入 `~ # ` 后输入 `demo` 运行全套基准与压力测试，`poweroff -f` 关机。完整接线、拨码与调试要点见 `docs/design.md`。

## 验证与性能

实板 full 模式（`rvbench` 为综合基准，`mmu_stress` 为 4 MB 匿名映射缺页/`mprotect`/COW 压力，`irq_lat` 为 10 ms 周期定时唤醒延迟）：

| 阶段 | `rvbench` total | `divmod` | `matmul` | `mmu_stress` | 关键变化 |
|---|---|---|---|---|---|
| 优化前 | 3.136 s（1.02 M ops/s） | 0.279 s | 0.506 s | 16.345 s | 无 posted 写缓冲、静态预测、radix-2 除法、8 KB D-cache |
| CPU 优化后 | 1.544 s（2.07 M ops/s） | 0.140 s | 0.188 s | 5.798 s | 8 条目 posted 写缓冲、radix-4 除法、16 KB D-cache |
| radix-256 + 两阶段门 | 1.469 s（2.18 M ops/s） | 0.065 s | 0.189 s | 5.758 s | 6 拍/除法、修复 DDR 残留魔数 |
| 32 KB D-cache | 1.412–1.416 s | 0.066 s | 0.137–0.138 s | 5.495–5.508 s | 消除冲突缺失 |
| **乘法 2 拍流水 + 38.095 MHz** | **1.233–1.239 s（2.58–2.60 M ops/s）** | 0.060–0.062 s | 0.127–0.128 s | **4.740–4.741 s** | 提频 +14.3%、时序 +0.151 ns |

当前实板 `irq_lat` avg 1.790–1.800 ms、`missed=0`；各阶段校验和完全一致。验证日志见 `build/com4_*.log`。

## 已知限制

- WFI 当前按 NOP 执行，未实现真正休眠。
- Cache miss 为阻塞式（无 MSHR/请求重放），D-cache 写直达、无写分配。
- I/D TLB 各 8 项，PTW 走未缓存单拍 AXI，是内存压力测试的主要剩余开销。
- 当前 WNS 仅 +0.151 ns，扩容核心逻辑前需先通过布局约束或降低目标频点腾出余量。

## 许可证

本项目采用 [MIT License](LICENSE)。由 Xilinx SDK 生成的 `sw/ps/ps7_init.c/.h/.tcl`、Xilinx IP 以及外部工具链/软件栈遵循各自上游许可，不在本 MIT 授权范围内。

完整的架构说明、设计权衡、已放弃方案与板级问题根因归档见 **[docs/design.md](docs/design.md)**。
