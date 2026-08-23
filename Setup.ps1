<#
.SYNOPSIS
    One-time setup for DECboid. PowerShell counterpart to Setup.bat, for
    installs where a .bat can't be shipped -- Steam Workshop rejects uploads
    containing *.exe/*.dll/*.bat/*.zip (etc.) outright, so a Workshop install
    of this mod never has Setup.bat, DECboid-LaunchWrapper.bat, or the
    bridge binary sitting in it already. This script and
    DECboid-LaunchWrapper.ps1 are the parts of the toolchain that CAN ship
    there; the bridge itself still has to come from the GitHub release.

.DESCRIPTION
    1. Downloads the prebuilt DECtalk bridge and generates the sound slot
       WAVs, if either is missing (delegates to Bootstrap-DECboid.ps1 --
       safe to re-run every time, it checks the actual files on disk itself
       and skips what's done).
    2. Builds the Steam Launch Options line for this install, copies it to
       the clipboard, and prints it so you can paste it into Project
       Zomboid's Properties -> Launch Options.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File Setup.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"

$ModRoot   = $PSScriptRoot
$BridgeExe = Join-Path $ModRoot "PZTTS\bridge\build\PZDECtalkBridge.exe"

Write-Host "[DECboid] Checking setup..."
& (Join-Path $ModRoot "PZTTS\Bootstrap-DECboid.ps1")

if (-not (Test-Path $BridgeExe)) {
    Write-Host ""
    Write-Host "[DECboid] Bridge still missing after setup -- see the warning above."
    Write-Host "[DECboid] You can grab DECboid-Bridge.zip yourself from:"
    Write-Host "  https://github.com/DevelopmentStatus/DECboid/releases/latest"
    Write-Host "[DECboid] and extract it into PZTTS\bridge\build\"
}

$WrapperPs1 = Join-Path $ModRoot "PZTTS\DECboid-LaunchWrapper.ps1"
$LaunchLine = "powershell -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$WrapperPs1`" %command%"

Write-Host ""
Write-Host "[DECboid] Paste this into Steam Launch Options for Project Zomboid"
Write-Host "[DECboid] (right-click Project Zomboid in your Library -> Properties -> Launch Options):"
Write-Host ""
Write-Host "  $LaunchLine"
Write-Host ""

try {
    Set-Clipboard -Value $LaunchLine
    Write-Host "[DECboid] Copied to clipboard -- just paste it in."
} catch {
    Write-Host "[DECboid] Could not copy to clipboard automatically -- copy the line above by hand."
}

Write-Host ""
Read-Host "Press Enter to close"
