#!/usr/bin/env bash
#
# title:        GRAYLOG-INSTALLER
# description:  Installs a complete Graylog Cluster for evaluation purposes
# author:       Friedrich von Jagwitz
# email:        fvj@graylog.com
# date:         2026-12-11
# version:      7.2
# usage:        bash install-graylog.sh
# notes:        Must be saved to a file and run as a regular user with sudo
#               rights (do not pipe it into bash). After the base installation
#               it registers itself in /etc/cron.hourly and finishes the setup
#               once the Enterprise and Security licenses are active.
#
# Installation states (${GRAYLOG_STATE_FILE}):
#   <none>      -> fresh system, run the base installation
#   started     -> a base installation was aborted, offer a reset
#   completed   -> base installation done, cron waits for the Enterprise license
#   enterprise  -> Enterprise features configured, cron waits for the Security license
#   finished    -> nothing left to do
#==============================================================================

# SC2024: redirects to the log file are meant to run as the calling user, not as root
# SC2015: 'step && step || fail ...' is used on purpose as "run the chain, report any failure"
# shellcheck disable=SC2024,SC2015

set -o nounset
set -o pipefail

###############################################################################
#
# Configuration

readonly GRAYLOG_VERSION="7.2"
readonly GRAYLOG_REPOSITORY="https://github.com/fjagwitz/Graylog-Cookbooks.git"
readonly GRAYLOG_PATH="/opt/graylog"
readonly GRAYLOG_COMPOSE_FILE="${GRAYLOG_PATH}/docker-compose.yaml"
readonly GRAYLOG_SERVER_ENV="${GRAYLOG_PATH}/graylog.env"
readonly GRAYLOG_DATANODE_ENV="${GRAYLOG_PATH}/datanode.env"
readonly GRAYLOG_STACK_ENV="${GRAYLOG_PATH}/.env"
readonly GRAYLOG_STATE_FILE="${GRAYLOG_PATH}/.installation"
readonly GRAYLOG_TOKEN_FILE="${GRAYLOG_PATH}/.admintoken"
readonly GRAYLOG_CREDENTIALS_FILE="${GRAYLOG_PATH}/your_graylog_credentials.txt"
readonly GRAYLOG_RESET_SCRIPT="${GRAYLOG_PATH}/scripts/Reset-GraylogInstallation"
readonly GRAYLOG_SOURCES="${GRAYLOG_PATH}/sources"
readonly GRAYLOG_CRON_SCRIPT="/etc/cron.hourly/install-graylog"
readonly GRAYLOG_API="http://localhost/api"
readonly GRAFANA_API="http://localhost/grafana/api"
readonly GRAYLOG_SELF_MONITORING_TITLE="Evaluation: Self-Monitoring Logs"

# Graylog Sidecar (host and Windows package)
readonly GRAYLOG_SIDECAR_VERSION="1.5.6"
readonly GRAYLOG_SIDECAR_USER="graylog-sidecar"
readonly GRAYLOG_SIDECAR_TAG="sidecar-self-monitoring"
readonly GRAYLOG_SIDECAR_REPO_DEB="graylog-sidecar-repository_1-5_all.deb"
readonly GRAYLOG_SIDECAR_WINDOWS_TAGS=(evaluation windows applocker powershell defender rds forwarded ssh bpa bits)
readonly BEATS_VERSION="8.19.23"

# NXLog Community Edition for Windows (optional collector of the Sidecar). NXLog does not
# offer an unauthenticated download, so the MSI is taken from the Chocolatey package; if that
# fails, from the package's source repository (pinned commit). Whatever the source, the MSI
# must match NXLOG_MSI_SHA256 (MD5 31862B5F58BBD07C82FC5B3B507A3FD1 as published by NXLog).
readonly NXLOG_VERSION="3.2.2329"
readonly NXLOG_MSI="nxlog-ce-${NXLOG_VERSION}.msi"
readonly NXLOG_MSI_SHA256="015D546D0B1A31CF10A6DD00D36F5E17503EAF45C164F73B6E578970C08DA082"
readonly NXLOG_PACKAGE_URL="https://community.chocolatey.org/api/v2/package/nxlog/${NXLOG_VERSION}"
readonly NXLOG_MIRROR_URL="https://raw.githubusercontent.com/nick4eva/Chocolatey-NxLog/0e157bea6509304d1bbbe9682bfd0ab7c8bd013c/tools/${NXLOG_MSI}"

# Graylog Collector (host and Windows package)
readonly GRAYLOG_COLLECTOR_VERSION="0.6.0"
readonly GRAYLOG_COLLECTOR_RELEASES="https://github.com/Graylog2/collector/releases/download/${GRAYLOG_COLLECTOR_VERSION}"
readonly GRAYLOG_COLLECTOR_PORT="14401"
# Collector lifecycle (ISO-8601 durations): offline after 5 minutes without check-in,
# hidden in the overview after 24 hours offline, removed after 90 days offline
readonly GRAYLOG_COLLECTOR_OFFLINE_THRESHOLD="PT5M"
readonly GRAYLOG_COLLECTOR_VISIBILITY_THRESHOLD="PT24H"
readonly GRAYLOG_COLLECTOR_EXPIRATION_THRESHOLD="PT2160H"
readonly GRAYLOG_COLLECTOR_ENV="/etc/graylog/collector/enrollment.env"
readonly GRAYLOG_COLLECTOR_FLEET_HOST="Evaluation: Graylog Host"
readonly GRAYLOG_COLLECTOR_FLEET_WINDOWS="Evaluation: Windows Hosts"
# Lifetime of the enrollment token shipped with the Windows package (ISO-8601 duration)
readonly GRAYLOG_COLLECTOR_WINDOWS_TOKEN_TTL="P30D"

# Asset import (Import-Assets, every five minutes once Graylog Security is licensed). The
# service account gets the asset permissions; asset:read and graylog_security:read are part
# of every asset access (same as Graylog's built-in "Asset Manager" role), and the script reads
# assets to find the ones it updates. system:read lets the script's connection check
# (GET /api/system) succeed; it only shows basic cluster information.
readonly GRAYLOG_ASSET_IMPORT_SCRIPT="${GRAYLOG_PATH}/scripts/Import-Assets"
readonly GRAYLOG_ASSET_IMPORT_USER="graylog-asset-import"
readonly GRAYLOG_ASSET_IMPORT_ROLE="Evaluation Asset Importer"
readonly GRAYLOG_ASSET_IMPORT_PERMISSIONS=(asset:create asset:edit asset:delete asset:read graylog_security:read system:read)
readonly GRAYLOG_ASSET_IMPORT_TOKEN_DAYS=730
readonly GRAYLOG_ASSET_IMPORT_CRON="/etc/cron.d/graylog-import-assets"
readonly GRAYLOG_ASSET_DATA="${GRAYLOG_PATH}/assetdata"
readonly GRAYLOG_ASSET_EXAMPLE="example_assets_import.txt"

# Minimum system requirements
readonly REQUIRED_OS="ubuntu"
readonly REQUIRED_CPU_CORES=8
readonly REQUIRED_CPU_FLAGS=(avx)
readonly REQUIRED_MEMORY_GB=32
readonly REQUIRED_OPT_GB=900
readonly REQUIRED_VAR_GB=100

readonly SCRIPT_DEPENDENCIES=(apt-utils bash-completion bind9-dnsutils btop ca-certificates curl cron dos2unix
                              git iproute2 jq net-tools pwgen rsyslog tcpdump unzip vim)

# Wait loops: attempts x interval (seconds)
readonly RETRY_ATTEMPTS=30   RETRY_INTERVAL=10      # API configuration steps, 5 minutes
readonly SYSTEM_ATTEMPTS=60  SYSTEM_INTERVAL=20     # stack start, 20 minutes
readonly PREFLIGHT_ATTEMPTS=120 PREFLIGHT_INTERVAL=5 # preflight interface, 10 minutes

# Runtime
readonly LOG_TAG="GRAYLOG-INSTALLER"
readonly LOG_FILE="${HOME:-/tmp}/graylog-installer.log"
readonly LOCK_FILE="/run/lock/graylog-installer.lock"
SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]:-}" 2>/dev/null || true)"
INSTALL_USER="$(id -un)"
INSTALL_GROUP="$(id -gn)"
readonly SCRIPT_PATH INSTALL_USER INSTALL_GROUP

# Proxy taken from the environment (https before http), normalised to a URL
SYSTEM_PROXY="${https_proxy:-${HTTPS_PROXY:-${http_proxy:-${HTTP_PROXY:-}}}}"
SYSTEM_PROXY="${SYSTEM_PROXY//\"/}"
[[ -z ${SYSTEM_PROXY} || ${SYSTEM_PROXY} == http* ]] || SYSTEM_PROXY="http://${SYSTEM_PROXY}"
readonly SYSTEM_PROXY

# Set during the run
GRAYLOG_ADMIN=""
GRAYLOG_PASSWORD=""
GRAYLOG_FQDN=""
GRAYLOG_ADMIN_TOKEN=""
GRAYLOG_SIDECAR_TOKEN=""
COLLECTOR_INGEST_READY="false"
COLLECTOR_FLEET_ID=""
COLLECTOR_ENROLLMENT_TOKEN=""
GRAYLOG_SESSION_ID=""
INSTALL_PHASE=""
CURRENT_STEP=""
KEEPALIVE_PID=""
TMP_PATHS=()
FAILED_ACTIONS=()

# API state (see gl_api)
GL_AUTH=""
GL_EXPECTED_STATUS=""
GL_LAST_STATUS=""
GL_LAST_RESPONSE=""

# Colours only on a terminal and only if NO_COLOR is not set (https://no-color.org)
if [[ -t 2 && -z ${NO_COLOR:-} ]]
then
    readonly C_YELLOW=$'\e[1;33m' C_GREEN=$'\e[1;32m' C_RED=$'\e[1;31m' C_BLUE=$'\e[1;34m' C_RESET=$'\e[0m'
else
    readonly C_YELLOW="" C_GREEN="" C_RED="" C_BLUE="" C_RESET=""
fi

###############################################################################
#
# Helpers: logging, error handling, prompts

