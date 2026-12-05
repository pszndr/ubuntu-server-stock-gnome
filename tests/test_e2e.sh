# End-to-end tests: the real setup.sh against a sandbox that looks like a fresh Server
# with an Intel + NVIDIA laptop. PATH holds only the stub dir, so nothing on the host leaks in.

# Basic tools the scripts and these tests use; everything else on PATH is a stub.
E2E_TOOLS=(awk cat chmod cksum cut dirname env find grep head id mkdir mv readlink rm sed sleep sort stat tail tr)

e2e_link_tools() {
  local tool src
  for tool in "${E2E_TOOLS[@]}"; do
    src=$(command -v "$tool") || { echo "missing host tool: $tool" >&2; return 1; }
    ln -s "$src" "$SB/bin/$tool"
  done
  PATH=$SB/bin
}

e2e_file() {
  local dest=$SETUP_ROOT$1
  mkdir -p "${dest%/*}"
  cat >"$dest"
}

e2e_files() {
  e2e_file /etc/os-release <<'EOF'
NAME="Ubuntu"
ID=ubuntu
VERSION_ID="26.04"
EOF
  e2e_file /etc/apt/sources.list.d/ubuntu.sources <<'EOF'
Types: deb
URIs: http://archive.ubuntu.com/ubuntu/
Suites: resolute resolute-updates
Components: main restricted universe multiverse
EOF
  e2e_file /proc/cpuinfo <<'EOF'
processor	: 0
vendor_id	: GenuineIntel
EOF
  e2e_file /etc/ufw/applications.d/openssh-server <<'EOF'
[OpenSSH]
title=Secure shell server, an rshd replacement
ports=22/tcp
EOF
  e2e_file /etc/chrony/sources.d/ubuntu-ntp-pools.sources <<'EOF'
pool 1.ntp.ubuntu.com iburst maxsources 1 nts prefer
EOF
  e2e_file /etc/default/locale <<'EOF'
LANG=C.UTF-8
EOF
  e2e_file /etc/default/keyboard <<'EOF'
XKBMODEL="pc105"
XKBLAYOUT="us"
EOF
}

# Mutating commands only record themselves; the reads print what a fresh Server prints.
e2e_stubs() {
  stub_pkgs_installed ubuntu-server ubuntu-server-minimal chrony systemd-resolved netplan.io \
    ubuntu-drivers-common openssh-server ufw linux-image-7.0.0-41-generic linux-image-7.0.0-43-generic
  stub apt-get 'if [ "$1" = -s ]; then
  shift
  case $1 in
    purge) printf "%s\n" "Remv ubuntu-server-minimal [1.0]" "Purg ubuntu-server-minimal [1.0]" "Purg snapd [2.0]" ;;
    install)
      shift
      for arg; do
        case $arg in -*) ;; *) printf "Inst %s (1.0 Ubuntu:26.04 [amd64])\n" "$arg" ;; esac
      done ;;
  esac
fi
exit 0'
  stub apt-cache 'case $1 in
  depends) printf "%s\n" "ubuntu-server-minimal" "  Depends: chrony" "  Depends: snapd" "  PreDepends: netplan.io" "  Depends: systemd-resolved" "  Depends: ubuntu-drivers-common" ;;
  policy) printf "%s\n" "$2:" "  Installed: (none)" "  Candidate: 1.0" ;;
esac'
  stub lspci "cat <<'OUT'
00:02.0 VGA compatible controller [0300]: Intel Corporation Alder Lake-P GT2 [UHD Graphics] [8086:a7a8] (rev 04)
01:00.0 3D controller [0302]: NVIDIA Corporation GA107BM [GeForce RTX 3050 6GB Laptop GPU] [10de:25ec] (rev a1)
OUT"
  stub ubuntu-drivers 'if [ "$1" = devices ]; then
  printf "%s\n" "== /sys/devices/pci0000:00/0000:00:01.0/0000:01:00.0 ==" \
    "vendor   : NVIDIA Corporation" \
    "driver   : nvidia-driver-595-open - distro non-free recommended" \
    "driver   : nvidia-driver-580-open - distro non-free" \
    "driver   : xserver-xorg-video-nouveau - distro free builtin"
fi'
  stub uname 'echo 7.0.0-43-generic'
  stub mokutil 'echo "SecureBoot disabled"'
  stub sshd 'echo "port 22"'
  stub ufw 'if [ "$1" = status ]; then echo "Status: inactive"; fi'
  stub systemctl '[ "$1" != is-active ] || exit 3'
  stub getent
  stub curl
  stub timedatectl 'echo UTC'
  stub check-language-support 'echo "language-pack-gnome-pt hunspell-pt-br"'
  stub fc-match 'echo "Arial.ttf: \"Arial\" \"Regular\""'
  stub gst-inspect-1.0
  stub flatpak 'case $1 in
  info) exit 1 ;;
  list) printf "org.freedesktop.Platform\t24.08\n" ;;
