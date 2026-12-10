# Tests for lib/common.sh, setup.sh and the harness helpers in tests/lib.sh.
# The runner sources this file after sandbox_init, so LOG_FILE picks up SETUP_LOG.

source "$ROOT/lib/common.sh"

test_run_executes_command_when_not_dry_run() {
  run touch "$SB/x"
  assert_status 0 "run created the file" -- test -e "$SB/x"
}

test_run_skips_command_in_dry_run_and_logs_it() {
  DRY_RUN=1
  run touch "$SB/x"
  assert_status 1 "dry-run must not create the file" -- test -e "$SB/x"
  assert_contains "$(cat "$LOG_FILE")" "[dry-run]" "log marks the skipped command"
}

test_write_file_creates_file_with_mode_and_reports_change() {
  write_file /etc/demo.conf 600 <<<'hello'
  assert_eq 600 "$(stat -c %a "$SETUP_ROOT/etc/demo.conf")" "file mode"
  assert_eq hello "$(cat "$SETUP_ROOT/etc/demo.conf")" "file content"
  assert_eq 1 "$LAST_WRITE_CHANGED" "change reported"
}

test_write_file_unchanged_when_content_and_mode_same() {
  local f=$SETUP_ROOT/etc/demo.conf before after
  write_file /etc/demo.conf 600 <<<'hello'
  touch -d '2001-01-01 00:00:00' "$f"
  before=$(stat -c %Y "$f")
  write_file /etc/demo.conf 600 <<<'hello'
  after=$(stat -c %Y "$f")
  assert_eq 0 "$LAST_WRITE_CHANGED" "no change reported"
  assert_eq "$before" "$after" "mtime untouched"
}

test_write_file_dry_run_writes_nothing() {
  DRY_RUN=1
  write_file /etc/demo.conf 600 <<<'hello'
  assert_status 1 "no file in dry-run" -- test -e "$SETUP_ROOT/etc/demo.conf"
  assert_status 1 "no parent directory in dry-run" -- test -e "$SETUP_ROOT/etc"
  assert_eq 1 "$LAST_WRITE_CHANGED" "would-change reported"
}

test_write_file_rewrites_when_content_differs() {
  write_file /etc/demo.conf 644 <<<'one'
  write_file /etc/demo.conf 644 <<<'two'
  assert_eq 1 "$LAST_WRITE_CHANGED" "change reported"
  assert_eq two "$(cat "$SETUP_ROOT/etc/demo.conf")" "new content"
}

test_write_file_rewrites_when_only_mode_differs() {
  write_file /etc/demo.conf 644 <<<'one'
  write_file /etc/demo.conf 600 <<<'one'
  assert_eq 1 "$LAST_WRITE_CHANGED" "change reported"
  assert_eq 600 "$(stat -c %a "$SETUP_ROOT/etc/demo.conf")" "new mode"
}

test_write_file_keeps_trailing_newlines_exactly() {
  write_file /etc/demo.conf 644 < <(printf 'a\n\n')
  assert_eq 3 "$(($(wc -c <"$SETUP_ROOT/etc/demo.conf")))" "byte count"
}

test_remove_path_deletes_below_setup_root() {
  mkdir -p "$SETUP_ROOT/etc/demo.d"
  touch "$SETUP_ROOT/etc/demo.d/f"
  remove_path /etc/demo.d
  assert_status 1 "directory removed" -- test -e "$SETUP_ROOT/etc/demo.d"
}

test_remove_path_refuses_root_and_empty() {
  assert_status 1 "refuses /" -- remove_path /
  assert_status 1 "refuses empty" -- remove_path ""
}

