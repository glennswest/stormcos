#!/usr/bin/env bash
# The #81 rule, checked from off the node:
#   every listener is TLS, and nothing answers anonymously but health.
#
#   NODE=192.168.30.2 deploy/test/check-security.sh
#   sc-build 'NODE=192.168.30.2 deploy/test/check-security.sh'
#
# Every TCP port on NODE is scanned, so a new listener is checked without
# anyone adding it here. Each open port is then asked, with no credentials:
#   - does it speak TLS?                      no  -> FAIL (plaintext)
#   - is its certificate from the node CA?    no  -> FAIL (the issuer must be
#     the apiserver's issuer; a self-signed certificate fails here)
#   - does a data path answer 2xx?            yes -> FAIL (anonymous)
#     data paths: /, /metrics, /api, /api/v1/processes, /api/v1/logs
#     (a redirect or an HTML shell to a login counts only if the API behind
#     it answers too; health paths are never asked)
# ssh (22) is exempt: it is key-only by construction, and not HTTP.
# ALLOW="80 4240" exempts ports on purpose; each exemption is printed.
#
# docs/SECURITY.md is the inventory, and names the issue behind each gap.
# Exit 1 on any FAIL.
set -uo pipefail
NODE="${NODE:?set NODE to the address of the node}"
exec python3 - "$NODE" "${ALLOW:-}" << 'PY'
import asyncio, http.client, socket, ssl, sys

node, allow = sys.argv[1], {int(p) for p in sys.argv[2].split()}
EXEMPT = {22: "ssh, key-only"}
DATA = ["/", "/metrics", "/api", "/api/v1/processes", "/api/v1/logs?limit=1"]

async def scan():
    sem, open_ = asyncio.Semaphore(800), []
    async def one(p):
        async with sem:
            try:
                _, w = await asyncio.wait_for(asyncio.open_connection(node, p), 0.5)
                w.close()
                open_.append(p)
            except Exception:
                pass
    await asyncio.gather(*(one(p) for p in range(1, 65536)))
    return sorted(open_)

def tls(port):
    ctx = ssl.create_default_context()
    ctx.check_hostname, ctx.verify_mode = False, ssl.CERT_NONE
    try:
        with socket.create_connection((node, port), 3) as s, ctx.wrap_socket(s) as t:
            cert = t.getpeercert(binary_form=True)
            return True, cert
    except Exception:
        return False, None

def issuer(der):
    # The issuer DN, from the DER, without a crypto library: the CN of the
    # issuer is what differs (node CA vs rcgen self-signed).
    if not der:
        return None
    import subprocess
    r = subprocess.run(["openssl", "x509", "-inform", "DER", "-noout", "-issuer"],
                       input=der, capture_output=True)
    return r.stdout.decode().strip()

def anonymous(port, is_tls):
    hits = []
    for path in DATA:
        try:
            if is_tls:
                ctx = ssl.create_default_context()
                ctx.check_hostname, ctx.verify_mode = False, ssl.CERT_NONE
                c = http.client.HTTPSConnection(node, port, timeout=4, context=ctx)
            else:
                c = http.client.HTTPConnection(node, port, timeout=4)
            c.request("GET", path)
            r = c.getresponse()
            body = r.read(200)
            if 200 <= r.status < 300 and body:
                hits.append(f"{path.split('?')[0]}={r.status}")
        except Exception:
            pass
    return hits

ports = asyncio.run(scan())
node_ca = issuer(tls(6443)[1]) if 6443 in ports else None
print(f"node CA (the apiserver's issuer): {node_ca}")
bad = 0
for p in ports:
    if p in EXEMPT:
        print(f"exempt {p:<6} {EXEMPT[p]}")
        continue
    is_tls, der = tls(p)
    hits = anonymous(p, is_tls)
    problems = ([] if is_tls else ["plaintext"]) + ([f"anonymous: {' '.join(hits)}"] if hits else [])
    if is_tls and node_ca and issuer(der) != node_ca:
        problems.append(f"certificate not from the node CA ({issuer(der)})")
    if not problems:
        print(f"ok     {p:<6} TLS, nothing anonymous")
    elif p in allow:
        print(f"allow  {p:<6} {'; '.join(problems)} (ALLOW)")
    else:
        print(f"FAIL   {p:<6} {'; '.join(problems)}")
        bad += 1
print(f"== {len(ports)} open port(s), {bad} breaking the rule (docs/SECURITY.md)")
sys.exit(1 if bad else 0)
PY
