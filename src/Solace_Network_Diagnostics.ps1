<#
    Solace Network Diagnostics
    Solace  |  by NotEvilKitty  |  https://solaceclient.com
    -------------------------------
    A read-only network check for Solace players.

    What it does:
      - Collects basic PC and network adapter information
      - Measures latency, jitter, packet loss and spikes
      - Tests DNS, the route to Solace (traceroute + router-by-router test)
      - Does real Minecraft Java status pings and Bedrock pings
      - Saves ONE report file on your Desktop ("Solace Network Diagnostics Report.txt"),
        with a detailed run log at the bottom for debugging

    What it does NOT do:
      - It does not change any settings (network, registry, firewall, system)
      - It does not upload anything. You decide what to send to staff.
      - It does not read passwords, browser data, files, Wi-Fi names or MAC addresses

    Online lookups (only if you say YES at the start):
      - ipinfo.io / ipify.org: to see your public IP, ISP and rough location,
        and the rough location of routers on the path to our server.

    Run "Solace Network Diagnostics.exe", or:
      powershell -NoProfile -ExecutionPolicy Bypass -File .\Solace_Network_Diagnostics.ps1
#>

param(
    [switch]$AllowLookups,    # skip the question and allow online lookups
    [switch]$NoLookups,       # skip the question and do NOT do online lookups
    [switch]$LoadTest,        # run the optional bufferbloat (load) test
    [switch]$Quick            # shorter tests (for staff testing)
)

# =====================================================================
#  SETTINGS - change these if the server address or ports change
# =====================================================================
$Config = [ordered]@{
    ServerHost          = 'projectsmp.org'   # address players type
    JavaPort            = 25565
    BedrockPort         = 19132
    ServerCountry       = 'SG'               # where our servers are (2-letter code)
    StabilitySeconds    = 120                # main ping test length
    JavaPingEverySec    = 15                 # Minecraft status ping during the stability test
    PingTimeoutMs       = 1000
    JavaStatusAttempts  = 5
    BedrockPingAttempts = 8
    TcpConnectAttempts  = 5
    TracerouteMaxHops   = 30
    HopTestPings        = 30                 # router-by-router test (pings per router)
    RunPathPing         = $false             # Windows pathping stops at the first silent router, so it is off by default
    PathPingQueries     = 25
    MaxHopLookups       = 25
    ReferenceHosts      = @('1.1.1.1', '8.8.8.8')
    DnsTestServers      = @('1.1.1.1', '8.8.8.8')
    LoadTestBytes       = 25000000           # ~25 MB, only if load test is chosen
    LoadTestUrl         = 'https://speed.cloudflare.com/__down?bytes='
}
$ScriptVersion = '1.1.0'
$ReportName    = 'Solace Network Diagnostics Report.txt'

if ($Quick) {
    $Config.StabilitySeconds    = 30
    $Config.JavaStatusAttempts  = 3
    $Config.BedrockPingAttempts = 3
    $Config.TcpConnectAttempts  = 3
    $Config.RunPathPing         = $false
    $Config.HopTestPings        = 10
}

# =====================================================================
#  BASIC SETUP
# =====================================================================
$ErrorActionPreference = 'Continue'
$ProgressPreference    = 'SilentlyContinue'
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
} catch { }

$Script:StartTime = Get-Date
$Error.Clear()
$Script:Tests     = New-Object System.Collections.ArrayList   # test status list
$Script:Findings  = New-Object System.Collections.ArrayList   # problems / notes
$Script:IpInfoCache = @{}
$Script:LookupCount = 0

$Data = [ordered]@{
    meta        = [ordered]@{}
    consent     = [ordered]@{}
    system      = [ordered]@{}
    network     = [ordered]@{}
    publicInfo  = [ordered]@{}
    dns         = [ordered]@{}
    connectivity= [ordered]@{}
    mtu         = [ordered]@{}
    server      = [ordered]@{}
    stability   = [ordered]@{}
    loadTest    = [ordered]@{}
    routing     = [ordered]@{}
    findings    = @()
    tests       = @()
}

# =====================================================================
#  CONSOLE HELPERS
# =====================================================================
# ---- ONE output file on the Desktop. While the test runs it holds the live log
# ---- (so a crash still leaves something to send). At the end it is rewritten as
# ---- the full report with the detailed log at the bottom.
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$Script:LogPath = $null
$Script:LogLines = New-Object System.Collections.ArrayList
try {
    $ld = [Environment]::GetFolderPath('Desktop')
    if (-not $ld -or -not (Test-Path -LiteralPath $ld)) { $ld = $env:USERPROFILE }
    if (-not $ld -or -not (Test-Path -LiteralPath $ld)) { $ld = $env:TEMP }
    $Script:LogPath = Join-Path $ld $ReportName
    [IO.File]::WriteAllText($Script:LogPath, "SOLACE NETWORK DIAGNOSTICS - TEST STILL RUNNING OR DID NOT FINISH`r`nIf the tool closed early, send this file to Solace staff. Log so far:`r`n`r`n", $Utf8NoBom)
} catch { $Script:LogPath = $null }

function Hide-User([string]$Text) {
    if (-not $Text) { return $Text }
    $t = $Text
    if ($env:USERPROFILE) { $t = $t.Replace($env:USERPROFILE, '%USERPROFILE%') }
    if ($env:USERNAME) { $t = $t -replace [regex]::Escape("\$env:USERNAME\"), '\<user>\' }
    return $t
}

function Write-Log([string]$Level, [string]$Msg) {
    try {
        $line = '{0} [{1,-7}] {2}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss.fff'), $Level, (Hide-User $Msg)
        [void]$Script:LogLines.Add($line)
        if ($Script:LogPath) { [IO.File]::AppendAllText($Script:LogPath, $line + "`r`n", $Utf8NoBom) }
    } catch { }
}

function Write-ErrorLog([string]$Where, $Err) {
    try {
        $ii = $Err.InvocationInfo
        $pos = $(if ($ii) { "line $($ii.ScriptLineNumber): $(($ii.Line + '').Trim())" } else { '' })
        Write-Log 'ERROR' "$Where - $(Get-ErrMsg $Err) $pos"
        if ($Err.ScriptStackTrace) { foreach ($l in ($Err.ScriptStackTrace -split "`n")) { Write-Log 'STACK' ('    ' + $l.Trim()) } }
    } catch { }
}

function Complete-Log([string]$How) {
    try {
        Write-Log 'END' ("Run finished: {0}. Time: {1} min." -f $How, [math]::Round(((Get-Date) - $Script:StartTime).TotalMinutes, 1))
        foreach ($t in $Script:Tests) { Write-Log 'TEST' ('{0,-8} {1}: {2}' -f $t.status, $t.name, $t.detail) }
        $errs = @($Error)
        if ($errs.Count) {
            Write-Log 'DEBUG' ("PowerShell recorded {0} error(s). Most are normal (a router that does not answer, a missing setting). Newest first:" -f $errs.Count)
            $seen = @{}
            foreach ($e in ($errs | Select-Object -First 150)) {
                $ln = $(if ($e.InvocationInfo) { $e.InvocationInfo.ScriptLineNumber } else { 0 })
                $key = "$ln|$(Get-ErrMsg $e)"
                if ($seen.ContainsKey($key)) { continue }
                $seen[$key] = 1
                $cmd = $(if ($e.InvocationInfo -and $e.InvocationInfo.MyCommand) { $e.InvocationInfo.MyCommand.Name } else { '' })
                Write-Log 'DEBUG' ("  line {0} {1}: {2}" -f $ln, $cmd, (Get-ErrMsg $e))
            }
        }
    } catch { }
}

function Write-Line([string]$Text = '', [ConsoleColor]$Color = 'Gray') { Write-Host $Text -ForegroundColor $Color; if ($Text.Trim()) { Write-Log 'TEXT' $Text.Trim() } }
function Write-Ok([string]$Text)    { Write-Host "   [OK]   $Text" -ForegroundColor Green; Write-Log 'OK' $Text }
function Write-Warn([string]$Text)  { Write-Host "   [!]    $Text" -ForegroundColor Yellow; Write-Log 'WARN' $Text }
function Write-Bad([string]$Text)   { Write-Host "   [X]    $Text" -ForegroundColor Red; Write-Log 'PROBLEM' $Text }
function Write-Info([string]$Text)  { Write-Host "   ...    $Text" -ForegroundColor DarkGray; Write-Log 'INFO' $Text }
function Write-Skip([string]$Text)  { Write-Host "   [--]   $Text" -ForegroundColor DarkYellow; Write-Log 'SKIP' $Text }

$Script:StepNo = 0
$Script:StepTotal = 11
function Write-Step([string]$Title, [string]$What) {
    $Script:StepNo++
    Write-Host ''
    Write-Host ("[{0}/{1}] {2}" -f $Script:StepNo, $Script:StepTotal, $Title) -ForegroundColor Cyan
    Write-Log 'STEP' ("---- [{0}/{1}] {2} ---- (at {3:n0} s)" -f $Script:StepNo, $Script:StepTotal, $Title, ((Get-Date) - $Script:StartTime).TotalSeconds)
    if ($What) { Write-Host "       $What" -ForegroundColor DarkGray }
}

function Write-Banner {
    Clear-Host
    Write-Host ''
    Write-Host '  ==============================================================' -ForegroundColor Cyan
    Write-Host '                   SOLACE NETWORK DIAGNOSTICS                    ' -ForegroundColor White
    Write-Host ("                 version {0}  |  by NotEvilKitty" -f $ScriptVersion) -ForegroundColor DarkGray
    Write-Host  '                       solaceclient.com' -ForegroundColor DarkGray
    Write-Host '  ==============================================================' -ForegroundColor Cyan
    Write-Host ''
}

function Get-ErrMsg($Err) {
    try {
        $e = $Err.Exception
        while ($e.InnerException) { $e = $e.InnerException }
        return $e.Message
    } catch { return "$Err" }
}

# status: PASS, WARN, FAIL (test ran, result bad), NOT_RUN (could not be done), ERROR (test crashed)
function Add-Test([string]$Name, [string]$Status, [string]$Detail) {
    $d = "$Detail" -replace '\s*[\r\n]+\s*', ' '
    [void]$Script:Tests.Add([ordered]@{ name = $Name; status = $Status; detail = $d; time = (Get-Date).ToString('o') })
}

# level: PROBLEM, WARNING, INFO
function Add-Finding([string]$Level, [string]$Area, [string]$Text, [string]$Evidence) {
    [void]$Script:Findings.Add([ordered]@{ level = $Level; area = $Area; text = $Text; evidence = $Evidence })
}

function Invoke-Safe([string]$Name, [scriptblock]$Block) {
    try { & $Block }
    catch {
        $m = Get-ErrMsg $_
        Write-ErrorLog $Name $_
        Write-Warn "$Name could not finish: $m"
        Add-Test $Name 'ERROR' $m
    }
}

# =====================================================================
#  SMALL UTILITIES
# =====================================================================
function Round1($v) { if ($null -eq $v) { return $null }; return [math]::Round([double]$v, 1) }

function Get-Percentile([double[]]$Sorted, [double]$P) {
    if (-not $Sorted -or $Sorted.Count -eq 0) { return $null }
    $idx = [math]::Ceiling($P * $Sorted.Count) - 1
    if ($idx -lt 0) { $idx = 0 }
    if ($idx -ge $Sorted.Count) { $idx = $Sorted.Count - 1 }
    return $Sorted[$idx]
}

# Values: list of numbers (ms) or $null for a lost packet
function Get-LatencyStats([object[]]$Values) {
    $all  = @($Values)
    $sent = $all.Count
    $ok   = @($all | Where-Object { $null -ne $_ } | ForEach-Object { [double]$_ })
    $recv = $ok.Count
    $s = [ordered]@{
        sent = $sent; received = $recv; lost = ($sent - $recv); lossPercent = $null
        min = $null; avg = $null; median = $null; p95 = $null; max = $null
        stdev = $null; jitter = $null; spikes = 0; spikeThreshold = $null; interruptions = 0
    }
    if ($sent -gt 0) { $s.lossPercent = [math]::Round(100.0 * ($sent - $recv) / $sent, 1) }

    # interruptions = 3 or more lost in a row
    $run = 0
    foreach ($v in $all) {
        if ($null -eq $v) { $run++ } else { if ($run -ge 3) { $s.interruptions++ }; $run = 0 }
    }
    if ($run -ge 3) { $s.interruptions++ }

    if ($recv -eq 0) { return $s }
    $sorted = [double[]]($ok | Sort-Object)
    $avg = ($ok | Measure-Object -Average).Average
    $s.min    = Round1 $sorted[0]
    $s.max    = Round1 $sorted[$sorted.Count - 1]
    $s.avg    = Round1 $avg
    $s.median = Round1 (Get-Percentile $sorted 0.5)
    $s.p95    = Round1 (Get-Percentile $sorted 0.95)
    $var = 0.0
    foreach ($v in $ok) { $var += ($v - $avg) * ($v - $avg) }
    $s.stdev = Round1 ([math]::Sqrt($var / $recv))
    if ($recv -ge 2) {
        $diffs = 0.0
        for ($i = 1; $i -lt $ok.Count; $i++) { $diffs += [math]::Abs($ok[$i] - $ok[$i - 1]) }
        $s.jitter = Round1 ($diffs / ($ok.Count - 1))
    }
    $med = [double]$s.median
    $thr = [math]::Max($med + 50, $med * 2)
    $s.spikeThreshold = Round1 $thr
    $s.spikes = @($ok | Where-Object { $_ -gt $thr }).Count
    return $s
}

function Test-PrivateIp([string]$Ip) {
    if (-not $Ip) { return $true }
    if ($Ip -match '^(\d+)\.(\d+)\.(\d+)\.(\d+)$') {
        $a = [int]$matches[1]; $b = [int]$matches[2]
        if ($a -eq 10 -or $a -eq 127 -or $a -eq 0) { return $true }
        if ($a -eq 172 -and $b -ge 16 -and $b -le 31) { return $true }
        if ($a -eq 192 -and $b -eq 168) { return $true }
        if ($a -eq 100 -and $b -ge 64 -and $b -le 127) { return $true }   # carrier NAT
        if ($a -eq 169 -and $b -eq 254) { return $true }
        if ($a -ge 224) { return $true }
        return $false
    }
    $l = $Ip.ToLower()
    if ($l -eq '::1' -or $l.StartsWith('fe80') -or $l.StartsWith('fc') -or $l.StartsWith('fd')) { return $true }
    return $false
}

function Get-ReverseDns([string]$Ip) {
    try {
        $t = [System.Net.Dns]::GetHostEntryAsync($Ip)
        if ($t.Wait(1500)) {
            $h = $t.Result.HostName
            if ($h -and $h -ne $Ip) { return $h }
        }
    } catch { }
    return $null
}

function Get-IpInfo([string]$Ip) {
    if (-not $Data.consent.onlineLookups) { return $null }
    if ($Ip -and $Script:IpInfoCache.ContainsKey($Ip)) { return $Script:IpInfoCache[$Ip] }
    if ($Ip -and $Script:LookupCount -ge $Config.MaxHopLookups) { return $null }
    $url = 'https://ipinfo.io/json'
    if ($Ip) { $url = "https://ipinfo.io/$Ip/json"; $Script:LookupCount++ }
    try {
        $r = Invoke-RestMethod -Uri $url -TimeoutSec 8 -UseBasicParsing -ErrorAction Stop
        $o = [ordered]@{
            ip = "$($r.ip)"; city = "$($r.city)"; region = "$($r.region)"; country = "$($r.country)"
            org = "$($r.org)"; timezone = "$($r.timezone)"; hostname = "$($r.hostname)"
        }
        if ($Ip) { $Script:IpInfoCache[$Ip] = $o; Start-Sleep -Milliseconds 150 }
        return $o
    } catch {
        if ($Ip) { $Script:IpInfoCache[$Ip] = $null }
        return $null
    }
}

function Resolve-FirstIPv4([string]$Name) {
    try {
        $r = Resolve-DnsName -Name $Name -Type A -DnsOnly -ErrorAction Stop | Where-Object { $_.Type -eq 'A' } | Select-Object -First 1
        if ($r) { return $r.IPAddress }
    } catch { }
    try {
        $a = [System.Net.Dns]::GetHostAddresses($Name) | Where-Object { $_.AddressFamily -eq 'InterNetwork' } | Select-Object -First 1
        if ($a) { return $a.IPAddressToString }
    } catch { }
    return $null
}

# One ICMP ping with optional size / don't-fragment. Returns ms or $null.
function Send-OnePing([string]$Target, [int]$TimeoutMs = 1000, [int]$Size = 32, [bool]$DontFragment = $false) {
    $p = New-Object System.Net.NetworkInformation.Ping
    try {
        $buf = New-Object byte[] $Size
        $opt = New-Object System.Net.NetworkInformation.PingOptions(128, $DontFragment)
        $r = $p.Send($Target, $TimeoutMs, $buf, $opt)
        if ($r.Status -eq 'Success') { return [double]$r.RoundtripTime }
        return $null
    } catch { return $null }
    finally { $p.Dispose() }
}

function Test-TcpConnect([string]$Ip, [int]$Port, [int]$TimeoutMs = 3000) {
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $ar = $c.BeginConnect($Ip, $Port, $null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne($TimeoutMs)) { return [ordered]@{ ok = $false; ms = $null; error = "timed out after $TimeoutMs ms" } }
        $c.EndConnect($ar)
        $sw.Stop()
        return [ordered]@{ ok = $true; ms = (Round1 $sw.Elapsed.TotalMilliseconds); error = $null }
    } catch {
        return [ordered]@{ ok = $false; ms = $null; error = (Get-ErrMsg $_) }
    } finally { $c.Close() }
}

