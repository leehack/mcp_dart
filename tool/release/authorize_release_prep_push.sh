#!/usr/bin/env bash
set -euo pipefail

REPO=leehack/mcp_dart
REPO_ID=953626609

fail() {
  echo "$1 For a reviewed release, see the Create Release recovery procedure in tool/release/README.md." >&2
  exit 1
}

if [[ "${GITHUB_EVENT_NAME:-}" != push ||
      "${GITHUB_SERVER_URL:-}" != https://github.com ||
      "${GITHUB_REPOSITORY:-}" != "$REPO" ||
      "${GITHUB_REF:-}" != refs/heads/main ||
      ! "${GITHUB_SHA:-}" =~ ^[0-9a-f]{40}$ ]]; then
  fail 'Expected a canonical main push.'
fi
RELEASE_SHA=$GITHUB_SHA
if ! BASE_SHA=$(jq -ser --arg repo "$REPO" --argjson id "$REPO_ID" \
    --arg sha "$RELEASE_SHA" '
  if length == 1 and (.[0] |
    .ref == "refs/heads/main" and .after == $sha and
    .created == false and .deleted == false and .forced == false and
    (.repository | .full_name == $repo and .id == $id and
      .default_branch == "main" and .private == false) and
    (.before | type == "string" and test("^[0-9a-f]{40}$") and
      . != "0000000000000000000000000000000000000000") and
    .before != .after
  ) then .[0].before else error("inconsistent push event") end
' "${GITHUB_EVENT_PATH:?GitHub push event required}"); then
  fail 'Could not verify the push event.'
fi
if [[ $(git rev-parse HEAD) != "$RELEASE_SHA" ]]; then
  fail 'The checkout does not match the push commit.'
fi

if ! PLAN=$(dart tool/release/detect_release_prep.dart \
    --base-sha "$BASE_SHA" --allow-no-version-change); then
  fail 'Could not derive the release plan from the pushed versions.'
fi
if grep -Fxq 'packages=[]' <<<"$PLAN"; then
  exit 0
fi
if [[ $(git rev-parse HEAD^1) != "$BASE_SHA" ]]; then
  fail 'Automatic releases require a single merge or squash commit on top of the previous main.'
fi

: "${GITHUB_OUTPUT:?GitHub step output path required}"
: "${GH_TOKEN:?GitHub read token required}"
api_read() {
  gh api --hostname github.com --method GET \
    -H 'Accept: application/vnd.github+json' "$@" 2>/dev/null
}
flatten_pages() {
  jq -ces '
    if length == 1 and (.[0] | type == "array" and
      all(.[]; type == "array" and all(.[]; type == "object")))
    then .[0] | flatten(1) else error("malformed paginated response") end'
}
# The association can include other PRs containing the same commit.
# Only the exact merge record in the canonical repository can authorize it.
# shellcheck disable=SC2016
PR_FILTER='
  def positive_id: type == "number" and . > 0 and . == floor;
  def utc_time:
    type == "string" and (try (fromdateiso8601 | todateiso8601) catch null) == .;
  def release_label:
    .labels | type == "array" and all(.[]; (.name | type == "string")) and
      (map(select(.name == "release-prep")) | length == 1);
  def exact_merge:
    .state == "closed" and .merge_commit_sha == $sha and (.merged_at | utc_time) and
    (.base | .ref == "main" and
      (.repo | .full_name == $repo and .id == $repo_id and
        .default_branch == "main" and .private == false));
'
for DELAY in 0 5 10; do
  if (( DELAY > 0 )); then
    sleep "$DELAY"
  fi
  if ! RAW=$(api_read --paginate --slurp "repos/$REPO/commits/$RELEASE_SHA/pulls?per_page=100"); then
    continue
  fi
  if ! ASSOCIATIONS=$(flatten_pages <<<"$RAW") ||
    ! PR=$(jq -ce --arg repo "$REPO" --argjson repo_id "$REPO_ID" \
        --arg sha "$RELEASE_SHA" "$PR_FILTER"'
      if all(.[]; (.id | positive_id) and (.number | positive_id) and
           (.state == "open" or .state == "closed") and
           (.merged_at | . == null or utc_time) and
           (.merge_commit_sha | . == null or (type == "string" and test("^[0-9a-f]{40}$"))) and
           (.base.ref | type == "string") and
           (.base.repo | (.id | positive_id) and (.full_name | type == "string"))) and
         (length == (unique_by(.id) | length)) and
         (length == (unique_by(.number) | length))
      then map(select(exact_merge)) else error("invalid associated PR records") end
    ' <<<"$ASSOCIATIONS"); then
    fail 'GitHub returned malformed or duplicate commit associations.'
  fi
  case $(jq -r length <<<"$PR") in
    0) continue ;;
    1) ;;
    *) fail 'More than one merged PR matches the exact push commit.' ;;
  esac
  if ! jq -e "$PR_FILTER"' .[0] | release_label' <<<"$PR" >/dev/null; then
    fail 'The exact merged PR association is not labeled release-prep.'
  fi
  NUMBER=$(jq -er '.[0].number' <<<"$PR")
  PR_ID=$(jq -er '.[0].id' <<<"$PR")
  MERGED_AT=$(jq -er '.[0].merged_at' <<<"$PR")
  if [[ ! "$NUMBER" =~ ^[1-9][0-9]*$ ]]; then
    fail 'Invalid associated PR number.'
  fi
  if ! DETAIL=$(api_read "repos/$REPO/pulls/$NUMBER"); then
    continue
  fi
  if ! jq -se --arg repo "$REPO" --argjson repo_id "$REPO_ID" \
      --arg sha "$RELEASE_SHA" --argjson number "$NUMBER" --argjson id "$PR_ID" \
      --arg time "$MERGED_AT" "$PR_FILTER"'
    length == 1 and (.[0] | exact_merge and .merged == true and
      .number == $number and .id == $id and .merged_at == $time and
      release_label)
  ' <<<"$DETAIL" >/dev/null; then
    fail 'The canonical merged PR no longer matches or is not labeled release-prep.'
  fi
  if ! RAW=$(api_read --paginate --slurp "repos/$REPO/issues/$NUMBER/timeline?per_page=100"); then
    continue
  fi
  if ! TIMELINE=$(flatten_pages <<<"$RAW") ||
    ! MERGES=$(jq -ce '
      if all(.[]; (.event | type == "string")) then map(select(.event == "merged"))
      else error("timeline event missing a type") end
    ' <<<"$TIMELINE"); then
    fail 'GitHub returned a malformed PR timeline.'
  fi
  if [[ $(jq -r length <<<"$MERGES") == 0 ]]; then
    continue
  fi
  if ! jq -e --arg sha "$RELEASE_SHA" --arg time "$MERGED_AT" "$PR_FILTER"'
    length == 1 and (.[0] | (.id | positive_id) and .commit_id == $sha and
      .created_at == $time)
  ' <<<"$MERGES" >/dev/null; then
    fail 'The timeline does not have a unique exact merge event.'
  fi
  MERGE_EVENT=$(jq -er '.[0].id' <<<"$MERGES")
  if ! jq -e --arg time "$MERGED_AT" --argjson merge_id "$MERGE_EVENT" "$PR_FILTER"'
    map(select(.event == "labeled" or .event == "unlabeled")) |
    if all(.[]; (.label.name | type == "string")) then
      map(select(.label.name == "release-prep")) |
      length > 0 and
      all(.[]; (.id | positive_id) and .id != $merge_id and
        (.created_at | utc_time) and .created_at < $time) and
      (length == (unique_by(.id) | length)) and
      (length == (unique_by(.created_at) | length)) and
      (max_by(.created_at) | .event == "labeled")
    else false end
  ' <<<"$TIMELINE" >/dev/null; then
    fail 'Could not prove an unambiguous release-prep label was in place before merge.'
  fi

  printf 'authorized=true\nrelease_sha=%s\n%s\n' "$RELEASE_SHA" "$PLAN" >> "$GITHUB_OUTPUT"
  echo "Release authorized by merged release-prep PR #$NUMBER."
  exit 0
done
fail 'Could not establish the exact merged release-prep PR after three read-only attempts.'
