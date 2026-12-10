# Connectivity check and the Wi-Fi flow (netplan only; Server ships no nmcli).
# Sourced by setup.sh and the tests; it only defines things.

NET_WIFI_NETPLAN=/etc/netplan/90-setup-wifi.yaml
_NET_SSID=
_NET_HIDDEN=0
# State of this run's changes to $NET_WIFI_NETPLAN, so a failed flow can undo them.
_NET_PREV_EXISTS=0
_NET_PREV_CONTENT=
_NET_WROTE=0
_NET_APPLIED=0

# DNS resolves and HTTPS reaches the Ubuntu archive; link-up alone proves nothing.
net_have_internet() {
  getent hosts archive.ubuntu.com >/dev/null 2>&1 || return 1
  curl -fsI --max-time 8 https://archive.ubuntu.com/ubuntu/dists/ >/dev/null 2>&1 || return 1
}

net_wifi_iface() {
  local dir
  for dir in "$(path /sys/class/net)"/*/wireless; do
    if [ -d "$dir" ]; then
      dir=${dir%/wireless}
      printf '%s\n' "${dir##*/}"
      return 0
    fi
  done
  return 0
}

# netplan cannot bring up Wi-Fi without wpa_supplicant.
net_wifi_supported() {
  have_cmd wpa_supplicant
}

net_ethernet_has_link() {
  local file value
  for file in "$(path /sys/class/net)"/e*/carrier; do
    value=
    if [ -r "$file" ]; then
      IFS= read -r value <"$file" 2>/dev/null || true
    fi
    if [ "$value" = 1 ]; then
      return 0
    fi
  done
  return 1
}

# net_wifi_scan IFACE: unique SSIDs, strongest signal first.
net_wifi_scan() {
  local iface=$1 out ssid
  have_cmd iw || return 1
  if ! run ip link set "$iface" up; then
    warn "Cannot bring $iface up. If Wi-Fi is blocked, run: rfkill unblock wifi"
    return 1
  fi
  out=$(LC_ALL=C iw dev "$iface" scan) || return 1
  # iw escapes SSIDs as \xNN and \\; printf %b below decodes them. Hidden networks
  # (empty or all-NUL SSID) and SSIDs with control characters are dropped.
  LC_ALL=C awk '
    function flush() {
      if (have && ssid !~ /^(\\x00)*$/ && ssid !~ /\\x[01][0-9a-fA-F]/ && ssid !~ /\\x7[fF]/ &&
          (!(ssid in best) || sig + 0 > best[ssid] + 0)) {
        best[ssid] = sig
      }
      have = 0; sig = -1000; ssid = ""
    }
    /^BSS / { flush() }
    /^[ \t]*signal:/ { sig = $2 }
    /^[ \t]*SSID:/ { sub(/^[ \t]*SSID: ?/, ""); ssid = $0; have = 1 }
    END { flush(); for (s in best) printf "%s\t%s\n", best[s], s }
  ' <<<"$out" | LC_ALL=C sort -t "$(printf '\t')" -k1,1nr -k2 |
    while IFS=$'\t' read -r _ ssid; do
      printf '%b\n' "$ssid"
    done
}

# yaml_dq STRING: STRING as a YAML double-quoted scalar.
yaml_dq() {
  local s=$1 out= c ord i
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  for ((i = 0; i < ${#s}; i++)); do
    c=${s:i:1}
    case $c in
      $'\n') out+='\n' ;;
      $'\t') out+='\t' ;;
      $'\r') out+='\r' ;;
      *)
        printf -v ord '%d' "'$c"
        if [ "$ord" -lt 32 ] || [ "$ord" -eq 127 ]; then
          printf -v c '\\x%02x' "$ord"
        fi
        out+=$c
        ;;
    esac
  done
  printf '"%s"\n' "$out"
}

# net_wifi_write_netplan IFACE SSID PASSWORD HIDDEN (0 or 1). The password reaches
# write_file only through stdin, so it is never logged.
net_wifi_write_netplan() {
  local iface=$1 ssid password hidden=$4 hidden_line=
  ssid=$(yaml_dq "$2")
  password=$(yaml_dq "$3")
  if [ "$hidden" = 1 ]; then
    hidden_line=$'\n          hidden: true'
  fi
  write_file "$NET_WIFI_NETPLAN" 600 <<EOF
network:
  version: 2
  wifis:
    $iface:
      dhcp4: true
      access-points:
        $ssid:
          password: $password$hidden_line
EOF
}

# Remember the file as it was before this flow touches it. The sentinel keeps trailing newlines.
_net_remember_netplan() {
  local target
  target=$(path "$NET_WIFI_NETPLAN")
  _NET_WROTE=0
  _NET_APPLIED=0
  _NET_PREV_EXISTS=0
  _NET_PREV_CONTENT=
  if [ -f "$target" ]; then
    _NET_PREV_EXISTS=1
    _NET_PREV_CONTENT=$(cat "$target"; printf x)
    _NET_PREV_CONTENT=${_NET_PREV_CONTENT%x}
  fi
}

# Undo what this flow wrote when it ends without internet: a wrong network must not
# be retried at boot. Re-apply only if the failed config had been applied.
_net_rollback_netplan() {
  if [ "$_NET_WROTE" != 1 ]; then
    return 0
  fi
  _NET_WROTE=0
  if [ "$_NET_PREV_EXISTS" = 1 ]; then
    printf '%s' "$_NET_PREV_CONTENT" | write_file "$NET_WIFI_NETPLAN" 600
  else
    remove_path "$NET_WIFI_NETPLAN"
  fi
  _NET_PREV_CONTENT=
  if [ "$_NET_APPLIED" = 1 ]; then
    _NET_APPLIED=0
    run netplan apply || warn "netplan apply failed while undoing the Wi-Fi change."
  fi
}

