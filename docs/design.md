# Ubuntu Server → stock GNOME laptop: setup script design

Date: 2026-11-13. Status: awaiting approval.

## Intent and why

Turn a fresh **Ubuntu Server** install (26.04.1 today, or whichever LTS is
current at the time) into a lean, snap-free laptop running **vanilla GNOME
with GDM**, in Brazilian Portuguese, with working NVIDIA graphics, in one
re-runnable script.

Why Server and not Desktop (the user's question, answered together): Server
has no Ubuntu desktop to remove, so the script is an *allowlist* (install
this short set) instead of a *denylist* (chase Ubuntu's ever-changing
desktop packages every release). That keeps it working across LTS releases.
Switching the login screen last also means a failed run leaves a working TTY.

Target machine: **Dell G15 5530** (a different machine from the one used to
write this; it cannot be inspected from here). `probe/probe-machine.sh` is a
read-only script that gathers the facts this design assumes and writes
`probe/probe-machine.report.md` locally. That report is not versioned, because
it holds hardware identifiers; generate your own and check it before trusting the
"Unverified" list below.

## Goals

- After one run plus a reboot: boot to GDM, log in to a vanilla GNOME
  Wayland session (Adwaita, no Yaru, no Ubuntu dock or extensions).
- No snaps and no snap support; apt cannot bring snapd back by accident.
- NVIDIA driver working on the laptop, which runs with Secure Boot off (the
  user's decision). Pre-signed modules are preferred; DKMS is the fallback
  when they are not out yet, after a prompt. No MOK enrollment, ever.
- Brazilian Portuguese system language, ABNT2 keyboard on the TTY, GDM login
  screen and GNOME.
- Flatpak and Flathub enabled, with GNOME Software able to install from it.
- AppImages handled elegantly: double-click an `.AppImage` and it is
  integrated into the app menu, with in-place updates, via Gear Lever.
- Common audio and video formats play out of the box, with hardware video
  decoding where the hardware offers it (see "Codecs and media").
- Firewall on: `ufw` active at boot, incoming denied by default, outgoing
  allowed, and SSH allowed (see "Firewall").
- Cloudflare is the DNS resolver for every connection, and ntp.br is the
  time source (see "DNS and time sync").
- Re-running the script is safe: finished phases are skipped, a failed phase
  can be retried.
- Works on the next LTS with little or no change.
- Verifies internet access at the start. If there is none and Ethernet is
  not available, it walks the user through connecting to Wi-Fi.
- Default fonts are GNOME's own (Adwaita Sans, an Inter variation, and
  Adwaita Mono). **Cantarell is never installed.**

## Non-goals

- Ubuntu Desktop ISO as a starting point.
- Disk encryption / TPM (user said not needed).
- Truly upstream GNOME builds (source, non-Ubuntu repos). Ubuntu's apt
  packages carry Ubuntu patches; this is accepted.
- A browser (user will install their own).
- DVD/Blu-ray playback (`libdvd-pkg` builds `libdvdcss`, which is legally
  grey in some places, and the laptop has no optical drive), NVIDIA NVDEC
  video decoding (experimental; the Intel iGPU decodes instead), and the
  `ffmpeg` command-line tool. All easy to add later.
- Out of v1, easy to add later: auto-update tuning, system-wide
  dconf defaults (dark mode, tap-to-click), GNOME extensions, Dell G-Mode and
  thermal keys, backups/snapshots, hibernate, dual-boot tweaks, dev tools,
  a firewall GUI (`gufw`), SSH rate limiting (`ufw limit`), and firewall
  rules for anything other than SSH.
- DNS-over-TLS, and Cloudflare's filtered resolvers (`1.1.1.2` malware
  blocking, `1.1.1.3` family). The README says how to opt in to either.
- Serving time to other machines. chrony stays a client with no listening
  port.
- An automated VM test harness (can be added later).
- Unattended or fully non-interactive runs (the user said they won't run it
  that way). Prompts are still kept to a minimum.
- Fleet use or other machines. It should degrade gracefully elsewhere, not
  be designed for it.

## Anti-goals (a failure even if it "works")

- Leaves the machine with no way to log in (TTY or GDM).
- Turns Secure Boot off, or builds an unsigned (DKMS) NVIDIA module when
  Secure Boot is on or cannot be read.
- Turns the firewall on before an SSH allow rule exists, or resets rules
  the user already had.
- Leaves the machine without working name resolution or time sync, or
  removes needed Server packages (`chrony`, `systemd-resolved`, `netplan.io`
  and others) as a side effect of purging snapd.
