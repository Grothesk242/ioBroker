#!/usr/bin/env bash
set -euo pipefail

# Define colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Configuration
STOP_TIMEOUT=300
START_TIMEOUT=120
APT_COMMAND="upgrade"
IS_CONTAINER=false
nodejs_update=false
IOB_WAS_STOPPED=false # Track if ioBroker was stopped to restart on error

# Prevent parallel execution
# (Exit codes: 130 = SIGINT (Ctrl+C), 143 = SIGTERM)
LOCK_FILE="/tmp/full_updater.lock"

exec 200>"$LOCK_FILE"

if ! flock -n 200; then
    printf '%sError: Another instance of full_updater is already running.%s\n' "${RED}" "${NC}"
    exit 1
fi

# Detect Docker containers only (where apt-get should not be used)
if [[ -f "/.dockerenv" ]] || [[ "$(systemd-detect-virt --container 2>/dev/null)" == "docker" ]]; then
    IS_CONTAINER=true
    printf '%sDocker container detected.%s\n' "${YELLOW}" "${NC}"
    printf '%sOS package updates (apt-get) will be skipped.%s\n\n' "${YELLOW}" "${NC}"
fi

# Cleanup temporary files and restart ioBroker if it was stopped
cleanup() {
    [[ -n "${UPDATE_LOG:-}" ]] && rm -f "${UPDATE_LOG:-}"
    if [[ "$IOB_WAS_STOPPED" == true ]]; then
        printf '%sRestarting ioBroker after error...%s\n' "${YELLOW}" "${NC}"
        iobroker start >/dev/null 2>&1 || true
    fi
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Clear screen only when running interactively
if [[ -t 1 ]]; then
    clear || true
fi

# --- Capabilities ---
set_node_capabilities() {
    local node_bin
    node_bin=$(readlink -f "$(command -v node)" 2>/dev/null || echo "")
    if [[ -z "$node_bin" ]]; then
        printf "%sError: Node.js binary not found. Capabilities were not set, please run 'iob fix'.%s\n" "${RED}" "${NC}"
        return 1
    fi

    local capbnd caps=() name bit
    capbnd=$(awk '/^CapBnd:/ {print $2}' /proc/self/status 2>/dev/null || echo "")
    for name in cap_net_admin:12 cap_net_bind_service:10 cap_net_raw:13; do
        bit=${name#*:}
        if [[ -z "$capbnd" ]] || (((16#$capbnd >> bit) & 1)); then
            caps+=("${name%%:*}")
        else
    printf "%sWarning: ${name%%:*} is not available on this system and was not granted to Node.js.%s\n" "${YELLOW}" "${NC}"
        fi
    done
    if [[ ${#caps[@]} -eq 0 ]]; then
        printf '%sError: No capabilities can be granted to Node.js. Adapters that need privileged ports or raw sockets will not work.%s\n' "${RED}" "${NC}"
        return 1
    fi

    local caps_arg
    caps_arg="$(
        IFS=,
        echo "${caps[*]}"
    )+eip"
printf "%sGranting $caps_arg to $node_bin...%s\n" "${YELLOW}" "${NC}"
    if ! sudo setcap "$caps_arg" "$node_bin"; then
        printf "%sError: Failed to set the capabilities. Adapters that need privileged ports or raw sockets will not work until you run 'iob fix'.%s\n" "${RED}" "${NC}"
        return 1
    fi
    printf '%sDone.%s\n\n' "${GREEN}" "${NC}"
    echo ""
    return 0
}

# Stop ioBroker and wait until js-controller has terminated
stop_iobroker() {
    local stop_result=0

    printf '%sStopping ioBroker...%s\n\n' "${YELLOW}" "${NC}"

    timeout --foreground --kill-after=10s \
        "${STOP_TIMEOUT}s" iobroker stop || stop_result=$?

    if ((stop_result != 0)); then
        printf "%sWarning: 'iobroker stop' returned status %d or exceeded the timeout. Checking whether js-controller has stopped nevertheless.%s\n" "${YELLOW}" "${NC}" \
            "$stop_result"
    fi

    if ! wait_for_js_controller_stop; then
        printf '%sError: js-controller is still running.%s\n' "${RED}" "${NC}"
        return 1
    fi

    IOB_WAS_STOPPED=true
    return 0
}

# Function to wait until js-controller is fully stopped
wait_for_js_controller_stop() {
    printf '%sWaiting until js-controller is fully stopped...%s' "${YELLOW}" "${NC}"
    local elapsed=0

    while pgrep -f "iobroker.js-controller" >/dev/null; do
        if [ "$elapsed" -ge "$STOP_TIMEOUT" ]; then
        printf "\n%sTimeout: js-controller did not stop within %s seconds.%s\n" "${RED}" "${STOP_TIMEOUT}" "${NC}"
            return 1
        fi

        printf "."
        sleep 1
        elapsed=$((elapsed + 1))
    done

    printf '\n%sDone.%s\n\n' "${GREEN}" "${NC}"
    return 0
}

# Function to wait until js-controller is fully started
wait_for_js_controller_start() {
    printf '%sWaiting until js-controller is fully started...%s' "${YELLOW}" "${NC}"
    local elapsed=0

    # Get hostname from iobroker.json using node (handles nested JSON)
    local IOB_HOST
    IOB_HOST=$(node -e 'const c=require("/opt/iobroker/iobroker-data/iobroker.json");console.log((c.system&&c.system.hostname)||require("os").hostname())' 2>/dev/null || hostname)

    while true; do
        if [[ "$elapsed" -ge "$START_TIMEOUT" ]]; then
        printf "\n%sTimeout: js-controller did not become alive within %s seconds.%s\n" "${RED}" "${START_TIMEOUT}" "${NC}"
            return 1
        fi

        # Check if host is alive
        local alive_status
        alive_status=$(iobroker state getvalue "system.host.${IOB_HOST}.alive" 2>/dev/null || echo "false")

        if [[ "$alive_status" == "true" ]]; then
            # Additional wait time after upgrade
            sleep 5
            printf '\n%sDone.%s\n\n' "${GREEN}" "${NC}"
            return 0
        fi

        printf "."
        sleep 2
        elapsed=$((elapsed + 2))
    done
}

# Check if this is a Multihost Secondary (using node to parse JSON)
is_multihost_secondary() {
    local db_host
    db_host=$(node -e 'const c=require("/opt/iobroker/iobroker-data/iobroker.json");const h=c.objects&&c.objects.host;console.log(Array.isArray(h)?h[0]:(h||""))' 2>/dev/null || echo "")
    local db_ip
    db_ip=$(getent ahosts "$db_host" 2>/dev/null | awk '{print $1; exit}')
    [[ -n "$db_ip" ]] && db_host="$db_ip"
    case "$db_host" in
    "" | 127.0.0.1 | localhost | 0.0.0.0 | ::1) return 1 ;;
    esac
    # Check if db_host is the host's own IP
    hostname -I 2>/dev/null | tr ' ' '\n' | grep -qxF "$db_host" && return 1
    return 0
}

# Prüft, ob ein Debian-Paket wirklich installiert ist
pkg_installed() {
    dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q 'ok installed'
}

reboot_check() {
    printf '%s=============================================================================%s\n' "${BLUE}" "${NC}"

    # --- Check: benötigte Pakete -------------------------------------------
    local missing=()
    pkg_installed reboot-notifier || missing+=(reboot-notifier)
    pkg_installed needrestart || missing+=(needrestart)

    if ((${#missing[@]} > 0)); then
        printf '%sNOTE: Reboot detection is incomplete, the following package(s) are missing:%s\n' "${YELLOW}" "${NC}"
        printf '%s  %s%s\n' "${YELLOW}" "${NC}"  "${missing[*]}"
        printf '%sPlease install with:%s\n' "${YELLOW}" "${NC}"
        printf '%s  sudo apt install %s%s\n' "${GREEN}" "${NC}"  "${missing[*]}"
        echo ""
    fi

    # --- Check: Reboot-Marker ----------------------------------------------
    if [[ -f /var/run/reboot-required ]]; then
        printf '%sIMPORTANT: The system needs to be REBOOTED to complete the changes!%s\n' "${RED}" "${NC}"
        echo ""
        printf '%sPlease execute the following command:%s\n' "${YELLOW}" "${NC}"
        printf '%ssudo reboot%s\n' "${GREEN}" "${NC}"
    else
        printf '%sAll updates have been installed successfully. No reboot required.%s\n' "${GREEN}" "${NC}"
    fi
}

# Header
printf '%s=============================================================================%s\n' "${BLUE}" "${NC}"
printf '%s===                         System Update Script                          ===%s\n' "${BLUE}" "${NC}"
printf '%s=============================================================================%s\n' "${BLUE}" "${NC}"
echo ""

# 1. Update package lists
if [[ "$IS_CONTAINER" == false ]]; then

    printf '%s1. Updating package lists...%s\n\n' "${YELLOW}" "${NC}"

    if ! sudo apt-get update; then
        printf '%sError: Failed to update package lists.%s\n' "${RED}" "${NC}"
        exit 1
    fi

    printf '%sDone.%s\n' "${GREEN}" "${NC}"
    echo ""

    # Check if nodejs will be updated
    if sudo apt-get --dry-run "$APT_COMMAND" | grep -qE "^Inst nodejs "; then
        nodejs_update=true
    fi

    # Stop ioBroker before upgrading nodejs
    if [[ "$nodejs_update" == true ]]; then
        if ! stop_iobroker; then
            printf '%sError: Failed to stop ioBroker properly.%s\n' "${RED}" "${NC}"
            exit 1
        fi
    fi

    printf '%s2. Performing system upgrade...%s\n\n' "${YELLOW}" "${NC}"

    if ! sudo apt-get "$APT_COMMAND" -y; then
        printf '%sError: System upgrade failed.%s\n' "${RED}" "${NC}"
        exit 1
    fi

    printf '%sDone.%s\n' "${GREEN}" "${NC}"
    echo ""

else

    printf '%sSkipping OS package updates because a Docker container was detected.%s\n\n' "${YELLOW}" "${NC}"

fi

# If nodejs was updated, restore capabilities and start ioBroker again
if [[ "$nodejs_update" == true && "$IS_CONTAINER" == false ]]; then

    printf '%snodejs has been updated. Restoring Node.js capabilities...%s\n\n' "${YELLOW}" "${NC}"

    if ! set_node_capabilities; then
        printf "%sWarning: Capabilities could not be set. ioBroker will still be started, but adapters that need privileged ports or raw sockets will not work until you run 'iob fix'.%s\n" "${YELLOW}" "${NC}"
    fi

    printf '%sStarting ioBroker...%s\n\n' "${YELLOW}" "${NC}"

    if ! iobroker start; then
        printf '%sError: Failed to start ioBroker.%s\n' "${RED}" "${NC}"
        exit 1
    fi

    if ! wait_for_js_controller_start; then
        printf '%sError: ioBroker did not start properly.%s\n' "${RED}" "${NC}"
        exit 1
    fi
    IOB_WAS_STOPPED=false
fi

# 3. Check and install ioBroker updates
printf '%s3. Checking for ioBroker updates...%s\n\n' "${YELLOW}" "${NC}"

UPDATE_LOG=$(mktemp -t full_updater.XXXXXX.log) || {
    printf '%sError: Failed to create temporary file.%s\n' "${RED}" "${NC}"
    exit 1
}
iobroker update >"$UPDATE_LOG" 2>&1 || true

# Check if js-controller needs to be updated
if grep -q "js-controller.*Updatable" "$UPDATE_LOG"; then
    # Skip upgrade self on Multihost Secondary
    if is_multihost_secondary; then
        printf '%sWarning: This is a Multihost Secondary.%s\n' "${YELLOW}" "${NC}"
        printf '%sTo update a Multihost Secondary, you must first update the Primary system.%s\n' "${YELLOW}" "${NC}"
        printf '%sAfter the Primary is updated, manually run the following command on each Secondary:%s\n' "${YELLOW}" "${NC}"
        printf '%siob upgrade self%s\n\n' "${GREEN}" "${NC}"

    elif [[ "$IS_CONTAINER" == true ]]; then
        printf "%sWarning: In Docker, 'upgrade self' should be done via the image's maintenance mode. Skipping.%s\n" "${YELLOW}" "${NC}"
    else
        printf '%sjs-controller needs to be updated. Stopping ioBroker...%s\n' "${YELLOW}" "${NC}"

        if ! stop_iobroker; then
            printf '%sError: Failed to stop ioBroker properly.%s\n' "${RED}" "${NC}"
            exit 1
        fi

        printf '%sUpdating js-controller...%s\n' "${YELLOW}" "${NC}"
        if ! iobroker upgrade self; then
            printf '%sError: Failed to update js-controller.%s\n' "${RED}" "${NC}"
            exit 1
        fi
        printf '%sDone.%s\n' "${GREEN}" "${NC}"
        echo ""
        printf "%sNote: After upgrading the Primary, you must also run 'iob upgrade self' on all Secondary hosts!%s\n" "${YELLOW}" "${NC}"
        echo ""
        printf '%sStarting ioBroker...%s\n' "${YELLOW}" "${NC}"
        if ! iobroker start; then
            printf '%sError: Failed to start ioBroker.%s\n' "${RED}" "${NC}"
            exit 1
        fi
        if ! wait_for_js_controller_start; then
            printf '%sError: ioBroker did not start properly.%s\n' "${RED}" "${NC}"
            exit 1
        fi
        IOB_WAS_STOPPED=false
    fi
fi
if is_multihost_secondary; then
    printf '%sWarning: This is a Secondary host. Some adapters may require a newer js-controller.%s\n' "${YELLOW}" "${NC}"
    printf "%sEnsure the Primary is updated first, then run 'iob upgrade self' on this host.%s\n" "${YELLOW}" "${NC}"
    echo ""
fi
# Install all other ioBroker updates
printf '%sInstalling ioBroker updates...%s\n' "${YELLOW}" "${NC}"
if ! iobroker upgrade --all; then
    printf '%sError: Failed to install ioBroker updates.%s\n' "${RED}" "${NC}"
    exit 1
fi
printf '%sDone.%s\n' "${GREEN}" "${NC}"
echo ""

# 4. Check if a reboot is required (skipped in Docker containers)
if [[ "$IS_CONTAINER" == false ]]; then
    printf '%s4. Checking reboot requirements...%s\n\n' "${YELLOW}" "${NC}"
    reboot_check
    echo ""
fi
