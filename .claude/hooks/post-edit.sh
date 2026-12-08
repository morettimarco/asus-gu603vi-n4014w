#!/usr/bin/env bash
# PostToolUse hook for Edit/Write/MultiEdit:
#   - parse-checks edited .nix files (catches syntax errors before a slow build)
#   - validates workarounds.json is still JSON
#   - records written paths so stop-untracked.sh can flag ones never `git add`ed
# Exit 2 feeds stderr back to Claude.
set -uo pipefail

input=$(cat)
file=$(jq -r '.tool_input.file_path // empty' <<<"$input")
session=$(jq -r '.session_id // "unknown"' <<<"$input")
[ -z "$file" ] || [ ! -f "$file" ] && exit 0

state="${XDG_RUNTIME_DIR:-/tmp}/claude-nixos-written-$session"
echo "$file" >>"$state"

case "$file" in
  *.nix)
    if ! err=$(nix-instantiate --parse "$file" 2>&1 >/dev/null); then
      echo "Nix parse error in $file:" >&2
      echo "$err" >&2
      exit 2
    fi
    ;;
  */workarounds.json)
    if ! err=$(jq empty "$file" 2>&1); then
      echo "workarounds.json is no longer valid JSON: $err" >&2
      exit 2
    fi
    ;;
esac
exit 0
