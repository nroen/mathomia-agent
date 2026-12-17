# ====================================================
#        Mathomia Agent - Windows Installer
# ====================================================

$INSTALL_DIR = "C:\Program Files\MathomiaAgent"
$CONFIG_URL  = "https://mathomia-worker.nrcignis.workers.dev"

# 1. Sjekk Administrator-rettigheter
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Error "[FEIL] Du MÅ kjøre dette skriptet som Administrator!"
    Exit 1
}

# 2. Opprett installasjonsmappen
if (-not (Test-Path $INSTALL_DIR)) {
    Write-Host "Oppretter mappe: $INSTALL_DIR" -ForegroundColor Cyan
    New-Item -ItemType Directory -Path $INSTALL_DIR -Force | Out-Null
}

# 3. Generer config.json
Write-Host "[1/3] Genererer config.json..." -ForegroundColor Cyan
$config = @{ endpoint_url = $CONFIG_URL } | ConvertTo-Json
Set-Content -Path (Join-Path $INSTALL_DIR "config.json") -Value $config -Force

# 4. Finn og kopier agent.ps1 relativt fra repoet (eller fallback til GitHub)
Write-Host "[2/3] Kopierer agent.ps1 til programfiler..." -ForegroundColor Cyan

$localAgent = $null

# Sjekk om skriptet faktisk kjører fra en fysisk fil på disken (ikke via iex i minnet)
if ($MyInvocation.MyCommand.Path -and (Test-Path $MyInvocation.MyCommand.Path)) {
    $scriptPath = Split-Path -Parent $MyInvocation.MyCommand.Path
    if ($scriptPath) {
        $localAgent = Join-Path $scriptPath "windows\agent.ps1"
    }
}

# Hvis vi fant en lokal fil, bruk den. Hvis ikke, kjør online fallback.
if ($localAgent -and (Test-Path $localAgent)) {
    Copy-Item -Path $localAgent -Destination (Join-Path $INSTALL_DIR "agent.ps1") -Force
} else {
    Write-Host "Kjører online installasjon, henter agent.ps1 fra Cloudflare..." -ForegroundColor Yellow
    try {
        Invoke-WebRequest -Uri "https://agent.mathomia.com/agent/windows" -OutFile (Join-Path $INSTALL_DIR "agent.ps1") -UseBasicParsing
    } catch {
        Invoke-WebRequest -Uri "https://raw.githubusercontent.com/nroen/mathomia-agent/main/windows/agent.ps1" -OutFile (Join-Path $INSTALL_DIR "agent.ps1") -UseBasicParsing
    }
}


# 5. Lag en kjører som henter nyeste agent.ps1 fra Cloudflare ved hver kjøring
Write-Host "[2/3] Lager auto-oppdaterende kjører (run.ps1)..." -ForegroundColor Cyan
$runnerPath = Join-Path $INSTALL_DIR "run.ps1"
$runnerScript = @'
# Mathomia agent runner: laster ned nyeste agent.ps1 fra Cloudflare og kjører den.
$agentUrl  = "https://agent.mathomia.com/agent/windows"
$fallbackUrl = "https://raw.githubusercontent.com/nroen/mathomia-agent/main/windows/agent.ps1"
$agentPath = Join-Path $PSScriptRoot "agent.ps1"
$tmpPath   = "$agentPath.new"

try {
    try {
        Invoke-WebRequest -Uri $agentUrl -OutFile $tmpPath -UseBasicParsing -TimeoutSec 30
    } catch {
        Invoke-WebRequest -Uri $fallbackUrl -OutFile $tmpPath -UseBasicParsing -TimeoutSec 30
    }
    $content = Get-Content -Raw -Path $tmpPath
    if ($content -match "hardware_json" -and $content -match "ENDPOINT_URL") {
        Move-Item -Path $tmpPath -Destination $agentPath -Force
    } else {
        Remove-Item $tmpPath -Force -ErrorAction SilentlyContinue
    }
} catch {
    Remove-Item $tmpPath -Force -ErrorAction SilentlyContinue
}

& $agentPath
'@
Set-Content -Path $runnerPath -Value $runnerScript -Force

# 6. Opprett Windows Scheduled Task
Write-Host "[3/3] Oppretter planlagt oppgave..." -ForegroundColor Cyan
& schtasks.exe /delete /tn "MathomiaAgent" /f 2>$null

$taskCommand = "powershell.exe -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$runnerPath`""
$taskArgs = @("/create", "/tn", "MathomiaAgent", "/tr", $taskCommand, "/sc", "hourly", "/mo", "1", "/ru", "SYSTEM", "/f")
& schtasks.exe $taskArgs

if ($LASTEXITCODE -eq 0) {
    & schtasks.exe /run /tn "MathomiaAgent"
    Write-Host "====================================================" -ForegroundColor Green
    Write-Host "[SUKSESS] Mathomia Agent er installert og kjører!" -ForegroundColor Green
    Write-Host "====================================================" -ForegroundColor Green
} else {
    Write-Error "Kunne ikke opprette Scheduled Task."
}