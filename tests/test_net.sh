# Tests for lib/net.sh.

source "$ROOT/lib/common.sh"
source "$ROOT/lib/net.sh"

NETPLAN_FILE() { path /etc/netplan/90-setup-wifi.yaml; }

# Stubs for everything that could touch the network. Offline until $SB/online exists;
# `netplan apply` brings the stub network up.
net_stubs() {
  stub getent
  stub curl '[ -f "$SB/online" ]'
  stub ip
  stub netplan 'touch "$SB/online"'
  # A function, so a wait loop bounded by $SECONDS advances without really sleeping.
  sleep() { SECONDS=$((SECONDS + $1)); }
  stub wpa_supplicant
  stub iw 'printf "%s" "$LC_ALL" >"$SB/iw.locale"; cat "$SB/iw.out"'
  mkdir -p "$SETUP_ROOT/sys/class/net/wlan0/wireless"
  write_iw_fixture
}

write_iw_fixture() {
  {
    printf 'BSS aa:aa:aa:aa:aa:01(on wlan0)\n\tfreq: 2412\n\tsignal: -70.00 dBm\n\tSSID: Cafe\n'
    printf 'BSS aa:aa:aa:aa:aa:02(on wlan0) -- associated\n\tsignal: -40.00 dBm\n\tSSID: Home Net\n'
    printf 'BSS aa:aa:aa:aa:aa:03(on wlan0)\n\tsignal: -55.00 dBm\n\tSSID: \n'
    printf 'BSS aa:aa:aa:aa:aa:04(on wlan0)\n\tsignal: -50.00 dBm\n\tSSID: Cafe\n'
    printf 'BSS aa:aa:aa:aa:aa:05(on wlan0)\n\tsignal: -60.00 dBm\n\tSSID: \\x00\\x00\\x00\n'
  } >"$SB/iw.out"
}

# fail_output CMD...: runs CMD in a subshell; fails unless it exits non-zero, else prints stdout and stderr.
fail_output() {
  local out rc=0
  out=$( ( "$@" ) 2>&1 ) || rc=$?
  [ "$rc" -ne 0 ] || { _fail "expected a non-zero exit"; return 1; }
  printf '%s' "$out"
}

# restricted CMD...: runs CMD with only the sandbox stubs on PATH, so host tools cannot leak in.
restricted() {
  local PATH=$SB/bin
  "$@"
}

test_have_internet_false_when_dns_fails() {
  stub getent 'exit 2'
  stub curl
  assert_status 1 "no DNS means no internet" -- net_have_internet
  assert_not_contains "$(calls)" "curl" "curl is not tried without DNS"
}

test_have_internet_true_when_dns_and_https_work() {
  stub getent
  stub curl
  net_have_internet
  assert_contains "$(calls)" "getent hosts archive.ubuntu.com" "resolves the archive"
  assert_contains "$(calls)" "curl -fsI --max-time 8 https://archive.ubuntu.com/ubuntu/dists/" "requests the archive over HTTPS"
}

test_have_internet_false_when_https_fails() {
  stub getent
  stub curl 'exit 22'
  assert_status 1 "failed HTTPS means no internet" -- net_have_internet
}

test_wifi_iface_found_from_sysfs() {
  mkdir -p "$SETUP_ROOT/sys/class/net/eth0" "$SETUP_ROOT/sys/class/net/wlan0/wireless"
  assert_eq wlan0 "$(net_wifi_iface)" "wireless interface"
}

test_wifi_iface_empty_without_wireless() {
  mkdir -p "$SETUP_ROOT/sys/class/net/eth0"
  assert_eq "" "$(net_wifi_iface)" "no wireless interface"
}

test_ethernet_link_follows_carrier() {
  mkdir -p "$SETUP_ROOT/sys/class/net/enp3s0" "$SETUP_ROOT/sys/class/net/wlan0"
  printf '0\n' >"$SETUP_ROOT/sys/class/net/enp3s0/carrier"
  printf '1\n' >"$SETUP_ROOT/sys/class/net/wlan0/carrier"
  assert_status 1 "carrier 0 and a non-ethernet interface" -- net_ethernet_has_link
  printf '1\n' >"$SETUP_ROOT/sys/class/net/enp3s0/carrier"
  net_ethernet_has_link
}

