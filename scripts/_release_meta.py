"""Which commit of each component a release was built from.

Derived from the release's stored manifest rather than read from a field of
its own, for two reasons. The engine keeps only the fields it knows, so a
`components` map posted alongside the manifest is silently dropped — and
deriving it means every release ever published gets one, not just the ones
built after somebody thought to record it.

The manifest already carries `stormblock@7b5a50f` on every asset that came
from a repo. This is the grouping: 77 rows with repeats and 39 entries that
have no commit at all, down to one line per component.
"""

import re

# `name@commit`, and `name@commit:fulldigest` where a stamp carries both.
# Anything else is a tar digest or a container reference, which has no commit
# by nature and is not a component.
_PROV = re.compile(r"^([A-Za-z0-9_.-]+)@([0-9a-f]{7,40})\b")


def components_of(manifest):
    """`(components, conflicts)` for one release's manifest."""
    seen = {}
    for e in manifest or []:
        m = _PROV.match(str(e.get("provenance", "")))
        if not m:
            continue
        name, commit = m.group(1), m.group(2)
        seen.setdefault(name, {}).setdefault(commit, []).append(e.get("name"))

    components, conflicts = {}, {}
    for name, commits in sorted(seen.items()):
        assets = sorted(a for v in commits.values() for a in v if a)
        # Whichever commit more assets came from, when they disagree.
        commit = sorted(commits, key=lambda c: (-len(commits[c]), c))[0]
        components[name] = {"commit": commit, "assets": assets}
        if len(commits) > 1:
            # Two checkouts of one repo in one image. Real, and worth naming
            # rather than collapsing: the release cannot be described by a
            # single commit for that component.
            conflicts[name] = {c: sorted(x for x in v if x) for c, v in commits.items()}
    return components, conflicts


def version_key(v):
    try:
        return [int(x) for x in str(v).split(".")]
    except ValueError:
        return [0]
