#!/usr/bin/env bash
# Posts or updates this root's plan comment on the PR, so each root keeps its own.
# Usage: plan-comment.sh <root> <plan file>. Needs GH_TOKEN, PR and RUN_URL.
set -euo pipefail
root=$1
plan=$2
marker="<!-- tofu-plan:$root -->"
{
  echo "$marker"
  echo "### \`tofu/$root\` plan"
  echo
  echo '```'
  head -c 60000 "$plan" # GitHub caps comments at 65,536 characters
  echo '```'
  echo
  echo "[Run]($RUN_URL)"
} >comment.md

id=$(gh api "repos/$GITHUB_REPOSITORY/issues/$PR/comments" --paginate \
  --jq ".[] | select(.user.login == \"github-actions[bot]\" and (.body | startswith(\"$marker\"))) | .id" |
  tail -n 1)

if [ -n "$id" ]; then
  gh api -X PATCH "repos/$GITHUB_REPOSITORY/issues/comments/$id" -F body=@comment.md >/dev/null
else
  gh pr comment "$PR" --body-file comment.md
fi
