# Credential API

The optional `components.credential-api` component lets a person enter a credential in the browser, and writes it as a Secret with that person's identity. It has no MCP endpoint and no API that reads credentials. It runs in `agent-platform-credential-api`, apart from the managers. Managers authenticate with TokenRequest tokens issued for the `credential-api` audience. Kubernetes RBAC decides where a manager may open operations (below); credential-api keeps no list of managers, no list of namespaces and no record of where a key may be sent. The service's own contract is in credential-api's [`docs/api.md`](https://github.com/giantswarm/credential-api/blob/main/docs/api.md).

The component is off by default and installs credential-api `>=0.11.0 <0.12.0`: the floor is the release the wiring needs, the ceiling the 0.x line its values are proven against (0.x components end at a minor, `make verify-range-ceilings`).

```yaml
components:
  credential-api:
    enabled: true
  agent-manager:
    versionRange: ">=4.9.0 <5.0.0"
credential-api:
  installation: example
  existingSecret: credential-api
```

`credential-api.managers`, `tenancy`, `platformNamespace`, `ownerLabels`, `listingAccess`, `namespaceSelector`, `destinationList`, `auditCapacity` and `auditRetention` fail the render: credential-api has none of them.

## Derived values

- `credentialOrigin`: `https://credentials.<global.domain>`.
- `oauth.issuer`: `global.identity.issuerUrl`, else muster's login issuer.
- `claimMappings`: how the installation's API server maps a person's ID token to a Kubernetes user, as a structured authentication issuer's `claimMappings`: `username.claim` is `kagent.controller.auth.userIdClaim` (`email`), and `username.prefix`, `groups.claim` and `groups.prefix` are `kagent.controller.authorization`'s `usernamePrefix`, `groupsClaim` and `groupsPrefix`, the values kagent-extensions maps people with. credential-api writes a person's Secret by impersonating that user, so the mapping must match the API server.
- `gatewayAPI.parentRefs`: the chart-owned edge Gateway's `https` listener when `gatewayApi.gateway.create` is true, else `global.gatewayApi.parentRefs`, else the `https` listener of `giantswarm-default` in `envoy-gateway-system`, the Gateway the chart's other public routes default to.

A value set under `credential-api` wins over the derived one. `credential-api.oauth.kubernetesAudience` fails the render: credential-api's sign-in token is for credential-api alone.

## Installation inputs

