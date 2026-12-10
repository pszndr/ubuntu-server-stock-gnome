# Phase 09: vanilla GNOME with GDM. Nothing from the Ubuntu desktop, no Yaru, no Cantarell:
# Cantarell is purged and pinned and the Yaru packages are pinned first, and the install is simulated so that no forbidden
# package can arrive through Depends or Recommends.

# Reads package names on stdin; prints those that match FORBIDDEN_PKG_REGEX.
gnome_forbidden_in() {
  local name
  while IFS= read -r name; do
    if [[ $name =~ $FORBIDDEN_PKG_REGEX ]]; then
      printf '%s\n' "$name"
    fi
  done
  return 0
}

gnome_purge_cantarell() {
  apt_purge fonts-cantarell
  apt_pin_never fonts-cantarell
}

# Their Recommends (gnome-shell-common wants yaru-theme-gnome-shell) would otherwise make
# the simulation list a forbidden package and force the no-recommends fallback.
gnome_pin_yaru() {
  local pkg
  for pkg in yaru-theme-gnome-shell yaru-theme-gtk yaru-theme-icon yaru-theme-sound; do
    apt_pin_never "$pkg"
  done
}

gnome_install() {
  local out rc=0 bad=() retry_opt=()
  out=$(apt_simulated_pkgs install "${PKGS_GNOME[@]}") || rc=$?
  mapfile -t bad < <(printf '%s\n' "$out" | gnome_forbidden_in)
  if [ "$rc" -ne 0 ] || [ "${#bad[@]}" -gt 0 ]; then
    warn "Simulated GNOME install failed (status $rc) or pulls forbidden packages (${bad[*]:-none}); retrying without recommends"
    rc=0
    out=$(apt_simulated_pkgs install --no-install-recommends "${PKGS_GNOME[@]}") || rc=$?
    mapfile -t bad < <(printf '%s\n' "$out" | gnome_forbidden_in)
    if [ "$rc" -ne 0 ] || [ "${#bad[@]}" -gt 0 ]; then
      if [ "${DRY_RUN:-0}" = 1 ]; then
        warn "Dry-run: simulated GNOME install failed (status $rc) or pulls forbidden packages (${bad[*]:-none}). The Cantarell pin was not written in dry-run, so this result may not be representative of a real run; skipping the install"
        return 0
      fi
      die "GNOME install not safe (simulation status $rc, forbidden: ${bad[*]:-none}). Nothing was installed; fix PKGS_GNOME in lib/packages.sh or the apt problem and re-run"
    fi
    retry_opt=(--no-recommends)
  fi
  apt_install "${retry_opt[@]}" "${PKGS_GNOME[@]}"
}

phase_gnome() {
  gnome_purge_cantarell
  gnome_pin_yaru
  gnome_install
}
