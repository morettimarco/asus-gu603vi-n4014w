#!/usr/bin/env bash
# Stop hook: flakes only see git-tracked files. If Claude wrote a file in this
# session that is still untracked (and not ignored), stop once and say so.
# Only files Claude wrote are checked, so the user's own drafts don't trigger it.
set -uo pipefail

input=$(cat)
[ "$(jq -r '.stop_hook_active // false' <<<"$input")" = "true" ] && exit 0
session=$(jq -r '.session_id // "unknown"' <<<"$input")
state="${XDG_RUNTIME_DIR:-/tmp}/claude-nixos-written-$session"
[ -f "$state" ] || exit 0
repo=${CLAUDE_PROJECT_DIR:-$(jq -r '.cwd' <<<"$input")}
cd "$repo" 2>/dev/null || exit 0

untracked=$(sort -u "$state" | while read -r f; do
  [ -f "$f" ] || continue
  case "$f" in "$repo"/*) ;; *) continue ;; esac
  rel=${f#"$repo"/}
  git ls-files --error-unmatch -- "$rel" >/dev/null 2>&1 && continue
  git check-ignore -q -- "$rel" && continue
  echo "$rel"
done)

[ -z "$untracked" ] && exit 0
jq -n --arg r "Files written this session are not tracked by git, so the flake can't see them: $(echo $untracked). \`git add\` them before a rebuild, or tell the user why they stay untracked." \
  '{decision: "block", reason: $r}'
