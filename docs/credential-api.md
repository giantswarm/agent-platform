# Credential API

The optional `components.credential-api` component lets a person enter a credential in the browser, and writes it as a Secret with that person's identity. It has no MCP endpoint and no API that reads credentials. It runs in `agent-platform-credential-api`, apart from the managers. Managers authenticate with TokenRequest tokens issued for the `credential-api` audience. Kubernetes RBAC decides where a manager may open operations and who may see a namespace's credentials (below); credential-api keeps no list of managers. The service's own contract is in credential-api's [`docs/api.md`](https://github.com/giantswarm/credential-api/blob/main/docs/api.md).

The component is off by default and installs credential-api `>=0.7.0 <0.8.0-0`: the floor is the release the wiring needs, the ceiling the 0.x line its values are proven against (0.x components end at a minor, `make verify-range-ceilings`).

```yaml
components:
  credential-api:
    enabled: true
credential-api:
  installation: example
  existingSecret: credential-api
```

`credential-api.managers`, `tenancy`, `platformNamespace`, `ownerLabels` and `listingAccess` fail the render: credential-api no longer has them.

## Derived values

- `credentialOrigin`: `https://credentials.<global.domain>`.
- `oauth.issuer`: `global.identity.issuerUrl`, else muster's login issuer.
- `oauth.kubernetesAudience`: the first of `global.identity.kubernetes.audiences`.
- `namespaceSelector`, the namespaces credential-api serves: with `agentPlatformOrganizations.enabled`, the organization namespaces (the label `agent-platform.giantswarm.io/organization` exists); without, the kagent namespace by `kubernetes.io/metadata.name`. `destinationList` keeps credential-api's default, `credential-destinations`.
- `gatewayAPI.parentRefs`: the chart-owned edge Gateway's `https` listener when `gatewayApi.gateway.create` is true, else `global.gatewayApi.parentRefs`, else the `https` listener of `giantswarm-default` in `envoy-gateway-system`, the Gateway the chart's other public routes default to.

A value set under `credential-api` wins over the derived one.

## Installation inputs

- An OAuth client `credential-api` at the identity provider, with the exact redirect URI `https://credentials.<domain>/credentials/callback`. On Dex, add `credential-api` to the Kubernetes audience client's `trustedPeers`.
- The Secret named by `existingSecret`, in `agent-platform-credential-api`, with `client-secret` (the OAuth client's), `session-key` (a random 32-byte base64 key) and the Valkey user name and password: `valkey-username` and `valkey-password`, or `valkey-url` (an authenticated URL, whose host credential-api does not use). The chart passes the platform Valkey's address as `credential-api.valkey.address` (`<valkey Service>.<namespace>.svc:6379`) while the valkey component is on; an installation's own address stands. Provision it through the installation's secret management, never through chart values or command arguments.
- DNS and a TLS certificate for `credentials.<domain>`. The listener the route attaches to must accept routes from `agent-platform-credential-api`.

The page, sign-in and API are all under `/credentials` on that host, routed straight to the service. The portal opens the page in a popup; the service is not routed on the portal's origin.

## What the chart installs

- A ResourceQuota of 4096 ConfigMaps in its namespace. The service refuses to start unless `auditCapacity + 6 × operationCapacity + 16` fits in it. The defaults (2000 and 256) use 3552. Raise `operationCapacity` only together with a lower `auditCapacity`.
- A cluster-scoped ValidatingAdmissionPolicy and binding, `agent-platform-credential-api-credential-target`. It refuses a Secret write by a person (not a ServiceAccount) that carries credential-api's namespace-UID annotation when the namespace or organization changed since the person confirmed. It needs ValidatingAdmissionPolicy (Kubernetes 1.30 or newer). Flux installs it with the identity it uses for every component.
- A NetworkPolicy for its own ports, and a PodDisruptionBudget.

## Who may open operations and see credentials

credential-api authorizes by Kubernetes RBAC, with two ClusterRoles its chart ships and binds to no one:

- `credential-api:manager` (`create` on `operations` in group `credential.giantswarm.io`): whoever deploys a manager binds it to the manager's ServiceAccount, by a ClusterRoleBinding or a RoleBinding per namespace. credential-api checks it by a SubjectAccessReview in the namespace an operation targets. This chart binds no manager.
- The listing of a namespace's credentials (`list` on `credentials` in group `credential.giantswarm.io`, checked by a SelfSubjectAccessReview with the person's token): while the component is on, `agent-platform:user`, `agent-platform:editor` and `agent-platform:admin` carry that rule, so an organization's members see its listing. `agent-platform:platform-user`, every person's role in the kagent namespace and in `public-agents`, does not. Neither namespace is served while `namespaceSelector` selects the organization label.

## Destination lists

credential-api writes the entry of a saved credential in its namespace's `credential-destinations` list, and refuses a save in a namespace without one; it never creates a list. agent-platform-operator creates a missing list in each organization namespace and in `public-agents` and never changes one. Admission holds those writes:

- `agent-platform-credential-destinations-writers` admits the operator's create of the list in an organization namespace, and no update or delete by it.
- `agent-platform-organization-operator-configmaps` (Deny) refuses every ConfigMap create by the operator but the list in an organization namespace (not the kagent namespace) or in `public-agents`: RBAC cannot name the object of a create, and the operator's ClusterRole holds `create` on every ConfigMap.
- The chart labels `public-agents` with `agent-platform.giantswarm.io/agents: "true"`, the label the operator writes on every Agent namespace when it is missing. `agent-platform-organization-operator-namespaces` refuses the operator's write on that namespace, even one that changes nothing, so the operator sends none.

## Network permissions

While the component is on, the agentgateway data-plane policy admits credential-api's pods in the selected namespace on port 8080, in both policy flavors, and the Valkey policy admits them as a client. Both are absent while it is off.

## Sign-in rate limit

The service limits sign-ins per replica (`signIn.rate`, `signIn.burst`), for all clients together. A per-client limit on `/credentials/signin` at the gateway is not in place yet: giantswarm/giantswarm#39606.

## Not covered here

Existing portal credential consumers keep their current flow until their migration slices. Model credentials move to model-manager in that migration. Commit mode, encryption and ciphertext pickup are giantswarm/giantswarm#39474.
