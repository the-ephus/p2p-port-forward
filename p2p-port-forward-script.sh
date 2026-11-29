#!/bin/bash

# CONFIGURATION (each can also be set as an environment variable, e.g. CONTAINER=transmission)
CONTAINER="${CONTAINER:-qbittorrent}" # exact name of your torrent container in unRAID
LISTENING_PORT="${LISTENING_PORT:-6881}" # port that your torrent client is expecting to listen on for p2p connections
WGTUNNEL="${WGTUNNEL:-10.2.0.1}" # wireguard local tunnel network pool, found in unRAID VPN manager. Copy this address and change the final octet to 1 instead of 0.
LOGFILE="${LOGFILE:-/var/log/natpmp_forward.log}" # /var/log will log to RAM, which is ideal. Avoid logging to the USB flash drive.
LOG_MAX_BYTES="${LOG_MAX_BYTES:-5000000}" # log is cleared once it gets bigger than this (5 MB)
INTERVAL="${INTERVAL:-45}" # script loop frequency, in seconds. Proton mappings only last 60s, so keep this under 60

mkdir -p "$(dirname "$LOGFILE")"

# Check the settings before starting
fail() { echo "ERROR: $1" | tee -a "$LOGFILE"; exit 1; }
[[ "$CONTAINER" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]] || fail "CONTAINER '$CONTAINER' is not a valid container name."
[[ "$LISTENING_PORT" =~ ^[1-9][0-9]*$ ]] && (( LISTENING_PORT <= 65535 )) || fail "LISTENING_PORT must be a number from 1 to 65535."
[[ "$WGTUNNEL" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || fail "WGTUNNEL '$WGTUNNEL' is not an IP address (for example 10.2.0.1)."
[[ "$INTERVAL" =~ ^[1-9][0-9]*$ ]] && (( INTERVAL >= 5 && INTERVAL < 60 )) || fail "INTERVAL must be from 5 to 59 seconds (Proton mappings last 60s)."
[[ "$LOG_MAX_BYTES" =~ ^[1-9][0-9]*$ ]] || fail "LOG_MAX_BYTES must be a positive number."

# Only one copy per container may run (array restarts can start a second one)
exec 9>"/var/run/natpmp_forward_${CONTAINER}.lock"
if ! flock -n 9; then
    echo "Another copy is already running. Exiting." | tee -a "$LOGFILE"
    exit 0
fi

# Everything below runs with the lock hidden from child processes (9>&- at the end),
# so an aborted script never leaves a leftover sleep or docker command holding it
{
    # Give Docker time to start the containers after the array starts
    sleep 60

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
            sleep "$INTERVAL"
            continue
        fi

        # Reinstall natpmpc if the container was recreated (image updates)
        if ! timeout 30 docker exec "$CONTAINER" which natpmpc &>/dev/null; then
            if ! timeout 30 docker exec "$CONTAINER" which apk &>/dev/null; then
                echo "natpmpc not found and '$CONTAINER' is not Alpine-based, so it can't be installed. Use an Alpine-based image such as linuxserver/qbittorrent." | tee -a "$LOGFILE"
                sleep "$INTERVAL"
                continue
            fi
            echo "natpmpc not found, installing in container '$CONTAINER'..." | tee -a "$LOGFILE"
            timeout 120 docker exec "$CONTAINER" apk add --no-cache libnatpmp >> "$LOGFILE" 2>&1
            if ! timeout 30 docker exec "$CONTAINER" which natpmpc &>/dev/null; then
                echo "natpmpc install failed. Check the apk output above: the container may have no DNS or internet access." | tee -a "$LOGFILE"
                sleep "$INTERVAL"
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
        fi
        echo "" >> "$LOGFILE"

        sleep "$INTERVAL"
    done
} 9>&-