- Hardcodes the G15 so that it breaks on hardware without NVIDIA.
- Cannot be safely re-run after a mid-way failure.
- Silently does destructive things with no dry-run.

## Constraints

- Run from the laptop's **console** (not SSH), as a sudo user, **attended**:
  the user is present and does not intend to run it unattended, so prompts
  are fine where they carry a real choice (Wi-Fi, the Microsoft fonts EULA).
  The script itself checks for internet and helps connect Wi-Fi if needed
  (see Preflight below). The NetworkManager switch can drop the connection.
- 26.04 ships `sudo-rs` and Rust coreutils by default. Avoid GNU-only flags.
- NVIDIA can only be tested on the real laptop. A VM covers everything else.

## Approaches considered

| | Approach | Trade-off |
|---|---|---|
| A | One linear bash script | Simplest, but a mid-way failure leaves a half-converted system and re-running is unsafe |
| **B** | **Bash script in idempotent phases (chosen)** | A bit more structure; `--dry-run`, log file, safe re-run |
| C | Ansible playbook | Idempotent for free, but adds a dependency to a fresh Server box and is heavy for one laptop |
| – | Autoinstall / cloud-init (dropped) | Runs only at install, cannot be re-run, awkward around the NVIDIA reboot |

The user chose **B**.

## Decided design

Each phase checks whether it is already done, logs what it does, and
honors `--dry-run`. Order (login screen switches last):

1. **Preflight**: root/sudo, Ubuntu LTS check, Server base, then the
   connectivity check below.
2. **Upgrade**: make sure the `universe` and `multiverse` components are
   enabled (codecs, `libfuse2t64` and the Intel media driver live there),
   then `apt update && apt full-upgrade`.
3. **Snaps out**: purge snapd and leftovers; apt pin so it cannot return.
   First protect the Server packages snapd's removal would drag out (see
   "Purging snapd safely").
4. **Server cleanup and firewall**: disable cloud-init; remove the Landscape
   and MOTD news nags; enable `ufw` with SSH allowed (see "Firewall").
5. **Hardware**: `intel-microcode`, `linux-firmware`, `firmware-sof-signed`,
   `fwupd`, `thermald`, `power-profiles-daemon`, Bluetooth, PipeWire,
   media codecs and Microsoft core fonts (see "Codecs and media"), fonts.
6. **NVIDIA**: if `lspci` shows an NVIDIA GPU, `ubuntu-drivers install`
   (regular drivers, not `--gpgpu`, which is for compute), which uses the
   pre-signed kernel modules. If those are not out yet for the newest
   installed kernel, ask the user before building the driver with DKMS, and
   only when `mokutil --sb-state` says Secure Boot is disabled. Add
   `switcheroo-control` for "Launch using Discrete GPU".
7. **pt-BR**: `pt_BR.UTF-8` locale, language packs including the GNOME
   pack, spellcheck, `America/Sao_Paulo`, ABNT2 keymap system-wide so the
   TTY and GDM pick it up.
8. **Networking**: netplan renderer → NetworkManager so GNOME Settings
   manages Wi-Fi; carry over the current connection. Then Cloudflare DNS
   and the ntp.br time sources (see "DNS and time sync").
9. **GNOME**: `gnome-shell`, `gdm3`, `gnome-session`, and a hand-picked app
   set (see calls below), including Showtime as the video player. No
   `ubuntu-*` desktop packages. See "Fonts".
10. **Flatpak and AppImage**: `flatpak`, `gnome-software` with the Flatpak
    plugin only, system-wide Flathub remote, then Gear Lever and the FUSE
    library AppImages need (see "AppImages"), Decibels as the audio player,
    and the Flatpak codec extensions (see "Codecs and media").
11. **Switch**: `systemctl set-default graphical.target`, confirm `gdm3` is
    the display manager, then reboot.

### Preflight connectivity (added at the user's request)

The script must confirm real internet access before changing anything.
Link-up is not enough; it checks that DNS resolves and that an HTTPS
request reaches the Ubuntu archive.

- **Internet works:** continue.
- **No internet, Ethernet has link:** tell the user Ethernet is up but
  internet is not (likely a DHCP or router problem), then still offer the
  Wi-Fi flow. This is my call, since the user only specified the no-Ethernet case.
