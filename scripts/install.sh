#!/bin/bash
# Builds Toko, puts it in ~/Applications, connects it to Claude Code's
# status line and opens it. An update leaves the connection as it is.
#
#   --no-connect  leave ~/.claude/settings.json alone; the app can connect later
#   --universal   also cover the other CPU type (needs full Xcode)
set -euo pipefail
cd "$(dirname "$0")/.."
folder="${TOKO_INSTALL_DIR:-$HOME/Applications}"
config="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
connect=true
universal=""

for argument in "$@"; do
  case "$argument" in
    --no-connect) connect=false ;;
    --universal) universal="--universal" ;;
    *) echo "usage: install.sh [--no-connect] [--universal]" >&2; exit 64 ;;
  esac
done

# Only Toko itself gets replaced. Another app of that name is not ours to delete.
if [ -e "$folder/Toko.app" ] &&
  ! grep -q "<string>io.github.toko.Toko</string>" "$folder/Toko.app/Contents/Info.plist" 2>/dev/null; then
  echo "$folder/Toko.app is a different app, so nothing was installed." >&2
  echo "Move it away, or choose another folder with TOKO_INSTALL_DIR." >&2
  exit 1
fi

# An installed Toko that isn't connected stays that way.
installed="$folder/Toko.app/Contents/MacOS/toko-helper"
if [ -x "$installed" ] && [ "$("$installed" status 2>/dev/null)" = "not enabled" ]; then
  connect=false
fi

scripts/build.sh ${universal:+"$universal"}
if pkill -x Toko 2>/dev/null; then
  # It quits by itself on this signal. Give it a moment.
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    pgrep -x Toko >/dev/null 2>&1 || break
    sleep 0.2
  done
fi
mkdir -p "$folder"
# Under another name first: if that fails, the installed app is still there.
# Moved rather than copied, or Spotlight would find two of them.
rm -rf "$folder/.Toko.app.new"
mv dist/Toko.app "$folder/.Toko.app.new"
rm -rf "$folder/Toko.app"
mv "$folder/.Toko.app.new" "$folder/Toko.app"
echo "Installed $folder/Toko.app"

if ! $connect; then
  echo "Not connected. Press \"Show my limits\" in Toko to connect later."
elif [ ! -d "$config" ]; then
  echo "Claude Code hasn't been used yet, so there is nothing to connect."
  echo "Install it and sign in, then press \"Show my limits\" in Toko."
elif "$folder/Toko.app/Contents/MacOS/toko-helper" enable; then
  echo "Connected through statusLine in $("$folder/Toko.app/Contents/MacOS/toko-helper" settings-path)"
  echo "A backup of the earlier settings, if there were any, is beside it. Undo with: make uninstall"
else
  # The settings are unchanged then, and the app still works for token counts.
  echo "Couldn't connect, so your settings were left as they were." >&2
  echo "Check that $config/settings.json is valid JSON, then press \"Show my limits\" in Toko." >&2
fi

# `open` passes this shell's environment on. An API key, or being run from
# within Claude Code, would make Toko see something else than it does later.
env -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN -u CLAUDECODE -u CLAUDE_CODE_ENTRYPOINT \
  open "$folder/Toko.app"
echo "Look for Toko in the menu bar."
