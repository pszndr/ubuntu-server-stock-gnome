# Tests for phases/01-preflight.sh.

source "$ROOT/lib/common.sh"
source "$ROOT/lib/apt.sh"
source "$ROOT/phases/01-preflight.sh"

write_os_release() {
  mkdir -p "$SETUP_ROOT/etc"
  printf 'ID=%s\nVERSION_ID="%s"\n' "$1" "$2" >"$SETUP_ROOT/etc/os-release"
}

# fail_output CMD...: runs CMD in a subshell; fails unless it exits non-zero, else prints its stderr.
fail_output() {
  local out rc=0
  out=$( ( "$@" ) 2>&1 ) || rc=$?
  [ "$rc" -ne 0 ] || { _fail "expected a non-zero exit"; return 1; }
  printf '%s' "$out"
}

test_os_check_accepts_ubuntu_26_04() {
  write_os_release ubuntu 26.04
  preflight_check_os
}

test_os_check_accepts_ubuntu_24_04() {
  write_os_release ubuntu 24.04
  preflight_check_os
}

test_os_check_accepts_ubuntu_22_04() {
  write_os_release ubuntu 22.04
  preflight_check_os
}

test_os_check_rejects_23_04() {
  local out
  write_os_release ubuntu 23.04
  out=$(fail_output preflight_check_os)
  assert_contains "$out" "23.04" "odd-year .04 is not an LTS"
  assert_contains "$out" "LTS" "explains the LTS requirement"
}

test_os_check_accepts_unquoted_values() {
  mkdir -p "$SETUP_ROOT/etc"
  printf 'ID=ubuntu\nVERSION_ID=26.04\n' >"$SETUP_ROOT/etc/os-release"
  preflight_check_os
  printf 'ID="ubuntu"\nVERSION_ID="26.04"\n' >"$SETUP_ROOT/etc/os-release"
  preflight_check_os
}

test_os_check_dies_loudly_when_os_release_fails_to_source() {
  local out
  mkdir -p "$SETUP_ROOT/etc"
  printf 'exit 3\nID=ubuntu\nVERSION_ID="26.04"\n' >"$SETUP_ROOT/etc/os-release"
  out=$(fail_output preflight_check_os)
  assert_contains "$out" "os-release" "names the file it cannot parse"
}

test_os_check_rejects_26_10_and_non_ubuntu() {
  local out
  write_os_release ubuntu 26.10
  out=$(fail_output preflight_check_os)
  assert_contains "$out" "26.10" "names the rejected version"
  assert_contains "$out" "LTS" "explains the LTS requirement"
  write_os_release ubuntu 25.04
  out=$(fail_output preflight_check_os)
  assert_contains "$out" "25.04" "odd-year .04 is not an LTS"
  write_os_release debian 12
  out=$(fail_output preflight_check_os)
  assert_contains "$out" "debian" "names the other distribution"
  assert_contains "$out" "Ubuntu" "says which distribution is expected"
}

test_os_check_rejects_missing_os_release() {
  local out
  out=$(fail_output preflight_check_os)
  assert_contains "$out" "os-release" "names the missing file"
}

test_server_base_rejects_ubuntu_desktop_installed() {
  local out
  stub_pkgs_installed ubuntu-desktop-minimal
  out=$(fail_output preflight_check_server_base)
  assert_contains "$out" "This script expects Ubuntu Server" "says what is expected"
}

test_server_base_accepts_plain_server() {
  stub_pkgs_installed openssh-server
  preflight_check_server_base
}

# stub_tty OUTPUT: `tty` prints OUTPUT; "not a tty" makes it fail like the real one.
stub_tty() {
  if [ "$1" = "not a tty" ]; then
    stub tty 'echo "not a tty"; exit 1'
  else
    stub tty "echo $1"
  fi
}

clear_remote_env() {
  unset SSH_CONNECTION SSH_CLIENT SSH_TTY
}

test_console_check_aborts_over_ssh_when_user_declines() {
  local out
  clear_remote_env
  stub_tty /dev/tty1
  export SSH_CONNECTION=x
  out=$(fail_output preflight_check_console <<<"n")
  assert_contains "$out" "SSH" "explains the SSH abort"
}

test_console_check_continues_over_ssh_when_user_accepts() {
  clear_remote_env
  stub_tty /dev/tty1
  export SSH_CONNECTION=x
  preflight_check_console <<<"y" 2>/dev/null
}

test_console_check_treats_ssh_client_or_ssh_tty_as_remote() {
  local out
  clear_remote_env
  stub_tty /dev/tty1
  export SSH_CLIENT=x
  out=$(fail_output preflight_check_console <<<"n")
  assert_contains "$out" "SSH" "SSH_CLIENT"
  clear_remote_env
  export SSH_TTY=/dev/pts/3
  out=$(fail_output preflight_check_console <<<"n")
  assert_contains "$out" "SSH" "SSH_TTY"
}

test_console_check_prompts_on_a_pts_and_aborts_on_no() {
  local out
  clear_remote_env
  stub_tty /dev/pts/0
  out=$(fail_output preflight_check_console <<<"n")
  assert_contains "$out" "SSH, tmux or other remote session" "honest warning"
  assert_contains "$out" "Continue over SSH? The network switch can cut it." "exact prompt"
  assert_contains "$out" "Aborted" "dies on no"
}

test_console_check_continues_on_a_pts_when_user_accepts() {
  clear_remote_env
  stub_tty /dev/pts/0
  preflight_check_console <<<"y" 2>/dev/null
}

test_console_check_does_not_prompt_on_a_real_console() {
  local out
  clear_remote_env
  stub_tty /dev/tty1
  out=$(preflight_check_console 2>&1 </dev/null)
  assert_eq "" "$out" "no warning or prompt"
}

test_console_check_does_not_prompt_without_a_tty() {
  local out
  clear_remote_env
  stub_tty "not a tty"
  out=$(preflight_check_console 2>&1 </dev/null)
  assert_eq "" "$out" "no warning or prompt"
}

test_console_check_passes_on_the_console() {
  clear_remote_env
  stub_tty /dev/tty1
  preflight_check_console
}

test_tty_check_fails_without_tty() {
  local out
  unset SETUP_FORCE_TTY
  out=$(fail_output preflight_check_tty </dev/null)
  assert_contains "$out" "terminal" "says a terminal is needed"
}

test_tty_check_passes_with_tty() {
  preflight_check_tty
}

test_secure_boot_report_warns_when_mokutil_missing() {
  local out
  mkdir "$SB/empty"
  out=$(PATH=$SB/empty preflight_report_secure_boot 2>&1)
  assert_contains "$out" "mokutil" "warns that mokutil is missing"
}

test_secure_boot_report_logs_the_state() {
  stub mokutil 'echo "SecureBoot disabled"'
  preflight_report_secure_boot >/dev/null
  assert_contains "$(calls)" "mokutil --sb-state" "queries the state"
  assert_contains "$(cat "$SETUP_LOG")" "SecureBoot disabled" "logs the state"
}