# =====================================================================
#  MINECRAFT PROTOCOL HELPERS
# =====================================================================
function Write-VarInt([System.IO.Stream]$S, [int]$Value) {
    $v = [uint32]$Value
    do {
        $b = [byte]($v -band 0x7F)
        $v = $v -shr 7
        if ($v -ne 0) { $b = [byte]($b -bor 0x80) }
        $S.WriteByte($b)
    } while ($v -ne 0)
}

function Read-VarIntStream([System.IO.Stream]$S) {
    $num = 0; $shift = 0
    while ($true) {
        $b = $S.ReadByte()
        if ($b -lt 0) { throw 'Server closed the connection' }
        $num = $num -bor (($b -band 0x7F) -shl $shift)
        if (($b -band 0x80) -eq 0) { break }
        $shift += 7
        if ($shift -gt 28) { throw 'Bad data from server (VarInt too long)' }
    }
    return $num
}

function Read-VarIntBytes([byte[]]$Bytes, [ref]$Pos) {
    $num = 0; $shift = 0
    while ($true) {
        if ($Pos.Value -ge $Bytes.Length) { throw 'Bad data from server (short packet)' }
        $b = $Bytes[$Pos.Value]; $Pos.Value++
        $num = $num -bor (($b -band 0x7F) -shl $shift)
        if (($b -band 0x80) -eq 0) { break }
        $shift += 7
        if ($shift -gt 28) { throw 'Bad data from server (VarInt too long)' }
    }
    return $num
}

function Read-Exact([System.IO.Stream]$S, [int]$Count) {
    if ($Count -lt 0 -or $Count -gt 4MB) { throw "Bad packet length $Count" }
    $buf = New-Object byte[] $Count
    $read = 0
    while ($read -lt $Count) {
        $n = $S.Read($buf, $read, $Count - $read)
        if ($n -le 0) { throw 'Server closed the connection' }
        $read += $n
    }
    return ,$buf
}

function Send-McPacket([System.IO.Stream]$S, [byte[]]$Body) {
    $ms = New-Object System.IO.MemoryStream
    Write-VarInt $ms $Body.Length
    $ms.Write($Body, 0, $Body.Length)
    $arr = $ms.ToArray()
    $S.Write($arr, 0, $arr.Length)
    $S.Flush()
}

# Real Minecraft Java "server list ping": handshake + status + ping/pong
function Invoke-JavaStatus([string]$Ip, [int]$Port, [string]$HostName, [int]$TimeoutMs = 5000) {
    $res = [ordered]@{ ok = $false; connectMs = $null; statusMs = $null; pingMs = $null
                       version = $null; protocol = $null; playersOnline = $null; playersMax = $null; error = $null }
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        $c.NoDelay = $true
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $ar = $c.BeginConnect($Ip, $Port, $null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne($TimeoutMs)) { throw "TCP connect timed out after $TimeoutMs ms" }
        $c.EndConnect($ar)
        $res.connectMs = Round1 $sw.Elapsed.TotalMilliseconds
        $st = $c.GetStream()
        $st.ReadTimeout = $TimeoutMs; $st.WriteTimeout = $TimeoutMs

        # Handshake (packet 0x00, next state 1 = status)
        $hs = New-Object System.IO.MemoryStream
        Write-VarInt $hs 0
        Write-VarInt $hs 767
        $hb = [Text.Encoding]::UTF8.GetBytes($HostName)
        Write-VarInt $hs $hb.Length
        $hs.Write($hb, 0, $hb.Length)
        $hs.WriteByte([byte](($Port -shr 8) -band 0xFF))
        $hs.WriteByte([byte]($Port -band 0xFF))
        Write-VarInt $hs 1
        Send-McPacket $st $hs.ToArray()

        # Status request (packet 0x00, empty)
        $sw.Restart()
        Send-McPacket $st ([byte[]]@(0))
        $len  = Read-VarIntStream $st
        $data = Read-Exact $st $len
        $res.statusMs = Round1 $sw.Elapsed.TotalMilliseconds
        $pos = 0
        $pid1 = Read-VarIntBytes $data ([ref]$pos)
        if ($pid1 -ne 0) { throw "Unexpected status reply (packet id $pid1)" }
        $slen = Read-VarIntBytes $data ([ref]$pos)
        $json = [Text.Encoding]::UTF8.GetString($data, $pos, [math]::Min($slen, $data.Length - $pos))
        try {
            $j = $json | ConvertFrom-Json
            $res.version = "$($j.version.name)"
            $res.protocol = $j.version.protocol
            $res.playersOnline = $j.players.online
            $res.playersMax = $j.players.max
        } catch { }

        # Ping / pong (packet 0x01 with 8-byte payload)
        $pp = New-Object System.IO.MemoryStream
        Write-VarInt $pp 1
        $payload = [BitConverter]::GetBytes([long]([DateTime]::UtcNow.Ticks))
        $pp.Write($payload, 0, 8)
        $sw.Restart()
        Send-McPacket $st $pp.ToArray()
        $len2 = Read-VarIntStream $st
        [void](Read-Exact $st $len2)
        $res.pingMs = Round1 $sw.Elapsed.TotalMilliseconds
        $res.ok = $true
    } catch {
        $res.error = Get-ErrMsg $_
    } finally { $c.Close() }
    return $res
}

# Bedrock (RakNet) unconnected ping
function Invoke-BedrockPing([string]$Ip, [int]$Port, [int]$TimeoutMs = 2000) {
    $res = [ordered]@{ ok = $false; ms = $null; motd = $null; version = $null; playersOnline = $null; playersMax = $null; error = $null }
    $u = New-Object System.Net.Sockets.UdpClient
    try {
        $u.Client.ReceiveTimeout = $TimeoutMs
        $u.Connect($Ip, $Port)
        $ms = New-Object System.IO.MemoryStream
        $ms.WriteByte(0x01)
        $t = [BitConverter]::GetBytes([long]([DateTime]::UtcNow - [DateTime]'1970-01-01').TotalMilliseconds)
        [Array]::Reverse($t)
        $ms.Write($t, 0, 8)
        $magic = [byte[]]@(0x00,0xff,0xff,0x00,0xfe,0xfe,0xfe,0xfe,0xfd,0xfd,0xfd,0xfd,0x12,0x34,0x56,0x78)
        $ms.Write($magic, 0, 16)
        $g = New-Object byte[] 8
        (New-Object Random).NextBytes($g)
        $ms.Write($g, 0, 8)
        $pkt = $ms.ToArray()
        $sw = [Diagnostics.Stopwatch]::StartNew()
        [void]$u.Send($pkt, $pkt.Length)
        $remote = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
        $resp = $u.Receive([ref]$remote)
        $sw.Stop()
        if ($resp.Length -lt 35 -or $resp[0] -ne 0x1c) { throw 'Unexpected reply' }
        $res.ms = Round1 $sw.Elapsed.TotalMilliseconds
        $sl = ([int]$resp[33] -shl 8) -bor [int]$resp[34]
        $str = [Text.Encoding]::UTF8.GetString($resp, 35, [math]::Min($sl, $resp.Length - 35))
        $parts = $str.Split(';')
        if ($parts.Count -ge 6) {
            $res.version = $parts[3]; $res.playersOnline = $parts[4]; $res.playersMax = $parts[5]
        }
        $res.ok = $true
    } catch {
        $res.error = Get-ErrMsg $_
        if ($res.error -match 'timed out|period of time|did not properly respond') { $res.error = 'no reply (timed out)' }
    } finally { $u.Close() }
    return $res
}

# =====================================================================
#  TRACEROUTE / PATHPING PARSERS
# =====================================================================
function ConvertFrom-Tracert([string[]]$Lines) {
    $hops = New-Object System.Collections.ArrayList
    foreach ($line in $Lines) {
        if ($line -notmatch '^\s*(\d{1,2})\s+(.+)$') { continue }
        $n = [int]$matches[1]; $rest = $matches[2]
        $tm = [regex]::Matches($rest, '(<?\d+)\s*ms|\*')
        if ($tm.Count -eq 0) { continue }
        $times = @()
        foreach ($m in $tm) {
            if ($m.Value -eq '*') { $times += $null }
            else {
                $v = $m.Groups[1].Value
                if ($v.StartsWith('<')) { $times += 0.5 } else { $times += [double]$v }
            }
        }
        $ipm = [regex]::Match($rest, '((?:\d{1,3}\.){3}\d{1,3}|[0-9a-fA-F]{1,4}(?::[0-9a-fA-F]{0,4}){2,7})\s*\]?\s*$')
        $ip = $null
        if ($ipm.Success) { $ip = $ipm.Groups[1].Value }
        $ok = @($times | Where-Object { $null -ne $_ })
        $avg = $null
        if ($ok.Count -gt 0) { $avg = Round1 (($ok | Measure-Object -Average).Average) }
        [void]$hops.Add([ordered]@{ hop = $n; ip = $ip; times = $times; avgMs = $avg; responded = ($ok.Count -gt 0)
                                    private = $false; hostname = $null; city = $null; country = $null; org = $null })
    }
    return $hops.ToArray()
}

function ConvertFrom-PathPing([string[]]$Lines) {
    $rows = New-Object System.Collections.ArrayList
    foreach ($line in $Lines) {
        if ($line -match '^\s*(\d{1,2})\s+(\d+)\s*ms\s+(\d+)/\s*(\d+)\s*=\s*(\d+)%\s+(\d+)/\s*(\d+)\s*=\s*(\d+)%\s+(\S+)') {
            [void]$rows.Add([ordered]@{
                hop = [int]$matches[1]; rttMs = [int]$matches[2]
                srcLost = [int]$matches[3]; srcSent = [int]$matches[4]; srcLossPct = [int]$matches[5]
                nodeLost = [int]$matches[6]; nodeSent = [int]$matches[7]; nodeLossPct = [int]$matches[8]
                address = $matches[9]
            })
        }
    }
    return $rows.ToArray()
}

