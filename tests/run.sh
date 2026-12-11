#!/usr/bin/env bash
#
# Offline tests for dk's safety checks. Sources the script with fake diskutil/sudo
# on PATH and stubbed functions, so no test touches a real disk or asks for sudo.
# Usage: tests/run.sh
#
# Stubs shadow dk's functions and run from inside them; PATH is narrowed on purpose; dk_run snippets are eval'd.
# shellcheck disable=SC2329,SC2123,SC2016
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/dk-tests.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# Fail-safe shims: if a stub below is ever missed, these refuse instead of reaching the real tool.
mkdir -p "$work/shims"
for t in diskutil sudo launchctl ddrescue sgdisk mkntfs mke2fs; do
  printf '#!/bin/sh\necho "test shim: refusing to run %s" >&2\nexit 1\n' "$t" >"$work/shims/$t"
  chmod +x "$work/shims/$t"
done
export PATH="$work/shims:$PATH"

# shellcheck source=/dev/null
source "$here/../drivekit"
set +e

pass=0 fail=0 skip=0
check() { # $1 = description, rest = command that must succeed
  local d="$1"; shift
  if ( "$@" ) >"$work/out" 2>&1; then pass=$((pass+1)); echo "ok    $d"
  else fail=$((fail+1)); echo "FAIL  $d"; sed 's/^/      /' "$work/out"; fi
}
skip() { skip=$((skip+1)); echo "skip  $1"; }

