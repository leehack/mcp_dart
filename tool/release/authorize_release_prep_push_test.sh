#!/usr/bin/env bash
set -euo pipefail

ROOT=$(pwd)
HELPER="$ROOT/tool/release/authorize_release_prep_push.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

BASE=1111111111111111111111111111111111111111
HEAD=2222222222222222222222222222222222222222
OTHER=3333333333333333333333333333333333333333
export BASE HEAD OTHER
export GITHUB_EVENT_NAME=push
export GITHUB_SERVER_URL=https://github.com
export GITHUB_REPOSITORY=leehack/mcp_dart
export GITHUB_REF=refs/heads/main
export GITHUB_SHA="$HEAD"
export GH_TOKEN=read-only-fixture-token
export GITHUB_EVENT_PATH="$TMP/event.json"
export GITHUB_OUTPUT="$TMP/output"
export FIXTURE="$TMP"

mkdir -p "$TMP/bin" "$TMP/packages/mcp_dart_cli" "$TMP/tool"
ln -s "$ROOT/tool/release" "$TMP/tool/release"
cat > "$TMP/bin/git" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
case "$*" in
  'rev-parse HEAD') echo "${CHECKOUT_SHA:-$HEAD}" ;;
  'rev-parse HEAD^1') echo "${FIRST_PARENT:-$BASE}" ;;
  "show $BASE:pubspec.yaml") echo 'version: 2.4.5' ;;
  "show $BASE:packages/mcp_dart_cli/pubspec.yaml") echo 'version: 0.2.3' ;;
  *) exit 88 ;;
esac
EOF
cat > "$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
[[ "$*" == "api --hostname github.com --method GET -H Accept: application/vnd.github+json "* ]]
[[ "$GH_TOKEN" == read-only-fixture-token ]]
case "${!#}" in
  "repos/leehack/mcp_dart/commits/$HEAD/pulls?per_page=100")
    [[ "$*" == *" --paginate --slurp "* ]]
    count=$(( $(cat "$FIXTURE/api-count") + 1 ))
    echo "$count" > "$FIXTURE/api-count"
    if [[ "${RETRY_ASSOCIATION:-}" == true ]]; then
      [[ "$count" != 1 ]] || exit 1
      if [[ "$count" == 2 ]]; then
        echo '[[]]'
        exit 0
      fi
    fi
    [[ "${FAIL_API:-}" != true ]] || exit 1
    cat "$FIXTURE/associations.json"
    ;;
  repos/leehack/mcp_dart/pulls/2) cat "$FIXTURE/detail.json" ;;
  'repos/leehack/mcp_dart/issues/2/timeline?per_page=100')
    [[ "$*" == *" --paginate --slurp "* ]]
    cat "$FIXTURE/timeline.json"
    ;;
  *) exit 89 ;;
esac
EOF
cat > "$TMP/bin/sleep" <<'EOF'
#!/usr/bin/env bash
case "$*" in 5|10) exit 0 ;; *) exit 99 ;; esac
EOF
chmod +x "$TMP/bin/git" "$TMP/bin/gh" "$TMP/bin/sleep"
export PATH="$TMP/bin:$PATH"
cd "$TMP"

fixture() {
  unset CHECKOUT_SHA FIRST_PARENT RETRY_ASSOCIATION FAIL_API
  echo 0 > api-count
  : > "$GITHUB_OUTPUT"
  echo 'version: 2.4.6' > pubspec.yaml
  echo 'version: 0.2.3' > packages/mcp_dart_cli/pubspec.yaml
  jq -n --arg before "$BASE" --arg after "$HEAD" '{
    ref:"refs/heads/main", $before, $after, created:false, deleted:false,
    forced:false, repository:{full_name:"leehack/mcp_dart", id:953626609,
      default_branch:"main", private:false}
  }' > "$GITHUB_EVENT_PATH"
  jq -n --arg sha "$HEAD" '{
    id:20, number:2, merged:true, state:"closed", merged_at:"2026-12-03T20:21:40Z",
    merge_commit_sha:$sha, labels:[{name:"release-prep"}], base:{ref:"main",
      repo:{id:953626609, full_name:"leehack/mcp_dart",
        default_branch:"main", private:false}}
  }' > detail.json
  jq '[[. | .id=10 | .number=1 | .state="open" |
    .merged_at=null | .merge_commit_sha=null], [.]]' detail.json > associations.json
  jq -n --arg sha "$HEAD" '[
    [{id:1,event:"labeled",created_at:"2026-12-03T19:11:30Z",label:{name:"release-prep"}}],
    [{id:2,event:"merged",created_at:"2026-12-03T20:21:40Z",commit_id:$sha}]
  ]' > timeline.json
}

mutate() {
  jq "$2" "$1" > edited.json
  mv edited.json "$1"
}

run() {
  bash "$HELPER" > result.log 2>&1
}

allowed() {
  run || { cat result.log >&2; exit 1; }
  grep -Fxq 'authorized=true' "$GITHUB_OUTPUT"
  grep -Fxq "release_sha=$HEAD" "$GITHUB_OUTPUT"
  grep -Fxq "$1" "$GITHUB_OUTPUT"
}

