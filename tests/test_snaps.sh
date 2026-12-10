# Tests for phases/03-snaps.sh.

source "$ROOT/lib/common.sh"
source "$ROOT/lib/apt.sh"
source "$ROOT/phases/03-snaps.sh"

# apt-cache stub: `apt-cache depends` prints the lines of $1; apt-get stub: `apt-get -s purge snapd`
# prints the lines of $2 (Remv lines); every other apt-get call just gets logged.
snaps_stubs() {
  stub apt-cache "cat <<'OUT'
$1
OUT"
  stub apt-get "if [ \"\$*\" = '-s purge snapd' ]; then cat <<'OUT'
$2
OUT
fi"
  stub apt-mark
  stub systemctl
}

# Makes have_cmd report no snap binary whatever the host has installed.
hide_snap_binary() {
  have_cmd() {
    [ "$1" != snap ] && command -v "$1" >/dev/null 2>&1
  }
}

test_protect_marks_metapackage_deps_manual_except_snapd() {
  stub_pkgs_installed snapd chrony netplan.io landscape-common
  snaps_stubs $'ubuntu-server-minimal\n  Depends: snapd\n  Depends: chrony\n  Depends: netplan.io\n  Depends: landscape-common' ""
  snaps_protect_server_deps >/dev/null 2>&1
  assert_contains "$(calls)" "apt-mark manual chrony netplan.io" "protected"
  assert_not_contains "$(calls)" "apt-mark manual chrony netplan.io snapd" "not snapd"
  assert_not_contains "$(calls)" "landscape-common" "not landscape-common"
  assert_contains "$(calls)" "apt-cache depends ubuntu-server-minimal ubuntu-server ubuntu-standard ubuntu-minimal" "all four metapackages"
}

test_protect_parses_alternatives_virtuals_and_skips_missing() {
  stub_pkgs_installed chrony netplan.io bar cloud-init
  snaps_stubs "ubuntu-server-minimal
  PreDepends: bar:amd64
  Depends: cloud-init
 |Depends: chrony
  Depends: <time-daemon>
    chrony
  Depends: netplan.io
  Depends: not-installed
  Recommends: recommended
ubuntu-server
  Depends: cloud-init" ""
  snaps_protect_server_deps >/dev/null 2>&1
  assert_contains "$(calls)" "apt-mark manual bar cloud-init chrony netplan.io" "installed names once, in order"
  assert_eq "apt-mark manual bar cloud-init chrony netplan.io" "$(calls | grep '^apt-mark')" "uninstalled and Recommends dropped"
}

test_protect_runs_apt_cache_in_c_locale() {
  stub_pkgs_installed chrony
  stub apt-mark
  stub apt-cache 'echo "LANG=$LC_ALL" >>"$STUB_LOG"; echo "  Depends: chrony"'
  LC_ALL=pt_BR.UTF-8 snaps_protect_server_deps >/dev/null 2>&1
  assert_contains "$(calls)" "LANG=C" "forced C locale"
}

test_protect_dies_when_apt_cache_fails() {
  stub_pkgs_installed chrony
  stub apt-mark
  stub apt-cache 'exit 100'
  assert_status 1 "fails loudly" -- snaps_protect_server_deps
  assert_not_contains "$(calls)" "apt-mark" "nothing marked"
}

test_guard_aborts_when_purge_would_remove_unexpected_package() {
  local out rc=0
  stub_pkgs_installed snapd chrony
  snaps_stubs "  Depends: chrony" $'Remv snapd [2.0]\nRemv chrony [4.0]\nRemv netplan.io [1.0]'
  stub snap
  out=$( ( phase_snaps ) 2>&1 ) || rc=$?
  assert_eq 1 "$rc" "phase fails"
  assert_contains "$out" "chrony" "names the first"
  assert_contains "$out" "netplan.io" "names the second"
  assert_not_contains "$out" "snapd [" "snapd itself is not reported"
  assert_not_contains "$(calls)" "apt-get purge" "no purge"
  assert_not_contains "$(calls)" "snap remove" "no snap removal"
  assert_not_contains "$(calls)" "systemctl" "nothing stopped"
}

test_guard_accepts_snapd_and_server_metapackages() {
  stub_pkgs_installed snapd
  snaps_stubs "" $'Remv snapd [2.0]\nRemv snap-confine [1.0]\nRemv ubuntu-server-minimal [1.0]\nRemv ubuntu-server [1.0]\nRemv ubuntu-standard [1.0]\nRemv ubuntu-minimal [1.0]\nRemv lxd-installer [1.0]'
  snaps_purge_guard >/dev/null 2>&1
}

test_guard_aborts_when_purge_simulation_lists_unexpected_package_as_purg() {
  local out rc=0
  stub_pkgs_installed snapd chrony
  snaps_stubs "" $'Purg snapd [2.x]\nPurg chrony [4.x]'
  out=$( ( snaps_purge_guard ) 2>&1 ) || rc=$?
  assert_eq 1 "$rc" "guard fails"
  assert_contains "$out" "chrony" "names the unexpected package"
  assert_not_contains "$(calls)" "apt-get purge" "no purge"
}

test_guard_accepts_purg_lines_for_snapd_and_server_metapackage() {
  stub_pkgs_installed snapd
  snaps_stubs "" $'Purg snapd [2.x]\nPurg ubuntu-server-minimal [1.x]'
  snaps_purge_guard >/dev/null 2>&1
}