- **No internet, no Ethernet:** start the Wi-Fi flow straight away.
- **Wi-Fi flow:** find the wireless interface, scan and list SSIDs, let
  the user pick one (or type a hidden name), read the password without
  echo, connect, and re-run the connectivity check. Allow retries, and
  allow cancelling, which exits cleanly with instructions. Nothing has
  been changed on the system at this point.
- **No terminal to prompt on:** fail with a clear message instead of
  hanging.
- `--dry-run` still runs the read-only check. If offline it says what the
  Wi-Fi flow would do, and does not touch network config.
- **No `wpa_supplicant`:** a Server install has it only when Wi-Fi was
  configured in the installer, and netplan cannot bring up Wi-Fi without it.
  If it is missing and the machine is offline, stop with a message: plug in
  Ethernet or USB tethering and re-run; next time configure Wi-Fi in the
  installer. Nothing is written.
- Out of scope: captive portals and WPA-Enterprise.

NetworkManager is not on a fresh Server install and cannot be installed
while offline, so this flow must use only what is already on the machine
(netplan plus `wpa_supplicant`, when present), not `nmcli`. The Wi-Fi profile it creates
must survive the later switch to NetworkManager (phase 8), with its file
permissions locked down since it holds the password.

### Fonts (added at the user's request)

The user asked for Inter instead of Cantarell. Checked against GNOME 50
upstream and the 26.04 package index: GNOME's default UI font is already
**Adwaita Sans** (`org.gnome.desktop.interface font-name` defaults to
`'Adwaita Sans 11'`, document font `'Adwaita Sans 12'`, monospace
`'Adwaita Mono 11'`), and Adwaita Sans is a variation of Inter. The user
chose to keep it rather than install the real `fonts-inter`.

- Do not set any font override; keep GNOME's defaults.
- `gnome-session` hard-depends on `fonts-adwaita`, so it is always present.
- **Cantarell must never be installed.** In 26.04 it is pulled in only by
  `vanilla-gnome-desktop`, `gnome-classic`, `fonts-recommended`,
  `mate-desktop-environment-core`, `phosh-core` and a few others;
  `gnome-session` merely suggests it. The hand-picked set avoids those.
- Safety net (my call): purge `fonts-cantarell` if present and apt-pin it
  to stay out. Note that a pin makes apt refuse packages that hard-depend
  on it, which is the intent; the user can remove the pin later.
- A final check fails loudly if `fonts-cantarell` is installed.

### AppImages (added at the user's request)

The user wants an elegant way to handle AppImages alongside Flatpak, and
chose **Gear Lever from Flathub** over a native, helper-script-only setup.

- Gear Lever (`it.mijorus.gearlever`, GPL-3.0, a GTK4/libadwaita Flatpak)
  organizes AppImages, generates desktop entries and app metadata, updates
  apps in place, and keeps multiple versions side by side. Install it
  system-wide from the Flathub remote set up in phase 10.
- No apt package for it exists in 26.04 (nor for appimagelauncher,
  appimaged or similar), which is why it comes from Flathub.
- Gear Lever launches AppImages on the host (it holds the
  `org.freedesktop.Flatpak` session-bus permission), so the host needs the
  FUSE 2 library: install `libfuse2t64` (universe). Do **not** install the
  legacy `fuse` package, as the AppImage project advises; newer AppImages
  bundle their own FUSE 3 runtime and need nothing.
- The installer must not depend on a graphical session: it runs as root
  during setup, before the first GNOME login.
- **Electron/Chromium AppImages and AppArmor** (my call): Ubuntu restricts
  unprivileged user namespaces through AppArmor, so some of these apps fail
  to start. The script will **not** turn that restriction off globally, as
  that weakens the whole system to fix a few apps. The README documents the
  two per-app fixes: a small AppArmor profile for that one AppImage, or
  its `--no-sandbox` flag as a last resort.

### Codecs and media (added at the user's request)

The user wants codec support so common audio and video formats play.
"Common" here means: containers MP4, MKV, WebM, AVI, MOV; video H.264,
H.265/HEVC, VP8/VP9, AV1; audio AAC, MP3, FLAC, Opus, Vorbis, ALAC.
Checked against the 26.04 package index: GStreamer is 1.28 and FFmpeg 8.0.

Everything below is a call I made.

- **Install the real packages, not `ubuntu-restricted-extras`.** Besides
  the Microsoft fonts (handled below), that metapackage recommends `unrar`
  and GNOME search-indexer extractors, neither of which was asked for, and
  it is an `ubuntu-*` package.
  Instead install what it wraps: `gstreamer1.0-plugins-good`, `-bad`,
  `-ugly`, `gstreamer1.0-libav`, `gstreamer1.0-pipewire`, and
  `libavcodec-extra`. `-bad`, `-ugly`, `-libav` and `libavcodec-extra` are
  in universe.
