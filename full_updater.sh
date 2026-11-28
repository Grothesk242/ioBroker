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
    printf "${RED}Error: Another instance of full_updater is already running.${NC}\n"
    exit 1
fi

# Detect Docker containers only (where apt-get should not be used)
if [[ -f "/.dockerenv" ]] || [[ "$(systemd-detect-virt --container 2>/dev/null)" == "docker" ]]; then
    IS_CONTAINER=true
    printf "${YELLOW}Docker container detected.${NC}\n"
    printf "${YELLOW}OS package updates (apt-get) will be skipped.${NC}\n\n"
fi

# Cleanup temporary files and restart ioBroker if it was stopped
cleanup() {
    [[ -n "${UPDATE_LOG:-}" ]] && rm -f "${UPDATE_LOG:-}"
    if [[ "$IOB_WAS_STOPPED" == true ]]; then
        printf "${YELLOW}Restarting ioBroker after error...${NC}\n"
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
        printf "${RED}Error: Node.js binary not found. Capabilities were not set, please run 'iob fix'.${NC}\n"
        return 1
    fi

    local capbnd caps=() name bit
    capbnd=$(awk '/^CapBnd:/ {print $2}' /proc/self/status 2>/dev/null || echo "")
    for name in cap_net_admin:12 cap_net_bind_service:10 cap_net_raw:13; do
        bit=${name#*:}
        if [[ -z "$capbnd" ]] || (((16#$capbnd >> bit) & 1)); then
            caps+=("${name%%:*}")
        else
            printf "${YELLOW}Warning: ${name%%:*} is not available on this system and was not granted to Node.js.${NC}\n"
        fi
    done
    if [[ ${#caps[@]} -eq 0 ]]; then
        printf "${RED}Error: No capabilities can be granted to Node.js. Adapters that need privileged ports or raw sockets will not work.${NC}\n"
        return 1
    fi

    local caps_arg
    caps_arg="$(
        IFS=,
        echo "${caps[*]}"
    )+eip"
    printf "${YELLOW}Granting $caps_arg to $node_bin...${NC}\n"
    if ! sudo setcap "$caps_arg" "$node_bin"; then
        printf "${RED}Error: Failed to set the capabilities. Adapters that need privileged ports or raw sockets will not work until you run 'iob fix'.${NC}\n"
        return 1
    fi
    printf "${GREEN}Done.${NC}\n\n"
    echo ""
    return 0
}

# Stop ioBroker and wait until js-controller has terminated
stop_iobroker() {
    local stop_result=0

    printf "${YELLOW}Stopping ioBroker...${NC}\n\n"

    timeout --foreground --kill-after=10s \
        "${STOP_TIMEOUT}s" iobroker stop || stop_result=$?

    if ((stop_result != 0)); then
        printf "${YELLOW}Warning: 'iobroker stop' returned status %d or exceeded the timeout. Checking whether js-controller has stopped nevertheless.${NC}\n" \
            "$stop_result"
    fi

    if ! wait_for_js_controller_stop; then
        printf "${RED}Error: js-controller is still running.${NC}\n"
        return 1
    fi

    IOB_WAS_STOPPED=true
    return 0
}

# Function to wait until js-controller is fully stopped
wait_for_js_controller_stop() {
    printf "${YELLOW}Waiting until js-controller is fully stopped...${NC}"
    local elapsed=0

    while pgrep -f "iobroker.js-controller" >/dev/null; do
        if [ "$elapsed" -ge "$STOP_TIMEOUT" ]; then
            printf "\n${RED}Timeout: js-controller did not stop within ${STOP_TIMEOUT} seconds.${NC}\n"
            return 1
        fi

        printf "."
        sleep 1
        elapsed=$((elapsed + 1))
    done

    printf "\n${GREEN}Done.${NC}\n\n"
    return 0
}

# Function to wait until js-controller is fully started
wait_for_js_controller_start() {
    printf "${YELLOW}Waiting until js-controller is fully started...${NC}"
    local elapsed=0

    # Get hostname from iobroker.json using node (handles nested JSON)
    local IOB_HOST
    IOB_HOST=$(node -e 'const c=require("/opt/iobroker/iobroker-data/iobroker.json");console.log((c.system&&c.system.hostname)||require("os").hostname())' 2>/dev/null || hostname)

    while true; do
        if [[ "$elapsed" -ge "$START_TIMEOUT" ]]; then
            printf "\n${RED}Timeout: js-controller did not become alive within ${START_TIMEOUT} seconds.${NC}\n"
            return 1
        fi

        # Check if host is alive
        local alive_status
        alive_status=$(iobroker state getvalue "system.host.${IOB_HOST}.alive" 2>/dev/null || echo "false")

        if [[ "$alive_status" == "true" ]]; then
            # Additional wait time after upgrade
            sleep 5
            printf "\n${GREEN}Done.${NC}\n\n"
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
    hostname -I 2>/dev/null | tr ' ' "\n" | grep -qxF "$db_host" && return 1
    return 0
}

# Prüft, ob ein Debian-Paket wirklich installiert ist
pkg_installed() {
    dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q 'ok installed'
}

reboot_check() {
    printf "${BLUE}=============================================================================${NC}\n"

    # --- Check: benötigte Pakete -------------------------------------------
    local missing=()
    pkg_installed reboot-notifier || missing+=(reboot-notifier)
    pkg_installed needrestart || missing+=(needrestart)

    if ((${#missing[@]} > 0)); then
        printf "${YELLOW}NOTE: Reboot detection is incomplete, the following package(s) are missing:${NC}\n"
        printf "${YELLOW}  %s${NC}\n" "${missing[*]}"
        printf "${YELLOW}Please install with:${NC}\n"
        printf "${GREEN}  sudo apt install %s${NC}\n" "${missing[*]}"
        echo ""
    fi

    # --- Check: Reboot-Marker ----------------------------------------------
    if [[ -f /var/run/reboot-required ]]; then
        printf "${RED}IMPORTANT: The system needs to be REBOOTED to complete the changes!${NC}\n"
        echo ""
        printf "${YELLOW}Please execute the following command:${NC}\n"
        printf "${GREEN}sudo reboot${NC}\n"
    else
        printf "${GREEN}All updates have been installed successfully. No reboot required.${NC}\n"
    fi
}

# Header
printf "${BLUE}=============================================================================${NC}\n"
printf "${BLUE}===                         System Update Script                          ===${NC}\n"
printf "${BLUE}=============================================================================${NC}\n"
echo ""

# 1. Update package lists
if [[ "$IS_CONTAINER" == false ]]; then

    printf "${YELLOW}1. Updating package lists...${NC}\n\n"

    if ! sudo apt-get update; then
        printf "${RED}Error: Failed to update package lists.${NC}\n"
        exit 1
    fi

    printf "${GREEN}Done.${NC}\n"
    echo ""

    # Check if nodejs will be updated
    if sudo apt-get --dry-run "$APT_COMMAND" | grep -qE "^Inst nodejs "; then
        nodejs_update=true
    fi

    # Stop ioBroker before upgrading nodejs
    if [[ "$nodejs_update" == true ]]; then
        if ! stop_iobroker; then
            printf "${RED}Error: Failed to stop ioBroker properly.${NC}\n"
            exit 1
        fi
    fi

    printf "${YELLOW}2. Performing system upgrade...${NC}\n\n"

    if ! sudo apt-get "$APT_COMMAND" -y; then
        printf "${RED}Error: System upgrade failed.${NC}\n"
        exit 1
    fi

    printf "${GREEN}Done.${NC}\n"
    echo ""

else

    printf "${YELLOW}Skipping OS package updates because a Docker container was detected.${NC}\n\n"

fi

# If nodejs was updated, restore capabilities and start ioBroker again
if [[ "$nodejs_update" == true && "$IS_CONTAINER" == false ]]; then

    printf "${YELLOW}nodejs has been updated. Restoring Node.js capabilities...${NC}\n\n"

    if ! set_node_capabilities; then
        printf "${YELLOW}Warning: Capabilities could not be set. ioBroker will still be started, but adapters that need privileged ports or raw sockets will not work until you run 'iob fix'.${NC}\n"
    fi

    printf "${YELLOW}Starting ioBroker...${NC}\n\n"

    if ! iobroker start; then
        printf "${RED}Error: Failed to start ioBroker.${NC}\n"
        exit 1
    fi

    if ! wait_for_js_controller_start; then
        printf "${RED}Error: ioBroker did not start properly.${NC}\n"
        exit 1
    fi
    IOB_WAS_STOPPED=false
fi

# 3. Check and install ioBroker updates
printf "${YELLOW}3. Checking for ioBroker updates...${NC}\n\n"

UPDATE_LOG=$(mktemp -t full_updater.XXXXXX.log) || {
    printf "${RED}Error: Failed to create temporary file.${NC}\n"
    exit 1
}
iobroker update >"$UPDATE_LOG" 2>&1 || true

# Check if js-controller needs to be updated
if grep -q "js-controller.*Updatable" "$UPDATE_LOG"; then
    # Skip upgrade self on Multihost Secondary
    if is_multihost_secondary; then
        printf "${YELLOW}Warning: This is a Multihost Secondary.${NC}\n"
        printf "${YELLOW}To update a Multihost Secondary, you must first update the Primary system.${NC}\n"
        printf "${YELLOW}After the Primary is updated, manually run the following command on each Secondary:${NC}\n"
        printf "${GREEN}iob upgrade self${NC}\n\n"

    elif [[ "$IS_CONTAINER" == true ]]; then
        printf "${YELLOW}Warning: In Docker, 'upgrade self' should be done via the image's maintenance mode. Skipping.${NC}\n"
    else
        printf "${YELLOW}js-controller needs to be updated. Stopping ioBroker...${NC}\n"

        if ! stop_iobroker; then
            printf "${RED}Error: Failed to stop ioBroker properly.${NC}\n"
            exit 1
        fi

        printf "${YELLOW}Updating js-controller...${NC}\n"
        if ! iobroker upgrade self; then
            printf "${RED}Error: Failed to update js-controller.${NC}\n"
            exit 1
        fi
        printf "${GREEN}Done.${NC}\n"
        echo ""
        printf "${YELLOW}Note: After upgrading the Primary, you must also run 'iob upgrade self' on all Secondary hosts!${NC}\n"
        echo ""
        printf "${YELLOW}Starting ioBroker...${NC}\n"
        if ! iobroker start; then
            printf "${RED}Error: Failed to start ioBroker.${NC}\n"
            exit 1
        fi
        if ! wait_for_js_controller_start; then
            printf "${RED}Error: ioBroker did not start properly.${NC}\n"
            exit 1
        fi
        IOB_WAS_STOPPED=false
    fi
fi
if is_multihost_secondary; then
    printf "${YELLOW}Warning: This is a Secondary host. Some adapters may require a newer js-controller.${NC}\n"
    printf "${YELLOW}Ensure the Primary is updated first, then run 'iob upgrade self' on this host.${NC}\n"
    echo ""
fi
# Install all other ioBroker updates
printf "${YELLOW}Installing ioBroker updates...${NC}\n"
if ! iobroker upgrade --all; then
    printf "${RED}Error: Failed to install ioBroker updates.${NC}\n"
    exit 1
fi
printf "${GREEN}Done.${NC}\n"
echo ""

# 4. Check if a reboot is required (skipped in Docker containers)
if [[ "$IS_CONTAINER" == false ]]; then
    printf "${YELLOW}4. Checking reboot requirements...${NC}\n\n"
    reboot_check
    echo ""
fi
