#!/usr/bin/env bash
# PreToolUse hook for Bash: enforces CLAUDE.md "Rules for changing this config" that a
# reminder alone doesn't reliably enforce.
#   - `sudo nh` is blocked (nh escalates itself)
#   - flake-input bumps need the user's OK (unless written to a scratch lock)
#   - `git commit` is blocked when WORKAROUND tags and workarounds.json disagree
#   - `git commit` asks when code changes come without CLAUDE.md or README.md
# Output: JSON permission decision on stdout (deny/ask), or nothing to pass through.
set -uo pipefail

input=$(cat)
cmd=$(jq -r '.tool_input.command // empty' <<<"$input")
[ -z "$cmd" ] && exit 0
repo=${CLAUDE_PROJECT_DIR:-$(jq -r '.cwd' <<<"$input")}

decide() { # $1 = deny|ask, $2 = reason
  jq -n --arg d "$1" --arg r "$2" \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: $d, permissionDecisionReason: $r}}'
  exit 0
}

# nh escalates itself; under sudo it builds as root and breaks.
if grep -qE '(^|[;&|(`]|\s)sudo(\s+-[A-Za-z-]+)*\s+nh(\s|$)' <<<"$cmd"; then
  decide deny "nh never runs under sudo. Run \`nh os ...\` without sudo; nh escalates itself."
fi

# Bumping inputs. Writing to a separate lock file (--output-lock-file)
# leaves flake.lock alone, so the status skill's preview passes.
if ! grep -q -- '--output-lock-file' <<<"$cmd" && grep -qE \
  'nix flake update|--update-input|(^|\s)nh\s+os\s+\S+.*\s(-u|--update|--update-input)(\s|$)' <<<"$cmd"; then
  decide ask "This bumps flake inputs. Did you check the current lock with \`nix eval --raw .#nixosConfigurations.zephyrus.pkgs.<attr>.version\`? After the bump, a dry build must show linux-cachyos-* fetched, not built."
fi

# Commit checks.
if grep -qE '(^|[;&|(]|\s)git(\s+-C\s+\S+)?\s+commit(\s|$)' <<<"$cmd"; then
  cd "$repo" 2>/dev/null || exit 0
  [ -f workarounds.json ] || exit 0

  # Tags in code vs registered ids (working tree, so `git add && git commit` works).
  files=$(git ls-files -co --exclude-standard -- ':!*.md' ':!workarounds.json' ':!.claude/hooks/*')
  tags=$(printf '%s\n' "$files" | tr '\n' '\0' | xargs -0 grep -hoE 'WORKAROUND\([A-Za-z0-9._-]+\)' 2>/dev/null \
    | sed -E 's/WORKAROUND\((.*)\)/\1/' | sort -u)
  ids=$(jq -r '.workarounds[].id' workarounds.json 2>/dev/null | sort -u)
  untagged=$(comm -13 <(printf '%s\n' "$tags") <(printf '%s\n' "$ids") | sed '/^$/d')
  unregistered=$(comm -23 <(printf '%s\n' "$tags") <(printf '%s\n' "$ids") | sed '/^$/d')
  if [ -n "$untagged$unregistered" ]; then
    msg="workarounds.json and the # WORKAROUND(<id>) tags disagree."
    [ -n "$unregistered" ] && msg+=" Tagged in code but not registered: $(echo $unregistered)."
    [ -n "$untagged" ] && msg+=" Registered but no tag left in code: $(echo $untagged) (removing a workaround deletes both)."
    decide deny "$msg"
  fi

  # What this commit will contain. With `git add`/`-a` in the same
  # command the index isn't final yet, so count the whole working tree.
  changed=$(git diff --cached --name-only)
  if grep -qE 'git(\s+-C\s+\S+)?\s+add|\scommit\s.*(\s-[A-Za-z]*a[A-Za-z]*|\s--all)(\s|$)' <<<"$cmd"; then
    changed+=$'\n'$(git diff --name-only; git ls-files -o --exclude-standard)
  fi
  code=$(grep -E '\.(nix|sh|kdl|toml|qml|json)$|^\.claude/' <<<"$changed" | grep -vE '^flake\.lock$|^workarounds\.json$' | sort -u)
  docs=$(grep -E '^docs/|^CLAUDE\.md$|^README\.md$' <<<"$changed")
  if [ -n "$code" ] && [ -z "$docs" ]; then
    decide ask "This commit changes $(echo $code | wc -w) code file(s) ($(echo $code | cut -c1-120)) but no CLAUDE.md or README.md. Fine for comment-only or lockfile-only commits."
  fi
fi

exit 0