- **Microsoft core fonts** (the user said `ttf-mscorefonts-installer` is
  fine): install `ttf-mscorefonts-installer` (multiverse; Arial, Times New
  Roman and so on, for documents and sites that expect them). It shows a
  licence (EULA) dialog and downloads the fonts from a third-party server
  when installed. Because the user is at the console, run this one install
  with the normal interactive apt frontend, print a heads-up first, and
  **let the user accept the EULA themselves**; the script never pre-accepts
  it through debconf. Install it in its own step: if the download fails,
  warn and carry on, and a re-run retries it. GNOME's UI font comes from
  GSettings, not fontconfig, so it stays Adwaita Sans.
- **Hardware decoding.** Mesa's VA-API drivers already ship inside
  `libgl1-mesa-dri` for AMD. If `lspci` shows an Intel GPU, install
  `intel-media-va-driver-non-free` (multiverse; it conflicts with the free
  `intel-media-va-driver`, which is why only one is installed). On the G15
  this is the iGPU, which can decode while the NVIDIA GPU sleeps (in the
  BIOS's hybrid mode; the probe found the laptop in discrete-GPU mode, where
  NVIDIA drives the display). GStreamer
  1.28 includes the `va` plugin in `-bad`, so the older
  `gstreamer1.0-vaapi` is not needed. `vainfo` (universe) goes in for
  diagnosis.
- **Bluetooth audio:** `libspa-0.2-modules-extra` (universe) pulls
  `libfdk-aac`, which is what AAC headphones need under PipeWire. It also
  pulls `onnxruntime`; the builder should look at the size and drop it if
  it is heavy.
- **Players:** Showtime (`showtime` 50.0, apt, main) for video. It handles
  video only, and GNOME's audio player Decibels is not in the 26.04
  archive, so Decibels comes from Flathub (`org.gnome.Decibels`) in phase
  10. It shares the GNOME runtime that Gear Lever already needs, so it adds
  little.
- **Flatpak apps do not use the apt codecs.** They use their runtime's own.
  In phase 10, install the freedesktop `ffmpeg-full` extension (and
  `openh264`) that matches the runtime branch, so Flatpak apps such as
  Decibels or a Flathub browser can play H.264, HEVC and AAC.
- **Thumbnails:** `ffmpegthumbnailer` (universe) so GNOME Files shows
  video thumbnails.
- **Verify at the end of the phase:** check that GStreamer elements for each
  format above exist with `gst-inspect-1.0` (`gstreamer1.0-tools`), and
  warn, not abort, on any that is missing. The builder picks the element
  names. `gst-play-1.0` (`gstreamer1.0-plugins-base-apps`) is used for the
  README's manual playback check.

### Firewall (added at the user's request)

The user asked to enable `ufw` (which they believed comes pre-installed)
and allow SSH. Checked against the 26.04 index: `ufw` 0.36.2 is priority
"standard" but only *recommended* by `ubuntu-standard`, so a normal Server
install has it, but it is not guaranteed. It is inactive by default.

- If `ufw` is missing, install it.
- Add the SSH allow rule **before** enabling, so enabling can never cut off
  SSH. Allow the TCP port(s) `sshd` is actually configured for
  (`sshd -T`), not a hardcoded 22, because the user may have changed it.
  Use the `OpenSSH` application profile (shipped by `openssh-server`) when
  the port is 22, so `ufw status` reads naturally.
- Enable with `ufw --force enable` (the script has already decided, and the
  script runs on the console, not over SSH) and confirm the `ufw` service is
  enabled at boot.
- Policy: incoming denied, outgoing allowed. If `ufw` is inactive, set those
  defaults explicitly. If it is already active, leave the user's policy and
  rules alone. Never run `ufw reset`.
- Adding the rule and enabling are both safe to repeat (`ufw` skips an
  existing rule).
- `--dry-run` only reads `ufw status` and says what it would change.
- Everything incoming other than SSH is blocked. `ufw`'s stock rules still
  allow DHCP, IPv6 router advertisements and mDNS, so networking and
  device discovery keep working. Services that listen for connections
  (GNOME Remote Desktop, file sharing, KDE Connect, and so on) need their
  own rule; the README says how to add one.
