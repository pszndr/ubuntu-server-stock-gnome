# Phase 04: drop the Server-only first-boot and nag machinery, then set up the firewall.

cleanup_disable_cloud_init() {
  write_file /etc/cloud/cloud-init.disabled 644 </dev/null
}

cleanup_remove_nags() {
  apt_purge landscape-common
  run systemctl disable --now motd-news.timer
  write_file /etc/default/motd-news 644 <<'EOF'
ENABLED=0
EOF
}

# Prints the TCP ports sshd listens on, one per line. Without sshd it prints 22; when sshd
# is present but reports no port, it prints 22 and returns 3.
firewall_ssh_ports() {
  local out ports
  if ! have_cmd sshd; then
    warn "sshd not found; assuming SSH listens on port 22"
    printf '22\n'
    return 0
  fi
  if ! out=$(LC_ALL=C sshd -T 2>/dev/null); then
    warn "sshd -T failed; assuming SSH listens on port 22"
    printf '22\n'
    return 3
  fi
  ports=$(printf '%s\n' "$out" | awk '$1 == "port" && $2 ~ /^[0-9]+$/ && !seen[$2]++ { print $2 }')
  if [ -z "$ports" ]; then
    warn "sshd -T reported no port; assuming SSH listens on port 22"
    printf '22\n'
    return 3
  fi
  printf '%s\n' "$ports"
}

firewall_apply() {
  local ports=() port status active=0 out rc=0
  apt_install ufw
  out=$(firewall_ssh_ports) || rc=$?
  mapfile -t ports <<<"$out"
  if [ "$rc" -eq 3 ]; then
    note_summary "Could not read sshd's port, so only 22/tcp is allowed. If SSH uses a custom port, add it by hand: sudo ufw allow PORT/tcp"
  fi
  for port in "${ports[@]}"; do
    if [ "$port" = 22 ] && [ -e "$(path /etc/ufw/applications.d/openssh-server)" ]; then
      run ufw allow OpenSSH
    else
      run ufw allow "$port/tcp"
    fi
  done
  # Read-only, so it also runs in dry-run; ufw may be missing then because the install was simulated.
  if have_cmd ufw; then
    status=$(LC_ALL=C ufw status) || die "ufw status failed; cannot tell whether the firewall is active"
    if printf '%s\n' "$status" | grep -q '^Status: active'; then
      active=1
    fi
  fi
  if [ "$active" = 0 ]; then
    run ufw default deny incoming
    run ufw default allow outgoing
    run ufw --force enable
  else
    info "ufw is already active; leaving its policy and rules alone"
  fi
  run systemctl enable ufw
  if ! pkg_installed openssh-server; then
    note_summary "ufw allows SSH but openssh-server is not installed"
  fi
}

phase_cleanup() {
  cleanup_disable_cloud_init
  cleanup_remove_nags
  firewall_apply
}
