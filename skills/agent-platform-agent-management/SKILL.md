---
name: agent-platform-agent-management
description: Use when asked to create, change, inspect, troubleshoot, re-pin or delete an agent on the Agent Platform, to choose its model, skills, toolset (its tool list and Allow/Ask/Block settings) or egress, or to read, continue or evaluate one of its sessions.
metadata:
  version: "3.13.1"
---

# Managing agents and their building blocks

Public pages: https://docs.giantswarm.io/tutorials/agent-platform/create-an-agent/ and
https://docs.giantswarm.io/tutorials/agent-platform/troubleshooting/. Muster's meta-tools, the
`call_tool` contract, toolsets and connectors are the `agent-platform-tools` skill; the skill format
and what a pin is are `agent-platform-skill-authoring`; whether a task needs a new agent, and its
start link, are `agent-platform-agent-routing`. The one reference here is
`references/system-prompt.md`: the paragraph every tooled agent's prompt needs, and a template.

## The agent unit

One agent is one Flux `HelmRelease` of the `agent` chart in a namespace agent-manager manages.
helm-controller renders a kagent `Agent` — prompt, model config, pinned skills and plugins, toolset,
egress, and the `Harness` that runs it — and, for a tooled agent, a `RemoteMCPServer` pointing at
Muster. The Harness boots the agent into a golden snapshot and the Agent reports `Ready`. Any change is
a new revision: running sessions keep theirs, new sessions start from the new one.

Its building blocks are separate resources the agent names: a `ModelConfig` (the model), skills from
the configured skill sources, a toolset (Muster selectors and presets), its organization's own
connectors (`connectors`), `EgressPolicy`s (the origins it may reach), a Harness. agent-manager picks
and pins them; it never writes model configs or egress policies.

Runtime compute limits belong to the Harness. Platform owners set
`kagent.harness.resources` or each `kagent.harnesses[].resources`; CPU and memory
independently fall back to `kagent.config.runtimeDefaults` (1 CPU and 1Gi).
Session limits stay pinned across Harness sizing changes. Create a Session to use
new limits, and budget the shared worker pool for its actors and runtime overhead.

A toolset's selector count is the `maxItems` of the `toolset` property in
`x_agent-manager_create_agent`'s input schema (`describe_tool`); read it there. From Muster 5.63.7 and
agent chart 2.6.1 it is 128 selectors and 8192 UTF-8 bytes joined with commas; before that, 32.
agent-manager refuses a toolset over the limits: use a preset. The complete serialized Session binding
must fit its 16 KiB JSON body limit, including escaped names and other fields.

Where the reference lives — fetch it, never quote it from memory:

- Managed namespaces, chart and version, the platform Harness, skill-manager (`skillManager`), the
  skills credential, API versions and `capabilities`: `x_agent-manager_get_info`. Skill sources and
  their skills: `agent-platform-skill-authoring`.
- The values schema and the manifests a set of values renders: `x_agent-manager_validate_agent` with
  the intended values returns the composed manifests and every violation, writing nothing. It is also
  how a GitOps `HelmRelease` is drafted: validate, copy. A repeated skill name within one plugin's
  selection produces one violation; name collisions between plugins or with standalone skills are
  also refused.

## How an agent is managed

`x_agent-manager_list_agents` reports `managed` per agent:

- **`helmrelease`** — written live through agent-manager, as you. This includes a release whose
  Flux labels name a Kustomization that does not list it (the labels are forged or left over), or
  one that has a `spec.kubeConfig` (a `secretRef` or a `configMapRef`; a `configMapRef` alone from
  agent-manager 4.2.0-rc.22 and later): it applies to another cluster, whatever its inventory lists.
