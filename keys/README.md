# keys/

Public keys baked into stormcos images at build time.

## qe.pub — the QE access key

Every stormcos image bakes `qe.pub` as `storm`'s `authorized_keys`, so QA (and
operators) can always reach a booted node over SSH as `storm`, with passwordless
`sudo` to root. `PermitRootLogin` stays `no` — you come in as `storm` and `sudo`.

- **Public key** lives here (source of truth), committed to the repo.
- **Private key** is held by the build/QA box (`/root/.ssh/stormcos-qe` on the
  builder), never committed.
- `build-base-rootfs.sh` reads this file and writes it to
  `/home/storm/.ssh/authorized_keys` in the base layer.

### Overrides

- `STORMCOS_DEBUG_SSH_KEYS` (newline-separated) replaces the baked keys for a
  build (e.g. a developer's own key).
- `STORMCOS_NO_QE_KEY=1` bakes **no** access key — for hardened/production
  images that must not carry the shared QE key.

This is a "for now" access model: one shared QE key across all images. It will
be replaced by per-cluster provisioning (install-config.yaml / Ignition-style
key injection) — see stormcos install-config work.
