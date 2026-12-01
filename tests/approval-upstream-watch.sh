#!/usr/bin/env bash
set -euo pipefail

source "$(dirname "$0")/../scripts/approval-upstream-watch.sh"
scratch_parent="${TMPDIR:-$HOME/.cache/tmp}"
mkdir -p "$scratch_parent"
scratch="$(mktemp -d "$scratch_parent/approval-watch.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
scenario=open
existing='[]'

gh() {
  if [ "$1" = api ]; then
    case "$2" in
      */pulls/*)
        case "$scenario" in
          open) echo '{"merged":false,"state":"open"}' ;;
          closed) echo '{"merged":false,"state":"closed"}' ;;
          unreadable) return 1 ;;
          *) echo '{"merged":true,"merge_commit_sha":"abc"}' ;;
        esac ;;
      */releases/latest)
        if [ "$scenario" = no-release ]; then return 1; fi
        if [ "$scenario" = prerelease ]; then
          echo '{"tag_name":"v2.0.0-rc.1","draft":false,"prerelease":true}'
        else echo '{"tag_name":"v2.0.0","draft":false,"prerelease":false}'; fi ;;
      */compare/*)
        case "$scenario" in
          merged) echo '{"status":"behind"}' ;;
          diverged) echo '{"status":"diverged"}' ;;
          bad-compare) return 1 ;;
          identical) echo '{"status":"identical"}' ;;
          *) echo '{"status":"ahead"}' ;;
        esac ;;
      */issues/*)
        case "$scenario" in
          completed) echo '{"state":"closed","state_reason":"completed","closed_at":"2026-12-01T10:00:00Z"}' ;;
          rejected) echo '{"state":"closed","state_reason":"not_planned"}' ;;
          unreadable) return 1 ;;
          *) echo '{"state":"open"}' ;;
        esac ;;
      *) return 1 ;;
    esac
  elif [ "$1 $2" = 'issue list' ]; then
    echo "$existing"
  else
    printf '%s\n' "$1 $2" >> "$scratch/writes"
  fi
}

pull='{"id":"sdk","repository":"example/sdk","pull":1}'
issue='{"id":"runtime","repository":"example/runtime","issue":2}'
assert_state() {
  local expected="$1" candidate="$2" gate="$3" result
  result="$(collect_gate "$gate")"
  jq -e --arg state "$expected" --argjson candidate "$candidate" \
    '.state == $state and .candidate == $candidate' <<<"$result" >/dev/null || {
      echo "FAIL: $scenario: $result" >&2; exit 1;
    }
}

assert_state upstream-open false "$pull"
scenario=closed; assert_state closed-without-merge false "$pull"
scenario=merged; assert_state merged-unreleased false "$pull"
scenario=diverged; assert_state merged-unreleased false "$pull"
scenario=released; assert_state released-unconsumed true "$pull"
scenario=identical; assert_state released-unconsumed true "$pull"
for scenario in unreadable no-release prerelease bad-compare; do assert_state unknown false "$pull"; done
scenario=open; assert_state upstream-open false "$issue"
scenario=completed; assert_state closed-needs-verification true "$issue"
scenario=rejected; assert_state closed-without-feature false "$issue"
scenario=unreadable; assert_state unknown false "$issue"

printf '[%s]\n' "$pull" > "$scratch/gates.json"
if collect "$scratch/gates.json" "$scratch/evidence.json"; then
  echo 'FAIL: unreadable upstream evidence passed collection' >&2; exit 1
fi
jq -e '.[0].state == "unknown"' "$scratch/evidence.json" >/dev/null
report "$scratch/evidence.json" example/platform "$scratch/body.md"
test ! -e "$scratch/writes"

scenario=released
collect "$scratch/gates.json" "$scratch/evidence.json"
report "$scratch/evidence.json" example/platform "$scratch/body.md"
test "$(cat "$scratch/writes")" = 'issue create'
existing="$(jq -cn --rawfile body "$scratch/body.md" '[{number:42,body:$body,state:"OPEN"}]')"
rm "$scratch/writes"
report "$scratch/evidence.json" example/platform "$scratch/body.md"
test ! -e "$scratch/writes"

jq '.[0].releaseTag = "v2.0.1"' "$scratch/evidence.json" > "$scratch/new.json"
report "$scratch/new.json" example/platform "$scratch/body.md"
test ! -e "$scratch/writes"

jq '.[0].revision = "new-merge"' "$scratch/evidence.json" > "$scratch/new.json"
existing="$(jq '.[0].state = "CLOSED"' <<<"$existing")"
report "$scratch/new.json" example/platform "$scratch/body.md"
diff -u <(printf '%s\n' 'issue edit' 'issue reopen' 'issue comment') "$scratch/writes"
echo 'ok: release containment, failed reads, completed/rejected issues and report idempotence'