- **`gitops`** — the Flux Kustomization that the release's labels name lists it and has no
  `spec.kubeConfig`, so Flux applies it.
  A live write is refused; with `mode: commit`
  (where `get_info` `capabilities.commit` is true) agent-manager opens the pull request as you.
  Without your grant of its GitHub App, the commit answers with that App's sign-in link.
  In agent-manager 4.3.0-rc.6 and later, every `mode: commit` write is refused (`conflict`,
  nothing is written) where the target path's `kustomization.yaml` on the branch that the write
  commits to does not list `agent-manager` and the write does not change that file: Flux would not
  apply the agent. On the head of the agent's open pull request, the answer names that head: tell
  the person to list `agent-manager` in that file again, or to close the pull request, then call
  again. Where the write would open a new pull request, the answer says to call again: do so one
  time, and when the same answer comes back, give the person its text. A delete of the last agent
  of that path is not refused for this. In agent-manager 4.3.0-rc.7 and later, it is refused where
  it removes the `agent-manager` directory, that file lists `agent-manager` and the write does not
  change that file: Flux would fail on a directory that does not exist. On the head, tell the
  person to take `agent-manager` out of that file, or to close the pull request, then call again;
  where the write would open a new pull request, do as above. In agent-manager 4.3.0-rc.11 and
  later, a delete, or a move of an agent out of the target path, is also refused where the write
  does not change that file, the base branch had no `agent-manager/kustomization.yaml` when
  agent-manager planned the write, and that branch has one that lists files the write removes: Flux
  would fail on those files. On the head, tell the person to take those files out of `agent-manager/kustomization.yaml`, or to
  close the pull request, then call again; where the write would open a new pull request, do as
  above. In agent-manager 4.3.0-rc.7 and later, a write that does not change the target path's
  `kustomization.yaml` is also refused where Kustomize and agent-manager read that file on the
  base branch differently (two `resources` keys, `bases`, another form of the entry); in
  4.3.0-rc.11 and later, a write that changes that file is also refused for this. In agent-manager
  4.3.0-rc.11 and later, a delete, or a move of an agent out of the target path, is also refused
  where, on the base branch, a `kustomization.yml` or `Kustomization` of that path lists
  `agent-manager` and the `agent-manager` directory has no kustomization file: that path does not
  build now either. In agent-manager 4.3.0-rc.12 and later, a write that keeps a file in that
  directory is also refused where the target path's `kustomization.yaml` on the base branch, as the
  write leaves it, lists `agent-manager` more than once (for example under `bases` and
  `resources`). These refusals of the base branch also come on a dry run, and each answer names the
  file and the change to make. Give the person that change, to make on the base branch, and call
  again only after the person makes it: before that, the answer is the same.
  In agent-manager 5.0.0-rc.13 and later, a write of an agent's file in `mode: commit`
  (`create_agent`, `update_agent`, `update_agent_access`, `set_agent_approval`, and the target of
  `move_agent`) is refused (`invalid_request`, nothing is written, also on a dry run and where you
  name that target) when the Flux Kustomization of the target sets `spec.postBuild.substituteFrom`:
  Flux would fill each `${...}` in the file with values from ConfigMaps or Secrets that the person
  may not be able to read. The answer names the Kustomization. `delete_agent` and the source of
  `move_agent` are not refused, and inline `spec.postBuild.substitute` values are allowed. Do not
  look for another way to write the file. Tell the person that the owner of that Kustomization must
  remove `spec.postBuild.substituteFrom`, or that the agent goes where another Kustomization applies
  it; for a new agent, `mode: apply` is a way out too.
  Where the Kustomization builds from a source that is not a GitRepository (an OCIRepository, a
  Bucket), both modes refuse the release and name that source: the change belongs there.
  Never `force` a write onto it.
- **`unconfirmed`** (agent-manager 4.2.0 and later) — the release's Flux labels name a Kustomization
  that cannot confirm them. `gitOpsUnconfirmed` says why. Flux may apply the release, so a live
  write is refused. Never `force` a write onto it. What to do depends on the reason:
  - The Kustomization is gone, or has no inventory yet: use `mode: commit`. Where agent-manager
    finds no target, its answer asks you to name `repository`, `branch` and `path`: ask the person
    for them. Without them, call again once Flux applied the Kustomization. In an organization's
    namespace (agent-manager 4.2.0-rc.20 and later), the answer names the organization's content
    path instead (in its public namespace, the public path): a target that you name there must be
    that path, else the answer is `invalid_request`. On an installation without the organizations
    commit mode (agent-manager 4.3.0-rc.4 and later), `mode: commit` has no content path in an
    organization's namespace. Where agent-manager finds no target there, a target that you name is
    refused as `unsupported` (the answer names `tenants.commit.repository`), and no pull request
    opens. In agent-manager 4.3.0-rc.5 and later, the answers there that find no target ask for no
    target: they name `tenants.commit.repository` and the way out. For labels that cannot be
    confirmed, the way out is to call again once Flux applied the Kustomization. The way out is
    `mode: apply` only for a new agent that no object of the namespace gives a target, or whose
    Namespace's Kustomization has `spec.targetNamespace`. So do not ask the person for a target
    there. `mode: apply` is refused for an `unconfirmed` release (`gitops_owned`), also where the
    `unsupported` answer says to use mode apply. When the way out does not help, tell the person
    that the platform team must turn on the organizations commit mode.
  - You may not read the Kustomization: for the organization's own Kustomization, which
    agent-manager may not read either, `mode: commit` uses the organization's content path. For
    any other Kustomization, and for the organization's own one without the organizations commit
    mode (which names no content path), `mode: commit` is refused too (`forbidden`), also with a
    named target: tell the person that someone who may read that Kustomization must make the
    change.
  - The read failed: call again later.
