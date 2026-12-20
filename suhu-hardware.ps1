# ============================================================
# Monitor Suhu & Sensor - Teknisi Komputer Pontianak
# https://www.teknisikomputerpontianak.com/p/cek-suhu-cpu-dan-gpu-online-deteksi.html
#
# Skrip ini HANYA MEMBACA sensor yang disediakan Windows dan driver
# NVIDIA (jika ada). Tidak menginstal apa pun, tidak mengubah sistem,
# dan tidak mengirim data ke internet. Data hanya disajikan di
# alamat lokal http://localhost:8085 dan hanya bisa dibaca oleh
# halaman teknisikomputerpontianak.com yang sedang dibuka di browser
# komputer ini. Tekan Ctrl+C atau tutup jendela untuk berhenti.
#
# Sensor yang dibaca: suhu CPU (Thermal Zone Windows, perkiraan),
# beban CPU total dan per inti, clock CPU, memori, drive, serta
# suhu/beban/clock/daya/kipas/memori GPU NVIDIA.
#
# Batasan: suhu CPU dari Thermal Zone Windows di beberapa komputer
# bukan suhu inti CPU asli atau tidak tersedia. Suhu GPU hanya
# terbaca untuk kartu NVIDIA.
# ============================================================

$Port = 8085
$AllowedOrigins = @('https://www.teknisikomputerpontianak.com', 'https://teknisikomputerpontianak.com')
$Inv = [Globalization.CultureInfo]::InvariantCulture
$Deg = [string][char]176

function Fmt($v, $unit) {
    return ([double]$v).ToString('F1', $Inv) + ' ' + $unit
}

function To-Num($s) {
    $d = 0.0
    if ([double]::TryParse(([string]$s).Trim(), [Globalization.NumberStyles]::Float, $Inv, [ref]$d)) { return $d }
    return $null
}

function Field($f, $i) {
    if ($f.Count -gt $i) { return To-Num $f[$i] }
    return $null
}

function New-Node {
    param([string]$Text, [string]$Image = '', [string]$Value = '', [object[]]$Children = @())
    $n = [ordered]@{ Text = $Text; ImageURL = $Image; Children = $Children }
    if ($Value) { $n['Value'] = $Value }
    return $n
}

# --- cari nvidia-smi (hanya ada jika driver NVIDIA terpasang) ---
$Smi = $null
$found = Get-Command nvidia-smi.exe -ErrorAction SilentlyContinue
if ($found) { $Smi = $found.Source }
else {
    foreach ($p in @("$env:SystemRoot\System32\nvidia-smi.exe", "$env:ProgramFiles\NVIDIA Corporation\NVSMI\nvidia-smi.exe")) {
        if (Test-Path $p) { $Smi = $p; break }
    }
}

