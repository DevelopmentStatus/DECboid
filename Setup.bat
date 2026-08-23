@echo off
REM One-time setup for DECboid. Run this after installing the mod (via
REM Workshop subscribe or manual clone), before touching Steam settings.
REM
REM   1. Downloads the prebuilt DECtalk bridge and generates the sound
REM      slot WAVs, if either is missing (delegates to
REM      PZTTS\Bootstrap-DECboid.ps1 -- safe to re-run every time, it
REM      checks the actual WAV files on disk itself and skips what's done).
REM   2. Builds the Steam Launch Options line for this install, copies it
REM      to the clipboard, and prints it so you can paste it into
REM      Project Zomboid's Properties -> Launch Options.
REM
REM Re-running this later (e.g. after moving the mod folder) just refreshes
REM the clipboard with the right line for wherever it lives now. Bootstrap
REM does the real up-to-date check (DECboid_sounds.txt is checked into git
REM and always exists, so testing for it here would never catch a folder
REM that's missing its generated WAVs) so this script doesn't try to guess.

setlocal enabledelayedexpansion

set "MOD_ROOT=%~dp0"
if "%MOD_ROOT:~-1%"=="\" set "MOD_ROOT=%MOD_ROOT:~0,-1%"

set "BRIDGE_EXE=%MOD_ROOT%\PZTTS\bridge\build\PZDECtalkBridge.exe"

echo [DECboid] Checking setup...
powershell -ExecutionPolicy Bypass -File "%MOD_ROOT%\PZTTS\Bootstrap-DECboid.ps1"

if not exist "%BRIDGE_EXE%" (
    echo.
    echo [DECboid] Bridge still missing after setup -- see the warning above.
    echo [DECboid] You can grab DECboid-Bridge.zip yourself from:
    echo   https://github.com/DevelopmentStatus/DECboid/releases/latest
    echo [DECboid] and extract it into PZTTS\bridge\build\
)

set LAUNCH_LINE="%MOD_ROOT%\PZTTS\DECboid-LaunchWrapper.bat" %%command%%

echo.
echo [DECboid] Paste this into Steam Launch Options for Project Zomboid
echo [DECboid] (right-click Project Zomboid in your Library -^> Properties -^> Launch Options):
echo.
echo   %LAUNCH_LINE%
echo.

REM clip.exe ships with every Windows install since Vista.
echo %LAUNCH_LINE% | clip
if "%ERRORLEVEL%"=="0" (
    echo [DECboid] Copied to clipboard -- just paste it in.
) else (
    echo [DECboid] Could not copy to clipboard automatically -- copy the line above by hand.
)

echo.
pause
endlocal
