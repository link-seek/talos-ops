#!/usr/bin/env bash
# Mint a node Tailscale auth key from the org TS_API_KEY.
# Usage: ./mint-tailscale-key.sh tag:hw|tag:oci
# Prints the key on stdout; caller MUST mask it before logging.
set -euo pipefail
TAG="${1:?usage: $0 tag:hw|tag:oci}"
case "$TAG" in
  tag:hw|tag:oci) ;;
  *) echo "FAIL: tag not allowed: $TAG (expected tag:hw or tag:oci)" >&2; exit 1 ;;
esac
: "${TS_API_KEY:?TS_API_KEY required}"
TSKEY="$(printf '%s' "$TS_API_KEY" | tr -d '\r\n ')"
KEY="$(curl -sS -m 30 -X POST \
  -H "Authorization: Bearer $TSKEY" \
  -H 'Content-Type: application/json' \
  -d "{\"capabilities\":{\"devices\":{\"create\":{\"reusable\":false,\"ephemeral\":false,\"preauthorized\":true,\"tags\":[\"$TAG\"]}}},\"expirySeconds\":3600}" \
  https://api.tailscale.com/api/v2/tailnet/-/keys \
  | python3 -c 'import json,sys; print(json.load(sys.stdin).get("key",""))')"
[ -n "$KEY" ] || { echo "FAIL: mint tailscale key" >&2; exit 1; }
printf '%s' "$KEY"
