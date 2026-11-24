#!/usr/bin/env python3
"""Refuse to commit keys, credentials and tokens.

    scripts/check-secrets.py                 # every tracked file
    scripts/check-secrets.py --staged        # what is about to be committed
    scripts/check-secrets.py --self-test     # prove the rules still fire

Run as a pre-commit hook (`scripts/install-hooks.sh`) and in CI.

This exists because `keys/` sat in this repo for a month holding `qe.pub` and
`stormcos.pub` with a README promising that every image baked them in as
`storm`'s `authorized_keys`. They were public keys, so nothing leaked — but
nothing installed them either, and nobody noticed in either direction. A key
in a tree is a claim about access, and an unchecked claim is the one people
plan around.

The rule this enforces is simple: key material belongs in a secrets manager,
an environment variable or an untracked file, never in git. It is a poor place
for a secret specifically because removing one does not remove it — the
history keeps it, and a leak found at commit time costs a rewrite while one
found later costs a rotation.

False positives are expected in a repo that *documents* authentication.
`# allow-secret: <reason>` on the line, or in ALLOWLIST below for a path,
exempts it and says why.
"""

import argparse
import base64
import hashlib
import math
import os
import random
import re
import subprocess
import sys

# Paths that may legitimately contain something that looks like a credential.
# Each needs a reason: an allowlist nobody can read is an allowlist that grows.
ALLOWLIST = (
    ("scripts/check-secrets.py", "the patterns themselves, and the self-test"),
    ("docs/AUTH.md", "documents the login system's token format"),
)

# A test key printed in every openssl/ssh manual ever written is still a key
# shape; what makes a finding real is that it is *here*. So the rules are
# about shape, and the allowlist is about intent.
RULES = (
    # (name, regex, why it matters)
    ("private key",
     re.compile(rb"-----BEGIN (?:RSA |DSA |EC |OPENSSH |PGP |ENCRYPTED )?PRIVATE KEY"),
     "a private key in git is compromised the moment the repo is cloned"),
    ("ssh public key",
     re.compile(rb"\bssh-(?:rsa|ed25519|dss)\s+AAAA[0-9A-Za-z+/]{20,}"),
     "a public key is an access claim: it grants login wherever it is installed"),
    ("ssh certificate",
     re.compile(rb"\b(?:ecdsa|ssh)-[a-z0-9-]+-cert-v01@openssh\.com\s+AAAA"),
     "an ssh certificate authorises login"),
    ("AWS access key id",
     re.compile(rb"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"),
     "an AWS key id, usually next to its secret"),
    ("GitHub token",
     re.compile(rb"\b(?:ghp|gho|ghu|ghs|ghr)_[0-9A-Za-z]{36,}\b|\bgithub_pat_[0-9A-Za-z_]{22,}\b"),
     "a GitHub token grants whatever the account can do"),
    ("Slack token",
     re.compile(rb"\bxox[baprs]-[0-9A-Za-z-]{10,}\b"),
     "a Slack token"),
    ("kubeconfig client key",
     re.compile(rb"client-key-data:\s*[A-Za-z0-9+/=]{40,}"),
     "an embedded kubeconfig client key is cluster-admin in a file"),
    ("JSON web token",
     re.compile(rb"\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b"),
     "a signed JWT is a bearer credential until it expires"),
    ("PKCS#12 / PFX",
     re.compile(rb"^\x30\x82.{2}\x02\x01\x03", re.S),
     "a PKCS#12 bundle carries a private key"),
)

# `name = "value"` where the name says credential and the value is not obviously
# a placeholder. Kept separate from RULES because it needs the entropy test:
# `password = ""` and `token = "<your token>"` are documentation, not secrets.
ASSIGNMENT = re.compile(
    rb"""(?ix)
    \b(pass(?:word|wd)?|secret|token|api[_-]?key|access[_-]?key|
       private[_-]?key|client[_-]?secret|auth[_-]?token|bearer)
    \b \s* [:=] \s*
    ["']?([^\s"',;)}\]]{8,})["']?
    """)

# A path to a credential, or an issue reference: never the credential itself.
NOT_A_VALUE = re.compile(rb"^(?:/[\w./-]+|\$\{\w+:-/[\w./-]+\}?|[\w.-]+#\d+)$")