test_wifi_scan_lists_unique_ssids_strongest_first() {
  net_stubs
  assert_eq $'Home Net\nCafe' "$(net_wifi_scan wlan0)" "unique SSIDs, strongest first, hidden dropped"
  assert_contains "$(calls)" "ip link set wlan0 up" "brings the interface up"
  assert_eq C "$(cat "$SB/iw.locale")" "iw output is parsed under the C locale"
}

test_wifi_scan_decodes_iw_escapes() {
  net_stubs
  printf 'BSS aa:aa:aa:aa:aa:01(on wlan0)\n\tsignal: -40.00 dBm\n\tSSID: a\\x20\\\\b\\xc3\\xa7\n' >"$SB/iw.out"
  assert_eq 'a \bç' "$(net_wifi_scan wlan0)" "iw escapes are decoded"
}

test_wifi_scan_fails_without_iw() {
  stub ip
  assert_status 1 "no scanner" -- restricted net_wifi_scan wlan0
}

test_yaml_dq_escapes_quotes_and_backslashes() {
  assert_eq '"a\"b\\c"' "$(yaml_dq 'a"b\c')" "quotes and backslashes"
  assert_eq '"p#ss: word"' "$(yaml_dq 'p#ss: word')" "YAML specials stay literal inside quotes"
  assert_eq '" lead "' "$(yaml_dq ' lead ')" "keeps surrounding spaces"
  assert_eq '"ção"' "$(yaml_dq 'ção')" "non-ASCII passes through"
  assert_eq '"a\nb\tc\x01"' "$(yaml_dq $'a\nb\tc\001')" "control characters are escaped"
}

test_write_netplan_has_mode_600_and_exact_values() {
  local file
  net_wifi_write_netplan wlan0 'My "Net": #1' 'p\w"d' 0
  file=$(NETPLAN_FILE)
  [ -n "$(find "$file" -prune -perm 600)" ] || _fail "netplan file is not mode 600"
  assert_contains "$(cat "$file")" '"My \"Net\": #1":' "SSID key"
  assert_contains "$(cat "$file")" 'password: "p\\w\"d"' "password"
  assert_contains "$(cat "$file")" 'dhcp4: true' "DHCP"
  if python3 -c 'import yaml' 2>/dev/null; then
    SSID='My "Net": #1' PASS='p\w"d' python3 - "$file" <<'EOF'
import os, sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
ap = d["network"]["wifis"]["wlan0"]["access-points"]
assert list(ap) == [os.environ["SSID"]], ap
assert ap[os.environ["SSID"]]["password"] == os.environ["PASS"], ap
assert d["network"]["wifis"]["wlan0"]["dhcp4"] is True
EOF
  fi
}

test_write_netplan_marks_hidden_networks() {
  local file
  file=$(NETPLAN_FILE)
  net_wifi_write_netplan wlan0 Net secret1234 1
  assert_contains "$(cat "$file")" "hidden: true" "hidden flag"
  net_wifi_write_netplan wlan0 Net secret1234 0
  assert_not_contains "$(cat "$file")" "hidden" "no hidden flag for visible networks"
  if python3 -c 'import yaml' 2>/dev/null; then
    net_wifi_write_netplan wlan0 Net secret1234 1
    python3 - "$file" <<'EOF'
import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
assert d["network"]["wifis"]["wlan0"]["access-points"]["Net"]["hidden"] is True
EOF
  fi
}

test_ensure_internet_is_noop_when_online() {
  net_stubs
  touch "$SB/online"
  net_ensure_internet
  assert_not_contains "$(calls)" "netplan" "no netplan call when online"
}

test_ensure_internet_runs_wifi_flow_when_offline_and_no_ethernet() {
  local out count
  net_stubs
  out=$(net_ensure_internet 2>&1 <<<$'1\nhunter2-pass') || _fail "flow failed" "$out"
  assert_contains "$out" "1) Home Net" "lists the scanned SSIDs"
  assert_contains "$out" "Connected." "reports success"
  assert_not_contains "$out" "hunter2-pass" "the password is not shown"
  assert_not_contains "$(cat "$SETUP_LOG")" "hunter2-pass" "the password is not logged"
  count=$(grep -c '^netplan apply$' "$STUB_LOG")
  assert_eq 1 "$count" "netplan apply runs once"
  assert_contains "$(cat "$(NETPLAN_FILE)")" '"Home Net":' "writes the chosen SSID"
  assert_contains "$(cat "$(NETPLAN_FILE)")" 'password: "hunter2-pass"' "writes the password"
  assert_not_contains "$(cat "$(NETPLAN_FILE)")" "hidden" "listed network is not hidden"
}

