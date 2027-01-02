---
name: agent-platform-tools
description: Use when a question is about tools on the Agent Platform — Muster's meta-tools and call_tool, finding or running a tool, what a toolset or preset resolves to, why a tool is missing, refused or asks for approval, a connector's Allow/Ask/Block settings and presets, connectors and signing in to one, workflows, or model-manager.
metadata:
  version: "3.7.0"
---

# Tools on the Agent Platform

Docs: https://docs.giantswarm.io/overview/agent-platform/meta-tools/ (the concept),
https://docs.giantswarm.io/reference/muster/meta-tools/ (every meta-tool's fields),
https://docs.giantswarm.io/overview/agent-platform/toolsets/ and
https://docs.giantswarm.io/reference/muster/toolsets/ (toolsets and the selector grammar). What the
platform is belongs to the `agent-platform-overview` skill; agents and their building blocks to
`agent-platform-agent-management`.

## Muster is the tool surface

Every agent, IDE and portal session talks to one MCP endpoint, Muster, and sees a small fixed set of
**meta-tools** instead of the hundreds of tools behind it: `filter_tools`, `describe_tool` and
`call_tool` for discovery and execution; `list_tools` and `list_core_tools` for whole listings (large —
prefer `filter_tools`); and list/filter/describe/get tools for MCP resources and prompts. The set you
have is your own tool list. The one exception: an agent's organization connectors (below) are
tools of their own beside the meta-tools, called as functions, not through `call_tool`.

**The `call_tool` contract.** Every tool behind Muster runs as
`call_tool {"name": "<exact name>", "arguments": {…}}`, `name` first. The name is a string argument,
never a function of its own, and always the full catalogue name as `filter_tools` returns it
(`x_agent-manager_list_agents`, never `list_agents`): a short name from a skill, a prompt or memory
is not in the catalogue. A backend tool emitted as a function name fails with "tool not found".
`describe_tool`'s `invocation` line repeats this for every tool. Arguments follow the tool's
`inputSchema`: read `describe_tool` before the first call of a tool you have not used.

The reverse holds too: the meta-tools and the runtime's built-ins (`load_skill`, `read_file`, `bash`,
…) are functions, never a `name` for `call_tool`. `arguments` carries exactly the tool's
`inputSchema` properties, every required one set; never nest a second `name`/`arguments` pair in it.

**Name shapes.** `x_<server>_<tool>` is a connector's tool, prefixed with the server's registered
name; `core_<area>_<tool>` is one of Muster's own; `workflow_<name>` is a workflow. Servers of a
**family** (one instance per cluster or region) appear once under the family name and take an
instance argument (for example `management_cluster`); its valid values are the `enum` on the tool's
schema — take them from `describe_tool`, never guess or shorten them. Another installation's
management cluster is reachable only when it is in that `enum`; otherwise say so.

## What you see: the catalogue, filtered per request