esac'
  stub resolvectl
  stub netplan
  stub apt-mark
  stub update-initramfs
  stub update-locale
  stub locale-gen
  stub udevadm
  stub debconf-set-selections 'cat >/dev/null'
  # The real reconfigure drops the Ubuntu pools file once the debconf answer is false.
  stub dpkg-reconfigure '[ "$3" != chrony ] || rm -f "$SETUP_ROOT/etc/chrony/sources.d/ubuntu-ntp-pools.sources"'
}

e2e_setup() {
  unset SSH_CONNECTION
  e2e_link_tools
  e2e_files
  e2e_stubs
}

# e2e_run ARGS...: runs setup.sh with `n` on stdin; sets E2E_RC and E2E_OUT.
e2e_run() {
  E2E_RC=0
  E2E_OUT=$("$BASH" "$ROOT/setup.sh" "$@" 2>&1 <<<n) || E2E_RC=$?
}

e2e_root_files() {
  find "$SETUP_ROOT" -type f | sort
}

# Path, checksum, mtime to the nanosecond and mode of every file under $SETUP_ROOT.
e2e_snapshot() {
  local f
  while IFS= read -r f; do
    printf '%s %s %s\n' "$(cksum <"$f")" "$(stat -c '%y %a' "$f")" "$f"
  done < <(e2e_root_files)
}

# Prints the recorded calls that are not plain reads.
e2e_mutating_calls() {
  calls | grep -v -E '^(dpkg-query|apt-cache|apt-get -s|getent|curl|lspci|uname|mokutil|sshd -T|ufw status|systemctl is-active|ubuntu-drivers devices|timedatectl show|check-language-support|fc-match|gst-inspect-1\.0|flatpak (info|list))( |$)' || true
}

test_dry_run_exits_zero_and_executes_no_mutating_command() {
  e2e_setup
  local before forbidden
  before=$(e2e_root_files)
  e2e_run --dry-run
  assert_eq 0 "$E2E_RC" "dry run exits 0: $E2E_OUT"
  forbidden='^(apt-get (install|purge|full-upgrade)|netplan apply|ufw (allow|default|enable)|flatpak (install|remote-add)|ubuntu-drivers install|snap remove|systemctl (enable|disable|set-default|restart|reboot)|dpkg-reconfigure|locale-gen)'
  assert_eq "" "$(calls | grep -E "$forbidden" || true)" "no forbidden command ran"
  assert_eq "" "$(e2e_mutating_calls)" "only read-only commands ran"
  assert_eq "$before" "$(e2e_root_files)" "no file was created under the root"
  assert_contains "$(calls)" "ufw status" "the read-only firewall check still ran"
}

test_dry_run_log_names_every_phase() {
  e2e_setup
  e2e_run --dry-run
  assert_eq 0 "$E2E_RC" "dry run exits 0: $E2E_OUT"
  local log phase
  log=$(cat "$SETUP_LOG")
  for phase in preflight upgrade snaps cleanup hardware nvidia ptbr networking gnome flatpak switch; do
    assert_contains "$log" "== Phase: $phase ==" "log names phase $phase"
  done
}

test_real_run_twice_leaves_written_files_untouched() {
  e2e_setup
  local first second
  e2e_run
  assert_eq 0 "$E2E_RC" "first run exits 0: $E2E_OUT"
  first=$(e2e_snapshot)
  for f in /etc/systemd/resolved.conf.d/10-cloudflare.conf /etc/netplan/99-networkmanager.yaml \
    /etc/chrony/sources.d/ntp-br.sources /etc/modprobe.d/nvidia-drm-modeset.conf \
    /etc/apt/preferences.d/snapd-never.pref /etc/default/motd-news; do
    [ -f "$SETUP_ROOT$f" ] || _fail "the first run did not write $f"
  done
  e2e_run
  assert_eq 0 "$E2E_RC" "second run exits 0: $E2E_OUT"
  second=$(e2e_snapshot)
  assert_eq "$first" "$second" "second run left every file as it was"
}

test_no_package_list_entry_is_forbidden_and_script_never_calls_autoremove_or_ufw_reset() {
  e2e_setup
  source "$ROOT/lib/packages.sh"
  local pkg arg
  while IFS= read -r pkg; do
    [[ ! $pkg =~ $FORBIDDEN_PKG_REGEX ]] || _fail "forbidden package in a list: $pkg"
  done < <(all_packages)
  e2e_run
  assert_eq 0 "$E2E_RC" "real run exits 0: $E2E_OUT"
  assert_not_contains "$(calls)" autoremove "never autoremove"
  assert_not_contains "$(calls)" "ufw reset" "never ufw reset"
  for arg in $(calls | grep -E '^apt-get (install|purge) '); do
    [[ ! $arg =~ $FORBIDDEN_PKG_REGEX ]] || _fail "a forbidden package reached apt-get: $arg"
  done
}

test_summary_notes_are_printed_once() {
  e2e_setup
  stub_pkgs_installed ubuntu-server chrony systemd-resolved netplan.io ubuntu-drivers-common ufw \
    linux-image-7.0.0-43-generic
  e2e_run
  assert_eq 0 "$E2E_RC" "real run exits 0: $E2E_OUT"
  assert_eq 1 "$(printf '%s\n' "$E2E_OUT" | grep -c '^  - ufw allows SSH but openssh-server is not installed')" \
    "the summary note appears once"
}
