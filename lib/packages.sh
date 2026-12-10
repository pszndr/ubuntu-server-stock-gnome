# Package lists per phase. Names are verified against the release at run time
# (apt_check_candidates). Sourced by setup.sh and the tests; it only defines things.

PKGS_HARDWARE=(pciutils linux-firmware firmware-sof-signed fwupd thermald power-profiles-daemon bluez pipewire pipewire-pulse wireplumber fonts-noto-color-emoji fonts-liberation)
PKGS_CODECS=(gstreamer1.0-plugins-good gstreamer1.0-plugins-bad gstreamer1.0-plugins-ugly gstreamer1.0-libav gstreamer1.0-pipewire gstreamer1.0-tools gstreamer1.0-plugins-base-apps libavcodec-extra ffmpegthumbnailer vainfo libspa-0.2-modules-extra)
PKGS_PTBR=(language-selector-common language-pack-pt language-pack-gnome-pt hunspell-pt-br)
PKGS_GNOME=(gnome-shell gdm3 gnome-session gnome-control-center nautilus gnome-console gnome-text-editor gnome-software loupe papers gnome-system-monitor showtime xdg-desktop-portal-gnome gnome-keyring gvfs)
PKGS_FLATPAK=(flatpak gnome-software-plugin-flatpak libfuse2t64)
PKGS_NVIDIA=(switcheroo-control)

# Flatpak application IDs, not apt packages: deliberately absent from PACKAGE_LISTS.
FLATPAK_APPS=(it.mijorus.gearlever org.gnome.Decibels)

# GStreamer elements, one per codec in the design: H.264, HEVC, VP8, VP9, AV1, AAC, MP3,
# FLAC, Opus, Vorbis, ALAC. Not a package list. Unverified on 26.04: confirm each name
# with gst-inspect-1.0 on a VM.
CODEC_ELEMENTS=(avdec_h264 avdec_h265 vp8dec vp9dec av1dec avdec_aac avdec_mp3 flacdec opusdec vorbisdec avdec_alac)

PACKAGE_LISTS=(PKGS_HARDWARE PKGS_CODECS PKGS_PTBR PKGS_GNOME PKGS_FLATPAK PKGS_NVIDIA)

FORBIDDEN_PKG_REGEX='^(ubuntu-desktop.*|ubuntu-session|ubuntu-restricted-.*|yaru-.*|gnome-core|vanilla-gnome-desktop|gnome-classic|fonts-recommended|fonts-cantarell|snapd|gnome-shell-extension-ubuntu-dock)$'

# Every entry of every list, once.
all_packages() {
  local list pkg
  local -A seen=()
  for list in "${PACKAGE_LISTS[@]}"; do
    local -n arr=$list
    for pkg in "${arr[@]}"; do
      if [ -z "${seen[$pkg]:-}" ]; then
        seen[$pkg]=1
        printf '%s\n' "$pkg"
      fi
    done
    unset -n arr
  done
}
