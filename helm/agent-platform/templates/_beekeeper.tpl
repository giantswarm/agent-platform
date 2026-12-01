{{/* Values of the coordinator release when components.beekeeper is enabled. */}}
{{- define "agent-platform.beekeeper.values" -}}
{{- if not (include "agent-platform.componentEnabled" (dict "root" . "name" "muster")) -}}
{{- fail "components.beekeeper.enabled needs muster: enable components.muster.enabled" -}}
{{- end -}}
{{- if not (include "agent-platform.organizations.on" .) -}}
{{- fail "components.beekeeper.enabled needs organizations: enable agentPlatformOrganizations.enabled" -}}
{{- end -}}
{{- $own := .Values.beekeeper | default dict -}}
{{- $config := $own.config | default dict -}}
{{- $issuer := dig "oidc" "issuerURL" "" $config | default .Values.global.identity.issuerUrl | required "set beekeeper.config.oidc.issuerURL or global.identity.issuerUrl to the installation's Dex issuer" -}}
{{- $installation := $config.installation | default (dig "installationName" "" (.Values.backstage | default dict)) | required "set beekeeper.config.installation or backstage.installationName to the installation name" -}}
{{- $orgs := $config.organizations -}}
{{- if not (hasKey $config "organizations") -}}
{{- $orgs = list -}}
{{- range dig "muster" "oauth" "server" "organizationPrincipals" list .Values.muster -}}
{{- $orgs = append $orgs (dict "name" .organization "namespace" .namespace "principal" (dict "clientID" .clientId)) -}}
{{- end -}}
{{- end -}}
{{- if not $orgs -}}
{{- fail "set beekeeper.config.organizations or configure muster.muster.oauth.server.organizationPrincipals with the organization's name, namespace and Dex client ID" -}}
{{- end -}}
{{- $cilium := eq (include "agent-platform.shape.networkPolicyFlavor" .) "cilium" -}}
{{- $policy := $own.networkPolicy | default dict -}}
{{- $enabled := dig "enabled" (and .Values.networkPolicy.enabled $cilium) $policy -}}
{{- if and $enabled (not $cilium) -}}
{{- fail "beekeeper.networkPolicy.enabled needs Cilium for API ingress and egress: set it to false on this cluster" -}}
{{- end -}}
{{- $ns := dig "muster" "namespace" "" $policy | default (include "agent-platform.muster.namespace" .) -}}
{{- dict "config" (dict "installation" $installation "oidc" (dict "issuerURL" $issuer) "organizations" $orgs)
         "networkPolicy" (dict "enabled" $enabled "muster" (dict "namespace" $ns)) | toJson -}}
{{- end -}}
