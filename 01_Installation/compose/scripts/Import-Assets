#!/usr/bin/env bash
# =============================================================================
# graylog_import_assets.sh   (installed as /opt/graylog/scripts/graylog_import_assets.sh)
#
# Imports machine assets from CSV files into Graylog Security via the REST
# API and keeps them in sync. Designed to run unattended as root every
# 15 minutes (systemd timer or cron) over all CSV files in ASSET_DIR
# (default /opt/graylog/assetdata).
#
#   Create : POST <API>/assets          Read  : GET <API>/assets/{id}
#   Update : PUT  <API>/assets/{id}     <API> = /api/plugins/org.graylog.plugins.securityapp.asset
#
# SECURITY
#   This file contains the Graylog API token. It must be owned by root and
#   have mode 0700 - the script refuses to run otherwise:
#     chown root:root graylog_import_assets.sh && chmod 700 graylog_import_assets.sh
#   Its folder and every folder above it must be owned by root and must not
#   be writable by group/others (otherwise the script could be replaced and
#   would then run as root) - also enforced.
#   It only runs as root. The token is never passed on a command line (it is
#   handed to curl through a pipe), so it is not visible in "ps".
#   ASSET_DIR must be owned by root and must not be world-writable; CSV files
#   that are world-writable or symlinks are skipped.
#
# MODES
#   graylog_import_assets.sh [options]            all *.csv files in ASSET_DIR
#   graylog_import_assets.sh [options] file.csv   a single file
#
#   Folder mode skips files modified less than MIN_FILE_AGE seconds ago
#   (upload in progress) and hidden files/folders. Only one run at a time:
#   if a run is still active, the next one exits immediately (logged).
#
# ASSET ID WRITE-BACK
#   After an asset is created, its Graylog ID is written into the column
#   "AssetId" of the source CSV (appended if missing). Rows with an AssetId
#   are updated instead of created again - only if something changed; every
#   changed field is logged. A backup (<file>.bak.<timestamp>) is made before
#   the CSV is changed. Encoding, delimiter and line endings are preserved.
#   Only the newest KEEP_BACKUPS (default 3) backups per CSV are kept; older
#   ones are deleted after each run on that file (event=backup_removed).
#     - AssetId set, but asset deleted in Graylog   -> created again, new ID
#     - No AssetId, but asset with this name exists -> ID looked up and stored
#
# Requirements: bash >= 4, curl, jq, iconv, logger, flock
#
# Options:
#   -n, --dry-run          Print the JSON payloads, do not call the API and
#                          do not change the CSV
#   -l, --limit N          Process only the first N rows per file
#   -d, --dir DIR          Folder to process (default: ASSET_DIR below)
#   -k, --insecure         Skip TLS certificate verification (self-signed certs)
#   -m, --minimal          Only send core fields (name, priority, category,
#                          owner, IP, hostname) - no custom fields, no geo info
#       --no-custom-fields Do not send custom_fields
#       --no-geo           Do not send geo_info
#       --create-only      Never update; rows with an AssetId are skipped
#       --force-update     Send updates even if nothing changed
#       --no-writeback     Do not write Asset IDs back into the CSV
#   -q, --quiet            No console output (systemd/cron); syslog only.
#                          Fatal errors are still printed to stderr.
#       --no-syslog        Do not send anything to syslog
#   -h, --help             Show this help
#
# CSV columns (header names are matched case/space-insensitively):
#   required: AssetName, IpAddress
#   optional: HostName, Priority, Category, Owner, InventoryNumber,
#             SerialNumber, OperatingSystem, Status, OrganizationalUnit,
#             CostCenter, Site, LastScan, MachineType, ComputerRole,
#             CountryCode, Country, City, Latitude, Longitude, Region,
#             TimeZone, AssetId (managed by this script)
#   Delimiter (; , TAB |) and encoding (UTF-8, UTF-16, Windows-1252) are
#   detected automatically.
#
# Priority:
#   From the CSV column "Priority": Low|Medium|High|Critical, 1-4 or
#   Niedrig|Mittel|Hoch|Kritisch (case-insensitive). If missing, empty or
#   invalid: DC_PRIORITY when ComputerRole contains "Domain Controller",
#   otherwise DEFAULT_PRIORITY. Invalid values are logged as data_check.
#
# Category:
#   From the CSV column "Category"; several values separated by "|" or ",".
#   Categories must exist under Security > Assets > Config.
#
# Logging (syslog via logger, key=value):
#   event=batch_start / batch_summary   one per run over ASSET_DIR
#   event=start / summary               one per CSV file
#   event=asset action=created|updated|unchanged|linked|skipped|...
#   event=field_change field=... old_value=... new_value=...
#   All messages of a run share batch_id; each file has its own run_id.
#
# Exit codes: 0 = ok, 1 = aborted (config/security/connection),
#             2 = some assets or files failed, 3 = Graylog unreachable /
#             authentication failed (single-file mode), 130 = interrupted
#
# Note on hostnames:
#   HostName is sent exactly as given in the CSV; it does not have to match
#   AssetName. If two assets in one file have the same HostName, a
#   data_check warning is logged (Graylog matches logs to assets by hostname).
# =============================================================================

set -uo pipefail

if (( BASH_VERSINFO[0] < 4 )); then
  echo "[FAIL] bash >= 4 required (found $BASH_VERSION). On macOS: brew install bash, then run with /opt/homebrew/bin/bash $0 ..." >&2
  exit 1
fi

# =============================================================================
# CONFIGURATION - edit here. Keep this file root:root, mode 0700.
# (Values from the environment override these, e.g. for a test run.)
# =============================================================================
CFG_GRAYLOG_URL="https://graylog.example.com"   # port only if needed
CFG_GRAYLOG_TOKEN="CHANGE_ME"                     # System > Users > Edit tokens
CFG_ASSET_DIR="/opt/graylog/assetdata"
CFG_RECURSIVE=true            # also process CSV files in subfolders
CFG_MIN_FILE_AGE=60           # seconds; skip files changed more recently
CFG_KEEP_BACKUPS=3            # .bak files kept per CSV (0 = keep all)
CFG_INSECURE=false            # true = accept self-signed TLS certificates
CFG_SYSLOG_FACILITY="user"    # e.g. local0
CFG_SYSLOG_SERVER=""          # empty = local syslog; or host of a syslog input
CFG_SYSLOG_PORT=514
CFG_SYSLOG_PROTO="udp"        # udp | tcp
# =============================================================================

umask 077
GRAYLOG_URL="${GRAYLOG_URL:-$CFG_GRAYLOG_URL}"
GRAYLOG_TOKEN="${GRAYLOG_TOKEN:-$CFG_GRAYLOG_TOKEN}"
ASSET_DIR="${ASSET_DIR:-$CFG_ASSET_DIR}"
RECURSIVE="${RECURSIVE:-$CFG_RECURSIVE}"
MIN_FILE_AGE="${MIN_FILE_AGE:-$CFG_MIN_FILE_AGE}"
KEEP_BACKUPS="${KEEP_BACKUPS:-$CFG_KEEP_BACKUPS}"
[[ $KEEP_BACKUPS =~ ^[0-9]+$ ]] || KEEP_BACKUPS=3
API_PATH="/api/plugins/org.graylog.plugins.securityapp.asset/assets"
UPDATE_METHOD="${UPDATE_METHOD:-PUT}"
ID_COLUMN_NAME="AssetId"

DEFAULT_PRIORITY="${DEFAULT_PRIORITY:-2}"
DC_PRIORITY="${DC_PRIORITY:-4}"
ASSET_CATEGORIES="${ASSET_CATEGORIES:-}"

