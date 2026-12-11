@echo off
::
:: Graylog Sidecar - evaluation package uninstaller
::
:: Removes Graylog Sidecar and, if it was installed from this folder, NXLog CE.
:: Only the Sidecar folder is deleted: Graylog Collector lives next to it in
:: "%ProgramFiles%\Graylog" and is not touched.
::
:: Usage: right-click > "Run as administrator", or from an elevated prompt:
::        _uninstall.cmd [/quiet]
::
setlocal EnableExtensions

set "WORKDIR=%~dp0"
set "SIDECAR_FOLDER=%ProgramFiles%\Graylog\sidecar"
set "SIDECAR_SERVICE=graylog-sidecar"
set "QUIET="
if /i "%~1"=="/quiet" set "QUIET=1"
set "RC=0"

net session >nul 2>&1
if errorlevel 1 (
    echo [ERROR] - PLEASE RUN THIS SCRIPT AS ADMINISTRATOR
    set "RC=1" & goto :end
)

set "SIDECAR_MSI="
for %%F in ("%WORKDIR%graylog-sidecar-*.msi") do set "SIDECAR_MSI=%%~fF"
set "NXLOG_MSI="
for %%F in ("%WORKDIR%nxlog-ce*.msi") do set "NXLOG_MSI=%%~fF"

echo [INFO] - STOP GRAYLOG SIDECAR SERVICE
net stop %SIDECAR_SERVICE% >nul 2>&1

echo [INFO] - UNINSTALL GRAYLOG SIDECAR
if defined SIDECAR_MSI (
    msiexec.exe /x "%SIDECAR_MSI%" /qn /norestart
    if errorlevel 1 if not errorlevel 3010 echo [WARN] - MSI UNINSTALL REPORTED AN ERROR, CLEANING UP MANUALLY
) else (
    echo [WARN] - NO GRAYLOG SIDECAR MSI FOUND IN %WORKDIR%, REMOVING THE SERVICE ONLY
)
:: Leftovers of a broken or non-MSI installation
sc.exe query %SIDECAR_SERVICE% >nul 2>&1
if not errorlevel 1 (
    if exist "%SIDECAR_FOLDER%\graylog-sidecar.exe" "%SIDECAR_FOLDER%\graylog-sidecar.exe" -service uninstall >nul 2>&1
    sc.exe delete %SIDECAR_SERVICE% >nul 2>&1
)

if defined NXLOG_MSI (
    echo [INFO] - UNINSTALL NXLOG CE
    net stop nxlog >nul 2>&1
    msiexec.exe /x "%NXLOG_MSI%" /qn /norestart
    if exist "%ProgramFiles%\nxlog" rmdir /s /q "%ProgramFiles%\nxlog"
)

echo [INFO] - CLEAN UP SIDECAR FOLDER
if exist "%SIDECAR_FOLDER%" rmdir /s /q "%SIDECAR_FOLDER%"
if exist "%SIDECAR_FOLDER%" (
    echo [WARN] - COULD NOT REMOVE "%SIDECAR_FOLDER%" COMPLETELY, PLEASE DELETE IT MANUALLY
    set "RC=1"
)
:: Remove the vendor folder only if nothing else (e.g. Graylog Collector) is left in it
rmdir "%ProgramFiles%\Graylog" >nul 2>&1

:end
if "%RC%"=="0" (echo [INFO] - SUCCESSFULLY DONE) else (echo [WARN] - DONE WITH WARNINGS)
if not defined QUIET (
    echo [INFO] - PRESS ANY KEY TO QUIT
    pause >nul
)
endlocal & exit /b %RC%
