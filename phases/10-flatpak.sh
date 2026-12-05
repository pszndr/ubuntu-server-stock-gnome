# Phase 10: system-wide Flatpak with Flathub, Gear Lever, Decibels and the codec extensions.

FLATHUB_REPO_URL=https://dl.flathub.org/repo/flathub.flatpakrepo

flatpak_setup_flathub() {
  run flatpak remote-add --system --if-not-exists flathub "$FLATHUB_REPO_URL"
}

# Read-only, so it also runs under --dry-run; without flatpak nothing is installed.
flatpak_app_installed() {
  have_cmd flatpak && LC_ALL=C flatpak info --system "$1" >/dev/null 2>&1
}

flatpak_install_apps() {
  local app
  for app in "${FLATPAK_APPS[@]}"; do
    if flatpak_app_installed "$app"; then
      info "Already installed: $app"
    else
      run flatpak install --system -y --noninteractive flathub "$app"
    fi
  done
}

# Branches of the org.freedesktop.Platform runtime, one per line, in listing order.
flatpak_platform_branches() {
  LC_ALL=C flatpak list --system --runtime --columns=application,branch \
    | awk '$1 == "org.freedesktop.Platform" && $2 != "" && !($2 in seen) { seen[$2] = 1; print $2 }'
}

flatpak_install_codecs() {
  local branches branch
  if have_cmd flatpak; then
    branches=$(flatpak_platform_branches) || {
      warn "Could not list Flatpak runtimes; skipping the ffmpeg-full extensions"
      branches=
    }
    if [ -z "$branches" ]; then
      info "No org.freedesktop.Platform runtime installed yet; skipping the ffmpeg-full extension"
    fi
    for branch in $branches; do
      if ! run flatpak install --system -y --noninteractive flathub "org.freedesktop.Platform.ffmpeg-full//$branch"; then
        warn "Could not install org.freedesktop.Platform.ffmpeg-full//$branch; re-run to retry"
      fi
    done
  else
    info "flatpak is not installed yet; skipping the ffmpeg-full extension"
  fi
  if ! run flatpak install --system -y --noninteractive flathub org.freedesktop.Platform.openh264; then
    warn "Could not install org.freedesktop.Platform.openh264; re-run to retry"
  fi
  return 0
}

phase_flatpak() {
  apt_install "${PKGS_FLATPAK[@]}"
  apt_purge gnome-software-plugin-snap
  flatpak_setup_flathub
  flatpak_install_apps
  flatpak_install_codecs
}
