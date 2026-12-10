# ubuntu-server-stock-gnome

A post-install script that turns a fresh **Ubuntu Server 26.04** (or a later LTS)
into a snap-free laptop running vanilla GNOME with GDM, in Brazilian Portuguese,
with working NVIDIA graphics. The target is a Dell G15 5530. The design and its
reasons are in [docs/design.md](docs/design.md).

> **Tested only with stubs.** The test suite (`bash tests/run.sh`) runs every
> phase against fake commands. The NVIDIA, netplan/NetworkManager and chrony
> pieces have not run on real hardware. Treat the first run on the laptop as the
> acceptance test and go through the checklist below.

## What it does

Eleven idempotent phases, run in this order. The login screen switches last, so
a failed run leaves a working TTY.

1. **preflight**: root/sudo, Ubuntu LTS and Server-base checks, then an internet check. With no internet it walks you through Wi-Fi.
2. **upgrade**: enables `universe` and `multiverse`, runs `apt update` and `apt full-upgrade`.
3. **snaps**: purges snapd and its leftovers and pins it so apt cannot bring it back, after protecting the Server packages snapd's removal would drag out.
4. **cleanup**: disables cloud-init, removes the Landscape and MOTD news nags, enables `ufw` with SSH allowed.
5. **hardware**: microcode, firmware, `fwupd`, `thermald`, `power-profiles-daemon`, Bluetooth, PipeWire, media codecs, Microsoft core fonts.
6. **nvidia**: installs the pre-signed NVIDIA driver through `ubuntu-drivers`; DKMS only as a prompted fallback. Skipped when there is no NVIDIA GPU.
7. **ptbr**: `pt_BR.UTF-8` locale, language packs, spellcheck, `America/Sao_Paulo`, ABNT2 keymap.
8. **networking**: netplan renderer to NetworkManager, Cloudflare DNS through `systemd-resolved`, `chrony` with the ntp.br servers.
9. **gnome**: `gnome-shell`, `gdm3`, `gnome-session` and a hand-picked set of apps. No `ubuntu-*` desktop packages, no Yaru, no Cantarell.
10. **flatpak**: Flatpak, GNOME Software with the Flatpak plugin, system-wide Flathub, Gear Lever (AppImages), Decibels, the Flatpak codec extensions.
11. **switch**: GDM as display manager, `graphical.target` as default, then an offer to reboot.

Re-running is safe: finished work is skipped, and a failed phase can be retried.

## Usage

Run it **attended, on the laptop console**, as a sudo user. Not over SSH, not
unattended: it prompts where a real choice exists (Wi-Fi, the Microsoft fonts
licence, the NVIDIA DKMS fallback, the final reboot), and the NetworkManager
switch can drop a remote connection.

```
sudo ./setup.sh               # do it
sudo ./setup.sh --dry-run     # show what would change, change nothing
sudo ./setup.sh --log FILE    # write the log to FILE
```

- `--dry-run` still runs the read-only checks (internet, `ufw status`, `apt-get -s`); if you are offline it only says what the Wi-Fi flow would do.
- The log goes to `/var/log/ubuntu-gnome-setup.log` unless `--log` says otherwise.
- Before the first run on the real Server install, run `apt update` and then `probe/probe-machine.sh`, and read its report.

## Recovery

**The graphical session is broken after the reboot.** Log in on a TTY
(Ctrl+Alt+F3), then:

```
sudo systemctl set-default multi-user.target
sudo reboot
```

**Cloudflare DNS gets in the way** (captive portals, split-horizon DNS, VPNs
that push their own DNS). Delete the drop-in and restart the resolver:

```
sudo rm /etc/systemd/resolved.conf.d/10-cloudflare.conf
sudo systemctl restart systemd-resolved
```

The script also removes the drop-in by itself if its first test lookup fails.
GNOME Settings still lists each connection's DHCP DNS; name resolution goes
through Cloudflare.

**DNS-over-TLS (opt-in).** DNS is plain by default, because strict DoT breaks on
networks that block port 853 and behind captive portals. To opt in, edit the
drop-in so it reads:

```
[Resolve]
DNS=1.1.1.1#cloudflare-dns.com 1.0.0.1#cloudflare-dns.com 2606:4700:4700::1111#cloudflare-dns.com 2606:4700:4700::1001#cloudflare-dns.com
Domains=~.
DNSOverTLS=yes
```

and run `sudo systemctl restart systemd-resolved`. A later `setup.sh` run
rewrites the drop-in; repeat the edit after it.

**Filtered Cloudflare resolvers (opt-in).** To block malware (`1.1.1.2`) or
malware and adult content (`1.1.1.3`), edit the `DNS=` line of
`/etc/systemd/resolved.conf.d/10-cloudflare.conf`, then restart `systemd-resolved`:

```
# malware blocking
DNS=1.1.1.2 1.0.0.2 2606:4700:4700::1112 2606:4700:4700::1002
# malware and adult-content blocking
DNS=1.1.1.3 1.0.0.3 2606:4700:4700::1113 2606:4700:4700::1003
```

