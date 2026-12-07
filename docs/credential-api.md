# Credential API

The optional `components.credential-api` component lets a person enter a credential in the browser, and writes it as a Secret with that person's identity. It has no MCP endpoint and no API that reads credentials. It runs in `agent-platform-credential-api`, apart from the managers. Managers authenticate with TokenRequest tokens issued for the `credential-api` audience and may open operations only under their configured kind prefixes. The service's own contract is in credential-api's [`docs/api.md`](https://github.com/giantswarm/credential-api/blob/main/docs/api.md).

The component is off by default and installs credential-api `>=0.7.0 <0.8.0-0`: the floor is the release the wiring needs, the ceiling the 0.x line its values are proven against (0.x components end at a minor, `make verify-range-ceilings`).

```yaml
components:
  credential-api:
    enabled: true
credential-api:
  installation: example
  existingSecret: credential-api
  managers:
    system:serviceaccount:model-manager:model-manager:
    - tenant-credential-model-
    system:serviceaccount:connector-manager:connector-manager:
    - tenant-credential-connector-
```

## Derived values

- `credentialOrigin`: `https://credentials.<global.domain>`.
- `oauth.issuer`: `global.identity.issuerUrl`, else muster's login issuer.
- `oauth.kubernetesAudience`: the first of `global.identity.kubernetes.audiences`.
- `tenancy`: `agentPlatformOrganizations.enabled`. `platformNamespace`: the kagent namespace.
- `gatewayAPI.parentRefs`: the chart-owned edge Gateway's `https` listener when `gatewayApi.gateway.create` is true, else `global.gatewayApi.parentRefs`, else the `https` listener of `giantswarm-default` in `envoy-gateway-system`, the Gateway the chart's other public routes default to.

A value set under `credential-api` wins over the derived one.

## Installation inputs

- An OAuth client `credential-api` at the identity provider, with the exact redirect URI `https://credentials.<domain>/credentials/callback`. On Dex, add `credential-api` to the Kubernetes audience client's `trustedPeers`.
- The Secret named by `existingSecret`, in `agent-platform-credential-api`, with `client-secret` (the OAuth client's), `session-key` (a random 32-byte base64 key) and the Valkey user name and password: `valkey-username` and `valkey-password`, or `valkey-url` (an authenticated URL, whose host credential-api does not use). The chart passes the platform Valkey's address as `credential-api.valkey.address` (`<valkey Service>.<namespace>.svc:6379`) while the valkey component is on; an installation's own address stands. Provision it through the installation's secret management, never through chart values or command arguments.
- DNS and a TLS certificate for `credentials.<domain>`. The listener the route attaches to must accept routes from `agent-platform-credential-api`: the chart-owned edge Gateway's `https` listener does while the component is on (`gatewayApi.gateway.create`); another Gateway's listener needs it allowed.

The page, sign-in and API are all under `/credentials` on that host, routed straight to the service. The portal opens the page in a popup; the service is not routed on the portal's origin.

## What the chart installs

- A ResourceQuota of 4096 ConfigMaps in its namespace. The service refuses to start unless `auditCapacity + 6 × operationCapacity + 16` fits in it. The defaults (2000 and 256) use 3552. Raise `operationCapacity` only together with a lower `auditCapacity`.
- A cluster-scoped ValidatingAdmissionPolicy and binding, `agent-platform-credential-api-credential-target`. It refuses a Secret write by a person (not a ServiceAccount) that carries credential-api's namespace-UID annotation when the namespace or organization changed since the person confirmed. It needs ValidatingAdmissionPolicy (Kubernetes 1.30 or newer). Flux installs it with the identity it uses for every component.
- A NetworkPolicy for its own ports, and a PodDisruptionBudget.

## Network permissions

While the component is on, the agentgateway data-plane policy admits credential-api's pods in the selected namespace on port 8080, in both policy flavors, and the Valkey policy admits them as a client. Both are absent while it is off.

## Sign-in rate limit

The service limits sign-ins per replica (`signIn.rate`, `signIn.burst`), for all clients together. A per-client limit on `/credentials/signin` at the gateway is not in place yet: giantswarm/giantswarm#39606.

## Not covered here

Existing portal credential consumers keep their current flow until their migration slices. Model credentials move to model-manager in that migration. Commit mode, encryption and ciphertext pickup are giantswarm/giantswarm#39474.
