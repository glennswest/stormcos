#!/usr/bin/env python3
"""The API paths of Cilium's shipped objects, for flavour-cleanup (#1652).

    flavour-cleanup-list.py <manifests dir> > flavour-cleanup.cilium

One path per line, `/api/v1/namespaces/kube-system/configmaps/cilium-config`,
for every document of the files the apiserver golden links only in the cilium
flavour (`*-cilium-*.yaml`, `75-hubble-relay.yaml`; build-goldens.sh). Files are
taken in reverse filename order, so the workloads (7x, 6x) go before the RBAC,
config and namespace they use. The CRDs are left out, as the flavour prune
keeps them (#668). So is a custom kind whose CRD is not in the set. Made at
build time, so the node needs no YAML parser.
"""
import glob, os, sys
import yaml

d = sys.argv[1]
files = sorted(glob.glob(os.path.join(d, "*-cilium-*.yaml")) + glob.glob(os.path.join(d, "75-hubble-relay.yaml")))
docs = [(f, x) for f in files for x in yaml.safe_load_all(open(f)) if x]
plural = {x["spec"]["names"]["kind"]: (x["spec"]["group"], x["spec"]["names"]["plural"])
          for _, x in docs if x["kind"] == "CustomResourceDefinition"}
CORE = {"Namespace": "namespaces", "ServiceAccount": "serviceaccounts", "ConfigMap": "configmaps",
        "Service": "services", "Secret": "secrets"}
GROUPED = {"DaemonSet": "apps/v1/daemonsets", "Deployment": "apps/v1/deployments",
           "ClusterRole": "rbac.authorization.k8s.io/v1/clusterroles",
           "ClusterRoleBinding": "rbac.authorization.k8s.io/v1/clusterrolebindings",
           "Role": "rbac.authorization.k8s.io/v1/roles", "RoleBinding": "rbac.authorization.k8s.io/v1/rolebindings"}
out = []
for f in reversed(files):
    for _, x in [p for p in docs if p[0] == f]:
        k, m = x["kind"], x["metadata"]
        if k == "CustomResourceDefinition":
            continue
        ns = m.get("namespace")
        if k in CORE:
            base, r = "/api/v1", CORE[k]
        elif k in GROUPED:
            g, v, r = GROUPED[k].rsplit("/", 2)
            base = f"/apis/{g}/{v}"
        elif k in plural:
            group, r = plural[k]
            base = f"/apis/{x['apiVersion']}"
        else:
            sys.exit(f"flavour-cleanup-list: {os.path.basename(f)}: no path for kind {k}")
        out.append(f"{base}/namespaces/{ns}/{r}/{m['name']}" if ns else f"{base}/{r}/{m['name']}")
# The namespace last of all, once nothing in it is left to delete first.
out.sort(key=lambda p: p.startswith("/api/v1/namespaces/") and p.count("/") == 4)
print("\n".join(out))
