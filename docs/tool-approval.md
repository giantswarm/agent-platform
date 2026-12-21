# Tool approval

Every tool behind muster, the platform's tool gateway, is **Allow** (runs), **Ask** (a person confirms the exact call first) or **Block** (hidden, refused). muster enforces it on every call, so it holds in the Dev Portal, Slack, Claude Code and an agent's sandbox alike. The chart values, floors and prerequisites are in the chart README ("Tool approval and the governance mode"); upgrade steps are in [UPGRADE.md](../UPGRADE.md).

## Who sets what

| Who | Sets | Where |
|---|---|---|
| Connector admin (in muster's namespace `muster.rbac.mcpServerEditor.subjects` and `tenants.platformTeam`, the team not after the change-over from muster 5.75.0-rc.1; in `public-agents` both, from that muster; in an organization namespace its `agent-platform:admin`) | A `rule` for tools without an entry (new ones included) and a setting per tool | Everywhere the connector's `MCPServer` `spec.approval`. Where connector-manager 0.3.0 or later is installed, also `x_connector-manager_set_connector_approval`, where connector-manager serves the connector: muster's namespace, an organization namespace and, after the change-over, `public-agents`. The Dev Portal's *Connectors* page sets it in muster's namespace only, until the portal moves to connector-manager ([giantswarm/giantswarm#39282](https://github.com/giantswarm/giantswarm/issues/39282)) |
| Agent builder | The agent's tool list, each entry optionally Allow, Ask or Block, plus a `default` | The agent chart's `tools` and `default` |
| Connector admin only | An exception: Allow for one agent on a tool its connector asks for | agent-manager's `set_agent_approval` |

The stricter of the connector's and the agent's setting holds. A person calling a tool directly gets the connector's setting only. A connector without settings runs every tool and shows as *not reviewed*.

## Trusted and governed

`governance.mode` (`governed`, the default, or `trusted`) adds asking for agent callers; it never asks a person using a tool directly. Governed is the default because agent chart 4.0 gives every agent the platform's tools (`preset:agent-platform`): an agent's platform writes ask. A release without muster (`components.muster.enabled: false`) renders no governance and refuses a set `governance.mode`; the installation whose muster its agents call governs them. Below the muster release that reads the governance configuration, `governed` fails the render: move `components.muster.versionRange`, or set `trusted`.

- **trusted**: an agent runs what the connector allows. It still asks before it adds or repoints a connector, changes approval settings, grants access or exceptions, authors workflows, or changes muster's configuration (the floors).
- **governed**: besides the floors, an agent asks before any tool of a governed server that is not on its `safe` list in `governedServers`, so a new or renamed tool asks until someone lists it.

Floors for your own servers go under `governance.roleFloors`; they add to the built-in ones and never narrow them.

With the Model Manager MCPServer enabled, the chart adds `add_serving_backend` to the `modelManager` role floor in both modes. Muster 5.78 and 5.79 supply the built-in floor for `add_backend`.

```yaml
governance:
  mode: governed
  roleFloors:
    exampleManager: [approve_change, merge_change]
governedServers:
  example-manager:
    role: exampleManager
    safe: [get_info, list_changes]
```

Whoever can change these values can switch the mode or shorten a safe list, and nobody else approves it: protect the values repository with required reviews.

## What fails closed

- Asking needs muster's OAuth server with Dex sign-in, Valkey and `muster.muster.oauth.mcpClient.publicUrl`; without them every call that would ask is refused (`approval.unavailable`), never run.
- An agent with nobody to open the approval link runs only what is Allow; the rest expires.
- `governed` fails the render below the release floors (`agent-platform.muster.governanceFloor` and the others in `values.yaml`); a safe list naming a floor, or a `role` declared nowhere, fails muster's start.
- The editor groups default to a ServiceAccount nobody can authenticate as, so until you name your admin groups only cluster admins change approval.
- muster refuses every connector's tools while the `MCPServer` CRD lacks `spec.approval`.
- A session with an agent is refused unless agent-manager can read the HelmRelease that renders it: its own, the default agent's, or one in a trusted release namespace (`agent-manager.muster.toolApproval.releaseNamespaces`). The chart trusts its own GitOps namespace (`gitops.namespace`, else the release namespace), so agents you deploy through it start sessions; whoever may write HelmReleases there decides those agents' settings. Add a namespace to the list only if its writers are trusted the same way.
- In an organization namespace agent-manager reads the release with its own ServiceAccount, so a member with `agent-platform:user` only and an A2A caller start sessions too. agent-platform-operator binds the ServiceAccount there to `agent-manager-helmrelease-reader` (`get` on HelmReleases, nothing else) while tool approval is on and the floor of `components.agent-manager.versionRange` is 4.1.6 or later; not with a remote target. Below that floor, or with a remote target, such a member's session is refused.

A selection of tools (the agent's [toolset](toolset-presets.md)) is separate from whether a selected tool runs, asks or is hidden.
