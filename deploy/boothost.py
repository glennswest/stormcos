#!/usr/bin/env python3
"""Point boothost/<tag> at a published release, and prove it.

    python3 deploy/boothost.py C2NR0Q2 11.36

Exits 0 only after reading the synonym back and finding the new label.
Uses compose-release.py's set_boothost, so there is one implementation.
"""
import importlib.util
import os
import sys

here = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("compose", os.path.join(here, "compose-release.py"))
compose = importlib.util.module_from_spec(spec)
spec.loader.exec_module(compose)

if len(sys.argv) != 3:
    sys.exit(__doc__)
tag, version = sys.argv[1], sys.argv[2]
engine = compose.Engine(os.environ.get("STORMBLOCK_ENGINE", "http://forge.g16.lo:9090"))
compose.set_boothost(engine, tag, f"stormcos-sno-{version}", version)
