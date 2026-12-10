# Phase 06: NVIDIA driver. Pre-signed modules are preferred; DKMS is a prompted fallback
# that is never offered when Secure Boot is enabled or cannot be read.

# _nvidia_installed_matching PATTERN: names of the installed packages matching PATTERN.
_nvidia_installed_matching() {
  LC_ALL=C dpkg-query -W -f '${Package} ${Status}\n' "$1" 2>/dev/null \
    | awk '$2 == "install" && $3 == "ok" && $4 == "installed" { print $1 }'
  return 0
}

# Prints the driver package on the "recommended" line of ubuntu-drivers, or nothing.
nvidia_pick_driver() {
  local out
  if ! have_cmd ubuntu-drivers; then
    return 0
  fi
  if ! out=$(LC_ALL=C ubuntu-drivers devices 2>/dev/null); then
    return 0
  fi
  printf '%s\n' "$out" | awk '
    $1 == "driver" && $2 == ":" && $3 ~ /^nvidia-driver-/ && $3 !~ /-server(-open)?$/ {
      for (i = 4; i <= NF; i++)
        if ($i == "recommended") { print $3; exit }
    }'
  return 0
}

# Prints <version>-<flavour>: the newest installed kernel image version, with the flavour
# of the running kernel. Prints nothing when either is unknown.
nvidia_target_kernel() {
  local version flavour
  version=$(_nvidia_installed_matching 'linux-image-*' \
    | sed -n 's/^linux-image-\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*-[0-9][0-9]*\)-.*/\1/p' \
    | sort -V | tail -n 1)
  flavour=$(LC_ALL=C uname -r | sed -n 's/^[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*-[0-9][0-9]*-//p')
  if [ -n "$version" ] && [ -n "$flavour" ]; then
    printf '%s-%s\n' "$version" "$flavour"
  fi
  return 0
}

nvidia_signed_modules_available() {
  local kernel
  kernel=$(nvidia_target_kernel)
  [ -n "$kernel" ] && apt_has_candidate "linux-modules-nvidia-${1#nvidia-driver-}-$kernel"
}

nvidia_dkms_allowed() {
  local out
  if ! have_cmd mokutil; then
    return 1
  fi
  out=$(LC_ALL=C mokutil --sb-state 2>/dev/null) || return 1
  case $out in
    "SecureBoot disabled") return 0 ;;
  esac
  return 1
}

nvidia_install_dkms() {
  apt_install "$1" "nvidia-dkms-${1#nvidia-driver-}" linux-headers-generic
}

nvidia_skip_note() {
  note_summary "NVIDIA driver not installed: $1. nouveau stays in use; run sudo ./setup.sh again to retry."
}

phase_nvidia() {
  local driver x kernel dkms_pkgs install_dkms=0
  case " $(hw_gpu_vendors) " in
    *" nvidia "*) ;;
    *)
      info "No NVIDIA GPU found; skipping the NVIDIA driver"
      return 0
      ;;
  esac
  driver=$(nvidia_pick_driver)
  if [ -z "$driver" ]; then
    nvidia_skip_note "ubuntu-drivers reports no recommended driver yet (retry after the next driver update)"
    return 0
  fi
  x=${driver#nvidia-driver-}
  if nvidia_signed_modules_available "$driver"; then
    run env "${APT_ENV[@]}" ubuntu-drivers install
    dkms_pkgs=$(_nvidia_installed_matching 'nvidia-dkms-*' | tr '\n' ' ')
    if [ -n "$dkms_pkgs" ]; then
      warn "DKMS NVIDIA packages are installed (${dkms_pkgs% }); their modules are unsigned and fail to load with Secure Boot on. Prefer the pre-signed linux-modules-nvidia packages."
    fi
  else
    kernel=$(nvidia_target_kernel)
    kernel=${kernel:-$(LC_ALL=C uname -r)}
    if ! nvidia_dkms_allowed; then
      nvidia_skip_note "pre-signed modules for kernel $kernel are not out yet, and DKMS is not offered because Secure Boot is enabled or its state cannot be read"
      return 0
    fi
    if ! apt_has_candidate "nvidia-dkms-$x"; then
      nvidia_skip_note "pre-signed modules for kernel $kernel are not out yet and there is no nvidia-dkms-$x package"
      return 0
    fi
    if ask_yes_no "Pre-signed NVIDIA modules for kernel $kernel are not out yet. Build them with DKMS instead? It takes a few minutes, and DKMS modules are unsigned, so Secure Boot must stay off." y; then
      install_dkms=1
    fi
    if [ "$install_dkms" = 0 ]; then
      nvidia_skip_note "pre-signed modules for kernel $kernel are not out yet and the DKMS fallback was declined"
      return 0
    fi
    nvidia_install_dkms "$driver"
  fi
  apt_install "${PKGS_NVIDIA[@]}"
  write_file /etc/modprobe.d/nvidia-drm-modeset.conf 644 <<<'options nvidia-drm modeset=1'
  if [ "$LAST_WRITE_CHANGED" = 1 ]; then
    run update-initramfs -u
  fi
}
