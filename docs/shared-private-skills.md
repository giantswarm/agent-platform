# Shared private skills: interim admission

`skillManager.sharedCredential.enabled` is off by default. Enabling it explicitly
shares the configured repositories with editors and users of consuming agents
in every Organization namespace. This is an interim installation-wide audience,
not per-Organization repository isolation. While enabled, changing
`skillManager.sources` changes the shared access policy.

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
Deleting an existing Agent or workload may clear its finalizers only when its
entire spec stays unchanged. Source removal or guard activation therefore does
not trap old objects in deletion; it still refuses changes to their spec.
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

Disabling the mode stops minting and removes the artifact exception. It does
not revoke tokens already issued: they expire at GitHub. The Secret and consumer
guards use `helm.sh/resource-policy: keep`, including their bindings, so a Helm
upgrade or removal cannot expose the remaining token history. These cluster-wide
guards stay in place; namespace cleanup can still delete a terminating
Organization's Secret. Re-enabling the same release updates the retained guards.

## Release and activation gate

**The first verified implementation is agent-manager 5.0.0-rc.50.**
[PR 664](https://github.com/giantswarm/agent-manager/pull/664) merged as
`893bc88619d206a5ef15c075f28903b242d36813`, the commit named by
[release v5.0.0-rc.50](https://github.com/giantswarm/agent-manager/releases/tag/v5.0.0-rc.50).
The published artifacts were checked on 2026-12-16:

- Chart `oci://gsoci.azurecr.io/charts/giantswarm/agent-manager:5.0.0-rc.50`,
  digest `sha256:beb666134daeef1a9e6fbea59ca039a8fd4b7d1646533b7ca3f735ac26918e13`:
  the schema accepts the derived values; the Deployment selects one replica,
  Recreate, the shared source set, the reserved Secret and the Helm release revision.
- Image `gsoci.azurecr.io/giantswarm/agent-manager:5.0.0-rc.50`,
  digest `sha256:2b15a4456468e9f325286d7ee0d92117b241b3cfee66b5532b1a1913ed356672`:
  its OCI revision and the binary's embedded Go build revision match the merge
  commit above (`vcs.modified=false`). That implementation includes
  scoped issuance, durable retirement and release-revision fencing.

`agent-platform.agentManager.sharedSkillsFloor` records this version. The check
compares release-candidate numbers too: 5.0.0-rc.49 and the v4 line are refused.
It also refuses ranges without a lower bound or with an older alternative.
The v4 backport in [PR 665](https://github.com/giantswarm/agent-manager/pull/665)
needs its own published artifact check before a v4 floor can be added.

This verifies compatibility with a candidate; it does not permit a major-version
upgrade or candidate rollout on gazelle. The stable rollout still needs the v4
backport and the later migration and lab proof slices.

The verification suite renders the published manager chart with the actual
derived values and checks the version boundary. The default render stays
unchanged. `make verify-shared-skills-credential` runs
against a disposable local API server with real kagent CRDs and tenant RBAC.
It is not a private GitHub fetch or an installation rollout.

Automatic existing-agent migration, the stable backport, live lab proof and
rollout remain separate delivery slices. Keep this mode off until those gates
are complete. No repository must be added by hand for each new Organization.
