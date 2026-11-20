#!/usr/bin/env python3
"""Make the shipped projects (deploy/manifests/08-projects.yaml) on a test apiserver.

  projects-ns.py <apiserver URL> <CA file> <bearer>

The node-service identities live in their projects (#1240), so a test that
applies a component's manifest needs the project's Namespace first, as
manifests.d's order (08- first) gives a node. One that exists already is fine.
"""
import json
import ssl
import sys
import urllib.error
import urllib.request

import yaml

url, ca, token = sys.argv[1:4]
ctx = ssl.create_default_context(cafile=ca)
# The tests' own throwaway CA has no keyUsage extension, which Python 3.13+
# refuses by default (VERIFY_X509_STRICT); curl in the same tests takes it. The
# chain is still verified against that CA.
ctx.verify_flags &= ~ssl.VERIFY_X509_STRICT
for d in yaml.safe_load_all(open("deploy/manifests/08-projects.yaml")):
    if not d:
        continue
    req = urllib.request.Request(f"{url}/api/v1/namespaces", data=json.dumps(d).encode(), method="POST",
                                 headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"})
    try:
        urllib.request.urlopen(req, context=ctx, timeout=20)
    except urllib.error.HTTPError as e:
        if e.code != 409:
            raise SystemExit(f"projects-ns: {d['metadata']['name']}: HTTP {e.code}: {e.read()[:200]!r}")
