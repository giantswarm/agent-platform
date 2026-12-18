{{/* vim: set filetype=mustache: */}}
{{/*
A person's own ChatGPT login as this release renders it, as JSON
{namespace, name, codexBaseUrl}: the EgressPolicy chatgpt
(kagent/chatgpt-egresspolicy.yaml) in the kagent namespace, and the baseUrl
of the keyless OpenAI ModelConfig on the Codex backend whose Agents name it
(kagent.chatgptLogin's origin and pathPrefix, without the trailing slash).
Empty while the EgressPolicy does not render: kagent off or no
kagent.chatgptLogin.

Usage: with include "agent-platform.kagent.chatgptLogin" ., then fromJson
(fromJson of the empty string is a map with an Error key, never empty)
*/}}
{{- define "agent-platform.kagent.chatgptLogin" -}}
{{- if include "agent-platform.componentEnabled" (dict "root" . "name" "kagent") -}}
{{- with dig "chatgptLogin" dict (.Values.kagent | default dict) -}}
{{- dict "namespace" ($.Values.kagent.namespaceOverride | default $.Release.Namespace) "name" "chatgpt" "codexBaseUrl" (printf "%s%s" .origin .pathPrefix | trimSuffix "/") | toJson -}}
{{- end -}}
{{- end -}}
{{- end -}}