function Invoke-Tracert([string]$Ip, [string]$Label) {
    Write-Info "Tracing route to $Label ($Ip). This can take up to a minute..."
    $raw = @()
    try {
        $raw = @(& tracert.exe -d -h $Config.TracerouteMaxHops -w 1000 $Ip 2>&1 | ForEach-Object { "$_" })
    } catch {
        Add-Test "Traceroute $Label" 'NOT_RUN' ("tracert not available: " + (Get-ErrMsg $_))
        return $null
    }
    $hops = @(ConvertFrom-Tracert $raw)
    # enrich hops
    foreach ($h in $hops) {
        $h['private'] = Test-PrivateIp $h['ip']
        if ($h['ip']) {
            $h['hostname'] = Get-ReverseDns $h['ip']
            if (-not $h['private']) {
                $gi = Get-IpInfo $h['ip']
                if ($gi) { $h['city'] = $gi.city; $h['country'] = $gi.country; $h['org'] = $gi.org }
            }
        }
    }
    $reached = $false
    if ($hops.Count -gt 0) {
        $last = $hops[$hops.Count - 1]
        if ($last.ip -eq $Ip -and $last.responded) { $reached = $true }
    }
    return [ordered]@{ target = $Ip; label = $Label; reached = $reached; hops = $hops; raw = $raw }
}

# =====================================================================
#  START
# =====================================================================
Write-Log 'START' 'Solace - by NotEvilKitty - solaceclient.com'
Write-Log 'START' ("Solace Network Diagnostics {0} started" -f $ScriptVersion)
try {
    Write-Log 'START' ("PowerShell {0}, {1}-bit, Windows {2}, culture {3}, started from {4}" -f $PSVersionTable.PSVersion, $(if ([Environment]::Is64BitProcess) { 64 } else { 32 }), [Environment]::OSVersion.Version, (Get-Culture).Name, $(if ($env:SOLACE_LAUNCHER) { 'exe' } else { 'script' }))
    Write-Log 'START' ("Options: AllowLookups={0} NoLookups={1} LoadTest={2} Quick={3}" -f [bool]$AllowLookups, [bool]$NoLookups, [bool]$LoadTest, [bool]$Quick)
} catch { }

Write-Banner
Write-Line '  This tool checks your connection to Solace and saves a report'
Write-Line '  to your Desktop so our staff can help you.'
Write-Line ''
Write-Line '  - It does NOT change any settings on your PC.' Green
Write-Line '  - It does NOT upload anything. You choose what to send.' Green
Write-Line '  - It does NOT read passwords, files, browser data, Wi-Fi names or MAC addresses.' Green
Write-Line ''
Write-Line '  It takes about 8 - 12 minutes. For best results:' Yellow
Write-Line '    * Run it when the lag is happening, on the same PC and network you play on.'
Write-Line '    * Close Minecraft, and pause big downloads, streams or updates.'
Write-Line ''

try {
    $osb = [int](Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop).CurrentBuildNumber
    Write-Log 'START' ("Windows build {0} = {1}" -f $osb, $(if ($osb -ge 22000) { 'Windows 11' } elseif ($osb -ge 10240) { 'Windows 10' } else { 'older than Windows 10' }))
    if ($osb -lt 10240) { Write-Warn 'This tool is made for Windows 10 and 11. On this older Windows some checks may not work.' }
} catch { }
# ---- consent for online lookups ----
$lookups = $false
if ($AllowLookups) { $lookups = $true }
elseif ($NoLookups) { $lookups = $false }
else {
    Write-Line '  OPTIONAL: online lookups' White
    Write-Line '  To check your ISP and where your connection travels, the tool can ask'
    Write-Line '  ipinfo.io and ipify.org for your public IP, ISP and rough location'
    Write-Line '  (city level), and the rough location of routers on the path.'
    Write-Line '  This info will be IN THE REPORT you send to staff.'
    $a = Read-Host '  Allow online lookups? Type Y for yes, N for no, then press Enter'
    Write-Log 'ASK' "Allow online lookups -> '$a'"
    if ($a -match '^\s*[yY]') { $lookups = $true }
}
$load = $false
if ($LoadTest) { $load = $true }
elseif (-not $AllowLookups -and -not $NoLookups) {
    Write-Line ''
    Write-Line '  OPTIONAL: load test (checks for "bufferbloat")' White
    Write-Line '  Downloads about 25 MB from Cloudflare for ~20 seconds while measuring ping.'
    Write-Line '  Skip this if you are on mobile data or have a small data limit.'
    $b = Read-Host '  Run the load test? Type Y for yes, N for no, then press Enter'
    Write-Log 'ASK' "Run load test -> '$b'"
    if ($b -match '^\s*[yY]') { $load = $true }
}
$Data.consent.onlineLookups = $lookups
$Data.consent.loadTest = $load
Write-Line ''
Write-Line '  Starting. Please leave this window open...' Cyan

$Data.meta.tool = 'Solace Network Diagnostics'
$Data.meta.version = $ScriptVersion
$Data.meta.author = 'NotEvilKitty (Solace, solaceclient.com)'
$Data.meta.started = $Script:StartTime.ToString('o')
$Data.meta.psVersion = "$($PSVersionTable.PSVersion)"
$Data.meta.config = $Config

# =====================================================================
#  REPORT WRITER (also runs if something crashes)
# =====================================================================
# =====================================================================
#  1. SYSTEM INFORMATION
# =====================================================================
Write-Step 'PC information' 'Windows version, CPU, RAM, graphics card, uptime.'
Invoke-Safe 'System information' {
    $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
    $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue
    $cpu = @(Get-CimInstance Win32_Processor -ErrorAction SilentlyContinue)
    $gpu = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue)
    $cv = $null
    try { $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop } catch { }

    $boot = $os.LastBootUpTime
    $up = (Get-Date) - $boot
    $tz = $null
    try { $tz = Get-TimeZone } catch { }

    $Data.system.os = [ordered]@{
        name = "$($os.Caption)".Trim(); version = "$($os.Version)"; build = "$($os.BuildNumber)"
        displayVersion = $(if ($cv) { $(if ($cv.DisplayVersion) { "$($cv.DisplayVersion)" } else { "$($cv.ReleaseId)" }) } else { $null })
        ubr = $(if ($cv) { $cv.UBR } else { $null })
        architecture = "$($os.OSArchitecture)"
    }
    $Data.system.computer = [ordered]@{
        manufacturer = "$($cs.Manufacturer)"; model = "$($cs.Model)"
        totalRamGB = $(if ($cs) { [math]::Round($cs.TotalPhysicalMemory / 1GB, 1) } else { $null })
        freeRamGB = [math]::Round($os.FreePhysicalMemory * 1KB / 1GB, 1)
    }
    $Data.system.cpu = @($cpu | ForEach-Object {
        [ordered]@{ name = "$($_.Name)".Trim(); cores = $_.NumberOfCores; threads = $_.NumberOfLogicalProcessors
                    maxClockMHz = $_.MaxClockSpeed; loadPercent = $_.LoadPercentage }
    })
    $Data.system.gpu = @($gpu | ForEach-Object {
        [ordered]@{ name = "$($_.Name)"; driverVersion = "$($_.DriverVersion)"; mode = "$($_.VideoModeDescription)" }
    })
    $Data.system.uptime = [ordered]@{
        lastBoot = $boot.ToString('o'); days = $up.Days; hours = $up.Hours; totalHours = [math]::Round($up.TotalHours, 1)
    }
    $Data.system.time = [ordered]@{
        now = (Get-Date).ToString('o'); nowUtc = (Get-Date).ToUniversalTime().ToString('o')
        timezone = $(if ($tz) { $tz.Id } else { $null }); timezoneName = $(if ($tz) { $tz.DisplayName } else { $null })
    }

    Write-Ok ("{0} (build {1}{2})" -f $Data.system.os.name, $Data.system.os.build, $(if ($Data.system.os.ubr) { ".$($Data.system.os.ubr)" } else { '' }))
    if ($cpu.Count -gt 0) { Write-Ok ("CPU: {0}" -f $Data.system.cpu[0].name) }
    Write-Ok ("RAM: {0} GB total, {1} GB free" -f $Data.system.computer.totalRamGB, $Data.system.computer.freeRamGB)
    foreach ($g in $Data.system.gpu) { Write-Ok ("GPU: {0}" -f $g.name) }
    Write-Ok ("PC has been on for {0} days {1} hours" -f $up.Days, $up.Hours)

    if ($up.TotalDays -ge 14) {
        Add-Finding 'INFO' 'PC' "The PC has not been restarted for $($up.Days) days." 'A restart can clear stuck network drivers or background apps.'
    }
    if ($Data.system.computer.freeRamGB -lt 1.5) {
        Add-Finding 'WARNING' 'PC' 'Very little free RAM.' "Free RAM: $($Data.system.computer.freeRamGB) GB. This can cause stutter that feels like lag."
    }
    Add-Test 'System information' 'PASS' ''
}

# =====================================================================
#  2. NETWORK ADAPTERS / LOCAL CONFIG
# =====================================================================
Write-Step 'Network adapters' 'Wi-Fi or cable, link speed, drivers, local IP, router, DNS.'
$Script:Gateway = $null
$Script:IsWifi = $false
Invoke-Safe 'Network adapters' {
    $adapters = @(Get-NetAdapter -ErrorAction Stop | Sort-Object Status, Name)
    $Data.network.adapters = @($adapters | ForEach-Object {
        [ordered]@{
            name = "$($_.Name)"; description = "$($_.InterfaceDescription)"; status = "$($_.Status)"
            linkSpeed = "$($_.LinkSpeed)"; mediaType = "$($_.MediaType)"; physicalMediaType = "$($_.PhysicalMediaType)"
            driverProvider = "$($_.DriverProvider)"; driverVersion = "$($_.DriverVersionString)"
            driverDate = "$($_.DriverDate)"; virtual = [bool]$_.Virtual
        }
    })

    $cfgs = @(Get-NetIPConfiguration -ErrorAction SilentlyContinue | Where-Object { $_.NetAdapter.Status -eq 'Up' })
    $Data.network.activeInterfaces = @($cfgs | ForEach-Object {
        $gw4 = $null; if ($_.IPv4DefaultGateway) { $gw4 = @($_.IPv4DefaultGateway)[0].NextHop }
        $gw6 = $null; if ($_.IPv6DefaultGateway) { $gw6 = @($_.IPv6DefaultGateway)[0].NextHop }
        $mtu = $null
        try { $mtu = (Get-NetIPInterface -InterfaceIndex $_.InterfaceIndex -AddressFamily IPv4 -ErrorAction Stop).NlMtu } catch { }
        [ordered]@{
            alias = "$($_.InterfaceAlias)"; description = "$($_.InterfaceDescription)"
            ipv4 = @($_.IPv4Address | ForEach-Object { "$($_.IPAddress)/$($_.PrefixLength)" })
            ipv6 = @($_.IPv6Address | ForEach-Object { "$($_.IPAddress)" })
            ipv6LinkLocal = @($_.IPv6LinkLocalAddress | ForEach-Object { "$($_.IPAddress)" })
            ipv4Gateway = $gw4; ipv6Gateway = $gw6
            dnsServers = @($_.DNSServer | ForEach-Object { $_.ServerAddresses } | Where-Object { $_ })
            mtu = $mtu
        }
    })

    # main interface = the one with a default IPv4 gateway (lowest metric)
    $main = $null
    try {
        $route = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction Stop | Sort-Object { $_.RouteMetric + $_.InterfaceMetric } | Select-Object -First 1
        if ($route) {
            $Script:Gateway = $route.NextHop
            $main = $adapters | Where-Object { $_.ifIndex -eq $route.ifIndex } | Select-Object -First 1
        }
    } catch { }
    if ($main) {
        $Script:IsWifi = ("$($main.PhysicalMediaType)" -match '802\.11|Wireless') -or ("$($main.InterfaceDescription)" -match 'Wi-?Fi|Wireless|WLAN|802\.11')
        $Data.network.mainAdapter = "$($main.Name)"
        $Data.network.connectionType = $(if ($Script:IsWifi) { 'Wi-Fi' } else { 'Ethernet / other' })
        $Data.network.linkSpeed = "$($main.LinkSpeed)"
        Write-Ok ("Main connection: {0} ({1}), link speed {2}" -f $main.Name, $Data.network.connectionType, $main.LinkSpeed)
    } else {
        Write-Warn 'Could not find the main network connection.'
    }
    $Data.network.defaultGateway = $Script:Gateway
    if ($Script:Gateway) { Write-Ok "Router (gateway): $($Script:Gateway)" }

    $dns = @(Get-DnsClientServerAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.ServerAddresses } |
             ForEach-Object { $_.ServerAddresses }) | Select-Object -Unique
    $Data.network.dnsServers = @($dns)
    if ($dns) { Write-Ok ("DNS servers: {0}" -f ($dns -join ', ')) }

    # VPN / tunnel / ping-booster adapters
    $vpn = @($adapters | Where-Object { $_.Status -eq 'Up' -and ("$($_.InterfaceDescription) $($_.Name)" -match 'VPN|TAP-|TUN|WireGuard|Wintun|OpenVPN|Tailscale|ZeroTier|Hamachi|Radmin|NordLynx|ExitLag|Mudfish|WTFast|Cloudflare WARP|Proton') })
    $Data.network.vpnLikeAdapters = @($vpn | ForEach-Object { "$($_.Name) - $($_.InterfaceDescription)" })
    if ($vpn.Count -gt 0) {
        Write-Warn ("VPN / tunnel adapter active: {0}" -f (($vpn | ForEach-Object { $_.Name }) -join ', '))
        Add-Finding 'INFO' 'Local network' 'A VPN, tunnel or "ping booster" adapter is active.' ("Adapters: " + ($Data.network.vpnLikeAdapters -join '; ') + '. These change your route and can raise or lower ping. Try once with it off and once with it on.')
    }
    if ($main -and -not $Script:IsWifi -and "$($main.LinkSpeed)" -match '^(10|100) Mbps') {
        Add-Finding 'INFO' 'Local network' "The cable connection is only $($main.LinkSpeed)." 'Normal is 1 Gbps. A damaged cable or old port can cause this.'
    }
    Add-Test 'Network adapters' 'PASS' ''
}

