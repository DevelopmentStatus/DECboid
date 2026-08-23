<#
.SYNOPSIS
    First-run setup for DECboid: fetches the prebuilt bridge and generates the
    sound slots, if either is missing. Safe to call on every launch -- it's a
    no-op once both are in place.

.DESCRIPTION
    A fresh clone (or a Workshop install, which can't ship .exe/.dll at all)
    has no bridge binary and no sound slot WAVs, and the mod won't do anything
    useful until both exist. This used to be two manual README steps; the
    launchers now call this first so "install and press play" is enough.

    Bridge: downloads DECboid-Bridge.zip from the latest GitHub release and
    extracts it into bridge\build, unless PZDECtalkBridge.exe is already there.

    Sound slots: delegates to tools\Generate-Slots.ps1, which already skips
    existing files, so calling it every launch is cheap and non-destructive.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"

$ModRoot   = Split-Path $PSScriptRoot -Parent
$BridgeDir = Join-Path $PSScriptRoot "bridge\build"
$BridgeExe = Join-Path $BridgeDir "PZDECtalkBridge.exe"
$ReleaseApi = "https://api.github.com/repos/DevelopmentStatus/DECboid/releases/latest"

function Install-Bridge {
    Write-Host "[DECboid] Bridge not found, downloading prebuilt release..."
    New-Item -ItemType Directory -Path $BridgeDir -Force | Out-Null

    $headers = @{ "User-Agent" = "DECboid-Bootstrap" }
    $release = Invoke-RestMethod -Uri $ReleaseApi -Headers $headers
    $asset = $release.assets | Where-Object { $_.name -eq "DECboid-Bridge.zip" } | Select-Object -First 1
    if (-not $asset) { throw "Could not find DECboid-Bridge.zip in the latest release ($ReleaseApi)." }

    $zipPath = Join-Path $env:TEMP "DECboid-Bridge.zip"
    Write-Host "[DECboid] Downloading $($asset.browser_download_url)..."
    Invoke-WebRequest -Uri $asset.browser_download_url -Headers $headers -OutFile $zipPath

    Write-Host "[DECboid] Extracting to $BridgeDir..."
    Expand-Archive -Path $zipPath -DestinationPath $BridgeDir -Force
    Remove-Item $zipPath -Force -ErrorAction SilentlyContinue

    if (-not (Test-Path $BridgeExe)) {
        throw "Extracted the release but still don't see $BridgeExe -- check the zip layout."
    }
    Write-Host "[DECboid] Bridge installed."
}

if (-not (Test-Path $BridgeExe)) {
    try {
        Install-Bridge
    } catch {
        Write-Warning "[DECboid] Automatic bridge download failed: $_"
        Write-Warning "[DECboid] Grab DECboid-Bridge.zip yourself from the latest release and extract it into $BridgeDir, or build it from source (see README)."
    }
} else {
    Write-Verbose "[DECboid] Bridge already installed."
}

$SlotsScript = Join-Path $ModRoot "42\media\scripts\DECboid_sounds.txt"
if (-not (Test-Path $SlotsScript)) {
    Write-Host "[DECboid] Sound slots not found, generating..."
}
& (Join-Path $ModRoot "tools\Generate-Slots.ps1")
