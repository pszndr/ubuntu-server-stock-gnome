# Tests for phases/08-networking.sh.

source "$ROOT/lib/common.sh"
source "$ROOT/lib/apt.sh"
source "$ROOT/phases/08-networking.sh"

NM_FILE=/etc/netplan/99-networkmanager.yaml
CF_FILE=/etc/systemd/resolved.conf.d/10-cloudflare.conf
NTP_FILE=/etc/chrony/sources.d/ntp-br.sources
DISPATCHER=/etc/NetworkManager/dispatcher.d/20-chrony-dhcp

# systemctl is-active succeeds only while $SB/nm-active exists.
net_stubs() {
  stub systemctl 'if [ "$1" = is-active ]; then [ -f "$SB/nm-active" ]; fi'
  stub netplan
  stub apt-get
  stub resolvectl
  stub debconf-set-selections 'cat >>"$SB/debconf.in"'
  stub dpkg-reconfigure
  stub_pkgs_installed
  # A function, so a wait loop bounded by $SECONDS advances without really sleeping.
  sleep() { SECONDS=$((SECONDS + $1)); }
  net_have_internet() { return 0; }
}

mode_of() {
  find "$SETUP_ROOT$1" -prune -perm "$2"
}

line_of() {
  calls | grep -n -F -- "$1" | head -n 1 | cut -d: -f1
}

count_of() {
  calls | grep -c -F -- "$1" || true
}

test_renderer_file_written_mode_600_then_generate_then_apply() {
  net_stubs
  networking_switch_renderer >/dev/null 2>&1
  assert_eq "network:
  version: 2
  renderer: NetworkManager" "$(cat "$SETUP_ROOT$NM_FILE")" "renderer yaml"
  [ -n "$(mode_of "$NM_FILE" 600)" ]
  assert_contains "$(calls)" "apt-get install -y network-manager" "NetworkManager installed"
  local generate apply
  generate=$(line_of "netplan generate")
  apply=$(line_of "netplan apply")
  [ -n "$generate" ] && [ -n "$apply" ] && [ "$generate" -lt "$apply" ]
}

test_renderer_rolls_back_when_internet_lost() {
  net_stubs
  net_have_internet() { return 1; }
  NET_WAIT_SECONDS=1
  assert_status 1 "dies after rollback" -- networking_switch_renderer >/dev/null 2>&1
  [ ! -e "$SETUP_ROOT$NM_FILE" ]
  assert_eq 2 "$(count_of "netplan apply")" "apply ran again after rollback"
}

test_renderer_rolls_back_when_netplan_apply_fails() {
  net_stubs
  stub netplan '[ "$1" != apply ]'
  local out rc=0
  out=$(networking_switch_renderer 2>&1) || rc=$?
  [ "$rc" -ne 0 ]
  assert_contains "$out" "rolled back" "rollback message"
  [ ! -e "$SETUP_ROOT$NM_FILE" ]
  assert_eq 2 "$(count_of "netplan apply")" "apply attempted again after rollback"
}

test_renderer_rolls_back_when_netplan_generate_fails() {
  net_stubs
  stub netplan '[ "$1" != generate ]'
  local out rc=0
  out=$(networking_switch_renderer 2>&1) || rc=$?
  [ "$rc" -ne 0 ]
  assert_contains "$out" "rolled back" "rollback message"
  assert_contains "$(calls)" "netplan generate" "generate ran"
  [ ! -e "$SETUP_ROOT$NM_FILE" ]
}

test_renderer_rollback_still_dies_with_message_when_rollback_apply_fails() {
  net_stubs
  stub netplan '[ "$1" != apply ]'
  local out rc=0
  out=$(networking_switch_renderer 2>&1) || rc=$?
  [ "$rc" -ne 0 ]
  assert_contains "$out" "rolled back" "die message survives a failing rollback apply"
  assert_eq 2 "$(count_of "netplan apply")" "rollback apply was attempted"
}

