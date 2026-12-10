# Tests for phases/06-nvidia.sh.

source "$ROOT/lib/common.sh"
source "$ROOT/lib/apt.sh"
source "$ROOT/lib/packages.sh"
source "$ROOT/lib/hw.sh"
source "$ROOT/phases/06-nvidia.sh"

# Makes have_cmd report no binary named $1 whatever the host has installed.
hide_command() {
  HIDDEN_CMD=$1
  have_cmd() {
    [ "$1" != "$HIDDEN_CMD" ] && command -v "$1" >/dev/null 2>&1
  }
}

stub_nvidia_gpu() {
  stub lspci "cat <<'OUT'
00:02.0 VGA compatible controller [0300]: Intel Corporation Iris Xe [8086:9a49] (rev 01)
01:00.0 3D controller [0302]: NVIDIA Corporation GA107M [GeForce RTX 3050] [10de:25a2] (rev a1)
OUT"
}

# stub_ubuntu_drivers LINE...: `ubuntu-drivers devices` prints the lines.
stub_ubuntu_drivers() {
  local out
  printf -v out '%s\n' "$@"
  stub ubuntu-drivers "cat <<'OUT'
$out
OUT"
}

stub_recommended_580() {
  stub_ubuntu_drivers \
    '== /sys/devices/pci0000:00/0000:00:01.1/0000:01:00.0 ==' \
    'modalias : pci:v000010DEd000025A2sv00001028sd00000B0Bbc03sc02i00' \
    'vendor   : NVIDIA Corporation' \
    'driver   : nvidia-driver-580-open - distro non-free recommended' \
    'driver   : nvidia-driver-580 - distro non-free' \
    'driver   : nvidia-driver-580-server - distro non-free' \
    'driver   : xserver-xorg-video-nouveau - distro free builtin'
}

# stub_apt_candidates PKG...: apt-cache policy gives these packages a candidate, others none.
stub_apt_candidates() {
  local list
  printf -v list '%s|' "$@"
  stub apt-cache "case \$2 in
  ${list}__none__) echo '  Candidate: 1.0' ;;
  *) echo '  Candidate: (none)' ;;
esac"
}

stub_mokutil() {
  stub mokutil "printf '%s\n' $(printf '%q ' "$@")"
}

# nvidia_stubs: everything phase_nvidia calls; kernel 7.0.0-14 installed, running 7.0.0-12.
nvidia_stubs() {
  stub apt-get
  stub update-initramfs
  stub uname 'echo 7.0.0-12-generic'
  stub_pkgs_installed linux-image-7.0.0-12-generic linux-image-7.0.0-14-generic linux-image-generic
  stub_nvidia_gpu
  stub_recommended_580
}

test_phase_skips_without_nvidia_gpu() {
  nvidia_stubs
  stub lspci "echo '00:02.0 VGA compatible controller [0300]: Intel Corporation Iris Xe [8086:9a49]'"
  phase_nvidia
  assert_not_contains "$(calls)" "ubuntu-drivers" "no driver query"
  assert_not_contains "$(calls)" "apt-get" "nothing installed"
}

test_pick_driver_reads_recommended_and_ignores_server_builds() {
  stub_recommended_580
  assert_eq nvidia-driver-580-open "$(nvidia_pick_driver)" "recommended open driver"
  stub_ubuntu_drivers 'driver   : nvidia-driver-580-server - distro non-free recommended'
  assert_eq "" "$(nvidia_pick_driver)" "server build"
  stub_ubuntu_drivers 'driver   : nvidia-driver-580-server-open - distro non-free recommended'
  assert_eq "" "$(nvidia_pick_driver)" "server-open build"
  stub_ubuntu_drivers 'driver   : nvidia-driver-580 - distro non-free'
  assert_eq "" "$(nvidia_pick_driver)" "no recommended marker"
  stub ubuntu-drivers 'exit 1'
  assert_eq "" "$(nvidia_pick_driver)" "failing ubuntu-drivers"
  hide_command ubuntu-drivers
  assert_eq "" "$(nvidia_pick_driver)" "missing ubuntu-drivers"
}

test_target_kernel_uses_newest_installed_not_running_kernel() {
  nvidia_stubs
  assert_eq 7.0.0-14-generic "$(nvidia_target_kernel)" "newest image with the running flavour"
  stub_pkgs_installed linux-image-7.0.0-9-generic linux-image-7.0.0-12-generic linux-image-generic
  assert_eq 7.0.0-12-generic "$(nvidia_target_kernel)" "version sort, meta package ignored"
  stub_pkgs_installed linux-image-generic
  assert_eq "" "$(nvidia_target_kernel)" "no versioned image"
}

test_installs_with_ubuntu_drivers_when_signed_modules_exist() {
  nvidia_stubs
  stub_apt_candidates linux-modules-nvidia-580-open-7.0.0-14-generic
  phase_nvidia
  assert_contains "$(calls)" "ubuntu-drivers install" "ubuntu-drivers install"
  assert_not_contains "$(calls)" "--gpgpu" "no gpgpu"
  assert_contains "$(calls)" "apt-get install -y switcheroo-control" "switcheroo-control"
  assert_eq "options nvidia-drm modeset=1" "$(cat "$SETUP_ROOT/etc/modprobe.d/nvidia-drm-modeset.conf")" "modprobe file"
  assert_eq 1 "$(calls | grep -c '^update-initramfs -u')" "initramfs rebuilt once"
  assert_not_contains "$(calls)" "mokutil" "no secure boot query"
}

