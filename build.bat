@echo off
setlocal EnableExtensions
cd /d "%~dp0"

set "RSVARS=C:\Program Files (x86)\Embarcadero\Studio\37.0\bin\rsvars.bat"
if not exist "%RSVARS%" (
    echo [ERRO] rsvars.bat nao encontrado em: %RSVARS%
    exit /b 1
)

call "%RSVARS%"

echo [1/2] Compilando recurso AppResource.res...
brcc32.exe -foAppResource.res AppResource.rc
if errorlevel 1 (
    echo [ERRO] Falha ao compilar AppResource.res.
    exit /b 1
)

if not exist "dist" mkdir "dist"
if not exist "build\dcu\Win32\Release" mkdir "build\dcu\Win32\Release"

echo [2/2] Tentando compilar AutoBackup_32bits.exe ^(Win32 Release^)...
echo OBS: Nenhum executavel existente sera apagado antes da compilacao ter sucesso.
dcc32.exe -B -Q -DRELEASE -$D- -$L- -$Y- -E.\dist\Win32 -N.\build\dcu\Win32\Release -U"%BDSLIB%\Win32\Release" SyndPontoUtils.dpr
if errorlevel 1 (
    echo.
    echo [AVISO] A compilacao via linha de comando nao concluiu.
    echo Se voce usa Delphi 13 Community Edition, compile pela IDE:
    echo   1. Abra SyndPontoUtils.dproj no Delphi 13.
    echo   2. Selecione Target Windows 32-bit / Config Release.
    echo   3. Pressione Shift+F9 para Build.
    echo   O executavel sera gerado em .\dist\AutoBackup_32bits.exe
    exit /b 2
)

copy /Y ".\dist\Win32\SyndPontoUtils.exe" ".\dist\AutoBackup_32bits.exe" >nul
echo [OK] Build concluido: .\dist\AutoBackup_32bits.exe
exit /b 0
