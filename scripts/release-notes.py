#!/usr/bin/env python3
"""Release notes from what actually changed, per source.

A release records the commit of every component it was built from. The
previous release records its own. The difference between those two, per
repository, *is* the release — so the notes are read out of the repos rather
than written from memory.

    scripts/release-notes.py --version 10.97
    scripts/release-notes.py --version 10.97 --since 10.96 --out notes.md

**Written from the commits, not from a person's recollection of the week.**
Notes assembled by hand leave out the fix nobody thought was interesting, and
that is reliably the one somebody is looking for six weeks later when they
ask which release it landed in.

Anything the tool cannot know — why a change matters, what an operator should
do — belongs at the top, and `--preamble` puts it there.
"""

import argparse
import json
import os
import subprocess
import sys
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from _release_meta import components_of, version_key  # noqa: E402

ENGINE = os.environ.get("STORMBLOCK_ENGINE", "http://forge.g16.lo:9090")

# Where each component's source lives. The build knows these as *_SRC; this
# takes the same default so the two do not need to be kept in step by hand.
def src_for(name, roots):
    for r in roots:
        p = os.path.join(r, name)
        if os.path.isdir(os.path.join(p, ".git")):
            return p
    return None


def get(path):
    with urllib.request.urlopen(f"{ENGINE}/api/v1{path}", timeout=30) as r:
        return json.loads(r.read().decode())


def release_versions():
    """Every release version, oldest first.

    The listing carries a `components` field that is a *count* of manifest
    entries, not the component map — a name collision with what a release
    records. The map is only on the single-release GET, so detail is fetched
    for the releases actually needed rather than read off the listing.
    """
    d = get("/releases")
    items = d.get("items", d if isinstance(d, list) else [])
    return sorted((str(r.get("version", "")) for r in items if r.get("version")),
                  key=version_key)


def release_detail(version):
    """One release, with its component map derived from its manifest."""
    d = get(f"/releases/{version}")
    rel = d.get("release", d)
    components, _ = components_of(rel.get("manifest"))
    return {
        "version": version,
        "created": d.get("created", ""),
        "components": components,
    }


def build_detail(version, build_root):
    """A release's components read from a build that has not been published.

    Notes are an *input* to `compose-release.py --notes`, so for the release
    being cut there is nothing on the engine to read yet — asking for it is
    the chicken-and-egg that made these notes get written by hand. The build
    manifest is the same data the publish will post, provenance column and
    all, so the notes describe exactly what is about to ship rather than what
    shipped last time.
    """
    tsv = os.path.join(build_root, "build", "manifest.tsv")
    if not os.path.isfile(tsv):
        print(f"no build manifest at {tsv}", file=sys.stderr)
        return None
    manifest = []
    for line in open(tsv, encoding="utf-8"):
        parts = line.rstrip("\n").split("\t")
        if len(parts) < 5 or parts[0] in ("build", "dirty"):
            continue
        manifest.append({"name": parts[1], "provenance": parts[4]})
    components, _ = components_of(manifest)
    return {"version": version, "created": "", "components": components}


def log_between(src, old, new):
    """Commits in `src` between two points, newest first.

    Merges are dropped: a merge commit says two branches met, which is not a
    change anybody is looking for in release notes.
    """
    if not src or not old or not new or old == new:
        return []
    try:
        r = subprocess.run(
            ["git", "-C", src, "log", "--no-merges", "--pretty=format:%h\t%s",
             f"{old}..{new}"],
            capture_output=True, text=True, timeout=30)
        if r.returncode != 0:
            return []
        return [tuple(l.split("\t", 1)) for l in r.stdout.splitlines() if "\t" in l]
    except Exception:
        return []


# Conventional-commit types, in the order a reader cares about them.
SECTIONS = [
    ("fix", "Fixed"),
    ("feat", "Added"),
    ("perf", "Performance"),
    ("refactor", "Changed"),
    ("docs", "Documentation"),
    ("test", "Tests"),
    ("chore", "Maintenance"),
    ("build", "Build"),
]


def classify(subject):
    head = subject.split(":", 1)[0].strip().lower()
    head = head.split("(", 1)[0].strip()
    for t, _ in SECTIONS:
        if head == t:
            return t
    if head.startswith("breaking"):
        return "fix"
    return "other"


