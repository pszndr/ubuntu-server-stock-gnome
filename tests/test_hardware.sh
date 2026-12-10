# Tests for lib/hw.sh and phases/05-hardware.sh.

source "$ROOT/lib/common.sh"
source "$ROOT/lib/apt.sh"
source "$ROOT/lib/packages.sh"
source "$ROOT/lib/hw.sh"
source "$ROOT/phases/05-hardware.sh"

# Makes have_cmd report no binary named $1 whatever the host has installed.
hide_command() {
  HIDDEN_CMD=$1
  have_cmd() {
    [ "$1" != "$HIDDEN_CMD" ] && command -v "$1" >/dev/null 2>&1
  }
}

# cpuinfo VENDOR_ID: a one-CPU /proc/cpuinfo fixture.
cpuinfo() {
  mkdir -p "$SETUP_ROOT/proc"
  printf 'processor\t: 0\nvendor_id\t: %s\nmodel name\t: Test CPU\n' "$1" >"$SETUP_ROOT/proc/cpuinfo"
}

# stub_lspci LINE...: lspci -nn prints the lines.
stub_lspci() {
  local out
  printf -v out '%s\n' "$@"
  stub lspci "cat <<'OUT'
$out
OUT"
}

# phase_stubs: everything phase_hardware calls, all succeeding, nothing installed.
phase_stubs() {
  stub apt-get
  stub gst-inspect-1.0
  stub_pkgs_installed
  cpuinfo GenuineIntel
  stub_lspci '00:02.0 VGA compatible controller [0300]: Intel Corporation Iris Xe [8086:9a49] (rev 01)'
}

test_cpu_vendor_from_cpuinfo() {
  cpuinfo GenuineIntel
  assert_eq intel "$(hw_cpu_vendor)" "intel"
  cpuinfo AuthenticAMD
  assert_eq amd "$(hw_cpu_vendor)" "amd"
  cpuinfo HygonGenuine
  assert_eq other "$(hw_cpu_vendor)" "other"
  rm "$SETUP_ROOT/proc/cpuinfo"
  assert_eq other "$(hw_cpu_vendor)" "missing file"
}

test_gpu_vendors_detects_intel_and_nvidia_vga_and_3d_controllers() {
  stub_lspci \
    '00:02.0 VGA compatible controller [0300]: Intel Corporation Iris Xe [8086:9a49] (rev 01)' \
    '01:00.0 3D controller [0302]: NVIDIA Corporation GA107M [GeForce RTX 3050] [10de:25a2] (rev a1)'
  assert_eq "intel nvidia" "$(hw_gpu_vendors)" "intel and nvidia"
}

test_gpu_vendors_lists_amd_last_in_stable_order() {
  stub_lspci \
    '05:00.0 VGA compatible controller [0300]: Advanced Micro Devices, Inc. [AMD/ATI] Phoenix1 [1002:15bf] (rev c4)' \
    '01:00.0 VGA compatible controller [0300]: NVIDIA Corporation GA107M [10de:25a2] (rev a1)' \
    '00:02.0 VGA compatible controller [0300]: Intel Corporation Iris Xe [8086:9a49] (rev 01)' \
    '00:02.1 VGA compatible controller [0300]: Intel Corporation Iris Xe [8086:9a49] (rev 01)'
  assert_eq "intel nvidia amd" "$(hw_gpu_vendors)" "order and de-duplication"
}

test_gpu_vendors_ignores_nvidia_audio_device() {
  stub_lspci '01:00.1 Audio device [0403]: NVIDIA Corporation GA107 High Definition Audio Controller [10de:2291] (rev a1)'
  assert_eq "" "$(hw_gpu_vendors)" "no gpu"
}

test_gpu_vendors_matches_vendor_id_not_name_text() {
  stub_lspci \
    '00:02.0 VGA compatible controller [0300]: Intel Corporation 8086 Clone [1234:5678]' \
    '00:03.0 Network controller [0280]: Intel Corporation Wi-Fi [8086:2723]'
  assert_eq "" "$(hw_gpu_vendors)" "vendor only in id field of a gpu class"
}

