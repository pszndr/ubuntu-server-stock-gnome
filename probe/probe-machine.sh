#!/usr/bin/env bash
# probe-machine.sh - read-only probe of the machine the setup script will run on.
#
# Collects the hardware, OS and package facts that docs/design.md and the plan
# assume or list under "Unverified", and writes one Markdown report next to this
# script. It changes nothing on the system except writing that report.
#
# Usage:   sudo ./probe-machine.sh [--wifi-scan] [--out FILE]
#   --wifi-scan  also run one real `iw` scan (brings the Wi-Fi link up briefly,
#                then restores it). Prints counts only, never network names.
#   --out FILE   write the report there instead of next to the script.
#
# Run it on the laptop, ideally on the fresh Ubuntu Server install before
# ./setup.sh, after `sudo apt update` so package lookups are meaningful.

set -u
export LC_ALL=C LANG=C LANGUAGE=C
export PATH="$PATH:/usr/local/sbin:/usr/sbin:/sbin"
umask 022

VERSION=1
TOTAL_SECTIONS=12

usage() { sed -n '2,15p' "${BASH_SOURCE[0]:-$0}" | sed 's/^# \{0,1\}//'; }

ARGS=("$@")
WIFI_SCAN=0
OUT=""
while [ $# -gt 0 ]; do
  case $1 in
    --wifi-scan) WIFI_SCAN=1 ;;
    --out) [ $# -ge 2 ] || { echo "--out needs a file" >&2; exit 2; }; OUT=$2; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

SELF=$(readlink -f "${BASH_SOURCE[0]:-$0}" 2>/dev/null || true)

if [ "$(id -u)" -ne 0 ]; then
  if [ -t 0 ] && [ -f "$SELF" ] && command -v sudo >/dev/null 2>&1; then
    printf 'Some checks need root. Re-run with sudo now? [Y/n] ' >&2
    read -r answer
    case ${answer:-y} in
      [Nn]*) ;;
      *) exec sudo bash "$SELF" "${ARGS[@]}" ;;
    esac
  fi
  echo "Continuing without root: root-only checks will be marked as skipped." >&2
fi

WORK=$(mktemp -d) || exit 1
trap 'rm -rf "$WORK"' EXIT
BODY=$WORK/body.md
FACTS=$WORK/facts.txt
: >"$BODY"; : >"$FACTS"
NEEDS_ROOT=()
NOT_INSTALLED=()
SECTION=0

# ---------------------------------------------------------------------------
# Inputs mirrored from the plan (Task 2 package lists). Keep in sync with it.
# ---------------------------------------------------------------------------
PKGS_HARDWARE="pciutils linux-firmware firmware-sof-signed fwupd thermald power-profiles-daemon bluez pipewire pipewire-pulse wireplumber fonts-noto-color-emoji fonts-liberation"
PKGS_CODECS="gstreamer1.0-plugins-good gstreamer1.0-plugins-bad gstreamer1.0-plugins-ugly gstreamer1.0-libav gstreamer1.0-pipewire gstreamer1.0-tools gstreamer1.0-plugins-base-apps libavcodec-extra ffmpegthumbnailer vainfo libspa-0.2-modules-extra"
PKGS_NVIDIA="switcheroo-control"
PKGS_PTBR="language-selector-common language-pack-pt language-pack-gnome-pt hunspell-pt-br"
PKGS_GNOME="gnome-shell gdm3 gnome-session gnome-control-center nautilus gnome-console gnome-text-editor gnome-software loupe papers gnome-system-monitor showtime xdg-desktop-portal-gnome gnome-keyring gvfs"
PKGS_FLATPAK="flatpak gnome-software-plugin-flatpak libfuse2t64"
PKGS_OTHER="intel-microcode amd64-microcode intel-media-va-driver-non-free intel-media-va-driver ttf-mscorefonts-installer language-pack-pt-base language-pack-gnome-pt-base network-manager chrony ufw systemd-resolved netplan.io ubuntu-drivers-common mokutil wpasupplicant iw openssh-server software-properties-common gnome-software-plugin-snap"
FORBIDDEN_RE='^(ubuntu-desktop.*|ubuntu-session|ubuntu-restricted-.*|yaru-.*|gnome-core|vanilla-gnome-desktop|gnome-classic|fonts-recommended|fonts-cantarell|snapd|gnome-shell-extension-ubuntu-dock)$'
SIM_ALL_PKGS="$PKGS_HARDWARE $PKGS_CODECS $PKGS_NVIDIA $PKGS_PTBR $PKGS_GNOME $PKGS_FLATPAK intel-microcode intel-media-va-driver-non-free ttf-mscorefonts-installer"
CHECK_PKGS=$(printf '%s\n' $PKGS_HARDWARE $PKGS_CODECS $PKGS_NVIDIA $PKGS_PTBR $PKGS_GNOME $PKGS_FLATPAK $PKGS_OTHER | sort -u | tr '\n' ' ')
STATUS_PKGS="ubuntu-server-minimal ubuntu-server ubuntu-standard ubuntu-minimal ubuntu-desktop ubuntu-desktop-minimal ubuntu-session gnome-shell gdm3 snapd cloud-init landscape-common ubuntu-pro-client lxd-installer network-manager netplan.io systemd-resolved systemd-timesyncd chrony ufw openssh-server wpasupplicant iw mokutil ubuntu-drivers-common software-properties-common pciutils usbutils efibootmgr fwupd thermald power-profiles-daemon linux-firmware sof-firmware intel-microcode amd64-microcode fonts-cantarell flatpak libfuse2t64 fuse3 fuse unattended-upgrades needrestart keyboard-configuration console-setup language-selector-common locales curl wget python3"
TOOLS="curl wget iw wpa_supplicant wpa_cli nmcli netplan ip ss rfkill lspci lsusb lsblk mokutil ubuntu-drivers chronyc chronyd resolvectl timedatectl localectl ufw sshd add-apt-repository apt-get apt-cache apt-mark dpkg-query dpkg-reconfigure debconf-set-selections debconf-show locale-gen update-locale udevadm update-initramfs check-language-support flatpak gst-inspect-1.0 fc-match snap systemctl journalctl dmesg efibootmgr vainfo nvidia-smi python3 shellcheck git"
NTP_NTS="a.st1.ntp.br b.st1.ntp.br c.st1.ntp.br d.st1.ntp.br e.st1.ntp.br gps.nu.ntp.br gps.jd.ntp.br gps.ce.ntp.br"
NTP_PLAIN="a.ntp.br b.ntp.br c.ntp.br"
export WORK PKGS_HARDWARE PKGS_CODECS PKGS_NVIDIA PKGS_PTBR PKGS_GNOME PKGS_FLATPAK PKGS_OTHER FORBIDDEN_RE \
  SIM_ALL_PKGS CHECK_PKGS STATUS_PKGS TOOLS NTP_NTS NTP_PLAIN WIFI_SCAN

