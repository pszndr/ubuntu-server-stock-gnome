# Phase 05: firmware, microcode, media drivers, codecs and the Microsoft core fonts.

hardware_install_mscorefonts() {
  info "Microsoft core fonts: a licence (EULA) dialog will appear. Read it and accept it to continue; the fonts are then downloaded from a third-party server."
  if ! apt_install_interactive ttf-mscorefonts-installer; then
    note_summary "Microsoft fonts failed to download; re-run to retry"
  fi
  return 0
}

phase_hardware() {
  local gpus
  apt_install "${PKGS_HARDWARE[@]}"
  case $(hw_cpu_vendor) in
    intel) apt_install intel-microcode ;;
    amd) apt_install amd64-microcode ;;
  esac
  gpus=$(hw_gpu_vendors)
  case " $gpus " in
    *" intel "*) apt_install intel-media-va-driver-non-free ;;
  esac
  apt_install "${PKGS_CODECS[@]}"
  hardware_install_mscorefonts
  codecs_verify
}
