@echo off
::
:: Graylog Sidecar - evaluation package installer
::
:: Installs Graylog Sidecar with the sidecar.yml prepared by the Graylog installer,
:: replaces the bundled Beats OSS binaries by Beats standalone and optionally
:: installs NXLog CE (place its MSI into this folder).
::
:: Usage: right-click > "Run as administrator", or from an elevated prompt:
::        _install.cmd [/quiet]      /quiet: no pause, no notepad at the end
::
setlocal EnableExtensions

set "WORKDIR=%~dp0"
set "SIDECAR_FOLDER=%ProgramFiles%\Graylog\sidecar"
set "SIDECAR_YML=sidecar.yml"
set "SIDECAR_SERVICE=graylog-sidecar"
set "QUIET="
if /i "%~1"=="/quiet" set "QUIET=1"
set "RC=0"

:: ---------------------------------------------------------------------------
:: Prerequisites
net session >nul 2>&1
if errorlevel 1 (
    echo [ERROR] - PLEASE RUN THIS SCRIPT AS ADMINISTRATOR
    set "RC=1" & goto :end
)

if not exist "%WORKDIR%%SIDECAR_YML%" (
    echo [ERROR] - %SIDECAR_YML% NOT FOUND IN %WORKDIR%
    set "RC=1" & goto :end
)

set "SIDECAR_MSI="
for %%F in ("%WORKDIR%graylog-sidecar-*.msi") do set "SIDECAR_MSI=%%~fF"
if not defined SIDECAR_MSI (
    echo [ERROR] - NO GRAYLOG SIDECAR MSI FOUND IN %WORKDIR%
    set "RC=1" & goto :end
)

set "NXLOG_MSI="
for %%F in ("%WORKDIR%nxlog-ce*.msi") do set "NXLOG_MSI=%%~fF"

:: ---------------------------------------------------------------------------
:: NXLog CE (optional) - the Sidecar runs it, so its own service is removed
if defined NXLOG_MSI (
    echo [INFO] - INSTALL NXLOG CE
    msiexec.exe /i "%NXLOG_MSI%" /qn /norestart ALLUSERS=2 INSTALLDIR="%ProgramFiles%\nxlog"
    if errorlevel 1 (
        echo [WARN] - NXLOG CE INSTALLATION FAILED, PLEASE INSTALL IT MANUALLY
    ) else (
        net stop nxlog >nul 2>&1
        "%ProgramFiles%\nxlog\nxlog.exe" -u >nul 2>&1
    )
) else (
    echo [INFO] - NO NXLOG CE MSI FOUND, SKIPPING NXLOG CE
)

:: ---------------------------------------------------------------------------
:: Graylog Sidecar - the MSI registers the service but does not start it
echo [INFO] - INSTALL GRAYLOG SIDECAR
msiexec.exe /i "%SIDECAR_MSI%" /qn /norestart
if errorlevel 3011 goto :msi_failed
if errorlevel 3010 (
    echo [WARN] - A REBOOT IS REQUIRED TO COMPLETE THE INSTALLATION
    goto :msi_done
)
if errorlevel 1 goto :msi_failed
goto :msi_done
:msi_failed
echo [ERROR] - GRAYLOG SIDECAR INSTALLATION FAILED
echo [ERROR] - FOR DETAILS RUN: msiexec /i "%SIDECAR_MSI%" /l*v "%TEMP%\graylog-sidecar-install.log"
set "RC=1" & goto :end
:msi_done

:: A running Sidecar (re-installation) locks its files
net stop %SIDECAR_SERVICE% >nul 2>&1

echo [INFO] - CONNECT SIDECAR WITH YOUR GRAYLOG CLUSTER
copy /y "%WORKDIR%%SIDECAR_YML%" "%SIDECAR_FOLDER%\%SIDECAR_YML%" >nul
if errorlevel 1 (
    echo [ERROR] - COULD NOT COPY %SIDECAR_YML% TO %SIDECAR_FOLDER%
    set "RC=1" & goto :end
)

echo [INFO] - REPLACE BEATS OSS BY BEATS STANDALONE
for %%B in (filebeat winlogbeat) do (
    if exist "%WORKDIR%%%B.exe" (
        copy /y "%WORKDIR%%%B.exe" "%SIDECAR_FOLDER%\%%B.exe" >nul || echo [WARN] - COULD NOT REPLACE %%B.exe
    ) else (
        echo [WARN] - %%B.exe NOT FOUND, KEEPING THE BINARY SHIPPED WITH THE SIDECAR
    )
)

:: ---------------------------------------------------------------------------
:: DNS Server role: analytical logging has to be enabled manually
powershell.exe -NoProfile -NonInteractive -Command "if ((Get-Command Get-WindowsFeature -ErrorAction SilentlyContinue) -and (Get-WindowsFeature -Name DNS).Installed) { exit 0 } else { exit 1 }" >nul 2>&1
if not errorlevel 1 (
    echo.
    echo     THIS SYSTEM RUNS THE DNS SERVER ROLE. TO ACTIVATE DNS LOGGING FOLLOW
    echo     https://learn.microsoft.com/en-us/windows-server/networking/dns/dns-logging-and-diagnostics
    echo     OR RUN:  wevtutil sl Microsoft-Windows-DNSServer/Analytical /Enabled:true /quiet
    echo.
)

:: ---------------------------------------------------------------------------
:: Start the Sidecar service
echo [INFO] - START GRAYLOG SIDECAR SERVICE
sc.exe config %SIDECAR_SERVICE% start= auto >nul 2>&1
net start %SIDECAR_SERVICE% >nul 2>&1
sc.exe query %SIDECAR_SERVICE% | find "RUNNING" >nul
if errorlevel 1 (
    echo [ERROR] - GRAYLOG SIDECAR IS NOT RUNNING, CHECK "%SIDECAR_FOLDER%\logs"
    set "RC=1" & goto :end
)
echo [INFO] - GRAYLOG SIDECAR IS RUNNING AND CONNECTS TO YOUR GRAYLOG CLUSTER

echo [WARN] - TLS IS USED WITHOUT CERTIFICATE VALIDATION (tls_skip_verify: true)
echo [WARN] - ONCE A TRUSTED CERTIFICATE IS IN PLACE, SET tls_skip_verify: false IN
echo [WARN] - "%SIDECAR_FOLDER%\%SIDECAR_YML%" AND RESTART THE SERVICE (net stop/start %SIDECAR_SERVICE%)

:end
if "%RC%"=="0" (echo [INFO] - SUCCESSFULLY DONE) else (echo [ERROR] - INSTALLATION FAILED)
if not defined QUIET (
    echo [INFO] - PRESS ANY KEY TO QUIT
    pause >nul
    if "%RC%"=="0" start "" notepad.exe "%SIDECAR_FOLDER%\%SIDECAR_YML%"
)
endlocal & exit /b %RC%
