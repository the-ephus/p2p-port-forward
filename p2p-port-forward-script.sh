#!/bin/bash

# CONFIGURATION
CONTAINER="qbittorrent" # exact name of your torrent container in unRAID
LISTENING_PORT="6881" # port that your torrent client is expecting to listen on for p2p connections
WGTUNNEL="10.2.0.1" # wireguard local tunnel network pool, found in unRAID VPN manager. Copy this address and change the final octet to 1 instead of 0.
LOGFILE="/var/log/natpmp_forward.log" # /var/log will log to RAM, which is ideal. Avoid logging to the USB flash drive.
LOG_MAX_BYTES=5000000 # log is cleared once it gets bigger than this (5 MB)
INTERVAL=45 # script loop frequency, in seconds. Proton mappings only last 60s, so keep this under 60

mkdir -p "$(dirname "$LOGFILE")"

# Give Docker time to start the containers after the array starts
sleep 60

while true; do

    # Empty the log once it passes LOG_MAX_BYTES
    if [[ -f "$LOGFILE" ]] && (( $(stat -c %s "$LOGFILE") > LOG_MAX_BYTES )); then
        : > "$LOGFILE"
    fi

    DATE_LINE="===== $(date) ====="
    echo "$DATE_LINE"
    echo "$DATE_LINE" >> "$LOGFILE"

    # Wait while the container is not running (autostart, nightly backup)
    if ! docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null | grep -q true; then
        echo "Container '$CONTAINER' is NOT running." | tee -a "$LOGFILE"
        sleep "$INTERVAL"
        continue
    fi

    # Reinstall natpmpc if the container was recreated (image updates)
    if ! docker exec "$CONTAINER" which natpmpc &>/dev/null; then
        echo "natpmpc not found, installing in container '$CONTAINER'..." | tee -a "$LOGFILE"
        docker exec "$CONTAINER" apk add --no-cache libnatpmp >> "$LOGFILE" 2>&1
    fi

    # Request the TCP mapping
    TCP_OUTPUT=$(docker exec "$CONTAINER" natpmpc -a 0 "$LISTENING_PORT" tcp 1200 -g "$WGTUNNEL" 2>&1)
    echo "TCP Mapping Output:" >> "$LOGFILE"
    echo "$TCP_OUTPUT" >> "$LOGFILE"
    echo "" >> "$LOGFILE"

    # Request the UDP mapping
    UDP_OUTPUT=$(docker exec "$CONTAINER" natpmpc -a 0 "$LISTENING_PORT" udp 1200 -g "$WGTUNNEL" 2>&1)
    echo "UDP Mapping Output:" >> "$LOGFILE"
    echo "$UDP_OUTPUT" >> "$LOGFILE"
    echo "" >> "$LOGFILE"

    # Extract the mapped port
    MAPPED_PORT=$(echo "$UDP_OUTPUT" | grep -oP 'Mapped public port \K[0-9]+' | tail -n1)

    if [[ -z "$MAPPED_PORT" || ! "$MAPPED_PORT" =~ ^[0-9]+$ ]]; then
        echo "Failed to map port or retrieve mapped port. Check natpmpc output above." | tee -a "$LOGFILE"
        echo "" >> "$LOGFILE"
    else
        echo "VPN port mapped successfully: $MAPPED_PORT to $LISTENING_PORT" | tee -a "$LOGFILE"
        echo "" >> "$LOGFILE"
    fi

    sleep "$INTERVAL"
done
