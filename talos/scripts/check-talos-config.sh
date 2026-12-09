#!/usr/bin/env bash
# Static config checks for talos-ops. No cluster access, no secrets.
# Catches the exact class of bug that caused the 70m reboot:
#   - a system extension in the schematic without an ExtensionServiceConfig
#   - a generated config chain that forgot to include the extension patch
#   - a stale/vanilla schematic in the OCI image workflow
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"; cd "$ROOT"
fail=0
ok()  { echo "OK:   $*"; }
bad() { echo "FAIL: $*"; fail=1; }

# 1) every extension in the schematic must have an ExtensionServiceConfig patch.
python3 - <<'PY'
import yaml
s = yaml.safe_load(open("talos/schematic.yaml"))
exts = (s.get("customization", {}).get("systemExtensions", {}) or {}).get("officialExtensions", []) or []
for e in exts:
    print(str(e).split("/")[-1])
PY
for ext in $(python3 - <<'PY'
import yaml
s = yaml.safe_load(open("talos/schematic.yaml"))
exts = (s.get("customization", {}).get("systemExtensions", {}) or {}).get("officialExtensions", []) or []
for e in exts:
    print(str(e).split("/")[-1])
PY
); do
  f="talos/patches/extension-${ext}.yaml"
  if [ -f "$f" ] && grep -q 'kind: ExtensionServiceConfig' "$f" && grep -q "name: ${ext}" "$f"; then
    ok "extension ${ext} has ExtensionServiceConfig (${f})"
  else
    bad "extension ${ext} missing/invalid ExtensionServiceConfig (${f})"
  fi
done

# 2) the generator must actually include the extension patch.
if grep -q 'extension-tailscale.yaml' talos/scripts/gen-configs.sh; then
  ok "gen-configs.sh includes extension-tailscale.yaml"
else
  bad "gen-configs.sh does not include extension-tailscale.yaml"
fi

# 3) schematic-id must match the Image Factory content hash.
if command -v curl >/dev/null && command -v python3 >/dev/null; then
  ID="$(curl -fsSL -m 30 -X POST --data-binary @talos/schematic.yaml https://factory.talos.dev/schematics \
    | python3 -c 'import json,sys; print(json.load(sys.stdin).get("id",""))' 2>/dev/null || true)"
  if [ -n "$ID" ] && [ "${ID//[[:space:]]/}" = "$(tr -d '[:space:]' < talos/schematic-id)" ]; then
    ok "schematic-id matches factory (${ID:0:12}...)"
  else
    bad "schematic-id mismatch: factory=${ID:-<none>} repo=$(cat talos/schematic-id)"
  fi
else
  bad "curl/python3 missing; cannot verify schematic-id"
fi

# 4) node tailnet names must be cluster-scoped and unique.
python3 - <<'PY'
import re, sys, yaml
nodes = yaml.safe_load(open("talos/nodes.yaml"))["nodes"]
names = [str(n.get("tailscale_hostname", "")) for n in nodes]
if len(names) != len(set(names)):
    print("FAIL: duplicate tailscale_hostname: %s" % names); sys.exit(1)
for n in nodes:
    h = str(n.get("tailscale_hostname", ""))
    if not re.match(r"^ops-(hw|oci|ali)-[a-z0-9]+-(cp|wk|edge)[0-9]+$", h):
        print("FAIL: tailscale_hostname does not match ops-<cloud>-<region>-<role><n>: %r" % h); sys.exit(1)
    tag = str(n.get("tailscale_tag", ""))
    if tag not in ("tag:hw", "tag:oci", "tag:ali"):
        print("FAIL: tailscale_tag must be tag:hw/tag:oci/tag:ali: %r" % tag); sys.exit(1)
print("OK:   node tailnet names/tags: %s" % ", ".join("%s(%s)" % (n["tailscale_hostname"], n["tailscale_tag"]) for n in nodes))
PY

# 5) OCI image workflow must use the repo schematic/version, not vanilla.
if grep -q 'talos/schematic-id' .github/workflows/build-oci-amd64.yml; then
  ok "build-oci-amd64.yml reads talos/schematic-id"
else
  bad "build-oci-amd64.yml does not read talos/schematic-id"
fi
if grep -q '376567988ad370138ad8b2698212367b8edcb69b5fd68c80be1f2ec7d603b4ba' .github/workflows/build-oci-amd64.yml; then
  bad "build-oci-amd64.yml still hardcodes vanilla schematic"
else
  ok "build-oci-amd64.yml has no hardcoded vanilla schematic"
fi

# 6) installer image in gen-configs.sh must use schematic-id + version.
if grep -qF 'factory.talos.dev/metal-installer/$S:$V' talos/scripts/gen-configs.sh; then
  ok "gen-configs.sh installer image uses schematic-id + version"
else
  bad "gen-configs.sh installer image not pinned to schematic-id + version"
fi

if [ "$fail" -ne 0 ]; then
  echo "RESULT: FAIL"
  exit 1
fi
echo "RESULT: OK"