- If `openssh-server` is not installed, still add the rule, but warn in the
  summary that nothing is listening yet. The script does not install or
  change `sshd` (see calls below).

### Purging snapd safely (found while researching; not asked for)

In the 26.04 index, `ubuntu-server-minimal` **depends on `snapd`**, next to
`cloud-init`, `chrony | time-daemon`, `systemd-resolved`,
`ubuntu-drivers-common`, `netplan.io` and more. Purging snapd therefore makes
apt remove the `ubuntu-server*` metapackages, and a later `autoremove` can
sweep out everything only they were holding, including things this design
needs (`chrony`, `systemd-resolved`, `netplan.io`, `ubuntu-drivers-common`).

- Before purging, run `apt-get -s purge snapd` and log what it would remove.
  Abort the phase with an explanation if the list holds anything other than
  snapd, snap-only packages and the Server metapackages.
- Mark the metapackages' dependencies as manually installed (except snapd
  and what other phases remove on purpose, such as the Landscape nags), so
  removing the metapackage removes nothing else. The builder may use an
  explicit allowlist instead.
- Losing the `ubuntu-server*` metapackages themselves is intended: the
  machine is no longer a server.

### DNS and time sync (added at the user's request)

The user asked for Cloudflare as the default DNS for all connections and
ntp.br as the default NTP. Both are system-wide settings, applied in phase 8
once NetworkManager is in charge.

**DNS: `systemd-resolved`, one drop-in file.**

- 26.04 already runs `systemd-resolved`, and NetworkManager hands it each
  connection's DNS automatically, so no NetworkManager configuration is
  needed. The script checks that `/etc/resolv.conf` points at resolved's stub
  and warns if not.
- Write `/etc/systemd/resolved.conf.d/10-cloudflare.conf`:

  ```
  [Resolve]
  DNS=1.1.1.1 1.0.0.1 2606:4700:4700::1111 2606:4700:4700::1001
  Domains=~.
  ```

- `Domains=~.` is what makes it a real default. Without it, resolved asks
  Cloudflare *and* each connection's DHCP DNS in parallel. With it, Cloudflare
  gets every name, except names matching a connection's own search or route
  domain, so a VPN or a company network still resolves its own internal names.
- Plain DNS, not DNS-over-TLS (my call, below).
- Right after writing the file and restarting `systemd-resolved`, test one
  lookup (`resolvectl query`). If it fails, remove the file, restart resolved,
  and warn that this network seems to block Cloudflare. The user is not left
  without DNS.
- Not done through NetworkManager: its `ignore-auto-dns` setting cannot be
  set as a global default, and its `[global-dns]` section replaces per-
  connection DNS completely, so VPN and corporate DNS would stop working.
- GNOME Settings will still list each connection's DHCP DNS; the name
  resolution itself goes through Cloudflare. The README says so.
- Escape hatch for captive portals, split-horizon DNS and VPNs that push
  DNS: delete the drop-in and run `systemctl restart systemd-resolved`.

