#!/usr/bin/env bash
set -euo pipefail

collect_gate() {
  local gate="$1" repository identifier response merge release comparison state revision url
  repository="$(jq -r '.repository' <<<"$gate")"
  state=unknown
  revision=""
  release='null'
  if jq -e 'has("pull")' <<<"$gate" >/dev/null; then
    identifier="$(jq -r '.pull' <<<"$gate")"
    url="https://github.com/$repository/pull/$identifier"
    if response="$(gh api "repos/$repository/pulls/$identifier")"; then
      merge="$(jq -r '.merge_commit_sha // empty' <<<"$response")"
      if jq -e '.merged == true' <<<"$response" >/dev/null && [ -n "$merge" ]; then
        revision="$merge"
        state=merged-unreleased
        if release="$(gh api "repos/$repository/releases/latest")"; then
          if jq -e '.draft == false and .prerelease == false and (.tag_name | type == "string" and length > 0)' <<<"$release" >/dev/null; then
            if comparison="$(gh api "repos/$repository/compare/$merge...$(jq -r '.tag_name | @uri' <<<"$release")")"; then
              case "$(jq -r '.status' <<<"$comparison")" in
                ahead|identical) state=released-unconsumed ;;
                behind|diverged) state=merged-unreleased ;;
                *) state=unknown ;;
              esac
            else
              state=unknown
            fi
          else
            state=unknown
          fi
        else
          release='null'
          state=unknown
        fi
      elif jq -e '.merged == false and .state == "open"' <<<"$response" >/dev/null; then
        state=upstream-open
      elif jq -e '.merged == false and .state == "closed"' <<<"$response" >/dev/null; then
        state=closed-without-merge
      fi
    fi
  else
    identifier="$(jq -r '.issue' <<<"$gate")"
    url="https://github.com/$repository/issues/$identifier"
    if response="$(gh api "repos/$repository/issues/$identifier")"; then
      if jq -e '.state == "closed" and .state_reason == "completed" and (.closed_at | type == "string")' <<<"$response" >/dev/null; then
        state=closed-needs-verification
        revision="$(jq -r '.closed_at' <<<"$response")"
      elif jq -e '.state == "open"' <<<"$response" >/dev/null; then
        state=upstream-open
      elif jq -e '.state == "closed"' <<<"$response" >/dev/null; then
        state=closed-without-feature
      fi
    fi
  fi
  jq -cn --argjson gate "$gate" --arg state "$state" --arg revision "$revision" --arg url "$url" --argjson release "$release" \
    '$gate + {state:$state,revision:$revision,url:$url,releaseTag:$release.tag_name,
      candidate:($state == "released-unconsumed" or $state == "closed-needs-verification")}'
}

collect() {
  local manifest="$1" destination="$2" gate evidence
  evidence="$(while IFS= read -r gate; do collect_gate "$gate"; done < <(jq -c '.[]' "$manifest"))"
  jq -s '.' <<<"$evidence" > "$destination"
  jq -e 'length > 0 and all(.state != "unknown")' "$destination" >/dev/null
}

report() {
  local evidence="$1" repository="$2" body_file="$3" marker fingerprint issues number previous
  marker='<!-- approval-upstream-watch:v1 -->'
  if ! jq -e 'any(.candidate)' "$evidence" >/dev/null; then return; fi
  fingerprint="$(jq -cS '[.[] | select(.candidate) | {id,state,revision}] | sort_by(.id)' "$evidence" | sha256sum | cut -d' ' -f1)"
  issues="$(gh issue list --repo "$repository" --state all --search '"approval-upstream-watch:v1" in:body' --limit 100 --json number,body,state)"
  number="$(jq -r --arg marker "$marker" '[.[] | select(.body | contains($marker))] | sort_by(.number) | last | .number // empty' <<<"$issues")"
  if [ -n "$number" ]; then
    previous="$(jq -r --argjson number "$number" '.[] | select(.number == $number) | .body' <<<"$issues")"
    if [[ "$previous" == *"<!-- evidence:$fingerprint -->"* ]]; then return; fi
  fi
  {
    printf '%s\n\n' "$marker"
    printf '%s\n\n' 'Upstream evidence moved. Verify the released capability before changing dependencies or enabling Tasks or approval trust. Issue closure is a request to investigate, not proof of implementation.'
    printf '%s\n' '| Gate | Evidence | State |' '| --- | --- | --- |'
    jq -r '.[] | "| \(.id) | [upstream](\(.url))\(if .releaseTag then " (`"+.releaseTag+"`)" else "" end) | \(.state) |"' "$evidence"
    printf '\n%s\n' 'Use the acceptance gates in [approval-interfaces.md](https://github.com/giantswarm/agent-platform/blob/main/docs/approval-interfaces.md). Record the tested release, resolved consumer dependency and protocol evidence before marking a feature available.'
    printf '\nEvidence: %s\n\n<!-- evidence:%s -->\n' "${RUN_URL:-local run}" "$fingerprint"
  } > "$body_file"
  if [ -z "$number" ]; then
    gh issue create --repo "$repository" --title 'Verify newly available upstream approval capabilities' \
      --body-file "$body_file" --assignee QuentinBisson --label team/bumblebee --type Task
  else
    gh issue edit "$number" --repo "$repository" --body-file "$body_file"
    if jq -e --argjson number "$number" 'any(.number == $number and .state == "CLOSED")' <<<"$issues" >/dev/null; then
      gh issue reopen "$number" --repo "$repository"
    fi
    gh issue comment "$number" --repo "$repository" --body-file "$body_file"
  fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  case "${1:-}" in
    collect) collect "$2" "$3" ;;
    report) report "$2" "$3" "$4" ;;
    *) echo 'Usage: approval-upstream-watch.sh collect MANIFEST OUTPUT | report EVIDENCE REPOSITORY BODY_FILE' >&2; exit 2 ;;
  esac
fi
