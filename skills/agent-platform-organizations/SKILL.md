---
name: agent-platform-organizations
description: Use when someone asks who owns an agent, why they can or cannot see or start one, what an organization (tenant) or its public namespace is, how to share an agent with everyone or with a team, how to move an agent between an organization's namespace and its public namespace, how to find the agents that organizations share, how to join an organization, who manages model configs and egress policies, how an organization or its admins are created, changed or deleted, or why an agent-manager tool refuses an organization.
metadata:
  version: "1.9.0"
---

# Organizations: who owns an agent, who may use it

Kubernetes RBAC decides everything here; the portal and Slack only show the result. Read the live
answer, never guess: `x_agent-manager_list_agents` and `x_agent-manager_get_agent` name each
agent's `organization` (none for a Platform agent) and `public`, `x_agent-manager_list_organizations`
the organizations the person manages or belongs to.
Access set-up: https://docs.giantswarm.io/tutorials/agent-platform/access-control/.

## Owners

Every agent lives in one namespace, and that namespace is its owner (agent-manager and Kubernetes say
**tenant**; the portal says **Owner** and never "tenant"):

- **Platform**: the installation's platform namespace, where the platform's shared agents live:
  `public-agents` on an installation that made the change-over to it, else `kagent`. Its agents
  are available to everyone signed in; the portal shows "Owner: Platform", "Available to all
  organizations". The default agent (`default-agent`) is one. `x_agent-manager_get_info`
  `namespaces.default` names the platform namespace; never assume `kagent`.
- **An organization**: a team or customer with its own members, models, connectors and egress
  policies. It is a Giant Swarm `Organization` with the Agent Platform enabled
  (`spec.capabilities.agentPlatform.enabled`); agent-platform-operator creates its organization
  namespace, whose agents are for its members only, and, from agent-platform-operator 0.7, its
  public namespace `public-agents-<name>`, whose agents everyone signed in may see and start (below).
  The portal shows such an agent as "Owner: <organization>" with the **Public** badge
  (`agent-platform-portal`).

Organizations are an installation's opt-in. Without them every agent is the platform's. An
`Organization` without the Agent Platform is not listed; its `org-<name>` namespace holds its
workload clusters, not its agents.

## Naming an organization in the tools

Every agent-manager tool takes an organization by its name, as `x_agent-manager_list_organizations`
gives it; agent-manager finds the namespace. The namespace in an answer is a detail to show, never
an argument.

The list holds every organization the person can access. A person with cluster-wide rights reaches
all of them, with the same `permissions` everywhere. `member: true` marks the person's own
organizations: a RoleBinding in the organization namespace names the person or one of their
groups. When the person says "my organization" or "my team's", pick from those. Show the ones with
`member: false` only when asked, and say the person reaches them through wider rights, not as a
member. A missing `member` is not known: treat that organization as possibly theirs. A member added
in mode commit counts once the pull request is merged and Flux has applied it. `member` grants and
refuses nothing; what the person may do there is `permissions` (`updateOrganization`,
`listAgents`, `createAgents`; an agent-manager before the rename answers `manage` and `member`
inside `permissions` instead).

| You mean | Arguments |
|---|---|
| An organization's agents, members, models, connectors, egress policies, credentials | `organization: <name>` |
| Its public namespace: the agents, models, connectors, egress policies and credentials it shares | `organization: <name>` with `public: true` |
| The agents of every public namespace (`x_agent-manager_list_agents` only) | `public: true`, no `organization` |
| The Platform: the installation's own agents (the platform namespace) and models (cluster admins) | no `organization` |
| An organization's agent on one of its workload clusters | `organization: <name>` with `cluster` |
| The organization itself (`get_organization`, `create_organization`, `update_organization`, `delete_organization`) | `name: <name>`; `public` changes nothing |

`public` comes with agent-manager 4.2.0: pass it only where `describe_tool` shows it in the tool's
schema. It is refused with `namespace` or `cluster`, and by the member tools
(`list_organization_members`, `add_organization_member`, `remove_organization_member`): the public
namespace has no members of its own.

A tool that cannot use the organization refuses and writes nothing. Act on its state:

- **Not found** (`not_found`, "organization <name> not found"): no such organization, or the person
  has no role in it and called without `public: true`. Take a name from
  `x_agent-manager_list_organizations`, or from the public agents (below); with no fitting one, the
  person needs a role (below).
