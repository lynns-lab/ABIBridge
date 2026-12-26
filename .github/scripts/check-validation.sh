#!/bin/bash
set -euo pipefail

api() {
  curl --fail --silent --show-error -H "Authorization: Bearer $GH_TOKEN" \
    "$GITHUB_API_URL/repos/$GITHUB_REPOSITORY/$1"
}
task_commit=$(api "git/commits/$GITHUB_SHA" | jq -r \
  '"\(.tree.sha) \(.parents[1].sha // "")"' || true)
read -r task_tree task_head <<< "$task_commit" || true
task_run=
if [[ -n "$task_tree" && -n "$task_head" ]]; then
  # A run names the tree itself, so the record counts only from a
  # run for the commit that this merge brought in: a pull request
  # cannot vouch for a tree that its own merge did not produce.
  task_run=$(api "actions/artifacts?name=ci-validated-tree-$task_tree" | jq -r \
    '.artifacts[] | select(.expired == false and .workflow_run.repository_id == .workflow_run.head_repository_id) | "\(.workflow_run.head_sha) \(.workflow_run.id)"' \
    | awk -v head="$task_head" '$1 == head { print $2; exit }' || true)
fi
if [[ -n "$task_run" ]]; then
  task_state=$(api "actions/runs/$task_run" | jq -r \
    '"\(.event) \(.conclusion) \(.path)"' || true)
  if [[ "$task_state" == "pull_request success .github/workflows/ci.yml" ]]; then
    echo "validated=true" >> "$GITHUB_OUTPUT"
    echo "Run $task_run validated tree $task_tree."
  fi
fi
