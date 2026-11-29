# p2p-port-forward

A lightweight unRAID User Script that keeps a NAT-PMP port forward open for a torrent client (such as qBittorrent) running behind unRAID's built-in WireGuard VPN. Tested with ProtonVPN and `linuxserver/qbittorrent`. No Gluetun or custom VPN containers required.

Maintained by [sombreserotonin](https://github.com/sombreserotonin), with thanks to [the-ephus](https://github.com/the-ephus) for the original guide and script. Issues and pull requests are welcome.

---

## Features

- Requests a forwarded port from your VPN over NAT-PMP every 45 seconds and maps it to your torrent client's listening port
- Reinstalls `natpmpc` inside the container automatically, including after image updates recreate the container
- Waits for the container if it isn't running, instead of giving up
- Only one copy runs at a time, so an array restart can't start a duplicate
- Timeouts on every Docker call, so a stuck request can't stall the loop
- Checks both the TCP and the UDP mapping
- Keeps its log in RAM and clears it once it passes 5 MB

---

## Requirements

- **ProtonVPN paid plan** (or another VPN that supports NAT-PMP port forwarding)
- **An Alpine-based torrent container** such as `linuxserver/qbittorrent` (`natpmpc` is installed with `apk`)
- **User Scripts** plugin
- **unRAID 6.12+** (built-in WireGuard)

---

## Setup

### Step 1: Get a WireGuard config from ProtonVPN

1. Log in to your ProtonVPN account on the web.
2. Go to **Downloads** > **WireGuard configuration**.
3. Choose a **P2P-enabled server** and turn **NAT-PMP** on.
4. Download the `.conf` file.

### Step 2: Import it into unRAID

1. Go to **Settings** > **VPN Manager** and click **Import Tunnel**.
2. Upload the `.conf` file.
3. Switch to **Advanced** view and remove any `#` from the **Peer Name**.
4. Note the **Local tunnel network pool** (for example `10.2.0.0`) and change the last number to `1` (`10.2.0.1`). This is `WGTUNNEL` in the script.
5. Click **Apply**, set the tunnel to **Active** and turn on **Autostart**.

### Step 3: Put the torrent container on the tunnel

1. In the **Docker** tab, edit your torrent container.
2. Set **Network Type** to `Custom: wg0` (or your tunnel's name) and apply.
3. In qBittorrent, go to **Settings** > **Connection**:
    - Untick **Use UPnP / NAT-PMP port forwarding**
    - Set the listening port to `6881` (or match `LISTENING_PORT` in the script)

### Step 4: Add the script

1. Go to **Plugins** > **User Scripts** and click **Add New Script** (for example `p2p-port-forward`).
2. Paste in the contents of [`p2p-port-forward-script.sh`](p2p-port-forward-script.sh).
3. Adjust the settings at the top:

    ```bash
    CONTAINER="qbittorrent"
    LISTENING_PORT="6881"
    WGTUNNEL="10.2.0.1"
    LOGFILE="/var/log/natpmp_forward.log"
    LOG_MAX_BYTES=5000000
    INTERVAL=45
    ```

    Keep `INTERVAL` below 60: Proton's mappings last 60 seconds and must be renewed before then. The script checks these settings when it starts and stops with an `ERROR:` line if one is invalid.

    Each setting can also be set as an environment variable instead of editing the file, for example `CONTAINER=transmission`. To forward ports for two containers, add a second User Script with a different `CONTAINER`, `LISTENING_PORT` and `LOGFILE`.

4. Click **Save Changes** and set the schedule to **At Startup of Array**.
5. Click **Run in Background** to start it now, or restart the array.

---

## Verifying

1. Watch the log:

    ```bash
    tail -f /var/log/natpmp_forward.log
    ```

2. Within about a minute you should see:

    ```
    VPN port mapped successfully: 54321 to 6881
    ```

3. Within about five minutes, qBittorrent's status bar should change from an orange flame (firewalled) to a green globe (connectable).

---

## Troubleshooting

| Log message | Meaning |
|---|---|
| `ERROR: ...` | A setting at the top of the script is invalid. Fix it and run the script again. |
| `Container 'qbittorrent' is NOT running.` | The container is stopped or restarting. The script keeps checking. |
| `Container 'qbittorrent' not found, or Docker isn't ready yet.` | Normal for a minute after the array starts. If it keeps appearing, `CONTAINER` doesn't match any name in the list it prints. |
| `natpmpc not found, installing...` | The container was recreated (usually an image update). It is reinstalled automatically. |
| `natpmpc install failed.` | `apk` couldn't download the package, usually because the container has no DNS or internet access over the tunnel. The script retries every loop. |
| `natpmpc not found and '...' is not Alpine-based` | The container image has no `apk`. Use an Alpine-based image such as `linuxserver/qbittorrent`. |
| `natpmpc timed out after 30 seconds` | The VPN gateway didn't answer. Check the tunnel is up and `WGTUNNEL` is correct. |
| `Failed to map port (TCP: ..., UDP: ...)` | The VPN didn't grant a port. Check that the tunnel is active, the server supports P2P and NAT-PMP was turned on in the config. |
| `Another copy is already running. Exiting.` | The script is already running. Abort it in User Scripts first if you want to restart it. |

---

## Upgrading from v0.2.0 or v0.3.0

1. In User Scripts, edit the script, paste the new version over the old one and save.
2. Coming from v0.2.0: if you copied your old settings across, replace `LOG_RETENTION_DAY=3` with `LOG_MAX_BYTES=5000000`.
3. Click **Abort Script**, then **Run in Background**.

---

## Changelog

### v0.3.1

Thanks to [gautamk](https://github.com/gautamk) for the ideas in this release ([#7](https://github.com/sombreserotonin/p2p-port-forward/pull/7)).

- Settings are checked at startup, with a clear `ERROR:` if one is invalid.
- Settings can be overridden with environment variables.
- One copy can run per container, so two containers can each have their own script.
- Clearer messages when the container doesn't exist (lists the running containers), isn't Alpine-based, or the `natpmpc` install fails.
- A timed-out `natpmpc` request is now logged as a timeout instead of empty output.

### v0.3.0

- `natpmpc` is checked every loop and reinstalled if missing, so port forwarding survives container image updates.
- Log rotation fixed: the log is cleared once it passes `LOG_MAX_BYTES`. The old age-based check never ran, so the log grew until reboot. `LOG_RETENTION_DAY` has been removed.
- Waits for the container instead of exiting if it isn't running at startup.
- Only one copy can run at a time; aborting the script releases the lock immediately.
- Timeouts on all Docker calls.
- Both the TCP and the UDP mapping are checked.

### v0.2.0

- Initial release by the-ephus.

---

## License

GPL-3.0. See [LICENSE](LICENSE).
