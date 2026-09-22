# Keys and credentials

**Nothing that authenticates goes in git.** Enforced by
`scripts/check-secrets.py`, which runs as a pre-commit hook and in CI.

```sh
scripts/install-hooks.sh          # once per clone
scripts/check-secrets.py          # scan every tracked file
scripts/check-secrets.py --staged # what a commit would carry
scripts/check-secrets.py --self-test
```

## Why a check and not a rule

The rule already existed. What was missing was anything that noticed.

`keys/` held `qe.pub` and `stormcos.pub` for a month beside a README stating
that every stormcos image baked them in as `storm`'s `authorized_keys`, giving
QA and operators SSH to any booted node with passwordless `sudo`. Two things
were true and neither was known:

- Nothing installed them. `build-base-rootfs.sh` had done it, and that script
  built the systemd/erofs image superseded on 2026-08-23. No part of the golden
  build took the job over.
- Nothing removed them either. They sat there being a documented access path.

They were *public* keys, so no secret leaked. That is the near miss, not the
defence: the same month-long blindness applies to a private key, and the cost
then is not an edit but a rotation — git keeps what you delete, so a credential
committed once is a credential committed forever.

A key in a tree is a claim about access. An unchecked claim is the one people
plan around.

## What it refuses

Private keys, SSH public keys and certificates, AWS key ids, GitHub and Slack
tokens, embedded kubeconfig client keys, JWTs, PKCS#12 bundles; files named
like key material (`*.pem`, `*.key`, `*.p12`, `id_rsa`, `authorized_keys`,
`kubeconfig`, `.netrc`); and `password`/`token`/`secret`/`api_key` assigned a
value that is long, high-entropy and not a placeholder.

An env reference, an empty string, `changeme`, `<your-key>`, a sha256 and an
argon2 hash all pass — a repo that documents authentication has to be able to
document it. `--self-test` asserts both halves: that every rule fires, and that
none of those misfire.

## When it is wrong

It is a shape-matcher, so it will be wrong sometimes. Say why:

```
api_key = "..."   # allow-secret: fixture, this key has never been valid
```

or add the path to `ALLOWLIST` in `scripts/check-secrets.py`, which requires a
reason in the same tuple. `git commit --no-verify` bypasses the hook and is the
wrong answer to a true positive — CI runs the same check on the branch.

## Where credentials do live

Environment variables, an untracked file the deployment supplies, or a secrets
manager. Add the path to `.gitignore` in the same commit that introduces it,
not after.
