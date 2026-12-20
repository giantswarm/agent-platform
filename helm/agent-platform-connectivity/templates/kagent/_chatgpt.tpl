{{/* vim: set filetype=mustache: */}}
{{/*
A person's own ChatGPT login as this release renders it, as JSON
{namespace, name, codexBaseUrl}: the EgressPolicy chatgpt of egressPolicies
(kagent/egresspolicies.yaml) in the kagent namespace, and the baseUrl of the
keyless OpenAI ModelConfig on the Codex backend whose Agents name it (its
destination's origin and its path authentication's pathPrefix, without the
trailing slash). Empty while
the EgressPolicy does not render: kagent off or no egressPolicies.chatgpt.

Usage: with include "agent-platform.kagent.chatgptLogin" ., then fromJson
(fromJson of the empty string is a map with an Error key, never empty)
*/}}
{{- define "agent-platform.kagent.chatgptLogin" -}}
{{- if include "agent-platform.componentEnabled" (dict "root" . "name" "kagent") -}}
{{- $policy := dig "chatgpt" dict (.Values.egressPolicies | default dict) -}}
{{- if kindIs "map" $policy -}}
{{- with first ($policy.destinations | default list) -}}
{{- $path := first (.pathAuthentications | default list) | default dict -}}
{{- dict "namespace" ($.Values.kagent.namespaceOverride | default $.Release.Namespace) "name" "chatgpt" "codexBaseUrl" (printf "%s%s" .origin ($path.pathPrefix | default "") | trimSuffix "/") | toJson -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
