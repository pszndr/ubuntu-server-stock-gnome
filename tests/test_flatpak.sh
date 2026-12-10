# Tests for phases/10-flatpak.sh.

source "$ROOT/lib/common.sh"
source "$ROOT/lib/apt.sh"
source "$ROOT/lib/packages.sh"
source "$ROOT/phases/10-flatpak.sh"

# Makes have_cmd report no binary named $1 whatever the host has installed.
hide_command() {
  HIDDEN_CMD=$1
  have_cmd() {
    [ "$1" != "$HIDDEN_CMD" ] && command -v "$1" >/dev/null 2>&1
  }
}

# flatpak_stub [INSTALLED_APP]: flatpak info succeeds only for INSTALLED_APP; flatpak list
# prints a header and runtimes (branches from $SB/branches); installs are only logged and
# fail for IDs matching $SB/fail_install.
flatpak_stub() {
  printf '%s\n' "${1:-none}" >"$SB/installed_app"
  printf '%s\n' "${FLATPAK_BRANCHES:-24.08 25.08}" >"$SB/branches"
  : >"$SB/fail_install"
  stub flatpak 'case "$1" in
  info) [ "$3" = "$(cat "$SB/installed_app")" ] ;;
  list)
    printf "Application\tBranch\n"
    for b in $(cat "$SB/branches"); do
      printf "org.freedesktop.Platform\t%s\n" "$b"
      printf "org.freedesktop.Platform\t%s\n" "$b"
      printf "org.freedesktop.Platform.GL.default\t%s\n" "$b"
      printf "org.freedesktop.Platform.Locale\t%s\n" "$b"
      printf "org.freedesktop.Platform.VAAPI.Intel\t%s\n" "$b"
    done
    printf "org.gnome.Platform\t49\n"
    ;;
  install)
    fail=$(cat "$SB/fail_install")
    [ -z "$fail" ] || case "$*" in *"$fail"*) exit 1 ;; esac
    ;;
esac'
}

phase_stubs() {
  stub apt-get
  stub_pkgs_installed
  flatpak_stub "$@"
}

flatpak_install_calls() {
  calls | grep '^flatpak install ' || true
}

test_flathub_remote_added_system_wide_before_any_install() {
  local out remote_line install_line
  phase_stubs
  phase_flatpak >/dev/null 2>&1
  out=$(calls | grep '^flatpak ')
  assert_contains "$out" "flatpak remote-add --system --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo" "remote added system-wide"
  remote_line=$(calls | grep -n '^flatpak remote-add' | head -n1 | cut -d: -f1)
  install_line=$(calls | grep -n '^flatpak install' | head -n1 | cut -d: -f1)
  [ "$remote_line" -lt "$install_line" ] || _fail "remote-add must precede the first install" "$remote_line vs $install_line"
  assert_contains "$out" "flatpak install --system -y --noninteractive flathub it.mijorus.gearlever" "gear lever"
  assert_contains "$out" "flatpak install --system -y --noninteractive flathub org.gnome.Decibels" "decibels"
}

test_apps_already_installed_are_skipped() {
  local out
  phase_stubs it.mijorus.gearlever
  flatpak_install_apps >/dev/null 2>&1
  out=$(flatpak_install_calls)
  assert_not_contains "$out" "it.mijorus.gearlever" "gear lever skipped"
  assert_contains "$out" "flathub org.gnome.Decibels" "decibels installed"
}

test_codec_extension_installed_for_each_runtime_branch() {
  local out
  phase_stubs
  flatpak_install_codecs >/dev/null 2>&1
  out=$(flatpak_install_calls)
  assert_eq "flatpak install --system -y --noninteractive flathub org.freedesktop.Platform.ffmpeg-full//24.08
flatpak install --system -y --noninteractive flathub org.freedesktop.Platform.ffmpeg-full//25.08
flatpak install --system -y --noninteractive flathub org.freedesktop.Platform.openh264" "$out" "one ffmpeg-full per branch, once, then openh264"
}

test_codec_failure_only_warns() {
  local err rc=0
  phase_stubs
  printf '%s\n' ffmpeg-full >"$SB/fail_install"
  err=$(flatpak_install_codecs 2>&1 >/dev/null) || rc=$?
  assert_eq 0 "$rc" "codec step returns 0"
  assert_contains "$err" "warning: Could not install org.freedesktop.Platform.ffmpeg-full//24.08" "warns"
  assert_contains "$(flatpak_install_calls)" "org.freedesktop.Platform.openh264" "openh264 still attempted"
}

test_codec_step_survives_flatpak_list_failure() {
  local err rc
  phase_stubs
  stub flatpak 'case "$1" in list) echo "flatpak: list failed" >&2; exit 1 ;; esac'
  set +e
  err=$( (set -euo pipefail; flatpak_install_codecs) 2>&1 >/dev/null)
  rc=$?
  set -e
  assert_eq 0 "$rc" "codec step survives a failing flatpak list"
  assert_contains "$err" "warning: Could not list Flatpak runtimes" "warns about listing"
  assert_not_contains "$(flatpak_install_calls)" "ffmpeg-full" "no ffmpeg-full attempted"
  assert_contains "$(flatpak_install_calls)" "org.freedesktop.Platform.openh264" "openh264 still attempted"
}

test_app_install_failure_is_not_swallowed() {
  local rc=0
  phase_stubs
  printf '%s\n' org.gnome.Decibels >"$SB/fail_install"
  (flatpak_install_apps >/dev/null 2>&1) || rc=$?
  assert_eq 1 "$rc" "failed app install aborts under set -e"
}

test_snap_plugin_purged_when_present() {
  phase_stubs
  stub_pkgs_installed gnome-software-plugin-snap
  phase_flatpak >/dev/null 2>&1
  assert_contains "$(calls)" "apt-get purge -y gnome-software-plugin-snap" "purged"
}

test_libfuse2t64_installed_and_legacy_fuse_not() {
  local args
  phase_stubs
  phase_flatpak >/dev/null 2>&1
  args=" $(calls | grep '^apt-get install ' | tr '\n' ' ') "
  assert_contains "$args" " libfuse2t64 " "libfuse2t64 installed"
  assert_not_contains "$args" " fuse " "no legacy fuse package"
}

test_dry_run_without_flatpak_installs_nothing_and_does_not_abort() {
  local rc=0
  stub apt-get
  stub_pkgs_installed
  hide_command flatpak
  DRY_RUN=1
  phase_flatpak >/dev/null 2>&1 || rc=$?
  assert_eq 0 "$rc" "phase succeeds"
  assert_eq "" "$(calls | grep '^flatpak ' || true)" "nothing executed"
}

test_dry_run_still_runs_read_only_checks() {
  phase_stubs it.mijorus.gearlever
  DRY_RUN=1
  phase_flatpak >/dev/null 2>&1
  assert_not_contains "$(calls)" "flatpak remote-add" "no mutation in dry-run"
  assert_not_contains "$(calls)" "flatpak install" "no mutation in dry-run"
  assert_contains "$(calls)" "flatpak info --system org.gnome.Decibels" "info checked"
  assert_contains "$(calls)" "flatpak list --system --runtime --columns=application,branch" "list checked"
}

test_flatpak_apps_are_not_a_package_list() {
  assert_not_contains " ${PACKAGE_LISTS[*]} " " FLATPAK_APPS " "not in PACKAGE_LISTS"
  assert_not_contains "$(all_packages)" "org.gnome.Decibels" "not an apt package"
}
