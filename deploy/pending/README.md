# Manifests waiting on their image

A manifest here names an image golden that does not exist yet. It moves into
`deploy/manifests/` in the same commit that adds its image member to
`deploy/image.toml` (member, `[[slab.golden]]`, `[mounts]`) and to stormpump's
`@@SHIPS_WITH`, once the golden has been imported. Shipped before that, its
pods would fail on every node for an image the node does not carry.

- `93-snapshot-controller.yaml` (#357): waits on the `snapshot-controller`
  pinned golden (deploy/pinned-images.txt).
