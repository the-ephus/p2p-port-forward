#!/bin/bash

# CONFIGURATION (each can also be set as an environment variable, e.g. CONTAINER=transmission)
CONTAINER="${CONTAINER:-qbittorrent}" # exact name of your torrent container in unRAID
LISTENING_PORT="${LISTENING_PORT:-6881}" # host port mapped to the container in the Docker tab (Proton delivers incoming traffic here)
WEBUI_PORT="${WEBUI_PORT:-8080}" # qBittorrent WebUI port inside the container, used to set its listening port
WGTUNNEL="${WGTUNNEL:-10.2.0.1}" # wireguard local tunnel network pool, found in unRAID VPN manager. Copy this address and change the final octet to 1 instead of 0.
LOGFILE="${LOGFILE:-/var/log/natpmp_forward.log}" # /var/log will log to RAM, which is ideal. Avoid logging to the USB flash drive.
LOG_MAX_BYTES="${LOG_MAX_BYTES:-5000000}" # log is cleared once it gets bigger than this (5 MB)
INTERVAL="${INTERVAL:-45}" # script loop frequency, in seconds. Proton mappings only last 60s, so keep this under 60

# Unraid releases this script has been tested on, separated by spaces. It needs Unraid 7.4 or later. It still runs on
# releases below 7.4, newer than the newest one listed here, or pre-releases (beta, rc), but shows one warning
# notification, because Unraid updates change Docker and its firewall chains, which the forwarding rules rely on.
TESTED_UNRAID="${TESTED_UNRAID:-7.4.0 7.4.1}"
MIN_UNRAID="7.4"

mkdir -p "$(dirname "$LOGFILE")"

