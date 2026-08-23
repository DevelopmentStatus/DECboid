# Steam Launch Options wrapper for DECboid.
#
# Set as a Steam Launch Option (right-click Project Zomboid in your Steam
# Library -> Properties -> Launch Options):
#
#     powershell -WindowStyle Hidden -ExecutionPolicy Bypass -File "<path to this file>" %command%
#
# `-WindowStyle Hidden` suppresses this wrapper's own PowerShell console
# (batch/cmd can only minimize, not hide). The bridge still opens its own
# visible console, same as before, so you can see it running/watching for
# requests -- it's just this wrapper's window that disappears. Steam
# substitutes %command% with its own real launch invocation; that's what
# $args holds here.

$ErrorActionPreference = "Stop"

$BridgeDir = Join-Path $PSScriptRoot "bridge\build"
$BridgeExe = Join-Path $BridgeDir "PZDECtalkBridge.exe"
$ModRoot = Split-Path $PSScriptRoot -Parent

if ($args.Count -eq 0) {
    throw "No game command received. Launch Options should end with %command%."
}

$GameExe = $args[0]
$GameArgs = @()
if ($args.Count -gt 1) { $GameArgs = $args[1..($args.Count - 1)] }

$startedBridge = $false

if (Test-Path $BridgeExe) {
    # Always restart rather than reuse whatever's already running -- a stale
    # instance may be watching a different DECboid install (e.g. a local dev
    # clone) than the one this launch is actually using, which silently
    # drops every request (see bridge.c buildPaths()).
    $existing = Get-Process -Name "PZDECtalkBridge" -ErrorAction SilentlyContinue
    if ($existing) {
        Stop-Process -Name "PZDECtalkBridge" -Force -ErrorAction SilentlyContinue
    }
    Start-Process -FilePath $BridgeExe -WorkingDirectory $BridgeDir -ArgumentList $ModRoot
    $startedBridge = $true
}

# Run the real game invocation Steam substituted in place of %command%,
# and wait for it the same way Steam would.
if ($GameArgs.Count -gt 0) {
    Start-Process -FilePath $GameExe -WorkingDirectory (Split-Path $GameExe) -ArgumentList $GameArgs -Wait
} else {
    Start-Process -FilePath $GameExe -WorkingDirectory (Split-Path $GameExe) -Wait
}

if ($startedBridge) {
    Stop-Process -Name "PZDECtalkBridge" -Force -ErrorAction SilentlyContinue
}
