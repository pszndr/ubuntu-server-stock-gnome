# Hardware detection and codec checks. Sourced by setup.sh and the tests; it only defines things.

# Prints intel, amd or other.
hw_cpu_vendor() {
  local vendor=
  if [ -r "$(path /proc/cpuinfo)" ]; then
    vendor=$(awk '$1 == "vendor_id" { print $3; exit }' "$(path /proc/cpuinfo)")
  fi
  case $vendor in
    GenuineIntel) printf 'intel\n' ;;
    AuthenticAMD) printf 'amd\n' ;;
    *) printf 'other\n' ;;
  esac
}

# Prints the GPU vendors present, a subset of "intel nvidia amd" in that order. Only display
# (0300) and 3D (0302) controllers count, and the vendor is read from the [vendor:device] id.
# Prints nothing when lspci is missing or fails.
hw_gpu_vendors() {
  local out
  if ! have_cmd lspci; then
    return 0
  fi
  if ! out=$(LC_ALL=C lspci -nn 2>/dev/null); then
    return 0
  fi
  printf '%s\n' "$out" | awk '
    BEGIN { hex = "[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]" }
    {
      if (!match($0, "\\[" hex "\\]: ")) next
      class = substr($0, RSTART + 1, 4)
      if (class != "0300" && class != "0302") next
      rest = substr($0, RSTART + RLENGTH)
      id = ""
      while (match(rest, "\\[" hex ":" hex "\\]")) {
        id = substr(rest, RSTART + 1, 4)
        rest = substr(rest, RSTART + RLENGTH)
      }
      id = tolower(id)
      if (id == "8086") found["intel"] = 1
      else if (id == "10de") found["nvidia"] = 1
      else if (id == "1002") found["amd"] = 1
    }
    END {
      out = ""
      n = split("intel nvidia amd", order, " ")
      for (i = 1; i <= n; i++)
        if (order[i] in found) out = out (out == "" ? "" : " ") order[i]
      if (out != "") print out
    }'
}

# Read-only: warns about every GStreamer element in CODEC_ELEMENTS that is missing.
codecs_verify() {
  local element
  if ! have_cmd gst-inspect-1.0; then
    warn "gst-inspect-1.0 not found; cannot verify the codecs"
    return 0
  fi
  for element in "${CODEC_ELEMENTS[@]}"; do
    if ! LC_ALL=C gst-inspect-1.0 "$element" >/dev/null 2>&1; then
      warn "GStreamer element missing: $element"
    fi
  done
}