A later `setup.sh` run rewrites the drop-in; repeat the edit after it.

**Retry NVIDIA.** If the pre-signed modules for the newest kernel are not out
yet, the script warns, skips NVIDIA (nouveau stays in use) and carries on. Once
they are out, run `sudo ./setup.sh` again; finished phases are skipped.

**Newer kernel than the NVIDIA modules.** If a newer kernel is installed before
the first reboot and the NVIDIA module package lags behind it, pick the older
kernel in GRUB (Advanced options), or re-run `sudo ./setup.sh` once the matching
module package is published.

**apt says the dpkg lock is held.** Right after the first boot, background
updates may hold it. Wait a few minutes and re-run `./setup.sh`.

**DKMS and Secure Boot.** DKMS modules are unsigned. If Secure Boot is ever
turned on, they will not load. Remove the `nvidia-dkms-*` package first, then
reinstall the signed `linux-modules-nvidia-*` package. The script offers DKMS only when
`mokutil --sb-state` reports Secure Boot disabled, and never enrolls a MOK key.

## Firewall: allowing another service

Incoming traffic is denied except SSH. A service that listens for connections
(GNOME Remote Desktop, file sharing, KDE Connect and so on) needs its own rule:

```
sudo ufw allow 3389/tcp
sudo ufw status verbose
```

The SSH rule comes from `sshd -T`. If you changed the SSH port through a systemd
socket drop-in (`systemctl cat ssh.socket`), confirm `sudo ufw status` shows that
port. Whether `sshd -T` reports it is unverified (see the list below); if it is
missing, add it by hand with `sudo ufw allow <port>/tcp`.

## AppImages

Gear Lever (from Flathub) integrates a downloaded `.AppImage` into the app menu
and updates it in place. The host has `libfuse2t64` for AppImages that need FUSE 2.

Ubuntu restricts unprivileged user namespaces through AppArmor, so some
Electron/Chromium AppImages fail to start. The script does **not** turn the
restriction off globally. Fix the one app instead:

1. write a small AppArmor profile for that AppImage (preferred), or
2. as a last resort, start it with its `--no-sandbox` flag.

## Wi-Fi defined in netplan

Phase 8 switches the netplan renderer to NetworkManager and carries over the
current connection. A Wi-Fi profile that is defined in netplan (including the one
the preflight Wi-Fi flow writes to `/etc/netplan/90-setup-wifi.yaml`, mode 600
because it holds the password) is kept as is. It stays defined by that file, so
change or remove it by editing the file and running `sudo netplan apply`, not in
GNOME Settings. Like the whole netplan to NetworkManager switch, this has not run on real hardware.

## Verification checklist

After the run and a reboot:

- [ ] GDM appears in Portuguese with the ABNT2 layout, and the session is vanilla GNOME on Wayland.
- [ ] `snap` is absent and `apt install snapd` does not install it.
- [ ] `nvidia-smi` shows the GPU (via pre-signed modules, or DKMS if you accepted the prompt), and no MOK enrollment was requested.
- [ ] Wi-Fi is managed in GNOME Settings, and GNOME Software shows Flathub.
- [ ] Sample files in each common format play in Showtime and Decibels (containers MP4, MKV, WebM, AVI, MOV; video H.264, H.265/HEVC, VP8/VP9, AV1; audio AAC, MP3, FLAC, Opus, Vorbis, ALAC), an H.264 or HEVC clip plays in a Flatpak app, and `vainfo` lists the Intel decoders on the laptop. `gst-play-1.0 FILE` is a quick playback check.
- [ ] Gear Lever is installed, and opening a downloaded `.AppImage` with it adds the app to the GNOME app menu and the AppImage actually launches.
- [ ] No `ubuntu-session`, `ubuntu-desktop` or Yaru packages are installed.
- [ ] `fonts-cantarell` is not installed, and the UI font is Adwaita Sans.
- [ ] `fc-match Arial` resolves to Arial (Microsoft core fonts installed).
- [ ] `ufw status verbose` shows active, incoming denied, outgoing allowed, and the SSH rule; it is still active after a reboot, and (if `openssh-server` is installed) an SSH login from another machine works.
- [ ] `resolvectl status` shows Cloudflare as the global DNS with `~.`, and `resolvectl query` answers through `1.1.1.1` on Wi-Fi and on Ethernet.
- [ ] `chronyc sources` lists the ntp.br servers and no Ubuntu or DHCP ones; `chronyc authdata` shows NTS keys loaded for them; `chronyc tracking` shows a synchronized clock; `timedatectl` says the NTP service is active.
- [ ] After the snapd purge, `chrony`, `systemd-resolved`, `netplan.io` and `ubuntu-drivers-common` are still installed, and `apt autoremove --dry-run` removes none of them.
- [ ] Boot is not delayed by `systemd-networkd-wait-online` (`systemd-analyze blame` does not list it near the top).
- [ ] A second run changes nothing, and `--dry-run` changes nothing.

