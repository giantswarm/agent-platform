# Shared private skills: interim admission

`skillManager.sharedCredential.enabled` is off by default. Enabling it explicitly
shares the configured repositories with editors and users of consuming agents
in every Organization namespace. This is an interim installation-wide audience,
not per-Organization repository isolation. Source discovery grants no access.

The meta chart derives the manager's repository set and connectivity admission
URLs from `skillManager.sources`. It accepts canonical HTTPS GitHub repository
URLs, at most 500 distinct repositories in one account. The reserved Secret is
`agent-platform-shared-skills-token`. Its `token` key keeps the existing git
Basic-auth contract; its protected `history.json` is only for the issuer.

| Consumer or operation | Rule |
|---|---|
| Agent and AgentTemplate skills/plugins | Same-namespace git references to exact configured repositories, key `token` only; `.git`, trailing slash and ASCII case variants allowed |
| URL user info, query, fragment, port, encoded path or another host/repository | Refused |
| RemoteMCPServer and muster MCPServer headers/OAuth client credentials | Refused, including namespace-qualified names |
| EgressPolicy, ModelConfig, ModelProviderConfig | Refused |
| Pod/workload environment, volumes, projected or CSI references, image pull credentials | Refused, including init and ephemeral containers |
| Secret create/update/delete | Only the manager; namespace-controller deletion when the namespace itself is terminating |
| Tenant Secret read/list/watch/patch | No RBAC grant; deletion cannot expose or erase retirement history |
| Old installation-wide credential names | Still refused by the existing Organization credential rules |

Chart-generated objects pass through the same admission as direct writes.
The gateway keeps its existing Secret-read path. Artifact credentials remain
scoped to preparation by the existing kagent/egress mechanism. Admission fixes
URL authority at the source; the live lab proof must also verify renewal,
redirect behavior and absence of credential injection in ordinary Sessions.

The manager uses one issuer replica with a Recreate rollout and a persisted
Helm release revision. Manager requests pause during upgrades until the new pod
is ready. It retains all published, unexpired tokens in protected
history. Renewal and additions keep overlap tokens valid. Removal, including a
mixed addition/removal, records retirement before network calls and retries
failures after restart. `get_info.sharedSkills.error` reports an incomplete
withdrawal. Prepared files and existing Sessions are not recalled.

## Release and activation gate

**No verified implementation release is recorded yet.** The helper
`agent-platform.agentManager.sharedSkillsFloor` is intentionally empty, so an
attempt to enable the mode fails at render time. Version 4.9.0 does not contain
this implementation. After agent-manager PR 664 merges, verify the published
artifact contains scoped issuance, durable retirement and revision fencing,
and set the helper to that actual release. The v4 backport has its own release
gate. Do not select a proposed or guessed version.

The verification suite exercises future floor comparisons with a synthetic
version in a temporary chart; that fixture cannot enable this chart. The
default render stays unchanged. `make verify-shared-skills-credential` runs
against a disposable local API server with real kagent CRDs and tenant RBAC.
It is not a private GitHub fetch or an installation rollout.

Automatic existing-agent migration, the stable backport, live lab proof and
rollout remain separate delivery slices. Keep this mode off until those gates
are complete. No repository must be added by hand for each new Organization.
