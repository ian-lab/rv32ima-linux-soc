param(
    [string]$PortName = "COM4",
    [string]$OutFile  = (Join-Path (Split-Path $PSScriptRoot -Parent) "build\com4_div256_demo.log"),
    [int]$Baud = 115200,
    [int]$PromptTimeout = 240,
    [int]$CmdTimeout = 180,
    [string]$Commands = "uname -a;/demo/run_all.sh --quick;poweroff -f"
)
$ErrorActionPreference = "Stop"
$port = New-Object System.IO.Ports.SerialPort $PortName, $Baud, "None", 8, "One"
$port.ReadTimeout = 200
$port.WriteTimeout = 2000
$port.Open()
$sw = [System.IO.StreamWriter]::new($OutFile, $false, [System.Text.Encoding]::ASCII)
$sw.AutoFlush = $true
$acc = New-Object System.Text.StringBuilder

function Pump([int]$seconds) {
    $deadline = (Get-Date).AddSeconds($seconds)
    $buf = New-Object byte[] 4096
    while ((Get-Date) -lt $deadline) {
        try {
            $n = $port.Read($buf, 0, $buf.Length)
            if ($n -gt 0) {
                $s = [System.Text.Encoding]::ASCII.GetString($buf, 0, $n)
                $sw.Write($s)
                [void]$acc.Append($s)
            }
        } catch [System.TimeoutException] {
        }
    }
}

function WaitFor([string]$pattern, [int]$timeoutSec, [int]$mark) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    $buf = New-Object byte[] 4096
    while ((Get-Date) -lt $deadline) {
        try {
            $n = $port.Read($buf, 0, $buf.Length)
            if ($n -gt 0) {
                $s = [System.Text.Encoding]::ASCII.GetString($buf, 0, $n)
                $sw.Write($s)
                [void]$acc.Append($s)
                $tail = $acc.ToString($mark, $acc.Length - $mark)
                if ($tail -match $pattern) { return $true }
            }
        } catch [System.TimeoutException] {
        }
    }
    return $false
}

try {
    Write-Output "WAIT_PROMPT"
    $ok = WaitFor '~ # ' $PromptTimeout 0
    Write-Output "PROMPT=$ok"
    if (-not $ok) { exit 2 }
    foreach ($cmd in ($Commands -split ';')) {
        $c = $cmd.Trim()
        if ($c -eq "") { continue }
        $mark = $acc.Length
        Start-Sleep -Milliseconds 300
        $port.Write($c + "`r")
        Write-Output "SENT: $c"
        if ($c -match 'poweroff|reboot|halt') {
            Pump 6
            break
        }
        $r = WaitFor '~ # ' $CmdTimeout $mark
        Write-Output "  RESP=$r"
    }
} finally {
    $sw.Close()
    $port.Close()
}
Write-Output "AUTO_DONE"
