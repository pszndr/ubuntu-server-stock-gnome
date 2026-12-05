# Phase 07: Brazilian Portuguese language support, locale, timezone and ABNT2 keyboard.

# Also called by phase 11, once the GNOME apps exist, to add their language packs.
ptbr_install_language_support() {
  local out line name names=() extras=() seen=" " rc=0
  apt_install "${PKGS_PTBR[@]}"
  if ! have_cmd check-language-support; then
    warn "check-language-support is not available; skipping the extra pt_BR language packs"
    return 0
  fi
  # LC_ALL=C: this phase switches the system locale, so re-runs would otherwise see translated output.
  out=$(LC_ALL=C check-language-support -l pt_BR) || rc=$?
  if [ "$rc" -ne 0 ]; then
    warn "check-language-support failed; skipping the extra pt_BR language packs"
    return 0
  fi
  while IFS= read -r line; do
    read -r -a names <<<"$line"
    for name in "${names[@]}"; do
      [[ $seen == *" $name "* ]] && continue
      seen+="$name "
      [[ $name =~ $FORBIDDEN_PKG_REGEX ]] && continue
      apt_has_candidate "$name" || continue
      extras+=("$name")
    done
  done <<<"$out"
  if [ "${#extras[@]}" -gt 0 ]; then
    apt_install "${extras[@]}"
  fi
}

ptbr_set_locale() {
  local file
  file=$(path /etc/default/locale)
  run locale-gen pt_BR.UTF-8
  if [ -f "$file" ] && grep -Eq '^LANG="?pt_BR\.UTF-8"?[[:space:]]*$' "$file"; then
    info "Locale already pt_BR.UTF-8"
    return 0
  fi
  run update-locale LANG=pt_BR.UTF-8 LANGUAGE=pt_BR:pt:en
}

ptbr_set_timezone() {
  local current=
  current=$(LC_ALL=C timedatectl show -p Timezone --value 2>/dev/null) || current=
  if [ "$current" = America/Sao_Paulo ]; then
    info "Timezone already America/Sao_Paulo"
    return 0
  fi
  run timedatectl set-timezone America/Sao_Paulo
}

ptbr_set_keyboard() {
  write_file /etc/default/keyboard 644 <<'EOF'
XKBMODEL="abnt2"
XKBLAYOUT="br"
XKBVARIANT=""
XKBOPTIONS=""
BACKSPACE="guess"
EOF
  if [ "$LAST_WRITE_CHANGED" = 1 ]; then
    run dpkg-reconfigure -f noninteractive keyboard-configuration
    run udevadm trigger --subsystem-match=input --action=change
  fi
}

phase_ptbr() {
  ptbr_install_language_support
  ptbr_set_locale
  ptbr_set_timezone
  ptbr_set_keyboard
}