test_dkms_allowed_only_when_mokutil_reports_disabled() {
  stub_mokutil 'SecureBoot disabled'
  nvidia_dkms_allowed
  stub_mokutil 'SecureBoot enabled'
  assert_status 1 "enabled" -- nvidia_dkms_allowed
  stub_mokutil 'SecureBoot enabled' 'SecureBoot validation is disabled'
  assert_status 1 "enabled with validation off" -- nvidia_dkms_allowed
  stub mokutil 'exit 1'
  assert_status 1 "unreadable" -- nvidia_dkms_allowed
  stub_mokutil 'SecureBoot disabled'
  hide_command mokutil
  assert_status 1 "missing mokutil" -- nvidia_dkms_allowed
}

test_skips_without_prompting_when_no_signed_modules_and_secure_boot_enabled() {
  nvidia_stubs
  stub_apt_candidates nvidia-dkms-580-open
  stub_mokutil 'SecureBoot enabled'
  local rest=
  { phase_nvidia; IFS= read -r rest; } <<<y
  assert_eq y "$rest" "stdin unread"
  assert_not_contains "$(calls)" "ubuntu-drivers install" "no install"
  assert_not_contains "$(calls)" "nvidia-dkms" "no dkms"
  assert_not_contains "$(calls)" "apt-get" "nothing installed"
  assert_contains "${SUMMARY_NOTES[*]}" "nouveau" "summary says nouveau stays"
  assert_contains "${SUMMARY_NOTES[*]}" "Secure Boot" "summary gives the reason"
  assert_contains "${SUMMARY_NOTES[*]}" "sudo ./setup.sh" "summary says how to retry"
}

test_skips_when_secure_boot_state_is_unreadable() {
  nvidia_stubs
  stub_apt_candidates nvidia-dkms-580-open
  stub_mokutil 'SecureBoot disabled'
  hide_command mokutil
  local rest=
  { phase_nvidia; IFS= read -r rest; } <<<y
  assert_eq y "$rest" "stdin unread"
  assert_not_contains "$(calls)" "ubuntu-drivers install" "no install"
  assert_not_contains "$(calls)" "nvidia-dkms" "no dkms"
  assert_contains "${SUMMARY_NOTES[*]}" "nouveau" "summary says nouveau stays"
  assert_contains "${SUMMARY_NOTES[*]}" "Secure Boot" "summary gives the reason"
}

test_dkms_fallback_after_confirmation_when_secure_boot_disabled() {
  nvidia_stubs
  stub_apt_candidates nvidia-dkms-580-open
  stub_mokutil 'SecureBoot disabled'
  phase_nvidia <<<y 2>/dev/null
  assert_contains "$(calls)" "apt-get install -y nvidia-driver-580-open nvidia-dkms-580-open linux-headers-generic" "dkms install"
  assert_not_contains "$(calls)" "ubuntu-drivers install" "no ubuntu-drivers install"
  assert_eq "options nvidia-drm modeset=1" "$(cat "$SETUP_ROOT/etc/modprobe.d/nvidia-drm-modeset.conf")" "modprobe file"
  assert_eq 1 "$(calls | grep -c '^update-initramfs -u')" "initramfs rebuilt once"
}

test_dkms_fallback_declined_skips_and_notes_summary() {
  nvidia_stubs
  stub_apt_candidates nvidia-dkms-580-open
  stub_mokutil 'SecureBoot disabled'
  phase_nvidia <<<n 2>/dev/null
  assert_not_contains "$(calls)" "nvidia-driver-580-open" "driver not installed"
  assert_not_contains "$(calls)" "update-initramfs" "no initramfs rebuild"
  assert_contains "${SUMMARY_NOTES[*]}" "nouveau" "summary says nouveau stays"
  assert_contains "${SUMMARY_NOTES[*]}" "sudo ./setup.sh" "summary says how to retry"
}

test_warns_when_dkms_package_ends_up_installed() {
  nvidia_stubs
  stub_pkgs_installed linux-image-7.0.0-14-generic nvidia-dkms-580-open
  stub_apt_candidates linux-modules-nvidia-580-open-7.0.0-14-generic
  local err
  err=$(phase_nvidia 2>&1 >/dev/null)
  assert_contains "$err" "nvidia-dkms-580-open" "warning names the package"
  assert_contains "$err" "warning:" "warned"
}

test_second_run_does_not_rebuild_initramfs() {
  nvidia_stubs
  stub_apt_candidates linux-modules-nvidia-580-open-7.0.0-14-generic
  phase_nvidia
  : >"$STUB_LOG"
  phase_nvidia
  assert_not_contains "$(calls)" "update-initramfs" "file unchanged"
}

test_dry_run_changes_nothing() {
  nvidia_stubs
  stub_apt_candidates linux-modules-nvidia-580-open-7.0.0-14-generic
  DRY_RUN=1
  phase_nvidia 2>/dev/null
  assert_not_contains "$(calls)" "ubuntu-drivers install" "no install"
  assert_not_contains "$(calls)" "apt-get" "no apt"
  assert_not_contains "$(calls)" "update-initramfs" "no initramfs"
  [ ! -e "$SETUP_ROOT/etc/modprobe.d/nvidia-drm-modeset.conf" ] || _fail "file written in dry-run"
}
