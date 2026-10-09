# Glossary: what users see, and what it is underneath (#253)

Owner, 2026-10-03: "can we get rid of the term golden. There registry images,
just like in openshift. Goldens a unerlying technology. … cow as well. cows is
a underlying tech. … No change in how things work, but how we present them."

**Rule:** a user-facing surface (UI, CLI, user docs, release notes, the
user-facing fields of an API) says the left column. Code, internals,
engineering docs and debug logs may say the right one.

**Names (owner, 2026-10-04, stormconsole#79):** "When we rebuild switch to the
new name. without golden. … Golden names are not the manifest, the sha is the
manifest."
- **New images are named without `golden-`:** `<component>-<sha12>`, shown as
  `registry/<component>:<sha12>` (stormcentral#389). Builds already print that
  form beside the old one.
- **Existing names stay and are still read.** Nothing already sealed is
  renamed; a release that names an old image keeps working.
- **What identifies an image is its digest**, recorded in the release manifest.
  A name and a version are labels on it.

Other internal names (`build-goldens.sh`, volume names on a slab) stay as they
are.

| users see | underneath |
|---|---|
| **image** (a registry image), named `<repo>:<tag>` or `<repo>@sha256:<digest>` | a **golden**: a sealed, read-only stormblock volume on forge, `<component>-<sha12>` (formerly `golden-<component>-<hash>`) |
| **container**: what a service or pod runs in, with its own writable layer | a **CoW clone** of a golden, made by the engine and mounted as the container's root |
| **instance**: a VM's disk, made from an image | a CoW clone of a VM image's golden |
| **volume** / **PVC**: data that outlives a container | a clone of a sealed, pre-formatted **blank** golden |
| **the node's registry** (sbregistry): where every image on a node is listed and pulled from | the goldens on the node's slab, served by sbregistry |
| **release**: a set of image versions that ship together | a composed set of goldens plus the boot pallets |
| `registry/<component>:<version>` plus its digest | `<component>-<sha12>` from stormcentral#389 on (`golden-<component>-<sha12>` before); the digest is what a release records |

Engineering documents in this repo (`goldens.md`, `ADDING-A-COMPONENT.md`,
`RUNTIME.md`, `ARCHITECTURE.md`, `BOOT.md`, `FORGE.md`, …) describe the
mechanism and use the right-hand words. `deploy/test/user-words.sh` keeps the
left-hand words in the user-facing ones (the README's overview, `CLUSTER.md`,
`storage-story.md`, `INSTALL-CONFIG.md`, `NETWORK-TYPE.md`, `presentation.md`).

Elsewhere: stormcentral#370 (its UI, CLI and release notes), stormconsole#70
(done) and #79, stormblock-registry#65 (registry metadata parity with
OpenShift's registry and Quay), stormupdate#5 (pre-pulling a release's images
before an update, and per-image data policy with migration hooks).
