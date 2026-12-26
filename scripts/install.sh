#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT/dist/AIUsageSystemMonitor.app"
EXECUTABLE="Contents/MacOS/AIUsageSystemMonitor"
[[ -x "$APP/$EXECUTABLE" ]] || { echo 'Build first: ./scripts/build.sh' >&2; exit 1; }
DEST="$HOME/Applications"
FINAL_APP="$DEST/AIUsageSystemMonitor.app"
mkdir -p "$DEST"
STAGING="$(mktemp -d "$DEST/.aiusage-install.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT
ditto "$APP" "$STAGING/AIUsageSystemMonitor.app"
codesign --verify --deep --strict "$STAGING/AIUsageSystemMonitor.app"
BACKUP="$DEST/AIUsageSystemMonitor-backup-$(date +%Y%m%d-%H%M%S).app.backup"

# Match only this user's two GUI launch paths, never CLI helpers with arguments.
if [[ "${NO_LAUNCH:-0}" != '1' ]]; then
  pids="$(ps -axo pid=,uid=,command= -ww | while read -r pid owner command; do
    [[ "$owner" == "$UID" ]] || continue
    if [[ "$command" == "$FINAL_APP/$EXECUTABLE" || "$command" == "$APP/$EXECUTABLE" ]]; then
      echo "$pid"
    fi
  done)"
  for pid in $pids; do
    echo "Closing existing app (PID $pid)..."
    kill -TERM "$pid" 2>/dev/null || true
  done
  for pid in $pids; do
    for _ in {1..50}; do
      kill -0 "$pid" 2>/dev/null || break
      sleep 0.1
    done
    if kill -0 "$pid" 2>/dev/null; then
      echo 'Quit the running app first, or use NO_LAUNCH=1 to stage the update.' >&2
      exit 1
    fi
  done
fi
if [[ -e "$FINAL_APP" ]]; then
  mv "$FINAL_APP" "$BACKUP"
fi
if ! mv "$STAGING/AIUsageSystemMonitor.app" "$FINAL_APP"; then
  if [[ -e "$BACKUP" ]]; then mv "$BACKUP" "$FINAL_APP"; fi
  exit 1
fi
echo "Installed: $FINAL_APP"
if [[ -e "$BACKUP" ]]; then echo "Previous app backup: $BACKUP"; fi
if [[ "${NO_LAUNCH:-0}" != '1' ]]; then
  open "$FINAL_APP"
else
  echo 'Launch skipped. Any running previous version remains active until you quit and reopen it.'
fi
echo "Optional Claude Code status line setup: $ROOT/scripts/setup-claude.sh"
