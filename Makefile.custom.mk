# Custom targets, auto-included by the root Makefile's `include Makefile.*.mk`.
# Lives outside the devctl-generated Makefile.gen.app.mk so it survives
# regeneration. DO NOT move these targets into the generated file.

##@ Custom

CHART_DIR ?= helm/agent-platform
# The helm binary every recipe calls, so HELM=<path> reaches each render.
HELM ?= helm
# The committed renders of tests/golden/ are produced and checked with the helm CI
# pins (tests/verify-target.py refuses another minor and says why). golden-update
# and verify-target render them with GOLDEN_HELM: HELM when it is that version
# (CI installs it on PATH), else the pinned binary `make pinned-helm` fetches into
# .bin/ once. A HELM passed on the command line or in the environment is used as
# given. Recursive (=), so `helm version` runs only when such a recipe does.
HELM_PINNED_VERSION ?= v3.17.3
HELM_PLATFORM = $(shell uname -s | tr A-Z a-z)-$(shell uname -m | sed 's/x86_64/amd64/;s/aarch64/arm64/')
HELM_PINNED_DIR = .bin/helm-$(HELM_PINNED_VERSION)
HELM_PINNED = $(CURDIR)/$(HELM_PINNED_DIR)/$(HELM_PLATFORM)/helm
HELM_VERSION = $(shell $(HELM) version --short 2>/dev/null)
GOLDEN_HELM = $(if $(filter file override,$(origin HELM)),$(if $(filter $(HELM_PINNED_VERSION)+%,$(HELM_VERSION)),$(HELM),$(HELM_PINNED)),$(HELM))
CONNECTIVITY_DIR ?= helm/agent-platform-connectivity
# Charts a branch pins ahead of their release (tests/localcharts.py):
# VERIFY_LOCAL_CHARTS=<host:port> names the local registry `make local-charts`
# fills, and every helm call runs through tests/helm-local-charts (`helm` first
# on PATH, HELM named so), which fetches a version only that registry holds from
# it and otherwise runs the helm the call would have run. The release checks
# refuse it.
ifneq ($(VERIFY_LOCAL_CHARTS),)
export VERIFY_LOCAL_CHARTS
# A recursive make (tests/run-verify.py) inherits the wrapper first on PATH, so
# it keeps the real helm its parent found instead of finding the wrapper.
ifeq ($(origin VERIFY_REAL_HELM),undefined)
export VERIFY_REAL_HELM := $(shell command -v $(HELM))
endif
ifeq ($(filter $(CURDIR)/tests/local-charts-bin,$(subst :, ,$(PATH))),)
export PATH := $(CURDIR)/tests/local-charts-bin:$(PATH)
endif
override HELM := helm
endif
# The component floors and ranges, read from the one place they are declared:
# components.<name>.versionRange in the meta chart's values.yaml. A recipe asks
# here instead of naming a version, so a floor move is one edit plus
# `make golden-update` (tests/floors.py).
FLOORS = python3 tests/floors.py --chart $(CHART_DIR)
# Where the verify recipes write their scratch renders: TMPDIR when the
# environment sets one (a sandbox can allow writes there only), /tmp otherwise.
# A write that fails would leave cat and grep reading an earlier run's file.
# A /tmp path inside an expected text (what a rendered hook script writes)
# stays /tmp: it is chart content, not a scratch file of the recipe.
VERIFY_TMP := $(patsubst %/,%,$(or $(TMPDIR),/tmp))

# The API groups a Giant Swarm management cluster serves and the cluster-shape
# knobs detect (kyvernoPolicies.enabled, networkPolicy.flavor,
# global.observability.metrics.serviceMonitor.enabled, dicebear.route.enabled,
# agentSandbox.podSecurity.enabled, kyvernoPolicyExceptions.cel.enabled default
# to `auto`): Kyverno (both its ClusterPolicy and its CEL API), Cilium,
# prometheus-operator, Gateway API, Envoy Gateway. `helm template` alone serves
# Helm's built-in set, i.e. renders the vanilla shape; the assertions below that
# expect the fleet shape pass these. verify-auto covers the resolution itself.
FLEET_APIS := --api-versions kyverno.io/v1 --api-versions policies.kyverno.io/v1 --api-versions policies.kyverno.io/v1/PolicyException --api-versions cilium.io/v2 --api-versions monitoring.coreos.com/v1 --api-versions gateway.networking.k8s.io/v1 --api-versions gateway.envoyproxy.io/v1alpha1 --api-versions autoscaling.k8s.io/v1
# parentRefs[0].name satisfies the ingress guard so a single guard is
# isolated under test, and the fleet's API groups are served so the fleet shape
# renders. Neither chart has subcharts anymore, so no `helm dependency build`
# and no subchart-fail quieting is needed.
# kagent.harness.snapshotLocation is required with kagent on (the meta chart's
# agent-platform.validateSubstrate); set on every render so a target can turn
# kagent on without repeating it. The connectivity chart (and GOLDEN_REF's)
# accepts the key in its open kagent block.
# NO_DATA_PLANE is a release without muster (a serving or runtime slice): it has
# no ingress topology, so no agentgateway data plane, the shape the "nothing
# without a data plane" assertions render.
NO_DATA_PLANE := --set components.muster.enabled=false --set components.agentgateway.enabled=false
# The installation's Dex beside kagent: the kagent controller (the kagent-extensions
# binary) identifies people by its tokens.
KAGENT_IDENTITY := --set global.identity.issuerUrl=https://dex.ci.example.com --set global.identity.clientId=agent-platform
VM := --set ingress.parentRefs[0].name=x --set kagent.harness.snapshotLocation=s3://ci-agent-snapshots/agents --set kagent.database.postgres.urlFile=/etc/kagent-db/uri --set kagent.database.postgres.readWriteConnectionStringSecretRef.name=kagent-db --set substrate.postgres.readWriteConnectionStringSecretRef.name=substrate-db $(FLEET_APIS)
# Agent Substrate on, as the meta chart forwards it (the two Substrate entries
# follow components.kagent there; the connectivity chart reads the roster).
SUBSTRATE_ON := --set components.substrate.enabled=true --set components.substrate-crds.enabled=true

# The components that own a kyverno.io object: agentSandbox's pod-security
# ClusterPolicy is the one left with kagent on and Substrate off — kagent owns
# no ClusterPolicy since kagent API v2 (agents run as Substrate actors, so no
# Agent CR, per-agent Deployment or config Secret is left to mutate) and no
# PolicyException either (the v1alpha2 agent Deployments' seccomp exception went
# with them; its successor is Substrate's substrate-workers). With Agent
# Substrate on, its six PolicyExceptions join, each with its policies.kyverno.io/v1
# sibling (verify-kyverno holds their rule lists to the workloads).
KYVERNO_ALL := $(VM) --set components.kagent.enabled=true --set components.agent-sandbox.enabled=true
# The golden render deliberately uses the kubernetes networkPolicy flavor: the
# cilium flavor's CNPG section is now gated on postgres.enabled, the one intended
# render change (verify-global asserts that gate both ways). It also leaves
# agentSandbox off (see the 1.1.x note about its dropped resource-policy).
# GOLDEN_REF is the ref the rest of the default render must still match byte for
# byte; GOLDEN_REF= (empty) opts out for a clone that has no such ref. The
# kagent-flux tenant identity is the other intended change: both sides render
# with it off (a chart that predates the key ignores it, the kagent block is
# additionalProperties: true), and verify-identity asserts it both ways. The
# third intended change is the discovery opt-out label on the muster
# RemoteMCPServer, derived from muster's OAuth toggle: both sides render with
# that toggle off (a chart that predates the derivation reads nothing from it),
# and verify-kagent-discovery asserts the label both ways. The fourth is the
# kagent controller metrics Service's selector (#305: kagent's own instance
# label, not this release's): both sides render with the kagent ServiceMonitor
# off — the metrics Service is gated on it — and verify-global asserts the
# selector.
# kagent.namespaceOverride=default (the release namespace of `helm template t`) drops the kagent Namespace object from both renders: this branch
# keeps it (helm.sh/resource-policy: keep), an intended difference to GOLDEN_REF; every other kagent object renders alike on both sides.
# The fifth intended change (connectivity 4.0, kagent API v2): the shared muster RemoteMCPServer and the two kagent declarative-agent
# ClusterPolicies are gone — the Generic agent chart 1.x renders one RemoteMCPServer per agent, and there is no Agent CR, per-agent
# Deployment or config Secret left to mutate. There is no toggle to render both sides without them, so the golden side is compared with
# those three objects removed (GOLDEN_RETIRED) and everything else byte for byte; verify-kagent-discovery and verify-modes assert the absence.
GOLDEN_RETIRED := python3 -c 'import sys; d=open(sys.argv[1]).read().split("\n---\n"); keep=[x for x in d if not (("kind: RemoteMCPServer\n" in x and "\n  name: muster\n" in x) or ("kind: ClusterPolicy\n" in x and ("kagent-declarative-pod-security\n" in x or "kagent-srt-settings\n" in x)))]; out="\n---\n".join(keep); open(sys.argv[1],"w").write(out if out.endswith("\n") else out+"\n")'
# The sixth intended change is the kagent controller's ingress admission (#345: the
# data-plane pods and the UI only, in both flavors): both sides render with the
# network policies off, and verify-kagent-route asserts the admission in both
# flavors (verify-kagent-netpol, verify-managers and verify-llm-routing cover the
# other policies).
# The seventh intended change (giantswarm/agent-platform#439): the valkey
# PodDisruptionBudget this chart renders by default (templates/valkey/pdb.yaml).
# Both sides render with valkey.podDisruptionBudget.enabled=false (a chart that
# predates the key ignores it, the valkey block is additionalProperties: true),
# and verify-disruption asserts the budget on, off and inert.
# The eighth (giantswarm/agent-platform#472): the Substrate worker pool's
# PodDisruptionBudget this chart renders by default in the kagent namespace
# (templates/kagent/workerpool-pdb.yaml). Both sides render with
# kagent.substrateWorkerPool.podDisruptionBudget.enabled=false (the kagent
# block is additionalProperties: true), and verify-workerpool asserts the
# budget on, off and its selector.
# The ninth (giantswarm/agent-platform#329): components.model-manager is on by
# default with no backend, so the default render carries its wiring. Both sides
# render with the component off (a chart that predates the default accepts the
# key), and verify-managers asserts the default shape and the static forms.
# The tenth (giantswarm/agent-platform#455 follow-up): the kagent controller
# VPA's memory cap moves from 480Mi to 1280Mi. Both sides render with the new
# cap (the key exists on both sides), and verify-kagent-vpa asserts the default.
# The eleventh (giantswarm/agent-platform#999): the Substrate workers'
# PriorityClass this chart renders by default with kagent on
# (templates/kagent/workerpool-priorityclass.yaml). Both sides render with
# kagent.substrateWorkerPool.priorityClass.enabled=false (the kagent block is
# additionalProperties: true), and verify-workerpool asserts the class on, off
# and its guards.
# The twelfth (the served-API gate of the ModelConfig routing): the reconcile
# of llmRouting (templates/llm/modelconfig-routing-hook.yaml, its Job and the
# hooks identity's ClusterRole rule) renders again only where the render sees
# admissionregistration.k8s.io/v1/MutatingAdmissionPolicy, which an offline
# render does not. Both sides render with
# llmRouting.modelConfigPolicy.enabled=false, and
# verify-llm-routing-modelconfigs asserts the hook with and without the API.
# The thirteenth (every agentgateway bump): the data plane's image tag on the
# AgentgatewayParameters, which the default render carries since agentgateway
# fronts muster. Both sides render with agentgateway.proxy.image.tag=golden;
# the committed renders under tests/golden/ show the tag a bump moves, and
# verify-model-catalog asserts both charts' gateway tags agree.
KYVERNO_GOLDEN := $(VM) --set components.kagent.enabled=true --set networkPolicy.enabled=false --set networkPolicy.flavor=kubernetes --set kagent.fluxServiceAccountName= --set muster.muster.oauth.server.enabled=false --set kagent.serviceMonitor.enabled=false --set kagent.namespaceOverride=default --set valkey.podDisruptionBudget.enabled=false --set kagent.substrateWorkerPool.podDisruptionBudget.enabled=false --set components.model-manager.enabled=false --set kagent.controller.vpa.maxAllowed.memory=1280Mi --set kagent.substrateWorkerPool.priorityClass.enabled=false --set llmRouting.modelConfigPolicy.enabled=false --set agentgateway.proxy.image.tag=golden
# GOLDEN_REF's chart reads the same component toggle, so both sides render alike.
KYVERNO_GOLDEN_REF := $(KYVERNO_GOLDEN)
# GOLDEN_REF defaults to the merge-base of HEAD and GOLDEN_BASE: a branch is held
# to the render it forked from, so a later GOLDEN_BASE commit that changes an
# unrelated render never reads as this branch's drift. A GOLDEN_BASE that does not
# resolve is kept as is, so the goldens report it. An explicit GOLDEN_REF (empty
# included) wins.
GOLDEN_BASE ?= origin/main
ifeq ($(origin GOLDEN_REF),undefined)
GOLDEN_REF := $(or $(shell git merge-base $(GOLDEN_BASE) HEAD 2>/dev/null),$(GOLDEN_BASE))
endif
# The postgres golden of verify-wiring (both flavours against GOLDEN_REF): model-manager
# is on by default with no backend (giantswarm/agent-platform#329), an intended difference
# held equal on both sides — a chart that predates the default accepts the key. Empty this
# once GOLDEN_REF carries the line.
# The platform's own board ConfigMaps are dropped from a golden render by name,
# never by a value: GOLDEN_REF's schema has no `dashboards` key, so --set on it
# fails the render outright and every document then reads as added
# (giantswarm/giantswarm#36711). One name per board; the list goes with the line.
DASHBOARDS_GOLDEN_DROP := agent-platform-connectivity-dashboard-overview agent-platform-connectivity-dashboard-usage-by-person agent-platform-connectivity-dashboard-klaus-gateway agent-platform-connectivity-dashboard-valkey agent-platform-connectivity-dashboard-llm-usage agent-platform-connectivity-dashboard-kagent-controller
# Drop those documents from a rendered manifest in place, by metadata.name, and
# keep the leading document separator whatever was dropped — a stripped first
# document would otherwise read as a one-line diff of its own.
# The published ServingPreset ConfigMaps (label
# agent-platform.giantswarm.io/serving-preset=true) go too: the chart renders
# them with model serving off since giantswarm/agent-platform#847, a GOLDEN_REF
# from before renders none; verify-preset-catalog asserts them, and
# verify-managers drops them from its managers-off render too (their prose
# names model-manager).
GOLDEN_DROP := python3 -c 'import re,sys; ex=set(sys.argv[2].split()); docs=open(sys.argv[1]).read().split("\n---\n"); keep=[d for d in docs if not ((re.search(r"^  name: (\S+)", d, re.M) and re.search(r"^  name: (\S+)", d, re.M).group(1) in ex) or "agent-platform.giantswarm.io/serving-preset: \"true\"" in d)]; out="\n---\n".join(keep).lstrip("-\n"); open(sys.argv[1],"w").write("---\n"+out.rstrip("\n")+"\n")'
define drop_dashboards
	@$(GOLDEN_DROP) $(1) "$(DASHBOARDS_GOLDEN_DROP)"
endef
# valkey's budget is maxUnavailable: 1 here (giantswarm/agent-platform#697)
# and minAvailable: 1 on a golden from before; both sides render it the same.
# Drop the valkey pair once GOLDEN_REF carries #697. The data plane's image tag
# moves on every agentgateway bump; both sides render it as golden, as in
# KYVERNO_GOLDEN.
WIRING_PG_GOLDEN_HOLD := --set components.model-manager.enabled=false --set valkey.podDisruptionBudget.minAvailable=null --set valkey.podDisruptionBudget.maxUnavailable=1 --set agentgateway.proxy.image.tag=golden
# Keys this side's schema declares and a golden from before refuses (held null,
# which renders nothing): the golden's render tries them first and falls back to
# a render without them where its schema refuses them, so the hold is applied on
# both sides as soon as GOLDEN_REF carries the key. A hold applied to this side
# alone turns red the moment its change merges: origin/main then renders the key
# and the held side does not (giantswarm/agent-platform#904's hold did, on the
# merge commit's pipeline). Drop an entry once GOLDEN_REF carries it, so the
# comparison covers the key again.
# The slot-retention cap intentionally changes the postgres render; hold it
# absent for the baseline comparison. verify-postgres-wal covers the contract.
WIRING_PG_GOLDEN_HOLD_NEW := --set postgres.maxSlotWalKeepSize=null
# muster's kubernetes-flavour egress policy renders here (giantswarm/agent-platform#840)
# and not on a golden from before; it is left out of both sides. Drop it once
# GOLDEN_REF carries #840.
WIRING_PG_GOLDEN_DROP := $(DASHBOARDS_GOLDEN_DROP) muster-mcp-egress
# The RBAC of agent tenants (templates/tenants/, giantswarm/agent-platform#706), by
# metadata.name: the cluster-scoped roles and bindings, dropped from a render
# before asserting that the migration or the flux identity holds no other
# RBAC. TENANT_RBAC_ALL adds muster's MCPServer viewer Role and RoleBinding,
# which render whether kagent is on or not.
TENANT_RBAC := agent-platform:user agent-platform:platform-user agent-platform:editor agent-platform:admin
TENANT_RBAC_ALL := $(TENANT_RBAC) agent-platform:mcpserver-viewer
# The data plane's own cluster-scoped RBAC (its ListenerSet rights), part of
# every render with muster on: the default topology, not the object under test.
DATAPLANE_RBAC := agentgateway-listenerset-t
# The agents' Helm identity's role in organization namespaces, rendered with kagent on
# (giantswarm/agent-platform#1268); not the migration's.
TENANT_FLUX_RBAC := agent-platform-tenant-flux
# The kagent controller's TokenReview and SubjectAccessReview rights
# (templates/kagent/controller-authorization.yaml), rendered with kagent on.
KAGENT_REVIEWS_RBAC := agent-platform-connectivity-kagent-controller-reviews
# The admission of a tenant's EgressPolicy, ModelConfig, Agent, AgentTemplate and RemoteMCPServer credentials
# (giantswarm/agent-platform#1040), an intended change of the default render with kagent on (verify-tenant-rbac asserts
# it); dropped from the golden until GOLDEN_REF carries it.
TENANT_EGRESS_ADMISSION := agent-platform-tenant-egress-credentials agent-platform-tenant-model-credentials agent-platform-tenant-credentials agent-platform-tenant-credential-refs agent-platform-platform-tenant-credential-refs agent-platform-platform-tenant-session-credentials
# The Secret deletes answered with the Secret, refused in every namespace for a requester who may not read it
# (giantswarm/agent-platform#1365), an intended change of the default render with kagent on (verify-secret-deletes
# asserts it); dropped from the golden until GOLDEN_REF carries it.
TENANT_SECRET_DELETES := agent-platform-secret-deletes
# The credential destination policies, which GOLDEN_REF renders with muster or kagent on and this side
# does not: where a credential may be sent is decided by RBAC on the objects that name it. Dropped from
# both sides until GOLDEN_REF carries their removal; verify-credential-api asserts they do not render.
CREDENTIAL_DESTINATIONS := agent-platform-credential-destinations agent-platform-credential-destinations-writers
# New beside GOLDEN_REF: left out of both sides of the postgres golden too.
WIRING_PG_GOLDEN_DROP += $(TENANT_RBAC_ALL)
WIRING_PG_GOLDEN_DROP += $(CREDENTIAL_DESTINATIONS)
# Objects the 4.0 line changes on purpose, dropped from BOTH renders before the
# golden diff (by metadata.name): the v1alpha2 agent Deployments' seccomp
# PolicyException is gone with them, the kagent controller's ingress policy
# no longer admits the app: kagent agent pods (the actors arrive through Agent
# Substrate's egress gateway — templates/substrate/netpol.yaml), and `kagent`
# is the platform Harness the 4.0 connectivity chart renders whenever kagent is
# on (templates/kagent/harness.yaml — a new object with no 3.x counterpart; its
# shape is asserted by verify-kagent-harness / verify-kagent-crds). The RBAC of
# agent tenants (#706) is new too: drop TENANT_RBAC_ALL once GOLDEN_REF carries
# it. Empty this list once GOLDEN_REF carries the line.
# agent-platform-tenant-flux (giantswarm/agent-platform#1268) is new with kagent on: the
# connectivity chart renders it now that agent-manager's tenant reconciler is gone;
# verify-organization-namespaces asserts it. Drop it once GOLDEN_REF carries it.
# KAGENT_REVIEWS_RBAC is new with kagent 2.0, whose chart no longer renders the
# controller's TokenReview and SubjectAccessReview rights; verify-kagent-authorization
# asserts them. Drop it once GOLDEN_REF carries it.
# agent-platform-tenant-credential-kind-names and its -warn twin (giantswarm/giantswarm#40002)
# are new with kagent on; verify-tenant-credential-kind-names asserts them. Drop them once
# GOLDEN_REF carries them.
GOLDEN_EXCLUDE := kagent-declarative-seccomp agent-platform-connectivity-kagent-controller-ingress kagent $(DASHBOARDS_GOLDEN_DROP) $(TENANT_RBAC_ALL) $(TENANT_EGRESS_ADMISSION) $(TENANT_SECRET_DELETES) $(CREDENTIAL_DESTINATIONS) agent-platform-tenant-flux $(KAGENT_REVIEWS_RBAC) agent-platform-tenant-credential-kind-names agent-platform-tenant-credential-kind-names-warn
# Any reference is enough: the assertions read the rendered exception, not the image.
PGVECTOR_IMG := gsoci.azurecr.io/giantswarm/pgvector:0.8.2-18-bookworm


.PHONY: verify-modes
verify-modes: ## Assert the single ingress topology (agentgateway in front of muster) and its fail-guards (connectivity chart owns the wiring + guards).
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@echo "--> no Gateway named anywhere must fail"
	@if $(HELM) template t $(CONNECTIVITY_DIR) >$(VERIFY_TMP)/vm-parents.out 2>&1; then \
		echo "FAIL: empty-parentRefs guard did not fire (render succeeded)"; cat $(VERIFY_TMP)/vm-parents.out; exit 1; \
	elif ! grep -q "no public Gateway for ingress.parentRefs" $(VERIFY_TMP)/vm-parents.out; then \
		echo "FAIL: empty-parentRefs check failed for the wrong reason"; cat $(VERIFY_TMP)/vm-parents.out; exit 1; \
	else echo "ok: empty-parentRefs guard"; fi
	@echo "--> ingress.mode takes only agentgateway-muster: the removed modes are refused by both charts' schemas, the name itself still renders"
	@for m in muster-direct agentgateway-direct bogus; do \
		if $(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set ingress.mode=$$m >$(VERIFY_TMP)/vm-enum.out 2>&1; then \
			echo "FAIL: ingress.mode=$$m rendered"; exit 1; \
		elif ! grep -qE "(/ingress/mode|ingress\.mode).*agentgateway-muster" $(VERIFY_TMP)/vm-enum.out; then \
			echo "FAIL: ingress.mode=$$m refused for the wrong reason"; cat $(VERIFY_TMP)/vm-enum.out; exit 1; \
		fi; \
		if $(HELM) template t $(CHART_DIR) --set components.flux.enabled=false --set ingress.parentRefs[0].name=x --set ingress.mode=$$m >$(VERIFY_TMP)/vm-enum-meta.out 2>&1; then \
			echo "FAIL: the meta chart rendered ingress.mode=$$m"; exit 1; \
		fi; \
		echo "ok: ingress.mode=$$m refused"; \
	done
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set ingress.mode=agentgateway-muster >/dev/null 2>&1 || { echo "FAIL: values that still name ingress.mode=agentgateway-muster no longer render"; exit 1; }
	@echo "ok: ingress.mode=agentgateway-muster still renders"
	@echo "--> viaMuster:false must fail"
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.agent-platform-mcps.enabled=true --set agent-platform-mcps.agentgateway.viaMuster=false >$(VERIFY_TMP)/vm-via.out 2>&1; then \
		echo "FAIL: viaMuster guard did not fire"; exit 1; \
	elif ! grep -q "viaMuster=true" $(VERIFY_TMP)/vm-via.out; then \
		echo "FAIL: viaMuster check failed for the wrong reason"; cat $(VERIFY_TMP)/vm-via.out; exit 1; \
	else echo "ok: viaMuster guard"; fi
	@echo "--> muster on + components.agentgateway.enabled:false must fail"
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.agentgateway.enabled=false >$(VERIFY_TMP)/vm-dep.out 2>&1; then \
		echo "FAIL: dep-condition guard did not fire"; exit 1; \
	elif ! grep -q "components.agentgateway.enabled must be true while muster is on" $(VERIFY_TMP)/vm-dep.out; then \
		echo "FAIL: dep-condition check failed for the wrong reason"; cat $(VERIFY_TMP)/vm-dep.out; exit 1; \
	else echo "ok: dep-condition guard"; fi
	@echo "--> the default topology (#252): data-plane Gateway and /mcp route, agentgateway HelmRelease"
	@$(HELM) template t $(CONNECTIVITY_DIR) --set ingress.parentRefs[0].name=x --set components.agent-platform-mcps.enabled=true $(FLEET_APIS) >$(VERIFY_TMP)/vm-default.out 2>&1 || { echo "FAIL: the connectivity chart's defaults do not render"; cat $(VERIFY_TMP)/vm-default.out; exit 1; }
	@grep -q '^kind: Gateway$$' $(VERIFY_TMP)/vm-default.out && grep -q 'value: /mcp$$' $(VERIFY_TMP)/vm-default.out || { echo "FAIL: the default renders no data-plane Gateway or /mcp route"; exit 1; }
	@$(HELM) template t $(CHART_DIR) --set components.flux.enabled=false --set ingress.parentRefs[0].name=x >$(VERIFY_TMP)/vm-default-meta.out 2>&1 || { echo "FAIL: the meta chart's defaults do not render"; cat $(VERIFY_TMP)/vm-default-meta.out; exit 1; }
	@python3 -c 'import sys,yaml; d=[x for x in yaml.safe_load_all(open(sys.argv[1])) if x]; sys.exit(0 if any(x.get("kind")=="HelmRelease" and x["metadata"]["name"]=="agentgateway" for x in d) else 1)' $(VERIFY_TMP)/vm-default-meta.out || { echo "FAIL: the meta chart's default renders no agentgateway HelmRelease"; exit 1; }
	@echo "ok: default topology"
	@echo "--> agentSandbox.podSecurity.enabled with no kyverno policies must fail"
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(KYVERNO_ALL) --set kyvernoPolicies.enabled=false --set agentSandbox.podSecurity.enabled=true >$(VERIFY_TMP)/vm-pe-guard.out 2>&1; then \
		echo "FAIL: the sandbox lost its only securityContext source and the render succeeded"; exit 1; \
	elif ! grep -q "agentSandbox.podSecurity.enabled requires kyvernoPolicies.enabled" $(VERIFY_TMP)/vm-pe-guard.out; then \
		echo "FAIL: the sandbox pod-security guard failed for the wrong reason"; cat $(VERIFY_TMP)/vm-pe-guard.out; exit 1; \
	else echo "ok: sandbox pod-security guard"; fi
	@echo "--> kyvernoPolicies.enabled=false renders no kyverno.io object"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KYVERNO_ALL) --set kyvernoPolicies.enabled=false --set agentSandbox.podSecurity.enabled=false >$(VERIFY_TMP)/vm-pe-none.out 2>&1 || { cat $(VERIFY_TMP)/vm-pe-none.out; exit 1; }
	@if grep -q "kyverno.io" $(VERIFY_TMP)/vm-pe-none.out; then \
		echo "FAIL: kyverno.io objects still render under kyvernoPolicies.enabled=false"; grep -n "kyverno.io" $(VERIFY_TMP)/vm-pe-none.out; exit 1; \
	else echo "ok: no kyverno.io kinds"; fi
	@echo "--> the default (kyverno) render carries one kyverno.io object — the agent-sandbox ClusterPolicy — no kagent Agent mutation and no app: kagent exception; Substrate on adds its six PolicyExceptions, each with its policies.kyverno.io/v1 sibling"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KYVERNO_ALL) >$(VERIFY_TMP)/vm-pe-kyverno.out 2>&1 || { cat $(VERIFY_TMP)/vm-pe-kyverno.out; exit 1; }
	@if [ "$$(grep -c '^apiVersion: kyverno.io/' $(VERIFY_TMP)/vm-pe-kyverno.out)" != "1" ]; then \
		echo "FAIL: expected 1 kyverno.io object, got $$(grep -c '^apiVersion: kyverno.io/' $(VERIFY_TMP)/vm-pe-kyverno.out)"; grep -n -A3 '^apiVersion: kyverno.io/' $(VERIFY_TMP)/vm-pe-kyverno.out; exit 1; \
	elif grep -qE 'kagent-declarative-pod-security|kagent-srt-settings|kagent\.dev/v1alpha2' $(VERIFY_TMP)/vm-pe-kyverno.out; then \
		echo "FAIL: a kagent v1alpha2 Agent mutation is back (no Agent CR, per-agent Deployment or config Secret exists on kagent API v2)"; exit 1; \
	elif grep -q 'kagent-declarative-seccomp' $(VERIFY_TMP)/vm-pe-kyverno.out; then \
		echo "FAIL: the v1alpha2 agent Deployments' seccomp exception is back; nothing carries app: kagent on kagent API v2 (substrate-workers is its successor)"; exit 1; \
	elif [ "$$(grep -c '^kind: ClusterPolicy$$' $(VERIFY_TMP)/vm-pe-kyverno.out)" != "1" ] || ! grep -q 'agent-sandbox-pod-security' $(VERIFY_TMP)/vm-pe-kyverno.out; then \
		echo "FAIL: the one ClusterPolicy must be the agent-sandbox pod-security policy"; exit 1; \
	else echo "ok: 1 kyverno.io object, no Agent mutation, no app: kagent exception"; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KYVERNO_ALL) $(SUBSTRATE_ON) >$(VERIFY_TMP)/vm-pe-substrate.out 2>&1 || { cat $(VERIFY_TMP)/vm-pe-substrate.out; exit 1; }
	@if [ "$$(grep -c '^apiVersion: kyverno.io/v2$$' $(VERIFY_TMP)/vm-pe-substrate.out)" != "6" ] || [ "$$(grep -c '^apiVersion: policies.kyverno.io/v1$$' $(VERIFY_TMP)/vm-pe-substrate.out)" != "6" ] || [ "$$(grep -c '^kind: PolicyException' $(VERIFY_TMP)/vm-pe-substrate.out)" != "12" ]; then \
		echo "FAIL: expected the six Substrate PolicyExceptions in kyverno.io/v2 and their six policies.kyverno.io/v1 siblings, got $$(grep -c '^kind: PolicyException' $(VERIFY_TMP)/vm-pe-substrate.out)"; exit 1; \
	else echo "ok: Substrate on renders substrate-atelet, substrate-workers, substrate-control-plane, substrate-api, substrate-podcertificate-controller, substrate-credential-provider, each in kyverno.io/v2 and policies.kyverno.io/v1"; fi
	@echo "--> kyvernoPolicyExceptions: legacy.enabled=false renders the policies.kyverno.io/v1 exceptions alone, enabled=false none; both in kyvernoPolicies.policyExceptionNamespace"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KYVERNO_ALL) $(SUBSTRATE_ON) --set kyvernoPolicyExceptions.legacy.enabled=false >$(VERIFY_TMP)/vm-pe-cel.out 2>&1 || { cat $(VERIFY_TMP)/vm-pe-cel.out; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KYVERNO_ALL) $(SUBSTRATE_ON) --set kyvernoPolicyExceptions.enabled=false >$(VERIFY_TMP)/vm-pe-off.out 2>&1 || { cat $(VERIFY_TMP)/vm-pe-off.out; exit 1; }
	@if [ "$$(grep -c '^apiVersion: kyverno.io/v2$$' $(VERIFY_TMP)/vm-pe-cel.out)" != "0" ] || [ "$$(grep -c '^apiVersion: policies.kyverno.io/v1$$' $(VERIFY_TMP)/vm-pe-cel.out)" != "6" ]; then \
		echo "FAIL: legacy.enabled=false must render the six policies.kyverno.io/v1 exceptions and no kyverno.io/v2 one"; exit 1; \
	elif grep -q '^kind: PolicyException' $(VERIFY_TMP)/vm-pe-off.out; then \
		echo "FAIL: kyvernoPolicyExceptions.enabled=false still renders a PolicyException"; exit 1; \
	elif [ "$$(grep -A3 '^kind: PolicyException' $(VERIFY_TMP)/vm-pe-substrate.out | grep -c '^  namespace: kube-system$$')" != "12" ]; then \
		echo "FAIL: the PolicyExceptions are not all in kube-system, the default kyvernoPolicies.policyExceptionNamespace"; exit 1; \
	else echo "ok: kyvernoPolicyExceptions toggles; every exception in kube-system"; fi
	@echo "--> kyvernoPolicies.enabled=auto resolves per API group: the kyverno.io/v2 exceptions with kyverno.io/v1, the policies.kyverno.io/v1 ones with policies.kyverno.io/v1/PolicyException (connectivity: the six Substrate ones; meta: the CSI companion's two)"
	@for case in "none::0:0" "kyverno:--api-versions kyverno.io/v1:1:0" "cel:--api-versions policies.kyverno.io/v1 --api-versions policies.kyverno.io/v1/PolicyException:0:1" "both:--api-versions kyverno.io/v1 --api-versions policies.kyverno.io/v1 --api-versions policies.kyverno.io/v1/PolicyException:1:1"; do \
		name=$${case%%:*}; rest=$${case#*:}; apis=$${rest%%:*}; rest=$${rest#*:}; v2=$${rest%%:*}; cel=$${rest#*:}; \
		$(HELM) template t $(CONNECTIVITY_DIR) $(filter-out $(FLEET_APIS),$(KYVERNO_ALL)) $(SUBSTRATE_ON) $$apis >$(VERIFY_TMP)/vm-pe-auto-$$name.out 2>&1 || { cat $(VERIFY_TMP)/vm-pe-auto-$$name.out; exit 1; }; \
		$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set components.flux.enabled=false --set muster.muster.credentialProvider.releasable.github=https://github.com/apps/ci-agents --namespace agent-platform -f tests/fixtures/workspaces-csi-companion-efs-values.yaml $$apis >$(VERIFY_TMP)/vm-pe-auto-meta-$$name.out 2>&1 || { cat $(VERIFY_TMP)/vm-pe-auto-meta-$$name.out; exit 1; }; \
		got="$$(grep -c '^apiVersion: kyverno.io/v2$$' $(VERIFY_TMP)/vm-pe-auto-$$name.out) $$(grep -c '^apiVersion: policies.kyverno.io/v1$$' $(VERIFY_TMP)/vm-pe-auto-$$name.out) $$(grep -c '^apiVersion: kyverno.io/v2$$' $(VERIFY_TMP)/vm-pe-auto-meta-$$name.out) $$(grep -c '^apiVersion: policies.kyverno.io/v1$$' $(VERIFY_TMP)/vm-pe-auto-meta-$$name.out)"; \
		want="$$((v2 * 6)) $$((cel * 6)) $$((v2 * 2)) $$((cel * 2))"; \
		if [ "$$got" != "$$want" ]; then echo "FAIL: auto, $$name served: kyverno.io/v2, policies.kyverno.io/v1 exceptions (connectivity, meta) = $$got, want $$want"; exit 1; fi; \
		echo "ok: auto, $$name served: $$got"; \
	done
	@echo "--> the CNPG ImageVolume exception renders only with an extension image"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KYVERNO_ALL) --set postgres.enabled=true --set postgres.vector.enabled=true >$(VERIFY_TMP)/vm-pe-noimg.out 2>&1 || { cat $(VERIFY_TMP)/vm-pe-noimg.out; exit 1; }
	@if grep -q "image-volume" $(VERIFY_TMP)/vm-pe-noimg.out; then \
		echo "FAIL: the volume-types exception renders with no image volume to except"; exit 1; \
	else echo "ok: no exception without an extension image"; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KYVERNO_ALL) --set postgres.enabled=true --set postgres.vector.enabled=true --set postgres.vector.extensionImage.reference=$(PGVECTOR_IMG) >$(VERIFY_TMP)/vm-pe-img.out 2>&1 || { cat $(VERIFY_TMP)/vm-pe-img.out; exit 1; }
	@if ! grep -q "name: kagent-pg-image-volume" $(VERIFY_TMP)/vm-pe-img.out; then \
		echo "FAIL: no volume-types exception for the ImageVolume pgvector path; CNPG instance pods would be denied admission"; exit 1; \
	elif [ "$$(python3 tests/pick-doc.py $(VERIFY_TMP)/vm-pe-img.out PolicyException kagent-pg-image-volume | awk 'BEGIN{RS="---\n"; ORS="---\n"} /(^|\n)apiVersion: kyverno.io\/v2\n/' | sed -n '/matchExpressions:/,$$p' | tr -s ' \n' ' ')" != " matchExpressions: - key: cnpg.io/cluster operator: In values: - kagent-pg - kagent-pg-restore --- " ]; then \
		echo "FAIL: the exception does not select exactly cnpg.io/cluster in (kagent-pg, kagent-pg-restore), the Cluster and its documented restore Cluster"; exit 1; \
	elif ! python3 tests/pick-doc.py $(VERIFY_TMP)/vm-pe-img.out PolicyException kagent-pg-image-volume | grep -qF "object.metadata.labels['cnpg.io/cluster'] in ['kagent-pg', 'kagent-pg-restore']"; then \
		echo "FAIL: the policies.kyverno.io/v1 exception does not select exactly cnpg.io/cluster in (kagent-pg, kagent-pg-restore)"; exit 1; \
	else echo "ok: ImageVolume exception (both API groups) selects cnpg.io/cluster kagent-pg and kagent-pg-restore"; fi
	@echo "--> a rule with no ClusterPolicy in kyvernoPolicies.rules must fail (an exception naming no policy matches nothing)"
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(KYVERNO_ALL) --set postgres.enabled=true --set postgres.vector.enabled=true --set postgres.vector.extensionImage.reference=$(PGVECTOR_IMG) --set kyvernoPolicies.rules.restricted-volumes=null >$(VERIFY_TMP)/vm-pe-rule.out 2>&1; then \
		echo "FAIL: the unknown-rule guard did not fire"; exit 1; \
	elif ! grep -q 'names no ClusterPolicy for the rule "restricted-volumes"' $(VERIFY_TMP)/vm-pe-rule.out; then \
		echo "FAIL: the unknown-rule guard failed for the wrong reason"; cat $(VERIFY_TMP)/vm-pe-rule.out; exit 1; \
	else echo "ok: unknown-rule guard"; fi
	@grep -A3 'name: kagent-pg-image-volume' $(VERIFY_TMP)/vm-pe-img.out >/dev/null && grep -q 'autogen-restricted-volumes' $(VERIFY_TMP)/vm-pe-img.out || { echo "FAIL: the ImageVolume exception does not cite the rule's autogen copy"; exit 1; }
	@echo "ok: exceptions cite <rule> and autogen-<rule> from kyvernoPolicies.rules"
	@echo "--> the agent-sandbox policy carries no helm.sh/resource-policy (Helm must prune it; the kagent Namespace is the one kept object)"
	@if awk 'BEGIN{RS="\n---\n"} /kind: ClusterPolicy/ && /helm.sh\/resource-policy/ {found=1} END{exit !found}' $(VERIFY_TMP)/vm-pe-kyverno.out; then \
		echo "FAIL: helm.sh/resource-policy is back on a ClusterPolicy; the policy would be orphaned on removal"; exit 1; \
	else echo "ok: prunable"; fi
	@echo "--> a component toggle left in its old per-chart block must fail loudly"
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set kagent.enabled=true >$(VERIFY_TMP)/vm-legacy.out 2>&1; then \
		echo "FAIL: a removed toggle rendered silently; the component would be off with no warning"; exit 1; \
	elif ! grep -q "components.kagent.enabled" $(VERIFY_TMP)/vm-legacy.out; then \
		echo "FAIL: the legacy-toggle guard failed for the wrong reason"; cat $(VERIFY_TMP)/vm-legacy.out; exit 1; \
	else echo "ok: legacy-toggle guard"; fi
	@echo "--> a legacy false under a component that is on must fail loudly"
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.klaus-gateway.enabled=true --set klausGateway.enabled=false >$(VERIFY_TMP)/vm-legacy-on.out 2>&1; then \
		echo "FAIL: klausGateway.enabled=false rendered silently while components.klaus-gateway.enabled=true"; exit 1; \
	elif ! grep -q "components.klaus-gateway.enabled" $(VERIFY_TMP)/vm-legacy-on.out; then \
		echo "FAIL: the on+false legacy-toggle guard failed for the wrong reason"; cat $(VERIFY_TMP)/vm-legacy-on.out; exit 1; \
	else echo "ok: on+false legacy-toggle guard"; fi
	@echo "--> a legacy true under a component that is on fails too: neither chart has a Helm dependency, so no chart default is ever coalesced into these blocks and the key can only be the operator's"
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.klaus-gateway.enabled=true --set klausGateway.enabled=true >$(VERIFY_TMP)/vm-legacy-true.out 2>&1; then \
		echo "FAIL: klausGateway.enabled=true rendered silently while components.klaus-gateway.enabled=true"; exit 1; \
	elif ! grep -q "components.klaus-gateway.enabled" $(VERIFY_TMP)/vm-legacy-true.out; then \
		echo "FAIL: the on+true legacy-toggle guard failed for the wrong reason"; cat $(VERIFY_TMP)/vm-legacy-true.out; exit 1; \
	else echo "ok: on+true legacy-toggle guard"; fi
	@echo "--> the meta chart's copy of the probe reports the same key"
	@if $(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set klausGateway.enabled=true >$(VERIFY_TMP)/vm-legacy-meta.out 2>&1; then \
		echo "FAIL: the meta chart's legacy-toggle guard did not fire on on+true"; exit 1; \
	elif ! grep -q "components.klaus-gateway.enabled" $(VERIFY_TMP)/vm-legacy-meta.out; then \
		echo "FAIL: the meta chart's legacy-toggle guard failed for the wrong reason"; cat $(VERIFY_TMP)/vm-legacy-meta.out; exit 1; \
	else echo "ok: meta legacy-toggle guard"; fi
	@echo "--> golden: the default render is byte-identical to $(GOLDEN_REF)"
	@if [ -z "$(GOLDEN_REF)" ]; then \
		echo "skip: GOLDEN_REF is empty (explicit opt-out)"; \
	elif ! git rev-parse --verify -q $(GOLDEN_REF) >/dev/null; then \
		echo "FAIL: GOLDEN_REF=$(GOLDEN_REF) does not resolve; fetch it, point GOLDEN_REF at another ref, or run with GOLDEN_REF= to opt out"; exit 1; \
	else \
		out=$$(mktemp -d); tree=$$(mktemp -d); \
		git worktree add -q --detach $$tree $(GOLDEN_REF) || { echo "FAIL: cannot check out $(GOLDEN_REF)"; exit 1; }; \
		$(HELM) template t $$tree/$(CONNECTIVITY_DIR) $(KYVERNO_GOLDEN_REF) >$$out/golden 2>&1 \
			|| { echo "FAIL: the $(GOLDEN_REF) render failed"; cat $$out/golden; git worktree remove --force $$tree; exit 1; }; \
		git worktree remove --force $$tree; \
		$(GOLDEN_RETIRED) $$out/golden; \
		$(HELM) template t $(CONNECTIVITY_DIR) $(KYVERNO_GOLDEN) >$$out/head 2>&1 \
			|| { echo "FAIL: the working-tree render failed"; cat $$out/head; exit 1; }; \
		for f in golden head; do $(GOLDEN_DROP) $$out/$$f "$(GOLDEN_EXCLUDE)"; done; \
		if diff -u $$out/golden $$out/head; then echo "ok: default render unchanged (excluding $(GOLDEN_EXCLUDE))"; \
		else echo "FAIL: the default render drifted from $(GOLDEN_REF)"; exit 1; fi; \
	fi
	@echo "All mode guards verified."

# The global.* contract inputs a standalone install sets; the fleet sets none of
# them, which the golden check above pins to a byte-identical render.
GLOBAL_VM := --set global.domain=ci.example.com --set 'global.gatewayApi.parentRefs[0].name=giantswarm-default' --set 'global.gatewayApi.parentRefs[0].namespace=envoy-gateway-system' $(FLEET_APIS)
# A valid edge-mode config: the chart-owned Gateway is the public edge.
EDGE_VM := --set global.domain=ci.example.com --set gatewayApi.gateway.create=true --set gatewayApi.gateway.tls.secretName=wildcard-tls $(FLEET_APIS)

.PHONY: verify-muster-route
verify-muster-route: ## Assert the agentgateway data plane's route to muster (giantswarm/agent-platform#1185): the default values, examples/own-gateway.yaml and examples/managed-cloud.yaml render the agent-platform-mcps release, whose published chart renders with those values a hostless HTTPRoute on the data-plane Gateway sending /mcp to an AgentgatewayBackend whose one target is muster's /mcp; both charts refuse muster on with that release off; a slice without muster renders none. Needs PyYAML; pulls the chart. HELM selects the binary.
	@echo "====> $@"
	@HELM=$(HELM) python3 tests/verify-muster-route.py $(CHART_DIR) $(CONNECTIVITY_DIR) $(VERIFY_TMP)

.PHONY: verify-global
verify-global: ## Assert the global.* contract behaviors (derived hostnames, gateway fallback, observability gates, edge mode) and their guards.
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@echo "--> hostnames derive from global.domain, routes attach to global.gatewayApi.parentRefs"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(GLOBAL_VM) >$(VERIFY_TMP)/vg-derive.out 2>&1 || { cat $(VERIFY_TMP)/vg-derive.out; exit 1; }
	@grep -q 'muster.ci.example.com' $(VERIFY_TMP)/vg-derive.out || { echo "FAIL: muster hostname not derived from global.domain"; exit 1; }
	@grep -q 'name: giantswarm-default' $(VERIFY_TMP)/vg-derive.out || { echo "FAIL: routes do not attach to global.gatewayApi.parentRefs"; exit 1; }
	@echo "ok: derived hostname + Gateway fallback"
	@echo "--> explicit ingress.hostnames / parentRefs still win over global.*"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(GLOBAL_VM) $(VM) --set 'ingress.hostnames[0]=own.example.org' >$(VERIFY_TMP)/vg-override.out 2>&1 || { cat $(VERIFY_TMP)/vg-override.out; exit 1; }
	@grep -q 'own.example.org' $(VERIFY_TMP)/vg-override.out || { echo "FAIL: ingress.hostnames override lost"; exit 1; }
	@if grep -q 'muster.ci.example.com' $(VERIFY_TMP)/vg-override.out; then echo "FAIL: derived hostname rendered next to the override"; exit 1; fi
	@grep -q 'name: x' $(VERIFY_TMP)/vg-override.out || { echo "FAIL: ingress.parentRefs override lost"; exit 1; }
	@echo "ok: per-route overrides win"
	@echo "--> ingress.httpRoute.timeouts lands on the muster route"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set 'ingress.httpRoute.timeouts.request=0s' 2>/dev/null | grep -A1 'timeouts:' | grep -q 'request: 0s' || { echo "FAIL: HTTPRoute timeouts missing"; exit 1; }
	@echo "ok: route timeouts"
	@echo "--> global.observability.metrics.serviceMonitor.enabled=false removes every monitor object"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.kagent.enabled=true --set postgres.enabled=true --set global.observability.metrics.serviceMonitor.enabled=false >$(VERIFY_TMP)/vg-mon.out 2>&1 || { cat $(VERIFY_TMP)/vg-mon.out; exit 1; }
	@for pattern in 'kind: ServiceMonitor' 'enablePodMonitor' 'inheritedMetadata'; do \
		if grep -q "$$pattern" $(VERIFY_TMP)/vg-mon.out; then echo "FAIL: monitor-gated render still contains $$pattern"; exit 1; fi; \
	done
	@echo "ok: monitor gate"
	@echo "--> the default render keeps the CNPG PodMonitor (fleet behavior) and renders NO kagent ServiceMonitor or metrics Service: both are the kagent chart's own (controller.metrics)"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.kagent.enabled=true --set postgres.enabled=true >$(VERIFY_TMP)/vg-mon-on.out 2>&1 || { cat $(VERIFY_TMP)/vg-mon-on.out; exit 1; }
	@if grep -q 'kind: ServiceMonitor' $(VERIFY_TMP)/vg-mon-on.out; then echo "FAIL: this chart renders a ServiceMonitor; every monitor belongs to the component's own chart (the kagent controller's to controller.metrics.serviceMonitor, the agentgateway data plane's to the packaging chart)"; exit 1; fi
	@if grep -q '^  name: kagent-controller-metrics$$' $(VERIFY_TMP)/vg-mon-on.out; then echo "FAIL: this chart renders the kagent controller metrics Service; the kagent chart renders it under controller.metrics.enabled"; exit 1; fi
	@grep -q 'enablePodMonitor: true' $(VERIFY_TMP)/vg-mon-on.out || { echo "FAIL: default render lost the CNPG PodMonitor"; exit 1; }
	@grep -q 'helm.sh/resource-policy: keep' $(VERIFY_TMP)/vg-mon-on.out || { echo "FAIL: the CNPG Cluster lost helm.sh/resource-policy: keep"; exit 1; }
	@echo "ok: no monitor of this chart's own, CNPG PodMonitor + keep"
	@echo "--> no kagent-targeting selector, Service name or hostname in this chart derives from .Release.Name (the standalone umbrella's one-release assumption)"
	@if grep -nE 'fullnameOverride \| default \.Release\.Name|fullnameOverride" \| default \(printf "%s-oauth2-proxy" \.Release\.Name' $(CONNECTIVITY_DIR)/templates/kagent/*.yaml; then echo "FAIL: a kagent template falls back to .Release.Name for a kagent-chart object; use agent-platform.kagent.fullname / agent-platform.kagent.releaseName"; exit 1; else echo "ok: kagent templates derive kagent names from the kagent helpers"; fi
	@echo "--> the CNPG CiliumNetworkPolicy renders only when postgres.enabled"
	@grep -q 'cnpg.io/cluster' $(VERIFY_TMP)/vg-mon-on.out || { echo "FAIL: no CNPG network policy with postgres.enabled=true"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.kagent.enabled=true >$(VERIFY_TMP)/vg-nopg.out 2>&1 || { cat $(VERIFY_TMP)/vg-nopg.out; exit 1; }
	@if grep -q 'cnpg.io/cluster' $(VERIFY_TMP)/vg-nopg.out; then echo "FAIL: CNPG network policy rendered for a postgres cluster that does not exist"; exit 1; fi
	@echo "ok: CNPG netpol gate"
	@echo "--> global.observability.traces.otlp.endpoint replaces the default OTEL env (no duplicate names)"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set global.observability.traces.otlp.endpoint=http://collector:4317 >$(VERIFY_TMP)/vg-otlp.out 2>&1 || { cat $(VERIFY_TMP)/vg-otlp.out; exit 1; }
	@grep -q 'value: http://collector:4317' $(VERIFY_TMP)/vg-otlp.out || { echo "FAIL: OTLP endpoint not rendered"; exit 1; }
	@if grep -q 'otlp-gateway.kube-system' $(VERIFY_TMP)/vg-otlp.out; then echo "FAIL: default OTEL env rendered next to the global one (duplicate env names)"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) 2>/dev/null | grep -q 'otlp-gateway.kube-system' || { echo "FAIL: default OTEL env lost with global.* unset"; exit 1; }
	@echo "ok: OTLP env"
	@echo "--> the data-plane Service overlay nests at spec.service.spec.type (a bare spec.service.type is not in the CRD schema)"
	@grep -A2 '^  service:' $(VERIFY_TMP)/vg-otlp.out | grep -q '^      type: ClusterIP' || { echo "FAIL: gateway.parameters.serviceType is not rendered at spec.service.spec.type"; exit 1; }
	@echo "ok: Service overlay nesting"
	@echo "--> the kagent JWT policy defaults its issuer from global.identity.issuerUrl"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.kagent.enabled=true --set kagent.controllerRoute.enabled=true --set kagent.controllerRoute.hostname=agw.example.com --set kagent.controllerRoute.jwtAuthentication.enabled=true --set gateway.jwksEgress.enabled=true --set global.identity.issuerUrl=https://dex.ci.example.com 2>/dev/null | grep -q 'issuer: "https://dex.ci.example.com"' || { echo "FAIL: JWT issuer not defaulted from global.identity"; exit 1; }
	@echo "ok: JWT issuer default"
	@echo "--> a muster issuer that differs from global.identity fails (model-manager off: its absence guard would name the missing client first)"
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.model-manager.enabled=false --set global.identity.issuerUrl=https://dex.ci.example.com --set muster.muster.oauth.server.enabled=true --set muster.muster.oauth.server.dex.issuerUrl=https://other.example.com >$(VERIFY_TMP)/vg-idp.out 2>&1; then \
		echo "FAIL: muster issuer differing from global.identity accepted"; exit 1; \
	elif ! grep -q "differs from global.identity.issuerUrl" $(VERIFY_TMP)/vg-idp.out; then \
		echo "FAIL: identity consistency check failed for the wrong reason"; cat $(VERIFY_TMP)/vg-idp.out; exit 1; \
	else echo "ok: identity consistency guard"; fi
	@echo "--> edge mode renders the HTTPS listener, pins public routes to it, and suppresses the layer-1 routes"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(EDGE_VM) --set components.kagent.enabled=true --set kagent.controllerRoute.enabled=true --set gateway.jwksEgress.enabled=true --set global.identity.issuerUrl=https://dex.ci.example.com >$(VERIFY_TMP)/vg-edge.out 2>&1 || { cat $(VERIFY_TMP)/vg-edge.out; exit 1; }
	@grep -q 'hostname: "\*.ci.example.com"' $(VERIFY_TMP)/vg-edge.out || { echo "FAIL: edge HTTPS listener missing"; exit 1; }
	@grep -q 'sectionName: https' $(VERIFY_TMP)/vg-edge.out || { echo "FAIL: public routes not pinned to the HTTPS listener (plaintext 8080 would ride the LB)"; exit 1; }
	@grep -A2 '^  service:' $(VERIFY_TMP)/vg-edge.out | grep -q '^      type: LoadBalancer' || { echo "FAIL: edge data-plane Service type is not nested at spec.service.spec.type (the CRD prunes a bare spec.service.type)"; exit 1; }
	@python3 tests/verify-kagent-edge-routes.py $(VERIFY_TMP)/vg-edge.out
	@python3 tests/verify-edge-route-namespaces.py $(VERIFY_TMP)/vg-edge.out default
	@$(HELM) template t $(CONNECTIVITY_DIR) $(EDGE_VM) --namespace agent-platform --set components.kagent.enabled=true --set kagent.uiRoute.enabled=true --set kagent.namespaceOverride=kagent --set 'gatewayApi.gateway.routeNamespaces={monitoring,agent-platform}' >$(VERIFY_TMP)/vg-edge-ns.out 2>&1 || { cat $(VERIFY_TMP)/vg-edge-ns.out; exit 1; }
	@python3 tests/verify-edge-route-namespaces.py $(VERIFY_TMP)/vg-edge-ns.out agent-platform kagent monitoring
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(EDGE_VM) --set 'gatewayApi.gateway.routeNamespaces[0]=' >$(VERIFY_TMP)/vg-edge-ns-empty.out 2>&1; then echo "FAIL: an empty gatewayApi.gateway.routeNamespaces entry rendered"; exit 1; fi
	@grep -q 'routeNamespaces\[0\] must be a nonempty namespace name' $(VERIFY_TMP)/vg-edge-ns-empty.out || { echo "FAIL: the empty routeNamespaces entry failed without naming it"; cat $(VERIFY_TMP)/vg-edge-ns-empty.out; exit 1; }
	@grep -A3 '^kind: GRPCRoute$$' $(VERIFY_TMP)/vg-edge.out | grep -q '^  name: kagent-controller$$' || { echo "FAIL: the kagent controller GRPCRoute is missing in edge mode"; exit 1; }
	@if grep -qE '^      value: /mcp' $(VERIFY_TMP)/vg-edge.out; then echo "FAIL: layer-1 /mcp route rendered with the edge as data plane"; exit 1; fi
	@grep -B4 -A4 '"world", "cluster"' $(VERIFY_TMP)/vg-edge.out | grep -q '"443"' || { echo "FAIL: edge network policy does not admit world traffic on 443"; exit 1; }
	@echo "ok: edge mode"
	@echo "--> edge mode without the avatar renderer's route answers 404 on the avatars host (not the MCP catch-all's 406)"
	@sed -n '/avatars-notfound.yaml/,/^---/p' $(VERIFY_TMP)/vg-edge.out | grep -q '"avatars.ci.example.com"' || { echo "FAIL: the avatars host has no 404 route on the edge with the renderer's route off"; exit 1; }
	@sed -n '/avatars-notfound.yaml/,/^---/p' $(VERIFY_TMP)/vg-edge.out | grep -q 'status: 404' || { echo "FAIL: the avatars 404 route has no directResponse 404"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(EDGE_VM) --set components.dicebear.enabled=false --set dicebear.route.enabled=true 2>/dev/null | grep -q 'avatars-notfound' || { echo "FAIL: the avatars 404 route is missing with components.dicebear.enabled=false"; exit 1; }
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(EDGE_VM) --set dicebear.route.enabled=true 2>/dev/null | grep -q 'avatars-notfound'; then echo "FAIL: the avatars 404 route rendered beside the renderer's own route"; exit 1; fi
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(GLOBAL_VM) 2>/dev/null | grep -q 'avatars-notfound'; then echo "FAIL: the avatars 404 route rendered without the edge as data plane"; exit 1; fi
	@echo "ok: avatars host 404"
	@echo "--> edge guards: the certificate Secret and the agentgateway mode are required"
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(EDGE_VM) --set gatewayApi.gateway.tls.secretName= >$(VERIFY_TMP)/vg-tls.out 2>&1; then \
		echo "FAIL: gateway.create without tls.secretName accepted"; exit 1; \
	elif ! grep -q "gatewayApi.gateway.tls.secretName is empty" $(VERIFY_TMP)/vg-tls.out; then \
		echo "FAIL: tls guard failed for the wrong reason"; cat $(VERIFY_TMP)/vg-tls.out; exit 1; \
	else echo "ok: tls guard"; fi
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(VM) $(NO_DATA_PLANE) --set global.domain=ci.example.com --set gatewayApi.gateway.create=true --set gatewayApi.gateway.tls.secretName=wildcard-tls >$(VERIFY_TMP)/vg-mode.out 2>&1; then \
		echo "FAIL: gateway.create without muster accepted"; exit 1; \
	elif ! grep -q "gatewayApi.gateway.create is true but muster is off" $(VERIFY_TMP)/vg-mode.out; then \
		echo "FAIL: edge mode guard failed for the wrong reason"; cat $(VERIFY_TMP)/vg-mode.out; exit 1; \
	else echo "ok: edge mode guard"; fi
	@echo "--> kagent uiRoute derives its hostname from global.domain (and still fails with neither set)"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(GLOBAL_VM) --set components.kagent.enabled=true --set kagent.uiRoute.enabled=true 2>/dev/null | grep -q '"kagent.ci.example.com"' || { echo "FAIL: kagent UI hostname not derived"; exit 1; }
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.kagent.enabled=true --set kagent.uiRoute.enabled=true >$(VERIFY_TMP)/vg-uihost.out 2>&1; then \
		echo "FAIL: uiRoute with no hostname and no global.domain accepted (route would capture all traffic)"; exit 1; \
	elif ! grep -q "global.domain is empty and kagent.uiRoute.hostname is not set" $(VERIFY_TMP)/vg-uihost.out; then \
		echo "FAIL: uiRoute hostname guard failed for the wrong reason"; cat $(VERIFY_TMP)/vg-uihost.out; exit 1; \
	else echo "ok: uiRoute hostname derivation + guard"; fi
	@echo "All global.* contract behaviors verified."

# Every credential key the guard knows, set to one canary value. The value must
# never appear in the failure message; the paths must all appear.
INLINE_SECRET_PATHS := kagent.oauth2-proxy.config.clientSecret kagent.oauth2-proxy.config.cookieSecret muster.muster.oauth.server.dex.clientSecret muster.muster.oauth.server.registrationToken muster.muster.oauth.server.encryptionKeyValue muster.muster.oauth.server.storage.valkey.password valkey.valkey.auth.aclUsers.default.password klausGateway.slack.botToken klausGateway.slack.signingSecret klausGateway.obo.stateKey klausGateway.obo.storeKey model-manager.oauth.dex.clientSecret agent-manager.oauth.dex.clientSecret cluster-manager.oauth.dex.clientSecret
INLINE_SECRET_SETS := --set kagent.oauth2-proxy.config.clientSecret=LEAK-CANARY-VALUE --set kagent.oauth2-proxy.config.cookieSecret=LEAK-CANARY-VALUE --set muster.muster.oauth.server.dex.clientSecret=LEAK-CANARY-VALUE --set muster.muster.oauth.server.registrationToken=LEAK-CANARY-VALUE --set muster.muster.oauth.server.encryptionKeyValue=LEAK-CANARY-VALUE --set muster.muster.oauth.server.storage.valkey.password=LEAK-CANARY-VALUE --set valkey.valkey.auth.aclUsers.default.password=LEAK-CANARY-VALUE --set klausGateway.slack.botToken=LEAK-CANARY-VALUE --set klausGateway.slack.signingSecret=LEAK-CANARY-VALUE --set klausGateway.obo.stateKey=LEAK-CANARY-VALUE --set klausGateway.obo.storeKey=LEAK-CANARY-VALUE --set model-manager.oauth.dex.clientSecret=LEAK-CANARY-VALUE --set agent-manager.oauth.dex.clientSecret=LEAK-CANARY-VALUE --set cluster-manager.oauth.dex.clientSecret=LEAK-CANARY-VALUE
# The same installation on referenced Secrets: the knobs an operator sets instead.
REFERENCED_SECRET_SETS := --set kagent.oauth2-proxy.config.existingSecret=kagent-oauth2-proxy-credentials --set muster.muster.oauth.server.existingSecret=muster-oauth-credentials --set muster.muster.oauth.server.storage.valkey.existingSecret=valkey-credentials --set valkey.valkey.auth.usersExistingSecret=valkey-credentials --set valkey.valkey.auth.aclUsers.default.passwordKey=valkey-password --set klausGateway.slack.secretName=klaus-gateway-slack-credentials --set klausGateway.obo.existingSecret=klaus-gateway-obo-keys

.PHONY: verify-secrets
verify-secrets: ## Assert gitops.forbidInlineSecrets: off by default, fails the render naming (only) the inline credential paths, passes on referenced Secrets.
	@echo "====> $@ ($(CHART_DIR))"
	@echo "--> default (forbidInlineSecrets: false): an inline credential still renders and is forwarded (the pre-existing behavior)"
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml $(INLINE_SECRET_SETS) >$(VERIFY_TMP)/vs-default.out 2>&1 || { cat $(VERIFY_TMP)/vs-default.out; exit 1; }
	@grep -q 'LEAK-CANARY-VALUE' $(VERIFY_TMP)/vs-default.out || { echo "FAIL: the inline credential did not reach a child HelmRelease (test setup)"; exit 1; }
	@echo "ok: default render unchanged"
	@echo "--> forbidInlineSecrets: true fails on every known inline credential path"
	@if $(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set gitops.forbidInlineSecrets=true $(INLINE_SECRET_SETS) >$(VERIFY_TMP)/vs-forbid.out 2>&1; then \
		echo "FAIL: the inline-secret guard did not fire"; exit 1; fi
	@grep -q "gitops.forbidInlineSecrets is true" $(VERIFY_TMP)/vs-forbid.out || { echo "FAIL: the render failed for the wrong reason"; cat $(VERIFY_TMP)/vs-forbid.out; exit 1; }
	@for p in $(INLINE_SECRET_PATHS); do \
		grep -q "$$p" $(VERIFY_TMP)/vs-forbid.out || { echo "FAIL: the guard did not name $$p"; cat $(VERIFY_TMP)/vs-forbid.out; exit 1; }; \
	done
	@echo "ok: every inline path named"
	@echo "--> the failure message carries the key paths, never the values"
	@if grep -q 'LEAK-CANARY-VALUE' $(VERIFY_TMP)/vs-forbid.out; then echo "FAIL: the guard's message leaked a credential value"; exit 1; else echo "ok: no value in the message"; fi
	@echo "--> a single inline key is enough to fail, and is the only one named"
	@if $(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set gitops.forbidInlineSecrets=true --set kagent.oauth2-proxy.config.clientSecret=LEAK-CANARY-VALUE >$(VERIFY_TMP)/vs-one.out 2>&1; then \
		echo "FAIL: one inline key passed the guard"; exit 1; fi
	@grep -q 'kagent.oauth2-proxy.config.clientSecret' $(VERIFY_TMP)/vs-one.out || { echo "FAIL: the single key was not named"; cat $(VERIFY_TMP)/vs-one.out; exit 1; }
	@if grep -q 'klausGateway.slack.botToken' $(VERIFY_TMP)/vs-one.out; then echo "FAIL: an unset key was named"; exit 1; fi
	@echo "ok: single key"
	@echo "--> forbidInlineSecrets: true with referenced Secrets renders, and no child HelmRelease carries a credential"
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set gitops.forbidInlineSecrets=true $(REFERENCED_SECRET_SETS) >$(VERIFY_TMP)/vs-ref.out 2>&1 || { cat $(VERIFY_TMP)/vs-ref.out; exit 1; }
	@if grep -E '^\s*(apiKey|clientSecret|cookieSecret|botToken|signingSecret|appToken|stateKey|storeKey|registrationToken|encryptionKeyValue|password): ' $(VERIFY_TMP)/vs-ref.out | grep -vqE ': ""$$'; then \
		echo "FAIL: a child HelmRelease still carries a non-empty credential key:"; grep -nE '^\s*(apiKey|clientSecret|cookieSecret|botToken|signingSecret|appToken|stateKey|storeKey|registrationToken|encryptionKeyValue|password): ' $(VERIFY_TMP)/vs-ref.out | grep -vE ': ""$$'; exit 1; fi
	@grep -q 'existingSecret: klaus-gateway-obo-keys' $(VERIFY_TMP)/vs-ref.out || { echo "FAIL: klausGateway.obo.existingSecret was not forwarded to the klaus-gateway release"; exit 1; }
	@grep -q 'existingSecret: kagent-oauth2-proxy-credentials' $(VERIFY_TMP)/vs-ref.out || { echo "FAIL: kagent.oauth2-proxy.config.existingSecret was not forwarded"; exit 1; }
	@echo "ok: referenced Secrets render clean"
	@echo "--> the flag itself is meta-package plumbing and is not forwarded to any child release"
	@if grep -q 'forbidInlineSecrets' $(VERIFY_TMP)/vs-ref.out; then echo "FAIL: gitops.forbidInlineSecrets leaked into a child HelmRelease's values"; exit 1; else echo "ok: flag not forwarded"; fi

.PHONY: verify-login-connector
verify-login-connector: ## Assert gitops.forbidPinnedLoginConnector: off by default a pinned connectorId renders and reaches the muster release, on it fails the render naming the key, on with an empty or absent connectorId renders, and the knob reaches no child release.
	@echo "====> $@ ($(CHART_DIR))"
	@echo "--> default (forbidPinnedLoginConnector: false): a pinned connectorId renders and reaches the muster release (the pre-existing behavior)"
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set muster.muster.oauth.server.dex.connectorId=pinned-connector >$(VERIFY_TMP)/vlc-default.out 2>&1 || { cat $(VERIFY_TMP)/vlc-default.out; exit 1; }
	@grep -q 'connectorId: pinned-connector' $(VERIFY_TMP)/vlc-default.out || { echo "FAIL: the pinned connectorId did not reach the muster HelmRelease (test setup)"; exit 1; }
	@echo "ok: default render unchanged"
	@echo "--> forbidPinnedLoginConnector: true with a pinned connectorId fails, naming the key"
	@if $(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set gitops.forbidPinnedLoginConnector=true --set muster.muster.oauth.server.dex.connectorId=pinned-connector >$(VERIFY_TMP)/vlc-forbid.out 2>&1; then \
		echo "FAIL: the pinned-connector guard did not fire"; exit 1; fi
	@grep -q "gitops.forbidPinnedLoginConnector is true" $(VERIFY_TMP)/vlc-forbid.out || { echo "FAIL: the render failed for the wrong reason"; cat $(VERIFY_TMP)/vlc-forbid.out; exit 1; }
	@grep -q "muster.muster.oauth.server.dex.connectorId" $(VERIFY_TMP)/vlc-forbid.out || { echo "FAIL: the guard did not name the key"; cat $(VERIFY_TMP)/vlc-forbid.out; exit 1; }
	@if grep -q 'pinned-connector' $(VERIFY_TMP)/vlc-forbid.out; then echo "FAIL: the guard's message repeated the pinned value"; exit 1; fi
	@echo "ok: guard fires naming the key"
	@echo "--> forbidPinnedLoginConnector: true with no pin renders (connectorId absent, and set to the empty string)"
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set gitops.forbidPinnedLoginConnector=true >$(VERIFY_TMP)/vlc-none.out 2>&1 || { cat $(VERIFY_TMP)/vlc-none.out; exit 1; }
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set gitops.forbidPinnedLoginConnector=true --set muster.muster.oauth.server.dex.connectorId="" >$(VERIFY_TMP)/vlc-empty.out 2>&1 || { cat $(VERIFY_TMP)/vlc-empty.out; exit 1; }
	@echo "ok: no pin renders"
	@echo "--> the knob itself is meta-package plumbing and is not forwarded to any child release"
	@if grep -q 'forbidPinnedLoginConnector' $(VERIFY_TMP)/vlc-none.out; then echo "FAIL: gitops.forbidPinnedLoginConnector leaked into a child HelmRelease's values"; exit 1; else echo "ok: knob not forwarded"; fi

.PHONY: verify-meta
# The meta chart's render assertions run with the bundled Flux engine OFF (the
# fleet's value): the pure-renderer rule holds for the platform objects, and
# the engine's own objects (operator, FluxInstance, identities, hooks, CRDs)
# are asserted by verify-engine in both shapes.
ENGINE_OFF := --set components.flux.enabled=false
.PHONY: verify-meta
verify-meta: ## Assert the app-of-apps meta-package render (pure renderer with the engine off, ranges as values, Flux the only engine, pinned BOM).
	@echo "====> $@ ($(CHART_DIR))"
	@echo "--> Chart.yaml's only dependency is the flux-engine subchart, conditional on components.flux.enabled; no component pin"
	@if ! grep -q '^dependencies:' $(CHART_DIR)/Chart.yaml; then \
		echo "FAIL: Chart.yaml declares no dependencies; the flux-engine subchart must be one"; exit 1; \
	elif [ "$$(sed -n '/^dependencies:/,$$p' $(CHART_DIR)/Chart.yaml | grep -c '^  - name: ')" != "1" ] || ! sed -n '/^dependencies:/,$$p' $(CHART_DIR)/Chart.yaml | grep -q '^  - name: flux-engine$$'; then \
		echo "FAIL: Chart.yaml dependencies must be exactly flux-engine — components are values (versionRange), never package-time pins"; sed -n '/^dependencies:/,$$p' $(CHART_DIR)/Chart.yaml; exit 1; \
	elif ! sed -n '/^dependencies:/,$$p' $(CHART_DIR)/Chart.yaml | grep -q 'condition: components.flux.enabled'; then \
		echo "FAIL: the flux-engine dependency is not conditional on components.flux.enabled"; exit 1; \
	else echo "ok: one dependency, flux-engine, conditional, not a component"; fi
	@echo "--> flux engine renders OCIRepository + HelmRelease with version RANGES + app-owned CRDs"
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml $(ENGINE_OFF) >$(VERIFY_TMP)/ap-flux.out 2>&1 || { cat $(VERIFY_TMP)/ap-flux.out; exit 1; }
	@grep -q 'kind: OCIRepository' $(VERIFY_TMP)/ap-flux.out || { echo "FAIL: no OCIRepository"; exit 1; }
	@grep -q 'kind: HelmRelease'   $(VERIFY_TMP)/ap-flux.out || { echo "FAIL: no HelmRelease"; exit 1; }
	@grep -q 'semver: "0.4.x"'     $(VERIFY_TMP)/ap-flux.out || { echo "FAIL: valkey range not rendered as a value"; exit 1; }
	@grep -q 'name: agent-platform-connectivity' $(VERIFY_TMP)/ap-flux.out || { echo "FAIL: connectivity release missing"; exit 1; }
	@grep -qE '^  name: dicebear$$' $(VERIFY_TMP)/ap-flux.out || { echo "FAIL: dicebear avatar component not rendered"; exit 1; }
	@if grep -q 'platform-crds' $(VERIFY_TMP)/ap-flux.out; then echo "FAIL: retired platform-crds bundle still referenced"; exit 1; else echo "ok: no platform-crds bundle (app-owned CRDs)"; fi
	@grep -q 'crds: CreateReplace' $(VERIFY_TMP)/ap-flux.out || { echo "FAIL: app-owned CRDs (crds: CreateReplace) not rendered"; exit 1; }
	@grep -qE '^    - name: agentgateway$$' $(VERIFY_TMP)/ap-flux.out || { echo "FAIL: a CR consumer no longer dependsOn its CRD-owning component (agentgateway)"; exit 1; }
	@echo "--> kagent's first install does not wait for the controller (it mounts the CNPG Secret connectivity renders, and connectivity dependsOn kagent)"
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml $(ENGINE_OFF) --set components.kagent.enabled=true >$(VERIFY_TMP)/ap-kag.out 2>&1 || { cat $(VERIFY_TMP)/ap-kag.out; exit 1; }
	@python3 -c 'import re,sys; docs=open("$(VERIFY_TMP)/ap-kag.out").read().split("\n---\n"); hr=[d for d in docs if "kind: HelmRelease" in d and re.search(r"^  name: kagent$$", d, re.M)]; sys.exit("FAIL: kagent HelmRelease not rendered") if not hr else None; waived=[re.search(r"^  name: (.*)$$", d, re.M).group(1) for d in docs if "kind: HelmRelease" in d and "disableWait: true" in d and not (re.search(r"^  name: muster$$", d, re.M) and "gatewayIdentity:" in d) and not re.search(r"^  name: default-agent$$", d, re.M)]; sys.exit("FAIL: a component install no longer waits for its workload: "+", ".join(waived)+" (kagent and substrate depend on the connectivity release, whose hooks mint what their pods start against, so every install waits)") if waived else print("ok: every component install waits for its workload (no install.disableWait), but the default agent'"'"'s, whose Agent reports its own readiness (components.default-agent.disableWait), and muster while its credential provider mounts the certificates of a substrate release not Ready yet (giantswarm/agent-platform#1107)")'
	@echo "ok: flux render"
	@echo "--> agentgateway 2.x wiring: forwarded values are FLAT and carry no umbrella-only key"
	@./tests/verify-agentgateway-wiring.py $(VERIFY_TMP)/ap-flux.out
	@$(FLOORS) floor agentgateway --min 2.8.25 >/dev/null || { echo "FAIL: components.agentgateway.versionRange must floor at or above 2.8.25 (the first packaging release whose values schema admits keys inside controller.podDisruptionBudget, giantswarm/agentgateway#139; the agentgateway block sets the controller's budget)"; exit 1; }
	@grep -qF "semver: \"$$($(FLOORS) range agentgateway)\"" $(VERIFY_TMP)/ap-flux.out || { echo "FAIL: the agentgateway OCIRepository does not carry components.agentgateway.versionRange"; exit 1; }
	@echo "ok: agentgateway 2.x wiring"
	@echo "--> the kagent line's wiring: kagent + kagent-crds on the line's release range, one build (tag + Harness digest), flat forwarded values with no umbrella-only or retired key"
	@./tests/verify-kagent-wiring.py $(VERIFY_TMP)/ap-flux.out
	@echo "--> drift detection leaves the pod-certificate workloads' volumes to Helm (helm-controller before 1.4 strips podCertificate, giantswarm/agent-platform#879)"
	@HELM="$(HELM)" ./tests/verify-drift-podcertificate.py $(CHART_DIR)
	@if $(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml $(ENGINE_OFF) --set components.kagent-crds.enabled=false >$(VERIFY_TMP)/ap-kag-crds.out 2>&1; then \
		echo "FAIL: kagent on with kagent-crds off rendered; the controller would run without its CRDs"; exit 1; \
	elif ! grep -q "components.kagent-crds.enabled is not" $(VERIFY_TMP)/ap-kag-crds.out; then \
		echo "FAIL: the kagent-crds guard failed for the wrong reason"; cat $(VERIFY_TMP)/ap-kag-crds.out; exit 1; \
	else echo "ok: kagent on without kagent-crds is refused"; fi
	@echo "ok: the kagent line's wiring"
	@echo "--> the substrate release fits a cold atelet roll (spec.timeout 15m) and retries a failed upgrade every 5m instead of rolling back (RetryOnFailure, no remediation; giantswarm/agent-platform#1367); every other child on the default timeout and gitops.retries"
	@python3 tests/verify-helmrelease-timeout.py $(VERIFY_TMP)/ap-kag.out
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml $(ENGINE_OFF) --set components.kagent.enabled=true --set gitops.retries=0 >$(VERIFY_TMP)/ap-hr-retries.out 2>&1 || { cat $(VERIFY_TMP)/ap-hr-retries.out; exit 1; }
	@python3 tests/verify-helmrelease-timeout.py $(VERIFY_TMP)/ap-hr-retries.out 0
	@echo "--> components.substrate.upgradeStrategy=null brings back rollback remediation on gitops.retries (UPGRADE.md's opt-out)"
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml $(ENGINE_OFF) --set components.kagent.enabled=true --set components.substrate.upgradeStrategy=null >$(VERIFY_TMP)/ap-hr-remediate.out 2>&1 || { cat $(VERIFY_TMP)/ap-hr-remediate.out; exit 1; }
	@python3 tests/verify-helmrelease-timeout.py $(VERIFY_TMP)/ap-hr-remediate.out 5 remediate
	@echo "--> PURE app-of-apps (engine off): root emits ONLY OCIRepository + HelmRelease as release objects (no raw CRs, no hook)"
	@python3 -c 'import re,sys; docs=open("$(VERIFY_TMP)/ap-flux.out").read().split("\n---\n"); bad=[re.search(r"^kind: (\S+)$$", d, re.M).group(1) for d in docs if re.search(r"^kind: ", d, re.M) and "helm.sh/hook:" not in d and not re.search(r"^kind: (OCIRepository|HelmRelease)$$", d, re.M)]; sys.exit("FAIL: root rendered a non-app-of-apps kind: " + ", ".join(bad)) if bad else print("ok: pure renderer (only OCIRepository/HelmRelease besides the hooks)")'
	@echo "--> Flux is the only engine: the render carries no argoproj.io object"
	@if grep -q 'argoproj.io' $(VERIFY_TMP)/ap-flux.out; then \
		echo "FAIL: an argoproj.io object rendered; the Argo render engine was removed"; grep -n 'argoproj.io' $(VERIFY_TMP)/ap-flux.out; exit 1; \
	else echo "ok: no argoproj.io object"; fi
	@echo "--> gitops.engine=argo is refused by the schema (enum: flux)"
	@if $(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml $(ENGINE_OFF) --set gitops.engine=argo >$(VERIFY_TMP)/ap-argo.out 2>&1; then \
		echo "FAIL: gitops.engine=argo rendered; the Argo render engine was removed"; exit 1; \
	elif ! grep -q "gitops" $(VERIFY_TMP)/ap-argo.out || ! grep -q "flux" $(VERIFY_TMP)/ap-argo.out; then \
		echo "FAIL: gitops.engine=argo failed for the wrong reason (expected the schema enum naming flux)"; cat $(VERIFY_TMP)/ap-argo.out; exit 1; \
	else echo "ok: argo refused by the schema"; fi
	@echo "--> gitops.engine=argo is refused by the template guard too, naming flux as the only engine"
	@if $(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml $(ENGINE_OFF) --set gitops.engine=argo --skip-schema-validation >$(VERIFY_TMP)/ap-argo-guard.out 2>&1; then \
		echo "FAIL: gitops.engine=argo rendered past the schema; the template guard is gone"; exit 1; \
	elif ! grep -q "gitops.engine=argo is not supported; flux is the only engine" $(VERIFY_TMP)/ap-argo-guard.out; then \
		echo "FAIL: gitops.engine=argo failed for the wrong reason (expected the guard message)"; cat $(VERIFY_TMP)/ap-argo-guard.out; exit 1; \
	else echo "ok: argo refused by the guard"; fi
	@echo "--> gitops.argo.* is gone: the schema rejects the key"
	@if $(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml $(ENGINE_OFF) --set gitops.argo.project=x >$(VERIFY_TMP)/ap-argo-vals.out 2>&1; then \
		echo "FAIL: gitops.argo.project passed the schema"; exit 1; \
	elif ! grep -q "argo" $(VERIFY_TMP)/ap-argo-vals.out; then \
		echo "FAIL: gitops.argo.project failed for the wrong reason"; cat $(VERIFY_TMP)/ap-argo-vals.out; exit 1; \
	else echo "ok: gitops.argo.* refused by the schema"; fi
	@echo "--> gitops.engine: flux set explicitly renders exactly the default"
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml $(ENGINE_OFF) --set gitops.engine=flux >$(VERIFY_TMP)/ap-flux-explicit.out 2>&1 || { cat $(VERIFY_TMP)/ap-flux-explicit.out; exit 1; }
	@cmp -s $(VERIFY_TMP)/ap-flux.out $(VERIFY_TMP)/ap-flux-explicit.out || { echo "FAIL: an explicit gitops.engine=flux renders differently from the default"; exit 1; }
	@echo "ok: explicit flux"
	@echo "--> bogus engine must fail (schema, then the guard behind it)"
	@if $(HELM) template t $(CHART_DIR) $(ENGINE_OFF) --set gitops.engine=bogus >$(VERIFY_TMP)/ap-eng.out 2>&1; then \
		echo "FAIL: engine guard did not fire"; exit 1; \
	elif ! grep -q "flux" $(VERIFY_TMP)/ap-eng.out; then \
		echo "FAIL: engine schema check failed for the wrong reason"; cat $(VERIFY_TMP)/ap-eng.out; exit 1; \
	else echo "ok: engine schema"; fi
	@if $(HELM) template t $(CHART_DIR) $(ENGINE_OFF) --set gitops.engine=bogus --skip-schema-validation >$(VERIFY_TMP)/ap-eng-guard.out 2>&1; then \
		echo "FAIL: engine guard did not fire past the schema"; exit 1; \
	elif ! grep -q "flux is the only engine" $(VERIFY_TMP)/ap-eng-guard.out; then \
		echo "FAIL: engine guard failed for the wrong reason"; cat $(VERIFY_TMP)/ap-eng-guard.out; exit 1; \
	else echo "ok: engine guard"; fi
	@echo "--> customer BOM pins every range to an exact version"
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml -f $(CHART_DIR)/examples/customer-bom.yaml $(ENGINE_OFF) >$(VERIFY_TMP)/ap-bom.out 2>&1 || { cat $(VERIFY_TMP)/ap-bom.out; exit 1; }
	@$(FLOORS) bom
	@grep -qF "semver: \"$$($(FLOORS) pin muster)\"" $(VERIFY_TMP)/ap-bom.out || { echo "FAIL: the BOM's muster pin did not reach its OCIRepository"; exit 1; }
	@if grep -qE 'semver: "[0-9]+\.x"' $(VERIFY_TMP)/ap-bom.out; then echo "FAIL: BOM still contains an unpinned x-range"; exit 1; fi
	@echo "ok: customer BOM pinned"
	@echo "--> gitops.namespace routes the Flux CRs to an exempt ns, targetNamespace routes workloads"
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml $(ENGINE_OFF) --set gitops.namespace=flux-giantswarm --set gitops.targetNamespace=agent-platform >$(VERIFY_TMP)/ap-ns.out 2>&1 || { cat $(VERIFY_TMP)/ap-ns.out; exit 1; }
	@python3 -c 'import re,sys; docs=open("$(VERIFY_TMP)/ap-ns.out").read().split("\n---\n"); bad=[(re.search(r"^kind: (\S+)$$", d, re.M).group(1), re.search(r"^  namespace: (\S+)$$", d, re.M).group(1)) for d in docs if re.search(r"^kind: (OCIRepository|HelmRelease)$$", d, re.M) and re.search(r"^  namespace: (\S+)$$", d, re.M) and re.search(r"^  namespace: (\S+)$$", d, re.M).group(1) != "flux-giantswarm"]; sys.exit("FAIL: a rendered CR is not in the gitops.namespace: " + str(bad)) if bad else print("ok: all CRs in flux-giantswarm (the hook Jobs stay in the release namespace, where Helm runs them)")'
	@grep -q 'targetNamespace: agent-platform' $(VERIFY_TMP)/ap-ns.out || { echo "FAIL: HelmRelease targetNamespace not routed"; exit 1; }
	@echo "ok: gitops namespace routing"
	@echo "--> components.<name>.enabled=false skips that component's release"
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml $(ENGINE_OFF) --set components.kagent.enabled=false >$(VERIFY_TMP)/ap-noc.out 2>&1 || { cat $(VERIFY_TMP)/ap-noc.out; exit 1; }
	@if grep -qE '^  name: kagent$$' $(VERIFY_TMP)/ap-noc.out; then echo "FAIL: kagent still rendered when disabled"; exit 1; else echo "ok: kagent component skipped"; fi
	@grep -q 'name: muster' $(VERIFY_TMP)/ap-noc.out || { echo "FAIL: disabling kagent dropped other components"; exit 1; }
	@echo "--> a dependsOn ref to a disabled component is dropped (no dangling dependency)"
	@if grep -qE '^    - name: kagent$$' $(VERIFY_TMP)/ap-noc.out; then echo "FAIL: connectivity still dependsOn disabled kagent (would block forever)"; exit 1; else echo "ok: dangling dependsOn dropped"; fi
	@echo "--> the meta chart forwards the RESOLVED enablement to the connectivity chart"
	@python3 tests/verify-component-enablement.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "ok: a disabled component renders neither a release nor its wiring"
	@echo "--> schema symmetry: every key the connectivity chart declares is settable through the meta chart and every key the meta chart forwards is declared by connectivity — nested keys included, not only the top level"
	@python3 tests/verify-schema-symmetry.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "--> the symmetry check has teeth both ways: a nested key one schema lacks fails it, naming the path"
	@python3 -c 'import json; s=json.load(open("$(CHART_DIR)/values.schema.json")); del s["properties"]["gateway"]["properties"]["parameters"]["properties"]["dataPlaneResources"]; json.dump(s, open("$(VERIFY_TMP)/ap-sym-meta.json", "w"))'
	@if python3 tests/verify-schema-symmetry.py $(CHART_DIR) $(CONNECTIVITY_DIR) --meta-schema $(VERIFY_TMP)/ap-sym-meta.json >$(VERIFY_TMP)/ap-sym-neg-meta.out 2>&1; then \
		echo "FAIL: the symmetry check passed a meta schema without gateway.parameters.dataPlaneResources (the #303 shape)"; exit 1; \
	elif ! grep -q 'gateway.parameters.dataPlaneResources' $(VERIFY_TMP)/ap-sym-neg-meta.out; then \
		echo "FAIL: the symmetry check failed for the wrong reason"; cat $(VERIFY_TMP)/ap-sym-neg-meta.out; exit 1; \
	else echo "ok: a nested connectivity key the meta schema lacks fails, naming gateway.parameters.dataPlaneResources"; fi
	@python3 -c 'import json; s=json.load(open("$(CONNECTIVITY_DIR)/values.schema.json")); del s["properties"]["gateway"]["properties"]["parameters"]["properties"]["dataPlaneEnv"]; json.dump(s, open("$(VERIFY_TMP)/ap-sym-conn.json", "w"))'
	@if python3 tests/verify-schema-symmetry.py $(CHART_DIR) $(CONNECTIVITY_DIR) --connectivity-schema $(VERIFY_TMP)/ap-sym-conn.json >$(VERIFY_TMP)/ap-sym-neg-conn.out 2>&1; then \
		echo "FAIL: the symmetry check passed a connectivity schema without gateway.parameters.dataPlaneEnv"; exit 1; \
	elif ! grep -q 'gateway.parameters.dataPlaneEnv' $(VERIFY_TMP)/ap-sym-neg-conn.out; then \
		echo "FAIL: the symmetry check failed for the wrong reason"; cat $(VERIFY_TMP)/ap-sym-neg-conn.out; exit 1; \
	else echo "ok: a nested meta key the connectivity schema lacks fails, naming gateway.parameters.dataPlaneEnv"; fi
	@echo "--> mirrored defaults: the meta chart's copy of every networkPolicy fqdns / cidrs list and port, of every leaf of the modelServing namespace, serving, cache, policies, prepull, modelImages and imageVerification blocks of the clusterManager prewarmPriorityClass block, of the agentgateway data plane's resource budget and of kagent's MCP server registration, equals the connectivity chart's default — the forwarded copy shadows the child's (#522, #525, #537, #539, #545, #551, #552, #565)"
	@python3 tests/verify-mirrored-values.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "--> the mirrored-defaults check has teeth: a meta prewarm PriorityClass under another name fails it, naming the path"
	@python3 -c 'import yaml; v=yaml.safe_load(open("$(CHART_DIR)/values.yaml")); v["clusterManager"]["prewarmPriorityClass"]["name"]="other-placeholder"; yaml.safe_dump(v, open("$(VERIFY_TMP)/ap-mirror-meta-pc.yaml", "w"))'
	@if python3 tests/verify-mirrored-values.py $(CHART_DIR) $(CONNECTIVITY_DIR) --meta-values $(VERIFY_TMP)/ap-mirror-meta-pc.yaml >$(VERIFY_TMP)/ap-mirror-neg-pc.out 2>&1; then \
		echo "FAIL: the mirrored-defaults check passed a meta chart whose clusterManager.prewarmPriorityClass.name differs (every pool's placeholder would name a class the installation lacks)"; exit 1; \
	elif ! grep -q 'clusterManager.prewarmPriorityClass.name' $(VERIFY_TMP)/ap-mirror-neg-pc.out; then \
		echo "FAIL: the mirrored-defaults check failed for the wrong reason"; cat $(VERIFY_TMP)/ap-mirror-neg-pc.out; exit 1; \
	else echo "ok: a mirrored class name that differs fails, naming clusterManager.prewarmPriorityClass.name"; fi
	@echo "--> the mirrored-defaults check has teeth: a meta kagent MCP description reworded in one chart only fails it, naming the path"
	@python3 -c 'import yaml; v=yaml.safe_load(open("$(CHART_DIR)/values.yaml")); v["kagent"]["controllerRoute"]["mcp"]["description"]="Reworded"; yaml.safe_dump(v, open("$(VERIFY_TMP)/ap-mirror-meta-kagent.yaml", "w"))'
	@if python3 tests/verify-mirrored-values.py $(CHART_DIR) $(CONNECTIVITY_DIR) --meta-values $(VERIFY_TMP)/ap-mirror-meta-kagent.yaml >$(VERIFY_TMP)/ap-mirror-neg-kagent.out 2>&1; then \
		echo "FAIL: the mirrored-defaults check passed a meta chart whose kagent.controllerRoute.mcp.description differs (every installation would render the meta chart's copy)"; exit 1; \
	elif ! grep -q 'kagent.controllerRoute.mcp.description' $(VERIFY_TMP)/ap-mirror-neg-kagent.out; then \
		echo "FAIL: the mirrored-defaults check failed for the wrong reason"; cat $(VERIFY_TMP)/ap-mirror-neg-kagent.out; exit 1; \
	else echo "ok: a mirrored kagent MCP description that differs fails, naming kagent.controllerRoute.mcp.description"; fi
	@echo "--> the mirrored-defaults check has teeth: a meta env list short of its entry fails it, naming the path"
	@python3 -c 'import yaml; v=yaml.safe_load(open("$(CHART_DIR)/values.yaml")); v["modelServing"]["policies"]["env"].pop(); yaml.safe_dump(v, open("$(VERIFY_TMP)/ap-mirror-meta-env.yaml", "w"))'
	@if python3 tests/verify-mirrored-values.py $(CHART_DIR) $(CONNECTIVITY_DIR) --meta-values $(VERIFY_TMP)/ap-mirror-meta-env.yaml >$(VERIFY_TMP)/ap-mirror-neg-env.out 2>&1; then \
		echo "FAIL: the mirrored-defaults check passed a meta chart whose modelServing.policies.env lacks the HF_HUB_DISABLE_XET entry (the connectivity release would render without it)"; exit 1; \
	elif ! grep -q 'modelServing.policies.env' $(VERIFY_TMP)/ap-mirror-neg-env.out; then \
		echo "FAIL: the mirrored-defaults check failed for the wrong reason"; cat $(VERIFY_TMP)/ap-mirror-neg-env.out; exit 1; \
	else echo "ok: a mirrored env list short of one entry fails, naming modelServing.policies.env"; fi
	@echo "--> the mirrored-defaults check has teeth: a meta list short of one entry fails it, naming the path"
	@python3 -c 'import yaml; v=yaml.safe_load(open("$(CHART_DIR)/values.yaml")); v["modelServing"]["networkPolicy"]["huggingFace"]["fqdns"].pop(); yaml.safe_dump(v, open("$(VERIFY_TMP)/ap-mirror-meta.yaml", "w"))'
	@if python3 tests/verify-mirrored-values.py $(CHART_DIR) $(CONNECTIVITY_DIR) --meta-values $(VERIFY_TMP)/ap-mirror-meta.yaml >$(VERIFY_TMP)/ap-mirror-neg.out 2>&1; then \
		echo "FAIL: the mirrored-defaults check passed a meta chart whose modelServing.networkPolicy.huggingFace.fqdns lacks the CDN pattern (the 4.28.17 shape)"; exit 1; \
	elif ! grep -q 'modelServing.networkPolicy.huggingFace.fqdns' $(VERIFY_TMP)/ap-mirror-neg.out; then \
		echo "FAIL: the mirrored-defaults check failed for the wrong reason"; cat $(VERIFY_TMP)/ap-mirror-neg.out; exit 1; \
	else echo "ok: a mirrored list short of one entry fails, naming modelServing.networkPolicy.huggingFace.fqdns"; fi
	@echo "--> gateway.parameters.dataPlaneResources is settable through the meta chart and the override reaches the connectivity release (#303)"
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml $(ENGINE_OFF) --set gateway.parameters.dataPlaneResources.limits.ephemeral-storage=1Gi >$(VERIFY_TMP)/ap-dpr.out 2>&1 || { cat $(VERIFY_TMP)/ap-dpr.out; exit 1; }
	@python3 -c 'import re,sys; docs=open("$(VERIFY_TMP)/ap-dpr.out").read().split("\n---\n"); hr=[d for d in docs if "kind: HelmRelease" in d and re.search(r"^  name: agent-platform-connectivity$$", d, re.M)]; sys.exit("FAIL: connectivity HelmRelease not rendered") if not hr else None; v=hr[0][hr[0].index("\n  values:\n"):]; sys.exit("FAIL: dataPlaneResources did not reach the connectivity release values") if "dataPlaneResources:" not in v else None; sys.exit("FAIL: the 1Gi override did not reach the connectivity release (still the 512Mi default)") if "ephemeral-storage: 1Gi" not in v or "ephemeral-storage: 512Mi" in v else print("ok: the override reaches the connectivity release (limits.ephemeral-storage: 1Gi, the 512Mi default replaced)")'
	@echo "--> connectivity chart owns the wiring (renders an HTTPRoute)"
	@$(HELM) template t $(CONNECTIVITY_DIR) -f $(CONNECTIVITY_DIR)/ci/ci-values.yaml >$(VERIFY_TMP)/ap-conn.out 2>&1 || { cat $(VERIFY_TMP)/ap-conn.out; exit 1; }
	@grep -q 'kind: HTTPRoute' $(VERIFY_TMP)/ap-conn.out || { echo "FAIL: connectivity did not render the muster HTTPRoute"; exit 1; }
	@echo "ok: connectivity wiring"
	@echo "meta-package render verified."

# LLM routing on, with the agentgateway data plane the listener rides on.
LLM_VM := $(VM) --set llmRouting.enabled=true
# The serving slice on (the llm-d control plane and the models namespace), for the served models' LLM endpoint.
SERVING_ON := --set components.modelServing.enabled=true --set components.kserve-llmisvc-crd.enabled=true --set components.kserve-llmisvc-resources.enabled=true --set modelServing.namespace.name=model-serving
# cluster-manager on and the serving slice off: a GPU node pool's topology, where the slice comes as a second release of the chart and model-manager's kserve backend from cluster-manager. cluster-manager's resource server needs the platform identity.
LLM_POOL_ON := --set components.cluster-manager.enabled=true --set global.domain=ex.test --set global.identity.issuerUrl=https://dex.ex.test --set global.identity.clientId=platform --set global.identity.existingSecret=platform-oauth
# The parents every model of the LLM endpoint attaches to, as sorted JSON: the data plane's LLM listener, and the external route with llmRouting.external.
LLM_PARENT_LISTENER := {"group": "gateway.networking.k8s.io", "kind": "Gateway", "name": "agentgateway", "namespace": "default", "sectionName": "llm"}
LLM_PARENT_EXTERNAL := {"group": "gateway.networking.k8s.io", "kind": "HTTPRoute", "name": "agent-platform-connectivity-llm-external", "namespace": "default"}
# A root model route's matches and its one backend, the model router, as sorted JSON.
LLM_ROOT_MATCH := [[{"path": {"type": "PathPrefix", "value": "/"}}]]
LLM_ROUTER := [{"group": "agentgateway.dev", "kind": "AgentgatewayModel", "name": "*"}]
# Each AgentgatewayModel of a render: its name and parentRefs (sorted JSON), one per line.
LLM_MODEL_PARENTS := python3 -c 'import sys,json,yaml; [print(d["metadata"]["name"], json.dumps(d["spec"]["parentRefs"], sort_keys=True)) for d in yaml.safe_load_all(open(sys.argv[1])) if d and d.get("kind")=="AgentgatewayModel"]'
# The LLMEndpoint document of a render: the <name>-llm-endpoint ConfigMap's discovery label and its llm-endpoint.yaml parsed (sorted JSON); nothing when it does not render.
LLM_ENDPOINT_DOC := python3 -c 'import sys,json,yaml; [print(d["metadata"]["labels"].get("agent-platform.giantswarm.io/llm-endpoint"), json.dumps(yaml.safe_load(d["data"]["llm-endpoint.yaml"]), sort_keys=True)) for d in yaml.safe_load_all(open(sys.argv[1])) if d and d.get("kind")=="ConfigMap" and d["metadata"]["name"]=="agent-platform-connectivity-llm-endpoint"]'
# An HTTPRoute of a render, by name: its parentRefs' sectionNames (- for none), its rules' matches and its backendRefs (sorted JSON).
LLM_ROUTE := python3 -c 'import sys,json,yaml; [print(",".join(p.get("sectionName", "-") for p in d["spec"]["parentRefs"]), json.dumps([r.get("matches") for r in d["spec"]["rules"]], sort_keys=True), json.dumps([b for r in d["spec"]["rules"] for b in r["backendRefs"]], sort_keys=True)) for d in yaml.safe_load_all(open(sys.argv[1])) if d and d.get("kind")=="HTTPRoute" and d["metadata"]["name"]==sys.argv[2]]'
# The data-plane Gateway's listeners of a render, name:port:protocol:allowedRoutes.namespaces.from[:kinds], space-separated
# (kinds: the allowedRoutes.kinds, comma-separated, when the listener names any).
LLM_LISTENERS := python3 -c 'import sys,yaml; [print(" ".join("%s:%s:%s:%s%s" % (l["name"], l["port"], l["protocol"], l.get("allowedRoutes", {}).get("namespaces", {}).get("from", ""), "".join(":" + ",".join(k["kind"] for k in l["allowedRoutes"]["kinds"]) for _ in [0] if l.get("allowedRoutes", {}).get("kinds"))) for l in d["spec"]["listeners"])) for d in yaml.safe_load_all(open(sys.argv[1])) if d and d.get("kind")=="Gateway" and d["metadata"]["name"]=="agentgateway"]'
# The AgentgatewayPolicies of a render with a backend.ai section (the retired routes map), one name per line.
LLM_AI_POLICIES := python3 -c 'import sys,yaml; [print(d["metadata"]["name"]) for d in yaml.safe_load_all(open(sys.argv[1])) if d and d.get("kind")=="AgentgatewayPolicy" and "ai" in (d["spec"].get("backend") or {})]'
# The data-plane network policy of a render (either flavour).
DATAPLANE_DOC := awk '/^  name: agent-platform-connectivity-dataplane$$/{f=1} f&&/^---/{exit} f'
# The LLMEndpoint document without and with llmRouting.external, as LLM_ENDPOINT_DOC prints it.
LLM_ENDPOINT_IN := true {"apiVersion": "agent-platform.giantswarm.io/v1alpha1", "kind": "LLMEndpoint", "spec": {"endpoint": "http://agentgateway.default.svc.cluster.local:8081", "parentRefs": [$(LLM_PARENT_LISTENER)]}}
LLM_ENDPOINT_EXT := true {"apiVersion": "agent-platform.giantswarm.io/v1alpha1", "kind": "LLMEndpoint", "spec": {"endpoint": "http://agentgateway.default.svc.cluster.local:8081", "externalEndpoint": "https://llm.ex.test", "parentRefs": [$(LLM_PARENT_LISTENER), $(LLM_PARENT_EXTERNAL)]}}

.PHONY: verify-llm-routing
verify-llm-routing: ## Assert the llmRouting toggle: off renders nothing of the LLM path (the Gateway's metrics policy is not its — verify-metric-labels); on renders the listener and every provider model attached to it directly (llmRouting.models; no in-cluster HTTPRoute, no routes map, the retired pathPrefixes and routes keys refused), with llmRouting.external a root route (PathPrefix /) on the HTTPS listener with the chart's edge and on a listener of its own behind a public Gateway, and with a serving model-manager (this release's slice or a node pool's) the LLMEndpoint document, model-manager's Role on agentgatewaymodels and the data plane's egress to the served models (giantswarm/agent-platform#603); and the guards fire.
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@echo "--> off (default): no LLM listener, model, price ConfigMap, LLMEndpoint document, external route or model-manager Role"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.kagent.enabled=true >$(VERIFY_TMP)/vl-off.out 2>&1 || { cat $(VERIFY_TMP)/vl-off.out; exit 1; }
	@for pattern in 'AgentgatewayBackend' 'AgentgatewayModel' 'name: agent-platform-connectivity-llm$$' '^  backend:$$' 'sectionName: llm' 'model-catalog' 'modelCatalog' 'llm-endpoint' 'llm-external'; do \
		if grep -qE -- "$$pattern" $(VERIFY_TMP)/vl-off.out; then echo "FAIL: llmRouting is off but the render still contains $$pattern"; exit 1; fi; \
	done
	@if grep -qE '^      port: 8081$$' $(VERIFY_TMP)/vl-off.out; then echo "FAIL: the LLM listener renders with llmRouting off"; exit 1; fi
	@if grep -q 'name: agent-platform-connectivity-dashboard-llm-usage$$' $(VERIFY_TMP)/vl-off.out; then echo "FAIL: the LLM usage board renders with llmRouting off; every panel of it reads a series the LLM listener alone produces"; exit 1; fi
	@grep -q 'name: agent-platform-connectivity-dashboard-usage-by-person$$' $(VERIFY_TMP)/vl-off.out || { echo "FAIL: the Usage by person board is gated on llmRouting; it reads the data plane's request series, which exist without the LLM listener"; exit 1; }
	@echo "ok: nothing of the LLM path renders"
	@echo "--> off, agentgateway on: the Gateway's metrics policy renders all the same (the labels are not the LLM path's)"
	@grep -q 'name: agent-platform-connectivity-metrics$$' $(VERIFY_TMP)/vl-off.out || { echo "FAIL: the -metrics policy is gated on llmRouting; the controller route's metrics would carry no agent label without LLM routing"; exit 1; }
	@echo "ok: metrics policy independent of llmRouting"
	@echo "--> off, agentgateway on: this chart renders no PodMonitor of its own (the packaging chart's is the one scrape path) and the data-plane policy still admits the scrape port"
	@if grep -q 'kind: PodMonitor' $(VERIFY_TMP)/vl-off.out; then echo "FAIL: this chart renders a data-plane PodMonitor again; with the packaging chart's own monitor on, two monitors of the same pods double every data-plane series"; exit 1; fi
	@grep -A32 'name: agent-platform-connectivity-dataplane$$' $(VERIFY_TMP)/vl-off.out | grep -q '"15020"' || { echo "FAIL: the data-plane policy does not admit the scrape port; the PodMonitor target reports up=0 and every metric is lost"; exit 1; }
	@echo "ok: no monitor of our own + scrape port"
	@echo "--> off: the meta chart still turns the packaging chart's monitoring on (the MCP path's HTTP and tool-call series are not the LLM path's)"
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --api-versions monitoring.coreos.com/v1 >$(VERIFY_TMP)/vl-mon.out 2>&1 || { cat $(VERIFY_TMP)/vl-mon.out; exit 1; }
	@grep -A4 '^      monitoring:$$' $(VERIFY_TMP)/vl-mon.out | grep -q 'enabled: true' || { echo "FAIL: agentgateway.monitoring.enabled did not resolve on with monitoring served; the gateway would have no scrape and no board"; exit 1; }
	@grep -q 'observability.giantswarm.io/folder: Agent Platform' $(VERIFY_TMP)/vl-mon.out || { echo "FAIL: the dashboard ConfigMap lost its folder annotation; the board lands in the organization's General folder"; exit 1; }
	@grep -q 'observability.giantswarm.io/organization: Shared Org' $(VERIFY_TMP)/vl-mon.out || { echo "FAIL: the dashboard ConfigMap lost its organization annotation; customers would not see the board"; exit 1; }
	@echo "ok: monitoring on, board in Shared Org / Agent Platform"
	@echo "--> on: the llm listener, every provider model attached to it directly (no in-cluster HTTPRoute, no routes map), credential-free"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) --set components.kagent.enabled=true $(SUBSTRATE_ON) >$(VERIFY_TMP)/vl-on.out 2>&1 || { cat $(VERIFY_TMP)/vl-on.out; exit 1; }
	@$(LLM_LISTENERS) $(VERIFY_TMP)/vl-on.out | grep -q ' llm:8081:HTTP:Same:AgentgatewayModel' || { $(LLM_LISTENERS) $(VERIFY_TMP)/vl-on.out; echo "FAIL: no llm listener (8081, HTTP, AgentgatewayModels of the release namespace only) on the Gateway"; exit 1; }
	@if grep -q 'kind: AgentgatewayBackend' $(VERIFY_TMP)/vl-on.out; then echo "FAIL: an AgentgatewayBackend renders; the LLM path is the model router's AgentgatewayModels"; exit 1; fi
	@[ "$$($(LLM_MODEL_PARENTS) $(VERIFY_TMP)/vl-on.out)" = 'anthropic [$(LLM_PARENT_LISTENER)]' ] || { $(LLM_MODEL_PARENTS) $(VERIFY_TMP)/vl-on.out; echo "FAIL: the provider model is not attached to the data plane's LLM listener alone (Gateway agentgateway, sectionName llm); behind a route's path prefix the model router sees the path stripped and records no token or cost metrics"; exit 1; }
	@if grep -q '^  name: agent-platform-connectivity-llm$$' $(VERIFY_TMP)/vl-on.out; then echo "FAIL: the in-cluster LLM HTTPRoute or the routes-map policy (agent-platform-connectivity-llm) renders; agentgateway strips a route's PathPrefix before the model router, which then classifies nothing"; exit 1; fi
	@[ -z "$$($(LLM_AI_POLICIES) $(VERIFY_TMP)/vl-on.out)" ] || { echo "FAIL: an AgentgatewayPolicy carries backend.ai ($$($(LLM_AI_POLICIES) $(VERIFY_TMP)/vl-on.out)), the routes map; it overrides the model router's classification for every path it does not list"; exit 1; }
	@awk '/^kind: AgentgatewayModel$$/{f=1} f&&/^---/{exit} f' $(VERIFY_TMP)/vl-on.out >$(VERIFY_TMP)/vl-model.out
	@grep -q '^  name: anthropic$$' $(VERIFY_TMP)/vl-model.out && grep -q 'provider: Anthropic$$' $(VERIFY_TMP)/vl-model.out && grep -q 'model: "claude-\*"' $(VERIFY_TMP)/vl-model.out || { cat $(VERIFY_TMP)/vl-model.out; echo "FAIL: the default model is not AgentgatewayModel anthropic, provider Anthropic, match claude-*"; exit 1; }
	@grep -q 'baseURL: "https://api.anthropic.com/v1"' $(VERIFY_TMP)/vl-model.out || { echo "FAIL: the provider model has no baseURL with the version path; agentgateway 2.1 would send Anthropic /messages (404)"; exit 1; }
	@if grep -qE '^  (policies|custom):' $(VERIFY_TMP)/vl-model.out; then echo "FAIL: the provider model carries a policy or custom settings; the gateway holds no credential"; exit 1; fi
	@echo "ok: listener + listener-attached, credential-free provider model; no in-cluster route or routes map"
	@grep -q 'name: agent-platform-connectivity-dashboard-llm-usage$$' $(VERIFY_TMP)/vl-on.out || { echo "FAIL: llmRouting is on and the LLM usage board does not render"; exit 1; }
	@echo "ok: LLM usage board with the listener"
	@echo "--> the retired path keys are refused by the schema: llmRouting.pathPrefixes and llmRouting.routes"
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) --set 'llmRouting.pathPrefixes[0]=/v1' >$(VERIFY_TMP)/vl-prefix.out 2>&1; then echo "FAIL: the retired llmRouting.pathPrefixes rendered"; exit 1; \
	elif ! grep -qiE "additional propert(y|ies) '?pathPrefixes'? (is )?not allowed" $(VERIFY_TMP)/vl-prefix.out; then cat $(VERIFY_TMP)/vl-prefix.out; echo "FAIL: llmRouting.pathPrefixes is not refused by the schema"; exit 1; else echo "ok: llmRouting.pathPrefixes is refused (the models attach to the listener)"; fi
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) --set 'llmRouting.routes.x=Passthrough' >$(VERIFY_TMP)/vl-routes.out 2>&1; then echo "FAIL: the retired llmRouting.routes rendered"; exit 1; \
	elif ! grep -qiE "additional propert(y|ies) '?routes'? (is )?not allowed" $(VERIFY_TMP)/vl-routes.out; then cat $(VERIFY_TMP)/vl-routes.out; echo "FAIL: llmRouting.routes is not refused by the schema"; exit 1; else echo "ok: llmRouting.routes is refused (no AI backend remains on the LLM path)"; fi
	@echo "--> the Gateway's -metrics policy is the one metrics policy with LLM routing on, with the agent attribution labels"
	@$(METRICS_POLICIES) $(VERIFY_TMP)/vl-on.out >$(VERIFY_TMP)/vl-on-metrics.out
	@[ "$$(cat $(VERIFY_TMP)/vl-on-metrics.out)" = "agent-platform-connectivity-metrics" ] || { echo "FAIL: the policies with a frontend.metrics section are [$$(tr '\n' ' ' <$(VERIFY_TMP)/vl-on-metrics.out)], not agent-platform-connectivity-metrics alone; the data plane keeps one per Gateway and drops the rest in silence"; exit 1; }
	@$(METRICS_EXPRS) $(VERIFY_TMP)/vl-on.out | grep -q '^agent=.* : source.unverifiedWorkload.serviceAccount$$' || { echo "FAIL: no agent attribution label (the source ServiceAccount behind the Substrate egress predicate; verify-metric-labels holds the expression)"; exit 1; }
	@$(METRICS_EXPRS) $(VERIFY_TMP)/vl-on.out | grep -q '^agent_namespace=.* : source.unverifiedWorkload.namespace$$' || { echo "FAIL: no agent_namespace attribution label"; exit 1; }
	@echo "ok: the labels on the metrics policy"
	@echo "--> the defaults carry no overlay entries (the pinned gateway prices every default model): no price ConfigMap and no catalog source, the built-in catalog alone"
	@if grep -qE 'model-catalog|^  modelCatalog:' $(VERIFY_TMP)/vl-on.out; then echo "FAIL: the default empty overlay renders the price ConfigMap or its catalog source"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) --set components.kagent.enabled=true --set llmRouting.modelCatalog.providers=null >$(VERIFY_TMP)/vl-nocat.out 2>&1 || { cat $(VERIFY_TMP)/vl-nocat.out; exit 1; }
	@if grep -qE 'model-catalog|^  modelCatalog:' $(VERIFY_TMP)/vl-nocat.out; then echo "FAIL: a null overlay renders the price ConfigMap or its catalog source"; exit 1; fi
	@echo "ok: empty overlay renders nothing"
	@echo "--> an installation that prices a model renders the price ConfigMap, the AgentgatewayParameters references it, and the schema keeps providers open below the provider"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) --set components.kagent.enabled=true --set-json 'llmRouting.modelCatalog.providers.anthropic.models.claude-extra={"rates":{"input":"1","output":"2"}}' >$(VERIFY_TMP)/vl-extra.out 2>&1 || { cat $(VERIFY_TMP)/vl-extra.out; echo "FAIL: the schema refuses a model under a provider"; exit 1; }
	@grep -q 'name: t-model-catalog' $(VERIFY_TMP)/vl-extra.out || { echo "FAIL: no model-price ConfigMap; the overlay's models would go unpriced"; exit 1; }
	@grep -q '"claude-extra"' $(VERIFY_TMP)/vl-extra.out || { echo "FAIL: the overlay model did not reach the price ConfigMap"; exit 1; }
	@grep -A4 '^  modelCatalog:' $(VERIFY_TMP)/vl-extra.out | grep -q 'key: catalog.json' || { echo "FAIL: AgentgatewayParameters does not reference the price ConfigMap"; exit 1; }
	@awk '/^  name: t-model-catalog$$/{f=1} f&&/^---/{exit} f' $(VERIFY_TMP)/vl-extra.out | grep -q '"metadata"' && { echo "FAIL: the price ConfigMap carries metadata; the data plane would take it as a base catalog and drop its built-in one"; exit 1; } || true
	@echo "ok: price catalog wired"
	@echo "--> the network policies admit the LLM port in both flavors"
	@grep -A24 'name: agent-platform-connectivity-dataplane$$' $(VERIFY_TMP)/vl-on.out | grep -q '"8081"' || { echo "FAIL: the cilium data-plane policy does not admit the LLM port"; exit 1; }
	@grep -A32 'name: agent-platform-connectivity-dataplane$$' $(VERIFY_TMP)/vl-on.out | grep -q '"15020"' || { echo "FAIL: the cilium data-plane policy does not admit the scrape port"; exit 1; }
	@awk "/^  name: substrate-atenet-egress$$/,/^---/" $(VERIFY_TMP)/vl-on.out | grep -q 'gateway.networking.k8s.io/gateway-name: agentgateway' || { echo "FAIL: the actors' egress gateway (substrate-atenet-egress) has no egress to the data plane's LLM port"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) --set components.kagent.enabled=true --set networkPolicy.flavor=kubernetes >$(VERIFY_TMP)/vl-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vl-k8s.out; exit 1; }
	@grep -A24 'name: agent-platform-connectivity-dataplane$$' $(VERIFY_TMP)/vl-k8s.out | grep -q 'port: 8081' || { echo "FAIL: the kubernetes data-plane policy does not admit the LLM port"; exit 1; }
	@grep -A32 'name: agent-platform-connectivity-dataplane$$' $(VERIFY_TMP)/vl-k8s.out | grep -q 'port: 15020' || { echo "FAIL: the kubernetes data-plane policy does not admit the scrape port"; exit 1; }
	@echo "ok: network policies"
	@echo "--> models: an installation's own list, the guards on names and wildcards"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) --set-json 'llmRouting.models=[{"name":"anthropic","provider":"Anthropic","baseURL":"https://api.anthropic.com/v1","match":"claude-*"},{"name":"openai","provider":"OpenAI","baseURL":"https://api.openai.com/v1","match":"gpt-*"},{"name":"latest","provider":"OpenAI","baseURL":"https://api.openai.com/v1","match":"*-latest","visibility":"Internal"}]' >$(VERIFY_TMP)/vl-models.out 2>&1 || { cat $(VERIFY_TMP)/vl-models.out; exit 1; }
	@[ "$$(grep -c '^kind: AgentgatewayModel$$' $(VERIFY_TMP)/vl-models.out)" = 3 ] || { echo "FAIL: three llmRouting.models entries do not render three AgentgatewayModels"; exit 1; }
	@awk '/^kind: AgentgatewayModel$$/{f=1} f&&/^  name: latest$$/{g=1} g&&/^---/{exit} g' $(VERIFY_TMP)/vl-models.out | grep -q 'visibility: Internal' || { echo "FAIL: an entry's visibility does not reach its model"; exit 1; }
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) --set-json 'llmRouting.models=[{"name":"a","provider":"OpenAI","baseURL":"https://api.openai.com/v1"},{"name":"a","provider":"Anthropic","baseURL":"https://api.anthropic.com/v1"}]' >$(VERIFY_TMP)/vl-dup.out 2>&1; then echo "FAIL: two models of one name rendered; they are one object"; exit 1; \
	elif ! grep -q 'names "a" twice' $(VERIFY_TMP)/vl-dup.out; then cat $(VERIFY_TMP)/vl-dup.out; echo "FAIL: the duplicate-name guard failed for the wrong reason"; exit 1; else echo "ok: duplicate-name guard"; fi
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) --set-json 'llmRouting.models=[{"name":"a","provider":"OpenAI","baseURL":"https://api.openai.com/v1","match":"g*t-*"}]' >$(VERIFY_TMP)/vl-wild.out 2>&1; then echo "FAIL: a wildcard in the middle rendered; the CRD refuses it at admission"; exit 1; \
	elif ! grep -q 'one `\*` at an end' $(VERIFY_TMP)/vl-wild.out; then cat $(VERIFY_TMP)/vl-wild.out; echo "FAIL: the wildcard guard failed for the wrong reason"; exit 1; else echo "ok: wildcard guard"; fi
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) --set llmRouting.models=null >$(VERIFY_TMP)/vl-nomodel.out 2>&1; then echo "FAIL: an empty model list rendered; the router would answer 404 to every agent"; exit 1; \
	elif ! grep -q 'llmRouting.models must list at least one model' $(VERIFY_TMP)/vl-nomodel.out; then cat $(VERIFY_TMP)/vl-nomodel.out; echo "FAIL: the empty-list guard failed for the wrong reason"; exit 1; else echo "ok: an empty model list is refused"; fi
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) --set llmRouting.backend.provider=anthropic >$(VERIFY_TMP)/vl-backend.out 2>&1; then echo "FAIL: the retired llmRouting.backend rendered"; exit 1; \
	elif ! grep -qiE "additional propert(y|ies) '?backend'? (is )?not allowed" $(VERIFY_TMP)/vl-backend.out; then cat $(VERIFY_TMP)/vl-backend.out; echo "FAIL: llmRouting.backend is not refused by the schema"; exit 1; else echo "ok: llmRouting.backend is refused (llmRouting.models)"; fi
	@echo "--> the LLM endpoint for served models: the LLMEndpoint document, model-manager's Role and the data plane's egress to the workloads (both flavours) render with llmRouting and a serving model-manager — this release's slice, or a node pool's (cluster-manager on, the slice off) — and none of it without either"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) $(SERVING_ON) >$(VERIFY_TMP)/vl-serving.out 2>&1 || { cat $(VERIFY_TMP)/vl-serving.out; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) $(SERVING_ON) --set networkPolicy.flavor=kubernetes >$(VERIFY_TMP)/vl-serving-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vl-serving-k8s.out; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) $(LLM_POOL_ON) >$(VERIFY_TMP)/vl-pool.out 2>&1 || { cat $(VERIFY_TMP)/vl-pool.out; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) $(LLM_POOL_ON) --set networkPolicy.flavor=kubernetes >$(VERIFY_TMP)/vl-pool-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vl-pool-k8s.out; exit 1; }
	@for out in vl-serving vl-pool; do \
		[ "$$($(LLM_ENDPOINT_DOC) $(VERIFY_TMP)/$$out.out)" = '$(LLM_ENDPOINT_IN)' ] || { $(LLM_ENDPOINT_DOC) $(VERIFY_TMP)/$$out.out; echo "FAIL: $$out: the LLMEndpoint document (ConfigMap agent-platform-connectivity-llm-endpoint, labelled agent-platform.giantswarm.io/llm-endpoint=true) does not name exactly the LLM listener and its in-cluster URL; model-manager would put no served model on the endpoint"; exit 1; }; \
		awk '/^kind: Role$$/{r=1} r&&/^  name: agent-platform-connectivity-model-manager-llm-endpoint$$/{f=1} f&&/^---/{exit} f' $(VERIFY_TMP)/$$out.out >$(VERIFY_TMP)/vl-role.out; \
		grep -q 'agentgatewaymodels' $(VERIFY_TMP)/vl-role.out && grep -q 'namespace: default$$' $(VERIFY_TMP)/vl-role.out || { cat $(VERIFY_TMP)/vl-role.out; echo "FAIL: $$out: no Role on agentgatewaymodels in the release namespace for model-manager"; exit 1; }; \
		if grep -E -- '- (secrets|configmaps|pods|"\*")' $(VERIFY_TMP)/vl-role.out >/dev/null || [ "$$(grep -c -- '- apiGroups:' $(VERIFY_TMP)/vl-role.out)" != 1 ]; then cat $(VERIFY_TMP)/vl-role.out; echo "FAIL: $$out: model-manager's LLM endpoint Role reaches more than the AgentgatewayModels"; exit 1; fi; \
		awk '/^kind: RoleBinding$$/{r=1} r&&/^  name: agent-platform-connectivity-model-manager-llm-endpoint$$/{f=1} f&&/^---/{exit} f' $(VERIFY_TMP)/$$out.out | grep -A3 'subjects:' | grep -q 'name: model-manager$$' || { echo "FAIL: $$out: the Role is not bound to model-manager's ServiceAccount"; exit 1; }; \
		$(DATAPLANE_DOC) $(VERIFY_TMP)/$$out.out | grep -B2 -A22 'io.kubernetes.pod.namespace: model-serving' | grep -q 'port: "8000"' || { echo "FAIL: $$out: the cilium data-plane policy does not reach the served models' workload port; every request to a served model would time out"; exit 1; }; \
		$(DATAPLANE_DOC) $(VERIFY_TMP)/$$out-k8s.out | grep -A24 'kubernetes.io/metadata.name: model-serving' | grep -q 'port: 8000$$' || { echo "FAIL: $$out: the kubernetes data-plane policy does not reach the served models' workload port"; exit 1; }; \
	done
	@if grep -q 'llmEndpoint' $(VERIFY_TMP)/vl-serving.out; then echo "FAIL: the serving slice's discovery ConfigMap still carries spec.llmEndpoint; a node pool's slice has no model-manager and the platform release no slice, so the block never reaches model-manager"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(AGW_VM) $(SERVING_ON) $(LLM_POOL_ON) >$(VERIFY_TMP)/vl-serving-nollm.out 2>&1 || { cat $(VERIFY_TMP)/vl-serving-nollm.out; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) $(SERVING_ON) --set components.model-manager.enabled=false >$(VERIFY_TMP)/vl-serving-nomm.out 2>&1 || { cat $(VERIFY_TMP)/vl-serving-nomm.out; exit 1; }
	@for out in vl-serving-nollm vl-serving-nomm vl-on; do \
		if grep -qE -- '-llm-endpoint$$|giantswarm.io/llm-endpoint' $(VERIFY_TMP)/$$out.out; then echo "FAIL: $$out: the LLMEndpoint document or model-manager's Role renders without llmRouting or a serving model-manager"; exit 1; fi; \
		if $(DATAPLANE_DOC) $(VERIFY_TMP)/$$out.out | grep -q 'io.kubernetes.pod.namespace: model-serving'; then echo "FAIL: $$out: the data plane's egress to the served models renders without llmRouting or a serving model-manager"; exit 1; fi; \
	done
	@echo "ok: the served models' LLM endpoint: document, Role, egress with this release's slice and a node pool's; nothing without llmRouting or a serving model-manager"
	@echo "--> llmRouting.external: the public hostname behind API keys on a root route (PathPrefix /): on the data plane's HTTPS listener with the chart's edge, on a listener of its own behind a public Gateway (never the LLM listener, beside whose directly attached models the controller refuses a root route); every model attaches to it, the LLMEndpoint document names it, the api_key label renders with it"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) $(SERVING_ON) --set global.domain=ex.test --set llmRouting.external.enabled=true --set llmRouting.external.apiKeys.secretRef.name=llm-keys --set gatewayApi.gateway.create=true --set gatewayApi.gateway.tls.secretName=wild >$(VERIFY_TMP)/vl-ext-edge.out 2>&1 || { cat $(VERIFY_TMP)/vl-ext-edge.out; exit 1; }
	@[ "$$($(LLM_ROUTE) $(VERIFY_TMP)/vl-ext-edge.out agent-platform-connectivity-llm-external)" = 'https $(LLM_ROOT_MATCH) $(LLM_ROUTER)' ] || { $(LLM_ROUTE) $(VERIFY_TMP)/vl-ext-edge.out agent-platform-connectivity-llm-external; echo "FAIL: with the chart's edge the external route is not the model router at PathPrefix / on the HTTPS listener"; exit 1; }
	@awk '/^kind: HTTPRoute$$/{r=1} r&&/^  name: agent-platform-connectivity-llm-external$$/{f=1} f&&/^---/{exit} f' $(VERIFY_TMP)/vl-ext-edge.out | grep -q '"llm.ex.test"' || { echo "FAIL: the external route does not take llm.<domain>"; exit 1; }
	@awk '/^kind: AgentgatewayPolicy$$/{r=1} r&&/^  name: agent-platform-connectivity-llm-external-keys$$/{f=1} f&&/^---/{exit} f' $(VERIFY_TMP)/vl-ext-edge.out >$(VERIFY_TMP)/vl-ext-keys.out
	@grep -q 'name: agent-platform-connectivity-llm-external$$' $(VERIFY_TMP)/vl-ext-keys.out && grep -q 'mode: Strict' $(VERIFY_TMP)/vl-ext-keys.out && grep -A1 'secretRef:' $(VERIFY_TMP)/vl-ext-keys.out | grep -q 'name: llm-keys' || { cat $(VERIFY_TMP)/vl-ext-keys.out; echo "FAIL: the external route is not behind the installation's API keys in Strict mode"; exit 1; }
	@if grep -q 'selector' $(VERIFY_TMP)/vl-ext-keys.out; then echo "FAIL: the key policy renders an unset source beside the set one; the CRD admits exactly one"; exit 1; fi
	@[ "$$($(LLM_MODEL_PARENTS) $(VERIFY_TMP)/vl-ext-edge.out)" = 'anthropic [$(LLM_PARENT_LISTENER), $(LLM_PARENT_EXTERNAL)]' ] || { $(LLM_MODEL_PARENTS) $(VERIFY_TMP)/vl-ext-edge.out; echo "FAIL: the provider model is not attached to the LLM listener and the external route"; exit 1; }
	@[ "$$($(LLM_ENDPOINT_DOC) $(VERIFY_TMP)/vl-ext-edge.out)" = '$(LLM_ENDPOINT_EXT)' ] || { $(LLM_ENDPOINT_DOC) $(VERIFY_TMP)/vl-ext-edge.out; echo "FAIL: the LLMEndpoint document does not name the LLM listener, the external route and the public URL; model-manager's served models would be off the public endpoint"; exit 1; }
	@if $(LLM_LISTENERS) $(VERIFY_TMP)/vl-ext-edge.out | grep -q 'llm-external:' || grep -q 'llm-public' $(VERIFY_TMP)/vl-ext-edge.out || $(DATAPLANE_DOC) $(VERIFY_TMP)/vl-ext-edge.out | grep -q '"8082"'; then echo "FAIL: with the chart's edge the external listener, its port or a public-Gateway forwarder renders"; exit 1; fi
	@if grep -q '^  name: agent-platform-connectivity-llm$$' $(VERIFY_TMP)/vl-ext-edge.out || [ -n "$$($(LLM_AI_POLICIES) $(VERIFY_TMP)/vl-ext-edge.out)" ]; then echo "FAIL: with the external endpoint the in-cluster LLM route or the routes map renders"; exit 1; fi
	@$(METRICS_EXPRS) $(VERIFY_TMP)/vl-ext-edge.out | grep -q '^api_key=apiKey.name$$' || { echo "FAIL: no api_key metric label with the external endpoint on; per-key token usage would be invisible"; exit 1; }
	@if $(METRICS_EXPRS) $(VERIFY_TMP)/vl-on.out | grep -q '^api_key='; then echo "FAIL: the api_key label renders without a route that verifies API keys"; exit 1; fi
	@if grep -qE 'llm-external|llm-public|externalEndpoint' $(VERIFY_TMP)/vl-serving.out; then echo "FAIL: without llmRouting.external the render carries an external route, listener, policy or URL"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) --set global.domain=ex.test --set llmRouting.external.enabled=true --set-string 'llmRouting.external.apiKeys.configMapSelector.matchLabels.llm-keys=true' --set 'global.gatewayApi.parentRefs[0].name=edge' --set 'global.gatewayApi.parentRefs[0].namespace=envoy' >$(VERIFY_TMP)/vl-ext-front.out 2>&1 || { cat $(VERIFY_TMP)/vl-ext-front.out; exit 1; }
	@[ "$$($(LLM_ROUTE) $(VERIFY_TMP)/vl-ext-front.out agent-platform-connectivity-llm-external)" = 'llm-external $(LLM_ROOT_MATCH) $(LLM_ROUTER)' ] || { $(LLM_ROUTE) $(VERIFY_TMP)/vl-ext-front.out agent-platform-connectivity-llm-external; echo "FAIL: behind a public Gateway the external route is not the model router at PathPrefix / on its own listener (llm-external)"; exit 1; }
	@$(LLM_LISTENERS) $(VERIFY_TMP)/vl-ext-front.out | grep -q ' llm:8081:HTTP:Same:AgentgatewayModel llm-external:8082:HTTP:Same' || { $(LLM_LISTENERS) $(VERIFY_TMP)/vl-ext-front.out; echo "FAIL: behind a public Gateway the data plane has no listener llm-external (8082, HTTP, routes of the release namespace) beside the LLM listener"; exit 1; }
	@[ "$$($(LLM_ROUTE) $(VERIFY_TMP)/vl-ext-front.out agent-platform-connectivity-llm-public)" = '- $(LLM_ROOT_MATCH) [{"name": "agentgateway", "port": 8082}]' ] || { $(LLM_ROUTE) $(VERIFY_TMP)/vl-ext-front.out agent-platform-connectivity-llm-public; echo "FAIL: the public Gateway does not forward the hostname at / to the external listener's port (8082)"; exit 1; }
	@awk '/^kind: HTTPRoute$$/{r=1} r&&/^  name: agent-platform-connectivity-llm-public$$/{f=1} f&&/^---/{exit} f' $(VERIFY_TMP)/vl-ext-front.out >$(VERIFY_TMP)/vl-ext-public.out
	@grep -q 'name: edge$$' $(VERIFY_TMP)/vl-ext-public.out && grep -q '"llm.ex.test"' $(VERIFY_TMP)/vl-ext-public.out || { cat $(VERIFY_TMP)/vl-ext-public.out; echo "FAIL: the forwarder is not on the public Gateway for llm.<domain>"; exit 1; }
	@$(DATAPLANE_DOC) $(VERIFY_TMP)/vl-ext-front.out | grep -q '"8082"' || { echo "FAIL: the cilium data-plane policy does not admit the external listener's port; the public Gateway's forwarder would time out"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) --set global.domain=ex.test --set llmRouting.external.enabled=true --set llmRouting.external.apiKeys.secretRef.name=llm-keys --set 'global.gatewayApi.parentRefs[0].name=edge' --set 'global.gatewayApi.parentRefs[0].namespace=envoy' --set networkPolicy.flavor=kubernetes >$(VERIFY_TMP)/vl-ext-front-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vl-ext-front-k8s.out; exit 1; }
	@$(DATAPLANE_DOC) $(VERIFY_TMP)/vl-ext-front-k8s.out | grep -q 'port: 8082$$' || { echo "FAIL: the kubernetes data-plane policy does not admit the external listener's port"; exit 1; }
	@awk '/^kind: AgentgatewayPolicy$$/{r=1} r&&/^  name: agent-platform-connectivity-llm-external-keys$$/{f=1} f&&/^---/{exit} f' $(VERIFY_TMP)/vl-ext-front.out | grep -A2 'configMapSelector:' | grep -q 'llm-keys: "true"' || { echo "FAIL: a ConfigMap key source does not reach the policy"; exit 1; }
	@for port in '8080:is already taken by the http listener' "8081:is the LLM listener's"; do \
		if $(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) --set global.domain=ex.test --set llmRouting.external.enabled=true --set llmRouting.external.apiKeys.secretRef.name=a --set 'global.gatewayApi.parentRefs[0].name=edge' --set llmRouting.external.listener.port=$${port%%:*} >$(VERIFY_TMP)/vl-ext-port.out 2>&1; then echo "FAIL: the external listener rendered on port $${port%%:*}, taken by another listener"; exit 1; fi; \
		grep -qF "llmRouting.external.listener.port $${port%%:*} $${port#*:}" $(VERIFY_TMP)/vl-ext-port.out || { cat $(VERIFY_TMP)/vl-ext-port.out; echo "FAIL: the external listener's port guard failed for the wrong reason"; exit 1; }; \
	done
	@for set in '' '--set llmRouting.external.apiKeys.secretRef.name=a --set llmRouting.external.apiKeys.secretSelector.matchLabels.b=c'; do \
		if $(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) --set global.domain=ex.test --set llmRouting.external.enabled=true --set gatewayApi.gateway.create=true --set gatewayApi.gateway.tls.secretName=wild $$set >$(VERIFY_TMP)/vl-ext-guard.out 2>&1; then echo "FAIL: the external endpoint rendered with key sources [$$set]; exactly one is required"; exit 1; fi; \
		grep -q 'set exactly one of secretRef.name, secretSelector.matchLabels or configMapSelector.matchLabels' $(VERIFY_TMP)/vl-ext-guard.out || { cat $(VERIFY_TMP)/vl-ext-guard.out; echo "FAIL: the key-source guard failed for the wrong reason"; exit 1; }; \
	done
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) --set global.domain=ex.test --set llmRouting.external.enabled=true --set llmRouting.external.apiKeys.secretRef.name=a --set llmRouting.external.hostPrefix=LLM_ --set gatewayApi.gateway.create=true --set gatewayApi.gateway.tls.secretName=wild >$(VERIFY_TMP)/vl-ext-host.out 2>&1; then echo "FAIL: a hostPrefix that is no DNS label rendered"; exit 1; \
	elif ! grep -q 'must be a DNS label' $(VERIFY_TMP)/vl-ext-host.out; then cat $(VERIFY_TMP)/vl-ext-host.out; echo "FAIL: the hostPrefix guard failed for the wrong reason"; exit 1; fi
	@echo "ok: the external LLM endpoint at / in both edge shapes, its listener, forwarder and port, its API keys, the models and the LLMEndpoint document on it, the api_key label with it, and its guards"
	@echo "--> guard: llmRouting on with no agentgateway data plane must fail"
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(VM) $(NO_DATA_PLANE) --set llmRouting.enabled=true >$(VERIFY_TMP)/vl-guard.out 2>&1; then \
		echo "FAIL: llmRouting rendered with no data plane; the cutover would take every agent offline"; exit 1; \
	elif ! grep -q "llmRouting.enabled requires the agentgateway data plane" $(VERIFY_TMP)/vl-guard.out; then \
		echo "FAIL: the llmRouting guard failed for the wrong reason"; cat $(VERIFY_TMP)/vl-guard.out; exit 1; \
	else echo "ok: data-plane guard"; fi
	@echo "--> guard: an LLM port that collides with an existing listener must fail"
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) --set llmRouting.listener.port=8080 >$(VERIFY_TMP)/vl-port.out 2>&1; then \
		echo "FAIL: the port-collision guard did not fire"; exit 1; \
	elif ! grep -q "is already taken by the http listener" $(VERIFY_TMP)/vl-port.out; then \
		echo "FAIL: the port-collision guard failed for the wrong reason"; cat $(VERIFY_TMP)/vl-port.out; exit 1; \
	else echo "ok: port-collision guard"; fi
	@echo "--> the CI scenario renders"
	@$(HELM) template t $(CONNECTIVITY_DIR) -f $(CONNECTIVITY_DIR)/ci/test-llm-routing-values.yaml >$(VERIFY_TMP)/vl-ci.out 2>&1 || { cat $(VERIFY_TMP)/vl-ci.out; exit 1; }
	@if grep -q '^kind: ModelConfig$$' $(VERIFY_TMP)/vl-ci.out; then echo "FAIL: the chart rendered a ModelConfig; an installation declares its own"; exit 1; fi
	@awk '/^kind: AgentgatewayModel$$/{f=1} f&&/^---/{f=0} f' $(VERIFY_TMP)/vl-ci.out | grep -q '^  provider: OpenAI$$' || { echo "FAIL: no OpenAI AgentgatewayModel on the listener; a codex call has no Responses upstream"; exit 1; }
	@echo "ok: CI scenario"
	@echo "--> the MutatingAdmissionPolicy writes the provider's own block name"
	@$(HELM) template t $(CONNECTIVITY_DIR) -f $(CONNECTIVITY_DIR)/ci/test-llm-routing-values.yaml -a admissionregistration.k8s.io/v1/MutatingAdmissionPolicy --set-json 'llmRouting.models=[{"name":"openai","provider":"OpenAI","baseURL":"https://api.openai.com/v1","match":"gpt-*"}]' >$(VERIFY_TMP)/vl-openai.out 2>&1 || { cat $(VERIFY_TMP)/vl-openai.out; exit 1; }
	@grep -q 'object.spec.openAI.baseUrl' $(VERIFY_TMP)/vl-openai.out || { echo "FAIL: the policy reads the lower-cased provider name, not the ModelConfigSpec block; every CEL evaluation would error"; exit 1; }
	@if $(HELM) template t $(CONNECTIVITY_DIR) -f $(CONNECTIVITY_DIR)/ci/test-llm-routing-values.yaml -a admissionregistration.k8s.io/v1/MutatingAdmissionPolicy --set-json 'llmRouting.models=[{"name":"groq","provider":"Groq","baseURL":"https://api.groq.com/openai/v1","match":"llama-*"}]' 2>/dev/null | grep -q 'kind: MutatingAdmissionPolicy'; then \
		echo "FAIL: the policy renders for a provider with no ModelConfig block carrying a baseUrl (Groq); the mutation would be pruned"; exit 1; \
	else echo "ok: provider block name"; fi
	@echo "--> the MutatingAdmissionPolicy renders only where the API server serves the GA group"
	@if grep -q 'kind: MutatingAdmissionPolicy' $(VERIFY_TMP)/vl-ci.out; then \
		echo "FAIL: the policy rendered without the GA API version; on 1.34/1.35 it would exist and mutate nothing"; exit 1; \
	fi
	@$(HELM) template t $(CONNECTIVITY_DIR) -f $(CONNECTIVITY_DIR)/ci/test-llm-routing-values.yaml -a admissionregistration.k8s.io/v1/MutatingAdmissionPolicy >$(VERIFY_TMP)/vl-map.out 2>&1 || { cat $(VERIFY_TMP)/vl-map.out; exit 1; }
	@grep -q 'kind: MutatingAdmissionPolicy$$' $(VERIFY_TMP)/vl-map.out || { echo "FAIL: no MutatingAdmissionPolicy on a 1.36 API server; a ModelConfig without a baseUrl would be unmetered"; exit 1; }
	@grep -q 'kind: MutatingAdmissionPolicyBinding' $(VERIFY_TMP)/vl-map.out || { echo "FAIL: the policy has no binding; it matches nothing"; exit 1; }
	@grep -q 'failurePolicy: Ignore' $(VERIFY_TMP)/vl-map.out || { echo "FAIL: the policy fails closed; a CEL error would block every ModelConfig write"; exit 1; }
	@grep -q 'kubernetes.io/metadata.name: kagent' $(VERIFY_TMP)/vl-map.out || { echo "FAIL: the policy is not scoped to the kagent namespace"; exit 1; }
	@grep -q 'base-url-absent' $(VERIFY_TMP)/vl-map.out || { echo "FAIL: the policy has no baseUrl guard; it would overwrite a model pointed at another upstream"; exit 1; }
	@grep -q 'baseUrl: "http://agentgateway.default.svc.cluster.local:8081"' $(VERIFY_TMP)/vl-map.out || { echo "FAIL: the policy writes the wrong listener URL"; exit 1; }
	@awk '/^kind: MutatingAdmissionPolicy$$/{f=1} f&&/^  name: .*-modelconfig-llm-routing-openai$$/{g=1} g&&/^---/{exit} g' $(VERIFY_TMP)/vl-map.out | grep -q 'baseUrl: "http://agentgateway.default.svc.cluster.local:8081/v1"' || { echo "FAIL: no policy for the listener's OpenAI entry writing the listener URL with /v1; a codex ModelConfig created by agent-manager or Backstage would bypass the listener"; exit 1; }
	@if $(HELM) template t $(CONNECTIVITY_DIR) -f $(CONNECTIVITY_DIR)/ci/test-llm-routing-values.yaml -a admissionregistration.k8s.io/v1/MutatingAdmissionPolicy --set llmRouting.modelConfigPolicy.enabled=false 2>/dev/null | grep -q 'kind: MutatingAdmissionPolicy'; then \
		echo "FAIL: llmRouting.modelConfigPolicy.enabled=false still rendered the policy"; exit 1; \
	else echo "ok: admission policy gated on the GA group and its own toggle"; fi
	@echo "All llmRouting behaviors verified."

# The names of the AgentgatewayPolicy documents of a render that carry a
# frontend.metrics section, one per line. The data plane honours ONE metrics
# policy per Gateway (custom labels replace rather than merge; of two policies
# one is kept and the other dropped in silence, and which one has changed
# between agentgateway releases), so the platform renders exactly one,
# <release>-metrics, and no other policy of the chart may carry the section.
METRICS_POLICIES := python3 -c 'import re,sys; docs=open(sys.argv[1]).read().split("\n---\n"); [print(re.search(r"^  name: (\S+)", d, re.M).group(1)) for d in docs if "kind: AgentgatewayPolicy\n" in d and re.search(r"^  frontend:\n(?:.*\n)*?    metrics:", d, re.M)]'
# The templates of the chart with a frontend.metrics section (a `  frontend:`
# line followed by a `    metrics:` line), one path per line. grep -A1, not
# grep -P: BSD grep has no -P.
METRICS_TEMPLATES := for f in $(CONNECTIVITY_DIR)/templates/*/*.yaml; do if grep -A1 -E '^  frontend:$$' "$$f" | grep -qE '^    metrics:'; then echo "$$f"; fi; done
# The document of the -metrics policy, from a render.
METRICS_DOC := awk '/^  name: agent-platform-connectivity-metrics$$/{f=1} f&&/^---/{exit} f'
# name=expression of every label the -metrics policy adds, parsed: toYaml folds an expression longer than a line across lines, so a grep of the rendered text cannot hold one.
METRICS_EXPRS := python3 -c 'import sys,yaml; [print(a["name"]+"="+a["expression"]) for d in yaml.safe_load_all(open(sys.argv[1])) if d and d.get("kind")=="AgentgatewayPolicy" and d["metadata"]["name"].endswith("-metrics") for a in d["spec"]["frontend"]["metrics"]["attributes"]["add"]]'
# gateway.metricLabels as the meta chart forwards it to the connectivity HelmRelease, name=enabled=expression, the expression as written (the meta chart must not render it).
META_METRIC_LABELS := python3 -c 'import sys,yaml; hr=[d for d in yaml.safe_load_all(open(sys.argv[1])) if d and d.get("kind")=="HelmRelease" and d["metadata"]["name"]=="agent-platform-connectivity"][0]; [print(n+"="+str(e.get("enabled",True))+"="+e["expression"]) for n,e in sorted(hr["spec"]["values"]["gateway"]["metricLabels"].items())]'
# The Substrate egress predicate the default expressions read the kagent runtime's identity headers behind (agent-platform.substrate.egressCall, giantswarm/agent-platform#586): the fixed Substrate namespace and the egress workload's ServiceAccount.
EGRESS_CALL := (source.unverifiedWorkload.namespace == "ate-system" && source.unverifiedWorkload.serviceAccount == "atenet-egress")
# The data plane on, no route verifying a bearer: jwt. entries are held here;
# KAGENT_ROUTE and MANAGERS_ON + MANAGERS_ROUTES render them.
AGW_VM := $(VM)
# $(call vml_must_fail,<description>,<NAME of a variable holding the flags — JSON has commas, which call would split on>,<message fragment>)
define vml_must_fail
	@if $(HELM) template t $(CONNECTIVITY_DIR) $($(2)) >$(VERIFY_TMP)/vml-fail.out 2>&1; then \
		echo "FAIL: $(1): the render succeeded"; exit 1; \
	elif ! grep -qF -- "$(3)" $(VERIFY_TMP)/vml-fail.out; then \
		echo "FAIL: $(1): failed for the wrong reason"; cat $(VERIFY_TMP)/vml-fail.out; exit 1; \
	else echo "ok: $(1)"; fi
endef
# $(call vml_must_fail_schema,<description>,<NAME of a variable holding the flags>,<case-insensitive regex, no commas>): a refusal by the
# schema. Its wording differs between Helm 3 (gojsonschema: "Additional property x is not allowed", "Invalid type. Expected: object, given:
# string") and Helm 4 ("additional properties 'x' not allowed", "got string, want object"); CI runs one, a laptop may run the other.
define vml_must_fail_schema
	@if $(HELM) template t $(CONNECTIVITY_DIR) $($(2)) >$(VERIFY_TMP)/vml-fail.out 2>&1; then \
		echo "FAIL: $(1): the render succeeded"; exit 1; \
	elif ! grep -q "values don't meet the specifications of the schema" $(VERIFY_TMP)/vml-fail.out || ! grep -qiE -- "$(3)" $(VERIFY_TMP)/vml-fail.out; then \
		echo "FAIL: $(1): failed for the wrong reason"; cat $(VERIFY_TMP)/vml-fail.out; exit 1; \
	else echo "ok: $(1)"; fi
endef
# Recursive (=): KAGENT_ROUTE and MANAGERS_ON are defined further down. A --set-json on one key merges with the three defaults.
VML_NO_EXPR = $(AGW_VM) --set-json 'gateway.metricLabels.channel={}'
# The schema holds every entry's shape, a custom one (admitted by any name) like a default: a misspelt key, a scalar entry, a string for enabled.
VML_BAD_KEY_DEFAULT = $(AGW_VM) --set-json 'gateway.metricLabels.user={"enable":false}'
VML_BAD_KEY = $(AGW_VM) --set-json 'gateway.metricLabels.team={"expression":"jwt.groups","enable":false}'
VML_SCALAR = $(AGW_VM) --set gateway.metricLabels.team=foo
VML_ENABLED_STRING = $(AGW_VM) --set-json 'gateway.metricLabels.team={"expression":"jwt.groups","enabled":"false"}'
VML_EMPTY_TPL = $(AGW_VM) --set-json 'gateway.metricLabels.channel={"expression":"{{ \"\" }}"}'
VML_MULTILINE = $(AGW_VM) --set-json 'gateway.metricLabels.channel={"expression":"has(jwt.aud)\n? jwt.aud : 1"}'
# jwt.* entries the gate holds: the name guards run on them all the same.
VML_BAD_NAME = $(AGW_VM) --set-json 'gateway.metricLabels.agent-name={"expression":"jwt.aud"}'
VML_EMPTY_NAME = $(AGW_VM) --set-json 'gateway.metricLabels={"":{"expression":"jwt.aud"}}'
VML_RESERVED = $(AGW_VM) --set-json 'gateway.metricLabels.route={"expression":"jwt.aud"}'
VML_SCRAPE = $(AGW_VM) --set-json 'gateway.metricLabels.pod={"expression":"jwt.aud"}'
VML_DUNDER = $(AGW_VM) --set-json 'gateway.metricLabels.__meta_team={"expression":"jwt.aud"}'
# The claim is checked where it is read as CEL: the user entry on the managers' routes, controller route off — and kagent off altogether.
VML_BAD_CLAIM = $(MANAGERS_ON) $(MANAGERS_ROUTES) --set kagent.controller.auth.userIdClaim=https://example.com/email
VML_BAD_CLAIM_NO_KAGENT = $(MANAGERS_ON) $(MANAGERS_ROUTES) --set components.kagent.enabled=false --set components.agent-manager.enabled=false --set kagent.controller.auth.userIdClaim=https://example.com/email
# Fourteen plus the three defaults: seventeen.
VML_SEVENTEEN = $(KAGENT_ROUTE) --set-json 'gateway.metricLabels=$(shell python3 -c 'import json; print(json.dumps({"l%d" % i: {"expression": "jwt.aud"} for i in range(14)}))')'
# A boolean-looking name, on a non-jwt expression so it renders with the data plane alone.
VML_ON = $(AGW_VM) --set-json 'gateway.metricLabels.on={"expression":"source.unverifiedWorkload.name"}'

.PHONY: verify-metric-labels
verify-metric-labels: ## Assert the data plane's metric labels: one Gateway-scoped -metrics policy from gateway.metricLabels (a map — one entry off or one more without restating the rest; tpl; an entry that reads jwt. held until a route verifies a bearer), the three defaults reading the kagent runtime's identity headers behind the Substrate egress predicate and nowhere else (#586), an installation's own expression replacing a default, no policy with nothing enabled or without a data plane, one template with a frontend section, the meta chart's forwarding (the expressions as written), the retired llmRouting.metricLabels refused, the schema holding every entry's shape, the claim guard where the claim is read and silent elsewhere, and the guards.
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@echo "--> the data plane on, no route verifying a bearer: one -metrics policy on the Gateway, the two agent labels, nothing that reads jwt. — the default user entry and a custom claim are held (they would read unknown on every series)"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(AGW_VM) --set-json 'gateway.metricLabels.team={"expression":"jwt.groups"}' --set-json 'gateway.metricLabels.org={"expression":"jwt[\"https://example.com/org\"]"}' >$(VERIFY_TMP)/vml-on.out 2>&1 || { cat $(VERIFY_TMP)/vml-on.out; exit 1; }
	@$(METRICS_DOC) $(VERIFY_TMP)/vml-on.out >$(VERIFY_TMP)/vml-pol.out
	@[ -s $(VERIFY_TMP)/vml-pol.out ] || { echo "FAIL: no agent-platform-connectivity-metrics policy with the data plane on"; exit 1; }
	@grep -q 'kind: Gateway' $(VERIFY_TMP)/vml-pol.out && grep -q 'name: agentgateway' $(VERIFY_TMP)/vml-pol.out || { echo "FAIL: the metrics policy does not target the data-plane Gateway (frontend.metrics may target nothing else)"; exit 1; }
	@$(METRICS_EXPRS) $(VERIFY_TMP)/vml-on.out >$(VERIFY_TMP)/vml-exprs.out
	@grep -qxF 'agent=$(EGRESS_CALL) ? request.headers["x-kagent-agent"] : source.unverifiedWorkload.serviceAccount' $(VERIFY_TMP)/vml-exprs.out || { echo "FAIL: the agent label is not the runtime's x-kagent-agent header behind the Substrate egress predicate, else the source ServiceAccount: $$(grep '^agent=' $(VERIFY_TMP)/vml-exprs.out)"; exit 1; }
	@grep -qxF 'agent_namespace=$(EGRESS_CALL) ? request.headers["x-kagent-agent-namespace"] : source.unverifiedWorkload.namespace' $(VERIFY_TMP)/vml-exprs.out || { echo "FAIL: the agent_namespace label is not the runtime's x-kagent-agent-namespace header behind the Substrate egress predicate, else the source namespace: $$(grep '^agent_namespace=' $(VERIFY_TMP)/vml-exprs.out)"; exit 1; }
	@if grep -qE 'jwt[.[]' $(VERIFY_TMP)/vml-pol.out; then echo "FAIL: a jwt label rendered with no route verifying a bearer; it would read unknown on every series"; exit 1; fi
	@[ "$$(wc -l <$(VERIFY_TMP)/vml-exprs.out | tr -d ' ')" = "2" ] || { echo "FAIL: the policy does not carry exactly the two agent labels: $$(cut -d= -f1 $(VERIFY_TMP)/vml-exprs.out | tr '\n' ' ')"; exit 1; }
	@echo "--> the header is read behind the predicate and nowhere else: the predicate's namespace and ServiceAccount are the chart's Substrate names, and the rendered policy parses back to one line per expression"
	@grep -q 'define "agent-platform.substrate.namespace" -}}ate-system{{' $(CONNECTIVITY_DIR)/templates/_helpers.tpl && grep -q 'define "agent-platform.substrate.egressServiceAccount" -}}atenet-egress{{' $(CONNECTIVITY_DIR)/templates/_helpers.tpl || { echo "FAIL: the Substrate names the predicate is built from moved; update EGRESS_CALL and the README"; exit 1; }
	@[ "$$(grep -c 'request.headers\[' $(VERIFY_TMP)/vml-exprs.out)" = "2" ] && ! grep -v '^[a-z_]*=$(EGRESS_CALL) ?' $(VERIFY_TMP)/vml-exprs.out | grep -q 'request.headers' || { echo "FAIL: a default expression reads a request header outside the Substrate egress predicate"; cat $(VERIFY_TMP)/vml-exprs.out; exit 1; }
	@[ "$$($(METRICS_POLICIES) $(VERIFY_TMP)/vml-on.out)" = "agent-platform-connectivity-metrics" ] || { echo "FAIL: the policies with a frontend.metrics section are not agent-platform-connectivity-metrics alone"; exit 1; }
	@echo "ok: data plane alone"
	@echo "--> the controller route with its JWT policy: user = jwt.email and both custom claims with it — five labels, in name order"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KAGENT_ROUTE) --set-json 'gateway.metricLabels.team={"expression":"jwt.groups"}' --set-json 'gateway.metricLabels.org={"expression":"jwt[\"https://example.com/org\"]"}' >$(VERIFY_TMP)/vml-route.out 2>&1 || { cat $(VERIFY_TMP)/vml-route.out; exit 1; }
	@$(METRICS_DOC) $(VERIFY_TMP)/vml-route.out >$(VERIFY_TMP)/vml-route-pol.out
	@$(METRICS_EXPRS) $(VERIFY_TMP)/vml-route.out >$(VERIFY_TMP)/vml-route-exprs.out
	@grep -qxF 'user=$(EGRESS_CALL) ? request.headers["x-kagent-user"] : jwt.email' $(VERIFY_TMP)/vml-route-exprs.out || { echo "FAIL: the person label is not the runtime's x-kagent-user header behind the Substrate egress predicate, else jwt.email, with the controller route on: $$(grep '^user=' $(VERIFY_TMP)/vml-route-exprs.out)"; exit 1; }
	@grep -qxF 'team=jwt.groups' $(VERIFY_TMP)/vml-route-exprs.out || { echo "FAIL: a custom jwt entry does not render with the controller route on"; exit 1; }
	@grep -qxF 'org=jwt["https://example.com/org"]' $(VERIFY_TMP)/vml-route-exprs.out || { echo "FAIL: an indexed claim entry (jwt[...]) does not render with the controller route on"; exit 1; }
	@[ "$$(cut -d= -f1 $(VERIFY_TMP)/vml-route-exprs.out | tr '\n' ' ')" = "agent agent_namespace org team user " ] || { echo "FAIL: the policy does not carry exactly agent, agent_namespace, org, team, user in name order: $$(cut -d= -f1 $(VERIFY_TMP)/vml-route-exprs.out | tr '\n' ' ')"; exit 1; }
	@[ "$$($(METRICS_POLICIES) $(VERIFY_TMP)/vml-route.out)" = "agent-platform-connectivity-metrics" ] || { echo "FAIL: with the controller route on, the policies with a frontend.metrics section are [$$($(METRICS_POLICIES) $(VERIFY_TMP)/vml-route.out | tr '\n' ' ')], not the metrics policy alone (the route's JWT policy is a traffic policy)"; exit 1; }
	@echo "ok: jwt entries with the controller route"
	@echo "--> the managers' routes with their JWT policies gate it too; the expression follows the claim knob through tpl; enabled false drops an entry and keeps the rest; a renamed person label is user off plus one more entry"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) $(MANAGERS_ROUTES) >$(VERIFY_TMP)/vml-managers.out 2>&1 || { cat $(VERIFY_TMP)/vml-managers.out; exit 1; }
	@$(METRICS_EXPRS) $(VERIFY_TMP)/vml-managers.out | grep -qxF 'user=$(EGRESS_CALL) ? request.headers["x-kagent-user"] : jwt.email' || { echo "FAIL: the managers' JWT routes do not render the person label; their series carry the claim too"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KAGENT_ROUTE) --set kagent.controller.auth.userIdClaim=sub >$(VERIFY_TMP)/vml-claim.out 2>&1 || { cat $(VERIFY_TMP)/vml-claim.out; exit 1; }
	@$(METRICS_EXPRS) $(VERIFY_TMP)/vml-claim.out | grep -qxF 'user=$(EGRESS_CALL) ? request.headers["x-kagent-user"] : jwt.sub' || { echo "FAIL: the user entry does not follow kagent.controller.auth.userIdClaim behind the predicate (its expression is a tpl of the knob)"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) $(MANAGERS_ROUTES) --set kagent.controller=null >$(VERIFY_TMP)/vml-nocontroller.out 2>&1 || { cat $(VERIFY_TMP)/vml-nocontroller.out; exit 1; }
	@$(METRICS_EXPRS) $(VERIFY_TMP)/vml-nocontroller.out | grep -qxF 'user=$(EGRESS_CALL) ? request.headers["x-kagent-user"] : jwt.email' || { echo "FAIL: with the kagent.controller block deleted the user entry does not fall back to jwt.email (the expression includes the claim helper, which carries the default)"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KAGENT_ROUTE) --set gateway.metricLabels.user.enabled=false >$(VERIFY_TMP)/vml-user-off.out 2>&1 || { cat $(VERIFY_TMP)/vml-user-off.out; exit 1; }
	@if $(METRICS_DOC) $(VERIFY_TMP)/vml-user-off.out | grep -q 'jwt\.'; then echo "FAIL: gateway.metricLabels.user.enabled=false still rendered a jwt label"; exit 1; fi
	@$(METRICS_EXPRS) $(VERIFY_TMP)/vml-user-off.out | grep -q '^agent=.* : source.unverifiedWorkload.serviceAccount$$' || { echo "FAIL: turning the person label off lost the agent labels (a map merges; the other defaults must stay)"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KAGENT_ROUTE) --set gateway.metricLabels.agent.expression=source.unverifiedWorkload.serviceAccount >$(VERIFY_TMP)/vml-own.out 2>&1 || { cat $(VERIFY_TMP)/vml-own.out; exit 1; }
	@$(METRICS_EXPRS) $(VERIFY_TMP)/vml-own.out | grep -qxF 'agent=source.unverifiedWorkload.serviceAccount' || { echo "FAIL: an installation's own agent expression does not replace the default, predicate and all"; exit 1; }
	@$(METRICS_EXPRS) $(VERIFY_TMP)/vml-own.out | grep -qxF 'agent_namespace=$(EGRESS_CALL) ? request.headers["x-kagent-agent-namespace"] : source.unverifiedWorkload.namespace' || { echo "FAIL: replacing one default expression changed another (a map merges)"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KAGENT_ROUTE) --set gateway.metricLabels.user.enabled=false --set-json 'gateway.metricLabels.person={"expression":"jwt.{{ .Values.kagent.controller.auth.userIdClaim }}"}' >$(VERIFY_TMP)/vml-person.out 2>&1 || { cat $(VERIFY_TMP)/vml-person.out; exit 1; }
	@$(METRICS_EXPRS) $(VERIFY_TMP)/vml-person.out | grep -qxF 'person=jwt.email' || { echo "FAIL: a renamed person label (user off, person with the same tpl expression) does not render"; exit 1; }
	@if $(METRICS_EXPRS) $(VERIFY_TMP)/vml-person.out | grep -q '^user='; then echo "FAIL: user still renders beside person"; exit 1; fi
	@echo "ok: gate, tpl, toggle, own expression, rename"
	@echo "--> nothing enabled, no policy — the map deleted, or the agent entries off with the user entry held; the person label alone is a policy; nothing without a data plane"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(AGW_VM) --set gateway.metricLabels=null >$(VERIFY_TMP)/vml-none.out 2>&1 || { cat $(VERIFY_TMP)/vml-none.out; exit 1; }
	@if grep -q 'name: agent-platform-connectivity-metrics$$' $(VERIFY_TMP)/vml-none.out; then echo "FAIL: a metrics policy with nothing to add rendered; the API server refuses an empty add list"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(AGW_VM) --set gateway.metricLabels.agent.enabled=false --set gateway.metricLabels.agent_namespace.enabled=false >$(VERIFY_TMP)/vml-gated.out 2>&1 || { cat $(VERIFY_TMP)/vml-gated.out; exit 1; }
	@if grep -q 'name: agent-platform-connectivity-metrics$$' $(VERIFY_TMP)/vml-gated.out; then echo "FAIL: a metrics policy rendered with only the held user entry left and no route verifying a bearer"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KAGENT_ROUTE) --set gateway.metricLabels.agent.enabled=false --set gateway.metricLabels.agent_namespace.enabled=false >$(VERIFY_TMP)/vml-useronly.out 2>&1 || { cat $(VERIFY_TMP)/vml-useronly.out; exit 1; }
	@$(METRICS_EXPRS) $(VERIFY_TMP)/vml-useronly.out | grep -qxF 'user=$(EGRESS_CALL) ? request.headers["x-kagent-user"] : jwt.email' || { echo "FAIL: the person label alone renders no policy"; exit 1; }
	@[ "$$($(METRICS_EXPRS) $(VERIFY_TMP)/vml-useronly.out | wc -l | tr -d ' ')" = "1" ] || { echo "FAIL: the agent entries rendered although disabled"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) $(NO_DATA_PLANE) >$(VERIFY_TMP)/vml-direct.out 2>&1 || { cat $(VERIFY_TMP)/vml-direct.out; exit 1; }
	@if grep -q 'frontend:' $(VERIFY_TMP)/vml-direct.out; then echo "FAIL: a metrics policy rendered without a data plane"; exit 1; fi
	@echo "ok: empty, held-only, person-only, no data plane"
	@echo "--> with llmRouting on the labels stay on the -metrics policy and the LLM policy carries none; one template of the chart carries a frontend.metrics section"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) >$(VERIFY_TMP)/vml-llm.out 2>&1 || { cat $(VERIFY_TMP)/vml-llm.out; exit 1; }
	@[ "$$($(METRICS_POLICIES) $(VERIFY_TMP)/vml-llm.out)" = "agent-platform-connectivity-metrics" ] || { echo "FAIL: with llmRouting on, the policies with a frontend.metrics section are [$$($(METRICS_POLICIES) $(VERIFY_TMP)/vml-llm.out | tr '\n' ' ')], not the metrics policy alone"; exit 1; }
	@[ "$$($(METRICS_TEMPLATES) | wc -l | tr -d ' ')" = "1" ] || { echo "FAIL: more than one template of the chart carries a frontend.metrics section: $$($(METRICS_TEMPLATES) | tr '\n' ' '); a second metrics policy is dropped in silence by the data plane"; exit 1; }
	@echo "ok: one metrics policy, one template"
	@echo "--> a name YAML 1.1 reads as a boolean is rendered quoted"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VML_ON) >$(VERIFY_TMP)/vml-quoted.out 2>&1 || { cat $(VERIFY_TMP)/vml-quoted.out; exit 1; }
	@grep -q '^          - name: "on"$$' $(VERIFY_TMP)/vml-quoted.out || { echo "FAIL: the label name on is not quoted; a YAML 1.1 reader makes it a boolean and the API server refuses the policy"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(AGW_VM) --set-json 'gateway.metricLabels.m={"expression":"{\"a\": 1}[\"a\"]"}' >$(VERIFY_TMP)/vml-brace.out 2>&1 || { cat $(VERIFY_TMP)/vml-brace.out; exit 1; }
	@$(METRICS_DOC) $(VERIFY_TMP)/vml-brace.out | grep -A1 '^          - name: m$$' | grep -qE "expression: ['\"]\{" || { echo "FAIL: an expression starting with { is not quoted; a YAML reader takes it for a flow mapping"; $(METRICS_DOC) $(VERIFY_TMP)/vml-brace.out | grep -A1 'name: m$$'; exit 1; }
	@echo "ok: boolean-looking name and brace-leading expression quoted"
	@echo "--> guards"
	$(call vml_must_fail,an entry without an expression,VML_NO_EXPR,gateway.metricLabels.channel has no expression)
	$(call vml_must_fail_schema,a misspelt enabled on a default entry (the schema),VML_BAD_KEY_DEFAULT,additional propert(y|ies) .?enable.? (is )?not allowed)
	$(call vml_must_fail_schema,a misspelt enabled on a custom entry (the schema too),VML_BAD_KEY,additional propert(y|ies) .?enable.? (is )?not allowed)
	$(call vml_must_fail_schema,a scalar in place of an entry,VML_SCALAR,got string. want object|Expected: object. given: string)
	$(call vml_must_fail_schema,a string for enabled,VML_ENABLED_STRING,got string. want boolean|Expected: boolean. given: string)
	$(call vml_must_fail,an expression that renders empty,VML_EMPTY_TPL,gateway.metricLabels.channel: the expression)
	$(call vml_must_fail,a multi-line expression,VML_MULTILINE,gateway.metricLabels.channel spans more than one line)
	$(call vml_must_fail,a name that is not a Prometheus label name — on an entry the gate holds,VML_BAD_NAME,is not a Prometheus label name)
	$(call vml_must_fail,an empty name,VML_EMPTY_NAME,metric label \"\" (gateway.metricLabels) is not a Prometheus label name)
	$(call vml_must_fail,a name the data plane already emits,VML_RESERVED,already puts on its series)
	$(call vml_must_fail,a name the scrape adds,VML_SCRAPE,store the policy's as exported_pod)
	$(call vml_must_fail,a __ name,VML_DUNDER,starts with __)
	$(call vml_must_fail,an identity claim that is no CEL identifier with the controller route off,VML_BAD_CLAIM,is not a plain claim name)
	$(call vml_must_fail,the same with kagent off (model-manager's route alone reads it),VML_BAD_CLAIM_NO_KAGENT,is not a plain claim name)
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) $(NO_DATA_PLANE) --set kagent.controller.auth.userIdClaim=https://example.com/email >$(VERIFY_TMP)/vml-claim-inert.out 2>&1 || { echo "FAIL: a non-identifier claim fails the render without a data plane, where nothing reads it as CEL"; cat $(VERIFY_TMP)/vml-claim-inert.out; exit 1; }
	@echo "ok: the claim guard is silent where nothing reads the claim"
	$(call vml_must_fail,more than 16 enabled entries,VML_SEVENTEEN,the AgentgatewayPolicy CRD takes at most 16)
	@echo "--> the meta chart forwards the map — one entry off, the tpl expression as written for the connectivity release to render — and its schema refuses the retired llmRouting.metricLabels"
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set gateway.metricLabels.user.enabled=false >$(VERIFY_TMP)/vml-meta.out 2>&1 || { cat $(VERIFY_TMP)/vml-meta.out; exit 1; }
	@$(META_METRIC_LABELS) $(VERIFY_TMP)/vml-meta.out >$(VERIFY_TMP)/vml-meta-labels.out
	@grep -qxF 'user=False={{ include "agent-platform.substrate.egressCall" . }} ? request.headers["x-kagent-user"] : jwt.{{ include "agent-platform.kagent.userIdClaim" . }}' $(VERIFY_TMP)/vml-meta-labels.out || { echo "FAIL: gateway.metricLabels.user (enabled false, the tpl expression as written — the meta chart must not render it) does not reach the connectivity HelmRelease: $$(grep '^user=' $(VERIFY_TMP)/vml-meta-labels.out)"; exit 1; }
	@grep -qxF 'agent=True={{ include "agent-platform.substrate.egressCall" . }} ? request.headers["x-kagent-agent"] : source.unverifiedWorkload.serviceAccount' $(VERIFY_TMP)/vml-meta-labels.out || { echo "FAIL: gateway.metricLabels.agent does not reach the connectivity HelmRelease as written: $$(grep '^agent=' $(VERIFY_TMP)/vml-meta-labels.out)"; exit 1; }
	@if $(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set 'llmRouting.metricLabels[0].name=agent' --set 'llmRouting.metricLabels[0].expression=x' >$(VERIFY_TMP)/vml-retired.out 2>&1; then \
		echo "FAIL: the meta chart accepted llmRouting.metricLabels; the value would reach the connectivity release and be refused there on every installation"; exit 1; \
	elif ! grep -q "values don't meet the specifications of the schema" $(VERIFY_TMP)/vml-retired.out || ! grep -q "metricLabels" $(VERIFY_TMP)/vml-retired.out; then \
		echo "FAIL: llmRouting.metricLabels was refused, but not by the schema naming the key"; cat $(VERIFY_TMP)/vml-retired.out; exit 1; \
	else echo "ok: forwarded map, retired key refused"; fi
	@echo "All metric-label behaviors verified."

# The agentgateway data plane is the platform's critical path: every MCP call
# and, with llmRouting on, every model call crosses the Deployment the
# controller reconciles from the Gateway. The AgentgatewayParameters shapes it
# for a node reboot or drain: two replicas, a PodDisruptionBudget and a
# hostname spread, each behind a knob, with guards on the budget shapes that
# Kubernetes rejects or that would allow no eviction and hang every drain.
AGP_DOC := awk '/^kind: AgentgatewayParameters$$/{f=1} f{print} f&&/^---/{exit}'
# $(call vha_must_fail,<description>,<helm flags>,<message fragment>)
define vha_must_fail
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) $(2) >$(VERIFY_TMP)/vha-fail.out 2>&1; then \
		echo "FAIL: $(1): the render succeeded"; exit 1; \
	elif ! grep -q "$(3)" $(VERIFY_TMP)/vha-fail.out; then \
		echo "FAIL: $(1): failed for the wrong reason"; cat $(VERIFY_TMP)/vha-fail.out; exit 1; \
	else echo "ok: $(1)"; fi
endef
# Same, for a value the SCHEMA must reject rather than a template guard. The
# two are asserted apart: helm's own wording for a failed constraint moves
# between releases (v3 "Must be greater than or equal to 1" at a dotted path,
# v4 "minimum: got 0" at a JSON pointer), so pinning the constraint's text
# pins the helm binary. The preamble does not move, and it is what tells a
# schema rejection from a template `fail` -- which is the distinction the
# wrong-reason arm exists to make. $(3) is the values key.
# $(call vha_must_fail_schema,<description>,<helm flags>,<values key>)
define vha_must_fail_schema
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) $(2) >$(VERIFY_TMP)/vha-fail.out 2>&1; then \
		echo "FAIL: $(1): the render succeeded"; exit 1; \
	elif ! grep -q "values don't meet the specifications of the schema" $(VERIFY_TMP)/vha-fail.out; then \
		echo "FAIL: $(1): the render failed, but NOT on the schema -- a template guard or another error fired instead, so this case no longer asserts the schema"; cat $(VERIFY_TMP)/vha-fail.out; exit 1; \
	elif ! grep -q "$(3)" $(VERIFY_TMP)/vha-fail.out; then \
		echo "FAIL: $(1): the schema rejected the values, but the rejection does not name $(3)"; cat $(VERIFY_TMP)/vha-fail.out; exit 1; \
	else echo "ok: $(1)"; fi
endef
.PHONY: verify-dataplane-ha
verify-dataplane-ha: ## Assert the agentgateway data plane's availability shape: two replicas, a PodDisruptionBudget (maxUnavailable 1 from the template), a hostname spread and a whole resource budget (cpu + memory on BOTH sides, not only ephemeral-storage: CPU_LIMIT is a resourceFieldRef on this container's own limits.cpu, and an unset limit resolves against the node's allocatable capacity) by default on the AgentgatewayParameters, the pod selector following gateway.name, one constraint per topologyKeys entry, the knobs off, minAvailable and a percentage passed through — also through the meta chart, where a null never reaches the connectivity defaults — the guards (both budget fields, every zero-eviction budget, a fractional or non-percentage value, spread without a key, the schema minimums and the whenUnsatisfiable enum), none without a data plane, the meta chart forwarding the keys at the same defaults and two controller replicas, spread across nodes, with a PodDisruptionBudget of maxUnavailable 1.
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@echo "--> default: replicas 2, PDB maxUnavailable 1, one hostname spread constraint selecting the data-plane pods"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) >$(VERIFY_TMP)/vha-on.out 2>&1 || { cat $(VERIFY_TMP)/vha-on.out; exit 1; }
	@$(AGP_DOC) $(VERIFY_TMP)/vha-on.out >$(VERIFY_TMP)/vha-params.out
	@grep -qE '^      replicas: 2$$' $(VERIFY_TMP)/vha-params.out || { echo "FAIL: the data-plane Deployment is not asked for two replicas; one pod is one node reboot away from taking every agent offline"; exit 1; }
	@grep -A2 '^  podDisruptionBudget:$$' $(VERIFY_TMP)/vha-params.out | grep -q 'maxUnavailable: 1' || { echo "FAIL: no PodDisruptionBudget with maxUnavailable 1; a drain could evict both data-plane pods at once"; exit 1; }
	@if grep -q 'minAvailable' $(VERIFY_TMP)/vha-params.out; then echo "FAIL: the default budget uses minAvailable; a lone replica could never be evicted"; exit 1; fi
	@grep -A5 '^          topologySpreadConstraints:$$' $(VERIFY_TMP)/vha-params.out | grep -q 'topologyKey: kubernetes.io/hostname' || { echo "FAIL: no hostname topologySpreadConstraint; both replicas may land on the node that reboots"; exit 1; }
	@grep -A5 '^          topologySpreadConstraints:$$' $(VERIFY_TMP)/vha-params.out | grep -q 'whenUnsatisfiable: ScheduleAnyway' || { echo "FAIL: the spread is not ScheduleAnyway; a single-node lab would leave the second pod Pending"; exit 1; }
	@grep -A8 '^          topologySpreadConstraints:$$' $(VERIFY_TMP)/vha-params.out | grep -q 'gateway.networking.k8s.io/gateway-name: agentgateway' || { echo "FAIL: the spread constraint does not select the data-plane pods by the Gateway's name label"; exit 1; }
	@grep -A10 '^          topologySpreadConstraints:$$' $(VERIFY_TMP)/vha-params.out | grep -A1 'matchLabelKeys:' | grep -q 'pod-template-hash' || { echo "FAIL: the spread constraint does not carry matchLabelKeys: [pod-template-hash]; a rollout balances the surge pod against the OLD revision's pods, so once those drain both survivors can be left on one node and ScheduleAnyway never moves them back"; exit 1; }
	@if [ "$$(grep -c 'topologyKey:' $(VERIFY_TMP)/vha-params.out)" != "1" ]; then echo "FAIL: expected exactly one topologySpreadConstraint by default"; exit 1; fi
	@echo "ok: default shape"
	@echo "--> the data-plane container carries a whole budget: cpu and memory on BOTH sides, not only ephemeral-storage"
	@$(AGP_DOC) $(VERIFY_TMP)/vha-on.out | awk '/^              resources:$$/{f=1;next} f&&/^              [a-zA-Z]/{exit} f' >$(VERIFY_TMP)/vha-res.out
	@awk '/^                limits:$$/{f=1;next} f&&/^                [a-zA-Z]/{exit} f' $(VERIFY_TMP)/vha-res.out >$(VERIFY_TMP)/vha-res-limits.out
	@awk '/^                requests:$$/{f=1;next} f&&/^                [a-zA-Z]/{exit} f' $(VERIFY_TMP)/vha-res.out >$(VERIFY_TMP)/vha-res-requests.out
	@grep -q 'cpu:' $(VERIFY_TMP)/vha-res-limits.out || { echo "FAIL: the data-plane container has no cpu limit; the generated pod carries CPU_LIMIT as a resourceFieldRef on limits.cpu, so an unset limit resolves against the NODE's allocatable capacity and the proxy sizes its worker threads for whatever node it lands on"; exit 1; }
	@grep -q 'memory:' $(VERIFY_TMP)/vha-res-limits.out || { echo "FAIL: the data-plane container has no memory limit; nothing caps the proxy every MCP call crosses before it threatens the node it runs on"; exit 1; }
	@grep -q 'ephemeral-storage:' $(VERIFY_TMP)/vha-res-limits.out || { echo "FAIL: the data-plane container lost its ephemeral-storage limit; the controller injects a writable /tmp emptyDir without a sizeLimit"; exit 1; }
	@grep -q 'cpu:' $(VERIFY_TMP)/vha-res-requests.out || { echo "FAIL: the data-plane container has no cpu request; the scheduler reserves nothing for the proxy every MCP call crosses, so it is first to starve under node CPU pressure"; exit 1; }
	@grep -q 'memory:' $(VERIFY_TMP)/vha-res-requests.out || { echo "FAIL: the data-plane container has no memory request"; exit 1; }
	@grep -q 'ephemeral-storage:' $(VERIFY_TMP)/vha-res-requests.out || { echo "FAIL: the data-plane container lost its ephemeral-storage request; the require-emptydir-requests-and-limits Kyverno policy denies the pod without it"; exit 1; }
	@echo "ok: whole resource budget"
	@echo "--> the budget is a knob: an installation's own limits reach the container, and a millicore value is accepted (the cpu limit IS what CPU_LIMIT resolves to, rounded up to whole cores)"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) --set gateway.parameters.dataPlaneResources.limits.cpu=500m --set gateway.parameters.dataPlaneResources.limits.memory=1Gi >$(VERIFY_TMP)/vha-res-set.out 2>&1 || { cat $(VERIFY_TMP)/vha-res-set.out; exit 1; }
	@$(AGP_DOC) $(VERIFY_TMP)/vha-res-set.out | awk '/^              resources:$$/{f=1;next} f&&/^              [a-zA-Z]/{exit} f' >$(VERIFY_TMP)/vha-res-set.res
	@awk '/^                limits:$$/{f=1;next} f&&/^                [a-zA-Z]/{exit} f' $(VERIFY_TMP)/vha-res-set.res >$(VERIFY_TMP)/vha-res-set-limits.out
	@grep -q 'cpu: 500m' $(VERIFY_TMP)/vha-res-set-limits.out || { echo "FAIL: an installation's cpu limit does not reach the data-plane container"; exit 1; }
	@grep -q 'memory: 1Gi' $(VERIFY_TMP)/vha-res-set-limits.out || { echo "FAIL: an installation's memory limit does not reach the data-plane container"; exit 1; }
	@echo "ok: budget knob"
	@echo "--> the pod selector follows gateway.name, and each topologyKeys entry is one constraint"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) --set gateway.name=edge --set-json 'gateway.parameters.spread.topologyKeys=["kubernetes.io/hostname","topology.kubernetes.io/zone"]' >$(VERIFY_TMP)/vha-two.out 2>&1 || { cat $(VERIFY_TMP)/vha-two.out; exit 1; }
	@$(AGP_DOC) $(VERIFY_TMP)/vha-two.out >$(VERIFY_TMP)/vha-two-params.out
	@if [ "$$(grep -c 'topologyKey:' $(VERIFY_TMP)/vha-two-params.out)" != "2" ] || ! grep -q 'topologyKey: topology.kubernetes.io/zone' $(VERIFY_TMP)/vha-two-params.out; then echo "FAIL: two topologyKeys did not render two constraints"; exit 1; fi
	@if [ "$$(grep -c 'gateway.networking.k8s.io/gateway-name: edge' $(VERIFY_TMP)/vha-two-params.out)" != "2" ] || grep -q 'gateway-name: agentgateway' $(VERIFY_TMP)/vha-two-params.out; then echo "FAIL: the spread selector does not follow gateway.name; the constraint would select nothing"; exit 1; fi
	@echo "ok: selector + keys"
	@echo "--> knobs off: one replica, no budget, no spread"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) --set gateway.parameters.replicas=1 --set gateway.parameters.podDisruptionBudget.enabled=false --set gateway.parameters.spread.enabled=false >$(VERIFY_TMP)/vha-off.out 2>&1 || { cat $(VERIFY_TMP)/vha-off.out; exit 1; }
	@$(AGP_DOC) $(VERIFY_TMP)/vha-off.out >$(VERIFY_TMP)/vha-off-params.out
	@grep -qE '^      replicas: 1$$' $(VERIFY_TMP)/vha-off-params.out || { echo "FAIL: gateway.parameters.replicas does not reach the Deployment"; exit 1; }
	@if grep -qE 'podDisruptionBudget|topologySpreadConstraints' $(VERIFY_TMP)/vha-off-params.out; then echo "FAIL: the budget or the spread renders with its knob off"; exit 1; fi
	@echo "ok: knobs off"
	@echo "--> a set budget field is passed through as written, with no maxUnavailable next to it: minAvailable 1, minAvailable 50%, maxUnavailable 50%, unhealthyPodEvictionPolicy"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) --set gateway.parameters.podDisruptionBudget.minAvailable=1 >$(VERIFY_TMP)/vha-min.out 2>&1 || { cat $(VERIFY_TMP)/vha-min.out; exit 1; }
	@$(AGP_DOC) $(VERIFY_TMP)/vha-min.out >$(VERIFY_TMP)/vha-min-params.out
	@grep -A2 '^  podDisruptionBudget:$$' $(VERIFY_TMP)/vha-min-params.out | grep -q 'minAvailable: 1' || { echo "FAIL: minAvailable 1 below replicas 2 was not rendered"; exit 1; }
	@if grep -q 'maxUnavailable' $(VERIFY_TMP)/vha-min-params.out; then echo "FAIL: the template's maxUnavailable default renders next to an operator's minAvailable; Kubernetes rejects the budget"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) --set gateway.parameters.podDisruptionBudget.minAvailable=50% >$(VERIFY_TMP)/vha-pct.out 2>&1 || { cat $(VERIFY_TMP)/vha-pct.out; exit 1; }
	@$(AGP_DOC) $(VERIFY_TMP)/vha-pct.out >$(VERIFY_TMP)/vha-pct-params.out
	@grep -A2 '^  podDisruptionBudget:$$' $(VERIFY_TMP)/vha-pct-params.out | grep -q 'minAvailable: 50%' || { echo "FAIL: a percentage minAvailable was not rendered"; exit 1; }
	@echo "--> unhealthyPodEvictionPolicy set ALONE survives the template's own default: the default fills in the missing budget field, it does not replace the spec"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) --set gateway.parameters.podDisruptionBudget.unhealthyPodEvictionPolicy=AlwaysAllow >$(VERIFY_TMP)/vha-pol.out 2>&1 || { cat $(VERIFY_TMP)/vha-pol.out; exit 1; }
	@$(AGP_DOC) $(VERIFY_TMP)/vha-pol.out >$(VERIFY_TMP)/vha-pol-params.out
	@grep -A3 '^  podDisruptionBudget:$$' $(VERIFY_TMP)/vha-pol-params.out | grep -q 'unhealthyPodEvictionPolicy: AlwaysAllow' || { echo "FAIL: unhealthyPodEvictionPolicy set on its own is dropped by the template's default budget; the operator asked for AlwaysAllow to unblock drains past an unhealthy data-plane pod and silently got IfHealthyBudget"; exit 1; }
	@grep -A3 '^  podDisruptionBudget:$$' $(VERIFY_TMP)/vha-pol-params.out | grep -q 'maxUnavailable: 1' || { echo "FAIL: the template's maxUnavailable default is gone when only unhealthyPodEvictionPolicy is set"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) --set gateway.parameters.podDisruptionBudget.maxUnavailable=50% --set gateway.parameters.podDisruptionBudget.unhealthyPodEvictionPolicy=AlwaysAllow >$(VERIFY_TMP)/vha-maxpct.out 2>&1 || { cat $(VERIFY_TMP)/vha-maxpct.out; exit 1; }
	@$(AGP_DOC) $(VERIFY_TMP)/vha-maxpct.out >$(VERIFY_TMP)/vha-maxpct-params.out
	@grep -A3 '^  podDisruptionBudget:$$' $(VERIFY_TMP)/vha-maxpct-params.out | grep -q 'maxUnavailable: 50%' || { echo "FAIL: a percentage maxUnavailable was not rendered"; exit 1; }
	@grep -A3 '^  podDisruptionBudget:$$' $(VERIFY_TMP)/vha-maxpct-params.out | grep -q 'unhealthyPodEvictionPolicy: AlwaysAllow' || { echo "FAIL: unhealthyPodEvictionPolicy is not passed through"; exit 1; }
	@echo "ok: budget pass-through"
	@echo "--> through the meta chart: minAvailable set there reaches the connectivity render alone (a null never reaches this chart's defaults; the default is the template's)"
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml $(ENGINE_OFF) --set gateway.parameters.podDisruptionBudget.minAvailable=1 >$(VERIFY_TMP)/vha-meta-min.out 2>&1 || { cat $(VERIFY_TMP)/vha-meta-min.out; exit 1; }
	@awk '/^kind: HelmRelease$$/{h=1} h&&/^  name: agent-platform-connectivity$$/{f=1} f&&/^---/{exit} f' $(VERIFY_TMP)/vha-meta-min.out | awk '/^    gateway:$$/{f=1;print;next} f&&/^    [a-zA-Z]/{exit} f' | sed 's/^    //' >$(VERIFY_TMP)/vha-meta-min-gw.yaml
	@grep -q '^gateway:' $(VERIFY_TMP)/vha-meta-min-gw.yaml || { echo "FAIL: could not extract the forwarded gateway block"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) -f $(VERIFY_TMP)/vha-meta-min-gw.yaml >$(VERIFY_TMP)/vha-meta-min-conn.out 2>&1 || { echo "FAIL: the connectivity chart refuses the gateway block the meta chart forwards with minAvailable set (#373 review: a null cannot unset a connectivity default across the forward)"; cat $(VERIFY_TMP)/vha-meta-min-conn.out | tail -3; exit 1; }
	@$(AGP_DOC) $(VERIFY_TMP)/vha-meta-min-conn.out >$(VERIFY_TMP)/vha-meta-min-params.out
	@grep -A2 '^  podDisruptionBudget:$$' $(VERIFY_TMP)/vha-meta-min-params.out | grep -q 'minAvailable: 1' || { echo "FAIL: minAvailable set through the meta chart did not reach the AgentgatewayParameters"; exit 1; }
	@if grep -q 'maxUnavailable' $(VERIFY_TMP)/vha-meta-min-params.out; then echo "FAIL: maxUnavailable renders next to the minAvailable set through the meta chart"; exit 1; fi
	@echo "ok: minAvailable through the meta chart"
	@echo "--> guards: both budget fields; every zero-eviction budget; a fractional or non-percentage value; spread with no key"
	$(call vha_must_fail,both-fields guard,--set gateway.parameters.podDisruptionBudget.minAvailable=1 --set gateway.parameters.podDisruptionBudget.maxUnavailable=1,sets both minAvailable and maxUnavailable)
	$(call vha_must_fail,minAvailable equal to replicas,--set gateway.parameters.podDisruptionBudget.minAvailable=2,is not below gateway.parameters.replicas)
	$(call vha_must_fail,minAvailable 100%,--set gateway.parameters.podDisruptionBudget.minAvailable=100%,rounds up to every replica)
	$(call vha_must_fail,minAvailable 51% of 2 (rounds up to 2),--set gateway.parameters.podDisruptionBudget.minAvailable=51%,rounds up to every replica)
	$(call vha_must_fail,maxUnavailable 0,--set gateway.parameters.podDisruptionBudget.maxUnavailable=0,allows no eviction)
	$(call vha_must_fail,maxUnavailable 0%,--set gateway.parameters.podDisruptionBudget.maxUnavailable=0%,allows no eviction)
	$(call vha_must_fail,fractional minAvailable (a float from JSON or a values file),--set-json gateway.parameters.podDisruptionBudget.minAvailable=1.5,is not a whole number)
	$(call vha_must_fail,fractional minAvailable (--set hands Helm the string),--set gateway.parameters.podDisruptionBudget.minAvailable=1.5,is neither an integer nor a percentage)
	$(call vha_must_fail,a numeric string budget (no %),--set-string gateway.parameters.podDisruptionBudget.maxUnavailable=1,is neither an integer nor a percentage)
	@$(HELM) template t $(CONNECTIVITY_DIR) $(LLM_VM) --set-json gateway.parameters.podDisruptionBudget.minAvailable=1 >$(VERIFY_TMP)/vha-float.out 2>&1 || { echo "FAIL: a whole number from JSON (float64 1) was refused as fractional"; tail -2 $(VERIFY_TMP)/vha-float.out; exit 1; }
	@$(AGP_DOC) $(VERIFY_TMP)/vha-float.out >$(VERIFY_TMP)/vha-float-params.out
	@grep -A2 '^  podDisruptionBudget:$$' $(VERIFY_TMP)/vha-float-params.out | grep -q 'minAvailable: 1' || { echo "FAIL: a whole number from JSON did not render as minAvailable: 1"; exit 1; }
	@echo "ok: a whole float passes"
	$(call vha_must_fail,empty-keys guard,--set gateway.parameters.spread.topologyKeys=null,needs at least one gateway.parameters.spread.topologyKeys)
	@echo "--> guards: a negative or over-100% budget; a key the budget block does not pass through; an unhealthyPodEvictionPolicy outside the API's enum"
	$(call vha_must_fail,negative maxUnavailable,--set-json gateway.parameters.podDisruptionBudget.maxUnavailable=-1,maxUnavailable=-1 is negative)
	$(call vha_must_fail,negative minAvailable,--set-json gateway.parameters.podDisruptionBudget.minAvailable=-1,minAvailable=-1 is negative)
	$(call vha_must_fail,maxUnavailable over 100%,--set gateway.parameters.podDisruptionBudget.maxUnavailable=200%,is neither an integer nor a percentage from 0% to 100%)
	$(call vha_must_fail,a misspelt budget field (the schema leaves the block open),--set gateway.parameters.podDisruptionBudget.minAvailabe=1,minAvailabe is not one of the PodDisruptionBudget spec fields)
	$(call vha_must_fail,a budget key that is not a PDB spec field,--set gateway.parameters.podDisruptionBudget.bogusKey=x,bogusKey is not one of the PodDisruptionBudget spec fields)
	$(call vha_must_fail,a misspelt budget field with the budget OFF (the guard is outside the enabled check, so the typo is caught now and not on the day the budget is turned on),--set gateway.parameters.podDisruptionBudget.enabled=false --set gateway.parameters.podDisruptionBudget.minAvailabe=1,minAvailabe is not one of the PodDisruptionBudget spec fields)
	$(call vha_must_fail,unhealthyPodEvictionPolicy enum,--set gateway.parameters.podDisruptionBudget.unhealthyPodEvictionPolicy=Always,is not a PodDisruptionBudget eviction policy)
	@echo "--> guards: a key Helm DELETED rather than set — a null through the meta chart, an emptied entry in a values file — which no schema keyword can see"
	$(call vha_must_fail,replicas unset (nil would render 0 and scale the data plane to zero),--set gateway.parameters.replicas=null,gateway.parameters.replicas is unset)
	$(call vha_must_fail,maxSkew unset (nil would render maxSkew: 0),--set gateway.parameters.spread.maxSkew=null,gateway.parameters.spread.maxSkew is unset)
	$(call vha_must_fail,whenUnsatisfiable unset (nil would render an empty value),--set gateway.parameters.spread.whenUnsatisfiable=null,gateway.parameters.spread.whenUnsatisfiable is unset)
	$(call vha_must_fail,an empty topologyKeys entry,--set 'gateway.parameters.spread.topologyKeys[0]=',topologyKeys has an empty entry)
	@echo "--> schema: replicas and maxSkew at least 1, whenUnsatisfiable an enum (asserted as a SCHEMA rejection naming the key, so a render that fails for another reason cannot pass for it)"
	$(call vha_must_fail_schema,replicas 0 refused by the schema,--set gateway.parameters.replicas=0,replicas)
	$(call vha_must_fail_schema,maxSkew 0 refused by the schema,--set gateway.parameters.spread.maxSkew=0,maxSkew)
	$(call vha_must_fail_schema,whenUnsatisfiable enum,--set gateway.parameters.spread.whenUnsatisfiable=Maybe,whenUnsatisfiable)
	@echo "--> no data plane (muster off): no AgentgatewayParameters at all"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) $(NO_DATA_PLANE) >$(VERIFY_TMP)/vha-direct.out 2>&1 || { cat $(VERIFY_TMP)/vha-direct.out; exit 1; }
	@if grep -q 'kind: AgentgatewayParameters' $(VERIFY_TMP)/vha-direct.out; then echo "FAIL: AgentgatewayParameters renders without the agentgateway data plane"; exit 1; else echo "ok: none without a data plane"; fi
	@echo "--> the meta chart forwards the keys at the same defaults, and two controller replicas spread across nodes under a budget"
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml $(ENGINE_OFF) >$(VERIFY_TMP)/vha-meta.out 2>&1 || { cat $(VERIFY_TMP)/vha-meta.out; exit 1; }
	@awk '/^kind: HelmRelease$$/{h=1} h&&/^  name: agent-platform-connectivity$$/{f=1} f&&/^---/{exit} f' $(VERIFY_TMP)/vha-meta.out >$(VERIFY_TMP)/vha-meta-conn.out
	@awk '/^    gateway:$$/{f=1;print;next} f&&/^    [a-zA-Z]/{exit} f' $(VERIFY_TMP)/vha-meta-conn.out >$(VERIFY_TMP)/vha-meta-gw.out
	@grep -qE '^        replicas: 2$$' $(VERIFY_TMP)/vha-meta-gw.out || { echo "FAIL: the meta chart does not forward gateway.parameters.replicas: 2 to the connectivity release"; exit 1; }
	@grep -A1 '^        podDisruptionBudget:$$' $(VERIFY_TMP)/vha-meta-gw.out | grep -q 'enabled: true' || { echo "FAIL: the meta chart does not forward the budget switch"; exit 1; }
	@if grep -A2 '^        podDisruptionBudget:$$' $(VERIFY_TMP)/vha-meta-gw.out | grep -q 'maxUnavailable'; then echo "FAIL: the meta chart carries a maxUnavailable default; that default belongs to the connectivity template so a null set through the meta chart is not needed"; exit 1; fi
	@grep -A6 '^        spread:$$' $(VERIFY_TMP)/vha-meta-gw.out | grep -q 'kubernetes.io/hostname' || { echo "FAIL: the meta chart does not forward the default spread"; exit 1; }
	@awk '/^        dataPlaneResources:$$/{f=1;next} f&&/^        [a-zA-Z]/{exit} f' $(VERIFY_TMP)/vha-meta-gw.out | awk '/^          limits:$$/{g=1;next} g&&/^          [a-zA-Z]/{exit} g' >$(VERIFY_TMP)/vha-meta-res-limits.out
	@grep -q 'cpu:' $(VERIFY_TMP)/vha-meta-res-limits.out || { echo "FAIL: the meta chart does not forward a cpu limit for the data plane; its forwarded copy shadows the connectivity default, so an installation's container renders without one"; exit 1; }
	@grep -q 'memory:' $(VERIFY_TMP)/vha-meta-res-limits.out || { echo "FAIL: the meta chart does not forward a memory limit for the data plane; its forwarded copy shadows the connectivity default"; exit 1; }
	@./tests/verify-agentgateway-wiring.py $(VERIFY_TMP)/vha-meta.out
	@echo "ok: forwarded + controller replicas, spread and budget"
	@echo "--> the controller budget's guard: the packaging chart renders agentgateway.controller.podDisruptionBudget as the spec unchecked, so the meta chart refuses what the API server would"
	@HELM="$(HELM)" ./tests/verify-agentgateway-controller-budget.py $(CHART_DIR)
	@echo "All data-plane availability behaviors verified."

DPT_VM := $(VM)
DPT_POLICY := agent-platform-connectivity-tracing
DPT_EGRESS := agent-platform-connectivity-dataplane-otlp-egress

.PHONY: verify-dataplane-tracing
verify-dataplane-tracing: ## Assert the agentgateway data plane's trace export (giantswarm/giantswarm#36711): the connectivity chart renders the Gateway-scoped -tracing AgentgatewayPolicy (frontend.tracing, url and protocol from gateway.parameters.dataPlaneEnv, global.observability.traces.otlp winning when its endpoint is set) and -dataplane-otlp-egress (DNS + the endpoint's namespace on its port in the cilium flavour, the cluster entity for a host that is not an in-cluster Service, a namespaceSelector in the kubernetes one) exactly while an endpoint is set; none without a data plane or with no endpoint, no egress policy with networkPolicy off; gateway.parameters.podLabels reaches the pod template; gateway.tracing.randomSampling reaches the policy as a quoted CEL literal (the chart's 0.1 by default, a number or a boolean an installation sets as written; empty, null and 0 render none; the schema refuses what is not a literal between 0 and 1); the meta chart forwards the tenant label and the same sampling default.
	@echo "====> $@ ($(CHART_DIR) + $(CONNECTIVITY_DIR))"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(DPT_VM) --set 'gateway.parameters.podLabels.observability\.giantswarm\.io/tenant=giantswarm' >$(VERIFY_TMP)/vdt.out 2>&1 || { cat $(VERIFY_TMP)/vdt.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vdt.out AgentgatewayPolicy $(DPT_POLICY) >$(VERIFY_TMP)/vdt-pol.out || { echo "FAIL: no AgentgatewayPolicy $(DPT_POLICY) with the default data-plane endpoint"; exit 1; }
	@grep -q '^      kind: Gateway$$' $(VERIFY_TMP)/vdt-pol.out && grep -q '^      name: agentgateway$$' $(VERIFY_TMP)/vdt-pol.out || { echo "FAIL: the tracing policy does not target the data-plane Gateway"; cat $(VERIFY_TMP)/vdt-pol.out; exit 1; }
	@grep -q '^      url: "http://otlp-gateway.kube-system.svc:4317"$$' $(VERIFY_TMP)/vdt-pol.out && grep -q '^      protocol: GRPC$$' $(VERIFY_TMP)/vdt-pol.out || { echo "FAIL: the tracing policy does not export to the dataPlaneEnv endpoint over gRPC"; cat $(VERIFY_TMP)/vdt-pol.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vdt.out CiliumNetworkPolicy $(DPT_EGRESS) >$(VERIFY_TMP)/vdt-cnp.out || { echo "FAIL: no CiliumNetworkPolicy $(DPT_EGRESS)"; exit 1; }
	@grep -q 'gateway.networking.k8s.io/gateway-name: agentgateway' $(VERIFY_TMP)/vdt-cnp.out && grep -q 'io.kubernetes.pod.namespace: kube-system$$' $(VERIFY_TMP)/vdt-cnp.out && grep -q 'port: "4317"' $(VERIFY_TMP)/vdt-cnp.out && grep -q 'k8s-app: kube-dns' $(VERIFY_TMP)/vdt-cnp.out || { echo "FAIL: the egress policy does not admit DNS and kube-system:4317 for the data-plane pods"; cat $(VERIFY_TMP)/vdt-cnp.out; exit 1; }
	@if grep -q 'world\|kube-apiserver\|toCIDR' $(VERIFY_TMP)/vdt-cnp.out; then echo "FAIL: the egress policy admits more than DNS and the collector"; exit 1; fi
	@grep -A3 '^      template:$$' $(VERIFY_TMP)/vdt.out | grep -q '^            observability.giantswarm.io/tenant: giantswarm$$' || { echo "FAIL: gateway.parameters.podLabels does not reach the data-plane pod template"; exit 1; }
	@grep -q '^      randomSampling: "0.1"$$' $(VERIFY_TMP)/vdt-pol.out || { echo "FAIL: the tracing policy does not start traces for 0.1 of the requests with no traceparent (gateway.tracing.randomSampling)"; cat $(VERIFY_TMP)/vdt-pol.out; exit 1; }
	@echo "ok: defaults"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(DPT_VM) --set gateway.tracing.randomSampling=1 >$(VERIFY_TMP)/vdt-rs1.out 2>&1 || { cat $(VERIFY_TMP)/vdt-rs1.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vdt-rs1.out AgentgatewayPolicy $(DPT_POLICY) | grep -q '^      randomSampling: "1"$$' || { echo "FAIL: a number set by an installation does not reach randomSampling as its literal"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(DPT_VM) --set-string gateway.tracing.randomSampling=false >$(VERIFY_TMP)/vdt-rsb.out 2>&1 || { cat $(VERIFY_TMP)/vdt-rsb.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vdt-rsb.out AgentgatewayPolicy $(DPT_POLICY) | grep -q '^      randomSampling: "false"$$' || { echo "FAIL: a boolean set by an installation does not reach randomSampling as written"; exit 1; }
	@for v in 'gateway.tracing.randomSampling=' 'gateway.tracing.randomSampling=null' 'gateway.tracing.randomSampling=0'; do \
	  $(HELM) template t $(CONNECTIVITY_DIR) $(DPT_VM) --set "$$v" >$(VERIFY_TMP)/vdt-rs0.out 2>&1 || { cat $(VERIFY_TMP)/vdt-rs0.out; exit 1; }; \
	  $(PICK) $(VERIFY_TMP)/vdt-rs0.out AgentgatewayPolicy $(DPT_POLICY) >$(VERIFY_TMP)/vdt-rs0-pol.out || { echo "FAIL: no tracing policy with $$v (sampling off must keep the export of traced requests)"; exit 1; }; \
	  if grep -q 'randomSampling' $(VERIFY_TMP)/vdt-rs0-pol.out; then echo "FAIL: $$v still renders randomSampling"; exit 1; fi; \
	done
	@for v in 10% 1.5 always; do \
	  if $(HELM) template t $(CONNECTIVITY_DIR) $(DPT_VM) --set-string "gateway.tracing.randomSampling=$$v" >$(VERIFY_TMP)/vdt-rsbad.out 2>&1; then echo "FAIL: randomSampling $$v passed the schema"; exit 1; \
	  elif ! grep -q 'randomSampling' $(VERIFY_TMP)/vdt-rsbad.out; then echo "FAIL: randomSampling $$v failed for the wrong reason"; cat $(VERIFY_TMP)/vdt-rsbad.out; exit 1; fi; \
	done
	@echo "ok: random sampling"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(DPT_VM) --set global.observability.traces.otlp.endpoint=https://collector.example.com --set global.observability.traces.otlp.protocol=http/protobuf >$(VERIFY_TMP)/vdt-global.out 2>&1 || { cat $(VERIFY_TMP)/vdt-global.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vdt-global.out AgentgatewayPolicy $(DPT_POLICY) | grep -q '^      url: "https://collector.example.com"$$' || { echo "FAIL: global.observability.traces.otlp.endpoint does not win"; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vdt-global.out AgentgatewayPolicy $(DPT_POLICY) | grep -q '^      protocol: HTTP$$' || { echo "FAIL: http/protobuf does not map to HTTP"; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vdt-global.out CiliumNetworkPolicy $(DPT_EGRESS) | grep -q 'port: "443"' || { echo "FAIL: an external https collector is not on 443"; exit 1; }
	@echo "ok: the global endpoint wins"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(DPT_VM) --set networkPolicy.flavor=kubernetes --set networkPolicy.kubernetes.apiServerCIDR=10.9.0.1/32 >$(VERIFY_TMP)/vdt-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vdt-k8s.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vdt-k8s.out NetworkPolicy $(DPT_EGRESS) >$(VERIFY_TMP)/vdt-k8s-pol.out || { echo "FAIL: no NetworkPolicy $(DPT_EGRESS) in the kubernetes flavour"; exit 1; }
	@grep -q 'kubernetes.io/metadata.name: kube-system' $(VERIFY_TMP)/vdt-k8s-pol.out && grep -q 'port: 4317' $(VERIFY_TMP)/vdt-k8s-pol.out || { echo "FAIL: the NetworkPolicy does not admit kube-system:4317"; cat $(VERIFY_TMP)/vdt-k8s-pol.out; exit 1; }
	@echo "ok: kubernetes flavour"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(DPT_VM) --set 'gateway.parameters.dataPlaneEnv=null' >$(VERIFY_TMP)/vdt-none.out 2>&1 || { cat $(VERIFY_TMP)/vdt-none.out; exit 1; }
	@if grep -q 'name: $(DPT_POLICY)$$\|name: $(DPT_EGRESS)$$' $(VERIFY_TMP)/vdt-none.out; then echo "FAIL: tracing objects render with no endpoint"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) $(NO_DATA_PLANE) >$(VERIFY_TMP)/vdt-direct.out 2>&1 || { cat $(VERIFY_TMP)/vdt-direct.out; exit 1; }
	@if grep -q 'name: $(DPT_POLICY)$$\|name: $(DPT_EGRESS)$$' $(VERIFY_TMP)/vdt-direct.out; then echo "FAIL: tracing objects render without a data plane"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(DPT_VM) --set networkPolicy.enabled=false >$(VERIFY_TMP)/vdt-nonp.out 2>&1 || { cat $(VERIFY_TMP)/vdt-nonp.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vdt-nonp.out AgentgatewayPolicy $(DPT_POLICY) >/dev/null || { echo "FAIL: the tracing policy needs networkPolicy.enabled"; exit 1; }
	@if grep -q 'name: $(DPT_EGRESS)$$' $(VERIFY_TMP)/vdt-nonp.out; then echo "FAIL: the egress policy renders with networkPolicy.enabled=false"; exit 1; fi
	@echo "ok: guards"
	@$(HELM) template t $(CHART_DIR) $(VM) >$(VERIFY_TMP)/vdt-meta.out 2>&1 || { cat $(VERIFY_TMP)/vdt-meta.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vdt-meta.out HelmRelease agent-platform-connectivity | grep -A1 '^        podLabels:$$' | grep -q '^          observability.giantswarm.io/tenant: giantswarm$$' || { echo "FAIL: the meta chart does not forward the data plane's tenant label"; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vdt-meta.out HelmRelease agent-platform-connectivity | grep -A1 '^      tracing:$$' | grep -q '^        randomSampling: "0.1"$$' || { echo "FAIL: the meta chart does not forward gateway.tracing.randomSampling 0.1 to the connectivity release"; exit 1; }
	@echo "ok: $@"

# The data plane's buffer (giantswarm/agent-platform#630): the connectivity chart
# renders ONE Gateway-scoped -http AgentgatewayPolicy carrying
# frontend.http.maxBufferSize from gateway.http.maxBufferSize — the cap on what a
# tool may answer through the platform, since the MCP path reads every answer whole.
DPB_POLICY := agent-platform-connectivity-http
# The AgentgatewayPolicy names whose spec carries a frontend.http section.
HTTP_POLICIES := python3 -c 'import re,sys; docs=open(sys.argv[1]).read().split("\n---\n"); [print(re.search(r"^  name: (\S+)", d, re.M).group(1)) for d in docs if "kind: AgentgatewayPolicy\n" in d and re.search(r"^  frontend:\n(?:.*\n)*?    http:", d, re.M)]'
.PHONY: verify-dataplane-buffer
verify-dataplane-buffer: ## Assert the data plane's buffer (giantswarm/agent-platform#630): with a data plane the connectivity chart renders the Gateway-scoped -http AgentgatewayPolicy with frontend.http.maxBufferSize 8Mi (the chart's own number, not agentgateway's 2 MiB default), targeting the data-plane Gateway; a quantity or a byte count set by an installation reaches it as written; no other policy of the chart carries a frontend.http section (frontend policies merge field by field); empty renders none, no data plane renders none, a malformed quantity is refused by the schema; the meta chart forwards the same default to the connectivity release.
	@echo "====> $@ ($(CHART_DIR) + $(CONNECTIVITY_DIR))"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(DPT_VM) >$(VERIFY_TMP)/vdb-on.out 2>&1 || { cat $(VERIFY_TMP)/vdb-on.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vdb-on.out AgentgatewayPolicy $(DPB_POLICY) >$(VERIFY_TMP)/vdb-pol.out || { echo "FAIL: no AgentgatewayPolicy $(DPB_POLICY) with the data plane on"; exit 1; }
	@grep -q '^      kind: Gateway$$' $(VERIFY_TMP)/vdb-pol.out && grep -q '^      name: agentgateway$$' $(VERIFY_TMP)/vdb-pol.out || { echo "FAIL: the -http policy does not target the data-plane Gateway (a frontend policy may target nothing else)"; cat $(VERIFY_TMP)/vdb-pol.out; exit 1; }
	@grep -q '^      maxBufferSize: 8Mi$$' $(VERIFY_TMP)/vdb-pol.out || { echo "FAIL: the -http policy does not carry the chart's default maxBufferSize 8Mi"; cat $(VERIFY_TMP)/vdb-pol.out; exit 1; }
	@[ "$$($(HTTP_POLICIES) $(VERIFY_TMP)/vdb-on.out)" = "$(DPB_POLICY)" ] || { echo "FAIL: the policies with a frontend.http section are not $(DPB_POLICY) alone: $$($(HTTP_POLICIES) $(VERIFY_TMP)/vdb-on.out | tr '\n' ' ')"; exit 1; }
	@echo "ok: defaults"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(DPT_VM) --set gateway.http.maxBufferSize=16Mi >$(VERIFY_TMP)/vdb-q.out 2>&1 || { cat $(VERIFY_TMP)/vdb-q.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vdb-q.out AgentgatewayPolicy $(DPB_POLICY) | grep -q '^      maxBufferSize: 16Mi$$' || { echo "FAIL: a quantity set by an installation does not reach the policy as written"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(DPT_VM) --set gateway.http.maxBufferSize=16777216 >$(VERIFY_TMP)/vdb-i.out 2>&1 || { cat $(VERIFY_TMP)/vdb-i.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vdb-i.out AgentgatewayPolicy $(DPB_POLICY) | grep -q '^      maxBufferSize: 16777216$$' || { echo "FAIL: a byte count set by an installation does not reach the policy as the integer"; exit 1; }
	@echo "ok: an installation's own size"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(DPT_VM) --set gateway.http.maxBufferSize= >$(VERIFY_TMP)/vdb-none.out 2>&1 || { cat $(VERIFY_TMP)/vdb-none.out; exit 1; }
	@if grep -q 'name: $(DPB_POLICY)$$' $(VERIFY_TMP)/vdb-none.out; then echo "FAIL: the -http policy renders with the size empty (agentgateway's default is meant to apply)"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) $(NO_DATA_PLANE) >$(VERIFY_TMP)/vdb-direct.out 2>&1 || { cat $(VERIFY_TMP)/vdb-direct.out; exit 1; }
	@if grep -q 'name: $(DPB_POLICY)$$' $(VERIFY_TMP)/vdb-direct.out; then echo "FAIL: the -http policy renders with no data plane to target"; exit 1; fi
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(DPT_VM) --set gateway.http.maxBufferSize=8MB >$(VERIFY_TMP)/vdb-bad.out 2>&1; then echo "FAIL: 8MB (not a Kubernetes quantity) passed the schema"; exit 1; \
	elif ! grep -q "maxBufferSize" $(VERIFY_TMP)/vdb-bad.out; then echo "FAIL: 8MB failed for the wrong reason"; cat $(VERIFY_TMP)/vdb-bad.out; exit 1; fi
	@echo "ok: guards"
	@$(HELM) template t $(CHART_DIR) $(VM) >$(VERIFY_TMP)/vdb-meta.out 2>&1 || { cat $(VERIFY_TMP)/vdb-meta.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vdb-meta.out HelmRelease agent-platform-connectivity | grep -A1 '^      http:$$' | grep -q '^        maxBufferSize: 8Mi$$' || { echo "FAIL: the meta chart does not forward gateway.http.maxBufferSize 8Mi to the connectivity release"; exit 1; }
	@echo "ok: $@"

DAL_POLICY := agent-platform-connectivity-access-log
# The -access-log policy's fields as name=expression lines.
ACCESS_LOG_ATTRS := python3 -c 'import sys,yaml; [print(a["name"]+"="+a["expression"]) for a in next(d for d in yaml.safe_load_all(open(sys.argv[1])) if d)["spec"]["frontend"]["accessLog"]["attributes"]["add"]]'

.PHONY: verify-access-log
verify-access-log: ## Assert the data plane's access log fields (giantswarm/giantswarm#38023): with a data plane the connectivity chart renders the Gateway-scoped -access-log AgentgatewayPolicy whose frontend.accessLog.attributes add agent_instance_id, x-kagent-agent-instance-id read behind the Substrate egress predicate (the field is empty, and dropped, for any other caller), and request_id, the x-request-id request header (giantswarm/agent-platform#867); an installation's own field joins it; every entry off or no data plane renders none; an entry without an expression fails the render naming it; the meta chart forwards the same default to the connectivity release.
	@echo "====> $@ ($(CHART_DIR) + $(CONNECTIVITY_DIR))"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(DPT_VM) >$(VERIFY_TMP)/val-on.out 2>&1 || { cat $(VERIFY_TMP)/val-on.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/val-on.out AgentgatewayPolicy $(DAL_POLICY) >$(VERIFY_TMP)/val-pol.out || { echo "FAIL: no AgentgatewayPolicy $(DAL_POLICY) with the data plane on"; exit 1; }
	@grep -q '^      kind: Gateway$$' $(VERIFY_TMP)/val-pol.out && grep -q '^      name: agentgateway$$' $(VERIFY_TMP)/val-pol.out || { echo "FAIL: the -access-log policy does not target the data-plane Gateway"; cat $(VERIFY_TMP)/val-pol.out; exit 1; }
	@$(ACCESS_LOG_ATTRS) $(VERIFY_TMP)/val-pol.out >$(VERIFY_TMP)/val-attrs.out
	@printf '%s\n' 'agent_instance_id=(source.unverifiedWorkload.namespace == "ate-system" && source.unverifiedWorkload.serviceAccount == "atenet-egress") ? request.headers["x-kagent-agent-instance-id"] : ""' 'request_id=request.headers["x-request-id"]' | diff -u - $(VERIFY_TMP)/val-attrs.out || { echo "FAIL: the default fields are not agent_instance_id (x-kagent-agent-instance-id behind the Substrate egress predicate) and request_id (the x-request-id header), in name order"; exit 1; }
	@echo "ok: defaults"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(DPT_VM) --set gateway.accessLog.attributes.model.expression=llm.requestModel >$(VERIFY_TMP)/val-add.out 2>&1 || { cat $(VERIFY_TMP)/val-add.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/val-add.out AgentgatewayPolicy $(DAL_POLICY) >$(VERIFY_TMP)/val-add-pol.out && grep -q '^          - name: agent_instance_id$$' $(VERIFY_TMP)/val-add-pol.out && grep -q '^          - name: request_id$$' $(VERIFY_TMP)/val-add-pol.out && grep -q '^          - name: model$$' $(VERIFY_TMP)/val-add-pol.out || { echo "FAIL: an installation's own field does not join agent_instance_id"; exit 1; }
	@echo "ok: an installation's own field"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(DPT_VM) --set gateway.accessLog.attributes.agent_instance_id.enabled=false --set gateway.accessLog.attributes.request_id.enabled=false >$(VERIFY_TMP)/val-off.out 2>&1 || { cat $(VERIFY_TMP)/val-off.out; exit 1; }
	@if grep -q 'name: $(DAL_POLICY)$$' $(VERIFY_TMP)/val-off.out; then echo "FAIL: the -access-log policy renders with every entry off"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) $(NO_DATA_PLANE) >$(VERIFY_TMP)/val-direct.out 2>&1 || { cat $(VERIFY_TMP)/val-direct.out; exit 1; }
	@if grep -q 'name: $(DAL_POLICY)$$' $(VERIFY_TMP)/val-direct.out; then echo "FAIL: the -access-log policy renders with no data plane to target"; exit 1; fi
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(DPT_VM) --set gateway.accessLog.attributes.broken.enabled=true >$(VERIFY_TMP)/val-bad.out 2>&1; then echo "FAIL: an entry without an expression rendered"; exit 1; \
	elif ! grep -q "gateway.accessLog.attributes.broken has no expression" $(VERIFY_TMP)/val-bad.out; then echo "FAIL: an entry without an expression failed for the wrong reason"; cat $(VERIFY_TMP)/val-bad.out; exit 1; fi
	@echo "ok: guards"
	@$(HELM) template t $(CHART_DIR) $(VM) >$(VERIFY_TMP)/val-meta.out 2>&1 || { cat $(VERIFY_TMP)/val-meta.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/val-meta.out HelmRelease agent-platform-connectivity >$(VERIFY_TMP)/val-meta-conn.out
	@for f in agent_instance_id request_id; do grep -A12 '^      accessLog:$$' $(VERIFY_TMP)/val-meta-conn.out | grep -q "^          $$f:$$" || { echo "FAIL: the meta chart does not forward gateway.accessLog.attributes.$$f to the connectivity release"; exit 1; }; done
	@echo "ok: $@"

.PHONY: verify-engine
verify-engine: ## Assert the bundled Flux engine's two shapes: engine off (pure renderer, no CRD/hook/operator/identity) and engine on (the eleven CRDs, operator, FluxInstance, agent-platform-flux on every HelmRelease, the teardown hooks at pre-delete and post-delete, resource-policy keep on exactly the engine objects they remove). HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR))"
	@python3 tests/verify-engine.py $(CHART_DIR)
	@echo "flux engine shapes verified."

FLUX_ENGINE_DIR := $(CHART_DIR)/charts/flux-engine
.PHONY: verify-flux-crds
verify-flux-crds: ## Assert the flux-engine subchart's crds/ are byte for byte the pinned releases' CRDs (giantswarm/agent-platform#454): crds/flux-operator.yaml the upstream flux-operator chart at Chart.yaml's appVersion, crds/flux.yaml `flux install --export` of the two controllers at the Flux version its header names, each with the labels its header lists removed and its header naming the release; a deliberately stale copy fails naming the file and the release. Renders upstream over the network; `make sync-flux-crds` refreshes both. HELM selects the binary.
	@echo "====> $@ ($(FLUX_ENGINE_DIR))"
	@HELM="$(HELM)" python3 tests/verify-flux-crds.py $(FLUX_ENGINE_DIR)
	@echo "--> a deliberately stale CRD in each file fails naming the file and the release"
	@# The first served: true of each file becomes false: sed's 1,/re/ range ends
	@# at the first match after line 1, and line 1 of a crds/ file is always its
	@# generated header comment (tests/verify-flux-crds.py), never served: true.
	@# One file per sed: BSD sed has no per-file range reset.
	@stale="$(VERIFY_TMP)/verify-flux-crds-stale"; rm -rf "$$stale" && cp -r $(FLUX_ENGINE_DIR) "$$stale" && \
	for f in "$$stale/crds/flux-operator.yaml" "$$stale/crds/flux.yaml"; do sed -i.bak '1,/served: true/s/served: true/served: false/' "$$f" && rm "$$f.bak" || exit 1; done && \
	if HELM="$(HELM)" python3 tests/verify-flux-crds.py "$$stale" >"$$stale.out" 2>&1; then cat "$$stale.out"; echo "FAIL: a stale CRD passed"; exit 1; fi; \
	grep -q "FAIL: $$stale/crds/flux-operator.yaml is not the CRDs of the Flux Operator v" "$$stale.out" && \
	grep -q "FAIL: $$stale/crds/flux.yaml is not the CRDs of Flux v" "$$stale.out" && \
	grep -q "make sync-flux-crds" "$$stale.out" || { cat "$$stale.out"; echo "FAIL: the drift report does not name both files, their releases and the fix"; exit 1; }
	@echo "flux engine CRDs verified."

.PHONY: sync-flux-crds
sync-flux-crds: ## Write the flux-engine subchart's crds/ from the pinned releases: the Flux Operator at Chart.yaml's appVersion, Flux at FLUX_VERSION (default: the version crds/flux.yaml names). Run it after a Flux Operator bump, then `make golden-update` (the CRD hook carries crds/flux-operator.yaml); golden-regen does both on Renovate branches. HELM selects the binary.
	@HELM="$(HELM)" python3 tests/verify-flux-crds.py --write $(if $(FLUX_VERSION),--flux-version $(FLUX_VERSION)) $(FLUX_ENGINE_DIR)

.PHONY: pinned-helm
pinned-helm: ## Resolve the helm golden-update and verify-target render tests/golden/ with (GOLDEN_HELM): HELM when it is HELM_PINNED_VERSION, else that version fetched from get.helm.sh into .bin/ once, the way CI fetches it. Prints the HELM= it resolved to.
	@if [ "$(GOLDEN_HELM)" = "$(HELM_PINNED)" ] && [ ! -x "$(HELM_PINNED)" ]; then \
		echo "--> fetching helm $(HELM_PINNED_VERSION) into $(HELM_PINNED_DIR) ($(HELM) is $(or $(HELM_VERSION),not runnable))"; \
		rm -rf "$(HELM_PINNED_DIR)" "$(HELM_PINNED_DIR).tmp" && mkdir -p "$(HELM_PINNED_DIR).tmp" \
			&& curl -fsSL --connect-timeout 20 --max-time 180 --retry 5 --retry-delay 10 --retry-all-errors "https://get.helm.sh/helm-$(HELM_PINNED_VERSION)-$(HELM_PLATFORM).tar.gz" | tar xz -C "$(HELM_PINNED_DIR).tmp" \
			&& mv "$(HELM_PINNED_DIR).tmp" "$(HELM_PINNED_DIR)" && [ -x "$(HELM_PINNED)" ] \
			|| { echo "FAIL: cannot fetch helm $(HELM_PINNED_VERSION) for $(HELM_PLATFORM) from get.helm.sh; pass HELM=<a $(HELM_PINNED_VERSION) binary>"; exit 1; }; \
	fi
	@echo "HELM=$(GOLDEN_HELM)"

.PHONY: golden-update
golden-update: pinned-helm ## Re-render the shapes of tests/golden/ and write them back, after pinning the customer BOM at the floors of components.*.versionRange (tests/floors.py: values.yaml is the one place a floor is declared). Run it when a change moves the rendered output or a floor on purpose, and commit the diff: it is what a reviewer reads to see which objects moved. Renders with the helm CI pins (pinned-helm resolves or fetches it).
	@echo "====> $@ ($(CHART_DIR)/examples/customer-bom.yaml, tests/golden/)"
	@$(FLOORS) bom --write
	@HELM="$(GOLDEN_HELM)" python3 tests/verify-target.py --update $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "$@: review the tests/golden/ diff before committing — it is the rendered blast radius of this change"

.PHONY: verify-target
verify-target: pinned-helm ## Assert one release of this chart per target cluster (giantswarm/agent-platform#328): gitops.target.kubeConfig.secretRef stamps spec.kubeConfig.secretRef (name, key when set) onto every component HelmRelease and changes nothing else — unset, the meta and connectivity renders match the committed renders in tests/golden/ (`make golden-update` to regenerate); components.muster / components.dicebear gain enabled (off = no release, the roster says so, the connectivity chart drops the /mcp route, muster's egress policy, every rule selecting its pods and the avatars host in the portal's CSP); the knob with the bundled engine fails; no hook Job renders with the knob; the serving- and runtime-shaped toggle sets (ci/test-slice-*-values.yaml) render alone, combined (the union, the first slice's documents unchanged — an in-place upgrade) and with the knob (ci/test-target-values.yaml), agentgateway off beside the platform's release and on for a workload cluster; the schema. The lookup guards (a foreign helm-controller, a second owner of a component's CRDs — components.<name>.ownedCrds) need a live cluster: README "One release per target cluster". It renders with the helm CI pins (pinned-helm resolves or fetches it).
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@HELM="$(GOLDEN_HELM)" python3 tests/verify-target.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "target cluster shapes verified."

.PHONY: verify-serving-slice
verify-serving-slice: ## Assert the serving slice (giantswarm/agent-platform#326): examples/serving-slice.yaml renders exactly the three llm-d releases and connectivity (no muster, dicebear, valkey, kagent, Backstage, agent-manager, model-manager, agentgateway; the engine off) — kserve-runtime-configs after kserve-llmisvc-crd into the release namespace with the well-known configs on, the runtimes off, the llm-d-fast/ prefix as imageRegistry — the prefix the pre-pull's llm-d-cuda reference carries (#568) — and its block held back from connectivity; KServe's ingress-gateway value derived onto kserve-llmisvc-resources (a differing copy fails, an equal one is a no-op, none with the Gateway off); runtimeClassName nvidia forwarded; the target knob adds agentgateway and stamps every kubeConfig. The connectivity chart with the forwarded values: the models Gateway on models.<global.domain> with the wildcard Secret and the external-dns hostname, ONE Strict AgentgatewayPolicy on the Gateway (audience dex-k8s-authenticator, inheritance Override, the issuer), the JWKS backend at the issuer's host on 443 with TLS (for a Google issuer at www.googleapis.com:443 /oauth2/v3/certs, the controller's egress opening www.googleapis.com, giantswarm/agent-platform#1171), the discovery ConfigMap's gateway entry; a Certificate only with tls.issuerRef.name; nothing with modelsGateway.enabled false (the default: the Gateway is the slice's, the profile turns it on); the guards name their key. The four 24 GB presets (the September 2026 line-up, giantswarm/agent-platform#591): schema keys, a signed model image and no serving image, tools and reasoning on with their parsers, one GPU, <= 24 GiB, requests within what a g6.xlarge leaves a predictor after the kubelet's reservations and the daemonsets (#502), the description naming the instance. Every shipped preset's resources.gpus equals the tensor-parallel size its arguments set (1 without the flag): the well-known template adds no --tensor-parallel-size unless spec.parallelism.tensor is set, which model-manager never does, so a four-GPU preset's flag is the one on the command line. Every shipped preset carries its model family's parsers (files/model-serving/model-families.yaml, giantswarm/agent-platform#313: one row per family matched on spec.model.id, the tool-call parsers, the reasoning parser and the chat-template expectation from the family's vLLM recipe, every parser one the runtime's vLLM registers): tagged tools ⇒ --enable-auto-tool-choice and a tool-call parser of the row, tagged reasoning ⇒ the row's reasoning parser, a parser the row does not list and a preset of a family the table lacks fail naming preset, family and parser, a mounted chat template's file is present. Every shipped preset's arguments survive the llm-d template's entrypoint: its exact eval "… $@" (#532), run over the preset's args with argv dumped in place of vLLM, yields one word per argument and every JSON value parses; a values preset whose argument carries whitespace, a quote or a shell metacharacter outside single quotes fails the render naming the guard; no shipped preset carries --disable-fastapi-docs and a values preset with it fails the render naming the flag (it removes the route list model-manager reads the interfaces from, giantswarm/agent-platform#602); a preset carrying the removed classic fields spec.runtime or spec.predictor fails the render naming them; a values preset's spec.router.scheduler is published unchanged, another key under spec.router or a non-boolean scheduler fails the render naming it. The cache claim (#483): no PersistentVolumeClaim object — a post-install,post-upgrade hook Job server-side applies hf-cache (keep, RWO, 100Gi on the chart's gp3 class at 500 MiB/s / 3000 IOPS, named with a digest of provisioner and parameters — a parameter change renders a new class, #570; the class incl. "-", size, volumeName and access-mode knobs) as <release>-hooks with get/create/patch on claims — its script, run against a stub kubectl, keeps an existing claim's class and size (grows, never shrinks; a Pending claim on a class the cluster lacks fails naming the way out); cache.enabled false or an existing claim render neither hook nor identity; the serving namespace carries helm.sh/resource-policy: keep with the cache on and off (#565: a namespace kept only with the cache on took a claim an earlier slice left there down with it), not with namespace.keep false. The model pods' traces (giantswarm/giantswarm#36711): components.kserve-runtime-configs on the 0.6.x line; the release carries the tracing preset's exporterEndpoint and tenant pod label from global.observability.traces.otlp (a moved endpoint and tenant follow, an empty tenant drops the label), with upstream's sampler; <release>-model-serving-otlp-egress opens the preset's endpoint (modelServing.networkPolicy.otlpEndpoint) to the workload pods in both flavours (the cluster entity / an ipBlock for an address outside a Service); an explicit preset endpoint wins and the egress follows it; an http/protobuf global fails naming the key in both charts; no endpoint, no policy. The live half (a served LLMInferenceService answers 200 with a person's id_token and 401 without; no bearer in the model server's log) runs on a GPU cluster: README "The serving slice and the models Gateway". HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 tests/verify-serving-slice.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "serving slice verified."

.PHONY: verify-runtime-slice
verify-runtime-slice: ## Assert the runtime slice (giantswarm/agent-platform#317): examples/runtime-slice.yaml renders exactly kagent-crds, substrate-crds, substrate, google-access-token-credential-provider, kagent, agentgateway and connectivity (no muster, dicebear, valkey, Backstage, agent-manager, model-manager, MCP server; the engine off); the kagent release carries the profile's snapshot location and the profile without one fails naming it; the target knob stamps every kubeConfig and renders no hook Job; the connectivity chart with the forwarded values renders nothing of muster, no HTTPRoute, the Substrate hops' policies and the agentgateway controller's policy. The live half (an agent placed there by agent-manager becomes Ready, giantswarm/agent-manager#22): README "The runtime slice on workload clusters". HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@HELM="$(HELM)" python3 tests/verify-runtime-slice.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "runtime slice verified."

.PHONY: verify-serving-teardown
verify-serving-teardown: ## Assert the serving slice's ordered teardown (giantswarm/agent-platform#527): the <release>-serving-teardown hook Job renders at pre-delete (weight -2, the helm image, as <release>-hooks with that identity and its apiserver egress policy rendered for it, the engine off too; before the engine's teardown waves with it on) while kserve-llmisvc-resources and kserve-runtime-configs are on, and not with either off offline (the pre-upgrade case needs the live HelmRelease a lookup finds) or with gitops.target.kubeConfig. Its script, against a stub kubectl: the controller's release deleted and waited for, its Deployment and the llmisvc webhook configuration waited for, then the configs of kserve-runtime-configs (no other release's) deleted and freed of serving.kserve.io/llmisvcconfig-finalizer through the CRD's storage version (other finalizers kept), then the configs' release; a re-run with everything gone touches no config. The live half (the slice switched off in place and uninstalled with no release UninstallFailed and no config terminating) runs in agentlab. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR))"
	@python3 tests/verify-serving-teardown.py $(CHART_DIR)
	@echo "serving teardown verified."

.PHONY: verify-preset-weights
verify-preset-weights: ## Assert every shipped serving preset's requirements match the Hub: weightsGiB its checkpoint's size (giantswarm/agent-platform#535), minComputeCapability the GPU generation its weights need (giantswarm/agent-platform#832). Each preset's spec.model.id is sized the way model-manager sizes a fit — model.safetensors.index.json's metadata.total_size when it agrees with the shards it maps (a stale index is overruled by their sum), else the sum of the *.safetensors files — and passes at >= the Hub's size and <= 15 % above it; a preset the Hub cannot size fails. Its declared minComputeCapability is at or above what the checkpoint's quantization and dtype need, read the way model-manager's serve-time fit reads them (config.json, params.json for the mistral format, hf_quant_config.json for a ModelOpt mixed-precision checkpoint): FP8 weights 8.9 (below it the FP8 Marlin fallback answers wrong), pure NVFP4 weights 8.6 (the weight-only FP4 Marlin path proven on the A10G), mixed FP8+FP4 8.9, bf16 activations 8.0 (int4 and MXFP4 weights are dequantized to them), a CUTE_DSL_ARCH pin to Blackwell 10.0; a preset declaring none, or one the Hub cannot judge, fails. The three fixtures (tests/fixtures/serving-preset-*.yaml) are the negative controls and must verify as understated, overstated and floor-understated. Network: the Hub API.
	@python3 tests/verify-preset-compute.py
	@echo "====> $@ ($(CONNECTIVITY_DIR)/files/model-serving/presets)"
	@python3 tests/verify-preset-weights.py $(CONNECTIVITY_DIR)/files/model-serving/presets
	@python3 tests/verify-preset-weights.py --expect understated tests/fixtures/serving-preset-weights-understated.yaml
	@python3 tests/verify-preset-weights.py --expect overstated tests/fixtures/serving-preset-weights-overstated.yaml
	@python3 tests/verify-preset-weights.py --expect floor-understated tests/fixtures/serving-preset-floor-understated.yaml
	@echo "preset weights and GPU generations verified against the Hub."

# The live half of verify-serving-slice that needs no GPU (giantswarm/agent-platform#505). Not a
# verify-* target: it reads a cluster, so verify-all must not collect it.
GATEWAY ?= models
CONTROLLER_NAMESPACE ?= agent-platform
.PHONY: live-serving-slice
live-serving-slice: ## Against the current kubeconfig (KUBE_CONTEXT= selects a context), a cluster with the serving slice installed: the models JWT policy's Accepted condition is Valid on every ancestor and the agentgateway controller's jwks-store holds keys for the backend's URL — the controller fetches every JWKS and pushes the keys to the data plane, so a failed fetch is `401 token uses the unknown key` for every caller; on a failure the JWKS URL and the controller's `error fetching jwks` lines are printed. NAMESPACE=<the slice's release namespace> (required), GATEWAY=models, CONTROLLER_NAMESPACE=agent-platform.
	@test -n "$(NAMESPACE)" || { echo "usage: make live-serving-slice NAMESPACE=<the slice's release namespace> [GATEWAY=models] [CONTROLLER_NAMESPACE=agent-platform] [KUBE_CONTEXT=<context>]"; exit 2; }
	@echo "====> $@ (namespace $(NAMESPACE), gateway $(GATEWAY), controller in $(CONTROLLER_NAMESPACE))"
	@python3 tests/verify-serving-slice-live.py --namespace "$(NAMESPACE)" --gateway "$(GATEWAY)" --controller-namespace "$(CONTROLLER_NAMESPACE)" $(if $(KUBE_CONTEXT),--context "$(KUBE_CONTEXT)")

.PHONY: verify-serving-slice-store
verify-serving-slice-store: ## Assert tests/verify-serving-slice-live.py reads the agentgateway controller's jwks-store ConfigMaps in the shape the controller writes them (giantswarm/agent-platform#515): over tests/fixtures/jwks-store-configmaps.json (a copied store — the models issuer with two keys, an issuer with an empty key set, a labelled ConfigMap without the entry) the entries carry the writer's fields ({requestKey, url, fetchedAt, jwks}, no count field), the key count comes from the `jwks` JSON string, the live check passes for the issuer's URL naming the ConfigMap and the kids, fails naming the URL for the empty set and for a URL the store does not hold, and fails naming the ConfigMap when `jwks` is not a JWKS document. Offline, stdlib-only.
	@echo "====> $@"
	@python3 tests/verify-serving-slice-store.py
	@echo "serving slice live check's store reader verified."

.PHONY: verify-gpu-operator
verify-gpu-operator: ## Assert the GPU operator component (giantswarm/agent-platform#327): components.gpu-operator off by default (no release, the roster says so, the gpu-operator values block held back from connectivity); on, ONE OCIRepository (the catalog's gpu-operator wrapper chart, 1.x) + ONE HelmRelease into kube-system (release history there too, crds CreateReplace on install and upgrade, no dependsOn, no global) with the values nested under the wrapper's subchart key — the Flatcar row, driver and toolkit off, plus the DCGM exporter ServiceMonitor's tenant label — and nothing else of the render moved but the roster entry; the pre-installed-driver row (gpu-operator.toolkit.enabled=true) reaches the release with the driver off; the target knob stamps kubeConfig.secretRef on it; the one-owner guard is silent offline with the nvidia.com, Flux and App APIs served; the schema refuses a non-boolean toggle; the BOM pins the exact version and the pin reaches the OCIRepository. The lookup guard itself needs a cluster: tests/fixtures/gpu-operator-foreign-owner.yaml (README "The GPU operator"). HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR))"
	@python3 tests/verify-gpu-operator.py $(CHART_DIR)
	@echo "GPU operator component verified."

.PHONY: verify-cluster-manager
verify-cluster-manager: ## Assert the cluster-manager component (giantswarm/agent-platform#316): components.cluster-manager off by default (no release, the roster says so, its two blocks held back from connectivity, nothing named cluster-manager in the connectivity render); on, ONE OCIRepository (the catalog's cluster-manager chart, >=0.22.0, uncapped) + ONE HelmRelease dependsOn muster with the block forwarded — the pinned Service name, the OAuth resource server acting as the caller, the muster registration with forwardToken and the kube-apiserver's audience, global injected, modelManager.namespace derived from the platform's namespace (an own value must agree) — and nothing else of the render moved but the roster entry and the two blocks; the connectivity chart renders the ingress (muster + probes), egress (DNS, the kube-apiserver, the identity provider, the workload clusters' API servers on their ports, the extra names and blocks) and muster-to policies in both flavors, none while the component is off; the prewarm placeholder's PriorityClass agent-platform-prewarm-placeholder (-1000, Never, not the global default) with the component on — the gpu-node-pool chart's default pool.prewarm.priorityClassName, one owner per installation (giantswarm/agent-platform#539) — none off or with clusterManager.prewarmPriorityClass.enabled false, name and value knobs; the guards (muster off, a missing identity input, a bad CIDR, no ports, a placeholder priority at or above 0 or fractional, a reserved or malformed class name); the target knob; the schema refuses a non-boolean toggle; the BOM pins the exact version and the pin reaches the OCIRepository. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 tests/verify-cluster-manager.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "cluster-manager component verified."

.PHONY: verify-workspace-manager
verify-workspace-manager: ## Assert the workspace-manager component behind the one switch workspaces.enabled (giantswarm/agent-platform#884): off by default no release, neither its roster entry (gatedRoster) nor its three blocks reach connectivity, and the meta (default, CI, kagent) and connectivity (default, CI) renders are byte-identical to those without the component; a components.workspace-manager.enabled that disagrees with the switch fails either way; on with a GitHub and a second provider instance (tests/fixtures/workspaces-values.yaml) ONE OCIRepository + ONE HelmRelease dependsOn muster and connectivity (the grant key Secret first) with the block forwarded (the Service name, OAuth, the chart's own muster registration pinned to the github instance's App (its OAuth client Secret derived, the issuer the fixture's, else the github instance's <url>/apps/<app.id>), the provider instances, the grant's key, storage.storageClassName from workspaces.storage), every credential a Secret reference, workspaces.namespace derived from kagent's, kagent.address the kagent controller's Service with kagent on from the workspace-manager 0.4.0 floor (an own address wins), empty keys not forwarded; the pin's guards (two or no github instances without an own provider, an unknown provider, no client-secret key, no issuer to take, a floor below 0.10.0) and the component chart at the BOM's pin rendering the pinned MCPServer and --muster-provider; workspaces.organizations forwarded as the chart's organizations map, the component chart at the BOM's pin rendering one Role and RoleBinding in kagent and one in its own namespace for the manager's ServiceAccount, cluster-wide only get on PersistentVolumes (the workspace volume the grant names), StorageClasses (the class a volume grows on) and its CRD and no member binding, a duplicate, groupless, empty-group or non-DNS Organization, an own workspace-manager.organizations and rbac.create false refused (giantswarm/agent-platform#886); nothing else moved (muster.* included) but the kagent release's jwt Session admission (verify-workspace-session-admission) and the klaus-gateway release's workspaces.toolsPrefix (verify-klausgateway-workspaces), and no MCPServer of the platform's; inline credentials, duplicate or non-DNS names and a missing kind fail naming the path; the connectivity chart's ingress (muster, kagent's controller, probes), egress (DNS, the Kubernetes API, kagent's controller, the issuer, each provider instance's hosts on their ports), muster-to, kagent-controller-to and workspace-manager-to-kagent-controller policies in both flavors and its guards; the schema; the BOM pin. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 tests/verify-workspace-manager.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "workspace-manager component verified."

.PHONY: verify-valkey-users
verify-valkey-users: ## Assert the platform Valkey's own ACL users for klaus-gateway, the bundled mcp-kubernetes, muster and credential-api (giantswarm/agent-platform#1452): declared in valkey.valkey.auth.aclUsers with their passwordKey, each limited to its keys (klaus-gateway the base of its routing prefix, mcp-kubernetes its OAuth store's prefix) and commands with no channels, each client logging in as its user from the Valkey's users Secret, an own username standing; nothing declared, both stay on the default user; muster's user with its approval channel; mcp-kubernetes below 1.18.0 and muster below 5.80.0-rc.8 on the default user; a declared user no client logs in as denied everything, and the Valkey chart taking the values; the chart owning every user's permissions; the guard for a routing prefix without route:. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR))"
	@python3 tests/verify-valkey-users.py $(CHART_DIR)
	@echo "Valkey users verified."

.PHONY: verify-toolchain-manager
verify-toolchain-manager: ## Assert the toolchain-manager component (giantswarm/giantswarm#38787): off by default no release, neither its roster entry (gatedRoster) nor its block reach connectivity, and nothing of the render names it; on, ONE OCIRepository (the catalog's toolchain-manager chart on its range) + ONE HelmRelease dependsOn muster with the block forwarded in helm-mcp-lib's layout — oauth.resourceServer.trustedIssuers from global.identity, else muster's login (its client and the cross-client audiences muster requests, the issuer's CA from global.identity.ca), muster.mcpServer.auth.requiredAudiences, observability.metrics.serviceMonitor, the muster registration on, the giantswarm/agent-toolchains source with additionalSources after it (not forwarded as such), global injected; with workspaces on the registration can use the workspace-manager GitHub provider App by name; old GitHub App pins are refused; own values stand; no muster.mcpUrl or muster.agentManagerToolsPrefix; muster off turns the registration off and drops the dependsOn; agent-manager's muster.toolchainsToolsPrefix x_<the MCPServer name>_ while the component is on from agent-manager 2.14.0, an own value that differs failing; with klaus-gateway's reviews on, from toolchain-manager 0.4.0, its klausGateway.url and .audience and its ServiceAccount in klaus-gateway's reviews.allowedCallers after the own callers, else the chart's default; connectivity receives the roster and the MCP backend entry and admits muster to the manager's pods in both flavors; kagent's controller.sessionToolImageRepositories the sources' registries from kagent 1.26.0, an own list standing; while the component is on, agent-manager's toolchains.repository (the first source's registry) and toolchains.registryConfig.secretName (toolchain-manager.registryPullSecret, from agent-manager 2.16.0) and Substrate's atelet.imagePullSecrets (the pull secret, from Substrate 1.18.0), own entries kept, none off or below a floor; with toolchain-manager.github.oauth.client.id the manager's own authorization server signing in at the platform's Dex as toolchain-manager, its grants on the platform Valkey as its own ACL user (oauth.storage, the user's permissions, the Valkey's admission), the connect route to /connect/github and /oauth/callback on its host with the data plane's egress, own keys standing, nothing without the client; the guards (no issuer, no OAuth client, a repository named twice, a differing registryConfig.secretName, the auth block and muster.mcpServer.requiredAudiences 0.8.0 refuses, a versionRange whose floor is below 0.8.0-rc.6); the BOM pin. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 tests/verify-toolchain-manager.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "toolchain-manager component verified."
.PHONY: verify-connector-manager
verify-connector-manager: ## Assert the connector-manager component (giantswarm/giantswarm#39277): off by default no release and nothing of the render names it; on, ONE OCIRepository (the catalog's connector-manager chart on its range) + ONE HelmRelease dependsOn muster with the block forwarded and the derived keys — helm-mcp-lib's oauth layout (oauth.resourceServer.authorizationServers the issuer without its trailing slash; oauth.authorizationServer.openIDProvider issuer and client ID from muster's login only where global.identity leaves them unset, no client Secret; the derived Dex trustedIssuers, CA, overrides and disabled cases, and equivalence in the published chart with helm-mcp-lib 0.8.0 implicit trust), muster.mcpServer.auth.requiredAudiences, namespaces.default muster's namespace (muster.muster.namespace, inKagentNamespace), namespaces.selector exactly muster's mcpServerNamespaceSelector (none, the organizations', after the change-over, an own one; the organizations' while muster serves public-agents beside them by its mcpServerNamespaceSelectors from muster 5.75.0-rc.1), namespaces.public public-agents only after the change-over with muster serving public-agents (absent before it, and after it below muster 5.75.0-rc.1; an own empty value takes it), namespaces.flux agentPlatformOrganizations.fluxNamespace with the organizations on, no remote target and a connector-manager floor of 0.5.0 (absent with fluxNamespace empty, the organizations off, a remote target or a floor below 0.5.0, a 0.5.0 prerelease and gitops.prereleases' widening included, where the render passes; an own equal value renders, an own empty one is dropped, one that differs fails naming the key, with muster off too), the connector-manager chart the default range selects (pulled from gsoci.azurecr.io: needs network access) rendering from the forwarded values a Role in the Flux namespace that lists Kustomizations and its RoleBinding to the ServiceAccount its Deployment runs as, muster's governance entry for connector-manager with the safe reads list_connectors and get_connector (no get_info), musterPeers muster's pods, muster.url and oauthCallbackPath from muster's mcpClient, github.tokenExchange from muster's broker client connector-manager (clientID its key, the Secret of its reference); own values stand (the OpenID Provider, the authorization servers, the key and credential-api; the advertised issuer and the login egress follow an own issuer); muster off turns the registration off and drops the dependsOn; connectivity receives the roster entry and the MCP backend entry (the MCP port, ingressPolicy false, kubernetesAPI and identityProvider only while the chart's NetworkPolicy is on, the login only with its OAuth); the connectivity chart's Cilium policy for its pods, rendered from those values: the kubelet's probes alone while the chart's NetworkPolicy is on (musterPeers derived, [] or narrowed), muster in its own namespace on the MCP port too while it is off; the guards (no issuer, an own oauth.idp, a differing namespace, selector or public namespace (another one after the change-over, public-agents before it, one that is no string), a broker without baseUrl, with two audiences, another secret key, or a Secret in another namespace than the manager's). Needs PyYAML and network access to gsoci.azurecr.io. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR))"
	@python3 tests/verify-connector-manager.py $(CHART_DIR)
	@echo "connector-manager component verified."
.PHONY: verify-chatgpt-personal-login
verify-chatgpt-personal-login: ## Assert the wiring of a person's own ChatGPT login (giantswarm/giantswarm#38731): the platform's prerequisites derive muster's provider App chatgpt (flow chatgptDeviceCode) and the connectivity release's EgressPolicy chatgpt in the kagent namespace (https://chatgpt.com, Authorization from muster's credential provider at chatgpt/api under /backend-api/codex/), nothing on the kagent release, an own muster App stands, muster's chart takes the values, and without a prerequisite (muster's token encryption, its OAuth client, kagent, the muster floor) nothing is derived; the muster chart refuses the App without its encryption key. Network: gsoci.azurecr.io (the component charts). HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR))"
	@python3 tests/verify-chatgpt-personal-login.py $(CHART_DIR)
	@echo "ChatGPT personal login verified."

.PHONY: verify-egress-policies
verify-egress-policies: ## Assert the platform's EgressPolicies (egressPolicies): the meta chart derives chatgpt while the ChatGPT login is on, an installation's entry replaces the derived one of its name whole, an own name is added and false removes a derived one; only the derived map reaches the connectivity release (omitKeys); true, a key that is no object name, a value that is no object, a template expression and egressPolicies with kagent off fail naming the key; models keeps its checks on the shared validation (agent-platform.validateObjectMap); the connectivity chart renders one EgressPolicy per object entry in the kagent namespace, none for false and none with kagent off. Needs PyYAML. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM=$(HELM) python3 tests/verify-egress-policies.py $(CHART_DIR)
	@echo "EgressPolicies verified."

.PHONY: verify-forge-egress-policies
verify-forge-egress-policies: ## Assert the forge EgressPolicies (agent-platform.workspaceManager.egressPolicies): one per workspace-manager.providers instance whose grants muster's credential provider releases, named after it, listing exactly the hosts workspace-manager's Hosts() lists for each case of tests/fixtures/workspace-manager-hosts.yaml (github.com with api and uploads, GitHub Enterprise on one host or with an API host, gitlab.com, a GitLab with a port, under a path, with an API host): the git host Basic with muster's <instance>/git, an API host Bearer with <instance>/api, an API under the git host an override of its path prefix, muster's gitUsers the user Hosts() names; WORKSPACE_MANAGER_DIR=<checkout> also fails when the pinned Go sources (Hosts, apiPrefix, the url defaults) changed; none without sign-in, for another kind or with kagent off; an own credentialProvider.authority stands; <instance>: false removes it, an own entry replaces it, an instance named chatgpt beside the ChatGPT login fails; the connectivity chart renders each curated in the kagent namespace. Needs PyYAML. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM=$(HELM) WORKSPACE_MANAGER_DIR=$(WORKSPACE_MANAGER_DIR) python3 tests/verify-forge-egress-policies.py $(CHART_DIR)
	@echo "forge EgressPolicies verified."

.PHONY: verify-chatgpt-egress-refs
verify-chatgpt-egress-refs: ## Assert the ChatGPT login refs hook: with egressPolicies.chatgpt the post-install/post-upgrade hook <release>-chatgpt-egress-refs renders and the hook identity gets a Role in the kagent namespace with get and list on modelconfigs and agenttemplates and get, list and patch on agents, nothing of it without egressPolicies.chatgpt or with kagent off; run against a stub kubectl, it appends {name: chatgpt} to the egressPolicyRefs of every Agent whose AgentTemplate or inline template names a ModelConfig of the kagent namespace on the Codex backend, keeps the refs it has, leaves every other Agent, changes nothing on a second run and exits 0 without api.kagent.dev/v1alpha3; agent-platform-platform-tenant-credential-refs skips an Agent update of egressPolicyRefs alone. Needs PyYAML and jq. HELM selects the binary.
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@command -v jq >/dev/null || { echo "FAIL: jq is not installed; the hook script runs it"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-chatgpt-egress-refs.py $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-workspace-provider-apps
verify-workspace-provider-apps: ## Assert muster's provider Apps of the workspace provider instances, GitHub and GitLab sign-in side by side (giantswarm/giantswarm#38672): with two instances with sign-in (tests/fixtures/workspaces-provider-apps-values.yaml) the muster release keeps one App per instance (github: the pin's issuer, GitHub's endpoints and iss, its client Secret; gitlab: its url as issuer, <url>/oauth/revoke, default scopes, git user oauth2), the workspace-manager's registration names both and pins none, muster's credentialProvider releases both (gitlab with git user oauth2), and the component charts at the BOM's pins take the values; one instance with sign-in renders as before (pinned, no Apps); the github issuer derived as <url>/apps/<app.id> on the instance's url; an own pin, own auth.providerApps and an own muster App stand; the guards (an App of no instance, an underivable App, the workspace-manager floor 0.12.0, the muster floor 5.48.0, muster.muster.oauth.mcpClient off). Network: gsoci.azurecr.io (the component charts). HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR))"
	@python3 tests/verify-workspace-provider-apps.py $(CHART_DIR)
	@echo "workspace provider Apps verified."

.PHONY: verify-workspace-storage
verify-workspace-storage: ## Assert the workspace StorageClass value and its presets (giantswarm/agent-platform#900): with workspaces on, workspaces.storage.storageClassName defaults to workspaces-rwx in both charts (emptied, the render fails naming the key), the block reaches connectivity and the name the workspace-manager release as storage.storageClassName (an own value must agree), and a preset renders nothing with the switch off; the presets efs (efs.csi.aws.com, an access point per volume on the file system, TLS), azureFiles (file.csi.azure.com, protocol nfs, PremiumV2_LRS, a private endpoint, nconnect and actimeo) and nfs (nfs.csi.k8s.io, the server's export, NFS 4.1 hard) each render ONE class of the name, Delete / Immediate / expandable, with the preset's provisioner, parameters and mount options (tests/fixtures/workspaces-storage-*-values.yaml), through the meta chart too; parameters merge over the preset's, mountOptions replace them, an empty networkEndpointType drops the parameter, create false renders no class; the guards (create without a preset, an unknown preset — the schema's enum, then the guard behind it —, efs without fileSystemId, nfs without server, azureFiles with another protocol, naming the missing file modes and links) in both charts. LIVE_CONTEXT=<kube context> adds the two guards that need a cluster — a class another owner created is not replaced, a provided Azure Files class over SMB is refused, one over NFS passes — creating and deleting StorageClasses named ap-verify-workspace-storage-* there (a lab cluster, never an installation); empty, they are skipped. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@LIVE_CONTEXT=$(LIVE_CONTEXT) python3 tests/verify-workspace-storage.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "workspace storage verified."

.PHONY: verify-session-retention
verify-session-retention: ## Assert kagent's idle TTL is the one limit on a workspace Session's directory (giantswarm/agent-platform#1007): the kagent release carries config.sessions.idleTtl 1209600s by default (the kagent chart's is 604800s), workspaces off too, and an own TTL, 0s included; the workspace-manager release carries no sessions block, only an own sessions.unknownTtl; sessions.cleanupAfter, a TTL that is not in seconds and the 1.x sessionIdleTTL fail naming the key. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR))"
	@python3 tests/verify-session-retention.py $(CHART_DIR)
	@echo "session retention verified."

.PHONY: verify-mcp-kubernetes-registration
verify-mcp-kubernetes-registration: ## Assert the bundled mcp-kubernetes registration's three shapes (giantswarm/agent-platform#403): the family-less singleton mcp-kubernetes by default; with mcp-kubernetes.mcpServer.managementCluster a member of muster's kubernetes family as agent-platform-mcps renders one (<name>-mcp-kubernetes, the management-cluster label, spec.family {kubernetes, management_cluster}, url and auth unchanged); either shape carries mcp-kubernetes.mcpServer.displayName (Kubernetes, the kubernetes family's) as ui.giantswarm.io/display-name and mcp-kubernetes.mcpServer.description as spec.description, none when empty, a description over the CRD's 500 characters failing naming the key; none with enabled false or with the component or muster off; a managementCluster that is not a DNS label fails naming the key; the meta chart forwards the block to connectivity and drops it from the mcp-kubernetes release. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 tests/verify-mcp-kubernetes-registration.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "mcp-kubernetes registration shapes verified."

.PHONY: verify-agent-chart-line
verify-agent-chart-line: ## Assert that agent-manager.agentChart.semver is the 4.x line (the Agent of kagent 2; 2.x and 3.x are refused on this kagent 2 chart) and renders only together with agent-manager at agent-platform.agentManager.agentChartV4Floor (unset: the line is refused), muster at agent-platform.muster.agentApprovalFloor (enforces toolApproval: Ask), agent-manager's tool approval on and the default agent's range on the same major; a range is read as agent-manager's migrate reads it (spanning majors or only pre-releases fails, ~4.2 and bounded forms count as 4.x); the placeholder floors are unset or above the last release without the feature, and the gated paths run on a chart copy with test floors; the 4.x line reaches agent-manager, the migrate run's connectivity release and the default agent's source; the migrate run may list namespaces and, with organizations on, read releases, sources and Agents cluster-wide (never a Secret), and only on the 3.x or 4.x line itself (not a preflight) update HelmReleases and write its report ConfigMap, held by agent-platform-organization-migrate-scope; every alternative of a || range and every version a range names count (4.0.1 || 3.6.0 spans two majors). Stdlib only. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@HELM="$(HELM)" HELM_LEGACY="$(if $(filter-out $(HELM_PINNED_VERSION)+%,$(HELM_VERSION)),$(wildcard $(HELM_PINNED)))" python3 tests/verify-agent-chart-line.py $(CHART_DIR) $(CONNECTIVITY_DIR)

.PHONY: verify-tool-approval
verify-tool-approval: ## Assert the platform side of Governing tool calls: the top-level governance and governedServers values render muster's governance configuration into the muster release (muster.governance: mode, governedServers {server, role, safe} per shipped MCPServer, keyed namespace/name outside muster's namespace, an own entry standing) from the muster floor agent-platform.muster.governanceFloor, none below it, governed below it, the earlier servers shape, unknown keys and conflicting or unknown modes failing; coverage: every shipped MCPServer source (meta releases carrying muster.mcpServer, the connectivity chart's MCPServers, agent-platform-mcps' families, and the component charts beside this checkout, COMPONENT_CHECKOUTS) is governed or covered by connector approval, no floor is safe, every safe entry names a tool of its server, the two kubernetes maps agree; the redirect allowlist (portal /sessions with backstage.publicPort, klaus-gateway's return with its port, invalid ports and URLs failing); the connector-admin role binds the Giant Swarm admin groups plus tenants.platformTeam; muster-approval-binder's subjects are agent-manager's ServiceAccount only (muster.rbac.approvalBinder.subjects), none from the connectivity chart; agent-manager's muster.toolApproval.enabled on from its floor and muster's agent approval floor, off below muster's, absent below its own, an own value standing; the connectivity MCPServers carry explicit approval settings (a Block rule renders, overrides reach spec.approval also from the meta chart, null renders none, invalid values fail naming the key). Stdlib only. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@HELM="$(HELM)" python3 tests/verify-tool-approval.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "tool approval verified."

.PHONY: verify-self
verify-self: ## Assert self-management's shapes: engine off renders nothing of it; engine on renders the self OCIRepository + suspended HelmRelease, the -6/-5/0 hooks, the identity and the admission policy (CLI day-0 only); engine on with self off (lab, hand-back) renders the -6/-5 hooks at pre-upgrade too and nothing else; the guards and knobs. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR))"
	@python3 tests/verify-self.py $(CHART_DIR)
	@echo "self-management shapes verified."

.PHONY: verify-prereleases
verify-prereleases: ## Assert gitops.prereleases: off, every range stays stable-only but a release candidate's floor, which renders the release tag filter; on, every component range and the self range admit pre-releases, the exact version of a chart released with this one and a semverFilter's range stay as written, a range with no version fails. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR))"
	@python3 tests/verify-prereleases.py $(CHART_DIR)

.PHONY: verify-range-ceilings
verify-range-ceilings: ## Assert every components.*.versionRange is capped at the line its forwarded values were proven against (giantswarm/agent-platform#1094): a ceiling, a 0.x range ending at a minor (never <1.0.0 or 0.x), and neither the first release above the ceiling nor its candidates admitted, as written and as gitops.prereleases widens it. Offline.
	@echo "====> $@ ($(CHART_DIR))"
	@python3 tests/verify-range-ceilings.py $(CHART_DIR)

.PHONY: verify-insecure
verify-insecure: ## Assert components.<name>.insecure renders OCIRepository.spec.insecure for that component only (a lab's plain-HTTP registry), and nothing by default.
	@echo "====> $@ ($(CHART_DIR))"
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set components.flux.enabled=false >$(VERIFY_TMP)/ap-insecure-off.out 2>&1 || { cat $(VERIFY_TMP)/ap-insecure-off.out; exit 1; }
	@if grep -q '^  insecure: true' $(VERIFY_TMP)/ap-insecure-off.out; then echo "FAIL: an OCIRepository renders insecure by default"; exit 1; fi
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set components.flux.enabled=false --set components.muster.insecure=true --set components.muster.repository=oci://registry.registry.svc.cluster.local:5000/charts >$(VERIFY_TMP)/ap-insecure-on.out 2>&1 || { cat $(VERIFY_TMP)/ap-insecure-on.out; exit 1; }
	@if [ "$$(grep -c '^  insecure: true' $(VERIFY_TMP)/ap-insecure-on.out)" != "1" ]; then echo "FAIL: components.muster.insecure must render exactly one insecure OCIRepository"; grep -n 'insecure' $(VERIFY_TMP)/ap-insecure-on.out; exit 1; fi
	@if ! grep -q 'url: oci://registry.registry.svc.cluster.local:5000/charts/muster' $(VERIFY_TMP)/ap-insecure-on.out; then echo "FAIL: components.muster.repository did not steer the OCIRepository url"; exit 1; fi
	@echo "components.<name>.insecure verified."

.PHONY: verify-model-serving-policies
verify-model-serving-policies: ## Assert the model-serving policies over the LLMInferenceService workload pod the llm-d controller creates (giantswarm/agent-platform#506): `kyverno apply` of the rendered ClusterPolicies over its fixture pod (tests/fixtures/model-serving-llmisvc-workload-pod.yaml) mounts the hf-cache claim at /mnt/models with the model's name as subPath on the storage-initializer and the runtime container (main) — or the claim the pod's model-manager.giantswarm.io/cache-claim annotation names, a split's worker pods' worker-cache-claim first, an empty value the base claim, the discovery document's nodeClaims true beside redirectPolicy (giantswarm/agent-platform#868) —,mounts the claim a second time on the runtime container alone at /mnt/vllm-cache from the claim-wide subPath .vllm-cache with VLLM_CACHE_ROOT naming it and TRITON_CACHE_DIR its triton/ directory in the same rule (both under the mount, neither on a pod without the cache — Triton's kernel cache for a preset that serves eager, giantswarm/agent-platform#572) — vLLM's cache a directory of the claim's own, never under /mnt/models, where the initializer's Hugging Face client owns <model>/.cache as uid 1000 mode 755 and a cache root crash-looped every cold start (giantswarm/agent-platform#541); no mount or env value of the pod names a path under /mnt/models — gives the pod the claim's fsGroup (also over one it declared), raises the initializer's limit, merges modelServing.policies.env (HF_HUB_DISABLE_XET=1: the Hugging Face client off the Xet path a toFQDNs allow-list cannot follow, giantswarm/agent-platform#520) by name onto the storage-initializer's and the runtime container's own env (added where a container has none; an empty list renders no env rule), adds no container, keeps containers and volumes, and is a no-op over its own output (the reinvoked webhook, giantswarm/agent-platform#514); a pod without a storage-initializer and a download-Job pod are untouched, a workload pod without a model name gets the env but no cache mount and no fsGroup; the mutated pod passes the fleet's restricted Pod Security Standard (tests/fixtures/restricted-pss-clusterpolicies.yaml) with the chart's PolicyException — every rule passes or is skipped by the exception, the bare pod fails exactly the four excepted rules, a pod with the former root hf-cache-init fails exactly the two that denied it (giantswarm/agent-platform#518); the Deployment gets the progress deadline; the network policies (both flavours), the kagent agents' egress and the PolicyException select the fixture by exactly its own policy and the traces' egress (<release>-model-serving-otlp-egress) and never the download Job's pod; model-manager's egress (both flavours) reaches the fixture on exactly that port and the fixture's ingress admits the release namespace there, no model-manager policy with the component off, no rule into the serving namespace without the slice and without a kserve backend, and with the slice off and a kserve backend (cluster-manager's, as with a GPU node pool's slice, or a static one) the rule into model-manager's kserve namespace (the route list model-manager reads the interfaces from, giantswarm/agent-platform#602); the policies — the cilium ingress from the callers and from the kubelet, the kubernetes-flavour ingress, the agents' egress rule — admit exactly the port the fixture's routing sidecar listens on, 8000 (the port its Service targets; giantswarm/agent-platform#525), from the connectivity defaults and from the meta chart's forwarded values, and a render on another port fails naming the policy; the model pods' and the download Job's cilium egress admits every name of the Hugging Face download path — the Hub, the LFS fronts, the Xet fronts, the download CDN us.aws.cdn.hf.co at three labels under hf.co — under Cilium's pattern rule (a * matches one label, never a dot; giantswarm/agent-platform#522), keeps out a deeper name and a look-alike domain, and stays a toFQDNs allow-list (no toCIDR, no world), as rendered from the connectivity chart's defaults AND from the values the meta chart forwards to its connectivity release (forwardAllValues; the render an installation gets — a forwarded copy of a default shadows the child's, the 4.28.17 drift); the kubernetes flavour admits 443 to every public block. The pre-pull DaemonSet (modelServing.prepull, giantswarm/agent-platform#545) renders in the serving namespace by default — one /bin/true init container per image of modelServing.prepull.images, the llm-d runtime image first, a pause main container, the pool's taint tolerated first and every taint after it, Karpenter's GPU label selected with the pool's label merged under it, no GPU, no runtimeClass, no token —, its pod passes every rule of the fleet's restricted PSS with NO exception and is touched by no mutation, no shape's policy, the PolicyException or the agents' egress selects it, its own deny-all policy (both flavours) selects it alone, enabled false renders neither object, an empty image list fails the render naming the key, and the meta chart's forwarded values render the same pod; it is a post-install,post-upgrade,post-rollback hook object replaced before creation (giantswarm/agent-platform#563: a release resource's pods gate the release's wait, and a pod whose image cannot be pulled is never Ready), its deny-all a release resource, a pre-delete hook Job deletes it by name as the hook identity, whose ClusterRole carries delete on exactly that DaemonSet and is created for that event, and enabled false renders neither the Job nor the rule; modelServing.prepull.nodeSelector set renders alone (giantswarm/agent-platform#562), empty renders Karpenter's label, the pool's label is merged under either, a non-string label value fails the render naming the key, and a selector set on the meta chart reaches the DaemonSet alone. Image verification (modelServing.imageVerification, giantswarm/agent-platform#552, #575) is off by default and renders nothing without kyverno.io/v1; enabled alone, the chart's defaults reach the rule — every image under the platform's registry namespace, the Giant Swarm CircleCI identity (issuer https://oidc.circleci.com, subject a pipeline definition) as the one keyless attestor, the Sigstore bundle format (the only format Kyverno finds an architect-orb signature in); on with an installation's own block, one verifyImages ClusterPolicy with one rule selects exactly the workload Pods in the serving namespace at CREATE and UPDATE, carrying the image references, the type and the attestor entries verbatim (a keyless identity by exact subject and a public key, one attestor set of count 1) with mutateDigest, required and failureAction as set; `kyverno apply` accepts the policy and skips the fixture pod (no image matches; a misspelt verifyImages field drops the policy, so the acceptance has teeth); enabled with an empty images list, no attestor, a non-Kyverno entry, a type outside SigstoreBundle | Cosign, a failureAction outside Enforce | Audit or an unknown key fails the render naming the key; the meta chart's forwarded values render the same policy. Its egress (modelServing.imageVerification.kyvernoEgress, giantswarm/agent-platform#599): the default cilium render carries one CiliumNetworkPolicy in Kyverno's namespace selecting the admission controller with DNS through Cilium's DNS proxy and 443 to the registry, the Azure Storage accounts its blob reads redirect to, the Sigstore TUF repository and Rekor as a toFQDNs allow-list (the controller fetches and verifies the bundles itself, and the fleet's Kyverno may reach the API server only); nothing in the kubernetes flavour, with either switch off or without kyverno.io/v1; an installation's own namespace, labels and hosts reach it verbatim; an empty host list, a host that is no toFQDNs entry, an empty namespace, a selector that is no mapping, a nulled block or an unknown key fails the render naming the key; the meta chart's forwarded values render the same policy. Needs PyYAML and the kyverno CLI. HELM and KYVERNO select the binaries.
	@echo "====> $@ ($(CONNECTIVITY_DIR), $(CHART_DIR))"
	@python3 tests/verify-model-serving-policies.py $(CONNECTIVITY_DIR) $(CHART_DIR)

.PHONY: verify-dashboards
verify-dashboards: ## Assert every PromQL expr of the connectivity chart's dashboards carries no escaped quote (giantswarm/agent-platform#732 shipped two: Mimir refuses the matcher and the panel errors instead of showing data).
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@python3 tests/verify-dashboards.py $(CONNECTIVITY_DIR)

.PHONY: verify-fast-links
verify-fast-links: ## Assert the fast-link input of the model serving layer (giantswarm/model-manager#190): modelServing.fastLinks published as the discovery ConfigMap's spec.fastLinks exactly as written (name, nodes, networks, resources, env) for model-manager's split placement; empty (the default) renders no key; both charts default it to [] and the meta chart forwards it with modelServing. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 tests/verify-fast-links.py $(CHART_DIR) $(CONNECTIVITY_DIR)

.PHONY: verify-default-agent
verify-default-agent: ## Assert the default agent (components.default-agent, giantswarm/giantswarm#38970): one agent chart release in kagent while it, kagent and muster are on, with the derived values; no skills unstamped, every skill of skills/ pinned to the commit hack/stamp-release-commit.sh stamps into a packaged copy (the tag pipeline's step); the skill-manager (follows agent-manager, skillManager.sources with the platform source first, its MCP backend entry, agent-manager's egress) and skillManager.sources feeding the portal; agent-manager's skillManager.url from its floor, else the deprecated URL list; the portal's meta agents. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 tests/verify-default-agent.py $(CHART_DIR) $(CONNECTIVITY_DIR)

.PHONY: verify-skills
verify-skills: ## Validate every skill of skills/ against what the agent runtime accepts, and that no SKILL.md lives elsewhere (scripts/validate_skills.py). Needs PyYAML.
	@echo "====> $@"
	@python3 scripts/validate_skills.py

.PHONY: verify-gpu-pool
verify-gpu-pool: ## Assert the GPU node pool input of the model serving layer (giantswarm/agent-platform#315): modelServing.gpuPool.taint tolerated by every published preset (the pool's entry first, a preset's equal entry once; Exists without a value, Equal with one), modelServing.gpuPool.nodeSelector merged under the presets' own (their keys win), both published as spec.gpuPool in the discovery ConfigMap model-manager >= 0.23.0 reads; an empty taint key renders no toleration and no taint, and the parsed serving render equals the default render with the pool's toleration taken out, object for object, but for the discovery block (both renders are the head's; a mismatch prints a unified diff); the guards (effect, key, string label values); the meta chart forwards the block. Fixture: ci/test-model-serving-gpu-pool-values.yaml. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 tests/verify-gpu-pool.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "GPU node pool input verified."

.PHONY: verify-model-images
verify-model-images: ## Assert models as OCI images (giantswarm/agent-platform#551): with modelServing.modelImages.registry set, every oci:// preset's published storageUri — a shipped preset's and a values preset's alike — carries that host and nothing else of the document changes, an hf:// preset is untouched, an empty registry leaves every reference as written; the discovery ConfigMap publishes spec.modelImages.registry; modelServing.prepull.modelPresets renders one init container per named preset after the runtime images — pull-model-<preset>, the published storageUri minus oci://, /bin/true, the runtime init containers' security context and resources — a digest reference keeps its digest; the guards (an unknown name, a preset that is not oci://, a name twice, a registry with a scheme or a path, an oci:// reference without a host) fail the render naming it; the meta chart forwards both blocks and its forwarded values render the same preset ConfigMap and pre-pull pod. Fixture: ci/test-model-serving-oci-values.yaml. Needs PyYAML. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 tests/verify-model-images.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "Models as OCI images verified."

.PHONY: verify-preset-catalog
verify-preset-catalog: ## Assert the serving preset catalog is published wherever the connectivity chart runs (giantswarm/agent-platform#847): with components.modelServing.enabled off one ServingPreset ConfigMap per shipped preset in the release namespace — the serving-preset, preset and preset-source labels and the chart-version annotation model-manager's check_fit reads — and no discovery ConfigMap, chat-template ConfigMap or other model-serving object; shippedPresets.exclude, shippedPresets.enabled and modelServing.presets honoured with serving off; with it on the same preset ConfigMaps beside the discovery ConfigMap and the chat-template ConfigMaps in the serving namespace. Needs PyYAML. HELM selects the binary.
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@VERIFY_TMP=$(VERIFY_TMP) python3 tests/verify-preset-catalog.py $(CONNECTIVITY_DIR)

.PHONY: verify-labels
verify-labels: ## Assert every label value stays valid at the versions the charts are installed under: helm-controller's +digest and a branch build's long prerelease, with the 63-character cut landing on each separator. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 tests/verify-labels.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "label values verified."

.PHONY: verify-team-annotation
verify-team-annotation: ## Assert every HelmRelease and OCIRepository of the meta render carries the annotation application.giantswarm.io/team with the chart's team (Chart.yaml io.giantswarm.application.team), substrate and substrate-crds included, which team-stamper's mapping does not list: kube-state-metrics reads it into gotk_resource_info's team label, which routes the alerts on them. Engine on (the self release too) and off. The charts that apps-to-teams-mapping gives to another team (cloudnative-pg, gpu-operator, gateway-api-crds: components.<name>.teamAnnotation false) carry none from the chart when on, so team-stamper's mapped team stands. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR))"
	@HELM="$(HELM)" python3 tests/verify-team-annotation.py $(CHART_DIR)

.PHONY: verify-components
verify-components: ## Assert the roster: the standalone chart's extras (backstage, mcp-kubernetes, cloudnative-pg, the kserve charts) off by default, sources and ranges, CRD-before-CR dependsOn, BOM pins, the forwarded tree validates against the connectivity schema; the kagent line and the managers on their ranges, the managers pinned to the line's kagent API version, kagent-crds following kagent; the connectivity range holds its own major.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 tests/verify-components.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "component roster verified."

# The tag pipeline's run of the same check (giantswarm/agent-platform#624): a
# release whose range or BOM pin names a chart nobody can pull is a release nobody
# can install, so the fallbacks (UNRELEASED, RENDER_AGAINST) do not apply there and
# the check fails naming the component and the version it waits for. Not part of
# verify-all: a branch renders against the fallbacks on purpose, so the PR can land
# before the component release; .circleci/custom.yml runs this on tags, before the
# connectivity push (the meta chart's push-chart-release gates on it through the
# generated pipeline's chart release gate).
.PHONY: local-charts
local-charts: pinned-helm ## Package the component charts of LOCAL_CHARTS_SRC (chart directories of local checkouts, e.g. a kagent or Substrate branch not yet released) and push them to the local registry VERIFY_LOCAL_CHARTS=<host:port> names, each at the floor of its range under its repository path (tests/local-charts.sh; starts a zot container with podman when nothing answers there). Every verify target run with the same VERIFY_LOCAL_CHARTS then fetches a version only that registry holds from it (tests/localcharts.py); the release checks refuse it.
	@[ -n "$(VERIFY_LOCAL_CHARTS)" ] || { echo "FAIL: set VERIFY_LOCAL_CHARTS=<host:port>"; exit 1; }
	@CHART_DIR=$(CHART_DIR) bash tests/local-charts.sh $(LOCAL_CHARTS_SRC)

.PHONY: verify-release-floors
verify-release-floors: ## Assert, on a release tag, that every component range and every BOM pin resolves to a chart that is pullable from its registry — no UNRELEASED/RENDER_AGAINST fallback; a floor or pin nobody can pull fails naming the component and the version the release waits for (rerun the tag's workflow from failed once it is out). Network: gsoci.azurecr.io (ghcr.io for the CloudNativePG chart).
	@echo "====> $@ ($(CHART_DIR))"
	@if [ -n "$(VERIFY_LOCAL_CHARTS)" ]; then echo "FAIL: $@ checks what the registries publish; unset VERIFY_LOCAL_CHARTS"; exit 1; fi
	@python3 tests/verify-components-charts.py $(CHART_DIR) --strict
	@echo "every component floor and BOM pin is published; the release is installable."

# The stable release gate: a stable tag (vX.Y.Z) of the meta chart is refused
# when a default component range or BOM pin admits release candidates (an rc
# floor or a `-0` bound bypasses gitops.prereleases: false), unless
# gitops.prereleases is true. A release candidate tag may carry them. Tags only,
# like verify-release-floors: .circleci/custom.yml runs it in that job, before
# either chart is pushed. RELEASE_TAG defaults to CircleCI's tag; empty (that
# job's branch builds) passes.
RELEASE_TAG ?= $(CIRCLE_TAG)
.PHONY: verify-release-stable
verify-release-stable: ## Assert, on a release tag (RELEASE_TAG, default CIRCLE_TAG), that a stable vX.Y.Z admits no release candidate: no components.*.versionRange with an rc floor or a `-0` bound and no rc pin in the customer BOM, unless gitops.prereleases is true; a release candidate tag passes. Offline.
	@echo "====> $@ ($(CHART_DIR), $(RELEASE_TAG))"
	@python3 tests/verify-stable-release.py $(CHART_DIR) --tag "$(RELEASE_TAG)"

.PHONY: verify-stable-release-gate
verify-stable-release-gate: ## Assert the stable release gate (tests/verify-stable-release.py) both ways on scratch charts: a stable tag refused on an rc floor, a `-0` bound, an rc pin, a `*-0` or `x-0` wildcard, an OR alternative or an rc BOM pin in any YAML form, each named, and on a BOM pin it cannot read; passed on stable ranges, with gitops.prereleases true, on a release candidate tag and without a tag. Offline.
	@echo "====> $@"
	@python3 tests/verify-stable-release-gate.py

.PHONY: verify-components-charts
verify-components-charts: ## Render every component chart with the values the meta chart forwards to it — the roster is values.yaml's, the BOM must pin all of it (both ways) — at the range's resolution and at the BOM pin, in every shape (vanilla and fleet --api-versions, the CNPG Cluster and the bundled Postgres), resolved the way Flux does (the tag and the layer the OCIRepository selects); a chart released with the meta chart (releasedWithChart) from the working tree. The kagent and agent-manager charts also render the coding-agents block (ci/test-coding-agents-values.yaml): one Harness per kagent.harnesses entry, a claude or codex one carrying its snapshot location and env at the chart's claude-harness or codex-harness digest, a byo one (omp) its own image, command and display-name annotation, every Harness valid against the pinned Harness CRD; agent-manager takes each Harness's egress origins. A forwarded key a closed schema does not declare fails the release on every installation, which a meta-only render cannot see. A range rendered against a fallback (UNRELEASED) must be named in Chart.yaml's agent-platform.giantswarm.io/unreleased, and nothing else (`make sync-unreleased`): a dev build of the branch says what it waits for and refuses its install. Network: gsoci.azurecr.io (ghcr.io for the CloudNativePG chart).
	@echo "====> $@ ($(CHART_DIR))"
	@python3 tests/verify-components-charts.py $(CHART_DIR)
	@echo "component charts accept the forwarded values."

.PHONY: verify-registry-retry
verify-registry-retry: ## Assert that tests/verify-components-charts.py's registry calls survive a throttled registry: a 429 or 503 is retried after its Retry-After (seconds or an HTTP date, capped), else with exponential backoff, the token request included; a transient network error (a timeout, the TLS handshake's included, or a reset connection) is retried with the backoff; one that stays throttled or unreachable fails with its last error after the bounded attempts; any other error raises at once. Offline: a local HTTP server plays the registry.
	@echo "====> $@"
	@python3 tests/verify-registry-retry.py
	@echo "registry calls retry throttled answers with bounded backoff."

.PHONY: sync-unreleased
sync-unreleased: ## Write Chart.yaml's agent-platform.giantswarm.io/unreleased from the registries: every component whose range admits no published chart (UNRELEASED), with the version it waits for; drop it when nothing waits. The rest of verify-components-charts runs with it. Network: gsoci.azurecr.io.
	@python3 tests/verify-components-charts.py $(CHART_DIR) --write

.PHONY: verify-unreleased
verify-unreleased: ## Assert that a dev build whose Chart.yaml names a component release it waits for (agent-platform.giantswarm.io/unreleased) is refused at once by the pre-install,pre-upgrade hook <release>-waits-for-<component>-<version> (weight -11, no retry; its script, run here, names the component, the version and the range), and that nothing is refused without the annotation, on a release or release candidate, with the engine off, the component off, another range or a dev channel. Offline. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR))"
	@HELM="$(HELM)" python3 tests/verify-unreleased.py $(CHART_DIR)
	@echo "a dev build waiting for a component release refuses its install."

.PHONY: verify-examples
verify-examples: ## Render every cluster-shape example of docs/install.md (examples/kind-lab-dex.yaml, own-gateway.yaml, chart-owned-edge.yaml, managed-cloud.yaml) unchanged, as the values of a first install: the meta chart, then every component chart the render turns on with the values its HelmRelease carries, at the chart its range resolves to today (the connectivity chart from the working tree). A file under examples/ that no check covers fails. Network: gsoci.azurecr.io.
	@echo "====> $@ ($(CHART_DIR))"
	@python3 tests/verify-examples.py $(CHART_DIR)
	@echo "every install example renders through its component charts."

# The two platform services the connectivity chart wires — model-manager and
# agent-manager (route + JWT policy + network policies + render-time guards). A
# valid configuration of both on the agentgateway topology, with the identity
# contract set so the OAuth guards are satisfied.
MANAGERS_ON := $(VM) --namespace agent-platform --set components.kagent.enabled=true --set components.model-manager.enabled=true --set components.agent-manager.enabled=true --set model-manager.backend=ollama --set model-manager.ollama.endpoint=http://10.0.0.1:11434 --set global.domain=ci.example.com --set global.identity.issuerUrl=https://dex.ci.example.com --set global.identity.clientId=platform --set global.identity.existingSecret=platform-oauth --set gateway.jwksEgress.enabled=true
# modelManager.networkPolicy.registeredBackends (giantswarm/agent-platform#478): a block and a name; the block alone for the kubernetes flavor.
REGISTERED_BACKENDS := --set 'modelManager.networkPolicy.registeredBackends[0].cidr=192.0.2.0/24' --set 'modelManager.networkPolicy.registeredBackends[0].port=11434' --set 'modelManager.networkPolicy.registeredBackends[1].fqdn=ollama.models.svc.cluster.local' --set 'modelManager.networkPolicy.registeredBackends[1].port=1234'
REGISTERED_BACKENDS_CIDR := --set 'modelManager.networkPolicy.registeredBackends[0].cidr=192.0.2.0/24' --set 'modelManager.networkPolicy.registeredBackends[0].port=11434'
MANAGERS_ROUTES := --set agentManager.route.enabled=true --set agentManager.route.jwtAuthentication.enabled=true
# A minimal on-state that trips no other guard, for probing one guard at a time.
MANAGERS_MIN := $(VM) --set components.kagent.enabled=true --set global.identity.issuerUrl=https://dex.ci.example.com --set global.identity.clientId=platform --set global.identity.existingSecret=platform-oauth --set global.domain=ci.example.com

# $(call managers_must_fail,<description>,<helm flags>,<message fragment>)
define managers_must_fail
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(2) >$(VERIFY_TMP)/vmg-fail.out 2>&1; then \
		echo "FAIL: $(1): the render succeeded"; exit 1; \
	elif ! grep -q "$(3)" $(VERIFY_TMP)/vmg-fail.out; then \
		echo "FAIL: $(1): failed for the wrong reason"; cat $(VERIFY_TMP)/vmg-fail.out; exit 1; \
	else echo "ok: $(1)"; fi
endef
# $(call managers_must_pass,<description>,<helm flags>)
define managers_must_pass
	@$(HELM) template t $(CONNECTIVITY_DIR) $(2) >$(VERIFY_TMP)/vmg-pass.out 2>&1 || { echo "FAIL: $(1): a valid configuration was rejected"; cat $(VERIFY_TMP)/vmg-pass.out; exit 1; }
	@echo "ok: $(1)"
endef

# The kagent controller's VerticalPodAutoscaler names the Deployment and the
# container the kagent chart renders: tests/verify-kagent-controller-vpa.py ties
# them to the chart the range resolves to, through the values the meta chart
# forwards (network: gsoci.azurecr.io, like verify-components-charts).
KAGENT_NETPOL := $(VM) --set components.kagent.enabled=true $(SUBSTRATE_ON) --set muster.enabled=true --set networkPolicy.flavor=cilium --set kagent.namespaceOverride=kagent
# An actor whose ModelConfig points at a host model server dials it through the
# egress gateway, on a port the gateway's allow-list does not otherwise open:
# the same on-state plus a model-manager in front of one.
KAGENT_MM := $(KAGENT_NETPOL) --set components.model-manager.enabled=true --set model-manager.backend=ollama --set model-manager.ollama.endpoint=http://10.0.0.1:11434 --set global.domain=ci.example.com --set global.identity.issuerUrl=https://dex.ci.example.com --set global.identity.clientId=platform --set global.identity.existingSecret=platform-oauth
# The two files of the v1alpha2 agent templates giantswarm/agent-platform#299
# deletes; until then they are the only place `app: kagent` may still appear.
KAGENT_V1ALPHA2_TEMPLATES := $(CONNECTIVITY_DIR)/templates/kagent/declarative-agent-pod-security.yaml $(CONNECTIVITY_DIR)/templates/kagent/declarative-agent-srt-settings.yaml
MCP_BACKENDS := $(VM) --namespace agent-platform -f tests/fixtures/mcp-backends-values.yaml
.PHONY: verify-mcp-backend-netpol
verify-mcp-backend-netpol: ## Assert the in-cluster MCP backends' ingress (networkPolicy.mcpBackends): one policy per entry in the backend's namespace admitting muster from the release namespace, the scrapers (metrics: true) and additionalPeers on the entry's ports, the namespace's own pods, and the kubelet's probes, in both flavours; for an entry with ingressPolicy: false the kubelet's probes and its additionalPeers on its ports alone, not muster, the namespace's pods or the scrapers (cilium), or nothing (kubernetes); none without entries or with networkPolicy.enabled off. kubernetesAPI: the kube-apiserver entity for the entry's pods in the cilium flavour, nothing in the kubernetes one, and the render fails without the entry's podSelector. And muster's egress: in the kubernetes flavour the union of the policies selecting muster reaches agent-manager, each entry on its ports and DNS (giantswarm/agent-platform#840); in the cilium flavour each ingressPolicy: false entry on its ports, the other entries on musterInClusterMcpPorts alone.
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@for flavor in cilium kubernetes; do \
		$(HELM) template t $(CONNECTIVITY_DIR) $(MCP_BACKENDS) --set networkPolicy.flavor=$$flavor >$(VERIFY_TMP)/vmbn-$$flavor.out 2>&1 || { cat $(VERIFY_TMP)/vmbn-$$flavor.out; exit 1; }; \
		python3 tests/verify-mcp-backend-netpol.py --$$flavor $(VERIFY_TMP)/vmbn-$$flavor.out || exit 1; \
	done
	@! $(HELM) template t $(CONNECTIVITY_DIR) $(MCP_BACKENDS) --set networkPolicy.flavor=cilium --set networkPolicy.mcpBackends.bare.namespace=mcp-bare --set networkPolicy.mcpBackends.bare.ports[0]=8080 --set networkPolicy.mcpBackends.bare.kubernetesAPI=true >$(VERIFY_TMP)/vmbn-guard.out 2>&1 || { echo "FAIL: kubernetesAPI without the entry's podSelector rendered"; exit 1; }
	@grep -q "kubernetesAPI needs the entry's podSelector" $(VERIFY_TMP)/vmbn-guard.out || { cat $(VERIFY_TMP)/vmbn-guard.out; echo "FAIL: kubernetesAPI without the entry's podSelector failed for another reason"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MCP_BACKENDS) --set networkPolicy.enabled=false >$(VERIFY_TMP)/vmbn-off.out 2>&1 || { cat $(VERIFY_TMP)/vmbn-off.out; exit 1; }
	@python3 tests/verify-mcp-backend-netpol.py --off $(VERIFY_TMP)/vmbn-off.out
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --namespace agent-platform --set networkPolicy.flavor=cilium >$(VERIFY_TMP)/vmbn-none.out 2>&1 || { cat $(VERIFY_TMP)/vmbn-none.out; exit 1; }
	@python3 tests/verify-mcp-backend-netpol.py --off $(VERIFY_TMP)/vmbn-none.out
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) -f tests/fixtures/mcp-backends-values.yaml --set networkPolicy.flavor=kubernetes >$(VERIFY_TMP)/vmbn-muster.out 2>&1 || { cat $(VERIFY_TMP)/vmbn-muster.out; exit 1; }
	@python3 tests/verify-mcp-backend-netpol.py --muster-egress $(VERIFY_TMP)/vmbn-muster.out

.PHONY: verify-envoy-peers
verify-envoy-peers: ## Assert every network policy that admits or reaches the Envoy edge names the owning Gateway of its pods (giantswarm/agent-platform#1292): over the portal (its own route, and in the kubernetes flavour the app-config's hostnames), the actors' egress gateway, kagent's oauth2-proxy and the workspace manager's key-set route, in both flavours, every selector of app.kubernetes.io/name: envoy carries gateway.envoyproxy.io/owning-gateway-name and -namespace and looks for the pods where Envoy Gateway runs the proxy (giantswarm/agent-platform#1393): networkPolicy.envoyGateway.proxyNamespace, envoy-gateway-system by default for a Gateway in any namespace (the ControllerNamespace deploy mode), the Gateway's own namespace when the value is empty (the GatewayNamespace mode), and each policy selects exactly the Gateways its route's values name (global.gatewayApi.parentRefs, ingress.parentRefs, backstage.parentRefs, kagent.uiRoute.parentRef, kagent.controllerRoute.parentRef, workspaceManager.route.parentRefs), a Gateway of another name included. A policy that falls back to every Envoy pod of a namespace fails. Needs PyYAML. HELM selects the binary.
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@HELM="$(HELM)" python3 tests/verify-envoy-peers.py $(CONNECTIVITY_DIR)
	@echo "Envoy peers verified."

.PHONY: verify-substrate-idp-netpol
verify-substrate-idp-netpol: ## Assert the path to Substrate's actor-JWT issuer (giantswarm/muster#1572), in both flavours: with Substrate and muster on ate-idp-server (8443, behind the Service idp) admits muster from the release namespace and the kubelet's probes only, and muster's egress reaches it by muster-to-substrate-idp whatever networkPolicy.musterInClusterMcpPorts opens; with muster off no muster is admitted and no egress policy renders; with Substrate off neither renders. HELM selects the binary.
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@python3 tests/verify-substrate-idp-netpol.py $(CONNECTIVITY_DIR) $(KAGENT_NETPOL)
	@echo "substrate idp network path verified."

.PHONY: verify-vm-manager-guest-egress
verify-vm-manager-guest-egress: ## Assert the vm-manager guests' egress (giantswarm/vm-manager#155), both flavours: the guests' traffic is NAT out of the vm-manager pod, so its egress policy admits every public address on every port in one 0.0.0.0/0 block whose except always holds 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 100.64.0.0/10, 169.254.0.0/16 and 168.63.129.16/32, plus vmManager.networkPolicy.guestEgress.excludedCIDRs; privateCIDRs render as blocks of their own, and one outside the private ranges, overlapping link-local or the WireServer fails the render, as does the removed cidrs/except pair; no chart forwards networkPolicy.enabled to the vm-manager chart, whose policy is always on. HELM selects the binary.
	@HELM="$(HELM)" python3 tests/verify-vm-manager-guest-egress.py $(CONNECTIVITY_DIR) $(CHART_DIR)

.PHONY: verify-vm-manager-auth
verify-vm-manager-auth: ## Assert the connectivity chart's wiring of vm-manager 0.30, an OAuth resource server always (giantswarm/vm-manager#155): its egress policy opens the identity provider in both flavours whatever the block says, a block carrying vm-manager.oauth.enabled (true or false) fails the render naming the key, and its ingress policy admits the metrics agent (networkPolicy.mcpBackendScrapers, alloy-metrics by default, or an installation's own) on the Service port while its ServiceMonitor renders, never otherwise, and no rule at all for an empty list. HELM selects the binary.
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@HELM="$(HELM)" python3 tests/verify-vm-manager-auth.py $(CONNECTIVITY_DIR)
	@echo "vm-manager authentication wiring verified."

.PHONY: verify-agent-chart-registry
verify-agent-chart-registry: ## Assert that the agent chart can come from a private registry (agent-manager.agentChart.ociUrl, .registryConfig): in both network policy flavors agent-manager's egress and the migrate run's open the registry's own port, to the registry alone by name (cilium) or by address, every CronJob of the run mounts the Secrets registryConfig names and passes their paths, no Secret renders, the defaults render as before, and the meta chart passes registryConfig on only when it is set.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@HELM="$(HELM)" python3 tests/verify-agent-chart-registry.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "agent chart registry verified."

.PHONY: verify-skills-git-hosts
verify-skills-git-hosts: ## Assert the clone Secret per GitLab instance (agent-manager.skills.gitHosts): the meta chart passes the list to agent-manager and the connectivity chart, each host with the CA Secret of its skill-manager.gitHosts entry unless it names its own; a host the skill-manager does not read, a list without the skill-manager and a CA Secret of another namespace fail the render; without the list agent-manager gets no such key; in both network policy flavors its egress opens each host on its own port, by name (cilium) or address; no Secret renders.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@HELM="$(HELM)" python3 tests/verify-skills-git-hosts.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "clone Secrets per GitLab instance verified."

.PHONY: verify-idp-egress
verify-idp-egress: ## Assert the identity provider egress of the services that validate tokens themselves (giantswarm/agent-platform#1169), cilium flavour: the workspace-, cluster-, agent-, vm- and model-manager egress policies and the portal's open, for an issuer on accounts.google.com, exactly accounts.google.com, www.googleapis.com (JWKS), openidconnect.googleapis.com (userinfo) and oauth2.googleapis.com (token) on 443, whatever provider their block names; for a Dex issuer its host alone. An MCP backend entry with identityProvider (the skill-manager's) gets the same rules for its pods, fails the render without a podSelector, and renders nothing in the kubernetes flavour. The in-cluster leg (giantswarm/agent-platform#1383): no caller opens the cluster entity on 443 or 10443; each opens networkPolicy.identityProvider.inClusterPeers — unset, the proxy pods of the Gateway muster's route attaches to (ingress.parentRefs) on 443 and 10443 and an in-cluster issuer Service's namespace on its URL's port; a list replaces them, [] renders none. A token-validating workload (the policies above, the skill-manager's and the toolchain-manager's pods) that an egress policy selects has the identity provider rule in one of them. HELM selects the binary.
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@HELM="$(HELM)" python3 tests/verify-idp-egress.py $(CONNECTIVITY_DIR)
	@echo "identity provider egress verified."

.PHONY: verify-kagent-netpol
verify-muster-resource: ## Assert the resource muster's OAuth server advertises (RFC 9728) and binds tokens to: oauth.server.baseUrl + /mcp when the installation names none, an own resourceIdentifier verbatim, none without a baseUrl.
	@echo "====> $@ ($(CHART_DIR))"
	@$(HELM) template t $(CHART_DIR) --set muster.muster.oauth.server.baseUrl=https://muster.example.org/ >$(VERIFY_TMP)/vmr-derived.out 2>&1 || { cat $(VERIFY_TMP)/vmr-derived.out; exit 1; }
	@python3 tests/verify-muster-resource.py $(VERIFY_TMP)/vmr-derived.out https://muster.example.org/mcp
	@$(HELM) template t $(CHART_DIR) --set muster.muster.oauth.server.baseUrl=https://muster.example.org --set muster.muster.oauth.server.resourceIdentifier=https://own.example.org/mcp >$(VERIFY_TMP)/vmr-own.out 2>&1 || { cat $(VERIFY_TMP)/vmr-own.out; exit 1; }
	@python3 tests/verify-muster-resource.py $(VERIFY_TMP)/vmr-own.out https://own.example.org/mcp
	@$(HELM) template t $(CHART_DIR) >$(VERIFY_TMP)/vmr-none.out 2>&1 || { cat $(VERIFY_TMP)/vmr-none.out; exit 1; }
	@python3 tests/verify-muster-resource.py $(VERIFY_TMP)/vmr-none.out ""

verify-valkey: ## Assert valkey's memory bound (giantswarm/agent-platform#446): the valkey release carries a valkeyConfig fragment with maxmemory at or under two thirds of resources.limits.memory and maxmemory-policy noeviction and dataStorage.keepPvc true, appendonly yes with appendfsync everysec and the append-only-conversion init container on the server's own image; an installation's own fragment reaches the release verbatim, without the conversion. Its readers (giantswarm/agent-platform#851): ciliumNetworkPolicy.ingress.clients names exactly muster and klaus-gateway, by the pod labels the connectivity chart's muster-to-* and klausgateway-store-egress policies select.
	@echo "====> $@ ($(CHART_DIR))"
	@echo "--> default render: the fragment, the bound, the policy, the clients"
	@$(HELM) template t $(CHART_DIR) $(VM) >$(VERIFY_TMP)/vv-meta.out 2>&1 || { cat $(VERIFY_TMP)/vv-meta.out; exit 1; }
	@python3 tests/verify-valkey.py $(VERIFY_TMP)/vv-meta.out
	@echo "--> the client labels are the ones the connectivity chart selects muster and klaus-gateway by"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) -f $(CHART_DIR)/ci/test-klausgateway-valkey-values.yaml >$(VERIFY_TMP)/vv-conn.out 2>&1 || { cat $(VERIFY_TMP)/vv-conn.out; exit 1; }
	@python3 tests/verify-valkey.py --selectors $(VERIFY_TMP)/vv-conn.out
	@echo "--> an installation's own valkeyConfig replaces the fragment whole"
	@$(HELM) template t $(CHART_DIR) $(VM) -f $(CHART_DIR)/ci/test-valkey-override-values.yaml >$(VERIFY_TMP)/vv-meta-override.out 2>&1 || { cat $(VERIFY_TMP)/vv-meta-override.out; exit 1; }
	@python3 tests/verify-valkey.py --override $(VERIFY_TMP)/vv-meta-override.out
	@echo "--> the default user's password: usersExistingSecret and aclUsers.default.passwordKey follow the platform Secret and valkey-password when unset; own values win"
	@$(HELM) template t $(CHART_DIR) --set global.identity.existingSecret=platform-idp >$(VERIFY_TMP)/vv-auth.out 2>&1 || { cat $(VERIFY_TMP)/vv-auth.out; exit 1; }
	@awk "/^  name: valkey$$/,/^---/" $(VERIFY_TMP)/vv-auth.out | grep -q 'usersExistingSecret: platform-idp' || { echo "FAIL: valkey's usersExistingSecret does not follow global.identity.existingSecret"; exit 1; }
	@awk "/^  name: valkey$$/,/^---/" $(VERIFY_TMP)/vv-auth.out | grep -q 'passwordKey: valkey-password' || { echo "FAIL: valkey's aclUsers.default.passwordKey is not derived as valkey-password"; exit 1; }
	@$(HELM) template t $(CHART_DIR) --set global.identity.existingSecret=platform-idp --set valkey.valkey.auth.usersExistingSecret=own --set valkey.valkey.auth.aclUsers.default.passwordKey=pw >$(VERIFY_TMP)/vv-auth-own.out 2>&1 || { cat $(VERIFY_TMP)/vv-auth-own.out; exit 1; }
	@awk "/^  name: valkey$$/,/^---/" $(VERIFY_TMP)/vv-auth-own.out | grep -q 'usersExistingSecret: own' || { echo "FAIL: an own usersExistingSecret does not win"; exit 1; }
	@awk "/^  name: valkey$$/,/^---/" $(VERIFY_TMP)/vv-auth-own.out | grep -q 'passwordKey: pw' || { echo "FAIL: an own passwordKey does not win"; exit 1; }
	@echo "ok: the default user's password follows the platform Secret"
	@echo "--> muster's release waits for the valkey release (giantswarm/agent-platform#1208); without the component, for nothing"
	@awk '/^  name: muster$$/{f=1} f&&/^  dependsOn:/{d=1} d&&/- name: valkey$$/{v=1} /^---/{if(f&&d&&v){ok=1}; f=0;d=0;v=0} END{if(ok)exit 0; else exit 1}' $(VERIFY_TMP)/vv-meta.out || { echo "FAIL: the muster HelmRelease does not dependsOn valkey"; exit 1; }
	@$(HELM) template t $(CHART_DIR) $(VM) --set components.valkey.enabled=false >$(VERIFY_TMP)/vv-off.out 2>&1 || { cat $(VERIFY_TMP)/vv-off.out; exit 1; }
	@! awk '/^  name: muster$$/{f=1} f&&/- name: valkey$$/{print} /^---/{f=0}' $(VERIFY_TMP)/vv-off.out | grep -q . || { echo "FAIL: muster dependsOn valkey while components.valkey is off"; exit 1; }
	@echo "ok: muster is upgraded only once the valkey release is Ready, and waits for nothing without it"
	@echo "$@: all passed"

verify-klausgateway-valkey: ## Assert the gateway's Valkey routing-store defaults (giantswarm/klaus-gateway#252): with klausGateway.routing.store: valkey the klaus-gateway release's routing.valkey url, existingSecret and passwordKey are filled from the valkey release (Service name, auth Secret, default user's key); an operator's own value wins; any other store forwards nothing about Valkey. With Slack on Valkey and the Secret link store the release gets replicaCount: 2 (giantswarm/klaus-gateway#651); an own replicaCount wins, and the memory store, the bolt link store or a mounted link-store claim forward none.
	@echo "====> $@ ($(CHART_DIR))"
	@echo "--> routing.store memory (the default): no routing.valkey forwarded"
	@$(HELM) template t $(CHART_DIR) $(VM) --set components.klaus-gateway.enabled=true >$(VERIFY_TMP)/vkv-memory.out 2>&1 || { cat $(VERIFY_TMP)/vkv-memory.out; exit 1; }
	@python3 tests/verify-klausgateway-valkey.py --memory $(VERIFY_TMP)/vkv-memory.out
	@echo "--> routing.store valkey: url, existingSecret, passwordKey from the valkey release"
	@$(HELM) template t $(CHART_DIR) $(VM) -f $(CHART_DIR)/ci/test-klausgateway-valkey-values.yaml >$(VERIFY_TMP)/vkv-defaults.out 2>&1 || { cat $(VERIFY_TMP)/vkv-defaults.out; exit 1; }
	@python3 tests/verify-klausgateway-valkey.py --defaults $(VERIFY_TMP)/vkv-defaults.out
	@echo "--> an operator's own url and Secret win; the key is still filled"
	@$(HELM) template t $(CHART_DIR) $(VM) -f $(CHART_DIR)/ci/test-klausgateway-valkey-values.yaml --set klausGateway.routing.valkey.url=cache.example.internal:6380 --set klausGateway.routing.valkey.existingSecret=my-valkey >$(VERIFY_TMP)/vkv-own.out 2>&1 || { cat $(VERIFY_TMP)/vkv-own.out; exit 1; }
	@python3 tests/verify-klausgateway-valkey.py --own $(VERIFY_TMP)/vkv-own.out
	@echo "--> Slack on Valkey with the Secret link store: two replicas"
	@$(HELM) template t $(CHART_DIR) $(VM) -f $(CHART_DIR)/ci/test-klausgateway-replicas-values.yaml >$(VERIFY_TMP)/vkv-replicas.out 2>&1 || { cat $(VERIFY_TMP)/vkv-replicas.out; exit 1; }
	@python3 tests/verify-klausgateway-valkey.py --replicas-2 $(VERIFY_TMP)/vkv-replicas.out
	@echo "--> an own replicaCount wins"
	@$(HELM) template t $(CHART_DIR) $(VM) -f $(CHART_DIR)/ci/test-klausgateway-replicas-values.yaml --set klausGateway.replicaCount=3 >$(VERIFY_TMP)/vkv-replicas-own.out 2>&1 || { cat $(VERIFY_TMP)/vkv-replicas-own.out; exit 1; }
	@python3 tests/verify-klausgateway-valkey.py --replicas-3 $(VERIFY_TMP)/vkv-replicas-own.out
	@echo "--> an own single replica keeps scheduled downscaling"
	@$(HELM) template t $(CHART_DIR) $(VM) -f $(CHART_DIR)/ci/test-klausgateway-replicas-values.yaml --set klausGateway.replicaCount=1 >$(VERIFY_TMP)/vkv-replicas-one.out 2>&1 || { cat $(VERIFY_TMP)/vkv-replicas-one.out; exit 1; }
	@python3 tests/verify-klausgateway-valkey.py --replicas-1 $(VERIFY_TMP)/vkv-replicas-one.out
	@echo "--> the memory store, the bolt link store and a mounted link-store claim: no replicaCount forwarded"
	@$(HELM) template t $(CHART_DIR) $(VM) -f $(CHART_DIR)/ci/test-klausgateway-replicas-values.yaml --set klausGateway.routing.store=memory >$(VERIFY_TMP)/vkv-replicas-memory.out 2>&1 || { cat $(VERIFY_TMP)/vkv-replicas-memory.out; exit 1; }
	@python3 tests/verify-klausgateway-valkey.py --replicas-none $(VERIFY_TMP)/vkv-replicas-memory.out
	@$(HELM) template t $(CHART_DIR) $(VM) -f $(CHART_DIR)/ci/test-klausgateway-replicas-values.yaml --set klausGateway.obo.store=bolt >$(VERIFY_TMP)/vkv-replicas-bolt.out 2>&1 || { cat $(VERIFY_TMP)/vkv-replicas-bolt.out; exit 1; }
	@python3 tests/verify-klausgateway-valkey.py --replicas-none $(VERIFY_TMP)/vkv-replicas-bolt.out
	@$(HELM) template t $(CHART_DIR) $(VM) -f $(CHART_DIR)/ci/test-klausgateway-replicas-values.yaml --set klausGateway.obo.persistence.enabled=true >$(VERIFY_TMP)/vkv-replicas-claim.out 2>&1 || { cat $(VERIFY_TMP)/vkv-replicas-claim.out; exit 1; }
	@python3 tests/verify-klausgateway-valkey.py --replicas-none $(VERIFY_TMP)/vkv-replicas-claim.out
	@echo "$@: all passed"

KG_A2A_CONN := $(VM) --namespace agent-platform -f $(CONNECTIVITY_DIR)/ci/test-klausgateway-a2a-values.yaml
KG_A2A_META := $(VM) -f $(CHART_DIR)/ci/test-klausgateway-a2a-values.yaml
KG_A2A_IN_CLUSTER := --set klausGateway.agentgatewayRoute.a2aServer.exchange.endpoint.host=dex.giantswarm.svc.cluster.local --set klausGateway.agentgatewayRoute.a2aServer.exchange.endpoint.port=5556 --set klausGateway.agentgatewayRoute.a2aServer.exchange.endpoint.path=/token --set klausGateway.agentgatewayRoute.a2aServer.exchange.endpoint.tls.caSecretName=dex-ca
verify-klausgateway-a2a: ## Assert klaus-gateway's A2A server entry (klausGateway.agentgatewayRoute.a2aServer, giantswarm/giantswarm#39388): an A2A backend to klaus-gateway:8080; the Agent Card route on the A2A hostname without any policy; the /a2a route's AgentgatewayPolicy, Strict JWT keeping the token, one provider per issuer with its audience and JWKS backend, one Require rule matching each iss to its allowedClients by azp, else client_id, else the only aud, and the RFC 8693 exchange at Dex through the TLS backend klausgateway-a2a-dex-token (the issuer's host on 443 with the system trust by default; an in-cluster endpoint with its CA Secret and the data plane's egress to it) (IdToken in and out, the audiences as Dex cross-client scopes, connector_id chosen by iss, ClientSecretBasic from the Secret, cache off); the data plane's egress to klaus-gateway in both network policy flavours; nothing while off; the guards (no issuers, an issuer without allowedClients, the exchange client among them, an issuer audience that is the exchange client or an exchange audience, no secretName, a token endpoint without TLS) fail naming the key. The meta chart derives the klaus-gateway release's a2aServer (card issuers, publicUrl, the platform token's issuer, JWKS, audience and client) from the same block, forwards nothing while it is off, fails below klaus-gateway 4.20.0-rc.6 compared with its prerelease (4.11.0, 4.20.0-rc.2 and 4.20.0-rc.5 fail), derives nothing for a branch build (X.Y.Z-r<hash>t<time>h<sha>) and on an own a2aServer.publicUrl that differs.
	@echo "====> $@"
	@HELM="$(HELM)" python3 tests/verify-klausgateway-a2a-egress.py $(CONNECTIVITY_DIR)
	@echo "--> connectivity: the entry's objects"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_A2A_CONN) >$(VERIFY_TMP)/kga-conn.out 2>&1 || { cat $(VERIFY_TMP)/kga-conn.out; exit 1; }
	@python3 tests/verify-klausgateway-a2a.py --connectivity $(VERIFY_TMP)/kga-conn.out
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_A2A_CONN) --set networkPolicy.flavor=cilium >$(VERIFY_TMP)/kga-conn-cilium.out 2>&1 || { cat $(VERIFY_TMP)/kga-conn-cilium.out; exit 1; }
	@python3 tests/verify-klausgateway-a2a.py --connectivity $(VERIFY_TMP)/kga-conn-cilium.out
	@echo "--> connectivity: an in-cluster Dex token endpoint with a private CA"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_A2A_CONN) $(KG_A2A_IN_CLUSTER) >$(VERIFY_TMP)/kga-incl.out 2>&1 || { cat $(VERIFY_TMP)/kga-incl.out; exit 1; }
	@python3 tests/verify-klausgateway-a2a.py --connectivity-in-cluster $(VERIFY_TMP)/kga-incl.out
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_A2A_CONN) $(KG_A2A_IN_CLUSTER) --set networkPolicy.flavor=cilium >$(VERIFY_TMP)/kga-incl-cilium.out 2>&1 || { cat $(VERIFY_TMP)/kga-incl-cilium.out; exit 1; }
	@python3 tests/verify-klausgateway-a2a.py --connectivity-in-cluster $(VERIFY_TMP)/kga-incl-cilium.out
	@echo "--> connectivity: inherited and explicit CA Secret keys"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_A2A_CONN) --set global.identity.ca.secretName=dex-ca --set global.identity.ca.key=issuer.pem --set 'klausGateway.agentgatewayRoute.a2aServer.issuers[0].jwks.tls.enabled=true' >$(VERIFY_TMP)/kga-ca.out 2>&1 || { cat $(VERIFY_TMP)/kga-ca.out; exit 1; }
	@python3 tests/verify-klausgateway-a2a.py --connectivity-ca $(VERIFY_TMP)/kga-ca.out dex-ca issuer.pem
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_A2A_CONN) --set global.identity.ca.secretName=dex-ca --set global.identity.ca.key=issuer.pem --set 'klausGateway.agentgatewayRoute.a2aServer.issuers[0].jwks.tls.enabled=true' --set 'klausGateway.agentgatewayRoute.a2aServer.issuers[0].jwks.tls.caSecretName=own-ca' --set klausGateway.agentgatewayRoute.a2aServer.exchange.endpoint.tls.caSecretName=own-ca >$(VERIFY_TMP)/kga-ca-own.out 2>&1 || { cat $(VERIFY_TMP)/kga-ca-own.out; exit 1; }
	@python3 tests/verify-klausgateway-a2a.py --connectivity-ca $(VERIFY_TMP)/kga-ca-own.out own-ca ca.crt
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_A2A_CONN) --set global.identity.ca.secretName=dex-ca --set global.identity.ca.key=issuer.pem --set 'klausGateway.agentgatewayRoute.a2aServer.issuers[0].jwks.tls.enabled=true' --set 'klausGateway.agentgatewayRoute.a2aServer.issuers[0].jwks.tls.caSecretName=own-ca' --set 'klausGateway.agentgatewayRoute.a2aServer.issuers[0].jwks.tls.caSecretKey=own.pem' --set klausGateway.agentgatewayRoute.a2aServer.exchange.endpoint.tls.caSecretName=own-ca --set klausGateway.agentgatewayRoute.a2aServer.exchange.endpoint.tls.caSecretKey=own.pem >$(VERIFY_TMP)/kga-ca-own-key.out 2>&1 || { cat $(VERIFY_TMP)/kga-ca-own-key.out; exit 1; }
	@python3 tests/verify-klausgateway-a2a.py --connectivity-ca $(VERIFY_TMP)/kga-ca-own-key.out own-ca own.pem
	@echo "--> connectivity: nothing while off"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_A2A_CONN) --set klausGateway.agentgatewayRoute.a2aServer.enabled=false >$(VERIFY_TMP)/kga-off.out 2>&1 || { cat $(VERIFY_TMP)/kga-off.out; exit 1; }
	@python3 tests/verify-klausgateway-a2a.py --off $(VERIFY_TMP)/kga-off.out
	@echo "--> connectivity: the guards"
	@for case in "issuers=null|issuers is empty" "issuers[0].allowedClients=null|issuers\[0\].allowedClients is empty" "issuers[0].allowedClients[0]=klaus-gateway-exchange|names the exchange client" "exchange.secretName=|exchange.secretName is empty" "issuers[0].audience=klaus-gateway-exchange|is the exchange client or one of exchange.audiences" "issuers[0].audience=dex-k8s-authenticator|is the exchange client or one of exchange.audiences" "exchange.endpoint.tls.enabled=false,klausGateway.agentgatewayRoute.a2aServer.exchange.endpoint.host=dex.giantswarm.svc.cluster.local,klausGateway.agentgatewayRoute.a2aServer.exchange.endpoint.port=5556,klausGateway.agentgatewayRoute.a2aServer.exchange.endpoint.path=/token|exchange.endpoint is not TLS"; do \
		set="$${case%%|*}"; want="$${case#*|}"; \
		if $(HELM) template t $(CONNECTIVITY_DIR) $(KG_A2A_CONN) --set "klausGateway.agentgatewayRoute.a2aServer.$$set" >$(VERIFY_TMP)/kga-guard.out 2>&1; then echo "FAIL: $$set rendered"; exit 1; fi; \
		grep -q "$$want" $(VERIFY_TMP)/kga-guard.out || { echo "FAIL: $$set failed without naming it"; cat $(VERIFY_TMP)/kga-guard.out; exit 1; }; \
		echo "ok: $$set fails: $$want"; \
	done
	@echo "--> meta: the klaus-gateway release's a2aServer"
	@$(HELM) template t $(CHART_DIR) $(KG_A2A_META) >$(VERIFY_TMP)/kga-meta.out 2>&1 || { cat $(VERIFY_TMP)/kga-meta.out; exit 1; }
	@python3 tests/verify-klausgateway-a2a.py --meta $(VERIFY_TMP)/kga-meta.out
	@echo "--> meta: session-start registration dependencies"
	@$(HELM) template t $(CHART_DIR) $(KG_A2A_META) --set agent-manager.muster.mcpServer.name=session-manager >$(VERIFY_TMP)/kga-meta-starter.out 2>&1 || { cat $(VERIFY_TMP)/kga-meta-starter.out; exit 1; }
	@python3 tests/verify-klausgateway-a2a.py --meta-starter $(VERIFY_TMP)/kga-meta-starter.out x_session-manager_
	@for setting in 'components.agent-manager.enabled=false' 'agent-manager.muster.mcpServer.enabled=false' 'agent-manager.mcp.enabled=false' 'components.agent-manager.enabled=false,klausGateway.a2a.agentManagerToolsPrefix='; do \
		if $(HELM) template t $(CHART_DIR) $(KG_A2A_META) --set "$$setting" >$(VERIFY_TMP)/kga-meta-no-starter.out 2>&1; then echo "FAIL: A2A entry rendered without session-start tools"; exit 1; fi; \
		grep -q 'needs components.agent-manager.enabled' $(VERIFY_TMP)/kga-meta-no-starter.out || { cat $(VERIFY_TMP)/kga-meta-no-starter.out; exit 1; }; \
	done
	@$(HELM) template t $(CHART_DIR) $(KG_A2A_META) --set components.agent-manager.enabled=false --set klausGateway.a2a.agentManagerToolsPrefix=x_external_ >$(VERIFY_TMP)/kga-meta-own-starter.out 2>&1 || { cat $(VERIFY_TMP)/kga-meta-own-starter.out; exit 1; }
	@python3 tests/verify-klausgateway-a2a.py --meta-starter $(VERIFY_TMP)/kga-meta-own-starter.out x_external_
	@$(HELM) template t $(CHART_DIR) $(KG_A2A_META) --set agent-manager.muster.mcpServer.enabled=false --set klausGateway.a2a.agentManagerToolsPrefix=x_external_ >$(VERIFY_TMP)/kga-meta-own-starter.out 2>&1 || { cat $(VERIFY_TMP)/kga-meta-own-starter.out; exit 1; }
	@python3 tests/verify-klausgateway-a2a.py --meta-starter $(VERIFY_TMP)/kga-meta-own-starter.out x_external_
	@$(HELM) template t $(CHART_DIR) $(KG_A2A_META) --set components.agent-manager.enabled=false --set klausGateway.obo.musterUrl=https://muster.remote.example >$(VERIFY_TMP)/kga-meta-remote-starter.out 2>&1 || { cat $(VERIFY_TMP)/kga-meta-remote-starter.out; exit 1; }
	@python3 tests/verify-klausgateway-a2a.py --meta-starter $(VERIFY_TMP)/kga-meta-remote-starter.out '' https://muster.remote.example
	@$(HELM) template t $(CHART_DIR) $(KG_A2A_META) --set components.agent-manager.enabled=false --set klausGateway.obo.musterUrl=https://muster.remote.example --set klausGateway.a2a.agentManagerToolsPrefix=x_remote_ >$(VERIFY_TMP)/kga-meta-remote-starter.out 2>&1 || { cat $(VERIFY_TMP)/kga-meta-remote-starter.out; exit 1; }
	@python3 tests/verify-klausgateway-a2a.py --meta-starter $(VERIFY_TMP)/kga-meta-remote-starter.out x_remote_ https://muster.remote.example
	@if $(HELM) template t $(CHART_DIR) $(KG_A2A_META) --set components.muster.enabled=false --set components.agent-manager.enabled=false --set klausGateway.a2a.agentManagerToolsPrefix=x_external_ >$(VERIFY_TMP)/kga-meta-no-muster.out 2>&1; then echo "FAIL: a session-start prefix replaced the missing muster endpoint"; exit 1; fi
	@grep -q 'needs components.muster.enabled' $(VERIFY_TMP)/kga-meta-no-muster.out || { cat $(VERIFY_TMP)/kga-meta-no-muster.out; exit 1; }
	@$(HELM) template t $(CHART_DIR) $(KG_A2A_META) --set klausGateway.agentgatewayRoute.a2aServer.enabled=false --set klausGateway.a2a.enabled=true --set components.agent-manager.enabled=false >$(VERIFY_TMP)/kga-meta-legacy-client.out 2>&1 || { cat $(VERIFY_TMP)/kga-meta-legacy-client.out; exit 1; }
	@python3 tests/verify-klausgateway-a2a.py --meta-off $(VERIFY_TMP)/kga-meta-legacy-client.out
	@$(HELM) template t $(CHART_DIR) $(KG_A2A_META) --set global.identity.ca.secretName=dex-ca --set global.identity.ca.key=issuer.pem >$(VERIFY_TMP)/kga-meta-private.out 2>&1 || { cat $(VERIFY_TMP)/kga-meta-private.out; exit 1; }
	@python3 tests/verify-klausgateway-a2a.py --meta-private-ca $(VERIFY_TMP)/kga-meta-private.out
	@$(HELM) template t $(CHART_DIR) $(KG_A2A_META) --set global.identity.ca.secretName=dex-ca --set global.identity.ca.key=issuer.pem --set klausGateway.a2aServer.caSecretKey=gateway.pem >$(VERIFY_TMP)/kga-meta-own-key.out 2>&1 || { cat $(VERIFY_TMP)/kga-meta-own-key.out; exit 1; }
	@python3 tests/verify-klausgateway-a2a.py --meta-own-ca-key $(VERIFY_TMP)/kga-meta-own-key.out
	@$(HELM) template t $(CHART_DIR) $(KG_A2A_META) --set global.identity.issuerUrl=https://dex.ci.example.com/ >$(VERIFY_TMP)/kga-meta-slash.out 2>&1 || { cat $(VERIFY_TMP)/kga-meta-slash.out; exit 1; }
	@python3 tests/verify-klausgateway-a2a.py --meta-trailing-slash $(VERIFY_TMP)/kga-meta-slash.out
	@for placement in 'components.klaus-gateway.targetNamespace=agent-ingress' 'kagent.namespaceOverride=agent-runtime,components.klaus-gateway.inKagentNamespace=true' 'components.agent-platform-connectivity.targetNamespace=connectivity' 'kagent.namespaceOverride=agent-runtime,components.agent-platform-connectivity.inKagentNamespace=true' 'gateway.name=private-gateway'; do \
		$(HELM) template t $(CHART_DIR) $(KG_A2A_META) --set "$$placement" >$(VERIFY_TMP)/kga-meta-namespace.out 2>&1 || { cat $(VERIFY_TMP)/kga-meta-namespace.out; exit 1; }; \
		python3 tests/verify-klausgateway-a2a.py --meta-namespace $(VERIFY_TMP)/kga-meta-namespace.out || exit 1; \
	done
	@$(HELM) template t $(CHART_DIR) $(KG_A2A_META) --set klausGateway.a2a.url=grpcs://gateway.private.example:8443 >$(VERIFY_TMP)/kga-meta-own-target.out 2>&1 || { cat $(VERIFY_TMP)/kga-meta-own-target.out; exit 1; }
	@python3 tests/verify-klausgateway-a2a.py --meta-own-target $(VERIFY_TMP)/kga-meta-own-target.out
	@if $(HELM) template t $(CHART_DIR) $(KG_A2A_META) --set kagent.controllerRoute.enabled=false >$(VERIFY_TMP)/kga-meta-no-upstream.out 2>&1; then echo "FAIL: A2A rendered without an upstream route"; exit 1; fi
	@grep -q 'kagent.controllerRoute.enabled' $(VERIFY_TMP)/kga-meta-no-upstream.out || { cat $(VERIFY_TMP)/kga-meta-no-upstream.out; exit 1; }
	@$(HELM) template t $(CHART_DIR) $(VM) --set components.klaus-gateway.enabled=true >$(VERIFY_TMP)/kga-meta-off.out 2>&1 || { cat $(VERIFY_TMP)/kga-meta-off.out; exit 1; }
	@python3 tests/verify-klausgateway-a2a.py --meta-off $(VERIFY_TMP)/kga-meta-off.out
	@for range in ">=4.11.0 <5.0.0" ">=4.20.0-rc.2 <5.0.0" ">=4.20.0-rc.5 <5.0.0"; do \
		if $(HELM) template t $(CHART_DIR) $(KG_A2A_META) --set "components.klaus-gateway.versionRange=$$range" >$(VERIFY_TMP)/kga-floor.out 2>&1; then echo "FAIL: klaus-gateway $$range rendered"; exit 1; fi; \
		grep -q "raise the range's floor to 4.20.0-rc.6" $(VERIFY_TMP)/kga-floor.out || { cat $(VERIFY_TMP)/kga-floor.out; exit 1; }; \
		echo "ok: klaus-gateway $$range fails naming the floor 4.20.0-rc.6"; \
	done
	@$(HELM) template t $(CHART_DIR) $(KG_A2A_META) --set 'components.klaus-gateway.versionRange=>=4.19.1-r80b459c9t20261127101704ha83c9c8 <5.0.0' >$(VERIFY_TMP)/kga-dev.out 2>&1 || { cat $(VERIFY_TMP)/kga-dev.out; exit 1; }
	@python3 tests/verify-klausgateway-a2a.py --meta-off $(VERIFY_TMP)/kga-dev.out
	@echo "ok: a klaus-gateway branch build renders and derives nothing"
	@if $(HELM) template t $(CHART_DIR) $(KG_A2A_META) --set klausGateway.a2aServer.publicUrl=https://other.example.com >$(VERIFY_TMP)/kga-own.out 2>&1; then echo "FAIL: an own a2aServer.publicUrl that differs rendered"; exit 1; fi
	@grep -q "leave klausGateway.a2aServer.publicUrl unset" $(VERIFY_TMP)/kga-own.out || { cat $(VERIFY_TMP)/kga-own.out; exit 1; }
	@echo "ok: an own a2aServer.publicUrl that differs fails"
	@echo "$@: all passed"

.PHONY: verify-klausgateway-workspaces
verify-klausgateway-workspaces: ## Assert the gateway's workspace tools prefix (giantswarm/agent-platform#966): with workspaces on and components.klaus-gateway.versionRange from the 4.3.0 floor (a release candidate too) the klaus-gateway release carries workspaces.toolsPrefix x_workspace-manager_ (x_, workspace-manager.muster.mcpServer.name, _); below the floor or with workspaces off no workspaces block; an own value that differs fails naming the key. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR))"
	@python3 tests/verify-klausgateway-workspaces.py $(CHART_DIR)
	@echo "$@: all passed"

verify-disruption: ## Assert the voluntary-disruption guards (giantswarm/agent-platform#431): muster HA (#1080: replicaCount 2, a preferred hostname anti-affinity, a budget of minAvailable: 1 alone, no do-not-disrupt); karpenter.sh/do-not-disrupt on kagent-controller, klaus-gateway and valkey (their charts' podAnnotations), on a Substrate worker pod only while it hosts an actor (#1014, the substrate chart's ateController.busyWorker.annotations), and NOT on the agentgateway data plane, which is HA instead (two replicas + budget + spread, verify-dataplane-ha) though its annotation knob still travels when set; PodDisruptionBudgets from the muster, kagent and klaus-gateway charts' knobs and the connectivity chart's own for agent-manager and valkey (#439); every knob off = nothing; the budgets' guards. And the placement of the stateful singletons (#439): scheduling.singletons.nodeSelector / tolerations reach muster, valkey, the kagent controller and klaus-gateway as their charts' knobs (a component's own keys win), never the connectivity release; empty = nothing forwarded.
	@echo "====> $@ ($(CONNECTIVITY_DIR) + $(CHART_DIR))"
	@echo "--> connectivity, agent-manager on: the HA data plane carries NO do-not-disrupt, and the agent-manager budget renders"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) >$(VERIFY_TMP)/vd-on.out 2>&1 || { cat $(VERIFY_TMP)/vd-on.out; exit 1; }
	@awk '/^kind: AgentgatewayParameters/,/^---/' $(VERIFY_TMP)/vd-on.out >$(VERIFY_TMP)/vd-params.out
	@if grep -q 'do-not-disrupt' $(VERIFY_TMP)/vd-params.out; then echo "FAIL: the data-plane pod template carries karpenter.sh/do-not-disrupt. That was #431's answer to a SINGLE data-plane pod; next to gateway.parameters.replicas 2, the budget and the spread it pins BOTH pods' nodes against Karpenter's consolidation, drift and expiry indefinitely, and the budget -- which is what holds a drain to one pod at a time -- is never reached"; cat $(VERIFY_TMP)/vd-params.out; exit 1; fi
	@echo "ok: no do-not-disrupt on the HA data plane (its shape is verify-dataplane-ha's)"
	@echo "--> connectivity: the data-plane annotation knob still travels when an installation sets it"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set-string 'gateway.parameters.podAnnotations.karpenter\.sh/do-not-disrupt=true' >$(VERIFY_TMP)/vd-ann.out 2>&1 || { cat $(VERIFY_TMP)/vd-ann.out; exit 1; }
	@awk '/^kind: AgentgatewayParameters/,/^---/' $(VERIFY_TMP)/vd-ann.out >$(VERIFY_TMP)/vd-ann-params.out
	@grep -q '^      template:$$' $(VERIFY_TMP)/vd-ann-params.out || { echo "FAIL: AgentgatewayParameters deployment overlay lost its pod template"; exit 1; }
	@grep -A2 '^        metadata:$$' $(VERIFY_TMP)/vd-ann-params.out | grep -q 'karpenter.sh/do-not-disrupt: "true"' || { echo "FAIL: gateway.parameters.podAnnotations no longer reaches deployment.spec.template.metadata, so an installation cannot trade node churn for its open streams"; cat $(VERIFY_TMP)/vd-ann-params.out; exit 1; }
	@echo "ok: the knob reaches deployment.spec.template.metadata"
	@awk '/^kind: PodDisruptionBudget/,/^---/' $(VERIFY_TMP)/vd-on.out | awk '/^  name: agent-manager$$/{f=1} /^---/{f=0} f' >$(VERIFY_TMP)/vd-pdb.out
	@grep -q '^  name: agent-manager$$' $(VERIFY_TMP)/vd-pdb.out || { echo "FAIL: no PodDisruptionBudget agent-manager in the render"; exit 1; }
	@grep -q '^  maxUnavailable: 1$$' $(VERIFY_TMP)/vd-pdb.out || { echo "FAIL: the agent-manager budget is not maxUnavailable: 1 (a single replica must stay drainable)"; cat $(VERIFY_TMP)/vd-pdb.out; exit 1; }
	@if grep -q 'minAvailable' $(VERIFY_TMP)/vd-pdb.out; then echo "FAIL: the agent-manager budget carries minAvailable next to maxUnavailable"; exit 1; fi
	@grep -q '^  unhealthyPodEvictionPolicy: AlwaysAllow$$' $(VERIFY_TMP)/vd-pdb.out || { echo "FAIL: the agent-manager budget does not keep unhealthy pods evictable (AlwaysAllow)"; exit 1; }
	@grep -A2 '^    matchLabels:$$' $(VERIFY_TMP)/vd-pdb.out | grep -q 'app.kubernetes.io/name: agent-manager' || { echo "FAIL: the agent-manager budget does not select the agent-manager pods by name"; exit 1; }
	@[ "$$(grep -c '^kind: PodDisruptionBudget' $(VERIFY_TMP)/vd-on.out)" = "3" ] || { echo "FAIL: expected exactly three PodDisruptionBudgets from the connectivity chart (agent-manager, valkey, the Substrate worker pool — #472, verify-workerpool asserts that one), got $$(grep -c '^kind: PodDisruptionBudget' $(VERIFY_TMP)/vd-on.out)"; exit 1; }
	@echo "ok: agent-manager budget maxUnavailable: 1, AlwaysAllow, selects the pods by name"
	@echo "--> connectivity: the valkey budget (#439) renders from valkey.podDisruptionBudget, named after the Deployment, selecting the pod as the valkey subchart labels it"
	@awk '/^kind: PodDisruptionBudget/,/^---/' $(VERIFY_TMP)/vd-on.out | awk '/^  name: valkey$$/{f=1} /^---/{f=0} f' >$(VERIFY_TMP)/vd-valkey-pdb.out
	@grep -q '^  name: valkey$$' $(VERIFY_TMP)/vd-valkey-pdb.out || { echo "FAIL: no PodDisruptionBudget valkey in the render"; exit 1; }
	@grep -q '^  maxUnavailable: 1$$' $(VERIFY_TMP)/vd-valkey-pdb.out || { echo "FAIL: the valkey budget is not maxUnavailable: 1 (a single replica must stay drainable)"; cat $(VERIFY_TMP)/vd-valkey-pdb.out; exit 1; }
	@if grep -q 'minAvailable' $(VERIFY_TMP)/vd-valkey-pdb.out; then echo "FAIL: the valkey budget carries minAvailable next to maxUnavailable"; exit 1; fi
	@grep -q '^  unhealthyPodEvictionPolicy: AlwaysAllow$$' $(VERIFY_TMP)/vd-valkey-pdb.out || { echo "FAIL: the valkey budget does not keep unhealthy pods evictable (AlwaysAllow)"; exit 1; }
	@grep -A3 '^    matchLabels:$$' $(VERIFY_TMP)/vd-valkey-pdb.out | grep -q 'app.kubernetes.io/name: valkey' || { echo "FAIL: the valkey budget does not select the valkey pods by name"; cat $(VERIFY_TMP)/vd-valkey-pdb.out; exit 1; }
	@grep -A3 '^    matchLabels:$$' $(VERIFY_TMP)/vd-valkey-pdb.out | grep -q 'app.kubernetes.io/instance: valkey' || { echo "FAIL: the valkey budget does not select the valkey release's pods (app.kubernetes.io/instance: valkey)"; cat $(VERIFY_TMP)/vd-valkey-pdb.out; exit 1; }
	@echo "ok: valkey budget maxUnavailable: 1, AlwaysAllow, selects the valkey release's pods by name and instance"
	@echo "--> knobs off: no annotation, no budget"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set gateway.parameters.podAnnotations=null --set agentManager.podDisruptionBudget.enabled=false --set valkey.podDisruptionBudget.enabled=false --set kagent.substrateWorkerPool.podDisruptionBudget.enabled=false >$(VERIFY_TMP)/vd-off.out 2>&1 || { cat $(VERIFY_TMP)/vd-off.out; exit 1; }
	@if grep -q 'do-not-disrupt' $(VERIFY_TMP)/vd-off.out; then echo "FAIL: karpenter.sh/do-not-disrupt renders with gateway.parameters.podAnnotations cleared"; exit 1; fi
	@if grep -q '^kind: PodDisruptionBudget' $(VERIFY_TMP)/vd-off.out; then echo "FAIL: a PodDisruptionBudget renders with agentManager.podDisruptionBudget.enabled=false, valkey.podDisruptionBudget.enabled=false and kagent.substrateWorkerPool.podDisruptionBudget.enabled=false"; exit 1; fi
	@echo "ok: knobs off render nothing"
	@echo "--> agent-manager off: its budget is inert (the valkey budget stays: valkey is on)"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.kagent.enabled=true >$(VERIFY_TMP)/vd-am-off.out 2>&1 || { cat $(VERIFY_TMP)/vd-am-off.out; exit 1; }
	@if awk '/^kind: PodDisruptionBudget/,/^---/' $(VERIFY_TMP)/vd-am-off.out | grep -q '^  name: agent-manager$$'; then echo "FAIL: the agent-manager PodDisruptionBudget renders while agent-manager is off"; exit 1; fi
	@awk '/^kind: PodDisruptionBudget/,/^---/' $(VERIFY_TMP)/vd-am-off.out | grep -q '^  name: valkey$$' || { echo "FAIL: the valkey budget vanished with agent-manager off"; exit 1; }
	@echo "ok: inert while the component is off"
	@echo "--> valkey off: its budget is inert (the worker budget stays: kagent is on)"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.kagent.enabled=true --set components.valkey.enabled=false >$(VERIFY_TMP)/vd-valkey-off.out 2>&1 || { cat $(VERIFY_TMP)/vd-valkey-off.out; exit 1; }
	@if awk '/^kind: PodDisruptionBudget/,/^---/' $(VERIFY_TMP)/vd-valkey-off.out | grep -qE '^  name: (valkey|agent-manager)$$'; then echo "FAIL: the valkey or agent-manager PodDisruptionBudget renders while valkey and agent-manager are off"; exit 1; fi
	@[ "$$(grep -c '^kind: PodDisruptionBudget' $(VERIFY_TMP)/vd-valkey-off.out)" = "1" ] || { echo "FAIL: expected the worker budget alone with valkey and agent-manager off, got $$(grep -c '^kind: PodDisruptionBudget' $(VERIFY_TMP)/vd-valkey-off.out)"; exit 1; }
	@echo "--> kagent off: the worker budget is inert"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.valkey.enabled=false >$(VERIFY_TMP)/vd-kagent-off.out 2>&1 || { cat $(VERIFY_TMP)/vd-kagent-off.out; exit 1; }
	@if grep -q '^kind: PodDisruptionBudget' $(VERIFY_TMP)/vd-kagent-off.out; then echo "FAIL: a PodDisruptionBudget renders while kagent, valkey and agent-manager are off"; exit 1; fi
	@echo "ok: inert while valkey is off"
	@echo "--> the valkey budget's guards"
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set valkey.podDisruptionBudget.minAvailable=1 >$(VERIFY_TMP)/vd-valkey-both.out 2>&1; then echo "FAIL: both minAvailable and maxUnavailable accepted on valkey.podDisruptionBudget"; exit 1; fi
	@grep -q 'valkey.podDisruptionBudget sets both minAvailable and maxUnavailable' $(VERIFY_TMP)/vd-valkey-both.out || { echo "FAIL: wrong error for both fields set on valkey.podDisruptionBudget"; tail -3 $(VERIFY_TMP)/vd-valkey-both.out; exit 1; }
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set valkey.podDisruptionBudget.maxUnavailable=null >$(VERIFY_TMP)/vd-valkey-none.out 2>&1; then echo "FAIL: a valkey budget with neither field accepted"; exit 1; fi
	@grep -q 'neither minAvailable nor maxUnavailable' $(VERIFY_TMP)/vd-valkey-none.out || { echo "FAIL: wrong error for neither field set on valkey.podDisruptionBudget"; tail -3 $(VERIFY_TMP)/vd-valkey-none.out; exit 1; }
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set valkey.podDisruptionBudget.unhealthyPodEvictionPolicy=Sometimes >$(VERIFY_TMP)/vd-valkey-enum.out 2>&1; then echo "FAIL: an unknown unhealthyPodEvictionPolicy accepted on valkey.podDisruptionBudget"; exit 1; fi
	@grep -q 'is not a PodDisruptionBudget eviction policy' $(VERIFY_TMP)/vd-valkey-enum.out || { echo "FAIL: wrong error for the valkey eviction policy enum"; tail -3 $(VERIFY_TMP)/vd-valkey-enum.out; exit 1; }
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set valkey.valkey.fullnameOverride=null >$(VERIFY_TMP)/vd-valkey-name.out 2>&1; then echo "FAIL: a valkey budget without valkey.valkey.fullnameOverride accepted"; exit 1; fi
	@grep -q 'valkey.valkey.fullnameOverride must be set' $(VERIFY_TMP)/vd-valkey-name.out || { echo "FAIL: wrong error for the missing valkey fullnameOverride"; tail -3 $(VERIFY_TMP)/vd-valkey-name.out; exit 1; }
	@echo "ok: the valkey budget's guards fire"
	@echo "--> the agent-manager budget's guards"
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set agentManager.podDisruptionBudget.minAvailable=1 >$(VERIFY_TMP)/vd-both.out 2>&1; then echo "FAIL: both minAvailable and maxUnavailable accepted"; exit 1; fi
	@grep -q 'sets both minAvailable and maxUnavailable' $(VERIFY_TMP)/vd-both.out || { echo "FAIL: wrong error for both fields set"; tail -3 $(VERIFY_TMP)/vd-both.out; exit 1; }
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set agentManager.podDisruptionBudget.maxUnavailable=null >$(VERIFY_TMP)/vd-none.out 2>&1; then echo "FAIL: a budget with neither field accepted"; exit 1; fi
	@grep -q 'neither minAvailable nor maxUnavailable' $(VERIFY_TMP)/vd-none.out || { echo "FAIL: wrong error for neither field set"; tail -3 $(VERIFY_TMP)/vd-none.out; exit 1; }
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set agentManager.podDisruptionBudget.unhealthyPodEvictionPolicy=Sometimes >$(VERIFY_TMP)/vd-enum.out 2>&1; then echo "FAIL: an unknown unhealthyPodEvictionPolicy accepted"; exit 1; fi
	@grep -q 'is not a PodDisruptionBudget eviction policy' $(VERIFY_TMP)/vd-enum.out || { echo "FAIL: wrong error for the eviction policy enum"; tail -3 $(VERIFY_TMP)/vd-enum.out; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set agentManager.podDisruptionBudget.maxUnavailable=null --set agentManager.podDisruptionBudget.minAvailable=50% >$(VERIFY_TMP)/vd-min.out 2>&1 || { cat $(VERIFY_TMP)/vd-min.out; exit 1; }
	@awk '/^kind: PodDisruptionBudget/,/^---/' $(VERIFY_TMP)/vd-min.out | grep -q '^  minAvailable: 50%$$' || { echo "FAIL: minAvailable alone does not pass through"; exit 1; }
	@echo "ok: guards fire, minAvailable alone passes through"
	@echo "--> the platform Postgres: one instance renders enablePDB: false (no replica to switch over to), more instances keep the operator's budgets"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set postgres.enabled=true --set postgres.instances=1 >$(VERIFY_TMP)/vd-pg1.out 2>&1 || { cat $(VERIFY_TMP)/vd-pg1.out; exit 1; }
	@awk '/^kind: Cluster$$/,/^---/' $(VERIFY_TMP)/vd-pg1.out | grep -q '^  enablePDB: false$$' || { echo "FAIL: a one-instance Cluster does not render enablePDB: false"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set postgres.enabled=true >$(VERIFY_TMP)/vd-pg3.out 2>&1 || { cat $(VERIFY_TMP)/vd-pg3.out; exit 1; }
	@awk '/^kind: Cluster$$/,/^---/' $(VERIFY_TMP)/vd-pg3.out | grep -q '^  instances: 3$$' || { echo "FAIL: the default Cluster does not run three instances"; exit 1; }
	@if awk '/^kind: Cluster$$/,/^---/' $(VERIFY_TMP)/vd-pg3.out | grep -q 'enablePDB'; then echo "FAIL: the three-instance Cluster turns the operator's budgets off"; exit 1; fi
	@echo "ok: enablePDB off at one instance only"
	@echo "--> meta chart: the component charts' own knobs travel on their HelmReleases"
	@$(HELM) template t $(CHART_DIR) $(VM) $(KAGENT_IDENTITY) --set components.kagent.enabled=true --set components.klaus-gateway.enabled=true --set components.agent-manager.enabled=true --set components.agentgateway.enabled=true >$(VERIFY_TMP)/vd-meta.out 2>&1 || { cat $(VERIFY_TMP)/vd-meta.out; exit 1; }
	@python3 tests/verify-disruption.py $(VERIFY_TMP)/vd-meta.out
	@echo "--> meta chart: a component's knob off leaves its HelmRelease without it"
	@$(HELM) template t $(CHART_DIR) $(VM) $(KAGENT_IDENTITY) --set components.kagent.enabled=true --set components.klaus-gateway.enabled=true --set components.agent-manager.enabled=true --set components.agentgateway.enabled=true --set muster.podDisruptionBudget.enabled=false --set kagent.controller.pdb.enabled=false --set klausGateway.podDisruptionBudget.enabled=false --set valkey.podDisruptionBudget.enabled=false --set substrate.ateController.busyWorker.annotations=null --set 'valkey.valkey.podAnnotations.karpenter\.sh/do-not-disrupt=null' >$(VERIFY_TMP)/vd-meta-off.out 2>&1 || { cat $(VERIFY_TMP)/vd-meta-off.out; exit 1; }
	@python3 tests/verify-disruption.py --off $(VERIFY_TMP)/vd-meta-off.out
	@echo "--> meta chart: scheduling.singletons (#439) reaches the four singletons as their charts' nodeSelector / tolerations — merged under a component's own keys (muster keeps its spot + zone selector, the kagent controller its own toleration first) — and never the connectivity release"
	@$(HELM) template t $(CHART_DIR) $(VM) $(KAGENT_IDENTITY) --set components.kagent.enabled=true --set components.klaus-gateway.enabled=true --set components.agent-manager.enabled=true --set components.agentgateway.enabled=true --set 'scheduling.singletons.nodeSelector.karpenter\.sh/capacity-type=on-demand' --set 'scheduling.singletons.tolerations[0].key=dedicated' --set 'scheduling.singletons.tolerations[0].operator=Equal' --set 'scheduling.singletons.tolerations[0].value=singletons' --set 'scheduling.singletons.tolerations[0].effect=NoSchedule' --set 'muster.nodeSelector.karpenter\.sh/capacity-type=spot' --set 'muster.nodeSelector.topology\.kubernetes\.io/zone=eu-central-1a' --set 'kagent.controller.tolerations[0].key=own' --set 'kagent.controller.tolerations[0].operator=Exists' >$(VERIFY_TMP)/vd-meta-place.out 2>&1 || { cat $(VERIFY_TMP)/vd-meta-place.out; exit 1; }
	@python3 tests/verify-disruption.py --placement $(VERIFY_TMP)/vd-meta-place.out
	@echo "--> meta chart: the schema takes the knob's shape and refuses a stray key next to it"
	@if $(HELM) template t $(CHART_DIR) $(VM) --set scheduling.singletons.nodeSelektor.x=y >$(VERIFY_TMP)/vd-meta-typo.out 2>&1; then echo "FAIL: scheduling.singletons.nodeSelektor (a typo) passed the schema"; exit 1; fi
	@grep -q 'nodeSelektor' $(VERIFY_TMP)/vd-meta-typo.out || { echo "FAIL: the typo was refused for the wrong reason"; tail -3 $(VERIFY_TMP)/vd-meta-typo.out; exit 1; }
	@echo "ok: a stray key under scheduling.singletons is refused by the schema"
	@echo "$@: all passed"

# The kagent controller's VerticalPodAutoscaler (templates/kagent/controller-vpa.yaml):
# kagent on under the fleet's API groups; VPA_VANILLA serves no group at all, so
# the `auto` knob resolves off.
VPA_ON := $(VM) $(KAGENT_IDENTITY) --set components.kagent.enabled=true
VPA_VANILLA := $(KAGENT_IDENTITY) --set ingress.parentRefs[0].name=x --set kagent.harness.snapshotLocation=s3://ci-agent-snapshots/agents --set kagent.database.postgres.readWriteConnectionStringSecretRef.name=kagent-db --set substrate.postgres.readWriteConnectionStringSecretRef.name=substrate-db --set components.kagent.enabled=true

.PHONY: verify-kagent-vpa
verify-kagent-vpa: ## Assert the kagent controller's VerticalPodAutoscaler: with autoscaling.k8s.io/v1 served the connectivity chart renders it on Deployment kagent-controller in the kagent namespace (InPlaceOrRecreate, RequestsOnly, minAllowed the chart's requests, maxAllowed a step under its limits, minReplicas 1); a vanilla render none; an explicit true / false wins both ways; inert with kagent off; a deleted kagent.controller.vpa or kagent.controller renders nothing in both charts rather than dying on a nil pointer; the enum guards, the spelling guard (VPA off too) and the unset wording fire; the meta chart forwards the knob resolved to the connectivity release and never to the kagent release, and a meta-layer override reaches the rendered object.
	@echo "====> $@ ($(CONNECTIVITY_DIR) + $(CHART_DIR))"
	@echo "--> connectivity, autoscaling.k8s.io/v1 served (the fleet): the VPA renders"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VPA_ON) >$(VERIFY_TMP)/vk-on.out 2>&1 || { cat $(VERIFY_TMP)/vk-on.out; exit 1; }
	@awk '/^kind: VerticalPodAutoscaler/,/^---/' $(VERIFY_TMP)/vk-on.out >$(VERIFY_TMP)/vk-vpa.out
	@[ "$$(grep -c '^kind: VerticalPodAutoscaler' $(VERIFY_TMP)/vk-on.out)" = "1" ] || { echo "FAIL: expected exactly one VerticalPodAutoscaler"; exit 1; }
	@grep -q '^  name: kagent-controller$$' $(VERIFY_TMP)/vk-vpa.out || { echo "FAIL: the VPA is not named kagent-controller"; cat $(VERIFY_TMP)/vk-vpa.out; exit 1; }
	@grep -q '^  namespace: kagent$$' $(VERIFY_TMP)/vk-vpa.out || { echo "FAIL: the VPA is not in the kagent namespace"; cat $(VERIFY_TMP)/vk-vpa.out; exit 1; }
	@grep -A3 '^  targetRef:$$' $(VERIFY_TMP)/vk-vpa.out | grep -q '^    kind: Deployment$$' || { echo "FAIL: the VPA does not target a Deployment"; cat $(VERIFY_TMP)/vk-vpa.out; exit 1; }
	@grep -A3 '^  targetRef:$$' $(VERIFY_TMP)/vk-vpa.out | grep -q '^    name: kagent-controller$$' || { echo "FAIL: the VPA does not target kagent-controller"; cat $(VERIFY_TMP)/vk-vpa.out; exit 1; }
	@grep -q '^    updateMode: InPlaceOrRecreate$$' $(VERIFY_TMP)/vk-vpa.out || { echo "FAIL: updateMode is not InPlaceOrRecreate"; cat $(VERIFY_TMP)/vk-vpa.out; exit 1; }
	@grep -q '^    minReplicas: 1$$' $(VERIFY_TMP)/vk-vpa.out || { echo "FAIL: minReplicas: 1 missing"; cat $(VERIFY_TMP)/vk-vpa.out; exit 1; }
	@grep -q '^      - containerName: controller$$' $(VERIFY_TMP)/vk-vpa.out || { echo "FAIL: the container policy does not name the controller container"; cat $(VERIFY_TMP)/vk-vpa.out; exit 1; }
	@grep -q '^        controlledValues: RequestsOnly$$' $(VERIFY_TMP)/vk-vpa.out || { echo "FAIL: controlledValues is not RequestsOnly"; cat $(VERIFY_TMP)/vk-vpa.out; exit 1; }
	@grep -A2 '^        minAllowed:$$' $(VERIFY_TMP)/vk-vpa.out | grep -q 'cpu: 100m' || { echo "FAIL: minAllowed.cpu is not the chart's request (100m)"; cat $(VERIFY_TMP)/vk-vpa.out; exit 1; }
	@grep -A2 '^        minAllowed:$$' $(VERIFY_TMP)/vk-vpa.out | grep -q 'memory: 128Mi' || { echo "FAIL: minAllowed.memory is not the chart's request (128Mi)"; cat $(VERIFY_TMP)/vk-vpa.out; exit 1; }
	@grep -A2 '^        maxAllowed:$$' $(VERIFY_TMP)/vk-vpa.out | grep -q 'cpu: 1900m' || { echo "FAIL: maxAllowed.cpu is not a step under the chart's limit (1900m)"; cat $(VERIFY_TMP)/vk-vpa.out; exit 1; }
	@grep -A2 '^        maxAllowed:$$' $(VERIFY_TMP)/vk-vpa.out | grep -q 'memory: 1280Mi' || { echo "FAIL: maxAllowed.memory is not a step under the controller's limit (1280Mi)"; cat $(VERIFY_TMP)/vk-vpa.out; exit 1; }
	@echo "ok: VerticalPodAutoscaler kagent-controller on Deployment kagent-controller — InPlaceOrRecreate, RequestsOnly, 100m/128Mi to 1900m/1280Mi"
	@echo "--> vanilla (no autoscaling.k8s.io/v1): auto resolves off"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VPA_VANILLA) >$(VERIFY_TMP)/vk-vanilla.out 2>&1 || { cat $(VERIFY_TMP)/vk-vanilla.out; exit 1; }
	@if grep -q '^kind: VerticalPodAutoscaler' $(VERIFY_TMP)/vk-vanilla.out; then echo "FAIL: a VerticalPodAutoscaler renders without autoscaling.k8s.io/v1 served"; exit 1; fi
	@echo "ok: nothing on a vanilla cluster"
	@echo "--> explicit values win over detection, both ways"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VPA_VANILLA) --set kagent.controller.vpa.enabled=true >$(VERIFY_TMP)/vk-force-on.out 2>&1 || { cat $(VERIFY_TMP)/vk-force-on.out; exit 1; }
	@grep -q '^kind: VerticalPodAutoscaler' $(VERIFY_TMP)/vk-force-on.out || { echo "FAIL: kagent.controller.vpa.enabled=true renders nothing without the API served"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VPA_ON) --set kagent.controller.vpa.enabled=false >$(VERIFY_TMP)/vk-force-off.out 2>&1 || { cat $(VERIFY_TMP)/vk-force-off.out; exit 1; }
	@if grep -q '^kind: VerticalPodAutoscaler' $(VERIFY_TMP)/vk-force-off.out; then echo "FAIL: kagent.controller.vpa.enabled=false still renders the VPA"; exit 1; fi
	@echo "ok: explicit true / false win"
	@echo "--> kagent off: inert"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set kagent.controller.vpa.enabled=true >$(VERIFY_TMP)/vk-kagent-off.out 2>&1 || { cat $(VERIFY_TMP)/vk-kagent-off.out; exit 1; }
	@if grep -q '^kind: VerticalPodAutoscaler' $(VERIFY_TMP)/vk-kagent-off.out; then echo "FAIL: the VPA renders while kagent is off"; exit 1; fi
	@echo "ok: inert while kagent is off"
	@echo "--> the block is the switch: a deleted kagent.controller.vpa — or a deleted kagent.controller around it — renders nothing and never dereferences a key that is gone"
	@for deleted in kagent.controller.vpa kagent.controller; do \
		$(HELM) template t $(CONNECTIVITY_DIR) $(VPA_ON) --set $$deleted=null >$(VERIFY_TMP)/vk-deleted.out 2>&1 || { echo "FAIL: the render died with $$deleted deleted"; tail -3 $(VERIFY_TMP)/vk-deleted.out; exit 1; }; \
		if grep -q '^kind: VerticalPodAutoscaler' $(VERIFY_TMP)/vk-deleted.out; then echo "FAIL: the VPA renders with $$deleted deleted"; exit 1; fi; \
		$(HELM) template t $(CHART_DIR) $(VPA_ON) --set $$deleted=null >$(VERIFY_TMP)/vk-deleted-meta.out 2>&1 || { echo "FAIL: the meta render died with $$deleted deleted"; tail -3 $(VERIFY_TMP)/vk-deleted-meta.out; exit 1; }; \
	done
	@echo "ok: a deleted block renders nothing, in both charts"
	@echo "--> the guards"
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(VPA_ON) --set kagent.controller.vpa.updateMode=Sometimes >$(VERIFY_TMP)/vk-mode.out 2>&1; then echo "FAIL: an unknown updateMode accepted"; exit 1; fi
	@grep -q 'is not a VerticalPodAutoscaler update mode' $(VERIFY_TMP)/vk-mode.out || { echo "FAIL: wrong error for the updateMode enum"; tail -3 $(VERIFY_TMP)/vk-mode.out; exit 1; }
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(VPA_ON) --set kagent.controller.vpa.controlledValues=Nothing >$(VERIFY_TMP)/vk-cv.out 2>&1; then echo "FAIL: an unknown controlledValues accepted"; exit 1; fi
	@grep -q 'is not a VerticalPodAutoscaler controlledValues' $(VERIFY_TMP)/vk-cv.out || { echo "FAIL: wrong error for the controlledValues enum"; tail -3 $(VERIFY_TMP)/vk-cv.out; exit 1; }
	@for chart in $(CONNECTIVITY_DIR) $(CHART_DIR); do \
		if $(HELM) template t $$chart $(VPA_ON) --set kagent.controller.vpa.enabled=maybe >$(VERIFY_TMP)/vk-maybe.out 2>&1; then echo "FAIL: $$chart: kagent.controller.vpa.enabled=maybe accepted"; exit 1; fi; \
		grep -q 'kagent.controller.vpa.enabled' $(VERIFY_TMP)/vk-maybe.out || { echo "FAIL: $$chart: wrong error for kagent.controller.vpa.enabled=maybe"; tail -3 $(VERIFY_TMP)/vk-maybe.out; exit 1; }; \
	done
	@echo "ok: the enum guards fire in both charts"
	@echo "--> a misspelt key is refused, VPA on or off (the kagent block is open in the schema); an unset updateMode is named as unset"
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(VPA_VANILLA) --set kagent.controller.vpa.maxAllowd.cpu=5 >$(VERIFY_TMP)/vk-typo.out 2>&1; then echo "FAIL: kagent.controller.vpa.maxAllowd (a typo) rendered with the VPA off"; exit 1; fi
	@grep -q 'kagent.controller.vpa.maxAllowd is not a key' $(VERIFY_TMP)/vk-typo.out || { echo "FAIL: wrong error for the misspelt key"; tail -3 $(VERIFY_TMP)/vk-typo.out; exit 1; }
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(VPA_ON) --set kagent.controller.vpa.updateMode=null >$(VERIFY_TMP)/vk-unset.out 2>&1; then echo "FAIL: an unset updateMode rendered"; exit 1; fi
	@grep -q 'kagent.controller.vpa.updateMode is unset' $(VERIFY_TMP)/vk-unset.out || { echo "FAIL: an unset updateMode is not named as unset"; tail -3 $(VERIFY_TMP)/vk-unset.out; exit 1; }
	@echo "ok: the spelling guard and the unset wording"
	@echo "--> meta chart: the resolved knob reaches the connectivity release, never the kagent release"
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml $(VPA_ON) >$(VERIFY_TMP)/vk-meta.out 2>&1 || { cat $(VERIFY_TMP)/vk-meta.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vk-meta.out HelmRelease kagent >$(VERIFY_TMP)/vk-meta-kagent.out || { echo "FAIL: no kagent HelmRelease in the meta render"; exit 1; }
	@if grep -q 'vpa:' $(VERIFY_TMP)/vk-meta-kagent.out; then echo "FAIL: kagent.controller.vpa travels on the kagent HelmRelease (components.kagent.omitKeys)"; exit 1; fi
	@grep -q '^      pdb:$$' $(VERIFY_TMP)/vk-meta-kagent.out || { echo "FAIL: the rest of kagent.controller vanished from the kagent HelmRelease with the vpa hold-back"; exit 1; }
	@python3 -c 'import sys,yaml; d=[x for x in yaml.safe_load_all(open(sys.argv[1])) if x][0]; r=d["spec"]["values"]["controller"]["resources"]; assert r=={"requests":{"cpu":"100m","memory":"128Mi"},"limits":{"cpu":2,"memory":"1536Mi"}}, r; print("ok: the kagent HelmRelease carries the controller limits 2 / 1536Mi the VPA cap sits under")' $(VERIFY_TMP)/vk-meta-kagent.out || { echo "FAIL: kagent.controller.resources did not reach the kagent HelmRelease as 100m/128Mi requests, 2/1536Mi limits"; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vk-meta.out HelmRelease agent-platform-connectivity >$(VERIFY_TMP)/vk-meta-conn.out || { echo "FAIL: no agent-platform-connectivity HelmRelease in the meta render"; exit 1; }
	@grep -A9 '^        vpa:$$' $(VERIFY_TMP)/vk-meta-conn.out | grep -q '^          enabled: true$$' || { echo "FAIL: the connectivity HelmRelease does not carry kagent.controller.vpa.enabled resolved to true with the API served"; exit 1; }
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml $(VPA_VANILLA) >$(VERIFY_TMP)/vk-meta-vanilla.out 2>&1 || { cat $(VERIFY_TMP)/vk-meta-vanilla.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vk-meta-vanilla.out HelmRelease agent-platform-connectivity >$(VERIFY_TMP)/vk-meta-conn-vanilla.out || { echo "FAIL: no agent-platform-connectivity HelmRelease in the vanilla meta render"; exit 1; }
	@grep -A9 '^        vpa:$$' $(VERIFY_TMP)/vk-meta-conn-vanilla.out | grep -q '^          enabled: false$$' || { echo "FAIL: the connectivity HelmRelease does not carry kagent.controller.vpa.enabled resolved to false without the API"; exit 1; }
	@if grep -q 'enabled: auto' $(VERIFY_TMP)/vk-meta.out $(VERIFY_TMP)/vk-meta-vanilla.out; then echo "FAIL: an unresolved auto reached a HelmRelease"; exit 1; fi
	@echo "ok: resolved once, forwarded to connectivity only"
	@echo "--> meta chart: an override set at the meta layer (updateMode, maxAllowed.memory) reaches the rendered VPA through the connectivity HelmRelease's values"
	@$(HELM) template t $(CHART_DIR) $(VPA_ON) --set kagent.controller.vpa.updateMode=Initial --set kagent.controller.vpa.maxAllowed.memory=400Mi >$(VERIFY_TMP)/vk-meta-over.out 2>&1 || { cat $(VERIFY_TMP)/vk-meta-over.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vk-meta-over.out HelmRelease agent-platform-connectivity | sed -n '/^  values:$$/,$$p' | sed '1d; s/^    //' | sed '/^---$$/,$$d' >$(VERIFY_TMP)/vk-meta-over-values.yaml
	@$(HELM) template t $(CONNECTIVITY_DIR) -n default -f $(VERIFY_TMP)/vk-meta-over-values.yaml $(FLEET_APIS) >$(VERIFY_TMP)/vk-conn-over.out 2>&1 || { echo "FAIL: the connectivity chart rejects the values the meta chart forwards"; tail -3 $(VERIFY_TMP)/vk-conn-over.out; exit 1; }
	@awk '/^kind: VerticalPodAutoscaler/,/^---/' $(VERIFY_TMP)/vk-conn-over.out >$(VERIFY_TMP)/vk-conn-over-vpa.out
	@grep -q '^    updateMode: Initial$$' $(VERIFY_TMP)/vk-conn-over-vpa.out || { echo "FAIL: kagent.controller.vpa.updateMode set at the meta layer did not reach the rendered VPA"; cat $(VERIFY_TMP)/vk-conn-over-vpa.out; exit 1; }
	@grep -A2 '^        maxAllowed:$$' $(VERIFY_TMP)/vk-conn-over-vpa.out | grep -q 'memory: 400Mi' || { echo "FAIL: kagent.controller.vpa.maxAllowed.memory set at the meta layer did not reach the rendered VPA"; cat $(VERIFY_TMP)/vk-conn-over-vpa.out; exit 1; }
	@grep -A2 '^        maxAllowed:$$' $(VERIFY_TMP)/vk-conn-over-vpa.out | grep -q 'cpu: 1900m' || { echo "FAIL: the untouched maxAllowed.cpu default did not survive a sibling override at the meta layer"; cat $(VERIFY_TMP)/vk-conn-over-vpa.out; exit 1; }
	@echo "ok: meta-layer overrides reach the object, siblings keep their defaults"
	@echo "$@: all passed"

verify-kagent-netpol: ## Assert no egress to kagent's built-in tool server renders (the kagent line's charts carry no kagent-tools subchart from 1.16.0) and the meta chart refuses kagent.kagent-tools.enabled and kagent.kmcp.enabled naming the key; the controller VPA's targetRef and containerName are the rendered controller Deployment's of the kagent chart the range resolves to (tests/verify-kagent-controller-vpa.py; network: gsoci.azurecr.io); Agent Substrate's hops in both flavours (the worker pods reach only the egress gateway, the dns and the cluster DNS; the egress gateway carries the actors' allow-list and reaches the world on every TCP port but the instance metadata services and Azure's WireServer, the cluster on 443 and 10443; the credential provider reaches the apiserver and DNS only by default (networkPolicy.substrate.credentialProvider.egressFQDNs empty), the names of a list on 443 with the DNS proxy on, and no other world destination; the controller reaches ate-api and the router, and the router admits it on 8443 from kagent.namespaceOverride only — tests/verify-atenet-router-ingress.py; no `app: kagent` selector remains outside the two v1alpha2 templates #299 deletes); that the egress gateway opens every host model server model-manager fronts, at its agentHost, with the DNS proxy on where one is named by hostname; the oauth2-proxy ingress admits kagent.oauth2ProxyIngress.additionalPeers on the proxy port only; and the cluster entity reaches the kagent controller's metrics port (kagent.config.metrics.bindAddress, only while enabled, never the API port) and atenet-egress's ext-proc 9090, in both flavours; Substrate's bundled Postgres and rustfs reachable from their consumers only while they run, in both flavours, and no policy for them otherwise.
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@echo "--> Agent Substrate on, cilium: the worker pods' egress is the egress gateway, the dns and the cluster DNS — nothing else"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(KAGENT_NETPOL) >$(VERIFY_TMP)/vkn-sub.out 2>&1 || { cat $(VERIFY_TMP)/vkn-sub.out; exit 1; }
	@awk "/^  name: substrate-workers$$/,/^---/" $(VERIFY_TMP)/vkn-sub.out >$(VERIFY_TMP)/vkn-sub-workers.out
	@grep -q 'ate.dev/worker-pool' $(VERIFY_TMP)/vkn-sub-workers.out || { echo "FAIL: the worker-pod policy does not select ate.dev/worker-pool (the label ate-controller puts on every worker pod)"; exit 1; }
	@grep -q 'app: atenet-egress' $(VERIFY_TMP)/vkn-sub-workers.out || { echo "FAIL: the worker pods cannot reach the egress gateway"; exit 1; }
	@if grep -qE 'app.kubernetes.io/name: muster|toEntities:' $(VERIFY_TMP)/vkn-sub-workers.out; then echo "FAIL: the worker-pod policy opens the actors' destinations directly; those belong on the egress gateway"; cat $(VERIFY_TMP)/vkn-sub-workers.out; exit 1; fi
	@awk "/^  name: substrate-atenet-egress$$/,/^---/" $(VERIFY_TMP)/vkn-sub.out >$(VERIFY_TMP)/vkn-sub-egress.out
	@grep -q 'app.kubernetes.io/name: muster' $(VERIFY_TMP)/vkn-sub-egress.out || { echo "FAIL: the egress gateway has no egress to muster (the actors' tool calls)"; exit 1; }
	@grep -A6 'app.kubernetes.io/component: controller' $(VERIFY_TMP)/vkn-sub-egress.out | grep -q 'port: "8083"' || { echo "FAIL: the egress gateway has no egress to the kagent controller API"; exit 1; }
	@grep -A4 'app: k8s-credential-provider' $(VERIFY_TMP)/vkn-sub-egress.out | grep -q 'port: "50051"' || { echo "FAIL: the egress gateway has no egress to the credential provider (50051): every credential injection ends in UpstreamCallTimeout and a private-skill golden boot gets 403"; exit 1; }
	@grep -A4 'app.kubernetes.io/name: google-access-token-credential-provider' $(VERIFY_TMP)/vkn-sub-egress.out | grep -q 'port: "50051"' || { echo "FAIL: the egress gateway has no egress to the Google access-token credential provider plugin (50051): every Vertex AI turn fails with 'credential provider google-access-token.k8s.io unavailable'"; exit 1; }
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(KAGENT_NETPOL) --set components.google-access-token-credential-provider.enabled=false >$(VERIFY_TMP)/vkn-sub-noplugin.out 2>&1 || { cat $(VERIFY_TMP)/vkn-sub-noplugin.out; exit 1; }
	@if awk "/^  name: substrate-atenet-egress$$/,/^---/" $(VERIFY_TMP)/vkn-sub-noplugin.out | grep -q 'google-access-token-credential-provider'; then echo "FAIL: the egress gateway opens the Google access-token plugin with the component off"; exit 1; fi
	@if grep -A14 'app.kubernetes.io/name: muster' $(VERIFY_TMP)/vkn-sub-egress.out | grep -q 'port: "50051"'; then echo "FAIL: the egress gateway opens muster's credential provider (50051) with workspaces off"; exit 1; fi
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(KAGENT_NETPOL) --set workspaces.enabled=true >$(VERIFY_TMP)/vkn-sub-ws.out 2>&1 || { cat $(VERIFY_TMP)/vkn-sub-ws.out; exit 1; }
	@awk "/^  name: substrate-atenet-egress$$/,/^---/" $(VERIFY_TMP)/vkn-sub-ws.out | grep -A14 'app.kubernetes.io/name: muster' | grep -q 'port: "50051"' || { echo "FAIL: with workspaces the egress gateway has no egress to muster's credential provider (50051): a workspace Session's git and GitHub API calls end in 'credential provider muster.giantswarm.io unavailable'"; exit 1; }
	@grep -A5 -- '- world' $(VERIFY_TMP)/vkn-sub-egress.out >$(VERIFY_TMP)/vkn-sub-egress-world.out
	@grep -A1 'port: "0"' $(VERIFY_TMP)/vkn-sub-egress-world.out | grep -q 'protocol: TCP' || { echo "FAIL: the egress gateway does not reach the world on every TCP port: an origin an actor's egress policy declares on a port other than 443 times out with a 503 instead of connecting (#835)"; cat $(VERIFY_TMP)/vkn-sub-egress-world.out; exit 1; }
	@if grep -q 'port: "443"' $(VERIFY_TMP)/vkn-sub-egress-world.out; then echo "FAIL: the egress gateway's world rule is back to a port list (#835)"; exit 1; fi
	@for c in 169.254.0.0/16 168.63.129.16/32 fd00:ec2::254/128; do awk '/^  egressDeny:/,/^---/' $(VERIFY_TMP)/vkn-sub-egress.out | grep -q -- "- cidr: $$c$$" || { echo "FAIL: the egress gateway does not deny $$c: with the world open on every TCP port an egress policy could reach the node's cloud identity"; exit 1; }; done
	@awk "/^  name: substrate-k8s-credential-provider$$/,/^---/" $(VERIFY_TMP)/vkn-sub.out >$(VERIFY_TMP)/vkn-sub-credprov.out
	@grep -q 'kube-apiserver' $(VERIFY_TMP)/vkn-sub-credprov.out || { echo "FAIL: the credential provider has no egress to the apiserver: it cannot read the Secrets it serves"; exit 1; }
	@if grep -qE 'toFQDNs|rules:|- world|toCIDR' $(VERIFY_TMP)/vkn-sub-credprov.out; then echo "FAIL: the credential provider reaches a world destination or the DNS proxy by default: it reads Secrets only, the Vertex AI token exchange is the Google access-token plugin's (#38624)"; exit 1; fi
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(KAGENT_NETPOL) --set 'networkPolicy.substrate.credentialProvider.egressFQDNs[0].matchPattern=*.example.com' >$(VERIFY_TMP)/vkn-sub-fqdns.out 2>&1 || { cat $(VERIFY_TMP)/vkn-sub-fqdns.out; exit 1; }
	@awk "/^  name: substrate-k8s-credential-provider$$/,/^---/" $(VERIFY_TMP)/vkn-sub-fqdns.out >$(VERIFY_TMP)/vkn-sub-credprov-fqdns.out
	@grep -A4 -- "- matchPattern: '\*.example.com'" $(VERIFY_TMP)/vkn-sub-credprov-fqdns.out | grep -q 'port: "443"' || { echo "FAIL: networkPolicy.substrate.credentialProvider.egressFQDNs does not open its names on 443"; cat $(VERIFY_TMP)/vkn-sub-credprov-fqdns.out; exit 1; }
	@grep -A2 'rules:' $(VERIFY_TMP)/vkn-sub-credprov-fqdns.out | grep -q 'dns:' || { echo "FAIL: the credential provider's DNS egress has no DNS proxy rule, so its toFQDNs selector matches nothing (#1042)"; exit 1; }
	@if grep -qE -- '- world|toCIDR' $(VERIFY_TMP)/vkn-sub-credprov-fqdns.out; then echo "FAIL: the credential provider reaches the world beyond its egressFQDNs"; exit 1; fi
	@grep -q 'port: "10443"' $(VERIFY_TMP)/vkn-sub-egress.out || { echo "FAIL: the egress gateway lost the cluster 443/10443 rule (muster's OAuth endpoints behind an internal LB)"; exit 1; }
	@awk "/^  name: substrate-actors-to-kagent-controller$$/,/^---/" $(VERIFY_TMP)/vkn-sub.out | grep -q 'app: atenet-egress' || { echo "FAIL: the kagent controller does not admit the actors' egress gateway"; exit 1; }
	@awk "/^  name: agent-platform-connectivity-kagent-controller-egress$$/,/^---/" $(VERIFY_TMP)/vkn-sub.out >$(VERIFY_TMP)/vkn-sub-ctl.out
	@grep -A4 'app: ate-api-server' $(VERIFY_TMP)/vkn-sub-ctl.out | grep -q 'port: "443"' || { echo "FAIL: the kagent controller has no egress to ate-api"; exit 1; }
	@grep -A4 'app: atenet-router' $(VERIFY_TMP)/vkn-sub-ctl.out | grep -q 'port: "8443"' || { echo "FAIL: the kagent controller has no egress to the atenet router"; exit 1; }
	@awk "/^  name: substrate-atenet-router$$/,/^---/" $(VERIFY_TMP)/vkn-sub.out | awk "/ate.dev\/worker-pool/,/^    - |^---/" >$(VERIFY_TMP)/vkn-sub-router-workers.out
	@grep -q 'port: "443"' $(VERIFY_TMP)/vkn-sub-router-workers.out || { echo "FAIL: the atenet router has no egress to the worker pods' tunnel (443)"; exit 1; }
	@grep -q 'port: "8443"' $(VERIFY_TMP)/vkn-sub-router-workers.out || { echo "FAIL: the atenet router has no egress to the worker pods' mTLS CONNECT listener (8443) — every turn fails with 'Connect: deadline has elapsed' (#383)"; exit 1; }
	@for n in substrate-ate-api-server substrate-ate-controller substrate-atelet substrate-atenet-router substrate-dns substrate-podcertificate-controller substrate-k8s-credential-provider; do grep -q "^  name: $$n$$" $(VERIFY_TMP)/vkn-sub.out || { echo "FAIL: no policy $$n"; exit 1; }; done
	@awk "/^  name: substrate-ate-api-server$$/,/^---/" $(VERIFY_TMP)/vkn-sub.out | grep -q 'port: "8085"' || { echo "FAIL: ate-api-server has no egress to atelet's hostPort 8085 (the bootstrap API → node agent rule upstream lacks)"; exit 1; }
	@if grep -q 'kagent-agent-muster-egress' $(VERIFY_TMP)/vkn-sub.out; then echo "FAIL: the v1alpha2 agent pods' egress policy is back; the actors' egress is the egress gateway's"; exit 1; fi
	@echo "ok: Substrate hops (cilium)"
	@echo "--> Agent Substrate on, kubernetes flavour: the ingress policies of the hops, egress policies for the egress gateway and the workers only, no cilium.io object"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(KAGENT_NETPOL) --set networkPolicy.flavor=kubernetes >$(VERIFY_TMP)/vkn-sub-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vkn-sub-k8s.out; exit 1; }
	@for n in substrate-ate-api-server-ingress substrate-atenet-router-ingress substrate-atenet-egress-ingress substrate-k8s-credential-provider-ingress substrate-dns-ingress substrate-workers-ingress substrate-actors-to-kagent-controller; do grep -q "^  name: $$n$$" $(VERIFY_TMP)/vkn-sub-k8s.out || { echo "FAIL: kubernetes flavour: no policy $$n"; exit 1; }; done
	@if grep -q 'cilium.io' $(VERIFY_TMP)/vkn-sub-k8s.out; then echo "FAIL: cilium.io objects render in the kubernetes flavour"; exit 1; fi
	@got=$$(awk '/^---/{n=""} /^  name: substrate-/{n=$$2} /policyTypes: \[Egress\]/{if(n)print n}' $(VERIFY_TMP)/vkn-sub-k8s.out | sort | tr '\n' ' '); \
		if [ "$$got" != "substrate-atenet-egress-egress substrate-workers-egress " ]; then echo "FAIL: the kubernetes flavour's Substrate egress policies are [$$got]; want the egress gateway's and the workers' only (giantswarm/agent-platform#1268), the other hops' egress stays open as for kagent"; exit 1; fi
	@echo "ok: Substrate hops (kubernetes)"
	@echo "--> the atenet router admits the kagent controller on 8080 from the controller's namespace (kagent.namespaceOverride), never the release's or the Substrate namespace, in both flavours (#827)"
	@for f in cilium kubernetes; do \
		python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) --namespace agent-platform $(KAGENT_NETPOL) --set networkPolicy.flavor=$$f --set kagent.namespaceOverride=kagent-ns --set model-manager.kagent.namespace=kagent-ns --set agent-manager.kagent.namespace=kagent-ns >$(VERIFY_TMP)/vkn-router-$$f.out 2>&1 || { cat $(VERIFY_TMP)/vkn-router-$$f.out; exit 1; }; \
		python3 tests/verify-atenet-router-ingress.py --$$f kagent-ns $(VERIFY_TMP)/vkn-router-$$f.out || exit 1; \
		sed 's/: kagent-ns$$/: agent-platform/' $(VERIFY_TMP)/vkn-router-$$f.out >$(VERIFY_TMP)/vkn-router-$$f-neg.out; \
		if python3 tests/verify-atenet-router-ingress.py --$$f kagent-ns $(VERIFY_TMP)/vkn-router-$$f-neg.out >/dev/null; then echo "FAIL: the router assertion passes an ingress from the release namespace ($$f)"; exit 1; fi; \
	done
	@echo "ok: the router assertion refuses an ingress from another namespace"
	@echo "--> the metrics ports the platform's monitors scrape: the kagent controller's (kagent.config.metrics.bindAddress, only while enabled) and atenet-egress's ext-proc 9090, from the cluster entity, in both flavours"
	@awk "/^  name: substrate-atenet-egress$$/,/^  egress:/" $(VERIFY_TMP)/vkn-sub.out | grep -A6 -- '- cluster' | grep -q 'port: "9090"' || { echo "FAIL: atenet-egress does not admit the scrape of its ext-proc on 9090 (up=0 on every installation)"; exit 1; }
	@awk "/^  name: substrate-atenet-egress-ingress$$/,/^---/" $(VERIFY_TMP)/vkn-sub-k8s.out | grep -q 'port: 9090' || { echo "FAIL: kubernetes flavour: atenet-egress does not admit the scrape of its ext-proc on 9090"; exit 1; }
	@if awk "/^  name: agent-platform-connectivity-kagent-from-agentgateway$$/,/^---/" $(VERIFY_TMP)/vkn-sub.out | grep -q -- '- cluster'; then echo "FAIL: the kagent controller admits the cluster entity while kagent.controller.metrics is off"; exit 1; fi
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(KAGENT_NETPOL) --set kagent.controller.metrics.enabled=true --set kagent.config.metrics.bindAddress=:9443 >$(VERIFY_TMP)/vkn-metrics.out 2>&1 || { cat $(VERIFY_TMP)/vkn-metrics.out; exit 1; }
	@awk "/^  name: agent-platform-connectivity-kagent-from-agentgateway$$/,/^---/" $(VERIFY_TMP)/vkn-metrics.out | grep -A4 -- '- cluster' | grep -q 'port: "9443"' || { echo "FAIL: the kagent controller does not admit the scrape of kagent.config.metrics.bindAddress's port"; exit 1; }
	@if awk "/^  name: agent-platform-connectivity-kagent-from-agentgateway$$/,/^---/" $(VERIFY_TMP)/vkn-metrics.out | grep -A4 -- '- cluster' | grep -q 'port: "8083"'; then echo "FAIL: the cluster entity reaches the kagent controller's API port"; exit 1; fi
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(KAGENT_NETPOL) --set networkPolicy.flavor=kubernetes --set kagent.controller.metrics.enabled=true --set kagent.config.metrics.bindAddress=:9443 >$(VERIFY_TMP)/vkn-metrics-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vkn-metrics-k8s.out; exit 1; }
	@awk "/^  name: agent-platform-connectivity-kagent-controller-ingress$$/,/^---/" $(VERIFY_TMP)/vkn-metrics-k8s.out | grep -q 'port: 9443' || { echo "FAIL: kubernetes flavour: the kagent controller does not admit the scrape of its metrics port"; exit 1; }
	@if python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(KAGENT_NETPOL) --set kagent.controller.metrics.enabled=true --set kagent.config.metrics.bindAddress=nope >$(VERIFY_TMP)/vkn-metrics-bad.out 2>&1; then echo "FAIL: a bindAddress without a port renders"; exit 1; fi
	@grep -q 'kagent.config.metrics.bindAddress' $(VERIFY_TMP)/vkn-metrics-bad.out || { echo "FAIL: the bindAddress guard does not name its key"; cat $(VERIFY_TMP)/vkn-metrics-bad.out; exit 1; }
	@echo "ok: metrics ports"
	@echo "--> Substrate off: none of its policies renders"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(VM) --set components.kagent.enabled=true --set muster.enabled=true --set networkPolicy.flavor=cilium >$(VERIFY_TMP)/vkn-nosub.out 2>&1 || { cat $(VERIFY_TMP)/vkn-nosub.out; exit 1; }
	@if grep -q 'name: substrate-' $(VERIFY_TMP)/vkn-nosub.out; then echo "FAIL: Substrate policies render while the component is off"; exit 1; else echo "ok: inert while Substrate is off"; fi
	@echo "--> no app: kagent selector remains (the v1alpha2 agent Deployments' label) outside the two templates #299 deletes"
	@if grep -rln 'app: kagent$$' $(CONNECTIVITY_DIR)/templates $(CHART_DIR)/templates | grep -vxF -e "$$(printf '%s\n' $(KAGENT_V1ALPHA2_TEMPLATES))"; then echo "FAIL: an app: kagent selector remains in the chart (above); on kagent API v2 no pod carries it"; exit 1; else echo "ok: no app: kagent selector left"; fi
	@echo "--> no tool-server egress: the kagent line's charts carry no kagent-tools subchart from 1.16.0"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(KAGENT_NETPOL) --set kagent.kagent-tools.enabled=true >$(VERIFY_TMP)/vkn-off.out 2>&1 || { cat $(VERIFY_TMP)/vkn-off.out; exit 1; }
	@if grep -q 'kagent-tools' $(VERIFY_TMP)/vkn-off.out; then echo "FAIL: tool-server egress renders"; grep -n 'kagent-tools' $(VERIFY_TMP)/vkn-off.out | head; exit 1; else echo "ok: no tool-server egress"; fi
	@for sub in kagent-tools kmcp; do \
		if $(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set components.kagent.enabled=true --set kagent.database.postgres.readWriteConnectionStringSecretRef.name=kagent-db --set substrate.postgres.readWriteConnectionStringSecretRef.name=substrate-db --set kagent.$$sub.enabled=true >$(VERIFY_TMP)/vkn-$$sub.out 2>&1; then echo "FAIL: the meta chart renders kagent.$$sub.enabled=true"; exit 1; fi; \
		grep -q "kagent.$$sub.enabled is true, but the platform does not run $$sub" $(VERIFY_TMP)/vkn-$$sub.out || { echo "FAIL: the meta chart fails kagent.$$sub.enabled=true for another reason"; cat $(VERIFY_TMP)/vkn-$$sub.out; exit 1; }; \
	done
	@echo "ok: the meta chart refuses kagent.kagent-tools.enabled and kagent.kmcp.enabled naming the key"
	@echo "--> the controller VPA's targetRef and containerName are the kagent chart's rendered controller Deployment's (network: gsoci.azurecr.io)"
	@python3 tests/verify-kagent-controller-vpa.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "--> a host model server among model-manager's backends: the egress gateway opens the address the ModelConfigs carry"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(KAGENT_NETPOL) >$(VERIFY_TMP)/vkn-mm-off.out 2>&1 || { cat $(VERIFY_TMP)/vkn-mm-off.out; exit 1; }
	@if grep -q 'host model server the actors dial' $(VERIFY_TMP)/vkn-mm-off.out; then echo "FAIL: host model server egress renders while model-manager is off"; exit 1; else echo "ok: inert while model-manager is off"; fi
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(KAGENT_MM) --set 'model-manager.backends[0]=ollama' --set 'model-manager.backends[1]=lmstudio' --set model-manager.lmstudio.endpoint=http://10.0.0.3:1234 >$(VERIFY_TMP)/vkn-mm-two.out 2>&1 || { cat $(VERIFY_TMP)/vkn-mm-two.out; exit 1; }
	@awk "/^  name: substrate-atenet-egress$$/,/^---/" $(VERIFY_TMP)/vkn-mm-two.out >$(VERIFY_TMP)/vkn-mm-two-pol.out
	@for pair in 10.0.0.1/32:11434 10.0.0.3/32:1234; do \
		addr=$${pair%%:*}; port=$${pair##*:}; \
		grep -A3 -e "- $$addr$$" $(VERIFY_TMP)/vkn-mm-two-pol.out | grep -q "port: \"$$port\"" || { echo "FAIL: the egress gateway does not open $$addr on $$port"; cat $(VERIFY_TMP)/vkn-mm-two-pol.out; exit 1; }; \
	done
	@echo "ok: every host backend opened for the actors"
	@echo "--> kserve alone among the backends: nothing to open on the host"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(KAGENT_MM) --set 'model-manager.backends[0]=kserve' --set modelManager.kserve.requireApi=false >$(VERIFY_TMP)/vkn-mm-kserve.out 2>&1 || { cat $(VERIFY_TMP)/vkn-mm-kserve.out; exit 1; }
	@if grep -q 'host model server the actors dial' $(VERIFY_TMP)/vkn-mm-kserve.out; then echo "FAIL: a host-model rule renders for a kserve-only backend list"; exit 1; else echo "ok: kserve alone renders no host-model rule"; fi
	@echo "--> the inference path follows agentHost, not the endpoint model-manager itself dials"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(KAGENT_MM) --set model-manager.ollama.agentHost=http://172.21.0.1:11434 >$(VERIFY_TMP)/vkn-mm-agenthost.out 2>&1 || { cat $(VERIFY_TMP)/vkn-mm-agenthost.out; exit 1; }
	@awk "/^  name: substrate-atenet-egress$$/,/^---/" $(VERIFY_TMP)/vkn-mm-agenthost.out >$(VERIFY_TMP)/vkn-mm-agenthost-pol.out
	@grep -q -- '- 172.21.0.1/32' $(VERIFY_TMP)/vkn-mm-agenthost-pol.out || { echo "FAIL: the egress gateway ignores model-manager.ollama.agentHost"; cat $(VERIFY_TMP)/vkn-mm-agenthost-pol.out; exit 1; }
	@if grep -q -- '- 10.0.0.1/32' $(VERIFY_TMP)/vkn-mm-agenthost-pol.out; then echo "FAIL: the egress gateway opens the management endpoint next to agentHost"; cat $(VERIFY_TMP)/vkn-mm-agenthost-pol.out; exit 1; fi
	@grep -q -- '- 10.0.0.1/32' $(VERIFY_TMP)/vkn-mm-agenthost.out || { echo "FAIL: model-manager's own policy lost the management endpoint"; exit 1; }
	@echo "ok: agentHost wins for the actors, the endpoint stays model-manager's"
	@echo "--> an agentHost without a scheme is refused by the chart, not parsed into an empty host"
	@if python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(KAGENT_MM) --set model-manager.ollama.agentHost=ollama.lan >$(VERIFY_TMP)/vkn-mm-noscheme.out 2>&1; then echo "FAIL: a scheme-less model-manager.ollama.agentHost rendered"; grep -n 'matchName' $(VERIFY_TMP)/vkn-mm-noscheme.out; exit 1; fi
	@grep -q 'model-manager.ollama.agentHost' $(VERIFY_TMP)/vkn-mm-noscheme.out || { echo "FAIL: wrong error for a scheme-less agentHost"; tail -3 $(VERIFY_TMP)/vkn-mm-noscheme.out; exit 1; }
	@if python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(KAGENT_MM) --set model-manager.ollama.agentHost=172.21.0.1:11434 >$(VERIFY_TMP)/vkn-mm-hostport.out 2>&1; then echo "FAIL: a host:port model-manager.ollama.agentHost rendered"; exit 1; fi
	@grep -q 'model-manager.ollama.agentHost' $(VERIFY_TMP)/vkn-mm-hostport.out || { echo "FAIL: wrong error for a host:port agentHost"; tail -3 $(VERIFY_TMP)/vkn-mm-hostport.out; exit 1; }
	@echo "ok: the agentHost guard matches the endpoint's"
	@echo "--> a host model server named by hostname takes the FQDN arm, and turns the DNS proxy on so the FQDN cache fills"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(KAGENT_MM) --set model-manager.ollama.endpoint=http://ollama.lan:11434 >$(VERIFY_TMP)/vkn-mm-fqdn.out 2>&1 || { cat $(VERIFY_TMP)/vkn-mm-fqdn.out; exit 1; }
	@awk "/^  name: substrate-atenet-egress$$/,/^---/" $(VERIFY_TMP)/vkn-mm-fqdn.out >$(VERIFY_TMP)/vkn-mm-fqdn-pol.out
	@grep -q 'matchName: ollama.lan$$' $(VERIFY_TMP)/vkn-mm-fqdn-pol.out || { echo "FAIL: no FQDN rule for a hostname endpoint"; cat $(VERIFY_TMP)/vkn-mm-fqdn-pol.out; exit 1; }
	@grep -A4 'matchName: ollama.lan$$' $(VERIFY_TMP)/vkn-mm-fqdn-pol.out | grep -q 'port: "11434"' || { echo "FAIL: the FQDN rule does not open the server's port"; cat $(VERIFY_TMP)/vkn-mm-fqdn-pol.out; exit 1; }
	@grep -q 'matchPattern: "\*"' $(VERIFY_TMP)/vkn-mm-fqdn-pol.out || { echo "FAIL: the FQDN arm renders without the DNS proxy rule that fills Cilium's FQDN cache — the name stays blocked"; cat $(VERIFY_TMP)/vkn-mm-fqdn-pol.out; exit 1; }
	@echo "ok: hostname endpoints, with the DNS proxy on"
	@echo "--> an IP-only backend list leaves the DNS rule plain: no L7 proxy on every actor lookup"
	@awk "/^  name: substrate-atenet-egress$$/,/^---/" $(VERIFY_TMP)/vkn-mm-two.out >$(VERIFY_TMP)/vkn-mm-two-dns.out
	@if grep -q 'matchPattern' $(VERIFY_TMP)/vkn-mm-two-dns.out; then echo "FAIL: the DNS proxy renders for IP-only host model servers"; cat $(VERIFY_TMP)/vkn-mm-two-dns.out; exit 1; fi
	@echo "ok: the DNS proxy renders only where a name needs it"
	@echo "--> kubernetes flavor: the egress gateway's NetworkPolicy opens a host model server named by IP, by ipBlock (giantswarm/agent-platform#1268)"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(KAGENT_MM) --set networkPolicy.flavor=kubernetes >$(VERIFY_TMP)/vkn-mm-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vkn-mm-k8s.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vkn-mm-k8s.out NetworkPolicy substrate-atenet-egress-egress | grep -A3 'host model server the actors dial, an IP endpoint' | grep -q 'cidr: .*/32' || { echo "FAIL: the kubernetes flavor's egress gateway policy does not open the host model server's address"; exit 1; }
	@echo "ok: kubernetes flavor opens the host model server by address"
	@echo "--> kubernetes flavor: renders, and has no kagent egress policy to extend"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(KAGENT_NETPOL) --set networkPolicy.flavor=kubernetes --set kagent.kagent-tools.enabled=true >$(VERIFY_TMP)/vkn-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vkn-k8s.out; exit 1; }
	@if grep -q 'kagent-tools' $(VERIFY_TMP)/vkn-k8s.out; then echo "FAIL: kubernetes flavor renders a tool-server rule it has no egress policy for"; exit 1; else echo "ok: kubernetes flavor untouched"; fi
	@echo "--> oauth2-proxy ingress: only the Gateway's Envoy pods by default; kagent.oauth2ProxyIngress.additionalPeers adds callers on the proxy port"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(KAGENT_NETPOL) --set 'kagent.oauth2-proxy.enabled=true' >$(VERIFY_TMP)/vkn-o2p-off.out 2>&1 || { cat $(VERIFY_TMP)/vkn-o2p-off.out; exit 1; }
	@awk "/^  name: agent-platform-connectivity-oauth2-proxy-ingress$$/,/^---/" $(VERIFY_TMP)/vkn-o2p-off.out >$(VERIFY_TMP)/vkn-o2p-off-pol.out
	@[ "$$(grep -c 'fromEndpoints:' $(VERIFY_TMP)/vkn-o2p-off-pol.out)" = "1" ] || { echo "FAIL: oauth2-proxy ingress admits more than the Envoy pods by default"; cat $(VERIFY_TMP)/vkn-o2p-off-pol.out; exit 1; }
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(KAGENT_NETPOL) --set 'kagent.oauth2-proxy.enabled=true' --set-json 'kagent.oauth2ProxyIngress.additionalPeers=[{"app":"teleport-kube-agent","io.kubernetes.pod.namespace":"kube-system"}]' >$(VERIFY_TMP)/vkn-o2p-on.out 2>&1 || { cat $(VERIFY_TMP)/vkn-o2p-on.out; exit 1; }
	@awk "/^  name: agent-platform-connectivity-oauth2-proxy-ingress$$/,/^---/" $(VERIFY_TMP)/vkn-o2p-on.out >$(VERIFY_TMP)/vkn-o2p-on-pol.out
	@[ "$$(grep -c 'fromEndpoints:' $(VERIFY_TMP)/vkn-o2p-on-pol.out)" = "2" ] || { echo "FAIL: additionalPeers did not add a peer to the oauth2-proxy ingress"; cat $(VERIFY_TMP)/vkn-o2p-on-pol.out; exit 1; }
	@grep -A1 'app: teleport-kube-agent' $(VERIFY_TMP)/vkn-o2p-on-pol.out | grep -q 'io.kubernetes.pod.namespace: kube-system' || { echo "FAIL: the extra peer's labels are not rendered verbatim"; cat $(VERIFY_TMP)/vkn-o2p-on-pol.out; exit 1; }
	@grep -A5 'app: teleport-kube-agent' $(VERIFY_TMP)/vkn-o2p-on-pol.out | grep -q 'port: "4180"' || { echo "FAIL: the extra peer is not limited to the proxy port"; cat $(VERIFY_TMP)/vkn-o2p-on-pol.out; exit 1; }
	@if grep -q 'teleport-kube-agent' $(VERIFY_TMP)/vkn-o2p-off.out; then echo "FAIL: a peer renders without being configured"; exit 1; fi
	@if python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(KAGENT_NETPOL) --set 'kagent.oauth2-proxy.enabled=true' --set-json 'kagent.oauth2ProxyIngress.additionalPeers=["teleport-kube-agent"]' >$(VERIFY_TMP)/vkn-o2p-bad.out 2>&1; then \
		echo "FAIL: a non-map oauth2-proxy peer was accepted"; exit 1; \
	elif ! grep -q 'additionalPeers: every item is a non-empty pod label map' $(VERIFY_TMP)/vkn-o2p-bad.out; then \
		echo "FAIL: the oauth2-proxy peer guard failed for the wrong reason"; cat $(VERIFY_TMP)/vkn-o2p-bad.out; exit 1; \
	else echo "ok: oauth2-proxy ingress peers"; fi
	@echo "--> oauth2-proxy off: no oauth2-proxy policy, peers ignored"
	@if python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(KAGENT_NETPOL) --set-json 'kagent.oauth2ProxyIngress.additionalPeers=[{"app":"teleport-kube-agent"}]' 2>&1 | grep -q 'teleport-kube-agent'; then echo "FAIL: oauth2-proxy peers render while oauth2-proxy is off"; exit 1; else echo "ok: inert while oauth2-proxy is off"; fi
	@echo "--> Substrate's bundled stores (#381): rustfs reachable from its consumers only, in both flavours, and no Postgres policy (the Substrate chart deploys none); none of it with an S3 store"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(KAGENT_NETPOL) --set substrate.rustfs.enabled=true >$(VERIFY_TMP)/vkn-stores.out 2>&1 || { cat $(VERIFY_TMP)/vkn-stores.out; exit 1; }
	@python3 tests/verify-substrate-store-netpol.py --cilium $(VERIFY_TMP)/vkn-stores.out
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(KAGENT_NETPOL) --set substrate.rustfs.enabled=true --set networkPolicy.flavor=kubernetes >$(VERIFY_TMP)/vkn-stores-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vkn-stores-k8s.out; exit 1; }
	@python3 tests/verify-substrate-store-netpol.py --kubernetes $(VERIFY_TMP)/vkn-stores-k8s.out
	@for flavor in cilium kubernetes; do \
		python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(VM) -f $(CONNECTIVITY_DIR)/ci/test-substrate-values.yaml --set networkPolicy.flavor=$$flavor >$(VERIFY_TMP)/vkn-stores-off.out 2>&1 || { cat $(VERIFY_TMP)/vkn-stores-off.out; exit 1; }; \
		python3 tests/verify-substrate-store-netpol.py --off $(VERIFY_TMP)/vkn-stores-off.out || exit 1; \
	done

	@python3 tests/verify_model_manager_endpoints.py "$(HELM)" template t $(CONNECTIVITY_DIR) $(KAGENT_MM)

# The kagent controller route in its fleet shape: agentgateway-muster with the
# agentgateway and kagent components on, the route on its default hostname, the
# issuer from global.identity, jwksEgress open (the JWT policy is on by default).
KAGENT_ROUTE := $(VM) --namespace agent-platform --set components.kagent.enabled=true --set kagent.namespaceOverride=kagent --set kagent.controllerRoute.enabled=true --set global.domain=ci.example.com --set global.identity.issuerUrl=https://dex.ci.example.com --set gateway.jwksEgress.enabled=true
# $(call kagent_route_doc,<kind>,<name>,<render file>,<out file>): one rendered object.
define kagent_route_doc
	@python3 -c 'import sys; docs=open("$(3)").read().split("\n---\n"); hit=[d for d in docs if "\nkind: $(1)\n" in d and "\n  name: $(2)\n" in d]; sys.exit("FAIL: $(1) $(2) missing from the render") if len(hit)!=1 else open("$(4)","w").write(hit[0].rstrip("\n")+"\n")'
endef

.PHONY: verify-kagent-route
verify-kagent-route: ## Assert the kagent controller route (4.0): a GRPCRoute matched by the kagent API v2 + A2A v1 services (one service-only match per service by default, one exact service/method match per listed RPC as the fallback) on both hops, no route on the controller's A2A HTTP paths (/agents/: outside A2A clients use klaus-gateway's A2A server), the bearer passthrough without a protocol pin, the JWT policy on by default in Strict mode with the identity transformation (x-user-id from the verified claim, x-agent-name and x-user-groups removed) and the claim requirement, the UI route's identity-header strip, the controller's network policy admission (data plane + UI only), the off switch, the Envoy timeout policy on the public hop, kagent's MCP server (the in-cluster /kagent/mcp HTTPRoute under a twin of the JWT policy, MCPServer kagent in the agent-platform tool group, named Kagent by its ui.giantswarm.io/display-name annotation, none with an empty kagent.controllerRoute.mcp.displayName, and described by spec.description, none with an empty kagent.controllerRoute.mcp.description, one over the CRD's 500 characters failing the render), and the guards.
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@echo "--> the default shape: GRPCRoutes on both hops, no REST route, no path prefix"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KAGENT_ROUTE) --set ingress.backendTrafficPolicy.enabled=true >$(VERIFY_TMP)/vkr.out 2>&1 || { cat $(VERIFY_TMP)/vkr.out; exit 1; }
	$(call kagent_route_doc,GRPCRoute,kagent-controller,$(VERIFY_TMP)/vkr.out,$(VERIFY_TMP)/vkr-inner.out)
	$(call kagent_route_doc,GRPCRoute,kagent-controller-public,$(VERIFY_TMP)/vkr.out,$(VERIFY_TMP)/vkr-public.out)
	@if grep -A3 '^kind: HTTPRoute$$' $(VERIFY_TMP)/vkr.out | grep -q 'name: kagent-controller'; then echo "FAIL: a kagent-controller HTTPRoute still renders (the REST /kagent route was retired)"; exit 1; fi
	@if grep -qE 'value: /kagent$$|pathPrefix|replacePrefixMatch: /$$' $(VERIFY_TMP)/vkr.out; then echo "FAIL: the render still carries a /kagent path prefix"; grep -nE 'value: /kagent$$|pathPrefix' $(VERIFY_TMP)/vkr.out | head; exit 1; fi
	@for svc in kagent.api.v1.AgentService kagent.api.v1.AgentTemplateService kagent.api.v1.HarnessService kagent.api.v1.ModelService kagent.api.v1.SessionService kagent.api.v1.SystemService lf.a2a.v1.A2AService grpc.health.v1.Health; do \
		for f in $(VERIFY_TMP)/vkr-inner.out $(VERIFY_TMP)/vkr-public.out; do \
			grep -B1 "^            service: $$svc$$" $$f | grep -q 'type: Exact' || { echo "FAIL: $$f has no exact match for $$svc"; exit 1; }; \
		done; \
	done
	@for f in $(VERIFY_TMP)/vkr-inner.out $(VERIFY_TMP)/vkr-public.out; do \
		[ "$$(grep -c '^    - matches:' $$f)" = "8" ] || { echo "FAIL: $$f does not carry one rule per service (the line's seven and grpc.health.v1.Health)"; grep -c '^    - matches:' $$f; exit 1; }; \
		[ "$$(grep -c '^            service: ' $$f)" = "8" ] || { echo "FAIL: $$f does not match exactly the line's seven services and grpc.health.v1.Health once each"; grep -c '^            service: ' $$f; exit 1; }; \
		if grep -q '^            method: ' $$f; then echo "FAIL: $$f lists methods by default — the default is one service-only match per service (agentgateway chart >= 2.1.1 translates it to the path prefix /<service>/)"; exit 1; fi; \
		grep -q '^            service: lf.a2a.v1.A2AService$$' $$f || { echo "FAIL: $$f does not route lf.a2a.v1.A2AService"; exit 1; }; \
	done
	@if grep -q '^  hostnames:' $(VERIFY_TMP)/vkr-inner.out; then echo "FAIL: the inner GRPCRoute is hostname-scoped (the in-cluster authority agentgateway.<ns>.svc.cluster.local:8080 would not match)"; exit 1; fi
	@grep -q 'kind: AgentgatewayBackend' $(VERIFY_TMP)/vkr-inner.out || { echo "FAIL: the inner GRPCRoute does not target the kagent AgentgatewayBackend"; exit 1; }
	@grep -q '"agentgateway.ci.example.com"' $(VERIFY_TMP)/vkr-public.out || { echo "FAIL: the public GRPCRoute does not derive its hostname from global.domain"; exit 1; }
	@grep -A2 'backendRefs:' $(VERIFY_TMP)/vkr-public.out | grep -q 'name: agentgateway' || { echo "FAIL: the public GRPCRoute does not forward to the agentgateway Service"; exit 1; }
	@grep -A2 'backendRefs:' $(VERIFY_TMP)/vkr-public.out | grep -q 'port: 8080' || { echo "FAIL: the public GRPCRoute does not forward to port 8080"; exit 1; }
	@echo "ok: GRPCRoutes"
	@echo "--> no route on the controller's A2A HTTP paths (/agents/)"
	@python3 tests/verify-kagent-a2a-route.py $(VERIFY_TMP)/vkr.out
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KAGENT_ROUTE) --set components.muster.enabled=true --set ingress.backendTrafficPolicy.enabled=true >$(VERIFY_TMP)/vkr-a2a-muster.out 2>&1 || { cat $(VERIFY_TMP)/vkr-a2a-muster.out; exit 1; }
	@python3 tests/verify-kagent-a2a-route.py $(VERIFY_TMP)/vkr-a2a-muster.out
	@echo "ok: no A2A HTTP routes"
	@echo "--> the controller backend: passthrough of the bearer, no protocol pin (h2c inferred for gRPC, HTTP/1.1 kept for gRPC-Web)"
	$(call kagent_route_doc,AgentgatewayBackend,kagent,$(VERIFY_TMP)/vkr.out,$(VERIFY_TMP)/vkr-backend.out)
	@grep -q 'passthrough: {}' $(VERIFY_TMP)/vkr-backend.out || { echo "FAIL: the kagent backend no longer passes the bearer through"; exit 1; }
	@if grep -qE '^ +version: HTTP' $(VERIFY_TMP)/vkr-backend.out; then echo "FAIL: the kagent backend pins a protocol version — pinned HTTP/2 sends gRPC-Web to the controller's native gRPC server (415); agentgateway infers h2c for gRPC and keeps HTTP/1.1 for gRPC-Web"; exit 1; fi
	@grep -q 'host: kagent-controller.kagent.svc.cluster.local' $(VERIFY_TMP)/vkr-backend.out || { echo "FAIL: the kagent backend does not target the controller Service in the kagent namespace"; exit 1; }
	@echo "ok: backend"
	@echo "--> the JWT policy: on by default, Strict, on the GRPCRoute, the identity transformation and the claim requirement"
	$(call kagent_route_doc,AgentgatewayPolicy,kagent-controller-jwt,$(VERIFY_TMP)/vkr.out,$(VERIFY_TMP)/vkr-jwt.out)
	$(call kagent_route_doc,AgentgatewayBackend,kagent-controller-jwks,$(VERIFY_TMP)/vkr.out,$(VERIFY_TMP)/vkr-jwks.out)
	@grep -A2 'targetRefs:' $(VERIFY_TMP)/vkr-jwt.out | grep -q 'kind: GRPCRoute' || { echo "FAIL: the JWT policy does not target the GRPCRoute"; exit 1; }
	@grep -A3 'targetRefs:' $(VERIFY_TMP)/vkr-jwt.out | grep -q 'name: kagent-controller$$' || { echo "FAIL: the JWT policy targets the wrong route"; exit 1; }
	@grep -q 'mode: Strict' $(VERIFY_TMP)/vkr-jwt.out || { echo "FAIL: the JWT policy is not Strict by default"; exit 1; }
	@grep -q 'issuer: "https://dex.ci.example.com"' $(VERIFY_TMP)/vkr-jwt.out || { echo "FAIL: the JWT issuer is not defaulted from global.identity.issuerUrl"; exit 1; }
	@grep -A4 '^        set:' $(VERIFY_TMP)/vkr-jwt.out | grep -q 'name: x-user-id' || { echo "FAIL: the transformation does not set x-user-id"; exit 1; }
	@grep -A4 '^        set:' $(VERIFY_TMP)/vkr-jwt.out | grep -q 'value: "jwt.email"' || { echo "FAIL: x-user-id is not set from the email claim (kagent.controller.auth.userIdClaim)"; exit 1; }
	@grep -A3 '^        remove:' $(VERIFY_TMP)/vkr-jwt.out | grep -q -- '- x-agent-name' || { echo "FAIL: the transformation does not remove x-agent-name (the controller's agent-call header)"; exit 1; }
	@grep -A3 '^        remove:' $(VERIFY_TMP)/vkr-jwt.out | grep -q -- '- x-user-groups' || { echo "FAIL: the transformation does not remove x-user-groups"; exit 1; }
	@if grep -A3 '^        remove:' $(VERIFY_TMP)/vkr-jwt.out | grep -q -- '- x-user-id'; then echo "FAIL: the policy removes x-user-id: agentgateway applies remove after set, which would strip the identity header it just set"; exit 1; fi
	@grep -q 'action: Require' $(VERIFY_TMP)/vkr-jwt.out || { echo "FAIL: the policy does not require the identity claim"; exit 1; }
	@grep -q -- '- "has(jwt.email)"' $(VERIFY_TMP)/vkr-jwt.out || { echo "FAIL: the claim requirement does not name the email claim"; exit 1; }
	@grep -q 'host: dex.giantswarm.svc.cluster.local' $(VERIFY_TMP)/vkr-jwks.out || { echo "FAIL: the JWKS backend does not default to the dex Service"; exit 1; }
	@if grep -q 'tls:' $(VERIFY_TMP)/vkr-jwks.out; then echo "FAIL: the JWKS backend originates TLS without jwks.tls.enabled"; exit 1; fi
	@echo "ok: JWT policy + identity transformation"
	@echo "--> kagent.controller.auth.userIdClaim drives both the header and the requirement; jwks.tls verifies against the named CA"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KAGENT_ROUTE) --set kagent.controller.auth.userIdClaim=sub --set kagent.controllerRoute.jwtAuthentication.jwks.tls.enabled=true --set kagent.controllerRoute.jwtAuthentication.jwks.tls.caSecretName=dex-ca >$(VERIFY_TMP)/vkr-sub.out 2>&1 || { cat $(VERIFY_TMP)/vkr-sub.out; exit 1; }
	@grep -q 'value: "jwt.sub"' $(VERIFY_TMP)/vkr-sub.out || { echo "FAIL: the transformation does not follow kagent.controller.auth.userIdClaim"; exit 1; }
	@grep -q -- '- "has(jwt.sub)"' $(VERIFY_TMP)/vkr-sub.out || { echo "FAIL: the claim requirement does not follow kagent.controller.auth.userIdClaim"; exit 1; }
	@grep -B1 -A3 'caCertificateRefs:' $(VERIFY_TMP)/vkr-sub.out | grep -q 'name: dex-ca' || { echo "FAIL: jwks.tls.caSecretName does not reach the JWKS backend"; exit 1; }
	@echo "ok: claim + JWKS TLS knobs"
	@echo "--> the public hop's Envoy timeout policy targets the public GRPCRoute; nothing of it in edge mode"
	$(call kagent_route_doc,BackendTrafficPolicy,kagent-controller-public,$(VERIFY_TMP)/vkr.out,$(VERIFY_TMP)/vkr-btp.out)
	@grep -A3 'targetRefs:' $(VERIFY_TMP)/vkr-btp.out | grep -q 'kind: GRPCRoute' || { echo "FAIL: the kagent BackendTrafficPolicy does not target the GRPCRoute"; exit 1; }
	@grep -q 'requestTimeout: "0s"' $(VERIFY_TMP)/vkr-btp.out || { echo "FAIL: the kagent BackendTrafficPolicy does not carry ingress.backendTrafficPolicy.timeout"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KAGENT_ROUTE) >$(VERIFY_TMP)/vkr-nobtp.out 2>&1 || { cat $(VERIFY_TMP)/vkr-nobtp.out; exit 1; }
	@if grep -A3 '^kind: BackendTrafficPolicy$$' $(VERIFY_TMP)/vkr-nobtp.out | grep -q 'kagent-controller-public'; then echo "FAIL: the kagent BackendTrafficPolicy renders with ingress.backendTrafficPolicy off"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(EDGE_VM) --set components.kagent.enabled=true --set kagent.controllerRoute.enabled=true --set gateway.jwksEgress.enabled=true --set global.identity.issuerUrl=https://dex.ci.example.com --set ingress.backendTrafficPolicy.enabled=true >$(VERIFY_TMP)/vkr-edge.out 2>&1 || { cat $(VERIFY_TMP)/vkr-edge.out; exit 1; }
	@if grep -A3 '^kind: BackendTrafficPolicy$$' $(VERIFY_TMP)/vkr-edge.out | grep -q 'kagent-controller-public'; then echo "FAIL: the Envoy BackendTrafficPolicy renders with the edge as data plane"; exit 1; fi
	@python3 tests/verify-kagent-edge-routes.py $(VERIFY_TMP)/vkr-edge.out
	@grep -A3 '^kind: AgentgatewayPolicy$$' $(VERIFY_TMP)/vkr-edge.out | grep -q 'name: kagent-controller-jwt' || { echo "FAIL: the JWT policy is missing in edge mode"; exit 1; }
	@python3 tests/verify-kagent-a2a-route.py --edge $(VERIFY_TMP)/vkr-edge.out
	@echo "ok: public-hop timeout policy + edge mode"
	@echo "--> every BackendTrafficPolicy targets its route locally: no targetRefs[].namespace (Envoy Gateway >= 1.1 declares none; a server-side apply refuses it, #377)"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KAGENT_ROUTE) --set ingress.backendTrafficPolicy.enabled=true --set kagent.uiRoute.enabled=true --set kagent.oauth2-proxy.enabled=false >$(VERIFY_TMP)/vkr-btps.out 2>&1 || { cat $(VERIFY_TMP)/vkr-btps.out; exit 1; }
	@python3 -c 'import re, sys; btps=[d for d in open("$(VERIFY_TMP)/vkr-btps.out").read().split("\n---\n") if "\nkind: BackendTrafficPolicy\n" in d]; bad=[re.search(r"\n  name: (\S+)", d).group(1) for d in btps if re.search(r"\n  targetRefs:\n(?:    .*\n)*?      namespace:", d + "\n")]; sys.exit("FAIL: %d BackendTrafficPolicies rendered, want 4 (agentgateway, muster, kagent-controller-public, the kagent UI)" % len(btps)) if len(btps) != 4 else sys.exit("FAIL: targetRefs[].namespace on " + ", ".join(bad)) if bad else None'
	@echo "ok: local targetRefs"
	@echo "--> the off switch: no policy, no JWKS backend, the route stays"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KAGENT_ROUTE) --set kagent.controllerRoute.jwtAuthentication.enabled=false --set gateway.jwksEgress.enabled=false >$(VERIFY_TMP)/vkr-off.out 2>&1 || { cat $(VERIFY_TMP)/vkr-off.out; exit 1; }
	@if grep -qE 'kagent-controller-jwt|kagent-controller-jwks|name: x-user-id' $(VERIFY_TMP)/vkr-off.out; then echo "FAIL: JWT objects render with jwtAuthentication.enabled=false"; exit 1; fi
	@grep -A3 '^kind: GRPCRoute$$' $(VERIFY_TMP)/vkr-off.out | grep -q '^  name: kagent-controller$$' || { echo "FAIL: the GRPCRoute is gone with the JWT policy off"; exit 1; }
	@python3 tests/verify-kagent-a2a-route.py --no-jwt $(VERIFY_TMP)/vkr-off.out
	@echo "ok: off switch"
	@echo "--> the UI route strips the identity header, with and without oauth2-proxy"
	@for proxy in true false; do \
		$(HELM) template t $(CONNECTIVITY_DIR) $(KAGENT_ROUTE) --set kagent.uiRoute.enabled=true --set kagent.oauth2-proxy.enabled=$$proxy >$(VERIFY_TMP)/vkr-ui-$$proxy.out 2>&1 || { cat $(VERIFY_TMP)/vkr-ui-$$proxy.out; exit 1; }; \
		python3 -c 'import sys; docs=open("$(VERIFY_TMP)/vkr-ui-'$$proxy'.out").read().split("\n---\n"); ui=[d for d in docs if "\nkind: HTTPRoute\n" in d and "\n  name: agent-platform-connectivity-ui\n" in d]; sys.exit("FAIL: the kagent UI HTTPRoute did not render") if len(ui)!=1 else None; r=ui[0]; sys.exit("FAIL: the UI route has no RequestHeaderModifier filter") if "type: RequestHeaderModifier" not in r else None; sys.exit("FAIL: the UI route does not remove x-user-id, x-agent-name and x-user-groups") if "remove:\n              - x-user-id\n              - x-agent-name\n              - x-user-groups" not in r else None; print("ok: UI route strips x-user-id, x-agent-name and x-user-groups (oauth2-proxy '$$proxy')")' || exit 1; \
	done
	@echo "--> network policy: the controller admits the data plane and the UI only, in both flavors"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KAGENT_ROUTE) --set networkPolicy.flavor=cilium --set muster.enabled=true >$(VERIFY_TMP)/vkr-np-cilium.out 2>&1 || { cat $(VERIFY_TMP)/vkr-np-cilium.out; exit 1; }
	$(call kagent_route_doc,CiliumNetworkPolicy,agent-platform-connectivity-kagent-from-agentgateway,$(VERIFY_TMP)/vkr-np-cilium.out,$(VERIFY_TMP)/vkr-np-cilium-ingress.out)
	@[ "$$(grep -c 'fromEndpoints:' $(VERIFY_TMP)/vkr-np-cilium-ingress.out)" = "1" ] || { echo "FAIL: the cilium controller ingress has more than one rule"; cat $(VERIFY_TMP)/vkr-np-cilium-ingress.out; exit 1; }
	@[ "$$(grep -c 'matchLabels:' $(VERIFY_TMP)/vkr-np-cilium-ingress.out)" = "3" ] || { echo "FAIL: the cilium controller ingress does not admit exactly the data plane and the UI (plus its own selector)"; cat $(VERIFY_TMP)/vkr-np-cilium-ingress.out; exit 1; }
	@grep -q 'gateway.networking.k8s.io/gateway-name: agentgateway' $(VERIFY_TMP)/vkr-np-cilium-ingress.out || { echo "FAIL: the cilium controller ingress does not admit the data plane"; exit 1; }
	@grep -q 'app.kubernetes.io/component: ui' $(VERIFY_TMP)/vkr-np-cilium-ingress.out || { echo "FAIL: the cilium controller ingress does not admit the UI"; exit 1; }
	@if grep -q '^            app: kagent$$' $(VERIFY_TMP)/vkr-np-cilium-ingress.out; then echo "FAIL: the cilium controller ingress still admits app: kagent pods"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KAGENT_ROUTE) --set networkPolicy.flavor=kubernetes >$(VERIFY_TMP)/vkr-np-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vkr-np-k8s.out; exit 1; }
	$(call kagent_route_doc,NetworkPolicy,agent-platform-connectivity-kagent-controller-ingress,$(VERIFY_TMP)/vkr-np-k8s.out,$(VERIFY_TMP)/vkr-np-k8s-ingress.out)
	@grep -q 'gateway.networking.k8s.io/gateway-name: agentgateway' $(VERIFY_TMP)/vkr-np-k8s-ingress.out || { echo "FAIL: the kubernetes controller ingress admits the whole release namespace instead of the data-plane pods"; exit 1; }
	@grep -q 'app.kubernetes.io/component: ui' $(VERIFY_TMP)/vkr-np-k8s-ingress.out || { echo "FAIL: the kubernetes controller ingress does not admit the UI"; exit 1; }
	@if grep -q '^              app: kagent$$' $(VERIFY_TMP)/vkr-np-k8s-ingress.out; then echo "FAIL: the kubernetes controller ingress still admits app: kagent pods"; exit 1; fi
	@echo "ok: controller ingress in both flavors"
	@echo "--> kagent's MCP server: an in-cluster HTTPRoute at /kagent/mcp rewritten to /mcp on the kagent backend, under a twin of the JWT policy, and MCPServer kagent in the agent-platform tool group with the forwarded token and its display name; off with the switch, muster or the route off"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KAGENT_ROUTE) --set components.muster.enabled=true --set 'kagent.controllerRoute.mcp.description=Probe: sessions' >$(VERIFY_TMP)/vkr-mcp.out 2>&1 || { cat $(VERIFY_TMP)/vkr-mcp.out; exit 1; }
	$(call kagent_route_doc,HTTPRoute,kagent-mcp,$(VERIFY_TMP)/vkr-mcp.out,$(VERIFY_TMP)/vkr-mcp-route.out)
	$(call kagent_route_doc,MCPServer,kagent,$(VERIFY_TMP)/vkr-mcp.out,$(VERIFY_TMP)/vkr-mcp-cr.out)
	$(call kagent_route_doc,AgentgatewayPolicy,kagent-mcp-jwt,$(VERIFY_TMP)/vkr-mcp.out,$(VERIFY_TMP)/vkr-mcp-jwt.out)
	$(call kagent_route_doc,AgentgatewayPolicy,kagent-controller-jwt,$(VERIFY_TMP)/vkr-mcp.out,$(VERIFY_TMP)/vkr-mcp-grpc-jwt.out)
	@for pattern in 'sectionName: http$$' 'value: /kagent/mcp$$' 'replacePrefixMatch: /mcp$$' 'kind: AgentgatewayBackend' '^        - name: kagent$$'; do \
		grep -q -- "$$pattern" $(VERIFY_TMP)/vkr-mcp-route.out || { echo "FAIL: the kagent-mcp HTTPRoute lacks $$pattern"; exit 1; }; \
	done
	@if grep -q '^  hostnames:' $(VERIFY_TMP)/vkr-mcp-route.out; then echo "FAIL: the kagent-mcp HTTPRoute is hostname-scoped (muster dials the agentgateway Service by its cluster-DNS name)"; exit 1; fi
	@for pattern in 'agent-platform.giantswarm.io/tool-group: agent-platform' 'muster.giantswarm.io/type: kagent' 'type: streamable-http' 'timeout: 300$$' 'url: http://agentgateway.agent-platform.svc.cluster.local:8080/kagent/mcp$$' 'type: oauth' 'forwardToken: true' '^    ui.giantswarm.io/display-name: "Kagent"$$' '^  description: "Probe: sessions"$$'; do \
		grep -q -- "$$pattern" $(VERIFY_TMP)/vkr-mcp-cr.out || { echo "FAIL: MCPServer kagent lacks $$pattern"; exit 1; }; \
	done
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KAGENT_ROUTE) --set components.muster.enabled=true --set kagent.controllerRoute.mcp.displayName= --set kagent.controllerRoute.mcp.description= >$(VERIFY_TMP)/vkr-mcp-noname.out 2>&1 || { cat $(VERIFY_TMP)/vkr-mcp-noname.out; exit 1; }
	$(call kagent_route_doc,MCPServer,kagent,$(VERIFY_TMP)/vkr-mcp-noname.out,$(VERIFY_TMP)/vkr-mcp-noname-cr.out)
	@if grep -q '^  annotations:' $(VERIFY_TMP)/vkr-mcp-noname-cr.out; then echo "FAIL: MCPServer kagent carries annotations with an empty kagent.controllerRoute.mcp.displayName"; exit 1; fi
	@if grep -q '^  description:' $(VERIFY_TMP)/vkr-mcp-noname-cr.out; then echo "FAIL: MCPServer kagent carries spec.description with an empty kagent.controllerRoute.mcp.description"; exit 1; fi
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(KAGENT_ROUTE) --set components.muster.enabled=true --set "kagent.controllerRoute.mcp.description=$$(printf '%0501d' 0)" >$(VERIFY_TMP)/vkr-mcp-longdesc.out 2>&1; then echo "FAIL: a 501-character kagent.controllerRoute.mcp.description rendered (the MCPServer CRD caps it at 500)"; exit 1; fi
	@grep -q 'kagent.controllerRoute.mcp.description: 501 characters, want at most 500' $(VERIFY_TMP)/vkr-mcp-longdesc.out || { echo "FAIL: a 501-character description failed for the wrong reason"; cat $(VERIFY_TMP)/vkr-mcp-longdesc.out; exit 1; }
	@grep -A3 'targetRefs:' $(VERIFY_TMP)/vkr-mcp-jwt.out | grep -q 'kind: HTTPRoute' && grep -A3 'targetRefs:' $(VERIFY_TMP)/vkr-mcp-jwt.out | grep -q 'name: kagent-mcp$$' || { echo "FAIL: kagent-mcp-jwt does not target the kagent-mcp HTTPRoute"; exit 1; }
	@[ "$$(grep -c '^    - group: ' $(VERIFY_TMP)/vkr-mcp-grpc-jwt.out)" = "1" ] || { echo "FAIL: kagent-controller-jwt targets more than the GRPCRoute (the CRD takes one kind of target per policy)"; exit 1; }
	@sed -n '/^  traffic:/,$$p' $(VERIFY_TMP)/vkr-mcp-jwt.out >$(VERIFY_TMP)/vkr-mcp-jwt-traffic.out; sed -n '/^  traffic:/,$$p' $(VERIFY_TMP)/vkr-mcp-grpc-jwt.out >$(VERIFY_TMP)/vkr-mcp-grpc-jwt-traffic.out
	@cmp -s $(VERIFY_TMP)/vkr-mcp-jwt-traffic.out $(VERIFY_TMP)/vkr-mcp-grpc-jwt-traffic.out || { echo "FAIL: kagent-mcp-jwt's traffic block differs from kagent-controller-jwt's"; diff $(VERIFY_TMP)/vkr-mcp-jwt-traffic.out $(VERIFY_TMP)/vkr-mcp-grpc-jwt-traffic.out; exit 1; }
	@for off in 'kagent.controllerRoute.mcp.enabled=false' 'components.muster.enabled=false' 'kagent.controllerRoute.enabled=false'; do \
		$(HELM) template t $(CONNECTIVITY_DIR) $(KAGENT_ROUTE) --set components.muster.enabled=true --set "$$off" >$(VERIFY_TMP)/vkr-mcp-off.out 2>&1 || { cat $(VERIFY_TMP)/vkr-mcp-off.out; exit 1; }; \
		if grep -qE 'name: kagent-mcp(-jwt)?$$' $(VERIFY_TMP)/vkr-mcp-off.out || grep -A3 '^kind: MCPServer$$' $(VERIFY_TMP)/vkr-mcp-off.out | grep -q '^  name: kagent$$'; then echo "FAIL: the kagent MCP route or CR renders with $$off"; exit 1; fi; \
	done
	$(call managers_must_fail,a pathPrefix under /mcp fails,$(KAGENT_ROUTE) --set components.muster.enabled=true --set kagent.controllerRoute.mcp.pathPrefix=/mcp/kagent,outside /mcp)
	$(call managers_must_fail,a timeout past the CRD maximum fails,$(KAGENT_ROUTE) --set components.muster.enabled=true --set kagent.controllerRoute.mcp.timeout=301,want seconds from 1 to 300)
	$(call managers_must_fail,a relative pathPrefix fails,$(KAGENT_ROUTE) --set components.muster.enabled=true --set kagent.controllerRoute.mcp.pathPrefix=kagent,want an absolute path)
	@echo "ok: kagent MCP server"
	@echo "--> the guards"
	$(call managers_must_fail,a stale pathPrefix fails the render,$(KAGENT_ROUTE) --set kagent.controllerRoute.pathPrefix=/kagent,pathPrefix was retired with 4.0)
	$(call managers_must_fail,the JWT policy needs jwksEgress,$(KAGENT_ROUTE) --set gateway.jwksEgress.enabled=false,gateway.jwksEgress.enabled is false)
	$(call managers_must_fail,the JWT policy needs an issuer,$(KAGENT_ROUTE) --set global.identity.issuerUrl=,needs the login issuer)
	$(call managers_must_fail,the identity claim is a plain claim name,$(KAGENT_ROUTE) --set kagent.controller.auth.userIdClaim=x-claim,is not a plain claim name)
	$(call managers_must_fail,an empty service map fails,$(KAGENT_ROUTE) --set kagent.controllerRoute.grpc.services=null,grpc.services is empty)
	@echo "--> a service with RPCs listed renders one exact service/method match per RPC (the shape an agentgateway chart < 2.1.1 needs); the other services stay service-only"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KAGENT_ROUTE) --set-json 'kagent.controllerRoute.grpc.services={"kagent.api.v1.SystemService":["GetVersion","GetCurrentUser"]}' >$(VERIFY_TMP)/vkr-extra.out 2>&1 || { cat $(VERIFY_TMP)/vkr-extra.out; exit 1; }
	@[ "$$(grep -c 'method: GetCurrentUser' $(VERIFY_TMP)/vkr-extra.out)" = "2" ] || { echo "FAIL: a listed RPC does not reach both GRPCRoutes"; exit 1; }
	@[ "$$(grep -c '^            service: kagent.api.v1.SystemService$$' $(VERIFY_TMP)/vkr-extra.out)" = "4" ] || { echo "FAIL: the listed service does not render one match per RPC on both routes"; grep -c '^            service: kagent.api.v1.SystemService$$' $(VERIFY_TMP)/vkr-extra.out; exit 1; }
	@[ "$$(grep -c '^            service: ' $(VERIFY_TMP)/vkr-extra.out)" = "18" ] || { echo "FAIL: the other services' and the Health service-only matches did not survive a one-service override"; grep -c '^            service: ' $(VERIFY_TMP)/vkr-extra.out; exit 1; }
	@[ "$$(grep -c '^            method: ' $(VERIFY_TMP)/vkr-extra.out)" = "4" ] || { echo "FAIL: methods rendered for a service without a list"; exit 1; }
	@echo "ok: the RPC list is the per-service fallback (the map merges, a list replaces)"
	@echo "--> every connectivity CI values file renders"
	@for f in $(CONNECTIVITY_DIR)/ci/*.yaml; do \
		$(HELM) template t $(CONNECTIVITY_DIR) --namespace agent-platform -f $$f >$(VERIFY_TMP)/vkr-ci.out 2>&1 || { echo "FAIL: $$f does not render"; cat $(VERIFY_TMP)/vkr-ci.out | tail -5; exit 1; }; \
	done
	@echo "ok: CI values"
	@echo "All kagent controller route behaviors verified."

.PHONY: verify-kagent-discovery
verify-kagent-discovery: ## Assert the platform renders no RemoteMCPServer for muster (the Generic agent chart 1.x renders one per agent, with the toolset header and the discovery opt-out label), nothing it renders for muster carries a static header, the operator-defined kagent.remoteMcpServers are api.kagent.dev/v1alpha3 in the kagent namespace (tokenSecret = a Secret-sourced Authorization header, no opt-out label).
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@echo "--> kagent + muster on (OAuth on, the default) with operator extras: no RemoteMCPServer for muster; every RemoteMCPServer api.kagent.dev/v1alpha3 in the kagent namespace"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KAGENT_NETPOL) --set-json 'kagent.remoteMcpServers=[{"name":"external","url":"https://external.example/mcp","tokenSecret":"external-token"},{"name":"open","url":"http://open.tools.svc:8080/mcp"}]' >$(VERIFY_TMP)/vkd-on.out 2>&1 || { cat $(VERIFY_TMP)/vkd-on.out; exit 1; }
	@awk 'BEGIN{RS="\n---\n"} /\nkind: RemoteMCPServer\n/' $(VERIFY_TMP)/vkd-on.out >$(VERIFY_TMP)/vkd-on-rms.out
	@[ "$$(grep -c '^kind: RemoteMCPServer$$' $(VERIFY_TMP)/vkd-on.out)" = "2" ] || { echo "FAIL: expected the two operator RemoteMCPServers and nothing else, got $$(grep -c '^kind: RemoteMCPServer$$' $(VERIFY_TMP)/vkd-on.out)"; grep -n -A3 '^kind: RemoteMCPServer$$' $(VERIFY_TMP)/vkd-on.out; exit 1; }
	@if grep -qE '^  name: "?muster"?$$' $(VERIFY_TMP)/vkd-on-rms.out; then echo "FAIL: a RemoteMCPServer named muster is back — the Generic agent chart 1.x renders one per agent (docs/authentication.md, tool discovery)"; exit 1; fi
	@if grep -q 'svc.cluster.local:8090/mcp' $(VERIFY_TMP)/vkd-on-rms.out; then echo "FAIL: a RemoteMCPServer of the platform's own targets muster — the per-agent carrier is the agent chart's; a static header here would override the propagated caller token in every agent"; exit 1; fi
	@if grep -q 'allowedNamespaces' $(VERIFY_TMP)/vkd-on-rms.out; then echo "FAIL: allowedNamespaces is back on a RemoteMCPServer (the v1alpha2 cross-namespace grant; an Agent binds a same-namespace server only)"; exit 1; fi
	@[ "$$(grep -c '^apiVersion: api.kagent.dev/v1alpha3$$' $(VERIFY_TMP)/vkd-on-rms.out)" = "2" ] || { echo "FAIL: a RemoteMCPServer is not api.kagent.dev/v1alpha3"; grep -n apiVersion $(VERIFY_TMP)/vkd-on-rms.out; exit 1; }
	@[ "$$(grep -c '^  namespace: kagent$$' $(VERIFY_TMP)/vkd-on-rms.out)" = "2" ] || { echo "FAIL: a RemoteMCPServer is not in the kagent namespace, where the Agents that bind it live"; exit 1; }
	@if grep -q 'kagent.dev/v1alpha2' $(VERIFY_TMP)/vkd-on.out; then echo "FAIL: a kagent.dev/v1alpha2 object renders"; grep -n 'v1alpha2' $(VERIFY_TMP)/vkd-on.out; exit 1; fi
	@if grep -q 'kagent.dev/discovery' $(VERIFY_TMP)/vkd-on-rms.out; then echo "FAIL: the discovery opt-out label leaked onto an operator-defined RemoteMCPServer (the Generic agent chart sets it on the per-agent carrier)"; exit 1; fi
	@echo "ok: no muster server, v1alpha3 in the kagent namespace, no allowedNamespaces, no v1alpha2, no opt-out label on the extras"
	@echo "--> tokenSecret renders a Secret-sourced Authorization header in the v1alpha3 shape; without it no headersFrom"
	@awk 'BEGIN{RS="\n---\n"} /\nkind: RemoteMCPServer\n/ && /\n  name: "external"\n/' $(VERIFY_TMP)/vkd-on.out >$(VERIFY_TMP)/vkd-on-external.out
	@grep -q '^  name: "external"$$' $(VERIFY_TMP)/vkd-on-external.out || { echo "FAIL: the operator-defined RemoteMCPServer external did not render"; exit 1; }
	@for pattern in '^  headersFrom:$$' '^  - name: Authorization$$' '^    valueFrom:$$' '^      type: Secret$$' '^      name: "external-token"$$' '^      key: token$$'; do \
		grep -q -- "$$pattern" $(VERIFY_TMP)/vkd-on-external.out || { echo "FAIL: tokenSecret no longer renders headersFrom {name: Authorization, valueFrom: {type: Secret, name, key: token}} — missing $$pattern"; cat $(VERIFY_TMP)/vkd-on-external.out; exit 1; }; \
	done
	@if grep -q '^    value:' $(VERIFY_TMP)/vkd-on-external.out; then echo "FAIL: the Authorization header carries an inline value next to valueFrom (the CRD takes exactly one)"; exit 1; fi
	@awk 'BEGIN{RS="\n---\n"} /\nkind: RemoteMCPServer\n/ && /\n  name: "open"\n/' $(VERIFY_TMP)/vkd-on.out >$(VERIFY_TMP)/vkd-on-open.out
	@grep -q '^  name: "open"$$' $(VERIFY_TMP)/vkd-on-open.out || { echo "FAIL: the operator-defined RemoteMCPServer open did not render"; exit 1; }
	@if grep -q 'headersFrom' $(VERIFY_TMP)/vkd-on-open.out; then echo "FAIL: an operator-defined RemoteMCPServer without tokenSecret carries headersFrom"; cat $(VERIFY_TMP)/vkd-on-open.out; exit 1; fi
	@grep -q '^  description: "open MCP server"$$' $(VERIFY_TMP)/vkd-on-open.out || { echo "FAIL: the default description (required by the v1alpha3 CRD) is gone"; exit 1; }
	@echo "ok: operator extras"
	@echo "--> muster OAuth off, no extras: still no RemoteMCPServer of the platform's own"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KAGENT_NETPOL) --set muster.muster.oauth.server.enabled=false >$(VERIFY_TMP)/vkd-off.out 2>&1 || { cat $(VERIFY_TMP)/vkd-off.out; exit 1; }
	@if grep -q '^kind: RemoteMCPServer$$' $(VERIFY_TMP)/vkd-off.out; then echo "FAIL: a RemoteMCPServer renders with no kagent.remoteMcpServers (the shared muster server is retired)"; exit 1; else echo "ok: nothing without extras"; fi
	@echo "--> kagent off: no RemoteMCPServer at all, extras included"
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set-json 'kagent.remoteMcpServers=[{"name":"external","url":"https://external.example/mcp"}]' 2>&1 | grep -q 'kind: RemoteMCPServer'; then echo "FAIL: a RemoteMCPServer renders while kagent is off"; exit 1; else echo "ok: inert while kagent is off"; fi
	@echo "kagent tool-discovery invariants verified."

.PHONY: verify-model-catalog
verify-model-catalog: ## Assert llmRouting.modelCatalog is an overlay of what the pinned gateway lacks (giantswarm/giantswarm#37975): no provider/model in it is priced by the built-in catalog of the data plane's release (catalog/model-catalog.json of giantswarm/agentgateway-upstream at v<agentgateway.proxy.image.tag>), the gateway tags of both charts agree, and both charts carry the same overlay. A gateway bump that starts pricing an overlay model fails here until the entry is dropped. Network: raw.githubusercontent.com (MODEL_CATALOG_FILE for offline). Needs PyYAML.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 tests/verify-model-catalog.py $(CHART_DIR) $(CONNECTIVITY_DIR)

.PHONY: verify-kagent-crds
verify-kagent-crds: ## Assert every api.kagent.dev object the connectivity chart renders (the RemoteMCPServer catalog, the Harness) validates against the kagent line's CRDs at the pinned release — api.kagent.dev/v1alpha3, every field known to the CRD, the CEL rules the shapes can trip — that the LLM routing policies write a ModelConfig's baseUrl under the block the CRD gives one to, for exactly the providers whose block has one, that the pinned AgentTemplate CRD serves the private repositories' per-source skills[]/plugins[].source.git.credentialRef, and no render of the chart carries kagent.dev/v1alpha2 — at the floor of components.kagent-crds.versionRange (tests/verify-kagent-crds.py; needs PyYAML).
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@python3 tests/verify-kagent-crds.py $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-kagent-database
verify-kagent-database: ## Assert kagent always has a database (agent-platform.validateKagentDatabase): the kagent chart deploys no PostgreSQL, so kagent on without the platform's CloudNativePG database (postgres.enabled with postgres.databases.kagent-v2) or an own readWriteConnectionStringSecretRef fails the render naming CloudNativePG as the supported shape; the platform's database forwards its derived Secret to both logins and its user to both roles, an own reference or role stands per login, a reference set to null is derived; kagent off is admitted.
	@echo "====> $@ ($(CHART_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@python3 tests/verify-kagent-database.py $(CHART_DIR)
	@echo "ok: $@"

.PHONY: verify-llm-routing-modelconfigs
verify-llm-routing-modelconfigs: ## Assert the ModelConfig reconcile of llmRouting (giantswarm/agent-platform#1057): the modelconfig-llm-routing policies mark the baseUrl they write; the post-install/post-upgrade hook <release>-llm-routing-modelconfigs renders on and off wherever the policies would, with get, list and patch on modelconfigs for the hook identity; run against a stub kubectl, off removes a marked baseUrl and an unmarked listener URL on an object Helm does not manage and keeps every other baseUrl, on marks the chart's listener URLs, unroutes a provider no longer served and routes nothing new, a second run changes nothing, and without the ModelConfig API it exits 0; with agentPlatformOrganizations.enabled it reconciles the ModelConfigs of the kagent namespace and of the platform public namespace public-agents, each in its own namespace (giantswarm/giantswarm#39639), and of the kagent namespace alone without; on, a marked listener URL the listener no longer has moves to the current one; with agentPlatformOrganizations.enabled the hook identity lists namespaces and the hook moves the chart's stale listener URL in every organization namespace (selected by agent-platform.giantswarm.io/organization) and takes no baseUrl off there.
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@command -v jq >/dev/null || { echo "FAIL: jq is not installed; the hook script runs it"; exit 1; }
	@python3 tests/verify-llm-routing-modelconfigs.py $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-kagent-harness
verify-llm-rate-limit: ## Assert the LLM endpoint's rate limits (giantswarm/giantswarm#38004): llmRouting.rateLimits empty renders no policy; entries render one <name>-llm-rate-limit AgentgatewayPolicy on the data-plane Gateway's LLM listener (sectionName) with traffic.rateLimit.local as written, a key through tpl (the per-agent key behind the Substrate egress predicate); llmRouting.external.rateLimits renders <name>-llm-external-rate-limit on the external HTTPRoute alone, none with the endpoint off; llmRouting off renders neither; the schema refuses both or neither of tokens and requests, a zero, an unknown unit, an empty key and an unknown field; the entry schema's fields are those of agentgateway.dev_agentgatewaypolicies at the floor of components.agentgateway.versionRange, and both policies validate against that CRD; the meta chart forwards both lists as written. Network: gsoci.azurecr.io.
	@echo "====> $@ ($(CONNECTIVITY_DIR) + $(CHART_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@python3 tests/verify-llm-rate-limit.py $(CONNECTIVITY_DIR) $(CHART_DIR)
	@echo "ok: $@"

verify-kagent-harness: ## Assert the Harnesses of the 2.0 shape: the connectivity chart renders none by default and the BYO omp entry of kagent.harnesses as a byo Harness (image, command, display name, snapshot location); the meta chart writes the kagent release's harnesses map (the platform Harness kagent with its compaction, git's inert helper and the mirrors, the snapshot location; the claude and codex built-ins from kagent.harnesses, claude without nonessential traffic), config.telemetry following the exporters with the 0.5s timeout, no null; with workspaces the forge CLI defaults reach every Harness and explicit values override them; agent-manager.harness.egress has an entry for every coding Harness.
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@python3 tests/verify-kagent-harness.py $(CONNECTIVITY_DIR) $(CHART_DIR)
	@echo "ok: $@"

.PHONY: verify-workerpool
verify-workerpool: ## Assert the Substrate WorkerPool reaches the cluster as written and is guarded (giantswarm/agent-platform#457, #472): the meta chart forwards kagent.substrateWorkerPool.template to the kagent release verbatim — the architecture alone by default, an installation's vendor + CPU generation pin as set, every nodeSelector value a string, the karpenter.sh/do-not-disrupt annotation and the karpenter.sh/capacity-type selector as set — and the kagent chart the range resolves to renders it unchanged into the one WorkerPool's spec.template; a nodeSelector value that is not a string, a topologySpreadConstraints / podAntiAffinity value while the pinned Substrate range's floor is below the release that carries the fields (agent-platform.substrate.workerPoolSpreadFloor: 1.0.0) and any other key WorkerPool.spec.template does not have fail the render naming the key; the worker PodDisruptionBudget (kagent.substrateWorkerPool.podDisruptionBudget) renders from the connectivity chart of the working tree in the kagent namespace with the pool's ate.dev/worker-pool selector and maxUnavailable: 1, is gone with enabled: false and never reaches the kagent release. Network: gsoci.azurecr.io; needs PyYAML.
	@echo "====> $@ ($(CHART_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@python3 tests/verify-workerpool.py $(CHART_DIR)
	@echo "ok: $@"

.PHONY: verify-worker-image
verify-worker-image: ## Assert the Substrate worker image follows the chart's own Substrate pin (giantswarm/agent-platform#466): the kagent release carries substrateWorkerPool.workerImage = <substrate.image.registry>/ateworker-gvisor:<floor of components.substrate.versionRange> — derived over the forwarded block, never the kagent build's stamp — so the worker and the atelet are one Substrate release whatever kagent build the kagent range admits (the 4.15.2 shape — the Substrate range a minor behind — forwards that minor's worker); a mirror's substrate.image.registry moves it; an own workerImage stands while its tag is the pinned release and fails the render otherwise; an exact pin derives that version; a Substrate range that does not confine one runtime contract (no floor, a ceiling past the next minor or at the next patch, the former -gs.N shape, ~, ^, <=) fails the render naming the range; the kagent chart the range resolves to renders the one WorkerPool with the derived image and was published against the pinned release's X.Y.Z (its Chart.yaml substrate dependency, or the tag of the worker image the line stamps); the substrate release carries no ateController.gvisorWorker and an own followRelease fails the render (the WorkerPool's spec.workerImage is what the workers run). Network: gsoci.azurecr.io; needs PyYAML.
	@echo "====> $@ ($(CHART_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@python3 tests/verify-worker-image.py $(CHART_DIR)
	@echo "ok: $@"

.PHONY: verify-manager-oauth-settings
verify-manager-oauth-settings: ## Assert the five managers and workspace-manager disable the obsolete Dex private-URL opt-in in both chart defaults (the five in their rendered HelmReleases too) and the mcp-kubernetes block does not set it, preserving the separate forwarded-token JWKS policy.
	@python3 tests/verify-manager-identity.py --oauth-settings-only $(CHART_DIR) $(CONNECTIVITY_DIR) $(VM)

.PHONY: verify-managers
verify-managers: ## Assert the model-manager / agent-manager wiring (routes and agent-manager's route request timeout between its save limit and the portal's wait, JWT policies, network policies in both flavors) and its guards, the managers' OAuth inputs (skill-manager's included) derived from muster's login (giantswarm/agent-platform#484), and their metrics ports: model-manager from alloy-metrics in kube-system, agent-manager and cluster-manager from the cluster entity, never the API port, in both flavors, with their ServiceMonitors on in the meta render and carrying the tenant label (giantswarm/giantswarm#36711).
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@echo "--> both components off render nothing of theirs (agent-manager is off by default; model-manager is on since giantswarm/agent-platform#329)"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(VM) --set components.kagent.enabled=true --set components.model-manager.enabled=false >$(VERIFY_TMP)/vmg-off.out 2>&1 || { cat $(VERIFY_TMP)/vmg-off.out; exit 1; }
	@# The published ServingPreset ConfigMaps (giantswarm/agent-platform#847) render with the managers off and name model-manager in their prose: catalog, not wiring.
	@$(GOLDEN_DROP) $(VERIFY_TMP)/vmg-off.out ""
	@if grep -vE '^\s+"' $(VERIFY_TMP)/vmg-off.out | grep -qE 'model-manager|agent-manager'; then echo "FAIL: model-manager / agent-manager objects render while the components are off (the boards' JSON payloads, which name the managers in prose, are not objects and are skipped)"; grep -vE '^\s+"' $(VERIFY_TMP)/vmg-off.out | grep -nE 'model-manager|agent-manager' | head; exit 1; else echo "ok: inert while off"; fi
	@echo "--> the default (giantswarm/agent-platform#329): model-manager on with no backend — its policies render without a model-server or Hub egress, no endpoint is required"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_MIN) >$(VERIFY_TMP)/vmg-default.out 2>&1 || { cat $(VERIFY_TMP)/vmg-default.out; exit 1; }
	@for n in model-manager agent-platform-connectivity-model-manager-ingress agent-platform-connectivity-model-manager-egress agent-platform-connectivity-muster-to-model-manager; do \
		grep -A3 '^kind: CiliumNetworkPolicy$$' $(VERIFY_TMP)/vmg-default.out | grep -q "^  name: $$n$$" || { echo "FAIL: CiliumNetworkPolicy $$n missing from the default render"; exit 1; }; \
	done
	@awk '/^  name: model-manager$$/,/^---/' $(VERIFY_TMP)/vmg-default.out >$(VERIFY_TMP)/vmg-default-egress.out
	@if grep -qE 'huggingface.co|/32' $(VERIFY_TMP)/vmg-default-egress.out; then echo "FAIL: the default model-manager egress opens a model server or the Hub without a static backend"; cat $(VERIFY_TMP)/vmg-default-egress.out; exit 1; fi
	@grep -q 'matchName: dex.ci.example.com' $(VERIFY_TMP)/vmg-default-egress.out || { echo "FAIL: the default model-manager egress lost the identity provider"; exit 1; }
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_MIN) --set networkPolicy.flavor=kubernetes >$(VERIFY_TMP)/vmg-default-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vmg-default-k8s.out; exit 1; }
	@grep -A3 '^kind: NetworkPolicy$$' $(VERIFY_TMP)/vmg-default-k8s.out | grep -q '^  name: model-manager$$' || { echo "FAIL: kubernetes flavor: the default model-manager egress policy is missing"; exit 1; }
	@if grep -q 'cidr: 10.0.0.1/32' $(VERIFY_TMP)/vmg-default-k8s.out; then echo "FAIL: kubernetes flavor: a model-server address renders without a static backend"; exit 1; fi
	@echo "ok: default shape, zero backends"
	@echo "--> the one-backend form and the one-element backends list render alike (the old default, backend: ollama, is now a static choice)"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) >$(VERIFY_TMP)/vmg-one-form.out 2>&1 || { cat $(VERIFY_TMP)/vmg-one-form.out; exit 1; }
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set model-manager.backend= --set 'model-manager.backends[0]=ollama' >$(VERIFY_TMP)/vmg-list-form.out 2>&1 || { cat $(VERIFY_TMP)/vmg-list-form.out; exit 1; }
	@grep -q '10.0.0.1/32' $(VERIFY_TMP)/vmg-one-form.out || { echo "FAIL: backend: ollama does not open the Ollama endpoint"; exit 1; }
	@grep -q '10.0.0.1/32' $(VERIFY_TMP)/vmg-list-form.out || { echo "FAIL: backends: [ollama] does not open the Ollama endpoint"; exit 1; }
	@echo "ok: static forms"
	@echo "--> cilium: agent-manager's route and JWT policy, the network policies of both components"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) $(MANAGERS_ROUTES) >$(VERIFY_TMP)/vmg-cilium.out 2>&1 || { cat $(VERIFY_TMP)/vmg-cilium.out; exit 1; }
	@for obj in "AgentgatewayBackend agent-manager" "AgentgatewayBackend agent-manager-jwks" "HTTPRoute agent-manager" "HTTPRoute agent-manager-public" "AgentgatewayPolicy agent-manager-jwt" \
		"CiliumNetworkPolicy agent-platform-connectivity-dataplane-to-agent-manager"; do \
		kind=$${obj% *}; n=$${obj#* }; \
		grep -A3 "^kind: $$kind$$" $(VERIFY_TMP)/vmg-cilium.out | grep -q "^  name: $$n$$" || { echo "FAIL: $$kind $$n missing from the cilium render"; exit 1; }; \
	done
	@for name in model-manager agent-manager; do \
		policies="model-manager"; [ "$$name" = model-manager ] || policies="agent-platform-connectivity-$$name-ingress agent-platform-connectivity-$$name-egress agent-platform-connectivity-muster-to-$$name"; \
		for n in $$policies; do \
			grep -A3 "^kind: CiliumNetworkPolicy$$" $(VERIFY_TMP)/vmg-cilium.out | grep -q "^  name: $$n$$" || { echo "FAIL: CiliumNetworkPolicy agent-platform-connectivity-$$n missing from the cilium render"; exit 1; }; \
		done; \
	done
	@echo "ok: all objects present"
	@echo "--> model-manager has no route: no HTTPRoute, AgentgatewayBackend or AgentgatewayPolicy of its own and no data-plane leg (giantswarm/agent-platform#271)"
	@if awk '/^kind: (HTTPRoute|AgentgatewayBackend|AgentgatewayPolicy)$$/{k=1;next} k&&/^  name: model-manager/{print;exit} /^---/{k=0}' $(VERIFY_TMP)/vmg-cilium.out | grep -q .; then echo "FAIL: an agentgateway object named model-manager* renders"; exit 1; fi
	@if grep -q 'dataplane-to-model-manager' $(VERIFY_TMP)/vmg-cilium.out; then echo "FAIL: the data-plane egress to model-manager renders"; exit 1; fi
	@echo "ok: no model-manager route"
	@grep -q 'replacePrefixMatch: /' $(VERIFY_TMP)/vmg-cilium.out || { echo "FAIL: the inner route does not strip the path prefix"; exit 1; }
	@grep -q 'value: /agent-manager' $(VERIFY_TMP)/vmg-cilium.out || { echo "FAIL: agent-manager path prefix missing"; exit 1; }
	@grep -q 'host: agent-manager.agent-platform.svc.cluster.local' $(VERIFY_TMP)/vmg-cilium.out || { echo "FAIL: the AgentgatewayBackend does not target the pinned agent-manager Service"; exit 1; }
	@[ "$$(grep -c 'issuer: "https://dex.ci.example.com"' $(VERIFY_TMP)/vmg-cilium.out)" = "1" ] || { echo "FAIL: the JWT policy does not default its issuer from global.identity.issuerUrl"; exit 1; }
	@[ "$$(grep -c '"agentgateway.ci.example.com"' $(VERIFY_TMP)/vmg-cilium.out)" = "1" ] || { echo "FAIL: the public route does not derive its hostname from global.domain"; exit 1; }
	@echo "ok: route + JWT policy"
	@echo "--> both agent-manager routes carry a request timeout above agent-manager's save limit (90 s) and within the portal backend's wait (120 s); Envoy's 15 s default cut a Git save; the shared ingress.httpRoute.timeouts does not replace it, agentManager.route.timeouts does"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) $(MANAGERS_ROUTES) --set ingress.httpRoute.timeouts.request=0s >$(VERIFY_TMP)/vmg-timeout-shared.out 2>&1 || { cat $(VERIFY_TMP)/vmg-timeout-shared.out; exit 1; }
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) $(MANAGERS_ROUTES) --set agentManager.route.timeouts.request=110s >$(VERIFY_TMP)/vmg-timeout-own.out 2>&1 || { cat $(VERIFY_TMP)/vmg-timeout-own.out; exit 1; }
	@python3 -c 'import sys,yaml,re; s={"s":1,"m":60,"h":3600}; sec=lambda v: sum(int(n)*s[u] for n,u in re.findall(r"(\d+)(h|m|s)",v)); \
	routes=lambda p: {d["metadata"]["name"]: [r.get("timeouts",{}).get("request") for r in d["spec"]["rules"]] for d in yaml.safe_load_all(open(p)) if d and d.get("kind")=="HTTPRoute" and d["metadata"]["name"] in ("agent-manager","agent-manager-public")}; \
	got={p: routes(p) for p in sys.argv[1:]}; \
	bad=[(p,n,v) for p in sys.argv[1:3] for n,vs in got[p].items() for v in vs if v is None or not 90 < sec(v) <= 120]; \
	own=[(n,v) for n,vs in got[sys.argv[3]].items() for v in vs if v != "110s"]; \
	ok=all(len(got[p])==2 for p in sys.argv[1:]) and not bad and not own; \
	print("ok: agent-manager route timeouts" if ok else "FAIL: agent-manager route timeouts: %s" % got); sys.exit(0 if ok else 1)' \
		$(VERIFY_TMP)/vmg-cilium.out $(VERIFY_TMP)/vmg-timeout-shared.out $(VERIFY_TMP)/vmg-timeout-own.out
	@grep -q 'matchName: dex.ci.example.com' $(VERIFY_TMP)/vmg-cilium.out || { echo "FAIL: no FQDN egress to the identity provider"; exit 1; }
	@grep -q 'matchName: gsoci.azurecr.io' $(VERIFY_TMP)/vmg-cilium.out || { echo "FAIL: agent-manager egress does not name the agent chart registry"; exit 1; }
	@grep -qE "matchPattern: ['\"]\*\.blob\.core\.windows\.net['\"]" $(VERIFY_TMP)/vmg-cilium.out || { echo "FAIL: agent-manager egress lost the registry blob front"; exit 1; }
	@grep -q '10.0.0.1/32' $(VERIFY_TMP)/vmg-cilium.out || { echo "FAIL: model-manager egress does not pin the Ollama endpoint address"; exit 1; }
	@grep -B2 -A2 'matchPattern: "\*"' $(VERIFY_TMP)/vmg-cilium.out | grep -q 'dns:' || { echo "FAIL: the FQDN policies carry no DNS proxy rule"; exit 1; }
	@grep -q -- '- remote-node' $(VERIFY_TMP)/vmg-cilium.out || { echo "FAIL: the ingress policies do not admit the kubelet probes"; exit 1; }
	@if grep -q 'huggingface.co' $(VERIFY_TMP)/vmg-cilium.out; then echo "FAIL: Hugging Face egress rendered for the ollama backend"; exit 1; fi
	@if grep -q 'matchName: .*google' $(VERIFY_TMP)/vmg-cilium.out; then echo "FAIL: Google endpoints rendered for the dex provider"; exit 1; fi
	@echo "ok: cilium egress"
	@echo "--> cilium, google provider: the IdP egress names Google's discovery, JWKS/userinfo and token hosts, not a Dex issuer"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set model-manager.oauth.authorizationServer.openIDProvider.type=google --set agent-manager.oauth.provider=google >$(VERIFY_TMP)/vmg-google.out 2>&1 || { cat $(VERIFY_TMP)/vmg-google.out; exit 1; }
	@for n in model-manager agent-manager; do \
		policy=agent-platform-connectivity-$$n-egress; [ "$$n" != model-manager ] || policy=model-manager; \
		awk "/^  name: $$policy$$/,/^---/" $(VERIFY_TMP)/vmg-google.out >$(VERIFY_TMP)/vmg-google-$$n.out; \
		for h in accounts.google.com www.googleapis.com oauth2.googleapis.com; do \
			grep -q "matchName: $$h$$" $(VERIFY_TMP)/vmg-google-$$n.out || { echo "FAIL: $$n egress lacks $$h for the google provider"; exit 1; }; \
		done; \
		if grep -q 'matchName: dex.ci.example.com' $(VERIFY_TMP)/vmg-google-$$n.out; then echo "FAIL: $$n egress names the Dex issuer for the google provider"; exit 1; fi; \
	done
	@echo "ok: google IdP egress"
	@echo "--> modelManager.networkPolicy.egress: names and blocks on 443 (cilium), blocks (kubernetes), whatever the backend; the chart-wide additional egress renders for the ollama backend too"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set 'modelManager.networkPolicy.egress.fqdns[0].matchName=idp.example.internal' --set 'modelManager.networkPolicy.egress.fqdns[1].matchPattern=*.mirror.example.internal' --set 'modelManager.networkPolicy.egress.cidrs[0]=198.51.100.0/24' --set 'networkPolicy.additionalEgressFQDNs[0].matchName=extra.example.internal' --set 'networkPolicy.additionalEgressCIDRs[0]=203.0.113.0/24' >$(VERIFY_TMP)/vmg-mm-egress.out 2>&1 || { cat $(VERIFY_TMP)/vmg-mm-egress.out; exit 1; }
	@awk '/^  name: model-manager$$/,/^---/' $(VERIFY_TMP)/vmg-mm-egress.out >$(VERIFY_TMP)/vmg-mm-egress-policy.out
	@for pattern in 'matchName: idp.example.internal' "matchPattern: '\*.mirror.example.internal'" '- 198.51.100.0/24' 'matchName: extra.example.internal' '- 203.0.113.0/24' '- 10.0.0.1/32'; do \
		grep -q -e "$$pattern" $(VERIFY_TMP)/vmg-mm-egress-policy.out || { echo "FAIL: cilium model-manager egress lacks $$pattern"; exit 1; }; \
	done
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set networkPolicy.flavor=kubernetes --set 'modelManager.networkPolicy.egress.cidrs[0]=198.51.100.0/24' --set 'networkPolicy.additionalEgressCIDRs[0]=203.0.113.0/24' >$(VERIFY_TMP)/vmg-mm-egress-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vmg-mm-egress-k8s.out; exit 1; }
	@awk '/^  name: model-manager$$/,/^---/' $(VERIFY_TMP)/vmg-mm-egress-k8s.out >$(VERIFY_TMP)/vmg-mm-egress-k8s-policy.out
	@for pattern in 'cidr: 198.51.100.0/24' 'cidr: 203.0.113.0/24'; do \
		grep -q -e "$$pattern" $(VERIFY_TMP)/vmg-mm-egress-k8s-policy.out || { echo "FAIL: kubernetes model-manager egress lacks $$pattern"; exit 1; }; \
	done
	@echo "ok: model-manager egress knob"
	@echo "--> model-manager.github.enabled: commit mode opens api.github.com on 443 (cilium); off, the default, it does not"
	@if grep -q 'matchName: api.github.com' $(VERIFY_TMP)/vmg-default-egress.out; then echo "FAIL: the default model-manager egress opens api.github.com with commit mode off"; exit 1; fi
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set model-manager.github.enabled=true >$(VERIFY_TMP)/vmg-mm-github.out 2>&1 || { cat $(VERIFY_TMP)/vmg-mm-github.out; exit 1; }
	@awk '/^  name: model-manager$$/,/^---/' $(VERIFY_TMP)/vmg-mm-github.out | grep -A4 'matchName: api.github.com' | grep -q 'port: "443"' || { echo "FAIL: cilium model-manager egress lacks api.github.com on 443 with model-manager.github.enabled"; exit 1; }
	@echo "ok: model-manager commit-mode egress"
	@echo "--> modelManager.networkPolicy.registeredBackends (giantswarm/agent-platform#478): a backend registered at runtime is opened by its block or name on its port, in both flavors, next to the static rules; empty, nothing renders"
	@if grep -q 'registered at runtime' $(VERIFY_TMP)/vmg-default-egress.out; then echo "FAIL: the default model-manager egress carries a registered-backend rule with the list empty"; exit 1; fi
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) $(REGISTERED_BACKENDS) >$(VERIFY_TMP)/vmg-registered.out 2>&1 || { cat $(VERIFY_TMP)/vmg-registered.out; exit 1; }
	@awk '/^  name: model-manager$$/,/^---/' $(VERIFY_TMP)/vmg-registered.out >$(VERIFY_TMP)/vmg-registered-policy.out
	@for pattern in '- 192.0.2.0/24' 'port: "11434"' 'matchName: ollama.models.svc.cluster.local' 'port: "1234"' '- 10.0.0.1/32'; do \
		grep -q -e "$$pattern" $(VERIFY_TMP)/vmg-registered-policy.out || { echo "FAIL: cilium model-manager egress lacks $$pattern"; cat $(VERIFY_TMP)/vmg-registered-policy.out; exit 1; }; \
	done
	@sed -n '/matchName: ollama.models.svc.cluster.local/,$$p' $(VERIFY_TMP)/vmg-registered-policy.out | grep -q '^[[:space:]]*- cluster$$' || { echo "FAIL: the fqdn entry does not open the cluster entity on its port (an in-cluster Service)"; exit 1; }
	@[ "$$(grep -cE -- '- 192.0.2.0/24|matchName: ollama.models.svc.cluster.local' $(VERIFY_TMP)/vmg-registered-policy.out)" = "2" ] || { echo "FAIL: expected one registered-backend rule per entry (2)"; exit 1; }
	@[ "$$(awk '/^  name: agent-platform-connectivity-agent-manager-egress$$/,/^---/' $(VERIFY_TMP)/vmg-registered.out | grep -c 'registered at runtime')" = "0" ] || { echo "FAIL: the registered-backend rules leaked into agent-manager's egress"; exit 1; }
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set networkPolicy.flavor=kubernetes $(REGISTERED_BACKENDS_CIDR) >$(VERIFY_TMP)/vmg-registered-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vmg-registered-k8s.out; exit 1; }
	@awk '/^  name: model-manager$$/,/^---/' $(VERIFY_TMP)/vmg-registered-k8s.out >$(VERIFY_TMP)/vmg-registered-k8s-policy.out
	@for pattern in 'cidr: 192.0.2.0/24' 'port: 11434' 'cidr: 10.0.0.1/32'; do \
		grep -q -e "$$pattern" $(VERIFY_TMP)/vmg-registered-k8s-policy.out || { echo "FAIL: kubernetes model-manager egress lacks $$pattern"; cat $(VERIFY_TMP)/vmg-registered-k8s-policy.out; exit 1; }; \
	done
	@echo "ok: registered backends in both flavors"
	$(call managers_must_fail,registered backend: cidr must parse,$(MANAGERS_ON) --set 'modelManager.networkPolicy.registeredBackends[0].cidr=10.244.0.0' --set 'modelManager.networkPolicy.registeredBackends[0].port=11434',is not an IPv4 CIDR)
	$(call managers_must_fail,registered backend: port required,$(MANAGERS_ON) --set 'modelManager.networkPolicy.registeredBackends[0].cidr=10.244.0.0/16',has no port)
	$(call managers_must_fail,registered backend: port is a number in range,$(MANAGERS_ON) --set 'modelManager.networkPolicy.registeredBackends[0].cidr=10.244.0.0/16' --set 'modelManager.networkPolicy.registeredBackends[0].port=70000',is not a TCP port)
	$(call managers_must_fail,registered backend: fqdn refused under the kubernetes flavor,$(MANAGERS_ON) --set networkPolicy.flavor=kubernetes --set 'modelManager.networkPolicy.registeredBackends[0].fqdn=ollama.models.svc.cluster.local' --set 'modelManager.networkPolicy.registeredBackends[0].port=11434',needs the cilium network-policy flavor)
	$(call managers_must_fail,registered backend: one destination per entry,$(MANAGERS_ON) --set 'modelManager.networkPolicy.registeredBackends[0].cidr=10.244.0.0/16' --set 'modelManager.networkPolicy.registeredBackends[0].fqdn=ollama.lan' --set 'modelManager.networkPolicy.registeredBackends[0].port=11434',sets both cidr)
	$(call managers_must_fail,registered backend: a destination is required,$(MANAGERS_ON) --set 'modelManager.networkPolicy.registeredBackends[0].port=11434',names no destination)
	$(call managers_must_fail,registered backend: fqdn is a hostname,$(MANAGERS_ON) --set 'modelManager.networkPolicy.registeredBackends[0].fqdn=http://ollama:11434' --set 'modelManager.networkPolicy.registeredBackends[0].port=11434',is not a hostname)
	$(call managers_must_pass,registered backend: fqdn under the kubernetes flavor with policies off renders,$(MANAGERS_ON) --set networkPolicy.flavor=kubernetes --set networkPolicy.enabled=false --set 'modelManager.networkPolicy.registeredBackends[0].fqdn=ollama.models.svc.cluster.local' --set 'modelManager.networkPolicy.registeredBackends[0].port=11434')
	@echo "--> cilium, kserve backend: Hugging Face egress instead of the Ollama endpoint"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set model-manager.backend=kserve --set modelManager.kserve.requireApi=false >$(VERIFY_TMP)/vmg-kserve.out 2>&1 || { cat $(VERIFY_TMP)/vmg-kserve.out; exit 1; }
	@grep -q 'matchName: huggingface.co' $(VERIFY_TMP)/vmg-kserve.out || { echo "FAIL: no Hugging Face egress for the kserve backend"; exit 1; }
	@if grep -q '10.0.0.1/32' $(VERIFY_TMP)/vmg-kserve.out; then echo "FAIL: Ollama egress rendered for the kserve backend"; exit 1; fi
	@echo "ok: kserve egress"
	@echo "--> lemonade backend: egress to the host Lemonade Server instead of Ollama, in both flavors"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set model-manager.backend=lemonade --set model-manager.lemonade.endpoint=http://10.0.0.2:13305 >$(VERIFY_TMP)/vmg-lemonade.out 2>&1 || { cat $(VERIFY_TMP)/vmg-lemonade.out; exit 1; }
	@grep -q '10.0.0.2/32' $(VERIFY_TMP)/vmg-lemonade.out || { echo "FAIL: model-manager egress does not pin the Lemonade endpoint address"; exit 1; }
	@grep -q 'port: "13305"' $(VERIFY_TMP)/vmg-lemonade.out || { echo "FAIL: model-manager egress does not open the Lemonade port"; exit 1; }
	@if grep -q '10.0.0.1/32' $(VERIFY_TMP)/vmg-lemonade.out; then echo "FAIL: Ollama egress rendered for the lemonade backend"; exit 1; fi
	@if grep -q 'huggingface.co' $(VERIFY_TMP)/vmg-lemonade.out; then echo "FAIL: Hugging Face egress rendered for the lemonade backend"; exit 1; fi
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set networkPolicy.flavor=kubernetes --set model-manager.backend=lemonade --set model-manager.lemonade.endpoint=http://10.0.0.2:13305 >$(VERIFY_TMP)/vmg-lemonade-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vmg-lemonade-k8s.out; exit 1; }
	@grep -q 'cidr: 10.0.0.2/32' $(VERIFY_TMP)/vmg-lemonade-k8s.out || { echo "FAIL: kubernetes model-manager egress does not pin the Lemonade endpoint address"; exit 1; }
	@grep -q 'port: 13305' $(VERIFY_TMP)/vmg-lemonade-k8s.out || { echo "FAIL: kubernetes model-manager egress does not open the Lemonade port"; exit 1; }
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set model-manager.backend=lemonade --set model-manager.lemonade.endpoint=http://lemonade.lan:13305 >$(VERIFY_TMP)/vmg-lemonade-fqdn.out 2>&1 || { cat $(VERIFY_TMP)/vmg-lemonade-fqdn.out; exit 1; }
	@grep -q 'matchName: lemonade.lan' $(VERIFY_TMP)/vmg-lemonade-fqdn.out || { echo "FAIL: a hostname Lemonade endpoint is not opened by name"; exit 1; }
	@echo "ok: lemonade egress"
	@echo "--> lmstudio backend: egress to the host LM Studio, its own flags, and the guard on a missing endpoint"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set model-manager.backend=lmstudio --set model-manager.lmstudio.endpoint=http://10.0.0.3:1234 >$(VERIFY_TMP)/vmg-lmstudio.out 2>&1 || { cat $(VERIFY_TMP)/vmg-lmstudio.out; exit 1; }
	@grep -q '10.0.0.3/32' $(VERIFY_TMP)/vmg-lmstudio.out || { echo "FAIL: model-manager egress does not pin the LM Studio endpoint address"; exit 1; }
	@grep -q 'port: "1234"' $(VERIFY_TMP)/vmg-lmstudio.out || { echo "FAIL: model-manager egress does not open the LM Studio port"; exit 1; }
	@if grep -q '10.0.0.1/32' $(VERIFY_TMP)/vmg-lmstudio.out; then echo "FAIL: Ollama egress rendered for the lmstudio backend"; exit 1; fi
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set networkPolicy.flavor=kubernetes --set model-manager.backend=lmstudio --set model-manager.lmstudio.endpoint=http://10.0.0.3:1234 >$(VERIFY_TMP)/vmg-lmstudio-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vmg-lmstudio-k8s.out; exit 1; }
	@grep -q 'cidr: 10.0.0.3/32' $(VERIFY_TMP)/vmg-lmstudio-k8s.out || { echo "FAIL: kubernetes model-manager egress does not pin the LM Studio endpoint address"; exit 1; }
	@grep -q 'port: 1234' $(VERIFY_TMP)/vmg-lmstudio-k8s.out || { echo "FAIL: kubernetes model-manager egress does not open the LM Studio port"; exit 1; }
	@if grep -q 'huggingface.co' $(VERIFY_TMP)/vmg-lmstudio.out; then echo "FAIL: Hugging Face egress rendered for the lmstudio backend"; exit 1; fi
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set model-manager.backend=lmstudio --set model-manager.lmstudio.endpoint=http://lmstudio.lan:1234 >$(VERIFY_TMP)/vmg-lmstudio-fqdn.out 2>&1 || { cat $(VERIFY_TMP)/vmg-lmstudio-fqdn.out; exit 1; }
	@grep -q 'matchName: lmstudio.lan' $(VERIFY_TMP)/vmg-lmstudio-fqdn.out || { echo "FAIL: a hostname LM Studio endpoint is not opened by name"; exit 1; }
	@echo "ok: lmstudio egress"
	$(call managers_must_fail,lmstudio endpoint required,$(MANAGERS_ON) --set model-manager.backend=lmstudio,model-manager.lmstudio.endpoint is empty)
	$(call managers_must_fail,lmstudio endpoint must be a URL,$(MANAGERS_ON) --set model-manager.backend=lmstudio --set model-manager.lmstudio.endpoint=lmstudio:1234,must be an http(s) URL)
	@echo "--> backends list: one model-manager in front of Ollama AND Lemonade opens both host endpoints, in both flavors"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set 'model-manager.backends[0]=ollama' --set 'model-manager.backends[1]=lemonade' --set model-manager.lemonade.endpoint=http://10.0.0.2:13305 >$(VERIFY_TMP)/vmg-multi.out 2>&1 || { cat $(VERIFY_TMP)/vmg-multi.out; exit 1; }
	@grep -q '10.0.0.1/32' $(VERIFY_TMP)/vmg-multi.out || { echo "FAIL: backends list: the Ollama endpoint is not opened"; exit 1; }
	@grep -q '10.0.0.2/32' $(VERIFY_TMP)/vmg-multi.out || { echo "FAIL: backends list: the Lemonade endpoint is not opened"; exit 1; }
	@grep -q 'port: "11434"' $(VERIFY_TMP)/vmg-multi.out || { echo "FAIL: backends list: the Ollama port is not opened"; exit 1; }
	@grep -q 'port: "13305"' $(VERIFY_TMP)/vmg-multi.out || { echo "FAIL: backends list: the Lemonade port is not opened"; exit 1; }
	@if grep -q 'huggingface.co' $(VERIFY_TMP)/vmg-multi.out; then echo "FAIL: Hugging Face egress rendered without kserve in the backends list"; exit 1; fi
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set networkPolicy.flavor=kubernetes --set 'model-manager.backends[0]=ollama' --set 'model-manager.backends[1]=lemonade' --set model-manager.lemonade.endpoint=http://10.0.0.2:13305 >$(VERIFY_TMP)/vmg-multi-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vmg-multi-k8s.out; exit 1; }
	@grep -q 'cidr: 10.0.0.1/32' $(VERIFY_TMP)/vmg-multi-k8s.out || { echo "FAIL: kubernetes backends list: the Ollama endpoint is not opened"; exit 1; }
	@grep -q 'cidr: 10.0.0.2/32' $(VERIFY_TMP)/vmg-multi-k8s.out || { echo "FAIL: kubernetes backends list: the Lemonade endpoint is not opened"; exit 1; }
	@echo "--> backends list, all three host backends: hostTargets opens each address and port in both flavors"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set 'model-manager.backends[0]=ollama' --set 'model-manager.backends[1]=lemonade' --set 'model-manager.backends[2]=lmstudio' --set model-manager.lemonade.endpoint=http://10.0.0.2:13305 --set model-manager.lmstudio.endpoint=http://10.0.0.3:1234 >$(VERIFY_TMP)/vmg-multi3.out 2>&1 || { cat $(VERIFY_TMP)/vmg-multi3.out; exit 1; }
	@for pair in 10.0.0.1/32:11434 10.0.0.2/32:13305 10.0.0.3/32:1234; do \
		addr=$${pair%%:*}; port=$${pair##*:}; \
		grep -q "$$addr" $(VERIFY_TMP)/vmg-multi3.out || { echo "FAIL: three host backends: $$addr is not opened"; exit 1; }; \
		grep -q "port: \"$$port\"" $(VERIFY_TMP)/vmg-multi3.out || { echo "FAIL: three host backends: port $$port is not opened"; exit 1; }; \
	done
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set networkPolicy.flavor=kubernetes --set 'model-manager.backends[0]=ollama' --set 'model-manager.backends[1]=lemonade' --set 'model-manager.backends[2]=lmstudio' --set model-manager.lemonade.endpoint=http://10.0.0.2:13305 --set model-manager.lmstudio.endpoint=http://10.0.0.3:1234 >$(VERIFY_TMP)/vmg-multi3-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vmg-multi3-k8s.out; exit 1; }
	@for addr in 10.0.0.1/32 10.0.0.2/32 10.0.0.3/32; do \
		grep -q "cidr: $$addr" $(VERIFY_TMP)/vmg-multi3-k8s.out || { echo "FAIL: kubernetes three host backends: $$addr is not opened"; exit 1; }; \
	done
	@echo "ok: three host backends"
	@echo "--> backends list with kserve: the Ollama endpoint AND the Hub"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set 'model-manager.backends[0]=ollama' --set 'model-manager.backends[1]=kserve' --set modelManager.kserve.requireApi=false >$(VERIFY_TMP)/vmg-multi-kserve.out 2>&1 || { cat $(VERIFY_TMP)/vmg-multi-kserve.out; exit 1; }
	@grep -q 'matchName: huggingface.co' $(VERIFY_TMP)/vmg-multi-kserve.out || { echo "FAIL: backends list with kserve: no Hugging Face egress"; exit 1; }
	@grep -q '10.0.0.1/32' $(VERIFY_TMP)/vmg-multi-kserve.out || { echo "FAIL: backends list with kserve: the Ollama endpoint is not opened"; exit 1; }
	@echo "--> backends list: the one-element list renders as the single backend does"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) $(MANAGERS_ROUTES) --set 'model-manager.backends[0]=ollama' >$(VERIFY_TMP)/vmg-multi-one.out 2>&1 || { cat $(VERIFY_TMP)/vmg-multi-one.out; exit 1; }
	@awk '/^kind: (CiliumNetworkPolicy|HTTPRoute|AgentgatewayBackend|AgentgatewayPolicy)$$/,/^---/' $(VERIFY_TMP)/vmg-cilium.out | grep -v 'model-manager:' >$(VERIFY_TMP)/vmg-multi-one-want.out; awk '/^kind: (CiliumNetworkPolicy|HTTPRoute|AgentgatewayBackend|AgentgatewayPolicy)$$/,/^---/' $(VERIFY_TMP)/vmg-multi-one.out | grep -v 'model-manager:' >$(VERIFY_TMP)/vmg-multi-one-got.out; cmp -s $(VERIFY_TMP)/vmg-multi-one-want.out $(VERIFY_TMP)/vmg-multi-one-got.out || { echo "FAIL: backends: [ollama] renders differently from backend: ollama"; diff $(VERIFY_TMP)/vmg-multi-one-want.out $(VERIFY_TMP)/vmg-multi-one-got.out | head; exit 1; }
	@echo "ok: backends list"
	@echo "--> kubernetes flavor: NetworkPolicy objects, no cilium.io kinds"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) $(MANAGERS_ROUTES) --set networkPolicy.flavor=kubernetes >$(VERIFY_TMP)/vmg-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vmg-k8s.out; exit 1; }
	@if grep -q 'cilium.io' $(VERIFY_TMP)/vmg-k8s.out; then echo "FAIL: cilium.io objects render in the kubernetes flavor"; exit 1; fi
	@for n in model-manager agent-platform-connectivity-agent-manager-ingress agent-platform-connectivity-agent-manager-egress agent-platform-connectivity-dataplane-to-agent-manager agent-platform-connectivity-muster-to-agent-manager; do \
		grep -A3 '^kind: NetworkPolicy$$' $(VERIFY_TMP)/vmg-k8s.out | grep -q "^  name: $$n$$" || { echo "FAIL: NetworkPolicy $$n missing from the kubernetes render"; exit 1; }; \
	done
	@echo "ok: kubernetes flavor"
	@echo "--> agent-manager's session tools (giantswarm/agent-manager#3): with kagent.controllerRoute on, its egress admits the agentgateway data plane on the listener port in both flavors; with the route off, no such rule"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set kagent.controllerRoute.enabled=true >$(VERIFY_TMP)/vmg-sess-cilium.out 2>&1 || { cat $(VERIFY_TMP)/vmg-sess-cilium.out; exit 1; }
	@awk '/^  name: agent-platform-connectivity-agent-manager-egress$$/,/^---/' $(VERIFY_TMP)/vmg-sess-cilium.out | grep -A6 'gateway.networking.k8s.io/gateway-name: agentgateway' | grep -q 'port: "8080"' || { echo "FAIL: cilium agent-manager egress lacks the data plane on 8080 with the controller route on"; exit 1; }
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set kagent.controllerRoute.enabled=true --set networkPolicy.flavor=kubernetes >$(VERIFY_TMP)/vmg-sess-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vmg-sess-k8s.out; exit 1; }
	@awk '/^  name: agent-platform-connectivity-agent-manager-egress$$/,/^---/' $(VERIFY_TMP)/vmg-sess-k8s.out | grep -A4 'gateway.networking.k8s.io/gateway-name: agentgateway' | grep -q 'port: 8080' || { echo "FAIL: kubernetes agent-manager egress lacks the data plane on 8080 with the controller route on"; exit 1; }
	@if awk '/^  name: agent-platform-connectivity-agent-manager-egress$$/,/^---/' $(VERIFY_TMP)/vmg-k8s.out | grep -q 'gateway-name'; then echo "FAIL: agent-manager egress admits the data plane with the controller route off"; exit 1; fi
	@if python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set kagent.controllerRoute.enabled=true --set agent-manager.oauth.enabled=false 2>/dev/null | awk '/^  name: agent-platform-connectivity-agent-manager-egress$$/,/^---/' | grep -q 'gateway-name'; then echo "FAIL: agent-manager egress admits the data plane with its OAuth off (no caller token, no session tools)"; exit 1; fi
	@echo "ok: session tools egress"
	@echo "--> agent-manager's filter_tools (a claude Harness agent's toolset, as the caller): with OAuth on its egress admits the muster pods on the muster Service port in both flavors; another port follows muster.service.port; with OAuth off, no such rule"
	@awk '/^  name: agent-platform-connectivity-agent-manager-egress$$/,/^---/' $(VERIFY_TMP)/vmg-sess-cilium.out | grep -A8 "filter_tools" | grep -q 'port: "8090"' || { echo "FAIL: cilium agent-manager egress lacks muster on 8090 with OAuth on"; exit 1; }
	@awk '/^  name: agent-platform-connectivity-agent-manager-egress$$/,/^---/' $(VERIFY_TMP)/vmg-sess-k8s.out | grep -A7 "filter_tools" | grep -q 'port: 8090' || { echo "FAIL: kubernetes agent-manager egress lacks muster on 8090 with OAuth on"; exit 1; }
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set muster.service.port=9090 2>&1 | awk '/^  name: agent-platform-connectivity-agent-manager-egress$$/,/^---/' | grep -A8 "filter_tools" | grep -q 'port: "9090"' || { echo "FAIL: agent-manager egress to muster does not follow muster.service.port"; exit 1; }
	@if python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set agent-manager.oauth.enabled=false 2>/dev/null | awk '/^  name: agent-platform-connectivity-agent-manager-egress$$/,/^---/' | grep -q 'filter_tools'; then echo "FAIL: agent-manager egress admits muster with its OAuth off (no caller token, no filter_tools call)"; exit 1; fi
	@echo "ok: filter_tools egress"
	@echo "--> passthroughs (giantswarm/agent-manager harness.egress, giantswarm/klaus-gateway slack.contextBotIDs): empty, neither key reaches its release (an older chart's closed block refuses it); set, each reaches its release as given"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CHART_DIR) $(VM) $(KAGENT_IDENTITY) --set components.kagent.enabled=true --set components.klaus-gateway.enabled=true --set components.agent-manager.enabled=true >$(VERIFY_TMP)/vmg-pass0.out 2>&1 || { cat $(VERIFY_TMP)/vmg-pass0.out; exit 1; }
	@if awk '/^kind:/{k=$$2} k=="HelmRelease" && /^  name: agent-manager$$/{r=1} r' $(VERIFY_TMP)/vmg-pass0.out | awk '/^---/{exit} 1' | grep -q 'harness:'; then echo "FAIL: an empty agent-manager.harness.egress reaches the agent-manager release"; exit 1; fi
	@if awk '/^kind:/{k=$$2} k=="HelmRelease" && /^  name: klaus-gateway$$/{r=1} r' $(VERIFY_TMP)/vmg-pass0.out | awk '/^---/{exit} 1' | grep -q 'contextBotIDs'; then echo "FAIL: an empty klausGateway.slack.contextBotIDs reaches the klaus-gateway release"; exit 1; fi
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CHART_DIR) $(VM) $(KAGENT_IDENTITY) --set components.kagent.enabled=true --set components.klaus-gateway.enabled=true --set components.agent-manager.enabled=true --set 'klausGateway.slack.contextBotIDs[0]=B0ALERTS' --set 'agent-manager.harness.egress.claude[0]=https://git.example.com' >$(VERIFY_TMP)/vmg-pass1.out 2>&1 || { cat $(VERIFY_TMP)/vmg-pass1.out; exit 1; }
	@awk '/^kind:/{k=$$2} k=="HelmRelease" && /^  name: agent-manager$$/{r=1} r' $(VERIFY_TMP)/vmg-pass1.out | awk '/^---/{exit} 1' | grep -A3 'harness:' | grep -q -- '- https://git.example.com' || { echo "FAIL: agent-manager.harness.egress does not reach the agent-manager release"; exit 1; }
	@awk '/^kind:/{k=$$2} k=="HelmRelease" && /^  name: klaus-gateway$$/{r=1} r' $(VERIFY_TMP)/vmg-pass1.out | awk '/^---/{exit} 1' | grep -A1 'contextBotIDs:' | grep -q -- '- B0ALERTS' || { echo "FAIL: klausGateway.slack.contextBotIDs does not reach the klaus-gateway release"; exit 1; }
	@echo "ok: passthroughs"
	@echo "--> networkPolicy.enabled=false renders no policy for either component"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set networkPolicy.enabled=false >$(VERIFY_TMP)/vmg-nonp.out 2>&1 || { cat $(VERIFY_TMP)/vmg-nonp.out; exit 1; }
	@if grep -qE 'kind: (CiliumNetworkPolicy|NetworkPolicy)' $(VERIFY_TMP)/vmg-nonp.out; then echo "FAIL: network policies render with networkPolicy.enabled=false"; exit 1; else echo "ok: policy master switch"; fi
	@echo "--> routes off: no agentgateway.dev object of theirs, muster still reaches the MCP endpoints"
	@grep -q 'agent-platform-connectivity-muster-to-agent-manager' $(VERIFY_TMP)/vmg-kserve.out || { echo "FAIL: muster egress to agent-manager missing with the route off"; exit 1; }
	@if grep -q 'name: model-manager-jwt' $(VERIFY_TMP)/vmg-kserve.out; then echo "FAIL: JWT policy rendered with the route off"; exit 1; else echo "ok: routes off"; fi
	@echo "--> ingress.additionalPeers: extra same-namespace callers in both flavors, counted as a platform caller"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set model-manager.muster.mcpServer.enabled=false --set agent-manager.muster.mcpServer.enabled=false --set-json 'modelManager.networkPolicy.ingress.additionalPeers=[{"app.kubernetes.io/name":"portal"}]' --set-json 'agentManager.networkPolicy.ingress.additionalPeers=[{"app.kubernetes.io/name":"portal","app.kubernetes.io/component":"backend"}]' >$(VERIFY_TMP)/vmg-peers.out 2>&1 || { cat $(VERIFY_TMP)/vmg-peers.out; exit 1; }
	@for n in model-manager agent-manager; do \
		policy=agent-platform-connectivity-$$n-ingress; [ "$$n" != model-manager ] || policy=model-manager; \
		awk "/^  name: $$policy$$/,/^---/" $(VERIFY_TMP)/vmg-peers.out >$(VERIFY_TMP)/vmg-peers-$$n.out; \
		grep -A1 'app.kubernetes.io/name: portal' $(VERIFY_TMP)/vmg-peers-$$n.out | grep -q 'io.kubernetes.pod.namespace: agent-platform' || { echo "FAIL: cilium $$n ingress lacks the extra peer pinned to the release namespace"; cat $(VERIFY_TMP)/vmg-peers-$$n.out; exit 1; }; \
		if grep -q 'app.kubernetes.io/component: none' $(VERIFY_TMP)/vmg-peers-$$n.out; then echo "FAIL: $$n ingress renders the no-caller placeholder next to an extra peer"; exit 1; fi; \
	done
	@grep -q 'app.kubernetes.io/component: backend' $(VERIFY_TMP)/vmg-peers-agent-manager.out || { echo "FAIL: a multi-label peer lost a label"; exit 1; }
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set model-manager.muster.mcpServer.enabled=false --set agent-manager.muster.mcpServer.enabled=false >$(VERIFY_TMP)/vmg-nopeers.out 2>&1 || { cat $(VERIFY_TMP)/vmg-nopeers.out; exit 1; }
	@[ "$$(grep -c 'app.kubernetes.io/component: none' $(VERIFY_TMP)/vmg-nopeers.out)" = "2" ] || { echo "FAIL: without a platform caller or an extra peer the ingress policies do not render the placeholder peer"; exit 1; }
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set networkPolicy.flavor=kubernetes --set-json 'modelManager.networkPolicy.ingress.additionalPeers=[{"app.kubernetes.io/name":"portal"}]' >$(VERIFY_TMP)/vmg-peers-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vmg-peers-k8s.out; exit 1; }
	@awk '/^  name: model-manager$$/,/^---/' $(VERIFY_TMP)/vmg-peers-k8s.out | grep -B2 'app.kubernetes.io/name: portal' | grep -q 'podSelector' || { echo "FAIL: kubernetes model-manager ingress lacks the extra peer as a podSelector"; exit 1; }
	@if grep -q 'io.kubernetes.pod.namespace' $(VERIFY_TMP)/vmg-peers-k8s.out; then echo "FAIL: a Cilium namespace label leaked into the kubernetes flavor"; exit 1; fi
	@echo "ok: ingress.additionalPeers"
	@echo "--> guards"
	$(call managers_must_fail,ollama endpoint required,$(MANAGERS_MIN) --set model-manager.backend=ollama,model-manager.ollama.endpoint is empty)
	$(call managers_must_fail,backends list ollama endpoint required (one element),$(MANAGERS_MIN) --set 'model-manager.backends[0]=ollama',model-manager.ollama.endpoint is empty)
	$(call managers_must_fail,backend enum,$(MANAGERS_MIN) --set components.model-manager.enabled=true --set model-manager.backend=bogus,must be one of: ollama)
	$(call managers_must_fail,lemonade endpoint required,$(MANAGERS_MIN) --set components.model-manager.enabled=true --set model-manager.backend=lemonade,model-manager.lemonade.endpoint is empty)
	$(call managers_must_fail,lemonade endpoint must be a URL,$(MANAGERS_MIN) --set components.model-manager.enabled=true --set model-manager.backend=lemonade --set model-manager.lemonade.endpoint=172.21.0.1:13305,must be an http(s) URL)
	$(call managers_must_fail,kserve API required,$(MANAGERS_MIN) --set components.model-manager.enabled=true --set model-manager.backend=kserve,serving.kserve.io/v1alpha2 API)
	$(call managers_must_fail,backends list name enum,$(MANAGERS_MIN) --set components.model-manager.enabled=true --set model-manager.ollama.endpoint=http://10.0.0.1:11434 --set 'model-manager.backends[0]=ollama' --set 'model-manager.backends[1]=bogus',must be one of: ollama)
	$(call managers_must_fail,backends list duplicate,$(MANAGERS_MIN) --set components.model-manager.enabled=true --set model-manager.ollama.endpoint=http://10.0.0.1:11434 --set 'model-manager.backends[0]=ollama' --set 'model-manager.backends[1]=ollama',lists a driver twice)
	$(call managers_must_fail,backends list lemonade endpoint required,$(MANAGERS_MIN) --set components.model-manager.enabled=true --set model-manager.ollama.endpoint=http://10.0.0.1:11434 --set 'model-manager.backends[0]=ollama' --set 'model-manager.backends[1]=lemonade',model-manager.lemonade.endpoint is empty)
	$(call managers_must_fail,backends list ollama endpoint required,$(MANAGERS_MIN) --set components.model-manager.enabled=true --set 'model-manager.backends[0]=lemonade' --set 'model-manager.backends[1]=ollama' --set model-manager.lemonade.endpoint=http://10.0.0.2:13305,model-manager.ollama.endpoint is empty)
	$(call managers_must_fail,backends list kserve API required,$(MANAGERS_MIN) --set components.model-manager.enabled=true --set model-manager.ollama.endpoint=http://10.0.0.1:11434 --set 'model-manager.backends[0]=ollama' --set 'model-manager.backends[1]=kserve',serving.kserve.io/v1alpha2 API)
	$(call managers_must_pass,backends list kserve API present,$(MANAGERS_MIN) --set components.model-manager.enabled=true --set model-manager.ollama.endpoint=http://10.0.0.1:11434 --set 'model-manager.backends[0]=ollama' --set 'model-manager.backends[1]=kserve' --api-versions serving.kserve.io/v1alpha2)
	$(call managers_must_pass,kserve API present,$(MANAGERS_MIN) --set components.model-manager.enabled=true --set model-manager.backend=kserve --api-versions serving.kserve.io/v1alpha2)
	$(call managers_must_pass,model-manager without kagent when wiring is off,$(VM) --set components.model-manager.enabled=true --set model-manager.ollama.endpoint=http://10.0.0.1:11434 --set model-manager.kagent.disableWiring=true --set global.identity.issuerUrl=https://dex.ci.example.com --set global.identity.clientId=platform --set global.identity.existingSecret=s --set global.domain=ci.example.com)
	$(call managers_must_fail,model-manager kagent namespace mismatch,$(MANAGERS_MIN) --set components.model-manager.enabled=true --set model-manager.ollama.endpoint=http://10.0.0.1:11434 --set model-manager.kagent.namespace=other,must equal the kagent component's namespace)
	$(call managers_must_fail,agent-manager needs kagent,$(VM) --set components.agent-manager.enabled=true,agent-manager manages kagent agents)
	$(call managers_must_fail,agent-manager kagent namespace mismatch,$(MANAGERS_MIN) --set components.agent-manager.enabled=true --set agent-manager.kagent.namespace=other,must equal the kagent component's namespace)
	$(call managers_must_fail,agent-manager Flux API required when asked,$(MANAGERS_MIN) --set components.agent-manager.enabled=true --set agentManager.flux.requireApi=true,helm.toolkit.fluxcd.io/v2 API)
	$(call managers_must_pass,agent-manager Flux API present,$(MANAGERS_MIN) --set components.agent-manager.enabled=true --set agentManager.flux.requireApi=true --api-versions helm.toolkit.fluxcd.io/v2 --api-versions source.toolkit.fluxcd.io/v1)
	$(call managers_must_fail,OAuth needs an issuer,$(VM) --set kagent.controller.image.repository=giantswarm/kagent/controller --set components.kagent.enabled=true --set components.agent-manager.enabled=true --set agent-manager.oauth.baseURL=https://x --set agent-manager.oauth.dex.clientID=c --set agent-manager.oauth.existingSecret=s,global.identity.issuerUrl is not set)
	$(call managers_must_fail,OAuth needs a base URL,$(VM) --set components.kagent.enabled=true --set components.agent-manager.enabled=true --set global.identity.issuerUrl=https://dex.ci.example.com --set global.identity.clientId=platform --set global.identity.existingSecret=s,global.domain is not set)
	$(call managers_must_fail,OAuth needs the client secret,$(VM) --set components.kagent.enabled=true --set components.agent-manager.enabled=true --set global.identity.issuerUrl=https://dex.ci.example.com --set global.identity.clientId=platform --set global.domain=ci.example.com,needs the platform client's secret)
	$(call managers_must_pass,OAuth off needs none of it,$(VM) --set kagent.controller.image.repository=giantswarm/kagent/controller --set components.kagent.enabled=true --set components.agent-manager.enabled=true --set agent-manager.oauth.enabled=false)
	$(call managers_must_fail,route needs muster,$(MANAGERS_MIN) $(NO_DATA_PLANE) --set components.agent-manager.enabled=true --set agent-manager.muster.mcpServer.enabled=false --set agentManager.route.enabled=true --set agentManager.route.jwtAuthentication.enabled=true,it requires muster)
	$(call managers_must_fail,route needs its JWT check,$(MANAGERS_ON) --set agentManager.route.enabled=true,requires agentManager.route.jwtAuthentication.enabled)
	$(call managers_must_fail,JWT policy needs jwksEgress,$(MANAGERS_ON) --set agentManager.route.enabled=true --set agentManager.route.jwtAuthentication.enabled=true --set gateway.jwksEgress.enabled=false,gateway.jwksEgress.enabled is false)
	$(call managers_must_fail,the retired model-manager route,$(MANAGERS_ON) --set modelManager.route.enabled=true,modelManager.route is removed)
	$(call managers_must_fail,parentRef needs both halves,$(MANAGERS_ON) --set agentManager.route.enabled=true --set agentManager.route.parentRef.name=edge --set agentManager.route.parentRef.namespace=,parentRef.name is set but .namespace is empty)
	$(call managers_must_fail,path prefix must be absolute,$(MANAGERS_ON) --set agentManager.route.enabled=true --set agentManager.route.pathPrefix=agent-manager,must start with /)
	$(call managers_must_fail,MCPServer CR needs muster,$(MANAGERS_MIN) --set components.agent-manager.enabled=true --set components.muster.enabled=false,the MCPServer CRD ships with muster)
	$(call managers_must_fail,additionalPeers items are label maps,$(MANAGERS_ON) --set-json 'modelManager.networkPolicy.ingress.additionalPeers=["portal"]',non-empty pod label map)
	$(call managers_must_fail,additionalPeers items are non-empty,$(MANAGERS_ON) --set-json 'agentManager.networkPolicy.ingress.additionalPeers=[{}]',non-empty pod label map)
	@echo "--> the managers' metrics ports (observability.metrics.port): admitted from the cluster entity while observability.metrics.enabled, never the API port, in both flavors"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set components.cluster-manager.enabled=true >$(VERIFY_TMP)/vmg-metrics.out 2>&1 || { cat $(VERIFY_TMP)/vmg-metrics.out; exit 1; }
	@for name in agent-manager cluster-manager; do \
		awk "/^  name: agent-platform-connectivity-$$name-ingress$$/,/^---/" $(VERIFY_TMP)/vmg-metrics.out | grep -A4 -- '- cluster' | grep -q 'port: "9464"' || { echo "FAIL: $$name does not admit the scrape of its metrics port 9464 from the cluster entity"; exit 1; }; \
		if awk "/^  name: agent-platform-connectivity-$$name-ingress$$/,/^---/" $(VERIFY_TMP)/vmg-metrics.out | grep -A4 -- '- cluster' | grep -q 'port: "8080"'; then echo "FAIL: the cluster entity reaches $$name's API port"; exit 1; fi; \
	done
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set components.cluster-manager.enabled=true --set networkPolicy.flavor=kubernetes >$(VERIFY_TMP)/vmg-metrics-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vmg-metrics-k8s.out; exit 1; }
	@for name in agent-manager cluster-manager; do \
		awk "/^  name: agent-platform-connectivity-$$name-ingress$$/,/^---/" $(VERIFY_TMP)/vmg-metrics-k8s.out | grep -q 'port: 9464$$' || { echo "FAIL: kubernetes flavor: $$name does not admit the scrape of its metrics port 9464"; exit 1; }; \
	done
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set components.cluster-manager.enabled=true --set model-manager.observability.metrics.enabled=false --set agent-manager.observability.metrics.port=9999 >$(VERIFY_TMP)/vmg-metrics-knobs.out 2>&1 || { cat $(VERIFY_TMP)/vmg-metrics-knobs.out; exit 1; }
	@if awk '/^  name: model-manager$$/,/^---/' $(VERIFY_TMP)/vmg-metrics-knobs.out | grep -q -- '- cluster'; then echo "FAIL: model-manager admits the cluster entity while model-manager.observability.metrics.enabled is false"; exit 1; fi
	@awk '/^  name: agent-platform-connectivity-agent-manager-ingress$$/,/^---/' $(VERIFY_TMP)/vmg-metrics-knobs.out | grep -A4 -- '- cluster' | grep -q 'port: "9999"' || { echo "FAIL: agent-manager does not admit agent-manager.observability.metrics.port"; exit 1; }
	@python3 tests/verify_model_manager_metrics.py $(VERIFY_TMP)/vmg-metrics.out $(VERIFY_TMP)/vmg-metrics-k8s.out
	@echo "ok: metrics ports"
	@echo "--> meta: the managers' ServiceMonitors follow the monitors and carry the tenant label"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set components.cluster-manager.enabled=true --set global.observability.metrics.serviceMonitor.enabled=true >$(VERIFY_TMP)/vmg-meta-monitors.out 2>&1 || { cat $(VERIFY_TMP)/vmg-meta-monitors.out; exit 1; }
	@python3 tests/verify_model_manager_metrics.py --monitors $(VERIFY_TMP)/vmg-meta-monitors.out
	@echo "ok: manager monitors"
	@echo "--> meta: both components render as releases that wait for muster and kagent"
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml >$(VERIFY_TMP)/vmg-meta.out 2>&1 || { cat $(VERIFY_TMP)/vmg-meta.out; exit 1; }
	@for n in model-manager agent-manager; do \
		policy=agent-platform-connectivity-$$n-ingress; [ "$$n" != model-manager ] || policy=model-manager; \
		grep -A3 '^kind: HelmRelease$$' $(VERIFY_TMP)/vmg-meta.out | grep -q "^  name: $$n$$" || { echo "FAIL: no $$n HelmRelease in the meta render"; exit 1; }; \
		grep -A3 '^kind: OCIRepository$$' $(VERIFY_TMP)/vmg-meta.out | grep -q "^  name: $$n$$" || { echo "FAIL: no $$n OCIRepository in the meta render"; exit 1; }; \
	done
	@awk '/^  name: agent-manager$$/{f=1} f&&/^  dependsOn:/{d=1} d&&/- name: muster/{m=1} d&&/- name: kagent/{k=1} /^---/{if(f&&d&&m&&k){ok=1}; f=0;d=0;m=0;k=0} END{if(ok)exit 0; else exit 1}' $(VERIFY_TMP)/vmg-meta.out || { echo "FAIL: the agent-manager release does not dependsOn muster and kagent"; exit 1; }
	@grep -q 'helmReleaseServiceAccount: kagent-flux' $(VERIFY_TMP)/vmg-meta.out || { echo "FAIL: agent-manager values lost flux.helmReleaseServiceAccount"; exit 1; }
	@python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set components.kagent.enabled=false --set components.agent-manager.enabled=false >$(VERIFY_TMP)/vmg-meta-off.out 2>&1 || { cat $(VERIFY_TMP)/vmg-meta-off.out; exit 1; }
	@if grep -qE '^  name: agent-manager$$' $(VERIFY_TMP)/vmg-meta-off.out; then echo "FAIL: agent-manager release rendered while disabled"; exit 1; fi
	@if grep -qE '^    - name: kagent$$' $(VERIFY_TMP)/vmg-meta-off.out; then echo "FAIL: a dependsOn on the disabled kagent survived"; exit 1; fi
	@echo "ok: meta render"
	@echo "--> the managers' OAuth inputs follow muster's login (giantswarm/agent-platform#484): derived, explicit and global.identity win, one login, the absence guard"
	@python3 tests/verify-manager-identity.py $(CHART_DIR) $(CONNECTIVITY_DIR) $(VM)
	@echo "All model-manager / agent-manager wiring verified."

# The kagent-flux tenant identity (PRD Q3 / D4) and the upstream fixes that
# retired the text patches the standalone umbrella's generator applied to its
# copy of the connectivity templates (muster-off route gate, kagent Service
# naming, the kserve guard's deference to the bundled
# components, the legacy-toggle probe, doc fixes).
IDENTITY_ON := $(VM) --set components.kagent.enabled=true
MCPS_ONE := --set components.agent-platform-mcps.enabled=true --set agent-platform-mcps.mcpServers[0].cluster=ci --set agent-platform-mcps.mcpServers[0].group=kubernetes --set agent-platform-mcps.mcpServers[0].url=https://mcp.ci.example.com/mcp
.PHONY: verify-identity
verify-identity: ## Assert the kagent-flux tenant identity (ONE value: ServiceAccount, Role and RoleBinding holding the agent chart's rights only, agent-manager, the portal helper) and the fixes that retired the standalone's template patches.
	@echo "====> $@ ($(CONNECTIVITY_DIR), $(CHART_DIR))"
	@echo "--> kagent on: ServiceAccount, Role and RoleBinding kagent-flux-agent-releases in the kagent namespace: Helm's release Secrets and the agent chart's kinds, no ClusterRole"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(IDENTITY_ON) >$(VERIFY_TMP)/vid-on.out 2>&1 || { cat $(VERIFY_TMP)/vid-on.out; exit 1; }
	@awk '/^kind: ServiceAccount$$/,/^---/' $(VERIFY_TMP)/vid-on.out >$(VERIFY_TMP)/vid-sa.out; grep -q '^  name: kagent-flux$$' $(VERIFY_TMP)/vid-sa.out || { echo "FAIL: no ServiceAccount kagent-flux"; exit 1; }
	@grep -q '^  namespace: kagent$$' $(VERIFY_TMP)/vid-sa.out || { echo "FAIL: the ServiceAccount is not in the kagent namespace"; exit 1; }
	@grep -q 'application.giantswarm.io/team: "bumblebee"' $(VERIFY_TMP)/vid-sa.out || { echo "FAIL: the ServiceAccount lost the team label the fleet's hand-written copy carries"; exit 1; }
	@python3 tests/verify-flux-identity.py $(VERIFY_TMP)/vid-on.out kagent-flux kagent
	@$(PICK) $(VERIFY_TMP)/vid-on.out RoleBinding kagent-flux-agent-releases >/dev/null || { echo "FAIL: no RoleBinding kagent-flux-agent-releases (a RoleBinding's roleRef is immutable, so the Role's binding has a name of its own)"; exit 1; }
	@if $(PICK) $(VERIFY_TMP)/vid-on.out RoleBinding kagent-flux >/dev/null 2>&1; then echo "FAIL: the RoleBinding kagent-flux renders; its roleRef cannot move from cluster-admin to the Role"; exit 1; fi
	@echo "--> with the migration and the Organization namespaces on, kagent-flux still holds only the agent chart's rights; the migrate run and its start hook run as their own identity"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MIGRATION_ON) $(MIGRATION_TENANTS) --set 'agentManager.migration.gitopsNamespaces[0]=flux-giantswarm' >$(VERIFY_TMP)/vid-mig.out 2>&1 || { cat $(VERIFY_TMP)/vid-mig.out; exit 1; }
	@python3 tests/verify-flux-identity.py $(VERIFY_TMP)/vid-mig.out kagent-flux kagent --migration
	@$(GOLDEN_DROP) $(VERIFY_TMP)/vid-on.out "$(DATAPLANE_RBAC) $(KAGENT_REVIEWS_RBAC)"
	@if grep -q '^kind: ClusterRoleBinding$$' $(VERIFY_TMP)/vid-on.out; then echo "FAIL: the identity must be namespace-scoped, no ClusterRoleBinding"; exit 1; fi
	@echo "ok: identity rendered"
	@echo "--> kagent off: neither object, and no kagent Namespace either"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.kagent.enabled=false >$(VERIFY_TMP)/vid-off.out 2>&1 || { cat $(VERIFY_TMP)/vid-off.out; exit 1; }
	@$(GOLDEN_DROP) $(VERIFY_TMP)/vid-off.out "$(TENANT_RBAC_ALL)"
	@if grep -qE '^kind: (ServiceAccount|RoleBinding)$$' $(VERIFY_TMP)/vid-off.out; then echo "FAIL: the identity renders with kagent off"; exit 1; else echo "ok: no identity without kagent"; fi
	@if grep -q '^kind: Namespace$$' $(VERIFY_TMP)/vid-off.out; then echo "FAIL: the kagent Namespace renders with kagent off (an empty Helm-owned namespace)"; exit 1; else echo "ok: no kagent Namespace without kagent"; fi
	@grep -q '^kind: Namespace$$' $(VERIFY_TMP)/vid-on.out || { echo "FAIL: the kagent Namespace is gone with kagent on"; exit 1; }
	@echo "ok: kagent Namespace follows the component"
	@echo "--> ONE value renames all three consumers: the ServiceAccount, the RoleBinding subject, agent-manager's flux.helmReleaseServiceAccount"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(IDENTITY_ON) --set kagent.fluxServiceAccountName=tenant-x >$(VERIFY_TMP)/vid-x.out 2>&1 || { cat $(VERIFY_TMP)/vid-x.out; exit 1; }
	@[ "$$(grep -c '^  name: tenant-x$$' $(VERIFY_TMP)/vid-x.out)" = "1" ] && [ "$$(grep -c '^  name: tenant-x-agent-releases$$' $(VERIFY_TMP)/vid-x.out)" = "3" ] || { echo "FAIL: renaming kagent.fluxServiceAccountName did not rename ServiceAccount, Role and RoleBinding"; exit 1; }
	@python3 tests/verify-flux-identity.py $(VERIFY_TMP)/vid-x.out tenant-x kagent
	@grep -A3 '^subjects:' $(VERIFY_TMP)/vid-x.out | grep -q 'name: tenant-x' || { echo "FAIL: the RoleBinding subject did not follow the value"; exit 1; }
	@if grep -q 'kagent-flux' $(VERIFY_TMP)/vid-x.out; then echo "FAIL: the old name survives in the connectivity render"; grep -n kagent-flux $(VERIFY_TMP)/vid-x.out; exit 1; fi
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set kagent.fluxServiceAccountName=tenant-x >$(VERIFY_TMP)/vid-meta-x.out 2>&1 || { cat $(VERIFY_TMP)/vid-meta-x.out; exit 1; }
	@awk '/^kind: HelmRelease$$/{h=1} h&&/^  name: agent-manager$$/{f=1} f&&/^---/{exit} f' $(VERIFY_TMP)/vid-meta-x.out >$(VERIFY_TMP)/vid-meta-am.out
	@grep -q 'helmReleaseServiceAccount: tenant-x' $(VERIFY_TMP)/vid-meta-am.out || { echo "FAIL: agent-manager's flux.helmReleaseServiceAccount is not derived from kagent.fluxServiceAccountName"; head -40 $(VERIFY_TMP)/vid-meta-am.out; exit 1; }
	@grep -q 'fluxServiceAccountName: tenant-x' $(VERIFY_TMP)/vid-meta-x.out || { echo "FAIL: the value is not forwarded to the connectivity release"; exit 1; }
	@awk '/^kind: HelmRelease$$/{h=1} h&&/^  name: kagent$$/{f=1} f&&/^---/{exit} f' $(VERIFY_TMP)/vid-meta-x.out >$(VERIFY_TMP)/vid-meta-kagent.out
	@if grep -q 'fluxServiceAccountName' $(VERIFY_TMP)/vid-meta-kagent.out; then echo "FAIL: fluxServiceAccountName forwarded to the kagent chart, whose schema rejects it"; exit 1; fi
	@if grep -q 'kagent-flux' $(VERIFY_TMP)/vid-meta-x.out; then echo "FAIL: the old name survives in the meta render"; grep -n kagent-flux $(VERIFY_TMP)/vid-meta-x.out; exit 1; fi
	@echo "ok: one value, three consumers"
	@echo "--> the portal surface reads the same helper (it renders agentPlatform.fluxServiceAccountName from it)"
	@grep -q 'define "agent-platform.kagent.fluxServiceAccountName"' $(CONNECTIVITY_DIR)/templates/_helpers.tpl || { echo "FAIL: the connectivity chart lost the agent-platform.kagent.fluxServiceAccountName helper"; exit 1; }
	@grep -q 'define "agent-platform.kagent.fluxServiceAccountName"' $(CHART_DIR)/templates/_helpers.tpl || { echo "FAIL: the meta chart lost the agent-platform.kagent.fluxServiceAccountName helper"; exit 1; }
	@echo "--> the default: agent-manager receives kagent-flux from the derivation, not from values.yaml"
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml >$(VERIFY_TMP)/vid-meta.out 2>&1 || { cat $(VERIFY_TMP)/vid-meta.out; exit 1; }
	@grep -q 'helmReleaseServiceAccount: kagent-flux' $(VERIFY_TMP)/vid-meta.out || { echo "FAIL: agent-manager lost flux.helmReleaseServiceAccount"; exit 1; }
	@if grep -q 'helmReleaseServiceAccount:' $(CHART_DIR)/values.yaml $(CONNECTIVITY_DIR)/values.yaml; then echo "FAIL: agent-manager.flux.helmReleaseServiceAccount is set in a values.yaml again; it is derived from kagent.fluxServiceAccountName"; exit 1; fi
	@echo "--> agent-manager receives the platform's muster MCP URL (muster.url) from the same derivation — the helper agent-platform.musterMcpUrl in both charts — never from values.yaml; it follows muster.fullnameOverride; a disagreeing agent-manager.muster.url fails naming the source"
	@awk '/^kind: HelmRelease$$/{h=1} h&&/^  name: agent-manager$$/{f=1} f&&/^---/{exit} f' $(VERIFY_TMP)/vid-meta.out >$(VERIFY_TMP)/vid-meta-am-url.out
	@grep -q '^      url: http://muster.default.svc.cluster.local:8090/mcp$$' $(VERIFY_TMP)/vid-meta-am-url.out || { echo "FAIL: agent-manager's muster.url is not derived from the muster Service"; grep -n -A4 '^    muster:' $(VERIFY_TMP)/vid-meta-am-url.out; exit 1; }
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set muster.fullnameOverride=other-muster 2>/dev/null | awk '/^kind: HelmRelease$$/{h=1} h&&/^  name: agent-manager$$/{f=1} f&&/^---/{exit} f' | grep -q 'url: http://other-muster.default.svc.cluster.local:8090/mcp' || { echo "FAIL: agent-manager's muster.url does not follow muster.fullnameOverride"; exit 1; }
	@if awk '/^agent-manager:/{f=1} f&&/^[a-z]/&&!/^agent-manager/{f=0} f' $(CHART_DIR)/values.yaml | grep -qE '^    url:'; then echo "FAIL: agent-manager.muster.url is set in the meta chart's values.yaml; it is derived from the muster Service"; exit 1; fi
	@if $(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set agent-manager.muster.url=http://other/mcp >$(VERIFY_TMP)/vid-url-guard.out 2>&1; then \
		echo "FAIL: a disagreeing agent-manager.muster.url was accepted"; exit 1; \
	elif ! grep -q "leave agent-manager.muster.url unset" $(VERIFY_TMP)/vid-url-guard.out; then \
		echo "FAIL: the muster.url guard failed for the wrong reason"; cat $(VERIFY_TMP)/vid-url-guard.out; exit 1; \
	else echo "ok: muster.url guard"; fi
	@echo "--> agent-manager receives the kagent controller target of its session tools (kagent.controllerTarget) from the same derivation (agent-platform.kagentControllerTarget): the data plane's in-cluster address with kagent.controllerRoute on, empty with it off (over the chart's own default); a disagreeing agent-manager.kagent.controllerTarget fails naming the source"
	@grep -q '^      controllerTarget: ""$$' $(VERIFY_TMP)/vid-meta-am-url.out || { echo "FAIL: agent-manager's kagent.controllerTarget is not empty with the controller route off"; grep -n -A4 '^    kagent:' $(VERIFY_TMP)/vid-meta-am-url.out; exit 1; }
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set kagent.controllerRoute.enabled=true 2>/dev/null | awk '/^kind: HelmRelease$$/{h=1} h&&/^  name: agent-manager$$/{f=1} f&&/^---/{exit} f' | grep -q '^      controllerTarget: grpc://agentgateway.default.svc.cluster.local:8080$$' || { echo "FAIL: agent-manager's kagent.controllerTarget is not the data plane's address with the controller route on"; exit 1; }
	@if $(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set kagent.controllerRoute.enabled=true --set agent-manager.kagent.controllerTarget=grpc://other:8080 >$(VERIFY_TMP)/vid-target-guard.out 2>&1; then \
		echo "FAIL: a disagreeing agent-manager.kagent.controllerTarget was accepted"; exit 1; \
	elif ! grep -q "leave agent-manager.kagent.controllerTarget unset" $(VERIFY_TMP)/vid-target-guard.out; then \
		echo "FAIL: the controllerTarget guard failed for the wrong reason"; cat $(VERIFY_TMP)/vid-target-guard.out; exit 1; \
	else echo "ok: controllerTarget guard"; fi
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set agent-manager.muster.url=http://muster.default.svc.cluster.local:8090/mcp >/dev/null 2>&1 || { echo "FAIL: an agreeing agent-manager.muster.url must pass"; exit 1; }
	@grep -q 'define "agent-platform.musterMcpUrl"' $(CONNECTIVITY_DIR)/templates/_helpers.tpl || { echo "FAIL: the connectivity chart lost the agent-platform.musterMcpUrl helper"; exit 1; }
	@grep -q 'define "agent-platform.musterMcpUrl"' $(CHART_DIR)/templates/_helpers.tpl || { echo "FAIL: the meta chart lost the agent-platform.musterMcpUrl helper"; exit 1; }
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set components.muster.enabled=false 2>/dev/null | awk '/^kind: HelmRelease$$/{h=1} h&&/^  name: agent-manager$$/{f=1} f&&/^---/{exit} f' >$(VERIFY_TMP)/vid-meta-am-nomuster.out; if grep -qE 'url: http://[^ ]+/mcp$$' $(VERIFY_TMP)/vid-meta-am-nomuster.out; then echo "FAIL: agent-manager's muster.url is derived while the muster component is off"; exit 1; fi
	@echo "ok: muster MCP URL — one helper, one consumer (agent-manager muster.url; the portal sends none)"
	@echo "--> empty value: no identity, agent-manager omits the ServiceAccount"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(IDENTITY_ON) --set kagent.fluxServiceAccountName= >$(VERIFY_TMP)/vid-empty.out 2>&1 || { cat $(VERIFY_TMP)/vid-empty.out; exit 1; }
	@$(GOLDEN_DROP) $(VERIFY_TMP)/vid-empty.out "$(TENANT_RBAC_ALL)"
	@if grep -qE '^kind: (ServiceAccount|RoleBinding)$$' $(VERIFY_TMP)/vid-empty.out; then echo "FAIL: an empty kagent.fluxServiceAccountName still renders the identity"; exit 1; fi
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set kagent.fluxServiceAccountName= >$(VERIFY_TMP)/vid-meta-empty.out 2>&1 || { cat $(VERIFY_TMP)/vid-meta-empty.out; exit 1; }
	@grep -q 'helmReleaseServiceAccount: ""' $(VERIFY_TMP)/vid-meta-empty.out || { echo "FAIL: an empty value does not reach agent-manager as an empty ServiceAccount"; exit 1; }
	@echo "ok: empty value"
	@echo "--> a disagreeing agent-manager.flux.helmReleaseServiceAccount fails, naming the one key; an agreeing one passes"
	@if $(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set agent-manager.flux.helmReleaseServiceAccount=other >$(VERIFY_TMP)/vid-guard.out 2>&1; then \
		echo "FAIL: a disagreeing agent-manager.flux.helmReleaseServiceAccount was accepted"; exit 1; \
	elif ! grep -q "set kagent.fluxServiceAccountName" $(VERIFY_TMP)/vid-guard.out; then \
		echo "FAIL: the identity guard failed for the wrong reason"; cat $(VERIFY_TMP)/vid-guard.out; exit 1; \
	else echo "ok: identity guard"; fi
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set agent-manager.flux.helmReleaseServiceAccount=kagent-flux >/dev/null 2>&1 || { echo "FAIL: an agreeing agent-manager.flux.helmReleaseServiceAccount must pass"; exit 1; }
	@echo "--> upstream fixes that retired the standalone's template patches"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.muster.enabled=false >$(VERIFY_TMP)/vid-nomuster.out 2>&1 || { cat $(VERIFY_TMP)/vid-nomuster.out; exit 1; }
	@if grep -A3 '^kind: HTTPRoute$$' $(VERIFY_TMP)/vid-nomuster.out | grep -q '^  name: muster$$'; then echo "FAIL: the muster / HTTPRoute renders with the muster component off (hostname-less, it would blackhole the shared Gateway)"; exit 1; else echo "ok: muster route gated on the component"; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) >$(VERIFY_TMP)/vid-muster.out 2>&1 || { cat $(VERIFY_TMP)/vid-muster.out; exit 1; }
	@grep -A3 '^kind: HTTPRoute$$' $(VERIFY_TMP)/vid-muster.out | grep -q '^  name: muster$$' || { echo "FAIL: the muster / HTTPRoute is gone with muster on"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(IDENTITY_ON) --set kagent.uiRoute.enabled=true --set kagent.uiRoute.hostname=kagent.ci.example.com --set kagent.oauth2-proxy.enabled=false >$(VERIFY_TMP)/vid-ui.out 2>&1 || { cat $(VERIFY_TMP)/vid-ui.out; exit 1; }
	@grep -q '^        - name: kagent-ui$$' $(VERIFY_TMP)/vid-ui.out || { echo "FAIL: the kagent UI route does not target the Service named from kagent.fullnameOverride"; grep -n -- '-ui$$' $(VERIFY_TMP)/vid-ui.out; exit 1; }
	@echo "ok: UI route backend follows fullnameOverride"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MANAGERS_MIN) --set components.model-manager.enabled=true --set model-manager.backend=kserve --set components.kserve-llmisvc-resources.enabled=true >/dev/null 2>&1 || { echo "FAIL: the kserve API guard must defer to the bundled kserve-llmisvc-resources component"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MANAGERS_MIN) --set components.model-manager.enabled=true --set model-manager.backend=kserve --set components.modelServing.enabled=true --set modelServing.kserve.requireApi=false >/dev/null 2>&1 || { echo "FAIL: the kserve API guard must defer to the modelServing component (its own prerequisite check skipped here to isolate the deferral)"; exit 1; }
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(MANAGERS_MIN) --set components.model-manager.enabled=true --set model-manager.backend=kserve --set components.kserve-llmisvc-resources.enabled=false >$(VERIFY_TMP)/vid-kserve.out 2>&1; then echo "FAIL: a kserve-llmisvc-resources component that is OFF must not satisfy the kserve API guard"; exit 1; fi
	@grep -q 'serving.kserve.io/v1alpha2 API' $(VERIFY_TMP)/vid-kserve.out || { echo "FAIL: the kserve guard failed for the wrong reason"; cat $(VERIFY_TMP)/vid-kserve.out; exit 1; }
	@echo "ok: kserve guard defers to the bundled components only"
	@if grep -q 'serviceMonitor.enabled, default true' $(CONNECTIVITY_DIR)/templates/_helpers.tpl; then echo "FAIL: the serviceMonitor helper prose states a default again (an umbrella may flip it)"; exit 1; fi
	@echo "ok: upstream fixes"
	@echo "kagent-flux identity verified."

# postgres.backup: the Barman Cloud plugin wiring (ObjectStore, ScheduledBackup,
# the Cluster's plugin entry and ServiceAccount identity, the object-store
# egress), the Crossplane store on AWS and Azure, the volumeSnapshot method, the
# "no backup" signal and every guard.
PG_ON := $(VM) --set components.kagent.enabled=true --set postgres.enabled=true
PG_BACKUP := $(PG_ON) --set postgres.backup.enabled=true
PG_SUBSTRATE_V2 := --set postgres.substrateDatabase=substrate-v2 --set postgres.databases.substrate-v2.name=substrate_v2 --set postgres.databases.substrate-v2.component=substrate --set postgres.databases.substrate-v2.reclaimPolicy=retain --set 'postgres.databases.substrate-v2.secretNamespaces[0]=ate-system'
PG_MINIO := $(PG_BACKUP) --set postgres.backup.objectStore.destinationPath=s3://kagent-pg-backups/ --set postgres.backup.objectStore.endpointURL=http://minio.minio.svc:9000 --set postgres.backup.objectStore.s3.accessKeyId.name=minio --set postgres.backup.objectStore.s3.secretAccessKey.name=minio
PG_XP_AWS := $(PG_BACKUP) --set postgres.backup.crossplane.enabled=true --set postgres.backup.crossplane.providerConfigRef=ci --set postgres.backup.crossplane.region=eu-central-1 --set postgres.backup.crossplane.aws.bucketName=giantswarm-ci-kagent-pg --set-string postgres.backup.crossplane.aws.accountId=123456789012 --set postgres.backup.crossplane.aws.oidcProvider=irsa.ci.example.com
PG_XP_AZURE := $(PG_BACKUP) --set postgres.backup.crossplane.enabled=true --set postgres.backup.crossplane.provider=azure --set postgres.backup.crossplane.providerConfigRef=ci --set postgres.backup.crossplane.region=westeurope --set postgres.backup.crossplane.azure.storageAccountName=giantswarmcikagentpg --set postgres.backup.crossplane.azure.containerName=giantswarm-ci-kagent-pg --set postgres.backup.crossplane.azure.resourceGroup=ci

.PHONY: verify-postgres
verify-postgres: ## Assert the postgres.backup wiring (plugin ObjectStore + ScheduledBackup, Crossplane store on AWS/Azure, volume snapshots, the no-backup signal) and its guards.
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@echo "--> postgres without backup: the Cluster says so, nothing else renders"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(PG_ON) >$(VERIFY_TMP)/vp-off.out 2>&1 || { cat $(VERIFY_TMP)/vp-off.out; exit 1; }
	@grep -q 'agent-platform.giantswarm.io/backup: none' $(VERIFY_TMP)/vp-off.out || { echo "FAIL: a Cluster without backup does not carry agent-platform.giantswarm.io/backup: none"; exit 1; }
	@if grep -qE 'kind: (ObjectStore|ScheduledBackup)|^  plugins:|serviceAccountTemplate' $(VERIFY_TMP)/vp-off.out; then echo "FAIL: backup objects render with postgres.backup.enabled=false"; exit 1; fi
	@if awk '/^  name: kagent-pg-cluster$$/,/^---/' $(VERIFY_TMP)/vp-off.out | grep -q -- '- world'; then echo "FAIL: the CNPG policy opens world egress without a backup"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(PG_ON) --set postgres.backup.enabled=true --set postgres.enabled=false >$(VERIFY_TMP)/vp-nopg.out 2>&1 || { cat $(VERIFY_TMP)/vp-nopg.out; exit 1; }
	@if grep -qE 'kind: (ObjectStore|ScheduledBackup|Cluster)$$' $(VERIFY_TMP)/vp-nopg.out; then echo "FAIL: backup objects render without a Cluster"; exit 1; fi
	@echo "ok: no-backup signal"
	@echo "--> plugin to an S3-compatible store with static keys (MinIO shape)"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(PG_MINIO) >$(VERIFY_TMP)/vp-minio.out 2>&1 || { cat $(VERIFY_TMP)/vp-minio.out; exit 1; }
	@grep -q 'agent-platform.giantswarm.io/backup: plugin' $(VERIFY_TMP)/vp-minio.out || { echo "FAIL: the Cluster does not announce the plugin backup"; exit 1; }
	@grep -A3 '^kind: ObjectStore$$' $(VERIFY_TMP)/vp-minio.out | grep -q '^  name: kagent-pg-backup$$' || { echo "FAIL: ObjectStore kagent-pg-backup missing"; exit 1; }
	@grep -A3 '^kind: ScheduledBackup$$' $(VERIFY_TMP)/vp-minio.out | grep -q '^  name: kagent-pg-scheduled$$' || { echo "FAIL: ScheduledBackup kagent-pg-scheduled missing"; exit 1; }
	@grep -q 'barmanObjectName: kagent-pg-backup' $(VERIFY_TMP)/vp-minio.out || { echo "FAIL: the Cluster's plugin entry does not name the ObjectStore"; exit 1; }
	@grep -q 'isWALArchiver: true' $(VERIFY_TMP)/vp-minio.out || { echo "FAIL: the plugin is not the WAL archiver"; exit 1; }
	@grep -q 'endpointURL: "http://minio.minio.svc:9000"' $(VERIFY_TMP)/vp-minio.out || { echo "FAIL: endpointURL missing"; exit 1; }
	@grep -A1 'accessKeyId:' $(VERIFY_TMP)/vp-minio.out | grep -q 'name: "minio"' || { echo "FAIL: static S3 credentials missing"; exit 1; }
	@if grep -q 'inheritFromIAMRole' $(VERIFY_TMP)/vp-minio.out; then echo "FAIL: IRSA rendered next to static keys"; exit 1; fi
	@grep -q 'retentionPolicy: "30d"' $(VERIFY_TMP)/vp-minio.out || { echo "FAIL: default retention missing"; exit 1; }
	@grep -q 'schedule: "0 0 2 \* \* \*"' $(VERIFY_TMP)/vp-minio.out || { echo "FAIL: default schedule missing"; exit 1; }
	@grep -q 'immediate: true' $(VERIFY_TMP)/vp-minio.out || { echo "FAIL: the first backup is not immediate"; exit 1; }
	@grep -q 'method: plugin' $(VERIFY_TMP)/vp-minio.out || { echo "FAIL: ScheduledBackup method is not plugin"; exit 1; }
	@if grep -q '^        serverName:' $(VERIFY_TMP)/vp-minio.out; then echo "FAIL: serverName rendered while unset (must default to the Cluster name)"; exit 1; fi
	@awk '/^  name: kagent-pg-cluster$$/,/^---/' $(VERIFY_TMP)/vp-minio.out >$(VERIFY_TMP)/vp-minio-cnp.out
	@grep -q -- '- world' $(VERIFY_TMP)/vp-minio-cnp.out || { echo "FAIL: the CNPG policy has no world egress for the store"; exit 1; }
	@grep -A6 'endpointSelector:' $(VERIFY_TMP)/vp-minio-cnp.out | grep -q -- '- kagent-pg-restore$$' || { echo "FAIL: the CNPG policy does not select the <clusterName>-restore scratch Cluster"; exit 1; }
	@grep -q -- '- cluster' $(VERIFY_TMP)/vp-minio-cnp.out || { echo "FAIL: an in-cluster endpointURL did not add the cluster entity"; exit 1; }
	@grep -q 'k8s-app: kube-dns' $(VERIFY_TMP)/vp-minio-cnp.out || { echo "FAIL: the CNPG policy has no DNS egress for the store"; exit 1; }
	@grep -q 'port: "443"' $(VERIFY_TMP)/vp-minio-cnp.out || { echo "FAIL: the store egress does not open 443"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(PG_MINIO) --set postgres.backup.serverName=kagent-pg-2 --set 'postgres.backup.networkPolicy.fqdns[0].matchName=minio.example.internal' --set 'postgres.backup.networkPolicy.cidrs[0]=198.51.100.0/24' --set-string 'postgres.backup.networkPolicy.ports[0]=9000' >$(VERIFY_TMP)/vp-minio2.out 2>&1 || { cat $(VERIFY_TMP)/vp-minio2.out; exit 1; }
	@grep -q 'serverName: "kagent-pg-2"' $(VERIFY_TMP)/vp-minio2.out || { echo "FAIL: serverName override missing from the plugin entry"; exit 1; }
	@grep -q 'matchName: minio.example.internal' $(VERIFY_TMP)/vp-minio2.out || { echo "FAIL: FQDN egress for the store missing"; exit 1; }
	@grep -B2 -A2 'matchPattern: "\*"' $(VERIFY_TMP)/vp-minio2.out | grep -q 'dns:' || { echo "FAIL: FQDN egress without the DNS proxy rule"; exit 1; }
	@grep -q -- '- 198.51.100.0/24' $(VERIFY_TMP)/vp-minio2.out || { echo "FAIL: CIDR egress for the store missing"; exit 1; }
	@grep -q 'port: "9000"' $(VERIFY_TMP)/vp-minio2.out || { echo "FAIL: store port override missing"; exit 1; }
	@echo "ok: plugin + static keys"
	@echo "--> Crossplane AWS: bucket, lifecycle, public-access block, TLS policy, IRSA role; derived destinationPath and role annotation"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(PG_XP_AWS) >$(VERIFY_TMP)/vp-aws.out 2>&1 || { cat $(VERIFY_TMP)/vp-aws.out; exit 1; }
	@for obj in "Bucket giantswarm-ci-kagent-pg" "BucketLifecycleConfiguration giantswarm-ci-kagent-pg" "BucketPublicAccessBlock giantswarm-ci-kagent-pg" "BucketPolicy giantswarm-ci-kagent-pg" "Role giantswarm-ci-kagent-pg" "ObjectStore kagent-pg-backup" "ScheduledBackup kagent-pg-scheduled"; do \
		kind=$${obj% *}; n=$${obj#* }; \
		grep -A3 "^kind: $$kind$$" $(VERIFY_TMP)/vp-aws.out | grep -q "^  name: $$n$$" || { echo "FAIL: $$kind $$n missing from the AWS render"; exit 1; }; \
	done
	@grep -q 'destinationPath: "s3://giantswarm-ci-kagent-pg/"' $(VERIFY_TMP)/vp-aws.out || { echo "FAIL: destinationPath not derived from the bucket"; exit 1; }
	@grep -q 'inheritFromIAMRole: true' $(VERIFY_TMP)/vp-aws.out || { echo "FAIL: IRSA not selected by the AWS store"; exit 1; }
	@grep -q 'eks.amazonaws.com/role-arn: arn:aws:iam::123456789012:role/giantswarm-ci-kagent-pg' $(VERIFY_TMP)/vp-aws.out || { echo "FAIL: the Cluster ServiceAccount does not carry the derived role"; exit 1; }
	@grep -q '"irsa.ci.example.com:sub": "system:serviceaccount:kagent:kagent-pg"' $(VERIFY_TMP)/vp-aws.out || { echo "FAIL: the role does not trust the Cluster ServiceAccount"; exit 1; }
	@grep -q '"irsa.ci.example.com:sub": "system:serviceaccount:kagent:kagent-pg-restore\*"' $(VERIFY_TMP)/vp-aws.out || { echo "FAIL: the role does not trust scratch restore clusters"; exit 1; }
	@grep -q 'arn:aws:iam::123456789012:oidc-provider/irsa.ci.example.com' $(VERIFY_TMP)/vp-aws.out || { echo "FAIL: the OIDC provider ARN is wrong"; exit 1; }
	@grep -q 'helm.sh/resource-policy: keep' $(VERIFY_TMP)/vp-aws.out || { echo "FAIL: the Bucket lost helm.sh/resource-policy: keep"; exit 1; }
	@awk '/^kind: Bucket$$/,/^---/' $(VERIFY_TMP)/vp-aws.out | grep -q 'LateInitialize' || { echo "FAIL: the Bucket management policy allows Delete"; exit 1; }
	@if awk '/^kind: Bucket$$/,/^---/' $(VERIFY_TMP)/vp-aws.out | grep -q '"\*"'; then echo "FAIL: the Bucket management policy allows Delete"; exit 1; fi
	@grep -q 'days: 45' $(VERIFY_TMP)/vp-aws.out || { echo "FAIL: lifecycle expiration missing"; exit 1; }
	@grep -q 'aws:SecureTransport' $(VERIFY_TMP)/vp-aws.out || { echo "FAIL: TLS-only bucket policy missing"; exit 1; }
	@grep -q 'managed-by: crossplane' $(VERIFY_TMP)/vp-aws.out || { echo "FAIL: default tags missing"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(PG_XP_AWS) --set postgres.backup.crossplane.region=cn-north-1 --set postgres.backup.crossplane.observeOnly=true >$(VERIFY_TMP)/vp-aws-cn.out 2>&1 || { cat $(VERIFY_TMP)/vp-aws-cn.out; exit 1; }
	@grep -q 'arn:aws-cn:iam::123456789012:role/giantswarm-ci-kagent-pg' $(VERIFY_TMP)/vp-aws-cn.out || { echo "FAIL: China partition ARN missing"; exit 1; }
	@grep -q '"sts.amazonaws.com.cn"' $(VERIFY_TMP)/vp-aws-cn.out || { echo "FAIL: China STS audience missing"; exit 1; }
	@if grep -A1 'managementPolicies:' $(VERIFY_TMP)/vp-aws-cn.out | grep -q '"\*"'; then echo "FAIL: observeOnly still renders a full management policy"; exit 1; fi
	@grep -A1 'managementPolicies:' $(VERIFY_TMP)/vp-aws-cn.out | grep -q -- '- Observe' || { echo "FAIL: observeOnly renders no Observe policy"; exit 1; }
	@echo "ok: Crossplane AWS"
	@echo "--> Crossplane Azure: Account, Container, ManagementPolicy, PrivateEndpoint when private; derived destinationPath and connection Secret"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(PG_XP_AZURE) >$(VERIFY_TMP)/vp-az.out 2>&1 || { cat $(VERIFY_TMP)/vp-az.out; exit 1; }
	@for obj in "Account giantswarmcikagentpg" "Container giantswarm-ci-kagent-pg" "ManagementPolicy giantswarmcikagentpg" "ObjectStore kagent-pg-backup"; do \
		kind=$${obj% *}; n=$${obj#* }; \
		grep -A3 "^kind: $$kind$$" $(VERIFY_TMP)/vp-az.out | grep -q "^  name: $$n$$" || { echo "FAIL: $$kind $$n missing from the Azure render"; exit 1; }; \
	done
	@if grep -q 'kind: PrivateEndpoint' $(VERIFY_TMP)/vp-az.out; then echo "FAIL: PrivateEndpoint rendered for a public installation"; exit 1; fi
	@grep -q 'destinationPath: "https://giantswarmcikagentpg.blob.core.windows.net/giantswarm-ci-kagent-pg/"' $(VERIFY_TMP)/vp-az.out || { echo "FAIL: destinationPath not derived from the container"; exit 1; }
	@grep -A2 'connectionString:' $(VERIFY_TMP)/vp-az.out | grep -q 'name: "kagent-pg-backup-store"' || { echo "FAIL: azure credentials do not read the Account's connection Secret"; exit 1; }
	@grep -q 'key: "attribute.primary_blob_connection_string"' $(VERIFY_TMP)/vp-az.out || { echo "FAIL: connection string key missing"; exit 1; }
	@grep -A1 'writeConnectionSecretToRef:' $(VERIFY_TMP)/vp-az.out | grep -q 'name: kagent-pg-backup-store' || { echo "FAIL: the Account does not write kagent-pg-backup-store"; exit 1; }
	@grep -q 'publicNetworkAccessEnabled: true' $(VERIFY_TMP)/vp-az.out || { echo "FAIL: a public installation lost public network access"; exit 1; }
	@grep -q 'managed_by: crossplane' $(VERIFY_TMP)/vp-az.out || { echo "FAIL: Azure tags keep hyphens"; exit 1; }
	@if grep -q 'serviceAccountTemplate' $(VERIFY_TMP)/vp-az.out; then echo "FAIL: a ServiceAccount identity rendered for connection-string credentials"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(PG_XP_AZURE) --set postgres.backup.crossplane.azure.private=true --set postgres.backup.crossplane.azure.subscriptionId=00000000-0000-0000-0000-000000000000 >$(VERIFY_TMP)/vp-az-priv.out 2>&1 || { cat $(VERIFY_TMP)/vp-az-priv.out; exit 1; }
	@grep -A3 '^kind: PrivateEndpoint$$' $(VERIFY_TMP)/vp-az-priv.out | grep -q '^  name: giantswarm-ci-kagent-pg$$' || { echo "FAIL: PrivateEndpoint missing on a private installation"; exit 1; }
	@grep -q 'publicNetworkAccessEnabled: false' $(VERIFY_TMP)/vp-az-priv.out || { echo "FAIL: a private installation keeps public network access"; exit 1; }
	@grep -q 'subnetId: /subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/ci/providers/Microsoft.Network/virtualNetworks/ci-vnet/subnets/node-subnet' $(VERIFY_TMP)/vp-az-priv.out || { echo "FAIL: subnet id not derived"; exit 1; }
	@grep -q 'name: ci-privatelink.blob.core.windows.net' $(VERIFY_TMP)/vp-az-priv.out || { echo "FAIL: private DNS zone ref not derived"; exit 1; }
	@echo "ok: Crossplane Azure"
	@echo "--> volume snapshots and an existing ObjectStore"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(PG_BACKUP) --set postgres.backup.method=volumeSnapshot --set postgres.backup.volumeSnapshot.className=ebs-vsc >$(VERIFY_TMP)/vp-vs.out 2>&1 || { cat $(VERIFY_TMP)/vp-vs.out; exit 1; }
	@grep -q 'className: "ebs-vsc"' $(VERIFY_TMP)/vp-vs.out || { echo "FAIL: volumeSnapshot class missing from the Cluster"; exit 1; }
	@grep -q 'method: volumeSnapshot' $(VERIFY_TMP)/vp-vs.out || { echo "FAIL: ScheduledBackup method is not volumeSnapshot"; exit 1; }
	@grep -q 'agent-platform.giantswarm.io/backup: volumeSnapshot' $(VERIFY_TMP)/vp-vs.out || { echo "FAIL: the Cluster does not announce the snapshot backup"; exit 1; }
	@if grep -qE 'kind: ObjectStore|pluginConfiguration|^  plugins:' $(VERIFY_TMP)/vp-vs.out; then echo "FAIL: plugin objects render for the volumeSnapshot method"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(PG_BACKUP) --set postgres.backup.objectStore.existingName=shared-store >$(VERIFY_TMP)/vp-existing.out 2>&1 || { cat $(VERIFY_TMP)/vp-existing.out; exit 1; }
	@if grep -q 'kind: ObjectStore' $(VERIFY_TMP)/vp-existing.out; then echo "FAIL: an ObjectStore renders next to existingName"; exit 1; fi
	@grep -q 'barmanObjectName: shared-store' $(VERIFY_TMP)/vp-existing.out || { echo "FAIL: the plugin entry does not name the existing store"; exit 1; }
	@echo "ok: volumeSnapshot + existingName"
	@echo "--> guards"
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(PG_BACKUP) >$(VERIFY_TMP)/vp-g1.out 2>&1; then echo "FAIL: an empty destinationPath rendered"; exit 1; \
	elif ! grep -q 'destinationPath is empty' $(VERIFY_TMP)/vp-g1.out; then echo "FAIL: empty destinationPath failed for the wrong reason"; cat $(VERIFY_TMP)/vp-g1.out; exit 1; else echo "ok: destinationPath guard"; fi
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(PG_BACKUP) --set postgres.backup.objectStore.destinationPath=s3://b/ >$(VERIFY_TMP)/vp-g2.out 2>&1; then echo "FAIL: a store without credentials rendered"; exit 1; \
	elif ! grep -q 'exactly one credential source' $(VERIFY_TMP)/vp-g2.out; then echo "FAIL: missing credentials failed for the wrong reason"; cat $(VERIFY_TMP)/vp-g2.out; exit 1; else echo "ok: credentials guard (none)"; fi
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(PG_MINIO) --set postgres.backup.objectStore.azure.inheritFromAzureAD=true >$(VERIFY_TMP)/vp-g3.out 2>&1; then echo "FAIL: two credential sources rendered"; exit 1; \
	elif ! grep -q 'got 2' $(VERIFY_TMP)/vp-g3.out; then echo "FAIL: two credential sources failed for the wrong reason"; cat $(VERIFY_TMP)/vp-g3.out; exit 1; else echo "ok: credentials guard (two)"; fi
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(PG_BACKUP) --set postgres.backup.objectStore.destinationPath=s3://b/ --set postgres.backup.objectStore.s3.inheritFromIAMRole=true >$(VERIFY_TMP)/vp-g4.out 2>&1; then echo "FAIL: IRSA without a role annotation rendered"; exit 1; \
	elif ! grep -q 'carries no role' $(VERIFY_TMP)/vp-g4.out; then echo "FAIL: IRSA without a role failed for the wrong reason"; cat $(VERIFY_TMP)/vp-g4.out; exit 1; else echo "ok: IRSA role guard"; fi
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(PG_BACKUP) --set postgres.backup.method=bogus >$(VERIFY_TMP)/vp-g5.out 2>&1; then echo "FAIL: a bogus method rendered"; exit 1; \
	elif ! grep -q 'must be one of: plugin, volumeSnapshot' $(VERIFY_TMP)/vp-g5.out; then echo "FAIL: bogus method failed for the wrong reason"; cat $(VERIFY_TMP)/vp-g5.out; exit 1; else echo "ok: method guard"; fi
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(PG_BACKUP) --set postgres.backup.method=volumeSnapshot >$(VERIFY_TMP)/vp-g6.out 2>&1; then echo "FAIL: volumeSnapshot without a class rendered"; exit 1; \
	elif ! grep -q 'volumeSnapshot.className' $(VERIFY_TMP)/vp-g6.out; then echo "FAIL: volumeSnapshot without a class failed for the wrong reason"; cat $(VERIFY_TMP)/vp-g6.out; exit 1; else echo "ok: snapshot class guard"; fi
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(PG_MINIO) --set postgres.backup.objectStore.retentionPolicy=30 >$(VERIFY_TMP)/vp-g7.out 2>&1; then echo "FAIL: a bad retention rendered"; exit 1; \
	elif ! grep -q 'retentionPolicy' $(VERIFY_TMP)/vp-g7.out; then echo "FAIL: bad retention failed for the wrong reason"; cat $(VERIFY_TMP)/vp-g7.out; exit 1; else echo "ok: retention guard"; fi
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(PG_XP_AWS) --set-string postgres.backup.crossplane.aws.accountId= >$(VERIFY_TMP)/vp-g8.out 2>&1; then echo "FAIL: Crossplane AWS without an account rendered"; exit 1; \
	elif ! grep -q 'crossplane.aws.accountId is required' $(VERIFY_TMP)/vp-g8.out; then echo "FAIL: missing account failed for the wrong reason"; cat $(VERIFY_TMP)/vp-g8.out; exit 1; else echo "ok: Crossplane AWS inputs guard"; fi
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(PG_XP_AWS) --set postgres.backup.objectStore.destinationPath=s3://other-bucket/ >$(VERIFY_TMP)/vp-g9.out 2>&1; then echo "FAIL: a destinationPath outside the Crossplane bucket rendered"; exit 1; \
	elif ! grep -q 'does not point into the Crossplane bucket' $(VERIFY_TMP)/vp-g9.out; then echo "FAIL: foreign destinationPath failed for the wrong reason"; cat $(VERIFY_TMP)/vp-g9.out; exit 1; else echo "ok: Crossplane AWS path guard"; fi
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(PG_XP_AZURE) --set postgres.backup.crossplane.azure.storageAccountName=Bad-Name >$(VERIFY_TMP)/vp-g10.out 2>&1; then echo "FAIL: a bad storage account name rendered"; exit 1; \
	elif ! grep -q '3 to 24 lowercase' $(VERIFY_TMP)/vp-g10.out; then echo "FAIL: bad storage account name failed for the wrong reason"; cat $(VERIFY_TMP)/vp-g10.out; exit 1; else echo "ok: Crossplane Azure name guard"; fi
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(PG_XP_AZURE) --set postgres.backup.crossplane.azure.private=true >$(VERIFY_TMP)/vp-g11.out 2>&1; then echo "FAIL: a private Azure store without a subscription rendered"; exit 1; \
	elif ! grep -q 'subscriptionId' $(VERIFY_TMP)/vp-g11.out; then echo "FAIL: private without subscription failed for the wrong reason"; cat $(VERIFY_TMP)/vp-g11.out; exit 1; else echo "ok: Crossplane Azure private guard"; fi
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(PG_XP_AWS) --set postgres.backup.method=volumeSnapshot --set postgres.backup.volumeSnapshot.className=x >$(VERIFY_TMP)/vp-g12.out 2>&1; then echo "FAIL: Crossplane rendered for the volumeSnapshot method"; exit 1; \
	elif ! grep -q 'method=volumeSnapshot does not use' $(VERIFY_TMP)/vp-g12.out; then echo "FAIL: crossplane+volumeSnapshot failed for the wrong reason"; cat $(VERIFY_TMP)/vp-g12.out; exit 1; else echo "ok: Crossplane vs volumeSnapshot guard"; fi
	@echo "--> kubernetes flavor: no cilium.io object, the CNPG pods keep their unrestricted egress"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(PG_MINIO) --set networkPolicy.flavor=kubernetes >$(VERIFY_TMP)/vp-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vp-k8s.out; exit 1; }
	@if grep -q 'cilium.io' $(VERIFY_TMP)/vp-k8s.out; then echo "FAIL: cilium.io objects render in the kubernetes flavor"; exit 1; else echo "ok: kubernetes flavor"; fi
	@echo "--> postgres.databases: with Substrate on, the Database kagent-pg-substrate and the derived-Secret hook render; the Secret lands in the Cluster's namespace and in ate-system; the CNPG policy admits ate-api-server; the substrate release gets the Secret reference"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(PG_ON) $(SUBSTRATE_ON) >$(VERIFY_TMP)/vp-db.out 2>&1 || { cat $(VERIFY_TMP)/vp-db.out; exit 1; }
	@awk "/^kind: Database$$/,/^---/" $(VERIFY_TMP)/vp-db.out | grep -q '^  name: kagent-pg-substrate$$' || { echo "FAIL: no Database kagent-pg-substrate with Substrate on"; exit 1; }
	@awk "/^  name: kagent-pg-substrate$$/,/^---/" $(VERIFY_TMP)/vp-db.out | grep -q 'name: substrate$$' || { echo "FAIL: the Substrate Database's spec.name is not substrate"; exit 1; }
	@awk "/^  name: kagent-pg-substrate$$/,/^---/" $(VERIFY_TMP)/vp-db.out | grep -q 'databaseReclaimPolicy: retain' || { echo "FAIL: the Substrate Database is not retained"; exit 1; }
	@awk "/^  name: t-postgres-databases$$/,/^---/" $(VERIFY_TMP)/vp-db.out >$(VERIFY_TMP)/vp-db-hook.out
	@grep -q 'helm.sh/hook: post-install,post-upgrade' $(VERIFY_TMP)/vp-db-hook.out || { echo "FAIL: the databases hook is not a post-install,post-upgrade hook"; exit 1; }
	@grep -q 'wait --for=create "secret/$$src"' $(VERIFY_TMP)/vp-db-hook.out || { echo "FAIL: the databases hook does not wait for the CNPG app Secret"; exit 1; }
	@grep -q 'derive "substrate" "substrate" "kagent"' $(VERIFY_TMP)/vp-db-hook.out || { echo "FAIL: the databases hook does not derive the Secret into the Cluster's namespace"; exit 1; }
	@grep -q 'derive "substrate" "substrate" "ate-system"' $(VERIFY_TMP)/vp-db-hook.out || { echo "FAIL: the databases hook does not derive the Secret into ate-system (where ate-api-server reads it)"; exit 1; }
	@awk "/^  name: kagent-pg-cluster$$/,/^---/" $(VERIFY_TMP)/vp-db.out | grep -A1 'app: ate-api-server' | grep -q 'io.kubernetes.pod.namespace: ate-system' || { echo "FAIL: the CNPG policy does not admit ate-api-server from ate-system"; exit 1; }
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set components.flux.enabled=false --set postgres.enabled=true --set substrate.postgres.readWriteConnectionStringSecretRef=null >$(VERIFY_TMP)/vp-db-meta.out 2>&1 || { cat $(VERIFY_TMP)/vp-db-meta.out; exit 1; }
	@for ref in readWriteConnectionStringSecretRef ownerConnectionStringSecretRef; do awk "/^  name: substrate$$/,/^---/" $(VERIFY_TMP)/vp-db-meta.out | grep -A2 "^      $$ref:" | grep -q 'name: kagent-pg-substrate-app' || { echo "FAIL: the meta chart does not derive substrate.postgres.$$ref from the Cluster"; exit 1; }; done
	@if awk "/^  name: substrate$$/,/^---/" $(VERIFY_TMP)/vp-db-meta.out | grep -A12 '^    postgres:' | grep -q '^      enabled:'; then echo "FAIL: substrate.postgres.enabled reached the substrate release, whose chart deploys no PostgreSQL"; exit 1; fi
	@for key in readWriteRole ownerRole; do awk "/^  name: substrate$$/,/^---/" $(VERIFY_TMP)/vp-db-meta.out | grep -q "^      $$key: kagent$$" || { echo "FAIL: the meta chart does not derive substrate.postgres.$$key as the Cluster's application role (kagent)"; exit 1; }; done
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set components.flux.enabled=false --set postgres.enabled=true --set substrate.postgres.readWriteConnectionStringSecretRef=null --set postgres.applicationDatabase.owner=platform >$(VERIFY_TMP)/vp-db-meta-owner.out 2>&1 || { cat $(VERIFY_TMP)/vp-db-meta-owner.out; exit 1; }
	@for key in readWriteRole ownerRole; do awk "/^  name: substrate$$/,/^---/" $(VERIFY_TMP)/vp-db-meta-owner.out | grep -q "^      $$key: platform$$" || { echo "FAIL: substrate.postgres.$$key does not follow postgres.applicationDatabase.owner"; exit 1; }; done
	@if $(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set components.flux.enabled=false --set postgres.enabled=true --set substrate.postgres.ownerRole=postgres >$(VERIFY_TMP)/vp-db-g-role.out 2>&1; then echo "FAIL: a Substrate role other than the Cluster's application role rendered"; exit 1; \
	elif ! grep -q 'runs SET ROLE on every connection' $(VERIFY_TMP)/vp-db-g-role.out; then echo "FAIL: the Substrate role guard failed for the wrong reason"; cat $(VERIFY_TMP)/vp-db-g-role.out; exit 1; else echo "ok: Substrate role guard"; fi
	@for key in connectionString readWriteConnectionString connectionStringSecretRef.name; do \
		if $(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set components.flux.enabled=false --set substrate.postgres.$$key=x >$(VERIFY_TMP)/vp-db-g-conn.out 2>&1; then echo "FAIL: the Substrate chart's removed substrate.postgres.$$key rendered"; exit 1; \
		elif ! grep -q 'is gone from the Substrate chart' $(VERIFY_TMP)/vp-db-g-conn.out; then echo "FAIL: the removed-key guard of substrate.postgres.$$key failed for the wrong reason"; cat $(VERIFY_TMP)/vp-db-g-conn.out; exit 1; fi; \
	done
	@if $(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set components.flux.enabled=false --set substrate.postgres.enabled=true >$(VERIFY_TMP)/vp-db-g-bundled.out 2>&1; then echo "FAIL: substrate.postgres.enabled: true rendered, but the Substrate chart deploys no PostgreSQL"; exit 1; \
	elif ! grep -q 'the Substrate chart deploys no PostgreSQL' $(VERIFY_TMP)/vp-db-g-bundled.out; then echo "FAIL: the bundled-Postgres guard failed for the wrong reason"; cat $(VERIFY_TMP)/vp-db-g-bundled.out; exit 1; else echo "ok: removed Substrate database keys and the bundled Postgres fail"; fi
	@echo "ok: the Substrate database on the Cluster"
	@echo "--> postgres.databases: an installation's own entry renders a Database and a derived Secret; a name that is not an identifier, or the initdb database's, fails"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(PG_ON) --set postgres.databases.sessions-v2.name=sessions_v2 --set 'postgres.databases.sessions-v2.extensions[0]=vector' >$(VERIFY_TMP)/vp-db-own.out 2>&1 || { cat $(VERIFY_TMP)/vp-db-own.out; exit 1; }
	@awk "/^  name: kagent-pg-sessions-v2$$/,/^---/" $(VERIFY_TMP)/vp-db-own.out | grep -q -- '- name: vector' || { echo "FAIL: an own database entry did not render with its extension"; exit 1; }
	@grep -q 'derive "sessions-v2" "sessions_v2" "kagent"' $(VERIFY_TMP)/vp-db-own.out || { echo "FAIL: an own database entry gets no derived Secret"; exit 1; }
	@if grep -q 'kagent-pg-substrate' $(VERIFY_TMP)/vp-db-own.out; then echo "FAIL: the Substrate database renders while the component is off"; exit 1; fi
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(PG_ON) --set postgres.databases.bad.name=Bad-Name >$(VERIFY_TMP)/vp-db-g1.out 2>&1; then echo "FAIL: a database name that is no identifier rendered"; exit 1; \
	elif ! grep -q 'is not a plain PostgreSQL identifier' $(VERIFY_TMP)/vp-db-g1.out; then echo "FAIL: bad database name failed for the wrong reason"; cat $(VERIFY_TMP)/vp-db-g1.out; exit 1; else echo "ok: database name guard"; fi
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(PG_ON) --set postgres.databases.dup.name=kagent >$(VERIFY_TMP)/vp-db-g2.out 2>&1; then echo "FAIL: a database named like the initdb database rendered"; exit 1; \
	elif ! grep -q 'names the initdb database' $(VERIFY_TMP)/vp-db-g2.out; then echo "FAIL: initdb name clash failed for the wrong reason"; cat $(VERIFY_TMP)/vp-db-g2.out; exit 1; else echo "ok: initdb name guard"; fi
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(PG_ON) $(SUBSTRATE_ON) --set 'postgres.databases.substrate.secretNamespaces[0]=elsewhere' >$(VERIFY_TMP)/vp-db-g3.out 2>&1; then echo "FAIL: the Substrate database's Secret rendered without ate-system among its namespaces"; exit 1; \
	elif ! grep -q 'secretNamespaces must include ate-system' $(VERIFY_TMP)/vp-db-g3.out; then echo "FAIL: secretNamespaces guard failed for the wrong reason"; cat $(VERIFY_TMP)/vp-db-g3.out; exit 1; else echo "ok: ate-system Secret guard"; fi
	@echo "--> postgres.substrateDatabase: a fresh Substrate database entry renders its Database and derived Secret next to the retained one, and the meta chart hands ate-api-server its Secret; a key naming no entry, or an entry without ate-system, fails"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(PG_ON) $(SUBSTRATE_ON) $(PG_SUBSTRATE_V2) >$(VERIFY_TMP)/vp-db-v2.out 2>&1 || { cat $(VERIFY_TMP)/vp-db-v2.out; exit 1; }
	@awk "/^  name: kagent-pg-substrate-v2$$/,/^---/" $(VERIFY_TMP)/vp-db-v2.out | grep -q 'name: substrate_v2$$' || { echo "FAIL: no Database kagent-pg-substrate-v2 named substrate_v2"; exit 1; }
	@grep -q 'derive "substrate-v2" "substrate_v2" "ate-system"' $(VERIFY_TMP)/vp-db-v2.out || { echo "FAIL: the databases hook does not derive kagent-pg-substrate-v2-app into ate-system"; exit 1; }
	@awk "/^kind: Database$$/,/^---/" $(VERIFY_TMP)/vp-db-v2.out | grep -q '^  name: kagent-pg-substrate$$' || { echo "FAIL: the previous Substrate Database went with the switch"; exit 1; }
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set components.flux.enabled=false --set postgres.enabled=true --set substrate.postgres.readWriteConnectionStringSecretRef=null $(PG_SUBSTRATE_V2) >$(VERIFY_TMP)/vp-db-v2-meta.out 2>&1 || { cat $(VERIFY_TMP)/vp-db-v2-meta.out; exit 1; }
	@for ref in readWriteConnectionStringSecretRef ownerConnectionStringSecretRef; do awk "/^  name: substrate$$/,/^---/" $(VERIFY_TMP)/vp-db-v2-meta.out | grep -A2 "^      $$ref:" | grep -q 'name: kagent-pg-substrate-v2-app' || { echo "FAIL: the meta chart does not derive substrate.postgres.$$ref from postgres.substrateDatabase"; exit 1; }; done
	@if $(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set components.flux.enabled=false --set postgres.enabled=true --set postgres.substrateDatabase=missing >$(VERIFY_TMP)/vp-db-g5.out 2>&1; then echo "FAIL: the meta chart rendered a postgres.substrateDatabase naming no entry"; exit 1; \
	elif ! grep -q 'postgres.substrateDatabase (missing) names no postgres.databases entry' $(VERIFY_TMP)/vp-db-g5.out; then echo "FAIL: the meta chart's database key guard failed for the wrong reason"; cat $(VERIFY_TMP)/vp-db-g5.out; exit 1; else echo "ok: database key guard (meta)"; fi
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(PG_ON) $(SUBSTRATE_ON) --set postgres.substrateDatabase=missing >$(VERIFY_TMP)/vp-db-g6.out 2>&1; then echo "FAIL: the connectivity chart rendered a postgres.substrateDatabase naming no entry"; exit 1; \
	elif ! grep -q 'postgres.substrateDatabase (missing) names no postgres.databases entry' $(VERIFY_TMP)/vp-db-g6.out; then echo "FAIL: the connectivity chart's database key guard failed for the wrong reason"; cat $(VERIFY_TMP)/vp-db-g6.out; exit 1; else echo "ok: database key guard (connectivity)"; fi
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(PG_ON) $(SUBSTRATE_ON) $(PG_SUBSTRATE_V2) --set 'postgres.databases.substrate-v2.secretNamespaces[0]=elsewhere' >$(VERIFY_TMP)/vp-db-g7.out 2>&1; then echo "FAIL: the fresh Substrate database's Secret rendered without ate-system among its namespaces"; exit 1; \
	elif ! grep -q 'postgres.databases.substrate-v2.secretNamespaces must include ate-system' $(VERIFY_TMP)/vp-db-g7.out; then echo "FAIL: secretNamespaces guard of the fresh entry failed for the wrong reason"; cat $(VERIFY_TMP)/vp-db-g7.out; exit 1; else echo "ok: ate-system Secret guard (fresh entry)"; fi
	@echo "--> postgres off: no Database, no hook; Substrate on an external database by Secret (examples/managed-cloud.yaml): the meta chart forwards the references unchanged; ate-api-server's policy opens :5432 beyond the cluster; no database at all fails"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.kagent.enabled=true $(SUBSTRATE_ON) >$(VERIFY_TMP)/vp-db-off.out 2>&1 || { cat $(VERIFY_TMP)/vp-db-off.out; exit 1; }
	@if grep -qE 'kind: Database|t-postgres-databases' $(VERIFY_TMP)/vp-db-off.out; then echo "FAIL: databases render without the platform Cluster"; exit 1; fi
	@awk "/^  name: substrate-ate-api-server$$/,/^---/" $(VERIFY_TMP)/vp-db-off.out | grep -q 'An external database' || { echo "FAIL: with an external database by Secret, ate-api-server's policy does not open :5432 beyond the cluster"; exit 1; }
	@if grep -q 'app: postgres$$' $(VERIFY_TMP)/vp-db-off.out; then echo "FAIL: a policy still names the bundled Postgres the Substrate chart no longer deploys"; exit 1; fi
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set components.flux.enabled=false --set substrate.postgres.readWriteConnectionStringSecretRef.name=substrate-postgres --set substrate.postgres.ownerConnectionStringSecretRef.name=substrate-postgres >$(VERIFY_TMP)/vp-db-ext.out 2>&1 || { cat $(VERIFY_TMP)/vp-db-ext.out; exit 1; }
	@for ref in readWriteConnectionStringSecretRef ownerConnectionStringSecretRef; do awk "/^  name: substrate$$/,/^---/" $(VERIFY_TMP)/vp-db-ext.out | grep -A2 "^      $$ref:" | grep -q 'name: substrate-postgres' || { echo "FAIL: the meta chart does not forward an external substrate.postgres.$$ref"; exit 1; }; done
	@if $(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set components.flux.enabled=false --set substrate.postgres.readWriteConnectionStringSecretRef=null >$(VERIFY_TMP)/vp-db-g4.out 2>&1; then echo "FAIL: Substrate with no database at all rendered"; exit 1; \
	elif ! grep -q 'control plane has no database, and the Substrate chart deploys none' $(VERIFY_TMP)/vp-db-g4.out; then echo "FAIL: the no-database guard failed for the wrong reason"; cat $(VERIFY_TMP)/vp-db-g4.out; exit 1; else echo "ok: no-database guard"; fi
	@echo "ok: external database by Secret"
	@echo "ok: $@"

.PHONY: verify-kyverno
verify-kyverno: ## Assert the Kyverno PolicyExceptions of Agent Substrate: every Substrate workload — the substrate chart's Deployments and DaemonSet at the pinned build, rendered with the values the meta chart forwards, and the worker pod ate-controller renders for a WorkerPool — is matched by an exception that names exactly the restricted-PSS rules its pod spec violates (computed here), each with its autogen copy; nothing else is excepted; each has a policies.kyverno.io/v1 sibling of the same name referencing exactly its policies, and no CEL exception stands alone; no exception selects app: kagent; the workspaces' CSI companion (giantswarm/agent-platform#889), rendered per preset from its fixture, is held to csi-companion-controller and csi-companion-node the same way, none without the block; vm-manager's Deployment and device plugin DaemonSet, its chart at the version the meta chart resolves with the forwarded values, are held to the connectivity chart's vm-manager and vm-manager-device-plugin exceptions, none with the component off. Network: gsoci.azurecr.io (the substrate and vm-manager charts); needs PyYAML.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 tests/verify-kyverno.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "ok: $@"

# The floor of components.muster.versionRange (tests/floors.py reads it from
# values.yaml), the muster chart version the platform toolset presets are
# rendered through: the presets need the `label:` rule (muster#1168, from
# 5.12.0; a muster before it refuses to start on them), which
# PRESETS_MUSTER_MIN holds the floor to. The customer BOM pins it. The chart
# is pulled anonymously from gsoci to render its ConfigMap with the values the
# meta chart forwards, so the check reads the real schema and template of that
# version, not a copy. Recursive (=), so it is read only when a recipe uses it.
PRESETS_MUSTER_MIN := 5.12.0
PRESETS_MUSTER_VERSION = $(shell $(FLOORS) pin muster)
# The muster chart's own render guards want the OAuth inputs an installation
# supplies; these are placeholders for the render, not part of the assertion.
PRESETS_MUSTER_SETS := --set muster.oauth.server.baseUrl=https://muster.ci.example.com --set muster.oauth.server.dex.issuerUrl=https://dex.ci.example.com --set muster.oauth.server.dex.clientId=platform --set muster.oauth.server.existingSecret=muster-oauth

.PHONY: verify-presets
verify-presets: ## Assert the infrastructure / agent-platform / default toolset presets reach muster: forwarded on its HelmRelease, accepted by the muster chart's own schema, rendered into its ConfigMap.
	@echo "====> $@ ($(CHART_DIR))"
	@echo "--> the muster HelmRelease values carry the presets, selecting by the tool-group label, and default including agent-platform"
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml >$(VERIFY_TMP)/vp-flux.out 2>&1 || { cat $(VERIFY_TMP)/vp-flux.out; exit 1; }
	@python3 tests/verify-toolset-presets.py release-values $(VERIFY_TMP)/vp-flux.out >$(VERIFY_TMP)/vp-muster-values.yaml
	@echo "--> components.muster.versionRange floors at a muster that has the label rule ($(PRESETS_MUSTER_MIN))"
	@$(FLOORS) floor muster --min $(PRESETS_MUSTER_MIN)
	@grep -qF "semver: \"$$($(FLOORS) range muster)\"" $(VERIFY_TMP)/vp-flux.out || { echo "FAIL: the muster OCIRepository does not carry components.muster.versionRange"; exit 1; }
	@echo "ok: forwarded and floored"
	@echo "--> muster $(PRESETS_MUSTER_VERSION) accepts the forwarded values and renders the presets into its ConfigMap"
	@rm -rf $(VERIFY_TMP)/vp-muster-chart && mkdir -p $(VERIFY_TMP)/vp-muster-chart
	@$(HELM) pull oci://gsoci.azurecr.io/charts/giantswarm/muster --version $(PRESETS_MUSTER_VERSION) --untar --untardir $(VERIFY_TMP)/vp-muster-chart >$(VERIFY_TMP)/vp-pull.out 2>&1 || { cat $(VERIFY_TMP)/vp-pull.out; exit 1; }
	@$(HELM) template muster $(VERIFY_TMP)/vp-muster-chart/muster --namespace agent-platform -f $(VERIFY_TMP)/vp-muster-values.yaml $(PRESETS_MUSTER_SETS) --show-only templates/configmap.yaml >$(VERIFY_TMP)/vp-cm.out 2>&1 || { cat $(VERIFY_TMP)/vp-cm.out; exit 1; }
	@python3 tests/verify-toolset-presets.py configmap $(VERIFY_TMP)/vp-cm.out
	@echo "--> a preset that redefines a built-in is refused by the meta chart before it reaches muster"
	@if $(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set-json 'muster.muster.toolsetPresets.full={"include":[{"pattern":"*"}]}' >$(VERIFY_TMP)/vp-builtin.out 2>&1; then \
		echo "FAIL: a toolsetPresets entry named full passed the render"; exit 1; \
	elif ! grep -q "built into muster" $(VERIFY_TMP)/vp-builtin.out; then \
		echo "FAIL: the built-in guard failed for the wrong reason"; cat $(VERIFY_TMP)/vp-builtin.out; exit 1; \
	else echo "ok: built-in names refused"; fi
	@echo "--> a preset that includes one nobody defines is refused by the meta chart before it reaches muster"
	@if $(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set-json 'muster.muster.toolsetPresets.agent-platform=null' >$(VERIFY_TMP)/vp-dangling.out 2>&1; then \
		echo "FAIL: default passed the render without the preset it includes"; exit 1; \
	elif ! grep -q 'default includes the preset "agent-platform"' $(VERIFY_TMP)/vp-dangling.out; then \
		echo "FAIL: the include guard failed for the wrong reason"; cat $(VERIFY_TMP)/vp-dangling.out; exit 1; \
	else echo "ok: a dangling include refused"; fi
	@echo "--> presets that include each other in a circle are refused by the meta chart before they reach muster"
	@if $(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set-json 'muster.muster.toolsetPresets.default.include=[{"preset":"mine"}]' --set-json 'muster.muster.toolsetPresets.mine={"include":[{"preset":"default"}]}' >$(VERIFY_TMP)/vp-cycle.out 2>&1; then \
		echo "FAIL: a circle of includes passed the render"; exit 1; \
	elif ! grep -q 'default -> mine -> default' $(VERIFY_TMP)/vp-cycle.out; then \
		echo "FAIL: the circle guard failed for the wrong reason"; cat $(VERIFY_TMP)/vp-cycle.out; exit 1; \
	else echo "ok: a circle of includes refused"; fi
	@echo "--> the preset default cannot be removed, alone or with the whole map; an empty preset is one"
	@for gone in 'muster.muster.toolsetPresets.default=null' 'muster.muster.toolsetPresets=null'; do \
		if $(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set-json "$$gone" >$(VERIFY_TMP)/vp-nodefault.out 2>&1; then \
			echo "FAIL: $$gone passed the render"; exit 1; \
		elif ! grep -q 'has no preset default' $(VERIFY_TMP)/vp-nodefault.out; then \
			echo "FAIL: $$gone failed for the wrong reason"; cat $(VERIFY_TMP)/vp-nodefault.out; exit 1; fi; \
	done
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set-json 'muster.muster.toolsetPresets.empty={}' --set-json 'muster.muster.toolsetPresets.mine={"include":[{"preset":"empty"}]}' >$(VERIFY_TMP)/vp-empty.out 2>&1 || { cat $(VERIFY_TMP)/vp-empty.out; exit 1; }
	@echo "ok: default stays, an include of an empty preset renders"
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set-json 'muster.muster.toolsetPresets.default.include=[]' >$(VERIFY_TMP)/vp-nothing.out 2>&1 || { cat $(VERIFY_TMP)/vp-nothing.out; exit 1; }
	@python3 tests/verify-toolset-presets.py empty-default $(VERIFY_TMP)/vp-nothing.out
	@echo "ok: an installation can empty default"
	@echo "--> the presets carry their icons (toolsetPresets.<name>.icon)"
	@python3 tests/verify-toolset-presets.py icons $(VERIFY_TMP)/vp-flux.out
	@echo "ok: presets reach muster's config"

.PHONY: verify-mirror
verify-mirror: ## Assert the air-gapped mirror (giantswarm/agent-platform#1259): unset, every source renders as written with no secretRef/certSecretRef; gitops.mirror.registry set, no gsoci.azurecr.io reference is left in the meta render but the bundled engine's two images (none with flux-engine's own keys set), every OCIRepository (components and self-management) on the mirror with its secretRef and certSecretRef, the hook images on it, the path kept, a per-source key on another registry left as written, numbers unchanged; a mirror with a scheme or a path fails naming the key; the serving slice's connectivity release receives modelServing.runtimeImages.registry and modelImages.registry (an own modelImages.registry stands), and the connectivity chart publishes every preset's runtime and OCI model image on that host; a malformed runtime registry fails naming the key. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@HELM=$(HELM) python3 tests/verify-mirror.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-auto
verify-auto: ## Assert the cluster-shape knobs: `auto` resolves by served API group once, the fleet shape equals the explicit fleet values byte for byte, the vanilla shape has no Kyverno / Cilium / monitor / Envoy-only object, every component copy follows the one detection, explicit values win.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 tests/verify-cluster-shape.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "ok: $@"

# The standalone umbrella's wiring, ported into the connectivity chart behind the
# component toggles the meta chart forwards: the Backstage app-config surface
# (components.backstage), the mcp-kubernetes MCPServer registration
# (components.mcp-kubernetes), the KServe/vLLM model serving layer
# (components.modelServing, a feature switch with no chart, on the
# kserve-llmisvc-crd + kserve-llmisvc-resources components) and the llm-d
# controller's guards and network policy. The quick-start inputs Backstage takes by design: global.domain,
# global.identity and a public Gateway for its route.
WIRING_QUICKSTART := --set global.domain=ci.example.com --set global.identity.issuerUrl=https://dex.ci.example.com --set global.identity.clientId=agent-platform --set global.identity.existingSecret=agent-platform-idp --set 'global.gatewayApi.parentRefs[0].name=giantswarm-default' --set 'global.gatewayApi.parentRefs[0].namespace=envoy-gateway-system'
WIRING_BACKSTAGE := $(VM) --namespace agent-platform $(WIRING_QUICKSTART) --set components.backstage.enabled=true
WIRING_SERVING := $(VM) --namespace agent-platform --set components.modelServing.enabled=true --set components.kserve-llmisvc-crd.enabled=true --set components.kserve-llmisvc-resources.enabled=true
# The fleet-shape render with every toggle of this slice off: byte-identical to origin/main's.
WIRING_OFF := $(VM) --namespace agent-platform --set components.kagent.enabled=true
# The Backstage app pods' own policy. WIRING_BACKSTAGE already carries the
# portal's quick-start inputs, the front Gateway its route attaches to among
# them; the agentgateway-* mode gives muster's leg a data plane to name.
WIRING_BACKSTAGE_NETPOL := $(WIRING_BACKSTAGE) --set 'ingress.parentRefs[0].namespace=envoy-gateway-system'
# The same, with the portal on its own database: an egress leg the default
# sqlite engine does not render.
WIRING_BACKSTAGE_NETPOL_FULL := $(WIRING_BACKSTAGE_NETPOL) --set backstage.database.engine=postgresql
# The same, with the chart owning the edge: the portal's route then attaches to
# the agentgateway data plane, not to the front Gateway.
WIRING_BACKSTAGE_NETPOL_EDGE := $(WIRING_BACKSTAGE_NETPOL) --set gatewayApi.gateway.create=true --set gatewayApi.gateway.tls.secretName=wildcard-tls --set ingress.parentRefs=null
# The platform Postgres Cluster's placement and pull secrets.
WIRING_PG := $(VM) --namespace agent-platform --set postgres.enabled=true
WIRING_PG_SET := $(WIRING_PG) --set 'postgres.imagePullSecrets[0].name=mirror-pull-secret' --set postgres.affinity.enablePodAntiAffinity=true --set postgres.affinity.topologyKey=topology.kubernetes.io/zone
# Every wired component on: the render the app-config assertions read.
WIRING_BACKSTAGE_FULL := $(WIRING_BACKSTAGE) --set components.kagent.enabled=true --set kagent.controllerRoute.enabled=true --set components.model-manager.enabled=true --set model-manager.ollama.endpoint=http://10.0.0.1:11434 --set gateway.jwksEgress.enabled=true
# The controller's JWKS egress: an agentgateway-* mode with the kagent controller
# route and its JWT policy on. JWKS_INCLUSTER keeps values.yaml's in-cluster host
# (dex.giantswarm.svc.cluster.local), which gateway.jwksEgress covers alone;
# JWKS_EXTERNAL points the same route at a Google-shaped host, which no
# in-cluster rule can reach, on 443 and with no jwks.tls key: the port implies
# TLS.
JWKS_BASE := $(VM) --namespace agent-platform --set components.kagent.enabled=true --set global.domain=ci.example.com --set kagent.controllerRoute.enabled=true --set kagent.controllerRoute.jwtAuthentication.enabled=true
JWKS_INCLUSTER := $(JWKS_BASE) --set global.identity.issuerUrl=https://dex.ci.example.com --set gateway.jwksEgress.enabled=true
# Nothing external at all: the platform's issuer in-cluster too (giantswarm/agent-platform#505
# admits global.identity.issuerUrl's host from the controller policy, so a public issuer is an
# external target whatever the routes name). This is the shape held against GOLDEN_REF.
JWKS_ISSUER_INCLUSTER := $(JWKS_BASE) --set global.identity.issuerUrl=https://dex.giantswarm.svc.cluster.local:5556 --set gateway.jwksEgress.enabled=true --set 'networkPolicy.identityProvider.inClusterPeers[0].namespace=giantswarm' --set 'networkPolicy.identityProvider.inClusterPeers[0].matchLabels.app=dex' --set 'networkPolicy.identityProvider.inClusterPeers[0].ports[0]=5556'
# The platform's release beside a serving slice: the controller on, no route with a JWT policy
# of its own (kagent off), a public issuer. The slice's models policy in another namespace
# takes that issuer on 443, and only this release's policy governs the controller.
JWKS_PLATFORM := $(VM) --namespace agent-platform --set global.domain=ci.example.com --set global.identity.issuerUrl=https://dex.ci.example.com
JWKS_EXTERNAL := $(JWKS_BASE) --set global.identity.issuerUrl=https://accounts.google.com --set kagent.controllerRoute.jwtAuthentication.jwks.host=www.googleapis.com --set kagent.controllerRoute.jwtAuthentication.jwks.port=443
# The controller policy of one render, isolated from the rest of the manifest.
CTRL_POLICY := awk '/^  name: agent-platform-connectivity-controller$$/{f=1} f&&/^---$$/{exit} f'

.PHONY: verify-wiring
verify-wiring: ## Assert the standalone's ported wiring: toggles off = no object; on = the Backstage app-config (one-value identity), route and config-reload hook, the mcp-kubernetes MCPServer (OAuth, the grant scope and pin of mcpServer.auth, kube audience), the model serving objects on the kserve components and the guard without them, the KServe controller policies; the meta chart forwards the blocks, omits the wiring keys and renders no release for the switch.
	@echo "====> $@ ($(CONNECTIVITY_DIR), $(CHART_DIR))"
	@echo "--> toggles off: none of the ported objects renders"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_OFF) >$(VERIFY_TMP)/vw-off.out 2>&1 || { cat $(VERIFY_TMP)/vw-off.out; exit 1; }
	@for pattern in 'agent-platform-backstage-app-config' 'kind: MCPServer' 'serving.kserve.io' 'agent-platform-model-serving' 'name: hf-cache' 'kserve-controller' 'backstage-config-reload' 'kind: Job'; do \
		if grep -q -- "$$pattern" $(VERIFY_TMP)/vw-off.out; then echo "FAIL: toggles off but the render contains $$pattern"; exit 1; fi; \
	done
	@echo "ok: inert while off"
	@echo "--> Backstage on: the app-config ConfigMap the backstage: block mounts, derived from the platform's values"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_BACKSTAGE_FULL) >$(VERIFY_TMP)/vw-bs.out 2>&1 || { cat $(VERIFY_TMP)/vw-bs.out; exit 1; }
	@awk '/^kind: ConfigMap$$/,/^---/' $(VERIFY_TMP)/vw-bs.out | awk '/name: agent-platform-backstage-app-config$$/,/^---/' >$(VERIFY_TMP)/vw-bs-cm.out
	@[ -s $(VERIFY_TMP)/vw-bs-cm.out ] || { echo "FAIL: no ConfigMap agent-platform-backstage-app-config (the backstage: block's extraAppConfig mounts exactly this name)"; exit 1; }
	@for pattern in 'baseUrl: https://backstage.ci.example.com' 'metadataUrl: https://dex.ci.example.com/.well-known/openid-configuration' 'clientId: agent-platform' 'url: https://muster.ci.example.com/mcp' 'baseDomain: ci.example.com' '^        agent-platform:$$' 'name: agent-platform$$' 'fluxServiceAccountName: kagent-flux' 'apiBaseUrl: https://agentgateway.ci.example.com$$' 'https://avatars.ci.example.com' 'repositories:'; do \
		grep -q -- "$$pattern" $(VERIFY_TMP)/vw-bs-cm.out || { echo "FAIL: the Backstage app-config lacks $$pattern"; exit 1; }; \
	done
	@if grep -q 'client: pg' $(VERIFY_TMP)/vw-bs-cm.out; then echo "FAIL: the pg database block rendered with the chart's sqlite default"; exit 1; fi
	@if grep -qE '^ +modelManager:$$|apiBaseUrl: .*/model-manager$$' $(VERIFY_TMP)/vw-bs-cm.out; then echo "FAIL: the portal's app-config carries a model-manager entry under agentPlatform with model-manager on; the portal reaches model-manager through muster as the person (giantswarm/backstage#2294) and reads no such key"; exit 1; fi
	@if grep -q 'musterMcpUrl' $(VERIFY_TMP)/vw-bs-cm.out; then echo "FAIL: agentPlatform.musterMcpUrl is back in the portal's app-config — the Dev Portal reads no such key (create_agent takes no muster argument); where muster is reaches agent-manager as muster.url (verify-identity)"; exit 1; fi
	@grep -q 'configMapRef: agent-platform-backstage-app-config' $(CHART_DIR)/values.yaml || { echo "FAIL: the meta chart's backstage: block no longer mounts the ConfigMap this chart renders"; exit 1; }
	@echo "ok: app-config"
	@echo "--> Organizations in the portal follow agentPlatformOrganizations.enabled"
	@for enabled in false true; do \
		$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_BACKSTAGE_FULL) -f $(CONNECTIVITY_DIR)/ci/test-substrate-values.yaml -f $(CONNECTIVITY_DIR)/ci/test-llm-routing-values.yaml -f $(OPERATOR_VALUES) --api-versions admissionregistration.k8s.io/v1/MutatingAdmissionPolicy --set agentPlatformOrganizations.enabled=$$enabled >$(VERIFY_TMP)/vw-bs-orgs-$$enabled.out 2>&1 || { cat $(VERIFY_TMP)/vw-bs-orgs-$$enabled.out; exit 1; }; \
		grep -A1 '^      organizations:$$' $(VERIFY_TMP)/vw-bs-orgs-$$enabled.out | grep -q "^        enabled: $$enabled$$" || { echo "FAIL: agentPlatform.organizations.enabled does not follow agentPlatformOrganizations.enabled=$$enabled"; exit 1; }; \
	done
	@echo "--> the one-value identity: renaming kagent.fluxServiceAccountName renames the portal's agentPlatform.fluxServiceAccountName; kagent off drops it"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_BACKSTAGE) --set components.kagent.enabled=true --set kagent.fluxServiceAccountName=tenant-x 2>/dev/null | grep -q 'fluxServiceAccountName: tenant-x' || { echo "FAIL: the app-config does not follow kagent.fluxServiceAccountName"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_BACKSTAGE) >$(VERIFY_TMP)/vw-bs-nokagent.out 2>&1 || { cat $(VERIFY_TMP)/vw-bs-nokagent.out; exit 1; }
	@if grep -q 'fluxServiceAccountName' $(VERIFY_TMP)/vw-bs-nokagent.out; then echo "FAIL: agentPlatform.fluxServiceAccountName rendered with kagent off"; exit 1; fi
	@grep -A1 '^      organizations:$$' $(VERIFY_TMP)/vw-bs-nokagent.out | grep -q '^        enabled: false$$' || { echo "FAIL: the portal must disable Organizations with the switch off, including with kagent off"; exit 1; }
	@echo "ok: one-value identity"
	@echo "--> Backstage on: the route, the pg block, the installation name, the config-reload hook and its network policy in both flavors"
	@awk '/^kind: HTTPRoute$$/,/^---/' $(VERIFY_TMP)/vw-bs.out | awk '/^  name: backstage$$/,/^---/' >$(VERIFY_TMP)/vw-bs-route.out
	@grep -q '"backstage.ci.example.com"' $(VERIFY_TMP)/vw-bs-route.out || { echo "FAIL: the Backstage HTTPRoute lacks the derived hostname"; exit 1; }
	@grep -q 'name: giantswarm-default' $(VERIFY_TMP)/vw-bs-route.out || { echo "FAIL: the Backstage HTTPRoute does not attach to global.gatewayApi.parentRefs"; exit 1; }
	@grep -A1 'backendRefs:' $(VERIFY_TMP)/vw-bs-route.out | grep -q 'name: backstage' || { echo "FAIL: the Backstage HTTPRoute does not target the backstage Service"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_BACKSTAGE) --set backstage.database.engine=postgresql --set backstage.installationName=lab --set backstage.hostname=portal.example.org 2>/dev/null >$(VERIFY_TMP)/vw-bs-pg.out
	@grep -q 'client: pg' $(VERIFY_TMP)/vw-bs-pg.out || { echo "FAIL: backstage.database.engine=postgresql did not render the pg block"; exit 1; }
	@grep -q '^        lab:$$' $(VERIFY_TMP)/vw-bs-pg.out || { echo "FAIL: backstage.installationName does not key gs.installations"; exit 1; }
	@grep -q 'url: https://muster.ci.example.com/mcp' $(VERIFY_TMP)/vw-bs-pg.out && grep -q '"portal.example.org"' $(VERIFY_TMP)/vw-bs-pg.out || { echo "FAIL: backstage.hostname override lost"; exit 1; }
	@awk '/^kind: Job$$/,/^---/' $(VERIFY_TMP)/vw-bs.out >$(VERIFY_TMP)/vw-bs-job.out
	@grep -q 'helm.sh/hook: post-install,post-upgrade' $(VERIFY_TMP)/vw-bs-job.out || { echo "FAIL: the config-reload Job is not a post-install/post-upgrade hook"; exit 1; }
	@grep -q -- '--selector=app=backstage' $(VERIFY_TMP)/vw-bs-job.out || { echo "FAIL: the config-reload Job does not select the Backstage Deployment by label (a missing Deployment must be a no-op)"; exit 1; }
	@grep -qE 'AGENT_PLATFORM_APP_CONFIG_CHECKSUM=[0-9a-f]{64}' $(VERIFY_TMP)/vw-bs-job.out || { echo "FAIL: the config-reload Job carries no app-config checksum"; exit 1; }
	@grep -q -- '--field-manager=agent-platform-config-reload' $(VERIFY_TMP)/vw-bs-job.out || { echo "FAIL: the config-reload Job stamps under kubectl's default field manager kubectl-set, the mark of a hand's edit"; exit 1; }
	@echo "--> the checksum covers the app-config data only: a chart-version bump keeps it, an app-config change moves it (#424)"
	@rm -rf $(VERIFY_TMP)/vw-bs-vbump && cp -r $(CONNECTIVITY_DIR) $(VERIFY_TMP)/vw-bs-vbump && sed -i.bak 's/^version: .*/version: 0.0.0-verify/' $(VERIFY_TMP)/vw-bs-vbump/Chart.yaml && rm $(VERIFY_TMP)/vw-bs-vbump/Chart.yaml.bak
	@$(HELM) template t $(VERIFY_TMP)/vw-bs-vbump $(WIRING_BACKSTAGE_FULL) >$(VERIFY_TMP)/vw-bs-vbump.out 2>&1 || { cat $(VERIFY_TMP)/vw-bs-vbump.out; exit 1; }
	@grep -q 'helm.sh/chart: "agent-platform-connectivity-0.0.0-verify"' $(VERIFY_TMP)/vw-bs-vbump.out || { echo "FAIL: the version bump did not reach the rendered labels (the assertion below would pass vacuously)"; exit 1; }
	@base=$$(grep -o 'AGENT_PLATFORM_APP_CONFIG_CHECKSUM=[0-9a-f]*' $(VERIFY_TMP)/vw-bs-job.out); \
	bump=$$(grep -o 'AGENT_PLATFORM_APP_CONFIG_CHECKSUM=[0-9a-f]*' $(VERIFY_TMP)/vw-bs-vbump.out); \
	[ "$$base" = "$$bump" ] || { echo "FAIL: the app-config checksum moved on a chart-version bump alone ($$base vs $$bump): every release would roll the portal"; exit 1; }; \
	for change in 'backstage.installationName=other' 'kagent.fluxServiceAccountName=tenant-x' 'global.identity.issuerUrl=https://idp.example.org'; do \
		moved=$$($(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_BACKSTAGE_FULL) --set "$$change" 2>/dev/null | grep -o 'AGENT_PLATFORM_APP_CONFIG_CHECKSUM=[0-9a-f]*'); \
		[ -n "$$moved" ] && [ "$$moved" != "$$base" ] || { echo "FAIL: the app-config checksum did not move on --set $$change"; exit 1; }; \
	done
	@echo "ok: checksum follows the app-config data only"
	@grep -q 'kind: CiliumNetworkPolicy' $(VERIFY_TMP)/vw-bs.out && grep -q 'agent-platform-connectivity-backstage-config-reload' $(VERIFY_TMP)/vw-bs.out || { echo "FAIL: no cilium policy for the config-reload Job"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_BACKSTAGE) --set networkPolicy.flavor=kubernetes 2>/dev/null | awk '/^kind: NetworkPolicy$$/,/^---/' | grep -q 'agent-platform-connectivity-backstage-config-reload' || { echo "FAIL: no kubernetes policy for the config-reload Job"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_BACKSTAGE) --set backstage.configReload.enabled=false >$(VERIFY_TMP)/vw-bs-noreload.out 2>&1 || { cat $(VERIFY_TMP)/vw-bs-noreload.out; exit 1; }
	@if grep -q 'backstage-config-reload' $(VERIFY_TMP)/vw-bs-noreload.out; then echo "FAIL: configReload.enabled=false still renders the hook"; exit 1; fi
	@echo "ok: route, pg block, installation name, config-reload hook"
	@echo "--> Backstage on without global.domain fails, naming it"
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.backstage.enabled=true --set global.identity.issuerUrl=https://dex.ci.example.com --set 'global.gatewayApi.parentRefs[0].name=gw' --set 'global.gatewayApi.parentRefs[0].namespace=gw-system' >$(VERIFY_TMP)/vw-bs-nodomain.out 2>&1; then \
		echo "FAIL: Backstage on with no global.domain rendered"; exit 1; \
	elif ! grep -q "global.domain is empty" $(VERIFY_TMP)/vw-bs-nodomain.out; then \
		echo "FAIL: the Backstage domain guard failed for the wrong reason"; cat $(VERIFY_TMP)/vw-bs-nodomain.out; exit 1; \
	else echo "ok: Backstage domain guard"; fi
	@echo "--> mcp-kubernetes on: the MCPServer with OAuth, a per-server access token, a subject-scoped grant and the kube audience; OAuth off drops the auth block; an empty audience drops requiredAudiences; muster off drops the CR"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --namespace agent-platform --set components.mcp-kubernetes.enabled=true >$(VERIFY_TMP)/vw-mcpk.out 2>&1 || { cat $(VERIFY_TMP)/vw-mcpk.out; exit 1; }
	@awk '/^kind: MCPServer$$/,/^---/' $(VERIFY_TMP)/vw-mcpk.out >$(VERIFY_TMP)/vw-mcpk-cr.out
	@for pattern in '^  name: mcp-kubernetes$$' 'muster.giantswarm.io/type: mcp-kubernetes' 'agent-platform.giantswarm.io/tool-group: infrastructure' 'url: http://mcp-kubernetes.agent-platform.svc.cluster.local:8080/mcp' 'type: oauth' 'forwardToken: false' 'grantScope: subject' '- dex-k8s-authenticator'; do \
		grep -q -- "$$pattern" $(VERIFY_TMP)/vw-mcpk-cr.out || { echo "FAIL: the mcp-kubernetes MCPServer lacks $$pattern"; exit 1; }; \
	done
	@if grep -q 'authorizationServer' $(VERIFY_TMP)/vw-mcpk-cr.out; then echo "FAIL: the mcp-kubernetes MCPServer pins an authorization server mcp-kubernetes.mcpServer.auth does not set"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --namespace agent-platform --set components.mcp-kubernetes.enabled=true --set mcp-kubernetes.mcpServer.auth.authorizationServer.issuer=https://k8s-mcp.ci.example.com --set mcp-kubernetes.mcpServer.auth.authorizationServer.grantScope=subject 2>/dev/null | awk '/^kind: MCPServer$$/,/^---/' >$(VERIFY_TMP)/vw-mcpk-pin.out
	@grep -A2 '^    authorizationServer:' $(VERIFY_TMP)/vw-mcpk-pin.out | grep -q 'issuer: https://k8s-mcp.ci.example.com' || { echo "FAIL: mcp-kubernetes.mcpServer.auth.authorizationServer is not rendered as written"; cat $(VERIFY_TMP)/vw-mcpk-pin.out; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --namespace agent-platform --set components.mcp-kubernetes.enabled=true --set mcp-kubernetes.mcpServer.auth.grantScope= 2>/dev/null | awk '/^kind: MCPServer$$/,/^---/' | grep -q 'grantScope' && { echo "FAIL: an empty mcp-kubernetes.mcpServer.auth.grantScope still renders one"; exit 1; } || true
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.mcp-kubernetes.enabled=true --set mcp-kubernetes.mcpKubernetes.oauth.enabled=false 2>/dev/null | awk '/^kind: MCPServer$$/,/^---/' >$(VERIFY_TMP)/vw-mcpk-noauth.out
	@if grep -q 'forwardToken' $(VERIFY_TMP)/vw-mcpk-noauth.out; then echo "FAIL: the MCPServer carries an auth block with the server's OAuth off"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.mcp-kubernetes.enabled=true --set mcp-kubernetes.kubernetesAudience= 2>/dev/null | awk '/^kind: MCPServer$$/,/^---/' >$(VERIFY_TMP)/vw-mcpk-noaud.out
	@if grep -q 'requiredAudiences' $(VERIFY_TMP)/vw-mcpk-noaud.out; then echo "FAIL: an empty kubernetesAudience still renders requiredAudiences"; exit 1; fi
	@grep -q 'forwardToken: false' $(VERIFY_TMP)/vw-mcpk-noaud.out || { echo "FAIL: the auth block went with the audience"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.mcp-kubernetes.enabled=true --set components.muster.enabled=false >$(VERIFY_TMP)/vw-mcpk-nomuster.out 2>&1 || { cat $(VERIFY_TMP)/vw-mcpk-nomuster.out; exit 1; }
	@if grep -q 'kind: MCPServer' $(VERIFY_TMP)/vw-mcpk-nomuster.out; then echo "FAIL: the MCPServer renders with muster off (no CRD to map to)"; exit 1; fi
	@echo "ok: mcp-kubernetes MCPServer"
	@echo "--> modelServing on without the llm-d components (and no LLMInferenceService API) fails, naming the toggles; requireApi=false and a served API pass; the classic keys are refused"
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.modelServing.enabled=true >$(VERIFY_TMP)/vw-ms-guard.out 2>&1; then \
		echo "FAIL: modelServing rendered without the llm-d control plane"; exit 1; \
	elif ! grep -q "turn on components.kserve-llmisvc-crd, components.kserve-llmisvc-resources and components.kserve-runtime-configs" $(VERIFY_TMP)/vw-ms-guard.out; then \
		echo "FAIL: the modelServing guard failed for the wrong reason"; cat $(VERIFY_TMP)/vw-ms-guard.out; exit 1; \
	else echo "ok: modelServing needs the llm-d components"; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.modelServing.enabled=true --set modelServing.kserve.requireApi=false >/dev/null 2>&1 || { echo "FAIL: modelServing.kserve.requireApi=false must skip the check"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.modelServing.enabled=true --api-versions serving.kserve.io/v1alpha2 >/dev/null 2>&1 || { echo "FAIL: a cluster that serves the LLMInferenceService API must satisfy the guard without the components"; exit 1; }
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.modelServing.enabled=true --api-versions serving.kserve.io/v1alpha1 --api-versions serving.kserve.io/v1beta1 >/dev/null 2>&1; then echo "FAIL: the classic KServe APIs alone must not satisfy the llm-d guard"; exit 1; fi
	$(call managers_must_fail,classic modelServing.runtime refused,$(WIRING_SERVING) --set modelServing.runtime.name=kserve-vllm,its keys are refused: modelServing.runtime)
	$(call managers_must_fail,classic additionalRuntimes refused,$(WIRING_SERVING) --set-json 'modelServing.additionalRuntimes=[{"name":"x"}]',modelServing.additionalRuntimes)
	$(call managers_must_fail,classic networkPolicy.predictor refused,$(WIRING_SERVING) --set modelServing.networkPolicy.predictor.port=8080,modelServing.networkPolicy.predictor)
	$(call managers_must_fail,classic serving.timeoutSeconds refused,$(WIRING_SERVING) --set modelServing.serving.timeoutSeconds=1800,modelServing.serving.timeoutSeconds)
	$(call managers_must_fail,classic components.kserve-resources refused,$(WIRING_SERVING) --set components.kserve-resources.enabled=true,its keys are refused: components.kserve-resources)
	$(call managers_must_fail,classic kserve-crd values block refused by the schema,$(WIRING_SERVING) --set kserve-crd.crd.keep=true,kserve-crd.*not allowed)
	@echo "ok: modelServing prerequisite guard; the classic keys are refused naming them"
	@echo "--> modelServing + llm-d components on (fleet shape, kagent on): namespace, discovery ConfigMap, presets, chat template, the cache claim's hook Job (no PVC object: #483) and its identity, the two Kyverno policies, the cilium policies incl. the agent egress, the llm-d controller policy; no serving.kserve.io object"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_SERVING) --set components.kagent.enabled=true >$(VERIFY_TMP)/vw-ms.out 2>&1 || { cat $(VERIFY_TMP)/vw-ms.out; exit 1; }
	@for pattern in '^  name: agent-platform-model-serving$$' '^  name: t-model-serving-cache$$' 'helm.sh/hook: post-install,post-upgrade' '"kind":"PersistentVolumeClaim"' '"name":"hf-cache","namespace":"model-serving"' 'kubectl apply --server-side' 'resources: \["persistentvolumeclaims"\]' 'agent-platform-serving-preset-qwen3-8-27b' 'agent-platform-serving-preset-gemma-4-12b' 'name: agent-platform-chat-template-qwen3-8-27b' '^  name: model-serving$$' 'kind: Namespace' 'name: agent-platform-connectivity-model-serving-pods' 'name: agent-platform-connectivity-model-serving-deployments' 'redirectPolicy: true' 'name: agent-platform-connectivity-model-serving-llmisvc-workload$$' 'name: agent-platform-connectivity-model-serving-download$$' 'name: agent-platform-connectivity-kagent-agents-to-model-serving' 'matchName: huggingface.co' 'matchPattern: "\*"' '- remote-node' 'name: agent-platform-connectivity-llmisvc-controller' 'control-plane: llmisvc-controller-manager' 'flavor: cilium' 'preset-source: "shipped"'; do \
		grep -q -e "$$pattern" $(VERIFY_TMP)/vw-ms.out || { echo "FAIL: the model serving render lacks $$pattern"; exit 1; }; \
	done
	@if grep -qE 'serving\.kserve\.io|ClusterServingRuntime|kind: InferenceService|kserve-controller-manager|spec\.runtime|^      runtimes?:' $(VERIFY_TMP)/vw-ms.out; then echo "FAIL: the serving render carries a classic serving object or key"; grep -nE 'serving\.kserve\.io|ClusterServingRuntime|InferenceService|kserve-controller-manager|runtimes?:' $(VERIFY_TMP)/vw-ms.out | head; exit 1; fi
	@want=$$(ls $(CONNECTIVITY_DIR)/files/model-serving/presets/*.yaml | wc -l | tr -d ' '); got=$$(grep -c 'agent-platform.giantswarm.io/serving-preset: "true"' $(VERIFY_TMP)/vw-ms.out); [ "$$got" = "$$want" ] || { echo "FAIL: expected the $$want shipped presets (one per file), got $$got"; exit 1; }
	@if grep -q 'kind: NetworkPolicy' $(VERIFY_TMP)/vw-ms.out; then echo "FAIL: a kubernetes NetworkPolicy rendered under the cilium flavor"; exit 1; fi
	@if grep -q '^kind: PersistentVolumeClaim' $(VERIFY_TMP)/vw-ms.out; then echo "FAIL: the cache claim rendered as a release resource (Helm's wait would wait for a Bind only the first predictor brings: #483)"; exit 1; fi
	@echo "ok: model serving fleet shape"
	@echo "--> the vanilla shape (no served API groups): kubernetes policies, no Kyverno object, no Cilium object; policies.enabled=true without Kyverno fails"
	@$(HELM) template t $(CONNECTIVITY_DIR) --set 'ingress.parentRefs[0].name=x' --namespace agent-platform --set components.modelServing.enabled=true --set components.kserve-llmisvc-crd.enabled=true --set components.kserve-llmisvc-resources.enabled=true --set components.kagent.enabled=true >$(VERIFY_TMP)/vw-ms-vanilla.out 2>&1 || { cat $(VERIFY_TMP)/vw-ms-vanilla.out; exit 1; }
	@if grep -qE 'kyverno.io|cilium.io' $(VERIFY_TMP)/vw-ms-vanilla.out; then echo "FAIL: the vanilla render carries a Kyverno or Cilium object"; exit 1; fi
	@for pattern in 'name: agent-platform-connectivity-model-serving-llmisvc-workload-ingress' 'name: agent-platform-connectivity-model-serving-llmisvc-workload-egress' 'name: agent-platform-connectivity-model-serving-download-egress' 'name: agent-platform-connectivity-llmisvc-controller' 'redirectPolicy: false' 'flavor: kubernetes' 'Hugging Face: vanilla NetworkPolicy has no FQDN selector'; do \
		grep -q -e "$$pattern" $(VERIFY_TMP)/vw-ms-vanilla.out || { echo "FAIL: the vanilla model serving render lacks $$pattern"; exit 1; }; \
	done
	@if $(HELM) template t $(CONNECTIVITY_DIR) --set 'ingress.parentRefs[0].name=x' --set components.modelServing.enabled=true --set components.kserve-llmisvc-crd.enabled=true --set components.kserve-llmisvc-resources.enabled=true --set modelServing.policies.enabled=true >$(VERIFY_TMP)/vw-ms-pol.out 2>&1; then \
		echo "FAIL: modelServing.policies.enabled=true without Kyverno rendered"; exit 1; \
	elif ! grep -q "modelServing.policies.enabled is true but kyvernoPolicies.enabled resolves to false" $(VERIFY_TMP)/vw-ms-pol.out; then \
		echo "FAIL: the policies guard failed for the wrong reason"; cat $(VERIFY_TMP)/vw-ms-pol.out; exit 1; \
	else echo "ok: vanilla shape + policies guard"; fi
	@echo "--> presets: a values preset replaces a shipped one, an existing claim drops the PVC, shippedPresets.enabled=false drops the set, a bad preset fails"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_SERVING) --set-json 'modelServing.presets=[{"apiVersion":"agent-platform.giantswarm.io/v1alpha1","kind":"ServingPreset","metadata":{"name":"gemma-4-12b"},"spec":{"displayName":"Overridden","model":{"id":"google/gemma-4-12B-it-qat-w4a16-ct","storageUri":"oci://gsoci.azurecr.io/giantswarm/models/gemma-4-12b-qat-w4a16:1d2c2d7f2466"},"chatTemplate":{"content":"{{ messages }}"},"requirements":{"weightsGiB":10}}}]' --set modelServing.cache.pvc.existingClaim=models >$(VERIFY_TMP)/vw-ms-presets.out 2>&1 || { cat $(VERIFY_TMP)/vw-ms-presets.out; exit 1; }
	@grep -q 'displayName: Overridden' $(VERIFY_TMP)/vw-ms-presets.out || { echo "FAIL: a values preset did not replace the shipped one"; exit 1; }
	@grep -q 'preset-source: "values"' $(VERIFY_TMP)/vw-ms-presets.out || { echo "FAIL: the values preset is not labelled as such"; exit 1; }
	@grep -q 'name: agent-platform-chat-template-gemma-4-12b' $(VERIFY_TMP)/vw-ms-presets.out || { echo "FAIL: the inline chat template ConfigMap is missing"; exit 1; }
	@grep -q -- '--chat-template=/mnt/chat-template/chat-template.jinja' $(VERIFY_TMP)/vw-ms-presets.out || { echo "FAIL: the --chat-template flag was not appended"; exit 1; }
	@if grep -q 'PersistentVolumeClaim' $(VERIFY_TMP)/vw-ms-presets.out; then echo "FAIL: a claim (or its hook) rendered next to an existing claim"; exit 1; fi
	@grep -q 'claimName: models' $(VERIFY_TMP)/vw-ms-presets.out || { echo "FAIL: the existing claim is not published"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_SERVING) --set modelServing.shippedPresets.enabled=false 2>/dev/null >$(VERIFY_TMP)/vw-ms-noship.out; if grep -q 'serving-preset: "true"' $(VERIFY_TMP)/vw-ms-noship.out; then echo "FAIL: shipped presets rendered while disabled"; exit 1; fi
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_SERVING) --set 'modelServing.presets[0].metadata.name=bad' >/dev/null 2>&1; then echo "FAIL: a preset without spec was accepted"; exit 1; fi
	@echo "ok: presets"
	@echo "--> the model-manager kserve backend must agree with the modelServing layer"
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_SERVING) --set components.kagent.enabled=true --set components.model-manager.enabled=true --set model-manager.backend=kserve --set model-manager.oauth.enabled=false --set model-manager.kserve.namespace=other >$(VERIFY_TMP)/vw-mm.out 2>&1; then \
		echo "FAIL: a model-manager kserve namespace that differs from modelServing.namespace.name rendered"; exit 1; \
	elif ! grep -q "must equal modelServing.namespace.name" $(VERIFY_TMP)/vw-mm.out; then \
		echo "FAIL: the model-manager/modelServing guard failed for the wrong reason"; cat $(VERIFY_TMP)/vw-mm.out; exit 1; \
	else echo "ok: model-manager agrees with modelServing"; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_SERVING) --set components.kagent.enabled=true --set components.model-manager.enabled=true --set model-manager.backend=kserve --set model-manager.oauth.enabled=false --set model-manager.kserve.namespace=model-serving --set model-manager.kserve.discovery.configMap=agent-platform-model-serving >/dev/null 2>&1 || { echo "FAIL: an agreeing model-manager kserve backend must pass"; exit 1; }
	@echo "--> the llm-d component guards: a non-Standard deployment mode, the shared objects switched off"
	$(call managers_must_fail,deployment mode must be Standard,$(VM) --set components.kserve-llmisvc-resources.enabled=true --set kserve-llmisvc-resources.kserve.controller.deploymentMode=Knative,must be Standard)
	$(call managers_must_fail,shared resources stay on,$(VM) --set components.kserve-llmisvc-resources.enabled=true --set kserve-llmisvc-resources.kserve.createSharedResources=false,createSharedResources must stay true)
	@echo "--> the meta chart: the switch renders no release, the roster and the blocks reach connectivity, the wiring keys never reach the component charts, the policies knob arrives resolved, backstage dependsOn connectivity, connectivity dependsOn muster"
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml $(FLEET_APIS) --set components.modelServing.enabled=true --set components.backstage.enabled=true --set components.mcp-kubernetes.enabled=true --set components.kserve-llmisvc-crd.enabled=true --set components.kserve-llmisvc-resources.enabled=true >$(VERIFY_TMP)/vw-meta.out 2>&1 || { cat $(VERIFY_TMP)/vw-meta.out; exit 1; }
	@if $(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set components.kserve-crd.enabled=true >$(VERIFY_TMP)/vw-meta-classic.out 2>&1; then \
		echo "FAIL: the meta chart accepted components.kserve-crd (the classic KServe controller was removed; a chartless entry would pass as a feature switch)"; exit 1; \
	elif ! grep -q "its keys are refused: components.kserve-crd" $(VERIFY_TMP)/vw-meta-classic.out; then \
		echo "FAIL: the meta chart's classic-component guard failed for the wrong reason"; cat $(VERIFY_TMP)/vw-meta-classic.out; exit 1; \
	else echo "ok: the meta chart refuses components.kserve-crd naming it"; fi
	@if $(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set backstage.catalogs.version=v0.6.0 >$(VERIFY_TMP)/vw-meta-catalogs.out 2>&1; then \
		echo "FAIL: the meta chart accepted backstage.catalogs, which would reach the backstage chart's schema"; exit 1; \
	elif ! grep -q "backstage.catalogs is removed" $(VERIFY_TMP)/vw-meta-catalogs.out; then \
		echo "FAIL: the meta chart's backstage.catalogs guard failed for the wrong reason"; cat $(VERIFY_TMP)/vw-meta-catalogs.out; exit 1; \
	else echo "ok: the meta chart refuses backstage.catalogs naming it"; fi
	@if grep -qE '^  name: modelServing$$' $(VERIFY_TMP)/vw-meta.out; then echo "FAIL: components.modelServing rendered a release; it is a feature switch"; exit 1; fi
	@awk '/^kind: HelmRelease$$/{h=1} h&&/^  name: agent-platform-connectivity$$/{f=1} f&&/^---/{exit} f' $(VERIFY_TMP)/vw-meta.out >$(VERIFY_TMP)/vw-meta-conn.out
	@grep -A1 '^      modelServing:$$' $(VERIFY_TMP)/vw-meta-conn.out | grep -q 'enabled: true' || { echo "FAIL: the roster forwarded to connectivity does not carry modelServing: enabled: true"; exit 1; }
	@for block in backstage mcp-kubernetes modelServing kserve-llmisvc-resources; do \
		grep -qE "^    $$block:" $(VERIFY_TMP)/vw-meta-conn.out || { echo "FAIL: the $$block block is held back from the connectivity release"; exit 1; }; \
	done
	@grep -q 'kubernetesAudience: dex-k8s-authenticator' $(VERIFY_TMP)/vw-meta-conn.out || { echo "FAIL: mcp-kubernetes.kubernetesAudience did not reach the connectivity release"; exit 1; }
	@grep -q 'installationName: agent-platform' $(VERIFY_TMP)/vw-meta-conn.out || { echo "FAIL: backstage.installationName did not reach the connectivity release"; exit 1; }
	@awk '/^      policies:$$/{f=1;next} f&&/^      [a-z]/{f=0} f' $(VERIFY_TMP)/vw-meta-conn.out | grep -q '^        enabled: true' || { echo "FAIL: modelServing.policies.enabled did not arrive resolved (true with kyverno.io served)"; exit 1; }
	@if grep -q 'enabled: auto' $(VERIFY_TMP)/vw-meta-conn.out; then echo "FAIL: an unresolved auto reached the connectivity release"; exit 1; fi
	@grep -A6 '^  dependsOn:' $(VERIFY_TMP)/vw-meta-conn.out | grep -q 'name: muster' || { echo "FAIL: connectivity does not dependsOn muster (its MCPServer needs the CRD)"; exit 1; }
	@awk '/^kind: HelmRelease$$/{h=1} h&&/^  name: backstage$$/{f=1} f&&/^---/{exit} f' $(VERIFY_TMP)/vw-meta.out >$(VERIFY_TMP)/vw-meta-bs.out
	@for key in hostname parentRefs installationName extraScopes startUrlSearchParams enabledExtensions disabledExtensions skillsRepositories configReload; do \
		if grep -qE "^    $$key:" $(VERIFY_TMP)/vw-meta-bs.out; then echo "FAIL: the wiring key $$key reached the backstage chart, whose schema rejects it"; exit 1; fi; \
	done
	@grep -A3 '^  dependsOn:' $(VERIFY_TMP)/vw-meta-bs.out | grep -q 'name: agent-platform-connectivity' || { echo "FAIL: backstage does not dependsOn connectivity (its pod mounts the app-config rendered there)"; exit 1; }
	@awk '/^kind: HelmRelease$$/{h=1} h&&/^  name: mcp-kubernetes$$/{f=1} f&&/^---/{exit} f' $(VERIFY_TMP)/vw-meta.out >$(VERIFY_TMP)/vw-meta-mcpk.out
	@if grep -q 'kubernetesAudience' $(VERIFY_TMP)/vw-meta-mcpk.out; then echo "FAIL: kubernetesAudience reached the mcp-kubernetes chart, whose schema rejects it"; exit 1; fi
	@echo "ok: meta forwards"
	@echo "--> the switch off (the fleet): the modelServing block is NOT forwarded (a live connectivity chart that predates it would reject it); on, it arrives with the policies knob resolved to false on the vanilla render"
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml $(FLEET_APIS) 2>/dev/null | awk '/^kind: HelmRelease$$/{h=1} h&&/^  name: agent-platform-connectivity$$/{f=1} f&&/^---/{exit} f' >$(VERIFY_TMP)/vw-meta-off.out
	@if grep -qE '^    modelServing:' $(VERIFY_TMP)/vw-meta-off.out; then echo "FAIL: the modelServing block is forwarded while the switch is off"; exit 1; fi
	@grep -A1 '^      modelServing:$$' $(VERIFY_TMP)/vw-meta-off.out | grep -q 'enabled: false' || { echo "FAIL: the roster forwarded to connectivity lacks modelServing: enabled: false"; exit 1; }
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set components.modelServing.enabled=true 2>/dev/null | awk '/^kind: HelmRelease$$/{h=1} h&&/^  name: agent-platform-connectivity$$/{f=1} f&&/^---/{exit} f' | awk '/^      policies:$$/{f=1;next} f&&/^      [a-z]/{f=0} f' | grep -q '^        enabled: false' || { echo "FAIL: policies knob not false on the vanilla render with the switch on"; exit 1; }
	@echo "ok: switch block forwarded only while on, policies knob resolved"
	@echo "--> the platform Postgres Cluster: imagePullSecrets and affinity reach it; unset renders no field"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_PG_SET) 2>/dev/null | awk '/^kind: Cluster$$/,/^---/' >$(VERIFY_TMP)/vw-pg-set.out
	@grep -q 'name: mirror-pull-secret' $(VERIFY_TMP)/vw-pg-set.out || { echo "FAIL: postgres.imagePullSecrets did not reach the Cluster"; cat $(VERIFY_TMP)/vw-pg-set.out; exit 1; }
	@grep -q 'enablePodAntiAffinity: true' $(VERIFY_TMP)/vw-pg-set.out || { echo "FAIL: postgres.affinity did not reach the Cluster"; exit 1; }
	@grep -q 'topologyKey: topology.kubernetes.io/zone' $(VERIFY_TMP)/vw-pg-set.out || { echo "FAIL: postgres.affinity.topologyKey did not reach the Cluster"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_PG) 2>/dev/null | awk '/^kind: Cluster$$/,/^---/' >$(VERIFY_TMP)/vw-pg-unset.out
	@for key in imagePullSecrets affinity; do \
		if grep -qE "^  $$key:" $(VERIFY_TMP)/vw-pg-unset.out; then echo "FAIL: the Cluster renders $$key while it is unset"; exit 1; fi; \
	done
	@if [ -n "$(GOLDEN_REF)" ] && git rev-parse --verify -q $(GOLDEN_REF) >/dev/null; then \
		rm -rf $(VERIFY_TMP)/vw-pg-ref && git worktree add -q --detach $(VERIFY_TMP)/vw-pg-ref $(GOLDEN_REF) && \
		for flavor in cilium kubernetes; do \
			$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_PG) $(WIRING_PG_GOLDEN_HOLD) $(WIRING_PG_GOLDEN_HOLD_NEW) --set networkPolicy.flavor=$$flavor 2>/dev/null >$(VERIFY_TMP)/vw-pg-new-$$flavor.out; \
			$(HELM) template t $(VERIFY_TMP)/vw-pg-ref/$(CONNECTIVITY_DIR) $(WIRING_PG) $(WIRING_PG_GOLDEN_HOLD) $(WIRING_PG_GOLDEN_HOLD_NEW) --set networkPolicy.flavor=$$flavor 2>/dev/null >$(VERIFY_TMP)/vw-pg-old-$$flavor.out || \
			$(HELM) template t $(VERIFY_TMP)/vw-pg-ref/$(CONNECTIVITY_DIR) $(WIRING_PG) $(WIRING_PG_GOLDEN_HOLD) --set networkPolicy.flavor=$$flavor 2>/dev/null >$(VERIFY_TMP)/vw-pg-old-$$flavor.out; \
			$(GOLDEN_DROP) $(VERIFY_TMP)/vw-pg-new-$$flavor.out "$(WIRING_PG_GOLDEN_DROP)"; \
			$(GOLDEN_DROP) $(VERIFY_TMP)/vw-pg-old-$$flavor.out "$(WIRING_PG_GOLDEN_DROP)"; \
			diff -u $(VERIFY_TMP)/vw-pg-old-$$flavor.out $(VERIFY_TMP)/vw-pg-new-$$flavor.out || { echo "FAIL: the $$flavor render changed with postgres.imagePullSecrets and .affinity unset"; git worktree remove --force $(VERIFY_TMP)/vw-pg-ref; exit 1; }; \
		done; \
		git worktree remove --force $(VERIFY_TMP)/vw-pg-ref; \
		echo "ok: unset = byte-identical against $(GOLDEN_REF), both flavors"; \
	else echo "skipped: no GOLDEN_REF"; fi
	@echo "--> the Backstage app pods' network policy renders in both flavors with the component and the policies on"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_BACKSTAGE_NETPOL) --set networkPolicy.flavor=cilium 2>/dev/null | awk '/^  name: agent-platform-connectivity-backstage$$/{f=1} f&&/^---$$/{exit} f' >$(VERIFY_TMP)/vw-bsnp-cilium.out
	@[ -s $(VERIFY_TMP)/vw-bsnp-cilium.out ] || { echo "FAIL: no cilium policy for the Backstage app pods"; exit 1; }
	@for pattern in 'app: backstage' 'component: backstage' 'port: "7007"' '- host' '- remote-node' 'k8s-app: kube-dns' 'kube-apiserver' 'matchName: dex.ci.example.com' 'app.kubernetes.io/name: muster'; do \
		grep -q -- "$$pattern" $(VERIFY_TMP)/vw-bsnp-cilium.out || { echo "FAIL: the cilium Backstage policy lacks $$pattern"; cat $(VERIFY_TMP)/vw-bsnp-cilium.out; exit 1; }; \
	done
	@echo "--> the ingress peer follows the Gateway the portal's route attaches to"
	@grep -q 'io.kubernetes.pod.namespace: envoy-gateway-system' $(VERIFY_TMP)/vw-bsnp-cilium.out || { echo "FAIL: the cilium Backstage policy does not admit the front Gateway that serves its route"; cat $(VERIFY_TMP)/vw-bsnp-cilium.out; exit 1; }
	@if grep -q 'gateway.networking.k8s.io/gateway-name' $(VERIFY_TMP)/vw-bsnp-cilium.out; then echo "FAIL: the cilium Backstage policy admits the agentgateway data plane, which is not in the route's path"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_BACKSTAGE_NETPOL_EDGE) --set networkPolicy.flavor=cilium 2>/dev/null | awk '/^  name: agent-platform-connectivity-backstage$$/{f=1} f&&/^---$$/{exit} f' >$(VERIFY_TMP)/vw-bsnp-edge.out
	@grep -q 'gateway.networking.k8s.io/gateway-name: agentgateway' $(VERIFY_TMP)/vw-bsnp-edge.out || { echo "FAIL: with the chart owning the edge the policy does not admit the data plane"; cat $(VERIFY_TMP)/vw-bsnp-edge.out; exit 1; }
	@if grep -q 'envoy-gateway-system' $(VERIFY_TMP)/vw-bsnp-edge.out; then echo "FAIL: with the chart owning the edge the policy still admits the front Gateway"; exit 1; fi
	@echo "--> the edge namespace follows the Gateway the route names as its parent, in both flavors, where Envoy Gateway runs each proxy in its Gateway's namespace (networkPolicy.envoyGateway.proxyNamespace empty; the default namespace is verify-envoy-peers's)"
	@for flavor in cilium kubernetes; do \
		$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_BACKSTAGE_NETPOL) --set networkPolicy.flavor=$$flavor --set networkPolicy.envoyGateway.proxyNamespace= --set 'global.gatewayApi.parentRefs[0].name=edge' --set 'global.gatewayApi.parentRefs[0].namespace=ingress' 2>/dev/null | awk '/^  name: agent-platform-connectivity-backstage$$/{f=1} f&&/^(---|  egress:)$$/{exit} f' | grep -E '^ *(io.kubernetes.pod.namespace|kubernetes.io/metadata.name): ' >$(VERIFY_TMP)/vw-bsnp-ns-$$flavor.out; \
		grep -q ': ingress$$' $(VERIFY_TMP)/vw-bsnp-ns-$$flavor.out || { echo "FAIL: the $$flavor Backstage ingress policy pins envoy-gateway-system instead of the parentRef's namespace"; cat $(VERIFY_TMP)/vw-bsnp-ns-$$flavor.out; exit 1; }; \
		if grep -q 'envoy-gateway-system' $(VERIFY_TMP)/vw-bsnp-ns-$$flavor.out; then echo "FAIL: the $$flavor Backstage ingress policy still names envoy-gateway-system with the parentRef elsewhere"; exit 1; fi; \
	done
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_BACKSTAGE_NETPOL) --set networkPolicy.flavor=cilium --set networkPolicy.envoyGateway.proxyNamespace= --set 'backstage.parentRefs[0].name=own' --set 'backstage.parentRefs[0].namespace=portal-edge' 2>/dev/null | awk '/^  name: agent-platform-connectivity-backstage$$/{f=1} f&&/^---$$/{exit} f' | grep -q 'io.kubernetes.pod.namespace: portal-edge' || { echo "FAIL: a route pinned with backstage.parentRefs does not move the policy's edge namespace"; exit 1; }
	@echo "--> the egress edge follows the routes the app-config calls, not the portal's own route"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_BACKSTAGE_NETPOL) --set networkPolicy.flavor=kubernetes --set 'backstage.parentRefs[0].name=own' --set 'backstage.parentRefs[0].namespace=portal-edge' 2>/dev/null | awk '/^  name: agent-platform-connectivity-backstage-egress$$/{f=1} f&&/^---$$/{exit} f' >$(VERIFY_TMP)/vw-bsnp-k8s-eg-pin.out
	@grep -q 'kubernetes.io/metadata.name: envoy-gateway-system' $(VERIFY_TMP)/vw-bsnp-k8s-eg-pin.out || { echo "FAIL: the kubernetes Backstage egress leg to the edge does not follow ingress.parentRefs"; cat $(VERIFY_TMP)/vw-bsnp-k8s-eg-pin.out; exit 1; }
	@if grep -q 'portal-edge' $(VERIFY_TMP)/vw-bsnp-k8s-eg-pin.out; then echo "FAIL: the kubernetes Backstage egress leg follows backstage.parentRefs, which moves the portal's own route and not the routes the app-config calls"; exit 1; fi
	@echo "--> backstage.parentRefs wins over the chart-owned edge, as it does for the route, in both flavors"
	@for flavor in cilium kubernetes; do \
		$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_BACKSTAGE_NETPOL_EDGE) --set networkPolicy.flavor=$$flavor --set 'backstage.parentRefs[0].name=own' --set 'backstage.parentRefs[0].namespace=portal-edge' 2>/dev/null >$(VERIFY_TMP)/vw-bsnp-pin-$$flavor.out; \
		grep -q 'portal-edge' $(VERIFY_TMP)/vw-bsnp-pin-$$flavor.out || { echo "FAIL: the $$flavor Backstage policy follows the chart-owned edge while the route is pinned with backstage.parentRefs, so the portal is unreachable through the Gateway that serves it"; exit 1; }; \
		awk '/^  name: agent-platform-connectivity-backstage$$/{f=1} f&&/^(---|  egress:)$$/{exit} f' $(VERIFY_TMP)/vw-bsnp-pin-$$flavor.out | grep -q 'gateway.networking.k8s.io/gateway-name: agentgateway' && { echo "FAIL: the $$flavor Backstage policy still admits the data plane while the route is pinned elsewhere"; exit 1; }; \
		true; \
	done
	@echo "--> skill discovery's egress follows backstage.skillsRepositories or backstage.skillPullRequests; the portal's database gets a leg on the postgresql engine"
	@grep -q -- 'matchName: api.github.com' $(VERIFY_TMP)/vw-bsnp-cilium.out || { echo "FAIL: the cilium Backstage policy lacks api.github.com, so skill discovery is denied"; cat $(VERIFY_TMP)/vw-bsnp-cilium.out; exit 1; }
	@if grep -qE 'matchName: (github.com|raw.githubusercontent.com)$$' $(VERIFY_TMP)/vw-bsnp-cilium.out; then echo "FAIL: the cilium Backstage policy opens github.com or raw.githubusercontent.com, which no portal call reaches"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_BACKSTAGE_NETPOL) --set backstage.skillsRepositories=null --set networkPolicy.flavor=cilium 2>/dev/null | awk '/^  name: agent-platform-connectivity-backstage$$/{f=1} f&&/^---$$/{exit} f' >$(VERIFY_TMP)/vw-bsnp-noskills.out
	@if grep -q 'github' $(VERIFY_TMP)/vw-bsnp-noskills.out; then echo "FAIL: the cilium Backstage policy renders the GitHub egress with backstage.skillsRepositories empty"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_BACKSTAGE_NETPOL) --set backstage.skillsRepositories=null --set backstage.skillPullRequests=true --set networkPolicy.flavor=cilium 2>/dev/null | awk '/^  name: agent-platform-connectivity-backstage$$/{f=1} f&&/^---$$/{exit} f' >$(VERIFY_TMP)/vw-bsnp-skillprs.out
	@grep -q -- 'matchName: api.github.com' $(VERIFY_TMP)/vw-bsnp-skillprs.out || { echo "FAIL: the cilium Backstage policy lacks api.github.com with backstage.skillPullRequests on, so the portal cannot open skill pull requests"; exit 1; }
	@if grep -q '5432' $(VERIFY_TMP)/vw-bsnp-cilium.out; then echo "FAIL: the cilium Backstage policy renders 5432 on the sqlite engine"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_BACKSTAGE_NETPOL_FULL) --set networkPolicy.flavor=cilium 2>/dev/null | awk '/^  name: agent-platform-connectivity-backstage$$/{f=1} f&&/^---$$/{exit} f' >$(VERIFY_TMP)/vw-bsnp-full.out
	@for pattern in 'backstage-cnpg' 'backstage-cnpg-restore' 'port: "5432"'; do \
		grep -q -- "$$pattern" $(VERIFY_TMP)/vw-bsnp-full.out || { echo "FAIL: the cilium Backstage policy lacks $$pattern"; cat $(VERIFY_TMP)/vw-bsnp-full.out; exit 1; }; \
	done
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_BACKSTAGE_NETPOL) --set networkPolicy.flavor=kubernetes 2>/dev/null >$(VERIFY_TMP)/vw-bsnp-k8s-all.out
	@awk '/^  name: agent-platform-connectivity-backstage$$/{f=1} f&&/^---$$/{exit} f' $(VERIFY_TMP)/vw-bsnp-k8s-all.out >$(VERIFY_TMP)/vw-bsnp-k8s-in.out
	@awk '/^  name: agent-platform-connectivity-backstage-egress$$/{f=1} f&&/^---$$/{exit} f' $(VERIFY_TMP)/vw-bsnp-k8s-all.out >$(VERIFY_TMP)/vw-bsnp-k8s-eg.out
	@[ -s $(VERIFY_TMP)/vw-bsnp-k8s-in.out ] && [ -s $(VERIFY_TMP)/vw-bsnp-k8s-eg.out ] || { echo "FAIL: the kubernetes flavor renders no Backstage ingress/egress policy pair"; exit 1; }
	@grep -q 'port: 7007' $(VERIFY_TMP)/vw-bsnp-k8s-in.out || { echo "FAIL: the kubernetes Backstage ingress policy is not on the app port"; exit 1; }
	@for pattern in 'k8s-app' 'app.kubernetes.io/name: muster' '10.0.0.0/8' 'kubernetes.io/metadata.name: envoy-gateway-system'; do \
		grep -q -- "$$pattern" $(VERIFY_TMP)/vw-bsnp-k8s-eg.out || { echo "FAIL: the kubernetes Backstage egress policy lacks $$pattern"; cat $(VERIFY_TMP)/vw-bsnp-k8s-eg.out; exit 1; }; \
	done
	@echo "--> the Envoy edge is reached on 10443 too (a listener on 443 is a proxy pod on listener+10000), in both flavors"
	@awk '/app.kubernetes.io\/name: envoy$$/{f=1} f&&/^    - to:$$/{exit} f' $(VERIFY_TMP)/vw-bsnp-k8s-eg.out >$(VERIFY_TMP)/vw-bsnp-k8s-edge.out
	@for port in 443 10443; do \
		grep -q -- "- port: $$port$$" $(VERIFY_TMP)/vw-bsnp-k8s-edge.out || { echo "FAIL: the kubernetes Backstage egress leg to the Envoy edge does not open $$port, so the app-config's public hostnames are denied behind an Envoy Gateway (a listener on 443 is a proxy pod on 10443)"; cat $(VERIFY_TMP)/vw-bsnp-k8s-eg.out; exit 1; }; \
	done
	@awk '/# The front Gateways \(the Envoy edge\)/{f=1} f&&/^    # muster/{exit} f' $(VERIFY_TMP)/vw-bsnp-cilium.out | grep -q '10443' || { echo "FAIL: the cilium Backstage policy opens no Envoy edge pod on 10443, so the edge is unreachable"; cat $(VERIFY_TMP)/vw-bsnp-cilium.out; exit 1; }
	@grep -q 'kubernetes.io/metadata.name: envoy-gateway-system' $(VERIFY_TMP)/vw-bsnp-k8s-in.out || { echo "FAIL: the kubernetes Backstage ingress policy does not name the front Gateway that serves its route"; cat $(VERIFY_TMP)/vw-bsnp-k8s-in.out; exit 1; }
	@echo "--> the kubernetes egress follows the same edge split as the ingress"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_BACKSTAGE_NETPOL_EDGE) --set networkPolicy.flavor=kubernetes 2>/dev/null | awk '/^  name: agent-platform-connectivity-backstage-egress$$/{f=1} f&&/^---$$/{exit} f' >$(VERIFY_TMP)/vw-bsnp-k8s-edge-eg.out
	@grep -q 'gateway.networking.k8s.io/gateway-name: agentgateway' $(VERIFY_TMP)/vw-bsnp-k8s-edge-eg.out || { echo "FAIL: with the chart owning the edge the kubernetes egress policy reaches no edge, so the public hostnames in the app-config are denied"; cat $(VERIFY_TMP)/vw-bsnp-k8s-edge-eg.out; exit 1; }
	@if grep -q 'envoy-gateway-system' $(VERIFY_TMP)/vw-bsnp-k8s-edge-eg.out; then echo "FAIL: with the chart owning the edge the kubernetes egress policy still names the front Gateway"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_BACKSTAGE_NETPOL_EDGE) --set networkPolicy.flavor=kubernetes 2>/dev/null | awk '/^  name: agent-platform-connectivity-backstage$$/{f=1} f&&/^---$$/{exit} f' | grep -q 'gateway.networking.k8s.io/gateway-name: agentgateway' || { echo "FAIL: with the chart owning the edge the kubernetes ingress policy does not name the data plane"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_BACKSTAGE_NETPOL_FULL) --set networkPolicy.flavor=kubernetes 2>/dev/null | awk '/^  name: agent-platform-connectivity-backstage-egress$$/{f=1} f&&/^---$$/{exit} f' >$(VERIFY_TMP)/vw-bsnp-k8s-full.out
	@for pattern in 'backstage-cnpg' 'port: 5432'; do \
		grep -q -- "$$pattern" $(VERIFY_TMP)/vw-bsnp-k8s-full.out || { echo "FAIL: the kubernetes Backstage egress policy lacks $$pattern"; cat $(VERIFY_TMP)/vw-bsnp-k8s-full.out; exit 1; }; \
	done
	@if grep -q '5432' $(VERIFY_TMP)/vw-bsnp-k8s-eg.out; then echo "FAIL: the kubernetes Backstage egress policy renders 5432 with the engine unset"; exit 1; fi
	@echo "--> an empty worldExcludedCIDRs renders no except key"
	@printf 'networkPolicy:\n  kubernetes:\n    worldExcludedCIDRs: []\n' >$(VERIFY_TMP)/vw-bsnp-noexcept.yaml
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_BACKSTAGE_NETPOL) -f $(VERIFY_TMP)/vw-bsnp-noexcept.yaml --set networkPolicy.flavor=kubernetes 2>/dev/null | awk '/^  name: agent-platform-connectivity-backstage-egress$$/{f=1} f&&/^---$$/{exit} f' >$(VERIFY_TMP)/vw-bsnp-k8s-noexcept.out
	@if grep -q 'except' $(VERIFY_TMP)/vw-bsnp-k8s-noexcept.out; then echo "FAIL: the kubernetes Backstage egress policy renders an empty except list"; cat $(VERIFY_TMP)/vw-bsnp-k8s-noexcept.out; exit 1; fi
	@echo "--> the app port follows backstage.port"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_BACKSTAGE_NETPOL) --set networkPolicy.flavor=cilium --set backstage.port=9999 2>/dev/null | awk '/^  name: agent-platform-connectivity-backstage$$/{f=1} f&&/^---$$/{exit} f' | grep -q 'port: "9999"' || { echo "FAIL: the Backstage policy pins 7007 instead of backstage.port"; exit 1; }
	@echo "--> Backstage off, or the policies off: no Backstage app policy in either flavor"
	@for flavor in cilium kubernetes; do \
		$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_OFF) --set networkPolicy.flavor=$$flavor 2>/dev/null | grep -qE '^  name: agent-platform-connectivity-backstage(-egress)?$$' && { echo "FAIL: a Backstage app policy rendered with the component off ($$flavor)"; exit 1; }; \
		$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_BACKSTAGE_NETPOL) --set networkPolicy.flavor=$$flavor --set networkPolicy.enabled=false 2>/dev/null | grep -qE '^  name: agent-platform-connectivity-backstage(-egress)?$$' && { echo "FAIL: a Backstage app policy rendered with networkPolicy.enabled=false ($$flavor)"; exit 1; }; \
		true; \
	done
	@echo "--> a core Affinity key, an unknown Affinity key and a nameless pull secret fail the render"
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_PG) --set 'postgres.affinity.podAntiAffinity.foo=bar' >$(VERIFY_TMP)/vw-pg-guard.out 2>&1; then echo "FAIL: postgres.affinity.podAntiAffinity rendered; the Cluster CRD rejects it"; exit 1; fi
	@grep -q 'postgres.affinity.podAntiAffinity is a core Kubernetes Affinity key' $(VERIFY_TMP)/vw-pg-guard.out || { echo "FAIL: the affinity guard does not name the key"; cat $(VERIFY_TMP)/vw-pg-guard.out; exit 1; }
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_PG) --set 'postgres.affinity.nodeSelektor.foo=bar' >$(VERIFY_TMP)/vw-pg-guard3.out 2>&1; then echo "FAIL: an unknown postgres.affinity key rendered; the Cluster CRD drops it"; exit 1; fi
	@grep -q 'postgres.affinity.nodeSelektor is not a key' $(VERIFY_TMP)/vw-pg-guard3.out || { echo "FAIL: the affinity guard does not reject an unknown key"; cat $(VERIFY_TMP)/vw-pg-guard3.out; exit 1; }
	@printf 'postgres:\n  imagePullSecrets:\n    - {}\n' >$(VERIFY_TMP)/vw-pg-noname.yaml
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_PG) -f $(VERIFY_TMP)/vw-pg-noname.yaml >$(VERIFY_TMP)/vw-pg-guard2.out 2>&1; then echo "FAIL: a nameless postgres.imagePullSecrets entry rendered"; exit 1; fi
	@grep -q 'postgres.imagePullSecrets\[0\] has no name' $(VERIFY_TMP)/vw-pg-guard2.out || { echo "FAIL: the pull-secret guard does not name the entry"; cat $(VERIFY_TMP)/vw-pg-guard2.out; exit 1; }
	@echo "--> the meta chart declares postgres.imagePullSecrets and postgres.affinity (schema symmetry)"
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml $(FLEET_APIS) --set 'postgres.imagePullSecrets[0].name=mirror-pull-secret' --set postgres.affinity.enablePodAntiAffinity=true >$(VERIFY_TMP)/vw-pg-meta.out 2>&1 || { echo "FAIL: the meta chart rejects postgres.imagePullSecrets / postgres.affinity"; cat $(VERIFY_TMP)/vw-pg-meta.out; exit 1; }
	@echo "ok: the Postgres Cluster knobs and the Backstage app policy verified"
	@echo "--> the controller's JWKS egress: an in-cluster issuer and in-cluster route hosts render today's policies, in both flavors and for both shapes"
	@for flavor in cilium kubernetes; do \
		for shape in "$(FLEET_APIS)" ""; do \
			$(HELM) template t $(CONNECTIVITY_DIR) $(JWKS_ISSUER_INCLUSTER) --set networkPolicy.flavor=$$flavor $$shape 2>/dev/null | $(CTRL_POLICY) >$(VERIFY_TMP)/vw-jwks-$$flavor.out; \
			[ -s $(VERIFY_TMP)/vw-jwks-$$flavor.out ] || { echo "FAIL: no controller policy rendered ($$flavor)"; exit 1; }; \
			for pattern in 'toFQDNs' 'rules:' '0.0.0.0/0$$'; do \
				if grep -q -- "$$pattern" $(VERIFY_TMP)/vw-jwks-$$flavor.out; then echo "FAIL: in-cluster JWKS hosts alone rendered $$pattern on the $$flavor controller policy"; exit 1; fi; \
			done; \
		done; \
	done
	@echo "--> the same values against $(GOLDEN_REF): the controller policies first (a difference is a regression), then the whole render (image references aside: a re-pin moves them by design; a difference on a branch that contains $(GOLDEN_REF) is its own change, on one that does not it is staleness)"
	@if [ -n "$(GOLDEN_REF)" ] && git rev-parse --verify -q $(GOLDEN_REF) >/dev/null; then \
		rm -rf $(VERIFY_TMP)/vw-jwks-ref && git worktree add -q --detach $(VERIFY_TMP)/vw-jwks-ref $(GOLDEN_REF) && \
		for flavor in cilium kubernetes; do \
			$(HELM) template t $(CONNECTIVITY_DIR) $(JWKS_ISSUER_INCLUSTER) --set networkPolicy.flavor=$$flavor 2>/dev/null >$(VERIFY_TMP)/vw-jwks-new-$$flavor.out; \
			$(HELM) template t $(VERIFY_TMP)/vw-jwks-ref/$(CONNECTIVITY_DIR) $(JWKS_ISSUER_INCLUSTER) --set networkPolicy.flavor=$$flavor 2>/dev/null >$(VERIFY_TMP)/vw-jwks-old-$$flavor.out; \
			$(CTRL_POLICY) $(VERIFY_TMP)/vw-jwks-old-$$flavor.out >$(VERIFY_TMP)/vw-jwks-old-pol-$$flavor.out; \
			$(CTRL_POLICY) $(VERIFY_TMP)/vw-jwks-new-$$flavor.out >$(VERIFY_TMP)/vw-jwks-new-pol-$$flavor.out; \
			diff -u $(VERIFY_TMP)/vw-jwks-old-pol-$$flavor.out $(VERIFY_TMP)/vw-jwks-new-pol-$$flavor.out || { echo "FAIL: the $$flavor CONTROLLER POLICY changed for in-cluster JWKS hosts (issuer and routes) - a regression in this slice"; git worktree remove --force $(VERIFY_TMP)/vw-jwks-ref; exit 1; }; \
			grep -vE '^ *image:' $(VERIFY_TMP)/vw-jwks-old-$$flavor.out >$(VERIFY_TMP)/vw-jwks-old-noimg-$$flavor.out; grep -vE '^ *image:' $(VERIFY_TMP)/vw-jwks-new-$$flavor.out >$(VERIFY_TMP)/vw-jwks-new-noimg-$$flavor.out; diff -u $(VERIFY_TMP)/vw-jwks-old-noimg-$$flavor.out $(VERIFY_TMP)/vw-jwks-new-noimg-$$flavor.out || { \
				if git merge-base --is-ancestor $(GOLDEN_REF) HEAD; then echo "note: the $$flavor render differs from $(GOLDEN_REF) outside the controller policy and the image references — this branch's own change ($(GOLDEN_REF) is an ancestor of HEAD; the policies above match)"; \
				else echo "FAIL: the $$flavor render changed for an in-cluster JWKS host, outside the controller policy and the image references (a re-pin moves those by design). The policies above match and $(GOLDEN_REF) is not an ancestor of HEAD, so the branch is behind $(GOLDEN_REF): merge it and run again."; git worktree remove --force $(VERIFY_TMP)/vw-jwks-ref; exit 1; fi; }; \
		done; \
		git worktree remove --force $(VERIFY_TMP)/vw-jwks-ref; \
		echo "ok: against $(GOLDEN_REF) — the controller policies identical, the render otherwise identical or the branch's own change"; \
	else echo "skipped: no GOLDEN_REF"; fi
	@echo "--> the platform's identity provider (giantswarm/agent-platform#505): a public global.identity.issuerUrl is opened from the controller policy on 443 whatever the routes name — the kagent route on an in-cluster host, and no route at all (the platform's release beside a serving slice, whose models policy takes the issuer on 443)"
	@for shape in JWKS_INCLUSTER JWKS_PLATFORM; do \
		case $$shape in JWKS_INCLUSTER) flags="$(JWKS_INCLUSTER)";; JWKS_PLATFORM) flags="$(JWKS_PLATFORM)";; esac; \
		$(HELM) template t $(CONNECTIVITY_DIR) $$flags --set networkPolicy.flavor=cilium 2>/dev/null | $(CTRL_POLICY) >$(VERIFY_TMP)/vw-jwks-issuer-cilium.out; \
		[ -s $(VERIFY_TMP)/vw-jwks-issuer-cilium.out ] || { echo "FAIL: no cilium controller policy rendered ($$shape)"; exit 1; }; \
		grep -q 'matchName: "dex.ci.example.com"' $(VERIFY_TMP)/vw-jwks-issuer-cilium.out || { echo "FAIL: $$shape: the platform's issuer is not a toFQDNs matchName on the cilium controller policy; the controller cannot fetch the models Gateway's JWKS"; cat $(VERIFY_TMP)/vw-jwks-issuer-cilium.out; exit 1; }; \
		awk '/matchName: "dex.ci.example.com"/{f=1} f&&/port:/{print;exit}' $(VERIFY_TMP)/vw-jwks-issuer-cilium.out | grep -q '"443"' || { echo "FAIL: $$shape: the platform's issuer is not opened on 443"; exit 1; }; \
		grep -q 'matchPattern: "\*"' $(VERIFY_TMP)/vw-jwks-issuer-cilium.out || { echo "FAIL: $$shape: the cilium controller policy has no DNS proxy rule, so the issuer's toFQDNs selector matches nothing"; exit 1; }; \
		if grep -q 'matchName: "dex.giantswarm.svc.cluster.local"' $(VERIFY_TMP)/vw-jwks-issuer-cilium.out; then echo "FAIL: $$shape: the in-cluster JWKS host rendered as a toFQDNs selector"; exit 1; fi; \
		$(HELM) template t $(CONNECTIVITY_DIR) $$flags --set networkPolicy.flavor=kubernetes 2>/dev/null | $(CTRL_POLICY) >$(VERIFY_TMP)/vw-jwks-issuer-kubernetes.out; \
		grep -q 'cidr: 0.0.0.0/0' $(VERIFY_TMP)/vw-jwks-issuer-kubernetes.out || { echo "FAIL: $$shape: the kubernetes controller policy has no wide rule for the platform's issuer"; cat $(VERIFY_TMP)/vw-jwks-issuer-kubernetes.out; exit 1; }; \
		sed -n '/cidr: 0.0.0.0\/0/,$$p' $(VERIFY_TMP)/vw-jwks-issuer-kubernetes.out | grep -q '^        - port: 443$$' || { echo "FAIL: $$shape: the kubernetes wide rule does not open 443 for the platform's issuer"; cat $(VERIFY_TMP)/vw-jwks-issuer-kubernetes.out; exit 1; }; \
	done
	@echo "--> the issuer URL's own port is the one opened; an in-cluster issuer adds no external rule"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(JWKS_PLATFORM) --set global.identity.issuerUrl=https://dex.ci.example.com:8443/dex --set networkPolicy.flavor=cilium 2>/dev/null | $(CTRL_POLICY) | awk '/matchName: "dex.ci.example.com"/{f=1} f&&/port:/{print;exit}' | grep -q '"8443"' || { echo "FAIL: an issuer URL carrying a port is not opened on that port"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(JWKS_PLATFORM) --set global.identity.issuerUrl=https://dex.giantswarm.svc.cluster.local:5556 --set networkPolicy.flavor=cilium 2>/dev/null | $(CTRL_POLICY) >$(VERIFY_TMP)/vw-jwks-issuer-incluster.out
	@if grep -q 'toFQDNs\|rules:' $(VERIFY_TMP)/vw-jwks-issuer-incluster.out; then echo "FAIL: an in-cluster issuer rendered an external rule or the DNS proxy clause"; cat $(VERIFY_TMP)/vw-jwks-issuer-incluster.out; exit 1; fi
	@echo "ok: the platform's issuer is an external JWKS target of the controller policy in both flavors, with or without a route policy, on the URL's port; in-cluster it adds nothing"
	@echo "--> an external JWKS host (Google-shaped): the cilium controller policy names it on its port, behind the DNS proxy rule"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(JWKS_EXTERNAL) --set networkPolicy.flavor=cilium 2>/dev/null | $(CTRL_POLICY) >$(VERIFY_TMP)/vw-jwks-ext-cilium.out
	@grep -q 'matchName: "www.googleapis.com"' $(VERIFY_TMP)/vw-jwks-ext-cilium.out || { echo "FAIL: the external JWKS host is not a toFQDNs matchName on the cilium controller policy"; cat $(VERIFY_TMP)/vw-jwks-ext-cilium.out; exit 1; }
	@awk '/matchName: "www.googleapis.com"/{f=1} f&&/port:/{print;exit}' $(VERIFY_TMP)/vw-jwks-ext-cilium.out | grep -q '"443"' || { echo "FAIL: the external JWKS host is not opened on its own port (443)"; exit 1; }
	@grep -q 'matchPattern: "\*"' $(VERIFY_TMP)/vw-jwks-ext-cilium.out || { echo "FAIL: the cilium controller policy has no DNS proxy rule, so its toFQDNs selector matches nothing"; exit 1; }
	@echo "--> the same host, kubernetes flavor: an address block on that port, minus worldExcludedCIDRs"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(JWKS_EXTERNAL) --set networkPolicy.flavor=kubernetes 2>/dev/null | $(CTRL_POLICY) >$(VERIFY_TMP)/vw-jwks-ext-kubernetes.out
	@awk '/cidr: 0.0.0.0\/0$$/{f=1} f' $(VERIFY_TMP)/vw-jwks-ext-kubernetes.out | grep -q '10.0.0.0/8' || { echo "FAIL: the kubernetes controller policy does not exclude worldExcludedCIDRs from the JWKS egress"; cat $(VERIFY_TMP)/vw-jwks-ext-kubernetes.out; exit 1; }
	@awk '/cidr: 0.0.0.0\/0$$/{f=1} f&&/- port:/{print;exit}' $(VERIFY_TMP)/vw-jwks-ext-kubernetes.out | grep -q '443' || { echo "FAIL: the kubernetes controller JWKS egress is not on the JWKS port"; exit 1; }
	@echo "--> an address literal as jwks.host fails the render, in either family, and points at external.cidrs"
	@for host in 198.51.100.7 2001:db8::1; do \
		if $(HELM) template t $(CONNECTIVITY_DIR) $(JWKS_EXTERNAL) --set "kagent.controllerRoute.jwtAuthentication.jwks.host=$$host" --set kagent.controllerRoute.jwtAuthentication.jwks.port=8443 >$(VERIFY_TMP)/vw-jwks-addr.out 2>&1; then \
			echo "FAIL: the address literal $$host was accepted as a jwks.host"; exit 1; \
		elif ! grep -q 'an address literal' $(VERIFY_TMP)/vw-jwks-addr.out; then \
			echo "FAIL: the address literal $$host failed for the wrong reason"; cat $(VERIFY_TMP)/vw-jwks-addr.out; exit 1; fi; \
		grep -q 'gateway.jwksEgress.external.cidrs' $(VERIFY_TMP)/vw-jwks-addr.out || { echo "FAIL: the address-literal guard does not name gateway.jwksEgress.external.cidrs"; exit 1; }; \
	done
	@echo "--> gateway.jwksEgress.external.cidrs: its own rule in both flavors, on external.port"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(JWKS_ISSUER_INCLUSTER) --set 'gateway.jwksEgress.external.cidrs[0]=10.20.30.0/24' --set networkPolicy.flavor=cilium 2>/dev/null | $(CTRL_POLICY) | grep -q -- '- 10.20.30.0/24' || { echo "FAIL: gateway.jwksEgress.external.cidrs did not reach the cilium controller policy"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(JWKS_ISSUER_INCLUSTER) --set 'gateway.jwksEgress.external.cidrs[0]=10.20.30.0/24' --set gateway.jwksEgress.external.port=8443 --set networkPolicy.flavor=kubernetes 2>/dev/null | $(CTRL_POLICY) | awk '/cidr: "10.20.30.0\/24"/{f=1} f&&/- port:/{print;exit}' | grep -q '8443' || { echo "FAIL: gateway.jwksEgress.external.cidrs/.port did not reach the kubernetes controller policy"; exit 1; }
	@echo "--> an in-cluster host with external.cidrs set renders no wide rule: the narrow form stays narrow"
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(JWKS_ISSUER_INCLUSTER) --set 'gateway.jwksEgress.external.cidrs[0]=10.20.30.0/24' --set networkPolicy.flavor=kubernetes 2>/dev/null | $(CTRL_POLICY) | grep -q 'cidr: 0.0.0.0/0'; then \
		echo "FAIL: gateway.jwksEgress.external.cidrs alone opened every public destination"; exit 1; fi
	@echo "--> gateway.jwksEgress.external.fqdns: a cilium name selector on external.port, behind the DNS proxy rule; the kubernetes flavor ignores it"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(JWKS_ISSUER_INCLUSTER) --set 'gateway.jwksEgress.external.fqdns[0].matchName=keys.example.com' --set gateway.jwksEgress.external.port=8443 --set networkPolicy.flavor=cilium 2>/dev/null | $(CTRL_POLICY) >$(VERIFY_TMP)/vw-jwks-extfqdn.out
	@grep -q 'matchName: keys.example.com' $(VERIFY_TMP)/vw-jwks-extfqdn.out || { echo "FAIL: gateway.jwksEgress.external.fqdns did not reach the cilium controller policy"; cat $(VERIFY_TMP)/vw-jwks-extfqdn.out; exit 1; }
	@awk '/matchName: keys.example.com/{f=1} f&&/port:/{print;exit}' $(VERIFY_TMP)/vw-jwks-extfqdn.out | grep -q '"8443"' || { echo "FAIL: gateway.jwksEgress.external.fqdns is not opened on external.port"; exit 1; }
	@grep -q 'matchPattern: "\*"' $(VERIFY_TMP)/vw-jwks-extfqdn.out || { echo "FAIL: gateway.jwksEgress.external.fqdns rendered no DNS proxy rule, so its selector matches nothing"; exit 1; }
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(JWKS_ISSUER_INCLUSTER) --set 'gateway.jwksEgress.external.fqdns[0].matchName=keys.example.com' --set networkPolicy.flavor=kubernetes 2>/dev/null | $(CTRL_POLICY) | grep -q 'keys.example.com\|cidr: 0.0.0.0/0'; then \
		echo "FAIL: the kubernetes controller policy acted on gateway.jwksEgress.external.fqdns, which selects a name it cannot express"; exit 1; fi
	@echo "--> gateway.jwksEgress.external: null renders, and the schema types cidrs"
	@printf 'gateway:\n  jwksEgress:\n    enabled: true\n    external: null\n' >$(VERIFY_TMP)/vw-jwks-null-external.yaml
	$(call managers_must_pass,an explicitly null external block,$(JWKS_INCLUSTER) -f $(VERIFY_TMP)/vw-jwks-null-external.yaml)
	@for bad in 999.1.1.1/40 10.0.0.0/40 nonsense/24 ::::/64 2001:db8::/129 12345::/64 1:2:3:4:5:6:7:8:9/64 2001:db8::1; do \
		if $(HELM) template t $(CONNECTIVITY_DIR) $(JWKS_INCLUSTER) --set "gateway.jwksEgress.external.cidrs[0]=$$bad" >/dev/null 2>&1; then \
			echo "FAIL: gateway.jwksEgress.external.cidrs accepted $$bad"; exit 1; fi; \
	done
	@for good in 10.20.30.0/24 2001:db8::/64 ::/0 ::1/128 fe80::1/64 2001:0db8:85a3:0000:0000:8a2e:0370:7334/128 ::ffff:192.0.2.1/128; do \
		$(HELM) template t $(CONNECTIVITY_DIR) $(JWKS_INCLUSTER) --set "gateway.jwksEgress.external.cidrs[0]=$$good" >/dev/null 2>&1 || { \
			echo "FAIL: gateway.jwksEgress.external.cidrs refused the valid block $$good"; exit 1; }; \
	done
	@echo "--> the meta chart declares gateway.jwksEgress.external (schema symmetry)"
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml $(FLEET_APIS) --set 'gateway.jwksEgress.external.cidrs[0]=10.20.30.0/24' --set gateway.jwksEgress.external.port=8443 >/dev/null 2>&1 || { echo "FAIL: the meta chart rejects gateway.jwksEgress.external"; exit 1; }
	@echo "--> an external host needs no gateway.jwksEgress; an in-cluster one still does"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(JWKS_EXTERNAL) >/dev/null 2>&1 || { echo "FAIL: an external JWKS host is refused without gateway.jwksEgress"; exit 1; }
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(JWKS_BASE) --set global.identity.issuerUrl=https://dex.ci.example.com >/dev/null 2>&1; then \
		echo "FAIL: an in-cluster JWKS host was accepted without gateway.jwksEgress"; exit 1; fi
	@echo "--> port 443 implies TLS on both routes, against the system trust: the platform CA is for an issuer jwks.tls.enabled names"
	@for route in kagent-controller agent-manager; do \
		case $$route in \
			kagent-controller) flags="$(JWKS_EXTERNAL)"; key=kagent.controllerRoute.jwtAuthentication;; \
			agent-manager) flags="$(MANAGERS_ON) --set agentManager.route.enabled=true --set agentManager.route.jwtAuthentication.enabled=true --set agentManager.route.jwtAuthentication.jwks.host=www.googleapis.com --set agentManager.route.jwtAuthentication.jwks.port=443"; key=agentManager.route.jwtAuthentication;; \
		esac; \
		$(HELM) template t $(CONNECTIVITY_DIR) $$flags --set global.identity.ca.secretName=platform-ca 2>/dev/null | awk "/^  name: $$route-jwks\$$/{f=1} f&&/^---\$$/{exit} f" >$(VERIFY_TMP)/vw-jwks-tls-$$route.out; \
		[ -s $(VERIFY_TMP)/vw-jwks-tls-$$route.out ] || { echo "FAIL: no $$route-jwks backend rendered"; exit 1; }; \
		grep -q 'tls:' $(VERIFY_TMP)/vw-jwks-tls-$$route.out || { echo "FAIL: $$route-jwks does not originate TLS on port 443, so the fetch stays plain HTTP"; cat $(VERIFY_TMP)/vw-jwks-tls-$$route.out; exit 1; }; \
		if grep -q 'name: platform-ca' $(VERIFY_TMP)/vw-jwks-tls-$$route.out; then echo "FAIL: $$route-jwks on implied TLS pins the platform identity CA, which never issued a public certificate"; cat $(VERIFY_TMP)/vw-jwks-tls-$$route.out; exit 1; fi; \
		$(HELM) template t $(CONNECTIVITY_DIR) $$flags --set global.identity.ca.secretName=platform-ca --set $$key.jwks.tls.enabled=true 2>/dev/null | awk "/^  name: $$route-jwks\$$/{f=1} f&&/^---\$$/{exit} f" | grep -q 'name: platform-ca' || { echo "FAIL: $$route-jwks with jwks.tls.enabled does not fall back to global.identity.ca.secretName"; exit 1; }; \
		$(HELM) template t $(CONNECTIVITY_DIR) $$flags --set global.identity.ca.secretName=platform-ca --set $$key.jwks.tls.caSecretName=route-ca 2>/dev/null | awk "/^  name: $$route-jwks\$$/{f=1} f&&/^---\$$/{exit} f" | grep -q 'name: route-ca' || { echo "FAIL: $$route-jwks ignores jwks.tls.caSecretName on implied TLS"; exit 1; }; \
	done
	@echo "--> an in-cluster plain-HTTP port keeps its plain fetch"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(JWKS_INCLUSTER) --set global.identity.ca.secretName=platform-ca 2>/dev/null | awk '/^  name: kagent-controller-jwks$$/{f=1} f&&/^---$$/{exit} f' | grep -q 'policies:' && { echo "FAIL: the in-cluster Dex fetch on 5556 originates TLS"; exit 1; } || true
	@echo "--> a host of the wrong shape fails the render, on every route, with or without a policy"
	$(call managers_must_fail,an empty host,$(JWKS_INCLUSTER) --set kagent.controllerRoute.jwtAuthentication.jwks.host=,jwks.host is empty)
	$(call managers_must_fail,a host with the port glued on,$(JWKS_INCLUSTER) --set 'kagent.controllerRoute.jwtAuthentication.jwks.host=dex.example.com:5556',which carries a port)
	$(call managers_must_fail,an out-of-range dotted quad,$(JWKS_EXTERNAL) --set kagent.controllerRoute.jwtAuthentication.jwks.host=1.2.3.999 --set kagent.controllerRoute.jwtAuthentication.jwks.port=8443,an address literal)
	$(call managers_must_fail,a malformed host with the policies off,$(JWKS_INCLUSTER) --set networkPolicy.enabled=false --set 'kagent.controllerRoute.jwtAuthentication.jwks.host=dex.example.com:5556',which carries a port)
	$(call managers_must_fail,an address with the port glued on,$(JWKS_EXTERNAL) --set 'kagent.controllerRoute.jwtAuthentication.jwks.host=10.0.0.1:5556',which carries a port)
	$(call managers_must_fail,a bracketed IPv6 address with a port,$(JWKS_EXTERNAL) --set 'kagent.controllerRoute.jwtAuthentication.jwks.host=[2001:db8::1]:443',which carries a port)
	$(call managers_must_fail,a bare IPv6 literal,$(JWKS_EXTERNAL) --set 'kagent.controllerRoute.jwtAuthentication.jwks.host=2001:db8::1' --set kagent.controllerRoute.jwtAuthentication.jwks.port=8443,an address literal)
	@echo "--> a host that is not a hostname fails the render: the JWKS path and the empty label a wide rule would hide"
	$(call managers_must_fail,the JWKS path glued on,$(JWKS_EXTERNAL) --set 'kagent.controllerRoute.jwtAuthentication.jwks.host=accounts.google.com/keys',which is not a valid hostname)
	$(call managers_must_fail,an empty label,$(JWKS_EXTERNAL) --set kagent.controllerRoute.jwtAuthentication.jwks.host=a..b.example.com,which is not a valid hostname)
	$(call managers_must_fail,a label that ends with a hyphen,$(JWKS_EXTERNAL) --set kagent.controllerRoute.jwtAuthentication.jwks.host=keys-.example.com,which is not a valid hostname)
	$(call managers_must_fail,the same shape with the policies off,$(JWKS_INCLUSTER) --set networkPolicy.enabled=false --set 'kagent.controllerRoute.jwtAuthentication.jwks.host=accounts.google.com/keys',which is not a valid hostname)
	$(call managers_must_pass,a hostname carrying a hyphen and an underscore,$(JWKS_EXTERNAL) --set kagent.controllerRoute.jwtAuthentication.jwks.host=oidc_keys.my-idp.example.com)
	@echo "--> an svc label the search path never produces is a public host, not an in-cluster one"
	$(call managers_must_pass,a public host carrying an svc label,$(JWKS_EXTERNAL) --set kagent.controllerRoute.jwtAuthentication.jwks.host=a.b.svc.example.com)
	@$(HELM) template t $(CONNECTIVITY_DIR) $(JWKS_EXTERNAL) --set kagent.controllerRoute.jwtAuthentication.jwks.host=a.b.svc.example.com --set networkPolicy.flavor=cilium 2>/dev/null | $(CTRL_POLICY) | grep -q 'matchName: "a.b.svc.example.com"' || { echo "FAIL: a public host with an svc label was read as in-cluster and got no egress rule"; exit 1; }
	@for form in dex.giantswarm.svc dex.giantswarm.svc.cluster dex.giantswarm.svc.cluster.local dex.giantswarm.svc.cluster.local. DEX.Giantswarm.SVC.Cluster.Local; do \
		if $(HELM) template t $(CONNECTIVITY_DIR) $(JWKS_ISSUER_INCLUSTER) --set kagent.controllerRoute.jwtAuthentication.jwks.host=$$form --set networkPolicy.flavor=cilium 2>/dev/null | $(CTRL_POLICY) | grep -q 'matchName'; then \
			echo "FAIL: the in-cluster form $$form rendered an external name selector"; exit 1; fi; \
		if $(HELM) template t $(CONNECTIVITY_DIR) $(JWKS_ISSUER_INCLUSTER) --set kagent.controllerRoute.jwtAuthentication.jwks.host=$$form --set networkPolicy.flavor=kubernetes 2>/dev/null | $(CTRL_POLICY) | grep -q 'cidr: 0.0.0.0/0'; then \
			echo "FAIL: the in-cluster form $$form opened every public destination on the JWKS port"; exit 1; fi; \
	done
	@echo "--> an external host is selected in its normalized form: lower case, no root dot"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(JWKS_EXTERNAL) --set kagent.controllerRoute.jwtAuthentication.jwks.host=WWW.GoogleAPIs.com. --set networkPolicy.flavor=cilium 2>/dev/null | $(CTRL_POLICY) | grep -q 'matchName: "www.googleapis.com"' || { echo "FAIL: the external JWKS host is not selected in its normalized form"; exit 1; }
	$(call managers_must_fail,the agent-manager route rejects the same shape,$(MANAGERS_ON) --set agentManager.route.enabled=true --set agentManager.route.jwtAuthentication.enabled=true --set 'agentManager.route.jwtAuthentication.jwks.host=keys.example.com:443',which carries a port)
	@echo "--> a host of fewer than three labels fails the render, Service short name and public issuer alike"
	$(call managers_must_fail,a two-label public issuer,$(JWKS_INCLUSTER) --set kagent.controllerRoute.jwtAuthentication.jwks.host=okta.com --set kagent.controllerRoute.jwtAuthentication.jwks.port=5556,fewer than three labels)
	$(call managers_must_fail,a short Service name,$(JWKS_INCLUSTER) --set kagent.controllerRoute.jwtAuthentication.jwks.host=dex.giantswarm --set kagent.controllerRoute.jwtAuthentication.jwks.port=5556,fewer than three labels)
	$(call managers_must_fail,a single-label host,$(JWKS_INCLUSTER) --set kagent.controllerRoute.jwtAuthentication.jwks.host=dex --set kagent.controllerRoute.jwtAuthentication.jwks.port=5556,fewer than three labels)
	$(call managers_must_pass,the qualified form of that Service,$(JWKS_INCLUSTER) --set kagent.controllerRoute.jwtAuthentication.jwks.host=dex.giantswarm.svc.cluster.local)
	$(call managers_must_pass,its .svc form,$(JWKS_INCLUSTER) --set kagent.controllerRoute.jwtAuthentication.jwks.host=dex.giantswarm.svc)
	@echo "--> an empty jwks.port fails the render, with or without a policy"
	$(call managers_must_fail,an empty port,$(JWKS_INCLUSTER) --set kagent.controllerRoute.jwtAuthentication.jwks.port=null,jwks.port is empty)
	$(call managers_must_fail,an empty port with the policies off,$(JWKS_INCLUSTER) --set networkPolicy.enabled=false --set kagent.controllerRoute.jwtAuthentication.jwks.port=null,jwks.port is empty)
	@echo "--> gateway.jwksEgress.external.fqdns items are typed: a bare string fails the render"
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(JWKS_INCLUSTER) --set 'gateway.jwksEgress.external.fqdns[0]=keys.example.com' >/dev/null 2>&1; then \
		echo "FAIL: gateway.jwksEgress.external.fqdns accepted a bare string, which the Cilium CRD refuses at apply"; exit 1; fi
	@if $(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml $(FLEET_APIS) --set 'gateway.jwksEgress.external.fqdns[0]=keys.example.com' >/dev/null 2>&1; then \
		echo "FAIL: the meta chart accepted a bare string in gateway.jwksEgress.external.fqdns"; exit 1; fi
	@echo "--> an in-cluster host outside gateway.jwksEgress's namespace or port fails the render"
	$(call managers_must_fail,an in-cluster host in another namespace,$(JWKS_INCLUSTER) --set kagent.controllerRoute.jwtAuthentication.jwks.host=keycloak.identity.svc.cluster.local --set kagent.controllerRoute.jwtAuthentication.jwks.port=5556,Set gateway.jwksEgress.namespace: identity)
	$(call managers_must_fail,an in-cluster host on another port,$(JWKS_INCLUSTER) --set kagent.controllerRoute.jwtAuthentication.jwks.port=8443,gateway.jwksEgress.port is 5556)
	$(call managers_must_pass,the matching namespace and port are accepted,$(JWKS_INCLUSTER) --set kagent.controllerRoute.jwtAuthentication.jwks.host=keycloak.identity.svc.cluster.local --set gateway.jwksEgress.namespace=identity)
	$(call managers_must_pass,an external host on a port jwksEgress does not name,$(JWKS_INCLUSTER) --set kagent.controllerRoute.jwtAuthentication.jwks.host=www.googleapis.com --set kagent.controllerRoute.jwtAuthentication.jwks.port=443)
	@echo "--> external.cidrs on the route's own port carries a second in-cluster issuer"
	$(call managers_must_pass,a mismatched namespace reached by address,$(JWKS_INCLUSTER) --set kagent.controllerRoute.jwtAuthentication.jwks.host=keycloak.identity.svc.cluster.local --set kagent.controllerRoute.jwtAuthentication.jwks.port=5556 --set 'gateway.jwksEgress.external.cidrs[0]=10.20.30.0/24' --set gateway.jwksEgress.external.port=5556)
	$(call managers_must_fail,the same blocks opened on another port,$(JWKS_INCLUSTER) --set kagent.controllerRoute.jwtAuthentication.jwks.host=keycloak.identity.svc.cluster.local --set kagent.controllerRoute.jwtAuthentication.jwks.port=5556 --set 'gateway.jwksEgress.external.cidrs[0]=10.20.30.0/24' --set gateway.jwksEgress.external.port=8443,Set gateway.jwksEgress.namespace: identity)
	@echo "--> the guards that only a rendered policy decides are silent without one"
	$(call managers_must_pass,a mismatched namespace with the policies off,$(JWKS_INCLUSTER) --set networkPolicy.enabled=false --set kagent.controllerRoute.jwtAuthentication.jwks.host=keycloak.identity.svc.cluster.local --set kagent.controllerRoute.jwtAuthentication.jwks.port=5556)
	$(call managers_must_pass,a two-label public issuer with the policies off,$(JWKS_INCLUSTER) --set networkPolicy.enabled=false --set kagent.controllerRoute.jwtAuthentication.jwks.host=okta.com --set kagent.controllerRoute.jwtAuthentication.jwks.port=5556)
	$(call managers_must_pass,a short Service name with the policies off,$(JWKS_INCLUSTER) --set networkPolicy.enabled=false --set kagent.controllerRoute.jwtAuthentication.jwks.host=dex.giantswarm --set kagent.controllerRoute.jwtAuthentication.jwks.port=5556)
	$(call managers_must_pass,an in-cluster host without jwksEgress and the policies off,$(JWKS_BASE) --set networkPolicy.enabled=false --set global.identity.issuerUrl=https://dex.ci.example.com)
	@echo "ok: the controller's JWKS egress verified"
	@echo "the standalone's ported wiring verified."

# The kagent API v2 cut-over of an installation (#346): the kagent_v2 database
# with its derived connection Secret (postgres.databases, the hook Job in
# templates/postgres/databases-hook.yaml) and the agent-manager migrate
# Job (agentManager.migration, templates/kagent/migrate-*.yaml). PICK selects one
# object of a render by kind and name (tests/pick-doc.py; an awk range picks the
# first object of a kind, wrong as soon as two Jobs render).
PICK := python3 tests/pick-doc.py
MIGRATION_ON := $(MANAGERS_MIN) --set components.agent-manager.enabled=true
# agentPlatformOrganizations.enabled needs the llm listener and its routing policy,
# the agents' Flux identity and the API hostname (giantswarm/agent-platform#759, #1268),
# and the operator's names the meta chart derives (OPERATOR_VALUES, #1278).
OPERATOR_VALUES := tests/fixtures/organizations-operator-values.yaml
MIGRATION_TENANTS := --set agentPlatformOrganizations.enabled=true --set kagent.fluxServiceAccountName=kagent-flux --set global.domain=ci.example.com --set llmRouting.enabled=true --api-versions admissionregistration.k8s.io/v1/MutatingAdmissionPolicy -f $(OPERATOR_VALUES)
# The migrate Job's image: agent-manager's own release, the floor of the meta chart's
# components.agent-manager.versionRange (the meta chart derives agentManager.migration.image.tag from it,
# giantswarm/giantswarm#38902), mirrored as the connectivity chart's default. Read from the values, never a literal.
MIGRATION_PIN = python3 tests/floors.py --chart $(CHART_DIR) floor agent-manager
MIGRATION_PIN_META = python3 -c "import yaml; print(yaml.safe_load(open('$(CHART_DIR)/values.yaml'))['agentManager']['migration']['image']['tag'])"
MIGRATION_PIN_CONNECTIVITY = python3 -c "import yaml; print(yaml.safe_load(open('$(CONNECTIVITY_DIR)/values.yaml'))['agentManager']['migration']['image']['tag'])"
MIGRATION_JOB := agent-platform-connectivity-agent-manager-migrate
# The run the start hook creates from the CronJob: its name carries the 8-hex
# hash of the pod template.
MIGRATION_RUN := create job $(MIGRATION_JOB)-[0-9a-f]{8} --from=cronjob/$(MIGRATION_JOB)
# The destinations an egress policy names, normalized for a diff between two
# policies: cilium — FQDN selectors and CIDR blocks; kubernetes — ipBlock CIDRs;
# quotes dropped, sorted (verify-migration, #433).
EGRESS_NAMES := grep -E '^ *-? ?(matchName|matchPattern): |^ *- [0-9]+(\.[0-9]+){3}/[0-9]+$$' | sed -E "s/^ *-? ?//; s/['\"]//g" | sort
EGRESS_BLOCKS := grep -E '^ *cidr: ' | sed -E "s/^ *//; s/['\"]//g" | sort

.PHONY: verify-organization-erasure
verify-organization-erasure: ## Assert agent-platform-operator's access for the erasure of deleted organizations (agentPlatformOrganizations.enabled, giantswarm/giantswarm#38988) in the connectivity chart: off by default nothing renders; on with kagent the ClusterRole agent-platform:organization-erasure holds exactly list and delete on sessions.api.kagent.dev, bound to the operator's ServiceAccount in the release namespace; with network policies on the kagent controller's API port admits the operator's pods in both flavors; on with the Crossplane snapshot store on AWS the IAM role <store role>-operator beside Substrate's, trusted for that ServiceAccount only, allows s3:ListBucket only with an s3:prefix that starts with a UID segment and s3:DeleteObject only under one, evaluated with IAM's wildcards against an organization's keys (pass) and the platform Harness's prefix, other first segments, other buckets and other actions (refused); the role takes the name agentPlatformOrganizations.operator.awsRoleName gives and the render fails without it; the store off renders no IAM role, kagent off fails the render. The operator's names are the meta chart's (tests/fixtures/organizations-operator-values.yaml, verify-operator-names'); the machine caller is verify-kagent-extensions'. Needs PyYAML. HELM selects the binary.
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-organization-erasure.py $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-substrate-store
SUBSTRATE_STORE_CI := $(CONNECTIVITY_DIR)/ci/test-substrate-store-aws-values.yaml
# The account id apart: Helm applies --set-string after --set, so the numeric-id guard below builds on the base.
SUBSTRATE_STORE_META_BASE := $(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml $(ENGINE_OFF) --set kagent.harness.snapshotLocation= --set kagent.harness.snapshotStore.crossplane.enabled=true --set kagent.harness.snapshotStore.crossplane.providerConfigRef=ci --set kagent.harness.snapshotStore.crossplane.region=eu-central-1 --set kagent.harness.snapshotStore.crossplane.aws.bucketName=giantswarm-ci-substrate --set kagent.harness.snapshotStore.crossplane.aws.oidcProvider=irsa.ci.example.com
SUBSTRATE_STORE_META := $(SUBSTRATE_STORE_META_BASE) --set-string kagent.harness.snapshotStore.crossplane.aws.accountId=123456789012
SUBSTRATE_STORE_CAPZ_CI := $(CONNECTIVITY_DIR)/ci/test-substrate-store-capz-values.yaml
SUBSTRATE_STORE_CAPZ_SET := --set kagent.harness.snapshotStore.crossplane.provider=capz --set kagent.harness.snapshotStore.crossplane.region=westeurope --set kagent.harness.snapshotStore.crossplane.capz.storageAccountName=giantswarmcisubstrate --set kagent.harness.snapshotStore.crossplane.capz.containerName=giantswarm-ci-substrate --set kagent.harness.snapshotStore.crossplane.capz.resourceGroup=ci --set kagent.harness.snapshotStore.crossplane.capz.subscriptionId=00000000-0000-0000-0000-000000000000 --set kagent.harness.snapshotStore.crossplane.capz.workloadIdentity.oidcIssuerUrl=https://oidc.ci.example.com/ --set kagent.harness.snapshotStore.crossplane.capz.workloadIdentity.providerKubernetes.providerConfigRef=ci-kubernetes
SUBSTRATE_STORE_META_CAPZ := $(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml $(ENGINE_OFF) --set kagent.harness.snapshotLocation= --set kagent.harness.snapshotStore.crossplane.enabled=true --set kagent.harness.snapshotStore.crossplane.providerConfigRef=ci $(SUBSTRATE_STORE_CAPZ_SET)
# The façade alone: no Crossplane block, an account provisioned by hand (or a lab's Azurite) named in s3proxy.azure.*.
SUBSTRATE_STORE_S3PROXY := --set kagent.harness.snapshotLocation= --set kagent.harness.snapshotStore.s3proxy.enabled=true --set kagent.harness.snapshotStore.s3proxy.azure.endpoint=http://azurite.agent-platform.svc:10000/devstoreaccount1 --set kagent.harness.snapshotStore.s3proxy.azure.account=devstoreaccount1 --set kagent.harness.snapshotStore.s3proxy.azure.container=ate-snapshots --set kagent.harness.snapshotStore.s3proxy.azure.accountKeySecretRef.name=azurite --set kagent.harness.snapshotStore.s3proxy.azure.accountKeySecretRef.key=key
verify-substrate-store: ## Assert Agent Substrate's snapshot store (kagent.harness.snapshotStore, #411): off by default nothing renders; on, the connectivity chart renders the Crossplane Bucket (+ a lifecycle that only aborts incomplete multipart uploads and expires nothing (#792), public-access block, TLS-only policy, never deleted, kept) and the IAM Role trusted by the atelet and ate-api-server ServiceAccounts in ate-system with the S3 policy on the bucket; the meta chart derives kagent.harness.snapshotLocation (s3://<bucket>/<prefix>) for the kagent release and holds the block back from it, forwards the role annotation to both ServiceAccounts of the substrate release next to an installation's own annotations; provider capz (#417) renders the Azure Account (TLS-only, private, soft delete, never deleted, kept), Container, no lifecycle ManagementPolicy (#792), the UserAssignedIdentity + FederatedIdentityCredential for the s3proxy ServiceAccount, the bridged RoleAssignment and client-id Secret, and the s3proxy façade (Deployment from gsoci with ephemeral-storage requests and limit and its two emptyDirs bounded by the limit (#438), Service, the key pair in both namespaces, PDB, network policies, Substrate's egress to it); the façade alone renders no Crossplane object and reads an account key; the meta chart derives s3://<container>/<prefix> and the façade's S3 environment on both substrate components next to an installation's own; the guards (a disagreeing explicit location, role or s3proxy.azure.*, an unknown provider, missing inputs, a numeric account id, a bad account name, a left-over lifecycleDays, the bundled store on, an own S3 variable, the façade without an ephemeral-storage request or limit). Off renders as before.
	@echo "====> $@"
	@echo "--> off by default: no Crossplane object of the store in the substrate render, nothing derived"
	@$(HELM) template t $(CONNECTIVITY_DIR) -f $(CONNECTIVITY_DIR)/ci/test-substrate-values.yaml >$(VERIFY_TMP)/vss-off.out 2>&1 || { cat $(VERIFY_TMP)/vss-off.out; exit 1; }
	@python3 tests/verify-substrate-store-objects.py $(VERIFY_TMP)/vss-off.out || { echo "FAIL: the snapshot store renders with the block off"; exit 1; }
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml $(ENGINE_OFF) >$(VERIFY_TMP)/vss-meta-off.out 2>&1 || { cat $(VERIFY_TMP)/vss-meta-off.out; exit 1; }
	@grep -q 'snapshotLocation: s3://ci-agent-snapshots/agents' $(VERIFY_TMP)/vss-meta-off.out || { echo "FAIL: the explicit snapshotLocation does not reach the kagent release with the store off"; exit 1; }
	@if grep -q 'eks.amazonaws.com/role-arn' $(VERIFY_TMP)/vss-meta-off.out; then echo "FAIL: a role annotation is derived with the store off"; exit 1; fi
	@echo "ok: off by default"
	@echo "--> connectivity, block on: bucket quartet + role"
	@$(HELM) template t $(CONNECTIVITY_DIR) -f $(SUBSTRATE_STORE_CI) >$(VERIFY_TMP)/vss-on.out 2>&1 || { cat $(VERIFY_TMP)/vss-on.out; exit 1; }
	@for kind in Bucket BucketLifecycleConfiguration BucketPublicAccessBlock BucketPolicy Role; do \
		grep -A3 "^kind: $$kind$$" $(VERIFY_TMP)/vss-on.out | grep -q '^  name: giantswarm-ci-substrate$$' || { echo "FAIL: $$kind giantswarm-ci-substrate missing from the store render"; exit 1; }; \
	done
	@awk '/^kind: Bucket$$/,/^---/' $(VERIFY_TMP)/vss-on.out >$(VERIFY_TMP)/vss-bucket.out
	@grep -q 'helm.sh/resource-policy: keep' $(VERIFY_TMP)/vss-bucket.out || { echo "FAIL: the bucket is not kept on uninstall"; exit 1; }
	@if grep -q '"\*"' $(VERIFY_TMP)/vss-bucket.out; then echo "FAIL: the bucket carries the full management policy (it must never be deleted by Crossplane)"; exit 1; fi
	@grep -q 'app: agent-platform-substrate' $(VERIFY_TMP)/vss-bucket.out || { echo "FAIL: the bucket does not carry the substrate app tag"; exit 1; }
	@grep -q 'installation: ci' $(VERIFY_TMP)/vss-bucket.out || { echo "FAIL: the installation's own tag is missing"; exit 1; }
	@awk '/^kind: BucketLifecycleConfiguration$$/,/^---/' $(VERIFY_TMP)/vss-on.out >$(VERIFY_TMP)/vss-lifecycle.out
	@grep -q 'daysAfterInitiation: 1$$' $(VERIFY_TMP)/vss-lifecycle.out || { echo "FAIL: the bucket does not abort incomplete multipart uploads after a day"; exit 1; }
	@if grep -q -E 'expiration:|id: Expiration' $(VERIFY_TMP)/vss-lifecycle.out; then echo "FAIL: the snapshot bucket expires objects (every object left is a live snapshot, #792)"; exit 1; fi
	@awk '/^kind: BucketPolicy$$/,/^---/' $(VERIFY_TMP)/vss-on.out | grep -q '"aws:SecureTransport": "false"' || { echo "FAIL: no TLS-only bucket policy"; exit 1; }
	@awk '/^kind: BucketPublicAccessBlock$$/,/^---/' $(VERIFY_TMP)/vss-on.out | grep -q 'restrictPublicBuckets: true' || { echo "FAIL: no public-access block"; exit 1; }
	@awk '/^apiVersion: iam\.aws\.upbound\.io\//{a=1;next} a&&/^kind: Role$$/{f=1} {a=0} f&&/^---/{f=0} f' $(VERIFY_TMP)/vss-on.out >$(VERIFY_TMP)/vss-role.out
	@grep -q '"irsa.ci.example.com:sub": "system:serviceaccount:ate-system:atelet"' $(VERIFY_TMP)/vss-role.out || { echo "FAIL: the role does not trust atelet"; exit 1; }
	@grep -q '"irsa.ci.example.com:sub": "system:serviceaccount:ate-system:ate-api-server"' $(VERIFY_TMP)/vss-role.out || { echo "FAIL: the role does not trust ate-api-server"; exit 1; }
	@[ "$$(grep -c 'sts:AssumeRoleWithWebIdentity' $(VERIFY_TMP)/vss-role.out)" = "2" ] || { echo "FAIL: the trust policy has not exactly two statements"; exit 1; }
	@grep -q '"arn:aws:s3:::giantswarm-ci-substrate/\*"' $(VERIFY_TMP)/vss-role.out || { echo "FAIL: the inline policy does not cover the bucket's objects"; exit 1; }
	@grep -q 'Federated": "arn:aws:iam::123456789012:oidc-provider/irsa.ci.example.com' $(VERIFY_TMP)/vss-role.out || { echo "FAIL: the trust policy does not name the OIDC provider"; exit 1; }
	@if grep -q 'kagent-pg' $(VERIFY_TMP)/vss-role.out $(VERIFY_TMP)/vss-bucket.out; then echo "FAIL: the store render leaks the postgres store's names"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) -f $(SUBSTRATE_STORE_CI) --set kagent.harness.snapshotStore.crossplane.aws.roleName=substrate-snapshots --set kagent.harness.snapshotStore.crossplane.region=cn-north-1 --set kagent.harness.snapshotStore.crossplane.observeOnly=true >$(VERIFY_TMP)/vss-cn.out 2>&1 || { cat $(VERIFY_TMP)/vss-cn.out; exit 1; }
	@grep -A3 '^kind: Role$$' $(VERIFY_TMP)/vss-cn.out | grep -q '^  name: substrate-snapshots$$' || { echo "FAIL: aws.roleName does not name the role"; exit 1; }
	@grep -q '"arn:aws-cn:s3:::giantswarm-ci-substrate"' $(VERIFY_TMP)/vss-cn.out || { echo "FAIL: the China partition is not derived from the region"; exit 1; }
	@grep -q 'sts.amazonaws.com.cn' $(VERIFY_TMP)/vss-cn.out || { echo "FAIL: the China STS audience is missing"; exit 1; }
	@if awk '/^kind: Bucket$$/,/^---/' $(VERIFY_TMP)/vss-cn.out | grep -q -- '- Create'; then echo "FAIL: observeOnly still creates"; exit 1; fi
	@echo "ok: connectivity renders the store"
	@echo "--> meta chart, block on: the derived location for kagent, the block held back, the role annotation on both substrate ServiceAccounts"
	@$(SUBSTRATE_STORE_META) >$(VERIFY_TMP)/vss-meta.out 2>&1 || { cat $(VERIFY_TMP)/vss-meta.out; exit 1; }
	@awk '/^  name: kagent$$/,/^---/' $(VERIFY_TMP)/vss-meta.out >$(VERIFY_TMP)/vss-meta-kagent.out
	@grep -q 'snapshotLocation: s3://giantswarm-ci-substrate/kagent' $(VERIFY_TMP)/vss-meta-kagent.out || { echo "FAIL: kagent.harness.snapshotLocation is not derived from the bucket and prefix"; exit 1; }
	@if grep -q 'snapshotStore' $(VERIFY_TMP)/vss-meta-kagent.out; then echo "FAIL: the store block is forwarded to the kagent chart (components.kagent.omitKeys harness.snapshotStore)"; exit 1; fi
	@awk '/^  name: substrate$$/,/^---/' $(VERIFY_TMP)/vss-meta.out >$(VERIFY_TMP)/vss-meta-substrate.out
	@[ "$$(grep -c 'eks.amazonaws.com/role-arn: arn:aws:iam::123456789012:role/giantswarm-ci-substrate' $(VERIFY_TMP)/vss-meta-substrate.out)" = "2" ] || { echo "FAIL: the role annotation does not reach both substrate ServiceAccounts"; cat $(VERIFY_TMP)/vss-meta-substrate.out; exit 1; }
	@for k in atelet ateApi; do sed -n "/^    $$k:/,/^    [a-zA-Z]*:/p" $(VERIFY_TMP)/vss-meta-substrate.out | grep -q 'eks.amazonaws.com/role-arn' || { echo "FAIL: substrate.$$k.serviceAccount.annotations lacks the role"; exit 1; }; done
	@awk '/^  name: agent-platform-connectivity$$/,/^---/' $(VERIFY_TMP)/vss-meta.out | grep -q 'bucketName: giantswarm-ci-substrate' || { echo "FAIL: the store block does not reach the connectivity release"; exit 1; }
	@$(SUBSTRATE_STORE_META) --set kagent.harness.snapshotStore.prefix= 2>&1 | grep -q 'snapshotLocation: s3://giantswarm-ci-substrate$$' || { echo "FAIL: an empty prefix does not derive s3://<bucket>"; exit 1; }
	@$(SUBSTRATE_STORE_META) --set kagent.harness.snapshotLocation=s3://giantswarm-ci-substrate/kagent >/dev/null 2>&1 || { echo "FAIL: an explicit location that agrees with the store is refused"; exit 1; }
	@$(SUBSTRATE_STORE_META) --set 'substrate.atelet.serviceAccount.annotations.foo=bar' >$(VERIFY_TMP)/vss-meta-own.out 2>&1 || { cat $(VERIFY_TMP)/vss-meta-own.out; exit 1; }
	@sed -n '/^    atelet:/,/^    [a-zA-Z]*:/p' $(VERIFY_TMP)/vss-meta-own.out | grep -q 'foo: bar' || { echo "FAIL: an installation's own atelet ServiceAccount annotation is dropped by the derivation"; exit 1; }
	@echo "ok: the meta chart derives the location and the annotations"
	@echo "--> connectivity, capz: account, container, lifecycle, identity, federated credential, the bridging Objects, the façade"
	@$(HELM) template t $(CONNECTIVITY_DIR) -f $(SUBSTRATE_STORE_CAPZ_CI) >$(VERIFY_TMP)/vss-capz.out 2>&1 || { cat $(VERIFY_TMP)/vss-capz.out; exit 1; }
	@for kind in Account; do grep -A3 "^kind: $$kind$$" $(VERIFY_TMP)/vss-capz.out | grep -q '^  name: giantswarmcisubstrate$$' || { echo "FAIL: $$kind giantswarmcisubstrate missing from the capz render"; exit 1; }; done
	@grep -A3 '^kind: Container$$' $(VERIFY_TMP)/vss-capz.out | grep -q '^  name: giantswarm-ci-substrate$$' || { echo "FAIL: the Container is missing"; exit 1; }
	@for kind in UserAssignedIdentity FederatedIdentityCredential; do grep -A3 "^kind: $$kind$$" $(VERIFY_TMP)/vss-capz.out | grep -q '^  name: giantswarm-ci-substrate-identity$$' || { echo "FAIL: $$kind giantswarm-ci-substrate-identity missing (workloadIdentity.identityName defaults to <containerName>-identity)"; exit 1; }; done
	@awk '/^kind: Account$$/,/^---/' $(VERIFY_TMP)/vss-capz.out >$(VERIFY_TMP)/vss-capz-account.out
	@grep -q 'helm.sh/resource-policy: keep' $(VERIFY_TMP)/vss-capz-account.out || { echo "FAIL: the account is not kept on uninstall"; exit 1; }
	@if grep -q '"\*"' $(VERIFY_TMP)/vss-capz-account.out; then echo "FAIL: the account carries the full management policy (it must never be deleted by Crossplane)"; exit 1; fi
	@grep -q 'enableHttpsTrafficOnly: true' $(VERIFY_TMP)/vss-capz-account.out || { echo "FAIL: the account is not TLS-only"; exit 1; }
	@grep -q 'allowNestedItemsToBePublic: false' $(VERIFY_TMP)/vss-capz-account.out || { echo "FAIL: the account allows public blobs"; exit 1; }
	@grep -q 'app: agent-platform-substrate' $(VERIFY_TMP)/vss-capz-account.out || { echo "FAIL: the account does not carry the substrate app tag"; exit 1; }
	@if grep -q '^kind: ManagementPolicy$$' $(VERIFY_TMP)/vss-capz.out; then echo "FAIL: the capz store renders a lifecycle ManagementPolicy (every blob left is a live snapshot, #792)"; exit 1; fi
	@awk '/^kind: FederatedIdentityCredential$$/,/^---/' $(VERIFY_TMP)/vss-capz.out | grep -q 'subject: "system:serviceaccount:default:substrate-s3proxy"' || { echo "FAIL: the federated credential does not name the s3proxy ServiceAccount"; exit 1; }
	@grep -q 'roleDefinitionName: Storage Blob Data Contributor' $(VERIFY_TMP)/vss-capz.out || { echo "FAIL: no Storage Blob Data Contributor assignment"; exit 1; }
	@grep -A1 'roleDefinitionName: Storage Blob Data Contributor' $(VERIFY_TMP)/vss-capz.out | grep -q 'scope: "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/ci/providers/Microsoft.Storage/storageAccounts/giantswarmcisubstrate"' || { echo "FAIL: the Data Contributor assignment is not scoped to the storage account (generateUserDelegationKey is an action of the account's blob service; s3proxy signs a server-side copy's source with a user delegation SAS, the golden tag's copy)"; exit 1; }
	@[ "$$(grep -c '^      kind: RoleAssignment$$' $(VERIFY_TMP)/vss-capz.out)" = 1 ] || { echo "FAIL: the identity holds more than one role assignment (one data role on the account; a second role needs its own admission from a condition-bound Crossplane identity)"; exit 1; }
	@if grep -q 'roleDefinitionName: Storage Blob Delegator' $(VERIFY_TMP)/vss-capz.out; then echo "FAIL: a Storage Blob Delegator assignment rendered"; exit 1; fi
	@if grep -q 'blobServices/default/containers/giantswarm-ci-substrate"' $(VERIFY_TMP)/vss-capz.out; then echo "FAIL: an assignment is scoped to the container"; exit 1; fi
	@grep -q 'toFieldPath: stringData.AZURE_CLIENT_ID' $(VERIFY_TMP)/vss-capz.out || { echo "FAIL: the identity's client id is not bridged into the pods' Secret"; exit 1; }
	@grep -q 'name: provider-kubernetes-ci' $(VERIFY_TMP)/vss-capz.out || { echo "FAIL: the provider-kubernetes RBAC does not name the ServiceAccount"; exit 1; }
	@awk '/^kind: Deployment$$/,/^---/' $(VERIFY_TMP)/vss-capz.out >$(VERIFY_TMP)/vss-capz-deploy.out
	@grep -q 'image: gsoci.azurecr.io/giantswarm/s3proxy:' $(VERIFY_TMP)/vss-capz-deploy.out || { echo "FAIL: the s3proxy image is not pulled from gsoci"; exit 1; }
	@grep -q 'azure.workload.identity/use: "true"' $(VERIFY_TMP)/vss-capz-deploy.out || { echo "FAIL: the s3proxy pods do not use Workload Identity"; exit 1; }
	@grep -q 'value: "https://giantswarmcisubstrate.blob.core.windows.net"' $(VERIFY_TMP)/vss-capz-deploy.out || { echo "FAIL: JCLOUDS_ENDPOINT is not the account's blob endpoint"; exit 1; }
	@grep -A1 'name: JCLOUDS_CREDENTIAL$$' $(VERIFY_TMP)/vss-capz-deploy.out | grep -q 'value: ""' || { echo "FAIL: capz does not set JCLOUDS_CREDENTIAL to the empty string (the image's default remote-credential would make s3proxy sign with a shared key instead of DefaultAzureCredential, #436)"; exit 1; }
	@if grep -A3 'name: JCLOUDS_CREDENTIAL$$' $(VERIFY_TMP)/vss-capz-deploy.out | grep -q 'secretKeyRef'; then echo "FAIL: capz hands s3proxy an account key (DefaultAzureCredential expected)"; exit 1; fi
	@grep -q 'name: AZURE_CLIENT_ID' $(VERIFY_TMP)/vss-capz-deploy.out || { echo "FAIL: AZURE_CLIENT_ID is not read from the bridged Secret"; exit 1; }
	@[ "$$(grep -c '^kind: Secret$$' $(VERIFY_TMP)/vss-capz.out)" = "2" ] || { echo "FAIL: the key pair is not rendered in both the release namespace and ate-system"; exit 1; }
	@[ "$$(awk '/^kind: Secret$$/,/^---/' $(VERIFY_TMP)/vss-capz.out | grep -c 'helm.sh/resource-policy: keep')" = "2" ] || { echo "FAIL: a key-pair Secret is not kept on uninstall"; exit 1; }
	@grep -q 'readOnlyRootFilesystem: true' $(VERIFY_TMP)/vss-capz-deploy.out || { echo "FAIL: the façade's root filesystem is writable"; exit 1; }
	@grep -q 'runAsNonRoot: true' $(VERIFY_TMP)/vss-capz-deploy.out || { echo "FAIL: the façade runs as root"; exit 1; }
	@grep -q 'automountServiceAccountToken: false' $(VERIFY_TMP)/vss-capz-deploy.out || { echo "FAIL: the façade mounts the default ServiceAccount token"; exit 1; }
	@grep -q 'name: S3PROXY_JAVA_OPTS' $(VERIFY_TMP)/vss-capz-deploy.out || { echo "FAIL: the façade's JVM options are not set"; exit 1; }
	@grep -A2 '^ *limits:$$' $(VERIFY_TMP)/vss-capz-deploy.out | grep -q 'ephemeral-storage: 1Gi' || { echo "FAIL: the façade has no ephemeral-storage limit (Kyverno require-emptydir-requests-and-limits, #438)"; exit 1; }
	@grep -A3 '^ *requests:$$' $(VERIFY_TMP)/vss-capz-deploy.out | grep -q 'ephemeral-storage: 256Mi' || { echo "FAIL: the façade has no ephemeral-storage request (Kyverno require-emptydir-requests-and-limits, #438)"; exit 1; }
	@[ "$$(grep -c 'sizeLimit: "1Gi"' $(VERIFY_TMP)/vss-capz-deploy.out)" = "2" ] || { echo "FAIL: the façade's two emptyDirs (/tmp, /data) are not both bounded by the ephemeral-storage limit"; exit 1; }
	@if grep -q 'emptyDir: {}' $(VERIFY_TMP)/vss-capz-deploy.out; then echo "FAIL: the façade mounts an unbounded emptyDir"; exit 1; fi
	@awk '/^  template:$$/{t=1} /^    spec:$$/{t=0} t' $(VERIFY_TMP)/vss-capz-deploy.out >$(VERIFY_TMP)/vss-capz-podmeta.out
	@if grep -qE 'helm.sh/chart|app.kubernetes.io/version' $(VERIFY_TMP)/vss-capz-podmeta.out; then echo "FAIL: the façade's pod template carries a chart-version label (helm.sh/chart, app.kubernetes.io/version): every release would roll it (#941)"; exit 1; fi
	@grep -q 'helm.sh/chart' $(VERIFY_TMP)/vss-capz-deploy.out || { echo "FAIL: the façade's Deployment lost helm.sh/chart from its own metadata"; exit 1; }
	@[ "$$(awk '/^  selector:$$/{s=1;next} s&&/^  [a-z]/{s=0} s' $(VERIFY_TMP)/vss-capz-deploy.out)" = "$$(printf '    matchLabels:\n      app.kubernetes.io/component: snapshot-store\n      app.kubernetes.io/name: s3proxy')" ] || { echo "FAIL: the façade's selector moved (spec.selector is immutable: an upgrade would be refused)"; exit 1; }
	@rm -rf $(VERIFY_TMP)/vss-bump && cp -r $(CONNECTIVITY_DIR) $(VERIFY_TMP)/vss-bump && sed -i.bak -e 's/^version: .*/version: 99.0.0/' -e 's/^appVersion: .*/appVersion: "99.0.0"/' $(VERIFY_TMP)/vss-bump/Chart.yaml && rm $(VERIFY_TMP)/vss-bump/Chart.yaml.bak
	@$(HELM) template t $(VERIFY_TMP)/vss-bump -f $(SUBSTRATE_STORE_CAPZ_CI) 2>&1 | awk '/^kind: Deployment$$/,/^---/' | awk '/^  template:$$/{t=1} t' >$(VERIFY_TMP)/vss-bump-tpl.out
	@awk '/^  template:$$/{t=1} t' $(VERIFY_TMP)/vss-capz-deploy.out | diff - $(VERIFY_TMP)/vss-bump-tpl.out || { echo "FAIL: the façade's pod template differs between two chart versions: a release alone would roll it (#941)"; exit 1; }
	@[ "$$($(HELM) template t $(CONNECTIVITY_DIR) -f $(SUBSTRATE_STORE_CAPZ_CI) --set kagent.harness.snapshotStore.s3proxy.resources.limits.ephemeral-storage=2Gi 2>&1 | awk '/^kind: Deployment$$/,/^---/' | grep -c 'sizeLimit: "2Gi"')" = "2" ] || { echo "FAIL: the emptyDirs' sizeLimit does not follow s3proxy.resources.limits.ephemeral-storage"; exit 1; }
	@grep -A3 '^kind: Service$$' $(VERIFY_TMP)/vss-capz.out | grep -q '^  name: substrate-s3proxy$$' || { echo "FAIL: the s3proxy Service is missing"; exit 1; }
	@grep -q '^kind: PodDisruptionBudget$$' $(VERIFY_TMP)/vss-capz.out || { echo "FAIL: the façade has no PodDisruptionBudget"; exit 1; }
	@awk '/^  name: substrate-s3proxy-ingress$$/,/^---/' $(VERIFY_TMP)/vss-capz.out >$(VERIFY_TMP)/vss-capz-ingress.out
	@grep -q 'values: \[atelet, ate-api-server\]' $(VERIFY_TMP)/vss-capz-ingress.out || { echo "FAIL: the façade's ingress policy does not select exactly atelet and ate-api-server"; exit 1; }
	@grep -q 'kubernetes.io/metadata.name: ate-system' $(VERIFY_TMP)/vss-capz-ingress.out || { echo "FAIL: the façade's ingress policy is not scoped to ate-system"; exit 1; }
	@[ "$$(grep -c 'podSelector' $(VERIFY_TMP)/vss-capz-ingress.out)" = "2" ] || { echo "FAIL: the façade's ingress policy admits more than the two Substrate clients"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) -f $(SUBSTRATE_STORE_CAPZ_CI) --set networkPolicy.flavor=cilium >$(VERIFY_TMP)/vss-capz-cilium.out 2>&1 || { cat $(VERIFY_TMP)/vss-capz-cilium.out; exit 1; }
	@for c in substrate-atelet substrate-ate-api-server; do awk "/^  name: $$c$$/,/^---/" $(VERIFY_TMP)/vss-capz-cilium.out | grep -q 'app.kubernetes.io/name: s3proxy' || { echo "FAIL: $$c has no egress to the façade"; exit 1; }; done
	@awk '/^  name: substrate-s3proxy$$/,/^---/' $(VERIFY_TMP)/vss-capz-cilium.out | grep -q 'port: "443"' || { echo "FAIL: the façade has no egress to the blob endpoint"; exit 1; }
	@if awk '/^  name: substrate-s3proxy$$/,/^---/' $(VERIFY_TMP)/vss-capz-cilium.out | grep -A3 'toEntities' | grep -q -- '- cluster'; then echo "FAIL: with capz the façade's egress admits the cluster entity on 443 (the apiserver)"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) -f $(CONNECTIVITY_DIR)/ci/test-substrate-values.yaml $(SUBSTRATE_STORE_S3PROXY) --set networkPolicy.flavor=cilium 2>&1 | awk '/^  name: substrate-s3proxy$$/,/^---/' | grep -A3 'toEntities' | grep -q -- '- cluster' || { echo "FAIL: the façade alone has no egress to an in-cluster store"; exit 1; }
	@python3 tests/yaml-no-duplicate-keys.py $(VERIFY_TMP)/vss-capz.out || { echo "FAIL: the capz render repeats a mapping key (helm template tolerates it, the install does not)"; exit 1; }
	@echo "ok: connectivity renders the capz store and the façade"
	@echo "--> the façade alone (an account provisioned by hand, a lab's Azurite): no Crossplane object, an account key"
	@$(HELM) template t $(CONNECTIVITY_DIR) -f $(CONNECTIVITY_DIR)/ci/test-substrate-values.yaml $(SUBSTRATE_STORE_S3PROXY) >$(VERIFY_TMP)/vss-s3p.out 2>&1 || { cat $(VERIFY_TMP)/vss-s3p.out; exit 1; }
	@if grep -q -E '^kind: (Account|Container|UserAssignedIdentity|FederatedIdentityCredential|Object)$$' $(VERIFY_TMP)/vss-s3p.out; then echo "FAIL: the façade alone renders Crossplane objects"; exit 1; fi
	@awk '/^kind: Deployment$$/,/^---/' $(VERIFY_TMP)/vss-s3p.out | grep -A3 'name: JCLOUDS_CREDENTIAL$$' | grep -q 'secretKeyRef' || { echo "FAIL: the façade alone does not read the account key from the Secret"; exit 1; }
	@if awk '/^kind: Deployment$$/,/^---/' $(VERIFY_TMP)/vss-s3p.out | grep -q 'azure.workload.identity'; then echo "FAIL: the façade alone claims Workload Identity"; exit 1; fi
	@awk '/^kind: Deployment$$/,/^---/' $(VERIFY_TMP)/vss-s3p.out >$(VERIFY_TMP)/vss-s3p-deploy.out
	@grep -A2 '^ *limits:$$' $(VERIFY_TMP)/vss-s3p-deploy.out | grep -q 'ephemeral-storage: 1Gi' || { echo "FAIL: the façade alone has no ephemeral-storage limit (#438)"; exit 1; }
	@grep -A3 '^ *requests:$$' $(VERIFY_TMP)/vss-s3p-deploy.out | grep -q 'ephemeral-storage: 256Mi' || { echo "FAIL: the façade alone has no ephemeral-storage request (#438)"; exit 1; }
	@[ "$$(grep -c 'sizeLimit: "1Gi"' $(VERIFY_TMP)/vss-s3p-deploy.out)" = "2" ] || { echo "FAIL: the façade alone's two emptyDirs are not both bounded by the ephemeral-storage limit"; exit 1; }
	@echo "ok: the façade alone"
	@echo "--> meta chart, capz: the derived location, the façade's S3 environment on both substrate components"
	@$(SUBSTRATE_STORE_META_CAPZ) >$(VERIFY_TMP)/vss-meta-capz.out 2>&1 || { cat $(VERIFY_TMP)/vss-meta-capz.out; exit 1; }
	@awk '/^  name: kagent$$/,/^---/' $(VERIFY_TMP)/vss-meta-capz.out | grep -q 'snapshotLocation: s3://giantswarm-ci-substrate/kagent' || { echo "FAIL: the location is not derived from the container and the prefix"; exit 1; }
	@if awk '/^  name: kagent$$/,/^---/' $(VERIFY_TMP)/vss-meta-capz.out | grep -q 's3proxy'; then echo "FAIL: the façade block is forwarded to the kagent chart"; exit 1; fi
	@awk '/^  name: substrate$$/,/^---/' $(VERIFY_TMP)/vss-meta-capz.out >$(VERIFY_TMP)/vss-meta-capz-substrate.out
	@[ "$$(grep -c 'value: http://substrate-s3proxy.default.svc:80' $(VERIFY_TMP)/vss-meta-capz-substrate.out)" = "1" ] || { echo "FAIL: AWS_ENDPOINT_URL does not reach the object store plugin once"; cat $(VERIFY_TMP)/vss-meta-capz-substrate.out; exit 1; }
	@sed -n '/^    objectStorePlugin:/,/^    [a-zA-Z]*:/p' $(VERIFY_TMP)/vss-meta-capz-substrate.out | grep -q 'value: http://substrate-s3proxy.default.svc:80' || { echo "FAIL: AWS_ENDPOINT_URL is not in substrate.objectStorePlugin.extraEnv"; exit 1; }
	@[ "$$(grep -c 'name: substrate-s3proxy' $(VERIFY_TMP)/vss-meta-capz-substrate.out)" = "2" ] || { echo "FAIL: the key pair Secret is not read by the object store plugin"; exit 1; }
	@if grep -q 'eks.amazonaws.com/role-arn' $(VERIFY_TMP)/vss-meta-capz-substrate.out; then echo "FAIL: capz derives an IRSA annotation"; exit 1; fi
	@awk '/^  name: agent-platform-connectivity$$/,/^---/' $(VERIFY_TMP)/vss-meta-capz.out | grep -q 'ephemeral-storage: 1Gi' || { echo "FAIL: the meta chart's default s3proxy.resources (ephemeral-storage) does not reach the connectivity release"; exit 1; }
	@$(SUBSTRATE_STORE_META_CAPZ) --set 'substrate.objectStorePlugin.extraEnv[0].name=FOO' --set 'substrate.objectStorePlugin.extraEnv[0].value=bar' 2>&1 | awk '/^  name: substrate$$/,/^---/' | grep -q 'name: FOO' || { echo "FAIL: an installation's own objectStorePlugin extraEnv entry is dropped by the derivation"; exit 1; }
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml $(ENGINE_OFF) $(SUBSTRATE_STORE_S3PROXY) 2>&1 | awk '/^  name: kagent$$/,/^---/' | grep -q 'snapshotLocation: s3://ate-snapshots/kagent' || { echo "FAIL: the façade alone does not derive the location at the meta chart"; exit 1; }
	@echo "ok: the meta chart wires the façade"
	@echo "--> guards"
	@if $(SUBSTRATE_STORE_META) --set kagent.harness.snapshotLocation=s3://other/agents >$(VERIFY_TMP)/vss-g1.out 2>&1; then echo "FAIL: a disagreeing explicit snapshotLocation rendered"; exit 1; fi
	@grep -q 'kagent.harness.snapshotLocation (s3://other/agents) differs from the location kagent.harness.snapshotStore renders (s3://giantswarm-ci-substrate/kagent)' $(VERIFY_TMP)/vss-g1.out || { echo "FAIL: the location guard does not name both"; cat $(VERIFY_TMP)/vss-g1.out; exit 1; }
	@if $(HELM) template t $(CONNECTIVITY_DIR) -f $(SUBSTRATE_STORE_CI) --set kagent.harness.snapshotLocation=s3://other/agents >$(VERIFY_TMP)/vss-g1c.out 2>&1; then echo "FAIL: connectivity rendered a disagreeing explicit snapshotLocation"; exit 1; fi
	@grep -q 'differs from the location kagent.harness.snapshotStore renders' $(VERIFY_TMP)/vss-g1c.out || { echo "FAIL: the connectivity location guard is silent"; exit 1; }
	@if $(SUBSTRATE_STORE_META) --set 'substrate.ateApi.serviceAccount.annotations.eks\.amazonaws\.com/role-arn=arn:aws:iam::123456789012:role/other' >$(VERIFY_TMP)/vss-g2.out 2>&1; then echo "FAIL: a disagreeing explicit role annotation rendered"; exit 1; fi
	@grep -q 'substrate.ateApi.serviceAccount.annotations\[eks.amazonaws.com/role-arn\] (arn:aws:iam::123456789012:role/other) differs from the IRSA role' $(VERIFY_TMP)/vss-g2.out || { echo "FAIL: the role guard does not name the key"; cat $(VERIFY_TMP)/vss-g2.out; exit 1; }
	@if $(HELM) template t $(CONNECTIVITY_DIR) -f $(SUBSTRATE_STORE_CI) --set kagent.harness.snapshotStore.crossplane.provider=azure >$(VERIFY_TMP)/vss-g3.out 2>&1; then echo "FAIL: provider azure rendered"; exit 1; fi
	@grep -q 'provider=azure is not supported' $(VERIFY_TMP)/vss-g3.out || { echo "FAIL: the provider guard is silent"; exit 1; }
	@for p in aws capz; do \
		if $(HELM) template t $(CONNECTIVITY_DIR) -f $(SUBSTRATE_STORE_CI) --set kagent.harness.snapshotStore.crossplane.$$p.lifecycleDays=30 >$(VERIFY_TMP)/vss-g-lc.out 2>&1; then echo "FAIL: a left-over crossplane.$$p.lifecycleDays rendered"; exit 1; fi; \
		grep -q "kagent.harness.snapshotStore.crossplane.$$p.lifecycleDays is gone" $(VERIFY_TMP)/vss-g-lc.out || { echo "FAIL: the guard for crossplane.$$p.lifecycleDays is silent"; cat $(VERIFY_TMP)/vss-g-lc.out; exit 1; }; \
	done
	@for k in providerConfigRef region; do \
		if $(HELM) template t $(CONNECTIVITY_DIR) -f $(SUBSTRATE_STORE_CI) --set kagent.harness.snapshotStore.crossplane.$$k= >$(VERIFY_TMP)/vss-g4.out 2>&1; then echo "FAIL: crossplane.$$k empty rendered"; exit 1; fi; \
		grep -q "kagent.harness.snapshotStore.crossplane.$$k is required" $(VERIFY_TMP)/vss-g4.out || { echo "FAIL: the guard for crossplane.$$k is silent"; exit 1; }; \
	done
	@for k in bucketName accountId oidcProvider; do \
		if $(HELM) template t $(CONNECTIVITY_DIR) -f $(SUBSTRATE_STORE_CI) --set kagent.harness.snapshotStore.crossplane.aws.$$k= >$(VERIFY_TMP)/vss-g5.out 2>&1; then echo "FAIL: crossplane.aws.$$k empty rendered"; exit 1; fi; \
		grep -q "kagent.harness.snapshotStore.crossplane.aws.$$k is required" $(VERIFY_TMP)/vss-g5.out || { echo "FAIL: the guard for crossplane.aws.$$k is silent"; exit 1; }; \
	done
	@if $(HELM) template t $(CONNECTIVITY_DIR) -f $(SUBSTRATE_STORE_CI) --set kagent.harness.snapshotStore.crossplane.aws.accountId=123456789012 >$(VERIFY_TMP)/vss-g6.out 2>&1; then echo "FAIL: a numeric accountId rendered (it would print as a float in the ARN)"; exit 1; fi
	@grep -q 'must be the 12-digit AWS account id, quoted as a string' $(VERIFY_TMP)/vss-g6.out || { echo "FAIL: the accountId guard is silent"; cat $(VERIFY_TMP)/vss-g6.out; exit 1; }
	@if $(SUBSTRATE_STORE_META_BASE) --set kagent.harness.snapshotStore.crossplane.aws.accountId=123456789012 >$(VERIFY_TMP)/vss-g7.out 2>&1; then echo "FAIL: the meta chart rendered a numeric accountId"; exit 1; fi
	@grep -q 'must be the 12-digit AWS account id, quoted as a string' $(VERIFY_TMP)/vss-g7.out || { echo "FAIL: the meta accountId guard is silent"; cat $(VERIFY_TMP)/vss-g7.out; exit 1; }
	@if $(HELM) template t $(CONNECTIVITY_DIR) -f $(SUBSTRATE_STORE_CAPZ_CI) --set kagent.harness.snapshotStore.crossplane.capz.storageAccountName=Bad-Name >$(VERIFY_TMP)/vss-g8.out 2>&1; then echo "FAIL: a bad storage account name rendered"; exit 1; fi
	@grep -q 'must be 3 to 24 lowercase letters and digits' $(VERIFY_TMP)/vss-g8.out || { echo "FAIL: the account-name guard is silent"; cat $(VERIFY_TMP)/vss-g8.out; exit 1; }
	@for k in storageAccountName containerName resourceGroup subscriptionId; do \
		if $(HELM) template t $(CONNECTIVITY_DIR) -f $(SUBSTRATE_STORE_CAPZ_CI) --set kagent.harness.snapshotStore.crossplane.capz.$$k= >$(VERIFY_TMP)/vss-g9.out 2>&1; then echo "FAIL: crossplane.capz.$$k empty rendered"; exit 1; fi; \
		grep -q "kagent.harness.snapshotStore.crossplane.capz.$$k is required" $(VERIFY_TMP)/vss-g9.out || { echo "FAIL: the guard for crossplane.capz.$$k is silent"; exit 1; }; \
	done
	@for k in oidcIssuerUrl providerKubernetes.providerConfigRef; do \
		if $(HELM) template t $(CONNECTIVITY_DIR) -f $(SUBSTRATE_STORE_CAPZ_CI) --set kagent.harness.snapshotStore.crossplane.capz.workloadIdentity.$$k= >$(VERIFY_TMP)/vss-g10.out 2>&1; then echo "FAIL: capz.workloadIdentity.$$k empty rendered"; exit 1; fi; \
		grep -q "workloadIdentity.$$k is required" $(VERIFY_TMP)/vss-g10.out || { echo "FAIL: the guard for capz.workloadIdentity.$$k is silent"; exit 1; }; \
	done
	@if $(HELM) template t $(CONNECTIVITY_DIR) -f $(SUBSTRATE_STORE_CAPZ_CI) --set kagent.harness.snapshotStore.s3proxy.azure.account=other >$(VERIFY_TMP)/vss-g11.out 2>&1; then echo "FAIL: a disagreeing s3proxy.azure.account rendered"; exit 1; fi
	@grep -q 'differs from what kagent.harness.snapshotStore.crossplane.capz renders' $(VERIFY_TMP)/vss-g11.out || { echo "FAIL: the s3proxy.azure guard is silent"; exit 1; }
	@if $(SUBSTRATE_STORE_META_CAPZ) --set substrate.rustfs.enabled=true >$(VERIFY_TMP)/vss-g12.out 2>&1; then echo "FAIL: the bundled store rendered next to the façade"; exit 1; fi
	@grep -q 'substrate.rustfs.enabled is on while' $(VERIFY_TMP)/vss-g12.out || { echo "FAIL: the rustfs guard is silent"; exit 1; }
	@if $(SUBSTRATE_STORE_META_CAPZ) --set 'substrate.objectStorePlugin.extraEnv[0].name=AWS_ENDPOINT_URL' --set 'substrate.objectStorePlugin.extraEnv[0].value=http://other' >$(VERIFY_TMP)/vss-g13.out 2>&1; then echo "FAIL: an own AWS_ENDPOINT_URL rendered next to the derived one"; exit 1; fi
	@grep -q 'substrate.objectStorePlugin.extraEnv names AWS_ENDPOINT_URL' $(VERIFY_TMP)/vss-g13.out || { echo "FAIL: the extraEnv guard is silent"; exit 1; }
	@if $(HELM) template t $(CONNECTIVITY_DIR) -f $(CONNECTIVITY_DIR)/ci/test-substrate-values.yaml --set kagent.harness.snapshotLocation= --set kagent.harness.snapshotStore.s3proxy.enabled=true >$(VERIFY_TMP)/vss-g14.out 2>&1; then echo "FAIL: the façade alone rendered without an account"; exit 1; fi
	@grep -q 's3proxy.azure.endpoint is required' $(VERIFY_TMP)/vss-g14.out || { echo "FAIL: the façade's account guard is silent"; exit 1; }
	@if $(HELM) template t $(CONNECTIVITY_DIR) -f $(CONNECTIVITY_DIR)/ci/test-substrate-values.yaml $(SUBSTRATE_STORE_S3PROXY) --set kagent.harness.snapshotStore.s3proxy.azure.endpoint=azurite:10000 >$(VERIFY_TMP)/vss-g15.out 2>&1; then echo "FAIL: an endpoint without a scheme rendered"; exit 1; fi
	@grep -q 'must be an http(s) URL' $(VERIFY_TMP)/vss-g15.out || { echo "FAIL: the endpoint guard is silent"; exit 1; }
	@if $(HELM) template t $(CONNECTIVITY_DIR) -f $(CONNECTIVITY_DIR)/ci/test-substrate-values.yaml $(SUBSTRATE_STORE_S3PROXY) --set kagent.harness.snapshotStore.s3proxy.azure.accountKeySecretRef.name= >$(VERIFY_TMP)/vss-g16.out 2>&1; then echo "FAIL: the façade alone rendered without an account key"; exit 1; fi
	@grep -q 'accountKeySecretRef.name and .key are required' $(VERIFY_TMP)/vss-g16.out || { echo "FAIL: the account-key guard is silent"; exit 1; }
	@for k in requests limits; do \
		if $(HELM) template t $(CONNECTIVITY_DIR) -f $(SUBSTRATE_STORE_CAPZ_CI) --set kagent.harness.snapshotStore.s3proxy.resources.$$k.ephemeral-storage=null >$(VERIFY_TMP)/vss-g17.out 2>&1; then echo "FAIL: the façade rendered without resources.$$k.ephemeral-storage (Kyverno require-emptydir-requests-and-limits, #438)"; exit 1; fi; \
		grep -q "s3proxy.resources.$$k.ephemeral-storage is required" $(VERIFY_TMP)/vss-g17.out || { echo "FAIL: the ephemeral-storage guard for $$k is silent"; cat $(VERIFY_TMP)/vss-g17.out; exit 1; }; \
	done
	@if $(HELM) template t $(CONNECTIVITY_DIR) -f $(SUBSTRATE_STORE_CAPZ_CI) --set kagent.harness.snapshotStore.s3proxy.azure.accountKeySecretRef.name=x --set kagent.harness.snapshotStore.s3proxy.azure.accountKeySecretRef.key=k >$(VERIFY_TMP)/vss-g17.out 2>&1; then echo "FAIL: capz rendered with an account key"; exit 1; fi
	@grep -q 'accountKeySecretRef is set next to crossplane.provider capz' $(VERIFY_TMP)/vss-g17.out || { echo "FAIL: the capz account-key guard is silent"; exit 1; }
	@if $(HELM) template t $(CONNECTIVITY_DIR) -f $(SUBSTRATE_STORE_CI) --set kagent.harness.snapshotStore.s3proxy.enabled=true >$(VERIFY_TMP)/vss-g18.out 2>&1; then echo "FAIL: the façade rendered next to an aws bucket"; exit 1; fi
	@grep -q 's3proxy.enabled is on next to crossplane.provider aws' $(VERIFY_TMP)/vss-g18.out || { echo "FAIL: the aws+façade guard is silent"; exit 1; }
	@echo "ok: guards"
	@echo "====> $@ passed"

.PHONY: verify-kagent-upgrade-backup
verify-postgres: verify-kagent-upgrade-backup
verify-kagent-upgrade-backup: ## Assert the backup before kagent 2.0 migrates its database: with postgres.backup on, the connectivity chart renders the pre-upgrade hook Job <release>-kagent-upgrade-backup (activeDeadlineSeconds timeoutSeconds + 120) and a Role in the kagent namespace with create and get on CNPG Backups and get on the kagent-controller Deployment; run against a stub kubectl, its script does nothing without the Deployment or on a 2.x helm.sh/chart label, creates a plugin Backup of the Cluster and waits for completed on a 1.x or unlabelled one, and fails with a failed Backup; method volumeSnapshot creates a volumeSnapshot Backup; nothing renders with postgres.backup, kagentUpgradeGate, the kagent-v2 database or kagent off; the meta chart sets the connectivity release's timeout to timeoutSeconds + 300s unless an own timeout is set. Needs PyYAML.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@python3 tests/verify-kagent-upgrade-backup.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "====> $@ passed"

.PHONY: verify-postgres-kagent-v2
verify-postgres: verify-postgres-kagent-v2
verify-postgres-kagent-v2: ## Assert the kagent_v2 database entry (#346): the CNPG Database (name, owner, vector, retain) on the platform Cluster, the 30-day drop of the 0.10 database (applicationDatabase.ensure), the entry reaching the connectivity databases hook (its mechanism is verify-postgres' own, #342) to feed the derived Secret kagent-pg-kagent-v2-app, the controller's connection Secret references in the chart's examples, the meta chart's forwarding, and the entry's component/postgres gating.
	@echo "====> $@ ($(CONNECTIVITY_DIR), $(CHART_DIR))"
	@echo "--> postgres on: ONE Database, kagent-pg-kagent-v2 (kagent_v2, owner kagent, vector, retain) on the existing Cluster; the 0.10 database is no Database of the chart by default"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(PG_ON) >$(VERIFY_TMP)/vpv2.out 2>&1 || { cat $(VERIFY_TMP)/vpv2.out; exit 1; }
	@[ "$$(grep -c '^kind: Database$$' $(VERIFY_TMP)/vpv2.out)" = "1" ] || { echo "FAIL: expected exactly one Database in the default postgres shape"; grep -n -A3 '^kind: Database$$' $(VERIFY_TMP)/vpv2.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vpv2.out Database kagent-pg-kagent-v2 kagent >$(VERIFY_TMP)/vpv2-db.out || { echo "FAIL: no Database kagent-pg-kagent-v2 in the kagent namespace"; exit 1; }
	@grep -q '^  name: kagent_v2$$' $(VERIFY_TMP)/vpv2-db.out || { echo "FAIL: spec.name is not kagent_v2"; exit 1; }
	@grep -q '^  owner: kagent$$' $(VERIFY_TMP)/vpv2-db.out || { echo "FAIL: the owner is not kagent (the bootstrap owner, whose Secret is derived)"; exit 1; }
	@grep -A1 '^  cluster:$$' $(VERIFY_TMP)/vpv2-db.out | grep -q 'name: kagent-pg' || { echo "FAIL: the Database does not name the existing Cluster kagent-pg"; exit 1; }
	@grep -q '^  databaseReclaimPolicy: retain$$' $(VERIFY_TMP)/vpv2-db.out || { echo "FAIL: databaseReclaimPolicy is not retain"; exit 1; }
	@grep -A1 '^  extensions:$$' $(VERIFY_TMP)/vpv2-db.out | grep -q 'name: vector' || { echo "FAIL: the vector extension is missing"; exit 1; }
	@if $(PICK) $(VERIFY_TMP)/vpv2.out Database kagent-pg-kagent kagent >/dev/null 2>&1; then echo "FAIL: the 0.10 database (kagent-pg-kagent) rendered as a Database by default (ImageVolume off)"; exit 1; fi
	@if ! grep -q '^kind: Cluster$$' $(VERIFY_TMP)/vpv2.out; then echo "FAIL: the Cluster is gone"; exit 1; fi
	@echo "ok: Database"
	@echo "--> ImageVolume mode: the existing kagent-pg-kagent Database (the bootstrap database's extension) renders untouched next to kagent-v2"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(PG_ON) --set postgres.vector.enabled=true --set postgres.vector.extensionImage.reference=$(PGVECTOR_IMG) >$(VERIFY_TMP)/vpv2-iv.out 2>&1 || { cat $(VERIFY_TMP)/vpv2-iv.out; exit 1; }
	@[ "$$(grep -c '^kind: Database$$' $(VERIFY_TMP)/vpv2-iv.out)" = "2" ] || { echo "FAIL: expected the bootstrap database's Database and kagent-v2"; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vpv2-iv.out Database kagent-pg-kagent kagent >$(VERIFY_TMP)/vpv2-iv-db.out || { echo "FAIL: the bootstrap database's Database kagent-pg-kagent is gone"; exit 1; }
	@grep -q '^  name: kagent$$' $(VERIFY_TMP)/vpv2-iv-db.out || { echo "FAIL: the bootstrap database's Database kagent-pg-kagent changed"; exit 1; }
	@if grep -q 'ensure:' $(VERIFY_TMP)/vpv2-iv-db.out; then echo "FAIL: ensure renders by default (the object must stay byte-identical)"; exit 1; fi
	@echo "--> the 30-day drop in that mode: postgres.applicationDatabase.ensure=absent renders ensure: absent on that object only"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(PG_ON) --set postgres.vector.enabled=true --set postgres.vector.extensionImage.reference=$(PGVECTOR_IMG) --set postgres.applicationDatabase.ensure=absent >$(VERIFY_TMP)/vpv2-drop.out 2>&1 || { cat $(VERIFY_TMP)/vpv2-drop.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vpv2-drop.out Database kagent-pg-kagent kagent | grep -q '^  ensure: absent$$' || { echo "FAIL: ensure=absent did not reach the 0.10 database's object"; exit 1; }
	@if $(PICK) $(VERIFY_TMP)/vpv2-drop.out Database kagent-pg-kagent-v2 kagent | grep -q 'ensure:'; then echo "FAIL: ensure=absent leaked onto kagent-v2"; exit 1; fi
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(PG_ON) --set postgres.applicationDatabase.ensure=gone >$(VERIFY_TMP)/vpv2-g0.out 2>&1; then echo "FAIL: a bogus ensure rendered"; exit 1; \
	elif ! grep -q 'ensure' $(VERIFY_TMP)/vpv2-g0.out; then echo "FAIL: the ensure schema check failed for the wrong reason"; cat $(VERIFY_TMP)/vpv2-g0.out; exit 1; else echo "ok: ensure enum"; fi
	@echo "ok: ImageVolume mode"
	@echo "--> the entry reaches the connectivity databases hook (#342's mechanism, tested by verify-postgres): its derive line feeds the derived Secret kagent-pg-kagent-v2-app in the kagent namespace"
	@$(PICK) $(VERIFY_TMP)/vpv2.out Job t-postgres-databases >$(VERIFY_TMP)/vpv2-job.out || { echo "FAIL: no databases derive hook Job for the kagent-v2 entry"; exit 1; }
	@grep -q 'derive "kagent-v2" "kagent_v2" "kagent"' $(VERIFY_TMP)/vpv2-job.out || { echo "FAIL: the databases hook does not derive kagent-v2 (kagent_v2) in the kagent namespace"; grep derive $(VERIFY_TMP)/vpv2-job.out; exit 1; }
	@grep -q 'cluster="kagent-pg"' $(VERIFY_TMP)/vpv2-job.out || { echo "FAIL: the derive hook does not source the bootstrap Secret of the kagent-pg Cluster"; exit 1; }
	@echo "ok: derive hook carries kagent-v2"
	@echo "--> the controller's connection Secret references follow the derived Secret kagent-pg-kagent-v2-app where the chart documents it"
	@python3 -c 'import sys,yaml; pg=yaml.safe_load(open(sys.argv[1]))["kagent"]["database"]["postgres"]; want={"name": "kagent-pg-kagent-v2-app", "key": "uri"}; sys.exit(0 if pg.get("readWriteConnectionStringSecretRef")==want and pg.get("ownerConnectionStringSecretRef")==want else "FAIL: ci/test-postgres-values.yaml does not reference kagent-pg-kagent-v2-app/uri in both connection Secret references: %s" % pg)' $(CONNECTIVITY_DIR)/ci/test-postgres-values.yaml
	@grep -q '`kagent-pg-kagent-v2-app` in the kagent namespace' $(CONNECTIVITY_DIR)/values.yaml || { echo "FAIL: the connectivity values.yaml kagent note does not name the derived Secret kagent-pg-kagent-v2-app"; exit 1; }
	@grep -q 'connection Secret `kagent-pg-kagent-v2-app`' $(CHART_DIR)/values.yaml || { echo "FAIL: the meta values.yaml database note does not name the derived Secret kagent-pg-kagent-v2-app"; exit 1; }
	@if grep -q 'secretName: kagent-pg-app' $(CONNECTIVITY_DIR)/values.yaml $(CHART_DIR)/values.yaml $(CONNECTIVITY_DIR)/ci/test-postgres-values.yaml; then echo "FAIL: a mount example still names the bootstrap Secret kagent-pg-app"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) -f $(CONNECTIVITY_DIR)/ci/test-postgres-values.yaml >/dev/null 2>&1 || { echo "FAIL: ci/test-postgres-values.yaml does not render"; exit 1; }
	@echo "ok: mount example"
	@echo "--> the meta chart declares and forwards the entry: the connectivity release's values carry postgres.databases.kagent-v2 and hooks.kubectlImage"
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set postgres.enabled=true >$(VERIFY_TMP)/vpv2-meta.out 2>&1 || { cat $(VERIFY_TMP)/vpv2-meta.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vpv2-meta.out HelmRelease agent-platform-connectivity >$(VERIFY_TMP)/vpv2-meta-conn.out || { echo "FAIL: no connectivity HelmRelease"; exit 1; }
	@grep -A8 '^        kagent-v2:$$' $(VERIFY_TMP)/vpv2-meta-conn.out | grep -q 'name: kagent_v2' || { echo "FAIL: postgres.databases.kagent-v2 is not forwarded to the connectivity release"; grep -n -A8 'kagent-v2:' $(VERIFY_TMP)/vpv2-meta-conn.out | head -12; exit 1; }
	@grep -q 'repository: giantswarm/alpine-k8s' $(VERIFY_TMP)/vpv2-meta-conn.out || { echo "FAIL: hooks.kubectlImage is not forwarded to the connectivity release"; exit 1; }
	@echo "ok: forwarded"
	@echo "--> the kagent-v2 entry drops with a disabled entry, its component off, or postgres off (the map mechanism itself is verify-postgres' own)"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(PG_ON) --set 'postgres.databases.kagent-v2.enabled=false' >$(VERIFY_TMP)/vpv2-disabled.out 2>&1 || { cat $(VERIFY_TMP)/vpv2-disabled.out; exit 1; }
	@if grep -q 'kagent-pg-kagent-v2' $(VERIFY_TMP)/vpv2-disabled.out; then echo "FAIL: a disabled kagent-v2 entry still renders its Database"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set postgres.enabled=true >$(VERIFY_TMP)/vpv2-comp.out 2>&1 || { cat $(VERIFY_TMP)/vpv2-comp.out; exit 1; }
	@if grep -q 'kagent-pg-kagent-v2' $(VERIFY_TMP)/vpv2-comp.out; then echo "FAIL: the kagent-v2 entry renders while its component (kagent) is off"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.kagent.enabled=true >$(VERIFY_TMP)/vpv2-off.out 2>&1 || { cat $(VERIFY_TMP)/vpv2-off.out; exit 1; }
	@if grep -q 'kagent-pg-kagent-v2' $(VERIFY_TMP)/vpv2-off.out; then echo "FAIL: the kagent-v2 Database renders with postgres off"; exit 1; fi
	@echo "ok: enabled, component, postgres off"
	@echo "ok: $@"

.PHONY: verify-postgres-ephemeral-storage
verify-postgres: verify-postgres-ephemeral-storage
verify-postgres-ephemeral-storage: ## Assert the CNPG instance pods bound their emptyDirs (#875, Kyverno's require-emptydir-requests-and-limits): the Cluster carries resources with ephemeral-storage requests and limits and ephemeralVolumesSizeLimit (shm, temporaryData), the plugin backup's ObjectStore gives its sidecar ephemeral-storage requests and limits for the operator's plugins emptyDir, the pod the operator builds from them passes the rule without and with the plugin backup and fails it with both knobs null; the meta chart forwards the same defaults. Needs PyYAML.
	@echo "====> $@ ($(CONNECTIVITY_DIR), $(CHART_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(PG_ON) >$(VERIFY_TMP)/vpes-off.out 2>&1 || { cat $(VERIFY_TMP)/vpes-off.out; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(PG_MINIO) >$(VERIFY_TMP)/vpes-plugin.out 2>&1 || { cat $(VERIFY_TMP)/vpes-plugin.out; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(PG_MINIO) --set postgres.resources=null --set postgres.ephemeralVolumesSizeLimit=null --set postgres.backup.objectStore.sidecar.resources=null >$(VERIFY_TMP)/vpes-null.out 2>&1 || { cat $(VERIFY_TMP)/vpes-null.out; exit 1; }
	@python3 tests/verify-postgres-ephemeral-storage.py $(VERIFY_TMP)/vpes-off.out $(VERIFY_TMP)/vpes-plugin.out $(VERIFY_TMP)/vpes-null.out $(CONNECTIVITY_DIR)/values.yaml $(CHART_DIR)/values.yaml
	@echo "ok: $@"

.PHONY: verify-postgres-primary-update
verify-postgres: verify-postgres-primary-update
verify-postgres-primary-update: ## Assert the CNPG Cluster updates its primary by switchover (giantswarm/agent-platform#904): by default the Cluster carries primaryUpdateStrategy unsupervised and primaryUpdateMethod switchover, postgres.primaryUpdateMethod=restart renders restart, null renders neither field, a single-instance Cluster carries the same fields, both charts refuse any other method, and the meta chart forwards the same default. Needs PyYAML.
	@echo "====> $@ ($(CONNECTIVITY_DIR), $(CHART_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@for c in "switchover:" "switchover:--set postgres.instances=1" "restart:--set postgres.primaryUpdateMethod=restart" "None:--set postgres.primaryUpdateMethod=null"; do \
	  want=$${c%%:*}; args=$${c#*:}; \
	  $(HELM) template t $(CONNECTIVITY_DIR) $(PG_ON) $$args >$(VERIFY_TMP)/vppu.out 2>&1 || { cat $(VERIFY_TMP)/vppu.out; exit 1; }; \
	  got=$$(python3 -c 'import sys,yaml; c=[d for d in yaml.safe_load_all(open(sys.argv[1])) if d and d.get("kind")=="Cluster"]; s=c[0]["spec"]; print(s.get("primaryUpdateStrategy"), s.get("primaryUpdateMethod"))' $(VERIFY_TMP)/vppu.out); \
	  exp="unsupervised $$want"; [ "$$want" = None ] && exp="None None"; \
	  [ "$$got" = "$$exp" ] || { echo "FAIL: $$args: Cluster renders '$$got', want '$$exp'"; exit 1; }; \
	  echo "ok: $${args:-default}: $$exp"; \
	done
	@for d in $(CONNECTIVITY_DIR) $(CHART_DIR); do \
	  if $(HELM) template t $$d $(PG_ON) --set postgres.primaryUpdateMethod=rolling >$(VERIFY_TMP)/vppu-bad.out 2>&1; then echo "FAIL: $$d accepts postgres.primaryUpdateMethod=rolling"; exit 1; fi; \
	  grep -q 'primaryUpdateMethod' $(VERIFY_TMP)/vppu-bad.out || { echo "FAIL: $$d refuses rolling without naming the key"; cat $(VERIFY_TMP)/vppu-bad.out; exit 1; }; \
	done
	@echo "ok: both charts refuse another method"
	@python3 -c 'import sys,yaml; v=[yaml.safe_load(open(p))["postgres"]["primaryUpdateMethod"] for p in sys.argv[1:]]; sys.exit(0 if v==["switchover"]*2 else "FAIL: postgres.primaryUpdateMethod defaults differ: %s" % v)' $(CONNECTIVITY_DIR)/values.yaml $(CHART_DIR)/values.yaml
	@echo "ok: $@"

.PHONY: verify-identity-migration
verify-identity: verify-identity-migration
verify-identity-migration: ## Assert the migration's one cluster-scoped right: with the migration on exactly the ClusterRole and ClusterRoleBinding $(MIGRATION_JOB)-crds render (get/delete on the nine 0.x kagent.dev CRDs, list on their objects, verify-flux-identity checks the rules), nothing else cluster-scoped, and none with the migration off or with agent-manager off; with agentPlatformOrganizations on (#1268) the run covers no organization namespace and holds no right there, and the credential-refs refusal names the fix; the per-GitOps-namespace Roles follow a renamed identity.
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@echo "--> migration on: the -crds ClusterRole and ClusterRoleBinding (the 0.x CRD contract), nothing else cluster-scoped"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MIGRATION_ON) >$(VERIFY_TMP)/vim-on.out 2>&1 || { cat $(VERIFY_TMP)/vim-on.out; exit 1; }
	@python3 tests/verify-flux-identity.py $(VERIFY_TMP)/vim-on.out kagent-flux kagent --migration
	@$(PICK) $(VERIFY_TMP)/vim-on.out ClusterRole $(MIGRATION_JOB)-crds >/dev/null || { echo "FAIL: no ClusterRole $(MIGRATION_JOB)-crds with the migration on"; exit 1; }
	@$(GOLDEN_DROP) $(VERIFY_TMP)/vim-on.out "$(TENANT_RBAC) $(DATAPLANE_RBAC) $(TENANT_FLUX_RBAC) $(KAGENT_REVIEWS_RBAC) $(MIGRATION_JOB)-crds"
	@if grep -qE '^kind: ClusterRole(Binding)?$$' $(VERIFY_TMP)/vim-on.out; then echo "FAIL: a cluster-scoped RBAC object other than $(MIGRATION_JOB)-crds renders with the migration on"; grep -n -A3 -E '^kind: ClusterRole(Binding)?$$' $(VERIFY_TMP)/vim-on.out; exit 1; fi
	@echo "ok: only the 0.x CRD contract is cluster-scoped"
	@echo "--> agentPlatformOrganizations on (#1268): the run covers no organization namespace (no AGENT_MANAGER_MULTI_TENANT, no ClusterRole $(MIGRATION_JOB)-tenants); the organizations' credential-refs refusal names the fix"
	@if $(PICK) $(VERIFY_TMP)/vim-on.out CronJob $(MIGRATION_JOB) kagent | grep -q 'AGENT_MANAGER_MULTI_TENANT'; then echo "FAIL: the run covers other namespaces than the kagent namespace"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MIGRATION_ON) $(MIGRATION_TENANTS) >$(VERIFY_TMP)/vim-ten.out 2>&1 || { cat $(VERIFY_TMP)/vim-ten.out; exit 1; }
	@if grep -q '$(MIGRATION_JOB)-tenants' $(VERIFY_TMP)/vim-ten.out || $(PICK) $(VERIFY_TMP)/vim-ten.out CronJob $(MIGRATION_JOB) kagent | grep -q 'AGENT_MANAGER_MULTI_TENANT'; then echo "FAIL: the run gets rights in the organization namespaces"; exit 1; fi
	@$(PICK) $(VERIFY_TMP)/vim-ten.out ValidatingAdmissionPolicy agent-platform-tenant-credential-refs | grep -q "Fix: rename each to a tenant-credential-\* Secret of this namespace or remove it" || { echo "FAIL: the credential-refs refusal does not name the fix"; exit 1; }
	@echo "ok: organization namespaces"
	@echo "--> a renamed Flux identity: the GitOps-namespace RoleBinding keeps the migration's identity"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MIGRATION_ON) --set kagent.fluxServiceAccountName=tenant-x --set 'agentManager.migration.gitopsNamespaces[0]=flux-giantswarm' >$(VERIFY_TMP)/vim-x.out 2>&1 || { cat $(VERIFY_TMP)/vim-x.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vim-x.out RoleBinding $(MIGRATION_JOB) flux-giantswarm | grep -A3 '^subjects:' | grep -q 'name: $(MIGRATION_JOB)$$' || { echo "FAIL: the GitOps-namespace subject is not the migration's identity"; exit 1; }
	@if $(PICK) $(VERIFY_TMP)/vim-x.out RoleBinding $(MIGRATION_JOB) flux-giantswarm | grep -q 'tenant-x'; then echo "FAIL: the GitOps-namespace RoleBinding binds the agents' Flux identity"; exit 1; fi
	@echo "ok: renamed identity"
	@echo "--> off: no ClusterRoleBinding with the migration off, with agent-manager off (verify-identity's own kagent-only case), with kagent off"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MIGRATION_ON) --set agentManager.migration.enabled=false >$(VERIFY_TMP)/vim-off.out 2>&1 || { cat $(VERIFY_TMP)/vim-off.out; exit 1; }
	@$(GOLDEN_DROP) $(VERIFY_TMP)/vim-off.out "$(TENANT_RBAC) $(DATAPLANE_RBAC) $(TENANT_FLUX_RBAC) $(KAGENT_REVIEWS_RBAC)"
	@if grep -qE '^kind: ClusterRole(Binding)?$$' $(VERIFY_TMP)/vim-off.out; then echo "FAIL: a cluster-scoped object renders with the migration off"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MANAGERS_MIN) >$(VERIFY_TMP)/vim-noam.out 2>&1 || { cat $(VERIFY_TMP)/vim-noam.out; exit 1; }
	@$(GOLDEN_DROP) $(VERIFY_TMP)/vim-noam.out "$(TENANT_RBAC) $(DATAPLANE_RBAC) $(TENANT_FLUX_RBAC) $(KAGENT_REVIEWS_RBAC)"
	@if grep -qE '^kind: ClusterRole(Binding)?$$' $(VERIFY_TMP)/vim-noam.out; then echo "FAIL: a cluster-scoped object renders with agent-manager off"; exit 1; fi
	@echo "ok: none while off"
	@echo "ok: $@"

.PHONY: verify-workspace-substrate
verify-workspace-substrate: ## Assert Substrate's workspace driver registration (giantswarm/agent-platform#888): with workspaces on, workspaces.substrate.csiDriver.name set and Substrate's CRDs there (components.substrate, or a cluster serving ate.dev/v1 CSIDriverConfig) the connectivity release renders ONE cluster-scoped CSIDriverConfig named after the driver with its controller endpoint, node socket and mTLS through the pod identity (tests/fixtures/workspaces-substrate-values.yaml), tls off without usePodIdentity, empty keys left out; the meta chart forwards the block; nothing with the switch off, without a name or without the CRDs; in the Cilium flavour ate-api-server's egress admits the cluster on the endpoint's port exactly while the object renders; no --preview argument anywhere (the Substrate line has no preview gate); the guards in both charts (an endpoint missing or without a port — the schema's pattern, then the guard —, tls without the pod identity, driver keys without a name, a preset whose provisioner is not the driver). LIVE_CONTEXT=<kube context> adds the provided-class check — another provisioner is refused, the driver's passes — creating and deleting StorageClasses named ap-verify-workspace-substrate-* there (a lab cluster, never an installation); empty, it is skipped. HELM selects the binary.
	@echo "====> $@"
	@LIVE_CONTEXT=$(LIVE_CONTEXT) python3 tests/verify-workspace-substrate.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "workspace substrate driver verified."

.PHONY: verify-workspace-csi-companion
verify-workspace-csi-companion: ## Assert the workspaces' CSI companion (giantswarm/agent-platform#889): nothing named csi-companion without workspaces.substrate.csiCompanion, with the installation's own csiDriver (its CSIDriverConfig unchanged), with the switch off or with the companion off beside a storage preset (then no CSIDriverConfig either); per preset efs and azureFiles (tests/fixtures/workspaces-csi-companion-*-values.yaml) exactly the companion's objects — two ServiceAccounts, the proxy ConfigMap, ONE Service ahead of ONE controller Deployment and its PodDisruptionBudget, ONE node DaemonSet, the two Cilium policies, ONE CSIDriverConfig named after the preset's driver, for efs a ClusterRole and binding on nodes get — the CSIDriverConfig derived from the companion (the Service as the controller endpoint, the node socket under the kubelet's plugins directory, mTLS through the pod identity with the Service's name verified); the controller runs the preset's pinned driver image and arguments behind an Envoy sidecar as root on the proxy port, its serving certificate a projected PodCertificate of the service-DNS signer, its client trust the pod-identity CA's live ClusterTrustBundle, requiring a client certificate with exactly one SPIFFE URI SAN, ate-api-server's; the node plugin on the node's network, the driver privileged with /var/lib/ate mounted Bidirectional and its socket on a hostPath under the plugins directory, no node-driver-registrar, the preset's host paths (efs-utils' state and configuration; the node's cloud configuration read-only), the node selector the WorkerPool template's plus the os label; both pod templates without helm.sh/chart and app.kubernetes.io/version (on the workloads' own metadata), the selectors unchanged, identical at two chart versions (#974); the release namespace throughout and no PolicyException in the connectivity render; the meta chart's two PolicyExceptions in the policy namespace selecting the connectivity release's namespace, none with Kyverno or the companion off; the ingress policy admits ate-api-server from Substrate's namespace on the proxy port, the egress policy DNS, the API server, the cloud's APIs and (efs) the metadata service, ate-api-server's own egress the controller's pods on the proxy's port (Cilium judges egress after the Service's translation), an own driver's endpoint the cluster on its port, the kubernetes flavour the ingress policy; the meta chart forwards the block; the controller's disruption (two replicas rolled one at a time, Ready on the driver's CSI Probe, system-cluster-critical, spread over nodes and zones by its selector and revision, a budget of maxUnavailable 1 AlwaysAllow that minAvailable replaces through the meta chart too, each knob off, both bounds, a misspelt budget key and an unset replica count refused); the IRSA role and the workload-identity client id by values, nothing by default; the overrides (image, arguments, selector and tolerations, socket directory, ports, client identity); the installation's own csiDriver wins over the derived registration while the companion renders, another driver refused; the guards in both charts (no preset, an unknown one — the schema's enum, then the guard —, a storage preset of another driver, a non-SPIFFE client identity, a socket directory outside the plugins directory, an unknown key; the meta chart: a target beside Kyverno policies). The exceptions' rule lists: verify-kyverno. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 tests/verify-workspace-csi-companion.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "workspace CSI companion verified."

.PHONY: verify-workspace-manager-route
verify-workspace-manager-route: ## Assert the workspace-manager's public route (giantswarm/agent-platform#885): the connectivity chart routes exactly /.well-known/jwks.json (Exact), the grants' key set, on the host of workspace-manager.oauth.baseURL (derived https://workspace-manager.<global.domain>, a port dropped) straight to the manager's Service on muster's parents unless workspaceManager.route.parentRefs pins its own, none with the route off or without a host; a Gateway API match over every HTTPRoute of the render (front Gateway and chart-owned edge) routes the key set to the manager and not the retired sign-in, connect, callback and token paths, MCP, the manager's OAuth server and its metadata, the probes or look-alike paths; the ingress policies admit the route's Envoy edge or the data plane, both flavors, none with the route off; no sign-in keys Secret; the meta chart forwards the base URL (explicit or derived) and no signin block, NOTES prints the key set and muster's pin; the route off with an explicit base URL renders in both charts. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 tests/verify-workspace-manager-route.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "workspace-manager sign-in route verified."

.PHONY: verify-workspace-signin-keys-cleanup
verify-workspace-signin-keys-cleanup: ## Assert the cleanup of the workspace-manager sign-in keys Secret (giantswarm/agent-platform#1095): the connectivity chart renders no workspace-manager-signin-keys Secret with providers and oauth.enabled, and offline no cleanup Job and no delete rule. LIVE_CONTEXT=<kube context> adds the lookup cases — with the Secret there and this release's (meta.helm.sh/release-name and -namespace) ONE post-install,post-upgrade hook Job deletes exactly it as the hook identity, whose Role <release>-hooks-signin-keys-cleanup in the release namespace holds delete on exactly that Secret; one another release holds renders neither — creating and deleting the namespace ap-verify-signin-keys-cleanup there (a lab cluster, never an installation); empty, they are skipped. HELM selects the binary.
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@LIVE_CONTEXT=$(LIVE_CONTEXT) python3 tests/verify-workspace-signin-keys-cleanup.py $(CONNECTIVITY_DIR)
	@echo "workspace-manager sign-in keys cleanup verified."

.PHONY: verify-workspace-grant-key
verify-workspace-grant-key: ## Assert the workspace grant signing key (giantswarm/agent-platform#935): with providers and oauth.enabled the connectivity chart creates the Secret workspace-manager.grant.signingKey names — the installation's own reference, else workspaceManager.grantKey.secretName/.key — holding ONE entry, a generated EC P-256 private key (PEM, SEC1, prime256v1, a 32-byte scalar), kept on uninstall, generated anew per offline render (no constant), the entry following the key id and the name following secretName; none without providers, with oauth off, with grantKey.create false or with the component off; the meta chart forwards the installation's own reference unchanged and, with none, the created Secret's — nothing without providers, with oauth off or with create false — and the connectivity release gets the grantKey block it creates the Secret from; NOTES prints the key and the key set's URL; the guards in both charts (an own reference without providers or with oauth off — the manager refuses to start with it —, a half reference, a bad Secret name or data key, on the own and the derived reference). The keep across upgrades needs a cluster (lookup): README "Workspaces". HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 tests/verify-workspace-grant-key.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "workspace grant signing key verified."

.PHONY: verify-workspace-session-admission
verify-workspace-session-admission: ## Assert kagent's jwt Session admission follows the workspaces switch (giantswarm/agent-platform#890): nothing by default; with workspaces on and a grant signing key the kagent release carries config.sessions.admission.jwt (jwksUrl the manager's key set, issuer its base URL, audience its grant.audience, allowHttp true), an own key stands, an own block set in part fails; muster's credential provider and Substrate's route to it (atenetEgress.extraCredentialProviders); the guards (no issuer, a claim other than email). HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR))"
	@python3 tests/verify-workspace-session-admission.py $(CHART_DIR)
	@echo "kagent's Session admission verified."

.PHONY: verify-actor-bearer
verify-actor-bearer: ## Assert muster's actor bearer follows Substrate, not the workspaces switch (giantswarm/giantswarm#38993): with kagent on, muster's OAuth server on and workspaces off the muster release's credentialProvider is on with actorBearer and Substrate's issuer and releases nothing, the agent-manager release gets muster.actorBearer true and the kagent release lists the actor-JWT provider muster (muster's host and audience); an own actorBearer.enabled false, muster's OAuth server off and the default render (kagent off) derive none of the three. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR))"
	@CONNECTIVITY_DIR=$(CONNECTIVITY_DIR) MIGRATION_ON="$(MIGRATION_ON)" python3 tests/verify-actor-bearer.py $(CHART_DIR)
	@echo "muster's actor bearer verified."

.PHONY: verify-migration
verify-migration: ## Assert the agent-manager migrate Job of the kagent API v2 cut-over (#346): off by default and with agent-manager off, on with kagent + agent-manager; no Job of the release (#378: a Failed one stalls the upgrade) but a suspended CronJob, whose run a post-install/post-upgrade hook starts as the tenant identity once the run's network policy is applied — both flavors —, the run named with the hash of its pod template — image, args, environment, identity, labels; a changed template starts a new run, an unchanged one finds its run started, the template byte-identical across chart versions while the CronJob's own labels follow them (#399), as the helper's ServiceAccount, from agent-manager's image at the value's tag, `migrate` (+ --dry-run), its inputs as environment and no GitHub token; the RBAC set (the per-namespace reads, the kagent kinds and the GitOps namespaces' kinds held to the verbs agent-manager migrate calls, nothing cluster-scoped); the network policy in both flavors; the guards; the meta chart's forwarding. Needs PyYAML.
	@echo "====> $@ ($(CONNECTIVITY_DIR), $(CHART_DIR))"
	@echo "--> off by default: kagent alone renders nothing of the migration; the ATS smoke keeps it off — its kagent is fresh, there is no 0.10 agent to migrate (agentlab#143 rehearses the migration)"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.kagent.enabled=true >$(VERIFY_TMP)/vmig-off.out 2>&1 || { cat $(VERIFY_TMP)/vmig-off.out; exit 1; }
	@if grep -q 'agent-manager-migrate' $(VERIFY_TMP)/vmig-off.out; then echo "FAIL: the migration renders with agent-manager off"; exit 1; else echo "ok: inert without agent-manager"; fi
	@echo "--> on: a suspended CronJob (no hook) in the kagent namespace, its run named with an 8-hex hash of its pod template (a changed image or identity renders a new name; identical renders the same), as the tenant identity, agent-manager's image, migrate, its inputs as environment, the optional token"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MIGRATION_ON) >$(VERIFY_TMP)/vmig-on.out 2>&1 || { cat $(VERIFY_TMP)/vmig-on.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vmig-on.out CronJob $(MIGRATION_JOB) kagent >$(VERIFY_TMP)/vmig-job.out || { echo "FAIL: no CronJob $(MIGRATION_JOB) in the kagent namespace"; exit 1; }
	@grep -qE '$(MIGRATION_RUN)' $(VERIFY_TMP)/vmig-on.out || { echo "FAIL: the start hook does not create the run $(MIGRATION_JOB)-<8-hex spec hash> from the CronJob"; exit 1; }
	@if grep -q 'helm.sh/hook' $(VERIFY_TMP)/vmig-job.out; then echo "FAIL: the CronJob is a Helm hook; a migrate failure would fail the connectivity upgrade that renders the Harness"; exit 1; fi
	@grep -q 'ttlSecondsAfterFinished: 86400' $(VERIFY_TMP)/vmig-job.out || { echo "FAIL: the finished Job is not kept a day"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MIGRATION_ON) --set agentManager.migration.image.tag=9.9.9 >$(VERIFY_TMP)/vmig-hash.out 2>&1 || { cat $(VERIFY_TMP)/vmig-hash.out; exit 1; }
	@[ "$$(grep -oE '$(MIGRATION_RUN)' $(VERIFY_TMP)/vmig-hash.out)" != "$$(grep -oE '$(MIGRATION_RUN)' $(VERIFY_TMP)/vmig-on.out)" ] || { echo "FAIL: a changed image did not change the Job's name (Job.spec.template is immutable)"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MIGRATION_ON) >$(VERIFY_TMP)/vmig-again.out 2>&1 || { cat $(VERIFY_TMP)/vmig-again.out; exit 1; }
	@[ "$$(grep -oE '$(MIGRATION_RUN)' $(VERIFY_TMP)/vmig-again.out)" = "$$(grep -oE '$(MIGRATION_RUN)' $(VERIFY_TMP)/vmig-on.out)" ] || { echo "FAIL: the Job's name is not stable across identical renders"; exit 1; }
	@grep -q 'serviceAccountName: $(MIGRATION_JOB)$$' $(VERIFY_TMP)/vmig-job.out || { echo "FAIL: the Job does not run as the migration's identity"; exit 1; }
	@if grep -q 'fluxServiceAccountName' $(CONNECTIVITY_DIR)/templates/kagent/migrate-cronjob.yaml $(CONNECTIVITY_DIR)/templates/kagent/migrate-rbac.yaml; then echo "FAIL: a migration template reads the agents' Flux identity; the migration runs as its own"; exit 1; fi
	@if grep -q 'kagent-flux' $(CONNECTIVITY_DIR)/templates/kagent/migrate-cronjob.yaml $(CONNECTIVITY_DIR)/templates/kagent/migrate-rbac.yaml $(CONNECTIVITY_DIR)/templates/kagent/_migrate.tpl; then echo "FAIL: a migration template carries the literal kagent-flux; the identity comes from the helper"; exit 1; fi
	@pin=$$($(MIGRATION_PIN)); grep -q "image: \"gsoci.azurecr.io/giantswarm/agent-manager:$$pin\"" $(VERIFY_TMP)/vmig-job.out || { echo "FAIL: the image is not agent-manager at the BOM pin $$pin (agentManager.migration.image.tag)"; grep image: $(VERIFY_TMP)/vmig-job.out; exit 1; }
	@grep -q '^                - migrate$$' $(VERIFY_TMP)/vmig-job.out || { echo "FAIL: the Job does not run \`migrate\`"; exit 1; }
	@if grep -q -- '--dry-run' $(VERIFY_TMP)/vmig-job.out; then echo "FAIL: --dry-run renders by default"; exit 1; fi
	@grep -q 'restartPolicy: Never' $(VERIFY_TMP)/vmig-job.out || { echo "FAIL: restartPolicy"; exit 1; }
	@grep -q 'runAsNonRoot: true' $(VERIFY_TMP)/vmig-job.out || { echo "FAIL: the Job is not restricted (runAsNonRoot)"; exit 1; }
	@grep -q 'readOnlyRootFilesystem: true' $(VERIFY_TMP)/vmig-job.out || { echo "FAIL: the Job is not restricted (readOnlyRootFilesystem)"; exit 1; }
	@for env in 'KUBERNETES_IN_CLUSTER' 'KAGENT_NAMESPACE' 'AGENT_CHART_OCI_URL' 'AGENT_CHART_SEMVER' 'AGENT_HARNESS_NAME' 'HOME'; do grep -q "name: $$env$$" $(VERIFY_TMP)/vmig-job.out || { echo "FAIL: env $$env missing"; exit 1; }; done
	@grep -A1 'name: KAGENT_NAMESPACE' $(VERIFY_TMP)/vmig-job.out | grep -q 'value: kagent' || { echo "FAIL: KAGENT_NAMESPACE is not the kagent namespace"; exit 1; }
	@if grep -q 'AGENT_MANAGER_MIGRATE_GITOPS_NAMESPACES' $(VERIFY_TMP)/vmig-job.out; then echo "FAIL: AGENT_MANAGER_MIGRATE_GITOPS_NAMESPACES renders without gitopsNamespaces"; exit 1; fi
	@grep -A1 'name: AGENT_HARNESS_NAME' $(VERIFY_TMP)/vmig-job.out | grep -q 'value: kagent' || { echo "FAIL: AGENT_HARNESS_NAME is not the platform Harness"; exit 1; }
	@grep -A1 'name: AGENT_CHART_OCI_URL' $(VERIFY_TMP)/vmig-job.out | grep -q 'oci://gsoci.azurecr.io/charts/giantswarm/agent' || { echo "FAIL: AGENT_CHART_OCI_URL does not follow agent-manager.agentChart.ociUrl"; exit 1; }
	@if grep -q 'AGENT_CHART_SEMVER_FILTER' $(VERIFY_TMP)/vmig-job.out; then echo "FAIL: AGENT_CHART_SEMVER_FILTER renders without agent-manager.agentChart.semverFilter"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MIGRATION_ON) --set-string 'agent-manager.agentChart.semverFilter=^[0-9]+[.][0-9]+[.][0-9]+(-rc[.][0-9]+)?$$' >$(VERIFY_TMP)/vmig-filter.out 2>&1 || { cat $(VERIFY_TMP)/vmig-filter.out; exit 1; }
	@grep -A1 'name: AGENT_CHART_SEMVER_FILTER' $(VERIFY_TMP)/vmig-filter.out | grep -qF 'value: ^[0-9]+[.][0-9]+[.][0-9]+(-rc[.][0-9]+)?$$' || { echo "FAIL: AGENT_CHART_SEMVER_FILTER does not follow agent-manager.agentChart.semverFilter"; grep -A1 AGENT_CHART_SEMVER $(VERIFY_TMP)/vmig-filter.out; exit 1; }
	@if grep -q 'GITHUB_TOKEN\|kagent-skills-token' $(VERIFY_TMP)/vmig-job.out; then echo "FAIL: the Job reads a GitHub token"; exit 1; fi
	@if grep -q 'AGENT_MANAGER_MANAGED_NAMESPACES' $(VERIFY_TMP)/vmig-job.out; then echo "FAIL: AGENT_MANAGER_MANAGED_NAMESPACES renders without additional namespaces"; exit 1; fi
	@echo "ok: the Job"
	@echo "--> #378, both flavors: no Job of the release (Helm's readiness check reads a Failed Job Failed with or without disableWaitForJobs and stalls the upgrade), a suspended CronJob, its run started by a post-install/post-upgrade hook — after the release's manifests, the run's regular network policy among them, are applied — as the tenant identity in the kagent namespace under the migration's component label, so under the run's own policy"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MIGRATION_ON) --set networkPolicy.flavor=kubernetes >$(VERIFY_TMP)/vmig-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vmig-k8s.out; exit 1; }
	@for f in cilium:CiliumNetworkPolicy:on kubernetes:NetworkPolicy:k8s; do \
		flavor=$${f%%:*}; rest=$${f#*:}; kind=$${rest%%:*}; out=$(VERIFY_TMP)/vmig-$${rest#*:}.out; \
		if $(PICK) $$out Job '$(MIGRATION_JOB)-*' >/dev/null; then echo "FAIL ($$flavor): the migrate run is a Job of the release; a Failed run stalls the connectivity upgrade, and it starts before a CRD-backed policy is applied (#378)"; exit 1; fi; \
		$(PICK) $$out CronJob $(MIGRATION_JOB) kagent | grep -q '^  suspend: true$$' || { echo "FAIL ($$flavor): no suspended CronJob $(MIGRATION_JOB) — the run's template, never scheduled"; exit 1; }; \
		$(PICK) $$out Job t-agent-manager-migrate-start kagent >$(VERIFY_TMP)/vmig-start.out || { echo "FAIL ($$flavor): no start hook t-agent-manager-migrate-start in the kagent namespace"; exit 1; }; \
		grep -q 'helm.sh/hook: post-install,post-upgrade$$' $(VERIFY_TMP)/vmig-start.out || { echo "FAIL ($$flavor): the start hook does not run after the release's manifests are applied (post-install,post-upgrade)"; exit 1; }; \
		grep -q 'serviceAccountName: $(MIGRATION_JOB)$$' $(VERIFY_TMP)/vmig-start.out || { echo "FAIL ($$flavor): the start hook does not run as the migration's identity"; exit 1; }; \
		[ "$$(grep -c 'app.kubernetes.io/component: agent-manager-migrate$$' $(VERIFY_TMP)/vmig-start.out)" = "2" ] || { echo "FAIL ($$flavor): the start hook's pod is not under the run's policy (component agent-manager-migrate)"; exit 1; }; \
		grep -qE 'kubectl -n kagent $(MIGRATION_RUN)$$' $(VERIFY_TMP)/vmig-start.out || { echo "FAIL ($$flavor): the start hook does not create the run from the CronJob"; exit 1; }; \
		grep -qE 'existing=.*kubectl -n kagent get job $(MIGRATION_JOB)-[0-9a-f]{8} --ignore-not-found' $(VERIFY_TMP)/vmig-start.out || { echo "FAIL ($$flavor): the start hook does not skip a started run"; exit 1; }; \
		$(PICK) $$out $$kind $(MIGRATION_JOB) kagent >$(VERIFY_TMP)/vmig-runpol.out || { echo "FAIL ($$flavor): no $$kind for the run"; exit 1; }; \
		if grep -q 'helm.sh/hook' $(VERIFY_TMP)/vmig-runpol.out; then echo "FAIL ($$flavor): the run's policy is a hook object; it must be a manifest applied before the post hooks"; exit 1; fi; \
		if grep -q 'kind: ServiceAccount' $$out && $(PICK) $$out ServiceAccount t-hooks >/dev/null; then echo "FAIL ($$flavor): the migration alone renders the hook identity; the start runs as the tenant identity"; exit 1; fi; \
	done
	@echo "ok: #378 no Job of the release; the run starts after its policy"
	@echo "--> stable across chart releases (#399): the chart packaged at two versions renders the same-named run with a byte-identical pod template — the chart version (helm.sh/chart, app.kubernetes.io/version) stays on the CronJob's own labels, never on the pod's; the pod keeps the selector labels, the component label the network policy selects on, the team label"
	@rm -rf $(VERIFY_TMP)/vmig-pkg && mkdir -p $(VERIFY_TMP)/vmig-pkg
	@for v in 4.0.0 4.0.1; do \
		$(HELM) package $(CONNECTIVITY_DIR) --version $$v --app-version $$v -d $(VERIFY_TMP)/vmig-pkg >$(VERIFY_TMP)/vmig-pkg/package-$$v.log 2>&1 || { cat $(VERIFY_TMP)/vmig-pkg/package-$$v.log; exit 1; }; \
		$(HELM) template t $(VERIFY_TMP)/vmig-pkg/agent-platform-connectivity-$$v.tgz $(MIGRATION_ON) >$(VERIFY_TMP)/vmig-pkg/render-$$v.out 2>&1 || { cat $(VERIFY_TMP)/vmig-pkg/render-$$v.out; exit 1; }; \
		$(PICK) $(VERIFY_TMP)/vmig-pkg/render-$$v.out CronJob $(MIGRATION_JOB) kagent >$(VERIFY_TMP)/vmig-pkg/job-$$v.out || { echo "FAIL: no CronJob at chart version $$v"; exit 1; }; \
		grep -oE '$(MIGRATION_RUN)' $(VERIFY_TMP)/vmig-pkg/render-$$v.out >$(VERIFY_TMP)/vmig-pkg/run-$$v.out; \
		sed -n '/^      template:$$/,$$p' $(VERIFY_TMP)/vmig-pkg/job-$$v.out >$(VERIFY_TMP)/vmig-pkg/template-$$v.out; \
		sed -n '/^metadata:$$/,/^spec:$$/p' $(VERIFY_TMP)/vmig-pkg/job-$$v.out >$(VERIFY_TMP)/vmig-pkg/meta-$$v.out; \
	done
	@[ -s $(VERIFY_TMP)/vmig-pkg/template-4.0.0.out ] || { echo "FAIL: no jobTemplate.spec.template picked from the CronJob"; exit 1; }
	@[ -s $(VERIFY_TMP)/vmig-pkg/run-4.0.0.out ] && cmp -s $(VERIFY_TMP)/vmig-pkg/run-4.0.0.out $(VERIFY_TMP)/vmig-pkg/run-4.0.1.out || { echo "FAIL: the run's name changed with the chart version alone (it hashes the pod template, which must not carry the chart version)"; exit 1; }
	@cmp -s $(VERIFY_TMP)/vmig-pkg/template-4.0.0.out $(VERIFY_TMP)/vmig-pkg/template-4.0.1.out || { echo "FAIL: the run's pod template differs between chart versions 4.0.0 and 4.0.1 — a chart release alone would start a new run (#399)"; diff $(VERIFY_TMP)/vmig-pkg/template-4.0.0.out $(VERIFY_TMP)/vmig-pkg/template-4.0.1.out; exit 1; }
	@if grep -qE 'helm.sh/chart|app.kubernetes.io/version' $(VERIFY_TMP)/vmig-pkg/template-4.0.0.out; then echo "FAIL: the pod template carries a chart-version label"; grep -E 'helm.sh/chart|app.kubernetes.io/version' $(VERIFY_TMP)/vmig-pkg/template-4.0.0.out; exit 1; fi
	@for l in 'app.kubernetes.io/name: "agent-platform-connectivity"' 'app.kubernetes.io/instance: "t"' 'app.kubernetes.io/component: agent-manager-migrate' 'application.giantswarm.io/team: "'; do grep -qF "$$l" $(VERIFY_TMP)/vmig-pkg/template-4.0.0.out || { echo "FAIL: the pod template lacks the stable label $$l"; exit 1; }; done
	@grep -q 'helm.sh/chart: "agent-platform-connectivity-4.0.0"' $(VERIFY_TMP)/vmig-pkg/meta-4.0.0.out || { echo "FAIL: the CronJob's own labels lost helm.sh/chart"; grep 'helm.sh/chart' $(VERIFY_TMP)/vmig-pkg/meta-4.0.0.out; exit 1; }
	@grep -q 'app.kubernetes.io/version: "4.0.0"' $(VERIFY_TMP)/vmig-pkg/meta-4.0.0.out || { echo "FAIL: the CronJob's own labels lost app.kubernetes.io/version"; exit 1; }
	@if cmp -s $(VERIFY_TMP)/vmig-pkg/meta-4.0.0.out $(VERIFY_TMP)/vmig-pkg/meta-4.0.1.out; then echo "FAIL: the CronJob's own labels do not follow the chart version"; exit 1; fi
	@echo "ok: stable pod template"
	@echo "--> the values: the tag follows agentManager.migration.image.tag, dryRun renders --dry-run, an empty secretName drops the token, additional namespaces reach the Job, a renamed identity follows"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MIGRATION_ON) --set agentManager.migration.image.tag=1.2.3 --set agentManager.migration.dryRun=true --set agentManager.migration.githubToken.secretName=kagent-skills-token --set 'agent-manager.kagent.additionalNamespaces[0]=team-a' --set 'agent-manager.kagent.additionalNamespaces[1]=team-b' --set kagent.fluxServiceAccountName=tenant-x >$(VERIFY_TMP)/vmig-vals.out 2>&1 || { cat $(VERIFY_TMP)/vmig-vals.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vmig-vals.out CronJob $(MIGRATION_JOB) kagent >$(VERIFY_TMP)/vmig-vals-job.out || { echo "FAIL: no Job with the values set"; exit 1; }
	@grep -q 'agent-manager:1.2.3"' $(VERIFY_TMP)/vmig-vals-job.out || { echo "FAIL: the image tag does not follow the value"; exit 1; }
	@grep -q -- '- --dry-run' $(VERIFY_TMP)/vmig-vals-job.out || { echo "FAIL: dryRun does not render --dry-run"; exit 1; }
	@if grep -q 'GITHUB_TOKEN' $(VERIFY_TMP)/vmig-vals-job.out; then echo "FAIL: a left-over githubToken value still renders GITHUB_TOKEN"; exit 1; fi
	@grep -A1 'name: AGENT_MANAGER_MANAGED_NAMESPACES' $(VERIFY_TMP)/vmig-vals-job.out | grep -q 'value: team-a,team-b' || { echo "FAIL: the additional namespaces do not reach the Job"; exit 1; }
	@grep -q 'serviceAccountName: $(MIGRATION_JOB)$$' $(VERIFY_TMP)/vmig-vals-job.out || { echo "FAIL: the Job's ServiceAccount followed the agents' renamed Flux identity"; exit 1; }
	@if grep -q 'AGENT_MANAGER_SKILLS_GIT_AUTH' $(VERIFY_TMP)/vmig-vals-job.out; then echo "FAIL: a skills credential reaches the Job although agent-manager has none"; exit 1; fi
	@echo "ok: values"
	@echo "--> the skills credential: minted, the run moves agents from tenant-credential-<fullname>-skills-token to <fullname>-skills-token, the installation's own name; provisioned, from the listed earlier names"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MIGRATION_ON) --set agent-manager.skills.mintGitAuthSecret=true >$(VERIFY_TMP)/vmig-mint.out 2>&1 || { cat $(VERIFY_TMP)/vmig-mint.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vmig-mint.out CronJob $(MIGRATION_JOB) kagent >$(VERIFY_TMP)/vmig-mint-job.out || { echo "FAIL: no Job with minting on"; exit 1; }
	@grep -A1 'name: AGENT_MANAGER_SKILLS_GIT_AUTH_SECRET_NAME' $(VERIFY_TMP)/vmig-mint-job.out | grep -q 'value: agent-manager-skills-token$$' || { echo "FAIL: the minted credential's current name does not reach the Job"; exit 1; }
	@grep -A1 'name: AGENT_MANAGER_SKILLS_GIT_AUTH_PREVIOUS_SECRET_NAMES' $(VERIFY_TMP)/vmig-mint-job.out | grep -q 'value: tenant-credential-agent-manager-skills-token$$' || { echo "FAIL: the minted credential's earlier name does not reach the Job"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MIGRATION_ON) --set agent-manager.skills.gitAuthSecretName=tenant-credential-skills --set 'agent-manager.skills.previousGitAuthSecretNames[0]=kagent-skills-token' >$(VERIFY_TMP)/vmig-prov.out 2>&1 || { cat $(VERIFY_TMP)/vmig-prov.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vmig-prov.out CronJob $(MIGRATION_JOB) kagent >$(VERIFY_TMP)/vmig-prov-job.out || { echo "FAIL: no Job with a provisioned credential"; exit 1; }
	@grep -A1 'name: AGENT_MANAGER_SKILLS_GIT_AUTH_SECRET_NAME' $(VERIFY_TMP)/vmig-prov-job.out | grep -q 'value: tenant-credential-skills' || { echo "FAIL: the provisioned credential does not reach the Job"; exit 1; }
	@grep -A1 'name: AGENT_MANAGER_SKILLS_GIT_AUTH_PREVIOUS_SECRET_NAMES' $(VERIFY_TMP)/vmig-prov-job.out | grep -q 'value: kagent-skills-token$$' || { echo "FAIL: the provisioned credential's earlier name does not reach the Job"; exit 1; }
	@echo "ok: skills credential"
	@echo "--> RBAC: nothing cluster-scoped but the 0.x CRD contract (verify-identity-migration); in kagent the kagent kinds as agent-manager migrate calls them (get, list on Agents; list on EgressPolicies and ModelConfigs; list on the AgentTemplates of both groups, delete on the kagent.dev ones); per GitOps namespace, a Role + RoleBinding with get, list on helmreleases and get on ocirepositories — none without the list"
	@python3 -c 'import sys,yaml; sys.exit("FAIL: a GitOps-namespace Role renders with an empty gitopsNamespaces" if [d for d in yaml.safe_load_all(open(sys.argv[1])) if d and d["kind"]=="Role" and d["metadata"]["name"]==sys.argv[2] and d["metadata"].get("namespace")!="kagent"] else 0)' $(VERIFY_TMP)/vmig-on.out $(MIGRATION_JOB)
	@$(PICK) $(VERIFY_TMP)/vmig-on.out Role $(MIGRATION_JOB) kagent >$(VERIFY_TMP)/vmig-role-kagent.out || { echo "FAIL: no Role of the migration's identity in the kagent namespace"; exit 1; }
	@grep -A2 'apiGroups: \["helm.toolkit.fluxcd.io"\]' $(VERIFY_TMP)/vmig-role-kagent.out | grep -qF 'verbs: ["get", "list", "create", "update"]' || { echo "FAIL: the migration's identity may not create a HelmRelease in kagent, so the run's access review leaves the namespace out"; exit 1; }
	@if grep -qE '"\*"|escalate|bind|impersonate' $(VERIFY_TMP)/vmig-role-kagent.out; then echo "FAIL: the migration's Role holds a wildcard, escalate, bind or impersonate"; exit 1; fi
	@python3 -c 'import sys,yaml; want={("api.kagent.dev","agents","get"),("api.kagent.dev","agents","list"),("api.kagent.dev","egresspolicies","list"),("api.kagent.dev","modelconfigs","list"),("api.kagent.dev","agenttemplates","list"),("kagent.dev","agenttemplates","list"),("kagent.dev","agenttemplates","delete")}; role=[d for d in yaml.safe_load_all(open(sys.argv[1])) if d and d["kind"]=="Role" and d["metadata"]["name"]==sys.argv[2] and d["metadata"].get("namespace")=="kagent"][0]; got={(g,r,v) for x in role["rules"] for g in x["apiGroups"] if g in ("api.kagent.dev","kagent.dev") for r in x["resources"] for v in x["verbs"]}; sys.exit(f"FAIL: the kagent rights of the Role in kagent are not what agent-manager migrate calls (get, list on Agents; list on EgressPolicies and ModelConfigs; list on the AgentTemplates of both groups, delete on the kagent.dev ones): they differ by {sorted(got ^ want)}" if got != want else 0)' $(VERIFY_TMP)/vmig-on.out $(MIGRATION_JOB)
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MIGRATION_ON) --set 'agentManager.migration.gitopsNamespaces[0]=flux-giantswarm' --set 'agentManager.migration.gitopsNamespaces[1]=flux-team' >$(VERIFY_TMP)/vmig-gitops.out 2>&1 || { cat $(VERIFY_TMP)/vmig-gitops.out; exit 1; }
	@for ns in flux-giantswarm flux-team; do \
		$(PICK) $(VERIFY_TMP)/vmig-gitops.out Role $(MIGRATION_JOB) $$ns >$(VERIFY_TMP)/vmig-role-$$ns.out || { echo "FAIL: no Role in $$ns"; exit 1; }; \
		$(PICK) $(VERIFY_TMP)/vmig-gitops.out RoleBinding $(MIGRATION_JOB) $$ns | grep -A3 '^subjects:' | grep -q 'name: $(MIGRATION_JOB)$$' || { echo "FAIL: the RoleBinding in $$ns does not bind the migration's identity"; exit 1; }; \
	done
	@python3 -c 'import sys,yaml; want={("helm.toolkit.fluxcd.io","helmreleases","get"),("helm.toolkit.fluxcd.io","helmreleases","list"),("source.toolkit.fluxcd.io","ocirepositories","get")}; got={d["metadata"]["namespace"]: {(g,r,v) for x in d["rules"] for g in x["apiGroups"] for r in x["resources"] for v in x["verbs"]} for d in yaml.safe_load_all(open(sys.argv[1])) if d and d["kind"]=="Role" and d["metadata"]["name"]==sys.argv[2]}; bad={ns: sorted(got.get(ns, set()) ^ want) for ns in sys.argv[3:] if got.get(ns) != want}; sys.exit(f"FAIL: a GitOps-namespace Role is not what agent-manager migrate calls there (get, list on helmreleases to find the releases that render into its namespaces; get on ocirepositories, the chart source such a release names): it differs by {bad}" if bad else 0)' $(VERIFY_TMP)/vmig-gitops.out $(MIGRATION_JOB) flux-giantswarm flux-team
	@$(GOLDEN_DROP) $(VERIFY_TMP)/vmig-gitops.out "$(TENANT_RBAC) $(DATAPLANE_RBAC) $(TENANT_FLUX_RBAC) $(KAGENT_REVIEWS_RBAC) $(MIGRATION_JOB)-crds"
	@if grep -q '^kind: ClusterRoleBinding$$' $(VERIFY_TMP)/vmig-gitops.out; then echo "FAIL: the GitOps namespaces added a cluster-scoped binding"; exit 1; fi
	@$(PICK) $(VERIFY_TMP)/vmig-gitops.out CronJob $(MIGRATION_JOB) kagent | grep -A1 'name: AGENT_MANAGER_MIGRATE_GITOPS_NAMESPACES' | grep -q 'value: flux-giantswarm,flux-team' || { echo "FAIL: the GitOps namespaces do not reach the command (AGENT_MANAGER_MIGRATE_GITOPS_NAMESPACES)"; exit 1; }
	@if grep -q 'helm.sh/hook' $(VERIFY_TMP)/vmig-role-flux-giantswarm.out; then echo "FAIL: the GitOps-namespace Role is a hook resource"; exit 1; fi
	@echo "ok: RBAC"
	@echo "--> network policy: cilium (DNS with the proxy clause, kube-apiserver, api.github.com, the agent chart registry and its blob-storage front by name on 443) and kubernetes (DNS, the API server CIDR, world on 443), selecting the Job's pods; none with networkPolicy off"
	@$(PICK) $(VERIFY_TMP)/vmig-on.out CiliumNetworkPolicy $(MIGRATION_JOB) kagent >$(VERIFY_TMP)/vmig-cnp.out || { echo "FAIL: no CiliumNetworkPolicy for the Job"; exit 1; }
	@grep -q 'app.kubernetes.io/component: agent-manager-migrate' $(VERIFY_TMP)/vmig-cnp.out || { echo "FAIL: the cilium policy does not select the Job's pods"; exit 1; }
	@grep -q 'matchName: api.github.com' $(VERIFY_TMP)/vmig-cnp.out || { echo "FAIL: the cilium policy has no GitHub API egress"; exit 1; }
	@grep -q 'matchName: gsoci.azurecr.io' $(VERIFY_TMP)/vmig-cnp.out || { echo "FAIL: the cilium policy has no agent chart registry egress"; exit 1; }
	@grep -qE "matchPattern: ['\"]\*\.blob\.core\.windows\.net['\"]" $(VERIFY_TMP)/vmig-cnp.out || { echo "FAIL: the cilium policy has no egress to the registry's blob-storage front (*.blob.core.windows.net) — ACR redirects chart blob downloads there and the Job rewrites nothing (#433)"; exit 1; }
	@grep -q -- '- kube-apiserver' $(VERIFY_TMP)/vmig-cnp.out || { echo "FAIL: the cilium policy has no API server egress"; exit 1; }
	@grep -B2 -A2 'matchPattern: "\*"' $(VERIFY_TMP)/vmig-cnp.out | grep -q 'dns:' || { echo "FAIL: the cilium policy has no DNS proxy clause for the FQDN selectors"; exit 1; }
	@if grep -q 'ingress:' $(VERIFY_TMP)/vmig-cnp.out; then echo "FAIL: the Job serves nothing; no ingress rule expected"; exit 1; fi
	@$(PICK) $(VERIFY_TMP)/vmig-k8s.out NetworkPolicy $(MIGRATION_JOB) kagent >$(VERIFY_TMP)/vmig-np.out || { echo "FAIL: no NetworkPolicy for the Job in the kubernetes flavor"; exit 1; }
	@grep -q 'app.kubernetes.io/component: agent-manager-migrate' $(VERIFY_TMP)/vmig-np.out || { echo "FAIL: the kubernetes policy does not select the Job's pods"; exit 1; }
	@grep -q 'policyTypes: \[Egress\]' $(VERIFY_TMP)/vmig-np.out || { echo "FAIL: the kubernetes policy is not egress-only"; exit 1; }
	@grep -q 'cidr: 0.0.0.0/0' $(VERIFY_TMP)/vmig-np.out || { echo "FAIL: the kubernetes policy has no world egress (GitHub, the registry)"; exit 1; }
	@grep -q 'port: 6443' $(VERIFY_TMP)/vmig-np.out || { echo "FAIL: the kubernetes policy has no API server egress"; exit 1; }
	@if $(PICK) $(VERIFY_TMP)/vmig-k8s.out CiliumNetworkPolicy $(MIGRATION_JOB) >/dev/null 2>&1; then echo "FAIL: a cilium policy renders in the kubernetes flavor"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MIGRATION_ON) --set networkPolicy.enabled=false >$(VERIFY_TMP)/vmig-nonp.out 2>&1 || { cat $(VERIFY_TMP)/vmig-nonp.out; exit 1; }
	@if grep -qE 'kind: (CiliumNetworkPolicy|NetworkPolicy)' $(VERIFY_TMP)/vmig-nonp.out; then echo "FAIL: a network policy renders with networkPolicy off"; exit 1; fi
	@$(PICK) $(VERIFY_TMP)/vmig-nonp.out CronJob $(MIGRATION_JOB) kagent >/dev/null || { echo "FAIL: the CronJob is gone with networkPolicy off"; exit 1; }
	@echo "ok: network policy"
	@echo "--> the Job's egress is agent-manager's chart egress (#433): with agent-manager's oauth off (its IdP rule aside) and every knob set — agentManager.networkPolicy.egress.fqdns/.cidrs, networkPolicy.additionalEgressFQDNs/.additionalEgressCIDRs — the Job's policy and agent-manager's egress name exactly the same FQDN selectors and CIDR blocks (cilium) and ipBlocks (kubernetes, where .cidrs narrows the Job's world egress the way it narrows agent-manager's); neither template names a destination of its own"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MIGRATION_ON) --set agent-manager.oauth.enabled=false --set 'agentManager.networkPolicy.egress.fqdns[0].matchPattern=*.mirror.example.internal' --set 'agentManager.networkPolicy.egress.fqdns[1].matchName=api.github.com' --set 'agentManager.networkPolicy.egress.cidrs[0]=198.51.100.0/24' --set 'networkPolicy.additionalEgressFQDNs[0].matchName=extra.example.internal' --set 'networkPolicy.additionalEgressCIDRs[0]=203.0.113.0/24' >$(VERIFY_TMP)/vmig-par.out 2>&1 || { cat $(VERIFY_TMP)/vmig-par.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vmig-par.out CiliumNetworkPolicy $(MIGRATION_JOB) kagent | $(EGRESS_NAMES) >$(VERIFY_TMP)/vmig-par-job.txt
	@$(PICK) $(VERIFY_TMP)/vmig-par.out CiliumNetworkPolicy agent-platform-connectivity-agent-manager-egress | $(EGRESS_NAMES) >$(VERIFY_TMP)/vmig-par-am.txt
	@[ -s $(VERIFY_TMP)/vmig-par-job.txt ] || { echo "FAIL: no destinations picked from the Job's cilium policy"; exit 1; }
	@cmp -s $(VERIFY_TMP)/vmig-par-job.txt $(VERIFY_TMP)/vmig-par-am.txt || { echo "FAIL: the Job's cilium egress and agent-manager's name different destinations (< the Job, > agent-manager)"; diff $(VERIFY_TMP)/vmig-par-job.txt $(VERIFY_TMP)/vmig-par-am.txt; exit 1; }
	@for d in 'matchName: gsoci.azurecr.io' 'matchPattern: *.mirror.example.internal' 'matchName: api.github.com' '198.51.100.0/24' 'matchName: extra.example.internal' '203.0.113.0/24'; do grep -qxF -- "$$d" $(VERIFY_TMP)/vmig-par-job.txt || { echo "FAIL: the Job's cilium egress lacks $$d"; cat $(VERIFY_TMP)/vmig-par-job.txt; exit 1; }; done
	@if grep -q 'dex.ci.example.com' $(VERIFY_TMP)/vmig-par-job.txt; then echo "FAIL: the Job's egress names the identity provider; the Job validates no token"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MIGRATION_ON) --set networkPolicy.flavor=kubernetes --set agent-manager.oauth.enabled=false --set 'agentManager.networkPolicy.egress.cidrs[0]=198.51.100.0/24' --set 'networkPolicy.additionalEgressCIDRs[0]=203.0.113.0/24' >$(VERIFY_TMP)/vmig-par-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vmig-par-k8s.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vmig-par-k8s.out NetworkPolicy $(MIGRATION_JOB) kagent | $(EGRESS_BLOCKS) >$(VERIFY_TMP)/vmig-par-k8s-job.txt
	@$(PICK) $(VERIFY_TMP)/vmig-par-k8s.out NetworkPolicy agent-platform-connectivity-agent-manager-egress | $(EGRESS_BLOCKS) >$(VERIFY_TMP)/vmig-par-k8s-am.txt
	@[ -s $(VERIFY_TMP)/vmig-par-k8s-job.txt ] || { echo "FAIL: no ipBlocks picked from the Job's kubernetes policy"; exit 1; }
	@cmp -s $(VERIFY_TMP)/vmig-par-k8s-job.txt $(VERIFY_TMP)/vmig-par-k8s-am.txt || { echo "FAIL: the Job's kubernetes egress and agent-manager's select different ipBlocks (< the Job, > agent-manager)"; diff $(VERIFY_TMP)/vmig-par-k8s-job.txt $(VERIFY_TMP)/vmig-par-k8s-am.txt; exit 1; }
	@for d in 'cidr: 198.51.100.0/24' 'cidr: 203.0.113.0/24'; do grep -qxF -- "$$d" $(VERIFY_TMP)/vmig-par-k8s-job.txt || { echo "FAIL: the Job's kubernetes egress lacks $$d"; cat $(VERIFY_TMP)/vmig-par-k8s-job.txt; exit 1; }; done
	@if $(PICK) $(VERIFY_TMP)/vmig-par-k8s.out NetworkPolicy $(MIGRATION_JOB) kagent | grep -q 'except:'; then echo "FAIL: agentManager.networkPolicy.egress.cidrs did not narrow the Job's kubernetes egress; it still opens every public destination"; exit 1; fi
	@if grep -qE 'api\.github\.com|azurecr|blob\.core' $(CONNECTIVITY_DIR)/templates/kagent/migrate-networkpolicy-cilium.yaml $(CONNECTIVITY_DIR)/templates/kagent/migrate-networkpolicy-kubernetes.yaml $(CONNECTIVITY_DIR)/templates/agent-manager/netpol.yaml; then echo "FAIL: a policy template names a chart destination of its own; the set comes from agent-platform.agentManager.chartSourcesEgress.<flavor> and agentManager.networkPolicy.egress"; exit 1; fi
	@echo "ok: one chart egress for agent-manager and the Job"
	@echo "--> guards: an empty Flux identity leaves the migration on its own identity; an empty GitOps namespace fails"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MIGRATION_ON) --set kagent.fluxServiceAccountName= >$(VERIFY_TMP)/vmig-g1.out 2>&1 || { echo "FAIL: the migration does not render without the agents' Flux identity"; cat $(VERIFY_TMP)/vmig-g1.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vmig-g1.out ServiceAccount $(MIGRATION_JOB) kagent >/dev/null || { echo "FAIL: no migration identity without the agents' Flux identity"; exit 1; }
	@if $(HELM) template t $(CONNECTIVITY_DIR) $(MIGRATION_ON) --set 'agentManager.migration.gitopsNamespaces[0]=' >$(VERIFY_TMP)/vmig-g2.out 2>&1; then echo "FAIL: an empty GitOps namespace rendered"; exit 1; \
	elif ! grep -q 'non-empty namespace name' $(VERIFY_TMP)/vmig-g2.out; then echo "FAIL: the namespace guard failed for the wrong reason"; cat $(VERIFY_TMP)/vmig-g2.out; exit 1; else echo "ok: namespace guard"; fi
	@echo "--> the meta chart declares and forwards agentManager.migration (the BOM tag) to the connectivity release"
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set components.kagent.enabled=true --set components.agent-manager.enabled=true >$(VERIFY_TMP)/vmig-meta.out 2>&1 || { cat $(VERIFY_TMP)/vmig-meta.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vmig-meta.out HelmRelease agent-platform-connectivity >$(VERIFY_TMP)/vmig-meta-conn.out || { echo "FAIL: no connectivity HelmRelease"; exit 1; }
	@pin=$$($(MIGRATION_PIN)); grep -A12 '^      migration:$$' $(VERIFY_TMP)/vmig-meta-conn.out | grep -q "tag: $$pin" || { echo "FAIL: agentManager.migration.image.tag (agent-manager's floor $$pin) is not forwarded to the connectivity release"; grep -n -A12 'migration:' $(VERIFY_TMP)/vmig-meta-conn.out | head -16; exit 1; }
	@[ -z "$$($(MIGRATION_PIN_META))" ] || { echo "FAIL: the meta chart pins agentManager.migration.image.tag; empty, it follows agent-manager's floor (giantswarm/giantswarm#38902)"; exit 1; }
	@pin=$$($(MIGRATION_PIN)); conn=$$($(MIGRATION_PIN_CONNECTIVITY)); [ -n "$$pin" ] && [ "$$pin" = "$$conn" ] || { echo "FAIL: agent-manager's floor ($$pin) and the connectivity chart's default ($$conn) for agentManager.migration.image.tag differ"; exit 1; }
	@$(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set components.kagent.enabled=true --set components.agent-manager.enabled=true --set agentManager.migration.image.tag=9.9.9 >$(VERIFY_TMP)/vmig-meta-own.out 2>&1 || { cat $(VERIFY_TMP)/vmig-meta-own.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vmig-meta-own.out HelmRelease agent-platform-connectivity | grep -A12 '^      migration:$$' | grep -q 'tag: 9.9.9' || { echo "FAIL: an own agentManager.migration.image.tag does not stand"; exit 1; }
	@for v in "agent-manager.agentChart.semver" "agentManager.migration.preflightSemver"; do \
		for old in 3.5.11 5.0.0-rc.1; do if $(HELM) template t $(CHART_DIR) -f $(CHART_DIR)/ci/ci-values.yaml --set components.kagent.enabled=true --set components.agent-manager.enabled=true --set agentManager.migration.image.tag=$$old --set "$$v=>=4.0.0 <5.0.0" >$(VERIFY_TMP)/vmig-meta-old.out 2>&1; then echo "FAIL: a migrate image below the 4.x line's floor rendered with $$v on 4.x"; exit 1; fi; \
		grep -q "agentManager.migration.image.tag \"$$old\" is below the floor .* of the selected agent chart line" $(VERIFY_TMP)/vmig-meta-old.out || { echo "FAIL: the migrate image guard failed for the wrong reason with $$v on 4.x"; cat $(VERIFY_TMP)/vmig-meta-old.out; exit 1; }; done; \
	done
	@echo "ok: the migrate image is agent-manager's floor, an own tag stands, one below the line's floor (agentChartV3Floor, agentChartV4Floor on 4.x) fails on the 4.x line and its preflight"
	@grep -q 'disableWaitForJobs: true' $(VERIFY_TMP)/vmig-meta-conn.out || { echo "FAIL: the connectivity HelmRelease waits for Jobs (components.agent-platform-connectivity.disableWaitForJobs); a migrate failure would fail the release"; exit 1; }
	@[ "$$(grep -c 'disableWaitForJobs: true' $(VERIFY_TMP)/vmig-meta-conn.out)" = "2" ] || { echo "FAIL: disableWaitForJobs must be rendered on install and upgrade"; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vmig-meta.out HelmRelease agent-manager >$(VERIFY_TMP)/vmig-meta-am.out || { echo "FAIL: no agent-manager HelmRelease"; exit 1; }
	@if grep -q 'disableWaitForJobs' $(VERIFY_TMP)/vmig-meta-am.out; then echo "FAIL: disableWaitForJobs leaked onto another component's HelmRelease"; exit 1; fi
	@if grep -q 'migration' $(VERIFY_TMP)/vmig-meta-am.out; then echo "FAIL: agentManager.migration leaked into the agent-manager chart's values"; exit 1; fi
	@echo "ok: forwarded"
	@echo "ok: $@"

.PHONY: verify-moved-connectors
verify-moved-connectors: ## Assert the run by hand of a connector move (agentManager.migration.connectorMove, giantswarm/giantswarm#39880), on the 2.x, the 3.x and the 4.x line: the input empty (organization namespaces named or not) renders exactly what no connectorMove renders; set or changed, every other object of the empty render stays as it was (the main run's CronJob and hash, the start hook, agent-platform-organization-rolebinding-subjects, every binding), nothing renders in an organization namespace, and only two suspended CronJobs <chart>-moved-connectors-dry-run and <chart>-moved-connectors are added, with organization namespaces named (3.x and 4.x only) also agent-platform-organization-migrate-scope, whose rule holds organization namespaces to the named ones; no hook names the CronJobs; they run migrate (--dry-run for the first) --moved-connectors=<entries> --organization-namespaces=<list, none when empty> --report-configmap=agent-manager-moved-connectors-report with the main run's environment without AGENT_MANAGER_MIGRATE_ORGANIZATION_NAMESPACES and the rest of its pod template, plus, exactly while the policy renders, one restricted init container that probes it with a server-side dry run; the migration's Role in each platform namespace gains get and update on the move's report alone, and with organization namespaces named its ClusterRole gains exactly the cut-over's writes with the move's report in place of the cut-over's (both reports with the cut-over too); the render fails with the input set and a release tag without --moved-connectors (below 4.4.0-rc.1 on 4.x, 5.0.0-rc.16 on 5.x) and passes from them and with the connectivity default, for a tag that reads as no release, for a branch build (X.Y.Z-r<hash>t<time>h<sha>) and with the input empty; another kind, an empty entry, an organization namespace that is no namespace name, organization namespaces with the organizations off and organization namespaces on the 2.x line fail; the meta chart forwards connectorMove and fails while it is set and agent-platform-operator.agentChart.migrationReport names the runs' report; with the move it forwards muster's platformNamespaces of the same render (organizations on, muster at its floor; giantswarm/agent-platform#1696) as connectorMove.platformNamespaces, which both runs pass last as --platform-namespaces=<list> with nothing else changed, none with the organizations off, muster below the floor or the move empty, and an own one fails; with it passed a release tag below 4.10.0-rc.1 on 4.x, 5.0.0-rc.37 on 5.x fails the render naming the input and both versions, and from them, a non-release tag and a branch build render. Needs PyYAML. HELM selects the binary.
	@echo "====> $@ ($(CONNECTIVITY_DIR), $(CHART_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" MIGRATION_ON="$(MIGRATION_ON)" MIGRATION_TENANTS="$(MIGRATION_TENANTS)" python3 tests/verify-moved-connectors.py $(CONNECTIVITY_DIR) $(CHART_DIR)
	@echo "ok: $@"

# The meta chart's renders with kagent on (ci-values).
HOOKS_ON := -f $(CHART_DIR)/ci/ci-values.yaml

.PHONY: verify-hooks-netpol
verify-hooks-netpol: ## Assert the hook identity's network policy (#413): with networkPolicy on, ONE policy selecting app.kubernetes.io/instance=<release> + component=hooks with egress to the apiserver only — a CiliumNetworkPolicy (kube-apiserver entity) when the flavour resolves to cilium, a NetworkPolicy (networkPolicy.kubernetes.apiServerCIDR, Egress only) otherwise — as a hook object at weight -10 with the identity's delete policy, at all six events with the engine on; none with networkPolicy off, none with the engine off (no hook of this chart renders there, the serving slice's teardown aside); every hook Job's pod carries the selected labels.
	@echo "====> $@ ($(CHART_DIR))"
	@echo "--> engine on, cilium served: a CiliumNetworkPolicy hook at -10, all six events"
	@$(HELM) template t $(CHART_DIR) $(HOOKS_ON) --api-versions cilium.io/v2 >$(VERIFY_TMP)/vhn-cil.out 2>&1 || { cat $(VERIFY_TMP)/vhn-cil.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vhn-cil.out CiliumNetworkPolicy t-hooks >$(VERIFY_TMP)/vhn-cnp.out || { echo "FAIL: no CiliumNetworkPolicy t-hooks"; exit 1; }
	@if $(PICK) $(VERIFY_TMP)/vhn-cil.out NetworkPolicy t-hooks >/dev/null 2>&1; then echo "FAIL: the kubernetes-flavour policy renders next to the cilium one"; exit 1; fi
	@grep -q 'helm.sh/hook: pre-install,pre-upgrade,post-install,post-upgrade,pre-delete,post-delete$$' $(VERIFY_TMP)/vhn-cnp.out || { echo "FAIL: engine on: the policy is not at all six hook events"; grep helm.sh/hook $(VERIFY_TMP)/vhn-cnp.out; exit 1; }
	@grep -q 'helm.sh/hook-weight: "-10"' $(VERIFY_TMP)/vhn-cnp.out || { echo "FAIL: the policy is not at weight -10 (with the identity, ahead of every hook Job)"; exit 1; }
	@grep -q 'helm.sh/hook-delete-policy: before-hook-creation,hook-succeeded' $(VERIFY_TMP)/vhn-cnp.out || { echo "FAIL: the policy does not carry the hook identity's delete policy"; exit 1; }
	@grep -q 'app.kubernetes.io/instance: "t"' $(VERIFY_TMP)/vhn-cnp.out || { echo "FAIL: the policy does not select the release's instance label"; exit 1; }
	@grep -q 'app.kubernetes.io/component: hooks' $(VERIFY_TMP)/vhn-cnp.out || { echo "FAIL: the policy does not select component=hooks"; exit 1; }
	@grep -q 'toEntities: \["kube-apiserver"\]' $(VERIFY_TMP)/vhn-cnp.out || { echo "FAIL: the cilium policy does not admit egress to the kube-apiserver entity"; exit 1; }
	@if grep -q 'ingress:\|toFQDNs\|toCIDR\|toEndpoints\|world' $(VERIFY_TMP)/vhn-cnp.out; then echo "FAIL: the cilium policy admits more than apiserver egress"; exit 1; fi
	@echo "--> every hook Job's pod carries the selected labels"
	@python3 -c 'import sys,yaml; docs=[d for d in yaml.safe_load_all(open("$(VERIFY_TMP)/vhn-cil.out")) if d and d.get("kind")=="Job" and "helm.sh/hook" in d["metadata"].get("annotations",{})]; assert docs, "no hook Job rendered"; bad=[d["metadata"]["name"] for d in docs if d["spec"]["template"]["metadata"]["labels"].get("app.kubernetes.io/component")!="hooks" or d["spec"]["template"]["metadata"]["labels"].get("app.kubernetes.io/instance")!="t"]; assert not bad, "hook Jobs the policy does not select: %s" % bad; print("ok: %d hook Jobs selected: %s" % (len(docs), sorted(d["metadata"]["name"] for d in docs)))'
	@echo "--> engine on, no cilium: a NetworkPolicy hook, Egress only, to networkPolicy.kubernetes.apiServerCIDR"
	@$(HELM) template t $(CHART_DIR) $(HOOKS_ON) --set networkPolicy.kubernetes.apiServerCIDR=10.9.0.1/32 >$(VERIFY_TMP)/vhn-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vhn-k8s.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vhn-k8s.out NetworkPolicy t-hooks >$(VERIFY_TMP)/vhn-np.out || { echo "FAIL: no NetworkPolicy t-hooks in the kubernetes flavour"; exit 1; }
	@if $(PICK) $(VERIFY_TMP)/vhn-k8s.out CiliumNetworkPolicy t-hooks >/dev/null 2>&1; then echo "FAIL: the cilium policy renders without cilium.io/v2"; exit 1; fi
	@grep -q 'helm.sh/hook: pre-install,pre-upgrade,post-install,post-upgrade,pre-delete,post-delete$$' $(VERIFY_TMP)/vhn-np.out || { echo "FAIL: kubernetes flavour: the policy is not at all six hook events"; exit 1; }
	@grep -q 'policyTypes: \[Egress\]' $(VERIFY_TMP)/vhn-np.out || { echo "FAIL: the NetworkPolicy is not Egress only"; exit 1; }
	@grep -q 'cidr: "10.9.0.1/32"' $(VERIFY_TMP)/vhn-np.out || { echo "FAIL: the NetworkPolicy does not use networkPolicy.kubernetes.apiServerCIDR"; grep cidr $(VERIFY_TMP)/vhn-np.out; exit 1; }
	@echo "--> flavour forced: networkPolicy.flavor=cilium without the API renders the CiliumNetworkPolicy"
	@$(HELM) template t $(CHART_DIR) $(HOOKS_ON) --set networkPolicy.flavor=cilium >$(VERIFY_TMP)/vhn-forced.out 2>&1 || { cat $(VERIFY_TMP)/vhn-forced.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vhn-forced.out CiliumNetworkPolicy t-hooks >/dev/null || { echo "FAIL: networkPolicy.flavor=cilium does not force the CiliumNetworkPolicy"; exit 1; }
	@echo "--> engine off (the fleet): no hook, so no policy and no identity"
	@$(HELM) template t $(CHART_DIR) $(HOOKS_ON) --api-versions cilium.io/v2 --set components.flux.enabled=false >$(VERIFY_TMP)/vhn-off.out 2>&1 || { cat $(VERIFY_TMP)/vhn-off.out; exit 1; }
	@if grep -q 't-hooks\|helm.sh/hook' $(VERIFY_TMP)/vhn-off.out; then echo "FAIL: engine off: a hook, the hook policy or the identity renders with no hook to police"; grep -n 't-hooks\|helm.sh/hook' $(VERIFY_TMP)/vhn-off.out | head; exit 1; fi
	@echo "--> networkPolicy off: none; engine off + kagent off: none"
	@$(HELM) template t $(CHART_DIR) $(HOOKS_ON) --api-versions cilium.io/v2 --set networkPolicy.enabled=false >$(VERIFY_TMP)/vhn-npoff.out 2>&1 || { cat $(VERIFY_TMP)/vhn-npoff.out; exit 1; }
	@if $(PICK) $(VERIFY_TMP)/vhn-npoff.out CiliumNetworkPolicy t-hooks >/dev/null 2>&1 || $(PICK) $(VERIFY_TMP)/vhn-npoff.out NetworkPolicy t-hooks >/dev/null 2>&1; then echo "FAIL: the hook policy renders with networkPolicy.enabled=false"; exit 1; fi
	@$(HELM) template t $(CHART_DIR) $(HOOKS_ON) --api-versions cilium.io/v2 --set components.flux.enabled=false --set components.kagent.enabled=false >$(VERIFY_TMP)/vhn-none.out 2>&1 || { cat $(VERIFY_TMP)/vhn-none.out; exit 1; }
	@if grep -q 't-hooks' $(VERIFY_TMP)/vhn-none.out; then echo "FAIL: engine off, kagent off: the hook policy (or identity) renders with no hook to police"; exit 1; fi
	@echo "ok: $@"

# The connectivity chart's four hook Jobs, each with its switch on: the Substrate
# bootstrap, the derived Postgres Secrets, the managed cache claim and the
# pre-pull cleanup (model serving from its OCI ci values).
HOOKS_ALL := -f $(CONNECTIVITY_DIR)/ci/test-model-serving-oci-values.yaml $(VM) $(SUBSTRATE_ON) --set postgres.enabled=true --set modelServing.cache.enabled=true --set modelServing.prepull.enabled=true

.PHONY: verify-hooks-memory
verify-hooks-memory: ## Assert the connectivity hook Jobs' memory (#513): every hook container requests 10m/32Mi and 16Mi ephemeral-storage, is limited to 256Mi ephemeral-storage (#780) and to agent-platform.hooks.job's default 128Mi of memory, except the Substrate bootstrap's kubectl container at 256Mi (two kubectl processes at once next to its in-memory /work); all five hook Jobs render. Needs PyYAML.
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(HOOKS_ALL) >$(VERIFY_TMP)/vhm.out 2>&1 || { cat $(VERIFY_TMP)/vhm.out; exit 1; }
	@python3 -c 'import sys,yaml; R={"cpu":"10m","memory":"32Mi","ephemeral-storage":"16Mi"}; lim=lambda m: (R, {"memory": m, "ephemeral-storage": "256Mi"}); want={"t-substrate-namespaces": {"sh": lim("128Mi")}, "t-substrate-bootstrap": {"openssl": lim("128Mi"), "sh": lim("256Mi")}, "t-postgres-databases": {"sh": lim("128Mi")}, "t-model-serving-cache": {"sh": lim("128Mi")}, "t-model-serving-prepull-cleanup": {"sh": lim("128Mi")}}; jobs=[d for d in yaml.safe_load_all(open(sys.argv[1])) if d and d.get("kind")=="Job" and "helm.sh/hook" in d["metadata"].get("annotations",{})]; got={j["metadata"]["name"]: {c["name"]: (c["resources"]["requests"], c["resources"]["limits"]) for c in j["spec"]["template"]["spec"].get("initContainers",[])+j["spec"]["template"]["spec"]["containers"]} for j in jobs}; sys.exit("FAIL: hook containers (requests, limits) are %s, want %s" % (got, want)) if got!=want else print("ok: five hook Jobs, 10m/32Mi/16Mi ephemeral-storage requests; t-substrate-bootstrap sh limited to 256Mi, every other hook container to 128Mi; 256Mi ephemeral-storage each")' $(VERIFY_TMP)/vhm.out
	@echo "ok: $@"

.PHONY: verify-hooks-ephemeral-storage
verify-hooks-ephemeral-storage: ## Assert every hook Job and CronJob of both charts bounds its emptyDirs (#780, #866, Kyverno's require-emptydir-requests-and-limits): each container mounting an emptyDir requests and limits ephemeral-storage, each emptyDir carries a sizeLimit — the connectivity chart's five hook Jobs, the Backstage config-reload, the migrate start and the migrate CronJob, the meta chart's hooks with the engine on (self-management's included) and the serving teardown with it off. Needs PyYAML.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(HOOKS_ALL) >$(VERIFY_TMP)/vhe-conn.out 2>&1 || { cat $(VERIFY_TMP)/vhe-conn.out; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_BACKSTAGE) >$(VERIFY_TMP)/vhe-backstage.out 2>&1 || { cat $(VERIFY_TMP)/vhe-backstage.out; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(MIGRATION_ON) >$(VERIFY_TMP)/vhe-migrate.out 2>&1 || { cat $(VERIFY_TMP)/vhe-migrate.out; exit 1; }
	@$(HELM) template t $(CHART_DIR) $(HOOKS_ON) >$(VERIFY_TMP)/vhe-meta.out 2>&1 || { cat $(VERIFY_TMP)/vhe-meta.out; exit 1; }
	@$(HELM) template t $(CHART_DIR) $(HOOKS_ON) --set components.flux.enabled=false --set components.kserve-llmisvc-crd.enabled=true --set components.kserve-llmisvc-resources.enabled=true --set components.kserve-runtime-configs.enabled=true >$(VERIFY_TMP)/vhe-serving.out 2>&1 || { cat $(VERIFY_TMP)/vhe-serving.out; exit 1; }
	@python3 tests/verify-hooks-ephemeral-storage.py \
		$(VERIFY_TMP)/vhe-conn.out=t-substrate-namespaces,t-substrate-bootstrap,t-postgres-databases,t-model-serving-cache,t-model-serving-prepull-cleanup \
		$(VERIFY_TMP)/vhe-backstage.out=agent-platform-connectivity-backstage-config-reload \
		$(VERIFY_TMP)/vhe-migrate.out=t-agent-manager-migrate-start,agent-platform-connectivity-agent-manager-migrate \
		$(VERIFY_TMP)/vhe-meta.out=t-flux-operator-crds,t-kagent-namespace,t-self-stop-resumer,t-self-suspend,t-self-values,t-teardown-engine,t-teardown-operator,t-teardown-releases \
		$(VERIFY_TMP)/vhe-serving.out=t-serving-teardown
	@echo "ok: $@"

.PHONY: verify-connectivity-hooks-netpol
verify-connectivity-hooks-netpol: ## Assert the connectivity hook identity's network policy (#367): with networkPolicy on and a hook Job rendered, ONE policy <release>-hooks selecting app.kubernetes.io/instance=<release> + component=hooks with egress to the apiserver only — a CiliumNetworkPolicy (kube-apiserver entity) in the cilium flavour, a NetworkPolicy (networkPolicy.kubernetes.apiServerCIDR, Egress only) in the kubernetes one — as a hook object at the identity's weight -5, delete policy and events (pre-delete joins with the pre-pull cleanup); every hook Job's pod carries the selected labels; none with networkPolicy off, none when no hook Job renders. Needs PyYAML.
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@echo "--> Substrate on, cilium: a CiliumNetworkPolicy hook at -5, the identity's four events"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) $(SUBSTRATE_ON) >$(VERIFY_TMP)/vchn-cil.out 2>&1 || { cat $(VERIFY_TMP)/vchn-cil.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vchn-cil.out CiliumNetworkPolicy t-hooks >$(VERIFY_TMP)/vchn-cnp.out || { echo "FAIL: no CiliumNetworkPolicy t-hooks: the hook Jobs reach nothing under default-deny"; exit 1; }
	@if $(PICK) $(VERIFY_TMP)/vchn-cil.out NetworkPolicy t-hooks >/dev/null 2>&1; then echo "FAIL: the kubernetes-flavour policy renders next to the cilium one"; exit 1; fi
	@grep -q 'helm.sh/hook: pre-install,pre-upgrade,post-install,post-upgrade$$' $(VERIFY_TMP)/vchn-cnp.out || { echo "FAIL: the policy is not at the identity's events"; grep helm.sh/hook $(VERIFY_TMP)/vchn-cnp.out; exit 1; }
	@grep -q 'helm.sh/hook-weight: "-5"' $(VERIFY_TMP)/vchn-cnp.out || { echo "FAIL: the policy is not at weight -5 (with the identity, ahead of the hook Jobs)"; exit 1; }
	@grep -q 'helm.sh/hook-delete-policy: before-hook-creation,hook-succeeded' $(VERIFY_TMP)/vchn-cnp.out || { echo "FAIL: the policy does not carry the hook identity's delete policy"; exit 1; }
	@grep -q 'app.kubernetes.io/instance: "t"' $(VERIFY_TMP)/vchn-cnp.out || { echo "FAIL: the policy does not select the release's instance label"; exit 1; }
	@grep -q 'toEntities: \["kube-apiserver"\]' $(VERIFY_TMP)/vchn-cnp.out || { echo "FAIL: the cilium policy does not admit egress to the kube-apiserver entity"; exit 1; }
	@if grep -q 'ingress:\|toFQDNs\|toCIDR\|toEndpoints\|world' $(VERIFY_TMP)/vchn-cnp.out; then echo "FAIL: the cilium policy admits more than apiserver egress"; exit 1; fi
	@echo "--> all five hook Jobs: pre-delete joins the events, every hook Job's pod carries the selected labels"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(HOOKS_ALL) >$(VERIFY_TMP)/vchn-all.out 2>&1 || { cat $(VERIFY_TMP)/vchn-all.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vchn-all.out CiliumNetworkPolicy t-hooks | grep -q 'helm.sh/hook: pre-install,pre-upgrade,post-install,post-upgrade,pre-delete$$' || { echo "FAIL: with the pre-pull cleanup the policy is not at pre-delete too"; exit 1; }
	@python3 -c 'import sys,yaml; docs=[d for d in yaml.safe_load_all(open(sys.argv[1])) if d and d.get("kind")=="Job" and "helm.sh/hook" in d["metadata"].get("annotations",{})]; sel={"app.kubernetes.io/instance":"t","app.kubernetes.io/component":"hooks"}; bad=[d["metadata"]["name"] for d in docs if any(d["spec"]["template"]["metadata"]["labels"].get(k)!=v for k,v in sel.items())]; sys.exit("FAIL: hook Jobs the policy does not select: %s" % bad) if bad or len(docs)!=5 else print("ok: 5 hook Jobs selected: %s" % sorted(d["metadata"]["name"] for d in docs))' $(VERIFY_TMP)/vchn-all.out
	@echo "--> kubernetes flavour: a NetworkPolicy hook, Egress only, to networkPolicy.kubernetes.apiServerCIDR"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) $(SUBSTRATE_ON) --set networkPolicy.flavor=kubernetes --set networkPolicy.kubernetes.apiServerCIDR=10.9.0.1/32 >$(VERIFY_TMP)/vchn-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vchn-k8s.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vchn-k8s.out NetworkPolicy t-hooks >$(VERIFY_TMP)/vchn-np.out || { echo "FAIL: no NetworkPolicy t-hooks in the kubernetes flavour"; exit 1; }
	@if $(PICK) $(VERIFY_TMP)/vchn-k8s.out CiliumNetworkPolicy t-hooks >/dev/null 2>&1; then echo "FAIL: the cilium policy renders in the kubernetes flavour"; exit 1; fi
	@grep -q 'helm.sh/hook-weight: "-5"' $(VERIFY_TMP)/vchn-np.out || { echo "FAIL: kubernetes flavour: the policy is not at weight -5"; exit 1; }
	@grep -q 'policyTypes: \[Egress\]' $(VERIFY_TMP)/vchn-np.out || { echo "FAIL: the NetworkPolicy is not Egress only"; exit 1; }
	@grep -q 'cidr: "10.9.0.1/32"' $(VERIFY_TMP)/vchn-np.out || { echo "FAIL: the NetworkPolicy does not use networkPolicy.kubernetes.apiServerCIDR"; grep cidr $(VERIFY_TMP)/vchn-np.out; exit 1; }
	@echo "--> networkPolicy off: none; no hook Job: none"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) $(SUBSTRATE_ON) --set networkPolicy.enabled=false >$(VERIFY_TMP)/vchn-off.out 2>&1 || { cat $(VERIFY_TMP)/vchn-off.out; exit 1; }
	@if $(PICK) $(VERIFY_TMP)/vchn-off.out CiliumNetworkPolicy t-hooks >/dev/null 2>&1 || $(PICK) $(VERIFY_TMP)/vchn-off.out NetworkPolicy t-hooks >/dev/null 2>&1; then echo "FAIL: the hook policy renders with networkPolicy.enabled=false"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) >$(VERIFY_TMP)/vchn-none.out 2>&1 || { cat $(VERIFY_TMP)/vchn-none.out; exit 1; }
	@if $(PICK) $(VERIFY_TMP)/vchn-none.out ServiceAccount t-hooks >/dev/null 2>&1; then echo "FAIL: precondition: the default render carries the hook identity"; exit 1; fi
	@if grep -q 'name: t-hooks' $(VERIFY_TMP)/vchn-none.out; then echo "FAIL: the hook policy renders with no hook Job to police"; exit 1; fi
	@echo "ok: $@"

# klaus-gateway on with the two egress policies that select its pod (a2a, OBO) in
# an agentgateway-* mode; the store knobs are the klaus-gateway chart's, forwarded
# by the meta chart, so the connectivity chart reads them at their defaults here.
KG_NETPOL := $(VM) --set components.klaus-gateway.enabled=true --set klausGateway.a2a.enabled=true --set klausGateway.obo.enabled=true
KG_OTLP_POLICY := agent-platform-connectivity-klausgateway-otlp-egress
KG_STORE_POLICY := agent-platform-connectivity-klausgateway-store-egress

.PHONY: verify-actor-telemetry-egress
# The actors' and the controller's OTLP egress (giantswarm/agent-platform#456):
# the on-state of verify-kagent-netpol (Substrate, cilium) with the monitoring
# API served, so kagent.otel.*.enabled auto resolves on; the kagent chart's
# default endpoint for both signals.
ATE_OTLP := $(KAGENT_NETPOL)
ATE_EGRESS := substrate-atenet-egress
CTRL_EGRESS := agent-platform-connectivity-kagent-controller-egress
verify-actor-telemetry-egress: ## Assert the OTLP egress of the actors (Substrate's egress gateway) and of the kagent controller (giantswarm/agent-platform#456): one rule per distinct destination of the kagent.otel signals that are on, selecting the pods of the endpoint's namespace (<svc>.<ns>.svc[.cluster.local]) on the endpoint's port — the kube-system OTLP gateway on 4317 by default, once for both signals; a second endpoint a second rule; an endpoint that is not a Service address no rule of its own (the gateway's world rule reaches it; never the cluster entity, giantswarm/agent-platform#1268); nothing with both signals off, nothing when auto resolves off (no monitoring API), nothing with Substrate off for the actors; the worker pods keep only the egress gateway; the kubernetes flavour renders no egress policy (its egress is open).
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@echo "--> default: the kube-system gateway on 4317, one rule on the egress gateway and one on the controller"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(ATE_OTLP) >$(VERIFY_TMP)/vate-default.out 2>&1 || { cat $(VERIFY_TMP)/vate-default.out; exit 1; }
	@for pol in $(ATE_EGRESS) $(CTRL_EGRESS); do \
		$(PICK) $(VERIFY_TMP)/vate-default.out CiliumNetworkPolicy $$pol >$(VERIFY_TMP)/vate-default-$$pol.out || { echo "FAIL: no CiliumNetworkPolicy $$pol"; exit 1; }; \
		[ "$$(grep -c 'exporters send to (' $(VERIFY_TMP)/vate-default-$$pol.out)" = "1" ] || { echo "FAIL: $$pol does not carry exactly one OTLP rule (tracing and logging share the endpoint: one rule)"; grep -n 'exporters send to (' $(VERIFY_TMP)/vate-default-$$pol.out; exit 1; }; \
		grep -A7 'exporters send to (' $(VERIFY_TMP)/vate-default-$$pol.out | grep -q 'io.kubernetes.pod.namespace: kube-system$$' || { echo "FAIL: $$pol: the OTLP rule does not select the kube-system pods (the DNS rules aside)"; grep -A7 'exporters send to (' $(VERIFY_TMP)/vate-default-$$pol.out; exit 1; }; \
		grep -A7 'exporters send to (' $(VERIFY_TMP)/vate-default-$$pol.out | grep -q 'port: "4317"' || { echo "FAIL: $$pol: the OTLP rule is not on 4317"; exit 1; }; \
		if grep -B1 -A4 -- '- cluster$$' $(VERIFY_TMP)/vate-default-$$pol.out | grep -q 'port: "4317"'; then echo "FAIL: $$pol still opens 4317 on the cluster entity next to the namespace rule"; exit 1; fi; \
		echo "ok: $$pol -> kube-system:4317"; \
	done
	@grep -q "agent-platform#456" $(VERIFY_TMP)/vate-default-$(ATE_EGRESS).out || { echo "FAIL: the egress gateway's rule carries no explanation (the comment gated with the rule)"; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vate-default.out CiliumNetworkPolicy substrate-workers >$(VERIFY_TMP)/vate-default-workers.out || { echo "FAIL: no substrate-workers policy"; exit 1; }
	@if grep -q '4317\|OTLP' $(VERIFY_TMP)/vate-default-workers.out; then echo "FAIL: the worker pods gained an OTLP rule; the actors' export leaves through the egress gateway"; exit 1; fi
	@echo "--> a second endpoint (logs on an http/protobuf collector elsewhere) is a rule of its own; tracing on a plain host is the world rule's, never the cluster entity (giantswarm/agent-platform#1268)"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(ATE_OTLP) --set kagent.otel.logs.endpoint=http://collector.observability.svc.cluster.local:4318 --set kagent.otel.traces.endpoint=https://otlp.example.com >$(VERIFY_TMP)/vate-split.out 2>&1 || { cat $(VERIFY_TMP)/vate-split.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vate-split.out CiliumNetworkPolicy $(ATE_EGRESS) >$(VERIFY_TMP)/vate-split-egress.out
	@[ "$$(grep -c 'exporters send to (' $(VERIFY_TMP)/vate-split-egress.out)" = "1" ] || { echo "FAIL: the in-cluster endpoint is not the one OTLP rule of the egress gateway"; grep -n 'exporters send to (' $(VERIFY_TMP)/vate-split-egress.out; exit 1; }
	@grep -A5 'io.kubernetes.pod.namespace: observability$$' $(VERIFY_TMP)/vate-split-egress.out | grep -q 'port: "4318"' || { echo "FAIL: the logging endpoint's namespace and port (observability, 4318) are not a rule"; cat $(VERIFY_TMP)/vate-split-egress.out; exit 1; }
	@if grep -q 'otlp.example.com' $(VERIFY_TMP)/vate-split-egress.out || awk '/^  egress:/{e=1} e' $(VERIFY_TMP)/vate-split-egress.out | grep -A1 'toEntities:' | grep -q -- '- cluster$$'; then echo "FAIL: an external collector opens the cluster entity on the egress gateway"; exit 1; fi
	@if grep -q 'port: "4317"' $(VERIFY_TMP)/vate-split-egress.out; then echo "FAIL: the default gateway rule remains after both endpoints moved"; exit 1; fi
	@echo "--> a port left out follows the protocol: grpc 4317, http/protobuf 4318"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(ATE_OTLP) --set kagent.otel.exporter.otlp.endpoint=http://otlp-gateway.kube-system.svc 2>/dev/null | $(PICK) /dev/stdin CiliumNetworkPolicy $(ATE_EGRESS) | grep -A5 'kube-system$$' | grep -q 'port: "4317"' || { echo "FAIL: no port + grpc is not 4317"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(ATE_OTLP) --set kagent.otel.exporter.otlp.endpoint=http://otlp-gateway.kube-system.svc --set kagent.otel.exporter.otlp.protocol=http/protobuf 2>/dev/null | $(PICK) /dev/stdin CiliumNetworkPolicy $(ATE_EGRESS) | grep -A5 'kube-system$$' | grep -q 'port: "4318"' || { echo "FAIL: no port + http/protobuf is not 4318"; exit 1; }
	@echo "ok: ports"
	@echo "--> both signals off: no OTLP rule on either policy, no comment; the rest of the egress gateway unchanged"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(ATE_OTLP) --set kagent.otel.traces.enabled=false --set kagent.otel.logs.enabled=false >$(VERIFY_TMP)/vate-off.out 2>&1 || { cat $(VERIFY_TMP)/vate-off.out; exit 1; }
	@for pol in $(ATE_EGRESS) $(CTRL_EGRESS); do \
		$(PICK) $(VERIFY_TMP)/vate-off.out CiliumNetworkPolicy $$pol >$(VERIFY_TMP)/vate-off-$$pol.out; \
		if grep -q 'OTLP gateway\|port: "4317"' $(VERIFY_TMP)/vate-off-$$pol.out; then echo "FAIL: $$pol keeps an OTLP rule with both signals off"; exit 1; fi; \
	done
	@grep -q 'port: "8083"' $(VERIFY_TMP)/vate-off-$(ATE_EGRESS).out && grep -q 'port: "10443"' $(VERIFY_TMP)/vate-off-$(ATE_EGRESS).out || { echo "FAIL: the egress gateway lost its other rules with the signals off"; exit 1; }
	@echo "ok: off"
	@echo "--> auto with no monitoring API served resolves off: no rule"
	@$(HELM) template t $(CONNECTIVITY_DIR) --set ingress.parentRefs[0].name=x --set kagent.harness.snapshotLocation=s3://ci-agent-snapshots/agents --set kagent.database.postgres.readWriteConnectionStringSecretRef.name=kagent-db --set substrate.postgres.readWriteConnectionStringSecretRef.name=substrate-db --api-versions cilium.io/v2 --set components.kagent.enabled=true $(SUBSTRATE_ON) --set muster.enabled=true --set networkPolicy.flavor=cilium --set kagent.namespaceOverride=kagent >$(VERIFY_TMP)/vate-auto.out 2>&1 || { cat $(VERIFY_TMP)/vate-auto.out; exit 1; }
	@if $(PICK) $(VERIFY_TMP)/vate-auto.out CiliumNetworkPolicy $(ATE_EGRESS) | grep -q 'OTLP gateway'; then echo "FAIL: auto rendered the rule without the observability platform"; exit 1; else echo "ok: auto off"; fi
	@echo "--> one signal on is enough"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(ATE_OTLP) --set kagent.otel.traces.enabled=false 2>/dev/null | $(PICK) /dev/stdin CiliumNetworkPolicy $(ATE_EGRESS) | grep -A7 'exporters send to (' | grep -q 'port: "4317"' || { echo "FAIL: logging alone renders no rule"; exit 1; }
	@echo "--> kubernetes flavour: the egress gateway's NetworkPolicy reaches the OTLP gateway (giantswarm/agent-platform#1268), no cilium object"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(ATE_OTLP) --set networkPolicy.flavor=kubernetes >$(VERIFY_TMP)/vate-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vate-k8s.out; exit 1; }
	@if grep -q 'cilium.io' $(VERIFY_TMP)/vate-k8s.out; then echo "FAIL: the kubernetes flavour renders a cilium object"; exit 1; fi
	@$(PICK) $(VERIFY_TMP)/vate-k8s.out NetworkPolicy substrate-atenet-egress-egress | grep -A8 'exporters send to (' | grep -q 'port: 4317' || { echo "FAIL: the kubernetes flavour's egress gateway policy does not reach the OTLP gateway"; exit 1; }
	@echo "--> the meta chart's Harness env (the actors' side of the same path) is tests/verify-kagent-harness.py"
	@echo "ok: $@"

.PHONY: verify-klausgateway-netpol
verify-klausgateway-netpol: ## Assert klaus-gateway's egress to its stores (#443) and to the API server for its team-review endpoint (#511): the -klausgateway-store-egress policy renders exactly while a store reaches beyond the pod — the platform's Valkey pods on their Service port with klausGateway.routing.store valkey (and the valkey component on; off = an out-of-band Valkey, no rule) and the kube-apiserver with klausGateway.obo.store secret and OBO on — or while klausGateway.reviews.enabled (a TokenReview per POST; the kube-apiserver whatever the link store, the rule rendered once next to the Secret store's) — as DNS + the rules in the cilium flavour and DNS + the pod selector / networkPolicy.kubernetes.apiServerCIDR (Egress only) in the kubernetes one, each rule only with its store, selecting the pod by klausGateway.fullnameOverride; the default shape (memory routing, the bolt link store, reviews off) renders none of it next to the unchanged a2a and OBO policies; none with the Secret store but OBO off, with networkPolicy off, or with the component off.
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@echo "--> default stores (memory routing, bolt links): the a2a and OBO policies, no store policy"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_NETPOL) >$(VERIFY_TMP)/vkg-default.out 2>&1 || { cat $(VERIFY_TMP)/vkg-default.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vkg-default.out CiliumNetworkPolicy agent-platform-connectivity-klausgateway-a2a-egress >/dev/null || { echo "FAIL: the a2a egress policy is gone"; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vkg-default.out CiliumNetworkPolicy agent-platform-connectivity-klausgateway-obo-egress >/dev/null || { echo "FAIL: the OBO egress policy is gone"; exit 1; }
	@if grep -q '$(KG_STORE_POLICY)' $(VERIFY_TMP)/vkg-default.out; then echo "FAIL: the store egress policy renders on the default shape, which never reaches the API"; exit 1; fi
	@for pol in a2a obo; do \
		$(PICK) $(VERIFY_TMP)/vkg-default.out CiliumNetworkPolicy agent-platform-connectivity-klausgateway-$$pol-egress >$(VERIFY_TMP)/vkg-default-$$pol.out; \
		if grep -q 'kube-apiserver' $(VERIFY_TMP)/vkg-default-$$pol.out; then echo "FAIL: the $$pol egress policy names the kube-apiserver entity (the store policy owns that rule)"; exit 1; fi; \
	done
	@echo "--> cilium, the Secret link store: DNS + the kube-apiserver entity, nothing else, one policy"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_NETPOL) --set klausGateway.obo.store=secret >$(VERIFY_TMP)/vkg-secret.out 2>&1 || { cat $(VERIFY_TMP)/vkg-secret.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vkg-secret.out CiliumNetworkPolicy $(KG_STORE_POLICY) >$(VERIFY_TMP)/vkg-secret-cnp.out || { echo "FAIL: no CiliumNetworkPolicy $(KG_STORE_POLICY) with klausGateway.obo.store=secret"; exit 1; }
	@if $(PICK) $(VERIFY_TMP)/vkg-secret.out NetworkPolicy $(KG_STORE_POLICY) >/dev/null 2>&1; then echo "FAIL: the kubernetes-flavour policy renders next to the cilium one"; exit 1; fi
	@[ "$$(grep -c '^  name: $(KG_STORE_POLICY)$$' $(VERIFY_TMP)/vkg-secret.out)" = "1" ] || { echo "FAIL: expected exactly one store egress policy"; grep -c '^  name: $(KG_STORE_POLICY)$$' $(VERIFY_TMP)/vkg-secret.out; exit 1; }
	@grep -q 'app.kubernetes.io/name: "klaus-gateway"' $(VERIFY_TMP)/vkg-secret-cnp.out || { echo "FAIL: the policy does not select the klaus-gateway pod"; exit 1; }
	@grep -q 'toEntities: \["kube-apiserver"\]' $(VERIFY_TMP)/vkg-secret-cnp.out || { echo "FAIL: the cilium policy does not admit egress to the kube-apiserver entity"; exit 1; }
	@grep -q 'k8s-app: kube-dns' $(VERIFY_TMP)/vkg-secret-cnp.out || { echo "FAIL: the cilium policy carries no DNS rule (the siblings do; alone it would leave the pod without names)"; exit 1; }
	@if grep -q 'ingress:\|toFQDNs\|toCIDR\|world\|toServices' $(VERIFY_TMP)/vkg-secret-cnp.out; then echo "FAIL: the cilium policy admits more than DNS and the apiserver"; exit 1; fi
	@echo "--> the Secret store with OBO off: none (the gateway builds no linker, reads no Secret)"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_NETPOL) --set klausGateway.obo.store=secret --set klausGateway.obo.enabled=false >$(VERIFY_TMP)/vkg-obooff.out 2>&1 || { cat $(VERIFY_TMP)/vkg-obooff.out; exit 1; }
	@if grep -q '$(KG_STORE_POLICY)' $(VERIFY_TMP)/vkg-obooff.out; then echo "FAIL: the store egress policy renders for obo.store=secret while OBO is off"; exit 1; fi
	@echo "--> the bolt routing store renders no policy"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_NETPOL) --set klausGateway.routing.store=bolt >$(VERIFY_TMP)/vkg-bolt.out 2>&1 || { cat $(VERIFY_TMP)/vkg-bolt.out; exit 1; }
	@if grep -q '$(KG_STORE_POLICY)' $(VERIFY_TMP)/vkg-bolt.out; then echo "FAIL: the store egress policy renders for the bolt routing store, which is a file"; exit 1; fi
	@echo "--> cilium, the Valkey routing store: the platform's Valkey pods on 6379 in the release namespace, no kube-apiserver"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_NETPOL) --set klausGateway.routing.store=valkey >$(VERIFY_TMP)/vkg-valkey.out 2>&1 || { cat $(VERIFY_TMP)/vkg-valkey.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vkg-valkey.out CiliumNetworkPolicy $(KG_STORE_POLICY) >$(VERIFY_TMP)/vkg-valkey-cnp.out || { echo "FAIL: no CiliumNetworkPolicy $(KG_STORE_POLICY) with klausGateway.routing.store=valkey"; exit 1; }
	@grep -q 'app.kubernetes.io/name: valkey' $(VERIFY_TMP)/vkg-valkey-cnp.out && grep -q 'app.kubernetes.io/instance: valkey' $(VERIFY_TMP)/vkg-valkey-cnp.out || { echo "FAIL: the Valkey rule does not select the valkey pods (the valkey subchart's selector labels)"; cat $(VERIFY_TMP)/vkg-valkey-cnp.out; exit 1; }
	@grep -q 'io.kubernetes.pod.namespace: default' $(VERIFY_TMP)/vkg-valkey-cnp.out || { echo "FAIL: the Valkey rule is not pinned to the release namespace"; exit 1; }
	@grep -q 'port: "6379"' $(VERIFY_TMP)/vkg-valkey-cnp.out || { echo "FAIL: the Valkey rule is not on 6379"; exit 1; }
	@if grep -q 'toEntities: \["kube-apiserver"\]' $(VERIFY_TMP)/vkg-valkey-cnp.out; then echo "FAIL: the Valkey store alone must not open the kube-apiserver"; exit 1; fi
	@echo "--> the Service port follows valkey.valkey.service.port; both stores on = both rules"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_NETPOL) --set klausGateway.routing.store=valkey --set klausGateway.obo.store=secret --set valkey.valkey.service.port=6380 >$(VERIFY_TMP)/vkg-both.out 2>&1 || { cat $(VERIFY_TMP)/vkg-both.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vkg-both.out CiliumNetworkPolicy $(KG_STORE_POLICY) >$(VERIFY_TMP)/vkg-both-cnp.out || { echo "FAIL: no store policy with both stores on"; exit 1; }
	@grep -q 'port: "6380"' $(VERIFY_TMP)/vkg-both-cnp.out || { echo "FAIL: the Valkey rule does not follow valkey.valkey.service.port"; grep port: $(VERIFY_TMP)/vkg-both-cnp.out; exit 1; }
	@grep -q 'toEntities: \["kube-apiserver"\]' $(VERIFY_TMP)/vkg-both-cnp.out || { echo "FAIL: the Secret store's kube-apiserver rule is missing next to the Valkey rule"; exit 1; }
	@[ "$$(grep -c '^  name: $(KG_STORE_POLICY)$$' $(VERIFY_TMP)/vkg-both.out)" = "1" ] || { echo "FAIL: expected exactly one store egress policy with both stores on"; exit 1; }
	@echo "--> the Valkey store with the valkey component off (an out-of-band Valkey): no rule, no policy"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_NETPOL) --set klausGateway.routing.store=valkey --set components.valkey.enabled=false >$(VERIFY_TMP)/vkg-valkey-off.out 2>&1 || { cat $(VERIFY_TMP)/vkg-valkey-off.out; exit 1; }
	@if grep -q '$(KG_STORE_POLICY)' $(VERIFY_TMP)/vkg-valkey-off.out; then echo "FAIL: the store egress policy renders for an out-of-band Valkey (the component off) — nothing in this namespace to select"; exit 1; fi
	@echo "--> kubernetes flavour, the Valkey store: a pod selector on the valkey labels, 6379, no CIDR"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_NETPOL) --set klausGateway.routing.store=valkey --set networkPolicy.flavor=kubernetes --set networkPolicy.kubernetes.apiServerCIDR=10.9.0.1/32 >$(VERIFY_TMP)/vkg-k8s-valkey.out 2>&1 || { cat $(VERIFY_TMP)/vkg-k8s-valkey.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vkg-k8s-valkey.out NetworkPolicy $(KG_STORE_POLICY) >$(VERIFY_TMP)/vkg-k8s-valkey-np.out || { echo "FAIL: no NetworkPolicy $(KG_STORE_POLICY) for the Valkey store in the kubernetes flavour"; exit 1; }
	@grep -q 'app.kubernetes.io/instance: valkey' $(VERIFY_TMP)/vkg-k8s-valkey-np.out && grep -q 'port: 6379' $(VERIFY_TMP)/vkg-k8s-valkey-np.out || { echo "FAIL: the kubernetes-flavour Valkey rule does not select the valkey pods on 6379"; cat $(VERIFY_TMP)/vkg-k8s-valkey-np.out; exit 1; }
	@if grep -q 'cidr:' $(VERIFY_TMP)/vkg-k8s-valkey-np.out; then echo "FAIL: the Valkey store alone must not open the apiserver CIDR"; exit 1; fi
	@echo "--> kubernetes flavour: a NetworkPolicy, Egress only, networkPolicy.kubernetes.apiServerCIDR + DNS"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_NETPOL) --set klausGateway.obo.store=secret --set networkPolicy.flavor=kubernetes --set networkPolicy.kubernetes.apiServerCIDR=10.9.0.1/32 >$(VERIFY_TMP)/vkg-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vkg-k8s.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vkg-k8s.out NetworkPolicy $(KG_STORE_POLICY) >$(VERIFY_TMP)/vkg-k8s-np.out || { echo "FAIL: no NetworkPolicy $(KG_STORE_POLICY) in the kubernetes flavour"; exit 1; }
	@if $(PICK) $(VERIFY_TMP)/vkg-k8s.out CiliumNetworkPolicy $(KG_STORE_POLICY) >/dev/null 2>&1; then echo "FAIL: the cilium policy renders in the kubernetes flavour"; exit 1; fi
	@grep -q 'policyTypes: \[Egress\]' $(VERIFY_TMP)/vkg-k8s-np.out || { echo "FAIL: the NetworkPolicy is not Egress only"; exit 1; }
	@grep -q 'cidr: "10.9.0.1/32"' $(VERIFY_TMP)/vkg-k8s-np.out || { echo "FAIL: the NetworkPolicy does not use networkPolicy.kubernetes.apiServerCIDR"; grep cidr $(VERIFY_TMP)/vkg-k8s-np.out; exit 1; }
	@grep -q 'values: \[kube-dns, coredns, k8s-dns-node-cache\]' $(VERIFY_TMP)/vkg-k8s-np.out || { echo "FAIL: the NetworkPolicy carries no DNS rule"; exit 1; }
	@echo "--> cilium, the team-review endpoint on the bolt link store (#511): DNS + the kube-apiserver entity, one policy, no Valkey rule"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_NETPOL) --set klausGateway.reviews.enabled=true --set klausGateway.obo.storePath=/var/lib/klaus-gateway/obo/links.bolt >$(VERIFY_TMP)/vkg-reviews.out 2>&1 || { cat $(VERIFY_TMP)/vkg-reviews.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vkg-reviews.out CiliumNetworkPolicy $(KG_STORE_POLICY) >$(VERIFY_TMP)/vkg-reviews-cnp.out || { echo "FAIL: no CiliumNetworkPolicy $(KG_STORE_POLICY) with klausGateway.reviews.enabled=true on the bolt store (every TokenReview would time out, the endpoint answer 503)"; exit 1; }
	@[ "$$(grep -c '^  name: $(KG_STORE_POLICY)$$' $(VERIFY_TMP)/vkg-reviews.out)" = "1" ] || { echo "FAIL: expected exactly one store egress policy with reviews on"; exit 1; }
	@grep -q 'app.kubernetes.io/name: "klaus-gateway"' $(VERIFY_TMP)/vkg-reviews-cnp.out || { echo "FAIL: the reviews policy does not select the klaus-gateway pod"; exit 1; }
	@grep -q 'toEntities: \["kube-apiserver"\]' $(VERIFY_TMP)/vkg-reviews-cnp.out || { echo "FAIL: the cilium policy does not admit egress to the kube-apiserver entity with reviews on"; cat $(VERIFY_TMP)/vkg-reviews-cnp.out; exit 1; }
	@grep -q 'k8s-app: kube-dns' $(VERIFY_TMP)/vkg-reviews-cnp.out || { echo "FAIL: the reviews policy carries no DNS rule"; exit 1; }
	@if grep -q 'ingress:\|toFQDNs\|toCIDR\|world\|toServices\|app.kubernetes.io/name: valkey' $(VERIFY_TMP)/vkg-reviews-cnp.out; then echo "FAIL: the reviews policy admits more than DNS and the apiserver"; cat $(VERIFY_TMP)/vkg-reviews-cnp.out; exit 1; fi
	@echo "--> reviews on next to the Secret link store: the kube-apiserver rule renders once"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_NETPOL) --set klausGateway.reviews.enabled=true --set klausGateway.obo.store=secret >$(VERIFY_TMP)/vkg-reviews-secret.out 2>&1 || { cat $(VERIFY_TMP)/vkg-reviews-secret.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vkg-reviews-secret.out CiliumNetworkPolicy $(KG_STORE_POLICY) >$(VERIFY_TMP)/vkg-reviews-secret-cnp.out || { echo "FAIL: no store policy with reviews on and the Secret store"; exit 1; }
	@[ "$$(grep -c 'toEntities: \["kube-apiserver"\]' $(VERIFY_TMP)/vkg-reviews-secret-cnp.out)" = "1" ] || { echo "FAIL: expected exactly one kube-apiserver rule with reviews on and the Secret store"; grep -c kube-apiserver $(VERIFY_TMP)/vkg-reviews-secret-cnp.out; exit 1; }
	@echo "--> reviews off (the chart default, the key declared): the bolt store renders no policy"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_NETPOL) --set klausGateway.reviews.enabled=false --set klausGateway.obo.storePath=/var/lib/klaus-gateway/obo/links.bolt >$(VERIFY_TMP)/vkg-reviews-off.out 2>&1 || { cat $(VERIFY_TMP)/vkg-reviews-off.out; exit 1; }
	@if grep -q '$(KG_STORE_POLICY)' $(VERIFY_TMP)/vkg-reviews-off.out; then echo "FAIL: the store egress policy renders with reviews off on the bolt store"; exit 1; fi
	@echo "--> kubernetes flavour, reviews on: a NetworkPolicy, Egress only, networkPolicy.kubernetes.apiServerCIDR + DNS"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_NETPOL) --set klausGateway.reviews.enabled=true --set networkPolicy.flavor=kubernetes --set networkPolicy.kubernetes.apiServerCIDR=10.9.0.1/32 >$(VERIFY_TMP)/vkg-k8s-reviews.out 2>&1 || { cat $(VERIFY_TMP)/vkg-k8s-reviews.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vkg-k8s-reviews.out NetworkPolicy $(KG_STORE_POLICY) >$(VERIFY_TMP)/vkg-k8s-reviews-np.out || { echo "FAIL: no NetworkPolicy $(KG_STORE_POLICY) with reviews on in the kubernetes flavour"; exit 1; }
	@grep -q 'policyTypes: \[Egress\]' $(VERIFY_TMP)/vkg-k8s-reviews-np.out || { echo "FAIL: the reviews NetworkPolicy is not Egress only"; exit 1; }
	@grep -q 'cidr: "10.9.0.1/32"' $(VERIFY_TMP)/vkg-k8s-reviews-np.out || { echo "FAIL: the reviews NetworkPolicy does not use networkPolicy.kubernetes.apiServerCIDR"; grep cidr $(VERIFY_TMP)/vkg-k8s-reviews-np.out; exit 1; }
	@grep -q 'values: \[kube-dns, coredns, k8s-dns-node-cache\]' $(VERIFY_TMP)/vkg-k8s-reviews-np.out || { echo "FAIL: the reviews NetworkPolicy carries no DNS rule"; exit 1; }
	@echo "--> the selector follows klausGateway.fullnameOverride"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_NETPOL) --set klausGateway.obo.store=secret --set klausGateway.fullnameOverride=kg-renamed >$(VERIFY_TMP)/vkg-renamed.out 2>&1 || { cat $(VERIFY_TMP)/vkg-renamed.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vkg-renamed.out CiliumNetworkPolicy $(KG_STORE_POLICY) | grep -q 'app.kubernetes.io/name: "kg-renamed"' || { echo "FAIL: the store egress policy does not select the renamed pod"; exit 1; }
	@if grep -q 'app.kubernetes.io/name: "klaus-gateway"' $(VERIFY_TMP)/vkg-renamed.out; then echo "FAIL: a klaus-gateway policy still selects the default name after fullnameOverride"; grep -n 'app.kubernetes.io/name: "klaus-gateway"' $(VERIFY_TMP)/vkg-renamed.out; exit 1; fi
	@echo "--> networkPolicy off: none; component off: none"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_NETPOL) --set klausGateway.obo.store=secret --set networkPolicy.enabled=false >$(VERIFY_TMP)/vkg-npoff.out 2>&1 || { cat $(VERIFY_TMP)/vkg-npoff.out; exit 1; }
	@if grep -q 'klausgateway-.*-egress' $(VERIFY_TMP)/vkg-npoff.out; then echo "FAIL: a klaus-gateway egress policy renders with networkPolicy.enabled=false"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_NETPOL) --set klausGateway.obo.store=secret --set components.klaus-gateway.enabled=false >$(VERIFY_TMP)/vkg-off.out 2>&1 || { cat $(VERIFY_TMP)/vkg-off.out; exit 1; }
	@if grep -q 'klausgateway' $(VERIFY_TMP)/vkg-off.out; then echo "FAIL: klaus-gateway wiring renders with the component off"; grep -n klausgateway $(VERIFY_TMP)/vkg-off.out | head; exit 1; fi
	@echo "ok: $@"

.PHONY: verify-klausgateway-otlp
verify-klausgateway-otlp: ## Assert klaus-gateway's trace export (giantswarm/klaus-gateway#263) and monitor: the meta chart's klausGateway.serviceMonitor.enabled auto resolves to a boolean the chart takes (true with monitors served, false without) and the ServiceMonitor carries the tenant label; the meta chart defaults klausGateway.observability to the platform's OTLP gateway with the tenant header and forwards endpoint + headers (never the enabled knob) to the klaus-gateway release; enabled auto follows the monitors (off = an empty endpoint, no headers), an explicit true keeps the endpoint without monitors, false empties it with them; the connectivity chart renders -klausgateway-otlp-egress exactly while the endpoint is set — DNS + the endpoint's namespace on its port in the cilium flavour (the cluster entity for a host that is not an in-cluster Service), a namespaceSelector on the port in the kubernetes one — selecting the pod by klausGateway.fullnameOverride; none with networkPolicy off or the component off; the kagent controller's OTLP rule is unchanged by the shared helper.
	@echo "====> $@ ($(CHART_DIR) + $(CONNECTIVITY_DIR))"
	@echo "--> meta chart, defaults: the klaus-gateway release carries the OTLP gateway and the tenant header, not the knob"
	@$(HELM) template t $(CHART_DIR) $(VM) --set components.klaus-gateway.enabled=true --set components.agentgateway.enabled=true >$(VERIFY_TMP)/vko-default.out 2>&1 || { cat $(VERIFY_TMP)/vko-default.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vko-default.out HelmRelease klaus-gateway >$(VERIFY_TMP)/vko-default-hr.out || { echo "FAIL: no klaus-gateway HelmRelease"; exit 1; }
	@grep -q '^      otlpEndpoint: http://otlp-gateway.kube-system.svc:4317$$' $(VERIFY_TMP)/vko-default-hr.out || { echo "FAIL: the klaus-gateway release does not carry the OTLP gateway endpoint by default"; grep -n otlp $(VERIFY_TMP)/vko-default-hr.out; exit 1; }
	@grep -q '^        X-Scope-OrgID: giantswarm$$' $(VERIFY_TMP)/vko-default-hr.out || { echo "FAIL: the klaus-gateway release does not carry the tenant header"; grep -n -A3 otlpHeaders $(VERIFY_TMP)/vko-default-hr.out; exit 1; }
	@if awk '/^    observability:$$/,/^    [a-z]/' $(VERIFY_TMP)/vko-default-hr.out | grep -q '^      enabled:'; then echo "FAIL: klausGateway.observability.enabled reached the klaus-gateway release (its schema refuses it)"; exit 1; fi
	@grep -A3 '^    serviceMonitor:$$' $(VERIFY_TMP)/vko-default-hr.out | grep -q '^      enabled: true$$' || { echo "FAIL: klausGateway.serviceMonitor.enabled did not resolve to true with monitors served (the chart takes a boolean; a literal auto fails its schema)"; grep -n -A4 '^    serviceMonitor:' $(VERIFY_TMP)/vko-default-hr.out; exit 1; }
	@grep -A3 '^    serviceMonitor:$$' $(VERIFY_TMP)/vko-default-hr.out | grep -q '^        observability.giantswarm.io/tenant: giantswarm$$' || { echo "FAIL: the klaus-gateway ServiceMonitor carries no tenant label; Mimir routes its scrape to no tenant"; grep -n -A4 '^    serviceMonitor:' $(VERIFY_TMP)/vko-default-hr.out; exit 1; }
	@echo "ok: endpoint + header forwarded, the knob held back"
	@echo "--> monitors off (auto resolves off): an empty endpoint and no headers"
	@$(HELM) template t $(CHART_DIR) $(VM) --set components.klaus-gateway.enabled=true --set components.agentgateway.enabled=true --set global.observability.metrics.serviceMonitor.enabled=false >$(VERIFY_TMP)/vko-off.out 2>&1 || { cat $(VERIFY_TMP)/vko-off.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vko-off.out HelmRelease klaus-gateway >$(VERIFY_TMP)/vko-off-hr.out
	@grep -q '^      otlpEndpoint: ""$$' $(VERIFY_TMP)/vko-off-hr.out || { echo "FAIL: with the monitors off the klaus-gateway release still names an OTLP endpoint"; grep -n otlp $(VERIFY_TMP)/vko-off-hr.out; exit 1; }
	@if grep -q 'X-Scope-OrgID' $(VERIFY_TMP)/vko-off-hr.out; then echo "FAIL: with the monitors off the klaus-gateway release still carries the tenant header"; exit 1; fi
	@grep -A3 '^    serviceMonitor:$$' $(VERIFY_TMP)/vko-off-hr.out | grep -q '^      enabled: false$$' || { echo "FAIL: with the monitors off klausGateway.serviceMonitor.enabled did not resolve to false; the release would render a ServiceMonitor against a missing CRD"; exit 1; }
	@echo "ok: monitors off -> no export"
	@echo "--> explicit true keeps the endpoint without monitors; explicit false empties it with them"
	@$(HELM) template t $(CHART_DIR) $(VM) --set components.klaus-gateway.enabled=true --set components.agentgateway.enabled=true --set global.observability.metrics.serviceMonitor.enabled=false --set klausGateway.observability.enabled=true >$(VERIFY_TMP)/vko-force.out 2>&1 || { cat $(VERIFY_TMP)/vko-force.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vko-force.out HelmRelease klaus-gateway | grep -q '^      otlpEndpoint: http://otlp-gateway.kube-system.svc:4317$$' || { echo "FAIL: klausGateway.observability.enabled=true does not keep the endpoint without monitors"; exit 1; }
	@$(HELM) template t $(CHART_DIR) $(VM) --set components.klaus-gateway.enabled=true --set components.agentgateway.enabled=true --set klausGateway.observability.enabled=false >$(VERIFY_TMP)/vko-false.out 2>&1 || { cat $(VERIFY_TMP)/vko-false.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vko-false.out HelmRelease klaus-gateway | grep -q '^      otlpEndpoint: ""$$' || { echo "FAIL: klausGateway.observability.enabled=false does not empty the endpoint"; exit 1; }
	@echo "ok: the explicit values win"
	@echo "--> connectivity, cilium: the OTLP egress policy renders with an endpoint, selects the pod, admits DNS + the endpoint's namespace on its port"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_NETPOL) --set klausGateway.observability.otlpEndpoint=http://otlp-gateway.kube-system.svc:4317 >$(VERIFY_TMP)/vko-cnp.out 2>&1 || { cat $(VERIFY_TMP)/vko-cnp.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vko-cnp.out CiliumNetworkPolicy $(KG_OTLP_POLICY) >$(VERIFY_TMP)/vko-cnp-pol.out || { echo "FAIL: no CiliumNetworkPolicy $(KG_OTLP_POLICY) with an OTLP endpoint"; exit 1; }
	@grep -q 'app.kubernetes.io/name: "klaus-gateway"' $(VERIFY_TMP)/vko-cnp-pol.out || { echo "FAIL: the OTLP policy does not select the klaus-gateway pod"; exit 1; }
	@grep -q 'io.kubernetes.pod.namespace: kube-system' $(VERIFY_TMP)/vko-cnp-pol.out || { echo "FAIL: the OTLP policy does not select the endpoint's namespace"; cat $(VERIFY_TMP)/vko-cnp-pol.out; exit 1; }
	@grep -q 'port: "4317"' $(VERIFY_TMP)/vko-cnp-pol.out || { echo "FAIL: the OTLP policy is not on 4317"; exit 1; }
	@grep -q 'k8s-app: kube-dns' $(VERIFY_TMP)/vko-cnp-pol.out || { echo "FAIL: the OTLP policy carries no DNS rule"; exit 1; }
	@if grep -q 'world\|kube-apiserver\|toCIDR' $(VERIFY_TMP)/vko-cnp-pol.out; then echo "FAIL: the OTLP policy admits more than DNS and the collector"; exit 1; fi
	@echo "ok: cilium OTLP policy"
	@echo "--> a collector that is not an in-cluster Service: the cluster entity on the endpoint's port (443 for an https URL without one)"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_NETPOL) --set klausGateway.observability.otlpEndpoint=https://collector.example.com >$(VERIFY_TMP)/vko-ext.out 2>&1 || { cat $(VERIFY_TMP)/vko-ext.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vko-ext.out CiliumNetworkPolicy $(KG_OTLP_POLICY) >$(VERIFY_TMP)/vko-ext-pol.out || { echo "FAIL: no OTLP policy for an external collector"; exit 1; }
	@grep -q 'toEntities:' $(VERIFY_TMP)/vko-ext-pol.out && grep -q '^        - cluster$$' $(VERIFY_TMP)/vko-ext-pol.out || { echo "FAIL: an external collector does not fall back to the cluster entity"; cat $(VERIFY_TMP)/vko-ext-pol.out; exit 1; }
	@grep -q 'port: "443"' $(VERIFY_TMP)/vko-ext-pol.out || { echo "FAIL: an https collector without a port is not on 443"; exit 1; }
	@echo "ok: external collector -> cluster entity on 443"
	@echo "--> kubernetes flavour: a NetworkPolicy, Egress only, the endpoint's namespace on the port + DNS"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_NETPOL) --set klausGateway.observability.otlpEndpoint=http://otlp-gateway.kube-system.svc:4317 --set networkPolicy.flavor=kubernetes --set networkPolicy.kubernetes.apiServerCIDR=10.9.0.1/32 >$(VERIFY_TMP)/vko-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vko-k8s.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vko-k8s.out NetworkPolicy $(KG_OTLP_POLICY) >$(VERIFY_TMP)/vko-k8s-pol.out || { echo "FAIL: no NetworkPolicy $(KG_OTLP_POLICY) in the kubernetes flavour"; exit 1; }
	@if $(PICK) $(VERIFY_TMP)/vko-k8s.out CiliumNetworkPolicy $(KG_OTLP_POLICY) >/dev/null 2>&1; then echo "FAIL: the cilium OTLP policy renders in the kubernetes flavour"; exit 1; fi
	@grep -q 'policyTypes: \[Egress\]' $(VERIFY_TMP)/vko-k8s-pol.out || { echo "FAIL: the NetworkPolicy is not Egress only"; exit 1; }
	@grep -q 'kubernetes.io/metadata.name: kube-system' $(VERIFY_TMP)/vko-k8s-pol.out || { echo "FAIL: the NetworkPolicy does not select the endpoint's namespace"; cat $(VERIFY_TMP)/vko-k8s-pol.out; exit 1; }
	@grep -q 'port: 4317' $(VERIFY_TMP)/vko-k8s-pol.out || { echo "FAIL: the NetworkPolicy is not on 4317"; exit 1; }
	@echo "ok: kubernetes OTLP policy"
	@echo "--> the selector follows klausGateway.fullnameOverride; no endpoint, networkPolicy off, component off: none"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_NETPOL) --set klausGateway.observability.otlpEndpoint=http://otlp-gateway.kube-system.svc:4317 --set klausGateway.fullnameOverride=kg-renamed 2>/dev/null | $(PICK) /dev/stdin CiliumNetworkPolicy $(KG_OTLP_POLICY) | grep -q 'app.kubernetes.io/name: "kg-renamed"' || { echo "FAIL: the OTLP policy does not select the renamed pod"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_NETPOL) >$(VERIFY_TMP)/vko-none.out 2>&1 || { cat $(VERIFY_TMP)/vko-none.out; exit 1; }
	@if grep -q '$(KG_OTLP_POLICY)' $(VERIFY_TMP)/vko-none.out; then echo "FAIL: the OTLP policy renders without an endpoint (the connectivity chart's own default is empty)"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_NETPOL) --set klausGateway.observability.otlpEndpoint=http://otlp-gateway.kube-system.svc:4317 --set networkPolicy.enabled=false 2>/dev/null | grep -q '$(KG_OTLP_POLICY)' && { echo "FAIL: the OTLP policy renders with networkPolicy.enabled=false"; exit 1; } || true
	@$(HELM) template t $(CONNECTIVITY_DIR) $(KG_NETPOL) --set klausGateway.observability.otlpEndpoint=http://otlp-gateway.kube-system.svc:4317 --set components.klaus-gateway.enabled=false 2>/dev/null | grep -q '$(KG_OTLP_POLICY)' && { echo "FAIL: the OTLP policy renders with the component off"; exit 1; } || true
	@echo "ok: guards"
	@echo "--> the kagent controller's OTLP rule is unchanged by the shared helper"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.kagent.enabled=true --set kagent.otel.traces.enabled=true --set kagent.otel.logs.enabled=true >$(VERIFY_TMP)/vko-kagent.out 2>&1 || { cat $(VERIFY_TMP)/vko-kagent.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vko-kagent.out CiliumNetworkPolicy agent-platform-connectivity-kagent-controller-egress >$(VERIFY_TMP)/vko-kagent-pol.out || { echo "FAIL: no kagent controller egress policy"; exit 1; }
	@grep -q "The OTLP gateway kagent's exporters send to (http://otlp-gateway.kube-system.svc:4317)" $(VERIFY_TMP)/vko-kagent-pol.out || { echo "FAIL: the kagent controller's OTLP rule lost its comment"; grep -n -B1 -A6 "OTLP" $(VERIFY_TMP)/vko-kagent-pol.out; exit 1; }
	@grep -c "The OTLP gateway kagent's exporters send to" $(VERIFY_TMP)/vko-kagent-pol.out | grep -qx 1 || { echo "FAIL: expected exactly one OTLP rule on the kagent controller (tracing and logging share the destination)"; grep -c "The OTLP gateway" $(VERIFY_TMP)/vko-kagent-pol.out; exit 1; }
	@grep -q 'port: "4317"' $(VERIFY_TMP)/vko-kagent-pol.out || { echo "FAIL: the kagent controller's OTLP rule lost its port"; exit 1; }
	@echo "ok: $@"

MUSTER_OTLP_POLICY := muster-otlp-egress
MUSTER_OTLP_EP := http://otlp-gateway.kube-system.svc:4317

.PHONY: verify-muster-otlp
verify-muster-otlp: ## Assert muster's OTLP egress (giantswarm/giantswarm#36711): the meta chart forwards muster.muster.observability.otel.endpoint to the connectivity release; the connectivity chart renders -muster-otlp-egress exactly while it is set, selecting muster by name — DNS + the endpoint's namespace on its port in the cilium flavour, a namespaceSelector on the port in the kubernetes one; none with networkPolicy off or the component off.
	@echo "====> $@ ($(CHART_DIR) + $(CONNECTIVITY_DIR))"
	@$(HELM) template t $(CHART_DIR) $(VM) >$(VERIFY_TMP)/vmo-meta.out 2>&1 || { cat $(VERIFY_TMP)/vmo-meta.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vmo-meta.out HelmRelease agent-platform-connectivity >$(VERIFY_TMP)/vmo-meta-hr.out || { echo "FAIL: no connectivity HelmRelease"; exit 1; }
	@test "$$(awk '/^    [^ ]/ { a = ($$0 == "    muster:"); b = c = d = 0; next } a && /^      [^ ]/ { b = ($$0 == "      muster:"); c = d = 0; next } b && /^        [^ ]/ { c = ($$0 == "        observability:"); d = 0; next } c && /^          [^ ]/ { d = ($$0 == "          otel:"); next } d && /^            endpoint: / { sub(/^            endpoint: /, ""); print; exit }' $(VERIFY_TMP)/vmo-meta-hr.out)" = "$(MUSTER_OTLP_EP)" || { echo "FAIL: the connectivity release does not receive muster.muster.observability.otel.endpoint"; exit 1; }
	@echo "ok: endpoint forwarded"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set muster.muster.observability.otel.endpoint=$(MUSTER_OTLP_EP) >$(VERIFY_TMP)/vmo-cnp.out 2>&1 || { cat $(VERIFY_TMP)/vmo-cnp.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vmo-cnp.out CiliumNetworkPolicy $(MUSTER_OTLP_POLICY) >$(VERIFY_TMP)/vmo-cnp-pol.out || { echo "FAIL: no CiliumNetworkPolicy $(MUSTER_OTLP_POLICY) with an OTLP endpoint"; exit 1; }
	@grep -q 'app.kubernetes.io/name: muster$$' $(VERIFY_TMP)/vmo-cnp-pol.out || { echo "FAIL: the OTLP policy does not select muster"; exit 1; }
	@grep -q 'io.kubernetes.pod.namespace: kube-system$$' $(VERIFY_TMP)/vmo-cnp-pol.out || { echo "FAIL: the OTLP policy does not select the endpoint's namespace"; cat $(VERIFY_TMP)/vmo-cnp-pol.out; exit 1; }
	@grep -q 'port: "4317"' $(VERIFY_TMP)/vmo-cnp-pol.out || { echo "FAIL: the OTLP policy is not on 4317"; exit 1; }
	@grep -q 'k8s-app: kube-dns' $(VERIFY_TMP)/vmo-cnp-pol.out || { echo "FAIL: the OTLP policy carries no DNS rule"; exit 1; }
	@if grep -q 'world\|kube-apiserver\|toCIDR' $(VERIFY_TMP)/vmo-cnp-pol.out; then echo "FAIL: the OTLP policy admits more than DNS and the collector"; exit 1; fi
	@echo "ok: cilium OTLP policy"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set muster.muster.observability.otel.endpoint=$(MUSTER_OTLP_EP) --set networkPolicy.flavor=kubernetes --set networkPolicy.kubernetes.apiServerCIDR=10.9.0.1/32 >$(VERIFY_TMP)/vmo-k8s.out 2>&1 || { cat $(VERIFY_TMP)/vmo-k8s.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vmo-k8s.out NetworkPolicy $(MUSTER_OTLP_POLICY) >$(VERIFY_TMP)/vmo-k8s-pol.out || { echo "FAIL: no NetworkPolicy $(MUSTER_OTLP_POLICY) in the kubernetes flavour"; exit 1; }
	@grep -q 'kubernetes.io/metadata.name: kube-system' $(VERIFY_TMP)/vmo-k8s-pol.out && grep -q 'port: 4317' $(VERIFY_TMP)/vmo-k8s-pol.out || { echo "FAIL: the NetworkPolicy does not select the endpoint's namespace on 4317"; cat $(VERIFY_TMP)/vmo-k8s-pol.out; exit 1; }
	@echo "ok: kubernetes OTLP policy"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) >$(VERIFY_TMP)/vmo-none.out 2>&1 || { cat $(VERIFY_TMP)/vmo-none.out; exit 1; }
	@if grep -q 'name: $(MUSTER_OTLP_POLICY)$$' $(VERIFY_TMP)/vmo-none.out; then echo "FAIL: the OTLP policy renders without an endpoint"; exit 1; fi
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set muster.muster.observability.otel.endpoint=$(MUSTER_OTLP_EP) --set networkPolicy.enabled=false 2>/dev/null | grep -q 'name: $(MUSTER_OTLP_POLICY)$$' && { echo "FAIL: the OTLP policy renders with networkPolicy.enabled=false"; exit 1; } || true
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set muster.muster.observability.otel.endpoint=$(MUSTER_OTLP_EP) --set components.muster.enabled=false 2>/dev/null | grep -q 'name: $(MUSTER_OTLP_POLICY)$$' && { echo "FAIL: the OTLP policy renders with the component off"; exit 1; } || true
	@echo "ok: $@"

SUBSTRATE_OTLP_EXPORTERS := substrate-ate-api-server substrate-ate-controller substrate-atelet substrate-atenet-router
SUBSTRATE_OTLP_VM := $(VM) --set components.substrate.enabled=true --set substrate.otel.endpoint=$(MUSTER_OTLP_EP)

.PHONY: verify-substrate-otlp
verify-substrate-otlp: ## Assert Substrate's OTLP export reaches a tenant (giantswarm/giantswarm#36711): the meta chart forwards substrate.otel.endpoint to the connectivity release, substrate.otel.metrics.enabled false (metrics are scraped, not pushed) and substrate.podLabels (the observability.giantswarm.io/tenant label otlp-gateway routes a headerless export by) to the substrate release; the connectivity chart's policies of the four exporters (ate-api-server, ate-controller, atelet, atenet-router) each open the endpoint's namespace on its port, no cluster-wide 4317 rule remains, a signal's own endpoint adds its destination and a disabled signal's does not, an endpoint that is not an in-cluster Service is the cluster entity on its port, and no endpoint opens nothing.
	@echo "====> $@ ($(CHART_DIR) + $(CONNECTIVITY_DIR))"
	@$(HELM) template t $(CHART_DIR) $(VM) $(SUBSTRATE_ON) >$(VERIFY_TMP)/vso-meta.out 2>&1 || { cat $(VERIFY_TMP)/vso-meta.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vso-meta.out HelmRelease substrate | grep -A1 '^    podLabels:$$' | grep -q '^      observability.giantswarm.io/tenant: giantswarm$$' || { echo "FAIL: the substrate release does not receive the tenant pod label"; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vso-meta.out HelmRelease agent-platform-connectivity | grep -A1 '^      otel:$$' | grep -q '^        endpoint: $(MUSTER_OTLP_EP)$$' || { echo "FAIL: the connectivity release does not receive substrate.otel.endpoint"; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vso-meta.out HelmRelease substrate | grep -A3 '^    otel:$$' | grep -A1 '^      metrics:$$' | grep -q '^        enabled: false$$' || { echo "FAIL: the substrate release pushes its metrics over OTLP as well; the PodMonitors scrape them, so every series would reach Mimir twice"; exit 1; }
	@echo "ok: meta chart forwards the endpoint and the tenant label, metrics stay on the scrape path"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(SUBSTRATE_OTLP_VM) >$(VERIFY_TMP)/vso.out 2>&1 || { cat $(VERIFY_TMP)/vso.out; exit 1; }
	@for p in $(SUBSTRATE_OTLP_EXPORTERS); do \
		$(PICK) $(VERIFY_TMP)/vso.out CiliumNetworkPolicy $$p >$(VERIFY_TMP)/vso-pol.out || { echo "FAIL: no CiliumNetworkPolicy $$p"; exit 1; }; \
		grep -B1 -A4 '^        - matchLabels:$$' $(VERIFY_TMP)/vso-pol.out | grep -A4 'io.kubernetes.pod.namespace: kube-system$$' | grep -q 'port: "4317"' || { echo "FAIL: $$p does not open kube-system:4317"; cat $(VERIFY_TMP)/vso-pol.out; exit 1; }; \
		if grep -B6 'port: "4317"' $(VERIFY_TMP)/vso-pol.out | grep -q -- '- cluster$$'; then echo "FAIL: $$p still opens 4317 to the whole cluster"; exit 1; fi; \
	done
	@if $(PICK) $(VERIFY_TMP)/vso.out CiliumNetworkPolicy substrate-atenet-egress | grep -q 'port: "4317"'; then echo "FAIL: atenet-egress exports nothing of its own, yet opens 4317 with kagent off"; exit 1; fi
	@echo "ok: the four exporters open the endpoint"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(SUBSTRATE_OTLP_VM) --set substrate.otel.traces.endpoint=http://tempo-gw.tracing.svc:4317 >$(VERIFY_TMP)/vso-sig.out 2>&1 || { cat $(VERIFY_TMP)/vso-sig.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vso-sig.out CiliumNetworkPolicy substrate-atelet | grep -q 'io.kubernetes.pod.namespace: tracing$$' || { echo "FAIL: a signal's own endpoint does not add its destination"; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vso-sig.out CiliumNetworkPolicy substrate-atelet | grep -q 'io.kubernetes.pod.namespace: kube-system$$' || { echo "FAIL: the other signals' shared endpoint is gone"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(SUBSTRATE_OTLP_VM) --set substrate.otel.traces.endpoint=http://tempo-gw.tracing.svc:4317 --set substrate.otel.traces.enabled=false >$(VERIFY_TMP)/vso-off.out 2>&1 || { cat $(VERIFY_TMP)/vso-off.out; exit 1; }
	@if $(PICK) $(VERIFY_TMP)/vso-off.out CiliumNetworkPolicy substrate-atelet | grep -q 'io.kubernetes.pod.namespace: tracing$$'; then echo "FAIL: a disabled signal's endpoint is opened"; exit 1; fi
	@echo "ok: per-signal endpoints"
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.substrate.enabled=true --set substrate.otel.endpoint=https://collector.example.com >$(VERIFY_TMP)/vso-ext.out 2>&1 || { cat $(VERIFY_TMP)/vso-ext.out; exit 1; }
	@$(PICK) $(VERIFY_TMP)/vso-ext.out CiliumNetworkPolicy substrate-ate-controller | grep -A4 -- '- cluster$$' | grep -q 'port: "443"' || { echo "FAIL: an external collector is not the cluster entity on 443"; exit 1; }
	@$(HELM) template t $(CONNECTIVITY_DIR) $(VM) --set components.substrate.enabled=true >$(VERIFY_TMP)/vso-none.out 2>&1 || { cat $(VERIFY_TMP)/vso-none.out; exit 1; }
	@for p in $(SUBSTRATE_OTLP_EXPORTERS); do \
		if $(PICK) $(VERIFY_TMP)/vso-none.out CiliumNetworkPolicy $$p | grep -q 'OTLP gateway\|port: "4317"'; then echo "FAIL: $$p opens an OTLP destination with no endpoint"; exit 1; fi; \
	done
	@echo "ok: $@"

.PHONY: verify-otlp-global
verify-otlp-global: ## Assert one OTLP collector for the platform (giantswarm/giantswarm#36711): global.observability.traces.otlp (endpoint, protocol, tenant, headers) derives every exporter's `auto` key in the meta chart (kagent's two exporters and the X-Scope-OrgID env of its controller and Harness, muster's otel block, klaus-gateway's endpoint and headers, the managers', the portal's and mcp-kubernetes' OTLP keys, Substrate's endpoint and tenant pod label, the data plane's env and tenant pod label), and the connectivity chart, rendered with the values its release carries, opens every OTLP egress rule on the resolved endpoint's namespace and port in both flavours: defaults on the kube-system otlp-gateway, a customer collector in another namespace on another port with another tenant, an explicit per-component key winning over the global one, an empty endpoint exporting nothing, an empty tenant sending neither header nor label, a disagreeing X-Scope-OrgID header failing, http/protobuf refused while a gRPC-only exporter would take it. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR) + $(CONNECTIVITY_DIR))"
	@python3 tests/verify-otlp-global.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: e2e
e2e: ## Run one ATS scenario against any cluster (KUBECONFIG=… [SCENARIO=smoke|functional] [CLUSTER_TYPE=kind|eks] [VALUES=a.yaml:b.yaml]). Packages the chart first; builds a values overlay from the environment so no secret or domain is committed.
	@echo "====> $@ (scenario $(SCENARIO), cluster type $(CLUSTER_TYPE))"
	@test -n "$(KUBECONFIG)" || { echo "FAIL: KUBECONFIG is required, e.g. make e2e KUBECONFIG=~/.kube/lab.yaml"; exit 1; }
	@test -r "$(E2E_KUBECONFIG)" || { echo "FAIL: cannot read KUBECONFIG=$(KUBECONFIG)"; exit 1; }
	@mkdir -p $(E2E_DIST)
	@$(HELM) package $(CHART_DIR) --version $(E2E_VERSION) -d $(E2E_DIST) >/dev/null
	@archive=$(abspath $(E2E_DIST))/agent-platform-$(E2E_VERSION).tgz; \
	test -f "$$archive" || { echo "FAIL: helm package produced no $$archive"; exit 1; }; \
	overlay=""; \
	identity="$(E2E_ISSUER_URL)$(E2E_CLIENT_ID)$(E2E_IDP_SECRET_NAME)$(E2E_IDP_CA_SECRET)"; \
	if [ -n "$(E2E_DOMAIN)$$identity" ]; then \
		overlay=$$(mktemp "$${TMPDIR:-/tmp}/agent-platform-e2e-XXXXXX.yaml"); \
		trap 'rm -f "$$overlay"' EXIT INT TERM; \
		E2E_DOMAIN="$(E2E_DOMAIN)" \
		E2E_ISSUER_URL="$(E2E_ISSUER_URL)" \
		E2E_CLIENT_ID="$(E2E_CLIENT_ID)" \
		E2E_IDP_SECRET_NAME="$(E2E_IDP_SECRET_NAME)" \
		E2E_IDP_CA_SECRET="$(E2E_IDP_CA_SECRET)" \
		python3 $(CURDIR)/tests/e2e_overlay.py > "$$overlay"; \
		echo "--> values overlay written from the environment ($$(grep -c . "$$overlay") lines; values not printed)"; \
	fi; \
	cd tests/ats && uv sync --quiet && \
	KUBECONFIG="$(E2E_KUBECONFIG)" \
	ATS_CHART_PATH="$$archive" \
	ATS_CHART_VERSION=$(E2E_VERSION) \
	ATS_CLUSTER_TYPE=$(CLUSTER_TYPE) \
	ATS_OVERLAY_VALUES="$$overlay" \
	ATS_VALUES="$(VALUES)" \
	E2E_DOMAIN="$(E2E_DOMAIN)" \
	E2E_ISSUER_URL="$(E2E_ISSUER_URL)" \
	E2E_CLIENT_ID="$(E2E_CLIENT_ID)" \
	E2E_IDP_CA_SECRET="$(E2E_IDP_CA_SECRET)" \
	uv run pytest -m $(SCENARIO) --log-cli-level info -o log_cli=true

.PHONY: verify-fixture-images
verify-fixture-images: ## Assert every container image a test fixture names (tests/fixtures, giantswarm/agent-platform#882) is a gsoci.azurecr.io reference the registry publishes — its manifest read by digest where it carries one, else by tag — so a fixture pod is one the image-verification policy admits and the kubelet can pull; a renamed repository or an unpublished tag fails naming the fixture and the container. Network: gsoci.azurecr.io. Needs PyYAML.
	@echo "====> $@ (tests/fixtures)"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@python3 tests/verify-fixture-images.py tests/fixtures

.PHONY: verify-images
verify-images: ## Assert every image reference in the rendered defaults of both charts is on gsoci.azurecr.io (giantswarm/agent-platform#575): the meta chart with its defaults and with the engine and every component on under the fleet's API groups, the connectivity chart with its defaults and with every component and model serving on — every container image of every pod template (a ClusterServingRuntime's included), every OCIRepository url, every registry / imageRegistry value the meta chart forwards, every oci:// reference and every string naming a public registry with a path; a reference whose gsoci copy is not published yet is tolerated by name (tests/verify-images.py PENDING, each with the issue that lands it) and a stale entry fails. Needs PyYAML. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 tests/verify-images.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-substrate-images
verify-substrate-images: ## Assert the substrate chart's third-party images (giantswarm/agent-platform#575, #580, #654) for every Substrate release components.substrate.versionRange admits: each default of the release's images: map is a gsoci.azurecr.io reference the registry publishes (images.agentgateway a release under agentgateway.proxy.image's repository; images.awsCli the tolerated short name); the release rendered with the values the meta chart forwards, the bundled store and database on, runs no third-party image off gsoci and runs its own data plane. values.yaml's substrate.images forwards no agentgateway (the atenet data plane follows the release it was written for) and holds its other keys to the floor's defaults only — the digest (or tag) under gsoci, a key the floor knows, awsCli exactly the floor's value — so a Substrate patch that moves a default keeps main green. Network: gsoci.azurecr.io. Needs PyYAML.
	@echo "====> $@ ($(CHART_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@python3 tests/verify-substrate-images.py $(CHART_DIR)
	@echo "ok: $@"

.PHONY: verify-emptied-values
verify-emptied-values: ## Assert no HelmRelease value the previous chart (tests/golden/ at GOLDEN_REF) renders as a filled map renders as {} or null in the committed goldens: Helm's server-side apply leaves such a map null in the live HelmRelease, and the null deletes the component chart's defaults.
	@echo "====> $@ (tests/golden/, $(GOLDEN_REF))"
	@python3 tests/verify-emptied-values.py "$(GOLDEN_REF)"

.PHONY: verify-substrate-egress-ephemeral-storage
verify-substrate-egress-ephemeral-storage: ## Assert the Substrate egress gateway's ephemeral storage is bounded on the release components.substrate.versionRange pins (giantswarm/agent-platform#880, Kyverno's require-emptydir-requests-and-limits): the substrate chart at the range's floor, rendered with the values the meta chart forwards, passes the rule on its atenet-egress pod template — by itself from the release agent-platform.substrate.egressStorageFloor names (the forwarded substrate.atenetEgress keys), below it with the one kustomize strategic-merge patch the substrate HelmRelease's postRenderers carry merged by name (every container and volume the patch names rendered by the release; the chart's own render fails the rule there, so the floor is not stale); the three knobs null render no patch; the forwarded block carries values.yaml's substrate.atenetEgress verbatim. Network: gsoci.azurecr.io. Needs PyYAML.
	@echo "====> $@ ($(CHART_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@python3 tests/verify-substrate-egress-ephemeral-storage.py $(CHART_DIR)
	@echo "ok: $@"

.PHONY: verify-kagent-oauth2-proxy-image
verify-kagent-oauth2-proxy-image: ## Assert kagent's oauth2-proxy runs the gsoci copy of its subchart's default image (giantswarm/agent-platform#880, the fleet's restrict-image-registries): kagent.oauth2-proxy.image reaches the kagent HelmRelease verbatim and names gsoci.azurecr.io, giantswarm/<the default's image name> and v<appVersion> of the oauth2-proxy subchart the kagent chart at the range's floor bundles — so a kagent re-pin that bumps the subchart moves the pin — and the copy is published. Network: gsoci.azurecr.io. Needs PyYAML.
	@echo "====> $@ ($(CHART_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@python3 tests/verify-kagent-oauth2-proxy-image.py $(CHART_DIR)
	@echo "ok: $@"

.PHONY: verify-tenant-rbac
verify-tenant-rbac: ## Assert the RBAC of agent tenants (giantswarm/agent-platform#706): with kagent on, the three ClusterRoles agent-platform:user, :editor and :admin nest, the user reads Harnesses and EgressPolicies, gets and lists the namespace's RoleBindings (its members, giantswarm/agent-platform#1368) and writes nothing, agent-platform:platform-user is the user without EgressPolicies and RoleBindings, the editor writes what agent-manager writes as the caller and reads, never writes, the agent chart's OCIRepository, the admin writes ModelConfigs, EgressPolicies and RoleBindings, places Secrets it cannot read (create, update and delete, no patch, whose answer is the stored Secret) and binds user and editor only, none escalates or reads a Secret (get, list, watch or patch); the ValidatingAdmissionPolicy agent-platform-tenant-egress-credentials (Fail, Deny) holds an EgressPolicy's secretKeyRef to tenant-credential- Secrets in every Organization namespace but kagent, agent-platform-tenant-model-credentials holds a ModelConfig's apiKeySecret to them for every requester, agent-platform-tenant-credential-refs holds an Agent's or AgentTemplate's git credentialRef and a RemoteMCPServer's headersFrom Secret to them for every requester, and refuses the installation's skills credential under each of its names, and agent-platform-tenant-credentials keeps those Secrets of type Opaque; agent-platform-platform-tenant-credential-refs (Fail, Deny) refuses, in the kagent namespace only and for every requester, the six kinds' Secret references the requester may not get, on a create or a spec change, also of an object being deleted; the platform tenant's RoleBindings in the kagent namespace (agent-platform:platform-user to tenants.platform.users, tenants.platform.editors plus tenants.platformTeam; none for an empty list; none with kagent off); muster's MCPServers listed in the release namespace to musterMcpServerViewers, or tenants.platform.users while it is unset (an empty list binds nobody; with tenants.platform's lists empty no agent-platform:platform-user binding in kagent, and agent-platform:editor there bound to tenants.platformTeam only, or not at all while it is empty, giantswarm/agent-platform#1331); the meta chart appends tenants.platformTeam to muster's editor subjects. Needs PyYAML. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-tenant-rbac.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-kagent-authorization
verify-kagent-authorization: ## Assert the kagent controller's authorizer on the 2.0 line (giantswarm/agent-platform#706): the kagent release carries no 1.x authorization keys; the connectivity release's kagent.controller.networkPolicy.from admits the agentgateway data plane, Substrate's egress gateway and, with workspaces, workspace-manager, an own peer once, enabled false fails, noop derives none; the connectivity chart renders the NetworkPolicy kagent-controller on the API port with exactly those peers and the tokenreviews/subjectaccessreviews ClusterRole bound to the controller's ServiceAccount; workspace-manager's sessions list binding; the people's issuer, key set and audiences reach the binary (oidcIssuers in extensions.yaml), the audience and CA guards; the controller's egress to the in-cluster Dex (cilium). Needs PyYAML. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-kagent-authorization.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-kagent-a2a-url
verify-kagent-a2a-url: ## Assert the address the kagent controller's agent cards advertise: while kagent, agentgateway and kagent.controllerRoute are on, the kagent release carries config.gateway.publicUrl https://<kagent.controllerRoute.hostname, else agentgateway.<global.domain>>, the hostname the connectivity release's public A2A HTTPRoute serves, in edge mode too; an own value stands; nothing with the route or agentgateway off; the kagent chart at the range's floor hands it to the controller as controller.yaml gateway.publicUrl. Needs PyYAML. Network: gsoci.azurecr.io (the kagent chart at the floor). HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-kagent-a2a-url.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-kagent-extensions
verify-kagent-extensions: ## Assert the kagent controller run as the kagent-extensions binary (kagent.controller.image.repository giantswarm/kagent/controller-extensions, the default): with giantswarm/kagent/controller no extensions.yaml, no mount and no guard; by default the binary's extensions.yaml (the connectivity release's kagent.controller.extensionsConfig, rendered as the ConfigMap kagent-controller-extensions in the kagent namespace) holds the controller's own settings (the issuer, key set and trusted client audiences of controller.auth, the claims and prefixes, the namespace selector and included namespaces, the machine audience, workspace-manager's ServiceAccount while workspaces are on and agent-platform-operator's while agentPlatformOrganizations is on, klaus-gateway's ServiceAccount as the session reader while refusal notices are on), each key a field of the binary, an own extensionsConfig key winning; the controller mounts it read-only at /etc/kagent-extensions with checksum/kagent-extensions on its pods; the noop authorization mode, the insecure authentication mode and a kagent range below the extensions floor fail; the kagent chart of the floor runs controller-extensions of its own release with extensions.yaml mounted. Needs PyYAML. Network: gsoci.azurecr.io (the kagent chart). HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-kagent-extensions.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-klausgateway-refusals
verify-klausgateway-refusals: ## Assert klaus-gateway's egress refusal notices (giantswarm/giantswarm#38667): klausGateway.refusals.enabled auto resolves on with the default ranges and off below klaus-gateway 4.11.0 (no refusals block to the klaus-gateway release, no session reader for the controller's binary, connectivity off, no -klausgateway-refusals-egress) and on above it with Slack, kagent and Substrate on (the derived egressService, kagentTarget and kagentAudience beside the block's own keys, agent-platform/klaus-gateway as the controller binary's session reader with the token audience and admitted to its API port by the connectivity release, the gateway's egress to atenet-egress's stats port and the controller's API port in both flavours, and the gateway's ServiceAccount granted get on sessions.api.kagent.dev); enabled false or Slack off keeps it off; enabled true below the floor, an own egressService and an own session reader that differ fail. Needs PyYAML. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-klausgateway-refusals.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-tenant-workers
verify-tenant-workers: ## Assert the workers of the organizations' namespaces (giantswarm/agent-platform#1036, #1268): with agentPlatformOrganizations.enabled and Agent Substrate on, every rule that admits the kagent namespace's workers (the atenet router's egress, the egress gateway's and the dns's ingress; both flavors) also admits the worker pods of every namespace labelled agent-platform.giantswarm.io/organization (selected by the label, on the same ports), the PolicyException substrate-workers-tenants (background false) matches the same pods there only when Substrate's controller chain writes them, and the ValidatingAdmissionPolicies agent-platform-organization-workers and -workerpool-copy (Fail, Deny) hold the WorkerPools to agent-platform-operator's copy of the platform pool (written by the operator and by Substrate's conversion Job ate-system:ate-convert) and the labelled workloads to Substrate's controllers, the pool name following kagent.substrateWorkerPool.name (58 characters fail the render); off, no Substrate object selects the label. The platform public namespace public-agents (giantswarm/giantswarm#39639): every rule of every network policy that admits the kagent namespace's workers admits public-agents' workers by the namespace's name (SR3), no peer selects worker pods without naming a namespace, substrate-workers-tenants matches its workers by name for the same writers, and agent-platform-public-agents-workers and -workerpool-copy hold it by name (SR1); off, nothing names it. Needs PyYAML. HELM selects the binary.
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-tenant-workers.py $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-hooks-secrets
verify-hooks-secrets: ## Assert the connectivity hook identity reads only the Secrets its hooks write (giantswarm/agent-platform#1269), on a local API server (tests/apiserver.py: envtest's etcd and kube-apiserver, RBAC on, no controllers): with Substrate, Postgres and agentPlatformOrganizations on, the hook ClusterRole carries no rule on secrets or configmaps and every Role rule names its objects but the Substrate bootstrap's create; replaying pre-install (the substrate-namespaces Job, the bootstrap's Roles and scripts), a second bootstrap run post-install (the databases hook against a stand-in CNPG Secret) and post-upgrade (the sign-in keys cleanup, rendered against the API server, deletes the Secret an earlier release kept) as the hook ServiceAccount, every script succeeds; that ServiceAccount is then refused a workload cluster kubeconfig in an org- namespace, a Secret and a ConfigMap no hook writes in each namespace a hook writes, a list of Secrets there and across the cluster, a Secret of any name outside the bootstrap's namespaces and the deletion of a Secret the cleanup does not name. Needs PyYAML, openssl and jq. HELM selects the binary. Network: github.com (the envtest binaries, cached in .bin/).
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-hooks-secrets.py $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-secret-readers
verify-secret-readers: ## Assert Substrate's controller and credential providers read Secrets only where granted (giantswarm/agent-platform#1269): from Substrate 1.18.0 and the Google access-token plugin 0.3.0 the meta chart forwards the namespaces their Secret readers are bound in (every allowedNamespaces entry of the derived namespacePolicies) and, with agentPlatformOrganizations.enabled and agent-platform-operator 0.2.0, the operator's additionalRoleBindings of both readers in every organization namespace, and the platform public namespace public-agents in the readers' namespaces (giantswarm/giantswarm#39639); an older chart, an older operator, a grant on namespaces of another label get nothing forwarded (the readers stay cluster-wide) and an own rbac.namespaces stays. Then on a local API server (tests/apiserver.py) the RBAC of the Substrate and plugin charts that bind by namespace, rendered with the forwarded values, beside the operator's bindings: ate-controller reads only egress-mitm-ca-pool in ate-system, each provider gets a Secret in kagent and in an organization namespace and is refused one in ate-system, kube-system and a workload cluster's namespace and any list (SubjectAccessReviews as each ServiceAccount). Needs PyYAML and openssl. HELM selects the binary. Network: gsoci.azurecr.io, github.com (the envtest binaries, cached in .bin/).
	@echo "====> $@ ($(CHART_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-secret-readers.py $(CHART_DIR)
	@echo "ok: $@"

.PHONY: verify-organization-admission
verify-organization-admission: ## Assert what the Agent Platform organizations' role and admission policies decide (giantswarm/agent-platform#1267), with server-side dry runs on a local API server (tests/apiserver.py: envtest's etcd and kube-apiserver, RBAC on, no controllers): with agentPlatformOrganizations.enabled the connectivity chart renders agent-platform:organizations-admin and the agent-platform-organization* ValidatingAdmissionPolicies (Fail, Deny), none with it off, a render failure with kagent off, no workers policies with Substrate off; on the API server, with the Organization CRD of agentPlatformOrganizations.organizationCRD and the CRDs of Flux, kagent, Substrate, muster and Kyverno, organizations-admin creates Organizations and binds user and editor (not admin) in organization namespaces only and holds nothing else there, an editor never writes the OCIRepository, the operator creates only the labelled namespaces agents-<organization> and public-agents-<organization>, space: public on the public one only (and no one else a namespace named agents-* or public-agents-*, nor a Kustomization whose spec.targetNamespace it creates or changes is one: agent-platform-organization-target-namespaces, a write that keeps it admitted), brings back the organization label of one whose stored object lost it or has it empty only while it keeps the organization's UID label and its name follows the label, with space: public on the public one at once (a cluster-admin still not; giantswarm/giantswarm#39715), adds and removes only its finalizer on an Organization and writes its status (agent-platform-organization-operator-organizations), which keeps the public namespace it writes (status.capabilities.agentPlatform.publicNamespace, in the Organization CRD the chart bundles), writes RoleBindings only in them and Kustomizations and ServiceAccounts in the Flux namespace only when labelled with the organization UID, a Kustomization there only named agents-<organization> or public-agents-<organization> of the organization it labels, running as the ServiceAccount of its own name into the namespace of its own name (each refusal shows the policy's own message), a Flux-namespace ServiceAccount bound by the operator only in the namespace of its name (the public namespace's in the private namespace and the private one's in the public namespace refused), agent-platform:organization-flux (rendered with fluxNamespace only) letting that ServiceAccount write the organization's kinds in its namespace only and bind no role but user and editor (agent-platform-organization-flux-writes refuses a role whose rules it holds, the role itself included, and a ServiceAccount token Secret, for the public namespace's Flux ServiceAccount too; a Flux controller acting as itself is not held), an operator Kustomization with spec.kubeConfig, spec.postBuild.substituteFrom, spec.patches or spec.components, another source than agentPlatformOrganizations.fluxSource (its name required with fluxNamespace, the render fails without it), another key than fluxDecryptionSecret, or a path that does not follow its name refused: fluxPathPrefix + its organization label (one DNS label: not the root, a second segment, another organization or its public/) for agents-*, that path's public/ (not the private path, another organization's public/ or below it) for public-agents-* (giantswarm/giantswarm#39707), a fluxPathPrefix that is not ./<segments>/ failing the render, a file in git changing or pruning no RoleBinding its own Kustomization did not apply, a Secret its organization's Kustomization applied replaced by no one but that Kustomization's ServiceAccount (agent-platform-organization-git-secrets; an organization admin replaces a Secret people wrote; a server-side dry run of the replacement, which agent-manager runs as the person before mode commit writes git, admitted for the organization admin, giantswarm/agent-platform#1527), a Secret deleted with an answer of the Secret (Orphan or Foreground propagation, or a finalizer on it) only by a requester that may get it (agent-platform-secret-deletes, held in every namespace; also orphanDependents, a finalizer the admin's own update added, a Secret being deleted; an organization admin deletes with background or no propagation and is answered with a Status, never the Secret, dry run or not; the Flux prune, the namespace controller and the garbage collector admitted; the namespace controller's DeleteCollection admitted also while a finalizer holds a Secret, and a requester who may not get Secrets refused a DeleteCollection, with or without such a Secret, giantswarm/agent-platform#1362), an organization admin binding no organizations-admin, organizations-admin by a RoleBinding writing no RoleBinding outside organization namespaces either, an Organization with the Agent Platform enabled only with a name that makes public-agents-<name> a namespace name, at most 49 characters (agent-platform-organization-names), in an organization namespace a RoleBinding to agent-platform:admin written by the operator only (an organization admin, who holds the role's rules, and a cluster-admin refused; the namespace controller's deletes admitted; agent-platform-organization-admin-bindings, giantswarm/giantswarm#39501), the operator binding a Flux-namespace ServiceAccount to nothing but agent-platform:organization-flux, the connectivity release's writer creating agent-manager's Kustomization reader Role and RoleBinding in the Flux namespace (giantswarm/giantswarm#39600),only the operator touches the organization labels and the space label, RoleBindings bind no system: identity or foreign ServiceAccount, but the operator's agent-platform:everyone to agent-platform:platform-user with exactly the installation's everyone in a public namespace (the default system:authenticated; an OIDC everyone stays an ordinary group; a ServiceAccount everyone compared as its User name and bound as members in no spelling, in its own namespace too; the collectors keep a binding's grant; giantswarm/giantswarm#39641), which RBAC lets the operator bind, the labels held through namespaces/status and namespaces/finalize too, the HelmRelease field lock holds (also for the Flux ServiceAccount), an Organization whose spec.capabilities.agentPlatform.enabled is true not switched off by any writer, a cluster-admin too (false, the field, spec.capabilities.agentPlatform or spec.capabilities removed; agent-platform-organization-switch-off; one without the Agent Platform not held), an Organization with spec.capabilities.agentPlatform.enabled deleted only with prune: enabled (any other Organization is not held), and one with an AgentPlatformOrphaned condition (applied from git) only while it is True with reason DeleteMerged, the EgressPolicy floor, the operator's copies, and the sandbox shape with a Kyverno PolicyException for agents-* in place; in the kagent namespace the operator creates and updates (adopts) the agent chart's OCIRepository and deletes none, and writes no other OCIRepository or network policy there; in the platform public namespace public-agents (no organization label, giantswarm/giantswarm#39639) the HelmRelease lock and the credential-reference rule refuse what they refuse in the kagent namespace and kagent's own release passes in the kagent namespace only, the operator writes its Harness, WorkerPool, network policy and OCIRepository copies and no ResourceQuota, HelmRelease, Agent, AgentTemplate or RemoteMCPServer there, the WorkerPool's ServiceAccount by name and no other ServiceAccount or RoleBinding, a WorkerPool there is the platform pool's copy but for replicas (the operator held too), only the operator writes one, only Substrate's controllers a worker Deployment, and no one execs into a worker; Substrate's conversion Job (ate-system:ate-convert, the 1.x to 2.0 upgrade's crds prepare and restore) deletes and creates the operator's WorkerPool copies there and in the organization namespaces, no other copy or worker, kubernetes-admin still refused. Every refusal names its policy and has an admitted twin. Needs PyYAML and openssl. HELM selects the binary. Network: gsoci.azurecr.io, github.com (the envtest binaries, cached in .bin/).
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-organization-admission.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-secret-deletes
verify-secret-deletes: ## Assert agent-platform-secret-deletes in every namespace, organizations off (giantswarm/agent-platform#1365), with server-side dry runs on a local API server (tests/apiserver.py: envtest's etcd and kube-apiserver, RBAC on): the policy and its binding render with kagent on (Fail, Deny, no namespace or object selector), the same with agentPlatformOrganizations.enabled, none with kagent off; for agent-platform:admin bound in the kagent namespace and in a plain namespace, an Orphan, Foreground or orphanDependents delete, a delete of a Secret a finalizer holds or that is being deleted, dry run or not, is refused by the policy, a DeleteCollection by a requester who may not get Secrets too (with or without a body), every other delete of the admin is answered with a Status; a requester who may get, list, watch or patch the Secret (also by resourceNames) is not held: a reader, list-, watch- and patch-only deleters, a Flux controller bound to cluster-admin, the namespace controller, the garbage collector and the legacy token cleaner; a deleter who may list only another Secret is; no default role of the API server (bootstrap ClusterRoles, Roles in kube-system and kube-public) deletes Secrets without one of those four verbs. Needs PyYAML and openssl. HELM selects the binary. Network: gsoci.azurecr.io, github.com (the envtest binaries, cached in .bin/).
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-secret-deletes.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-impersonated-secret-writes
verify-impersonated-secret-writes: ## Assert agent-platform-impersonated-secret-writes (credential-api security review SR19, giantswarm/giantswarm#39279), with server-side dry runs on a local API server (tests/apiserver.py: envtest's etcd and kube-apiserver, RBAC on): with credentialApi.managers and the organizations on, the policy (Fail) and its organization and installation-namespace bindings (Deny) render, none without a manager; with credential-api's own roles rendered from its chart at the meta chart's floor and a staff group bound to cluster-admin, in an organization namespace and in the installation namespace, credential-api's token impersonating staff creates a prefixed Opaque Secret and is refused any other name, type or update by the policy, and refused a credential-id extra by RBAC (it holds no impersonation of userextras); staff impersonated without a credential-id is held the same; staff with one (a sign-in) and Flux's kustomize-controller write any Secret; a namespace with credential-api:writer but no binding is not held. Needs PyYAML and openssl. HELM selects the binary. Network: gsoci.azurecr.io, github.com (the envtest binaries, cached in .bin/).
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-impersonated-secret-writes.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-shared-skills-credential
verify-shared-skills-credential: ## Verify default-off shared credentials, canonical source derivation and the verified-release gate; exercise artifact URL/key admission, non-artifact consumers, Secret mutation/deletion and tenant RBAC on a disposable local API server.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-shared-skills-credential.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-platform-tenant-credential-refs
verify-platform-tenant-credential-refs: ## Assert agent-platform-platform-tenant-credential-refs asks the authorizer once per distinct Secret name, with server-side dry runs on a local API server (tests/apiserver.py: envtest's etcd and kube-apiserver, RBAC on, kagent's Agent, AgentTemplate, EgressPolicy and ModelConfig CRDs at the floor of components.kagent-crds.versionRange): for an agent-platform:editor of the kagent namespace an Agent or AgentTemplate naming one Secret he may get six times, or two distinct ones repeated, is admitted, one he may not get refused; three distinct Secrets are refused by the limit for him and for a cluster-admin, an EgressPolicy too; an Agent written before the policy with six references takes an annotation and a spec change; an Agent naming a Secret the editor may not get takes a new egressPolicyRefs entry from him and is refused one with a template change; with llmRouting on, a ModelConfig writer who may not get its key moves it to the rendered LLM listener URL with the same provider, apiKeySecret and apiKeySecretKey, and is refused a move to another URL, another Secret, another key of the Secret or another provider, and a new ModelConfig naming that key. Every refusal is the policy's own message, never an evaluation error. Needs PyYAML and openssl. HELM selects the binary. Network: gsoci.azurecr.io (kagent-crds), github.com (the envtest binaries, cached in .bin/).
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-platform-tenant-credential-refs.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-tenant-credential-kind-names
verify-tenant-credential-kind-names: ## Assert agent-platform-tenant-credential-kind-names and its -warn twin (giantswarm/giantswarm#40002), with server-side dry runs on a local API server (tests/apiserver.py: envtest's etcd and kube-apiserver, kagent's ModelConfig, EgressPolicy and RemoteMCPServer CRDs at the floor of components.kagent-crds.versionRange, muster's MCPServer CRD at the floor of components.muster.versionRange): in an organization namespace a ModelConfig, EgressPolicy, RemoteMCPServer or muster MCPServer created naming a key whose name does not say its kind (tenant-credential-<name>, not tenant-credential-<kind>-) is refused, one naming a key of its kind admitted without a warning; a RemoteMCPServer header from a ConfigMap is not a key; an object written before the policy keeps its key with the -warn policy's warning, and an update that moves to such a key is refused; a namespace no organization owns is not held. Every refusal is the policy's own message, never an evaluation error. Needs PyYAML and openssl. HELM selects the binary. Network: gsoci.azurecr.io (kagent-crds, muster), github.com (the envtest binaries, cached in .bin/).
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-tenant-credential-kind-names.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-remotemcpserver-target
verify-remotemcpserver-target: ## Assert agent-platform-tenant-remotemcpserver-target (connector-manager slice 10a, giantswarm/giantswarm#39598), with server-side dry runs on a local API server (tests/apiserver.py: envtest's etcd and kube-apiserver, RBAC on, the audit log at Metadata for RemoteMCPServers, kagent's RemoteMCPServer CRD at the floor of components.kagent-crds.versionRange): the policy and its binding render with agentPlatformOrganizations.enabled, none with it off; every write is admitted (the binding audits and warns, giantswarm/giantswarm#39276 makes it Deny); in an organization namespace a RemoteMCPServer at muster's URL (agent-platform.musterMcpUrl) with a literal X-Muster-Toolset header gets no warning and no audit annotation, one at an external URL, at muster's host on another port or scheme, at a short Service name or without a scheme, or with a headersFrom value from a Secret or a ConfigMap gets the policy's own warning and its validation_failure audit annotation, never an evaluation error; the kagent controller's endpoint in the kagent namespace (labelled as an organization's too) gets none; an update that moves one at muster elsewhere is flagged; a flagged one being deleted loses its finalizer without a warning and is flagged when its spec.url changes; with components.muster.inKagentNamespace the meta chart hands the connectivity release the agents' muster URL as muster.mcpUrl and the policy compares with it; apiserver_validating_admission_policy_check_total counts the policy's audits and no denial. Needs PyYAML and openssl. HELM selects the binary. Network: gsoci.azurecr.io (kagent-crds), github.com (the envtest binaries, cached in .bin/).
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-remotemcpserver-target.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-platform-helmreleases
verify-platform-helmreleases: ## Assert agent-platform-platform-helmreleases (giantswarm/giantswarm#38840), with server-side dry runs on a local API server (tests/apiserver.py: envtest's etcd and kube-apiserver, RBAC on, Flux's HelmRelease CRD): with kagent on and kagent.fluxServiceAccountName set the connectivity chart renders the policy and its binding (Fail, Deny) in the kagent namespace (kagent.namespaceOverride moves it), none with kagent off or the ServiceAccount name empty; for an agent-platform:editor of the kagent namespace agent-manager's HelmRelease is admitted, spec.chart, valuesFrom, postRenderers, kubeConfig, targetNamespace, storageNamespace, another OCIRepository or one of another namespace, another ServiceAccount or none refused, values.skillsGitAuthSecretRef.name and an extraAgentSpec skill's or plugin's git credentialRef admitted empty, as the installation skills credential (current or earlier name) or a Secret the writer may get and refused otherwise, a values.skillsGitAuthSecretRefs entry with the installation skills credential for github.com only, with the clone Secret of an agent-manager.skills.gitHosts entry for its own host only and with a Secret the writer may get for any host, each name counted once and more than two distinct Secrets besides the installation's refused, for a cluster-admin too; a HelmRelease written before the policy takes an annotation and a move to kagent.fluxServiceAccountName but no other spec change; outside the kagent namespace nothing is held. kagent's own HelmRelease (tenants.platform.kagentRelease, giantswarm/agent-platform#1387): unset, no exemption renders; a name without writers, writers without a name, a writer of another kind, without a name or a ServiceAccount without its namespace fail the render; set, a writer (user, group or ServiceAccount) creates and upgrades it in a deployer's shape with the binding in place, while an editor, a cluster-admin who is no writer and any other HelmRelease from a writer are refused. Every refusal is the policy's own message. Needs PyYAML and openssl. HELM selects the binary. Network: github.com (the envtest binaries, cached in .bin/).
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-platform-helmreleases.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-organization-namespaces
verify-organization-namespaces: ## Assert the deploy of agent-platform-operator and the organization label (giantswarm/agent-platform#1268): the meta chart renders the Organization CRD only with agentPlatformOrganizations.organizationCRD.enabled (kept by Helm, nothing else of the render moved; giantswarm/giantswarm#39496), and the operator release only with agentPlatformOrganizations.enabled, in the connectivity release's namespace, after it, its CRD under CreateReplace, with the platform's wiring derived onto it (the kagent namespace, the workers' policies of the flavor, the agent chart line, the curated copies, the snapshot bucket, the erasure's targets, audiences, CA ClusterTrustBundle selector and Flux namespace, and the IRSA role the connectivity chart renders with the AWS store); agent-manager's tenant reconciler off, kagent's authorizer and Substrate's credential provider on agent-platform.giantswarm.io/organization, and kagent's authorizer on it with the switch off too; the render fails with an explicit operator switch or targetNamespace that disagrees, an own derived value, or a components.substrate.targetNamespace other than ate-system (where the connectivity chart's operator policies point); muster's release gets the single mcpServerNamespaceSelector (the organization label) below muster 5.75.0-rc.1 and from it (also a stable 5.75.0 with gitops.prereleases) mcpServerNamespaceSelectors, the organization label and public-agents by name, without the single key (giantswarm/giantswarm#39882); off, an own selector or list travels unchanged; on, an own selector that differs or is set at all from that floor, an own list that differs, or an own list below the floor fails the render naming the key. On a local API server (tests/apiserver.py) the credential provider's grants, the workers' PolicyException and the routing bindings select a namespace labelled agent-platform.giantswarm.io/organization and not one labelled only giantswarm.io/organization, and the model routing, the egress credential and the worker admission policies refuse there and admit there; with a serving model-manager and an Anthropic-only llmRouting.models, an organization's OpenAI ModelConfig at the listener's /v1 is admitted and one without a baseUrl gets it filled in, while the kagent namespace's and public-agents' are left alone; the platform public namespace public-agents (giantswarm/giantswarm#39639) is routed as the kagent namespace (the listener filled in, a provider URL admitted), and migrate's report is admitted there during the cut-over. While a connector move (giantswarm/giantswarm#39880) names organization namespaces without the cut-over, agent-platform-organization-migrate-scope holds the migrate identity's writes to the named organization namespaces (an unnamed one and a named namespace without the label refused), admits the move's report agent-manager-moved-connectors-report and refuses the cut-over's report in an organization namespace (admitted in the kagent namespace and public-agents); with the cut-over too, every organization namespace and both reports; the runs' probe goes on while the policy is in force and stops while it is absent or RBAC refuses it. The egress gateway has no kube-apiserver rule and reaches in-cluster 443/10443 only at the pods of muster's Gateway (both flavors; the kubernetes flavor's gateway and worker egress policies pass the API server), and a server-side render fails while such a pod runs on host networking; in the kubernetes flavor the gateway reaches private destinations only from networkPolicy.substrate.egressGateway.privateCIDRs (never networkPolicy.additionalEgressCIDRs), IPv6 only with networkPolicy.kubernetes.ipv6 and the cluster's IPv6 CIDRs left out (the render fails without them, or with an IPv4 entry), and the model pods on their ingress port; privateCIDRs takes RFC 1918 ranges and refuses /0, a non-IPv4 entry and any range that overlaps 169.254.0.0/16 or 168.63.129.16. Needs PyYAML and openssl. HELM selects the binary. Network: gsoci.azurecr.io, github.com (the envtest binaries, cached in .bin/).
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-organization-namespaces.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-operator-names
verify-operator-names: ## Assert agent-platform-operator's names have one source and the two charts agree on every name they share for it (giantswarm/agent-platform#1278): the meta chart derives the operator's ServiceAccount and pod labels from its chart's name, with RustFS the Secret of RustFS's keys and with the Crossplane AWS store its IRSA role (agent-platform.organizations.operator), tells the operator and derives them onto the connectivity release (agentPlatformOrganizations.operator) only while the organizations are on; the operator chart at its floor names its ServiceAccount and pods so; tests/fixtures/organizations-operator-values.yaml equals the derivation; an own value, and a store role name with no room for -operator, fail the meta render; the connectivity chart without the derived names fails naming the key and its templates write none of them. Then, in both flavors, with the AWS store, RustFS and the connectivity release in another namespace, the meta render and the connectivity render of the values it hands that release agree on the operator's namespace, ServiceAccount, pod labels, RustFS Secret and IAM role, the workers' policies it copies, the ServiceAccounts it binds to their reader ClusterRoles, the ClusterTrustBundles it trusts, the kagent and ate-api ports it calls, the agent chart's OCIRepository, commit mode's source, path prefix and key, the Helm ServiceAccount, the organization label and the installation's "everyone" the operator binds in every public namespace (publicNamespace.everyone, from tenants.platform.users, giantswarm/giantswarm#39702), as RBAC identities exactly the everyone the admission of its binding agent-platform:everyone admits. With an OIDC group, ServiceAccounts with and without a namespace and duplicates in tenants.platform.users, every subject is forwarded once with its kind, name and apiGroup (a ServiceAccount without a namespace in kagent) and the operator chart at its floor runs with --everyone-subjects of it; nothing is forwarded with an operator pin below 0.7.0-rc.1 (>=0.6.0 <0.7.0) or an empty tenants.platform.users, and an own publicNamespace.everyone that differs fails the meta render. The platform public namespace (platformPublicNamespace, giantswarm/giantswarm#39702): forwarded from operator 0.7.0-rc.2 (a pin at 0.7.0-rc.1 forwards the everyone and none of it), the name the Namespace the connectivity chart makes without the organization label and the one its operator scope, ServiceAccount exception and workers' policy pair name, the Harnesses those the kagent chart at its floor renders with the forwarded values (the platform Harness only while kagent.harness.create), the ServiceAccount that exception admits the one the kagent chart's WorkerPool runs its workers as, the operator chart at its floor running with the three flags; an own value that differs fails the render. Needs PyYAML. HELM selects the binary. Network: gsoci.azurecr.io (the operator and kagent charts).
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-operator-names.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-platform-public-namespace
verify-platform-public-namespace: ## Assert the render of the platform public namespace public-agents before the change-over (giantswarm/giantswarm#39702): with agentPlatformOrganizations.enabled the connectivity chart makes the Namespace public-agents (no organization or space label, kept by Helm), binds agent-platform:editor there for tenants.platform.editors and tenants.platformTeam (each subject once), agent-platform:admin for muster's mcpserver-editor subjects with tenants.platformTeam appended (each once, a ServiceAccount without a namespace muster's own namespace's, muster.muster.namespace where set, the RBAC identities of the muster release's derived rbac.mcpServerEditor.subjects; giantswarm/giantswarm#39879), and nobody else (no agent-platform:platform-user, no tenants.platform.users) but muster's Secret reader, the agents' Helm ServiceAccount with the kagent namespace's Role, and agent-manager migrate with its Role but the CronJob and Job rules, managing the namespace; the HelmRelease lock and the credential-reference rule select the kagent namespace and public-agents by name; the meta chart derives public-agents into kagent's includeNamespaces and the controller-extensions' include list alike (after an own list too) and agent-manager's kagent.additionalNamespaces (after an own list); with the organizations off nothing of either render names public-agents and the connectivity release gets no agentPlatformOrganizations.platformPublicAdmins; an own agentPlatformOrganizations.platformPublicAdmins fails the meta render; agent-platform:muster-secret-reader binds muster's ServiceAccount to muster-secret-reader there exactly while that ClusterRole renders (not with muster off); one condition (giantswarm/giantswarm#39882): from a muster floor of 5.75.0-rc.1 (5.75.0 with gitops.prereleases too) muster's release gets mcpServerNamespaceSelectors (the organization selector, public-agents by name) and no single selector, and with the change-over its mcpserver-editor binds muster's own subjects without tenants.platformTeam, which keeps workflow-editor and agent-platform:admin in public-agents; the chart's default range is at the floor; below it (>=5.68.0) the change-over changes neither; then muster's own subjects that name a subject of the team as an RBAC identity (a group, the team's ServiceAccount without a namespace as muster's or the kagent namespace's, its User name) fail the render naming it, a ServiceAccount of another namespace passes; with the organizations off at that floor muster gets no selector key and mcpserver-editor keeps the team (the change-over itself is verify-platform-change-over's); from a muster floor of 5.78.0-rc.1 (5.78.0 with gitops.prereleases too; giantswarm/giantswarm#39884) muster's release also gets platformNamespaces [public-agents], so the connectors there keep the names they had in muster's namespace, the chart's default range is at it; below it and with the organizations off none, and an own muster.muster.platformNamespaces fails the render where it differs or where none is derived. Needs PyYAML. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-platform-public-namespace.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-platform-public-admission
verify-platform-public-admission: ## Assert what a writer without get on Secrets writes in the platform public namespace public-agents (giantswarm/giantswarm#39879), with server-side dry runs on a local API server (tests/apiserver.py: envtest's etcd and kube-apiserver, RBAC on, kagent's EgressPolicy, ModelConfig and Agent CRDs at the floor of components.kagent-crds.versionRange, muster's MCPServer CRD at the floor of components.muster.versionRange) with the connectivity chart's tenant ClusterRoles, public-agents' bindings and the agents' Helm ServiceAccount's Role, agent-platform-platform-public-secrets, -rolebindings, -egress-floor and -vertex, agent-platform-platform-tenant-credential-refs, agent-platform-organizations-admin-rolebindings and every other admission policy that selects public-agents or every namespace, as rendered with agentPlatformOrganizations.enabled, muster and agent-manager on: for an admin of public-agents (the chart's agent-platform:admin binding) an Opaque tenant-credential-* Secret is created and replaced, a service-account-token one refused (for a cluster-admin too), any other Secret refused (a get on one Secret by resourceNames does not count), a delete admitted; a RoleBinding to agent-platform:user or editor for a group or a ServiceAccount of public-agents admitted and changed and deleted by its writer, one to agent-platform:admin, with a system: group or a ServiceAccount of another namespace refused, the chart's agent-platform:editor and agent-platform:admin bindings neither changed nor deleted, no binding named agent-platform* created, a cluster-admin's member binding of a system: group not deleted; an organizations-admin binds members there only as an admin of public-agents, and never in a namespace that is no organization's; an EgressPolicy to a *.svc host or the installation API refused; a Vertex ModelConfig without apiKeySecret or with a host as location refused; an MCPServer or an Agent naming tenant credentials admitted (three of them too), one naming another Secret, the skills credential or an OAuth client Secret of another namespace refused, admitted for a writer who may get it; three other names refused by the limit for a cluster-admin; a client Secret of another namespace asked about there; in the kagent namespace get stays the only way; agent-manager's ServiceAccount refreshes the skills credential and workspace-manager's applies a workspace's sync credentials, with their charts' Roles, and neither writes another Secret; with agent-manager off the skills credential its values name passes by no prefix. Every refused case but the token Secret and the limit is admitted for a cluster-admin, and the Helm ServiceAccount writes as before. Every refusal is the policy's own message, never an evaluation error. Needs PyYAML and openssl. HELM selects the binary. Network: gsoci.azurecr.io (kagent-crds, muster), github.com (the envtest binaries, cached in .bin/).
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-platform-public-admission.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-platform-change-over
verify-platform-change-over: ## Assert the change-over to the platform public namespace public-agents (platformPublicNamespace.changeOver, giantswarm/giantswarm#39703), false by default in both charts: with it and the organizations on, the default agent's release installs into public-agents; components.default-agent.inKagentNamespace false, with or without a targetNamespace, moves neither the default agent nor klaus-gateway's derived a2a.defaultAgent, its tool approval entry or the portal's meta agents (the kagent namespace without the change-over, public-agents with it), and components.default-agent.inPlatformNamespace false, or removed with null, with or without a targetNamespace, fails the render naming the key; agent-manager's kagent.namespace, its tool approval entry of the default agent (platformReleases, and platformAgents with a remote target) and agent-manager migrate's KAGENT_NAMESPACE are public-agents and neither public-agents nor the kagent namespace is a further managed namespace; kagent's includeNamespaces and the binary's includeNamespaces are public-agents alone; klaus-gateway's a2a.namespace is public-agents (with an own bare defaultAgent too) and its derived a2a.defaultAgent public-agents/default-agent; the portal's meta agents, model-manager's kagent.namespace, workspace-manager's workspaces.namespace and grant.agentNamespace (its kagent controller stays in the kagent namespace), the workers' PodDisruptionBudget and kagent.remoteMcpServers name public-agents; agent-platform:everyone binds tenants.platform.users to agent-platform:platform-user there as the kagent namespace's binding did, each subject once, and the kagent namespace keeps no binding for people; the kagent release's pool runs 0 workers with kagent.substrateWorkerPool.replicas 4 set; the connectivity chart's guards of agent-manager's and model-manager's kagent.namespace and the meta chart's of workspace-manager.workspaces.namespace follow the shared place; own values that differ, the organizations off and an operator floor below 0.7.0-rc.2 fail the render; without it the connectivity release gets no platformPublicNamespace. Every place of the two charts' templates that names the kagent namespace itself is the shared-place helper agent-platform.platformNamespace or a listed component, as often as listed, and a chart copy with an unlisted template fails; rendered with the kagent namespace under a name of its own, every template whose objects name it reaches a listed place, and a chart copy with a template that names it by another expression fails there. Needs PyYAML. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-platform-change-over.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-approval-reader
verify-approval-reader: ## Assert agent-manager's release reader in the organization namespaces (giantswarm/giantswarm#39706): with the organizations on, agent-manager on with tool approval and its floor at 4.1.6 or later, the operator's additionalRoleBindings end with agent-manager's ServiceAccount and agent-manager-helmrelease-reader, the connectivity release carries the same pair and its chart renders that ClusterRole with one rule (get on helmreleases); the pair is absent with tool approval off (muster off, an own false), a floor below 4.1.6, agent-manager off, a remote target and the organizations off; agent-manager.serviceAccount.create false without a name fails the render, an own approvalBinder list included; an own agentPlatformOrganizations.approvalReader fails it. Needs PyYAML. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-approval-reader.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-kustomization-reader
verify-kustomization-reader: ## Assert agent-manager's Kustomization reader in the Flux namespace (giantswarm/giantswarm#39600): with the organizations and agent-manager on and agentPlatformOrganizations.fluxNamespace set, the connectivity release carries agent-manager's ServiceAccount (its own name and namespace) and its chart renders, in the Flux namespace, the Role agent-manager-kustomization-reader with two rules (get and list on kustomizations, get on gitrepositories) and a RoleBinding of it to that ServiceAccount alone; nothing with the organizations off, agent-manager off, no fluxNamespace or a remote target; agent-manager.serviceAccount.create false without a name fails the render with no other grant on and passes without fluxNamespace; an own agentPlatformOrganizations.kustomizationReader fails it. agent-manager's tenants.fluxNamespace (giantswarm/agent-manager#543): the Flux namespace while the reader is on and the floor of components.agent-manager.versionRange is 4.2.0-rc.20; nothing with the organizations off, no fluxNamespace or a remote target, and nothing at 4.2.0-rc.19, at a branch build's floor or at 4.2.0 widened by gitops.prereleases (an rc.20 floor keeps it there), each of which renders; an own agent-manager.tenants.fluxNamespace fails the render, saying that the chart derives it. The migrate run's reader (giantswarm/agent-manager#546): over every binding of its ServiceAccount the run may get Kustomizations and GitRepositories in exactly the GitOps namespaces and, while it reads the organization namespaces (the 3.x preflight, the 3.x cut-over, a connector move that names them; not the 2.x line without a preflight, the 3.x line after the cut-over or a remote target), agentPlatformOrganizations.fluxNamespace, through one Role <run>-flux-reader each with exactly those two get rules and its RoleBinding to the run alone; one pair where fluxNamespace is a GitOps namespace; a Flux namespace named null keeps the pair in it; none with neither value, the migration off or agent-manager off. model-manager's organizations.fluxNamespace (giantswarm/model-manager#602): the Flux namespace with the organizations on, no remote target and a floor of components.model-manager.versionRange of 2.2.0-rc.29; nothing with the organizations off, no fluxNamespace or a remote target, and nothing at 2.2.0-rc.28, at a branch build's floor or at 2.2.0 widened by gitops.prereleases, each of which renders; an own equal value renders, one that differs fails the render naming the key. Needs PyYAML. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-kustomization-reader.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-policyexception-userinfo
verify-policyexception-userinfo: ## Assert no Kyverno PolicyException of the meta or connectivity chart matches on user info (subjects, roles, clusterRoles) while background scans apply it (spec.background unset or true), which Kyverno's admission refuses (giantswarm/agent-platform#1165): every exception rendered in the values sets that turn each one on — Agent Substrate with agentPlatformOrganizations off and on, the pgvector ImageVolume, model serving, the meta chart's ci-values with agentPlatformOrganizations off and on and its CSI companion per preset — and every template that renders a PolicyException renders one in some set; the fixture tests/fixtures/policyexception-userinfo-background.yaml fails it, naming its two refused exceptions and their fields, and only them. Needs PyYAML. HELM selects the binary.
	@echo "====> $@ ($(CHART_DIR) $(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-policyexception-userinfo.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@if python3 tests/verify-policyexception-userinfo.py --manifest tests/fixtures/policyexception-userinfo-background.yaml >$(VERIFY_TMP)/vpu-neg.out 2>&1; then \
		echo "FAIL: the fixture of the refused shape passes"; exit 1; fi
	@grep -q 'userinfo-background-default (.*): background unset (true) with spec.match.any\[1\].subjects$$' $(VERIFY_TMP)/vpu-neg.out || { cat $(VERIFY_TMP)/vpu-neg.out; echo "FAIL: user info with background unset is not named"; exit 1; }
	@grep -q 'userinfo-background-true (.*): background true with spec.match.all\[0\].roles, spec.match.all\[0\].clusterRoles$$' $(VERIFY_TMP)/vpu-neg.out || { cat $(VERIFY_TMP)/vpu-neg.out; echo "FAIL: user info with background true is not named"; exit 1; }
	@if grep -qE 'userinfo-background-false|no-userinfo' $(VERIFY_TMP)/vpu-neg.out; then cat $(VERIFY_TMP)/vpu-neg.out; echo "FAIL: an exception Kyverno admits is named"; exit 1; fi
	@echo "ok: $@"

.PHONY: verify-tenant-credentials
verify-tenant-credentials: ## Assert Substrate's credential provider follows agentPlatformOrganizations.enabled (giantswarm/agent-platform#1041, #1268): off, the substrate release carries the two static namespacePolicies and the switch changes nothing else in its values but the readers' namespaces; on, an ownNamespaceSelector entry on agent-platform.giantswarm.io/organization and the same selector as allowedNamespaceSelector on the ate-golden entry, and the platform public namespace public-agents by name (an atespace entry of its own, in ate-golden's allowedNamespaces; giantswarm/giantswarm#39639); an installation's own policies stay, an ate-golden entry is added when none exists, a derived entry is not repeated (an own public-agents entry stands), and an ate-golden allowedNamespaceSelector on other namespaces fails the render naming the key; the Substrate chart the meta chart renders against writes both entries into its policy file and grants list/watch on namespaces. Needs PyYAML. HELM selects the binary. Network: gsoci.azurecr.io.
	@echo "====> $@ ($(CHART_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-tenant-credentials.py $(CHART_DIR)
	@echo "ok: $@"

.PHONY: verify-tenant-modelconfigs
verify-tenant-modelconfigs: ## Assert the render of an organization's own ModelConfig (giantswarm/agent-platform#759, #1268): with agentPlatformOrganizations.enabled off, neither agent-platform-tenant-model-routing nor agent-platform-tenant-secret-creation renders and the modelconfig-llm-routing policies bind the kagent namespace only; on, both (Fail, Deny) select every organization namespace but kagent, the routing policy carries each listener provider's block and URL, the Secret policy asks the authorizer on creations outside the tenant-credential- prefix, no writer is excepted from the key rule, and each modelconfig-llm-routing policy (Ignore) gets a binding for the organizations' namespaces and one for the platform public namespace public-agents by name (giantswarm/giantswarm#39639); with a serving model-manager and no OpenAI entry in llmRouting.models, OpenAI is served at the listener's /v1 and filled in, in the organizations' namespaces only; the render fails with llmRouting off and without the modelconfig-llm-routing policy (llmRouting.modelConfigPolicy.enabled off, or MutatingAdmissionPolicy not served). Needs PyYAML. HELM selects the binary.
	@echo "====> $@ ($(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-tenant-modelconfigs.py $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-default-model-config
verify-default-model-config: ## Assert the charts declare no model (giantswarm/giantswarm-platform-manager#789): the meta chart writes providers: false into the kagent release on every render (so the kagent chart renders no default-model-config), forwards no meta-only key to the kagent or connectivity release, and both charts fail the render naming kagent.providers, kagent.defaultModelConfig (meta) and kagent.modelConfigs, pointing at ModelConfig objects declared in GitOps; the connectivity chart renders no ModelConfig.
	@echo "====> $@ ($(CHART_DIR), $(CONNECTIVITY_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@HELM="$(HELM)" python3 tests/verify-default-model-config.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-kagent-login-public-paths
verify-kagent-login-public-paths: ## Assert kagent's oauth2-proxy serves the sign-in page without a session and nothing else (giantswarm/agent-platform#989): the skip-auth arguments the kagent HelmRelease carries, the same in the connectivity chart's values, admit /login, /env-config.js, /favicon.svg and the Vite bundle under /assets/, and refuse the app's pages, /api and anything deeper under /assets/. Needs PyYAML.
	@echo "====> $@ ($(CHART_DIR))"
	@python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed (apt: python3-yaml, pip: pyyaml)"; exit 1; }
	@python3 tests/verify-kagent-login-public-paths.py $(CHART_DIR) $(CONNECTIVITY_DIR)
	@echo "ok: $@"

.PHONY: verify-scenarios
verify-scenarios: ## Assert the ATS scenario inputs (tests/ats/scenarios.py) and the `make e2e` values overlay (tests/e2e_overlay.py) offline: the kind and eks defaults, every refusal naming its variable, the derived muster base URL, the base-URL --set, and the overlay's shapes.
	@echo "====> $@"
	@python3 tests/verify-scenarios.py
	@echo "the ATS scenario inputs verified."

.PHONY: verify-oauth-browser
verify-oauth-browser: ## Check ATS consent and password form handling without a cluster.
	@python3 -m unittest discover -s tests/ats -p 'test_oauth_browser.py'

# A cap must apply with and without image-volume extensions, and installations
# must be able to size it independently or retain the upstream default.
.PHONY: verify-postgres-wal
verify-postgres-wal:
	@mkdir -p $(VERIFY_TMP)
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_PG) >$(VERIFY_TMP)/vpg-wal.yaml
	@python3 tests/verify-postgres-wal.py $(VERIFY_TMP)/vpg-wal.yaml 4GB
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_PG) --set postgres.vector.enabled=true --set postgres.vector.extensionImage.reference=gsoci.azurecr.io/giantswarm/pgvector:0.8.2-18-bookworm --set postgres.maxSlotWalKeepSize=2GB >$(VERIFY_TMP)/vpg-wal.yaml
	@python3 tests/verify-postgres-wal.py $(VERIFY_TMP)/vpg-wal.yaml 2GB pgvector
	@$(HELM) template t $(CONNECTIVITY_DIR) $(WIRING_PG) --set postgres.vector.enabled=true --set postgres.vector.extensionImage.reference=gsoci.azurecr.io/giantswarm/pgvector:0.8.2-18-bookworm --set postgres.maxSlotWalKeepSize=null >$(VERIFY_TMP)/vpg-wal.yaml
	@python3 tests/verify-postgres-wal.py $(VERIFY_TMP)/vpg-wal.yaml absent pgvector

	@set -eu; for value in default 2GB null -1; do \
	  override=""; expected="$$value"; \
	  case "$$value" in default) expected=4GB ;; null) override="--set postgres.maxSlotWalKeepSize=null"; expected=-1 ;; *) override="--set-string postgres.maxSlotWalKeepSize=$$value" ;; esac; \
	  $(HELM) template t $(CHART_DIR) $(WIRING_PG) $$override --set postgres.vector.enabled=true --set postgres.vector.extensionImage.reference=gsoci.azurecr.io/giantswarm/pgvector:0.8.2-18-bookworm >$(VERIFY_TMP)/vpg-wal-meta.yaml; \
	  python3 tests/verify-postgres-wal.py --connectivity-values $(VERIFY_TMP)/vpg-wal-meta.yaml >$(VERIFY_TMP)/vpg-wal-values.yaml; \
	  $(HELM) template t $(CONNECTIVITY_DIR) --namespace agent-platform $(FLEET_APIS) -f $(VERIFY_TMP)/vpg-wal-values.yaml >$(VERIFY_TMP)/vpg-wal.yaml; \
	  python3 tests/verify-postgres-wal.py $(VERIFY_TMP)/vpg-wal.yaml "$$expected" pgvector; \
	done

.PHONY: verify-manager-grant-broker-egress
verify-manager-grant-broker-egress: ## Assert cluster/model manager grant brokers are reachable on their HTTPS origin and port in both policy flavors, and reject Service aliases.
	@mkdir -p $(VERIFY_TMP)
	@set -eu; for component in cluster-manager model-manager; do \
	  for flavor in cilium kubernetes; do \
	    for endpoint in 'https://muster.ci.example.com:8443/oauth/token' 'https://203.0.113.10:8443/oauth/token' 'https://[2001:db8::10]:8443/oauth/token'; do \
	      python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set components.cluster-manager.enabled=true --set networkPolicy.flavor=$$flavor --set $$component.github.enabled=true --set-string "$$component.github.tokenExchange.tokenEndpoint=$$endpoint" >$(VERIFY_TMP)/manager-grant-egress.yaml; \
	      policy_name="agent-platform-connectivity-$$component-egress"; [ "$$component" != model-manager ] || policy_name=model-manager; \
	      awk "/^  name: $$policy_name$$/,/^---/" $(VERIFY_TMP)/manager-grant-egress.yaml >$(VERIFY_TMP)/manager-grant-policy.yaml; \
	      grep -q '8443' $(VERIFY_TMP)/manager-grant-policy.yaml || { cat $(VERIFY_TMP)/manager-grant-policy.yaml; exit 1; }; \
	      case "$$endpoint" in \
	        *muster.ci*) if [ "$$flavor" = cilium ]; then grep -Eq 'matchName: "?muster.ci.example.com"?' $(VERIFY_TMP)/manager-grant-policy.yaml; else grep -q 'cidr: 0.0.0.0/0' $(VERIFY_TMP)/manager-grant-policy.yaml; fi ;; \
	        *203.0.113*) grep -q '203.0.113.10/32' $(VERIFY_TMP)/manager-grant-policy.yaml ;; \
	        *2001:db8*) grep -q '2001:db8::10/128' $(VERIFY_TMP)/manager-grant-policy.yaml ;; \
	      esac; \
	    done; \
	  done; \
	  for endpoint in 'http://muster.ci.example.com/oauth/token' 'https://muster/oauth/token' 'https://muster.agent-platform.svc.cluster.local/oauth/token'; do \
	    if python3 tests/render_model_manager_policy.py --helm "$(HELM)" template t $(CONNECTIVITY_DIR) $(MANAGERS_ON) --set components.cluster-manager.enabled=true --set-string "$$component.github.tokenExchange.tokenEndpoint=$$endpoint" >$(VERIFY_TMP)/manager-grant-refused.log 2>&1; then echo "FAIL: $$component accepts $$endpoint"; exit 1; fi; \
	    grep -q "$$component.github.tokenExchange.tokenEndpoint" $(VERIFY_TMP)/manager-grant-refused.log; \
	  done; \
	done

.PHONY: verify-s3-retention
verify-s3-retention: ## Assert AWS backup and snapshot stores retain their bucket and security controls in managed and observe-only modes; exercise the remediation script's guards.
	@$(HELM) template t $(CONNECTIVITY_DIR) $(PG_XP_AWS) -f $(SUBSTRATE_STORE_CI) --set kagent.harness.snapshotLocation= >$(VERIFY_TMP)/s3-retention.yaml
	@bash tests/verify-s3-retention.sh $(VERIFY_TMP)/s3-retention.yaml managed
	@$(HELM) template t $(CONNECTIVITY_DIR) $(PG_XP_AWS) -f $(SUBSTRATE_STORE_CI) --set kagent.harness.snapshotLocation= --set postgres.backup.crossplane.observeOnly=true --set kagent.harness.snapshotStore.crossplane.observeOnly=true >$(VERIFY_TMP)/s3-retention-observe.yaml
	@bash tests/verify-s3-retention.sh $(VERIFY_TMP)/s3-retention-observe.yaml observe
	@bash tests/verify-orphan-s3-public-access-block.sh

# --- verify-all --------------------------------------------------------------
# Every offline assertion of this repository in one target, which is what CI
# runs. The list is read out of this file, so a new verify-* target reaches CI
# by existing; nothing names the set twice.
#
# Network: a few of these resolve a component chart (gsoci.azurecr.io;
# ghcr.io for the CloudNativePG chart). Some need PyYAML. Each target's own help line says so.
VERIFY_MK := $(lastword $(MAKEFILE_LIST))
# Every target this file defines, less verify-all itself and the ones another
# verify target already chains as a prerequisite.
VERIFY_ALL_DEFINED := $(sort $(shell sed -n 's/^\(verify-[a-z0-9-]*\):.*/\1/p' $(VERIFY_MK)))
VERIFY_CHAINED := $(sort $(shell sed -n 's/^verify-[a-z0-9-]*: *\(verify-.*\)$$/\1/p' $(VERIFY_MK)))
# verify-release-floors and verify-release-stable are the tag pipeline's, not
# branch assertions: a branch renders against UNRELEASED and RENDER_AGAINST by
# design (giantswarm/agent-platform#624) and may follow release candidates.
VERIFY_RELEASE_ONLY := verify-release-floors verify-release-stable
VERIFY_TARGETS := $(filter-out verify-all $(VERIFY_CHAINED) $(VERIFY_RELEASE_ONLY),$(VERIFY_ALL_DEFINED))

# Explicit opt-in: local `make verify-all` always runs the complete set.
VERIFY_SHARD_INDEX ?= 0
VERIFY_SHARD_TOTAL ?= 1

.PHONY: verify-runner
verify-runner: ## Assert verify-all's shard coverage, private scratch directories and failure propagation.
	@python3 tests/verify-runner.py

.PHONY: verify-credential-api
verify-credential-api:
	@CHART_DIR="$(CHART_DIR)" HELM="$(HELM)" bash tests/verify-credential-api.sh

.PHONY: verify-all
verify-all: ## Run every verify-* target, or one VERIFY_SHARD_INDEX of VERIFY_SHARD_TOTAL isolated CI shards, with wall-clock timings.
	@python3 tests/run-verify.py --make "$(MAKE)" \
		--shard-index "$(VERIFY_SHARD_INDEX)" --shard-total "$(VERIFY_SHARD_TOTAL)" $(VERIFY_TARGETS)
