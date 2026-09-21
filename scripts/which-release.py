#!/usr/bin/env python3
"""Which release carries a commit — the question asked after every incident.

A release records the commit of every component it was built from. This asks
the inverse: given a fix, which releases have it.

    scripts/which-release.py stormblock 7b5a50f     # releases at or after it
    scripts/which-release.py --of 10.96             # what 10.96 was built from
    scripts/which-release.py --components           # every component, every release

**It answers from the release records, not from git.** A commit being an
ancestor of `main` says it was merged; it does not say any image was built
from it, and the gap between those two is where "the fix is in, why is it
still broken" lives. What matters is which bytes a node actually booted.
"""

import argparse
import json
import os
import subprocess
import sys
import urllib.request

ENGINE = os.environ.get("STORMBLOCK_ENGINE", "http://forge.g16.lo:9090")


def get(path):
    with urllib.request.urlopen(f"{ENGINE}/api/v1{path}", timeout=30) as r:
        return json.loads(r.read().decode())


def version_key(v):
    try:
        return [int(x) for x in str(v).split(".")]
    except ValueError:
        return [0]


def releases(limit=None):
    """Every release, newest first, with its component map.

    The listing has a `components` field that is a *count* of manifest
    entries, not the component map — the map is only on the single-release
    GET. So the listing gives the versions and each is fetched for detail,
    newest first, which is also the order somebody reads the answer in.
    """
    d = get("/releases")
    items = d.get("items", d if isinstance(d, list) else [])
    versions = sorted((str(r.get("version", "")) for r in items if r.get("version")),
                      key=version_key, reverse=True)
    if limit:
        versions = versions[:limit]
    out = []
    for v in versions:
        try:
            d = get(f"/releases/{v}")
        except Exception:
            continue
        rel = d.get("release", d)
        comps = rel.get("components")
        out.append({
            "version": v,
            "created": d.get("created", ""),
            # Releases built before this was recorded have none.
            "components": comps if isinstance(comps, dict) else {},
            "conflicts": rel.get("component_conflicts") or {},
        })
    return out


def contains(repo, commit, cwd=None):
    """Is `commit` an ancestor of the one a release was built from?

    Needs the repo to hand, because only git can answer it. Without one this
    falls back to an exact prefix match, which is honest but weaker: it finds
    the release built from exactly that commit and not the later ones that
    also contain it.
    """
    def cmp(built):
        if built.startswith(commit) or commit.startswith(built):
            return True
        if not cwd:
            return False
        try:
            r = subprocess.run(
                ["git", "-C", cwd, "merge-base", "--is-ancestor", commit, built],
                capture_output=True, timeout=15)
            return r.returncode == 0
        except Exception:
            return False
    return cmp


def main():
    ap = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("repo", nargs="?", help="component name, e.g. stormblock")
    ap.add_argument("commit", nargs="?", help="the commit to look for")
    ap.add_argument("--of", metavar="VERSION", help="what one release was built from")
    ap.add_argument("--components", action="store_true", help="every component in every release")
    ap.add_argument("--src", help="path to the repo, so ancestry can be used rather than equality")
    ap.add_argument("--limit", type=int, default=40,
                    help="how many releases back to look (each is one request)")
    args = ap.parse_args()

    rs = releases(args.limit)
    if not rs:
        print("no releases", file=sys.stderr)
        return 1

    if args.of:
        r = next((x for x in rs if x["version"] == args.of), None)
        if not r:
            print(f"no release {args.of}", file=sys.stderr)
            return 1
        print(f"{r['version']}  {r['created'][:19]}")
        if not r["components"]:
            print("  no component metadata — built before this was recorded")
            return 0
        for name, c in sorted(r["components"].items()):
            mark = "  ⚠ two commits" if name in r["conflicts"] else ""
            print(f"  {name:<24} {c['commit']}{mark}")
        return 0

    if args.components:
        names = sorted({n for r in rs for n in r["components"]})
        print(f"{'release':<10}" + "".join(f"{n[:13]:<15}" for n in names))
        for r in rs[:20]:
            row = "".join(f"{r['components'].get(n, {}).get('commit', '-')[:13]:<15}" for n in names)
            print(f"{r['version']:<10}{row}")
        return 0

    if not (args.repo and args.commit):
        ap.print_help()
        return 2

    src = args.src or (f"../{args.repo}" if os.path.isdir(f"../{args.repo}") else None)
    match = contains(args.repo, args.commit, src)
    how = "ancestry" if src else "exact match only (pass --src for ancestry)"
    print(f"releases carrying {args.repo}@{args.commit}  [{how}]")
    found = 0
    for r in rs:
        built = r["components"].get(args.repo, {}).get("commit")
        if not built:
            continue
        if match(built):
            print(f"  {r['version']:<8} built from {built}  {r['created'][:19]}")
            found += 1
    if not found:
        print("  none — the fix is committed but no release carries it")
    return 0


if __name__ == "__main__":
    sys.exit(main())
