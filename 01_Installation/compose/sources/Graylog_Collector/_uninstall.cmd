@echo off
::
:: Graylog Collector - evaluation package uninstaller
::
:: Removes Graylog Collector including its enrollment state and certificates in
:: "%ProgramData%\Graylog\Collector" (MSI property REMOVE_DATA=1), so a later
:: _install.cmd enrolls the system again. Graylog Sidecar is not touched.
:: Remove the collector from Graylog as well: System > Collectors.
::
:: Usage: right-click > "Run as administrator", or from an elevated prompt:
::        _uninstall.cmd [/quiet]
::
setlocal EnableExtensions

set "WORKDIR=%~dp0"
set "COLLECTOR_FOLDER=%ProgramFiles%\Graylog\Collector"
set "COLLECTOR_DATA=%ProgramData%\Graylog\Collector"
set "QUIET="
if /i "%~1"=="/quiet" set "QUIET=1"
set "RC=0"

net session >nul 2>&1
if errorlevel 1 (
    echo [ERROR] - PLEASE RUN THIS SCRIPT AS ADMINISTRATOR
    set "RC=1" & goto :end
)

set "COLLECTOR_MSI="
for %%F in ("%WORKDIR%graylog-collector-*.msi") do set "COLLECTOR_MSI=%%~fF"
if not defined COLLECTOR_MSI (
    echo [ERROR] - NO GRAYLOG COLLECTOR MSI FOUND IN %WORKDIR%
    echo [ERROR] - REMOVE "Graylog Collector" UNDER Settings ^> Apps INSTEAD
    set "RC=1" & goto :end
)

echo [INFO] - UNINSTALL GRAYLOG COLLECTOR
msiexec.exe /x "%COLLECTOR_MSI%" /qn /norestart REMOVE_DATA=1
if errorlevel 3011 goto :msi_failed
if errorlevel 3010 (
    echo [WARN] - A REBOOT IS REQUIRED TO COMPLETE THE REMOVAL
    goto :msi_done
)
if errorlevel 1 goto :msi_failed
goto :msi_done
:msi_failed
:: 1605 = this product is not installed (another version, or already removed)
echo [WARN] - MSI UNINSTALL REPORTED AN ERROR - IF ANOTHER VERSION IS INSTALLED, REMOVE IT UNDER Settings ^> Apps
set "RC=1"
:msi_done

if exist "%COLLECTOR_FOLDER%" rmdir /s /q "%COLLECTOR_FOLDER%" >nul 2>&1
if exist "%COLLECTOR_DATA%"   rmdir /s /q "%COLLECTOR_DATA%" >nul 2>&1
:: Remove the vendor folders only if nothing else (e.g. Graylog Sidecar) is left in them
rmdir "%ProgramFiles%\Graylog" >nul 2>&1
rmdir "%ProgramData%\Graylog" >nul 2>&1

:end
if "%RC%"=="0" (echo [INFO] - SUCCESSFULLY DONE) else (echo [WARN] - DONE WITH WARNINGS)
if not defined QUIET (
    echo [INFO] - PRESS ANY KEY TO QUIT
    pause >nul
)
endlocal & exit /b %RC%
