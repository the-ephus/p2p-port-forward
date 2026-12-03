# p2p-port-forward

A lightweight unRAID User Script that keeps a NAT-PMP port forward open for a torrent client (such as qBittorrent) running behind unRAID's built-in WireGuard VPN. Tested with ProtonVPN and `linuxserver/qbittorrent`. No Gluetun or custom VPN containers required.

Maintained by [sombreserotonin](https://github.com/sombreserotonin), with thanks to [the-ephus](https://github.com/the-ephus) for the original guide and script. Issues and pull requests are welcome.

---

## Before you start: two different designs

This script works with Unraid's **VPN Manager**, which connects the Unraid server itself to your VPN provider and lets containers on `Custom: wg0` use that connection. Container VPNs such as **Gluetun** connect only one container's network to the provider and keep the Unraid server out of it. Both can get a forwarded port from Proton, but they protect different things:

| | VPN Manager + this script | Gluetun |
|---|---|---|
| Where the tunnel runs | On the Unraid host (`wg0`), shared by every container on `Custom: wg0` | Inside the Gluetun container; qBittorrent shares its network |
| If the tunnel drops | Containers on `wg0` lose internet access (Unraid's routing kill switch) | Gluetun's firewall blocks all traffic outside the tunnel |
| DNS lookups | Go to your normal DNS server, outside the tunnel, unless you add `--dns` ([Step 3](#step-3-put-the-torrent-container-on-the-tunnel)) | Go through the tunnel |
| Your LAN and the Unraid server | qBittorrent can reach your LAN and the Unraid web UI, SSH and SMB | Your LAN is blocked unless you allow it with `FIREWALL_OUTBOUND_SUBNETS`; the Unraid host stays reachable on its Docker bridge address |
| Traffic arriving through the tunnel | `wg0` has no firewall: any Unraid service listening on all addresses answers on the tunnel address too | Only the forwarded port is opened |
| Port forwarding | This script: runs as root on the host, installs `natpmpc` in the container and adds host firewall rules | Built in: `VPN_PORT_FORWARDING=on` and one command that sets qBittorrent's port |

Why it matters: with VPN Manager, the server and the VPN provider's network are directly connected, and a compromised or misbehaving torrent client sits next to your server and LAN. With Gluetun, the torrent client only sees the tunnel.

This script is a good fit when you want several containers to share one tunnel (one VPN device slot) and prefer to manage the tunnel in Unraid's UI. If qBittorrent shouldn't reach your server or LAN, or you'd rather not run a root script on the host, use Gluetun instead. Its port forwarding for Proton is two settings:

```
VPN_PORT_FORWARDING=on
VPN_PORT_FORWARDING_UP_COMMAND=/bin/sh -c 'wget -O- -nv --retry-connrefused --post-data "json={\"listen_port\":{{PORT}},\"current_network_interface\":\"{{VPN_INTERFACE}}\",\"random_port\":false,\"upnp\":false}" http://127.0.0.1:8080/api/v2/app/setPreferences'
```

qBittorrent then runs with **Network Type** `Container: gluetun` and, as with this script, needs **Bypass authentication for clients on localhost**. Guides:

- Gluetun port forwarding: https://github.com/qdm12/gluetun-wiki/blob/main/setup/advanced/vpn-port-forwarding.md
- Gluetun with ProtonVPN: https://github.com/qdm12/gluetun-wiki/blob/main/setup/providers/protonvpn.md
- Gluetun on Unraid with qBittorrent (binhex's migration guide, with Community Apps templates): https://github.com/binhex/documentation/blob/master/docker/various/ARCHIVE.md

A pending qBittorrent change adds a NAT-PMP gateway setting, which would let qBittorrent request and renew the port by itself, without this script or a Gluetun command: https://github.com/qbittorrent/qBittorrent/pull/22693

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
- **Unraid 7.4 or later**. See [Tested versions](#tested-versions) for the releases it has been tested on.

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
3. Switch to **Advanced** view and rename the tunnel's **Local name** and the **Peer name**. They only accept letters, digits, spaces, `-` and `_`, and the import fills them from the comment lines in Proton's file (for example `FI#59`), so **Apply** stays greyed out until both are renamed.
4. Note the **Local tunnel network pool** (for example `10.2.0.0`) and change the last number to `1` (`10.2.0.1`). This is `WGTUNNEL` in the script.
5. Click **Apply**, set the tunnel to **Active** and turn on **Autostart**.

### Step 3: Put the torrent container on the tunnel

1. In the **Docker** tab, edit your torrent container.
2. Set **Network Type** to `Custom: wg0` (or your tunnel's name). Keep the torrent port mapped as `6881` (or match `LISTENING_PORT` in the script), and apply.
3. Switch to **Advanced View** and add `--dns=10.2.0.1` to **Extra Parameters**. The import leaves out the `DNS` line of Proton's file, so without this the container's DNS lookups go to your normal DNS server outside the tunnel, and `apk` may be unable to install `natpmpc` ([#10](https://github.com/sombreserotonin/p2p-port-forward/issues/10)). `10.2.0.1` is Proton's DNS server inside the tunnel. Unraid's guide has the same step: https://docs.unraid.net/unraid-os/system-administration/secure-your-server/secure-your-outgoing-comms/
4. In qBittorrent, go to **Settings** > **Connection** and untick **Use UPnP / NAT-PMP port forwarding**. Don't set the listening port: the script changes it itself.
5. In qBittorrent, go to **Settings** > **WebUI** and tick **Bypass authentication for clients on localhost**. The script uses this to set the listening port.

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
| `WARNING: Not tested on Unraid ...` | This Unraid release is newer than the newest one in [Tested versions](#tested-versions), or is a beta or release candidate. The script keeps running; check that qBittorrent turns connectable, and report the result in an issue either way. |
| `WARNING: Unraid ... is not supported` | The script needs Unraid 7.4 or later. It keeps running, but update Unraid. |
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

The script removes its rules within a few seconds of being aborted or stopped, and within one `INTERVAL` of the container stopping, because a stopped container's IP address can be given to another container. (A small watcher process does the cleanup, because User Scripts' **Abort Script** ends the script with `kill -9`, which the script itself can't react to.) To remove them by hand:

```bash
iptables -t nat -S DOCKER | grep -F '"p2p-port-forward:qbittorrent"' | sed 's/^-A/-D/' | xargs -r -L1 iptables -t nat
iptables -S DOCKER-USER | grep -F '"p2p-port-forward:qbittorrent"' | sed 's/^-A/-D/' | xargs -r -L1 iptables
```

Replace `qbittorrent` with your `CONTAINER` name. `iptables -S` prints the comment in double quotes, so matching the closing quote too leaves the rules of other copies of the script (such as `qbittorrent2`) in place.

---

## Tested versions

The script depends on how Unraid's Docker sets up its firewall chains, and that changes between releases: v0.4.0 was needed because newer Docker drops traffic to ports a container doesn't publish ([#9](https://github.com/sombreserotonin/p2p-port-forward/issues/9)). So it has been tested on these versions, and it warns (in the log and as an Unraid notification) when it starts on an Unraid release below 7.4, newer than the newest release listed in `TESTED_UNRAID`, or a beta or release candidate:

| Component | Tested version |
|---|---|
| Unraid | 7.4.0 and 7.4.1 (Docker 29.8.2, iptables 1.8.13 legacy) |
| qBittorrent image | `lscr.io/linuxserver/qbittorrent:5.3.1_v2.1.3-ls491` |
| `natpmpc` | libnatpmp 20230423 from Alpine 3.24 (installed by the script) |
| VPN | ProtonVPN WireGuard config with NAT-PMP |

To keep a working setup working, set the container's **Repository** to a tested tag instead of `latest`, and update Unraid and the image when a new combination has been confirmed. If it works for you on another release, open an issue with the version line from the start of the log so it can be added. Until then, you can add the release to `TESTED_UNRAID` (for example `TESTED_UNRAID="7.4.0 7.4.1 7.5.0"`) to stop the warning.

---

## Remote access is a different tunnel

The tunnel this script uses is an outgoing VPN for containers. It is not a way to reach your server from outside, and the forwarded port should only ever reach qBittorrent. Unraid's docs say: "Never expose the WebGUI directly to the internet. Instead, use secure remote access solutions: Tailscale is a recommended option" (https://docs.unraid.net/unraid-os/system-administration/secure-your-server/security-fundamentals/). The options:

- **Tailscale**, built into Unraid 7: needs no port opened on your router, and can share single containers instead of the whole server. https://docs.unraid.net/unraid-os/system-administration/secure-your-server/tailscale/ and https://tailscale.com/docs/integrations/unraid
- **VPN Manager's "Remote access to server" or "Remote access to LAN"**: a separate tunnel with its own peers. It needs a UDP port forwarded from your router to the server, and every peer can reach the web UI, SSH and shares like a device on your LAN ("VPN access is similar to physical network access, so only authorize trusted devices", https://docs.unraid.net/unraid-os/system-administration/secure-your-server/wireguard/).
- **Your router's own VPN server**, if it has one: the open port and the VPN endpoint stay on the router instead of the server.

---

## Upgrading from v0.2.0, v0.3.0 or v0.3.1

1. In User Scripts, edit the script, paste the new version over the old one and save.
2. Coming from v0.2.0: if you copied your old settings across, replace `LOG_RETENTION_DAY=3` with `LOG_MAX_BYTES=5000000`.
3. In qBittorrent, tick **Settings** > **WebUI** > **Bypass authentication for clients on localhost**.
4. Click **Abort Script**, then **Run in Background**.

---

## Changelog

### Unreleased

- Removes its firewall rules when it is aborted (including with User Scripts' Abort button), and while the container is stopped or being recreated, so a new container that gets the same IP address doesn't receive the forwarded traffic.
- Removes rules left over from an earlier run (or from v0.4.0) when it starts.
- Deletes its rules by their full rule instead of by line number, so two copies of the script (one per container) clearing at the same moment can't delete each other's rules or Docker's.
- Requires Unraid 7.4 or later. Logs the Unraid, Docker and iptables versions at start, and shows a warning notification on releases below 7.4 and on releases newer than the newest tested one. New setting: `TESTED_UNRAID`.
- README: comparison with Gluetun, the `--dns` step, VPN Manager's name rules, tested versions, and remote access options.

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
