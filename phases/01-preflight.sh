# Phase 01: checks that must pass before anything is changed.

preflight_check_os() {
  local file id version year fields
  file=$(path /etc/os-release)
  [ -r "$file" ] || die "Cannot read $file. Run this on Ubuntu Server 26.04 or a later LTS."
  fields=$( . "$file" && printf '%s\n%s\n' "${ID:-}" "${VERSION_ID:-}" ) ||
    die "Cannot parse $file. Run this on Ubuntu Server 26.04 or a later LTS."
  { IFS= read -r id; IFS= read -r version; } <<<"$fields" || true
  [ "$id" = ubuntu ] || die "This is '${id:-unknown}', not Ubuntu. Run this on Ubuntu Server 26.04 or a later LTS."
  if [[ ! $version =~ ^([0-9]{2})\.04$ ]]; then
    die "Ubuntu $version is not an LTS release. Install Ubuntu Server 26.04 or a later LTS."
  fi
  year=${BASH_REMATCH[1]}
  if [ $((10#$year % 2)) -ne 0 ]; then
    die "Ubuntu $version is not an LTS release. Install Ubuntu Server 26.04 or a later LTS."
  fi
  info "Ubuntu $version LTS detected."
}

preflight_check_server_base() {
  if pkg_installed ubuntu-desktop || pkg_installed ubuntu-desktop-minimal; then
    die "This script expects Ubuntu Server, but an Ubuntu desktop package is installed. Start from a fresh Ubuntu Server install."
  fi
}

# sudo drops SSH_CONNECTION, so also look at the terminal: a /dev/pts/* stdin means SSH, tmux
# or another pseudo-terminal rather than a virtual console.
preflight_check_console() {
  local term
  term=$(LC_ALL=C tty 2>/dev/null) || term=
  if [ -z "${SSH_CONNECTION:-}${SSH_CLIENT:-}${SSH_TTY:-}" ] && [[ $term != /dev/pts/* ]]; then
    return 0
  fi
  warn "This looks like an SSH, tmux or other remote session. Run this script from the physical console, or answer y if you are sure."
  if ! ask_yes_no "Continue over SSH? The network switch can cut it." n; then
    die "Aborted. Re-run ./setup.sh on the laptop console."
  fi
}

preflight_check_tty() {
  has_tty || die "No interactive terminal found. Run ./setup.sh attended, from a terminal on the console."
}

preflight_report_secure_boot() {
  local state
  if ! have_cmd mokutil; then
    warn "mokutil is not installed, so the Secure Boot state is unknown. The NVIDIA phase will not build DKMS modules."
    return 0
  fi
  if state=$(mokutil --sb-state 2>&1); then
    info "Secure Boot: $state"
  else
    warn "Cannot read the Secure Boot state (${state:-no output}). The NVIDIA phase will not build DKMS modules."
  fi
}

phase_preflight() {
  preflight_check_os
  preflight_check_server_base
  preflight_check_console
  preflight_check_tty
  preflight_report_secure_boot
  net_ensure_internet
}
