#!/bin/bash
set -euo pipefail
source /opt/plugNmeet/.zenleader-credentials.env

echo "==> Java status"
docker ps --filter name=zenleader-java --format '{{.Names}} {{.Status}}'
sleep 15
curl -sS -o /dev/null -w "actuator=%{http_code}\n" http://127.0.0.1:8080/actuator/health || true
curl -sS -o /dev/null -w "api_root=%{http_code}\n" http://127.0.0.1:8080/api/v1/ || true

# Test camelCase payload like Java MeetGatewayClient
BODY='{"roomId":"zen_camel_test","emptyTimeout":60,"metadata":{"roomTitle":"Camel Test","welcomeMessage":"Hi","roomFeatures":{"allowWebcams":true,"muteOnStart":false}}}'
SIG=$(printf '%s' "$BODY" | openssl dgst -sha256 -hmac "$PLUG_N_MEET_SECRET" | awk '{print $2}')
echo "==> camelCase create"
curl -sS -X POST "http://127.0.0.1:8082/auth/room/create" \
  -H "Content-Type: application/json" \
  -H "api-key: $PLUG_N_MEET_API_KEY" \
  -H "hash-signature: $SIG" \
  -d "$BODY"
echo
echo "==> stacks"
docker ps --format '{{.Names}} {{.Status}}'
echo DONE