# Wi-Fi details (no SSID / BSSID saved)
function Get-WifiInfo {
    $o = [ordered]@{ available = $false; state = $null; signalPercent = $null; radioType = $null; band = $null; channel = $null
                     receiveMbps = $null; transmitMbps = $null; note = $null }
    try {
        $lines = @(& netsh.exe wlan show interfaces 2>&1 | ForEach-Object { "$_" })
        $txt = $lines -join "`n"
        if ($txt -match 'location') { $o.note = 'Windows blocked Wi-Fi details (location permission is off). This is fine.' }
        foreach ($l in $lines) {
            if ($l -match 'SSID|BSSID|Profile|Physical address|MAC') { continue }
            if ($l -match '^\s*Signal\s*:\s*(\d+)\s*%') { $o.signalPercent = [int]$matches[1] }
            elseif ($l -match ':\s*(\d+)\s*%\s*$' -and $null -eq $o.signalPercent) { $o.signalPercent = [int]$matches[1] }
            if ($l -match '^\s*State\s*:\s*(.+)$') { $o.state = $matches[1].Trim() }
            if ($l -match '^\s*Radio type\s*:\s*(.+)$') { $o.radioType = $matches[1].Trim() }
            if ($l -match '^\s*Band\s*:\s*(.+)$') { $o.band = $matches[1].Trim() }
            if ($l -match '^\s*Channel\s*:\s*(.+)$') { $o.channel = $matches[1].Trim() }
            if ($l -match '^\s*Receive rate \(Mbps\)\s*:\s*([\d\.]+)') { $o.receiveMbps = [double]$matches[1] }
            if ($l -match '^\s*Transmit rate \(Mbps\)\s*:\s*([\d\.]+)') { $o.transmitMbps = [double]$matches[1] }
        }
        if ($null -ne $o.signalPercent) { $o.available = $true }
    } catch { $o.note = 'netsh not available' }
    return $o
}

if ($Script:IsWifi) {
    Invoke-Safe 'Wi-Fi details' {
        $w = Get-WifiInfo
        $Data.network.wifi = $w
        if ($w.available) {
            Write-Ok ("Wi-Fi signal {0}%  {1} {2}  rx {3} Mbps" -f $w.signalPercent, $w.radioType, $w.band, $w.receiveMbps)
            if ($w.signalPercent -lt 50) {
                Add-Finding 'WARNING' 'Wi-Fi' "Weak Wi-Fi signal ($($w.signalPercent)%)." 'Weak Wi-Fi often causes ping spikes and packet loss. Move closer to the router, use 5 GHz, or use a cable.'
            }
            Add-Test 'Wi-Fi details' 'PASS' ''
        } else {
            Write-Skip ("Wi-Fi details not available. {0}" -f $w.note)
            Add-Test 'Wi-Fi details' 'NOT_RUN' "$($w.note)"
        }
    }
} else {
    Add-Test 'Wi-Fi details' 'NOT_RUN' 'Not on Wi-Fi'
}

# =====================================================================
#  3. PUBLIC IP / ISP
# =====================================================================
Write-Step 'Public IP and ISP' 'Who your internet provider is and roughly where you connect from.'
if ($Data.consent.onlineLookups) {
    Invoke-Safe 'Public IP lookup' {
        $me = Get-IpInfo $null
        if ($me) {
            $Data.publicInfo = $me
            $Data.publicInfo.asn = $(if ($me.org -match '^(AS\d+)') { $matches[1] } else { $null })
            Write-Ok ("Public IPv4: {0}" -f $me.ip)
            Write-Ok ("ISP: {0}" -f $me.org)
            Write-Ok ("Location: {0}, {1}, {2}" -f $me.city, $me.region, $me.country)
            Add-Test 'Public IP lookup' 'PASS' ''
        } else {
            try {
                $ip = (Invoke-RestMethod -Uri 'https://api.ipify.org?format=json' -TimeoutSec 8 -UseBasicParsing -ErrorAction Stop).ip
                $Data.publicInfo.ip = "$ip"
                Write-Ok "Public IPv4: $ip (ISP info not available)"
                Add-Test 'Public IP lookup' 'WARN' 'ipinfo.io failed, ipify worked'
            } catch {
                Write-Bad 'Could not get public IP (the lookup sites did not answer).'
                Add-Test 'Public IP lookup' 'FAIL' (Get-ErrMsg $_)
            }
        }
        try {
            $ip6 = (Invoke-RestMethod -Uri 'https://api6.ipify.org?format=json' -TimeoutSec 6 -UseBasicParsing -ErrorAction Stop).ip
            $Data.publicInfo.ipv6 = "$ip6"
            Write-Ok "Public IPv6: $ip6"
        } catch {
            $Data.publicInfo.ipv6 = $null
            Write-Info 'No public IPv6 (this is normal for many ISPs).'
        }
    }
} else {
    Write-Skip 'Skipped (you chose no online lookups).'
    Add-Test 'Public IP lookup' 'NOT_RUN' 'Player chose no online lookups'
}

# =====================================================================
#  4. DNS
# =====================================================================
Write-Step 'DNS checks' 'Can your PC find projectsmp.org quickly and correctly?'
$Script:JavaTarget = $null; $Script:JavaTargetHost = $null; $Script:JavaTargetPort = $Config.JavaPort
$Script:BedrockIp = $null
Invoke-Safe 'DNS checks' {
    $srvName = "_minecraft._tcp.$($Config.ServerHost)"

    # SRV (Java uses this)
    try {
        $srv = Resolve-DnsName -Name $srvName -Type SRV -DnsOnly -ErrorAction Stop | Where-Object { $_.Type -eq 'SRV' } | Select-Object -First 1
        if ($srv) {
            $Script:JavaTargetHost = "$($srv.NameTarget)".TrimEnd('.')
            $Script:JavaTargetPort = [int]$srv.Port
            Write-Ok ("Java SRV record: {0} -> {1}:{2}" -f $srvName, $Script:JavaTargetHost, $Script:JavaTargetPort)
            $Data.dns.srv = [ordered]@{ name = $srvName; target = $Script:JavaTargetHost; port = $Script:JavaTargetPort; ok = $true }
        }
    } catch {
        $Data.dns.srv = [ordered]@{ name = $srvName; ok = $false; error = (Get-ErrMsg $_) }
        Write-Warn "No Java SRV record found ($srvName)."
        Add-Finding 'WARNING' 'DNS' 'The Java SRV record could not be found by your DNS.' 'Java Minecraft uses this record to find the right server. Try changing DNS to 1.1.1.1 or 8.8.8.8.'
    }
    if (-not $Script:JavaTargetHost) { $Script:JavaTargetHost = $Config.ServerHost }

    $Script:JavaTarget = Resolve-FirstIPv4 $Script:JavaTargetHost
    $Script:BedrockIp  = Resolve-FirstIPv4 $Config.ServerHost
    $Data.dns.javaEndpoint = [ordered]@{ host = $Script:JavaTargetHost; ip = $Script:JavaTarget; port = $Script:JavaTargetPort }
    $Data.dns.bedrockEndpoint = [ordered]@{ host = $Config.ServerHost; ip = $Script:BedrockIp; port = $Config.BedrockPort }
    if ($Script:JavaTarget) { Write-Ok ("Java address: {0} -> {1}" -f $Script:JavaTargetHost, $Script:JavaTarget) } else { Write-Bad "Could not resolve $($Script:JavaTargetHost)" }
    if ($Script:BedrockIp) { Write-Ok ("Bedrock address: {0} -> {1}" -f $Config.ServerHost, $Script:BedrockIp) } else { Write-Bad "Could not resolve $($Config.ServerHost)" }

    # timing per DNS server (direct queries, no cache)
    $servers = @()
    $servers += @($Data.network.dnsServers | Where-Object { $_ -and $_ -notmatch ':' })
    $servers += $Config.DnsTestServers
    $servers = @($servers | Select-Object -Unique)
    $names = @($Config.ServerHost, $Script:JavaTargetHost, 'google.com') | Select-Object -Unique
    $Data.dns.timings = @()
    foreach ($s in $servers) {
        $times = @(); $fails = 0; $answers = @()
        foreach ($n in $names) {
            for ($i = 0; $i -lt 2; $i++) {
                $sw = [Diagnostics.Stopwatch]::StartNew()
                try {
                    $r = Resolve-DnsName -Name $n -Type A -Server $s -DnsOnly -QuickTimeout -ErrorAction Stop
                    $sw.Stop(); $times += [math]::Round($sw.Elapsed.TotalMilliseconds, 1)
                    if ($i -eq 0) { $answers += ("{0}={1}" -f $n, ((@($r | Where-Object { $_.Type -eq 'A' } | ForEach-Object { $_.IPAddress })) -join ',')) }
                } catch { $sw.Stop(); $fails++ }
            }
        }
        $st = Get-LatencyStats $times
        $isSystem = ($Data.network.dnsServers -contains $s)
        $entry = [ordered]@{ server = $s; isYourDns = $isSystem; queries = ($times.Count + $fails); failed = $fails
                             avgMs = $st.avg; maxMs = $st.max; answers = $answers }
        $Data.dns.timings += $entry
        $tag = $(if ($isSystem) { '(your DNS)' } else { '(public DNS)' })
        $avgTxt = $(if ($null -ne $st.avg) { "avg $($st.avg) ms" } else { 'no answers' })
        if ($fails -gt 0) { Write-Warn ("DNS {0} {1}: {2} of {3} lookups failed, {4}" -f $s, $tag, $fails, $entry.queries, $avgTxt) }
        else { Write-Ok ("DNS {0} {1}: avg {2} ms, max {3} ms" -f $s, $tag, $st.avg, $st.max) }
    }

    $sys = @($Data.dns.timings | Where-Object { $_.isYourDns })
    $pub = @($Data.dns.timings | Where-Object { -not $_.isYourDns })
    foreach ($d in $sys) {
        $pubOk = @($pub | Where-Object { $_.failed -eq 0 }).Count -gt 0
        if ($d.failed -gt 0 -and $pubOk) {
            Add-Finding 'WARNING' 'DNS' "Your DNS server $($d.server) failed some lookups, but public DNS worked." 'Changing DNS to 1.1.1.1 or 8.8.8.8 may help you connect.'
        } elseif ($d.avgMs -gt 200) {
            Add-Finding 'INFO' 'DNS' "Your DNS server $($d.server) is slow (avg $($d.avgMs) ms)." 'This only slows down joining, not in-game ping.'
        }
    }
    # compare answers between DNS servers
    $javaAnswers = @($Data.dns.timings | ForEach-Object { $_.answers } | Where-Object { $_ -like "$($Script:JavaTargetHost)=*" } | Select-Object -Unique)
    $Data.dns.javaAnswersDiffer = ($javaAnswers.Count -gt 1)
    Add-Test 'DNS checks' 'PASS' ''
}

# =====================================================================
#  5. BASIC CONNECTIVITY + IPv6
# =====================================================================
Write-Step 'Basic internet checks' 'Router, internet and IPv6 reachability.'
Invoke-Safe 'Basic connectivity' {
    if ($Script:Gateway) {
        $g = @(); for ($i = 0; $i -lt 10; $i++) { $g += (Send-OnePing $Script:Gateway 1000); Start-Sleep -Milliseconds 200 }
        $gs = Get-LatencyStats $g
        $Data.connectivity.gatewayQuick = $gs
        if ($gs.received -eq 0) { Write-Skip 'Your router does not answer ping (some routers block it). Not a problem by itself.' }
        else { Write-Ok ("Router: avg {0} ms, max {1} ms, loss {2}%" -f $gs.avg, $gs.max, $gs.lossPercent) }
    } else {
        Add-Test 'Router ping' 'NOT_RUN' 'No default gateway found'
    }
    $Data.connectivity.internet = @()
    foreach ($h in $Config.ReferenceHosts) {
        $t = Test-TcpConnect $h 443 3000
        $p = @(); for ($i = 0; $i -lt 5; $i++) { $p += (Send-OnePing $h 1000); Start-Sleep -Milliseconds 200 }
        $ps = Get-LatencyStats $p
        $Data.connectivity.internet += [ordered]@{ host = $h; tcp443 = $t; ping = $ps }
        if ($t.ok) { Write-Ok ("Internet ({0}): TCP connect {1} ms, ping {2}" -f $h, $t.ms, $(if ($ps.received -gt 0) { "avg $($ps.avg) ms" } else { 'no reply (ping blocked)' })) }
        else { Write-Bad ("Internet ({0}): TCP connect failed - {1}" -f $h, $t.error) }
    }
    $anyNet = @($Data.connectivity.internet | Where-Object { $_.tcp443.ok }).Count -gt 0
    if (-not $anyNet) {
        Add-Finding 'PROBLEM' 'Internet' 'Could not reach the internet test servers.' 'Your internet connection may be down or blocked.'
        Add-Test 'Internet reachability' 'FAIL' 'No reference host reachable'
    } else { Add-Test 'Internet reachability' 'PASS' '' }

    # IPv6
    $has6 = @($Data.network.activeInterfaces | ForEach-Object { $_.ipv6 } | Where-Object { $_ -and -not (Test-PrivateIp $_) }).Count -gt 0
    $Data.connectivity.ipv6Configured = $has6
    if ($has6) {
        $v6 = @(); for ($i = 0; $i -lt 5; $i++) { $v6 += (Send-OnePing '2606:4700:4700::1111' 1500); Start-Sleep -Milliseconds 200 }
        $s6 = Get-LatencyStats $v6
        $Data.connectivity.ipv6Ping = $s6
        if ($s6.received -gt 0) { Write-Ok ("IPv6 works: avg {0} ms" -f $s6.avg); Add-Test 'IPv6' 'PASS' '' }
        else { Write-Warn 'IPv6 is set up but did not answer.'; Add-Test 'IPv6' 'WARN' 'IPv6 address present but no reply' }
    } else {
        Write-Info 'No public IPv6 on this PC (normal; Solace uses IPv4).'
        Add-Test 'IPv6' 'NOT_RUN' 'No global IPv6 address'
    }
}

