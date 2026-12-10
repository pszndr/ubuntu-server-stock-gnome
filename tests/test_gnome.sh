# Tests for phases/09-gnome.sh.

source "$ROOT/lib/common.sh"
source "$ROOT/lib/apt.sh"
source "$ROOT/lib/packages.sh"
source "$ROOT/phases/09-gnome.sh"

# apt-get stub: `-s install PKG...` prints $1 and exits $2; `-s install --no-install-recommends
# PKG...` prints $3 and exits $4; any other call (the real install, purge) is only logged.
gnome_stubs() {
  printf '%s\n' "$1" >"$SB/sim1.out"
  printf '%s\n' "${2:-0}" >"$SB/sim1.rc"
  printf '%s\n' "${3:-}" >"$SB/sim2.out"
  printf '%s\n' "${4:-0}" >"$SB/sim2.rc"
  stub apt-get 'case "$*" in
  "-s install --no-install-recommends "*) cat "$SB/sim2.out"; exit "$(cat "$SB/sim2.rc")" ;;
  "-s install "*) cat "$SB/sim1.out"; exit "$(cat "$SB/sim1.rc")" ;;
esac'
  stub_pkgs_installed
}

real_install_calls() {
  calls | grep '^apt-get install ' || true
}

test_forbidden_filter_flags_yaru_cantarell_ubuntu_session() {
  local out
  out=$(printf '%s\n' gnome-shell yaru-theme-gtk fonts-cantarell ubuntu-session gdm3 ubuntu-desktop-minimal | gnome_forbidden_in)
  assert_eq $'yaru-theme-gtk\nfonts-cantarell\nubuntu-session\nubuntu-desktop-minimal' "$out" "forbidden names only"
}

test_forbidden_filter_succeeds_when_nothing_matches() {
  local out
  out=$(printf '%s\n' gnome-shell gdm3 | gnome_forbidden_in)
  assert_eq "" "$out" "nothing printed"
}

test_gnome_install_uses_normal_install_when_simulation_is_clean() {
  gnome_stubs $'Inst gnome-shell (1 Ubuntu)\nInst gdm3 (1 Ubuntu)'
  gnome_install >/dev/null 2>&1
  assert_eq "apt-get install -y ${PKGS_GNOME[*]}" "$(real_install_calls)" "normal real install"
  assert_not_contains "$(calls)" "--no-install-recommends" "no retry"
}

test_gnome_install_proceeds_when_nothing_is_left_to_install() {
  gnome_stubs ""
  stub_pkgs_installed "${PKGS_GNOME[@]}"
  gnome_install >/dev/null 2>&1
  assert_eq "" "$(real_install_calls)" "no real install"
  assert_not_contains "$(calls)" "--no-install-recommends" "no retry"
}

test_gnome_install_retries_without_recommends_when_simulation_pulls_forbidden_package() {
  gnome_stubs "Inst yaru-theme-gnome-shell (1 Ubuntu)" 0 "Inst gnome-shell (1 Ubuntu)" 0
  gnome_install >/dev/null 2>&1
  assert_contains "$(calls)" "apt-get -s install --no-install-recommends ${PKGS_GNOME[*]}" "retried"
  assert_eq "apt-get install -y --no-install-recommends ${PKGS_GNOME[*]}" "$(real_install_calls)" "real install without recommends"
}

test_gnome_install_retries_when_simulation_fails_with_empty_output() {
  gnome_stubs "" 100 "Inst gnome-shell (1 Ubuntu)" 0
  gnome_install >/dev/null 2>&1
  assert_eq "apt-get install -y --no-install-recommends ${PKGS_GNOME[*]}" "$(real_install_calls)" "retry path taken"
}

test_gnome_install_dies_when_retry_simulation_fails() {
  local out rc=0
  gnome_stubs "Inst yaru-theme-gtk (1)" 0 "" 100
  out=$( ( gnome_install ) 2>&1 ) || rc=$?
  assert_eq 1 "$rc" "install fails"
  assert_eq "" "$(real_install_calls)" "no real install"
}

test_gnome_install_dies_when_both_simulations_are_forbidden() {
  local out rc=0
  gnome_stubs "Inst yaru-theme-gtk (1)" 0 "Inst ubuntu-session (1)" 0
  out=$( ( gnome_install ) 2>&1 ) || rc=$?
  assert_eq 1 "$rc" "install fails"
  assert_eq "" "$(real_install_calls)" "no real install"
}

