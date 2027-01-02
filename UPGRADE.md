# Upgrading agent-platform

Operator action required between releases. CHANGELOG.md captures the diff; UPGRADE.md captures what an operator has to *do*.

## \<current\> → \<next\> (kagent 2.0 and Substrate 2.0)

kagent moves to its 2.0 line (kagent v1.0.x, upstream's GA line) and Agent Substrate to its 2.0 line (kagent-dev/substrate v1.0.1). Substrate is now four charts: the two new components `substrate-podcert` (the pod certificate signer) and `substrate-atelet` (the node agent) follow `components.kagent` like the other Substrate entries.

| Component | Before | After |
|---|---|---|
| kagent | `>=1.34.0 <1.35.0` | `>=2.0.0 <2.1.0` |
| kagent-crds | `>=1.34.0 <1.35.0` | `>=2.0.0 <2.1.0` |
| substrate | `>=1.18.0 <1.19.0` | `>=2.0.0 <2.1.0` |
| substrate-crds | `>=1.18.0 <1.19.0` | `>=2.0.0 <2.1.0` |
| substrate-podcert | none | `>=2.0.0 <2.1.0` |
| substrate-atelet | none | `>=2.0.0 <2.1.0` |
| agent-manager | `>=4.12.0 <5.0.0` | `>=5.0.0-rc.94 <6.0.0-0` |
| muster | `>=5.80.1 <6.0.0` | `>=5.81.0-rc.2 <6.0.0-0` |
| klaus-gateway | `>=4.23.0 <5.0.0` | `>=5.0.0-rc.1 <6.0.0-0` |
| agent-platform-operator | `>=0.8.0 <0.10.0` | `>=0.10.0-rc.1 <0.11.0-0` |
| workspace-manager | `>=0.20.0 <0.21.0` | `>=0.21.0-rc.2 <0.22.0-0` |
| backstage | `>=2.68.0 <4.0.0` | `>=3.73.0-rc.1 <4.0.0-0` |
| model-manager | `>=2.0.0 <2.2.0` | `>=2.2.0-rc.40 <3.0.0-0` |
| agent chart (`agent-manager.agentChart.semver`, `components.default-agent.versionRange`) | `>=2.6.0 <3.0.0` | `>=4.0.0 <5.0.0` |

kagent 2.0 serves only `kagent.api.v1`, so every component that calls kagent moves to the line that speaks it in the same release (agent-manager, klaus-gateway, agent-platform-operator, workspace-manager, the Dev Portal), and muster to the line that admits agent-manager's session bindings without a provider list. An own `versionRange` of one of them below its new floor leaves it calling an API kagent no longer serves. model-manager moves with the Dev Portal: from 2.2 it knows kagent 2.0's ChatGPT models, and its `list_models` and `delete_model` act on the models agents use, which a portal older than 3.x reads as the downloaded ones.

The move is one way. The kagent chart's migration job converts the 1.x database in place (migration `giantswarm/000003`), and there is no way back to 1.x without restoring the database from a backup taken before the upgrade. The kagent-crds chart's conversion rewrites every `api.kagent.dev` object to the 2.0 shape and keeps the 1.x objects in Secrets.

### Before the upgrade

- **Have waiting approvals answered on the `claude` and `codex` Harnesses.** Their 1.x runtime keeps a waiting approval in process memory, which the conversion does not carry over. Approving it on 2.0 fails the task without running the tool; the Session keeps its history, and asking again in it works. Agents on the `kagent` Harness keep a waiting approval. List what waits, in the kagent database:
  ```sql
  select s.id as session, t.state, t.status_timestamp
  from kagent.session_task t join kagent.session s on s.history_id = t.history_id
  where t.state in ('TASK_STATE_INPUT_REQUIRED', 'TASK_STATE_AUTH_REQUIRED') order by 3;
  ```
- **Have the tools ready.** `kubectl ate` built from the Substrate release that still runs (`go install ./cmd/kubectl-ate` in giantswarm/substrate at the running 1.18 tag), the [`kubectl cnpg`](https://cloudnative-pg.io/documentation/current/kubectl-plugin/) plugin, the `flux` CLI, `jq`, and Helm with the [helm-mapkubeapis](https://github.com/helm/helm-mapkubeapis) plugin. Without `kubectl cnpg`, run step 3 with `psql` in the Cluster's primary pod and create the `Backup` object by hand.
- **Take the agent-platform 4.x release that admits Substrate's conversion Job first** (giantswarm/agent-platform#1711, agent-platform 4.209.1 or later). Step 5 and step 8 run `ate-convert crds prepare` and `crds restore` as the ServiceAccount `ate-system:ate-convert`, which deletes and re-creates every WorkerPool. On an older 4.x release the WorkerPool policies of the organization namespaces and of `public-agents` (`agent-platform-organization-workers`, `agent-platform-public-agents-workers`, `agent-platform-organization-copies`) refuse it, also for a cluster-admin. The connectivity release stays on that 4.x release until step 8 restores the WorkerPools.
- **Be on kagent 1.34 first.** Take the release before this one (kagent `>=1.34.0 <1.35.0`) and let every installation reconcile it, so the 1.x controller has written everything the conversion reads. The migration job refuses a database last migrated by a 1.x release older than v1.23.0 before it changes anything, with an error that says to upgrade to kagent 1.34 first.
- **The kagent database is backed up for you when `postgres.backup` is on.** While the kagent controller still runs a 1.x chart, a `pre-upgrade` hook of the connectivity release, `<release>-kagent-upgrade-backup`, creates an on-demand CNPG `Backup` of the Cluster with `postgres.backup.method` and waits until its `status.phase` is `completed`. A failed backup, or one that takes longer than `postgres.backup.kagentUpgradeGate.timeoutSeconds` (3600 by default), fails the connectivity upgrade, and the kagent release, which depends on it, does not move. The meta chart raises the connectivity release's timeout to cover the wait. Read the hook with `kubectl -n <release namespace> logs job/<release>-kagent-upgrade-backup`, and the backup with `kubectl -n <postgres.namespace> get backups -l agent-platform.giantswarm.io/purpose=kagent-upgrade-backup`.
- **Back up the kagent database yourself when the hook is off** (`postgres.backup` off, or `postgres.backup.kagentUpgradeGate.enabled: false`). With `postgres.backup` on, create an on-demand CNPG `Backup` of the Cluster (`kubectl cnpg backup <postgres.clusterName> -n <postgres.namespace>`) and wait until its `status.phase` is `completed`. Without it, dump the `kagent` database (`pg_dump`) to a place outside the cluster.
- **Back up the Substrate database the same way.** The Substrate 2.0 control plane migrates its schema on start.
- **Copy the snapshot bucket, and take a VolumeSnapshot of every workspace volume.** Step 4 converts each snapshot in place. It keeps the old manifest as `manifest.fork.json`, but if a conversion damages a snapshot, the copy is the only way back. Take both after step 2, when nothing writes any more, and keep them until the rollback window closes. Without VolumeSnapshots in the cluster, back the workspace volumes up with your storage's own tool.
- **Save the agents' releases.** `kubectl get helmreleases,ocirepositories -A -o yaml`, and each ConfigMap and Secret an agent release names in `spec.valuesFrom`: a rollback restores them.
- **A bundled Substrate PostgreSQL is not supported any more.** The Substrate 2.0 chart deploys no PostgreSQL. Run Substrate on the platform's CNPG Cluster (`postgres.enabled`), or name an external database in `substrate.postgres.readWriteConnectionStringSecretRef` and `ownerConnectionStringSecretRef`. `substrate.postgres.enabled: true`, `readWriteConnectionString` and `connectionStringSecretRef` fail the render.
- **Move the bundled Substrate PostgreSQL's data before the upgrade**, if your 1.x release runs it (`postgres.enabled` off and no `substrate.postgres.connectionStringSecretRef`; its pod is `app: postgres` in Substrate's namespace). Without the move every Session's actor, snapshot reference and golden is gone and no suspended Session resumes. On the 1.x release: scale `ate-api-server` to 0, dump the `atepg` database (`pg_dump -Fc --no-owner`), restore it into the database 2.0 will use (`pg_restore --no-owner --role=<ownerRole>`), then upgrade with `substrate.postgres.readWriteConnectionStringSecretRef` and `ownerConnectionStringSecretRef` naming that database. The restored database then goes through the same conversion as any other (the `ate-convert` step of the Substrate runbook below). The fleet runs the CNPG Cluster everywhere kagent runs, so this is for installations outside it.
- **List the Harnesses this chart does not render that run a 1.x kagent image.** A Harness written by hand or by another tool that pins a `giantswarm/kagent/*` image of the 1.x line crashes on 2.0 (the 1.x runtimes need `KAGENT_API_URL`, which 2.0 does not set). The chart's Harnesses and the operator's copies move with the upgrade. List the others:
  ```sh
  kubectl get harnesses.api.kagent.dev -A -o json | jq -r '.items[]
    | select(.metadata.labels["app.kubernetes.io/managed-by"] != "Helm")
    | select(.metadata.labels["agent-platform.giantswarm.io/organization-object"] == null)
    | select([.. | strings | select(test("giantswarm/kagent/"))] | length > 0)
    | "\(.metadata.namespace)/\(.metadata.name)"'
  ```
  Delete the ones you no longer need. Move the others after step 2, once the 1.x controller is stopped: before that it would start a 2.0 image it cannot run. The digests of the 2.0 images are in `files/builtin-harness-images.json` of the kagent 2.0 chart. A `runtime: byo` entry of `kagent.harnesses` (omp) pins an image of its own, which the upgrade does not move: set the digest of its 2.0 image (giantswarm/giantswarm#39850) in the values that move the chart, or remove the entry.
- **Plan for downtime of the agents.** The Substrate move stops every actor (below), so no Session runs a turn during the upgrade.

### What changes in the values

- **A Session's workspace directory lives until kagent deletes the Session**, so `kagent.config.sessions.idleTtl` is its one limit. `workspace-manager.sessions.cleanupAfter` is gone and fails the render: remove it. `workspace-manager.sessions.unknownTtl` is the window of a directory whose Session kagent does not know.
- **Where workspace-manager keeps people's GitHub grants** (`workspace-manager.github.oauth.client.id`), register `<issuer>/connect/<providerName>/callback` on the GitHub App before the upgrade. The path was `/connect/github-<client ID>/callback`, and people authorize the App once more.
- **kagent's controller settings moved to `kagent.config`**, the 2.0 chart's controller configuration file. Durations are seconds: `kagent.controller.sessionIdleTTL: 336h` is now `kagent.config.sessions.idleTtl: 1209600s`, and an own `sessionIdleTTL` fails the render. `kagent.controller.sessionToolImageEgressOrigins` and `sessionToolImageRepositories` are now `kagent.config.sessions.toolImageEgressOrigins` and `toolImageRepositories`, and the old names fail the render. `kagent.controller.substrate`, `kagent.controller.agentImage`, `kagent.controller.metrics.bindAddress` and `secureServing`, and `kagent.database.postgres.vectorEnabled` and `vectorSchema` moved to `kagent.config.substrate`, `kagent.config.metrics` and `kagent.config.database`. An own `kagent.controller.session.admission.jwt` moves to `kagent.config.sessions.admission.jwt` with the keys `jwksUrl` and `allowHttp`.
- **The kagent-extensions settings are a file.** The controller reads `/etc/kagent-extensions/extensions.yaml` from the ConfigMap `kagent-controller-extensions`, which the connectivity release renders in the kagent namespace, and restarts when it changes (`checksum/kagent-extensions`). The `KAGENT_EXTENSIONS_*` variables are not read any more: move an own `kagent.controller.env` entry of that name to the matching key of `kagent.controller.extensionsConfig` (lowerCamelCase, as in the [kagent-extensions README](https://github.com/giantswarm/kagent-extensions#configuration)), where it wins over the derived value, and delete the entry. An own `KAGENT_EXTENSIONS_OIDC_ISSUERS` becomes `extensionsConfig.oidcIssuers`, a list rather than a JSON string.
- **A crashed agent runtime recovers on the next message** (`kagent.config.sessions.automaticRecovery: true`).
- **Processes an agent starts end with the turn, in every Session.** kagent 2.0 suspends the sandbox after each turn and keeps its files only. A development server or a watcher started in one turn is gone in the next: the agent starts it again.
- **The claude Harness and the agent's shell run as the same user** (65532). On 1.x the Harness ran as root. The shell can now read the Harness process's environment, so put no secret into a Harness's `env`: credentials belong in an EgressPolicy, which keeps them out of the sandbox.
- **kagent's database logins come from Secrets.** With the CNPG Cluster the chart derives both `kagent.database.postgres.readWriteConnectionStringSecretRef` and `ownerConnectionStringSecretRef` (the Secret `<postgres.clusterName>-kagent-v2-app`, key `uri`) and both roles. An own database names them; `urlFile` and `connectionStringSecretRef` are not read any more. An installation whose `urlFile` names another database, for example `kagent-v3`, names that Secret in both (`<postgres.clusterName>-kagent-v3-app`, key `uri`). The render fails while `urlFile` is set and one of them is missing.
- **The kagent UI is gone.** `kagent.ui.enabled` is `false`, and `kagent.uiRoute.enabled` or `kagent.oauth2-proxy.enabled` with it fails the render. Remove the UI's DNS record and its Dex client.
- **Harnesses.** `kagent.harness` still configures the platform Harness `kagent`, and the meta chart writes it to the 2.0 chart's `harnesses` map. The first `claude` and the first `codex` entry of `kagent.harnesses` become the chart's built-in Harnesses under the entry's name; further entries become `harnesses.additional`. A `runtime: byo` entry (omp) is rendered by the connectivity release, with its `image` by digest, `command` and `displayName`.
- **Agents of the agent chart.** kagent 2.0 refuses the Agent agent chart 2.x and 3.x render (the template under `spec.template`, `spec.egress`). Agent chart 4.x renders the Agent of kagent 2: the template under `spec.template.inline`, and `agent.egress` as the EgressPolicy `<agent>-egress`, which the kagent CR conversion already created for a converted Agent and the release adopts. 4.x has one tool list, `tools` (`toolset` is removed), its approval setting is `toolApproval` (`default` before), and `context` and `muster.requireApproval` are gone. The platform moves to 4.x in this release: `agent-manager.agentChart.semver` and `components.default-agent.versionRange` are `>=4.0.0 <5.0.0`, and another major fails the render. agent-manager's migrate run moves every agent it manages from 2.x (or 3.x) to 4.x once kagent 2 serves its Agent: `toolset` becomes `tools`, `default` becomes `toolApproval`, `muster.requireApproval: true` becomes `toolApproval: Ask` where the muster binding renders, and `context` and the `kagent` block (`kagent.version` of agent chart 2.8) are dropped, as the 4.x schema refuses them. Charts 2.x do not know `tools`, so change the values together with the chart. A release of your own (GitOps) gets that diff in the run's report; apply it after the upgrade, not before, since kagent 1 refuses the 4.x Agent. List the agent chart releases not on 4.x:
  ```sh
  kubectl get helmreleases -A -o json | jq -r '.items[]
    | select(.status.history[0].chartName == "agent")
    | select((.status.history[0].chartVersion | split(".")[0]) != "4")
    | "\(.metadata.namespace)/\(.metadata.name) \(.status.history[0].chartVersion)"'
  ```
  An `Agent` applied as a raw manifest (not through the agent chart) is rewritten by hand: its template moves under `spec.template.inline`, and its `spec.egress` origins into an EgressPolicy named in `spec.egressPolicyRefs`. `agent-manager migrate` does not touch it.
- **An agent without a tool list gets `preset:default`.** Agent charts below 4.x gave it everything the gateway exposes to the person. The preset is new in `muster.muster.toolsetPresets` and includes `agent-platform` (the managers and kagent's session tools); the migrate report names each such agent. Set `tools: ["preset:full"]` on an agent that needs the old behaviour, or change `muster.muster.toolsetPresets.default.include` for the installation. An installation that already has a preset of its own named `default` keeps its `include`; one without `include` sets `include: []`, or it now includes `agent-platform`. A list an agent has stays as it is.
- **Tool values in `spec.valuesFrom` are yours to rename.** Neither Flux nor the migrate run rewrites a referenced ConfigMap or Secret: in one that sets an agent's values, rename `toolset` to `tools` and `default` to `toolApproval`, and drop `context`, `kagent` and `muster.requireApproval` (`true` becomes `toolApproval: Ask`, unless the list is `["preset:none"]`), together with the move to 4.x. `tools` takes each selector once and `preset:none` only alone, without `toolApproval`; `toolset` took more: remove repeated entries, and `preset:none` beside others. Remove a `null` list (the agent gets `preset:default`) or write `["preset:full"]` to keep everything. A reference's `targetPath` that names an old key (`targetPath: toolset`) changes with it. Agent chart 4.x refuses the old names. agent-manager starts no session of an agent that sets an approval while its release has `valuesFrom`: move such an agent's values inline and drop the reference.
- **Approval exceptions are given again.** The renamed values are a new generation of the release, and an agent's next new session drops the grants given for the one before: a connector admin repeats `set_agent_approval`.
- **`preset:agent-platform` no longer selects muster's `core_*` tools.** An agent on that preset that uses one (`core_workflow_list`, `core_mcpserver_list`) adds it as `tool:<name>`, which its next new session takes. Signing in needs no tool: muster answers a call that needs a sign-in with the link, as an MCP URL elicitation or, for a client that takes none, in the tool's result. For such a client an agent that signs in to a connector whose tools it does not know yet keeps `tool:core_auth_login` in its list (`["preset:default", "tool:core_auth_login"]` for an agent without one: a written list replaces the default), beside the connector itself (`server:<name>`).
- **GitHub and GitLab as the person.** On 1.x a workspace gave each of its Sessions the person's forge login, whichever agent ran it. On 2.0 only an Agent that names the forge's EgressPolicy (`github` for the instance `github`) reaches the forge as the person, in every Session of a person who has granted the App, with or without a workspace; without it git does not reach the forge, or sends a placeholder and gets `Authentication failed`, and a Session in a workspace starts from the workspace's last sync instead of the forge's current branches. `agent-manager migrate` adds the reference to every release whose `agent.egress` lists the forge's origins, as a coding agent's does. Add it yourself to every other agent that people use in workspaces: `agent.egressPolicyRefs: [github]` in its release, `spec.egressPolicyRefs` in an Agent applied as a raw manifest.
- **Full Service names in your own tool servers and models.** Substrate 2.0 sandboxes resolve only the cluster-domain name of a Service. A RemoteMCPServer whose `url` ends in `.svc` or names the Service alone gives its agents no tools, although it still reports `Accepted=True` and the Agent is `Ready`. Before the upgrade, list them and give each its full name (`http://<service>.<namespace>.svc.cluster.local:<port>/...`), which works on 1.x too. Change a `url` that a chart or Git writes there. The upgrade itself moves the URLs the platform's charts wrote: the RemoteMCPServer `kagent-api` and the ModelConfigs on the `agentgateway` Service.
  ```bash
  kubectl get remotemcpservers.api.kagent.dev,modelconfigs.api.kagent.dev -A -o json | jq -r '.items[]
    | . as $o | [.. | strings | select(test("^https?://"))] | unique[]
    | (capture("^https?://(?<host>[^/:]+)").host) as $host
    | select(($host | test("\\.svc$")) or ($host | contains(".") | not))
    | "\($o.kind) \($o.metadata.namespace)/\($o.metadata.name) \(.)"'
  ```
- **EgressPolicies that send a person's credential.** In the kagent namespace, and in `public-agents`, only an identity that may update ValidatingAdmissionPolicies creates or changes an EgressPolicy with a `credentialProvider` or an `actorJwt`. Apply your own with the platform's release identity or as a cluster-admin; agents reference them by name.
- **Tool approval without muster.** With `components.muster.enabled: false` an agent has no muster binding, so nothing asks through muster. kagent's own `requireApproval` on a direct server binding still pauses before each call: an `extraTools` entry `{mcp: {server: {kind: RemoteMCPServer, name}, tools, requireApproval: true}}`.
- **muster's audience on every agent.** kagent 2.0 has no controller-wide actor-JWT provider list: the muster RemoteMCPServer of each agent names the audience Substrate's egress gateway mints the Actor's JWT for (agent chart `muster.actorJwt.audiences`, 2.7.0 and later). The chart derives `agent-manager.muster.resourceIdentifier` (muster's `actorBearer.audience`, else its `oauth.server.baseUrl`) from agent-manager 5.0.0-rc.68 on; agent-manager writes it into every agent it creates or changes, and its migrate run into the agents it wrote earlier. An agent without it reaches muster unauthenticated and gets no muster tools. An agent chart release of your own sets `muster.actorJwt.audiences` to that value after the upgrade.
- **A host outside an agent's egress policy no longer resolves.** Substrate 2.0 answers its name `NXDOMAIN` in the sandbox. The host stays blocked, but the agent sees a DNS error, and the request never reaches the egress gateway: it logs nothing, `agentgateway_atenet_egress_refusals_total` does not count it and klaus-gateway sends no refusal notice in Slack. What the gateway itself refuses (an IP address, plain HTTP or another port of a declared host) is still logged, counted and noticed. An alert on the counter goes quiet for host names. Upstream tracks it in agent-substrate/substrate#3228.
- **ChatGPT logins.** `openAI.credentialType: chatgptOAuth` is gone from the ModelConfig CRD. Declare the subscription model as a keyless OpenAI ModelConfig with `openAI.baseUrl: https://chatgpt.com/backend-api/codex` and `apiFormat: responses`, and name the EgressPolicy `chatgpt` in the `spec.egressPolicyRefs` of every Agent on it ([docs/chatgpt-login.md](docs/chatgpt-login.md)). The upgrade adds that reference in the kagent namespace only. Agents in `public-agents` get it from you (`agent.egressPolicyRefs: [chatgpt]` in the agent chart); without it their ChatGPT calls carry no login.
- **ModelConfigs kept in Git.** Search your repository for `credentialType` (any value) and `apiKeyPassthrough`: the 2.0 ModelConfig has neither field. A manifest that still sets one is refused after the upgrade, and Flux then applies nothing of the Kustomization it is in, the agent-platform version included. kagent 1.34 accepts the new shape but cannot run a ChatGPT model with it, so the order matters:
  1. Prepare one change that replaces `credentialType: chatgptOAuth` with `baseUrl: https://chatgpt.com/backend-api/codex` and removes the two fields elsewhere. Merge it after step 2, with the kagent controller at 0, and wait until Flux has applied it.
  2. Move the chart in a change of its own (step 8).
  3. Prepare a second change with `egressPolicyRefs` on the ChatGPT Agents of `public-agents` and agent chart 4.x. Merge it once kagent is Ready and `kubectl -n public-agents get egresspolicy chatgpt` finds the policy.
- **kagent's MCP server tools.** `invoke_session` is now `invoke_agent`. Rename it in any own `kagent.controllerRoute.mcp.approval.tools` entry and in agent settings that name `x_kagent_invoke_session`. `delete_session` and `delete_session_checkpoint` ask the person.
- **A Session with a running turn is not deleted.** kagent answers `session has an active task or checkpoint`, from every client; 1.x deleted it. Cancel the turn first, then delete the Session.
- **The controller route** matches the `kagent.api.v1` gRPC services. An own `kagent.controllerRoute.grpc.services` renames its `kagent.api.v1alpha1.*` keys.
- **Substrate values.** `substrate.ateApiServer` is `substrate.ateApi`. `substrate.credentialProvider.additionalProviders` (`uriAuthority`, `host`) is `substrate.atenetEgress.extraCredentialProviders` (`name`, `address`). The S3 environment of an S3-compatible store goes into `substrate.objectStorePlugin.extraEnv`; `atelet.extraEnv` no longer reaches it. `substrate.atenetEgress.resources`, `extProc` and `drainSignal` are `substrate.atenetEgress.agentgateway.resources`. `substrate.atelet.priorityClass` is gone (the chart's `system-cluster-critical` preempts). `substrate.atelet.imagePullSecrets` is `substrate.atelet.registryCredentialSecrets`. `substrate.images.postgres` and `pause` are gone. `substrate.ateController.gvisorWorker.followRelease` is gone and fails the render: the workers run the WorkerPool's `workerImage`, `ateworker-gvisor` at the floor of `components.substrate.versionRange`.

### During the upgrade

Substrate 1.x moves to 2.0 only with its state converted while it is stopped (the Substrate runbook, giantswarm/substrate `docs/guides/upgrade.md`, "Giant Swarm line: the 1.x to 2.0 step"). Flux cannot order that, so the upgrade is an operator procedure: hold the releases, convert, then let Flux continue. Below, `<ns>` is the release namespace (`agent-platform`), `<owner>` is `postgres.applicationDatabase.owner` and `<cluster>` is `postgres.clusterName` in `postgres.namespace`.

1. **Hold the releases.** On the 1.x release, suspend the HelmReleases that must not move or scale back up: `flux -n <ns> suspend helmrelease kagent kagent-crds agent-platform-connectivity substrate substrate-crds default-agent`. `default-agent` depends on `kagent`, but Flux reads a suspended release as Ready: left running, it moves to agent chart 4.x while kagent 1.x serves the Agent API, fails, and fails the platform's upgrade with it. With `agentPlatformOrganizations.enabled`, also suspend `agent-platform-operator` and scale it to 0 (`kubectl -n <ns> scale deployment agent-platform-operator --replicas=0`) until step 8: it writes its WorkerPool copies at `ate.dev/v1alpha1` and would re-create the copies step 5 deletes. The two new releases `substrate-podcert` and `substrate-atelet` do not exist yet, so they cannot be suspended: they install when the chart moves in step 8 (below). Suspend the agents' HelmReleases too, and keep the list for step 8:
   ```bash
   kubectl get helmreleases -A -o json | jq -r '.items[]
     | select(.spec.chartRef.name == "agent" and .spec.suspend != true)
     | "\(.metadata.namespace) \(.metadata.name)"' > agent-releases.txt
   while read -r ns name; do flux -n "$ns" suspend helmrelease "$name"; done < agent-releases.txt
   ```
   Add every agent release of your own GitOps whose chart source has another name. The connectivity release moves the agents' chart source to 4.x before kagent 2.0 runs. A release that is not suspended then upgrades at once, waits 5 minutes for an Agent that cannot become Ready yet, and holds one of helm-controller's workers, which the platform's own releases need. The `agent-manager migrate` run rewrites the values of a suspended release as well.
2. **Stop kagent and Substrate.** Scale `kagent/kagent-controller` to 0. Suspend every running or paused actor and wait until none is in transition (`kubectl ate get actors -A`). A Session that waits for an approval has a paused actor, whose snapshot is only on its node until it is suspended. Then scale `ate-api-server`, `ate-controller` and `atenet-egress` in `ate-system` to 0 and delete the `atelet` DaemonSet's pods by scaling it off the nodes (`kubectl -n ate-system patch daemonset atelet -p '{"spec":{"template":{"spec":{"nodeSelector":{"agent-platform.giantswarm.io/upgrade":"hold"}}}}}'`; the 2.0 `substrate-atelet` release renders it again).
3. **Create the 2.x schema.** On the CNPG Cluster both Substrate roles are `<owner>`: `kubectl cnpg psql <cluster> -n <postgres.namespace> -- -d substrate -c 'CREATE SCHEMA IF NOT EXISTS substrate AUTHORIZATION <owner>'`. An external database runs the 2.x `pkg/postgressetup/setup.sql` instead.
4. **Convert the database and the snapshots.** Kyverno's restricted policies refuse the Job's pod, so add this PolicyException first (in `kyvernoPolicies.policyExceptionNamespace`, `kube-system` by default; delete it once the rollback window closes). It names the rules the chart's own exception for the gVisor worker pods names that this security context breaks:
   ```yaml
   apiVersion: kyverno.io/v2
   kind: PolicyException
   metadata:
     name: ate-convert
     namespace: kube-system
   spec:
     exceptions:
       - policyName: disallow-capabilities
         ruleNames: [adding-capabilities, autogen-adding-capabilities]
       - policyName: disallow-capabilities-strict
         ruleNames: [adding-capabilities-strict, autogen-adding-capabilities-strict]
       - policyName: require-run-as-nonroot
         ruleNames: [run-as-non-root, autogen-run-as-non-root]
       - policyName: require-run-as-non-root-user
         ruleNames: [run-as-non-root-user, autogen-run-as-non-root-user]
       - policyName: restrict-seccomp
         ruleNames: [check-seccomp, autogen-check-seccomp]
       - policyName: restrict-seccomp-strict
         ruleNames: [check-seccomp-strict, autogen-check-seccomp-strict]
       - policyName: restrict-apparmor-profiles
         ruleNames: [app-armor, autogen-app-armor]
     match:
       any:
         - resources:
             kinds: [Pod, Job]
             namespaces: [ate-system]
             selector:
               matchLabels:
                 app: ate-convert
   ```
   An installation that enforces Kyverno's CEL policies instead adds the same exception as `policies.kyverno.io/v1` (`policyRefs` of these `ValidatingPolicy` names, `matchConditions` on the namespace and the label), like the chart's `substrate-workers`.

   Run the image `gsoci.azurecr.io/giantswarm/substrate/ate-convert:<2.0 version>` as a Job in `ate-system` with `ATE_CONVERT_SOURCE_DSN` from the Secret `<cluster>-substrate-app` (key `uri`), the object store environment the 1.x `ate-api-server` writes snapshots with (`ATE_STORAGE_BACKEND`, `AWS_*`), and the worker's security context (root, `SYS_ADMIN` among the gVisor worker capabilities, seccomp and AppArmor `Unconfined`): the snapshot step restores each snapshot in runsc. Arguments: `--target-role=<owner> --worker-binary=/opt/ate-convert/ateworker-gvisor --runsc=/opt/ate-convert/gvisor/runsc --runsc-flags=/opt/ate-convert/internal_flags.json --work-dir=<scratch volume, twice the largest snapshot>`, plus `--sandbox-asset-url` and `--sandbox-asset-sha256` of the default SandboxConfig version's amd64 asset (in the `substrate` chart's `sandboxconfig-gvisor.yaml`). Add `--volume-owner=65532:65532`: every kagent 2.0 runtime runs as 65532, while the 1.x claude Harness ran as root, so without it a converted claude Session cannot write its own `/data` and crashes on every resume. Run it with `--dry-run` first, then without, then with `--verify`. Schema `public` is read only. Label the Job's pod `app: ate-convert` and run it as the ServiceAccount `ate-convert` in `ate-system`, the identity the 4.x release admits for the WorkerPools (it gets, lists, deletes and creates WorkerPools, SandboxConfigs and CSIDriverConfigs and updates the three CRDs' status). Neither chart renders that identity or the claim steps 5 and 8 share; create them before the Job:
   ```yaml
   apiVersion: v1
   kind: ServiceAccount
   metadata: {name: ate-convert, namespace: ate-system}
   ---
   apiVersion: rbac.authorization.k8s.io/v1
   kind: ClusterRole
   metadata: {name: ate-convert}
   rules:
     - apiGroups: [ate.dev]
       resources: [workerpools, sandboxconfigs, csidriverconfigs]
       verbs: [get, list, delete, create]
     - apiGroups: [apiextensions.k8s.io]
       resources: [customresourcedefinitions, customresourcedefinitions/status]
       verbs: [get, list, update, patch]
   ---
   apiVersion: rbac.authorization.k8s.io/v1
   kind: ClusterRoleBinding
   metadata: {name: ate-convert}
   roleRef: {apiGroup: rbac.authorization.k8s.io, kind: ClusterRole, name: ate-convert}
   subjects: [{kind: ServiceAccount, name: ate-convert, namespace: ate-system}]
   ---
   apiVersion: v1
   kind: PersistentVolumeClaim
   metadata: {name: ate-convert-state, namespace: ate-system}
   spec: {accessModes: [ReadWriteOnce], resources: {requests: {storage: 1Gi}}}
   ```
   `crds prepare` updates the CRDs themselves as well as their status. Keep the ClusterRole, its binding, the ServiceAccount and the claim until the rollback window closes: the rollback deletes WorkerPools as this identity.
5. **Move the Substrate objects to `ate.dev/v1`.** `ate-convert crds prepare --state-dir=<dir kept until step 8> --worker-image=gsoci.azurecr.io/giantswarm/substrate/ateworker-gvisor:<2.0 version>` exports every WorkerPool, SandboxConfig and CSIDriverConfig, deletes them and sets each CRD's stored version to `v1`. Run it as the same Job as step 4 (image, ServiceAccount, security context) with a PersistentVolumeClaim mounted at the state directory, and keep the claim: step 8's `crds restore` runs the same way on the same claim, and reads only what this step exported there.
6. **Re-point the Helm release manifests.** The stored manifests of three releases name `ate.dev/v1alpha1` (connectivity: `CSIDriverConfig`; kagent: `WorkerPool`; substrate: `SandboxConfig`), and Helm cannot read them once 2.0 stops serving it (`unable to build kubernetes objects from current release manifest`). Re-point them with [helm-mapkubeapis](https://github.com/helm/helm-mapkubeapis) and this map file:
   ```yaml
   mappings:
     - deprecatedAPI: "apiVersion: ate.dev/v1alpha1\nkind: CSIDriverConfig\n"
       newAPI: "apiVersion: ate.dev/v1\nkind: CSIDriverConfig\n"
       removedInVersion: "v1.0"
     - deprecatedAPI: "apiVersion: ate.dev/v1alpha1\nkind: WorkerPool\n"
       newAPI: "apiVersion: ate.dev/v1\nkind: WorkerPool\n"
       removedInVersion: "v1.0"
     - deprecatedAPI: "apiVersion: ate.dev/v1alpha1\nkind: SandboxConfig\n"
       newAPI: "apiVersion: ate.dev/v1\nkind: SandboxConfig\n"
       removedInVersion: "v1.0"
   ```
   `helm mapkubeapis <release> --namespace <release's storage namespace> --mapfile ate-v1.yaml` for `agent-platform-connectivity`, `kagent` and `substrate` (`--dry-run` first).
7. **Wipe the image cache** (`/var/lib/ate/image-cache`) on every node that ran atelet: the 2.0 cache layout differs.
8. **Upgrade.** First check that the Namespace `podcertificate-controller-system` keeps its Helm resource policy: `kubectl get ns podcertificate-controller-system -o jsonpath='{.metadata.annotations.helm\.sh/resource-policy}'` prints `keep`. Without it the `substrate` upgrade deletes the Namespace with its CA pools (service DNS, pod identity, PostgreSQL), and every retry of a failed upgrade deletes it again; annotate it with `helm.sh/resource-policy=keep` first. Save the CA pools as well, whatever the annotation says: `kubectl -n podcertificate-controller-system get secret service-dns-ca-pool pod-identity-ca-pool -o yaml > ca-pools.yaml` (`postgres-ca-pool` does not exist yet on 1.x). Then issue `postgres-ca-pool`, which the 2.0 podcertificate-controller cannot start without: `kubectl ate admin make-ca-pool --name postgres-ca-pool --secret-namespace podcertificate-controller-system --ca-id 1 --key-type ED25519`. The connectivity release keeps a pool that exists. Both Helm and helm-controller write the Namespace under the field manager `helm-controller`: an apply that leaves out the annotation drops it, the substrate upgrade then deletes the Namespace, and connectivity's bootstrap issues new roots that no running pod trusts. The `substrate-podcert` release renders the Namespace with `keep` itself (`substrate-podcert.createNamespace`, on by default); an override that turns it off brings that back. If the pools are missing after the step, apply the saved file (strip `resourceVersion`, `uid` and `creationTimestamp`) before any Substrate pod restarts, and restart `podcertificate-controller` once. Move the chart to this release: `substrate-podcert` and `substrate-atelet` install at once (they are new, and Flux reads the suspended releases they depend on as Ready); atelet stays off the nodes by step 2's nodeSelector. `substrate-podcert` takes over the 1.x podcertificate-controller at once, and its new pod starts because `postgres-ca-pool` exists. Wait until `substrate-podcert` is Ready: muster, which the hold does not cover, needs pod certificates to roll out, and the connectivity release waits for muster. Resume `substrate-crds` alone. Once it is Ready, run `ate-convert crds restore --state-dir=<dir>` as the step 5 Job on its claim, then resume the other platform releases and `agent-platform-operator`, except `default-agent`, and scale the operator back up. Resume `default-agent` and the agents' releases last, once `kagent` is Ready: `flux -n <ns> resume helmrelease default-agent`, then `while read -r ns name; do flux -n "$ns" resume helmrelease "$name"; done < agent-releases.txt`. Flux applies them in dependency order: kagent-crds, the connectivity release, `substrate-podcert`, `substrate`, `substrate-atelet`, then `kagent`.
   - **kagent-crds** runs its CR conversion Job: it saves every `api.kagent.dev` object in Secrets named `kagent-cr-backup-<n>` in the kagent namespace and rewrites them (an Agent's `spec.egress` becomes the EgressPolicy `<agent>-egress`).
   - **The connectivity release** labels the kagent namespace `ate.dev/api-access: "true"`, and grants the kagent controller its TokenReviews and SubjectAccessReviews. Its post-upgrade hook moves every ModelConfig whose `baseUrl` the chart wrote, in the platform namespaces and in every organization namespace, to the LLM listener's cluster-domain URL (`http://agentgateway.<ns>.svc.cluster.local:<port>`): Substrate 2.0 sandboxes resolve no short Service name. While it renders the EgressPolicy `chatgpt`, a second post-upgrade hook adds `{name: chatgpt}` to the `spec.egressPolicyRefs` of every Agent in the kagent namespace whose template names a ModelConfig on the ChatGPT Codex backend, which the converted Agents do not name. The kagent release must resume only after this release is Ready: the 2.0 controller moves each converted Session onto its agent's revision once, with the URL the ModelConfig has then. A ModelConfig with an explicit short `baseUrl` the chart did not write is changed by hand before kagent resumes.
   - **Substrate.** The `substrate` release removes the podcertificate-controller and the atelet DaemonSet it rendered on 1.x; `substrate-podcert` and `substrate-atelet` render them again (with drift detection, which recreates an object the substrate release removed after they took it over). Drift detection runs only at the release's next reconcile (every 10 minutes), and pod certificates are not issued until then: once the `substrate` upgrade starts, run `flux -n <ns> reconcile helmrelease substrate-podcert`. Once `substrate` is Ready, run the same for `substrate-atelet`: until the DaemonSet `atelet` is back, no sandbox starts. Delete the Job `rustfs-bucket-init` in `ate-system` if it exists. The atenet router now admits only mTLS clients; the chart lists the kagent controller (`substrate.atenetRouter.ingressAllowedSPIFFEIDs`). A client of the router other than the kagent controller is added there.
   - **kagent.** The migration Job (a pre-upgrade hook on the image `giantswarm/kagent/controller`) converts the database and logs a report of it before and after. Then the 2.0 controller starts, and every converted actor resumes once at `VOLUMES` fidelity: its durable directories come back, its process memory does not.

### After the upgrade

- Check that every Agent is `Ready` and that a Session answers a message.
- An agent's HelmRelease that upgraded before kagent 2.0 ran stays `UpgradeFailed` although its Agent is Ready, because it has no retries left: `flux -n <namespace> reconcile helmrelease <agent> --force`.
- Converted Sessions move onto their agent's current revision on the controller's sweep; until then the WorkerPool carries the label `kagent.dev/worker-pool: kagent-default` that the converted templates select.
- A person who loses access to an Agent keeps their existing Sessions with it on 2.0 and can go on using them; kagent 1.x refused their turns. They start no new Session, and a Session shared with them does not let them use the Agent.
- kagent 2.0 keeps the Sessions of a deleted Agent; kagent 1.x deleted them. agent-platform-operator deletes them now (its `sessionSweep`, on by default), and it is installed only with `agentPlatformOrganizations.enabled`. Without it a deleted Agent's Sessions stay until their idle timeout, or until each person deletes their own.
- An own value `agent-platform-operator.erasure.kagent` moves to `agent-platform-operator.kagent`, and `agent-platform-operator.curated.kagentApiVersion` to `agent-platform-operator.kagent.apiVersion`; `agent-platform-operator.erasure.substrate` goes. The operator's chart refuses the old keys.
- Delete the `kagent-cr-backup-<n>` Secrets once you no longer need a way back. They hold every converted object.

### Rolling back

There is no rollback of the database: migration `giantswarm/000003` does not run backwards. Going back to 1.x restores the state from before the upgrade, and everything done on 2.0 is lost. It needs what the upgrade saved: the PostgreSQL backup, the copy of the snapshot bucket, the exports of step 5, the `kagent-cr-backup-<n>` Secrets, and the `ate-convert` ServiceAccount, ClusterRole, binding and PolicyException. Keep all of them until you are sure you will not go back.

1. **Hold and stop**, as in steps 1 and 2 of the upgrade, on the 2.0 releases: suspend `substrate-podcert`, `substrate-atelet` and the HelmReleases of the Agents too, and scale `kagent-controller`, `agent-platform-operator`, `ate-api-server`, `ate-controller` and `atenet-egress` to 0.
2. **Restore the kagent database.** Restore the backup into a new CNPG Cluster (`<cluster>-restore`, which the PolicyExceptions of the chart admit), rename the 2.0 database, create it again empty with the same owner and load a dump of the restored one. The kagent release keeps its connection Secret. Substrate needs no restore: 1.x reads schema `public`, which 2.0 never wrote.
3. **Restore the snapshots.** Copy each `manifest.fork.json` back over its `manifest.json`. That is not enough: 2.0 deletes the 1.x snapshot of a converted actor, its `manifest.fork.json` included, once the actor has run and suspended again. Copy every object that is missing or differs back from the copy of the bucket taken before the upgrade.
4. **Move the Substrate objects back to `ate.dev/v1alpha1`.** Export and delete the `v1` objects, let each CRD serve and store `v1alpha1` beside `v1`, set its `status.storedVersions` to `[v1alpha1]`, and create the exported 1.x objects. The WorkerPools of the organization namespaces and of `public-agents` can be deleted only by a Job that runs as `ate-system/ate-convert`; `agent-platform-operator` creates them again. Apply the 1.x version of the ValidatingAdmissionPolicy `sandboxconfig-assets` before the SandboxConfig: the 2.0 one refuses it.
5. **Re-point the release manifests** of step 6 with the map file reversed, uninstall `substrate-podcert` and `substrate-atelet` (the Namespace keeps its CA pools), and wipe the image cache again.
6. **Apply the pod certificate controller of the 1.x `substrate` chart** (`templates/pod-certificate-controller.yaml`, with the annotations of the release `substrate`). On 1.x the `substrate` release renders it and waits for connectivity, connectivity waits for muster, and muster does not start without a pod certificate.
7. **Move the chart back to 1.x** and resume `substrate-crds` and `kagent-crds`. Once they are Ready, restore the CRs from the `kagent-cr-backup-<n>` Secrets, without the objects labelled `agent-platform.giantswarm.io/organization-object`, which the operator writes. Then resume connectivity. A ModelConfig of an organization is refused until the 1.x policies of connectivity are back: restore it again after that. If connectivity fails in the hook `llm-routing-modelconfigs`, a ModelConfig still has its 2.0 address: restore the CRs and reconcile the release again.
8. **Put `actorIdentityJWTProvider: kubernetes` back** as the first line of `authentication.yaml` in the ConfigMap `ate-system/ate-api-authentication`. The 2.0 connectivity release removed it, 1.x writes the ConfigMap only when it is absent, and the 1.x `ate-api-server` does not start without it. Then resume `substrate`.
9. **Resume kagent**, `agent-platform-operator` and the Agents. Revert what you changed by hand before the upgrade: the images of your own Harnesses (the CR backup already has the 2.0 image) and the values of the Agents, which the 1.x chart `agent` refuses in their 2.0 form.

**Upgrading again after a rollback.** Three leftovers of the first upgrade get in the way:

- The schema `substrate` still holds the rows of the first 2.0 run, and `ate-convert` refuses a target schema that was used. Before step 3, rename it (`ALTER SCHEMA substrate RENAME TO substrate_from_2x`) or drop it.
- The Secrets `kagent-cr-backup-<n>` of the first upgrade are kept as they are, and the conversion writes their specs over the live objects: every change made since is lost, and objects created since are not converted. Set `kagent-crds.conversion.backupName` to another name, or delete the Secrets.
- The claim `ate-convert-state` holds the first export. Pass another `--state-dir` on it to `crds prepare` and `crds restore`.

The agents' HelmReleases go back with their values: agent charts below 4.x refuse `toolApproval`. From the copy taken before the upgrade, restore `spec.values` and `spec.valuesFrom` of each agent release, with the ConfigMaps and Secrets it names, together with the `spec.ref` of its chart source (the OCIRepository its `chartRef` names). An agent created after the upgrade has no copy: delete it before its chart source goes back, or write its values for the older chart by hand. Charts below 4.x give an agent without a list every tool, and 2.x cannot block a tool or set approval per tool. For a release kept in Git, revert the commit that moved its values and chart source instead: Flux puts back what Git declares. Muster refuses every tool call of an agent whose preset does not exist, and the platform release you go back to has no preset `default`: keep your own `muster.muster.toolsetPresets.default` in its values, or without one set it to the rules `agent-platform` has in this release (`include: [{label: "agent-platform.giantswarm.io/tool-group=agent-platform"}]`), and remove it once no agent names the preset.

ModelConfigs kept in Git go back in this order. Before the 2.0 CRDs are installed: revert the ModelConfig change, then start the 1.x controller. After that: revert the chart version first and keep the ModelConfig change, since the 2.0 CRDs refuse the old fields and Flux would not apply the version either. Once the 1.x CRDs are back and the CRs restored, revert the ModelConfig change and the change to the Agents, then start the controller.

## \<current\> → \<next\> (git settings in one variable)

With `workspaces.enabled`, the chart carries every Harness's git settings in one variable, `GIT_CONFIG_PARAMETERS`, instead of `GIT_CONFIG_COUNT` with its key and value pairs. The `agent-trailers` hook had raised those to seven variables, which took Agents with telemetry on over the 32 that Substrate accepts per actor: they were not Ready (`runtime revision has 34 environment variables; Substrate supports at most 32`) and stayed on their last revision.

### Operator action

- **None** for the chart's own git settings. The Agents get a new revision and become Ready again; existing Sessions keep their conversation.
- **A Harness with its own `GIT_CONFIG_*` entries** keeps them, and they still replace all git defaults.
- **Own variables in `kagent.harness.env` or `kagent.harnesses[].env`** count against the same limit ([Workspace CLI configuration](docs/cli-environment.md#the-variables-an-actor-has-room-for)).

## \<current\> → \<next\> (the agent chart from a private registry)

The network policies of agent-manager and of its migrate run open the port `agent-manager.agentChart.ociUrl` names, and select a registry on an IP address by that address. Before, they opened 443 only. The migrate run also reads the Secrets `agent-manager.agentChart.registryConfig` names (agent-manager 5.0.0 or later).

### Operator action

- **None** while `agent-manager.agentChart.ociUrl` names a public registry on port 443, the default.
- **A registry with a private CA or credentials**, once agent-manager is on 5.0.0: create the Secrets in agent-manager's namespace and, under the same names, in the kagent namespace, then set `registryConfig` ([docs/reference.md](docs/reference.md#the-agent-chart-from-a-private-registry)). An agent-manager below 5.0.0 refuses the key.

## \<current\> → \<next\> (model-manager trusts the platform's Dex)

From 2.1.0 the model-manager chart trusts no token issuer of its own accord, so model-manager refused the Dex ID tokens muster forwards. `components.model-manager.dexIDTokenCompatibility` is now on: the platform passes its Dex issuer, with muster's login client ID and `global.identity.kubernetes.audiences` as the accepted audiences.

### Operator action

- **None** for the default sign-in, or where `model-manager.oauth.resourceServer` sets `trustedIssuers` or `requireResourceAccessTokens: true`.
- **An installation that sets model-manager's `oauth`, `global` or `muster` values through `components.model-manager.valuesFromRefs`** names the trusted issuer in those values.

## \<current\> → \<next\> (connector-manager is the only connector writer)

With `components.connector-manager` on, muster's `core_mcpserver_*` write tools and agent-manager's `set_organization_connector` refuse and name connector-manager's tools.

| Component | Before | After |
|---|---|---|
| agent-manager | `>=4.9.0 <5.0.0` | `>=4.12.0 <5.0.0` |
| connector-manager | `>=0.5.0 <0.6.0` | `>=0.6.1 <0.7.0` |

agent-manager 4.12.0 is the first release that takes the setting. The pinned BOM (`examples/customer-bom.yaml`) moves both.

### Operator action

- **None while `components.connector-manager` is off**, the default.
- **An installation that runs connector-manager** needs a portal that writes connectors through it (Backstage from 3.72.0-rc.1), and no agent-manager held below 4.12.0: an older chart refuses `tenants.connectors`.
- **An own `connector-manager.image.name` or `connector-manager.registry.domain`** fails the release: the 0.6 chart names them `image.repository` and `image.registry`.

## \<current\> → \<next\> (skill-manager 0.8, workspace-manager 0.20)

Both releases bind an MCP session to the caller's authorization context. workspace-manager 0.20 can also keep people's GitHub grants itself.

| Component | Before | After |
|---|---|---|
| skill-manager | `>=0.7.0 <0.8.0` | `>=0.8.0 <0.9.0` |
| workspace-manager | `>=0.19.6 <0.20.0` | `>=0.20.0 <0.21.0` |

### Operator action

- **An installation with its own pin** on one of them: update it to `0.8.0` or `0.20.0`.
- **None otherwise.** workspace-manager keeps taking muster's grant until `workspace-manager.github.oauth.client` is set ([docs/reference.md](docs/reference.md#workspace-manager-github-authorization)).

## \<current\> → \<next\> (model-manager stays below 2.2 by default)

`components.model-manager.versionRange` is `>=2.0.0 <2.2.0`. From model-manager 2.2 `list_models` and `delete_model` act on the models agents use. Up to 2.1 they are the old names of `list_downloaded_models` and `delete_downloaded_model`, which a portal on the 2.97 line still calls.

### Operator action

- An installation whose portal is 3.x takes model-manager 2.2 by setting `components.model-manager.versionRange: ">=2.2.0 <3.0.0"`.
- An installation that already runs a 2.2 release candidate sets a range that admits it before it upgrades, for example `>=2.2.0-rc.32 <3.0.0`. Otherwise it goes back to 2.1.

## \<current\> → \<next\> (credential-api 0.11)

credential-api 0.11 serves the manager API on a port of its own, 8081, and its NetworkPolicy opens that port only to the managers' namespaces (giantswarm/credential-api#104). The chart derives the managers' URLs, their egress and that namespace list.

| Component | Before | After |
|---|---|---|
| credential-api | `>=0.10.0 <0.11.0` | `>=0.11.0 <0.12.0` |

### Operator action

- **None while `components.credential-api` is off**, the default.
- **An own `agent-manager.credentials.apiURL`, `model-manager.credentials.apiURL` or `connector-manager.credentials.apiURL`** that names port 8080: remove it, or name 8081. With an own connector-manager URL, also set `connector-manager.networkPolicy.credentialAPI.port: 8081`.

## \<current\> → \<next\> (Valkey ACL users)

The chart sets the permissions of every platform Valkey client's own user: skill-manager, workspace-manager, model-manager, toolchain-manager, klaus-gateway, the bundled mcp-kubernetes, muster and now credential-api, whose user gains `+hello +client|setinfo +ping`. An installation declares the user and its `passwordKey` only; `permissions` it sets on these users are replaced.

A component held below the first version that logs in as a named user (muster 5.80.0-rc.8, mcp-kubernetes 1.18.0) now stays on the default user instead of failing the render, and its declared user gets no permissions.

### Operator action

- **None** for installations rendered by giantswarm-platform-manager.
- **An installation that sets its own `permissions`** on one of these users loses them; tell us what the chart's set lacks.

## \<current\> → \<next\> (muster 5.80)

The default of `components.muster.versionRange` moves to muster 5.80.1, the first published stable release that logs in to the platform Valkey as a named ACL user (giantswarm/muster#2205). With it an installation can declare `valkey.valkey.auth.aclUsers.muster` without a muster range of its own.

| Component | Before | After |
|---|---|---|
| muster | `>=5.78.0 <6.0.0` | `>=5.80.1 <6.0.0` |

muster 5.80.1 changes, without any setting (5.80.0 was tagged but never published):

- `filter_tools` and `describe_tool` no longer carry `connectorAdmin` (giantswarm/muster#2168). A client that read it reads connector-manager's `permissions` instead.
- An agent asks for approval before model-manager's backend registration tools (giantswarm/muster#2181).
- An enabled admin listener (`muster.aggregator.admin`, off by default) needs `aggregator.admin.tokenFile`, or muster does not start (giantswarm/muster#2192).
- valkey-go 1.0.81 (giantswarm/muster#2216).

### Operator action

- **None with the default muster range**, or with no admin listener of your own.
- **An installation that enables muster's admin listener** sets `muster.aggregator.admin.tokenFile` before it takes this release.
- **An installation that holds a muster range below 5.80.1** keeps it; below 5.80.0-rc.8 it cannot declare muster's own Valkey user.

## \<current\> → \<next\> (connector-manager declares Dex trust explicitly)

The meta chart now sets `connector-manager.oauth.resourceServer.trustedIssuers` for the platform's Dex login. The current connector-manager chart accepts the same ID tokens with that entry. This prepares the platform for helm-mcp-lib 0.10, which requires an explicit list. [helm-mcp-lib#57](https://github.com/giantswarm/helm-mcp-lib/pull/57)

- **For the default Dex trust**, leave `trustedIssuers` unset. The chart fills the issuer, keys endpoint, client and Kubernetes audiences, and CA Secret reference.
- **For a custom trust list**, keep it set. The chart forwards it as written. If your installation qualifies for default Dex trust and sets `[]` to use helm-mcp-lib's old derivation, remove the empty list to use the meta chart's default. With other providers, configure an explicit trust list before moving to helm-mcp-lib 0.10.
- **For `components.connector-manager.valuesFromRefs` that can change OAuth inputs**, add an explicit trust list before moving to helm-mcp-lib 0.10. The meta chart still supplies default trust when every reference uses `literal: true` and targets a dotted path, including list indexes and qualified keys, outside the settings that affect OAuth trust, such as the issuer, client ID, CA, or audiences. Examples include `image.name`, `registry.domain`, or `muster.mcpServer.description`. Connector-manager 0.5.0 accepts `image.name`. A literal `image.repository` reference also preserves Dex trust when the selected chart supports that key.

## \<current\> → \<next\> (commit trailers)

With `workspaces.enabled`, every Harness's git configuration gains the
`agent-trailers` commit-msg hook. A Harness with its
own `GIT_CONFIG_*` entries keeps them and gets no hook; add
`hook.agent-trailers.event` and `hook.agent-trailers.command` to it to keep the
trailers. Set `git.trailers.coAuthorEmail` to the GitHub App bot account's email
for the `Co-authored-by` trailer, or `git.trailers.enabled: false` for no hook
([Workspace CLI configuration](docs/cli-environment.md)). An installation that
set `workspaces.coAuthorEmail` (4.208.0 release candidates only) moves it to
`git.trailers.coAuthorEmail`; the render refuses the old key.

## \<current\> → \<next\> (toolchain-manager 0.8)

`components.toolchain-manager.versionRange` selects `>=0.8.0 <0.9.0`, the
first toolchain-manager on helm-mcp-lib's values layout. Update installation
BOM pins to `0.8.0`. An installation's own range or pin with a floor below
`0.8.0-rc.6` fails the render: raise it to `>=0.8.0 <0.9.0`. The chart derives `oauth.resourceServer.trustedIssuers`
from the platform's login in place of `auth.*`, and fails the render while an
installation sets `toolchain-manager.auth` or
`toolchain-manager.muster.mcpServer.requiredAudiences`: name another issuer in
`toolchain-manager.oauth.resourceServer.trustedIssuers` and the audiences in
`toolchain-manager.muster.mcpServer.auth.requiredAudiences`. Move an own
`toolchain-manager.serviceMonitor` to
`toolchain-manager.observability.metrics.serviceMonitor`. Remove any
`toolchain-manager.muster.mcpServer.auth.authorizationServer` GitHub App pin.
To let the manager
hold each person's GitHub App grant itself, set
`toolchain-manager.github.oauth.client`, register the Dex client
`toolchain-manager` (Secret `toolchain-manager-dex-client`, redirect URI
`<issuer>/oauth/callback`), the App's callback
`<issuer>/connect/github/callback`, and declare
`valkey.valkey.auth.aclUsers.toolchain-manager`; the chart derives the rest
(docs/reference.md).

## \<current\> → \<next\> (workspace-manager 0.19)

`components.workspace-manager.versionRange` selects `>=0.19.6 <0.20.0`.
Update installation BOM pins to `0.19.6`. Before upgrading a pinned registration,
register the provider App in muster with the same issuer and client Secret and
name it in `workspace-manager.muster.mcpServer.auth.providerApps`. Session egress
continues fetching credentials from muster's existing provider.

## \<current\> → \<next\> (agent-platform-mcps 0.18)

`components.agent-platform-mcps.versionRange` selects `>=0.18.0 <0.19.0`.
Update installation BOM pins to `0.18.0`. Existing lists, keyed registrations
and authorization aliases continue to work. Use `auth.requiredAudiences` for
new registrations.

## \<current\> → \<next\> (agent-platform-mcps 0.17)

`components.agent-platform-mcps.versionRange` selects `>=0.17.0 <0.18.0`.
Update installation BOM pins to `0.17.0` before using a map under
`agent-platform-mcps.mcpServers`. Existing lists continue to work. When
migrating layered values, convert the shared layer first while the installation
overlay still supplies the complete list. Then switch the overlay to a map so
Helm merges the entries by name.

## \<current\> → \<next\> (skill-manager 0.7)

`components.skill-manager.versionRange` selects `>=0.7.0 <0.8.0`.
Update any installation BOM pin to `0.7.0`. Remove
`SKILL_MANAGER_SERVICE_TOKEN` and `--service-token` from local overrides.
When OAuth is enabled, callers of `POST /v1/resolve` authenticate with the
person's bearer token. Private repositories also require their GitHub grant.

## \<current\> → \<next\> (skill-manager 0.6)

The default of `components.skill-manager.versionRange` moves to the 0.6 line. skill-manager 0.6 renders through helm-mcp-lib, muster signs in at its own authorization server instead of forwarding the person's ID token, and it keeps people's GitHub grants in its OAuth storage. The chart derives the new values: its OAuth on helm-mcp-lib's layout with its own Dex client and a trusted issuer for the ID tokens agent-manager and the portal forward, `networkPolicy.ingress`, `observability.metrics.serviceMonitor`, and its host `skill-manager.<global.domain>` on the data plane. The service token for agent-manager's migrate run is gone (the Secret `skill-manager-service-token` and `skill-manager.serviceToken`): only the 0.x to 1.x hop pinned skills, and this chart runs 1.x to 2.x.

| Component | Before | After |
|---|---|---|
| skill-manager | `>=0.5.0 <0.6.0` | `>=0.6.0 <0.7.0` |

### Operator action

- **Register skill-manager's Dex client before the upgrade**: client ID `skill-manager`, redirect URI `https://skill-manager.<global.domain>/oauth/callback`, and its secret in the Secret `skill-manager-dex-client` (key `dex-client-secret`) in skill-manager's namespace. Without it muster cannot sign in to skill-manager, and its tools are unavailable.
- **Keep the grants across restarts** by declaring skill-manager's Valkey user: add its password under a key of the Valkey's users Secret first, then set `valkey.valkey.auth.aclUsers.skill-manager.passwordKey` to that key. Declared without its password, the Valkey does not start.
- **Own `skill-manager` values on the 0.5 layout** (`oauth.dex.*`, `oauth.existingSecret`, `serviceToken`, `serviceMonitor`, `networkPolicy.gatewayPeers`, `networkPolicy.ingressNamespaces`) are refused by the 0.6 chart: move them to the names in skill-manager's UPGRADE.md.

## \<current\> → \<next\> (actors get 2Gi of memory)

Agent sandboxes were OOM-killed at kagent's 1Gi default while building and testing Go repositories (giantswarm/giantswarm#39980). The meta chart now sets `kagent.config.runtimeDefaults.memory: 2Gi` and raises the worker limit `kagent.substrateWorkerPool.template.resources.limits.memory` from `2Gi` to `2112Mi`. Substrate books an actor's whole limit on a worker, whose capacity is its memory limit less 64Mi, so each worker still holds one actor. The worker requests stay at `512Mi`: a worker can now use about 2.1Gi against them, and under node memory pressure the kubelet evicts it before pods that stay within their requests.

The render now fails when the worker's `limits.memory` holds no actor of `kagent.config.runtimeDefaults.memory`, `kagent.harness.resources.memory` or any `kagent.harnesses[].resources.memory`, and gives the minimum (the actor's limit + 64Mi).

### Operator action

- **An own worker `limits.memory`** below `2112Mi` (the old default `2Gi` included) fails the render. Raise it to at least the actor's limit + 64Mi (times the actors a worker should hold), or keep the old actor size with `kagent.config.runtimeDefaults.memory: 1Gi`.
- **Existing Sessions keep their limits** (see "per-actor runtime limits" below). Create a new Session to get 2Gi.
- **Agents that use their full 2Gi often**: raise `kagent.substrateWorkerPool.template.resources.requests.memory` towards the limit, so the scheduler reserves the memory on the node and a worker is not evicted under memory pressure. This reserves the memory even while agents are idle.
- The worker template changes, so the pool's Deployment rolls once (one worker at a time under its PodDisruptionBudget). A turn in flight on a replaced worker, or a Session paused on it, is lost: roll out in a quiet window.

## \<current\> → \<next\> (credential-api 0.9)

The default of `components.credential-api.versionRange` moves to the 0.9 line. credential-api 0.9 accepts a `contentSchema` on an uploaded JSON field and checks the file against it (giantswarm/credential-api#80); managers send one for a Google service account key, and 0.8 refuses such a request. The chart's values are unchanged.

| Component | Before | After |
|---|---|---|
| credential-api | `>=0.8.0 <0.9.0` | `>=0.9.0 <0.10.0` |

The pinned BOM (`examples/customer-bom.yaml`) moves credential-api to `0.9.0`.

### Operator action

- **None**, unless an installation pins credential-api in its own `components.credential-api.versionRange`: move the pin to 0.9 before managers that send `contentSchema` roll out there.

## \<current\> → \<next\> (connector-manager 0.4: the tools take `organization` and `public`, and `get_info` is gone)

The connector-manager component moves from its 0.2 line to its 0.4 line (giantswarm/giantswarm#39961):

| Component | Before | After |
|---|---|---|
| connector-manager | `>=0.2.0 <0.3.0` | `>=0.4.0 <0.5.0` |

The pinned BOM (`examples/customer-bom.yaml`) moves connector-manager to `0.4.0`. connector-manager 0.3.0 changed its tool API (giantswarm/connector-manager#81), and 0.4.0 adds to it (giantswarm/connector-manager#83):

- Every tool takes `organization` and `public` in place of `namespace`, and refuses a call that still sends `namespace` (MCP `invalid_request`). With `organization` a tool acts in that organization's namespace, or with `public: true` in its public namespace. Without `organization` it acts on the platform's Public connectors: muster's namespace, and `public-agents` after the change-over.
- `get_info` is gone. `governedServers.connector-manager.safe` is now `[list_connectors, get_connector]`.
- A Platform server (an `MCPServer` labelled `agent-platform.giantswarm.io/tool-group`) is not a connector: the tools neither list, show nor write it.
- From 0.4.0, `get_connector` and `list_connectors` give each connector `permissions.updateConnector` and `permissions.deleteConnector`, and `list_connectors` also gives `permissions.createConnectors` for the place the call names. Each value is asked as the caller; a key that is missing is not known. This adds fields only.

With `platformPublicNamespace.changeOver` on and muster serving `public-agents` (a floor of `components.muster.versionRange` at 5.75.0-rc.1 or later), the meta chart derives `connector-manager.namespaces.public: public-agents`: new Public connectors go there, except one that forwards the person's identity, which stays in muster's namespace. There a connector names only a `tenant-credential-*` Secret of `public-agents`, unless its writer may `get` the Secret (the credential-reference rule, unchanged). Connectors already in muster's namespace stay where they are and are still found there. Without the change-over nothing is derived, and new Public connectors stay in muster's namespace.

### Operator action

- **None while `components.connector-manager` is off**, the default.
- **A client that sends `namespace` or calls `get_info` breaks** (from 0.3.0). Take this release first, then move every caller of `x_connector-manager_*` (a workflow, a script, an agent's prompt or skill) to `organization` and `public` in the same change or right after it, and drop its calls of `x_connector-manager_get_info`. Never move a caller before: connector-manager 0.2.x ignores `organization` and `public` and acts in muster's namespace, while 0.3.0 and later refuse `namespace`, so a caller that is not moved yet fails closed. An agent setting that names `x_connector-manager_get_info` (a `Block` or `Ask` entry, a `tool:` selector) matches nothing afterwards: remove it.
- **An own `governedServers.connector-manager.safe` that names `get_info`**: remove the entry. muster counts a safe entry that names no tool of its server (`muster_governance_safe_list_unmatched`).
- **Leave `connector-manager.namespaces.public` unset.** The chart derives it; an own value that differs from the derived one fails the render, also `public-agents` while the change-over is off.
- **To keep the 0.2 tool API for a time**, hold `components.connector-manager.versionRange: ">=0.2.0 <0.3.0"`, only while the change-over is off or muster does not serve `public-agents`: the 0.2 chart's schema refuses the derived `namespaces.public`, and its release then fails.

## \<current\> → \<next\> (the agentgateway controller gets a PodDisruptionBudget; agentgateway chart floor 2.8.25)

The meta chart forwards `controller.podDisruptionBudget` to the agentgateway release: `maxUnavailable: 1`, `unhealthyPodEvictionPolicy: AlwaysAllow`, built from `agentgateway.controller.podDisruptionBudget` (`enabled: true` by default). The packaging chart renders it as the spec of a `policy/v1` PodDisruptionBudget `agentgateway-controller` in the platform namespace, selecting the controller's own labels (with `agentgateway: agentgateway`, which the data-plane pods do not carry). A drain evicts one of the two controller pods at a time, so the data plane always has a controller that serves xDS; a controller pod that is not Ready stays evictable. The default of `components.agentgateway.versionRange` moves to 2.8.25, the first packaging release whose values schema admits keys inside `controller.podDisruptionBudget` (giantswarm/agentgateway#139); through 2.8.24 the schema refuses them and the release fails to render:

| Component | Before | After |
|---|---|---|
| agentgateway | `>=2.8.0 <3.0.0` | `>=2.8.25 <3.0.0` |

The pinned BOM (`examples/customer-bom.yaml`) moves agentgateway to `2.8.25`.

### Operator action

- **None**, unless an installation pins the agentgateway chart below 2.8.25 (its own `components.agentgateway.versionRange`): the render then fails, naming the range. Move the pin to 2.8.25 or later, or set `agentgateway.controller.podDisruptionBudget.enabled: false`.
- **Recognising it worked**: `kubectl -n <release namespace> get pdb agentgateway-controller` shows `MAX UNAVAILABLE 1` and `ALLOWED DISRUPTIONS 1` with both controller pods Ready.
- **A single-node cluster**: a drain of its one node evicts the first controller pod, its replacement cannot schedule on the cordoned node, and the second eviction is refused until the drain times out (the same as the data plane's budget). Set `agentgateway.controller.podDisruptionBudget.enabled: false` there to render no budget.
- **Changing the budget**: `minAvailable` replaces the default `maxUnavailable: 1`; no null is needed. The render refuses `selector` and any other key, both bounds, a value Kubernetes rejects, and a budget that allows no eviction against `agentgateway.controller.replicaCount` (`maxUnavailable: 0`, `minAvailable: 2` of two replicas).

## \<current\> → \<next\> (connector-manager 0.2: helm-mcp-lib's `oauth` layout)

The connector-manager component moves to its 0.2 line:

| Component | Before | After |
|---|---|---|
| connector-manager | `>=0.1.0 <0.2.0` | `>=0.2.0 <0.3.0` |

The pinned BOM (`examples/customer-bom.yaml`) moves connector-manager to `0.2.0`. From 0.2.0 the connector-manager chart takes mcp-oauth's settings in helm-mcp-lib's `oauth` layout (`oauth.authorizationServer.openIDProvider`, `oauth.resourceServer`, `oauth.encryptionKey`), and its schema refuses `oauth.idp`. The meta chart now derives the new layout and no `oauth.idp`: `oauth.resourceServer.authorizationServers` (the issuer) and, where `global.identity` leaves them unset, `oauth.authorizationServer.openIDProvider.issuer` and `.client.id` from muster's login. It derives no CA any more: the connector-manager chart reads `global.identity.ca` itself.

### Operator action

- **None while `components.connector-manager` is off**, the default.
- **An own `connector-manager.oauth.idp` fails the render.** Move it to the new keys: `issuer` to `oauth.authorizationServer.openIDProvider.issuer`, the portal's client of `audiences` to `oauth.authorizationServer.openIDProvider.client.id`, and `caSecret` (`name`, `key`) to `oauth.authorizationServer.openIDProvider.certificateAuthority.secretKeyRef`. Leave out each one that `global.identity` already gives. The chart accepts that client and `global.identity.kubernetes.audiences`; for other audiences, list the issuer in `oauth.resourceServer.trustedIssuers` with every audience.
- **An own `connector-manager.oauth.issuer`** (the server's public base URL, 0.1.x) moves to `connector-manager.oauth.authorizationServer.issuer`: the 0.2.x schema refuses `oauth.issuer`, and the meta chart does not check it.
- **An own `connector-manager.muster.mcpServer.auth.requiredAudiences`** reaches the release unchanged, but the 0.2.x chart no longer adds its entries to the audiences it accepts: it accepts the client (`oauth.authorizationServer.openIDProvider.client.id`, else `global.identity.clientId`) and `global.identity.kubernetes.audiences`, and refuses the render for any other entry. For other audiences, list the issuer in `connector-manager.oauth.resourceServer.trustedIssuers` with every audience.
- **The key of `connector-manager.credentials.apiURL`.** From 0.2.0-rc.10 the connector-manager chart generates its own key (giantswarm/connector-manager#74), and an own `connector-manager.oauth.encryptionKey.secretKeyRef` stands. On an earlier release candidate with `credentials.apiURL`, set `connector-manager.oauth.encryptionKey.secretKeyRef.name` to a Secret with a 32-byte key in the entry `encryption-key`: that chart refuses `credentials.apiURL` without it.
- **The installer of the connector-manager release.** The chart that generates the key reads the Namespace `kube-system` at install (giantswarm/helm-mcp-lib#54), so the identity that installs the release needs read access to Namespaces at cluster scope. The Flux engine's tenant ServiceAccount has cluster-admin. With a `gitops.serviceAccountName` of your own, give it that read, or name the key Secret yourself: the chart then reads nothing at cluster scope.

## \<current\> → \<next\> (the connectors of `public-agents` keep their names)

With `agentPlatformOrganizations.enabled` and a floor of `components.muster.versionRange` at `5.78.0-rc.1` or later on the 5.x line (with `gitops.prereleases: true`, a floor of `5.78.0` also holds), or at `6.0.0-rc.76` or later on the 6.x line, the chart derives muster's `muster.platformNamespaces: [public-agents]` (giantswarm/giantswarm#39884). muster then exposes the tools, prompts and resources of the connectors in `public-agents` without the namespace, with the names they had in muster's namespace: `x_slack_<tool>`, not `x_public-agents_slack_<tool>` (giantswarm/muster#2142, #2143). The server keys keep the namespace: `server:public-agents/<name>` selectors and `muster ... --server public-agents/<name>` do not change. Organization namespaces keep the namespace in their names. A connector of `public-agents` whose names a connector of muster's namespace already exposes reads `Failed`, with the reason, until that one goes. This release raises the default of `components.muster.versionRange` to that floor, muster 5.78.0, the first stable release that takes the key:

| Component | Before | After |
|---|---|---|
| muster | `>=5.76.0 <6.0.0` | `>=5.78.0 <6.0.0` |

The pinned BOM (`examples/customer-bom.yaml`) moves muster to `5.78.0`. With `gitops.prereleases: true` the range admits the release candidates of 5.78.0 and later (`>=5.78.0-0 <6.0.0-0`). An installation with the organizations on and no muster range of its own gets the change with this release; one that holds a range below the floor keeps the namespaced names.

### Operator action

- Before you take this release, or raise the floor: give every agent setting that names a tool of `public-agents` as `x_public-agents_<name>_<tool>` (a `Block` or `Ask` entry, a `tool:` selector, a prompt, a muster preset) the old name `x_<name>_<tool>` beside it, with the same setting, and keep the namespaced name. Search Workflows too. No setting is then without a match on either side of the change.
- Before you take this release, or raise the floor: list the `MCPServer`s of muster's namespace and of `public-agents`. Where a connector of muster's namespace has the same `toolPrefix` (else name) or `family.name` as the `toolPrefix` (else name) of one of `public-agents`, or one is the other followed by `_` and more, the one of `public-agents` reads `Failed` until the other goes.
- To keep the namespaced names for a time, hold `components.muster.versionRange: ">=5.76.0 <6.0.0"`.
- After the change, remove the `x_public-agents_*` names from the settings. Leave `muster.muster.platformNamespaces` unset: the chart derives it, and an own value that differs, any own value below the floor, and any own value with the organizations off fail the render.

## \<current\> → \<next\> (the agentgateway controller pods spread across nodes)

The meta chart forwards a `topologySpreadConstraints` entry to the agentgateway release: `kubernetes.io/hostname`, `maxSkew: 1`, `whenUnsatisfiable: ScheduleAnyway`, selecting the controller's own label `agentgateway: agentgateway` (the data-plane pods share its name and instance labels) and `matchLabelKeys: [pod-template-hash]`. The two controller pods now land on separate nodes where the cluster has room. Their budget is the next section's.

### Operator action

- **None.** The `agentgateway-controller` Deployment rolls once. A single-node cluster still schedules both pods (`ScheduleAnyway`).
- **Recognising it worked**: `kubectl -n <release namespace> get pods -l agentgateway=agentgateway -o wide` lists the two controller pods on two nodes.
- **A multi-zone node pool** spreads across zones too: set `agentgateway.topologySpreadConstraints` to the hostname entry plus one on `topology.kubernetes.io/zone` with the same selector. Only where every node carries the zone label: a pod's own spread constraints ignore, in scoring, every node that lacks one of their keys, so on nodes without it the node spread is lost as well.

## \<current\> → \<next\> (remove `governanceExempt` from chart values)

Remove `governanceExempt` from any installation overrides before upgrading.
The key was used by chart tests. Configure connector tool approval through
`MCPServer.spec.approval` and agent governance through `governedServers`.

## \<current\> → \<next\> (muster 5.75.0 by default: muster serves `public-agents`)

The default of `components.muster.versionRange` moves to muster 5.75.0, the first stable release that takes a list of namespace selectors (giantswarm/giantswarm#39882):

| Component | Before | After |
|---|---|---|
| muster | `>=5.71.0 <6.0.0` | `>=5.75.0 <6.0.0` |

The pinned BOM (`examples/customer-bom.yaml`) moves muster to `5.75.0`. With `gitops.prereleases: true` the range admits the release candidates of 5.75.0 and later (`>=5.75.0-0 <6.0.0-0`), so an installation that runs a later release candidate keeps it.

On an installation with `agentPlatformOrganizations.enabled` and no muster range of its own, this release turns on what "muster serves the connectors of `public-agents`" below describes: muster serves the `MCPServer`s of `public-agents`, by the derived `muster.mcpServerNamespaceSelectors`. With `platformPublicNamespace.changeOver` on as well, muster's `mcpserver-editor` in muster's namespace binds `muster.rbac.mcpServerEditor.subjects` only: members of `tenants.platformTeam` who are not in those subjects can no longer write `MCPServer`s in muster's namespace, only in `public-agents`. The render fails while `muster.rbac.mcpServerEditor.subjects` names a subject of `tenants.platformTeam`. With the organizations off, only the muster version moves. An installation that holds its own muster range below `5.75.0` keeps today's behavior until it moves its range.

### Operator action

- Before you take this release with the organizations and `platformPublicNamespace.changeOver` on: remove every subject of `tenants.platformTeam` from `muster.rbac.mcpServerEditor.subjects`, and move the platform team's connectors from muster's namespace to `public-agents` (see the operator action of the next section).
- Leave `muster.muster.mcpServerNamespaceSelector` and `mcpServerNamespaceSelectors` unset with the organizations on: from this floor an own single selector, or a list that differs, fails the render.
- To keep the old behavior for a time, hold `components.muster.versionRange: ">=5.71.0 <6.0.0"`.

## \<current\> → \<next\> (the run by hand of a connector move to `public-agents`)

With `agentManager.migration.connectorMove.movedConnectors` set, the connectivity chart renders two suspended CronJobs in the kagent namespace that only a person starts (giantswarm/giantswarm#39880): `agent-platform-connectivity-moved-connectors-dry-run` runs `agent-manager migrate --dry-run`, and `agent-platform-connectivity-moved-connectors` runs `agent-manager migrate`, which writes. Both pass the moved connectors as `--moved-connectors` and `agentManager.migration.connectorMove.organizationNamespaces` as `--organization-namespaces` (`none` when the list is empty), with the main migrate run's flags: the default and managed namespaces, the agent chart's URL and range, the GitOps namespaces, the Harness, the skills credential and the skill-manager. The start hook never starts them, and the main migrate run never carries the input, so setting or changing it starts no run with it (an upgrade can start the main run, as every upgrade can, and that run renames nothing). The runs write their own report, the ConfigMap `agent-manager-moved-connectors-report` (`--report-configmap`), never the cut-over's `agent-manager-migrate-report`. While the input names organization namespaces, the migration's ClusterRole `agent-platform-connectivity-agent-manager-migrate-crds` gets the cut-over's writes (update HelmReleases, create ConfigMaps, get and update the move's report), `agent-platform-organization-migrate-scope` holds them to the named namespaces, to `spec.values` and to the report, and the run may read the Kustomizations of `agentPlatformOrganizations.fluxNamespace`. No object of the move renders in an organization namespace. Nothing of it renders while `movedConnectors` is empty.

### Operator action

- None until the installation moves connectors from muster's namespace to `public-agents`. The order of the move (order A), its gate and the fixes by hand of each release are in the plan: [Moving the connectors](https://github.com/giantswarm/bumblebee-plans/blob/main/platform-public-namespace/PRD.md).
- The runs' agent-manager is `agentManager.migration.image.tag`, the floor of `components.agent-manager.versionRange`. It needs `--moved-connectors`: 4.4.0-rc.1 or later on 4.x, 5.0.0-rc.16 or later on 5.x. With an earlier release the render fails while the input is set. Raise the floor, or set the tag, in a change of its own first: that starts the main run once, without the moved connectors.
- Set `agentManager.migration.connectorMove.movedConnectors` to the moved connectors, each `<name>`, or `<name>=<toolPrefix>` where the connector's `spec.toolPrefix` is not its name.
- Where muster's release gets `platformNamespaces: [public-agents]` (the organizations on, muster 5.78.0-rc.1 or later on 5.x, 6.0.0-rc.76 or later on 6.x), muster keeps the tool names of the servers in `public-agents`, so the move renames no tool. The meta chart then passes the same list to both runs as `--platform-namespaces=public-agents` (giantswarm/agent-platform#1696): they rename only the `server:` selectors, keep every `tool:` selector, and do not refuse a release for one. The runs need agent-manager 4.10.0-rc.1 or later on 4.x, 5.0.0-rc.37 or later on 5.x, else the connectivity release fails to render while `movedConnectors` is set; raise the floor or set `agentManager.migration.image.tag` first, as above. Leave `agentManager.migration.connectorMove.platformNamespaces` unset: an own value fails the meta render. Where muster's release gets no `platformNamespaces`, the runs get no `--platform-namespaces`.
- Set `agentManager.migration.connectorMove.organizationNamespaces` to the organization namespaces whose releases the runs read and write. The chart cannot list the Organizations, and `--organization-namespaces auto` reads them only on the 2.x -> 3.x path (giantswarm/agent-manager#634). An empty list means none. `kubectl get namespaces -l agent-platform.giantswarm.io/organization` lists them. A name that is not an organization namespace, or that does not exist, fails no upgrade. A namespace that does not exist, or holds no agent release, reads as empty. A namespace without the organization label is still read, and the dry run reports its releases, but the writing run fails on that namespace's writes alone and writes the others.
- Name organization namespaces on the agent chart 3.x line only. On the 2.x line migrate also lists the AgentTemplates of each organization namespace, which these rights do not give, so the render fails while the list is set. There the dry run reports no organization release. Before the move, read the organization releases. Beside each `server:<name>` entry of a moved connector with `Block` or `Ask`, add `server:public-agents/<name>` with the same setting, and keep the old entry. Do not rename an entry before the move: the new name matches nothing until the move. After the move, rename each plain `server:<name>` entry by hand, and remove the old `Block` and `Ask` entries in step 3 of the move. Or first move the line to 3.x. A plain `server:<name>` entry that nobody renames matches nothing after the move, and the agent loses those tools until a person renames it.
- The runs write their report as the ConfigMap `agent-manager-moved-connectors-report` in each namespace they read (the dry run writes none). agent-platform-operator never reads it: it reads only `agent-manager-migrate-report` (its `agentChart.migrationReport`) for the ready mark before it moves an organization's chart source. A move run never sets or removes that mark. The meta chart fails the render while `movedConnectors` is set and `agent-platform-operator.agentChart.migrationReport` names the move's report. The meta chart is the only chart that sees both values: a connectivity release rendered alone, or an operator configured outside the meta chart, is not checked.
- Start a run only after the upgrade that sets the input has applied. While the runs name organization namespaces, each run first asks for a server-side dry run of a ConfigMap of another name in the kagent namespace, which `agent-platform-organization-migrate-scope` refuses. If the API server admits it, the policy is not in force yet: the run stops and writes nothing. Start it again a minute later. The probe asks one API server; on a control plane with several, another can load the policy later, so start the first run a minute after the upgrade. If the upgrade that sets the input fails, the ClusterRole can have the writes while the policy is absent: repair the upgrade, or unset `organizationNamespaces`, before you start a migrate run.
- Start each run by hand: `kubectl -n <kagent namespace> create job --from=cronjob/<CronJob> <job name>`, then read its report with `kubectl -n <kagent namespace> logs job/<job name>`. Around the move:
  1. Before the move, run the dry run. It writes nothing, and it reports the diffs and the releases it refuses (a `tool:` selector of a moved connector). Step 1 of the move works from that report.
  2. Between step 1 and the move, start no writing run: it would rename `server:<name>` and drop it as a duplicate of its copy `server:public-agents/<name>`, and the setting would then match nothing until the move.
  3. After the move, run the writing run: it renames the managed releases with no reported selector.
  4. After step 3 of the move (the old names removed), run the writing run again: it renames the rest.
  5. Run it once more: it changes nothing.
  6. Unset `movedConnectors` and `organizationNamespaces`: the two CronJobs, the writes in the organization namespaces and, outside a cut-over, the policy go.
- A release that git owns is never written: its report gives the diff, and its owner applies it in git.
- Exceptions do not cross the move. An `Allow` that a connector admin gives on a tool, through agent-manager's `set_agent_approval`, drops when the release changes past agent-manager, from step 1 on (the writing run's rename too). Read them before step 1 with `list_approval_grants`. The connector admins give them again after the writing run of the release, after step 3 for a release with a reported selector.

## \<current\> → \<next\> (muster serves the connectors of `public-agents`)

With `agentPlatformOrganizations.enabled` and a floor of `components.muster.versionRange` at `5.75.0-rc.1` or later, muster serves the `MCPServer`s of the platform public namespace `public-agents` beside the organization namespaces (giantswarm/giantswarm#39882). The chart then derives muster's list `muster.mcpServerNamespaceSelectors` (the organization label, and `public-agents` by its name) in place of the single `muster.mcpServerNamespaceSelector`, and the connectivity chart binds muster's ServiceAccount to `muster-secret-reader` in `public-agents` (the RoleBinding `agent-platform:muster-secret-reader`, with the organizations and muster on, at every muster floor), so muster reads the key a connector there names. muster calls those connectors through its outbound guard and refuses identity fields on them (`family`, `auth.forwardToken`, `auth.forwardIdentity`, `auth.tokenExchange`, `auth.requiredAudiences`, `auth.type: sigv4`), as in an organization namespace. With `platformPublicNamespace.changeOver` on as well, muster's own namespace closes to the platform team: `tenants.platformTeam` is no longer added to muster's mcpserver-editor binding (it keeps workflow-editor, and `agent-platform:admin` in `public-agents`), and the render fails while `muster.rbac.mcpServerEditor.subjects` names one of its subjects. Below that floor nothing changes but the binding, and connectors stay in muster's namespace. The chart's default range is at that floor from the release above.

### Operator action

- To serve connectors from `public-agents` before the release above, hold `components.muster.versionRange: ">=5.75.0-rc.1 <6.0.0-0"` (with `gitops.prereleases: true`, a floor of `5.75.0` also holds). Leave `muster.muster.mcpServerNamespaceSelector` and `mcpServerNamespaceSelectors` unset: the chart derives the list, and an own single selector, or a list that differs, fails the render.
- Move the platform team's connectors from muster's namespace to `public-agents`. Write them there as `MCPServer` objects (GitOps or kubectl): connector-manager does not move a connector. With `platformPublicNamespace.changeOver` on, connector-manager 0.3.0 or later writes new Public connectors in `public-agents` (the derived `connector-manager.namespaces.public`), and its tools without `organization` find and change the moved ones there. With the change-over off (muster can serve `public-agents` from 5.75.0-rc.1 also then), a moved connector is outside connector-manager's tools and its name check: change such connectors with GitOps or kubectl, or move them together with the change-over. A connector that sets an identity field stays in muster's namespace, written by the admin groups.
- With `platformPublicNamespace.changeOver`: remove every subject of `tenants.platformTeam` from `muster.rbac.mcpServerEditor.subjects` before you raise the floor; the render names one that is left.

## \<current\> → \<next\> (the connector admins administer `public-agents`)

With `agentPlatformOrganizations.enabled`, the connectivity chart binds `agent-platform:admin` in the platform public namespace `public-agents` for the subjects of muster's mcpserver-editor binding: `muster.rbac.mcpServerEditor.subjects` with `tenants.platformTeam` appended (giantswarm/giantswarm#39879). They manage the members, models, egress policies and `tenant-credential-*` credentials of the shared agents there, and read none of its Secrets. New admission policies hold what such a writer without `get` on Secrets writes in `public-agents`; cluster-admins, Flux, the agents' Helm ServiceAccount, agent-manager (its skills credential) and workspace-manager (its sync credentials) write as before. The credential-reference rule of the kagent namespace and `public-agents` now also holds muster's `MCPServer`s while muster is on. muster serves the `MCPServer`s of `public-agents` only from muster 5.75.0-rc.1 (see "muster serves the connectors of `public-agents`" above; the chart's default range is at muster 5.75.0 from "muster 5.75.0 by default" above): keep the connectors in muster's namespace below that floor.

### Operator action

- Check `muster.rbac.mcpServerEditor.subjects` and `tenants.platformTeam`: everyone in them becomes an admin of `public-agents`. Nothing changes with the organizations off.
- Do not set `agentPlatformOrganizations.platformPublicAdmins`: the chart derives it, and an own value fails the render.
- With `components.muster.inKagentNamespace`, or another muster in the kagent namespace: a writer of an `MCPServer` there must now be allowed `get` on each Secret it names in `headersFrom` or a `clientCredentialsSecretRef` (Helm, Flux and cluster-admins are), and every writer names at most two of them.

## \<current\> → \<next\> (stable component releases only)

A stable meta chart release now selects stable component releases only (giantswarm/agent-platform#1584). The default ranges that admitted release candidates move to the stable release of the same line, and every `-0` leaves their ceilings:

| Component | Before | After |
|---|---|---|
| kagent, kagent-crds | `>=1.34.0-rc.4 <1.35.0-0` | `>=1.34.0 <1.35.0` |
| mcp-kubernetes | `>=1.16.0-rc.1 <2.0.0-0` | `>=1.16.0 <2.0.0` |
| vm-manager | `>=0.30.0-rc.23 <0.31.0-0` | `>=0.30.0 <0.31.0` |
| muster | `>=5.71.0 <6.0.0-0` | `>=5.71.0 <6.0.0` |
| agent-platform-operator, credential-api | `>=0.8.0 <0.9.0-0` | `>=0.8.0 <0.9.0` |
| skill-manager | `>=0.5.0 <0.6.0-0` | `>=0.5.0 <0.6.0` |
| toolchain-manager | `>=0.6.0 <0.7.0-0` | `>=0.6.0 <0.7.0` |
| workspace-manager | `>=0.17.0 <0.18.0-0` | `>=0.17.0 <0.18.0` |

(A later release moves muster's default to `>=5.75.0 <6.0.0`: see "muster 5.75.0 by default: muster serves `public-agents`" above.)

An installation on the defaults moves to the newest stable release in each range and stops following those components' release candidates. `gitops.prereleases: true` still opts an installation into them.

### Operator action

- An installation that pins the BOM: move `kagent` and `kagent-crds` to `1.34.0`, `mcp-kubernetes` to `1.16.0` and `vm-manager` to `0.30.0`, or later stable releases of their lines.
- An installation that set one of these ranges itself keeps it; one with an rc floor or a `-0` bound keeps following release candidates.

## \<current\> → \<next\> (klaus-gateway runs two replicas on the shared stores)

klaus-gateway's range floor is 4.23.0, the first release that runs several Slack replicas (giantswarm/klaus-gateway#651). Where the gateway runs Slack on `klausGateway.routing.store: valkey` with `klausGateway.obo.store: secret`, and no `klausGateway.obo.persistence` claim, the chart now sets `klausGateway.replicaCount: 2`, and the klaus-gateway chart rolls the pods with RollingUpdate instead of Recreate. A rollout or a node drain then keeps one gateway up. Any other store keeps one replica with Recreate.

### Operator action

- Nothing on an installation that uses `klaus-gateway:*` keys through the platform Valkey's default user, which the chart wires. A Valkey user scoped to prefixes needs `klaus-gateway:elicitation:*` and `klaus-gateway:lock:*` besides `route:`, `review:` and `dedup:`, with `GET`, `SET`, `DEL`, `EVAL`, `EVALSHA` and `PEXPIREAT`.
- To keep one replica, set `klausGateway.replicaCount: 1`.
- Deployments with more than one gateway replica carry `downscaler/exclude: "true"`, so scheduled downscaling preserves their availability.

## \<current\> → \<next\> (the one-time copy from `muster-valkey` is dropped)

The platform Valkey no longer copies data from the PVC `muster-valkey`: the init container `copy-from-muster-valkey`, its read-only volume, its required anti-affinity and `valkey.copyFromMusterValkey` are gone (giantswarm/giantswarm#39636). The Valkey pod rolls once.

### Operator action

- The installation must have run the rename release (4.194.0) first, so its data is already in the PVC `valkey`. Check it: `kubectl -n <namespace> logs deploy/valkey -c copy-from-muster-valkey` before upgrading names the copy, or `get pvc valkey` exists and Valkey reports its keys loaded.
- After the upgrade, delete the PVC `muster-valkey`, which nothing mounts any more: `kubectl -n <namespace> delete pvc muster-valkey`. Its `helm.sh/resource-policy: keep` kept it out of Helm's hands.
- An installation that set `valkey.copyFromMusterValkey` drops it; the key is ignored.

## \<current\> → \<next\> (model-manager 2.0 uses the shared MCP chart)

The platform selects model-manager 2.x. model-manager renders its network policy through helm-mcp-lib; `modelManager.networkPolicy` still supplies the platform destinations and additional peers. Connectivity retains its existing policies to keep running pods protected while the releases reconcile independently. Their grants remain additive, so stricter native ingress and egress, including collector-only metrics, take full effect after the staged cleanup. The removal is tracked in giantswarm/giantswarm#39788 and requires upgrade and rollback proof with the new policy active in both flavors.

### Operator action

- Move `model-manager.serviceMonitor` to `model-manager.observability.metrics.serviceMonitor`. Remove `model-manager.mcp.enabled` and `model-manager.oauth.downstream`; MCP is always on and OAuth Kubernetes writes use the caller.
- Replace deprecated OAuth keys with `oauth.authorizationServer` and `oauth.resourceServer`, following [model-manager's upgrade guide](https://github.com/giantswarm/model-manager/blob/main/UPGRADE.md). Use native `model-manager.networkPolicy` or `model-manager.ciliumNetworkPolicy` rules for component policy overrides.
- Backend discovery keeps a namespace-scoped ServiceAccount ConfigMap read role. Registration requires the caller's ConfigMap write permissions. Organization isolation is tracked in giantswarm/giantswarm#39787.

## \<current\> → \<next\> (the platform Valkey is renamed to `valkey`)

The platform Valkey's Deployment, Service, PVC and PodDisruptionBudget are now named `valkey` instead of `muster-valkey` (giantswarm/giantswarm#39636). muster, klaus-gateway, mcp-kubernetes and credential-api reach it at `valkey`; network policies select it by its pod labels, which do not change.

The upgrade creates the PVC `valkey`. While the PVC `muster-valkey` exists, the new pod mounts it read-only and the init container `copy-from-muster-valkey` copies its data once (`valkey.copyFromMusterValkey: auto`). A required anti-affinity keeps the new pod off the old pod's node, so the volume moves only after the old pod stopped and wrote its last data. Valkey and its clients are down for a few minutes during the upgrade; stored grants and sessions are kept.

### Operator action

- The installation must run the release that keeps the `muster-valkey` PVC (`helm.sh/resource-policy: keep`, the section below) first. Check it: `kubectl -n <namespace> get pvc muster-valkey -o jsonpath='{.metadata.annotations}'`.
- An installation that renders the meta chart for another cluster (`gitops.target`) sets `valkey.copyFromMusterValkey: true`: the lookup there reads the wrong cluster.
- An installation that sets `valkey.valkey.affinity.podAntiAffinity` drops it for this upgrade; the render refuses it beside the copy.
- Afterwards the PVC `muster-valkey` stays, unmanaged. A later release drops the copy, and the PVC is deleted by hand then.

## \<current\> → \<next\> (the platform Valkey stops evicting and keeps its volume)

The platform Valkey (`muster-valkey`) now runs with `maxmemory-policy noeviction` instead of `volatile-lru`, and its PVC carries `helm.sh/resource-policy: keep` (`valkey.valkey.dataStorage.keepPvc: true`). It holds grants a person gives once (giantswarm/giantswarm#39403), which an eviction would drop. At its `maxmemory`, Valkey now refuses writes: sign-ins and new grants fail until memory is freed, where before people were signed out. `AgentPlatformValkeyMemoryHigh` still fires on the same ratio. Keys still expire at their TTL.

This release is the first step of renaming the platform Valkey to `valkey` (giantswarm/giantswarm#39636). The rename release creates a new PVC and copies the data from the `muster-valkey` PVC, which only the keep annotation protects from deletion.

### Operator action

- Every installation must run this release before it takes the release that renames the platform Valkey.
- An installation that sets its own `valkey.valkey.valkeyConfig` keeps its own policy (the fragment replaces the default whole). Change it to `noeviction` to keep grants.

## \<current\> → \<next\> (the default agent's entry refuses `inPlatformNamespace: false`)

Since the section below, `inKagentNamespace: false` no longer moves the default agent; `inPlatformNamespace: false` still did, to the entry's `targetNamespace` or the platform's namespace, away from the values that name it. The render now fails when `components.default-agent.inPlatformNamespace` is anything but `true`: `false`, or `null` (which removes the default), with or without a `targetNamespace`, with the change-over on or off, and with the default agent on or off (giantswarm/agent-platform#1592). The default agent always lives in the kagent namespace, or in `public-agents` after the change-over.

### Operator action

- None, unless the installation sets `components.default-agent.inPlatformNamespace`. Remove it, and the entry's `targetNamespace`, which the default agent does not read. If it was `false`, Flux then uninstalls the default agent's release in its earlier namespace and installs it in the kagent namespace, or in `public-agents` after the change-over; the conversations with it do not move.

## \<current\> → \<next\> (the default agent installs where the platform's agents live)

The default agent (`components.default-agent`) installs into the kagent namespace, and into `public-agents` after the change-over (`platformPublicNamespace.changeOver`, below), whatever its entry's `inKagentNamespace` and `targetNamespace` say: `inKagentNamespace: false`, with or without a `targetNamespace`, no longer places it elsewhere (giantswarm/agent-platform#1574). The values that name it, klaus-gateway's derived `a2a.defaultAgent`, its tool approval entry and the portal's meta agents, name the same namespace.

### Operator action

- None, unless the installation sets `components.default-agent.inKagentNamespace: false`. Flux then uninstalls the default agent's release in its earlier namespace (the entry's `targetNamespace`, else the platform's namespace) and installs it in the kagent namespace, or in `public-agents` after the change-over; the conversations with it do not move. Remove `inKagentNamespace` and `targetNamespace` from the entry.

## \<current\> → \<next\> (agent-manager migrate reads the Kustomizations of its releases)

While the migrate run renders, the connectivity chart now binds its ServiceAccount to the Role `<chart>-agent-manager-migrate-flux-reader` in each namespace of `agentManager.migration.gitopsNamespaces` and, while the run reads the organization namespaces (the 3.x preflight or the 3.x cut-over, not with a remote target), in `agentPlatformOrganizations.fluxNamespace`: `get` on Kustomizations and on GitRepositories, and nothing else (giantswarm/giantswarm#39600). From the agent-manager release of giantswarm/agent-manager#546 (4.2.0-rc.16 and later), `agent-manager migrate` holds a release or chart source as GitOps-owned only where the Kustomization that its Flux labels name lists it in its inventory, and leaves labels it may not confirm unwritten. Without this right every labelled release and source would stay unwritten. The run's image is the floor of `components.agent-manager.versionRange` (`4.1.6` in this release), which counts the labels alone and does not use the right: the right takes effect from the chart release that raises that floor, or `agentManager.migration.image.tag`, to a release with #546. That image change starts a new run; this right alone starts none.

### Operator action

- None where the Flux Kustomizations that apply the GitOps-owned agents live in a namespace of `agentManager.migration.gitopsNamespaces`, with their GitRepository (the fleet: `flux-giantswarm`). Where they live elsewhere, the run may not read them and leaves those releases unwritten, with the cause in its report.

## \<current\> → \<next\> (organizations: agent-manager reads an organization's Kustomization)

With `agentPlatformOrganizations.enabled`, agent-manager on and `agentPlatformOrganizations.fluxNamespace` set (not with a remote target), the connectivity chart now renders the Role and the RoleBinding `agent-manager-kustomization-reader` in the Flux namespace: `get` on Kustomizations for agent-manager's ServiceAccount, and nothing else (giantswarm/giantswarm#39600). agent-manager reads an organization's own Kustomization with it for a member who may not, so the inventory rule of commit mode holds for the organization's editors too. agent-manager uses it from the release of giantswarm/agent-manager#544; an earlier release does not. People get no new right.

### Operator action

- None, unless `agent-manager.serviceAccount.create` is `false` without `agent-manager.serviceAccount.name`: with the values above the render now fails, as it does with tool approval on. Name agent-manager's ServiceAccount.

## \<current\> → \<next\> (organizations: the change-over to `public-agents`, off by default)

`platformPublicNamespace.changeOver` (default `false`) makes the platform public namespace `public-agents` the platform's shared place: the namespace of the agents the platform offers to every person, of their models and keys, of the default agent and of every person's binding (giantswarm/giantswarm#39703). While it is `false` nothing changes. A later major release makes it the default and removes the value. With it `true`:

- The default agent installs into `public-agents`. Flux uninstalls its release in the kagent namespace, and kagent deletes that Agent's Sessions within its sweep interval (one minute by default): the conversations with it do not move.
- agent-manager's default namespace (`kagent.namespace`: where its installation models, the default-model follower and an agent created without a namespace live) is `public-agents`, and so are its managed namespaces (the kagent namespace is no longer one) and its tool approval entries of the default agent (`muster.toolApproval.platformReleases`, `platformAgents`). agent-manager migrate's default namespace (`KAGENT_NAMESPACE`) follows.
- kagent's `authorization.includeNamespaces` is `public-agents` (an own list stays, with `public-agents` added).
- klaus-gateway's `a2a.namespace` is `public-agents`: a bare agent name, a bare `klausGateway.a2a.defaultAgent` and a Slack thread's agent resolve there. The derived `a2a.defaultAgent` is `public-agents/default-agent`. A thread continues on the agent of the same name in `public-agents`, without its history; a qualified `kagent/<name>` no longer resolves.
- The portal's meta agents are `<installation>/public-agents/default-agent`.
- model-manager's `kagent.namespace` (the ModelConfigs of served models), and workspace-manager's `workspaces.namespace` and `grant.agentNamespace`, are `public-agents`.
- The workers' PodDisruptionBudget and the RemoteMCPServers of `kagent.remoteMcpServers` render in `public-agents`.
- Every person (`tenants.platform.users`) is bound in `public-agents` to `agent-platform:platform-user` (RoleBinding `agent-platform:everyone`; a ServiceAccount without a namespace is the kagent namespace's, as before). The kagent namespace keeps no binding for people: neither `agent-platform:platform-user` nor `agent-platform:editor`. The editors keep `agent-platform:editor` in `public-agents`.
- The kagent namespace's WorkerPool runs 0 workers, whatever `kagent.substrateWorkerPool.replicas` says: after the change-over that count has no effect. The platform's agents run on agent-platform-operator's copy of the pool in `public-agents`, with `platformPublicNamespace.workers.replicas` workers (default 4) while the namespace holds a ModelConfig and an Agent or a session.

The render fails with the value on and the organizations off (there is no `public-agents`), and with an agent-platform-operator range whose floor is below 0.7.0-rc.2 (that operator keeps no Harness and no WorkerPool copy in `public-agents`).

### Operator action

- None while the value stays `false`.
- Turn it on in the same git change that moves the installation's own objects into `public-agents`:
  - its agents, at least every agent that `klausGateway.a2a.defaultAgent` and `backstage.metaAgents` name. Check this before the change-over: a name left free in `public-agents` can be taken by an editor there and become Slack's default agent or a portal meta agent for every person;
  - its models: the ModelConfigs and their key Secrets. The model `defaultAgent.modelConfig` names must exist in `public-agents`;
  - the Secrets that `kagent.remoteMcpServers[].tokenSecret` names.
- In the same change, point every own value that names an agent in the kagent namespace at `public-agents`: each `backstage.metaAgents.<role>` (`<installation>/kagent/<name>` becomes `<installation>/public-agents/<name>`), a portal's own `agentPlatform.metaAgents`, and a qualified `klausGateway.a2a.defaultAgent` (`kagent/<name>`). The chart moves only the values it derives; after the change-over people have no role in the kagent namespace, so a portal role or Slack's default left there fails for every person.
- agent-manager migrate writes its report, the ConfigMap `agent-manager-migrate-report`, in its default namespace, `public-agents` after the change-over, and in each further managed namespace; the one in the kagent namespace keeps the last report from before the change-over.
- Delete the Workspaces of the kagent namespace before the change-over: they do not move, and people create them again in `public-agents`.
- Remove an own `kagent.substrateWorkerPool.replicas` (shared-configs pins 4): it has no effect after the change-over. Set the worker count of the platform's agents with `platformPublicNamespace.workers.replicas`.
- Leave `agent-manager.kagent.namespace` and `model-manager.kagent.namespace` at their default (`kagent`) or unset, and `klausGateway.a2a.namespace`, `workspace-manager.workspaces.namespace` and `workspace-manager.grant.agentNamespace` unset: the chart sets them, and another own value fails the render.
- Tell the installation's people that conversations with the default agent and the other moved agents do not move.

## \<current\> → \<next\> (organizations: the platform public namespace `public-agents`)

With `agentPlatformOrganizations.enabled`, the chart makes the namespace `public-agents`, a fixed name, where the platform's editors (`tenants.platform.editors`, `tenants.platformTeam`) prepare the agents the platform will offer to every person (giantswarm/giantswarm#39702). Nobody else is bound there, so people see no change: every person is bound there only from the change-over (`platformPublicNamespace.changeOver`, `false`, the section above). The HelmRelease lock, the credential-reference rule and the `llm` listener's routing hold it as they hold the kagent namespace. agent-platform-operator keeps there copies of the kagent namespace's Harnesses and WorkerPool, the workers' network policies and the agent chart's source; its workers run while the namespace holds a ModelConfig and an Agent or a session (`platformPublicNamespace.workers.replicas`, default 4). kagent, agent-manager, agent-manager migrate and Substrate's credential provider serve it beside the kagent namespace; the credential provider's Secret readers are bound there. Nothing changes with the organizations off.

### Operator action

- None, unless a namespace `public-agents` exists already: Helm cannot adopt it, and the upgrade fails. Delete it, or move what it holds, before this release.
- An installation with its own `components.agent-platform-operator.versionRange` below 0.7.0-rc.2 gets no `platformPublicNamespace` forwarded (the earlier chart's schema refuses it), and its operator keeps nothing in `public-agents`: the namespace and its bindings still render.
- Leave `agent-platform-operator.platformPublicNamespace` unset: an own value that differs from what the chart derives fails the render. Set the worker count with `platformPublicNamespace.workers.replicas`.

## \<current\> → \<next\> (organizations: agent-manager reads an agent's release for tool approval, agent-manager 4.1.6)

With tool approval on, agent-manager reads the HelmRelease of an agent before it starts a Session, because the release holds the agent's Allow, Ask and Block settings. In an organization namespace a member with `agent-platform:user` only, or an A2A caller, may not read the release, so the start failed (giantswarm/giantswarm#39706). With `agentPlatformOrganizations.enabled`, agent-manager on with tool approval and its range floor at 4.1.6 or later, agent-platform-operator now binds agent-manager's ServiceAccount in every organization namespace to the ClusterRole `agent-manager-helmrelease-reader`, which has only `get` on HelmReleases. People get no new right. The default range of `components.agent-manager` is `>=4.1.6 <5.0.0`: agent-manager 4.1.6 refuses the start when no reader may read the agent's `RemoteMCPServer`, where an earlier release started it without that check.

### Operator action

- None on the default range. The connectivity release rolls before the operator's, so the policies admit the binding before the operator writes it.
- An own `components.agent-manager.versionRange` with a floor below 4.1.6 keeps the binding off: such members cannot start a Session on the organization's agents until the floor moves.
- `agent-manager.serviceAccount.create: false` without `agent-manager.serviceAccount.name` fails the render with the organizations on, also with your own `muster.rbac.approvalBinder.subjects`: name agent-manager's ServiceAccount.
- With a remote target (`gitops.target.kubeConfig`) the binding stays off.

## \<current\> → \<next\> (agent-platform-operator 0.7: every organization's public namespace)

`components.agent-platform-operator.versionRange` selects `>=0.7.0 <0.8.0`. With `agentPlatformOrganizations.enabled`, agent-platform-operator 0.7 keeps, for every `Organization` with the Agent Platform enabled, the public namespace `public-agents-<name>` beside `agents-<name>`, with no switch: the admins' binding, the Harness and WorkerPool copies, the RoleBinding `agent-platform:everyone` to `agent-platform:platform-user`, and in commit mode a second Flux Kustomization for `<fluxPathPrefix><name>/public` (giantswarm/agent-platform-operator#83). The chart forwards the operator its "everyone" (`publicNamespace.everyone`): every subject of `tenants.platform.users`, an OIDC group too, so every person on the installation runs a public namespace's agents (giantswarm/giantswarm#39702). An empty `tenants.platform.users` forwards nothing, and nobody but the admins reaches a public namespace.

### Operator action

- In commit mode (`agentPlatformOrganizations.fluxNamespace` set): before this release, give every organization's path `<fluxPathPrefix><name>` a subdirectory `public` with a `kustomization.yaml`, and keep `public` out of the path's own `kustomization.yaml`. Without it, the public namespace's Kustomization fails, and with an organization path that has no `kustomization.yaml` of its own the private Kustomization also applies the public files.
- An installation that pins the BOM: move `agent-platform-operator` to `0.7.0`.
- An installation with its own `components.agent-platform-operator.versionRange` below 0.7.0 (`>=0.6.0 <0.7.0`) stays on 0.6, which keeps no public namespace, and gets nothing forwarded: the 0.6 chart's schema refuses `publicNamespace`. Remove the pin to take 0.7.
- Leave `agent-platform-operator.publicNamespace.everyone` unset: an own value that differs from what the chart derives fails the render.

## \<current\> → \<next\> (organizations: admission for the public namespaces)

With `agentPlatformOrganizations.enabled`, the chart admits each organization's public namespace `public-agents-<name>`, which the agent-platform-operator release of giantswarm/giantswarm#39495 creates (giantswarm/giantswarm#39641); the section above forwards that operator its "everyone". Only the operator creates a namespace named `public-agents-*` and sets the label `agent-platform.giantswarm.io/space`. An `Organization` whose Agent Platform is turned on has a name of at most 49 characters (56 before). The installation's "everyone" (`tenants.platform.users`, `system:authenticated` by default) keeps its `system:` subjects out of organization namespaces, with one exception: the operator's RoleBinding `agent-platform:everyone` in a public namespace. An OIDC group in `tenants.platform.users` stays an ordinary group: admins, member bindings and an organization's files in git may bind it, as before.

### Operator action

- None. An organization enabled before with a name of 50 to 56 characters keeps its private namespace; the operator release of giantswarm/giantswarm#39495 gives it no public namespace.

## \<current\> → \<next\> (organization admins write connectors, muster 5.68.0-rc.1)

In an organization namespace `agent-platform:admin` now writes muster's `MCPServer`s, and the organizations' Flux role (`agent-platform:organization-flux`) applies them. `agent-platform:editor` still only reads them. muster calls such a connector through its outbound guard, which needs muster `5.68.0-rc.1` (giantswarm/muster#1996, #2002), so the default range is `>=5.68.0-rc.1 <6.0.0-0`.

### Operator action

- With `agentPlatformOrganizations.enabled`, a `components.muster.versionRange` whose floor is below `5.68.0-rc.1` fails the render. A pinned BOM moves muster to the pin in `examples/customer-bom.yaml`.
- **Upgrade muster first.** The render checks the range, not the muster that runs: the connectivity release can apply the new grants while the old muster is still Ready. With organizations on, move muster on its own first (a pinned BOM: `components.muster.versionRange: "5.68.0-rc.1"` on the current release; the default range: the muster release resolves it at its next source interval) and wait until every muster pod runs it. A Ready HelmRelease is not enough: with `components.muster.disableWait` (or a remote target) Helm does not wait for the rollout, and old pods keep serving while new ones are Pending. Check both:
  - `kubectl -n <muster namespace> rollout status deployment/<muster.fullnameOverride>` ends with `successfully rolled out`;
  - `kubectl -n <muster namespace> get pods -l app.kubernetes.io/name=muster -o jsonpath='{range .items[*]}{.metadata.name} {.spec.containers[0].image}{"\n"}{end}'` lists only images tagged `5.68.0-rc.1` or later, and no other muster pod exists.

  Then take this release.
- muster now refuses an organization connector at a private or in-cluster address unless its hostname is in `muster.muster.outbound.privateHosts`, and sends it through `muster.muster.outbound.proxy` where one is set (muster's `docs/operations/outbound.md`). Organization users sign in to their connectors once again after the upgrade.

## \<current\> → \<next\> (kagent token audiences)

The kagent and kagent-crds ranges select `>=1.34.0-rc.4 <1.35.0-0`, including reserved MCP metadata validation. The controller requires an explicit audience on people's tokens. The platform preserves `kagent.controller.auth.audiences`, otherwise uses the controller route's configured audience list, otherwise derives the same issuer's platform login client while the UI is off. The derived list also reaches the extensions controller and the route's JWT policy.

### Operator action

- Set `global.identity.clientId` for the configured issuer, or set `kagent.controller.auth.audiences` to the trusted login client IDs. With the UI enabled, provide an explicit audience list including its login client and the other trusted clients.
- With the A2A entry enabled, request audiences accepted by both the controller and its route in `klausGateway.agentgatewayRoute.a2aServer.exchange.audiences`, and configure Dex's matching cross-client `trustedPeers`.
- An explicit `KAGENT_EXTENSIONS_OIDC_ISSUERS` environment entry remains authoritative. Include the intended `audiences` in that configuration too.
- A pinned BOM moves `kagent` and `kagent-crds` together to `1.34.0-rc.4` or later on that minor line.
- An explicitly pinned native controller needs `1.34.0-rc.3` or later for audience verification. Earlier native pins fail the render; the extensions controller retains its existing audience support.
- Enabling `klausGateway.agentgatewayRoute.a2aServer` requires a klaus-gateway range starting at `4.20.0-rc.6` or later and the Dex setup in [authentication.md](docs/authentication.md). Its existing stable default range remains available with the entry off.
- For the platform's muster, enable agent-manager's managed MCP registration or explicitly name an existing registration with `klausGateway.a2a.agentManagerToolsPrefix`. The derived prefix follows the managed MCPServer name.
- The default API audience requested by the A2A exchange is `dex-k8s-authenticator`. For another API audience, align `global.identity.kubernetes.audiences`, any explicit `muster.muster.writesAsCaller.kubernetesAudience`, and `klausGateway.agentgatewayRoute.a2aServer.exchange.audiences` with the registered Dex clients.

## CRDs on an upgrade, per install path

Every component ships its own CRDs and upgrades them with its release; there is no CRD chart to upgrade first ([Reference: CRD lifecycle](docs/reference.md#crd-lifecycle)). Who applies a changed CRD, and what is left to the operator:

| Install path | Component CRDs | Flux CRDs | Operator action |
|---|---|---|---|
| **The bundled engine, self-managed** (`components.flux.enabled: true`, `gitops.self.enabled: auto`: the Helm CLI is day 0 only) | helm-controller, with each component release: `crds: CreateReplace` on the charts that carry `crds/` (muster, agentgateway, agent-sandbox); the charts that render their CRDs as templates (kagent-crds, substrate-crds, kserve-llmisvc-crd, cloudnative-pg) apply them with every release | the Flux Operator keeps the seven source- and helm-controller CRDs current with Flux inside `2.x`. Its own four `fluxcd.controlplane.io` CRDs, which the operator does not manage and Helm never upgrades from `crds/`, the chart's pre-upgrade hook server-side applies with every upgrade (field manager `agent-platform`) | nothing |
| **The bundled engine, Helm CLI on day 2** (`gitops.self.enabled: false`, the lab shape) | the same: the component releases are helm-controller's either way | the same | the same |
| **The cluster's own Flux** (`components.flux.enabled: false`) | the same, through that Flux | the cluster's own, never the chart's | nothing |
| **Raw Helm, no Flux** (each component chart installed by hand; unsupported) | the template CRDs upgrade with their release; a chart's `crds/` (muster, agentgateway, agent-sandbox) Helm installs once and never upgrades | — | on every upgrade of muster, agentgateway or agent-sandbox, apply its CRDs first: `helm show crds <chart> --version <new> \| kubectl apply --server-side -f -` |

A CRD version change that needs more than an apply (a stored version dropped, as with kagent's `v1alpha2`) has its own entry below, with the hook that does it.

## \<current\> → \<next\> (vm-manager 0.30: every request needs a token)

`components.vm-manager.versionRange` moves its floor to `0.30.0-rc.23` (the component is off by default): an older 0.30 release defaults OAuth off, so without `oauth.enabled: true`, which this block no longer sets, it would serve anonymously. vm-manager is an OAuth resource server, always: it has no anonymous mode, `serve` does not start and the chart does not render without an identity provider, and the chart's schema refuses `oauth.enabled`, `oauth.allowPublicClientRegistration`, `oauth.dex.allowPrivateURLs` and `oauth.sso.allowPrivateIPs` (giantswarm/vm-manager#155). `GET /metrics` answers only a token too (giantswarm/vm-manager#315): the chart generates a scrape token into the Secret `vm-manager-metrics` and its ServiceMonitor scrapes with it; the connectivity chart admits `networkPolicy.mcpBackendScrapers` (alloy-metrics by default) on vm-manager's port while the ServiceMonitor renders.

### Operator action

- With vm-manager on: remove `vm-manager.oauth.enabled`, `vm-manager.oauth.allowPublicClientRegistration`, `vm-manager.oauth.dex.allowPrivateURLs` and `vm-manager.oauth.sso.allowPrivateIPs` from the installation's values; the connectivity chart fails the render naming `oauth.enabled` while it is set. The identity (`global.identity`, `global.domain`, or the block's own `oauth.*`) is required; an installation that ran vm-manager with OAuth off names it now.
- The metrics agent reads the Secret `vm-manager-metrics` in the release namespace for the scrape: an agent that cannot read Secrets there shows the target down with 401.
- A client that called vm-manager's API without a token (a script, a port-forward) sends an id_token of the identity provider for a trusted audience now.
- An installation that pins the BOM: move `vm-manager` to `0.30.0-rc.23` or later.

## \<current\> → \<next\> (agent chart 3.0: `muster.requireApproval` becomes `default: Ask`)

Agent chart 3.0 removes `muster.requireApproval` and the default of `modelConfig.name`. `default: Ask` replaces `requireApproval: true`: muster asks a person before every tool call the agent makes through it, from every client. `agent-manager.agentChart.semver` moves the agents of the whole installation: agent-manager composes new agents on it, its migrate run (the connectivity release's start hook) rewrites the existing releases, and the agent-platform-operator moves each organization's chart source once migrate marks that organization ready.

The render allows the 3.x line only together with `make verify-agent-chart-line`'s conditions: agent-manager at `agent-platform.agentManager.agentChartV3Floor`, muster at `agent-platform.muster.agentApprovalFloor`, agent-manager's tool approval on, and the default agent's range on the same major. **Both floors are unset in this chart** until the releases carrying tool approval exist, so every 3.x range is refused for now; the platform release that pins those versions sets them. The other tool approval floors (`agentManager.toolApprovalFloor`, `muster.governanceFloor`, `muster.sessionBindingsPortFloor`) behave the same: unset, what they gate stays off and `governance: governed` fails. A range admitting two majors or only pre-releases fails.

What migrate does:

| Case | Result |
|------|--------|
| Release owned by agent-manager | Rewritten: `requireApproval: true` becomes `default: Ask`, the key is dropped, an unset `modelConfig.name` becomes `default-model-config` |
| Release with `spec.valuesFrom` | `failed`: move the settings into `spec.values` |
| Pinned, git-owned or platform release | `pending` with a diff to apply |
| Organization namespace | Same rules; GitOps-owned releases get a diff. Annotates its report, the ConfigMap `agent-manager-migrate-report` in that namespace, `agent-platform.giantswarm.io/agent-chart-ready-major: "3"` once every release is on 3.x values |

Any `failed` or `pending` release keeps the namespace in the expand phase. The operator moves an organization's source only on that annotation; until then the organization is `Ready=False` (`ChartSourceHeld`) and its releases stay on 2.x, still asking. A release created on the 2.x source after the run is not covered: the operator holds the source and names it until migrate runs again.

### Operator action

- **Before the upgrade (mandatory), with the line still on 2.x:** set `agentManager.migration.preflightSemver: ">=3.0.0 <4.0.0"`, run `kubectl -n <kagent namespace> create job --from=cronjob/agent-platform-connectivity-agent-manager-preflight preflight-1` and read `kubectl -n <kagent namespace> logs job/preflight-1` (a dry run writes nothing). Fix every release it lists that the run will not write (`failed`, and `diff` ones you own in git), organization namespaces included, then unset `preflightSemver`. Also list the agent chart releases with `valuesFrom` or without the 3.x settings: `kubectl get helmreleases -A -o json | jq -r '.items[] | select(.status.history[0].chartName == "agent") | select(.spec.values.muster.requireApproval != null or .spec.values.modelConfig.name == null or (.spec.valuesFrom // [] | length > 0)) | "\(.metadata.namespace)/\(.metadata.name)"'`.
- **The migrate run is agent-manager's own release.** `agentManager.migration.image.tag` is empty by default and renders the floor of `components.agent-manager.versionRange`; it was pinned to `3.5.11`, whose migrate has no 2.x -> 3.x hop. Remove an own tag, or keep it at `agent-platform.agentManager.agentChartV3Floor` or later: below it the render fails while the line or `preflightSemver` selects 3.x. The preflight CronJob is `agent-platform-connectivity-agent-manager-preflight` (`…-migrate-preflight` passed the 52 characters a CronJob name may have and was refused).
- **The repair is always `muster.requireApproval: true` to `default: Ask`**, never just deleting the key (that turns asks off); drop `false` and `null`; set `modelConfig.name` where unset. In git, apply it together with moving that release's chart source to 3.x.
- Once the floors are set, move `agent-manager.agentChart.semver` and `components.default-agent.versionRange` to `>=3.0.0 <4.0.0` together with `components.agent-manager.versionRange` and `components.muster.versionRange` at or above the floors. With organizations on, set `agentManager.migration.cutover: true` in the same change (a boolean; without it the organizations' sources stay held).
- Tool approval's prerequisites must hold (muster's OAuth server with Dex sign-in, Valkey; see the next entry): without them muster refuses every call that asks, so a migrated agent cannot call its tools. It never runs them unasked.
- Running Sessions: with agent-manager at `agentManager.toolApprovalFloor`, it binds `default: Ask` for a Session of an agent still on `requireApproval: true` already on 2.x. That agent needs the prerequisites from then on and is asked twice (kagent and muster) until migrated. Sessions from an older agent-manager carry no settings and muster applies the agent's `X-Muster-Tool-Approval: default=Ask`.
- Read the report: `kubectl -n <kagent namespace> get configmap agent-manager-migrate-report -o jsonpath='{.data.report\.yaml}'`. A release with `requireApproval: true` beside tool approval settings is `failed`: set its settings by hand. The run needs list on namespaces and, in organization namespaces, read access and update on HelmReleases and its report ConfigMap (granted only on the 3.x line with `cutover`, scoped by the ValidatingAdmissionPolicy `agent-platform-organization-migrate-scope`); without them it fails before writing.
- **Per organization:** `kubectl get organizations.security.giantswarm.io -o json | jq -r '.items[] | select(any(.status.conditions[]?; .reason == "ChartSourceHeld")) | "\(.metadata.name) \(.status.namespace)"'` lists those still on 2.x and their namespaces (Organizations are cluster-scoped). The ready mark the operator waits for is the annotation `agent-platform.giantswarm.io/agent-chart-ready-major: "3"` on the ConfigMap `agent-manager-migrate-report` in the organization's namespace, not on the namespace; that report names the releases that hold it. Apply each diff in the organization's repository, then run migrate again: `kubectl -n <kagent namespace> create job --from=cronjob/agent-platform-connectivity-agent-manager-migrate migrate-2` (also after a failed write, and when the condition names releases created after the run). Once none is held, unset `cutover`.

## \<current\> → \<next\> (tool approval and the governance mode)

muster decides Allow, Ask or Block for every tool call; the chart renders its governance configuration, the approval page's installation name, the redirect allowlist and the approval binder ([chart README](helm/agent-platform/README.md#tool-approval-and-the-governance-mode)). None of it reaches a muster below `agent-platform.muster.governanceFloor`.

### Operator action

- Move `components.muster.versionRange` to the muster release carrying tool approval. `governance.mode: governed` below it fails the render.
- The floors are muster `5.67.0-rc.61` and agent-manager `4.1.0-rc.7`. A pinned BOM moves muster, agent-manager and the MCPServer components to the pins in `examples/customer-bom.yaml`.
- After muster's CRD upgrade, force a reconcile of the releases that render MCPServers (connectivity, agent-platform-mcps, the managers) if any was applied while the old CRD was served (its `spec.approval` was pruned): `flux reconcile helmrelease <name> -n <ns> --force`. Until then muster refuses every server tool. Check with `kubectl get mcpservers -A -o custom-columns=NAME:.metadata.name,RULE:.spec.approval.rule`.
- **Editor defaults changed.** `muster.rbac.mcpServerEditor.subjects` (connector admins) and `muster.rbac.workflowEditor.subjects` default to a ServiceAccount nobody can authenticate as (`kube-system/agent-platform-unset-connector-admins`, `...-workflow-editors`); before, they named two fixed admin groups. Set both to your admin groups (with the OIDC groups prefix); `tenants.platformTeam` is still appended. Until then only cluster admins register servers, author workflows or change tool approval. Keep the lists non-empty: muster's chart fails the upgrade with an empty list while its old `system:authenticated` binding exists (`muster.rbac.mcpServerEditor.allowRemovingBinding: true` drops it). `tenants.platform.editors` keeps its earlier default groups: replace them too.
- **`governance` is a map.** Write `governance.mode: governed` where you wrote `governance: governed`; a string fails the render.
- **No server outside the platform's components is governed by default.** Own servers go in `governedServers` with `governance.roleFloors` (set below the muster governance floor, the render fails):

  ```yaml
  governance:
    roleFloors:
      exampleManager: [approve_change, merge_change]
  governedServers:
    example-manager:
      role: exampleManager
      safe: [get_info, list_changes]
  ```
- Replace an own `muster.muster.governance.servers.<role>` with `governedServers` entries (the earlier shape fails the render).
- An edge not on 443: set `backstage.publicPort` and remove a hand-written portal entry from `muster.muster.oauth.mcpClient.postLoginRedirectAllowlist`. The allowlist reaches muster only with `muster.muster.oauth.mcpClient.enabled`.
- **Agents deployed by your own GitOps.** With tool approval on, agent-manager takes an agent's tool approval settings only from its own release, a `platformReleases` entry, or a HelmRelease in a trusted namespace. The chart trusts its GitOps namespace (`gitops.namespace`, else its release namespace). If your agents' HelmReleases live elsewhere, list that namespace in `agent-manager.muster.toolApproval.releaseNamespaces`; otherwise their sessions are refused with `approval_unavailable`. With a remote target nothing is derived.
- An agent-manager ServiceAccount the chart does not create (`agent-manager.serviceAccount.create: false`) needs `agent-manager.serviceAccount.name`.
- The connectivity release no longer renders `agent-platform:muster-approval-binder`; the muster release binds `muster-approval-binder` in muster's namespace instead.
- Clients (portal, klaus-gateway, kagent) retry an approved call as the same client of the same person; another client asks anew.

## \<current\> → \<next\> (vm-manager: the guests' egress never reaches the cluster, the chart's own policy always on)

The guests' traffic is userspace NAT out of the vm-manager pod, so its egress policy is theirs. With the platform's network policies on, `vmManager.networkPolicy.guestEgress` no longer takes `cidrs` and `except`, which admitted `0.0.0.0/0` with nothing excepted: the vm-manager egress policy admits every public address on every port and always excepts `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16` and `100.64.0.0/10` (the cluster's node, pod and Service networks), `169.254.0.0/16` (cloud metadata services) and Azure's WireServer `168.63.129.16/32`. The `vm-manager:` block no longer forwards `networkPolicy.enabled: false`, the chart's default until the vm-manager release that drops the key: from that release its own NetworkPolicy is always on (muster on the API port, DNS, the same public destinations for the guests). Both policies apply and carry the same guest rule, so neither re-admits the excepted ranges.

### Operator action

- With vm-manager off: none.
- `vmManager.networkPolicy.guestEgress.cidrs` or `except` set: the render fails, naming them. Move a cluster network outside the private ranges to `excludedCIDRs` and a private destination outside the cluster the guests need to `privateCIDRs` (inside the private ranges, never link-local or the WireServer), and set the same `privateCIDRs` under `vm-manager.networkPolicy.privateCIDRs` for the chart's own policy.
- An identity provider the vm-manager pod reaches inside the cluster (an issuer Service): `vm-manager.networkPolicy.egressPeers: [{namespace, matchLabels, ports}]` once the vm-manager chart takes it. The ServiceMonitor's collectors reach vm-manager through its `serviceMonitor.scrapers` (the observability platform's `alloy-metrics` in `kube-system` by default); another collector: `vm-manager.serviceMonitor.scrapers: [{namespace, matchLabels}]` once the vm-manager chart takes it.
- An earlier release of this chart forwards `vm-manager.networkPolicy.enabled: false`, which the vm-manager release without the key refuses: upgrade this chart first.

## \<current\> → \<next\> (vm-manager 0.29: guests run only signed code, pods only from signed layers)

`components.vm-manager.versionRange` selects `>=0.29.0 <0.30.0` (the component is off by default). The chart's values are unchanged since 0.27. From 0.28.0 the guest image runs only code from its own signed dm-verity root and sysexts under IPE (giantswarm/vm-manager#266); vm-manager writes the image certificate the guest image artifact carries into each VM's UEFI db, so nothing is configured for it. From 0.29.0 a Kubernetes node runs pods only from container layers whose dm-verity root hash is signed with a trusted key (giantswarm/vm-manager#286). `create_vm` takes two optional arguments: `layer_certificates`, the installation's PEM certificates that layers may be signed with, and `cni_version`, the CNI sysext (default: the newest Cilium the image offers). Release guest images enroll no Giant Swarm layer certificate yet (giantswarm/architect-orb#1084), so a release node trusts only the certificates passed in `layer_certificates`.

### Operator action

- With vm-manager on: the upgrade rolls its pod, which stops the VMs in it; their records and disks stay on the state claim. A Kubernetes node created on 0.29 pulls only images whose layers are signed with a key in `layer_certificates`: sign the images it runs (`vm-manager layers sign`, giantswarm/vm-manager `docs/layer-signing.md`) and pass their certificates to `create_vm`.
- An installation that pins the BOM: move `vm-manager` to `0.29.0`.

## \<current\> → \<next\> (no `{parent}` in the credential form URL, and klaus-gateway 4.18.10 as the floor)

With `agentPlatformOrganizations.enabled`, the render refuses `agent-manager.credentials.uiURL` with a `{parent}` expression, as agent-manager 4 does (giantswarm/agent-manager#475). Without it, the render already refused `{parent}`. `components.klaus-gateway.versionRange` selects `>=4.18.10 <5.0.0`: agent-manager 4 starts an organization's Session only by the organization's name, which klaus-gateway sends from 4.18.10 (giantswarm/klaus-gateway#616). The BOM pins `klaus-gateway` 4.18.10.

### Operator action

- With `agentPlatformOrganizations.enabled`, remove `{parent}` from `agent-manager.credentials.uiURL` and name the target with `{organization}` or `{namespace}`.
- An installation that pins the BOM: move `klaus-gateway` to `4.18.10` or later.

## \<current\> → \<next\> (agent-platform-operator 0.5 and agent-manager 4 for the Organization kind)

`components.agent-platform-operator.versionRange` selects `>=0.4.0 <0.6.0` and `components.agent-manager.versionRange` selects `>=3.5.8 <5.0.0`. agent-platform-operator 0.5 reconciles the `Organization` kind (giantswarm/agent-platform-operator#69) and ships no CRD. agent-manager 4 serves the organization tools by the organization's name (giantswarm/agent-manager#475). This chart's organization policies and skills are written for these two releases.

While 0.5.0 and 4.0.0 are release candidates, an installation with `gitops.prereleases: true` takes their release candidates, and an installation with `gitops.prereleases: false` stays on 0.4.x and 3.5.x. When 0.5.0 and 4.0.0 are released, an installation without `gitops.prereleases` takes them, and a later chart release raises both floors to them.

### Operator action

- agent-manager 4 refuses `{parent}` in `agent-manager.credentials.uiURL`. Remove `{parent}` from the template before agent-manager 4 runs, or agent-manager's release fails to render.
- With `agentPlatformOrganizations.enabled`, run agent-platform-operator 0.5.x, agent-manager 4.x and klaus-gateway 4.18.10 or later with this chart: agent-manager 4 starts an organization's Session only by the organization's name, which klaus-gateway sends from 4.18.10 (giantswarm/klaus-gateway#616). The Dev Portal's organization pages need the portal release of giantswarm/backstage#3651. On `gitops.prereleases: false`, wait for 0.5.0 and 4.0.0 before this chart release.
- An installation that pins the BOM and has `agentPlatformOrganizations.enabled`: pin `agent-platform-operator` to a 0.5.x release, `agent-manager` to a 4.x release and `klaus-gateway` to 4.18.10 or later. The BOM's own pins of the first two stay at the floors (0.4.0 and 3.5.8) until the floors move (giantswarm/agent-platform#1510).

## \<current\> → \<next\> (agent-manager follows stable releases by default)

`components.agent-manager.versionRange` selects `>=3.5.8 <4.0.0` (giantswarm/agent-platform#1497). The range starts at a stable release, so an installation with `gitops.prereleases: false` follows agent-manager's stable releases only and no longer takes its release candidates. The ceiling stays below 4.0.0.

### Operator action

- To keep agent-manager's release candidates, set an explicit `components.agent-manager.versionRange` whose floor is a release candidate. `gitops.prereleases: true` admits them too, but it admits the release candidates of every component and of this chart itself as well.
- An installation that pins the BOM: move `agent-manager` to `3.5.8`.

## \<current\> → \<next\> (forge CLI configuration from the Harness only)

The kagent and kagent-crds ranges select the 1.33 line. Its runtimes no longer generate git, gh or glab configuration in a workspace turn: no credential helper, no placeholder `GH_TOKEN` or `GITLAB_TOKEN` and no `GLAB_CONFIG_DIR`. The chart declares those inert values in `Harness.spec.env` with `workspaces.enabled`, and the Go ADK passes declared values to its shell tools while it still withholds every undeclared runtime variable. Session grants and gateway bindings keep deciding access; the values grant nothing.

### Operator action

- Keep the chart's CLI defaults, or name the values you replace in `kagent.harness.env` and each `kagent.harnesses[].env`. Any explicit `GIT_CONFIG_*` entry replaces all git defaults, so custom git configuration that still needs the credential helper declares it ([Workspace CLI configuration](docs/cli-environment.md)).
- With several GitLab providers, set `GITLAB_HOST` on every Harness; the render refuses otherwise.
- Move an explicitly pinned omp BYO image to the 1.33.0 `omp-harness` digest: the adapter runs the workspace setup in the Session's directory and puts mounted toolchains on PATH.
- A pinned BOM moves both `kagent` and `kagent-crds` to 1.33.0, together with an agent-platform release that renders the CLI values.

## \<current\> → \<next\> (per-actor runtime limits)

The kagent and kagent-crds ranges select the 1.32 line, which resolves controller defaults and optional Harness resource overrides into each runtime revision. New runtimes default to 1 CPU and 1Gi. Existing Sessions retain their limits, including unsized Sessions; automatic lifecycle moves refuse a different compute envelope.

### Operator action

- Set `kagent.harness.resources` or the appropriate `kagent.harnesses[].resources` for runtimes that need more than the defaults. CPU and memory override independently and use positive Kubernetes quantities.
- Size `kagent.substrateWorkerPool.template.resources` for the actors and runtime overhead. The worker budget is shared and does not replace a per-actor limit.
- Create a new Session to use changed limits. A pinned BOM moves both `kagent` and `kagent-crds` to 1.32.0.

## \<current\> → \<next\> (the workspace-manager and toolchain-manager are no longer pinned to a GitHub App)

giantswarm/giantswarm#39393: with workspaces on, the chart no longer pins the workspace-manager's and toolchain-manager's muster registrations to the installation's agents GitHub App. muster keeps that App as a provider App under the pin's issuer and client Secret (`muster.muster.providerApps`), and both registrations name it: muster forwards the person's Dex ID token as the bearer and attaches their App token in `X-Muster-Grant-<instance>`. Before, the App token was the bearer of every call and the ID token travelled in `X-Muster-Id-Token`, which MCP 2025-11-25 forbids. People keep their grants: they are filed under the same issuer. One provider instance with sign-in now renders the same way two always did, and an own `workspace-manager.muster.mcpServer.auth.providerApps` replaces the pin too.

### Operator action

- With workspaces on, set `muster.muster.oauth.mcpClient.enabled` (with `publicUrl`): muster signs people in to its provider Apps in that role, and the render fails without it.
- An installation that wants the pin back for now sets `workspace-manager.muster.mcpServer.auth.provider`, which still pins both registrations. It is deprecated, and a later release removes it.

## \<current\> → \<next\> (skill-manager 0.3: the GitHub App pin is gone)

`components.skill-manager.versionRange` selects `>=0.3.0 <0.4.0` (giantswarm/giantswarm#39225). skill-manager 0.3.0 checks a private skill repository only with the person's grant from muster's broker (`skill-manager.github.tokenExchange`). It no longer accepts the person's GitHub token with the ID token in `X-Muster-Id-Token`, and drops `skill-manager.muster.mcpServer.auth.github`. agent-manager 3.4.0, cluster-manager 0.38.0 and model-manager 1.21.0 drop the pin the same way, inside their current ranges.

### Operator action

- Remove `skill-manager.muster.mcpServer.auth.github` and `<manager>.github.authorizationServer` from the values, if set: the charts refuse them.
- `<manager>.github.enabled` now needs `<manager>.github.tokenExchange`: the charts fail without it.
- An installation that pins the BOM: move `skill-manager` to `0.3.0`.

## \<current\> → \<next\> (the identity provider egress reaches the Gateway's proxy pods, not the cluster entity)

giantswarm/agent-platform#1383: in the Cilium flavour the egress policies of the services that validate the login's tokens (agent-, cluster-, model-, vm- and workspace-manager, the portal, an `networkPolicy.mcpBackends` entry with `identityProvider`) no longer open the `cluster` entity on 443 and 10443. They open the issuer's hosts by name on 443 and `networkPolicy.identityProvider.inClusterPeers`: unset, the proxy pods of the Gateway muster's route attaches to (`ingress.parentRefs`) on 443 and 10443, and, for an in-cluster issuer Service host, that namespace on the URL's port. The portal's calls to the edge get their own rule to the same Gateways' proxy pods.

### Operator action

- **None** when Dex is served by the Gateway muster's route attaches to (`giantswarm-default` in `envoy-gateway-system` on every fleet installation), or by a public address outside the cluster.
- **Dex behind another in-cluster Gateway or ingress controller whose address Cilium translates**: set `networkPolicy.identityProvider.inClusterPeers` to its pods (namespace, `matchLabels`, `ports`) before the upgrade. Without it, OIDC discovery times out and the managers stop at start.

## \<current\> → \<next\> (the Envoy peer is looked for where Envoy Gateway runs the proxy)

giantswarm/agent-platform#1393: the network policies that admit or reach a front Gateway's Envoy proxy select its pods in `networkPolicy.envoyGateway.proxyNamespace` (default `envoy-gateway-system`), not in the Gateway's own namespace. In Envoy Gateway's default deploy mode (`ControllerNamespace`) every Gateway's proxy runs in the controller's namespace, so a Gateway outside `envoy-gateway-system` was cut off before.

### Operator action

- **None** when the Gateways of `global.gatewayApi.parentRefs` (and of the routes' own parentRefs) live in `envoy-gateway-system`, as on every fleet installation: the policies select the same pods.
- **Envoy Gateway in another namespace**: set `networkPolicy.envoyGateway.proxyNamespace` to that namespace.
- **Envoy Gateway in the `GatewayNamespace` deploy mode**: set `networkPolicy.envoyGateway.proxyNamespace: ""`, so the policies look for each proxy in its Gateway's namespace, as before.
- With either change, the mcp-* server charts that serve a public route still admit the proxies through their own `ciliumNetworkPolicy.ingress.gatewayPeers` (`envoy-gateway-system` by default): set the same namespace there, or add it to `networkPolicy.mcpBackends.<key>.additionalPeers` ([MCP backend network policy](docs/mcp-backend-network-policy.md)).

## \<current\> → \<next\> (Secret deletes answered with the Secret are held in every namespace)

giantswarm/agent-platform#1365: the ValidatingAdmissionPolicy `agent-platform-secret-deletes` (Fail, Deny) replaces `agent-platform-organization-secret-deletes`. It renders whenever kagent is on, `agentPlatformOrganizations.enabled` on or off, and matches Secret deletes in every namespace, not only in organization namespaces: `agent-platform:admin` can be bound anywhere. A delete the API server answers with the Secret (Orphan or Foreground propagation, `orphanDependents: true`, a Secret a finalizer holds, or a DeleteCollection) is made only by a requester that may already read that Secret (`get`, `list`, `watch` or `patch`), a dry run included.

### Operator action

- **None.** Requesters that may read a Secret (cluster-admin, the Kubernetes controllers, Flux, cert-manager, external-secrets, Cluster API) are not held, and a Background or default delete of a Secret no finalizer holds is not matched.
- **A role of your own that deletes Secrets, or deletes collections of them, without `get`, `list`, `watch` or `patch`**: its Orphan or Foreground deletes, its deletes of a Secret a finalizer holds and its DeleteCollections are refused now. Add `get` on the Secrets it deletes, or delete with Background propagation.

## \<current\> → \<next\> (agent-platform-operator 0.4: warm workers follow the models and the agents)

giantswarm/giantswarm#39250: `components.agent-platform-operator.versionRange` is `>=0.4.0 <0.5.0`. With `agentPlatformOrganizations.enabled`, agent-platform-operator 0.4.0 sizes each organization's WorkerPool by a new rule (giantswarm/agent-platform-operator#50): the pool runs `spec.workers.replicas` warm workers while the organization namespace holds a ModelConfig and an Agent (a curated copy counts), or a ModelConfig and a kagent session, and 0 otherwise; an `Orphaned` organization stays at 0. `spec.workers.replicas` is optional now: the CRD defaults it to 1 (`crds: CreateReplace` upgrades the CRD with the release), and a 0 set on purpose stays 0. Under 0.3.x a new organization ran 0 workers, so its agents stayed `ActorTemplatePending` and never became ready. The operator now watches Agent metadata in every namespace and asks kagent whether an organization with a ModelConfig and no Agent has a session, through the kagent target the erasure already uses. Its ClusterRole, the `agent-platform:organization-erasure` binding and the network policies already allow both, so nothing the chart renders changes besides the range. kagent admits the session question as a machine caller only with its controller-extensions controller (`kagent.controller.image.repository: giantswarm/kagent/controller-extensions`, the default).

### Operator action

- **None before the upgrade.** At the upgrade, each organization with a ModelConfig and an Agent and no `spec.workers.replicas` gets one warm worker, and its pending agents become ready. Each organization with a ModelConfig, no Agent and no session goes to 0 workers, also when it ran some before; its first Agent brings them back. An organization with `spec.workers.replicas: 0` keeps 0. To check: `kubectl -n <organization namespace> get workerpools.ate.dev -o custom-columns=NAME:.metadata.name,REPLICAS:.spec.replicas`.
- **An organization that keeps its workers with no Agent and is `Ready=False`**: the operator cannot read its Agents or ask kagent for its sessions (for one, the line's own kagent controller in place of controller-extensions), and keeps `spec.workers.replicas` until it can. Read the error: `kubectl -n <parent> get agentplatformorganization <name> -o jsonpath='{.status.conditions}'`.
- **An installation that pins the BOM at `0.3.x`**: move `agent-platform-operator` to `0.4.0`, since `0.3.x` is outside the range.

## \<current\> → \<next\> (the Substrate release retries a failed upgrade)

The `substrate` component HelmRelease uses `spec.upgrade.strategy: {name: RetryOnFailure, retryInterval: 5m}` and renders no `spec.upgrade.remediation`. A failed upgrade is attempted again every 5 minutes instead of being rolled back. Under the old default, Flux's rollback remediation stalled the release for good when Helm's history held no deployed revision to return to, and kagent, agent-manager and every other release that depends on Substrate stalled with it until someone forced a reconcile ([#1367](https://github.com/giantswarm/agent-platform/issues/1367)). `components.<name>.upgradeStrategy` sets the same field for any component.

### Operator action

- With the cluster's own Flux (`components.flux.enabled: false`), run helm-controller v1.4 or later, the first version whose HelmRelease API has `spec.upgrade.strategy`. The bundled engine already has it.
- An installation that set `components.substrate.upgradeRemediation` keeps that value in its values, but it no longer renders while `upgradeStrategy.name` is `RetryOnFailure`. To keep rollback remediation, set `components.substrate.upgradeStrategy: null`.

## \<current\> → \<next\> (agent-manager 3.x)

`components.agent-manager.versionRange` selects `>=3.1.0 <4.0.0`. agent-manager 3.x removes `replaceCredential` from `set_organization_model`, `set_organization_connector` and `set_organization_egress_policy` (giantswarm/agent-manager#365). Rotate an existing credential with `replace_organization_credential`; callers still sending `replaceCredential` receive `invalid_request`. Backstage 3.38.2 contains the portal migration (giantswarm/backstage#3483).

### Operator action

- Before admitting agent-manager 3.x, upgrade every portal calling it to Backstage 3.38.2 or later and migrate other callers of `replaceCredential`.
- Where `agent-manager.githubTokenExchange` is configured, keep an explicit `components.agent-manager.versionRange` below `3.0.0` until the installation's reviewed migration moves it to `agent-manager.github.tokenExchange`. Move `endpoint` to `tokenEndpoint` and `secretName` to `existingSecret`, remove `grantApp`, and set `github.enabled: true`. The audience must equal the muster provider App and broker grant target names. Apply the values and version range together after the agentlab proof (giantswarm/giantswarm#39239).
- agent-manager 3.1.0 serves Vertex service-account JSON keys and installation models through `agent-manager.credentials.uiURL` (giantswarm/agent-manager#409). Without `agentPlatformOrganizations.enabled`, a `uiURL` needs a `{namespace}` expression and no `{parent}` or `{organization}`. A `uiURL` naming `{namespace}`, with or without organizations, and any `uiURL` without organizations need a range floor of `3.1.0-rc.11` or later; `tenants.commit.platformModelsPath` needs the same floor. A `uiURL` containing `#` is refused.
- The on-demand exchange needs agent-manager 3.0.0-rc.10 and muster 5.63.2 or later, which the meta chart validates from their range floors. muster 5.63.2 includes the Basic credential decoding fix in mcp-oauth (giantswarm/mcp-oauth#700), required for broker client credentials containing reserved characters.
- Cluster-manager and model-manager derive broker egress from `github.tokenExchange.tokenEndpoint`, on its HTTPS origin and port, for both policy flavors. Use an external fully qualified hostname or IP address; Service aliases are refused. Native Kubernetes policies use the component's existing egress CIDRs or `networkPolicy.additionalEgressCIDRs` for private broker addresses.

## \<current\> → \<next\> (the Envoy peer of the network policies is the owning Gateway's proxy)

giantswarm/agent-platform#1292: every network policy of the connectivity chart that admits or reaches the Envoy edge selects the proxy pods of the Gateway its route attaches to, by the labels Envoy Gateway stamps on them (`gateway.envoyproxy.io/owning-gateway-name` and `-namespace`), not every `app.kubernetes.io/name: envoy` pod of the namespace. The Gateway's name and namespace come from the values the routes attach with: the portal's ingress (`backstage.parentRefs`, else `global.gatewayApi.parentRefs`) and, in the kubernetes flavour, its egress to the app-config's hostnames (`ingress.parentRefs`, `kagent.controllerRoute.parentRef`); the actors' egress gateway to muster's hostname (`ingress.parentRefs`); kagent's oauth2-proxy (`kagent.uiRoute.parentRef`, which was the namespace `envoy-gateway-system` as a literal); the workspace manager's key-set route (`workspaceManager.route.parentRefs`, else `ingress.parentRefs`). A Gateway of another name moves the policies with it, so nothing changes for an installation whose values name the Gateways its routes use.

### Operator action

- **A caller that reaches one of these services through another Gateway than the one its route names** (for example a second Envoy Gateway in `envoy-gateway-system` with its own route to the same Service): pin the route to that Gateway, or, for kagent's UI, add that Gateway's proxy pods to `kagent.oauth2ProxyIngress.additionalPeers` (with their `io.kubernetes.pod.namespace`).
- **An installation whose EnvoyProxy sets `mergeGateways: true`** (gateway-api-config's `gatewayClasses[].envoyProxy.mergeGateways`; off by default and on no fleet installation): one proxy then serves every Gateway of the class, and its pods carry `gateway.envoyproxy.io/owning-gatewayclass` instead of the owning Gateway's labels, so these policies select none of them and the portal, kagent's UI, the workspace key set and the actors' path to muster stop. Turn `mergeGateways` off before the upgrade, or admit the merged proxy with a policy of its own.
- Otherwise nothing: Envoy Gateway labels every per-Gateway proxy pod with its owning Gateway (v1.9.3 on the fleet).

## \<current\> → \<next\> (agent-manager 2.24: `list_organizations` and write-only organization credentials)

giantswarm/backstage#3364: agent-manager 2.24.0 replaces the tool `list_my_organizations` with `list_organizations` (the organizations the person manages or belongs to), makes organization credentials write-only (it writes them without reading the Secret as the caller), adds `replace_organization_credential`, and answers a save whose credential's consumers changed with `credential_consumers_changed`; the Dev Portal 3.38.0 replaces a credential with `replace_organization_credential` and deletes one through its delete dialog (it lists organizations with `list_organizations` from 3.37.0, giantswarm/backstage#3467). 2.24.0 is also `agent-platform.agentManager.skillManagerFloor`: with `components.skill-manager` on (it follows agent-manager), agent-manager now pins skills through the skill-manager (`skillManager.url`) and gets `installation` and, while the default agent is on, `defaultAgentModel`, as the earlier entry on the default agent and the skill-manager describes. With `defaultAgentModel`, agent-manager gives the default agent (`default-agent` in the kagent namespace) the installation's default model once, while it has none: the ModelConfig in the kagent namespace annotated `agent-platform.giantswarm.io/is-default-model-config: "true"`. Below this floor the default agent gets no model and is not ready (`Compatible=False`, `kagent ModelConfig is required`). The agent-manager migrate run's image (`agentManager.migration.image.tag`) is already `2.24.0`, so the migrate run pins skills the same way.

### Operator action

- **A client or agent that calls `list_my_organizations`**: call `list_organizations`. The platform's `agent-platform-organizations` skill names the new tool.
- **A Dev Portal before 3.37.0** (`components.backstage` pinned below it, or a portal installed apart): it still calls `list_my_organizations`, so its organization list fails. Move it to 3.37.0 or later; 3.38.0 or later to replace and delete credentials.
- **An installation that sets `agent-manager.skills.repositories`**: the render fails while the skill-manager is on. **Before the upgrade**, move the list to `skillManager.sources`, or set `components.skill-manager.enabled: false`.
- **The default agent's model**: annotate one ModelConfig in the kagent namespace with `agent-platform.giantswarm.io/is-default-model-config: "true"`, or set `defaultAgent.modelConfig`, or set `components.default-agent.enabled: false`. Without one of these the default agent stays without a model and is not ready.
- **An installation that pins the BOM**: move `agent-manager` to `2.24.0`.

## \<current\> → \<next\> (the default agent, the skill-manager and `skillManager.sources`)

giantswarm/giantswarm#38970, giantswarm/giantswarm#38322: the chart deploys the default agent (`default-agent` in the kagent namespace) wherever kagent, muster and agent-manager are on, and the skill-manager (`components.skill-manager`) wherever agent-manager is on. The skill-manager and the portal take their skill sources from `skillManager.sources`, with the platform's own `skills/` first. agent-manager pins skills through the skill-manager (`skillManager.url`) from `agent-platform.agentManager.skillManagerFloor` on. Platform HelmReleases are named after their `components` key, which is the chart name for every existing component, so no release is renamed.

### Operator action

- **An installation that deploys its own meta agent (an Agent Manager) or `swarm-operator`**: remove it, or set `components.default-agent.enabled: false`.
- **The default agent's model**: it gets the installation's default model once, when it has none. To pin or change it, set `defaultAgent.modelConfig`.
- **An installation that sets `agent-manager.agentChart.semver` or `components.default-agent.versionRange`**: both need the agent chart `>=2.6.0 <3.0.0`; below 2.6.0 the default agent's release refuses an unset model.
- **An installation that names the default agent differently**: set `defaultAgent.displayName` (and `defaultAgent.description`); its technical name stays `default-agent`.
- **An installation that reads private skill repositories**: set `skill-manager.github.app.secretName`, as for agent-manager's (`tokenSecret.name`, a static token, still works and is deprecated).
- **An installation that sets `agent-manager.skills.repositories` or `backstage.skillsRepositories`**: these keys now default to `[]`. Move the list to `skillManager.sources`. A portal list still replaces the sources for the portal below `agent-platform.backstage.skillManagerFloor`. An agent-manager list fails the render once agent-manager pins through the skill-manager, and a portal list once the portal reads its skills from the skill-manager.
- **An installation that lists `https://github.com/giantswarm/agent-platform` itself**: the render fails. Remove the entry, or set `skills.platformSource.enabled: false`.
- **An air-gapped installation**: set `skills.platformSource.enabled: false`.
- **An installation that keeps agent-manager's own skill discovery**: set `components.skill-manager.enabled: false`.

## \<current\> → \<next\> (organization credential Secrets are write-only)

giantswarm/agent-platform#1352 and this release: `agent-platform:admin` holds `create`, `update` and `delete` on Secrets, no longer `patch`, whose answer is the stored Secret. With `agentPlatformOrganizations.enabled`, two ValidatingAdmissionPolicies (Fail, Deny) hold Secrets in organization namespaces. `agent-platform-organization-git-secrets`: a Secret applied by an organization's Kustomization is updated only by that Kustomization's ServiceAccount, cluster-admin included. `agent-platform-organization-secret-deletes`: a delete the API server answers with the Secret (Orphan or Foreground propagation, or a Secret a finalizer holds) is made only by a requester that may `get` it.

### Operator action

- **None.** agent-manager writes credentials with `create`, `update` and a background delete.
- An organization admin's `kubectl patch` or `kubectl apply` of a Secret is refused; `kubectl replace` and `kubectl delete` (background, the default) work. A Secret applied from an organization's path in git is changed in git.

## \<current\> → \<next\> (agent-platform-operator 0.3: the last revision of an organization's file)

giantswarm/giantswarm#38891: `components.agent-platform-operator.versionRange` is `>=0.3.0 <0.4.0`. agent-platform-operator 0.3.0 records `status.lastAppliedRevision` on every AgentPlatformOrganization applied by the installation Kustomization: that Kustomization's `status.lastAppliedRevision` while the organization is in its settled inventory, kept while the organization is `Orphaned`. agent-manager 2.23.0, inside its current range, reports it on the organization tools as `lastAppliedRevision` and, in commit mode, `lastAppliedRevisionUrl`, the GitHub commit that last held the organization's file. The CRD gains the optional status field; nothing the chart renders changes otherwise: no value, no RBAC rule and no flag of the operator is new.

### Operator action

- **None.** An organization already missing from git when 0.3.0 starts has no `lastAppliedRevision`. To check one: `kubectl -n <parent> get agentplatformorganization <name> -o jsonpath='{.status.lastAppliedRevision}'`.
- **An installation that pins the BOM at `0.2.x`**: move `agent-platform-operator` to `0.3.0`, since `0.2.x` is outside the range, and `agent-manager` to `2.23.0` for the commit link.

## \<current\> → \<next\> (muster's MCP-server viewers have their own value)

giantswarm/agent-platform#1331: `musterMcpServerViewers` names muster's MCP-server viewers, the subjects of the Role and RoleBinding `agent-platform:mcpserver-viewer` in muster's namespace (`list`, `get` and `watch` on muster's MCPServers, the servers for everyone). Unset, the default, the viewers are `tenants.platform.users`, as before: nothing that renders changes. Set, the key alone binds the viewers, and `tenants.platform.users` binds only `agent-platform:platform-user` in the kagent namespace. An empty list binds nobody. With `agentPlatformOrganizations.enabled`, the render needs the viewers (the key, or `tenants.platform.users` while it is unset), no longer `tenants.platform.users` itself. With the key set and `tenants.platform.users` and `tenants.platform.editors` empty (`[]`), the render succeeds, and the connectivity release renders no `agent-platform:platform-user` RoleBinding in the kagent namespace. The `agent-platform:editor` RoleBinding there goes only when `tenants.platformTeam` is empty too; with `tenants.platformTeam` set, it stays, bound to the platform team only, on purpose.

### Operator action

- **None** for an installation that keeps `tenants.platform.*`.
- **To retire the platform tenant's bindings** (giantswarm/giantswarm#38990): set `musterMcpServerViewers` to the subjects that must keep seeing muster's MCP servers, then set `tenants.platform.users: []` and `tenants.platform.editors: []`, in the same values change or after it. Use empty lists: a removed or `null` key brings back the chart's default (`system:authenticated` and the admin groups), and the bindings stay. The old default of the viewers is `[{apiGroup: rbac.authorization.k8s.io, kind: Group, name: system:authenticated}]`. With the lists empty and the key unset, the organizations' render fails naming `musterMcpServerViewers`; with the organizations off, nobody is bound and muster shows its own namespace's servers to nobody once it lists as the person. To check after the upgrade: `kubectl -n <connectivity namespace> get rolebinding agent-platform:mcpserver-viewer -o jsonpath='{.subjects}'` and `kubectl -n kagent get rolebinding agent-platform:platform-user` (not found). `kubectl -n kagent get rolebinding agent-platform:editor -o jsonpath='{.subjects}'` is not found with `tenants.platformTeam` empty, and lists only the platform team's subjects with it set: the platform team stays an editor of the kagent namespace on purpose.

## \<current\> → \<next\> (agent-platform-operator 0.2: rbac-operator's admins become organization admins)

giantswarm/agent-platform#1336: `components.agent-platform-operator.versionRange` is `>=0.2.0 <0.3.0`. With `agentPlatformOrganizations.enabled`, agent-platform-operator 0.2.0 mirrors more parent bindings into each organization namespace: besides every RoleBinding to `agent-platform:organizations-admin`, every RoleBinding to `cluster-admin` labelled `giantswarm.io/managed-by: rbac-operator` (in a Giant Swarm Organization's namespace `org-<name>`: `write-all-customer-group`, the installation's customer admin groups, and rbac-operator's copy of each RoleBindingTemplate that selects the organization). The mirror always binds `agent-platform:organizations-admin`, never `cluster-admin`, and keeps the User and Group subjects whose names do not start with `system:`. A `cluster-admin` RoleBinding written by hand in the parent is not mirrored. A mirror now goes as soon as the deletion of its parent binding starts, also while a finalizer holds the binding. Nothing the chart renders changes: no value, no CRD schema, no RBAC rule and no flag of the operator is new.

### Operator action

- **None.** Expect an `agent-platform:organizations-admin` RoleBinding named after each rbac-operator `cluster-admin` binding with User or Group subjects in every organization namespace of that parent. To check: `kubectl -n <organization namespace> get rolebinding -l agent-platform.giantswarm.io/organization-object=organizations-admin-mirror`.
- **An installation that pins the BOM**: move `agent-platform-operator` to `0.2.0`.

## \<current\> → \<next\> (helm-controller before 1.4 keeps the pod-certificate volumes)

giantswarm/agent-platform#879: **helm-controller 1.4 (Flux 2.7) or later** is what drift detection of a workload that projects a `podCertificate` volume source (a Kubernetes 1.35 field) needs. helm-controller 1.3.0 (Flux 2.6) decodes a Deployment through API types that predate the field, so its drift correction re-applied `Deployment/kagent-controller` with the `substrate-podidentity` volume's source emptied (`{}`) one second after the 4.x upgrade, and the new ReplicaSet's pod crash-looped on `substrate: dial ate-api "dns:///api.ate-system.svc:443": context deadline exceeded`, masked while the previous ReplicaSet's pod kept serving. The component HelmReleases now leave `/spec/template/spec/volumes` of the releases' pod-certificate workloads out of drift detection whenever it is on (`mode: enabled` or `warn`): `Deployment/kagent-controller` in the kagent release (the target follows `kagent.fullnameOverride` or the chart's release-name fallback when renamed), and every Deployment, StatefulSet and DaemonSet of the substrate release should drift detection ever be turned on for it. The rules are appended to the entry's own `components.<name>.driftDetection.ignore`, so an installation's list keeps them. Helm's upgrades apply those volumes as the chart renders them; every other field of those workloads and every other object of the releases is still corrected.

### Operator action

- **None.** An installation that bridged the failure with its own ignore rule for `kagent-controller`'s volumes (`components.kagent.driftDetection.ignore`) can drop it; kept, it renders once.
- **A crash-looping `kagent-controller` after the upgrade** (`kubectl -n kagent get deploy kagent-controller -o json | jq '[.spec.template.spec.volumes[]|select(.projected)|.projected.sources]'` shows `[{}]`): after the new ignore rule has reached the kagent HelmRelease, force a Helm upgrade to restore the volume source: `flux reconcile helmrelease kagent -n <meta-namespace> --force` (use the rendered HelmRelease name and namespace if overridden). Changing only `spec.driftDetection.ignore` does not change the chart or values and therefore does not itself trigger a Helm upgrade; an ordinary reconcile leaves the ignored, already damaged volumes in place.

## \<current\> → \<next\> (agent-manager 2.22 and muster 5.61: the credential form is an explicit URL)

giantswarm/agent-platform#1312: the chart no longer derives agent-manager's `devPortal.url` from the portal's hostname, and an own `agent-manager.devPortal` fails the render. agent-manager 2.22.0 links a missing organization credential to `credentials.uiURL`, an HTTPS URL template with one `{operation}` placeholder, and its chart refuses `devPortal`. `components.agent-manager.versionRange` is `>=2.22.0 <3.0.0`, and `credentials` and `githubTokenExchange` fail the render on a lower floor. `components.muster.versionRange` is `>=5.61.0 <6.0.0`: muster passes a backend's `input_required` through to the caller (giantswarm/muster#1812), which carries agent-manager's credential elicitation. See [organization credentials](docs/organization-credentials.md).

### Operator action

- **Before the upgrade**, remove `agent-manager.devPortal` from the installation's values.
- Set `agent-manager.credentials.uiURL` to the form of the client that serves it once that client ships it (the portal: giantswarm/backstage#3364), and turn on `agentManager.route` for a client outside the cluster (see [organization credentials](docs/organization-credentials.md#credential-form)). Until then a missing credential is answered without a form link.
- **An installation that pins the BOM**: move `agent-manager` to `2.22.0` and `muster` to `5.61.0`. A pinned agent-manager floor below `2.22.0` fails the render once `credentials` or `githubTokenExchange` is set.

## \<current\> → \<next\> (the charts declare no model)

giantswarm/giantswarm-platform-manager#789: `kagent.providers`, `kagent.defaultModelConfig` and `kagent.modelConfigs` fail the render. The kagent release always carries `providers: false`, so the upgrade deletes `default-model-config` from the kagent namespace, and the connectivity release deletes every ModelConfig it rendered from `kagent.modelConfigs`.

### Operator action

- **Before the upgrade**, declare every model the agents use as a ModelConfig object in the installation's GitOps repository, next to its agents, and point every Agent and agent HelmRelease that names `default-model-config` at one of them. An entry of `kagent.modelConfigs` becomes:

  ```yaml
  apiVersion: api.kagent.dev/v1alpha3
  kind: ModelConfig
  metadata:
    name: anthropic-sonnet
    namespace: kagent
    annotations:
      agent-platform.giantswarm.io/is-default-model-config: "true"  # the entry with default: true
      ui.giantswarm.io/display-name: Anthropic Sonnet 4.6           # its displayName
  spec:
    provider: Anthropic
    model: claude-sonnet-4-6
    apiKeySecret: kagent-anthropic
    apiKeySecretKey: ANTHROPIC_API_KEY
    anthropic:
      promptCaching: true
      cacheTTL: 5m
  ```

  An entry's `promptCaching`, `cacheTTL`, `maxTokens`, `apiFormat`, `credentialType` and `baseUrl` go under the provider's block (`anthropic`, `openAI`, ...); an Anthropic entry inherited `kagent.providers.anthropic.config` before, so carry those keys over. Leave `baseUrl` out to ride the LLM listener with `llmRouting.enabled`. A ModelConfig of the same name that the connectivity release rendered is deleted by the upgrade; give the declared one another name, or let Flux recreate it on its next reconcile.
- **Remove** `kagent.providers`, `kagent.defaultModelConfig` and `kagent.modelConfigs` from the values. A Secret the kagent chart created from `kagent.providers.<name>.apiKey` goes with the upgrade too: pre-create the Secret the ModelConfig names.
- **A person's own ChatGPT login**: replace the `kagent.modelConfigs[]` entry with `credentialType: chatgptOAuth` and no `apiKeySecret` by the same ModelConfig declared with the agents; the chart wires the login wherever its prerequisites are on ([docs/chatgpt-login.md](docs/chatgpt-login.md)).

## \<current\> → \<next\> (the credential providers read Secrets only where bound)

giantswarm/agent-platform#1269: once `components.substrate.versionRange` selects Substrate 1.18.0 or later and `components.google-access-token-credential-provider.versionRange` the plugin 0.3.0 or later, their Secret readers are bound in the namespaces the credential grants name (every `allowedNamespaces` entry of `substrate.credentialProvider.namespacePolicies`) and, with `agentPlatformOrganizations.enabled`, by agent-platform-operator in every organization namespace. The providers already refused an actor a Secret outside its grants in their own process; what changes is that their ServiceAccounts can no longer read any other Secret of the cluster, a workload cluster's kubeconfig on a management cluster among them. An own `substrate.credentialProvider.rbac.namespaces` that leaves out a granted namespace makes the egress gateway answer that namespace's credentials with `403` (`not permitted to read secret <namespace>/<name>`).

### Operator action

- **None** for an installation on the default `namespacePolicies` (the platform namespace) or with the organizations on.
- **An installation whose own `namespacePolicies` name a namespace in `allowedNamespaces`**: the namespace must exist before the ranges move, since the Substrate and plugin releases create a RoleBinding in it; remove a grant of a namespace that is gone. An `agents-*` entry is left to agent-platform-operator while the organizations are on.
- **An installation whose own `namespacePolicies` grant namespaces by a label other than the organizations'**: nothing; the readers stay bound cluster-wide. To narrow them, list the namespaces in `substrate.credentialProvider.rbac.namespaces` (and `google-access-token-credential-provider.rbac.namespaces`).

## \<current\> → \<next\> (no runtime forwards the person's token)

giantswarm/giantswarm#38993: the platform Harness no longer sets `KAGENT_PROPAGATE_TOKEN`. A Session reaches muster with its Actor's JWT, which needs muster to trust the actor JWT and agent-manager to bind the Session (on whenever Agent Substrate is on, from the release that carries `make verify-actor-bearer`). A Session nobody bound (one created through the kagent UI or the controller API, not agent-manager) gets no muster tools.

### Operator action

- **Upgrade to the release where muster trusts the actor JWT without workspaces first**, and confirm a Session started through agent-manager reaches muster as its Actor (muster logs `actor_bearer` accepted).
- **An installation whose `kagent.harnesses[]` entries set `KAGENT_PROPAGATE_TOKEN`** (a claude or codex Harness): remove the variable from each entry's `env`. While it is set, that Harness's runtime still receives the person's token and forwards it to every MCP server of its agents.

## \<current\> → \<next\> (a HelmRelease in the kagent namespace is an agent release)

giantswarm/giantswarm#38840: the ValidatingAdmissionPolicy `agent-platform-platform-helmreleases` refuses, in the kagent namespace, a HelmRelease created or changed in its spec unless it installs the agent chart from the namespace's `agent` OCIRepository as `kagent.fluxServiceAccountName` (`kagent-flux`), sets none of `spec.chart`, `valuesFrom`, `postRenderers`, `kubeConfig`, `targetNamespace` and `storageNamespace`, and names as a git credential (`values.skillsGitAuthSecretRef.name`, or a `credentialRef` in `values.extraAgentSpec`) only the installation skills credential or a Secret its writer may `get`. A HelmRelease that already exists keeps running; only its next spec change is checked.

### Operator action

- **None** for an installation whose kagent HelmReleases all have agent-manager's shape. List the others with:

  ```sh
  kubectl get helmreleases -n kagent -o json | jq -r '.items[] | select(.spec.serviceAccountName != "kagent-flux"
    or .spec.chartRef.name != "agent" or (.spec | has("valuesFrom") or has("postRenderers") or has("chart")
    or has("kubeConfig") or has("targetNamespace") or has("storageNamespace"))) | .metadata.name'
  ```

- **An agent HelmRelease running as another ServiceAccount** (`kagent-controller`, say): set `spec.serviceAccountName: kagent-flux`. Helm upgrades the release in place, and the policy admits that change.
- **A HelmRelease in kagent that installs another chart**: move it out of the kagent namespace, together with a ServiceAccount and Role of its own.

## \<current\> → \<next\> (the tenants mode is removed)

giantswarm/agent-platform#1268: `tenants.organizations` is refused by both charts' schemas. agent-manager's tenant reconciler no longer keeps the `org-<name>` namespaces, muster no longer serves their MCP servers, and no policy of the platform selects `giantswarm.io/organization`. Organizations are AgentPlatformOrganizations (`agentPlatformOrganizations.enabled`), each with an organization namespace `agents-<name>-<random>`.

### Operator action

- **None** for an installation without `tenants.organizations.enabled`.
- **An installation with `tenants.organizations.enabled: true`** (graveler), in this order:
  1. Before the upgrade, read which Helm release owns the ClusterRole `agent-platform-tenant-flux`:

     ```sh
     kubectl get clusterrole agent-platform-tenant-flux -o jsonpath='{.metadata.annotations.meta\.helm\.sh/release-name}'
     ```

     The connectivity release is the Helm release of the connectivity HelmRelease (`kubectl get helmrelease -A | grep connectivity`, its `spec.releaseName` in `spec.targetNamespace`). When the command prints the connectivity release, or the role is not found, skip the hand-over below: the connectivity release renders the role whenever kagent is on, and from agent-manager 2.20 on agent-manager's chart renders no such role, so nothing moves (giantswarm/agent-manager#305). When it prints the agent-manager release, or prints nothing, hand the role to the connectivity release. The connectivity release upgrades before agent-manager (agent-manager waits for kagent, kagent for connectivity), so without the hand-over its upgrade fails on the object's Helm ownership and never gets past it. `<release>` and `<namespace>` are the connectivity release's `spec.releaseName` and `spec.targetNamespace`:

     ```sh
     kubectl annotate clusterrole agent-platform-tenant-flux --overwrite \
       helm.sh/resource-policy=keep \
       meta.helm.sh/release-name=<release> \
       meta.helm.sh/release-namespace=<namespace>
     ```

     Helm adopts an object only when it also carries `app.kubernetes.io/managed-by: Helm`. agent-manager's chart (2.x) puts that label on the role; check it, and set it if it is missing:

     ```sh
     kubectl get clusterrole agent-platform-tenant-flux -o jsonpath='{.metadata.labels.app\.kubernetes\.io/managed-by}'
     kubectl label clusterrole agent-platform-tenant-flux --overwrite app.kubernetes.io/managed-by=Helm
     ```

     The connectivity release adopts it, and the agent-manager release keeps it when it drops it from its manifest.

     Whether or not you handed the role over, remove `tenants.organizations` and any `agent-manager.tenants` and `muster.muster.mcpServersInAllNamespaces` from the installation's values.
  2. Turn `agentPlatformOrganizations.enabled` on with its prerequisites: kagent and Agent Substrate on, `kagent.fluxServiceAccountName`, `llmRouting.enabled` with a model whose provider the listener serves and `llmRouting.modelConfigPolicy.enabled` on an API server that serves `admissionregistration.k8s.io/v1` MutatingAdmissionPolicy, `global.domain` (or `agentPlatformOrganizations.apiHostnames`), muster's OAuth server on the `dex` provider with muster's MCP-server viewers, `musterMcpServerViewers` or `tenants.platform.users` while it is unset (muster lists the MCP servers as the person), and the kagent line with giantswarm/kagent-extensions#27 for the erasure.
  3. Create each organization through agent-manager's organization tools (`create_organization` in the parent `org-<name>`, then its members and its model). Two things decide when they answer:
     - From agent-platform 4.175.0 on, `components.agent-manager.versionRange` is `>=2.20.0 <3.0.0` (giantswarm/agent-platform#1298): from 2.20.0 on, agent-manager's chart leaves `agent-platform-tenant-flux` to the connectivity chart (giantswarm/agent-manager#305) and its organization tools write in commit mode (giantswarm/agent-manager#300).
     - That release turns agent-manager's `tenants.enabled` on with `agentPlatformOrganizations.enabled` (and sets `devPortal.url`); without it the organization tools answer `unsupported`. `agent-platform-tenant-flux` stays with the connectivity release: agent-manager's chart does not render it, so nothing moves and no hand-over is needed. graveler gets this range with this upgrade: no second upgrade is needed.
  4. Delete the old tenant agent objects in each `org-<name>` namespace: the agents' HelmReleases and the `agent` OCIRepository, the copies the reconciler kept (the Harness, the WorkerPool and its ServiceAccount, `default-model-config` and its key Secret, the workers' network policies, all labelled `agent-manager.giantswarm.io/tenant-object`), and the RoleBinding of the agents' Flux ServiceAccount. Their sessions do not move.

## \<current\> → \<next\> (the organization label, and the egress gateway reaches only muster's Gateway in the cluster)

giantswarm/agent-platform#1268: every policy of the organizations' namespaces and kagent's authorizer select `agent-platform.giantswarm.io/organization`, and the egress gateway `atenet-egress` loses its `kube-apiserver` rule and its rule to every in-cluster endpoint on 443 and 10443, which now names the pods of the Gateway muster's route attaches to.

### Operator action

- **An installation that sets `kagent.controller.authorization.namespaceSelector`**: remove the key; it is derived, and an own value that differs fails the render.
- **An agent that reaches an in-cluster endpoint on 443 or 10443 other than muster's Gateway, or the API server, through the egress gateway**: give it the endpoint's public name behind the Gateway, or reach it outside the agent. A server-side render that fails naming a pod on host networking: run the Gateway's proxy on pod networking, or point `ingress.parentRefs` at a Gateway that does.

## \<current\> → \<next\> (editors no longer write the agent chart's OCIRepository)

giantswarm/agent-platform#1267: `agent-platform:editor` and `agent-platform:admin` keep `get`, `list` and `watch` on `ocirepositories.source.toolkit.fluxcd.io` and lose `create`, `update`, `patch` and `delete`. agent-manager creates a namespace's `agent` OCIRepository as the caller when the first agent of that namespace is created, so in a namespace without one that first create is refused for a caller who holds no other right on OCIRepositories.

### Operator action

- **None** for an organization namespace: agent-platform-operator writes the OCIRepository as its own ServiceAccount.
- **A namespace bound to `agent-platform:editor` that has no `agent` OCIRepository yet** (the kagent namespace of a new installation, for one): create it once, as a cluster admin, before the first agent, or create the first agent as a person who holds OCIRepository writes there. `kubectl get ocirepository agent -n <namespace>` shows whether it exists.

## \<current\> → \<next\> (the agents' Flux identity holds a Role in place of `cluster-admin`)

The ServiceAccount `kagent.fluxServiceAccountName` (`kagent-flux`) is bound to the Role `kagent-flux-agent-releases` in the kagent namespace: the Generic agent chart 2.x kinds (`api.kagent.dev` Agents and RemoteMCPServers) and the Secret verbs of Helm's release storage. The RoleBinding `kagent-flux` to `cluster-admin` is removed by the upgrade. The agent-manager migrate run and its start hook run as `agent-platform-connectivity-agent-manager-migrate`.

### Operator action

- **None** for an installation whose kagent-namespace HelmReleases with `serviceAccountName: kagent-flux` all install the Generic agent chart (every agent the portal or agent-manager creates).
- **A HelmRelease in kagent that installs another chart as `kagent-flux`**: move it out of the kagent namespace with a ServiceAccount and Role of its own for the kinds that chart renders, before the upgrade (`agent-platform-platform-helmreleases` refuses any chart but the agent chart there).
- **A management cluster that applies its own copy of the RoleBinding `kagent-flux`** (outside this chart): remove that copy, or it binds `cluster-admin` again.

## \<current\> → \<next\> (agent-platform-mcps follows muster)

giantswarm/agent-platform#1185: the agent-platform-mcps release carries the agentgateway data plane's only route to muster, the route behind `/mcp`. `components.agent-platform-mcps` now has no `enabled` default and is on whenever muster is on; with muster on, an explicit `enabled: false` fails the render.

### Operator action

- **An installation that sets `components.agent-platform-mcps.enabled: true`**: none; the key can be dropped.
- **An installation that sets it to `false` with muster on**: drop the key. Its `/mcp` reached nothing; after the upgrade the agent-platform-mcps release renders the route.
- **An installation that leaves it unset**: none. The upgrade installs the agent-platform-mcps release, and `/mcp` reaches muster.

## \<current\> → \<next\> (`ingress.mode: muster-direct` is removed)

giantswarm/agent-platform#252: agentgateway in front of muster is the only ingress topology. Both charts' schemas accept `ingress.mode` only as `agentgateway-muster`; `muster-direct` fails the render. With muster on, `components.agentgateway.enabled` and `agent-platform-mcps.agentgateway.viaMuster` must stay `true` (their defaults).

### Operator action

- **None** for an installation on the default topology (every Giant Swarm installation): its render does not change. The key `ingress.mode: agentgateway-muster` still renders and can be dropped from the installation's values.
- **An installation that still sets `ingress.mode: muster-direct`**: drop the key and `components.agentgateway.enabled: false` / `agent-platform-mcps.agentgateway.viaMuster: false`, as in the step to agentgateway in front of muster below. Clients keep their URL; `/mcp` then goes through the agentgateway data plane.

## \<current\> → \<next\> (GitHub and GitLab sign-in side by side)

giantswarm/giantswarm#38672: with two or more workspace provider instances with person sign-in (`values.oauth.clientSecret`) and no own `workspace-manager.muster.mcpServer.auth.provider`, muster keeps one provider App per instance, and the workspace-manager's registration is no longer pinned to one App. An installation with one instance with sign-in renders as before.

### Operator action

- **None** for an installation with one instance with sign-in, or one that sets its own `auth.provider`.
- **An installation that adds person sign-in to a second instance**: each provider's OAuth application registers muster's callback, `<muster's public URL>/oauth/proxy/callback`, and its Secret carries `client-id` beside `client-secret`. A GitLab application lists exactly the scopes muster asks for (`values.oauth.scopes`, default `api read_user read_repository write_repository`). `muster.muster.oauth.mcpClient.enabled` is on. A person grants each provider's App once in muster; the GitHub grant made under the pin stays valid, since its App keeps the pin's issuer.

## \<current\> → \<next\> (Substrate 1.17.0: `tcp` egress rules, the actor JWT mint as `MintActorJwt`, agentgateway 2.6.5)

`components.substrate{,-crds}.versionRange` selects Substrate 1.17 (`>=1.17.0 <1.18.0`, was `>=1.14.0 <1.15.0`). The Substrate control plane, the atelet and the kagent WorkerPool roll in place to 1.17.0 (`ateom-gvisor:1.17.0`); the kagent CRDs and the kagent release are unchanged. 1.15, 1.16 and 1.17 stay on upstream v0.5.0-alpha2: 1.15 adds `ate_actor_stats_dns_queries_total`, 1.16 the `tcp` egress rule, 1.17 serves the actor JWT mint as `Control.MintActorJwt` and runs agentgateway 2.6.5 on the egress gateway, which mints through that name. No CRD, Postgres schema or snapshot layout changes (Substrate's `docs/upgrade.md`, "The 1.14 to 1.15 step", "The 1.15 to 1.16 step" and "The 1.16 to 1.17 step"): no migration, no snapshot reset, no manual step; conversations, goldens and durable volumes survive the roll.

- **During the roll** a 1.14 worker reports no DNS count, and a request path with a percent-encoded `/` gets only the host-wide credential until the egress gateway runs 1.17. While ate-api-server and the egress gateway run different releases, a request whose egress rule has an `actor_jwt` header source (a Session's caller credential, muster's actor bearer) is answered `500`; other egress rules are unaffected.
- **Metrics**: `atenet_router_egress_refused_total` is gone from the egress gateway's `metrics` port (it always read zero). An alert or dashboard on it moves to `agentgateway_atenet_egress_refusals_total` on the `stats` port.
- **`kubectl ate`**: the egress contract is `v0.4.0-alpha1+path-prefix+tcp`; a 1.14 or 1.15 `kubectl ate` and a 1.16 or 1.17 ate-api refuse each other's egress-policy writes. Use the `kubectl ate` of 1.17.

### Operator action

- **None** for an installation that follows the chart's ranges.
- **An installation that pins the BOM**: move `substrate` and `substrate-crds` to `1.17.0`.

## \<current\> → \<next\> (workspace-manager 0.11, muster 5.47: a disconnect revokes the grant at the provider)

giantswarm/muster#1597: `components.workspace-manager.versionRange` is `>=0.11.0 <0.12.0` and `components.muster.versionRange` `>=5.47.0 <6.0.0`. Both roll in place; no CRD, store or session format changes, and nobody signs in again. A person's `core_auth_logout` now revokes their grant of the pinned provider App at the provider's RFC 7009 endpoint, so the next connect asks for consent again.

### Operator action

- **A GitLab pin** (`workspace-manager.muster.mcpServer.auth.provider` naming a gitlab instance, its endpoints set by hand): add `authorizationServer.revocationEndpoint: https://<gitlab>/oauth/revoke`. Without it a disconnect logs `subject_grant_revocation_unsupported` and the token stays valid at GitLab until it expires. A GitHub pin needs nothing: GitHub has no RFC 7009 endpoint.
- **An installation that pins the BOM**: move `muster` to `5.47.0` and `workspace-manager` to `0.11.0`.

## \<current\> → \<next\> (Kubernetes 1.35 or later; the routing policies follow the served API)

The charts target Kubernetes 1.35 or later. The 1.30 render guard of self-management is gone. `agent-platform-connectivity` renders the `modelconfig-llm-routing` MutatingAdmissionPolicies and the `<release>-llm-routing-modelconfigs` post-install/post-upgrade hook Job (with the `api.kagent.dev` `modelconfigs` rule on the `<release>-hooks` ClusterRole) only where the API server serves `admissionregistration.k8s.io/v1` MutatingAdmissionPolicy, Kubernetes 1.36 and later; an offline `helm template` shows them with `--api-versions admissionregistration.k8s.io/v1/MutatingAdmissionPolicy`. 4.151.0 rendered them everywhere, and on Kubernetes 1.35 its connectivity upgrade failed at apply time.

### Operator action

- **None.** A connectivity HelmRelease that failed on 4.151.0 upgrades on its own once this release is selected.

## \<current\> → \<next\> (kagent 1.19: the controller authorizes each caller with Kubernetes RBAC)

giantswarm/agent-platform#706: `components.kagent{,-crds}.versionRange` is `>=1.19.0 <1.20.0`, and the kagent release gets `controller.authorization.mode: kubernetes`. kagent 1.19.0 is 1.18.0 plus giantswarm/kagent-upstream#633: in this mode a ServiceAccount token is authenticated with a TokenReview, and a list of every creator's Sessions (`ListSessions` with `all_creators`) needs `list` on `sessions.api.kagent.dev` cluster-wide. No database migration, no CRD change: a session stored by 1.18 resumes unchanged.

What changes for a person and for each caller:

- **Agents are visible by RBAC.** The controller asks the API server, with a SubjectAccessReview for the caller's user (`kagent.controller.auth.userIdClaim`, email) and groups (the `groups` claim, no prefix), whether the caller may see and run an agent. A person sees the agents of the kagent namespace (the platform tenant, bound to `tenants.platform.users`, `system:authenticated` by default) and of each Organization namespace (`giantswarm.io/organization`) where a RoleBinding gives them `agent-platform:user`, `:editor` or `:admin`. A person bound nowhere sees an empty list and cannot start a conversation.
- **Every creator's Sessions are refused for people.** No tenant role grants it. kagent's own UI shows "Showing only the conversations you started" on the agent page and "Not counted" on its Agents tab; its orphaned-conversations page shows an error. The Dev Portal asks only for the caller's own Sessions.
- **workspace-manager** calls with its projected ServiceAccount token. With workspaces on, the connectivity release binds its ServiceAccount to the ClusterRole `agent-platform:workspace-manager-sessions` (`list` on `sessions.api.kagent.dev`), and the kagent release's `controller.authorization.serviceAccountTokenAudience` follows `workspace-manager.kagent.tokenAudience` (`kagent` unless set; an own value that differs fails the render).
- **Only the platform's callers reach the controller's API port.** The kagent release's `controller.networkPolicy` is on: port 8083 admits kagent's UI, the agentgateway data plane (the Dev Portal, Slack through klaus-gateway, agent-manager and every call through the edge), Substrate's egress gateway (`atenet-egress`, the agents' calls) and, with workspaces on, workspace-manager. With `networkPolicy.enabled` the connectivity release already admitted only these; the kagent chart's policy now holds the same with the platform's policies off. Add a caller in `kagent.controller.networkPolicy.from` (NetworkPolicyPeers); `enabled: false` fails the render.

### Operator action

Before the upgrade, check:

- **Group bindings for every person who uses agents.** A person sees the platform tenant's agents through `tenants.platform.users` (`system:authenticated` by default, so nobody loses them). An agent in an Organization namespace is visible only to the groups a RoleBinding there binds to `agent-platform:user`, `:editor` or `:admin`. List them with `kubectl get rolebindings -A -o wide | grep agent-platform:` and add the missing ones in the installation's configuration before the upgrade.
- **The groups as the API server sees them.** The controller reviews the `groups` claim with no prefix and the email with no prefix, as Giant Swarm installations bind them. An installation whose API server sets `--oidc-groups-prefix` or `--oidc-username-prefix` sets `kagent.controller.authorization.groupsPrefix` or `.usernamePrefix` to the same value (agentlab: `oidc:`); another claim, `kagent.controller.authorization.groupsClaim`.
- **workspace-manager sends the token.** With workspaces on, `components.workspace-manager.versionRange` must select 0.10.0 or later (the chart's floor): from 0.10.0 the manager mounts the projected token of `workspace-manager.kagent.tokenAudience`. A floor below 0.10.0 fails the render in the kubernetes mode; such an installation keeps `noop` (below) until it moves. A BOM pin must also be 0.10.0 or later.
- **NetworkPolicy enforcement.** The controller trusts the user a caller names behind the edge, so the API port must be closed to every other pod. The installation's CNI must enforce Kubernetes NetworkPolicies (Cilium on Giant Swarm installations). Without enforcement, keep `noop`.
- **An installation that pins the BOM**: move `kagent` and `kagent-crds` to `1.19.0`, `kagent-crds` first or with it.

To keep today's behaviour (every signed-in caller sees and runs every agent) on one installation, set:

```yaml
kagent:
  controller:
    authorization:
      mode: noop
```

`noop` renders no controller NetworkPolicy and derives nothing; the connectivity release's own policies stay as before. Remove it once the checks above pass.

## \<current\> → \<next\> (Google access-token plugin 0.2.0: grants selected by label)

giantswarm/giantswarm#38622: `components.google-access-token-credential-provider.versionRange` is `>=0.2.0 <0.3.0`. The plugin rolls in place; with `agentPlatformOrganizations.enabled` it gets the derived selector grants the substrate release gets and a ClusterRole with `list` and `watch` on namespaces. Without the switch its grants are unchanged.

### Operator action

- **None** for an installation that follows the chart's ranges.
- **An installation that pins the BOM**: move `google-access-token-credential-provider` to `0.2.0`.

## \<current\> → \<next\> (kagent 1.18: no caller bearer to muster on a workspace Session)

giantswarm/giantswarm#38064: `components.kagent{,-crds}.versionRange` is `>=1.18.0 <1.19.0`. kagent 1.18.0 is 1.17.0 plus two harness changes. The claude, codex and omp Harnesses commit as the person of the turn. And the A2A gateway names a turn's actor-JWT hosts (muster's in-cluster host on a workspace Session, `controller.session.actorJWTProviders.muster`) to the runtime, and the claude Harness's MCP forwarder sends muster a placeholder bearer, which Substrate's egress gateway replaces with the Session Actor's JWT, instead of the caller's bearer; a turn whose every MCP server is on such a host holds no caller bearer and is not bounded by its `exp`. A Session without a workspace keeps the caller's bearer, as before. No database migration, no CRD change, no new value: a session stored by 1.17 resumes unchanged, with no snapshot reset and no manual step.

### Operator action

- **None** for an installation that follows the chart's ranges.
- **An installation that pins the BOM**: move `kagent` and `kagent-crds` to `1.18.0`, `kagent-crds` first or with it.

## \<current\> → \<next\> (Substrate 1.14.0: the Google access-token class is routed to the plugin)

`components.substrate{,-crds}.versionRange` selects Substrate 1.14 (`>=1.14.0 <1.15.0`, giantswarm/giantswarm#38547). The Substrate control plane, the atelet and the kagent WorkerPool roll in place to 1.14.0 (`ateom-gvisor:1.14.0`); the kagent CRDs and the kagent release are unchanged. 1.14.0's bundled credential provider serves `k8s.io` alone, and `substrate.credentialProvider.additionalProviders` sends `google-access-token.k8s.io` to `components.google-access-token-credential-provider`, deployed since 4.141.0. No persisted format changes (Substrate's `docs/upgrade.md`, "The 1.13 to 1.14 step").

- **A Vertex AI turn in the roll window fails closed**: between the Substrate pods rolling to 1.14.0 and the egress gateway reloading its configuration with the new provider list, a credential fetch for `google-access-token.k8s.io` that still reaches the bundled provider is refused and the turn fails. Sessions that started before keep their actors; the next turn after the reload reaches the plugin.

### Operator action

- **None** for an installation that follows the chart's ranges.
- **An installation that pins the BOM**: move `substrate` and `substrate-crds` to `1.14.0`; `google-access-token-credential-provider` stays where it is.
- **An installation that overrides `substrate.credentialProvider.additionalProviders`**: keep the `google-access-token.k8s.io` entry beside the `muster.giantswarm.io` one, or Vertex AI ModelConfigs stop resolving.

## \<current\> → \<next\> (kagent 1.17: muster's actor JWT on a workspace Session)

giantswarm/giantswarm#38607: `components.kagent{,-crds}.versionRange` is `>=1.17.0-rc.1 <1.18.0-0`. kagent 1.16 and 1.17 stay on 1.15's upstream pin and Substrate 1.12.1 contract; they add no database migration, and kagent-crds' only change is an additive ModelConfig field (the ChatGPT subscription login). A session stored by 1.15 resumes unchanged: no migration, no snapshot reset, no manual step; a suspended agent resumes with its conversation and its volumes. The kagent line's charts from 1.16.0 no longer carry the kagent-tools and kmcp subcharts. With muster trusting the actor JWT, the kagent release gets `controller.session.actorJWTProviders.muster` (muster's in-cluster host and audience): a workspace Session's calls to muster carry the Session Actor's JWT, which Substrate's egress gateway mints, and muster serves them as the Session's person.

### Operator action

- **None** for an installation that follows the chart's ranges.
- **An installation that pins the BOM**: move `kagent` and `kagent-crds` to `1.17.0-rc.1`, `kagent-crds` first or with it.
- **muster's `oauth.server.baseUrl` unset**: kagent gets no muster provider (its controller refuses one without an audience); set it, or `muster.muster.credentialProvider.actorBearer.audience`.

## \<current\> → \<next\> (Substrate 1.13.0: muster trusts the actor JWT)

giantswarm/muster#1572: `components.substrate{,-crds}.versionRange` is `>=1.13.0 <1.14.0` and `components.muster.versionRange` `>=5.45.0 <6.0.0`. The Substrate control plane, the atelet and the kagent WorkerPool roll in place to 1.13.0 (`ateom-gvisor:1.13.0`). 1.13 stays on 1.12's upstream pin and changes no persisted format, CRD, schema or snapshot layout: no migration, no snapshot reset, no manual step; a suspended agent resumes with its conversation and its volumes, and the goldens are kept. 1.13.0 adds `ate-idp-server` (two replicas, the Service `idp` on 443), which serves the issuer ate-api-server names in every actor JWT. With `workspaces.enabled` and Substrate on, muster verifies a Session's injected actor JWT against it (`muster.muster.credentialProvider.actorBearer`) and serves the call as the person the Session is bound to, only for a binding that lists the provider `muster`.

### Operator action

- **None** for an installation that follows the chart's ranges.
- **An installation that pins the BOM**: move `substrate` and `substrate-crds` to `1.13.0` and `muster` to `5.45.0`.
- **An own `substrate.ateApi.actorJWTIssuer`**: muster takes it as its issuer; an issuer set through `substrate.ateApi.extraArgs` moves to `ateApi.actorJWTIssuer` (Substrate's 1.12 to 1.13 step).
- **To keep muster from trusting actor JWTs**: `muster.muster.credentialProvider.actorBearer.enabled: false`.

## \<current\> → \<next\> (kagent 1.15.0: the workspace write path)

giantswarm/agent-platform#1096: `components.kagent{,-crds}.versionRange` is `>=1.15.0 <1.16.0`, kagent's releases of the 1.15 line. kagent 1.15.0 compiles a workspace Session's provider hosts into credential URIs of `kagent.controller.session.credentialAuthority`, which the chart already derives, so a workspace Session's git and provider API calls reach muster and act as the person. kagent-crds adds the `EgressPolicy` CRD (`egresspolicies.api.kagent.dev`), which the tenant admission already matches. The kagent-crds release applies it before the kagent release upgrades (`dependsOn`). Substrate stays on its 1.12 range. The ADK keeps credential headers out of the persisted session state, so a session stored by 1.13 resumes unchanged: no migration, no snapshot reset, no manual step. A suspended agent resumes with its conversation and its volumes. The 1.14 line's chart (`runtime: byo` Harness entries) comes with it.

### Operator action

- **None** for an installation that follows the chart's ranges.
- **An installation that pins the BOM**: move `kagent` and `kagent-crds` to `1.15.0`, `kagent-crds` first or with it.
- **`kagent.controller.session.brokers` in your values**: drop it. The 1.15 chart no longer reads it; `credentialAuthority` replaces it.

## \<current\> → \<next\> (the migrate run covers the Organization namespaces)

giantswarm/agent-platform#1089: with `tenants.organizations.enabled`, the connectivity release's `agent-manager migrate` run also covers every namespace labelled `giantswarm.io/organization`. An agent there that names the installation's skills credential (`tenant-credential-agent-manager-skills-token` or `agent-manager-skills-token`) from before the credential step keeps answering, but its next update stalls: `agent-platform-tenant-credential-refs` refuses Flux's apply and the HelmRelease is Stalled. The run moves such agents once agent-manager's migrate carries the tenant pass (giantswarm/agent-manager#191); the chart gives it the rights for that now. The run's pod template changes, so the upgrade starts it once more.

### Operator action

- **None.** The upgrade renders the ClusterRole, ClusterRoleBinding and ValidatingAdmissionPolicy `agent-platform-connectivity-agent-manager-migrate-tenants` and starts the run under its new hash.
- **A Stalled agent HelmRelease in an Organization namespace** names the refused Secret and the fix in its message. Once the run with the tenant pass has moved it, reconcile it: `flux -n <org-namespace> reconcile helmrelease <agent>`.

## 4.135.x → \<next\> (the Substrate workers follow the control plane's release)

giantswarm/agent-platform#822: the Substrate version has **one source, the release Flux resolves from `components.substrate.versionRange`**. The chart now sets `ateController.gvisorWorker.followRelease: true` on the substrate release, so ate-controller runs every gVisor pool on its own release's `ateom-gvisor`. A Substrate patch within the range (`1.12.0` → `1.12.1`) rolls the control plane, the atelet and the kagent worker pool together, with no chart release. Before, the pool followed the range's floor and waited for a chart release that moved it. The Substrate chart has defaulted the flag to `true` since `1.4.0`, so an installation on the chart's range renders the same pods as before. Only the substrate release's values gain the key.

The WorkerPool's `spec.workerImage` stays the floor's (`ateom-gvisor:1.12.0`). Its `status.workerImage` names what the pods run, and the condition `WorkerImageOverridden` is `True` while that is a later patch.

### Operator action

- **None** for an installation that follows the chart's range: the rendered pods are unchanged.
- **`substrate.ateController.gvisorWorker.followRelease: false` in your values**: drop it. It now fails the render, because the workers would run the floor beside a later patch's atelet.
- **Recognising it worked**: `kubectl -n kagent get workerpool kagent-default -o jsonpath='{.status.workerImage}'` and `kubectl -n ate-system get ds atelet -o jsonpath='{.spec.template.spec.containers[0].image}'` name the same Substrate version.

## 4.135.x → \<next\> (Substrate 1.12.0: the Organizations' credentials by label)

`components.substrate{,-crds}.versionRange` selects Substrate 1.12 from 1.12.0 (`>=1.12.0 <1.13.0`, giantswarm/agent-platform#1041). The Substrate control plane, the atelet and the kagent WorkerPool roll in place to 1.12.0 (`ateom-gvisor:1.12.0`); the kagent CRDs and the kagent release are unchanged. 1.12 stays on 1.11's upstream pin and changes no persisted format, CRD, schema or snapshot layout: no migration, no snapshot reset and no manual step. A suspended agent resumes with its conversation and its volumes. 1.12.0 brings:

- **Namespace policies by label** (giantswarm/substrate#456): a policy of the credential provider can carry an `ownNamespaceSelector` (each namespace it matches is read by the atespace of the same name only) or, beside `atespace`, an `allowedNamespaceSelector` (that atespace reads every namespace it matches). The provider matches a namespace's labels at each request, so a namespace created or labelled later needs no chart change and no restart. With a selector the chart adds the ClusterRole and ClusterRoleBinding `<release>-k8s-credential-provider-namespace-reader` (list and watch on namespaces).

With `tenants.organizations.enabled` the meta chart now uses them: the substrate release's `credentialProvider.namespacePolicies` gains an `ownNamespaceSelector` entry on `giantswarm.io/organization` Exists, and the same selector as `allowedNamespaceSelector` on the `ate-golden` entry. An agent in an Organization's namespace gets its model key, MCP headers and git credentials from its own namespace, and its template's golden actor from the same. The switch off, the policies are as before.

### Operator action

- **None.** The control plane, the atelet and the worker pool roll on the upgrade.
- **An installation with its own `substrate.credentialProvider.namespacePolicies` and the switch on**: the entries stay; the meta chart adds the selector to its `ate-golden` entry (an entry when there is none), so a `secretSelector` on that entry also narrows what `ate-golden` reads in the Organizations' namespaces. An `ate-golden` entry with an `allowedNamespaceSelector` on other namespaces fails the render: drop that selector.
- **An installation that keeps Substrate below 1.12.0 with the switch on** (an own `components.substrate.versionRange`, or a BOM pin): the render fails, because the older credential provider refuses the selectors at start. Move Substrate to 1.12.0 with the switch, or keep the switch off.
- **An installation that pins the BOM**: move `substrate` and `substrate-crds` to `1.12.0`; `kagent` and `kagent-crds` stay where they are.

## 4.135.x → \<next\> (kagent 1.13.0: the codex Harness)

`components.kagent{,-crds}.versionRange` is `>=1.13.0 <1.14.0`, kagent's releases of the 1.13 line (giantswarm/kagent-upstream#606). The kagent chart carries the codex-harness image's digest and accepts `runtime: codex` in `kagent.harnesses`. Same upstream pin as 1.12.0, no CRD field, API or persisted format changes: the kagent-crds and kagent releases roll in place, Substrate stays on 1.11.4, and a suspended agent resumes with its conversation. Nothing renders a codex Harness until an installation adds the entry.

### Operator action

- **An installation that opts into codex**: add a `kagent.harnesses` entry (`name: codex`, `runtime: codex`, its own `snapshotLocation`, `env` with `KAGENT_PROPAGATE_TOKEN: "true"`), its origins under `agent-manager.harness.egress.codex` (the forge and git hosts; the model host is not listed), and a Responses API ModelConfig for its agents (`kagent.modelConfigs[].apiFormat: responses`).
- **An installation that pins the BOM**: move `kagent` and `kagent-crds` to `1.13.0`, `kagent-crds` first or with it.

## 4.133.x → \<next\> (agent-manager 2.1.0: bounded get_session, the claude Harness egress guard)

`components.agent-manager.versionRange` selects agent-manager 2.x from 2.1.0 (`>=2.1.0 <3.0.0`), and the connectivity release's `agent-manager migrate` run takes the same image. `get_session` answers a bounded summary of each turn by default; a caller that reads `tasks` passes `detail: full` (giantswarm/agent-manager#150). `get_info`'s `namespaces.managed` lists only the namespaces where the caller may create agents (giantswarm/agent-manager#71). An agent on a Harness that runs Claude Code is refused when `agent-manager.harness.egress` has no entry for that Harness (giantswarm/agent-manager#148). The portal and the gateway read sessions from kagent and call neither field. The agent-manager chart's new keys (`tenants`, `muster.mcpServer.displayName`) default to off and `Agent Manager`. agent-manager keeps no state of its own: the release rolls in place, and the agents, their Sessions and their conversations stay as they are; the migrate run finds every release on the 2.x chart already and rewrites nothing.

### Operator action

- **An installation with its own claude Harness** (a `harnesses[]` entry with `runtime: claude` other than `claude`, `claude-go` or `claude-node`): add its origins under `agent-manager.harness.egress.<name>` (an empty list for none), or its agents' creates and updates are refused.
- **An installation that pins the BOM**: move `agent-manager` to `2.1.0`.

## 4.133.x → \<next\> (kagent 1.12.0: the Harness turn limits are withdrawn)

`components.kagent{,-crds}.versionRange` is `>=1.12.0 <1.13.0`, kagent's releases of the 1.12 line (giantswarm/kagent-upstream#502). The `Harness` API no longer declares `spec.claude.limits`: the claude harness runs a turn without the turn and budget caps, and the kagent-crds release drops the field from the CRD before the kagent release upgrades (`dependsOn`). The 1.12.0 kagent chart ignores `kagent.harnesses[].limits` and renders `claude: {}`, so an installation whose values still set it upgrades. Substrate stays on 1.11.4: kagent 1.12.0 is built against Substrate 1.11.1. No persisted format, schema or snapshot layout changes: a suspended agent resumes with its conversation.

### Operator action

- **An installation that sets `kagent.harnesses[].limits`**: drop the key after the upgrade; it has no effect from 1.12.0.
- **An installation that pins the BOM**: move `kagent` and `kagent-crds` to `1.12.0`, `kagent-crds` first or with it.
## 4.133.x → \<next\> (the Google access-token credential provider runs beside Substrate)

`components.google-access-token-credential-provider` deploys the Substrate credential provider plugin for the class `google-access-token.k8s.io` (giantswarm/substrate-credential-providers 0.1.0) in `ate-system`, following `components.kagent` (giantswarm/giantswarm#38547). Nothing is routed to it yet: the Substrate line's bundled provider still serves the class on 1.11, and the routing entry lands with the move to Substrate 1.12, which drops the bundled name.

### Operator action

- **None.** One Deployment, one Service and the policies appear in `ate-system`; Vertex AI ModelConfigs keep resolving through the bundled provider until the next Substrate floor move.
- **An installation that pins the BOM**: add `google-access-token-credential-provider: { versionRange: "0.1.0" }`.

## 4.133.x → \<next\> (Substrate 1.11.4: a CONNECT tunnel ends when the actor closes)

`components.substrate{,-crds}.versionRange` selects Substrate 1.11 from 1.11.4 (`>=1.11.4 <1.12.0`, giantswarm/agent-platform#1034). The Substrate control plane, the atelet and the kagent WorkerPool roll in place to 1.11.4 (`ateom-gvisor:1.11.4`); the kagent CRDs and the kagent release are unchanged. The patch is on 1.11.0's upstream pin and changes no persisted format, CRD, schema or snapshot layout: the step resets nothing, no migration, no snapshot reset and no manual step. A suspended agent resumes with its conversation and its volumes. 1.11.4 brings:

- **A CONNECT tunnel ends when the actor closes its connection**: atunnel's relay closes the router's side as soon as the actor stops sending, so a call to an actor that closed or reset its connection fails at once instead of waiting out its caller's deadline. The relay runs in the worker's ateom: an actor gets the fix once its worker runs 1.11.4.

### Operator action

- **None.** The control plane, the atelet and the worker pool roll on the upgrade.
- **An installation that pins the BOM**: move `substrate` and `substrate-crds` to `1.11.4`; `kagent` and `kagent-crds` stay where they are.

## 4.133.x → \<next\> (Substrate 1.11.3: a crashed actor is seen and recovered)

`components.substrate{,-crds}.versionRange` selects Substrate 1.11 from 1.11.3 (`>=1.11.3 <1.12.0`, giantswarm/agent-platform#1031). The Substrate control plane, the atelet and the kagent WorkerPool roll in place to 1.11.3 (`ateom-gvisor:1.11.3`); the kagent CRDs and the kagent release are unchanged. The patches are on 1.11.0's upstream pin and change no persisted format: the step resets nothing, no migration, no snapshot reset and no manual step. A suspended agent resumes with its conversation and its volumes. 1.11.1 to 1.11.3 bring:

- **A failed restore can be terminated**: atelet records an actor's sandbox before the restore, so a Terminate after a restore whose sandbox died tears it down instead of answering `failed to read sandbox record`.
- **A running actor's sandbox exit is reported**: ateom-gvisor watches the sandbox of every actor it hosts, and ate-api-server crashes the RUNNING actor whose sandbox exited, so a request to it no longer waits out its caller's deadline and the client's crash recovery starts.
- **A crashed actor's resume refusal is not resumable**, so a client recovers the actor instead of retrying the resume.

### Operator action

- **None.** The control plane, the atelet and the worker pool roll on the upgrade.
- **An installation that pins the BOM**: move `substrate` and `substrate-crds` to `1.11.3`; `kagent` and `kagent-crds` stay where they are.

## 4.132.x → \<next\> (Substrate 1.11.0: actor JWTs on egress)

`components.substrate{,-crds}.versionRange` selects Substrate 1.11 (`>=1.11.0 <1.12.0`, giantswarm/agent-platform#1023). The Substrate control plane, the atelet and the kagent WorkerPool roll in place to 1.11.0 (`ateom-gvisor:1.11.0`); the kagent CRDs and the kagent release are unchanged. 1.11 is the line on the same upstream pin as 1.10, so kagent 1.11 speaks its contract. The step resets nothing: no migration, no snapshot reset and no manual step. A suspended agent resumes with its conversation and its volumes, and a new conversation starts from the template's golden, which 1.11.0 keeps (its snapshot layout is 1.10.2's). 1.11.0 brings:

- **Actor JWTs on egress** (giantswarm/substrate#421): an egress rule whose `replace_headers` entry is `actor_jwt` carries the entry's prefix plus a JWT minted for the actor, with the entry's audiences and lifetime. A failed mint denies the request: `403` when the actor is gone, `503` when ate-api is unavailable or the mint timed out, `500` otherwise.
- **agentgateway 2.4.0** as the router and egress data plane (giantswarm/substrate#429), the agentgateway line's release that makes the same injection.
- **Busy worker marking** (giantswarm/substrate#425): ate-controller marks the worker pods that host actors with `karpenter.sh/do-not-disrupt: "true"` and `ate.dev/busy=true` (`substrate.ateController.busyWorker`, on by default in this chart from giantswarm/agent-platform#1016; `{}` turns it off). From this step on, a node roll waits for a busy worker's actors, or for the NodePool's `terminationGracePeriod`, before Karpenter drains its node.

### Operator action

- **None.** The control plane, the atelet and the worker pool roll on the upgrade.
- **An installation that pins the BOM**: move `substrate` and `substrate-crds` to `1.11.0`; `kagent` and `kagent-crds` stay where they are.

## 4.131.x → \<next\> (agent tenants: roles, the platform tenant)

With kagent on, the connectivity release renders the ClusterRoles `agent-platform:user`, `agent-platform:editor` and `agent-platform:admin` and binds the kagent namespace as the platform tenant; muster's MCPServers are listed to `tenants.platform.users` (giantswarm/agent-platform#706). Nothing a person sees changes until the kagent controller's authorizer is on.

### Operator action

- **An installation with a customer platform team**: name its group in `tenants.platformTeam` (RBAC subjects, with the installation's OIDC groups prefix). It becomes an editor in the kagent namespace and of muster's servers and workflows.

## 4.131.0 → \<next\> (kagent: releases only, from 1.11.4)

`components.kagent{,-crds}.versionRange` is `>=1.11.4 <1.12.0`, kagent's releases of the 1.11 line. 4.131.0's range started at a release candidate and so admitted the line's later candidates. An installation that followed one (1.11.5-rc.1) steps back to 1.11.4 on this upgrade: the two share their CRDs and database schema, nothing is migrated and no conversation ends. An installation with `gitops.prereleases` keeps following release candidates, as for every component.

### Operator action

- **None.**
- **An installation that pins the BOM**: move `kagent` and `kagent-crds` to `1.11.4`.

## 4.130.x → \<next\> (Substrate 1.10.2: the egress gateway retries a refused HTTP/2 stream)

`components.substrate{,-crds}.versionRange` selects Substrate 1.10 from 1.10.2 (`>=1.10.2 <1.11.0`, giantswarm/agent-platform#996). The Substrate control plane, the atelet and the kagent WorkerPool roll in place to 1.10.2 (`ateom-gvisor:1.10.2`); the kagent CRDs and the kagent release are unchanged. 1.10 is the line on the same upstream pin as 1.9, so kagent 1.11, built against Substrate 1.9.0, speaks its contract. The step resets nothing: no snapshot reset and no manual step. A suspended agent resumes with its conversation and its volumes, and a new conversation starts from the template's golden, kept or re-taken on the new workers. 1.10.2 brings:

- **The router and the egress gateway run agentgateway 2.3.6** (giantswarm/substrate#401): a request the upstream refused before processing it (a refused HTTP/2 stream, or one above the upstream's `GOAWAY`) is retried once on a fresh connection. Before it, an actor's `git-upload-pack` to github.com was answered `503` when a pooled connection the upstream was closing refused its stream.
- **Suspend, pause and release survive their worker going away**: the lifecycle RPCs answer `NotFound` only for a missing actor, a suspend or pause whose worker is deleted under it commits instead of failing, and a suspended or paused actor carries no stale crash record.
- **A golden take whose sandbox did not take the actor's network is retaken** (giantswarm/substrate#418): the boot fails at once naming the cause, a transient crash, and the template reconciler retakes the golden instead of failing the template for good with `GoldenActorCrashed`; a resume that crashed for it returns the actor to its snapshot.

### Operator action

- **None.** The control plane, the atelet and the worker pool roll on the upgrade.
- **An installation that pins the BOM**: move `substrate` and `substrate-crds` to `1.10.2`; `kagent` and `kagent-crds` stay where they are.

## 4.128.x → \<next\> (kagent 1.11: its tables move to the `kagent` schema)

`components.kagent{,-crds}.versionRange` selects kagent 1.11 from 1.11.3-rc.2 (`>=1.11.3-rc.2 <1.12.0-0`; the kagent line on upstream `main@92dd6caa`). A range on a release candidate's floor renders the release tag filter, so Flux resolves releases and release candidates only, never the line's branch builds, and the `-0` upper bound keeps 1.12's candidates out. 1.11.3-rc.2 keeps the legacy `kagent.dev/worker-pool` label on the chart's WorkerPool beside the two new ones (giantswarm/kagent-upstream#534), so a Session open across the step resumes on its first turn instead of waiting for a worker, and the UI accepts the gRPC-Web content type an Envoy `grpc_web` filter rewrote (giantswarm/kagent-upstream#532). `components.substrate{,-crds}.versionRange` selects Substrate 1.9 from 1.9.0, the release kagent 1.11 requires: the Substrate control plane, the atelet and the kagent WorkerPool roll to 1.9.0 (`ateom-gvisor:1.9.0`) with it. kagent 1.11 keeps its tables in a `kagent` schema instead of `public`. At its first start the controller moves an installation's tables, sequences and migration tracking from `public` into `kagent` in one transaction under its migration lock, and adds the push notification tables a database migrated before 1.11 lacks (giantswarm/kagent-upstream#456). The step resets nothing: every Agent, Session, conversation and memory is kept, and a second start changes nothing. pgvector stays in `public`, where the CNPG Database creates it as the superuser: the meta chart sets `kagent.database.postgres.vectorSchema: public`, because kagent's role cannot move an extension it does not own, and kagent's own default `extensions` would stop the controller (`must be owner of extension vector`).

### Operator action

- **None** for an installation on the platform's CloudNativePG database (`postgres.enabled`), the fleet's shape.
- **An installation on the kagent 1.10 chart's bundled PostgreSQL** (no `postgres.enabled`, no own `kagent.database.postgres` connection): the render now fails naming CloudNativePG, and the release stays on its current version. The 1.11 chart deploys no PostgreSQL, and its upgrade would delete the bundled claim `kagent-postgresql` with every conversation. Move the data to the platform's Cluster (or an own database) first, then turn `postgres.enabled` on.
- **An installation that overrides `kagent.database.postgres`**: keep `vectorSchema: public` unless pgvector's owner moved it to another schema first.
- **An installation that pins the BOM**: move `kagent` and `kagent-crds` to `1.11.3-rc.2`, and `substrate` and `substrate-crds` with them to the Substrate 1.9 release of the range.
- **A rollback to kagent 1.10** after the move finds `public` empty: move the tables back first, as kagent's chart README describes.
- **A step to 1.11 after a rollback that did not move the tables back**: the 1.10 controller created a fresh set in `public`, and 1.11 refuses to start (`tables are split between two schemas`). Keep the copy that holds the newer conversations (normally `public`, where 1.10 wrote last), rename the other schema aside (`ALTER SCHEMA kagent RENAME TO kagent_aside`), and start 1.11 again: it moves the kept copy into `kagent`.

## 4.127.x → \<next\> (klaus-gateway 4.3.0: Slack Sessions start through start_session)

`components.klaus-gateway.versionRange` selects klaus-gateway from 4.3.0. The gateway starts every thread's Session through agent-manager's `start_session` as the person, without a message (giantswarm/klaus-gateway#446), and needs agent-manager 1.13.0, the floor of the entry below; a thread already bound keeps its Session and conversation. With `workspaces.enabled` the meta chart derives `klausGateway.workspaces.toolsPrefix` onto the release. The gateway keeps its link and routing stores as they are: the release rolls in place.

### Operator action

- **None.**
- **An installation that pins the BOM**: move `klaus-gateway` to `4.3.0` together with `agent-manager` `1.13.0`.

## 4.127.x → \<next\> (agent-manager 1.13.0: start_session without a first message)

`components.agent-manager.versionRange` selects agent-manager from 1.13.0, and the connectivity release's `agent-manager migrate` run takes the same image. `start_session`'s `message` is optional (giantswarm/agent-manager#138): without it agent-manager creates the Session and answers it without a turn, and the caller sends the first message itself; with it the call behaves as before. The MCP endpoint refuses a request body over 1 MiB, the bound the REST API already applies (giantswarm/agent-manager#141). The portal and the gateway start every Session through `start_session` and rely on the create-only form. The agent-manager chart takes no new value, and agent-manager keeps no state of its own: the release rolls in place, and the agents, their Sessions and their conversations stay as they are.

### Operator action

- **None.**
- **An installation that pins the BOM**: move `agent-manager` to `1.13.0`.

## 4.127.x → \<next\> (agent-manager 1.12.0: start_session in a workspace)

`components.agent-manager.versionRange` selects agent-manager from 1.12.0 (giantswarm/agent-manager#134), and the connectivity release's `agent-manager migrate` run takes the same image. `start_session` takes a workspace grant and starts the Session in the workspace's volume; without one it starts the Session as before. The agent-manager chart takes no new value, and agent-manager keeps no state of its own: the release rolls in place, and the agents, their Sessions and their conversations stay as they are.

### Operator action

- **None.**
- **An installation that pins the BOM**: move `agent-manager` to `1.12.0`.

## 4.127.x → \<next\> (kagent 1.10.0: Sessions set up on workspace volumes)

`components.kagent{,-crds}.versionRange` selects kagent 1.10 from 1.10.0 (giantswarm/agent-platform#950). The kagent CRDs, the database schema and the Substrate contract are unchanged from 1.8: the controller, UI and Harness images roll in place, every AgentTemplate re-snapshots once on the new Harness image, and a suspended Session resumes with its conversation and its files. From 1.10.0 a Session on a workspace volume works in its own session directory with the turn's repositories cloned from the volume's mirrors, and the agent can clone any mirror itself.

### Operator action

- **None.** No reset and no migration step.
- **An installation that pins the BOM**: move `kagent` and `kagent-crds` to `1.10.0`.

## 4.127.x → \<next\> (Substrate 1.8.2: snapshots migrate on the roll)

`components.substrate{,-crds}.versionRange` selects Substrate 1.8 from 1.8.2 (giantswarm/agent-platform#918, giantswarm/substrate#292). The Substrate control plane, the atelet and the kagent WorkerPool roll in place to 1.8.2 (`ateom-gvisor:1.8.2`); the kagent CRDs and the kagent release are unchanged. Substrate 1.8 lays a snapshot out as one tar per container and one per durable volume (giantswarm/substrate#260), and from 1.8.1 the line migrates what 1.7 wrote by itself:

- **Each actor's durable snapshot in the 1.7 layout is converted on its first resume** (giantswarm/substrate#277): a suspended agent resumes with its conversation and its volumes.
- **Every ActorTemplate's golden written in the old layout is re-taken on the new workers** (giantswarm/substrate#282). A new conversation created while its golden is re-taken answers `Unavailable` and succeeds on retry.
- **A golden take or a session resume a rolling worker pool interrupts is retried** (giantswarm/substrate#294, giantswarm/substrate#297): a take that meets a draining worker, an atelet without an IP, a missing ateom socket or a cancelled wakeup probe is taken again instead of ending in a terminal `GoldenActorCrashed`, and a terminal golden error an installation on 1.8.1 recorded is cleared when 1.8.2 starts, so its goldens are re-taken on the step as well. A resume Substrate refuses up front while no worker is free is retried by kagent only from the release that carries giantswarm/kagent-upstream#412.

1.8 also brings the egress gateway's Google access token provider, which a Vertex AI agent on the Substrate runtime needs (giantswarm/substrate#250), and the egress gateway's bounded ephemeral storage: the chart renders the bound itself, so the substrate HelmRelease's postRenderer patch is gone.

### Operator action

- **None.** No snapshot reset and no manual step: the conversion and the re-take run on the roll.
- **An installation that pins the BOM**: move `substrate` and `substrate-crds` to `1.8.2`, never `1.8.0`, which refuses a 1.7 snapshot on restore and re-takes no golden, nor `1.8.1`, whose golden take a worker drain ends for good; `kagent` and `kagent-crds` move to `1.10.0` with the kagent entry above.

## 4.127.x → \<next\> (the workspace grant signing key)

giantswarm/agent-platform#935: with `workspaces.enabled`, provider instances and `oauth.enabled`, the connectivity release creates its own grant signing key Secret, `workspaceManager.grantKey.secretName` (`workspace-manager-grant-keys`) with the entry `workspaceManager.grantKey.key` (`key-1`), kept across upgrades and on uninstall, and the meta chart names it in `workspace-manager.grant.signingKey` for the manager, which then serves `authorize_workspace` and its key set. An installation that references a Secret of its own there keeps it: the release creates nothing for a reference to another Secret than its own, and never replaces a Secret it does not own (giantswarm/agent-platform#944).

### Operator action

- **None.** A `workspace-manager.grant.signingKey` of the installation's own stays as set and its Secret untouched; an installation that set none gets the release's Secret and reference on the upgrade, and the manager starts signing grants with it. `workspaceManager.grantKey.create: false` leaves both the Secret and the reference to the installation.

## 4.126.x → \<next\> (Substrate follows `gitops.prereleases`)

giantswarm/agent-platform#795: `components.substrate{,-crds}` no longer set `prereleases: false`. From Substrate 1.4.0 on, ate-controller runs every gVisor pool on the ateom-gvisor of its own release (`ateController.gvisorWorker.followRelease`, on by default; giantswarm/substrate#114), so a release candidate's atelet and worker are one build. That was the reason for the opt-out (giantswarm/agent-platform#796). An installation on stable releases renders byte for byte as before.

### Operator action

- **None** on stable releases.
- **Uninstalling the kagent release deletes the platform Harness** (giantswarm/agent-platform#925). From kagent 1.8.1 on, which `>=1.8.0 <1.9.0` resolves to, the chart renders its Harness without `helm.sh/resource-policy: keep` (giantswarm/kagent-upstream#371), and the keep stays on the CRDs only. The kept Agents stay, but nothing runs them until a reinstall renders the Harness again. They name it by `spec.harnessRef`, so they run again untouched. A Harness deleted by hand still comes back on the release's next reconcile.
- **An installation with `gitops.prereleases: true`**: its Substrate control plane and workers now follow the line's release candidates within `>=1.7.0 <1.8.0`, as its other components already do. To keep Substrate on stable releases, set `components.substrate.prereleases: false` and `components.substrate-crds.prereleases: false`.

## 4.125.x → \<next\> (kagent 1.8.0)

`components.kagent{,-crds}.versionRange` selects kagent 1.8 from 1.8.0; `components.substrate{,-crds}.versionRange` stays on Substrate 1.7, the release kagent 1.8.0 is built against. The release installs over 1.7.0 in place: the kagent CRDs are unchanged, the Substrate control plane and the kagent WorkerPool stay on `ateom-gvisor:1.7.0`, the controller and UI roll to 1.8.0 and every AgentTemplate re-snapshots once on the new Harness image. A Session's egress policy no longer carries the template's artifact credentials: a skill or plugin source's credential reaches its host on the golden boot's fetch only.

### Operator action

- **An installation that pins the BOM**: move `kagent` and `kagent-crds` to `1.8.0`; `substrate` and `substrate-crds` stay at `1.7.0`.

## 4.124.x → \<next\> (kagent 1.7.0)

`components.kagent{,-crds}.versionRange` selects kagent 1.7 from 1.7.0; `components.substrate{,-crds}.versionRange` stays on Substrate 1.7, the release kagent 1.7.0 is built against. The release installs over 1.6.0 in place: the kagent CRDs are unchanged, the Substrate control plane and the kagent WorkerPool stay on `ateom-gvisor:1.7.0`, the controller and UI roll to 1.7.0 and every AgentTemplate re-snapshots once on the new Harness image. A Vertex AI ModelConfig (`AnthropicVertexAI`, `GeminiVertexAI`) with `apiKeySecret` now compiles for the Substrate runtime, binding a Google access token the Substrate egress gateway mints from the service account key in that Secret; the provider that mints it ships with the Substrate line from 1.8.0, so a Vertex agent on Substrate waits for the Substrate range's next move.

### Operator action

- **An installation that pins the BOM**: move `kagent` and `kagent-crds` to `1.7.0`; `substrate` and `substrate-crds` stay at `1.7.0`.

## 4.123.x → \<next\> (kagent 1.6.0 and Substrate 1.7.0)

`components.kagent{,-crds}.versionRange` selects kagent 1.6 and `components.substrate{,-crds}.versionRange` Substrate 1.7 from 1.7.0. kagent 1.6 is built against Substrate 1.7: on a 1.6 Substrate every agent reports `Ready=False ActorTemplateRejected` (`unknown field with protobuf tag 10001`), so the two ranges move in one release and an installation that pins them moves both pins together. Both install over their predecessors in place: the kagent CRDs are unchanged, the Substrate control plane and the kagent WorkerPool roll to `ateom-gvisor:1.7.0`, and every AgentTemplate re-snapshots once on the new worker and Harness image. The Go ADK's bash tool runs commands on an allowlisted environment: a skill that read a provider key or a `KAGENT_*` value from its environment no longer sees it.

### Operator action

- **An installation that pins the BOM**: move `kagent` and `kagent-crds` to `1.6.0` and `substrate` and `substrate-crds` to `1.7.0` in the same change.

## 4.122.x → \<next\> (the capz snapshot-store identity holds one assignment, on the storage account)

With `kagent.harness.snapshotStore.crossplane.provider: capz` the s3proxy identity's role assignments change from Storage Blob Data Contributor on the container plus Storage Blob Delegator on the account to one Storage Blob Data Contributor on the storage account (`<identity>-account-role-assignment`, wrapping the RoleAssignment `<identity>-account`). Storage Blob Data Contributor carries `generateUserDelegationKey`, the action the golden tag's server-side copy needs, when it is assigned at the account; a Crossplane identity whose role-assignment right is bound to the data roles by an ABAC condition (a customer's management identity under Role Based Access Control Administrator with constrained delegation) could not assign the Delegator role, and the store never served a copy there.

### Operator action

- None: Helm removes the two Objects `<identity>-role-assignment` and `<identity>-delegator-role-assignment` and creates the new one; Crossplane deletes the two role assignments and creates the one. Azure propagates the change within minutes; a snapshot read or write the façade answers with 403 in that window is retried by Substrate. A Delegator Object that never synced (the 403 above) is removed with no external resource to delete.
- A customer's Crossplane identity must be allowed to assign Storage Blob Data Contributor (`ba92f5b4-2d11-453d-a403-e96b0029c9fe`) on the platform's storage account; nothing else is assigned for the store.

## 4.121.x → \<next\> (kagent 1.5.0 and Substrate 1.6.1)

`components.kagent{,-crds}.versionRange` selects kagent 1.5 (the kagent line on upstream `v1.0.0-alpha9`) and `components.substrate{,-crds}.versionRange` Substrate 1.6 from 1.6.1 (the line on kagent-dev/substrate `v0.4.0-alpha1`; 1.6.1's worker keeps only the cluster's search domains in the sandbox's resolv.conf, giantswarm/substrate#216). kagent 1.5.0 fetches private git skill and plugin sources again (giantswarm/kagent-upstream#252). Both releases install over their predecessors in place: the kagent and Substrate CRDs change only in their descriptions.

- **Substrate's database.** ate-api-server 1.6 runs `SET ROLE` on every connection. On the platform Cluster (the fleet) the meta chart sets both roles to `postgres.applicationDatabase.owner`, the role the derived DSN logs in as; nothing to do. On its first start against a 1.5 database, ate-api-server moves the line's own migration into a ledger of its own (`fork_schema_migrations`), once, in one transaction.
- **kubectl-ate.** A 1.5 kubectl-ate refuses a 1.6 server (the egress-policy contract is `v0.4.0-alpha1`); use the 1.6 one.
- **The sandbox's pause image comes from gsoci** (giantswarm/agent-platform#881; the floor is 1.6.3 from the release that carries it). Substrate's `SandboxConfig gvisor-default` pulled its root container from `registry.k8s.io`, which redirects to a Google Artifact Registry host; from 1.6.3 the image is `substrate.images.pause`, held at `gsoci.azurecr.io/giantswarm/pause:3.10.2@sha256:f548e0e8…`, the same digest, so existing snapshots restore unchanged. An installation whose egress admits only gsoci needs no exception for `registry.k8s.io` or `*.pkg.dev` any more; an installation that patched the SandboxConfig by hand to the gsoci pause drops the patch: the release renders the same reference. A golden snapshot taken before the move keeps the reference its manifest recorded (atelet rebuilds a snapshot with the sandbox it was captured from), so on a node that never pulled it a restore of such a golden still reaches `registry.k8s.io`; the template's next re-snapshot (a Harness or template change) records the gsoci one.

### Operator action

- **An installation whose Substrate uses an external database by value** (`substrate.postgres.connectionString`): rename the key to `substrate.postgres.readWriteConnectionString`. The render fails until it is renamed.
- **An installation whose Substrate uses an external database** (by value or by `substrate.postgres.connectionStringSecretRef`): set `substrate.postgres.readWriteRole` and `substrate.postgres.ownerRole` to roles the connection's user may assume, usually its own. The chart's default, `postgres`, fails every connection unless that user is a member of `postgres`.

## 4.120.x → 4.121.0 and later (the kagent line crosses to `api.kagent.dev` on a fresh database)

giantswarm/agent-platform#857: from 4.121.0, `components.kagent{,-crds}.versionRange` selects kagent 1.4 (the `api.kagent.dev` line). Its controller refuses a database that holds the 1.x schema. The meta chart therefore refuses the upgrade while the running `kagent-controller` is on 1.x and the Secret behind `kagent.database.postgres.urlFile` is still the one it runs on. The refusal comes before any component release moves.

### Operator action

- **Every installation that runs kagent 1.2.x.** In the values that move it to 4.121.0 or later, add the fresh database and mount its derived Secret in place of the old one:

  ```yaml
  postgres:
    databases:
      kagent-v3:
        enabled: true
        name: kagent_v3
        extensions: [vector]
        reclaimPolicy: retain
        component: kagent
        secretNamespaces: []
  kagent:
    controller:
      volumes:
        - name: cnpg-dsn
          secret:
            secretName: <postgres.clusterName>-kagent-v3-app   # was <postgres.clusterName>-kagent-v2-app
            items: [{ key: uri, path: uri }]
  ```

  The connectivity release creates the database and derives its Secret before the kagent release upgrades (kagent depends on it), so the 1.4 controller starts on the empty database and lays its own schema. The 1.x database `kagent_v2` stays (`reclaimPolicy: retain`) for the retention period. Every session is lost; Agents come back with their producers.
- **Every installation whose Substrate runs the 1.3.x line on the platform's CNPG Cluster.** Substrate 1.5 does not migrate the 1.3 schema (ate-api-server crash-loops on `relation tuple already exists`). On a meta chart release that carries `postgres.substrateDatabase`, add a fresh Substrate database in the same values and name it there; the `substrate` database stays (`reclaimPolicy: retain`):

  ```yaml
  postgres:
    substrateDatabase: substrate-v2
    databases:
      substrate-v2:
        enabled: true
        name: substrate_v2
        component: substrate
        reclaimPolicy: retain
        secretNamespaces: [ate-system]
  ```
- **An installation on the kagent chart's bundled Postgres** (`kagent.database.postgres.bundled.enabled: true`, no CNPG Cluster): point the controller at another database of the same instance, so the bundled instance stays and the 1.x database `kagent` stays beside it. The instance's maintenance database `postgres` is empty:

  ```yaml
  kagent:
    database:
      postgres:
        url: "postgres://kagent:$(POSTGRES_PASSWORD)@kagent-postgresql.<kagent namespace>.svc:5432/postgres?sslmode=disable"
    controller:
      envFrom:
        - secretRef:
            name: kagent-postgresql   # the bundled instance's password Secret; with url set the chart no longer injects POSTGRES_PASSWORD itself
  ```

  The meta chart treats a changed `kagent.database.postgres.url` as the fresh database, as it does a new Secret behind `urlFile`.
- **Hand-written kagent objects** in the installation's gitops repository (a ModelConfig, ModelProviderConfig, RemoteMCPServer or AgentTemplate no chart renders) move to `apiVersion: api.kagent.dev/v1alpha3` with the crossing. The line's controller resolves only that group, so an Agent naming a `kagent.dev` ModelConfig stays `ResolvedRefs=False`.
- **To stay on 1.2 for now:** pin the meta chart below 4.121.0. Holding only `components.kagent{,-crds}` below 1.3.0 is not a supported shape: the rest of the line moves with 4.121.0 (Substrate 1.5, agent-manager 1.10, klaus-gateway on the Session API), and kagent 1.2 has not run agents on it.
- **An installation that already took 4.121.0 on its 1.x database** (kagent HelmRelease looping between `context deadline exceeded`, `no Harness with the name "kagent" found` and `no ConfigMap with the name "kagent-ui" found`; the 1.2 controller still serving): apply the values above. They change the kagent HelmRelease's spec, so helm-controller starts a new upgrade with fresh remediation counters. That upgrade starts the 1.4 controller on the fresh database and adopts the half-applied objects (the `kagent-ui` ConfigMap, the `api.kagent.dev` Harness), which carry the release's own labels. Do not roll Helm back. The kagent release's rollback attempts can starve the meta chart release's interval, so request its reconcile once the values have merged (`flux reconcile helmrelease <meta release> -n <gitops namespace>`, or the `reconcile.fluxcd.io/requestedAt` annotation).
- **Recognising it worked**: the kagent HelmRelease is Ready on 1.4.x; `kubectl -n kagent logs deploy/kagent-controller | grep -i migrat` shows migrations on the empty database, not the 1.x refusal; `kubectl -n kagent get harnesses.api.kagent.dev kagent` exists.

## \<current\> → \<next\> (the Substrate floor is `1.3.1`: worker and atelet move together)

giantswarm/substrate#105: `components.substrate{,-crds}.versionRange` is `>=1.3.1 <1.4.0`. 1.3.1 bounds the golden actor's crash restarts during a pool roll (a template's golden is re-snapshotted instead of lost) and reaps the `runsc` children a worker leaves behind. The kagent WorkerPool's worker image follows the floor, so a `1.3.1` atelet resolved by the old range ran beside a `1.3.0` worker until this release.

### Operator action

- **None** for an installation on the defaults. The upgrade rolls the kagent WorkerPool once onto `ateom-gvisor:1.3.1`, one worker at a time under the budget; a turn in flight on a replaced worker is lost.
- **Recognising it worked**: `kubectl -n <kagent namespace> get workerpool kagent-default -o jsonpath='{.spec.workerImage}'` ends in `ateom-gvisor:1.3.1`.

## \<current\> → \<next\> (agentgateway in front of muster by default)

giantswarm/agent-platform#252: both charts default to `ingress.mode: agentgateway-muster` with `components.agentgateway.enabled: true` and `agent-platform-mcps.agentgateway.viaMuster: true`. An installation that left the three keys at their defaults moves from `muster-direct` to agentgateway: the agentgateway component and its CRDs install, the data-plane `Gateway`, `AgentgatewayParameters` and data-plane NetworkPolicies render, and `/mcp` on the muster hostname routes through agentgateway to muster. Clients keep their URL; OAuth discovery stays on muster's `/` route.

### Operator action

- **Nothing**, where the installation already sets the agentgateway-muster keys (Giant Swarm's fleet does, from the shared configuration) or is fine moving to agentgateway.
- **To stay on muster-direct** for now, set all three keys: `ingress.mode: muster-direct`, `components.agentgateway.enabled: false`, `agent-platform-mcps.agentgateway.viaMuster: false`. Setting the mode alone fails the render, naming `components.agentgateway.enabled`. `muster-direct` has since been removed (step `ingress.mode: muster-direct` is removed, above).
- **A slice release beside the platform's release** (`components.muster.enabled: false` on the installation's own cluster) sets `components.agentgateway.enabled: false`, as `examples/serving-slice.yaml` does: the platform's release owns the agentgateway controller and its CRDs there, and the slice would otherwise render a second agentgateway release. A release without muster renders no data plane whatever `ingress.mode` says.

## \<current\> → \<next\> (the portal registers no agent-deployment template)

giantswarm/backstage-catalogs#705: the Dev Portal creates agents through agent-manager's MCP tools, so the connectivity chart's app-config no longer registers giantswarm/backstage-catalogs' `templates/agent-deployment/template.yaml` as a catalog location, and `backstage.catalogs` is gone from both charts. The cilium Backstage policy opens only `api.github.com` on 443, for skill discovery, while `backstage.skillsRepositories` is set.

### Operator action

- **Remove `backstage.catalogs`** from the installation's values if it is set: the meta chart's render fails naming the key while it is left.
- Nothing else. The app-config changes, so the config-reload hook rolls the Backstage pod once.
## \<current\> → \<next\> (the kagent line on `api.kagent.dev`)

The kagent line moves to the API group `api.kagent.dev` (version `v1alpha3` unchanged): an agent is an `Agent` that names its `Harness` by `spec.harnessRef` and carries its `AgentTemplate` inline or by `templateRef`; the `Harness` has no `allowedAgentTemplates` selector and the admission label `agent-platform.giantswarm.io/harness` means nothing to the platform; a conversation is a `Session` of an `Agent` (the controller's `SessionService`, in place of `AgentInstanceService`). The connectivity chart renders its catalog (`kagent.modelConfigs[]`, `kagent.remoteMcpServers[]`) at `api.kagent.dev/v1alpha3`, and the controller GRPCRoute carries `kagent.api.v1alpha1.AgentService` and `SessionService`. The line's controller does not migrate a 1.x kagent database: the cut-over of an installation is a fresh database, and every session is lost (Operator action below).

The `kagent.dev` CRDs are no longer rendered by the kagent-crds chart of the line. The installed ones carry `helm.sh/resource-policy: keep` (the previous kagent-crds release rendered them so), so they stay after the upgrade, their objects with them, until the operator deletes the six by hand (below) once model-manager 1.14.0 runs and no GitOps-owned ModelConfig is left at `kagent.dev`. The storage-version hook pair of the 3.x → 4.x cut-over (giantswarm/agent-platform#396) is retired with them: the restore hook waited on `modelconfigs.kagent.dev`, which no longer exists after the cut-over, and would have failed every later upgrade. The meta chart renders no hook with the engine off any more (a cluster's own Flux gets a pure app-of-apps render; the serving slice's teardown aside), and the hook identity exists at `pre-install,pre-upgrade,pre-delete,post-delete` with the engine on.

### Operator action

- **Plan downtime and back up the kagent database** (a CNPG `Backup` of `kagent-pg`). Every session, session share, scheduled-run execution and klaus-gateway Slack thread binding is lost; agents, templates, ModelConfigs and schedules are Kubernetes objects and come back with their producers (agent-manager, the Generic agent chart, Backstage, klaus-gateway). Agents are unavailable until the controller runs on the new database.
- **Point the kagent controller at a fresh database**, created by CNPG, never by hand: a new entry in `postgres.databases` with `extensions: [vector]` makes the connectivity chart render a CNPG `Database` resource (`databases.postgresql.cnpg.io`, named `<clusterName>-<key>`, `spec.extensions` declaring `vector`), and CNPG creates the database and the extension as the superuser. A database created by hand lacks `vector`, and the controller fails with `permission denied to create extension vector`. Mount the derived Secret's `uri` (`<clusterName>-<key>-app`) as `kagent.database.postgres.urlFile`; suspend the kagent HelmRelease while switching, so the old controller does not lay its schema on the new database. The controller refuses a database that holds the 1.x schema. Keep the old database until you no longer need a rollback.
- **Substrate from the 1.3 line needs a fresh substrate database** too: ate-api-server crash-loops on the existing schema (`relation tuple already exists`). On the CNPG Cluster, add a new `postgres.databases` entry and name it in `postgres.substrateDatabase` (giantswarm/agent-platform#819); on the bundled Postgres, recreate the schema by hand.
- **Delete the six `kagent.dev` CRDs by hand** once every agent is Ready on `api.kagent.dev`. The components' `versionRange`s of this release select the line; do not raise them by hand on an installation.
- **Remove `kagent.harness.allowedAgentTemplates` and `kagent.controller.substrate.defaultWorkerPool`** from the installation's values if they are set: the line's Harness has no selector and its chart no `defaultWorkerPool` key.
- **`kagent.controller.auth.mode`** is `insecure` or `trusted-proxy` on the line (the spelling `unsecure` is gone); the platform's default `trusted-proxy` is unchanged.
- **An installation still on a 3.x release** upgrades to a 4.x release that carries the storage-version hooks before this one; the hooks are gone here.
- **Substrate goes from the 1.3 line to 1.5.0, not 1.4.0.** 1.4.0 reads the `ExternalSnapshot` source field a 1.3 pause upload wrote as the template UID (giantswarm/substrate#153): a resume treats the Actor as captured under a replaced template and the pause copy is uploaded again. 1.5.0 moves the field and rewrites those rows on read (giantswarm/substrate#165). An installation that pins `components.substrate{,-crds}.versionRange` keeps it at or above `1.5.0`.

## \<current\> → \<next\> (the Substrate snapshot store expires nothing)

giantswarm/agent-platform#792: the snapshot store `kagent.harness.snapshotStore.crossplane` provisions no longer deletes objects by age. Substrate already deletes the snapshot a suspend replaces and an actor's prefix with the actor, so the 30-day rule only ever removed live snapshots: a template revision's golden snapshot, and the only snapshot of an actor suspended that long, neither of which comes back. On CAPA the `BucketLifecycleConfiguration` now carries only an abort of incomplete multipart uploads after a day; on CAPZ the chart renders no `ManagementPolicy`, and Helm removes it, which removes the account's lifecycle rule.

### Operator action

- **Remove `kagent.harness.snapshotStore.crossplane.aws.lifecycleDays` and `….capz.lifecycleDays`** from the installation's values if they are set: the render fails naming the key while one is left.
- Nothing else. Flux updates the bucket's lifecycle in place and deletes the container's policy; no snapshot is touched.

## \<current\> → \<next\> (the migrate run is started by a hook from a suspended CronJob)

giantswarm/agent-platform#378: the connectivity chart no longer renders `agent-platform-connectivity-agent-manager-migrate-<hash>` as a Job of the release. A Job of the release raced its own `CiliumNetworkPolicy` (Helm applies that CRD-backed kind after the Job, so on a cluster with Cilium `policyEnforcementMode: always` the pod reached nothing and failed), and a Failed Job stalled every connectivity upgrade (`failed early due to stalled resources`): Helm's readiness check reads a Failed Job as Failed whether or not it waits for Jobs. The release now carries the suspended CronJob `agent-platform-connectivity-agent-manager-migrate` (never scheduled; Current to the readiness check) and the `post-install,post-upgrade` hook `agent-platform-connectivity-agent-manager-migrate-start`, which runs as the tenant identity in the kagent namespace once the release's manifests, the migration's network policy among them, are applied, and creates the run `agent-platform-connectivity-agent-manager-migrate-<hash>` from the CronJob unless a Job of that name exists. The run is owned by the CronJob, not by the release: its failure shows in its Job status, its log and the `agent-manager-migrate-report` ConfigMap, never in the HelmRelease.

### Operator action

- **None.** The upgrade removes the old Job of the release (a Failed one with it) and the start hook creates the run under the same hash; on a cut-over installation it reports nothing left to migrate.
- **An installation that set `agentManager.migration.enabled: false` to get past a stalled upgrade** can set it back: a failed run no longer reaches the release.
- **Re-running** is now one command: `kubectl -n kagent create job agent-platform-connectivity-agent-manager-migrate-rerun-1 --from=cronjob/agent-platform-connectivity-agent-manager-migrate`.

## \<current\> → \<next\> (the migrate Job reads no GitHub token)

giantswarm/agent-platform#775: the connectivity chart's `agent-manager-migrate` Job no longer reads `GITHUB_TOKEN` from the Secret `kagent-skills-token`, and `agentManager.migration.githubToken` is gone from both charts. That personal read token is retired: agent-manager mints the skills GitHub App's installation token into `agent-manager-skills-token` for the agents, in a form `migrate` does not take. Without a token the Job resolves public skill repositories and reports private refs as pending, as before when the Secret was absent.

### Operator action

- **None** for an installation on the defaults. The Job's pod template changes, so the upgrade renders it under a new hash and runs it once more; on a cut-over installation it reports nothing left to migrate.
- **An installation that sets `agentManager.migration.githubToken`**: the value is ignored; drop it. The Secret `kagent-skills-token` can be deleted.

## \<current\> → \<next\> (the Substrate line at `1.3.0`: workers schedule only where atelet runs)

giantswarm/agent-platform#756: `components.substrate{,-crds}.versionRange` is `>=1.3.0 <1.4.0`. 1.3.0 is the line on the same upstream (kagent-dev/substrate v0.2.0-beta5) as 1.2.0, released as a minor; its WorkerPool CRD takes `spec.template.podAffinity` (giantswarm/substrate#98). The chart derives `kagent.substrateWorkerPool.template.podAffinity`: a required term on the atelet pods of the worker's node, so a worker never takes the CPU a rolling atelet pod freed.

### Operator action

- **None** for an installation on the defaults. The upgrade rolls the Substrate workloads onto 1.3.0; the kagent WorkerPool's worker image follows the floor to `ateom-gvisor:1.3.0` and its template gains the affinity, which replaces the pool's workers once.
- **An installation that sets its own `kagent.substrateWorkerPool.template.podAffinity`** keeps it instead of the derived term: add the atelet term to it (README "Atelet affinity").
- **An installation that pins `components.substrate{,-crds}.versionRange` below 1.3.0** gets no affinity, and an own `podAffinity` fails the render.
- **Recognising it worked**: `kubectl -n <kagent namespace> get workerpool kagent-default -o jsonpath='{.spec.template.podAffinity}'` prints the atelet term, and `kubectl -n ate-system rollout status ds/atelet` completes on every upgrade.

## \<current\> → \<next\> (the Substrate line at `1.2.0`: the egress gateway trusts an extra CA bundle)

giantswarm/agentlab#284: `components.substrate{,-crds}.versionRange` is `>=1.2.0 <1.3.0`. 1.2.0 is the line on the same upstream (kagent-dev/substrate v0.2.0-beta5) as 1.1.3, released as a minor; it adds `substrate.atenetEgress.upstreamTrust.caBundle`, empty by default.

### Operator action

- **None** for an installation on the defaults. The upgrade rolls the Substrate workloads onto 1.2.0, and the kagent WorkerPool's worker image follows the floor to `ateom-gvisor:1.2.0`, which replaces the pool's workers once.
- **An installation whose actors call an endpoint behind a private CA** sets `substrate.atenetEgress.upstreamTrust.caBundle` to that CA's PEM. The egress gateway rolls on a change of the bundle.
- **An installation that pins `components.substrate{,-crds}.versionRange` below 1.2.0** ignores the key.
- **Recognising it worked**: `kubectl -n ate-system get hr substrate -o jsonpath='{.status.lastAttemptedRevision}'` prints `1.2.0`, and with a bundle set, `kubectl -n ate-system get cm atenet-egress-upstream-trust` exists.

## \<current\> → \<next\> (`BackendTrafficPolicy` targets without a namespace)

giantswarm/agent-platform#377: the connectivity chart's `BackendTrafficPolicy` objects no longer render `spec.targetRefs[].namespace`, which Envoy Gateway v1.1 and later do not declare. A server-side apply (helm-controller) refused the field and failed the connectivity upgrade.

### Operator action

- **None.** Where the upgrade applied, the API server had pruned the field, and the stored policies stay as they are.
- **An installation that set `ingress.backendTrafficPolicy.enabled: false` or `kagent.uiRoute.backendTrafficPolicy.enabled: false` to get the upgrade through** turns it back on. Without the policy Envoy's default route timeout cuts A2A streaming turns on `kagent-controller-public`, and the gateway's error pages swallow oauth2-proxy's sign-in redirect on the kagent UI.
- **Recognising it worked**: `kubectl get backendtrafficpolicies -A -o jsonpath='{range .items[*]}{.metadata.name} {.spec.targetRefs}{"\n"}{end}'` lists the chart's policies, none with a `namespace`, and the connectivity HelmRelease is `Ready`.

## \<current\> → \<next\> (the Flux Operator CRDs upgrade with the chart)

giantswarm/agent-platform#728: with the bundled engine, a pre-install/pre-upgrade hook Job `<release>-flux-operator-crds` (weight -9, the hook identity, `gitops.hooks.image`) server-side applies the four `fluxcd.controlplane.io` CRDs from a hook ConfigMap that carries the subchart's `crds/flux-operator.yaml`. Until now they stayed as the first install applied them.

- **None.** The upgrade to this release runs the hook once: the CRDs move to field manager `agent-platform` (from `helm`) and to the schema of the operator the chart pins; no `FluxInstance`, `FluxReport` or `ResourceSet` changes. The seven Flux CRDs stay the operator's. The manual `helm show crds … \| kubectl apply --server-side` step for a Flux Operator bump is gone.
- **Recognising it worked**: `kubectl get crd fluxinstances.fluxcd.controlplane.io -o jsonpath='{.metadata.managedFields[*].manager}'` names `agent-platform`, and `kubectl get crd fluxinstances.fluxcd.controlplane.io -o jsonpath='{.metadata.labels.app\.kubernetes\.io/version}'` the operator the chart pins.

## \<current\> → \<next\> (the serving slice on KServe v0.21.0, predictors roll without a surge pod)

giantswarm/agent-platform#682: the three kserve components move from `0.5.x` / `0.6.x` to `0.7.x`, the charts of KServe v0.21.0, and `kserve.llmisvcConfigs.rolloutStrategy: {maxSurge: 0, maxUnavailable: 1}` makes every predictor roll stop the old pod first. The runtime image stays `llm-d-cuda:v0.8.0`, pinned per preset under `kserve.llmisvcConfigs.images`.

### Operator action

- **None** for an installation on the defaults, or with the kserve components off. The upgrade rolls every served model's predictor once (the new presets' command and routers). The strategy lands with the same upgrade, so each model is down from the old pod's exit until the new one is Ready, a cold start on a node that has the image pre-pulled.
- **A BOM pin** (`components.kserve-*.versionRange` at `0.5.x` / `0.6.x`): pin `0.7.1` for all three: the `0.6.x` runtime-configs schema refuses `rolloutStrategy`, and `0.7.0`'s controller reports `Ready` with no replica available under it.
- **An installation that sets `kserve-runtime-configs.kserve.llmisvcConfigs.imageRegistry`** also sets `kserve.llmisvcConfigs.images.<preset>.main` for the six GPU presets at its own prefix: the pins name gsoci's `llm-d-fast/` and win over the registry rewrite.
- **Recognising it worked**: `kubectl -n <serving namespace> get deploy -l kserve.io/component=workload -o jsonpath='{range .items[*]}{.metadata.name} {.spec.strategy.rollingUpdate}{"\n"}{end}'` prints `{"maxSurge":0,"maxUnavailable":1}` for every predictor, and its pods still run `llm-d-cuda:v0.8.0`.

## \<current\> → \<next\> (the Substrate line at `1.1.3`: atelet preempts nothing)

giantswarm/agent-platform#731: `components.substrate{,-crds}.versionRange` is `>=1.1.3 <1.2.0` and `substrate.atelet.priorityClass.preemptionPolicy` is `Never`. atelet moves from the PriorityClass `ate-node-critical` to `ate-node-critical-non-preempting`, with the same value and `preemptionPolicy: Never`.

### Operator action

- **None** for an installation on the defaults. The upgrade rolls the atelet DaemonSet once (one node at a time, `maxUnavailable: 1`) onto the new class, and Helm deletes `ate-node-critical`. On a node without room for atelet's requests the new pod waits for capacity instead of evicting a pod. The kagent WorkerPool's worker image follows the floor to `ateom-gvisor:1.1.3`.
- **An installation that pins `components.substrate{,-crds}.versionRange` below 1.1.3** gets no new class: those releases ignore the key, and atelet keeps preempting.
- **Recognising it worked**: `kubectl get priorityclass ate-node-critical-non-preempting` shows `PREEMPTIONPOLICY Never`, `kubectl -n ate-system get ds atelet -o jsonpath='{.spec.template.spec.priorityClassName}'` names it, and `kubectl get priorityclass ate-node-critical` answers NotFound.

## \<current\> → \<next\> (the Substrate line at `1.1.2`: the bucket-init Job's image from gsoci)

giantswarm/agent-platform#580: `components.substrate{,-crds}.versionRange` is `>=1.1.2 <1.2.0` and `substrate.images.awsCli` is `gsoci.azurecr.io/giantswarm/aws-cli:2.17.0` (same digest as Docker Hub's `amazon/aws-cli:2.17.0`). From 1.1.2 on, Substrate's `rustfs-bucket-init` Job is a Helm hook (`post-install,post-upgrade`, deleted once it succeeds), so its image can change on an upgrade.

### Operator action

- **None** for an installation on the defaults. With the bundled store on (`substrate.rustfs.enabled`), the upgrade deletes the old completed Job, and the hook Job runs from gsoci and is removed when it succeeds. The kagent WorkerPool's worker image follows the floor to `ateom-gvisor:1.1.2`.
- **An installation that pins `components.substrate{,-crds}.versionRange` below 1.1.2** and takes this value must also drop its `substrate.images.awsCli` override or pin 1.1.2: on 1.1.0 or 1.1.1 the Job is a release resource, and a changed image fails the upgrade on the immutable pod template.
- **Recognising it worked**: `kubectl -n ate-system get job rustfs-bucket-init` answers NotFound after the upgrade (the hook ran and was removed), and `helm -n ate-system get hooks substrate` shows the Job with `gsoci.azurecr.io/giantswarm/aws-cli:2.17.0@…`.

## \<current\> → \<next\> (`modelManager.route` is removed)

giantswarm/agent-platform#271: model-manager is reached through muster only. The connectivity chart no longer renders its REST route (`AgentgatewayBackend`, `HTTPRoute` and the public `HTTPRoute`), its JWT policy and JWKS backend, or the data plane's ingress and egress legs to it.

### Operator action

- **None** for an installation on the defaults: the route was off, and model-manager's Deployment, Service, `MCPServer` CR and muster legs render unchanged.
- **An installation that sets `modelManager.route`** (any key under it, `enabled: false` included): the render fails naming this issue. Delete the block. A REST client of `https://agentgateway.<domain>/model-manager/api/v1` moves to the `x_model-manager_*` tools through muster as the person.
- **An installation that set `modelManager.route.hostname`** to move model-manager's OAuth resource URL: set `model-manager.oauth.baseURL` instead; without it the URL is `https://agentgateway.<global.domain>/model-manager`.
- **Recognising it worked**: `kubectl -n agent-platform get httproutes,agentgatewaybackends,agentgatewaypolicies | grep model-manager` prints nothing, and `x_model-manager_list_backends` answers through muster.

## \<current\> → \<next\> (the managers, the portal and mcp-kubernetes export traces)

giantswarm/giantswarm#36711: model-manager, agent-manager, vm-manager, cluster-manager, backstage and mcp-kubernetes export their traces over OTLP to `global.observability.traces.otlp`, and their ranges start at the releases that do (model-manager `1.3.0`, agent-manager `1.2.0`, vm-manager `0.24.0`, cluster-manager `0.19.0`, backstage `2.68.0`, mcp-kubernetes `1.3.0`).

### Operator action

- **None** for an installation on the defaults: each component resolves the new release in its range and starts exporting to the platform's collector under its tenant.
- **A BOM that pins one of the six** below its new floor: pin the floor (`examples/customer-bom.yaml`).
- **An installation that sets a component's OTLP keys itself** (`<component>.observability.otel.*`, `mcp-kubernetes.mcpKubernetes.instrumentation.otlp*` / `.tracingExporter`): the explicit value wins, and its egress rule follows it. To follow the platform's collector, delete it.
- **Recognising it worked**: `sum by (service) (increase(traces_spanmetrics_calls_total{service=~"model-manager|agent-manager|vm-manager|cluster-manager|backstage|mcp-kubernetes"}[1h]))` is non-zero once each component served a request.

## \<current\> → \<next\> (`kagent.harness.compaction.tokenThreshold` is `600000`)

giantswarm/giantswarm#37792: the platform Harness compacts an agent's history only once a prompt passes 600 000 tokens (was 24 000), keeping the last four events and summarising on the agent's own model. Below that every follow-up re-reads its history from the prompt cache.

### Operator action

- **None** for an installation on the defaults. The kagent release upgrades once and the Harness's `spec.kagent.compaction` changes; every admitted AgentTemplate recompiles once (about 20 s per template).
- **An installation whose agents run on a model with a context window below 600 000 tokens** (a self-served model): set `kagent.harness.compaction.tokenThreshold` below that window, or those agents fill it before compacting.
- **An installation that set `kagent.harness.compaction` itself**: nothing changes, the explicit value wins.
- **Recognising it worked**: `kubectl -n kagent get harness kagent -o jsonpath='{.spec.kagent.compaction}'` prints `{"eventRetentionSize":4,"tokenThreshold":600000}`, and one agent turn answers.

## \<current\> → \<next\> (`global.observability.traces.otlp` is the collector of every exporter, not only the data plane's)

giantswarm/giantswarm#36711: `global.observability.traces.otlp` used to reach the agentgateway data plane only, empty by default, and a set endpoint won over `gateway.parameters.dataPlaneEnv`. It now names the collector of every exporter of the platform: its default is `endpoint: http://otlp-gateway.kube-system.svc:4317`, `protocol: grpc` and the new `tenant: giantswarm`, and the meta chart writes it into every component key that is `auto`, the new default of kagent's, muster's, klaus-gateway's and Substrate's OTLP keys, of the tenant pod labels and of the data plane's two OTLP env entries. A component key set to anything else wins over it, the data plane's `dataPlaneEnv` entries included.

### Operator action

- **None** for an installation on the defaults: every component gets the endpoint, protocol and tenant it had. `global` is part of every component release's values, so each HelmRelease upgrades once with manifests that do not change.
- **An installation that set `global.observability.traces.otlp.endpoint`** (to move the data plane's traces): the value now moves kagent, muster, klaus-gateway and Substrate too, with their egress rules. Keep it if that collector should take everything; otherwise set the other components' own keys. Set `tenant` too if the collector's tenant is not `giantswarm`, or empty if it takes none. An `X-Scope-OrgID` in `headers` is now the tenant: it fails the render unless it matches `tenant`, so move it there.
- **An installation that set `global.observability.traces.otlp.protocol: http/protobuf`**: the render fails while klaus-gateway, Substrate or kagent's log exporter would take the endpoint (they speak gRPC only). Set `klausGateway.observability.otlpEndpoint`, `substrate.otel.endpoint` and `kagent.otel.logging.exporter.otlp.endpoint` to the collector's gRPC endpoint, as the message names.
- **An installation that set both `global.observability.traces.otlp.endpoint` and its own `gateway.parameters.dataPlaneEnv`**: the list now wins. Write its OTLP values as `auto` (or drop them) to follow the global endpoint again.
- **An installation that sets a component key itself** (`kagent.otel.*`, `muster.muster.observability.otel.*`, `klausGateway.observability.otlp*`, `substrate.otel.endpoint`, the tenant pod labels): nothing changes, the explicit value wins. To follow the platform's collector, delete it.
- **Recognising it worked**: `kubectl -n <release namespace> get helmrelease muster -o jsonpath='{.spec.values.muster.observability.otel.endpoint}'` and the same for `klaus-gateway` (`{.spec.values.observability.otlpEndpoint}`), `substrate` (`{.spec.values.otel.endpoint}`) and `kagent` (`{.spec.values.otel.tracing.exporter.otlp.endpoint}`) print the collector's endpoint, and the platform's spans reach it under the tenant.

## \<current\> → \<next\> (the kagent line at `1.2.0`: upstream kagent `main@dd3b2405`, `kagent.otel` in the SDK-spec shape)

giantswarm/giantswarm#37742: the kagent line re-pinned on 2026-09-25 onto upstream `main@dd3b2405` (A2A over HTTP/JSON-RPC and per-instance Agent Cards, kagent-dev/kagent#2933; SDK-spec OTel variables, kagent-dev/kagent#2909), on the same Substrate `1.1.0`. `components.kagent*.versionRange` move to `>=1.2.0 <1.3.0`. The kagent chart takes its OTel settings as `otel.exporter.otlp.{endpoint,protocol,timeout}`, `otel.traces.enabled` and `otel.logs.enabled`, and compiles the actors' telemetry settings itself; the former `otel.tracing` and `otel.logging` blocks are ignored.

### Operator action

- **None** for an installation on the defaults: `kagent.otel` carries the new shape, its `auto` endpoint and protocol still follow `global.observability.traces.otlp`, `enabled: auto` still follows the monitoring API, and the Harness env loses `OTEL_LOGGING_ENABLED` and `KAGENT_TRACE_FLUSH_TIMEOUT_MS`, which the line no longer reads.
- **`kagent.otel.tracing` or `kagent.otel.logging` set in your values**: move them to `kagent.otel.exporter.otlp.endpoint` / `.protocol` (both signals) or `kagent.otel.traces.endpoint` / `kagent.otel.logs.endpoint` (one signal, a full URL), and `kagent.otel.traces.enabled` / `kagent.otel.logs.enabled`. `insecure` is gone: the endpoint's scheme decides. Left as they are, the keys are ignored and kagent exports to the collector `global.observability.traces.otlp` names.
- **`KAGENT_TRACE_FLUSH_TIMEOUT_MS` set on a Harness**: use `kagent.otel.exporter.otlp.timeout` (milliseconds; `500` by default), which bounds every export and so the flush before a turn's response.
- **A BOM pin** (`components.kagent*.versionRange` at `1.1.x`): pin `1.2.0` for both.
- **Recognising it worked**: `kubectl -n kagent get configmap kagent-controller -o yaml` shows `OTEL_TRACES_EXPORTER: otlp`, `OTEL_LOGS_EXPORTER: otlp` and `OTEL_EXPORTER_OTLP_TIMEOUT: "500"`; one agent turn is a trace in Tempo for the `giantswarm` tenant with the controller's and the actor's spans, and the actor's logs are in Loki.

## \<current\> → \<next\> (the LLM listener routes by model: `llmRouting.backend` is `llmRouting.models`, and `llmRouting.pathPrefixes` and `llmRouting.routes` are gone)

giantswarm/agent-platform#603: with `llmRouting.enabled` the LLM listener's backend is the model router instead of one `AgentgatewayBackend`: the request's `model` picks an `AgentgatewayModel`. The chart renders one per `llmRouting.models` entry — by default `anthropic`, provider Anthropic, `match: claude-*` — attached directly to the data-plane Gateway's LLM listener (`sectionName: llm`), with no `HTTPRoute` in front: agentgateway strips a route's matched `PathPrefix` before the model router, which then saw `/messages`, proxied it as Passthrough and recorded no token or cost metric. The in-cluster `HTTPRoute` `<name>-llm`, the Gateway-scoped route-type map (`AgentgatewayPolicy` `<name>-llm`) and the `AgentgatewayBackend` `anthropic` are removed with the upgrade. With the external endpoint on, `<name>-llm-external` matches `PathPrefix: /`, and behind a public Gateway it moves to a data-plane listener of its own, `llmRouting.external.listener` (`llm-external`, `8082`). With a serving model-manager (this release's slice, or a GPU node pool's) the chart renders the LLMEndpoint document, the ConfigMap `<name>-llm-endpoint` labelled `agent-platform.giantswarm.io/llm-endpoint: "true"`, so model-manager attaches the served models to the same parents; the serving slice's discovery ConfigMap no longer carries `spec.llmEndpoint`.

### Operator action

- **None** for an installation that sets `llmRouting.enabled` alone: agents whose ModelConfigs send `claude-*` model names (kagent's default ModelConfig, the chart's `kagent.modelConfigs`, the portal's) route to Anthropic as before, with the client's own key, metered by the same data plane. ModelConfig base URLs stay `http://agentgateway.<release namespace>.svc:8081` with no path.
- **An installation that set `llmRouting.backend`**: the schema refuses the key. Name the provider as the first `llmRouting.models` entry instead — `provider` is agentgateway's managed provider name (`Anthropic`, `OpenAI`, …) and `match` the model names it takes; the first entry's provider is the one whose ModelConfigs ride the listener, as `backend.provider`'s was.
- **An installation that set `llmRouting.pathPrefixes` or `llmRouting.routes`**: the schema refuses both keys. Remove them: the models match the serving endpoints on the listener, and the router classifies each request itself.
- **An installation with `llmRouting.external` behind a public Gateway**: the data plane gains the listener `llm-external` on `8082`. Set `llmRouting.external.listener.port` when `8082` is taken; the render refuses a port another listener has.
- **A ModelConfig on the listener whose model name the default does not take** (an Anthropic model not named `claude-*`): add an entry whose `match` takes it, or the listener answers `404 model_not_found`.
- **Recognising it worked**: `kubectl -n <release namespace> get agentgatewaymodel` lists `anthropic` (plus one per served model on an installation with a serving model-manager), `kubectl -n <release namespace> get httproute` lists no `<name>-llm`, an agent turn on the default ModelConfig answers, and `agentgateway_gen_ai_client_token_usage` grows for it.

## \<current\> → \<next\> (the portal's app-config carries no `agentPlatform.modelManager`)

giantswarm/agent-platform#318: the connectivity chart no longer renders `agentPlatform.modelManager.installations.<installation>.apiBaseUrl` into the Backstage app-config. Since giantswarm/backstage#2294 (Backstage 2.19.0 and later) the Models pages call model-manager's `x_model-manager_*` tools through muster as the signed-in person, and the portal backend has no model-manager client that would read the key. The `muster.installations` entry and model-manager's `MCPServer` are unchanged; the model-manager route (`modelManager.route`) stays for REST clients.

### Operator action

- **None** for an installation on Backstage 2.19.0 or later (the chart's range admits `>=1.0.0 <3.0.0`; the Models pages already use muster). The app-config changes, so the config-reload hook rolls the portal once.
- **An installation that added a Backstage peer to `modelManager.networkPolicy.ingress.additionalPeers`** for the portal's REST path can drop it: the portal no longer calls model-manager directly.
- **Recognising it worked**: `kubectl -n <release namespace> get configmap agent-platform-backstage-app-config -o yaml` shows no `modelManager:` under `agentPlatform`, and the Models pages list the installation's models.

## \<current\> → \<next\> (the managers' OAuth client, secret, issuer and base URL follow muster's login)

giantswarm/agent-platform#484: the meta chart fills what `model-manager.oauth`, `agent-manager.oauth`, `vm-manager.oauth` and `cluster-manager.oauth` and `global.identity` leave unset from muster's OAuth server block, the platform's one login: `oauth.dex.issuerURL` ← `muster.muster.oauth.server.dex.issuerUrl`, `oauth.dex.clientID` and `oauth.trustedAudiences` ← `dex.clientId`, `oauth.existingSecret` ← `existingSecret` (a Secret with key `dex-client-secret`), for the dex provider while muster's OAuth server is on; `oauth.baseURL` of model-manager and agent-manager ← `https://<modelManager|agentManager.route.hostname, else agentgateway.<global.domain>><route.pathPrefix>` under an agentgateway-* `ingress.mode`. A manager's own value wins; so does `global.identity`, which the charts read themselves. model-manager's render-time guard in the connectivity chart fires again on absence once muster's OAuth server names a Dex issuer.

### Operator action

- **None** for an installation that sets `global.identity.{issuerUrl, clientId, existingSecret}` and the managers' base URLs: it renders byte-identically.
- **Optional clean-up**: `global.identity.clientId` / `existingSecret` and the managers' `oauth.dex.clientID` / `oauth.existingSecret` / `oauth.trustedAudiences` that repeat muster's values can go; an installation whose muster logs in with its own Dex client (`muster.muster.oauth.server.dex.clientId`) needs no per-installation value for the managers. `model-manager.oauth.baseURL` / `agent-manager.oauth.baseURL` of the shape `https://<agentgateway hostname>/<manager>` can go under an agentgateway-* `ingress.mode` where `global.domain` or the route's `hostname` names that host.
- **The connectivity release fails naming the value** when muster's login is named but incomplete for model-manager — no client (`muster.muster.oauth.server.dex.clientId` or `global.identity.clientId`), no Secret (`muster.muster.oauth.server.existingSecret` or `global.identity.existingSecret`), no base URL (`modelManager.route.hostname`, `global.domain` or `model-manager.oauth.baseURL`): set the named value. Before, the model-manager release failed with the chart's own message.

## \<current\> → \<next\> (the dev channel's filter reads gitsemver 3's tag shape)

architect-orb 10.10.0 (2026-09-23) tags dev builds `X.Y.Z-r<branch-hash>t<YYYYMMDDHHMMSS>h<sha7>` (gitsemver 3) instead of `X.Y.Z-dev.<branch>.<YYYY-MM-DD>.<HH-MM-SS>.h<sha7>`; this repository, the kagent line and the Substrate line build with it. A `semverFilter` written for the superseded shape matches no build made since and keeps its channel on the last one.

### Operator action

- **None** for an installation on the defaults: no default carries a filter, and the stable ranges carry no `-0`, so they refuse a dev build of either shape (at one `X.Y.Z` a current tag sorts above the `-gs.N` and `-dev.` tags and, for a hash starting `0`–`b`, below `-rc.N`).
- **An installation on a dev channel** (`components.<name>.semverFilter` or `gitops.self.semverFilter` set): replace the filter with `^.*-r<branch-hash>t[0-9]{14}h[0-9a-f]{7}$`, where `gitsemver branch-hash <branch>` prints the hash (`588f3d76` for the kagent and Substrate lines' branch `giantswarm`), and keep the range's floor below the branch's base (`>=0.0.0-0` for a line whose re-pin restarted its count). The channel moves to the branch's newest current build on the next reconcile, even where a superseded build carries a higher base.
- **Recognising it worked**: `kubectl -n <release namespace> get ocirepository <name> -o jsonpath='{.status.artifact.revision}'` names a `-r…t…h…` tag.

## \<current\> → \<next\> (the `klausGateway` keys the Slack-only gateway ignores are no longer forwarded)

giantswarm/klaus-gateway#319: klaus-gateway 2.0.0 serves Slack only, `components.klaus-gateway.versionRange` is `>=2.0.0 <3.0.0`, and this chart stops forwarding the six keys that served the removed paths — `klausGateway.cli`, `klausGateway.lifecycle`, `klausGateway.upstream`, `klausGateway.agentgateway`, `klausGateway.routing.defaultTTL` and `klausGateway.a2a.saToken`. The klaus-gateway `HTTPRoute` the connectivity chart renders (`klausGateway.agentgatewayRoute.enabled`) drops `/v1`, `/web` and `/cli/v1`, which answer 404 on 2.x, and carries `/channels/slack` alone; with `klausGateway.slack.enabled` off it now renders nothing at all, the route having nothing left to publish. The OBO route (`/auth/slack/`, `/connectors/complete`) is untouched.

### Operator action

- **None** for an installation on the defaults. The klaus-gateway release loses six values it did nothing with; the pod does not roll on them alone.
- **An installation whose own values still set one of the six keys** (the `agent-platform` patch in giantswarm-configs): the key keeps travelling to the release and is still accepted as a no-op by the 2.x chart. Drop it from your values before klaus-gateway's next major, which deletes the keys from its schema — a values file that still sets one then fails the release.
- **An installation on the BOM** (`examples/customer-bom.yaml`): the pin moves from `1.20.0` to `2.0.0`, the Slack-only release. Flux upgrades the klaus-gateway release once; a Slack turn in flight ends with the pod, so land it in a quiet window.
- **An installation with its own pin below `2.0.0`** (`components.klaus-gateway.versionRange` set in your values, which replaces the chart's range — the render accepts it, nothing checks it): **move the pin to `2.0.0`**, and act before you take this release. A 1.x chart reads the six keys, and with none forwarded it falls back to its own defaults — `lifecycle.driver: operator` with no `operatorMCPURL`, where this chart forwarded `static` — and the pod does not start. Moving the pin is the fix; `klausGateway.lifecycle.driver: static` in your own values holds a 1.x gateway up in the meantime. The other five defaults match what this chart forwarded, so they change nothing.
- **Recognising it worked**: `kubectl -n <release namespace> get helmrelease klaus-gateway -o jsonpath='{.spec.values.cli}{.spec.values.lifecycle}{.spec.values.upstream}{.spec.values.agentgateway}{.spec.values.routing.defaultTTL}{.spec.values.a2a.saToken}'` prints nothing, and with the route on, `kubectl -n <release namespace> get httproute klausgateway -o jsonpath='{.spec.rules[*].matches[*].path.value}'` prints `/channels/slack`.

## \<current\> → \<next\> (the kagent controller's memory limit is `1536Mi`; the VPA's cap is `1280Mi`)

The meta chart sets `kagent.controller.resources`: the kagent chart's defaults, with the memory limit raised from `512Mi` to `1536Mi`. `kagent.controller.vpa.maxAllowed.memory` moves from `480Mi` to `1280Mi` in both charts, a step under the new limit.

### Operator action

- **None** for an installation on the defaults. The change to the Deployment's pod template rolls the controller pod once. A turn in flight on the controller is lost, so land it in a quiet window.
- **An installation that sets `kagent.controller.resources` itself** keeps its own values. If its memory limit is `1280Mi` or less, also set `kagent.controller.vpa.maxAllowed.memory` under that limit.
- **Recognising it worked**: `kubectl -n kagent get deploy kagent-controller -o jsonpath='{.spec.template.spec.containers[0].resources.limits.memory}'` reads `1536Mi`, and `kubectl -n kagent get vpa kagent-controller -o jsonpath='{.spec.resourcePolicy.containerPolicies[0].maxAllowed.memory}'` reads `1280Mi`.

## \<current\> → \<next\> (the kserve components on `0.5.x`, the llm-d controller's ServiceMonitor)

giantswarm/giantswarm#36711: `components.kserve-llmisvc-crd`, `components.kserve-llmisvc-resources` and `components.kserve-runtime-configs` move from `0.4.x` to `0.5.x`. The meta chart forwards `kserve.llmisvc.controller.metricsSecure` and `.serviceMonitor` to the controller, and the `0.4.x` schema rejects both keys.

### Operator action

- **None** for an installation on the defaults, or with the kserve components off.
- **A BOM pin** (`components.kserve-*.versionRange` at a `0.4.x` release): pin `0.5.0` for all three. A `0.4.x` pin makes the `kserve-llmisvc-resources` release fail on the new keys.
- **Recognising it worked**: `kubectl -n <release namespace> get servicemonitor llmisvc-controller-manager` exists when the cluster serves `monitoring.coreos.com/v1`, and `up{job="llmisvc-controller-manager-service"}` is `1` in Mimir for the `giantswarm` tenant.
## \<current\> → \<next\> (the kagent line and the Substrate line at `1.1.0`: upstream kagent `main@1069fd2` on Substrate v0.2.0-beta5, the Generic agent chart at `1.5.0`, the data planes at agentgateway `2.1.2`)

giantswarm/giantswarm#37705: the three lines re-pinned on 2026-09-22 and again on 2026-09-24 (kagent `main@1069fd2`, Substrate v0.2.0-beta5, agentgateway `main@3528a428`). Substrate v0.2.0-beta4 brings gateway credential injection: the egress gateway terminates the actors' TLS, injects every credential (model keys, MCP headers, the skills' git credentials) into the request, and the actor holds only placeholders. kagent `main@844ea06b` compiles against it and moves context compaction from the AgentTemplate to the Harness.

### Operator action

- **None** for an installation on the defaults. The connectivity release's bootstrap hook mints the fifth pool, `egress-mitm-ca-pool`, before the `substrate` release upgrades; the chart's `substrate.image` block carries the split registry and repository; the platform Harness carries the compaction the agent chart used to render.
- **`substrate.image.registry` set in your values** (a mirror): it must be the registry host alone, `mirror.example.com`, with the path in `substrate.image.repository`. The Substrate chart refuses a registry that carries a path, and the derived worker image follows both values.
- **AgentTemplates outside the `kagent` namespace**: add that namespace to `substrate.credentialProvider.namespacePolicies` twice: one entry with `atespace` and `allowedNamespaces` both the namespace, and the namespace appended to the `allowedNamespaces` of the `ate-golden` entry (the golden actors' atespace, where a template's private git skills are fetched first). Without the first every model call of those agents fails with the runtime's 401; without the second the golden boot of a template with a private skill fails with git's 403 (`atespace "ate-golden" is not permitted to resolve secrets`).
- **A private skill or plugin source with `credentialRef`**: the Secret key must hold `base64("<username>:<token>")` (GitHub: `x-access-token:<token>`), the value the gateway sends as `Authorization: Basic`. Before, it held the raw token. Change the Secret before the AgentTemplate re-admits on the new kagent.
- **Agents on the Generic agent chart**: `agent-manager.agentChart.semver` moves to `>=1.5.0 <2.0.0`; every agent namespace's OCIRepository follows and the agents re-render on 1.5.0, whose AgentTemplate carries no `spec.context` (the 1.4.x render is refused by this kagent). An installation that pinned the chart itself moves the pin.
- **`context.compaction` in an agent chart's values**: the AgentTemplate no longer has the field; the Generic agent chart stops rendering it (its own release) and the platform Harness compacts every admitted agent with `kagent.harness.compaction`. Per-agent opt-out is gone until upstream offers it.
- **Recognising it worked**: `kubectl -n ate-system get secret egress-mitm-ca-pool` exists; `kubectl -n ate-system get deploy` shows the credential provider next to the control plane; `kubectl -n kagent get harness kagent -o jsonpath='{.spec.kagent.compaction}'` prints the block; one agent turn through a model answers.

## \<current\> → \<next\> (the three upstream lines at their decoupled releases: kagent `1.0.0`, Substrate `1.0.0`, agentgateway `2.0.0`)

giantswarm/agent-platform#608: the kagent line, the Substrate line and the agentgateway line release stable semver of their own, decoupled from the upstream versions their `FORK.md`s record, and publish nothing more under the former `vX.Y.Z-gs.N` scheme. `components.kagent*.versionRange` and `components.substrate*.versionRange` are `>=1.0.0 <1.1.0`; the agentgateway line's `2.0.0` is named in full under its nested names — `agentgateway.controller.image` `giantswarm/agentgateway-upstream/controller:2.0.0` and `agentgateway.proxy.image` `giantswarm/agentgateway-upstream/agentgateway:2.0.0` in both charts, `substrate.images.agentgateway` the same data plane for Substrate's egress gateway — and `components.agentgateway.versionRange` is `>=2.2.2 <3.0.0`, the packaging release that renders a bare image tag as written. The range shape follows the scheme: a patch of a line is carried patches or a rebuild on the same upstream pin and never changes a runtime contract, a re-pin onto another upstream release is at least a minor, so a range's ceiling is the next minor with no `-0` — `agent-platform.substrate.validateRange` admits an exact version or `>=X.Y.Z <X.(Y+1).0` and refuses a `-0` bound and the former `>=X.Y.Z-gs.N <X.Y.(Z+1)-0`, and `agent-platform.substrate.workerPoolSpreadFloor` is `1.0.0`.

### Operator action

- **None** for an installation on the defaults. The four `OCIRepository` objects resolve `1.0.0`: the kagent controller and UI, the Substrate control plane and the atelet DaemonSet restart onto that release's images, the `kagent-default` WorkerPool rolls its workers onto `ateom-gvisor:1.0.0` (running agent turns end with their actor, as on every WorkerPool change) and every golden snapshot is retaken on it; the agentgateway controller, every data plane and Substrate's egress gateway move to the line's `2.0.0`. Expect a quiet window of a few minutes.
- **A BOM pin** (`components.kagent*.versionRange` or `components.substrate*.versionRange` at a `-gs.N` release, `components.agentgateway.versionRange` below `2.2.2`): pin `1.0.0` for the four and `2.2.2` for agentgateway in the same change (`examples/customer-bom.yaml`); a Substrate range of the former shape fails the render naming the shape it takes.
- **`agentgateway.controller.image` or `agentgateway.proxy.image` set in your values** (a mirror): they stand; name the nested paths `giantswarm/agentgateway-upstream/{controller,agentgateway}` and the bare tag `2.0.0` — the flattened `giantswarm/agentgateway-controller` and `giantswarm/agentgateway` carry the retagger's copies of upstream's releases only, never the line's.
- **The dev channel** (`components.<name>.semverFilter` selecting a line's `-dev.giantswarm.` builds next to a prerelease-admitting range such as `>=1.0.0-0 <1.1.0-0`): unchanged. The stable defaults carry no `-0`: Flux's Masterminds semver skips every prerelease while no bound of a range carries one and evaluates them all once one does, so a `-0` added to a default ceiling would put every installation on the line's newest dev build.
- **Recognising it worked**: `kubectl -n <release namespace> get ocirepository kagent kagent-crds substrate substrate-crds -o custom-columns='NAME:.metadata.name,REVISION:.status.artifact.revision'` shows `1.0.0@sha256:…` for each; `kubectl -n <release namespace> get deploy agentgateway-controller -o jsonpath='{.spec.template.spec.containers[0].image}'` prints `gsoci.azurecr.io/giantswarm/agentgateway-upstream/controller:2.0.0`; `kubectl -n <kagent namespace> get workerpool kagent-default -o jsonpath='{.spec.workerImage}'` prints `gsoci.azurecr.io/giantswarm/substrate/ateom-gvisor:1.0.0`.

## \<current\> → \<next\> (the kagent line's and the Substrate line's charts from gsoci; the lines move to `v0.11.0-gs.22` and `v0.0.30-gs.5`)

giantswarm/agent-platform#580: `components.kagent.repository` and `components.kagent-crds.repository` are `oci://gsoci.azurecr.io/giantswarm/kagent/helm`, `components.substrate.repository` and `components.substrate-crds.repository` are `oci://gsoci.azurecr.io/giantswarm/substrate/helm` — the two lines publish their charts and images to the org's registry from CircleCI, signed with the Giant Swarm identity, releases and dev builds alike — and the floors are each line's first release published there: `components.kagent*.versionRange` is `>=0.11.0-gs.22 <0.11.1-0` (the patches of gs.21), `components.substrate*.versionRange` is `>=0.0.30-gs.5 <0.0.31-0` (the patches of gs.4). Nothing of kagent or Substrate is pulled from ghcr.io any more.

### Operator action

- **None** for an installation on the defaults. Flux re-resolves the four `OCIRepository` objects against gsoci and the kagent and Substrate releases upgrade once to the newest release each range admits there — the first release each line published natively: the kagent controller and UI, the Substrate control plane and the atelet DaemonSet restart onto that release's images, the `kagent-default` WorkerPool rolls its workers onto `ateom-gvisor:0.0.30-gs.5`, the new floor (running agent turns end with their actor, as on every WorkerPool change). A cluster that reaches no public registry no longer mirrors anything of the two lines from ghcr.io.
- **`components.kagent*.repository` or `components.substrate*.repository` set in your values** (a mirror of the two chart paths): they stand; point the mirror's source at `gsoci.azurecr.io/giantswarm/kagent/helm` and `gsoci.azurecr.io/giantswarm/substrate/helm` — the paths under the registry are the same, and the ghcr.io publication ends with the lines' move.
- **A BOM pin** (`components.kagent*.versionRange: 0.11.0-gs.21` or older, `components.substrate*.versionRange: 0.0.30-gs.4` or older): those releases exist on ghcr.io only; pin `0.11.0-gs.22` and `0.0.30-gs.5` together with the repository change, or the OCIRepository resolves nothing.
- **The dev channel** (a `components.<name>.semverFilter` selecting the kagent or Substrate line's `-dev.giantswarm.` builds): remove a `kagent.registry: ghcr.io` or `substrate.image.registry: ghcr.io/giantswarm/substrate` set beside the filter — dev builds are published to gsoci like releases, and ghcr.io stops receiving them.
- **Recognising it worked**: `kubectl -n <release namespace> get ocirepository kagent kagent-crds substrate substrate-crds -o custom-columns='NAME:.metadata.name,URL:.spec.url,READY:.status.conditions[?(@.type=="Ready")].status'` lists the four `oci://gsoci.azurecr.io/giantswarm/…` URLs, each `True`; `kubectl -n <release namespace> get helmrelease kagent substrate -o custom-columns='NAME:.metadata.name,REVISION:.status.lastAttemptedRevision'` names a release each line published to gsoci.

## \<current\> → \<next\> (image verification renders the egress Kyverno's admission controller needs; 4.44.4 names the registry's blob storage)

giantswarm/agent-platform#599 (4.44.3; 4.44.4 replaces the data-endpoint pattern by `*.blob.core.windows.net`, the host the registry redirects the bundle's blob to — proven on an installation, where 4.44.3 got past DNS and the registry and stopped at the blob): a `verifyImages` rule is evaluated by Kyverno's admission controller itself — it fetches the image's Sigstore bundle from the registry and verifies it against the Sigstore trust root. A Kyverno that runs under a network policy allowing egress to the API server only (the fleet's Kyverno chart ships exactly that `CiliumNetworkPolicy`; Cilium's default-deny does the rest, DNS included) fails every fetch before it starts (`lookup <registry>: i/o timeout`), and since `verifyImages` runs in the mutating webhook with `failurePolicy: Fail`, the error denies the pod whatever `failureAction` says: with `modelServing.imageVerification` on (the default since 4.43.0) every model pod on such an installation was refused, the `LLMInferenceService` stayed `MinimumReplicasUnavailable` and no GPU node was launched. The connectivity chart now renders, next to the image-verification `ClusterPolicy` and in the cilium network-policy flavor, one `CiliumNetworkPolicy` in Kyverno's namespace selecting the admission controller pods with the egress the verification needs — DNS through Cilium's DNS proxy and TCP 443 to the registry hosts (the platform's registry and the Azure Storage accounts it redirects a blob read to, `*.blob.core.windows.net`) and the Sigstore hosts (the TUF repository, Rekor) —, additive to whatever Kyverno's own policies allow: `modelServing.imageVerification.kyvernoEgress` (`enabled: true`, `namespace: kyverno`, `podSelector: {}` — empty selects the upstream chart's admission-controller labels, a set one renders alone —, `hosts` the four names as `toFQDNs` entries), mirrored in both charts.

### Operator action

- **None** for a Giant Swarm installation: the policy renders with the upgrade, the admission controller's next verification fetches the bundle, the `ReplicaSet` of a model stuck on the denial creates its pod on its next retry (the controller backs off up to five minutes; delete the `ReplicaSet`'s pods' owner `Deployment` reconciliation is not needed — `kubectl -n <serving namespace> rollout restart deployment <model>-kserve` forces the retry).
- **A Kyverno in another namespace or with other labels**: set `kyvernoEgress.namespace` and `kyvernoEgress.podSelector` (a set selector replaces the default, nothing is merged); a Kyverno whose own policies already reach the registry and Sigstore sets `kyvernoEgress.enabled: false`.
- **Images verified from another registry** (`imageVerification.images` names it): add its hosts to `kyvernoEgress.hosts`, as `matchName` entries or a `matchPattern` (`*` matches one label of a name) — the registry itself and wherever it redirects blob reads (a registry with dedicated data endpoints: `*.*.data.azurecr.io`).
- **The kubernetes network-policy flavor** (`networkPolicy.flavor: kubernetes`, or no Cilium API): nothing renders — a `NetworkPolicy` has no names to allow; open the egress for Kyverno's admission controller yourself, or set `modelServing.imageVerification.enabled: false`.
- **Recognising it worked**: `kubectl -n kyverno get ciliumnetworkpolicy <release>-model-serving-image-verification-egress` exists; a newly created model pod is admitted with its images pinned to digests (`kubectl -n <serving namespace> get pod <pod> -o jsonpath='{.metadata.annotations.kyverno\.io/verify-images}'`), and Kyverno's admission-controller log carries no `failed to fetch bundles` for the registry.

## \<current\> → \<next\> (the 24 GB presets of the September 2026 line-up replace the Qwen3 small presets)

giantswarm/agent-platform#591: the connectivity chart ships four 24 GB presets served from signed model images — `gpt-oss-20b`, `gemma-4-12b`, `qwen3-5-9b-fp8` and `qwen3-5-4b` — and no longer ships `qwen3-4b-instruct`, `qwen3-8b-fp8` and `qwen3-14b`. The upgrade removes the three retired presets' ConfigMaps from the serving namespace (they carry no keep policy); the discovery ConfigMap lists twelve presets.

### Operator action

- **None** for an installation that serves none of the three. A model already served from one of them keeps serving: the `LLMInferenceService` model-manager composed is not the preset's object and is not touched by the upgrade. The retired preset can no longer be picked to serve anew; the line-up's successors are `qwen3-5-4b` for `qwen3-4b-instruct`, `qwen3-5-9b-fp8` or `gemma-4-12b` for `qwen3-8b-fp8`, and `gpt-oss-20b` or `gemma-4-12b` for `qwen3-14b`.
- **To keep a retired preset**: copy its file from the previous release into `modelServing.presets`; a values preset renders like a shipped one (`spec.runtime` and `spec.predictor` stay out).
- **The new presets pull their weights as images** from `gsoci.azurecr.io/giantswarm/models/…` (an installation serving from a registry of its own that holds the same paths sets `modelServing.modelImages.registry`) and can be pre-pulled onto the serving nodes with `modelServing.prepull.modelPresets`; they need no Hugging Face egress and no cache claim.
- **Recognising it worked**: `kubectl -n <serving namespace> get configmaps -l agent-platform.giantswarm.io/serving-preset=true` lists `agent-platform-serving-preset-gpt-oss-20b`, `…-gemma-4-12b`, `…-qwen3-5-9b-fp8` and `…-qwen3-5-4b` and none of the three retired names.

## \<current\> → \<next\> (the substrate chart's third-party images from gsoci: `substrate.images`)

giantswarm/agent-platform#575, #580: the meta chart's forwarded `substrate:` block pins the substrate chart's third-party image defaults to their `gsoci.azurecr.io/giantswarm/…` copies — the bundled control-plane database (`substrate.images.postgres`), the bundled snapshot store (`substrate.images.rustfs`) and the agentgateway build the atenet router and egress run (`substrate.images.agentgateway`) — at the same digests the chart pinned on Docker Hub and ghcr. `substrate.images.awsCli`, the rustfs-bucket-init Job's image, is forwarded at the chart's own value unchanged.

### Operator action

- **None** for an installation on the defaults. The upgrade rolls `atenet-router` and `atenet-egress` once (their agentgateway container's reference changes, the bits do not); with the bundled database on (`substrate.postgres.enabled` `true`, or `auto` without the platform's CNPG Cluster) `postgres-0` restarts once onto the same digest; with the bundled store on (`substrate.rustfs.enabled: true`) the `rustfs` Deployment rolls once. The completed `rustfs-bucket-init` Job is untouched: its pod template is immutable, and the forwarded value is the chart's own, so the upgrade does not attempt to change it. A cluster that reaches no public registry no longer mirrors `docker.io/library/postgres`, `docker.io/rustfs/rustfs` and `ghcr.io/giantswarm/agentgateway-upstream/agentgateway` for the substrate release — `docker.io/amazon/aws-cli` stays until the Substrate line ships a bucket-init Job that can be recreated.
- **An installation that overrides `substrate.images.*` itself** (a mirror, or the fully qualified `docker.io/…` names set against CRI-O's short-name mode) keeps its own values — Helm merges the block, an explicit value wins over the chart's default. Drop the `postgres` and `rustfs` overrides to take the gsoci copies; keep an `awsCli` override that differs from the chart's default `amazon/aws-cli:2.17.0@sha256:…` unless you delete the completed `rustfs-bucket-init` Job in `ate-system` in the same step — the upgrade fails with `Job.batch "rustfs-bucket-init" is invalid: spec.template: … field is immutable` otherwise.
- **Recognising it worked**: `kubectl -n ate-system get pods -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.containers[*].image}{"\n"}{end}'` names `gsoci.azurecr.io/giantswarm/postgres:18.4-alpine@…`, `…/rustfs:1.0.0-beta.3@…` and `…/agentgateway:v1.5.1-gs.4` next to the line's own `…/substrate/*` images.

## \<current\> → \<next\> (the classic KServe `InferenceService` path is removed: llm-d is the one serving path)

giantswarm/agent-platform#574: the platform serves models through llm-d alone. Every served model is an `LLMInferenceService` model-manager composes from a published preset onto the well-known `LLMInferenceServiceConfig`s; the connectivity chart renders no `serving.kserve.io` object of its own any more, and the meta chart runs one KServe controller, the llm-d one. Gone, and **refused by the render naming the key** (no alias, no fallback): the components `kserve-crd` and `kserve-resources` (the classic controller and its CRDs) with their values blocks; `modelServing.runtime` (the `kserve-vllm` `ClusterServingRuntime`) and `modelServing.additionalRuntimes`; `modelServing.networkPolicy.predictor` (the classic pod shape's port and callers); `modelServing.serving.deploymentStrategyType` and `.timeoutSeconds` (classic predictor defaults); the preset fields `spec.runtime` and `spec.predictor`; the discovery ConfigMap's `spec.runtime` and `spec.runtimes`. `modelServing.kserve.requireApi` and `modelManager.kserve.requireApi` check the `serving.kserve.io/v1alpha2` `LLMInferenceService` API (`--api-versions serving.kserve.io/v1alpha2` for an offline render). The llm-d controller's release (`kserve-llmisvc-resources`) renders the control plane's shared objects itself — `kserve.createSharedResources: true` is the default and a `false` is refused —, carries `controller.deploymentMode: Standard` and `gateway.disableIngressCreation: true` (the two values that lived on `kserve-resources`), receives the derived models-Gateway reference, and depends on `kserve-llmisvc-crd` alone; `model-manager` depends on it instead of on `kserve-resources`, and its range widens to `>=0.23.0 <2.0.0` (model-manager 1.0.0 is the release that composes `LLMInferenceService`s only). The Kyverno policies, network policies and the `PolicyException` of the serving namespace select the `LLMInferenceService` workload pod alone; `additionalIngressNamespaces` moved from `modelServing.networkPolicy.predictor` to `modelServing.networkPolicy`.

### Operator action

- **None** for an installation whose values carry none of the removed keys and whose models are served on llm-d (a Giant Swarm installation with the serving slice as `examples/serving-slice.yaml` composes it). The connectivity release drops the `kserve-vllm` `ClusterServingRuntime` (a model served as an `LLMInferenceService` never referenced it) and re-renders the serving namespace's policies for one pod shape.
- **The serving slice** (a `<cluster>-agent-platform` release, composed by hand or by cluster-manager): drop `components.kserve-crd` and `components.kserve-resources` from its values — the render refuses them — and, if set, the `kserve-resources:` block; its `deploymentMode` and `disableIngressCreation` are `kserve-llmisvc-resources.kserve.controller.*` now. On the upgrade the `kserve-crd` and `kserve-resources` `HelmRelease`s are uninstalled: the classic controller goes, the classic CRDs stay on the cluster (`helm.sh/resource-policy: keep`) and are the operator's to delete once no `InferenceService` is left (`kubectl get inferenceservices -A`); the shared `inferenceservice-config` ConfigMap, `Issuer` and `ClusterStorageContainer` are re-rendered by the `kserve-llmisvc-resources` release with the same names — its first reconcile races the uninstall (`timeout waiting for: [ConfigMap/<namespace>/inferenceservice-config status: 'NotFound']`: the uninstall deleted the ConfigMap the llm-d release had just rendered) and the next one succeeds; `flux reconcile hr kserve-llmisvc-resources -n <namespace> --force` skips the wait. The `clusterstoragecontainers.serving.kserve.io` CRD stays behind annotated `meta.helm.sh/release-name: kserve-crd`; both CRD charts carry it behind a `lookup` guard that renders it only for its own release, so hand it to the llm-d CRD release or its next schema change never reaches the cluster: `kubectl annotate crd clusterstoragecontainers.serving.kserve.io meta.helm.sh/release-name=kserve-llmisvc-crd meta.helm.sh/release-namespace=<namespace> --overwrite`, then `flux reconcile hr kserve-llmisvc-crd -n <namespace> --force` (its inventory lists the CRD afterwards).
- **A model still served on the classic path** (an `InferenceService` on the `kserve-vllm` runtime): serve it as an `LLMInferenceService` first — through model-manager's `load_model` of its preset on a cluster that runs the llm-d control plane — then move the release; the removal keeps no runtime for it.
- **A preset of your own** (`modelServing.presets`) with `spec.runtime` or `spec.predictor`: drop both; `LLMInferenceService` template fields go under `spec.template`. A model that needs another serving image gets it through the well-known configs' image (`kserve-runtime-configs`), never through a preset's runtime.
- **`modelServing.networkPolicy.predictor.additionalIngressNamespaces` set**: it is `modelServing.networkPolicy.additionalIngressNamespaces`.
- **Recognising it worked**: `kubectl -n <release namespace> get helmreleases` lists `kserve-llmisvc-crd`, `kserve-llmisvc-resources` and `kserve-runtime-configs` and no `kserve-crd` / `kserve-resources`; `kubectl get clusterservingruntimes` names no `kserve-vllm`; the discovery ConfigMap `agent-platform-model-serving` carries no `runtime` key; a loaded model is an `LLMInferenceService` (`kubectl -n <serving namespace> get llminferenceservices`).

## \<current\> → \<next\> (`modelServing.imageVerification` is on by default)

giantswarm/agent-platform#575: both charts' defaults carry `modelServing.imageVerification.enabled: true`. On an installation with the serving switch on and Kyverno served, the connectivity release renders the ClusterPolicy `<release>-model-serving-image-verification` on this upgrade: every container image of a model pod (the model pods of the serving namespace, one rule per pod shape, at CREATE and UPDATE) that matches `gsoci.azurecr.io/giantswarm/*` must carry a Sigstore bundle signature from the Giant Swarm CircleCI identity (issuer `https://oidc.circleci.com`, subject a pipeline definition), is pinned to its digest, and a pod whose image fails is denied. Every image a shipped preset's pod runs carries it — the curated model images, the llm-d runtime and sidecars, the KServe storage-initializer —, so a model served from the shipped presets on the platform's images is admitted as before. Running pods are untouched until they are recreated.

### Operator action

- **None** for an installation serving the shipped presets on the platform's images, and none for an installation that serves from a registry of its own (`modelServing.modelImages.registry`, a `kserve-runtime-configs` image override off `gsoci.azurecr.io/giantswarm/`): an image matching no pattern is left alone.
- **A model pod that runs an image under `gsoci.azurecr.io/giantswarm/` that the Giant Swarm CircleCI identity did not sign** — one pushed to the namespace by hand, one re-signed by a signer of your own — is refused after the upgrade. Before upgrading, either add that signer as an `attestors` entry (keyless `issuer` + `subject` or `subjectRegExp`, or `keys.publicKeys`; the fleet's entry stays beside it, any one signature admits) or set `modelServing.imageVerification.enabled: false`; the block is mirrored in both charts, set it on the release you compose from.
- **Recognising a refusal**: the model's Deployment stays at zero ready replicas and its ReplicaSet's `ReplicaFailure` condition (or `kubectl -n <serving namespace> describe rs`) carries Kyverno's admission error, `verify-model-images-<shape> failed to verify image <reference>: … sigstore bundle verification failed: no matching signatures found`; model-manager surfaces it as the model's phase. A pod that was admitted carries the annotation `kyverno.io/verify-images` listing every verified image with its digest, and its container images are digest references.
- **Recognising it worked**: `kubectl get clusterpolicy <release>-model-serving-image-verification` exists on a cluster with the serving switch on and is Ready; a model loaded after the upgrade runs digest-pinned images.

## \<current\> → \<next\> (the kagent line's, the Substrate line's and the Flux controllers' images from gsoci)

giantswarm/agent-platform#580: `kagent.registry` is `gsoci.azurecr.io`, `substrate.image.registry` is `gsoci.azurecr.io/giantswarm/substrate` and `flux-engine.instance.distribution.registry` is `gsoci.azurecr.io/giantswarm/fluxcd` — retagger's copies of the two lines' releases and of the Flux 2.9+ controllers under their upstream paths, the same digests as on ghcr.io (giantswarm/retagger#1229). The chart sources of the kagent and Substrate components stay on ghcr.io for now.

### Operator action

- **None** for an installation on the defaults. The kagent controller and UI, every Substrate control-plane pod, the atelet DaemonSet and the Flux controllers restart once onto the same image content from the other registry; the `kagent-default` WorkerPool rolls its workers (the worker image's registry changed) — running agent turns end with their actor, as on every WorkerPool change. A cluster that reaches no public registry no longer mirrors the two lines' images or `ghcr.io/fluxcd`; it still mirrors the two lines' charts (`components.kagent*.repository`, `components.substrate*.repository`).
- **`kagent.registry`, `substrate.image.registry` or `flux-engine.instance.distribution.registry` set in your values** (a mirror): they stand; nothing changes for you. A mirror of `ghcr.io/giantswarm/kagent` or `ghcr.io/giantswarm/substrate` can point at gsoci instead — the paths under the registry are the same.
- **The dev channel** (a `components.<name>.semverFilter` selecting the kagent or Substrate line's `-dev.giantswarm.` builds): dev builds are not copied to gsoci. Set `kagent.registry: ghcr.io` and `substrate.image.registry: ghcr.io/giantswarm/substrate` beside the filter, or the pods fail to pull.
- **Recognising it worked**: `kubectl -n <kagent namespace> get deploy kagent-controller -o jsonpath='{.spec.template.spec.containers[*].image}'` names `gsoci.azurecr.io/giantswarm/kagent/controller:<version>`; `kubectl -n ate-system get ds atelet -o jsonpath='{.spec.template.spec.containers[*].image}'` names `gsoci.azurecr.io/giantswarm/substrate/atelet:<version>`; `kubectl -n <release namespace> get fluxinstance flux -o jsonpath='{.spec.distribution.registry}'` reads `gsoci.azurecr.io/giantswarm/fluxcd`; `crictl images` on a node lists no `ghcr.io/giantswarm/kagent`, `ghcr.io/giantswarm/substrate` or `ghcr.io/fluxcd` image once the old pods are gone.

## \<current\> → \<next\> (image defaults from gsoci; `modelServing.imageVerification` defaults to the Giant Swarm identity in the Sigstore bundle format)

giantswarm/agent-platform#575: the hook Jobs' images of both charts (`gitops.hooks.image`, `gitops.hooks.helmImage`; `hooks.kubectlImage`, `hooks.opensslImage`) and the bundled Flux engine's operator image (`flux-engine.operator.image`) come from `gsoci.azurecr.io`; `modelServing.imageVerification` (off by default) gains defaults — `images: [gsoci.azurecr.io/giantswarm/*]`, one keyless attestor for the Giant Swarm CircleCI signing identity (issuer `https://oidc.circleci.com`, subject the pipeline definition that ran) and `type: SigstoreBundle`, the signature format cosign 3 writes and the architect orb produces.

### Operator action

- **None** for an installation on the defaults. A cluster that reaches no public registry no longer mirrors `registry.k8s.io/kubectl`, `docker.io/alpine/k8s`, `docker.io/alpine/openssl` and `ghcr.io/controlplaneio-fluxcd/flux-operator` for the two charts' hooks and the bundled engine. An installation with the KServe components on rolls the KServe controllers once onto the `0.4.x` charts (their image defaults move to gsoci; a served model's pods are untouched until they are recreated, and a new pod's `storage-initializer` and `agent` come from gsoci); a BOM pins the five at `0.4.1` or later (from 0.4.1 the storage-initializer's resources follow `kserve.storage.resources`).
- **`modelServing.imageVerification.enabled: true` with attestors of your own**: the rule now reads Sigstore bundles. If your signer writes cosign 2's `.sig` tags, set `modelServing.imageVerification.type: Cosign`; a bundle-format signature (cosign 3, the architect orb) needs no change. A block that left `images` or `attestors` empty never rendered (the guards refuse it), so no render changes silently.
- **Recognising it worked**: both charts' hook Jobs and the `flux-operator` Deployment name `gsoci.azurecr.io/giantswarm/…` images; with the switch on, the `verifyImages` rule of `<release>-model-serving-image-verification` carries `type: SigstoreBundle` and the CircleCI attestor.

## \<current\> → \<next\> (the pre-pull DaemonSet is a hook object; its selector replaces the default)

giantswarm/agent-platform#562, #563: `modelServing.prepull.nodeSelector` defaults to `{}` in both charts and the template holds Karpenter's `karpenter.k8s.aws/instance-gpu-manufacturer: nvidia`, so a selector an installation sets renders alone (the pool's label still merged under it); and the pre-pull DaemonSet is created by the `post-install,post-upgrade,post-rollback` hooks instead of being a release resource, so nothing waits for its pods — an image that cannot be pulled yet leaves them retrying and the connectivity release Ready. A `pre-delete` hook Job removes the DaemonSet on uninstall.

### Operator action

- **None** for an installation on the defaults. The first upgrade deletes the release-owned DaemonSet and the post-upgrade hook creates it again — its pods restart once, on images already present — and so does every later upgrade (a hook object is replaced, not patched).
- **`modelServing.prepull.nodeSelector` set in your values**: it stands and is now the whole selector; Karpenter's key is no longer merged next to it. Remove a post-renderer or a `null` that stripped the default key. An installation with GPU nodes of both kinds selects them by a label they share — the GPU operator's `nvidia.com/gpu.present: "true"`, say — since a `nodeSelector` is a conjunction.
- **A workaround for the wait** — `disableWait` on the connectivity HelmRelease, a longer `timeout`, a post-renderer taking the DaemonSet out — can go: nothing waits for the DaemonSet any more.
- **Recognising it worked**: `kubectl -n <serving namespace> get daemonset <release>-model-serving-prepull -o jsonpath='{.metadata.annotations.helm\.sh/hook}'` reads `post-install,post-upgrade,post-rollback`; `helm get manifest` of the connectivity release no longer lists the DaemonSet (`helm get hooks` does); the HelmRelease reaches Ready while a pre-pull pod is still `Init:ImagePullBackOff`.

## \<current\> → \<next\> (the serving slice's llm-d images come from the `llm-d-fast/` prefix)

giantswarm/agent-platform#568: the meta chart's `kserve-runtime-configs:` block passes `kserve.llmisvcConfigs.imageRegistry: gsoci.azurecr.io/giantswarm/llm-d-fast/`, and `modelServing.prepull.images` names `gsoci.azurecr.io/giantswarm/llm-d-fast/llm-d-cuda:v0.8.0` — the same images as the byte-identical mirror at `gsoci.azurecr.io/giantswarm/`, re-layered (zstd, layers of at most 1.2 GB) so a node pulls them over several streams.

### Operator action

- **None** for an installation that follows the chart's defaults. The well-known configs change their image references, so a served `LLMInferenceService` rolls once onto the re-layered image on its next reconcile; the pre-pull DaemonSet rolls with it and warms the new reference on every pool node.
- **`kserve-runtime-configs.kserve.llmisvcConfigs.imageRegistry` set in your values** (a private registry): it stands. Set `modelServing.prepull.images` to the matching `llm-d-cuda` reference under your prefix, and mirror the `llm-d-fast/` set — or the byte-identical one — there.
- **To stay on the byte-identical mirror or on upstream**: `kserve-runtime-configs.kserve.llmisvcConfigs.imageRegistry: gsoci.azurecr.io/giantswarm/` (or `ghcr.io/llm-d/`) and `modelServing.prepull.images: [gsoci.azurecr.io/giantswarm/llm-d-cuda:v0.8.0]` (or the `ghcr.io/llm-d/` reference). The two must carry the same prefix: the pre-pull warms exactly the image the predictor runs.
- **Recognising it worked**: the pre-pull pod's init container and the model pod's runtime container name an image under `…/llm-d-fast/`, and the predictor's `Pulled` event reads "already present on machine".

## \<current\> → \<next\> (the cache claim's defaults are 100Gi at 500 MiB/s; the default class is named with a digest of its parameters)

giantswarm/agent-platform#570: `modelServing.cache.pvc.size` defaults to `100Gi` (was `500Gi`) and the claim's gp3 class to `throughput: "500"`, `iops: "3000"` (was 1000 / 4000): the loader reads at about 300 MB/s on either tier, the download writes at the Hub's ≈ 200 MB/s, and two served models need well under 40 GiB. A StorageClass's parameters are immutable, so the default class is now `agent-platform-connectivity-hf-cache-<digest>` (eight hex characters of provisioner and parameters); the previous `agent-platform-connectivity-hf-cache` goes with the upgrade.

### Operator action

- **None.** An installation with a claim keeps it as it is: the hook applies the claim on the class it has and at its size (a claim never shrinks), and a bound volume works on without the removed class. A fresh installation gets a `100Gi` claim on the new class. Expect one Helm revision of the connectivity release (the class replaced, the hook re-run).
- **To move an existing installation to the new defaults**: delete the claim while no model is served (`kubectl -n <serving namespace> delete pvc hf-cache` — the volume and the downloaded weights go with it); the next upgrade applies it at `100Gi` on the new class, and the next served model downloads its weights once more.
- **To keep growing an existing claim that sits on the removed class** (a claim grows only on a class the cluster has): render that class again under its old name — `modelServing.cache.storageClass.name: agent-platform-connectivity-hf-cache` with `parameters` `type: gp3`, `iops: "4000"`, `throughput: "1000"` — and the claim is on the rendered class as before.
- **To keep the previous tier on a fresh installation**: the same `parameters` (the class then renders under that tier's digest) and `pvc.size: 500Gi`.
- **Recognising it worked**: `kubectl get storageclass` lists `agent-platform-connectivity-hf-cache-<digest>` and no longer the digest-free name (unless you named it), and `kubectl -n <serving namespace> get pvc hf-cache` shows the size and class the claim had before — or `100Gi` on the new class where none existed.

## \<current\> → \<next\> (the Substrate worker image follows the chart's Substrate pin; the Substrate line moves to `v0.0.30-gs.4`)

giantswarm/agent-platform#466: the kagent WorkerPool's `workerImage` is now **derived from `components.substrate.versionRange`'s floor** — `<substrate.image.registry>/ateom-gvisor:<floor>`, `ghcr.io/giantswarm/substrate/ateom-gvisor:0.0.30-gs.4` — and merged over the kagent block the chart forwards. The kagent chart's own stamp (the Substrate its build was published against) no longer reaches the cluster, so the atelet and the worker are one Substrate release whatever kagent build the kagent range admits. Chart 4.15.2 had admitted kagent `0.11.0-gs.14` (a `0.0.30` worker) under its `0.0.27-gs.9` atelet and booted no golden actor. `components.substrate` / `components.substrate-crds` move to `>=0.0.30-gs.4 <0.0.31-0` (the bounded golden boot, giantswarm/substrate#39 — the worker the fleet's WorkerPools already run through kagent `0.11.0-gs.20`'s stamp).

### Operator action

- **None** for an installation that follows the current chart: the resolved kagent (`0.11.0-gs.20`) already stamps the `0.0.30-gs.4` worker, so the WorkerPool's `spec.workerImage` is unchanged and **the pool does not roll**; the substrate releases resolve `0.0.30-gs.4` as before. An installation whose WorkerPool runs another worker (an exact older kagent pin) rolls the pool once, one worker at a time under the budget — a turn in flight on a replaced worker is lost, a session paused on it too.
- **`kagent.substrateWorkerPool.workerImage` set in your values**: leave it unset (the chart derives it; a mirror sets `substrate.image.registry`, which the derived image follows), or make sure it names an `ateom-gvisor` image **tagged `0.0.30-gs.4`** — another tag, or a digest alone, now fails the render naming the key, the release and the derived image.
- **`components.substrate.versionRange` set in your values**: it must confine one release — an exact version, or `>=X.Y.Z-gs.N <X.Y.(Z+1)-0` (what `values.yaml` and the fleet template render). `0.x`, `~`, `^`, a `<=` ceiling or a floor alone fail the render naming the range.
- **Re-pinning Substrate from now on** is the two `versionRange`s alone; the worker follows. Expect the pool to roll once per re-pin. `make verify-worker-image` fails when the kagent build the kagent range admits was published against another Substrate release than the chart pins — move the kagent range and the Substrate range together then.
- **Recognising it worked**: `kubectl -n kagent get workerpool kagent-default -o jsonpath='{.spec.workerImage}'` and `kubectl -n ate-system get ds atelet -o jsonpath='{.spec.template.spec.containers[0].image}'` name the same Substrate version.
## \<current\> → \<next\> (klaus-gateway drops the crd and configmap routing stores; the meta chart stops setting `klausGateway.crd.install`)

giantswarm/klaus-gateway#271 removes the `crd` and `configmap` routing stores, the `ChannelRoute` CRD and the embedded controller from klaus-gateway, and that chart's `values.schema.json` is closed (`additionalProperties: false`), so it refuses `crd.*` and `controller.*`. The meta chart forwards the whole `klausGateway` block to the klaus-gateway release and its defaults carried `klausGateway.crd.install: true`, so this release has to be on an installation **before** the klaus-gateway release that drops those keys rolls — the component range `>=1.10.0 <2.0.0` takes it with no PR, and a values file the schema refuses fails the Helm upgrade: the klaus-gateway HelmRelease sticks, with its pods up on the old revision. The connectivity chart's Kubernetes API egress for the gateway pod (`-klausgateway-store-egress`) now has one gate, the Secret link store (`klausGateway.obo.store: secret` with OBO on); the Valkey rule and every other policy are unchanged.

### Operator action

- **None** for an installation on `klausGateway.routing.store: valkey` — all three are. The klaus-gateway release gets one Helm revision (a values change: `crd.install` leaves the forwarded block, and the current klaus-gateway chart defaults it to `true`, so the rendered objects do not change) and no pod rolls.
- **An installation that set `klausGateway.crd.*` or `klausGateway.controller.*` in its own values must remove them** before the next klaus-gateway chart rolls. Left in place they reach the release through the whole-block forward, the closed schema refuses them and the klaus-gateway HelmRelease fails validation (`values don't meet the specifications of the schema`) and stays on its last revision. None of the fleet's installations sets either.
- **An installation that ran `klausGateway.routing.store: crd` or `configmap`** switches to `valkey` first (the platform's own Valkey, `components.valkey`; the meta chart fills `routing.valkey` from that release) — the two stores are gone from the gateway. None did.
- **Recognising it worked**: in the meta chart's namespace (`flux-giantswarm` on the fleet), `kubectl -n flux-giantswarm get helmrelease klaus-gateway -o jsonpath='{.spec.values.crd}'` is empty, the release is `Ready`, and the gateway pod's age is unchanged.

## \<current\> → \<next\> (the agentgateway data plane runs two replicas behind a `PodDisruptionBudget`, spread across nodes)

`gateway.parameters` gains `replicas` (`2`), `podDisruptionBudget` (`enabled: true`; the spec is `maxUnavailable: 1` unless `minAvailable` or `maxUnavailable` is set) and `spread` (`enabled: true`, `topologyKeys: [kubernetes.io/hostname]`, `maxSkew: 1`, `whenUnsatisfiable: ScheduleAnyway`, and `matchLabelKeys: [pod-template-hash]` so a rollout spreads the new `ReplicaSet` against itself rather than against the revision it replaces), rendered into the `AgentgatewayParameters` the agentgateway controller reconciles the data-plane `Deployment` from (`templates/agentgateway/agentgatewayparameters.yaml`). The meta chart declares the same keys at the same defaults and forwards `agentgateway.controller.replicaCount: 2` to the controller release.

### Operator action

- **None** for the default shape. Every installation with the agentgateway component on rolls the data plane once (the second pod, the `PodDisruptionBudget` and the spread constraint arrive in one Deployment revision; the default `RollingUpdate` surges first) and the controller once (a second pod behind the chart's leader election). Budget two more pods of the data plane's and the controller's size on the node pool.
- Two nodes are not required to schedule: `whenUnsatisfiable: ScheduleAnyway` lets a single-node cluster place both pods on its one node. A **drain of that single node then waits on the budget** (the first eviction succeeds, the replacement pod cannot schedule on the cordoned node, the second eviction is refused until the drain times out); set `gateway.parameters.podDisruptionBudget.enabled: false` on a single-node cluster. `DoNotSchedule` pins the spread; the second pod then stays Pending on one node.
- A multi-zone node pool spreads across zones too with a second key: `gateway.parameters.spread.topologyKeys: [kubernetes.io/hostname, topology.kubernetes.io/zone]`.
- **The second controller pod is not node redundancy.** Leader election is on (the controller's manager defaults `DisableLeaderElection` to false, the chart grants the lease and sets no `AGW_DISABLE_LEADER_ELECTION`), so the two pods do not both reconcile the data plane or write `Gateway` status — the status syncer runs on the leader alone, the xDS syncer on every replica. But the packaging chart's schema admits no `controller.podDisruptionBudget`, no `affinity` and no `topologySpreadConstraints`, so the two pods cannot be spread and often land on one node: what the second replica covers is a pod-level failure and a rolling restart, not a node reboot. A budget and a spread for the controller follow a schema fix there (giantswarm/agentgateway#51).
- `minAvailable` is set as such (`gateway.parameters.podDisruptionBudget.minAvailable: 1`, or a percentage) — through the meta chart too, with no `maxUnavailable: null` next to it: the `maxUnavailable: 1` default is emitted by the connectivity template only when neither field is set.
- `gateway.parameters.podAnnotations` **loses its `karpenter.sh/do-not-disrupt: "true"` default** (4.15.0, #431). That annotation was the answer to a single data-plane pod; with two replicas, the budget and the spread it would pin both pods' nodes against Karpenter's consolidation, drift and expiry indefinitely, and the budget — what actually holds a drain to one pod — would never be consulted. Karpenter may now consolidate or drift a data-plane node, one pod at a time. What the annotation still bought is the streams open on the evicted pod: those are cut at the shutdown window (10 s still accepting, draining to the 55 s deadline) instead of carried over. An installation that would rather have the node churn stop sets `gateway.parameters.podAnnotations."karpenter.sh/do-not-disrupt": "true"` back.
- The previous shape is `gateway.parameters.replicas: 1`, `gateway.parameters.podDisruptionBudget.enabled: false`, `gateway.parameters.spread.enabled: false` (and `agentgateway.controller.replicaCount: 1` through the meta chart).
- `unhealthyPodEvictionPolicy` is the third key the budget passes through (`gateway.parameters.podDisruptionBudget.unhealthyPodEvictionPolicy: AlwaysAllow` to let a drain evict a data-plane pod that is not Ready). Setting it alone keeps the `maxUnavailable: 1` default next to it.
- The render refuses `podDisruptionBudget` with both `minAvailable` and `maxUnavailable`, a key that is not one of the three it passes through (the block is open in the schema, so a misspelt `minAvailabe` would otherwise be dropped in silence), a string that is not a percentage from `0%` to `100%`, a fractional or negative number, an `unhealthyPodEvictionPolicy` outside `IfHealthyBudget`/`AlwaysAllow`, any budget that allows no eviction (an integer `minAvailable` at or above `replicas`, a percentage `minAvailable` that rounds up to every replica — above 50% at two replicas —, a zero `maxUnavailable`), `spread.enabled` with an empty `topologyKeys` or an empty key in it, and `replicas` or `maxSkew` below 1.
- **Do not null out `replicas`, `spread.maxSkew` or `spread.whenUnsatisfiable`** to "get the default": Helm deletes the key at the layer where the null is set, so the chart sees a missing key rather than a value, and no schema minimum or enum can catch it. Each is refused with a message naming the key. (Unguarded, `replicas` alone rendered `deployment.spec.replicas: 0` and scaled the data plane to zero.)
- MCP clients that still use the legacy **SSE** transport through the data plane hold pod-local sessions, and two replicas break them outright: the session lives on the pod that answered `/sse`, the ClusterIP Service balances each later POST on its own, and a POST that lands on the other pod finds no session. This is not limited to pod changes. Move such clients to streamable-HTTP (the platform's own `RemoteMCPServer`s already use it and survive a pod change), or run that installation at `gateway.parameters.replicas: 1`.

## \<current\> → \<next\> (model-manager ships with every installation by default, with no backend; the model-manager line moves to `>=0.22.0`)

giantswarm/agent-platform#329 (bumblebee-plans#46 round 3, D3/D4/D5/D7; epic giantswarm/giantswarm#37639): `components.model-manager.enabled` now defaults to `true`, and the block the meta chart forwards names **no backend** — neither `model-manager.backend` (the old default, `ollama`) nor `model-manager.backends`. The release starts with zero backends (model-manager 0.22.0's zero-backend start-up, range `>=0.22.0 <1.0.0`); backends are registered at runtime as labelled ConfigMaps in model-manager's namespace — by a person through the `add_backend` tool or the portal's Serving page, by cluster-manager for a GPU node pool — and appear on the Serving page without a chart change. See model-manager's [docs/backends.md](https://github.com/giantswarm/model-manager/blob/main/docs/backends.md) for the document, its labels and who may write it.

- **An installation that set nothing for model-manager** gains exactly the model-manager objects on its next reconcile: the OCIRepository and HelmRelease, and in the connectivity release the MCPServer CR, the JWT policy and the network policies, rendered from `global.identity` and the shared OAuth secret as for the other resource servers — no per-installation value is required. The default egress opens the identity provider only: no model server, no Hub.
- **An installation with a static backend** (`model-manager.backend: ollama` with `model-manager.ollama.endpoint`, or `model-manager.backends: [...]`) renders byte-identically: the guards demand an endpoint only for a backend that *is* listed, exactly as before, and `backend: ollama` / `backends: [ollama]` without an endpoint still fail the render.
- **With `components.kagent` off** the meta chart derives `kagent.disableWiring: true` for the model-manager release — the release must not wire ModelConfigs into a kagent the installation does not run. With kagent on, `model-manager.kagent.disableWiring` stands as set. **With `components.muster` off** it derives `muster.mcpServer.enabled: false`: the MCPServer CRD ships with muster, so model-manager's MCP surface follows it and the REST API stays. **With muster's OAuth server off** (`muster.muster.oauth.server.enabled: false`, the lab shape of `examples/kind-lab-dex.yaml`) it derives `oauth.enabled: false`: a platform without a login has no issuer for model-manager to trust.
- **Model-manager's OAuth guard**: a `model-manager.oauth.dex.issuerURL` / `dex.clientID` / `existingSecret` that disagrees with `global.identity` fails the render (the platform has one login provider), checked only where both sides are set. A missing input was reported by the model-manager release itself, which failed on the installations that set `global.identity.issuerUrl` alone; since giantswarm/agent-platform#484 the meta chart fills model-manager's client, secret, issuer and base URL from muster's OAuth server block and the connectivity render names what is still missing (see that entry above).
- **A backend registered at runtime and an enforcing network policy** (giantswarm/agent-platform#478): the connectivity chart's egress policy for model-manager is rendered from the static inputs, so a backend registered at runtime is not opened by it — under the cilium flavour an in-cluster Ollama on `:11434` is dropped, under the kubernetes flavour everything but 443. `modelManager.networkPolicy.registeredBackends` is the one input: a list of the destinations the installation allows — `{cidr, port}` entries in both flavours, `{fqdn, port}` under cilium (a name for an in-cluster Service: Cilium's CIDR rules match neither pods nor nodes) — rendered as one more egress rule each next to the static-backend rules; empty (the default) renders nothing.

### Operator action

- **None to install.** Flux resolves the new default and the new range on its next reconcile.
- **To opt out** set `components.model-manager.enabled: false` — the render then carries nothing of model-manager's, as before the flip.
- **A slice release beside the platform's release** (the serving or runtime profile of #326/#317, `ci/test-slice-*-values.yaml`) sets `components.model-manager.enabled: false` like muster, dicebear and valkey: the platform's release owns model-manager, and the slice's backends are registered with it at runtime.
- **Recognising it worked**: `kubectl -n agent-platform get helmrelease model-manager` is `Ready`; `list_backends` through the platform's MCP answers an empty list until a backend is registered.
- **Registering a backend under an enforcing network policy**: put its destination in `modelManager.networkPolicy.registeredBackends` in the same change as the registration — the in-cluster Ollama of the Serving page as `- {fqdn: ollama.models.svc.cluster.local, port: 11434}` (cilium) or `- {cidr: <its Service's or pods' block>, port: 11434}` (kubernetes), an LM Studio on the LAN as `- {cidr: 192.0.2.7/32, port: 1234}`. Without it `add_backend` succeeds, the backend shows on the Serving page and every model call fails with a connection timeout — a policy drop, not a model-manager error. A `cidr` that does not parse, a missing `port` and an `fqdn` under the kubernetes flavour fail the render naming the entry; `make verify-managers` asserts the rule in both flavours.

## \<current\> → \<next\> (the Substrate line moves to `v0.0.30-gs.2`: the worker pool can be spread over nodes and zones)

giantswarm/agent-platform#472, second half: Substrate `v0.0.30-gs.2` (the carried patch giantswarm/giantswarm#37797) is the first release whose `WorkerPool` CRD carries `spec.template.topologySpreadConstraints` and `spec.template.podAntiAffinity`. `components.substrate` / `components.substrate-crds` move to `>=0.0.30-gs.2 <0.0.31-0` and `agent-platform.substrate.workerPoolSpreadFloor` names that release, so `kagent.substrateWorkerPool.template.topologySpreadConstraints` / `podAntiAffinity` now **pass the render and reach the `WorkerPool` verbatim**; an installation that pins the Substrate range below `0.0.30-gs.2` still has them refused, naming the key, the floor and the range. The release also carries giantswarm/substrate#35: a paused actor whose node is gone fails its resume fast (`LOCAL_SNAPSHOT_GONE`) instead of hanging for the workflow deadline. The worker image the kagent chart stamps (`ateom-gvisor:0.0.30-gs.1`) is unchanged and runs under the gs.2 control plane — the release touches ate-controller, the CRD and ate-api only.

### Operator action

- **None to install.** Flux resolves the new range on its next reconcile: the `substrate-crds` release brings the two fields, the Substrate control plane rolls (`ate-api-server`, `ate-controller`, the `atenet` router, egress and dns, the `atelet` DaemonSet), the worker pods and the goldens are untouched — the `WorkerPool` template did not change. A turn placed during the control-plane roll may wait a few seconds on ate-api.
- **Spreading the pool** is a values change on `kagent.substrateWorkerPool.template` — recommended: hostname `maxSkew: 1`, `minDomains: 2`, `whenUnsatisfiable: DoNotSchedule` (the provisioner adds the second node) and zone `maxSkew: 1`, `ScheduleAnyway`, both with a `labelSelector` on `ate.dev/worker-pool: <pool name>` (README "Agent Substrate", "Spread"; the fleet template renders exactly that behind a knob). It is a `spec.template` change and **rolls the pool's Deployment once** (one worker at a time under the budget; a turn in flight on a replaced worker is lost, a session paused on it too; the goldens are untouched) — land it in a quiet window, per installation.
- **Recognising it worked**: `kubectl -n kagent get workerpool kagent-default -o jsonpath='{.spec.template.topologySpreadConstraints}'` echoes the constraints (below gs.2 the apiserver dropped them and the field read empty), `kubectl -n kagent get pods -l ate.dev/worker-pool=kagent-default -o wide` shows the workers on at least two nodes once a spread is set, and `make verify-workerpool` forwards the spread at the floor and refuses it below.

## \<current\> → \<next\> (the Substrate worker pool gets a `PodDisruptionBudget`; the Karpenter knobs of the pool template are documented; a spread value is refused until the Substrate line carries it)

giantswarm/agent-platform#472: the platform runs every agent on the one Substrate `WorkerPool` (`kagent.substrateWorkerPool`, four gVisor workers, one actor each), and nothing guarded its workers against voluntary disruption — no budget selected them, no annotation kept Karpenter's consolidation off their node — while on gazelle (2026-09-15) Karpenter had bin-packed all four onto one spot node. Decided (2026-09-15): the pool **stays on spot** and the workers get a **`PodDisruptionBudget` only**; `karpenter.sh/do-not-disrupt` and `karpenter.sh/capacity-type: on-demand` stay documented knobs an installation may set, unset by default.

- **`kagent.substrateWorkerPool.podDisruptionBudget`** — new, **on by default** (`maxUnavailable: 1`, `unhealthyPodEvictionPolicy: AlwaysAllow`): a `PodDisruptionBudget` named after the pool (`kagent-default`) in the kagent namespace, rendered by the connectivity chart, selecting the worker pods by Substrate's `ate.dev/worker-pool: <pool>` label. A voluntary drain (consolidation, a node roll, `kubectl drain`) moves one worker at a time; `ALLOWED DISRUPTIONS 1` with four Ready workers. The key never reaches the kagent release (`components.kagent.omitKeys`).
- **The two Karpenter knobs of `kagent.substrateWorkerPool.template`** are documented in values.yaml and the README with their effect and caveats: `annotations: {karpenter.sh/do-not-disrupt: "true"}` keeps consolidation, drift and expiry off a worker node (a drift roll then waits for the NodePool's `terminationGracePeriod` — a NodePool without one never rolls the node while a worker is on it); `nodeSelector: {karpenter.sh/capacity-type: on-demand}` is the only knob that covers a spot interruption (Karpenter-only — never on CAPZ, on-prem or a cluster-aws node pool, where the workers would stay `Pending`). Both forward verbatim; `make verify-workerpool` asserts they reach the `WorkerPool` as written.
- **`template.topologySpreadConstraints` and `template.podAntiAffinity` are refused at the render** — and so is any other key `WorkerPool.spec.template` does not have (`labels`, `annotations`, `nodeSelector`, `tolerations`, `priorityClassName`, `nodeAffinity`, `resources` are its fields): the CRD is a structural schema that prunes unknown keys silently, so a value that looked applied did nothing. The two spread keys are admitted once `components.substrate.versionRange`'s floor is the Substrate release that carries them (giantswarm/giantswarm#37797; `agent-platform.substrate.workerPoolSpreadFloor` in `_helpers.tpl` names it — empty until that release is out).
- **`kagent.controller.substrate.defaultWorkerPool` is inert on kagent API v2** and values.yaml now says so: the kagent chart renders it into the controller's `SUBSTRATE_DEFAULT_WORKERPOOL_*` env and nothing in the line reads them — every `ActorTemplate` is pinned to the pool of the Harness that admitted it (`kagent.harness`, whose `workerPoolRef` follows `substrateWorkerPool.name`).

### Operator action

- **None to take the budget.** It is a new object in the kagent namespace; no pod rolls. `kubectl -n kagent get pdb kagent-default` reads `MAX UNAVAILABLE 1`, `ALLOWED DISRUPTIONS 1` with four Ready workers. Opt out with `kagent.substrateWorkerPool.podDisruptionBudget.enabled: false`. **Know what it does not do:** a spot reclaim is not a voluntary eviction — the node goes two minutes after the notice whatever the budget says, and every worker on it with its turns in flight and its paused sessions (giantswarm/giantswarm#37795).
- **Decide the two knobs per installation** — both change `spec.template`, and **every `spec.template` change rolls the pool's Deployment once** (`RollingUpdate` 25 %/25 %, one worker at a time under the budget; about a minute per worker on a node that is up, about three when Karpenter launches one): a turn in flight on a replaced worker is lost, a session paused on it too, the goldens are untouched. Land it in a quiet window. On the fleet the capacity type is `agentPlatform.workerPoolCapacityType` in the installation's config (`shared-configs` default `apps/agent-platform`; giantswarm/shared-configs#738 adds the annotation knob).
- **An installation that already carries a spread constraint in `kagent.substrateWorkerPool.template`** — none is known — fails the render with a message naming the key and the range; the value was doing nothing (pruned at admission). Remove it until the Substrate range's floor is the release that carries the field, then put it back.
- **Recognising the old state**: `kubectl -n kagent get pdb` lists `kagent-controller` and the database budget but nothing selecting `ate.dev/worker-pool`; `kubectl -n kagent get workerpool kagent-default -o jsonpath='{.spec.template}'` shows no key the CRD does not carry (the apiserver dropped it), whatever the values said. After the upgrade the budget is there and `make verify-workerpool` (in CI) holds the forwarding.
## \<current\> → \<next\> (the kagent controller gets a VerticalPodAutoscaler: `kagent.controller.vpa`, `InPlaceOrRecreate`)

giantswarm/agent-platform#455: the connectivity chart renders a `VerticalPodAutoscaler kagent-controller` in the kagent namespace on the controller Deployment wherever the cluster serves `autoscaling.k8s.io/v1` (`kagent.controller.vpa.enabled: auto`). Its update mode is `InPlaceOrRecreate`: the running pod's CPU and memory requests are resized in place, no eviction and no roll. The chart's limits stay (`controlledValues: RequestsOnly`); the recommendation is held between the chart's requests (100m / 128Mi) and a step under its limits (1900m / 480Mi). Requests equal to the limits on both resources would turn the Burstable pod Guaranteed, and Kubernetes refuses a resize that changes the QoS class — so `maxAllowed` must stay under the limits.

### Operator action

- **None** on a Giant Swarm management cluster (VPA 1.5.1 from vertical-pod-autoscaler-app 6.1.2 on Kubernetes 1.35; graveler verified): the connectivity release adds the one object, and the recommender applies its first recommendation in place after it has gathered history. The controller pod is not rolled.
- **A cluster whose VPA is older than 1.5.0**: the `InPlaceOrRecreate` mode is behind a feature gate in 1.4 and unknown to the 1.3 CRD, so the connectivity release would fail on the object. Set `kagent.controller.vpa.updateMode: Initial` (applied on the pod's next roll) or `Off` (recommendations only), or upgrade the VPA first.
- **A cluster without the VPA CRD** (`auto` resolves off): nothing renders. `kagent.controller.vpa.enabled: false` opts out on a cluster that has it.
- A resize the cluster cannot apply in place (the node out of room; a `maxAllowed` raised to the limits, which would change the QoS class) makes the VPA fall back to an eviction, which the controller's `PodDisruptionBudget minAvailable: 1` refuses. The pod then keeps its requests until its next roll; nothing is stuck. Only requests move, and a request decrease applies in place.

## \<current\> → \<next\> (the kagent line moves to `v0.11.0-gs.16`: context compaction for every platform agent)

`components.kagent` / `components.kagent-crds` move to `>=0.11.0-gs.16 <0.11.1-0` — the release that carries kagent-dev/kagent#2790: `spec.context.compaction` on the AgentTemplate CRD and the Go ADK runtime honouring it (giantswarm/giantswarm#37792). The compaction default itself is the agent chart's (giantswarm/agent `1.3.0`, `context.compaction`: tail retention at 24 000 prompt tokens, the last four events kept, the summaries on the agent's own model), which every agent HelmRelease follows on range `1.x`; this chart moves the CRD floor under it.

### Operator action

- **None to install.** Flux resolves the new range on its next reconcile: the kagent-crds release brings the field, the kagent controller rolls, the platform Harness moves to the release's Go ADK digest and **every admitted `AgentTemplate` recompiles** (a new golden snapshot each, about 20 s per template, the pool's workers busy meanwhile). When the agent chart `1.3.0` is admitted (its OCIRepository range `1.x`, ten minutes at most), every agent's template gains `spec.context.compaction` and recompiles once more. The order matters and is the chart's: the CRDs move before the agents render the field (`components.kagent` `dependsOn` `kagent-crds`; the agent chart is a separate release that reconciles on its own interval), so an agent rendered before the CRD moved would have had the field pruned in silence — helm-controller's drift detection re-applies it on the release's next reconcile once the CRD knows it.
- **Opting out, per agent**: `context.compaction.enabled: false` on the agent's HelmRelease values (the portal keeps keys it does not own); `tokenThreshold` / `eventRetentionSize` to move the point; `summarizer.modelConfig` for a cheaper summariser. There is no platform-wide switch: the default is the chart's, and a GitOps-owned agent sets its own values.
- **Recognising it worked**: the actor's startup log (`kubectl -n kagent logs <worker pod> -c ateom | grep 'context compaction'`, or the golden boot's log through Substrate) reads `context compaction enabled token_threshold=24000 event_retention_size=4 …`; on a turn that crosses the threshold agentgateway's LLM listener log (`listener=llm`) shows one extra model call — the summary, with the transcript as its input — and the following calls' `gen_ai.usage.input_tokens` back near the prefix plus the retained tail instead of the whole history. `kubectl -n kagent get agenttemplate <name> -o jsonpath='{.spec.context}'` shows the field; empty on an agent the CRD pruned it from.

## \<current\> → \<next\> (`agent-platform-connectivity` follows the meta chart's own version; a pin on it is refused)

giantswarm/agent-platform#450: the wiring chart is published off the same tag as this chart, but its `versionRange` was a range of its own (`>=4.0.0 <5.0.0`) that a BOM pinned separately — and every BOM's connectivity lagged the moment the meta chart moved. Three releases in a row forwarded a key the pinned connectivity's closed schema refused (#431, #441, #339), failing the release on every BOM-pinned installation. `components.agent-platform-connectivity` is now `releasedWithChart: true` with an empty `versionRange`: the OCIRepository carries the meta chart's own exact version, so the connectivity release rolls exactly when the meta chart rolls.

### Operator action

- **None** for an installation on the chart's defaults: the connectivity OCIRepository's `semver` changes from the range to the exact version of the meta chart it runs. For an installation on the current release that is the chart the range resolved to already; for one whose connectivity had lagged (a BOM that pinned it) it is an upgrade to the meta chart's version, which is the pair that was tested together.
- **A BOM that pins `components.agent-platform-connectivity.versionRange`** must drop the pin: the render refuses it (`pins a chart that is released with this chart`). The example BOM no longer carries one; `tests/verify-components.py` refuses one in it.
- **A lab that follows a branch's connectivity build** keeps its knobs: a `versionRange` together with a `semverFilter` (the dev channel) or with another `repository` (a chart pushed by hand) is admitted as before. A lab that installs the meta chart from a checkout (`platform.chartPath`) renders connectivity at the checkout's placeholder version, which no registry publishes — set the dev channel of your branch on the connectivity entry, the way the agentlab skill's loop C does.
- **Recognising the old state**: `kubectl -n <flux namespace> get ocirepository agent-platform-connectivity -o jsonpath='{.spec.ref.semver}'` prints a range (`>=4.0.0 <5.0.0`) or a pin; after the upgrade it prints the meta chart's version.

## \<current\> → \<next\> (the actors reach the OTLP gateway; the pre-response trace flush is capped at 0.5 s)

giantswarm/agent-platform#456: every turn ended 3 s after its task had completed — the Go ADK's pre-response trace flush (`KAGENT_PRE_RESPONSE_TRACE_FLUSH`, set by the controller on Substrate actors) spent its full 3 s deadline because `substrate-atenet-egress`, the actors' egress allow-list, opened nothing towards the OTLP gateway. The connectivity chart now opens the gateway kagent.otel names on the egress gateway and on the controller's policy (the pods of the endpoint's namespace on its port — kube-system:4317 by default; the controller's rule was the `cluster` entity on 4317, now the namespace), and the platform Harness's env carries `OTEL_LOGGING_ENABLED=true`, `OTEL_EXPORTER_OTLP_HEADERS=X-Scope-OrgID=giantswarm` and `KAGENT_TRACE_FLUSH_TIMEOUT_MS=500`.

### Operator action

- **None** for an installation on the chart's `kagent.otel` defaults: the two policies gain a rule on the next reconcile, the Harness's env changes and the kagent controller recompiles every admitted template (a new golden snapshot each; the agents stay Ready, a turn during the recompile waits for it). A turn's "done" (Swarmgeist's ✅, the portal's receipt) follows the answer within about half a second instead of 3–3.6 s.
- **An installation that overrides `kagent.harness.env`** replaces the whole list (Helm list semantics): carry the three new entries next to `KAGENT_PROPAGATE_TOKEN`, or the flush stays at the ADK's 3 s and the actors' logs keep posting to the gRPC port.
- **An installation whose OTLP endpoint is not an in-cluster Service address** (`kagent.otel.*.exporter.otlp.endpoint` on a plain hostname or an IP) gets the `cluster` entity on the endpoint's port, as before; an endpoint outside the cluster needs the installation's own rule.
- **Recognising the old state**: the worker log (`{namespace="kagent", pod=~"kagent-default-.*"}`) shows `traces export: context deadline exceeded` exactly 3.000 s after a task's `TASK_STATE_COMPLETED`, and `Post "…:4317/v1/logs": EOF`; the controller's `rpc completed … SendStreamingMessage … duration_ms` minus the task's `status_timestamp` in `agent_instance_task` is 3.3–3.6 s. After the upgrade neither line appears during a turn and the gap is under 0.5 s; the actors' spans (`a2a-server`, the invocation, the model and tool calls) appear in Tempo under the controller's `SendStreamingMessage` trace.

## \<current\> → \<next\> (the three upstream lines re-pin together: Substrate `v0.0.30-gs.1` on upstream v0.0.29, kagent `v0.11.0-gs.14` on upstream main 800015de, agentgateway `v1.5.1-gs.4` on upstream main c1d24607)

`components.substrate` / `components.substrate-crds` move to `>=0.0.30-gs.1 <0.0.31-0`, `components.kagent` / `components.kagent-crds` to `>=0.11.0-gs.14 <0.11.1-0`, the connectivity chart's `agentgateway.proxy.image.tag` to `v1.5.1-gs.4`. The three are one move: kagent past kagent-dev/kagent#2802 addresses an actor by the `ate-target-actor` header, which only a Substrate router from upstream v0.0.28 on knows, and the v0.0.29 Substrate chart's egress gateway speaks the frontend-policy shape (`substrateEgressActorResolution`, agentgateway#3318) and the substrate ingress header (agentgateway#3409) of an agentgateway past v1.5.0. A range that admits one line's new release without the others' breaks every turn: a BOM pins all three together (`examples/customer-bom.yaml`).

### Operator action

- **None to install.** Flux resolves the new ranges on the next reconcile; the Substrate control plane rolls (`ate-api-server`, `ate-controller`, the `atenet` router, egress gateway and dns, the `atelet` DaemonSet), the `WorkerPool` rolls its pods to the `0.0.30-gs.1` worker image (the kagent chart's stamp), the kagent controller and UI move to `0.11.0-gs.14`, the agentgateway data plane to `v1.5.1-gs.4`. Every golden snapshot is retaken on the new worker image (a Harness-wide recompile: each admitted `AgentTemplate` boots once; the templates report `Ready=False ActorTemplatePending` for those seconds); an actor mid-turn on a rolled worker loses that turn.
- **A BOM** moves `kagent` and `kagent-crds` to `0.11.0-gs.14` and `substrate` and `substrate-crds` to `0.0.30-gs.1` in the same change (`examples/customer-bom.yaml`); the agentgateway data plane follows this chart, the controller the `giantswarm/agentgateway` packaging chart's release that pins `v1.5.1-gs.4`.
- **Recognising a half-moved installation** (one line's range moved, another's not): every turn ends in `actor "…" request timed out` or `request timed out` at the portal while the templates are `Ready=True`; `kubectl -n ate-system logs deploy/atenet-router` shows the router refusing or misrouting the connect (no `ate-target-actor` on a 0.0.27 router; on a 0.0.30 router, a kagent before gs.14 dials an authority the router no longer routes). The fix is the other range.

## \<current\> → \<next\> (Anthropic prompt caching on for the platform's ModelConfigs; the kagent line moves to `v0.11.0-gs.15`)

`components.kagent` / `components.kagent-crds` move to `>=0.11.0-gs.15 <0.11.1-0` — the release that carries kagent-dev/kagent#2788: `spec.anthropic.promptCaching` / `cacheTTL` on the ModelConfig CRD and the `cache_control` breakpoints in the Go ADK — and `kagent.providers.anthropic.config` sets `promptCaching: true`, `cacheTTL: "5m"`, which the kagent chart renders into the default ModelConfig and the connectivity chart's Anthropic `kagent.modelConfigs[]` entries inherit (giantswarm/giantswarm#37788).

### Operator action

- **None to install.** Flux resolves the new range on its next reconcile: the kagent controller rolls, the platform Harness moves to the release's Go ADK digest and **every admitted `AgentTemplate` recompiles** (a new golden snapshot each, about 20 s per template, the pool's workers busy meanwhile). The default ModelConfig and every Anthropic catalog entry then gain `promptCaching: true` / `cacheTTL: 5m`, which recompiles the templates that reference them once more. The order is the chart's: the CRDs and the controller move before the values reach the ModelConfigs (`components.kagent` `dependsOn` `kagent-crds`; the range floor), so an older CRD never prunes the fields, and the controller that compiles the cached configuration is the one that knows the knob — a template compiled by the previous controller sends no markers until something recompiles it.
- **The cost shape changes, in the bill's favour.** The first model call of a turn writes the cache (its input billed at 1.25×), every call after reads its prefix at 0.1× — a turn of more than one call is cheaper from the second call on, and a follow-up turn reads what the previous one wrote while the 5-minute window lasts (each hit refreshes it). A model whose prefix is below Anthropic's minimum cacheable length (1 024-4 096 tokens by model) is unaffected: the markers are ignored.
- **Opting out, per model or for all**: `promptCaching: false` on a `kagent.modelConfigs[]` entry; `kagent.providers.anthropic.config.promptCaching: false` for the default model and the inherited default. `cacheTTL: "1h"` for agents whose calls are more than five minutes apart (dearer writes, so only then).
- **A BOM** moves `kagent` and `kagent-crds` to `0.11.0-gs.15` (`examples/customer-bom.yaml`).
- **Recognising it worked**: with the LLM listener on, agentgateway's per-request log (`listener=llm`) shows `gen_ai.usage.cache_creation.input_tokens > 0` on a turn's first call and `gen_ai.usage.cache_read.input_tokens > 0` on the following ones; `kubectl -n kagent get modelconfig <name> -o jsonpath='{.spec.anthropic}'` shows both fields. An agent whose calls show neither after the roll was compiled by the previous controller: any change to its `AgentTemplate` or its ModelConfig recompiles it.

## \<current\> → \<next\> (`components.vm-manager` from gsoci and the giantswarm catalog; the guest image is a fetched artifact, no node paths)

vm-manager releases through the generated CircleCI pipeline from 0.20.x (giantswarm/vm-manager#49, #50, #51): the chart from `oci://gsoci.azurecr.io/charts/giantswarm` like model-manager's, the image from gsoci, the guest image as an OCI artifact. `components.vm-manager.repository` moves off ghcr.io and the range's floor to `0.20.2`, the first release whose three artifacts all exist. The chart takes no image directory from a claim or a node path any more (`vm-manager.images.*` is gone) and mounts no device hostPaths (`vm-manager.host.devices` is gone): the guest image is the OCI artifact `gsoci.azurecr.io/giantswarm/vm-manager-guest-image:<version>` every release publishes, fetched into the state volume by an init container at pod start (`vm-manager.guestImage`, the tag defaulting to the chart appVersion), and a privileged container has the node's devices from the runtime.

### Operator action

- **None** while the component is off (the fleet): the roster forwarded to the connectivity release is unchanged.
- **Component on** (a lab; an installation that turned it on with 4.11.x): the `vm-manager.images` and `vm-manager.host` keys are no longer in the chart's closed schema — an installation that set `images.hostPath`, `images.existingClaim` or `host.devices.*` removes them, or the release fails validation naming them. The OCIRepository re-resolves against gsoci and the pod rolls once; its init container fetches the guest image (about 1.4 GB) before the server starts, so the first start after the upgrade takes the pull. Turn on a state claim (`vm-manager.persistence.create: true` or `existingClaim`) with the component: it carries VM records and disks across restarts and keeps the fetched image and the golden PCR values `image golden` records into its `policy.json`; on an emptyDir every pod start fetches again and forgets the golden values. Golden values recorded into a checkout's `policy.json` before are recorded once more inside the pod after a learn-mode boot (`vm-manager.vm.learnGolden: true`): `kubectl -n <namespace> exec deploy/vm-manager -- vm-manager image golden <id>_<version> --from-vm <id> --token <id_token>`.
- The 0.19.x releases on ghcr.io stay where they are; nothing pins them after this release.

## \<current\> → \<next\> (muster-valkey gets a memory bound of its own: `maxmemory 640mb`, `volatile-lru`)

giantswarm/agent-platform#446: the valkey release ran Valkey without a `maxmemory`, so the kernel — not Valkey — bounded the store, and a store grown past the container limit crash-looped (gazelle 2026-09-14: 19 OOM kills in 90 minutes, the muster connector down meanwhile; the 1Gi limit below is the other half). `valkey.valkey.valkeyConfig` now sets `maxmemory 640mb` and `maxmemory-policy volatile-lru`.

### Operator action

- **None.** The valkey release re-renders the Deployment (the config checksum changes the pod template) and `muster-valkey` rolls once under its `Recreate` strategy: a few seconds without the store, during which muster's token refreshes wait; the RDB on the PVC carries every record across.
- **Watch after the roll**: `redis_memory_used_bytes / redis_memory_max_bytes` for the `muster-valkey` pod. Above 90 % Valkey evicts the least recently used TTL-carrying keys (a person's refresh token → one re-sign-in; a session's capability cache → one re-list on the next connect) instead of dying. A store that sits near the bound on a fresh muster is worth a look at what fills it (`valkey-cli --scan | cut -d: -f1,2 | sort | uniq -c`) before the limit is raised; on 2026-09-14 the filler was muster's per-session capability cache (giantswarm/muster#1217).
- **Own fragment**: an installation that sets `valkey.valkey.valkeyConfig` itself replaces the chart's fragment whole (a string is not merged) — carry `maxmemory` and the policy in it, and keep `maxmemory` at or under two thirds of `resources.limits.memory`. Never add `appendonly yes` to it (the persistence note in values.yaml: it wipes the live store on the enabling deploy).
## \<current\> → \<next\> (klaus-gateway's egress reaches its stores: the platform's Valkey and the Kubernetes API)

giantswarm/agent-platform#443: the connectivity chart renders a third network policy for the klaus-gateway pod, `-klausgateway-store-egress`, exactly while one of the gateway's stores or its controller reaches beyond the pod, one rule per store: the platform's Valkey pods on their Service port with `klausGateway.routing.store: valkey` (the valkey component on), the kube-apiserver (`networkPolicy.kubernetes.apiServerCIDR` in the kubernetes flavour) with `klausGateway.obo.store: secret` and OBO on, `klausGateway.routing.store: configmap` or `crd`, or `klausGateway.controller.enabled: true`; DNS as in the gateway's other two policies. Without it those two leave the pod in default-deny towards both stores: on 2026-09-14 the switch to the Secret link store crash-looped the gateway of a Cilium installation at start (`read secret …: context deadline exceeded`) until the values were reverted.

### Operator action

- **None** on the default shape (memory routing, the bolt link store, no controller): nothing new renders and the existing policies are unchanged.
- **Switching a store** — `klausGateway.obo.store: secret` (the move off the ReadWriteOnce volume, klaus-gateway's UPGRADE.md) or `klausGateway.routing.store: valkey` (this release's routing-store defaults, above) — is possible once the installation runs this release. The one values change reaches both releases — the connectivity release renders the policy, the klaus-gateway release rolls the pod — and the two reconcile independently: should the pod roll before the policy is applied, its first starts fail on the store (the Secret read, the Valkey connect) and the next restart succeeds once the policy is there (seconds to a minute). `kubectl -n agent-platform get cnp agent-platform-connectivity-klausgateway-store-egress -o yaml` shows the rules; `hubble observe --verdict DROPPED --pod agent-platform/<klaus-gateway pod>` shows no drop towards the store afterwards.
- **An out-of-band Valkey** (`klausGateway.routing.valkey.url` pointing outside the platform, `components.valkey.enabled: false`) gets no rule — nothing in the release namespace to select; the installation adds the egress to that Valkey itself (a policy next to the chart's, or `networkPolicy.additionalEgressCIDRs` if it listens on 443).
- The kubernetes flavour opens `networkPolicy.kubernetes.apiServerCIDR` (default `0.0.0.0/0`) for the pod on the API-reaching stores, as the other API-reaching policies of that flavour do; narrow it to the API server's address on such a cluster.

## \<current\> → \<next\> (the Postgres `Cluster` knobs, the Backstage app policy)

Two gaps found on a vanilla cluster with Cilium `policyEnforcementMode: always`, mixed architectures and a private image mirror (giantswarm/agent-platform#311). The platform Postgres `Cluster` takes `postgres.imagePullSecrets` and `postgres.affinity`, and the chart renders a network policy for the Backstage app pods in both flavours.

### Operator action

- **None on the fleet.** `components.backstage` is off there, so no Backstage policy renders; with `postgres.imagePullSecrets` and `postgres.affinity` unset the `Cluster` renders no new field and the whole render is byte-identical in either flavour.
- **Set `postgres.imagePullSecrets` when the CNPG images come through a private mirror.** The bootstrap init container runs the operator image, so the secret is needed even when `postgres.image.name` is left at the operator's default.
- **Set `postgres.affinity.nodeSelector` when the nodes have mixed architectures.** Use CNPG's `AffinityConfiguration` keys, not a core Kubernetes `Affinity`: any other key now fails the render, naming the key. The guard lives in the connectivity chart, and both schemas take the block as free-form, so on a GitOps installation a typo passes the meta chart's own install and surfaces as a failing `agent-platform-connectivity` `HelmRelease` — read the key's name from that release's message, not from the meta chart's.
- **Drop the hand-written portal policies when Backstage runs on a default-deny cluster.** Remove them after this release lands and confirm the portal still serves: the pod passes its probes, sign-in completes, the Agent Platform pages load, and the agent create flow reaches its deploy step.
- **A route pinned with `backstage.parentRefs` moves the policy's Gateway with it.** The policy's ingress admits the proxy pods of the namespaces the portal's route names as its parents (`backstage.parentRefs`, else `global.gatewayApi.parentRefs`), or the agentgateway data plane while `gatewayApi.gateway.create` makes this chart the edge and the route names no parent of its own. `backstage.parentRefs` wins over the chart-owned edge for the policy exactly as it does for the route. The egress leg to the edge follows the routes the portal *calls* instead (`ingress.parentRefs` for muster, `kagent.controllerRoute.parentRef` and `modelManager.route.parentRef`), so pinning the portal's own route does not move it. A Gateway whose proxy pods are not Envoy Gateway's (`app.kubernetes.io/name: envoy`) still needs a policy of its own.
- A private identity provider inside one of `networkPolicy.kubernetes.worldExcludedCIDRs` needs its address in `networkPolicy.additionalEgressCIDRs`; the kubernetes-flavour egress subtracts those blocks from its world rule.

## \<current\> → \<next\> (`components.vm-manager`: the platform's VM provisioner as a pod of a KVM node)

A new component, off by default: [vm-manager](https://github.com/giantswarm/vm-manager) — KVM virtual machines with an instance metadata service, a vTPM with measured boot, an immutable image and attestation, as REST and MCP (`x_vm-manager_<tool>` through its own `MCPServer` CR in the `agent-platform` tool group, next to agent-manager and model-manager). The chart comes from `oci://ghcr.io/giantswarm/vm-manager/helm` (the repository publishes from GitHub Actions to ghcr.io, like the kagent and Substrate lines), `>=0.19.0 <1.0.0`; the values block `vm-manager:` is forwarded to the release and `vmManager:` (a PodDisruptionBudget, network policy inputs) is read by the connectivity chart, which renders the pod's ingress (muster, the probes), egress (DNS, the identity provider, the guests' destinations — the VMs' traffic is userspace NAT out of the pod) and muster's egress to it. The `agent-platform` toolset preset's description names it.

### Operator action

- **None** unless the installation turns the component on. Everything renders inert while `components.vm-manager.enabled` is false; the roster forwarded to the connectivity release carries the new key (`components.vm-manager.enabled: false`), which a connectivity chart of this release accepts.
- **To turn it on**: a node with `/dev/kvm` and `/dev/vhost-vsock` (`vm-manager.nodeSelector` pins the pod there), the pod runs **privileged** (a hostPath device in an unprivileged container is denied by the device cgroup — a cluster whose admission forbids privileged pods in the platform namespace needs an exception for this Deployment), and an image directory: a claim filled with the output of `make -C images` in a vm-manager checkout (`vm-manager.images.existingClaim`) — without one `list_images` is empty and `create_vm` has nothing to boot. `vm-manager.persistence.create: true` (or `existingClaim`) keeps VM records and disks across pod restarts; the VMs themselves end with the pod (no service manager in it).
- **Network policies on**: the pod's egress admits `vmManager.networkPolicy.guestEgress.cidrs` (default `0.0.0.0/0`) on every port — the guests reach whatever the pod reaches; `except` carves out the node and pod networks where the guests must not reach them.

## \<current\> → \<next\> (the s3proxy façade declares its ephemeral storage and bounds its emptyDirs)

The `substrate-s3proxy` container (`kagent.harness.snapshotStore.s3proxy`, on with provider `capz` or `s3proxy.enabled`) carries `resources.requests.ephemeral-storage` (256Mi) and `resources.limits.ephemeral-storage` (1Gi), and its two emptyDirs (`/tmp`, `/data`) a `sizeLimit` equal to the limit (giantswarm/agent-platform#438). Kyverno's `require-emptydir-requests-and-limits` stops reporting the Deployment on every rollout, and a cluster that enforces the policy admits the façade.

### Operator action

- None: the connectivity release re-renders the Deployment and the façade's two pods roll once. The rolling update surges a new pod before it takes an old one down (two replicas, the default strategy) and a draining pod answers `/healthz` 503 for its 5 s preStop, so the Service keeps one ready replica throughout.
- An installation's own `s3proxy.resources` entries merge over the defaults, so both `ephemeral-storage` fields stay unless set to `null` — which the render refuses, naming the key (`kagent.harness.snapshotStore.s3proxy.resources.<requests|limits>.ephemeral-storage is required`). A bigger `limits.ephemeral-storage` moves both emptyDirs' `sizeLimit` with it.

## \<current\> → \<next\> (`muster-valkey` gets the memory a grown token store needs)

`valkey.valkey.resources` moves from `requests.memory: 64Mi` / `limits.memory: 256Mi` to **`256Mi` / `1Gi`**. The store holds every OAuth token, session and cached capability of every person and agent (encrypted at rest), and Valkey loads the whole RDB into memory on every start. On gazelle the RDB had grown to 247 MB (5237 keys) after three weeks; when 4.12.0 rolled the pod once (the new `karpenter.sh/do-not-disrupt` annotation), every start was OOM-killed at the 256Mi limit — `CrashLoopBackOff`, `Last State: OOMKilled (137)`, `RDB memory usage when created 246.66 Mb` in the container log — and muster's token endpoint was down until the limit was raised by hand (13:22–13:27 CEST, 2026-09-14). graveler and glean, with smaller stores, rolled cleanly.

### Operator action

- **None to take the new size**; the `muster-valkey` pod rolls once (a Recreate: the token store is gone for the seconds of the restart, every token refresh in flight blocks for them). An installation that raised the limit by hand (gazelle) is overwritten with the same values.
- **Check the store's size on your installation** before any planned restart of `muster-valkey`: `kubectl -n agent-platform logs deploy/muster-valkey -c muster-valkey | grep 'RDB memory usage'` — if it approaches the limit, raise `valkey.valkey.resources.limits.memory` (and the request) in the installation's values first. A `muster-valkey` pod in `CrashLoopBackOff` with `OOMKilled` after a roll is this; the recovery is `kubectl -n agent-platform set resources deploy/muster-valkey -c muster-valkey --limits=memory=1Gi` until the values catch up.
- The store's growth itself (about 47 KB per key on gazelle) is a muster / mcp-oauth question, not the chart's; the size here buys headroom, not a fix.

## \<current\> → \<next\> (the stateful singletons can be pinned to on-demand capacity; muster-valkey takes the #431 guards)

giantswarm/agent-platform#439: on gazelle, whose fifteen workers are Karpenter spot capacity, one spot-interruption wave (2026-09-14, three nodes in ten minutes) force-evicted `muster-valkey` — muster's OAuth token store, one replica on an RWO volume, with none of #431's guards — for two minutes, during which every token refresh blocked inside muster (a Slack turn waited 27 s before the bot reacted, another was aborted on the client's 30 s timeout); and killed `klaus-gateway` mid-turn on the same node, whose replacement then waited four minutes on a `Multi-Attach` error for its volume. The guards from #431 (`karpenter.sh/do-not-disrupt`, `PodDisruptionBudget minAvailable: 1`) address Karpenter's **voluntary** disruption — consolidation, drift, expiry. A spot reclaim is involuntary: Karpenter's `CordonAndDrain` on the interruption notice cannot evict a PDB-blocked pod, and the instance terminates two minutes after the notice regardless — for these pods the guards turn a graceful two-minute move into a hard kill with the chart's termination grace. Two changes:

- **`scheduling.singletons`** — a new meta-chart block, **empty by default** (no installation changes behaviour until it is set): `nodeSelector` is merged into, and `tolerations` appended to, the scheduling knobs of the four single-replica stateful pods — muster (`muster.nodeSelector`), muster-valkey (`valkey.valkey.nodeSelector`), the kagent controller (`kagent.controller.nodeSelector`) and klaus-gateway (`klausGateway.nodeSelector`) — before their releases render; a key a component sets itself wins. The block is the meta chart's alone and is held back from the connectivity release (`components.agent-platform-connectivity.omitKeys`).
- **muster-valkey takes the #431 guards**, on by default like the others: `karpenter.sh/do-not-disrupt: "true"` through the valkey subchart's `valkey.valkey.podAnnotations`, and a `PodDisruptionBudget muster-valkey` (`valkey.podDisruptionBudget`: `minAvailable: 1`, `unhealthyPodEvictionPolicy: AlwaysAllow`) rendered by the connectivity chart in the release namespace — neither the wrapper nor the upstream subchart has a budget knob. They still help against consolidation; they do not cover a spot reclaim either.

### Operator action

- **None to take the valkey guards.** The `muster-valkey` pod rolls **once** (a pod-template change; `Recreate`, so the token store is gone for the restart — every token refresh in flight blocks for those seconds, as on any rollout of it); the budget is a new object. Opt out per knob: `valkey.valkey.podAnnotations.karpenter.sh/do-not-disrupt: "false"`, `valkey.podDisruptionBudget.enabled: false`.
- **Decide the placement on installations whose workers are Karpenter spot capacity** — and only there:

  ```yaml
  scheduling:
    singletons:
      nodeSelector:
        karpenter.sh/capacity-type: on-demand
  ```

  Karpenter launches one small on-demand node for the four pods from a NodePool that admits `on-demand` in the volumes' zone (the fleet's NodePools admit `spot,on-demand` and carry no taint, so no toleration is needed; `scheduling.singletons.tolerations` is for a dedicated, tainted pool) and, with the guards, leaves it alone. **Cost: one `xlarge`-class on-demand instance per such installation** (the four pods request about one vCPU and a gigabyte together; Karpenter picks the smallest instance the NodePool admits that fits them and the daemonsets). Enabling **rolls each of the four pods once**; muster-valkey and klaus-gateway (`Recreate`) are down until the node is up — about two minutes on AWS — so pick a quiet moment; their RWO volumes move with them as long as the new node is in their zone (Karpenter honours the volumes' topology). Once the node exists the four land on it together: the do-not-disrupt annotation and the budgets keep consolidation away from it, and an on-demand instance is not reclaimed.
- **Do not set it on a cluster without Karpenter** (CAPZ, on-prem): no node carries `karpenter.sh/capacity-type`, and the four pods would stay `Pending`. An installation whose workers are already on-demand gains nothing from it and loses nothing either (the pods are pinned to the capacity they run on).
- **klaus-gateway needs chart 1.3.3 or later** (giantswarm/klaus-gateway#253): the earlier 1.x charts' generated schema declared `nodeSelector` and `affinity` with `additionalProperties: false`, so with the knob set the klaus-gateway release failed validation (`at '/nodeSelector': additional properties 'karpenter.sh/capacity-type' not allowed`). The meta chart's `components.klaus-gateway.versionRange: "1.x"` resolves 1.3.3; an installation that pins an older chart lifts the pin before setting the knob. The muster, valkey and kagent charts took the keys all along.
- **Know what remains:** a spot reclaim still restarts everything else on the node (agent workers restore from checkpoints, the edge proxy has two replicas); an on-demand node can still fail. The component-side answers — klaus-gateway surviving a restart mid-turn and moving its link store off the RWO volume, mcp-oauth's token endpoint failing fast while Valkey is down — are tracked in those repos and complement the placement rather than replace it.
- `make verify-disruption` asserts the merge (the four releases, a component's own keys first), the default (nothing forwarded), the hold-back from the connectivity release and the valkey guards.

## \<current\> → \<next\> (the Substrate line re-pins to `v0.0.27-gs.9`, the kagent line to `v0.11.0-gs.12`: a superseded template's crashed golden actor is collected and frees its worker)

`components.kagent` / `components.kagent-crds` move to `>=0.11.0-gs.12 <0.11.1-0` and `components.substrate` / `components.substrate-crds` to `>=0.0.27-gs.9 <0.0.28-0`. `v0.11.0-gs.12` stamps the Substrate worker image `0.0.27-gs.9` into the kagent chart's `substrateWorkerPool.workerImage`; `v0.0.27-gs.9` = `gs.8` + giantswarm/substrate#30 (the gVisor worker's terminate collects a workload whose runsc containers are already gone). Before it, an `AgentTemplate` changed while its previous revision's golden boot was crash-looping (a skill that fails to load, an image the registry refuses after the first pull) left the superseded revision uncollectable: the kagent controller logged `failed to collect runtime revision … delete unreferenced ActorTemplate kagent/<agent>-kagent-<rev>: … while running `runsc state`: exit status 128` every minute per template, the golden actor stayed `ACTOR_STATE_DELETING` with its worker assignment intact, and **one worker of the pool was pinned per such template** (gazelle 2026-09-13: two of four workers; giantswarm/giantswarm#37773). The new revision itself was Ready and unaffected.

### Operator action

- **None to install.** The Substrate control plane moves within its range on its own; the `WorkerPool` rolls its pods once when the kagent release lands (`kagent.substrateWorkerPool.workerImage` follows the chart's stamp) — a worker roll suspends nothing that is not already suspended, but an actor mid-turn on a rolled worker loses that turn.
- **A pinned worker is freed by the roll itself**: Substrate's delete workflow treats an actor whose worker pod is gone as terminated, so the stuck templates of an installation on 4.10.x are collected within a minute of the roll without any hand-work. A BOM pins `kagent`/`kagent-crds` to `0.11.0-gs.12` and `substrate`/`substrate-crds` to `0.0.27-gs.9` or later (`examples/customer-bom.yaml`).
- **Recognising the condition on an installation that has not rolled yet** (or on any Substrate release, for a golden actor stuck for another reason): the controller log above, and through ate-api-server with `kubectl-ate` (`go install ./cmd/kubectl-ate` from giantswarm/substrate; it port-forwards to `ate-api-server` in `ate-system` and authenticates with a ServiceAccount token; `--context <installation>`):

  ```sh
  kubectl ate get actors -a ate-golden      # STATE ACTOR_STATE_DELETING (or CRASHED) with an ATEOM POD set = a golden pinning a worker
  kubectl ate get workers -n kagent         # ASSIGNED(1/1) on the pool's workers that host them
  ```

  A healthy superseded golden is `ACTOR_STATE_SUSPENDED` with no worker; the kagent controller collects it on its next sweep.
- **Removing a stuck template by hand** (`v0.0.27-gs.8` and earlier): the delete cannot succeed while the worker pod that hosted the crashed golden is alive — the same `runsc state` failure answers `kubectl ate delete actor <name> -a ate-golden`. Delete that worker pod (`kubectl -n kagent delete pod <ATEOM POD>`; the `WorkerPool` replaces it): the next controller sweep, within a minute, deletes the golden actor (worker gone = terminated), the `ActorTemplate` and the runtime revision, the log line stops and the replacement worker registers `FREE`. Nothing is edited in Substrate's store. With `0.0.27-gs.9` workers the sweep succeeds on the live worker and this recipe is not needed.

## \<current\> → \<next\> (the s3proxy façade on CAPZ authenticates with Workload Identity)

The `capz` branch of the façade (`kagent.harness.snapshotStore.crossplane.provider: capz`) sets `JCLOUDS_CREDENTIAL` to the empty string explicitly (giantswarm/agent-platform#436). Before, the variable was left unset and the image's own default (`remote-credential`, a Dockerfile `ENV` of `gaul/s3proxy`) filled it: s3proxy then signed as the account with that literal as the shared key instead of deferring to `DefaultAzureCredential`, and every snapshot request failed on the base64 decode — on glean every golden boot crashed before its snapshot was taken. The account-key branch (`s3proxy.azure.accountKeySecretRef`) is unchanged.

### Operator action

- None: the connectivity release re-renders the `substrate-s3proxy` Deployment on the upgrade and the façade authenticates with the identity the chart federated. An installation that bridged the defect by patching the Deployment by hand (`JCLOUDS_CREDENTIAL=""`) is overwritten with the same value.
- An installation on 4.10.0–4.10.3 with provider `capz` whose `AgentTemplate`s read `ActorTemplateRetrying: golden boot N of 6 failed (GoldenActorCrashed …)` while the façade logs `'base64Key' was not a valid Base64 scheme`: this is the cause; once the release is on the cluster the next boot succeeds (a template that exhausted its six boots — `ActorTemplateFailed … golden boots crashed` — is re-tried by a change to the template, an annotation suffices).

## \<current\> → \<next\> (the chart provisions Agent Substrate's snapshot store on CAPZ: Crossplane storage account + Workload Identity behind an s3proxy façade)

`kagent.harness.snapshotStore.crossplane.provider: capz` renders the Azure half of the store the CAPA one got in the previous entry: the connectivity chart renders the storage `Account` (TLS-only, no public blobs, soft delete; never deleted by Crossplane, kept by Helm), the blob `Container` with a lifecycle `ManagementPolicy` (`capz.lifecycleDays`, 30), a `UserAssignedIdentity` federated for the s3proxy ServiceAccount with Storage Blob Data Contributor on the container (provider-kubernetes bridges the generated ids), and the **s3proxy façade** — Substrate speaks S3 only, so a stateless `substrate-s3proxy` Deployment in the release namespace translates to Azure Blob as that identity. The meta chart derives `kagent.harness.snapshotLocation` = `s3://<capz.containerName>/<prefix>` and hands the substrate release the façade's S3 environment on `atelet.extraEnv` and `ateApiServer.extraEnv` (README "Agent Substrate: the snapshot store").

### Operator action

- None by default: the block is off; `provider: aws` and an installation that names its store by hand render exactly as before.
- To provision the store on CAPZ: set `kagent.harness.snapshotStore.crossplane` (`enabled: true`, `provider: capz`, `providerConfigRef`, `region`, `capz.storageAccountName` — 3 to 24 lowercase letters and digits, globally unique — `capz.containerName`, `capz.resourceGroup`, `capz.subscriptionId`, `capz.workloadIdentity.oidcIssuerUrl` — the cluster's service-account issuer — and `capz.workloadIdentity.providerKubernetes.providerConfigRef`; `providerKubernetes.serviceAccount.name` when the chart is to grant the provider the RoleAssignment rights) and **drop** `kagent.harness.snapshotLocation`. **Hard prerequisites on the cluster**: the upbound Azure provider, provider-kubernetes, and the azure-workload-identity **mutating webhook** — the façade's pods carry `azure.workload.identity/use: "true"` and rely on the webhook to inject `AZURE_FEDERATED_TOKEN_FILE`, `AZURE_AUTHORITY_HOST` and the projected token that `DefaultAzureCredential` exchanges (the Loki chart's shape, fleet-wide); without the webhook the façade cannot authenticate and every snapshot request fails. The storage account is **network-reachable**: no network rules and no private endpoint are rendered, so its endpoint answers the internet and the protection is Entra ID / RBAC (the identity's container-scoped role) — "no public blob access" only closes anonymous reads. Turn `substrate.rustfs.enabled` off and leave the S3 variables out of `substrate.*.extraEnv` — a derived name in there fails the render.
- The façade's image is the gsoci mirror `gsoci.azurecr.io/giantswarm/s3proxy:4.1.1` (`kagent.harness.snapshotStore.s3proxy.image`, pinned in `examples/customer-bom.yaml`; giantswarm/retagger mirrors gaul/s3proxy for amd64 and arm64).
- An Azure Blob account provisioned by hand takes the façade alone: `kagent.harness.snapshotStore.s3proxy.enabled: true` with `s3proxy.azure.{endpoint,account,container}` and an account key in `s3proxy.azure.accountKeySecretRef` (a Secret in the release namespace).
## \<current\> → \<next\> (the platform Harness's selector survives the patch of a pre-existing kagent release; the kagent line re-pins to `v0.11.0-gs.9`)

The platform Harness `kagent` admits templates by `agent-platform.giantswarm.io/harness: kagent` alone. Through 4.9.3 the meta chart removed the kagent chart's own default selector key `kagent.dev/harness` with a null in the kagent `HelmRelease`'s values; a null deletes the key on coalesce, but an installation upgraded from 3.x has that `HelmRelease` already and the upgrade patches it, and a JSON merge patch removes a null key instead of storing it — the chart default came back and the Harness required both labels, so no `AgentTemplate` rendered by the Generic agent chart 1.x was admitted (giantswarm/agent-platform#418). The meta chart now forwards `kagent.dev/harness: ""`, and the line's Harness template (`0.11.0-gs.9`+) drops a selector label whose value is empty. `components.kagent`/`kagent-crds` move to `>=0.11.0-gs.9 <0.11.1-0`.

### Operator action

- Nothing for the upgrade itself: the kagent release's values change, helm-controller upgrades the release and the Harness's selector becomes the platform label alone within one reconcile — on a fresh 4.x installation and on one upgraded from 3.x alike. `kubectl -n kagent get harness kagent -o jsonpath='{.spec.allowedAgentTemplates}'` shows one `matchLabels` key.
- An agent release that carried the interim workaround — `labels: {kagent.dev/harness: kagent}` in the Generic agent chart's values, stamping the second label on the template — can drop it; it is harmless while it stays.
- A BOM pins `kagent`/`kagent-crds` to `0.11.0-gs.9` or later (`examples/customer-bom.yaml`).

## \<current\> → \<next\> (kagent's built-in tool server lives in the kagent namespace; the egress rules to it follow the kagent chart)

`kagent.kagent-tools.namespaceOverride` defaults to `kagent` (giantswarm/agent-platform#421): the kagent chart renders the kagent-tools subchart into that key, else the kagent release's namespace (`agent-platform` on the fleet), and composes the `kagent-tool-server` RemoteMCPServer URL from it; the connectivity chart's egress rules to the server (the controller's discovery, the actors' calls through Substrate's egress gateway) now derive their namespace the same way instead of assuming the kagent namespace.

### Operator action

- None with the tool server off (the default; every installation but graveler).
- With `kagent.kagent-tools.enabled: true`: the tools Deployment, both Services, the ServiceAccount and the ClusterRoleBinding subject move from the release namespace to `kagent` on the kagent release's next reconcile (Helm delete + create; the RemoteMCPServer's URL follows and the connectivity rules match it). No agent of the platform binds this server, so nothing else rolls. An installation that wants the server elsewhere sets `kagent.kagent-tools.namespaceOverride` to that namespace — never `kagent.namespaceOverride`, which moves the controller only.

## \<current\> → \<next\> (the chart provisions Agent Substrate's snapshot store on CAPA: Crossplane S3 bucket + IRSA role, the location derived)

`kagent.harness.snapshotStore.crossplane` renders the Substrate snapshot store the way `postgres.backup.crossplane` renders the kagent-pg backup bucket: the connectivity chart renders the S3 `Bucket` (lifecycle expiration `aws.lifecycleDays`, 30 days by default — an expired snapshot costs one cold start from the golden image, nothing else; public-access block; TLS-only policy; never deleted by Crossplane, kept by Helm) and the IAM `Role` trusted by Substrate's `atelet` and `ate-api-server` ServiceAccounts in `ate-system` through the installation's IRSA OIDC provider, with a list/get/put/delete policy on the bucket. The meta chart derives `kagent.harness.snapshotLocation` = `s3://<aws.bucketName>/<prefix>` for the kagent release and forwards the role's ARN as `eks.amazonaws.com/role-arn` on the substrate release's `atelet.serviceAccount.annotations` and `ateApiServer.serviceAccount.annotations` (README "Agent Substrate: the snapshot store"). `components.substrate` / `components.substrate-crds` move to `>=0.0.27-gs.8 <0.0.28-0`, the Substrate release that carries the two annotation keys and `ateApiServer.extraEnv`.

### Operator action

- None by default: the block is off; an installation that names `kagent.harness.snapshotLocation` by hand renders exactly as before (the new default keys reach the connectivity release, whose `kagent` block is open).
- To let the chart provision the store on CAPA: set `kagent.harness.snapshotStore.crossplane` (`enabled: true`, `providerConfigRef`, `region`, `aws.bucketName`, `aws.accountId` — quoted, a string — `aws.oidcProvider`; `prefix` `kagent` by default) and **drop** `kagent.harness.snapshotLocation` — an explicit value that differs from `s3://<bucketName>/<prefix>` fails the render naming both keys. The AWS account's Crossplane policy must admit the bucket name. A bucket that already exists is adopted (`observeOnly: true` to adopt without changes).
- Do not set `eks.amazonaws.com/role-arn` on `substrate.atelet.serviceAccount.annotations` / `substrate.ateApiServer.serviceAccount.annotations` yourself while the block is on — the derived one wins and a differing one fails the render; other annotations of yours stay.
- A BOM pins `substrate`/`substrate-crds` to `0.0.27-gs.8` or later (`examples/customer-bom.yaml`).

## \<current\> → \<next\> (the muster release detects and corrects drift: a CiliumNetworkPolicy edited away from its manifest comes back on the next reconcile)

The muster HelmRelease carries `spec.driftDetection.mode: enabled` (`components.muster.driftDetection`), the second release to carry it after kagent. On every reconcile of the release — `gitops.interval`, 10 minutes by default — helm-controller compares the manifest in the Helm storage with the cluster and re-applies what differs or is missing, as a server-side apply, without a Helm revision. The reason is the muster chart's own `CiliumNetworkPolicy` `muster`, whose egress selectors name the release namespace: on a management cluster that carried the platform through the `agentic-platform` → `agent-platform` rename the live object kept the old namespace while the release manifest named the new one. Helm's three-way merge patches only what changed **between two release manifests**, so a drifted live object stays drifted across every upgrade — muster's egress to Valkey stayed denied (`Policy denied DROPPED` in Hubble), its OAuth server never started, and `/.well-known/oauth-protected-resource` answered 503 for hours after a routine pod restart (giantswarm/agent-platform#287). Now the policy is back on its manifest within one interval.

### Operator action

- None. A cluster whose live muster objects drifted is corrected on the first reconcile after the upgrade; check it once with `kubectl -n <gitops.targetNamespace, the release namespace by default> get ciliumnetworkpolicy muster -o yaml` if the cluster came through the rename.
- A hand edit to an object of the muster release (`kubectl edit` on the Deployment, the Service, the policy, …) is reverted on the next reconcile; make the change in the values. An object of the chart opts out with the annotation `helm.toolkit.fluxcd.io/driftDetection: disabled`.
- **`muster.autoscaling.enabled: true`**: add an ignore rule before you turn the HPA on, or the release and the HPA overwrite each other's `spec.replicas` on every interval — the muster chart renders `spec.replicas` whether or not the HPA is on. Set `components.muster.driftDetection.ignore` to `[{paths: ["/spec/replicas"], target: {kind: Deployment, name: muster}}]`. The fleet leaves the HPA off, so nothing needs the rule today.
- `components.<name>.driftDetection` is available for every component and set for kagent and muster only; turning it on for another release is a decision per release (its objects must tolerate the re-apply).

## \<current\> → \<next\> (the kagent release detects and corrects drift: a deleted platform Harness comes back on the next reconcile)

The kagent HelmRelease carries `spec.driftDetection.mode: enabled` (`components.kagent.driftDetection`; the key is a passthrough every component entry takes, set for kagent only). On every reconcile of the release — `gitops.interval`, 10 minutes by default — helm-controller compares the manifest in the Helm storage with the cluster and re-applies what differs or is missing, as a server-side apply, without a Helm revision. The reason is the platform `Harness` `kagent`, the runtime of every agent: a consumer whose exactly pinned connectivity chart skipped 4.7.19's `keep` lost it on the 4.8.0 upgrade, and a kagent release without drift detection never recreated it — a plain reconcile of an unchanged release reports "in-sync" (600 s observed, every template unadmitted; giantswarm/agent-platform#409). Now it is back within one interval and the templates it admits are Ready again ~25 s later; the ATS smoke deletes it on every PR and sees it back.

### Operator action

- None. The forced reconcile the 4.8.0 note below names is not needed from this release on.
- A hand edit to an object of the kagent release (`kubectl edit` on the controller Deployment, the WorkerPool, the Harness, …) is reverted on the next reconcile; make the change in the values. An object of the chart opts out with the annotation `helm.toolkit.fluxcd.io/driftDetection: disabled`; a field another controller owns is ignored through `components.kagent.driftDetection.ignore` (JSON Pointer paths, an optional target selector). Neither is needed for the kagent chart today: nothing of the platform edits its objects in place.
- `components.<name>.driftDetection` is available for every component; turning it on for another release is a decision per release (its objects must tolerate the re-apply).

## 4.7.x → 4.8.0 (the kagent chart names its own images; the platform Harness is the kagent release's)

The kagent line stamps its image references into the chart at publish (`0.11.0-gs.6`+: `tag`, `controller.agentImage.digest`, `substrateWorkerPool.workerImage`, a ConfigMap `kagent-images` of the runtime digests for atelet's image cache). The meta chart stops naming a build: `components.kagent`/`kagent-crds` move to `>=0.11.0-gs.6 <0.11.1-0`, `components.substrate`/`substrate-crds` to `>=0.0.27-gs.7 <0.0.28-0` (the Substrate version the gs.6 chart's worker image names). `kagent.tag` is **removed**; `kagent.substrateWorkerPool.workerImage` and `kagent.harness.image` default to empty and reach the kagent release only when set. The platform `Harness` `kagent` is rendered by the kagent chart (`kagent.harness.create: true`, forwarded with the GS policy: snapshot location, `KAGENT_PROPAGATE_TOKEN`, the admission label), no longer by the connectivity chart. The `substrate` release reads `atelet.imageCache.pinnedImages` from the kagent release's ConfigMap `kagent-images` (`valuesFrom`, optional) — this supersedes 4.7.x's derivation of the pinned set from `kagent.harness.image`; `substrate.atelet.imageCache.pinnedImages` is forwarded only when set and then **replaces** the ConfigMap's list (Flux lets `spec.values` win).

### Operator action

- **In order, via 4.7.19** (the default path): nothing. 4.7.19 put `helm.sh/resource-policy: keep` on the connectivity chart's Harness; on the 4.8.0 upgrade the connectivity release drops the template and Helm leaves the object, the kagent release (which `dependsOn` connectivity) renders the same object and helm-controller adopts it — its take-ownership default, which the meta chart never disables — so the Harness changes owner in place and no agent under it loses its runtime. The kagent release's Harness carries `keep` itself from then on.
- **Skipping 4.7.19** (from 4.7.18 or earlier straight to 4.8.0): the connectivity upgrade deletes the Harness (no `keep` in the previous manifest). On 4.8.0 itself the kagent release does **not** recreate it on its own: its chart and values are unchanged, so a plain reconcile reports the release in-sync and runs no upgrade (giantswarm/agent-platform#409), and every template stays unadmitted until a forced reconcile — `kubectl -n <gitops.namespace, the release namespace by default> annotate helmrelease kagent reconcile.fluxcd.io/requestedAt=$(date -u +%Y-%m-%dT%H:%M:%SZ) reconcile.fluxcd.io/forceAt=$(date -u +%Y-%m-%dT%H:%M:%SZ) --overwrite` (the Harness is back in a second, the templates Ready ~25 s later; snapshots stay in the store) — or the next kagent values or chart change. From the release above on, the kagent release detects and corrects drift and recreates it within one `gitops.interval`. Upgrade through 4.7.19 to avoid the gap altogether.
- Drop `kagent.tag` from your values (the schema still accepts the key under `kagent`, but a set tag overrides the chart's stamp for every release the range admits). Drop `kagent.harness.image` unless you run a locally built runtime image, and `kagent.substrateWorkerPool.workerImage` unless you deliberately run a different worker; both travel verbatim when set.
- A BOM pins `kagent`/`kagent-crds` to `0.11.0-gs.6` or later and `substrate`/`substrate-crds` to `0.0.27-gs.7` (`examples/customer-bom.yaml`); nothing else names a build any more.
- `substrate.atelet.imageCache.pinnedImages`: leave it empty unless you pin extra images — a set list replaces the runtime images the ConfigMap pins (repeat them in your list if you need both).

## \<current\> → \<next\> (the Substrate line re-pins to `v0.0.27-gs.4`: the `ate.dev` CRDs are kept on uninstall; a golden boot whose image cannot be pulled fails with the reason)

`components.substrate-crds` and `components.substrate` move to `>=0.0.27-gs.4 <0.0.28-0` and `kagent.substrateWorkerPool.workerImage` to `ghcr.io/giantswarm/substrate/ateom-gvisor:0.0.27-gs.4` (`v0.0.27-gs.4` = `gs.3` + giantswarm/substrate#14: an actor whose image the registry refuses is crashed with the registry's answer and its template's golden boot fails as `ActorTemplateFailed` with the cause, instead of pending forever with a worker pinned) — `gs.3` is the line's third release of upstream 0.0.26, `v0.0.27-gs.2` plus one carried patch (giantswarm/substrate#12): the `substrate-crds` chart's three CRD templates (`workerpools`, `sandboxconfigs`, `csidriverconfigs.ate.dev`) carry `helm.sh/resource-policy: keep`, the convention the kagent line's `kagent-crds` already follows (giantswarm/kagent-upstream#10). Without it, uninstalling the platform on a cluster that runs its own Flux raced the CRD charts: helm-controller finalizes the platform `HelmRelease`s concurrently, `substrate-crds` could go before `substrate`, whose uninstall then failed for good on its `SandboxConfig` and left the meta `HelmRelease` stuck in deletion (giantswarm/agent-platform#385).

### Operator action

- **None to install.** The pins move together (`make verify-components` holds the two ranges, the BOM pin and the worker-image tag to one Substrate version); the release is inert behind the fleet's `<4.0.0` bound like every 4.x release before the cut-over.
- **Uninstall semantics change on Substrate.** Uninstalling the `substrate-crds` release now leaves the three `ate.dev` CRDs in place, as `kagent-crds` leaves the `kagent.dev` ones; their objects go with the releases that own them (the `substrate` release's `SandboxConfig gvisor-default`, the kagent release's `WorkerPool`), and a `WorkerPool` or `SandboxConfig` created by hand survives a Substrate uninstall until deleted explicitly. To remove the CRDs, `kubectl delete crd workerpools.ate.dev sandboxconfigs.ate.dev csidriverconfigs.ate.dev` — it deletes the objects behind them. A reinstall adopts the kept CRDs (the same release name and storage namespace, `ate-system`).
- **On a cluster that runs its own Flux the uninstall order is now the operator's only concern for the agents**: delete the agents' `HelmRelease`s first, while the kagent controller still runs, then the chart's `HelmRelease`; that Flux finalizes the component releases in any order and every one goes clean (README "Clusters that run Flux"). On an installation still on `v0.0.27-gs.2` or earlier, delete the component `HelmRelease`s in reverse dependency order by hand first (`kagent`, `substrate`, then the CRD charts).
- **The bundled engine's ordered teardown is unchanged**: `helm uninstall` still deletes the platform `HelmRelease`s in reverse dependency waves; it no longer depends on that order for Substrate.
## \<current\> → \<next\> (a reinstall after `helm uninstall` keeps Agent Substrate's trust chain)

The `substrate` release no longer deletes `podcertificate-controller-system` on uninstall — the Substrate line's chart keeps the namespace and the two CA pools in it (`helm.sh/resource-policy: keep`, 0.0.27-gs.5, the pin of this release) — and the connectivity bootstrap hook publishes the podcert signers' `ClusterTrustBundle`s from the pools before the Substrate pods start and on every upgrade (giantswarm/agent-platform#384).

### Operator action

- **None on a running installation.** The upgrade re-runs the bootstrap hook: the pools are `present`, the two bundles come out `present` (their content is what the podcertificate-controller already published); the hook's ClusterRole gains `clustertrustbundles` (get, list, watch, create, patch) and `attest` on the two podcert signers.
- **A reinstall on the same cluster works as is**, with what an uninstall now leaves behind: the `ate-system` pools, ate-api-server's authentication config and the bundled Postgres's claim; the `podcertificate-controller-system` namespace with its two CA pools; the two `podcert.ate.dev` `ClusterTrustBundle`s. Nothing has to be removed first (README "Uninstalling").
- **A clean slate** (new roots, a fresh Substrate) is `kubectl delete namespace ate-system podcertificate-controller-system` plus the two `podcert.ate.dev` `ClusterTrustBundle`s, then the install. Removing the namespaces alone is safe too: the hook republishes the bundles from the new pools before any Substrate pod starts — before this release that shape left every Substrate client failing `x509: certificate signed by unknown authority` against ate-api-server until restarted.

## \<current\> → \<next\> (the agentgateway controller reaches an external JWKS host)

The agentgateway controller's network policy opens egress to every external JWKS host the `jwtAuthentication` routes name (giantswarm/agent-platform#312), in both network-policy flavours. The controller fetches each policy's JWKS and pushes the keys to the data plane over xDS, so this is the controller's egress, not the data plane's; the data-plane policies do not change.

New keys: `gateway.jwksEgress.external.fqdns`, `.cidrs` and `.port` (443), for an issuer the routes do not name and for one reached by address — `fqdns` as Cilium FQDN selectors in the cilium flavour, `cidrs` as IP blocks in both.

### Operator action

- **None on an installation whose JWKS hosts are in-cluster.** The whole render is byte-identical to before, in both flavours, for the fleet render and the lab render. `make verify-wiring` asserts that against `origin/main`.
- **An installation with an external issuer can drop its hand-written controller policy.** Name the issuer in the route's `jwtAuthentication.jwks` (host and port) and the chart's controller policy opens it: a `toFQDNs` `matchName` in the cilium flavour, an address block minus `networkPolicy.kubernetes.worldExcludedCIDRs` in the kubernetes flavour. Remove the hand-written `CiliumNetworkPolicy` after the release lands and confirm a request with a valid token is still accepted through the JWT policy.
- **A route on port 443 now originates TLS to the issuer without `jwks.tls.enabled`.** The port serves no plain HTTP, so the key is implied. An installation that set it stays as it is, and an in-cluster Dex on 5556 keeps its plain-HTTP fetch. Before this release, port 443 without the key left the fetch on plain HTTP and every caller read `401 token uses the unknown key`.
- **TLS implied by the port verifies against the system trust, not `global.identity.ca.secretName`.** That key is the CA of the platform's own identity provider, so it is the right default only for a route `jwks.tls.enabled` points at that provider deliberately, and it stays the default there. A public issuer on 443 is verified against the system trust, because a private CA signed no public certificate and pinning it would fail the fetch with the same `401`. A route that needs its own CA names it in `jwks.tls.caSecretName`, which wins in both cases.
- **A `jwks.host` is a hostname, and seven shapes now fail the render**, each of them a green render and that same `401` before. The message names the value to set.
  - An empty host. The JWKS backend renders no host and resolves nothing.
  - An empty `jwks.port`. The backend renders no port and the API server refuses it.
  - A host that carries its port (`dex.example.com:5556`, `[2001:db8::1]:443`). Split it into `jwks.host` and `jwks.port`.
  - An address literal of either family (`198.51.100.7`, `2001:db8::1`, `1.2.3.999`). The controller selects an external issuer by name. To reach one by address, set `jwks.host` to its name and name the blocks in `gateway.jwksEgress.external.cidrs`.
  - A host that is no hostname: a scheme or the JWKS path glued on (`accounts.google.com/keys`), an empty label (`a..b.example.com`), or a label that starts or ends with a hyphen (`keys-.example.com`). The host carries the issuer's name alone; its scheme belongs to `issuer` and the JWKS path to `jwks.path`. The kubernetes flavour opened its wide rule for such a host and the render stayed green, so the fetch failed with nothing to show for it.
  - A host of fewer than three labels (`dex`, `dex.giantswarm`, `okta.com`). It is neither a qualified Service name nor a public issuer, and a short Service name resolves through the pod's search path, which the controller's egress rule cannot follow. Write `<service>.<namespace>.svc.cluster.local` for an in-cluster issuer, or the full host for a public one. This guard follows `networkPolicy.enabled`.
- **`gateway.jwksEgress.enabled` is no longer demanded for an external `jwks.host`.** The render guards asked for it on any JWT policy; they now ask only when the host is in-cluster (`svc` as its third dot-separated label, with nothing, `cluster` or `cluster.local` after it), and only under `networkPolicy.enabled`. A public host that carries an `svc` label elsewhere (`a.b.svc.example.com`) counts as external and gets its own egress rule. An installation that set the key on to satisfy the old guard while pointing the route at an external issuer can turn it off: the in-cluster rule it renders reaches nothing. Leaving it on is harmless.
- **A `jwks.host` is classified in its normalized form: lower case, root dot removed.** `dex.giantswarm.svc.cluster.local.` and `DEX.giantswarm.svc.cluster.local` are the Service they name, and neither renders an external rule. An installation that wrote either form gains nothing to do; before this release the trailing-dot form rendered a `toFQDNs` selector in the cilium flavour and a wide address block in the kubernetes one.
- **In the kubernetes flavour the wide rule is IPv4 only.** A named host renders `0.0.0.0/0` minus `worldExcludedCIDRs`, so an issuer the cluster resolves to an IPv6 address, or one inside a private block, is not reached. Name its blocks in `gateway.jwksEgress.external.cidrs`, which takes either family in both flavours. That rule narrows anything only while `networkPolicy.kubernetes.apiServerCIDR` is a real API-server block: its default is `0.0.0.0/0` on every port, and the policy's first rule carries it.
- **A second issuer the routes do not name goes in `gateway.jwksEgress.external`.** The cilium flavour selects it by name in `external.fqdns` (`- matchName: keys.example.com`, or a `matchPattern`), the kubernetes flavour by address in `external.cidrs`; both open `external.port`. An `external.fqdns` item is a selector object, never a bare string: the schema refuses a string list, which the Cilium CRD would refuse at apply. A cilium installation that carried such an issuer in a hand-written policy can move it here.
- **Under `networkPolicy.enabled`, an in-cluster `jwks.host` must sit in `gateway.jwksEgress.namespace` and answer on its `port`.** That key renders one rule, for one namespace on one port, so a host elsewhere reached nothing while the render stayed green. The render now fails and names the value to set. An installation whose issuer is `dex.giantswarm.svc.cluster.local` on 5556, the default, is unaffected. One rule means one in-cluster issuer across every route: two routes that name in-cluster hosts in different namespaces cannot both be satisfied. Reach the second by address, with its pod blocks in `gateway.jwksEgress.external.cidrs` opened on `external.port`; with that port equal to the route's `jwks.port` the two guards stand down for that route. `gateway.jwksEgress.podSelector` is outside both guards — a hostname carries no pod labels, so a selector that matches no issuer pod still renders green and still denies the fetch.

## 3.x → 4.0 (the kagent line: kagent API v2)

4.0 replaces the kagent the platform runs. `components.kagent` and the new `components.kagent-crds` deliver **kagent API v2** — `kagent.dev/v1alpha3`: `AgentTemplate`, `Harness`, `ModelConfig`, `ModelProviderConfig`, `RemoteMCPServer`; agents run as Agent Substrate actors in gVisor worker pods — from the kagent line [giantswarm/kagent-upstream](https://github.com/giantswarm/kagent-upstream) (`oci://ghcr.io/giantswarm/kagent/helm`, releases `0.11.0-gs.N`) instead of the `giantswarm/kagent` 0.x wrapper (kagent 0.10, `v1alpha2`) from gsoci. The 4.x line of this chart is the kagent API v2 migration (giantswarm/giantswarm#37705); this release is its first step — the roster and the values — and the connectivity chart's v1alpha3 templates, the platform Harness, Substrate inside the chart and the cut-over of an installation's agents follow in the 4.0.x releases.

### What changes

- `components.kagent`: `oci://ghcr.io/giantswarm/kagent/helm`, range `>=0.11.0-gs.1 <0.11.1-0`, `dependsOn: [kagent-crds]`, no `crds:` policy. New `components.kagent-crds` (same source and range; the CRDs as templates with `helm.sh/resource-policy: keep`; follows `components.kagent` unless switched explicitly — an explicit `enabled: false` with kagent on fails the render). The connectivity release `dependsOn` both.
- `kagent:`: `registry: ghcr.io`, `tag` (one build of the line; upstream's chart falls back to `.Chart.Version`, invalid under helm-controller), the image names `giantswarm/kagent/{controller,golang-adk,ui}`, `controller.substrate.*`, `substrateWorkerPool`, `controller.metrics.enabled: false`, pgvector on the bundled Postgres, the new `kagent.harness.image` (the Go ADK image by digest). Removed: the ten `kagent.<example-agent>` blocks, `kagent.controller.skillsInitImage`, the `METRICS_BIND_ADDRESS` / `METRICS_SECURE` env entries. `kagent.serviceMonitor.enabled` defaults to `false` in both charts.
- Sibling ranges: `agent-platform-connectivity` `>=4.0.0 <5.0.0`, `agent-manager` `1.x`, `backstage` `>=1.0.0 <3.0.0`, `klaus-gateway` `1.x`, `model-manager` `>=0.20.0 <1.0.0`; `agent-manager.agentChart.semver` `1.x`; no `semverFilter` by default.
- **Agent Substrate ships inside the chart**: the new roster entries `components.substrate-crds` and `components.substrate` (the Giant Swarm Substrate line, `oci://ghcr.io/giantswarm/substrate/helm`, range `>=0.0.27-gs.4 <0.0.28-0`, its floor the tag of `kagent.substrateWorkerPool.workerImage`; both follow `components.kagent`; both land in `ate-system` through the new roster key `components.<name>.targetNamespace`), the `substrate:` values block, the connectivity release's `pre-install,pre-upgrade` bootstrap hook (the CA/JWT pools, the trust anchor, ate-api-server's authentication config — minted once, kept for ever), the CNPG `Database` `postgres.databases.substrate` with the derived connection Secret `<clusterName>-substrate-app` (the `post-install,post-upgrade` hook `<release>-postgres-databases`), the Kyverno `PolicyException`s `substrate-atelet`, `substrate-workers`, `substrate-control-plane`, `substrate-podcertificate-controller`, the network policies of Substrate's hops in both flavours, and the new required value `kagent.harness.snapshotLocation`. README "Agent Substrate"; [docs/substrate-security.md](./docs/substrate-security.md).
- **The install order**: `substrate-crds`, `kagent-crds` → `agent-platform-connectivity` → `substrate` → `kagent` → the managers. The connectivity release `dependsOn` the two CRD components (and muster, agentgateway, cloudnative-pg, kserve-resources), **no longer `kagent`**; `kagent` and `substrate` `dependsOn` the connectivity release, whose hooks mint what their pods start against. `components.kagent.installDisableWait` is gone — every component install waits for its workload again.
- **Kyverno**: `kyvernoPolicies.rules` (a map rule → ClusterPolicy of the cluster's Pod Security Standard policies) replaces `kyvernoPolicies.seccompPolicyName`, `seccompRuleNames`, `volumeTypesPolicyName` and `volumeTypesRuleNames`. The `kagent-declarative-seccomp` PolicyException (the v1alpha2 agent Deployments, label `app: kagent`) is gone; `substrate-workers` is its successor. The `app: kagent` agent-pod network policy (`<release>-kagent-agent-muster-egress`) is gone with the pods; the actors' destinations are opened on Substrate's egress gateway (`substrate-atenet-egress`), and the kagent controller admits it.

### Operator action

- **The release is inert until an installation admits it.** Every Giant Swarm installation selects this chart at `>=2.5.5 <4.0.0` (giantswarm/management-cluster-bases#739); nothing changes on an installation until its own bound is lifted — the per-installation cut-over of the migration (giantswarm/management-cluster-bases#737, #738), which destroys the v1alpha2 agents and their conversations (upstream's hard cut) and needs the prerequisites below in place first. Do not lift the bound for this release alone.
- **Cluster prerequisites with kagent on**: helm-controller 1.4 (Flux 2.7) or later, whose API types know the `podCertificate` volume source (on 1.3 the kagent release's drift correction stripped it from `kagent-controller` until the chart left those volumes out, see "helm-controller before 1.4 keeps the pod-certificate volumes"); Kubernetes 1.35 (Substrate uses `certificates.k8s.io/v1beta1` `PodCertificateRequest`; 1.34 serves it only as `v1alpha1`) with the feature gates `ClusterTrustBundle`, `ClusterTrustBundleProjection` and `PodCertificateRequest` on kube-apiserver, kube-controller-manager **and every kubelet** — giantswarm/cluster#1005 turns them on by default; until that release reaches an installation the cluster chart's `internal.advancedConfiguration.{controlPlane.apiServer,controlPlane.controllerManager,kubelet}.featureGates` sets them (each list replaces the chart's default list: repeat the defaults next to the three gates, on all three components); enabling them rolls the control plane and every node, so it is done ahead of the cut-over. A live render (helm-controller) of this release with kagent on refuses a cluster that does not serve `certificates.k8s.io/v1beta1/PodCertificateRequest`, naming the gates — the kubelet gates it cannot see. Agent Substrate itself comes with the chart now: nothing to install by hand, no `kubectl-ate` step; an installation that ran Substrate from outside the chart (a lab) hands `ate-system` over to the chart's releases (README "Agent Substrate"). A cluster that reaches no public registry needs pull-throughs for `ghcr.io/giantswarm` (the kagent and Substrate images and charts), `docker.io/alpine/k8s` and `docker.io/alpine/openssl` (the hook images; `hooks.kubectlImage`, `hooks.opensslImage`) and the gVisor release asset from `storage.googleapis.com` (the `SandboxConfig`'s `spec.assets`).
- **The `HelmRelease` that installs the meta chart needs `spec.timeout: 12m` or more** (helm-controller's default is 5 minutes). Its install is the Helm SDK's `--wait`, which returns when every component `HelmRelease` is Ready; with kagent on the first 4.x reconcile installs nine of them plus Substrate and kagent in dependency order — about 5–6 minutes through a cluster's own Flux (220 s for the components under `helm install --wait`, Ready through Flux in 289 s in the green run) — so a `HelmRelease` on the default fails its first 4.x reconcile on the timeout and is retried. Measured by the ATS own-Flux scenario of giantswarm/agent-platform#380 (`tests/ats/test_own_flux.py` sets `12m`; CircleCI job 5941 hit the default, job 6033 passed). Giant Swarm's management-cluster base already sets `20m` (`extras/agent-platform/helm-release.yaml` in giantswarm/management-cluster-bases); a per-installation cut-over patch must not lower it. The uninstall through that Flux takes about 30–105 s and has to remove the component releases in reverse-dependency waves (giantswarm/agent-platform#385; README "Uninstalling").
- **`kagent.harness.snapshotLocation` is required with kagent on** (the render fails without it): the Substrate snapshot location the platform Harness writes the actors' snapshots to — `s3://<bucket>/<prefix>` on the installation's S3 bucket (CAPA: provision the bucket and an IRSA role for Substrate's `atelet` and `ate-api-server` ServiceAccounts; the bucket is the installation's infrastructure), or an S3-compatible store with its endpoint and credentials in `substrate.atelet.extraEnv`. Set it in the per-installation values before lifting the bound.
- **Substrate's database** rides the platform's CNPG Cluster where `postgres.enabled` is on (the fleet): the `Database` `<clusterName>-substrate` and the derived Secret `<clusterName>-substrate-app` in `ate-system` appear with the connectivity 4.0 release; nothing to set (`substrate.postgres.enabled: auto`). The Cluster's network policy admits `ate-api-server` on 5432. An installation without the Cluster runs Substrate's bundled single-instance Postgres unless it names `substrate.postgres.connectionString`.
- **Kyverno values to move**: `kyvernoPolicies.seccompPolicyName`, `seccompRuleNames`, `volumeTypesPolicyName`, `volumeTypesRuleNames` → `kyvernoPolicies.rules` (rule → ClusterPolicy; the defaults are upstream kyverno-policies' names, which Giant Swarm clusters use — an installation that never overrode the four keys sets nothing). The schema refuses the old keys.
- **Scheduling**: `atelet` runs on every node the DaemonSet controller admits (on a Giant Swarm cluster the worker nodes — the control-plane taint keeps it off those); pin it with `substrate.atelet.nodeSelector` / `tolerations` / `affinity` where a node pool is dedicated. The WorkerPool is pinned to one CPU feature set (`kagent.substrateWorkerPool.template.nodeSelector`): `amd64` — an arm64 installation sets `arm64`, never both — and on CAPA the vendor, `karpenter.k8s.aws/instance-cpu-manufacturer: amd`, because Karpenter consolidation mixes AMD and Intel nodes under an architecture-only pin and a golden snapshot (a gVisor checkpoint) restores only on a CPU that offers every feature it recorded (giantswarm/agent-platform#429) — and the CPU generation, `karpenter.k8s.aws/instance-generation: "6"` (quoted; the render refuses a bare number), because a newer generation's snapshot does not restore on an older one of the same vendor (goldens from `m7a` workers failed on `c5ad`, giantswarm/agent-platform#457); the fleet template renders both from the installation's values.
- **Values to drop**: the `kagent.<example-agent>` blocks, `kagent.controller.skillsInitImage` and the `METRICS_*` entries of `kagent.controller.env` — the kagent chart has no schema, so it would carry them on silently, and this chart's schema no longer enumerates them. `components.kagent-crds.enabled: false` next to `components.kagent.enabled: true` fails the render. The fleet template's controller-level `KAGENT_PROPAGATE_TOKEN` entry is inert on the line (the Go ADK reads it from the Harness's environment) and may stay until the fleet values follow (giantswarm/shared-configs#732).
- **The storage version of three CRDs is migrated by the chart** (giantswarm/agent-platform#396). Kagent 0.10 stored `modelconfigs`, `modelproviderconfigs` and `remotemcpservers.kagent.dev` at `v1alpha2` (`status.storedVersions`); the line's `kagent-crds` chart declares `v1alpha3` only, and the apiserver refuses the update (`status.storedVersions[0]: Invalid value: "v1alpha2": missing from spec.versions; v1alpha2 was previously a storage version, and must remain in spec.versions until a storage migration …`) — without this step `kagent-crds` never installs and the connectivity, `substrate` and `kagent` releases behind it never move. Two hook Jobs of this chart do the step on every upgrade that finds a CRD still stored at `v1alpha2`, with the engine and through a cluster's own Flux alike: `<release>-kagent-storage-version-backup` (`pre-upgrade`) records every object of those CRDs into ConfigMap **`kagent-storage-version-migration`** in the kagent namespace (`modelconfigs.json`, `modelproviderconfigs.json`, `remotemcpservers.json`, `recorded-at`), stops whoever applied each CRD from applying it again — the `HelmRelease` its `helm.toolkit.fluxcd.io/name` + `namespace` labels name, the 0.x kagent wrapper release (`crds: CreateReplace`), gets `spec.install.crds` and `spec.upgrade.crds` patched to `Skip`; the 4.x manifest carries no crds policy for the kagent release, so helm-controller's client-side apply drops the patch, and a server-side apply leaves it inert on a release whose chart ships no `crds/` (giantswarm/agent-platform#416) — deletes the CRDs, their objects with them, watches them stay absent for 60 s (one that comes back is deleted again and the hook fails naming the owner; Flux retries the upgrade and the next backup finds them gone), and re-points the three kinds to `kagent.dev/v1alpha3` in every Helm release manifest that still names them at `v1alpha2` — the 3.x connectivity release's catalog, the kagent 0.x release's default `ModelConfig` and tool-server `RemoteMCPServer`; Helm reads a release's stored manifest back through a served version on every upgrade, and without the re-point those two releases fail with `unable to build kubernetes objects from current release manifest: no matches for kind "RemoteMCPServer" in version "kagent.dev/v1alpha2"` (the same edit `helm mapkubeapis` makes for a removed API; the release Secrets are patched in place, nothing else in them changes); `<release>-kagent-storage-version-restore` (`post-upgrade`) waits for `kagent-crds` to serve `v1alpha3` and re-creates every recorded **`ModelConfig` that no Helm release owned** at `kagent.dev/v1alpha3` with the same name, namespace, labels, annotations and `spec` (the `ModelConfig` spec is identical in both versions), then marks the ConfigMap `restored-at`. What comes back and from where: the chart-rendered `ModelConfig`s from their releases — the kagent release's `providers`, the connectivity release's `kagent.modelConfigs[]` — at `v1alpha3`; the `ModelConfig`s model-manager manages from model-manager (`reconcileWiring`; a restored one is updated in place); the hand-created `ModelConfig`s from the restore hook. What does not come back: `RemoteMCPServer`s and `ModelProviderConfig`s — the 4.x charts render their own (`kagent.remoteMcpServers[]`, one `RemoteMCPServer` per agent from the Generic chart 1.x; the shared `RemoteMCPServer muster` is retired, see below) — and the record says which existed: `kubectl -n kagent get configmap kagent-storage-version-migration -o jsonpath='{.data.remotemcpservers\.json}' | jq .` (the same for `modelproviderconfigs.json`); on Giant Swarm installations the only hand-added objects beside the agents are `ModelConfig`s, so nothing is lost. **Downtime**: the 0.10 agents lose their `ModelConfig` when the CRD goes and get the `v1alpha3` one back once the restore hook and the migrate Job have run — the same window in which the cut-over replaces them (no conversation continuity is promised across it). Read the hooks: `kubectl -n <release namespace> logs job/<release>-kagent-storage-version-backup` and `…-restore` (a succeeded hook Job is removed by Helm; a failed one stays for an hour, the upgrade is reported failed and the record is kept — fix the cause and reconcile the `HelmRelease` again, the restore is idempotent and re-creates only what is still missing). Once the cut-over is done, drop the record: `kubectl -n kagent delete configmap kagent-storage-version-migration` — a `ModelConfig` you remove by hand afterwards would otherwise be listed there for ever (the restore never runs twice, `restored-at` gates it). A fresh 4.x installation sees both hooks do nothing.
- **model-manager and agent-manager roll once on the cut-over, with the pinned API version** (giantswarm/agent-platform#401): `model-manager.kagent.apiVersion` and `agent-manager.kagent.apiVersion` are `v1alpha3` on the 4.x line — the one version it serves — where the managers' charts default to `auto`, discovered once at start-up. A manager pod that started under kagent 0.10 would otherwise keep `v1alpha2` across an in-place upgrade (nothing in its values changed, so its Deployment never rolled) and fail every ModelConfig call with `the server could not find the requested resource` until a restart; the pin is that values change, and it rolls both Deployments after `kagent-crds` is Ready. Nothing to do; an installation that overrides either key drops the override.
- **Uninstall semantics**: uninstalling the `kagent-crds` release leaves the CRDs and every `AgentTemplate` / `RemoteMCPServer` in place — the line's `keep` policy on its CRD templates, carried by the line from giantswarm/kagent-upstream#10 on; do not uninstall `kagent-crds` on a release of the line that predates it. The removed v1alpha2 CRDs are deleted only by the migration's contract phase.
- **A BOM** pins `kagent` and `kagent-crds` to the same `-gs.N` release (one build); `examples/customer-bom.yaml` shows the shape. A re-pin of the line is one values change: the two ranges' floor (README "Re-pinning the kagent line"; since 4.8.0 the chart carries the build's tag and digests).
- **Metrics**: the kagent controller `ServiceMonitor` and metrics `Service` are no longer rendered — the line's controller serves no `/metrics`. The fleet's `KagentControllerDown` rule reads kube-state-metrics and needs no change.
## \<current\> → 4.0 (the kagent controller route is a `GRPCRoute` with the JWT policy on by default)

The kagent API v2 controller (giantswarm/giantswarm#37705) serves gRPC, gRPC-Web and A2A v1 on one port and no REST. `kagent.controllerRoute` now renders a `GRPCRoute` matched by gRPC service (`kagent.api.v1alpha1.{AgentInstanceService, AgentTemplateService, ModelService, SystemService}`, `lf.a2a.v1.A2AService`) on the data-plane and the public Gateway, with the JWT policy **on by default** in `Strict` mode and an identity transformation that sets `x-user-id` from the verified `email` claim (giantswarm/agent-platform#345; docs/authentication.md, "The kagent controller route"). The REST route on `/kagent` and `kagent.controllerRoute.pathPrefix` are gone.

### Operator action

- **Remove `kagent.controllerRoute.pathPrefix`** wherever it is set: the render fails naming the key. There is no path prefix any more — clients dial `https://<kagent.controllerRoute.hostname>` (gRPC origin) or `grpc://agentgateway.<release namespace>.svc.cluster.local:8080` in-cluster and append `/<service>/<method>` themselves.
- **Name the issuer and open `gateway.jwksEgress`** on every installation with the route on. The policy takes its issuer from `global.identity.issuerUrl` — the platform's one login provider, which the fleet template does not set today — or from `kagent.controllerRoute.jwtAuthentication.issuer` (`https://dex.<cluster>.<base-domain>`, the URL in the tokens' `iss`); without either the render fails naming both keys. `gateway.jwksEgress.enabled: true` (plus the issuer's `namespace` and `port` when the JWKS is fetched in-cluster) lets the data plane fetch the keys; `kagent.controllerRoute.jwtAuthentication.jwks` names the endpoint (`host`, `port`, `path`; `tls.enabled` with `tls.caSecretName` for an issuer serving it over TLS). The fleet template's `jwksEgress` comment ("not needed in the default setup") described the muster `/mcp` path; for the controller route the JWT layer is the default, and the render refuses the route without the egress. Rendered with the fleet template plus these two keys, the connectivity chart produces both GRPCRoutes, the policy, the Envoy timeout policy and the cilium admission; as-is it stops at the issuer guard. An installation whose issuer is outside the cluster needs #312.
- **Every client of the controller presents a Dex-issued JWT and speaks gRPC.** Opaque muster tokens and Kubernetes ServiceAccount tokens are refused at the gateway (`401`); a token without the `email` claim is refused (`403`). The Dev Portal needs its 1.x release (giantswarm/backstage#2344 — the backend's Connect client against the app-config's `apiBaseUrl`, which is now the gRPC origin without `/kagent/api`); klaus-gateway needs its 1.x release (giantswarm/klaus-gateway#234 — A2A v1 over gRPC). Both are part of the installation's cut-over to 4.0; a 0.x portal or gateway against this route gets `404`s for its REST paths.
- **Drop the fleet's `klausGateway.a2a.url` override** (`http://kagent-controller.kagent.svc.cluster.local:8083/api/a2a/kagent` in shared-configs): it names a REST path that does not exist on the line and bypasses the gateway. The chart default `grpc://agentgateway.agent-platform.svc.cluster.local:8080` is the target; klaus-gateway 1.x reads the scheme (`grpc://` plaintext h2c, `grpcs://` TLS). Adjust the namespace only if the release is deployed outside `agent-platform`. giantswarm/shared-configs#732 drops it fleet-wide.
- **Drop the controller-level `KAGENT_PROPAGATE_TOKEN`** entry from `kagent.controller.env` (shared-configs likewise): on the line the controller only registers the name; the Go ADK reads it from the platform Harness's environment, which the connectivity chart renders (giantswarm/agent-platform#344). Leaving it is harmless but inert.
- **The route matches by service; the agentgateway component must be at chart ≥ 2.1.1** (controller `v1.5.1-gs.3`, which translates a service-only `GRPCRoute` match into the path prefix `/<service>/`; the meta chart's `components.agentgateway.versionRange` 2.x resolves it on every installation). On an agentgateway older than that a service-only match never routes (the MCP catch-all answers `406`): list the RPCs you need under `kagent.controllerRoute.grpc.services.<service>` until the component has moved. An RPC the kagent line adds is reachable without a values change on the service-only shape.
- **Keep `kagent.controller.auth.userIdClaim: email`** (the chart default). It is now read twice: by the controller (`AUTH_USER_ID_CLAIM`, with the line's trusted-proxy authenticator) and by the gateway's identity transformation. Changing it changes both; a claim name that is not a plain identifier fails the render.
- **Network policy:** the controller admits the agentgateway data-plane pods and the kagent UI only. Anything else that called the controller directly on `:8083` (a debugging pod, a custom integration) has to go through the gateway with a token. On the kubernetes flavour the admission narrows from the whole release namespace to the data-plane pods.
- **Envoy front Gateway (the fleet):** the public `GRPCRoute kagent-controller-public` replaces the `HTTPRoute` of the same name and carries HTTP/2 to the agentgateway Service; a `BackendTrafficPolicy kagent-controller-public` renders when `ingress.backendTrafficPolicy.enabled` is on (the fleet sets it), so A2A streaming turns are not cut by Envoy's default route timeout. One Helm upgrade of the connectivity release; no pod rolls; the kagent UI route gets its header filter in the same revision.
- **Local development without a front proxy:** `kagent.controllerRoute.jwtAuthentication.enabled: false` switches the policy and the transformation off; the controller then trusts `x-user-id` as sent. Never the fleet shape.

## 3.x → 4.0 (the connectivity chart renders the kagent catalog at `kagent.dev/v1alpha3`; the shared muster `RemoteMCPServer` is retired; the Kyverno `Agent` mutations are gone)

Connectivity 4.0 renders `kagent.modelConfigs[]` and `kagent.remoteMcpServers[]` as `kagent.dev/v1alpha3` objects in the kagent namespace — the only version the kagent line serves; the spec fields are unchanged, and CI validates every rendered kagent object against the line's CRDs at the pinned release (`make verify-kagent-crds`). The shared `RemoteMCPServer agent-platform/muster` (`allowedNamespaces.from: All` — the cross-namespace contract the Generic `agent` chart 0.x's default `serverRef` depended on) is no longer rendered: on kagent API v2 an `AgentTemplate` binds a `RemoteMCPServer` of its own namespace, and the Generic agent chart 1.x renders one per agent — muster's URL, `STREAMABLE_HTTP`, the `X-Muster-Toolset` header, the `kagent.dev/discovery: disabled` label — and binds it (giantswarm/agent#25). Where muster is becomes a value the platform hands to agent-manager from one helper, `agent-platform.musterMcpUrl`: its chart value `muster.url`, derived by the meta chart next to `flux.helmReleaseServiceAccount`; agent-manager composes it into every agent, and the portal sends none. The two Kyverno ClusterPolicies that mutated the controller's input — `<release>-kagent-declarative-pod-security` (`spec.declarative.deployment.*SecurityContext` on every `Agent`) and `<release>-kagent-srt-settings` (`enableWeakerNestedSandbox` into the per-agent `srt-settings.json` Secret) — are gone: there is no `Agent` CR, no per-agent Deployment and no config Secret on kagent API v2. `kyvernoPolicies` keeps every key: the seccomp `PolicyException` `kagent-declarative-seccomp` still renders (its re-targeting at the Substrate worker pods is giantswarm/agent-platform#342), so do the CNPG exception and `agentSandbox.podSecurity`. The `kagent-flux` tenant identity and the derivation of agent-manager's `flux.helmReleaseServiceAccount` are unchanged. See docs/authentication.md, "The per-agent muster server, and tool discovery by the kagent controller".

### Operator action

- **On the upgrade of the connectivity release Helm deletes the shared `RemoteMCPServer muster` and the two ClusterPolicies with the release** — no resource policy keeps them; the release's Helm diff shows the three removals. The `kyverno.io` objects left are the agent-sandbox ClusterPolicy, the kagent seccomp PolicyException and, with a pgvector extension image, the CNPG ImageVolume PolicyException.
- **Agents that still bind `agent-platform/muster`** — Generic chart 0.x releases created before the installation's migration — do not outlive the cut-over anyway: the 4.0 line serves no `kagent.dev/v1alpha2`, so no v1alpha2 `Agent` remains to bind anything (the `Agent` CRD goes in the migration's contract phase). Every agent on 4.0 is a Generic chart 1.x release with its own server; an installation's releases are rewritten by agent-manager's `migrate` (giantswarm/agent-manager#38; the connectivity migration Job of giantswarm/agent-platform#346). An `AgentTemplate` written by hand must bind a `RemoteMCPServer` of its own namespace — `{kind: RemoteMCPServer, name: muster}` resolves nothing on 4.0.
- **`agent-manager.muster.url`: leave it unset.** The meta chart derives it from `muster.fullnameOverride` and `muster.service.port`; a set value that differs fails the render naming both. On a default install the derived URL equals the agent chart's own default (`http://muster.agent-platform.svc.cluster.local:8090/mcp`), so nothing changes in the composed agents. The Dev Portal sends no muster URL of its own: it creates agents through agent-manager's tools (`create_agent` takes no muster argument), and agent-manager reports the URL it composes in `get_info`.
- **`kagent.modelConfigs[]` and `kagent.remoteMcpServers[]`** keep their values shape; the objects render at `kagent.dev/v1alpha3` — an installation that kept copies of them at `v1alpha2` outside the chart must move them. `tokenSecret` still renders `headersFrom: [{name: Authorization, valueFrom: {type: Secret, name, key: token}}]`, applied by the runtime after the propagated caller token (every agent reaches that server as the credential, not as the person).

## 3.x → 4.0 (the connectivity chart renders one platform `Harness` per managed namespace; the Generic chart's per-agent placement values are gone, capacity is the WorkerPool)

Connectivity 4.0 renders **one `kagent.dev/v1alpha3 Harness`, `kagent`**, in each namespace the platform manages agents in (today the kagent namespace). On kagent API v2 *how* an agent runs is the Harness — the Go ADK runtime image **by digest**, the environment (`KAGENT_PROPAGATE_TOKEN=true`, so a turn reaches muster as the signed-in person) and the Substrate policy (`workerPoolRef` → the WorkerPool the kagent chart creates, `snapshotPolicy.location` → `kagent.harness.snapshotLocation`) — and an `AgentTemplate` becomes Ready only when a Harness admits it. Admission is one label: the Harness's `allowedAgentTemplates.selector` matches `agent-platform.giantswarm.io/harness: kagent` (the value is the Harness's own name), which the Generic agent chart 1.x sets on every template (giantswarm/agent#25). The image is digest-pinned because the CRD demands it (a moving tag would silently re-boot every agent under the Harness), so a tag fails the render naming the requirement; the digest moves with `kagent.tag` on a re-pin. `Harness.status` is never written — readiness is read from `AgentTemplate.status.harnesses[]` (a template without the label reports `harnesses[]` empty with its generation observed, which agent-manager surfaces as "not admitted"). No free list of arbitrary Harness types is a platform value in 4.0; a second runtime (e.g. a `claude` Harness) is a later, separate object (giantswarm/giantswarm#37625). `make verify-kagent-harness` asserts the shape and the guards.

The Generic chart 1.x has **no** `runtime`, `replicas`, `resources`, `nodeSelector` or `tolerations` (giantswarm/agent#25): how and where an agent runs is the Harness and its WorkerPool, not the agent. The only capacity and scheduling knobs are the WorkerPool's `kagent.substrateWorkerPool.replicas` and `kagent.substrateWorkerPool.template` (`resources`, `nodeSelector`, `tolerations`, `nodeAffinity`, `priorityClassName`) — one worker hosts one actor at a time, so a worker's `resources.limits` bound one agent's sandbox (the memory limit its RAM, the CPU limit its vCPU count) and `replicas` bound the concurrently active agents. Defaults: four workers, each requesting `250m`/`512Mi` and limited to `2` vCPU / `2Gi` (README "Agent Substrate: worker capacity"); the pool is pinned to one CPU feature set (`template.nodeSelector`: `amd64`, and on CAPA the vendor; giantswarm/agent-platform#342, #429).

### Operator action

- **`kagent.harness.image` is not set** since 4.8.0 (the kagent chart's stamped Go ADK digest is the Harness image; through 4.7.19 the meta chart pinned it next to `kagent.tag`). Set it only for a locally built runtime image — by digest, a tag fails the kagent chart's render.
- **Per-agent placement moves to the WorkerPool.** An installation that sized individual agents through the Generic chart's `resources` / `nodeSelector` / `tolerations` / `replicas` sets them once on `kagent.substrateWorkerPool` instead — `template.resources` is the per-agent sandbox size, `replicas` the concurrency. Raise `template.resources.limits` for heavier agents; raise `replicas` for more concurrent agents (budget `replicas × limits` on the node pool). A pool mixing CPU feature sets — architectures, but also vendors or generations of one architecture — wedges the actors whose golden snapshot was taken on the other one; keep one feature set per pool (`template.nodeSelector`: the architecture, and on CAPA the vendor label `karpenter.k8s.aws/instance-cpu-manufacturer`; README "Scheduling").
- **A hand-written `AgentTemplate` must carry `agent-platform.giantswarm.io/harness: kagent`** to be admitted by the platform Harness; without it the controller leaves `status.harnesses[]` empty and the template never becomes Ready.

## 3.x → 4.0 (the cut-over of an installation's database and agents to the kagent API v2 line)

The kagent API v2 controller starts on a fresh database and refuses the 0.10 one (goose against the 0.10 `schema_migrations` table crash-loops); **no conversation history is migrated** — the Dev Portal tells its users the same. The connectivity chart therefore renders a second CNPG `Database` on the existing `kagent-pg` Cluster, `kagent-pg-kagent-v2` (`spec.name: kagent_v2`, owner `kagent`, the `vector` extension, `databaseReclaimPolicy: retain`; `postgres.databases`), and derives its connection Secret `kagent-pg-kagent-v2-app` from the Cluster's bootstrap Secret `kagent-pg-app` in a `post-install,post-upgrade` hook Job (the database name swapped in `dbname`, `uri`, `jdbc-uri`, `fqdn-uri`, `fqdn-jdbc-uri` and `pgpass`; idempotent — a re-run yields the same Secret). Backups keep covering both databases: same Cluster, same WAL archive. The 0.10 database `kagent` is left untouched for **30 days**, so a bad cut-over can be argued about with data, then dropped.

The agents follow through one run per installation, the Job `agent-platform-connectivity-agent-manager-migrate-<hash>` in the kagent namespace, which a `post-install,post-upgrade` hook creates from the suspended CronJob `agent-platform-connectivity-agent-manager-migrate` once the release's manifests are applied (not a Job of the release — its failure never fails the connectivity release, giantswarm/agent-platform#378; the hash is of its pod template — image, args, environment, identity, labels — so a changed template starts a new run and an unchanged one finds its run started), which runs `agent-manager migrate` as the tenant identity `kagent-flux` (`kagent.fluxServiceAccountName`) when connectivity 4.0 first renders it: it rewrites every portal-created Generic-chart release to chart 1.x values (the removed keys dropped, `muster.toolNames` → `muster.tools`, every git skill pinned to a commit, `agent.iconUrl` kept, the per-namespace `agent` OCIRepository moved to `1.x`), emits the same rewrite as a **diff** for every GitOps-owned release (never written), and — once every `AgentTemplate` in the namespace is Ready on the platform Harness and no release is left on 0.x — deletes the leftover `kagent.dev/v1alpha2 Agent` objects and the five removed CRDs (`agents`, `sandboxagents`, `agentharnesses`, `memories`, `toolservers`). Every phase is idempotent and gated on the previous one; a run with nothing left to do changes nothing; a failed phase leaves the v1alpha2 objects in place. The CronJob, its start hook, its migration-only bindings (the CRD ClusterRole + ClusterRoleBinding, the per-namespace reads) and this section retire in a later 4.x release once the last installation is cut over.

### Operator action

- **Before the bound is lifted**: the kagent controller's DSN mount must name the derived Secret — `kagent.controller.volumes[cnpg-dsn].secret.secretName: kagent-pg-kagent-v2-app` (the fleet template's `secretName` follows in giantswarm/shared-configs#732; `database.postgres.urlFile: /etc/cnpg/uri` stays). Name the namespaces the GitOps-owned agents are applied from in `agentManager.migration.gitopsNamespaces` (the fleet: `[flux-giantswarm]`). The Job reads no GitHub token: public skill repositories resolve and private refs are reported as pending. To rehearse first, set `agentManager.migration.dryRun: true` for one upgrade: the report and the diffs, nothing written.
- **The Job's egress** (giantswarm/agent-platform#433): on a Cilium installation the Job's `CiliumNetworkPolicy` admits DNS, the API server and, by name on 443, the agent chart's sources — the registry (`gsoci.azurecr.io`), the storage front the registry redirects chart blob downloads to (`*.blob.core.windows.net`; Azure Container Registry answers a blob `GET` with a redirect there) and `api.github.com` — the same destinations agent-manager's own egress policy names, from one helper: `agentManager.networkPolicy.egress.fqdns` and `.cidrs` add to both (a mirror or a proxy in place of the public registry goes there), `networkPolicy.additionalEgressFQDNs` / `.additionalEgressCIDRs` too. The kubernetes flavour opens 443 to every public destination (or to `.cidrs` when set) and needs nothing. Connectivity 4.10.1 and earlier named the registry and GitHub only: the Job logged `agent chart registry unavailable … blob.core.windows.net … context deadline exceeded` every 30 s and completed its expand phase with `0 release(s) rewritten` (gazelle, 2026-09-13). An installation whose Job ran under that policy re-runs it (below) once the release carrying the fix is live — the policy changed, not the run's pod template, so the start hook finds the completed run and does not start it again by itself.
- **Reading the report**: `kubectl -n kagent get configmap agent-manager-migrate-report -o yaml` — per release what changed (each dropped or renamed key, each skill with the commit it was pinned to), what was skipped and why (GitOps-owned with its diff, not the Generic chart, already on 1.x), the phase reached and what gates the next one. A finished Job stays a day: `kubectl -n kagent logs -l app.kubernetes.io/component=agent-manager-migrate --tail=-1`.
- **The emitted diff**: apply it to the owning repository as a pull request (the HelmRelease values, the OCIRepository range `>=0.2.1 <1.0.0` → `1.x`, the removal of the v1alpha2 `driftDetection.ignore` paths). Until it is merged the contract phase does not run and the report names the release as pending.
- **Re-running** (the contract phase once every template is Ready, or after a fix): create a run from the CronJob under a new name — `kubectl -n kagent create job agent-platform-connectivity-agent-manager-migrate-rerun-1 --from=cronjob/agent-platform-connectivity-agent-manager-migrate` (the network policy and the bindings select and bind by label and identity, so the run has the same rights). A connectivity upgrade that changes the run's image, args or environment starts a new run; a chart release that changes nothing of its pod template finds the run of that hash and starts nothing — the template carries no chart-version label; one after the finished run's day-long TTL starts it again (idempotent). The database Secret derivation is a hook and re-runs on every upgrade — `flux -n agent-platform reconcile helmrelease agent-platform-connectivity --force` forces one.
- **After 30 days**, drop the 0.10 database `kagent`. Where the installation sets `postgres.vector.extensionImage.reference` (the ImageVolume extension mode — the fleet template does), that database is a `Database` object of the chart (`kagent-pg-kagent`, `ensure: present` by CNPG's default), so a `DROP` by hand would be undone on the next reconcile; set `postgres.applicationDatabase.ensure: absent` in the installation's values instead — CNPG drops the database and keeps the object as the record (`kubectl -n kagent get database.postgresql.cnpg.io kagent-pg-kagent` shows `Applied`). Without an extension image there is no such object and the drop is the command: `kubectl -n kagent exec "$(kubectl -n kagent get pod -l cnpg.io/cluster=kagent-pg,cnpg.io/instanceRole=primary -o name)" -c postgres -- psql -c 'DROP DATABASE kagent'` (the primary; `psql` runs as the operator's superuser over the local socket). Either way the drop is final — a backup taken before it is the only way back. The bootstrap Secret `kagent-pg-app` keeps naming the dropped database; nothing reads it after the cut-over.
- **The order of the two fleet PRs is a race the chart absorbs** (giantswarm/agent-platform#416). The fleet procedure (giantswarm/management-cluster-bases `extras/agent-platform`, "Step 1 / Step 2") lands the flag — `agentPlatform.kagentApiV2: true`, the 4.x values — first and the bound lift second. Between the two the still-installed 0.x kagent release refuses its values on every retry (`additional properties 'harness' not allowed`) and, being `crds: CreateReplace`, re-applies its chart's `crds/` before each refusal; graveler (2026-09-13) re-created the three CRDs one second after the backup hook had deleted them, `kagent-crds` failed six times on `status.storedVersions` and stalled, and the CRDs were deleted by hand. The backup hook now sets that release's crds policy to `Skip` before it deletes and fails loudly, naming the release, if the CRDs come back (see "The storage version of three CRDs is migrated by the chart" above). Landing both PRs within one Flux interval still avoids the loop altogether; a stalled `kagent-crds` after a cut-over is read as `kubectl get crd modelconfigs.kagent.dev -o jsonpath='{.metadata.creationTimestamp} {.metadata.labels}'` — a `creationTimestamp` after the record's `recorded-at` with `helm.toolkit.fluxcd.io/name: kagent` is this race.
- **Fresh installations** (no 0.10 history) see the same objects: the `Database`, the derived Secret and a migrate run that finds nothing to rewrite and no CRD to delete.

## \<current\> → \<next\> (kagent follows the wrapper's 0.x line)

`components.kagent.versionRange` is `>=0.2.0 <1.0.0` (was `0.2.x`): the floor stays at the flattened chart the wiring needs, the ceiling moves to the next major, as for the other 0.x components. The `giantswarm/kagent` wrapper released 0.3.0 and 0.3.1 on 2026-09-09 from CI-only changes — a `feat(ci)` title is a minor bump to git-cliff — with a chart identical to 0.2.2 in templates, values and dependencies; the minor-holding range excluded them, and would have excluded every following wrapper release, the next fix included.

### Operator action

- **None.** On every installation with kagent on, the kagent `OCIRepository` resolves 0.3.1 on its next poll and helm-controller upgrades the release. The rendered difference is two labels on every object — `helm.sh/chart: kagent-0.3.1` and `app.kubernetes.io/version: "0.3.1"` (the wrapper stamps its chart version as the app version) — and the pod annotations that hash the labelled ConfigMaps and Secret, so the kagent controller and UI pods roll once; no CRD, value or object changes otherwise. The meta chart's fleet render differs by the kagent `OCIRepository`'s `semver` line and nothing else.
- A BOM that pins `components.kagent.versionRange` to an exact version is unaffected; the example BOM keeps its `0.2.0` pin.

## \<current\> → \<next\> (the platform's single-replica pods refuse voluntary disruption)

giantswarm/agent-platform#431: on graveler a Karpenter consolidation evicted the agentgateway data plane, Backstage and Dex within one second; a streaming portal turn lost its model stream and stayed `working`, a Stop answered 401 from the restarting Backstage. The charts carried no guard. Now, by default:

- `karpenter.sh/do-not-disrupt: "true"` on the agentgateway data-plane pods (`gateway.parameters.podAnnotations`, through `AgentgatewayParameters`), muster (`muster.podAnnotations`), the kagent controller (`kagent.controller.podAnnotations`) and klaus-gateway (`klausGateway.podAnnotations`).
- `PodDisruptionBudget minAvailable: 1` on muster (`muster.podDisruptionBudget`), the kagent controller (`kagent.controller.pdb`, `unhealthyPodEvictionPolicy: AlwaysAllow`), klaus-gateway (`klausGateway.podDisruptionBudget`, `AlwaysAllow`) and agent-manager (`agentManager.podDisruptionBudget`, `AlwaysAllow`, rendered by the connectivity chart).

### Operator action

- **None to take the guards.** Each annotated component rolls its pod **once** (a pod-template change: the agentgateway data plane, muster, the kagent controller, klaus-gateway); the budgets are new objects. Streams open at the moment of that roll are cut once, as on any rollout.
- **Know what a budget on one replica means:** Karpenter's consolidation reports `DisruptionBlocked … pdb` for these pods and works around their nodes; a node drain (`kubectl drain`, a Karpenter drift or expiry replacement, a MachineDeployment roll) **waits** on them until the pool's drain timeout — `terminationGracePeriod: 30m` on the fleet's Karpenter NodePools, the `nodeDrainTimeout` of a MachineDeployment. Crash-looping pods stay evictable (`AlwaysAllow`) where the chart supports the policy (muster's does not). To drain a node on purpose without the wait, delete the pod (`kubectl delete pod`, not an eviction) or set the component's `…enabled: false` for the operation.
- **klaus-gateway needs chart 1.1.0 or later** (giantswarm/klaus-gateway#241 added `podAnnotations` and `podDisruptionBudget`); the meta chart's `components.klaus-gateway.versionRange: "1.x"` resolves it. An installation that pins an older 1.x chart must drop `klausGateway.podAnnotations` / `klausGateway.podDisruptionBudget` (set them to `null`) or lift the pin — the older chart's strict schema refuses the keys.
- **Opting out per component:** set the annotation's value to `"false"` (Karpenter treats only `"true"` as set) and `…podDisruptionBudget.enabled: false` / `kagent.controller.pdb.enabled: false`. An installation that already set `muster.podAnnotations` or `kagent.controller.podAnnotations` keeps its own map — Helm merges the maps key by key, so the default key is added next to yours unless you set it to `null`.
- Backstage keeps its chart's `maxUnavailable: 1` budget (no protection with one replica) — a change in giantswarm/backstage; the agentgateway data plane's own budget and second replica are `gateway.parameters.podDisruptionBudget` / `replicas` (giantswarm/agent-platform#373).

## \<current\> → \<next\> (`gateway.parameters.dataPlaneResources` is settable through the meta chart)

The meta chart's schema accepts `gateway.parameters.dataPlaneResources` (giantswarm/agent-platform#303): the agentgateway data-plane container's resources, which the connectivity chart reads and applied with its own defaults all along. The meta chart declares the key with those same defaults (`requests.ephemeral-storage: 50Mi`, `limits.ephemeral-storage: 512Mi`).

### Operator action

- **None.** The rendered platform objects are unchanged: the connectivity `HelmRelease`'s values now carry the key at the defaults the connectivity chart applied anyway, so helm-controller runs one upgrade of that release whose manifest is identical — the `AgentgatewayParameters` and the data-plane pods do not change.
- An installation that carried `gateway.parameters.dataPlaneResources` in its values for the standalone chart and dropped it to pass the meta chart's schema can set it again; an override reaches the data-plane container through the connectivity release as before.

## \<current\> → \<next\> (the 3.x meta chart selects its wiring chart below 4.0.0)

`components.agent-platform-connectivity.versionRange` is bounded to `>=1.0.0 <4.0.0` (giantswarm/agent-platform#348). The 4.x line of this repository is the kagent API v2 migration (giantswarm/giantswarm#37705); its connectivity chart renders `kagent.dev/v1alpha3` objects and must not reach a 3.x installation ahead of that installation's cut-over. Both charts release off one tag, and every installation's Flux re-resolves the connectivity range on each reconcile, so the bound has to be on the fleet before the first `v4.0.0` exists.

### Operator action

- **None.** The connectivity `OCIRepository` gets a new `spec.ref.semver` and keeps resolving the current 3.x release; nothing else renders differently.
- An installation moves to 4.x through the meta chart's own range (the fleet's `OCIRepository` bound, lifted per installation); the 4.0 chart resets this range to its own line.

## \<current\> → \<next\> (the kagent controller metrics Service selects kagent's own instance label; a first install with kagent on creates the kagent namespace)

Two fixes from the first lab run of the meta chart (giantswarm/agent-platform#305, #306). The connectivity chart's kagent controller metrics `Service` selects the kagent pods by kagent's own release name (`app.kubernetes.io/instance: kagent`) instead of the connectivity release's, so its `ServiceMonitor` gets endpoints. With the bundled engine (`components.flux.enabled: true`) and kagent on, the meta chart runs a `pre-install,pre-upgrade` hook Job `<release>-kagent-namespace` that creates the `kagent` namespace when it does not exist, so a first install on a bare cluster converges.

### Operator action

- **None.** On a management cluster with kagent and the monitors on, the connectivity release updates the metrics Service's selector (one Helm revision; a Service update, no pod rolls) and kagent controller scraping starts working — the Service shows endpoints, the scrape pool has targets. Where kagent is off, or the monitors are, nothing renders differently.
- **Giant Swarm management clusters (engine off): the meta chart's render is byte-identical.** The namespace hook renders only with the bundled engine; the fleet's bases keep creating the `kagent` namespace out of band and the connectivity release keeps adopting it.
- **An engine-on installation** (the Helm CLI, or self-managed) gains the hook on its next upgrade: on an installation that already has the namespace it finds it and leaves it alone (a `helm upgrade` runs one more short Job); a fresh install no longer needs the namespace pre-created — labs that did so can stop. `helm uninstall` is unchanged: the connectivity release owns the namespace and deletes it with everything in it (the agents' objects and Secrets included), as before; a reinstall that starts while it is still terminating waits for it to be gone.

## \<current\> → \<next\> (the muster `RemoteMCPServer` opts out of controller-side tool discovery)

The connectivity chart labels the shared `RemoteMCPServer agent-platform/muster` with `kagent.dev/discovery: disabled` whenever muster runs with OAuth on (`muster.muster.oauth.server.enabled`, the default). The kagent controller has no credential muster accepts when it lists the server's tools for the CR status, so every installation showed `Accepted=False (ReconcileFailed … Unauthorized)` on that CR (giantswarm/agent-platform#299). A kagent controller that knows the label reports `Accepted=True` (`DiscoveryDisabled`, empty inventory) instead; agents are unaffected either way — they resolve tools at run time with the propagated caller token. See docs/authentication.md, "Tool discovery by the kagent controller".

### Operator action

- **None.** The label is metadata on a CR the chart already owns; no pod rolls. The condition turns green once the installation runs a kagent controller with the opt-out (kagent-dev/kagent#2752; the `0.10.x` backport is kagent-dev/kagent#2753) — on a Giant Swarm management cluster that is the `giantswarm/kagent` wrapper picking up that upstream release under the meta chart's kagent range. Until then the condition stays as it was, and is expected.
- Do **not** add `headersFrom` with a controller credential to the muster server as a shortcut: the kagent runtime applies static headers after the propagated caller token, so every agent would act as that credential (docs/authentication.md explains).
- Installations that run muster **without** OAuth (`muster.muster.oauth.server.enabled: false`) get no label and keep controller-side discovery, which works anonymously there.

## \<current\> → \<next\> (self-management through the bundled Flux, on by default; the Helm CLI is day-0 only)

With the bundled engine on, the release now renders its own `OCIRepository` + `HelmRelease` and is adopted by its helm-controller (`gitops.self.enabled: auto` follows `components.flux.enabled`), a `ValidatingAdmissionPolicy` refuses `helm upgrade` / `helm rollback` from then on, and day-2 changes go through Secret `agent-platform-values`. See README "Self-management".

### Operator action

- **Giant Swarm management clusters: none.** The fleet runs with the engine off (`components.flux.enabled: false`), so `gitops.self.enabled: auto` resolves to off: no self objects, no hook, no policy, no identity. The fleet render is byte-identical to the previous release.
- **A Helm CLI installation with the engine on becomes self-managed on the `helm upgrade` to this version** — that upgrade is the last CLI upgrade it runs. What happens: the upgrade renders the self `HelmRelease` *suspended* (it does not exist yet), the admission policy and the values hook; after Helm applies and waits, the hook writes your `helm get values` into Secret `agent-platform-values` and starts the resumer, which resumes the `HelmRelease` once the release is `deployed`; helm-controller then adopts the release with one more revision (`helm history` shows it as `<version>+<oci digest>`) and follows `>=<version> <next major>.0.0` from `gitops.self.repository` (default `oci://gsoci.azurecr.io/charts/giantswarm`). From then on `helm upgrade` is refused with the reason in Helm's output and no revision written; change values by rewriting the Secret with your complete values file (README). **Requires Kubernetes ≥ 1.30** (the render refuses an older cluster). Pass your complete values file to that upgrade: what the hook writes into the Secret is exactly the upgrade's user-supplied values, and a partial `--set` would make them the whole of the release's values.
- **To opt out**, add `gitops: { self: { enabled: false } }` to the values file *before* that upgrade (and keep it there): the render is then the previous release's plus the two new pre-upgrade/pre-delete hooks (`<release>-self-stop-resumer`, `<release>-self-suspend`, no-ops without a self `HelmRelease`) and their namespaced identity `<release>-self`; the Helm CLI stays the day-2 tool. Installations that install **unreleased** charts (labs, the chart's own kind smoke) must set it: a self `HelmRelease` following the published range would replace the chart under test with the published one.
- **To hand a self-managed release back later**: `kubectl annotate namespace <ns> agent-platform.giantswarm.io/helm-cli=allow`, then `helm upgrade … --set gitops.self.enabled=false --force-conflicts` (once), keep the value in the values file. Without the annotation the upgrade is refused by the policy; with the annotation but the value still on, the render refuses (two writers on one release). Never `helm rollback` a self-managed release.
- **If the upgrade into this version fails** (`--wait` timeout), the self `HelmRelease` stays suspended and the policy is in force: either `helm uninstall --wait` and install again, or finish the bracket by hand — write the Secret and `kubectl -n <ns> patch helmrelease <release> --type merge -p '{"spec":{"suspend":false}}'`.
- `helm uninstall --wait` is unchanged for the operator: two more pre-delete hooks run first (weight -6 stops a resumer, -5 suspends the self `HelmRelease` and removes the values Secret); the uninstall still returns in under a minute on kind.
- Fallback should the admission policy ever be ruled out on a cluster (not shipped, documented for completeness): a pre-upgrade guard Job that refuses the CLI by the `managedFields` manager of the pending storage Secret (`Helm` = the CLI, `helm-controller` = the controller — Flux writes no labels there). It was measured to work but costs a `failed` revision and a controller re-assert per refused attempt, surfaces its reason only in the hook log, and is coupled to the controller's User-Agent; the policy replaced it.

## \<current\> → \<next\> (the chart brings its own Flux engine; `components.flux.enabled` defaults to `true`)

The meta-package gains the `flux-engine` subchart — the Flux Operator, one `FluxInstance` (source-controller + helm-controller under the multi-tenancy lockdown), the tenant identity `agent-platform-flux`, eleven CRDs in its `crds/` — switched by `components.flux.enabled`, **default `true`**, plus a render guard against a cluster that already runs Flux and pre-delete hooks for an ordered `helm uninstall`. With the engine on, every platform `HelmRelease` names `agent-platform-flux` (`gitops.serviceAccountName` default). See README "Installing".

### Operator action

- **Giant Swarm management clusters: none.** The fleet's `HelmRelease` carries `components.flux.enabled: false` since management-cluster-bases#721 (reconciled on every management cluster before this release shipped), and the render with that value is byte-identical to the previous release: no CRD, no operator, no hook, no `serviceAccountName`, the roster already said `flux: {enabled: false}`. The Flux CRDs' field managers on those clusters stay untouched (a disabled dependency's `crds/` are never collected).
- **Any other installation that runs its own Flux — through a `HelmRelease` or with the Helm CLI — MUST set `components.flux.enabled: false` before upgrading to this version.** Without it the render fails with `this cluster runs Flux; set components.flux.enabled=false or install the chart through it` (helm-controller marks the `HelmRelease` not Ready and retries; the Helm CLI refuses the upgrade before touching anything). The failure is the intended outcome: an engine next to a cluster's Flux would put a second, locked-down helm-controller on every `HelmRelease` in the cluster. Set the value and upgrade.
- **A Helm CLI installation on a cluster without Flux did not exist before this version** (the chart rendered Flux objects a Flux-less cluster could not accept), so there is no existing installation that gains the engine on `helm upgrade`. Should one ever turn the engine on for an existing release, `helm upgrade` would not install the subchart's `crds/` (Helm installs `crds/` on install only): apply them first — `helm show crds oci://gsoci.azurecr.io/charts/giantswarm/agent-platform --version <next> | kubectl apply --server-side -f -` — or install fresh. The common path is a fresh `helm install`.
- **Turning the engine off on an installation that runs it is refused** (`components.flux.enabled=false … the upgrade would delete the operator together with the FluxInstance it finalizes and hang`): uninstall the release instead — `helm uninstall --wait` tears it down in order — or delete the `FluxInstance` first.
- `gitops.namespace` cannot be combined with the engine (the tenant identity lives in the release namespace): the fleet's exempt-namespace layout goes with `components.flux.enabled: false`, a CLI installation leaves `gitops.namespace` empty.

## \<current\> → \<next\> (the kagent Namespace follows the kagent component)

The connectivity chart renders the `kagent` Namespace (`kagent.namespaceOverride`, when it differs from the release namespace) only while `components.kagent.enabled` is true.

### Operator action

- **None.** Where kagent is on, nothing changes. Where it is off, the connectivity upgrade deletes the empty, Helm-owned `kagent` namespace — on Giant Swarm management clusters it held nothing but the fleet's hand-written `kagent-flux` ServiceAccount and RoleBinding, which the fleet bases stopped applying before this release (the chart renders the identity itself where kagent runs). An installation that put its own objects into a `kagent` namespace on a cluster without kagent moves them out before upgrading, or turns kagent on.

## \<current\> → \<next\> (the standalone's wiring in the connectivity chart, behind the component toggles)

The connectivity chart renders, gated on `components.backstage`, `components.mcp-kubernetes`, `components.modelServing` (a new feature switch) and the kserve component toggles, what the agent-platform-standalone umbrella wired by hand: the Backstage app-config ConfigMap, route and config-reload hook; the mcp-kubernetes `MCPServer`; the KServe/vLLM model serving layer; the KServe controllers' network policies and guards. The seven values blocks of the extras now reach the connectivity release, the connectivity release `dependsOn` `muster`, and `backstage` `dependsOn` `agent-platform-connectivity`.

### Operator action

**No installation needs to act.**

- Giant Swarm management clusters: every toggle is off. The connectivity `HelmRelease` gets one Helm revision (its values gain the `backstage:`, `mcp-kubernetes:`, `cloudnative-pg:` and `kserve-*:` blocks and the `modelServing: {enabled: false}` roster line — the `modelServing:` block itself travels only while the switch is on — and `muster` in `dependsOn`); the objects it renders are byte-identical, so nothing changes on the cluster and no pod rolls.
- An installation moving from the standalone chart: the standalone's `components.backstage.*` and `components.mcp-kubernetes.*` wiring keys become `backstage.*` / `mcp-kubernetes.*`, `components.modelServing.*` becomes `components.modelServing.enabled` + `modelServing.*`, and `components.kserve.enabled` becomes `components.kserve-crd.enabled` + `components.kserve-resources.enabled` (`.llmisvc.enabled` → `kserve-llmisvc-crd` + `kserve-llmisvc-resources`). The full table is in the README, "Turning on the standalone's extras". The portal's installation name defaults to `agent-platform` (`backstage.installationName`), the standalone's release name; set it to your release name if it differed.
- `components.modelServing.enabled: true` without `components.kserve-crd` and `components.kserve-resources` on fails the render on a cluster that does not serve the `serving.kserve.io` APIs; turn the two on (they order themselves before the connectivity release) or set `modelServing.kserve.requireApi: false` for a KServe installed some other way. `modelServing.policies.enabled: true` with `kyvernoPolicies.enabled` resolving to `false` fails the render; the default `auto` follows Kyverno.
- `kagent.uiRoute.hostname` set while `kagent.oauth2-proxy.extraArgs.redirect-url` still derives from `global.domain` fails the render (the callback would land on the wrong host); set the redirect-url to the route's hostname.

## \<current\> → \<next\> (the chart renders the `kagent-flux` tenant identity)

The connectivity chart renders ServiceAccount `kagent-flux` and its RoleBinding to `cluster-admin` (namespace-scoped) in the kagent namespace whenever kagent is on, and one value — `kagent.fluxServiceAccountName` — names it into agent-manager (`flux.helmReleaseServiceAccount`, derived by the meta chart) and the portal (`agentPlatform.fluxServiceAccountName`). Six template fixes land with it (CHANGELOG, Fixed).

### Operator action

- **Giant Swarm management clusters: none.** The two objects already exist there, hand-written in the management-cluster bases with the same spec. helm-controller takes ownership of them on the upgrade (its default since 1.3) and both writers — the chart and the bases' kustomize-controller — set the same fields, so nothing changes on the cluster and no pod rolls. The hand-written copy is removed from the bases in a follow-up; until then both own the objects without conflict.
- Installations that set `agent-manager.flux.helmReleaseServiceAccount` themselves: drop it, or keep it equal to `kagent.fluxServiceAccountName`. A different value fails the render, naming the key. To rename the identity, set `kagent.fluxServiceAccountName` only.
- `ingress.mode: muster-direct` now fails the render when `kagent.controllerRoute.enabled`, `klausGateway.agentgatewayRoute.enabled`, or agent-platform-mcps' `agentgateway.enabled` with `mcpServers` set is on: those render agentgateway.dev objects a cluster without the agentgateway component cannot apply. Every management cluster runs `agentgateway-muster`; an installation that hits the guard turns the knob off or moves to an agentgateway-* mode.
- A leftover legacy toggle (`kagent.enabled`, `klausGateway.enabled`, …) now fails the render whatever its value, also `true` under a component that is on. Move it to `components.<name>.enabled` (see the section on component toggles below).

## \<current\> → \<next\> (cluster-shape knobs default to `auto`)

`kyvernoPolicies.enabled`, `networkPolicy.flavor`, `global.observability.metrics.serviceMonitor.enabled`, `dicebear.route.enabled` and `agentSandbox.podSecurity.enabled` default to `auto` (they were `true` / `cilium`): the object renders when its API group is served on the cluster (`kyverno.io/v1`, `cilium.io/v2`, `monitoring.coreos.com/v1`, `gateway.envoyproxy.io/v1alpha1`; the pod-security policy follows the resolved Kyverno answer). The meta chart detects once and resolves the knobs — and the component copies left at `auto` (muster's flavor and monitors, valkey's Cilium policy and PodMonitor, kagent's OTel exporters, oauth2-proxy monitor and OTLP header) — before it inlines a component's values.

### Operator action

**No installation needs to act.**

- A management cluster serves every one of those groups, so the render is byte-identical to the previous release: no object changes, no pod rolls.
- A cluster without them (kind, a plain cloud cluster) now renders the vanilla shape from the same chart — Kubernetes `NetworkPolicy` instead of `CiliumNetworkPolicy`, no `kyverno.io` object, no monitor, no avatar route — without a values file that describes the cluster. Values that set those knobs to `false` / `kubernetes` by hand keep working and can be dropped.
- An explicit value keeps winning over detection, on a knob (`networkPolicy.flavor: kubernetes` with Cilium present renders the kubernetes flavor everywhere) and on a component copy (`muster.networkPolicy.flavor: cilium` pins muster alone). `agentSandbox.podSecurity.enabled: true` together with `kyvernoPolicies.enabled: false` still fails the render, as before.
- `helm template` without `--api-versions` renders the vanilla shape. Pass the groups (`--api-versions kyverno.io/v1 --api-versions cilium.io/v2 --api-versions monitoring.coreos.com/v1 --api-versions gateway.networking.k8s.io/v1 --api-versions gateway.envoyproxy.io/v1alpha1`) to render the fleet shape offline; `helm install --dry-run=server` and helm-controller read the live cluster.

## \<current\> → \<next\> (the Argo CD render engine is removed; Flux is the only engine)

`templates/components.yaml` renders a Flux `OCIRepository` + `HelmRelease` per component and nothing else. The `gitops.engine: argo` branch — an Argo CD `Application` per component, ordered by `argocd.argoproj.io/sync-wave`, with `gitops.argo.project` / `gitops.argo.server` as its destination — is gone, and so are the two `gitops.argo.*` keys. It was never verified against a running Argo CD, no installation selected it, and the platform cannot run on Argo CD alone: agents are Flux objects on every path (the Backstage agent create flow and agent-manager write an `OCIRepository` + `HelmRelease` per agent). `gitops.engine` stays a key and accepts `flux` only (`enum: [flux]` in the schema, a template guard behind it).

### Operator action

- **Flux installations (every installation today): none.** The Flux render is byte-identical to the previous release; `gitops.engine: flux` set explicitly keeps rendering exactly the default.
- A values file that sets `gitops.engine: argo` fails the render — the schema first (`gitops.engine` must be `flux`), the template guard behind it with `gitops.engine=argo is not supported; flux is the only engine`. One that sets `gitops.argo.project` or `gitops.argo.server` fails the schema (`gitops` allows no additional property `argo`). Install Flux on the target (the cluster's own Flux, or the Flux Operator) and drop the keys. A non-GitOps install is not this chart's job; should one ever be needed, it is a plan of its own.

## \<current\> → \<next\> (the standalone chart's extras join `components.*`, off by default)

Backstage, mcp-kubernetes, the CloudNativePG operator and the four KServe charts are roster entries of this chart now (`components.backstage`, `components.mcp-kubernetes`, `components.cloudnative-pg`, `components.kserve-crd`, `components.kserve-resources`, `components.kserve-llmisvc-crd`, `components.kserve-llmisvc-resources`), all `enabled: false`, with their values in the new top-level blocks of the same names.

### Operator action

**No installation needs to act.** The default render adds nothing but seven `<name>: {enabled: false}` entries to the component roster inside the `agent-platform-connectivity` `HelmRelease`'s values, so that release gets one Helm revision with unchanged objects; no pod rolls. A management cluster keeps all seven off — it runs each of them as its own app. A BOM-pinned installation has nothing to pin unless it turns one on; `examples/customer-bom.yaml` carries the pins. An installation that turns Backstage or mcp-kubernetes on sets `global.domain` and `global.identity` first (README "Backstage, mcp-kubernetes, CloudNativePG and KServe").

## \<current\> → \<next\> (kagent moves to the flattened 0.2.x chart)

The `kagent` chart 0.2.0 flattened the upstream chart onto its chart root: upstream keys moved from `kagent.*` to the top level. The meta-package no longer nests the forwarded block, drops its own keys from it (`omitKeys`), and tracks the `0.2.x` range.

The top-level `kagent:` values block of THIS chart does not change. It stays flat, as it always was, and the connectivity chart keeps reading `kagent.namespaceOverride`, `kagent.controllerRoute`, `kagent.uiRoute`, `kagent.modelConfigs`, `kagent.remoteMcpServers` and `kagent.serviceMonitor` from it.

### Operator action

- None, if you set only keys inside the top-level `kagent:` block (the fleet default through `shared-configs`). The upgrade is in place: no resource is renamed. The kagent controller and UI Deployments roll once, because `helm.sh/chart`, `app.kubernetes.io/version` and the new `application.giantswarm.io/team` label change on every kagent resource and the pod annotations that hash them change with them.
- Pin `components.kagent.versionRange` to a `0.2.x` version if you pin ranges through a BOM. A `0.1.x` pin with this wiring installs the old chart with un-nested values, and it ignores them.
- `kagent.querydoc` is gone from the values: upstream 0.10.0 ships no querydoc subchart and the flattened chart's schema rejects the key. No installation set it.

## \<current\> → \<next\> (toolset presets; the muster range floors at 5.12.0)

The muster values gain `muster.muster.toolsetPresets` with the platform's two presets, `infrastructure` and `agent-platform`, selecting by the tool-group label (`agent-platform.giantswarm.io/tool-group`) the platform charts stamp on their `MCPServer` CRs. Agents refer to them as `preset:infrastructure` / `preset:agent-platform` in their `toolset`. muster reads the presets at startup, so the muster pod rolls once. See [docs/toolset-presets.md](./docs/toolset-presets.md).

`components.muster.versionRange` moves from `5.x` to `>=5.12.0 <6.0.0`: the `label:` rule exists from muster 5.12.0, and an older muster refuses to start on a preset that uses it. The floor makes the OCIRepository resolve a chart that has the rule before the HelmRelease applies the values that need it.

### Operator action

- **Wide-range installations (the default): none.** Flux resolves the range, the muster release rolls to ≥ 5.12.0 first, then applies the presets.
- **BOM-pinned installations:** pin `components.muster.versionRange` to `5.12.0` or later before or with this upgrade. A pin below 5.12.0 fails the muster pod's start with `toolsetPresets: … unknown rule "label"`. `examples/customer-bom.yaml` carries the current dogfooding snapshot. For the presets to resolve to anything, the label has to be on the CRs: agent-platform-mcps ≥ 0.9.0, agent-manager ≥ 0.3.0, model-manager ≥ 0.18.0; an older chart leaves the preset empty, not broken.
- **Installations that already defined their own `toolsetPresets`:** Helm merges the map — yours stay, the two shipped ones join. If you named one `infrastructure` or `agent-platform`, your definition wins over the shipped one; if you named one `read-only`, `none` or `full`, the render now fails naming it (muster would refuse to start on it either way).

## \<current\> → \<next\> (component toggles move into `components.<name>.enabled`)

A component's on/off switch is now `components.<name>.enabled`, and nothing else. The six per-chart toggles are removed.

`components.<name>.enabled` already existed and already won over the old `enabledFrom` indirection, so a component could be turned off two ways, and the connectivity chart only saw one of them. `components.agentgateway.enabled: false` together with `agentgateway.enabled: true` gave a cluster with no agentgateway release, an agentgateway ListenerSet ClusterRole for a controller that was never installed, and an ingress-mode guard that still believed the controller was there. Both charts now read `components.<name>.enabled`, the meta chart forwards its answers under that same key, and `make verify-meta` fails if the two ever disagree again.

### Operator action

Move each key you set. `<name>` is the `components:` key, which is the chart name, not the values-block name:

| Before | After |
|---|---|
| `agentgateway.enabled` | `components.agentgateway.enabled` |
| `valkey.enabled` | `components.valkey.enabled` |
| `mcps.enabled` | `components.agent-platform-mcps.enabled` |
| `kagent.enabled` | `components.kagent.enabled` |
| `klausGateway.enabled` | `components.klaus-gateway.enabled` |
| `agentSandbox.enabled` | `components.agent-sandbox.enabled` |

Move them **before** you upgrade. A leftover key fails the render with the message above, in both charts, and names the key to move. It is a hard failure on purpose: those value blocks accept unknown keys, so an ignored `enabled` would silently turn the component **off**, not on.

The `mcps:` block held nothing but its toggle and is removed. The chart's own values stay under `agent-platform-mcps:`.

Values that stay where they are: everything else in those blocks, including `agentSandbox.podSecurity.*`, `kagent.uiRoute.*`, `kagent.controllerRoute.*`, `klausGateway.a2a.*` and `klausGateway.obo.*`. Only the `enabled` key moves.

If you install `agent-platform-connectivity` on its own, without the meta chart, set the same `components.<name>.enabled` keys on it. Under the meta chart they are forwarded for you, and anything you set on the child release is overwritten.

## \<current\> → \<next\> (agentgateway moves to the flattened 2.x chart)

The `agentgateway` chart 2.0.0 flattened the upstream controller chart onto its chart root: upstream keys moved from `agentgateway.*` to the top level. The meta-package no longer nests the forwarded block, and it tracks the `2.x` range.

The top-level `agentgateway:` values block of THIS chart stays flat, as it always was, and the connectivity chart keeps reading `agentgateway.proxy.image` from it. The `enabled` toggle moves out of it in the same release — see the section below.

### Operator action

- Move `agentgateway.enabled` to `components.agentgateway.enabled` (see below). Otherwise the upgrade is in place: no resource is renamed, and the rendered output is unchanged apart from three non-selector labels.
- Pin `components.agentgateway.versionRange` to a `2.x` version if you pin ranges through a BOM. A `1.x` pin with this wiring installs the old chart with un-nested values, and its schema rejects them.
- `application.giantswarm.io/team` is new on every resource the agentgateway chart renders. It used to be a pod annotation only.

## \<current\> → \<next\> (the `agentic-platform-mcps` values key is removed)

The transition fallback from the chart rename is gone. Overrides under `agentic-platform-mcps` are no longer merged over `agent-platform-mcps`; both `values.schema.json` files reject the key.

### Operator action

- Move any remaining overrides from `agentic-platform-mcps:` to `agent-platform-mcps:` **before** upgrading. A leftover key fails the HelmRelease schema check, so the upgrade stops rather than dropping the values silently.

## 2.5.4 → 2.6.0 (chart renamed agentic-platform → agent-platform)

The product is now consistently named **Giant Swarm Agent Platform**. The charts follow: `agentic-platform` → `agent-platform`, `agentic-platform-connectivity` → `agent-platform-connectivity`, and the separately released `agentic-platform-mcps` → `agent-platform-mcps` (first new-name release 0.7.0). New OCI paths: `oci://gsoci.azurecr.io/charts/giantswarm/agent-platform{,-connectivity}`. Old-name releases stay in the catalog but receive no further versions.

### Operator action

- Point your `OCIRepository`/`HelmRelease` (or Argo `Application`) at the new chart name and OCI URL. Helm and Flux treat the renamed release as **uninstall + install**, not an in-place upgrade, plan a maintenance window and coordinate the release name, target namespace, and values source in one change.
- Rename the mcps values block `agentic-platform-mcps:` → `agent-platform-mcps:`. The old key is rejected as of the release above.
- The default namespace baked into `agent-platform-mcps.muster.musterUrl` and `kagent.a2a.url` is now `agent-platform`. If you deploy to a different namespace you already override these; update the values if you follow the namespace rename.
- kagent derives agent IDs from the namespace (`agentic_platform__NS__…` → `agent_platform__NS__…`). Renaming the namespace changes every agent ID and orphans existing kagent sessions, external references to old agent IDs (saved links, integrations) must be updated.
- If `postgres.clusterName` is unset, the rendered default changes from `agentic-platform-pg` to `agent-platform-pg`; a fresh namespace means a fresh Postgres cluster regardless, back up and restore data you need to keep.

## \<current\> → \<next\> (retire the agentic-platform-crds bundle — app-owned CRDs everywhere)

The standalone **`agentic-platform-crds` bundle chart is retired**. The three components that still rode it — `agentgateway`, `kagent`, `agent-sandbox` — now own their CRDs in their own chart's `crds/` dir (joining `muster`, which moved earlier). The `agentic-platform-crds` component is removed from the meta-package; its `OCIRepository` + `HelmRelease` are no longer rendered.

### What changed

- `components.agentic-platform-crds` is removed from `agentic-platform` values.
- `agentgateway`, `kagent`, `agent-sandbox` drop `dependsOn: [agentic-platform-crds]` (they already set `crds: CreateReplace` and own their CRDs as of release A).
- The CR consumers repoint to the CRD-owning **components**:
  - `agentic-platform-mcps`: `dependsOn: [muster, agentgateway]` (was `[muster, agentic-platform-crds]`).
  - `agentic-platform-connectivity`: `dependsOn: [agentgateway, kagent]` (was `[agentic-platform-crds]`).
- The meta-package now **drops a `dependsOn` reference to a component that is toggled off** at render time, so the always-on connectivity release does not block on `agentgateway`/`kagent` in `muster-direct` deployments where they are disabled.
- The `agentic-platform-crds` chart, its CircleCI build/test/push jobs, and the now-dead Renovate helmv3 lockstep rules are deleted.

### Operator action: none (non-destructive automatic handoff)

Release A already overwrote the live agentgateway / kagent / kmcp CRDs with the wrapper charts' `helm.sh/resource-policy: keep` copies (agent-sandbox + muster CRDs already carried `keep`). Because every live CRD now carries `keep`, Flux pruning the retired `agentic-platform-crds` `HelmRelease` (Helm uninstall) does **not** delete the CRDs — the prune is blocked by `keep`, and no `agentgateway.dev` / `kagent.dev` / `agents.x-k8s.io` CR cascade occurs. The component releases continue to own and upgrade the CRDs via `CreateReplace`.

**Prerequisite gate:** confirm the live CRDs carry `keep` before this release rolls out (release A must be applied and reconciled first):

```bash
for crd in $(kubectl get crd -o name | grep -E 'agentgateway\.dev$|kagent\.dev$|kmcp\.dev$|agents\.x-k8s\.io$'); do
  kubectl get "$crd" -o jsonpath='{.metadata.name}{"\t"}{.metadata.annotations.helm\.sh/resource-policy}{"\n"}'
done   # every row must print "keep"
```

Verify afterwards (CRDs survived, CRs intact, the bundle release is gone):

```bash
kubectl get crd | grep -E 'agentgateway\.dev|kagent\.dev|kmcp\.dev|agents\.x-k8s\.io'
kubectl get helmrelease -A | grep agentic-platform-crds   # expect: no rows
```

## \<current\> → \<next\> (muster app-owned CRDs)

muster's CRDs (`MCPServer` / `Workflow`) move from the `agentic-platform-crds`
bundle into muster's own app chart (app-owned CRDs). The `muster` component now
sets `crds: CreateReplace` and no longer `dependsOn` the bundle; `agentic-platform-crds`
drops its `muster-crds` dependency (it keeps agentgateway / kagent / agent-sandbox CRDs).

### What changed

- `agentic-platform-crds` no longer ships `mcpservers` / `workflows.muster.giantswarm.io`.
- The `agentic-platform` `muster` component renders `spec.install.crds: CreateReplace`
  and `spec.upgrade.crds: CreateReplace`, so muster's release applies and upgrades
  its own CRDs (from the muster chart's `crds/` dir) atomically with the app.
- `agentic-platform-mcps` now `dependsOn: [muster, agentic-platform-crds]` (its
  `MCPServer` CRs need the muster-owned CRD; its agentgateway CRs need the bundle).

### Operator action: none (non-destructive automatic handoff)

The live muster CRDs carry `helm.sh/resource-policy: keep` (injected by the prior
bundle handoff), so dropping the `muster-crds` dependency does **not** delete them —
Helm's prune is blocked by `keep`, and no `MCPServer` / `Workflow` CR cascade occurs.
On the next reconcile the muster release applies the (identical-content) CRDs via
`CreateReplace` and owns their upgrades thereafter. Verify afterwards:

```bash
kubectl get crd mcpservers.muster.giantswarm.io workflows.muster.giantswarm.io
helm get manifest <muster-release> -n <ns> | grep -c 'kind: CustomResourceDefinition'  # CRDs now ride muster
```

Prerequisite: a muster app chart version that ships its CRDs in `crds/` (resolved by
the `muster` component's `versionRange`).

## 0.2.0 → \<next\> (two-chart CRD split)

CRDs are no longer bundled in `agentic-platform`. They now ship in the companion **`agentic-platform-crds`** chart, which must be installed (and Established) **before** `agentic-platform`. There are now **two releases** from this repo, in order.

### What changed

- The `agentgateway-crds` sub-chart dependency is **removed** from `agentic-platform`. (`agentgateway-crds.enabled` in your values is now a no-op — drop it.)
- `muster.crds.install` is set to `false` by the umbrella, so the bundled `muster` sub-chart renders no CRDs.
- The five CRDs (3 × `agentgateway.dev`, 2 × `muster.giantswarm.io`) are provided by `agentic-platform-crds`.
- `helm template agentic-platform` now emits **zero** `CustomResourceDefinition` objects (CI guards this).

### Install ordering

```bash
helm upgrade --install agentic-platform-crds \
  oci://gsoci.azurecr.io/charts/giantswarm/agentic-platform-crds \
  --version <crds-chart-version> -n muster --create-namespace

kubectl wait --for=condition=Established \
  crd/agentgatewayparameters.agentgateway.dev \
  crd/mcpservers.muster.giantswarm.io

helm upgrade --install agentic-platform \
  oci://gsoci.azurecr.io/charts/giantswarm/agentic-platform \
  --version <chart-version> -n muster -f values.yaml
```

Flux users: add `dependsOn: [{ name: agentic-platform-crds }]` to the `agentic-platform` HelmRelease (see README).

### One-time CRD ownership handoff (required)

The `0.2.0` `agentic-platform` release **owned** the agentgateway and muster CRDs (Helm metadata `meta.helm.sh/release-name=<your-platform-release>`). The new `agentic-platform-crds` release will refuse to adopt CRDs owned by a different release. Re-annotate the existing CRDs so the CRDs release takes ownership and they survive future platform uninstalls. Run this **before** installing `agentic-platform-crds`:

```bash
# Replace `muster` with the namespace your agentic-platform-crds release installs into.
for crd in $(kubectl get crd -o name | grep -E 'agentgateway\.dev$|muster\.giantswarm\.io$'); do
  kubectl annotate "$crd" \
    meta.helm.sh/release-name=agentic-platform-crds \
    meta.helm.sh/release-namespace=muster --overwrite
  kubectl label "$crd" app.kubernetes.io/managed-by=Helm --overwrite
done
```

After the handoff, the muster CRDs become `helm.sh/resource-policy: keep`-protected via `agentic-platform-crds`. The agentgateway CRDs remain unprotected (upstream gap — see README "CRD lifecycle"); uninstalling `agentic-platform-crds` still deletes them and cascades to all agentgateway CRs.

### muster / muster-crds version alignment

`agentic-platform-crds` pins `muster-crds`; `agentic-platform` pins `muster`. Keep the two muster versions aligned so the CRD schemas match the controller. An identical-content `muster-crds` bump is a no-op upgrade.

## 0.0.0 → 0.1.0 (first stable release — pending)

### OTel defaults added for agentgateway data plane

`gateway.parameters.dataPlaneEnv` now defaults to:

```yaml
- name: OTEL_EXPORTER_OTLP_ENDPOINT
  value: http://otlp-gateway.kube-system.svc:4317
- name: OTEL_EXPORTER_OTLP_PROTOCOL
  value: grpc
```

This requires an `otlp-gateway` Service in `kube-system` (provided by the Giant Swarm observability platform). On clusters without it, the agentgateway data-plane logs connection errors to the exporter but starts normally. Disable with:

```yaml
gateway:
  parameters:
    dataPlaneEnv: []
```

### Bundled Valkey + OAuth server are ON by default

`valkey.enabled` and `muster.muster.oauth.server.enabled` both default to `true`. Operators must supply per-cluster fields up-front or the muster sub-chart's fail-guards reject install:

| Field | Why |
|---|---|
| `muster.muster.oauth.server.baseUrl` | OAuth issuer URL (HTTPS, public muster hostname). |
| `muster.muster.oauth.server.dex.issuerUrl` | Dex issuer URL on this cluster. |
| `muster.muster.oauth.server.dex.clientId` | OAuth client pre-registered in Dex. |
| `muster.muster.oauth.server.existingSecret` | Secret carrying `dex-client-secret`, `registration-token`, `oauth-encryption-key`, `valkey-password`. |
| `valkey.valkey.auth.usersExistingSecret` | Same Secret (key `valkey-password`) — drives ACL auth on the bundled Valkey. Conventionally the same name as the muster OAuth Secret. |

For dev installs that don't need OAuth: set `muster.muster.oauth.server.enabled: false`, `muster.muster.oauth.server.storage.type: memory`, and (optionally) `valkey.enabled: false`.

### muster 0.1.193 → 0.1.197

`muster.ciliumNetworkPolicy.*` is removed. Migrate:

```yaml
muster:
  networkPolicy:
    enabled: true            # was: ciliumNetworkPolicy.enabled
    flavor: cilium           # new — mirrors umbrella's networkPolicy.flavor
    cilium:
      allowClusterIngress: true  # was: ciliumNetworkPolicy.allowClusterIngress
```

The muster sub-chart now also ships a `kubernetes` flavor (vanilla `networking.k8s.io/v1 NetworkPolicy`) with the same CIDR replacements as the umbrella (`apiServerCIDR`, `clusterCIDR`, `worldExcludedCIDRs`). Muster's CiliumNetworkPolicy egress now covers the agentgateway data-plane on 8080 in the release namespace (upstream-proxy path) in addition to the existing Valkey egress on 6379.

### agentgateway-crds is a cluster prerequisite

Install `agentgateway-crds` before the agentic-platform release. Upstream `agentgateway` ships the controller and CRDs as separate charts at `oci://cr.agentgateway.dev/charts/` — we have no choice but to install both. Muster's CRDs continue to ship inside the umbrella via the muster sub-chart's `templates/crds.yaml`.

```
helm install agentgateway-crds \
  oci://cr.agentgateway.dev/charts/agentgateway-crds --version v1.2.1 \
  -n muster --create-namespace
```

#### Adopting pre-existing agentgateway CRDs

If a previous install applied agentgateway CRDs without Helm metadata, the new `agentgateway-crds` release refuses to take ownership. One-time adoption:

```bash
for crd in $(kubectl get crd -o name | grep -E 'agentgateway\.dev$'); do
  kubectl annotate "$crd" \
    meta.helm.sh/release-name=agentgateway-crds \
    meta.helm.sh/release-namespace=muster --overwrite
  kubectl label "$crd" app.kubernetes.io/managed-by=Helm --overwrite
done
```

### Public HTTPRoute is now operator-mandated

`muster.gatewayAPI.httpRoute.parentRefs` and `.hostnames` no longer default to the umbrella's internal `agentgateway` Gateway — that Gateway is for the data plane and is not exposed publicly. The muster sub-chart's fail-guard rejects install until both fields are set:

```yaml
muster:
  gatewayAPI:
    enabled: true
    httpRoute:
      parentRefs:
        - name: giantswarm-default
          namespace: envoy-gateway-system
          group: gateway.networking.k8s.io
          kind: Gateway
      hostnames:
        - muster.<cluster>.<base-domain>
```

### Data-plane Service forced to ClusterIP

The agentgateway controller hardcodes the data-plane Service to `type: LoadBalancer`. The umbrella overlays `spec.service.spec.type: ClusterIP` via `AgentgatewayParameters` so the data plane stays internal — envoy-gateway-system fronts public traffic. Override with `gateway.parameters.serviceType: LoadBalancer` if running on a cluster without a front Gateway.

### NetworkPolicy flavors

`networkPolicy.flavor` now accepts `cilium` (default) or `kubernetes`. The previous `none` value is removed — opt out via `networkPolicy.enabled: false`. The `kubernetes` flavor renders vanilla `networking.k8s.io/v1 NetworkPolicy` but is best-effort: no entity selectors (`cluster`, `world`, `kube-apiserver` become CIDR ranges via `networkPolicy.kubernetes.{apiServerCIDR,worldExcludedCIDRs}`), no FQDN egress (`additionalEgressFQDNs` is ignored).

**Cross-subchart flavor switch.** Muster 0.1.197 ships the same `networkPolicy.{enabled,flavor,cilium.*,kubernetes.*}` shape as the umbrella, so the flavor switch is consistent across both. When selecting the `kubernetes` flavor (or running on a non-Cilium cluster), set:

```yaml
networkPolicy:
  flavor: kubernetes
muster:
  networkPolicy:
    flavor: kubernetes
valkey:
  ciliumNetworkPolicy:
    enabled: false   # giantswarm/valkey-app has no kubernetes-flavor CNP yet
```

Previous `muster.ciliumNetworkPolicy.{enabled,allowClusterIngress}` keys are gone — migrate to `muster.networkPolicy.{enabled,flavor,cilium.allowClusterIngress}`.

### Controller CiliumNetworkPolicy added

The umbrella now ships a separate policy for the agentgateway **controller pod** in addition to the data-plane pod. Previously the controller was unprotected (upstream agentgateway chart ships no policies). Data-plane selector switched to the Gateway-API standard label `gateway.networking.k8s.io/gateway-name=<gateway.name>`; controller selector matches the controller's `app.kubernetes.io/instance=<release>` triple.

### Bundled Valkey — giantswarm/valkey-app, ACL auth, default-on for muster

`valkey.enabled: true` now bundles [giantswarm/valkey-app](https://github.com/giantswarm/valkey-app) (wraps upstream `valkey-io/valkey-helm`) instead of `bitnami/valkey`. Differences operators must adopt:

- **Service name.** Writable endpoint is `muster-valkey.<namespace>.svc:6379` (single Deployment + Service — no primary/replica split, no `-primary` suffix).
- **Default muster wiring.** `muster.muster.oauth.server.storage.type` defaults to `valkey` and `storage.valkey.url` defaults to `muster-valkey:6379` at the umbrella level. Enabling OAuth + the bundled valkey requires no further override. Set `storage.type: memory` for dev, or override the `url:` for an out-of-band Valkey.
- **Auth model.** ACL-based, not flat-password. The bundled chart provisions a `default` user with `~* &* +@all` and reads the cleartext password from the `valkey-password` key of `valkey.valkey.auth.usersExistingSecret`. Muster sends `AUTH <password>` against the default user — standard backwards-compatible form.
- **Values shape.** Wrapper exposes upstream values under `valkey.valkey.*`:

  | Old (bitnami) | New (valkey-app) |
  |---|---|
  | `valkey.fullnameOverride: muster-valkey` | `valkey.valkey.fullnameOverride: muster-valkey` |
  | `valkey.image.tag: "9.0.4"` | `valkey.valkey.image.tag` (defaults to chart appVersion 8.1.4) |
  | `valkey.auth.existingSecret: <name>` | `valkey.valkey.auth.usersExistingSecret: <name>` |
  | `valkey.primary.persistence.{enabled,size}` | `valkey.valkey.dataStorage.{enabled,requestedSize}` |
  | `valkey.primary.resources` | `valkey.valkey.resources` |

- **Migration from bitnami.** Re-pointing `storage.valkey.url` from `muster-valkey-primary.<ns>.svc:6379` to `muster-valkey.<ns>.svc:6379` is sufficient at the URL layer; the previous bitnami StatefulSet's PVC is not consumed by the new Deployment-backed PVC (different name). Treat session storage as ephemeral when cutting over.

### `bootstrap.oauth.*` removed

The Helm `lookup`-based OAuth bootstrap Secret has been removed. Three Secret-injection paths remain: inline values, `existingSecret`, and the new umbrella-level `extraObjects: []`. See README "OAuth secrets".

### `extraObjects` added

New top-level umbrella key. Each entry is rendered through `tpl` and emitted alongside the chart. Useful for shipping the muster OAuth Secret manifest in the same Helm release.

### `gateway.parameters.dataPlane{Env,Volumes,VolumeMounts}` (unchanged from earlier draft)

Strategic-merge knobs on the AgentgatewayParameters template. Use when pushing OTel env vars or mounting cert-manager-issued CA bundles for `controller.xds.mode: tls` into the dynamically-rendered data-plane container.

## Template

```
## <previous-version> → <new-version>

### <Short title of breaking change>

<What changed, why, what operators must do. Always cite the value /
template / file involved so reviewers can grep for the change.>
```
