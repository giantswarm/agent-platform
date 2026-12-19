{{- define "agent-platform.modelManager.credentials" -}}
{{- $model := index .Values "model-manager" | default dict -}}
{{- $floor := include "agent-platform.semverRangeFloor" (dig "model-manager" "versionRange" "" .Values.components) -}}
{{- $out := dict -}}
{{- if and $floor (semverCompare ">=2.2.0-rc.7" $floor) (dig "oauth" "enabled" false $model)
  (dig "muster" "oauth" "server" "enabled" true (.Values.muster | default dict))
  (include "agent-platform.modelManager.credentialManagerEnabled" .) -}}
{{- $namespace := dig "credential-api" "targetNamespace" "agent-platform-credential-api" .Values.components -}}
{{- $url := printf "http://credential-api.%s.svc:8080" $namespace -}}
{{- if eq (dig "credentials" "apiURL" "" $model | default $url) $url -}}
{{- $audience := dig "audience" "credential-api" (index .Values "credential-api" | default dict) -}}
{{- $out = dict "namespace" $namespace "apiURL" $url "audience" (dig "credentials" "audience" "" $model | default $audience) -}}
{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{- define "agent-platform.modelManager.credentialManagerEnabled" -}}
{{- $model := index .Values "model-manager" | default dict -}}
{{- if and (not (dig "kagent" "disableWiring" false $model))
  (not (include "agent-platform.targetSecretName" .))
  (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent"))
  (include "agent-platform.componentEnabled" (dict "root" . "name" "model-manager"))
  (include "agent-platform.componentEnabled" (dict "root" . "name" "credential-api")) -}}
true
{{- end -}}
{{- end -}}

{{- define "agent-platform.modelManager.credentialManager" -}}
{{- $model := index .Values "model-manager" | default dict -}}
{{- $name := dig "serviceAccount" "name" "" $model -}}
{{- if not $name -}}
{{- if not (dig "serviceAccount" "create" true $model) -}}
{{- fail "model-manager.serviceAccount.name is required when credential-api is enabled and serviceAccount.create is false" -}}
{{- end -}}
{{- $name = required "model-manager.fullnameOverride is required for credential-api access" (dig "fullnameOverride" "" $model) -}}
{{- end -}}
{{- if eq $name "default" -}}
{{- fail "Model Manager credential-api access requires a dedicated ServiceAccount" -}}
{{- end -}}
{{- $namespace := include "agent-platform.changeOver.kagentNamespace" (dict "root" . "block" "model-manager") | default (dig "kagent" "namespace" "kagent" $model) -}}
{{- dict "name" $name "namespace" (include "agent-platform.componentNamespace" (dict "root" . "name" "model-manager")) "installationNamespace" $namespace | toJson -}}
{{- end -}}