test_wifi_flow_retries_after_a_wrong_password() {
  local out count
  net_stubs
  stub netplan 'n=$(grep -c "^netplan apply$" "$STUB_LOG"); [ "$n" -lt 2 ] || touch "$SB/online"'
  out=$(net_wifi_flow 2>&1 <<<$'1\nwrong-pass\n2\nright-pass') || _fail "flow failed" "$out"
  count=$(grep -c '^netplan apply$' "$STUB_LOG")
  assert_eq 2 "$count" "one apply per attempt"
  assert_contains "$out" "try again" "tells the user to retry"
  assert_contains "$(cat "$(NETPLAN_FILE)")" 'password: "right-pass"' "second attempt wins"
}

test_wifi_flow_hidden_network_is_typed_and_flagged() {
  net_stubs
  net_wifi_flow >/dev/null 2>&1 <<<$'h\nSecret AP\nlong-password'
  assert_contains "$(cat "$(NETPLAN_FILE)")" '"Secret AP":' "typed SSID"
  assert_contains "$(cat "$(NETPLAN_FILE)")" "hidden: true" "flagged hidden"
}

test_wifi_flow_types_the_name_when_the_scan_fails() {
  net_stubs
  stub iw 'exit 1'
  net_wifi_flow >/dev/null 2>&1 <<<$'Typed AP\nlong-password'
  assert_contains "$(cat "$(NETPLAN_FILE)")" '"Typed AP":' "typed SSID"
  assert_contains "$(cat "$(NETPLAN_FILE)")" "hidden: true" "flagged hidden"
}

test_ensure_internet_mentions_ethernet_when_link_up_but_offline() {
  local out
  net_stubs
  mkdir -p "$SETUP_ROOT/sys/class/net/enp3s0"
  printf '1\n' >"$SETUP_ROOT/sys/class/net/enp3s0/carrier"
  out=$(fail_output net_ensure_internet <<<n)
  assert_contains "$out" "Ethernet is up but there is no internet" "explains the Ethernet state"
  assert_contains "$out" "Set up Wi-Fi instead?" "offers the Wi-Fi flow"
  assert_contains "$out" "re-run ./setup.sh" "declining stops with instructions"
  assert_not_contains "$(calls)" "netplan" "declined: nothing applied"
}

test_ensure_internet_dies_with_ethernet_hint_when_wpa_supplicant_missing() {
  local out
  net_stubs
  rm "$SB/bin/wpa_supplicant"
  out=$(fail_output restricted net_ensure_internet)
  assert_contains "$out" "wpasupplicant" "names the missing package"
  assert_contains "$out" "Ethernet" "suggests Ethernet"
  assert_not_contains "$(calls)" "netplan" "no netplan call"
  [ ! -e "$(NETPLAN_FILE)" ] || _fail "a netplan file was written"
}

test_ensure_internet_dry_run_when_offline_writes_nothing() {
  local out
  net_stubs
  DRY_RUN=1
  out=$(net_ensure_internet 2>&1) || _fail "dry-run must return 0" "$out"
  assert_contains "$out" "[dry-run] Would scan for Wi-Fi" "describes the flow"
  assert_not_contains "$(calls)" "netplan" "no netplan call"
  assert_not_contains "$(calls)" "ip link" "no link change"
  [ ! -e "$(NETPLAN_FILE)" ] || _fail "a netplan file was written"
}

test_ensure_internet_dry_run_without_wpa_supplicant_says_it_would_stop() {
  local out
  net_stubs
  rm "$SB/bin/wpa_supplicant"
  DRY_RUN=1
  out=$(restricted net_ensure_internet 2>&1) || _fail "dry-run must return 0" "$out"
  assert_contains "$out" "Would stop" "says it would stop"
  assert_contains "$out" "wpa_supplicant" "names the cause"
}

test_wifi_flow_cancel_dies_with_instructions() {
  local out
  net_stubs
  out=$(fail_output net_wifi_flow <<<q)
  assert_contains "$out" "re-run ./setup.sh" "cancel explains how to continue"
  assert_not_contains "$(calls)" "netplan" "nothing applied"
}

