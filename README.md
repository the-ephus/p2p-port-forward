# p2p-port-forward

A lightweight unRAID User Script that keeps a NAT-PMP port forward open for a torrent client (such as qBittorrent) running behind unRAID's built-in WireGuard VPN. Tested with ProtonVPN and `linuxserver/qbittorrent`. No Gluetun or custom VPN containers required.

Maintained by [sombreserotonin](https://github.com/sombreserotonin), with thanks to [the-ephus](https://github.com/the-ephus) for the original guide and script. Issues and pull requests are welcome.

---

## Features

- Requests a forwarded port from your VPN over NAT-PMP every 45 seconds
- Sets qBittorrent's listening port to the forwarded port, and adds the firewall rules that send incoming traffic to it, whenever the port changes
- Reinstalls `natpmpc` inside the container automatically, including after image updates recreate the container
- Waits for the container if it isn't running, instead of giving up
- Only one copy runs at a time, so an array restart can't start a duplicate
- Timeouts on every Docker call, so a stuck request can't stall the loop
- Checks both the TCP and the UDP mapping
- Keeps its log in RAM and clears it once it passes 5 MB

---

## Requirements

- **ProtonVPN paid plan** (or another VPN that supports NAT-PMP port forwarding)
- **qBittorrent in an Alpine-based container** such as `linuxserver/qbittorrent` (`natpmpc` and `curl` are installed with `apk`)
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
2. Set **Network Type** to `Custom: wg0` (or your tunnel's name). Keep the torrent port mapped as `6881` (or match `LISTENING_PORT` in the script), and apply.
3. In qBittorrent, go to **Settings** > **Connection** and untick **Use UPnP / NAT-PMP port forwarding**. Don't set the listening port: the script changes it itself.
4. In qBittorrent, go to **Settings** > **WebUI** and tick **Bypass authentication for clients on localhost**. The script uses this to set the listening port.

### Step 4: Add the script

1. Go to **Plugins** > **User Scripts** and click **Add New Script** (for example `p2p-port-forward`).
2. Paste in the contents of [`p2p-port-forward-script.sh`](p2p-port-forward-script.sh).
3. Adjust the settings at the top:

    ```bash
    CONTAINER="qbittorrent"
    LISTENING_PORT="6881"
    WEBUI_PORT="8080"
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
    Firewall rules set: 6881 to 172.31.200.2:54321
    qBittorrent listening port changed from 6881 to 54321
    ```

    The last two lines only appear when the port changes.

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
| `Could not read qBittorrent's settings.` | The WebUI API didn't answer. Check `WEBUI_PORT` and tick **Bypass authentication for clients on localhost** in qBittorrent's WebUI settings. |
| `Could not set qBittorrent's listening port` | qBittorrent rejected the change. The HTTP code in the message says why (`403` means the localhost bypass is off). |
| `Could not find the IP address of '...'` | The container has no network IP, usually because its Network Type is `Host`. Use `Custom: wg0`. |
| `Could not add the firewall rules.` | `iptables` failed. The error is in the log just above this line. |
| `Another copy is already running. Exiting.` | The script is already running. Abort it in User Scripts first if you want to restart it. |

---

## How the forwarding works

Proton gives you a public port (for example 54321) and sends incoming traffic for it to port `LISTENING_PORT` (6881) on the tunnel address. Three things are needed for it to reach qBittorrent:

1. qBittorrent must listen on 54321, because that's the port it tells peers to connect to.
2. Docker's port mapping sends 6881 to the container's 6881, so the script adds its own rule ahead of it that sends 6881 to the container's 54321.
3. Docker drops traffic to container ports it didn't publish, so the script allows 54321 in the `DOCKER-USER` chain.

The script's rules are tagged with the comment `p2p-port-forward:<container>` and replaced when the port or the container's IP changes. Docker's own rules are not changed. To see them:

```bash
iptables -t nat -S DOCKER | grep p2p-port-forward; iptables -S DOCKER-USER | grep p2p-port-forward
```

---

## Upgrading from v0.2.0, v0.3.0 or v0.3.1

1. In User Scripts, edit the script, paste the new version over the old one and save.
2. Coming from v0.2.0: if you copied your old settings across, replace `LOG_RETENTION_DAY=3` with `LOG_MAX_BYTES=5000000`.
3. In qBittorrent, tick **Settings** > **WebUI** > **Bypass authentication for clients on localhost**.
4. Click **Abort Script**, then **Run in Background**.

---

## Changelog

### v0.4.0

Fixes qBittorrent staying firewalled even though the log shows a mapped port ([#6](https://github.com/sombreserotonin/p2p-port-forward/issues/6), [#9](https://github.com/sombreserotonin/p2p-port-forward/issues/9)). Thanks to [peglah](https://github.com/peglah) for pointing to the iptables approach.

- qBittorrent's listening port is set to the forwarded port through the WebUI API. New setting: `WEBUI_PORT`.
- Incoming traffic on `LISTENING_PORT` is sent to the forwarded port in the container, and allowed past Docker's firewall.
- `curl` is installed in the container alongside `natpmpc` if it's missing.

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
