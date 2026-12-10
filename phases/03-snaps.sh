# Phase 03: remove snapd and its leftovers, and pin it so apt cannot bring it back.
# ubuntu-server-minimal depends on snapd, so purging it would drag the Server
# metapackages out and leave their dependencies exposed; protect those first.

SNAPS_METAPACKAGES=(ubuntu-server-minimal ubuntu-server ubuntu-standard ubuntu-minimal)
SNAPS_PURGE_ALLOWED='^(snapd|snap.*|ubuntu-server.*|ubuntu-minimal|ubuntu-standard|lxd-installer)$'

# Marks the installed dependencies of the Server metapackages as manual, except snapd and
# landscape-common (removed on purpose in a later phase).
snaps_protect_server_deps() {
  local out names=() keep=() name
  out=$(LC_ALL=C apt-cache depends "${SNAPS_METAPACKAGES[@]}") \
    || die "apt-cache depends ${SNAPS_METAPACKAGES[*]} failed; cannot protect the Server dependencies"
  # Alternatives come as " |Depends: x"; virtual names as "<x>"; both may carry ":arch".
  mapfile -t names < <(printf '%s\n' "$out" | awk '
    {
      sub(/^[ \t]*\|?/, "")
      if ($1 != "Depends:" && $1 != "PreDepends:") next
      name = $2
      sub(/:[^:]*$/, "", name)
      if (name == "" || name ~ /^</) next
      if (!seen[name]++) print name
    }')
  for name in "${names[@]}"; do
    case $name in
      snapd | landscape-common) continue ;;
    esac
    if pkg_installed "$name"; then
      keep+=("$name")
    fi
  done
  if [ "${#keep[@]}" -eq 0 ]; then
    info "No Server dependencies to protect"
    return 0
  fi
  apt_mark_manual "${keep[@]}"
}

# Aborts unless purging snapd would remove only snapd, snap packages and the Server metapackages.
snaps_purge_guard() {
  local out rc=0 names=() unexpected=() name
  out=$(apt_simulated_pkgs purge snapd) || rc=$?
  if [ "$rc" -ne 0 ]; then
    if pkg_installed snapd; then
      die "apt-get -s purge snapd failed (status $rc); not purging snapd"
    fi
    info "snapd is not installed; nothing to purge"
    return 0
  fi
  mapfile -t names <<<"$out"
  info "Purging snapd would remove: ${names[*]:-nothing}"
  for name in "${names[@]}"; do
    if [ -n "$name" ] && ! [[ $name =~ $SNAPS_PURGE_ALLOWED ]]; then
      unexpected+=("$name")
    fi
  done
  if [ "${#unexpected[@]}" -gt 0 ]; then
    die "Purging snapd would also remove: ${unexpected[*]}. Aborting; protect those packages (apt-mark manual) and re-run"
  fi
}

# Removes every installed snap: apps first, then the core*/bare bases, then snapd.
snaps_remove_installed_snaps() {
  local raw out apps=() bases=() name
  if ! have_cmd snap; then
    info "No snap command; no snaps to remove"
    return 0
  fi
  raw=$(LC_ALL=C snap list) || {
    warn "snap list failed; skipping snap removal"
    return 0
  }
  out=$(printf '%s\n' "$raw" | awk 'NR > 1 { print $1 }')
  while IFS= read -r name; do
    case $name in
      '' | snapd) ;;
      core* | bare) bases+=("$name") ;;
      *) apps+=("$name") ;;
    esac
  done < <(printf '%s\n' "$out" | LC_ALL=C sort)
  for name in "${apps[@]}" "${bases[@]}"; do
    run snap remove --purge "$name" || warn "Could not remove snap $name"
  done
  if printf '%s\n' "$out" | grep -qx snapd; then
    run snap remove --purge snapd || warn "Could not remove snap snapd"
  fi
}

phase_snaps() {
  snaps_protect_server_deps
  snaps_purge_guard
  snaps_remove_installed_snaps
  # The units do not exist once snapd is already gone, and that is fine.
  run systemctl disable --now snapd.service snapd.socket snapd.seeded.service \
    || info "snapd units already gone or not stoppable; continuing"
  apt_purge snapd
  apt_pin_never snapd
  remove_path /snap /var/snap /var/lib/snapd /var/cache/snapd
}