- **The Agent Platform is not enabled for it** (`conflict`): its `Organization` exists without the
  switch on. Tell the person; the platform team enables it.
- **Not ready yet** (`conflict`): agent-platform-operator has not reported the namespace the call
  goes to (the public one with `public: true`), as just after a create. Tell the person and call
  again shortly; `x_agent-manager_list_organizations` shows the namespaces once they are ready.

An `invalid_request` that names `namespace` asks for `organization` in its place; for
`public-agents-<name>` it names the organization and `public: true`: call again with those.

## Who sees and starts an agent

A role bound in the agent's namespace:

| Role | May |
|---|---|
| `agent-platform:user` | see the agents and start sessions with them |
| `agent-platform:editor` | the above, and create, change and delete agents |
| `agent-platform:admin` | the above, and manage connectors (muster `MCPServer`s and their tool approval; editors only see them), models, egress policies, credentials and members (users and editors) |

- **Platform namespace**: everyone signed in is a user (the installation can narrow it to a group);
  the platform's operators and the customer's platform team are editors.
- **The platform public namespace** (`public-agents`, on an installation with organizations): the
  platform's operators and the customer's platform team are editors there, and the connector admins
  (muster's mcpserver-editor subjects, the platform team among them) are its admins: they add and
  remove its members (user and editor only), and write its models, egress policies and
  `tenant-credential-*` credentials, which they cannot read back. From muster 5.75.0-rc.1 muster
  serves the connectors (MCPServers) of `public-agents` too, and the admins write them there;
  before that the connectors stay in muster's namespace. After the change-over the platform team
  writes connectors in `public-agents` only, no longer in muster's namespace. Before the
  installation's change-over nobody else has a role there: the editors prepare the agents the
  platform will share, and a person who asks for an agent there is told it is being prepared.
  With the change-over it becomes the platform namespace (everyone signed in is a user), and in
  `kagent`, which then runs only the platform's own components, no person has a role.
- **Organization**: its admins add users and editors (portal: **Organizations** → the organization →
  **Members**; `x_agent-manager_add_organization_member` and `x_agent-manager_remove_organization_member`
  with `role` `editor` or `user`, a `group` first). The admins themselves are the organization's
  `spec.admins`, which the platform team sets with `x_agent-manager_update_organization` (below);
  `x_agent-manager_list_organization_members` marks such an admin with `from`. A person in no
  organization sees who can add them on the **Organizations** page. The portal offers **Add member**
  only to a person who may create and update the organization namespace's RoleBindings, and
  **Remove** only to one who may update and delete them, as the two tools write them: in practice
  the organization's admins. An editor or a user sees the members listed and the line "Only the
  organization’s admins add and remove members." The organization's page offers **Delete
  organization** (and **Erase now** on Pending erase) only to a person who may `delete` that
  `Organization`, and the **Organizations** page offers **Create organization** only where the
  person may `create` one (agent-platform:organizations-admin).
- **An organization's public namespace** (`public-agents-<name>`): everyone signed in (the
  installation's `tenants.platform.users`) holds `agent-platform:platform-user` there, bound by the
  operator's `agent-platform:everyone`: they see its agents and MCP servers and start sessions, and
  write nothing. The operator binds nobody else there but the organization's admins, so only they
  write it; its editors and users are like everyone else.

Before anyone sets up a new agent, check where they may create one:
`x_agent-manager_list_organizations` answers `permissions.createAgents` per organization, asked as
the person. A person who may create one nowhere learns that first, with who can add them
(`agent-platform-agent-management`).

Each list holds only what the person may see, so two people get different lists. An agent someone
cannot find is a missing role, not a bug: name the owner, and who grants the role there.

## Making an agent available to everyone

Two owners reach every person signed in:

- **An organization's public namespace**: its admins create the agent with
  `x_agent-manager_create_agent`, `organization: <name>` and `public: true`, or in the portal's
  **New agent** form with **Owner** set to the organization and **Visibility** to **Public**
  (below).
- **The Platform**: the editor role in the platform namespace, usually the platform team. In the
  **New agent** form, set **Owner** to **Platform**.

Editing never moves an agent. An organization's admin moves its agent between the organization
namespace and the public namespace with `x_agent-manager_move_agent` (below); to or from the
Platform, or where `filter_tools` does not find that tool, create it again with the new owner and
delete the old one once the person confirms. To share with one team instead, create it in that
team's organization.

## The public namespace

- **Who reaches what**: every person may reach an organization's public namespace and its agents;
  only members reach its organization namespace. A person who runs a public agent acts with their
  own rights, as with every agent; but a static credential in the public namespace (a model key, a
  connector's or an egress policy's credential) is used by every person who runs its agents. Say so
  to an admin before they save one there.
- **Finding public agents**: `x_agent-manager_list_agents` with `public: true` and no
  `organization` answers the agents of every public namespace the person may list, each with its
  `organization`, and `publicNamespaces` names each public namespace that holds an agent or a muster
  MCP server. An empty public namespace is named nowhere, and `x_agent-manager_list_organizations`
  lists only the organizations the person manages or belongs to: a person finds an organization by
  what it shares, or by its name.
- **In the portal**: an organization's agents, public ones included, are on **Customize** →
  **Agents**, with the **Owner** filter; public ones carry the **Public** badge. The organization's
  page has no **Agents** tab. In the **New agent** form, **Owner** lists the person's organizations
  by display name, and **Visibility** below it offers **Organization** (preselected) or **Public**,
  as **New model** does. **Public** can be picked where the person may create agents in the
  organization's public namespace (today its admins); elsewhere it is off with the reason ("You may
  not create public agents for <organization>."). Where the public namespace has no model yet it is
  off with that reason and a link to add a public model first.
- **Its models**: `x_agent-manager_set_organization_model` with `public: true` sets the public
  namespace's own model and key; `x_agent-manager_list_model_configs` with `public: true` lists them.
  Public agents run on them. In the portal the organization's admins see them as **Public models**
  on the organization's **Models** tab, apart from the organization's, with **Add model** ("Add a
  public model") and **Replace key**; the key is entered on the credential form, as for every model.
  A public model's name opens its page, where it is edited, set as default or deleted.
- **Mode commit**: a public write goes under `public/` of the organization's content path (its
  directory in git), which the Kustomization `public-agents-<name>` applies; the content path's
  `kustomization.yaml` never lists `public`. A public write is refused (`conflict`) while the content
  path has no kustomization file: a person adds a `kustomization.yaml` there that lists its files and
  directories and not `public/`. The portal says this refusal in plain words, with the folder and the
  repository, on a **New agent** with **Public** visibility, the public model dialogs and the move
  dialog. Without the
  organizations commit mode, mode commit refuses a public write (`unsupported`).

## Moving an agent between the two namespaces

`x_agent-manager_move_agent` takes `organization`, `name` and `to`, all required: `to: public`
shares the agent with every person, `to: private` takes it back; it takes no `public`. As the
person, it writes the agent's release in the target with the same values but for the model (below),
then deletes the source, so only the organization's admins may move (they alone write both
namespaces). Call it with `dryRun: true` first, show the person what goes and what changes, and
move only on their yes:

