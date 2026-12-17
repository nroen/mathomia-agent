
# --- Konfigurasjon ---
$AGENT_VERSION = "1.1.0"
# Content hash of this script = reliable stamp for which script reported the data
# (avoids manual version bumps when the self-updating runner pulls a new copy).
$COMMIT_HASH   = if ($PSCommandPath -and (Test-Path $PSCommandPath)) { (Get-FileHash -Algorithm SHA256 -Path $PSCommandPath).Hash.Substring(0, 7).ToLower() } else { "unknown" }
$ENDPOINT_URL  = "https://mathomia-worker.nrcignis.workers.dev" # Direkte her

# --- 1. Grunndata ---
$computerName = $env:COMPUTERNAME
$uuid = (Get-CimInstance -ClassName Win32_ComputerSystemProduct).UUID

# Hent detaljert OS-info
$osInfo = Get-CimInstance -ClassName Win32_OperatingSystem
$osName = $osInfo.Caption # F.eks. "Microsoft Windows 11 Pro"
$osVersion = $osInfo.Version # F.eks. "10.0.22631"
$osBuild = $osInfo.BuildNumber

# Kombiner til en pen og detaljert streng
$osDetail = "$osName (Build $osBuild)"
$osType = "windows"  # Denne brukes til ikon-mapping i databasen/frontend

# --- 2. Maskinvare (for hardware_json) ---
$baseboard = Get-CimInstance -ClassName Win32_BaseBoard | Select-Object -First 1
$motherboard = @{
    vendor        = $baseboard.Manufacturer.Trim()
    model         = $baseboard.Product.Trim()
    hardware_uuid = $uuid
    serial_number = $baseboard.SerialNumber.Trim()
}

$cpuInfo = Get-CimInstance -ClassName Win32_Processor | Select-Object -First 1
$cpuName = $cpuInfo.Name.Trim()
$processors = @(@{
    model  = $cpuName
    vendor = $cpuInfo.Manufacturer.Trim()
    cores  = $cpuInfo.NumberOfCores
})

# Memory (Brikke-detaljer og total_ram_bytes)
$ramBytes = 0
$memoryChips = @(Get-CimInstance -ClassName Win32_PhysicalMemory | ForEach-Object {
    $chipBytes = [int64]$_.Capacity
    $ramBytes += $chipBytes
    
    # Map minnetype til lesbar tekst
    $memType = "DDR4"
    if ($_.MemoryType -eq 26 -or $_.Speed -gt 4000) { $memType = "DDR5" }
    elseif ($_.MemoryType -eq 24) { $memType = "DDR3" }

    # Win32_PhysicalMemory.FormFactor: 8 = DIMM (full-size), 12 = SODIMM
    $formFactor = switch ([int]$_.FormFactor) {
        8  { "DIMM" }
        12 { "SO-DIMM" }
        default { $null }
    }

    @{
        model         = $_.PartNumber.Trim()
        vendor        = $_.Manufacturer.Trim()
        type          = $memType
        form_factor   = $formFactor
        speed         = "$($_.Speed) MHz"
        size          = $chipBytes  # <--- NÅ: Rå bytes som rent tall (Int64)
        serial_number = $_.SerialNumber.Trim()
        part_number   = $_.PartNumber.Trim()
    }
})

$physicalDisks = @{}
try {
    Get-PhysicalDisk -ErrorAction SilentlyContinue | ForEach-Object {
        $physicalDisks[[int]$_.DeviceId] = $_
    }
} catch { }

$disks = @(Get-CimInstance -ClassName Win32_DiskDrive | ForEach-Object {
    $index = if ($_.DeviceID -match 'PHYSICALDRIVE(\d+)') { [int]$Matches[1] } else { $null }
    $pd = if ($index -ne $null) { $physicalDisks[$index] } else { $null }
    $busType = if ($pd) { [string]$pd.BusType } else { $null }
    $mediaType = if ($pd) { [string]$pd.MediaType } else { $null }

    # Prefer bus/media type from Get-PhysicalDisk (NVMe / SSD / HDD), fall back to interface.
    $diskType = $null
    if ($busType -eq "NVMe") { $diskType = "NVMe" }
    elseif ($mediaType -eq "SSD") { $diskType = "SSD" }
    elseif ($mediaType -eq "HDD") { $diskType = "HDD" }
    elseif ($_.InterfaceType -eq "USB") { $diskType = "USB" }

    @{ device_id = $_.DeviceID; model = $_.Model.Trim(); size_bytes = $_.Size; vendor = $_.Manufacturer; type = $diskType; bus_type = $busType; media_type = $mediaType }
})

$graphics = @(Get-CimInstance -ClassName Win32_VideoController | ForEach-Object {
    @{ model = $_.Name.Trim(); vendor = $_.AdapterCompatibility.Trim() }
})

$hardwareJson = @{
    motherboard = $motherboard; processors = $processors; memory = $memoryChips; disks = $disks; graphics = $graphics; os_detail = $osName
}

# --- 3. Payload (INGEN TIMESTAMP) ---

$payload = [ordered]@{
    agent_version   = $AGENT_VERSION
    commit_hash     = $COMMIT_HASH
    server_name     = $computerName
    hardware_uuid   = $uuid
    cpu_model       = $cpuName
    total_ram_bytes = $ramBytes
    os_type         = $osType        # <-- NY
    os_version      = $osDetail      # <-- NY (erstatter os_detail i hardware_json hvis du vil ha det på toppnivå)
    hardware_json   = $hardwareJson
} | ConvertTo-Json -Depth 5 -Compress



# --- 4. Send ---
$headers = @{ "Content-Type" = "application/json" }
try {
    # NÅ KORRIGERT: -SkipHttpErrorCheck er fjernet, og feil håndteres i catch-blokken
    $response = Invoke-RestMethod -Uri $ENDPOINT_URL -Method Post -Body $payload -Headers $headers -TimeoutSec 15
    if ($response.error) { Write-Error "Serverfeil: $($response.error)"; Exit 1 }
    Write-Host "Suksess! Data sendt for $computerName." -ForegroundColor Green
} catch {
    Write-Error "Nettverksfeil: $_"
    Exit 1
}