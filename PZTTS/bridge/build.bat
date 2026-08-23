@echo off
call "C:\Program Files\Microsoft Visual Studio\2022\Community\VC\Auxiliary\Build\vcvars64.bat"
cd /d "%~dp0"
if not exist build mkdir build
cl.exe /nologo src\bridge.c ^
  /I"..\dectalk\src\dapi\src\api" /I"..\dectalk\src\dapi\src\osf" ^
  /Fo:build\ ^
  /link /LIBPATH:"..\dectalk\src\dapi\build\dectalk\x64\Release - ENGLISH_US" DECtalk.lib ^
  /OUT:build\PZDECtalkBridge.exe
