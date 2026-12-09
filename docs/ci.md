# CI

| Pipeline | When | What it runs |
| --- | --- | --- |
| CircleCI `test-ingress-modes` | Every pull request | `make verify-all`: every render assertion, including `verify-components-charts` and `verify-examples`. |
| CircleCI `verify-release-floors` | Every release tag, before the charts are pushed | `make verify-release-stable`: a stable `vX.Y.Z` is refused while a default component range or customer BOM pin admits release candidates (an rc floor, a `-0` bound or a `*-0` wildcard bypasses `gitops.prereleases: false`; a BOM pin is read in any YAML form, and one the gate cannot read fails it), unless `gitops.prereleases` is true; a release candidate tag passes. Then `make verify-release-floors`: the strict run of `verify-components-charts`, which refuses a range or a BOM pin that resolves to no published chart. |
| GitHub Actions `component-render-schedule` | Every six hours, and by hand | The component render below, against `main` and published releases. |

Component renders use Helm 3.18.5 to enforce `unevaluatedProperties` in bundled schemas. Committed golden renders keep Helm 3.17.3, which `make pinned-helm` resolves separately.

## Scheduled component render

Each `components.*.versionRange` floats within its major, so a component release changes what an already published agent-platform release installs, without any agent-platform commit. The pull request and tag pipelines run before that component release and cannot see it.

[`component-render-schedule`](../.github/workflows/component-render-schedule.yaml) closes that gap. Every six hours it checks out `main` and the latest patch of the five highest minor releases, resolves every component range the way Flux does today, pulls the charts, and renders each one with the values the meta chart forwards to it. Each ref runs its own targets, with its own values:

- `main`: `make verify-components-charts verify-examples`
- a release tag: `make verify-release-floors verify-examples`

This catches a component that refuses the forwarded values: a closed values schema that no longer accepts a key, a `fail` guard in a template, a required value the meta chart does not set. It does not catch components that render but do not work together, or anything that only shows on a running cluster.

To render other refs, run the workflow by hand with the `refs` input, for example `gh workflow run component-render-schedule.yaml -f refs="v4.175.1"`.

### When an issue opens

A failing ref opens the issue *agent-platform release `<version>` chart doesn't render* (or *agent-platform main branch chart doesn't render*), labelled `team/bumblebee`, mentioning the team. The issue says which kind of failure it is:

- **A component refuses the forwarded values.** Installations that reconcile that release into the new component version fail. It names the component, the version its range resolved to and the refusal.
- **The `unreleased` annotation is stale** (`main` only). A component the annotation waits for is now published: run `make sync-unreleased` on `main`. Installations are not affected.
- **The check could not finish**, for example on a setup or registry failure. It does not mean installations fail; look at the run.

A later failing run comments only when the failure changed. The next passing run closes the issue, and so does the next scheduled run once the ref is no longer rendered (a newer patch or minor took its place, or it was rendered by hand).

When a component refuses the values, respond in one of these ways:

- Fix the meta chart on `main`: forward values the new component accepts, or cap the range below the breaking version. Then release a patch, and when an older minor that installations still run is affected, a patch of that minor too.
- Have the component restore what it removed in a patch release, when the refusal is a breaking change inside a major.