test_gpu_vendors_empty_without_lspci() {
  stub_lspci '00:02.0 VGA compatible controller [0300]: Intel Corporation Iris Xe [8086:9a49]'
  hide_command lspci
  local out rc=0
  out=$(hw_gpu_vendors) || rc=$?
  assert_eq 0 "$rc" "status"
  assert_eq "" "$out" "output"
}

test_gpu_vendors_empty_when_lspci_fails() {
  stub lspci 'exit 1'
  local out rc=0
  out=$(hw_gpu_vendors) || rc=$?
  assert_eq 0 "$rc" "status"
  assert_eq "" "$out" "output"
}

test_phase_hardware_installs_intel_va_driver_only_with_intel_gpu() {
  phase_stubs
  phase_hardware >/dev/null 2>&1
  assert_contains "$(calls)" "intel-media-va-driver-non-free" "intel gpu"
  : >"$STUB_LOG"
  stub_lspci '01:00.0 3D controller [0302]: NVIDIA Corporation GA107M [10de:25a2] (rev a1)'
  phase_hardware >/dev/null 2>&1
  assert_not_contains "$(calls)" "intel-media-va-driver-non-free" "no intel gpu"
}

test_phase_hardware_picks_microcode_by_cpu_vendor() {
  phase_stubs
  phase_hardware >/dev/null 2>&1
  assert_contains "$(calls)" "intel-microcode" "intel"
  assert_not_contains "$(calls)" "amd64-microcode" "intel only"
  : >"$STUB_LOG"
  cpuinfo AuthenticAMD
  phase_hardware >/dev/null 2>&1
  assert_contains "$(calls)" "amd64-microcode" "amd"
  assert_not_contains "$(calls)" "intel-microcode" "amd only"
  : >"$STUB_LOG"
  cpuinfo HygonGenuine
  phase_hardware >/dev/null 2>&1
  assert_not_contains "$(calls)" "microcode" "other"
}

test_phase_hardware_installs_lists_then_fonts_then_verifies() {
  phase_stubs
  phase_hardware >/dev/null 2>&1
  local c hw fonts codecs verify
  c=$(calls)
  hw=$(printf '%s\n' "$c" | grep -n 'apt-get install .* pciutils' | head -n1 | cut -d: -f1)
  codecs=$(printf '%s\n' "$c" | grep -n 'apt-get install .* gstreamer1.0-libav' | head -n1 | cut -d: -f1)
  fonts=$(printf '%s\n' "$c" | grep -n 'ttf-mscorefonts-installer' | head -n1 | cut -d: -f1)
  verify=$(printf '%s\n' "$c" | grep -n '^gst-inspect-1.0' | head -n1 | cut -d: -f1)
  [ -n "$hw" ] && [ -n "$codecs" ] && [ -n "$fonts" ] && [ -n "$verify" ]
  [ "$hw" -lt "$codecs" ] && [ "$codecs" -lt "$fonts" ] && [ "$fonts" -lt "$verify" ]
}