test_run_phases_runs_in_order_and_stops_at_first_failure() {
  local out status=0
  out=$(bash -c '
    set -e
    source "$ROOT/lib/common.sh"
    phase_a() { echo "ran a"; }
    phase_b() { echo "ran b during $CURRENT_PHASE"; return 1; }
    phase_c() { echo "ran c"; }
    run_phases a b c
  ' 2>&1) || status=$?
  assert_eq 1 "$status" "failing phase fails the run"
  assert_contains "$out" "ran a" "first phase ran"
  assert_contains "$out" "ran b during b" "CURRENT_PHASE was b"
  assert_not_contains "$out" "ran c" "third phase never ran"
}

test_run_phases_fails_on_undefined_phase() {
  local out status=0
  out=$(bash -c '
    set -e
    source "$ROOT/lib/common.sh"
    phase_a() { echo "ran a"; }
    phase_c() { echo "ran c"; }
    trap "echo current=\$CURRENT_PHASE" EXIT
    run_phases a missing c
  ' 2>&1) || status=$?
  [ "$status" -ne 0 ] || _fail "undefined phase fails the run" "actual status: $status"
  assert_contains "$out" "ran a" "first phase ran"
  assert_contains "$out" "current=missing" "CURRENT_PHASE was the undefined phase"
  assert_not_contains "$out" "ran c" "phase after the undefined one never ran"
}

test_report_failure_names_the_failed_phase() {
  local err
  err=$(bash -c '
    set -e
    source "$ROOT/lib/common.sh"
    trap report_failure EXIT
    phase_a() { :; }
    phase_b() { return 1; }
    phase_c() { :; }
    run_phases a b c
  ' 2>&1 >/dev/null) || true
  assert_contains "$err" "Phase b failed. Fix the cause and re-run ./setup.sh; finished work is skipped." "failure message"
}

test_report_failure_is_silent_on_a_clean_exit_inside_a_phase() {
  local err
  err=$(bash -c '
    set -e
    source "$ROOT/lib/common.sh"
    trap report_failure EXIT
    phase_a() { exit 0; }
    run_phases a
  ' 2>&1 >/dev/null)
  assert_eq "" "$err" "nothing on stderr"
}

test_note_summary_warns_and_is_printed_at_the_end() {
  local out
  note_summary "retry the fonts later" 2>"$SB/err"
  assert_contains "$(cat "$SB/err")" "retry the fonts later" "warned immediately"
  out=$(print_summary_notes)
  assert_contains "$out" "retry the fonts later" "listed in the summary"
}

test_ask_yes_no_returns_default_without_a_tty() {
  unset SETUP_FORCE_TTY
  assert_status 0 "default y" -- ask_yes_no "Go?" y
  assert_status 1 "default n" -- ask_yes_no "Go?" n
}

test_ask_yes_no_reads_the_answer_on_a_tty() {
  assert_status 0 "yes overrides default n" -- ask_yes_no "Go?" n <<<"y"
  assert_status 1 "no overrides default y" -- ask_yes_no "Go?" y <<<"No"
  assert_status 0 "empty answer takes default y" -- ask_yes_no "Go?" y <<<""
}

test_parse_args_dry_run() {
  parse_args --dry-run
  assert_eq 1 "$DRY_RUN" "DRY_RUN set"
}

test_parse_args_log_sets_log_file() {
  parse_args --log "$SB/other.log"
  assert_eq "$SB/other.log" "$LOG_FILE" "LOG_FILE set"
}

test_parse_args_rejects_unknown_option_and_missing_log_file() {
  assert_status 1 "unknown option" -- parse_args --nope
  assert_status 1 "--log without file" -- parse_args --log
}

test_setup_sh_help_exits_zero() {
  local out
  out=$(bash "$ROOT/setup.sh" --help)
  assert_contains "$out" "--dry-run" "help lists --dry-run"
}

test_setup_sh_requires_root() {
  local err status=0
  stub id 'echo 1000'
  err=$(env -u SETUP_ALLOW_NONROOT bash "$ROOT/setup.sh" --dry-run 2>&1) || status=$?
  assert_eq 1 "$status" "refuses to run"
  assert_contains "$err" "Run with sudo: sudo ./setup.sh" "tells the user how"
}

test_stub_records_arguments_and_runs_body() {
  stub demo 'echo out; exit 3'
  assert_status 3 "body exit code" -- demo a "b c"
  assert_eq "demo a b c" "$(calls)" "call recorded"
}

test_stub_pkgs_installed_reports_only_the_listed_packages() {
  stub_pkgs_installed foo linux-image-1-generic linux-image-2-generic
  assert_eq "install ok installed" "$(dpkg-query -W -f='${Status}' foo)" "listed package"
  assert_status 1 "unlisted package" -- dpkg-query -W -f='${Status}' ghost
  assert_eq "linux-image-1-generic
linux-image-2-generic" "$(dpkg-query -W -f='${Package}\n' 'linux-image-*')" "glob pattern"
}