- **The model** (`modelChange`): each namespace has its own models, often with other names. From
  agent-manager 4.2.0-rc.28, when the target has no model of the name in the agent's values, the
  move switches the agent to the target's default model (the one `create_agent` takes when given
  none); an older agent-manager refuses the move. `modelChange` names that switch: `from` the
  agent's model, `to` the target's default, and `reason`, which `notes` repeats. Tell the person
  both models before you ask for the yes. Without `modelChange` the model stays. An agent whose
  values name no model moves as it is.
- **Sessions**: kagent deletes the agent's Sessions in the source, the person's and every other
  person's. `sessions.yours` names the person's own; `sessions.others` counts the others, or, where
  kagent refuses the count (it does for an organization's admin), `sessions.othersUnavailable`
  states that they go too.
- **MCP servers**: the move takes none along and rewrites no tool list. On a move to `public`,
  `privateServers` and `warnings` name the tool list's servers outside the public namespaces and
  muster's own: a person who is no member gets none of their tools. An admin creates such a server
  in the public namespace, with its credential entered again.
- **What stays behind** (`notes`): the approval grants do not move (a connector admin grants an
  Allow over a connector's Ask again with `set_agent_approval`), nor does the agent's own skills
  credential Secret.

It refuses, writing nothing:

- a name the target holds (`conflict`);
- a target that lacks the agent's model and has no default model (none or several marked as the
  default; `invalid_request`): an admin first sets one model there as default on its page, or adds
  one where the target has none, or changes the agent's model;
- values that name what the target does not hold (egress policies, connectors, Harness), or, on a
  coding Harness, a target model of another protocol: change the agent, or add what is missing to
  the target, first.

In mode commit the move is one pull request that adds the target's file and removes the source's,
by the public path's rules above.

In the portal, in the actions menu (⋮) of the agent's page: **Make public…** on an organization
agent, **Limit to <organization>…** (its display name) on a public one. The dialog's title and
confirm use the same words. It says first who can use the agent afterwards (everyone on the
installation, or only the organization's members) and that its page moves to a new address, then
the dry run: the person's own sessions that end, by name and state, that every other person's end
too, the connectors outside the public namespaces, and the notes. The confirm moves it and opens
the agent's page at its new address; **Cancel** moves nothing; a refused dry run offers no
confirm. An agent applied from git moves by pull request. The menu offers the move to the people
who may write both namespaces, and not on an agent being removed, nor on one whose ownership
agent-manager cannot confirm (`managed: unconfirmed`) or has not answered.

## Who manages models and egress policies

The optional credential-api component provides person-bound browser submission on `credentials.<installation domain>`. Managers pass the Secret's name, its fields and the objects that use it, never a value; a manager opens one only in a namespace where it is bound to `credential-api:manager`, and where the key goes is decided by who may write those objects (organization admins). Its own OAuth session must match the operation's issuer and subject; another person or another identity cannot save, including an admin using someone else's link. On “Ask an admin”, the admin starts setup with their own sign-in. Check the installation, initiating actor, namespace, Secret and every consumer before entering a value. Never send credentials through a tool or chat. See [credential-api configuration](../../docs/credential-api.md). Model Manager opens credential forms for model creation and per-model key replacement where the tools are available.

- **Platform models**: cluster admins use the same model and credential tools without
  `organization`, or the installation's configuration in git. The
  credential operation declares `scope: platform`; it is not an organization.
  This also works with organizations disabled: organization and installation
  models share the one `agent-manager.credentials.uiURL` form.
- **An organization**: its admins, on **Customize** → **Models** (a model's page) and
  **Customize** → **Network policies** (Add network policy, Edit, Replace credential), or with
  `x_agent-manager_set_organization_model` and `x_agent-manager_set_organization_egress_policy`. A
  model key or credential goes into credential-api's page and is never shown back, nor passed
  through a tool or chat.
  When editing a policy with the tool, send the entire new origin list and set
  `expectedDestinations` to the original list from `list_egress_policies`. Keep the
  header, prefix, Secret and key of each unchanged origin. If the tool reports
  a conflict, read the policy again after Flux catches up and review the change
  against the new list before retrying.
  When the key already exists, Add model completes at once: a live save closes its dialog, a save
  by pull request keeps it open with the pull request. Replace key is offered on every model, one
  from Git too, to a person who may change credentials. The **Status** column, in **Models** and
  **Public models**, uses the words of **Customize** → **Models**: Configured, Not accepted,
  Incomplete (the key is missing: agents on the model do not run until the key is entered with
  **Replace key** on its row) or Pending. Each model's name opens its page, where it
  is edited, set as default or deleted; a model from Git only where saves open a pull request
  (below), and a model of another manager not there. On the credential form, Check again refreshes
  the request and clears entered values; Save and Cancel wait until the refresh finishes.
  Opening another request starts a separate form with no earlier values or result.
  A saved or cancelled request keeps its result without an extra confirmation read.
  Direct credential saves and their recovery tolerate controller status updates.
  Configuration, credential binding or consumer identity changes still require a new preparation. A failed
  save can have written credentials already; refresh its confirmation and follow
  the same operation's recovery instead of starting another request. The form shows **Finish the
  save** only when an earlier save did not end; it needs no value.
- **How the portal saves an organization's content** (models and their deletes, keys and
  credentials, members): the organization decides; the portal offers no choice. An organization
  from Git, where `x_agent-manager_get_info` `capabilities.commit` is true: each save opens a pull
  request as the person, the page shows **Pull request #N opened** with its link, and the change
  applies only after the merge; tell the person so, never that it is live. Edit model says so
  before the save, and after one keeps its button disabled beside a line naming the pull request.
  Every other organization: a live write. To save the other way, open a pull request by hand, use
  `kubectl`, or call the agent-manager tool with its `mode` argument. The tools write live by
  default (`mode: apply`), which puts new content of an organization from Git outside Git: for
  such an organization (`x_agent-manager_list_organizations` marks it `gitops`, or gives it an
  `orphaned` condition) pass `mode: commit`, as the portal does.
- **Whether Git applies an object** (agent-manager 4.3.0-rc.1 and later; before, the labels alone):
  `gitops` of an organization, and `fromGit` of a credential's consumer in the credential form's
  references, are set only where the Flux Kustomization that the object's labels name lists it in
  its inventory; forged labels set neither. Where the labels cannot be confirmed (the Kustomization
  is gone, has no inventory yet, nobody may read it, or the read failed), `gitOpsUnconfirmed` says
  why, and `gitops` / `fromGit` is absent. Tell the person that it is not certain whether Git
  applies it, so the write mode is not certain either. For the organization's content, pass
  `mode: commit` as for `gitops`. The portal's credential form chooses mode commit by itself where
  the organizations commit mode is on; its other saves may be live until it reads
  `gitOpsUnconfirmed` (giantswarm/backstage#3724). A live change of the object itself is refused; `mode: commit` opens
  the pull request or names the cause: use mode commit or apply as the answer says, or call again
  once Flux applied the Kustomization.
- **An organization model's settings**, in the portal (**Token limit**, **Prompt caching** and
  **Cache time** on Add a model with an organization as owner, Add model and Edit model; the
  Models tab shows them) or through `x_agent-manager_set_organization_model`: its
  display name (`displayName`, every provider; `""` removes it), its token limit (`maxTokens`:
  Anthropic, AnthropicVertexAI, AzureOpenAI, Mistral, OpenAI; `0` returns to the provider's default)
  and prompt caching (`promptCaching`, `cacheTTL` `5m` or `1h`: Anthropic, Bedrock). A new Anthropic
  model, or one changed to Anthropic, has prompt caching on (`cacheTTL: 5m`) unless `promptCaching`
  is `false`. An update that omits a setting keeps it; a change of provider carries only `maxTokens`,
  where the new provider has it. The API server refuses a setting that the provider does not have.
  `x_agent-manager_list_model_configs` shows the settings of each model; to compare an
  organization's model with the platform's, list with `organization` and without it (one call
  each).
- **Vertex models**: use native `AnthropicVertexAI` or `GeminiVertexAI` with
  nonsecret `projectID` and `location`. Upload the service-account JSON only in
  the linked credential form when it requests `google-service-account-json`.
  Google calls are direct; LLM gateway metering, rate limits and spend reporting
  are unavailable. Admission refuses one without `apiKeySecret`, so the runtime
  never falls back to the node's Google identity. Never read, paste or
  send a person's credential file through an MCP tool.
- **Organizations themselves**: created, changed and deleted by holders of
  `agent-platform:organizations-admin`, bound cluster-wide (platform staff, or a customer's
  platform team).
  - `x_agent-manager_create_organization` takes the `name` and the admins: `adminGroups` (prefer a
    group) and `adminUsers`, both optional. The `name` is lowercase letters, digits and hyphens, at
    most 49 characters, no dot (room for its public namespace `public-agents-<name>`); the
    platform refuses a longer one. It writes the `Organization` and answers at once:
    agent-platform-operator then creates both namespaces and binds the admins. Until
    `x_agent-manager_list_organizations` shows the namespace, the organization is not ready yet.
    It and `x_agent-manager_get_organization` answer `publicNamespace` beside `namespace`.
  - `x_agent-manager_update_organization` changes the admins: `adminGroups` replaces the admin
    groups and `adminUsers` the admin users (`[]` removes them); an omitted one stays.
  - `x_agent-manager_delete_organization` erases it, both namespaces. Without `confirm` it answers
    what the erase deletes, the public namespace under `erases.public` with its agents and their
    sessions, which people who are not members started too: show it to the person, who types the
    organization's name, then call again with that name as `confirm`. An organization from Git
    takes two steps: `mode: commit` without `confirm` opens the pull request that removes it; once
    merged, the organization shows `Orphaned=True` reason `DeleteMerged` (Pending erase), and
    `mode: commit` with `confirm: <name>`, typed by the person, erases it.

An agent uses the model configs, egress policies and (from agent-manager 3.3.0) connectors of its
own namespace: a public agent those of the public namespace. Choosing them for an agent:
`agent-platform-agent-management`.