# ---------------------------------------------------------------------------
# Report plumbing
# ---------------------------------------------------------------------------
have() { command -v "$1" >/dev/null 2>&1; }
rd() { cat "$1" 2>/dev/null || echo "-"; }
cap() { cat "$WORK/$1.out" 2>/dev/null; }

# Masks what must not leave the machine: MAC tails, UUIDs, serial numbers.
redact() {
  sed -E \
    -e 's/([0-9A-Fa-f]{2}:[0-9A-Fa-f]{2}:[0-9A-Fa-f]{2}):[0-9A-Fa-f]{2}:[0-9A-Fa-f]{2}:[0-9A-Fa-f]{2}/\1:xx:xx:xx/g' \
    -e 's/[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}/<uuid>/g' \
    -e 's/(SerialNumber|Serial Number|SerialNo)[:=] *[^ ]+/\1: <redacted>/g' \
    -e 's/^([[:space:]]*ssid) .*/\1 <redacted>/' \
    -e 's#/home/[^/ ]+#/home/<user>#g'
}

sec() {
  SECTION=$((SECTION + 1))
  printf '[%d/%d] %s\n' "$SECTION" "$TOTAL_SECTIONS" "$1" >&2
  printf '\n## %d. %s\n' "$SECTION" "$1" >>"$BODY"
}

# show [-t SECS] [-m MAXLINES] [-k KEY] [-l LABEL] [-r] 'command string'
# Runs the command string in a fresh bash (so a timeout can kill a whole
# pipeline), appends a fenced block to the report, and with -k keeps the raw
# output for the summary. -r marks commands that need root.
show() {
  local t=30 m=150 key="" label="" root=0
  while [ $# -gt 1 ]; do
    case $1 in
      -t) t=$2; shift 2 ;;
      -m) m=$2; shift 2 ;;
      -k) key=$2; shift 2 ;;
      -l) label=$2; shift 2 ;;
      -r) root=1; shift ;;
      *) break ;;
    esac
  done
  local cmd=$1 first out rc nl
  [ -n "$label" ] || label=$cmd
  first=${cmd%% *}

  if [ "$root" = 1 ] && [ "$(id -u)" -ne 0 ]; then
    NEEDS_ROOT+=("$label")
    [ -z "$key" ] || : >"$WORK/$key.out"
    printf '\n#### $ %s\n```\n(skipped: needs root)\n```\n' "$label" >>"$BODY"
    return 0
  fi
  if ! type -t "$first" >/dev/null 2>&1; then
    NOT_INSTALLED+=("$first")
    [ -z "$key" ] || : >"$WORK/$key.out"
    printf '\n#### $ %s\n```\n(not installed: %s)\n```\n' "$label" "$first" >>"$BODY"
    return 0
  fi

  out=$(timeout "$t" bash -c "$cmd" 2>&1)
  rc=$?
  [ -z "$key" ] || printf '%s\n' "$out" | awk 'NF || NR>1' >"$WORK/$key.out"
  out=$(printf '%s\n' "$out" | redact)
  nl=$(printf '%s\n' "$out" | wc -l)
  {
    printf '\n#### $ %s\n```\n' "$label"
    if [ -z "$out" ]; then
      echo '(no output)'
    else
      printf '%s\n' "$out" | awk -v m="$m" 'NR<=m'
      [ "$nl" -le "$m" ] || printf '... (%d more lines truncated)\n' "$((nl - m))"
    fi
    if [ "$rc" -ne 0 ] && { [ -z "$out" ] || [ "$rc" -eq 124 ]; }; then
      printf '(exit status %d%s)\n' "$rc" "$([ "$rc" -eq 124 ] && echo ', timed out')"
    fi
    echo '```'
  } >>"$BODY"
}

fact() { printf '%-34s %s\n' "$1" "$2" >>"$FACTS"; }

# Installed state ("ii") of a package, from the package-status table.
pst() { cap pkgs | awk -v p="$1" '$1 == p { print ($2 == "ii" ? "yes" : "no"); f = 1; exit } END { if (!f) print "no" }'; }

# ---------------------------------------------------------------------------
# Probe helpers (exported so `show` can run them in a fresh bash)
# ---------------------------------------------------------------------------
dmi_info() {
  local f
  for f in sys_vendor product_name product_family product_sku board_vendor board_name board_version \
           bios_vendor bios_version bios_date chassis_type; do
    printf '%-16s %s\n' "$f" "$(rd "/sys/class/dmi/id/$f")"
  done
}

