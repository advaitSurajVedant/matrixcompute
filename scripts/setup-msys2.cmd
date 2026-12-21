@echo off
setlocal
if not defined MSYS2_ROOT set "MSYS2_ROOT=C:\msys64"
if not exist "%MSYS2_ROOT%\usr\bin\bash.exe" (
    echo MSYS2 was not found. Set MSYS2_ROOT to the installation directory.
    exit /b 2
)
set "MSYSTEM=MINGW64"
echo Installing Icarus Verilog and Yosys with MSYS2. Review the pacman transaction before confirming.
"%MSYS2_ROOT%\usr\bin\bash.exe" -lc "pacman -S --needed mingw-w64-x86_64-iverilog mingw-w64-x86_64-yosys"
if errorlevel 1 exit /b 1
pushd "%~dp0.."
set "PATH=%MSYS2_ROOT%\mingw64\bin;%PATH%"
python run.py doctor
if errorlevel 1 exit /b 1
python run.py test
set "rc=%errorlevel%"
popd
exit /b %rc%
