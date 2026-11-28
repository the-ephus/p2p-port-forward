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