test_gnome_install_die_message_lists_every_forbidden_package() {
  local out rc=0
  gnome_stubs "Inst yaru-theme-gtk (1)" 0 $'Inst ubuntu-session (1)\nInst fonts-cantarell (1)\nInst gdm3 (1)' 0
  out=$( ( gnome_install ) 2>&1 ) || rc=$?
  assert_eq 1 "$rc" "install fails"
  assert_contains "$out" "ubuntu-session" "first"
  assert_contains "$out" "fonts-cantarell" "second"
  assert_not_contains "$out" "gdm3" "allowed package not blamed"
  assert_contains "$out" "lib/packages.sh" "says what to do next"
}

test_gnome_install_in_dry_run_simulates_but_does_not_install() {
  gnome_stubs "Inst gnome-shell (1)"
  DRY_RUN=1
  gnome_install >/dev/null 2>&1
  assert_contains "$(calls)" "apt-get -s install ${PKGS_GNOME[*]}" "simulation still runs"
  assert_eq "" "$(real_install_calls)" "nothing installed"
}

test_gnome_install_dry_run_warns_instead_of_dying_when_simulations_are_forbidden() {
  local out rc=0
  gnome_stubs "Inst fonts-cantarell (1)" 0 "Inst fonts-cantarell (1)" 0
  DRY_RUN=1
  out=$( ( gnome_install ) 2>&1 ) || rc=$?
  assert_eq 0 "$rc" "dry-run does not die"
  assert_contains "$out" "fonts-cantarell" "names the forbidden package"
  assert_contains "$out" "may not be representative" "dry-run caveat"
  assert_contains "$out" "pin" "mentions the missing pin"
  assert_eq "" "$(real_install_calls)" "no real install"
}

test_cantarell_purged_and_pinned_before_install() {
  local order
  gnome_stubs "Inst gnome-shell (1)"
  stub_pkgs_installed fonts-cantarell
  phase_gnome >/dev/null 2>&1
  order=$(calls | awk '
    $1 == "apt-get" && $2 == "purge" { print "purge" }
    $1 == "apt-get" && $2 == "-s" { print "simulate" }
    $1 == "apt-get" && $2 == "install" { print "install" }' | paste -sd, -)
  assert_eq "purge,simulate,install" "$order" "purge, then simulation, then install"
  assert_contains "$(calls)" "apt-get purge -y fonts-cantarell" "purged"
  assert_contains "$(cat "$SETUP_ROOT/etc/apt/preferences.d/fonts-cantarell-never.pref")" "Package: fonts-cantarell" "pinned"
}

test_yaru_theme_packages_are_pinned_never() {
  local pkg
  gnome_stubs "Inst gnome-shell (1)"
  phase_gnome >/dev/null 2>&1
  for pkg in yaru-theme-gnome-shell yaru-theme-gtk yaru-theme-icon yaru-theme-sound; do
    assert_contains "$(cat "$SETUP_ROOT/etc/apt/preferences.d/$pkg-never.pref")" "Package: $pkg" "$pkg pinned"
    assert_contains "$(cat "$SETUP_ROOT/etc/apt/preferences.d/$pkg-never.pref")" "Pin-Priority: -10" "$pkg never"
  done
}

test_yaru_pins_exist_when_the_simulation_runs() {
  local seen
  gnome_stubs ""
  stub apt-get 'if [ "$1" = -s ]; then
  [ -f "$SETUP_ROOT/etc/apt/preferences.d/yaru-theme-gnome-shell-never.pref" ] && echo pinned >"$SB/pin-seen"
fi'
  phase_gnome >/dev/null 2>&1
  seen=$(cat "$SB/pin-seen" 2>/dev/null || true)
  assert_eq pinned "$seen" "pin written before the first simulation"
}

test_phase_gnome_retry_path_still_works_after_pinning() {
  gnome_stubs "Inst yaru-theme-gtk (1)" 0 "Inst gnome-shell (1)" 0
  phase_gnome >/dev/null 2>&1
  assert_eq "apt-get install -y --no-install-recommends ${PKGS_GNOME[*]}" "$(real_install_calls)" "retry still installs"
}

test_phase_gnome_writes_no_font_overrides() {
  gnome_stubs "Inst gnome-shell (1)"
  phase_gnome >/dev/null 2>&1
  assert_not_contains "$(calls)" "autoremove" "no autoremove"
  assert_not_contains "$(calls)" "gsettings" "no gsettings"
  assert_not_contains "$(calls)" "dconf" "no dconf"
  [ ! -e "$SETUP_ROOT/etc/fonts" ] || _fail "font config written"
}

test_gnome_list_contains_gnome_shell_gdm3_and_gnome_session() {
  local pkg
  for pkg in gnome-shell gdm3 gnome-session; do
    case " ${PKGS_GNOME[*]} " in
      *" $pkg "*) ;;
      *) _fail "$pkg missing from PKGS_GNOME" ;;
    esac
  done
}
