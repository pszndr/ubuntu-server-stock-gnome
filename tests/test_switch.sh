# Tests for phases/11-switch.sh.

source "$ROOT/lib/common.sh"
source "$ROOT/lib/apt.sh"
source "$ROOT/lib/packages.sh"
source "$ROOT/phases/11-switch.sh"

# Makes have_cmd report no binary named $1 whatever the host has installed.
hide_command() {
  HIDDEN_CMD=$1
  have_cmd() {
    [ "$1" != "$HIDDEN_CMD" ] && command -v "$1" >/dev/null 2>&1
  }
}

# stub_dpkg PKG...: dpkg-query lists exactly these as installed, both for a full
# "${Package} ${Status}" listing and for a lookup of one package.
stub_dpkg() {
  local list
  printf -v list '%q ' "$@"
  stub dpkg-query "installed=($list)
pattern=
for arg in \"\$@\"; do
  case \$arg in -*) ;; *) pattern=\$arg ;; esac
done
rc=0
if [ -z \"\$pattern\" ]; then
  if [ \"\${LC_ALL:-}\" != C ]; then
    echo 'full dpkg-query listing must run under LC_ALL=C' >&2
    exit 2
  fi
  for pkg in \"\${installed[@]}\"; do
    printf '%s install ok installed\n' \"\$pkg\"
  done
  printf 'removed-pkg deinstall ok config-files\n'
else
  rc=1
  for pkg in \"\${installed[@]}\"; do
    if [ \"\$pkg\" = \"\$pattern\" ]; then
      printf 'install ok installed'
      rc=0
    fi
  done
fi
exit \$rc"
}

stub_fc_match() {
  stub fc-match "if [ \"\${LC_ALL:-}\" != C ]; then exit 2; fi
echo '$1'"
}

test_final_checks_fail_loudly_when_cantarell_installed() {
  local out rc=0
  stub_dpkg fonts-cantarell gdm3
  stub_fc_match 'Arial.ttf: "Arial" "Regular"'
  out=$( ( switch_final_checks ) 2>&1 ) || rc=$?
  assert_eq 1 "$rc" "dies"
  assert_contains "$out" "fonts-cantarell" "names the package"
  assert_contains "$out" "sudo apt purge fonts-cantarell" "says what to do"
  assert_contains "$out" "package list" "points at the package lists"
}

test_final_checks_fail_when_snapd_installed() {
  local out rc=0
  stub_dpkg snapd
  stub_fc_match 'Arial.ttf: "Arial" "Regular"'
  out=$( ( switch_final_checks ) 2>&1 ) || rc=$?
  assert_eq 1 "$rc" "dies"
  assert_contains "$out" "sudo apt purge snapd" "says what to do"
  assert_contains "$out" "./setup.sh" "says to re-run"
}

test_final_checks_list_every_offending_package_in_one_die() {
  local out rc=0
  stub_dpkg snapd fonts-cantarell
  stub_fc_match 'Arial.ttf: "Arial" "Regular"'
  out=$( ( switch_final_checks ) 2>&1 ) || rc=$?
  assert_eq 1 "$rc" "dies"
  assert_contains "$out" "snapd" "first"
  assert_contains "$out" "fonts-cantarell" "second"
}

test_final_checks_warn_but_pass_for_yaru_and_missing_arial() {
  local out
  stub_dpkg gdm3 yaru-theme-gtk ubuntu-session ubuntu-desktop-minimal ubuntu-desktop-extras-not gnome-shell
  stub_fc_match 'DejaVuSans.ttf: "DejaVu Sans" "Book"'
  out=$(switch_final_checks 2>&1)
  assert_contains "$out" "yaru-theme-gtk" "yaru warned"
  assert_contains "$out" "ubuntu-session" "session warned"
  assert_contains "$out" "ubuntu-desktop-minimal" "desktop warned"
  assert_not_contains "$out" "gnome-shell" "allowed package not blamed"
  assert_not_contains "$out" "removed-pkg" "not installed packages ignored"
  assert_contains "$out" "Arial" "missing Arial warned"
}

test_final_checks_are_quiet_when_everything_is_fine() {
  local out
  stub_dpkg gdm3 gnome-shell
  stub_fc_match 'Arial.ttf: "Arial" "Regular"'
  out=$(switch_final_checks 2>&1)
  assert_eq "" "$out" "no output"
}

test_final_checks_do_not_abort_when_dpkg_query_prints_nothing() {
  local rc=0
  stub dpkg-query 'exit 0'
  stub_fc_match 'Arial.ttf: "Arial" "Regular"'
  bash -c 'set -eo pipefail; source "$1/lib/common.sh"; source "$1/lib/apt.sh"; source "$1/phases/11-switch.sh"; switch_final_checks' _ "$ROOT" >/dev/null 2>&1 || rc=$?
  assert_eq 0 "$rc" "no abort"
}

test_final_checks_warn_once_when_fc_match_is_missing() {
  local out
  stub_dpkg gdm3
  hide_command fc-match
  out=$(switch_final_checks 2>&1)
  assert_contains "$out" "fc-match" "warned"
  assert_eq 1 "$(printf '%s\n' "$out" | grep -c fc-match)" "warned once"
}

test_final_checks_warn_when_fc_match_fails() {
  local out
  stub_dpkg gdm3
  stub fc-match 'exit 1'
  out=$(switch_final_checks 2>&1)
  assert_contains "$out" "fc-match" "warned"
}

test_final_checks_only_warn_in_dry_run_when_snapd_and_cantarell_are_installed() {
  local out rc=0
  stub_dpkg snapd fonts-cantarell
  stub_fc_match 'Arial.ttf: "Arial" "Regular"'
  DRY_RUN=1
  out=$( ( switch_final_checks ) 2>&1 ) || rc=$?
  assert_eq 0 "$rc" "does not die"
  assert_contains "$out" "snapd" "snapd warned"
  assert_contains "$out" "fonts-cantarell" "cantarell warned"
  assert_contains "$out" "unmodified" "says the system was not changed"
}

test_set_graphical_enables_gdm3_then_sets_default_target() {
  mkdir -p "$SETUP_ROOT/etc/X11"
  echo /usr/sbin/gdm3 >"$SETUP_ROOT/etc/X11/default-display-manager"
  stub systemctl
  switch_set_graphical >/dev/null 2>&1
  assert_eq $'systemctl enable gdm3\nsystemctl set-default graphical.target' "$(calls)" "enable then default target, no start"
}

test_set_graphical_reconfigures_gdm3_only_when_not_default_display_manager() {
  stub systemctl
  stub dpkg-reconfigure
  stub debconf-set-selections
  switch_set_graphical >/dev/null 2>&1
  assert_contains "$(calls)" "debconf-set-selections" "missing file: debconf set"
  assert_contains "$(calls)" "dpkg-reconfigure -f noninteractive gdm3" "missing file: reconfigured"
  : >"$STUB_LOG"
  mkdir -p "$SETUP_ROOT/etc/X11"
  echo /usr/sbin/lightdm >"$SETUP_ROOT/etc/X11/default-display-manager"
  switch_set_graphical >/dev/null 2>&1
  assert_contains "$(calls)" "dpkg-reconfigure -f noninteractive gdm3" "other dm: reconfigured"
  : >"$STUB_LOG"
  printf '  /usr/sbin/gdm3  \n' >"$SETUP_ROOT/etc/X11/default-display-manager"
  switch_set_graphical >/dev/null 2>&1
  assert_not_contains "$(calls)" "dpkg-reconfigure" "gdm3: not reconfigured"
  assert_not_contains "$(calls)" "debconf-set-selections" "gdm3: no debconf"
}

test_set_graphical_sets_the_display_manager_answer_before_reconfigure() {
  local stdin_file=$SB/debconf.in
  stub systemctl
  stub dpkg-reconfigure
  stub debconf-set-selections "cat >'$stdin_file'"
  switch_set_graphical >/dev/null 2>&1
  assert_eq "shared shared/default-x-display-manager select gdm3" "$(cat "$stdin_file")" "selection"
  assert_eq $'debconf-set-selections\ndpkg-reconfigure -f noninteractive gdm3\nsystemctl enable gdm3\nsystemctl set-default graphical.target' "$(calls | sed 's/ *$//')" "order"
}

# Logs phase steps in order instead of doing them.
stub_phase_steps() {
  ptbr_install_language_support() { echo "step ptbr" >>"$STUB_LOG"; }
  switch_final_checks() { echo "step checks" >>"$STUB_LOG"; }
  switch_set_graphical() { echo "step graphical" >>"$STUB_LOG"; }
  print_summary_notes() { echo "step summary" >>"$STUB_LOG"; }
}

test_phase_switch_runs_language_support_before_checks() {
  stub_phase_steps
  stub systemctl
  phase_switch >/dev/null 2>&1
  assert_eq $'step ptbr\nstep checks\nstep graphical\nstep summary' "$(calls)" "order, no reboot on default n"
}

test_phase_switch_reboots_only_on_yes() {
  stub_phase_steps
  stub systemctl
  phase_switch <<<n >/dev/null 2>&1
  assert_not_contains "$(calls)" "systemctl reboot" "n: no reboot"
  phase_switch <<<y >/dev/null 2>&1
  assert_eq 1 "$(calls | grep -c '^systemctl reboot$')" "y: one reboot"
}

test_phase_switch_says_a_reboot_is_needed_when_declined() {
  local out
  stub_phase_steps
  stub systemctl
  out=$(phase_switch <<<n 2>&1)
  assert_contains "$out" "reboot is needed" "tells the user"
  out=$(phase_switch <<<y 2>&1)
  assert_not_contains "$out" "reboot is needed" "silent when rebooting"
}

test_phase_switch_dry_run_never_reboots() {
  stub_phase_steps
  stub systemctl
  DRY_RUN=1
  phase_switch <<<y >/dev/null 2>&1
  assert_not_contains "$(calls)" "systemctl" "no reboot in dry-run"
}
