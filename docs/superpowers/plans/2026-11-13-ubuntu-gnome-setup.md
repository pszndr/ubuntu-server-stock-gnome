# Ubuntu Server → stock GNOME laptop: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An idempotent, phased bash script that turns a fresh Ubuntu Server 26.04 install into a snap-free laptop with vanilla GNOME + GDM, pt-BR, NVIDIA, Flatpak/AppImage, codecs, ufw, Cloudflare DNS and ntp.br time.

**Architecture:** `setup.sh` parses flags and runs 11 phase functions in order. Each phase lives in `phases/NN-name.sh` and is idempotent. Every system change goes through three helpers in `lib/common.sh` (`run`, `write_file`, `remove_path`), which is what gives `--dry-run`, logging and sandboxed tests. Tests run on any machine: external commands are PATH stubs and file paths are prefixed with `$SETUP_ROOT`.

**Tech Stack:** bash 5, no new dependencies (no bats, no shellcheck required; run `shellcheck` only if present).

**Spec:** `docs/design.md` (read it first; the phase numbers below are the spec's).

## Global Constraints

- Target: Ubuntu Server 26.04.1 or a later LTS. 26.04 ships `sudo-rs` and Rust coreutils: **avoid GNU-only flags**.
- Run attended, on the console, as a sudo user. Never unattended. Prompts are fine where they carry a real choice.
- Script messages and comments are in English. Comment only what needs clarification.
- `--dry-run` changes nothing (read-only checks still run). Re-running is safe.
- `set -e` is ignored inside `if`/`||` contexts. Phases are therefore called plainly by `run_phases`, and mutating commands are never wrapped in a conditional that hides failure.
- Secure Boot is expected to be off on the target (the user's choice). The NVIDIA phase prefers pre-signed modules. DKMS is a fallback only after the user confirms at a prompt, and never when `mokutil --sb-state` reports Secure Boot enabled or cannot be read. Never trigger MOK enrollment.
- Cantarell is never installed. No `ubuntu-desktop*`, `ubuntu-session`, `ubuntu-restricted-extras`, `yaru-*`, `gnome-core`, `vanilla-gnome-desktop`, `gnome-classic` or `fonts-recommended`.
- Never run `ufw reset`. The SSH allow rule is added before `ufw` is enabled.
- The script never pre-accepts the Microsoft fonts EULA, never installs or changes `sshd`, and never disables the AppArmor user-namespace restriction.
- The script never runs `apt autoremove`.
- Do not renumber phases.

## Review Focus

Inputs and failures the spec implies but no obvious test covers. Each has a test in the task named.

1. A Wi-Fi SSID or password containing `"`, `\`, `#`, `:`, spaces or non-ASCII must end up byte-exact in a valid netplan file (Task 4).
2. Re-running the snaps phase when snapd is already gone, or half removed, must succeed (Task 6).
3. A machine where NVIDIA appears only as an HDMI audio device, or has no `lspci`, must not trigger the NVIDIA phase (Task 8).
4. `sshd -T` missing, failing or reporting several ports must still produce correct firewall rules (Task 7).
5. A package name missing from the archive (renamed in a newer LTS) must abort with the name, before any change (Task 5).
6. A fresh Server install without `wpasupplicant`, offline: the script must stop with instructions instead of writing a Wi-Fi profile that cannot work (Task 4).
7. An NVIDIA GPU with no pre-signed modules yet and Secure Boot enabled or unreadable: DKMS must not be offered or run, since the unsigned module would not load and the display GPU would be left without a driver (Task 9).

---

## File Structure

```
setup.sh                 entry point: flags, sourcing, PHASE_ORDER, main
lib/common.sh            logging, run, write_file, remove_path, run_phases
lib/apt.sh               apt/dpkg/debconf helpers
lib/packages.sh          every package list in one place + forbidden-package regex
lib/hw.sh                CPU and GPU vendor detection
lib/net.sh               connectivity check and Wi-Fi flow
phases/01-preflight.sh … phases/11-switch.sh   one phase_<name> each
tests/run.sh, tests/lib.sh, tests/test_*.sh    harness and tests
README.md
```

Phase function names: `phase_preflight phase_upgrade phase_snaps phase_cleanup phase_hardware phase_nvidia phase_ptbr phase_networking phase_gnome phase_flatpak phase_switch`.

---

### Task 1: Test harness, common library, driver

**Files:**
- Create: `tests/run.sh`, `tests/lib.sh`, `tests/test_common.sh`, `lib/common.sh`, `setup.sh`
- Run `git init` in the project root first.

**Interfaces:**
- Produces, `tests/lib.sh`: `sandbox_init` (makes `$SB`; exports `SB`, `SETUP_ROOT=$SB/root`, `STUB_LOG=$SB/calls.log`, `SETUP_LOG=$SB/setup.log`, `SETUP_ALLOW_NONROOT=1`, `SETUP_FORCE_TTY=1`; prepends `$SB/bin` to `PATH`), `stub NAME [BODY]` (executable that appends `NAME args` to `$STUB_LOG`, then runs BODY, default `exit 0`), `stub_pkgs_installed PKG...` (installs a `dpkg-query` stub that reports exactly those packages as installed), `calls` (prints `$STUB_LOG`), `assert_eq EXPECTED ACTUAL MSG`, `assert_contains HAY NEEDLE MSG`, `assert_not_contains HAY NEEDLE MSG`, `assert_status EXPECTED_CODE MSG -- CMD...`.
- Produces, `tests/run.sh [FILE...]`: for each `test_*` function in each `tests/test_*.sh`, runs it in a subshell after `sandbox_init`, prints `PASS name`/`FAIL name`, exits 1 if any failed. `ROOT` (project dir) is exported.
- Produces, `lib/common.sh`:
  - `DRY_RUN` (0/1), `LOG_FILE` (default `/var/log/ubuntu-gnome-setup.log`, overridden by `SETUP_LOG`), `LAST_WRITE_CHANGED` (0/1), `SUMMARY_NOTES` array.
  - `info MSG…`, `warn MSG…`, `die MSG…` (logs, exits 1), `note_summary MSG` (also warns), `print_summary_notes`.
  - `path ABS` → `${SETUP_ROOT:-}ABS`; `have_cmd NAME`; `has_tty` (true if `SETUP_FORCE_TTY` is set or stdin and stdout are terminals); `ask_yes_no PROMPT DEFAULT` (`DEFAULT` is `y` or `n`; no tty → returns the default).
  - `run CMD ARGS…` (logs `+ cmd args`; in dry-run logs `[dry-run]` and returns 0 without executing; otherwise executes and returns its status).
  - `write_file ABS_DEST MODE` (stdin is the content; `mkdir -p` parent; writes only if content or mode differs; sets `LAST_WRITE_CHANGED`; in dry-run reports but writes nothing), `remove_path ABS…` (via `run rm -rf "$(path …)"`).
  - `run_phases NAME…` (sets `CURRENT_PHASE`, calls `phase_NAME` plainly), `report_failure` (EXIT-trap handler: if the exit status is non-zero and `CURRENT_PHASE` is set, prints `Phase <name> failed. Fix the cause and re-run ./setup.sh; finished work is skipped.`), `parse_args "$@"` (`--dry-run`, `--log FILE`, `--help`).
- Produces, `setup.sh`: `main "$@"` runs only when executed, not sourced. It sets `set -euo pipefail`, sources `lib/*.sh` and `phases/*.sh`, calls `parse_args`, requires root (`die "Run with sudo: sudo ./setup.sh"` unless `SETUP_ALLOW_NONROOT`), installs `trap report_failure EXIT`, runs `run_phases "${PHASE_ORDER[@]}"`, then `print_summary_notes`. `PHASE_ORDER=(preflight upgrade snaps cleanup hardware nvidia ptbr networking gnome flatpak switch)`. Missing phase files are skipped by a glob, so the script works while phases are still being added.

- [ ] **Step 1: Write the harness and `tests/test_common.sh`.** Tests:
  - `test_run_executes_command_when_not_dry_run`: `run touch "$SB/x"` creates the file.
  - `test_run_skips_command_in_dry_run_and_logs_it`: with `DRY_RUN=1` the file is not created; `$LOG_FILE` contains `[dry-run]`.
  - `test_write_file_creates_file_with_mode_and_reports_change`: file has mode 600 (`[ "$(stat -c %a …)" = 600 ]`) and `LAST_WRITE_CHANGED=1`.
  - `test_write_file_unchanged_when_content_and_mode_same`: second identical call gives `LAST_WRITE_CHANGED=0` and the same mtime.
  - `test_write_file_dry_run_writes_nothing`: file absent, `LAST_WRITE_CHANGED=1`.
  - `test_run_phases_runs_in_order_and_stops_at_first_failure`: fake `phase_a`, `phase_b` (returns 1), `phase_c`, run in `bash -c 'set -e; …; run_phases a b c'`: status non-zero, `c` never ran, `CURRENT_PHASE` was `b`.
  - `test_report_failure_names_the_failed_phase`: same bash child with `trap report_failure EXIT`; stderr contains `Phase b failed`.
  - `test_parse_args_dry_run`: `parse_args --dry-run` sets `DRY_RUN=1`.
  - `test_setup_sh_help_exits_zero`: `bash setup.sh --help` exits 0 and prints `--dry-run`.
- [ ] **Step 2: Run `bash tests/run.sh`.** Expected: FAIL (missing `lib/common.sh`).
- [ ] **Step 3: Implement `lib/common.sh` and `setup.sh` per the Interfaces block.**
- [ ] **Step 4: Run `bash tests/run.sh`.** Expected: all PASS.
- [ ] **Step 5: Commit** `git add -A && git commit -m "feat: harness, common library, driver"`

---

### Task 2: apt helpers and package lists

**Files:**
- Create: `lib/apt.sh`, `lib/packages.sh`, `tests/test_apt.sh`

**Interfaces:**
- Consumes: `run`, `write_file`, `warn`, `die`, `path` (Task 1), `stub`, `stub_pkgs_installed` (Task 1).
- Produces, `lib/apt.sh` (all apt calls use `APT_ENV=(DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a)` via `run env "${APT_ENV[@]}" apt-get …`, except where noted):
  - `pkg_installed PKG` → 0 if `dpkg-query -W -f='${Status}' PKG` says `install ok installed`.
  - `apt_install [--no-recommends] PKG…` → installs only the packages not already installed with `apt-get install -y`; logs and returns 0 if none left.
  - `apt_install_interactive PKG…` → same, but without `DEBIAN_FRONTEND=noninteractive`, so debconf dialogs show.
  - `apt_purge PKG…` (only installed ones, `apt-get purge -y`), `apt_mark_manual PKG…` (`apt-mark manual`).
  - `apt_simulated_pkgs ACTION PKG…` → runs `apt-get -s ACTION PKG…` directly (read-only) and prints one package name per `Inst`/`Remv` line; returns apt's status.
  - `apt_has_candidate PKG` → 0 if `apt-cache policy PKG` shows a Candidate other than `(none)`.
  - `apt_check_candidates PKG…` → prints each package without a candidate, one per line; returns 1 if any.
  - `apt_pin_never PKG` → `write_file /etc/apt/preferences.d/PKG-never.pref 644` with `Package: PKG`, `Pin: release a=*`, `Pin-Priority: -10`.
  - `debconf_set OWNER QUESTION TYPE VALUE` → `printf '%s %s %s %s\n' … | run debconf-set-selections`.
- Produces, `lib/packages.sh`: arrays `PKGS_HARDWARE PKGS_CODECS PKGS_PTBR PKGS_GNOME PKGS_FLATPAK PKGS_NVIDIA`, `PACKAGE_LISTS=(PKGS_HARDWARE …)` (names of the arrays), `all_packages` (prints every entry of every list, deduplicated), `FORBIDDEN_PKG_REGEX='^(ubuntu-desktop.*|ubuntu-session|ubuntu-restricted-.*|yaru-.*|gnome-core|vanilla-gnome-desktop|gnome-classic|fonts-recommended|fonts-cantarell|snapd|gnome-shell-extension-ubuntu-dock)$'`. Later tasks fill the arrays; this task defines them with the contents below.

Package lists to define now (all names are *unverified* against 26.04; Task 5 validates them at run time, and the builder corrects them on a VM):
- `PKGS_HARDWARE`: `pciutils linux-firmware firmware-sof-signed fwupd thermald power-profiles-daemon bluez pipewire pipewire-pulse wireplumber fonts-noto-color-emoji fonts-liberation`
- `PKGS_CODECS`: `gstreamer1.0-plugins-good gstreamer1.0-plugins-bad gstreamer1.0-plugins-ugly gstreamer1.0-libav gstreamer1.0-pipewire gstreamer1.0-tools gstreamer1.0-plugins-base-apps libavcodec-extra ffmpegthumbnailer vainfo libspa-0.2-modules-extra`
- `PKGS_NVIDIA`: `switcheroo-control`
- `PKGS_PTBR`: `language-selector-common language-pack-pt language-pack-gnome-pt hunspell-pt-br`
- `PKGS_GNOME`: `gnome-shell gdm3 gnome-session gnome-control-center nautilus gnome-console gnome-text-editor gnome-software loupe papers gnome-system-monitor showtime xdg-desktop-portal-gnome gnome-keyring gvfs`
- `PKGS_FLATPAK`: `flatpak gnome-software-plugin-flatpak libfuse2t64`

- [ ] **Step 1: Write `tests/test_apt.sh`.** Tests:
  - `test_apt_install_skips_installed_and_installs_the_rest`: with `a` installed, `apt_install a b` calls `apt-get install -y b` (not `a`).
  - `test_apt_install_does_nothing_when_all_installed`: no `apt-get` call.
  - `test_apt_install_uses_noninteractive_env`: the stub sees `DEBIAN_FRONTEND=noninteractive` and `NEEDRESTART_MODE=a`; `apt_install_interactive` does not set `DEBIAN_FRONTEND`.
  - `test_apt_simulated_pkgs_prints_names_from_inst_and_remv_lines`: stub `apt-get` prints `Inst foo (1 x [amd64])` and `Remv bar [1]`; output is `foo` and `bar`.
  - `test_apt_check_candidates_lists_missing_and_fails`: stub `apt-cache` returns `Candidate: (none)` for `ghost`; output is `ghost`, status 1.
  - `test_apt_pin_never_writes_pref`: file has `Package: snapd` and `Pin-Priority: -10`.
  - `test_no_package_list_contains_a_forbidden_package`: every entry of every array in `PACKAGE_LISTS` fails `FORBIDDEN_PKG_REGEX`.
  - `test_all_packages_has_no_duplicates`.
- [ ] **Step 2: Run `bash tests/run.sh tests/test_apt.sh`.** Expected: FAIL.
- [ ] **Step 3: Implement `lib/apt.sh` and `lib/packages.sh`.** Source both from `setup.sh`.
- [ ] **Step 4: Run `bash tests/run.sh`.** Expected: PASS.
- [ ] **Step 5: Commit** `git add -A && git commit -m "feat: apt helpers and package lists"`

---

### Task 3: Phase 01, preflight checks

**Files:**
- Create: `phases/01-preflight.sh`, `tests/test_preflight.sh`

**Interfaces:**
- Consumes: `pkg_installed`, `die`, `warn`, `has_tty`, `ask_yes_no`, `path`, `info`.
- Produces: `preflight_check_os` (reads `$(path /etc/os-release)`; `die` unless `ID=ubuntu` and `VERSION_ID` is an LTS, i.e. `^[0-9]{2}\.04$` with an even year), `preflight_check_server_base` (`die "This script expects Ubuntu Server"` if `ubuntu-desktop` or `ubuntu-desktop-minimal` is installed), `preflight_check_console` (if `SSH_CONNECTION` is set: warn and `ask_yes_no "Continue over SSH? The network switch can cut it." n`, `die` on no), `preflight_check_tty` (`die` unless `has_tty`), `preflight_report_secure_boot` (logs `mokutil --sb-state`; warns if `mokutil` is missing), `phase_preflight` (calls the five in that order, then `net_ensure_internet` from Task 4).

- [ ] **Step 1: Write `tests/test_preflight.sh`.** Fixtures write `$(path /etc/os-release)`. Tests:
  - `test_os_check_accepts_ubuntu_26_04` and `…_24_04`.
  - `test_os_check_rejects_26_10_and_non_ubuntu`: each exits non-zero with a message naming the problem.
  - `test_server_base_rejects_ubuntu_desktop_installed`.
  - `test_console_check_aborts_over_ssh_when_user_declines`: `SSH_CONNECTION=x`, stdin `n`.
  - `test_tty_check_fails_without_tty`: unset `SETUP_FORCE_TTY`, stdin from `/dev/null`.
  - `test_secure_boot_report_warns_when_mokutil_missing`: returns 0.
- [ ] **Step 2: Run `bash tests/run.sh tests/test_preflight.sh`.** Expected: FAIL.
- [ ] **Step 3: Implement the functions in `phases/01-preflight.sh`.** Each `die`/`warn` message says what to do next.
- [ ] **Step 4: Run it again.** Expected: PASS (`phase_preflight` itself is covered by Task 15).
- [ ] **Step 5: Commit** `git add -A && git commit -m "feat: preflight checks"`

---

### Task 4: Connectivity check and Wi-Fi flow

**Files:**
- Create: `lib/net.sh`, `tests/test_net.sh`

**Interfaces:**
- Consumes: `run`, `write_file`, `path`, `info`, `warn`, `die`, `ask_yes_no`, `DRY_RUN` (Task 1).
- Produces (`lib/net.sh`):
  - `net_have_internet` → 0 only if `getent hosts archive.ubuntu.com` succeeds and `curl -fsI --max-time 8 https://archive.ubuntu.com/ubuntu/dists/` succeeds.
  - `net_wifi_iface` → first interface under `$(path /sys/class/net)/*/wireless`, or empty.
  - `net_wifi_supported` → 0 if `wpa_supplicant` is on `PATH`. A Server install only has it when Wi-Fi was configured in the installer; `netplan` cannot bring up Wi-Fi without it.
  - `net_ethernet_has_link` → 0 if any `$(path /sys/class/net)/e*/carrier` contains `1`.
  - `net_wifi_scan IFACE` → `ip link set IFACE up`, then `iw dev IFACE scan`; prints unique non-empty SSIDs, strongest signal first. Returns 1 if `iw` is missing.
  - `yaml_dq STRING` → prints STRING as a YAML double-quoted scalar (escapes `\`, `"`, control characters; non-ASCII passes through).
  - `net_wifi_write_netplan IFACE SSID PASSWORD HIDDEN` (`HIDDEN` is `0` or `1`) → `write_file /etc/netplan/90-setup-wifi.yaml 600`:
    ```yaml
    network:
      version: 2
      wifis:
        IFACE:
          dhcp4: true
          access-points:
            "SSID":
              password: "PASSWORD"
              hidden: true   # only when HIDDEN=1
    ```
    with SSID and PASSWORD passed through `yaml_dq`.
  - `net_wifi_flow` → interactive loop: pick an SSID from the scan (or type a name, flagged hidden; if no scanner, the user types it), read the password with `read -rs`, write the netplan file, `run netplan apply`, wait up to 20 s for `net_have_internet`. Retry on failure; `q` cancels with exit via `die "Cancelled. Connect to Wi-Fi or Ethernet, then re-run ./setup.sh"`.
  - `net_ensure_internet` → online: return 0. Offline with Ethernet link: say Ethernet is up but internet is not, then offer the Wi-Fi flow. Offline without Ethernet: go straight to the flow. Before any flow, if `net_wifi_supported` fails: `die` with `No internet, and this install has no Wi-Fi support (wpasupplicant is missing). Plug in Ethernet or USB tethering and re-run ./setup.sh. Next time, configure Wi-Fi in the Ubuntu installer: it then installs wpasupplicant.` In dry-run when offline: print what the flow would do (or that it would stop for lack of `wpa_supplicant`), return 0, touch nothing.

- [ ] **Step 1: Write `tests/test_net.sh`.** Stubs: `getent`, `curl`, `iw`, `ip`, `netplan`, `wpa_supplicant` (the Wi-Fi tests keep it on `PATH`; the missing-`wpa_supplicant` test removes it). Tests:
  - `test_have_internet_false_when_dns_fails` (stub `getent` exits 2) and `test_have_internet_true_when_dns_and_https_work`.
  - `test_wifi_iface_found_from_sysfs`: fixture `root/sys/class/net/wlan0/wireless/`.
  - `test_wifi_scan_lists_unique_ssids_strongest_first`: `iw` fixture has one SSID on two BSSIDs, one hidden (empty) SSID; output is the unique list in signal order.
  - `test_yaml_dq_escapes_quotes_and_backslashes` (**Review Focus 1**): `yaml_dq 'a"b\c'` prints `"a\"b\\c"`; `yaml_dq 'p#ss: word'` prints `"p#ss: word"`; `yaml_dq ' lead '` keeps both spaces; `yaml_dq 'ção'` is unchanged inside quotes.
  - `test_write_netplan_has_mode_600_and_exact_values` (**Review Focus 1**): SSID `My "Net": #1`, password `p\w"d` → file contains `"My \"Net\": #1":` and `password: "p\\w\"d"`; if `python3` with `yaml` is available, parsing returns the original strings, otherwise the check is skipped.
  - `test_write_netplan_marks_hidden_networks`.
  - `test_ensure_internet_is_noop_when_online`: no `netplan` call.
  - `test_ensure_internet_runs_wifi_flow_when_offline_and_no_ethernet`: stdin selects SSID 1 and a password; `netplan apply` is called once; the stub `curl` flips to success after that call (stateful via a file).
  - `test_ensure_internet_mentions_ethernet_when_link_up_but_offline`.
  - `test_ensure_internet_dies_with_ethernet_hint_when_wpa_supplicant_missing`: offline, no `wpa_supplicant` on `PATH`; status non-zero, output names `wpasupplicant` and `Ethernet`, no `netplan` call and no netplan file written (**Review Focus 6**).
  - `test_ensure_internet_dry_run_when_offline_writes_nothing`: no netplan file, no `netplan` call, returns 0.
  - `test_wifi_flow_cancel_dies_with_instructions`: stdin `q`; status non-zero; output contains `re-run ./setup.sh`.
- [ ] **Step 2: Run `bash tests/run.sh tests/test_net.sh`.** Expected: FAIL.
- [ ] **Step 3: Implement `lib/net.sh`** and source it from `setup.sh`. Use only netplan plus what Server ships: no `nmcli`.
- [ ] **Step 4: Run it again.** Expected: PASS.
- [ ] **Step 5: Commit** `git add -A && git commit -m "feat: connectivity check and Wi-Fi flow"`

---

### Task 5: Phase 02, upgrade and package-name validation

**Files:**
- Create: `phases/02-upgrade.sh`, `tests/test_upgrade.sh`

**Interfaces:**
- Consumes: `run`, `apt_check_candidates`, `all_packages`, `die`, `path`, `info`.
- Produces: `upgrade_missing_components` (prints, one per line, which of `universe` and `multiverse` are absent from `Components:` in `$(path /etc/apt/sources.list.d/ubuntu.sources)` and `$(path /etc/apt/sources.list)`), `upgrade_ensure_components` (for each missing one: `run add-apt-repository -y -n COMPONENT`), `phase_upgrade`: `upgrade_ensure_components`, `run apt-get update`, then `apt_check_candidates $(all_packages)`; on any missing package `die` with the names and `Package names changed in this release; edit lib/packages.sh`; only then `apt-get full-upgrade -y` (with `APT_ENV`).

- [ ] **Step 1: Write `tests/test_upgrade.sh`.** Tests:
  - `test_missing_components_detected_in_deb822_file`: fixture `Components: main restricted` → prints `universe` and `multiverse`.
  - `test_no_add_apt_repository_when_components_present`.
  - `test_phase_upgrade_aborts_before_full_upgrade_when_package_missing` (**Review Focus 5**): `apt-cache` stub reports no candidate for `showtime`; phase fails, output names `showtime`, `calls` has no `full-upgrade`.
  - `test_phase_upgrade_runs_update_then_check_then_full_upgrade_in_order`.
- [ ] **Step 2: Run `bash tests/run.sh tests/test_upgrade.sh`.** Expected: FAIL.
- [ ] **Step 3: Implement `phases/02-upgrade.sh`.**
- [ ] **Step 4: Run it again.** Expected: PASS.
- [ ] **Step 5: Commit** `git add -A && git commit -m "feat: upgrade phase with package-name validation"`

---

### Task 6: Phase 03, snaps out

**Files:**
- Create: `phases/03-snaps.sh`, `tests/test_snaps.sh`

**Interfaces:**
- Consumes: `apt_simulated_pkgs`, `apt_mark_manual`, `apt_purge`, `apt_pin_never`, `pkg_installed`, `remove_path`, `run`, `die`, `have_cmd`.
- Produces:
  - `snaps_protect_server_deps` → collects installed packages named by `Depends`/`PreDepends` lines of `apt-cache depends` for `ubuntu-server-minimal ubuntu-server ubuntu-standard ubuntu-minimal`, drops `snapd` and `landscape-common`, and `apt_mark_manual`s the rest.
  - `snaps_purge_guard` → runs `apt_simulated_pkgs purge snapd`, logs the list, and `die`s if any name does not match `^(snapd|snap.*|ubuntu-server.*|ubuntu-minimal|ubuntu-standard|lxd-installer)$`, printing the unexpected names.
  - `snaps_remove_installed_snaps` → if `snap` exists: `snap remove --purge` every listed snap, apps first, then `core*`/`bare`, then `snapd`; failures are warned, not fatal.
  - `phase_snaps` → `snaps_protect_server_deps`; `snaps_purge_guard`; `snaps_remove_installed_snaps`; `systemctl disable --now snapd.service snapd.socket snapd.seeded.service` (failures tolerated, with a comment why); `apt_purge snapd`; `apt_pin_never snapd`; `remove_path /snap /var/snap /var/lib/snapd /var/cache/snapd`.

- [ ] **Step 1: Write `tests/test_snaps.sh`.** Tests:
  - `test_protect_marks_metapackage_deps_manual_except_snapd`: `apt-cache depends` stub lists `snapd chrony netplan.io landscape-common`, all installed → `apt-mark manual chrony netplan.io`.
  - `test_guard_aborts_when_purge_would_remove_unexpected_package`: simulation prints `Remv chrony`; phase fails and no `purge` call happens.
  - `test_guard_accepts_snapd_and_server_metapackages`.
  - `test_phase_snaps_succeeds_when_snapd_already_gone` (**Review Focus 2**): no `snap` binary, nothing installed; returns 0, no `apt-get purge` call, pin file still written.
  - `test_phase_snaps_runs_cleanly_when_snap_binary_is_present_but_snapd_package_is_not` (**Review Focus 2**).
  - `test_snaps_removed_apps_first_then_bases_then_snapd`: `snap list` stub prints `lxd core24 snapd firefox`; call order is `firefox`, `lxd`, `core24`, `snapd`.
  - `test_phase_snaps_pins_snapd`: `Pin-Priority: -10`.
- [ ] **Step 2: Run `bash tests/run.sh tests/test_snaps.sh`.** Expected: FAIL.
- [ ] **Step 3: Implement `phases/03-snaps.sh`.**
- [ ] **Step 4: Run it again.** Expected: PASS.
- [ ] **Step 5: Commit** `git add -A && git commit -m "feat: snaps phase with metapackage guard"`

---

### Task 7: Phase 04, server cleanup and firewall

**Files:**
- Create: `phases/04-cleanup.sh`, `tests/test_cleanup.sh`

**Interfaces:**
- Consumes: `write_file`, `apt_install`, `apt_purge`, `pkg_installed`, `run`, `warn`, `note_summary`, `path`.
- Produces:
  - `cleanup_disable_cloud_init` → `write_file /etc/cloud/cloud-init.disabled 644` with empty content.
  - `cleanup_remove_nags` → `apt_purge landscape-common`; `run systemctl disable --now motd-news.timer`; `write_file /etc/default/motd-news 644` with `ENABLED=0`.
  - `firewall_ssh_ports` → prints each TCP port from `sshd -T` (`port N` lines), one per line; if `sshd -T` is missing, fails, or prints no port, `warn` and print `22`.
  - `firewall_apply` → in this order: `apt_install ufw`; for each port, `run ufw allow OpenSSH` when the port is 22 and `$(path /etc/ufw/applications.d/openssh-server)` exists, else `run ufw allow PORT/tcp`; read `ufw status` directly (not via `run`); if inactive: `run ufw default deny incoming`, `run ufw default allow outgoing`, `run ufw --force enable`; if active: leave policy and rules alone; `run systemctl enable ufw`; if `openssh-server` is not installed, `note_summary "ufw allows SSH but openssh-server is not installed"`.
  - `phase_cleanup` → `cleanup_disable_cloud_init`, `cleanup_remove_nags`, `firewall_apply`.

- [ ] **Step 1: Write `tests/test_cleanup.sh`.** Tests:
  - `test_cloud_init_disabled_file_written`.
  - `test_nags_removed_and_motd_news_disabled`.
  - `test_firewall_rule_added_before_enable`: in `calls`, the line with `ufw allow` precedes `ufw --force enable`.
  - `test_firewall_uses_openssh_profile_on_port_22`, `test_firewall_uses_port_rule_on_custom_port` (`sshd -T` prints `port 2222`; expects `ufw allow 2222/tcp`).
  - `test_firewall_allows_every_port_when_sshd_reports_several` (**Review Focus 4**).
  - `test_firewall_falls_back_to_22_when_sshd_is_missing_or_fails` (**Review Focus 4**): both a missing `sshd` and a stub exiting 1; still adds the rule, warns, and enables.
  - `test_firewall_leaves_policy_alone_when_already_active`: `ufw status` prints `Status: active`; no `default` or `--force enable` calls, rule still added.
  - `test_firewall_never_resets`: `calls` never contains `ufw reset`.
  - `test_firewall_installs_ufw_when_missing`.
  - `test_firewall_dry_run_makes_no_mutating_ufw_call`.
  - `test_firewall_notes_summary_when_openssh_server_missing`.
- [ ] **Step 2: Run `bash tests/run.sh tests/test_cleanup.sh`.** Expected: FAIL.
- [ ] **Step 3: Implement `phases/04-cleanup.sh`.**
- [ ] **Step 4: Run it again.** Expected: PASS.
- [ ] **Step 5: Commit** `git add -A && git commit -m "feat: server cleanup and firewall"`

---

### Task 8: Phase 05, hardware, codecs and Microsoft fonts

**Files:**
- Create: `lib/hw.sh`, `phases/05-hardware.sh`, `tests/test_hardware.sh`
- Modify: `lib/packages.sh` (add `CODEC_ELEMENTS`)

**Interfaces:**
- Consumes: `apt_install`, `apt_install_interactive`, `run`, `warn`, `note_summary`, `have_cmd`, `path`, `PKGS_HARDWARE`, `PKGS_CODECS`.
- Produces:
  - `hw_cpu_vendor` → `intel`, `amd` or `other`, from `$(path /proc/cpuinfo)` (`GenuineIntel`/`AuthenticAMD`).
  - `hw_gpu_vendors` → space-separated subset of `intel nvidia amd`, from `lspci -nn` lines whose class is `[0300]` or `[0302]` and whose vendor id is `8086`, `10de` or `1002`. Prints nothing when `lspci` is missing or fails.
  - `CODEC_ELEMENTS` (array in `lib/packages.sh`): one GStreamer element per format in the spec's codec list (H.264, HEVC, VP8/VP9, AV1, AAC, MP3, FLAC, Opus, Vorbis, ALAC; the builder picks real element names with `gst-inspect-1.0` on a VM).
  - `codecs_verify` → `gst-inspect-1.0 ELEMENT` per element; each missing one is a `warn` only.
  - `hardware_install_mscorefonts` → prints a heads-up that a licence dialog will appear and the user must accept it, then `apt_install_interactive ttf-mscorefonts-installer`; on failure `note_summary "Microsoft fonts failed to download; re-run to retry"` and returns 0. It never calls `debconf-set-selections`.
  - `phase_hardware` → `apt_install "${PKGS_HARDWARE[@]}"`; `intel-microcode` or `amd64-microcode` by `hw_cpu_vendor`; `intel-media-va-driver-non-free` when `hw_gpu_vendors` contains `intel`; `apt_install "${PKGS_CODECS[@]}"`; `hardware_install_mscorefonts`; `codecs_verify`.

- [ ] **Step 1: Write `tests/test_hardware.sh`.** Tests:
  - `test_cpu_vendor_from_cpuinfo`: fixtures for Intel, AMD, other.
  - `test_gpu_vendors_detects_intel_and_nvidia_vga_and_3d_controllers`: `lspci -nn` fixture has `[0300] … [8086:…]` and `[0302] … [10de:…]`; output contains both.
  - `test_gpu_vendors_ignores_nvidia_audio_device` (**Review Focus 3**): only `[0403] NVIDIA … Audio` → no `nvidia`.
  - `test_gpu_vendors_empty_without_lspci` (**Review Focus 3**): returns 0 and prints nothing.
  - `test_phase_hardware_installs_intel_va_driver_only_with_intel_gpu`.
  - `test_phase_hardware_picks_microcode_by_cpu_vendor`.
  - `test_mscorefonts_runs_interactively_and_never_preseeds_eula`: `calls` has no `debconf-set-selections`, and the `apt-get` stub did not see `DEBIAN_FRONTEND=noninteractive` for that call.
  - `test_mscorefonts_failure_warns_and_continues`: stub `apt-get` fails for that package; phase still returns 0, summary has the retry note.
  - `test_codecs_verify_warns_but_does_not_fail_on_missing_element`.
- [ ] **Step 2: Run `bash tests/run.sh tests/test_hardware.sh`.** Expected: FAIL.
- [ ] **Step 3: Implement `lib/hw.sh` and `phases/05-hardware.sh`.** Source `lib/hw.sh` from `setup.sh`.
- [ ] **Step 4: Run it again.** Expected: PASS.
- [ ] **Step 5: Commit** `git add -A && git commit -m "feat: hardware, codecs and Microsoft fonts"`

---

### Task 9: Phase 06, NVIDIA

**Files:**
- Create: `phases/06-nvidia.sh`, `tests/test_nvidia.sh`

**Interfaces:**
- Consumes: `hw_gpu_vendors` (Task 8), `apt_install`, `apt_has_candidate`, `ask_yes_no`, `apt_purge`, `pkg_installed`, `write_file`, `run`, `warn`, `note_summary`, `PKGS_NVIDIA`.
- Produces:
  - `nvidia_pick_driver` → the package on the `recommended` line of `ubuntu-drivers devices` (for example `nvidia-driver-580-open`); prints nothing if absent or if the name ends in `-server`.
  - `nvidia_target_kernel` → newest installed `linux-image-<version>-<flavour>` version (`sort -V` over `dpkg-query -W 'linux-image-*'`), with the flavour taken from `uname -r`; prints `<version>-<flavour>`.
  - `nvidia_signed_modules_available DRIVER` → with `X=${DRIVER#nvidia-driver-}`, `apt_has_candidate linux-modules-nvidia-$X-$(nvidia_target_kernel)`.
  - `nvidia_dkms_allowed` → 0 only if `mokutil --sb-state` succeeds and its output contains `SecureBoot disabled`. Enabled, unreadable or `mokutil` missing → 1.
  - `nvidia_install_dkms DRIVER` → with `X=${DRIVER#nvidia-driver-}`: `apt_install "$DRIVER" "nvidia-dkms-$X" linux-headers-generic`. The caller has already checked `apt_has_candidate nvidia-dkms-$X`.
  - `phase_nvidia` → if `hw_gpu_vendors` has no `nvidia`: `info` and return 0. Otherwise pick the driver; if none: `note_summary` (nouveau stays, retry with `sudo ./setup.sh` after the next driver update) and return 0. If `nvidia_signed_modules_available`: `run ubuntu-drivers install` (no `--gpgpu`, no arguments) and `warn` loudly if any `nvidia-dkms-*` package got installed anyway. Otherwise, if `nvidia_dkms_allowed` and `apt_has_candidate nvidia-dkms-$X`: `ask_yes_no "Pre-signed NVIDIA modules for kernel <kernel> are not out yet. Build them with DKMS instead? It takes a few minutes, and DKMS modules are unsigned, so Secure Boot must stay off." y`; on yes `nvidia_install_dkms`. In every other case (Secure Boot enabled or unreadable, DKMS declined, no DKMS package) skip with `note_summary` that gives the reason, says nouveau stays, and says how to retry; return 0 without prompting when DKMS is not allowed. After a successful install, `apt_install "${PKGS_NVIDIA[@]}"`, `write_file /etc/modprobe.d/nvidia-drm-modeset.conf 644` with `options nvidia-drm modeset=1` and, only if it changed, `run update-initramfs -u`. It does not touch GDM udev rules and does not force Wayland.

- [ ] **Step 1: Write `tests/test_nvidia.sh`.** Tests:
  - `test_phase_skips_without_nvidia_gpu`: no `ubuntu-drivers` call.
  - `test_pick_driver_reads_recommended_and_ignores_server_builds`.
  - `test_target_kernel_uses_newest_installed_not_running_kernel`: `uname -r` stub prints `7.0.0-12-generic`, installed images `7.0.0-12` and `7.0.0-14` → `7.0.0-14-generic`.
  - `test_installs_with_ubuntu_drivers_when_signed_modules_exist`: `calls` has `ubuntu-drivers install`, never `--gpgpu`, `switcheroo-control` installed, modprobe file written, `update-initramfs -u` called once.
  - `test_dkms_allowed_only_when_mokutil_reports_disabled`: `SecureBoot disabled` → 0; `SecureBoot enabled`, a failing `mokutil` and a missing `mokutil` → 1.
  - `test_skips_without_prompting_when_no_signed_modules_and_secure_boot_enabled` (**Review Focus 7**): stdin is `y`; `calls` has no `ubuntu-drivers install` and no `nvidia-dkms`; stdin is unread; returns 0; summary mentions `nouveau` and Secure Boot.
  - `test_skips_when_secure_boot_state_is_unreadable` (**Review Focus 7**): no `mokutil` on `PATH`; same assertions.
  - `test_dkms_fallback_after_confirmation_when_secure_boot_disabled`: `mokutil` prints `SecureBoot disabled`, no signed modules, stdin `y` → `apt-get install` receives `nvidia-driver-580-open`, `nvidia-dkms-580-open` and `linux-headers-generic`; no `ubuntu-drivers install`; modprobe file written; `update-initramfs -u` called once.
  - `test_dkms_fallback_declined_skips_and_notes_summary`: same setup, stdin `n` → no `apt-get install` of the driver, returns 0, summary mentions `nouveau`.
  - `test_warns_when_dkms_package_ends_up_installed`.
  - `test_second_run_does_not_rebuild_initramfs`: file unchanged → no `update-initramfs`.
- [ ] **Step 2: Run `bash tests/run.sh tests/test_nvidia.sh`.** Expected: FAIL.
- [ ] **Step 3: Implement `phases/06-nvidia.sh`.**
- [ ] **Step 4: Run it again.** Expected: PASS.
- [ ] **Step 5: Commit** `git add -A && git commit -m "feat: nvidia phase"`

---

### Task 10: Phase 07, Brazilian Portuguese

**Files:**
- Create: `phases/07-ptbr.sh`, `tests/test_ptbr.sh`

**Interfaces:**
- Consumes: `apt_install`, `apt_has_candidate`, `write_file`, `run`, `path`, `PKGS_PTBR`.
- Produces:
  - `ptbr_install_language_support` → `apt_install "${PKGS_PTBR[@]}"`, then installs every package printed by `check-language-support -l pt_BR` that `apt_has_candidate` accepts and that does not match `FORBIDDEN_PKG_REGEX`. Idempotent; it is called again from phase 11 so GNOME app language packs get added after the apps exist.
  - `ptbr_set_locale` → `run locale-gen pt_BR.UTF-8`; `run update-locale LANG=pt_BR.UTF-8 LANGUAGE=pt_BR:pt:en` unless `$(path /etc/default/locale)` already has `LANG=pt_BR.UTF-8`.
  - `ptbr_set_timezone` → `run timedatectl set-timezone America/Sao_Paulo` unless `timedatectl show -p Timezone --value` already prints it.
  - `ptbr_set_keyboard` → `write_file /etc/default/keyboard 644` with `XKBMODEL="abnt2"`, `XKBLAYOUT="br"`, `XKBVARIANT=""`, `XKBOPTIONS=""`, `BACKSPACE="guess"`; if changed: `run dpkg-reconfigure -f noninteractive keyboard-configuration` and `run udevadm trigger --subsystem-match=input --action=change`.
  - `phase_ptbr` → install support, set locale, timezone, keyboard.

- [ ] **Step 1: Write `tests/test_ptbr.sh`.** Tests:
  - `test_language_support_installs_core_packs_and_check_language_support_output`: stub prints `language-pack-gnome-pt-base foo-pt`; the first has a candidate, `foo-pt` does not → only the first is installed.
  - `test_language_support_never_installs_forbidden_package`: stub prints `fonts-cantarell` → not installed.
  - `test_locale_set_once`: second run with `/etc/default/locale` containing `LANG=pt_BR.UTF-8` makes no `update-locale` call.
  - `test_timezone_skipped_when_already_set`.
  - `test_keyboard_file_exact_content_and_reconfigure_only_on_change`.
- [ ] **Step 2: Run `bash tests/run.sh tests/test_ptbr.sh`.** Expected: FAIL.
- [ ] **Step 3: Implement `phases/07-ptbr.sh`.**
- [ ] **Step 4: Run it again.** Expected: PASS.
- [ ] **Step 5: Commit** `git add -A && git commit -m "feat: pt-BR phase"`

---

### Task 11: Phase 08, networking, DNS and time sync

**Files:**
- Create: `phases/08-networking.sh`, `tests/test_networking.sh`

**Interfaces:**
- Consumes: `apt_install`, `write_file`, `remove_path`, `run`, `warn`, `note_summary`, `debconf_set`, `net_have_internet` (Task 4), `path`.
- Produces:
  - `networking_switch_renderer` → `apt_install network-manager`; `write_file /etc/netplan/99-networkmanager.yaml 600` with
    ```yaml
    network:
      version: 2
      renderer: NetworkManager
    ```
    `run netplan generate`; `run netplan apply`; wait up to 30 s for `net_have_internet`. If it never returns: `remove_path /etc/netplan/99-networkmanager.yaml`, `run netplan apply`, and `die "NetworkManager switch lost connectivity; rolled back"`. Skips everything when the file exists and `systemctl is-active NetworkManager` is true. The Wi-Fi profile from Task 4 is left as a netplan definition (my call: no YAML parsing; the README says it appears in GNOME Settings but edits to that one profile are not persistent).
  - `dns_apply_cloudflare` → warn if `readlink -f $(path /etc/resolv.conf)` is not `/run/systemd/resolve/stub-resolv.conf`; `write_file /etc/systemd/resolved.conf.d/10-cloudflare.conf 644` with exactly
    ```ini
    [Resolve]
    DNS=1.1.1.1 1.0.0.1 2606:4700:4700::1111 2606:4700:4700::1001
    Domains=~.
    ```
    If changed: `run systemctl restart systemd-resolved`, then one `resolvectl query --legend=no archive.ubuntu.com` (read-only, skipped in dry-run). If that fails: `remove_path` the drop-in, restart resolved again, `note_summary "This network seems to block Cloudflare DNS; the drop-in was removed"`.
  - `ntp_apply_ntpbr` → `apt_install chrony`; if `$(path /etc/chrony/sources.d/ubuntu-ntp-pools.sources)` exists: `debconf_set chrony chrony/configure_ubuntu_pools_in_sourcesd boolean false` then `run dpkg-reconfigure -f noninteractive chrony`. `write_file /etc/chrony/sources.d/ntp-br.sources 644` with exactly (newline-terminated):
    ```
    server a.st1.ntp.br iburst nts
    server c.st1.ntp.br iburst nts
    server d.st1.ntp.br iburst nts
    server e.st1.ntp.br iburst nts
    server gps.nu.ntp.br iburst nts
    server gps.jd.ntp.br iburst nts
    server gps.ce.ntp.br iburst nts
    server a.ntp.br iburst
    server b.ntp.br iburst
    server c.ntp.br iburst
    ```
    Then `write_file /etc/NetworkManager/dispatcher.d/20-chrony-dhcp 755` with a two-line `#!/bin/sh` / `exit 0` script (shadows the packaged DHCP-NTP script), `remove_path /run/chrony-dhcp`, and when anything changed `run systemctl restart chrony`. `/etc/chrony/chrony.conf` is left alone.
  - `phase_networking` → `networking_switch_renderer`; `dns_apply_cloudflare`; `ntp_apply_ntpbr`.

- [ ] **Step 1: Write `tests/test_networking.sh`.** Tests (redefine `net_have_internet` as a shell function inside tests):
  - `test_renderer_file_written_mode_600_then_generate_then_apply`: call order `netplan generate` before `netplan apply`.
  - `test_renderer_rolls_back_when_internet_lost`: `net_have_internet() { return 1; }` with a short wait override (`NET_WAIT_SECONDS=1`); the file is gone, `netplan apply` ran twice, status non-zero.
  - `test_renderer_skipped_when_already_active`.
  - `test_dns_dropin_has_exact_content`.
  - `test_dns_dropin_removed_when_test_lookup_fails`: `resolvectl` stub exits 1 → file removed, resolved restarted twice, summary note present.
  - `test_dns_unchanged_second_run_does_not_restart_resolved`.
  - `test_dns_dry_run_writes_nothing_and_runs_no_lookup`.
  - `test_ntp_sources_file_has_exact_content`.
  - `test_ntp_disables_ubuntu_pools_via_debconf_then_reconfigure_when_file_present`; `test_ntp_skips_debconf_when_ubuntu_pools_file_absent`.
  - `test_ntp_shadows_dhcp_dispatcher_script`: file executable with `exit 0`.
  - `test_ntp_does_not_edit_chrony_conf` and `test_ntp_second_run_does_not_restart_chrony`.
- [ ] **Step 2: Run `bash tests/run.sh tests/test_networking.sh`.** Expected: FAIL.
- [ ] **Step 3: Implement `phases/08-networking.sh`.** `NET_WAIT_SECONDS` defaults to 30.
- [ ] **Step 4: Run it again.** Expected: PASS.
- [ ] **Step 5: Commit** `git add -A && git commit -m "feat: networking, cloudflare dns, ntp.br"`

---

### Task 12: Phase 09, GNOME

**Files:**
- Create: `phases/09-gnome.sh`, `tests/test_gnome.sh`

**Interfaces:**
- Consumes: `apt_simulated_pkgs`, `apt_install`, `apt_purge`, `apt_pin_never`, `pkg_installed`, `die`, `FORBIDDEN_PKG_REGEX`, `PKGS_GNOME`.
- Produces:
  - `gnome_forbidden_in` → reads package names on stdin, prints those matching `FORBIDDEN_PKG_REGEX`.
  - `gnome_purge_cantarell` → `apt_purge fonts-cantarell`; `apt_pin_never fonts-cantarell`.
  - `gnome_install` → `apt_simulated_pkgs install "${PKGS_GNOME[@]}"`; if it fails or lists forbidden packages, retry the simulation with `--no-install-recommends`; if still forbidden or failing, `die` listing them. Then `apt_install` (with `--no-recommends` only if the retry was the one that passed).
  - `phase_gnome` → `gnome_purge_cantarell` (before the simulation, so apt cannot pick it), then `gnome_install`. No font overrides are written.

- [ ] **Step 1: Write `tests/test_gnome.sh`.** Tests:
  - `test_forbidden_filter_flags_yaru_cantarell_ubuntu_session`.
  - `test_gnome_install_uses_normal_install_when_simulation_is_clean`: no `--no-install-recommends` in `calls`.
  - `test_gnome_install_retries_without_recommends_when_simulation_pulls_forbidden_package`: first simulation prints `Inst yaru-theme-gnome-shell`, second is clean → real install uses `--no-install-recommends`.
  - `test_gnome_install_dies_when_both_simulations_are_forbidden`: no real install call.
  - `test_cantarell_purged_and_pinned_before_install`: order in `calls`, pin file has `Package: fonts-cantarell`.
  - `test_gnome_list_contains_gnome_shell_gdm3_and_gnome_session`.
- [ ] **Step 2: Run `bash tests/run.sh tests/test_gnome.sh`.** Expected: FAIL.
- [ ] **Step 3: Implement `phases/09-gnome.sh`.**
- [ ] **Step 4: Run it again.** Expected: PASS.
- [ ] **Step 5: Commit** `git add -A && git commit -m "feat: gnome phase"`

---

### Task 13: Phase 10, Flatpak and AppImage

**Files:**
- Create: `phases/10-flatpak.sh`, `tests/test_flatpak.sh`
- Modify: `lib/packages.sh` (add `FLATPAK_APPS=(it.mijorus.gearlever org.gnome.Decibels)`)

**Interfaces:**
- Consumes: `apt_install`, `apt_purge`, `pkg_installed`, `run`, `warn`, `PKGS_FLATPAK`, `FLATPAK_APPS`.
- Produces:
  - `flatpak_setup_flathub` → `run flatpak remote-add --system --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo`.
  - `flatpak_install_apps` → for each ID in `FLATPAK_APPS` not already installed (`flatpak info --system ID`): `run flatpak install --system -y --noninteractive flathub ID`. Must not need a graphical session.
  - `flatpak_install_codecs` → for each branch of `org.freedesktop.Platform` found in `flatpak list --system --runtime --columns=application,branch`: `run flatpak install --system -y --noninteractive flathub org.freedesktop.Platform.ffmpeg-full//BRANCH`; also `org.freedesktop.Platform.openh264`. Failures only `warn`.
  - `phase_flatpak` → `apt_install "${PKGS_FLATPAK[@]}"`; `apt_purge gnome-software-plugin-snap` (only if present); `flatpak_setup_flathub`; `flatpak_install_apps`; `flatpak_install_codecs`. It does not touch AppArmor settings.

- [ ] **Step 1: Write `tests/test_flatpak.sh`.** Tests:
  - `test_flathub_remote_added_system_wide_before_any_install`.
  - `test_apps_already_installed_are_skipped`: `flatpak info` stub succeeds for Gear Lever → only Decibels is installed.
  - `test_codec_extension_installed_for_each_runtime_branch`: runtime branches `24.08` and `25.08` → two `ffmpeg-full//…` installs.
  - `test_codec_failure_only_warns`: install stub exits 1 for `ffmpeg-full`; phase returns 0.
  - `test_snap_plugin_purged_when_present`.
  - `test_libfuse2t64_installed_and_legacy_fuse_not`: `calls` contains `libfuse2t64` and no ` fuse ` package.
- [ ] **Step 2: Run `bash tests/run.sh tests/test_flatpak.sh`.** Expected: FAIL.
- [ ] **Step 3: Implement `phases/10-flatpak.sh`.**
- [ ] **Step 4: Run it again.** Expected: PASS.
- [ ] **Step 5: Commit** `git add -A && git commit -m "feat: flatpak, gear lever, decibels, codec extensions"`

---

### Task 14: Phase 11, switch, final checks, summary

**Files:**
- Create: `phases/11-switch.sh`, `tests/test_switch.sh`

**Interfaces:**
- Consumes: `ptbr_install_language_support` (Task 10), `pkg_installed`, `run`, `die`, `warn`, `ask_yes_no`, `print_summary_notes`, `debconf_set`, `path`, `FORBIDDEN_PKG_REGEX`.
- Produces:
  - `switch_final_checks` → `die` if `fonts-cantarell` or `snapd` is installed; `warn` for any installed package matching `^(ubuntu-desktop.*|ubuntu-session|yaru-.*)$`; `warn` if `fc-match Arial` does not print a line containing `Arial`.
  - `switch_set_graphical` → if `$(path /etc/X11/default-display-manager)` does not hold `/usr/sbin/gdm3`: `debconf_set shared shared/default-x-display-manager select gdm3` and `run dpkg-reconfigure -f noninteractive gdm3`; `run systemctl enable gdm3`; `run systemctl set-default graphical.target`. It does not start GDM.
  - `phase_switch` → `ptbr_install_language_support`; `switch_final_checks`; `switch_set_graphical`; `print_summary_notes`; `ask_yes_no "Reboot now?" n` and, on yes, `run systemctl reboot`.

- [ ] **Step 1: Write `tests/test_switch.sh`.** Tests:
  - `test_final_checks_fail_loudly_when_cantarell_installed`.
  - `test_final_checks_fail_when_snapd_installed`.
  - `test_final_checks_warn_but_pass_for_yaru_and_missing_arial`.
  - `test_set_graphical_enables_gdm3_then_sets_default_target`.
  - `test_set_graphical_reconfigures_gdm3_only_when_not_default_display_manager`.
  - `test_phase_switch_runs_language_support_before_checks`: order via `calls`.
  - `test_phase_switch_reboots_only_on_yes`: stdin `n` → no `systemctl reboot`; `y` → one.
  - `test_phase_switch_dry_run_never_reboots`.
- [ ] **Step 2: Run `bash tests/run.sh tests/test_switch.sh`.** Expected: FAIL.
- [ ] **Step 3: Implement `phases/11-switch.sh`.**
- [ ] **Step 4: Run it again.** Expected: PASS.
- [ ] **Step 5: Commit** `git add -A && git commit -m "feat: switch to graphical target, final checks"`

---

### Task 15: Wiring, end-to-end dry-run, README

**Files:**
- Modify: `setup.sh` (confirm `PHASE_ORDER`, sourcing, summary, `--log`)
- Create: `tests/test_e2e.sh`, `README.md`

**Interfaces:**
- Consumes: everything above.
- Produces: `README.md` with these sections: what it does and the 11 phases; usage (`sudo ./setup.sh`, `--dry-run`, `--log`, log default); attended-run note; recovery (`systemctl set-default multi-user.target` then reboot if the graphical session is broken; removing `/etc/systemd/resolved.conf.d/10-cloudflare.conf` for captive portals, split-horizon DNS and VPNs, and how to opt in to DoT with `DNSOverTLS=yes` and `1.1.1.1#cloudflare-dns.com`; how to retry NVIDIA; why DKMS modules stop loading if Secure Boot is ever turned on, and how to switch to the signed `linux-modules-nvidia-*` package); how to add a ufw rule for a service; AppImage notes (the two per-app AppArmor fixes: a small profile for that AppImage, or `--no-sandbox` as a last resort); the netplan-defined Wi-Fi profile caveat; the manual verification checklist, copied from "Success looks like" in `docs/design.md`; a short "unverified on real hardware" list copied from the same doc's "Unverified" section; a "Dell G15 5530 notes" section copied from "What the probe showed" (discrete-GPU mode makes NVIDIA display-critical, leave the BIOS storage mode on Intel VMD/RST "RAID On", configure Wi-Fi in the installer so `wpasupplicant` is present, re-run `probe/probe-machine.sh` on the fresh Server install before `setup.sh`).

- [ ] **Step 1: Write `tests/test_e2e.sh`.** Build a sandbox that looks like a fresh Server with an NVIDIA laptop: `os-release` 26.04, `lspci` stub with Intel VGA plus NVIDIA 3D controller, read-only stubs (`dpkg-query`, `apt-cache`, `apt-get -s`, `ufw status`, `getent`, `curl`, `sshd`, `systemctl is-active`…) and recording stubs for everything mutating. Tests:
  - `test_dry_run_exits_zero_and_executes_no_mutating_command`: run `bash setup.sh --dry-run`; status 0; `calls` has no `apt-get install|purge|full-upgrade`, `netplan apply`, `ufw allow|default|enable`, `flatpak install|remote-add`, `ubuntu-drivers install`, `snap remove`, `systemctl enable|disable|set-default|restart|reboot`, `dpkg-reconfigure`, `locale-gen`; and `find $SETUP_ROOT -type f` lists only the fixture files created before the run (the log lives outside `$SETUP_ROOT`).
  - `test_dry_run_log_names_every_phase`: log contains `preflight`, `upgrade`, `snaps`, `cleanup`, `hardware`, `nvidia`, `ptbr`, `networking`, `gnome`, `flatpak`, `switch`.
  - `test_real_run_twice_leaves_written_files_untouched`: run without `--dry-run` with permissive stubs; checksum and mtime of every file under `$SETUP_ROOT` are identical after the second run (stdin answers `n` to the reboot prompt).
  - `test_no_package_list_entry_is_forbidden_and_script_never_calls_autoremove_or_ufw_reset`: `calls` from the real run contains neither.
- [ ] **Step 2: Run `bash tests/run.sh tests/test_e2e.sh`.** Expected: FAIL, usually from a read-only command with no stub; add the stub, not an exception in the script.
- [ ] **Step 3: Fix wiring in `setup.sh`** as the failures show; write `README.md`.
- [ ] **Step 4: Run `bash tests/run.sh`; run `bash -n setup.sh lib/*.sh phases/*.sh`; run `shellcheck setup.sh lib/*.sh phases/*.sh` if installed.** Expected: all PASS and no syntax errors.
- [ ] **Step 5: Commit** `git add -A && git commit -m "feat: wiring, end-to-end dry-run test, README"`

---

## Self-Review

- **Spec coverage:** goals map to tasks: GDM/GNOME and fonts (12, 14), snaps and the metapackage guard (6), NVIDIA (9), pt-BR/ABNT2 (10), Flatpak/AppImage (13), codecs and MS fonts (8, 13), firewall (7), connectivity and Wi-Fi (4), DNS and NTP (11), upgrade and components (5), re-run and dry-run (1, 15), README with checklist and opt-ins (15). Non-goals have no tasks, as intended.
- **Names:** `phase_*` names, `run`/`write_file`/`remove_path`, `apt_*`, `net_*`, `hw_*` are used identically across tasks. `PKGS_*` arrays and `FORBIDDEN_PKG_REGEX` are defined in Task 2 and consumed in 8, 9, 10, 12, 13, 14.
- **Left to the builder (by design):** exact 26.04 package names (Task 5 fails fast on a wrong one), real GStreamer element names, and everything under the spec's "Unverified". NVIDIA, the netplan switch and the chrony/NetworkManager shadowing can only be proven on the real laptop; the README says so.
- **Not in the spec, decided here:** `git init` in Task 1; the netplan-defined Wi-Fi profile is kept as is; the NetworkManager dispatcher script is shadowed by a no-op file rather than a `/dev/null` symlink.
