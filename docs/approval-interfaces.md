# Approval interfaces and upstream gates

Backstage owns the integrated approval UI. Muster owns request ownership, the displayed digest,
expiry and one-time decisions. kagent retains its existing A2A pause/resume path. Changing the
portal's approval transport does not require changing the conversation protocol.

## Approval interface

This interface requires releases containing [Muster #2000](https://github.com/giantswarm/muster/pull/2000)
and [Backstage #3672](https://github.com/giantswarm/backstage/pull/3672). Release and deployment
evidence belongs in [the rollout issue](https://github.com/giantswarm/giantswarm/issues/39677).

The portal backend sends the standard MCP [`tools/call`](https://modelcontextprotocol.io/specification/2026-07-28/server/tools#calling-tools)
method to invoke Muster's `call_tool` dispatcher, selecting `core_approval_get` or
`core_approval_decide` in its arguments. All three tool names are Muster application APIs;
MCP defines no approval method by those names. The approval tools accept an approval ID, and
for a decision, `approve` or `decline` plus the current display digest. Their `structuredContent`
contains `view`, `status`, or `refusal`; a refusal sets `isError: true`.

The authenticated person must own the request. The OAuth client must be in
`approval.trustedClients`. The backend also presents its current projected ServiceAccount token,
audience `muster`, in `X-Muster-Approval-Client`. Muster reviews it with Kubernetes TokenReview and
a namespaced LocalSubjectAccessReview allowing `decide` on `toolapprovals.muster.giantswarm.io`.
Only the portal backend's ServiceAccount belongs in the decider RoleBinding. Agent credentials,
organization principals, delegated identities and credentials with an acting party cannot decide.
`toolapprovals.muster.giantswarm.io` names a synthetic RBAC permission, not a stored Kubernetes
resource or CRD.

The projected ServiceAccount bearer token belongs only to the current HTTP request. Never put it
in tool arguments, MCP metadata, shared client caches or downstream MCP requests. The portal must
bind the supplied person token to its signed-in user and submit a decision only after that person's click.
Kubernetes is an explicit platform dependency; the workload header is an application convention,
not an OAuth delegation standard. The projected token is a bearer credential reviewed by
Kubernetes, not a sender-constrained OAuth token or cryptographic proof of a human click.
`approval.trustedClients` names clients identified from validated credentials, never the
self-declared MCP `clientInfo`.

The display digest binds a decision to the approval view returned by Muster. It is an application
integrity check, not an OAuth token, signature or proof that the person saw the view.

The current platform accepts forwarded Dex ID tokens. That compatibility profile does not meet
the MCP authorization requirements for resource-bound access tokens and does not become compliant
by moving decisions onto MCP. [The access-token migration](https://github.com/giantswarm/giantswarm/issues/39584)
must satisfy [MCP token handling](https://modelcontextprotocol.io/specification/2026-07-28/basic/authorization#token-handling)
and RFC 8707 at every MCP resource, including Muster and downstream connectors.

Deploy the MCP approval tools in Muster before upgrading the portal transport. Keep the existing
HTTP endpoints for other consumers. The portal must not retry a refused, missing or hidden MCP
tool through those endpoints. An older installation can use the existing **Open in Muster**
browser approval path. OAuth sign-in, URL elicitation and A2A events keep their existing roles.

## Adoption gates

| Work | Upstream mechanism | Evidence before adopting |
| --- | --- | --- |
| Muster Tasks | [mcp-go Tasks PR](https://github.com/mark3labs/mcp-go/pull/987), SEP-2663 | Stable release contains the reviewed merge; resolved consumer version is pinned; real wire tests exercise task results, ownership, updates and cancellation. |
| Runtime Tasks | [Python ADK extension seam](https://github.com/google/adk-python/issues/6826); [Go ADK `mcptoolset`](https://github.com/google/adk-go/tree/main/tool/mcptoolset) | Each packaged runtime negotiates the Tasks extension, persists the remote task ID, follows terminal results, suspends for typed URL input, resumes without replaying the side effect and propagates cancellation. A newer SDK alone is insufficient. |
| Runtime URL elicitation relay | [URL relay](https://github.com/kagent-dev/kagent/issues/3499) and [Go ADK runtime implementation](https://github.com/kagent-dev/kagent/pull/3500) | The Go ADK runtime preserves URL mode and continuation state through A2A pause/resume. Claude and Codex runtimes, UI rendering and subagent forwarding require their own released implementations and protocol evidence. This relay does not establish outbound runtime Tasks support. |
| Inbound kagent MCP Tasks bridge | [Controller bridge follow-up](https://github.com/giantswarm/giantswarm/issues/39678), after [the URL HITL contract](https://github.com/kagent-dev/kagent/pull/3500) | A separate upstream controller implementation preserves standalone and embedded URL requests from A2A through `tasks/get` and typed responses through `tasks/update`, including request and elicitation IDs and caller ownership. Decline, cancel, duplicate answers and foreign owners are exercised. URL `accept` must not resume an unfinished interaction or grant approval authority. This bridge is independent of outbound runtime Tasks support. |
| Push completion | [Go SDK subscriptions](https://github.com/modelcontextprotocol/go-sdk/issues/1559) | A task-ID subscription is acknowledged and receives the matching task notification, including reconnect and authorization isolation. Polling readiness is a separate gate. |
| Separate approval client | [Human versus client confirmation](https://github.com/modelcontextprotocol/modelcontextprotocol/issues/3589) | An accepted upstream contract defines decision authority, user/request ownership and continuation. Tasks updates or elicitation acceptance alone do not authenticate a human. |
| MCP authorization | [Resource indicators, RFC 8707](https://www.rfc-editor.org/rfc/rfc8707.html#section-2); [access-token migration](https://github.com/giantswarm/giantswarm/issues/39584) | Every MCP hop uses access tokens intended for that resource and rejects wrong-resource replay. Neither Tasks nor sender-constrained credentials substitutes for resource/audience validation. |

Neither URL relay nor inbound MCP Tasks bridge adoption blocks the portal's existing A2A path.

Record the specification revision, upstream commit, stable release, resolved dependency, runtime
image digest and passing protocol evidence for each adopted gate. Verify automatic resume after
independent browser completion, late Done, decline and cancellation through the existing
[completion work](https://github.com/giantswarm/giantswarm/issues/39568). Keep browser approval
available until the entire runtime path passes. Tasks use the negotiated
[`io.modelcontextprotocol/tasks` extension](https://modelcontextprotocol.io/extensions/tasks/overview);
task lifecycle messages do not confer decision authority.
