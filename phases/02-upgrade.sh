# Phase 02: enable universe and multiverse, update, validate package names, upgrade.

# Prints the components of universe and multiverse that no active source line carries.
upgrade_missing_components() {
  local files=() f
  for f in "$(path /etc/apt/sources.list.d/ubuntu.sources)" "$(path /etc/apt/sources.list)"; do
    if [ -r "$f" ]; then
      files+=("$f")
    fi
  done
  if [ "${#files[@]}" -eq 0 ]; then
    printf '%s\n' universe multiverse
    return 0
  fi
  awk '
    FNR == 1 { classic = (FILENAME ~ /sources\.list$/) }
    /^[[:space:]]*#/ { next }
    {
      if (classic ? ($1 != "deb") : (tolower($1) != "components:")) next
      for (i = 2; i <= NF; i++) {
        if ($i == "universe") found["universe"] = 1
        if ($i == "multiverse") found["multiverse"] = 1
      }
    }
    END {
      if (!found["universe"]) print "universe"
      if (!found["multiverse"]) print "multiverse"
    }
  ' "${files[@]}"
}

upgrade_ensure_components() {
  local missing component
  missing=$(upgrade_missing_components)
  while IFS= read -r component; do
    if [ -n "$component" ]; then
      run add-apt-repository -y -n "$component"
    fi
  done <<<"$missing"
}

phase_upgrade() {
  local missing=() all=() rc=0 out
  upgrade_ensure_components
  run env "${APT_ENV[@]}" apt-get update
  mapfile -t all < <(all_packages)
  out=$(apt_check_candidates "${all[@]}") || rc=$?
  if [ "$rc" -ne 0 ]; then
    mapfile -t missing <<<"$out"
    die "No install candidate for: ${missing[*]}. Package names changed in this release; edit lib/packages.sh"
  fi
  run env "${APT_ENV[@]}" apt-get full-upgrade -y
}