test_wifi_flow_end_of_input_cancels() {
  local out
  net_stubs
  out=$(fail_output net_wifi_flow </dev/null)
  assert_contains "$out" "re-run ./setup.sh" "EOF at the menu cancels"
  out=$(fail_output net_wifi_flow <<<1)
  assert_contains "$out" "re-run ./setup.sh" "EOF at the password cancels"
  assert_not_contains "$(calls)" "netplan" "nothing applied"
}

test_wifi_flow_dies_without_a_wireless_interface() {
  local out
  net_stubs
  rm -r "$SETUP_ROOT/sys/class/net/wlan0"
  out=$(fail_output net_wifi_flow </dev/null)
  assert_contains "$out" "No Wi-Fi interface" "explains the problem"
}

test_wifi_flow_cancel_removes_the_netplan_file_it_wrote() {
  local out count
  net_stubs
  stub netplan
  out=$(fail_output net_wifi_flow <<<$'1\nwrong-pass\nq')
  assert_contains "$out" "re-run ./setup.sh" "cancel explains how to continue"
  [ ! -e "$(NETPLAN_FILE)" ] || _fail "the failed netplan file was left behind"
  count=$(grep -c '^netplan apply$' "$STUB_LOG")
  assert_eq 2 "$count" "the failed config is applied, then the cleanup re-applies"
  assert_not_contains "$out" "wrong-pass" "the password is not shown"
  assert_not_contains "$(cat "$SETUP_LOG")" "wrong-pass" "the password is not logged"
}

test_wifi_flow_cancel_restores_a_preexisting_netplan_file() {
  local file before after count
  net_stubs
  stub netplan
  file=$(NETPLAN_FILE)
  mkdir -p "${file%/*}"
  printf 'network:\n  version: 2\n# old\n\n' >"$file"
  chmod 600 "$file"
  before=$(cat "$file"; printf x)
  fail_output net_wifi_flow <<<$'1\nwrong-pass\nq' >/dev/null
  after=$(cat "$file"; printf x)
  assert_eq "$before" "$after" "the previous file content is restored"
  [ -n "$(find "$file" -prune -perm 600)" ] || _fail "restored file is not mode 600"
  count=$(grep -c '^netplan apply$' "$STUB_LOG")
  assert_eq 2 "$count" "the cleanup re-applies the restored config"
}

test_wifi_flow_cancel_before_writing_leaves_everything_alone() {
  local file
  net_stubs
  file=$(NETPLAN_FILE)
  mkdir -p "${file%/*}"
  printf 'old\n' >"$file"
  fail_output net_wifi_flow <<<q >/dev/null
  assert_eq old "$(cat "$file")" "an untouched file stays"
  assert_not_contains "$(calls)" "netplan" "nothing applied"
}

test_wifi_flow_success_keeps_the_netplan_file() {
  net_stubs
  net_wifi_flow >/dev/null 2>&1 <<<$'1\nright-pass'
  assert_contains "$(cat "$(NETPLAN_FILE)")" 'password: "right-pass"' "the working config stays"
}

test_wifi_flow_rejects_short_password_without_writing() {
  local out
  net_stubs
  out=$(fail_output net_wifi_flow <<<$'1\nshort\n'"$(printf 'x%.0s' $(seq 64))"$'\nq')
  assert_contains "$out" "8 to 63" "explains the length rule"
  assert_not_contains "$(calls)" "netplan" "nothing applied"
  [ ! -e "$(NETPLAN_FILE)" ] || _fail "an invalid password was written"
}

test_wifi_flow_accepts_64_hex_psk() {
  local psk
  net_stubs
  psk=$(printf 'ab%.0s' $(seq 32))
  net_wifi_flow >/dev/null 2>&1 <<<$'1\n'"$psk"
  assert_contains "$(cat "$(NETPLAN_FILE)")" "password: \"$psk\"" "raw PSK is written"
}

test_wifi_wait_is_bounded_by_time() {
  local checks=0 rc=0
  net_have_internet() { checks=$((checks + 1)); SECONDS=$((SECONDS + 8)); return 1; }
  _net_wait_for_internet || rc=$?
  assert_eq 1 "$rc" "gives up"
  [ "$checks" -le 4 ] || _fail "stopped by iteration count, not time: $checks checks of 8 s each"
  [ "$checks" -ge 3 ] || _fail "gave up too early: $checks checks"
}