# Values that are plainly not a credential.
PLACEHOLDER = re.compile(
    rb"""(?ix)
    ^(
      (?:x|\*|\.|_|-|0|placeholder|example|sample|changeme|redacted|elided|
         your|my|the|some|none|null|nil|true|false|empty|unset|todo|fixme|
         \$\{?[a-z_]+\}?|<[^>]*>|%[sd]|\{\{?[a-z_.]+\}?\}|
         env:.*|file:.*|secret(?:ref)?:.*|hash|argon2.*|\$argon2.*|
         sha256:?.*|[0-9a-f]{64}|[0-9a-f]{40}|[0-9a-f]{7,12})
    )$
    """)

# File types whose contents are not reviewable text and whose shape is checked
# by the binary rules only.
SKIP_EXT = {".png", ".jpg", ".jpeg", ".gif", ".ico", ".pdf", ".woff", ".woff2",
            ".ttf", ".otf", ".zip", ".gz", ".xz", ".bz2", ".tar", ".img",
            ".qcow2", ".iso", ".efi", ".ko", ".so", ".rlib", ".wasm"}

# Extensions that are key material by name, whatever is inside them.
KEY_EXT = {".pem", ".key", ".p12", ".pfx", ".jks", ".keystore", ".asc", ".gpg", ".ppk"}
KEY_NAME = re.compile(r"(?i)(^|[/_.-])(id_(?:rsa|dsa|ecdsa|ed25519)|"
                      r"authorized_keys|known_hosts|\.netrc|\.pgpass|"
                      r"credentials|kubeconfig)($|[/_.-])")

ALLOW_INLINE = re.compile(rb"#\s*allow-secret:|//\s*allow-secret:|<!--\s*allow-secret:")

MAX_BYTES = 4 * 1024 * 1024


def entropy(b: bytes) -> float:
    """Shannon bits per byte. A real token is near-random; a word is not."""
    if not b:
        return 0.0
    counts = {}
    for c in b:
        counts[c] = counts.get(c, 0) + 1
    n = len(b)
    return -sum((c / n) * math.log2(c / n) for c in counts.values())


def allowlisted(path: str) -> str:
    for p, why in ALLOWLIST:
        if path == p or path.startswith(p.rstrip("/") + "/"):
            return why
    return ""


def tracked_files(staged: bool):
    if staged:
        cmd = ["git", "diff", "--cached", "--name-only", "--diff-filter=ACM"]
    else:
        cmd = ["git", "ls-files"]
    out = subprocess.run(cmd, capture_output=True, text=True, check=True).stdout
    return [p for p in out.splitlines() if p]


def content(path: str, staged: bool) -> bytes:
    """The bytes that would be committed, which are not the bytes on disk.

    A `git add` followed by an edit leaves a working tree that differs from the
    index. Scanning the file would then clear a commit that still carries the
    secret — the check would be reading something the commit does not contain.
    """
    if staged:
        r = subprocess.run(["git", "show", f":{path}"], capture_output=True)
        return r.stdout if r.returncode == 0 else b""
    try:
        with open(path, "rb") as f:
            return f.read(MAX_BYTES)
    except (OSError, IOError):
        return b""


def scan(path: str, data: bytes):
    """Yield (line_no, rule, detail) for everything wrong with one file."""
    _, ext = os.path.splitext(path)

    if ext.lower() in KEY_EXT:
        yield (0, "key file", f"a {ext} file is key material by extension")
        return
    if KEY_NAME.search(path):
        yield (0, "key file", "the filename names an ssh/credential file")
        return
    if ext.lower() in SKIP_EXT:
        for name, rx, why in RULES:
            if rx.search(data[:8192]):
                yield (0, name, why)
        return

    for n, line in enumerate(data.split(b"\n"), 1):
        if len(line) > 4096 or ALLOW_INLINE.search(line):
            continue
        for name, rx, why in RULES:
            if rx.search(line):
                yield (n, name, why)
        m = ASSIGNMENT.search(line)
        if m:
            val = m.group(2)
            if PLACEHOLDER.match(val):
                continue
            # Where a credential is kept, not the credential (#206): an
            # absolute path, or a shell default that is one
            # (`${BOOT_OK_TOKEN:-/run/stormblock/engine/api_token}`), and an
            # issue reference (`token: rustkube-node#145`).
            if NOT_A_VALUE.match(val):
                continue
            # base64/hex of real length and real randomness, or a long
            # printable run that is not a sentence.
            if len(val) >= 16 and entropy(val) >= 3.6 and b" " not in val:
                yield (n, "credential assignment",
                       f"{m.group(1).decode()} = a {len(val)}-byte "
                       f"high-entropy value ({entropy(val):.1f} bits/byte)")