def main():
    ap = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--version", required=True, help="the release to describe")
    ap.add_argument("--since", help="the release to compare against (default: the one before)")
    ap.add_argument("--roots", default=os.environ.get("STORM_SRC_ROOTS", "/root:.."),
                    help="colon-separated directories holding the source repos")
    ap.add_argument("--build-root",
                    help="read this release's components from a build that has not "
                         "been published yet (the manifest under <root>/build), so "
                         "the notes can be written before compose-release.py needs them")
    ap.add_argument("--preamble", help="a file whose contents go above the generated part")
    ap.add_argument("--out", help="write here instead of stdout")
    ap.add_argument("--by-component", action="store_true",
                    help="group by repository rather than by kind of change")
    args = ap.parse_args()

    roots = [r for r in args.roots.split(":") if r]
    versions = release_versions()
    if args.version not in versions and not args.build_root:
        print(f"no release {args.version}", file=sys.stderr)
        return 1
    if args.since:
        if args.since not in versions:
            print(f"no release {args.since}", file=sys.stderr)
            return 1
        prev_v = args.since
    elif args.version in versions:
        i = versions.index(args.version)
        if i == 0:
            print(f"no earlier release to compare {args.version} against", file=sys.stderr)
            return 1
        prev_v = versions[i - 1]
    elif versions:
        # An unpublished release compares against the newest published one.
        prev_v = versions[-1]
    else:
        print("no published release to compare against", file=sys.stderr)
        return 1
    cur = build_detail(args.version, args.build_root) if args.build_root \
        else release_detail(args.version)
    if cur is None:
        return 1
    prev = release_detail(prev_v)
    if not cur["components"]:
        print(f"{args.version} records no component commits — built before they were",
              file=sys.stderr)
        return 1

    lines = []
    if args.preamble and os.path.isfile(args.preamble):
        lines.append(open(args.preamble, encoding="utf-8").read().rstrip())
        lines.append("")

    lines.append(f"{args.version} — what changed since {prev['version']}")
    lines.append("")

    per_component, by_kind, missing, unchanged = {}, {}, [], []
    for name, c in sorted(cur["components"].items()):
        new = c.get("commit")
        old = (prev["components"].get(name) or {}).get("commit")
        if old == new:
            unchanged.append(name)
            continue
        src = src_for(name, roots)
        if not src:
            missing.append(f"{name} ({old or '?'} → {new})")
            continue
        commits = log_between(src, old, new)
        if not commits:
            missing.append(f"{name} ({old or '?'} → {new})")
            continue
        per_component[name] = (old, new, commits)
        for sha, subject in commits:
            by_kind.setdefault(classify(subject), []).append((name, sha, subject))

    if not per_component and not missing:
        lines.append("Nothing changed: every component is at the commit the previous")
        lines.append("release was built from.")
    elif args.by_component:
        for name, (old, new, commits) in per_component.items():
            lines.append(f"## {name}  {old}..{new}")
            lines.append("")
            for sha, subject in commits:
                lines.append(f"- {subject}  ({sha})")
            lines.append("")
    else:
        for t, title in SECTIONS + [("other", "Other")]:
            if t not in by_kind:
                continue
            lines.append(f"## {title}")
            lines.append("")
            for name, sha, subject in by_kind[t]:
                # The type prefix is in the heading now; repeating it in every
                # line is noise.
                body = subject.split(":", 1)[1].strip() if ":" in subject else subject
                lines.append(f"- **{name}** — {body}  ({sha})")
            lines.append("")

    lines.append("## Built from")
    lines.append("")
    for name, c in sorted(cur["components"].items()):
        old = (prev["components"].get(name) or {}).get("commit")
        moved = "" if old == c["commit"] else f"  (was {old or 'absent'})"
        lines.append(f"- {name} `{c['commit']}`{moved}")
    if missing:
        lines.append("")
        lines.append("Components whose history could not be read here "
                     "(no checkout, or a commit this clone does not have):")
        for m in missing:
            lines.append(f"- {m}")

    text = "\n".join(lines).rstrip() + "\n"
    if args.out:
        open(args.out, "w", encoding="utf-8").write(text)
        print(f"wrote {args.out} ({len(text.splitlines())} lines)")
    else:
        sys.stdout.write(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
