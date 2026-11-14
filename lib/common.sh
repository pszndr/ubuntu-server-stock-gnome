# Shared helpers: logging, command wrappers that honour --dry-run, file writing and
# the phase runner. Sourced by setup.sh and the tests; it only defines things.

DEFAULT_LOG_FILE=/var/log/ubuntu-gnome-setup.log
LOG_FILE=${SETUP_LOG:-$DEFAULT_LOG_FILE}
DRY_RUN=0
LAST_WRITE_CHANGED=0
SUMMARY_NOTES=()
CURRENT_PHASE=
_LOG_WARNED=0

_log() {
  # The stderr redirect comes first so a failed open of the log stays silent.
  if printf '%(%Y-%m-%d %H:%M:%S)T %s\n' -1 "$*" 2>/dev/null >>"$LOG_FILE"; then
    return 0
  fi
  if [ "$_LOG_WARNED" = 0 ]; then
    _LOG_WARNED=1
    printf 'warning: cannot write the log file %s\n' "$LOG_FILE" >&2
  fi
}

# Message on stderr and in the log, so stdout stays clean for command substitution.
_trace() {
  printf '%s\n' "$*" >&2
  _log "$*"
}

info() {
  printf '%s\n' "$*"
  _log "INFO $*"
}

warn() {
  printf 'warning: %s\n' "$*" >&2
  _log "WARN $*"
}

die() {
  printf 'error: %s\n' "$*" >&2
  _log "ERROR $*"
  exit 1
}

note_summary() {
  SUMMARY_NOTES+=("$*")
  warn "$*"
}

print_summary_notes() {
  local note
  if [ "${#SUMMARY_NOTES[@]}" -eq 0 ]; then
    return 0
  fi
  info "Things to review:"
  for note in "${SUMMARY_NOTES[@]}"; do
    info "  - $note"
  done
}

path() {
  printf '%s%s\n' "${SETUP_ROOT:-}" "$1"
}

have_cmd() {
  command -v "$1" >/dev/null 2>&1
}

has_tty() {
  if [ -n "${SETUP_FORCE_TTY:-}" ]; then
    return 0
  fi
  [ -t 0 ] && [ -t 1 ]
}

# ask_yes_no PROMPT DEFAULT: DEFAULT (y or n) is the answer on empty input and without a tty.
ask_yes_no() {
  local prompt=$1 default=$2 hint default_rc answer
  case $default in
    y) hint='Y/n' default_rc=0 ;;
    n) hint='y/N' default_rc=1 ;;
    *) die "ask_yes_no: default must be y or n, got '$default'" ;;
  esac
  if ! has_tty; then
    _log "ASK $prompt -> $default (no tty)"
    return "$default_rc"
  fi
  while true; do
    printf '%s [%s] ' "$prompt" "$hint" >&2
    IFS= read -r answer || printf '\n' >&2
    case ${answer,,} in
      y | yes) _log "ASK $prompt -> y"; return 0 ;;
      n | no) _log "ASK $prompt -> n"; return 1 ;;
      '') _log "ASK $prompt -> $default (default)"; return "$default_rc" ;;
      *) printf 'Please answer y or n.\n' >&2 ;;
    esac
  done
}

# Every system change goes through run, write_file or remove_path so that
# --dry-run and logging cover all of them.
run() {
  local cmd
  printf -v cmd '%q ' "$@"
  cmd=${cmd% }
  if [ "$DRY_RUN" = 1 ]; then
    _trace "[dry-run] $cmd"
    return 0
  fi
  _trace "+ $cmd"
  "$@"
}

# write_file ABS_DEST MODE: the content is stdin. Feed it with a heredoc or here-string,
# not a pipe: a pipe runs write_file in a subshell and LAST_WRITE_CHANGED is lost.
write_file() {
  local dest=$1 mode=$2 target dir tmp content current
  target=$(path "$dest")
  # The sentinel keeps trailing newlines, which command substitution would strip.
  content=$(cat; printf x)
  content=${content%x}
  LAST_WRITE_CHANGED=1
  if [ -f "$target" ]; then
    current=$(cat "$target"; printf x)
    current=${current%x}
    if [ "$current" = "$content" ] && [ -n "$(find "$target" -prune -perm "$mode")" ]; then
      LAST_WRITE_CHANGED=0
    fi
  fi
  if [ "$LAST_WRITE_CHANGED" = 0 ]; then
    _log "unchanged: $dest"
    return 0
  fi
  if [ "$DRY_RUN" = 1 ]; then
    _trace "[dry-run] write $dest (mode $mode)"
    return 0
  fi
  dir=${target%/*}
  if [ -z "$dir" ]; then
    dir=/
  fi
  if [ ! -d "$dir" ]; then
    run mkdir -p "$dir"
  fi
  tmp=$dir/.${target##*/}.tmp.$$
  _trace "+ write $dest (mode $mode)"
  # The umask keeps secrets unreadable from the first byte; mv makes the swap atomic.
  ( umask 077; printf '%s' "$content" >"$tmp" ) \
    && chmod "$mode" "$tmp" \
    && mv -f "$tmp" "$target" \
    || { rm -f "$tmp"; return 1; }
}

remove_path() {
  local p
  for p in "$@"; do
    case $p in
      /?*) ;;
      *) die "remove_path: refusing to remove '$p'" ;;
    esac
    run rm -rf "$(path "$p")"
  done
}

# Phases are called plainly so that set -e stops the run at the first failure.
run_phases() {
  local name
  for name in "$@"; do
    if ! declare -F "phase_$name" >/dev/null; then
      note_summary "Phase $name has no phase_$name function and was skipped."
      continue
    fi
    CURRENT_PHASE=$name
    info "== Phase: $name =="
    "phase_$name"
  done
  CURRENT_PHASE=
}

# EXIT-trap handler; the trap does not change the exit status.
report_failure() {
  local rc=$?
  if [ "$rc" -ne 0 ] && [ -n "$CURRENT_PHASE" ]; then
    _trace "Phase $CURRENT_PHASE failed. Fix the cause and re-run ./setup.sh; finished work is skipped."
  fi
}

usage() {
  cat <<EOF
Usage: sudo ./setup.sh [--dry-run] [--log FILE]

Turns a fresh Ubuntu Server install into a snap-free GNOME laptop.
Run it attended, on the console. Re-running is safe: finished work is skipped.

Options:
  --dry-run   Show what would change and change nothing.
  --log FILE  Write the log to FILE (default: $DEFAULT_LOG_FILE).
  --help      Show this help.
EOF
}

parse_args() {
  while [ "$#" -gt 0 ]; do
    case $1 in
      --dry-run) DRY_RUN=1 ;;
      --log)
        [ "$#" -ge 2 ] || die "--log needs a file name"
        LOG_FILE=$2
        shift
        ;;
      --help)
        usage
        exit 0
        ;;
      *) die "Unknown option: $1 (see --help)" ;;
    esac
    shift
  done
}
