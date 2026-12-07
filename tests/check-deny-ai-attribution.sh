#!/usr/bin/env bash
# Fixture test for hooks/deny-ai-attribution.sh: it denies a commit, PR or issue
# whose text carries an AI-attribution phrase, including text passed by file.
# The git -C and quoted --body-file cases are the ones it once let through
# (platform TAI-239, bead tsp-gta8j).
set -uo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
hook="$root/plugins/factory/hooks/deny-ai-attribution.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
printf 'ai_attribution: deny\n' > "$work/FACTORY.md"
mkdir -p "$work/sub"
printf 'Fix it\n\nCo-Authored-By: Claude <noreply@anthropic.com>\n' > "$work/msg.txt"
printf 'Fix it\n\nCo-Authored-By: Claude <noreply@anthropic.com>\n' > "$work/sub/body file.md"
printf 'Fix it\n' > "$work/clean.txt"

fails=0
run() { # label command want(deny|allow)
  local out got
  out=$(cd "$work" && jq -n --arg c "$2" '{tool_input:{command:$c}}' | CLAUDE_PROJECT_DIR="$work" bash "$hook")
  got=allow; [[ $out == *'"permissionDecision":"deny"'* ]] && got=deny
  if [ "$got" = "$3" ]; then echo "ok   [$1]"; else echo "FAIL [$1] got $got, want $3"; fails=$((fails + 1)); fi
}

run "inline trailer on git commit"            'git commit -m "x" -m "Co-Authored-By: Claude <noreply@anthropic.com>"' deny
run "git -C <dir> commit with an inline trailer" 'git -C /tmp/repo commit -m "Co-Authored-By: Claude"' deny
run "git -c user.name=x commit -F file"       'git -c user.name=x -c user.email=y commit -F msg.txt' deny
run "git -C <dir> commit -F relative file"    "git -C $work/sub commit -F 'body file.md'" deny
run "gh pr create with a double-quoted file"  'gh pr create --draft --body-file "sub/body file.md"' deny
run "gh pr edit with a single-quoted file"    "gh pr edit 7 --body-file 'msg.txt'" deny
run "a clean commit"                          'git -C /tmp/repo commit -F clean.txt' allow
run "not a publishing command"                'git log --grep "Co-Authored-By: Claude"' allow
run "a word ending in git is not git"         'legit commit -m "Co-Authored-By: Claude"' allow

if [ "$fails" -gt 0 ]; then echo "check-deny-ai-attribution: $fails failed"; exit 1; fi
echo "check-deny-ai-attribution: all checks passed"
