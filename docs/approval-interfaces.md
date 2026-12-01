# Approval interfaces and upstream gates

Backstage owns the integrated approval UI. Muster owns request ownership, the displayed digest,
expiry and one-time decisions. kagent retains its existing A2A pause/resume path. Changing the
portal's approval transport does not require changing the conversation protocol.

## Current interface

The portal backend calls `core_approval_get` and `core_approval_decide` through Muster's MCP
`call_tool`. These are application tools carried by standard MCP, not an upstream approval
exchange. They accept an approval ID, and for a decision, `approve` or `decline` plus the current
display digest. Their structured results contain `view`, `status`, or `refusal`.

The authenticated person must own the request. The OAuth client must be in
`approval.trustedClients`. The backend also presents its current projected ServiceAccount token,
audience `muster`, in `X-Muster-Approval-Client`. Muster reviews it with Kubernetes TokenReview and
a namespaced LocalSubjectAccessReview allowing `decide` on `toolapprovals.muster.giantswarm.io`.
Only the portal backend's ServiceAccount belongs in the decider RoleBinding. Agent credentials,
organization principals, delegated identities and credentials with an acting party cannot decide.

The workload proof belongs only to the current HTTP request. Never put it in tool arguments,
MCP metadata, shared client caches or downstream MCP requests. The portal must bind the supplied
person token to its signed-in user and submit a decision only after that person's click.
Kubernetes is an explicit platform dependency; the workload header is an application convention,
not an OAuth delegation standard. This interface does not claim cryptographic human presence.

Deploy the MCP approval tools in Muster before upgrading the portal transport. Keep the existing
HTTP endpoints for other consumers. The portal must not retry a refused, missing or hidden MCP
tool through those endpoints. An older installation can use the existing **Open in Muster**
browser approval path. OAuth sign-in, URL elicitation and A2A events keep their existing roles.

## Adoption gates

| Work | Upstream mechanism | Evidence before adopting |
| --- | --- | --- |
| Muster Tasks | [mcp-go Tasks PR](https://github.com/mark3labs/mcp-go/pull/987), SEP-2663 | Stable release contains the reviewed merge; resolved consumer version is pinned; real wire tests exercise task results, ownership, updates and cancellation. |
| Runtime Tasks | [Python ADK extension seam](https://github.com/google/adk-python/issues/6826); Go ADK `mcptoolset` lifecycle | Each packaged runtime negotiates the Tasks extension, persists the remote task ID, follows terminal results, suspends for typed URL input, resumes without replaying the side effect and propagates cancellation. A newer SDK alone is insufficient. |
| kagent bridge | [URL relay](https://github.com/kagent-dev/kagent/issues/3499) and [implementation](https://github.com/kagent-dev/kagent/pull/3500) | MCP Tasks to A2A to portal preserves URL mode, request and elicitation IDs. Decline, cancel, duplicate answers and foreign owners are exercised. Inbound Tasks support does not prove outbound runtime support. |
| Push completion | [Go SDK subscriptions](https://github.com/modelcontextprotocol/go-sdk/issues/1559) | A task-ID subscription is acknowledged and receives the matching task notification, including reconnect and authorization isolation. Polling readiness is a separate gate. |
| Separate approval client | [Human versus client confirmation](https://github.com/modelcontextprotocol/modelcontextprotocol/issues/3589) | An accepted upstream contract defines decision authority, user/request ownership and continuation. Tasks updates or elicitation acceptance alone do not authenticate a human. |
| OAuth | Existing resource-bound access-token migration | Every MCP hop rejects wrong-resource replay. Neither Tasks nor sender-constrained credentials substitutes for resource/audience validation. |

Record the specification revision, upstream commit, stable release, resolved dependency, runtime
image digest and passing protocol evidence for each adopted gate. Verify automatic resume after
independent browser completion, late Done, decline and cancellation through the existing
completion work. Keep browser approval available until the entire runtime path passes.