# Check the settings before starting
fail() { echo "ERROR: $1" | tee -a "$LOGFILE"; exit 1; }
[[ "$CONTAINER" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]] || fail "CONTAINER '$CONTAINER' is not a valid container name."
[[ "$LISTENING_PORT" =~ ^[1-9][0-9]*$ ]] && (( LISTENING_PORT <= 65535 )) || fail "LISTENING_PORT must be a number from 1 to 65535."
[[ "$WEBUI_PORT" =~ ^[1-9][0-9]*$ ]] && (( WEBUI_PORT <= 65535 )) || fail "WEBUI_PORT must be a number from 1 to 65535."
[[ "$WGTUNNEL" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || fail "WGTUNNEL '$WGTUNNEL' is not an IP address (for example 10.2.0.1)."
[[ "$INTERVAL" =~ ^[1-9][0-9]*$ ]] && (( INTERVAL >= 5 && INTERVAL < 60 )) || fail "INTERVAL must be from 5 to 59 seconds (Proton mappings last 60s)."
[[ "$LOG_MAX_BYTES" =~ ^[1-9][0-9]*$ ]] || fail "LOG_MAX_BYTES must be a positive number."
[[ "$TESTED_UNRAID" =~ ^[0-9]+(\.[0-9]+)*( [0-9]+(\.[0-9]+)*)*$ ]] || fail "TESTED_UNRAID must be release numbers separated by spaces, for example \"7.4.0 7.4.1\"."

# True if release number $1 is lower than $2 (numbers only, such as 7.4.1; 7.10 is newer than 7.9)
version_lt() {
    [[ "$1" != "$2" && "$(printf '%s\n' "$1" "$2" | sort -V | head -n1)" == "$1" ]]
}

# Firewall rules added by this script carry this comment, so they can be found and replaced
TAG="p2p-port-forward:$CONTAINER"

# Delete this script's rules from a chain: remove_rules <table> <chain>
# Each rule is deleted by its full rule spec, not by line number, so a second copy of the script (for another
# container) or Docker changing the chain at the same moment can't make it delete the wrong rule
remove_rules() {
    local rule rules
    mapfile -t rules < <(iptables -w -t "$1" -S "$2" 2>/dev/null)
    for rule in "${rules[@]}"; do
        rule="${rule//\"/}" # iptables -S quotes the comment; the tag has no spaces, so the quotes can go
        [[ "$rule " == "-A $2 "*" --comment $TAG "* ]] || continue
        # shellcheck disable=SC2086 # split the rule into its arguments
        iptables -w -t "$1" -D ${rule#-A }
    done
}

# Check (-C) or insert (-I) the rules that send LISTENING_PORT to the forwarded port: forward_rules <-C|-I> <container IP> <port>
# Proton delivers to LISTENING_PORT, Docker's own rule would send that to the container's LISTENING_PORT, and Docker drops
# traffic to ports the container doesn't publish, so both a DNAT and an ACCEPT are needed
forward_rules() {
    local proto status=0
    for proto in tcp udp; do
        iptables -w -t nat "$1" DOCKER -p "$proto" --dport "$LISTENING_PORT" -m comment --comment "$TAG" -j DNAT --to-destination "$2:$3" || status=1
        iptables -w "$1" DOCKER-USER -d "$2" -p "$proto" --dport "$3" -m comment --comment "$TAG" -j ACCEPT || status=1
    done
    return $status
}

# Remove this script's forwarding rules (when it stops, or while the container is down, since its IP can go to another container)
clear_forwarding() {
    remove_rules nat DOCKER
    remove_rules filter DOCKER-USER
}

# Set qBittorrent's listening port through the WebUI API: set_client_port <port>
set_client_port() {
    local current code
    current=$(timeout 30 docker exec "$CONTAINER" curl -s "http://localhost:$WEBUI_PORT/api/v2/app/preferences" | grep -oP '"listen_port":\K[0-9]+')
    if [[ -z "$current" ]]; then
        echo "Could not read qBittorrent's settings. Check WEBUI_PORT and tick 'Bypass authentication for clients on localhost' in qBittorrent's WebUI settings." | tee -a "$LOGFILE"
        return 1
    fi
    [[ "$current" == "$1" ]] && return 0
    code=$(timeout 30 docker exec "$CONTAINER" curl -s -o /dev/null -w '%{http_code}' --data-urlencode "json={\"listen_port\":$1}" "http://localhost:$WEBUI_PORT/api/v2/app/setPreferences")
    if [[ "$code" != "200" ]]; then
        echo "Could not set qBittorrent's listening port (HTTP ${code:-no response})." | tee -a "$LOGFILE"
        return 1
    fi
    echo "qBittorrent listening port changed from $current to $1" | tee -a "$LOGFILE"
}

# Only one copy per container may run (array restarts can start a second one)
exec 9>"/var/run/natpmp_forward_${CONTAINER}.lock"
if ! flock -n 9; then
    echo "Another copy is already running. Exiting." | tee -a "$LOGFILE"
    exit 0
fi

# Everything below runs with the lock hidden from child processes (9>&- at the end),
# so an aborted script never leaves a leftover sleep or docker command holding it
{
    # Remove the forwarding rules when the script is aborted or stopped
    trap 'kill $! 2>/dev/null; clear_forwarding; exit 0' TERM INT

    # User Scripts' "Abort Script" button ends the script with kill -9 (the TERM it sends first goes to the shell
    # that started the script, not to the script), and a trap can't catch that. A detached watcher survives the
    # kill and removes the rules once this script is gone, however it ended.
    export -f remove_rules clear_forwarding; export TAG
    setsid bash -c 'while kill -0 "$0" 2>/dev/null; do sleep 2; done; clear_forwarding' "$$" </dev/null >/dev/null 2>&1 &

    # Give Docker time to start the containers after the array starts
    sleep 60 & wait $!

    # Log the versions in use, and warn once if this Unraid release is older than 7.4 or hasn't been tested
    UNRAID_VERSION=$(sed -n 's/^version="\(.*\)"$/\1/p' /etc/unraid-version 2>/dev/null)
    echo "Unraid ${UNRAID_VERSION:-unknown}, Docker $(timeout 30 docker version --format '{{.Server.Version}}' 2>/dev/null || echo unknown), $(iptables -V 2>/dev/null)" | tee -a "$LOGFILE"
    UNRAID_NUMBER="${UNRAID_VERSION%%[!0-9.]*}" # 7.4.1-rc.1 -> 7.4.1
    NEWEST_TESTED=$(tr ' ' '\n' <<< "$TESTED_UNRAID" | sort -V | tail -n1)
    MESSAGE=""
    if [[ ! "$UNRAID_NUMBER" =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
        TITLE="untested Unraid release"
        MESSAGE="Could not read the Unraid release from /etc/unraid-version, so it may not be tested (newest tested: $NEWEST_TESTED). Check that qBittorrent shows as connectable."
    elif version_lt "$UNRAID_NUMBER" "$MIN_UNRAID"; then
        TITLE="unsupported Unraid release"
        MESSAGE="Unraid $UNRAID_VERSION is not supported: this script needs Unraid $MIN_UNRAID or later. Update Unraid."
    elif version_lt "$NEWEST_TESTED" "$UNRAID_NUMBER" || [[ "$UNRAID_NUMBER" != "$UNRAID_VERSION" ]]; then
        TITLE="untested Unraid release"
        MESSAGE="Not tested on Unraid $UNRAID_VERSION (newest tested: $NEWEST_TESTED). Check that qBittorrent shows as connectable."
    fi
    if [[ -n "$MESSAGE" ]]; then
        echo "WARNING: $MESSAGE" | tee -a "$LOGFILE"
        /usr/local/emhttp/webGui/scripts/notify -e "p2p-port-forward" -s "p2p-port-forward: $TITLE" -d "$MESSAGE" -i "warning" &>/dev/null
    fi

    # The lock means no other copy runs for this container, so any rule with this script's tag is left over
    # (from v0.4.0, or from a run whose cleanup didn't happen). Remove it now: the loop below only replaces
    # rules once a port has been mapped, and that can keep failing.
    clear_forwarding

    while true; do

        # Empty the log once it passes LOG_MAX_BYTES
        if [[ -f "$LOGFILE" ]] && (( $(stat -c %s "$LOGFILE") > LOG_MAX_BYTES )); then
            : > "$LOGFILE"
        fi

        echo "===== $(date) =====" >> "$LOGFILE"

        # Wait while the container is not running (starting up, stopped, or being updated)
        STATE=$(timeout 30 docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null)
        if [[ "$STATE" != "true" ]]; then
            if [[ "$STATE" == "false" ]]; then
                echo "Container '$CONTAINER' is NOT running." | tee -a "$LOGFILE"
            else
                echo "Container '$CONTAINER' not found, or Docker isn't ready yet. Running containers: $(timeout 30 docker ps --format '{{.Names}}' 2>/dev/null | paste -sd ' ')" | tee -a "$LOGFILE"
            fi
            clear_forwarding
            RULES_IP=""
            sleep "$INTERVAL" & wait $!
            continue
        fi

        # A recreated container (image update) can get a new IP, and its old IP can go to another container:
        # drop rules that point at the old one now, before steps below that may fail and skip the rest of the loop
        CONTAINER_IP=$(timeout 30 docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' "$CONTAINER" 2>/dev/null | awk '{print $1}')
        if [[ -n "$RULES_IP" && "$CONTAINER_IP" != "$RULES_IP" ]]; then
            clear_forwarding
            RULES_IP=""
        fi

        # Reinstall natpmpc and curl if the container was recreated (image updates)
        if ! timeout 30 docker exec "$CONTAINER" which natpmpc curl &>/dev/null; then
            if ! timeout 30 docker exec "$CONTAINER" which apk &>/dev/null; then
                echo "natpmpc not found and '$CONTAINER' is not Alpine-based, so it can't be installed. Use an Alpine-based image such as linuxserver/qbittorrent." | tee -a "$LOGFILE"
                sleep "$INTERVAL" & wait $!
                continue
            fi
            echo "natpmpc not found, installing in container '$CONTAINER'..." | tee -a "$LOGFILE"
            timeout 120 docker exec "$CONTAINER" apk add --no-cache libnatpmp curl >> "$LOGFILE" 2>&1
            if ! timeout 30 docker exec "$CONTAINER" which natpmpc curl &>/dev/null; then
                echo "natpmpc install failed. Check the apk output above: the container may have no DNS or internet access." | tee -a "$LOGFILE"
                sleep "$INTERVAL" & wait $!
                continue
            fi
        fi

        # Request the TCP and UDP mappings (a stuck request is cut off and retried next loop)
        TCP_OUTPUT=$(timeout 30 docker exec "$CONTAINER" natpmpc -a 0 "$LISTENING_PORT" tcp 1200 -g "$WGTUNNEL" 2>&1)
        (( $? == 124 )) && TCP_OUTPUT="natpmpc timed out after 30 seconds"
        UDP_OUTPUT=$(timeout 30 docker exec "$CONTAINER" natpmpc -a 0 "$LISTENING_PORT" udp 1200 -g "$WGTUNNEL" 2>&1)
        (( $? == 124 )) && UDP_OUTPUT="natpmpc timed out after 30 seconds"
        {
            echo "TCP Mapping Output:"
            echo "$TCP_OUTPUT"
            echo ""
            echo "UDP Mapping Output:"
            echo "$UDP_OUTPUT"
            echo ""
        } >> "$LOGFILE"

        # Extract the mapped ports
        TCP_PORT=$(echo "$TCP_OUTPUT" | grep -oP 'Mapped public port \K[0-9]+' | tail -n1)
        UDP_PORT=$(echo "$UDP_OUTPUT" | grep -oP 'Mapped public port \K[0-9]+' | tail -n1)

        if [[ -z "$TCP_PORT" || -z "$UDP_PORT" ]]; then
            echo "Failed to map port (TCP: ${TCP_PORT:-failed}, UDP: ${UDP_PORT:-failed}). Check natpmpc output above." | tee -a "$LOGFILE"
        elif [[ "$TCP_PORT" != "$UDP_PORT" ]]; then
            echo "VPN port mapped: TCP $TCP_PORT and UDP $UDP_PORT differ, both to $LISTENING_PORT" | tee -a "$LOGFILE"
        else
            echo "VPN port mapped successfully: $UDP_PORT to $LISTENING_PORT" >> "$LOGFILE"

            # Send LISTENING_PORT to the forwarded port in the container, and tell qBittorrent to listen there
            # Look the IP up again: the install and mapping above can take minutes
            CONTAINER_IP=$(timeout 30 docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' "$CONTAINER" 2>/dev/null | awk '{print $1}')
            if [[ -z "$CONTAINER_IP" ]]; then
                echo "Could not find the IP address of '$CONTAINER'. Its Network Type must be a custom network such as wg0." | tee -a "$LOGFILE"
                clear_forwarding
                RULES_IP=""
            else
                # Rules from here on point at this IP, whether they were already there (e.g. after upgrading the script) or are added now
                RULES_IP="$CONTAINER_IP"
                if ! forward_rules -C "$CONTAINER_IP" "$UDP_PORT" 2>/dev/null; then
                    clear_forwarding
                    if forward_rules -I "$CONTAINER_IP" "$UDP_PORT" 2>> "$LOGFILE"; then
                        echo "Firewall rules set: $LISTENING_PORT to $CONTAINER_IP:$UDP_PORT" | tee -a "$LOGFILE"
                    else
                        echo "Could not add the firewall rules. Check the iptables errors above this line." | tee -a "$LOGFILE"
                    fi
                fi
                set_client_port "$UDP_PORT"
            fi
        fi
        echo "" >> "$LOGFILE"

        sleep "$INTERVAL" & wait $!
    done
} 9>&-
