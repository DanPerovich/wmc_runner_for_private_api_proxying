#!/bin/sh
set -eu

wiremock() { /sbin/wiremock-cli/entrypoint.sh "$@"; }
 
WM_FILE=/work/.wiremock/wiremock.yaml
 
wiremock config set api_token "$WMC_API_TOKEN"
 
if [ ! -f "$WM_FILE" ]; then
  if [ -z "${MOCK_API_IDS:-}" ]; then
    echo "[init-pull] ERROR: no wiremock.yaml and MOCK_API_IDS is empty." >&2
    exit 1
  fi
  echo "[init-pull] no wiremock.yaml found; bootstrapping from MOCK_API_IDS"
  wiremock pull mock-api $MOCK_API_IDS --wiremock-dir /work/.wiremock
  echo "[init-pull] patching originals.default into every service"
  awk '/^    port:/ { print; print "    originals:"; print "      default: https://example.com"; next } { print }' \
    "$WM_FILE" > "$WM_FILE.tmp" && mv "$WM_FILE.tmp" "$WM_FILE"
  echo "[init-pull] NEXT: pin each 'port' to the value published in compose.yaml,"
  echo "[init-pull] then commit ./.wiremock/wiremock.yaml so ports stay stable."
  exit 0
fi
 
echo "[init-pull] refreshing content into existing services (ports preserved)"
wiremock pull mock-api --all --wiremock-dir /work/.wiremock
echo "[init-pull] done"