DRY_RUN=false
LIMIT=0
INSECURE=$CFG_INSECURE
WITH_CUSTOM_FIELDS=true
WITH_GEO=true
CREATE_ONLY=false
FORCE_UPDATE=false
WRITEBACK=true
QUIET=false
USE_SYSLOG=true
CSV_FILE=""

LOG_TAG="${LOG_TAG:-graylog-asset-import}"
BATCH_ID="${GAI_BATCH_ID:-}"      # set by the parent run in folder mode
IS_CHILD="${GAI_CHILD:-false}"
SYSLOG_FACILITY="${SYSLOG_FACILITY:-$CFG_SYSLOG_FACILITY}"
SYSLOG_SERVER="${SYSLOG_SERVER:-$CFG_SYSLOG_SERVER}"
SYSLOG_PORT="${SYSLOG_PORT:-$CFG_SYSLOG_PORT}"
SYSLOG_PROTO="${SYSLOG_PROTO:-$CFG_SYSLOG_PROTO}"
RUN_ID="$(date +%Y%m%d-%H%M%S)-$$"
START_TS=$(date +%s)
total=0; created=0; updated=0; unchanged=0; skipped=0; failed=0
INTERRUPTED=false; SUMMARY_DONE=false

# -----------------------------------------------------------------------------
# Output and logging
#   Console: human-readable lines (suppressed with --quiet)
#   Syslog : key=value lines via logger, tagged with run_id
# -----------------------------------------------------------------------------
c_red=$'\e[31m'; c_grn=$'\e[32m'; c_ylw=$'\e[33m'; c_rst=$'\e[0m'
[[ -t 1 ]] || { c_red=""; c_grn=""; c_ylw=""; c_rst=""; }

LOGGER_OPTS=()
SYSLOG_BROKEN=false

# Quote a value for key=value logs: "a b" -> "a b", embedded quotes escaped
kv() { local v=${1//\\/\\\\}; v=${v//\"/\\\"}; v=${v//$'\n'/ }; printf '"%s"' "$v"; }

# slog LEVEL MESSAGE   (LEVEL: debug info notice warning err crit)
slog() {
  $USE_SYSLOG && ! $SYSLOG_BROKEN || return 0
  if ! logger "${LOGGER_OPTS[@]}" -p "${SYSLOG_FACILITY}.$1" -- "${BATCH_ID:+batch_id=${BATCH_ID} }run_id=${RUN_ID} $2" 2>/dev/null; then
    SYSLOG_BROKEN=true
    $QUIET || printf '%s[WARN]%s logger failed - syslog output disabled for this run\n' "$c_ylw" "$c_rst" >&2
  fi
}

say()  { $QUIET || printf '%s\n' "$*"; }                              # console only
ok_console()  { printf '%s[ OK ]%s %s\n' "$c_grn" "$c_rst" "$*"; }
err_console() { printf '%s[FAIL]%s %s\n' "$c_red" "$c_rst" "$*" >&2; }
log()  { say "$*"; slog info "event=message msg=$(kv "$*")"; }
dbg()  { say "$*"; slog debug "event=message msg=$(kv "$*")"; }   # routine details
ok()   { $QUIET || printf '%s[ OK ]%s %s\n' "$c_grn" "$c_rst" "$*"; slog info "event=message msg=$(kv "$*")"; }
warn() { $QUIET || printf '%s[WARN]%s %s\n' "$c_ylw" "$c_rst" "$*" >&2; slog warning "event=message msg=$(kv "$*")"; }
err()  { $QUIET || printf '%s[FAIL]%s %s\n' "$c_red" "$c_rst" "$*" >&2; slog err "event=message msg=$(kv "$*")"; }
die()  {
  printf '%s[FAIL]%s %s\n' "$c_red" "$c_rst" "$*" >&2           # always shown
  slog crit "event=abort status=failed msg=$(kv "$*")"
  exit 1
}
# Fatal problem that affects every file (Graylog unreachable, auth, URL):
# exit code 3 makes folder mode stop instead of failing each file in turn.
die_global() {
  printf '%s[FAIL]%s %s\n' "$c_red" "$c_rst" "$*" >&2
  slog crit "event=abort status=failed scope=global msg=$(kv "$*")"
  exit 3
}

# report LEVEL ACTION ASSET ID LINE MESSAGE
#   Console: "[ OK ] WIN198101 created (id: ...)"
#   Syslog : event=asset action=created status=ok asset="WIN198101" asset_id="..." line=2 msg="..."
report() {
  local level=$1 action=$2 asset=$3 id=$4 line=$5 msg=$6 status tagc tag
  case $level in
    info|notice) status=ok;      tag="[ OK ]"; tagc=$c_grn ;;
    warning)     status=warning; tag="[WARN]"; tagc=$c_ylw ;;
    *)           status=failed;  tag="[FAIL]"; tagc=$c_red ;;
  esac
  [[ $action == skipped ]] && { status=skipped; tag="[SKIP]"; tagc=$c_ylw; }
  if ! $QUIET; then
    if [[ $status == ok || $status == skipped ]]; then
      printf '%s%s%s %s\n' "$tagc" "$tag" "$c_rst" "$msg"
    else
      printf '%s%s%s %s\n' "$tagc" "$tag" "$c_rst" "$msg" >&2
    fi
  fi
  slog "$level" "event=asset action=${action} status=${status} asset=$(kv "$asset") asset_id=$(kv "$id") line=${line} msg=$(kv "$msg")"
}

