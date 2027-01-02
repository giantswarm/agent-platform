"""Charts a branch pins ahead of their release, served by a local OCI registry.

VERIFY_LOCAL_CHARTS=<host:port> names a plain-HTTP registry that holds charts
under the same repository paths as gsoci.azurecr.io (giantswarm/kagent/helm/kagent,
giantswarm/substrate/helm/substrate, ...): `make local-charts` packages them from
local checkouts and pushes them there. While it is set, a repository's tags are
the union of both registries', and a version only the local registry holds is
fetched from it, by the tag lists and manifests of verify-components-charts.py
and by every helm call (tests/helm-local-charts). Unset, nothing changes.

A run on local charts proves the meta chart against what those checkouts
render, not against a release: the tag pipeline (--strict) never reads it.
"""

import json
import os
import urllib.error
import urllib.request

import fluxsemver

LOCAL = os.environ.get("VERIFY_LOCAL_CHARTS", "")
REMOTE = "gsoci.azurecr.io"
_TAGS: dict[str, list[str]] = {}


def _path(url: str) -> str:
    """The repository path of an `oci://gsoci.azurecr.io/...` URL, else ""."""
    rest = url.removeprefix("oci://")
    host, _, path = rest.partition("/")
    return path if LOCAL and host == REMOTE else ""


def tags(url: str) -> list[str]:
    """The local registry's tags of the repository url names; [] when unset,
    for another registry, or for a repository it does not hold."""
    path = _path(url)
    if not path:
        return []
    if path not in _TAGS:
        try:
            with urllib.request.urlopen(f"http://{LOCAL}/v2/{path}/tags/list", timeout=10) as r:
                _TAGS[path] = json.load(r).get("tags") or []
        except urllib.error.HTTPError as e:
            if e.code != 404:
                raise
            _TAGS[path] = []
    return _TAGS[path]


def holds(url: str, version: str) -> bool:
    """Whether the local registry serves url at version: an exact tag it holds,
    or a constraint one of its tags satisfies (it holds only versions gsoci has
    not published, so the two never answer the same constraint)."""
    local = tags(url)
    if not local:
        return False
    if version in local:
        return True
    try:
        return bool(fluxsemver.resolve(local, version))
    except ValueError:
        return False


def local_url(url: str) -> str:
    """url on the local registry (`oci://<VERIFY_LOCAL_CHARTS>/<path>`)."""
    return f"oci://{LOCAL}/{_path(url)}"


def route(url: str, target: str) -> str:
    """A distribution API URL of url's repository, moved to the local registry
    when its manifest reference is a tag only the local registry holds."""
    path = _path(url)
    if not path or "/manifests/" not in target:
        return target
    ref = target.rsplit("/manifests/", 1)[1].split("?", 1)[0]
    if ref in tags(url):
        return f"http://{LOCAL}/v2/{path}/manifests/{ref}"
    return target
