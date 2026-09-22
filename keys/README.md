# keys/

Public keys baked into stormcos images at build time.

## qe.pub — the QE access key

Every stormcos image bakes `qe.pub` as `storm`'s `authorized_keys`, so QA (and
operators) can always reach a booted node over SSH as `storm`, with passwordless
`sudo` to root. `PermitRootLogin` stays `no` — you come in as `storm` and `sudo`.

- **Public key** lives here (source of truth), committed to the repo.
- **Private key** is held by the build/QA box (`/root/.ssh/stormcos-qe` on the
  builder), never committed.
- **How it reaches a node is currently unspecified.** `build-base-rootfs.sh`
  read this file into `/home/storm/.ssh/authorized_keys` in the base layer;
  that script built the superseded systemd/erofs image and has been removed.
  Nothing in the golden build (`stormpump/docs/goldens.md`) has taken the job
  over, so this key is committed and documented but not installed anywhere.

### Overrides

- `STORMCOS_DEBUG_SSH_KEYS` (newline-separated) replaces the baked keys for a
  build (e.g. a developer's own key).
- `STORMCOS_NO_QE_KEY=1` bakes **no** access key — for hardened/production
  images that must not carry the shared QE key.

This is a "for now" access model: one shared QE key across all images. It will
be replaced by per-cluster provisioning (install-config.yaml / Ignition-style
key injection) — see stormcos install-config work.

## stormcos.pub — the standard stormcos build-access key

The standard SSH key for reaching **build VMs** (clones of the golden template)
as the `storm` user with passwordless sudo. The golden template's cloud-init
creates `storm` and authorizes this key, so every build clone is reachable at
`ssh -i <stormcos-key> storm@<clone-ip>`.

- **Public** here (committed).
- **Private** is held by the build coordinator (not committed); the build
  managers point their `ssh_key` at it.

Distinct from `qe.pub`, which is baked into *node* images for QA access to a
booted node. This one is for the *build* infrastructure.