- **`platform`** — ships with the Agent Platform (the default agent itself). Every update, re-pin and
  delete is refused; it changes only through the platform's configuration and releases. Say so.
  The General Assistant uses `default.model.name` in the platform agent namespace.
  `default.agent.modelName` overrides it. On installations without an explicit
  reference, agent-manager fills it once from the namespace's default.
- **`none`** — a bare Agent without a release.
- **`unknown`**: a required Flux read was forbidden, so management details are unavailable.
  `releaseWithheld` explains which release namespace is involved. This is a successful partial
  read, not a sign-in failure. It does not establish that the agent has no release. The editor
  role grants Flux reads in the site's Flux namespace; it does not grant access to a release in
  another namespace such as `flux-giantswarm`. A readable platform label keeps `managed: platform`.

## Working with agent-manager

agent-manager's tools are `x_agent-manager_*` through `call_tool`, acting as the person. Discover
them with `filter_tools` (`pattern`) and read each schema with `describe_tool` before its first call;
never assume an argument. The agent tools drop an unknown key without an error: the prompt is
`systemMessage`, a skill is `{name, path, git: {url, ref}}`, never a bare name. The order:

1. `x_agent-manager_get_info` and the owner, before any other setup question: where may the person
   create an agent? `x_agent-manager_list_organizations` answers each organization's `permissions`,
   asked as the person: `createAgents: true` is one they may create agents in, `manage` adds its
   public namespace; a missing `createAgents` is not known, so offer that one last and say the
   save may be refused. The Platform's editors are the platform team: offer it only to a person who
   says they are one. Offer only these owners, each in plain words: who can start the agent and who
   can change it (an organization's members, and its editors change it; everyone signed in, and the
   organization's admins change it; everyone, and the platform team changes it). There is no
   personal owner: never accept one the platform does not have ("my own space", "just me"); offer
   the real ones again. Where the person may create an agent nowhere, say so first, with who can
   add them (the answer's `none`, and the portal's **Organizations** page), and run no setup.
   Every agent tool takes the owner the same way:
   `organization: <name>` for an organization's agent, `organization` with `public: true` for an
   agent of its public namespace (every person may start it; only the organization's admins write
   there; only where `describe_tool` shows `public`, and check that the answer carries
   `public: true`), no `organization` for the Platform's, and `organization` with `cluster` for an agent on
   that organization's workload cluster; never an organization's namespace (refusals and `public`:
   `agent-platform-organizations`). A namespace whose label
   `agent-platform.giantswarm.io/organization` is empty is not a ready organization's namespace:
   the tools answer a call with its `organization` as `conflict`, "organization <name> is not ready
   yet: agent-platform-operator has not reported its namespace" (its public namespace with
   `public: true`). The tools give the same answer for a short time after an organization is
   created. So when `x_agent-manager_list_organizations` already shows that namespace
   (`namespace`, or `publicNamespace`) and a call again a short time later gets the same answer,
   tell the person that the platform team must fix the label. Then the choices from live lists:
   `x_agent-manager_list_model_configs` with that `organization` and `public` and without them (the
   Platform's),
   `x_skill-manager_list_skills` before any prompt is drafted (per source: ref, the commit it resolves
   to, path, readOnly, each skill's description, and each plugin with its `format`: `agent-plugins`
   needs a `skills` selection from its listed skills, `claude-code` loads whole — judge a skill from
   that listing, or read it with `x_skill-manager_get_skill`; `load_skill` knows only your own skills),
   `x_agent-manager_list_egress_policies` for the owner, presets from `filter_tools {"include_presets": true}`. A
   skill whose name or description matches the agent's purpose settles what the purpose means:
   propose pinning it. Ask the person one setup question per turn (purpose, owner, name, model,
   tools), each with your proposed answer and how many questions are left; never list them all at
   once.
2. `x_agent-manager_validate_agent` → the plan written out and confirmed (below) →
   `x_agent-manager_create_agent` →
   `x_agent-manager_get_agent_status` until `ready` (about a minute; the golden snapshot is the long
   part) → a first turn as the person (`x_agent-manager_start_session`, where offered). `valid: true`
   is not enough: `manifests.values` holds every field you meant to set, or a key was wrong. Poll the
   status about every 30 s for up to about five minutes; still `progressing`, tell the person its summary and call it
   again at the start of your next turn.
3. `x_agent-manager_update_agent` for follow-ups: only the fields passed change; `skills`, `plugins`,
   `egress` and `toolset` replace their whole list. Where `x_agent-manager_update_agent_access`
   exists, `update_agent` takes only name, description, prompt, model, tags, icon, labels and
   annotations; the tool list, skills, plugins, egress, connectors, Harness and toolchains go to
   `update_agent_access`, and settings to `set_agent_approval`. `refreshSkills: true` re-pins every git skill and
   plugin to the head of its ref, as you: it fails when you cannot read one of the agent's
   repositories.

`start_session` can relay a URL interaction required by a workspace or toolchain read.
Follow `agent-platform-tools`' consent and retry rules. Do not report a session as
started while its tool call awaits input, or retry with changed arguments.

With a first `message`, agent-manager requests kagent's HITL extension on the
initial A2A turn. An approval or URL interaction may leave that task waiting for
the person; the portal resumes the same task after their answer. A started
session or an accepted URL interaction does not authorize the pending operation.

`start_session` and `x_agent-manager_send_session_message` answer once the agent accepted the turn;
poll `x_agent-manager_get_session` with `lastTurns: 1` until the turn is final.

- **A follow-up**: `send_session_message` with `sessionId`, `message` and a `requestId` you reuse on
  a retry (it sends once). Refused with `conflict` while the last turn runs: poll, then send.
- **A paused turn** (`INPUT_REQUIRED` or `AUTH_REQUIRED`, its `input` in `get_session`): call
  `send_session_message` with `sessionId` and no `message`. agent-manager asks the person in a form
  of your MCP client (the agent's questions, or a yes or no per tool call, rejected unless they say
  yes) and sends their answer. Never answer for them; the tool takes no answer from you. Declined
  or cancelled, nothing is sent and the turn keeps waiting: do not call again unless they ask.
  A client without form elicitation, and a sign-in pause, are refused: the person answers in the
  portal.

If an unchanged retry fails with invalid request state after reaching another
Muster replica, ask the platform owner to check that all replicas read the same
`oauth-encryption-key` from the existing OAuth Secret. This key also encrypts
stored credentials; do not replace it to repair a retry. See
`docs/authentication.md` for the platform wiring.

## The rules the tools do not tell you

- Workspace CLI configuration belongs to the Harness's literal environment.
  The platform supplies inert git values with workspaces enabled and forge CLI
  values for its configured GitHub and GitLab providers;
  `kagent.harness.env` and each `kagent.harnesses[].env` override them by name.
  One GitLab provider supplies its host; with several, explicitly select
  `GITLAB_HOST` on every Harness. Never put a real provider token
  there: the Session grant and gateway binding control access independently.
- **Forge access as the person**: each workspace provider instance with sign-in has a platform
  `EgressPolicy` of the same name (for example `github`, `gitlab`), copied into every organization
  namespace: its git and API hosts with the person's own login. An agent that clones, pushes or runs `gh` or `glab`
  names that policy in its `egressPolicyRefs`; never a raw origin for a forge host, which carries no credential.
  An agent on a coding Harness may name only these curated policies (`curated` in
  `list_egress_policies`); agent-manager references them itself for the Harness origins they carry
  (`github.com`, `api.github.com`), and the 2.x to 3.x agent migration does the same for existing agents. The person connects the forge in muster once; until then `start_session`
  answers `auth_required` with muster's sign-in for that provider App (where agent-manager knows
  muster's credential provider), and pass that link to the person.

- **What starts an agent**: today only a person, in a session: in the Dev Portal (**New session**
  or the agent's start link), in a Slack thread where the installation runs klaus-gateway, or
  through `x_agent-manager_start_session`. No webhook, event, schedule or other system starts one:
  never offer such a trigger. For a job that should follow an event (a booked meeting, a new
  ticket), say that a person starts the agent when it happens.
- **Technical name**: DNS-1123, at most 63 characters, chosen by the person, never derived from the
  display name in silence. It names the release and the Agent; the display name and description are
  what the portal and Slack show.
- **Model**: the cheapest config from the live list that can do the job, never invented — an agent
  on a missing or not-accepted config never boots. No suitable model: a hosted API model with a key is
  `x_agent-manager_set_organization_model` (organization admin with `organization`, and
  `public: true` for the public namespace's own model and key, or cluster admin without it for the
  installation's models; the key goes into the credential form it links). Native Vertex models also take nonsecret `projectID` and `location`;
  upload their JSON only in that credential form. Direct Vertex calls are
  unmetered by the LLM gateway. A local or Hugging Face model is model-manager (`agent-platform-tools`); a
  subscription model — a keyless OpenAI model on `https://chatgpt.com/backend-api/codex`, `apiFormat:
  responses`, whose agents name the EgressPolicy `chatgpt` — is the platform's configuration in git,
  which no tool writes.
- **Toolset**: the smallest that does the job; `preset:none` for chat only; the broadest preset only
  on an explicit request. An own-account (OAuth) connector without `grantScope: subject` needs a
  sign-in in each of the agent's conversations (`agent-platform-tools`); say so before choosing it.
- **Tool approval** (further reading, optional: https://github.com/giantswarm/agent-platform/blob/main/docs/tool-approval.md):
  today a toolset only selects tools; their Allow/Ask/Block settings are the connectors'
  (`agent-platform-tools`). On a **governed** platform every agent-manager tool that is not a read
  asks the person when an agent calls it; on a trusted one (the default) they run, except the floors
  that ask in both modes (`set_organization_connector`, `add_organization_member`,
  `set_organization_model`, `set_organization_egress_policy`, `replace_organization_credential`).
  Check the `filter_tools` `approval` of the tool before you promise an outcome.
  **Only once agent-manager ships per-agent tool lists** (`create_agent`'s schema has `tools`;
  `update_agent_access` and `set_agent_approval` exist; `describe_tool` them first): the toolset
  becomes the agent's **tool list**, the same selectors each optionally `Allow`, `Ask` or `Block`,
  plus `toolApproval` for the entries without one; at most `tools.maxItems` entries, an unlisted tool invisible.
  - An agent's settings only tighten its connectors' (the strictest wins). `Allow` over a
    connector's `Ask` is an **exception** only a connector admin of that connector grants, through
    `set_agent_approval` (it asks the person whenever an agent calls it); a save drops the
    exceptions the saver may not grant, so say so before saving. This grant applies to the
    agent's tool calls. The connector's OAuth credentials are managed separately. `create_agent` and
    `update_agent_access` refuse such an `Allow` and any `toolApproval: Allow`.
  - Check whether `validate_agent` declares the `approval` argument. For a create, send
    the create arguments. For an edit, send `update: true` and the fields to change.
    If a separate approval write is needed, include its `settings` or `toolApproval` under
    `approval`. Proceed only with `valid: true` and, for that approval write, an explicit
    `approvalChecked: true` confirming that the proposed approval passed the caller's checks.
    An installation without approval preview cannot confirm it. Resolve any `errors`, including
    approval refusals in `refused`. Explain any checks skipped or limited in `notes`.
    The edit preview lists grants a save would drop in `dropped`. Show each entry, connector
    and reason before saving.
    Each write checks permissions again and can fail after an earlier write succeeds.
  - `set_agent_approval` takes `settings` (`{"<entry>": "Allow"|"Ask"|"Block"|""}` for entries
    already in `tools`) and `toolApproval`. `get_agent`/`list_agents` return the list as `toolSettings`
    (`tools` stays the kagent MCP bindings), plus `toolApproval`, `grants` (`grantedBy`) and
    `approvalSettings` (false: this installation refuses settings). `list_approval_grants` lists a
    namespace's grants; `filter_tools` with `agentTools` shows how a list resolves before you save.
  - `sessionsUpdated: false` or `warnings` on a save mean running sessions still carry a dropped
    exception until agent-manager tells muster again: say so. A governed platform's asks cannot be
    lifted per agent; to make an agent ask before every call, set `toolApproval: Ask`.
  - Agent chart 3.0 removes `muster.requireApproval`: agent-manager's migrate rewrites `true` to
    `default: Ask` (`toolApproval: Ask` on chart 4.x, which also renames `toolset` to `tools`) in the releases it owns and reports the others (GitOps, `valuesFrom`); check its
    report. An organization stays on chart 2.x (`Ready=False`, `ChartSourceHeld`) until every
    release there is on the new values and migrate ran again. The fix is replacing the key with
    `toolApproval: Ask` (`default: Ask` on chart 3.x), never deleting it; an agent on
    `preset:none` takes no approval setting, drop the key there. Never write the key.
- **An organization's connectors**: write connectors through connector-manager with
  `organization` and, for the organization's public namespace, `public: true`. They appear
  in Muster and are available through the agent's tool list (`agent-platform-tools`).
  Existing direct kagent `RemoteMCPServer` bindings use the separate `connectors` field. From agent-manager 3.3.0 (`connectors` in `x_agent-manager_create_agent`'s schema;
  without it the agent takes none), pass the names of the connectors that
  `x_agent-manager_list_organization_connectors` gives, with the agent's `organization` and
  `public`, as `connectors` to `create_agent`,
  `validate_agent` or `update_agent_access` (`update_agent` before agent-manager split its update
  tools): each name alone, once. On update the list replaces the
  agent's connectors, `[]` removes them, and an absent argument keeps them; `get_agent` and
  `list_agents` return them. The agent calls the connector itself with the connector's credential,
  so in a public namespace every person who runs the agent uses that credential; its host needs no
  `EgressPolicy`. A connector that does not point at Muster, or that sends a
  Secret or ConfigMap header, is admitted with a warning and recorded in the cluster's audit log;
  a later release refuses it, so tell the person that the backend belongs in Muster as a
  connector-manager connector. Choose only a usable one (`agent-platform-tools`). Refused: a
  name that does not exist, an agent on a coding Harness, in the platform namespace or on a
  workload cluster, and an agent's binding to Muster: the `RemoteMCPServer` that one HelmRelease
  renders with an agent of its name, which the list marks `musterBindingOf` from agent-manager
  3.3.4 (how to tell it without the field: `agent-platform-tools`). From agent-manager 3.3.4,
  the update tool and `validate_agent` refuse `connectors`, `[]` too, on an agent whose HelmRelease
  has `spec.valuesFrom` (the message names it): tell the person that this agent's connectors are
  set where its `valuesFrom` values are managed, not through the tool.
- **Toolchains and workspace**: `defaultToolchains` and `defaultWorkspace`, the smallest set the job
  needs, and only where the installation offers them (both are opt-in: `x_toolchain-manager_*`,
  `x_workspace-manager_*` in `filter_tools`); otherwise leave them out.
- **Skills**: always pinned (the tools pin at write time); pins and private repositories:
  `agent-platform-skill-authoring`. With shared private skills enabled, an unsupported private
  source is refused before a create or update writes anything. Check `get_info.sharedSkills`
  for the configured sources and credential health; do not create a hand-made Secret.
- **Egress**: none unless the job needs an origin; a named `EgressPolicy` where one fits, raw origins otherwise.
  Tenant admins write policies; a change to one reaches its agents from their next session.
- **Credentials**: an existing model key or egress credential is named in the lists —
  `x_agent-manager_list_model_configs` (each model with a key) and
  `x_agent-manager_list_egress_policies` (each destination with a credential) give its Secret as
  `credentialSecret` and `credentialKey`: names only, never a value. Pass them as `secret` and `key`
  to `x_agent-manager_replace_organization_credential`, or as `credentialSecret` and `credentialKey`
  to `x_agent-manager_set_organization_model` and `x_agent-manager_set_organization_egress_policy`,
  with the same `organization` and `public` as the list; never ask the person for them. Reuse a
  key only for the same kind: a model's key for models, an egress policy's for egress policies.
  A key named `tenant-credential-<name>`, without its kind, cannot be taken up by anything new:
  admission refuses it, so ask for a new key instead. A change of a model's provider, or of a Vertex model's project,
  needs a new `credentialSecret` that does not exist yet.
  A credential link belongs to the provider account's issuer and subject. The
  person can open a link prepared in an MCP client through the portal using
  that same provider account. Another connector can mean another subject;
  sign in through the original connector when the operation names another login.
  An uncertain save needs its existing consumer and receipt checked before a
  replacement operation is prepared.
- **System prompt**: role, voice and rules; knowledge goes into skills. Every agent with tools carries
  the meta-tool paragraph from `references/system-prompt.md`.
- **Icon**: `iconUrl` only where the installation serves avatars; omit it otherwise.
- **Confirm every choice you made for the person** — the technical name above all, and the display
  name, description and system prompt verbatim — and wait for a yes before writing. Write the plan in
  your reply text and end your turn there: owner (the organization, and whether public: every
  person may start a public agent and uses its static credentials), name, display name, description,
  harness, model, toolset, connectors, skills, egress and system prompt. The person's next message is
  the answer; never confirm the plan with `ask_user`. The person cannot see your reasoning, so never
  point at "the plan above" you have not written out; when the person says they see none, write it out instead of asking again. When a tool cannot
  express what the person confirmed, stop and say so; never run a different write instead.
  Delete only on an explicit request that names the agent, one at a time. A move between an
  organization's namespace and its public namespace is `x_agent-manager_move_agent` where
  `filter_tools` finds it (`agent-platform-organizations`).

## Status and troubleshooting

`x_agent-manager_get_agent_status` is the one call: a verdict — `ready`, `progressing`, `failed`,
`unknown` — with a one-line summary, from the Agent's conditions, the release's conditions and recent
Warning events. `progressing` for about a minute after a write is normal. The failure that hides is
`Ready=False` with reason `ActorTemplatePending` that does not clear: the golden boot is failing — a
skill fetch, a missing credential Secret — and gives up as `ActorTemplateFailed`. The Agent's
`status.conditions` (`Accepted`, `ResolvedRefs`, `Compatible`, `Ready`) and `x_agent-manager_get_agent`
are the evidence; the portal shows the same conditions. Name the one fix, do it, call the status
again, stop at `ready`.

When `releaseWithheld` is present, the verdict comes from the Agent alone and the summary states
that HelmRelease state was not read. Report that limitation: a ready Agent does not establish that
its owning release is healthy or that a requested release update has completed. Use the readable
conditions as evidence and leave unavailable release details unknown. Writes still require access
to the owning release.

## Reading and evaluating a session

Why an agent went in circles, guessed arguments or gave up is in its session; the fix is a change to
its prompt, skills or toolset. agent-manager reads sessions as the person:
`x_agent-manager_list_sessions` (the agent's `organization` and `public`, none for a Platform agent; your own
sessions, every person's with `allCreators` where you are authorized), then
`x_agent-manager_get_session` and `x_agent-manager_get_session_turn` — read their schemas first.
`x_agent-manager_rename_session` renames one of your sessions.

- **In your own context**: `get_session` in the default `summary` to find the turns that matter, then
  `get_session_turn` for one turn, or with `toolCall` for one call's arguments and full response.
- **The whole session, for an evaluation**: `get_session` with `detail: full` and a large `maxBytes`
  (the schema gives the range) answers every turn verbatim — far more than a context window holds.
  Write it to a file from a laptop with the `muster` CLI (not from inside an agent):
  `muster call x_agent-manager_get_session --json '{"sessionId": "…", "detail": "full", "maxBytes": …}' --output json > session.json`
  after `muster auth login`. `omittedTurns` in the answer means it is not whole.
- The answer is everything the agent saw, unredacted: customer data. Keep it out of chats, tickets
  and pull requests.
