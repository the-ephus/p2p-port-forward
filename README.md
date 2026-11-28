# p2p-port-forward
A lightweight shell script for unRAID that enables automatic NAT-PMP port forwarding in a Docker container running a torrent client (like qBittorrent) through a VPN connection — using unRAID's built-in WireGuard support.

Tested with ProtonVPN and `linuxserver/qbittorrent`, but should work with other torrent clients as well. No Gluetun or custom VPN Docker containers required.

---

## Features

- Automatically maps rotating VPN P2P ports to your torrent client's listening port
- Uses NAT-PMP (with `natpmpc`) to request forwarded ports from your VPN provider
- Installs `libnatpmp` inside your container if missing
- Minimal configuration required

---

## Requirements

- **ProtonVPN - paid plan** (or another VPN with NAT-PMP and dynamic port support)
- **Torrent Docker container** (e.g. `linuxserver/qbittorrent`)
- **User Scripts plugin** in unRAID
- unRAID 6.12+ (for built-in WireGuard support)

---

## Setup Instructions

### Step 1 – Get Your WireGuard Config from ProtonVPN

1. Log into your ProtonVPN account online.
2. Go to **Downloads** > **WireGuard Config**.
3. Choose a **P2P-enabled server**.
4. Enable **NAT-PMP** before downloading.
5. Save the `.conf` file.

### Step 2 – Import WireGuard into unRAID

1. Go to **Settings > VPN Manager** in unRAID.
2. Click **Import Tunnel** and upload your `.conf`.
3. In **Advanced View**, fix the **Peer Name** (remove any `#`).
4. Note the **Local tunnel network pool** (e.g. `10.2.0.0`) — copy this down, and we'll change the last digit to `.1` (e.g. `10.2.0.1`) for use in the script.
5. Apply and **enable** the tunnel.

### Step 3 – Attach Torrent Container to VPN Tunnel

1. Go to **Docker > Edit** your torrent container.
2. Set **Network Type** to `Custom: wg0` (or whatever your tunnel is named).
3. In the qBittorrent webUI, go to **Settings > Connection**:
    - Disable: “Use UPnP / NAT-PMP”
    - Set port to `6881` (default, but configurable)

### Step 4 – Add the Script

1. Install the **User Scripts** plugin from the unRAID Community Applications page (if not already installed).
2. Go to **Plugins > User Scripts**.
3. Add a new script (e.g., `p2p-port-forward`).
4. Paste in the contents of **p2p-port-forward-script.sh**
5. Modify these variables at the top of the script to match your setup:

   ```bash
   CONTAINER="qbittorrent"
   LISTENING_PORT="6881"
   WGTUNNEL="10.2.0.1"
   LOGFILE="/var/log/natpmp_forward.log"
   LOG_MAX_BYTES=5000000
   INTERVAL=45
6. Save and set the script to run At Startup of Array.
7. Reboot your array or run the script manually to test.

### Verifying that it's working

1. Check the live output in your terminal:

    ```
    tail -f /var/log/natpmp_forward.log
    ```

3. You should see a confirmation message, for example:

    ```
    VPN port mapped successfully: 54321 to 6881
    ```

4. Within 5 minutes, your torrent client should acknowledge a fully connected client.  For example, qBittorrent will show an orange flame at the bottom for a firewalled connection. This should change to a green globe after the script runs successfully and the client updates.

## Why this fork

I've been running the original script on my unRAID box with ProtonVPN and qBittorrent (linuxserver) and it works well, but I ran into a few problems over time. The original repo hasn't had any commits since September 2025, so I've put the fixes here. I've also opened a PR upstream in case the original author wants to pull them in.

All credit for the approach goes to [the-ephus](https://github.com/the-ephus/p2p-port-forward). This fork stays under GPL-3.0.

### What I changed

**1. natpmpc is now checked every loop, not just once at startup**

The original only checks for natpmpc before the loop starts. Because natpmpc gets installed inside the container with apk, it's gone as soon as the container is recreated, which happens every time the image is updated (CA Auto Update, Appdata Backup's "update containers after backup", or clicking update in the Docker tab). After that every natpmpc call fails, Proton drops the mapping after 60 seconds and you're firewalled again until the array is restarted. Now the check runs every loop and reinstalls it if it's missing.

**2. Log rotation actually works now**

The old rotation deleted the log when its modified time was older than LOG_RETENTION_DAY. The script writes to the log every 45 seconds, so the modified time is always seconds old and the log never got deleted. It just kept growing in /var/log (a 128 MB RAM disk on unRAID) until a reboot. It's now cleared once it passes LOG_MAX_BYTES (5 MB by default). LOG_RETENTION_DAY is gone.

**3. The script doesn't give up if the container isn't running yet**

If the container wasn't running after the 60 second wait (for example with autostart delays, or the container starting late), the script exited and never came back until the next array start. It now just waits and keeps checking, the same way the loop already handled the container being stopped later on.

### Things I checked that are fine as they were

- Proton does map the public port to the local port you ask for, so leaving qBittorrent on 6881 works. My log shows `Mapped public port ... to local port 6881` and qBittorrent shows the green globe.
- Proton caps the mapping lifetime at 60 seconds even though the script asks for 1200, so the 45 second interval is what keeps the port alive. Don't set INTERVAL to 60 or more.

### Upgrading from the original

Edit the script in User Scripts, paste the new version over the old one and save. Then click **Abort Script** and **Run in Background** so the new version takes over without restarting the array. Check it with:

    tail -f /var/log/natpmp_forward.log

---
