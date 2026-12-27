@echo off
rem Genera dist\ssdtector-pendrive.exe. Requiere: python -m pip install ziglang
setlocal
cd /d "%~dp0"
if not defined PYTHON set "PYTHON=python"
if not exist dist mkdir dist
"%PYTHON%" -m ziglang cc -target x86_64-windows-gnu -municode -O2 -s -Wall -Wextra -o dist\ssdtector.exe src\detector\ssdtector.c -lsetupapi -lcfgmgr32 -lshell32 -ladvapi32 || exit /b 1
del /q dist\ssdtector.pdb 2>nul
"%SystemRoot%\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /utf8output /target:winexe /platform:x64 /optimize+ /codepage:65001 ^
 /win32manifest:src\app\app.manifest /out:dist\ssdtector-pendrive.exe ^
 /r:System.Web.Extensions.dll /r:System.Windows.Forms.dll /r:System.Drawing.dll ^
 /res:dist\ssdtector.exe,ssdtector.exe /res:src\motor\ssdtector.ps1,ssdtector.ps1 /res:src\motor\ssdtector.cmd,ssdtector.cmd ^
 /res:tools\wimlib-imagex.exe,tools/wimlib-imagex.exe /res:tools\libwim-15.dll,tools/libwim-15.dll ^
 /res:tools\COPYING.GPLv3.txt,tools/COPYING.GPLv3.txt /res:tools\COPYING.LGPLv3.txt,tools/COPYING.LGPLv3.txt ^
 src\app\Program.cs src\app\Iso.cs || exit /b 1
echo Listo: dist\ssdtector-pendrive.exe
