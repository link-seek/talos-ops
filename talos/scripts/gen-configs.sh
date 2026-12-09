#!/usr/bin/env bash
# Generate talos-ops machine configs from nodes.yaml + patches + secrets.
# Env: TALOS_SECRETS_B64 (base64 of talosctl gen secrets output), OUT_DIR
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"; cd "$ROOT"
: "${TALOS_SECRETS_B64:?TALOS_SECRETS_B64 required}"
TS_AUTHKEY="${TS_AUTHKEY:-}"; export TS_AUTHKEY
CP_TS_HOSTNAME="ops-hw-cn9-cp1"
EDGE_TS_HOSTNAME="ops-oci-tky-edge1"
OUT_DIR="${OUT_DIR:-out}"; mkdir -p "$OUT_DIR"
printf '%s' "$TALOS_SECRETS_B64" | base64 -d > "$OUT_DIR/secrets.yaml"
trap 'rm -f "$OUT_DIR/secrets.yaml"' EXIT
S="$(cat talos/schematic-id)"; V="$(cat talos/version)"
common=(--with-secrets "$OUT_DIR/secrets.yaml" --talos-version "$V" --kubernetes-version 1.37.1
  --install-image "factory.talos.dev/metal-installer/$S:$V"
  --config-patch @talos/patches/common.yaml --config-patch @talos/patches/installer.yaml
  --config-patch @talos/patches/kubespan-l1.yaml --config-patch @talos/patches/network.yaml
  --config-patch @talos/patches/extension-tailscale.yaml)
TS_HOSTNAME="$CP_TS_HOSTNAME" talosctl gen config talos-ops https://192.168.1.69:6443 "${common[@]}" --install-disk /dev/vda \
  --config-patch-control-plane @talos/patches/cp-endpoint.yaml \
  --config-patch-control-plane @talos/patches/cp-node.yaml \
  --output-types controlplane --output "$OUT_DIR/cp.yaml" --force
talosctl machineconfig patch "$OUT_DIR/cp.yaml" --patch @talos/patches/post-cp.yaml --output "$OUT_DIR/cp.yaml"
TS_HOSTNAME="$EDGE_TS_HOSTNAME" talosctl gen config talos-ops https://192.168.1.69:6443 "${common[@]}" --install-disk /dev/sda \
  --config-patch-worker @talos/patches/edge-endpoint.yaml \
  --config-patch-worker @talos/patches/edge-node.yaml \
  --output-types worker --output "$OUT_DIR/edge.yaml" --force
talosctl gen config talos-ops https://192.168.1.69:6443 --with-secrets "$OUT_DIR/secrets.yaml" \
  --talos-version "$V" --kubernetes-version 1.37.1 --output-types talosconfig --output "$OUT_DIR/talosconfig" --force
echo "generated $OUT_DIR/{cp.yaml,edge.yaml,talosconfig}"