test_renderer_skipped_when_already_active() {
  net_stubs
  mkdir -p "$SETUP_ROOT/etc/netplan"
  : >"$SETUP_ROOT$NM_FILE"
  : >"$SB/nm-active"
  networking_switch_renderer >/dev/null 2>&1
  assert_not_contains "$(calls)" "netplan" "netplan untouched"
  assert_not_contains "$(calls)" "apt-get" "nothing installed"
}

test_renderer_dry_run_does_not_wait_or_die() {
  net_stubs
  net_have_internet() { return 1; }
  DRY_RUN=1
  networking_switch_renderer >/dev/null 2>&1
  [ ! -e "$SETUP_ROOT$NM_FILE" ]
  assert_not_contains "$(calls)" "netplan" "netplan not run"
}

test_dns_dropin_has_exact_content() {
  net_stubs
  dns_apply_cloudflare >/dev/null 2>&1
  assert_eq "[Resolve]
DNS=1.1.1.1 1.0.0.1 2606:4700:4700::1111 2606:4700:4700::1001
Domains=~." "$(cat "$SETUP_ROOT$CF_FILE")" "drop-in content"
  [ -n "$(mode_of "$CF_FILE" 644)" ]
  assert_contains "$(calls)" "systemctl restart systemd-resolved" "resolved restarted"
  assert_contains "$(calls)" "resolvectl query --legend=no archive.ubuntu.com" "lookup ran"
}

test_dns_warns_only_when_resolv_conf_is_not_the_stub() {
  net_stubs
  local out
  out=$(dns_apply_cloudflare 2>&1)
  assert_contains "$out" "does not point to the systemd-resolved stub" "warned"
  [ -f "$SETUP_ROOT$CF_FILE" ]
  mkdir -p "$SETUP_ROOT/etc"
  ln -s /run/systemd/resolve/stub-resolv.conf "$SETUP_ROOT/etc/resolv.conf"
  out=$(dns_apply_cloudflare 2>&1)
  assert_not_contains "$out" "does not point to the systemd-resolved stub" "no warning for the stub"
}

test_dns_dropin_removed_when_test_lookup_fails() {
  net_stubs
  stub resolvectl 'exit 1'
  local rc=0
  dns_apply_cloudflare >/dev/null 2>&1 || rc=$?
  assert_eq 0 "$rc" "does not die"
  [ ! -e "$SETUP_ROOT$CF_FILE" ]
  assert_eq 2 "$(count_of "systemctl restart systemd-resolved")" "resolved restarted twice"
  assert_eq "This network seems to block Cloudflare DNS; the drop-in was removed" "${SUMMARY_NOTES[0]}" "summary note"
}

test_dns_unchanged_second_run_does_not_restart_resolved() {
  net_stubs
  dns_apply_cloudflare >/dev/null 2>&1
  : >"$STUB_LOG"
  dns_apply_cloudflare >/dev/null 2>&1
  assert_not_contains "$(calls)" "systemctl" "no restart"
  assert_not_contains "$(calls)" "resolvectl" "no lookup"
}

test_dns_dry_run_writes_nothing_and_runs_no_lookup() {
  net_stubs
  DRY_RUN=1
  dns_apply_cloudflare >/dev/null 2>&1
  [ ! -e "$SETUP_ROOT$CF_FILE" ]
  assert_not_contains "$(calls)" "resolvectl" "no lookup"
  assert_not_contains "$(calls)" "systemctl" "no restart"
}

test_ntp_sources_file_has_exact_content() {
  net_stubs
  ntp_apply_ntpbr >/dev/null 2>&1
  assert_eq "server a.st1.ntp.br iburst nts
server c.st1.ntp.br iburst nts
server d.st1.ntp.br iburst nts
server e.st1.ntp.br iburst nts
server gps.nu.ntp.br iburst nts
server gps.jd.ntp.br iburst nts
server gps.ce.ntp.br iburst nts
server a.ntp.br iburst
server b.ntp.br iburst
server c.ntp.br iburst" "$(cat "$SETUP_ROOT$NTP_FILE")" "sources"
  [ -n "$(mode_of "$NTP_FILE" 644)" ]
  assert_not_contains "$(cat "$SETUP_ROOT$NTP_FILE")" "b.st1" "blocked NTS-KE server left out"
  assert_contains "$(calls)" "apt-get install -y chrony" "chrony installed"
  assert_contains "$(calls)" "systemctl restart chrony" "chrony restarted"
}

