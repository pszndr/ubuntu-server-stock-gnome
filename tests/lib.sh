# Test helpers, sourced by tests/run.sh. Tests run under `set -e`, so a failed
# assertion (non-zero return) ends the test.

sandbox_init() {
  SB=$(mktemp -d "${TMPDIR:-/tmp}/ugs-test.XXXXXX")
  export SB
  export SETUP_ROOT=$SB/root
  export STUB_LOG=$SB/calls.log
  export SETUP_LOG=$SB/setup.log
  export SETUP_ALLOW_NONROOT=1
  export SETUP_FORCE_TTY=1
  mkdir -p "$SETUP_ROOT" "$SB/bin"
  : >"$STUB_LOG"
  export PATH=$SB/bin:$PATH
}

# stub NAME [BODY]: a command on PATH that logs "NAME args" to $STUB_LOG, then runs BODY.
stub() {
  local name=$1 body=${2:-exit 0}
  cat >"$SB/bin/$name" <<EOF
#!/bin/bash
printf '%s\n' "$name \$*" >>"\$STUB_LOG"
$body
EOF
  chmod +x "$SB/bin/$name"
}

# Reduced dpkg-query: -W with -f (only ${Package} and ${Status}), glob patterns,
# exit 1 when a pattern matches nothing.
_DPKG_QUERY_STUB_BODY=$(cat <<'EOF'
fmt='${Package}\n'
patterns=()
while [ "$#" -gt 0 ]; do
  case $1 in
    -f=*) fmt=${1#-f=} ;;
    --showformat=*) fmt=${1#--showformat=} ;;
    -f) shift; fmt=$1 ;;
    -*) ;;
    *) patterns+=("$1") ;;
  esac
  shift
done
rc=0
for pattern in "${patterns[@]}"; do
  found=0
  for pkg in "${installed[@]}"; do
    # shellcheck disable=SC2053
    [[ $pkg == $pattern ]] || continue
    found=1
    out=${fmt//'${Package}'/$pkg}
    out=${out//'${Status}'/install ok installed}
    printf '%b' "$out"
  done
  if [ "$found" = 0 ]; then
    echo "dpkg-query: no packages found matching $pattern" >&2
    rc=1
  fi
done
exit $rc
EOF
)

# stub_pkgs_installed PKG...: dpkg-query reports exactly these packages as installed.
stub_pkgs_installed() {
  local list
  printf -v list '%q ' "$@"
  stub dpkg-query "installed=($list)
$_DPKG_QUERY_STUB_BODY"
}

calls() {
  cat "$STUB_LOG"
}

_fail() {
  printf 'ASSERT FAILED: %s\n' "$1" >&2
  shift
  [ "$#" -eq 0 ] || printf '  %s\n' "$@" >&2
  return 1
}

assert_eq() {
  [ "$1" = "$2" ] && return 0
  _fail "$3" "expected: $1" "actual:   $2"
}

assert_contains() {
  case $1 in *"$2"*) return 0 ;; esac
  _fail "$3" "missing: $2" "in: $1"
}

assert_not_contains() {
  case $1 in *"$2"*) ;; *) return 0 ;; esac
  _fail "$3" "unexpected: $2" "in: $1"
}

# assert_status EXPECTED_CODE MSG -- CMD...: CMD runs in a subshell without errexit,
# so it may call die/exit; use `bash -c` when errexit behaviour matters.
assert_status() {
  local expected=$1 msg=$2 rc=0
  [ "${3:-}" = "--" ] || { _fail "assert_status: usage: CODE MSG -- CMD..."; return 1; }
  shift 3
  ( "$@" ) || rc=$?
  [ "$rc" = "$expected" ] && return 0
  _fail "$msg" "expected status: $expected" "actual status:   $rc"
}
