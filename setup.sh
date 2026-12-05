#!/usr/bin/env bash
# Turns a fresh Ubuntu Server into a snap-free GNOME laptop, one idempotent phase at a time.
# See docs/design.md. Usage: sudo ./setup.sh [--dry-run] [--log FILE]

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

PHASE_ORDER=(preflight upgrade snaps cleanup hardware nvidia ptbr networking gnome flatpak switch)

main() {
  local f
  set -euo pipefail
  for f in "$SCRIPT_DIR"/lib/*.sh "$SCRIPT_DIR"/phases/*.sh; do
    if [ -e "$f" ]; then
      # shellcheck source=/dev/null
      source "$f"
    fi
  done

  parse_args "$@"
  if [ "$(id -u)" -ne 0 ] && [ -z "${SETUP_ALLOW_NONROOT:-}" ]; then
    die "Run with sudo: sudo ./setup.sh"
  fi
  trap report_failure EXIT

  info "Log file: $LOG_FILE"
  if [ "$DRY_RUN" = 1 ]; then
    info "Dry run: nothing will be changed."
  fi
  # phase_switch prints the summary, before it offers the reboot.
  run_phases "${PHASE_ORDER[@]}"
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  main "$@"
fi
