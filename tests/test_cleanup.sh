# Tests for phases/04-cleanup.sh.

source "$ROOT/lib/common.sh"
source "$ROOT/lib/apt.sh"
source "$ROOT/phases/04-cleanup.sh"

# fw_stubs [SSHD_OUTPUT [UFW_STATUS_TEXT]]: sshd -T prints SSHD_OUTPUT; ufw status prints
# UFW_STATUS_TEXT (default: inactive) when run in the C locale and a translated text otherwise.
fw_stubs() {
  stub sshd "cat <<'OUT'
${1-port 22}
OUT"
  stub ufw "if [ \"\$1\" = status ]; then
  if [ \"\${LC_ALL:-}\" = C ]; then echo '${2-Status: inactive}'; else echo 'Estado: ativo'; fi
fi"
  stub systemctl
  stub apt-get
  stub_pkgs_installed ufw openssh-server
}

# Makes have_cmd report no binary named $1 whatever the host has installed.
hide_command() {
  HIDDEN_CMD=$1
  have_cmd() {
    [ "$1" != "$HIDDEN_CMD" ] && command -v "$1" >/dev/null 2>&1
  }
}

test_cloud_init_disabled_file_written() {
  cleanup_disable_cloud_init >/dev/null 2>&1
  [ -f "$SETUP_ROOT/etc/cloud/cloud-init.disabled" ]
  assert_eq "" "$(cat "$SETUP_ROOT/etc/cloud/cloud-init.disabled")" "empty content"
  [ -n "$(find "$SETUP_ROOT/etc/cloud/cloud-init.disabled" -prune -perm 644)" ]
}

test_nags_removed_and_motd_news_disabled() {
  stub_pkgs_installed landscape-common
  stub apt-get
  stub systemctl
  cleanup_remove_nags >/dev/null 2>&1
  assert_contains "$(calls)" "apt-get purge -y landscape-common" "landscape purged"
  assert_contains "$(calls)" "systemctl disable --now motd-news.timer" "timer disabled"
  assert_eq "ENABLED=0" "$(cat "$SETUP_ROOT/etc/default/motd-news")" "motd-news off"
  assert_not_contains "$(calls)" "autoremove" "no autoremove"
}

test_firewall_rule_added_before_enable() {
  fw_stubs
  firewall_apply >/dev/null 2>&1
  local allow_line enable_line
  allow_line=$(calls | grep -n '^ufw allow' | tail -n1 | cut -d: -f1)
  enable_line=$(calls | grep -n '^ufw --force enable' | cut -d: -f1)
  [ -n "$allow_line" ] && [ -n "$enable_line" ]
  [ "$allow_line" -lt "$enable_line" ]
  assert_contains "$(calls)" "ufw default deny incoming" "default deny"
  assert_contains "$(calls)" "ufw default allow outgoing" "default allow"
  assert_contains "$(calls)" "systemctl enable ufw" "enabled at boot"
}

test_firewall_uses_openssh_profile_on_port_22() {
  fw_stubs "port 22"
  mkdir -p "$SETUP_ROOT/etc/ufw/applications.d"
  : >"$SETUP_ROOT/etc/ufw/applications.d/openssh-server"
  firewall_apply >/dev/null 2>&1
  assert_contains "$(calls)" "ufw allow OpenSSH" "profile"
  assert_not_contains "$(calls)" "ufw allow 22/tcp" "no port rule"
}

test_firewall_uses_port_rule_on_22_without_profile() {
  fw_stubs "port 22"
  firewall_apply >/dev/null 2>&1
  assert_contains "$(calls)" "ufw allow 22/tcp" "port rule"
  assert_not_contains "$(calls)" "ufw allow OpenSSH" "no profile"
}

test_firewall_uses_port_rule_on_custom_port() {
  fw_stubs "port 2222"
  mkdir -p "$SETUP_ROOT/etc/ufw/applications.d"
  : >"$SETUP_ROOT/etc/ufw/applications.d/openssh-server"
  firewall_apply >/dev/null 2>&1
  assert_contains "$(calls)" "ufw allow 2222/tcp" "custom port"
  assert_not_contains "$(calls)" "ufw allow OpenSSH" "no profile"
}

test_firewall_allows_every_port_when_sshd_reports_several() {
  fw_stubs $'port 22\nport 2222\nport 2222\nlistenaddress 0.0.0.0\nport abc\npermitrootlogin no\nport 443'
  firewall_apply >/dev/null 2>&1
  assert_eq $'ufw allow 22/tcp\nufw allow 2222/tcp\nufw allow 443/tcp' "$(calls | grep '^ufw allow')" "each port once, in order"
}

test_firewall_ssh_ports_prints_one_port_per_line() {
  fw_stubs $'port 22\nport 2222\nport 22'
  assert_eq $'22\n2222' "$(firewall_ssh_ports 2>/dev/null)" "de-duplicated"
  assert_contains "$(calls)" "sshd -T" "reads the effective config"
}

test_firewall_falls_back_to_22_when_sshd_is_missing_or_fails() {
  local out
  fw_stubs
  hide_command sshd
  out=$(firewall_apply 2>&1)
  assert_contains "$out" "warning:" "warns when sshd is missing"
  assert_contains "$(calls)" "ufw allow 22/tcp" "rule for 22"
  assert_contains "$(calls)" "ufw --force enable" "still enabled"
  assert_not_contains "$(calls)" "sshd" "sshd never called"

  : >"$STUB_LOG"
  unset -f have_cmd
  source "$ROOT/lib/common.sh"
  fw_stubs
  stub sshd 'echo "port 2222"; exit 1'
  out=$(firewall_apply 2>&1)
  assert_contains "$out" "warning:" "warns when sshd fails"
  assert_contains "$(calls)" "ufw allow 22/tcp" "rule for 22"
  assert_not_contains "$(calls)" "2222" "partial output ignored"
  assert_contains "$(calls)" "ufw --force enable" "still enabled"
}

test_firewall_fallback_leaves_a_summary_note_with_the_manual_rule() {
  fw_stubs "permitrootlogin no"
  SUMMARY_NOTES=()
  firewall_apply >/dev/null 2>&1
  assert_eq 1 "${#SUMMARY_NOTES[@]}" "one summary note"
  assert_contains "${SUMMARY_NOTES[0]}" "sudo ufw allow PORT/tcp" "how to add the rule"
  assert_contains "${SUMMARY_NOTES[0]}" "custom port" "explains the risk"
  SUMMARY_NOTES=()
  fw_stubs "port 2222"
  firewall_apply >/dev/null 2>&1
  assert_eq 0 "${#SUMMARY_NOTES[@]}" "no note when a port is reported"
}

test_firewall_falls_back_to_22_when_sshd_prints_no_port() {
  local out
  fw_stubs "permitrootlogin no"
  out=$(firewall_apply 2>&1)
  assert_contains "$out" "warning:" "warns"
  assert_contains "$(calls)" "ufw allow 22/tcp" "rule for 22"
}

test_firewall_leaves_policy_alone_when_already_active() {
  fw_stubs "port 2222" "Status: active"
  firewall_apply >/dev/null 2>&1
  assert_contains "$(calls)" "ufw allow 2222/tcp" "rule still added"
  assert_not_contains "$(calls)" "ufw default" "no policy change"
  assert_not_contains "$(calls)" "ufw --force enable" "no enable"
  assert_contains "$(calls)" "systemctl enable ufw" "enabled at boot"
}

test_firewall_detects_active_firewall_in_c_locale_only() {
  fw_stubs "port 22" "Status: active"
  LC_ALL=pt_BR.UTF-8 firewall_apply >/dev/null 2>&1
  assert_not_contains "$(calls)" "ufw default" "translated output not mistaken for inactive"
}

test_firewall_never_resets() {
  fw_stubs
  firewall_apply >/dev/null 2>&1
  assert_not_contains "$(calls)" "ufw reset" "no reset"
  assert_not_contains "$(calls)" "autoremove" "no autoremove"
}

test_firewall_installs_ufw_when_missing() {
  fw_stubs
  stub_pkgs_installed openssh-server
  firewall_apply >/dev/null 2>&1
  assert_contains "$(calls)" "apt-get install -y ufw" "ufw installed"
  assert_eq "apt-get install -y ufw" "$(calls | grep -e '^apt-get' -e '^ufw' | sed -n '1p')" "before any ufw call"
}

test_firewall_dry_run_makes_no_mutating_ufw_call() {
  fw_stubs
  DRY_RUN=1
  firewall_apply >/dev/null 2>&1
  assert_not_contains "$(calls)" "ufw allow" "no allow"
  assert_not_contains "$(calls)" "ufw default" "no default"
  assert_not_contains "$(calls)" "ufw --force enable" "no enable"
  assert_not_contains "$(calls)" "systemctl" "no systemctl"
}

test_firewall_dry_run_survives_ufw_not_installed_yet() {
  fw_stubs
  stub_pkgs_installed openssh-server
  hide_command ufw
  DRY_RUN=1
  firewall_apply >/dev/null 2>&1
  assert_eq "" "$(calls | grep -e '^ufw' -e '^apt-get' -e '^systemctl')" "no ufw, apt-get or systemctl call"
}

test_firewall_notes_summary_when_openssh_server_missing() {
  fw_stubs
  stub_pkgs_installed ufw
  firewall_apply >/dev/null 2>&1
  assert_contains "${SUMMARY_NOTES[*]}" "ufw allows SSH but openssh-server is not installed" "noted"
  assert_contains "$(calls)" "ufw allow 22/tcp" "rule still added"
}

test_firewall_no_summary_note_when_openssh_server_installed() {
  fw_stubs
  firewall_apply >/dev/null 2>&1
  assert_eq 0 "${#SUMMARY_NOTES[@]}" "no note"
}

test_phase_cleanup_runs_cleanup_then_firewall() {
  local order=()
  cleanup_disable_cloud_init() { order+=(cloud); }
  cleanup_remove_nags() { order+=(nags); }
  firewall_apply() { order+=(firewall); }
  phase_cleanup
  assert_eq "cloud nags firewall" "${order[*]}" "order"
}
