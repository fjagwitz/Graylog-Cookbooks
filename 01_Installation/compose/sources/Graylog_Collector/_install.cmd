@echo off
::
:: Graylog Collector - evaluation package installer
::
:: Installs Graylog Collector unattended and enrolls it in the fleet
:: "Evaluation: Windows Hosts" (Windows Event Log source). The enrollment
:: settings come from collector-enrollment.conf, created by the Graylog installer.
:: See https://go2docs.graylog.org/current/getting_in_log_data/install_graylog_collector.htm
::
:: Usage: right-click > "Run as administrator", or from an elevated prompt:
::        _install.cmd [/quiet]      /quiet: no pause at the end
::
setlocal EnableExtensions

set "WORKDIR=%~dp0"
set "CONFIG=%WORKDIR%collector-enrollment.conf"
set "COLLECTOR_SERVICE=graylog-collector"
set "COLLECTOR_LOG=%ProgramData%\Graylog\Collector\logs\supervisor.log"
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

set "COLLECTOR_MSI="
for %%F in ("%WORKDIR%graylog-collector-*.msi") do set "COLLECTOR_MSI=%%~fF"
if not defined COLLECTOR_MSI (
    echo [ERROR] - NO GRAYLOG COLLECTOR MSI FOUND IN %WORKDIR%
    set "RC=1" & goto :end
)

if not exist "%CONFIG%" (
    echo [ERROR] - collector-enrollment.conf NOT FOUND IN %WORKDIR%
    set "RC=1" & goto :end
)

:: KEY=VALUE lines; lines starting with # are comments
set "ENROLLENDPOINT="
set "ENROLLTOKEN="
set "ENROLLINSECURETLS="
for /f "usebackq eol=# tokens=1,* delims==" %%A in ("%CONFIG%") do (
    if /i "%%A"=="ENROLLENDPOINT"    set "ENROLLENDPOINT=%%B"
    if /i "%%A"=="ENROLLTOKEN"       set "ENROLLTOKEN=%%B"
    if /i "%%A"=="ENROLLINSECURETLS" set "ENROLLINSECURETLS=%%B"
)
if not defined ENROLLENDPOINT (
    echo [ERROR] - ENROLLENDPOINT IS MISSING IN collector-enrollment.conf
    set "RC=1" & goto :end
)
if not defined ENROLLTOKEN (
    echo [ERROR] - ENROLLTOKEN IS MISSING IN collector-enrollment.conf
    set "RC=1" & goto :end
)

:: The installer keeps the enrollment settings of an existing installation
sc.exe query %COLLECTOR_SERVICE% >nul 2>&1
if not errorlevel 1 (
    echo [WARN] - GRAYLOG COLLECTOR IS ALREADY INSTALLED ON THIS SYSTEM
    echo [WARN] - TO ENROLL IT AGAIN, RUN _uninstall.cmd FIRST
    goto :end
)

:: ---------------------------------------------------------------------------
:: Installation - no msiexec log on purpose: it would contain the enrollment token
set "TLS_OPTION="
if /i "%ENROLLINSECURETLS%"=="true" set "TLS_OPTION=ENROLLINSECURETLS=true"

echo [INFO] - INSTALL GRAYLOG COLLECTOR AND ENROLL IT AT %ENROLLENDPOINT%
msiexec.exe /i "%COLLECTOR_MSI%" /qn /norestart ENROLLENDPOINT="%ENROLLENDPOINT%" ENROLLTOKEN="%ENROLLTOKEN%" %TLS_OPTION%
if errorlevel 3011 goto :msi_failed
if errorlevel 3010 (
    echo [WARN] - A REBOOT IS REQUIRED TO COMPLETE THE INSTALLATION
    goto :msi_done
)
if errorlevel 1 goto :msi_failed
goto :msi_done
:msi_failed
echo [ERROR] - GRAYLOG COLLECTOR INSTALLATION FAILED
echo [ERROR] - TO SEE DETAILS, INSTALL IT MANUALLY: msiexec /i "%COLLECTOR_MSI%" /l*v "%TEMP%\graylog-collector-install.log"
set "RC=1" & goto :end
:msi_done
set "ENROLLTOKEN="

:: ---------------------------------------------------------------------------
:: The installer starts the service; it stops again if the enrollment fails
echo [INFO] - WAIT FOR THE GRAYLOG COLLECTOR SERVICE
set /a "WAIT=0"
:wait_service
ping -n 3 127.0.0.1 >nul
sc.exe query %COLLECTOR_SERVICE% | find "RUNNING" >nul
if not errorlevel 1 goto :running
set /a "WAIT+=1"
if %WAIT% lss 15 goto :wait_service
echo [ERROR] - GRAYLOG COLLECTOR IS NOT RUNNING - THE ENROLLMENT PROBABLY FAILED
echo [ERROR] - CHECK "%COLLECTOR_LOG%"
echo [ERROR] - AN EXPIRED TOKEN NEEDS A NEW ONE: System ^> Collectors ^> Deployment IN GRAYLOG
set "RC=1" & goto :end
:running
echo [INFO] - GRAYLOG COLLECTOR IS RUNNING; IT SHOWS UP IN GRAYLOG UNDER System ^> Collectors
if /i "%ENROLLINSECURETLS%"=="true" (
    echo [WARN] - THE ENROLLMENT DID NOT VERIFY THE SERVER CERTIFICATE ^(SELF-SIGNED EVALUATION CERTIFICATE^)
)

:end
if "%RC%"=="0" (echo [INFO] - SUCCESSFULLY DONE) else (echo [ERROR] - INSTALLATION FAILED)
if not defined QUIET (
    echo [INFO] - PRESS ANY KEY TO QUIT
    pause >nul
)
endlocal & exit /b %RC%