denied() {
  if run; then
    echo "Unexpected release authorization: $1" >&2
    exit 1
  fi
  test ! -s "$GITHUB_OUTPUT"
  grep -Fq "$1" result.log || { cat result.log >&2; exit 1; }
}

fixture
allowed 'packages=["mcp_dart"]'
grep -Fxq 'release_cli=false' "$GITHUB_OUTPUT"

fixture
echo 'version: 2.4.5' > pubspec.yaml
echo 'version: 0.2.4' > packages/mcp_dart_cli/pubspec.yaml
allowed 'packages=["mcp_dart_cli"]'
grep -Fxq 'release_sdk=false' "$GITHUB_OUTPUT"
grep -Fxq 'release_cli=true' "$GITHUB_OUTPUT"

fixture
echo 'version: 0.2.4' > packages/mcp_dart_cli/pubspec.yaml
mutate detail.json '.head.repo={full_name:"contributor/fork"}'
allowed 'packages=["mcp_dart","mcp_dart_cli"]'

fixture
echo 'version: 2.4.5' > pubspec.yaml
export FIRST_PARENT="$OTHER"
run
test ! -s "$GITHUB_OUTPUT"
test ! -s result.log
test "$(cat api-count)" = 0
if dart tool/release/detect_release_prep.dart --base-sha "$BASE" > strict.log 2>&1; then
  echo 'Strict PR validation accepted unchanged versions.' >&2
  exit 1
fi
grep -Fq 'must increase at least one package version' strict.log

fixture
echo 'version: invalid' > pubspec.yaml
denied 'Could not derive the release plan'

fixture
echo 'version: 2.4.4' > pubspec.yaml
denied 'Could not derive the release plan'

fixture
echo 'version: 0.2.4-dev.1' > packages/mcp_dart_cli/pubspec.yaml
denied 'Could not derive the release plan'

fixture
export FIRST_PARENT="$OTHER"
denied 'require a single merge or squash commit'

fixture
export CHECKOUT_SHA="$OTHER"
denied 'checkout does not match'

for event_change in '.forced=true' '.created=true' '.deleted=true' \
    '.ref="refs/heads/topic"' '.after=.before' '.repository.private=true' \
    '.repository.id=1'; do
  fixture
  mutate "$GITHUB_EVENT_PATH" "$event_change"
  denied 'Could not verify the push event'
done

fixture
echo '[[]]' > associations.json
denied 'after three read-only attempts'
test "$(cat api-count)" = 3

fixture
export RETRY_ASSOCIATION=true
allowed 'packages=["mcp_dart"]'
test "$(cat api-count)" = 3

fixture
export FAIL_API=true
denied 'after three read-only attempts'
test "$(cat api-count)" = 3

for association_change in '.[1][0].state="open"' \
    '.[1][0].base.repo.full_name="contributor/fork"' '.[1][0].base.ref="topic"'; do
  fixture
  mutate associations.json "$association_change"
  denied 'after three read-only attempts'
done

fixture
echo malformed > associations.json
denied 'malformed or duplicate commit associations'
test "$(cat api-count)" = 1

fixture
mutate associations.json '. + [.[1]]'
denied 'malformed or duplicate commit associations'

fixture
mutate associations.json 'del(.[0][0].base)'
denied 'malformed or duplicate commit associations'

fixture
mutate associations.json '. + [[.[1][0] | .id=30 | .number=3]]'
denied 'More than one merged PR'

fixture
mutate associations.json '.[1][0].labels=[]'
denied 'merged PR association is not labeled release-prep'

for detail_change in '.labels=[]' '.number=3' '.id=30' '.merged=false' \
    '.merged_at="2026-12-03T20:21:41Z"' '.base.repo.id=30'; do
  fixture
  mutate detail.json "$detail_change"
  denied 'canonical merged PR no longer matches or is not labeled'
done

for timeline_change in '.[1][0].commit_id=null' \
    '.[1][0].created_at="2026-12-03T20:21:41Z"' '. + [.[1]]'; do
  fixture
  mutate timeline.json "$timeline_change"
  denied 'unique exact merge event'
done

fixture
mutate timeline.json '.[1]=[]'
denied 'after three read-only attempts'
test "$(cat api-count)" = 3

for label_change in '.[0]=[]' '.[0][0].event="unlabeled"' \
    '.[0][0].created_at="2026-12-03T20:21:41Z"' \
    '.[0][0].created_at="2026-12-03T20:21:40Z"' \
    '.[0][0].created_at="not a timestamp"' \
    '.[0][0].id=2' \
    '.[0] += [.[0][0] | .id=3]' \
    '.[0] += [.[0][0] | .id=3 | .event="unlabeled" | .created_at="2026-12-03T20:21:41Z"]'; do
  fixture
  mutate timeline.json "$label_change"
  denied 'unambiguous release-prep label'
done

fixture
echo malformed > timeline.json
denied 'malformed PR timeline'

echo 'Release prep push authorization fixtures passed.'
