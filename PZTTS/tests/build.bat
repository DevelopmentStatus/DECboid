@echo off
call "C:\Program Files\Microsoft Visual Studio\2022\Community\VC\Auxiliary\Build\vcvars64.bat"
cd /d "%~dp0"
cl.exe /nologo tts_test.c /I"..\dectalk\src\dapi\src\api" /I"..\dectalk\src\dapi\src\osf" /link /LIBPATH:"..\dectalk\src\dapi\build\dectalk\x64\Release - ENGLISH_US" DECtalk.lib /OUT:tts_test.exe