usage() { awk 'NR>2 && /^# =====/{exit} NR>2' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

# Split one delimited line (optional double quotes, "" = escaped quote) into FIELDS[]
parse_csv_line() {
  local line=$1 field ch inq=false i
  FIELDS=()
  field=""
  for (( i=0; i<${#line}; i++ )); do
    ch=${line:i:1}
    if $inq; then
      if [[ $ch == '"' ]]; then
        if [[ ${line:i+1:1} == '"' ]]; then field+='"'; ((i++))
        else inq=false; fi
      else
        field+=$ch
      fi
    elif [[ $ch == '"' ]]; then
      inq=true
    elif [[ $ch == "$DELIM" ]]; then
      FIELDS+=("$field"); field=""
    else
      field+=$ch
    fi
  done
  FIELDS+=("$field")
}

# Join FIELDS[] back into one line, in the quoting style of the source file:
#  QUOTE_ALL=true  -> non-empty fields quoted, empty fields left bare ("a",,"b")
#  QUOTE_ALL=false -> quote only when needed
serialize_fields() {
  local out="" f i
  for i in "${!FIELDS[@]}"; do
    f=${FIELDS[$i]}
    if [[ -n $f ]] && { $QUOTE_ALL || [[ $f == *"$DELIM"* || $f == *'"'* ]]; }; then
      f="\"${f//\"/\"\"}\""
    fi
    (( i > 0 )) && out+=$DELIM
    out+=$f
  done
  printf '%s' "$out"
}

# Normalize a column name: lowercase, letters/digits only
norm_key() { local k=${1,,}; printf '%s' "${k//[^a-z0-9]/}"; }

# Strip leading/trailing whitespace incl. tabs, CR and non-breaking spaces
# (U+00A0, often found in Excel exports)
trim() {
  local v=$1 nbsp=$'\xc2\xa0'
  v=${v//$nbsp/ }
  v="${v#"${v%%[![:space:]]*}"}"
  v="${v%"${v##*[![:space:]]}"}"
  printf '%s' "$v"
}

# Split a cell with several values ("a, b; c | d" or "a b") into SPLIT[]
split_list() {
  local v
  SPLIT=()
  IFS=$',;| \t' read -r -a SPLIT <<<"$(trim "$1")"
  local -a out=()
  for v in ${SPLIT[@]+"${SPLIT[@]}"}; do [[ -n $v ]] && out+=("$v"); done
  SPLIT=(${out[@]+"${out[@]}"})
}

# Valid IPv4 (each octet 0-255) or IPv6 address?
is_valid_ip() {
  local ip=$1 o
  if [[ $ip =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]]; then
    for o in "${BASH_REMATCH[@]:1}"; do (( 10#$o <= 255 )) || return 1; done
    return 0
  fi
  # IPv6: hex groups and colons (optionally an embedded IPv4), at most one "::"
  [[ $ip == *:* && $ip =~ ^[0-9A-Fa-f:.]{2,45}$ ]] || return 1
  local dbl=${ip//[^:]/}; [[ $ip != *:::* ]] || return 1
  local rest=${ip/::/}; [[ $rest != *::* ]] || return 1
  (( ${#dbl} <= 7 ))
}

# JSON array from the remaining arguments
json_array() { (( $# )) && printf '%s\n' "$@" | jq -R . | jq -sc . || printf '[]'; }

# Priority label/number -> 1..4 (returns 1 if not recognized)
priority_to_num() {
  local v=${1,,}; v=${v//[[:space:]]/}
  case $v in
    1|low|niedrig)                  echo 1 ;;
    2|medium|mittel|normal)         echo 2 ;;
    3|high|hoch)                    echo 3 ;;
    4|critical|kritisch|crit)       echo 4 ;;
    *) return 1 ;;
  esac
}
priority_label() {
  case $1 in 1) echo "1 (Low)" ;; 2) echo "2 (Medium)" ;; 3) echo "3 (High)" ;; 4) echo "4 (Critical)" ;; *) echo "$1" ;; esac
}

# "12.08.2024 20:37:16" -> "2024-08-12T20:37:16"
to_iso_date() {
  local d=$1
  if [[ $d =~ ^([0-9]{2})\.([0-9]{2})\.([0-9]{4})\ ([0-9:]{8})$ ]]; then
    printf '%s-%s-%sT%s' "${BASH_REMATCH[3]}" "${BASH_REMATCH[2]}" \
                         "${BASH_REMATCH[1]}" "${BASH_REMATCH[4]}"
  else
    printf '%s' "$d"
  fi
}

# -----------------------------------------------------------------------------
# Argument parsing
# -----------------------------------------------------------------------------
PASSTHRU=()   # options handed on to the per-file runs in folder mode
while [[ $# -gt 0 ]]; do
  case $1 in
    -d|--dir)            ASSET_DIR=${2:?--dir needs a folder}; shift 2; continue ;;
    -l|--limit)          LIMIT=${2:?--limit needs a number}; PASSTHRU+=("$1" "$2"); shift 2; continue ;;
    -h|--help)           usage 0 ;;
    -*)                  PASSTHRU+=("$1") ;;
  esac
  case $1 in
    -n|--dry-run)        DRY_RUN=true ;;
    -k|--insecure)       INSECURE=true ;;
    -m|--minimal)        WITH_CUSTOM_FIELDS=false; WITH_GEO=false ;;
    --no-custom-fields)  WITH_CUSTOM_FIELDS=false ;;
    --no-geo)            WITH_GEO=false ;;
    --create-only)       CREATE_ONLY=true ;;
    --force-update)      FORCE_UPDATE=true ;;
    --no-writeback)      WRITEBACK=false ;;
    --keep-hostnames)    ;;   # obsolete: HostName is always used as-is
    -q|--quiet)          QUIET=true ;;
    --no-syslog)         USE_SYSLOG=false ;;
    -*)                  err "Unknown option: $1"; usage 1 ;;
    *)                   [[ -n $CSV_FILE ]] && die "Only one CSV file can be given (or none for folder mode)."
                         CSV_FILE=$1 ;;
  esac
  shift
done

# --- Syslog setup ------------------------------------------------------------
if $USE_SYSLOG; then
  if ! command -v logger >/dev/null; then
    USE_SYSLOG=false
    $QUIET || warn "logger not found - syslog output disabled."
  else
    LOGGER_OPTS=(-t "$LOG_TAG" --id=$$)
    logger --help 2>&1 | grep -q -- '--id' || LOGGER_OPTS=(-t "$LOG_TAG" -i)  # BSD/macOS logger
    if [[ -n $SYSLOG_SERVER ]]; then
      logger --help 2>&1 | grep -q -- '--server' \
        || die "SYSLOG_SERVER is set, but this logger has no remote support (needs util-linux logger)."
      LOGGER_OPTS+=(-n "$SYSLOG_SERVER" -P "$SYSLOG_PORT")
      case ${SYSLOG_PROTO,,} in
        tcp) LOGGER_OPTS+=(-T) ;;
        udp) LOGGER_OPTS+=(-d) ;;
        *)   die "SYSLOG_PROTO must be udp or tcp (got '$SYSLOG_PROTO')." ;;
      esac
    fi
  fi
fi

# -----------------------------------------------------------------------------
# Security checks: root only, this file root-owned and not readable by others
# -----------------------------------------------------------------------------
SELF=$(readlink -f "${BASH_SOURCE[0]}")

(( EUID == 0 )) || die "Must be run as root (the script contains the Graylog API token)."

