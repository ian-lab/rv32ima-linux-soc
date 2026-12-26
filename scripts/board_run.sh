#!/bin/bash
. "$(dirname "${BASH_SOURCE[0]}")/../scripts/rv_env.sh"
#=============================================================================
# board_run.sh - program the MicroZus-20 (XC7Z020) over JTAG and start the
# self-developed RISC-V Linux SoC without any SD card.
#
# Two-stage JTAG boot (same proven flow as riscv-soc-z7020):
#   1. fpga -f  <bit>            program the PL bitstream
#   2. dow fsbl.elf  + con       Cortex-A9 core0 runs from OCM (0x0000_0000):
#                                ps7_init() (PLL/DDR3 calibration/MIO),
#                                ps7_post_config() (level shifters, FPGA
#                                resets, AFI0 32-bit), UART1 log, then parks
#                                with magic 0x52564653 at OCM 0x0002FFE0 and
#                                ps7_init() result at 0x0002FFE4 (low OCM is
#                                only 192 KB: 0x0000_0000..0x0002_FFFF)
#   3. dow rv_loader.elf + con   loader at DDR 0x1800_0000 copies the
#                                RISC-V images (OpenSBI+Linux+initrd+DTB)
#                                into DDR 0x1000_0000.. and then writes the
#                                "RVGO" gate word to DDR 0x11FF_FF00 (RISC-V
#                                0x81FF_FF00).  The PL boot ROM polls that
#                                word through an uncached window and jumps
#                                to OpenSBI.  No PS->PL GP0 transaction is
#                                used at all (a GP0 access from the A9 has
#                                been observed to wedge this board's PS).
#   4. xsdb polls the OCM progress mirror (0x2FFE8: 0x11 loader running,
#      0x22 images copied, 0x33 gate written) through the APU debug target
#      and reports BOOTED.  The Linux console is on the external USB-TTL
#      wired to JM1: R19(JM1-9)=txd, T19(JM1-10)=rxd, GND=JM1-12, 115200.
#
# Run inside WSL as root (needs usbipd-attached FTDI JTAG 0403:6014):
#   wsl -d AlmaLinux-8 -u root -- bash "<repo>/scripts/board_run.sh"
#
# Optional env / args:
#   board_run.sh [bitfile]
#   FSBL=... LOADER=... HW_PORT=3212
#=============================================================================
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIT="${1:-${BIT:-$ROOT/fpga/proj/rv_zynq.runs/impl_1/rv_soc_bd_wrapper.bit}}"
FSBL="${FSBL:-$ROOT/sw/ps/fsbl.elf}"
LOADER="${LOADER:-$ROOT/sw/ps/rv_loader.elf}"
PORT="${HW_PORT:-3212}"
export LD_LIBRARY_PATH=${RV_SDK}/lib/lnx64.o
export PATH=${RV_SDK}/bin:/usr/local/bin:/usr/bin:/bin

kill_hwserver() {
    local pids id
    pids=$(pgrep -x hw_server 2>/dev/null)
    [ -n "$pids" ] && kill -9 $pids 2>/dev/null
    pids=$(pgrep -f 'lnx64.o/hw_server' 2>/dev/null)
    [ -n "$pids" ] && kill -9 $pids 2>/dev/null
    # Killing hw_server leaves stale SysV shm segments behind (nattch=0);
    # DPCOMM init then fails with "FTDMGR wasnt properly initialized"
    # (Adept segments stay at 1-2 instead of 8). Remove them.
    ipcrm -a 2>/dev/null
    rm -f /tmp/digilent-adept2-* /dev/shm/digilent-adept2-* 2>/dev/null
    return 0
}

fail() {
    echo "BOARD_RESULT: FAIL ($1)"
    kill_hwserver
    exit 1
}

# --- 0. prechecks ---
[ -f "$BIT" ] || fail "bitfile not found: $BIT"
[ -f "$FSBL" ] || fail "fsbl not found: $FSBL"
[ -f "$LOADER" ] || fail "loader not found: $LOADER"
ls -la "$BIT" "$FSBL" "$LOADER"