# =====================================================================
#  6. MTU
# =====================================================================
Write-Step 'Packet size (MTU) check' 'Finds the biggest packet that passes without being split.'
function Find-PathMtu([string]$Target) {
    if ($null -eq (Send-OnePing $Target 1500 64 $true)) { return $null }
    $lo = 500; $hi = 1472; $best = $null
    while ($lo -le $hi) {
        $mid = [int](($lo + $hi) / 2)
        $ok = $null -ne (Send-OnePing $Target 1500 $mid $true)
        if (-not $ok) { Start-Sleep -Milliseconds 100; $ok = $null -ne (Send-OnePing $Target 1500 $mid $true) }
        if ($ok) { $best = $mid; $lo = $mid + 1 } else { $hi = $mid - 1 }
    }
    if ($null -eq $best) { return $null }
    return $best + 28
}
Invoke-Safe 'MTU check' {
    $Data.mtu.results = @()
    $targets = @($Config.ReferenceHosts[0])
    if ($Script:BedrockIp) { $targets += $Script:BedrockIp }
    if ($Script:JavaTarget -and $Script:JavaTarget -ne $Script:BedrockIp) { $targets += $Script:JavaTarget }
    foreach ($t in $targets) {
        $m = Find-PathMtu $t
        $Data.mtu.results += [ordered]@{ target = $t; pathMtu = $m }
        if ($m) { Write-Ok "Path MTU to ${t}: $m bytes" }
        else { Write-Skip "Could not measure MTU to $t (it does not answer ping - normal for protected servers)." }
    }
    $ref = @($Data.mtu.results | Where-Object { $_.pathMtu })
    if ($ref.Count -gt 0) {
        $min = ($ref | ForEach-Object { $_.pathMtu } | Measure-Object -Minimum).Minimum
        if ($min -lt 1400) {
            Add-Finding 'INFO' 'Network' "Small path MTU ($min bytes)." 'Usually fine. Values under ~1400 can happen with VPNs or some mobile/fiber setups and can rarely cause stalls.'
        }
        Add-Test 'MTU check' 'PASS' ''
    } else { Add-Test 'MTU check' 'NOT_RUN' 'No target answered ping with fixed-size packets' }
}

# =====================================================================
#  7. SOLACE SERVER CONNECTION TESTS
# =====================================================================
Write-Step 'Solace connection' 'Real Minecraft Java status pings and Bedrock pings to our servers.'
Invoke-Safe 'Solace tests' {
    # ---- Java ----
    $Data.server.java = [ordered]@{ host = $Script:JavaTargetHost; ip = $Script:JavaTarget; port = $Script:JavaTargetPort }
    if ($Script:JavaTarget) {
        $tcp = @()
        for ($i = 0; $i -lt $Config.TcpConnectAttempts; $i++) { $tcp += ,(Test-TcpConnect $Script:JavaTarget $Script:JavaTargetPort 4000); Start-Sleep -Milliseconds 700 }
        $tcpStats = Get-LatencyStats @($tcp | ForEach-Object { $_.ms })
        $Data.server.java.tcpConnect = [ordered]@{ attempts = $tcp; stats = $tcpStats }
        if ($tcpStats.received -gt 0) { Write-Ok ("Java port {0}: TCP connect avg {1} ms ({2}/{3} ok)" -f $Script:JavaTargetPort, $tcpStats.avg, $tcpStats.received, $tcpStats.sent) }
        else { Write-Bad ("Java port {0}: could not open a connection - {1}" -f $Script:JavaTargetPort, $tcp[0].error) }

        $st = @()
        for ($i = 0; $i -lt $Config.JavaStatusAttempts; $i++) {
            $st += ,(Invoke-JavaStatus $Script:JavaTarget $Script:JavaTargetPort $Config.ServerHost 6000)
            Start-Sleep -Milliseconds 1500
        }
        $pingStats = Get-LatencyStats @($st | ForEach-Object { $_.pingMs })
        $Data.server.java.statusPings = $st
        $Data.server.java.statusPingStats = $pingStats
        $okOne = $st | Where-Object { $_.ok } | Select-Object -First 1
        if ($okOne) {
            Write-Ok ("Minecraft Java ping: median {0} ms, max {1} ms ({2}/{3} ok)" -f $pingStats.median, $pingStats.max, $pingStats.received, $pingStats.sent)
            Write-Info ("Server says: {0}, players {1}/{2}" -f $okOne.version, $okOne.playersOnline, $okOne.playersMax)
            if ($pingStats.received -lt $pingStats.sent) {
                Add-Finding 'WARNING' 'Solace (Java)' "$($pingStats.sent - $pingStats.received) of $($pingStats.sent) Minecraft status pings failed." (($st | Where-Object { -not $_.ok } | ForEach-Object { $_.error } | Select-Object -Unique) -join '; ')
                Add-Test 'Java status ping' 'WARN' 'Some attempts failed'
            } else { Add-Test 'Java status ping' 'PASS' '' }
        } else {
            $err = ($st | ForEach-Object { $_.error } | Select-Object -Unique) -join '; '
            Write-Bad "Minecraft Java ping failed: $err"
            if ($tcpStats.received -gt 0) {
                Add-Finding 'PROBLEM' 'Solace (Java)' 'The server port opened, but the Minecraft status ping failed.' "Error: $err. This points to a problem after the connection is made (server side or protection layer). Please send this report to staff."
            } else {
                Add-Finding 'PROBLEM' 'Solace (Java)' 'Could not connect to the Solace Java address.' "Error: $err. If other websites and games work, the problem may be on the route to our server or on our side."
            }
            Add-Test 'Java status ping' 'FAIL' $err
        }
    } else {
        Write-Bad 'Skipping Java tests: the Java address could not be resolved.'
        Add-Test 'Java status ping' 'NOT_RUN' 'Java address not resolved'
        Add-Finding 'PROBLEM' 'DNS' "Could not resolve the Java address ($($Script:JavaTargetHost))." 'Your DNS may be blocking or failing. Try DNS 1.1.1.1.'
    }

    # ---- Bedrock ----
    $Data.server.bedrock = [ordered]@{ host = $Config.ServerHost; ip = $Script:BedrockIp; port = $Config.BedrockPort }
    if ($Script:BedrockIp) {
        $bp = @()
        for ($i = 0; $i -lt $Config.BedrockPingAttempts; $i++) { $bp += ,(Invoke-BedrockPing $Script:BedrockIp $Config.BedrockPort 2000); Start-Sleep -Milliseconds 500 }
        $bStats = Get-LatencyStats @($bp | ForEach-Object { $_.ms })
        $Data.server.bedrock.raknetPings = $bp
        $Data.server.bedrock.raknetStats = $bStats
        $bt = Test-TcpConnect $Script:BedrockIp $Config.BedrockPort 3000
        $Data.server.bedrock.tcpConnect = $bt
        if ($bStats.received -gt 0) {
            Write-Ok ("Bedrock ping: median {0} ms, max {1} ms ({2}/{3} ok)" -f $bStats.median, $bStats.max, $bStats.received, $bStats.sent)
            if ($bStats.lossPercent -ge 25) {
                Add-Finding 'WARNING' 'Solace (Bedrock)' "Bedrock pings lost: $($bStats.lossPercent)%." 'Bedrock uses UDP, which suffers more from unstable connections.'
                Add-Test 'Bedrock ping' 'WARN' "$($bStats.lossPercent)% lost"
            } else { Add-Test 'Bedrock ping' 'PASS' '' }
        } else {
            Write-Warn 'No reply to the Bedrock (RakNet) ping.'
            if ($bt.ok) { Write-Info "Bedrock TCP port $($Config.BedrockPort) is open ($($bt.ms) ms)." }
            Add-Finding 'INFO' 'Solace (Bedrock)' 'The Bedrock server did not answer the classic RakNet ping.' 'This can be normal if the server uses the newer Bedrock connection method. Only a problem if you also cannot join on Bedrock.'
            Add-Test 'Bedrock ping' 'WARN' 'No RakNet reply (may be normal)'
        }
    } else {
        Add-Test 'Bedrock ping' 'NOT_RUN' 'Bedrock address not resolved'
    }
}

# =====================================================================
#  8. STABILITY TEST
# =====================================================================
Write-Step 'Stability test' ("Pings your router, the internet and Solace once per second for {0} seconds." -f $Config.StabilitySeconds)
Invoke-Safe 'Stability test' {
    $targets = [ordered]@{}
    if ($Script:Gateway) { $targets['Your router'] = $Script:Gateway }
    $targets['Internet (' + $Config.ReferenceHosts[0] + ')'] = $Config.ReferenceHosts[0]
    if ($Script:BedrockIp) { $targets['Solace (' + $Script:BedrockIp + ')'] = $Script:BedrockIp }
    if ($Script:JavaTarget -and $Script:JavaTarget -ne $Script:BedrockIp) { $targets['Solace Java (' + $Script:JavaTarget + ')'] = $Script:JavaTarget }

    $series = [ordered]@{}; foreach ($k in $targets.Keys) { $series[$k] = New-Object System.Collections.ArrayList }
    $timeline = New-Object System.Collections.ArrayList
    $javaSeries = New-Object System.Collections.ArrayList
    $wifiSeries = New-Object System.Collections.ArrayList
    $buf = New-Object byte[] 32
    $opt = New-Object System.Net.NetworkInformation.PingOptions(128, $false)
    $total = $Config.StabilitySeconds
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $second = 0
    while ($clock.Elapsed.TotalSeconds -lt $total -and $second -lt ($total + 30)) {
        $tick = [Diagnostics.Stopwatch]::StartNew()
        $pingers = @(); $tasks = @(); $keys = @()
        foreach ($k in $targets.Keys) {
            $p = New-Object System.Net.NetworkInformation.Ping
            $pingers += $p; $keys += $k
            $tasks += $p.SendPingAsync($targets[$k], $Config.PingTimeoutMs, $buf, $opt)
        }
        try { [void][System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]$tasks, $Config.PingTimeoutMs + 1500) } catch { }
        $row = [ordered]@{ t = (Get-Date).ToString('HH:mm:ss') }
        for ($i = 0; $i -lt $tasks.Count; $i++) {
            $v = $null
            try {
                if ($tasks[$i].Status -eq 'RanToCompletion' -and $tasks[$i].Result.Status -eq 'Success') { $v = [double]$tasks[$i].Result.RoundtripTime }
            } catch { }
            [void]$series[$keys[$i]].Add($v)
            $row[$keys[$i]] = $v
            $pingers[$i].Dispose()
        }

        # Minecraft Java status ping every N seconds
        if ($Script:JavaTarget -and ($second % $Config.JavaPingEverySec -eq 0)) {
            $js = Invoke-JavaStatus $Script:JavaTarget $Script:JavaTargetPort $Config.ServerHost 4000
            [void]$javaSeries.Add([ordered]@{ t = $row.t; ok = $js.ok; pingMs = $js.pingMs; connectMs = $js.connectMs; error = $js.error })
            $row['Minecraft Java ping'] = $js.pingMs
        }
        # Wi-Fi signal every 10 s
        if ($Script:IsWifi -and ($second % 10 -eq 0)) {
            $w = Get-WifiInfo
            if ($w.available) { [void]$wifiSeries.Add([ordered]@{ t = $row.t; signal = $w.signalPercent; rx = $w.receiveMbps }) }
        }
        [void]$timeline.Add($row)

        # progress line
        $pct = [math]::Min(100, [int](100 * $clock.Elapsed.TotalSeconds / $total))
        $bar = ('#' * [int]($pct / 4)).PadRight(25, '.')
        $show = @()
        foreach ($k in $targets.Keys) {
            $v = $row[$k]; $short = ($k -split ' ')[0..1] -join ' '
            $show += $(if ($null -eq $v) { "${short}: lost" } else { "${short}: $v ms" })
        }
        Write-Host ("`r   [{0}] {1,3}%  {2}     " -f $bar, $pct, ($show -join ' | ')) -NoNewline -ForegroundColor Gray

        $second++
        $rest = 1000 - [int]$tick.Elapsed.TotalMilliseconds
        if ($rest -gt 0) { Start-Sleep -Milliseconds $rest }
    }
    Write-Host ''

    $Data.stability.durationSeconds = [math]::Round($clock.Elapsed.TotalSeconds, 0)
    $Data.stability.targets = $targets
    $Data.stability.stats = [ordered]@{}
    foreach ($k in $targets.Keys) {
        $s = Get-LatencyStats $series[$k].ToArray()
        $Data.stability.stats[$k] = $s
        if ($s.received -eq 0) { Write-Skip "${k}: no replies (does not answer ping)" }
        else {
            $line = "{0}: avg {1} ms, median {2}, p95 {3}, max {4}, jitter {5}, loss {6}%, spikes {7}" -f $k, $s.avg, $s.median, $s.p95, $s.max, $s.jitter, $s.lossPercent, $s.spikes
            if ($s.lossPercent -ge 2 -or $s.spikes -gt [math]::Max(2, $s.sent * 0.05)) { Write-Warn $line } else { Write-Ok $line }
        }
    }
    $jv = @($javaSeries | ForEach-Object { $_.pingMs })
    $Data.stability.javaStatusSeries = $javaSeries.ToArray()
    $Data.stability.javaStatusStats = Get-LatencyStats $jv
    if ($javaSeries.Count -gt 0) {
        $js = $Data.stability.javaStatusStats
        Write-Ok ("Minecraft Java ping during test: median {0} ms, max {1} ms, failed {2}/{3}" -f $js.median, $js.max, $js.lost, $js.sent)
    }
    $Data.stability.wifiSignal = $wifiSeries.ToArray()
    $Data.stability.timeline = $timeline.ToArray()
    Add-Test 'Stability test' 'PASS' ''
}