cpu_info() {
  lscpu 2>/dev/null | grep -E '^(Architecture|Vendor ID|Model name|CPU family|Model|Stepping|CPU\(s\)|Thread\(s\) per core|Core\(s\) per socket|Hypervisor vendor):'
  grep -m1 '^microcode' /proc/cpuinfo
}

power_info() {
  local d
  for d in /sys/class/power_supply/*; do
    [ -e "$d/type" ] || continue
    printf '%s type=%s status=%s technology=%s design_energy=%s\n' "${d##*/}" \
      "$(rd "$d/type")" "$(rd "$d/status")" "$(rd "$d/technology")" "$(rd "$d/energy_full_design")"
  done
  echo "platform_profile: $(rd /sys/firmware/acpi/platform_profile) (choices: $(rd /sys/firmware/acpi/platform_profile_choices))"
  lsmod 2>/dev/null | grep -E '^(dell|alienware|wmi|intel_rapl|int340|processor_thermal|thermal)' || true
}

boot_info() {
  if [ -d /sys/firmware/efi ]; then echo "boot mode: UEFI"; else echo "boot mode: legacy BIOS"; fi
  echo "kernel cmdline: $(cat /proc/cmdline 2>/dev/null)"
  echo "lockdown: $(rd /sys/kernel/security/lockdown)"
}

secure_boot_state() {
  if have mokutil; then mokutil --sb-state 2>&1; return; fi
  local f v
  f=$(ls /sys/firmware/efi/efivars/SecureBoot-* 2>/dev/null | head -n1)
  if [ -n "$f" ]; then
    v=$(od -An -tu1 -j4 -N1 "$f" 2>/dev/null | tr -d ' ')
    case $v in
      1) echo "SecureBoot enabled (EFI variable; mokutil not installed)" ;;
      0) echo "SecureBoot disabled (EFI variable; mokutil not installed)" ;;
      *) echo "unknown (EFI variable unreadable)" ;;
    esac
  else
    echo "unknown (no mokutil, no EFI variable)"
  fi
}

tool_flavors() {
  local t p
  for t in sudo ls cp mv date sort stat install readlink mktemp tr cut sed awk grep find xargs tar bash; do
    p=$(command -v "$t" 2>/dev/null) || { printf '%-9s MISSING\n' "$t"; continue; }
    printf '%-9s %-28s %s\n' "$t" "$(readlink -f "$p")" "$("$t" --version 2>&1 | head -n1)"
  done
}

tool_inventory() {
  local t p
  for t in $TOOLS; do
    p=$(command -v "$t" 2>/dev/null) && printf '%-24s %s\n' "$t" "$p" || printf '%-24s MISSING\n' "$t"
  done
}

pkg_status_table() {
  local p s
  for p in $STATUS_PKGS; do
    s=$(dpkg-query -W -f='${db:Status-Abbrev} ${Version}' "$p" 2>/dev/null) || s="-"
    printf '%-28s %s\n' "$p" "${s:--}"
  done
}