# A fixed pseudo-random 32 bytes, base64'd: what a real API key looks like.
# Built once and reused, because `random.Random(7)` *inside* a comprehension
# re-seeds on every iteration and yields the same byte 32 times — which is a
# repeating pattern with low entropy, correctly ignored by the rule, and it
# read as the rule being broken.
_rng = random.Random(7)
FAKE_TOKEN = base64.b64encode(bytes(_rng.getrandbits(8) for _ in range(32)))

SELF_TEST = [
    ("private key", b"-----BEGIN OPENSSH PRIVATE KEY-----\nabc\n", True),
    ("ssh pubkey", b"ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIL" + b"A" * 20 + b" qa@box", True),
    ("aws", b'aws_access_key_id = AKIAIOSFODNN7EXAMPLE', True),
    ("github", b"token: ghp_" + b"a" * 36, True),
    # Assembled, not committed whole, so the repo's own secret sweep has no
    # JWT to find (stormcentral#1679, #1559); the scanner still sees one here.
    ("jwt", b"Authorization: Bearer " + b".".join([b"eyJhbGciOiJIUzI1NiJ9", b"eyJzdWIiOiIxMjM0NTY3ODkwIn0", b"abcdefghijk"]), True),
    ("kubeconfig", b"    client-key-data: " + b"QUJDRA" * 10, True),
    # Real randomness, fixed so the test is deterministic. An earlier fixture
    # repeated three bytes twelve times: base64 of a repeating pattern has low
    # entropy, the rule correctly ignored it, and the test called that a bug.
    ("real token assign", b'api_key = "' + FAKE_TOKEN + b'"', True),
    # Must NOT fire:
    ("placeholder", b'password = "changeme"', False),
    ("env ref", b'token = "${GITHUB_TOKEN}"', False),
    ("empty", b'secret = ""', False),
    ("angle", b'api_key = "<your-key-here>"', False),
    ("sha", b'secret = "' + hashlib.sha256(b"").hexdigest().encode() + b'"', False),
    ("argon2 hash", b'password_hash = "$argon2id$v=19$m=19456,t=2,p=1$c29tZXNhbHQ$aaaa"', False),
    ("prose", b"The token is issued by the IMDS endpoint and expires.", False),
    ("allowed", b'api_key = "' + FAKE_TOKEN + b'"  # allow-secret: fixture', False),
]


def self_test() -> int:
    bad = 0
    for name, data, should_fire in SELF_TEST:
        fired = list(scan("t.txt", data))
        if bool(fired) != should_fire:
            bad += 1
            print(f"  FAIL  {name}: expected {'a finding' if should_fire else 'no finding'}, "
                  f"got {fired}")
        else:
            print(f"  ok    {name}")
    # And the key-by-name rules.
    for path, should_fire in (("deploy/tls.pem", True), ("keys/qe.pub", False),
                              ("home/.ssh/id_rsa", True), ("src/main.rs", False)):
        fired = list(scan(path, b"nothing to see"))
        if bool(fired) != should_fire:
            bad += 1
            print(f"  FAIL  path {path}: expected {should_fire}, got {fired}")
        else:
            print(f"  ok    path {path}")
    print(f"\n{'FAILED' if bad else 'all rules fire as specified'}")
    return 1 if bad else 0


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--staged", action="store_true",
                    help="scan what is staged for commit, not the working tree")
    ap.add_argument("--self-test", action="store_true",
                    help="check the rules still fire, and still do not misfire")
    args = ap.parse_args()

    if args.self_test:
        return self_test()

    findings = []
    for path in tracked_files(args.staged):
        why = allowlisted(path)
        if why:
            continue
        for line_no, rule, detail in scan(path, content(path, args.staged)):
            findings.append((path, line_no, rule, detail))

    if not findings:
        return 0

    print("Refusing: key material or credentials in "
          f"{'the staged changes' if args.staged else 'tracked files'}.\n",
          file=sys.stderr)
    for path, line_no, rule, detail in findings:
        where = f"{path}:{line_no}" if line_no else path
        print(f"  {where}", file=sys.stderr)
        print(f"      {rule} — {detail}", file=sys.stderr)
    print("""
git is a poor place for a credential: removing one does not remove it, because
the history keeps it. Found now this costs an amended commit; found later it
costs a rotation.

  - move it to an environment variable, a secrets manager, or an untracked file
  - add the path to .gitignore so it cannot come back
  - if it is genuinely not a secret, say why: `# allow-secret: <reason>` on the
    line, or add the path to ALLOWLIST in scripts/check-secrets.py
""", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