if ! lsusb 2>/dev/null | grep -q '0403:6014'; then
    fail "JTAG not visible in WSL (run usbipd attach --wsl first)"
fi

# --- 1. start hw_server + Adept 8-segment gate ---
SEGS=0
# udev is masked in this WSL distro, so the vhci usb device nodes stay 0600
chmod 666 /dev/bus/usb/001/* 2>/dev/null
for init_try in 1 2 3; do
    kill_hwserver
    sleep 2

    setsid nohup hw_server -s tcp::$PORT > /tmp/hw_board.log 2>&1 < /dev/null &
    for poll in 1 2 3 4 5 6; do
        sleep 4
        SEGS=$(ls /tmp/digilent-adept2-* 2>/dev/null | wc -l)
        [ "$SEGS" -ge 8 ] && break
    done

    if ! pgrep -x hw_server >/dev/null; then
        echo "INIT_TRY $init_try: hw_server did not start"
        tail -20 /tmp/hw_board.log 2>/dev/null
        continue
    fi
    echo "ADEPT_SEGMENTS: $SEGS (expect 8) [try $init_try]"
    [ "$SEGS" -ge 8 ] && break
    sleep 3
done

if [ "$SEGS" -lt 8 ]; then
    fail "adept init incomplete after 3 tries (segments=$SEGS) -> re-attach usbipd device"
fi

# --- 2. single xsdb session: program bit + FSBL + loader + poll ---
cat > /tmp/board_session.tcl <<TCLEOF
connect -host 127.0.0.1 -port $PORT

puts "=== TARGETS ==="
puts [targets]

set chain ""
for {set i 0} {\$i < 6} {incr i} {
    if {[catch {set chain [jtag targets]} e]} {
        puts "JTAG_SCAN_ERR \$i: \$e"
    }
    if {[string first "Digilent" \$chain] >= 0} { break }
    after 1500
}
puts "JTAG_CHAIN: \$chain"
if {[string first "Digilent" \$chain] < 0} {
    puts "BOARD_RESULT: FAIL (JTAG cable not enumerated - check board power / JTAG USB)"
    exit 3
}

# Program the bitstream. Reset the system first: repeated fpga -f without a
# system reset has been seen to leave the HP0 read path stuck.
set bit "$BIT"
set ok 0
for {set attempt 0} {\$attempt < 3 && !\$ok} {incr attempt} {
    foreach filt {{name =~ "*APU*"} {name =~ "*xc7z020*"}} {
        if {[catch {targets -set -nocase -filter \$filt} e]} {
            puts "  select fail: \$e"
            continue
        }
        puts "  target: [targets]"
        catch {rst -system}
        after 500
        if {![catch {fpga -f \$bit} err]} { set ok 1; break }
        puts "  fpga -f fail: \$err"
    }
    if {!\$ok} { after 1000 }
}
if {!\$ok} {
    puts "BOARD_RESULT: FAIL (fpga -f)"
    exit 1
}
puts "BIT_OK"
after 500

# --- stage 1: FSBL on core0 from OCM ---
# NOTE: quote the paths in Tcl - the workspace path contains a space, and an
# unquoted "dow /mnt/c/.../<workspace with spaces>/..." is parsed as extra arguments.
set fsbl "$FSBL"
set loader "$LOADER"
if {[catch {targets -set -nocase -filter {name =~ "*Cortex-A9*#0*"}} e]} {
    puts "CORE0_SELECT_FAIL: \$e"
    puts "BOARD_RESULT: FAIL (core0 select)"
    exit 1
}
if {[catch {rst -cores} e]} { puts "rst_cores_fail: \$e" }
if {[catch {dow \$fsbl} e]} {
    puts "DOW_FSBL_FAIL: \$e"
    puts "BOARD_RESULT: FAIL (dow fsbl)"
    exit 1
}
puts "FSBL_DOWNLOADED"
con

set fsbl_ok 0
set fsbl_res "none"
for {set i 0} {\$i < 30} {incr i} {
    after 500
    catch {stop}
    if {[catch {set m [mrd 0x0002FFE0 1]} e]} { continue }
    if {[string first "52564653" \$m] >= 0} {
        set fsbl_ok 1
        set fsbl_res [mrd 0x0002FFE4 1]
        break
    }
}
catch {stop}
if {!\$fsbl_ok} {
    puts "BOARD_RESULT: FAIL (fsbl handshake timeout)"
    exit 1
}
puts "FSBL_READY: magic=\$m result=\$fsbl_res"
if {[string first "00000000" \$fsbl_res] < 0} {
    puts "BOARD_RESULT: FAIL (ps7_init failed: result=\$fsbl_res)"
    exit 1
}

# --- stage 2: loader from DDR 0x1800_0000 ---
if {[catch {dow \$loader} e]} {
    puts "DOW_LOADER_FAIL: \$e"
    puts "BOARD_RESULT: FAIL (dow loader)"
    exit 1
}
puts "LOADER_DOWNLOADED"
con
puts "LOADER_RUNNING"

# --- stage 3: poll the OCM progress mirror through the APU debug target ---
# The loader never touches the PL GP0 aperture and the A9 is never halted
# here: the APU target reads low OCM while core0 keeps running.
#   stage 0x11 loader running / 0x22 images copied / 0x33 gate written /
#   0xEE bad blob magic
set done 0
set last_line ""
for {set i 0} {\$i < 60} {incr i} {
    after 2000
    if {[catch {targets -set -nocase -filter {name =~ "*APU*"}} e]} {
        puts "APU_SELECT_FAIL \$i: \$e"
        continue
    }
    if {[catch {set ms [mrd 0x0002FFE8 1]} e]} {
        puts "OCM_READ_ERR \$i: \$e"
        continue
    }
    unset -nocomplain stage_h
    if {![regexp {:\\s*([0-9A-Fa-f]{8})} \$ms -> stage_h]} { continue }
    set stage_v 0
    scan \$stage_h %x stage_v

    set line [format "stage=%08x" \$stage_v]
    if {\$line ne \$last_line} {
        puts "STATUS_\$i: \$line"
        set last_line \$line
    }

    if {\$stage_v == 0x33} {
        puts "BOARD_RESULT: BOOTED (images in DDR, RVGO gate written - check the JM1 USB-TTL console)"
        set done 1
        break
    }
    if {\$stage_v == 0xEE} {
        puts "BOARD_RESULT: FAIL (loader reports bad image blob magic)"
        set done 1
        break
    }
}
if {!\$done} {
    puts "BOARD_RESULT: RUNNING (last: \$last_line - check the JM1 USB-TTL console)"
}
exit 0
TCLEOF

XSDK_BIN=${RV_SDK}/bin
if [ -x "$XSDK_BIN/loader" ]; then
    XSDB_RUN="$XSDK_BIN/loader -exec rdi_xsdb"
else
    XSDB_RUN="xsdb"
fi

OUT=$(timeout 600 $XSDB_RUN /tmp/board_session.tcl 2>&1)
echo "$OUT" > /tmp/board_xsdb.log
echo "$OUT" | grep -aE "JTAG_CHAIN|target:|select fail|fpga -f fail|BIT_OK|FSBL_|LOADER_|STATUS_|DOW_|rst_cores_fail|CORE0_SELECT_FAIL|APU_SELECT_FAIL|OCM_READ_ERR|BOARD_RESULT"
if ! echo "$OUT" | grep -qaE "BOARD_RESULT"; then
    echo "XSDB_RAW_BEGIN"
    echo "$OUT" | tail -25
    echo "XSDB_RAW_END"
fi

kill_hwserver

if echo "$OUT" | grep -qa "BOARD_RESULT: BOOTED"; then
    exit 0
fi
exit 1
