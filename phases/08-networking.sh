# Phase 08: NetworkManager as the renderer, Cloudflare DNS through systemd-resolved,
# and chrony with the ntp.br servers.

NETWORKING_NM_NETPLAN=/etc/netplan/99-networkmanager.yaml

# Up to NET_WAIT_SECONDS (default 30) of wall-clock time; one net_have_internet call can itself take long.
_networking_wait_for_internet() {
  local deadline=$((SECONDS + ${NET_WAIT_SECONDS:-30}))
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

networking_switch_renderer() {
  if [ -e "$(path "$NETWORKING_NM_NETPLAN")" ] && systemctl is-active --quiet NetworkManager 2>/dev/null; then
    info "NetworkManager already renders the network"
    return 0
  fi
  apt_install network-manager
  write_file "$NETWORKING_NM_NETPLAN" 600 <<'EOF'
network:
  version: 2
  renderer: NetworkManager
EOF
  # A failing generate or apply is handled here, not left to set -e, so the rollback always runs.
  if ! run netplan generate || ! run netplan apply; then
    _networking_rollback_renderer "NetworkManager switch failed; rolled back"
  fi
  if [ "$DRY_RUN" = 1 ]; then
    return 0
  fi
  if ! _networking_wait_for_internet; then
    _networking_rollback_renderer "NetworkManager switch lost connectivity; rolled back"
  fi
}

_networking_rollback_renderer() {
  remove_path "$NETWORKING_NM_NETPLAN"
  run netplan apply || warn "netplan apply failed while rolling back the NetworkManager switch"
  die "$1"
}

dns_apply_cloudflare() {
  local resolv
  resolv=$(readlink -f "$(path /etc/resolv.conf)" 2>/dev/null || true)
  if [ "$resolv" != /run/systemd/resolve/stub-resolv.conf ]; then
    warn "/etc/resolv.conf does not point to the systemd-resolved stub; the Cloudflare DNS drop-in may have no effect"
  fi
  write_file /etc/systemd/resolved.conf.d/10-cloudflare.conf 644 <<'EOF'
[Resolve]
DNS=1.1.1.1 1.0.0.1 2606:4700:4700::1111 2606:4700:4700::1001
Domains=~.
EOF
  if [ "$LAST_WRITE_CHANGED" = 0 ]; then
    return 0
  fi
  run systemctl restart systemd-resolved
  if [ "$DRY_RUN" = 1 ]; then
    return 0
  fi
  if ! resolvectl query --legend=no archive.ubuntu.com >/dev/null 2>&1; then
    remove_path /etc/systemd/resolved.conf.d/10-cloudflare.conf
    run systemctl restart systemd-resolved
    note_summary "This network seems to block Cloudflare DNS; the drop-in was removed"
  fi
}

# b.st1.ntp.br is left out on purpose: its NTS-KE port is blocked.
ntp_apply_ntpbr() {
  local changed=0
  apt_install chrony
  if [ -e "$(path /etc/chrony/sources.d/ubuntu-ntp-pools.sources)" ]; then
    debconf_set chrony chrony/configure_ubuntu_pools_in_sourcesd boolean false
    run dpkg-reconfigure -f noninteractive chrony
    changed=1
  fi
  write_file /etc/chrony/sources.d/ntp-br.sources 644 <<'EOF'
server a.st1.ntp.br iburst nts
server c.st1.ntp.br iburst nts
server d.st1.ntp.br iburst nts
server e.st1.ntp.br iburst nts
server gps.nu.ntp.br iburst nts
server gps.jd.ntp.br iburst nts
server gps.ce.ntp.br iburst nts
server a.ntp.br iburst
server b.ntp.br iburst
server c.ntp.br iburst
EOF
  if [ "$LAST_WRITE_CHANGED" = 1 ]; then
    changed=1
  fi
  # Shadows the packaged script so DHCP-supplied NTP servers do not replace these sources.
  write_file /etc/NetworkManager/dispatcher.d/20-chrony-dhcp 755 <<'EOF'
#!/bin/sh
exit 0
EOF
  if [ "$LAST_WRITE_CHANGED" = 1 ]; then
    changed=1
  fi
  if [ -e "$(path /run/chrony-dhcp)" ]; then
    changed=1
  fi
  remove_path /run/chrony-dhcp
  if [ "$changed" = 1 ]; then
    run systemctl restart chrony
  fi
}

phase_networking() {
  networking_switch_renderer
  dns_apply_cloudflare
  ntp_apply_ntpbr
}
