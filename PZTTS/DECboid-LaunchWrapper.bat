@echo off
REM Steam Launch Options wrapper for DECboid.
REM
REM Set as a Steam Launch Option (right-click Project Zomboid in your Steam
REM Library -> Properties -> Launch Options):
REM
REM     "<path to this file>\DECboid-LaunchWrapper.bat" %command%
REM
REM Steam substitutes %command% with its own real launch invocation, so this
REM wrapper starts the DECtalk bridge, lets Steam launch the actual game and
REM wait for it, then stops the bridge it started. Steam still owns launching
REM the game itself -- overlay, achievements, and Steam's own launch options
REM (e.g. -debug) all keep working normally.

setlocal enabledelayedexpansion

set "BRIDGE_DIR=%~dp0bridge\build"
set "BRIDGE_EXE=%BRIDGE_DIR%\PZDECtalkBridge.exe"
for %%I in ("%~dp0..") do set "MOD_ROOT=%%~fI"

REM First run (or a fresh Workshop install, which ships no .exe/.dll at all):
REM fetch the prebuilt bridge and generate the sound slots automatically.
REM Cheap no-op once both already exist.
powershell -ExecutionPolicy Bypass -File "%~dp0Bootstrap-DECboid.ps1"

if not exist "%BRIDGE_EXE%" (
    echo [DECboid] Bridge exe not found: %BRIDGE_EXE%
    echo [DECboid] Launching the game without TTS support.
    %*
    goto :eof
)

REM Always restart the bridge rather than reusing whatever is already
REM running -- a stale instance may be watching a different DECboid install
REM (e.g. a local dev clone) than the one this launch is actually using,
REM which silently drops every request (see bridge.c buildPaths()).
tasklist /FI "IMAGENAME eq PZDECtalkBridge.exe" 2>NUL | find /I "PZDECtalkBridge.exe" >NUL
if "%ERRORLEVEL%"=="0" (
    echo [DECboid] Stopping existing bridge instance...
    taskkill /IM PZDECtalkBridge.exe /F >NUL 2>&1
)
echo [DECboid] Starting DECtalk bridge...
start /B "" /D "%BRIDGE_DIR%" "%BRIDGE_EXE%" "%MOD_ROOT%"
set "STARTED_BRIDGE=1"

REM Run the real game invocation Steam substituted in place of %command%.
%*

if "%STARTED_BRIDGE%"=="1" (
    echo [DECboid] Game closed, stopping bridge...
    taskkill /IM PZDECtalkBridge.exe /F >NUL 2>&1
) else (
    echo [DECboid] Game closed. Bridge was already running before this launch, leaving it up.
)

endlocal