**NTP: chrony 4.8 (Ubuntu's default) with the NTP.br servers.**

- NTP.br recommends chrony with **NTS** (authenticated time) on its
  stratum-1 servers, so the default client stays and only the sources change.
- Ubuntu's default sources live in the packaged
  `/etc/chrony/sources.d/ubuntu-ntp-pools.sources` (NTS pools
  `1-4.ntp.ubuntu.com` plus a bootstrap server), controlled by the debconf
  question `chrony/configure_ubuntu_pools_in_sourcesd`. Answer it `false`
  (non-interactively) and reconfigure `chrony`, which removes the file and
  stops upgrades from putting it back.
- Write `/etc/chrony/sources.d/ntp-br.sources` (a `.sources` file takes effect
  with `chronyc reload sources`, no restart): seven of the eight servers from
  NTP.br's Linux guide, each as `server <name> iburst nts`: `a.st1.ntp.br`,
  `c.st1.ntp.br`, `d.st1.ntp.br`, `e.st1.ntp.br`, `gps.nu.ntp.br`,
  `gps.jd.ntp.br`, `gps.ce.ntp.br`. **`b.st1.ntp.br` is left out:** its
  NTS key-exchange port (TCP 4460) was blocked from the user's network in
  the probe, and the other seven were open (re-tested later from a second
  machine on the same network, with the same result).
- Plus a plain-NTP fallback, `a.ntp.br`, `b.ntp.br`, `c.ntp.br` (`iburst`, no
  NTS), for networks that block NTS key exchange (TCP 4460) and for a clock
  so wrong at first boot that NTS certificates fail their date check. Seven
  authenticated sources outvote three plain ones while NTS works.
- `/etc/chrony/chrony.conf` is left alone. Ubuntu's file already has the
  settings NTP.br recommends (`driftfile`, `ntsdumpdir`, `maxupdateskew 100.0`,
  `rtcsync`, `makestep 1 3`, and a leap-second list).
- Ubuntu's stock `chrony.conf` also reads `/run/chrony-dhcp`, which a
  NetworkManager dispatcher script (`20-chrony-dhcp`) fills with whatever NTP
  servers the network's DHCP offers. To make ntp.br the only source, the
  script stops that script from running (my call, below); the builder picks
  how (for example shadowing it in `/etc/NetworkManager/dispatcher.d/`).
- `chrony` is installed if missing, `systemd-timesyncd` is not installed, and
  `timedatectl` should report the NTP service as active.
- The firewall needs no change: chrony only makes outbound connections (UDP
  123 and TCP 4460), and `ufw` allows outgoing by default.
- The ntp.br and chrony details come from NTP.br's Linux guide and the 26.04
  `chrony` 4.8 package contents; see "Unverified".

### Calls I made (the user did not decide these; check them)

- **DNS is plain, not DNS-over-TLS**, and uses standard `1.1.1.1`. The laptop
  roams: strict DoT breaks on networks that block port 853 and behind
  captive portals, and the opportunistic mode cannot authenticate Cloudflare
  anyway. The README gives a one-line opt-in (`DNSOverTLS=yes` with
  `1.1.1.1#cloudflare-dns.com`).
- **DNS has an automatic undo** if the first test lookup fails (see above).
- **ntp.br is the only time source**: DHCP-offered NTP servers are ignored
  and Ubuntu's own pools are removed. The `a/b/c.ntp.br` plain servers are a
  fallback inside "ntp.br", not another provider.
- **Snapd purge guard:** the metapackage-protection described in "Purging
  snapd safely".
- **Yaru pinned before the GNOME install:** `yaru-theme-gnome-shell`,
  `-gtk`, `-icon` and `-sound` get an apt pin of -10, because
  `gnome-shell-common` Recommends the first one and the simulation would
  otherwise always fall back to `--no-install-recommends` (losing
  `libpam-gnome-keyring`, `at-spi2-core` and others). The fallback stays as
  a safety net.
- Hand-picked GNOME apps instead of the `gnome-core` metapackage, which
  pulls Calendar, Contacts, Connections and more. Suggested set: Files,
  Terminal/Console, Text Editor, Settings, Software, image viewer, PDF
  viewer, system monitor, and Showtime for video (Decibels for audio comes
  from Flathub, see "Codecs and media").
- Disable (not remove) cloud-init; remove Landscape and MOTD nags.
- Keep `openssh-server` as the install left it; do not install, remove or
  reconfigure it. The firewall rule is added either way.
- Script messages and comments in English.
- Layout: `setup.sh` plus one file per phase, but the builder may choose.
- **NVIDIA with no signed modules** for the installed kernel or driver
  branch: warn, skip NVIDIA (nouveau stays), and carry on. Never fall back
  to DKMS silently, never trigger MOK enrollment, never abort the whole
  run. Preflight reports `mokutil --sb-state`, and the final summary says
  how to retry once signed modules catch up with the kernel.
- **Wayland on hybrid NVIDIA:** do not force it or override GDM's udev
  rules. Prefer Wayland, accept whatever GDM chooses, and make sure
  `nvidia-drm.modeset=1` is in effect. The README documents TTY recovery
  (`systemctl set-default multi-user.target`, then reboot) if the graphical
  session is broken after reboot.
- **Deliverable:** the script plus a README with a manual verification
  checklist (the "Success looks like" list). No VM test harness in v1; the
  first run on the real laptop counts as acceptance for the NVIDIA parts.

- **DKMS fallback for NVIDIA** (the user chose it): the prompt defaults to
  yes, but it is never shown, and nothing is built, unless `mokutil
  --sb-state` reports Secure Boot disabled. A missing or failing `mokutil`
  counts as "not sure" and skips DKMS, because on this laptop NVIDIA drives
  the built-in display and a module that fails to load leaves the desktop
  without a driver.

### Left to the builder

Exact package lists, file layout, log format, how phase completion is
recorded, how to preserve the live connection through the netplan →
NetworkManager switch, and the apt pin syntax.

## Success looks like

After the run and a reboot:

- GDM appears in Portuguese with the ABNT2 layout, and the session is
  vanilla GNOME on Wayland.
- `snap` is absent and `apt install snapd` does not install it.
- `nvidia-smi` shows the GPU (via pre-signed modules, or DKMS if the user
  accepted the prompt), and no MOK enrollment was requested.
- Wi-Fi is managed in GNOME Settings, and GNOME Software shows Flathub.
- Sample files in each common format (see "Codecs and media") play in
  Showtime and Decibels, an H.264 or HEVC clip plays in a Flatpak app, and
  `vainfo` lists the Intel decoders on the laptop.
- Gear Lever is installed, and opening a downloaded `.AppImage` with it adds
  the app to the GNOME app menu and the AppImage actually launches.
- No `ubuntu-session`, `ubuntu-desktop` or Yaru packages are installed.
- `fonts-cantarell` is not installed, and the UI font is Adwaita Sans.
- `fc-match Arial` resolves to Arial (Microsoft core fonts installed).
- `ufw status verbose` shows active, incoming denied, outgoing allowed, and
  the SSH rule; it is still active after a reboot, and (if `openssh-server`
  is installed) an SSH login from another machine works.
- `resolvectl status` shows Cloudflare as the global DNS with `~.`, and
  `resolvectl query` answers through `1.1.1.1` on Wi-Fi and on Ethernet.
- `chronyc sources` lists the ntp.br servers and no Ubuntu or DHCP ones;
  `chronyc authdata` shows NTS keys loaded for them; `chronyc tracking`
  shows a synchronized clock; `timedatectl` says the NTP service is active.
- After the snapd purge, `chrony`, `systemd-resolved`, `netplan.io` and
  `ubuntu-drivers-common` are still installed, and `apt autoremove --dry-run`
  removes none of them.
- A second run changes nothing, and `--dry-run` changes nothing.

## What the probe showed (Dell G15 5530, taken on Ubuntu 25.04 Desktop)

Source: the probe report from the G15 5530 (`probe/probe-machine.report.md`, generated locally and not versioned). Plan package names were also checked
against the real 26.04 (`resolute`) archive indexes.

**Changed the spec**
- `sof-firmware` does not exist in 26.04 (or 25.04). It is `firmware-sof-signed`
  there, which `linux-firmware` also Recommends. The hardware list uses the
  new name. Unknown names abort the run in phase 2, so this would have
  stopped the script.
- `b.st1.ntp.br`: its NTS key-exchange port (TCP 4460) is blocked from the
  user's network (the other seven are open), so it is not in the chrony list.
- A fresh Server may lack `wpasupplicant`: the Wi-Fi flow stops with a hint
  (see "Preflight connectivity").

**Facts the builder and the README must carry**
- NVIDIA RTX 3050 6GB Laptop (`10de:25ec`, GA107BM) is supported by the 26.04
  branches 580, 595 and 615, all open-kernel-module variants. The 26.04
  newest kernel (`7.0.0-43`) has pre-signed modules for 595 and 615, which
  is the reason the plan checks signed modules against the newest installed
  kernel and skips with a note, rather than falling back to DKMS.
- The laptop is in the BIOS's **discrete-GPU mode**: NVIDIA is the boot GPU
  and drives the built-in panel and the HDMI output, and the Intel iGPU has
  no active display. The NVIDIA driver is therefore display-critical here;
  without it `nouveau` still gives a working but slower desktop.
- The NVMe drive sits behind **Intel VMD / RST ("RAID On")**. Linux handles
  it; do not change the BIOS storage mode, and note that an installer may
  not see the drive if that mode is changed.
- Wi-Fi (Intel AX201), Bluetooth (AX201), audio (Intel SOF) and Ethernet
  (Realtek r8169) all work with in-kernel drivers and `linux-firmware`, so the
  hardware phase needs nothing beyond the generic list. The Dell WMI,
  thermal and `platform_profile` support is already in the kernel;
  `power-profiles-daemon` uses it.
- **Secure Boot is disabled** on the laptop, and the user decided it stays
  off. That is why the NVIDIA phase may fall back to DKMS (after a prompt)
  when pre-signed modules lag a new kernel. If Secure Boot is ever turned on,
  DKMS modules will not load: reinstall the signed `linux-modules-nvidia-*`
  package and remove the `nvidia-dkms-*` one first.
- The disk is about 90% full and a Ventoy USB (likely the install media) is
  present.

**Not touched**: the user's current desktop software (Docker, VirtualBox,
.NET, VS Code, Chrome and so on) is not part of this script.

