#!/bin/bash
# Removes Toko and restores Claude Code's previous status line.
#
#   --yes      don't ask first
#   --dry-run  only show what would happen
#   --purge    also delete the settings backups that Toko made
#
# Claude Code itself, its sign-in and its session files are never touched.
set -euo pipefail

identifier="io.github.toko.Toko"
support="${TOKO_SUPPORT_DIR:-$HOME/Library/Application Support/Toko}"
config="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
folder="${TOKO_INSTALL_DIR:-$HOME/Applications}"
# Set by the tests, so they can't quit or delete a Toko that is really installed.
sandbox="${TOKO_SANDBOX:-}"
yes=false; dry=false; purge=false

for argument in "$@"; do
  case "$argument" in
    --yes) yes=true ;;
    --dry-run) dry=true ;;
    --purge) purge=true ;;
    *) echo "usage: uninstall.sh [--yes] [--dry-run] [--purge]" >&2; exit 64 ;;
  esac
done

# Only an app that says it is Toko gets deleted.
is_toko() { grep -q "<string>$identifier</string>" "$1/Contents/Info.plist" 2>/dev/null; }

system="/Applications"
if [ -n "$sandbox" ]; then system="$folder"; fi

apps=()
for app in "$folder/Toko.app" "$system/Toko.app"; do
  if is_toko "$app"; then
    # Skip the second mention when both names are the same folder.
    if [ "${#apps[@]}" -eq 0 ] || [ "${apps[0]}" != "$app" ]; then apps+=("$app"); fi
  fi
done

helper=""
if [ -x "$support/bin/toko-helper" ]; then
  helper="$support/bin/toko-helper"
elif [ "${#apps[@]}" -gt 0 ]; then
  helper="${apps[0]}/Contents/MacOS/toko-helper"
fi

# The settings folder Toko used may differ from this shell's.
if [ -n "$helper" ]; then
  settings="$("$helper" settings-path 2>/dev/null || true)"
  if [ -n "$settings" ]; then config="$(dirname "$settings")"; fi
fi

backups=()
for backup in "$config"/settings.json.toko-backup-*; do
  if [ -f "$backup" ]; then backups+=("$backup"); fi
done

echo "This will:"
echo "  - quit Toko, stop opening it at login, and restore the previous Claude Code status line"
if [ "${#apps[@]}" -gt 0 ]; then printf '  - delete %s\n' "${apps[@]}"; fi
if [ -d "$support" ]; then echo "  - delete Toko's data in $support"; fi
if [ "${#backups[@]}" -gt 0 ]; then
  if $purge; then printf '  - delete %s\n' "${backups[@]}"; else printf '  - keep   %s\n' "${backups[@]}"; fi
fi
if $dry; then echo "Dry run: nothing was changed."; exit 0; fi

if ! $yes; then
  printf 'Continue? [y/N] '
  read -r answer || answer=""
  case "$answer" in y|Y|yes|YES) ;; *) echo "Cancelled."; exit 1 ;; esac
fi

if [ -z "$sandbox" ] && [ "$(uname)" = "Darwin" ] && pkill -x Toko 2>/dev/null; then
  # It quits by itself on this signal. Give it a moment.
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    pgrep -x Toko >/dev/null 2>&1 || break
    sleep 0.2
  done
fi

# First, and stop if it fails: deleting the helper while the settings still
# point at it would leave Claude Code with a broken status line.
if [ -n "$helper" ]; then
  status=0
  result="$("$helper" disable)" || status=$?
  if [ "$status" -eq 3 ]; then
    echo "Your own status line runs toko-helper, so nothing was deleted." >&2
    echo "Remove toko-helper from it, then run this again. It is set in $config/settings.json" >&2
    exit 1
  elif [ "$status" -ne 0 ]; then
    echo "Couldn't restore the status line, so nothing was deleted." >&2
    echo "Fix $config/settings.json, then run this again." >&2
    exit 1
  fi
  echo "Status line: $result"
  case "$result" in
    *unknown*)
      if $purge; then echo "Keeping the settings backups, in case you need them."; purge=false; fi ;;
  esac
elif grep -q "toko-helper" "$config/settings.json" 2>/dev/null; then
  echo "Toko's helper is missing, but $config/settings.json still mentions it." >&2
  echo "Remove its statusLine entry by hand, then run this again." >&2
  exit 1
fi

# Only the app itself can take itself off the list of login items. Versions
# without this option would just start, so don't wait for long.
if [ -z "$sandbox" ] && [ "$(uname)" = "Darwin" ] && [ "${#apps[@]}" -gt 0 ]; then
  "${apps[0]}/Contents/MacOS/Toko" --remove-login-item >/dev/null 2>&1 &
  remover=$!
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    kill -0 "$remover" 2>/dev/null || break
    sleep 0.3
  done
  kill -9 "$remover" 2>/dev/null || true
  wait "$remover" 2>/dev/null || true
fi

if [ "${#apps[@]}" -gt 0 ]; then rm -rf "${apps[@]}"; fi
# By name, so a mistyped folder can't take anything else with it.
rm -f "$support/snapshot.json" "$support/snapshot.lock" "$support/integration.json" \
  "$support/integration.lock" "$support/bin/toko-helper" \
  "$support"/.toko-tmp-* "$support/bin"/.toko-tmp-*
rmdir "$support/bin" "$support/query" "$support" 2>/dev/null || true
if $purge && [ "${#backups[@]}" -gt 0 ]; then rm -f "${backups[@]}"; fi
if [ -z "$sandbox" ] && command -v defaults >/dev/null 2>&1; then defaults delete "$identifier" >/dev/null 2>&1 || true; fi
echo "Toko was removed."