test_phase_hardware_stops_on_other_apt_failure() {
  phase_stubs
  stub apt-get 'exit 100'
  local out
  out=$(bash -c '
    source "$ROOT/lib/common.sh"; source "$ROOT/lib/apt.sh"
    source "$ROOT/lib/packages.sh"; source "$ROOT/lib/hw.sh"
    source "$ROOT/phases/05-hardware.sh"
    set -e
    phase_hardware >/dev/null 2>&1
    echo reached' 2>&1) && rc=0 || rc=$?
  [ "$rc" -ne 0 ]
  assert_not_contains "$out" reached "phase aborted"
  assert_not_contains "$(calls)" ttf-mscorefonts-installer "fonts not reached"
}

test_mscorefonts_runs_interactively_and_never_preseeds_eula() {
  stub apt-get 'printf "FRONTEND=%s\n" "${DEBIAN_FRONTEND-unset}" >>"$STUB_LOG"'
  stub debconf-set-selections
  stub_pkgs_installed
  unset DEBIAN_FRONTEND
  local out
  out=$(hardware_install_mscorefonts 2>&1)
  assert_contains "$out" "licence" "heads-up"
  assert_contains "$(calls)" "apt-get install -y ttf-mscorefonts-installer" "installed"
  assert_contains "$(calls)" "FRONTEND=unset" "interactive frontend"
  assert_not_contains "$(calls)" "noninteractive" "not noninteractive"
  assert_not_contains "$(calls)" "debconf-set-selections" "no preseeding"
}

test_mscorefonts_heads_up_comes_before_install() {
  stub_pkgs_installed
  stub apt-get
  local out before
  out=$(hardware_install_mscorefonts 2>&1)
  before=${out%%"+ env"*}
  assert_contains "$before" "licence" "heads-up precedes the install command"
}

test_mscorefonts_failure_warns_and_continues() {
  phase_stubs
  stub apt-get 'case "$*" in *ttf-mscorefonts-installer*) exit 100 ;; esac'
  SUMMARY_NOTES=()
  phase_hardware >/dev/null 2>&1
  assert_eq "Microsoft fonts failed to download; re-run to retry" "${SUMMARY_NOTES[*]}" "summary note"
  assert_contains "$(calls)" "gst-inspect-1.0" "verification still ran"
}

test_mscorefonts_failure_purges_the_half_configured_package() {
  local rc=0
  stub apt-get 'exit 100'
  stub dpkg
  stub debconf-set-selections
  stub_pkgs_installed
  SUMMARY_NOTES=()
  hardware_install_mscorefonts >/dev/null 2>&1 || rc=$?
  assert_eq 0 "$rc" "status"
  assert_contains "$(calls)" "dpkg --purge --force-remove-reinstreq ttf-mscorefonts-installer" "purged"
  assert_eq "Microsoft fonts failed to download; re-run to retry" "${SUMMARY_NOTES[*]}" "summary note"
  assert_not_contains "$(calls)" "debconf-set-selections" "no preseeding"
}

test_mscorefonts_failed_purge_warns_and_still_returns_zero() {
  local out rc=0
  stub apt-get 'exit 100'
  stub dpkg 'exit 1'
  stub_pkgs_installed
  SUMMARY_NOTES=()
  hardware_install_mscorefonts >"$SB/out" 2>&1 || rc=$?
  out=$(cat "$SB/out")
  assert_eq 0 "$rc" "status"
  assert_contains "$out" "dpkg --purge" "failure is not hidden"
  assert_contains "$out" "warning: " "warned"
  assert_eq "Microsoft fonts failed to download; re-run to retry" "${SUMMARY_NOTES[*]}" "summary note"
}

test_mscorefonts_success_does_not_purge() {
  stub apt-get
  stub dpkg
  stub_pkgs_installed
  hardware_install_mscorefonts >/dev/null 2>&1
  assert_not_contains "$(calls)" "dpkg --purge" "nothing purged"
}

test_mscorefonts_dry_run_installs_nothing() {
  stub apt-get
  stub_pkgs_installed
  DRY_RUN=1
  hardware_install_mscorefonts >/dev/null 2>&1
  assert_not_contains "$(calls)" "apt-get" "no install"
}

test_codecs_verify_warns_but_does_not_fail_on_missing_element() {
  stub gst-inspect-1.0 'case "$1" in av1dec|vorbisdec) exit 1 ;; esac'
  local out rc=0
  out=$(codecs_verify 2>&1) || rc=$?
  assert_eq 0 "$rc" "status"
  assert_contains "$out" "warning: " "warned"
  assert_contains "$out" "av1dec" "av1"
  assert_contains "$out" "vorbisdec" "vorbis"
  assert_not_contains "$out" "flacdec" "present element is silent"
  assert_eq "${#CODEC_ELEMENTS[@]}" "$(calls | grep -c '^gst-inspect-1.0 ')" "one query per element"
}

test_codecs_verify_warns_once_without_gst_inspect() {
  hide_command gst-inspect-1.0
  local out rc=0
  out=$(codecs_verify 2>&1) || rc=$?
  assert_eq 0 "$rc" "status"
  assert_eq 1 "$(printf '%s\n' "$out" | grep -c '^warning: ')" "one warning"
}