## Unverified; the builder must check before relying on it

- NVIDIA DKMS fallback: that `nvidia-dkms-<branch>-open` exists and builds
  against the 26.04 kernel (7.0), that `linux-headers-generic` is enough for
  DKMS to build for the newest kernel, and that `ubuntu-drivers install`
  really prefers the pre-signed modules over DKMS when both exist.

- G15 5530 hardware: now read from the user's probe report (`probe/probe-machine.report.md`, not versioned),
  but taken on the laptop's current **Ubuntu 25.04 Desktop**, not a fresh 26.04
  Server. The hardware facts hold; the apt, NetworkManager, netplan, chrony and
  Secure Boot state describe 25.04 Desktop and prove nothing about 26.04 Server.
  Re-run `probe/probe-machine.sh` on the fresh Server install, after
  `apt update` and before `setup.sh`. See "What the probe showed".
- That `gdm3` without `yaru-theme-gnome-shell` falls back to the upstream
  greeter look.
- Exact 26.04 package names (language packs, `switcheroo-control`,
  Flatpak plugin) via `check-language-support` and `apt-cache`.
- That GNOME 50 has no X11 session (release notes mention X11 code
  cleanup).
- That `ubuntu-drivers install` on Server picks a regular (non
  `-server`) driver without `--gpgpu`.