# =====================================================================
#  9. OPTIONAL LOAD TEST (bufferbloat)
# =====================================================================
Write-Step 'Load test (optional)' 'Measures ping while downloading, to spot "bufferbloat".'
if ($Data.consent.loadTest) {
    Invoke-Safe 'Load test' {
        $ref = $Config.ReferenceHosts[0]
        $idle = @(); for ($i = 0; $i -lt 10; $i++) { $idle += (Send-OnePing $ref 1000); Start-Sleep -Milliseconds 250 }
        $wc = New-Object System.Net.WebClient
        $done = $false
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $task = $wc.DownloadDataTaskAsync($Config.LoadTestUrl + $Config.LoadTestBytes)
        $loaded = @()
        while (-not $task.IsCompleted -and $sw.Elapsed.TotalSeconds -lt 30) {
            $loaded += (Send-OnePing $ref 2000); Start-Sleep -Milliseconds 250
        }
        $secs = $sw.Elapsed.TotalSeconds
        $bytes = 0
        if ($task.IsCompleted -and -not $task.IsFaulted) { $bytes = $task.Result.Length; $done = $true } else { try { $wc.CancelAsync() } catch { } }
        $wc.Dispose()
        $si = Get-LatencyStats $idle; $sl = Get-LatencyStats $loaded
        $mbps = $null; if ($done -and $secs -gt 0) { $mbps = [math]::Round($bytes * 8 / $secs / 1e6, 1) }
        $inc = $null; if ($si.median -ne $null -and $sl.median -ne $null) { $inc = Round1 ($sl.median - $si.median) }
        $Data.loadTest = [ordered]@{ idle = $si; loaded = $sl; downloadMbps = $mbps; completed = $done; seconds = [math]::Round($secs, 1); latencyIncreaseMs = $inc }
        Write-Ok ("Idle ping median {0} ms -> while downloading {1} ms (download ~{2} Mbps)" -f $si.median, $sl.median, $mbps)
        if ($null -ne $inc -and $inc -gt 100) {
            Add-Finding 'WARNING' 'Home network' "Ping rises a lot while downloading (+$inc ms): bufferbloat." 'Downloads, streams or updates on your network will cause lag spikes. Enabling SQM / QoS on the router helps.'
        } elseif ($null -ne $inc -and $inc -gt 40) {
            Add-Finding 'INFO' 'Home network' "Ping rises somewhat while downloading (+$inc ms)." 'Other heavy use on your network can cause some lag.'
        }
        Add-Test 'Load test' 'PASS' ''
    }
} else {
    Write-Skip 'Skipped (not selected).'
    Add-Test 'Load test' 'NOT_RUN' 'Not selected by player'
}

# =====================================================================
#  10. ROUTING (traceroute + pathping)
# =====================================================================
Write-Step 'Route check' 'Traceroute and a router-by-router test: the path your data takes to our servers.'
Invoke-Safe 'Route check' {
    $Data.routing.traceroutes = @()
    $done = @{}
    $list = @()
    if ($Script:JavaTarget) { $list += ,@($Script:JavaTarget, 'Solace Java') }
    if ($Script:BedrockIp -and $Script:BedrockIp -ne $Script:JavaTarget) { $list += ,@($Script:BedrockIp, 'Solace Bedrock') }
    $list += ,@($Config.ReferenceHosts[0], 'Internet reference')
    foreach ($item in $list) {
        if ($done.ContainsKey($item[0])) { continue }
        $done[$item[0]] = $true
        $tr = Invoke-Tracert $item[0] $item[1]
        if ($tr) {
            $Data.routing.traceroutes += $tr
            $resp = @($tr.hops | Where-Object { $_.responded }).Count
            $countries = @($tr.hops | Where-Object { $_.country } | ForEach-Object { $_.country } | Select-Object -Unique)
            $cs = $(if ($countries.Count -gt 0) { ' via ' + ($countries -join ' > ') } else { '' })
            Write-Ok ("{0}: {1} hops ({2} answered){3}{4}" -f $item[1], $tr.hops.Count, $resp, $cs, $(if ($tr.reached) { '' } else { ' - last hop did not answer (often normal)' }))
            Add-Test "Traceroute $($item[1])" 'PASS' ''
        }
    }

    # router-by-router loss / spike test (works even when some routers stay silent)
    $jt = @($Data.routing.traceroutes | Where-Object { $_.label -eq 'Solace Java' }) | Select-Object -First 1
    if (-not $jt) { $jt = @($Data.routing.traceroutes) | Select-Object -First 1 }
    $hl = @()
    if ($jt) { $hl = @($jt.hops | Where-Object { $_.responded -and $_.ip }) }
    if ($Config.HopTestPings -gt 0 -and $hl.Count -gt 0) {
        Write-Info ("Testing each router on the route to {0} ({1} routers, about {2} seconds)..." -f $jt.label, $hl.Count, $Config.HopTestPings)
        $ser = @{}; foreach ($h in $hl) { $ser["$($h.hop)"] = New-Object System.Collections.ArrayList }
        $buf2 = New-Object byte[] 32
        $opt2 = New-Object System.Net.NetworkInformation.PingOptions(128, $false)
        for ($i = 0; $i -lt $Config.HopTestPings; $i++) {
            $t0 = [Diagnostics.Stopwatch]::StartNew()
            $pg = @(); $tk = @()
            foreach ($h in $hl) { $pp1 = New-Object System.Net.NetworkInformation.Ping; $pg += $pp1; $tk += $pp1.SendPingAsync($h.ip, 1000, $buf2, $opt2) }
            try { [void][System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]$tk, 2500) } catch { }
            for ($k = 0; $k -lt $tk.Count; $k++) {
                $v = $null
                try { if ($tk[$k].Status -eq 'RanToCompletion' -and $tk[$k].Result.Status -eq 'Success') { $v = [double]$tk[$k].Result.RoundtripTime } } catch { }
                [void]$ser["$($hl[$k].hop)"].Add($v)
                $pg[$k].Dispose()
            }
            Write-Host ("`r   ...    router test {0}/{1}   " -f ($i + 1), $Config.HopTestPings) -NoNewline -ForegroundColor DarkGray
            $rest = 1000 - [int]$t0.Elapsed.TotalMilliseconds
            if ($rest -gt 0) { Start-Sleep -Milliseconds $rest }
        }
        Write-Host ''
        $rowsH = @()
        foreach ($h in $hl) {
            $rowsH += [ordered]@{ hop = $h.hop; ip = $h.ip; city = $h.city; country = $h.country; org = $h.org; stats = (Get-LatencyStats $ser["$($h.hop)"].ToArray()) }
        }
        $Data.routing.hopTest = [ordered]@{ target = $jt.target; label = $jt.label; pings = $Config.HopTestPings; rows = $rowsH }
        Write-Ok 'Router-by-router test finished.'
        Add-Test 'Router-by-router test' 'PASS' ''
    } else {
        Add-Test 'Router-by-router test' 'NOT_RUN' 'No routers answered on the route'
    }

    if ($Config.RunPathPing -and $Script:JavaTarget) {
        $tgt = $Script:JavaTarget
        Write-Info "Running pathping to $tgt (about 2 - 3 minutes, please wait)..."
        try {
            $pp = @(& pathping.exe -n -q $Config.PathPingQueries -p 250 -w 1000 -h $Config.TracerouteMaxHops $tgt 2>&1 | ForEach-Object { "$_" })
            $rows = @(ConvertFrom-PathPing $pp)
            $Data.routing.pathping = [ordered]@{ target = $tgt; rows = $rows; raw = $pp }
            Write-Ok ("pathping finished ({0} hops with statistics)" -f $rows.Count)
            Add-Test 'PathPing' 'PASS' ''
        } catch {
            Add-Test 'PathPing' 'NOT_RUN' (Get-ErrMsg $_)
            Write-Skip 'pathping not available.'
        }
    }
}

# =====================================================================
#  11. ANALYSIS
# =====================================================================
Write-Step 'Analysing results' 'Looking for likely causes. Results are hints, not proof.'
Invoke-Safe 'Analysis' {
    $st = $Data.stability.stats
    $gwKey  = @($st.Keys | Where-Object { $_ -like 'Your router*' }) | Select-Object -First 1
    $refKey = @($st.Keys | Where-Object { $_ -like 'Internet*' }) | Select-Object -First 1
    $srvKey = @($st.Keys | Where-Object { $_ -like 'Solace*' }) | Select-Object -First 1
    $gw = $null; $rf = $null; $sv = $null
    if ($gwKey) { $gw = $st[$gwKey] }; if ($refKey) { $rf = $st[$refKey] }; if ($srvKey) { $sv = $st[$srvKey] }

    # --- home network ---
    $gwBad = $false
    if ($gw -and $gw.received -gt 0) {
        $limit = $(if ($Script:IsWifi) { 20 } else { 10 })
        if ($gw.lossPercent -ge 2 -or $gw.p95 -gt 50 -or $gw.avg -gt $limit) {
            $gwBad = $true
            $where = $(if ($Script:IsWifi) { 'Wi-Fi' } else { 'Home network' })
            Add-Finding 'PROBLEM' $where 'The connection between your PC and your router is unstable.' ("Router: avg $($gw.avg) ms, p95 $($gw.p95) ms, max $($gw.max) ms, loss $($gw.lossPercent)%. " + $(if ($Script:IsWifi) { 'This is usually Wi-Fi: move closer to the router, use 5 GHz, or use a LAN cable.' } else { 'Check the cable, router and other devices using the network.' }))
        }
    }
    $wifiS = @($Data.stability.wifiSignal)
    if ($wifiS.Count -ge 3) {
        $sig = @($wifiS | ForEach-Object { $_.signal })
        $mn = ($sig | Measure-Object -Minimum).Minimum; $mx = ($sig | Measure-Object -Maximum).Maximum
        if (($mx - $mn) -ge 20) { Add-Finding 'WARNING' 'Wi-Fi' "Wi-Fi signal changed a lot during the test ($mn% to $mx%)." 'An unstable Wi-Fi signal causes ping spikes.' }
    }

    # --- ISP / internet ---
    if ($rf -and $rf.received -gt 0) {
        $gwLoss = $(if ($gw -and $gw.received -gt 0) { $gw.lossPercent } else { 0 })
        if ($rf.lossPercent -ge 2 -and $gwLoss -lt 1) {
            Add-Finding 'PROBLEM' 'ISP / internet' 'Packets are lost after your router (on the way to the internet).' "Internet loss $($rf.lossPercent)%, router loss $gwLoss%. This points to the ISP or the modem/line, not your PC."
        }
        if ($rf.jitter -gt 20 -and -not $gwBad) {
            Add-Finding 'WARNING' 'ISP / internet' "High jitter to the internet ($($rf.jitter) ms)." 'Unstable ping that is not caused by your home network. Could be ISP congestion.'
        }
        if ($rf.spikes -gt [math]::Max(2, $rf.sent * 0.05)) {
            Add-Finding 'WARNING' 'Stability' "Frequent ping spikes to the internet ($($rf.spikes) of $($rf.received))." "Spike = over $($rf.spikeThreshold) ms."
        }
        if ($rf.interruptions -gt 0) {
            Add-Finding 'PROBLEM' 'Stability' "Your connection dropped out $($rf.interruptions) time(s) (3+ seconds with no replies)." 'Short internet outages cause disconnects and "timed out" errors.'
        }
    }

    # --- server path ---
    $js = $Data.stability.javaStatusStats
    $srvMedian = $null; $srvName = $null
    if ($js -and $js.received -gt 0) { $srvMedian = $js.median; $srvName = 'Minecraft Java ping' }
    elseif ($sv -and $sv.received -gt 0) { $srvMedian = $sv.median; $srvName = 'ping to Solace' }
    if ($srvMedian -and $rf -and $rf.received -gt 0) {
        $diff = $srvMedian - $rf.median
        $Data.server.serverVsInternetMs = Round1 $diff
        if ($diff -gt 100) {
            Add-Finding 'WARNING' 'Routing' "Your route to Solace is much slower than to the general internet (+$([int]$diff) ms)." "$srvName median $srvMedian ms vs internet median $($rf.median) ms. Possible long or indirect route between your ISP and our network. See Traceroute.txt."
        }
    }
    $country = "$($Data.publicInfo.country)"
    $sea = @('PH','SG','MY','ID','TH','VN','BN','KH','LA','MM')
    if ($srvMedian -and $country -and ($sea -contains $country) -and $srvMedian -gt 120) {
        Add-Finding 'WARNING' 'Routing' "Ping to Solace ($srvMedian ms) is high for a player in $country." 'From Southeast Asia to Singapore, 30 - 90 ms is typical. Something on the route is slower than expected.'
    }
    if ($sv -and $sv.received -gt 0 -and $sv.lossPercent -ge 2 -and ($null -eq $rf -or $rf.lossPercent -lt 1)) {
        Add-Finding 'WARNING' 'Routing' "Packet loss only on the way to Solace ($($sv.lossPercent)%)." 'The internet in general was fine, so the loss is somewhere on the route to our server. Staff will check the traceroute.'
    }
    if ($js -and $js.sent -gt 0 -and $js.lost -gt 0) {
        Add-Finding 'WARNING' 'Solace (Java)' "$($js.lost) of $($js.sent) Minecraft status pings failed during the stability test." (($Data.stability.javaStatusSeries | Where-Object { -not $_.ok } | ForEach-Object { $_.error } | Select-Object -Unique) -join '; ')
    }

    # --- traceroute analysis ---
    $Data.routing.notes = @()
    foreach ($tr in @($Data.routing.traceroutes)) {
        $prev = $null
        foreach ($h in @($tr.hops | Where-Object { $_.responded })) {
            if ($prev -and $h.avgMs -ne $null -and $prev.avgMs -ne $null -and ($h.avgMs - $prev.avgMs) -gt 80) {
                $note = "{0}: latency jumps from {1} ms (hop {2} {3}{4}) to {5} ms (hop {6} {7}{8})." -f $tr.label, $prev.avgMs, $prev.hop, $prev.ip, $(if ($prev.country) { " [$($prev.city), $($prev.country)]" } else { '' }), $h.avgMs, $h.hop, $h.ip, $(if ($h.country) { " [$($h.city), $($h.country)]" } else { '' })
                $Data.routing.notes += $note
            }
            $prev = $h
        }
        if ($country -and $tr.label -like 'Solace*') {
            # A hop only counts as a detour if the latency really jumps there and stays high.
            # IP databases often show a company's home country, not where the router is.
            $hr = @($tr.hops | Where-Object { $_.responded -and $null -ne $_.avgMs })
            $detour = @(); $geoOnly = @()
            if ($hr.Count -ge 2) {
                $dest = $hr[$hr.Count - 1].avgMs
                for ($i = 1; $i -lt ($hr.Count - 1); $i++) {
                    $h = $hr[$i]; $pv = $hr[$i - 1]
                    if ($h.country -and $h.country -ne $country -and $h.country -ne $Config.ServerCountry) {
                        if (($h.avgMs - $pv.avgMs) -ge 50 -and ($dest - $pv.avgMs) -ge 50) { $detour += "$($h.country) (hop $($h.hop), +$([int]($h.avgMs - $pv.avgMs)) ms)" }
                        else { $geoOnly += $h.country }
                    }
                }
            }
            if ($detour.Count -gt 0) {
                $Data.routing.notes += ("{0}: likely detour via {1}." -f $tr.label, ($detour -join ', '))
                Add-Finding 'WARNING' 'Routing' ("Your route to Solace likely makes a detour via " + ($detour -join ', ') + '.') "Latency jumps at that point and stays high. Your ISP controls this route."
            } elseif ($geoOnly.Count -gt 0) {
                $Data.routing.notes += ("{0}: IP databases place some routers in {1}, but latency does not jump there, so the traffic most likely stays in the region (normal)." -f $tr.label, (($geoOnly | Select-Object -Unique) -join ', '))
            }
        }
    }
    foreach ($n in $Data.routing.notes) { Write-Info $n }

    # router-by-router test: loss that continues to the last router = real loss
    if ($Data.routing.hopTest -and @($Data.routing.hopTest.rows).Count -gt 0) {
        $hr2 = @($Data.routing.hopTest.rows)
        $endS = $hr2[$hr2.Count - 1].stats
        if ($endS.lossPercent -ge 3) {
            $start = $hr2[$hr2.Count - 1]
            for ($i = $hr2.Count - 1; $i -ge 0; $i--) { if ($hr2[$i].stats.lossPercent -ge 3) { $start = $hr2[$i] } else { break } }
            Add-Finding 'WARNING' 'Routing' "Packet loss all the way to the end of the route ($($endS.lossPercent)%)." "It starts around hop $($start.hop) ($($start.ip) $($start.org)). Loss that continues to the last router is real."
        }
    }

    # pathping: loss that continues to the end = real loss
    if ($Data.routing.pathping -and @($Data.routing.pathping.rows).Count -gt 0) {
        $rows = @($Data.routing.pathping.rows)
        $last = $rows[$rows.Count - 1]
        $Data.routing.pathpingEndLossPct = $last.srcLossPct
        if ($last.srcLossPct -ge 2) {
            $first = $rows | Where-Object { $_.srcLossPct -ge 2 } | Select-Object -First 1
            Add-Finding 'WARNING' 'Routing' "pathping saw $($last.srcLossPct)% loss all the way to the end of the route." "Loss starts around hop $($first.hop) ($($first.address)). Loss that continues to the last hop is real; loss that appears at one hop only is usually a router ignoring pings."
        }
    }

    if (@($Script:Findings | Where-Object { $_.level -ne 'INFO' }).Count -eq 0) {
        Add-Finding 'INFO' 'Overall' 'No clear network problem was found during this test.' 'If lag happens at other times, run the tool again while it is happening.'
    }
    Add-Test 'Analysis' 'PASS' ''
}

