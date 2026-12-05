# apt and debconf helpers. Sourced by setup.sh and the tests; it only defines things.

APT_ENV=(DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a)

pkg_installed() {
  local status
  status=$(dpkg-query -W -f '${Status}' "$1" 2>/dev/null) || return 1
  [ "$status" = "install ok installed" ]
}

# _apt_install_with ENV_VAR... -- [--no-recommends] PKG...: installs what is missing.
_apt_install_with() {
  local envs=() opts=() missing=() pkg
  while [ "$#" -gt 0 ] && [ "$1" != -- ]; do
    envs+=("$1")
    shift
  done
  shift
  if [ "${1:-}" = --no-recommends ]; then
    opts+=(--no-install-recommends)
    shift
  fi
  for pkg in "$@"; do
    if ! pkg_installed "$pkg"; then
      missing+=("$pkg")
    fi
  done
  if [ "${#missing[@]}" -eq 0 ]; then
    info "Already installed: $*"
    return 0
  fi
  run env "${envs[@]}" apt-get install -y "${opts[@]}" "${missing[@]}"
}

apt_install() {
  _apt_install_with "${APT_ENV[@]}" -- "$@"
}

# Keeps debconf dialogs visible, even when DEBIAN_FRONTEND is inherited; NEEDRESTART_MODE=a
# still avoids needrestart prompts.
apt_install_interactive() {
  _apt_install_with -u DEBIAN_FRONTEND NEEDRESTART_MODE=a -- "$@"
}

apt_purge() {
  local installed=() pkg
  for pkg in "$@"; do
    if pkg_installed "$pkg"; then
      installed+=("$pkg")
    fi
  done
  if [ "${#installed[@]}" -eq 0 ]; then
    info "Nothing to purge: $*"
    return 0
  fi
  run env "${APT_ENV[@]}" apt-get purge -y "${installed[@]}"
}

apt_mark_manual() {
  run apt-mark manual "$@"
}

# apt_simulated_pkgs ACTION [OPTION...] PKG...: read-only; prints the packages apt would
# install, remove or purge (Inst, Remv and Purg lines). Everything after ACTION goes to apt-get verbatim.
apt_simulated_pkgs() {
  local out rc=0
  out=$(apt-get -s "$@") || rc=$?
  printf '%s\n' "$out" | awk '$1 == "Inst" || $1 == "Remv" || $1 == "Purg" { print $2 }'
  return "$rc"
}

apt_has_candidate() {
  local candidate
  candidate=$(LC_ALL=C apt-cache policy "$1" 2>/dev/null | awk '$1 == "Candidate:" { print $2; exit }')
  [ -n "$candidate" ] && [ "$candidate" != "(none)" ]
}

apt_check_candidates() {
  local pkg rc=0
  for pkg in "$@"; do
    if ! apt_has_candidate "$pkg"; then
      printf '%s\n' "$pkg"
      rc=1
    fi
  done
  return "$rc"
}

apt_pin_never() {
  write_file "/etc/apt/preferences.d/$1-never.pref" 644 <<EOF
Package: $1
Pin: release a=*
Pin-Priority: -10
EOF
}

# debconf_set OWNER QUESTION TYPE VALUE
debconf_set() {
  printf '%s %s %s %s\n' "$1" "$2" "$3" "$4" | run debconf-set-selections
}