# ---------- root daemon: only root-owned tools ----------
t_root_owned_accepted() { PATH=/usr/bin; [[ "$(_trusted_tool cmp)" == /usr/bin/cmp ]]; }
t_user_owned_refused() {
  mkdir -p "$work/ubin"; cp /usr/bin/true "$work/ubin/ntfs-3g"
  PATH="$work/ubin"; ! _trusted_tool ntfs-3g
}
t_world_writable_refused() { ! _root_owned_chain /private/tmp; }
t_symlink_refused() { ! _root_owned_chain /etc/hosts; }   # /etc is a root-owned symlink
t_user_lib_refused() {
  mkdir -p "$work/ulib"; : >"$work/ulib/libevil.dylib"
  otool() { printf '      cmd LC_LOAD_DYLIB\n  cmdsize 56\n     name %s (offset 24)\n' "$work/ulib/libevil.dylib"; }
  PATH=/usr/bin; ! _trusted_tool cmp
}
t_reconcile_fails_closed() {
  mkdir -p "$work/ubin"; cp /usr/bin/true "$work/ubin/ntfs-3g"; cp /usr/bin/true "$work/ubin/ntfsfix"
  PATH="/usr/bin:/bin:$work/ubin"
  external_partitions() { echo disk9s1; }
  do_mount_ntfs() { echo "MOUNTED $1"; }
  out="$(daemon_reconcile 2>&1)"; rc=$?
  (( rc != 0 )) && [[ "$out" != *MOUNTED* && "$out" == *"Refusing to run ntfs-3g as root"* ]]
}
t_plist_has_minimal_path() {
  sudo() { if [[ "$1" == tee ]]; then cat >"$work/plist"; fi; }
  require_stack_for() { :; }; _stage_tools() { :; }; _trusted_tool() { :; }; _daemon_tools_ok() { :; }; kmutil() { :; }
  cmd_automount enable >/dev/null 2>&1
  [[ "$(plutil -extract EnvironmentVariables.PATH raw -o - "$work/plist")" == "$DAEMON_PATH" ]] \
    && [[ "$DAEMON_PATH" != *homebrew* ]]
}
t_daemon_path_root_owned() {
  local d IFS=:
  for d in $DAEMON_PATH; do [[ "$d" == "$DAEMON_TOOLS_DIR/bin" ]] || _root_owned_chain "$d" || return 1; done
}
t_stage_relinks_tools() {
  sudo() { "$@"; }
  _stage_tools "$work/stage" ntfs-3g ntfsfix || return 1
  local f d
  for f in "$work/stage"/bin/* "$work/stage"/lib/*; do
    while IFS= read -r d; do
      [[ -z "$d" || "$d" == "$work/stage/"* ]] || _root_owned_chain "$d" \
        || { echo "$f still loads user-writable $d"; return 1; }
    done <<< "$(_macho_deps "$f")"
  done
  compgen -G "$work/stage/lib/libntfs-3g.*.dylib" >/dev/null || return 1
  for f in "$work/stage"/bin/* "$work/stage"/lib/*; do
    strings -a "$f" | grep -q /opt/homebrew && { echo "$f still embeds a Homebrew path"; return 1; }
    ! _user_paths "$f" | grep -qvF "$work/stage/" || { echo "$f still embeds a user-writable path"; return 1; }
  done
  strings -a "$work/stage/bin/ntfs-3g" | grep -qE "^$DAEMON_TOOLS_DIR/none/+(ntfs-plugin-%08lx\.so)?\$" \
    || { echo "plugin dir not patched"; return 1; }
  "$work/stage/bin/ntfsfix" -V 2>&1 | grep -qi ntfsfix || return 1   # dyld resolved the relinked libraries
  "$work/stage/bin/ntfs-3g" --version 2>&1 | grep -qi ntfs-3g        # and the patched binary still runs
}
t_daemon_check_skips_xcode_tools() {
  otool() { touch "$work/xcode_called"; }; strings() { touch "$work/xcode_called"; }
  DAEMON_TOOLS_DIR=/usr; PATH=/usr/bin
  DAEMON_TOOLS=(cmp); : "${DAEMON_TOOLS[@]}"
  find() { printf '/usr/bin/cmp\n'; }
  DAEMON_DEPS_LIST="$work/deps.list"; printf '/usr/bin/true\n' >"$DAEMON_DEPS_LIST"
  _daemon_tools_ok || return 1
  [[ ! -e "$work/xcode_called" ]] || return 1
  mkdir -p "$work/ubin"; : >"$work/ubin/planted"
  find() { printf '/usr/bin/cmp\n%s\n' "$work/ubin/planted"; }
  ! _daemon_tools_ok 2>/dev/null
}
t_daemon_checks_outside_deps() {
  DAEMON_TOOLS_DIR=/usr; PATH=/usr/bin; find() { printf '/usr/bin/cmp\n'; }
  DAEMON_TOOLS=(cmp); : "${DAEMON_TOOLS[@]}"
  mkdir -p "$work/ulib"; : >"$work/ulib/libswapped.dylib"
  DAEMON_DEPS_LIST="$work/deps.list"
  printf '/usr/bin/true\n%s\n' "$work/ulib/libswapped.dylib" >"$DAEMON_DEPS_LIST"
  ! _daemon_tools_ok 2>/dev/null || { echo "accepted a library in a user-owned folder"; return 1; }
  rm -f "$DAEMON_DEPS_LIST"
  ! _daemon_tools_ok 2>/dev/null || { echo "accepted a missing manifest"; return 1; }
}
t_stage_records_outside_deps() {
  sudo() { "$@"; }
  _stage_tools "$work/stage2" ntfs-3g ntfsfix || return 1
  [[ -f "$work/stage2/deps.list" ]] || return 1
  local f d
  for f in "$work/stage2"/bin/* "$work/stage2"/lib/*; do
    while IFS= read -r d; do   # every link that leaves the folder must be in the manifest
      [[ -z "$d" || "$d" == "$work/stage2/"* ]] || grep -qxF "$d" "$work/stage2/deps.list" || { echo "$d not recorded"; return 1; }
    done <<< "$(_macho_deps "$f")"
  done
}
t_probe_skips_strings() {
  strings() { touch "$work/xcode_called"; }
  sudo() { [[ "$*" == *count=1* && "$*" == *bs=8* ]] && printf '\353R\220NTFS    '; }
  [[ "$(probe_signature disk9s1)" == ntfs && ! -e "$work/xcode_called" ]]
}
t_enable_checks_parent_first() {
  DAEMON_TOOLS_DIR="$work/userdir/drivekit"; mkdir -p "$work/userdir"
  sudo() { touch "$work/sudo_called"; }; require_stack_for() { :; }; kmutil() { :; }
  local out; out="$(cmd_automount enable 2>&1)"
  [[ "$out" == *"not root-owned and protected"* && ! -e "$work/sudo_called" ]]
}

if [[ "$DK_OS" == Darwin ]]; then
  check "root daemon accepts a root-owned tool" t_root_owned_accepted
  check "root daemon refuses a user-owned tool" t_user_owned_refused
  check "root daemon refuses a world-writable folder" t_world_writable_refused
  check "root daemon refuses a path through a symlink" t_symlink_refused
  check "root daemon refuses a tool loading a user-owned library" t_user_lib_refused
  check "daemon mounts nothing when its tools are untrusted" t_reconcile_fails_closed
  check "daemon plist sets a PATH without user-writable dirs" t_plist_has_minimal_path
  check "every system dir on the daemon PATH is root-owned" t_daemon_path_root_owned
  if command -v ntfs-3g >/dev/null && command -v ntfsfix >/dev/null && command -v install_name_tool >/dev/null; then
    check "automount enable stages ntfs-3g relinked, with no user-writable embedded paths" t_stage_relinks_tools
  else skip "staging (ntfs-3g or install_name_tool not installed)"; fi
  check "the daemon re-check runs no otool or strings" t_daemon_check_skips_xcode_tools
  check "the daemon refuses an outside library in a user-owned folder, or no manifest" t_daemon_checks_outside_deps
  if command -v ntfs-3g >/dev/null && command -v install_name_tool >/dev/null; then
    check "staging records every library left outside the folder" t_stage_records_outside_deps
  else skip "manifest (ntfs-3g or install_name_tool not installed)"; fi
  check "NTFS signature probe does not use strings" t_probe_skips_strings
  check "automount enable checks the parent folder before any sudo write" t_enable_checks_parent_first
else
  skip "root-ownership checks are macOS-only (the daemon is macOS-only)"
fi

# ---------- temp files ----------
t_stuck_flag_private() {
  [[ "$DK_DU_STUCK" == "$DK_TMP/"* && -d "$DK_TMP" && ! -L "$DK_TMP" ]] || return 1
  [[ "$(stat -f '%Lp' "$DK_TMP" 2>/dev/null || stat -c '%a' "$DK_TMP")" == 700 ]]
}
t_stuck_flag_crosses_subshells() {
  : "$(: >"$DK_DU_STUCK"; exit 1)"
  [[ -e "$DK_DU_STUCK" ]] && ! ( _du list 2>/dev/null ) || return 1
  rm -f "$DK_DU_STUCK"   # the flag is a real file, so clear it for the tests after this one
}
t_tmp_removed_on_exit() {
  local d; d="$(bash -c 'source "$1"; printf %s "$DK_TMP"' _ "$here/../drivekit")"
  [[ -n "$d" && ! -e "$d" ]]
}
t_bench_ignores_planted_file() {
  local vol="$work/vol" victim="$work/victim"   # not "mp": cmd_benchmark's own local would shadow it
  mkdir -p "$vol"; echo keep >"$victim"; ln -s "$victim" "$vol/dk_bench.tmp"
  expand_single() { printf disk9s1; }; mount_point_of() { printf '%s' "$vol"; }
  sudo() { :; }; parse_dd_rate() { echo 1; }
  dd() { local a; for a; do [[ "$a" != of=* ]] || { echo "${a#of=}" >"$work/dd_of"; echo x >"${a#of=}"; }; done; }
  cmd_benchmark disk9s1 --write >/dev/null || return 1
  [[ "$(cat "$victim")" == keep ]] && [[ "$(cat "$work/dd_of")" == "$vol/dk_bench."?????? ]] \
    && [[ "$(ls "$vol")" == dk_bench.tmp ]]   # only the planted link is left
}
t_clone_map_not_in_tmp() {
  [[ "$(scratch_map disk9 disk8)" == "$DK_STATE_DIR/clone-disk9-disk8.map" && "$DK_STATE_DIR" == /var/* ]]
}
check "diskutil-stuck flag lives in a private mktemp dir" t_stuck_flag_private
check "a timeout flagged in a subshell stops later diskutil calls" t_stuck_flag_crosses_subshells
check "the private temp dir is removed on exit" t_tmp_removed_on_exit
check "benchmark writes a fresh mktemp file, not a planted symlink" t_bench_ignores_planted_file
check "clone map lives in the root-only state dir" t_clone_map_not_in_tmp

# ---------- terminal escapes ----------
evil=$'/Volumes/a b\033]0;pwn\007\n\xc2\x9b31mc'
t_clean_strips_controls() {
  [[ "$(_clean "$evil")" == '/Volumes/a b]0;pwn 31mc' ]]
}
t_list_prints_no_escapes() {
  external_partitions() { echo disk9s1; }; part_kind() { echo ntfs; }
  volume_label() { echo x; }; mount_point_of() { printf '%s' "$evil"; }
  local row; row="$(cmd_list | tail -1)"   # the header row carries dk's own bold codes
  [[ "$row" == *pwn* ]] && ! printf '%s' "$row" | LC_ALL=C grep -q $'[\001-\010\013-\037\177]' \
    && ! printf '%s' "$row" | LC_ALL=C grep -q $'\xc2[\x80-\x9f]'
}
t_unmount_hint_is_quoted() {
  external_partitions() { echo disk9s1; }; mount_point_of() { printf '%s' "$evil"; }
  part_info() { printf false; }; have() { return 1; }; sudo() { return 1; }; diskutil() { return 1; }
  local hint; hint="$(cmd_unmount 2>&1 | grep 'lsof +D')"
  [[ "$hint" == *"sudo lsof +D \$'/Volumes/a b\\E]0;pwn\\a\\n"* && "$hint" != *$'\033'* ]]
}
check "_clean strips C0, DEL and C1 controls" t_clean_strips_controls
check "dk list prints mount points without control characters" t_list_prints_no_escapes
check "unmount hint shell-quotes the mount point" t_unmount_hint_is_quoted

# ---------- internal-disk guard fails closed ----------
dk_run() { # run a snippet in a fresh shell with dk sourced, so set -e acts as it does for real
  bash -c 'source "$1"; eval "$2"' _ "$here/../drivekit" "$1"
}
t_unknown_is_internal() {
  part_info() { printf ''; }; ! is_external disk9 || return 1
  part_info() { printf true; }; ! is_external disk9 || return 1
  part_info() { printf false; }; is_external disk9
}
t_format_refuses_unknown() {
  local out; out="$(dk_run 'part_info() { :; }; _dev_exists() { :; }; cmd_format disk9 exfat; echo REACHED' 2>&1)"
  [[ "$out" == *"could not confirm it is external"* && "$out" != *REACHED* ]]
}
t_partition_refuses_unknown() {
  local out; out="$(dk_run 'part_info() { :; }; _dev_exists() { :; }; part_delete disk9s1; echo REACHED' 2>&1)"
  [[ "$out" == *"could not confirm it is external"* && "$out" != *REACHED* ]]
}
t_clone_refuses_unknown_target() {
  local out; out="$(dk_run 'part_info() { case "$1" in disk9*) printf false ;; esac; }
    _dev_exists() { :; }; have() { :; }; ensure_unmounted() { :; }; cmd_clone disk9 -o disk8; echo REACHED' 2>&1)"
  [[ "$out" == *"Target disk8 is internal, or dk could not confirm"* && "$out" != *REACHED* ]]
}
t_mount_rechecks_each_id() {
  external_partitions() { printf 'disk9s1\ndisk0s2\n'; }
  part_info() { case "$1" in disk9s1) printf false ;; *) printf true ;; esac; }
  part_kind() { echo ntfs; }; require_stack_for() { :; }
  do_mount_ntfs() { echo "MOUNTED $1"; }
  local out; out="$(cmd_mount 2>&1)"
  [[ "$out" == *"MOUNTED disk9s1"* && "$out" != *"MOUNTED disk0s2"* && "$out" == *"Skipping disk0s2"* ]]
}
t_unmount_rechecks_each_id() {
  external_partitions() { printf 'disk9s1\ndisk0s2\n'; }
  part_info() { case "$1" in disk9s1) printf false ;; *) printf true ;; esac; }
  mount_point_of() { printf '/Volumes/%s' "$1"; }
  have() { return 1; }; sudo() { echo "UMOUNT $*"; }
  local out; out="$(cmd_unmount 2>&1)"
  [[ "$out" == *"UMOUNT umount /Volumes/disk9s1"* && "$out" != *disk0s2\)* && "$out" == *"Skipping disk0s2"* ]]
}
t_recover_cleans_tmp() {
  mkdir -p "$work/py"; printf '#!/bin/sh\n[ -e "$DK_TMP_SEEN" ] && echo KEPT || echo GONE\n' >"$work/py/python3"
  chmod +x "$work/py/python3"
  local out; out="$(cd "$here/.." && PATH="$work/py:$PATH" dk_run 'export DK_TMP_SEEN="$DK_TMP"; cmd_recover scan x' 2>&1)"
  [[ "$out" == GONE ]]
}
t_reconcile_rechecks_each_id() {
  external_partitions() { printf 'disk9s1\ndisk0s2\n'; }
  part_info() { case "$1" in disk9s1) printf false ;; *) printf '' ;; esac; }
  _daemon_tools_ok() { :; }; part_kind() { echo ntfs; }
  do_mount_ntfs() { echo "MOUNTED $1"; }
  local out; out="$(daemon_reconcile 2>&1)"
  [[ "$out" == *"MOUNTED disk9s1"* && "$out" != *"MOUNTED disk0s2"* ]]
}
check "an unknown Internal value counts as internal" t_unknown_is_internal
check "format refuses a disk it cannot confirm is external" t_format_refuses_unknown
check "partition delete refuses a disk it cannot confirm is external" t_partition_refuses_unknown
check "clone refuses a target it cannot confirm is external" t_clone_refuses_unknown_target
check "dk mount with no id re-checks every listed id" t_mount_rechecks_each_id
check "the daemon re-checks every listed id" t_reconcile_rechecks_each_id
check "dk unmount with no id re-checks every listed id" t_unmount_rechecks_each_id
check "dk recover removes the private temp dir before exec" t_recover_cleans_tmp

echo
echo "$pass passed, $fail failed, $skip skipped"
(( fail == 0 ))
