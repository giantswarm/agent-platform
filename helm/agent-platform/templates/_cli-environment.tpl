{{/*
CLI values are inert configuration. Session grants and destination-scoped
gateway bindings own access. Explicit Harness entries, including empty values,
override these defaults by name. Git's indexed configuration is one unit: any
explicit GIT_CONFIG_* entry replaces all git defaults. Every Harness of the
kagent release's harnesses map gets them (kagent, claude and codex while on,
and additional[]), with or without workspaces; safe.directory admits the
repository mirrors under /mirrors, which another user owns. The commit-msg hook
is defined in git configuration (git 2.54), on unless git.trailers.enabled is
false, and writes its trailers only in a Session, whose actor name kagent
projects at /run/kagent/identity/name. Its Co-authored-by names the Harness
the hook is rendered for; the Session identifies the agent.
*/}}
{{- define "agent-platform.kagent.cliEnvironment" -}}
{{- $hosts := list -}}
{{- $schemes := dict -}}
{{- $kinds := dict -}}
{{- range .providers -}}
{{- $_ := set $kinds .kind true -}}
{{- if eq .kind "gitlab" -}}
{{- $url := urlParse .values.url -}}
{{- $host := $url.host -}}
{{- $_ := set $schemes $host $url.scheme -}}
{{- if not (has $host $hosts) -}}
{{- $hosts = append $hosts $host -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $gitlabHost := "" -}}
{{- if eq (len $hosts) 1 -}}
{{- $gitlabHost = first $hosts -}}
{{- end -}}
{{- $trailers := .trailers | default dict -}}
{{- $hookOn := ne (toString $trailers.enabled) "false" -}}
{{- $coAuthorEmail := $trailers.coAuthorEmail | default "" -}}
{{- if not (regexMatch "^([A-Za-z0-9._+-]+(\\[bot\\])?@[A-Za-z0-9.-]+)?$" $coAuthorEmail) -}}
{{- fail (printf "git.trailers.coAuthorEmail (%s) is not an email such as 41898282+agents[bot]@users.noreply.github.com" $coAuthorEmail) -}}
{{- end -}}
{{- $credentialHelper := list
  (dict "name" "GIT_CONFIG_KEY_0" "value" "credential.helper")
  (dict "name" "GIT_CONFIG_VALUE_0" "value" "!f() { test \"$1\" = get && printf 'username=x-access-token\\npassword=kagent-credential-injected\\n'; }; f")
  (dict "name" "GIT_CONFIG_KEY_1" "value" "safe.directory")
  (dict "name" "GIT_CONFIG_VALUE_1" "value" "/mirrors/*")
-}}
{{- $defaults := list -}}
{{- if hasKey $kinds "github" -}}
{{- $defaults = append $defaults (dict "name" "GH_TOKEN" "value" "ghu_kagent-credential-injected") -}}
{{- end -}}
{{- if hasKey $kinds "gitlab" -}}
{{- $defaults = concat $defaults (list
  (dict "name" "GITLAB_TOKEN" "value" "kagent-credential-injected")
  (dict "name" "GLAB_IS_OAUTH2" "value" "true")
  (dict "name" "GLAB_GIT_PROTOCOL" "value" "https")
  (dict "name" "GITLAB_HOST" "value" $gitlabHost)
  (dict "name" "GLAB_CHECK_UPDATE" "value" "false")
) -}}
{{- if eq (get $schemes $gitlabHost) "http" -}}
{{- $defaults = append $defaults (dict "name" "GLAB_API_PROTOCOL" "value" "http") -}}
{{- end -}}
{{- end -}}
{{- $harnesses := .values.harnesses | default dict -}}
{{- $entries := list -}}
{{- range $runtime := list "kagent" "claude" "codex" -}}
{{- with index $harnesses $runtime -}}{{- if ne (toString .enabled) "false" -}}{{- $entries = append $entries (dict "harness" . "name" (.name | default (printf "%s-default" $runtime))) -}}{{- end -}}{{- end -}}
{{- end -}}
{{- range ($harnesses.additional | default list) -}}
{{- $entries = append $entries (dict "harness" . "name" .name) -}}
{{- end -}}
{{- range $entry := $entries -}}
{{- with $entry.harness -}}
{{- $configured := .env | default list -}}
{{- $names := dict -}}
{{- range $configured -}}
{{- $_ := set $names .name true -}}
{{- end -}}
{{- if and (gt (len $hosts) 1) (not (hasKey $names "GITLAB_HOST")) -}}
{{- fail "multiple GitLab hosts require an explicit GITLAB_HOST in kagent.harness.env and in every kagent.harnesses[].env" -}}
{{- end -}}
{{- $environment := list -}}
{{- $gitConfigured := false -}}
{{- range $configured -}}
{{- if hasPrefix "GIT_CONFIG_" .name -}}
{{- $gitConfigured = true -}}
{{- end -}}
{{- end -}}
{{- if not $gitConfigured -}}
{{- $environment = append $environment (dict "name" "GIT_CONFIG_COUNT" "value" (ternary "4" "2" $hookOn)) -}}
{{- $environment = concat $environment (deepCopy $credentialHelper) -}}
{{- if $hookOn -}}
{{- $environment = concat $environment (list
  (dict "name" "GIT_CONFIG_KEY_2" "value" "hook.agent-trailers.event")
  (dict "name" "GIT_CONFIG_VALUE_2" "value" "commit-msg")
  (dict "name" "GIT_CONFIG_KEY_3" "value" "hook.agent-trailers.command")
  (dict "name" "GIT_CONFIG_VALUE_3" "value" (include "agent-platform.kagent.gitTrailersHook" (dict "harness" $entry.name "email" $coAuthorEmail)))
) -}}
{{- end -}}
{{- end -}}
{{- range $defaults -}}
{{- if not (hasKey $names .name) -}}
{{- $environment = append $environment (deepCopy .) -}}
{{- end -}}
{{- end -}}
{{- $_ := set . "env" (concat $environment $configured) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The commit-msg hook's command for one Harness. The Harness name goes into a
shell command, so it must be a Kubernetes object name.
*/}}
{{- define "agent-platform.kagent.gitTrailersHook" -}}
{{- if not (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" .harness) -}}
{{- fail (printf "Harness name %q is not a Kubernetes object name" .harness) -}}
{{- end -}}
{{- $coAuthor := "set -- \"$1\"; " -}}
{{- if .email -}}
{{- $coAuthor = printf "set -- \"$1\" --if-exists addIfDifferent --trailer \"Co-authored-by: %s <%s>\"; " .harness .email -}}
{{- end -}}
{{- printf "f() { s=$(cat /run/kagent/identity/name 2>/dev/null) || return 0; s=${s#session-}; [ -n \"$s\" ] || return 0; %sm=$1; shift; git interpret-trailers --in-place \"$@\" --if-exists replace --trailer \"Agent-Session: $s\" \"$m\"; }; f" $coAuthor -}}
{{- end -}}
