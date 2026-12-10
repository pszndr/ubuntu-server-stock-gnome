# Tests for lib/apt.sh and lib/packages.sh.

source "$ROOT/lib/common.sh"
source "$ROOT/lib/apt.sh"
source "$ROOT/lib/packages.sh"

test_apt_install_skips_installed_and_installs_the_rest() {
  stub apt-get
  stub_pkgs_installed a
  apt_install a b
  assert_contains "$(calls)" "apt-get install -y b" "installs the missing package"
  assert_not_contains "$(calls)" "install -y a" "skips the installed package"
}

test_apt_install_does_nothing_when_all_installed() {
  stub apt-get
  stub_pkgs_installed a b
  apt_install a b
  assert_not_contains "$(calls)" "apt-get" "no apt-get call"
}

test_apt_install_passes_no_recommends() {
  stub apt-get
  stub_pkgs_installed
  apt_install --no-recommends a
  assert_contains "$(calls)" "apt-get install -y --no-install-recommends a" "flag forwarded"
}

test_apt_install_uses_noninteractive_env() {
  stub apt-get 'echo "env $DEBIAN_FRONTEND $NEEDRESTART_MODE" >>"$STUB_LOG"'
  stub_pkgs_installed
  apt_install a
  assert_contains "$(calls)" "env noninteractive a" "noninteractive frontend and needrestart mode"
}

test_apt_install_interactive_leaves_debian_frontend_unset() {
  stub apt-get 'echo "env ${DEBIAN_FRONTEND:-unset} $NEEDRESTART_MODE" >>"$STUB_LOG"'
  stub_pkgs_installed
  unset DEBIAN_FRONTEND
  apt_install_interactive a
  assert_contains "$(calls)" "apt-get install -y a" "installs the package"
  assert_contains "$(calls)" "env unset a" "debconf dialogs stay enabled"
}

test_apt_install_interactive_unsets_an_inherited_debian_frontend() {
  stub apt-get 'echo "env ${DEBIAN_FRONTEND:-unset} $NEEDRESTART_MODE" >>"$STUB_LOG"'
  stub_pkgs_installed
  export DEBIAN_FRONTEND=noninteractive
  apt_install_interactive a
  assert_contains "$(calls)" "env unset a" "inherited frontend removed"
}

test_apt_purge_only_purges_installed_packages() {
  stub apt-get
  stub_pkgs_installed a
  apt_purge a b
  assert_contains "$(calls)" "apt-get purge -y a" "purges the installed one"
  assert_not_contains "$(calls)" "purge -y a b" "ignores the absent one"
}

test_apt_mark_manual_marks_packages() {
  stub apt-mark
  apt_mark_manual a b
  assert_contains "$(calls)" "apt-mark manual a b" "marks both"
}

test_apt_simulated_pkgs_prints_names_from_inst_and_remv_lines() {
  stub apt-get 'printf "%s\n" "Reading package lists..." "Inst foo (1 x [amd64])" "Remv bar [1]" "Conf foo (1 x [amd64])"'
  assert_eq $'foo\nbar' "$(apt_simulated_pkgs install foo)" "names only"
}

test_apt_simulated_pkgs_includes_purg_lines() {
  stub apt-get 'printf "%s\n" "Purg foo [1] (x [amd64])" "Remv bar [1]" "Inst baz (1 x [amd64])"'
  assert_eq $'foo\nbar\nbaz' "$(apt_simulated_pkgs purge foo)" "purge, remove and install names in order"
}

test_apt_simulated_pkgs_passes_arguments_verbatim_and_returns_apt_status() {
  local rc=0
  stub apt-get 'exit 100'
  apt_simulated_pkgs install --no-install-recommends foo || rc=$?
  assert_eq 100 "$rc" "apt status"
  assert_contains "$(calls)" "apt-get -s install --no-install-recommends foo" "arguments verbatim"
}

test_apt_check_candidates_lists_missing_and_fails() {
  stub apt-cache 'if [ "$2" = ghost ]; then echo "  Candidate: (none)"; else echo "  Candidate: 1.0"; fi'
  assert_eq ghost "$(apt_check_candidates real ghost || true)" "only the missing one"
  assert_status 1 "fails when one is missing" -- apt_check_candidates real ghost
  assert_status 0 "passes when all have candidates" -- apt_check_candidates real
}

test_apt_has_candidate_fails_when_apt_cache_prints_nothing() {
  stub apt-cache 'exit 0'
  assert_status 1 "unknown package" -- apt_has_candidate nothing
}

test_apt_has_candidate_is_locale_independent() {
  stub apt-cache 'if [ "${LC_ALL:-}" = C ]; then echo "  Candidate: 1.0"; else echo "  Candidato: 1.0"; fi'
  export LC_ALL=pt_BR.UTF-8
  assert_status 0 "candidate found under a translated locale" -- apt_has_candidate pkg
}

test_apt_pin_never_writes_pref() {
  apt_pin_never snapd
  local f=$SETUP_ROOT/etc/apt/preferences.d/snapd-never.pref
  assert_contains "$(cat "$f")" "Package: snapd" "package line"
  assert_contains "$(cat "$f")" "Pin: release a=*" "pin line"
  assert_contains "$(cat "$f")" "Pin-Priority: -10" "priority line"
  assert_eq 644 "$(stat -c %a "$f")" "mode"
}

test_debconf_set_feeds_selection_to_debconf() {
  stub debconf-set-selections 'cat >>"$STUB_LOG"'
  debconf_set keyboard-configuration keyboard-configuration/layout select Brazil
  assert_contains "$(calls)" "keyboard-configuration keyboard-configuration/layout select Brazil" "selection line"
}

test_no_package_list_contains_a_forbidden_package() {
  local list pkg
  for list in "${PACKAGE_LISTS[@]}"; do
    local -n arr=$list
    for pkg in "${arr[@]}"; do
      if [[ $pkg =~ $FORBIDDEN_PKG_REGEX ]]; then
        _fail "forbidden package in $list" "$pkg"
      fi
    done
    unset -n arr
  done
  assert_status 0 "regex catches a forbidden name" -- bash -c '[[ ubuntu-desktop-minimal =~ $1 ]]' _ "$FORBIDDEN_PKG_REGEX"
}

test_all_packages_has_no_duplicates() {
  local all dups
  all=$(all_packages)
  dups=$(printf '%s\n' "$all" | sort | uniq -d)
  assert_eq "" "$dups" "duplicates"
  assert_contains "$all" "gnome-shell" "includes the GNOME list"
  assert_contains "$all" "flatpak" "includes the Flatpak list"
}