The catalogue is computed on every request as three filters in order: the servers **this person is
signed in to**, the **workflows** available, and the **toolset** — the agent's selector list
(`preset:<name>`, `server:<name>`, `workflow:<name>`, `tool:<name>`; a server in an organization
namespace is `server:<namespace>/<name>`; a bare name selects only a server of muster's own
namespace; an organization's own connector is no Muster server and no selector reaches it), sent as the `X-Muster-Toolset` header or bound to the session when it starts. `filter_tools`, `describe_tool`, `list_tools` and
`call_tool` all answer within it; a call outside it is refused with an error naming the toolset. An
unknown preset is an error on every meta-tool call, never a fall-back to everything. A request without
any toolset sees the person's whole catalogue. An agent on chart 4.x always sends one: without a list of
its own it gets `preset:default`, and `preset:full` gives it everything the person can use. An agent on an
older chart without a toolset has implicit full access. `preset:default` and `preset:agent-platform`
select no `core_*` tool: where this skill names one, an agent on them has it only with `tool:<name>` in
its list.

Inline toolsets allow at most 128 selectors and 8192 UTF-8 bytes when joined with commas, from Muster
5.63.7 (32 selectors before; the `toolset.maxItems` of `x_agent-manager_create_agent` gives the current
count). These limits apply to the header, `filter_tools` argument and Session binding. Larger selections use an
existing preset or an admin-managed `toolsetPresets` entry; selecting All for a connector also
includes its future tools. Count limits do not limit the number of tools a preset resolves to.

**Composition, not authorization.** The toolset bounds the model. Every backend authorizes the
**person** (Kubernetes RBAC, a service's own accounts): an agent acts within *its toolset ∩ the
person's access*, and two people driving the same agent can see different tools.

## Finding and running a tool

1. A workflow first, where one fits: `filter_tools {"query": "<the question in words>"}` or
   `{"pattern": "workflow_*"}` — one call answers a whole question.
2. Otherwise shortlist with `filter_tools`: `pattern` (glob on names), `query` (ranked natural
   language), `description_filter`, `labels`; `limit`/`offset` page; `include_schema: true` only for
   the final candidates.
3. `describe_tool {"name": …}` for the authoritative description and schema, then `call_tool`.

**Servers still connecting.** From Muster 6.0.0 a listing waits a few seconds for the session's
servers, then answers with those that are ready. `list_tools` and `filter_tools` name the others in
`connecting`; their tools are missing from that answer. While `connecting` is not empty, list again
after a few seconds before you conclude a tool does not exist; `tools/list_changed` is only a hint.
A `call_tool` to such a server answers "server <name> is still connecting for this session: retry
the call in a few seconds": retry the same call, it is not a missing tool.

What a preset or toolset resolves to **for this caller**:
`filter_tools {"include_presets": true, "toolset": ["preset:<name>"]}` — `presets` lists every preset
with its description, `toolset_unmatched` the selectors that selected nothing, `toolset` (or
`toolset_bound`) what bounds you. It never widens your own toolset. Defining presets:
https://docs.giantswarm.io/tutorials/agent-platform/toolset-presets/.

## URL interactions and retries

Muster and its downstream managers can ask for a URL interaction, including sign-in,
consent or credential setup. Preserve the producer's message and show the URL for the
person's consent; never open or accept it automatically. Acceptance agrees to navigation
and does not prove the browser flow completed. Let the MCP client carry sealed
`requestState` and `inputResponses` on the same call, without changing its arguments.
These are protocol fields, never tool arguments. Decline or cancel stops that attempt.
An invalid-state or sealing error is a failure, not permission to retry without state.

## Connectors (MCP servers)

"Connector" names two things. A **Muster connector** is a Muster `MCPServer`, and an agent reaches
its tools through its `toolset`. An **organization's own connector** is a kagent `RemoteMCPServer`
in the organization namespace, or in its public namespace for a public agent, and an agent of that
namespace takes it by name with
`connectors` (`agent-platform-agent-management`); its calls go from the agent straight to the
connector with the connector's credential, not through Muster.

The Dev Portal calls MCP servers **connectors** (Customize → Connectors). Each is an `MCPServer`
resource (`muster.giantswarm.io`); `core_mcpserver_list` shows them with their state, where your toolset has it (`preset:agent-platform` does not). A
platform-shipped one carries the label `agent-platform.giantswarm.io/tool-group` (`agent-platform`:
the managers and kagent's session tools; `infrastructure`: the clusters underneath), and the presets
of those names select by it (`default`, what an agent without a list gets, includes `agent-platform`); no label means an installation or a person registered it. States:

- **`Auth Required`** is healthy: reachable, waiting for a person's sign-in.
- **`Awaiting Session`**: healthy, used with each caller's own identity; no sign-in to run. It turns
  `Connected` when a session calls it with its own token; a call that still fails is the person's
  token or access — sign in to the platform again, then check `status.conditions`.
- **`Failed`** is the outage; `status.lastError` says why.

When a muster `MCPServer` write is refused with "may name a Secret of muster's namespace or of
another namespace only when they may get it", the reference resolves to a Secret of muster's own
namespace or of another namespace than the MCPServer's, and the writer may not `get` it there.
`clientCredentialsSecretRef.namespace` selects that namespace; omitted or empty means the
MCPServer's namespace. Outside muster's namespace a Secret of the MCPServer's own namespace needs no
`get`: the namespace is the trust boundary. Report the refusal to the platform operator; do not
grant Secret read access to bypass it. The refusal is Kubernetes authorization, so another OAuth
sign-in will not fix it.

In an organization namespace a muster `MCPServer` names only `tenant-credential-*` Secrets of its
own namespace ("may name only tenant credentials"): pick an existing one or add a new key. In
`public-agents` the same holds unless the writer may `get` the Secret it names.

An organization's tool server is a muster `MCPServer` in its namespace with
`spec.auth.principalAudience`. The organization's principal reaches it with its own token for that
audience. When the server also names a provider App in `spec.auth.grantApp`, the organization's
members reach the same server with their grant of that App. A member without the grant gets
`auth_required` naming the App: give them the link. Once they grant it, the server's tools appear
under the same names the principal sees. Without `grantApp` the server has no credential for a
person and shows a member no tools. muster sends a grant only to a URL the platform lists for the App
(`providerApps[].serverURLs`). A server whose URL is not on that list is `Failed` with
`GrantAppNotAllowed`: report it to the platform operator.

connector-manager's tools (from 0.3.0) take a connector's place as `organization` and `public`,
never `namespace` (a call that sends it is refused). With `organization`: that organization's
namespace, or its public namespace with `public: true`. Without it: the platform's Public connectors,
in muster's namespace and, after the change-over, in `public-agents`, where a new one goes unless it
forwards the person's identity. Platform servers (label `agent-platform.giantswarm.io/tool-group`)
are not connectors: it neither lists, shows nor writes them. It has no `get_info`. From 0.4.0
`get_connector` and `list_connectors` give each connector `permissions.updateConnector` and
`permissions.deleteConnector`, and `list_connectors` gives `permissions.createConnectors` for the
place the call names: what you may do, asked as you. A missing key means not known, not no.

An organization admin can commit an organization's connector (connector-manager 0.5.0 and later):
`x_connector-manager_create_connector` (or `update_connector`, `delete_connector`) with
`organization`, `public: true` for its public namespace, and `mode: commit`. The pull request goes
to the organization's own path, the one its Flux Kustomization (`agents-<name>` or
`public-agents-<name>`) applies; `dryRun` shows it first. This needs an installation with the
organizations in commit mode (`agentPlatformOrganizations.fluxNamespace`, which the platform passes
to connector-manager) and connector-manager's commit mode (its `github.tokenExchange`). Without the
first an organization namespace has no commit target and the commit is refused, naming the cause;
without the second there is no commit mode. Then use `mode: apply` where the answer offers it, or
report it to the platform operator. The first commit answers `auth_required` naming the GitHub App:
give the person the link and call again once they granted it. A connector's new key goes into the
pull request as a SOPS-encrypted Secret, never in plain text.

Use `x_connector-manager_create_connector`, `update_connector`, and `delete_connector` for connector writes where connector-manager is installed. Omit `organization` for Platform Public, pass `organization` for an organization's own connectors, and add `public: true` for that organization's public connectors. Check the tool's schema before calling. Where connector-manager is installed, muster's `core_mcpserver_*` write tools are hidden and agent-manager's `set_organization_connector` refuses: a refusal from connector-manager ends the write, never retry it through another tool.

A connector-manager connector's
key is a Secret reference in its spec: `headersFrom` (a header muster sends) or
`auth.authorizationServer.clientCredentialsSecretRef` (an OAuth client registered with the server).
A reference with a `name` uses that Secret. A reference without a `name` asks for a new key: the
answer is a URL elicitation of credential-api's page, where the person enters the value; repeat the
call after the save and the connector is written naming the new Secret. Never put a value in a call
or a plain `headers` entry. Deleting a connector leaves its key Secret.

Where `x_connector-manager_replace_connector_credential` is available, organization admins can
replace a managed connector Secret from Customize › Credentials or from the tool. Use
`list_connectors` to find the Secret in `credentialReferences` and name it in the tool's `name`
argument, with the organization and `public: true` for its public namespace. Enter the replacement
on credential-api's page. All connectors using the Secret keep their references. In commit mode,
review the PR that updates the encrypted Secret. Flux applies the replacement after merge.
Connected servers load the replacement on reconnect.

For an existing direct kagent connector on an installation where `x_agent-manager_set_organization_connector` is not turned off (its description does not start with "Turned off on this installation";
organization admin): create it with a credential field — `credentialHeader` (default
`Authorization`; Secret `tenant-credential-<name>`, key `token`). Without one it has no credential:
`replaceCredential` on it does nothing and `x_agent-manager_replace_organization_credential` refuses
it, as nothing uses that Secret — set `credentialHeader` with `set_organization_connector`. The
client opens the credential page requested by MCP URL elicitation. On releases with the
credential-api URL elicitation change, a client without URL support gets a tool error with no
link. Report that error to the person. The separate 4.x agent-manager form can still return a
form link in `credentials[].next`. After the person saves, follow the tool's continuation and
check with `x_agent-manager_list_organization_connectors`
(non-empty `credentials`, `accepted: true`); where your toolset has it, `core_mcpserver_detect` probes the URL.

Whether an organization's connector is usable, from agent-manager 3.3.0: in
`x_agent-manager_list_organization_connectors`, each credential's `state` is `present` or
`missing` (whether its Secret exists, checked by a dry-run create as you; not whether it holds the
key) or `unknown` (the check failed, or you may not create that Secret: an editor gets `unknown`),
and each connector's `accepted`, `reason` and `message` are kagent's tool discovery. Usable:
`accepted: true` and no credential `missing`; `unknown` does not stop it. `accepted: false` is a
connector that does not work (a missing key, say): tell the person its `message`.
`accepted: null`: not reported yet. The list also holds each agent's binding to Muster: the
`RemoteMCPServer` that one HelmRelease renders with an agent of its name. It is no connector:
offer and use only the entries without `musterBindingOf`, which marks it with the agent's name
from agent-manager 3.3.4 (`musterBindingOf` in the tool's description). When no entry carries
the field (an older agent-manager, or you may not list the organization's Agents), leave out each
entry named like an agent of the organization. Every organization tool takes the organization by
its name, `organization`. Where its schema has `public`, `public: true` reaches the organization's
public namespace instead, except on the member tools, which refuse it
(`agent-platform-organizations`).

To replace a model key or an egress credential, read its Secret from the list:
`x_agent-manager_list_model_configs` (each model with a key) and
`x_agent-manager_list_egress_policies` (each destination with a credential) name it by
`credentialSecret` and `credentialKey` — names only, never a value. Pass them as `secret` and `key`
to `x_agent-manager_replace_organization_credential`, or as `credentialSecret` and `credentialKey`
to `x_agent-manager_set_organization_model` and `x_agent-manager_set_organization_egress_policy`,
with the same `organization` and `public` as the list; never ask the person for them.

Tools register live when a server connects. Adding connectors:
https://docs.giantswarm.io/tutorials/agent-platform/managing-mcp-servers/ and
https://docs.giantswarm.io/tutorials/agent-platform/connecting-custom-mcp-servers/.

## Tool approval: Allow, Ask, Block

Further reading (optional): https://github.com/giantswarm/agent-platform/blob/main/docs/tool-approval.md.
Muster decides every call by its tool's setting, whoever calls (an agent, the portal, Slack, Claude Code):

- **Allow** runs. **Ask**: a person confirms the exact call first (inline in portal chat, or on Muster's
  approval page); the call then runs once. An agent cannot decide its own request, and no token you
  hold decides one. **Block**: hidden, absent from `filter_tools`, refused as not found.
- A connector carries `spec.approval`: a `rule` for every tool without its own entry (**new tools
  follow it**, so `Block` hides every unreviewed tool) and per-tool entries by the server's own tool
  name (no `x_<server>_` prefix). Without `approval` it runs everything and is shown as *not
  reviewed*. An agent's settings can only tighten them (the strictest wins).
- `filter_tools` and `describe_tool` report each tool's `approval` for **you**: `setting`; `source`
  (`tool`, `connector`, `unreviewed`, `builtin`, `governance`, `unavailable`, and with agent tool
  lists `agent`, `agent-exception`); `new` for a tool without its own entry; `unavailable` with the
  reason when asking calls are refused here. The result's `governance` field says `trusted` or
  `governed`.
- **Presets** fill in every tool once, on save, from the tools listed then: *Recommended* (rule Ask,
  read-only tools Allow, the rest Ask), *Allow all*, *Ask all*. `core_mcpserver_create` requires
  `preset` or explicit `approval`; `core_mcpserver_set_approval` changes them (pass `generation` from
  `core_mcpserver_get` as `expectedGeneration`; a conflict means read again). connector-manager (0.5
  and later) does the same: `x_connector-manager_create_connector` requires `preset` or `approval`,
  and `x_connector-manager_set_connector_approval` changes them. Pass the `etag` of `get_connector`
  as `etag`. On `conflict`, read the connector again. Only a connector admin
  (whoever may update `mcpservers` in its namespace, the `connector-admin` role) may write them, and
  an agent writing them always asks a person. Whether you are one: connector-manager's
  `permissions.updateConnector` (above); otherwise the write, made as you, decides, and a refusal
  names the missing right. The portal wizard pre-selects *Allow all* on a trusted
  platform, *Recommended* on a governed one. The platform's management servers arrive on *Allow all*,
  its infrastructure servers (Kubernetes, Prometheus, Cluster API) on *Recommended*, with
  Kubernetes' `exec` and `port_forward` blocked.
- Model Manager's `add_backend` and `add_serving_backend` ask agents for approval in both governance modes.
- **When a call asks**, you get an approval link (or an `approval_required` text with the URL). Give
  the person the link as is, wait, then call the tool again with the same arguments **as the same
  client** (any MCP session of it): approved, it runs once; declined, accept it and never retry
  another way. When that run asks the person for input instead of finishing (a key page,
  `input_required` or `-32042`), call again with their answer: the same approval covers it, and
  only a run that finishes uses it up. Another client of the person asks anew. A workflow asks
  once, up front, for all its steps. At most 3 calls of one client (10 of one person) wait at a time. Never press *Approve*
  yourself or ask the person to approve something you did not show them; with no person to open the
  link the call expires and is refused.
- `core_approval_get` and `core_approval_decide` are for a trusted human UI backend only. They
  require the person's identity and a separately reviewed projected ServiceAccount bearer token.
  An agent must never invoke them to answer its own approval, obtain that token or retry a refusal
  through another transport. MCP Tasks and elicitation replies alone grant no approval authority.
- **Built in, every mode** (agents only): asked before adding or repointing a connector, changing
  approval settings, creating, changing or deleting a workflow, granting or changing access
  (organization members, connectors, models, egress, credentials), adding a model backend,
  approving an action or a toolchain source, or changing Muster's configuration (that one asks every
  caller). A **governed** platform also asks an agent before every tool of the platform's own servers
  that is not a read on their safe list, new tools too, and before Muster's own non-read tools. A
  **trusted** one (the default) leaves those to the connectors' settings. A person is only ever
  asked by the connectors' settings.
- Missing prerequisites (Muster's Valkey store, its OAuth server with browser sign-in, a public URL
  on that server's origin) make every asking call refused with the reason, reported as
  `approval.unavailable`; tell the person, it is the installation's to fix. So does an MCPServer CRD
  without `spec.approval` (every server tool refused until upgraded). Without a redirect allowlist
  entry the person returns to the portal or Slack by hand.

## Workflows

A `Workflow` resource is a list of tool calls Muster runs server-side, returning one shaped answer; it
is registered as `workflow_<name>` and called like any tool — far fewer calls and tokens than the same
investigation with raw tools. Which workflows exist is installation-specific: `core_workflow_list` or
`filter_tools {"pattern": "workflow_*"}`; `describe_tool` shows a workflow's arguments and its
description. A workflow whose steps are all read-only is itself read-only and part of the built-in
`read-only` preset. Authoring: https://docs.giantswarm.io/tutorials/agent-platform/authoring-workflows/.

## model-manager

model-manager manages the models an installation hosts. Find its tools with
`filter_tools {"pattern": "x_model-manager_*"}`, then `describe_tool`. With the 2.1 hosting tools, use
`list_serving_backends` to find a backend, `download_model` to download weights,
`serve_model` to start serving, and `stop_serving_model` to stop. Use
`list_downloaded_models` for the weights inventory and `list_served_models` for
running models. `wire_model` registers a served model as an Agent Platform model. The server
is on by default, and serving backends are registered at runtime.
If `filter_tools` reports Model Manager under `servers_requiring_auth`, have the caller sign in
to `model-manager` as [below](#when-a-tool-is-missing-or-refused), then retry.
With commit mode and the direct GitHub App enabled, `wire_model` and
`unwire_model` can open a pull request as the caller. If the tool returns a
GitHub URL elicitation, let the caller open it with their MCP client. Retry
after they finish browser authorization. A client without URL mode receives
an authorization refusal. Keep the connect URL out of chat and tool arguments.
An empty result means it is not deployed here or you are not signed in to it. List Agent Platform
models with `x_agent-manager_list_model_configs`. Bringing a model:
https://docs.giantswarm.io/tutorials/agent-platform/bring-your-own-model/.

## Confidential OAuth clients

External integrations can register as separate confidential clients of muster's OAuth server using
`client_secret_basic`, `client_secret_post` or `private_key_jwt`, once the supporting muster release
is deployed. Provisioning needs the operator's registration bearer token; never request or display
it in a conversation. Use authorization code with PKCE S256, request the registered muster scope
(`mcp` where configured), and send the canonical MCP `resource` in authorization and token requests.
The authenticated client ID identifies the integration; each person's grant remains separate.
For `private_key_jwt`, sign each request with a fresh assertion whose sole `aud` is the authorization
server's discovered issuer identifier. Multiple replicas require shared Valkey replay protection.
Upgrading existing Valkey storage requires stopping OAuth traffic and old writers, migrating the
family revocation index, then restarting every replica on the new release before restoring traffic.
Use the linked operator procedure; old binaries must not write to migrated storage.
Muster keeps the upstream identity-provider credentials and forwards or exchanges them according
to the backend's configuration. Never send a muster access token directly to a backend.

A connector explicitly configured with `auth.tokenExchange.idJAG` obtains its own resource token
automatically from the person's muster login. It needs no separate backend sign-in; a source
login that cannot be refreshed requires signing in to muster again. ID-JAG mode never falls back to forwarding the
person's token. Kubernetes backends keep their own OAuth sign-in with `grantScope: subject`
until Dex supports delegated exchanges. For a discovered subject-scoped grant, its advertised
resource must be on the MCP transport URL's origin for another session to adopt it.

The bundled Kubernetes server is registered through its in-cluster Service URL.
Its canonical OAuth resource may differ from that transport URL. Muster's warning release
accepts valid cross-origin identifiers for operator-managed backends with a `DEPRECATED:`
warning. Verify ownership and the transport mapping; exact RFC 9728 resource matching
is not enforced on that discovery path. Resource identifiers are unchanged.

Client configuration management is opt-in through
`muster.oauth.server.enableClientManagementEndpoint`. Store the registration access token in a
secret manager and use the returned `registration_client_uri`, not a constructed management URL.
Rotate by registering and verifying a replacement, then deleting the old registration with its
own registration access token. With client deletion checks on every replica, deletion rejects
existing access tokens and refresh requests across replicas. These guarantees apply to client-bound
tokens; self-issued exchange JWTs without a client binding remain valid until expiry.
After Valkey loss, provision a new
registration and obtain fresh user authorizations; restoring an old snapshot can restore retired
clients. Procedure and version prerequisites:
[Confidential clients](https://github.com/giantswarm/muster/blob/main/docs/how-to/confidential-clients.md).

## When a tool is missing or refused

- After a Valkey-backed installation enables muster encryption, old sign-ins and actor bindings
  can be unreadable. Once the rollout finishes, sign in again and start a new Session so
  agent-manager binds its actor. Unreadable bindings grant no credentials and can be replaced
  without waiting for their TTL. Operator guidance:
  [Encryption upgrades](https://github.com/giantswarm/muster/blob/main/docs/operations/installation.md#more-than-one-replica).
- `filter_tools` with a `pattern` names, under `servers_requiring_auth`, each connector whose tools
  a sign-in would unlock, with its `auth_tool`: call `core_auth_login` with that `server` from this
  conversation and give the person the sign-in link it returns. An agent whose tool list leaves
  `core_auth_login` out (`preset:default`, `preset:agent-platform`) names that one connector in a
  search instead (`filter_tools {"pattern": "x_model-manager_*"}`, no wildcard in front): a client
  that takes MCP URL elicitations then shows the person the sign-in. A client that takes none gets the
  link in the result of a call to one of the connector's tools; to sign in without knowing one, the agent
  needs `tool:core_auth_login` in its list (`["preset:default", "tool:core_auth_login"]` for an agent
  without one, as a written list replaces the default). Either way the connector itself has to be in the list: a connector of your own is not in
  `preset:default`, add its `server:<name>` (`server:<namespace>/<name>` for one outside muster's
  namespace). An entry with an `error` and no `auth_tool` cannot be signed
  in to from this session: tell the person its `error` as is and do not call `core_auth_login`, which refuses it the same way.
- A connector pinning `spec.auth.authorizationServer` reads `Auth Required` until the person signs
  in, even when its backend lists tools without a token and refuses only the calls (Google's remote
  MCP servers). Before giantswarm/muster#1984 such a connector read `Connected`, listed its tools,
  failed every call with `authorization required`, and `core_auth_login` answered it as already
  connected: report that as a platform bug; another sign-in does not help.
- A sign-in elsewhere (the Dev Portal's Customize → Connectors, `muster auth login` on the CLI)
  reaches this conversation only for a connector with `grantScope: subject` (`core_mcpserver_get`:
  `spec.auth.grantScope` or `spec.auth.authorizationServer.grantScope`). An own-account (OAuth)
  connector without it signs in per session: the portal shows it as "Portal only", and every agent
  conversation needs its own sign-in. Never send the person to the portal for such a connector.
- `filter_tools {"include_presets": true, "toolset": [<the agent's selectors>]}`: `toolset_unmatched`
  names selectors that select nothing (a server not signed in to, a renamed tool, an empty preset).
- An error **naming the toolset** on `call_tool` is composition — the tool is outside the toolset.
  Change the agent (`agent-platform-agent-management`), not the call.
- An undispatched `call_tool` error with `structuredContent.status: unauthenticated`
  means muster refused the caller's token. Show its reason and obtain a valid token.
  Backend sign-ins use `auth_required` or URL elicitation instead.
- `auth_required` naming a provider App (structured `apps`, each with its `authUrl`) answers a call
  that needs the person's grant of that GitHub App: a commit (`mode: commit` on agent-manager,
  cluster-manager or model-manager), pinning or reading a private skill, or a tool of an
  organization's server that names the App in `spec.auth.grantApp`. Where the manager
  fetches the grant per call (its `github.tokenExchange`), only that call asks and everything else
  works without it; a manager still pinned to its App asks at sign-in, before any call. Give the
  person the link and call again once they signed in.
- An agent acting for a person never receives the person's grant of a Git host: its commit, and its
  pin or read of a private skill, are refused (`forbidden`). The person does it in their own session.
- Every write except a delete in `mode: commit` is refused, also on a dry run and before the GitHub
  grant is asked for, when the Flux Kustomization of the commit target sets
  `spec.postBuild.substituteFrom`: Flux would fill each `${...}` in the written files with values
  from ConfigMaps or Secrets that the person may not be able to read. The answer names the
  Kustomization and writes nothing. connector-manager 0.1.0-rc.21 refuses it as `invalid_request`,
  also for `suspend_connector` and `restart_connector`, but not on a dry run that also gives a new
  credential (there the real call refuses, giantswarm/connector-manager#44). model-manager 2.0.8
  refuses it as `invalid_request`. cluster-manager 0.41.0-rc.16 refuses `create_node_pool` and
  `create_cluster`. For agent-manager, see `agent-platform-agent-management`. Inline
  `spec.postBuild.substitute` values are allowed. Do not look for another way to write the files:
  tell the person that the owner of that Kustomization must remove `spec.postBuild.substituteFrom`,
  or that the objects go where another Kustomization applies them, or use `mode: apply` where the
  answer offers it.
- `forbidden` or `Unauthorized` from a backend concerns its authorization; a toolset change cannot
  grant backend permissions. A successful agent-manager read with `releaseWithheld` is a partial
  answer, not an error: use the readable Agent data and explain which release details are unavailable.
  Do not send an authenticated person through sign-in again or blame them for this platform limit.
- `approval_required`, or an approval link instead of a result: the tool's setting is Ask (above). A
  tool that `filter_tools` no longer lists may be blocked for you: its connector's admins decide.
- A tool missing while its server is in `connecting`, or a "still connecting" call error, is not
  absent: list or call again after a few seconds (above).
- "tool `x_…` not found" from the runtime: a backend tool was emitted as a function — go through
  `call_tool`.
- An issuer discovery or TLS error is installation connectivity, not a request for the person to
  sign in again. The managers' `oauth.dex.allowPrivateURLs` (workspace-manager's included) stays `false`: Dex discovery
  reaches private addresses through the normal proxy settings without that opt-in. If a manager
  refuses an old `true`, remove it. Each server fetches its own Dex's key set from a private address
  without a setting: `oauth.sso.allowPrivateIPs` and muster's `dex.allowPrivateIPJWKS` (alias
  `dex.allowPrivateIPOIDC`) are deprecated; do not set them to repair discovery. Operator checks and migration:
  [OAuth issuer connectivity](https://github.com/giantswarm/agent-platform/blob/main/docs/authentication.md#oauth-issuer-connectivity).
- A `DEPRECATED:` warning about a backend's advertised `resource` naming another origin can
  indicate an operator-managed private tunnel whose URL differs from the canonical resource.
  Have the operator verify ownership and the tunnel mapping; do not change resource identifiers
  or pin an authorization-server issuer to hide the warning. Cross-origin acceptance is a
  documented RFC 9728 compatibility exception, not proof of safe token reuse. Tenant resource
  checks, discovered subject-scoped grant binding and TLS verification remain enforced.
  Browser Origin warnings concern the operator's allowed origins, not the person's credentials.
  Configuration and migration:
  [Muster browser origins and discovery](https://github.com/giantswarm/muster/blob/main/docs/reference/configuration.md#browser-origins-and-mcp-discovery).
- Everything else: https://docs.giantswarm.io/tutorials/agent-platform/troubleshooting/.
