# Starts the DECtalk bridge, launches Project Zomboid and waits for it to
# close, then stops the bridge. Run this instead of launching the game
# directly (e.g. via a desktop shortcut) to avoid starting/stopping the
# bridge by hand every session.

$ErrorActionPreference = "Stop"

$BridgeDir = Join-Path $PSScriptRoot "bridge\build"
$BridgeExe = Join-Path $BridgeDir "PZDECtalkBridge.exe"

function Find-ZomboidExe {
    # Ask Steam (via the registry) where it's installed, then check every
    # library folder Steam knows about for ProjectZomboid.
    $steamPath = $null
    foreach ($key in @("HKCU:\Software\Valve\Steam", "HKLM:\SOFTWARE\WOW6432Node\Valve\Steam", "HKLM:\SOFTWARE\Valve\Steam")) {
        $prop = Get-ItemProperty -Path $key -Name "SteamPath" -ErrorAction SilentlyContinue
        if ($prop) { $steamPath = $prop.SteamPath; break }
        $prop = Get-ItemProperty -Path $key -Name "InstallPath" -ErrorAction SilentlyContinue
        if ($prop) { $steamPath = $prop.InstallPath; break }
    }

    $libraryRoots = @()
    if ($steamPath) {
        $libraryRoots += $steamPath
        $vdf = Join-Path $steamPath "steamapps\libraryfolders.vdf"
        if (Test-Path $vdf) {
            $matches = Select-String -Path $vdf -Pattern '"path"\s*"([^"]+)"' -AllMatches
            foreach ($m in $matches.Matches) {
                $libraryRoots += ($m.Groups[1].Value -replace '\\\\', '\')
            }
        }
    }

    foreach ($root in $libraryRoots | Select-Object -Unique) {
        $candidate = Join-Path $root "steamapps\common\ProjectZomboid\ProjectZomboid64.exe"
        if (Test-Path $candidate) { return $candidate }
    }
    return $null
}

$GameExe = Find-ZomboidExe
if (-not $GameExe) { throw "Could not find ProjectZomboid64.exe in any Steam library." }

& (Join-Path $PSScriptRoot "Bootstrap-DECboid.ps1")
if (-not (Test-Path $BridgeExe)) { throw "Bridge exe not found: $BridgeExe" }

# Don't start a second bridge if one's already running.
$existing = Get-Process -Name "PZDECtalkBridge" -ErrorAction SilentlyContinue
if ($existing) {
    Write-Host "Bridge already running (PID $($existing.Id)), reusing it."
    $bridgeProc = $existing
    $startedBridge = $false
} else {
    Write-Host "Starting DECtalk bridge..."
    $bridgeProc = Start-Process -FilePath $BridgeExe -WorkingDirectory $BridgeDir `
        -RedirectStandardOutput (Join-Path $BridgeDir "bridge.log") `
        -RedirectStandardError  (Join-Path $BridgeDir "bridge.err") `
        -WindowStyle Hidden -PassThru
    $startedBridge = $true
}

Write-Host "Launching Project Zomboid..."
Start-Process -FilePath $GameExe -WorkingDirectory (Split-Path $GameExe) -Wait

if ($startedBridge) {
    Write-Host "Game closed, stopping bridge (PID $($bridgeProc.Id))..."
    Stop-Process -Id $bridgeProc.Id -Force -ErrorAction SilentlyContinue
} else {
    Write-Host "Game closed. Bridge was already running before this script started it, leaving it up."
}