test_guard_dies_when_simulation_fails_and_snapd_is_installed() {
  local out rc=0
  stub_pkgs_installed snapd
  stub apt-get 'echo "E: broken" >&2; exit 100'
  out=$( ( snaps_purge_guard ) 2>&1 ) || rc=$?
  assert_eq 1 "$rc" "guard fails"
  assert_contains "$out" "apt-get -s purge snapd" "says what failed"
}

test_guard_tolerates_simulation_failure_when_snapd_is_not_installed() {
  stub_pkgs_installed
  stub apt-get 'echo "E: Unable to locate package snapd" >&2; exit 100'
  snaps_purge_guard >/dev/null 2>&1
}

test_phase_snaps_succeeds_when_snapd_already_gone() {
  hide_snap_binary
  stub_pkgs_installed
  snaps_stubs "  Depends: chrony" ""
  phase_snaps >/dev/null 2>&1
  assert_not_contains "$(calls)" "apt-get purge" "no purge"
  assert_not_contains "$(calls)" "apt-mark" "nothing to mark"
  assert_contains "$(cat "$SETUP_ROOT/etc/apt/preferences.d/snapd-never.pref")" "Package: snapd" "pin written"
}

test_phase_snaps_runs_cleanly_when_snap_binary_is_present_but_snapd_package_is_not() {
  stub_pkgs_installed
  snaps_stubs "  Depends: chrony" ""
  stub snap 'echo "error: cannot communicate with server" >&2; exit 1'
  phase_snaps >/dev/null 2>&1
  assert_not_contains "$(calls)" "snap remove" "no removal"
  assert_not_contains "$(calls)" "apt-get purge" "no purge"
  assert_contains "$(calls)" "snap list" "listed"
  assert_contains "$(cat "$SETUP_ROOT/etc/apt/preferences.d/snapd-never.pref")" "Pin-Priority: -10" "pin written"
}

test_snaps_removed_apps_first_then_bases_then_snapd() {
  local order
  stub snap 'if [ "$1" = list ]; then printf "Name Version Rev Tracking Publisher Notes\nlxd 5 1 x y -\ncore24 1 2 x y base\nsnapd 2 3 x y snapd\nfirefox 1 4 x y -\n"; fi'
  snaps_remove_installed_snaps >/dev/null 2>&1
  order=$(calls | awk '$2 == "remove" { print $4 }' | paste -sd, -)
  assert_eq "firefox,lxd,core24,snapd" "$order" "removal order"
  assert_contains "$(calls)" "snap remove --purge firefox" "purges"
}

test_snaps_removal_failure_is_a_warning_not_fatal() {
  local out
  stub snap 'if [ "$1" = list ]; then printf "Name Version\nfirefox 1\nsnapd 2\n"; else [ "$3" != firefox ]; fi'
  out=$(snaps_remove_installed_snaps 2>&1)
  assert_contains "$out" "firefox" "warned about it"
  assert_contains "$(calls)" "snap remove --purge snapd" "carried on"
}

test_phase_snaps_pins_snapd() {
  hide_snap_binary
  stub_pkgs_installed snapd
  snaps_stubs "  Depends: chrony" "Remv snapd [2.0]"
  phase_snaps >/dev/null 2>&1
  assert_contains "$(cat "$SETUP_ROOT/etc/apt/preferences.d/snapd-never.pref")" "Pin-Priority: -10" "pin"
  assert_contains "$(calls)" "systemctl disable --now snapd.service snapd.socket snapd.seeded.service" "units"
  assert_contains "$(calls)" "apt-get purge -y snapd" "purged"
  assert_not_contains "$(calls)" "autoremove" "no autoremove"
}

test_phase_snaps_tolerates_missing_units_and_removes_leftovers() {
  hide_snap_binary
  stub_pkgs_installed
  snaps_stubs "" ""
  stub systemctl 'echo "Failed to disable unit: Unit file snapd.service does not exist." >&2; exit 1'
  mkdir -p "$SETUP_ROOT/snap" "$SETUP_ROOT/var/snap" "$SETUP_ROOT/var/lib/snapd" "$SETUP_ROOT/var/cache/snapd"
  phase_snaps >/dev/null 2>&1
  local d
  for d in snap var/snap var/lib/snapd var/cache/snapd; do
    [ ! -e "$SETUP_ROOT/$d" ] || _fail "$d still exists"
  done
}

test_phase_snaps_in_dry_run_changes_nothing() {
  stub_pkgs_installed snapd
  snaps_stubs "" "Remv snapd [2.0]"
  stub snap 'if [ "$1" = list ]; then printf "Name Version\nfirefox 1\n"; fi'
  mkdir -p "$SETUP_ROOT/snap"
  DRY_RUN=1
  phase_snaps >/dev/null 2>&1
  assert_not_contains "$(calls)" "snap remove" "no snap removal"
  assert_not_contains "$(calls)" "apt-get purge" "no purge"
  assert_not_contains "$(calls)" "apt-mark" "no marking"
  assert_not_contains "$(calls)" "systemctl" "no systemctl"
  [ -d "$SETUP_ROOT/snap" ] || _fail "/snap removed in dry-run"
  [ ! -e "$SETUP_ROOT/etc/apt/preferences.d/snapd-never.pref" ] || _fail "pin written in dry-run"
}
