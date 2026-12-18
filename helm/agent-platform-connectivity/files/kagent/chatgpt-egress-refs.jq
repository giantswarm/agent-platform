# The Agents of one namespace on the ChatGPT login that do not name its
# EgressPolicy: one merge patch each, as {name, patch} lines (jq -c).
#
# Input: kubectl get -o json of the ModelConfigs, AgentTemplates
# and Agents of the namespace, in that order (jq -n with inputs). Arguments:
#   $ns      the namespace read
#   $codex   the Codex backend baseUrl of a keyless OpenAI ModelConfig on the
#            login (no trailing slash)
#   $policy  the EgressPolicy the login renders
#
# An Agent is on the login when its template (spec.template.inline, or the
# AgentTemplate spec.template.ref names) names a ModelConfig of $ns whose
# openAI.baseUrl is $codex. Its patch appends {name: $policy} to the
# egressPolicyRefs it has, preconditioned on its resourceVersion; an Agent
# that names the policy gets none. No ref is ever removed.
def local_codex($codex_models):
  (.namespace // "") as $n
  | ($n == "" or $n == $ns) and ((.name // "") as $m | $codex_models | any(.[]; . == $m));

input as $models | input as $templates | input as $agents
| [$models.items[] | select((.spec.openAI.baseUrl // "" | rtrimstr("/")) == $codex) | .metadata.name] as $codex_models
| [$templates.items[] | select(.spec.modelConfig // null | . != null and local_codex($codex_models)) | .metadata.name] as $codex_templates
| $agents.items[]
| select(
    (.spec.template.inline.modelConfig // null | . != null and local_codex($codex_models))
    or (.spec.template.ref.name // null | . as $t | . != null and ($codex_templates | any(.[]; . == $t))))
| select((.spec.egressPolicyRefs // []) | any(.[]; .name == $policy) | not)
| {name: .metadata.name,
   patch: {metadata: {resourceVersion: .metadata.resourceVersion},
           spec: {egressPolicyRefs: ((.spec.egressPolicyRefs // []) + [{name: $policy}])}}}
