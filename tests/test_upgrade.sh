# Tests for phases/02-upgrade.sh.

source "$ROOT/lib/common.sh"
source "$ROOT/lib/apt.sh"
source "$ROOT/lib/packages.sh"
source "$ROOT/phases/02-upgrade.sh"

write_deb822() {
  mkdir -p "$SETUP_ROOT/etc/apt/sources.list.d"
  cat >"$SETUP_ROOT/etc/apt/sources.list.d/ubuntu.sources"
}

test_missing_components_detected_in_deb822_file() {
  write_deb822 <<'EOF'
Types: deb
URIs: http://archive.ubuntu.com/ubuntu/
Suites: resolute
Components: main restricted
EOF
  assert_eq $'universe\nmultiverse' "$(upgrade_missing_components)" "both missing"
}

test_components_spread_over_several_stanzas_count_as_present() {
  write_deb822 <<'EOF'
Types: deb
URIs: http://archive.ubuntu.com/ubuntu/
Suites: resolute
Components: main restricted

Types: deb
URIs: http://archive.ubuntu.com/ubuntu/
Suites: resolute-updates
Components: main universe multiverse
EOF
  assert_eq "" "$(upgrade_missing_components)" "none missing"
}

test_components_match_whole_words_and_ignore_comments() {
  write_deb822 <<'EOF'
URIs: http://mirror.example/universe/ubuntu/
# Components: main universe multiverse
Components: main universe-extra
EOF
  assert_eq $'universe\nmultiverse' "$(upgrade_missing_components)" "no partial or commented match"
}

test_classic_sources_list_is_checked() {
  mkdir -p "$SETUP_ROOT/etc/apt"
  cat >"$SETUP_ROOT/etc/apt/sources.list" <<'EOF'
# deb http://archive.ubuntu.com/ubuntu resolute multiverse
deb [arch=amd64] http://archive.ubuntu.com/ubuntu resolute main universe
EOF
  assert_eq "multiverse" "$(upgrade_missing_components)" "universe found in a deb line"
}

test_missing_components_with_no_source_files_reports_both() {
  assert_eq $'universe\nmultiverse' "$(upgrade_missing_components)" "no files"
}

test_add_apt_repository_runs_for_each_missing_component() {
  stub add-apt-repository
  write_deb822 <<'EOF'
Components: main universe
EOF
  upgrade_ensure_components
  assert_eq "add-apt-repository -y -n multiverse" "$(calls)" "only multiverse"
}

test_no_add_apt_repository_when_components_present() {
  stub add-apt-repository
  write_deb822 <<'EOF'
Components: main restricted universe multiverse
EOF
  upgrade_ensure_components
  assert_not_contains "$(calls)" "add-apt-repository" "nothing to add"
}

test_ensure_components_respects_dry_run() {
  stub add-apt-repository
  DRY_RUN=1
  upgrade_ensure_components 2>/dev/null
  assert_eq "" "$(calls)" "no call in dry-run"
}

# Sources with all components, and an apt-cache stub that lacks a candidate for the
# names in $1 (space separated).
upgrade_fixture() {
  write_deb822 <<'EOF'
Components: main restricted universe multiverse
EOF
  stub add-apt-repository
  stub apt-get
  stub apt-cache 'for n in '"$1"'; do [ "$2" = "$n" ] && { echo "  Candidate: (none)"; exit 0; }; done; echo "  Candidate: 1.0"'
}

test_phase_upgrade_aborts_before_full_upgrade_when_package_missing() {
  local out rc=0
  upgrade_fixture "showtime"
  out=$( ( phase_upgrade ) 2>&1 ) || rc=$?
  assert_eq 1 "$rc" "phase fails"
  assert_contains "$out" "showtime" "names the package"
  assert_contains "$out" "Package names changed in this release; edit lib/packages.sh" "hint"
  assert_not_contains "$(calls)" "full-upgrade" "no upgrade"
  assert_contains "$(calls)" "apt-get update" "update ran before the check"
}

test_phase_upgrade_lists_all_missing_packages() {
  local out rc=0
  upgrade_fixture "showtime papers loupe"
  out=$( ( phase_upgrade ) 2>&1 ) || rc=$?
  assert_eq 1 "$rc" "phase fails"
  assert_contains "$out" "showtime" "first"
  assert_contains "$out" "papers" "second"
  assert_contains "$out" "loupe" "third"
}

test_phase_upgrade_runs_update_then_check_then_full_upgrade_in_order() {
  write_deb822 <<'EOF'
Components: main restricted
EOF
  stub add-apt-repository
  stub apt-get 'echo "frontend ${DEBIAN_FRONTEND:-unset} $NEEDRESTART_MODE" >>"$STUB_LOG"'
  stub apt-cache 'echo "  Candidate: 1.0"'
  phase_upgrade >/dev/null 2>&1
  local order
  order=$(calls | awk '
    /^add-apt-repository/ && !a { a = 1; print "add" }
    /^apt-get update/ { print "update" }
    /^apt-cache/ && !c { c = 1; print "check" }
    /^apt-get full-upgrade/ { print "upgrade" }' | paste -sd, -)
  assert_eq "add,update,check,upgrade" "$order" "order"
  assert_contains "$(calls)" "apt-get full-upgrade -y" "full-upgrade -y"
  assert_not_contains "$(calls)" "autoremove" "no autoremove"
  assert_contains "$(calls)" "frontend noninteractive a" "noninteractive env"
}

test_phase_upgrade_in_dry_run_still_checks_but_changes_nothing() {
  local out rc=0
  upgrade_fixture "showtime"
  DRY_RUN=1
  out=$( ( phase_upgrade ) 2>&1 ) || rc=$?
  assert_eq 1 "$rc" "validation still fails"
  assert_contains "$out" "showtime" "check ran"
  assert_not_contains "$(calls)" "apt-get" "no apt-get call in dry-run"
}
