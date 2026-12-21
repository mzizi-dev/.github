#!/usr/bin/env bash
# Tests for the Dependabot skip used by main-release.yml.
# Extracts the "Skip Dependabot merges" step and runs it against a fake gh
# and a scratch git repo.
#
#   bash scripts/test-dependabot-skip.sh
#
# Needs bash, git, jq, and PyYAML or yq.

set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd -P)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

extract() {
  # Prefer PyYAML: kislyuk's yq prints a JSON-quoted string, which is not a
  # runnable script. mikefarah's yq -r is the fallback.
  if python3 -c "import yaml" >/dev/null 2>&1; then
    python3 -c "import sys, yaml; d = yaml.safe_load(open(sys.argv[1])); print($3)" "$1"
  else
    yq -r "$2" "$1"
  fi
}

mainrel="$root/.github/workflows/main-release.yml"

extract "$mainrel" '.jobs.release.steps[] | select(.id == "dependabot") | .run' \
  '[s for s in d["jobs"]["release"]["steps"] if s.get("id") == "dependabot"][0]["run"]' \
  > "$work/main.sh"
test -s "$work/main.sh"

fails=0
ok() { echo "ok   $1"; }
bad() {
  echo "FAIL $1"
  fails=$((fails + 1))
}

# Fake gh: serve associated PRs and commit metadata from $FAKE_*.
mkdir "$work/bin"
cat > "$work/bin/gh" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail
jqfilter=""
url=""
while [ $# -gt 0 ]; do
  case "$1" in
    api) shift ;;
    --jq) jqfilter="$2"; shift 2 ;;
    --*) shift ;;
    *) url="$1"; shift ;;
  esac
