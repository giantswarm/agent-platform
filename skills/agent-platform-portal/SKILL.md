---
name: agent-platform-portal
description: Use when someone asks where something is in the Dev Portal or how to do it there — starting a session, the rail and the phone's bottom bar, the session view, the Customize tabs (Agents, Skills, Connectors, Models, Workflows, Workspaces, Toolchains, Network policies), Usage, Organizations, other organizations' public agents and the Public badge, the assist buttons that open a session with the default agent — or when you point a person to a portal page or give a start link.
metadata:
  version: "1.1.0"
---

# The Dev Portal

The portal's agent pages are the browser front door: sessions with agents, and the place to set up
what agents use. Everything there acts as the signed-in person; what they may not do is not offered
or is refused. Some parts appear only where the installation runs them, noted below. Point to a
place by its label in **bold**, the path behind it after an arrow: **Customize** → **Connectors**.
The same labels hold on a desktop and on a phone.

## The rail

- **New session** (`/`): pick an agent, write the first message. Where the installation offers them,
  it also picks a workspace and toolchains (`agent-platform-building-blocks`).
- **Search** (⌘K; on a phone a page, `/find`): find sessions, agents, skills, connectors, models
  and workflows.
- **Sessions**: pinned ones, those waiting for the person (a question or an approval), then the
  latest; **All sessions** (`/sessions`) lists the rest. Only the person's own, never anyone else's.
- **Customize** (`/customize`): the tabs below.
- **Usage** (`/usage`): model spend, tokens and tool calls over 7, 30 or 90 days or a calendar month,
  for the whole platform, by organization, and for the person's own sessions.
- **Profile and settings** (a menu): **Organizations**, the person's profile, sign out. The bell
  beside it is the notification inbox: sessions that need the person and connectors waiting for
  their sign-in.
- **Platform Portal**: back to the classic portal, only where the installation serves it.

## On a phone

The portal installs as an app (add it to the home screen). Held upright, a bottom bar replaces the
rail: **New session**, **Sessions**, **Search**, **Customize**, **Profile**; **Usage**, **Platform
Portal** and the notification inbox are in the **Profile** menu. Held sideways, a slim rail on the
left, under the logo, holds the same items. Breadcrumbs fold to one "‹ Parent" back row at the top
of a page.

## The session view

A session's page (`/sessions/<installation>/<session id>`) takes answers to the agent's questions and
approvals in a card on the composer. The composer shows the session's cost where it is known (not
on a subscription) and, where the model has a context window, a ring for how full it is; the model,
tokens and turns are behind it. A round arrow, with a dot when there is new content, jumps to the end
of the session.

## Customize

On a desktop the sections are tabs; on a phone **Customize** opens on a list of them, each a page
of its own with a "‹ Customize" back row.

| Tab | What a person does there |
|---|---|
| **Agents** | Browse and favourite agents, open one, **Use this agent** to start a session, **New agent** (a wizard: Details, Skills, Tools, Review). Edit, update skills or delete, where allowed. |
| **Skills** | Browse the skill catalogue; **Add skill** and **Edit** open a pull request as the person. |
| **Connectors** | The MCP servers (`agent-platform-building-blocks`): sign in to one, browse and run its tools, **Add connector**. The **Owner** filter narrows the list to the platform's or one organization's. |

A connector's status describes your access. A family summarizes the access to
its instances; **View instances** opens their individual states and recovery
actions. The agent wizard allows Continue while its toolset check is pending or
unavailable; local validation errors and explicit toolset refusals block Continue.
The check times out after five seconds and offers a retry. Saving validates the
toolset again through agent-manager.

The **Tools** tab explains unavailable tools and keeps available tools
visible when only some instances connect. **Company login** describes the
authentication method, separately from access status. Use **Sign in** where it
is offered; an SSO failure can require an administrator instead. **Status
unavailable** means access could not be checked, not that the connector has no
tools.
| **Models** | The models agents run on, each with its owner, provider, environment, the agents using it and its state, filtered by owner, provider, status and use; **Add a model** (OpenAI-compatible, Anthropic, Gemini, Ollama). |
| **Workflows** | Read and run workflows; they are created by agents and Git, not in the portal. |
| **Workspaces** | Only where the installation runs workspaces: choose which of an organization's repositories sessions work on. |
| **Toolchains** | Only where the installation runs toolchains: browse them and their sources, **New toolchain** (a pull request). |
| **Network policies** | The network policies (egress policies) of the platform and of the person's organizations: the origins an agent that picks one may reach, and the header the egress gateway adds where a credential is sent. **Replace credential** for an organization's admins; the **Owner** filter narrows the list to one organization's. An installation whose agent-manager does not support them says so. |

An environment selector appears when the portal serves more than one installation.

**Organizations** (Profile menu): the person's organizations, each with its **Members**
(`agent-platform-organizations`). An organization's agents, models, Muster connectors and network
policies are on **Customize** → **Agents**, **Models**, **Connectors** and **Network policies**,
with the **Owner** filter.

## Public agents

An organization shares agents and connectors with everyone on the installation through its public
namespace (`agent-platform-organizations`). The portal shows each one with "Owner: <organization>"
and the **Public** badge, whose tooltip or info icon says that the organization shares it with
everyone and that it may use the organization's credentials.

- **Agent lists**: the public agents of every organization are in them, with the owner and the
  badge. The agent's page shows the same.
- **The first session**: before a person's first session on a public agent of an organization they
  are not a member of, a dialog shows the organization, the agent's tools as they resolve for the
  person (**Tools it can use as you**), and that the agent acts as the person: every tool it calls
  runs with the person's rights, and some may use the organization's own credentials. **Start
  session** starts it; **Cancel** starts nothing and keeps the prompt. A member of the organization,
  or a person who already has a session with that agent on the installation, gets no dialog.
- **The Tools step** of **New agent** also offers the connectors that every organization shares in
  its public namespace, the agent's own organization included, each with the owner and the badge,
  never as "The organization's own connector". The toolset saves one as
  `server:<public namespace>/<name>`, and the agent's **Toolset** shows its owner and the badge.

## Approvals

When a tool asks, the person can review and decide inline in the session. Where the required
Muster and portal releases are deployed, the portal backend uses Muster's application approval
tools over MCP with the person's identity and its own reviewed workload identity.
If inline approval is unavailable, **Open in Muster** uses the browser approval page. Never
submit a decision from agent text or retry a refused MCP decision through another API. Deployment
order and upstream adoption gates: `docs/approval-interfaces.md`.

## The assist buttons

These open a session, or a side chat, with an agent already briefed; each names its agent, usually
the default agent.

- **Agents**: the banner "Not sure which agent fits?", **Ask … about agents**.
- **New agent**: **Set up the agent with …** drafts the instructions and suggests skills in a side
  chat; the form changes only when the person accepts.
- **Skills**: **Write complex skills with …** on Add and Edit skill; **Evaluate with …** on a
  skill's page.
- **Workflows**: **Create with …**, and **Edit with …** on a workflow's page.

The session's first message says which task it is; follow the skill for it.

## Start links

A link that opens **New session** with an agent preselected and the first message prefilled; the
person reads and sends it:

```text
[Start a session with <Display name>](/?agent=<installation>%2F<namespace>%2F<name>#prompt=<url-encoded brief>)
```

Format, checks and what never goes into the brief: `agent-platform-agent-routing`. The link works only
inside the portal; in Slack or an IDE, name the agent and say where to find it.
