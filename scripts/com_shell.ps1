param(
    [string]$PortName = "COM4",
    [string]$OutFile  = (Join-Path (Split-Path $PSScriptRoot -Parent) "build\com4_shell.log"),
    [int]$Baud = 115200,
    [string]$Commands = "uname -a;echo HELLO_FROM_BOARD;cat /proc/cpuinfo;ls /;poweroff -f"
)
# Interactive serial check: wait for the shell prompt, send each command,
# capture the echo and response. Commands are separated by ';'.
$ErrorActionPreference = "Stop"
$port = New-Object System.IO.Ports.SerialPort $PortName, $Baud, "None", 8, "One"
$port.ReadTimeout = 200
$port.WriteTimeout = 2000
$port.Open()
$sw = [System.IO.StreamWriter]::new($OutFile, $false, [System.Text.Encoding]::ASCII)
$sw.AutoFlush = $true

function Read-Until([string]$pattern, [int]$timeoutSec) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    $sb = New-Object System.Text.StringBuilder
    $buf = New-Object byte[] 4096
    while ((Get-Date) -lt $deadline) {
        try {
            $n = $port.Read($buf, 0, $buf.Length)
            if ($n -gt 0) {
                $s = [System.Text.Encoding]::ASCII.GetString($buf, 0, $n)
                $sw.Write($s)
                [void]$sb.Append($s)
                if ($sb.ToString() -match $pattern) { return $true }
            }
        } catch [System.TimeoutException] {
        }
    }
    return $false
}

try {
    # Send a bare CR so the shell re-prints its prompt (the boot prompt may
    # have been printed before this port was opened).
    Start-Sleep -Milliseconds 300
    $port.Write("`r")
    $ok = Read-Until '~ # ' 10
    Write-Output "PROMPT=$ok"
    foreach ($cmd in ($Commands -split ';')) {
        $c = $cmd.Trim()
        if ($c -eq "") { continue }
        Start-Sleep -Milliseconds 300
        $port.Write($c + "`r")
        Write-Output "SENT: $c"
        $r = Read-Until '~ # ' 90
        Write-Output "  RESP=$r"
        if ($c -match 'poweroff|reboot|halt') { Start-Sleep -Seconds 3; break }
    }
} finally {
    $sw.Close()
    $port.Close()
}
Write-Output "SHELL_DONE $OutFile"