# =====================================================================
#  WRITE REPORTS
# =====================================================================
$Data.meta.finished = (Get-Date).ToString('o')
$Data.meta.durationMinutes = [math]::Round(((Get-Date) - $Script:StartTime).TotalMinutes, 1)
$Data.findings = $Script:Findings.ToArray()
$Data.tests = $Script:Tests.ToArray()


function Format-Stats($s) {
    if (-not $s) { return 'n/a' }
    if ($s.received -eq 0) { return "no replies ($($s.sent) sent)" }
    return ("sent {0}, received {1}, loss {2}% | min {3} / avg {4} / median {5} / p95 {6} / max {7} ms | jitter {8} ms | spikes {9} (>{10} ms) | drop-outs {11}" -f `
        $s.sent, $s.received, $s.lossPercent, $s.min, $s.avg, $s.median, $s.p95, $s.max, $s.jitter, $s.spikes, $s.spikeThreshold, $s.interruptions)
}

$privacy = @'
PRIVACY NOTE
This report may contain: your public IP address, your ISP name, your approximate
location (city level), your local IP addresses, and the network path (routers) to
Solace. It does NOT contain passwords, files, browser data, Wi-Fi names or
MAC addresses. Nothing was uploaded. Only share this file with Solace staff.
'@

$hdr = New-Object System.Text.StringBuilder
[void]$hdr.AppendLine('SOLACE NETWORK DIAGNOSTICS')
[void]$hdr.AppendLine("Version     : $ScriptVersion")
[void]$hdr.AppendLine("Made by     : Solace (NotEvilKitty) - solaceclient.com")
[void]$hdr.AppendLine("Started     : $($Data.meta.started)")
[void]$hdr.AppendLine("Finished    : $($Data.meta.finished)  ($($Data.meta.durationMinutes) min)")
[void]$hdr.AppendLine("Server      : $($Config.ServerHost)  (Java $($Script:JavaTargetHost):$($Script:JavaTargetPort) -> $($Script:JavaTarget), Bedrock $($Script:BedrockIp):$($Config.BedrockPort))")
[void]$hdr.AppendLine("Lookups     : $(if ($Data.consent.onlineLookups) { 'allowed' } else { 'not allowed' }) | Load test: $(if ($Data.consent.loadTest) { 'yes' } else { 'no' })")
[void]$hdr.AppendLine('')
[void]$hdr.AppendLine($privacy)
$Header = $hdr.ToString()

# ---------- Summary.txt ----------
$sum = New-Object System.Text.StringBuilder
[void]$sum.AppendLine($Header)
[void]$sum.AppendLine('SUMMARY')
[void]$sum.AppendLine('=======')
[void]$sum.AppendLine("Connection : $($Data.network.connectionType) ($($Data.network.linkSpeed))")
if ($Data.publicInfo.org) { [void]$sum.AppendLine("ISP        : $($Data.publicInfo.org)  ($($Data.publicInfo.city), $($Data.publicInfo.country))") }
if ($Data.stability.stats) { foreach ($k in @($Data.stability.stats.Keys)) {
    $s = $Data.stability.stats[$k]
    if ($s.received -gt 0) { [void]$sum.AppendLine(("{0,-36}: median {1} ms, p95 {2} ms, max {3} ms, loss {4}%, jitter {5} ms" -f $k, $s.median, $s.p95, $s.max, $s.lossPercent, $s.jitter)) }
    else { [void]$sum.AppendLine(("{0,-36}: no replies (does not answer ping)" -f $k)) }
} }
if ($Data.stability.javaStatusStats -and $Data.stability.javaStatusStats.received -gt 0) {
    $j = $Data.stability.javaStatusStats
    [void]$sum.AppendLine(("{0,-36}: median {1} ms, max {2} ms, failed {3}/{4}" -f 'Minecraft Java status ping', $j.median, $j.max, $j.lost, $j.sent))
}
if ($Data.server.bedrock.raknetStats -and $Data.server.bedrock.raknetStats.received -gt 0) {
    $b = $Data.server.bedrock.raknetStats
    [void]$sum.AppendLine(("{0,-36}: median {1} ms, max {2} ms, lost {3}/{4}" -f 'Bedrock ping', $b.median, $b.max, $b.lost, $b.sent))
}
[void]$sum.AppendLine('')
[void]$sum.AppendLine('POSSIBLE ISSUES FOUND (hints, not proof)')
[void]$sum.AppendLine('----------------------------------------')
$order = @{ 'PROBLEM' = 0; 'WARNING' = 1; 'INFO' = 2 }
foreach ($f in @($Script:Findings | Sort-Object { $order[$_.level] })) {
    [void]$sum.AppendLine("[$($f.level)] $($f.area): $($f.text)")
    if ($f.evidence) { [void]$sum.AppendLine("          $($f.evidence)") }
}
[void]$sum.AppendLine('')
[void]$sum.AppendLine('NOTE: Ping to a server (ICMP) and TCP connect time are not the same as your')
[void]$sum.AppendLine('in-game ping, but they follow the same path and show problems on it.')

# ---------- System_Information.txt ----------
$sys = New-Object System.Text.StringBuilder
[void]$sys.AppendLine($Header)
[void]$sys.AppendLine('SYSTEM INFORMATION'); [void]$sys.AppendLine('==================')
if ($Data.system.os) {
    [void]$sys.AppendLine("Windows      : $($Data.system.os.name) $($Data.system.os.displayVersion) (build $($Data.system.os.build).$($Data.system.os.ubr), $($Data.system.os.architecture))")
    [void]$sys.AppendLine("PC           : $($Data.system.computer.manufacturer) $($Data.system.computer.model)")
    foreach ($c in $Data.system.cpu) { [void]$sys.AppendLine("CPU          : $($c.name) - $($c.cores) cores / $($c.threads) threads, $($c.maxClockMHz) MHz, load $($c.loadPercent)%") }
    [void]$sys.AppendLine("RAM          : $($Data.system.computer.totalRamGB) GB total, $($Data.system.computer.freeRamGB) GB free")
    foreach ($g in $Data.system.gpu) { [void]$sys.AppendLine("GPU          : $($g.name) (driver $($g.driverVersion)) $($g.mode)") }
    [void]$sys.AppendLine("Uptime       : $($Data.system.uptime.days) days $($Data.system.uptime.hours) hours (last boot $($Data.system.uptime.lastBoot))")
    [void]$sys.AppendLine("Time         : $($Data.system.time.now)  ($($Data.system.time.timezoneName))")
}
[void]$sys.AppendLine('')
[void]$sys.AppendLine('NETWORK ADAPTERS'); [void]$sys.AppendLine('----------------')
foreach ($a in @($Data.network.adapters)) {
    [void]$sys.AppendLine("- $($a.name): $($a.description)")
    [void]$sys.AppendLine("    status $($a.status), speed $($a.linkSpeed), media $($a.physicalMediaType), virtual $($a.virtual)")
    [void]$sys.AppendLine("    driver $($a.driverProvider) $($a.driverVersion) ($($a.driverDate))")
}
[void]$sys.AppendLine('')
[void]$sys.AppendLine('ACTIVE CONNECTIONS'); [void]$sys.AppendLine('------------------')
foreach ($i in @($Data.network.activeInterfaces)) {
    [void]$sys.AppendLine("- $($i.alias) ($($i.description)), MTU $($i.mtu)")
    [void]$sys.AppendLine("    IPv4 $($i.ipv4 -join ', ') | gateway $($i.ipv4Gateway)")
    [void]$sys.AppendLine("    IPv6 $($i.ipv6 -join ', ') | gateway $($i.ipv6Gateway)")
    [void]$sys.AppendLine("    DNS  $($i.dnsServers -join ', ')")
}
[void]$sys.AppendLine("Main connection : $($Data.network.mainAdapter) ($($Data.network.connectionType), $($Data.network.linkSpeed))")
[void]$sys.AppendLine("Default gateway : $($Data.network.defaultGateway)")
if ($Data.network.vpnLikeAdapters) { [void]$sys.AppendLine("VPN / tunnel    : $($Data.network.vpnLikeAdapters -join '; ')") }
if ($Data.network.wifi) {
    $w = $Data.network.wifi
    [void]$sys.AppendLine("Wi-Fi           : signal $($w.signalPercent)%, $($w.radioType), band $($w.band), channel $($w.channel), rx $($w.receiveMbps) / tx $($w.transmitMbps) Mbps $($w.note)")
}

# ---------- Network_Stability.txt ----------
$stb = New-Object System.Text.StringBuilder
[void]$stb.AppendLine($Header)
[void]$stb.AppendLine('NETWORK STABILITY'); [void]$stb.AppendLine('=================')
[void]$stb.AppendLine("Test length: $($Data.stability.durationSeconds) s, 1 ping per second per target, timeout $($Config.PingTimeoutMs) ms")
[void]$stb.AppendLine('Spike = more than 2x the median and at least 50 ms above it. Drop-out = 3+ lost in a row.')
[void]$stb.AppendLine('')
if ($Data.stability.stats) { foreach ($k in @($Data.stability.stats.Keys)) { [void]$stb.AppendLine("$k"); [void]$stb.AppendLine('   ' + (Format-Stats $Data.stability.stats[$k])) } }
[void]$stb.AppendLine('Minecraft Java status ping (real Minecraft protocol, every ' + $Config.JavaPingEverySec + ' s)')
[void]$stb.AppendLine('   ' + (Format-Stats $Data.stability.javaStatusStats))
[void]$stb.AppendLine('')
[void]$stb.AppendLine('QUICK CHECKS'); [void]$stb.AppendLine('------------')
if ($Data.connectivity.gatewayQuick) { [void]$stb.AppendLine('Router (10 pings)  : ' + (Format-Stats $Data.connectivity.gatewayQuick)) }
foreach ($n in @($Data.connectivity.internet)) { [void]$stb.AppendLine("Internet $($n.host): TCP 443 $(if ($n.tcp443.ok) { "$($n.tcp443.ms) ms" } else { 'FAILED ' + $n.tcp443.error }) | ping " + (Format-Stats $n.ping)) }
if ($Data.connectivity.ipv6Ping) { [void]$stb.AppendLine('IPv6 (Cloudflare)  : ' + (Format-Stats $Data.connectivity.ipv6Ping)) }
foreach ($m in @($Data.mtu.results)) { [void]$stb.AppendLine("Path MTU to $($m.target): $(if ($m.pathMtu) { "$($m.pathMtu) bytes" } else { 'not measurable' })") }
[void]$stb.AppendLine('')
[void]$stb.AppendLine('SOLACE SERVER TESTS'); [void]$stb.AppendLine('-------------------')
if ($Data.server.java.tcpConnect) { [void]$stb.AppendLine("Java TCP connect ($($Script:JavaTarget):$($Script:JavaTargetPort)): " + (Format-Stats $Data.server.java.tcpConnect.stats)) }
foreach ($s in @($Data.server.java.statusPings)) {
    if ($s.ok) { [void]$stb.AppendLine("  Java status: connect $($s.connectMs) ms, status $($s.statusMs) ms, ping $($s.pingMs) ms, $($s.version), players $($s.playersOnline)/$($s.playersMax)") }
    else { [void]$stb.AppendLine("  Java status: FAILED - $($s.error)") }
}
if ($Data.server.bedrock.raknetStats) { [void]$stb.AppendLine("Bedrock RakNet ping ($($Script:BedrockIp):$($Config.BedrockPort)): " + (Format-Stats $Data.server.bedrock.raknetStats)) }
if ($Data.server.bedrock.tcpConnect) { $bt = $Data.server.bedrock.tcpConnect; [void]$stb.AppendLine("Bedrock TCP $($Config.BedrockPort): $(if ($bt.ok) { "open ($($bt.ms) ms)" } else { 'not open - ' + $bt.error })") }
[void]$stb.AppendLine('NOTE: TCP connect time = time to open a connection (one round trip). It is not the in-game ping.')
if ($Data.loadTest -and $Data.loadTest.idle) {
    [void]$stb.AppendLine('')
    [void]$stb.AppendLine('LOAD TEST (bufferbloat)'); [void]$stb.AppendLine('-----------------------')
    [void]$stb.AppendLine('Idle    : ' + (Format-Stats $Data.loadTest.idle))
    [void]$stb.AppendLine('Loaded  : ' + (Format-Stats $Data.loadTest.loaded))
    [void]$stb.AppendLine("Download: $($Data.loadTest.downloadMbps) Mbps in $($Data.loadTest.seconds) s, latency increase $($Data.loadTest.latencyIncreaseMs) ms")
}
if (@($Data.stability.wifiSignal).Count -gt 0) {
    [void]$stb.AppendLine('')
    [void]$stb.AppendLine('WI-FI SIGNAL DURING TEST')
    foreach ($w in $Data.stability.wifiSignal) { [void]$stb.AppendLine("  $($w.t)  signal $($w.signal)%  rx $($w.rx) Mbps") }
}
[void]$stb.AppendLine('')
[void]$stb.AppendLine('PER-SECOND RESULTS (ms, "lost" = no reply)'); [void]$stb.AppendLine('------------------------------------------')
$cols = @(); if ($Data.stability.targets) { $cols = @($Data.stability.targets.Keys) }
[void]$stb.AppendLine(('time      ' + (($cols | ForEach-Object { ($_ -split ' \(')[0].PadRight(22).Substring(0, 22) }) -join '') + 'MC Java'))
foreach ($r in @($Data.stability.timeline)) {
    $line = "$($r.t)  "
    foreach ($c in $cols) { $v = $r[$c]; $line += $(if ($null -eq $v) { 'lost' } else { "$v" }).PadRight(22) }
    if ($r.Contains('Minecraft Java ping')) { $v = $r['Minecraft Java ping']; $line += $(if ($null -eq $v) { 'failed' } else { "$v" }) }
    [void]$stb.AppendLine($line)
}

# ---------- Traceroute.txt ----------
$trb = New-Object System.Text.StringBuilder
[void]$trb.AppendLine($Header)
[void]$trb.AppendLine('ROUTING / TRACEROUTE'); [void]$trb.AppendLine('====================')
[void]$trb.AppendLine(@'
How to read this:
- Each hop is a router between you and the server.
- "*" means that router did not answer the test. Many routers ignore or slow down
  these tests on purpose. A single silent or slow hop is NOT a problem if the
  hops after it are fine.
- Only latency or loss that CONTINUES to the last hop affects your game.
- Locations come from IP databases and are estimates; they can be wrong.
'@)
foreach ($tr in @($Data.routing.traceroutes)) {
    [void]$trb.AppendLine('')
    [void]$trb.AppendLine("TRACEROUTE: $($tr.label) ($($tr.target))  - destination answered: $($tr.reached)")
    [void]$trb.AppendLine(('{0,-4} {1,-8} {2,-8} {3,-8} {4,-40} {5}' -f 'Hop', 'Try 1', 'Try 2', 'Try 3', 'Address / name', 'Location / network'))
    foreach ($h in @($tr.hops)) {
        $t = @($h.times | ForEach-Object { if ($null -eq $_) { '*' } else { "$_ ms" } })
        while ($t.Count -lt 3) { $t += '' }
        $addr = $(if ($h.ip) { $h.ip } else { '(no reply)' })
        if ($h.hostname) { $addr = "$addr ($($h.hostname))" }
        $loc = ''
        if ($h.private) { $loc = 'private / local network' }
        elseif ($h.country) { $loc = "$($h.city), $($h.country) - $($h.org)" }
        [void]$trb.AppendLine(('{0,-4} {1,-8} {2,-8} {3,-8} {4,-40} {5}' -f $h.hop, $t[0], $t[1], $t[2], $addr, $loc))
    }
}
if (@($Data.routing.notes).Count -gt 0) {
    [void]$trb.AppendLine(''); [void]$trb.AppendLine('ROUTE NOTES (automatic, check before trusting)')
    foreach ($n in $Data.routing.notes) { [void]$trb.AppendLine("- $n") }
}
if ($Data.routing.hopTest) {
    [void]$trb.AppendLine('')
    [void]$trb.AppendLine("ROUTER-BY-ROUTER TEST: $($Data.routing.hopTest.label) ($($Data.routing.hopTest.target)), $($Data.routing.hopTest.pings) pings to every router at the same time")
    [void]$trb.AppendLine('Loss or spikes at ONE router only = that router ignores or slows tests (normal).')
    [void]$trb.AppendLine('Loss or spikes that continue down to the LAST line = real, and the first line where it starts is where it begins.')
    [void]$trb.AppendLine(('{0,-4} {1,-17} {2,-7} {3,-8} {4,-8} {5,-8} {6}' -f 'Hop', 'Address', 'Loss', 'Median', 'p95', 'Max', 'Network'))
    foreach ($r in @($Data.routing.hopTest.rows)) {
        $s = $r.stats
        [void]$trb.AppendLine(('{0,-4} {1,-17} {2,-7} {3,-8} {4,-8} {5,-8} {6}' -f $r.hop, $r.ip, "$($s.lossPercent)%", $s.median, $s.p95, $s.max, $r.org))
    }
}
if ($Data.routing.pathping) {
    [void]$trb.AppendLine('')
    [void]$trb.AppendLine("PATHPING to $($Data.routing.pathping.target) ($($Config.PathPingQueries) tests per hop)")
    [void]$trb.AppendLine('"Source to here" = loss from you to that hop. "This node" = loss caused at that hop.')
    [void]$trb.AppendLine('Loss that shows at one hop but NOT on later hops is just that router ignoring tests.')
    [void]$trb.AppendLine(('{0,-4} {1,-8} {2,-16} {3,-16} {4}' -f 'Hop', 'RTT', 'Source to here', 'This node', 'Address'))
    foreach ($r in @($Data.routing.pathping.rows)) {
        [void]$trb.AppendLine(('{0,-4} {1,-8} {2,-16} {3,-16} {4}' -f $r.hop, "$($r.rttMs) ms", "$($r.srcLost)/$($r.srcSent) = $($r.srcLossPct)%", "$($r.nodeLost)/$($r.nodeSent) = $($r.nodeLossPct)%", $r.address))
    }
}
[void]$trb.AppendLine(''); [void]$trb.AppendLine('RAW OUTPUT'); [void]$trb.AppendLine('----------')
foreach ($tr in @($Data.routing.traceroutes)) { [void]$trb.AppendLine("> tracert -d $($tr.target)"); foreach ($l in $tr.raw) { [void]$trb.AppendLine($l) } }
if ($Data.routing.pathping) { [void]$trb.AppendLine("> pathping -n $($Data.routing.pathping.target)"); foreach ($l in $Data.routing.pathping.raw) { [void]$trb.AppendLine($l) } }

# ---------- Full_Report.txt ----------
$full = New-Object System.Text.StringBuilder
[void]$full.AppendLine(($sum.ToString()))
[void]$full.AppendLine('')
[void]$full.AppendLine('TEST STATUS'); [void]$full.AppendLine('===========')
[void]$full.AppendLine('PASS = ran fine | WARN = ran, something odd | FAIL = ran, result bad | NOT_RUN = could not be done | ERROR = test crashed')
foreach ($t in $Script:Tests) { [void]$full.AppendLine(('{0,-8} {1,-28} {2}' -f $t.status, $t.name, $t.detail)) }
[void]$full.AppendLine('')
if ($Data.publicInfo.ip) {
    [void]$full.AppendLine('PUBLIC CONNECTION'); [void]$full.AppendLine('=================')
    [void]$full.AppendLine("Public IPv4 : $($Data.publicInfo.ip)")
    [void]$full.AppendLine("Public IPv6 : $($Data.publicInfo.ipv6)")
    [void]$full.AppendLine("ISP / ASN   : $($Data.publicInfo.org)")
    [void]$full.AppendLine("Location    : $($Data.publicInfo.city), $($Data.publicInfo.region), $($Data.publicInfo.country) ($($Data.publicInfo.timezone))")
    [void]$full.AppendLine('')
}
[void]$full.AppendLine('DNS'); [void]$full.AppendLine('===')
if ($Data.dns.srv) { [void]$full.AppendLine("SRV $($Data.dns.srv.name): $(if ($Data.dns.srv.ok) { "$($Data.dns.srv.target):$($Data.dns.srv.port)" } else { 'NOT FOUND - ' + $Data.dns.srv.error })") }
[void]$full.AppendLine("Java endpoint   : $($Script:JavaTargetHost) -> $($Script:JavaTarget)")
[void]$full.AppendLine("Bedrock endpoint: $($Config.ServerHost) -> $($Script:BedrockIp)")
foreach ($d in @($Data.dns.timings)) { [void]$full.AppendLine(("{0,-16} {1,-13} avg {2} ms, max {3} ms, failed {4}/{5}  [{6}]" -f $d.server, $(if ($d.isYourDns) { '(your DNS)' } else { '(public)' }), $d.avgMs, $d.maxMs, $d.failed, $d.queries, ($d.answers -join ' '))) }
[void]$full.AppendLine('')
[void]$full.AppendLine(($stb.ToString().Substring($Header.Length)))
[void]$full.AppendLine(($sys.ToString().Substring($Header.Length)))
[void]$full.AppendLine(($trb.ToString().Substring($Header.Length)))

# ---------- ONE report file: full report + detailed log ----------
Complete-Log 'test finished'
$Script:ReportSaved = $false
if ($Script:LogPath) {
    try {
        $out = New-Object System.Text.StringBuilder
        [void]$out.Append($full.ToString())
        [void]$out.AppendLine('')
        [void]$out.AppendLine('DETAILED RUN LOG (for Solace staff / debugging)')
        [void]$out.AppendLine('===============================================')
        foreach ($l in $Script:LogLines) { [void]$out.AppendLine($l) }
        [IO.File]::WriteAllText($Script:LogPath, $out.ToString(), $Utf8NoBom)
        $Script:ReportSaved = $true
    } catch { Write-Bad "Could not write the report: $(Get-ErrMsg $_)" }
}

# =====================================================================
#  DONE
# =====================================================================
Write-Host ''
Write-Host '  ==============================================================' -ForegroundColor Cyan
Write-Host '                         TEST FINISHED                           ' -ForegroundColor White
Write-Host '  ==============================================================' -ForegroundColor Cyan
Write-Host ''
$probs = @($Script:Findings | Where-Object { $_.level -eq 'PROBLEM' })
$warns = @($Script:Findings | Where-Object { $_.level -eq 'WARNING' })
foreach ($f in $probs) { Write-Bad "$($f.area): $($f.text)" }
foreach ($f in $warns) { Write-Warn "$($f.area): $($f.text)" }
if ($probs.Count -eq 0 -and $warns.Count -eq 0) { Write-Ok 'No clear problems found during this test.' }
Write-Host ''
if ($Script:ReportSaved) {
    Write-Host '  Your report was saved on your Desktop:' -ForegroundColor White
    Write-Host "    $ReportName" -ForegroundColor Yellow
    Write-Host ''
    Write-Host '  NEXT STEP: send that ONE file to Solace staff in our support ticket channel.' -ForegroundColor White
    Write-Host '  Only send it to staff. It contains your IP address and ISP.' -ForegroundColor DarkYellow
    try { Start-Process explorer.exe -ArgumentList "/select,`"$($Script:LogPath)`"" } catch { }
} else {
    Write-Bad 'The report file could not be saved on your Desktop.'
}
Write-Host ''
[void](Read-Host '  Press Enter to close this window')
