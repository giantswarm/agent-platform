{{/*
CLI values are inert configuration. Session grants and destination-scoped
gateway bindings own access. Explicit Harness entries, including empty values,
override these defaults by name. A Substrate actor takes at most 32 variables
and kagent sets most of them itself, so all git settings share one,
GIT_CONFIG_PARAMETERS, the variable `git -c` hands its settings on in
(tests/verify-kagent-harness.py counts them). The git settings are one
unit: any explicit GIT_CONFIG_* entry replaces all git defaults. Every Harness
of the kagent release's harnesses map gets them (kagent, claude and codex while
on, and additional[]), and so does every BYO Harness of the connectivity
release, with or without workspaces; safe.directory admits the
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
{{- $credentialHelper := "!f() { test \"$1\" = get && printf 'username=x-access-token\\npassword=kagent-credential-injected\\n'; }; f" -}}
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
{{- $settings := list
  (dict "key" "credential.helper" "value" $credentialHelper)
  (dict "key" "safe.directory" "value" "/mirrors/*")
-}}
{{- if $hookOn -}}
{{- $settings = concat $settings (list
  (dict "key" "hook.agent-trailers.event" "value" "commit-msg")
  (dict "key" "hook.agent-trailers.command" "value" (include "agent-platform.kagent.gitTrailersHook" (dict "harness" $entry.name "email" $coAuthorEmail)))
) -}}
{{- end -}}
{{- $environment = append $environment (dict "name" "GIT_CONFIG_PARAMETERS" "value" (include "agent-platform.kagent.gitConfigParameters" $settings)) -}}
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
A list of git settings (key, value) in the format of GIT_CONFIG_PARAMETERS:
'key'='value' pairs separated by a space, a single quote inside one as '\''.
Git reads it since 2.31, after GIT_CONFIG_COUNT, and a `git -c` adds to it.
*/}}
{{- define "agent-platform.kagent.gitConfigParameters" -}}
{{- $pairs := list -}}
{{- range . -}}
{{- $pairs = append $pairs (printf "'%s'='%s'" (.key | replace "'" "'\\''") (.value | replace "'" "'\\''")) -}}
{{- end -}}
{{- join " " $pairs -}}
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
