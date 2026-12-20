{{/*
CLI values are inert configuration. Session grants and destination-scoped
gateway bindings own access. Explicit Harness entries, including empty values,
override these defaults by name. Git's indexed configuration is one unit: any
explicit GIT_CONFIG_* entry replaces all git defaults. The commit-msg hook is
defined in git configuration (git 2.54), on unless git.trailers.enabled is
false, and writes its trailers only in a Session, whose actor name kagent
projects at /run/kagent/identity/name. Its Co-authored-by names the agent from
KAGENT_AGENT_NAMESPACE and KAGENT_AGENT_NAME where the runtime sets them,
else the Harness the hook is rendered for.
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
{{- range concat (list .values.harness) (.values.harnesses | default list) -}}
{{- $configured := .env | default list -}}
{{- $names := dict -}}
{{- range $configured -}}
{{- $_ := set $names .name true -}}
{{- end -}}
{{- if and (gt (len $hosts) 1) (not (hasKey $names "GITLAB_HOST")) -}}
{{- fail "multiple GitLab hosts require an explicit GITLAB_HOST in kagent.harness.env and each kagent.harnesses[].env" -}}
{{- end -}}
{{- $environment := list -}}
{{- $gitConfigured := false -}}
{{- range $configured -}}
{{- if hasPrefix "GIT_CONFIG_" .name -}}
{{- $gitConfigured = true -}}
{{- end -}}
{{- end -}}
{{- if not $gitConfigured -}}
{{- $environment = append $environment (dict "name" "GIT_CONFIG_COUNT" "value" (ternary "3" "1" $hookOn)) -}}
{{- $environment = concat $environment (deepCopy $credentialHelper) -}}
{{- if $hookOn -}}
{{- $environment = concat $environment (list
  (dict "name" "GIT_CONFIG_KEY_1" "value" "hook.agent-trailers.event")
  (dict "name" "GIT_CONFIG_VALUE_1" "value" "commit-msg")
  (dict "name" "GIT_CONFIG_KEY_2" "value" "hook.agent-trailers.command")
  (dict "name" "GIT_CONFIG_VALUE_2" "value" (include "agent-platform.kagent.gitTrailersHook" (dict "harness" (.name | default "kagent") "email" $coAuthorEmail)))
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
{{- $coAuthor = printf "a=%s; [ -n \"$KAGENT_AGENT_NAME\" ] && a=${KAGENT_AGENT_NAMESPACE:+$KAGENT_AGENT_NAMESPACE/}$KAGENT_AGENT_NAME; set -- \"$1\" --if-exists addIfDifferent --trailer \"Co-authored-by: $a <%s>\"; " .harness .email -}}
{{- end -}}
{{- printf "f() { s=$(cat /run/kagent/identity/name 2>/dev/null) || return 0; s=${s#session-}; [ -n \"$s\" ] || return 0; %sm=$1; shift; git interpret-trailers --in-place \"$@\" --if-exists replace --trailer \"Agent-Session: $s\" \"$m\"; }; f" $coAuthor -}}
{{- end -}}
