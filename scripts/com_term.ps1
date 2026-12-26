param(
    [string]$PortName = "COM4",
    [int]$Baud = 115200,
    [string]$LogFile = ""
)
# Interactive serial terminal for the board console (CH340 on COM4).
# Usage (Windows PowerShell / PowerShell 7):
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\com_term.ps1
# Keys are forwarded to the board; board output is printed live and (if
# -LogFile is given) appended to a text file.
#   Ctrl-C : forwarded to the board (interrupts the running guest command)
#   Ctrl-] : exit this terminal (the board keeps running)
$ErrorActionPreference = "Stop"
$port = New-Object System.IO.Ports.SerialPort $PortName, $Baud, "None", 8, "One"
$port.ReadTimeout = 50
$port.WriteTimeout = 1000
$port.Open()
$log = $null
if ($LogFile -ne "") {
    $log = [System.IO.StreamWriter]::new($LogFile, $true, [System.Text.Encoding]::ASCII)
    $log.AutoFlush = $true
}
$buf = New-Object byte[] 4096
Write-Host "[com_term] $PortName @ $Baud 8N1, Ctrl-C = send ^C, Ctrl-] = quit" -ForegroundColor Cyan
try {
    while ($true) {
        # 1. drain board -> console
        try {
            $n = $port.Read($buf, 0, $buf.Length)
            if ($n -gt 0) {
                $s = [System.Text.Encoding]::ASCII.GetString($buf, 0, $n)
                [Console]::Out.Write($s)
                [Console]::Out.Flush()
                if ($log) { $log.Write($s) }
            }
        } catch [System.TimeoutException] {
        }
        # 2. console -> board
        while ([Console]::KeyAvailable) {
            $k = [Console]::ReadKey($true)
            if ($k.KeyChar -eq [char]0x1D -or $k.Key -eq [ConsoleKey]::F10) {
                return
            } elseif ($k.Key -eq [ConsoleKey]::Enter) {
                $port.Write("`r")
            } elseif ($k.Key -eq [ConsoleKey]::Backspace) {
                $port.Write([string][char]0x7F)
            } else {
                $c = $k.KeyChar
                if ($c -ne [char]0) { $port.Write([string]$c) }
            }
        }
        Start-Sleep -Milliseconds 10
    }
} finally {
    if ($log) { $log.Close() }
    $port.Close()
    Write-Host "`n[com_term] closed" -ForegroundColor Cyan
}