test_ntp_disables_ubuntu_pools_via_debconf_then_reconfigure_when_file_present() {
  net_stubs
  mkdir -p "$SETUP_ROOT/etc/chrony/sources.d"
  : >"$SETUP_ROOT/etc/chrony/sources.d/ubuntu-ntp-pools.sources"
  # Records whether ntp-br.sources already existed when the reconfigure ran.
  stub dpkg-reconfigure "[ ! -e \"\$SETUP_ROOT$NTP_FILE\" ] || touch \"\$SB/written-too-early\""
  ntp_apply_ntpbr >/dev/null 2>&1
  assert_eq "chrony chrony/configure_ubuntu_pools_in_sourcesd boolean false" "$(cat "$SB/debconf.in")" "debconf answer"
  assert_contains "$(calls)" "dpkg-reconfigure -f noninteractive chrony" "reconfigured"
  local set_line reconf_line
  set_line=$(line_of "debconf-set-selections")
  reconf_line=$(line_of "dpkg-reconfigure")
  [ "$set_line" -lt "$reconf_line" ]
  [ ! -e "$SB/written-too-early" ]
}

test_ntp_skips_debconf_when_ubuntu_pools_file_absent() {
  net_stubs
  ntp_apply_ntpbr >/dev/null 2>&1
  assert_not_contains "$(calls)" "debconf-set-selections" "no debconf"
  assert_not_contains "$(calls)" "dpkg-reconfigure" "no reconfigure"
}

test_ntp_shadows_dhcp_dispatcher_script() {
  net_stubs
  ntp_apply_ntpbr >/dev/null 2>&1
  [ -x "$SETUP_ROOT$DISPATCHER" ]
  [ -n "$(mode_of "$DISPATCHER" 755)" ]
  assert_eq "#!/bin/sh
exit 0" "$(cat "$SETUP_ROOT$DISPATCHER")" "dispatcher script"
}

test_ntp_does_not_edit_chrony_conf() {
  net_stubs
  mkdir -p "$SETUP_ROOT/etc/chrony"
  printf 'pool ntp.ubuntu.com\n' >"$SETUP_ROOT/etc/chrony/chrony.conf"
  ntp_apply_ntpbr >/dev/null 2>&1
  assert_eq "pool ntp.ubuntu.com" "$(cat "$SETUP_ROOT/etc/chrony/chrony.conf")" "chrony.conf untouched"
}

test_ntp_second_run_does_not_restart_chrony() {
  net_stubs
  ntp_apply_ntpbr >/dev/null 2>&1
  : >"$STUB_LOG"
  ntp_apply_ntpbr >/dev/null 2>&1
  assert_not_contains "$(calls)" "systemctl restart chrony" "no restart"
}

test_ntp_restarts_chrony_when_only_dispatcher_changed() {
  net_stubs
  ntp_apply_ntpbr >/dev/null 2>&1
  rm "$SETUP_ROOT$DISPATCHER"
  : >"$STUB_LOG"
  ntp_apply_ntpbr >/dev/null 2>&1
  assert_contains "$(calls)" "systemctl restart chrony" "restart after dispatcher rewrite"
}

test_ntp_restarts_chrony_when_dhcp_sources_existed() {
  net_stubs
  ntp_apply_ntpbr >/dev/null 2>&1
  mkdir -p "$SETUP_ROOT/run/chrony-dhcp"
  : >"$STUB_LOG"
  ntp_apply_ntpbr >/dev/null 2>&1
  [ ! -e "$SETUP_ROOT/run/chrony-dhcp" ]
  assert_contains "$(calls)" "systemctl restart chrony" "restart after removing DHCP sources"
}