- AppImage support on 26.04: that `libfuse2t64` is still the right package
  (26.04 also has `fuse3` and a transitional `fuse` 3.18.2), that Gear
  Lever works from a system-wide Flatpak install, and how 26.04's AppArmor
  user-namespace restriction treats Electron AppImages in practice.
- Codecs on 26.04: that a fresh Server has `universe` and `multiverse`
  enabled; that `ttf-mscorefonts-installer` still downloads from its
  sources and shows its dialog when apt is run interactively inside the
  script; which GStreamer element names cover each format; that Showtime
  uses the `va` hardware decoders; which Flatpak runtime branch
  `ffmpeg-full` must match and whether it downloads automatically; and
  that `libspa-0.2-modules-extra` really provides the Bluetooth AAC codec.
- Firewall on 26.04: that `ufw` 0.36.2 works with Linux 7.0 and the
  `iptables` backend 26.04 uses, and that `sshd -T` reports the real port
  when `ssh.socket` activation is in use (26.04's `openssh-server` ships a
  socket generator that should read `Port` from `sshd_config`).
- Wi-Fi on a fresh Server: checked in the 26.04 archive and in Subiquity's
  source. The Server metapackages do not pull in `wpasupplicant` or `iw`.
  Subiquity installs `wpasupplicant` into the target only when a Wi-Fi
  interface is configured during installation. So the Wi-Fi flow needs
  `wpa_supplicant` and, if it is missing, stops and points to Ethernet or USB
  tethering (and to configuring Wi-Fi in the installer next time). Still
  unverified: that the AX201's firmware loads on a fresh Server without
  network (`linux-firmware` ships with the kernel image, so it should).
- Snapd purge: that `ubuntu-server-minimal` depending on `snapd` was read
  from the archive index only. Confirm with `apt-get -s purge snapd` on a
  fresh 26.04 Server (a VM is enough) and see what else it would remove.
- DNS on 26.04: that `systemd-resolved` 259.5 routes every name to the global
  Cloudflare servers when the drop-in has `Domains=~.` (and still honors a
  connection's own domains), that NetworkManager 1.54 picks the resolved
  plugin by itself, and that `/etc/resolv.conf` is resolved's stub on a
  fresh Server. Check with `resolvectl status` and `resolvectl query` on
  Wi-Fi, Ethernet and a VPN if the user has one.
- NTP on 26.04: that Ubuntu's chrony 4.8 is built with NTS support; that
  each of the seven ntp.br names kept really offers NTS (the NTP.br page lists
  it for all, and the probe saw TCP 4460 open on them, but no NTS handshake was
  done) and that `a/b/c.ntp.br` exist as plain NTP servers; what the debconf answer plus `dpkg-reconfigure chrony` does
  to the packaged sources file; whether a file in
  `/etc/NetworkManager/dispatcher.d/` (or a `/dev/null` symlink) really
  disables the packaged `20-chrony-dhcp` script; and whether NTS works when
  the clock starts far off. Check with `chronyc sources`, `chronyc authdata`
  and `chronyc tracking`.