apt_index_info() {
  local f n newest age
  n=$(ls /var/lib/apt/lists 2>/dev/null | grep -c 'Packages')
  echo "package index files: $n"
  f=$(ls -t /var/lib/apt/lists/*Packages* 2>/dev/null | head -n1)
  if [ -n "$f" ]; then
    newest=$(stat -c %Y "$f" 2>/dev/null)
    [ -z "$newest" ] || { age=$(( ($(date +%s) - newest) / 86400 )); echo "newest index age: ${age} day(s)"; }
  else
    echo "newest index age: unknown (no index files; run 'sudo apt update')"
  fi
}

# Candidate version and archive component for every package the plan names.
candidates_table() {
  have apt-cache || { echo "apt-cache not available"; return 0; }
  local p c args=""
  declare -A inst cand comp
  while read -r p i c; do inst[$p]=$i; cand[$p]=$c; done < <(apt-cache policy $CHECK_PKGS 2>/dev/null | awk '
    /^[^ ].*:$/ { if (p != "") print p, i, c; p = $1; sub(/:$/, "", p); i = ""; c = "" }
    /^  Installed:/ { i = $2 }
    /^  Candidate:/ { c = $2 }
    END { if (p != "") print p, i, c }')
  for p in $CHECK_PKGS; do
    c=${cand[$p]:-}
    if [ -n "$c" ] && [ "$c" != "(none)" ]; then args="$args $p=$c"; fi
  done
  if [ -n "$args" ]; then
    while read -r p c; do comp[$p]=$c; done < <(apt-cache show $args 2>/dev/null | awk '
      /^Package:/ { p = $2 }
      /^Filename:/ { if (!(p in seen)) { split($2, a, "/"); print p, a[2]; seen[p] = 1 } }')
  fi
  : >"$WORK/available.txt"; : >"$WORK/missing.txt"
  printf '%-34s %-22s %-14s %s\n' PACKAGE INSTALLED CANDIDATE COMPONENT
  for p in $CHECK_PKGS; do
    c=${cand[$p]:-}
    if [ -z "$c" ] || [ "$c" = "(none)" ]; then
      printf '%-34s %-22s %-14s %s\n' "$p" "${inst[$p]:-}" "NO CANDIDATE" "-"
      echo "$p" >>"$WORK/missing.txt"
    else
      printf '%-34s %-22s %-14s %s\n' "$p" "${inst[$p]:-(none)}" "$c" "${comp[$p]:-?}"
      echo "$p" >>"$WORK/available.txt"
    fi
  done
}

# sim_install LABEL NOREC PKG... : apt-get -s over the packages that have a candidate.
sim_install() {
  local label=$1 norec=$2 p avail="" skipped="" out rc names forb flags=()
  shift 2
  for p in "$@"; do
    if grep -qxF "$p" "$WORK/available.txt" 2>/dev/null; then avail="$avail $p"; else skipped="$skipped $p"; fi
  done
  if [ -z "$avail" ]; then
    echo "nothing to simulate: no listed package has an apt candidate (run 'sudo apt update' first?)"
    return 0
  fi
  [ "$norec" = 1 ] && flags=(--no-install-recommends)
  out=$(apt-get -s install "${flags[@]}" $avail 2>&1); rc=$?
  names=$(printf '%s\n' "$out" | awk '$1 == "Inst" { print $2 }')
  forb=$(printf '%s\n' "$names" | grep -E "$FORBIDDEN_RE" | tr '\n' ' ')
  echo "apt-get exit status:              $rc"
  echo "listed, simulated:                $(echo $avail | wc -w)"
  echo "listed, skipped (no candidate):   ${skipped:-none}"
  echo "packages that would be installed: $(printf '%s\n' "$names" | grep -c .)"
  echo "forbidden among them:             ${forb:-none}"
  printf '%s\n' "$out" | grep -E '^(E|W):' | head -n 10
  echo "would install:"
  printf '%s\n' "$names" | tr '\n' ' ' | fold -s -w 100
  echo
  printf 'rc=%s\ncount=%s\nforbidden=%s\n' "$rc" "$(printf '%s\n' "$names" | grep -c .)" "${forb:-none}" >"$WORK/sim_$label.txt"
}

# Both the running kernel and the kernel a full-upgrade would bring.
nvidia_signed_table() {
  have apt-cache || { echo "apt-cache not available"; return 0; }
  local running newest b k c variants
  running=$(uname -r)
  newest=$(apt-cache depends linux-image-generic 2>/dev/null | awk '/Depends: linux-image-[0-9]/ { sub(/^.*linux-image-/, ""); print; exit }')
  echo "running kernel:                $running"
  echo "kernel after full-upgrade:     ${newest:-unknown} (from linux-image-generic)"
  echo "linux-image-generic candidate: $(apt-cache policy linux-image-generic 2>/dev/null | awk '/Candidate:/ { print $2 }')"
  variants=$(apt-cache pkgnames nvidia-driver- 2>/dev/null | sed -nE 's/^nvidia-driver-([0-9]+(-open)?)$/\1/p' | sort -un)
  if [ -z "$variants" ]; then echo "no nvidia-driver-<N> packages known to apt"; return 0; fi
  echo
  echo "signed module package per driver (the plan checks linux-modules-nvidia-<N>-<kernel>):"
  for b in $variants; do
    for k in "$running" "$newest"; do
      [ -n "$k" ] || continue
      c=$(apt-cache policy "linux-modules-nvidia-$b-$k" 2>/dev/null | awk '/Candidate:/ { print $2 }')
      printf '  nvidia-driver-%-9s kernel %-22s %s\n' "$b" "$k" "${c:-none}"
      [ "$k" != "$newest" ] || break
    done
  done
}

gpu_blocks() {
  lspci -nnk 2>/dev/null | awk '
    /^[^ \t]/ { keep = ($0 ~ /VGA compatible|3D controller|Display controller|\[10de:/) }
    keep'
}

gpu_sysfs() {
  local d cls drv
  for d in /sys/bus/pci/devices/*; do
    cls=$(cat "$d/class" 2>/dev/null) || continue
    case $cls in 0x03*) ;; *) continue ;; esac
    drv=-; [ -e "$d/driver" ] && drv=$(basename "$(readlink -f "$d/driver")")
    printf '%s %s:%s driver=%s boot_vga=%s runtime_pm=%s power_control=%s\n' "${d##*/}" \
      "$(rd "$d/vendor" | sed 's/^0x//')" "$(rd "$d/device" | sed 's/^0x//')" "$drv" \
      "$(rd "$d/boot_vga")" "$(rd "$d/power/runtime_status")" "$(rd "$d/power/control")"
  done
}

drm_connectors() {
  local c n card drv
  for c in /sys/class/drm/card*-*; do
    [ -e "$c/status" ] || continue
    n=${c##*/}; card=${n%%-*}
    drv=-; [ -e "/sys/class/drm/$card/device/driver" ] && drv=$(basename "$(readlink -f "/sys/class/drm/$card/device/driver")")
    printf '%-22s %-8s %-13s %s\n' "$n" "$drv" "$(rd "$c/status")" "$(head -n1 "$c/modes" 2>/dev/null)"
  done
  echo "backlight: $(ls /sys/class/backlight 2>/dev/null | tr '\n' ' ')"
}

net_ifaces() {
  local d n kind drv pci
  printf '%-14s %-8s %-12s %-10s %-8s %-8s %-6s %s\n' NAME KIND DRIVER PCI_ID STATE CARRIER SPEED MAC
  for d in /sys/class/net/*; do
    n=${d##*/}; [ "$n" = lo ] && continue
    if [ -d "$d/wireless" ] || [ -d "$d/phy80211" ]; then kind=wifi
    elif [ -e "$d/device" ]; then kind=wired
    else kind=virtual; fi
    drv=-; [ -e "$d/device/driver" ] && drv=$(basename "$(readlink -f "$d/device/driver")")
    pci=-; [ -e "$d/device/vendor" ] && pci="$(rd "$d/device/vendor" | sed 's/^0x//'):$(rd "$d/device/device" | sed 's/^0x//')"
    printf '%-14s %-8s %-12s %-10s %-8s %-8s %-6s %s\n' "$n" "$kind" "$drv" "$pci" \
      "$(rd "$d/operstate")" "$(rd "$d/carrier")" "$(rd "$d/speed")" "$(rd "$d/address")"
  done
}

