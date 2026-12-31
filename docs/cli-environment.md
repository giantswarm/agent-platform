# Workspace CLI configuration

With `workspaces.enabled`, the platform configures git, gh and glab through the
existing upstream `Harness.spec.env` mechanism. The default and additional
Harnesses receive only inert credential values. Git receives a credential
helper. A configured GitHub provider adds gh's token value; a configured GitLab
provider adds glab's token, OAuth mode, HTTPS git protocol and host. Unconfigured
providers add no CLI defaults. The explicit git protocol preserves HTTPS
cloning; glab's default is SSH.
The Go ADK also needs the generic declared-shell-environment implementation
tracked by kagent-dev/kagent#3002; native Harnesses already receive their declared
environment.

The gateway's Session grant, actor binding, destination, path and authorization
header decide real credential access. These environment values grant nothing.
Keep model, MCP, source-artifact and per-turn gateway bindings independently.

`kagent.harness.env` and each `kagent.harnesses[].env` override defaults by name.
Customize the canonical `GH_TOKEN` and `GITLAB_TOKEN` entries when changing
token values; another variable name does not replace those defaults.
Empty values stay empty. One configured GitLab provider supplies its host,
including a non-default port. With no GitLab provider, no GitLab values are
added. With multiple GitLab hosts, every Harness must explicitly select its
`GITLAB_HOST`; use separate Harness configurations for distinct default hosts.
An `http://` GitLab provider also sets `GLAB_API_PROTOCOL=http`; a Harness that
selects its own `GITLAB_HOST` sets the matching protocol itself.

All git settings share one variable, `GIT_CONFIG_PARAMETERS`, as `'key'='value'`
pairs separated by a space (git 2.31 or later; `git -c` hands its settings on in
the same variable and adds to it). They are one unit: any explicit
`GIT_CONFIG_*` entry replaces all git defaults, so custom configuration that
still needs the inert credential helper declares it, in `GIT_CONFIG_PARAMETERS`
or with a consistent `GIT_CONFIG_COUNT`, which takes two variables per setting.

Git also gets a commit-msg hook, `agent-trailers`, defined in git configuration
(`hook.agent-trailers.event` and `hook.agent-trailers.command`, git 2.54 or later;
older git ignores the keys). In a Session it adds `Agent-Session: <id>` to every
commit, the Session id taken from the actor name kagent projects at
`/run/kagent/identity/name`, so a commit leads back to its Session in kagent
and to its traces (`gen_ai.conversation.id`). Outside a Session it changes
nothing. With `git.trailers.coAuthorEmail` set to the email of the GitHub App's
bot account (`<bot user id>+<app slug>[bot]@users.noreply.github.com`, the bot
user's id from `GET /users/<app slug>[bot]`) it also adds
`Co-authored-by: <Harness> <email>` (`Co-authored-by: claude <email>`); the
`Agent-Session` trailer identifies the agent. GitHub shows the App as the commit's co-author. The person stays the commit's
author. `git commit --no-verify` skips the hook; `git.trailers.enabled: false`
renders no hook.

## The variables an actor has room for

Substrate accepts at most 32 environment variables per actor, and kagent sets
most of them itself. An Agent whose runtime revision has more is not Ready
(`runtime revision has 34 environment variables; Substrate supports at most 32`):
it stays on its last working revision, and a new Agent does not start.

| Harness | Set by kagent, telemetry on | Set by this chart, GitHub provider | Free |
|---|---|---|---|
| `kagent` (Go ADK) | 25 | 3 | 4 |
| `claude` | 26 | 2 | 4 |
| `codex` | 23 | 2 | 7 |
| BYO (`omp`) | 23 | 2 | 7 |

What is free pays for the entries of `kagent.harness.env` and
`kagent.harnesses[].env`, one variable per private skill credential and one for
the Session's toolchains. A model that needs more than one key, such as Bedrock
with static credentials, takes more as well.
A GitLab provider takes five variables, six over HTTP. With telemetry on, a
GitHub and a GitLab provider together exceed the limit on the `kagent` and
`claude` Harnesses. `make verify-kagent-harness` counts the variables with a
GitHub provider.

```yaml
kagent:
  harnesses:
    - name: claude
      runtime: claude
      snapshotLocation: s3://snapshots/claude
      env:
        - name: GITLAB_HOST
          value: gitlab.example.com
```

Tool binaries come from digest-pinned toolchains. Image binaries precede mounted
tools on PATH, so a proof of a pinned CLI selects its mounted absolute path.
The platform adds no additional OAuth sign-in for attachments; the GitHub upload
service restriction is independent of ordinary git and API requests.
