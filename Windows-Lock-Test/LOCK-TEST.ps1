# Non-destructive, one STUN request and one HTTPS HEAD per round.
# Start the existing USB forwarder and TUN first; disconnect other Internet links.
$ErrorActionPreference = 'Stop'
Write-Host "USB Gaming Bridge - 2 minute lock-screen test"
Write-Host "First two readings with the screen ON; then lock the phone."
Write-Host "After 60 seconds, unlock it. Press Ctrl+C to end early."
$server = $null
try {
    $server = [System.Net.Dns]::GetHostAddresses('stun.l.google.com') |
        Where-Object { $_.AddressFamily -eq [Net.Sockets.AddressFamily]::InterNetwork } |
        Select-Object -First 1
} catch {
    Write-Host "STUN DNS lookup failed; the UDP part will report SKIP."
}
$end = [DateTime]::UtcNow.AddMinutes(2)
$round = 0
while ([DateTime]::UtcNow -lt $end) {
    $round++
    $stamp = Get-Date -Format 'HH:mm:ss'
    $http = 'FAIL'
    $udpStatus = 'SKIP'
    & curl.exe --proxy socks5h://127.0.0.1:1080 --noproxy none.invalid --connect-timeout 4 --max-time 8 -s -I -o NUL https://www.google.com
    if ($LASTEXITCODE -eq 0) { $http = 'OK' }
    if ($server) {
        $udpStatus = 'FAIL'
        $udp = $null
        $rng = $null
        try {
            $udp = New-Object Net.Sockets.UdpClient
            $udp.Client.ReceiveTimeout = 3500
            $udp.Connect($server,19302)
            $packet = New-Object byte[] 20
            $packet[1] = 1
            $packet[4] = 0x21; $packet[5] = 0x12
            $packet[6] = 0xA4; $packet[7] = 0x42
            $id = New-Object byte[] 12
            $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
            $rng.GetBytes($id)
            [Array]::Copy($id,0,$packet,8,12)
            [void]$udp.Send($packet,$packet.Length)
            $peer = [Net.IPEndPoint]::new([Net.IPAddress]::Any,0)
            $response = $udp.Receive([ref]$peer)
            if ($response.Length -ge 20 -and $response[0] -eq 1 -and $response[1] -eq 1) {
                $matches = $true
                for ($i=4; $i -lt 20; $i++) {
                    if ($response[$i] -ne $packet[$i]) { $matches = $false }
                }
                if ($matches) { $udpStatus = 'OK' }
            }
        } catch {
            # A timeout is expected if the app is suspended or the STUN site is blocked.
        } finally {
            if ($null -ne $udp) { $udp.Dispose() }
            if ($null -ne $rng) { $rng.Dispose() }
        }
    }
    $color = if ($http -eq 'OK' -and $udpStatus -eq 'OK') { 'Green' } else { 'Yellow' }
    Write-Host "$stamp | Round $round | TCP: $http | UDP: $udpStatus" -ForegroundColor $color
    Start-Sleep -Seconds 5
}
Write-Host "Finished. Keep the output and check the iPhone's task status and UDP counters."
