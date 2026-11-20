#!/usr/bin/env python3
"""The project (namespace) of every node service (#1020), from deploy/node/projects.toml.

  node/projects.py map          JSON {asset: namespace} for every `spec` build-goldens.sh runs
  node/projects.py namespaces   the projects, one per line, kube-system left out

The services are build-goldens.sh's `spec <name>` lines, so a service added there
gets its project by the rule without an edit here.
"""
import json
import re
import sys
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent  # deploy/


def project_of(asset: str, cfg: dict) -> str:
    named = cfg.get("project", {})
    if asset in named:
        return named[asset]
    rest = asset[len("storm"):] if asset.startswith("storm") and len(asset) > len("storm") else asset
    rest = rest.lstrip("-")
    if not re.fullmatch(r"[a-z0-9]([-a-z0-9]*[a-z0-9])?", rest):
        raise SystemExit(f"projects: {asset!r} gives no valid name ({rest!r}); name its project in projects.toml")
    return f"storm-{rest}"


def assets() -> list[str]:
    text = (ROOT / "build-goldens.sh").read_text()
    return sorted({m.group(1) for m in re.finditer(r"(?m)^spec +([a-z0-9-]+)", text)})


def main(argv: list[str]) -> int:
    cfg = tomllib.loads((ROOT / "node" / "projects.toml").read_text())
    names = assets()
    stale = sorted(set(cfg.get("project", {})) - set(names))
    if stale:
        raise SystemExit(f"projects.toml names assets build-goldens.sh does not run: {', '.join(stale)}")
    m = {a: project_of(a, cfg) for a in names}
    for ns in m.values():
        if len(ns) > 63:
            raise SystemExit(f"projects: {ns!r} is longer than a namespace may be (63)")
    what = argv[1] if len(argv) > 1 else "map"
    if what == "map":
        print(json.dumps(m, indent=2, sort_keys=True))
    elif what == "namespaces":
        for ns in sorted((set(m.values()) | set(cfg.get("extra", {}).get("namespaces", []))) - {"kube-system"}):
            print(ns)
    else:
        raise SystemExit(__doc__)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