function Get-ThermalZones {
    $zones = New-Object System.Collections.Generic.List[object]
    $perf = @(Get-CimInstance Win32_PerfFormattedData_Counters_ThermalZoneInformation -ErrorAction SilentlyContinue)
    foreach ($t in $perf) {
        if ($t.Temperature -gt 0) {
            $zones.Add([pscustomobject]@{ Name = ([string]$t.Name).Trim('\'); C = ([double]$t.Temperature - 273.15) })
        }
    }
    if ($zones.Count -eq 0) {
        $acpi = @(Get-CimInstance -Namespace root/wmi -ClassName MSAcpi_ThermalZoneTemperature -ErrorAction SilentlyContinue)
        foreach ($t in $acpi) {
            if ($t.CurrentTemperature -gt 0) {
                $zones.Add([pscustomobject]@{ Name = ([string]$t.InstanceName).Trim('\'); C = ([double]$t.CurrentTemperature / 10 - 273.15) })
            }
        }
    }
    foreach ($z in $zones) { if ($z.C -gt 5 -and $z.C -lt 125) { $z } }
}

function Get-NvidiaGpus {
    if (-not $Smi) { return }
    $query = 'name,temperature.gpu,utilization.gpu,power.draw,fan.speed,clocks.gr,clocks.mem,memory.used,memory.total'
    $lines = & $Smi ('--query-gpu=' + $query) '--format=csv,noheader,nounits' 2>$null
    foreach ($line in @($lines)) {
        $f = ([string]$line) -split ',\s*'
        if ($f.Count -ge 2) {
            [pscustomobject]@{
                Name     = $f[0].Trim()
                Temp     = Field $f 1
                Load     = Field $f 2
                Power    = Field $f 3
                Fan      = Field $f 4
                ClockGpu = Field $f 5
                ClockMem = Field $f 6
                MemUsed  = Field $f 7
                MemTotal = Field $f 8
            }
        }
    }
}

$CpuName = 'CPU'
$cpuObj = Get-CimInstance Win32_Processor -ErrorAction SilentlyContinue | Select-Object -First 1
if ($cpuObj) { $CpuName = ([string]$cpuObj.Name).Trim() }

function Build-Tree {
    $hw = New-Object System.Collections.Generic.List[object]

    # --- CPU ---
    $cpuKids = New-Object System.Collections.Generic.List[object]
    $zones = @(Get-ThermalZones)
    if ($zones.Count -gt 0) {
        $tn = New-Object System.Collections.Generic.List[object]
        foreach ($z in $zones) {
            $tn.Add((New-Node ('Thermal Zone ' + $z.Name + ' (perkiraan)') '' (Fmt $z.C ($Deg + 'C'))))
        }
        $cpuKids.Add((New-Node 'Temperatures' '' '' $tn.ToArray()))
    }

    $procs = @(Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -ErrorAction SilentlyContinue)
    $total = $procs | Where-Object { $_.Name -eq '_Total' } | Select-Object -First 1
    $cores = @($procs | Where-Object { $_.Name -ne '_Total' } | Sort-Object { try { [int]$_.Name } catch { 0 } })
    $loadNodes = New-Object System.Collections.Generic.List[object]
    if ($total) { $loadNodes.Add((New-Node 'CPU Total' '' (Fmt $total.PercentProcessorTime '%'))) }
    $i = 1
    foreach ($c in $cores) {
        $loadNodes.Add((New-Node ('CPU Core #' + $i) '' (Fmt $c.PercentProcessorTime '%')))
        $i++
    }
    if ($loadNodes.Count -gt 0) { $cpuKids.Add((New-Node 'Load' '' '' $loadNodes.ToArray())) }

    $cpuNow = Get-CimInstance Win32_Processor -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cpuNow -and $cpuNow.CurrentClockSpeed) {
        $cpuKids.Add((New-Node 'Clocks' '' '' @((New-Node 'CPU Clock (perkiraan)' '' (Fmt $cpuNow.CurrentClockSpeed 'MHz')))))
    }
    $hw.Add((New-Node $CpuName 'images_icon/cpu.png' '' $cpuKids.ToArray()))

    # --- Memori ---
    $os = Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue
    if ($os -and $os.TotalVisibleMemorySize) {
        $tot = [double]$os.TotalVisibleMemorySize
        $free = [double]$os.FreePhysicalMemory
        $used = $tot - $free
        $mk = New-Object System.Collections.Generic.List[object]
        $mk.Add((New-Node 'Load' '' '' @((New-Node 'Memory' '' (Fmt ($used / $tot * 100) '%')))))
        $mk.Add((New-Node 'Data' '' '' @((New-Node 'Memory Used' '' (Fmt ($used / 1048576) 'GB')), (New-Node 'Memory Available' '' (Fmt ($free / 1048576) 'GB')))))
        $hw.Add((New-Node 'Generic Memory' 'images_icon/ram.png' '' $mk.ToArray()))
    }

    # --- Penyimpanan (drive) ---
    $dk = New-Object System.Collections.Generic.List[object]
    foreach ($v in @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' -ErrorAction SilentlyContinue)) {
        if ($v.Size) {
            $size = [double]$v.Size
            $freeV = [double]$v.FreeSpace
            $loadV = New-Node 'Load' '' '' @((New-Node ('Used Space ' + $v.DeviceID) '' (Fmt (($size - $freeV) / $size * 100) '%')))
            $dataV = New-Node 'Data' '' '' @((New-Node ('Free Space ' + $v.DeviceID) '' (Fmt ($freeV / 1GB) 'GB')))
            $dk.Add((New-Node ('Drive ' + $v.DeviceID) '' '' @($loadV, $dataV)))
        }
    }
    if ($dk.Count -gt 0) { $hw.Add((New-Node 'Penyimpanan' 'images_icon/hdd.png' '' $dk.ToArray())) }

    # --- GPU NVIDIA ---
    foreach ($g in @(Get-NvidiaGpus)) {
        $gk = New-Object System.Collections.Generic.List[object]
        if ($null -ne $g.Temp) { $gk.Add((New-Node 'Temperatures' '' '' @((New-Node 'GPU Core' '' (Fmt $g.Temp ($Deg + 'C')))))) }
        if ($null -ne $g.Load) { $gk.Add((New-Node 'Load' '' '' @((New-Node 'GPU Core' '' (Fmt $g.Load '%'))))) }
        $clk = New-Object System.Collections.Generic.List[object]
        if ($null -ne $g.ClockGpu) { $clk.Add((New-Node 'GPU Core' '' (Fmt $g.ClockGpu 'MHz'))) }
        if ($null -ne $g.ClockMem) { $clk.Add((New-Node 'GPU Memory' '' (Fmt $g.ClockMem 'MHz'))) }
        if ($clk.Count -gt 0) { $gk.Add((New-Node 'Clocks' '' '' $clk.ToArray())) }
        if ($null -ne $g.Power) { $gk.Add((New-Node 'Powers' '' '' @((New-Node 'GPU Power' '' (Fmt $g.Power 'W'))))) }
        if ($null -ne $g.Fan) { $gk.Add((New-Node 'Fans' '' '' @((New-Node 'GPU Fan' '' (Fmt $g.Fan '%'))))) }
        $dat = New-Object System.Collections.Generic.List[object]
        if ($null -ne $g.MemUsed) { $dat.Add((New-Node 'GPU Memory Used' '' (Fmt ($g.MemUsed / 1024) 'GB'))) }
        if ($null -ne $g.MemTotal) { $dat.Add((New-Node 'GPU Memory Total' '' (Fmt ($g.MemTotal / 1024) 'GB'))) }
        if ($dat.Count -gt 0) { $gk.Add((New-Node 'Data' '' '' $dat.ToArray())) }
        $hw.Add((New-Node $g.Name 'images_icon/nvidia.png' '' $gk.ToArray()))
    }

    $root = New-Node 'Sensor' '' '' @((New-Node $env:COMPUTERNAME 'images_icon/computer.png' '' $hw.ToArray()))
    return ($root | ConvertTo-Json -Depth 14 -Compress)
}

$script:Cache = $null
$script:CacheTime = [DateTime]::MinValue
function Get-Json {
    if ($script:Cache -and (([DateTime]::UtcNow - $script:CacheTime).TotalMilliseconds -lt 700)) { return $script:Cache }
    $script:Cache = Build-Tree
    $script:CacheTime = [DateTime]::UtcNow
    return $script:Cache
}

# --- info awal untuk pengguna ---
Write-Host ''
Write-Host 'Monitor Suhu & Sensor - Teknisi Komputer Pontianak' -ForegroundColor Cyan
Write-Host ('CPU          : ' + $CpuName)
$zoneCount = @(Get-ThermalZones).Count
if ($zoneCount -gt 0) { Write-Host ('Sensor suhu CPU: ' + $zoneCount + ' thermal zone terbaca (nilai perkiraan)') }
else { Write-Host 'Sensor suhu CPU: tidak tersedia di komputer ini (coba jalankan sebagai Administrator)' -ForegroundColor Yellow }
if ($Smi) { Write-Host 'GPU NVIDIA   : terdeteksi (nvidia-smi)' }
else { Write-Host 'GPU NVIDIA   : tidak terdeteksi (suhu GPU hanya didukung kartu NVIDIA)' -ForegroundColor Yellow }
Write-Host ''

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://localhost:$Port/")
try {
    $listener.Start()
}
catch {
    Write-Host ("Gagal membuka port $Port. Tutup jendela PowerShell lain atau program lain yang memakai port ini (mis. LibreHardwareMonitor), lalu coba lagi.") -ForegroundColor Red
    return
}

Write-Host 'Siap. Biarkan jendela ini tetap terbuka.' -ForegroundColor Green
Write-Host 'Kembali ke halaman Cek Suhu dan klik tombol Hubungkan.'
Write-Host 'Untuk berhenti: tekan Ctrl+C atau tutup jendela ini.'

try {
    while ($listener.IsListening) {
        $task = $listener.GetContextAsync()
        while (-not $task.AsyncWaitHandle.WaitOne(300)) { }
        $ctx = $task.Result
        $req = $ctx.Request
        $res = $ctx.Response
        try {
            $origin = $req.Headers['Origin']
            if ($origin) {
                if ($AllowedOrigins -contains $origin) {
                    $res.AddHeader('Access-Control-Allow-Origin', $origin)
                    $res.AddHeader('Vary', 'Origin')
                    $res.AddHeader('Access-Control-Allow-Private-Network', 'true')
                    $res.AddHeader('Access-Control-Allow-Methods', 'GET, OPTIONS')
                    $res.AddHeader('Access-Control-Allow-Headers', '*')
                }
                else {
                    $res.StatusCode = 403
                    $res.Close()
                    continue
                }
            }
            if ($req.HttpMethod -eq 'OPTIONS') {
                $res.StatusCode = 204
                $res.Close()
                continue
            }
            $bytes = [Text.Encoding]::UTF8.GetBytes((Get-Json))
            $res.ContentType = 'application/json; charset=utf-8'
            $res.AddHeader('Cache-Control', 'no-store')
            $res.ContentLength64 = $bytes.Length
            $res.OutputStream.Write($bytes, 0, $bytes.Length)
            $res.Close()
        }
        catch {
            try { $res.Abort() } catch { }
        }
    }
}
finally {
    $listener.Stop()
    $listener.Close()
}