## Unverified on real hardware

Copied from the design. Check these before relying on them.

- NVIDIA DKMS fallback: that `nvidia-dkms-<branch>-open` exists and builds against the 26.04 kernel (7.0), that `linux-headers-generic` is enough for DKMS to build for the newest kernel, and that `ubuntu-drivers install` really prefers the pre-signed modules over DKMS when both exist.
- G15 5530 hardware: read from the probe, but taken on the laptop's **Ubuntu 25.04 Desktop**, not a fresh 26.04 Server. The hardware facts hold; the apt, NetworkManager, netplan, chrony and Secure Boot state describe 25.04 Desktop and prove nothing about 26.04 Server. Re-run `probe/probe-machine.sh` on the fresh Server install, after `apt update` and before `setup.sh`.
- That `gdm3` without `yaru-theme-gnome-shell` falls back to the upstream greeter look.
- Exact 26.04 package names (language packs, `switcheroo-control`, Flatpak plugin) via `check-language-support` and `apt-cache`.
- That GNOME 50 has no X11 session (release notes mention X11 code cleanup).
- That `ubuntu-drivers install` on Server picks a regular (non `-server`) driver without `--gpgpu`.
- AppImage support on 26.04: that `libfuse2t64` is still the right package (26.04 also has `fuse3` and a transitional `fuse` 3.18.2), that Gear Lever works from a system-wide Flatpak install, and how 26.04's AppArmor user-namespace restriction treats Electron AppImages in practice.
- Codecs on 26.04: that a fresh Server has `universe` and `multiverse` enabled; that `ttf-mscorefonts-installer` still downloads from its sources and shows its dialog when apt is run interactively inside the script; which GStreamer element names cover each format; that Showtime uses the `va` hardware decoders; which Flatpak runtime branch `ffmpeg-full` must match and whether it downloads automatically; and that `libspa-0.2-modules-extra` really provides the Bluetooth AAC codec.
- Firewall on 26.04: that `ufw` 0.36.2 works with Linux 7.0 and the `iptables` backend 26.04 uses, and that `sshd -T` reports the real port when `ssh.socket` activation is in use (26.04's `openssh-server` ships a socket generator that should read `Port` from `sshd_config`).
- Wi-Fi on a fresh Server: the Server metapackages do not pull in `wpasupplicant` or `iw`; Subiquity installs `wpasupplicant` into the target only when a Wi-Fi interface is configured during installation. Still unverified: that the AX201's firmware loads on a fresh Server without network (`linux-firmware` ships with the kernel image, so it should).
- Snapd purge: that `ubuntu-server-minimal` depending on `snapd` was read from the archive index only. Confirm with `apt-get -s purge snapd` on a fresh 26.04 Server (a VM is enough) and see what else it would remove.
- DNS on 26.04: that `systemd-resolved` 259.5 routes every name to the global Cloudflare servers when the drop-in has `Domains=~.` (and still honors a connection's own domains), that NetworkManager 1.54 picks the resolved plugin by itself, and that `/etc/resolv.conf` is resolved's stub on a fresh Server. Check with `resolvectl status` and `resolvectl query` on Wi-Fi, Ethernet and a VPN if you have one.
- NTP on 26.04: that Ubuntu's chrony 4.8 is built with NTS support; that each of the seven ntp.br names kept really offers NTS and that `a/b/c.ntp.br` exist as plain NTP servers; what the debconf answer plus `dpkg-reconfigure chrony` does to the packaged sources file; whether a file in `/etc/NetworkManager/dispatcher.d/` really disables the packaged `20-chrony-dhcp` script; and whether NTS works when the clock starts far off. Check with `chronyc sources`, `chronyc authdata` and `chronyc tracking`.

## Dell G15 5530 notes

From the probe (taken on Ubuntu 25.04 Desktop):

- The laptop is in the BIOS's **discrete-GPU mode**: NVIDIA (RTX 3050 6GB Laptop, `10de:25ec`) is the boot GPU and drives the built-in panel and the HDMI output, and the Intel iGPU has no active display. The NVIDIA driver is therefore display-critical here; without it `nouveau` still gives a working but slower desktop.
- The NVMe drive sits behind **Intel VMD / RST ("RAID On")**. Linux handles it; do not change the BIOS storage mode, and note that an installer may not see the drive if that mode is changed.
- Configure **Wi-Fi in the Ubuntu installer**: a fresh Server has `wpasupplicant` only then, and netplan cannot bring up Wi-Fi without it. If it is missing and the machine is offline, the script stops with a message (plug in Ethernet or USB tethering and re-run).
- Secure Boot is disabled and is meant to stay off; see the DKMS note under Recovery.
- Re-run `probe/probe-machine.sh` on the fresh Server install, after `apt update` and before `setup.sh`.
