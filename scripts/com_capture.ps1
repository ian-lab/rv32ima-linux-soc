param(
    [string]$PortName = "COM4",
    [string]$OutFile  = (Join-Path (Split-Path $PSScriptRoot -Parent) "build\com4.log"),
    [int]$Seconds = 120,
    [int]$Baud = 115200
)
# Capture the external USB-TTL (CH340 on JM1: R19/T19) console to a text file.
$ErrorActionPreference = "Stop"
$port = New-Object System.IO.Ports.SerialPort $PortName, $Baud, "None", 8, "One"
$port.ReadTimeout = 500
$port.NewLine = "`n"
$port.Open()
$sw = [System.IO.StreamWriter]::new($OutFile, $false, [System.Text.Encoding]::ASCII)
$sw.AutoFlush = $true
$deadline = (Get-Date).AddSeconds($Seconds)
$buf = New-Object byte[] 4096
try {
    while ((Get-Date) -lt $deadline) {
        try {
            $n = $port.Read($buf, 0, $buf.Length)
            if ($n -gt 0) {
                $sw.Write([System.Text.Encoding]::ASCII.GetString($buf, 0, $n))
            }
        } catch [System.TimeoutException] {
        }
    }
} finally {
    $sw.Close()
    $port.Close()
}
Write-Output "CAPTURE_DONE $OutFile"