read -r self_uid self_mode < <(stat -c '%u %a' "$SELF")
if [[ $self_uid != 0 ]] || (( 8#$self_mode & 8#077 )); then
  die "Insecure permissions on $SELF (owner uid $self_uid, mode $self_mode). It contains the API token. Fix: chown root:root '$SELF' && chmod 700 '$SELF'"
fi

# Every folder from the script's folder up to / must be root-owned and not
# writable by group/others - otherwise someone could replace this script.
chk_dir=$(dirname "$SELF")
while :; do
  read -r d_uid d_mode < <(stat -c '%u %a' "$chk_dir")
  if [[ $d_uid != 0 ]] || (( 8#$d_mode & 8#022 )); then
    die "Insecure folder $chk_dir (owner uid $d_uid, mode $d_mode): others could replace $SELF, which runs as root. Fix: chown root:root '$chk_dir' && chmod go-w '$chk_dir'"
  fi
  [[ $chk_dir == / ]] && break
  chk_dir=$(dirname "$chk_dir")
done

if ! $DRY_RUN && [[ -z $GRAYLOG_TOKEN || $GRAYLOG_TOKEN == "CHANGE_ME" ]]; then
  die "No API token configured - set CFG_GRAYLOG_TOKEN in $SELF"
fi

# -----------------------------------------------------------------------------
# Lock: only one run at a time (the lock is held on this file itself)
# -----------------------------------------------------------------------------
if [[ $IS_CHILD != true ]]; then
  if command -v flock >/dev/null; then
    exec 9<"$SELF"
    if ! flock -n 9; then
      say "Another run is still active - exiting."
      slog notice "event=run_skipped reason=locked msg=$(kv "previous run still active")"
      exit 0
    fi
  else
    warn "flock not found - runs are not protected against overlapping."
  fi
fi

# -----------------------------------------------------------------------------
# Folder mode: no CSV file given -> process all CSV files in ASSET_DIR.
# Each file runs in its own child process of this script, so a problem in
# one file never affects the others.
# -----------------------------------------------------------------------------
if [[ -z $CSV_FILE ]]; then
  BATCH_ID=$RUN_ID
  slog notice "event=batch_start dir=$(kv "$ASSET_DIR") recursive=${RECURSIVE} min_file_age=${MIN_FILE_AGE} mode=$($DRY_RUN && echo dry-run || echo import)"

  # Folder must exist, be owned by root and not be writable by everyone
  [[ -d $ASSET_DIR ]] || die "Asset folder not found: $ASSET_DIR"
  real_dir=$(readlink -f "$ASSET_DIR")
  read -r dir_uid dir_mode < <(stat -c '%u %a' "$real_dir")
  [[ $dir_uid == 0 ]] || die "Asset folder $real_dir must be owned by root (owner uid $dir_uid)."
  (( 8#$dir_mode & 8#002 )) && die "Asset folder $real_dir is world-writable (mode $dir_mode) - anyone could inject assets. Fix: chmod o-w '$real_dir'"
  (( 8#$dir_mode & 8#020 )) && warn "Asset folder $real_dir is group-writable (mode $dir_mode) - members of its group can add assets."

  depth=(); [[ $RECURSIVE == true ]] || depth=(-maxdepth 1)
  mapfile -d '' files < <(find "$real_dir" -mindepth 1 "${depth[@]}" \
                            -name '.*' -prune -o -type f -iname '*.csv' -print0 | sort -z)

  f_ok=0; f_failed=0; f_skipped=0; batch_rc=0
  trap 'INTERRUPTED=true; say ""; warn "Interrupted."; slog err "event=batch_summary status=interrupted files=${#files[@]} ok=${f_ok} failed=${f_failed} skipped=${f_skipped} duration_s=$(( $(date +%s) - START_TS ))"; exit 130' INT TERM

  if (( ${#files[@]} == 0 )); then
    say "No CSV files found in $real_dir"
    slog info "event=message msg=$(kv "no CSV files found in $real_dir")"
  fi

  now=$(date +%s)
  for f in "${files[@]}"; do
    # Skip files anyone can write to (could be used to inject assets)
    if [[ -n $(find "$f" -maxdepth 0 -perm -o+w) ]]; then
      warn "Skipped $f: file is world-writable. Fix: chmod o-w '$f'"
      ((f_skipped++)); continue
    fi
    # Skip files that are still being written/uploaded
    age=$(( now - $(stat -c %Y "$f") ))
    if (( age < MIN_FILE_AGE )); then
      log "Skipped $f: modified ${age}s ago (< ${MIN_FILE_AGE}s) - will be processed next run."
      ((f_skipped++)); continue
    fi

    say ""
    say "=== $f ==="
    GAI_CHILD=true GAI_BATCH_ID=$BATCH_ID "$SELF" "${PASSTHRU[@]}" "$f"
    rc=$?
    case $rc in
      0)   ((f_ok++)) ;;
      3)   ((f_failed++)); ABORTED=true; batch_rc=1
           warn "Graylog not usable (see error above) - remaining files are skipped this run."
           break ;;
      130) INTERRUPTED=true; ((f_failed++)); break ;;
      *)   ((f_failed++)); batch_rc=2 ;;
    esac
  done

  status=ok; level=notice
  (( f_failed > 0 )) && { status=failed; level=err; }
  ${ABORTED:-false} && { status=aborted; level=crit; }
  $INTERRUPTED && { status=interrupted; level=err; batch_rc=130; }
  say ""
  say "======== Folder summary ========"
  say " Folder         : $real_dir"
  say " CSV files      : ${#files[@]}"
  say " OK             : $f_ok"
  say " Failed         : $f_failed"
  say " Skipped        : $f_skipped"
  say "================================"
  slog "$level" "event=batch_summary status=${status} dir=$(kv "$real_dir") files=${#files[@]} ok=${f_ok} failed=${f_failed} skipped=${f_skipped} duration_s=$(( $(date +%s) - START_TS ))"
  exit $batch_rc
fi

$DRY_RUN && WRITEBACK=false
mode="import"; $DRY_RUN && mode="dry-run"
slog notice "event=start mode=${mode} file=$(kv "${CSV_FILE:-}") graylog_url=$(kv "${GRAYLOG_URL:-}") user=$(kv "${USER:-$(id -un 2>/dev/null)}") limit=${LIMIT} create_only=${CREATE_ONLY} writeback=${WRITEBACK}"

[[ -n $CSV_FILE ]]  || { err "No CSV file given."; usage 1; }
[[ -r $CSV_FILE ]]  || die "Cannot read file: $CSV_FILE"
for tool in jq curl iconv stat find; do
  command -v "$tool" >/dev/null || die "$tool is required."
done
$DRY_RUN && WRITEBACK=false
if $WRITEBACK; then
  [[ -w $CSV_FILE ]] || die "CSV is not writable (needed to store Asset IDs): $CSV_FILE  (use --no-writeback to skip)"
fi

if ! $DRY_RUN; then
  [[ -n $GRAYLOG_URL ]]   || die_global "GRAYLOG_URL is not set (e.g. https://graylog.example.com)"
  [[ -n $GRAYLOG_TOKEN ]] || die "GRAYLOG_TOKEN is not set (create one under System > Users > Edit tokens)"
  # Normalize the URL. Port and path prefix are optional:
  #   graylog.example.com            -> https://graylog.example.com
  #   https://graylog.example.com/   -> https://graylog.example.com
  #   https://host/graylog/api/      -> https://host/graylog   (script adds /api/...)
  #   localhost / 127.0.0.1 / [::1] -> http://...  (local Graylog, plain HTTP)
  GRAYLOG_URL=${GRAYLOG_URL//[[:space:]]/}
  if [[ ! $GRAYLOG_URL =~ ^[A-Za-z][A-Za-z0-9+.-]*:// ]]; then
    if [[ ${GRAYLOG_URL,,} =~ ^(localhost|127\.[0-9.]+|\[::1\])(:[0-9]+)?(/.*)?$ ]]; then
      GRAYLOG_URL="http://${GRAYLOG_URL}"
    else
      GRAYLOG_URL="https://${GRAYLOG_URL}"
    fi
  fi
  # scheme is case-insensitive: HTTP://Host -> http://Host
  GRAYLOG_URL="$(tr '[:upper:]' '[:lower:]' <<<"${GRAYLOG_URL%%://*}")://${GRAYLOG_URL#*://}"
  while [[ $GRAYLOG_URL == */ ]]; do GRAYLOG_URL=${GRAYLOG_URL%/}; done
  [[ ${GRAYLOG_URL,,} == */api ]] && GRAYLOG_URL=${GRAYLOG_URL%/*}
  # host: name, IPv4 or [IPv6]; port and path are optional
  [[ $GRAYLOG_URL =~ ^https?://([^/:@\[]+|\[[0-9A-Fa-f:.]+\])(:[0-9]{1,5})?(/.*)?$ ]] \
    || die_global "GRAYLOG_URL is not a valid http(s) URL: $GRAYLOG_URL"
  GRAYLOG_HOST=${BASH_REMATCH[1],,}

  # A local Graylog must never be reached through an HTTP(S) proxy
  case $GRAYLOG_HOST in
    localhost|localhost.localdomain|127.*|"[::1]") LOCAL_GRAYLOG=true ;;
    *) LOCAL_GRAYLOG=false ;;
  esac
fi

# The token is passed to curl via a config file on a pipe (-K <(...)), never
# as an argument, so it does not show up in the process list.
CURL_AUTH=$(printf 'user = "%s:token"' "$(sed 's/[\\"]/\\&/g' <<<"$GRAYLOG_TOKEN")")
CURL_OPTS=(-sS --connect-timeout 10 --max-time 30
           -H "Content-Type: application/json"
           -H "Accept: application/json"
           -H "X-Requested-By: asset-import-script")
$INSECURE && CURL_OPTS+=(-k)
${LOCAL_GRAYLOG:-false} && CURL_OPTS+=(--noproxy '*')   # bypass proxy for localhost

# -----------------------------------------------------------------------------
# API helpers. Set globals HTTP and BODY.
# -----------------------------------------------------------------------------
api() {  # api METHOD PATH [JSON]
  local method=$1 path=$2 data=${3:-} resp errf
  resp=$(mktemp); errf=$(mktemp)
  if [[ -n $data ]]; then
    HTTP=$(curl "${CURL_OPTS[@]}" -K <(printf '%s\n' "$CURL_AUTH") -o "$resp" -w '%{http_code}' \
             -X "$method" "${GRAYLOG_URL}${path}" --data-binary @- <<<"$data" 2>"$errf") || HTTP=000
  else
    HTTP=$(curl "${CURL_OPTS[@]}" -K <(printf '%s\n' "$CURL_AUTH") -o "$resp" -w '%{http_code}' \
             -X "$method" "${GRAYLOG_URL}${path}" 2>"$errf") || HTTP=000
  fi
  BODY=$(<"$resp"); CURL_ERR=$(tr '\n' ' ' <"$errf"); rm -f "$resp" "$errf"
  [[ $HTTP == 000 && -n $CURL_ERR ]] && BODY="{\"message\": $(jq -Rn --arg e "$CURL_ERR" '$e')}"
}

api_msg() {
  local m
  m=$(jq -r '.message // .type // empty' <<<"$BODY" 2>/dev/null)
  printf '%s' "${m:-${BODY:-no response}}"
}

# Find the ID of an existing asset by its exact name (empty if not found).
# Searches the whole response for an object with matching "name" and an "id",
# so it works regardless of the exact list response layout.
lookup_id_by_name() {
  local name=$1 q
  q=$(jq -rn --arg n "$name" '$n|@uri')
  api GET "${API_PATH}?page=1&per_page=100&query=${q}"
  [[ $HTTP == 200 ]] || return 0
  jq -r --arg n "$name" \
    '[.. | objects | select(.name? == $n and ((.id? // "") | tostring) != "")] | first | .id // empty' \
    <<<"$BODY" 2>/dev/null
}

extract_id() {
  jq -r '.id // .asset.id // .data.id // empty' <<<"$BODY" 2>/dev/null
}

# -----------------------------------------------------------------------------
# Change detection
#   diff_asset CURRENT_JSON DESIRED_JSON -> JSON array of
#   {field, old, new} for every field managed by this script that differs.
#   Lists (IPs, hostnames, categories, custom field values) are compared as
#   sets; empty string, empty list and missing are treated as equal.
# -----------------------------------------------------------------------------
CF_KEYS='["inventory_number","serial_number","operating_system","status","organizational_unit","cost_center","site","last_scan","machine_type","computer_role"]'
GEO_KEYS='["city_name","country_iso_code","country_name","region","time_zone","latitude","longitude"]'

diff_asset() {
  jq -cn --argjson cur "$1" --argjson want "$2" \
         --argjson withcf "$WITH_CUSTOM_FIELDS" --argjson withgeo "$WITH_GEO" \
         --argjson cfkeys "$CF_KEYS" --argjson geokeys "$GEO_KEYS" '
    def norm:
      if   . == null then null
      elif type == "array"  then (map(select(. != null) | tostring) | map(select(. != "")) | unique
                                 | if length == 0 then null else . end)
      elif type == "object" then .
      else (tostring | if . == "" then null else . end) end;
    def show: if . == null then "" elif type == "array" then join(", ") else tostring end;
    def plabel: {"1":"1 (Low)","2":"2 (Medium)","3":"3 (High)","4":"4 (Critical)"}[. // ""] // show;

    ($cur | if has("details") then . elif (.asset? | type) == "object" then .asset else . end) as $c
    | [ ["name",          ["name"]],
        ["priority",      ["priority"]],
        ["category",      ["category"]],
        ["owner",         ["details","owner"]],
        ["ip_addresses",  ["details","ip_addresses"]],
        ["hostnames",     ["details","hostnames"]] ]
      + (if $withcf  then [ $cfkeys[]  | ["custom_fields." + ., ["details","custom_fields", ., "values"]] ] else [] end)
      + (if $withgeo then [ $geokeys[] | ["geo_info."      + ., ["details","geo_info", .]] ]                else [] end)
    | map( . as [$label, $path]
           | { field: $label,
               o: ($c    | getpath($path)? // null | norm),
               n: ($want | getpath($path)? // null | norm) }
           | select(.o != .n)
           | if .field == "priority" then
               { field, old: (.o | plabel), new: (.n | plabel) }
             else
               { field, old: (.o | show), new: (.n | show) }
             end )
  '
}

# update_asset ID NAME LINE_NO PAYLOAD LINKED(true|false)
#   Fetches the current asset, compares, and only sends an update when
#   something changed. Sets UPD_RESULT: updated | unchanged | not_found | failed
update_asset() {
  local id=$1 name=$2 line_no=$3 payload=$4 linked=$5
  local current="" changes="" n=0 fields="" summary="" body action label

  api GET "${API_PATH}/${id}"
  case $HTTP in
    200) current=$BODY ;;
    404) UPD_RESULT=not_found; return ;;
    *)   # Cannot read the asset: update without change detection
         warn "$name: could not read asset $id (HTTP $HTTP) - updating without change detection." ;;
  esac

  if [[ -n $current ]] && jq -e 'type == "object"' >/dev/null 2>&1 <<<"$current"; then
    changes=$(diff_asset "$current" "$payload") || changes=""
    if [[ $changes == "[]" ]] && ! $FORCE_UPDATE; then
      if $linked; then action=linked; label="already existed - linked to id $id, unchanged"
      else action=unchanged; label="unchanged (id: $id)"; fi
      report info "$action" "$name" "$id" "$line_no" "$name $label"
      UPD_RESULT=unchanged; return
    fi
    # Keep MAC addresses Graylog knows about (this script does not manage them)
    payload=$(jq -c --argjson cur "$current" '
      ($cur | if has("details") then . elif (.asset? | type) == "object" then .asset else . end) as $c
      | .details.mac_addresses = ($c.details.mac_addresses // [])' <<<"$payload")
  fi

  body=$(jq -c --arg id "$id" '{id:$id} + .' <<<"$payload")
  api "$UPDATE_METHOD" "${API_PATH}/${id}" "$body"
  case $HTTP in
    200|201|204) ;;
    404) UPD_RESULT=not_found; return ;;
    *)   report err update_failed "$name" "$id" "$line_no" "$name: update failed, HTTP $HTTP - $(api_msg)"
         UPD_RESULT=failed; return ;;
  esac

  if [[ -n $changes && $changes != "[]" ]]; then
    n=$(jq 'length' <<<"$changes")
    fields=$(jq -r 'map(.field) | join(",")' <<<"$changes")
    summary=$(jq -r 'map("\(.field): \"\(.old)\" -> \"\(.new)\"") | join("; ")' <<<"$changes")
  elif $FORCE_UPDATE && [[ $changes == "[]" ]]; then
    summary="no changes (forced update)"
  else
    summary="changes unknown"
  fi

  if $linked; then action=linked; label="already existed - linked to id $id and updated"
  else action=updated; label="updated (id: $id)"; fi

  # Console + one syslog line per asset
  $QUIET || printf '%s[ OK ]%s %s %s - %s\n' "$c_grn" "$c_rst" "$name" "$label" "$summary"
  slog info "event=asset action=${action} status=ok asset=$(kv "$name") asset_id=$(kv "$id") line=${line_no} changed_count=${n} changed_fields=$(kv "$fields") msg=$(kv "$name $label - $summary")"

  # One syslog line per changed field
  if (( n > 0 )); then
    while IFS=$'\t' read -r f o v; do
      slog info "event=field_change asset=$(kv "$name") asset_id=$(kv "$id") line=${line_no} field=$(kv "$f") old_value=$(kv "$o") new_value=$(kv "$v")"
    done < <(jq -r '.[] | [.field, .old, .new] | @tsv' <<<"$changes")
  fi
  UPD_RESULT=updated
}

# -----------------------------------------------------------------------------
# Connectivity / license check
# -----------------------------------------------------------------------------
if ! $DRY_RUN; then
  dbg "Checking connection to ${GRAYLOG_URL} ..."
  api GET "/api/system"
  case $HTTP in
    200) $QUIET || ok_console "Connected and authenticated."; slog debug "event=message msg=$(kv "Connected and authenticated.")" ;;
    000) die_global "Cannot reach ${GRAYLOG_URL} - ${CURL_ERR:-no response}" ;;
    401) die_global "Authentication failed (HTTP 401) - check GRAYLOG_TOKEN." ;;
    *)   die_global "Unexpected HTTP ${HTTP} from ${GRAYLOG_URL}/api/system" ;;
  esac
  api GET "${API_PATH}?page=1&per_page=1"
  [[ $HTTP == 404 ]] && die_global "Asset API not found (HTTP 404). Is Graylog Security installed and licensed?"
  [[ $HTTP == 403 ]] && die_global "Token user lacks permission for assets (HTTP 403)."
fi

# -----------------------------------------------------------------------------
# Read and normalize the CSV (remember the original format for write-back)
# -----------------------------------------------------------------------------
declare -A COL SEEN_SERIAL SEEN_NAME SEEN_HOST SEEN_INV
declare -A NEW_ID=()       # line index -> asset ID to write back
FIELDS=()

WORK_FILE=$(mktemp)
OUT_FILE=$(mktemp)

SRC_ENC="UTF-8"; SRC_BOM=""
bom3=$(od -An -tx1 -N3 "$CSV_FILE" | tr -d ' \n')
case $bom3 in
  fffe*)  SRC_ENC="UTF-16LE"; SRC_BOM=$'\xFF\xFE' ;;
  feff*)  SRC_ENC="UTF-16BE"; SRC_BOM=$'\xFE\xFF' ;;
  efbbbf) SRC_ENC="UTF-8";    SRC_BOM=$'\xEF\xBB\xBF' ;;
esac
if [[ $SRC_ENC == UTF-16* ]]; then
  dbg "Input encoding: $SRC_ENC - converting to UTF-8"
  tail -c +3 "$CSV_FILE" | iconv -f "$SRC_ENC" -t UTF-8 > "$WORK_FILE" || die "UTF-16 conversion failed."
elif iconv -f UTF-8 -t UTF-8 "$CSV_FILE" >/dev/null 2>&1; then
  cp "$CSV_FILE" "$WORK_FILE"
else
  SRC_ENC="WINDOWS-1252"
  dbg "Input encoding: Windows-1252/Latin-1 - converting to UTF-8"
  iconv -f WINDOWS-1252 -t UTF-8 "$CSV_FILE" > "$WORK_FILE" || die "Encoding conversion failed."
fi
SRC_CRLF=false; grep -q $'\r' "$WORK_FILE" && SRC_CRLF=true
sed -i '1s/^\xEF\xBB\xBF//; s/\r$//' "$WORK_FILE"

mapfile -t CSV_LINES < "$WORK_FILE"
(( ${#CSV_LINES[@]} > 0 )) || die "File is empty."
header=${CSV_LINES[0]}
readonly HEADER_LINE="$header"   # untouched copy, used for write-back

# Delimiter: ; , TAB or | (whichever occurs most in the header)
DELIM=";"; best=0
for d in ';' ',' $'\t' '|'; do
  stripped=${header//"$d"/}
  cnt=$(( ${#header} - ${#stripped} ))
  (( cnt > best )) && { best=$cnt; DELIM=$d; }
done
case $DELIM in $'\t') dname="TAB" ;; *) dname="'$DELIM'" ;; esac
dbg "Detected delimiter: $dname"
QUOTE_ALL=false; [[ $header == *'"'* ]] && QUOTE_ALL=true

parse_csv_line "$header"
HEADER_COUNT=${#FIELDS[@]}
for i in "${!FIELDS[@]}"; do
  key=$(norm_key "${FIELDS[$i]}")
  [[ -n $key && -z ${COL[$key]+x} ]] && COL[$key]=$i
done

for required in AssetName IpAddress; do
  if [[ -z ${COL[$(norm_key "$required")]+x} ]]; then
    err "Required column '$required' missing in header."
    err "Columns found (${#FIELDS[@]}): $(printf '[%s] ' "${FIELDS[@]}")"
    err "First bytes of file: $(head -c 48 "$CSV_FILE" | od -An -c | tr -s ' ' | head -2 | tr '\n' ' ')"
    exit 1
  fi
done

# AssetId column: use the existing one or append a new one
ID_KEY=$(norm_key "$ID_COLUMN_NAME")
if [[ -n ${COL[$ID_KEY]+x} ]]; then
  ID_IDX=${COL[$ID_KEY]}; ADD_ID_COL=false
else
  ID_IDX=$HEADER_COUNT;   ADD_ID_COL=true
fi

col() { local idx=${COL[$(norm_key "$1")]:-}; [[ -n $idx ]] && trim "${FIELDS[$idx]:-}"; }

# -----------------------------------------------------------------------------
# Write Asset IDs back into the CSV (runs on exit, also after Ctrl-C)
# -----------------------------------------------------------------------------
WRITTEN=false
write_back() {
  $WRITEBACK && ! $WRITTEN || return 0
  WRITTEN=true
  (( ${#NEW_ID[@]} > 0 )) || return 0

  local i line eol="" backup expected_cols out_lines=0
  $SRC_CRLF && eol=$'\r'
  expected_cols=$HEADER_COUNT; $ADD_ID_COL && ((expected_cols++))
  : > "$OUT_FILE"
  for i in "${!CSV_LINES[@]}"; do
    line=${CSV_LINES[$i]}
    (( i == 0 )) && line=$HEADER_LINE
    if [[ -n ${line//[[:space:]]/} ]]; then
      parse_csv_line "$line"
      if (( i == 0 )); then
        $ADD_ID_COL && FIELDS[$ID_IDX]=$ID_COLUMN_NAME
        # Safety check: the new header must be the old header (+ AssetId)
        if (( ${#FIELDS[@]} != expected_cols )) \
           || [[ -z ${COL[$(norm_key AssetName)]+x} ]] \
           || [[ $(norm_key "${FIELDS[${COL[$(norm_key AssetName)]}]}") != "assetname" ]] \
           || [[ ${FIELDS[$ID_IDX]} != "$ID_COLUMN_NAME" && $(norm_key "${FIELDS[$ID_IDX]}") != "$ID_KEY" ]]; then
          $QUIET || err_console "Header check failed - CSV NOT updated. Asset IDs of this run: $(for k in "${!NEW_ID[@]}"; do printf 'line %s=%s ' "$((k+1))" "${NEW_ID[$k]}"; done)"
          slog err "event=csv_writeback status=failed file=$(kv "$CSV_FILE") ids=${#NEW_ID[@]} msg=$(kv "header check failed, CSV not updated") ids_list=$(kv "$(for k in "${!NEW_ID[@]}"; do printf '%s:%s ' "$((k+1))" "${NEW_ID[$k]}"; done)")"
          return 1
        fi
      else
        while (( ${#FIELDS[@]} <= ID_IDX )); do FIELDS+=(""); done
        [[ -n ${NEW_ID[$i]+x} ]] && FIELDS[$ID_IDX]=${NEW_ID[$i]}
      fi
      line=$(serialize_fields)
    fi
    printf '%s%s\n' "$line" "$eol" >> "$OUT_FILE"
    ((out_lines++))
  done

  # Safety check: same number of lines as the source
  if (( out_lines != ${#CSV_LINES[@]} )); then
    $QUIET || err_console "Line count check failed ($out_lines vs ${#CSV_LINES[@]}) - CSV NOT updated."
    slog err "event=csv_writeback status=failed file=$(kv "$CSV_FILE") msg=$(kv "line count check failed, CSV not updated")"
    return 1
  fi

  backup="${CSV_FILE}.bak.$(date +%Y%m%d-%H%M%S)"
  local n=1 base=$backup
  while [[ -e $backup ]]; do backup="${base}-$((n++))"; done
  if ! cp -p "$CSV_FILE" "$backup"; then
    $QUIET || err "Could not create backup $backup - CSV NOT updated."
    slog err "event=csv_writeback status=failed file=$(kv "$CSV_FILE") ids=${#NEW_ID[@]} msg=$(kv "backup failed, CSV not updated")"
    return 1
  fi

  # Re-encode to the original encoding and write in place (keeps permissions)
  {
    printf '%s' "$SRC_BOM"
    if [[ $SRC_ENC == UTF-8 ]]; then cat "$OUT_FILE"
    else iconv -f UTF-8 -t "$SRC_ENC" "$OUT_FILE"; fi
  } > "${OUT_FILE}.enc" && cat "${OUT_FILE}.enc" > "$CSV_FILE" \
    && { $QUIET || ok_console "Wrote ${#NEW_ID[@]} Asset ID(s) to $CSV_FILE (backup: $backup)"
         slog notice "event=csv_writeback status=ok file=$(kv "$CSV_FILE") backup=$(kv "$backup") ids=${#NEW_ID[@]}"; } \
    || { $QUIET || err_console "Writing Asset IDs to $CSV_FILE failed - original kept in $backup"
         slog err "event=csv_writeback status=failed file=$(kv "$CSV_FILE") backup=$(kv "$backup") ids=${#NEW_ID[@]}"; }
  rm -f "${OUT_FILE}.enc"
}

# Keep only the newest KEEP_BACKUPS backups of this CSV (<file>.bak.<timestamp>)
rotate_backups() {
  [[ -n ${CSV_FILE:-} ]] && (( KEEP_BACKUPS > 0 )) || return 0
  local b n i suffix
  local -a baks=()
  for b in "${CSV_FILE}".bak.*; do
    [[ -f $b && ! -L $b ]] || continue
    suffix=${b#"${CSV_FILE}".bak.}
    [[ $suffix =~ ^[0-9]{8}-[0-9]{6}(-[0-9]+)?$ ]] || continue   # only our own backups
    baks+=("$b")
  done
  n=${#baks[@]}
  (( n > KEEP_BACKUPS )) || return 0
  mapfile -t baks < <(printf '%s\n' "${baks[@]}" | sort -V)    # oldest first
  for (( i=0; i < n - KEEP_BACKUPS; i++ )); do
    if $DRY_RUN; then
      say "Would remove old backup ${baks[i]} (keeping newest $KEEP_BACKUPS)"
      continue
    fi
    if rm -f -- "${baks[i]}"; then
      $QUIET || printf '%s[ OK ]%s Removed old backup %s (keeping newest %s)\n' "$c_grn" "$c_rst" "${baks[i]}" "$KEEP_BACKUPS"
      slog notice "event=backup_removed file=$(kv "$CSV_FILE") backup=$(kv "${baks[i]}") kept=${KEEP_BACKUPS}"
    else
      warn "Could not remove old backup ${baks[i]}"
    fi
  done
}

log_summary() {
  local status=ok
  if   $INTERRUPTED;        then status=interrupted
  elif ! $SUMMARY_DONE;     then status=aborted
  elif (( failed > 0 ));    then status=failed
  elif $DRY_RUN;            then status=dry_run
  fi
  local level=notice
  case $status in failed|aborted|interrupted) level=err ;; esac
  slog "$level" "event=summary status=${status} file=$(kv "$CSV_FILE") rows=${total} created=${created} updated=${updated} unchanged=${unchanged} skipped=${skipped} failed=${failed} ids_written=${#NEW_ID[@]} duration_s=$(( $(date +%s) - START_TS ))"
}

cleanup() { write_back; rotate_backups; log_summary; rm -f "$WORK_FILE" "$OUT_FILE"; }
trap cleanup EXIT
trap 'say ""; INTERRUPTED=true; warn "Interrupted - saving Asset IDs created so far."; exit 130' INT TERM

# -----------------------------------------------------------------------------
# Main loop
# -----------------------------------------------------------------------------
for (( li=1; li<${#CSV_LINES[@]}; li++ )); do
  line=${CSV_LINES[$li]}
  line_no=$((li + 1))
  [[ -z ${line//[[:space:]]/} ]] && continue
  (( LIMIT > 0 && total >= LIMIT )) && break
  ((total++))

  parse_csv_line "$line"

  name=$(col AssetName)
  [[ -z $name ]] && { report warning skipped "" "" "$line_no" "Line $line_no: empty AssetName - skipped."; ((skipped++)); continue; }

  if [[ -n ${SEEN_NAME[$name]+x} ]]; then
    report warning skipped "$name" "" "$line_no" "Line $line_no: duplicate AssetName '$name' (first seen line ${SEEN_NAME[$name]}) - skipped."
    ((skipped++)); continue
  fi
  SEEN_NAME[$name]=$line_no

  asset_id=""
  (( ID_IDX < ${#FIELDS[@]} )) && asset_id=${FIELDS[$ID_IDX]}
  asset_id=${asset_id//[[:space:]]/}

  # Hostnames: one or several per cell, used as-is (only trimmed)
  split_list "$(col HostName)"; hostnames=(${SPLIT[@]+"${SPLIT[@]}"})
  hostname=${hostnames[0]:-}

  # IP addresses: one or several per cell; invalid ones are reported and left out
  split_list "$(col IpAddress)"
  ips=()
  for v in ${SPLIT[@]+"${SPLIT[@]}"}; do
    if is_valid_ip "$v"; then
      ips+=("$v")
    else
      report warning data_check "$name" "$asset_id" "$line_no" "Line $line_no: '$v' is not a valid IP address - left out."
    fi
  done
  ip=${ips[0]:-}
  serial=$(col SerialNumber)
  inv=$(col InventoryNumber)
  role=$(col ComputerRole)

  # HostName is used as-is. Warn if another asset in this file has the same
  # hostname (compared case-insensitively, like DNS names).
  for h in ${hostnames[@]+"${hostnames[@]}"}; do
    host_key=${h,,}
    [[ -n ${SEEN_HOST[$host_key]+x} && ${SEEN_HOST[$host_key]} != "$name" ]] && \
      report warning data_check "$name" "$asset_id" "$line_no" "Line $line_no: hostname '$h' already used by ${SEEN_HOST[$host_key]}."
    SEEN_HOST[$host_key]=$name
  done

  [[ -n $serial && -n ${SEEN_SERIAL[$serial]+x} ]] && \
    report warning data_check "$name" "$asset_id" "$line_no" "Line $line_no: SerialNumber '$serial' already used by ${SEEN_SERIAL[$serial]}."
  [[ -n $serial ]] && SEEN_SERIAL[$serial]=$name

  [[ -n $inv && -n ${SEEN_INV[$inv]+x} ]] && \
    report warning data_check "$name" "$asset_id" "$line_no" "Line $line_no: InventoryNumber '$inv' already used by ${SEEN_INV[$inv]}."
  [[ -n $inv ]] && SEEN_INV[$inv]=$name

  # Priority: CSV column first, fallback by role / default
  fallback_prio=$DEFAULT_PRIORITY
  [[ ${role,,} == *"domain controller"* ]] && fallback_prio=$DC_PRIORITY
  prio_raw=$(col Priority)
  if [[ -z ${prio_raw//[[:space:]]/} ]]; then
    priority=$fallback_prio
  elif priority=$(priority_to_num "$prio_raw"); then
    :
  else
    priority=$fallback_prio
    report warning data_check "$name" "$asset_id" "$line_no" "Line $line_no: invalid Priority '$prio_raw' - using $(priority_label "$priority")."
  fi

  categories="$(col Category)"
  [[ -n $ASSET_CATEGORIES ]] && categories+="|${ASSET_CATEGORIES}"

  payload=$(jq -n \
    --arg name        "$name" \
    --argjson prio    "$priority" \
    --arg categories  "$categories" \
    --arg owner       "$(col Owner)" \
    --argjson ips       "$(json_array ${ips[@]+"${ips[@]}"})" \
    --argjson hostnames "$(json_array ${hostnames[@]+"${hostnames[@]}"})" \
    --argjson withcf  "$WITH_CUSTOM_FIELDS" \
    --argjson withgeo "$WITH_GEO" \
    --arg inv   "$inv" \
    --arg sn    "$serial" \
    --arg os    "$(col OperatingSystem)" \
    --arg st    "$(col Status)" \
    --arg ou    "$(col OrganizationalUnit)" \
    --arg cc    "$(col CostCenter)" \
    --arg site  "$(col Site)" \
    --arg scan  "$(to_iso_date "$(col LastScan)")" \
    --arg mtype "$(col MachineType)" \
    --arg role  "$role" \
    --arg ciso  "$(col CountryCode)" \
    --arg cname "$(col Country)" \
    --arg city  "$(col City)" \
    --arg lat   "$(col Latitude)" \
    --arg lon   "$(col Longitude)" \
    --arg reg   "$(col Region)" \
    --arg tz    "$(col TimeZone)" \
    '
    def sf($k; $v): if $v == "" then {} else {($k): {type: "STRING", values: [$v]}} end;
    {
      name:     $name,
      priority: $prio,
      category: ($categories | split("[|,]"; null) | map(gsub("^\\s+|\\s+$"; ""))
                 | map(select(. != "")) | unique),
      details: {
        type:          "machine",
        owner:         $owner,
        ip_addresses:  $ips,
        hostnames:     $hostnames,
        mac_addresses: []
      }
    }
    | if $withcf then .details.custom_fields = (
          sf("inventory_number";   $inv)
        + sf("serial_number";      $sn)
        + sf("operating_system";   $os)
        + sf("status";             $st)
        + sf("organizational_unit";$ou)
        + sf("cost_center";        $cc)
        + sf("site";               $site)
        + sf("last_scan";          $scan)
        + sf("machine_type";       $mtype)
        + sf("computer_role";      $role)
      ) else . end
    | if $withgeo and ($lat != "" or $city != "" or $ciso != "") then .details.geo_info = {
          city_name:        $city,
          country_iso_code: $ciso,
          country_name:     $cname,
          region:           $reg,
          time_zone:        $tz,
          latitude:         ($lat | tonumber? // null),
          longitude:        ($lon | tonumber? // null)
      } else . end
    ') || { report err failed "$name" "$asset_id" "$line_no" "Line $line_no: could not build JSON for '$name'."; ((failed++)); continue; }

  if $DRY_RUN; then
    if [[ -n $asset_id ]]; then action="UPDATE id=$asset_id"; else action="CREATE"; fi
    say "----- $name (line $line_no) -> $action -----"
    say "$payload"
    continue
  fi

  # ---------------- Update (row already has an AssetId) ----------------------
  if [[ -n $asset_id ]]; then
    if $CREATE_ONLY; then
      report info skipped "$name" "$asset_id" "$line_no" "$name has AssetId $asset_id (--create-only)"; ((skipped++)); continue
    fi
    update_asset "$asset_id" "$name" "$line_no" "$payload" false
    case $UPD_RESULT in
      updated)   ((updated++));   continue ;;
      unchanged) ((unchanged++)); continue ;;
      failed)    ((failed++));    continue ;;
      not_found)
        report warning not_found "$name" "$asset_id" "$line_no" "$name: AssetId $asset_id not found in Graylog - creating it again." ;;
    esac
  fi

  # ---------------- Create ---------------------------------------------------
  api POST "$API_PATH" "$payload"
  case $HTTP in
    200|201)
      new_id=$(extract_id)
      [[ -z $new_id ]] && new_id=$(lookup_id_by_name "$name")
      if [[ -n $new_id ]]; then
        NEW_ID[$li]=$new_id
        report info created "$name" "$new_id" "$line_no" "$name created (id: $new_id)"
      else
        report warning created "$name" "" "$line_no" "$name created, but no ID returned - could not store it in the CSV."
      fi
      ((created++)) ;;
    400|409)
      msg=$(api_msg)
      if grep -qiE 'exist|duplicate|unique' <<<"$msg"; then
        # Asset exists in Graylog but its ID is not in the CSV: look it up
        existing_id=$(lookup_id_by_name "$name")
        if [[ -z $existing_id ]]; then
          report warning skipped "$name" "" "$line_no" "$name already exists, but its ID could not be found - skipped. ($msg)"
          ((skipped++))
        elif $CREATE_ONLY; then
          NEW_ID[$li]=$existing_id
          report info skipped "$name" "$existing_id" "$line_no" "$name already exists (id: $existing_id) - ID stored in CSV"
          ((skipped++))
        else
          NEW_ID[$li]=$existing_id
          update_asset "$existing_id" "$name" "$line_no" "$payload" true
          case $UPD_RESULT in
            updated)   ((updated++)) ;;
            unchanged) ((unchanged++)) ;;
            failed)    ((failed++)) ;;
            not_found) report err update_failed "$name" "$existing_id" "$line_no" "$name: linked to id $existing_id, but it disappeared before the update"
                       ((failed++)) ;;
          esac
        fi
      else
        report err create_failed "$name" "" "$line_no" "$name: create failed, HTTP $HTTP - $msg"; ((failed++))
      fi ;;
    *)
      report err create_failed "$name" "" "$line_no" "$name: create failed, HTTP $HTTP - $(api_msg)"; ((failed++)) ;;
  esac
done

# -----------------------------------------------------------------------------
# Summary (CSV write-back happens in the EXIT trap)
# -----------------------------------------------------------------------------
say ""
say "================ Summary ================"
say " Rows processed : $total"
if $DRY_RUN; then
  say " Mode           : DRY RUN (nothing sent, CSV unchanged)"
else
  say " Created        : $created"
  say " Updated        : $updated"
  say " Unchanged      : $unchanged"
  say " Skipped        : $skipped"
  say " Failed         : $failed"
fi
say "========================================="
SUMMARY_DONE=true
(( failed > 0 )) && exit 2
exit 0