- An OAuth client `credential-api` at the identity provider, with the exact redirect URI `https://credentials.<domain>/credentials/callback`. It needs no entry in the Kubernetes audience client's `trustedPeers`: credential-api asks for no other audience.
- Kubernetes 1.36 or later, where constrained impersonation (`ConstrainedImpersonation`) is on by default.
- The Secret named by `existingSecret`, in `agent-platform-credential-api`, with `client-secret` (the OAuth client's), `session-key` (a random 32-byte base64 key) and the Valkey user name and password: `valkey-username` and `valkey-password`, or `valkey-url` (an authenticated URL, whose host credential-api does not use). The chart passes the platform Valkey's address as `credential-api.valkey.address` (`<valkey Service>.<namespace>.svc:6379`) while the valkey component is on; an installation's own address stands. Provision it through the installation's secret management, never through chart values or command arguments.
- DNS and a TLS certificate for `credentials.<domain>`. The listener the route attaches to must accept routes from `agent-platform-credential-api`: the chart-owned edge Gateway's `https` listener does while the component is on (`gatewayApi.gateway.create`); another Gateway's listener needs it allowed.

The page, sign-in and API are all under `/credentials` on that host, routed straight to the service. The portal opens the page in a popup; the service is not routed on the portal's origin.

## What the chart installs

- A ResourceQuota of 4096 ConfigMaps in its namespace, for its operation records and capacity ledger (`operationCapacity`).
- The ClusterRoles `credential-api:manager` and `credential-api:writer`, bound to no one (below), and `impersonate:user-info` on `users` and `groups` for its own ServiceAccount.
- A NetworkPolicy for its own ports, and a PodDisruptionBudget. From 0.11 the manager API has a port of its own, 8081, which the NetworkPolicy opens only to the namespaces in `credential-api.networkPolicy.managerNamespaces`; the page stays on 8080. This chart derives that list (`agent-platform.credentialApi.managerNamespaces`) from the managers it binds below: the operator's `credentialApi.managers`, Model Manager while it manages credentials and agent-manager while it and kagent are on. An own list stands.

## Who may open operations

credential-api opens an operation only for a manager whose ServiceAccount holds `create` on `operations` in group `credential.giantswarm.io` in the namespace the operation targets, with the resource name set to the Secret's `name` (or its `generateName` for a new Secret); it checks that by a SubjectAccessReview on every call. Its chart ships the ClusterRole `credential-api:manager` with that rule, bound to no one. The binding is the only scope credential-api has, so the platform binds it per namespace and never cluster-wide.

credential-api writes the Secret, and sends the commit-mode dry run, by impersonating the person: the person's RBAC and admission decide, and the audit log names the person as `impersonatedUser`. Its chart ships the ClusterRole `credential-api:writer` (`impersonate-on:user-info:create` and `update` on Secrets), bound to no one: the platform binds it to credential-api's ServiceAccount wherever it binds `credential-api:manager`, so credential-api writes nowhere else and reads nothing.

In every organization namespace agent-platform-operator binds `credential-api:manager` to the managers that run beside credential-api, agent-manager and connector-manager, by one RoleBinding (its `additionalRoleBindings`, which the chart derives: `agent-platform.operator.credentialApiManagers`, forwarded to the connectivity release as `credentialApi.managers`), and `credential-api:writer` to credential-api's ServiceAccount (`credentialApi.serviceAccount.name`, from `credential-api.serviceAccount.name`), while the organizations are on and not on a remote target. The connectivity chart's admission policies admit that binding from the operator alone. `connector-manager.serviceAccount.create: false` without `connector-manager.serviceAccount.name` fails the render.

agent-manager's ServiceAccount is also bound to `credential-api:manager`:

- in `public-agents`, by the connectivity chart's RoleBinding `<agent-manager>-credential-api-manager`, while the organizations are on;
- in the kagent namespace, by the same RoleBinding, while the organizations are off: agent-manager keeps the installation's models there.

credential-api is bound to `credential-api:writer` beside it there (`<agent-manager>-credential-api-writer`), and in Model Manager's installation model namespace (`credential-api-writer`).

credential-api's ServiceAccount token may name any user and groups it impersonates, so a stolen token could act as a staff group bound to `cluster-admin`. In every namespace where `credential-api:writer` is bound, the ValidatingAdmissionPolicy `agent-platform-impersonated-secret-writes` therefore holds a Secret create or update to a name starting with `tenant-credential-` and type `Opaque` when the requester is no ServiceAccount and carries no `authentication.kubernetes.io/credential-id` extra. The API server sets that extra on everyone who signs in: a client certificate, a ServiceAccount token, and an OIDC token with a `jti`, which Dex puts in every ID token. credential-api holds no impersonation of `userextras`, so it cannot assert one. People who sign in themselves, Flux and other controllers are not held. Requests made by impersonating someone without that extra are: credential-api's, `kubectl --as`, and agent-manager acting as an organization principal. `make verify-impersonated-secret-writes` proves it on an API server, with credential-api's own roles.

The chart binds no other manager. Where a key may be sent is not credential-api's: only `agent-platform:admin` and the organization's Flux write the objects that name a key in an organization namespace ([docs/reference.md](reference.md)).

## agent-manager

With credential-api and agent-manager's downstream OAuth enabled, the chart derives `agent-manager.credentials.apiURL` (the in-cluster Service on the manager port, `http://credential-api.<namespace>.svc:8081`, or `:8080` while `components.credential-api.versionRange` admits a release before 0.11) and `agent-manager.credentials.audience` (`credential-api.audience`). The version range must begin at `4.9.0-rc.2` or later on 4.x, or `5.0.0-rc.41` or later on 5.x. Explicit values take precedence. Agent-manager uses a projected token for that audience to open operations for models and egress policies. MCP URL elicitation directs people to the credential page.

With credential-api and Model Manager OAuth enabled, a Model Manager range starting at `2.2.0-rc.7` or later receives a credential-api Service URL and audience. The connectivity chart grants its ServiceAccount access in the installation model namespace, and the operator grants it access in organization namespaces. Egress targets the credential-api pods on the manager port, as for agent-manager. The installed Model Manager range is controlled by `components.model-manager.versionRange`.

## Connectors

A connector is a muster `MCPServer`. Its key is a Secret it names in `headersFrom` or an `auth.authorizationServer.clientCredentialsSecretRef`, and muster reads that Secret with its own ServiceAccount to send it to the connector. muster's chart grants that read in its own namespace only, so while the organizations and muster are on (not on a remote target) agent-platform-operator binds muster's ServiceAccount in every organization namespace to `muster-secret-reader`, `get` on Secrets only (its `additionalRoleBindings`, which the chart derives: `agent-platform.operator.musterSecretReader`). The connectivity chart renders the ClusterRole and its admission policies admit that binding from the operator alone. Which Secret a connector may name stays with admission: a `tenant-credential-*` Secret of its own namespace (`agent-platform-tenant-credential-refs`).

connector-manager opens credential-api operations for a connector's new key. It is a component of this chart (`components.connector-manager`, off by default), and the operator binds it to `credential-api:manager` in every organization namespace (above). While it does, the chart derives `connector-manager.credentials.apiURL` and `connector-manager.credentials.audience` as for agent-manager, and `connector-manager.networkPolicy.credentialAPI`, the egress to credential-api's pods on the manager port. With an own `credentials.apiURL` the chart derives none of these: set `connector-manager.networkPolicy.credentialAPI.port` to the port that URL reaches. The operator binds connector-manager in no other namespace, so it takes no key for a connector of muster's own namespace, nor, after the change-over, for a new Public connector in `public-agents`. connector-manager also needs its own key, which seals the credential page's requestState: its chart generates one from 0.2.0-rc.10 (giantswarm/connector-manager#74), and an own `connector-manager.oauth.encryptionKey.secretKeyRef` (a Secret with a 32-byte key) stands. This chart derives no key.

## Key names

A key is shared only by objects of one kind: models, egress policies or connectors (giantswarm/giantswarm#40002). The managers name a new key after its kind, `tenant-credential-model-`, `tenant-credential-egresspolicy-` or `tenant-credential-connector-` (agent-manager still writes `modelconfig-` and `remotemcpserver-`). Keys written before that, `tenant-credential-<name>`, do not say which kind uses them.

In an organization namespace `agent-platform-tenant-credential-kind-names` refuses a ModelConfig, EgressPolicy, RemoteMCPServer or muster MCPServer that starts to use such a key, created with it or updated to it. An object that already used it keeps working, and every write of it gets a warning from `agent-platform-tenant-credential-kind-names-warn`, which also lands in the audit log. Before the release that ships agent-manager 5, which refuses them altogether, point each object that uses one at a new key entered through its manager. Replacing the value of a key keeps its name, except in model-manager, which always writes a new key. Flux recreating such an object, after its namespace was deleted for example, is refused too.

## Network permissions

While the component is on, the agentgateway data-plane egress policy allows traffic to credential-api's pods in the selected namespace on TCP 8080, the page's port, and the agent-manager and Model Manager egress policies on the manager port (8081 from credential-api 0.11, else 8080; `credentialApi.managerPort` in the connectivity release), in both policy flavors. The Valkey policy admits credential-api as a client.

## Sign-in rate limit

The service limits sign-ins per replica (`signIn.rate`, `signIn.burst`), for all clients together. A per-client limit on `/credentials/signin` at the gateway is not in place yet: giantswarm/giantswarm#39606.

## Not covered here

Model Manager opens forms for model creation and per-model key replacement. Commit mode, encryption and ciphertext pickup are giantswarm/giantswarm#39474.