done
body=""
status=0
case "$url" in
  */pulls)
    if [ "${FAKE_PULLS_STATUS:-0}" != 0 ]; then
      exit "$FAKE_PULLS_STATUS"
    fi
    body="${FAKE_PULLS:-[]}"
    ;;
  */commits/*)
    body="${FAKE_COMMIT:-{}}"
    ;;
  *)
    echo "unexpected gh api $url" >&2
    exit 1
    ;;
esac
if [ -n "$jqfilter" ]; then
  printf '%s\n' "$body" | jq -r "$jqfilter"
else
  printf '%s\n' "$body"
fi
exit "$status"
EOF
chmod +x "$work/bin/gh"

repo="$work/repo"
mkdir "$repo"
git -C "$repo" init -q
git -C "$repo" config user.name "Test"
git -C "$repo" config user.email "test@example.com"

commit() { # author-name, author-email, message
  git -C "$repo" -c user.name="$1" -c user.email="$2" commit -q --allow-empty -m "$3"
  git -C "$repo" rev-parse HEAD
}

human_sha="$(commit "Ada" "ada@example.com" "fix: handle empty input")"
dependabot_sha="$(commit "dependabot[bot]" "49699333+dependabot[bot]@users.noreply.github.com" \
  $'build(deps): bump foo\n\nSigned-off-by: dependabot[bot] <support@github.com>')"
merge_sha="$(commit "GitHub" "noreply@github.com" \
  $'Merge pull request #12 from mzizi-dev/dependabot/github_actions/all\n\nbuild(deps): bump the all group')"
webflow_sha="$(commit "GitHub" "noreply@github.com" "build(deps): bump the all group")"
prose_sha="$(commit "Ada" "ada@example.com" "chore: explain the Dependabot schedule")"

expect() { # want-skip, label
  local want="$1" label="$2" got out
  : > "$work/out"
  if out="$(
    cd "$repo"
    PATH="$work/bin:$PATH" \
      GH_TOKEN=dummy GH_REPO=mzizi-dev/example SHA="$SHA" MANUAL="$MANUAL" \
      FAKE_PULLS="${FAKE_PULLS:-[]}" FAKE_PULLS_STATUS="${FAKE_PULLS_STATUS:-0}" \
      FAKE_COMMIT="${FAKE_COMMIT:-{}}" \
      GITHUB_OUTPUT="$work/out" bash "$work/main.sh" 2>&1
  )"; then
    got="$(sed -n 's/^skip=//p' "$work/out" | tail -n 1)"
  else
    got="error"
    echo "$out"
  fi
  if [ "$got" = "$want" ]; then
    ok "$label ($got)"
  else
    bad "$label: wanted skip=$want, got $got"
    echo "$out"
    cat "$work/out"
  fi
  if [ "$want" = true ]; then
    grep -qx 'created=false' "$work/out" || bad "$label: created=false was not emitted"
  fi
}

SHA="$dependabot_sha" MANUAL=true FAKE_PULLS='[{"user":{"login":"dependabot[bot]"}}]' \
  expect false "manual workflow_dispatch still releases a Dependabot merge"

SHA="$dependabot_sha" MANUAL=false FAKE_PULLS='[{"user":{"login":"dependabot[bot]"}}]' \
  expect true "every associated PR from dependabot[bot] is skipped"

SHA="$dependabot_sha" MANUAL=false \
  FAKE_PULLS='[{"user":{"login":"dependabot[bot]"}},{"user":{"login":"dependabot[bot]"}}]' \
  expect true "two Dependabot PRs on one commit are skipped"

SHA="$human_sha" MANUAL=false FAKE_PULLS='[{"user":{"login":"ada"}}]' \
  expect false "a human pull request still releases"

SHA="$human_sha" MANUAL=false \
  FAKE_PULLS='[{"user":{"login":"dependabot[bot]"}},{"user":{"login":"ada"}}]' \
  expect false "a mixed Dependabot and human merge still releases"

SHA="$webflow_sha" MANUAL=false FAKE_PULLS='[{"user":{"login":"dependabot[bot]"}}]' \
  expect true "merge-queue commit authored by GitHub still skips when the PR is Dependabot"

SHA="$dependabot_sha" MANUAL=false FAKE_PULLS='[]' FAKE_PULLS_STATUS=1 \
  FAKE_COMMIT='{"author":{"login":"dependabot[bot]"},"committer":{"login":"dependabot[bot]"},"commit":{"author":{"name":"dependabot[bot]","email":"49699333+dependabot[bot]@users.noreply.github.com"},"committer":{"name":"GitHub","email":"noreply@github.com"},"message":"build(deps): bump foo"}}' \
  expect true "failed PR lookup falls back to the Dependabot commit author"

SHA="$dependabot_sha" MANUAL=false FAKE_PULLS='[]' \
  FAKE_COMMIT='{"author":null,"committer":null,"commit":{"author":{"name":"dependabot[bot]","email":"49699333+dependabot[bot]@users.noreply.github.com"},"committer":{"name":"dependabot[bot]","email":"49699333+dependabot[bot]@users.noreply.github.com"},"message":"build(deps): bump foo"}}' \
  expect true "empty PR lookup falls back to the Dependabot noreply email"

SHA="$merge_sha" MANUAL=false FAKE_PULLS_STATUS=1 FAKE_PULLS='[]' \
  FAKE_COMMIT='{"author":{"login":"cursor[bot]"},"committer":{"login":"web-flow"},"commit":{"author":{"name":"GitHub","email":"noreply@github.com"},"committer":{"name":"GitHub","email":"noreply@github.com"},"message":"Merge pull request #12 from mzizi-dev/dependabot/github_actions/all\n\nbuild(deps): bump the all group"}}' \
  expect true "failed PR lookup falls back to a merge commit from a dependabot/ branch"

SHA="$dependabot_sha" MANUAL=false FAKE_PULLS_STATUS=1 FAKE_PULLS='[]' \
  FAKE_COMMIT='{"author":{"login":"web-flow"},"committer":{"login":"web-flow"},"commit":{"author":{"name":"GitHub","email":"noreply@github.com"},"committer":{"name":"GitHub","email":"noreply@github.com"},"message":"build(deps): bump foo\n\nSigned-off-by: dependabot[bot] <support@github.com>"}}' \
  expect true "failed PR lookup falls back to a Dependabot trailer"

SHA="$prose_sha" MANUAL=false FAKE_PULLS_STATUS=1 FAKE_PULLS='[]' \
  FAKE_COMMIT='{"author":{"login":"ada"},"committer":{"login":"ada"},"commit":{"author":{"name":"Ada","email":"ada@example.com"},"committer":{"name":"Ada","email":"ada@example.com"},"message":"chore: explain the Dependabot schedule"}}' \
  expect false "a human commit that only mentions Dependabot still releases"

SHA="$human_sha" MANUAL=false FAKE_PULLS='[]' \
  FAKE_COMMIT='{"author":{"login":"ada"},"committer":{"login":"web-flow"},"commit":{"author":{"name":"Ada","email":"ada@example.com"},"committer":{"name":"GitHub","email":"noreply@github.com"},"message":"fix: handle empty input"}}' \
  expect false "empty PR lookup of a human commit still releases"

if [ "$fails" -ne 0 ]; then
  echo "$fails Dependabot skip case(s) failed."
  exit 1
fi
echo "All Dependabot skip cases passed."
