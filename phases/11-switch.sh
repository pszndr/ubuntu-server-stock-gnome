# Phase 11: language packs for the GNOME apps, last checks, GDM as the display manager,
# graphical.target as the default, summary and reboot offer. GDM is never started here.

SWITCH_DESKTOP_REGEX='^(ubuntu-desktop.*|ubuntu-session|yaru-.*)$'

# Prints the names of all installed packages, one per line.
switch_installed_packages() {
  local out
  out=$(LC_ALL=C dpkg-query -W -f='${Package} ${Status}\n' 2>/dev/null) || true
  printf '%s\n' "$out" | awk '$2 == "install" && $3 == "ok" && $4 == "installed" { print $1 }'
}

switch_final_checks() {
  local pkg bad=() desktop=() fc_out
  for pkg in fonts-cantarell snapd; do
    if pkg_installed "$pkg"; then
      bad+=("$pkg")
    fi
  done
  if [ "${#bad[@]}" -gt 0 ]; then
    if [ "${DRY_RUN:-0}" = 1 ]; then
      warn "Installed and not allowed: ${bad[*]}. Dry-run changed nothing, so this check reflects the unmodified system"
    else
      die "Not allowed but installed: ${bad[*]}. Run: sudo apt purge ${bad[*]}, then re-run ./setup.sh. If something pulled fonts-cantarell in, fix the package list in lib/packages.sh"
    fi
  fi

  while IFS= read -r pkg; do
    if [[ $pkg =~ $SWITCH_DESKTOP_REGEX ]]; then
      desktop+=("$pkg")
    fi
  done < <(switch_installed_packages)
  if [ "${#desktop[@]}" -gt 0 ]; then
    warn "Ubuntu desktop packages are installed: ${desktop[*]}"
  fi

  if ! have_cmd fc-match; then
    warn "fc-match not found; could not check that Arial resolves to a metric-compatible font"
  elif ! fc_out=$(LC_ALL=C fc-match Arial 2>/dev/null) || [[ $fc_out != *Arial* ]]; then
    warn "fc-match Arial printed '${fc_out:-nothing}', not Arial; check the Microsoft core fonts"
  fi
  return 0
}

switch_set_graphical() {
  local file current=
  file=$(path /etc/X11/default-display-manager)
  if [ -f "$file" ]; then
    current=$(cat "$file")
    current=${current#"${current%%[![:space:]]*}"}
    current=${current%"${current##*[![:space:]]}"}
  fi
  if [ "$current" != /usr/sbin/gdm3 ]; then
    debconf_set shared shared/default-x-display-manager select gdm3
    run dpkg-reconfigure -f noninteractive gdm3
  fi
  run systemctl enable gdm3
  run systemctl set-default graphical.target
}

phase_switch() {
  ptbr_install_language_support
  switch_final_checks
  switch_set_graphical
  print_summary_notes
  if [ "${DRY_RUN:-0}" = 1 ]; then
    info "Dry-run: not offering a reboot"
    return 0
  fi
  if ask_yes_no "Reboot now?" n; then
    run systemctl reboot
  else
    info "A reboot is needed to enter the graphical session; GDM only starts after it."
  fi
}