default_route_devs() {
  ip -o route show default 2>/dev/null | awk '{ for (i = 1; i <= NF; i++) if ($i == "dev") print $(i + 1) }' | sort -u
}

# Netplan files with Wi-Fi names and secrets removed.
netplan_redacted() {
  local f
  ls -l /etc/netplan 2>/dev/null
  for f in /etc/netplan/*.yaml; do
    [ -e "$f" ] || continue
    echo "--- $f"
    awk '
      function indent(s) { match(s, /^[ \t]*/); return RLENGTH }
      /^[ \t]*#/ { next }
      {
        line = $0
        if (ap) {
          if (line ~ /^[ \t]*$/) { print; next }
          ind = indent(line)
          if (ind <= aind) ap = 0
          else {
            if (cind == 0) cind = ind
            if (ind == cind) { print substr(line, 1, ind) "\"<ssid-redacted>\":"; next }
          }
        }
        if (line ~ /^[ \t]*access-points:[ \t]*$/) { ap = 1; aind = indent(line); cind = 0; print line; next }
        if (line ~ /access-points:[ \t]*[^ \t]/) { print "<line redacted: inline access-points>"; next }
        low = tolower(line)
        if (low ~ /^[ \t]*(- )?[a-z0-9_-]*(password|passphrase|psk|identity|client-key|certificate)[a-z0-9_-]*:/) {
          sub(/:.*/, ": <redacted>", line); print line; next
        }
        if (low ~ /[{]/ && low ~ /(password|passphrase|psk|identity|client-key|certificate)/) { print "<line redacted>"; next }
        print line
      }' "$f"
  done
}

# One real scan, counts only. Restores the link state afterwards.
wifi_scan_probe() {
  if [ "$WIFI_SCAN" != 1 ]; then echo "not requested (pass --wifi-scan to run one)"; return 0; fi
  [ "$(id -u)" -eq 0 ] || { echo "skipped: needs root"; return 0; }
  local d i="" flags was_up out rc tries=0
  for d in /sys/class/net/*; do
    if [ -d "$d/wireless" ] || [ -d "$d/phy80211" ]; then i=${d##*/}; break; fi
  done
  [ -n "$i" ] || { echo "no wireless interface"; return 0; }
  have iw || { echo "iw is not installed: the plan's scan path has nothing to call"; return 0; }
  flags=$(cat "/sys/class/net/$i/flags" 2>/dev/null || echo 0x0)
  was_up=$(( flags & 1 ))
  ip link set "$i" up 2>&1
  while :; do
    tries=$((tries + 1))
    out=$(timeout 30 iw dev "$i" scan 2>&1); rc=$?
    [ "$rc" -eq 0 ] || [ "$tries" -ge 3 ] && break
    sleep 2
  done
  [ "$was_up" -eq 1 ] || ip link set "$i" down 2>&1
  echo "interface: $i (was up: $was_up)"
  echo "iw exit status: $rc after $tries attempt(s)"
  echo "BSS entries:        $(printf '%s\n' "$out" | grep -c '^BSS ')"
  echo "non-empty SSIDs:    $(printf '%s\n' "$out" | grep -cE '^[[:space:]]*SSID: .+')"
  echo "signal lines:       $(printf '%s\n' "$out" | grep -c 'signal:')"
  echo "example signal line: $(printf '%s\n' "$out" | grep -m1 'signal:' | sed 's/^[[:space:]]*//')"
  echo "first lines of output, SSIDs removed:"
  printf '%s\n' "$out" | grep -E '^(BSS |[[:space:]]+(freq|signal|SSID):)' | sed -E 's/(SSID:).*/\1 <redacted>/' | head -n 8
}

klog_grep() { grep -iE "$1" "$WORK/klog.txt" 2>/dev/null | head -n "${2:-30}"; }

ntp_probe() {
  local h ip kex
  printf '%-18s %-18s %s\n' NAME ADDRESS NTS-KE:4460
  for h in $NTP_NTS $NTP_PLAIN; do
    ip=$(getent ahostsv4 "$h" 2>/dev/null | awk 'NR == 1 { print $1 }')
    kex=n/a
    case " $NTP_NTS " in
      *" $h "*)
        if [ -z "$ip" ]; then kex=no-dns
        elif timeout 3 bash -c "exec 3<>/dev/tcp/$h/4460" 2>/dev/null; then kex=open
        else kex=BLOCKED; fi ;;
    esac
    printf '%-18s %-18s %s\n' "$h" "${ip:-NO-DNS}" "$kex"
  done
}

connectivity() {
  local u
  printf 'dns archive.ubuntu.com: '
  if getent hosts archive.ubuntu.com >/dev/null 2>&1; then echo ok; else echo FAIL; fi
  for u in https://archive.ubuntu.com/ubuntu/dists/ https://dl.flathub.org/repo/flathub.flatpakrepo; do
    printf '%s -> ' "$u"
    if curl -fsI --max-time 8 -o /dev/null "$u" 2>/dev/null; then echo ok; else echo "FAIL (curl exit $?)"; fi
  done
}