net_cancel() {
  _net_rollback_netplan
  die "Cancelled. Connect to Wi-Fi or Ethernet, then re-run ./setup.sh"
}

# _net_prompt TEXT: reads into REPLY; q or end of input cancels.
_net_prompt() {
  printf '%s' "$1" >&2
  if ! IFS= read -r REPLY; then
    printf '\n' >&2
    net_cancel
  fi
  if [ "$REPLY" = q ]; then
    net_cancel
  fi
}

# _net_pick_ssid IFACE: sets _NET_SSID and _NET_HIDDEN.
_net_pick_ssid() {
  local iface=$1 out i
  local -a ssids
  while true; do
    ssids=()
    if out=$(net_wifi_scan "$iface"); then
      if [ -n "$out" ]; then
        mapfile -t ssids <<<"$out"
      fi
      if [ "${#ssids[@]}" -eq 0 ]; then
        info "No Wi-Fi networks found."
      else
        info "Wi-Fi networks, strongest first:"
        for i in "${!ssids[@]}"; do
          info "  $((i + 1))) ${ssids[i]}"
        done
      fi
      _net_prompt "Number to connect, h for a hidden network, r to rescan, q to cancel: "
      case $REPLY in
        r) ;;
        h)
          _net_prompt "Hidden network name (q to cancel): "
          if [ -n "$REPLY" ]; then
            _NET_SSID=$REPLY
            _NET_HIDDEN=1
            return 0
          fi
          warn "The name cannot be empty."
          ;;
        *)
          if [[ $REPLY =~ ^[0-9]+$ ]] && [ "$((10#$REPLY))" -ge 1 ] && [ "$((10#$REPLY))" -le "${#ssids[@]}" ]; then
            _NET_SSID=${ssids[10#$REPLY - 1]}
            _NET_HIDDEN=0
            return 0
          fi
          warn "Not a valid choice."
          ;;
      esac
    else
      warn "Cannot scan for Wi-Fi networks."
      _net_prompt "Network name (q to cancel): "
      if [ -n "$REPLY" ]; then
        _NET_SSID=$REPLY
        _NET_HIDDEN=1
        return 0
      fi
      warn "The name cannot be empty."
    fi
  done
}

# Silent read: never echoed, never logged. End of input cancels.
_net_read_password() {
  while true; do
    printf 'Password for "%s" (not shown; end of input cancels): ' "$_NET_SSID" >&2
    if ! IFS= read -rs REPLY; then
      printf '\n' >&2
      net_cancel
    fi
    printf '\n' >&2
    if [ -z "$REPLY" ]; then
      warn "The password cannot be empty."
    elif [[ $REPLY =~ ^[0-9a-fA-F]{64}$ ]] || { [ "${#REPLY}" -ge 8 ] && [ "${#REPLY}" -le 63 ]; }; then
      return 0
    else
      warn "A Wi-Fi password has 8 to 63 characters (or 64 hex digits for a raw key)."
    fi
  done
}

# Up to 20 s of wall-clock time for the link to come up and DHCP to answer.
_net_wait_for_internet() {
  local deadline=$((SECONDS + 20))
  while true; do
    if net_have_internet; then
      return 0
    fi
    if [ "$SECONDS" -ge "$deadline" ]; then
      return 1
    fi
    sleep 2
  done
}

net_wifi_flow() {
  local iface password
  iface=$(net_wifi_iface)
  [ -n "$iface" ] || die "No Wi-Fi interface found. Plug in Ethernet or USB tethering and re-run ./setup.sh"
  _net_remember_netplan
  while true; do
    _net_pick_ssid "$iface"
    _net_read_password
    password=$REPLY
    REPLY=
    _NET_WROTE=1
    net_wifi_write_netplan "$iface" "$_NET_SSID" "$password" "$_NET_HIDDEN"
    password=
    info "Connecting to \"$_NET_SSID\"..."
    _NET_APPLIED=1
    if run netplan apply && _net_wait_for_internet; then
      info "Connected."
      return 0
    fi
    warn "No internet through \"$_NET_SSID\". Check the name and password, then try again."
  done
}

net_ensure_internet() {
  local ethernet=0
  if net_have_internet; then
    return 0
  fi
  info "No internet access detected."
  if net_ethernet_has_link; then
    ethernet=1
    info "Ethernet is up but there is no internet access. Check the router and DHCP."
  fi
  if [ "$DRY_RUN" = 1 ]; then
    if net_wifi_supported; then
      info "[dry-run] Would scan for Wi-Fi networks, ask for a network and password, write $NET_WIFI_NETPLAN, run netplan apply and wait for internet."
    else
      info "[dry-run] Would stop: no internet and no wpa_supplicant (Wi-Fi support is missing)."
    fi
    return 0
  fi
  if ! net_wifi_supported; then
    die "No internet, and this install has no Wi-Fi support (wpasupplicant is missing). Plug in Ethernet or USB tethering and re-run ./setup.sh. Next time, configure Wi-Fi in the Ubuntu installer: it then installs wpasupplicant."
  fi
  if [ "$ethernet" = 1 ] && ! ask_yes_no "Set up Wi-Fi instead?" y; then
    net_cancel
  fi
  net_wifi_flow
}
