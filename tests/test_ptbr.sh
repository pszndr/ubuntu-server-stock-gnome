# Tests for phases/07-ptbr.sh.

source "$ROOT/lib/common.sh"
source "$ROOT/lib/apt.sh"
source "$ROOT/lib/packages.sh"
source "$ROOT/phases/07-ptbr.sh"

# Makes have_cmd report no binary named $1 whatever the host has installed.
hide_command() {
  HIDDEN_CMD=$1
  have_cmd() {
    [ "$1" != "$HIDDEN_CMD" ] && command -v "$1" >/dev/null 2>&1
  }
}

# stub_candidates PKG...: apt-cache policy reports a candidate for exactly these packages.
stub_candidates() {
  local list
  printf -v list '%q ' "$@"
  stub apt-cache "have=($list)
for pkg in \"\${have[@]}\"; do
  if [ \"\$2\" = \"\$pkg\" ]; then
    printf '%s:\n  Installed: (none)\n  Candidate: 1.0\n' \"\$2\"
    exit 0
  fi
done
printf '%s:\n  Installed: (none)\n  Candidate: (none)\n' \"\$2\"
exit 0"
}

# stub_check_language_support LINE...: check-language-support prints the lines, recording LC_ALL.
stub_check_language_support() {
  local out
  printf -v out '%s\n' "$@"
  stub check-language-support "printf 'LC_ALL=%s\n' \"\${LC_ALL:-unset}\" >>\"\$SB/check-language-support.env\"
cat <<'OUT'
$out
OUT"
}

# extras_install_calls: the apt-get install calls other than the core packs.
extras_install_calls() {
  calls | grep '^apt-get install' | grep -v 'language-pack-pt' || true
}

test_language_support_installs_core_packs_and_check_language_support_output() {
  stub apt-get
  stub_pkgs_installed
  stub_candidates language-pack-gnome-pt-base
  stub_check_language_support 'language-pack-gnome-pt-base foo-pt'
  ptbr_install_language_support
  assert_contains "$(calls)" "apt-get install -y ${PKGS_PTBR[*]}" "core packs"
  assert_contains "$(calls)" "apt-get install -y language-pack-gnome-pt-base" "listed package with a candidate"
  assert_not_contains "$(calls | grep '^apt-get' || true)" "foo-pt" "package without a candidate"
}

test_language_support_handles_several_names_per_line_and_installs_once() {
  stub apt-get
  stub_pkgs_installed
  stub_candidates pkg-a pkg-b pkg-c
  stub_check_language_support 'pkg-a pkg-b' 'pkg-c' 'pkg-a'
  ptbr_install_language_support
  assert_eq "apt-get install -y pkg-a pkg-b pkg-c" "$(extras_install_calls)" "one call, de-duplicated"
}

test_language_support_never_installs_forbidden_package() {
  stub apt-get
  stub_pkgs_installed
  stub_candidates fonts-cantarell yaru-theme-gtk pkg-a
  stub_check_language_support 'fonts-cantarell yaru-theme-gtk pkg-a'
  ptbr_install_language_support
  assert_not_contains "$(calls)" "cantarell" "cantarell"
  assert_not_contains "$(calls)" "yaru" "yaru"
  assert_eq "apt-get install -y pkg-a" "$(extras_install_calls)" "only the allowed package"
}

test_language_support_empty_list_installs_no_extras() {
  stub apt-get
  stub_pkgs_installed
  stub_candidates
  stub_check_language_support ''
  ptbr_install_language_support
  assert_eq "" "$(extras_install_calls)" "no extras install"
  assert_not_contains "$(calls)" "apt-get install -y
" "no empty install"
}

test_language_support_missing_check_language_support_does_not_abort() {
  stub apt-get
  stub_pkgs_installed
  hide_command check-language-support
  ptbr_install_language_support
  assert_contains "$(calls)" "apt-get install -y ${PKGS_PTBR[*]}" "core packs still installed"
  assert_eq "" "$(extras_install_calls)" "no extras"
}

test_language_support_failing_check_language_support_does_not_abort() {
  stub apt-get
  stub_pkgs_installed
  stub_candidates pkg-a
  stub check-language-support 'echo pkg-a; exit 1'
  ptbr_install_language_support
  assert_eq "" "$(extras_install_calls)" "no extras after a failure"
}

test_language_support_runs_check_language_support_under_lc_all_c() {
  stub apt-get
  stub_pkgs_installed
  stub_candidates
  stub_check_language_support ''
  LC_ALL=pt_BR.UTF-8 ptbr_install_language_support
  assert_eq "LC_ALL=C" "$(cat "$SB/check-language-support.env")" "LC_ALL seen by the stub"
}

test_language_support_dry_run_installs_nothing() {
  DRY_RUN=1
  stub apt-get
  stub_pkgs_installed
  stub_candidates pkg-a
  stub_check_language_support 'pkg-a'
  ptbr_install_language_support
  assert_eq "" "$(calls | grep '^apt-get' || true)" "no apt-get call"
}

test_locale_set_once() {
  stub locale-gen
  stub update-locale
  mkdir -p "$SETUP_ROOT/etc/default"
  printf 'LANG=en_US.UTF-8\n' >"$SETUP_ROOT/etc/default/locale"
  ptbr_set_locale
  assert_contains "$(calls)" "locale-gen pt_BR.UTF-8" "locale-gen"
  assert_contains "$(calls)" "update-locale LANG=pt_BR.UTF-8 LANGUAGE=pt_BR:pt:en" "update-locale"
  : >"$STUB_LOG"
  printf 'LANG=pt_BR.UTF-8\nLANGUAGE=pt_BR:pt:en\n' >"$SETUP_ROOT/etc/default/locale"
  ptbr_set_locale
  assert_not_contains "$(calls)" "update-locale" "no second update-locale"
}

test_locale_accepts_quoted_value() {
  stub locale-gen
  stub update-locale
  mkdir -p "$SETUP_ROOT/etc/default"
  printf 'LANG="pt_BR.UTF-8"\n' >"$SETUP_ROOT/etc/default/locale"
  ptbr_set_locale
  assert_not_contains "$(calls)" "update-locale" "quoted value counts as set"
}

test_locale_ignores_commented_line_and_missing_file() {
  stub locale-gen
  stub update-locale
  mkdir -p "$SETUP_ROOT/etc/default"
  printf '#LANG=pt_BR.UTF-8\n' >"$SETUP_ROOT/etc/default/locale"
  ptbr_set_locale
  assert_contains "$(calls)" "update-locale LANG=pt_BR.UTF-8" "commented line is not set"
  : >"$STUB_LOG"
  rm "$SETUP_ROOT/etc/default/locale"
  ptbr_set_locale
  assert_contains "$(calls)" "update-locale LANG=pt_BR.UTF-8" "missing file is not set"
}

test_timezone_skipped_when_already_set() {
  stub timedatectl 'if [ "$1" = show ]; then echo America/Sao_Paulo; fi'
  ptbr_set_timezone
  assert_not_contains "$(calls)" "set-timezone" "already set"
}

test_timezone_set_when_different() {
  stub timedatectl 'if [ "$1" = show ]; then echo UTC; fi'
  ptbr_set_timezone
  assert_contains "$(calls)" "timedatectl set-timezone America/Sao_Paulo" "set"
}

test_timezone_read_runs_under_lc_all_c_and_failure_falls_through() {
  stub timedatectl 'if [ "$1" = show ]; then printf "LC_ALL=%s\n" "${LC_ALL:-unset}" >"$SB/tz.env"; exit 1; fi'
  ptbr_set_timezone
  assert_eq "LC_ALL=C" "$(cat "$SB/tz.env")" "LC_ALL seen by timedatectl"
  assert_contains "$(calls)" "timedatectl set-timezone America/Sao_Paulo" "set after a failed read"
}

test_keyboard_file_exact_content_and_reconfigure_only_on_change() {
  stub dpkg-reconfigure
  stub udevadm
  ptbr_set_keyboard
  assert_eq 'XKBMODEL="abnt2"
XKBLAYOUT="br"
XKBVARIANT=""
XKBOPTIONS=""
BACKSPACE="guess"' "$(cat "$SETUP_ROOT/etc/default/keyboard")" "file content"
  assert_eq 5 "$(wc -l <"$SETUP_ROOT/etc/default/keyboard" | tr -d ' ')" "five newline-terminated lines"
  assert_contains "$(calls)" "dpkg-reconfigure -f noninteractive keyboard-configuration" "reconfigure"
  assert_contains "$(calls)" "udevadm trigger --subsystem-match=input --action=change" "udev trigger"
  : >"$STUB_LOG"
  ptbr_set_keyboard
  assert_eq "" "$(calls)" "no second reconfigure"
}

test_keyboard_dry_run_changes_nothing() {
  DRY_RUN=1
  stub dpkg-reconfigure
  stub udevadm
  ptbr_set_keyboard
  [ ! -e "$SETUP_ROOT/etc/default/keyboard" ] || _fail "file written in dry-run"
}

test_phase_ptbr_runs_all_steps() {
  stub apt-get
  stub_pkgs_installed
  stub_candidates
  stub_check_language_support ''
  stub locale-gen
  stub update-locale
  stub timedatectl 'if [ "$1" = show ]; then echo UTC; fi'
  stub dpkg-reconfigure
  stub udevadm
  phase_ptbr
  assert_contains "$(calls)" "locale-gen pt_BR.UTF-8" "locale"
  assert_contains "$(calls)" "set-timezone America/Sao_Paulo" "timezone"
  assert_contains "$(calls)" "dpkg-reconfigure" "keyboard"
}
