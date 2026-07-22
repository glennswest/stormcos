#!/bin/bash
# build-edition-layer.sh — assemble layers/edition/kubernetes (OpenShift shape).
#
# Node agents (kubelet, kube-proxy, cadvisor) = static-musl binaries + the
# systemd units their repos ship, enabled in multi-user.target. Control plane
# (kube-apiserver, controller-manager, scheduler, etcd) = kubelet-managed
# static-pod manifests referencing the containerized images. The composer
# then flattens base -> driver -> this edition layer into the erofs root.
#
# Binaries are consumed as static musl so they run on the Rocky base
# regardless of build-host glibc. Run on a Linux host with the sibling repos
# built (cargo build --release --target x86_64-unknown-linux-musl).
#
# Usage: ./scripts/build-edition-layer.sh [layers-dir] [projects-root]

set -euo pipefail

LAYERS_DIR="${1:-layers}"
PROJ="${2:-$HOME/projects}"
ED="$LAYERS_DIR/edition/kubernetes"
MT="x86_64-unknown-linux-musl"
# Runtime image ref for the static-pod manifests: the preloaded store, NOT an
# external registry. The node references localhost/… only (OpenShift-shape:
# images are embedded, never pulled at boot). Must match imagestore::local_ref,
# which stores each recipe image under this same localhost/ path.
IMG="localhost/glennswest"

echo "Assembling edition layer into $ED ..."
rm -rf "$ED"
mkdir -p "$ED"/usr/bin "$ED"/usr/lib/systemd/system \
         "$ED"/etc/systemd/system/multi-user.target.wants \
         "$ED"/etc/kubernetes/manifests

# --- node agents: static-musl binaries + their systemd units ---
install -D -m0755 "$PROJ/rustkube-node/target/$MT/release/kubelet"    "$ED/usr/bin/kubelet"
install -D -m0755 "$PROJ/rustkube-node/target/$MT/release/kube-proxy" "$ED/usr/bin/kube-proxy"
install -D -m0755 "$PROJ/cadvisor/target/$MT/release/cadvisor"        "$ED/usr/bin/cadvisor"

for svc in rustkube-node/deploy/systemd/kubelet.service \
           rustkube-node/deploy/systemd/kube-proxy.service \
           cadvisor/deploy/systemd/cadvisor.service; do
    b="$(basename "$svc")"
    cp "$PROJ/$svc" "$ED/usr/lib/systemd/system/$b"
    ln -sf "/usr/lib/systemd/system/$b" "$ED/etc/systemd/system/multi-user.target.wants/$b"
done

# --- control plane: kubelet static-pod manifests (OpenShift shape) ---
# hostNetwork + system-node-critical, image + command; args/certs are rendered
# by the control-plane bring-up (kubeadm/MCO-equivalent) into /etc/kubernetes.
gen_pod() {
    local name="$1" image="$2" bin="$3" data="${4:-}"
    {
        cat <<YAML
apiVersion: v1
kind: Pod
metadata:
  name: $name
  namespace: kube-system
  labels:
    tier: control-plane
    component: $name
spec:
  hostNetwork: true
  priorityClassName: system-node-critical
  containers:
    - name: $name
      image: $image
      command: ["/usr/bin/$bin"]
      volumeMounts:
        - name: k8s-config
          mountPath: /etc/kubernetes
          readOnly: true
YAML
        [ -n "$data" ] && cat <<YAML
        - name: data
          mountPath: $data
YAML
        cat <<YAML
  volumes:
    - name: k8s-config
      hostPath: { path: /etc/kubernetes }
YAML
        [ -n "$data" ] && cat <<YAML
    - name: data
      hostPath: { path: $data, type: DirectoryOrCreate }
YAML
    } > "$ED/etc/kubernetes/manifests/$name.yaml"
    return 0
}

gen_pod kube-apiserver          "$IMG/rustkube-apiserver:latest"          kube-apiserver
gen_pod kube-controller-manager "$IMG/rustkube-controller-manager:latest" kube-controller-manager
gen_pod kube-scheduler          "$IMG/rustkube-scheduler:latest"          kube-scheduler
gen_pod etcd                    "$IMG/fastetcd:v0.5.2"                    fastetcd  /var/lib/etcd

echo "Done:"
echo "  binaries:   $(ls "$ED/usr/bin" | tr '\n' ' ')"
echo "  units:      $(ls "$ED/etc/systemd/system/multi-user.target.wants" | tr '\n' ' ')"
echo "  staticpods: $(ls "$ED/etc/kubernetes/manifests" | tr '\n' ' ')"