export -f have rd redact dmi_info cpu_info power_info boot_info secure_boot_state tool_flavors tool_inventory \
  pkg_status_table apt_index_info candidates_table sim_install nvidia_signed_table gpu_blocks gpu_sysfs \
  drm_connectors net_ifaces default_route_devs netplan_redacted wifi_scan_probe klog_grep ntp_probe connectivity

# ---------------------------------------------------------------------------
# Probe
# ---------------------------------------------------------------------------
HOST=$(hostname 2>/dev/null || echo localhost)
# The journalctl fallback prefixes every line with the hostname; drop it.
strip_host() { sed "s/^\\([A-Za-z]* [0-9 ]* [0-9:]*\\) $HOST /\\1 /"; }
{ dmesg 2>/dev/null || journalctl -k -b -q --no-pager 2>/dev/null; } | strip_host >"$WORK/klog.txt"
{ dmesg --level=err,warn 2>/dev/null || journalctl -k -b -p warning -q --no-pager 2>/dev/null; } | strip_host >"$WORK/klog_warn.txt"

sec "Identity, firmware and boot"
show -k os "grep -E '^(PRETTY_NAME|VERSION_ID|VERSION_CODENAME|ID|ID_LIKE)=' /etc/os-release"
show "[ -r /var/log/installer/media-info ] && head -n1 /var/log/installer/media-info || echo '(not present)'"
show 'uname -srvm'
show 'dpkg --print-architecture'
show -k virt 'systemd-detect-virt || true'
show -k dmi dmi_info
show -k cpu cpu_info
show 'grep -E "^(MemTotal|SwapTotal):" /proc/meminfo'
show -k power power_info
show -k boot boot_info
show -k sb secure_boot_state
show 'efibootmgr'

sec "Base system: Server or Desktop, tool flavours, systemd"
show -k pkgs pkg_status_table
show -k forbidden_installed "dpkg-query -W -f='\${Package}\n' | grep -E \"\$FORBIDDEN_RE\""
show -k flavors tool_flavors
show -k tools tool_inventory
show -k systemd "systemctl --version | head -n2; echo \"default target: \$(systemctl get-default)\"; echo \"state: \$(systemctl is-system-running)\""
show 'systemctl --failed --no-legend --no-pager'
show -m 80 'systemctl list-unit-files --state=enabled --no-legend --no-pager'
show 'apt-mark showmanual | sort | tr "\n" " " | fold -s -w 100'

sec "Apt: components, index age, package names, simulations"
show -k sources "cat /etc/apt/sources.list.d/*.sources /etc/apt/sources.list 2>/dev/null | grep -vE '^[[:space:]]*(#|\$)'"
show "apt-config dump | grep -E '^APT::Install-(Recommends|Suggests)'"
show -k apt_index apt_index_info
show -t 120 -m 200 -k cands candidates_table
show -t 120 -k sim_gnome 'sim_install gnome 0 $PKGS_GNOME'
show -t 120 -k sim_gnome_norec 'sim_install gnome_norec 1 $PKGS_GNOME'
show -t 180 -k sim_all 'sim_install all 0 $SIM_ALL_PKGS'
show -t 60 -k snapd_purge "apt-get -s purge snapd 2>&1 | grep -E '^(Remv|E:|W:)' || echo '(nothing would be removed)'"
show -t 30 "apt-cache rdepends --installed snapd 2>&1 | head -n 40"
show -t 30 -m 120 "apt-cache depends ubuntu-server-minimal ubuntu-server ubuntu-standard ubuntu-minimal 2>&1 | grep -E '^[^ ]|Depends:'"
show -t 60 -k autoremove "apt-get -s autoremove 2>&1 | grep -E '^(Remv|E:)' || echo '(nothing to autoremove)'"

sec "GPU and display"
show -k lspci 'lspci -nn'
show -k gpu_blocks gpu_blocks
show -k gpu_sysfs gpu_sysfs
show -k drm drm_connectors
show "lsmod | grep -E '^(i915|xe|nouveau|nvidia|nvidia_drm|nvidia_modeset|amdgpu|drm_kms_helper|thunderbolt)'"
show -t 120 -k udrivers 'ubuntu-drivers devices'
show -t 60 -m 80 -k nvsigned nvidia_signed_table
show 'nvidia-smi -L'
show 'cat /sys/module/nvidia_drm/parameters/modeset /proc/driver/nvidia/version'
show "grep -rHv '^#' /etc/modprobe.d | grep -v ':\$'"

sec "Networking: interfaces, Wi-Fi, Bluetooth, netplan"
show -k ifaces net_ifaces
show -k default_route default_route_devs
show 'networkctl list --no-pager'
show -k iwdev 'iw dev'
show -m 40 "iw list | grep -E '^Wiphy|^[[:space:]]+Band [0-9]:|Capabilities:'"
show -k rfkill 'rfkill list'
show -k bt "ls /sys/class/bluetooth 2>/dev/null; lsusb | grep -i bluetooth"
show -m 40 -k klog_wifi 'klog_grep "iwlwifi|rtw8|rtl8|ath1|ath9|mt76|mt79|brcm|cfg80211|wlan" 40'
show -m 30 -k klog_bt 'klog_grep "bluetooth|btusb|btintel|hci0" 30'
show -k netplan netplan_redacted
show -t 150 -k wifiscan wifi_scan_probe

sec "Audio, input, USB, storage"
show 'cat /proc/asound/cards'
show -m 30 'klog_grep "sof-audio|snd_sof|snd_hda|snd_soc|snd_intel|audio" 30'
show "grep -E '^N: Name=' /proc/bus/input/devices"
show 'lsusb'
show 'lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,MOUNTPOINTS'
show 'df -hT / /boot /boot/efi'
show 'swapon --show'

