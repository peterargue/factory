#!/usr/bin/env bash
# PreToolUse:Bash hook — blocks git commits, PRs, and issues that carry a
# Claude Code AI-attribution phrase ("Generated with Claude Code",
# "Co-Authored-By: Claude", "in collaboration with Claude", etc.).
# Reads the hook payload on stdin and, on a match, emits a PreToolUse deny.

# The plugin can be enabled at user scope, so this hook fires in every project.
# It acts only in a repository that has joined the factory.
[ -f "${CLAUDE_PROJECT_DIR:-.}/FACTORY.md" ] || exit 0
# Attribution is a per-repo choice: FACTORY.md opts in with `ai_attribution: deny`.
grep -qE '^[[:space:]]*ai_attribution:[[:space:]]*deny' "${CLAUDE_PROJECT_DIR:-.}/FACTORY.md" || exit 0

cmd=$(jq -r '.tool_input.command // empty' 2>/dev/null)

# Only inspect commands that publish text: commits, PRs, issues (create/edit).
# git takes global options before the subcommand (`git -C <dir> commit`,
# `git -c user.name=… commit`), so match those too: a plain "git commit" substring
# let both through.
git_commit='(^|[^[:alnum:]_-])git([[:space:]]+-[Cc][[:space:]]+[^[:space:]]+)*[[:space:]]+commit([[:space:]]|$)'
case $cmd in
  *"gh pr create"*|*"gh pr edit"*|*"gh issue create"*|*"gh issue edit"*) ;;
  *) [[ $cmd =~ $git_commit ]] || exit 0 ;;
esac

# Bodies usually arrive by path, not inline: the repo's own skills prescribe
# `gh pr create --body-file`, and `git commit -F` is common. Scanning only the
# command string would miss all of them, so fold in the contents of any file
# passed via --body-file / --file / -F.
#
# Known residual gaps, not detectable from the command string alone:
# `git commit --amend --no-edit` (reuses a stored message), `gh pr create --fill`
# (derives the body from commits), and text piped in on stdin or via a heredoc.
#
# The path may be quoted ("x.md" or 'x.md'), and a relative path is relative to
# `git -C <dir>` when the command names one.
scan=$cmd
cdir=$(printf '%s' "$cmd" | sed -nE 's/.*git[[:space:]]+-C[[:space:]]+("([^"]+)"|'"'"'([^'"'"']+)'"'"'|([^[:space:]]+)).*/\2\3\4/p' | head -1)
while IFS= read -r path; do
  [ -n "$path" ] || continue
  case $path in /*) ;; *) [ -n "$cdir" ] && [ ! -f "$path" ] && path=$cdir/$path ;; esac
  [ -f "$path" ] && scan=$scan$(printf '\n%s' "$(< "$path")")
done < <(printf '%s' "$cmd" \
  | grep -oE '(--body-file|--file|-F)[=[:space:]]+("[^"]+"|'"'"'[^'"'"']+'"'"'|[^[:space:]"'"'"']+)' \
  | sed -E 's/^(--body-file|--file|-F)[=[:space:]]+//; s/^"(.*)"$/\1/; s/^'"'"'(.*)'"'"'$/\1/')

# Case-insensitive scan for known AI-attribution phrases.
if printf '%s' "$scan" | grep -qiE 'generated with claude|co-?authored-by:?[[:space:]]*claude|in collaboration with claude|claude\.com/claude-code|noreply@anthropic\.com'; then
  printf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"This commit/PR/issue text contains a Claude Code AI-attribution phrase (e.g. Generated with Claude Code, Co-Authored-By: Claude, in collaboration with Claude). Remove the attribution line(s) and retry without any AI-generated/co-authored statement."}}'
fi

exit 0
