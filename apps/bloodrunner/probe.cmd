@echo off
setlocal
cd /d "%~dp0"
echo Bloodrunner - native CUDA correctness probe
echo No model weights are loaded.
"%~dp0bloodrunner.exe" cuda-probe
set "RESULT=%ERRORLEVEL%"
echo.
if "%RESULT%"=="0" (echo Probe passed.) else (echo Probe failed with exit code %RESULT%.)
pause
exit /b %RESULT%