sec "Snap and Server leftovers"
show 'snap --version'
show -k snaplist 'snap list'
show 'ls -la /snap /var/snap /var/lib/snapd'
show 'cloud-init status'
show 'ls /etc/cloud'
show 'ls /etc/update-motd.d'
show 'cat /etc/default/motd-news'
show 'systemctl is-active unattended-upgrades apt-daily.timer apt-daily-upgrade.timer motd-news.timer'
show -m 40 'pro status'

sec "Firewall and SSH"
show -r -k ufw 'ufw status verbose'
show 'systemctl is-enabled ufw'
show 'ls /etc/ufw/applications.d'
show -r -k sshd "sshd -T | grep -iE '^(port|listenaddress|addressfamily|passwordauthentication|permitrootlogin) '"
show 'systemctl is-active ssh ssh.socket'
show 'systemctl is-enabled ssh ssh.socket'
show 'ss -tuln'
show 'iptables --version'
show 'update-alternatives --display iptables'
show 'nft --version'

sec "DNS and time sync"
show -k resolv 'ls -l /etc/resolv.conf; readlink -f /etc/resolv.conf'
show -k resolved_active 'systemctl is-active systemd-resolved'
show -m 60 'resolvectl status --no-pager'
show "grep -rHvE '^[[:space:]]*(#|\$)' /etc/systemd/resolved.conf /etc/systemd/resolved.conf.d"
show -k chrony_ver 'chronyd --version'
show 'systemctl is-active chrony systemd-timesyncd'
show 'chronyc -n sources'
show 'chronyc tracking'
show "ls -l /etc/chrony/sources.d; grep -vE '^[[:space:]]*(#|\$)' /etc/chrony/chrony.conf"
show -r 'debconf-show chrony'
show "dpkg -L chrony | grep -iE 'dispatcher|sources.d'"
show -k timedatectl 'timedatectl'
show -t 60 -k ntp ntp_probe

sec "Locale, keyboard, time zone"
show 'localectl status'
show 'cat /etc/default/keyboard /etc/default/locale'
show 'locale -a | tr "\n" " "'
show "grep '^pt_BR' /usr/share/i18n/SUPPORTED"
show -m 60 'check-language-support -l pt_BR'

sec "Connectivity"
show -t 40 -k conn connectivity

sec "Kernel log highlights"
show -m 100 -k klog_warn "cat \"\$WORK/klog_warn.txt\""
show -m 40 -k fwerr 'klog_grep "firmware.*(fail|error|missing|not found|unable|-2$)|direct firmware load" 40'

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
pci_gpus=$(cap lspci | grep -E '\[(0300|0302|0380)\]' | sed -E 's/^[^ ]+ //' | awk '{ printf "%s%s", (NR > 1 ? " ; " : ""), $0 }')
nvidia_yes=no; cap lspci | grep -E '\[(0300|0302)\]' | grep -q '\[10de:' && nvidia_yes=yes
ram=$(awk '/^MemTotal:/ { printf "%.1f GiB", $2 / 1048576 }' /proc/meminfo)
cpu_model=$(awk -F': ' '/^model name/ { print $2; exit }' /proc/cpuinfo)
os_pretty=$( . /etc/os-release 2>/dev/null; printf '%s' "${PRETTY_NAME:-unknown}" )
components=$(cap sources | awk '/^Components:/ { for (i = 2; i <= NF; i++) print $i }' | sort -u | tr '\n' ' ')
ntskeys=$(cap ntp | awk '$3 == "open"' | wc -l)
ntsblocked=$(cap ntp | awk '$3 == "BLOCKED"' | wc -l)
missing_tools=""
for t in iw wpa_supplicant wpa_cli curl mokutil ubuntu-drivers lspci add-apt-repository rfkill; do
  cap tools | awk -v t="$t" '$1 == t && $2 == "MISSING" { f = 1 } END { exit !f }' && missing_tools="$missing_tools $t"
done
sim_line() { [ -r "$WORK/sim_$1.txt" ] && printf 'exit=%s, installs %s, forbidden: %s' "$(sed -n 's/^rc=//p' "$WORK/sim_$1.txt")" "$(sed -n 's/^count=//p' "$WORK/sim_$1.txt")" "$(sed -n 's/^forbidden=//p' "$WORK/sim_$1.txt")" || printf 'not run'; }