# log PRIORITY MESSAGE... - syslog (journalctl -t GRAYLOG-INSTALLER) and log file.
# Every line names the function chain it comes from, e.g.
#   [ERR] [install_graylog_sidecar>tag_sidecar_configurations>gl_api] API GET ... - HTTP 500
# Priorities: err = failure, warning = non-fatal problem, info = step result, debug = detail
log () {
    local priority=${1} context="" frame i
    shift

    # Skip the logging helpers themselves and the generic entry points
    for (( i = 1; i < ${#FUNCNAME[@]}; i++ ))
    do
        frame=${FUNCNAME[i]}
        case ${frame} in
            log|info|warn|die|fail|run_step|main|run_installation|run_post_installation|source) ;;
            *) context="${frame}${context:+>${context}}" ;;
        esac
    done
    context="[${context:-main}${CURRENT_STEP:+ @ ${CURRENT_STEP}}]"

    logger -p "user.${priority}" -t "${LOG_TAG}" -- "${context} $*" 2>/dev/null
    printf '%(%F %T)T [%s] %s %s\n' -1 "${priority^^}" "${context}" "$*" >>"${LOG_FILE}" 2>/dev/null
    return 0
}

# info MESSAGE... - console (if interactive) and log
info () {
    [[ -t 1 ]] && printf '[INFO] - %s\n' "$*"
    log info "$@"
}

warn () {
    printf '%s[WARN] - %s%s\n' "${C_YELLOW}" "$*" "${C_RESET}" >&2
    log warning "$@"
}

die () {
    printf '%s[ERROR] - %s%s\n' "${C_RED}" "$*" "${C_RESET}" >&2
    log err "$@"
    exit 1
}

# fail MESSAGE... - a non-fatal action failed; shown again in the summary at the end
# (console: yellow warning, as the installation goes on; log: err, as the action failed)
fail () {
    printf '%s[WARN] - %s%s\n' "${C_YELLOW}" "$*" "${C_RESET}" >&2
    log err "$@"
    FAILED_ACTIONS+=("$*")
    return 1
}

# run_step [--fatal] DESCRIPTION COMMAND [ARGS...]
#   Runs one installation step and logs START, SUCCESS or FAILED with return code,
#   duration and the number of non-fatal errors the step reported. A failing
#   --fatal step ends the script; a failing non-fatal step is recorded for the
#   summary unless it already reported a more specific failure.
run_step () {
    local fatal="false" description step_function failures_before=${#FAILED_ACTIONS[@]} rc=0 started=${SECONDS} errors
    local previous_step=${CURRENT_STEP}

    [[ ${1} == "--fatal" ]] && { fatal="true"; shift; }
    description=${1}
    shift

    CURRENT_STEP=${description}
    step_function=${1}
    log info "STEP START: ${description} (${step_function})"
    "$@" || rc=$?
    errors=$(( ${#FAILED_ACTIONS[@]} - failures_before ))

    if (( rc == 0 ))
    then
        if (( errors > 0 ))
        then
            log warning "STEP DONE WITH ${errors} ERROR(S): ${description} (${step_function}, $(( SECONDS - started ))s)"
        else
            log info "STEP SUCCESS: ${description} (${step_function}, $(( SECONDS - started ))s)"
        fi
    else
        log err "STEP FAILED: ${description} (${step_function}, RC ${rc}, $(( SECONDS - started ))s)"
        [[ ${fatal} == "true" ]] && die "${description} FAILED (DETAILS: ${LOG_FILE})"
        (( errors == 0 )) && fail "${description} FAILED (DETAILS: ${LOG_FILE})"
    fi

    CURRENT_STEP=${previous_step}
    return "${rc}"
}

# ask VARIABLE QUESTION DEFAULT [secret] - prompts on the terminal, applies the default
ask () {
    local -n _ask_answer=${1}
    local question="${C_GREEN}[INPUT] - ${2} [${3}]: ${C_RESET}"

    if [[ ${4-} == "secret" ]]
    then
        IFS= read -rsp "${question}" _ask_answer
        echo
    else
        IFS= read -rp "${question}" _ask_answer
    fi
    _ask_answer=${_ask_answer:-${3}}

    # Secrets are never logged
    if [[ ${4-} == "secret" ]]
    then
        log info "INPUT: ${2} -> (hidden)"
    else
        log info "INPUT: ${2} -> ${_ask_answer}"
    fi
}

on_exit () {
    local exit_code=$? path action

    [[ -n ${KEEPALIVE_PID} ]] && kill "${KEEPALIVE_PID}" 2>/dev/null
    end_session

    # Temporary files may have been touched by root; fall back to sudo without prompting
    for path in "${TMP_PATHS[@]}"
    do
        [[ -e ${path} ]] || continue
        rm -rf -- "${path}" 2>/dev/null || sudo -n rm -rf -- "${path}" 2>/dev/null \
            || warn "COULD NOT REMOVE TEMPORARY PATH ${path}, PLEASE DELETE IT MANUALLY"
    done

    if (( ${#FAILED_ACTIONS[@]} > 0 ))
    then
        warn "${#FAILED_ACTIONS[@]} ACTION(S) FAILED - PLEASE REVIEW AND FIX THEM MANUALLY:"
        for action in "${FAILED_ACTIONS[@]}"
        do
            printf '%s         - %s%s\n' "${C_YELLOW}" "${action}" "${C_RESET}" >&2
            log warning "  - ${action}"
        done
        warn "DETAILS: ${LOG_FILE} AND 'journalctl -t ${LOG_TAG}'"
    fi

    # Final result of the run: the first place to look for a root cause
    if (( exit_code == 0 ))
    then
        log info "RUN FINISHED (EXIT CODE 0, ${#FAILED_ACTIONS[@]} NON-FATAL ERROR(S), ${SECONDS}s)"
    else
        log err "RUN ABORTED (EXIT CODE ${exit_code}, IN STEP: ${CURRENT_STEP:-none}, ${#FAILED_ACTIONS[@]} NON-FATAL ERROR(S), ${SECONDS}s)"
    fi

    if (( exit_code != 0 )) && [[ ${INSTALL_PHASE} == "install" ]]
    then
        printf '%s[ERROR] - %s%s\n' "${C_RED}" \
            "THE INSTALLATION WAS ABORTED (EXIT CODE ${exit_code}). RUN THIS SCRIPT AGAIN TO REMOVE ITS TRACES, OR RESTORE YOUR SNAPSHOT" \
            "${C_RESET}" >&2
        log err "INSTALLATION ABORTED WITH EXIT CODE ${exit_code}"
    fi
}

###############################################################################
#
# Helpers: system and API access
# Every helper logs its own result: failures as err (or warning where the caller
# can continue), successes as info or, for frequent calls, as debug.

apt_get () {
    local rc=0
    local -a proxy=()

    [[ -n ${SYSTEM_PROXY} ]] && proxy=(-o "Acquire::http::Proxy=${SYSTEM_PROXY}" -o "Acquire::https::Proxy=${SYSTEM_PROXY}")
    sudo DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt-get -q -y \
        -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold \
        -o DPkg::Lock::Timeout=300 "${proxy[@]}" "$@" >>"${LOG_FILE}" 2>&1 || rc=$?

    if (( rc == 0 ))
    then
        log info "apt-get $* - SUCCESS"
    else
        log err "apt-get $* - FAILED (RC ${rc}, OUTPUT IN ${LOG_FILE})"
    fi
    return "${rc}"
}

compose () {
    local rc=0

    sudo docker compose -f "${GRAYLOG_COMPOSE_FILE}" "$@" || rc=$?
    if (( rc == 0 ))
    then
        log debug "docker compose $* - SUCCESS"
    else
        log err "docker compose $* - FAILED (RC ${rc})"
    fi
    return "${rc}"
}

# is_package_installed PACKAGE - a check, so "not installed" is logged as info, not as failure
is_package_installed () {
    if dpkg-query -W -f='${Status}' "${1}" 2>/dev/null | grep -q "install ok installed"
    then
        log info "PACKAGE ${1} IS INSTALLED"
        return 0
    fi
    log info "PACKAGE ${1} IS NOT INSTALLED"
    return 1
}

# download URL DESTINATION [MODE] [SHA256] - downloads as the current user (keeps
# the proxy settings), verifies the checksum if given and installs the file with
# sudo only where the target folder is not writable by the current user
download () {
    local url=${1} destination=${2} mode=${3:-0644} sha256=${4-} tmp_file rc=0
    local -a install_cmd=(install)

    [[ -w $(dirname "${destination}") ]] || install_cmd=(sudo install)
    tmp_file=$(mktemp) || { log err "COULD NOT CREATE A TEMPORARY FILE FOR ${url}"; return 1; }

    curl -fsSL --retry 5 --retry-delay 5 --retry-connrefused --connect-timeout 15 \
        -o "${tmp_file}" "${url}" >>"${LOG_FILE}" 2>&1 || rc=$?

    if (( rc != 0 ))
    then
        log err "DOWNLOAD FAILED (CURL RC ${rc}): ${url}"
    elif [[ -n ${sha256} ]] && ! sha256sum --quiet -c <<<"${sha256}  ${tmp_file}" >>"${LOG_FILE}" 2>&1
    then
        rc=1
        log err "CHECKSUM MISMATCH (EXPECTED SHA-256 ${sha256}): ${url}"
    elif ! "${install_cmd[@]}" -m "${mode}" "${tmp_file}" "${destination}" 2>>"${LOG_FILE}"
    then
        rc=1
        log err "COULD NOT INSTALL THE DOWNLOAD TO ${destination}"
    else
        log info "DOWNLOADED ${url} TO ${destination}${sha256:+ (SHA-256 VERIFIED)}"
    fi

    rm -f "${tmp_file}"
    return "${rc}"
}

# download_collector_asset FILE DESTINATION - Graylog Collector release asset, SHA-256 verified
download_collector_asset () {
    local file=${1} destination=${2} sha256

    sha256=$(curl -fsSL --retry 5 --connect-timeout 15 "${GRAYLOG_COLLECTOR_RELEASES}/SHA256SUMS" 2>>"${LOG_FILE}" \
        | awk -v file="${file}" '$2 == file {print $1}')
    if [[ -z ${sha256} ]]
    then
        log err "NO CHECKSUM FOR ${file} IN ${GRAYLOG_COLLECTOR_RELEASES}/SHA256SUMS (RELEASE OR FILE MISSING?)"
        return 1
    fi
    log debug "CHECKSUM FOR ${file}: ${sha256}"
    download "${GRAYLOG_COLLECTOR_RELEASES}/${file}" "${destination}" 0644 "${sha256}"
}

# sed_escape STRING - escapes a string for the replacement part of a sed s||| expression.
# Pure text function without side effects; not logged, as it handles secrets.
sed_escape () {
    printf '%s' "${1}" | sed -e 's/[\\&|]/\\&/g'
}

# to_crlf FILE... - Windows files need CRLF line endings
to_crlf () {
    if sudo unix2dos -q -- "$@" >>"${LOG_FILE}" 2>&1
    then
        log info "CONVERTED TO CRLF: $*"
        return 0
    fi
    fail "COULD NOT CONVERT ${*} TO CRLF"
}

write_state () {
    if ! echo "${1}" | sudo tee "${GRAYLOG_STATE_FILE}" >/dev/null
    then
        log err "COULD NOT WRITE STATE '${1}' TO ${GRAYLOG_STATE_FILE}"
        return 1
    fi
    log info "INSTALLATION STATE: ${1^^}"
}

remove_script () {
    if [[ ! -f ${SCRIPT_PATH} ]]
    then
        log info "INSTALLER ${SCRIPT_PATH:-<none>} ALREADY REMOVED"
        return 0
    fi
    if rm -f -- "${SCRIPT_PATH}" 2>/dev/null || sudo -n rm -f -- "${SCRIPT_PATH}" 2>/dev/null
    then
        log info "INSTALLER ${SCRIPT_PATH} REMOVED"
        return 0
    fi
    fail "COULD NOT REMOVE ${SCRIPT_PATH}, PLEASE DELETE IT MANUALLY"
}

# gl_api METHOD PATH_OR_URL [JSON]
#   Prints the response body; returns non-zero on connection or HTTP errors.
#   GL_LAST_STATUS / GL_LAST_RESPONSE hold status and body of the last call
#   (only visible to the caller when gl_api does not run in a subshell).
#   HTTP codes listed in GL_EXPECTED_STATUS still return non-zero, but are
#   logged as INFO instead of ERROR. Credentials come from GL_AUTH
#   ("user:password" or "<token>:token") and are handed to curl through a
#   file descriptor, so they never show up in the process list or the log.
gl_api () {
    local method=${1} target=${2} data=${3-} url response status rc=0 auth=${GL_AUTH//\\/\\\\}
    local -a curl_args=(-sS --noproxy '*' --connect-timeout 10 --max-time 300 -X "${method}"
                        -H "X-Requested-By: localhost" -H "Cache-Control: no-cache, no-store"
                        -w '\n%{http_code}')

    [[ ${target} == http* ]] && url=${target} || url="${GRAYLOG_API}${target}"
    GL_LAST_STATUS=""
    GL_LAST_RESPONSE=""

    [[ -n ${data} ]] && curl_args+=(-H "Content-Type: application/json" --data-binary @-)

    if [[ -n ${auth} ]]
    then
        response=$(printf '%s' "${data}" | curl "${curl_args[@]}" -K <(printf 'user = "%s"\n' "${auth//\"/\\\"}") "${url}" 2>>"${LOG_FILE}") || rc=$?
    else
        response=$(printf '%s' "${data}" | curl "${curl_args[@]}" "${url}" 2>>"${LOG_FILE}") || rc=$?
    fi

    if (( rc != 0 )) || [[ -z ${response} ]]
    then
        GL_LAST_STATUS="000"
        if [[ " ${GL_EXPECTED_STATUS} " == *" 000 "* ]]
        then
            log info "API ${method} ${url%%\?*} - NOT REACHABLE YET (CURL RC ${rc})"
        else
            log err "API ${method} ${url%%\?*} - CONNECTION FAILED (CURL RC ${rc})"
        fi
        return 1
    fi

    status=${response##*$'\n'}
    GL_LAST_STATUS=${status}
    GL_LAST_RESPONSE=${response%$'\n'*}

    if [[ ${status} != 2?? ]]
    then
        if [[ " ${GL_EXPECTED_STATUS} " == *" ${status} "* ]]
        then
            log info "API ${method} ${url%%\?*} - HTTP ${status} (EXPECTED): ${GL_LAST_RESPONSE:0:300}"
        else
            log err "API ${method} ${url%%\?*} - HTTP ${status}: ${GL_LAST_RESPONSE:0:300}"
        fi
        return 1
    fi

    # The body may contain tokens: only the status is logged
    log debug "API ${method} ${url%%\?*} - HTTP ${status}"
    printf '%s' "${GL_LAST_RESPONSE}"
}

# gl_try DESCRIPTION METHOD PATH [JSON] - non-fatal configuration call
gl_try () {
    local description=${1}
    shift

    if gl_api "$@" >/dev/null
    then
        log info "${description} - SUCCESS"
        return 0
    fi
    fail "${description} FAILED (HTTP ${GL_LAST_STATUS:-000}, DETAILS: ${LOG_FILE})"
}

wait_for_graylog () {
    local attempt

    for (( attempt = 1; attempt <= SYSTEM_ATTEMPTS; attempt++ ))
    do
        if [[ $(curl -s --noproxy '*' --max-time 10 "${GRAYLOG_API}/system/lbstatus" 2>/dev/null) == "ALIVE" ]]
        then
            log info "GRAYLOG IS ALIVE (ATTEMPT ${attempt})"
            return 0
        fi
        info "WAIT FOR GRAYLOG TO COME UP (${attempt}/${SYSTEM_ATTEMPTS})"
        sleep "${SYSTEM_INTERVAL}"
    done

    log err "GRAYLOG DID NOT BECOME AVAILABLE WITHIN $(( SYSTEM_ATTEMPTS * SYSTEM_INTERVAL / 60 )) MINUTES (CHECK: sudo docker compose -f ${GRAYLOG_COMPOSE_FILE} ps)"
    return 1
}

# restart_containers "SERVICE..." - stops all, then starts them one by one in the given order
restart_containers () {
    local service
    local -a services
    read -ra services <<<"${1}"

    log info "RESTART CONTAINER(S) ${services[*]^^}"
    compose down "${services[@]}" >>"${LOG_FILE}" 2>&1 \
        || { log err "COULD NOT STOP CONTAINER(S) ${services[*]^^}"; return 1; }
    for service in "${services[@]}"
    do
        compose up -d --quiet-pull "${service}" >>"${LOG_FILE}" 2>&1 \
            || { log err "COULD NOT START CONTAINER ${service^^}"; return 1; }
    done
    log info "CONTAINER(S) ${services[*]^^} RESTARTED"
}

# create_user_token USERNAME TTL_DAYS - prints a new API token of a Graylog user
create_user_token () {
    local username=${1} ttl_days=${2} user_id token
    local GL_AUTH="${GRAYLOG_ADMIN}:${GRAYLOG_PASSWORD}"

    user_id=$(gl_api GET /users | jq -r --arg name "${username}" '.users[] | select(.username == $name) | .id' 2>/dev/null)
    [[ -n ${user_id} ]] || { log err "USER ${username^^} NOT FOUND IN GRAYLOG"; return 1; }

    token=$(gl_api POST "/users/${user_id}/tokens/evaluation-${username}" "{\"token_ttl\":\"P${ttl_days}D\"}" \
        | jq -r '.token // empty' 2>/dev/null)
    [[ -n ${token} ]] || { log err "API TOKEN FOR ${username^^} COULD NOT BE CREATED"; return 1; }

    log info "API TOKEN 'evaluation-${username}' FOR ${username^^} CREATED (VALID ${ttl_days} DAYS)"
    printf '%s\n' "${token}"
}

# tag_sidecar_configurations NAME_REGEX TAG - sets TAG on all sidecar configurations
# whose name matches; waits for the content pack templates to appear
tag_sidecar_configurations () {
    local name_regex=${1} tag=${2} attempt ids="" id configuration payload tagged=0 failures_before=${#FAILED_ACTIONS[@]}

    for (( attempt = 1; attempt <= RETRY_ATTEMPTS; attempt++ ))
    do
        ids=$(gl_api GET /sidecar/configurations \
            | jq -r --arg regex "${name_regex}" '.configurations[] | select(.name | test($regex)) | .id' 2>/dev/null)
        [[ -n ${ids} ]] && break
        info "WAIT FOR SIDECAR CONFIGURATIONS MATCHING '${name_regex}' (${attempt}/${RETRY_ATTEMPTS})"
        sleep "${RETRY_INTERVAL}"
    done
    [[ -n ${ids} ]] || { fail "NO SIDECAR CONFIGURATIONS MATCHING '${name_regex}' FOUND (CONTENT PACKS INSTALLED?), SKIPPING TAG ${tag^^}"; return 1; }

    for id in ${ids}
    do
        configuration=$(gl_api GET "/sidecar/configurations/${id}") || { fail "COULD NOT READ SIDECAR CONFIGURATION ${id}"; continue; }
        payload=$(jq -c --arg tag "${tag}" '{id, name, color, collector_id, template, tags: [$tag]}' <<<"${configuration}")
        gl_try "TAG SIDECAR CONFIGURATION $(jq -r '.name' <<<"${configuration}") WITH ${tag^^}" \
            PUT "/sidecar/configurations/${id}" "${payload}" && (( ++tagged ))
    done

    if (( ${#FAILED_ACTIONS[@]} > failures_before ))
    then
        log err "TAG ${tag^^}: ${tagged} OF $(wc -w <<<"${ids}") CONFIGURATION(S) TAGGED"
        return 1
    fi
    log info "TAG ${tag^^}: ALL ${tagged} CONFIGURATION(S) MATCHING '${name_regex}' TAGGED"
}

# start_session - logs in as the admin and sets GRAYLOG_SESSION_ID. The Graylog Collector
# API is used with session authentication ("<session id>:session"), see use_session_auth.
# A session of this run is reused while it is valid. The password goes to curl via stdin
# and to jq via the environment, so it never shows up in the process list or the log.
start_session () {
    local payload session_id valid_until

    if [[ -n ${GRAYLOG_SESSION_ID} ]]
    then
        if GL_AUTH="${GRAYLOG_SESSION_ID}:session" GL_EXPECTED_STATUS="401" gl_api GET /system/sessions >/dev/null \
            && [[ $(jq -r '.is_valid' <<<"${GL_LAST_RESPONSE}" 2>/dev/null) == "true" ]]
        then
            log info "GRAYLOG SESSION OF THIS RUN IS STILL VALID, REUSING IT"
            return 0
        fi
        log info "GRAYLOG SESSION OF THIS RUN EXPIRED, CREATING A NEW ONE"
        GRAYLOG_SESSION_ID=""
    fi

    payload=$(GL_SESSION_USER="${GRAYLOG_ADMIN}" GL_SESSION_PASSWORD="${GRAYLOG_PASSWORD}" \
        jq -nc '{username: env.GL_SESSION_USER, password: env.GL_SESSION_PASSWORD}')
    # Login with username and password only: no token is sent along (GL_AUTH empty)
    if ! GL_AUTH="" gl_api POST /system/sessions "${payload}" >/dev/null
    then
        fail "COULD NOT CREATE A GRAYLOG SESSION FOR ${GRAYLOG_ADMIN^^} (HTTP ${GL_LAST_STATUS:-000})"
        return 1
    fi

    # Response format differs between versions: {"session_id": ...} or {"session": {"id": ...}}
    session_id=$(jq -r '.session.id // .session_id // empty' <<<"${GL_LAST_RESPONSE}" 2>/dev/null)
    valid_until=$(jq -r '.session.valid_until // .valid_until // "unknown"' <<<"${GL_LAST_RESPONSE}" 2>/dev/null)
    if [[ -z ${session_id} ]]
    then
        fail "GRAYLOG RETURNED NO SESSION ID FOR ${GRAYLOG_ADMIN^^}"
        return 1
    fi

    GRAYLOG_SESSION_ID=${session_id}
    log info "GRAYLOG SESSION FOR ${GRAYLOG_ADMIN^^} CREATED (VALID UNTIL ${valid_until})"
}

# use_session_auth - switches the API calls of the calling function (and everything it calls)
# to session authentication. The caller must declare 'local GL_AUTH=""' first: this removes
# the admin token inside the caller (no call there can fall back to it), while the token
# authentication of the rest of the installation stays untouched.
use_session_auth () {
    start_session || return 1
    GL_AUTH="${GRAYLOG_SESSION_ID}:session"
    log info "API AUTHENTICATION SWITCHED TO SESSION FOR ${FUNCNAME[1]}"
}

# end_session - logs out (called on exit); an open session would expire by itself
end_session () {
    if [[ -z ${GRAYLOG_SESSION_ID} ]]
    then
        log debug "NO GRAYLOG SESSION TO CLOSE"
        return 0
    fi
    if GL_AUTH="${GRAYLOG_SESSION_ID}:session" gl_api DELETE /system/sessions >/dev/null
    then
        log info "GRAYLOG SESSION CLOSED"
    else
        log warning "COULD NOT CLOSE THE GRAYLOG SESSION (HTTP ${GL_LAST_STATUS:-000}), IT EXPIRES BY ITSELF"
    fi
    GRAYLOG_SESSION_ID=""
}

# Saving the collector settings initialises the collector CA and creates the ingest
# input; no collector can enroll before this has happened. Runs once per script run.
configure_collector_ingest () {
    local payload

    if [[ ${COLLECTOR_INGEST_READY} == "true" ]]
    then
        log info "COLLECTOR INGEST ENDPOINT ALREADY CONFIGURED IN THIS RUN"
        return 0
    fi
    payload=$(jq -nc --arg host "${GRAYLOG_FQDN}" --argjson port "${GRAYLOG_COLLECTOR_PORT}" \
        --arg offline "${GRAYLOG_COLLECTOR_OFFLINE_THRESHOLD}" \
        --arg visibility "${GRAYLOG_COLLECTOR_VISIBILITY_THRESHOLD}" \
        --arg expiration "${GRAYLOG_COLLECTOR_EXPIRATION_THRESHOLD}" \
        '{http: {hostname: $host, port: $port},
          collector_offline_threshold: $offline,
          collector_default_visibility_threshold: $visibility,
          collector_expiration_threshold: $expiration,
          create_input: true}')
    gl_try "CONFIGURE GRAYLOG COLLECTOR INGEST ENDPOINT ${GRAYLOG_FQDN^^}:${GRAYLOG_COLLECTOR_PORT}" \
        PUT /collectors/config "${payload}" || return 1
    COLLECTOR_INGEST_READY="true"
}

# collector_fleet NAME DESCRIPTION SOURCE_JSON - sets COLLECTOR_FLEET_ID; creates the fleet
# with the given source if it does not exist yet (a fleet without source sends nothing)
collector_fleet () {
    local name=${1} description=${2} source=${3} fleet_id payload

    COLLECTOR_FLEET_ID=""

    # Filtered by jq: the fleet search syntax would read 'Evaluation:' as a field name
    gl_api GET "/collectors/fleets?per_page=500" >/dev/null \
        || { fail "COULD NOT LIST THE COLLECTOR FLEETS (HTTP ${GL_LAST_STATUS:-000})"; return 1; }
    fleet_id=$(jq -r --arg name "${name}" '[.elements[]? | select(.name == $name)][0].id // empty' <<<"${GL_LAST_RESPONSE}" 2>/dev/null)

    if [[ -n ${fleet_id} ]]
    then
        log info "COLLECTOR FLEET ${name^^} EXISTS (ID ${fleet_id})"
    else
        payload=$(jq -nc --arg name "${name}" --arg description "${description}" '{name: $name, description: $description}')
        gl_api POST /collectors/fleets "${payload}" >/dev/null \
            || { fail "COULD NOT CREATE COLLECTOR FLEET ${name^^} (HTTP ${GL_LAST_STATUS:-000})"; return 1; }
        fleet_id=$(jq -r '.id // empty' <<<"${GL_LAST_RESPONSE}" 2>/dev/null)
        [[ -n ${fleet_id} ]] || { fail "NO ID RETURNED FOR COLLECTOR FLEET ${name^^}"; return 1; }
        log info "COLLECTOR FLEET ${name^^} CREATED (ID ${fleet_id})"

        gl_try "ADD SOURCE $(jq -r '.name' <<<"${source}") TO COLLECTOR FLEET ${name^^}" \
            POST "/collectors/fleets/${fleet_id}/sources" "${source}" || return 1
    fi

    COLLECTOR_FLEET_ID=${fleet_id}
}

# create_enrollment_token FLEET_ID NAME LIFETIME - sets COLLECTOR_ENROLLMENT_TOKEN
create_enrollment_token () {
    local payload token

    COLLECTOR_ENROLLMENT_TOKEN=""

    payload=$(jq -nc --arg fleet "${1}" --arg name "${2}" --arg ttl "${3}" '{name: $name, fleet_id: $fleet, expires_in: $ttl}')
    gl_api POST /opamp/enrollment-tokens "${payload}" >/dev/null \
        || { fail "COULD NOT CREATE A COLLECTOR ENROLLMENT TOKEN FOR FLEET ${1} (HTTP ${GL_LAST_STATUS:-000})"; return 1; }
    token=$(jq -r '.token // empty' <<<"${GL_LAST_RESPONSE}" 2>/dev/null)
    [[ -n ${token} ]] || { fail "NO COLLECTOR ENROLLMENT TOKEN RETURNED FOR FLEET ${1}"; return 1; }

    log info "COLLECTOR ENROLLMENT TOKEN '${2}' CREATED (FLEET ${1}, VALID ${3}, EXPIRES $(jq -r '.expires_at // "never"' <<<"${GL_LAST_RESPONSE}" 2>/dev/null))"
    COLLECTOR_ENROLLMENT_TOKEN=${token}
}

###############################################################################
#
# Base installation steps

check_prerequisites () {
    local os_id os_name memory cores opt_space var_space flag http_status
    local -a errors=()

    (( EUID != 0 )) || die "THIS SCRIPT CANNOT BE EXECUTED AS ROOT, RUN IT AS A REGULAR USER WITH SUDO RIGHTS"
    [[ -f ${SCRIPT_PATH} ]] || die "SAVE THIS SCRIPT TO A FILE AND START IT WITH 'bash install-graylog.sh' (PIPING IT INTO BASH IS NOT SUPPORTED)"
    [[ -t 0 ]] || die "THE INSTALLATION IS INTERACTIVE, PLEASE RUN IT FROM A TERMINAL"
    command -v curl >/dev/null 2>&1 || die "CURL IS REQUIRED TO RUN THIS SCRIPT (sudo apt-get install curl)"
    sudo -v || die "THIS SCRIPT NEEDS SUDO RIGHTS"
    log info "RUNNING THIS SCRIPT AS USER ${INSTALL_USER^^}"

    http_status=$(curl -sS -o /dev/null -L --connect-timeout 7 --max-time 30 -w '%{http_code}' https://github.com 2>>"${LOG_FILE}")
    [[ ${http_status} == "200" ]] || die "NO INTERNET CONNECTION (HTTP STATUS: ${http_status:-NONE})"

    # shellcheck source=/dev/null
    os_id=$(. /etc/os-release 2>/dev/null && echo "${ID:-}")
    # shellcheck source=/dev/null
    os_name=$(. /etc/os-release 2>/dev/null && echo "${PRETTY_NAME:-unknown}")
    memory=$(awk '/^MemTotal:/ {print int($2/1024/1024)+1}' /proc/meminfo)
    cores=$(nproc)
    opt_space=$(df -BG --output=avail /opt 2>/dev/null | tail -n 1 | tr -dc '0-9')
    var_space=$(df -BG --output=avail /var 2>/dev/null | tail -n 1 | tr -dc '0-9')

    [[ ${os_id,,} == "${REQUIRED_OS}" ]] || errors+=("OPERATING SYSTEM MUST BE ${REQUIRED_OS^^}, BUT IS ${os_name}")
    (( memory >= REQUIRED_MEMORY_GB ))   || errors+=("MEMORY MUST BE AT LEAST ${REQUIRED_MEMORY_GB} GB, BUT IS ${memory} GB")
    (( cores >= REQUIRED_CPU_CORES ))    || errors+=("AT LEAST ${REQUIRED_CPU_CORES} VCPU CORES REQUIRED, BUT ONLY ${cores} AVAILABLE")
    (( ${opt_space:-0} >= REQUIRED_OPT_GB )) || errors+=("/opt MUST PROVIDE AT LEAST ${REQUIRED_OPT_GB} GB, BUT HAS ${opt_space:-0} GB")
    (( ${var_space:-0} >= REQUIRED_VAR_GB )) || errors+=("/var MUST PROVIDE AT LEAST ${REQUIRED_VAR_GB} GB, BUT HAS ${var_space:-0} GB")
    for flag in "${REQUIRED_CPU_FLAGS[@]}"
    do
        grep -qwi -- "${flag}" /proc/cpuinfo || errors+=("THE CPU MUST SUPPORT THE ${flag^^} FLAG")
    done

    if (( ${#errors[@]} > 0 ))
    then
        for flag in "${errors[@]}"
        do
            printf '%s[ERROR] - %s%s\n' "${C_RED}" "${flag}" "${C_RESET}" >&2
            log err "${flag}"
        done
        die "SYSTEM REQUIREMENTS NOT MET"
    fi

    cat <<EOF
[INFO] - SYSTEM REQUIREMENTS CHECK SUCCESSFUL:

         Operating System:  ${os_name}
         Storage (/opt)  :  ${opt_space} GB
         Storage (/var)  :  ${var_space} GB
         Memory          :  ${memory} GB
         CPU Cores       :  ${cores} vCPU
         CPU Flags       :  ${REQUIRED_CPU_FLAGS[*]^^} available
         Internet        :  ${SYSTEM_PROXY:-Direct (without Proxy)}

EOF

    if [[ $(df --output=target /opt | tail -n 1) == "$(df --output=target /var | tail -n 1)" ]] \
        && (( opt_space < REQUIRED_OPT_GB + REQUIRED_VAR_GB ))
    then
        warn "/opt AND /var SHARE ONE FILESYSTEM WITH ${opt_space} GB FREE; BOTH TOGETHER NEED $(( REQUIRED_OPT_GB + REQUIRED_VAR_GB )) GB"
    fi
}

update_system () {
    local seconds

    info "INSTALL LATEST UPDATES AND SCRIPT DEPENDENCIES, HANG ON"
    apt_get update  || die "PACKAGE LIST UPDATE FAILED (DETAILS: ${LOG_FILE})"
    apt_get upgrade || die "SYSTEM UPGRADE FAILED (DETAILS: ${LOG_FILE})"

    if [[ -f /var/run/reboot-required ]]
    then
        info "THIS SYSTEM NEEDS A REBOOT BEFORE THE INSTALLATION"
        info "DOWNLOAD THE INSTALLATION SCRIPT AGAIN AND RESTART THE INSTALLATION AFTER THE REBOOT"
        for (( seconds = 10; seconds > 0; seconds-- ))
        do
            printf '%s[INFO] - REBOOT IN %2d SECONDS (PRESS CTRL+C TO INTERRUPT)%s\r' "${C_YELLOW}" "${seconds}" "${C_RESET}"
            sleep 1
        done
        echo
        log info "SYSTEM REBOOT AFTER UPDATE INSTALLATION"
        remove_script
        sudo reboot
        exit 0
    fi

    apt_get autoremove || fail "APT AUTOREMOVE FAILED"
    apt_get install "${SCRIPT_DEPENDENCIES[@]}" || die "INSTALLATION OF SCRIPT DEPENDENCIES FAILED (DETAILS: ${LOG_FILE})"

    if getent group tcpdump >/dev/null
    then
        sudo usermod -aG tcpdump "${INSTALL_USER}" || fail "COULD NOT ADD ${INSTALL_USER^^} TO THE TCPDUMP GROUP"
    fi
}

read_user_input () {
    local answer password_2 fqdn system_ips dns_servers="" dns_server fqdn_ips ip local_answer resolv_conf
    local fqdn_regex='^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$'

    ask answer "Please confirm that you created a Snapshot of the VM before running this Script (no/yes)" "no"
    [[ ${answer} == "yes" ]] || die "NO SNAPSHOT WAS CREATED, PLEASE CREATE ONE"

    while true
    do
        ask GRAYLOG_ADMIN "Please add the name of your central Administration User" "eval-admin"
        if [[ ! ${GRAYLOG_ADMIN} =~ ^[A-Za-z0-9_-]{4,12}$ ]]
        then
            info "A VALID USERNAME CONSISTS OF 4-12 CHARACTERS (LETTERS, DIGITS, _ OR -), TRY AGAIN"
        elif getent passwd "${GRAYLOG_ADMIN}" >/dev/null
        then
            info "THE USERNAME MUST NOT EXIST ON THIS SYSTEM, TRY AGAIN"
        else
            break
        fi
    done

    while true
    do
        ask GRAYLOG_PASSWORD "Please add the central Administration Password" "MyP@ssw0rd" secret
        # The password is stored in the colon-separated Samba user file
        if [[ ${GRAYLOG_PASSWORD} == *:* ]]
        then
            info "THE PASSWORD MUST NOT CONTAIN A COLON (:), TRY AGAIN"
            continue
        fi
        ask password_2 "Please confirm the central Administration Password" "MyP@ssw0rd" secret
        [[ ${GRAYLOG_PASSWORD} == "${password_2}" ]] && break
        info "THE PASSWORDS DO NOT MATCH, TRY AGAIN"
    done

    # The FQDN must resolve in DNS (as clients see it) to an address of this system.
    # /etc/resolv.conf points to the systemd-resolved stub (127.0.0.53), which also
    # answers from /etc/hosts, so the upstream servers are queried directly.
    system_ips=$(ip -o -4 addr show scope global 2>/dev/null | awk '{split($4, a, "/"); print a[1]}')
    [[ -n ${system_ips} ]] || fail "COULD NOT DETERMINE THE IP ADDRESSES OF THIS SYSTEM"
    for resolv_conf in /run/systemd/resolve/resolv.conf /etc/resolv.conf
    do
        [[ -r ${resolv_conf} ]] || continue
        dns_servers=$(awk '$1 == "nameserver" && $2 !~ /^127\./ && $2 != "::1" {print $2}' "${resolv_conf}")
        [[ -n ${dns_servers} ]] && break
    done
    [[ -n ${dns_servers} ]] || warn "NO UPSTREAM DNS SERVER CONFIGURED, THE FQDN CANNOT BE VALIDATED"

    while true
    do
        ask fqdn "Please add the FQDN of your Graylog Instance" "eval.graylog.local"
        fqdn=${fqdn,,}
        [[ ${fqdn} =~ ${fqdn_regex} ]] || { info "\"${fqdn}\" IS NOT A VALID FQDN, TRY AGAIN"; continue; }

        fqdn_ips=""
        for dns_server in ${dns_servers}
        do
            fqdn_ips=$(dig +short +time=3 +tries=1 A "${fqdn}" "@${dns_server}" 2>/dev/null | grep -E '^[0-9]+(\.[0-9]+){3}$')
            [[ -n ${fqdn_ips} ]] && break
        done
        log info "DNS ANSWER FOR ${fqdn^^}: ${fqdn_ips:-NONE}"

        for ip in ${fqdn_ips}
        do
            grep -qxF "${ip}" <<<"${system_ips}" && break 2
        done

        if [[ -n ${fqdn_ips} ]]
        then
            warn "${fqdn^^} RESOLVES TO ${fqdn_ips//$'\n'/, } IN DNS, BUT THIS SYSTEM HAS ${system_ips//$'\n'/, }"
        else
            local_answer=$(getent ahostsv4 "${fqdn}" 2>/dev/null | awk 'NR == 1 {print $1}')
            if [[ -n ${local_answer} ]]
            then
                warn "${fqdn^^} HAS NO DNS RECORD; IT ONLY RESOLVES LOCALLY (/etc/hosts) TO ${local_answer}, WHICH CLIENTS CANNOT USE"
            else
                warn "${fqdn^^} CANNOT BE RESOLVED"
            fi
            warn "PLEASE CREATE A DNS A RECORD: ${fqdn} -> $(head -n 1 <<<"${system_ips}")"
        fi

        ask answer "The FQDN does not resolve to an IP address of this system; continue anyway? (no/yes)" "no"
        if [[ ${answer} == "yes" ]]
        then
            warn "CONTINUE WITHOUT VALIDATED FQDN, EXPECT CLIENT CONNECTION ISSUES"
            break
        fi
    done

    GRAYLOG_FQDN=${fqdn}
    log info "FQDN: ${GRAYLOG_FQDN^^}"
}

# following https://docs.docker.com/engine/install/ubuntu
install_docker () {
    local docker_url="https://download.docker.com/linux/ubuntu"
    local docker_key="/etc/apt/keyrings/docker.asc"
    local docker_proxy_conf="/etc/systemd/system/docker.service.d/http-proxy.conf"
    local -a conflicting=(docker.io docker-doc docker-compose docker-compose-v2 podman-docker containerd runc)
    local -a packages=(docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin)
    local -a installed=()
    local package codename

    info "INSTALL DOCKER-CE"
    if ! command -v docker >/dev/null 2>&1
    then
        for package in "${conflicting[@]}"
        do
            is_package_installed "${package}" && installed+=("${package}")
        done
        if (( ${#installed[@]} > 0 ))
        then
            apt_get remove "${installed[@]}" || die "COULD NOT REMOVE CONFLICTING PACKAGES: ${installed[*]}"
        fi

        sudo install -m 0755 -d /etc/apt/keyrings || die "COULD NOT CREATE /etc/apt/keyrings"
        download "${docker_url}/gpg" "${docker_key}" 0644 || die "COULD NOT DOWNLOAD THE DOCKER REPOSITORY KEY"
        # shellcheck source=/dev/null
        codename=$(. /etc/os-release && echo "${UBUNTU_CODENAME:-${VERSION_CODENAME}}")
        echo "deb [arch=$(dpkg --print-architecture) signed-by=${docker_key}] ${docker_url} ${codename} stable" \
            | sudo tee /etc/apt/sources.list.d/docker.list >/dev/null || die "COULD NOT ADD THE DOCKER REPOSITORY"

        apt_get update || die "PACKAGE LIST UPDATE FAILED (DETAILS: ${LOG_FILE})"
        apt_get install "${packages[@]}" || die "DOCKER INSTALLATION FAILED (DETAILS: ${LOG_FILE})"
    fi
    sudo docker compose version >/dev/null 2>&1 || die "THE DOCKER COMPOSE PLUGIN IS NOT AVAILABLE"

    # https://docs.docker.com/engine/daemon/proxy/
    if [[ -n ${SYSTEM_PROXY} ]]
    then
        sudo install -m 0755 -d "$(dirname "${docker_proxy_conf}")" \
            && printf '[Service]\nEnvironment="HTTP_PROXY=%s" "HTTPS_PROXY=%s" "NO_PROXY=localhost,127.0.0.1,::1"\n' \
                "${SYSTEM_PROXY}" "${SYSTEM_PROXY}" | sudo tee "${docker_proxy_conf}" >/dev/null \
            || die "COULD NOT CONFIGURE THE PROXY FOR DOCKER"
    fi

    sudo usermod -aG docker "${INSTALL_USER}" || fail "COULD NOT ADD ${INSTALL_USER^^} TO THE DOCKER GROUP"
    { sudo systemctl daemon-reload && sudo systemctl enable docker.service && sudo systemctl restart docker.service; } \
        >>"${LOG_FILE}" 2>&1 || die "THE DOCKER SERVICE COULD NOT BE STARTED"
}

install_graylog_stack () {
    local clone_path folder key value password_secret
    local -a items
    local -A graylog_settings datanode_settings

    info "INSTALL GRAYLOG STACK, GIVE IT SOME TIME"
    clone_path=$(mktemp -d) || die "COULD NOT CREATE A TEMPORARY FOLDER"
    TMP_PATHS+=("${clone_path}")

    # The serial console only produces noise in the self-monitoring logs
    if systemctl list-unit-files 'serial-getty@.service' >/dev/null 2>&1
    then
        sudo systemctl stop serial-getty@ttyS0.service >>"${LOG_FILE}" 2>&1
        sudo systemctl mask serial-getty@ttyS0.service >>"${LOG_FILE}" 2>&1 || fail "COULD NOT DISABLE SERIAL-GETTY@TTYS0"
    fi

    # https://docs.opensearch.org/latest/install-and-configure/install-opensearch/index/
    echo "vm.max_map_count=262144" | sudo tee /etc/sysctl.d/99-opensearch.conf >/dev/null \
        && sudo sysctl -p /etc/sysctl.d/99-opensearch.conf >>"${LOG_FILE}" 2>&1 \
        || die "COULD NOT SET vm.max_map_count"

    sudo mkdir -p "${GRAYLOG_PATH}"/{archives,assetdata,backup,certs/{root_ca,input_tls},contentpacks,database/{datanode1,datanode2,datanode3,datanode9,warm_tier},datalake,logsamples,lookuptables,maxmind,nessus/ssl,nginx1,nginx2,notifications,prometheus,samba,scripts} \
        "${GRAYLOG_SOURCES}"/{Graylog_Collector,Graylog_Sidecar,Filebeat_Standalone,Winlogbeat_Standalone,NXLog_CommunityEdition} \
        || die "COULD NOT CREATE THE FOLDER STRUCTURE IN ${GRAYLOG_PATH}"

    git clone -q --depth 1 --single-branch --branch "Graylog-${GRAYLOG_VERSION}" "${GRAYLOG_REPOSITORY}" "${clone_path}" \
        >>"${LOG_FILE}" 2>&1 || die "COULD NOT CLONE ${GRAYLOG_REPOSITORY} (BRANCH Graylog-${GRAYLOG_VERSION})"

    shopt -s nullglob
    items=("${clone_path}/01_Installation/compose/"*)
    shopt -u nullglob
    (( ${#items[@]} > 0 )) || die "THE CLONED REPOSITORY DOES NOT CONTAIN 01_Installation/compose"
    sudo cp -R "${items[@]}" "${GRAYLOG_PATH}/" || die "COULD NOT COPY THE STACK FILES TO ${GRAYLOG_PATH}"
    [[ -f ${GRAYLOG_COMPOSE_FILE} ]] || die "${GRAYLOG_COMPOSE_FILE} NOT FOUND"

    # Example for the asset import (SMB share for asset data). Moved before the CRLF conversion
    # of the sources, so it arrives unchanged. Import-Assets only reads *.csv: the example stays
    # inert until it is renamed. root:root 0644 meets the script's checks for asset files.
    if [[ -f ${GRAYLOG_SOURCES}/${GRAYLOG_ASSET_EXAMPLE} ]]
    then
        if sudo mv -f -- "${GRAYLOG_SOURCES}/${GRAYLOG_ASSET_EXAMPLE}" "${GRAYLOG_ASSET_DATA}/${GRAYLOG_ASSET_EXAMPLE}" \
            && sudo chown root:root "${GRAYLOG_ASSET_DATA}/${GRAYLOG_ASSET_EXAMPLE}" \
            && sudo chmod 0644 "${GRAYLOG_ASSET_DATA}/${GRAYLOG_ASSET_EXAMPLE}"
        then
            log info "MOVED ${GRAYLOG_ASSET_EXAMPLE} TO ${GRAYLOG_ASSET_DATA}"
        else
            fail "COULD NOT MOVE ${GRAYLOG_ASSET_EXAMPLE} TO ${GRAYLOG_ASSET_DATA}"
        fi
    else
        log warning "${GRAYLOG_ASSET_EXAMPLE} NOT FOUND IN THE REPOSITORY, NO ASSET EXAMPLE IN ${GRAYLOG_ASSET_DATA}"
    fi

    # Windows scripts and lookup tables are read on Windows: CRLF line endings
    sudo find "${GRAYLOG_SOURCES}" "${GRAYLOG_PATH}/lookuptables" -type f \
        \( -name '*.cmd' -o -name '*.bat' -o -name '*.ps1' -o -name '*.txt' -o -name '*.csv' -o -name '*.yml' \) \
        -exec unix2dos -q -- {} + >>"${LOG_FILE}" 2>&1 || fail "SOME WINDOWS FILES COULD NOT BE CONVERTED TO CRLF"

    # Data nodes run as 999:999, Graylog as 1100:1100
    sudo chown -R 999:999 "${GRAYLOG_PATH}/database" || die "COULD NOT SET PERMISSIONS ON ${GRAYLOG_PATH}/database"
    for folder in archives certs datalake notifications
    do
        sudo chown -R 1100:1100 "${GRAYLOG_PATH}/${folder}" || die "COULD NOT SET PERMISSIONS ON ${GRAYLOG_PATH}/${folder}"
    done

    printf 'GRAYLOG_VERSION = "%s"\nGRAYLOG_FQDN = "%s"\n' "${GRAYLOG_VERSION}" "${GRAYLOG_FQDN}" \
        | sudo tee -a "${GRAYLOG_STACK_ENV}" >/dev/null || die "COULD NOT WRITE ${GRAYLOG_STACK_ENV}"
    sudo mv "${GRAYLOG_PATH}/graylog.example" "${GRAYLOG_SERVER_ENV}" \
        && sudo mv "${GRAYLOG_PATH}/datanode.example" "${GRAYLOG_DATANODE_ENV}" \
        || die "THE ENVIRONMENT FILE TEMPLATES ARE MISSING IN ${GRAYLOG_PATH}"

    password_secret=$(pwgen -N 1 -s 96) || die "COULD NOT GENERATE THE PASSWORD SECRET"
    graylog_settings=(
        [GRAYLOG_ROOT_USERNAME]="${GRAYLOG_ADMIN}"
        [GRAYLOG_ROOT_PASSWORD_SHA2]="$(printf '%s' "${GRAYLOG_PASSWORD}" | sha256sum | cut -d " " -f 1)"
        [GRAYLOG_PASSWORD_SECRET]="${password_secret}"
        [GRAYLOG_HTTP_EXTERNAL_URI]="https://${GRAYLOG_FQDN}/"
        [GRAYLOG_TRANSPORT_EMAIL_WEB_INTERFACE_URL]="https://${GRAYLOG_FQDN}"
    )
    datanode_settings=([GRAYLOG_DATANODE_PASSWORD_SECRET]="${password_secret}")

    # The templates contain 'KEY = ""' for every value to be set
    for key in "${!graylog_settings[@]}"
    do
        value=${graylog_settings[${key}]}
        sudo sed -i "s|^${key} = \"\"|${key} = \"$(sed_escape "${value}")\"|" "${GRAYLOG_SERVER_ENV}" \
            && sudo grep -qF "${key} = \"${value}\"" "${GRAYLOG_SERVER_ENV}" \
            || die "COULD NOT SET ${key} IN ${GRAYLOG_SERVER_ENV}"
    done
    for key in "${!datanode_settings[@]}"
    do
        value=${datanode_settings[${key}]}
        sudo sed -i "s|^${key} = \"\"|${key} = \"$(sed_escape "${value}")\"|" "${GRAYLOG_DATANODE_ENV}" \
            && sudo grep -qF "${key} = \"${value}\"" "${GRAYLOG_DATANODE_ENV}" \
            || die "COULD NOT SET ${key} IN ${GRAYLOG_DATANODE_ENV}"
    done
    sudo chmod 0600 "${GRAYLOG_SERVER_ENV}" "${GRAYLOG_DATANODE_ENV}" || fail "COULD NOT RESTRICT THE PERMISSIONS OF THE ENVIRONMENT FILES"

    if [[ -n ${SYSTEM_PROXY} ]]
    then
        sudo sed -i \
            -e "s|^# GRAYLOG_HTTP_PROXY_URI = \"\"|GRAYLOG_HTTP_PROXY_URI = \"$(sed_escape "${SYSTEM_PROXY}")\"|" \
            -e "s|^# GRAYLOG_HTTP_NON_PROXY_HOSTS|GRAYLOG_HTTP_NON_PROXY_HOSTS|" \
            "${GRAYLOG_SERVER_ENV}" || fail "COULD NOT CONFIGURE THE PROXY IN ${GRAYLOG_SERVER_ENV}"
    fi

    sudo sed -i "s|GF_SERVER_ROOT_URL: \"https://eval.graylog.local/grafana\"|GF_SERVER_ROOT_URL: \"https://$(sed_escape "${GRAYLOG_FQDN}")/grafana\"|" \
        "${GRAYLOG_COMPOSE_FILE}" || fail "COULD NOT SET THE GRAFANA ROOT URL"

    # Samba shares: readable folders, one user with the admin credentials
    for folder in lookuptables sources
    do
        sudo chmod -R u=rwX,go=rX "${GRAYLOG_PATH}/${folder}" || fail "COULD NOT SET PERMISSIONS ON ${GRAYLOG_PATH}/${folder}"
    done
    ( umask 077 && echo "${GRAYLOG_ADMIN}:1000:siem:1000:${GRAYLOG_PASSWORD}" | sudo tee -a "${GRAYLOG_PATH}/samba/users.conf" >/dev/null ) \
        || die "COULD NOT WRITE ${GRAYLOG_PATH}/samba/users.conf"

    sudo find "${GRAYLOG_PATH}/scripts" -maxdepth 1 -type f -exec chmod 0755 {} + || fail "COULD NOT MAKE THE HELPER SCRIPTS EXECUTABLE"
    # Import-Assets will hold an API token and refuses to run unless it is root:root 0700
    if [[ -f ${GRAYLOG_ASSET_IMPORT_SCRIPT} ]]
    then
        sudo chown root:root "${GRAYLOG_ASSET_IMPORT_SCRIPT}" && sudo chmod 0700 "${GRAYLOG_ASSET_IMPORT_SCRIPT}" \
            || fail "COULD NOT RESTRICT ${GRAYLOG_ASSET_IMPORT_SCRIPT} TO ROOT"
    fi

    info "PULL AND START THE CONTAINERS"
    compose pull --quiet >>"${LOG_FILE}" 2>&1 || die "PULLING THE CONTAINER IMAGES FAILED (DETAILS: ${LOG_FILE})"
    compose up -d --quiet-pull --remove-orphans >>"${LOG_FILE}" 2>&1 || die "THE GRAYLOG STACK COULD NOT BE STARTED (DETAILS: ${LOG_FILE})"
}

# Preflight: create the evaluation CA, provision the data node certificates, leave preflight mode
initialize_datanodes () {
    local credentials="" attempt expected registered finish_result ca_info
    local GL_AUTH

    info "WAIT FOR THE GRAYLOG PREFLIGHT INTERFACE"

    # The preflight interface logs "Try clicking on http://<user>:<password>@..."
    for (( attempt = 1; attempt <= PREFLIGHT_ATTEMPTS; attempt++ ))
    do
        credentials=$(compose logs --no-color graylog1 2>/dev/null | grep -oP 'clicking on https?://\K[^@\s]+(?=@)' | tail -n 1)
        [[ -n ${credentials} ]] && break
        sleep "${PREFLIGHT_INTERVAL}"
    done
    [[ -n ${credentials} ]] || die "THE PREFLIGHT INTERFACE DID NOT COME UP (CHECK: sudo docker compose -f ${GRAYLOG_COMPOSE_FILE} logs graylog1)"
    GL_AUTH=${credentials}

    # The log line appears before the API is reachable through nginx (000 = refused, 404/5xx = upstream not ready)
    for (( attempt = 1; attempt <= PREFLIGHT_ATTEMPTS; attempt++ ))
    do
        GL_EXPECTED_STATUS="000 404 500 502 503 504" gl_api GET /ca >/dev/null && break
        [[ ${GL_LAST_STATUS} == 40[13] ]] && die "THE PREFLIGHT API REJECTED THE CREDENTIALS FROM THE GRAYLOG LOG"
        info "WAIT FOR THE PREFLIGHT API (HTTP ${GL_LAST_STATUS:-000}, ${attempt}/${PREFLIGHT_ATTEMPTS})"
        sleep "${PREFLIGHT_INTERVAL}"
    done
    (( attempt <= PREFLIGHT_ATTEMPTS )) || die "THE PREFLIGHT API DID NOT BECOME AVAILABLE (DETAILS: ${LOG_FILE})"

    # Create the CA once; an empty answer (HTTP 204) means there is no CA yet
    for (( attempt = 1; attempt <= 3; attempt++ ))
    do
        ca_info=$(gl_api GET /ca 2>/dev/null)
        jq -e 'type == "object" and (.id // "") != ""' <<<"${ca_info:-null}" >/dev/null 2>&1 && break
        gl_api POST /ca/create '{"organization": "Evaluation CA"}' >/dev/null \
            || log warning "CA CREATION ATTEMPT ${attempt} FAILED (HTTP ${GL_LAST_STATUS:-000})"
        sleep "${RETRY_INTERVAL}"
    done
    ca_info=$(gl_api GET /ca 2>/dev/null)
    jq -e 'type == "object" and (.id // "") != ""' <<<"${ca_info:-null}" >/dev/null 2>&1 \
        || die "THE LOCAL EVALUATION CA COULD NOT BE CREATED (DETAILS: ${LOG_FILE})"
    log info "LOCAL EVALUATION CA EXISTS"

    gl_api POST /renewal_policy '{"mode":"Automatic","certificate_lifetime":"P90D"}' >/dev/null \
        || fail "CA RENEWAL POLICY COULD NOT BE SET (HTTP ${GL_LAST_STATUS:-000})"

    # Provision certificates only once all data nodes have registered
    expected=$(compose config --services 2>/dev/null | grep -c '^datanode')
    for (( attempt = 1; attempt <= PREFLIGHT_ATTEMPTS; attempt++ ))
    do
        registered=$(gl_api GET /data_nodes 2>/dev/null | jq -r 'if type == "array" then length
            elif type == "object" then ((.elements // .nodes // .data_nodes // []) | length) else 0 end' 2>/dev/null)
        (( ${registered:-0} >= expected )) && break
        info "WAIT FOR DATA NODES TO REGISTER (${registered:-0}/${expected}, ${attempt}/${PREFLIGHT_ATTEMPTS})"
        sleep "${PREFLIGHT_INTERVAL}"
    done
    (( ${registered:-0} >= expected )) || fail "ONLY ${registered:-0} OF ${expected} DATA NODES REGISTERED, THE OTHERS MAY NEED MANUAL PROVISIONING"

    gl_api POST /generate >/dev/null || fail "CERTIFICATE PROVISIONING REQUEST FAILED (HTTP ${GL_LAST_STATUS:-000})"

    finish_result=$(gl_api POST /status/finish-config | jq -r '.result // empty' 2>/dev/null)
    [[ ${finish_result} == "FINISHED" ]] || die "COULD NOT FINISH THE PREFLIGHT CONFIGURATION (RESULT: ${finish_result:-NONE})"
    log info "DATA NODES PROVISIONED, PREFLIGHT FINISHED"
}

configure_graylog () {
    local entry payload attempt geoip_enabled="" db_type
    local geoip_path="/system/cluster_config/org.graylog.plugins.map.config.GeoIpResolverConfig"
    local maxmind_url="https://github.com/P3TERX/GeoLite.mmdb/raw/download"
    local -a content_packs=(
        "daf6355e-2d5e-08d3-f9ba-44e84a43df1a|ACTIVATE OTX PLUGIN"
        "9350a70a-8453-f516-7041-517b4df0b832|ACTIVATE TOR EXIT NODES LIST"
        "90be5e03-cb16-c802-6462-a244b4a342f3|ACTIVATE SPAMHAUS DROP LISTS"
        "1794d39d-077f-7360-b92b-95411b05fbce|ACTIVATE WHOIS PLUGIN"
    )

    info "CONFIGURE GRAYLOG PLUGINS AND FUNCTIONS"
    gl_try "ADD INTERNAL WEBSERVER TO URL ALLOWLIST" PUT /system/urlallowlist \
        '{"entries":[{"id":"5089e707-cd98-4b1d-9423-850a12272bbe","title":"Internal Webserver","value":"http://lookuptables/*","type":"regex"}],"disabled":false}'

    for entry in "${content_packs[@]}"
    do
        gl_try "${entry#*|}" POST "/system/content_packs/${entry%%|*}/1/installations" \
            '{"entity":{"parameters":{},"comment":"Activated for Evaluation"}}'
    done

    gl_try "ACTIVATE THREAT INTEL PLUGIN" PUT /system/cluster_config/org.graylog.plugins.threatintel.ThreatIntelPluginConfiguration \
        '{"tor_enabled":true,"spamhaus_enabled":true,"abusech_ransom_enabled":false}'

    gl_try "CONFIGURE FAILURE PROCESSING" PUT /plugins/org.graylog.plugins.failure/config \
        '{"persistIndexingFailure":true,"persistFailedMessage":true,"submitProcessingFailure":true,"keepFailedMessageDuplicate":true,"persistInputFailure":true}'

    gl_try "REARRANGE PROCESSING ORDER AND DISABLE AWS INSTANCE NAME LOOKUP" PUT /system/messageprocessors/config \
        '{"processor_order":[{"name":"AWS Instance Name Lookup","class_name":"org.graylog.aws.processors.instancelookup.AWSInstanceNameLookupProcessor"},{"name":"Illuminate Processor","class_name":"org.graylog.plugins.illuminate.processing.IlluminateMessageProcessor"},{"name":"Message Filter Chain","class_name":"org.graylog2.messageprocessors.MessageFilterChainProcessor"},{"name":"Stream Rule Processor","class_name":"org.graylog2.messageprocessors.StreamMatcherFilterProcessor"},{"name":"Pipeline Processor","class_name":"org.graylog.plugins.pipelineprocessor.processors.PipelineInterpreter"},{"name":"GeoIP Resolver","class_name":"org.graylog.plugins.map.geoip.processor.GeoIpProcessor"}],"disabled_processors":["org.graylog.aws.processors.instancelookup.AWSInstanceNameLookupProcessor"]}'

    gl_try "ACTIVATE MCP SERVER" PUT /system/cluster_config/org.graylog.mcp.config.McpConfiguration \
        '{"enable_remote_access":true,"enable_output_schema":true,"enable_input_validation":true}'

    # Grafana: rename the default admin, set the password (built by jq, passed via environment), add Prometheus
    payload=$(jq -nc --arg login "${GRAYLOG_ADMIN}" '{name: "Evaluation Admin", login: $login}')
    GL_AUTH="admin:admin" gl_try "RECONFIGURE GRAFANA ADMIN NAME" PUT "${GRAFANA_API}/users/1" "${payload}"
    payload=$(GRAFANA_PASSWORD="${GRAYLOG_PASSWORD}" jq -nc '{password: env.GRAFANA_PASSWORD}')
    GL_AUTH="${GRAYLOG_ADMIN}:admin" gl_try "RECONFIGURE GRAFANA ADMIN PASSWORD" PUT "${GRAFANA_API}/admin/users/1/password" "${payload}"
    GL_AUTH="${GRAYLOG_ADMIN}:${GRAYLOG_PASSWORD}" gl_try "CONFIGURE PROMETHEUS DATA SOURCE IN GRAFANA" POST "${GRAFANA_API}/datasources" \
        '{"name":"prometheus","type":"prometheus","url":"http://prometheus1:9090/prometheus","access":"proxy","readOnly":false,"isDefault":true,"basicAuth":false}'

    # GeoIP: download each database once, then retry the activation until Graylog reports it
    for db_type in ASN City Country
    do
        download "${maxmind_url}/GeoLite2-${db_type}.mmdb" "${GRAYLOG_PATH}/maxmind/GeoLite2-${db_type}.mmdb" \
            || { fail "DOWNLOAD OF MAXMIND DATABASE ${db_type^^} FAILED, SKIPPING GEOIP ACTIVATION"; return 1; }
    done
    for (( attempt = 1; attempt <= RETRY_ATTEMPTS; attempt++ ))
    do
        gl_api PUT "${geoip_path}" '{"enabled":true,"enforce_graylog_schema":true,"db_vendor_type":"MAXMIND","city_db_path":"/etc/graylog/server/mmdb/GeoLite2-City.mmdb","asn_db_path":"/etc/graylog/server/mmdb/GeoLite2-ASN.mmdb","refresh_interval_unit":"DAYS","refresh_interval":14,"use_s3":false}' >/dev/null
        geoip_enabled=$(gl_api GET "${geoip_path}" | jq -r '.enabled' 2>/dev/null)
        [[ ${geoip_enabled} == "true" ]] && break
        sleep "${RETRY_INTERVAL}"
    done
    [[ ${geoip_enabled} == "true" ]] || fail "GEOIP PLUGIN NOT ENABLED AFTER ${RETRY_ATTEMPTS} ATTEMPTS"
}

configure_self_monitoring () {
    local prefix="evaluation-self-monitoring" title=${GRAYLOG_SELF_MONITORING_TITLE}
    local rule="10 - Self-Monitoring - Parser Graylog" nl=$'\n'
    local input_id profile_id index_id stream_id pipeline_id payload

    info "CONFIGURE SELF-MONITORING"
    payload=$(jq -nc --arg title "Port 5054 Beats | ${title}" \
        '{global: true, title: $title, type: "org.graylog.plugins.beats.Beats2Input", configuration: {port: 5054, number_worker_threads: 2, bind_address: "0.0.0.0"}}')
    input_id=$(gl_api POST /system/inputs "${payload}" | jq -r '.id // empty' 2>/dev/null)
    [[ -n ${input_id} ]] || { fail "COULD NOT CREATE THE SELF-MONITORING INPUT, SKIPPING SELF-MONITORING"; return 1; }

    payload=$(jq -nc --arg title "${title}" '{name: $title, description: $title, custom_field_mappings: [
        {field: "command", type: "string"}, {field: "event_severity", type: "string"},
        {field: "application_component", type: "string"}, {field: "event_received", type: "date"},
        {field: "event_source_product", type: "string"}]}')
    profile_id=$(gl_api POST /system/indices/index_sets/profiles "${payload}" | jq -r '.id // empty' 2>/dev/null)
    [[ -n ${profile_id} ]] || fail "COULD NOT CREATE THE SELF-MONITORING FIELD TYPE PROFILE, CONTINUING WITHOUT IT"

    payload=$(jq -nc --arg title "${title}" --arg prefix "${prefix}" --arg profile "${profile_id}" '{
        title: $title, description: $title, index_prefix: $prefix, shards: 1, replicas: 0,
        rotation_strategy_class: "org.graylog2.indexer.rotation.strategies.TimeBasedSizeOptimizingStrategy",
        rotation_strategy: {type: "org.graylog2.indexer.rotation.strategies.TimeBasedSizeOptimizingStrategyConfig", index_lifetime_min: "P30D", index_lifetime_max: "P90D"},
        retention_strategy_class: "org.graylog2.indexer.retention.strategies.DeletionRetentionStrategy",
        retention_strategy: {type: "org.graylog2.indexer.retention.strategies.DeletionRetentionStrategyConfig", max_number_of_indices: 20},
        data_tiering: {type: "hot_only", index_lifetime_min: "P30D", index_lifetime_max: "P90D"},
        index_analyzer: "standard", index_optimization_max_num_segments: 1, index_optimization_disabled: false,
        field_type_refresh_interval: 5000, field_type_profile: (if $profile == "" then null else $profile end),
        use_legacy_rotation: false, writable: true}')
    index_id=$(gl_api POST /system/indices/index_sets "${payload}" | jq -r '.id // empty' 2>/dev/null)
    [[ -n ${index_id} ]] || { fail "COULD NOT CREATE THE SELF-MONITORING INDEX SET, SKIPPING SELF-MONITORING"; return 1; }

    payload=$(jq -nc --arg title "${title}" --arg index "${index_id}" \
        '{entity: {title: $title, description: "Stream containing messages created by Graylog Stack", remove_matches_from_default_stream: true, matching_type: "OR", index_set_id: $index}}')
    stream_id=$(gl_api POST /streams "${payload}" | jq -r '.stream_id // empty' 2>/dev/null)
    [[ -n ${stream_id} ]] || { fail "COULD NOT CREATE THE SELF-MONITORING STREAM, SKIPPING SELF-MONITORING"; return 1; }

    payload=$(jq -nc --arg description "${prefix}-beats" --arg input "${input_id}" \
        '{field: "gl2_source_input", description: $description, type: 1, inverted: false, value: $input}')
    gl_try "CREATE SELF-MONITORING STREAM RULE" POST "/streams/${stream_id}/rules" "${payload}"

    payload=$(jq -nc --arg title "${title}" --arg source "pipeline \"${title}\"${nl}stage 10 match either${nl}end" \
        '{title: $title, description: $title, stages: [{stage: 10, rules: [], match: "EITHER"}], source: $source}')
    pipeline_id=$(gl_api POST /system/pipelines/pipeline "${payload}" | jq -r '.id // empty' 2>/dev/null)
    [[ -n ${pipeline_id} ]] || { fail "COULD NOT CREATE THE SELF-MONITORING PIPELINE"; return 1; }

    payload=$(jq -nc --arg pipeline "${pipeline_id}" --arg stream "${stream_id}" '{pipeline_id: $pipeline, stream_ids: [$stream]}')
    gl_try "CONNECT SELF-MONITORING PIPELINE TO STREAM" POST /system/pipelines/connections/to_pipeline "${payload}"

    payload=$(jq -nc --arg id "${pipeline_id}" --arg title "${title}" --arg rule "${rule}" \
        --arg source "pipeline \"${title}\"${nl}stage 10 match either${nl}rule \"${rule}\"${nl}end" \
        '{id: $id, _scope: "DEFAULT", title: $title, description: $title, source: $source, stages: [{stage: 10, match: "EITHER", rules: [$rule]}]}')
    gl_try "ADD PARSER RULE TO SELF-MONITORING PIPELINE" PUT "/system/pipelines/pipeline/${pipeline_id}" "${payload}"
}

start_all_streams () {
    local streams stream_id title failed=0

    gl_api GET /streams >/dev/null || { fail "COULD NOT READ THE LIST OF STREAMS, SKIPPING STREAM START"; return 1; }
    streams=${GL_LAST_RESPONSE}

    # Only paused streams need (and accept) a resume call; Graylog answers 400 for
    # streams that cannot be paused at all, which is fine if they are running
    while IFS=$'\t' read -r stream_id title
    do
        [[ -n ${stream_id} ]] || continue
        if GL_EXPECTED_STATUS="400" gl_api POST "/streams/${stream_id}/resume" >/dev/null \
            || [[ $(gl_api GET "/streams/${stream_id}" | jq -r '.disabled' 2>/dev/null) == "false" ]]
        then
            log info "STREAM ${title^^} IS RUNNING"
        else
            fail "STREAM ${title^^} COULD NOT BE STARTED (HTTP ${GL_LAST_STATUS:-000})"
            (( ++failed ))
        fi
    done < <(jq -r '.streams[] | select(.disabled == true) | [.id, .title] | @tsv' <<<"${streams}" 2>/dev/null)

    (( failed == 0 ))
}

# following https://go2docs.graylog.org/current/getting_in_log_data/set_up_sidecar_collectors.htm
# Graylog Sidecar on this host: package, sidecar.yml, server-side configuration
# variables and tags, service
install_graylog_sidecar () {
    local sidecar_yml="/etc/graylog/sidecar/sidecar.yml" repo_dir variable
    local -a variables=(
        '{"name":"nxlog_port_windows","description":"12148 tcp","content":"12148"}'
        '{"name":"beats_port_windows","description":"5044 tcp","content":"5044"}'
        '{"name":"beats_port_linux","description":"5045 tcp","content":"5045"}'
        '{"name":"beats_port_self","description":"5054 tcp","content":"5054"}'
        '{"name":"nxlog_path","description":"C:\\Program Files\\nxlog","content":"C:\\Program Files\\nxlog"}'
    )

    info "INSTALL GRAYLOG SIDECAR ON THIS HOST"
    if ! is_package_installed graylog-sidecar
    then
        repo_dir=$(mktemp -d) || { fail "COULD NOT CREATE A TEMPORARY FOLDER"; return 1; }
        TMP_PATHS+=("${repo_dir}")
        download "https://packages.graylog2.org/repo/packages/${GRAYLOG_SIDECAR_REPO_DEB}" "${repo_dir}/${GRAYLOG_SIDECAR_REPO_DEB}" \
            && sudo dpkg -i "${repo_dir}/${GRAYLOG_SIDECAR_REPO_DEB}" >>"${LOG_FILE}" 2>&1 \
            && apt_get update \
            && apt_get install graylog-sidecar \
            || { fail "INSTALLATION OF THE GRAYLOG SIDECAR PACKAGE FAILED"; return 1; }
    fi

    sudo test -f "${sidecar_yml}" || { fail "${sidecar_yml} NOT FOUND AFTER THE SIDECAR INSTALLATION"; return 1; }
    sudo test -e "${sidecar_yml}.bak" || sudo cp -p "${sidecar_yml}" "${sidecar_yml}.bak" || fail "COULD NOT BACK UP ${sidecar_yml}"
    # Works whether the keys are commented out or not; only the first match of each key is changed
    sudo sed -E -i \
        -e "0,/^#?[[:space:]]*server_url:/ s|^#?[[:space:]]*server_url:.*|server_url: \"$(sed_escape "${GRAYLOG_API}")/\"|" \
        -e "0,/^#?[[:space:]]*server_api_token:/ s|^#?[[:space:]]*server_api_token:.*|server_api_token: \"${GRAYLOG_SIDECAR_TOKEN}\"|" \
        -e "/^[[:space:]]*-[[:space:]]*default[[:space:]]*$/d" \
        -e "0,/^#?[[:space:]]*tags:/ s|^#?[[:space:]]*tags:.*|tags: [\"${GRAYLOG_SIDECAR_TAG}\"]|" \
        "${sidecar_yml}" \
        && sudo grep -qF "server_api_token: \"${GRAYLOG_SIDECAR_TOKEN}\"" "${sidecar_yml}" \
        || { fail "COULD NOT CONFIGURE ${sidecar_yml}"; return 1; }
    sudo chmod 0600 "${sidecar_yml}" || fail "COULD NOT RESTRICT THE PERMISSIONS OF ${sidecar_yml}"

    for variable in "${variables[@]}"
    do
        gl_try "CREATE SIDECAR CONFIGURATION VARIABLE $(jq -r '.name' <<<"${variable}")" \
            POST /sidecar/configuration_variables "${variable}"
    done
    # The self-monitoring configurations come with the content packs and use the variables above
    tag_sidecar_configurations "^my-self-" "${GRAYLOG_SIDECAR_TAG}"

    if ! systemctl cat graylog-sidecar.service >/dev/null 2>&1
    then
        sudo graylog-sidecar -service install >>"${LOG_FILE}" 2>&1 || { fail "COULD NOT INSTALL THE GRAYLOG SIDECAR SERVICE"; return 1; }
    fi
    sudo systemctl enable graylog-sidecar.service >>"${LOG_FILE}" 2>&1 \
        && sudo systemctl restart graylog-sidecar.service >>"${LOG_FILE}" 2>&1 \
        && systemctl is-active --quiet graylog-sidecar.service \
        || { fail "GRAYLOG SIDECAR IS NOT RUNNING (CHECK: sudo journalctl -u graylog-sidecar)"; return 1; }
}

# following https://go2docs.graylog.org/current/getting_in_log_data/install_graylog_collector.htm
# Graylog Collector on this host: ingest settings, fleet with journald source,
# package, enrollment, service. All API calls use session authentication only. The collector enrolls through the local nginx
# (OpAMP at /v1/opamp) and sends its data to ${GRAYLOG_FQDN}:${GRAYLOG_COLLECTOR_PORT}, which is published directly
# on graylog1 (not through nginx), so Graylog sees the real client address as message source.
install_graylog_collector () {
    local collector_deb repo_dir fleet_id attempt online=0
    local GL_AUTH=""   # no token authentication in this function, see use_session_auth

    info "INSTALL GRAYLOG COLLECTOR ON THIS HOST"
    use_session_auth || return 1
    configure_collector_ingest || return 1
    collector_fleet "${GRAYLOG_COLLECTOR_FLEET_HOST}" "Graylog Collector on the evaluation host itself" \
        '{"name":"Host Journal","description":"systemd journal of the Graylog evaluation host","enabled":true,"config":{"type":"journald","priority":"INFO"}}' \
        || return 1
    fleet_id=${COLLECTOR_FLEET_ID}

    if ! is_package_installed graylog-collector
    then
        collector_deb="graylog-collector_${GRAYLOG_COLLECTOR_VERSION}-1_$(dpkg --print-architecture).deb"
        repo_dir=$(mktemp -d) || { fail "COULD NOT CREATE A TEMPORARY FOLDER"; return 1; }
        TMP_PATHS+=("${repo_dir}")
        download_collector_asset "${collector_deb}" "${repo_dir}/${collector_deb}" \
            && apt_get install "${repo_dir}/${collector_deb}" \
            || { fail "INSTALLATION OF THE GRAYLOG COLLECTOR PACKAGE FAILED"; return 1; }
    fi

    # Short-lived, single-purpose token; the service enrolls itself on first start, as its own
    # user, so the state in /var/lib/graylog-collector gets the right owner
    create_enrollment_token "${fleet_id}" "evaluation-host-$(hostname -s)" "PT1H" || return 1
    ( umask 077 && printf 'GLC_SERVER__AUTH__ENROLLMENT_ENDPOINT=%s\nGLC_SERVER__AUTH__ENROLLMENT_TOKEN=%s\n' \
        "http://localhost" "${COLLECTOR_ENROLLMENT_TOKEN}" | sudo tee "${GRAYLOG_COLLECTOR_ENV}" >/dev/null ) \
        && sudo chmod 0600 "${GRAYLOG_COLLECTOR_ENV}" \
        || { fail "COULD NOT WRITE ${GRAYLOG_COLLECTOR_ENV}"; return 1; }
    COLLECTOR_ENROLLMENT_TOKEN=""

    sudo systemctl enable graylog-collector.service >>"${LOG_FILE}" 2>&1 \
        && sudo systemctl restart graylog-collector.service >>"${LOG_FILE}" 2>&1 \
        || { fail "GRAYLOG COLLECTOR COULD NOT BE STARTED (CHECK: sudo journalctl -u graylog-collector)"; return 1; }

    for (( attempt = 1; attempt <= RETRY_ATTEMPTS; attempt++ ))
    do
        online=$(gl_api GET "/collectors?per_page=500" | jq -r --arg fleet "${fleet_id}" \
            '[.elements[]? | select(.fleet_id == $fleet and .status == "online")] | length' 2>/dev/null)
        (( ${online:-0} > 0 )) && break
        info "WAIT FOR THE GRAYLOG COLLECTOR TO CHECK IN (${attempt}/${RETRY_ATTEMPTS})"
        sleep "${RETRY_INTERVAL}"
    done
    # Without check-in the token stays, so a restart within the hour can still enroll
    (( ${online:-0} > 0 )) || { fail "GRAYLOG COLLECTOR DID NOT CHECK IN (CHECK: sudo tail /var/lib/graylog-collector/logs/supervisor.log)"; return 1; }

    # Enrolled: the collector now authenticates with its own certificate
    sudo sed -i '/^GLC_SERVER__AUTH__ENROLLMENT_TOKEN=/d' "${GRAYLOG_COLLECTOR_ENV}" \
        || fail "COULD NOT REMOVE THE ENROLLMENT TOKEN FROM ${GRAYLOG_COLLECTOR_ENV}"
    log info "GRAYLOG COLLECTOR ENROLLED IN FLEET ${GRAYLOG_COLLECTOR_FLEET_HOST^^}"
}

# Windows package in ${GRAYLOG_SOURCES}/Graylog_Sidecar (SMB share "Graylog Useful Sources"):
# Sidecar MSI, Beats standalone binaries, NXLog CE MSI (SHA-256 verified, reference copy in
# NXLog_CommunityEdition), a ready-to-use sidecar.yml, _install.cmd/_uninstall.cmd (repository).
# Missing Beats or NXLog do not stop the package; the step then reports "DONE WITH ERRORS".
create_windows_sidecar_package () {
    local target="${GRAYLOG_SOURCES}/Graylog_Sidecar"
    local sidecar_msi="graylog-sidecar-${GRAYLOG_SIDECAR_VERSION}-1.msi"
    local sidecar_yml="${target}/sidecar.yml" beat package tags="" tag
    local nxlog_folder="${GRAYLOG_SOURCES}/NXLog_CommunityEdition" nxlog_dir nxlog_package nxlog_msi nxlog_entry
    local nxlog_source="" nxlog_readme nxlog_status

    info "CREATE WINDOWS PACKAGE FOR GRAYLOG SIDECAR"
    nxlog_dir=$(mktemp -d) || { fail "COULD NOT CREATE A TEMPORARY FOLDER"; return 1; }
    TMP_PATHS+=("${nxlog_dir}")
    nxlog_package="${nxlog_dir}/nxlog.nupkg"
    nxlog_msi="${nxlog_dir}/${NXLOG_MSI}"

    download "https://github.com/Graylog2/collector-sidecar/releases/download/${GRAYLOG_SIDECAR_VERSION}/${sidecar_msi}" "${target}/${sidecar_msi}" \
        && download "https://raw.githubusercontent.com/Graylog2/collector-sidecar/${GRAYLOG_SIDECAR_VERSION}/sidecar-windows-msi-example.yml.template" \
            "${target}/sidecar-example.yml" \
        || { fail "DOWNLOAD OF GRAYLOG SIDECAR FOR WINDOWS FAILED"; return 1; }

    # Beats standalone replace the OSS binaries shipped with the Sidecar MSI
    for beat in filebeat winlogbeat
    do
        package="${beat}-${BEATS_VERSION}-windows-x86_64"
        if download "https://artifacts.elastic.co/downloads/beats/${beat}/${package}.zip" "${GRAYLOG_SOURCES}/${beat^}_Standalone/${package}.zip" \
            && download "https://artifacts.elastic.co/downloads/beats/${beat}/${package}.msi" "${GRAYLOG_SOURCES}/${beat^}_Standalone/${package}.msi" \
            && sudo unzip -joq "${GRAYLOG_SOURCES}/${beat^}_Standalone/${package}.zip" "*/${beat}.exe" -d "${GRAYLOG_SOURCES}/${beat^}_Standalone" \
            && sudo cp "${GRAYLOG_SOURCES}/${beat^}_Standalone/${beat}.exe" "${target}/"
        then
            sudo rm -f "${GRAYLOG_SOURCES}/${beat^}_Standalone/${package}.zip"
        else
            fail "DOWNLOAD OF ${beat^^} STANDALONE FOR WINDOWS FAILED, THE PACKAGE USES THE BINARY SHIPPED WITH THE SIDECAR"
        fi
    done

    # NXLog CE: copied to NXLog_CommunityEdition (reference copy, README.txt) and next to the
    # Sidecar MSI, so that _install.cmd installs it together with the Sidecar. NXLog offers no
    # unauthenticated download; sources, in this order, until one delivers an MSI with the
    # expected SHA-256:
    #   1. Chocolatey package (a zip file): the MSI entry is matched case-insensitive and with
    #      either path separator, as packaging tools store it differently
    #   2. the MSI from the package's source repository (pinned commit)
    # NXLog_CommunityEdition always gets a README.txt: with the result, or manual instructions.
    # Source 1: Chocolatey package
    if download "${NXLOG_PACKAGE_URL}" "${nxlog_package}" 0644
    then
        if ! unzip -tq "${nxlog_package}" >/dev/null 2>&1
        then
            # e.g. an HTML page of a CDN or proxy instead of the package
            log err "CHOCOLATEY DID NOT RETURN A PACKAGE: $(file -b "${nxlog_package}" 2>/dev/null | cut -c 1-80), STARTS WITH: $(head -c 120 "${nxlog_package}" | tr -c '[:print:]' ' ')"
        else
            nxlog_entry=$(unzip -Z1 "${nxlog_package}" 2>/dev/null | grep -iE "(^|[/\\])${NXLOG_MSI//./\\.}\$" | head -n 1)
            if [[ -z ${nxlog_entry} ]]
            then
                log err "NO ${NXLOG_MSI} IN THE CHOCOLATEY PACKAGE (ENTRIES: $(unzip -Z1 "${nxlog_package}" 2>/dev/null | tr '\n' ' '))"
            # Wildcard and -C (ignore case): matches the entry with either path separator and any
            # case, as packaging tools store it differently (e.g. tools\nxlog-ce-....msi)
            elif unzip -C -p "${nxlog_package}" "*${NXLOG_MSI}" >"${nxlog_msi}" 2>>"${LOG_FILE}" && [[ -s ${nxlog_msi} ]]
            then
                log info "EXTRACTED '${nxlog_entry}' FROM THE CHOCOLATEY PACKAGE"
                if sha256sum --quiet -c <<<"${NXLOG_MSI_SHA256}  ${nxlog_msi}" >>"${LOG_FILE}" 2>&1
                then
                    nxlog_source=${NXLOG_PACKAGE_URL}
                else
                    log err "CHECKSUM MISMATCH FOR ${NXLOG_MSI} FROM CHOCOLATEY (EXPECTED ${NXLOG_MSI_SHA256}, GOT $(sha256sum "${nxlog_msi}" | cut -d ' ' -f 1))"
                fi
            else
                log err "COULD NOT EXTRACT '${nxlog_entry}' FROM THE CHOCOLATEY PACKAGE"
            fi
        fi
    fi

    # Source 2: package source repository (download verifies the SHA-256 itself)
    if [[ -z ${nxlog_source} ]]
    then
        log warning "CHOCOLATEY DID NOT DELIVER A VERIFIED ${NXLOG_MSI}, TRYING ${NXLOG_MIRROR_URL}"
        rm -f "${nxlog_msi}"
        download "${NXLOG_MIRROR_URL}" "${nxlog_msi}" 0644 "${NXLOG_MSI_SHA256}" && nxlog_source=${NXLOG_MIRROR_URL}
    fi

    nxlog_readme="${nxlog_folder}/README.txt"
    if [[ -n ${nxlog_source} ]]
    then
        log info "SHA-256 OF ${NXLOG_MSI} VERIFIED (SOURCE: ${nxlog_source})"
        if sudo install -m 0644 "${nxlog_msi}" "${nxlog_folder}/${NXLOG_MSI}" \
            && sudo install -m 0644 "${nxlog_msi}" "${target}/${NXLOG_MSI}"
        then
            log info "${NXLOG_MSI} COPIED TO ${nxlog_folder} AND ${target}"
            nxlog_status="Included: ${NXLOG_MSI}, downloaded from ${nxlog_source}"
        else
            fail "COULD NOT COPY ${NXLOG_MSI} TO ${nxlog_folder} AND ${target}"
            nxlog_source=""
        fi
    fi
    if [[ -z ${nxlog_source} ]]
    then
        nxlog_status="NOT INCLUDED - the automatic download failed (details: journalctl -t ${LOG_TAG} | grep -i nxlog).
Download ${NXLOG_MSI} from https://nxlog.co/downloads/nxlog-ce#nxlog-community-edition,
check its SHA-256 (${NXLOG_MSI_SHA256}) and copy it into this folder and into Graylog_Sidecar."
    fi

    printf '%s\n' "NXLog Community Edition ${NXLOG_VERSION} for Windows" \
        "" \
        "${nxlog_status}" \
        "" \
        "SHA-256: ${NXLOG_MSI_SHA256}" \
        "Vendor:  https://nxlog.co/downloads/nxlog-ce#nxlog-community-edition" \
        "Graylog: https://docs.nxlog.co/integrate/graylog.html" \
        "" \
        "The MSI in the Graylog_Sidecar folder is installed by its _install.cmd together with" \
        "the Sidecar, which then runs NXLog (tag 'nxlog' in sidecar.yml)." \
        | sudo tee "${nxlog_readme}" >/dev/null && to_crlf "${nxlog_readme}" \
        || fail "COULD NOT WRITE ${nxlog_readme}"

    if [[ -z ${nxlog_source} ]]
    then
        fail "NXLOG CE ${NXLOG_VERSION} COULD NOT BE DOWNLOADED FROM ANY SOURCE, THE SIDECAR PACKAGE COMES WITHOUT IT (SEE ${nxlog_readme})"
    fi

    # Graylog URL, Sidecar token, vendor paths, evaluation tags; the evaluation
    # certificate is self-signed, so TLS verification is disabled
    for tag in "${GRAYLOG_SIDECAR_WINDOWS_TAGS[@]}"
    do
        tags+="\\n  - ${tag}"
    done
    tags+='\n  #- sysmon # Sysmon from Sysinternals\n  #- nxlog  # NXLog instead of Beats\n  #- adds   # Active Directory Domain Controller\n  #- dns    # Domain Name Server'
    ( umask 077 && sudo sed \
        -e "s|^server_url:.*|server_url: \"https://$(sed_escape "${GRAYLOG_FQDN}")/api/\"|" \
        -e "s|^server_api_token:.*|server_api_token: \"${GRAYLOG_SIDECAR_TOKEN}\"|" \
        -e "s|%%BRAND_VENDOR_NAME%%|Graylog|g" \
        -e "s|^tls_skip_verify:.*|tls_skip_verify: true|" \
        -e "s|^tags: \[\]|tags:${tags}|" \
        "${target}/sidecar-example.yml" | sudo tee "${sidecar_yml}" >/dev/null ) \
        && sudo grep -qF "server_api_token: \"${GRAYLOG_SIDECAR_TOKEN}\"" "${sidecar_yml}" \
        || { fail "COULD NOT CREATE ${sidecar_yml}"; return 1; }
    sudo chmod 0600 "${sidecar_yml}" || fail "COULD NOT RESTRICT THE PERMISSIONS OF ${sidecar_yml}"

    # Only required until https://github.com/Graylog2/graylog2-server/issues/24398 is resolved
    tag_sidecar_configurations "my-windows" "evaluation"
    to_crlf "${sidecar_yml}" "${target}/sidecar-example.yml"

    # Only a missing Sidecar MSI or sidecar.yml fails the step (see the early returns). Missing
    # optional parts (Beats, NXLog, tags) are recorded by fail(), so the step reports "DONE WITH
    # n ERROR(S)" and the summary at the end of the run lists them.
    log info "WINDOWS SIDECAR PACKAGE READY IN ${target}"
    return 0
}

# Windows package in ${GRAYLOG_SOURCES}/Graylog_Collector (SMB share "Graylog Useful Sources"):
# Collector MSI (SHA-256 verified), enrollment settings for a dedicated Windows fleet with
# a Windows Event Log source, _install.cmd/_uninstall.cmd (repository)
create_windows_collector_package () {
    local target="${GRAYLOG_SOURCES}/Graylog_Collector"
    local collector_msi="graylog-collector-${GRAYLOG_COLLECTOR_VERSION}.msi"
    local enrollment_file="${target}/collector-enrollment.conf"
    local GL_AUTH=""   # no token authentication in this function, see use_session_auth

    info "CREATE WINDOWS PACKAGE FOR GRAYLOG COLLECTOR"
    download_collector_asset "${collector_msi}" "${target}/${collector_msi}" \
        || { fail "DOWNLOAD OF GRAYLOG COLLECTOR FOR WINDOWS FAILED"; return 1; }

    use_session_auth || return 1
    configure_collector_ingest || return 1
    collector_fleet "${GRAYLOG_COLLECTOR_FLEET_WINDOWS}" "Windows systems enrolled with the evaluation package" \
        '{"name":"Windows Event Log","description":"Default Windows event log channels","enabled":true,"config":{"type":"windows_event_log","include_default_channels":true}}' \
        || return 1
    # Re-usable for all Windows hosts of the evaluation until it expires
    create_enrollment_token "${COLLECTOR_FLEET_ID}" "evaluation-windows-package" "${GRAYLOG_COLLECTOR_WINDOWS_TOKEN_TTL}" || return 1

    # Read by _install.cmd (KEY=VALUE); ENROLLINSECURETLS=true because the evaluation
    # certificate is self-signed - empty it once a trusted certificate is in place
    ( umask 077 && printf '%s\n' \
        "# Graylog Collector enrollment settings, created $(date -u '+%F %T') UTC" \
        "# The token is valid for ${GRAYLOG_COLLECTOR_WINDOWS_TOKEN_TTL} and enrolls into the fleet '${GRAYLOG_COLLECTOR_FLEET_WINDOWS}'" \
        "ENROLLENDPOINT=https://${GRAYLOG_FQDN}" \
        "ENROLLTOKEN=${COLLECTOR_ENROLLMENT_TOKEN}" \
        "ENROLLINSECURETLS=true" | sudo tee "${enrollment_file}" >/dev/null ) \
        && sudo chmod 0600 "${enrollment_file}" \
        || { fail "COULD NOT WRITE ${enrollment_file}"; return 1; }
    COLLECTOR_ENROLLMENT_TOKEN=""

    to_crlf "${enrollment_file}"
}

# Asset import: role with the asset permissions only, a Graylog service account with that role,
# an API token for it, and Import-Assets configured with URL (http://localhost) and token. The
# cron job is added by the post-installation once Graylog Security is licensed (see
# schedule_asset_import): without the license the asset API does not exist.
configure_asset_import () {
    local script=${GRAYLOG_ASSET_IMPORT_SCRIPT} folder role_path payload password token new_script line

    info "CONFIGURE THE ASSET IMPORT"
    sudo test -f "${script}" || { fail "${script} NOT FOUND (MISSING IN THE REPOSITORY?)"; return 1; }

    # The script runs as root and checks that nobody else can change it: the script must be
    # root:root 0700, every folder above it root-owned and not writable by group/others
    sudo chown root:root "${script}" && sudo chmod 0700 "${script}" \
        || { fail "COULD NOT RESTRICT ${script} TO ROOT"; return 1; }
    folder=$(dirname "${script}")
    while [[ ${folder} != "/" ]]
    do
        [[ $(stat -c %u "${folder}") == "0" ]] || { fail "${folder} IS NOT OWNED BY ROOT, IMPORT-ASSETS WOULD REFUSE TO RUN"; return 1; }
        sudo chmod go-w "${folder}" || { fail "COULD NOT REMOVE GROUP/OTHER WRITE PERMISSION FROM ${folder}"; return 1; }
        folder=$(dirname "${folder}")
    done
    log info "PERMISSIONS OF ${script} AND ITS FOLDERS MEET THE SCRIPT'S CHECKS"

    # Role: created, or reset to exactly these permissions if it already exists
    role_path="/roles/$(jq -rn --arg name "${GRAYLOG_ASSET_IMPORT_ROLE}" '$name | @uri')"
    payload=$(jq -nc --arg name "${GRAYLOG_ASSET_IMPORT_ROLE}" \
        --arg description "Create, update and delete assets (service account ${GRAYLOG_ASSET_IMPORT_USER}, Import-Assets)" \
        '{name: $name, description: $description, permissions: $ARGS.positional, read_only: false}' \
        --args "${GRAYLOG_ASSET_IMPORT_PERMISSIONS[@]}")
    if GL_EXPECTED_STATUS="404" gl_api GET "${role_path}" >/dev/null
    then
        gl_try "RESET ROLE ${GRAYLOG_ASSET_IMPORT_ROLE^^} TO ${GRAYLOG_ASSET_IMPORT_PERMISSIONS[*]}" PUT "${role_path}" "${payload}" || return 1
    elif [[ ${GL_LAST_STATUS} == "404" ]]
    then
        gl_try "CREATE ROLE ${GRAYLOG_ASSET_IMPORT_ROLE^^} (${GRAYLOG_ASSET_IMPORT_PERMISSIONS[*]})" POST /roles "${payload}" || return 1
    else
        fail "COULD NOT CHECK FOR ROLE ${GRAYLOG_ASSET_IMPORT_ROLE^^} (HTTP ${GL_LAST_STATUS:-000})"
        return 1
    fi

    # Service account: no interactive login; the random password is required by the API,
    # but never stored - the account is only used through its API token
    if GL_EXPECTED_STATUS="404" gl_api GET "/users/${GRAYLOG_ASSET_IMPORT_USER}" >/dev/null
    then
        log info "SERVICE ACCOUNT ${GRAYLOG_ASSET_IMPORT_USER^^} EXISTS, KEEPING IT"
    elif [[ ${GL_LAST_STATUS} == "404" ]]
    then
        password=$(pwgen -s -c -n -y 40 1) || { fail "COULD NOT GENERATE A PASSWORD FOR THE SERVICE ACCOUNT"; return 1; }
        payload=$(GL_SERVICE_PASSWORD="${password}" jq -nc --arg username "${GRAYLOG_ASSET_IMPORT_USER}" \
            --arg email "${GRAYLOG_ASSET_IMPORT_USER}@${GRAYLOG_FQDN}" --arg role "${GRAYLOG_ASSET_IMPORT_ROLE}" \
            '{username: $username, password: env.GL_SERVICE_PASSWORD, email: $email, first_name: "Asset",
              last_name: "Import", roles: [$role], permissions: [], service_account: true}')
        unset password
        gl_try "CREATE SERVICE ACCOUNT ${GRAYLOG_ASSET_IMPORT_USER^^} (ROLE: ${GRAYLOG_ASSET_IMPORT_ROLE})" POST /users "${payload}" || return 1
    else
        fail "COULD NOT CHECK FOR SERVICE ACCOUNT ${GRAYLOG_ASSET_IMPORT_USER^^} (HTTP ${GL_LAST_STATUS:-000})"
        return 1
    fi

    token=$(create_user_token "${GRAYLOG_ASSET_IMPORT_USER}" "${GRAYLOG_ASSET_IMPORT_TOKEN_DAYS}") \
        || { fail "COULD NOT CREATE AN API TOKEN FOR ${GRAYLOG_ASSET_IMPORT_USER^^}"; return 1; }

    # Write URL and token into the CFG_ block. The script runs on this host and talks to Graylog
    # through the local nginx (port 80, no TLS, no proxy). The token only passes through
    # printf (a shell builtin) and a pipe, so it never appears on a command line.
    new_script="${script}.new"
    sudo cat -- "${script}" | while IFS= read -r line || [[ -n ${line} ]]
    do
        case ${line} in
            CFG_GRAYLOG_URL=*)   printf 'CFG_GRAYLOG_URL="http://localhost"   # set by the Graylog installer\n' ;;
            CFG_GRAYLOG_TOKEN=*) printf 'CFG_GRAYLOG_TOKEN="%s"   # service account %s, set by the Graylog installer\n' "${token}" "${GRAYLOG_ASSET_IMPORT_USER}" ;;
            *)                   printf '%s\n' "${line}" ;;
        esac
    done | ( umask 077 && sudo tee "${new_script}" >/dev/null )
    unset token

    if [[ $(sudo grep -c -e '^CFG_GRAYLOG_TOKEN="CHANGE_ME"' -e '^CFG_GRAYLOG_TOKEN=""' "${new_script}") != "0" ]] \
        || ! sudo grep -qxF 'CFG_GRAYLOG_URL="http://localhost"   # set by the Graylog installer' "${new_script}" \
        || ! sudo bash -n "${new_script}" 2>>"${LOG_FILE}"
    then
        sudo rm -f -- "${new_script}"
        fail "COULD NOT WRITE URL AND TOKEN INTO ${script} (CFG_ BLOCK MISSING OR CHANGED?)"
        return 1
    fi
    sudo chown root:root "${new_script}" && sudo chmod 0700 "${new_script}" && sudo mv -f -- "${new_script}" "${script}" \
        || { sudo rm -f -- "${new_script}"; fail "COULD NOT REPLACE ${script}"; return 1; }

    log info "IMPORT-ASSETS CONFIGURED: URL http://localhost, TOKEN OF ${GRAYLOG_ASSET_IMPORT_USER^^} (VALID ${GRAYLOG_ASSET_IMPORT_TOKEN_DAYS} DAYS)"
}

finish_installation () {
    local cluster_id marker="# graylog-installer: helper scripts"

    if ! sudo grep -qF "${marker}" /etc/bash.bashrc
    then
        # shellcheck disable=SC2016 # $PATH must be written literally
        printf '\n%s\nexport PATH="$PATH:%s"\nbind "set completion-ignore-case on" 2>/dev/null\n' "${marker}" "${GRAYLOG_PATH}/scripts" \
            | sudo tee -a /etc/bash.bashrc >/dev/null || fail "COULD NOT ADD THE HELPER SCRIPTS TO PATH IN /etc/bash.bashrc"
    fi

    if [[ -f ${HOME}/graylog-cluster.sh ]]
    then
        log info "RUN ${HOME}/graylog-cluster.sh"
        bash "${HOME}/graylog-cluster.sh" || fail "${HOME}/graylog-cluster.sh FAILED"
    fi

    ( umask 077 && printf '  ADMINUSER: "%s"\n  PASSWORD: "%s"\n' "${GRAYLOG_ADMIN}" "${GRAYLOG_PASSWORD}" \
        | sudo tee "${GRAYLOG_CREDENTIALS_FILE}" >/dev/null ) \
        && sudo chown "root:${INSTALL_GROUP}" "${GRAYLOG_CREDENTIALS_FILE}" \
        && sudo chmod 0640 "${GRAYLOG_CREDENTIALS_FILE}" \
        || fail "COULD NOT WRITE ${GRAYLOG_CREDENTIALS_FILE} - NOTE YOUR CREDENTIALS (ADMIN USER: ${GRAYLOG_ADMIN})"

    # Hand over to the hourly post-installation task
    ( umask 077 && echo "${GRAYLOG_ADMIN_TOKEN}" | sudo tee "${GRAYLOG_TOKEN_FILE}" >/dev/null ) \
        && sudo chmod 0600 "${GRAYLOG_TOKEN_FILE}" \
        || die "COULD NOT STORE THE ADMIN TOKEN"
    if [[ -f ${GRAYLOG_PATH}/scripts/Create-ConfigurationDump ]]
    then
        sudo install -m 0755 "${GRAYLOG_PATH}/scripts/Create-ConfigurationDump" /etc/cron.daily/ \
            || fail "COULD NOT REGISTER THE DAILY CONFIGURATION DUMP"
    fi
    sudo install -m 0755 "${SCRIPT_PATH}" "${GRAYLOG_CRON_SCRIPT}" || die "COULD NOT REGISTER THE POST-INSTALLATION TASK"
    write_state "completed" || die "COULD NOT WRITE ${GRAYLOG_STATE_FILE}"
    INSTALL_PHASE=""

    cluster_id=$(curl -s --noproxy '*' --max-time 10 "${GRAYLOG_API}" | jq -r '.cluster_id // empty' 2>/dev/null)
    [[ -n ${cluster_id} ]] || fail "COULD NOT READ THE CLUSTER-ID - CHECK IT UNDER System > Overview"
    log info "CLUSTER-ID: ${cluster_id^^}"

    cat <<EOF

[INFO] - ${C_BLUE}GRAYLOG IS NOW READY FOR TESTING${C_RESET}

[INFO] - SYSTEM URL:            ${C_YELLOW}https://${GRAYLOG_FQDN}${C_RESET}
[INFO] - WINDOWS ACCESS (SMB):  ${C_GREEN}\\\\${GRAYLOG_FQDN}${C_RESET}
[INFO] - WINDOWS PACKAGES:      Graylog Useful Sources\\Graylog_Sidecar\\_install.cmd
                                Graylog Useful Sources\\Graylog_Collector\\_install.cmd
[INFO] - CREDENTIALS STORED IN: ${GRAYLOG_CREDENTIALS_FILE}
[INFO] - CONFIGURATION:         ${GRAYLOG_SERVER_ENV}

       ********************************************************
       *                                                      *
       * CLUSTER-ID: ${C_RED}$(printf '%-40s' "${cluster_id^^}")${C_RESET} *
       *                                                      *
       ********************************************************

[INFO] - THE GRAYLOG STACK RESTARTS AFTER YOU ADDED THE LICENSE
[INFO] - NOW IT'S UP TO YOU PREPARING YOUR LOG SOURCES
EOF
}

restore_system () {
    log warning "INSTALLATION STATE '$(cat "${GRAYLOG_STATE_FILE}" 2>/dev/null)': A PREVIOUS INSTALLATION DID NOT FINISH"
    warn "A PREVIOUS GRAYLOG INSTALLATION DID NOT FINISH - ITS TRACES WILL BE DELETED"
    warn "START THE INSTALLATION AGAIN AFTERWARDS"
    [[ -t 0 ]] || die "THE RESET MUST BE CONFIRMED INTERACTIVELY - RUN THIS SCRIPT FROM A TERMINAL"
    [[ -x ${GRAYLOG_RESET_SCRIPT} ]] || die "RESET SCRIPT ${GRAYLOG_RESET_SCRIPT} NOT FOUND - PLEASE RESTORE YOUR VM SNAPSHOT"
    log info "HANDING OVER TO ${GRAYLOG_RESET_SCRIPT} (LOGS WITH TAG GRAYLOG-HELPER)"
    exec "${GRAYLOG_RESET_SCRIPT}" "${GRAYLOG_PATH}"
}

prepare_installation_folder () {
    sudo mkdir -p "${GRAYLOG_PATH}" || { log err "COULD NOT CREATE ${GRAYLOG_PATH}"; return 1; }
    write_state "started" || return 1
    INSTALL_PHASE="install"
    log info "INSTALLATION FOLDER ${GRAYLOG_PATH} READY"
}

# Tokens are created in subshells (command substitution), so the globals are set here
create_api_tokens () {
    GRAYLOG_ADMIN_TOKEN=$(create_user_token "${GRAYLOG_ADMIN}" 14) || return 1
    GRAYLOG_SIDECAR_TOKEN=$(create_user_token "${GRAYLOG_SIDECAR_USER}" 730) || return 1
    GL_AUTH="${GRAYLOG_ADMIN_TOKEN}:token"
    log info "API TOKENS FOR ${GRAYLOG_ADMIN^^} AND ${GRAYLOG_SIDECAR_USER^^} READY"
}

run_installation () {
    log info "BASE INSTALLATION STARTED BY ${INSTALL_USER^^} (INSTALLER VERSION ${GRAYLOG_VERSION})"
    [[ -t 1 ]] && clear
    run_step --fatal "CHECK PREREQUISITES" check_prerequisites

    # Keep the sudo timestamp alive while the script runs
    ( while kill -0 "$$" 2>/dev/null; do sudo -n true; sleep 60; done ) >/dev/null 2>&1 &
    KEEPALIVE_PID=$!

    run_step --fatal "UPDATE SYSTEM" update_system
    run_step --fatal "READ USER INPUT" read_user_input
    run_step --fatal "PREPARE INSTALLATION FOLDER" prepare_installation_folder
    run_step --fatal "INSTALL DOCKER" install_docker
    run_step --fatal "INSTALL GRAYLOG STACK" install_graylog_stack
    run_step --fatal "INITIALIZE DATA NODES" initialize_datanodes
    run_step --fatal "WAIT FOR GRAYLOG" wait_for_graylog
    run_step --fatal "CREATE API TOKENS" create_api_tokens

    run_step "CONFIGURE GRAYLOG" configure_graylog

    # The leader installs the content packs from /etc/graylog/server/contentpacks on startup
    run_step --fatal "RESTART LEADER FOR CONTENT PACKS" restart_containers "graylog1"
    run_step --fatal "WAIT FOR GRAYLOG AFTER RESTART" wait_for_graylog

    run_step "CONFIGURE SELF-MONITORING" configure_self_monitoring
    run_step "START ALL STREAMS" start_all_streams
    run_step "INSTALL GRAYLOG SIDECAR ON HOST" install_graylog_sidecar
    run_step "INSTALL GRAYLOG COLLECTOR ON HOST" install_graylog_collector
    run_step "CREATE WINDOWS SIDECAR PACKAGE" create_windows_sidecar_package
    run_step "CREATE WINDOWS COLLECTOR PACKAGE" create_windows_collector_package
    run_step "CONFIGURE ASSET IMPORT" configure_asset_import

    run_step --fatal "FINISH INSTALLATION" finish_installation
    run_step "REMOVE INSTALLER" remove_script
    log info "BASE INSTALLATION FINISHED WITH ${#FAILED_ACTIONS[@]} NON-FATAL ERROR(S), WAITING FOR THE LICENSE"
}

###############################################################################
#
# Post-installation steps (run hourly by cron until the licenses are in place)

# require_license enterprise|security - exits (retry with the next cron run) unless the license is active
require_license () {
    local status

    if ! status=$(gl_api GET /plugins/org.graylog.plugins.license/licenses/status)
    then
        log warning "COULD NOT CHECK THE ${1^^} LICENSE, RETRYING WITH THE NEXT RUN"
        exit 0
    fi
    if ! jq -e --arg subject "/license/${1}" '[.[] | .[]? | objects] | any(.active == true and .license.subject == $subject)' \
        <<<"${status}" >/dev/null 2>&1
    then
        log info "WAIT FOR THE ${1^^} LICENSE"
        exit 0
    fi
    log info "${1^^} LICENSE IS ACTIVE"
}

configure_enterprise () {
    local input input_id archive_backend warm_tier template backend payload retention
    local illuminate_processing='["7b319ad0-352c-48b9-b7d9-877fc1720164","core-gim-enforcement","fortigate-content-pack","illuminate-linux-auditbeat","0137f1f8-1a6e-449b-a46c-6bb37f2f0c53","3f3c1eea-200a-4381-83ae-aadd5d6a0d6e","illuminate-o365","5551b8a8-6459-446f-9ea8-63368bb39414","illuminate-defender","b1f235ed-f185-43af-b5d1-d3fb37f217a1","2e6cedfb-21f9-485f-8bdc-326349651b0f","windows-security","c3c902ad-9113-439e-b92b-5cd4bfa26696","d1aea731-2b18-4e47-9366-c526641f6dbd"]'
    # FIXME: "b95c89b7-36e1-43b6-9714-b6b25e7cec04e" is not a valid UUID (13 characters in the
    #        last group) - please verify this pack id against the Illuminate bundle.
    local illuminate_spotlight='["cbfc3ae6-6a59-4841-a691-ea6db41b62d0","d01d7647-99a5-4914-b417-ca5cd1e37196","085d8f0e-2bee-44b2-b040-d7a11a1da2fe","90e37be0-d112-44f8-afe7-eadcafbe4ba3","557d2945-8d6d-445b-ae5e-9388ee89f128","61d75c3e-3551-4b97-bbb5-ea8181472cb0","a2750c63-fb7c-4ff6-b10b-32171a2c96e9","4e3ba1a6-7400-40d1-b7f8-efa44bc5bfeb","3e40d288-5794-44e9-88b4-b590de3514b8","977b3617-be58-4f6c-9db6-06f72dbab306","e1629dcb-6419-4d73-b4a8-577f01278f35","f39f9b0d-c24b-42f2-982b-839441ef3c27","237e73a4-678b-4b9a-87ac-ff2f86e34563","a60c3607-a25a-4b5c-a565-94b6944f850b","b95c89b7-36e1-43b6-9714-b6b25e7cec04e","9f195288-9709-4f87-b2ec-e53cf94965dd"]'
    local -a inputs=(
        '{"global":true,"title":"Port 5140 UDP Syslog | Evaluation Input","type":"org.graylog2.inputs.syslog.udp.SyslogUDPInput","configuration":{"port":5140,"number_worker_threads":2,"bind_address":"0.0.0.0"}}'
        '{"global":true,"title":"Port 5140 TCP Syslog | Evaluation Input","type":"org.graylog2.inputs.syslog.tcp.SyslogTCPInput","configuration":{"port":5140,"number_worker_threads":2,"bind_address":"0.0.0.0"}}'
        '{"global":true,"title":"Port 5044 Beats | Evaluation Input","type":"org.graylog.plugins.beats.Beats2Input","configuration":{"port":5044,"number_worker_threads":2,"bind_address":"0.0.0.0"}}'
        '{"global":true,"title":"Port 5045 Beats | Evaluation Input","type":"org.graylog.plugins.beats.Beats2Input","configuration":{"port":5045,"number_worker_threads":2,"bind_address":"0.0.0.0"}}'
        '{"global":true,"title":"Port 5555 TCP RAW | Evaluation Input","type":"org.graylog2.inputs.raw.tcp.RawTCPInput","configuration":{"port":5555,"number_worker_threads":2,"bind_address":"0.0.0.0"}}'
        '{"global":true,"title":"Port 5555 UDP RAW | Evaluation Input","type":"org.graylog2.inputs.raw.udp.RawUDPInput","configuration":{"port":5555,"number_worker_threads":2,"bind_address":"0.0.0.0"}}'
        '{"global":true,"title":"Port 6514 TCP Syslog over TLS | Evaluation Input","type":"org.graylog2.inputs.syslog.tcp.SyslogTCPInput","configuration":{"port":6514,"number_worker_threads":2,"bind_address":"0.0.0.0","tls_cert_file":"/etc/graylog/server/input_tls/cert.crt","tls_key_file":"/etc/graylog/server/input_tls/tls.key","tls_enable":false,"tls_key_password":""}}'
        '{"global":true,"title":"Port 12148 TCP GELF | Evaluation Input","type":"org.graylog2.inputs.gelf.tcp.GELFTCPInput","configuration":{"port":12148,"number_worker_threads":2,"bind_address":"0.0.0.0"}}'
        '{"global":true,"title":"Port 12201 TCP GELF | Evaluation Input","type":"org.graylog2.inputs.gelf.tcp.GELFTCPInput","configuration":{"port":12201,"number_worker_threads":2,"bind_address":"0.0.0.0"}}'
        '{"global":true,"title":"Port 12201 UDP GELF | Evaluation Input","type":"org.graylog2.inputs.gelf.udp.GELFUDPInput","configuration":{"port":12201,"number_worker_threads":2,"bind_address":"0.0.0.0"}}'
        '{"global":true,"title":"Graylog Enterprise Forwarder | Evaluation Input","type":"org.graylog.plugins.forwarder.input.ForwarderServiceInput","configuration":{"forwarder_bind_address":"0.0.0.0","forwarder_message_transmission_port":13301,"forwarder_configuration_port":13302,"forwarder_grpc_enable_tls":false,"forwarder_grpc_tls_trust_chain_cert_file":"","forwarder_grpc_tls_private_key_file":"","forwarder_grpc_tls_private_key_file_password":""}}'
    )

    # Inputs matching the ports published by nginx1
    for input in "${inputs[@]}"
    do
        gl_try "CREATE INPUT: $(jq -r '.title' <<<"${input}")" POST /system/inputs "${input}"
    done
    if gl_api GET /system/inputs >/dev/null
    then
        for input_id in $(jq -r '.inputs[].id' <<<"${GL_LAST_RESPONSE}" 2>/dev/null)
        do
            gl_try "START INPUT ${input_id}" PUT "/cluster/inputstates/${input_id}"
        done
    else
        fail "COULD NOT READ THE LIST OF INPUTS - START THE INPUTS MANUALLY (System > Inputs)"
    fi

    gl_try "ACTIVATE HEADER BADGE" PUT /system/cluster_config/org.graylog.plugins.customization.HeaderBadge \
        '{"badge_enable":true,"badge_color":"#689f38","badge_text":"EVAL"}'
    gl_try "ACTIVATE EVALUATION NOTIFICATION" POST /plugins/org.graylog.plugins.customization/notifications \
        '{"title":"Evaluation System","shortMessage":"DO NOT USE IN PRODUCTION","longMessage":"This System was set up for a Graylog Product Evaluation and MUST NOT be used in production. For a secure and production-ready setup please get in touch with your Graylog Customer Success Manager who will help you to deploy your Graylog Stack following best practices.","isActive":true,"isDismissible":true,"atLogin":true,"isGlobal":false,"variant":"warning","hiddenTitle":false}'

    archive_backend=$(gl_api GET /plugins/org.graylog.plugins.archive/config | jq -r '.backend_id // empty' 2>/dev/null)
    if [[ -n ${archive_backend} ]]
    then
        payload=$(jq -nc --arg backend "${archive_backend}" '{
            archive_path: "/usr/share/graylog/data/archives", max_segment_size: 524288000,
            segment_filename_prefix: "archive-segment", segment_compression_type: "GZIP",
            metadata_filename: "archive-metadata.json", histogram_bucket_size: 86400000,
            restore_index_batch_size: 1000, excluded_streams: [], segment_checksum_type: "CRC32",
            backend_id: $backend, archive_failure_threshold: 1, retention_time: 30,
            restrict_to_leader: true, parallelize_archive_creation: true}')
        gl_try "CONFIGURE ARCHIVE" PUT /plugins/org.graylog.plugins.archive/config "${payload}"
    else
        fail "NO ARCHIVE BACKEND FOUND, SKIPPING ARCHIVE CONFIGURATION"
    fi

    warm_tier=$(gl_api POST /plugins/org.graylog.plugins.datatiering/datatiering/repositories \
        '{"type":"fs","name":"warm_tier","location":"/var/lib/graylog/warm_tier"}' | jq -r '.name // empty' 2>/dev/null)
    if [[ -n ${warm_tier} ]]
    then
        payload=$(jq -nc --arg warm "${warm_tier}" '{
            title: "Evaluation Storage", description: "Use case: Graylog Product Evaluation",
            index_set_config: {shards: 1, replicas: 0, index_optimization_max_num_segments: 1,
                index_optimization_disabled: false, field_type_refresh_interval: 5000,
                data_tiering: {type: "hot_warm", index_lifetime_min: "P10D", index_lifetime_max: "P12D",
                    warm_tier_enabled: true, index_hot_lifetime_min: "P8D",
                    warm_tier_repository_name: $warm, archive_before_deletion: true},
                index_analyzer: "standard", use_legacy_rotation: false}}')
        template=$(gl_api POST /system/indices/index_sets/templates "${payload}" | jq -r '.id // empty' 2>/dev/null)
        if [[ -n ${template} ]]
        then
            gl_try "SET EVALUATION INDEX SET TEMPLATE AS DEFAULT" PUT /system/indices/index_set_defaults "{\"id\":\"${template}\"}"
        else
            fail "COULD NOT CREATE THE EVALUATION INDEX SET TEMPLATE"
        fi
    else
        fail "COULD NOT CREATE THE WARM TIER, SKIPPING THE EVALUATION INDEX SET TEMPLATE"
    fi

    backend=$(gl_api POST /plugins/org.graylog.plugins.datalake/data_lake/backends \
        '{"title":"File System Data Lake","description":"Data Lake on the local Filesystem","settings":{"type":"fs-1","output_path":"/usr/share/graylog/data/datalake","usage_threshold":80}}' \
        | jq -r '.id // empty' 2>/dev/null)
    if [[ -n ${backend} ]]
    then
        # First activate the backend, then set the maximum retention (7 days)
        for retention in null '"P7D"'
        do
            payload=$(jq -nc --arg backend "${backend}" --argjson retention "${retention}" '{
                active_backend: $backend, iceberg_commit_interval: "PT15M", iceberg_target_file_size: 536870912,
                parquet_row_group_size: 134217728, parquet_page_size: 8192, journal_reader_batch_size: 500,
                optimize_job_enabled: true, optimize_job_interval: "PT1H", optimize_max_concurrent_file_rewrites: null,
                parallel_retrieval_enabled: true, retrieval_convert_threads: -1, retrieval_convert_batch_size: 1,
                retrieval_inflight_requests: 3, retrieval_bulk_batch_size: 2500, retention_time: $retention}')
            gl_try "CONFIGURE DATALAKE (RETENTION: ${retention//\"/})" PUT /plugins/org.graylog.plugins.datalake/data_lake/config "${payload}"
        done
    else
        fail "COULD NOT CREATE THE DATALAKE BACKEND"
    fi

    if gl_try "ACTIVATE ILLUMINATE PACKAGES" POST /plugins/org.graylog.plugins.illuminate/bundles/latest/enable_packs \
        "{\"entity\":{\"processing_pack_ids\":${illuminate_processing},\"spotlight_pack_ids\":${illuminate_spotlight}}}"
    then
        sleep 90   # the packs are installed asynchronously
    fi
}

configure_security () {
    local attempt ai_enabled="" definitions skip id title
    local illuminate_processing='["05dc479f-9659-476b-b888-9fdaae3a7777","7b319ad0-352c-48b9-b7d9-877fc1720164"]'
    local illuminate_spotlight='["10da1609-54b1-4e73-8757-a5326379ad26","5289b02d-ebb9-4c93-baf8-baf05e1c138b","0a9389f4-d3c0-4d8f-8025-0f29ff0355d7","90e37be0-d112-44f8-afe7-eadcafbe4ba3","fd45efec-c972-4616-a9e2-d68930ce9478"]'
    local -a disabled_events=(
        "DNS traffic to unapproved DNS Server (Security Core: Perimeter)"
        "Excessive Outbound Connections from Single Host (Security Core: Endpoint)"
        "Large Outbound Transfer - Greater than 100MB (Security Core: Perimeter)"
    )

    for (( attempt = 1; attempt <= RETRY_ATTEMPTS; attempt++ ))
    do
        gl_api DELETE /plugins/org.graylog.plugins.securityapp.investigations/ai/config/ai_enabled >/dev/null
        ai_enabled=$(gl_api GET /plugins/org.graylog.plugins.securityapp.investigations/ai/config \
            | jq -r '.investigations_ai_reports_enabled' 2>/dev/null)
        [[ -n ${ai_enabled} && ${ai_enabled} != "true" ]] && break
        sleep "${RETRY_INTERVAL}"
    done
    [[ -n ${ai_enabled} && ${ai_enabled} != "true" ]] || fail "COULD NOT DISABLE INVESTIGATION AI REPORTS"

    if gl_try "ACTIVATE ILLUMINATE SECURITY PACKAGES" POST /plugins/org.graylog.plugins.illuminate/bundles/latest/enable_packs \
        "{\"entity\":{\"processing_pack_ids\":${illuminate_processing},\"spotlight_pack_ids\":${illuminate_spotlight}}}"
    then
        sleep 90   # the event definitions come with the packs
    fi

    # Enable all security event definitions except the noisy ones
    definitions=$(gl_api GET "/events/definitions/paginated?page=1&per_page=500") \
        && jq -e '.elements | type == "array"' <<<"${definitions}" >/dev/null 2>&1 \
        || { fail "COULD NOT READ THE EVENT DEFINITIONS, SKIPPING SECURITY ALERTS"; return 1; }
    skip=$(jq -nc '$ARGS.positional' --args "${disabled_events[@]}")

    while IFS=$'\t' read -r id title
    do
        [[ -n ${id} ]] || continue
        gl_try "ENABLE EVENT DEFINITION ${title}" PUT "/events/definitions/${id}/schedule"
    done < <(jq -r --argjson skip "${skip}" \
        '.elements[] | select(.state == "DISABLED") | select(.title | IN($skip[]) | not) | [.id, .title] | @tsv' \
        <<<"${definitions}" 2>/dev/null)
}

# Runs Import-Assets once to check URL, token and permissions, then schedules it every five
# minutes. Called once Graylog Security is licensed: before, the asset API does not exist.
schedule_asset_import () {
    local script=${GRAYLOG_ASSET_IMPORT_SCRIPT} rc=0

    sudo test -x "${script}" || { fail "${script} NOT FOUND OR NOT EXECUTABLE, ASSET IMPORT NOT SCHEDULED"; return 1; }
    if sudo grep -q '^CFG_GRAYLOG_TOKEN="CHANGE_ME"' "${script}"
    then
        fail "${script} HAS NO API TOKEN (STEP 'CONFIGURE ASSET IMPORT' FAILED?), ASSET IMPORT NOT SCHEDULED"
        return 1
    fi

    # Test run: the script logs itself with tag GRAYLOG-HELPER (like all helper scripts)
    sudo "${script}" -q >>"${LOG_FILE}" 2>&1 || rc=$?
    case ${rc} in
        0) log info "IMPORT-ASSETS TEST RUN SUCCESSFUL" ;;
        2) log warning "IMPORT-ASSETS TEST RUN: SOME ASSETS OR FILES FAILED (CHECK: journalctl -t GRAYLOG-HELPER)" ;;
        *) fail "IMPORT-ASSETS TEST RUN FAILED (EXIT CODE ${rc}, CHECK: journalctl -t GRAYLOG-HELPER), ASSET IMPORT NOT SCHEDULED"
           return 1 ;;
    esac

    printf '%s\n' "# Graylog asset import from ${GRAYLOG_PATH}/assetdata, set up by the Graylog installer" \
        "SHELL=/bin/bash" \
        "PATH=/usr/sbin:/usr/bin:/sbin:/bin" \
        "*/5 * * * * root ${script} -q" \
        | sudo tee "${GRAYLOG_ASSET_IMPORT_CRON}" >/dev/null \
        && sudo chown root:root "${GRAYLOG_ASSET_IMPORT_CRON}" && sudo chmod 0644 "${GRAYLOG_ASSET_IMPORT_CRON}" \
        || { fail "COULD NOT CREATE ${GRAYLOG_ASSET_IMPORT_CRON}"; return 1; }
    log info "ASSET IMPORT SCHEDULED EVERY FIVE MINUTES (${GRAYLOG_ASSET_IMPORT_CRON})"
}

finish_post_installation () {
    local token_ids token_id

    # The admin token used here is one of the 'evaluation-*' tokens: delete it last
    if gl_api GET /users/local:admin/tokens >/dev/null \
        && token_ids=$(jq -r '.tokens[] | select(.name | test("^evaluation-")) | .id' <<<"${GL_LAST_RESPONSE}" 2>/dev/null)
    then
        for token_id in ${token_ids}
        do
            gl_api DELETE "/users/local:admin/tokens/${token_id}" >/dev/null \
                || fail "COULD NOT REMOVE ADMIN TOKEN ${token_id} - REMOVE IT MANUALLY (System > Users and Teams > Edit Tokens)"
        done
    else
        fail "COULD NOT LIST THE ADMIN TOKENS - REMOVE THE 'evaluation-*' TOKEN MANUALLY (System > Users and Teams > Edit Tokens)"
    fi

    write_state "finished" || fail "COULD NOT MARK THE INSTALLATION AS FINISHED IN ${GRAYLOG_STATE_FILE}"
    sudo rm -f "${GRAYLOG_TOKEN_FILE}" || fail "COULD NOT REMOVE ${GRAYLOG_TOKEN_FILE} - DELETE IT MANUALLY (CONTAINS AN API TOKEN)"
    sudo rm -f "${GRAYLOG_CRON_SCRIPT}" || fail "COULD NOT REMOVE ${GRAYLOG_CRON_SCRIPT} - DELETE IT MANUALLY"
}

# Checks the admin token and Graylog; exits (retry with the next cron run) if Graylog is not ready
check_post_installation () {
    GRAYLOG_ADMIN_TOKEN=$(sudo cat "${GRAYLOG_TOKEN_FILE}" 2>/dev/null)
    if [[ -z ${GRAYLOG_ADMIN_TOKEN} ]]
    then
        log err "ADMIN TOKEN ${GRAYLOG_TOKEN_FILE} MISSING, STOPPING THE POST-INSTALLATION FOR GOOD"
        write_state "finished"
        sudo rm -f "${GRAYLOG_CRON_SCRIPT}"
        exit 1
    fi
    GL_AUTH="${GRAYLOG_ADMIN_TOKEN}:token"

    if [[ $(curl -s --noproxy '*' --max-time 10 "${GRAYLOG_API}/system/lbstatus" 2>/dev/null) != "ALIVE" ]]
    then
        log warning "GRAYLOG IS NOT AVAILABLE, RETRYING WITH THE NEXT RUN"
        exit 0
    fi
    if ! gl_api GET /system >/dev/null
    then
        if [[ ${GL_LAST_STATUS} != "401" ]]
        then
            log warning "GRAYLOG API NOT READY (HTTP ${GL_LAST_STATUS:-000}), RETRYING WITH THE NEXT RUN"
            exit 0
        fi
        log err "THE ADMIN TOKEN IS NO LONGER VALID (EXPIRED AFTER 14 DAYS?), STOPPING THE POST-INSTALLATION FOR GOOD"
        write_state "finished"
        sudo rm -f "${GRAYLOG_TOKEN_FILE}" "${GRAYLOG_CRON_SCRIPT}"
        exit 1
    fi
    log info "ADMIN TOKEN VALID, GRAYLOG READY"
}

run_post_installation () {
    local state=${1}

    # Never run twice at the same time
    exec 9>"${LOCK_FILE}" || die "COULD NOT OPEN ${LOCK_FILE}"
    flock -n 9 || { log info "POST-INSTALLATION ALREADY RUNNING, NOTHING TO DO"; exit 0; }
    log info "POST-INSTALLATION STARTED (STATE: ${state^^})"

    run_step --fatal "CHECK POST-INSTALLATION PREREQUISITES" check_post_installation

    if [[ ${state} == "completed" ]]
    then
        require_license enterprise
        run_step --fatal "RESTART GRAYLOG FOR THE LICENSE" restart_containers "graylog1 graylog2"
        run_step --fatal "WAIT FOR GRAYLOG AFTER RESTART" wait_for_graylog

        # Advance the state before the (non-idempotent) configuration steps
        write_state "enterprise" || die "COULD NOT WRITE ${GRAYLOG_STATE_FILE}, RETRYING WITH THE NEXT RUN"
        state="enterprise"
        run_step "CONFIGURE ENTERPRISE FEATURES" configure_enterprise
    fi

    if [[ ${state} == "enterprise" ]]
    then
        require_license security
        run_step "CONFIGURE SECURITY FEATURES" configure_security
        run_step "SCHEDULE ASSET IMPORT" schedule_asset_import
        run_step "FINISH POST-INSTALLATION" finish_post_installation
        log info "GRAYLOG INSTALLATION COMPLETELY FINISHED WITH ${#FAILED_ACTIONS[@]} NON-FATAL ERROR(S)"
    fi
}

###############################################################################
#
# Main

main () {
    local state

    trap on_exit EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM

    state=$(cat "${GRAYLOG_STATE_FILE}" 2>/dev/null || true)
    log info "RUN STARTED AS ${INSTALL_USER^^} FROM ${SCRIPT_PATH:-<stdin>} (STATE: ${state:-new})"
    case ${state} in
        "")                   run_installation ;;
        completed|enterprise) run_post_installation "${state}" ;;
        finished)             info "GRAYLOG IS ALREADY INSTALLED ON THIS SYSTEM, NOTHING TO DO" ;;
        *)                    restore_system ;;   # "started" or unknown: an installation was aborted
    esac
}

main "$@"
