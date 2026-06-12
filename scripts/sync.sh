#!/bin/sh
set -eu

wiremock() { /sbin/wiremock-cli/entrypoint.sh "$@"; }
 
WM_FILE=/work/.wiremock/wiremock.yaml
INTERVAL="${SYNC_INTERVAL:-300}s"
 
wiremock config set api_token "$WMC_API_TOKEN"
 
echo "[sync] starting; interval=${INTERVAL}"
while true; do
  sleep "$INTERVAL"
  [ -f "$WM_FILE" ] || { echo "[sync] no wiremock.yaml yet; skipping"; continue; }
  echo "[sync] refreshing content (ports preserved)"
  if wiremock pull mock-api --all --wiremock-dir /work/.wiremock; then
    echo "[sync] all services updated; validating wiremock.yaml before cycling runner"
    SERVICE=$(awk '/^  [a-zA-Z]/ { sub(/:.*/, ""); sub(/^  /, ""); print; exit }' "$WM_FILE" 2>/dev/null || true)
    PORT_COUNT=$(grep -c '^    port:' "$WM_FILE" 2>/dev/null || echo 0)
    ORIG_COUNT=$(grep -c '^    originals:' "$WM_FILE" 2>/dev/null || echo 0)
    if [ -z "$SERVICE" ]; then
      echo "[sync] WARNING: no service found in wiremock.yaml; skipping runner cycle"
    elif [ "$PORT_COUNT" != "$ORIG_COUNT" ]; then
      echo "[sync] WARNING: only $ORIG_COUNT of $PORT_COUNT services have originals.default; skipping runner cycle to protect runner"
    else
      curl -sf -X PUT http://runner:9999/v1/mode \
        -H "Content-Type: application/json" \
        -d "{\"mode\":\"record-many\",\"config\":{\"include-services\":\"$SERVICE\"}}" \
      && curl -sf -X PUT http://runner:9999/v1/mode \
           -H "Content-Type: application/json" \
           -d '{"mode":"serve"}' \
      && echo "[sync] runner cycled back to serve mode" \
      || echo "[sync] runner mode cycle failed"
    fi
  else
    echo "[sync] sync failed; retry next cycle"
  fi
done