fact "OS" "$os_pretty"
fact "Kernel / arch" "$(uname -r) / $(uname -m)"
fact "Machine" "$(rd /sys/class/dmi/id/sys_vendor) $(rd /sys/class/dmi/id/product_name) (SKU $(rd /sys/class/dmi/id/product_sku))"
fact "BIOS" "$(rd /sys/class/dmi/id/bios_version), $(rd /sys/class/dmi/id/bios_date)"
fact "CPU" "${cpu_model:-unknown}"
fact "RAM" "${ram:-unknown}"
fact "Virtualization" "$(cap virt | head -n1 | grep . || echo unknown)"
fact "Boot mode" "$(cap boot | sed -n 's/^boot mode: //p')"
fact "Secure Boot" "$(cap sb | head -n1)"
fact "GPUs (lspci)" "${pci_gpus:-none found}"
fact "NVIDIA GPU by the plan's rule" "$nvidia_yes"
fact "GPU drivers bound" "$(cap gpu_sysfs | awk '{ printf "%s%s %s", (NR > 1 ? " ; " : ""), $2, $3 }')"
fact "Wi-Fi interface" "$(cap ifaces | awk '$2 == "wifi" { printf "%s %s pci=%s state=%s ", $1, "driver=" $3, $4, $5 }')"
fact "Wired interface(s)" "$(cap ifaces | awk '$2 == "wired" { printf "%s %s carrier=%s ", $1, "driver=" $3, $6 }')"
fact "Default route via" "$(cap default_route | tr '\n' ' ')"
fact "Bluetooth controller" "$([ -n "$(cap bt)" ] && echo present || echo 'none seen')"
fact "Internet check (plan's method)" "$(cap conn | tr '\n' ' ')"
fact "Server metapackage" "ubuntu-server-minimal=$(pst ubuntu-server-minimal) ubuntu-server=$(pst ubuntu-server)"
fact "Desktop packages installed" "ubuntu-desktop=$(pst ubuntu-desktop) gnome-shell=$(pst gnome-shell) gdm3=$(pst gdm3)"
fact "Forbidden packages installed" "$(cap forbidden_installed | tr '\n' ' ' | sed 's/ *$//')"
fact "snapd / snaps installed" "snapd=$(pst snapd) snaps=$(cap snaplist | awk 'NR > 1' | grep -c .)"
fact "apt-get -s purge snapd removes" "$(cap snapd_purge | awk '$1 == "Remv" { printf "%s ", $2 }' | grep . || echo '(nothing)')"
fact "cloud-init / landscape-common" "cloud-init=$(pst cloud-init) landscape-common=$(pst landscape-common)"
fact "openssh-server / sshd ports" "openssh-server=$(pst openssh-server) ports=$(cap sshd | awk '$1 == "port" { printf "%s ", $2 }')"
fact "ufw" "installed=$(pst ufw) status=$(cap ufw | head -n1)"
fact "DNS" "$(cap resolv | tail -n1) resolved=$(cap resolved_active | head -n1)"
fact "Time sync" "chrony=$(pst chrony) timesyncd=$(pst systemd-timesyncd) $(cap chrony_ver | grep -oE '[+-]NTS' | head -n1)"
fact "ntp.br NTS-KE reachable (of 8)" "$ntskeys open, $ntsblocked blocked"
fact "Network stack" "network-manager=$(pst network-manager) netplan.io=$(pst netplan.io) wpasupplicant=$(pst wpasupplicant) iw=$(pst iw)"
fact "Apt components enabled" "${components:-unknown}"
fact "Apt index" "$(cap apt_index | tr '\n' ' ')"
fact "Plan packages with no candidate" "$(cap cands | awk '$3 == "NO" { printf "%s ", $1 }')"
fact "Simulated install: GNOME set" "$(sim_line gnome)"
fact "Simulated install: GNOME, no recs" "$(sim_line gnome_norec)"
fact "Simulated install: all lists" "$(sim_line all)"
fact "Firmware load problems (kernel)" "$(cap fwerr | grep -c .) line(s)"
fact "Kernel log readable" "$([ -s "$WORK/klog.txt" ] && echo yes || echo 'no (run as root)')"
fact "Coreutils / sudo" "$(cap flavors | awk '$1 == "ls" { print ($0 ~ /uutils/ ? "uutils" : "GNU") }') / $(cap flavors | awk '$1 == "sudo" { print ($0 ~ /sudo-rs/ ? "sudo-rs" : "sudo") }')"
fact "Missing tools the plan calls" "${missing_tools:-none}"

# ---------------------------------------------------------------------------
# Assemble and write the report
# ---------------------------------------------------------------------------
REPORT_NAME="$(basename "${SELF:-probe-machine.sh}" .sh).report.md"
if [ -z "$OUT" ]; then
  dir=$(dirname "${SELF:-.}")
  OUT=$dir/$REPORT_NAME
fi
if ! { : >>"$OUT"; } 2>/dev/null; then
  fallback=${HOME:-.}
  [ -z "${SUDO_USER:-}" ] || fallback=$(getent passwd "$SUDO_USER" | cut -d: -f6)
  echo "Cannot write next to the script; writing to $fallback instead." >&2
  OUT=$fallback/$REPORT_NAME
fi

{
  echo "# Machine probe report"
  echo
  echo "- Generated: $(date '+%Y-%m-%d %H:%M:%S %z') by probe-machine.sh v$VERSION"
  echo "- Run as: $([ "$(id -u)" -eq 0 ] && echo root || echo 'a regular user (root-only checks skipped)')"
  echo "- Read-only: nothing on this machine was changed except writing this file."
  echo "- Not collected: serial numbers, UUIDs, hostname, user names, Wi-Fi names or passwords."
  echo "  MAC addresses are cut to their vendor prefix. LAN IP addresses can still appear under"
  echo "  DNS and NTP; read the file before sharing it."
  if [ "${#NEEDS_ROOT[@]}" -gt 0 ]; then
    echo "- Skipped, needs root: $(printf '%s; ' "${NEEDS_ROOT[@]}")"
  fi
  if [ "${#NOT_INSTALLED[@]}" -gt 0 ]; then
    echo "- Command not installed: $(printf '%s ' "${NOT_INSTALLED[@]}" | tr ' ' '\n' | sort -u | tr '\n' ' ')"
  fi
  echo
  echo "## Summary"
  echo
  echo '```'
  cat "$FACTS"
  echo '```'
  cat "$BODY"
} >"$OUT"

if [ -n "${SUDO_UID:-}" ] && [ -n "${SUDO_GID:-}" ]; then
  chown "$SUDO_UID:$SUDO_GID" "$OUT" 2>/dev/null || true
fi

echo >&2
echo "Report written: $OUT ($(wc -l <"$OUT") lines)" >&2
echo "Copy that file back into the project's probe/ directory." >&2
